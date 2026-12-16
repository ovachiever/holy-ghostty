import Foundation
import Testing
@testable import Ghostty

/// Exact launch and idempotent adoption witnesses for mn-79a213. These tests never contact tmux,
/// a provider, the user's history, or the production workspace database.
@MainActor
struct HolyRestoreExactRecoveryTests {
    private var wrongLiveIdentity: HolyRestoreLiveIdentity {
        .init(runtime: .codex, conversationID: "wrong-live-conversation", rekeyToken: String(repeating: "a", count: 64))
    }

    @Test func aLiveMismatchRequiresSeparateConfirmationAndCannotBeBatchRestored() async throws {
        let adapter = RecoveryTestAdapter(), tmux = RecoveryTestTmux()
        tmux.liveTarget = .init(liveness: .present, identity: nil, liveIdentity: wrongLiveIdentity)
        let engine = makeEngine(adapter, tmux)
        engine.buildPlan()
        await engine.runPreflight()
        #expect(engine.rows.first?.state == .rekeyRequired(expected: "known-old-conversation", observed: wrongLiveIdentity))
        await engine.restoreAll()
        await engine.attach(rowID: adapter.archive.id)
        #expect(adapter.adoptedSpecs.isEmpty)
        #expect(tmux.creates == 0)
        #expect(tmux.rekeys == 0)
    }

    @Test func aLateLiveMismatchCannotBypassTheCreateOrAdoptChecks() async throws {
        for initiallyLive in [false, true] {
            let adapter = RecoveryTestAdapter(), tmux = RecoveryTestTmux()
            if initiallyLive {
                tmux.liveTarget = .init(liveness: .present, identity: nil,
                    liveIdentity: .init(runtime: .codex, conversationID: "known-old-conversation", rekeyToken: String(repeating: "b", count: 64)))
            }
            let engine = makeEngine(adapter, tmux)
            engine.buildPlan()
            await engine.runPreflight()
            tmux.liveTarget = .init(liveness: .present, identity: nil, liveIdentity: wrongLiveIdentity)
            await engine.restoreAll()
            #expect(engine.rows.first?.state == .rekeyRequired(expected: "known-old-conversation", observed: wrongLiveIdentity))
            #expect(adapter.adoptedSpecs.isEmpty)
            #expect(tmux.creates == 0)
        }
    }

    @Test func confirmedRekeyPersistsIntentAndOnlyAdoptsAfterNativeEvidenceIncludingAfterReopen() async throws {
        let adapter = RecoveryTestAdapter(), tmux = RecoveryTestTmux()
        tmux.liveTarget = .init(liveness: .present, identity: nil, liveIdentity: wrongLiveIdentity)
        let engine = makeEngine(adapter, tmux)
        engine.buildPlan()
        await engine.runPreflight()
        await engine.rekey(rowID: adapter.archive.id, expectedConversationID: "known-old-conversation", confirmed: wrongLiveIdentity)
        #expect(tmux.rekeys == 1)
        #expect(adapter.adoptedSpecs.isEmpty)
        let spec = try #require(tmux.rekeyedSpecs.first)
        let attempt = try #require(spec.restoreAttempt)
        #expect(attempt.route == .rekey)
        #expect(spec.command?.contains("'resume' 'known-old-conversation'") == true)
        #expect(spec.initialInput == nil)
        #expect(adapter.runs.last?.rows.first?.attempt?.id == attempt.id)
        let bootstrap = HolyTmuxCommandBuilder.paneBootstrapCommand(for: spec)
        #expect(bootstrap.contains("@holy_restore_attempt_v1"))
        #expect(bootstrap.contains("@holy_restore_exit_v1"))

        adapter.archive = try JSONDecoder().decode(HolyArchivedSession.self, from: JSONEncoder().encode(adapter.archive))
        let reopened = makeEngine(adapter, tmux)
        reopened.buildPlan()
        await reopened.runPreflight()
        await reopened.retry(rowID: adapter.archive.id)
        #expect(tmux.rekeys == 1)
        #expect(adapter.adoptedSpecs.isEmpty)
        tmux.observation = .init(outcome: .confirmed, reason: "Synthetic native identity confirmed")
        await reopened.retry(rowID: adapter.archive.id)
        #expect(tmux.rekeys == 1)
        #expect(tmux.creates == 0)
        #expect(adapter.adoptedSpecs.count == 1)
        #expect(adapter.adoptedSpecs.first?.providerSessionID == "known-old-conversation")
        #expect(adapter.adoptedSpecs.first?.restoreAttempt == nil)
        #expect(reopened.rows.first?.phase == .restored(attached: true))
    }

