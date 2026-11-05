import Foundation
import Testing
@testable import Ghostty

struct HolyCoordWakeTransportTests {
    @Test func verbVocabularyMatchesTheContractAndTheHelperValidator() {
        #expect(HolyCoordWakeVerb.list.arguments == ["coord", "drops", "--wake", "--json"])
        #expect(HolyCoordWakeVerb.role.arguments == ["coord", "role", "set", "overseer", "--territory", "."])
        #expect(HolyCoordWakeVerb.request(dropID: "drp-88440f5131eb", revision: 1, after: nil, evidence: nil).arguments
            == ["coord", "drop", "wake", "drp-88440f5131eb", "--revision", "1", "--json"])
        #expect(HolyCoordWakeVerb.request(dropID: "drp-88440f5131eb", revision: nil, after: "wrq-2ace20b071f9", evidence: "worker idle 10m, no ack").arguments
            == ["coord", "drop", "wake", "drp-88440f5131eb", "--after", "wrq-2ace20b071f9", "--evidence", "worker idle 10m, no ack", "--json"])
        #expect(HolyCoordWakeVerb.waiting(dropID: "drp-1", requestID: "wrq-1", reason: "session busy").arguments
            == ["coord", "drop", "wake", "drp-1", "--request", "wrq-1", "--waiting", "session busy", "--json"])
        #expect(HolyCoordWakeVerb.dispatching(dropID: "drp-1", requestID: "wrq-1", evidence: "inbox /tmp/x.sock").arguments
            == ["coord", "drop", "wake", "drp-1", "--request", "wrq-1", "--dispatching", "inbox /tmp/x.sock", "--json"])
        #expect(HolyCoordWakeVerb.outcome(dropID: "drp-1", requestID: "wrq-1", outcome: .submitted, evidence: "line written").arguments
            == ["coord", "drop", "wake", "drp-1", "--request", "wrq-1", "--outcome", "submitted", "--evidence", "line written", "--json"])
        #expect(HolyCoordWakeVerb.outcome(dropID: "drp-1", requestID: "wrq-1", outcome: .failed, evidence: "x").hostLinkArguments
            == ["verb": "outcome", "drop_id": "drp-1", "request_id": "wrq-1", "outcome": "failed", "evidence": "x"])
        #expect(HolyCoordWakeVerb.request(dropID: "drp-1", revision: 2, after: nil, evidence: nil).hostLinkArguments
            == ["verb": "request", "drop_id": "drp-1", "revision": "2"])
        #expect(HolyCoordWakeVerb.list.isRead && HolyCoordWakeVerb.role.isRead)
        #expect(!HolyCoordWakeVerb.waiting(dropID: "d", requestID: "r", reason: "x").isRead)
    }

    @Test func deliveryReceiptsMapToTheThreeOutcomesAndNothingElse() {
        #expect(HolyCoordWakeHostTransport.interpret(["status": "applied", "outcome": "submitted", "evidence": "inbox x", "sent_at_ms": "1800000000000", "delivered": "register"])
            == .submitted(evidence: "inbox x", sentAtMilliseconds: 1_800_000_000_000, deliveredToAgent: true))
        #expect(HolyCoordWakeHostTransport.interpret(["status": "submitted", "evidence": "inbox y", "delivered": ""])
            == .submitted(evidence: "inbox y", sentAtMilliseconds: nil, deliveredToAgent: false))
        #expect(HolyCoordWakeHostTransport.interpret(["status": "not_sent", "reason": "lifecycle_working"]) == .notSent(reason: "lifecycle_working"))
        #expect(HolyCoordWakeHostTransport.interpret(["status": "error", "reason": "invalid_notify_request"]) == .notSent(reason: "invalid_notify_request"))
        #expect(HolyCoordWakeHostTransport.interpret(["status": "unknown", "evidence": "inbox_send_interrupted:timeout"]) == .unknown(evidence: "inbox_send_interrupted:timeout"))
        #expect(HolyCoordWakeHostTransport.interpret([:]) == .unknown(evidence: "no receipt"))
    }

    @Test func requestFieldsCarryOnlyTypedFactsAndTheMonitorConfirmCadence() {
        let target = HolyCoordWakeDeliveryTarget(sessionID: UUID(), launchSpec: .localTmuxClientShell(title: "t", workingDirectory: "/"),
                                                 pane: "%5", runtime: .claude, expectedPID: 4242, expectedPIDStart: "Tue Nov  3 11:05:03 2026",
                                                 expectedSession: "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6",
                                                 instruction: HolyCoordWakeContract.fallbackInstruction, requestID: "wrq-1")
        let local = HolyCoordWakeHostTransport.requestFields(target, mode: "deliver", sentAtMilliseconds: nil, remote: false)
        #expect(local == ["pane": "%5", "runtime": "claude", "expected_pid": "4242", "expected_pid_start": "Tue Nov  3 11:05:03 2026",
                          "expected_session": "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6", "instruction": HolyCoordWakeContract.fallbackInstruction,
                          "request_id": "wrq-1", "mode": "deliver", "confirm_ms": "1000"])
        let remote = HolyCoordWakeHostTransport.requestFields(target, mode: "reconcile", sentAtMilliseconds: 1_800_000_000_000, remote: true)
        #expect(remote["confirm_ms"] == "750" && remote["sent_at_ms"] == "1800000000000" && remote["mode"] == "reconcile")
        #expect(HolyCoordWakeHostTransport.budget == HolyTmuxLifecycleService.defaultKillTimeout)
    }

    @Test func localDeliveryRunsTheBundledProgramAndReadsItsReceipt() async throws {
        // The runner is the seam: assert the exact invocation shape and feed a receipt back.
        let recorded = HolyCoordWakeInvocationBox()
        let transport = HolyCoordWakeHostTransport(localRunner: { invocation, timeout in
            recorded.store(invocation, timeout)
            return .init(stdout: #"{"status":"submitted","evidence":"inbox /tmp/x.sock; 264 bytes","sent_at_ms":"1800000000000","delivered":"register","contract":"holy-notify/1"}"#,
                         stderr: "", exitCode: 0)
        }, remoteTarget: { _ in throw HolyHostLinkFailure(code: "unused", stage: "test") },
           remoteMutation: { _, _, _ in throw HolyHostLinkFailure(code: "unused", stage: "test") })
        var spec = HolySessionLaunchSpec.localTmuxClientShell(title: "worker", workingDirectory: "/tmp")
        spec.tmux = .init(socketName: "holy", sessionName: "worker")
        let target = HolyCoordWakeDeliveryTarget(sessionID: UUID(), launchSpec: spec, pane: "%5", runtime: .claude, expectedPID: 4242,
                                                 expectedPIDStart: "Tue Nov  3 11:05:03 2026", expectedSession: "abc", instruction: "hello", requestID: "wrq-9")
        let result = await transport.deliver(target)
        #expect(result == .submitted(evidence: "inbox /tmp/x.sock; 264 bytes", sentAtMilliseconds: 1_800_000_000_000, deliveredToAgent: true))
        let (invocation, timeout) = try #require(recorded.take())
        #expect(invocation.executablePath == "/bin/zsh" && invocation.arguments.first == "-lc")
        #expect(timeout == HolyTmuxLifecycleService.defaultKillTimeout)
        let script = invocation.arguments[1]
        #expect(script.hasPrefix("unset TMUX TMUX_PANE TMUX_TMPDIR; exec python3 -c "))
        #expect(script.contains("notify_main()"))
        #expect(script.contains(#"\"tmux_prefix\":[\"tmux\",\"-L\",\"holy\"]"#.replacingOccurrences(of: "\\\"", with: "\"")))
        #expect(script.contains("\"request_id\":\"wrq-9\""))
        #expect(!script.contains("send-keys"))

        // A precondition from the program is nothing sent; a failed runner is unknown.
        let refusing = HolyCoordWakeHostTransport(localRunner: { _, _ in
            .init(stdout: #"{"status":"not_sent","reason":"lifecycle_working","contract":"holy-notify/1"}"#, stderr: "", exitCode: 0)
        }, remoteTarget: { _ in throw HolyHostLinkFailure(code: "unused", stage: "test") },
           remoteMutation: { _, _, _ in throw HolyHostLinkFailure(code: "unused", stage: "test") })
        #expect(await refusing.deliver(target) == .notSent(reason: "lifecycle_working"))
        let failing = HolyCoordWakeHostTransport(localRunner: { _, _ in throw HolyMannaBoardClientError.timedOut("holy notify") },
                                                remoteTarget: { _ in throw HolyHostLinkFailure(code: "unused", stage: "test") },
                                                remoteMutation: { _, _, _ in throw HolyHostLinkFailure(code: "unused", stage: "test") })
        guard case .unknown = await failing.deliver(target) else { Issue.record("a lost runner is unknown, never failed"); return }
    }

    @Test func remoteDeliveryUsesTheDurableNotifyIntentKeyedByRequest() async throws {
        let recorded = HolyCoordWakeRemoteBox()
        let transport = HolyCoordWakeHostTransport(localRunner: { _, _ in throw HolyMannaBoardClientError.localBinaryMissing },
            remoteTarget: { _ in ("studio", ["socket": "holy", "server_epoch": String(repeating: "a", count: 64), "session_id": "$3", "created": "1700000000", "uid": "501"]) },
            remoteMutation: { route, operation, key in
                recorded.store(route, operation, key)
                return .init(values: ["status": "applied", "outcome": "submitted", "evidence": "inbox remote", "sent_at_ms": "5", "delivered": ""])
            })
        var spec = HolySessionLaunchSpec.localTmuxClientShell(title: "worker", workingDirectory: "/home/erik/repo")
        spec.transport = .init(kind: .ssh, hostLabel: "Studio", sshDestination: "studio")
        spec.tmux = .init(socketName: "holy", sessionName: "worker")
        let target = HolyCoordWakeDeliveryTarget(sessionID: UUID(), launchSpec: spec, pane: "%7", runtime: .claude, expectedPID: 7, expectedPIDStart: "x",
                                                 expectedSession: "s", instruction: "i", requestID: "wrq-42")
        let result = await transport.deliver(target)
        #expect(result == .submitted(evidence: "inbox remote", sentAtMilliseconds: 5, deliveredToAgent: false))
        let (route, operation, key) = try #require(recorded.take())
        #expect(route == "studio" && key == "host_link_notify_wrq-42")
        #expect(operation.kind == .sessionNotify && operation.isMutation)
        #expect(operation.arguments["socket"] == "holy" && operation.arguments["session_id"] == "$3" && operation.arguments["pane"] == "%7")
        #expect(operation.arguments["mode"] == "deliver" && operation.arguments["request_id"] == "wrq-42")

        let refused = HolyCoordWakeHostTransport(localRunner: { _, _ in throw HolyMannaBoardClientError.localBinaryMissing },
            remoteTarget: { _ in ("studio", [:]) },
            remoteMutation: { _, _, _ in throw HolyHostLinkFailure(code: "lifecycle_needs_user", stage: "precondition") })
        #expect(await refused.deliver(target) == .notSent(reason: "lifecycle_needs_user"))
        let lost = HolyCoordWakeHostTransport(localRunner: { _, _ in throw HolyMannaBoardClientError.localBinaryMissing },
            remoteTarget: { _ in ("studio", [:]) },
            remoteMutation: { _, _, _ in throw HolyHostLinkFailure(code: "outcome_unknown", stage: "transport") })
        #expect(await lost.deliver(target) == .unknown(evidence: "host link transport: outcome_unknown"))
    }
}

final class HolyCoordWakeInvocationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: (HolyMannaProcessInvocation, TimeInterval)?
    func store(_ invocation: HolyMannaProcessInvocation, _ timeout: TimeInterval) { lock.withLock { value = (invocation, timeout) } }
    func take() -> (HolyMannaProcessInvocation, TimeInterval)? { lock.withLock { value } }
}

final class HolyCoordWakeRemoteBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: (String, HolyHostLinkOperation, String)?
    func store(_ route: String, _ operation: HolyHostLinkOperation, _ key: String) { lock.withLock { value = (route, operation, key) } }
    func take() -> (String, HolyHostLinkOperation, String)? { lock.withLock { value } }
}
