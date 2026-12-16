import Foundation
import Testing
@testable import Ghostty

@MainActor
struct HolyAntigravityLaunchTests {
    @Test func nativeProfileKeepsSelectedHostDirectoryAndEnvironment() {
        var profile = HolyLaunchProfile.localDefault()
        profile.launchSpec.transport = .init(kind: .ssh, hostLabel: "Display only", sshDestination: "remote-fixture")
        profile.launchSpec.environment = ["PROJECT_FLAG": "yes"]
        let draft = HolyHarnessLaunchDraft(mode: .harness(.antigravity), workingDirectory: "/remote/project")
        let spec = draft.launchSpec(profile: profile, directory: "/remote/project", title: "Project")
        #expect(spec.runtime == .antigravity)
        #expect(spec.transport.sshDestination == "remote-fixture")
        #expect(spec.environment == ["PROJECT_FLAG": "yes"])
        #expect(spec.workingDirectory == "/remote/project")
        #expect(spec.command == "agy")
        #expect(spec.initialInput == nil)
        #expect(spec.tmux != nil)
    }

    @Test func unconfirmedBoardIntentIsMatchedByHostAndItemAcrossRestart() {
        var prior = HolySessionLaunchSpec.interactiveTmuxShell(title: "Old display title")
        prior.runtime = .antigravity
        prior.note = "mn-123456"
        prior.workingDirectory = "/remote/project"
        prior.transport = .init(kind: .ssh, hostLabel: "Old name", sshDestination: "remote-fixture")
        prior.tmux?.pendingCreateID = UUID()
        var next = prior
        next.title = "New name"
        next.transport.hostLabel = "New label"
        next.tmux?.pendingCreateID = UUID()
        #expect(HolyMannaWorkerDispatch.matchesPriorAntigravityLaunch(prior, request: next))
        next.transport.sshDestination = "other-host"
        #expect(!HolyMannaWorkerDispatch.matchesPriorAntigravityLaunch(prior, request: next))
    }

    @Test func googleHookPromotesShellAndPreservesTypedNativeIdentity() throws {
        let id = "67cd735b-91cb-4931-ad5b-f58e28774933"
        let envelope = try HolyAgentStateEnvelope(source: "gemini", lifecycle: .working,
            occurredAtMilliseconds: 1_752_500_123_456, eventToken: "native-hook", sessionID: id, reasonCode: "user-prompt")
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Google")
        var shell = HolySessionRecord(launchSpec: spec)
        let promoted = shell.captureHarnessSessionIdentity(from: envelope)
        #expect(promoted)
        #expect(shell.launchSpec.runtime == .antigravity)
        #expect(shell.harnessSessionID == id)
        #expect(shell.launchSpec.providerSessionID == id)
        spec.runtime = .antigravity
        var native = HolySessionRecord(launchSpec: spec)
        let captured = native.captureHarnessSessionIdentity(from: envelope)
        #expect(captured)
        #expect(native.harnessSessionID == id)
        #expect(native.launchSpec.providerSessionID == id)
        #expect(native.matchesHarnessSessionIdentity("antigravity-67cd735b91cb4931"))
        #expect(native.matchesHarnessSessionIdentity("session-67cd735b91cb"))
    }

    @Test func hostAdmissionAndPrivateSocketFixtures() async throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HostLink/test_antigravity.py")
        let output = try await HolyMannaProcessRunner.run(.init(executablePath: "/usr/bin/python3",
            arguments: [fixture.path, "-v"], currentDirectoryPath: fixture.deletingLastPathComponent().path,
            environment: ProcessInfo.processInfo.environment, stdin: nil, displayCommand: "Antigravity source fixtures"), 90)
        #expect(output.exitCode == 0, "\(output.stdout)\n\(output.stderr)")
        #expect(output.stderr.contains("Ran 19 tests"))
    }

    @Test func exactNativeResumeAndExecutableDiscovery() throws {
        let id = "67cd735b-91cb-4931-ad5b-f58e28774933"
        #expect(HolySessionRuntime.antigravity.executableName == "agy")
        #expect(HolyRestoreCommandBuilder.resumeArguments(runtime: .antigravity, providerSessionID: id,
            executablePath: "/remote/home/.local/bin/agy") == ["/remote/home/.local/bin/agy", "--conversation", id])
        #expect(HolyRestoreCommandBuilder.resumeArguments(runtime: .antigravity, providerSessionID: "latest") == nil)
        let probe = HolyMannaWorkerExecutableResolver.probeScript(runtime: .antigravity)
        #expect(probe.contains("$HOME/.local/bin/agy"))
        #expect(!probe.contains("command -v antigravity"))
    }

    @Test func nativeLaunchIdentityOutvotesPromptAndModelNames() {
        for command in ["agy --model claude", "/host/.local/bin/agy --prompt-interactive 'repair codex'", "'/host with spaces/agy' --effort max"] {
            #expect(HolySession.inferredRuntimeForTesting(command: command) == .antigravity)
        }
        #expect(HolySession.inferredRuntimeForTesting(command: "gemini") != .antigravity)
        #expect(HolySession.resolvedDisplayRuntimeForTesting(launchRuntime: .antigravity, inferredRuntime: .claude) == .antigravity)
    }

    @Test func launchDefaultsPreserveCodexPolicyAndNativeAntigravityOptions() {
        let codex = HolyHarnessLaunchDraft(mode: .harness(.codex), workingDirectory: "/project")
        #expect(codex.commandLine() == "codex --no-daemon")
        let agy = HolyHarnessLaunchDraft(mode: .harness(.antigravity), workingDirectory: "/project",
            selectedChoices: ["effort": "max"], textValues: ["model": "native-model"])
        #expect(agy.commandLine() == "agy --effort max --model native-model")
        #expect(!HolyHarnessCatalog.antigravity.toggles.contains { $0.flag == "--continue" || $0.flag == "--sandbox" })
    }

    @Test func attachOnlyNeverReplaysAntigravityOrChangesIdentity() throws {
        let id = "67cd735b-91cb-4931-ad5b-f58e28774933"
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Antigravity")
        spec.runtime = .antigravity
        spec.command = "agy --conversation \(id)"
        spec.providerSessionID = id
        spec.tmux = .init(socketName: "fixture", sessionName: "exact", createIfMissing: false)
        let command = try #require(HolyTmuxCommandBuilder.command(for: spec))
        #expect(!command.contains("new-session"))
        #expect(!command.contains("--conversation"))
        #expect(!command.contains("holy_host_antigravity"))
        #expect(spec.providerSessionID == id)
    }
}
