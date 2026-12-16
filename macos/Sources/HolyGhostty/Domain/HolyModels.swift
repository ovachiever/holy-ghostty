import Foundation
import GhosttyKit

enum HolyLocalTmuxDefaults {
    static var workingDirectory: String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let customCoding = home.appendingPathComponent("Custom-Coding", isDirectory: true)
        if FileManager.default.fileExists(atPath: customCoding.path) {
            return customCoding.path
        }
        return home.path
    }

    static func launchSpec(fallbackTitle: String = "Shell") -> HolySessionLaunchSpec {
        let title = URL(fileURLWithPath: workingDirectory).lastPathComponent.nilIfBlank ?? fallbackTitle
        return .localTmuxClientShell(title: title, workingDirectory: workingDirectory)
    }

    static func ensureDefaultServerStartedIfNeeded() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [
            "-lc",
            """
            if command -v tmux >/dev/null 2>&1; then
              tmux list-sessions >/dev/null 2>&1 || tmux start-server >/dev/null 2>&1 || true
            fi
            """,
        ]
        process.standardOutput = Pipe()
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return
        }
    }
}

enum HolySessionRuntime: String, Codable, CaseIterable, Identifiable {
    case shell
    case claude
    case codex
    case antigravity
    case opencode
    case shoggoth

    static let rosterOrder: [HolySessionRuntime] = [
        .antigravity, .claude, .codex, .shoggoth, .opencode, .shell,
    ]

    static let optionalRosterOrder: [HolySessionRuntime?] =
        rosterOrder.map(Optional.some) + [nil]

    var id: String { rawValue }

    var executableName: String { self == .antigravity ? "agy" : (self == .shoggoth ? "holy-shoggoth" : rawValue) }

    var displayName: String {
        switch self {
        case .shell: "Shell"
        case .claude: "Claude"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .opencode: "OpenCode"
        case .shoggoth: "Holy Shoggoth"
        }
    }
}

enum HolySessionPhase: String, Codable, CaseIterable {
    case active
    case working
    case waitingInput
    case completed
    case failed

    var displayName: String {
        switch self {
        case .active: "Ready"
        case .working: "Working"
        case .waitingInput: "Needs Input"
        case .completed: "Complete"
        case .failed: "Issue"
        }
    }
}

enum HolySessionAttention: String, CaseIterable {
    case none
    case watch
    case needsInput
    case failure
    case conflict
    case done

    var displayName: String {
        switch self {
        case .none: "Calm"
        case .watch: "Watch"
        case .needsInput: "Needs Input"
        case .failure: "Failure"
        case .conflict: "Conflict"
        case .done: "Done"
        }
    }
}

/// The complete, user-visible session indicator vocabulary.
///
/// Rich runtime telemetry deliberately does not leak into this enum. Every
/// case answers one question only: active work, work nobody has confirmed,
/// human attention, unread work, or age. Adding another glyph requires
/// changing this contract and its tests.
enum HolySessionAttentionKind: String, Codable, Equatable, Hashable, CaseIterable {
    case conflict
    case working
    /// A working claim whose lease ran out with no newer hook. Holy cannot
    /// tell a long operation from a lost Stop or a wedged agent, so this is
    /// neither the spinner nor a request for the human nor an idle dot.
    case unverifiedWork
    /// An unresolved demand on the human: a question or permission the agent
    /// is waiting on, or a failed turn nobody has looked at yet.
    case needsUser
    case unread
    case usedToday
    case inactive
    case sleeping
}

struct HolySessionAttentionMetadata: Codable, Equatable, Identifiable {
    static let currentSeenTrackingVersion = 3
    static let currentNotificationTrackingVersion = 1

    let sessionID: UUID
    var lastSeenAt: Date?
    /// Canonical tmux-backed acknowledgement. `lastSeenAt` remains the cached
    /// human-activity clock; this value says which producer event was actually
    /// visible and therefore may clear unread or a failed-turn demand.
    var sharedSeenState: HolyAgentSeenState?
    var seenEvidenceSignature: String?
    var lastAttentionEvidenceSignature: String?
    var lastAttentionBecameAvailableAt: Date?
    var lastAttentionWasWaiting: Bool?
    var lastAgentFinishedAt: Date?
    var lastAgentFinishedSource: String?
    var lastAgentFinishedReasonCode: String?
    var lastAttentionWasActiveWork: Bool?
    /// Nil identifies rows written while seen tracking was disabled. Restore
    /// baselines those rows once so the hook rollout cannot badge-storm every
    /// historical session.
    var seenTrackingVersion: Int?
    /// The last hook event incorporated into attention metadata. The token is
    /// opaque and contains no prompt or response text.
    var lastAuthoritativeEventID: String?
    var lastAuthoritativeFinishedEventID: String?
    var lastAuthoritativeUsedEventID: String?
    /// Producer and receipt clocks stay separate. The producer occurrence is
    /// preserved exactly so every viewer rebuilds identical recency; callers
    /// clamp it against their observation clock only for operational leases.
    var lastAuthoritativeEventOccurredAt: Date?
    var lastAuthoritativeEventObservedAt: Date?
    /// Human recency: advanced only by a committed `user-prompt` envelope,
    /// meaning the operator actually submitted something to this session.
    /// Agent events, finishes, restores, focus sweeps, and boot baselines
    /// can never advance it — blue is earned, not inherited.
    var lastUsedAt: Date?
    /// Persists which actionable producer event has already scheduled an OS
    /// notification, preventing both restart duplicates and offline-event loss.
    var notificationTrackingVersion: Int?
    var notificationTrackingStartedAt: Date?
    var lastNotifiedAuthoritativeEventID: String?
    /// Monotonic producer-order watermark paired with the event ID above.
    /// This prevents an older durable finish register from replaying after a
    /// newer question or failure has already been handled.
    var lastNotifiedEventAtMilliseconds: Int64?
    var updatedAt: Date

    var id: UUID { sessionID }

    init(
        sessionID: UUID,
        lastSeenAt: Date? = nil,
        sharedSeenState: HolyAgentSeenState? = nil,
        seenEvidenceSignature: String? = nil,
        lastAttentionEvidenceSignature: String? = nil,
        lastAttentionBecameAvailableAt: Date? = nil,
        lastAttentionWasWaiting: Bool? = nil,
        lastAgentFinishedAt: Date? = nil,
        lastAgentFinishedSource: String? = nil,
        lastAgentFinishedReasonCode: String? = nil,
        lastAttentionWasActiveWork: Bool? = nil,
        seenTrackingVersion: Int? = nil,
        lastAuthoritativeEventID: String? = nil,
        lastAuthoritativeFinishedEventID: String? = nil,
        lastAuthoritativeUsedEventID: String? = nil,
        lastAuthoritativeEventOccurredAt: Date? = nil,
        lastAuthoritativeEventObservedAt: Date? = nil,
        lastUsedAt: Date? = nil,
        notificationTrackingVersion: Int? = nil,
        notificationTrackingStartedAt: Date? = nil,
        lastNotifiedAuthoritativeEventID: String? = nil,
        lastNotifiedEventAtMilliseconds: Int64? = nil,
        updatedAt: Date = .init()
    ) {
        self.sessionID = sessionID
        self.lastSeenAt = lastSeenAt
        self.sharedSeenState = sharedSeenState
        self.seenEvidenceSignature = seenEvidenceSignature
        self.lastAttentionEvidenceSignature = lastAttentionEvidenceSignature
        self.lastAttentionBecameAvailableAt = lastAttentionBecameAvailableAt
        self.lastAttentionWasWaiting = lastAttentionWasWaiting
        self.lastAgentFinishedAt = lastAgentFinishedAt
        self.lastAgentFinishedSource = lastAgentFinishedSource
        self.lastAgentFinishedReasonCode = lastAgentFinishedReasonCode
        self.lastAttentionWasActiveWork = lastAttentionWasActiveWork
        self.seenTrackingVersion = seenTrackingVersion
        self.lastAuthoritativeEventID = lastAuthoritativeEventID
        self.lastAuthoritativeFinishedEventID = lastAuthoritativeFinishedEventID
        self.lastAuthoritativeUsedEventID = lastAuthoritativeUsedEventID
        self.lastAuthoritativeEventOccurredAt = lastAuthoritativeEventOccurredAt
        self.lastAuthoritativeEventObservedAt = lastAuthoritativeEventObservedAt
        self.lastUsedAt = lastUsedAt
        self.notificationTrackingVersion = notificationTrackingVersion
        self.notificationTrackingStartedAt = notificationTrackingStartedAt
        self.lastNotifiedAuthoritativeEventID = lastNotifiedAuthoritativeEventID
        self.lastNotifiedEventAtMilliseconds = lastNotifiedEventAtMilliseconds
        self.updatedAt = updatedAt
    }
}

extension HolySessionAttentionMetadata {
    /// Reason code that marks an envelope as direct human use. Only a
    /// submitted prompt advances the blue recency axis, which makes it
    /// immune by construction to launch sweeps and attach-all seeding.
    static let humanUseReasonCode = HolyAgentStateTransport.humanUseReasonCode

    @discardableResult
    mutating func migrateSeenTracking(at date: Date) -> Bool {
        guard seenTrackingVersion != Self.currentSeenTrackingVersion else { return false }
        seenTrackingVersion = Self.currentSeenTrackingVersion
        // v3 removes the machine-local first-adoption baseline. A fresh cache
        // and an upgraded cache must render the same host truth. Pre-v3 seen
        // and prompt recency existed only on this viewing machine, so neither
        // may survive as authority while the tmux registers are absent.
        lastSeenAt = nil
        lastUsedAt = nil
        sharedSeenState = nil
        lastAuthoritativeUsedEventID = nil
        updatedAt = date
        return true
    }

    @discardableResult
    mutating func baselineNotificationTracking(at date: Date) -> Bool {
        guard notificationTrackingVersion != Self.currentNotificationTrackingVersion else { return false }
        notificationTrackingVersion = Self.currentNotificationTrackingVersion
        notificationTrackingStartedAt = date
        updatedAt = date
        return true
    }

    @discardableResult
    mutating func record(
        envelope: HolyAgentStateEnvelope,
        observedAt: Date
    ) -> Bool {
        guard lastAuthoritativeEventID != envelope.eventIdentity else { return false }
        let occurredAt = envelope.occurredAt
        lastAuthoritativeEventID = envelope.eventIdentity
        lastAuthoritativeEventOccurredAt = occurredAt
        lastAuthoritativeEventObservedAt = observedAt
        if envelope.reasonCode == Self.humanUseReasonCode {
            lastAuthoritativeUsedEventID = envelope.eventIdentity
            lastUsedAt = max(lastUsedAt ?? .distantPast, occurredAt)
        }
        lastAttentionWasActiveWork = envelope.lifecycle == .working
        switch envelope.lifecycle {
        case .finished:
            lastAuthoritativeFinishedEventID = envelope.eventIdentity
            lastAgentFinishedAt = occurredAt
            lastAgentFinishedSource = envelope.source
            lastAgentFinishedReasonCode = envelope.reasonCode
        case .working, .needsUser, .failed, .idle, .ended:
            // A question or failure is actionable, but it is not a completed
            // reply. When its operational lease expires it must degrade to
            // recency, never masquerade as the white unread-finish dot.
            break
        }
        updatedAt = observedAt
        return true
    }

