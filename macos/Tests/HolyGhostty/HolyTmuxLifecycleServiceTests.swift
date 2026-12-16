import Foundation
import Testing
@testable import Ghostty

private let tmuxAvailableForLifecycleServiceTests: Bool = {
    runLifecycleTestShell("command -v tmux >/dev/null 2>&1") == 0
}()

@discardableResult
private func runLifecycleTestShell(_ script: String) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    process.arguments = ["-lc", script]
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    process.environment = HolyTmuxLifecycleService.scrubbedTmuxEnvironment(
        ProcessInfo.processInfo.environment
    )
    do {
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    } catch {
        return -1
    }
}

/// A disposable tmux server namespace for destructive lifecycle tests. Every
/// test runs on its own isolated `-L` socket so nothing here can ever touch
/// the default server or the managed `holy` server.
private struct IsolatedTmuxServer {
    let socketName: String

    init() {
        let suffix = UUID().uuidString
            .replacingOccurrences(of: "-", with: "")
            .prefix(10)
            .lowercased()
        socketName = "holy-lifecycle-svc-\(suffix)"
    }

    func createSession(_ sessionName: String) -> Bool {
        // Personal destroy-unattached/exit-unattached settings otherwise
        // erase the fixture before the lifecycle operation can inspect it.
        runLifecycleTestShell("tmux -L \(socketName) -f /dev/null new-session -d -s \(sessionName) /bin/cat") == 0
            && hasSession(sessionName)
    }

    // The exact target must be single-quoted: an unquoted leading `=` is
    // zsh equals-expansion and errors out before tmux ever runs.
    func hasSession(_ sessionName: String) -> Bool {
        runLifecycleTestShell("tmux -L \(socketName) has-session -t '=\(sessionName)' >/dev/null 2>&1") == 0
    }

    func killSessionOutOfBand(_ sessionName: String) {
        runLifecycleTestShell("tmux -L \(socketName) kill-session -t '=\(sessionName)' >/dev/null 2>&1 || true")
    }

    func destroy() {
        // tmux leaves the socket file behind.
        runLifecycleTestShell("tmux -L \(socketName) kill-server >/dev/null 2>&1; rm -f /tmp/tmux-$(id -u)/\(socketName)")
    }

    func identity(for sessionName: String) throws -> HolyTmuxLiveIdentity {
        try #require(HolyTmuxLiveIdentity(
            transport: .local,
            socketName: socketName,
            sessionName: sessionName
        ))
    }

    func socketURL() throws -> URL {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", "tmux -L \(socketName) display-message -p '#{socket_path}'"]
        process.environment = HolyTmuxLifecycleService.scrubbedTmuxEnvironment(ProcessInfo.processInfo.environment)
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        let path = try #require(String(data: data, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)
        let url = URL(fileURLWithPath: path)
        try #require(url.lastPathComponent == socketName)
        return url
    }
}

// The reusable verified-kill primitive. The roster kill flow, the Hosts
// panel, and the crash-restore engine all depend on these three verbs:
// verify an exact identity is live, kill exactly that identity, and poll
// until absence is proven by inventory.
struct HolyTmuxLifecycleServiceTests {
    // MARK: - Failure anatomy (no tmux required)

    @Test func failureMessageExposesStageSocketTargetStderrAndUnderlying() {
        let failure = HolyTmuxLifecycleFailure(
            stage: .kill,
            socketName: "holy",
            target: "=demo",
            stderr: "can't find window: 3",
            underlyingDescription: "NSCocoaErrorDomain code 3584"
        )

        #expect(failure.message.contains("stage: kill"))
        #expect(failure.message.contains("socket: holy"))
        #expect(failure.message.contains("target: =demo"))
        #expect(failure.message.contains("can't find window: 3"))
        #expect(failure.message.contains("NSCocoaErrorDomain code 3584"))
    }

    @Test func failureMessageNamesTheDefaultSocketExplicitly() {
        let failure = HolyTmuxLifecycleFailure(
            stage: .verify,
            socketName: nil,
            target: "=demo",
            stderr: nil,
            underlyingDescription: nil
        )

        #expect(failure.message.contains("socket: default"))
        #expect(failure.message.contains("still reported the session"))
    }

    @Test func stageMarkerIsSplitFromTmuxStderr() {
        let (stage, detail) = HolyTmuxLifecycleCommand.parseStage(
            fromStderr: "HOLY_TMUX_STAGE:kill\nserver exited unexpectedly\n"
        )

        #expect(stage == .kill)
        #expect(detail == "server exited unexpectedly")
    }

