import AppKit
import Foundation
import Testing
@testable import Ghostty

/// mn-061fb1: the fog reading, the Fresh Lead launch plan, the three-round
/// warm-up and its native follow-up channel. Pure tests read fixture
/// transcripts and fake transports; the store test uses a disposable
/// sleeping terminal, a fake tmux killer and a fake session opener, so no
/// harness, tmux server or socket is ever started.
@Suite(.serialized)
struct HolySessionFreshLeadTests {
    // MARK: - Fog reading

    @Test func thresholdsStayInvisibleBelow320KAndTurnAmberAtTwoCompactions() {
        let clear = HolySessionFreshnessReading(compactions: 0, contextTokens: 319_999)
        #expect(clear.level == .clear)
        #expect(clear.tagText == nil)
        let heavy = HolySessionFreshnessReading(compactions: 0, contextTokens: 320_000)
        #expect(heavy.level == .haze)
        #expect(heavy.tagText == "320K ctx")
        let once = HolySessionFreshnessReading(compactions: 1, contextTokens: 12_858)
        #expect(once.level == .haze)
        #expect(once.tagText == "1x compact")
        let fog = HolySessionFreshnessReading(compactions: 2, contextTokens: nil)
        #expect(fog.level == .fog)
        #expect(fog.tagText == "fog · 2x compact")
        #expect(HolySessionFreshnessReading(compactions: 3, contextTokens: 900_000).tagText == "fog · 3x compact")
    }

    @Test func claudeCountsCompactBoundariesAndReadsMainChainUsage() {
        var scanner = HolyTranscriptFreshnessScanner(runtime: .claude)
        scanner.consume(Data(Self.claudeTranscript.utf8))
        #expect(scanner.reading.compactions == 1)
        // The latest main-chain assistant usage after the boundary; the
        // sidechain row after it reports a subagent's own context.
        #expect(scanner.reading.contextTokens == 2 + 1_000 + 330_000)
        #expect(scanner.reading.level == .haze)
    }

    @Test func codexCountsCompactedRowsAndReadsLastTokenUsage() {
        var scanner = HolyTranscriptFreshnessScanner(runtime: .codex)
        let lines = [
            #"{"type":"session_meta","payload":{"id":"019a"}}"#,
            #"{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":250000,"cached_input_tokens":240000}}}}"#,
            #"{"type":"compacted","payload":{"message":"","window_number":2}}"#,
            #"{"type":"compacted","payload":{"message":"","window_number":3}}"#,
            #"{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":112419}}}}"#,
            #"{"type":"response_item","payload":{"type":"message","content":"the word compacted inside text"}}"#,
        ]
        scanner.consume(Data((lines.joined(separator: "\n") + "\n").utf8))
        #expect(scanner.reading.compactions == 2)
        #expect(scanner.reading.contextTokens == 112_419)
        #expect(scanner.reading.tagText == "fog · 2x compact")
    }

    @Test func antigravityCountsCheckpointsAndReadsPlannerTokens() {
        var scanner = HolyTranscriptFreshnessScanner(runtime: .antigravity)
        let lines = [
            #"{"type":"USER_INPUT","content":"CHECKPOINT is just a word here"}"#,
            #"{"type":"PLANNER_RESPONSE","model":"gemini-4-carbon-medium","input_tokens":3342,"cache_read_tokens":"151374"}"#,
            ##"{"type":"CHECKPOINT","content":"# Resuming from a compaction\n\nYou are continuing work"}"##,
        ]
        scanner.consume(Data((lines.joined(separator: "\n") + "\n").utf8))
        #expect(scanner.reading.compactions == 1)
        #expect(scanner.reading.contextTokens == 154_716)
    }

    @Test func scannerResumesAcrossChunkBoundariesWithoutDoubleCounting() {
        let data = Data(Self.claudeTranscript.utf8)
        var whole = HolyTranscriptFreshnessScanner(runtime: .claude)
        whole.consume(data)
        for split in [1, 17, data.count / 2, data.count - 1] {
            var parts = HolyTranscriptFreshnessScanner(runtime: .claude)
            parts.consume(data.prefix(split))
            parts.consume(data.dropFirst(split))
            #expect(parts.reading == whole.reading)
            #expect(parts.offset == UInt64(data.count))
        }
    }

    @Test func readerFollowsAppendsAndRestartsOnTruncation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("fresh-lead-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("transcript.jsonl")
        let boundary = #"{"type":"system","subtype":"compact_boundary","compactMetadata":{"postTokens":9000}}"# + "\n"
        try Data(boundary.utf8).write(to: file)
        let reader = HolySessionFreshnessReader(resolve: { _, _, _ in file })
        let id = "4f1c2b7e-0000-4000-8000-000000000001"

        let first = await reader.read(runtime: .claude, conversationID: id, home: directory)
        #expect(first == .init(compactions: 1, contextTokens: 9_000))

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(boundary.utf8))
        try handle.close()
        let second = await reader.read(runtime: .claude, conversationID: id, home: directory)
        #expect(second?.compactions == 2)

        try Data("{}\n".utf8).write(to: file)
        let third = await reader.read(runtime: .claude, conversationID: id, home: directory)
        #expect(third == .init(compactions: 0, contextTokens: nil))