    @Test func changedOrUnavailableIdentityCannotAuthorizeRekey() async throws {
        for unavailable in [false, true] {
            let adapter = RecoveryTestAdapter(), tmux = RecoveryTestTmux()
            tmux.liveTarget = .init(liveness: .present, identity: nil, liveIdentity: wrongLiveIdentity)
            let engine = makeEngine(adapter, tmux)
            engine.buildPlan()
            await engine.runPreflight()
            tmux.liveTarget = unavailable
                ? .init(liveness: .present, identity: nil, identityFailure: "Native owner unavailable")
                : .init(liveness: .present, identity: nil, liveIdentity: .init(runtime: .codex,
                    conversationID: "another-conversation", rekeyToken: String(repeating: "b", count: 64)))
            await engine.rekey(rowID: adapter.archive.id, expectedConversationID: "known-old-conversation", confirmed: wrongLiveIdentity)
            #expect(tmux.rekeys == 0)
            #expect(adapter.recoveryWrites == 0)
            #expect(adapter.adoptedSpecs.isEmpty)
        }
    }

    @Test func failedIntentOrRunReceiptBlocksRekeyDispatch() async throws {
        for failure in ["intent", "receipt"] {
            let adapter = RecoveryTestAdapter(), tmux = RecoveryTestTmux()
            tmux.liveTarget = .init(liveness: .present, identity: nil, liveIdentity: wrongLiveIdentity)
            let engine = makeEngine(adapter, tmux)
            engine.buildPlan()
            await engine.runPreflight()
            adapter.failure = failure
            await engine.rekey(rowID: adapter.archive.id, expectedConversationID: "known-old-conversation", confirmed: wrongLiveIdentity)
            #expect(tmux.rekeys == 0)
            #expect(adapter.adoptedSpecs.isEmpty)
        }
    }

    @Test func onlyProvenNonDispatchAllowsANewConfirmation() async throws {
        for refused in [false, true] {
            let adapter = RecoveryTestAdapter(), tmux = RecoveryTestTmux()
            tmux.liveTarget = .init(liveness: .present, identity: nil, liveIdentity: wrongLiveIdentity)
            tmux.rekeyResult = refused ? .notApplied("Pane changed before dispatch") : .unknown("Reply lost")
            let engine = makeEngine(adapter, tmux)
            engine.buildPlan()
            await engine.runPreflight()
            await engine.rekey(rowID: adapter.archive.id, expectedConversationID: "known-old-conversation", confirmed: wrongLiveIdentity)
            #expect((adapter.archive.record.launchSpec.restoreAttempt == nil) == refused)
            #expect(adapter.runs.last?.rows.first?.attempt?.route == .rekey)
            await engine.runPreflight()
            await engine.rekey(rowID: adapter.archive.id, expectedConversationID: "known-old-conversation", confirmed: wrongLiveIdentity)
            #expect(tmux.rekeys == (refused ? 2 : 1))
            #expect(adapter.adoptedSpecs.isEmpty)
        }
    }

    @Test func aUniqueUnclaimedHistoryCandidateIsAssignedExactly() {
        let rowID = UUID()
        let candidate = HolyRestoreResolveCandidate(id: "nearby", timestampEnd: 100,
            preview: "The only plausible conversation", resumeCommand: nil)
        let verdict = HolyRestoreAssignment.assign(rows: [
            .init(id: rowID, lastActivityUnixSeconds: 100, candidates: [candidate]),
        ])
        #expect(verdict[rowID] == .exact(providerSessionID: "nearby"))
        let spent = HolyRestoreAssignment.assign(rows: [
            .init(id: rowID, lastActivityUnixSeconds: 100, candidates: [candidate]),
        ], spentProviderSessionIDs: ["nearby"])
        #expect(spent[rowID] == .unmatched)
        let otherID = UUID()
        let shared = HolyRestoreAssignment.assign(rows: [
            .init(id: rowID, lastActivityUnixSeconds: 100, candidates: [candidate]),
            .init(id: otherID, lastActivityUnixSeconds: 100, candidates: [candidate]),
        ])
        #expect(shared[rowID] == .ambiguous(candidates: [candidate]))
        #expect(shared[otherID] == .ambiguous(candidates: [candidate]))
    }

