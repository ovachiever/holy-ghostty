import Darwin
import Foundation

enum HolyTmuxDecodedNote: Equatable, Sendable {
    case value(String?)
    case invalid
}

enum HolyTmuxSessionMetadataCodec {
    static let maximumNoteUTF8Bytes = 4_096
    /// The wire limit `HolyHarnessSessionIdentity` already puts on an identity.
    static let maximumParentLeadUTF8Bytes = 128

    /// A parent Lead token travels as plain ASCII, so anything outside this
    /// set fails closed instead of reaching a tmux format or a shell.
    static func isValidParentLead(_ token: String) -> Bool {
        (1...maximumParentLeadUTF8Bytes).contains(token.utf8.count) && token.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "_"),
                 UInt8(ascii: ":"), UInt8(ascii: "-"):
                return true
            default:
                return false
            }
        }
    }

    static func encodeNote(_ note: String?) -> String? {
        guard let note else { return "" }
        let data = Data(note.utf8)
        guard data.count <= maximumNoteUTF8Bytes else { return nil }
        return data.base64EncodedString()
    }

    static func decodeNote(_ encodedNote: String) -> HolyTmuxDecodedNote {
        guard let data = Data(base64Encoded: encodedNote),
              data.count <= maximumNoteUTF8Bytes,
              let decoded = String(data: data, encoding: .utf8) else {
            return .invalid
        }
        return .value(decoded.isEmpty ? nil : decoded)
    }

    static func decodeSnapshot(
        encodedNote: String,
        noteUpdatedAt: String,
        todayPin: String,
        todayPinUpdatedAt: String,
        encodedTitle: String = "",
        titleUpdatedAt: String = "",
        lead: String = "",
        leadUpdatedAt: String = "",
        parentLead: String = "",
        parentLeadUpdatedAt: String = ""
    ) -> HolyTmuxSessionMetadataSnapshot {
        let noteWasPresent = !encodedNote.isEmpty || !noteUpdatedAt.isEmpty
        let note: HolyTmuxSessionMetadataField<String?>?
        if noteWasPresent {
            switch decodeNote(encodedNote) {
            case let .value(value):
                note = .init(
                    value: value,
                    updatedAtMilliseconds: timestamp(from: noteUpdatedAt),
                    isPresent: true
                )
            case .invalid:
                note = .init(
                    value: nil,
                    updatedAtMilliseconds: nil,
                    isPresent: true,
                    isValid: false
                )
            }
        } else {
            note = nil
        }

        let todayPinWasPresent = !todayPin.isEmpty || !todayPinUpdatedAt.isEmpty
        let decodedTodayPin: HolyTmuxSessionMetadataField<Bool>?
        if todayPinWasPresent {
            switch todayPin {
            case "1":
                decodedTodayPin = .init(
                    value: true,
                    updatedAtMilliseconds: timestamp(from: todayPinUpdatedAt),
                    isPresent: true
                )
            case "0", "":
                decodedTodayPin = .init(
                    value: false,
                    updatedAtMilliseconds: timestamp(from: todayPinUpdatedAt),
                    isPresent: true
                )
            default:
                decodedTodayPin = .init(
                    value: false,
                    updatedAtMilliseconds: nil,
                    isPresent: true,
                    isValid: false
                )
            }
        } else {
            decodedTodayPin = nil
        }

        var snapshot = HolyTmuxSessionMetadataSnapshot(note: note, todayPin: decodedTodayPin)
        if !encodedTitle.isEmpty || !titleUpdatedAt.isEmpty {
            if case let .value(title) = decodeNote(encodedTitle), let title {
                snapshot.title = .init(
                    value: title,
                    updatedAtMilliseconds: timestamp(from: titleUpdatedAt),
                    isPresent: true
                )
            } else {
                snapshot.title = .init(value: "", updatedAtMilliseconds: nil, isPresent: true, isValid: false)
            }
        }
        if !lead.isEmpty || !leadUpdatedAt.isEmpty {
            switch lead {
            case "1":
                snapshot.lead = .init(
                    value: true,
                    updatedAtMilliseconds: timestamp(from: leadUpdatedAt),
                    isPresent: true
                )
            case "0", "":
                snapshot.lead = .init(
                    value: false,
                    updatedAtMilliseconds: timestamp(from: leadUpdatedAt),
                    isPresent: true
                )
            default:
                snapshot.lead = .init(
                    value: false,
                    updatedAtMilliseconds: nil,
                    isPresent: true,
                    isValid: false
                )
            }
        }
        if !parentLead.isEmpty || !parentLeadUpdatedAt.isEmpty {
            let isValid = parentLead.isEmpty || isValidParentLead(parentLead)
            snapshot.parentLead = .init(
                value: isValid ? parentLead.nilIfEmpty : nil,
                updatedAtMilliseconds: isValid ? timestamp(from: parentLeadUpdatedAt) : nil,
                isPresent: true,
                isValid: isValid
            )
        }
        return snapshot
    }

    private static func timestamp(from rawValue: String) -> Int64? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int64(trimmed), value >= 0 else { return nil }
        return value
    }
}

