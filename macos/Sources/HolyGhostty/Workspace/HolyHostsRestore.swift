import Foundation

// MARK: - Target

/// The one tmux session a Hosts row stands for, as discovery last saw it.
struct HolyHostsRestoreTarget: Equatable, Sendable {
    /// Registers Holy writes once, when it creates a session. For a local
    /// session they are the only evidence that a name still means the session
    /// the row was drawn from: local tmux discovery reports no incarnation.
    typealias CreationRegisters = HolyDiscoveredTmuxSession.CreationRegisters

    let rowID: String
    let hostID: UUID
    let hostLabel: String
    /// SSH destination, or nil for this Mac.
    let route: String?
    /// tmux socket name, or nil for the default server.
    let socketName: String?
    let sessionName: String
    /// The exact incarnation, when the host reported one. Remote rows always do.
    let identity: HolyHostLinkSessionIdentity?
    let creationRegisters: CreationRegisters

    init(_ session: HolyDiscoveredTmuxSession, on host: HolyRemoteHostRecord?) {
        rowID = session.id
        hostID = host?.id ?? session.hostID
        hostLabel = host?.displayTitle ?? session.hostLabel
        route = host.map { $0.normalized().sshDestination }
        socketName = session.tmuxSocketName
        sessionName = session.sessionName
        identity = session.liveIdentity
        creationRegisters = .init(session)
    }

    var isRemote: Bool { route != nil }
}

/// What the tmux server says about a restore target right now.
enum HolyHostsTargetObservation: Equatable, Sendable {
    /// The exact session is there, with this many clients attached.
    case present(attachedClientCount: Int)
    /// A complete answer from its server does not list it.
    case absent
    /// Its name now belongs to another session.
    case replaced
    /// The server could not be asked, so nothing is known.
    case unavailable(String)
}

// MARK: - Outcome

/// Why a restore did not end in a usable terminal. Each case is a sentence
/// the row can show and a fact the caller can branch on.
enum HolyHostsRestoreFailure: Equatable, Sendable {
    /// The session is no longer on its tmux server.
    case sessionEnded(host: String)
    /// Another session answers to the name. It is never opened in its place.
    case sessionReplaced(host: String)
    /// The server could not confirm the session, so nothing was started.
    case hostUnavailable(host: String, detail: String)
    /// The roster already holds a different incarnation under this name.
    case rosterConflict(title: String)
    /// Holy could not create a terminal for the session.
    case terminalUnavailable
    /// The existing reconnection path declined, with its reason.
    case reconnectRefused(String)
    /// The terminal process ended before a connection was confirmed.
    case viewerExited(String?)
    /// The attachment reported a failure of its own.
    case viewerFailed(String)
    /// No connection was confirmed inside the budget.
    case timedOut(seconds: Int)
    /// The terminal has not started: it is still waiting its turn to open a
    /// connection to this host.
    case stillQueued(host: String)
    /// Holy is in the middle of creating a session under this name.
    case creationPending(title: String)
    /// The row left the roster while it was connecting.
    case closedBeforeConnecting

    /// The session the row described is gone or is no longer the one behind
    /// its name.
    var isIdentityLoss: Bool {
        switch self {
        case .sessionEnded, .sessionReplaced: return true
        default: return false
        }
    }

    var summary: String {
        switch self {
        case let .sessionEnded(host):
            return "This session is no longer running on \(host). Refresh to see what is there now."
        case let .sessionReplaced(host):
            return "Another session now uses this name on \(host). Nothing was opened. Refresh, then attach to the row you want."
        case let .hostUnavailable(host, detail):
            return "Could not verify this session on \(host), so nothing was started. \(detail)"
        case let .rosterConflict(title):
            return "Holy already lists a different session under this name (\(title)). Archive that row, then attach to this one."
        case .terminalUnavailable:
            return "Holy could not create a terminal for this session."
        case let .reconnectRefused(reason):
            return reason
        case let .viewerExited(output):
            if let output, !output.isEmpty { return "The terminal exited before it connected: \(output)" }
            return "The terminal exited before it connected."
        case let .viewerFailed(reason):
            return reason
        case let .timedOut(seconds):
            return "Holy started a terminal but could not confirm it connected within \(seconds) seconds."
        case let .stillQueued(host):
            return "This terminal is still waiting its turn to connect to \(host). It will attach on its own. Retry to check on it."
        case let .creationPending(title):
            return "Holy is still creating a session under this name (\(title)). Wait for it to finish, then refresh."
        case .closedBeforeConnecting:
            return "The terminal was closed before it connected."
        }
    }

    /// The summary for the log: the same sentence, without anything a
    /// terminal printed.
    var logSummary: String {
        if case .viewerExited = self { return Self.viewerExited(nil).summary }
        return summary
    }
}