    /// Incorporates the independent durable completion register without
    /// replacing the latest lifecycle register (which may already be `ended`).
    @discardableResult
    mutating func recordFinished(
        envelope: HolyAgentStateEnvelope,
        observedAt: Date
    ) -> Bool {
        guard envelope.lifecycle == .finished else {
            return false
        }
        let occurredAt = envelope.occurredAt
        if let lastAgentFinishedAt {
            if occurredAt < lastAgentFinishedAt {
                return false
            }
            if occurredAt == lastAgentFinishedAt,
               envelope.eventIdentity <= (lastAuthoritativeFinishedEventID ?? "") {
                return false
            }
        } else if lastAuthoritativeFinishedEventID == envelope.eventIdentity {
            return false
        }

        lastAuthoritativeFinishedEventID = envelope.eventIdentity
        lastAgentFinishedAt = occurredAt
        lastAgentFinishedSource = envelope.source
        lastAgentFinishedReasonCode = envelope.reasonCode
        updatedAt = observedAt
        return true
    }

    /// Incorporates the independent durable user-prompt register without
    /// letting later tool or completion events manufacture or erase blue.
    @discardableResult
    mutating func recordUsed(
        envelope: HolyAgentStateEnvelope,
        observedAt: Date
    ) -> Bool {
        guard envelope.reasonCode == Self.humanUseReasonCode else { return false }
        let occurredAt = envelope.occurredAt
        if let lastUsedAt {
            if occurredAt < lastUsedAt { return false }
            if occurredAt == lastUsedAt,
               envelope.eventIdentity <= (lastAuthoritativeUsedEventID ?? "") {
                return false
            }
        } else if lastAuthoritativeUsedEventID == envelope.eventIdentity {
            return false
        }

        lastAuthoritativeUsedEventID = envelope.eventIdentity
        lastUsedAt = occurredAt
        updatedAt = observedAt
        return true
    }

    /// Replaces the local cache with the owning tmux session's atomic seen
    /// value. Applying `unread` clears both the event acknowledgement and the
    /// read-activity clock; a missing or malformed register never calls here.
    @discardableResult
    mutating func applySharedSeenState(
        _ state: HolyAgentSeenState,
        observedAt: Date
    ) -> Bool {
        if let sharedSeenState {
            guard state.isNewer(than: sharedSeenState) else { return false }
        }
        sharedSeenState = state
        lastSeenAt = state.seenAt
        seenTrackingVersion = Self.currentSeenTrackingVersion
        updatedAt = observedAt
        return true
    }

    var latestAuthoritativeEventAtMilliseconds: Int64? {
        [
            lastAuthoritativeEventOccurredAt,
            lastAgentFinishedAt,
            lastUsedAt,
        ]
        .compactMap { date -> Int64? in
            guard let date else { return nil }
            let milliseconds = date.timeIntervalSince1970 * 1_000
            guard milliseconds.isFinite,
                  milliseconds >= 1,
                  milliseconds < 0x1p63 else { return nil }
            return Int64(milliseconds.rounded(.down))
        }
        .max()
    }

    var acknowledgedAuthoritativeEventAt: Date? {
        sharedSeenState?.acknowledgedEventAt ?? lastSeenAt
    }

    /// Operator-initiated "Mark Unread": clears the seen timestamp so the
    /// finished reply reads as unread again. The next genuine visit re-marks
    /// seen through the ordinary event-driven path. Never touches
    /// `lastUsedAt` — marking unread is not using the session.
    @discardableResult
    mutating func markUnread(at date: Date) -> Bool {
        guard lastAgentFinishedAt != nil, lastSeenAt != nil else { return false }
        lastSeenAt = nil
        sharedSeenState = nil
        updatedAt = date
        return true
    }

    var hasUnreadAgentReply: Bool {
        guard let lastAgentFinishedAt else { return false }
        return lastAgentFinishedAt > (acknowledgedAuthoritativeEventAt ?? .distantPast)
    }

    /// Advances notification acknowledgement without ever moving backward.
    /// Focused visibility and successful system scheduling both use this same
    /// operation, so an older independent register cannot become a late alert.
    @discardableResult
    mutating func acknowledgeAuthoritativeNotification(
        eventID: String,
        occurredAtMilliseconds: Int64,
        at date: Date
    ) -> Bool {
        if let previousMilliseconds = lastNotifiedEventAtMilliseconds {
            if occurredAtMilliseconds < previousMilliseconds {
                return false
            }
            if occurredAtMilliseconds == previousMilliseconds,
               eventID <= (lastNotifiedAuthoritativeEventID ?? "") {
                return false
            }
        } else if lastNotifiedAuthoritativeEventID == eventID {
            return false
        }

        lastNotifiedAuthoritativeEventID = eventID
        lastNotifiedEventAtMilliseconds = occurredAtMilliseconds
        updatedAt = date
        return true
    }
}

struct HolySessionAttentionPresentation: Equatable {
    let kind: HolySessionAttentionKind
    let symbolName: String
    let title: String
    let detail: String?
    let isProminent: Bool
    let becameAvailableAt: Date?

    var helpText: String {
        guard let detail, !detail.isEmpty else { return title }
        return "\(title): \(detail)"
    }

    /// The one face of a working claim nobody has renewed inside its lease.
    /// It names what Holy does not know and shows the hook it last heard, so
    /// the row can never be read as a question, a failure or a rest. Its age
    /// counts from that last hook: the silence, not the moment Holy noticed.
    static func unverifiedWork(
        envelope: HolyAgentStateEnvelope?,
        deliveryIssueDetail: String? = nil
    ) -> Self {
        .init(
            kind: .unverifiedWork,
            symbolName: HolySessionIndicatorPolicy.unverifiedWorkSymbolName,
            title: HolySessionIndicatorPolicy.unverifiedWorkTitle,
            detail: [
                HolySessionIndicatorPolicy.unverifiedWorkExplanation,
                envelope.map(HolyAgentNotificationPolicy.workingLeaseEvidenceDetail(for:)),
                deliveryIssueDetail,
            ]
            .compactMap(\.self)
            .joined(separator: " · "),
            isProminent: true,
            becameAvailableAt: envelope?.occurredAt
        )
    }
}

/// Pure evidence consumed by the roster indicator policy. There is
/// intentionally no preview, title, spinner glyph, or screen-text field here.
struct HolySessionIndicatorEvidence: Equatable {
    let lifecycle: HolyAgentLifecycleState?
    let lifecycleOccurredAt: Date?
    let processExited: Bool
    let lastAgentFinishedAt: Date?
    let lastSeenAt: Date?
    /// Producer watermark carried by the shared tmux acknowledgement. When
    /// present it decides event acknowledgement; `lastSeenAt` remains the
    /// shared read-activity clock cached for the inactive/sleeping axis.
    var lastSeenAuthoritativeEventAt: Date?
    let lastUsedAt: Date
    /// Durable-register process evidence from the tmux monitor: whether the
    /// pane that published the latest working claim still runs a non-shell
    /// foreground process. nil means unknown and degrades to lease behavior.
    var producerProcessAlive: Bool?
    /// Last output activity in the producer pane's window. Diagnostic only:
    /// pane redraws are not hook traffic and cannot renew a working lease.
    var producerLastOutputAt: Date?
    /// Latest moment anything happened here on any axis — human prompt,
    /// agent event, or the operator reading the session. Splits plain grey
    /// (quiet for you, but alive) from sleeping (dormant on every axis).
    /// nil degrades to `lastUsedAt`.
    var lastActivityAt: Date?
    /// Diagnostic only. Screen redraws cannot renew an expired hook lease.
    let scrapePhase: HolySessionPhase?
    let now: Date
}

enum HolySessionIndicatorPolicy {
    static let workingLease: TimeInterval = 30 * 60
    static let needsUserLease: TimeInterval = 30 * 60
    static let usedTodayInterval: TimeInterval = 24 * 60 * 60
    static let sleepingInterval: TimeInterval = 48 * 60 * 60
    /// How finely the roster reads a lease. The attention clock ticks at this
    /// interval, so an expiry is drawn at most this late; a working claim
    /// renewed inside it is already current and need not be republished.
    static let leaseClockResolution = HolyAgentStateIngestion.leaseClockResolution

    /// The label, in the roster and in the desktop alert, for a working claim
    /// whose lease ran out. It states what Holy observed and nothing more.
    static let unverifiedWorkTitle = "No recent progress report"
    static let unverifiedWorkSymbolName = "circle.dashed"
    static var unverifiedWorkExplanation: String {
        "Working or stalled, Holy cannot tell: no hook has reported in "
            + "\(Int(workingLease / 60)) minutes or more"
    }