        #expect(await reader.read(runtime: .shell, conversationID: id, home: directory) == nil)
        #expect(await reader.read(runtime: .claude, conversationID: "../escape", home: directory) == nil)
    }

    // MARK: - Prompts

    @Test func defaultRoundsAreTheWorkOrdersExactLoosePrompts() {
        let prompts = HolyFreshLeadPrompts.standard
        #expect(prompts.round1.hasPrefix("review this repo through the code, recent commits, the live manna board"))
        #expect(prompts.round1.hasSuffix("where every active lane stands right now"))
        #expect(prompts.round2.hasPrefix("explain to me what this all is, in detail,"))
        #expect(prompts.round3.hasSuffix("where we've been, where we're going, where we're at, and what's next"))
        #expect(prompts.prompt(round: 4) == nil)
        // No baton: none of the rounds carries the outgoing conversation.
        for round in 1 ... 3 {
            let text = prompts.prompt(round: round) ?? ""
            #expect(!text.localizedCaseInsensitiveContains("summary"))
            #expect(!text.localizedCaseInsensitiveContains("handoff"))
        }
    }

    @Test func overrideFileReplacesOnlyTheRoundsItNames() throws {
        let parsed = HolyFreshLeadPrompts.parse("""
        # the operator's tweaks
        round2: "say what it means, plainly"
        round3: |
          walk the board
          and the war plan
        """)
        #expect(parsed.round1 == HolyFreshLeadPrompts.round1Default)
        #expect(parsed.round2 == "say what it means, plainly")
        #expect(parsed.round3 == "walk the board\nand the war plan")
        #expect(parsed.overrideNote == nil)

        let folded = HolyFreshLeadPrompts.parse("round1: >\n  one\n  two\n")
        #expect(folded.round1 == "one two")

        let refused = HolyFreshLeadPrompts.parse("round1: mine\nbaton: carry the summary\n")
        #expect(refused == .standard.withNote(refused.overrideNote))
        #expect(refused.overrideNote?.contains("baton") == true)

        let home = FileManager.default.temporaryDirectory.appendingPathComponent("fresh-lead-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(HolyFreshLeadPrompts.load(home: home) == .standard)
        let url = home.appendingPathComponent(HolyFreshLeadPrompts.overrideRelativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("round1: 'look around'\n".utf8).write(to: url)
        #expect(HolyFreshLeadPrompts.load(home: home).round1 == "look around")
    }

    // MARK: - Launch plan

    @Test func planPinsAllRuntimesToAntigravityGemini4CarbonMediumWhileKeepingDirectoryHostAndServer() throws {
        var outgoing = HolySessionLaunchSpec.interactiveTmuxShell(title: "holy-ghostty")
        outgoing.runtime = .claude
        outgoing.tmux?.socketName = "holy"
        outgoing.tmux?.sessionName = "lead-old"
        outgoing.providerSessionID = "1bb8fff3-9d5e-4990-9e48-e2dd669eed7e"
        outgoing.transport = .init(kind: .ssh, hostLabel: "studio", sshDestination: "studio")
        let selection = HolySessionModelSelection(runtime: .claude, modelName: "claude-opus-5-5", provider: nil,
                                                  qualifier: "high", source: .nativeHook)

        let plan = try HolyFreshLeadLaunchPlan.make(runtime: .claude, launchSpec: outgoing, selection: selection,
                                                    workingDirectory: "/Users/operator/Custom-Coding/holy-ghostty")
        #expect(plan.runtime == .antigravity)
        #expect(plan.model == "gemini-4-carbon")
        #expect(plan.effort == .med)
        #expect(plan.remoteHost == "studio")

        let round1 = HolyFreshLeadPrompts.round1Default
        let spec = plan.launchSpec(executablePath: "/Users/operator/.local/bin/agy", round1: round1)
        #expect(spec.runtime == .antigravity)
        #expect(spec.isLead == true)
        #expect(spec.title == "holy-ghostty")
        #expect(spec.workingDirectory == "/Users/operator/Custom-Coding/holy-ghostty")
        #expect(spec.transport == outgoing.transport)
        #expect(spec.tmux?.socketName == "holy")
        #expect(spec.tmux?.sessionName != "lead-old")
        #expect(spec.tmux?.createIfMissing == true)
        // Zero baton: a new conversation, never the outgoing one resumed.
        #expect(spec.providerSessionID == nil)
        #expect(spec.initialInput == nil)
        let command = try #require(spec.command)
        #expect(!command.contains("1bb8fff3"))
        #expect(!command.contains("--resume"))
        #expect(command.hasPrefix("'/Users/operator/.local/bin/agy' '--model' 'gemini-4-carbon' '--effort' 'medium' '--prompt-interactive' "))
        // Round 1 is one quoted startup argument.
        #expect(command.hasSuffix("'" + round1.replacingOccurrences(of: "'", with: "'\\''") + "'"))

        // Every admitted source retains the pinned destination, not its old model or conversation.
        for sourceRuntime in HolyFreshLeadLaunchPlan.sourceRuntimes {
            var sourceSpec = HolySessionLaunchSpec.interactiveTmuxShell(title: "repo")
            sourceSpec.runtime = sourceRuntime
            sourceSpec.command = "old-runtime --model old-model --effort high"
            sourceSpec.providerSessionID = "old-conversation"
            let pinnedPlan = try HolyFreshLeadLaunchPlan.make(
                runtime: sourceRuntime, launchSpec: sourceSpec, selection: nil, workingDirectory: "/tmp/repo"
            )
            #expect(pinnedPlan.runtime == .antigravity)
            #expect(pinnedPlan.model == "gemini-4-carbon")
            #expect(pinnedPlan.effort == .med)
            let cmd = try #require(pinnedPlan.launchSpec(executablePath: "/usr/local/bin/agy", round1: "go").command)
            #expect(cmd == "'/usr/local/bin/agy' '--model' 'gemini-4-carbon' '--effort' 'medium' '--prompt-interactive' 'go'")
        }
    }

    @Test func antigravityModelParserAndBoundaryRefusalsStayIntact() {
        #expect(HolyFreshLeadLaunchPlan.sourceRuntimes == [.claude, .codex, .antigravity, .opencode, .droid, .cursor, .amp])
        #expect(HolyFreshLeadLaunchPlan.parseAntigravityModelAndEffort("gemini-4-carbon-medium").model == "gemini-4-carbon")
        #expect(HolyFreshLeadLaunchPlan.parseAntigravityModelAndEffort("gemini-4-carbon-medium").effort == "medium")
        #expect(HolyFreshLeadLaunchPlan.parseAntigravityModelAndEffort("Gemini 4 Carbon").model == "gemini-4-carbon")
        #expect(HolyFreshLeadLaunchPlan.parseAntigravityModelAndEffort("Orchestrator (Carbon)").model == "gemini-pro-orchestrator")

        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "repo")
        spec.runtime = .claude
        #expect(throws: HolyFreshLeadError.noWorkingDirectory) {
            try HolyFreshLeadLaunchPlan.make(runtime: .claude, launchSpec: spec, selection: nil, workingDirectory: nil)
        }
        #expect(throws: HolyFreshLeadError.unsupportedRuntime(.shell)) {
            try HolyFreshLeadLaunchPlan.make(runtime: .shell, launchSpec: spec, selection: nil, workingDirectory: "/tmp")
        }
        var plain = spec
        plain.tmux = nil
        #expect(throws: HolyFreshLeadError.notTmux) {
            try HolyFreshLeadLaunchPlan.make(runtime: .claude, launchSpec: plain, selection: nil, workingDirectory: "/tmp")
        }
    }

    // MARK: - Three-round warm-up

    @Test func threeRoundsFireExactlyOnceEachInOrder() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let id = UUID()
        var warmup = HolyFreshLeadWarmup(sessionID: id, prompts: .standard, launchedAt: start)
        let conversation = "4f1c2b7e-1111-4000-8000-000000000002"
        var clock = start
        func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
        func observe(_ lifecycle: HolyAgentLifecycleState, _ seconds: TimeInterval, reason: String? = nil,
                     now: TimeInterval? = nil) -> HolyFreshLeadWarmup.Step {
            clock = at(now ?? seconds)
            return warmup.observe(.init(lifecycle: lifecycle, occurredAt: at(seconds), reasonCode: reason,
                                        harnessSessionID: conversation), now: clock)
        }

        #expect(warmup.statusText == "Booting 1/3")
        // A startup identity/idle event before any work is not a finished round.
        #expect(observe(.idle, 1) == .none)
        #expect(warmup.phase == .round1Sent)
        #expect(observe(.working, 2) == .none)
        // Round 1 finished; Claude's Stop may still continue, so wait to settle.
        #expect(observe(.finished, 300) == .none)
        #expect(warmup.phase == .round2Pending)
        #expect(warmup.hold == "settling after round 1")
        let wait = warmup.settleRemaining(.init(lifecycle: .finished, occurredAt: at(300)), now: at(310))
        #expect(wait == HolyCoordWakeReadinessPolicy.runtimeIdleInterval - 10)

        let round2 = observe(.finished, 300, now: 361)
        #expect(round2 == .deliver(round: 2, prompt: HolyFreshLeadPrompts.round2Default,
                                   requestID: HolyFreshLeadWarmup.requestID(sessionID: id, round: 2, attempt: 1)))
        // While the delivery is in flight nothing fires twice.
        #expect(observe(.idle, 362) == .none)
        warmup.record(.submitted(evidence: "socket write"), now: at(363))
        #expect(warmup.phase == .round2Sent)
        #expect(warmup.statusText == "Booting 2/3")
        // The previous round's late idle notification is not round 2 finishing.
        #expect(observe(.idle, 364) == .none)
        #expect(warmup.phase == .round2Sent)
        #expect(observe(.working, 365) == .none)
        // The runtime's own idle notification settles immediately.
        let round3 = observe(.idle, 500, reason: HolyCoordWakeReadinessPolicy.runtimeIdleReasonCode)
        #expect(round3 == .deliver(round: 3, prompt: HolyFreshLeadPrompts.round3Default,
                                   requestID: HolyFreshLeadWarmup.requestID(sessionID: id, round: 3, attempt: 1)))
        warmup.record(.submitted(evidence: "socket write"), now: at(501))
        #expect(observe(.working, 502) == .none)
        #expect(observe(.finished, 700) == .none)
        #expect(warmup.phase == .completed)
        #expect(warmup.statusText == nil)
        #expect(warmup.receipts.count == 2)
        // Completed means silent forever.
        #expect(observe(.finished, 900, now: 2_000) == .none)
    }

    @Test func aFinishAfterSendCountsEvenWhenWorkingWasMissed() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var warmup = HolyFreshLeadWarmup(sessionID: UUID(), prompts: .standard, launchedAt: start)
        // A stale finish from before the launch never counts.
        _ = warmup.observe(.init(lifecycle: .finished, occurredAt: start.addingTimeInterval(-5)), now: start)
        #expect(warmup.phase == .round1Sent)
        _ = warmup.observe(.init(lifecycle: .finished, occurredAt: start.addingTimeInterval(40)), now: start.addingTimeInterval(41))
        #expect(warmup.phase == .round2Pending)
    }

    @Test func refusalsRetryWithNewRequestIDsAndUncertaintyNeverResends() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let id = UUID()
        var warmup = HolyFreshLeadWarmup(sessionID: id, prompts: .standard, launchedAt: start)
        let idle = HolyFreshLeadEvidence(lifecycle: .idle, occurredAt: start.addingTimeInterval(100),
                                         reasonCode: nil, harnessSessionID: "a")
        _ = warmup.observe(.init(lifecycle: .working, occurredAt: start.addingTimeInterval(1)), now: start)
        guard case let .deliver(_, _, first) = warmup.observe(idle, now: start.addingTimeInterval(101)) else {
            Issue.record("round 2 should be offered once round 1 settles")
            return
        }
        warmup.record(.notSent(reason: "lifecycle_working"), now: start.addingTimeInterval(102))
        #expect(warmup.statusText == "Booting 2/3 · held: lifecycle_working")
        guard case let .deliver(_, _, second) = warmup.observe(idle, now: start.addingTimeInterval(103)) else {
            Issue.record("a positive non-delivery may be retried")
            return
        }
        #expect(first != second)
        for requestID in [first, second] {
            #expect(requestID.range(of: #"\Awrq-[0-9a-f]{1,64}\z"#, options: .regularExpression) != nil)
        }
        warmup.record(.unknown(evidence: "interrupted"), now: start.addingTimeInterval(104))
        #expect(warmup.isFinished)
        #expect(warmup.observe(idle, now: start.addingTimeInterval(500)) == .none)
        #expect(warmup.statusText?.hasPrefix("Boot stopped") == true)
    }

    @Test func anotherConversationInTheSlotStopsTheWarmup() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var warmup = HolyFreshLeadWarmup(sessionID: UUID(), prompts: .standard, launchedAt: start)
        _ = warmup.observe(.init(lifecycle: .working, occurredAt: start, harnessSessionID: "4f1c2b7e-aaaa-4000-8000-000000000003"),
                           now: start)
        #expect(warmup.conversationID == "4f1c2b7e-aaaa-4000-8000-000000000003")
        let step = warmup.observe(.init(lifecycle: .finished, occurredAt: start.addingTimeInterval(500),
                                        harnessSessionID: "9e9e9e9e-bbbb-4000-8000-000000000004"),
                                  now: start.addingTimeInterval(600))
        #expect(step == .none)
        #expect(warmup.failure?.contains("another conversation") == true)
    }

    @Test func questionsAndBusyTurnsHoldWithoutSending() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var warmup = HolyFreshLeadWarmup(sessionID: UUID(), prompts: .standard, launchedAt: start)
        _ = warmup.observe(.init(lifecycle: .working, occurredAt: start), now: start)
        #expect(warmup.observe(.init(lifecycle: .needsUser, occurredAt: start.addingTimeInterval(5)), now: start) == .none)
        #expect(warmup.hold == "round 1 is waiting on you")
        _ = warmup.observe(.init(lifecycle: .finished, occurredAt: start.addingTimeInterval(10)), now: start.addingTimeInterval(11))
        #expect(warmup.observe(.init(lifecycle: .working, occurredAt: start.addingTimeInterval(20)),
                               now: start.addingTimeInterval(200)) == .none)
        #expect(warmup.hold == "busy: another turn is running")
        _ = warmup.observe(.init(lifecycle: .failed, occurredAt: start.addingTimeInterval(30)), now: start.addingTimeInterval(31))
        #expect(warmup.phase == .round2Pending)
        #expect(warmup.observe(.init(lifecycle: .ended, occurredAt: start.addingTimeInterval(40)), now: start) == .none)
        #expect(warmup.failure != nil)
    }

    // MARK: - Native follow-up channel

    @Test func followUpUsesOnlyVerifiedNativeChannels() async {
        let transport = RecordingTransport(result: .submitted(evidence: "send record wrq-1", sentAtMilliseconds: 1))
        let followUp = HolyFreshLeadFollowUp(
            probe: { _ in .init(pane: "%12", pid: 4567, pidStart: "Tue Dec  1 12:00:00 2026") },
            transport: transport,
            remoteAntigravityDeliver: { req, _ in .submitted(evidence: "remote agy \(req.requestID)") }
        )
        var local = HolySessionLaunchSpec.interactiveTmuxShell(title: "repo")
        local.tmux?.sessionName = "holy-lead-x"
        func request(_ runtime: HolySessionRuntime, spec: HolySessionLaunchSpec = local, identity: String? = "abc-123") -> HolyFreshLeadFollowUp.Request {
            .init(launchSpec: spec, runtime: runtime, harnessSessionID: identity, round: 2, prompt: "explain", requestID: "wrq-00ab")
        }

        #expect(await followUp.deliver(request(.claude)) == .submitted(evidence: "send record wrq-1"))
        let target = await transport.targets.first
        #expect(target?.pane == "%12")
        #expect(target?.expectedPID == 4567)
        #expect(target?.expectedSession == "abc-123")
        #expect(target?.instruction == "explain")
        #expect(target?.requestID == "wrq-00ab")

        // Held, never typed: Codex has no native follow-up channel yet; remote
        // Claude and remote Antigravity hold without touching a pane.
        guard case let .notSent(codexReason) = await followUp.deliver(request(.codex)) else {
            Issue.record("codex must hold")
            return
        }
        #expect(codexReason.contains("send this round yourself"))

        var remote = local
        remote.transport = .init(kind: .ssh, hostLabel: "studio", sshDestination: "studio")
        #expect(await followUp.deliver(request(.claude, spec: remote)) != .submitted(evidence: "send record wrq-1"))
        #expect(await followUp.deliver(request(.antigravity, spec: remote, identity: "a49d108a-d032-4430-aeb5-7d643eacdef3"))
            == .submitted(evidence: "remote agy wrq-00ab"))
        var invalidRemote = local
        invalidRemote.transport = .init(kind: .ssh, hostLabel: "studio", sshDestination: "")
        if case let .notSent(remoteAgyReason) = await followUp.deliver(request(.antigravity, spec: invalidRemote)) {
            #expect(remoteAgyReason.contains("SSH destination"))
        } else {
            Issue.record("remote Antigravity without SSH destination must hold")
        }
        #expect(await followUp.deliver(request(.claude, identity: nil))
            == .notSent(reason: "the fresh lead has published no conversation identity yet"))
        #expect(await transport.targets.count == 1)

        let unknown = HolyFreshLeadFollowUp(probe: { _ in .init(pane: "%1", pid: 2, pidStart: "x") },
                                            transport: RecordingTransport(result: .unknown(evidence: "interrupted")))
        #expect(await unknown.deliver(request(.claude)) == .unknown(evidence: "interrupted"))
    }

    @Test func antigravityOptionOneReloadVerifiesIdleDraftFreePaneAndPersistsSendRecord() async throws {
        let sendDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fresh-lead-sends-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: sendDir) }

        let conversation = "a49d108a-d032-4430-aeb5-7d643eacdef3"
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "holy-ghostty")
        spec.runtime = .antigravity
        spec.workingDirectory = "/tmp/repo"
        spec.tmux?.socketName = "holy"
        spec.tmux?.sessionName = "holy-lead-agy"
        spec.command = "'/Users/operator/.local/bin/agy' '--model' 'gemini-4-carbon' '--effort' 'medium' '--prompt-interactive' 'round 1'"

        let reloadSpec = try #require(
            HolyFreshLeadFollowUp.antigravityReloadSpec(from: spec, conversationID: conversation, prompt: "round 2 prompt")
        )
        #expect(reloadSpec.command == "'/Users/operator/.local/bin/agy' '--model' 'gemini-4-carbon' '--effort' 'medium' '--conversation' '\(conversation)' '--prompt-interactive' 'round 2 prompt'")

        let divider = String(repeating: "─", count: 40)
        let idleScreen = """
        Finished analyzing the repository.
        \(divider)
        >
        \(divider)
        ? for shortcuts                                 auto · Gemini 4 Carbon · medium
        """
        #expect(HolyFreshLeadFollowUp.inspectAntigravityVisibleScreen(idleScreen) == nil)

        let draftScreen = """
        \(divider)
        > wait hold on
        \(divider)
        ? for shortcuts                                 auto · Gemini 4 Carbon · medium
        """
        #expect(HolyFreshLeadFollowUp.inspectAntigravityVisibleScreen(draftScreen) == "unsent draft in prompt")

        let autoModePlaceholderScreen = """
        Finished analyzing the repository.
        \(divider)
        > Auto mode: edits & safe commands auto-approved (shift+tab to cycle)
        \(divider)
        ? for shortcuts                                 auto · Gemini 4 Carbon · medium
        """
        #expect(HolyFreshLeadFollowUp.inspectAntigravityVisibleScreen(autoModePlaceholderScreen, cursorX: 2) == nil)
        #expect(HolyFreshLeadFollowUp.inspectAntigravityVisibleScreen(autoModePlaceholderScreen, cursorX: 18) == "unsent draft in prompt")

        let tasksScreen = """
        \(divider)
        >
        \(divider)
        ? for shortcuts                auto · Gemini 4 Carbon · medium · 2 task(s) · /tasks
        """
        #expect(HolyFreshLeadFollowUp.inspectAntigravityVisibleScreen(tasksScreen) == "background tasks still running")

        let activeScreen = """
        \(divider)
        >
        \(divider)
        esc to cancel                                   auto · Gemini 4 Carbon · medium
        """
        #expect(HolyFreshLeadFollowUp.inspectAntigravityVisibleScreen(activeScreen) == "turn still running")

        let request = HolyFreshLeadFollowUp.Request(
            launchSpec: spec, runtime: .antigravity, harnessSessionID: conversation,
            round: 2, prompt: "round 2 prompt", requestID: "wrq-a49d108ad0320201"
        )

        // Copy-mode (`pane_in_mode == 1`) holds before creating any send record.
        let scrolledList = "%32\u{1F}19528\u{1F}0\u{1F}1\u{1F}v1|gemini|finished|100|tok|\(conversation)|turn-finished\u{1F}v1|gemini|idle|100|id|\(conversation)|identity\n"
        let scrolledOutcome = await HolyFreshLeadFollowUp.performAntigravityReload(
            request, expectedSession: conversation, sendRecordDirectory: sendDir,
            bootstrapBuilder: { _ in "sh -lc 'mock-agy-reload'" },
            runProcess: { _, _ in .init(stdout: scrolledList, stderr: "", exitCode: 0) }
        )
        #expect(scrolledOutcome == .notSent(reason: "pane is in scroll/copy mode"))
        #expect(!FileManager.default.fileExists(atPath: sendDir.appendingPathComponent("wrq-a49d108ad0320201.json").path))

        // Clean settled idle pane writes durable send record and runs respawn-pane -k.
        let readyList = "%32\u{1F}19528\u{1F}0\u{1F}0\u{1F}v1|gemini|finished|100|tok|\(conversation)|turn-finished\u{1F}v1|gemini|idle|100|id|\(conversation)|identity\n"
        let recorder = MockProcessRecorder(outputs: [
            .init(stdout: readyList, stderr: "", exitCode: 0),
            .init(stdout: idleScreen, stderr: "", exitCode: 0),
            .init(stdout: "", stderr: "", exitCode: 0),
        ])
        let submitted = await HolyFreshLeadFollowUp.performAntigravityReload(
            request, expectedSession: conversation, sendRecordDirectory: sendDir,
            bootstrapBuilder: { built in "sh -lc " + (built.command ?? "") },
            runProcess: { invocation, _ in await recorder.next(for: invocation) }
        )
        #expect(submitted == .submitted(evidence: "antigravity reload wrq-a49d108ad0320201 on %32"))
        let commands = await recorder.commands
        #expect(commands.count == 3)
        #expect(commands[2].contains("\"respawn-pane\" \"-k\" \"-t\" \"%32\" \"-c\" \"/tmp/repo\""))
        #expect(commands[2].contains("--conversation"))
        #expect(commands[2].contains("round 2 prompt"))

        // Duplicate request id is refused via the durable send record without touching tmux.
        let duplicate = await HolyFreshLeadFollowUp.performAntigravityReload(
            request, expectedSession: conversation, sendRecordDirectory: sendDir,
            bootstrapBuilder: { _ in "sh -lc 'mock'" },
            runProcess: { invocation, _ in await recorder.next(for: invocation) }
        )
        #expect(duplicate == .unknown(evidence: "request wrq-a49d108ad0320201 already recorded"))
        #expect(await recorder.commands.count == 3)

        // Host Link remote Antigravity reload routes over HolyHostLinkHostsAdapter.routes.perform without any controller daemon or raw /usr/bin/ssh.
        var remoteSpec = spec
        remoteSpec.transport = .init(kind: .ssh, hostLabel: "Studio", sshDestination: "operator@studio.local")
        let remoteRequest = HolyFreshLeadFollowUp.Request(
            launchSpec: remoteSpec, runtime: .antigravity, harnessSessionID: conversation,
            round: 2, prompt: "round 2 prompt", requestID: "wrq-b49d108ad0320201"
        )
        let remoteSubmitted = await HolyFreshLeadFollowUp.performRemoteAntigravityReload(
            remoteRequest, expectedSession: conversation,
            remotePerform: { route, operation in
                #expect(route == "operator@studio.local")
                #expect(operation.kind == .sessionAntigravityReload)
                #expect(operation.arguments["session_name"] == "holy-lead-agy")
                #expect(operation.arguments["expected_session"] == conversation)
                #expect(operation.arguments["round"] == "2")
                #expect(operation.arguments["antigravity_command"]?.contains("--conversation") == true)
                #expect(operation.arguments["antigravity_command"]?.contains("round 2 prompt") == true)
                #expect(operation.arguments["bootstrap_command"] == nil)
                #expect(operation.arguments["antigravity_command"]?.contains("Holy Ghostty.app") == false)
                return .init(values: ["outcome": "submitted", "evidence": "antigravity reload wrq-b49d108ad0320201 on %44"])
            }
        )
        #expect(remoteSubmitted == .submitted(evidence: "antigravity reload wrq-b49d108ad0320201 on %44"))
    }

    @Test func paneAnchorParsesOnlyOnePaneAndItsStart() {
        #expect(HolyFreshLeadFollowUp.parseAnchor("%77 88400\nMon Nov 30 08:01:00 2026\n")
            == .init(pane: "%77", pid: 88400, pidStart: "Mon Nov 30 08:01:00 2026"))
        #expect(HolyFreshLeadFollowUp.parseAnchor("%77 88400\n%78 88401\nMon Nov 30 08:01:00 2026\n") == nil)
        #expect(HolyFreshLeadFollowUp.parseAnchor("77 88400\nMon\n") == nil)
        #expect(HolyFreshLeadFollowUp.parseAnchor("%77 1\nMon\n") == nil)
        #expect(HolyFreshLeadFollowUp.parseAnchor("%77 88400\n") == nil)
    }

    // MARK: - Non-destructive launch, focus, and Lead note

    @MainActor
    @Test func freshLeadIsOfferedForEveryNewRuntimeWithoutBoardStaffingMembership() throws {
        let fixture = try FreshLeadFixture()
        defer { fixture.close() }
        for runtime in [HolySessionRuntime.droid, .cursor, .amp] {
            var spec = HolySessionLaunchSpec.localTmuxClientShell(title: runtime.displayName, workingDirectory: "/repo")
            spec.runtime = runtime
            spec.command = "/bin/sleep 60"
            spec.tmux?.createIfMissing = false
            let session = try #require(fixture.store.createSession(with: spec))
            #expect(session.displayRuntime == runtime)
            #expect(fixture.store.canOfferFreshLead(session))
        }
    }

    @MainActor
    @Test func freshLeadKeepsOutgoingSessionOpenFocusesNewLeadAndSetsLeadNote() async throws {
        let fixture = try FreshLeadFixture()
        defer { fixture.close() }
        let first = try fixture.add("First")
        let lead = try fixture.add("Lead", claude: true)
        let last = try fixture.add("Last")
        fixture.store.handleRosterSelect(lead.id)
        #expect(fixture.store.sessions.map(\.id) == [first.id, lead.id, last.id])

        var opened: HolySessionLaunchSpec?
        fixture.store.freshLead.resolveExecutable = { _, _ in "/opt/fixture/bin/claude" }
        fixture.store.freshLead.requireDirectory = { _, _ in }
        fixture.store.freshLead.openSession = { spec in
            opened = spec
            var freshSpec = spec
            freshSpec.command = "/bin/sleep 60"
            freshSpec.tmux?.createIfMissing = false
            return fixture.store.createSession(with: freshSpec)
        }
        #expect(fixture.store.canOfferFreshLead(lead))

        fixture.store.startFreshLead(replacing: lead)
        #expect(fixture.store.freshLead.isReplacing(lead.id))
        for _ in 0 ..< 200 where fixture.store.freshLead.isReplacing(lead.id) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(fixture.store.freshLead.error(for: lead.id) == nil)
        #expect(!fixture.store.freshLead.isReplacing(lead.id))
        // Outgoing session is NEVER closed or archived; operator closes it manually.
        #expect(!fixture.store.archivedSessions.contains { $0.sourceSessionID == lead.id })
        let ids = fixture.store.sessions.map(\.id)
        #expect(ids.count == 4)
        #expect(ids[0] == first.id)
        #expect(ids[1] == lead.id)
        #expect(ids[3] == last.id)
        let fresh = try #require(fixture.store.sessions.dropFirst(2).first)
        #expect(fresh.id != lead.id)
        // New Lead is immediately selected and displayed in the active pane layout.
        #expect(fixture.store.selectedSessionID == fresh.id)
        #expect(fixture.store.paneLayout.sessionIDs == [fresh.id])
        #expect(fresh.isLeadSession)
        #expect(fresh.note == HolyFreshLeadWarmup.initialSessionNote)
        #expect(fixture.store.freshLead.warmup(for: fresh.id)?.phase == .round1Sent)

        let spec = try #require(opened)
        #expect(spec.runtime == .antigravity)
        #expect(spec.note == HolyFreshLeadWarmup.initialSessionNote)
        #expect(spec.workingDirectory == fixture.directory)
        #expect(spec.command?.contains("'--model' 'gemini-4-carbon' '--effort' 'medium'") == true)
        #expect(spec.command?.contains(HolyFreshLeadPrompts.round1Default.prefix(40)) == true)
    }

    @MainActor
    @Test(arguments: [true, false])
    func freshLeadTransfersOnlyOutgoingLeadPartnersAfterSuccessfulOpen(outgoingIsLead: Bool) async throws {
        let fixture = try FreshLeadFixture()
        defer { fixture.close() }
        let outgoing = try fixture.add("Outgoing", claude: true)
        let sibling = try fixture.add("Sibling", claude: true)
        fixture.store.setLead(sibling, true)
        fixture.store.setLead(outgoing, outgoingIsLead)
        let oldToken = HolyLeadParentage.token(for: outgoing)
        let siblingToken = HolyLeadParentage.token(for: sibling)
        let partnered = try fixture.add("Partnered")
        let legacy = try fixture.add("Legacy")
        let untagged = try fixture.add("Untagged")
        let siblingWorker = try fixture.add("Sibling worker")
        let unassigned = try fixture.add("Unassigned")
        for worker in [partnered, legacy, untagged, siblingWorker, unassigned] {
            fixture.store.setNote(worker, to: "mn-123456")
        }
        fixture.store.setParentLead(oldToken, for: partnered.id)
        fixture.store.setParentLead(outgoing.id.uuidString, for: legacy.id)
        fixture.store.setParentLead(siblingToken, for: siblingWorker.id)
        fixture.store.setParentLead("none", for: unassigned.id)
        // Latest agent evidence, rather than focus, owns the untagged worker.
        #expect(outgoing.applyAgentStateEnvelope(try HolyAgentStateEnvelope(
            source: "claude", lifecycle: .working, occurredAt: .now,
            eventToken: "outgoing-working", sessionID: UUID().uuidString.lowercased()
        )))
        let expectedPartners = Set([partnered.id, legacy.id, untagged.id])
        if outgoingIsLead {
            #expect(Set(HolyLeadParentage(fixture.store.sessions).workersByLead[outgoing.id, default: []].map(\.id))
                    == expectedPartners)
        }
        fixture.store.freshLead.resolveExecutable = { _, _ in "/opt/fixture/bin/antigravity" }
        fixture.store.freshLead.requireDirectory = { _, _ in }
        var openedID: UUID?
        fixture.store.freshLead.openSession = { spec in
            // No metadata is changed until a replacement actually exists.
            #expect(partnered.parentLead == oldToken)
            #expect(legacy.parentLead == outgoing.id.uuidString)
            #expect(untagged.parentLead == nil)
            var spec = spec
            spec.command = "/bin/sleep 60"
            spec.tmux?.createIfMissing = false
            let fresh = fixture.store.createSession(with: spec)
            openedID = fresh?.id
            return fresh
        }
        fixture.store.startFreshLead(replacing: outgoing)
        for _ in 0..<200 where fixture.store.freshLead.isReplacing(outgoing.id) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!fixture.store.freshLead.isReplacing(outgoing.id))
        #expect(fixture.store.freshLead.error(for: outgoing.id) == nil)
        let fresh = try #require(fixture.store.sessions.first { $0.id == openedID })
        let freshToken = try #require(HolyLeadParentage.stationToken(for: fresh))
        #expect(HolyLeadParentage.token(for: fresh) == freshToken)
        #expect(freshToken != oldToken)
        #expect(fixture.store.sessions.contains { $0 === outgoing })
        #expect(outgoing.isLeadSession == outgoingIsLead, "The operator retains control of the outgoing Lead role")
        #expect(!fixture.store.archivedSessions.contains { $0.sourceSessionID == outgoing.id })
        let ids = fixture.store.sessions.map(\.id)
        let outgoingIndex = try #require(ids.firstIndex(of: outgoing.id))
        #expect(ids[outgoingIndex + 1] == fresh.id)
        if outgoingIsLead {
            for worker in [partnered, legacy, untagged] {
                #expect(worker.parentLead == freshToken)
                #expect(worker.record.launchSpec.parentLeadUpdatedAtMilliseconds != nil)
            }
            #expect(Set(HolyLeadParentage(fixture.store.sessions).workersByLead[fresh.id, default: []].map(\.id))
                    == expectedPartners)
        } else {
            #expect(partnered.parentLead == oldToken)
            #expect(legacy.parentLead == outgoing.id.uuidString)
            #expect(untagged.parentLead == nil)
        }
        #expect(siblingWorker.parentLead == siblingToken)
        #expect(unassigned.parentLead == "none")
    }

    @MainActor
    @Test func failedLaunchLeavesCurrentSessionOpenAndReportsInlineError() async throws {
        let fixture = try FreshLeadFixture()
        defer { fixture.close() }
        let lead = try fixture.add("Lead", claude: true)
        fixture.store.setLead(lead, true)
        let worker = try fixture.add("Worker")
        fixture.store.setNote(worker, to: "mn-123456")
        let parent = HolyLeadParentage.token(for: lead)
        fixture.store.setParentLead(parent, for: worker.id)
        let stamp = worker.record.launchSpec.parentLeadUpdatedAtMilliseconds
        fixture.store.freshLead.resolveExecutable = { _, _ in "/opt/fixture/bin/claude" }
        fixture.store.freshLead.requireDirectory = { _, _ in }
        fixture.store.freshLead.openSession = { _ in nil }

        fixture.store.startFreshLead(replacing: lead)
        for _ in 0 ..< 200 where fixture.store.freshLead.isReplacing(lead.id) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(fixture.store.sessions.contains { $0.id == lead.id })
        #expect(lead.isLeadSession)
        #expect(worker.parentLead == parent)
        #expect(worker.record.launchSpec.parentLeadUpdatedAtMilliseconds == stamp)
        #expect(fixture.store.freshLead.error(for: lead.id)?.contains("left untouched") == true)
    }

    @MainActor
    @Test func lifecycleEnvelopesDriveRoundTwoThroughTheNativeChannelOnce() async throws {
        let fixture = try FreshLeadFixture()
        defer { fixture.close() }
        let transport = RecordingTransport(result: .submitted(evidence: "send record", sentAtMilliseconds: 1))
        fixture.store.freshLead.followUp = HolyFreshLeadFollowUp(
            probe: { _ in .init(pane: "%41", pid: 4141, pidStart: "Tue Dec  1 12:00:00 2026") }, transport: transport
        )
        fixture.store.freshLead.track(fixture.store.$sessions)
        let fresh = try fixture.add("Fresh", claude: true)
        fixture.store.freshLead.beginWarmup(for: fresh, prompts: .standard)
        let conversation = "4f1c2b7e-cccc-4000-8000-000000000005"
        let base = Int64(Date().timeIntervalSince1970 * 1_000)
        func publish(_ lifecycle: HolyAgentLifecycleState, _ offset: Int64, reason: String? = nil) async throws {
            let envelope = try HolyAgentStateEnvelope(
                source: HolyAgentStateSource.claude, lifecycle: lifecycle, occurredAtMilliseconds: base + offset,
                eventToken: "\(base + offset)-fixture", sessionID: conversation, reasonCode: reason
            )
            fresh.applyAgentStateEnvelope(envelope, observedAt: Date(timeIntervalSince1970: TimeInterval(base + offset) / 1_000))
            for _ in 0 ..< 20 { await Task.yield() }
        }

        try await publish(.working, 100)
        try await publish(.finished, 200)
        #expect(fixture.store.freshLead.warmup(for: fresh.id)?.phase == .round2Pending)
        try await publish(.idle, 300, reason: HolyCoordWakeReadinessPolicy.runtimeIdleReasonCode)
        for _ in 0 ..< 200 where fixture.store.freshLead.warmup(for: fresh.id)?.phase != .round2Sent {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(fixture.store.freshLead.warmup(for: fresh.id)?.phase == .round2Sent)
        let targets = await transport.targets
        #expect(targets.count == 1)
        #expect(targets.first?.instruction == HolyFreshLeadPrompts.round2Default)
        #expect(targets.first?.expectedSession == conversation)
        #expect(targets.first?.pane == "%41")
        // Another idle after the send is not round 2 running; nothing resends.
        try await publish(.idle, 400, reason: HolyCoordWakeReadinessPolicy.runtimeIdleReasonCode)
        #expect(await transport.targets.count == 1)
    }

    @MainActor
    @Test func shellStartedAntigravityLeadResolvesLiveDirectoryAndRunsThreeRounds() async throws {
        let fixture = try FreshLeadFixture()
        defer { fixture.close() }

        var spec = HolySessionLaunchSpec.interactiveShell(title: "Shell AGY")
        spec.runtime = .antigravity
        spec.command = nil
        spec.workingDirectory = nil
        spec.tmux = .init(socketName: "holy-fresh-lead-test-\(UUID().uuidString.lowercased())",
                          sessionName: "fresh-lead-agy", createIfMissing: false)
        let lead = try #require(fixture.store.createSession(with: spec))

        fixture.store.freshLead.resolvePaneWorkingDirectory = { _ in fixture.directory }
        fixture.store.freshLead.resolveExecutable = { _, _ in "/Users/operator/.local/bin/agy" }
        fixture.store.freshLead.requireDirectory = { _, _ in }

        // If Antigravity preflight fails, the outgoing lead is NOT closed.
        fixture.store.freshLead.requireAntigravityReady = { _, _, _, _ in
            throw HolyFreshLeadError.killFailed("MCP enabled")
        }
        fixture.store.startFreshLead(replacing: lead)
        for _ in 0 ..< 200 where fixture.store.freshLead.isReplacing(lead.id) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(fixture.store.sessions.contains { $0.id == lead.id })
        #expect(fixture.store.freshLead.error(for: lead.id)?.contains("MCP enabled") == true)

        // With preflight ready, replacement succeeds and Rounds 2-3 deliver via Always-Terminal Reload.
        var openedSpec: HolySessionLaunchSpec?
        let reloads = AntigravityReloadRecorder()
        fixture.store.freshLead.requireAntigravityReady = { _, _, _, _ in }
        fixture.store.freshLead.followUp = HolyFreshLeadFollowUp(
            antigravityDeliver: { request, session in
                await reloads.record(request: request, session: session)
                return .submitted(evidence: "reload \(request.round)")
            }
        )
        fixture.store.freshLead.track(fixture.store.$sessions)
        fixture.store.freshLead.openSession = { built in
            openedSpec = built
            var freshSpec = built
            freshSpec.tmux?.createIfMissing = false
            return fixture.store.createSession(with: freshSpec)
        }

        fixture.store.startFreshLead(replacing: lead)
        for _ in 0 ..< 200 where fixture.store.freshLead.isReplacing(lead.id) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(fixture.store.freshLead.error(for: lead.id) == nil)
        #expect(openedSpec?.workingDirectory == fixture.directory)
        #expect(openedSpec?.command?.hasPrefix("'/Users/operator/.local/bin/agy' '--model' 'gemini-4-carbon' '--effort' 'medium' '--prompt-interactive'") == true)

        let fresh = try #require(fixture.store.sessions.last)
        #expect(fixture.store.selectedSessionID == fresh.id)
        #expect(fresh.isLeadSession)
        #expect(fresh.note == HolyFreshLeadWarmup.initialSessionNote)

        // Warmup state persists to disk across coordinator restarts.
        let reloaded = HolyFreshLeadCoordinator(home: fixture.homeURL)
        #expect(reloaded.warmup(for: fresh.id)?.phase == .round1Sent)

        let conversation = "a49d108a-d032-4430-aeb5-7d643eacdef3"
        let base = Int64(Date().timeIntervalSince1970 * 1_000)
        func publishAgy(_ lifecycle: HolyAgentLifecycleState, _ offset: Int64, reason: String? = nil) async throws {
            let envelope = try HolyAgentStateEnvelope(
                source: "gemini", lifecycle: lifecycle, occurredAtMilliseconds: base + offset,
                eventToken: "\(base + offset)-agy", sessionID: conversation, reasonCode: reason
            )
            fresh.applyAgentStateEnvelope(envelope, observedAt: Date(timeIntervalSince1970: TimeInterval(base + offset) / 1_000))
            for _ in 0 ..< 20 { await Task.yield() }
        }

        try await publishAgy(.working, 100)
        try await publishAgy(.idle, 200, reason: HolyCoordWakeReadinessPolicy.runtimeIdleReasonCode)
        for _ in 0 ..< 200 where fixture.store.freshLead.warmup(for: fresh.id)?.phase != .round2Sent {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(fresh.note == "Round 2/3 · vision")
        try await publishAgy(.working, 300)
        try await publishAgy(.idle, 400, reason: HolyCoordWakeReadinessPolicy.runtimeIdleReasonCode)
        for _ in 0 ..< 200 where fixture.store.freshLead.warmup(for: fresh.id)?.phase != .round3Sent {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(fresh.note == "Round 3/3 · war plan")
        try await publishAgy(.working, 500)
        try await publishAgy(.finished, 600, reason: "turn-finished")
        #expect(fixture.store.freshLead.warmup(for: fresh.id)?.phase == .completed)
        #expect(fresh.note == nil)
        #expect(fresh.isLeadSession)
        let deliveredRounds = await reloads.rounds
        #expect(deliveredRounds == [2, 3])
    }

    @MainActor
    @Test func markAndUnmarkAsLeadClearsRedundantLeadNoteAndOverridesDefaults() throws {
        let fixture = try FreshLeadFixture()
        defer { fixture.close() }
        let row = try fixture.add("Acme Run", claude: true)
        #expect(!row.isLeadSession)

        // Legacy "lead" note activates Lead styling; clicking Mark as Lead persists
        // isLead = true and clears the redundant bare "lead" note in one step.
        fixture.store.setNote(row, to: "lead")
        #expect(row.isLeadSession)
        fixture.store.setLead(row, true)
        #expect(row.isLeadSession)
        #expect(row.record.launchSpec.isLead == true)
        #expect(row.note == nil)

        // Real notes stay intact when toggling Mark as Lead / Unmark as Lead.
        fixture.store.setNote(row, to: "Q4 rollout")
        #expect(row.isLeadSession)
        fixture.store.setLead(row, false)
        #expect(!row.isLeadSession)
        #expect(row.record.launchSpec.isLead == false)
        #expect(row.note == "Q4 rollout")
    }

    @Test func manualLeadToggleMergesAcrossHostsAndPublishesLegacyLocalLeads() {
        // 1. Neither host touched Lead: isLead stays nil so legacy objective/note fallback works.
        let untouched = HolySessionLaunchSpec.interactiveTmuxShell(title: "Worker")
        let keepNil = HolyTmuxSessionMetadataMerge.resolve(untouched, from: .empty)
        #expect(keepNil.launchSpec.isLead == nil)
        #expect(keepNil.launchSpec.leadUpdatedAtMilliseconds == nil)
        #expect(!keepNil.fieldsToPublish.contains(.lead))

        // 2. Pre-upgrade local Lead (isLead == true, stamp == nil) publishes to an empty remote tmux session.
        var legacyLocal = untouched
        legacyLocal.isLead = true
        let publishLegacy = HolyTmuxSessionMetadataMerge.resolve(legacyLocal, from: .empty)
        #expect(publishLegacy.launchSpec.isLead == true)
        #expect(publishLegacy.fieldsToPublish == [.lead])

        // 3. Remote Studio marks a session as Lead; MacBook adopts it via @holy_lead_v1 / @holy_lead_updated_at_v1.
        let remoteMarked = HolyTmuxSessionMetadataCodec.decodeSnapshot(
            encodedNote: "", noteUpdatedAt: "",
            todayPin: "", todayPinUpdatedAt: "",
            lead: "1", leadUpdatedAt: "1796250000123"
        )
        let adoptedOnMacBook = HolyTmuxSessionMetadataMerge.resolve(untouched, from: remoteMarked)
        #expect(adoptedOnMacBook.launchSpec.isLead == true)
        #expect(adoptedOnMacBook.launchSpec.leadUpdatedAtMilliseconds == 1_796_250_000_123)

        // 4. Newer Unmark on MacBook wins over older remote Lead, and vice-versa.
        var unmarkedNewer = adoptedOnMacBook.launchSpec
        unmarkedNewer.isLead = false
        unmarkedNewer.leadUpdatedAtMilliseconds = 1_796_250_000_999
        let pushUnmark = HolyTmuxSessionMetadataMerge.resolve(unmarkedNewer, from: remoteMarked)
        #expect(pushUnmark.launchSpec.isLead == false)
        #expect(pushUnmark.fieldsToPublish.contains(.lead))

        let remoteReMarked = HolyTmuxSessionMetadataCodec.decodeSnapshot(
            encodedNote: "", noteUpdatedAt: "",
            todayPin: "", todayPinUpdatedAt: "",
            lead: "1", leadUpdatedAt: "1796250002000"
        )
        let pullReMark = HolyTmuxSessionMetadataMerge.resolve(unmarkedNewer, from: remoteReMarked)
        #expect(pullReMark.launchSpec.isLead == true)
        #expect(pullReMark.launchSpec.leadUpdatedAtMilliseconds == 1_796_250_002_000)
    }

    @MainActor
    @Test func remoteSessionsCoalesceAndDisplayCompactionAndFogReadings() async throws {
        let fixture = try FreshLeadFixture()
        defer { fixture.close() }

        let agyConversation = "22222222-2222-4222-8222-222222222222"
        let recorder = RemoteFreshnessBatchRecorder(responses: [
            "claude|conv-claude-1": .init(compactions: 2, contextTokens: 148_000),
            "antigravity|\(agyConversation)": .init(compactions: 1, contextTokens: 210_000),
        ])
        fixture.store.freshLead.readRemoteFreshness = { route, queries in
            await recorder.fetch(route: route, queries: queries)
        }
        fixture.store.freshLead.track(fixture.store.$sessions)

        var specA = HolySessionLaunchSpec.interactiveShell(title: "Studio Claude Lead")
        specA.runtime = .claude
        specA.command = "/bin/sleep 60"
        specA.transport = .init(kind: .ssh, hostLabel: "Studio", sshDestination: "operator@studio.local")
        specA.tmux = .init(socketName: "holy", sessionName: "studio-lead-a", createIfMissing: false)

        var specB = HolySessionLaunchSpec.interactiveShell(title: "Studio Antigravity Lead")
        specB.runtime = .antigravity
        specB.command = "/bin/sleep 60"
        specB.transport = .init(kind: .ssh, hostLabel: "Studio", sshDestination: "operator@studio.local")
        specB.tmux = .init(socketName: "holy", sessionName: "studio-lead-b", createIfMissing: false)

        let rowA = try #require(fixture.store.createSession(with: specA))
        let rowB = try #require(fixture.store.createSession(with: specB))

        // Bind harness conversation IDs (including late identity arrival without lifecycle change).
        #expect(rowA.captureHarnessSessionIdentity(from: try .init(
            source: "claude", lifecycle: .idle,
            occurredAt: Date(), eventToken: "e1", sessionID: "conv-claude-1", reasonCode: "idle_prompt"
        )))
        #expect(rowB.captureHarnessSessionIdentity(from: try .init(
            source: "gemini", lifecycle: .idle,
            occurredAt: Date(), eventToken: "e2", sessionID: agyConversation, reasonCode: "idle_prompt"
        )))

        for _ in 0 ..< 40 {
            if fixture.store.freshLead.reading(for: rowA.id) != nil,
               fixture.store.freshLead.reading(for: rowB.id) != nil {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        let readingA = try #require(fixture.store.freshLead.reading(for: rowA.id))
        #expect(readingA.level == .fog)
        #expect(readingA.tagText == "fog · 2x compact")

        let readingB = try #require(fixture.store.freshLead.reading(for: rowB.id))
        #expect(readingB.level == .haze)
        #expect(readingB.tagText == "1x compact")

        let calls = await recorder.calls
        #expect(!calls.isEmpty)
        #expect(calls.allSatisfy { $0.route == "operator@studio.local" })
    }

    @MainActor
    @Test func promotedShellSessionInfersAgentRuntimeReadsFogAndOffersFreshLead() async throws {
        let fixture = try FreshLeadFixture()
        defer { fixture.close() }

        let agyConversation = "33333333-3333-4333-8333-333333333333"
        let recorder = RemoteFreshnessBatchRecorder(responses: [
            "antigravity|\(agyConversation)": .init(compactions: 2, contextTokens: 190_000),
        ])
        fixture.store.freshLead.readRemoteFreshness = { route, queries in
            await recorder.fetch(route: route, queries: queries)
        }
        fixture.store.freshLead.track(fixture.store.$sessions)

        var shellSpec = HolySessionLaunchSpec.interactiveShell(title: "Shell Promoted To Lead")
        shellSpec.runtime = .shell
        shellSpec.command = "/bin/sleep 60"
        shellSpec.workingDirectory = "/Users/operator/Custom-Coding/holy-ghostty"
        shellSpec.transport = .init(kind: .ssh, hostLabel: "Studio", sshDestination: "operator@studio.local")
        shellSpec.tmux = .init(socketName: "holy", sessionName: "holy-shell-42", createIfMissing: false)

        let session = try #require(fixture.store.createSession(with: shellSpec))
        #expect(session.displayRuntime == .shell)
        #expect(!fixture.store.canOfferFreshLead(session))

        // Promoting via `... -> Mark as Lead` immediately enables Fresh Lead even on a shell launchSpec.
        fixture.store.setLead(session, true)
        #expect(session.isLeadSession)
        #expect(fixture.store.canOfferFreshLead(session))
        let plan = try HolyFreshLeadLaunchPlan.make(
            runtime: session.displayRuntime, launchSpec: session.record.launchSpec,
            selection: nil, workingDirectory: session.workingDirectory, isLead: session.isLeadSession
        )
        #expect(plan.runtime == .antigravity)

        // When native harness identity arrives inside that shell pane, displayRuntime resolves and fog loads.
        #expect(session.captureHarnessSessionIdentity(from: try .init(
            source: "gemini", lifecycle: .idle,
            occurredAt: Date(), eventToken: "e3", sessionID: agyConversation, reasonCode: "idle_prompt"
        )))
        #expect(session.displayRuntime == .antigravity)

        for _ in 0 ..< 40 where fixture.store.freshLead.reading(for: session.id) == nil {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        let reading = try #require(fixture.store.freshLead.reading(for: session.id))
        #expect(reading.level == .fog)
        #expect(reading.tagText == "fog · 2x compact")
    }

    @MainActor
    @Test func newPullDownMenuIncludesNewLeadInFolderAndBootsThreeRoundWarmup() async throws {
        let fixture = try FreshLeadFixture()
        defer { fixture.close() }

        let menu = HolySessionMenuBuilder.makeNewPullDownMenu(from: fixture.store)
        #expect(menu.items.contains { $0.title == "New Lead in Folder…" })

        let projectDir = fixture.homeURL.appendingPathComponent("Custom-Coding/acme-chatv2.1", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)

        fixture.store.freshLead.resolveExecutable = { runtime, _ in
            #expect(runtime == .antigravity)
            return "/usr/local/bin/agy"
        }
        fixture.store.freshLead.requireDirectory = { path, _ in
            #expect(path == projectDir.path)
        }
        fixture.store.freshLead.requireAntigravityReady = { _, _, _, _ in }
        fixture.store.freshLead.openSession = { spec in
            #expect(spec.tmux?.socketName == HolySessionTmuxSpec.defaultSocketName)
            #expect(spec.tmux?.createIfMissing == true)
            var isolated = spec
            isolated.tmux = nil
            isolated.command = "/bin/sleep 60"
            return fixture.store.createSession(with: isolated)
        }
        fixture.store.freshLead.track(fixture.store.$sessions)

        fixture.store.startNewLead(inDirectory: projectDir.path)

        for _ in 0 ..< 40 where fixture.store.sessions.isEmpty {
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        let created = try #require(fixture.store.sessions.first)
        #expect(created.title == "acme-chatv2.1")
        #expect(created.isLeadSession)
        #expect(created.isFocused)
        #expect(created.displayRuntime == .antigravity)
        #expect(created.workingDirectory == projectDir.path)
        #expect(fixture.store.selectedSessionID == created.id)
        #expect(created.note == HolyFreshLeadWarmup.initialSessionNote)
        let warmup = try #require(fixture.store.freshLead.warmup(for: created.id))
        #expect(warmup.round == 1)
        #expect(warmup.phase == .round1Sent)
        #expect(warmup.settleInterval == HolyFreshLeadWarmup.antigravitySettleInterval)
    }

    @MainActor
    @Test func atomicMoveSessionAndInstanceRebindKeepWarmupAliveAcrossRosterMovesAndReattach() async throws {
        let fixture = try FreshLeadFixture()
        defer { fixture.close() }

        let reloads = AntigravityReloadRecorder()
        fixture.store.freshLead.followUp = HolyFreshLeadFollowUp(
            remoteAntigravityDeliver: { request, session in
                await reloads.record(request: request, session: session)
                return .submitted(evidence: "remote reload \(request.round)")
            }
        )
        fixture.store.freshLead.track(fixture.store.$sessions)

        let neighbor = try fixture.add("Neighbor")
        var remoteSpec = HolySessionLaunchSpec.interactiveShell(title: "Studio Lead")
        remoteSpec.runtime = .antigravity
        remoteSpec.command = "/bin/sleep 60"
        remoteSpec.workingDirectory = "/Users/operator/Custom-Coding/acme-platform"
        remoteSpec.transport = .init(kind: .ssh, hostLabel: "Studio", sshDestination: "operator@studio.local")
        remoteSpec.tmux = .init(socketName: "holy", sessionName: "holy-lead-remote", createIfMissing: false)
        let original = try #require(fixture.store.createSession(with: remoteSpec))
        fixture.store.freshLead.beginWarmup(for: original, prompts: .standard, runtime: .antigravity)

        // Atomic moveSession must never drop the session from `sessions` mid-move.
        fixture.store.moveSession(original.id, to: neighbor.id)
        #expect(fixture.store.freshLead.warmup(for: original.id)?.phase == .round1Sent)

        // Simulate remote SSH reattach replacing the HolySession object with a new instance carrying the same UUID.
        let rawApp = try #require(fixture.ghostty.app)
        let replacement = HolySession(record: original.record, app: rawApp, deferRemoteAttachment: true)
        fixture.store.freshLead.sessionsChanged([replacement, neighbor])

        let conversation = "a49d108a-d032-4430-aeb5-7d643eacdef3"
        let base = Int64(Date().timeIntervalSince1970 * 1_000)
        let workingEnvelope = try HolyAgentStateEnvelope(
            source: "gemini", lifecycle: .working, occurredAtMilliseconds: base + 100,
            eventToken: "r1", sessionID: conversation, reasonCode: "turn-started"
        )
        replacement.applyAgentStateEnvelope(
            workingEnvelope,
            observedAt: Date(timeIntervalSince1970: TimeInterval(base + 100) / 1_000)
        )
        for _ in 0 ..< 10 { await Task.yield() }
        let idleEnvelope = try HolyAgentStateEnvelope(
            source: "gemini", lifecycle: .idle, occurredAtMilliseconds: base + 200,
            eventToken: "r2", sessionID: conversation, reasonCode: HolyCoordWakeReadinessPolicy.runtimeIdleReasonCode
        )
        replacement.applyAgentStateEnvelope(
            idleEnvelope,
            observedAt: Date(timeIntervalSince1970: TimeInterval(base + 200) / 1_000)
        )
        for _ in 0 ..< 200 where fixture.store.freshLead.warmup(for: replacement.id)?.phase != .round2Sent {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(fixture.store.freshLead.warmup(for: replacement.id)?.phase == .round2Sent)
        #expect(await reloads.rounds == [2])
    }

    // MARK: - Fixtures

    static let claudeTranscript = [
        #"{"type":"user","sessionId":"s","message":{"role":"user","content":"hi"}}"#,
        #"{"type":"assistant","sessionId":"s","isSidechain":false,"message":{"usage":{"input_tokens":5,"cache_creation_input_tokens":200000,"cache_read_input_tokens":151000}}}"#,
        #"{"type":"system","subtype":"compact_boundary","content":"Conversation compacted","compactMetadata":{"trigger":"auto","preTokens":351592,"postTokens":12858}}"#,
        #"{"type":"assistant","sessionId":"s","isSidechain":false,"message":{"usage":{"input_tokens":2,"cache_creation_input_tokens":1000,"cache_read_input_tokens":330000}}}"#,
        #"{"type":"assistant","sessionId":"s","isSidechain":true,"message":{"usage":{"input_tokens":9,"cache_creation_input_tokens":9,"cache_read_input_tokens":9}}}"#,
        #"{"type":"user","sessionId":"s","message":{"content":"the words compact_boundary and usage inside prose"}}"#,
    ].joined(separator: "\n") + "\n"
}

private actor RemoteFreshnessBatchRecorder {
    let responses: [String: HolySessionFreshnessReading]
    private(set) var calls: [(route: String, keys: [String])] = []

    init(responses: [String: HolySessionFreshnessReading]) {
        self.responses = responses
    }

    func fetch(
        route: String,
        queries: [(HolySessionRuntime, String)]
    ) -> [String: HolySessionFreshnessReading] {
        let keys = queries.map { "\($0.0.rawValue)|\($0.1)" }
        calls.append((route: route, keys: keys))
        var result: [String: HolySessionFreshnessReading] = [:]
        for key in keys {
            if let value = responses[key] { result[key] = value }
        }
        return result
    }
}

private actor AntigravityReloadRecorder {
    private(set) var rounds: [Int] = []

    func record(request: HolyFreshLeadFollowUp.Request, session: String) {
        if session == "a49d108a-d032-4430-aeb5-7d643eacdef3" {
            rounds.append(request.round)
        }
    }
}

private actor MockProcessRecorder {
    private var outputs: [HolyMannaProcessOutput]
    private(set) var commands: [String] = []

    init(outputs: [HolyMannaProcessOutput]) {
        self.outputs = outputs
    }

    func next(for invocation: HolyMannaProcessInvocation) -> HolyMannaProcessOutput {
        commands.append(invocation.arguments.joined(separator: " "))
        return outputs.isEmpty ? .init(stdout: "", stderr: "unexpected call", exitCode: 1) : outputs.removeFirst()
    }
}

private actor RecordingTransport: HolyCoordWakeTransport {
    let result: HolyCoordWakeDeliveryResult
    private(set) var targets: [HolyCoordWakeDeliveryTarget] = []

    init(result: HolyCoordWakeDeliveryResult) { self.result = result }

    nonisolated func sendStore(route: String?) async -> String? { nil }
    func deliver(_ target: HolyCoordWakeDeliveryTarget) async -> HolyCoordWakeDeliveryResult {
        targets.append(target)
        return result
    }
    nonisolated func receipt(requestID: String, route: String?, sendStore: String?) async -> HolyCoordWakeDeliveryResult {
        .unknown(evidence: "unused")
    }
}

private extension HolyFreshLeadPrompts {
    func withNote(_ note: String?) -> Self {
        var copy = self
        copy.overrideNote = note
        return copy
    }
}

@MainActor
private final class FreshLeadFixture {
    let config: TemporaryConfig
    let ghostty: Ghostty.App
    let store: HolyWorkspaceStore
    let directory = FileManager.default.temporaryDirectory.path
    let homeURL: URL

    init(
        killer: @escaping (HolyTmuxLiveIdentity) async -> Result<HolyTmuxKillOutcome, HolyTmuxLifecycleFailure> = { _ in
            .success(.killed)
        }
    ) throws {
        // Surface.deinit queues ghostty_surface_free on the main actor; the
        // owning core must outlive every fixture (as in the roster tests).
        let host = try FreshLeadTestHost.shared.get()
        config = host.config
        ghostty = host.ghostty
        homeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("fresh-lead-fixture-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: homeURL, withIntermediateDirectories: true)
        let supervisor = HolySessionSupervisor(ghostty: ghostty, seedDefaultSession: false, saveWorkspace: { _, _, _, _ in })
        store = HolyWorkspaceStore(sessionSupervisor: supervisor, tmuxSessionKiller: killer)
        store.freshLead.home = homeURL
        store.freshLead.requireAntigravityReady = { _, _, _, _ in }
    }

    /// A disposable sleeping terminal. A lead carries an absent, unique tmux
    /// identity (never created) and its launch flags as sleep's arguments.
    func add(_ title: String, claude: Bool = false) throws -> HolySession {
        var spec = HolySessionLaunchSpec.interactiveShell(title: title)
        spec.command = "/bin/sleep 60"
        spec.workingDirectory = directory
        if claude {
            spec.runtime = .claude
            spec.command = "/bin/sleep 60 --model claude-opus-5-5 --effort high"
            spec.tmux = .init(socketName: "holy-fresh-lead-test-\(UUID().uuidString.lowercased())",
                              sessionName: "fresh-lead-fixture", createIfMissing: false)
        }
        return try #require(store.createSession(with: spec))
    }

    func close() {
        store.detachAllSessions()
        try? FileManager.default.removeItem(at: homeURL)
    }
}

@MainActor
private final class FreshLeadTestHost {
    static let shared = Result { try FreshLeadTestHost() }
    let config: TemporaryConfig
    let ghostty: Ghostty.App

    private init() throws {
        config = try TemporaryConfig("command = /bin/sleep 60\nshell-integration = none\nwindow-vsync = false\n")
        ghostty = Ghostty.App(configPath: config.temporaryFile.path)
        _ = try #require(ghostty.app)
    }
}

struct HolyCodexReloadSpecTests {
    private func resumeArguments(_ command: String) -> [String]? {
        HolyFreshLeadLaunchPlan.shellSplit(command.components(separatedBy: "done; exec ").last ?? command)
    }

    @Test func commandlessAdoptedWorkerGetsPathBootstrapAndExactResume() throws {
        var original = spec("")
        original.command = nil
        let prompt = "Read operator's note; $(touch forbidden)"
        let reload = try #require(HolyFreshLeadFollowUp.codexReloadSpec(from: original, sessionID: "manna-session", prompt: prompt))
        let command = try #require(reload.command)
        #expect(command.contains("$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"))
        #expect(command.contains("\"$HOME\"/.nvm/versions/node/v*/bin"))
        #expect(resumeArguments(command) == ["codex"] + HolyRestoreCommandBuilder.codexUnattendedLaunchOverrides + ["resume", "manna-session", prompt])
        #expect(reload.initialInput == nil)
    }

    @Test func commandlessBootstrapExecutesInShAndZshWithAndWithoutNvm() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("manna reload \(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        for nvm in [false, true] {
            let home = root.appendingPathComponent(nvm ? "nvm" : "local")
            let bin = home.appendingPathComponent(nvm ? ".nvm/versions/node/v22.1.0/bin" : ".local/bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            let executable = bin.appendingPathComponent("codex")
            try "#!/bin/sh\nprintf '%s\\n' \"$@\"\n".write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
            var original = spec("")
            original.command = nil
            let prompt = "Read operator's note; $(touch forbidden)"
            let reload = try #require(HolyFreshLeadFollowUp.codexReloadSpec(from: original, sessionID: "session-1", prompt: prompt))
            for shell in ["/bin/sh", "/bin/zsh"] {
                let process = Process()
                let pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: shell)
                process.arguments = ["-c", try #require(reload.command)]
                process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
                process.currentDirectoryURL = home
                process.standardOutput = pipe
                try process.run()
                let output = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                #expect(process.terminationStatus == 0)
                #expect(String(data: output, encoding: .utf8) ==
                    (HolyRestoreCommandBuilder.codexUnattendedLaunchOverrides + ["resume", "session-1", prompt]).joined(separator: "\n") + "\n")
                #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("forbidden").path))
            }
        }
    }

    private func spec(_ command: String) -> HolySessionLaunchSpec {
        var spec = HolySessionLaunchSpec.localTmuxClientShell(title: "worker", workingDirectory: "/repo")
        spec.command = command
        spec.initialInput = "old input"
        return spec
    }

    @Test func keepsWorkerPathAndSafeFlagsAndQuotesPrompt() throws {
        let prefix = #"export PATH='/Users/test/.nvm/versions/node/v22/bin':"$PATH"; exec "#
        let original = spec(prefix + "'/Users/test/.nvm/versions/node/v22/bin/codex' --model gpt-6-astra -c 'model_reasoning_effort=high' --sandbox workspace-write --ask-for-approval never --add-dir '/other path' --profile work --oss --full-auto 'old prompt'")
        let prompt = "Read operator's note; $(echo unsafe)"
        let reload = try #require(HolyFreshLeadFollowUp.codexReloadSpec(from: original, sessionID: "abc-123", prompt: prompt))
        #expect(reload.runtime == .codex && reload.initialInput == nil)
        #expect(reload.command?.hasPrefix(prefix) == true)
        let command = try #require(reload.command)
        let argv = try #require(HolyFreshLeadLaunchPlan.shellSplit(String(command.dropFirst(prefix.count))))
        #expect(argv == ["/Users/test/.nvm/versions/node/v22/bin/codex", "--model", "gpt-6-astra", "-c", "model_reasoning_effort=high",
                         "--sandbox", "workspace-write", "--ask-for-approval", "never", "--add-dir", "/other path", "--profile", "work", "--oss", "--full-auto"]
            + HolyRestoreCommandBuilder.codexUnattendedLaunchOverrides + ["resume", "abc-123", prompt])
    }

    @Test func removesOldResumeAndDeduplicatesUnattendedOverrides() throws {
        for suffix in ["resume old-session 'old prompt'", "-- 'old prompt'", "'old prompt'"] {
            let original = spec("codex -m gpt-6-astra --config check_for_update_on_startup=true -c check_for_update_on_startup=false --no-daemon --no-daemon " + suffix)
            let reload = try #require(HolyFreshLeadFollowUp.codexReloadSpec(from: original, sessionID: "new-session", prompt: "new prompt"))
            #expect(resumeArguments(try #require(reload.command)) == ["codex", "-m", "gpt-6-astra"]
                + HolyRestoreCommandBuilder.codexUnattendedLaunchOverrides + ["resume", "new-session", "new prompt"])
        }
        let equals = try #require(HolyFreshLeadFollowUp.codexReloadSpec(from: spec("codex --model=gpt-6-astra --config=check_for_update_on_startup=false"), sessionID: "s", prompt: "p"))
        #expect(resumeArguments(try #require(equals.command)) == ["codex", "--model", "gpt-6-astra"]
            + HolyRestoreCommandBuilder.codexUnattendedLaunchOverrides + ["resume", "s", "p"])
    }

    @Test func rejectsUnsafeOrIncompleteInputs() {
        for session in ["", "bad/session", "bad;id", "--last", String(repeating: "a", count: 129)] {
            #expect(HolyFreshLeadFollowUp.codexReloadSpec(from: spec("codex"), sessionID: session, prompt: "p") == nil)
        }
        for command in ["bash codex", "codex --model", "codex --unknown", "codex 'unterminated", "export PATH=x; exec codex"] {
            #expect(HolyFreshLeadFollowUp.codexReloadSpec(from: spec(command), sessionID: "s", prompt: "p") == nil)
        }
        #expect(HolyFreshLeadFollowUp.codexReloadSpec(from: spec("codex"), sessionID: "s", prompt: "  ") == nil)
    }
}

