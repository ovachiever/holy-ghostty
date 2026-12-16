import Foundation

/// Fast durable-state reader used beside the OSC delivery path.
///
/// The monitor reads every pane on a server in one grouped query. Local
/// endpoints retain their one-second local execution. Remote observations
/// share the owned Host Link at the existing 750 ms cadence, with a 1.2 s
/// local-child idle budget. Journal contention cannot delay the core snapshot.
/// Polls are sequential and never overlap; failed observations preserve state.
actor HolyTmuxAgentStateMonitor {
    static let shared = HolyTmuxAgentStateMonitor()

    typealias SnapshotSink = @MainActor @Sendable (HolyTmuxAgentStateSnapshot) -> Void
    typealias SnapshotProvider = @Sendable (
        HolyTmuxAgentStateEndpoint
    ) async -> HolyTmuxAgentStateSnapshot

    private static let maximumOutputBytes = 4 * 1_024 * 1_024

    private let snapshotProvider: SnapshotProvider?
    private var pollTasks: [HolyTmuxAgentStateEndpoint: Task<Void, Never>] = [:]
    private var configurationGeneration: UInt64 = 0
    private let monitorID = UUID()

    init(snapshotProvider: SnapshotProvider? = nil) {
        self.snapshotProvider = snapshotProvider
    }

    deinit {
        for task in pollTasks.values {
            task.cancel()
        }
    }

    /// Starts (or replaces) polling for the exact endpoint set. Duplicate
    /// endpoints collapse through `Set`, guaranteeing one command per server
    /// and cadence.
    func start(
        endpoints: [HolyTmuxAgentStateEndpoint],
        requestedGeneration: UInt64? = nil,
        onSnapshot: @escaping SnapshotSink
    ) {
        let generation = requestedGeneration ?? (configurationGeneration &+ 1)
        // Main-actor callers may enqueue rapid reconfigurations in separate
        // Tasks. Those Tasks can reach this actor out of creation order, so a
        // caller-issued generation is the authority on which set is newest.
        guard generation > configurationGeneration else { return }
        configurationGeneration = generation
        cancelPollTasks()

        for endpoint in Set(endpoints) {
            let owner = "monitor:" + monitorID.uuidString + ":" + String(generation) + ":" + UUID().uuidString
            pollTasks[endpoint] = Task { [weak self] in
                while !Task.isCancelled {
                    let startedAt = Date()
                    guard let snapshot = await self?.snapshot(for: endpoint, owner: owner) else { break }
                    guard await self?.deliver(
                        snapshot,
                        generation: generation,
                        to: onSnapshot
                    ) == true else {
                        break
                    }

                    let elapsed = Date().timeIntervalSince(startedAt)
                    let remaining = max(0.05, endpoint.pollInterval - elapsed)
                    try? await Task.sleep(
                        nanoseconds: UInt64(remaining * 1_000_000_000)
                    )
                }
                await HolyHostLinkHostsAdapter.routes.release(owner: owner)
            }
        }
    }

    func stop() {
        configurationGeneration &+= 1
        cancelPollTasks()
    }

    private func cancelPollTasks() {
        for task in pollTasks.values {
            task.cancel()
        }
        pollTasks.removeAll()
    }

    /// The generation check and callback dispatch are serialized on this
    /// actor. A read from a replaced endpoint set may still finish, but it can
    /// no longer publish into the replacement configuration.
    private func deliver(
        _ snapshot: HolyTmuxAgentStateSnapshot,
        generation: UInt64,
        to onSnapshot: @escaping SnapshotSink
    ) async -> Bool {
        guard generation == configurationGeneration,
              !Task.isCancelled else {
            return false
        }

        await onSnapshot(snapshot)
        return generation == configurationGeneration && !Task.isCancelled
    }

    /// Performs one bounded grouped read and throws on transport failure.
    /// Existing state should remain untouched when this throws.
    func read(
        endpoint: HolyTmuxAgentStateEndpoint
    ) async throws -> [HolyTmuxAgentStateObservationKey: HolyTmuxAgentStateObservation] {
        if case .remote = endpoint.location {
            let owner = "monitor-read:" + UUID().uuidString
            do {
                let snapshot = try await HolyHostLinkHostsAdapter.monitor(endpoint: endpoint, owner: owner)
                await HolyHostLinkHostsAdapter.routes.release(owner: owner)
                return snapshot.observations
            } catch {
                await HolyHostLinkHostsAdapter.routes.release(owner: owner)
                throw error
            }
        }
        let observedAt = Date()
        let plan = try Self.commandPlan(for: endpoint)
        let result = await Self.run(plan: plan, timeout: endpoint.commandTimeout)

        switch result {
        case let .completed(stdout, stderr, exitCode, outputOverflowed):
            guard !outputOverflowed else {
                throw HolyTmuxAgentStateMonitorFailure(
                    kind: .outputTooLarge,
                    context: endpoint.hostLabel
                )
            }
            guard exitCode == 0 else {
                let detail = stderr
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .prefix(1_024)
                throw HolyTmuxAgentStateMonitorFailure(
                    kind: .commandFailed,
                    context: detail.isEmpty
                        ? "\(endpoint.hostLabel) exited \(exitCode)"
                        : "\(endpoint.hostLabel): \(detail)"
                )
            }
            return try Self.parse(
                stdout: stdout,
                endpoint: endpoint,
                observedAt: observedAt
            )

        case let .launchFailed(description):
            throw HolyTmuxAgentStateMonitorFailure(
                kind: .launchFailed,
                context: "\(endpoint.hostLabel): \(description)"
            )

        case .timedOut:
            throw HolyTmuxAgentStateMonitorFailure(
                kind: .timedOut,
                context: "\(endpoint.hostLabel) after \(endpoint.commandTimeout) seconds"
            )
        }
    }

    private func snapshot(
        for endpoint: HolyTmuxAgentStateEndpoint, owner: String
    ) async -> HolyTmuxAgentStateSnapshot {
        if let snapshotProvider {
            return await snapshotProvider(endpoint)
        }

        let observedAt = Date()
        do {
            if case .remote = endpoint.location {
                return try await HolyHostLinkHostsAdapter.monitor(endpoint: endpoint, owner: owner)
            }
            return HolyTmuxAgentStateSnapshot(
                endpoint: endpoint,
                observedAt: observedAt,
                observations: try await read(endpoint: endpoint),
                failure: nil
            )
        } catch let failure as HolyTmuxAgentStateMonitorFailure {
            return HolyTmuxAgentStateSnapshot(
                endpoint: endpoint,
                observedAt: observedAt,
                observations: [:],
                failure: failure
            )
        } catch {
            return HolyTmuxAgentStateSnapshot(
                endpoint: endpoint,
                observedAt: observedAt,
                observations: [:],
                failure: HolyTmuxAgentStateMonitorFailure(
                    kind: .launchFailed,
                    context: "\(endpoint.hostLabel): \(error.localizedDescription)"
                )
            )
        }
    }
}