    static func kind(
        for evidence: HolySessionIndicatorEvidence,
        workingLease: TimeInterval = workingLease,
        needsUserLease: TimeInterval = needsUserLease,
        usedTodayInterval: TimeInterval = usedTodayInterval,
        sleepingInterval: TimeInterval = sleepingInterval
    ) -> HolySessionAttentionKind {
        if !evidence.processExited,
           let lifecycle = evidence.lifecycle {
            switch lifecycle {
            case .needsUser, .failed:
                if let occurredAt = evidence.lifecycleOccurredAt {
                    // A question or permission prompt keeps demanding until
                    // answered — looking at it resolves nothing. A failed
                    // turn is different: it asks for nothing but eyes, so
                    // seeing the session after the failure acknowledges it
                    // and the row falls back to the ordinary axes.
                    let acknowledgedAt = evidence.lastSeenAuthoritativeEventAt
                        ?? evidence.lastSeenAt
                        ?? .distantPast
                    let acknowledged = lifecycle == .failed
                        && acknowledgedAt >= occurredAt
                    let age = evidence.now.timeIntervalSince(occurredAt)
                    if !acknowledged, age >= 0, age < needsUserLease {
                        return .needsUser
                    }
                }
            case .working:
                // A process may invalidate a claim, but only a newer hook event
                // can renew its lease. Neither process/window activity nor a
                // screen-derived working phase proves continuing progress.
                if evidence.producerProcessAlive != false,
                   let occurredAt = evidence.lifecycleOccurredAt {
                    let age = evidence.now.timeIntervalSince(occurredAt)
                    if age >= 0, age < workingLease {
                        return .working
                    }

                    if age >= workingLease {
                        // The claim outlived its lease with no newer hook. A
                        // long operation, a lost Stop and a wedged agent all
                        // look like this from here, so the row says only
                        // that. It asks the human nothing, and reading it
                        // settles the alert, never the state: looking at a
                        // session proves nothing about whether its agent
                        // stopped.
                        return .unverifiedWork
                    }
                }
            case .finished, .idle, .ended:
                break
            }
        }

        if let finishedAt = evidence.lastAgentFinishedAt,
           finishedAt > (
               evidence.lastSeenAuthoritativeEventAt
                   ?? evidence.lastSeenAt
                   ?? .distantPast
           ) {
            return .unread
        }

        // Blue is earned by human use alone, but the aging axis below it
        // keys off the whole session going quiet: a session whose agent
        // replied an hour ago is not "sleeping" just because the operator
        // has not prompted it since yesterday.
        let humanAge = max(0, evidence.now.timeIntervalSince(evidence.lastUsedAt))
        if humanAge < usedTodayInterval {
            return .usedToday
        }
        let activityAnchor = max(evidence.lastActivityAt ?? evidence.lastUsedAt, evidence.lastUsedAt)
        let activityAge = max(0, evidence.now.timeIntervalSince(activityAnchor))
        if activityAge < sleepingInterval {
            return .inactive
        }
        return .sleeping
    }
}

struct HolyAgentNotificationEvidence {
    let envelope: HolyAgentStateEnvelope
    let observedAt: Date
    let trackingStartedAt: Date
    let lastNotifiedEventID: String?
    let lastNotifiedOccurredAtMilliseconds: Int64?
    let processExited: Bool
    var producerProcessAlive: Bool?
    let now: Date
}

/// Restart-stable notification gate. `trackingStartedAt` is persisted at the
/// first hook-aware launch: older register contents are adopted silently,
/// while events committed during a later app absence still notify once.
enum HolyAgentNotificationPolicy {
    static let requestIdentifierPrefix = "holy-agent|"

    static func requestIdentifier(
        sessionID: UUID,
        envelope: HolyAgentStateEnvelope
    ) -> String {
        requestIdentifier(sessionID: sessionID, eventID: eventID(for: envelope))
    }

    /// A derived deadline is not a fabricated producer lifecycle. Keep the
    /// original hook identity and give its one expiry alert a separate key.
    static func eventID(for envelope: HolyAgentStateEnvelope) -> String {
        envelope.lifecycle == .working
            ? "\(envelope.eventIdentity)|working-lease-expired"
            : envelope.eventIdentity
    }

    static func isWorkingLeaseEventID(_ eventID: String) -> Bool {
        eventID.split(separator: "|").count == 3 && eventID.hasSuffix("|working-lease-expired")
    }

    static func workingLeaseExpiresAt(for envelope: HolyAgentStateEnvelope) -> Date {
        envelope.occurredAt.addingTimeInterval(HolySessionIndicatorPolicy.workingLease)
    }

    static func isWorkingLeaseExpired(_ envelope: HolyAgentStateEnvelope, at date: Date) -> Bool {
        envelope.lifecycle == .working && date >= workingLeaseExpiresAt(for: envelope)
    }

    static func alertOccurredAtMilliseconds(
        envelope: HolyAgentStateEnvelope,
        observedAt: Date
    ) -> Int64 {
        if envelope.lifecycle == .working {
            return timestampMilliseconds(for: workingLeaseExpiresAt(for: envelope))
        }
        return committedAtMilliseconds(envelope: envelope, observedAt: observedAt)
    }

    static func sharedSeenAcknowledges(
        _ envelope: HolyAgentStateEnvelope,
        state: HolyAgentSeenState?
    ) -> Bool {
        guard let state else { return false }
        if envelope.lifecycle == .working {
            return state.acknowledges(eventAtMilliseconds: timestampMilliseconds(
                for: workingLeaseExpiresAt(for: envelope)
            ))
        }
        return state.acknowledgesNotification(for: envelope)
    }

    static func workingLeaseEvidenceDetail(for envelope: HolyAgentStateEnvelope) -> String {
        "Working hook \(envelope.eventIdentity) at \(envelope.occurredAt.ISO8601Format()); "
            + "lease expired \(workingLeaseExpiresAt(for: envelope).ISO8601Format()) without a newer hook"
    }

    static func requestIdentifier(
        sessionID: UUID,
        eventID: String
    ) -> String {
        "\(requestIdentifierPrefix)\(sessionID.uuidString)|\(eventID)"
    }

    static func shouldNotify(for evidence: HolyAgentNotificationEvidence) -> Bool {
        let committedAtMilliseconds = alertOccurredAtMilliseconds(
            envelope: evidence.envelope,
            observedAt: evidence.observedAt
        )
        let trackingStartedAtMilliseconds = timestampMilliseconds(for: evidence.trackingStartedAt)
        guard committedAtMilliseconds >= trackingStartedAtMilliseconds,
              isAfterAcknowledgement(
                eventID: eventID(for: evidence.envelope),
                occurredAtMilliseconds: committedAtMilliseconds,
                lastEventID: evidence.lastNotifiedEventID,
                lastOccurredAtMilliseconds: evidence.lastNotifiedOccurredAtMilliseconds
              ) else {
            return false
        }
        switch evidence.envelope.lifecycle {
        case .finished:
            return true
        case .needsUser, .failed:
            guard !evidence.processExited else { return false }
            let age = evidence.now.timeIntervalSince(
                Date(timeIntervalSince1970: TimeInterval(committedAtMilliseconds) / 1_000)
            )
            return age >= 0 && age < HolySessionIndicatorPolicy.needsUserLease
        case .working:
            return !evidence.processExited
                && evidence.producerProcessAlive != false
                && isWorkingLeaseExpired(evidence.envelope, at: evidence.now)
        case .idle, .ended:
            return false
        }
    }

    static func committedAtMilliseconds(
        envelope: HolyAgentStateEnvelope,
        observedAt: Date
    ) -> Int64 {
        min(envelope.occurredAtMilliseconds, timestampMilliseconds(for: observedAt))
    }

    static func timestampMilliseconds(for date: Date) -> Int64 {
        let value = date.timeIntervalSince1970 * 1_000
        guard value.isFinite else { return value.sign == .minus ? Int64.min : Int64.max }
        if value <= Double(Int64.min) { return Int64.min }
        if value >= Double(Int64.max) { return Int64.max }
        return Int64(value.rounded(.down))
    }

    private static func isAfterAcknowledgement(
        eventID: String,
        occurredAtMilliseconds: Int64,
        lastEventID: String?,
        lastOccurredAtMilliseconds: Int64?
    ) -> Bool {
        guard let lastOccurredAtMilliseconds else {
            return eventID != lastEventID
        }
        if occurredAtMilliseconds != lastOccurredAtMilliseconds {
            return occurredAtMilliseconds > lastOccurredAtMilliseconds
        }
        return eventID > (lastEventID ?? "")
    }
}

enum HolyLaunchConflictSeverity: String, Equatable {
    case warning
    case blocking

    var displayName: String {
        switch self {
        case .warning: "Warning"
        case .blocking: "Block"
        }
    }
}

enum HolyLaunchConflictKind: String, Equatable {
    case sharedWorktree
    case sharedBranch

    var displayName: String {
        switch self {
        case .sharedWorktree: "Shared Worktree"
        case .sharedBranch: "Shared Branch"
        }
    }
}

struct HolyLaunchConflict: Equatable, Identifiable {
    let kind: HolyLaunchConflictKind
    let severity: HolyLaunchConflictSeverity
    let headline: String
    let detail: String
    let relatedSessionTitles: [String]

    var id: String {
        "\(kind.rawValue):\(headline)"
    }
}

struct HolyLaunchGuardrail: Equatable {
    let conflicts: [HolyLaunchConflict]

    static let clear = Self(conflicts: [])

    var isClear: Bool {
        conflicts.isEmpty
    }

    var hasBlockingConflict: Bool {
        conflicts.contains(where: { $0.severity == .blocking })
    }

    var hasWarningConflict: Bool {
        conflicts.contains(where: { $0.severity == .warning })
    }

    var requiresOverride: Bool {
        !hasBlockingConflict && hasWarningConflict
    }

    var headline: String {
        if hasBlockingConflict {
            return "Launch blocked by active ownership"
        }

        if hasWarningConflict {
            return "Launch review required"
        }

        return "Launch is clear"
    }

    var detail: String {
        if hasBlockingConflict {
            return "This draft targets a worktree that is already active. Archive the current owner or choose a different worktree."
        }

        if hasWarningConflict {
            return "This draft would share branch ownership with an active session. Continue only if you want overlapping branch responsibility."
        }

        return "No active launch conflicts were detected."
    }

    var overrideLabel: String {
        "Allow launch despite shared branch ownership"
    }

    func allowsLaunch(allowOverride: Bool) -> Bool {
        if hasBlockingConflict {
            return false
        }

        if requiresOverride {
            return allowOverride
        }

        return true
    }
}

enum HolySessionSignalKind: String, Codable, CaseIterable {
    case coordination
    case approval
    case progress
    case reading
    case editing
    case command
    case failure
    case completion

    var displayName: String {
        switch self {
        case .coordination: "Coordination"
        case .approval: "Approval"
        case .progress: "Progress"
        case .reading: "Reading"
        case .editing: "Editing"
        case .command: "Command"
        case .failure: "Failure"
        case .completion: "Completion"
        }
    }
}

struct HolySessionSignal: Codable, Equatable, Identifiable {
    let kind: HolySessionSignalKind
    let headline: String
    let detail: String

    var id: String {
        "\(kind.rawValue):\(headline)"
    }
}

struct HolySessionCommandTelemetry: Codable, Equatable {
    var runCount: Int = 0
    var failureCount: Int = 0
    var lastExitCode: Int?
    var lastDurationNanoseconds: UInt64?
    var lastCompletedAt: Date?

    static let empty = Self()

    var successCount: Int {
        max(0, runCount - failureCount)
    }

    var lastOutcomeText: String {
        guard let lastExitCode else {
            return runCount == 0 ? "No commands finished yet" : "Last command finished"
        }

        if lastExitCode == 0 {
            return "Succeeded"
        }

        return "Failed (\(lastExitCode))"
    }

    var lastDurationText: String {
        guard let lastDurationNanoseconds else { return "Unknown" }

        let nanoseconds = Double(lastDurationNanoseconds)
        let milliseconds = nanoseconds / 1_000_000
        let seconds = nanoseconds / 1_000_000_000

        if seconds >= 60 {
            return String(format: "%.1f min", seconds / 60)
        }

        if seconds >= 1 {
            return String(format: "%.1f s", seconds)
        }

        return String(format: "%.0f ms", milliseconds)
    }

