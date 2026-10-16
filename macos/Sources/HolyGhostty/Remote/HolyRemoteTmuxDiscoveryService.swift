import Dispatch
import Foundation
import OSLog

actor HolyRemoteTmuxDiscoveryService {
    static let shared = HolyRemoteTmuxDiscoveryService()
    typealias HostsProgress = @MainActor @Sendable ([HolyDiscoveredTmuxSession], HolyHostsDiscoveryProgress) async -> Void
    private static let timeoutQueue = DispatchQueue(
        label: "org.holyghostty.remote-discovery-timeout",
        qos: .userInitiated
    )

    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "org.holyghostty.app",
        category: "HolyRemoteTmuxDiscovery"
    )

    func discoverSessions(for host: HolyRemoteHostRecord) async -> [HolyDiscoveredTmuxSession] {
        do {
            return try await discoverSessionsThrowing(for: host)
        } catch {
            return []
        }
    }

    /// Census once per socket over SSH, then inspect one session per bounded
    /// process, exactly as the local sweep does. `timeout` bounds a single
    /// inspection, never the fleet: one whole-fleet process took 57 s for 93
    /// Studio sessions (2026-10-13) and timed out at every cap, so the
    /// MacBook's view of the Studio never completed after 2026-10-09.
    func discoverSessionsThrowing(
        for host: HolyRemoteHostRecord,
        timeout: TimeInterval? = nil,
        includeHiddenSessions: Bool = false
    ) async throws -> [HolyDiscoveredTmuxSession] {
        let normalizedHost = host.normalized()
        guard !normalizedHost.sshDestination.isEmpty else { return [] }

        return try await HolySSHAdmissionController.shared.withControlPermit(
            for: normalizedHost.sshDestination,
            operation: .discovery
        ) {
            try await self.discoverSessionsIncrementally(
                for: normalizedHost,
                includeHiddenSessions: includeHiddenSessions,
                usesSSH: true
            ) { socketName, sessionName in
                let script = await self.detailOrCensusScript(
                    socketName: socketName, sessionName: sessionName, includeGitMetadata: true
                )
                return await self.runRemoteDiscovery(for: normalizedHost, script: script, timeout: timeout)
            }
        }
    }

    /// Census once per socket, then inspect one session per bounded process.
    /// `timeout` bounds a single inspection, not the total size of the fleet.
    func discoverLocalSessionsThrowing(
        hostID: UUID,
        hostLabel: String,
        tmuxSocketName: String? = nil,
        timeout: TimeInterval? = nil,
        includeHiddenSessions: Bool = false
    ) async throws -> [HolyDiscoveredTmuxSession] {
        let localHost = HolyRemoteHostRecord(
            id: hostID,
            label: hostLabel,
            sshDestination: "localhost",
            tmuxSocketName: tmuxSocketName
        )

        return try await discoverSessionsIncrementally(
            for: localHost,
            includeHiddenSessions: includeHiddenSessions,
            usesSSH: false
        ) { socketName, sessionName in
            let script = await self.detailOrCensusScript(
                socketName: socketName, sessionName: sessionName, includeGitMetadata: false
            )
            return await self.runLocalDiscovery(script: script, timeout: timeout)
        }
    }

    /// The census (`sessionName == nil`) is one identity query per socket; a
    /// detail is the full classifier for exactly one session.
    private func detailOrCensusScript(
        socketName: String?,
        sessionName: String?,
        includeGitMetadata: Bool
    ) -> String {
        sessionName.map {
            remoteDiscoveryScript(socketName: socketName, includeGitMetadata: includeGitMetadata, sessionName: $0)
        } ?? identityDiscoveryScript(socketName: socketName)
    }

    private func discoverSessionsIncrementally(
        for host: HolyRemoteHostRecord,
        includeHiddenSessions: Bool,
        usesSSH: Bool,
        using runDiscovery: @escaping @Sendable (String?, String?) async -> HolyProcessRunOutcome
    ) async throws -> [HolyDiscoveredTmuxSession] {
        var discovered: [HolyDiscoveredTmuxSession] = []
        for target in probeTargets(for: host) {
            try Task.checkCancellation()
            let census = try commandResult(from: await runDiscovery(target.socketName, nil))
            guard census.exitCode == 0 else {
                throw friendlyDiscoveryError(for: host, result: census, usesSSH: usesSSH)
            }
            let inventory = try parseHostsSessions(output: census.stdout, host: host, socketName: target.socketName)
            try await inspectInventory(
                inventory, host: host, usesSSH: usesSSH, socketName: target.socketName, using: runDiscovery
            ) { session in
                if includeHiddenSessions || !session.shouldHideFromDiscovery {
                    discovered.append(session)
                }
            }
        }
        try Task.checkCancellation()
        return sortedSessions(discovered)
    }

    /// Inspects every inventoried session in its own bounded process, at most
    /// `discoveryInspectionWidthPerHost` at a time, and fails the sweep closed
    /// on the first inspection that fails. Converge uses a successful result
    /// as authority to archive absent rows: a vanished or misidentified detail
    /// is an incomplete sweep, never evidence that the socket is empty.
    private func inspectInventory(
        _ inventory: [HolyDiscoveredTmuxSession],
        host: HolyRemoteHostRecord,
        usesSSH: Bool,
        socketName: String?,
        using runDiscovery: @escaping @Sendable (String?, String?) async -> HolyProcessRunOutcome,
        onInspected: (HolyDiscoveredTmuxSession) async throws -> Void
    ) async throws {
        let width = HolySSHAdmissionLimits.production.normalized.discoveryInspectionWidthPerHost
        try await withThrowingTaskGroup(of: (HolyDiscoveredTmuxSession, HolyProcessRunOutcome).self) { group in
            var nextIndex = 0
            func inspectNext() {
                guard nextIndex < inventory.count else { return }
                let expected = inventory[nextIndex]
                nextIndex += 1
                group.addTask {
                    (expected, await runDiscovery(socketName, expected.sessionName))
                }
            }
            while nextIndex < inventory.count, nextIndex < width {
                inspectNext()
            }
            while let (expected, outcome) = try await group.next() {
                try Task.checkCancellation()
                let detail = try commandResult(from: outcome)
                guard detail.exitCode == 0 else {
                    throw friendlyDiscoveryError(for: host, result: detail, usesSSH: usesSSH)
                }
                let sessions = try parseHostsSessions(output: detail.stdout, host: host, socketName: socketName)
                guard sessions.count == 1, let session = sessions.first, session.id == expected.id else {
                    throw HolyTmuxDiscoveryExecutionError.incomplete(
                        "Session \(expected.sessionName) changed during inspection. Sync again to reconcile the inventory."
                    )
                }
                try await onInspected(session)
                inspectNext()
            }
        }
    }

    /// Hosts inventories every session before attempting expensive runtime and
    /// git inspection. `timeout` bounds waiting for SSH admission and each
    /// single-session inspection, never the fleet: a fleet-wide cap is a cap
    /// on how many sessions Holy may know about (96 Studio sessions needed
    /// 57 s under one process, 2026-10-13). A detail failure leaves the
    /// already-published inventory visible.
    func discoverHostsSessions(
        for host: HolyRemoteHostRecord,
        usesSSH: Bool,
        timeout: TimeInterval = 30,
        onProgress: @escaping HostsProgress
    ) async throws -> [HolyDiscoveredTmuxSession] {
        let host = host.normalized()
        let discover: @Sendable () async throws -> [HolyDiscoveredTmuxSession] = {
            try await self.discoverHostsInventory(for: host, usesSSH: usesSSH, onProgress: onProgress) { socket, sessionName in
                let script = await self.detailOrCensusScript(
                    socketName: socket, sessionName: sessionName, includeGitMetadata: usesSSH
                )
                if usesSSH {
                    return await self.runRemoteDiscovery(for: host, script: script, timeout: timeout)
                }
                return await self.runLocalDiscovery(script: script, timeout: timeout)
            }
        }
        guard usesSSH else { return try await discover() }

        let lease = try await admittedControlLease(for: host, operation: .discovery, within: timeout)
        do {
            let sessions = try await discover()
            await HolySSHAdmissionController.shared.release(lease)
            return sessions
        } catch {
            await HolySSHAdmissionController.shared.release(lease)
            throw error
        }
    }

    /// Waits for a control permit at most `timeout` seconds. Queued admission
    /// obeys the caller's deadline without ever launching a process, and a
    /// permit that arrives after the deadline is released, never leaked.
    private func admittedControlLease(
        for host: HolyRemoteHostRecord,
        operation: HolySSHControlOperation,
        within timeout: TimeInterval
    ) async throws -> HolySSHAdmissionLease {
        try await withThrowingTaskGroup(of: HolySSHAdmissionLease?.self) { group in
            group.addTask {
                let lease = try await HolySSHAdmissionController.shared.acquireControl(
                    for: host.sshDestination,
                    operation: operation
                )
                if Task.isCancelled {
                    await HolySSHAdmissionController.shared.release(lease)
                    return nil
                }
                return lease
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw HolyTmuxDiscoveryExecutionError.timedOut(context: host.displayTitle, seconds: timeout)
            }
            defer { group.cancelAll() }
            guard let lease = try await group.next() ?? nil else {
                throw HolyTmuxDiscoveryExecutionError.timedOut(context: host.displayTitle, seconds: timeout)
            }
            return lease
        }
    }

    private func discoverHostsInventory(
        for host: HolyRemoteHostRecord,
        usesSSH: Bool,
        onProgress: HostsProgress,
        using runDiscovery: @escaping @Sendable (String?, String?) async -> HolyProcessRunOutcome
    ) async throws -> [HolyDiscoveredTmuxSession] {
        let targets = probeTargets(for: host)
        var progress = HolyHostsDiscoveryProgress(socketCount: targets.count)
        var inventory: [String: HolyDiscoveredTmuxSession] = [:]
        await onProgress([], progress)

        // Membership comes from the cheap census, never from the classifier.
        for target in targets {
            try Task.checkCancellation()
            let result = try commandResult(from: await runDiscovery(target.socketName, nil))
            try Task.checkCancellation()
            guard result.exitCode == 0 else {
                throw friendlyDiscoveryError(for: host, result: result, usesSSH: usesSSH)
            }
            let sessions = try parseHostsSessions(output: result.stdout, host: host, socketName: target.socketName)
            for session in sessions { inventory[session.id] = session }
            progress.inspectedSocketCount += 1
            await onProgress(sortedSessions(Array(inventory.values)), progress)
        }

        // Details: one bounded process per inventoried session, published as
        // each lands, so the fleet never has to fit inside one deadline.
        for target in targets {
            let expected = sortedSessions(inventory.values.filter { $0.tmuxSocketName == target.socketName })
            if expected.isEmpty { continue }
            try await inspectInventory(
                expected, host: host, usesSSH: usesSSH, socketName: target.socketName, using: runDiscovery
            ) { session in
                inventory[session.id] = session
                await onProgress(self.sortedSessions(Array(inventory.values)), progress)
            }
        }
        return sortedSessions(Array(inventory.values))
    }

    private func parseHostsSessions(
        output: String,
        host: HolyRemoteHostRecord,
        socketName: String?
    ) throws -> [HolyDiscoveredTmuxSession] {
        let lines = output.split(whereSeparator: \.isNewline)
        guard lines.allSatisfy({ line in
            let fields = line.split(separator: "\u{1F}", omittingEmptySubsequences: false)
            return fields.count >= 10 && !fields[0].isEmpty
        }) else {
            throw HolyTmuxDiscoveryExecutionError.incomplete("Tmux returned a malformed session row.")
        }
        return parseSessions(
            output: output,
            host: host,
            tmuxSocketName: socketName,
            discoveredAt: .now,
            includeHiddenSessions: true
        )
    }

    /// Returns only the stable identity fields required to authorize a
    /// lifecycle operation. Unlike the full Hosts/converge discovery, this is
    /// one `tmux list-sessions` call per socket: it never walks pane process
    /// trees or reads git state, so a busy server cannot make a kill preflight
    /// scale linearly with every session's descendants.
    func discoverIdentitySessionsThrowing(
        for host: HolyRemoteHostRecord,
        timeout: TimeInterval,
        includeHiddenSessions: Bool = true
    ) async throws -> [HolyDiscoveredTmuxSession] {
        let normalizedHost = host.normalized()
        guard !normalizedHost.sshDestination.isEmpty else { return [] }

        return try await HolySSHAdmissionController.shared.withControlPermit(
            for: normalizedHost.sshDestination,
            operation: .lifecycleDiscovery
        ) {
            try await self.discoverSessionsThrowing(
                for: normalizedHost,
                includeHiddenSessions: includeHiddenSessions,
                usesSSH: true
            ) { host, socketName in
                let script = await self.identityDiscoveryScript(socketName: socketName)
                return await self.runRemoteDiscovery(
                    for: host,
                    script: script,
                    timeout: timeout,
                    controlOperation: .lifecycleDiscovery
                )
            }
        }
    }

    func discoverLocalIdentitySessionsThrowing(
        hostID: UUID,
        hostLabel: String,
        tmuxSocketName: String? = nil,
        timeout: TimeInterval,
        includeHiddenSessions: Bool = true
    ) async throws -> [HolyDiscoveredTmuxSession] {
        let localHost = HolyRemoteHostRecord(
            id: hostID,
            label: hostLabel,
            sshDestination: "localhost",
            tmuxSocketName: tmuxSocketName
        )

        return try await discoverSessionsThrowing(
            for: localHost,
            includeHiddenSessions: includeHiddenSessions,
            usesSSH: false
        ) { _, socketName in
            let script = self.identityDiscoveryScript(socketName: socketName)
            return await self.runLocalDiscovery(script: script, timeout: timeout)
        }
    }

    private func discoverSessionsThrowing(
        for normalizedHost: HolyRemoteHostRecord,
        includeHiddenSessions: Bool,
        usesSSH: Bool,
        using runDiscovery: (HolyRemoteHostRecord, String?) async -> HolyProcessRunOutcome
    ) async throws -> [HolyDiscoveredTmuxSession] {
        var discoveredSessions: [HolyDiscoveredTmuxSession] = []
        var discoveredSessionIDs: Set<String> = []

        for probeTarget in probeTargets(for: normalizedHost) {
            let result = try commandResult(
                from: await runDiscovery(normalizedHost, probeTarget.socketName)
            )

            guard result.exitCode == 0 else {
                throw friendlyDiscoveryError(
                    for: normalizedHost,
                    result: result,
                    usesSSH: usesSSH
                )
            }

            if !result.stderr.holyTrimmed.isEmpty {
                logger.notice(
                    "Remote discovery stderr for \(normalizedHost.sshDestination, privacy: .public): \(result.stderr, privacy: .public)"
                )
            }

            let sessions = parseSessions(
                output: result.stdout,
                host: normalizedHost,
                tmuxSocketName: probeTarget.socketName,
                discoveredAt: .now,
                includeHiddenSessions: includeHiddenSessions
            )

            if probeTarget.isExplicit {
                return sessions
            }

            for session in sessions where !discoveredSessionIDs.contains(session.id) {
                discoveredSessions.append(session)
                discoveredSessionIDs.insert(session.id)
            }
        }

        return sortedSessions(discoveredSessions)
    }

    private func runRemoteDiscovery(
        for host: HolyRemoteHostRecord,
        script: String,
        timeout: TimeInterval?,
        controlOperation: HolySSHControlOperation = .discovery
    ) async -> HolyProcessRunOutcome {
        let quotedScript = posixQuote(script)
        guard let command = try? HolySSHTransportManager.shared.command(
            destination: host.sshDestination,
            purpose: .control,
            controlOperation: controlOperation,
            options: [
                "-o", "BatchMode=yes",
                "-o", "ConnectTimeout=5",
                "-o", "ServerAliveInterval=5",
                "-o", "ServerAliveCountMax=1",
            ],
            remoteCommand: ["zsh -lc \(quotedScript)"]
        ) else {
            return .launchFailed(
                context: host.sshDestination,
                description: HolySSHTransportError.invalidDestination.localizedDescription
            )
        }
        return await run(context: host.sshDestination, timeout: timeout) {
            let process = Process()
            process.executableURL = command.executableURL
            process.arguments = command.arguments
            return process
        }
    }

    private func runLocalDiscovery(
        script: String,
        timeout: TimeInterval?
    ) async -> HolyProcessRunOutcome {
        await run(context: "local tmux", timeout: timeout) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", script]

            // Scrub the inherited tmux context. If Holy was launched from a
            // shell running inside tmux, $TMUX makes a default-socket probe
            // (no -L) resolve to that server instead of the real default
            // socket — listing the same sessions twice in discovery. The
            // probe must always mean the socket it names.
            var environment = ProcessInfo.processInfo.environment
            environment.removeValue(forKey: "TMUX")
            environment.removeValue(forKey: "TMUX_PANE")
            environment.removeValue(forKey: "TMUX_TMPDIR")
            process.environment = environment
            return process
        }
    }

    /// Runs a discovery process, retrying once when the helper cannot be
    /// spawned at all. Discovery scripts are read-only, so a rerun is free of
    /// side effects; a transient spawn failure (EAGAIN under process-table
    /// pressure) heals in one beat instead of failing the whole inspection.
    private func run(
        context: String,
        timeout: TimeInterval?,
        makeProcess: () -> Process
    ) async -> HolyProcessRunOutcome {
        let firstAttempt = await runOnce(process: makeProcess(), context: context, timeout: timeout)
        guard case .launchFailed = firstAttempt else { return firstAttempt }

        try? await Task.sleep(nanoseconds: 300_000_000)
        return await runOnce(process: makeProcess(), context: context, timeout: timeout)
    }

    /// Runs a discovery process asynchronously. The blocking `waitUntilExit()`
    /// is gone: termination is bridged into async/await via the process
    /// termination handler, so N concurrent sweep children never pin N executor
    /// threads. When `timeout` is set, a process that outlives the cap is
    /// terminated and reported as a typed timeout - the async result is bounded
    /// regardless of whether the process honors SIGTERM, so the converge sweep
    /// can never wedge on a runaway child.
    private func runOnce(
        process: Process,
        context: String,
        timeout: TimeInterval?
    ) async -> HolyProcessRunOutcome {
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        let resumeBox = HolyProcessRunResumeBox()
        let capture = HolyDiscoveryProcessCapture(resumeBox: resumeBox)

        return await withCheckedContinuation { (continuation: CheckedContinuation<HolyProcessRunOutcome, Never>) in
            resumeBox.store(continuation)

            process.terminationHandler = { finishedProcess in
                capture.exited(finishedProcess.terminationStatus)
            }

            do {
                try process.run()
            } catch {
                // Preserve the full error identity (domain, code, errno). A
                // bare localizedDescription renders unmapped Foundation codes
                // as an opaque "(Cocoa error NNNN.)" and destroys the only
                // evidence of which spawn layer failed.
                let detail = holyDetailedProcessLaunchErrorDescription(error)
                logger.error("Failed to run tmux discovery for \(context, privacy: .public): \(detail, privacy: .public)")
                resumeBox.resume(returning: .launchFailed(
                    context: context,
                    description: detail
                ))
                return
            }

            // Drain both pipes while the child runs. Waiting for termination
            // before reading can deadlock a fleet census (or one large note)
            // against pipe capacity, incorrectly reporting a healthy tmux
            // server as timed out. EOF and exit must all arrive before success.
            DispatchQueue.global(qos: .userInitiated).async {
                capture.read(stdout.fileHandleForReading.readDataToEndOfFile(), isStdout: true)
            }
            DispatchQueue.global(qos: .userInitiated).async {
                capture.read(stderr.fileHandleForReading.readDataToEndOfFile(), isStdout: false)
            }

            guard let timeout else { return }

            // Hard wall-clock cap. A wedged login profile, a hung ssh, or a
            // stalled tmux server is SIGTERM'd and reported as a timeout so the
            // sweep stays bounded. Resume first so the termination handler can
            // never misreport our SIGTERM as a normal command failure.
            Self.timeoutQueue.asyncAfter(deadline: .now() + timeout) {
                resumeBox.resume(returning: .timedOut(
                    context: context,
                    seconds: timeout
                ))
                if process.isRunning {
                    process.terminate()
                }
            }
        }
    }

    private func commandResult(from outcome: HolyProcessRunOutcome) throws -> HolyRemoteCommandResult {
        switch outcome {
        case let .completed(result):
            return result
        case let .launchFailed(context, description):
            throw HolyTmuxDiscoveryExecutionError.launchFailed(
                context: context,
                description: description
            )
        case let .timedOut(context, seconds):
            logger.error(
                "Tmux discovery for \(context, privacy: .public) timed out after \(seconds, privacy: .public) seconds"
            )
            throw HolyTmuxDiscoveryExecutionError.timedOut(
                context: context,
                seconds: seconds
            )
        }
    }

    private func parseSessions(
        output: String,
        host: HolyRemoteHostRecord,
        tmuxSocketName: String?,
        discoveredAt: Date,
        includeHiddenSessions: Bool
    ) -> [HolyDiscoveredTmuxSession] {
        output
            .split(whereSeparator: \.isNewline)
            .compactMap { line -> HolyDiscoveredTmuxSession? in
                let fields = line
                    .split(separator: "\u{1F}", omittingEmptySubsequences: false)
                    .map(String.init)

                guard fields.count >= 10 else { return nil }

                let session = HolyDiscoveredTmuxSession(
                    hostID: host.id,
                    hostLabel: host.displayTitle,
                    hostDestination: host.sshDestination,
                    tmuxSocketName: tmuxSocketName?.holyTrimmed.nilIfEmpty,
                    sessionName: fields[0],
                    title: fields[3].holyTrimmed.nilIfEmpty,
                    runtimeRawValue: fields[4].holyTrimmed.nilIfEmpty,
                    objective: fields[5].holyTrimmed.nilIfEmpty,
                    workingDirectory: fields[6].holyTrimmed.nilIfEmpty,
                    bootstrapCommand: fields[7].holyTrimmed.nilIfEmpty,
                    taskTitle: fields[8].holyTrimmed.nilIfEmpty,
                    taskSource: fields[9].holyTrimmed.nilIfEmpty,
                    gitSummary: Self.makeGitSummary(from: fields),
                    synchronizedMetadata: Self.makeSynchronizedMetadata(from: fields),
                    hasHolySessionOptions: fields.count > 23 && fields[23] == "1",
                    attachedClientCount: Int(fields[1]) ?? 0,
                    windowCount: Int(fields[2]) ?? 0,
                    discoveredAt: discoveredAt
                )

                guard includeHiddenSessions || !session.shouldHideFromDiscovery else { return nil }
                return session
            }
            .sorted(by: sessionSortOrder)
    }

    private func sortedSessions(_ sessions: [HolyDiscoveredTmuxSession]) -> [HolyDiscoveredTmuxSession] {
        sessions.sorted(by: sessionSortOrder)
    }

    private func sessionSortOrder(_ lhs: HolyDiscoveredTmuxSession, _ rhs: HolyDiscoveredTmuxSession) -> Bool {
        if lhs.connectionRuntime != rhs.connectionRuntime {
            return Self.runtimeSortRank(lhs.connectionRuntime) < Self.runtimeSortRank(rhs.connectionRuntime)
        }

        let titleComparison = lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle)
        if titleComparison != .orderedSame {
            return titleComparison == .orderedAscending
        }

        if lhs.isHolyManaged != rhs.isHolyManaged {
            return lhs.isHolyManaged && !rhs.isHolyManaged
        }

        return lhs.sessionName.localizedCaseInsensitiveCompare(rhs.sessionName) == .orderedAscending
    }

    private static func runtimeSortRank(_ runtime: HolySessionRuntime) -> Int {
        switch runtime {
        case .claude:
            return 0
        case .codex:
            return 1
        case .opencode:
            return 2
        case .shell:
            return 3
        }
    }

    private func remoteDiscoveryScript(
        socketName: String?,
        includeGitMetadata: Bool,
        sessionName: String? = nil
    ) -> String {
        let socketBinding = socketName?.holyTrimmed.nilIfEmpty.map(posixQuote) ?? "''"
        let includeGitMetadataFlag = includeGitMetadata ? "1" : "0"
        let sessionBinding = sessionName.map(posixQuote) ?? "''"

        return """
        setopt pipefail
        unset TMUX TMUX_PANE
        socket_name=\(socketBinding)
        requested_session=\(sessionBinding)
        include_git_metadata=\(includeGitMetadataFlag)
        sep=$'\\x1f'
        tmux_cmd=(tmux)
        if [[ -n "$socket_name" ]]; then
          tmux_cmd+=(-L "$socket_name")
        fi

        sanitize() {
          local value="$1"
          value=${value//$'\\n'/ }
          value=${value//$'\\r'/ }
          value=${value//$'\\x1f'/ }
          printf '%s' "$value"
        }

        trimmed_value() {
          local value="$1"
          value="${value#"${value%%[![:space:]]*}"}"
          value="${value%"${value##*[![:space:]]}"}"
          printf '%s' "$value"
        }

        option_value() {
          local session_name="$1"
          local option_name="$2"
          "${tmux_cmd[@]}" show-options -qv -t "$session_name" "$option_name" 2>/dev/null || true
        }

        pane_value() {
          local session_name="$1"
          local format="$2"
          "${tmux_cmd[@]}" display-message -p -t "$session_name" "$format" 2>/dev/null || true
        }

        project_candidate() {
          local value lowered
          value=$(trimmed_value "$1")
          [[ -z "$value" ]] && return 1
          [[ "$value" == */* ]] && return 1
          live_agent_status_title "$value" && return 1

          lowered="${value:l}"
          [[ "$lowered" =~ '^[0-9]+$' ]] && return 1
          [[ "$lowered" == *"claude code"* ]] && return 1
          [[ "$lowered" == *"codex cli"* ]] && return 1

          case "$lowered" in
            zsh|bash|sh|fish|tmux|"[tmux]"|node|python|python[0-9]*|*.exe|*.local|localhost|holy-*|ai|coding|custom-coding|custom_coding|projects|repos|repositories|workspace|workspaces)
              return 1
              ;;
          esac

          printf '%s' "$value"
        }

        live_agent_status_title() {
          local value first
          value=$(trimmed_value "$1")
          [[ -z "$value" ]] && return 1

          first="${value[1,1]}"
          case "$first" in
            ✱|✳|✻|✽|✢|⏺|●|○|◐|◓|◑|◒|•|·|⠂|⠄|⠆|⠇|⠋|⠐|⠴|⠼|⠿)
              return 0
              ;;
          esac

          return 1
        }

        generic_directory_name() {
          local value lowered
          value=$(trimmed_value "$1")
          lowered="${value:l}"
          case "$lowered" in
            custom-coding|custom_coding|projects|repos|repositories|workspace|workspaces)
              return 0
              ;;
          esac
          return 1
        }

        generated_holy_title() {
          local value lowered
          value=$(trimmed_value "$1")
          [[ -z "$value" ]] && return 0
          lowered="${value:l}"
          [[ "$lowered" == "shell" ]] && return 0
          [[ "$lowered" =~ '^shell[[:space:]]+[0-9]+$' ]] && return 0
          [[ "$lowered" == "claude" || "$lowered" == "codex" || "$lowered" == "opencode" ]] && return 0
          [[ "$lowered" == "local" || "$lowered" == "mac" || "$lowered" == "local mac" || "$lowered" == "this mac" || "$lowered" == "localhost" ]] && return 0
          return 1
        }

        inferred_runtime() {
          local configured lowered candidate
          configured=$(trimmed_value "$1")
          shift

          if [[ -n "$configured" && "$configured" != "shell" ]]; then
            printf '%s' "$configured"
            return
          fi

          for candidate in "$@"; do
            lowered="$(trimmed_value "$candidate")"
            lowered="${lowered:l}"
            [[ -z "$lowered" ]] && continue

            if [[ "$lowered" == *"opencode"* || "$lowered" == *"open code"* ]]; then
              printf '%s' "opencode"
              return
            fi

            if [[ "$lowered" == *"codex"* || "$lowered" == *"openai codex"* ]]; then
              printf '%s' "codex"
              return
            fi

            if [[ "$lowered" == *"claude"* ]]; then
              printf '%s' "claude"
              return
            fi
          done

          printf '%s' "$configured"
        }

        process_tree_commands() {
          local root_pid="$1"
          local -a frontier next_frontier children
          local pid child command depth

          [[ -z "$root_pid" ]] && return 0
          frontier=("$root_pid")

          for depth in 1 2 3 4; do
            next_frontier=()

            for pid in "${frontier[@]}"; do
              children=($(pgrep -P "$pid" 2>/dev/null || true))
              for child in "${children[@]}"; do
                command=$(ps -p "$child" -o command= 2>/dev/null | head -n 1)
                command=$(trimmed_value "$command")
                [[ -n "$command" ]] && printf '%s\n' "$command"
                next_frontier+=("$child")
              done
            done

            (( ${#next_frontier[@]} == 0 )) && break
            frontier=("${next_frontier[@]}")
          done
        }

        # A pane title or window name is screen text, not a path. It may only
        # narrow a generic pane directory (custom-coding, projects, ...) to a
        # child that already exists on this host; otherwise the pane's real
        # path stands. This script runs on the host itself (locally, or over
        # the managed SSH control lane), so `-d` is the host's own answer.
        path_component_candidate() {
          local value
          value=$(project_candidate "$1") || return 1
          # Status lines carry spinner/status glyphs and "|" separators. An
          # ASCII allowlist rejects them in any locale, including C over SSH.
          [[ "$value" == *[^A-Za-z0-9._+\\ -]* ]] && return 1
          [[ "$value" == .* ]] && return 1
          printf '%s' "$value"
        }

        inferred_working_directory() {
          local working_directory directory_name candidate raw_candidate base_directory
          working_directory=$(trimmed_value "$1")
          shift

          directory_name="${working_directory:t}"
          if ! generic_directory_name "$directory_name"; then
            printf '%s' "$working_directory"
            return
          fi

          base_directory="${working_directory%/}"
          [[ -z "$base_directory" ]] && base_directory="$working_directory"
          for raw_candidate in "$@"; do
            candidate=$(path_component_candidate "$raw_candidate") || continue
            if [[ -d "$base_directory/$candidate" ]]; then
              printf '%s/%s' "$base_directory" "$candidate"
              return
            fi
          done

          printf '%s' "$working_directory"
        }

        repository_name_for_directory() {
          local working_directory repository_root
          working_directory=$(trimmed_value "$1")
          [[ -z "$working_directory" ]] && return 1

          repository_root=$(git -C "$working_directory" rev-parse --show-toplevel 2>/dev/null) || return 1
          repository_root=$(trimmed_value "$repository_root")
          [[ -z "$repository_root" ]] && return 1

          printf '%s' "${repository_root:t}"
        }

        fallback_session_title() {
          local working_directory candidate raw_candidate directory_name repository_name
          local session_name="$2"
          local pane_title="$3"
          local window_name="$4"

          working_directory=$(trimmed_value "$1")

          if repository_name=$(repository_name_for_directory "$working_directory"); then
            printf '%s' "$repository_name"
            return
          fi

          directory_name="${working_directory:t}"
          if candidate=$(project_candidate "$directory_name"); then
            printf '%s' "$candidate"
            return
          fi

          if candidate=$(project_candidate "$session_name"); then
            printf '%s' "$candidate"
            return
          fi

          # Intentionally NOT falling back to pane_title / window_name: those
          # reflect the live foreground command or an agent's per-task status
          # line (e.g. "✱ Verify auto-commit"), which would churn and pollute
          # the persistent session name. A session with no stable identity is
          # left untitled rather than named after transient screen content.
          return 1
        }

        git_metadata() {
          local working_directory="$1"
          if [[ "$include_git_metadata" != "1" || -z "$working_directory" ]]; then
            printf '%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s' \
              "" "$sep" \
              "" "$sep" \
              0 "$sep" \
              0 "$sep" \
              0 "$sep" \
              0 "$sep" \
              0 "$sep" \
              0 "$sep" \
              0
            return
          fi

          local repository_root branch upstream_counts ahead_count behind_count status_output staged_count unstaged_count untracked_count conflicted_count detached_flag

          repository_root=$(git -C "$working_directory" rev-parse --show-toplevel 2>/dev/null) || {
            printf '%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s' \
              "" "$sep" \
              "" "$sep" \
              0 "$sep" \
              0 "$sep" \
              0 "$sep" \
              0 "$sep" \
              0 "$sep" \
              0 "$sep" \
              0
            return
          }

          branch=$(git -C "$working_directory" symbolic-ref --short -q HEAD 2>/dev/null || true)
          detached_flag=0
          if [[ -z "$branch" ]]; then
            detached_flag=1
          fi

          upstream_counts=$(git -C "$working_directory" rev-list --left-right --count @{upstream}...HEAD 2>/dev/null || true)
          behind_count=$(awk '{print $1}' <<<"$upstream_counts")
          ahead_count=$(awk '{print $2}' <<<"$upstream_counts")
          behind_count=${behind_count:-0}
          ahead_count=${ahead_count:-0}

          staged_count=0
          unstaged_count=0
          untracked_count=0
          conflicted_count=0

          status_output=$(git -C "$working_directory" status --porcelain=v1 --untracked-files=all 2>/dev/null || true)
          while IFS= read -r status_line; do
            [[ -z "$status_line" ]] && continue

            if [[ "$status_line" == '?? '* ]]; then
              ((untracked_count++))
              continue
            fi

            local staged_status="${status_line[1,1]}"
            local unstaged_status="${status_line[2,2]}"

            if [[ "$staged_status" == U || "$staged_status" == A || "$staged_status" == D || "$unstaged_status" == U || "$unstaged_status" == A || "$unstaged_status" == D ]]; then
              ((conflicted_count++))
              continue
            fi

            if [[ "$staged_status" != ' ' ]]; then
              ((staged_count++))
            fi

            if [[ "$unstaged_status" != ' ' ]]; then
              ((unstaged_count++))
            fi
          done <<<"$status_output"

          printf '%s%s%s%s%s%s%s%s%s' \
            "$(sanitize "$repository_root")" "$sep" \
            "$(sanitize "$branch")" "$sep" \
            "$(sanitize "$detached_flag")" "$sep" \
            "$(sanitize "$ahead_count")" "$sep" \
            "$(sanitize "$behind_count")" "$sep" \
            "$(sanitize "$staged_count")" "$sep" \
            "$(sanitize "$unstaged_count")" "$sep" \
            "$(sanitize "$untracked_count")" "$sep" \
            "$(sanitize "$conflicted_count")"
        }

        inventory=$("${tmux_cmd[@]}" list-sessions -F $'#{session_name}\\t#{session_attached}\\t#{session_windows}' 2>&1)
        inventory_status=$?
        if (( inventory_status != 0 )); then
          lowered="${inventory:l}"
          if [[ "$lowered" == *"no server running"* || "$lowered" == *"no such file or directory"* || "$lowered" == *"connection refused"* ]]; then
            exit 0
          fi
          printf '%s' "$inventory" >&2
          exit "$inventory_status"
        fi

        while IFS=$'\\t' read -r session_name attached windows; do
          [[ -z "$session_name" ]] && continue
          [[ -n "$requested_session" && "$session_name" != "$requested_session" ]] && continue
          title=$(option_value "$session_name" @holy_title)
          runtime=$(option_value "$session_name" @holy_runtime)
          objective=$(option_value "$session_name" @holy_objective)
          holy_session_options=0
          [[ -n "$title$runtime$objective" ]] && holy_session_options=1
          pane_title=$(pane_value "$session_name" '#{pane_title}')
          window_name=$(pane_value "$session_name" '#{window_name}')
          pane_command=$(pane_value "$session_name" '#{pane_current_command}')
          pane_pid=$(pane_value "$session_name" '#{pane_pid}')
          process_context=$(process_tree_commands "$pane_pid" | tr '\n' ' ')
          metadata_working_directory=$(option_value "$session_name" @holy_working_directory)
          [[ -n "$metadata_working_directory" ]] && holy_session_options=1
          working_directory=$(pane_value "$session_name" '#{pane_current_path}')
          if [[ -n "$working_directory" ]]; then
            working_directory=$(inferred_working_directory "$working_directory" "$pane_title" "$window_name" "$session_name")
          else
            working_directory="$metadata_working_directory"
            working_directory=$(inferred_working_directory "$working_directory" "$pane_title" "$window_name" "$session_name")
          fi
          command=$(option_value "$session_name" @holy_command)
          runtime=$(inferred_runtime "$runtime" "$pane_command" "$process_context" "$window_name" "$pane_title" "$title" "$command" "$session_name")
          if generated_holy_title "$title"; then
            title=""
          fi
          if [[ -z "$title" ]]; then
            title=$(fallback_session_title "$working_directory" "$session_name" "$pane_title" "$window_name")
          fi
          task_title=$(option_value "$session_name" @holy_task_title)
          task_source=$(option_value "$session_name" @holy_task_source)
          note_v1=$(option_value "$session_name" @holy_note_v1)
          note_updated_at_v1=$(option_value "$session_name" @holy_note_updated_at_v1)
          today_pin_v1=$(option_value "$session_name" @holy_today_pin_v1)
          today_pin_updated_at_v1=$(option_value "$session_name" @holy_today_pin_updated_at_v1)
          title_v1=$(option_value "$session_name" @holy_title_v1)
          title_updated_at_v1=$(option_value "$session_name" @holy_title_updated_at_v1)
          [[ -n "$command$task_title$task_source$note_v1$note_updated_at_v1$today_pin_v1$today_pin_updated_at_v1" ]] && holy_session_options=1
          git_fields=$(git_metadata "$working_directory")

          printf '%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s' \
            "$(sanitize "$session_name")" "$sep" \
            "$(sanitize "$attached")" "$sep" \
            "$(sanitize "$windows")" "$sep" \
            "$(sanitize "$title")" "$sep" \
            "$(sanitize "$runtime")" "$sep" \
            "$(sanitize "$objective")" "$sep" \
            "$(sanitize "$working_directory")" "$sep" \
            "$(sanitize "$command")" "$sep" \
            "$(sanitize "$task_title")" "$sep" \
            "$(sanitize "$task_source")" "$sep" \
            "$git_fields"
          printf '%s%s%s%s%s%s%s%s%s%s%s%s%s%s\\n' \
            "$sep" "$(sanitize "$note_v1")" \
            "$sep" "$(sanitize "$note_updated_at_v1")" \
            "$sep" "$(sanitize "$today_pin_v1")" \
            "$sep" "$(sanitize "$today_pin_updated_at_v1")" \
            "$sep" "$holy_session_options" \
            "$sep" "$(sanitize "$title_v1")" \
            "$sep" "$(sanitize "$title_updated_at_v1")"
        done <<<"$inventory"
        """
    }

    /// A single-query live inventory for destructive lifecycle decisions. The
    /// parser consumes the same first ten fields as rich discovery, while the
    /// working directory falls back to the live pane path for older sessions
    /// that predate `@holy_working_directory`.
    private func identityDiscoveryScript(socketName: String?) -> String {
        let socketBinding = socketName?.holyTrimmed.nilIfEmpty.map(posixQuote) ?? "''"

        return """
        setopt pipefail
        unset TMUX TMUX_PANE
        socket_name=\(socketBinding)
        sep=$'\\x1f'
        clean_format_prefix=$'#{s|[\\n\\r\\x1f]| |:'
        clean_format_suffix='}'
        tmux_cmd=(tmux)
        if [[ -n "$socket_name" ]]; then
          tmux_cmd+=(-L "$socket_name")
        fi

        # tmux options may contain literal newlines or our field separator.
        # Sanitize inside tmux's format engine so list-sessions remains the only
        # process and every session is exactly one ten-field row.
        format="${clean_format_prefix}#{session_name}${clean_format_suffix}${sep}#{session_attached}${sep}#{session_windows}${sep}"
        format+="${clean_format_prefix}#{@holy_title}${clean_format_suffix}${sep}"
        format+="${clean_format_prefix}#{@holy_runtime}${clean_format_suffix}${sep}"
        format+="${clean_format_prefix}#{@holy_objective}${clean_format_suffix}${sep}"
        format+="${clean_format_prefix}#{?#{@holy_working_directory},#{@holy_working_directory},#{pane_current_path}}${clean_format_suffix}${sep}"
        format+="${clean_format_prefix}#{@holy_command}${clean_format_suffix}${sep}"
        format+="${clean_format_prefix}#{@holy_task_title}${clean_format_suffix}${sep}"
        format+="${clean_format_prefix}#{@holy_task_source}${clean_format_suffix}"
        sessions=$("${tmux_cmd[@]}" list-sessions -F "$format" 2>&1)
        exit_status=$?
        if (( exit_status != 0 )); then
          lowered="${sessions:l}"
          if [[ "$lowered" == *"no server running"* || "$lowered" == *"no such file or directory"* || "$lowered" == *"connection refused"* ]]; then
            exit 0
          fi
          printf '%s' "$sessions" >&2
          exit "$exit_status"
        fi

        printf '%s\\n' "$sessions"
        """
    }

    private func posixQuote(_ value: String) -> String {
        if value.isEmpty {
            return "''"
        }

        let escaped = value.replacingOccurrences(of: "'", with: "'\"'\"'")
        return "'\(escaped)'"
    }

    /// The tmux socket namespaces discovery probes for a host. Converge treats
    /// exactly these namespaces as reachable on a successful sweep, so it never
    /// archives a session on a socket discovery never inspected. This is the
    /// single source of truth for probe coverage - callers must not hardcode
    /// socket names.
    nonisolated func probedSocketNames(for host: HolyRemoteHostRecord) -> [String?] {
        probeTargets(for: host.normalized()).map(\.socketName)
    }

    /// Socket namespaces probed by the local sweep. Mirrors the synthesized
    /// localhost host `discoverLocalSessionsThrowing` uses (default socket, no
    /// explicit override).
    nonisolated var localProbedSocketNames: [String?] {
        probeTargets(for: HolyRemoteHostRecord(sshDestination: "localhost")).map(\.socketName)
    }

    nonisolated private func probeTargets(for host: HolyRemoteHostRecord) -> [HolyRemoteProbeTarget] {
        if let explicitSocketName = host.tmuxSocketName?.holyTrimmed.nilIfEmpty {
            return [.init(socketName: explicitSocketName, isExplicit: true)]
        }

        return [
            .init(socketName: nil, isExplicit: false),
            .init(socketName: HolySessionTmuxSpec.defaultSocketName, isExplicit: false),
        ]
    }

    private func friendlyDiscoveryError(
        for host: HolyRemoteHostRecord,
        result: HolyRemoteCommandResult,
        usesSSH: Bool
    ) -> NSError {
        let stderr = result.stderr.holyTrimmed
        let description: String

        if usesSSH, let diagnosis = HolySSHFailureDiagnosis.diagnose(
            destination: host.sshDestination,
            exitCode: result.exitCode,
            stderr: result.stderr,
            stdout: result.stdout
        ) {
            logger.error("\(diagnosis.logMessage, privacy: .public)")
            description = diagnosis.userMessage
        } else if let stderr = stderr.nilIfEmpty {
            description = stderr
        } else {
            description = "Failed to inspect tmux sessions on \(host.displayTitle)."
        }

        return NSError(
            domain: "HolyRemoteTmuxDiscovery",
            code: Int(result.exitCode),
            userInfo: [NSLocalizedDescriptionKey: description]
        )
    }
}

