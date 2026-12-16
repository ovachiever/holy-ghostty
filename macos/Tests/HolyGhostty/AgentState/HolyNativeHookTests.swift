import Foundation
import Testing
@testable import Ghostty

struct HolyNativeHookTests {
    @Test func shoggothRealHelperEndsAndForksOnOneNativeProcess() throws {
        let fixture = try HolyHostStateTestFixture(runtime: "holy-shoggoth")
        defer { fixture.stop() }
        var spec = fixture.spec
        spec.runtime = .shoggoth
        try fixture.create(using: spec)
        let quote = HolyHostStateMirror.quote
        let helper = quote(fixture.helper.path) + " shoggoth "
        let script = fixture.root.appendingPathComponent("shoggoth-handover.sh")
        let body = ["#!/bin/sh", "set -eu",
            helper + "idle turn-complete C1",
            helper + "working prompt C1",
            "if " + helper + "idle turn-complete C2; then exit 21; fi",
            helper + "ended exit C1",
            helper + "idle turn-complete C2",
            "if " + helper + "idle turn-complete C1; then exit 22; fi",
            "exit 0"].joined(separator: "\n") + "\n"
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        try fixture.nativeHelper(script)
        #expect(try fixture.option("@holy_hook_owner_v1").hasSuffix("|C2"))
        let wire = try #require(Data(base64Encoded: fixture.option("@holy_harness_metadata_v1")))
        let metadata = try #require(JSONSerialization.jsonObject(with: wire) as? [String: Any])
        #expect(metadata["source"] as? String == "shoggoth")
        #expect(metadata["conversation"] as? String == "C2")
        #expect(metadata["ended"] == nil)
        #expect(try HolyAgentStateEnvelope(wireValue: fixture.option("@holy_agent_state_v1")).sessionID == "C2")
    }

    @Test func shoggothMetadataAdmitsFrameLabelsAndRejectsEndedModelEvidence() throws {
        let owner = "v1|shoggoth|100|1|200|300|0123456789abcdef01234567|native-thread"
        var values: [String: Any] = ["source": "shoggoth", "owner": owner, "model": "studio-base-31b:base (salon)"]
        let fields = ["@holy_hook_owner_v1": owner]
        let native = try #require(HolyHarnessMetadata(pane: pane(changes: fields, metadataChanges: values)))
        #expect(native.source == "shoggoth")
        #expect(native.model == "studio-base-31b:base (salon)")
        values["ended"] = true
        #expect(try HolyHarnessMetadata(pane: pane(changes: fields, metadataChanges: values)) == nil)
        values["model"] = NSNull()
        values["model_observed_ms"] = NSNull()
        #expect(try HolyHarnessMetadata(pane: pane(changes: fields, metadataChanges: values))?.ended == true)
    }