struct HolyTmuxSessionMetadataField<Value: Equatable & Sendable>: Equatable, Sendable {
    let value: Value
    let updatedAtMilliseconds: Int64?
    let isPresent: Bool
    let isValid: Bool

    init(
        value: Value,
        updatedAtMilliseconds: Int64?,
        isPresent: Bool,
        isValid: Bool = true
    ) {
        self.value = value
        self.updatedAtMilliseconds = updatedAtMilliseconds
        self.isPresent = isPresent
        self.isValid = isValid
    }
}

struct HolyTmuxSessionMetadataSnapshot: Equatable, Sendable {
    var note: HolyTmuxSessionMetadataField<String?>?
    var todayPin: HolyTmuxSessionMetadataField<Bool>?
    var title: HolyTmuxSessionMetadataField<String>?
    var lead: HolyTmuxSessionMetadataField<Bool>?
    var parentLead: HolyTmuxSessionMetadataField<String?>?
    /// Live pane observations, never persisted as user-authored metadata.
    var modelLabel: String?
    var modelSource: String?

    static let empty = Self()

    static func stored(in spec: HolySessionLaunchSpec) -> Self {
        .init(
            note: spec.note != nil || spec.noteUpdatedAtMilliseconds != nil
                ? .init(value: spec.note, updatedAtMilliseconds: spec.noteUpdatedAtMilliseconds, isPresent: true) : nil,
            todayPin: spec.isFocused == true || spec.todayPinUpdatedAtMilliseconds != nil
                ? .init(value: spec.isFocused ?? false, updatedAtMilliseconds: spec.todayPinUpdatedAtMilliseconds, isPresent: true) : nil,
            title: HolyTmuxSessionTitle.isUserAuthored(in: spec) ? spec.titleUpdatedAtMilliseconds.map {
                .init(value: spec.title, updatedAtMilliseconds: $0, isPresent: true)
            } : nil,
            lead: spec.isLead != nil || spec.leadUpdatedAtMilliseconds != nil
                ? .init(value: spec.isLead ?? false, updatedAtMilliseconds: spec.leadUpdatedAtMilliseconds, isPresent: true) : nil,
            parentLead: spec.parentLead != nil || spec.parentLeadUpdatedAtMilliseconds != nil
                ? .init(value: spec.parentLead, updatedAtMilliseconds: spec.parentLeadUpdatedAtMilliseconds, isPresent: true) : nil
        )
    }
}