private extension HolyRemoteTmuxDiscoveryService {
    static func makeSynchronizedMetadata(from fields: [String]) -> HolyTmuxSessionMetadataSnapshot {
        guard fields.count >= 23 else { return .empty }
        return HolyTmuxSessionMetadataCodec.decodeSnapshot(
            encodedNote: fields[19],
            noteUpdatedAt: fields[20],
            todayPin: fields[21],
            todayPinUpdatedAt: fields[22],
            encodedTitle: fields.count > 24 ? fields[24] : "",
            titleUpdatedAt: fields.count > 25 ? fields[25] : ""
        )
    }

    static func makeGitSummary(from fields: [String]) -> HolyRemoteGitSummary? {
        guard fields.count >= 19,
              let repositoryRoot = fields[10].holyTrimmed.nilIfEmpty else {
            return nil
        }

        let branch = fields[11].holyTrimmed
        let isDetachedHead = fields[12] == "1"
        let aheadCount = Int(fields[13]) ?? 0
        let behindCount = Int(fields[14]) ?? 0
        let stagedCount = Int(fields[15]) ?? 0
        let unstagedCount = Int(fields[16]) ?? 0
        let untrackedCount = Int(fields[17]) ?? 0
        let conflictedCount = Int(fields[18]) ?? 0

        return HolyRemoteGitSummary(
            repositoryRoot: repositoryRoot,
            branch: branch,
            isDetachedHead: isDetachedHead,
            aheadCount: aheadCount,
            behindCount: behindCount,
            stagedCount: stagedCount,
            unstagedCount: unstagedCount,
            untrackedCount: untrackedCount,
            conflictedCount: conflictedCount
        )
    }
}