enum HolyHostsRestoreOutcome: Equatable, Sendable {
    /// A healthy terminal already existed and was brought forward. Nothing new
    /// was created.
    case opened(sessionID: UUID)
    /// A viewer was started or reconnected, and its connection was confirmed.
    case restored(sessionID: UUID)
    case failed(HolyHostsRestoreFailure)

    var sessionID: UUID? {
        switch self {
        case let .opened(sessionID), let .restored(sessionID): return sessionID
        case .failed: return nil
        }
    }

    var isSuccess: Bool { sessionID != nil }

    var failure: HolyHostsRestoreFailure? {
        if case let .failed(failure) = self { return failure }
        return nil
    }
}

// MARK: - Row state

/// What one Hosts row offers. The label follows what Holy can prove.
enum HolyHostsRowStatus: Equatable, Sendable {
    /// Discovered, and Holy holds no usable viewer on it: Attach.
    case needsViewer
    /// A restore is in flight: Connecting.
    case connecting
    /// Holy holds a usable connection: Open.
    case open
    /// The last restore failed. The row keeps the reason until it is retried.
    case failed(String)

    var actionTitle: String {
        switch self {
        case .needsViewer: return "Attach"
        case .connecting: return "Connecting…"
        case .open: return "Open"
        case .failed: return "Retry"
        }
    }
}

/// One bulk restore, from the moment it is requested. Every requested row
/// ends with exactly one outcome.
struct HolyHostsBulkRestore: Equatable, Sendable {
    struct Entry: Equatable, Sendable, Identifiable {
        let id: String
        let title: String
        var outcome: HolyHostsRestoreOutcome?
    }

    private(set) var entries: [Entry]

    init(_ rows: [(id: String, title: String)]) {
        entries = rows.map { Entry(id: $0.id, title: $0.title, outcome: nil) }
    }

    mutating func record(_ outcome: HolyHostsRestoreOutcome, for id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].outcome = outcome
    }

    var requestedCount: Int { entries.count }
    var finishedCount: Int { entries.filter { $0.outcome != nil }.count }
    var succeededCount: Int { entries.filter { $0.outcome?.isSuccess == true }.count }
    var failed: [Entry] { entries.filter { $0.outcome?.failure != nil } }
    var isFinished: Bool { finishedCount == requestedCount }
    /// A bulk restore with one failure is not a success.
    var isCompleteSuccess: Bool { isFinished && failed.isEmpty }

    var summary: String {
        guard isFinished else { return "Attaching… \(finishedCount) of \(requestedCount) finished" }
        if failed.isEmpty {
            return requestedCount == 1 ? "1 session attached" : "All \(requestedCount) sessions attached"
        }
        return "\(succeededCount) of \(requestedCount) attached · \(failed.count) failed and stayed selected"
    }
}

// MARK: - Viewer state

/// A session's viewer, by the roster's own repair rules.
enum HolySessionViewerState: Equatable {
    /// A remote pane launch is queued behind the pool's admission.
    case starting
    /// The terminal process is running.
    case running
    /// No terminal process: it was never started, or it exited.
    case exited
    /// The attachment reported a failure.
    case failed(String)
}

extension HolySession {
    /// A running process is a running viewer, whatever else the row reports:
    /// an attachment issue can be a note on a terminal that works. Without a
    /// process, the issue is the reason there is none.
    var viewerState: HolySessionViewerState {
        if paneAttachmentQueued { return .starting }
        if !awaitsRemoteObservation, surfaceView.surface != nil, !surfaceView.processExited {
            return .running
        }
        if let issue = remoteAttachmentIssue?.trimmingCharacters(in: .whitespacesAndNewlines), !issue.isEmpty {
            return .failed(issue)
        }
        return .exited
    }

    /// The converge planner's rule, reused: a viewer is live when its process
    /// runs and the server counts a client on the session. A running process
    /// on a session with no client is a zombie, and a zombie needs repair.
    func holdsUsableConnection(attachedClientCount: Int) -> Bool {
        viewerState == .running && attachedClientCount > 0
    }

    /// The last thing the viewer's own command printed, as the reason it
    /// exited: for a failed attach, tmux's own error.
    var lastTerminalLine: String? {
        Self.lastCommandLine(in: surfaceView.cachedScreenContents.get())
    }

