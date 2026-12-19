import Foundation

/// The small lifecycle vocabulary that agent harnesses may publish to Holy.
///
/// This deliberately describes lifecycle facts, not rendered roster states.
/// Unread and recency are derived from these facts plus the owning tmux
/// session's shared prompt and seen registers. SQLite only caches that truth.
enum HolyAgentLifecycleState: String, Codable, CaseIterable, Sendable {
    case working
    case needsUser = "needs-user"
    case finished
    case failed
    case idle
    case ended
}

/// Stable names for adapters Holy ships. `HolyAgentStateEnvelope.source`
/// remains an open string so a future harness does not require a wire-format
/// migration.
enum HolyAgentStateSource {
    static let claude = "claude"
    static let codex = "codex"
    static let openCode = "opencode"
    static let droid = "droid"
    static let cursor = "cursor"
    static let amp = "amp"
}

enum HolyAgentStateEnvelopeError: Error, Equatable, LocalizedError {
    case wireValueTooLong
    case invalidFieldCount
    case unsupportedVersion(String)
    case invalidSource
    case invalidLifecycle(String)
    case invalidTimestamp
    case invalidEventToken
    case invalidSessionID
    case invalidReasonCode
    case unexpectedNotificationTitle(String)

    var errorDescription: String? {
        switch self {
        case .wireValueTooLong:
            "Agent-state metadata exceeds its size limit"
        case .invalidFieldCount:
            "Agent-state metadata has the wrong number of fields"
        case let .unsupportedVersion(version):
            "Unsupported agent-state metadata version: \(version)"
        case .invalidSource:
            "Agent-state metadata has an invalid source"
        case let .invalidLifecycle(value):
            "Agent-state metadata has an invalid lifecycle value: \(value)"
        case .invalidTimestamp:
            "Agent-state metadata has an invalid timestamp"
        case .invalidEventToken:
            "Agent-state metadata has an invalid event token"
        case .invalidSessionID:
            "Agent-state metadata has an invalid session ID"
        case .invalidReasonCode:
            "Agent-state metadata has an invalid reason code"
        case let .unexpectedNotificationTitle(title):
            "Unexpected agent-state notification title: \(title)"
        }
    }
}

/// Versioned, text-free lifecycle metadata published by a harness.
///
/// The wire representation is intentionally tiny and restricted to printable
/// ASCII so it is safe to carry in both a pane-scoped tmux option and an OSC
/// notification without escaping or evaluating any field:
///
///     v1|source|lifecycle|epoch-ms|event-token|session-id|reason-code
///
/// The envelope never contains prompts, responses, terminal text, tool input,
/// or tool output.
struct HolyAgentStateEnvelope: Equatable, Sendable {
    static let currentVersion = 1
    static let maximumWireLength = 512

    let version: Int
    let source: String
    let lifecycle: HolyAgentLifecycleState
    let occurredAtMilliseconds: Int64
    let eventToken: String
    let sessionID: String?
    let reasonCode: String?

    /// `|` is excluded from metadata identifiers, so this pair cannot alias
    /// even when a future harness uses `:` in its source or token.
    var eventIdentity: String { "\(source)|\(eventToken)" }

    var occurredAt: Date {
        Date(timeIntervalSince1970: TimeInterval(occurredAtMilliseconds) / 1_000)
    }

    init(
        source: String,
        lifecycle: HolyAgentLifecycleState,
        occurredAtMilliseconds: Int64,
        eventToken: String,
        sessionID: String? = nil,
        reasonCode: String? = nil
    ) throws {
        try self.init(
            version: Self.currentVersion,
            source: source,
            lifecycle: lifecycle,
            occurredAtMilliseconds: occurredAtMilliseconds,
            eventToken: eventToken,
            sessionID: sessionID,
            reasonCode: reasonCode
        )
    }