private struct HolyRemoteCommandResult {
    let stdout: String
    let stderr: String
    let exitCode: Int32
}

private enum HolyProcessRunOutcome {
    case completed(HolyRemoteCommandResult)
    case launchFailed(context: String, description: String)
    case timedOut(context: String, seconds: TimeInterval)
}

private enum HolyTmuxDiscoveryExecutionError: LocalizedError {
    case launchFailed(context: String, description: String)
    case timedOut(context: String, seconds: TimeInterval)
    case incomplete(String)

    var errorDescription: String? {
        switch self {
        case let .launchFailed(context, description):
            return "Could not start tmux inspection for \(context). \(description)"
        case let .timedOut(context, seconds):
            let secondsDescription = seconds.rounded() == seconds
                ? String(Int(seconds))
                : String(format: "%.1f", seconds)
            return "Tmux inspection for \(context) timed out after \(secondsDescription) seconds. The session was left untouched."
        case let .incomplete(detail):
            return "Tmux inspection is incomplete. \(detail)"
        }
    }
}

/// Resumes a discovery continuation exactly once. The termination handler
/// (arbitrary Process queue) and the timeout task race to resolve the same
/// process run; whichever wins, the loser is a no-op. `store` always runs
/// before either resumer (synchronously at the top of the continuation body),
/// so there is no store-after-resume race to guard.
private final class HolyProcessRunResumeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<HolyProcessRunOutcome, Never>?
    private var didResume = false

    func store(_ continuation: CheckedContinuation<HolyProcessRunOutcome, Never>) {
        lock.lock()
        defer { lock.unlock() }
        self.continuation = continuation
    }

    func resume(returning value: HolyProcessRunOutcome) {
        lock.lock()
        guard !didResume, let continuation = self.continuation else {
            lock.unlock()
            return
        }
        didResume = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(returning: value)
    }
}