enum HolyTmuxSessionTitle {
    static func isMannaWorkerPlaceholder(_ title: String) -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty || title.lowercased().hasPrefix("manna-worker-")
            || title.range(of: #"^manna[\s-]+mn[\s-]+[0-9a-f]{6}$"#,
                           options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Generated names are never edits, even when an older client stamped them.
    /// Unstamped folder/discovery titles also stay local: only an explicit
    /// rename gives a non-generated title authority to travel between hosts.
    static func isGenerated(_ title: String) -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty
            || ["shell", "claude", "codex", "opencode", "shoggoth", "holy shoggoth", "holy-shoggoth"].contains(title.lowercased())
            || title.range(of: #"^Shell\s+\d+$"#, options: [.regularExpression, .caseInsensitive]) != nil
            || title.components(separatedBy: CharacterSet(charactersIn: "/: ")).contains {
                $0.range(of: #"^holy-[a-z0-9-]+-[0-9A-Fa-f]{8}$"#, options: .regularExpression) != nil
            }
    }

    static func isUserAuthored(in spec: HolySessionLaunchSpec) -> Bool {
        spec.titleUpdatedAtMilliseconds != nil && !isGenerated(spec.title)
    }
}

struct HolyTmuxSessionTitleRepair: Equatable, Sendable {
    let encodedTitle: String
    let updatedAtMilliseconds: Int64

    init?(_ field: HolyTmuxSessionMetadataField<String>?) {
        guard let field, field.isValid, field.isPresent,
              let stamp = field.updatedAtMilliseconds, stamp >= 0,
              HolyTmuxSessionTitle.isGenerated(field.value),
              let encoded = HolyTmuxSessionMetadataCodec.encodeNote(field.value) else { return nil }
        encodedTitle = encoded
        updatedAtMilliseconds = stamp
    }
}

enum HolyTmuxSessionMetadataMergeAction<Value: Equatable & Sendable>: Equatable, Sendable {
    case keepLocal
    case applyRemote(value: Value, updatedAtMilliseconds: Int64)
    case publishLocal
    case conflict
}

enum HolyTmuxSessionMetadataMerge {
    enum Field: String, CaseIterable, Sendable {
        case title = "title"
        case note = "note"
        case todayPin = "Today pin"
        case lead = "Lead"
        case parentLead = "parent Lead"
    }

    struct Resolution {
        var launchSpec: HolySessionLaunchSpec
        var fieldsToPublish: Set<Field> = []
        var conflicts: Set<Field> = []
        var titleRepair: HolyTmuxSessionTitleRepair?
    }

    /// One merge law for live discovery, archive readoption and relaunch.
    /// Values always travel with their own timestamps, including tombstones.
    static func resolve(
        _ launchSpec: HolySessionLaunchSpec,
        from remote: HolyTmuxSessionMetadataSnapshot
    ) -> Resolution {
        var result = Resolution(launchSpec: launchSpec)
        func field<Value: Equatable & Sendable>(
            _ field: Field, value: inout Value, timestamp: inout Int64?, present: Bool,
            remote: HolyTmuxSessionMetadataField<Value>?
        ) {
            let local = HolyTmuxSessionMetadataField(value: value, updatedAtMilliseconds: timestamp, isPresent: present)
            switch action(local: local, remote: remote) {
            case .keepLocal: break
            case let .applyRemote(newValue, newTimestamp):
                value = newValue
                timestamp = newTimestamp
            case .publishLocal: result.fieldsToPublish.insert(field)
            case .conflict: result.conflicts.insert(field)
            }
        }
        var title = launchSpec.title
        var titleStamp = HolyTmuxSessionTitle.isUserAuthored(in: launchSpec)
            ? launchSpec.titleUpdatedAtMilliseconds : nil
        result.titleRepair = HolyTmuxSessionTitleRepair(remote.title)
        // A generated remote value is unversioned discovery data, not a
        // conflicting edit. Repair its old register before publishing a real
        // local edit on the next observation.
        let remoteTitleIsGenerated = remote.title.map { $0.isValid && HolyTmuxSessionTitle.isGenerated($0.value) } ?? false
        if !remoteTitleIsGenerated {
            field(.title, value: &title, timestamp: &titleStamp,
                  present: titleStamp != nil, remote: remote.title)
        }
        var note = launchSpec.note
        var noteStamp = launchSpec.noteUpdatedAtMilliseconds
        field(.note, value: &note, timestamp: &noteStamp,
              present: note != nil || noteStamp != nil, remote: remote.note)
        var pinned = launchSpec.isFocused ?? false
        var pinStamp = launchSpec.todayPinUpdatedAtMilliseconds
        field(.todayPin, value: &pinned, timestamp: &pinStamp,
              present: pinned || pinStamp != nil, remote: remote.todayPin)
        var lead: Bool? = launchSpec.isLead
        var leadStamp = launchSpec.leadUpdatedAtMilliseconds
        let remoteLead: HolyTmuxSessionMetadataField<Bool?>? = remote.lead.map {
            .init(
                value: $0.isValid ? $0.value : nil,
                updatedAtMilliseconds: $0.updatedAtMilliseconds,
                isPresent: $0.isPresent,
                isValid: $0.isValid
            )
        }
        field(.lead, value: &lead, timestamp: &leadStamp,
              present: lead != nil || leadStamp != nil, remote: remoteLead)
        var parentLead = launchSpec.parentLead
        var parentLeadStamp = launchSpec.parentLeadUpdatedAtMilliseconds
        field(.parentLead, value: &parentLead, timestamp: &parentLeadStamp,
              present: parentLead != nil || parentLeadStamp != nil, remote: remote.parentLead)
        result.launchSpec.title = title
        result.launchSpec.titleUpdatedAtMilliseconds = titleStamp
        result.launchSpec.note = note
        result.launchSpec.noteUpdatedAtMilliseconds = noteStamp
        result.launchSpec.isFocused = pinned ? true : nil
        result.launchSpec.todayPinUpdatedAtMilliseconds = pinStamp
        result.launchSpec.isLead = lead
        result.launchSpec.leadUpdatedAtMilliseconds = leadStamp
        result.launchSpec.parentLead = parentLead
        result.launchSpec.parentLeadUpdatedAtMilliseconds = parentLeadStamp
        return result
    }

    static func action<Value: Equatable & Sendable>(
        local: HolyTmuxSessionMetadataField<Value>,
        remote: HolyTmuxSessionMetadataField<Value>?
    ) -> HolyTmuxSessionMetadataMergeAction<Value> {
        guard let remote else {
            return local.isPresent ? .publishLocal : .keepLocal
        }
        guard remote.isValid,
              let remoteUpdatedAt = remote.updatedAtMilliseconds else {
            return remote.isValid && local.value == remote.value ? .keepLocal : .conflict
        }

        guard let localUpdatedAt = local.updatedAtMilliseconds else {
            if !local.isPresent || local.value == remote.value {
                return .applyRemote(
                    value: remote.value,
                    updatedAtMilliseconds: remoteUpdatedAt
                )
            }
            return .conflict
        }

        if remoteUpdatedAt > localUpdatedAt {
            return .applyRemote(
                value: remote.value,
                updatedAtMilliseconds: remoteUpdatedAt
            )
        }
        if remoteUpdatedAt < localUpdatedAt {
            return .publishLocal
        }
        return local.value == remote.value ? .keepLocal : .conflict
    }
}

enum HolyTmuxSessionMetadataClock {
    static func next(nowMilliseconds: Int64, after previous: Int64?) -> Int64 {
        guard let previous else { return nowMilliseconds }
        guard previous < Int64.max else { return Int64.max }
        return max(nowMilliseconds, previous + 1)
    }

    static func next(after previous: Int64?, now: Date = .now) -> Int64 {
        let milliseconds = Int64((now.timeIntervalSince1970 * 1_000).rounded(.down))
        return next(nowMilliseconds: milliseconds, after: previous)
    }
}

struct HolyTmuxSessionMetadataPayload: Equatable, Sendable {
    let encodedTitle: String?
    let titleUpdatedAtMilliseconds: Int64?
    let titleRepair: HolyTmuxSessionTitleRepair?
    let encodedNote: String?
    let noteUpdatedAtMilliseconds: Int64?
    let todayPin: Bool?
    let todayPinUpdatedAtMilliseconds: Int64?
    let lead: Bool?
    let leadUpdatedAtMilliseconds: Int64?
    /// Empty clears the register back to an untagged worker.
    let parentLead: String?
    let parentLeadUpdatedAtMilliseconds: Int64?
    let seenStateWireValue: String?

    init?(
        launchSpec: HolySessionLaunchSpec,
        includeNote: Bool = true,
        includeTodayPin: Bool = true,
        includeTitle: Bool = true,
        includeLead: Bool = true,
        includeParentLead: Bool = true,
        repairingTitle: HolyTmuxSessionTitleRepair? = nil
    ) {
        var encodedNote: String?
        var noteUpdatedAtMilliseconds: Int64?
        if includeNote,
           let timestamp = launchSpec.noteUpdatedAtMilliseconds,
           let encoded = HolyTmuxSessionMetadataCodec.encodeNote(launchSpec.note) {
            encodedNote = encoded
            noteUpdatedAtMilliseconds = timestamp
        }

        let todayPin: Bool?
        let todayPinUpdatedAtMilliseconds: Int64?
        if includeTodayPin,
           let timestamp = launchSpec.todayPinUpdatedAtMilliseconds {
            todayPin = launchSpec.isFocused ?? false
            todayPinUpdatedAtMilliseconds = timestamp
        } else {
            todayPin = nil
            todayPinUpdatedAtMilliseconds = nil
        }

        let lead: Bool?
        let leadUpdatedAtMilliseconds: Int64?
        if includeLead,
           let timestamp = launchSpec.leadUpdatedAtMilliseconds {
            lead = launchSpec.isLead ?? false
            leadUpdatedAtMilliseconds = timestamp
        } else {
            lead = nil
            leadUpdatedAtMilliseconds = nil
        }

        let parentLead: String?
        let parentLeadUpdatedAtMilliseconds: Int64?
        if includeParentLead,
           let timestamp = launchSpec.parentLeadUpdatedAtMilliseconds,
           launchSpec.parentLead.map(HolyTmuxSessionMetadataCodec.isValidParentLead) ?? true {
            parentLead = launchSpec.parentLead ?? ""
            parentLeadUpdatedAtMilliseconds = timestamp
        } else {
            parentLead = nil
            parentLeadUpdatedAtMilliseconds = nil
        }

        let encodedTitle = includeTitle && repairingTitle == nil && HolyTmuxSessionTitle.isUserAuthored(in: launchSpec)
            ? HolyTmuxSessionMetadataCodec.encodeNote(launchSpec.title) : nil
        let titleStamp = encodedTitle == nil ? nil : launchSpec.titleUpdatedAtMilliseconds
        guard noteUpdatedAtMilliseconds != nil || todayPinUpdatedAtMilliseconds != nil
                || titleStamp != nil || leadUpdatedAtMilliseconds != nil
                || parentLeadUpdatedAtMilliseconds != nil || repairingTitle != nil else {
            return nil
        }
        self.encodedTitle = encodedTitle
        self.titleUpdatedAtMilliseconds = titleStamp
        titleRepair = repairingTitle
        self.encodedNote = encodedNote
        self.noteUpdatedAtMilliseconds = noteUpdatedAtMilliseconds
        self.todayPin = todayPin
        self.todayPinUpdatedAtMilliseconds = todayPinUpdatedAtMilliseconds
        self.lead = lead
        self.leadUpdatedAtMilliseconds = leadUpdatedAtMilliseconds
        self.parentLead = parentLead
        self.parentLeadUpdatedAtMilliseconds = parentLeadUpdatedAtMilliseconds
        seenStateWireValue = nil
    }

    init(seenState: HolyAgentSeenState) {
        encodedTitle = nil
        titleUpdatedAtMilliseconds = nil
        titleRepair = nil
        encodedNote = nil
        noteUpdatedAtMilliseconds = nil
        todayPin = nil
        todayPinUpdatedAtMilliseconds = nil
        lead = nil
        leadUpdatedAtMilliseconds = nil
        parentLead = nil
        parentLeadUpdatedAtMilliseconds = nil
        seenStateWireValue = seenState.wireValue
    }

    private init(
        encodedTitle: String?,
        titleUpdatedAtMilliseconds: Int64?,
        titleRepair: HolyTmuxSessionTitleRepair?,
        encodedNote: String?,
        noteUpdatedAtMilliseconds: Int64?,
        todayPin: Bool?,
        todayPinUpdatedAtMilliseconds: Int64?,
        lead: Bool?,
        leadUpdatedAtMilliseconds: Int64?,
        parentLead: String?,
        parentLeadUpdatedAtMilliseconds: Int64?,
        seenStateWireValue: String?
    ) {
        self.encodedTitle = encodedTitle
        self.titleUpdatedAtMilliseconds = titleUpdatedAtMilliseconds
        self.titleRepair = titleRepair
        self.encodedNote = encodedNote
        self.noteUpdatedAtMilliseconds = noteUpdatedAtMilliseconds
        self.todayPin = todayPin
        self.todayPinUpdatedAtMilliseconds = todayPinUpdatedAtMilliseconds
        self.lead = lead
        self.leadUpdatedAtMilliseconds = leadUpdatedAtMilliseconds
        self.parentLead = parentLead
        self.parentLeadUpdatedAtMilliseconds = parentLeadUpdatedAtMilliseconds
        self.seenStateWireValue = seenStateWireValue
    }

    func merging(_ newer: Self) -> Self {
        let hasNewerTitle = newer.titleUpdatedAtMilliseconds != nil || newer.titleRepair != nil
        let hasNewerNote = newer.noteUpdatedAtMilliseconds != nil
        let hasNewerTodayPin = newer.todayPinUpdatedAtMilliseconds != nil
        let hasNewerLead = newer.leadUpdatedAtMilliseconds != nil
        let hasNewerParentLead = newer.parentLeadUpdatedAtMilliseconds != nil
        let hasNewerSeenState = newer.seenStateWireValue != nil
        return .init(
            encodedTitle: hasNewerTitle ? newer.encodedTitle : encodedTitle,
            titleUpdatedAtMilliseconds: hasNewerTitle ? newer.titleUpdatedAtMilliseconds : titleUpdatedAtMilliseconds,
            titleRepair: hasNewerTitle ? newer.titleRepair : titleRepair,
            encodedNote: hasNewerNote ? newer.encodedNote : encodedNote,
            noteUpdatedAtMilliseconds: hasNewerNote
                ? newer.noteUpdatedAtMilliseconds
                : noteUpdatedAtMilliseconds,
            todayPin: hasNewerTodayPin ? newer.todayPin : todayPin,
            todayPinUpdatedAtMilliseconds: hasNewerTodayPin
                ? newer.todayPinUpdatedAtMilliseconds
                : todayPinUpdatedAtMilliseconds,
            lead: hasNewerLead ? newer.lead : lead,
            leadUpdatedAtMilliseconds: hasNewerLead
                ? newer.leadUpdatedAtMilliseconds
                : leadUpdatedAtMilliseconds,
            parentLead: hasNewerParentLead ? newer.parentLead : parentLead,
            parentLeadUpdatedAtMilliseconds: hasNewerParentLead
                ? newer.parentLeadUpdatedAtMilliseconds
                : parentLeadUpdatedAtMilliseconds,
            seenStateWireValue: hasNewerSeenState
                ? newer.seenStateWireValue
                : seenStateWireValue
        )
    }
}

struct HolyTmuxSessionMetadataUpdateCommand: Sendable, Equatable {
    let executableURL: URL
    let arguments: [String]
    var remoteSpec: HolySessionLaunchSpec?
    var remotePayload: HolyTmuxSessionMetadataPayload?

    static func command(
        for launchSpec: HolySessionLaunchSpec,
        payload: HolyTmuxSessionMetadataPayload
    ) -> Self? {
        // Session metadata is user-authored authority. Never realize missing
        // identity. A missing socket name explicitly denotes tmux's default
        // socket; it does not relax the exact session-name check below.
        guard let tmux = launchSpec.tmux?.normalized,
              let sessionName = tmux.sessionName?.holyMetadataTrimmed.nilIfEmpty else {
            return nil
        }
        let socketName = tmux.socketName?.holyMetadataTrimmed.nilIfEmpty ?? "default"

        if launchSpec.transport.isRemote {
            guard let route = launchSpec.transport.sshDestination, HolyHostLinkLaunch.isValidDestination(route) else { return nil }
            return .init(executableURL: URL(fileURLWithPath: "/"), arguments: [], remoteSpec: launchSpec, remotePayload: payload)
        }

        let tmuxArguments = ["tmux"] + HolyTmuxSource.arguments(socketName)
        let tmuxCommandPrefix = shellCommand(tmuxArguments)
        let resolveSessionID = shellCommand(tmuxArguments + [
            "display-message", "-p", "-t", sessionName, "#{session_id}",
        ])
        let resolveSessionNamePrefix = shellCommand(tmuxArguments + [
            "display-message", "-p", "-t",
        ])
        let resolveSessionNameSuffix = shellCommand(["#{session_name}"])
        var commands: [String] = []
        if let repair = payload.titleRepair {
            commands.append(repairTitle(prefix: tmuxCommandPrefix, repair: repair))
        }
        if let encodedTitle = payload.encodedTitle, let stamp = payload.titleUpdatedAtMilliseconds {
            let legacyTitle: String?
            if case let .value(title) = HolyTmuxSessionMetadataCodec.decodeNote(encodedTitle) {
                legacyTitle = title
            } else {
                legacyTitle = nil
            }
            commands.append(versionedWrite(
                prefix: tmuxCommandPrefix, option: "@holy_title_v1", stampOption: "@holy_title_updated_at_v1",
                value: encodedTitle, stamp: stamp, legacyTitle: legacyTitle
            ))
        }
        if let encodedNote = payload.encodedNote, let stamp = payload.noteUpdatedAtMilliseconds {
            commands.append(versionedWrite(
                prefix: tmuxCommandPrefix, option: "@holy_note_v1", stampOption: "@holy_note_updated_at_v1",
                value: encodedNote, stamp: stamp
            ))
        }
        if let pin = payload.todayPin, let stamp = payload.todayPinUpdatedAtMilliseconds {
            commands.append(versionedWrite(
                prefix: tmuxCommandPrefix, option: "@holy_today_pin_v1", stampOption: "@holy_today_pin_updated_at_v1",
                value: pin ? "1" : "0", stamp: stamp
            ))
        }
        if let lead = payload.lead, let stamp = payload.leadUpdatedAtMilliseconds {
            commands.append(versionedWrite(
                prefix: tmuxCommandPrefix, option: "@holy_lead_v1", stampOption: "@holy_lead_updated_at_v1",
                value: lead ? "1" : "0", stamp: stamp
            ))
        }
        if let parentLead = payload.parentLead, let stamp = payload.parentLeadUpdatedAtMilliseconds {
            commands.append(versionedWrite(
                prefix: tmuxCommandPrefix, option: "@holy_parent_lead_v1", stampOption: "@holy_parent_lead_updated_at_v1",
                value: parentLead, stamp: stamp
            ))
        }
        if let seenStateWireValue = payload.seenStateWireValue {
            commands.append(
                "\(tmuxCommandPrefix) 'set-option' '-q' '-t' \"$holy_session_id\" "
                    + "'@holy_seen_v1' \(posixQuote(seenStateWireValue))"
            )
            commands.append(HolyHostStateMirror.command(
                tmuxPrefix: tmuxArguments,
                target: sessionName,
                databasePath: launchSpec.transport.isRemote ? "" : HolyDatabasePaths.databaseURL.path,
                restore: false
            ))
        }
        guard !commands.isEmpty else { return nil }

        // tmux 3.7b documents `=name` as exact matching, but set-option treats
        // it as an invalid target and `-q` turns that into a successful no-op.
        // Resolve the stored name once, verify the resolved name byte-for-byte,
        // then write only through tmux's immutable server-local session ID.
        // A missing, ambiguous, or prefix/glob-only match therefore fails
        // closed and can never redirect metadata to a neighboring session.
        let exactIdentityPreamble = [
            "holy_session_id=$(\(resolveSessionID)) || exit 1",
            "[ -n \"$holy_session_id\" ] || exit 1",
            "holy_session_name=$(\(resolveSessionNamePrefix) \"$holy_session_id\" \(resolveSessionNameSuffix)) || exit 1",
            "[ \"$holy_session_name\" = \(posixQuote(sessionName)) ] || exit 1",
        ]
        // Each field's timestamp lands after its value. `&&` prevents a new
        // authority stamp from becoming visible when the corresponding value
        // write failed; retries are idempotent.
        let tmuxScript = (exactIdentityPreamble + commands).joined(separator: " && ")
        return .init(
            executableURL: URL(fileURLWithPath: "/bin/zsh"),
            arguments: [
                "-lc",
                "unset TMUX TMUX_PANE TMUX_TMPDIR; \(tmuxScript)",
            ]
        )
    }

    /// Compare and write inside tmux's server command queue. A delayed client
    /// cannot overwrite a newer host value, and equal-stamp disagreements
    /// become an explicit refusal. -F executes no shell between the comparison
    /// and the adjacent value/stamp writes.
    private static func versionedWrite(
        prefix: String, option: String, stampOption: String,
        value: String, stamp: Int64, legacyTitle: String? = nil
    ) -> String {
        let remoteStamp = "#{\(stampOption)}"
        let remoteValue = "#{\(option)}"
        let sameValue = "#{==:\(remoteValue),\(value)}"
        let absent = "#{&&:#{==:\(remoteStamp),},#{||:#{==:\(remoteValue),},\(sameValue)}}"
        let newer = "#{&&:#{m/r:^[0-9]+$,\(remoteStamp)},#{e|<:\(remoteStamp),\(stamp)}}"
        let identical = "#{&&:#{==:\(remoteStamp),\(stamp)},\(sameValue)}"
        let condition = "#{||:\(absent),#{||:\(newer),\(identical)}}"
        // The immutable tmux id is expanded by the outer shell, then single
        // quoted for tmux's command parser. User strings are always quoted.
        let target = "\"'$holy_session_id'\""
        let write = posixQuote("set-option -t ") + target
            + posixQuote(" \(option) \(posixQuote(value)); set-option -t ") + target
            + posixQuote(" \(stampOption) \(stamp)")
        let legacy = legacyTitle.map {
            posixQuote("; set-option -t ") + target + posixQuote(" @holy_title \(posixQuote($0))")
        } ?? ""
        return "\(prefix) if-shell -F -t \"${holy_session_id}:\" \(posixQuote(condition)) \(write)\(legacy) "
            + posixQuote("display-message -p HOLY_METADATA_CONFLICT")
    }

    /// Clear only the exact contaminated pair observed by discovery. A newer
    /// rename between observation and delivery must survive. An already empty
    /// pair makes retry idempotent, with the compare/unset in one tmux queue.
    private static func repairTitle(prefix: String, repair: HolyTmuxSessionTitleRepair) -> String {
        let value = "#{@holy_title_v1}"
        let stamp = "#{@holy_title_updated_at_v1}"
        let matches = "#{&&:#{==:\(value),\(repair.encodedTitle)},#{==:\(stamp),\(repair.updatedAtMilliseconds)}}"
        let empty = "#{&&:#{==:\(value),},#{==:\(stamp),}}"
        let target = "\"'$holy_session_id'\""
        let clear = posixQuote("set-option -u -t ") + target + posixQuote(" @holy_title_v1; set-option -u -t ")
            + target + posixQuote(" @holy_title_updated_at_v1")
        return "\(prefix) if-shell -F -t \"${holy_session_id}:\" \(posixQuote("#{||:\(matches),\(empty)}")) \(clear) "
            + posixQuote("display-message -p HOLY_METADATA_CONFLICT")
    }

    func deliver(timeout: TimeInterval = 10) async throws -> Bool {
        guard let spec = remoteSpec, let payload = remotePayload else {
            return await Task.detached(priority: .utility) { run(timeout: timeout) }.value
        }
        let target = try await HolyHostLinkOperationsAdapter.target(spec)
        var arguments = target.arguments
        if let repair = payload.titleRepair {
            arguments["title_reset"] = repair.encodedTitle
            arguments["title_reset_stamp"] = String(repair.updatedAtMilliseconds)
        }
        if let value = payload.encodedTitle, let stamp = payload.titleUpdatedAtMilliseconds {
            arguments["title"] = value; arguments["title_stamp"] = String(stamp)
        }
        if let value = payload.encodedNote, let stamp = payload.noteUpdatedAtMilliseconds {
            arguments["note"] = value; arguments["note_stamp"] = String(stamp)
        }
        if let value = payload.todayPin, let stamp = payload.todayPinUpdatedAtMilliseconds {
            arguments["pin"] = value ? "1" : "0"; arguments["pin_stamp"] = String(stamp)
        }
        if let value = payload.lead, let stamp = payload.leadUpdatedAtMilliseconds {
            arguments["lead"] = value ? "1" : "0"; arguments["lead_stamp"] = String(stamp)
        }
        if let value = payload.parentLead, let stamp = payload.parentLeadUpdatedAtMilliseconds {
            arguments["parent_lead"] = value; arguments["parent_lead_stamp"] = String(stamp)
        }
        if let value = payload.seenStateWireValue {
            arguments["seen"] = value
            arguments["journal_timeout_ms"] = String(HolyDatabaseSchema.busyTimeoutMilliseconds)
        }
        let key = try HolyHostLinkOperationsAdapter.key(route: target.route, kind: .metadata, target: target.arguments)
        let result = try await HolyHostLinkOperationsAdapter.mutate(route: target.route,
            operation: .init(kind: .metadata, arguments: arguments, budgetMilliseconds: Int(timeout * 1000)), key: key)
        return result.values["status"] == "applied"
    }

    @discardableResult
    func run(timeout: TimeInterval = 10) -> Bool {
        guard remoteSpec == nil else { return false }
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()

        do {
            try process.run()
            let deadline = Date().addingTimeInterval(timeout)
            while process.isRunning, Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            guard !process.isRunning else {
                process.terminate()
                let terminationDeadline = Date().addingTimeInterval(0.5)
                while process.isRunning, Date() < terminationDeadline {
                    Thread.sleep(forTimeInterval: 0.025)
                }
                if process.isRunning {
                    _ = Darwin.kill(process.processIdentifier, SIGKILL)
                }
                return false
            }
            let receipt = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return process.terminationStatus == 0 && !receipt.contains("HOLY_METADATA_CONFLICT")
        } catch {
            return false
        }
    }

    private static func shellCommand(_ arguments: [String]) -> String {
        arguments.map(posixQuote).joined(separator: " ")
    }

    private static func posixQuote(_ value: String) -> String {
        if value.isEmpty { return "''" }
        return "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
    }
}

struct HolyTmuxSessionMetadataDeliveryState {
    /// Holy's established ceiling for repeating a delivery that has not landed.
    static let maximumRetryAttempts = 5

    struct Attempt: Equatable, Sendable {
        let payload: HolyTmuxSessionMetadataPayload
    }

    private(set) var desired: Attempt?
    private(set) var delivered: Attempt?
    private(set) var inFlight: Attempt?
    private(set) var retryAttempt = 0
    private(set) var retryNotBefore: Date = .distantPast

    mutating func request(_ payload: HolyTmuxSessionMetadataPayload) {
        let attempt = Attempt(payload: payload)
        if inFlight != nil || desired != delivered,
           let desired {
            self.desired = .init(payload: desired.payload.merging(payload))
        } else {
            desired = attempt
        }
    }

    mutating func beginAttempt(now: Date = .now) -> Attempt? {
        guard inFlight == nil,
              let desired,
              desired != delivered,
              now >= retryNotBefore else {
            return nil
        }
        inFlight = desired
        return desired
    }

    mutating func complete(
        _ attempt: Attempt,
        succeeded: Bool,
        now: Date = .now
    ) {
        guard inFlight == attempt else { return }
        inFlight = nil
        if succeeded {
            delivered = attempt
            retryAttempt = 0
            retryNotBefore = .distantPast
        } else {
            retryAttempt = min(retryAttempt + 1, Self.maximumRetryAttempts)
            retryNotBefore = now.addingTimeInterval(pow(2, Double(retryAttempt - 1)))
        }
    }

    func retryDelay(now: Date = .now) -> TimeInterval? {
        guard desired != delivered, inFlight == nil else { return nil }
        return max(0, retryNotBefore.timeIntervalSince(now))
    }
}

private extension String {
    var holyMetadataTrimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
