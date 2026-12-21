import Foundation

/// Lifecycle and identity facts Holy already holds for one roster session,
/// read from the hook registers and the Host Link / local monitor. No screen
/// text: terminal content is never evidence of readiness here.
struct HolyCoordWakeSessionEvidence: Equatable, Sendable {
    var runtime: HolySessionRuntime
    var lifecycle: HolyAgentLifecycleState?
    var lifecycleOccurredAt: Date?
    var lifecycleReasonCode: String?
    var lifecycleSource: String?
    var processExited: Bool
    var producerProcessAlive: Bool?
    var harnessSessionID: String?
    /// Pane ids of the session's tmux session in the latest observation.
    var paneIDs: [String]
    var transportIssue: String?

    init(
        runtime: HolySessionRuntime,
        lifecycle: HolyAgentLifecycleState? = nil,
        lifecycleOccurredAt: Date? = nil,
        lifecycleReasonCode: String? = nil,
        lifecycleSource: String? = nil,
        processExited: Bool = false,
        producerProcessAlive: Bool? = nil,
        harnessSessionID: String? = nil,
        paneIDs: [String] = [],
        transportIssue: String? = nil
    ) {
        self.runtime = runtime
        self.lifecycle = lifecycle
        self.lifecycleOccurredAt = lifecycleOccurredAt
        self.lifecycleReasonCode = lifecycleReasonCode
        self.lifecycleSource = lifecycleSource
        self.processExited = processExited
        self.producerProcessAlive = producerProcessAlive
        self.harnessSessionID = harnessSessionID
        self.paneIDs = paneIDs
        self.transportIssue = transportIssue
    }
}

/// What Holy may do with a wake demand right now.
enum HolyCoordWakeReadiness: Equatable, Sendable {
    /// The worker is idle on every axis Holy can read; `evidence` is what the
    /// dispatch mark records.
    case ready(evidence: String)
    /// Hold the reservation and say why (`--waiting <reason>`).
    case waiting(reason: String)
    /// This session is not the demand's recipient incarnation, or cannot be
    /// reached by Holy at all; Holy neither requests nor sends.
    case undeliverable(reason: String)
}

enum HolyCoordWakeReadinessPolicy {
    /// Claude Code's own idle interval: the `idle_prompt` notification fires
    /// "about 60 seconds after Claude finishes responding, and only if you
    /// haven't typed since" (code.claude.com/docs/en/hooks, Notification,
    /// read 2026-11-05). A Stop is a stop attempt that a sibling Stop hook may
    /// still turn into a continuation; the runtime's idle interval is the one
    /// settle window the runtime itself stands behind. `idle-finished` is that
    /// notification arriving, so it needs no further wait.
    static let runtimeIdleInterval: TimeInterval = 60
    static let runtimeIdleReasonCode = "idle-finished"
    static let runtimeIdleReasonSource = "code.claude.com/docs/en/hooks#notification idle_prompt ≈60 s"

    /// Runtimes with a documented inbox channel Holy can deliver through.
    static let inboxRuntimes = Set(HolyRuntimeRegistry.all.filter { $0.wakeChannel == .inbox }.map(\.runtime))
    static let reloadRuntimes = Set(HolyRuntimeRegistry.all.filter { $0.wakeChannel == .reload }.map(\.runtime))
    static let reloadIdleInterval: TimeInterval = 5