/// Each pipe has one reader. Exit and the two EOFs can arrive in any order;
/// joining them here avoids blocking Process's termination callback on a pipe.
private final class HolyDiscoveryProcessCapture: @unchecked Sendable {
    private let lock = NSLock()
    private let resumeBox: HolyProcessRunResumeBox
    private var stdout: Data?
    private var stderr: Data?
    private var exitCode: Int32?

    init(resumeBox: HolyProcessRunResumeBox) {
        self.resumeBox = resumeBox
    }

    func read(_ data: Data, isStdout: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if isStdout { stdout = data } else { stderr = data }
        completeIfReady()
    }

    func exited(_ status: Int32) {
        lock.lock()
        defer { lock.unlock() }
        exitCode = status
        completeIfReady()
    }

    private func completeIfReady() {
        guard let stdout, let stderr, let exitCode else { return }
        resumeBox.resume(returning: .completed(.init(
            stdout: String(bytes: stdout, encoding: .utf8) ?? "",
            stderr: String(bytes: stderr, encoding: .utf8) ?? "",
            exitCode: exitCode
        )))
    }
}

private struct HolyRemoteProbeTarget {
    let socketName: String?
    let isExplicit: Bool
}

private extension String {
    var holyTrimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

#if DEBUG
extension HolyRemoteTmuxDiscoveryService {
    enum HostsTestReply: Sendable {
        case output(String)
        case failure(Int32, String)
        case timeout
    }