    var recentSignal: HolySessionSignal? {
        guard let lastCompletedAt else { return nil }
        guard Date().timeIntervalSince(lastCompletedAt) <= 30 else { return nil }

        return completionSignal
    }

    var historicalSignal: HolySessionSignal? {
        completionSignal
    }

    private var completionSignal: HolySessionSignal? {
        guard lastCompletedAt != nil else { return nil }

        let detail = "Last command completed in \(lastDurationText)."

        if let lastExitCode {
            if lastExitCode == 0 {
                return .init(
                    kind: .command,
                    headline: "Last command succeeded",
                    detail: detail
                )
            }

            return .init(
                kind: .failure,
                headline: "Last command failed with exit code \(lastExitCode)",
                detail: detail
            )
        }

        return .init(
            kind: .command,
            headline: "Last command finished",
            detail: detail
        )
    }

    mutating func recordCompletion(exitCode: Int?, durationNanoseconds: UInt64, completedAt: Date) {
        runCount += 1
        if let exitCode, exitCode != 0 {
            failureCount += 1
        }
        lastExitCode = exitCode
        lastDurationNanoseconds = durationNanoseconds
        lastCompletedAt = completedAt
    }
}

enum HolySessionBudgetStatus: String, Codable {
    case none
    case healthy
    case warning
    case exceeded

    var displayName: String {
        switch self {
        case .none: "No Budget"
        case .healthy: "Within Budget"
        case .warning: "Budget Watch"
        case .exceeded: "Budget Exceeded"
        }
    }
}

enum HolySessionBudgetEnforcementPolicy: String, Codable, CaseIterable {
    case warn
    case requireApproval

    var displayName: String {
        switch self {
        case .warn:
            return "Warn"
        case .requireApproval:
            return "Require Approval"
        }
    }
}

struct HolySessionBudget: Codable, Equatable {
    var tokenLimit: Int?
    var costLimitUSD: Double?
    var warningThreshold: Double = 0.8
    var enforcementPolicy: HolySessionBudgetEnforcementPolicy = .warn

    static let none = Self()

    var isConfigured: Bool {
        tokenLimit != nil || costLimitUSD != nil
    }
}

struct HolySessionBudgetTelemetry: Codable, Equatable {
    var inputTokens: Int?
    var outputTokens: Int?
    var totalTokens: Int?
    var estimatedCostUSD: Double?
    var lastUpdatedAt: Date?
    var evidence: String?

    static let empty = Self()

    var resolvedTotalTokens: Int? {
        if let totalTokens {
            return totalTokens
        }

        guard inputTokens != nil || outputTokens != nil else { return nil }
        return (inputTokens ?? 0) + (outputTokens ?? 0)
    }

    var hasUsage: Bool {
        resolvedTotalTokens != nil || estimatedCostUSD != nil
    }
}

enum HolySessionActivityKind: String, Codable {
    case idle
    case approval
    case planningQuestion
    case progress
    case swarming
    case reading
    case editing
    case command
    case stalled
    case looping
    case failure
    case completion

    var displayName: String {
        switch self {
        case .idle: "Idle"
        case .approval: "Needs Approval"
        case .planningQuestion: "Planning Questions"
        case .progress: "Progress"
        case .swarming: "Swarming"
        case .reading: "Reading"
        case .editing: "Editing"
        case .command: "Command"
        case .stalled: "Stalled"
        case .looping: "Looping"
        case .failure: "Failure"
        case .completion: "Complete"
        }
    }
}

struct HolySessionRuntimeTelemetry: Codable, Equatable {
    var activityKind: HolySessionActivityKind = .idle
    var headline: String?
    var detail: String?
    var command: String?
    var filePath: String?
    var nextStepHint: String?
    var artifactSummary: String?
    var artifactPath: String?
    var progressPercent: Int?
    var stagnantSeconds: Int?
    var repeatedEvidenceCount: Int?
    var lastUpdatedAt: Date?
    var evidence: String?

    static let empty = Self()

    var isMeaningful: Bool {
        activityKind != .idle
            || headline != nil
            || detail != nil
            || command != nil
            || filePath != nil
            || nextStepHint != nil
            || artifactSummary != nil
            || artifactPath != nil
            || progressPercent != nil
            || stagnantSeconds != nil
            || repeatedEvidenceCount != nil
    }
}

struct HolyArchivedSession: Codable, Identifiable, Equatable {
    let id: UUID
    let sourceSessionID: UUID
    var record: HolySessionRecord
    var phase: HolySessionPhase
    var preview: String
    var signals: [HolySessionSignal]
    var commandTelemetry: HolySessionCommandTelemetry
    var budgetTelemetry: HolySessionBudgetTelemetry
    var runtimeTelemetry: HolySessionRuntimeTelemetry
    var gitSnapshot: HolyGitSnapshot?
    var lastKnownWorkingDirectory: String?
    var lastActivityAt: Date
    var archivedAt: Date
    var recoveryReason: String?
    var recoveryCleanupSummary: String?
    /// Identity of the cold-boot event that archived this session. Every row
    /// swept by one supervisor cold-boot pass shares one id, so the restore
    /// surface can scope "this reboot" exactly instead of guessing from
    /// wall-clock proximity. Nil on rows persisted before the marker existed
    /// and on rows not archived by a cold boot.
    var recoveryBootBatchID: UUID?

    init(
        id: UUID = UUID(),
        sourceSessionID: UUID,
        record: HolySessionRecord,
        phase: HolySessionPhase,
        preview: String,
        signals: [HolySessionSignal],
        commandTelemetry: HolySessionCommandTelemetry,
        budgetTelemetry: HolySessionBudgetTelemetry,
        runtimeTelemetry: HolySessionRuntimeTelemetry,
        gitSnapshot: HolyGitSnapshot?,
        lastKnownWorkingDirectory: String?,
        lastActivityAt: Date,
        archivedAt: Date = .init(),
        recoveryReason: String? = nil,
        recoveryCleanupSummary: String? = nil,
        recoveryBootBatchID: UUID? = nil
    ) {
        self.id = id
        self.sourceSessionID = sourceSessionID
        self.record = record
        self.phase = phase
        self.preview = preview
        self.signals = signals
        self.commandTelemetry = commandTelemetry
        self.budgetTelemetry = budgetTelemetry
        self.runtimeTelemetry = runtimeTelemetry
        self.gitSnapshot = gitSnapshot
        self.lastKnownWorkingDirectory = lastKnownWorkingDirectory
        self.lastActivityAt = lastActivityAt
        self.archivedAt = archivedAt
        self.recoveryReason = recoveryReason
        self.recoveryCleanupSummary = recoveryCleanupSummary
        self.recoveryBootBatchID = recoveryBootBatchID
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case sourceSessionID
        case record
        case phase
        case preview
        case signals
        case commandTelemetry
        case budgetTelemetry
        case runtimeTelemetry
        case gitSnapshot
        case lastKnownWorkingDirectory
        case lastActivityAt
        case archivedAt
        case recoveryReason
        case recoveryCleanupSummary
        case recoveryBootBatchID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        sourceSessionID = try container.decode(UUID.self, forKey: .sourceSessionID)
        record = try container.decode(HolySessionRecord.self, forKey: .record)
        phase = try container.decode(HolySessionPhase.self, forKey: .phase)
        preview = try container.decodeIfPresent(String.self, forKey: .preview) ?? ""
        signals = try container.decodeIfPresent([HolySessionSignal].self, forKey: .signals) ?? []
        commandTelemetry = try container.decodeIfPresent(HolySessionCommandTelemetry.self, forKey: .commandTelemetry) ?? .empty
        budgetTelemetry = try container.decodeIfPresent(HolySessionBudgetTelemetry.self, forKey: .budgetTelemetry) ?? .empty
        runtimeTelemetry = try container.decodeIfPresent(HolySessionRuntimeTelemetry.self, forKey: .runtimeTelemetry) ?? .empty
        gitSnapshot = try container.decodeIfPresent(HolyGitSnapshot.self, forKey: .gitSnapshot)
        lastKnownWorkingDirectory = try container.decodeIfPresent(String.self, forKey: .lastKnownWorkingDirectory)
        lastActivityAt = try container.decodeIfPresent(Date.self, forKey: .lastActivityAt) ?? record.updatedAt
        archivedAt = try container.decodeIfPresent(Date.self, forKey: .archivedAt) ?? .init()
        recoveryReason = try container.decodeIfPresent(String.self, forKey: .recoveryReason)
        recoveryCleanupSummary = try container.decodeIfPresent(String.self, forKey: .recoveryCleanupSummary)
        recoveryBootBatchID = try container.decodeIfPresent(UUID.self, forKey: .recoveryBootBatchID)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(sourceSessionID, forKey: .sourceSessionID)
        try container.encode(record, forKey: .record)
        try container.encode(phase, forKey: .phase)
        try container.encode(preview, forKey: .preview)
        try container.encode(signals, forKey: .signals)
        try container.encode(commandTelemetry, forKey: .commandTelemetry)
        try container.encode(budgetTelemetry, forKey: .budgetTelemetry)
        try container.encode(runtimeTelemetry, forKey: .runtimeTelemetry)
        try container.encode(gitSnapshot, forKey: .gitSnapshot)
        try container.encode(lastKnownWorkingDirectory, forKey: .lastKnownWorkingDirectory)
        try container.encode(lastActivityAt, forKey: .lastActivityAt)
        try container.encode(archivedAt, forKey: .archivedAt)
        try container.encodeIfPresent(recoveryReason, forKey: .recoveryReason)
        try container.encodeIfPresent(recoveryCleanupSummary, forKey: .recoveryCleanupSummary)
        try container.encodeIfPresent(recoveryBootBatchID, forKey: .recoveryBootBatchID)
    }

    var runtime: HolySessionRuntime {
        record.launchSpec.runtime
    }

    var title: String {
        record.launchSpec.resolvedTitle
    }

    var missionDisplay: String {
        record.launchSpec.objective ?? "No mission defined"
    }

    var workingDirectoryDisplay: String {
        lastKnownWorkingDirectory ?? record.launchSpec.workingDirectory ?? "Unassigned"
    }

    var branchDisplayName: String {
        gitSnapshot?.branchDisplayName ?? "No Repository"
    }