// MARK: - Command construction and grouped parsing

extension HolyTmuxAgentStateMonitor {
    struct CommandPlan: Equatable, Sendable {
        let executablePath: String
        let arguments: [String]
        let scrubLocalTmuxEnvironment: Bool
    }

    static func commandPlan(
        for endpoint: HolyTmuxAgentStateEndpoint
    ) throws -> CommandPlan {
        switch endpoint.location {
        case .local:
            // GUI applications do not inherit the user's interactive shell
            // PATH. Resolve Homebrew (and other user-installed) tmux binaries
            // through a login shell, while treating every tmux argument as
            // data rather than executable shell syntax.
            let mirror = HolyHostStateMirror.command(
                tmuxPrefix: ["tmux"] + (endpoint.socketName.map { HolyTmuxSource.arguments($0) } ?? []),
                databasePath: HolyDatabasePaths.databaseURL.path, monitor: true
            )
            let script = "unset TMUX TMUX_PANE TMUX_TMPDIR; exec \(mirror)"

            return CommandPlan(
                executablePath: "/bin/zsh",
                arguments: ["-lc", script],
                scrubLocalTmuxEnvironment: true
            )

        case .remote:
            throw HolyTmuxAgentStateMonitorFailure(kind: .invalidEndpoint,
                context: "Remote monitoring is owned by Host Link")
        }
    }