    static func localDiscoveryForTesting(
        host: HolyRemoteHostRecord,
        includeHiddenSessions: Bool = true,
        using reply: @escaping @Sendable (String?, String?) async -> HostsTestReply
    ) async throws -> [HolyDiscoveredTmuxSession] {
        try await incrementalDiscoveryForTesting(
            host: host, includeHiddenSessions: includeHiddenSessions, usesSSH: false, using: reply
        )
    }

    /// The converge sweep over SSH: the same census-then-detail contract as
    /// the local sweep, one bounded process per session.
    static func remoteDiscoveryForTesting(
        host: HolyRemoteHostRecord,
        includeHiddenSessions: Bool = true,
        using reply: @escaping @Sendable (String?, String?) async -> HostsTestReply
    ) async throws -> [HolyDiscoveredTmuxSession] {
        try await incrementalDiscoveryForTesting(
            host: host, includeHiddenSessions: includeHiddenSessions, usesSSH: true, using: reply
        )
    }

    private static func incrementalDiscoveryForTesting(
        host: HolyRemoteHostRecord,
        includeHiddenSessions: Bool,
        usesSSH: Bool,
        using reply: @escaping @Sendable (String?, String?) async -> HostsTestReply
    ) async throws -> [HolyDiscoveredTmuxSession] {
        try await shared.discoverSessionsIncrementally(
            for: host,
            includeHiddenSessions: includeHiddenSessions,
            usesSSH: usesSSH
        ) { socket, session in
            outcome(for: await reply(socket, session), host: host, seconds: 5)
        }
    }

