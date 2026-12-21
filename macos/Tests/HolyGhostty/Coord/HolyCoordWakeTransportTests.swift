import Foundation
import Testing
@testable import Ghostty

struct HolyCoordWakeTransportTests {
    @Test func newRuntimeWakeRefusalsNeverTouchLocalOrRemoteTransport() async {
        let transport = HolyCoordWakeHostTransport(localRunner: { _, _ in
            Issue.record("closed runtime reached local runner"); throw HolyMannaBoardClientError.localBinaryMissing
        }, remoteTarget: { _ in
            Issue.record("closed runtime reached Host Link"); throw HolyHostLinkFailure(code: "unexpected", stage: "test")
        })
        for runtime in [HolySessionRuntime.droid, .cursor, .amp] {
            for remote in [false, true] {
                var spec = HolySessionLaunchSpec.localTmuxClientShell(title: "worker", workingDirectory: "/repo")
                spec.runtime = runtime
                if remote { spec.transport = .init(kind: .ssh, sshDestination: "studio") }
                let target = HolyCoordWakeDeliveryTarget(sessionID: UUID(), launchSpec: spec, pane: "%5", runtime: runtime,
                    expectedPID: 42, expectedPIDStart: "start", expectedSession: "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6",
                    instruction: "read ledger", requestID: "wrq-1")
                #expect(await transport.deliver(target) == .notSent(reason: "\(runtime.displayName) has no supported wake delivery channel"))
                if runtime == .amp { #expect(HolyCoordWakeHostTransport.reloadSpec(for: target) == nil) }
            }
        }
    }

    @Test func futureCLICompositionPreservesFlagsAndRequiresAnExactProviderConversation() throws {
        let nativeID = "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6"
        let prompt = "read 'the ledger'; $(never-run)\nnext line"
        for (runtime, command, flags) in [
            (HolySessionRuntime.droid, "/opt/bin/droid --auto high --use-spec", ["--auto", "high", "--use-spec"]),
            (.cursor, "/opt/bin/cursor-agent --model 'gpt-6-astra[effort=high]' --mode plan", ["--model", "gpt-6-astra[effort=high]", "--mode", "plan"]),
        ] {
            var spec = HolySessionLaunchSpec.localTmuxClientShell(title: "worker", workingDirectory: "/repo")
            spec.runtime = runtime
            spec.command = command
            spec.initialInput = "old prompt"
            let reload = try #require(HolyFreshLeadFollowUp.cliReloadSpec(from: spec, runtime: runtime, sessionID: nativeID, prompt: prompt))
            let reloadCommand = try #require(reload.command)
            let argv = try #require(HolyFreshLeadLaunchPlan.shellSplit(reloadCommand))
            #expect(Array(argv.dropFirst()) == flags + ["--resume", nativeID, "--", prompt])
            #expect(reload.initialInput == nil)
            #expect(reload.transport == spec.transport && reload.tmux == spec.tmux)
            #expect(HolyFreshLeadFollowUp.cliReloadSpec(from: spec, runtime: runtime, sessionID: "session-fb3764c33308", prompt: prompt) == nil)
            spec.providerSessionID = nativeID
            #expect(HolyFreshLeadFollowUp.cliReloadSpec(from: spec, runtime: runtime, sessionID: "session-fb3764c33308", prompt: prompt) != nil)
            #expect(HolyFreshLeadFollowUp.cliReloadSpec(from: spec, runtime: runtime, sessionID: "session-000000000000", prompt: prompt) == nil)
            spec.command = command + " --unknown-setting value"
            #expect(HolyFreshLeadFollowUp.cliReloadSpec(from: spec, runtime: runtime, sessionID: nativeID, prompt: prompt) == nil)
            spec.command = command
            #expect(HolyFreshLeadFollowUp.cliReloadSpec(from: spec, runtime: runtime, sessionID: nativeID, prompt: " ") == nil)
        }
    }
    @Test func consumerDoesNotInheritNewHarnessIdentities() {
        for key in ["DROID_SESSION_ID", "FACTORY_SESSION_ID", "CURSOR_SESSION_ID", "AMP_THREAD_ID", "AMP_CURRENT_THREAD_ID"] {
            #expect(HolyCoordWakeCLILedger.strippedEnvironment.contains(key))
            let invocation = HolyCoordWakeCLILedger.localInvocation(binary: "/bin/agent-do", verb: .list,
                root: "/repo", consumer: "holy-test", processID: 42, processStart: "start")
            let index = invocation.arguments.firstIndex(of: key)
            #expect(index != nil && invocation.arguments[index! - 1] == "-u")
        }
    }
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
        let written = "send record wrq-1: frame 5f0c written to /tmp/cc-socks/88879.sock"
        #expect(HolyCoordWakeHostTransport.interpret(["status": "applied", "outcome": "submitted", "evidence": written, "sent_at_ms": "1800000000000"], delivering: true)
            == .submitted(evidence: written, sentAtMilliseconds: 1_800_000_000_000))
        #expect(HolyCoordWakeHostTransport.interpret(["status": "submitted", "evidence": written], delivering: false)
            == .submitted(evidence: written, sentAtMilliseconds: nil))
        #expect(HolyCoordWakeHostTransport.interpret(["status": "not_sent", "reason": "lifecycle_working"], delivering: true) == .notSent(reason: "lifecycle_working"))
        // A sealed record is the host's positive statement that nothing was written.
        #expect(HolyCoordWakeHostTransport.interpret(["status": "not_sent", "reason": "request_sealed_unsent", "evidence": "send record wrq-1: sealed unsent"], delivering: false)
            == .notSent(reason: "send record wrq-1: sealed unsent"))
        #expect(HolyCoordWakeHostTransport.interpret(["status": "not_applied", "reason": "request_sealed_unsent"], delivering: false) == .notSent(reason: "request_sealed_unsent"))
        // `error` is the program refusing a request before anything ran: nothing sent when
        // delivering, and nothing learned when a receipt was asked for.
        #expect(HolyCoordWakeHostTransport.interpret(["status": "error", "reason": "invalid_notify_request"], delivering: true)
            == .notSent(reason: "the delivery program refused the request: invalid_notify_request"))
        #expect(HolyCoordWakeHostTransport.interpret(["status": "error", "reason": "invalid_notify_request"], delivering: false) == .unknown(evidence: "invalid_notify_request"))
        #expect(HolyCoordWakeHostTransport.interpret(["status": "unknown", "evidence": "send record wrq-1: a delivery claimed the request"], delivering: true)
            == .unknown(evidence: "send record wrq-1: a delivery claimed the request"))
        #expect(HolyCoordWakeHostTransport.interpret([:], delivering: true) == .unknown(evidence: "no receipt"))
        // Nothing in a receipt can say the runtime or the agent read the message.
        #expect(HolyCoordWakeHostTransport.interpret(["status": "submitted", "evidence": written, "delivered": "register", "reconciled": "register"], delivering: true)
            == .submitted(evidence: written, sentAtMilliseconds: nil))
    }

    @Test func requestFieldsCarryOnlyTheReceiptsBindingAndThePinnedStore() {
        var target = HolyCoordWakeDeliveryTarget(sessionID: UUID(), launchSpec: .localTmuxClientShell(title: "t", workingDirectory: "/"),
                                                 pane: "%5", runtime: .claude, expectedPID: 4242, expectedPIDStart: "Tue Nov  3 11:05:03 2026",
                                                 expectedSession: "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6",
                                                 instruction: HolyCoordWakeContract.fallbackInstruction, requestID: "wrq-1")
        #expect(HolyCoordWakeHostTransport.deliveryFields(target)
            == ["pane": "%5", "runtime": "claude", "expected_pid": "4242", "expected_pid_start": "Tue Nov  3 11:05:03 2026",
                "expected_session": "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6", "instruction": HolyCoordWakeContract.fallbackInstruction,
                "request_id": "wrq-1", "mode": "deliver"])
        target.sendStore = "0123456789abcdef0123456789abcdef"
        #expect(HolyCoordWakeHostTransport.deliveryFields(target)["expected_store"] == "0123456789abcdef0123456789abcdef")
        // A receipt needs the request id and the store pinned before dispatch. Nothing about the
        // recipient, no timestamps, no register watch.
        #expect(HolyCoordWakeHostTransport.receiptFields(requestID: "wrq-1", sendStore: "0123456789abcdef0123456789abcdef")
            == ["mode": "receipt", "request_id": "wrq-1", "expected_store": "0123456789abcdef0123456789abcdef"])
        #expect(HolyCoordWakeHostTransport.receiptFields(requestID: "wrq-1", sendStore: nil) == ["mode": "receipt", "request_id": "wrq-1"])
        #expect(HolyCoordWakeHostTransport.budget == HolyTmuxLifecycleService.defaultKillTimeout)
    }

    @Test(arguments: [false, true]) func reloadFieldsTravelThroughTheSameLocalAndRemoteNotifyPaths(commandless: Bool) async throws {
        for runtime in [HolySessionRuntime.antigravity, .codex, .opencode] {
            for remote in [false, true] {
                var spec = HolySessionLaunchSpec.localTmuxClientShell(title: "worker", workingDirectory: "/repo")
                spec.runtime = runtime
                let commands: [HolySessionRuntime: String] = [.antigravity: "agy --model gemini-4-carbon", .codex: "codex --model gpt-6-astra",
                                                              .opencode: "opencode --standalone --auto"]
                let resumes: [HolySessionRuntime: String] = [.antigravity: "--conversation", .codex: "resume", .opencode: "--session"]
                let session = runtime == .opencode ? "ses_d8613e73effe43hu5aPKhDjRe5" : "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6"
                spec.command = commandless ? nil : commands[runtime]
                if remote { spec.transport = .init(kind: .ssh, sshDestination: "studio") }
                let target = HolyCoordWakeDeliveryTarget(sessionID: UUID(), launchSpec: spec, pane: "%5", runtime: runtime,
                    expectedPID: 4242, expectedPIDStart: "start", expectedSession: session,
                    instruction: "read the ledger", requestID: "wrq-42")
                let local = HolyCoordWakeInvocationBox()
                let remoteBox = HolyCoordWakeRemoteBox()
                let transport = HolyCoordWakeHostTransport(localRunner: { invocation, budget in
                    local.store(invocation, budget)
                    return .init(stdout: #"{"status":"submitted","evidence":"reloaded"}"#, stderr: "", exitCode: 0)
                }, remoteTarget: { _ in ("studio", ["socket": "holy"]) }, remoteMutation: { route, operation, key in
                    remoteBox.store(route, operation, key)
                    return .init(values: ["status": "applied", "evidence": "reloaded"])
                }, remoteRead: { _, _ in throw HolyHostLinkFailure(code: "unused", stage: "test") })
                #expect(await transport.deliver(target) == .submitted(evidence: "reloaded", sentAtMilliseconds: nil))
                let fields: [String: String]
                if remote {
                    let (_, operation, key) = try #require(remoteBox.take())
                    #expect(operation.kind == .sessionNotify && key == "host_link_notify_wrq-42")
                    fields = operation.arguments
                    #expect(local.take() == nil)
                } else {
                    let invocation = try #require(local.take()).0
                    let tokens = try #require(HolyFreshLeadLaunchPlan.shellSplit(invocation.arguments[1]))
                    let json = try #require(tokens.last)
                    let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
                    fields = object.compactMapValues { $0 as? String }
                    #expect(remoteBox.take() == nil)
                }
                #expect(fields["working_directory"] == "/repo")
                let remoteAntigravity = remote && runtime == .antigravity
                let bootstrap = try #require(fields[remoteAntigravity ? "antigravity_command" : "bootstrap_command"])
                if remoteAntigravity {
                    #expect(fields["bootstrap_command"] == nil)
                    #expect(!bootstrap.contains("Holy Ghostty.app"))
                } else {
                    #expect(fields["antigravity_command"] == nil)
                }
                #expect(bootstrap.contains(try #require(resumes[runtime])) && bootstrap.contains(session))
                #expect(bootstrap.contains("read the ledger"))
                #expect(!bootstrap.contains("ssh studio"))
                #expect(!bootstrap.contains("send-keys"))
            }
        }
    }

    @Test func invalidReloadInputsNeverReachEitherTransport() async {
        let transport = HolyCoordWakeHostTransport(localRunner: { _, _ in
            Issue.record("invalid reload reached local runner"); throw HolyMannaBoardClientError.localBinaryMissing
        }, remoteTarget: { _ in
            Issue.record("invalid reload reached Host Link"); throw HolyHostLinkFailure(code: "unexpected", stage: "test")
        })
        for runtime in [HolySessionRuntime.antigravity, .codex, .opencode] {
            for remote in [false, true] {
                for (directory, command) in [("relative", "codex"), ("/repo", "unsupported-runtime")] {
                    var spec = HolySessionLaunchSpec.localTmuxClientShell(title: "worker", workingDirectory: directory)
                    spec.command = command
                    if remote { spec.transport = .init(kind: .ssh, sshDestination: "studio") }
                    let target = HolyCoordWakeDeliveryTarget(sessionID: UUID(), launchSpec: spec, pane: "%5", runtime: runtime,
                        expectedPID: 1, expectedPIDStart: "start", expectedSession: "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6",
                        instruction: "read ledger", requestID: "wrq-1")
                    guard case .notSent = await transport.deliver(target) else { Issue.record("invalid reload was not refused"); continue }
                }
            }
        }
    }

    private static func localTarget() -> HolyCoordWakeDeliveryTarget {
        var spec = HolySessionLaunchSpec.localTmuxClientShell(title: "worker", workingDirectory: "/tmp")
        spec.tmux = .init(socketName: "holy", sessionName: "worker")
        return .init(sessionID: UUID(), launchSpec: spec, pane: "%5", runtime: .claude, expectedPID: 4242,
                     expectedPIDStart: "Tue Nov  3 11:05:03 2026", expectedSession: "abc", instruction: "hello", requestID: "wrq-9",
                     sendStore: "0123456789abcdef0123456789abcdef")
    }

    private static func local(_ runner: @escaping HolyCoordWakeHostTransport.LocalRunner) -> HolyCoordWakeHostTransport {
        .init(localRunner: runner,
              remoteTarget: { _ in throw HolyHostLinkFailure(code: "unused", stage: "test") },
              remoteMutation: { _, _, _ in throw HolyHostLinkFailure(code: "unused", stage: "test") },
              remoteRead: { _, _ in throw HolyHostLinkFailure(code: "unused", stage: "test") })
    }

    @Test func localDeliveryRunsTheBundledProgramAndReadsItsReceipt() async throws {
        // The runner is the seam: assert the exact invocation shape and feed a receipt back.
        let recorded = HolyCoordWakeInvocationBox()
        let transport = Self.local { invocation, timeout in
            recorded.store(invocation, timeout)
            return .init(stdout: #"{"status":"submitted","evidence":"send record wrq-9: frame written","sent_at_ms":"1800000000000","record":"written","contract":"holy-notify/2"}"#,
                         stderr: "", exitCode: 0)
        }
        let target = Self.localTarget()
        let result = await transport.deliver(target)
        #expect(result == .submitted(evidence: "send record wrq-9: frame written", sentAtMilliseconds: 1_800_000_000_000))
        let (invocation, timeout) = try #require(recorded.take())
        #expect(invocation.executablePath == "/bin/zsh" && invocation.arguments.first == "-lc")
        #expect(timeout == HolyTmuxLifecycleService.defaultKillTimeout)
        let script = invocation.arguments[1]
        #expect(script.hasPrefix("unset TMUX TMUX_PANE TMUX_TMPDIR; exec python3 -c "))
        #expect(script.contains("notify_main()"))
        #expect(script.contains(#""tmux_prefix":["tmux","-L","holy"]"#))
        #expect(script.contains(#""request_id":"wrq-9""#) && script.contains(#""mode":"deliver""#))
        #expect(script.contains(#""expected_store":"0123456789abcdef0123456789abcdef""#))
        #expect(script.contains(#""budget_ms":"\#(Int(HolyTmuxLifecycleService.defaultKillTimeout * 1000))""#))
        #expect(!script.contains("send-keys"))

        // A refusal the program itself reports is nothing sent.
        let refusing = Self.local { _, _ in
            .init(stdout: #"{"status":"not_sent","reason":"lifecycle_working","contract":"holy-notify/2"}"#, stderr: "", exitCode: 0)
        }
        #expect(await refusing.deliver(target) == .notSent(reason: "lifecycle_working"))
        let admission = Self.local { _, _ in
            .init(stdout: #"{"status":"error","reason":"invalid_notify_request","contract":"holy-notify/2"}"#, stderr: "", exitCode: 1)
        }
        #expect(await admission.deliver(target) == .notSent(reason: "the delivery program refused the request: invalid_notify_request"))
    }

    @Test func aDeliveryProcessThatLeavesNoReceiptIsUnknownWhateverItsExitStatus() async throws {
        let target = Self.localTarget()
        // The program can write the frame and then die: killed, out of memory, a traceback after
        // the socket write. A nonzero exit with no receipt is not evidence that nothing was sent.
        for (stdout, stderr, code) in [("", "Traceback (most recent call last):\n  OSError: [Errno 28] No space left on device", Int32(1)),
                                       ("", "", Int32(137)), ("", "", Int32(0)), ("not json", "", Int32(2)), (#"{"evidence":"no status"}"#, "", Int32(1))] {
            let transport = Self.local { _, _ in .init(stdout: stdout, stderr: stderr, exitCode: code) }
            let result = await transport.deliver(target)
            #expect(result == .unknown(evidence: "the delivery program exited \(code) without a receipt"), "exit \(code)")
        }
        let lost = Self.local { _, _ in throw HolyMannaBoardClientError.timedOut("holy notify") }
        guard case .unknown = await lost.deliver(target) else { Issue.record("a lost runner is unknown, never failed"); return }
    }

    @Test func receiptsAndTheStoreIdentityComeFromTheHostsSendRecordAlone() async throws {
        let recorded = HolyCoordWakeInvocationBox()
        let transport = Self.local { invocation, timeout in
            recorded.store(invocation, timeout)
            let script = invocation.arguments[1]
            if script.contains(#""mode":"store""#) {
                return .init(stdout: #"{"status":"ready","store":"0123456789abcdef0123456789abcdef","contract":"holy-notify/2"}"#, stderr: "", exitCode: 0)
            }
            return .init(stdout: #"{"status":"not_sent","reason":"request_sealed_unsent","evidence":"send record wrq-9: sealed unsent at 5 ms","record":"void"}"#, stderr: "", exitCode: 0)
        }
        #expect(await transport.sendStore(route: nil) == "0123456789abcdef0123456789abcdef")
        #expect(await transport.receipt(requestID: "wrq-9", route: nil, sendStore: "0123456789abcdef0123456789abcdef")
            == .notSent(reason: "send record wrq-9: sealed unsent at 5 ms"))
        // The request is the script's last quoted argument, after the program text.
        let script = try #require(recorded.take()).0.arguments[1]
        let argument = try #require(script.range(of: " '{", options: .backwards))
        let json = "{" + script[argument.upperBound...].dropLast()
        let request = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String])
        // The recipient is not part of a receipt: it may no longer exist.
        #expect(request == ["mode": "receipt", "request_id": "wrq-9", "expected_store": "0123456789abcdef0123456789abcdef",
                            "budget_ms": String(Int(HolyTmuxLifecycleService.defaultKillTimeout * 1000))])

        // A host that cannot answer has said nothing: no store, and an unknown receipt.
        let silent = Self.local { _, _ in .init(stdout: "", stderr: "python3: command not found", exitCode: 127) }
        #expect(await silent.sendStore(route: nil) == nil)
        #expect(await silent.receipt(requestID: "wrq-9", route: nil, sendStore: nil) == .unknown(evidence: "the host's send record for wrq-9 could not be read"))
        let failing = Self.local { _, _ in throw HolyMannaBoardClientError.timedOut("holy notify") }
        #expect(await failing.receipt(requestID: "wrq-9", route: nil, sendStore: nil) == .unknown(evidence: "the host's send record for wrq-9 could not be read"))
    }

    @Test func remoteDeliveryUsesTheDurableNotifyIntentKeyedByRequest() async throws {
        let recorded = HolyCoordWakeRemoteBox()
        let reads = HolyCoordWakeRemoteBox()
        let transport = HolyCoordWakeHostTransport(localRunner: { _, _ in throw HolyMannaBoardClientError.localBinaryMissing },
            remoteTarget: { _ in ("studio", ["socket": "holy", "server_epoch": String(repeating: "a", count: 64), "session_id": "$3", "created": "1700000000", "uid": "501"]) },
            remoteMutation: { route, operation, key in
                recorded.store(route, operation, key)
                return .init(values: ["status": "applied", "outcome": "submitted", "evidence": "send record wrq-42: frame written", "sent_at_ms": "5"])
            },
            remoteRead: { route, operation in
                reads.store(route, operation, "")
                if operation.arguments["mode"] == "store" { return .init(values: ["status": "ready", "store": "fedcba9876543210fedcba9876543210"]) }
                return .init(values: ["status": "submitted", "evidence": "send record wrq-42: frame written", "record": "written"])
            })
        var spec = HolySessionLaunchSpec.localTmuxClientShell(title: "worker", workingDirectory: "/home/operator/repo")
        spec.transport = .init(kind: .ssh, hostLabel: "Studio", sshDestination: "studio")
        spec.tmux = .init(socketName: "holy", sessionName: "worker")
        let target = HolyCoordWakeDeliveryTarget(sessionID: UUID(), launchSpec: spec, pane: "%7", runtime: .claude, expectedPID: 7, expectedPIDStart: "x",
                                                 expectedSession: "s", instruction: "i", requestID: "wrq-42", sendStore: "fedcba9876543210fedcba9876543210")
        let result = await transport.deliver(target)
        #expect(result == .submitted(evidence: "send record wrq-42: frame written", sentAtMilliseconds: 5))
        let (route, operation, key) = try #require(recorded.take())
        #expect(route == "studio" && key == "host_link_notify_wrq-42")
        #expect(operation.kind == .sessionNotify && operation.isMutation)
        #expect(operation.arguments["socket"] == "holy" && operation.arguments["session_id"] == "$3" && operation.arguments["pane"] == "%7")
        #expect(operation.arguments["mode"] == "deliver" && operation.arguments["request_id"] == "wrq-42")
        #expect(operation.arguments["expected_store"] == "fedcba9876543210fedcba9876543210")

        // The store identity and receipts are a read on that host: no session target, no mutation lane.
        #expect(await transport.sendStore(route: "studio") == "fedcba9876543210fedcba9876543210")
        #expect(await transport.receipt(requestID: "wrq-42", route: "studio", sendStore: "fedcba9876543210fedcba9876543210")
            == .submitted(evidence: "send record wrq-42: frame written", sentAtMilliseconds: nil))
        let (readRoute, read, _) = try #require(reads.take())
        #expect(readRoute == "studio" && read.kind == .sessionNotifyReceipt && !read.isMutation)
        #expect(read.arguments == ["mode": "receipt", "request_id": "wrq-42", "expected_store": "fedcba9876543210fedcba9876543210"])

        let unused: HolyCoordWakeHostTransport.RemoteRead = { _, _ in throw HolyHostLinkFailure(code: "peer_silent", stage: "transport") }
        // The helper answers `precondition` and `admission` before it opens the socket.
        let refused = HolyCoordWakeHostTransport(localRunner: { _, _ in throw HolyMannaBoardClientError.localBinaryMissing },
            remoteTarget: { _ in ("studio", [:]) },
            remoteMutation: { _, _, _ in throw HolyHostLinkFailure(code: "lifecycle_needs_user", stage: "precondition") }, remoteRead: unused)
        #expect(await refused.deliver(target) == .notSent(reason: "lifecycle_needs_user"))
        // Every other stage may follow a send: unknown, and so is a host that cannot be read.
        for stage in ["transport", "operation", "reconciliation", "replay", "cleanup"] {
            let lost = HolyCoordWakeHostTransport(localRunner: { _, _ in throw HolyMannaBoardClientError.localBinaryMissing },
                remoteTarget: { _ in ("studio", [:]) },
                remoteMutation: { _, _, _ in throw HolyHostLinkFailure(code: "outcome_unknown", stage: stage) }, remoteRead: unused)
            #expect(await lost.deliver(target) == .unknown(evidence: "host link \(stage): outcome_unknown"))
            #expect(await lost.receipt(requestID: "wrq-42", route: "studio", sendStore: nil) == .unknown(evidence: "the host's send record for wrq-42 could not be read"))
            #expect(await lost.sendStore(route: "studio") == nil)
        }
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