    init(
        source: String,
        lifecycle: HolyAgentLifecycleState,
        occurredAt: Date,
        eventToken: String,
        sessionID: String? = nil,
        reasonCode: String? = nil
    ) throws {
        let milliseconds = occurredAt.timeIntervalSince1970 * 1_000
        // Strict less-than: Double(Int64.max) rounds UP to 2^63, which the
        // Int64 initializer then traps on. `< 2^63` admits every convertible
        // value and nothing else.
        guard milliseconds.isFinite,
              milliseconds >= 1,
              milliseconds < 0x1p63 else {
            throw HolyAgentStateEnvelopeError.invalidTimestamp
        }
        try self.init(
            source: source,
            lifecycle: lifecycle,
            occurredAtMilliseconds: Int64(milliseconds.rounded(.down)),
            eventToken: eventToken,
            sessionID: sessionID,
            reasonCode: reasonCode
        )
    }

    init(wireValue: String) throws {
        guard wireValue.utf8.count <= Self.maximumWireLength else {
            throw HolyAgentStateEnvelopeError.wireValueTooLong
        }
        let fields = wireValue.split(separator: "|", omittingEmptySubsequences: false)
        guard fields.count == 7 else {
            throw HolyAgentStateEnvelopeError.invalidFieldCount
        }

        let versionField = String(fields[0])
        guard versionField == "v\(Self.currentVersion)" else {
            throw HolyAgentStateEnvelopeError.unsupportedVersion(versionField)
        }
        let source = String(fields[1])
        let lifecycleField = String(fields[2])
        guard let lifecycle = HolyAgentLifecycleState(rawValue: lifecycleField) else {
            throw HolyAgentStateEnvelopeError.invalidLifecycle(lifecycleField)
        }
        let timestampField = String(fields[3])
        guard Self.isUnsignedDecimal(timestampField),
              let timestamp = Int64(timestampField),
              timestamp > 0 else {
            throw HolyAgentStateEnvelopeError.invalidTimestamp
        }
        let eventToken = String(fields[4])
        let sessionID = fields[5].isEmpty ? nil : String(fields[5])
        let reasonCode = fields[6].isEmpty ? nil : String(fields[6])

        try self.init(
            version: Self.currentVersion,
            source: source,
            lifecycle: lifecycle,
            occurredAtMilliseconds: timestamp,
            eventToken: eventToken,
            sessionID: sessionID,
            reasonCode: reasonCode
        )
    }

    var wireValue: String {
        [
            "v\(version)",
            source,
            lifecycle.rawValue,
            String(occurredAtMilliseconds),
            eventToken,
            sessionID ?? "",
            reasonCode ?? "",
        ].joined(separator: "|")
    }

    /// Event identity is scoped to a source. This lets the OSC fast path and
    /// the later tmux discovery copy collapse to one lifecycle transition.
    func hasSameEventToken(as other: Self) -> Bool {
        source == other.source && eventToken == other.eventToken
    }

    /// A duplicate must also carry the same facts. A token collision with
    /// contradictory metadata therefore does not masquerade as a valid replay.
    func isDuplicate(of other: Self) -> Bool {
        hasSameEventToken(as: other) && self == other
    }

    /// Total order for consumer-side stale-event rejection. An identified
    /// envelope outranks the legacy blank-session shape even if migration
    /// residue carries a later wall-clock value. Within one shape, generated
    /// hooks make timestamps monotonic; the token is a deterministic tie-break
    /// for independently delivered OSC and tmux copies of the same moment.
    func isNewer(than other: Self) -> Bool {
        let isIdentified = sessionID != nil
        let otherIsIdentified = other.sessionID != nil
        if isIdentified != otherIsIdentified {
            return isIdentified
        }
        if occurredAtMilliseconds != other.occurredAtMilliseconds {
            return occurredAtMilliseconds > other.occurredAtMilliseconds
        }
        if source != other.source {
            return source > other.source
        }
        if eventToken != other.eventToken {
            return eventToken > other.eventToken
        }
        return false
    }

    /// Whether this envelope restates the working claim `held` already
    /// carries: the same harness and conversation reporting progress again,
    /// with later evidence. A harness sends one such report for every tool it
    /// completes, so a renewal moves the claim's clock and is not a
    /// transition. A prompt is human use and never a renewal.
    func renewsWorkingClaim(of held: Self) -> Bool {
        lifecycle == .working
            && held.lifecycle == .working
            && source == held.source
            && sessionID == held.sessionID
            && reasonCode == held.reasonCode
            && reasonCode != HolyAgentStateTransport.humanUseReasonCode
            && occurredAtMilliseconds > held.occurredAtMilliseconds
    }

