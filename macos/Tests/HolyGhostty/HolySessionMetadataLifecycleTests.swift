import Foundation
import Testing
@testable import Ghostty

@Suite(.serialized)
struct HolySessionMetadataLifecycleTests {
    @MainActor
    @Test(arguments: [false, true])
    func fastCensusMergesVersionedEditsAndPreservesUninspectedLaunchFields(remote: Bool) throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        var saved = spec(remote: remote)
        saved.workingDirectory = "/work/holy-ghostty"
        saved.command = "codex resume saved"
        saved.objective = "Keep the existing objective"
        saved.isLead = false
        saved.leadUpdatedAtMilliseconds = 100
        let session = HolySession(record: .init(launchSpec: saved), app: try #require(fixture.host.ghostty.app),
                                  environment: fixture.viewers.environment)
        var discovered = workerDiscovery(remote: remote, title: nil, suffix: "")
        discovered.synchronizedMetadata = .init(
            note: .init(value: "New note", updatedAtMilliseconds: 200, isPresent: true),
            todayPin: .init(value: false, updatedAtMilliseconds: 201, isPresent: true),
            title: .init(value: "New title", updatedAtMilliseconds: 202, isPresent: true),
            lead: .init(value: true, updatedAtMilliseconds: 203, isPresent: true))
        let gitBefore = session.gitSnapshot
        #expect(fixture.store.applyDiscoveredSessionMetadata(discovered, launchSpec: saved, to: session))
        #expect(session.record.launchSpec.title == "New title")
        #expect(session.record.launchSpec.note == "New note")
        #expect(session.record.launchSpec.isFocused != true && session.record.launchSpec.isLead == true)
        #expect(session.record.launchSpec.command == saved.command)
        #expect(session.record.launchSpec.objective == saved.objective)
        #expect(session.record.launchSpec.workingDirectory == saved.workingDirectory)
        #expect(session.gitSnapshot == gitBefore)
        discovered.synchronizedMetadata.note = .init(value: nil, updatedAtMilliseconds: 300, isPresent: true)
        #expect(fixture.store.applyDiscoveredSessionMetadata(discovered, launchSpec: saved, to: session))
        #expect(session.record.launchSpec.note == nil && session.record.launchSpec.noteUpdatedAtMilliseconds == 300)
        discovered.isStale = true
        discovered.synchronizedMetadata.title = .init(value: "Stale view", updatedAtMilliseconds: 999, isPresent: true)
        #expect(!fixture.store.applyDiscoveredSessionMetadata(discovered, launchSpec: saved, to: session))
        #expect(session.record.launchSpec.title == "New title")
    }

    @MainActor
    @Test(arguments: [false, true], ["", "/macos/Sources"])
    func fastWorktreeCensusHealsPlaceholderAndBackfillsItem(remote: Bool, suffix: String) throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let discovered = workerDiscovery(remote: remote, title: "Manna Mn 490160", suffix: suffix)
        var saved = spec(remote: remote)
        saved.title = "Manna Mn 490160"
        saved.titleUpdatedAtMilliseconds = nil
        saved.note = nil
        saved.noteUpdatedAtMilliseconds = nil
        saved.workingDirectory = discovered.workingDirectory
        let launch = fixture.store.discoveredTmuxLaunchSpec(saved, synchronizedMetadata: discovered.synchronizedMetadata)
        #expect(launch.title == "Holy Ghostty" && launch.note == "mn-490160")
        #expect(discovered.displayTitle == "Holy Ghostty")
        let session = HolySession(record: .init(launchSpec: saved), app: try #require(fixture.host.ghostty.app),
                                  environment: fixture.viewers.environment)
        #expect(fixture.store.applyDiscoveredSessionMetadata(discovered, launchSpec: launch, to: session))
        #expect(session.record.launchSpec.title == "Holy Ghostty")
        #expect(session.record.launchSpec.titleUpdatedAtMilliseconds == nil)
        #expect(session.record.launchSpec.note == "mn-490160")
        #expect(session.displayProjectName == "Holy Ghostty")
        #expect(HolySessionRosterOrdering.primaryTitle(for: session) == "Holy Ghostty")
        session.rename(to: "Manna Mn 490160")
        session.setNote(nil)
        let clearedAt = session.record.launchSpec.noteUpdatedAtMilliseconds
        fixture.store.applyDiscoveredSessionMetadata(discovered, launchSpec: launch, to: session)
        #expect(session.record.launchSpec.title == "Manna Mn 490160", "An explicit rename still wins")
        #expect(session.record.launchSpec.note == nil && session.record.launchSpec.noteUpdatedAtMilliseconds == clearedAt)
    }

    @Test func currentCensusTombstonesReplaceRememberedRegistersAndKeepGitDetails() {
        var previous = workerDiscovery(remote: true, title: nil, suffix: "", complete: true)
        previous.synchronizedMetadata.note = .init(value: "Old note", updatedAtMilliseconds: 100, isPresent: true)
        var census = workerDiscovery(remote: true, title: nil, suffix: "")
        census.synchronizedMetadata.note = .init(value: nil, updatedAtMilliseconds: 200, isPresent: true)
        let merged = census.inheritingKnownDetails(from: previous)
        #expect(merged.gitSummary == previous.gitSummary)
        #expect(merged.synchronizedMetadata.note?.value == nil)
        #expect(merged.synchronizedMetadata.note?.updatedAtMilliseconds == 200)
        census.synchronizedMetadata = .empty
        #expect(census.inheritingKnownDetails(from: previous).synchronizedMetadata == .empty)
    }

    private func workerDiscovery(remote: Bool, title: String?, suffix: String, complete: Bool = false) -> HolyDiscoveredTmuxSession {
        let root = "/work/holy-ghostty"
        var row = HolyDiscoveredTmuxSession(
            hostID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            hostLabel: remote ? "Fixture" : "This Mac", hostDestination: remote ? "fixture.invalid" : "localhost",
            tmuxSocketName: nil, sessionName: "manna-worker-mn-490160-abcdef", title: title, runtimeRawValue: "codex",
            objective: nil, workingDirectory: root + "/.dev/worktrees/manna-mn-490160" + suffix,
            bootstrapCommand: nil, taskTitle: nil, taskSource: nil,
            gitSummary: complete ? .init(repositoryRoot: root, branch: "main", isDetachedHead: false,
                aheadCount: 1, behindCount: 0, stagedCount: 0, unstagedCount: 1, untrackedCount: 0, conflictedCount: 0) : nil,
            attachedClientCount: 1, windowCount: 1, discoveredAt: .now)
        row.isMetadataComplete = complete
        if remote {
            row.liveIdentity = .init(socket: "default", serverEpoch: String(repeating: "a", count: 64), sessionID: "$1", created: "10")
        }
        return row
    }

    @MainActor
    @Test func workspaceAttachmentKeepsDiscoveryNameWhenTheHostCarriesAStampedDefault() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        var row = fixture.local("holy-shell-84-shell-9AF3A056", title: "Holy Ghostty")
        row.synchronizedMetadata.title = .init(value: "Shell 84", updatedAtMilliseconds: 200, isPresent: true)
        fixture.server.script(row.id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        let outcome = await fixture.store.restoreDiscoveredSession(row, on: nil)
        let session = try #require(fixture.session(named: row.sessionName))
        #expect(outcome == .restored(sessionID: session.id))
        #expect(session.record.launchSpec.title == "Holy Ghostty")
        #expect(session.record.launchSpec.titleUpdatedAtMilliseconds == nil)
        #expect(session.rosterTitleOverride == "Holy Ghostty")
    }

    @Test(arguments: [false, true])
    func readoptionRepairsAnArchivedDefaultFromTheCurrentDiscoveryName(remote: Bool) {
        var saved = spec(remote: remote)
        saved.title = "Shell 85"
        saved.titleUpdatedAtMilliseconds = 200
        var discovered = saved
        discovered.title = "Acme Research"
        discovered.titleUpdatedAtMilliseconds = nil
        let record = HolySessionRecord(launchSpec: saved)
        let readopted = HolySessionSupervisor.readoptedRecordForTesting(archive(record), launchSpec: discovered, updatedAt: .now)
        #expect(readopted.launchSpec.title == "Acme Research")
        #expect(readopted.launchSpec.titleUpdatedAtMilliseconds == nil)
    }

    @Test(arguments: [false, true])
    func readoptionDoesNotRestoreAStampedDefaultOverAProjectName(remote: Bool) {
        var saved = spec(remote: remote)
        saved.title = "Holy Ghostty"
        saved.titleUpdatedAtMilliseconds = nil
        let original = HolySessionRecord(launchSpec: saved)
        var discovered = saved
        discovered.title = "Shell 84"
        discovered.titleUpdatedAtMilliseconds = 200
        let readopted = HolySessionSupervisor.readoptedRecordForTesting(
            archive(original), launchSpec: discovered, updatedAt: .now
        )
        #expect(readopted.launchSpec.title == "Holy Ghostty")
        #expect(readopted.launchSpec.titleUpdatedAtMilliseconds == nil)
        #expect(readopted.id == original.id)
    }

    @MainActor
    @Test(arguments: [false, true])
    func oneDiscoveryPassRepairsLegacyDefaultWithoutStampingTheProjectName(remote: Bool) async throws {
        let host = try HolyHostsTestHost.shared.get()
        let viewers = HolyHostsViewerScript()
        var saved = spec(remote: remote)
        saved.title = remote ? "Shell 85" : "Shell 84"
        saved.titleUpdatedAtMilliseconds = 200
        saved.note = nil
        saved.noteUpdatedAtMilliseconds = nil
        saved.isFocused = nil
        saved.todayPinUpdatedAtMilliseconds = nil
        if remote {
            saved.tmux?.observedIdentity = .init(socket: "metadata-fixture", serverEpoch: String(repeating: "a", count: 64),
                                                sessionID: "$4", created: "10")
        }
        let session = HolySession(record: .init(launchSpec: saved), app: try #require(host.ghostty.app), environment: viewers.environment)
        // An observed identity admits delivery to the isolated environment.
        var discovered = saved
        discovered.title = remote ? "Acme Research" : "Holy Ghostty"
        discovered.titleUpdatedAtMilliseconds = nil
        let contaminated = HolyTmuxSessionMetadataSnapshot(title: .init(value: saved.title, updatedAtMilliseconds: 200, isPresent: true))
        #expect(session.applyDiscoveredLaunchMetadata(from: discovered, synchronizedMetadata: contaminated, refreshGitSnapshot: false))
        #expect(session.record.launchSpec.title == discovered.title)
        #expect(session.record.launchSpec.titleUpdatedAtMilliseconds == nil)
        #expect(session.rosterTitleOverride == discovered.title)
        #expect(session.metadataSyncIssue == nil)
        #expect(await holyHostsWait(until: { viewers.deliveries.recorded.contains("session-metadata") }))
        session.applyDiscoveredLaunchMetadata(from: discovered, synchronizedMetadata: .empty, refreshGitSnapshot: false)
        #expect(session.record.launchSpec.titleUpdatedAtMilliseconds == nil)
        session.rename(to: "Human rename")
        let stamp = try #require(session.record.launchSpec.titleUpdatedAtMilliseconds)
        session.applyDiscoveredLaunchMetadata(from: discovered, synchronizedMetadata: .empty, refreshGitSnapshot: false)
        #expect(session.record.launchSpec.title == "Human rename")
        #expect(session.record.launchSpec.titleUpdatedAtMilliseconds == stamp)
    }

    private func spec(remote: Bool) -> HolySessionLaunchSpec {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Human title")
        spec.titleUpdatedAtMilliseconds = 100
        spec.note = "Human note"
        spec.noteUpdatedAtMilliseconds = 100
        spec.isFocused = true
        spec.todayPinUpdatedAtMilliseconds = 100
        spec.rosterOrder = 3
        spec.tmux = .init(socketName: "metadata-fixture", sessionName: "session", createIfMissing: false)
        if remote { spec.transport = .init(kind: .ssh, hostLabel: "Fixture", sshDestination: "fixture.invalid") }
        return spec
    }

    private func archive(_ record: HolySessionRecord) -> HolyArchivedSession {
        .init(sourceSessionID: record.id, record: record, phase: .completed, preview: "",
              signals: [], commandTelemetry: .empty, budgetTelemetry: .empty, runtimeTelemetry: .empty,
              gitSnapshot: nil, lastKnownWorkingDirectory: nil, lastActivityAt: record.updatedAt,
              archivedAt: record.updatedAt)
    }

    @Test func remoteTemplateCreatesANewIdentityInsteadOfReusingASavedAttachment() {
        var launch = spec(remote: true)
        launch.tmux?.observedIdentity = .init(socket: "metadata-fixture", serverEpoch: String(repeating: "a", count: 64),
                                             sessionID: "$4", created: "10")
        launch.tmux?.pendingCreateID = UUID()
        let template = launch.normalizedForTemplate
        #expect(template.tmux?.sessionName == nil)
        #expect(template.tmux?.observedIdentity == nil && template.tmux?.pendingCreateID == nil)
        #expect(template.tmux?.createIfMissing == true)
    }

    @Test(arguments: [false, true], [nil, "discovered-identity"] as [String?])
    func archiveReadoptionAndRecoveryPreserveNewerEditsAndIdentity(remote: Bool, discoveredID: String?) throws {
        let record = HolySessionRecord(launchSpec: spec(remote: remote), harnessSessionID: "provider-identity")
        // Archive JSON is the lifecycle boundary used by Clear and recovery.
        let archived = try JSONDecoder().decode(HolyArchivedSession.self, from: JSONEncoder().encode(archive(record)))
        var discovered = record.launchSpec
        discovered.providerSessionID = discoveredID
        discovered.title = "Newer title"
        discovered.titleUpdatedAtMilliseconds = 101
        discovered.note = nil
        discovered.noteUpdatedAtMilliseconds = 102
        discovered.isFocused = nil
        discovered.todayPinUpdatedAtMilliseconds = 103
        let readopted = HolySessionSupervisor.readoptedRecordForTesting(
            archived, launchSpec: discovered, updatedAt: .now
        )
        #expect(readopted.id == record.id)
        #expect(readopted.harnessSessionID == (discoveredID ?? "provider-identity"))
        #expect(readopted.effectiveHarnessSessionID == (discoveredID ?? "provider-identity"))
        #expect(readopted.createdAt == record.createdAt)
        #expect(readopted.launchSpec.transport == record.launchSpec.transport)
        #expect(readopted.launchSpec.title == "Newer title")
        #expect(readopted.launchSpec.titleUpdatedAtMilliseconds == 101)
        #expect(readopted.launchSpec.note == nil)
        #expect(readopted.launchSpec.noteUpdatedAtMilliseconds == 102)
        #expect(readopted.launchSpec.isFocused == nil)
        #expect(readopted.launchSpec.todayPinUpdatedAtMilliseconds == 103)
        #expect(readopted.launchSpec.rosterOrder == 3)
    }

    @Test(arguments: [false, true])
    func harnessDowngradedToFallbackShellClearsArchivedIdentity(remote: Bool) {
        var saved = spec(remote: remote)
        saved.runtime = .codex
        saved.providerSessionID = "provider-identity"
        let record = HolySessionRecord(launchSpec: saved, harnessSessionID: "provider-identity")
        var fallback = saved
        fallback.runtime = .shell
        fallback.providerSessionID = nil
        let readopted = HolySessionSupervisor.readoptedRecordForTesting(
            archive(record), launchSpec: fallback, updatedAt: .now
        )
        #expect(readopted.id == record.id)
        #expect(readopted.launchSpec.runtime == .shell)
        #expect(readopted.harnessSessionID == nil)
        #expect(readopted.effectiveHarnessSessionID == nil)
        #expect(readopted.launchSpec.transport == record.launchSpec.transport)
    }

    @Test(arguments: [false, true])
    func relaunchDraftAndRestartRetainMetadataWithoutInventingAnExpiry(remote: Bool) throws {
        let original = HolySessionRecord(launchSpec: spec(remote: remote))
        let draft = HolySessionDraft(launchSpec: original.launchSpec,
                                    contextualWorkingDirectory: nil, contextualRepositoryRoot: nil)
        let relaunched = HolySessionSupervisor.readoptedRecordForTesting(
            archive(original), launchSpec: draft.launchSpec, updatedAt: .now
        )
        let restarted = try JSONDecoder().decode(HolySessionRecord.self, from: JSONEncoder().encode(relaunched))
        #expect(restarted.id == original.id)
        #expect(restarted.launchSpec.note == original.launchSpec.note)
        #expect(restarted.launchSpec.title == original.launchSpec.title)
        #expect(restarted.launchSpec.titleUpdatedAtMilliseconds == 100)
        #expect(restarted.launchSpec.noteUpdatedAtMilliseconds == 100)
        // The 1970 edit remains pinned: Today is a manual flag, not a date.
        #expect(restarted.launchSpec.isFocused == true)
        #expect(restarted.launchSpec.todayPinUpdatedAtMilliseconds == 100)
        #expect(restarted.launchSpec.rosterOrder == 3)
    }

    @Test func olderJSONDecodesAndTemplatesDoNotInheritSessionProvenance() throws {
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(spec(remote: false))) as? [String: Any])
        json.removeValue(forKey: "titleUpdatedAtMilliseconds")
        json.removeValue(forKey: "rosterOrder")
        let old = try JSONDecoder().decode(HolySessionLaunchSpec.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.titleUpdatedAtMilliseconds == nil)
        #expect(old.rosterOrder == nil)
        #expect(old.note == "Human note")
        let template = spec(remote: false).normalizedForTemplate
        #expect(template.titleUpdatedAtMilliseconds == nil)
        #expect(template.rosterOrder == nil)
        #expect(template.note == nil)
        #expect(template.isFocused == nil)
    }

    @Test(arguments: [false, true])
    func conflictsRetainAllLocalValuesAndIdentifyEveryDisagreement(remote: Bool) {
        let local = spec(remote: remote)
        var other = local
        other.title = "Other title"
        other.note = "Other note"
        other.isFocused = nil
        let result = HolyTmuxSessionMetadataMerge.resolve(local, from: .stored(in: other))
        #expect(result.launchSpec == local)
        #expect(result.conflicts == [.title, .note, .todayPin])
        #expect(result.fieldsToPublish.isEmpty)
    }

    @Test func attachingInReverseDiscoveryOrderRestoresSavedRosterOrder() {
        let records = (0..<4).map { order in
            var launchSpec = spec(remote: order.isMultiple(of: 2))
            launchSpec.rosterOrder = order
            return HolySessionRecord(launchSpec: launchSpec)
        }
        let readopted = records.reversed().map {
            HolySessionSupervisor.readoptedRecordForTesting(archive($0), launchSpec: $0.launchSpec, updatedAt: .now)
        }
        #expect(HolySessionSupervisor.inRosterOrder(readopted).map(\.id) == records.map(\.id))
    }
}
