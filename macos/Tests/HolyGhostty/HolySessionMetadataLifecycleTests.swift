import Foundation
import Testing
@testable import Ghostty

@Suite(.serialized)
struct HolySessionMetadataLifecycleTests {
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
        discovered.title = "Versova Research"
        discovered.titleUpdatedAtMilliseconds = nil
        let record = HolySessionRecord(launchSpec: saved)
        let readopted = HolySessionSupervisor.readoptedRecordForTesting(archive(record), launchSpec: discovered, updatedAt: .now)
        #expect(readopted.launchSpec.title == "Versova Research")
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
        discovered.title = remote ? "Versova Research" : "Holy Ghostty"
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

    @Test(arguments: [false, true])
    func archiveReadoptionAndRecoveryPreserveNewerEditsAndIdentity(remote: Bool) throws {
        let record = HolySessionRecord(launchSpec: spec(remote: remote), harnessSessionID: "provider-identity")
        // Archive JSON is the lifecycle boundary used by Clear and recovery.
        let archived = try JSONDecoder().decode(HolyArchivedSession.self, from: JSONEncoder().encode(archive(record)))
        var discovered = record.launchSpec
        discovered.title = "Newer title"
        discovered.titleUpdatedAtMilliseconds = 101
        discovered.note = nil
        discovered.noteUpdatedAtMilliseconds = 102
        discovered.isFocused = nil
        discovered.todayPinUpdatedAtMilliseconds = 103
        let merged = HolyTmuxSessionMetadataMerge.resolve(archived.record.launchSpec, from: .stored(in: discovered))
        let readopted = HolySessionSupervisor.readoptedRecordForTesting(
            archived, launchSpec: merged.launchSpec, updatedAt: .now
        )
        #expect(readopted.id == record.id)
        #expect(readopted.effectiveHarnessSessionID == "provider-identity")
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