    /// Identity of the lifecycle fact rather than of one delivery of it.
    /// Every renewal of a working claim shares it, so a consumer that records
    /// transitions sees one fact however many tool completions restate it.
    var lifecycleFactIdentity: String {
        guard lifecycle == .working,
              reasonCode != HolyAgentStateTransport.humanUseReasonCode else {
            return eventIdentity
        }
        return [source, lifecycle.rawValue, sessionID ?? "", reasonCode ?? ""]
            .joined(separator: "|")
    }

    /// Advances a producer timestamp past the last pane value, protecting
    /// ordering when the wall clock stalls or moves backward.
    static func monotonicTimestamp(
        nowMilliseconds: Int64,
        after previous: Self?
    ) -> Int64 {
        guard let previous else { return max(1, nowMilliseconds) }
        guard previous.occurredAtMilliseconds < Int64.max else { return Int64.max }
        return max(max(1, nowMilliseconds), previous.occurredAtMilliseconds + 1)
    }

    private init(
        version: Int,
        source: String,
        lifecycle: HolyAgentLifecycleState,
        occurredAtMilliseconds: Int64,
        eventToken: String,
        sessionID: String?,
        reasonCode: String?
    ) throws {
        guard version == Self.currentVersion else {
            throw HolyAgentStateEnvelopeError.unsupportedVersion("v\(version)")
        }
        guard Self.isMetadataIdentifier(source, maximumLength: 48) else {
            throw HolyAgentStateEnvelopeError.invalidSource
        }
        guard occurredAtMilliseconds > 0 else {
            throw HolyAgentStateEnvelopeError.invalidTimestamp
        }
        guard Self.isMetadataIdentifier(eventToken, maximumLength: 96) else {
            throw HolyAgentStateEnvelopeError.invalidEventToken
        }
        if let sessionID,
           !Self.isMetadataIdentifier(sessionID, maximumLength: 128) {
            throw HolyAgentStateEnvelopeError.invalidSessionID
        }
        if let reasonCode,
           !Self.isMetadataIdentifier(reasonCode, maximumLength: 64) {
            throw HolyAgentStateEnvelopeError.invalidReasonCode
        }

        self.version = version
        self.source = source
        self.lifecycle = lifecycle
        self.occurredAtMilliseconds = occurredAtMilliseconds
        self.eventToken = eventToken
        self.sessionID = sessionID
        self.reasonCode = reasonCode

        guard wireValue.utf8.count <= Self.maximumWireLength else {
            throw HolyAgentStateEnvelopeError.wireValueTooLong
        }
    }

    /// Metadata fields use only an intentionally boring ASCII alphabet. That
    /// excludes separators, terminal controls, shell syntax, and prose.
    private static func isMetadataIdentifier(
        _ value: String,
        maximumLength: Int
    ) -> Bool {
        guard !value.isEmpty, value.utf8.count <= maximumLength else { return false }
        return value.utf8.allSatisfy { byte in
            switch byte {
            case 45, 46, 47, 48 ... 57, 58, 65 ... 90, 95, 97 ... 122:
                true
            default:
                false
            }
        }
    }

    private static func isUnsignedDecimal(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48 ... 57).contains($0) }
    }
}

/// How a viewer folds one observed register value into the claim it holds.
/// Both delivery paths (the OSC notification and the durable register read)
/// go through these two rules, so they cannot disagree about ordering.
enum HolyAgentStateIngestion {
    /// Shared by ingestion and the app's lease clock. Keep the wire/ingestion
    /// module independent of the app-only roster model.
    static let leaseClockResolution: TimeInterval = 60
    /// The newest lifecycle fact the pane's registers witness.
    ///
    /// A finish is written to the latest register first and copied to its own
    /// durable register second, and every later event is stamped after the
    /// value it replaces. A latest register older than the durable finish is
    /// therefore a hook that committed out of order, and the finish stands.
    /// With no readable latest register there is nothing to order: the
    /// durable finish keeps informing unread on its own, as before.
    static func latest(
        current: HolyAgentStateEnvelope?,
        lastFinished: HolyAgentStateEnvelope?
    ) -> HolyAgentStateEnvelope? {
        guard let current else { return nil }
        guard let lastFinished, lastFinished.isNewer(than: current) else { return current }
        return lastFinished
    }