    @Test func stderrWithoutMarkerYieldsNoStage() {
        let (stage, detail) = HolyTmuxLifecycleCommand.parseStage(
            fromStderr: "ssh: connect to host example port 22: Connection refused"
        )

        #expect(stage == nil)
        #expect(detail?.contains("Connection refused") == true)
    }

    // Cocoa 3584 was the field failure: an unmapped Foundation launch error
    // rendered as "(Cocoa error 3584.)" with every diagnostic coordinate
    // destroyed. The detailed rendering must preserve domain, code, and the
    // errno name for POSIX failures.
    @Test func detailedLaunchErrorPreservesDomainCodeAndErrno() {
        let cocoa = holyDetailedProcessLaunchErrorDescription(
            NSError(domain: NSCocoaErrorDomain, code: 3584)
        )
        #expect(cocoa.contains("NSCocoaErrorDomain code 3584"))
        #expect(cocoa.contains("executable not loadable"))

        let posix = holyDetailedProcessLaunchErrorDescription(
            NSError(domain: NSPOSIXErrorDomain, code: 35)
        )
        #expect(posix.contains("NSPOSIXErrorDomain code 35"))
        #expect(posix.contains("Resource temporarily unavailable"))
    }

    /// The launchd-hosted server starts with `-D`, so it is alive and empty
    /// until its first session. A concurrent Restore row probing then must
    /// read absence, not uncertainty.
    @Test(.enabled(if: tmuxAvailableForLifecycleServiceTests))
    func liveServerWithNoSessionsProvesAbsence() async throws {
        let server = IsolatedTmuxServer()
        defer { server.destroy() }
        try #require(server.createSession("lane"))
        try #require(runLifecycleTestShell("tmux -L \(server.socketName) set-option -s exit-empty off") == 0)
        server.killSessionOutOfBand("lane")
        try #require(runLifecycleTestShell("tmux -L \(server.socketName) list-sessions") == 0)
        let identity = try server.identity(for: "lane")
        #expect(await HolyTmuxLifecycleService.verifyLiveIdentity(identity) == .absent)
    }

