import Foundation
import Testing
@testable import Ghostty

// The engine orchestrates restore end to end: plan from archived sessions,
// preflight local facts per row, resolve every provider row through ONE
// batch call with globally unique assignment, create detached tmux sessions
// in bounded batches, and adopt instead of duplicating on every retry. All
// side effects live behind fakes here; the real tmux and resolver are
// covered by the integration suite.

/// Opens once; every waiter before that suspends. Lets a test hold the
/// batch resolver mid-flight while the rest of the engine keeps moving.
private actor BatchGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        opened = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

private final class FakeBatchResolver: HolyRestoreBatchResolving, @unchecked Sendable {
    private let lock = NSLock()
    private let candidatesByCwd: [String: [HolyRestoreResolveCandidate]]
    private let errorsByCwd: [String: String]
    private let unavailableReason: String?
    private(set) var calls: [[HolyRestoreResolveBatchRequest]] = []
    var gate: BatchGate?
    /// Extra results appended to violate the positional contract on purpose.
    var extraResults: [HolyRestoreResolveBatchResult] = []

    init(
        candidatesByCwd: [String: [HolyRestoreResolveCandidate]] = [:],
        errorsByCwd: [String: String] = [:],
        unavailableReason: String? = nil
    ) {
        self.candidatesByCwd = candidatesByCwd
        self.errorsByCwd = errorsByCwd
        self.unavailableReason = unavailableReason
    }

    func resolveBatch(
        _ requests: [HolyRestoreResolveBatchRequest]
    ) async -> HolyRestoreBatchResolveOutcome {
        lock.lock()
        calls.append(requests)
        lock.unlock()

        if let gate {
            await gate.wait()
        }
        if let unavailableReason {
            return .resolverUnavailable(unavailableReason)
        }
        // Positional 1:1, echoing the CANONICAL harness the way the real CLI
        // does ("claude" in, "claude-code" out) — any engine keying on the
        // request's harness string would break here, exactly as it would in
        // the field.
        return .resolved(requests.map { request in
            .init(
                cwd: request.cwd,
                harness: request.harness == "claude" ? "claude-code" : request.harness,
                runtime: request.harness,
                candidates: errorsByCwd[request.cwd] == nil ? (candidatesByCwd[request.cwd] ?? []) : [],
                error: errorsByCwd[request.cwd]
            )
        } + extraResults)
    }
}

private final class FakeTmux: HolyRestoreTmuxControlling, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var liveSessionNames: Set<String> = []
    private(set) var createdSpecs: [HolySessionLaunchSpec] = []
    private(set) var maxObservedConcurrentCreates = 0
    private var currentConcurrentCreates = 0
    var undeterminedSessionNames: Set<String> = []
    var createDelayNanoseconds: UInt64 = 0
    /// The global PATH the fake server reports, and a tally of how often it
    /// was asked — the engine memoizes one query per socket per pass.
    var serverGlobalPathValue: String?
    private(set) var serverGlobalPathQueryCount = 0

    func markLive(_ sessionName: String) {
        lock.lock()
        defer { lock.unlock() }
        liveSessionNames.insert(sessionName)
    }

    func observeRecovery(spec: HolySessionLaunchSpec, attempt: HolyRestoreAttempt) async -> HolyRestoreObservation {
        // Explicit orchestration fixture. Production never derives confirmation from liveness.
        .init(outcome: .confirmed, reason: "Scripted exact native confirmation")
    }

    func createCount(forSessionName sessionName: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return createdSpecs.filter { $0.tmux?.sessionName == sessionName }.count
    }

    func liveness(for identity: HolyTmuxLiveIdentity) async -> HolyTmuxLiveness {
        lock.lock()
        defer { lock.unlock() }
        if undeterminedSessionNames.contains(identity.sessionName) {
            return .undetermined(.init(
                stage: .probe,
                socketName: identity.socketName,
                target: "=\(identity.sessionName)",
                stderr: "scripted undetermined",
                underlyingDescription: nil
            ))
        }
        return liveSessionNames.contains(identity.sessionName) ? .present : .absent
    }

    func createDetached(for launchSpec: HolySessionLaunchSpec) async -> String? {
        lock.lock()
        currentConcurrentCreates += 1
        maxObservedConcurrentCreates = max(maxObservedConcurrentCreates, currentConcurrentCreates)
        lock.unlock()

        if createDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: createDelayNanoseconds)
        }

        lock.lock()
        defer { lock.unlock() }
        currentConcurrentCreates -= 1
        createdSpecs.append(launchSpec)
        if let sessionName = launchSpec.tmux?.sessionName {
            liveSessionNames.insert(sessionName)
        }
        return nil
    }

    func serverGlobalPath(socketName: String?) async -> String? {
        lock.lock()
        defer { lock.unlock() }
        serverGlobalPathQueryCount += 1
        return serverGlobalPathValue
    }
}

private final class FakeEnvironment: HolyRestoreEnvironmentProbing, @unchecked Sendable {
    var existingDirectories: Set<String>
    /// Names discovered on the tmux server's PATH. Reported as
    /// `.tmuxServerPath(name)` — bare, because that layer pins nothing — so
    /// command assertions stay readable.
    var availableExecutables: Set<String>
    /// Names found only in a well-known tool directory, mapped to the absolute
    /// path discovery must pin into argv.
    var wellKnownExecutablePaths: [String: String] = [:]
    /// Server PATHs handed to `discoverExecutable`, in call order.
    private let lock = NSLock()
    private var observedServerPaths: [String?] = []

    init(
        existingDirectories: Set<String>,
        availableExecutables: Set<String>,
        wellKnownExecutablePaths: [String: String] = [:]
    ) {
        self.existingDirectories = existingDirectories
        self.availableExecutables = availableExecutables
        self.wellKnownExecutablePaths = wellKnownExecutablePaths
    }

    var serverPathObservations: [String?] {
        lock.lock()
        defer { lock.unlock() }
        return observedServerPaths
    }

    func directoryExists(_ path: String) -> Bool {
        existingDirectories.contains(path)
    }

    func discoverExecutable(
        _ name: String,
        tmuxServerPath: String?
    ) async -> HolyRestoreExecutableDiscovery {
        lock.lock()
        observedServerPaths.append(tmuxServerPath)
        lock.unlock()

        if availableExecutables.contains(name) {
            return .tmuxServerPath(name)
        }
        if let path = wellKnownExecutablePaths[name] {
            return .wellKnownDirectory(path)
        }
        return .missing
    }
}

@MainActor
private final class FakeAdapter: HolyRestoreWorkspaceAdapting {
    var archives: [HolyArchivedSession]
    var olderArchives: [HolyArchivedSession] = []
    var rosterHolyIDs: Set<UUID> = []
    var rosterTmuxSessionNames: Set<String> = []
    private(set) var persistedSpecsByArchiveID: [UUID: [HolySessionLaunchSpec]] = [:]
    private(set) var attachedArchiveIDs: [UUID] = []
    private(set) var attachedSpecsByArchiveID: [UUID: HolySessionLaunchSpec] = [:]
    private(set) var deletedArchiveIDs: [UUID] = []
    var attachSucceeds = true
    var siblingLaunchSucceeds = true
    var siblingSpecs: [HolySessionLaunchSpec] = []
    var claimedConversationIDs: Set<String> = []
    var failedSiblingIDs: Set<String> = []
    var runs: [HolyRestoreRunRecord] = []

    func recordRestoreRun(_ run: HolyRestoreRunRecord) { runs.append(run) }

    func rosterOwnsConversation(_ id: String, spec: HolySessionLaunchSpec) -> Bool {
        claimedConversationIDs.contains(id) || siblingSpecs.contains { $0.providerSessionID == id }
    }

    func launchSibling(_ spec: HolySessionLaunchSpec) -> UUID? {
        guard siblingLaunchSucceeds, !failedSiblingIDs.contains(spec.providerSessionID ?? "") else { return nil }
        siblingSpecs.append(spec)
        return UUID()
    }

    init(archives: [HolyArchivedSession]) {
        self.archives = archives
    }

    var restoreCandidateBatch: HolyCrashRestoreBatch {
        .init(fresh: archives, older: olderArchives)
    }

