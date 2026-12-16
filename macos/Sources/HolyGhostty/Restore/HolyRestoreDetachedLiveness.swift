import Darwin
import Foundation

extension HolyRestoreLivenessLedger.LiveSession {
    /// The local tmux session this entry names. Nil for a remote entry and
    /// for one that never learned its session name.
    var localTmuxTarget: HolyRestoreDetachedLiveness.Target? {
        guard isLocal, let tmuxSessionName, !tmuxSessionName.isEmpty else { return nil }
        return .init(socketName: tmuxSocketName, sessionName: tmuxSessionName)
    }
}

/// Sessions the user detached from the window while tmux kept running them:
/// which of those records still stand, and which of those sessions tmux still
/// runs at the next launch.
enum HolyRestoreDetachedLiveness {
    typealias LiveSession = HolyRestoreLivenessLedger.LiveSession

    struct Target: Hashable, Sendable {
        let socket: String
        let sessionName: String

        init(socketName: String?, sessionName: String) {
            socket = socketName.flatMap { $0.isEmpty ? nil : $0 } ?? "default"
            self.sessionName = sessionName
        }
    }

    /// What one socket said about its sessions.
    enum SocketAnswer: Equatable, Sendable {
        case running(Set<String>)
        /// tmux reported that nothing listens on the socket.
        case serverAbsent
        /// A timeout, a launch failure, or an error that proves nothing.
        case unknown
    }

    /// The launch probe runs before the first roster decision, so one slow
    /// server may hold launch no longer than this.
    static let socketProbeBudget: TimeInterval = 2

    // MARK: - Standing records

    /// A record stands until its session is back in the roster, under its own
    /// id or under another row attached to the same tmux session, or until
    /// its archive row is gone and nothing is left to restore. Nil archives
    /// means the archive is not being judged.
    static func standing(
        _ recorded: [UUID: LiveSession],
        attached: [LiveSession],
        archivedSourceIDs: Set<UUID>? = nil
    ) -> [UUID: LiveSession] {
        guard !recorded.isEmpty else { return recorded }
        let attachedIDs = Set(attached.map(\.sourceSessionID))
        let attachedTargets = Set(attached.compactMap(\.localTmuxTarget))
        return recorded.filter { id, entry in
            !attachedIDs.contains(id)
                && entry.localTmuxTarget.map(attachedTargets.contains) != true
                && archivedSourceIDs?.contains(id) != false
        }
    }

    /// Ledger order: stable for the same set, so an unchanged set never
    /// rewrites the file.
    static func ordered(_ recorded: [UUID: LiveSession]) -> [LiveSession] {
        recorded.values.sorted { $0.sourceSessionID.uuidString < $1.sourceSessionID.uuidString }
    }

    // MARK: - Reality check

    /// The detached sessions that must not be called interrupted: tmux lists
    /// them, or could not be asked. Only a server's own answer, a complete
    /// list without the name or "nothing is listening", proves a session dead.
    static func stillRunningSourceIDs(
        of detached: [LiveSession],
        probe: (String) -> SocketAnswer = { probeSocket($0) }
    ) -> Set<UUID> {
        let sockets = Set(detached.compactMap { $0.localTmuxTarget?.socket })
        let answers = Dictionary(uniqueKeysWithValues: sockets.map { ($0, probe($0)) })
        return Set(detached.filter { entry in
            guard let target = entry.localTmuxTarget else { return true }
            switch answers[target.socket] {
            case let .running(names): return names.contains(target.sessionName)
            case .serverAbsent: return false
            case .unknown, nil: return true
            }
        }.map(\.sourceSessionID))
    }

    /// One `tmux list-sessions` on one socket, through the login shell that
    /// every other local tmux command uses to find tmux. `-u` keeps tmux from
    /// rewriting non-ASCII names when Dock launches the app without a locale.
    static func probeSocket(_ socket: String, budget: TimeInterval = socketProbeBudget) -> SocketAnswer {
        guard HolyTmuxSource.isValid(socket) else { return .unknown }
        return run(
            "/bin/zsh",
            ["-lc", #"exec tmux "$@""#, "zsh", "-u"] + HolyTmuxSource.arguments(socket)
                + ["list-sessions", "-F", "#{session_name}"],
            budget: budget
        )
    }

    /// tmux prints `no server running on <path>` for ECONNREFUSED and
    /// `error connecting to <path> (No such file or directory)` for ENOENT.
    /// Any other failure says nothing about the sessions.
    static func answer(exitCode: Int32, stdout: String, stderr: String) -> SocketAnswer {
        if exitCode == 0 {
            return .running(Set(stdout.split(whereSeparator: \.isNewline).map(String.init)))
        }
        let absent = stderr.split(whereSeparator: \.isNewline).contains { line in
            let line = line.lowercased()
            return line.hasPrefix("no server running on ")
                || (line.hasPrefix("error connecting to ") && line.hasSuffix("(no such file or directory)"))
        }
        return absent ? .serverAbsent : .unknown
    }

    /// Synchronous because launch decides on the answer. Past the budget the
    /// child this call started is killed and the answer is unknown.
    static func run(_ executable: String, _ arguments: [String], budget: TimeInterval) -> SocketAnswer {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipes = (stdout: Pipe(), stderr: Pipe())
        process.standardOutput = pipes.stdout
        process.standardError = pipes.stderr

        let finished = DispatchGroup()
        finished.enter()
        process.terminationHandler = { _ in finished.leave() }
        do {
            try process.run()
        } catch {
            finished.leave()
            return .unknown
        }
        let stdout = Output(), stderr = Output()
        for (handle, output) in [(pipes.stdout.fileHandleForReading, stdout), (pipes.stderr.fileHandleForReading, stderr)] {
            DispatchQueue.global(qos: .userInitiated).async(group: finished) {
                output.set(handle.readDataToEndOfFile())
            }
        }

        guard finished.wait(timeout: .now() + budget) == .success else {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            return .unknown
        }
        // Undecodable output is not an empty session list.
        guard let listed = stdout.text, let complaint = stderr.text else { return .unknown }
        return answer(exitCode: process.terminationStatus, stdout: listed, stderr: complaint)
    }

    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func set(_ value: Data) { lock.withLock { data = value } }
        var text: String? { lock.withLock { String(bytes: data, encoding: .utf8) } }
    }
}
