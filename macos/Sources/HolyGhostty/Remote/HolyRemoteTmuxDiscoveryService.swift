import Dispatch
import Foundation
import OSLog

actor HolyRemoteTmuxDiscoveryService {
    static let shared = HolyRemoteTmuxDiscoveryService()
    /// Preserve the existing six concurrent local inspection processes. This
    /// bounds local subprocess pressure per sweep, never the number of sessions.
    /// It no longer derives from the retired SSH control-slot reservation.
    nonisolated static let localInspectionWidth = 6
    /// The existing budget of one Hosts request: one remote inspection, or one
    /// local census or session inspection. Never a deadline for the fleet.
    nonisolated static let hostsRequestBudget: TimeInterval = 30
    /// How often a refresh may repaint rows while details are still arriving.
    /// Inspections land several times a second on a large fleet, and a row
    /// that is being read must not be redrawn under its reader at that rate.
    /// Counting progress never moves a row, and the last result of every tmux
    /// server is always published, so nothing waits on this cadence to become
    /// true: it only spaces out the looks in between.
    nonisolated static let hostsDetailPublicationInterval: Duration = .milliseconds(250)
    typealias HostsProgress = @MainActor @Sendable ([HolyDiscoveredTmuxSession], HolyHostsDiscoveryProgress) async -> Void
    private static let timeoutQueue = DispatchQueue(
        label: "org.holyghostty.remote-discovery-timeout",
        qos: .userInitiated
    )

    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "org.holyghostty.app",
        category: "HolyRemoteTmuxDiscovery"
    )
    private var knownLocalSources: [UUID: Set<String>] = [:]

    func discoverSessions(for host: HolyRemoteHostRecord) async -> [HolyDiscoveredTmuxSession] {
        do {
            return try await discoverSessionsThrowing(for: host)
        } catch {
            return []
        }
    }

    /// Core census and typed enrichment share the owned Host Link. The
    /// existing 30-second Hosts request budget bounds one inspection, never
    /// the fleet. A failed detail cannot authorize an empty/complete sweep.
    func discoverSessionsThrowing(
        for host: HolyRemoteHostRecord,
        timeout: TimeInterval? = nil,
        includeHiddenSessions: Bool = false
    ) async throws -> [HolyDiscoveredTmuxSession] {
        let normalizedHost = host.normalized()
        guard !normalizedHost.sshDestination.isEmpty else { return [] }

        let result = try await HolyHostLinkHostsAdapter.shared.discover(
            host: normalizedHost, timeout: timeout ?? Self.hostsRequestBudget, onProgress: { _, _ in })
        return try inspectedSessions(result, host: normalizedHost, includeHiddenSessions: includeHiddenSessions)
    }

    private func inspectedSessions(_ result: HolyHostLinkHostsAdapter.Discovery, host: HolyRemoteHostRecord,
                                   includeHiddenSessions: Bool) throws -> [HolyDiscoveredTmuxSession] {
        // Unknown scopes retain presentation rows, but those rows never become
        // complete metadata or absence authority.
        var sessions = HolyHostLinkHostsAdapter.sessions(result.inventory.panes.filter {
            !result.completedScopes.contains($0.identity.socket)
        }, host: host).map { session in
            var session = session
            session.isStale = true
            return session
        }
        for inspection in result.inspections {
            let socket = inspection.identity.socket == "default" && host.tmuxSocketName == nil ? nil : inspection.identity.socket
            let rows = try parseHostsSessions(output: inspection.output, host: host, socketName: socket)
            guard rows.count == 1, var detail = rows.first, detail.sessionName == inspection.name else {
                throw HolyTmuxDiscoveryExecutionError.incomplete("Session changed during inspection.")
            }
            detail.liveIdentity = inspection.identity
            sessions.append(detail)
        }
        return sortedSessions(sessions.filter { includeHiddenSessions || !$0.shouldHideFromDiscovery })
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
            includeHiddenSessions: includeHiddenSessions
        ) { socketName, sessionName in
            let script = await self.detailOrCensusScript(
                socketName: socketName, sessionName: sessionName
            )
            return await self.runLocalDiscovery(script: script, timeout: timeout)
        }
    }

    /// The census (`sessionName == nil`) is one identity query per socket; a
    /// detail is the full classifier for exactly one session.
    private func detailOrCensusScript(
        socketName: String?,
        sessionName: String?
    ) -> String {
        sessionName.map {
            localDiscoveryScript(socketName: socketName, sessionName: $0)
        } ?? identityDiscoveryScript(socketName: socketName)
    }

    private func discoverSessionsIncrementally(
        for host: HolyRemoteHostRecord,
        includeHiddenSessions: Bool,
        using runDiscovery: @escaping @Sendable (String?, String?) async -> HolyProcessRunOutcome
    ) async throws -> [HolyDiscoveredTmuxSession] {
        var discovered: [HolyDiscoveredTmuxSession] = []
        for target in probeTargets(for: host) {
            try Task.checkCancellation()
            let census = try commandResult(from: await runDiscovery(target.socketName, nil))
            guard census.exitCode == 0 else {
                throw friendlyDiscoveryError(for: host, result: census)
            }
            let inventory = try parseHostsSessions(output: census.stdout, host: host, socketName: target.socketName)
            try await inspectInventory(
                inventory, host: host, socketName: target.socketName, using: runDiscovery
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
    /// `localInspectionWidth` at a time, and fails the sweep closed
    /// on the first inspection that fails. Converge uses a successful result
    /// as authority to archive absent rows: a vanished or misidentified detail
    /// is an incomplete sweep, never evidence that the socket is empty.
    private func inspectInventory(
        _ inventory: [HolyDiscoveredTmuxSession],
        host: HolyRemoteHostRecord,
        socketName: String?,
        using runDiscovery: @escaping @Sendable (String?, String?) async -> HolyProcessRunOutcome,
        onInspected: (HolyDiscoveredTmuxSession) async throws -> Void
    ) async throws {
        let width = Self.localInspectionWidth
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
                    throw friendlyDiscoveryError(for: host, result: detail)
                }
                let sessions = try parseHostsSessions(output: detail.stdout, host: host, socketName: socketName)
                guard sessions.count == 1, var session = sessions.first, session.id == expected.id else {
                    throw HolyTmuxDiscoveryExecutionError.incomplete(
                        "Session \(expected.sessionName) changed during inspection. Sync again to reconcile the inventory."
                    )
                }
                session.serverPID = expected.serverPID
                try await onInspected(session)
                inspectNext()
            }
        }
    }

    /// Remote Hosts uses the owned read-only link and its per-read idle budget.
    /// Local Hosts retains its existing census/detail path. Neither path has a
    /// whole-fleet deadline; incomplete observations retain visible rows.
    func discoverHostsSessions(
        for host: HolyRemoteHostRecord,
        usesSSH: Bool,
        timeout: TimeInterval = HolyRemoteTmuxDiscoveryService.hostsRequestBudget,
        onProgress: @escaping HostsProgress
    ) async throws -> [HolyDiscoveredTmuxSession] {
        let host = host.normalized()
        if usesSSH {
            let result = try await HolyHostLinkHostsAdapter.shared.discover(host: host, timeout: timeout, discoversSources: true, onProgress: onProgress)
            let details = try inspectedSessions(result, host: host, includeHiddenSessions: true)
            var progress = HolyHostsDiscoveryProgress(socketCount: result.inventory.scopes.count)
            progress.inspectedSocketCount = result.completedScopes.count
            progress.checkedSocketCount = result.inventory.scopes.count
            progress.observedSocketNames = result.inventory.completeScopes
            progress.isFinished = true
            progress.scopeIssues = result.issues
            progress.lastSuccessAt = .now
            await onProgress(details, progress)
            return details
        }
        let sources = HolyTmuxSources.local(explicit: host.tmuxSocketName, known: (knownLocalSources[host.id] ?? []).union(host.knownTmuxSources))
        if host.tmuxSocketName == nil { knownLocalSources[host.id, default: []].formUnion(sources.scopes) }
        let discover: @Sendable () async throws -> [HolyDiscoveredTmuxSession] = {
            try await self.discoverHostsInventory(for: host, sources: sources, onProgress: onProgress) { socket, sessionName in
                let script = await self.detailOrCensusScript(
                    socketName: socket, sessionName: sessionName
                )
                return await self.runLocalDiscovery(script: script, timeout: timeout)
            }
        }
        return try await discover()
    }

    private func discoverHostsInventory(
        for host: HolyRemoteHostRecord,
        sources: HolyTmuxSources? = nil,
        detailPublicationInterval: Duration = HolyRemoteTmuxDiscoveryService.hostsDetailPublicationInterval,
        onProgress: HostsProgress,
        using runDiscovery: @escaping @Sendable (String?, String?) async -> HolyProcessRunOutcome
    ) async throws -> [HolyDiscoveredTmuxSession] {
        let targets = sources.map { sources in
            sources.scopes.map { HolyRemoteProbeTarget(socketName: $0 == "default" && host.tmuxSocketName == nil ? nil : $0,
                                                       isExplicit: host.tmuxSocketName != nil) }
        } ?? probeTargets(for: host)
        var progress = HolyHostsDiscoveryProgress(socketCount: targets.count)
        progress.scopeIssues = sources?.issues ?? [:]
        var inventory: [String: HolyDiscoveredTmuxSession] = [:]
        var firstFailure: Error?
        var completedScopes = Set<String>()
        await onProgress([], progress)

        // Membership comes from the cheap census, never from the classifier.
        for target in targets {
            try Task.checkCancellation()
            let scope = target.socketName ?? "default"
            do {
                let result = try commandResult(from: await runDiscovery(target.socketName, nil))
                try Task.checkCancellation()
                guard result.exitCode == 0 else {
                    throw friendlyDiscoveryError(for: host, result: result)
                }
                let sessions = try parseHostsSessions(output: result.stdout, host: host, socketName: target.socketName)
                for var session in sessions {
                    // The census says who is there. What each session is
                    // waits for its inspection below.
                    session.isMetadataComplete = false
                    inventory[session.id] = session
                }
                progress.inspectedSocketCount += 1
                progress.observedSocketNames.insert(scope)
                progress.detailCount = inventory.count
            } catch {
                try Task.checkCancellation()
                firstFailure = firstFailure ?? error
                progress.scopeIssues[scope] = error.localizedDescription
            }
            progress.checkedSocketCount += 1
            await onProgress(sortedSessions(Array(inventory.values)), progress)
        }

        // Details: one bounded process per inventoried session, so the fleet
        // never has to fit inside one deadline. Rows repaint on a cadence
        // while results land, and every tmux server's last result is published.
        let clock = ContinuousClock()
        var lastPublication = clock.now
        for target in targets {
            let scope = target.socketName ?? "default"
            guard progress.observedSocketNames.contains(scope) else { continue }
            let expected = sortedSessions(inventory.values.filter { $0.tmuxSocketName == target.socketName })
            var hasUnpublishedDetails = false
            do {
                try await inspectInventory(
                    expected, host: host, socketName: target.socketName, using: runDiscovery
                ) { session in
                    inventory[session.id] = session
                    progress.inspectedDetailCount += 1
                    hasUnpublishedDetails = true
                    guard clock.now - lastPublication >= detailPublicationInterval else { return }
                    await onProgress(self.sortedSessions(Array(inventory.values)), progress)
                    lastPublication = clock.now
                    hasUnpublishedDetails = false
                }
                completedScopes.insert(scope)
                if hasUnpublishedDetails {
                    await onProgress(sortedSessions(Array(inventory.values)), progress)
                    lastPublication = clock.now
                }
            } catch {
                try Task.checkCancellation()
                firstFailure = firstFailure ?? error
                progress.scopeIssues[scope] = error.localizedDescription
                await onProgress(sortedSessions(Array(inventory.values)), progress)
                lastPublication = clock.now
            }
        }
        progress.isFinished = true
        await onProgress(sortedSessions(Array(inventory.values)), progress)
        if completedScopes.isEmpty, let firstFailure { throw firstFailure }
        if targets.isEmpty, !progress.scopeIssues.isEmpty {
            throw HolyTmuxDiscoveryExecutionError.incomplete(HolyHostLinkHostsAdapter.describe(progress.scopeIssues))
        }
        try Task.checkCancellation()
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

        let evidence = try await HolyHostLinkHostsAdapter.shared.evidence(host: normalizedHost, timeout: timeout)
        let scopes = probedSocketNames(for: normalizedHost).map { $0 ?? "default" }
        guard !evidence.completeScopes.isDisjoint(with: scopes) else {
            throw HolyTmuxDiscoveryExecutionError.incomplete("Remote identity inventory is incomplete.")
        }
        return sortedSessions(HolyHostLinkHostsAdapter.sessions(evidence.completePanes, host: normalizedHost)
            .filter { scopes.contains($0.tmuxSocketName ?? "default") && (includeHiddenSessions || !$0.shouldHideFromDiscovery) })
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
            includeHiddenSessions: includeHiddenSessions
        ) { _, socketName in
            let script = self.identityDiscoveryScript(socketName: socketName)
            return await self.runLocalDiscovery(script: script, timeout: timeout)
        }
    }

    private func discoverSessionsThrowing(
        for normalizedHost: HolyRemoteHostRecord,
        includeHiddenSessions: Bool,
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
                    result: result
                )
            }

            if !result.stderr.holyTrimmed.isEmpty {
                logger.notice(
                    "Local discovery stderr for \(normalizedHost.displayTitle, privacy: .public): \(result.stderr, privacy: .public)"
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
                    discoveredAt: discoveredAt,
                    serverPID: fields.count == 11 ? Int32(fields[10]).flatMap { $0 > 0 ? $0 : nil } : nil
                )

                guard includeHiddenSessions || !session.shouldHideFromDiscovery else { return nil }
                return session
            }
            .holySorted(by: SessionSortKey.init, SessionSortKey.precedes)
    }

    private func sortedSessions(_ sessions: [HolyDiscoveredTmuxSession]) -> [HolyDiscoveredTmuxSession] {
        sessions.holySorted(by: SessionSortKey.init, SessionSortKey.precedes)
    }

    /// Runtime, then title, then Holy-managed first, then session name. The
    /// title is the expensive part, so each row computes it once.
    private struct SessionSortKey {
        let runtimeRank: Int
        let title: String
        let isHolyManaged: Bool
        let sessionName: String

        init(_ session: HolyDiscoveredTmuxSession) {
            runtimeRank = HolyRemoteTmuxDiscoveryService.runtimeSortRank(session.connectionRuntime)
            title = session.displayTitle
            isHolyManaged = session.isHolyManaged
            sessionName = session.sessionName
        }

        static func precedes(_ lhs: SessionSortKey, _ rhs: SessionSortKey) -> Bool {
            if lhs.runtimeRank != rhs.runtimeRank {
                return lhs.runtimeRank < rhs.runtimeRank
            }

            let titleComparison = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            if titleComparison != .orderedSame {
                return titleComparison == .orderedAscending
            }

            if lhs.isHolyManaged != rhs.isHolyManaged {
                return lhs.isHolyManaged && !rhs.isHolyManaged
            }

            return lhs.sessionName.localizedCaseInsensitiveCompare(rhs.sessionName) == .orderedAscending
        }
    }

    private static func runtimeSortRank(_ runtime: HolySessionRuntime) -> Int {
        HolySessionRuntime.rosterOrder.firstIndex(of: runtime) ?? HolySessionRuntime.rosterOrder.count
    }

    private func localDiscoveryScript(
        socketName: String?,
        sessionName: String? = nil
    ) -> String {
        do {
            let script = try HolyHostLinkLaunch.bundledProgram("holy_host_inspect", extension: "zsh")
            return ["/bin/zsh", "-c", script, "holy-session-inspect", socketName ?? "",
                    sessionName ?? "", "0"].map(posixQuote).joined(separator: " ")
        } catch {
            return "printf '%s\\n' 'Bundled session inspector is unavailable' >&2; exit 1"
        }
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
        tmux_cmd=(tmux -N)
        if [[ -n "$socket_name" ]]; then
          if [[ "$socket_name" == /* ]]; then
            tmux_cmd+=(-S "$socket_name")
          else
            tmux_cmd+=(-L "$socket_name")
          fi
        fi

        # tmux options may contain literal newlines or our field separator.
        # Sanitize inside tmux's format engine so list-sessions remains the only
        # process and every session is exactly one eleven-field row.
        format="${clean_format_prefix}#{session_name}${clean_format_suffix}${sep}#{session_attached}${sep}#{session_windows}${sep}"
        format+="${clean_format_prefix}#{@holy_title}${clean_format_suffix}${sep}"
        format+="${clean_format_prefix}#{@holy_runtime}${clean_format_suffix}${sep}"
        format+="${clean_format_prefix}#{@holy_objective}${clean_format_suffix}${sep}"
        format+="${clean_format_prefix}#{?#{@holy_working_directory},#{@holy_working_directory},#{pane_current_path}}${clean_format_suffix}${sep}"
        format+="${clean_format_prefix}#{@holy_command}${clean_format_suffix}${sep}"
        format+="${clean_format_prefix}#{@holy_task_title}${clean_format_suffix}${sep}"
        format+="${clean_format_prefix}#{@holy_task_source}${clean_format_suffix}${sep}#{pid}"
        sessions=$("${tmux_cmd[@]}" list-sessions -F "$format" 2>&1)
        exit_status=$?
        if (( exit_status != 0 )); then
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
        result: HolyRemoteCommandResult
    ) -> NSError {
        let stderr = result.stderr.holyTrimmed
        let description: String

        if let stderr = stderr.nilIfEmpty {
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
        var snapshot = HolyTmuxSessionMetadataCodec.decodeSnapshot(
            encodedNote: fields[19],
            noteUpdatedAt: fields[20],
            todayPin: fields[21],
            todayPinUpdatedAt: fields[22],
            encodedTitle: fields.count > 24 ? fields[24] : "",
            titleUpdatedAt: fields.count > 25 ? fields[25] : "",
            lead: fields.count > 28 ? fields[28] : "",
            leadUpdatedAt: fields.count > 29 ? fields[29] : "",
            parentLead: fields.count > 30 ? fields[30] : "",
            parentLeadUpdatedAt: fields.count > 31 ? fields[31] : ""
        )
        snapshot.modelLabel = fields.count > 26 ? fields[26].holyTrimmed.nilIfEmpty : nil
        snapshot.modelSource = fields.count > 27 ? fields[27].holyTrimmed.nilIfEmpty : nil
        return snapshot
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
        try await shared.discoverSessionsIncrementally(
            for: host,
            includeHiddenSessions: includeHiddenSessions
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
    static func localHostsDiscoveryForTesting(
        host: HolyRemoteHostRecord,
        inventory: [String: HostsTestReply],
        details: [String: HostsTestReply],
        sources: HolyTmuxSources? = nil,
        detailPublicationInterval: Duration = HolyRemoteTmuxDiscoveryService.hostsDetailPublicationInterval,
        onProgress: @escaping HostsProgress
    ) async throws -> [HolyDiscoveredTmuxSession] {
        try await localHostsDiscoveryForTesting(
            host: host, inventory: inventory, sources: sources, detailPublicationInterval: detailPublicationInterval, onProgress: onProgress
        ) { socket, sessionName in
            let fixture = details[socket ?? "default"]
            guard case let .output(output) = fixture else { return fixture }
            let row = output.split(whereSeparator: \.isNewline).first { line in
                line.split(separator: "\u{1F}", omittingEmptySubsequences: false).first.map(String.init) == sessionName
            }
            return .output(row.map(String.init) ?? output)
        }
    }

    static func localHostsDiscoveryForTesting(
        host: HolyRemoteHostRecord,
        inventory: [String: HostsTestReply],
        sources: HolyTmuxSources? = nil,
        detailPublicationInterval: Duration = HolyRemoteTmuxDiscoveryService.hostsDetailPublicationInterval,
        onProgress: @escaping HostsProgress,
        detail: @escaping @Sendable (String?, String) async -> HostsTestReply?
    ) async throws -> [HolyDiscoveredTmuxSession] {
        try await shared.discoverHostsInventory(
            for: host, sources: sources, detailPublicationInterval: detailPublicationInterval, onProgress: onProgress
        ) { socket, sessionName in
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

}
#endif