    @Test func remoteLifecycleCannotUseTheLegacyShellRenderer() throws {
        let identity = try #require(HolyTmuxLiveIdentity(
            transport: .init(kind: .ssh, hostLabel: "Remote", sshDestination: "operator@example-host"),
            socketName: "holy",
            sessionName: "demo"
        ))
        let command = HolyTmuxLifecycleCommand.killCommand(for: identity)

        #expect(command.executablePath == "/usr/bin/false")
        #expect(command.arguments.isEmpty)
    }

    // MARK: - Live integration on isolated sockets

    @Test(.enabled(if: tmuxAvailableForLifecycleServiceTests))
    func killVerifiedKillsLiveSessionAndInventoryProvesAbsence() async throws {
        let server = IsolatedTmuxServer()
        defer { server.destroy() }
        let sessionName = "victim-\(UUID().uuidString.prefix(8).lowercased())"
        try #require(server.createSession(sessionName))

        let result = await HolyTmuxLifecycleService.killVerified(
            try server.identity(for: sessionName)
        )

        #expect(result == .success(.killed))
        #expect(!server.hasSession(sessionName))
    }

    @Test(.enabled(if: tmuxAvailableForLifecycleServiceTests))
    func killVerifiedOnRunningServerWithMissingSessionIsAlreadyAbsentAndTouchesNothingElse() async throws {
        let server = IsolatedTmuxServer()
        defer { server.destroy() }
        let bystander = "bystander-\(UUID().uuidString.prefix(8).lowercased())"
        try #require(server.createSession(bystander))

        let result = await HolyTmuxLifecycleService.killVerified(
            try server.identity(for: "never-created-session")
        )

        #expect(result == .success(.alreadyAbsent))
        // Exactness proof: the kill of a missing name must not disturb any
        // other session on the same server.
        #expect(server.hasSession(bystander))
    }

    @Test(.enabled(if: tmuxAvailableForLifecycleServiceTests))
    func killVerifiedOnMissingServerSocketReportsFailure() async throws {
        let server = IsolatedTmuxServer()

        let result = await HolyTmuxLifecycleService.killVerified(
            try server.identity(for: "ghost-session")
        )

        guard case let .failure(failure) = result else {
            Issue.record("A missing socket cannot prove that the session is gone")
            return
        }
        #expect(failure.stage == .kill)
        #expect(failure.socketName == server.socketName)
        #expect(failure.stderr?.isEmpty == false)
    }

    @Test(.enabled(if: tmuxAvailableForLifecycleServiceTests), arguments: [false, true])
    func inaccessibleSocketNeverProvesAbsenceOrSuccessfulKill(refused: Bool) async throws {
        let server = IsolatedTmuxServer()
        defer { server.destroy() }
        let name = "still-alive"
        try #require(server.createSession(name))
        let identity = try server.identity(for: name)
        let socket = try server.socketURL()
        let parkedSocket = socket.appendingPathExtension("parked")
        try FileManager.default.moveItem(at: socket, to: parkedSocket)
        do {
            // Only this test's UUID socket is moved. The actual tmux server
            // and its session stay alive throughout both failure fixtures.
            var installedRefusal = false
            defer {
                if installedRefusal { try? FileManager.default.removeItem(at: socket) }
                try? FileManager.default.moveItem(at: parkedSocket, to: socket)
            }
            if refused {
                // A plain file at the socket path: tmux 3.8 reports ENOTSOCK.
                try Data().write(to: socket, options: .withoutOverwriting)
                installedRefusal = true
            }
            let kill = await HolyTmuxLifecycleService.killVerified(identity)
            if case let .failure(failure) = kill {
                #expect(failure.stage == .kill)
                #expect(failure.socketName == server.socketName)
                #expect(failure.stderr?.contains(server.socketName) == true)
            } else {
                Issue.record("An unreachable live server must not return a successful kill")
            }
            let probe = await HolyTmuxLifecycleService.verifyLiveIdentity(identity)
            if case let .undetermined(failure) = probe {
                // A plain file at the path answers ENOTSOCK ("Socket
                // operation on non-socket"): unknown even to restore. A
                // missing path is the one case restore may read as empty.
                #expect(failure.stage == (refused ? .probe : .serverAbsent))
                #expect(failure.socketName == server.socketName)
                let forRestore = HolyRestoreTmuxService.restoreLiveness(probe, identity: identity)
                #expect(forRestore == (refused ? probe : .absent))
            } else {
                Issue.record("An unreachable live server must remain unknown")
            }
            let polled = await HolyTmuxLifecycleService.pollUntilAbsent(identity, timeout: 0.15, interval: 0.05)
            if case .undetermined = polled {} else {
                Issue.record("Repeated connection failures must not turn into absence")
            }
        }
        #expect(server.hasSession(name))
    }

    /// The post-reboot state: no server was ever started on the socket.
    /// Lifecycle keeps it unknown; restore treats the namespace as empty.
    @Test(.enabled(if: tmuxAvailableForLifecycleServiceTests))
    func neverStartedSocketIsUnknownToLifecycleAndAbsentToRestore() async throws {
        let server = IsolatedTmuxServer()
        let identity = try server.identity(for: "after-reboot")

        let probe = await HolyTmuxLifecycleService.verifyLiveIdentity(identity)
        guard case let .undetermined(failure) = probe else {
            Issue.record("A missing socket must stay undetermined for lifecycle callers")
            return
        }
        #expect(failure.stage == .serverAbsent)
        #expect(HolyRestoreTmuxService.restoreLiveness(probe, identity: identity) == .absent)

        let otherFailure = HolyTmuxLiveness.undetermined(.init(
            stage: .probe,
            socketName: identity.socketName,
            target: "=after-reboot",
            stderr: "error connecting to /tmp/x (Permission denied)",
            underlyingDescription: nil
        ))
        #expect(HolyRestoreTmuxService.restoreLiveness(otherFailure, identity: identity) == otherFailure)
    }

    @Test(.enabled(if: tmuxAvailableForLifecycleServiceTests))
    func verifyLiveIdentityReportsPresenceThenAbsence() async throws {
        let server = IsolatedTmuxServer()
        defer { server.destroy() }
        let sessionName = "probe-\(UUID().uuidString.prefix(8).lowercased())"
        try #require(server.createSession(sessionName))
        try #require(server.createSession("bystander"))
        let identity = try server.identity(for: sessionName)

        let before = await HolyTmuxLifecycleService.verifyLiveIdentity(identity)
        #expect(before == .present)

        server.killSessionOutOfBand(sessionName)

        let after = await HolyTmuxLifecycleService.verifyLiveIdentity(identity)
        #expect(after == .absent)
    }

    @Test(.enabled(if: tmuxAvailableForLifecycleServiceTests))
    func pollUntilAbsentProvesAbsenceAfterOutOfBandKill() async throws {
        let server = IsolatedTmuxServer()
        defer { server.destroy() }
        let sessionName = "poll-\(UUID().uuidString.prefix(8).lowercased())"
        try #require(server.createSession(sessionName))
        try #require(server.createSession("bystander"))
        let identity = try server.identity(for: sessionName)

        server.killSessionOutOfBand(sessionName)
        let liveness = await HolyTmuxLifecycleService.pollUntilAbsent(identity, timeout: 5)

        #expect(liveness == .absent)
    }
}