    func rosterOwnsSession(withHolyID id: UUID) -> Bool {
        rosterHolyIDs.contains(id)
    }

    func rosterOwnsTmuxSessionName(_ name: String) -> Bool {
        rosterTmuxSessionNames.contains(name)
    }

    func persistPlannedLaunchSpec(archiveID: UUID, launchSpec: HolySessionLaunchSpec) {
        persistedSpecsByArchiveID[archiveID, default: []].append(launchSpec)
        if let index = archives.firstIndex(where: { $0.id == archiveID }) {
            archives[index].record.launchSpec = launchSpec
        }
        if let index = olderArchives.firstIndex(where: { $0.id == archiveID }) {
            olderArchives[index].record.launchSpec = launchSpec
        }
    }

    func attachRestoredArchive(archiveID: UUID, launchSpec: HolySessionLaunchSpec) -> Bool {
        guard attachSucceeds else { return false }
        attachedArchiveIDs.append(archiveID)
        attachedSpecsByArchiveID[archiveID] = launchSpec
        return true
    }

    func deleteArchives(archiveIDs: [UUID]) {
        let targets = Set(archiveIDs)
        deletedArchiveIDs += archiveIDs
        archives.removeAll { targets.contains($0.id) }
        olderArchives.removeAll { targets.contains($0.id) }
    }
}

@MainActor
struct HolyRestoreEngineTests {
    @Test func outsideWindowSoleCandidateRequiresSelectionBeforeResume() async throws {
        let archive = archived()
        let suggestion = HolyRestoreResolveCandidate(
            id: "older-thread", timestampEnd: Self.lastActivity - 50 * 3_600,
            preview: "Older project work", isFallbackOutsideWindow: true
        )
        let (engine, _, tmux) = makeEngine(archives: [archive], resolver: FakeBatchResolver(
            candidatesByCwd: ["/tmp/lane-a": [suggestion]]))
        engine.buildPlan()
        await engine.runPreflight()
        #expect(engine.rows.first?.state == .ambiguous(candidates: [suggestion]))
        #expect(engine.rows.first?.canRecreateShell == true)
        await engine.restoreAll()
        #expect(tmux.createdSpecs.isEmpty)
        #expect(engine.pickCandidates(rowID: archive.id, candidateIDs: [suggestion.id]))
        #expect(engine.rows.first?.canRecreateShell == false)
        await engine.restoreSelected()
        #expect(tmux.createdSpecs.first?.providerSessionID == suggestion.id)
    }

    @Test(arguments: [false, true])
    func unresolvedHistoryCanExplicitlyRecreateShell(hasCandidates: Bool) async throws {
        let archive = archived()
        let candidates: [HolyRestoreResolveCandidate] = hasCandidates ? [
            .init(id: "older-thread", timestampEnd: Self.lastActivity - 96 * 3_600,
                  preview: "Older work", isFallbackOutsideWindow: true),
        ] : []
        let (engine, _, tmux) = makeEngine(archives: [archive], resolver: FakeBatchResolver(
            candidatesByCwd: ["/tmp/lane-a": candidates]))
        engine.buildPlan()
        await engine.runPreflight()
        #expect(engine.rows.first?.canRecreateShell == true)
        await engine.recreateShell(rowID: archive.id)
        let created = try #require(tmux.createdSpecs.first)
        #expect(tmux.createdSpecs.count == 1)
        #expect(created.runtime == .shell)
        #expect(created.command == nil)
        #expect(created.providerSessionID == nil)
        #expect(created.workingDirectory == "/tmp/lane-a")
        #expect(engine.rows.first?.canRecreateShell == false)
    }

    @Test func fallbackCandidatesKeepRecencyOrderAndCannotStealSharedIdentity() async throws {
        let first = archived(sessionName: "first")
        let second = archived(sessionName: "second")
        let candidates: [HolyRestoreResolveCandidate] = [
            .init(id: "newer", timestampEnd: Self.lastActivity + 96 * 3_600,
                  preview: "Newer", isFallbackOutsideWindow: true),
            .init(id: "older", timestampEnd: Self.lastActivity - 50 * 3_600,
                  preview: "Older", isFallbackOutsideWindow: true),
        ]
        let (engine, _, tmux) = makeEngine(archives: [first, second], resolver: FakeBatchResolver(
            candidatesByCwd: ["/tmp/lane-a": candidates]))
        engine.buildPlan()
        await engine.runPreflight()
        #expect(engine.rows.allSatisfy { $0.state == .ambiguous(candidates: candidates) })
        #expect(engine.pickCandidates(rowID: first.id, candidateIDs: ["newer"]))
        #expect(!engine.pickCandidates(rowID: second.id, candidateIDs: ["newer"]))
        await engine.restoreAll()
        #expect(tmux.createdSpecs.count == 1)
        #expect(tmux.createdSpecs.first?.providerSessionID == "newer")
    }

    @Test func bothChoicesKeepPrimaryIdentityAndLaunchFreshSiblingOnlyOnRestore() async throws {
        var archive = archived()
        archive.record.launchSpec.note = "Primary note"
        archive.record.launchSpec.isFocused = true
        let (engine, adapter, tmux) = makeEngine(archives: [archive], resolver: FakeBatchResolver(
            candidatesByCwd: ["/tmp/lane-a": [candidate("primary"), candidate("sibling")]]))
        engine.buildPlan()
        await engine.runPreflight()
        #expect(engine.pickCandidates(rowID: archive.id, candidateIDs: ["primary", "sibling"]))
        #expect(tmux.createdSpecs.isEmpty)
        #expect(adapter.siblingSpecs.isEmpty)
        await engine.runPreflight()
        #expect(engine.rows.first?.selectedCandidateIDs == ["primary", "sibling"])
        await engine.restoreSelected()
        #expect(adapter.attachedArchiveIDs == [archive.id])
        #expect(adapter.attachedSpecsByArchiveID[archive.id]?.note == "Primary note")
        #expect(adapter.attachedSpecsByArchiveID[archive.id]?.isFocused == true)
        let sibling = try #require(adapter.siblingSpecs.first)
        #expect(sibling.command == "'claude' '--resume' 'sibling'")
        #expect(sibling.workingDirectory == "/tmp/lane-a")
        #expect(sibling.note == nil && sibling.isFocused == nil)
        #expect(sibling.initialInput == nil && sibling.tmux?.sessionName == nil)
        #expect(sibling.title != archive.title)
        await engine.retry(rowID: archive.id)
        #expect(adapter.siblingSpecs.count == 1)
        #expect(tmux.createdSpecs.count == 1)
    }

    @Test func multiChoiceReservesEveryConversationAndRejectsInvalidSelectionAtomically() async throws {
        let first = archived(sessionName: "first"), second = archived(sessionName: "second")
        let (engine, adapter, _) = makeEngine(archives: [first, second], resolver: FakeBatchResolver(
            candidatesByCwd: ["/tmp/lane-a": [candidate("a"), candidate("b"), candidate("c")]]))
        engine.buildPlan()
        await engine.runPreflight()
        for invalid in [[], ["a", "a"], ["a", "unknown"], ["a", "$(unsafe)"]] {
            #expect(!engine.pickCandidates(rowID: first.id, candidateIDs: invalid))
            #expect(engine.rows.first?.selectedCandidateIDs.isEmpty == true)
        }
        #expect(engine.pickCandidates(rowID: first.id, candidateIDs: ["a", "b"]))
        #expect(engine.availableCandidates(rowID: second.id).map(\.id) == ["c"])
        #expect(!engine.pickCandidates(rowID: second.id, candidateIDs: ["c", "b"]))
        adapter.claimedConversationIDs.insert("c")
        #expect(engine.availableCandidates(rowID: second.id).isEmpty)
        #expect(!engine.pickCandidates(rowID: second.id, candidateIDs: ["c"]))
        // Changing the unlaunched choice releases only the removed candidate.
        #expect(engine.pickCandidates(rowID: first.id, candidateIDs: ["b"]))
        #expect(engine.availableCandidates(rowID: second.id).map(\.id) == ["a"])
    }