    var observedBranchName: String? {
        guard let gitSnapshot,
              !gitSnapshot.isDetachedHead else {
            return nil
        }

        let trimmed = gitSnapshot.branch.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var ownership: HolySessionOwnership {
        HolySessionOwnership.derived(
            workspace: record.launchSpec.workspace,
            gitSnapshot: gitSnapshot,
            fallbackWorktreePath: workingDirectoryDisplay
        )
    }

    var hasBranchOwnershipDrift: Bool {
        ownership.hasDrift(
            observedBranchName: observedBranchName,
            isDetachedHead: gitSnapshot?.isDetachedHead == true
        )
    }

    var ownershipStatusText: String {
        ownership.branchStatusText(
            observedBranchName: observedBranchName,
            observedBranchDisplayName: branchDisplayName,
            isDetachedHead: gitSnapshot?.isDetachedHead == true
        )
    }

    var changeSummaryText: String {
        gitSnapshot?.changeSummaryText ?? "No git context"
    }

    var relaunchActionTitle: String {
        recoveryReason == nil ? "Relaunch" : "Retry Launch"
    }

    var recoverySuggestedAction: String? {
        guard recoveryReason != nil else { return nil }

        switch record.launchSpec.workspace?.strategy ?? .directDirectory {
        case .createManagedWorktree:
            return "Retry launch after Holy Ghostty repairs or recreates the managed worktree."
        case .attachExistingWorktree:
            return "Repair or recreate the external worktree, then retry launch."
        case .directDirectory:
            return "Restore the missing directory or update the launch path, then retry launch."
        }
    }

    var primarySignal: HolySessionSignal? {
        signals.first ?? commandTelemetry.historicalSignal
    }
}

enum HolySessionWorkspaceStrategy: String, Codable, CaseIterable, Identifiable {
    case directDirectory
    case attachExistingWorktree
    case createManagedWorktree

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .directDirectory: "Direct Directory"
        case .attachExistingWorktree: "Attach Worktree"
        case .createManagedWorktree: "Create Managed"
        }
    }

    var subtitle: String {
        switch self {
        case .directDirectory:
            return "Launch directly inside the provided working directory."
        case .attachExistingWorktree:
            return "Bind this session to an already existing git worktree."
        case .createManagedWorktree:
            return "Create and own a dedicated git worktree for this session."
        }
    }
}

struct HolySessionWorkspaceSpec: Codable, Equatable {
    var strategy: HolySessionWorkspaceStrategy
    var repositoryRoot: String?
    var branchName: String?
}

struct HolySessionCoordination: Equatable {
    let attention: HolySessionAttention
    let summary: String
    let sharedWorktreeSessionIDs: [UUID]
    let sharedWorktreeSessionTitles: [String]
    /// Dirty paths in a checkout this session shares with another session.
    ///
    /// A count of the checkout, never of a pair: see
    /// `HolyCoordinationFileAttribution` for why `git status` cannot say who
    /// touched what.
    let sharedWorktreeChangedFiles: [String]
    let sharedBranchSessionIDs: [UUID]
    let sharedBranchSessionTitles: [String]
    let overlappingSessionIDs: [UUID]
    let overlappingSessionTitles: [String]
    /// Paths this session and a session in a *different* worktree have both
    /// modified. Real contention; two independent dirty sets that met.
    let overlappingFiles: [String]

    static let empty = Self(
        attention: .none,
        summary: "No active coordination issues.",
        sharedWorktreeSessionIDs: [],
        sharedWorktreeSessionTitles: [],
        sharedWorktreeChangedFiles: [],
        sharedBranchSessionIDs: [],
        sharedBranchSessionTitles: [],
        overlappingSessionIDs: [],
        overlappingSessionTitles: [],
        overlappingFiles: []
    )

    var hasBlockingConflict: Bool {
        !sharedWorktreeSessionIDs.isEmpty || !overlappingFiles.isEmpty
    }

    var hasSharedBranch: Bool {
        !sharedBranchSessionIDs.isEmpty
    }

    /// The status-rail chips, in render order.
    ///
    /// Lives here rather than in the view so the footer's claims are testable
    /// and so every surface phrases a shared checkout the same way.
    func riskStatusItems(hasBranchOwnershipDrift: Bool) -> [HolyCoordinationRiskItem] {
        var items: [HolyCoordinationRiskItem] = []

        if !overlappingFiles.isEmpty {
            items.append(.init(
                symbol: "exclamationmark.triangle.fill",
                text: HolyCoordinationPhrase.overlappingFiles(count: overlappingFiles.count),
                emphasis: .danger
            ))
        }

        if !sharedWorktreeSessionIDs.isEmpty {
            // The co-location fact and the checkout's dirty count are one fact
            // about one checkout, so they ride in one chip instead of two.
            items.append(.init(
                symbol: "link",
                text: HolyCoordinationPhrase.sameWorktree(
                    sessionCount: sharedWorktreeSessionIDs.count,
                    changedFileCount: sharedWorktreeChangedFiles.count
                ),
                emphasis: .secondary
            ))
        }

        if hasSharedBranch {
            items.append(.init(
                symbol: "arrow.triangle.branch",
                text: HolyCoordinationPhrase.sameBranch(sessionCount: sharedBranchSessionIDs.count),
                emphasis: .secondary
            ))
        }

        if hasBranchOwnershipDrift {
            items.append(.init(
                symbol: "arrow.triangle.2.circlepath",
                text: "Branch drift",
                emphasis: .warning
            ))
        }

        return items
    }
}

struct HolyCoordinationRiskItem: Equatable {
    enum Emphasis: Equatable {
        case danger
        case warning
        case secondary
    }

    let symbol: String
    let text: String
    let emphasis: Emphasis
}

/// The words every surface uses for a coordination fact.
///
/// Centralized because the same number used to be described four different
/// ways, and one of those ways was false.
enum HolyCoordinationPhrase {
    static func overlappingFiles(count: Int) -> String {
        count == 1 ? "1 overlapping file" : "\(count) overlapping files"
    }

    /// Deliberately says *checkout*, not *session*: `git status` reports a
    /// directory's dirty state and knows nothing about who dirtied it, so any
    /// wording implying attribution would be inventing the attribution.
    static func sharedCheckoutFiles(count: Int) -> String {
        count == 1
            ? "1 uncommitted file in the shared checkout"
            : "\(count) uncommitted files in the shared checkout"
    }

    /// The bare count, for use only where a shared-checkout clause already
    /// precedes it and supplies the scope.
    static func uncommittedFiles(count: Int) -> String {
        count == 1 ? "1 uncommitted file" : "\(count) uncommitted files"
    }

    static func sameWorktree(sessionCount: Int, changedFileCount: Int) -> String {
        let colocation = sessionCount == 1
            ? "Same worktree with 1 session"
            : "Same worktree with \(sessionCount) sessions"

        return appendingChangedFiles(to: colocation, count: changedFileCount)
    }

    static func sharedWorktree(sessionCount: Int, changedFileCount: Int) -> String {
        let colocation = sessionCount == 1
            ? "Shared worktree with 1 session"
            : "Shared worktree with \(sessionCount) sessions"

        return appendingChangedFiles(to: colocation, count: changedFileCount)
    }

    /// Scoped by the clause it follows, so "uncommitted files" cannot be read
    /// as "files the two of you both touched".
    private static func appendingChangedFiles(to colocation: String, count: Int) -> String {
        guard count > 0 else { return colocation }
        return "\(colocation) · \(uncommittedFiles(count: count))"
    }

    static func sameBranch(sessionCount: Int) -> String {
        sessionCount == 1
            ? "Same branch with 1 session"
            : "Same branch with \(sessionCount) sessions"
    }
}

/// Splits a session's dirty-file relationships into the two things they can be.
///
/// `git status --porcelain` reports a *checkout*, not an author. Two sessions
/// working in one checkout run that command against the same directory and get
/// the same set back, so intersecting their sets answers "what is dirty here?"
/// and never "what are we both touching?" — the sets are identical by
/// construction and the intersection is the whole dirty tree no matter who
/// typed what. Only sessions in different worktrees hold independent dirty
/// sets, and only there does an intersection mean contention.
///
/// Keyed on the shared worktree, never on set equality: two sessions in
/// different worktrees that happen to have edited exactly the same files are
/// genuinely colliding, and that must still read as overlap.
enum HolyCoordinationFileAttribution {
    struct Peer: Equatable {
        let id: UUID
        /// True when the peer's working directory is this session's working directory.
        let sharesWorktree: Bool
        /// The peer's dirty paths, or `nil` when it holds no snapshot of the
        /// same repository to compare against.
        let changedFiles: [String]?

        init(id: UUID, sharesWorktree: Bool, changedFiles: [String]?) {
            self.id = id
            self.sharesWorktree = sharesWorktree
            self.changedFiles = changedFiles
        }
    }

    struct Attribution: Equatable {
        var overlappingSessionIDs: Set<UUID> = []
        var overlappingFiles: Set<String> = []
        var sharedWorktreeChangedFiles: Set<String> = []
    }

    static func attribute(sessionFiles: Set<String>, peers: [Peer]) -> Attribution {
        var attribution = Attribution()
        // Peers in one checkout report the same dirty list. Twenty sessions
        // in a 286-entry checkout used to re-insert that list once per peer,
        // per session, on the main thread (63% of its busy time, sampled
        // 2026-11-15). A list already merged is recognised by equality and
        // skipped; the result is the same union.
        var mergedSessionFiles = false
        var mergedPeerLists: [[String]] = []

        for peer in peers {
            if peer.sharesWorktree {
                // One checkout, one dirty set. Count the checkout; splitting it
                // between the two sessions would be invention. This session's
                // own snapshot is a valid reading of that checkout even when
                // the peer has none of its own.
                if !mergedSessionFiles {
                    attribution.sharedWorktreeChangedFiles.formUnion(sessionFiles)
                    mergedSessionFiles = true
                }
                if let peerFiles = peer.changedFiles, !peerFiles.isEmpty,
                   !mergedPeerLists.contains(peerFiles) {
                    attribution.sharedWorktreeChangedFiles.formUnion(peerFiles)
                    mergedPeerLists.append(peerFiles)
                }
                continue
            }

            guard let peerFiles = peer.changedFiles else { continue }

            let overlap = sessionFiles.intersection(peerFiles)
            if !sessionFiles.isEmpty, !overlap.isEmpty {
                attribution.overlappingSessionIDs.insert(peer.id)
                attribution.overlappingFiles.formUnion(overlap)
            }
        }

        return attribution
    }
}

enum HolySessionOwnershipSource: String, Equatable {
    case directDirectory
    case attachedWorktree
    case managedWorktree

    var displayName: String {
        switch self {
        case .directDirectory: "Direct Directory"
        case .attachedWorktree: "Attached Worktree"
        case .managedWorktree: "Managed Worktree"
        }
    }

    var shortLabel: String {
        switch self {
        case .directDirectory: "Direct"
        case .attachedWorktree: "Attached"
        case .managedWorktree: "Managed"
        }
    }

