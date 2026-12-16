import Foundation
import Testing
@testable import Ghostty

/// Production idempotent detached-create paths, with no provider/account
/// access. Every subprocess is admitted against a runner-owned private fixture.
@MainActor
struct HolyRestoreIntegrationTests {
    @Test func missingIsolationAndUnownedTargetsAreRefusedBeforeDispatch() async throws {
        let fixture = try RestoreOwnedTmuxFixture()
        let service = HolyRestoreTmuxService()
        #expect(await service.createDetached(for: fixture.spec(runtime: .shell)) != nil)
        #expect(await service.serverGlobalPath(socketName: nil) == nil)
        #expect(await service.serverGlobalPath(socketName: fixture.socket) == nil)
        let isolation = fixture.isolation
        #expect(isolation.refusal(socket: "holy", session: fixture.name) != nil)
        #expect(isolation.refusal(socket: "default", session: fixture.name) != nil)
        #expect(isolation.refusal(socket: fixture.socket, session: "unowned") != nil)
        #expect(isolation.refusal(socket: fixture.socket, session: fixture.name) == nil)
        let isolatedService = HolyRestoreTmuxService(isolation: isolation)
        #expect(await isolatedService.serverGlobalPath(socketName: nil) == nil)
        #expect(await isolatedService.serverGlobalPath(socketName: "holy") == nil)
        #expect(!fixture.socketExists)
    }

    @Test func intentionalShellUsesItsProjectAndASecondDispatchCannotReplaceIt() async throws {
        let fixture = try RestoreOwnedTmuxFixture()
        defer { fixture.close() }
        let spec = fixture.spec(runtime: .shell)
        let service = HolyRestoreTmuxService(isolation: fixture.isolation)
        let createFailure = await service.createDetached(for: spec)
        try #require(createFailure == nil)
        try fixture.captureIdentity()
        #expect(await service.target(for: spec).liveness == .present)
        #expect(spec.restoreAttempt == nil)
        let first = try fixture.currentIdentity()
        #expect(await service.createDetached(for: spec) == nil)
        #expect(try fixture.currentIdentity() == first)
        #expect(try fixture.command(["display-message", "-p", "-t", "=recovery:", "#{pane_current_path}"]).trimmingCharacters(in: .whitespacesAndNewlines) == fixture.directory.path)
    }

    @Test func providerExitLeavesALiveShellAndRetryPreservesItsIdentity() async throws {
        let fixture = try RestoreOwnedTmuxFixture()
        defer { fixture.close() }
        var spec = fixture.spec(runtime: .codex)
        // An owned process returning a rejection. This is not a native CLI receipt.
        let marker = fixture.directory.appendingPathComponent("provider-exits")
        let markerArgument = HolyRestoreCommandBuilder.shellCommand(fromArguments: [marker.path])
        spec.command = HolyRestoreCommandBuilder.shellCommand(fromArguments: ["/bin/sh", "-c",
            "printf 'rejected\\n' >> \(markerArgument); exit 1"])
        spec.environment["SHELL"] = "/bin/zsh"
        let service = HolyRestoreTmuxService(isolation: fixture.isolation)
        let createFailure = await service.createDetached(for: spec)
        try #require(createFailure == nil)
        try fixture.captureIdentity()
        let shellReady = try await fixture.waitForShell(after: marker)
        try #require(shellReady)
        let first = try fixture.currentIdentity()
        #expect(await service.target(for: spec).liveness == .present)
        #expect(spec.restoreAttempt == nil)
        #expect(try String(contentsOf: marker, encoding: .utf8) == "rejected\n")
        #expect(await service.createDetached(for: spec) == nil)
        #expect(try fixture.currentIdentity() == first)
        #expect(try String(contentsOf: marker, encoding: .utf8) == "rejected\n")
    }
}

private final class RestoreOwnedTmuxFixture {
    let name = "recovery"
    let socket = "holy-restore-test-" + UUID().uuidString.lowercased()
    let root: URL
    let directory: URL
    let runID: String
    let tmuxPath: String
    private var ownedIdentity: String?

    init() throws {
        root = try HolyRestoreTestIsolation.stateDirectory()
        runID = try #require(ProcessInfo.processInfo.environment["HOLY_TEST_RUN_ID"])
        tmuxPath = try #require(["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        })
        directory = root.appendingPathComponent("project-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard !socketExists else { throw CocoaError(.fileWriteFileExists) }
        try admit()
    }

    var socketExists: Bool {
        FileManager.default.fileExists(atPath: "/private/tmp/tmux-\(getuid())/\(socket)")
    }

    var isolation: HolyRestoreTestIsolation {
        .init(socketName: socket, sessionNames: [name], runID: runID, stateDirectory: root)
    }

    private func admit() throws {
        guard isolation.refusal(socket: socket, session: name) == nil else {
            throw CocoaError(.fileReadNoPermission)
        }
    }

    func spec(runtime: HolySessionRuntime) -> HolySessionLaunchSpec {
        var value = HolySessionLaunchSpec.interactiveTmuxShell(title: "Owned recovery fixture")
        value.runtime = runtime
        value.command = nil
        value.workingDirectory = directory.path
        value.tmux = .init(socketName: socket, sessionName: name, createIfMissing: true)
        value.providerSessionID = runtime == .shell ? nil : "nonexistent-fixture-conversation"
        return value
    }

    func command(_ arguments: [String]) throws -> String {
        try admit()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tmuxPath)
        process.arguments = ["-N", "-L", socket] + arguments
        process.environment = HolyTmuxLifecycleService.scrubbedTmuxEnvironment(ProcessInfo.processInfo.environment)
        let output = Pipe(), error = Pipe()
        process.standardOutput = output
        process.standardError = error
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.executableRuntimeMismatch) }
        guard let value = String(bytes: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) else {
            throw CocoaError(.coderInvalidValue)
        }
        return value
    }

    func currentIdentity() throws -> String {
        try command(["display-message", "-p", "-t", "=recovery:",
            "#{session_id}|#{pid}|#{start_time}|#{pane_id}|#{@holy_test_run}"]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func captureIdentity() throws {
        let identity = try currentIdentity()
        guard identity.split(separator: "|").last == Substring(runID) else { throw CocoaError(.fileReadNoPermission) }
        ownedIdentity = identity
    }

    func waitForShell(after marker: URL) async throws -> Bool {
        for _ in 0..<50 {
            if FileManager.default.fileExists(atPath: marker.path),
               try command(["display-message", "-p", "-t", "=recovery:", "#{pane_current_command}"])
                .trimmingCharacters(in: .whitespacesAndNewlines) == "zsh" { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    func close() {
        guard let ownedIdentity else {
            if socketExists { Issue.record("Fixture ownership was not captured; resources retained for inspection.") }
            return
        }
        do {
            guard try currentIdentity() == ownedIdentity else { throw CocoaError(.fileReadNoPermission) }
            let parts = ownedIdentity.split(separator: "|").map(String.init)
            guard parts.count == 5 else { throw CocoaError(.coderInvalidValue) }
            let condition = "#{&&:#{==:#{pid},\(parts[1])},#{&&:#{==:#{start_time},\(parts[2])},#{&&:#{==:#{pane_id},\(parts[3])},#{==:#{@holy_test_run},\(runID)}}}}"
            _ = try command(["if-shell", "-F", "-t", parts[0], condition, "kill-session -t " + parts[0]])
        } catch {
            Issue.record("Owned fixture cleanup refused: \(error.localizedDescription)")
        }
    }
}