    @Test func failedPrimaryBlocksSiblingsAndFailedSiblingRemainsRetryable() async throws {
        let archive = archived()
        let (engine, adapter, tmux) = makeEngine(archives: [archive], resolver: FakeBatchResolver(
            candidatesByCwd: ["/tmp/lane-a": [candidate("a"), candidate("b")]]))
        engine.buildPlan()
        await engine.runPreflight()
        #expect(engine.pickCandidates(rowID: archive.id, candidateIDs: ["a", "b"]))
        adapter.attachSucceeds = false
        await engine.restoreSelected()
        #expect(adapter.siblingSpecs.isEmpty)
        adapter.attachSucceeds = true
        adapter.siblingLaunchSucceeds = false
        await engine.retry(rowID: archive.id)
        #expect(engine.rows.first?.siblingLaunchError != nil)
        #expect(engine.rows.first?.launchedSiblings.isEmpty == true)
        adapter.siblingLaunchSucceeds = true
        await engine.retry(rowID: archive.id)
        #expect(adapter.siblingSpecs.count == 1)
        #expect(engine.rows.first?.siblingLaunchError == nil)
        #expect(tmux.createdSpecs.count == 1)
    }

    @Test func partialSiblingFailureSurvivesReopeningAndRetriesOnlyRemainingChoice() async throws {
        let archive = archived()
        let (engine, adapter, _) = makeEngine(archives: [archive], resolver: FakeBatchResolver(
            candidatesByCwd: ["/tmp/lane-a": [candidate("a"), candidate("b"), candidate("c")]]))
        engine.buildPlan()
        await engine.runPreflight()
        #expect(engine.pickCandidates(rowID: archive.id, candidateIDs: ["a", "b", "c"]))
        adapter.failedSiblingIDs = ["c"]
        await engine.restoreSelected()
        #expect(adapter.siblingSpecs.map(\.providerSessionID) == ["b"])
        #expect(adapter.runs.last?.failedCount == 1)
        adapter.archives = [] // Production readoption removes the primary archive.
        engine.buildPlan()
        await engine.runPreflight()
        #expect(engine.rows.count == 1)
        adapter.failedSiblingIDs = []
        await engine.restoreSelected()
        #expect(adapter.siblingSpecs.map(\.providerSessionID) == ["b", "c"])
        #expect(engine.selectedCount == 0)
        #expect(adapter.runs.last?.failedCount == 0)
    }

    @Test func conversationClaimedAfterPickingPreventsDispatch() async {
        let archive = archived()
        let (engine, adapter, tmux) = makeEngine(archives: [archive], resolver: FakeBatchResolver(
            candidatesByCwd: ["/tmp/lane-a": [candidate("a"), candidate("b")]]))
        engine.buildPlan()
        await engine.runPreflight()
        #expect(engine.pickCandidates(rowID: archive.id, candidateIDs: ["a", "b"]))
        adapter.claimedConversationIDs = ["a"]
        await engine.restoreSelected()
        #expect(tmux.createdSpecs.isEmpty)
        #expect(adapter.siblingSpecs.isEmpty)
        #expect(adapter.runs.last?.failedCount == 1)
    }