    var provenanceTitle: String {
        switch self {
        case .directDirectory: "Direct Repository Session"
        case .attachedWorktree: "Attached External Worktree"
        case .managedWorktree: "Holy-Managed Worktree"
        }
    }

    var provenanceDetail: String {
        switch self {
        case .directDirectory:
            return "This session launched directly in a directory and infers ownership from the active repository state."
        case .attachedWorktree:
            return "This session adopted an existing git worktree and treats that worktree and branch as owned while active."
        case .managedWorktree:
            return "Holy Ghostty created this dedicated worktree and reserves its branch for this session while it remains active."
        }
    }

    init(strategy: HolySessionWorkspaceStrategy?) {
        switch strategy {
        case .attachExistingWorktree:
            self = .attachedWorktree
        case .createManagedWorktree:
            self = .managedWorktree
        case .directDirectory, .none:
            self = .directDirectory
        }
    }
}

struct HolySessionOwnership: Equatable {
    let source: HolySessionOwnershipSource
    let repositoryRoot: String?
    let worktreePath: String?
    let branchName: String?

    var label: String {
        source.shortLabel
    }

    var branchDisplayName: String {
        branchName ?? "No Reserved Branch"
    }

    var summary: String {
        if let branchName {
            switch source {
            case .managedWorktree:
                return "Managed branch \(branchName)"
            case .attachedWorktree:
                return "Attached on \(branchName)"
            case .directDirectory:
                return "Direct on \(branchName)"
            }
        }

        switch source {
        case .managedWorktree:
            return "Managed worktree"
        case .attachedWorktree:
            return "Attached worktree"
        case .directDirectory:
            return repositoryRoot == nil ? "Directory session" : "Direct repository session"
        }
    }

    var reservationText: String {
        if let branchName {
            switch source {
            case .managedWorktree:
                return "Branch `\(branchName)` is reserved through a Holy-managed worktree."
            case .attachedWorktree:
                return "Branch `\(branchName)` is treated as owned by this attached worktree while the session is active."
            case .directDirectory:
                return "Branch `\(branchName)` is treated as active ownership for this direct repository session."
            }
        }

        switch source {
        case .managedWorktree:
            return "No reserved branch was recorded for this managed worktree."
        case .attachedWorktree:
            return "No branch ownership could be inferred from the attached worktree."
        case .directDirectory:
            return "No branch ownership is currently visible for this directory session."
        }
    }

    func hasDrift(observedBranchName: String?, isDetachedHead: Bool) -> Bool {
        guard let branchName else { return false }
        if isDetachedHead { return true }
        guard let observedBranchName else { return false }
        return observedBranchName != branchName
    }

    func branchStatusText(
        observedBranchName: String?,
        observedBranchDisplayName: String,
        isDetachedHead: Bool
    ) -> String {
        guard let branchName else {
            return "No reserved branch is currently recorded for this session."
        }

        if isDetachedHead {
            return "Reserved branch `\(branchName)` but the live worktree is currently in Detached HEAD."
        }

        guard let observedBranchName else {
            return "Reserved branch `\(branchName)` is recorded, but no live branch observation is currently available."
        }

        if observedBranchName == branchName {
            return "Reserved branch `\(branchName)` matches the live worktree."
        }

        return "Reserved branch `\(branchName)` but the live worktree reports `\(observedBranchDisplayName)`."
    }

    static func derived(
        workspace: HolySessionWorkspaceSpec?,
        gitSnapshot: HolyGitSnapshot?,
        fallbackWorktreePath: String?
    ) -> Self {
        let observedBranchName: String?
        if let gitSnapshot,
           !gitSnapshot.isDetachedHead {
            let trimmed = gitSnapshot.branch.trimmingCharacters(in: .whitespacesAndNewlines)
            observedBranchName = trimmed.isEmpty ? nil : trimmed
        } else {
            observedBranchName = nil
        }

        return .init(
            source: .init(strategy: workspace?.strategy),
            repositoryRoot: workspace?.repositoryRoot ?? gitSnapshot?.repositoryRoot,
            worktreePath: gitSnapshot?.worktreePath ?? fallbackWorktreePath,
            branchName: workspace?.branchName ?? observedBranchName
        )
    }

    static func preview(
        strategy: HolySessionWorkspaceStrategy,
        repositoryRoot: String?,
        worktreePath: String?,
        branchName: String?
    ) -> Self {
        .init(
            source: .init(strategy: strategy),
            repositoryRoot: repositoryRoot,
            worktreePath: worktreePath,
            branchName: branchName
        )
    }
}

struct HolySessionLaunchSpec: Codable, Equatable {
    var runtime: HolySessionRuntime
    var title: String
    /// Explicit title edits use the same cross-host newer-edit law as notes.
    /// Missing stamps keep older saved launch specs decodable.
    var titleUpdatedAtMilliseconds: Int64?
    /// The roster position travels with the archived record, through the
    /// existing launch-spec JSON, so discovery order cannot reorder readoption.
    var rosterOrder: Int?
    var objective: String?
    var note: String?
    /// Millisecond epoch for the last local or merged note edit. A non-nil
    /// stamp with a nil note is the deletion tombstone used by tmux sync.
    var noteUpdatedAtMilliseconds: Int64?
    /// User-pinned "focus / today" flag. Optional so existing persisted
    /// launch-spec JSON (without this key) still decodes; nil == not focused.
    /// It remains pinned until explicitly unpinned, including across midnight.
    var isFocused: Bool?
    /// Millisecond epoch for the last Today-pin edit. The flag may be nil while
    /// this stamp remains present, which represents an authoritative unpin.
    var todayPinUpdatedAtMilliseconds: Int64?
    /// Explicit operator Lead / Orchestrator toggle from the session `...` menu
    /// (or Fresh Lead launch). Nil falls back to legacy objective/note inference;
    /// true/false explicitly marks or unmarks the row as a Lead.
    var isLead: Bool?
    /// Millisecond epoch for the last explicit Lead-status edit, synced via
    /// `@holy_lead_v1` / `@holy_lead_updated_at_v1` across hosts.
    var leadUpdatedAtMilliseconds: Int64?
    /// The Lead this worker belongs to: the Lead's conversation
    /// identity or its Holy row UUID. `"none"` is an explicit choice of no
    /// Lead; nil is an untagged worker, the only kind its repository may place.
    var parentLead: String?
    /// Millisecond epoch for the last parent-Lead edit, synced via
    /// `@holy_parent_lead_v1` / `@holy_parent_lead_updated_at_v1` across hosts.
    var parentLeadUpdatedAtMilliseconds: Int64?
    var task: HolyExternalTaskReference?
    var budget: HolySessionBudget?
    var transport: HolySessionTransportSpec
    var tmux: HolySessionTmuxSpec?
    var workingDirectory: String?
    var command: String?
    var initialInput: String?
    var waitAfterCommand: Bool
    var environment: [String: String]
    var workspace: HolySessionWorkspaceSpec?
    /// Legacy compatibility mirror of Claude Code's exact `--resume` target.
    /// Cross-surface identity lives on `HolySessionRecord.harnessSessionID`;
    /// this remains in launch-spec JSON only so the immediately preceding
    /// crash-restore build keeps decoding and restoring safely.
    var providerSessionID: String?
    /// Recovery intent and native evidence travel with the existing record.
    /// An intended resume ID is never evidence that the provider accepted it.
    var restoreAttempt: HolyRestoreAttempt?
    var recoveryIdentity: HolyRestoreIdentityEvidence?

    static func interactiveShell(title: String = "Shell") -> Self {
        .init(
            runtime: .shell,
            title: title,
            objective: nil,
            note: nil,
            task: nil,
            budget: nil,
            transport: .local,
            tmux: nil,
            workingDirectory: nil,
            command: nil,
            initialInput: nil,
            waitAfterCommand: false,
            environment: [:],
            workspace: nil
        )
    }

    static func interactiveTmuxShell(title: String = "Shell") -> Self {
        var spec = interactiveShell(title: title)
        spec.tmux = .holyManagedDefault
        return spec
    }

    static func localTmuxClientShell(title: String = "Shell", workingDirectory: String) -> Self {
        .init(
            runtime: .shell,
            title: title,
            objective: nil,
            task: nil,
            budget: nil,
            transport: .local,
            tmux: nil,
            workingDirectory: workingDirectory,
            command: "tmux",
            initialInput: nil,
            waitAfterCommand: false,
            environment: [:],
            workspace: nil
        )
    }

    init(
        runtime: HolySessionRuntime = .shell,
        title: String,
        titleUpdatedAtMilliseconds: Int64? = nil,
        objective: String? = nil,
        note: String? = nil,
        noteUpdatedAtMilliseconds: Int64? = nil,
        isFocused: Bool? = nil,
        todayPinUpdatedAtMilliseconds: Int64? = nil,
        isLead: Bool? = nil,
        leadUpdatedAtMilliseconds: Int64? = nil,
        parentLead: String? = nil,
        parentLeadUpdatedAtMilliseconds: Int64? = nil,
        task: HolyExternalTaskReference? = nil,
        budget: HolySessionBudget? = nil,
        transport: HolySessionTransportSpec = .local,
        tmux: HolySessionTmuxSpec? = nil,
        workingDirectory: String?,
        command: String?,
        initialInput: String?,
        waitAfterCommand: Bool,
        environment: [String: String],
        workspace: HolySessionWorkspaceSpec? = nil
    ) {
        self.runtime = runtime
        self.title = title
        self.titleUpdatedAtMilliseconds = titleUpdatedAtMilliseconds
        self.objective = objective
        self.note = note
        self.noteUpdatedAtMilliseconds = noteUpdatedAtMilliseconds
        self.isFocused = isFocused
        self.todayPinUpdatedAtMilliseconds = todayPinUpdatedAtMilliseconds
        self.isLead = isLead
        self.leadUpdatedAtMilliseconds = leadUpdatedAtMilliseconds
        self.parentLead = parentLead
        self.parentLeadUpdatedAtMilliseconds = parentLeadUpdatedAtMilliseconds
        self.task = task
        self.budget = budget
        self.transport = transport
        self.tmux = tmux
        self.workingDirectory = workingDirectory
        self.command = command
        self.initialInput = initialInput
        self.waitAfterCommand = waitAfterCommand
        self.environment = environment
        self.workspace = workspace
    }