    @MainActor
    @Test(arguments: [false, true])
    func antigravityModelSurvivesStartupAndResumedAdapterOrderings(resumed: Bool) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: "gemini")
        defer { fixture.remove() }
        let host = try HolyHostsTestHost.shared.get()
        let viewers = HolyHostsViewerScript()
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Antigravity model fixture")
        spec.runtime = .antigravity
        let session = HolySession(record: .init(launchSpec: spec),
            app: try #require(host.ghostty.app), environment: viewers.environment)
        let conversation = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        // These are the existing agent-do adapter's pane publications. Its
        // startup writes state then model; resumed prompts write model first.
        if !resumed {
            #expect(try fixture.run("gemini", "idle", "session-start", conversation) == 0)
            _ = session.applyNativeHarnessMetadata(try metadata(fixture))
            #expect(session.modelSelection == nil)
        }
        try fixture.set("@holy_model_label", to: "Gemini 3 Pro")
        try fixture.set("@holy_model_source", to: "gemini")
        if resumed {
            #expect(try fixture.run("gemini", "working", "user-prompt", conversation) == 0)
        }
        #expect(session.applyNativeHarnessMetadata(try metadata(fixture)))
        #expect(session.modelSelection?.modelName == "Gemini 3 Pro")
        #expect(session.modelSelection?.source == .nativeHook)
        #expect(session.record.harnessSessionID == conversation)
        if !resumed {
            #expect(try metadata(fixture).modelObservedAtMilliseconds == nil)
            #expect(try fixture.run("gemini", "working", "user-prompt", conversation) == 0)
        }
        for (lifecycle, reason) in [("working", "tool-complete"), ("finished", "turn-finished")] {
            #expect(try fixture.run("gemini", lifecycle, reason, conversation) == 0)
            let native = try metadata(fixture)
            _ = session.applyNativeHarnessMetadata(native)
            #expect(native.model == "Gemini 3 Pro")
            #expect(native.modelObservedAtMilliseconds != nil)
            #expect(session.modelSelection?.modelName == "Gemini 3 Pro")
            #expect(fixture.register("@holy_model_label") == "Gemini 3 Pro")
            #expect(fixture.register("@holy_model_source") == "gemini")
        }
        // A later native pane selection is visible even before another state
        // callback, then the next prompt imports it into the bounded wire.
        try fixture.set("@holy_model_label", to: "Gemini 3 Flash")
        #expect(session.applyNativeHarnessMetadata(try metadata(fixture)))
        #expect(session.modelSelection?.modelName == "Gemini 3 Flash")
        #expect(try fixture.run("gemini", "working", "user-prompt", conversation) == 0)
        _ = session.applyNativeHarnessMetadata(try metadata(fixture))
        #expect(session.modelSelection?.modelName == "Gemini 3 Flash")
    }

    @Test func antigravityPaneModelNeedsMatchingSourceValidLabelAndUnendedOwner() throws {
        let owner = "v1|gemini|100|1|200|300|0123456789abcdef01234567|native-thread"
        let native: [String: Any] = ["source": "gemini", "owner": owner, "model": NSNull(), "model_observed_ms": NSNull()]
        let fields = ["@holy_hook_owner_v1": owner, "@holy_model_source": "gemini", "@holy_model_label": "Gemini Pro"]
        #expect(try HolyHarnessMetadata(pane: pane(changes: fields, metadataChanges: native))?.model == "Gemini Pro")
        for label in ["", "bad\nmodel", "bad\n", "bad|model", "#{pane_id}", String(repeating: "x", count: 129)] {
            var invalid = fields
            invalid["@holy_model_label"] = label
            #expect(try HolyHarnessMetadata(pane: pane(changes: invalid, metadataChanges: native))?.model == nil)
        }
        var foreign = fields
        foreign["@holy_model_source"] = "claude"
        #expect(try HolyHarnessMetadata(pane: pane(changes: foreign, metadataChanges: native))?.model == nil)
        foreign["@holy_hook_owner_v1"] = owner + "-other"
        #expect(try HolyHarnessMetadata(pane: pane(changes: foreign, metadataChanges: native)) == nil)
        var ended = native
        ended["ended"] = true
        #expect(try HolyHarnessMetadata(pane: pane(changes: fields, metadataChanges: ended))?.model == nil)
    }

    @Test(arguments: ["SessionStart", "UserPromptSubmit"])
    func endedConversationHandsOverOnOneNativeProcess(event: String) throws {
        let fixture = try HolyHostStateTestFixture(runtime: "claude")
        defer { fixture.stop() }
        try fixture.create()
        let quote = HolyHostStateMirror.quote
        func invoke(_ lifecycle: String, _ reason: String, _ conversation: String, _ event: String, child: Bool = false) throws -> String {
            var payload = ["session_id": conversation, "hook_event_name": event, "model": "model-" + conversation]
            if child { payload["agent_id"] = "subagent" }
            let json = try #require(String(data: JSONSerialization.data(withJSONObject: payload), encoding: .utf8))
            return "printf '%s' " + quote(json) + " | " + quote(fixture.helper.path)
                + " claude " + lifecycle + " " + reason + " --native"
        }
        let readOwner = ["tmux", "-L", fixture.socket, "display-message", "-p", "-t", "fixture", "#{@holy_hook_owner_v1}"]
            .map(quote).joined(separator: " ")
        let initialOwner = fixture.root.appendingPathComponent("initial-owner")
        let script = fixture.root.appendingPathComponent("same-process-handover.sh")
        let lifecycle = event == "SessionStart" ? "idle" : "working"
        let reason = event == "SessionStart" ? "session-start" : "user-prompt"
        let body = try ["#!/bin/sh", "set -eu",
            invoke("working", "user-prompt", "C1", "UserPromptSubmit"),
            readOwner + " > " + quote(initialOwner.path),
            "if " + invoke("working", "user-prompt", "C2", "UserPromptSubmit") + "; then exit 21; fi",
            invoke("ended", "session-ended", "C1", "SessionEnd"),
            "if " + invoke("idle", "session-start", "C2", "SessionStart", child: true) + "; then exit 22; fi",
            "if " + invoke("working", "tool-complete", "C1", "PostToolUse") + "; then exit 23; fi",
            invoke(lifecycle, reason, "C2", event),
            "if " + invoke("finished", "turn-finished", "C1", "Stop") + "; then exit 24; fi",
            "if " + invoke("idle", "session-start", "C1", "SessionStart") + "; then exit 25; fi",
            "exit 0",
        ].joined(separator: "\n") + "\n"
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        try fixture.nativeHelper(script)
        let before = try String(contentsOf: initialOwner, encoding: .utf8).trimmingCharacters(in: .newlines).components(separatedBy: "|")
        let after = try fixture.option("@holy_hook_owner_v1").components(separatedBy: "|")
        try #require(before.count == 8 && after.count == 8)
        #expect(before[1 ..< 7] == after[1 ..< 7])
        #expect(after[7] == "C2")
        let wire = try #require(Data(base64Encoded: fixture.option("@holy_harness_metadata_v1")))
        let published = try #require(JSONSerialization.jsonObject(with: wire) as? [String: Any])
        #expect(published["owner"] as? String == after.joined(separator: "|"))
        #expect(published["conversation"] as? String == "C2")
        #expect(published["ended"] == nil)
        #expect(published["model"] as? String == "model-C2")
        #expect(try HolyAgentStateEnvelope(wireValue: fixture.option("@holy_agent_state_v1")).sessionID == "C2")
    }

    private func metadata(_ fixture: HolyAgentStateHelperFixture) throws -> HolyHarnessMetadata {
        let owner = try #require(fixture.register("@holy_hook_owner_v1"))
        let wire = try #require(fixture.register("@holy_harness_metadata_v1"))
        return try #require(HolyHarnessMetadata(pane: pane(changes: [
            "pid": "1", "start_time": "1", "pane_pid": "2000", "@holy_hook_owner_v1": owner,
            "@holy_harness_metadata_v1": wire, "@holy_model_label": fixture.register("@holy_model_label") ?? "",
            "@holy_model_source": fixture.register("@holy_model_source") ?? "",
        ])))
    }

    @Test func anInvalidSecondProducerMakesSessionMetadataAmbiguous() throws {
        let endpoint = HolyTmuxAgentStateEndpoint(hostID: UUID(), hostLabel: "Fixture", location: .local, socketName: "fixture")
        let valid = try pane()
        let one = try HolyAgentStateParser.parse(panes: [valid], endpoint: endpoint, observedAt: .now)
        #expect(one.values.first?.harnessMetadata?.conversationID == "native-thread")
        let invalid = try pane(changes: ["pane_id": "%2", "@holy_harness_metadata_v1": "malformed"])
        let two = try HolyAgentStateParser.parse(panes: [valid, invalid], endpoint: endpoint, observedAt: .now)
        #expect(two.values.first?.harnessMetadata == nil)
    }

    @MainActor
    @Test func nativeMetadataUpdatesExistingSessionIdentityAndMissingEvidenceBecomesUnknown() throws {
        let host = try HolyHostsTestHost.shared.get()
        let viewers = HolyHostsViewerScript()
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Native metadata fixture")
        spec.runtime = .codex
        let session = HolySession(record: .init(launchSpec: spec),
            app: try #require(host.ghostty.app), environment: viewers.environment)
        let first = try #require(HolyHarnessMetadata(pane: pane()))
        #expect(session.applyNativeHarnessMetadata(first))
        #expect(session.record.harnessSessionID == "native-thread")
        #expect(session.observedWorkingDirectory == "/fixture/project with spaces")
        #expect(session.modelSelection?.modelName == "gpt-6-astra")
        let changed = try #require(HolyHarnessMetadata(pane: pane(metadataChanges:
            ["observed_ms": 4000, "model_observed_ms": 4000, "model": "next-model"])))
        #expect(session.applyNativeHarnessMetadata(changed))
        #expect(!session.applyNativeHarnessMetadata(first))
        #expect(session.modelSelection?.modelName == "next-model")
        let afterProgress = try #require(HolyHarnessMetadata(pane: pane(metadataChanges:
            ["observed_ms": 5000, "model_observed_ms": 4000, "model": "next-model"])))
        #expect(session.applyNativeHarnessMetadata(afterProgress))
        #expect(session.modelSelection?.modelName == "next-model")
        #expect(session.record.launchSpec.recoveryIdentity == HolyRestoreIdentityEvidence(metadata: afterProgress, spec: session.record.launchSpec))
        let delayedModel = try #require(HolyHarnessMetadata(pane: pane(metadataChanges:
            ["observed_ms": 5000, "model_observed_ms": 4500, "model": "latest-model"])))
        #expect(session.applyNativeHarnessMetadata(delayedModel))
        #expect(session.modelSelection?.modelName == "latest-model")
        #expect(session.applyNativeHarnessMetadata(nil))
        #expect(session.modelSelection == nil)
        #expect(session.nativeHarnessMetadata == nil)
        #expect(session.record.harnessSessionID == "native-thread")
    }

    @Test func nativeTurnInterruptIsDistinctFromAnInterruptedTool() throws {
        let codex = try HolyAgentStateHelperFixture(runtime: "codex")
        defer { codex.remove() }
        #expect(try codex.runNative("codex", "working", "user-prompt",
            payload: ["session_id": "root", "hook_event_name": "UserPromptSubmit"]) == 0)
        #expect(try codex.runNative("codex", "idle", "interrupted",
            payload: ["session_id": "root", "hook_event_name": "Interrupt"]) == 0)
        #expect(try codex.latest().reasonCode == "interrupted")
        let claude = try HolyAgentStateHelperFixture(runtime: "claude")
        defer { claude.remove() }
        #expect(try claude.run("claude", "needs-user", "permission", "root") == 0)
        let question = try claude.latest()
        #expect(try claude.runNative("claude", "working", "tool-failed",
            payload: ["session_id": "root", "hook_event_name": "PostToolUseFailure", "is_interrupt": true]) == 0)
        #expect(try claude.latest() == question)
    }

    @Test func finishReachesDurableHistoryAfterANewerPrompt() throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: "claude")
        defer { fixture.remove() }
        let initial = try fixture.report(["claude", "working", "user-prompt", "root"])
        #expect(initial.status == 0, "\(initial.complaint)")
        let finish = try fixture.park(["claude", "finished", "turn-finished", "root"], at: .afterStateWrite)
        let finished = try fixture.latest()
        let resumed = try fixture.report(["claude", "working", "user-prompt", "root"])
        #expect(resumed.status == 0, "\(resumed.complaint)")
        let prompt = try fixture.latest()
        #expect(try finish.resume() == 0)
        #expect(try fixture.latest() == prompt)
        #expect(fixture.register("@holy_agent_last_finished_v1") == finished.wireValue)
    }

    @Test func realHelperAdmitsNativeMetadataAndRejectsStaleConversation() throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: "claude")
        defer { fixture.remove() }
        let payload: [String: Any] = ["session_id": "exact-conversation", "cwd": "/fixture/project with spaces",
            "model": "native-model", "hook_event_name": "UserPromptSubmit", "prompt": "PRIVATE PROMPT"]
        #expect(try fixture.runNative("claude", "working", "user-prompt", payload: payload) == 0)
        #expect(try fixture.latest().sessionID == "exact-conversation")
        let identity = fixture.register("@holy_harness_identity_v1")
        let wire = try #require(fixture.register("@holy_harness_metadata_v1"))
        let bytes = try #require(Data(base64Encoded: wire))
        let text = try #require(String(data: bytes, encoding: .utf8))
        #expect(text.contains("native-model"))
        #expect(!text.contains("PRIVATE PROMPT"))
        #expect(try fixture.run("claude", "finished", "turn-finished", "old-conversation") != 0)
        #expect(fixture.register("@holy_harness_identity_v1") == identity)
        #expect(try fixture.latest().lifecycle == .working)
    }

    @Test func freshUnrelatedProgressAndLateStartupCannotClearQuestion() throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: "claude")
        defer { fixture.remove() }
        #expect(try fixture.run("claude", "working", "user-prompt", "exact-conversation") == 0)
        #expect(try fixture.run("claude", "needs-user", "permission", "exact-conversation") == 0)
        let question = try fixture.latest()
        #expect(try fixture.run("claude", "working", "tool-complete", "exact-conversation") == 0)
        #expect(try fixture.run("claude", "idle", "session-start", "exact-conversation") == 0)
        #expect(try fixture.latest() == question)
        #expect(try fixture.run("claude", "working", "user-prompt", "exact-conversation") == 0)
        #expect(try fixture.latest().lifecycle == .working)
    }

    @Test func nativeOwnershipAndMetadataFixturesExecute() async throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HostLink/test_hook.py")
        let output = try await HolyMannaProcessRunner.run(.init(executablePath: "/usr/bin/python3",
            arguments: ["-B", fixture.path, "-v"], currentDirectoryPath: fixture.deletingLastPathComponent().path,
            environment: ["PATH": "/usr/bin:/bin"], stdin: nil, displayCommand: "Native hook recorded-process fixtures"), 30)
        #expect(output.exitCode == 0, "\(output.stdout)\n\(output.stderr)")
        #expect(output.stderr.contains("OK"))
    }

    @Test func exactCurrentMetadataCarriesConversationModelDirectoryAndIncarnation() throws {
        let metadata = try #require(HolyHarnessMetadata(pane: pane()))
        #expect(metadata.conversationID == "native-thread")
        #expect(metadata.model == "gpt-6-astra")
        #expect(metadata.workingDirectory == "/fixture/project with spaces")
        #expect(metadata.nativeProcessID == 300)
        #expect(metadata.identityEnvelope?.reasonCode == "identity")
        #expect(metadata.identityEnvelope?.sessionID == "native-thread")
    }

    @Test func stalePaneOrServerCannotConfirmNativeMetadata() throws {
        for (key, value) in [("pane_pid", "201"), ("pid", "101"), ("start_time", "2"),
                             ("@holy_hook_owner_v1", ""), ("pane_dead", "1")] {
            #expect(try HolyHarnessMetadata(pane: pane(changes: [key: value])) == nil)
        }
    }

    @Test func metadataRejectsMalformedAndForeignValues() throws {
        let cases: [[String: Any]] = [["conversation": "foreign"], ["source": "claude"],
            ["model": "quoted\ntext"], ["cwd": "relative"], ["observed_ms": -1], ["model_observed_ms": 3001],
            ["version": true], ["observed_ms": true], ["observed_ms": 1.5], ["effort": 42], ["ended": true]]
        for changes in cases {
            #expect(try HolyHarnessMetadata(pane: pane(metadataChanges: changes)) == nil)
        }
    }

    private func pane(changes: [String: String] = [:], metadataChanges: [String: Any] = [:]) throws -> HolyHostLinkPane {
        let owner = "v1|codex|100|1|200|300|0123456789abcdef01234567|native-thread"
        var metadata: [String: Any] = ["version": 1, "source": "codex", "conversation": "native-thread",
            "owner": owner, "observed_ms": 3000, "model_observed_ms": 2900,
            "model": "gpt-6-astra", "cwd": "/fixture/project with spaces"]
        metadata.merge(metadataChanges) { _, new in new }
        var fields = ["pid": "100", "start_time": "1", "pane_pid": "200", "pane_dead": "0",
            "socket_id": "fixture", "server_epoch": String(repeating: "a", count: 64), "session_id": "$1",
            "session_created": "1", "pane_id": "%1", "window_id": "@1", "socket_path": "/fixture/socket",
            "socket_owner": "501", "session_attached": "1", "session_windows": "1", "session_name": "fixture",
            "@holy_hook_owner_v1": owner,
            "@holy_harness_metadata_v1": try JSONSerialization.data(withJSONObject: metadata).base64EncodedString()]
        for key in ["@holy_agent_state_v1", "@holy_agent_last_finished_v1", "@holy_agent_last_used_v1",
                    "@holy_seen_v1", "pane_current_command", "window_activity", "@holy_watcher_v1", "@holy_harness_identity_v1"] {
            fields[key] = ""
        }
        fields.merge(changes) { _, new in new }
        return try HolyHostLinkPane(JSONSerialization.data(withJSONObject: fields))
    }
}
