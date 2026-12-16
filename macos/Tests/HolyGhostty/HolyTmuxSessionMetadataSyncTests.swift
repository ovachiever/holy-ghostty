import Foundation
import Testing
@testable import Ghostty

private let holyTmuxAvailableForSessionMetadataTests: Bool = {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    process.arguments = ["-lc", "command -v tmux >/dev/null 2>&1"]
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    do {
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    } catch {
        return false
    }
}()

@Suite(.serialized)
struct HolyTmuxSessionMetadataSyncTests {
    @Test(arguments: [nil, "", "  ", "default"] as [String?])
    func defaultSocketSupportsEveryRegisterAndRemoteDelivery(socket: String?) throws {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "My worker")
        spec.tmux = .init(socketName: socket, sessionName: "manna-worker-mn-123456", createIfMissing: false)
        spec.titleUpdatedAtMilliseconds = 100
        spec.note = "mn-123456"
        spec.noteUpdatedAtMilliseconds = 101
        spec.isFocused = true
        spec.todayPinUpdatedAtMilliseconds = 102
        spec.isLead = true
        spec.leadUpdatedAtMilliseconds = 103
        spec.parentLead = "antigravity-58fbbcdc545b4e53"
        spec.parentLeadUpdatedAtMilliseconds = 105
        let seen = try #require(HolyAgentSeenState.seen(acknowledgingEventAtMilliseconds: 104,
            at: Date(timeIntervalSince1970: 1), after: nil))
        let payload = try #require(HolyTmuxSessionMetadataPayload(launchSpec: spec))
            .merging(HolyTmuxSessionMetadataPayload(seenState: seen))
        let command = try #require(HolyTmuxSessionMetadataUpdateCommand.command(for: spec, payload: payload))
        let script = try #require(command.arguments.last)
        #expect(script.contains("'tmux' '-L' 'default'"))
        for field in ["title", "note", "today_pin", "lead", "parent_lead", "seen"] {
            #expect(script.contains("@holy_\(field)_v1"))
        }
        #expect(script.contains("[ \"$holy_session_name\" = 'manna-worker-mn-123456' ]"))
        spec.transport = .init(kind: .ssh, hostLabel: "Studio", sshDestination: "studio")
        let remote = try #require(HolyTmuxSessionMetadataUpdateCommand.command(for: spec, payload: payload))
        #expect(remote.remoteSpec == spec && remote.remotePayload == payload)
        spec.tmux?.sessionName = "  "
        #expect(HolyTmuxSessionMetadataUpdateCommand.command(for: spec, payload: payload) == nil)
        spec.tmux = nil
        #expect(HolyTmuxSessionMetadataUpdateCommand.command(for: spec, payload: payload) == nil)
    }

    @Test func timestampedUnsetsClearNotePinAndLeadWithoutPublishingOldValues() {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Old title")
        spec.titleUpdatedAtMilliseconds = 100
        spec.note = "Old note"
        spec.noteUpdatedAtMilliseconds = 100
        spec.isFocused = true
        spec.todayPinUpdatedAtMilliseconds = 100
        spec.isLead = true
        spec.leadUpdatedAtMilliseconds = 100
        spec.parentLead = "old-lead"
        spec.parentLeadUpdatedAtMilliseconds = 100
        let snapshot = HolyTmuxSessionMetadataCodec.decodeSnapshot(
            encodedNote: "", noteUpdatedAt: "200", todayPin: "", todayPinUpdatedAt: "201",
            encodedTitle: Data("New title".utf8).base64EncodedString(), titleUpdatedAt: "202",
            lead: "", leadUpdatedAt: "203", parentLead: "", parentLeadUpdatedAt: "204"
        )
        let merged = HolyTmuxSessionMetadataMerge.resolve(spec, from: snapshot)
        #expect(merged.launchSpec.title == "New title")
        #expect(merged.launchSpec.note == nil && merged.launchSpec.noteUpdatedAtMilliseconds == 200)
        #expect(merged.launchSpec.isFocused != true && merged.launchSpec.todayPinUpdatedAtMilliseconds == 201)
        #expect(merged.launchSpec.isLead == false && merged.launchSpec.leadUpdatedAtMilliseconds == 203)
        #expect(merged.launchSpec.parentLead == nil && merged.launchSpec.parentLeadUpdatedAtMilliseconds == 204)
        #expect(merged.fieldsToPublish.isEmpty && merged.conflicts.isEmpty)
        let absent = HolyTmuxSessionMetadataCodec.decodeSnapshot(
            encodedNote: "", noteUpdatedAt: "", todayPin: "", todayPinUpdatedAt: ""
        )
        #expect(absent == .empty)
    }

    @Test func parentLeadMergesByStampAndKeepsNoneApartFromUntagged() throws {
        func remote(_ value: String, _ stamp: String) -> HolyTmuxSessionMetadataSnapshot {
            HolyTmuxSessionMetadataCodec.decodeSnapshot(
                encodedNote: "", noteUpdatedAt: "", todayPin: "", todayPinUpdatedAt: "",
                parentLead: value, parentLeadUpdatedAt: stamp
            )
        }
        let untagged = HolySessionLaunchSpec.interactiveTmuxShell(title: "Worker")
        #expect(HolyTmuxSessionMetadataMerge.resolve(untagged, from: .empty).fieldsToPublish.isEmpty)
        for token in ["antigravity-58fbbcdc545b4e53", "ses_d8613e73effe43hu5aPKhDjRe5", "none"] {
            let adopted = HolyTmuxSessionMetadataMerge.resolve(untagged, from: remote(token, "100")).launchSpec
            #expect(adopted.parentLead == token && adopted.parentLeadUpdatedAtMilliseconds == 100)
            #expect(HolyTmuxSessionMetadataSnapshot.stored(in: adopted) == remote(token, "100"))
            let payload = try #require(HolyTmuxSessionMetadataPayload(launchSpec: adopted))
            #expect(payload.parentLead == token && payload.parentLeadUpdatedAtMilliseconds == 100)
            let saved = try JSONDecoder().decode(HolySessionLaunchSpec.self, from: JSONEncoder().encode(adopted))
            #expect(saved == adopted)
            #expect(adopted.normalizedForTemplate.parentLead == nil)
            #expect(adopted.normalizedForTemplate.parentLeadUpdatedAtMilliseconds == nil)
        }
        var local = untagged
        local.parentLead = "lead-a"
        local.parentLeadUpdatedAtMilliseconds = 200
        #expect(HolyTmuxSessionMetadataMerge.resolve(local, from: remote("lead-b", "199")).fieldsToPublish == [.parentLead])
        #expect(HolyTmuxSessionMetadataMerge.resolve(local, from: .empty).fieldsToPublish == [.parentLead])
        #expect(HolyTmuxSessionMetadataMerge.resolve(local, from: remote("lead-b", "201")).launchSpec.parentLead == "lead-b")
        let tie = HolyTmuxSessionMetadataMerge.resolve(local, from: remote("lead-b", "200"))
        #expect(tie.conflicts == [.parentLead] && tie.launchSpec.parentLead == "lead-a")

        // A later edit of one field never drops a queued edit of another.
        local.isLead = false
        local.leadUpdatedAtMilliseconds = 300
        let parentOnly = try #require(HolyTmuxSessionMetadataPayload(launchSpec: local, includeLead: false))
        let leadOnly = try #require(HolyTmuxSessionMetadataPayload(launchSpec: local, includeParentLead: false))
        #expect(leadOnly.parentLead == nil)
        #expect(parentOnly.merging(leadOnly) == HolyTmuxSessionMetadataPayload(launchSpec: local))
    }

    @Test(arguments: ["lead one", "lead;kill", "lead}", "#{pid}", "lead\n", "lëad", String(repeating: "a", count: 129)])
    func invalidParentLeadTokensFailClosed(token: String) {
        #expect(!HolyTmuxSessionMetadataCodec.isValidParentLead(token))
        let remote = HolyTmuxSessionMetadataCodec.decodeSnapshot(
            encodedNote: "", noteUpdatedAt: "", todayPin: "", todayPinUpdatedAt: "",
            parentLead: token, parentLeadUpdatedAt: "500"
        )
        #expect(remote.parentLead?.isValid == false && remote.parentLead?.value == .some(nil))
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Worker")
        spec.parentLead = "lead-a"
        spec.parentLeadUpdatedAtMilliseconds = 100
        let resolved = HolyTmuxSessionMetadataMerge.resolve(spec, from: remote)
        #expect(resolved.conflicts == [.parentLead] && resolved.launchSpec.parentLead == "lead-a")
        spec.parentLead = token
        #expect(HolyTmuxSessionMetadataPayload(launchSpec: spec) == nil)
    }

    @Test func creationStampsTheParentLeadBesideItsTimestamp() throws {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Worker")
        spec.tmux?.sessionName = "holy-worker-fixture"
        spec.tmux?.socketName = "holy-metadata-fixture"
        let untagged = HolyTmuxCommandBuilder.surfaceConfiguration(for: spec).command ?? ""
        #expect(!untagged.contains("@holy_parent_lead_v1"))
        spec.parentLead = "none"
        spec.parentLeadUpdatedAtMilliseconds = 1_784_555_000_126
        let command = try #require(HolyTmuxCommandBuilder.surfaceConfiguration(for: spec).command)
        #expect(command.contains("@holy_parent_lead_v1"))
        #expect(command.contains("@holy_parent_lead_updated_at_v1"))
        #expect(command.contains("1784555000126"))
    }

    @Test(arguments: ["Manna Mn 78b91f", "manna-mn-78b91f", "manna-worker-mn-78b91f-abcdef"])
    func workerPlaceholdersRemainExplicitlyRenamable(title: String) {
        #expect(HolyTmuxSessionTitle.isMannaWorkerPlaceholder(title))
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: title)
        #expect(!HolyTmuxSessionTitle.isUserAuthored(in: spec))
        spec.titleUpdatedAtMilliseconds = 123
        #expect(HolyTmuxSessionTitle.isUserAuthored(in: spec))
    }

    @Test(arguments: ["Shell 84", "Shell", "Claude", "Codex", "OpenCode",
                      "holy-shell-84-shell-9AF3A056", "Holy Ghostty", "/work/project"])
    func automaticTitlesNeverAcquirePublishAuthority(title: String) {
        let spec = HolySessionLaunchSpec.interactiveTmuxShell(title: title)
        let resolved = HolyTmuxSessionMetadataMerge.resolve(spec, from: .empty)
        #expect(resolved.launchSpec.title == title)
        #expect(resolved.launchSpec.titleUpdatedAtMilliseconds == nil)
        #expect(!resolved.fieldsToPublish.contains(.title))
        #expect(HolyTmuxSessionMetadataPayload(launchSpec: resolved.launchSpec) == nil)
    }

    @Test(arguments: ["Shell 84", "Shell 85", "holy-shell-84-shell-9AF3A056"])
    func stampedGeneratedTitlesStayRenamableAndCannotReplaceDiscoveredNames(title: String) {
        let remote = HolyTmuxSessionMetadataSnapshot(title: .init(value: title, updatedAtMilliseconds: 200, isPresent: true))
        let stamps: [Int64?] = [nil, 100]
        for localTitle in [title, "Holy Ghostty"] {
            for stamp in stamps {
                var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: localTitle)
                spec.titleUpdatedAtMilliseconds = stamp
                let resolved = HolyTmuxSessionMetadataMerge.resolve(spec, from: remote)
                #expect(resolved.launchSpec.title == localTitle)
                #expect(resolved.launchSpec.titleUpdatedAtMilliseconds == (localTitle == title ? nil : stamp))
                #expect(resolved.conflicts.isEmpty)
                #expect(!resolved.fieldsToPublish.contains(.title))
                #expect(resolved.titleRepair?.updatedAtMilliseconds == 200)
            }
        }
    }

    @Test func explicitRenameWinsAnUnstampedDiscoveryNameAndRepublishesToAnEmptyHost() {
        let automatic = HolySessionLaunchSpec.interactiveTmuxShell(title: "Holy Ghostty")
        let remote = HolyTmuxSessionMetadataSnapshot(title: .init(value: "My chosen title", updatedAtMilliseconds: 300, isPresent: true))
        let adopted = HolyTmuxSessionMetadataMerge.resolve(automatic, from: remote)
        #expect(adopted.launchSpec.title == "My chosen title")
        #expect(adopted.launchSpec.titleUpdatedAtMilliseconds == 300)
        #expect(adopted.conflicts.isEmpty)
        let republished = HolyTmuxSessionMetadataMerge.resolve(adopted.launchSpec, from: .empty)
        #expect(republished.fieldsToPublish == [.title])
        #expect(republished.launchSpec.titleUpdatedAtMilliseconds == 300)
    }

    @Test func invalidTitleStillConflictsAndLegacyDefaultCannotProduceAnEditPayload() {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Shell 84")
        spec.titleUpdatedAtMilliseconds = 200
        #expect(HolyTmuxSessionMetadataPayload(launchSpec: spec) == nil)
        #expect(HolyTmuxSessionMetadataSnapshot.stored(in: spec).title == nil)
        let invalid = HolyTmuxSessionMetadataSnapshot(title: .init(value: "", updatedAtMilliseconds: nil, isPresent: true, isValid: false))
        let resolved = HolyTmuxSessionMetadataMerge.resolve(spec, from: invalid)
        #expect(resolved.conflicts == [.title])
        #expect(resolved.titleRepair == nil)
    }

    @Test func pendingRepairAndRenameCoalesceWithoutLosingOtherFields() throws {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "My title")
        spec.titleUpdatedAtMilliseconds = 300
        spec.note = "keep this note"
        spec.noteUpdatedAtMilliseconds = 301
        let edit = try #require(HolyTmuxSessionMetadataPayload(launchSpec: spec))
        let repair = try #require(HolyTmuxSessionTitleRepair(.init(value: "Shell 84", updatedAtMilliseconds: 200, isPresent: true)))
        let reset = try #require(HolyTmuxSessionMetadataPayload(launchSpec: spec, includeNote: false, includeTodayPin: false, repairingTitle: repair))
        let resetting = edit.merging(reset)
        #expect(resetting.encodedTitle == nil && resetting.titleUpdatedAtMilliseconds == nil)
        #expect(resetting.titleRepair == repair)
        #expect(resetting.encodedNote == edit.encodedNote)
        let renamed = resetting.merging(edit)
        #expect(renamed.titleRepair == nil)
        #expect(renamed.encodedTitle == edit.encodedTitle)
        #expect(renamed.titleUpdatedAtMilliseconds == 300)
    }

    @Test(.enabled(if: holyTmuxAvailableForSessionMetadataTests))
    func generatedTitleRepairClearsExactlyTheObservedRegisterAndPreservesNewRenames() throws {
        let socket = "holy-title-repair-\(UUID().uuidString.prefix(8))"
        try #require(runShell("tmux -L \(socket) new-session -d -s fixture '/bin/sleep 60'") == 0)
        defer { _ = runShell("tmux -L \(socket) kill-server") }
        let encoded = try #require(HolyTmuxSessionMetadataCodec.encodeNote("Shell 84"))
        try #require(runShell("tmux -L \(socket) set-option -t fixture @holy_title_v1 \(encoded)") == 0)
        try #require(runShell("tmux -L \(socket) set-option -t fixture @holy_title_updated_at_v1 200") == 0)
        try #require(runShell("tmux -L \(socket) set-option -t fixture @holy_note_v1 aGVsbG8=") == 0)
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Holy Ghostty")
        spec.tmux = .init(socketName: socket, sessionName: "fixture", createIfMissing: false)
        let repair = try #require(HolyTmuxSessionTitleRepair(.init(value: "Shell 84", updatedAtMilliseconds: 200, isPresent: true)))
        let payload = try #require(HolyTmuxSessionMetadataPayload(launchSpec: spec, repairingTitle: repair))
        let command = try #require(HolyTmuxSessionMetadataUpdateCommand.command(for: spec, payload: payload))
        #expect(command.run())
        #expect(command.run(), "repair is idempotent")
        #expect(runShellOutput("tmux -L \(socket) show-options -qv -t fixture @holy_title_v1") == "")
        #expect(runShellOutput("tmux -L \(socket) show-options -qv -t fixture @holy_title_updated_at_v1") == "")
        #expect(runShellOutput("tmux -L \(socket) show-options -qv -t fixture @holy_note_v1") == "aGVsbG8=")
        spec.title = "Human rename"
        spec.titleUpdatedAtMilliseconds = 300
        let editPayload = try #require(HolyTmuxSessionMetadataPayload(launchSpec: spec))
        let edit = try #require(HolyTmuxSessionMetadataUpdateCommand.command(for: spec, payload: editPayload))
        #expect(edit.run())
        #expect(!command.run(), "a delayed repair must not erase a newer rename")
        #expect(runShellOutput("tmux -L \(socket) show-options -qv -t fixture @holy_title") == "Human rename")
        #expect(runShellOutput("tmux -L \(socket) show-options -qv -t fixture @holy_title_updated_at_v1") == "300")
    }

    @Test func multilineEmojiNoteEncodingRoundTripsByteExactly() throws {
        let note = "First line\nSecond line 👻\nCompass: 🧭"
        let encoded = try #require(HolyTmuxSessionMetadataCodec.encodeNote(note))

        #expect(Data(base64Encoded: encoded) == Data(note.utf8))
        #expect(HolyTmuxSessionMetadataCodec.decodeNote(encoded) == .value(note))
    }

    @Test func deletionEncodingIsDistinctFromAbsentAndOversizeFailsClosed() {
        #expect(HolyTmuxSessionMetadataCodec.encodeNote(nil) == "")
        #expect(HolyTmuxSessionMetadataCodec.decodeNote("") == .value(nil))
        #expect(HolyTmuxSessionMetadataCodec.decodeNote("%%%not-base64%%") == .invalid)

        let oversized = String(repeating: "é", count: 2_049)
        #expect(Data(oversized.utf8).count == 4_098)
        #expect(HolyTmuxSessionMetadataCodec.encodeNote(oversized) == nil)
    }

    @Test func strictlyNewerRemoteValueWinsAndKeepsItsStamp() {
        let local = HolyTmuxSessionMetadataField(
            value: "local",
            updatedAtMilliseconds: 100,
            isPresent: true
        )
        let remote = HolyTmuxSessionMetadataField(
            value: "remote",
            updatedAtMilliseconds: 101,
            isPresent: true
        )

        #expect(
            HolyTmuxSessionMetadataMerge.action(local: local, remote: remote)
                == .applyRemote(value: "remote", updatedAtMilliseconds: 101)
        )
    }

    @Test func olderRemoteValueRepublishesNewerLocalValue() {
        let local = HolyTmuxSessionMetadataField(
            value: "local",
            updatedAtMilliseconds: 200,
            isPresent: true
        )
        let remote = HolyTmuxSessionMetadataField(
            value: "remote",
            updatedAtMilliseconds: 199,
            isPresent: true
        )

        #expect(HolyTmuxSessionMetadataMerge.action(local: local, remote: remote) == .publishLocal)
    }

    @Test func equalOrTimestampLessRemoteNeverClobbersLocalValue() {
        let local = HolyTmuxSessionMetadataField(
            value: "local",
            updatedAtMilliseconds: 300,
            isPresent: true
        )
        let equalRemote = HolyTmuxSessionMetadataField(
            value: "different",
            updatedAtMilliseconds: 300,
            isPresent: true
        )
        let timestampLessRemote = HolyTmuxSessionMetadataField(
            value: "different",
            updatedAtMilliseconds: nil,
            isPresent: true
        )

        #expect(HolyTmuxSessionMetadataMerge.action(local: local, remote: equalRemote) == .conflict)
        #expect(HolyTmuxSessionMetadataMerge.action(local: local, remote: timestampLessRemote) == .conflict)
    }

    @Test func absentRemoteSelfHealsLocalButDoesNotManufactureBlankState() {
        let localNote = HolyTmuxSessionMetadataField(
            value: Optional("legacy local note"),
            updatedAtMilliseconds: nil,
            isPresent: true
        )
        let blankLocal = HolyTmuxSessionMetadataField<String?>(
            value: nil,
            updatedAtMilliseconds: nil,
            isPresent: false
        )

        #expect(HolyTmuxSessionMetadataMerge.action(local: localNote, remote: nil) == .publishLocal)
        #expect(HolyTmuxSessionMetadataMerge.action(local: blankLocal, remote: nil) == .keepLocal)
    }

    @Test func newerDeletionClearsWhileAbsentOptionDoesNot() {
        let local = HolyTmuxSessionMetadataField<String?>(
            value: "keep me",
            updatedAtMilliseconds: 400,
            isPresent: true
        )
        let deletion = HolyTmuxSessionMetadataField<String?>(
            value: nil,
            updatedAtMilliseconds: 401,
            isPresent: true
        )

        #expect(
            HolyTmuxSessionMetadataMerge.action(local: local, remote: deletion)
                == .applyRemote(value: nil, updatedAtMilliseconds: 401)
        )
        #expect(HolyTmuxSessionMetadataMerge.action(local: local, remote: nil) == .publishLocal)
    }

    @Test func emptyLocalStateAdoptsVersionedRemotePin() {
        let local = HolyTmuxSessionMetadataField(
            value: false,
            updatedAtMilliseconds: nil,
            isPresent: false
        )
        let remote = HolyTmuxSessionMetadataField(
            value: true,
            updatedAtMilliseconds: 500,
            isPresent: true
        )

        #expect(
            HolyTmuxSessionMetadataMerge.action(local: local, remote: remote)
                == .applyRemote(value: true, updatedAtMilliseconds: 500)
        )
    }

    @Test func localEditStampIsMonotonicWithinOneMillisecond() {
        #expect(HolyTmuxSessionMetadataClock.next(nowMilliseconds: 700, after: nil) == 700)
        #expect(HolyTmuxSessionMetadataClock.next(nowMilliseconds: 700, after: 700) == 701)
        #expect(HolyTmuxSessionMetadataClock.next(nowMilliseconds: 699, after: 700) == 701)
    }

    @Test func deliveryCoalescesPendingFieldsWithoutRepublishingDeliveredFields() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        var launchSpec = HolySessionLaunchSpec.interactiveTmuxShell()
        launchSpec.note = "first"
        launchSpec.noteUpdatedAtMilliseconds = 710
        launchSpec.isFocused = true
        launchSpec.todayPinUpdatedAtMilliseconds = 711
        let note = try #require(
            HolyTmuxSessionMetadataPayload(
                launchSpec: launchSpec,
                includeNote: true,
                includeTodayPin: false
            )
        )
        let pin = try #require(
            HolyTmuxSessionMetadataPayload(
                launchSpec: launchSpec,
                includeNote: false,
                includeTodayPin: true
            )
        )
        let sharedSeen = try #require(HolyAgentSeenState.seen(
            acknowledgingEventAtMilliseconds: 709,
            at: start,
            after: nil
        ))
        let seen = HolyTmuxSessionMetadataPayload(seenState: sharedSeen)

        var state = HolyTmuxSessionMetadataDeliveryState()
        state.request(note)
        let firstValue = state.beginAttempt(now: start)
        let first = try #require(firstValue)
        state.request(pin)
        state.request(seen)
        state.complete(first, succeeded: false, now: start)

        #expect(state.beginAttempt(now: start.addingTimeInterval(0.5)) == nil)
        let combinedValue = state.beginAttempt(now: start.addingTimeInterval(1.1))
        let combined = try #require(combinedValue)
        #expect(combined.payload.encodedNote == note.encodedNote)
        #expect(combined.payload.todayPin == true)
        #expect(combined.payload.seenStateWireValue == sharedSeen.wireValue)
        state.complete(combined, succeeded: true, now: start.addingTimeInterval(1.1))

        launchSpec.note = "second"
        launchSpec.noteUpdatedAtMilliseconds = 712
        let secondNote = try #require(
            HolyTmuxSessionMetadataPayload(
                launchSpec: launchSpec,
                includeNote: true,
                includeTodayPin: false
            )
        )
        state.request(secondNote)
        let nextValue = state.beginAttempt(now: start.addingTimeInterval(2))
        let next = try #require(nextValue)
        #expect(next.payload.encodedNote == secondNote.encodedNote)
        #expect(next.payload.todayPin == nil)
        #expect(next.payload.seenStateWireValue == nil)
    }

    @Test func commandFailsClosedWithoutExactStoredIdentityAndBoundsRemoteSSH() throws {
        var launchSpec = HolySessionLaunchSpec.interactiveTmuxShell()
        launchSpec.note = "hello"
        launchSpec.noteUpdatedAtMilliseconds = 800
        launchSpec.tmux = .init(socketName: "holy", sessionName: "metadata-session", createIfMissing: false)
        let payload = try #require(HolyTmuxSessionMetadataPayload(launchSpec: launchSpec))
        let localCommand = try #require(
            HolyTmuxSessionMetadataUpdateCommand.command(for: launchSpec, payload: payload)
        )
        let localScript = try #require(localCommand.arguments.last)

        #expect(localScript.contains("unset TMUX TMUX_PANE TMUX_TMPDIR"))
        #expect(localScript.contains("'display-message' '-p' '-t' 'metadata-session' '#{session_id}'"))
        #expect(localScript.contains("[ \"$holy_session_name\" = 'metadata-session' ]"))
        #expect(localScript.contains("'-t' \"$holy_session_id\""))
        #expect(localScript.contains("if-shell -F"))
        #expect(localScript.contains("@holy_note_v1"))
        #expect(localScript.contains("@holy_note_updated_at_v1 800"))
        #expect(localScript.contains("HOLY_METADATA_CONFLICT"))

        let sharedSeen = try #require(HolyAgentSeenState.seen(
            acknowledgingEventAtMilliseconds: 799,
            at: Date(timeIntervalSince1970: 1),
            after: nil
        ))
        let seenPayload = HolyTmuxSessionMetadataPayload(seenState: sharedSeen)
        let seenCommand = try #require(
            HolyTmuxSessionMetadataUpdateCommand.command(for: launchSpec, payload: seenPayload)
        )
        let seenScript = try #require(seenCommand.arguments.last)
        #expect(seenScript.contains("'@holy_seen_v1' 'v1|seen|799|1000'"))

        var missingName = launchSpec
        missingName.tmux?.sessionName = nil
        #expect(HolyTmuxSessionMetadataUpdateCommand.command(for: missingName, payload: payload) == nil)

        var missingSocket = launchSpec
        missingSocket.tmux?.socketName = nil
        let defaultCommand = try #require(HolyTmuxSessionMetadataUpdateCommand.command(for: missingSocket, payload: payload))
        #expect(defaultCommand.arguments.last?.contains("'tmux' '-L' 'default'") == true)

        var remote = launchSpec
        remote.transport = .init(kind: .ssh, hostLabel: "Studio", sshDestination: "studio")
        let remoteCommand = try #require(
            HolyTmuxSessionMetadataUpdateCommand.command(for: remote, payload: payload)
        )
        #expect(remoteCommand.arguments.isEmpty)
        #expect(remoteCommand.remoteSpec == remote)
        #expect(remoteCommand.remotePayload == payload)

    }

    @Test(.enabled(if: holyTmuxAvailableForSessionMetadataTests))
    func realTmuxCommandRejectsPrefixOnlySessionMatch() throws {
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let socketName = "hmf-\(suffix.prefix(12))"
        let expectedName = "metadata-\(suffix.prefix(8))"
        let actualName = "\(expectedName)-other"
        #expect(
            runShell(
                "tmux -L \(socketName) -f /dev/null new-session -d "
                    + "-s \(actualName) 'sleep 30'"
            ) == 0
        )
        defer {
            _ = runShell("tmux -L \(socketName) kill-server >/dev/null 2>&1 || true")
            try? FileManager.default.removeItem(atPath: "/tmp/tmux-\(getuid())/\(socketName)")
        }

        var launchSpec = HolySessionLaunchSpec.interactiveTmuxShell()
        launchSpec.note = "must not land on a prefix match"
        launchSpec.noteUpdatedAtMilliseconds = 900
        launchSpec.tmux = .init(
            socketName: socketName,
            sessionName: expectedName,
            createIfMissing: false
        )
        let payload = try #require(HolyTmuxSessionMetadataPayload(launchSpec: launchSpec))
        let command = try #require(
            HolyTmuxSessionMetadataUpdateCommand.command(for: launchSpec, payload: payload)
        )

        #expect(!command.run())
        #expect(
            runShellOutput(
                "tmux -L \(socketName) show-options -qv -t \(actualName) @holy_note_v1"
            ) == ""
        )
    }

    @Test(.enabled(if: holyTmuxAvailableForSessionMetadataTests))
    func realTmuxPTYRoundTripsVersionedNoteAndPinThroughDiscovery() async throws {
        let previousDatabase = getenv("HOLY_HOST_STATE_DATABASE").map { String(cString: $0) }
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("holy-metadata-\(UUID()).sqlite3")
        setenv("HOLY_HOST_STATE_DATABASE", database.path, 1)
        defer {
            if let previousDatabase {
                setenv("HOLY_HOST_STATE_DATABASE", previousDatabase, 1)
            } else {
                unsetenv("HOLY_HOST_STATE_DATABASE")
            }
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: database.path + suffix) }
        }
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let socketName = "hms-\(suffix.prefix(12))"
        let sessionName = "metadata-\(suffix.prefix(12))"
        let captureURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-metadata-pty-\(suffix).typescript")
        defer { try? FileManager.default.removeItem(at: captureURL) }

        #expect(
            runShell(
                "unset TMUX TMUX_PANE TMUX_TMPDIR; "
                    + "tmux -L \(socketName) -f /dev/null new-session -d -s \(sessionName) 'sleep 30'"
            ) == 0
        )
        defer {
            _ = runShell("tmux -L \(socketName) kill-server >/dev/null 2>&1 || true")
            try? FileManager.default.removeItem(atPath: "/tmp/tmux-\(getuid())/\(socketName)")
        }

        let attach = Process()
        attach.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        let tmuxExecutable = try #require(runShellOutput("command -v tmux"))
        attach.arguments = [
            "-q", "-F", captureURL.path,
            tmuxExecutable, "-L", socketName,
            "attach-session", "-t", sessionName,
        ]
        var attachEnvironment = ProcessInfo.processInfo.environment
        attachEnvironment.removeValue(forKey: "TMUX")
        attachEnvironment.removeValue(forKey: "TMUX_PANE")
        attachEnvironment.removeValue(forKey: "TMUX_TMPDIR")
        attachEnvironment["TERM"] = "xterm-256color"
        attach.environment = attachEnvironment
        attach.standardInput = Pipe()
        attach.standardOutput = Pipe()
        attach.standardError = Pipe()
        try attach.run()
        defer {
            if attach.isRunning { attach.terminate() }
        }

        #expect(try waitUntil(timeout: 3) {
            runShellOutput("tmux -L \(socketName) list-clients -F '#{client_name}'")?.isEmpty == false
        })

        let note = "Cross-host line one\nline two 👻🧭"
        var launchSpec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Metadata Roundtrip")
        launchSpec.titleUpdatedAtMilliseconds = 1_784_555_000_125
        launchSpec.note = note
        launchSpec.noteUpdatedAtMilliseconds = 1_784_555_000_123
        launchSpec.isFocused = true
        launchSpec.todayPinUpdatedAtMilliseconds = 1_784_555_000_124
        launchSpec.parentLead = "58fbbcdc-545b-4e53-a8ee-b44668ec94b7"
        launchSpec.parentLeadUpdatedAtMilliseconds = 1_784_555_000_126
        launchSpec.tmux = .init(
            socketName: socketName,
            sessionName: sessionName,
            createIfMissing: false
        )
        let payload = try #require(HolyTmuxSessionMetadataPayload(launchSpec: launchSpec))
        let command = try #require(
            HolyTmuxSessionMetadataUpdateCommand.command(for: launchSpec, payload: payload)
        )
        #expect(command.run())

        let sharedSeen = try #require(HolyAgentSeenState.seen(
            acknowledgingEventAtMilliseconds: 1_784_555_000_122,
            at: Date(timeIntervalSince1970: 1_784_555_001),
            after: nil
        ))
        let seenCommand = try #require(HolyTmuxSessionMetadataUpdateCommand.command(
            for: launchSpec,
            payload: HolyTmuxSessionMetadataPayload(seenState: sharedSeen)
        ))
        #expect(seenCommand.run())

        #expect(
            runShellOutput("tmux -L \(socketName) show-options -qv -t '\(sessionName)' @holy_note_v1")
                == HolyTmuxSessionMetadataCodec.encodeNote(note)
        )
        #expect(
            runShellOutput("tmux -L \(socketName) show-options -qv -t '\(sessionName)' @holy_note_updated_at_v1")
                == "1784555000123"
        )
        #expect(
            runShellOutput("tmux -L \(socketName) show-options -qv -t '\(sessionName)' @holy_today_pin_v1") == "1"
        )
        #expect(
            runShellOutput("tmux -L \(socketName) show-options -qv -t '\(sessionName)' @holy_today_pin_updated_at_v1")
                == "1784555000124"
        )
        #expect(
            runShellOutput("tmux -L \(socketName) show-options -qv -t '\(sessionName)' @holy_seen_v1")
                == sharedSeen.wireValue
        )

        let endpoint = HolyTmuxAgentStateEndpoint(
            hostID: UUID(),
            hostLabel: "This Mac",
            location: .local,
            socketName: socketName
        )
        let stateObservations = try await HolyTmuxAgentStateMonitor.shared.read(endpoint: endpoint)
        #expect(stateObservations.values.first?.seenState == sharedSeen)

        _ = runShellOutput("tmux -L \(socketName) set-option -p -t '\(sessionName)' @holy_model_label gemini-4-carbon-high")
        _ = runShellOutput("tmux -L \(socketName) set-option -p -t '\(sessionName)' @holy_model_source gemini")

        let sessions = try await HolyRemoteTmuxDiscoveryService.shared
            .discoverLocalSessionsThrowing(
                hostID: UUID(),
                hostLabel: "This Mac",
                tmuxSocketName: socketName,
                timeout: 3,
                includeHiddenSessions: true
            )
        let discovered = try #require(sessions.first)
        #expect(discovered.sessionName == sessionName)
        #expect(discovered.synchronizedMetadata.title?.value == "Metadata Roundtrip")
        #expect(discovered.synchronizedMetadata.title?.updatedAtMilliseconds == 1_784_555_000_125)
        #expect(discovered.synchronizedMetadata.note?.value == note)
        #expect(discovered.synchronizedMetadata.note?.updatedAtMilliseconds == 1_784_555_000_123)
        #expect(discovered.synchronizedMetadata.todayPin?.value == true)
        #expect(discovered.synchronizedMetadata.todayPin?.updatedAtMilliseconds == 1_784_555_000_124)
        #expect(discovered.synchronizedMetadata.parentLead?.value == "58fbbcdc-545b-4e53-a8ee-b44668ec94b7")
        #expect(discovered.synchronizedMetadata.parentLead?.updatedAtMilliseconds == 1_784_555_000_126)
        #expect(discovered.synchronizedMetadata.modelLabel == "gemini-4-carbon-high")
        #expect(discovered.synchronizedMetadata.modelSource == "gemini")

        // A delayed client must not undo the edit that reached the host first.
        var stale = launchSpec
        stale.note = "stale row"
        stale.noteUpdatedAtMilliseconds = launchSpec.noteUpdatedAtMilliseconds! - 1
        let stalePayload = try #require(HolyTmuxSessionMetadataPayload(launchSpec: stale))
        let staleCommand = try #require(HolyTmuxSessionMetadataUpdateCommand.command(for: stale, payload: stalePayload))
        let staleSucceeded = staleCommand.run()
        #expect(!staleSucceeded)
        #expect(runShellOutput("tmux -L \(socketName) show-options -qv -t '\(sessionName)' @holy_note_v1")
            == HolyTmuxSessionMetadataCodec.encodeNote(note))

        stale.noteUpdatedAtMilliseconds = launchSpec.noteUpdatedAtMilliseconds
        let conflictPayload = try #require(HolyTmuxSessionMetadataPayload(launchSpec: stale))
        let conflictCommand = try #require(HolyTmuxSessionMetadataUpdateCommand.command(for: stale, payload: conflictPayload))
        let conflictSucceeded = conflictCommand.run()
        #expect(!conflictSucceeded)

        _ = runShell("tmux -L \(socketName) kill-server >/dev/null 2>&1 || true")
        #expect(try waitUntil(timeout: 3) { !attach.isRunning })
    }

    private func runShell(_ script: String) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", "unset TMUX TMUX_PANE TMUX_TMPDIR; \(script)"]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }

    private func runShellOutput(_ script: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", "unset TMUX TMUX_PANE TMUX_TMPDIR; \(script)"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return String(
                data: output.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            )?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }

    private func waitUntil(
        timeout: TimeInterval,
        condition: () throws -> Bool
    ) throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try condition() { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return try condition()
    }
}