    static func parse(stdout: String, endpoint: HolyTmuxAgentStateEndpoint, observedAt: Date)
        throws -> [HolyTmuxAgentStateObservationKey: HolyTmuxAgentStateObservation] {
        try HolyAgentStateParser.parse(stdout: stdout, endpoint: endpoint, observedAt: observedAt)
    }

    private static func posixQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}

// MARK: - Bounded process execution

extension HolyTmuxAgentStateMonitor {
    enum RunOutcome {
        case completed(
            stdout: String,
            stderr: String,
            exitCode: Int32,
            outputOverflowed: Bool
        )
        case launchFailed(String)
        case timedOut
    }

    static func run(
        plan: CommandPlan,
        timeout: TimeInterval,
        inheritedEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) async -> RunOutcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: plan.executablePath)
        process.arguments = plan.arguments

        var environment = inheritedEnvironment
        if plan.scrubLocalTmuxEnvironment {
            environment.removeValue(forKey: "TMUX")
            environment.removeValue(forKey: "TMUX_PANE")
            environment.removeValue(forKey: "TMUX_TMPDIR")
        }
        process.environment = environment

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        let stdoutBuffer = HolyTmuxAgentStateOutputBuffer(limit: maximumOutputBytes)
        let stderrBuffer = HolyTmuxAgentStateOutputBuffer(limit: 64 * 1_024)
        stdout.fileHandleForReading.readabilityHandler = { handle in
            stdoutBuffer.append(handle.availableData)
        }
        stderr.fileHandleForReading.readabilityHandler = { handle in
            stderrBuffer.append(handle.availableData)
        }

        let resumeBox = HolyTmuxAgentStateRunResumeBox()
        return await withCheckedContinuation { continuation in
            resumeBox.store(continuation)

            process.terminationHandler = { finishedProcess in
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                stdoutBuffer.append(stdout.fileHandleForReading.readDataToEndOfFile())
                stderrBuffer.append(stderr.fileHandleForReading.readDataToEndOfFile())

                let stdoutSnapshot = stdoutBuffer.snapshot()
                let stderrSnapshot = stderrBuffer.snapshot()
                resumeBox.resume(returning: .completed(
                    stdout: String(bytes: stdoutSnapshot.data, encoding: .utf8) ?? "",
                    stderr: String(bytes: stderrSnapshot.data, encoding: .utf8) ?? "",
                    exitCode: finishedProcess.terminationStatus,
                    outputOverflowed: stdoutSnapshot.overflowed || stderrSnapshot.overflowed
                ))
            }

            do {
                try process.run()
            } catch {
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                resumeBox.resume(returning: .launchFailed(error.localizedDescription))
                return
            }

            Task.detached {
                try? await Task.sleep(
                    nanoseconds: UInt64(max(0.1, timeout) * 1_000_000_000)
                )
                if resumeBox.resume(returning: .timedOut), process.isRunning {
                    // Escalate like HolyRemoteAgentStateBridgeService.run: this
                    // spawns ssh every poll, and an ssh that shrugs off SIGTERM
                    // during teardown would otherwise accumulate per tick.
                    process.terminate()
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    if process.isRunning {
                        _ = Darwin.kill(process.processIdentifier, SIGKILL)
                    }
                }
            }
        }
    }
}

private final class HolyTmuxAgentStateOutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var data = Data()
    private var overflowed = false

    init(limit: Int) {
        self.limit = limit
    }

    func append(_ newData: Data) {
        guard !newData.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        let remaining = max(0, limit - data.count)
        if newData.count > remaining {
            overflowed = true
        }
        if remaining > 0 {
            data.append(newData.prefix(remaining))
        }
    }

    func snapshot() -> (data: Data, overflowed: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (data, overflowed)
    }
}

private final class HolyTmuxAgentStateRunResumeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<HolyTmuxAgentStateMonitor.RunOutcome, Never>?
    private var didResume = false

    func store(
        _ continuation: CheckedContinuation<HolyTmuxAgentStateMonitor.RunOutcome, Never>
    ) {
        lock.lock()
        if didResume {
            lock.unlock()
            continuation.resume(returning: .timedOut)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    @discardableResult
    func resume(
        returning value: HolyTmuxAgentStateMonitor.RunOutcome
    ) -> Bool {
        lock.lock()
        guard !didResume, let continuation else {
            lock.unlock()
            return false
        }
        didResume = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(returning: value)
        return true
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
