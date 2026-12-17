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

    @Test(arguments: ["socket_fallback", "signed_out", "transport_failure", "missing_receipt",
                      "invalid_socket", "custom_socket", "missing_tmux", "client_failure", "duplicate_receipt"])
    func sshReadinessDistinguishesModelsExitFromTmuxTransport(scenario: String) async throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HostLink")
        let script = #"""
        import subprocess, sys
        from unittest.mock import patch
        from test_antigravity import AntigravityAdmissionTests, agy

        scenario = sys.argv[1]
        fixture = AntigravityAdmissionTests()
        fixture.setUp()
        try:
            (fixture.root / 'auth-missing').touch()
            calls = []
            original_run = agy.agy_run
            original_isfile = agy.os.path.isfile
            tmux = str(fixture.root / 'tmux')
            fixture.executable(fixture.root / 'tmux', 'raise SystemExit(99)')
            selected = {'invalid_socket': '/invalid/socket', 'custom_socket': ' custom '}.get(scenario, 'default')
            def run(argv, environment, directory, timeout=8):
                if argv[0] != tmux:
                    return original_run(argv, environment, directory, timeout)
                assert argv[1:3] == ['-N', '-L'], argv
                assert argv[4] == 'run-shell', argv
                socket = argv[3]
                calls.append(socket)
                if scenario == 'transport_failure':
                    return subprocess.CompletedProcess(argv, 1, '', '\x1b[31mserver exited unexpectedly\x1b[0m\n\x00')
                if scenario in ('missing_receipt', 'duplicate_receipt', 'client_failure'):
                    output = {'missing_receipt': '', 'duplicate_receipt': 'HOLY_AGY_MODELS_EXIT=0\n' * 2,
                              'client_failure': 'HOLY_AGY_MODELS_EXIT=0\n'}[scenario]
                    return subprocess.CompletedProcess(argv, int(scenario == 'client_failure'), output, '')
                if socket == 'default' and scenario == 'socket_fallback':
                    return subprocess.CompletedProcess(argv, 1, '', 'no server running')
                if scenario != 'signed_out':
                    (fixture.root / 'auth-missing').unlink()
                # Execute the actual shell command against the owned fake agy.
                return original_run(['/bin/sh', '-c', argv[5]], environment, directory, timeout)
            def isfile(path):
                return False if scenario == 'missing_tmux' and path.endswith('/tmux') else original_isfile(path)
            with patch.object(agy.sys, 'platform', 'darwin'), patch.object(agy, 'agy_run', side_effect=run), \
                 patch.object(agy.os.path, 'isfile', side_effect=isfile):
                try:
                    agy.agy_prepare('agy', str(fixture.project), fixture.env, mode='check',
                                    tmux_path=tmux, tmux_socket=selected)
                except agy.AntigravityLaunchError as error:
                    expected = 'authentication_required' if scenario == 'signed_out' else 'tmux_unavailable'
                    assert error.code == expected, (scenario, error.code, error.detail)
                    if scenario == 'signed_out':
                        assert error.detail == ('Sign in to Antigravity CLI on this execution host, then retry. '
                                                'Holy did not open login or change the account.')
                        assert calls == ['default'], calls
                    else:
                        assert 'Sign in' not in error.detail, error.detail
                        assert '\x1b' not in error.detail and '\x00' not in error.detail, error.detail
                        if scenario == 'transport_failure':
                            assert 'server exited unexpectedly' in error.detail, error.detail
                            assert 'open-file descriptor limit' in error.detail, error.detail
                        assert calls == ([] if scenario == 'missing_tmux' else ['default', 'holy']), calls
                else:
                    assert scenario in ('socket_fallback', 'invalid_socket', 'custom_socket'), scenario
                    expected = {'socket_fallback': ['default', 'holy'], 'invalid_socket': ['holy'],
                                'custom_socket': ['custom']}[scenario]
                    assert calls == expected, calls
            print('verified ' + scenario)
        finally:
            fixture.tearDown()
        """#
        let output = try await HolyMannaProcessRunner.run(.init(executablePath: "/usr/bin/python3",
            arguments: ["-c", script, scenario], currentDirectoryPath: fixture.path,
            environment: ProcessInfo.processInfo.environment, stdin: nil, displayCommand: "SSH readiness fixture"), 30)
        #expect(output.exitCode == 0, "\(output.stdout)\n\(output.stderr)")
        #expect(output.stdout.contains("verified \(scenario)"))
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