    init(config: Ghostty.SurfaceConfiguration, fallbackTitle: String = "Session") {
        self.runtime = .shell
        self.title = fallbackTitle
        self.objective = nil
        self.note = nil
        self.noteUpdatedAtMilliseconds = nil
        self.isFocused = nil
        self.todayPinUpdatedAtMilliseconds = nil
        self.isLead = nil
        self.leadUpdatedAtMilliseconds = nil
        self.parentLead = nil
        self.parentLeadUpdatedAtMilliseconds = nil
        self.task = nil
        self.budget = nil
        self.transport = .local
        self.tmux = nil
        self.workingDirectory = config.workingDirectory
        self.command = config.command
        self.initialInput = config.initialInput
        self.waitAfterCommand = config.waitAfterCommand
        self.environment = config.environmentVariables
        self.workspace = nil
    }

    var surfaceConfiguration: Ghostty.SurfaceConfiguration {
        HolyTmuxCommandBuilder.surfaceConfiguration(for: self)
    }

    var resolvedTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let workingDirectory, !workingDirectory.isEmpty {
            return URL(fileURLWithPath: workingDirectory).lastPathComponent
        }
        return runtime.displayName
    }

    var normalizedForTemplate: Self {
        var copy = self
        copy.note = nil
        copy.titleUpdatedAtMilliseconds = nil
        copy.rosterOrder = nil
        copy.noteUpdatedAtMilliseconds = nil
        copy.providerSessionID = nil
        copy.isFocused = nil
        copy.todayPinUpdatedAtMilliseconds = nil
        copy.isLead = nil
        copy.leadUpdatedAtMilliseconds = nil
        copy.parentLead = nil
        copy.parentLeadUpdatedAtMilliseconds = nil
        copy.task = nil
        copy.workingDirectory = nil
        copy.tmux = copy.tmux?.normalized
        copy.tmux?.sessionName = nil
        copy.tmux?.observedIdentity = nil
        copy.tmux?.pendingCreateID = nil
        if copy.transport.isRemote { copy.tmux?.createIfMissing = true }
        if var workspace = copy.workspace {
            workspace.repositoryRoot = nil
            workspace.branchName = nil
            copy.workspace = workspace
        }
        return copy
    }
}

struct HolySessionRecord: Codable, Identifiable, Equatable {
    let id: UUID
    var launchSpec: HolySessionLaunchSpec
    /// Stable conversation identity published by the running harness. This is
    /// roster/archive identity, not Holy's own row UUID. SQLite persists it as
    /// `sessions.harness_session_id` so board, coord, archive, and restore all
    /// join through one first-class value.
    var harnessSessionID: String?
    /// The pane's observed project, independent of the creation directory.
    var lastObservedWorkingDirectory: String?
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        launchSpec: HolySessionLaunchSpec,
        harnessSessionID: String? = nil,
        lastObservedWorkingDirectory: String? = nil,
        createdAt: Date = .init(),
        updatedAt: Date = .init()
    ) {
        self.id = id
        self.launchSpec = launchSpec
        self.harnessSessionID = harnessSessionID ?? launchSpec.providerSessionID
        self.lastObservedWorkingDirectory = lastObservedWorkingDirectory
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Compatibility for the short-lived pre-column build that stored only
    /// Claude's resume id inside launch-spec JSON.
    var effectiveHarnessSessionID: String? {
        harnessSessionID ?? launchSpec.providerSessionID
    }

    func matchesHarnessSessionIdentity(_ identity: String?) -> Bool {
        HolyHarnessSessionIdentity.matches(effectiveHarnessSessionID, identity)
    }

    /// A native hook can identify a shell-started harness before process
    /// discovery, but cannot reinterpret a different saved provider identity.
    func harnessRuntime(for envelope: HolyAgentStateEnvelope) -> HolySessionRuntime? {
        let nativeRuntime: HolySessionRuntime?
        switch envelope.source {
        case HolyAgentStateSource.claude: nativeRuntime = .claude
        case HolyAgentStateSource.codex: nativeRuntime = .codex
        case "gemini": nativeRuntime = .antigravity
        case "shoggoth": nativeRuntime = .shoggoth
        case HolyAgentStateSource.openCode: nativeRuntime = .opencode
        default: nativeRuntime = nil
        }
        // The legacy notify adapter puts a per-turn token in sessionID.
        let isCodexTurnNotification = envelope.source == HolyAgentStateSource.codex
            && envelope.reasonCode == "turn-finished"
        guard let nativeRuntime,
              launchSpec.runtime == .shell || launchSpec.runtime == nativeRuntime,
              !isCodexTurnNotification,
              let sessionID = envelope.sessionID,
              HolyRestoreCommandBuilder.isSafeProviderSessionID(sessionID),
              nativeRuntime != .antigravity || UUID(uuidString: sessionID) != nil else {
            return nil
        }
        if launchSpec.runtime == .shell {
            guard [harnessSessionID, launchSpec.providerSessionID].compactMap({ $0 })
                .allSatisfy({ $0 == sessionID }) else { return nil }
            if let evidence = launchSpec.recoveryIdentity,
               evidence.runtime != nativeRuntime || evidence.conversationID != sessionID { return nil }
            if let attempt = launchSpec.restoreAttempt, attempt.runtime != .shell,
               attempt.runtime != nativeRuntime || attempt.providerSessionID != sessionID { return nil }
        }
        return nativeRuntime
    }

    /// Records both identity mirrors and the runtime in the same update, even
    /// when the first native hook beats background process discovery.
    @discardableResult
    mutating func captureHarnessSessionIdentity(
        from envelope: HolyAgentStateEnvelope
    ) -> Bool {
        guard let nativeRuntime = harnessRuntime(for: envelope),
              let sessionID = envelope.sessionID,
              launchSpec.runtime != nativeRuntime || harnessSessionID != sessionID
                || launchSpec.providerSessionID != sessionID else { return false }
        launchSpec.runtime = nativeRuntime
        harnessSessionID = sessionID
        // Keep the launch-spec mirror aligned whenever a running harness
        // proves a new conversation ID so restore never sees an older pre-turn
        // resume target contradicting `harnessSessionID`.
        launchSpec.providerSessionID = sessionID
        return true
    }
}

enum HolyPaneLayoutKind: String, Codable, Equatable {
    case single
    case splitRight
    case splitDown
    case triple
    case quad

    var maxPaneCount: Int {
        switch self {
        case .single:
            return 1
        case .splitRight, .splitDown:
            return 2
        case .triple:
            return 3
        case .quad:
            return 4
        }
    }

    var isSplit: Bool {
        self != .single
    }

    static func countToKind(_ paneCount: Int, preserving orientation: HolyPaneLayoutKind = .splitRight) -> Self {
        switch paneCount {
        case ...1:
            return .single
        case 2:
            return orientation == .splitDown ? .splitDown : .splitRight
        case 3:
            return .triple
        default:
            return .quad
        }
    }
}

struct HolyPaneLayout: Codable, Equatable {
    static let maxSlotCount = 4

    var kind: HolyPaneLayoutKind
    var slotSessionIDs: [UUID?]

    static let single = Self(kind: .single, sessionIDs: [])

    var sessionIDs: [UUID] {
        slotSessionIDs.compactMap(\.self)
    }

    var renderedSlotSessionIDs: [UUID?] {
        Array(normalizedSlotStorage().prefix(kind.maxPaneCount))
    }

    var highestOccupiedSlot: Int? {
        normalizedSlotStorage().lastIndex { $0 != nil }.map { $0 + 1 }
    }

    var occupiedSlotCount: Int {
        sessionIDs.count
    }

    init(kind: HolyPaneLayoutKind, sessionIDs: [UUID]) {
        self.kind = kind
        self.slotSessionIDs = Self.slots(fromPackedSessionIDs: sessionIDs)
    }

    init(kind: HolyPaneLayoutKind, slotSessionIDs: [UUID?]) {
        self.kind = kind
        self.slotSessionIDs = Self.normalizedSlotStorage(slotSessionIDs)
    }

    func normalized(
        availableSessionIDs: [UUID],
        selectedSessionID: UUID?,
        fillsEmptySlots: Bool = true
    ) -> Self {
        let available = Set(availableSessionIDs)
        var seenIDs: Set<UUID> = []
        var slots = normalizedSlotStorage().map { candidate -> UUID? in
            guard let candidate,
                  available.contains(candidate),
                  !seenIDs.contains(candidate) else {
                return nil
            }
            seenIDs.insert(candidate)
            return candidate
        }

        if fillsEmptySlots,
           slots.allSatisfy({ $0 == nil }),
           let selectedSessionID,
           available.contains(selectedSessionID) {
            slots[0] = selectedSessionID
            seenIDs.insert(selectedSessionID)
        }

        if fillsEmptySlots,
           slots.allSatisfy({ $0 == nil }),
           let fallback = availableSessionIDs.first {
            slots[0] = fallback
        }

        let resolvedKind = resolvedKind(for: slots)

        return .init(
            kind: resolvedKind,
            slotSessionIDs: slots
        )
    }

    func label(for sessionID: UUID) -> String? {
        guard let slot = slot(for: sessionID) else { return nil }

        switch kind {
        case .single:
            return nil
        case .splitRight:
            return slot == 1 ? "Left" : "Right"
        case .splitDown:
            return slot == 1 ? "Top" : "Bottom"
        case .triple:
            let labels = ["Left", "Top Right", "Bottom Right"]
            return slot <= labels.count ? labels[slot - 1] : nil
        case .quad:
            let labels = ["Top Left", "Top Right", "Bottom Left", "Bottom Right"]
            return slot <= labels.count ? labels[slot - 1] : nil
        }
    }

    func slot(for sessionID: UUID) -> Int? {
        normalizedSlotStorage().firstIndex { $0 == sessionID }.map { $0 + 1 }
    }

    func sessionID(atSlot slot: Int) -> UUID? {
        guard (1...Self.maxSlotCount).contains(slot) else { return nil }
        return normalizedSlotStorage()[slot - 1]
    }

    func assigning(_ sessionID: UUID, toSlot slot: Int) -> Self {
        guard (1...Self.maxSlotCount).contains(slot) else { return self }
        var slots = normalizedSlotStorage().map { $0 == sessionID ? nil : $0 }
        slots[slot - 1] = sessionID
        return Self(kind: resolvedKind(for: slots), slotSessionIDs: slots)
    }

    func removingSession(_ sessionID: UUID) -> Self {
        let slots = normalizedSlotStorage().map { $0 == sessionID ? nil : $0 }
        return Self(kind: resolvedKind(for: slots), slotSessionIDs: slots)
    }

    func removingSlot(_ slot: Int) -> Self {
        guard (1...Self.maxSlotCount).contains(slot) else { return self }
        var slots = normalizedSlotStorage()
        slots[slot - 1] = nil
        return Self(kind: resolvedKind(for: slots), slotSessionIDs: slots)
    }