    @Test func antigravityRestoresOnlyItsUniqueRecordedNativeConversation() async throws {
        let id = "67cd735b-91cb-4931-ad5b-f58e28774933"
        var lane = archived(runtime: .antigravity, command: "agy")
        lane.record.harnessSessionID = id
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [candidate("wrong-claude")]])
        let (engine, _, tmux) = makeEngine(archives: [lane], resolver: resolver)
        engine.buildPlan()
        await engine.runPreflight()
        #expect(resolver.calls.isEmpty)
        #expect((try #require(engine.rows.first)).state == .exactResume(providerSessionID: id))
        await engine.restoreAll()
        #expect(tmux.createdSpecs.compactMap(\.command) == ["'agy' '--conversation' '\(id)'"])
        #expect(tmux.createdSpecs.first?.runtime == .antigravity)
    }

    @Test func duplicateAntigravityIdentityBlocksAndMissingIdentityConsultsHistory() async throws {
        let id = "67cd735b-91cb-4931-ad5b-f58e28774933"
        var first = archived(runtime: .antigravity, command: "agy", sessionName: "first")
        first.record.harnessSessionID = id
        var second = archived(runtime: .antigravity, command: "agy", sessionName: "second")
        second.record.harnessSessionID = id
        let missing = archived(runtime: .antigravity, command: "agy", sessionName: "missing")
        let resolver = FakeBatchResolver()
        let (engine, _, tmux) = makeEngine(archives: [first, second, missing], resolver: resolver)
        engine.buildPlan()
        await engine.runPreflight()
        #expect(resolver.calls.count == 1)
        #expect(resolver.calls.first?.map(\.harness) == ["antigravity"])
        for row in engine.rows where row.archived.id != missing.id {
            guard case .blocked = row.state else { Issue.record("Duplicate identity must block"); continue }
        }
        #expect(engine.rows.first { $0.archived.id == missing.id }?.state == .missingHistory)
        await engine.restoreAll()
        #expect(tmux.createdSpecs.isEmpty)
    }

    @Test func localAntigravityHistoryResolvesBeforeIndexingAndExcludesChildren() async throws {
        let fixture = try NativeHistoryFixture()
        defer { fixture.remove() }
        let rootID = "00000000-0000-4000-8000-000000000001"
        let childID = "00000000-0000-4000-8000-000000000002"
        let malformedChildID = "00000000-0000-4000-8000-000000000003"
        let whitespaceChildID = "00000000-0000-4000-8000-000000000004"
        let unrelatedID = "00000000-0000-4000-8000-000000000005"
        try fixture.add(rootID)
        try fixture.add(childID, parentID: rootID)
        try fixture.add(malformedChildID, parentID: "malformed-parent")
        try fixture.add(whitespaceChildID, parentID: " ")
        // An invalid backing store in another workspace must never be opened.
        try fixture.add(unrelatedID, backingID: "wrong-cascade", workspace: fixture.root.appendingPathComponent("Other"))
        let databaseURL = fixture.root.appendingPathComponent("restore.db")
        let resolver = HolyArchiveRestoreResolver(databaseURL: databaseURL,
            registry: .init(providers: [fixture.provider]))
        let near = try #require(HolyArchiveDate.parse("2026-11-23T17:25:57Z"))
        let lane = archived(runtime: .antigravity, workingDirectory: fixture.project.path,
            command: "agy", lastActivityAt: near)
        #expect(lane.record.effectiveHarnessSessionID == nil)
        let (engine, adapter, tmux) = makeEngine(archives: [lane], resolver: resolver,
            environment: FakeEnvironment(existingDirectories: [fixture.project.path], availableExecutables: ["agy"]))
        engine.buildPlan()
        await engine.runPreflight()
        let row = try #require(engine.rows.first)
        guard case .exactResume(providerSessionID: rootID) = row.state else {
            Issue.record("A sole unclaimed root candidate must resolve under the current Restore assignment law")
            return
        }
        let repository = try HolyArchiveRepository(databaseURL: databaseURL)
        let candidates = try repository.resolveCandidates(projectPath: fixture.project.path, harness: .antigravity, near: near)
        #expect(candidates.map(\.id) == [rootID])
        #expect(candidates.first?.resumeCommand == "'agy' '--conversation' '\(rootID)'")
        #expect(try repository.session(id: childID)?.isChild == true)
        #expect(try repository.session(id: malformedChildID)?.isChild == true)
        #expect(try repository.session(id: whitespaceChildID)?.isChild == true)
        #expect(try repository.session(id: unrelatedID) == nil)
        await engine.restoreAll()
        let spec = try #require(tmux.createdSpecs.first)
        #expect(spec.runtime == .antigravity)
        #expect(spec.providerSessionID == rootID)
        #expect(spec.command == "'agy' '--conversation' '\(rootID)'")
        #expect(spec.initialInput == nil)
        #expect(adapter.attachedSpecsByArchiveID[lane.id]?.providerSessionID == rootID)
    }

    @Test(arguments: [120, 121])
    func antigravityTimestampCollisionsPreserveTheAmbiguityBoundary(distance: Int) async throws {
        let fixture = try NativeHistoryFixture()
        defer { fixture.remove() }
        let firstID = "00000000-0000-4000-8000-000000000001"
        let secondID = "00000000-0000-4000-8000-000000000002"
        let near = try #require(HolyArchiveDate.parse("2026-11-23T17:25:57Z"))
        try fixture.add(firstID, modifiedAt: near.ISO8601Format())
        try fixture.add(secondID, modifiedAt: near.addingTimeInterval(TimeInterval(distance)).ISO8601Format())
        let resolver = HolyArchiveRestoreResolver(databaseURL: fixture.root.appendingPathComponent("restore.db"),
            registry: .init(providers: [fixture.provider]))
        let lane = archived(runtime: .antigravity, workingDirectory: fixture.project.path,
            command: "agy", lastActivityAt: near)
        let (engine, _, tmux) = makeEngine(archives: [lane], resolver: resolver,
            environment: FakeEnvironment(existingDirectories: [fixture.project.path], availableExecutables: ["agy"]))
        engine.buildPlan()
        await engine.runPreflight()
        guard case let .ambiguous(candidates) = engine.rows.first?.state else {
            Issue.record("Timestamp proximity must not silently select a root conversation")
            return
        }
        #expect(candidates.map(\.id) == [firstID, secondID])
        let outcome = await resolver.resolve(.init(workingDirectory: fixture.project.path,
            harness: "antigravity", nearUnixSeconds: Int(near.timeIntervalSince1970)))
        guard case let .resolved(resolution) = outcome else {
            Issue.record("Expected native Antigravity resolution")
            return
        }
        #expect(resolution.confidence == (distance == 120 ? .ambiguous : .exact))
        #expect(resolution.providerSessionID == (distance == 120 ? nil : firstID))
        await engine.restoreAll()
        #expect(tmux.createdSpecs.isEmpty)
    }

    @Test func remoteAntigravityWithoutIdentityNeverSearchesLocalHistory() async throws {
        var lane = archived(runtime: .antigravity, command: "agy")
        lane.record.launchSpec.transport = .init(kind: .ssh, sshDestination: "fixture-studio")
        let resolver = FakeBatchResolver()
        let (engine, _, tmux) = makeEngine(archives: [lane], resolver: resolver)
        engine.buildPlan()
        await engine.runPreflight()
        #expect(resolver.calls.isEmpty)
        guard case .blocked = engine.rows.first?.state else {
            Issue.record("A remote row must not consult local history")
            return
        }
        await engine.restoreAll()
        #expect(tmux.createdSpecs.isEmpty)
    }

    private static let coldBootReason = "Saved layout — the holy tmux server was not running at launch."
    /// The default archive last-activity instant, unix seconds.
    nonisolated private static let lastActivity = 1_785_261_280

    private func archived(
        title: String = "Lane",
        runtime: HolySessionRuntime = .claude,
        workingDirectory: String? = "/tmp/lane-a",
        command: String? = "claude",
        sessionName: String? = "holy-lane-claude-11111111",
        createIfMissing: Bool = true,
        lastActivityAt: Date = Date(timeIntervalSince1970: TimeInterval(lastActivity))
    ) -> HolyArchivedSession {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: title)
        spec.runtime = runtime
        spec.command = command
        spec.workingDirectory = workingDirectory
        spec.initialInput = "stale initial input"
        spec.tmux = .init(socketName: "holy", sessionName: sessionName, createIfMissing: createIfMissing)

        return .init(
            sourceSessionID: UUID(),
            record: .init(launchSpec: spec),
            phase: .completed,
            preview: "",
            signals: [],
            commandTelemetry: .empty,
            budgetTelemetry: .empty,
            runtimeTelemetry: .empty,
            gitSnapshot: nil,
            lastKnownWorkingDirectory: workingDirectory,
            lastActivityAt: lastActivityAt,
            recoveryReason: Self.coldBootReason
        )
    }

    private func candidate(
        _ id: String,
        end: Int = lastActivity,
        preview: String = "preview",
        resumeCommand: String? = nil
    ) -> HolyRestoreResolveCandidate {
        .init(id: id, timestampEnd: end, preview: preview, resumeCommand: resumeCommand)
    }

    private func makeEngine(
        archives: [HolyArchivedSession],
        resolver: any HolyRestoreBatchResolving,
        tmux: FakeTmux = FakeTmux(),
        environment: FakeEnvironment? = nil
    ) -> (HolyRestoreEngine, FakeAdapter, FakeTmux) {
        let adapter = FakeAdapter(archives: archives)
        let engine = HolyRestoreEngine(
            batchResolver: resolver,
            tmux: tmux,
            environment: environment ?? FakeEnvironment(
                existingDirectories: ["/tmp/lane-a", "/tmp/lane-b"],
                availableExecutables: ["claude", "codex", "opencode", "agy"]
            ),
            adapter: adapter
        )
        return (engine, adapter, tmux)
    }

    private func row(
        _ engine: HolyRestoreEngine,
        sessionName: String
    ) throws -> HolyRestoreRow {
        try #require(engine.rows.first {
            $0.plannedLaunchSpec.tmux?.sessionName == sessionName
        })
    }

    /// Launch-oriented tests model the user's explicit picker action.
    private func selectFirstSuggestions(_ engine: HolyRestoreEngine) {
        for row in engine.rows {
            if case let .ambiguous(candidates) = row.state, let first = candidates.first {
                engine.pickCandidates(rowID: row.id, candidateIDs: [first.id])
            }
        }
    }

    // MARK: - Plan + preflight

    @Test func preflightAssignsTheSoleUnclaimedCandidate() async throws {
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [candidate("aaa-111")]])
        let (engine, _, _) = makeEngine(archives: [archived()], resolver: resolver)

        engine.buildPlan()
        await engine.runPreflight()

        #expect(engine.rows.count == 1)
        #expect((try #require(engine.rows.first)).state == .exactResume(providerSessionID: "aaa-111"))
        #expect((try #require(engine.rows.first)).phase == .ready)
    }

    @Test func preflightShipsTheWholeSheetAsOneBatchCall() async throws {
        let resolver = FakeBatchResolver(candidatesByCwd: [
            "/tmp/lane-a": [candidate("aaa-111")],
            "/tmp/lane-b": [candidate("bbb-222")],
        ])
        let (engine, _, _) = makeEngine(
            archives: [
                archived(workingDirectory: "/tmp/lane-a", sessionName: "holy-one"),
                archived(runtime: .codex, workingDirectory: "/tmp/lane-b", command: "codex", sessionName: "holy-two"),
            ],
            resolver: resolver
        )

        engine.buildPlan()
        await engine.runPreflight()

        #expect(resolver.calls.count == 1)
        let requests = try #require(resolver.calls.first)
        #expect(requests.count == 2)
        #expect(requests[0] == .init(cwd: "/tmp/lane-a", harness: "claude", near: Self.lastActivity))
        #expect(requests[1] == .init(cwd: "/tmp/lane-b", harness: "codex", near: Self.lastActivity))
    }

    // MARK: - Executable discovery reaches the runtime's own PATH

    @Test func theTmuxServerPathIsQueriedOncePerPassAndHandedToDiscovery() async throws {
        let resolver = FakeBatchResolver(candidatesByCwd: [
            "/tmp/lane-a": [candidate("aaa-111")],
            "/tmp/lane-b": [candidate("bbb-222")],
        ])
        let tmux = FakeTmux()
        tmux.serverGlobalPathValue = "/opt/homebrew/bin:/usr/bin:/bin"
        let environment = FakeEnvironment(
            existingDirectories: ["/tmp/lane-a", "/tmp/lane-b"],
            availableExecutables: ["claude", "codex"]
        )
        let (engine, _, _) = makeEngine(
            archives: [
                archived(workingDirectory: "/tmp/lane-a", sessionName: "holy-one"),
                archived(
                    runtime: .codex,
                    workingDirectory: "/tmp/lane-b",
                    command: "codex",
                    sessionName: "holy-two"
                ),
            ],
            resolver: resolver,
            tmux: tmux,
            environment: environment
        )

        engine.buildPlan()
        await engine.runPreflight()

        // Both rows share one server; asking it twice would be the same
        // subprocess answer twice.
        #expect(tmux.serverGlobalPathQueryCount == 1)
        #expect(environment.serverPathObservations.count == 2)
        #expect(environment.serverPathObservations.allSatisfy {
            $0 == "/opt/homebrew/bin:/usr/bin:/bin"
        })
    }

    @Test func aServerPathHitRestoresWithTheBareName() async throws {
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [candidate("aaa-111")]])
        let tmux = FakeTmux()
        tmux.serverGlobalPathValue = "/opt/homebrew/bin"
        let (engine, _, _) = makeEngine(
            archives: [archived()],
            resolver: resolver,
            tmux: tmux,
            environment: FakeEnvironment(
                existingDirectories: ["/tmp/lane-a"],
                availableExecutables: ["claude"]
            )
        )

        engine.buildPlan()
        await engine.runPreflight()
        selectFirstSuggestions(engine)
        await engine.restoreAll()

        // The server PATH is the pane's PATH, so the bare name resolves there.
        #expect(tmux.createdSpecs.compactMap(\.command) == ["'claude' '--resume' 'aaa-111'"])
    }

    @Test func providerResumeCommandIsEvidenceNeverExecutableShellSource() async throws {
        let resolver = FakeBatchResolver(candidatesByCwd: [
            "/tmp/lane-a": [candidate(
                "aaa-111",
                resumeCommand: "claude --resume aaa-111; touch /tmp/provider-command-ran"
            )],
        ])
        let (engine, _, tmux) = makeEngine(archives: [archived()], resolver: resolver)

        engine.buildPlan()
        await engine.runPreflight()
        selectFirstSuggestions(engine)
        await engine.restoreAll()

        #expect(tmux.createdSpecs.compactMap(\.command) == ["'claude' '--resume' 'aaa-111'"])
    }

    @Test func anExecutableFoundOnlyInAToolDirectoryIsPinnedIntoTheRestoredCommand() async throws {
        // Exercise restore end to end when the runtime is absent from the tmux server PATH.
        // The resolved absolute executable must reach the launch command.
        let codexPath = "/Users/operator/.nvm/versions/node/v22.16.0/bin/codex"
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-b": [candidate("ccc-333")]])
        let tmux = FakeTmux()
        tmux.serverGlobalPathValue = "/opt/homebrew/bin:/usr/bin:/bin"
        let (engine, _, _) = makeEngine(
            archives: [archived(
                runtime: .codex,
                workingDirectory: "/tmp/lane-b",
                command: "codex",
                sessionName: "holy-codex"
            )],
            resolver: resolver,
            tmux: tmux,
            environment: FakeEnvironment(
                existingDirectories: ["/tmp/lane-b"],
                availableExecutables: [],
                wellKnownExecutablePaths: ["codex": codexPath]
            )
        )

        engine.buildPlan()
        await engine.runPreflight()
        selectFirstSuggestions(engine)

        #expect(try row(engine, sessionName: "holy-codex").state
            == .exactResume(providerSessionID: "ccc-333"))

        await engine.restoreAll()

        #expect(tmux.createdSpecs.compactMap(\.command)
            == ["'\(codexPath)' '--config' 'check_for_update_on_startup=false' '--no-daemon' 'resume' 'ccc-333'"])
    }

    @Test func onlyATotalMissBlocksTheRowAndItNamesWhatWasSearched() async throws {
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-b": [candidate("ccc-333")]])
        let tmux = FakeTmux()
        tmux.serverGlobalPathValue = "/opt/homebrew/bin"
        let (engine, _, _) = makeEngine(
            archives: [archived(
                runtime: .codex,
                workingDirectory: "/tmp/lane-b",
                command: "codex",
                sessionName: "holy-codex"
            )],
            resolver: resolver,
            tmux: tmux,
            environment: FakeEnvironment(
                existingDirectories: ["/tmp/lane-b"],
                availableExecutables: []
            )
        )

        engine.buildPlan()
        await engine.runPreflight()

        guard case let .blocked(reason) = try row(engine, sessionName: "holy-codex").state else {
            Issue.record("Expected blocked, got \(try row(engine, sessionName: "holy-codex").state)")
            return
        }
        #expect(reason.contains("codex"))
        #expect(reason.contains("tmux server's PATH"))
        #expect(reason.contains("known tool directories"))

        // A blocked row is never launched.
        await engine.restoreAll()
        #expect(tmux.createdSpecs.isEmpty)
    }

    @Test func anUnreachableServerFallsThroughInsteadOfBlocking() async throws {
        // No server running yet (a cold boot restores before anything exists).
        // A nil server PATH is a fall-through, never a verdict.
        let codexPath = "/Users/operator/.nvm/versions/node/v22.16.0/bin/codex"
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-b": [candidate("ccc-333")]])
        let tmux = FakeTmux()
        tmux.serverGlobalPathValue = nil
        let environment = FakeEnvironment(
            existingDirectories: ["/tmp/lane-b"],
            availableExecutables: [],
            wellKnownExecutablePaths: ["codex": codexPath]
        )
        let (engine, _, _) = makeEngine(
            archives: [archived(
                runtime: .codex,
                workingDirectory: "/tmp/lane-b",
                command: "codex",
                sessionName: "holy-codex"
            )],
            resolver: resolver,
            tmux: tmux,
            environment: environment
        )

        engine.buildPlan()
        await engine.runPreflight()
        selectFirstSuggestions(engine)

        #expect(environment.serverPathObservations == [nil])
        #expect(try row(engine, sessionName: "holy-codex").state
            == .exactResume(providerSessionID: "ccc-333"))
    }

    @Test func shellRowsNeverProbeForAProviderExecutable() async throws {
        let resolver = FakeBatchResolver(candidatesByCwd: [:])
        let environment = FakeEnvironment(
            existingDirectories: ["/tmp/lane-a"],
            availableExecutables: []
        )
        let (engine, _, _) = makeEngine(
            archives: [archived(runtime: .shell, command: nil)],
            resolver: resolver,
            environment: environment
        )

        engine.buildPlan()
        await engine.runPreflight()

        #expect((try #require(engine.rows.first)).state == .shellOnly)
        #expect(environment.serverPathObservations.isEmpty)
    }

    @Test func planGeneratesAndPersistsAMissingTmuxIdentityOnce() async throws {
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [candidate("aaa-111")]])
        let (engine, adapter, _) = makeEngine(
            archives: [archived(sessionName: nil)],
            resolver: resolver
        )

        engine.buildPlan()
        await engine.runPreflight()

        let row = (try #require(engine.rows.first))
        let generatedName = row.plannedLaunchSpec.tmux?.sessionName
        #expect(generatedName?.isEmpty == false)
        let persisted = adapter.persistedSpecsByArchiveID[row.id]?.first
        #expect(persisted?.tmux?.sessionName == generatedName)

        engine.buildPlan()
        #expect((try #require(engine.rows.first)).plannedLaunchSpec.tmux?.sessionName == generatedName)
    }

    @Test func duplicateIdentitiesAcrossRowsConflictBothWays() async throws {
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [candidate("aaa-111")]])
        let (engine, _, _) = makeEngine(
            archives: [
                archived(sessionName: "holy-shared-name"),
                archived(sessionName: "holy-shared-name"),
            ],
            resolver: resolver
        )

        engine.buildPlan()
        await engine.runPreflight()

        for row in engine.rows {
            guard case .conflict = row.state else {
                Issue.record("Expected conflict, got \(row.state)")
                return
            }
        }
    }

    @Test func rosterMembershipAloneDoesNotProveTheTargetSurvived() async throws {
        let archive = archived()
        let resolver = FakeBatchResolver()
        let (engine, adapter, _) = makeEngine(archives: [archive], resolver: resolver)
        adapter.rosterHolyIDs = [archive.sourceSessionID]

        engine.buildPlan()
        await engine.runPreflight()

        #expect((try #require(engine.rows.first)).state == .missingHistory)
        #expect(resolver.calls.count == 1)
    }

    // MARK: - Assignment uniqueness (the e3565698 field failure)

    @Test func operatorSameCwdSwarmNeverRestoresTheSameConversationTwice_e3565698() async throws {
        // Field failure 2026-08-06: holy-shell-12 and holy-shell-9, both in
        // /Users/operator/Custom-Coding, were each resolved independently to the
        // nearest end timestamp in that cwd — and BOTH "restored"
        // conversation e3565698…. Global unique assignment makes the
        // collision impossible by construction: each row pairs with the
        // conversation hugging its own last activity, and no id is spent
        // twice.
        let cwd = "/Users/operator/Custom-Coding"
        let lane12 = archived(
            title: "holy-shell-12",
            workingDirectory: cwd,
            sessionName: "holy-shell-12",
            lastActivityAt: Date(timeIntervalSince1970: TimeInterval(Self.lastActivity))
        )
        let lane9 = archived(
            title: "holy-shell-9",
            workingDirectory: cwd,
            sessionName: "holy-shell-9",
            lastActivityAt: Date(timeIntervalSince1970: TimeInterval(Self.lastActivity - 180))
        )
        let resolver = FakeBatchResolver(candidatesByCwd: [cwd: [
            candidate("e3565698-repro", end: Self.lastActivity),
            candidate("41d7e2aa-sibling", end: Self.lastActivity - 180),
        ]])
        let (engine, _, tmux) = makeEngine(
            archives: [lane12, lane9],
            resolver: resolver,
            environment: FakeEnvironment(
                existingDirectories: [cwd],
                availableExecutables: ["claude"]
            )
        )

        engine.buildPlan()
        await engine.runPreflight()
        await engine.restoreAll()
        #expect(tmux.createdSpecs.isEmpty)
        engine.pickCandidates(rowID: lane12.id, candidateIDs: ["e3565698-repro"])
        engine.pickCandidates(rowID: lane9.id, candidateIDs: ["41d7e2aa-sibling"])

        #expect(try row(engine, sessionName: "holy-shell-12").state
            == .exactResume(providerSessionID: "e3565698-repro"))
        #expect(try row(engine, sessionName: "holy-shell-9").state
            == .exactResume(providerSessionID: "41d7e2aa-sibling"))

        await engine.restoreAll()

        let commands = tmux.createdSpecs.compactMap(\.command)
        #expect(commands.count == 2)
        #expect(Set(commands).count == 2, "Two rows restored the same conversation: \(commands)")
    }

    @Test func codexRebootRowsWithoutIdentityResumeTheSoleUnclaimedHistoryCandidate() async throws {
        let lane = archived(runtime: .codex, command: "codex", createIfMissing: false)
        #expect(lane.record.harnessSessionID == nil)
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [
            candidate("codex-archived-thread", resumeCommand: "unsafe arbitrary archive command"),
        ]])
        let (engine, adapter, tmux) = makeEngine(archives: [lane], resolver: resolver)
        engine.buildPlan()
        await engine.runPreflight()
        #expect(resolver.calls == [[.init(cwd: "/tmp/lane-a", harness: "codex", near: Self.lastActivity)]])
        #expect((try #require(engine.rows.first)).state == .exactResume(providerSessionID: "codex-archived-thread"))
        await engine.restoreSelected()
        #expect(tmux.createdSpecs.compactMap(\.command) == ["'codex' '--config' 'check_for_update_on_startup=false' '--no-daemon' 'resume' 'codex-archived-thread'"])
        #expect(adapter.attachedArchiveIDs == [lane.id])
    }

    @Test func identitylessCodexAmbiguityAndMissingHistoryStayVisible() async throws {
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [
            candidate("one"), candidate("two", end: Self.lastActivity - 10),
        ]])
        let (engine, _, tmux) = makeEngine(archives: [
            archived(runtime: .codex, command: "codex", sessionName: "ambiguous"),
            archived(runtime: .codex, workingDirectory: "/tmp/lane-b", command: "codex", sessionName: "missing"),
        ], resolver: resolver)
        engine.buildPlan()
        await engine.runPreflight()
        guard case .ambiguous = try row(engine, sessionName: "ambiguous").state else {
            Issue.record("Identityless Codex tie must offer the picker")
            return
        }
        #expect(try row(engine, sessionName: "missing").state == .missingHistory)
        await engine.restoreAll()
        #expect(engine.rows.count == 2)
        // Missing history's explicit fallback is an empty shell; it must
        // never launch a provider or spend an ambiguous conversation.
        #expect(tmux.createdSpecs.isEmpty)
    }

    @Test func storedCodexIdentityWinsOverNearestArchiveConversation() async throws {
        var lane = archived(runtime: .codex, command: "codex")
        lane.record.harnessSessionID = "known-codex-thread"
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [candidate("wrong-nearest")]])
        let (engine, _, tmux) = makeEngine(archives: [lane], resolver: resolver)
        engine.buildPlan()
        await engine.runPreflight()
        #expect(resolver.calls.isEmpty)
        #expect((try #require(engine.rows.first)).state == .exactResume(providerSessionID: "known-codex-thread"))
        await engine.restoreAll()
        #expect(tmux.createdSpecs.compactMap(\.command) == ["'codex' '--config' 'check_for_update_on_startup=false' '--no-daemon' 'resume' 'known-codex-thread'"])
    }

    // MARK: - Identity-keyed restore (field failure 2026-08-31)

    @Test func aStoredHarnessSessionIDShortCircuitsTheResolver() async throws {
        // The archive carries the conversation id the pane was proven to be
        // running (captured live from the Claude hook). Identity beats
        // proximity: the resolver is never even asked, and the restored
        // spec carries the id forward.
        var lane = archived()
        lane.record.harnessSessionID = "stored-abc"
        let resolver = FakeBatchResolver(
            candidatesByCwd: ["/tmp/lane-a": [candidate("wrong-nearest")]]
        )
        let (engine, _, tmux) = makeEngine(archives: [lane], resolver: resolver)

        engine.buildPlan()
        await engine.runPreflight()

        #expect(resolver.calls.isEmpty)
        #expect((try #require(engine.rows.first)).state
            == .exactResume(providerSessionID: "stored-abc"))

        await engine.restoreAll()
        #expect(tmux.createdSpecs.compactMap(\.command) == ["'claude' '--resume' 'stored-abc'"])
        #expect(tmux.createdSpecs.first?.providerSessionID == "stored-abc")
    }

    @Test func storedIDsAreSpentBeforeTimestampAssignment() async throws {
        // Row one restores by identity; row two falls back to the resolver,
        // and the identity-owned conversation is off its table even though
        // it is the nearest candidate by timestamp.
        var laneOne = archived(sessionName: "holy-id-1")
        laneOne.record.harnessSessionID = "shared-conv"
        let laneTwo = archived(sessionName: "holy-id-2")
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [
            candidate("shared-conv", end: Self.lastActivity),
            candidate("other-conv", end: Self.lastActivity - 300),
        ]])
        let (engine, _, _) = makeEngine(archives: [laneOne, laneTwo], resolver: resolver)

        engine.buildPlan()
        await engine.runPreflight()

        #expect(try row(engine, sessionName: "holy-id-1").state
            == .exactResume(providerSessionID: "shared-conv"))
        #expect(try row(engine, sessionName: "holy-id-2").state
            == .exactResume(providerSessionID: "other-conv"))
        // Only the fallback row reached the resolver.
        #expect(resolver.calls == [[.init(cwd: "/tmp/lane-a", harness: "claude", near: Self.lastActivity)]])
    }

    @Test func duplicateStoredIDsBlockBothRows() async throws {
        // Two archives claiming one conversation is a capture pathology, not
        // a license to resume it twice. Sheet order arbitrates: the first
        // row keeps the identity, the second falls back to the resolver.
        var laneOne = archived(sessionName: "holy-dup-1")
        laneOne.record.harnessSessionID = "dup-conv"
        var laneTwo = archived(sessionName: "holy-dup-2")
        laneTwo.record.harnessSessionID = "dup-conv"
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [
            candidate("dup-conv", end: Self.lastActivity),
            candidate("fallback-conv", end: Self.lastActivity - 300),
        ]])
        let (engine, _, _) = makeEngine(archives: [laneOne, laneTwo], resolver: resolver)

        engine.buildPlan()
        await engine.runPreflight()

        #expect(resolver.calls.isEmpty)
        for row in engine.rows {
            guard case .blocked = row.state else { Issue.record("Duplicate saved identities must both block"); continue }
        }
    }

    @Test func nearTieCandidatesLeftUnclaimedDemoteToThePicker() async throws {
        // One row, two conversations ending 10s apart: auto-picking either
        // would be the old guess in new clothes. The row goes ambiguous and
        // the human picks.
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [
            candidate("aaa", end: Self.lastActivity, preview: "first"),
            candidate("bbb", end: Self.lastActivity - 10, preview: "second"),
        ]])
        let (engine, _, _) = makeEngine(archives: [archived()], resolver: resolver)

        engine.buildPlan()
        await engine.runPreflight()

        guard case let .ambiguous(candidates) = (try #require(engine.rows.first)).state else {
            Issue.record("Expected ambiguous, got \((try #require(engine.rows.first)).state)")
            return
        }
        #expect(candidates.map(\.id) == ["aaa", "bbb"])
    }

    @Test func pickCandidateRefusesAConversationAnotherRowAlreadyCarries() async throws {
        // Two same-cwd rows, three near-tie conversations: both rows demote
        // to the picker and both pickers list the unclaimed "b". Once one
        // row picks it, the other row's pick of the same id must bounce —
        // the uniqueness law survives human clicks too.
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [
            candidate("aa-pick", end: Self.lastActivity),
            candidate("bb-pick", end: Self.lastActivity - 5),
            candidate("cc-pick", end: Self.lastActivity - 12),
        ]])
        let (engine, _, _) = makeEngine(
            archives: [
                archived(sessionName: "holy-amb-1"),
                archived(
                    sessionName: "holy-amb-2",
                    lastActivityAt: Date(timeIntervalSince1970: TimeInterval(Self.lastActivity - 10))
                ),
            ],
            resolver: resolver
        )

        engine.buildPlan()
        await engine.runPreflight()

        let first = try row(engine, sessionName: "holy-amb-1")
        let second = try row(engine, sessionName: "holy-amb-2")
        guard case .ambiguous = first.state, case .ambiguous = second.state else {
            Issue.record("Expected both rows ambiguous, got \(first.state) / \(second.state)")
            return
        }

        engine.pickCandidates(rowID: first.id, candidateIDs: ["bb-pick"])
        #expect(try row(engine, sessionName: "holy-amb-1").state
            == .exactResume(providerSessionID: "bb-pick"))

        // The same conversation cannot be picked into a second row.
        engine.pickCandidates(rowID: second.id, candidateIDs: ["bb-pick"])
        guard case .ambiguous = (try row(engine, sessionName: "holy-amb-2")).state else {
            Issue.record("Expected the second row to stay ambiguous after a duplicate pick")
            return
        }

        // A different candidate remains pickable.
        engine.pickCandidates(rowID: second.id, candidateIDs: ["cc-pick"])
        #expect(try row(engine, sessionName: "holy-amb-2").state
            == .exactResume(providerSessionID: "cc-pick"))
    }

    // MARK: - Resolver outage and speed

    @Test func batchResolverOutageBlocksRowsRetryablyNeverGuesses() async throws {
        let resolver = FakeBatchResolver(unavailableReason: "resolve-batch timed out")
        let (engine, _, tmux) = makeEngine(archives: [archived()], resolver: resolver)

        engine.buildPlan()
        await engine.runPreflight()

        #expect((try #require(engine.rows.first)).state == .blocked("resolve-batch timed out"))
        #expect((try #require(engine.rows.first)).phase == .ready)

        await engine.restoreAll()
        #expect(tmux.createdSpecs.isEmpty)
        // The skip must be spoken, not silent: a sheet of blocked rows once
        // made the restore buttons do nothing with no feedback at all.
        #expect(engine.lastRestoreSkippedCount == 1)

        engine.buildPlan()
        #expect(engine.lastRestoreSkippedCount == 0)
    }

    @Test func perRequestResolverErrorBlocksOnlyItsOwnRow() async throws {
        // The CLI exits 0 and answers every request even when one carries an
        // "error" (e.g. unknown harness). The erroring row blocks retryably —
        // never shell-only demotion, because "the resolver could not answer"
        // is not "no history exists" — and its neighbors resolve normally.
        let resolver = FakeBatchResolver(
            candidatesByCwd: ["/tmp/lane-a": [candidate("aaa-111")]],
            errorsByCwd: ["/tmp/lane-b": "unknown harness 'emacs'; expected one of claude, claude-code, codex, opencode"]
        )
        let (engine, _, _) = makeEngine(
            archives: [
                archived(sessionName: "holy-good"),
                archived(workingDirectory: "/tmp/lane-b", sessionName: "holy-errored"),
            ],
            resolver: resolver
        )

        engine.buildPlan()
        await engine.runPreflight()

        #expect(try row(engine, sessionName: "holy-good").state
            == .exactResume(providerSessionID: "aaa-111"))
        #expect(try row(engine, sessionName: "holy-errored").state
            == .blocked("unknown harness 'emacs'; expected one of claude, claude-code, codex, opencode"))
    }

    @Test func resultCountMismatchFailsClosedForEveryPendingRow() async throws {
        // results[i] answers requests[i]; a count mismatch means the pairing
        // is unknowable, and fail-closed beats guessing which row lost its
        // answer.
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [candidate("aaa-111")]])
        resolver.extraResults = [
            .init(cwd: "/tmp/phantom", harness: "claude-code", runtime: "claude", candidates: [], error: nil),
        ]
        let (engine, _, tmux) = makeEngine(archives: [archived()], resolver: resolver)

        engine.buildPlan()
        await engine.runPreflight()

        guard case let .blocked(reason) = (try #require(engine.rows.first)).state else {
            Issue.record("Expected blocked, got \((try #require(engine.rows.first)).state)")
            return
        }
        #expect(reason.contains("2 results for 1 requests"))

        await engine.restoreAll()
        #expect(tmux.createdSpecs.isEmpty)
    }

    @Test func readyRowsRestoreWhileTheResolverIsStillRunning() async throws {
        // The field failure's wall clock: 25 minutes of resolver starvation
        // held even shell rows hostage. Local facts finish in milliseconds;
        // rows they verify must be restorable before the batch returns.
        let gate = BatchGate()
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [candidate("aaa-111")]])
        resolver.gate = gate
        let (engine, _, tmux) = makeEngine(
            archives: [
                archived(),
                archived(
                    title: "Fast Shell",
                    runtime: .shell,
                    workingDirectory: "/tmp/lane-b",
                    command: "htop",
                    sessionName: "holy-shell-fast"
                ),
            ],
            resolver: resolver
        )

        engine.buildPlan()
        let preflight = Task { await engine.runPreflight() }

        var shellReady = false
        for _ in 0 ..< 2_000 {
            if (try? row(engine, sessionName: "holy-shell-fast"))?.phase == .ready {
                shellReady = true
                break
            }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(shellReady, "Shell row never reached ready while the resolver hung")
        #expect(engine.isPreflighting)

        await engine.restoreSelected()

        #expect(tmux.createCount(forSessionName: "holy-shell-fast") == 1)
        #expect(try row(engine, sessionName: "holy-shell-fast").phase == .shellRecreated(attached: true))
        // The provider row was skipped honestly, not restored blind.
        #expect(tmux.createCount(forSessionName: "holy-lane-claude-11111111") == 0)

        await gate.open()
        await preflight.value
        #expect(try row(engine, sessionName: "holy-lane-claude-11111111").state
            == .exactResume(providerSessionID: "aaa-111"))
    }

    // MARK: - Restore execution

    @Test func restoreCreatesAndAdoptsSessionWithExactResumeCommand() async throws {
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [candidate("aaa-111")]])
        let (engine, adapter, tmux) = makeEngine(archives: [archived()], resolver: resolver)

        engine.buildPlan()
        await engine.runPreflight()
        selectFirstSuggestions(engine)
        await engine.restoreAll()

        #expect(tmux.createdSpecs.count == 1)
        let spec = try #require(tmux.createdSpecs.first)
        #expect(spec.command == "'claude' '--resume' 'aaa-111'")
        #expect(spec.initialInput == nil)
        let row = try #require(engine.rows.first)
        #expect(row.phase == .restored(attached: true))
        #expect(adapter.attachedArchiveIDs == [row.id])
        let adopted = try #require(adapter.attachedSpecsByArchiveID[row.id])
        #expect(adopted.command == "'claude' '--resume' 'aaa-111'")
        #expect(adopted.providerSessionID == "aaa-111")
        #expect(adopted.tmux?.createIfMissing == false)
    }

    @Test func adoptedAttachOnlyArchiveStillPlansACreateSpec() async throws {
        // Adoption stamps createIfMissing false onto every discovered
        // session's spec, so a cold boot full of adopted lanes archives
        // nothing but attach-only identities. Restore's plan must flip them
        // to create specs — the create guard rightly refuses attach-only —
        // or an entire sheet fails with "no complete local tmux identity".
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [candidate("aaa-111")]])
        let (engine, _, tmux) = makeEngine(
            archives: [archived(createIfMissing: false)],
            resolver: resolver
        )

        engine.buildPlan()
        await engine.runPreflight()
        selectFirstSuggestions(engine)
        await engine.restoreAll()

        #expect(tmux.createdSpecs.count == 1)
        #expect((try #require(tmux.createdSpecs.first)).tmux?.createIfMissing == true)
        #expect((try #require(engine.rows.first)).phase == .restored(attached: true))
    }

    @Test func restoreNeverReResolvesAfterLaunching() async throws {
        // The argv is the identity. One batch call at preflight is the only
        // resolver traffic; restore adds none, so a post-restore re-resolve
        // can neither bless a wrong pairing nor false-flag a right one.
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [candidate("aaa-111")]])
        let (engine, _, _) = makeEngine(archives: [archived()], resolver: resolver)

        engine.buildPlan()
        await engine.runPreflight()
        selectFirstSuggestions(engine)
        #expect(resolver.calls.count == 1)

        await engine.restoreSelected()

        #expect(resolver.calls.count == 1)
        #expect((try #require(engine.rows.first)).phase == .restored(attached: true))
    }

    @Test func restoreSelectedAttachesTheSelectedRow() async throws {
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [candidate("aaa-111")]])
        let (engine, adapter, _) = makeEngine(archives: [archived()], resolver: resolver)

        engine.buildPlan()
        await engine.runPreflight()
        selectFirstSuggestions(engine)
        await engine.restoreSelected()

        #expect((try #require(engine.rows.first)).phase == .restored(attached: true))
        #expect(adapter.attachedArchiveIDs == [(try #require(engine.rows.first)).id])
    }

    @Test func retryAdoptsTheAlreadyLiveSessionInsteadOfDuplicating() async throws {
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [candidate("aaa-111")]])
        let (engine, adapter, tmux) = makeEngine(archives: [archived()], resolver: resolver)

        engine.buildPlan()
        await engine.runPreflight()
        selectFirstSuggestions(engine)
        await engine.restoreAll()
        #expect(tmux.createCount(forSessionName: "holy-lane-claude-11111111") == 1)

        await engine.restoreAll()

        #expect(tmux.createCount(forSessionName: "holy-lane-claude-11111111") == 1)
        #expect((try #require(engine.rows.first)).phase == .restored(attached: true))
        #expect(adapter.attachedArchiveIDs.count == 1)
    }

    @Test func liveSessionAtRestoreTimeIsAdoptedNotRecreated() async throws {
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [candidate("aaa-111")]])
        let tmux = FakeTmux()
        tmux.markLive("holy-lane-claude-11111111")
        let (engine, adapter, _) = makeEngine(
            archives: [archived()],
            resolver: resolver,
            tmux: tmux
        )

        engine.buildPlan()
        await engine.runPreflight()
        #expect((try #require(engine.rows.first)).state == .alreadyRestored)
        // A live identity needs no conversation resolution at all.
        #expect(resolver.calls.isEmpty)

        await engine.restoreSelected()

        #expect(tmux.createdSpecs.isEmpty)
        #expect((try #require(engine.rows.first)).phase == .existingAttached(attached: true))
        #expect(adapter.attachedArchiveIDs == [(try #require(engine.rows.first)).id])
    }

    @Test func restoresRunInBoundedBatches() async throws {
        var archives: [HolyArchivedSession] = []
        var candidatesByCwd: [String: [HolyRestoreResolveCandidate]] = [:]
        var directories: Set<String> = []
        for index in 0 ..< 10 {
            let cwd = "/tmp/batch-\(index)"
            archives.append(archived(
                workingDirectory: cwd,
                sessionName: "holy-batch-\(index)"
            ))
            candidatesByCwd[cwd] = [candidate("id-\(index)")]
            directories.insert(cwd)
        }
        let tmux = FakeTmux()
        tmux.createDelayNanoseconds = 30_000_000
        let resolver = FakeBatchResolver(candidatesByCwd: candidatesByCwd)
        let (engine, _, _) = makeEngine(
            archives: archives,
            resolver: resolver,
            tmux: tmux,
            environment: FakeEnvironment(
                existingDirectories: directories,
                availableExecutables: ["claude"]
            )
        )

        engine.buildPlan()
        await engine.runPreflight()
        selectFirstSuggestions(engine)
        await engine.restoreAll()

        #expect(resolver.calls.count == 1)
        #expect(tmux.createdSpecs.count == 10)
        #expect(tmux.maxObservedConcurrentCreates <= HolyRestoreEngine.maxConcurrentRestores)
        #expect(engine.rows.allSatisfy { $0.phase == .restored(attached: true) })
    }

    // MARK: - Ambiguity and honest non-resumes

    @Test func ambiguousRowsAreSkippedUntilACandidateIsPicked() async throws {
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": [
            candidate("aaa", end: Self.lastActivity, preview: "first"),
            candidate("bbb", end: Self.lastActivity - 10, preview: "second"),
        ]])
        let (engine, _, tmux) = makeEngine(archives: [archived()], resolver: resolver)

        engine.buildPlan()
        await engine.runPreflight()
        await engine.restoreAll()
        #expect(tmux.createdSpecs.isEmpty)

        engine.pickCandidates(rowID: (try #require(engine.rows.first)).id, candidateIDs: ["bbb"])
        #expect((try #require(engine.rows.first)).state == .exactResume(providerSessionID: "bbb"))

        await engine.restoreAll()
        #expect(tmux.createdSpecs.count == 1)
        #expect((try #require(tmux.createdSpecs.first)).command == "'claude' '--resume' 'bbb'")
    }

    @Test func missingHistoryRecreatesAnHonestShellNeverAFreshConversation() async throws {
        let resolver = FakeBatchResolver(candidatesByCwd: ["/tmp/lane-a": []])
        let (engine, _, tmux) = makeEngine(archives: [archived()], resolver: resolver)

        engine.buildPlan()
        await engine.runPreflight()
        #expect((try #require(engine.rows.first)).state == .missingHistory)
        await engine.restoreAll()
        #expect(tmux.createdSpecs.isEmpty)
        await engine.recreateShell(rowID: try #require(engine.rows.first?.id))

        #expect(tmux.createdSpecs.count == 1)
        let spec = try #require(tmux.createdSpecs.first)
        #expect(spec.runtime == .shell)
        #expect(spec.command == nil)
        #expect((try #require(engine.rows.first)).phase == .shellRecreated(attached: true))
    }

    @Test func shellRowsRecreateTheExplicitCommandOnlyWithoutTheResolver() async throws {
        let resolver = FakeBatchResolver()
        let (engine, _, tmux) = makeEngine(
            archives: [archived(runtime: .shell, command: "htop", sessionName: "holy-shell-1")],
            resolver: resolver
        )

        engine.buildPlan()
        await engine.runPreflight()
        #expect((try #require(engine.rows.first)).state == .shellOnly)
        await engine.restoreAll()

        #expect(tmux.createdSpecs.count == 1)
        #expect((try #require(tmux.createdSpecs.first)).command == "htop")
        #expect((try #require(tmux.createdSpecs.first)).initialInput == nil)
        #expect(resolver.calls.isEmpty)
    }
}