    private static func outcome(for reply: HostsTestReply?, host: HolyRemoteHostRecord, seconds: TimeInterval) -> HolyProcessRunOutcome {
        switch reply {
        case let .output(output):
            return .completed(.init(stdout: output, stderr: "", exitCode: 0))
        case let .failure(code, error):
            return .completed(.init(stdout: "", stderr: error, exitCode: code))
        case .timeout:
            return .timedOut(context: host.displayTitle, seconds: seconds)
        case nil:
            return .launchFailed(context: host.displayTitle, description: "Missing discovery fixture")
        }
    }

    static func runLargeOutputForTesting(
        byteCount: Int,
        timeoutSeconds: TimeInterval
    ) async throws -> (stdout: String, stderr: String, exitCode: Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "head -c \(byteCount) /dev/zero; head -c \(byteCount) /dev/zero >&2"]
        let result = try await shared.commandResult(from: shared.runOnce(
            process: process,
            context: "large-output-test",
            timeout: timeoutSeconds
        ))
        return (result.stdout, result.stderr, result.exitCode)
    }

    /// A per-socket detail fixture answers every session on that socket with
    /// the one row naming it; a fixture with no such row is handed back whole,
    /// so malformed and empty fixtures still exercise the incomplete paths.
    static func hostsDiscoveryForTesting(
        host: HolyRemoteHostRecord,
        inventory: [String: HostsTestReply],
        details: [String: HostsTestReply],
        onProgress: @escaping HostsProgress
    ) async throws -> [HolyDiscoveredTmuxSession] {
        try await hostsDiscoveryForTesting(host: host, inventory: inventory, onProgress: onProgress) { socket, sessionName in
            let fixture = details[socket ?? "default"]
            guard case let .output(output) = fixture else { return fixture }
            let row = output.split(whereSeparator: \.isNewline).first { line in
                line.split(separator: "\u{1F}", omittingEmptySubsequences: false).first.map(String.init) == sessionName
            }
            return .output(row.map(String.init) ?? output)
        }
    }