    func oriented(_ targetKind: HolyPaneLayoutKind) -> Self {
        var slots = normalizedSlotStorage()
        if targetKind.maxPaneCount < Self.maxSlotCount {
            for index in targetKind.maxPaneCount..<Self.maxSlotCount {
                slots[index] = nil
            }
        }
        return Self(kind: targetKind, slotSessionIDs: slots)
    }

    private func resolvedKind(for slots: [UUID?]) -> HolyPaneLayoutKind {
        let normalizedSlots = Self.normalizedSlotStorage(slots)
        guard let highestSlot = normalizedSlots.lastIndex(where: { $0 != nil }).map({ $0 + 1 }) else {
            return .single
        }

        if sessionCount(in: normalizedSlots) <= 1, highestSlot == 1 {
            return .single
        }

        return .countToKind(highestSlot, preserving: kind)
    }

    private func normalizedSlotStorage() -> [UUID?] {
        Self.normalizedSlotStorage(slotSessionIDs)
    }

    private func sessionCount(in slots: [UUID?]) -> Int {
        slots.reduce(0) { count, slot in count + (slot == nil ? 0 : 1) }
    }

    private static func normalizedSlotStorage(_ slots: [UUID?]) -> [UUID?] {
        var result = Array(slots.prefix(maxSlotCount))
        while result.count < maxSlotCount {
            result.append(nil)
        }
        return result
    }

    private static func slots(fromPackedSessionIDs sessionIDs: [UUID]) -> [UUID?] {
        var slots = [UUID?](repeating: nil, count: maxSlotCount)
        for (index, sessionID) in sessionIDs.prefix(maxSlotCount).enumerated() {
            slots[index] = sessionID
        }
        return slots
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case sessionIDs
        case slotSessionIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decodeIfPresent(HolyPaneLayoutKind.self, forKey: .kind) ?? .single

        if let decodedSlots = try container.decodeIfPresent([UUID?].self, forKey: .slotSessionIDs) {
            slotSessionIDs = Self.normalizedSlotStorage(decodedSlots)
        } else {
            let legacySessionIDs = try container.decodeIfPresent([UUID].self, forKey: .sessionIDs) ?? []
            slotSessionIDs = Self.slots(fromPackedSessionIDs: legacySessionIDs)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(sessionIDs, forKey: .sessionIDs)
        try container.encode(normalizedSlotStorage(), forKey: .slotSessionIDs)
    }
}

struct HolySessionTemplate: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var summary: String
    var launchSpec: HolySessionLaunchSpec
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        summary: String,
        launchSpec: HolySessionLaunchSpec,
        createdAt: Date = .init(),
        updatedAt: Date = .init()
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.launchSpec = launchSpec
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var runtime: HolySessionRuntime {
        launchSpec.runtime
    }
}

struct HolyWorkspaceSnapshot: Codable {
    var sessions: [HolySessionRecord]
    var selectedSessionID: UUID?
    var templates: [HolySessionTemplate]
    var archivedSessions: [HolyArchivedSession]
    var paneLayout: HolyPaneLayout
    var attentionMetadata: [HolySessionAttentionMetadata]

    static let empty = Self(
        sessions: [],
        selectedSessionID: nil,
        templates: [],
        archivedSessions: [],
        paneLayout: .single,
        attentionMetadata: []
    )

    init(
        sessions: [HolySessionRecord],
        selectedSessionID: UUID?,
        templates: [HolySessionTemplate] = [],
        archivedSessions: [HolyArchivedSession] = [],
        paneLayout: HolyPaneLayout = .single,
        attentionMetadata: [HolySessionAttentionMetadata] = []
    ) {
        self.sessions = sessions
        self.selectedSessionID = selectedSessionID
        self.templates = templates
        self.archivedSessions = archivedSessions
        self.paneLayout = paneLayout
        self.attentionMetadata = attentionMetadata
    }

    private enum CodingKeys: String, CodingKey {
        case sessions
        case selectedSessionID
        case templates
        case archivedSessions
        case paneLayout
        case attentionMetadata
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessions = try container.decodeIfPresent([HolySessionRecord].self, forKey: .sessions) ?? []
        selectedSessionID = try container.decodeIfPresent(UUID.self, forKey: .selectedSessionID)
        templates = try container.decodeIfPresent([HolySessionTemplate].self, forKey: .templates) ?? []
        archivedSessions = try container.decodeIfPresent([HolyArchivedSession].self, forKey: .archivedSessions) ?? []
        paneLayout = try container.decodeIfPresent(HolyPaneLayout.self, forKey: .paneLayout) ?? .single
        attentionMetadata = try container.decodeIfPresent([HolySessionAttentionMetadata].self, forKey: .attentionMetadata) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sessions, forKey: .sessions)
        try container.encode(selectedSessionID, forKey: .selectedSessionID)
        try container.encode(templates, forKey: .templates)
        try container.encode(archivedSessions, forKey: .archivedSessions)
        try container.encode(paneLayout, forKey: .paneLayout)
        try container.encode(attentionMetadata, forKey: .attentionMetadata)
    }
}

struct HolySessionDraft: Equatable {
    var runtime: HolySessionRuntime = .shell
    var title: String = ""
    var objective: String = ""
    var linkedTask: HolyExternalTaskReference?
    var tokenBudget: String = ""
    var costBudgetUSD: String = ""
    var budgetEnforcementPolicy: HolySessionBudgetEnforcementPolicy = .warn
    var transportKind: HolySessionTransportKind = .local
    var remoteHostLabel: String = ""
    var remoteHostDestination: String = ""
    var useTmuxBacking: Bool = true
    var tmuxSocketName: String = HolySessionTmuxSpec.defaultSocketName
    var tmuxSessionName: String = ""
    var tmuxCreateIfMissing: Bool = true
    var workspaceStrategy: HolySessionWorkspaceStrategy = .directDirectory
    var workingDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    var repositoryRoot: String = FileManager.default.homeDirectoryForCurrentUser.path
    var branchName: String = ""
    var command: String = ""
    var initialInput: String = ""
    var waitAfterCommand: Bool = false
    var environment: [String: String] = [:]
    var allowOwnershipCollision: Bool = false

    init() {}

    init(
        launchSpec: HolySessionLaunchSpec,
        contextualWorkingDirectory: String?,
        contextualRepositoryRoot: String?
    ) {
        let homeDirectory = FileManager.default.homeDirectoryForCurrentUser.path
        let fallbackWorkingDirectory = contextualWorkingDirectory ?? homeDirectory

        runtime = launchSpec.runtime
        title = launchSpec.title
        objective = launchSpec.objective ?? ""
        linkedTask = launchSpec.task
        tokenBudget = launchSpec.budget?.tokenLimit.map { String($0) } ?? ""
        costBudgetUSD = launchSpec.budget?.costLimitUSD.map { Self.costString(from: $0) } ?? ""
        budgetEnforcementPolicy = launchSpec.budget?.enforcementPolicy ?? .warn
        transportKind = launchSpec.transport.kind
        remoteHostLabel = launchSpec.transport.hostLabel ?? ""
        remoteHostDestination = launchSpec.transport.sshDestination ?? ""
        let tmuxSpec = launchSpec.tmux?.normalized
        useTmuxBacking = tmuxSpec != nil
        tmuxSocketName = tmuxSpec?.socketName ?? HolySessionTmuxSpec.defaultSocketName
        tmuxSessionName = tmuxSpec?.sessionName ?? ""
        tmuxCreateIfMissing = tmuxSpec?.createIfMissing ?? true
        workingDirectory = launchSpec.workingDirectory ?? fallbackWorkingDirectory
        command = launchSpec.command ?? ""
        initialInput = launchSpec.initialInput ?? ""
        waitAfterCommand = launchSpec.waitAfterCommand
        environment = launchSpec.environment

        if let workspace = launchSpec.workspace {
            workspaceStrategy = workspace.strategy
            repositoryRoot = workspace.repositoryRoot ?? contextualRepositoryRoot ?? fallbackWorkingDirectory
            branchName = workspace.branchName ?? ""
        } else {
            workspaceStrategy = .directDirectory
            repositoryRoot = contextualRepositoryRoot ?? fallbackWorkingDirectory
            branchName = ""
        }
    }

    var launchSpec: HolySessionLaunchSpec {
        .init(
            runtime: runtime,
            title: title.isEmpty ? runtime.displayName : title,
            objective: objective.nilIfBlank,
            task: linkedTask,
            budget: budget,
            transport: .init(
                kind: transportKind,
                hostLabel: remoteHostLabel.nilIfBlank,
                sshDestination: remoteHostDestination.nilIfBlank
            ),
            tmux: useTmuxBacking ? .init(
                socketName: tmuxSocketName.nilIfBlank,
                sessionName: tmuxSessionName.nilIfBlank,
                createIfMissing: tmuxCreateIfMissing
            ) : nil,
            workingDirectory: workingDirectory.nilIfBlank,
            command: command.nilIfBlank,
            initialInput: initialInput.nilIfBlank,
            waitAfterCommand: waitAfterCommand,
            environment: environment,
            workspace: workspaceSpec
        )
    }

    var workspaceSpec: HolySessionWorkspaceSpec? {
        guard transportKind == .local else {
            return nil
        }

        switch workspaceStrategy {
        case .directDirectory:
            return nil
        case .attachExistingWorktree:
            return .init(strategy: .attachExistingWorktree, repositoryRoot: nil, branchName: nil)
        case .createManagedWorktree:
            return .init(
                strategy: .createManagedWorktree,
                repositoryRoot: repositoryRoot.nilIfBlank ?? workingDirectory.nilIfBlank,
                branchName: branchName.nilIfBlank
            )
        }
    }

    var budget: HolySessionBudget? {
        let tokenLimit = Self.parseInteger(tokenBudget)
        let costLimitUSD = Self.parseCurrency(costBudgetUSD)
        let budget = HolySessionBudget(
            tokenLimit: tokenLimit,
            costLimitUSD: costLimitUSD,
            warningThreshold: 0.8,
            enforcementPolicy: budgetEnforcementPolicy
        )
        return budget.isConfigured ? budget : nil
    }

    var hasValidBudgetInput: Bool {
        if !tokenBudget.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           Self.parseInteger(tokenBudget) == nil {
            return false
        }

        if !costBudgetUSD.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           Self.parseCurrency(costBudgetUSD) == nil {
            return false
        }

        return true
    }

    private static func parseInteger(_ value: String) -> Int? {
        let cleaned = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
        guard !cleaned.isEmpty else { return nil }
        return Int(cleaned)
    }

    private static func parseCurrency(_ value: String) -> Double? {
        let cleaned = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "$", with: "")
        guard !cleaned.isEmpty else { return nil }
        return Double(cleaned)
    }

    private static func costString(from value: Double) -> String {
        if value.rounded() == value {
            return String(format: "%.0f", value)
        }

        return String(format: "%.2f", value)
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