struct HolyOpenCodeReloadSpecTests {
    private let session = "ses_d8613e73effe43hu5aPKhDjRe5"
    private let prompt = "Read operator's note; $(touch forbidden)"

    private func spec(_ command: String?) -> HolySessionLaunchSpec {
        var spec = HolySessionLaunchSpec.localTmuxClientShell(title: "worker", workingDirectory: "/repo")
        spec.command = command
        spec.initialInput = "old input"
        return spec
    }

    private func command(_ original: String?) -> String? {
        HolyFreshLeadFollowUp.opencodeReloadSpec(from: spec(original), sessionID: session, prompt: prompt)?.command
    }

    /// Runs the generated source in a shell whose only `opencode` reports its argv and configuration.
    private func run(_ source: String, shell: String, home: URL) throws -> [String] {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-c", source]
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        process.currentDirectoryURL = home
        process.standardOutput = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return (String(bytes: output, encoding: .utf8) ?? "").components(separatedBy: "\n").dropLast()
    }

    @Test func reloadExecutesTheExactResumeInShAndZsh() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("opencode reload \(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let bin = home.appendingPathComponent(".opencode/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let executable = bin.appendingPathComponent("opencode")
        try "#!/bin/sh\nprintf '%s\\n' \"${OPENCODE_CONFIG_CONTENT:-none}\" \"$@\"\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

        let model = #"{"model":"openai/gpt-6-astra-pro"}"#
        let path = "'" + executable.path + "'"
        let dispatchedPath = "export PATH='\(bin.path)':\"$PATH\"; "
        let resume = ["--session", session, "--prompt=\(prompt)"]
        let cases: [(String?, [String])] = [
            (nil, ["none", "--standalone"]),
            ("opencode", ["none", "--standalone"]),
            ("opencode --auto --standalone -c --prompt 'old prompt'", ["none", "--standalone", "--auto"]),
            (path + " --session ses_old --prompt=old --no-auto", ["none", "--standalone", "--no-auto"]),
            (path + " -s ses_old -p old --continue --no-continue", ["none", "--standalone"]),
            ("OPENCODE_CONFIG_CONTENT='\(model)' opencode --standalone --auto", [model, "--standalone", "--auto"]),
            ("OPENCODE_CONFIG_CONTENT='\(model)' exec " + path + " --standalone", [model, "--standalone"]),
            (dispatchedPath + "exec opencode --standalone --auto --prompt brief", ["none", "--standalone", "--auto"]),
            (dispatchedPath + "export OPENCODE_CONFIG_CONTENT='\(model)'; exec opencode --standalone", [model, "--standalone"]),
            ("export OPENCODE_CONFIG_CONTENT='\(model)'; opencode --standalone", [model, "--standalone"]),
            ("export PATH=/opt/tools/bin:\"$PATH\"; exec " + path, ["none", "--standalone"]),
        ]
        for (original, expected) in cases {
            let source = try #require(command(original), "refused: \(original ?? "commandless")")
            for shell in ["/bin/sh", "/bin/zsh"] {
                #expect(try run(source, shell: shell, home: home) == expected + resume, "\(original ?? "commandless") in \(shell)")
            }
        }
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("forbidden").path))

        // A prompt that looks like a flag stays the prompt's own text, also when it is reloaded again.
        let flagLike = try #require(HolyFreshLeadFollowUp.opencodeReloadSpec(
            from: spec("opencode --prompt=--auto"), sessionID: session, prompt: "--auto --help")?.command)
        #expect(try run(flagLike, shell: "/bin/sh", home: home) == ["none", "--standalone", "--session", session, "--prompt=--auto --help"])

        // A reload of a reload is the same command: nothing accumulates.
        let once = try #require(command(path + " --auto"))
        #expect(command(once) == once)
        let reload = try #require(HolyFreshLeadFollowUp.opencodeReloadSpec(from: spec(nil), sessionID: session, prompt: prompt))
        #expect(reload.runtime == .opencode && reload.initialInput == nil && reload.workingDirectory == "/repo")
    }

    @Test func refusesUnsafeSessionsPromptsAndCommands() {
        for id in ["", "ses_", "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6", "opencode-d8613e73effe", "ses_a/b", "ses_a b", "ses_a;b", "ses_a\n",
                   "--continue", "ses_" + String(repeating: "a", count: 125)] {
            #expect(HolyFreshLeadFollowUp.opencodeReloadSpec(from: spec(nil), sessionID: id, prompt: prompt) == nil, "\(id)")
        }
        #expect(HolyFreshLeadFollowUp.opencodeReloadSpec(from: spec(nil), sessionID: session, prompt: " \n") == nil)
        for original in ["opencode run hello", "opencode serve", "opencode --server http://host", "opencode --mini", "opencode --model x/y",
                         "opencode --session", "opencode 'unterminated", "codex", "bash opencode", "OTHER=1 opencode",
                         "export PATH=\"$(touch forbidden)\"; exec opencode", "export PATH=`touch x`; opencode",
                         "export OTHER='x'; exec opencode", "export OPENCODE_CONFIG_CONTENT=\"$(id)\"; opencode"] {
            #expect(command(original) == nil, "\(original)")
        }
    }
}
