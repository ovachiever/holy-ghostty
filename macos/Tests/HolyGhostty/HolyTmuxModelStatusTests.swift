import Foundation
import Testing
@testable import Ghostty

private let holyTmuxAvailableForModelStatusTests: Bool = {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    process.arguments = ["-lc", "command -v tmux >/dev/null 2>&1"]
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    do {
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    } catch {
        return false
    }
}()

struct HolyTmuxModelStatusTests {
    @Test(.enabled(if: holyTmuxAvailableForModelStatusTests))
    func threeProviderFormatsFitFullCompactAndTinyWidthsOnPrivateServer() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("holy-status-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let probe = root.appendingPathComponent("probe.py")
        try HolyClaudeUsageBridge.probeScript.write(to: probe, atomically: true, encoding: .utf8)
        let tmux = try #require(runLoginShellOutput("command -v tmux"))
        let harness = #"""
        import json, os, re, runpy, subprocess, sys, time, uuid
        m = runpy.run_path(sys.argv[1], run_name="private_status_fixture")
        tmux, root, status = sys.argv[2:5]
        socket = "holy-usage-fixture-" + uuid.uuid4().hex
        os.environ["HOLY_TMUX_BIN"] = tmux
        os.environ["HOLY_TMUX_SOCKET"] = socket
        for key in ("TMUX", "TMUX_PANE", "TMUX_TMPDIR"):
            os.environ.pop(key, None)
        def run(*args):
            return subprocess.check_output([tmux, "-L", socket, *args], timeout=5, text=True).strip()
        run("-f", "/dev/null", "new-session", "-d", "-s", "proof", "sleep 300")
        try:
            run("has-session", "-t", "=proof")
            now = time.time()
            snapshot = {"buckets": [
                {"key": "session", "percent": 30}, {"key": "weekly_all", "percent": 40},
                {"key": "codex:codex:primary", "percent": 8, "short": "wk"}],
                "codex": {"reset_credits": 3,
                          "credits": {"balance": 58467, "has": True, "on_credits": False}},
                "gemini": m["normalize_gemini"]({"product": "antigravity", "email": "fixture@example.com",
                    "quota": {"gemini-weekly": {"remaining_fraction": 0.9378}}}, now)}
            m["publish_tmux"](root, snapshot, m["load_policy"](root), now, 5)
            for width in (160, 80, 40):
                # Synthetic client dimensions, real tmux format expansion.
                # Installed rendering remains a separate acceptance gate.
                run("set-option", "-g", "status-right", status.replace("#{client_width}", str(width)))
                print(json.dumps({"width": width, "rendered": run("display-message", "-p", "-t", "=proof", "#{T:status-right}")}))
        finally:
            run("kill-server")
        """#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", harness, probe.path, tmux, root.path, HolyTmuxCommandBuilder.managedTmuxStatusRightForTesting]
        process.environment = ["HOME": root.path, "PATH": "/usr/bin:/bin"]
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        let error = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(String(data: error, encoding: .utf8) ?? "")")
        let lines = (String(data: data, encoding: .utf8) ?? "").split(separator: "\n")
        try #require(lines.count == 3)
        var rendered: [String] = []
        for line in lines {
            let row = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            let value = try #require(row["rendered"] as? String)
            let width = try #require(row["width"] as? Int)
            let plain = value.replacingOccurrences(of: #"#\[[^\]]*\]"#, with: "", options: .regularExpression)
            #expect(plain.count <= width - 8)
            #expect(plain.contains("claude"))
            #expect(plain.contains("codex"))
            #expect(plain.contains("gemini"))
            rendered.append(plain)
        }
        #expect(rendered[0].contains("wk 6%"))
        #expect(rendered[1].contains("wk6%"))
        #expect(rendered[1].contains("58,467"))
        #expect(rendered[1].contains("↻3"))
        #expect(!rendered[0].contains("%%"))
        #expect(rendered[2].contains("gemini…"))
    }

    @Test func managedGreenBarRemovesTitleAndReservedSpaceButKeepsUsageAndClock() throws {
        let left = HolyTmuxCommandBuilder.managedTmuxStatusLeftForTesting
        let right = HolyTmuxCommandBuilder.managedTmuxStatusRightForTesting

        #expect(left.isEmpty)
        #expect(HolyTmuxCommandBuilder.managedTmuxStatusLeftLengthForTesting == "0")

        // Right: the machine-global usage segment beside the clock — and no
        // model or effort, which live only in the pane's printed status row.
        #expect(right.contains("#{?@holy_usage_v1,#{E:@holy_usage_v1} · ,}"))
        #expect(right.contains("%H:%M"))
        #expect(!right.contains("@holy_model_label"))
        #expect(!right.contains("pane_title"))
        #expect(right.contains("@holy_usage_compact_v1"))
        #expect(right.contains("@holy_usage_tiny_v1"))
        let remote = try HolyHostLinkLaunch.bundledProgram("holy_managed_tmux", extension: "conf")
        #expect(remote.contains("set -g status-left-length 0\nset -g status-left ''"))
        #expect(remote.contains("set -g status-right '\(right)'"))
        #expect(remote.contains("set -g status-right-length 512"))
    }

    @Test func updateTargetsStoredExactSessionWithoutRealizingIdentity() throws {
        var launchSpec = HolySessionLaunchSpec.interactiveTmuxShell()
        launchSpec.tmux = .init(
            socketName: "holy",
            sessionName: "demo-model-session",
            createIfMissing: false
        )

        let command = try #require(
            HolyTmuxModelLabelUpdateCommand.command(
                for: launchSpec,
                label: "gpt-5.6-sol · ultra"
            )
        )
        let script = try #require(command.arguments.last)

        #expect(command.executableURL.path == "/bin/zsh")
        #expect(script.contains("unset TMUX TMUX_PANE TMUX_TMPDIR"))
        #expect(script.contains("'tmux' '-L' 'holy'"))
        #expect(script.contains("'-t' '=demo-model-session:'"))
        #expect(script.contains(HolyHostStateMirror.quote("'@holy_model_label' 'gpt-5.6-sol · ultra'").dropFirst().dropLast()))
        #expect(script.contains(HolyHostStateMirror.quote("'@holy_model_source' 'app'").dropFirst().dropLast()))
        #expect(script.contains("'status-right'"))

        var missingName = launchSpec
        missingName.tmux?.sessionName = nil
        #expect(
            HolyTmuxModelLabelUpdateCommand.command(
                for: missingName,
                label: "must-not-invent"
            ) == nil
        )

        var missingSocket = launchSpec
        missingSocket.tmux?.socketName = nil
        #expect(
            HolyTmuxModelLabelUpdateCommand.command(
                for: missingSocket,
                label: "must-not-use-default-server"
            ) == nil
        )
    }

    @Test func remoteUpdateCarriesTypedIntentWithoutAnSSHCommand() throws {
        var launchSpec = HolySessionLaunchSpec.interactiveTmuxShell()
        launchSpec.transport = .init(
            kind: .ssh,
            hostLabel: "Studio",
            sshDestination: "operator@studio"
        )
        launchSpec.tmux = .init(
            socketName: "holy",
            sessionName: "remote-model-session",
            createIfMissing: false
        )

        let command = try #require(
            HolyTmuxModelLabelUpdateCommand.command(
                for: launchSpec,
                label: "Opus 4.8 · max"
            )
        )
        #expect(command.arguments.isEmpty)
        #expect(command.remoteSpec == launchSpec)
        #expect(command.remoteLabel == "Opus 4.8 · max")

    }

    @Test func terminalControlCharactersCannotEnterTmuxFormatValue() throws {
        var launchSpec = HolySessionLaunchSpec.interactiveTmuxShell()
        launchSpec.tmux = .init(socketName: "holy", sessionName: "demo", createIfMissing: false)
        let command = try #require(
            HolyTmuxModelLabelUpdateCommand.command(
                for: launchSpec,
                label: "gpt-5#bad\nmodel"
            )
        )
        let script = try #require(command.arguments.last)

        #expect(!script.contains("gpt-5#bad"))
        #expect(!script.contains("\nmodel"))
        #expect(script.contains("gpt-5badmodel"))
    }

    @Test(.enabled(if: holyTmuxAvailableForModelStatusTests))
    func liveTmuxOptionChangesToNewModel() throws {
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let socketName = "holy-model-\(suffix)"
        let sessionName = "model-\(suffix)"
        #expect(runLoginShell("tmux -L \(socketName) new-session -d -s \(sessionName)") == 0)
        defer {
            _ = runLoginShell("tmux -L \(socketName) kill-server >/dev/null 2>&1 || true")
        }

        var launchSpec = HolySessionLaunchSpec.interactiveTmuxShell()
        launchSpec.tmux = .init(
            socketName: socketName,
            sessionName: sessionName,
            createIfMissing: false
        )
        #expect(
            runLoginShell(
                "tmux -L \(socketName) set-option -gq status-right \(shellQuote(HolyTmuxCommandBuilder.managedTmuxStatusRightForTesting))"
            ) == 0
        )
        let first = try #require(
            HolyTmuxModelLabelUpdateCommand.command(
                for: launchSpec,
                label: "Opus 4.8 · max"
            )
        )
        #expect(first.run())
        #expect(
            runLoginShellOutput(
                "tmux -L \(socketName) show-options -pqv -t '\(sessionName)' @holy_model_label"
            ) == "Opus 4.8 · max"
        )
        #expect(
            runLoginShellOutput(
                "tmux -L \(socketName) show-options -pqv -t '\(sessionName)' @holy_model_source"
            ) == "app"
        )
        // The label lives as a pane option only: the bar renders usage and
        // the clock, never the model.
        #expect(
            runLoginShellOutput(
                "tmux -L \(socketName) display-message -p -t '\(sessionName)' '#{E:status-right}'"
            )?.contains("Opus 4.8") == false
        )

        let second = try #require(
            HolyTmuxModelLabelUpdateCommand.command(
                for: launchSpec,
                label: "Fable 5 · high"
            )
        )
        #expect(second.run())
        #expect(
            runLoginShellOutput(
                "tmux -L \(socketName) show-options -pqv -t '\(sessionName)' @holy_model_label"
            ) == "Fable 5 · high"
        )

        let clear = try #require(
            HolyTmuxModelLabelUpdateCommand.command(for: launchSpec, label: nil)
        )
        #expect(clear.run())
        #expect(
            runLoginShellOutput(
                "tmux -L \(socketName) display-message -p -t '\(sessionName)' '#{@holy_model_label}'"
            ) == ""
        )
        #expect(
            runLoginShellOutput(
                "tmux -L \(socketName) display-message -p -t '\(sessionName)' '#{@holy_model_source}'"
            ) == ""
        )
    }

    @Test(.enabled(if: holyTmuxAvailableForModelStatusTests))
    func missingExactSessionNeverMutatesPrefixMatch() throws {
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let socketName = "holy-exact-model-\(suffix)"
        let requestedName = "model-\(suffix)"
        let onlyLiveName = "\(requestedName)-longer"
        #expect(runLoginShell("tmux -L \(socketName) new-session -d -s \(onlyLiveName)") == 0)
        defer {
            _ = runLoginShell("tmux -L \(socketName) kill-server >/dev/null 2>&1 || true")
        }

        var launchSpec = HolySessionLaunchSpec.interactiveTmuxShell()
        launchSpec.tmux = .init(
            socketName: socketName,
            sessionName: requestedName,
            createIfMissing: false
        )
        let command = try #require(
            HolyTmuxModelLabelUpdateCommand.command(for: launchSpec, label: "must-not-land")
        )

        #expect(!command.run())
        #expect(
            runLoginShellOutput(
                "tmux -L \(socketName) display-message -p -t '\(onlyLiveName)' '#{@holy_model_label}'"
            ) == ""
        )
    }

    private func runLoginShell(_ script: String) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", script]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }

    private func runLoginShellOutput(_ script: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", script]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return String(
                data: output.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            )?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }

    private func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
    }
}
