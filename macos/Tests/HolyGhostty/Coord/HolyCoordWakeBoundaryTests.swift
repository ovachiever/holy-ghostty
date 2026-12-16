import Foundation
import Testing
@testable import Ghostty

/// The consumer never moves focus, selection or windows, and the delivery
/// program never types into a terminal. Checked against the source itself.
struct HolyCoordWakeBoundaryTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let coordSources = root.appendingPathComponent("Sources/HolyGhostty/Coord", isDirectory: true)
    private static let notifyProgram = root.appendingPathComponent("Sources/HolyGhostty/Remote/HostLink/holy_host_notify.py")

    @Test func coordSourcesInvokeNoFocusSelectionOrWindowAPIs() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.coordSources.path).filter { $0.hasSuffix(".swift") }
        #expect(files.count == 6)
        let forbidden = ["makeKeyAndOrderFront", "orderFront", "orderFrontRegardless", "NSApp.activate", ".activate(", "activate(ignoringOtherApps",
                         "selectSession(", "selectedSessionID", "becomeFirstResponder", "makeFirstResponder", "NSWorkspace.shared.open",
                         "handleRosterSelect", "focusedPaneSlot", "enterSplit(", "NSRunningApplication", "send-keys", "sendKeys", "CGEvent", "AXUIElement"]
        for file in files {
            let text = try String(contentsOf: Self.coordSources.appendingPathComponent(file), encoding: .utf8)
            for token in forbidden {
                #expect(!text.contains(token), "\(file) must not contain \(token)")
            }
        }
    }

    @Test func deliveryProgramNeverTypesIntoATerminal() throws {
        let text = try String(contentsOf: Self.notifyProgram, encoding: .utf8)
        for token in ["send-keys", "paste-buffer", "load-buffer", "pipe-pane", "/dev/tty", "osascript", "CGEvent"] {
            #expect(!text.contains(token), "the delivery program must not contain \(token)")
        }
        #expect(text.contains("capture-pane"), "reload readiness inspects drafts without typing")
        #expect(text.contains("socket.AF_UNIX"))
        #expect(text.contains("\"type\": \"user\""))
        #expect(text.contains("\"session_id\": request[\"expected_session\"]"))
    }

    @Test func nothingAttributesDeliveryToUnrelatedTerminalActivity() throws {
        // A committed-prompt register carries no request id and no frame id: a human prompt,
        // another notification or any other event moves it. Neither the delivery program nor
        // the consumer may read it, or anything like it, as proof about a wake.
        let program = try String(contentsOf: Self.notifyProgram, encoding: .utf8)
        for token in ["@holy_agent_last_used_v1", "last_used", "user-prompt", "confirm_ms", "pre_used", "notify_confirm", "notify_reconcile"] {
            #expect(!program.contains(token), "the delivery program must not contain \(token)")
        }
        // What it does keep is keyed by the request and names the frame.
        for token in ["request_id + \".json\"", "frame_uuid", "os.link(", "\"void\"", "expected_store"] {
            #expect(program.contains(token), "the delivery program must contain \(token)")
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.coordSources.path).filter { $0.hasSuffix(".swift") }
        for file in files {
            let text = try String(contentsOf: Self.coordSources.appendingPathComponent(file), encoding: .utf8)
            for token in ["deliveredToAgent", "agentLastUsed", "lastUsed", "user-prompt", "confirm_ms", "\"register\""] {
                #expect(!text.contains(token), "\(file) must not contain \(token)")
            }
        }
        // The panel says what a submission is and what it is not.
        let panel = try String(contentsOf: Self.root.appendingPathComponent("Sources/HolyGhostty/Workspace/HolyContextPanelView.swift"), encoding: .utf8)
        #expect(!panel.contains("read by the agent") && !panel.contains("hook saw the prompt") && !panel.contains("deliveredToAgent"))
        #expect(panel.contains("HolyCoordWakeContract.runtimeReceiptLimit"))
        #expect(HolyCoordWakeContract.runtimeReceiptLimit.contains("No runtime receipt exists"))
    }

    @Test func theConsumerEnvironmentCarriesNoInheritedHarnessIdentity() throws {
        // Holy is often launched from an agent's shell. Its consumer must not register as that
        // agent, carry its claim proof or anchor to its pane: every such variable is removed,
        // and the helper removes the same names on a remote host.
        let stripped = Set(HolyCoordWakeCLILedger.strippedEnvironment)
        for name in ["TMUX_PANE", "CLAUDE_SESSION_ID", "CLAUDE_THREAD_ID", "CLAUDE_AGENT_ID", "CLAUDECODE", "CODEX_THREAD_ID", "OPENCODE_SESSION_ID", "OPENCODE", "OPENCODE_CLIENT",
                     "MANNA_SESSION_ID", "MANNA_SESSION_TOKEN", "MANNA_OPERATOR", "AGENT_DO_COORD_SESSION", "AGENT_DO_COORD_PID",
                     "AGENT_DO_COORD_PID_START"] {
            #expect(stripped.contains(name), "\(name)")
        }
        let helper = try String(contentsOf: Self.root.appendingPathComponent("Sources/HolyGhostty/Remote/HostLink/holy_host_agent.py"), encoding: .utf8)
        let start = try #require(helper.range(of: "COORD_CONSUMER_STRIP = ("))
        let end = try #require(helper.range(of: ")", range: start.upperBound..<helper.endIndex))
        let names = helper[start.upperBound..<end.lowerBound].split(separator: ",")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"\n")) }.filter { !$0.isEmpty }
        #expect(Set(names) == stripped, "the helper and the local runner strip the same names")

        let invocation = HolyCoordWakeCLILedger.localInvocation(binary: "/opt/agent-do", verb: .list, root: "/repo", consumer: "holy1a2b3c4d",
                                                                processID: 4242, processStart: "Tue Nov  3 11:05:03 2026")
        #expect(invocation.executablePath == "/usr/bin/env" && invocation.currentDirectoryPath == "/repo")
        #expect(invocation.environment.isEmpty, "nothing is overlaid: the identity is set by env itself, after the removals")
        let unset = invocation.arguments.prefix { $0 != "AGENT_DO_COORD_SESSION=holy1a2b3c4d" }
        #expect(Array(unset) == HolyCoordWakeCLILedger.strippedEnvironment.flatMap { ["-u", $0] })
        #expect(Array(invocation.arguments.dropFirst(unset.count)) == [
            "AGENT_DO_COORD_SESSION=holy1a2b3c4d", "AGENT_DO_COORD_PID=4242", "AGENT_DO_COORD_PID_START=Tue Nov  3 11:05:03 2026",
            "AGENT_DO_COORD_RUNTIME=other", "AGENT_DO_COORD_WAKE_RUNTIMES=claude,antigravity,codex,opencode", "/opt/agent-do", "coord", "drops", "--wake", "--json",
        ])
    }

    @Test func readinessNamesItsRuntimeAuthority() {
        #expect(HolyCoordWakeReadinessPolicy.runtimeIdleReasonSource.contains("idle_prompt"))
        #expect(HolyCoordWakeReadinessPolicy.inboxRuntimes == [.claude])
    }
}