    /// Whether `incoming` replaces the envelope a session holds. Replays and
    /// out-of-order deliveries never do.
    ///
    /// A renewal is held back for at most one tick of the roster's lease
    /// clock: a busy fleet's tool-completion traffic would otherwise
    /// republish every working row each poll. It is deferred, never lost.
    /// The register still carries it, and the session takes whatever is
    /// newest as soon as either the renewal adds evidence the clock can
    /// resolve (which includes one that revives a claim past its lease) or
    /// the session has held its claim for a tick. So a session never lags
    /// its pane by more than one tick, and once the pane goes quiet the two
    /// hold the same event: the one a later expiry alert is keyed on.
    static func replaces(
        _ incoming: HolyAgentStateEnvelope,
        held: HolyAgentStateEnvelope?,
        heldSince: Date?,
        at observedAt: Date
    ) -> Bool {
        guard let held else { return true }
        guard !incoming.isDuplicate(of: held), incoming.isNewer(than: held) else { return false }
        guard incoming.renewsWorkingClaim(of: held), let heldSince else { return true }
        let tick = leaseClockResolution
        return incoming.occurredAt.timeIntervalSince(held.occurredAt) >= tick
            || observedAt.timeIntervalSince(heldSince) >= tick
    }
}

enum HolyAgentSeenStateError: Error, Equatable, LocalizedError {
    case wireValueTooLong
    case invalidFieldCount
    case unsupportedVersion(String)
    case invalidDisposition(String)
    case invalidAcknowledgedTimestamp
    case invalidChangedTimestamp

    var errorDescription: String? {
        switch self {
        case .wireValueTooLong:
            "Seen-state metadata exceeds its size limit"
        case .invalidFieldCount:
            "Seen-state metadata has the wrong number of fields"
        case let .unsupportedVersion(version):
            "Unsupported seen-state metadata version: \(version)"
        case let .invalidDisposition(disposition):
            "Seen-state metadata has an invalid disposition: \(disposition)"
        case .invalidAcknowledgedTimestamp:
            "Seen-state metadata has an invalid acknowledged-event timestamp"
        case .invalidChangedTimestamp:
            "Seen-state metadata has an invalid change timestamp"
        }
    }
}

/// Session-scoped acknowledgement stored on the tmux server that owns the
/// conversation. A single atomic value carries both the producer watermark
/// that was actually visible and the time it was seen. `unread` is an explicit
/// tombstone, so the roster action synchronizes instead of being mistaken for
/// a missing legacy option.
///
///     v1|seen|acknowledged-event-epoch-ms|seen-epoch-ms
///     v1|unread||change-epoch-ms
struct HolyAgentSeenState: Codable, Equatable, Sendable {
    enum Disposition: String, Codable, Sendable {
        case seen
        case unread
    }

    static let currentVersion = 1
    static let maximumWireLength = 96

    let disposition: Disposition
    let acknowledgedEventAtMilliseconds: Int64?
    let changedAtMilliseconds: Int64

    var acknowledgedEventAt: Date? {
        acknowledgedEventAtMilliseconds.map {
            Date(timeIntervalSince1970: TimeInterval($0) / 1_000)
        }
    }