    @Test func aMissingObservedProjectDoesNotSilentlyChooseTheUmbrella() {
        let resolution = HolyRestoreWorkingDirectoryResolution.resolve(
            lastKnownWorkingDirectory: "/umbrella/project", launchWorkingDirectory: "/umbrella",
            gitWorktreePath: nil, repositoryRoot: nil, directoryExists: { $0 == "/umbrella" })
        #expect(resolution.path == nil)
    }

    @Test func activeDatabaseReloadRetainsObservedDirectorySeparatelyFromLaunch() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".dev/mn-274a50/fixtures/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let writer = HolyWorkspaceDatabaseWriter(databaseURL: root.appendingPathComponent("workspace.sqlite3"))
        let database = try writer.openConnection()
        try HolyDatabaseMigrator.migrate(database)
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "project")
        spec.runtime = .codex
        spec.workingDirectory = "/umbrella"
        let record = HolySessionRecord(launchSpec: spec, harnessSessionID: "known-old-conversation")
        let snapshot = HolyWorkspaceSnapshot(sessions: [record], selectedSessionID: record.id,
            templates: [], archivedSessions: [], paneLayout: .single, attentionMetadata: [])
        try writer.save(.init(snapshot: snapshot, liveSessionStates: [
            .init(sessionID: record.id, workingDirectory: "/umbrella/project"),
        ]))
        let loaded = try #require(HolyWorkspaceDatabasePersistence.load(from: database)?.sessions.first)
        #expect(loaded.launchSpec.workingDirectory == "/umbrella")
        #expect(loaded.effectiveHarnessSessionID == "known-old-conversation")
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(loaded)) as? [String: Any])
        #expect(json["lastObservedWorkingDirectory"] as? String == "/umbrella/project")
        let archived = HolySessionSupervisor.quarantinedRestoreRecordForTesting(loaded,
            reason: HolySessionSupervisor.coldBootRecoveryReasonPrefix).archivedSession
        #expect(archived.lastKnownWorkingDirectory == "/umbrella/project")
        #expect(archived.record.launchSpec.workingDirectory == "/umbrella")
        #expect(archived.record.effectiveHarnessSessionID == "known-old-conversation")
        let attached = HolySessionSupervisor.readoptedRecordForTesting(archived,
            launchSpec: loaded.launchSpec, updatedAt: .now)
        #expect(attached.lastObservedWorkingDirectory == "/umbrella/project")
        #expect(attached.effectiveHarnessSessionID == "known-old-conversation")
    }

    @Test func aCreatedPaneIsImmediatelyAdoptedWithoutProviderConfirmation() async throws {
        let adapter = RecoveryTestAdapter()
        let tmux = RecoveryTestTmux()
        let engine = HolyRestoreEngine(batchResolver: RecoveryTestResolver(), tmux: tmux,
            environment: RecoveryTestEnvironment(), adapter: adapter)
        engine.buildPlan()
        await engine.runPreflight()
        await engine.restoreAll()
        #expect(tmux.creates == 1)
        #expect(adapter.runs.last?.restoredCount == 1)
        #expect(adapter.runs.last?.unconfirmedCount == 0)
        #expect(engine.rows.first?.phase == .restored(attached: true))
        let created = try #require(tmux.createdSpecs.first)
        #expect(created.command == "'codex' '--config' 'check_for_update_on_startup=false' '--no-daemon' 'resume' 'known-old-conversation'")
        #expect(created.providerSessionID == "known-old-conversation")
        #expect(created.workingDirectory == "/project")
        #expect(created.restoreAttempt == nil)
        let adopted = try #require(adapter.adoptedSpecs.first)
        #expect(adopted.providerSessionID == created.providerSessionID)
        #expect(adopted.tmux?.createIfMissing == false)
        #expect(adopted.initialInput == nil)
        #expect(adopted.restoreAttempt == nil)
        #expect(tmux.observationCalls == 0)
    }

    @Test func reopeningAdoptsTheSameLiveTargetWithoutAPersistedAttempt() async throws {
        let adapter = RecoveryTestAdapter(), tmux = RecoveryTestTmux()
        let engine = makeEngine(adapter, tmux)
        engine.buildPlan()
        await engine.runPreflight()
        #expect(engine.rows.first?.state == .exactResume(providerSessionID: "known-old-conversation"))
        await engine.restoreAll()
        let first = try #require(adapter.adoptedSpecs.first)
        #expect(adapter.archive.record.launchSpec.restoreAttempt == nil)
        #expect(adapter.runs.last?.restoredCount == 1)
        // Cross the actual Codable boundary used by workspace persistence.
        adapter.archive = try JSONDecoder().decode(HolyArchivedSession.self, from: JSONEncoder().encode(adapter.archive))
        let reopened = makeEngine(adapter, tmux)
        reopened.buildPlan()
        await reopened.runPreflight()
        #expect(reopened.rows.first?.state == .alreadyRestored)
        await reopened.retry(rowID: adapter.archive.id)
        #expect(tmux.creates == 1)
        #expect(adapter.adoptedSpecs.last?.tmux?.sessionName == first.tmux?.sessionName)
        #expect(adapter.adoptedSpecs.last?.tmux?.socketName == first.tmux?.socketName)
        #expect(adapter.adoptedSpecs.count == 2)
        #expect(adapter.runs.last?.existingCount == 1)
        #expect(adapter.runs.last?.rows.first?.attempt == nil)
        await reopened.retry(rowID: adapter.archive.id)
        #expect(tmux.creates == 1)
        #expect(adapter.adoptedSpecs.count == 2)
        #expect(tmux.observationCalls == 0)
    }

    @Test func recoveryUsesLivenessInsteadOfRetiredProviderObservations() async {
        let adapter = RecoveryTestAdapter(), tmux = RecoveryTestTmux()
        tmux.observation = .init(outcome: .rejected, reason: "Provider rejected its requested ID; exit status 2")
        let engine = makeEngine(adapter, tmux)
        engine.buildPlan()
        await engine.runPreflight()
        await engine.restoreAll()
        await engine.retry(rowID: adapter.archive.id)
        #expect(tmux.creates == 1)
        #expect(adapter.runs.last?.restoredCount == 1)
        #expect(adapter.runs.last?.failedCount == 0)
        #expect(adapter.runs.last?.rows.first?.providerSessionID == "known-old-conversation")
        #expect(adapter.adoptedSpecs.count == 1)
        #expect(tmux.observationCalls == 0)
        // A later recovery plan may create again only after the target is absent.
        tmux.targetIsAbsent = true
        engine.buildPlan()
        await engine.runPreflight()
        await engine.retry(rowID: adapter.archive.id)
        #expect(tmux.creates == 2)
        #expect(adapter.adoptedSpecs.count == 2)
        #expect(tmux.createdSpecs.allSatisfy { $0.providerSessionID == "known-old-conversation" && $0.restoreAttempt == nil })
        #expect(tmux.observationCalls == 0)
    }

    @Test func localAdoptionDoesNotWaitForRetiredIntentOrRunReceiptWrites() async {
        for failure in ["intent", "receipt"] {
            let adapter = RecoveryTestAdapter(), tmux = RecoveryTestTmux()
            adapter.failure = failure
            let engine = makeEngine(adapter, tmux)
            engine.buildPlan()
            await engine.runPreflight()
            await engine.restoreAll()
            #expect(tmux.creates == 1)
            #expect(adapter.adoptedSpecs.count == 1)
            #expect(engine.rows.first?.phase == .restored(attached: true))
            #expect(adapter.recoveryWrites == 0)
            #expect(adapter.receiptWrites == 1)
            #expect(adapter.runs.count == (failure == "receipt" ? 0 : 1))
        }
    }

    @Test func malformedIdentityAndContradictoryBindingNeverFallBackToHistory() async {
        let adapter = RecoveryTestAdapter(), tmux = RecoveryTestTmux()
        adapter.archive.record.harnessSessionID = "malformed id"
        let engine = makeEngine(adapter, tmux)
        engine.buildPlan()
        await engine.runPreflight()
        guard case .blocked = engine.rows.first?.state else { Issue.record("Malformed saved identity must block"); return }
        await engine.restoreAll()
        #expect(tmux.creates == 0)
    }

    @Test func changingAttemptHostOrTargetInvalidatesItsBinding() throws {
        let adapter = RecoveryTestAdapter()
        var spec = adapter.archive.record.launchSpec
        spec.providerSessionID = "known-old-conversation"
        let attempt = HolyRestoreAttempt(route: .savedIdentity, spec: spec,
            providerSessionID: spec.providerSessionID, originalLaunchDirectory: "/umbrella")
        #expect(attempt.matches(spec))
        spec.tmux?.sessionName = "different"
        #expect(!attempt.matches(spec))
        spec = adapter.archive.record.launchSpec
        spec.providerSessionID = "known-old-conversation"
        spec.workingDirectory = "/different"
        #expect(!attempt.matches(spec))
    }

    @Test func remoteRecoveryChecksItsExecutionHostWithoutReadingLocalHistoryOrPaths() async throws {
        let adapter = RecoveryTestAdapter(), tmux = RecoveryTestTmux()
        adapter.archive.record.launchSpec.transport = .init(kind: .ssh, hostLabel: "Fixture host", sshDestination: "fixture-host")
        let environment = RecoveryRemoteEnvironment()
        let engine = HolyRestoreEngine(batchResolver: RecoveryTestResolver(), tmux: tmux,
            environment: environment, adapter: adapter)
        engine.buildPlan()
        await engine.runPreflight()
        #expect(engine.rows.first?.state == .exactResume(providerSessionID: "known-old-conversation"))
        await engine.restoreAll()
        #expect(environment.localReads == 0)
        #expect(environment.remoteDirectories == ["fixture-host", "fixture-host"])
        #expect(environment.remoteExecutables == ["fixture-host", "fixture-host"])
        #expect(adapter.archive.record.launchSpec.restoreAttempt == nil)
        #expect(adapter.recoveryWrites == 1)
        #expect(adapter.runs.last?.rows.first?.executionHost == "fixture-host")
        #expect(tmux.creates == 1)
        #expect(adapter.runs.last?.restoredCount == 1)
        #expect(adapter.runs.last?.unconfirmedCount == 0)
        let created = try #require(tmux.createdSpecs.first)
        #expect(created.transport.normalized.sshDestination == "fixture-host")
        #expect(created.workingDirectory == "/project")
        #expect(created.command == "'/host/bin/codex' '--config' 'check_for_update_on_startup=false' '--no-daemon' 'resume' 'known-old-conversation'")
        let adopted = try #require(adapter.adoptedSpecs.first)
        #expect(adopted.providerSessionID == "known-old-conversation")
        #expect(adopted.tmux?.pendingCreateID == nil)
        #expect(adopted.tmux?.createIfMissing == false)
        #expect(adopted.restoreAttempt == nil)
        #expect(tmux.observationCalls == 0)
    }

    @Test func invalidObservedPathNeverFallsThroughToAnExistingLaunchPath() {
        let resolution = HolyRestoreWorkingDirectoryResolution.resolve(lastKnownWorkingDirectory: "relative/project",
            launchWorkingDirectory: "/umbrella", gitWorktreePath: nil, repositoryRoot: nil, directoryExists: { _ in true })
        #expect(resolution.path == nil)
        #expect(resolution.candidates.first?.path == "relative/project")
    }

    @Test func mixedOutcomesReconcileEveryRequestedRowAndLegacySuccessIsUnverified() {
        let outcomes: [HolyRestoreRunRecord.Outcome] = [.conversationResumed(attached: false),
            .existingAttached(attached: true), .shellRecreated(attached: false), .unconfirmed("waiting"),
            .failed("rejected"), .skipped("ambiguous"), .restored(attached: true)]
        let rows = outcomes.map { HolyRestoreRunRecord.RowResult(archiveID: UUID(), sourceSessionID: UUID(),
            title: "row", runtime: "codex", workingDirectory: "/project", providerSessionID: "requested", outcome: $0) }
        let run = HolyRestoreRunRecord(startedAt: .now, finishedAt: .now, trigger: .restoreAll, attach: false, rows: rows)
        #expect(run.requestedCount == 7)
        #expect(run.restoredCount == 1)
        #expect(run.existingCount == 1)
        #expect(run.shellCount == 1)
        #expect(run.unconfirmedCount == 2)
        #expect(run.failedCount == 1)
        #expect(run.skippedCount == 1)
        #expect(run.attachedCount == 1)
    }

    @Test(arguments: [false, true])
    func clearThenAttachPreservesNativeIdentityAndNeverAuthorizesCreation(remote: Bool) async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let host = remote ? fixture.remoteHost() : nil
        if let host { fixture.store.setRemoteHostsForTesting([host]) }
        let row = host.map { fixture.remote("recovery-survivor", on: $0, identity: fixture.identity("$12")) }
            ?? fixture.local("recovery-survivor", runtime: "codex")
        fixture.server.script(row.id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        if let host { fixture.server.scriptViewer(route: host.sshDestination, "attached") }
        #expect((await fixture.store.restoreDiscoveredSession(row, on: host)).isSuccess)
        let session = try #require(fixture.session(named: row.sessionName))
        #expect(session.captureHarnessSessionIdentity(from: try .init(source: "codex", lifecycle: .working,
            occurredAtMilliseconds: 1000, eventToken: "native-start", sessionID: "surviving-conversation")))
        let holyID = session.id, identity = session.record.launchSpec.tmux?.observedIdentity
        if remote { await fixture.viewers.panePool.launches.complete(session.viewerID) }
        fixture.store.detachAllSessions()
        #expect(fixture.store.sessions.isEmpty)
        #expect(fixture.store.archivedSessions.first?.record.effectiveHarnessSessionID == "surviving-conversation")
        fixture.server.script(row.id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        #expect((await fixture.store.restoreDiscoveredSession(row, on: host)).isSuccess)
        let attached = try #require(fixture.session(named: row.sessionName))
        #expect(attached.id == holyID)
        #expect(attached.record.effectiveHarnessSessionID == "surviving-conversation")
        #expect(attached.record.launchSpec.tmux?.observedIdentity == identity)
        #expect(attached.record.launchSpec.restoreAttempt == nil)
        #expect(fixture.viewers.launches(of: row.sessionName).allSatisfy { $0.mayCreateSession == false && $0.initialInput == nil })
        if remote { await fixture.viewers.panePool.launches.complete(attached.viewerID) }
    }

    private func makeEngine(_ adapter: RecoveryTestAdapter, _ tmux: RecoveryTestTmux) -> HolyRestoreEngine {
        HolyRestoreEngine(batchResolver: RecoveryTestResolver(), tmux: tmux,
            environment: RecoveryTestEnvironment(), adapter: adapter)
    }
}