    /// The terminal appends a notice of its own when a process exits: a rule
    /// and a "failed to launch" block after a quick exit, or a one-line
    /// "Process exited" otherwise. Before the command runs, `login` may greet
    /// the user. None of these is the command's reason, so the answer is the
    /// last line the command itself printed, or nothing when it printed none.
    nonisolated static func lastCommandLine(in screen: String) -> String? {
        var lines = screen.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if let notice = lines.firstIndex(where: { line in
            line.hasPrefix("Ghostty failed to launch the requested command")
                || (!line.isEmpty && line.allSatisfy { $0 == "\u{2501}" })
        }) {
            lines.removeSubrange(notice...)
        }
        return lines.last { line in
            !line.isEmpty && !line.hasPrefix("Process exited. Press any key") && !isLoginGreeting(line)
        }
    }

    /// What `login` prints ahead of the command: when the user last logged in,
    /// and whether mail is waiting.
    private nonisolated static func isLoginGreeting(_ line: String) -> Bool {
        line.hasPrefix("Last login: ") || line == "You have new mail." || line == "You have mail."
    }
}

// MARK: - Dependencies

/// The I/O a Hosts restore performs outside the app. `HolyWorkspaceStore`
/// holds the decisions; these are the questions it asks a host and the waits
/// between them. Production asks the real tmux server through the existing
/// identity census and Host Link. An isolated fixture answers them itself.
struct HolyHostsRestoreDependencies {
    /// What the server says about the target now. Asked before a restore acts,
    /// and again as the evidence that a local viewer attached.
    var observeTarget: @Sendable (HolyHostsRestoreTarget) async -> HolyHostsTargetObservation
    /// One current census per host/socket for the batch. Each target is still
    /// judged against its identity and its own socket's coverage.
    var observeTargets: @Sendable ([HolyHostsRestoreTarget], HolyRemoteHostRecord?) async -> [String: HolyHostsTargetObservation]
    /// Host Link's proof for one exact remote viewer: `attached` when its
    /// client is on the session.
    var remoteViewerStatus: @Sendable (_ route: String, HolyHostLinkSessionIdentity, _ viewer: UUID) async throws -> String
    /// Stands in for the store's remote reconnection in an isolated fixture.
    /// Nil in production, where the existing repair path runs.
    var reconnectRemoteSession: (@MainActor (UUID) async -> Bool)?
    /// How long one restore may take to prove its connection: the budget of
    /// one Hosts request.
    var confirmationBudget: Duration
    /// The pause between two looks at a connecting viewer: Host Link's own
    /// interval for re-reading an observation.
    var confirmationPollInterval: Duration
    var sleep: @Sendable (Duration) async -> Void

    static var production: HolyHostsRestoreDependencies {
        .init(
            observeTarget: { await observe($0) },
            observeTargets: { targets, host in
                if let host { return await observeRemote(targets, on: host) }
                return await observeLocalTargets(targets)
            },
            remoteViewerStatus: { route, identity, viewer in
                try await HolyHostLinkHostsAdapter.routes
                    .inspectViewer(route: route, identity: identity, viewer: viewer)["status"] ?? ""
            },
            reconnectRemoteSession: nil,
            confirmationBudget: .seconds(HolyRemoteTmuxDiscoveryService.hostsRequestBudget),
            confirmationPollInterval: .seconds(HolyHostLinkRegistry.observationReuseInterval),
            sleep: { try? await Task.sleep(for: $0) }
        )
    }

    private struct LocalSocket: Hashable {
        let hostID: UUID
        let name: String
    }

    /// Local Attach All needs no per-session shell, metadata inspection or
    /// Git read before opening viewers. A failed socket affects only its rows.
    static func observeLocalTargets(
        _ targets: [HolyHostsRestoreTarget],
        read: @escaping @Sendable (HolyHostsRestoreTarget) async throws -> [HolyDiscoveredTmuxSession] = { target in
            try await HolyRemoteTmuxDiscoveryService.shared.discoverLocalIdentitySessionsThrowing(
                hostID: target.hostID, hostLabel: target.hostLabel,
                tmuxSocketName: target.socketName ?? "default",
                timeout: HolyWorkspaceStore.lifecycleIdentityBudget, includeHiddenSessions: true
            )
        }
    ) async -> [String: HolyHostsTargetObservation] {
        let local = targets.filter { $0.route == nil }
        let sockets = Dictionary(grouping: local) { LocalSocket(hostID: $0.hostID, name: $0.socketName ?? "default") }
        var observations = Dictionary(uniqueKeysWithValues: targets.filter { $0.route != nil }.map {
            ($0.rowID, HolyHostsTargetObservation.unavailable("This row belongs to a remote host."))
        })
        await withTaskGroup(of: [String: HolyHostsTargetObservation].self) { group in
            for rows in sockets.values {
                guard let first = rows.first else { continue }
                group.addTask {
                    do {
                        let sessions = try await read(first)
                        return Dictionary(uniqueKeysWithValues: rows.map { ($0.rowID, observation(of: $0, among: sessions)) })
                    } catch {
                        return Dictionary(uniqueKeysWithValues: rows.map { ($0.rowID, .unavailable(error.localizedDescription)) })
                    }
                }
            }
            for await result in group { observations.merge(result) { _, newer in newer } }
        }
        return observations
    }