    static func hostsDiscoveryForTesting(
        host: HolyRemoteHostRecord,
        inventory: [String: HostsTestReply],
        onProgress: @escaping HostsProgress,
        detail: @escaping @Sendable (String?, String) async -> HostsTestReply?
    ) async throws -> [HolyDiscoveredTmuxSession] {
        try await shared.discoverHostsInventory(for: host, usesSSH: true, onProgress: onProgress) { socket, sessionName in
            let reply: HostsTestReply? = if let sessionName {
                await detail(socket, sessionName)
            } else {
                inventory[socket ?? "default"]
            }
            return outcome(for: reply, host: host, seconds: 30)
        }
    }

    /// Runs `/bin/sleep <sleepSeconds>` under the wall-clock cap and returns a
    /// user-facing error when the cap fires. Exercises the timeout end to end -
    /// no SSH, roster, or dependency-injection scaffolding required.
    static func runProcessWithTimeoutForTesting(
        sleepSeconds: Int,
        timeoutSeconds: TimeInterval
    ) async -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = [String(sleepSeconds)]
        return await runProcessErrorForTesting(process, timeoutSeconds: timeoutSeconds)
    }

    /// The shell exits immediately while its child keeps stdout/stderr open.
    /// The timeout must still resume even though `process.isRunning` is false
    /// and the termination handler is blocked draining inherited pipes.
    static func runExitedParentWithInheritedPipeForTesting(
        childSleepSeconds: Int,
        timeoutSeconds: TimeInterval
    ) async -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep \(childSleepSeconds) &"]
        return await runProcessErrorForTesting(process, timeoutSeconds: timeoutSeconds)
    }

    private static func runProcessErrorForTesting(
        _ process: Process,
        timeoutSeconds: TimeInterval
    ) async -> String? {
        let outcome = await shared.runOnce(
            process: process,
            context: "timeout-test",
            timeout: timeoutSeconds
        )
        do {
            _ = try await shared.commandResult(from: outcome)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func identityDiscoveryScriptForTesting(socketName: String?) async -> String {
        await shared.identityDiscoveryScript(socketName: socketName)
    }

    static func friendlySSHErrorForTesting(
        destination: String,
        exitCode: Int32,
        stderr: String,
        stdout: String = ""
    ) async -> String {
        let host = HolyRemoteHostRecord(
            id: UUID(),
            label: destination,
            sshDestination: destination
        )
        return await shared.friendlyDiscoveryError(
            for: host,
            result: .init(stdout: stdout, stderr: stderr, exitCode: exitCode),
            usesSSH: true
        ).localizedDescription
    }
}
#endif