private struct RecoveryTestResolver: HolyRestoreBatchResolving {
    func resolveBatch(_ requests: [HolyRestoreResolveBatchRequest]) async -> HolyRestoreBatchResolveOutcome {
        .resolverUnavailable("Saved identities must bypass recent history.")
    }
}

private struct RecoveryTestEnvironment: HolyRestoreEnvironmentProbing {
    func directoryExists(_ path: String) -> Bool { path == "/project" }
    func discoverExecutable(_ name: String, tmuxServerPath: String?) async -> HolyRestoreExecutableDiscovery {
        .tmuxServerPath("/fixture/" + name)
    }
}

private final class RecoveryRemoteEnvironment: HolyRestoreEnvironmentProbing, @unchecked Sendable {
    var localReads = 0
    var remoteDirectories: [String] = []
    var remoteExecutables: [String] = []
    func directoryExists(_ path: String) -> Bool { localReads += 1; return false }
    func discoverExecutable(_ name: String, tmuxServerPath: String?) async -> HolyRestoreExecutableDiscovery {
        localReads += 1
        return .missing
    }
    func directoryExists(_ path: String, on spec: HolySessionLaunchSpec) async throws -> Bool {
        remoteDirectories.append(spec.transport.normalized.sshDestination ?? "missing")
        return true
    }
    func discoverExecutable(_ name: String, on spec: HolySessionLaunchSpec) async throws -> HolyRestoreExecutableDiscovery {
        remoteExecutables.append(spec.transport.normalized.sshDestination ?? "missing")
        return .wellKnownDirectory("/host/bin/" + name)
    }
}