    private static func observeRemote(
        _ targets: [HolyHostsRestoreTarget], on host: HolyRemoteHostRecord
    ) async -> [String: HolyHostsTargetObservation] {
        let host = host.normalized()
        let scopes = Set(targets.compactMap { $0.identity?.socket }).sorted()
        do {
            let request = HolyHostLinkHostRequest(
                id: host.id, route: host.sshDestination, scopes: scopes,
                configurationRevision: host.updatedAt
            )
            let evidence = try await HolyHostLinkHostsAdapter.shared.evidence(
                request, timeout: HolyWorkspaceStore.lifecycleIdentityBudget
            )
            return remoteObservations(of: targets, route: host.sshDestination, in: evidence)
        } catch {
            return Dictionary(uniqueKeysWithValues: targets.map {
                ($0.rowID, .unavailable(error.localizedDescription))
            })
        }
    }

    static func remoteObservations(
        of targets: [HolyHostsRestoreTarget], route: String, in evidence: HolyHostLinkEvidence
    ) -> [String: HolyHostsTargetObservation] {
        Dictionary(uniqueKeysWithValues: targets.map { target in
            guard target.route == route, evidence.route == route, let identity = target.identity else {
                return (target.rowID, .unavailable("This row carries no verified identity for this host. Refresh and try again."))
            }
            return (target.rowID, observation(of: target, identity: identity, in: evidence))
        })
    }

    /// One cheap identity read of the server that owns the target. Local: one
    /// `tmux list-sessions` on its socket. Remote: Host Link's current census,
    /// held to the row's exact incarnation.
    private static func observe(_ target: HolyHostsRestoreTarget) async -> HolyHostsTargetObservation {
        guard let route = target.route else {
            do {
                let sessions = try await HolyRemoteTmuxDiscoveryService.shared.discoverLocalIdentitySessionsThrowing(
                    hostID: target.hostID,
                    hostLabel: target.hostLabel,
                    tmuxSocketName: target.socketName ?? "default",
                    timeout: HolyWorkspaceStore.lifecycleIdentityBudget,
                    includeHiddenSessions: true
                )
                return observation(of: target, among: sessions)
            } catch {
                return .unavailable(error.localizedDescription)
            }
        }

        guard let identity = target.identity else {
            return .unavailable("This row carries no verified identity. Refresh and try again.")
        }
        do {
            let host = HolyRemoteHostRecord(label: target.hostLabel, sshDestination: route, tmuxSocketName: identity.socket)
            let evidence = try await HolyHostLinkHostsAdapter.shared.evidence(
                host: host, timeout: HolyWorkspaceStore.lifecycleIdentityBudget
            )
            return observation(of: target, identity: identity, in: evidence)
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    /// One Host Link census, read for one exact incarnation.
    static func observation(
        of target: HolyHostsRestoreTarget,
        identity: HolyHostLinkSessionIdentity,
        in evidence: HolyHostLinkEvidence
    ) -> HolyHostsTargetObservation {
        let scope = identity.socket
        switch evidence.presence(scope: scope, name: target.sessionName, expected: identity) {
        case .present:
            let attached = evidence.completePanes.first { $0.identity == identity }
                .flatMap { Int($0["session_attached"]) } ?? 0
            return .present(attachedClientCount: attached)
        case .absent:
            return .absent
        case .unknown("session_name_reused"):
            return .replaced
        case .unknown("server_identity_changed"):
            // A complete answer from another tmux server on this socket. The
            // server the row was read from is gone, and its sessions with it.
            if case .present = evidence.presence(scope: scope, name: target.sessionName, expected: nil) {
                return .replaced
            }
            return .absent
        case let .unknown(reason):
            return .unavailable("Its tmux server could not be read (\(reason)).")
        }
    }

    /// A complete census of one local socket, read for one name.
    static func observation(
        of target: HolyHostsRestoreTarget,
        among sessions: [HolyDiscoveredTmuxSession]
    ) -> HolyHostsTargetObservation {
        let matches = sessions.filter {
            $0.hostID == target.hostID && ($0.tmuxSocketName ?? "default") == (target.socketName ?? "default")
                && $0.sessionName == target.sessionName
        }
        guard let match = matches.first else { return .absent }
        guard matches.count == 1 else {
            return .unavailable("More than one session answered to this name.")
        }
        // A register that differs belongs to another session behind the same
        // name. Agreement proves nothing; disagreement proves replacement.
        if target.creationRegisters != .init(match) { return .replaced }
        return .present(attachedClientCount: match.attachedClientCount)
    }
}