    var seenAt: Date? {
        guard disposition == .seen else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(changedAtMilliseconds) / 1_000)
    }

    var wireValue: String {
        [
            "v\(Self.currentVersion)",
            disposition.rawValue,
            acknowledgedEventAtMilliseconds.map(String.init) ?? "",
            String(changedAtMilliseconds),
        ].joined(separator: "|")
    }

    init(wireValue: String) throws {
        guard wireValue.utf8.count <= Self.maximumWireLength else {
            throw HolyAgentSeenStateError.wireValueTooLong
        }
        let fields = wireValue.split(separator: "|", omittingEmptySubsequences: false)
        guard fields.count == 4 else {
            throw HolyAgentSeenStateError.invalidFieldCount
        }
        let version = String(fields[0])
        guard version == "v\(Self.currentVersion)" else {
            throw HolyAgentSeenStateError.unsupportedVersion(version)
        }
        let dispositionField = String(fields[1])
        guard let disposition = Disposition(rawValue: dispositionField) else {
            throw HolyAgentSeenStateError.invalidDisposition(dispositionField)
        }
        guard let changedAtMilliseconds = Self.positiveMilliseconds(String(fields[3])) else {
            throw HolyAgentSeenStateError.invalidChangedTimestamp
        }

        let acknowledgedEventAtMilliseconds: Int64?
        switch disposition {
        case .seen:
            guard let acknowledged = Self.positiveMilliseconds(String(fields[2])) else {
                throw HolyAgentSeenStateError.invalidAcknowledgedTimestamp
            }
            guard acknowledged <= changedAtMilliseconds else {
                throw HolyAgentSeenStateError.invalidChangedTimestamp
            }
            acknowledgedEventAtMilliseconds = acknowledged
        case .unread:
            guard fields[2].isEmpty else {
                throw HolyAgentSeenStateError.invalidAcknowledgedTimestamp
            }
            acknowledgedEventAtMilliseconds = nil
        }

        self.disposition = disposition
        self.acknowledgedEventAtMilliseconds = acknowledgedEventAtMilliseconds
        self.changedAtMilliseconds = changedAtMilliseconds
    }

    static func seen(
        acknowledgingEventAtMilliseconds eventAtMilliseconds: Int64,
        at date: Date,
        after previous: Self?
    ) -> Self? {
        guard eventAtMilliseconds > 0,
              let wallClockMilliseconds = milliseconds(for: date) else {
            return nil
        }
        return Self(
            disposition: .seen,
            acknowledgedEventAtMilliseconds: eventAtMilliseconds,
            changedAtMilliseconds: monotonicChangeTimestamp(
                nowMilliseconds: max(eventAtMilliseconds, wallClockMilliseconds),
                after: previous
            )
        )
    }

    static func unread(at date: Date, after previous: Self?) -> Self? {
        guard let wallClockMilliseconds = milliseconds(for: date) else { return nil }
        return Self(
            disposition: .unread,
            acknowledgedEventAtMilliseconds: nil,
            changedAtMilliseconds: monotonicChangeTimestamp(
                nowMilliseconds: wallClockMilliseconds,
                after: previous
            )
        )
    }

    func acknowledges(eventAtMilliseconds: Int64) -> Bool {
        disposition == .seen
            && (acknowledgedEventAtMilliseconds ?? 0) >= eventAtMilliseconds
    }

    func acknowledgesNotification(for envelope: HolyAgentStateEnvelope) -> Bool {
        switch envelope.lifecycle {
        case .finished, .failed:
            acknowledges(eventAtMilliseconds: envelope.occurredAtMilliseconds)
        case .working, .needsUser, .idle, .ended:
            false
        }
    }

    /// Shared-state ordering follows the note/pin contract: a later monotonic
    /// change stamp wins. A canonical-wire tie break makes simultaneous writes
    /// converge instead of leaving two viewing caches in disagreement.
    func isNewer(than other: Self) -> Bool {
        if changedAtMilliseconds != other.changedAtMilliseconds {
            return changedAtMilliseconds > other.changedAtMilliseconds
        }
        return wireValue > other.wireValue
    }

    private init(
        disposition: Disposition,
        acknowledgedEventAtMilliseconds: Int64?,
        changedAtMilliseconds: Int64
    ) {
        self.disposition = disposition
        self.acknowledgedEventAtMilliseconds = acknowledgedEventAtMilliseconds
        self.changedAtMilliseconds = changedAtMilliseconds
    }

    private static func monotonicChangeTimestamp(
        nowMilliseconds: Int64,
        after previous: Self?
    ) -> Int64 {
        guard let previous else { return max(1, nowMilliseconds) }
        guard previous.changedAtMilliseconds < Int64.max else { return Int64.max }
        return max(max(1, nowMilliseconds), previous.changedAtMilliseconds + 1)
    }

    private static func milliseconds(for date: Date) -> Int64? {
        let value = date.timeIntervalSince1970 * 1_000
        guard value.isFinite, value >= 1, value < 0x1p63 else { return nil }
        return Int64(value.rounded(.down))
    }

    private static func positiveMilliseconds(_ value: String) -> Int64? {
        guard !value.isEmpty,
              value.utf8.allSatisfy({ (48 ... 57).contains($0) }),
              let milliseconds = Int64(value),
              milliseconds > 0 else {
            return nil
        }
        return milliseconds
    }
}