private final class RecoveryTestTmux: HolyRestoreTmuxControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var created = 0
    private var specs: [HolySessionLaunchSpec] = []
    private var observations = 0
    var creates: Int { lock.withLock { created } }
    var createdSpecs: [HolySessionLaunchSpec] { lock.withLock { specs } }
    var observationCalls: Int { lock.withLock { observations } }
    var observation: HolyRestoreObservation = .unconfirmed("No native evidence")
    var targetIsAbsent = false
    var liveTarget: HolyRestoreTarget?
    private(set) var rekeys = 0
    private(set) var rekeyedSpecs: [HolySessionLaunchSpec] = []
    var rekeyResult: HolyRestoreRekeyResult = .dispatched
    func liveness(for identity: HolyTmuxLiveIdentity) async -> HolyTmuxLiveness {
        lock.withLock { created > 0 && !targetIsAbsent ? .present : .absent }
    }
    func target(for spec: HolySessionLaunchSpec) async -> HolyRestoreTarget {
        liveTarget ?? .init(liveness: lock.withLock { created > 0 && !targetIsAbsent ? .present : .absent }, identity: nil)
    }
    func rekey(spec: HolySessionLaunchSpec, confirmed: HolyRestoreLiveIdentity, attempt: HolyRestoreAttempt) async -> HolyRestoreRekeyResult {
        rekeys += 1
        rekeyedSpecs.append(spec)
        return rekeyResult
    }
    func createDetached(for launchSpec: HolySessionLaunchSpec) async -> String? {
        lock.withLock { created += 1; specs.append(launchSpec); targetIsAbsent = false }
        return nil
    }
    func serverGlobalPath(socketName: String?) async -> String? { nil }
    func observeRecovery(spec: HolySessionLaunchSpec, attempt: HolyRestoreAttempt) async -> HolyRestoreObservation {
        lock.withLock { observations += 1 }
        return observation
    }
}

