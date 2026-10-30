import Foundation
import Testing
@testable import Ghostty

struct HolySessionMetadataLifecycleTests {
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