/// One join law for the harness conversation identity carried by hooks.
///
/// Hooks and transcripts expose the full UUID. Manna publishes the first 16
/// compact UUID characters in labels such as `claude-3c15edbd486045ef`, while
/// coord publishes the first 12 in labels such as `session-3c15edbd4860`.
/// Matching therefore compares the shared hex prefix, exactly like Manna
/// serve's claimant-to-peer join. Exact opaque identifiers still match each
/// other, but prefix matching is deliberately limited to UUID/hex forms and
/// requires coord's full 12-character key.
enum HolyHarnessSessionIdentity {
    private static let minimumSharedHexLength = 12

    static func matches(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs = sanitized(lhs), let rhs = sanitized(rhs) else { return false }
        if lhs.caseInsensitiveCompare(rhs) == .orderedSame { return true }
        guard let lhsHex = sharedHexToken(for: lhs),
              let rhsHex = sharedHexToken(for: rhs) else {
            return false
        }
        return lhsHex.hasPrefix(rhsHex) || rhsHex.hasPrefix(lhsHex)
    }

    /// Returns one match or nil. A truncated-prefix collision is ambiguity,
    /// never permission to select whichever row happened to arrive first.
    static func uniqueMatch<Element>(
        for identity: String?,
        in candidates: [Element],
        identityOf: (Element) -> String?
    ) -> Element? {
        var result: Element?
        for candidate in candidates where matches(identity, identityOf(candidate)) {
            guard result == nil else { return nil }
            result = candidate
        }
        return result
    }

    private static func sanitized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 128 else { return nil }
        return trimmed
    }

    private static func sharedHexToken(for value: String) -> String? {
        let uuidValue = value.lowercased().hasPrefix("t-") ? String(value.dropFirst(2)) : value
        if let uuid = UUID(uuidString: uuidValue) {
            return uuid.uuidString
                .replacingOccurrences(of: "-", with: "")
                .lowercased()
        }

        let lowercased = value.lowercased()
        let tail = lowercased.split(separator: "-", omittingEmptySubsequences: false).last
            .map(String.init) ?? lowercased
        let candidate = isHex(tail) ? tail : lowercased
        guard candidate.utf8.count >= minimumSharedHexLength,
              isHex(candidate) else {
            return nil
        }
        return candidate
    }

    private static func isHex(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { byte in
            (48 ... 57).contains(byte) || (97 ... 102).contains(byte)
        }
    }
}

enum HolyAgentStateTransport {
    static let humanUseReasonCode = "user-prompt"
    static let notificationTitle = "com.holyghostty.agent-state.v1"
    static let tmuxOption = "@holy_agent_state_v1"
    /// A finish is durable independently of the latest lifecycle. Later
    /// working/idle/ended events must not erase evidence used to derive unread.
    static let tmuxLastFinishedOption = "@holy_agent_last_finished_v1"
    /// A user-prompt envelope is copied independently so a later lifecycle
    /// event cannot erase the only evidence allowed to earn the blue dot.
    static let tmuxLastUsedOption = "@holy_agent_last_used_v1"
    /// Human acknowledgement is session-scoped and therefore shared by every
    /// Holy instance attached to the owning tmux server.
    static let tmuxSeenOption = "@holy_seen_v1"
    /// Explicit opt-in for adopted panes that did not originate from Holy's
    /// launch builder and therefore have no legacy `@holy_runtime` metadata.
    static let tmuxOwnershipOption = "@holy_agent_state_owner_v1"
    static let tmuxOwnershipValue = "holy"

    static func osc777Sequence(for envelope: HolyAgentStateEnvelope) -> String {
        "\u{1B}]777;notify;\(notificationTitle);\(envelope.wireValue)\u{7}"
    }

    static func envelope(
        notificationTitle title: String,
        body: String
    ) throws -> HolyAgentStateEnvelope {
        guard title == notificationTitle else {
            throw HolyAgentStateEnvelopeError.unexpectedNotificationTitle(title)
        }
        return try HolyAgentStateEnvelope(wireValue: body)
    }
}