@MainActor
private final class RecoveryTestAdapter: HolyRestoreWorkspaceAdapting {
    func rosterOwnsConversation(_ id: String, spec: HolySessionLaunchSpec) -> Bool { false }
    func launchSibling(_ spec: HolySessionLaunchSpec) -> UUID? {
        Issue.record("Unexpected sibling launch in this fixture")
        return nil
    }

    var archive: HolyArchivedSession
    var runs: [HolyRestoreRunRecord] = []
    var adoptedSpecs: [HolySessionLaunchSpec] = []
    var recoveryWrites = 0
    var receiptWrites = 0
    var failure: String?
    init() {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "known conversation")
        spec.runtime = .codex
        spec.workingDirectory = "/project"
        spec.tmux = .init(socketName: "recorded-fixture", sessionName: "recorded", createIfMissing: true)
        archive = .init(sourceSessionID: UUID(), record: .init(launchSpec: spec,
            harnessSessionID: "known-old-conversation"), phase: .completed, preview: "", signals: [],
            commandTelemetry: .empty, budgetTelemetry: .empty, runtimeTelemetry: .empty,
            gitSnapshot: nil, lastKnownWorkingDirectory: "/project", lastActivityAt: .distantPast,
            recoveryReason: HolySessionSupervisor.coldBootRecoveryReasonPrefix)
    }
    var restoreCandidateBatch: HolyCrashRestoreBatch { .init(fresh: [archive], older: []) }
    func rosterOwnsSession(withHolyID id: UUID) -> Bool { false }
    func rosterOwnsTmuxSessionName(_ name: String) -> Bool { false }
    func persistPlannedLaunchSpec(archiveID: UUID, launchSpec: HolySessionLaunchSpec) {
        archive.record.launchSpec = launchSpec
    }
    func persistRecoveryLaunchSpec(archiveID: UUID, launchSpec: HolySessionLaunchSpec) throws {
        recoveryWrites += 1
        if failure == "intent" { throw CocoaError(.fileWriteNoPermission) }
        persistPlannedLaunchSpec(archiveID: archiveID, launchSpec: launchSpec)
    }
    func attachRestoredArchive(archiveID: UUID, launchSpec: HolySessionLaunchSpec) -> Bool {
        adoptedSpecs.append(launchSpec)
        return true
    }
    func deleteArchives(archiveIDs: [UUID]) {}
    func recordRestoreRun(_ run: HolyRestoreRunRecord) throws {
        receiptWrites += 1
        if failure == "receipt" { throw CocoaError(.fileWriteNoPermission) }
        runs.removeAll { $0.id == run.id }
        runs.append(run)
    }
}
