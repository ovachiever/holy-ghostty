import Foundation

/// A native identity is bound to its runtime, execution host and tmux target.
/// Display labels and history timestamps cannot create this evidence.
struct HolyRestoreIdentityEvidence: Codable, Equatable, Sendable {
    let runtime: HolySessionRuntime
    let conversationID: String
    let executionHost: String
    let socket: String?
    let sessionName: String?
    let owner: String
    let observedAtMilliseconds: Int64

    init(metadata: HolyHarnessMetadata, spec: HolySessionLaunchSpec) {
        runtime = spec.runtime
        conversationID = metadata.conversationID
        executionHost = HolyRestoreAttempt.host(spec)
        socket = spec.tmux?.socketName
        sessionName = spec.tmux?.sessionName
        owner = metadata.owner
        observedAtMilliseconds = metadata.observedAtMilliseconds
    }

    func agrees(with spec: HolySessionLaunchSpec, conversationID: String) -> Bool {
        runtime == spec.runtime && self.conversationID == conversationID
            && executionHost == HolyRestoreAttempt.host(spec)
            && socket == spec.tmux?.socketName && sessionName == spec.tmux?.sessionName
    }
}

/// Saved in the existing launch-spec JSON before dispatch. Reopening the app
/// reconciles this attempt; uncertainty cannot authorize a second creation.
struct HolyRestoreAttempt: Codable, Equatable, Sendable {
    enum Route: String, Codable, Sendable {
        case savedIdentity, selectedHistory, existingTarget, shellRecreation, rekey
    }
    let id: UUID
    let route: Route
    let runtime: HolySessionRuntime
    let providerSessionID: String?
    let executionHost: String
    let workingDirectory: String
    let socket: String?
    let sessionName: String?
    let originalLaunchDirectory: String?
    let startedAt: Date
    var observation: HolyRestoreObservation?

    init(route: Route, spec: HolySessionLaunchSpec, providerSessionID: String?, originalLaunchDirectory: String?) {
        id = UUID()
        self.route = route
        runtime = spec.runtime
        self.providerSessionID = providerSessionID
        executionHost = Self.host(spec)
        workingDirectory = spec.workingDirectory ?? ""
        socket = spec.tmux?.normalized.socketName
        sessionName = spec.tmux?.normalized.sessionName
        self.originalLaunchDirectory = originalLaunchDirectory
        // Match HolyPersistenceCoders' whole-second ISO-8601 Date encoding so
        // read-back verification (`decoded == record.launchSpec`) round-trips.
        startedAt = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down))
    }

    static func host(_ spec: HolySessionLaunchSpec) -> String {
        spec.transport.normalized.sshDestination ?? "local"
    }

    func matches(_ spec: HolySessionLaunchSpec) -> Bool {
        runtime == spec.runtime && executionHost == Self.host(spec)
            && workingDirectory == spec.workingDirectory && providerSessionID == spec.providerSessionID
            && socket == spec.tmux?.normalized.socketName && sessionName == spec.tmux?.normalized.sessionName
    }
}

/// Bounded execution-host facts. A process or pane alone never yields confirmed.
struct HolyRestoreObservation: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Sendable { case confirmed, unconfirmed, rejected, absent, conflict }
    let outcome: Outcome
    let reason: String
    var evidence: [String: String] = [:]
    var identity: HolyHostLinkSessionIdentity?

    static func unconfirmed(_ reason: String) -> Self { .init(outcome: .unconfirmed, reason: reason) }

    init(outcome: Outcome, reason: String, evidence: [String: String] = [:], identity: HolyHostLinkSessionIdentity? = nil) {
        self.outcome = outcome
        self.reason = reason
        self.evidence = evidence
        self.identity = identity
    }

    init(values: [String: String]) {
        outcome = Outcome(rawValue: values["outcome"] ?? "") ?? .unconfirmed
        reason = values["reason"] ?? "The execution host supplied no confirmation."
        evidence = values
        if let socket = values["socket"], let epoch = values["server_epoch"],
           let sessionID = values["session_id"], let created = values["created"] {
            identity = .init(socket: socket, serverEpoch: epoch, sessionID: sessionID, created: created)
        }
    }
}