    static func evaluate(
        _ evidence: HolyCoordWakeSessionEvidence,
        recipient: HolyCoordWakeHarness?,
        deliveryHostNames: [String],
        now: Date,
        isExplicitContinue: Bool = false
    ) -> HolyCoordWakeReadiness {
        if let host = recipient?.host?.nilIfBlankWake, !deliveryHostNames.isEmpty,
           !deliveryHostNames.contains(where: { $0.caseInsensitiveCompare(host) == .orderedSame }) {
            return .undeliverable(reason: "worker runs on \(host), not on \(deliveryHostNames.joined(separator: "/"))")
        }
        guard let recipient else {
            return .undeliverable(reason: "coord recorded no harness facts for the worker")
        }
        guard recipient.pid != nil, recipient.pidStart?.nilIfBlankWake != nil else {
            return .undeliverable(reason: "coord recorded no process anchor (pid and start time) for the worker")
        }
        // Coord pins the process, its start, the harness session and the pane
        // in its dispatch receipt, and a delivery is bound to all four. A
        // worker whose record lacks one cannot be pinned, so it is never
        // requested: nothing is filled in from the roster's own guess.
        guard let pane = recipient.pane?.nilIfBlankWake else {
            return .undeliverable(reason: "coord recorded no pane for the worker; a delivery cannot be bound to it")
        }
        guard let recipientSession = recipient.session?.nilIfBlankWake else {
            return .undeliverable(reason: "coord recorded no harness session for the worker; a delivery cannot be bound to it")
        }
        guard let own = evidence.harnessSessionID?.nilIfBlankWake else {
            return .undeliverable(reason: "this session has published no harness identity to check coord's against")
        }
        if !HolyHarnessSessionIdentity.matches(own, recipientSession) {
            return .undeliverable(reason: "coord names a different harness session than this row")
        }
        if !evidence.paneIDs.isEmpty, !evidence.paneIDs.contains(pane) {
            return .undeliverable(reason: "worker pane \(pane) is not a pane of this session")
        }
        if recipient.process == "gone" {
            return .undeliverable(reason: "coord verified the worker process is gone")
        }
        if evidence.processExited {
            return .undeliverable(reason: "the session's process exited")
        }
        if evidence.producerProcessAlive == false {
            return .undeliverable(reason: "the agent process that published lifecycle is no longer running")
        }
        guard inboxRuntimes.union(reloadRuntimes).contains(evidence.runtime) else {
            return .undeliverable(reason: "\(evidence.runtime.displayName) has no supported wake delivery channel")
        }
        if let issue = evidence.transportIssue?.nilIfBlankWake {
            return .waiting(reason: "host link: \(issue)")
        }
        if recipient.process == "unverifiable" {
            return .waiting(reason: "coord cannot verify the worker process on its host yet")
        }
        guard let lifecycle = evidence.lifecycle else {
            return .waiting(reason: "no lifecycle evidence from the session's hooks yet")
        }
        let occurredAt = evidence.lifecycleOccurredAt ?? now
        let age = max(0, now.timeIntervalSince(occurredAt))
        switch lifecycle {
        case .ended:
            return .undeliverable(reason: "the agent session ended")
        case .working:
            if age >= HolySessionIndicatorPolicy.workingLease {
                return .waiting(reason: "agent may be stalled: working claim expired without a newer hook")
            }
            return .waiting(reason: "busy: working for \(Int(age)) s")
        case .needsUser:
            let detail = evidence.lifecycleReasonCode.map { " (\($0))" } ?? ""
            return .waiting(reason: "waiting on you\(detail); a wake is not an answer to its question")
        case .finished, .failed, .idle:
            let reload = reloadRuntimes.contains(evidence.runtime)
            if reload && lifecycle == .failed
                && evidence.lifecycleReasonCode != "turn-failed-capacity" && !isExplicitContinue {
                return .waiting(reason: "session failed; conversation reload waits for you rather than respawning over an error")
            }
            let interval = reload ? reloadIdleInterval : runtimeIdleInterval
            let settled = lifecycle == .idle
                || (!reload && evidence.lifecycleReasonCode == runtimeIdleReasonCode)
                || age >= interval
            guard settled else {
                let remaining = Int(ceil(interval - age))
                return .waiting(reason: "settling: \(lifecycle.rawValue) \(Int(age)) s ago; a Stop hook may still continue the turn (\(remaining) s)")
            }
            let delivery = reload ? "conversation reload delivery" : "inbox socket delivery"
            let process = "worker pid \(recipient.pid ?? 0) \(recipient.process ?? "unverified")"
            return .ready(evidence: "lifecycle \(lifecycle.rawValue)\(evidence.lifecycleReasonCode.map { "/\($0)" } ?? "") \(Int(age)) s ago; \(process); pane \(pane); harness \(own); \(delivery)")
        }
    }
}

private extension String {
    var nilIfBlankWake: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
