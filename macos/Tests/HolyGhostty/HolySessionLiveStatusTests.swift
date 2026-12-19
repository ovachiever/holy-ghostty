import Foundation
import Testing
@testable import Ghostty

@MainActor
struct HolySessionLiveStatusTests {
    @Test func abbreviatedUsageKeepsInputOutputAndTotalDistinct() {
        let usage = HolySessionBudgetParser.updatedTelemetry(
            from: "Input tokens: 1.2k · Output tokens: 250 · Cost: $0.03", current: .empty)
        #expect(usage?.inputTokens == 1_200)
        #expect(usage?.outputTokens == 250)
        #expect(usage?.totalTokens == 1_450)
        #expect(usage?.estimatedCostUSD == 0.03)
        #expect(HolySessionBudgetParser.updatedTelemetry(from: "Total tokens: 1.5M", current: .empty)?.totalTokens == 1_500_000)
        #expect(HolySessionBudgetParser.updatedTelemetry(from: "tokens: 12,345", current: .empty)?.totalTokens == 12_345)
        #expect(HolySessionBudgetParser.updatedTelemetry(from: "input tokens: \(Int.max) · output tokens: 1", current: .empty) == nil)
        var previous = HolySessionBudgetTelemetry.empty
        previous.inputTokens = 1_000
        #expect(HolySessionBudgetParser.updatedTelemetry(from: "output tokens: 250", current: previous)?.totalTokens == 1_250)
        for line in ["input tokens: -20", "input tokens: 1,2", "total tokens: 1.2.3", "total tokens: 99999999999999999999999999999999999M"] {
            #expect(HolySessionBudgetParser.updatedTelemetry(from: line, current: .empty) == nil)
        }
    }
    @Test func newRuntimeCommandsAreTelemetryButVersionChromeIsNot() {
        for command in ["droid exec -m custom:factory-model --auto high", "cursor-agent --model 'gpt-6-astra[effort=high]' --mode plan", "cursor-agent --model claude-opus-5-5 --mode ask", "/home/operator/.factory/bin/droid exec -m claude-opus-5-5", "amp --model openai/gpt-6-astra --effort high", "amp -m low"] {
            #expect(HolySessionRuntimeTelemetryParser.extractCommandForTesting(from: command) == command)
        }
        for line in ["Droid v0.88.0", "Cursor Agent 2026.12.15", "cursor-agent 2026.12.15", "Amp 1.2.3", "a campground", "move the cursor", "amplify this"] {
            #expect(HolySessionRuntimeTelemetryParser.extractCommandForTesting(from: line) == nil)
        }
    }
    @Test(arguments: ["claude", "codex", "opencode", "future-harness.v1"])
    func capturedWireDrivesTheOrbForEveryLifecycle(source: String) throws {
        let expected: [HolyAgentLifecycleState: HolySessionAttentionKind] = [
            .working: .working,
            .needsUser: .needsUser,
            .failed: .needsUser,
            .finished: .unread,
            .idle: .usedToday,
            .ended: .usedToday,
        ]
        for lifecycle in HolyAgentLifecycleState.allCases {
            let observation = try HolyCapturedCodexStateFixture.observation(
                source: source, lifecycle: lifecycle
            )
            #expect(try HolyCapturedCodexStateFixture.kind(observation) == expected[lifecycle])
        }
    }

    @Test func codexWorkingWireOverridesSeenStateAndIdleScrapeOnItsFirstPoll() throws {
        #expect(HolySession.isLiveAgentStatusLineForTesting("• Working (1m 23s • esc to interrupt)"))
        let observation = try HolyCapturedCodexStateFixture.observation()
        #expect(try HolyCapturedCodexStateFixture.kind(observation, scrapePhase: .active) == .working)
    }

    @Test(arguments: ["claude", "codex", "opencode", "future-harness.v1"])
    func shellEvidenceCannotRenewAnExpiredWorkingLease(source: String) throws {
        let observation = try HolyCapturedCodexStateFixture.observation(source: source)
        let envelope = try #require(observation.envelope)
        let expiredAt = envelope.occurredAt.addingTimeInterval(HolySessionIndicatorPolicy.workingLease)
        // Whatever the screen appears to show, an expired hook lease reads
        // as unverified work: never the spinner, a question or an idle dot.
        // (These three expectations still described the screen-phase
        // fallback removed on 2026-10-06 and were failing before mn-81584f.)
        for scrapePhase in [HolySessionPhase.active, .working, .waitingInput] {
            #expect(try HolyCapturedCodexStateFixture.kind(
                observation, at: expiredAt.addingTimeInterval(-1), scrapePhase: scrapePhase
            ) == .working)
            #expect(try HolyCapturedCodexStateFixture.kind(
                observation, at: expiredAt, scrapePhase: scrapePhase
            ) == .unverifiedWork)
        }
        let dead = try HolyCapturedCodexStateFixture.observation(source: source, dead: true)
        #expect(try HolyCapturedCodexStateFixture.kind(dead, scrapePhase: .working) == .usedToday)
    }

    @Test(arguments: [HolyAgentLifecycleState.finished, .failed, .needsUser])
    func codexSeenAcknowledgesRepliesAndFailuresButLeavesQuestionsDemanding(
        lifecycle: HolyAgentLifecycleState
    ) throws {
        let observation = try HolyCapturedCodexStateFixture.observation(lifecycle: lifecycle)
        let envelope = try #require(observation.envelope)
        let seen = try #require(HolyAgentSeenState.seen(
            acknowledgingEventAtMilliseconds: envelope.occurredAtMilliseconds,
            at: envelope.occurredAt.addingTimeInterval(1),
            after: observation.seenState
        ))
        #expect(try HolyCapturedCodexStateFixture.kind(observation, seen: seen)
            == (lifecycle == .needsUser ? .needsUser : .usedToday))
    }

    @Test(arguments: ["claude", "codex", "opencode", "future-harness.v1"])
    func seenWireAgesThroughTheSameRecencyStates(source: String) throws {
        let observation = try HolyCapturedCodexStateFixture.observation(source: source, lifecycle: .idle)
        let lastActivityAt = try #require(observation.envelope).occurredAt
        #expect(try HolyCapturedCodexStateFixture.kind(observation) == .usedToday)
        #expect(try HolyCapturedCodexStateFixture.kind(
            observation, at: lastActivityAt.addingTimeInterval(24 * 60 * 60)
        ) == .inactive)
        #expect(try HolyCapturedCodexStateFixture.kind(
            observation, at: lastActivityAt.addingTimeInterval(48 * 60 * 60)
        ) == .sleeping)
    }

    // While OpenCode is generating it shows an interrupt hint ("esc interrupt")
    // in its footer. That phrasing lacks the "to" used by Claude/Codex, so it
    // must be recognized as a live working signal or active sessions show no
    // throbber at all.
    @Test func openCodeWorkingFooterIsLiveStatus() {
        let working = "esc interrupt   190.4K (19%)  ctrl+p commands   - OpenCode 1.17.7"
        #expect(HolySession.isLiveAgentStatusLineForTesting(working))
    }

    @Test func openCodeIdleFooterIsNotLiveStatus() {
        let idle = "97.9K (10%)  ctrl+p commands   - OpenCode 1.17.7"
        #expect(!HolySession.isLiveAgentStatusLineForTesting(idle))
    }

    // While a background workflow runs, Claude Code parks the REPL at the
    // prompt and shows only this wait line — the session is working even
    // though "waiting" normally signals idleness.
    @Test func dynamicWorkflowWaitLineIsLiveStatus() {
        let waiting = "✽ Waiting for 1 dynamic workflow to finish"
        #expect(HolySession.isLiveAgentStatusLineForTesting(waiting))
    }

    // The workflow ticker renders elapsed time and a token counter without
    // parentheses, so the parenthesized-time rule never sees it.
    @Test func workflowTickerFooterIsLiveStatus() {
        let ticker = "○ code-review  Workflow-backed code review — one finder per correctness angle… 2/5 agents done · 7m 12s · ↓ 598.5k tokens"
        #expect(HolySession.isLiveAgentStatusLineForTesting(ticker))
    }

    // A live elapsed-time + token counter only renders mid-turn.
    @Test func elapsedTokenCounterWithoutVerbIsLiveStatus() {
        let counter = "✻ Finagling… (1m 45s · ↓ 4.3k tokens)"
        #expect(HolySession.isLiveAgentStatusLineForTesting(counter))
    }

    // Fable's xhigh effort tier isn't covered by the high/medium/low phrases.
    @Test func xhighEffortThinkingFooterIsLiveStatus() {
        let thinking = "✻ Finagling… (1m 45s · ↓ 4.3k tokens · thinking with xhigh effort)"
        #expect(HolySession.isLiveAgentStatusLineForTesting(thinking))
    }

    // Claude Code's spinner cycles ·✢✳✶✻✽; frames outside the strip set left
    // the glyph attached and defeated the leading-verb match.
    @Test func allClaudeSpinnerFramesStripBeforeVerbMatch() {
        for frame in ["·", "✢", "✳", "✶", "✻", "✽"] {
            #expect(
                HolySession.isAgentBusyStatusLineForTesting("\(frame) Running tests…"),
                "frame \(frame) should read as busy"
            )
        }
    }

    // Claude Code invents gerunds ("Finagling…", "Moseying…") faster than any
    // fixed verb list can track; spinner glyph + gerund + ellipsis is busy.
    @Test func whimsicalGerundWithSpinnerGlyphIsBusy() {
        #expect(HolySession.isAgentBusyStatusLineForTesting("✶ Finagling…"))
        #expect(HolySession.isAgentBusyStatusLineForTesting("✽ Moseying… (3s)"))
    }

    @Test func promptAndChromeLinesAreNotBusy() {
        #expect(!HolySession.isAgentBusyStatusLineForTesting("› "))
        #expect(!HolySession.isAgentBusyStatusLineForTesting("Model · Fable 5 · xhigh"))
        #expect(!HolySession.isAgentBusyStatusLineForTesting("⏺ Updated 3 files"))
    }

    // "2/5 agents done" is the workflow fan-out ticker — swarm evidence, so the
    // roster shows the multi-agent spinner while a workflow runs.
    @Test func workflowAgentProgressCountIsSwarmLine() {
        let ticker = "○ code-review  Workflow-backed code review… 2/5 agents done · 7m 12s · ↓ 598.5k tokens"
        #expect(HolySession.isLiveAgentSwarmLineForTesting(ticker))
    }

    @Test func idleWorkflowPickerRowIsNotSwarmLine() {
        let pickerRow = "○ code-review  Workflow-backed code review — one finder per correctness angle"
        #expect(!HolySession.isLiveAgentSwarmLineForTesting(pickerRow))
    }

    // Claude Code freezes the last spinner frame into the terminal title when
    // a turn ends ("✳ Fix missing activity"), so a glyph-prefixed title alone
    // is not evidence of live work — only a working verb in the title is.
    @Test func frozenSpinnerTitleIsNotBusy() {
        #expect(!HolySession.isBusyAgentTitleForTesting("✳ Fix missing activity spinner"))
        #expect(HolySession.isBusyAgentTitleForTesting("✳ Running the build"))
    }

    // Transcript prose QUOTING footer phrases must not read as live activity —
    // an agent explaining this detector poisons its own session otherwise.
    @Test func proseQuotingAgentCountsIsNotSwarmLine() {
        let prose = #"a background workflow ("Waiting for N dynamic workflow to finish" / "2/5 agents done") should show the gold multi-agent spinner"#
        #expect(!HolySession.isLiveAgentSwarmLineForTesting(prose))
    }

    @Test func proseQuotingTokenCounterIsNotLiveStatus() {
        let prose = "the ticker 2/5 agents done · 7m 12s · ↓ 598.5k tokens still renders"
        #expect(!HolySession.isLiveAgentStatusLineForTesting(prose))
    }

    // Claude Code's REPL prompt is "❯" (U+276F); draft text typed there must
    // classify as a prompt line so it stays out of the marker scans.
    @Test func heavyPromptGlyphIsPromptLine() {
        #expect(HolySession.isAgentPromptLineForTesting("❯"))
        #expect(HolySession.isAgentPromptLineForTesting("❯ the session shows the swarm spinner now, fix confirmed"))
        #expect(!HolySession.isAgentPromptLineForTesting("✻ Churned for 3m 16s"))
    }

    // The post-turn residue line is past tense — never busy.
    @Test func churnedResidueLineIsNotBusy() {
        #expect(!HolySession.isAgentBusyStatusLineForTesting("✻ Churned for 3m 16s"))
    }

    // The waiting signal must not echo the user's draft: its text flows into
    // telemetry detail, where words like "confirmed" read as an approval
    // request and raise the hand.
    @Test func waitingEvidenceDoesNotEchoPromptDraft() {
        let evidence = HolySession.agentWaitingEvidenceForTesting(lines: [
            "✻ Cooked for 14m 19s",
            "❯ blue dot confirmed, all states look right now",
            "Model · Fable 5 · xhigh",
        ])
        #expect(evidence != nil)
        #expect(evidence?.lowercased().contains("confirm") == false)
    }

    // Draft questions ("how should I…?") must not read as the agent asking
    // planning questions.
    @Test func promptDraftIsNotPlanningQuestionEvidence() {
        let evidence = HolySession.agentPlanningQuestionEvidenceForTesting(lines: [
            "✻ Churned for 3m 16s",
            "❯ how should we structure the roster refactor?",
            "Model · Fable 5 · xhigh",
        ])
        #expect(evidence == nil)
    }

    // Claude Code renders the live spinner ABOVE the todo checklist; a tall
    // checklist must not push the only proof-of-work line out of scan range.
    @Test func workingEvidenceSurvivesTodoChecklistBelowSpinner() {
        let lines = [
            "✻ Attacking speed_dist earned attribution… (4m 26s · ↓ 12.2k tokens · thinking with xhigh effort)",
            "■ Attack speed_dist earned attribution (τ·ṙ closure + se-rate-artifact)",
            "□ Attack hash-bound attestation (flip bin + migration 0005)",
            "□ Verify census stratum fix (jerk_x plant) and regressions caption",
            "□ Live gates: full test suite + census/attribution recount",
            "□ Render verdict + append ledger section",
            "… +1 completed",
            "❯",
            "Model · Fable 5 · xhigh",
            "⏵⏵ auto mode on · 1 shell · ← for agents",
        ]
        #expect(HolySession.agentWorkingEvidenceForTesting(lines: lines) != nil)
    }

    // The detection window must be deeper than the 8-line display preview —
    // otherwise every suffix() in the matchers scans a truncated pane and the
    // spinner above a checklist is simply never seen.
    @Test func detectionTextRetainsSpinnerAboveTallChecklist() {
        let checklist = (1...9).map { "□ Todo item number \($0)" }
        let pane = (
            ["older transcript prose"]
            + ["✻ Frolicking… (2m 3s · ↓ 8.1k tokens)"]
            + checklist
            + ["❯", "Model · Fable 5 · xhigh", "⏵⏵ auto mode on · ← for agents"]
        ).joined(separator: "\n")
        #expect(HolySession.detectionTextForTesting(from: pane).contains("Frolicking"))
    }

    // The telemetry parser picks its evidence line independently of the
    // signal pipeline; a prompt draft ending the pane must not become
    // evidence, or extractNextStepHint turns "…confirm…" into "Review the
    // prompt and confirm approval" and the hand rises through telemetry.
    @Test func telemetryEvidenceSkipsPromptDraft() {
        let preview = """
        ✻ Churned for 3m 16s
        ❯ please confirm the approval flow works
        """
        let evidence = HolySessionRuntimeTelemetryParser.evidenceLineForTesting(from: preview)
        #expect(evidence == "✻ Churned for 3m 16s")
    }

    // "N shells still running" is NOT working evidence: background shells
    // outlive turns, so the IDLE residue line carries the same suffix
    // ("✻ Churned for 7m 12s · 1 shell still running") indefinitely — a rule
    // matching it makes any session with a persistent shell throb forever
    // and never earn a recent-reply dot. The mid-turn variant is identical
    // per-sample; only a temporal check can split them (oracle redesign).
    @Test func shellStillRunningResidueIsNotLiveStatus() {
        #expect(!HolySession.isLiveAgentStatusLineForTesting("✻ Churned for 7m 12s · 1 shell still running"))
        #expect(!HolySession.isLiveAgentStatusLineForTesting("✻ Sautéed for 1m 34s · 1 shell still running"))
        #expect(!HolySession.isLiveAgentStatusLineForTesting("⏵⏵ auto mode on · 1 shell · ← for agents"))
    }

    // Exact Claude Code footer captured 2026-09-03. The agent count is
    // presence chrome: background agents can outlive the foreground turn, so
    // a ready composer beside this line is idle, not working or approval.
    @Test func agentCountFooterIsIdlePresence() {
        let footer = "⏵⏵ auto mode on (shift+tab to cycle) · ← 1 agent"
        let lines = [
            "✻ Churned for 7m 12s",
            "❯",
            "Model · Fable 5 · xhigh",
            footer,
        ]

        #expect(!HolySession.isLiveAgentStatusLineForTesting(footer))
        #expect(!HolySession.isAgentBusyStatusLineForTesting(footer))
        #expect(!HolySession.isLiveAgentSwarmLineForTesting(footer))
        #expect(HolySession.agentWorkingEvidenceForTesting(lines: lines) == nil)
        #expect(HolySession.agentWaitingEvidenceForTesting(lines: lines) == nil)
    }

    // Next-step hints must derive from an actual approval signal, never be
    // harvested from arbitrary transcript prose — streamed text containing
    // "confirm" otherwise becomes "Review the prompt and confirm approval"
    // and raises the hand while the agent is mid-reply.
    @Test func nextStepHintRequiresApprovalSignal() {
        let prose = "Password, credential, permission, and destructive confirmation prompts remain human-only by default."
        #expect(HolySessionRuntimeTelemetryParser.nextStepHintForTesting(
            evidence: prose, hasApprovalSignal: false
        ) == nil)
        #expect(HolySessionRuntimeTelemetryParser.nextStepHintForTesting(
            evidence: "Allow this tool call? (y/n)", hasApprovalSignal: true
        ) != nil)
    }

    // The freshness signature must watch at least as deep as the busy scans:
    // a spinner animating at scan depth but outside the signature window
    // would flap the freshness gate and read as idle.
    @Test func freshnessSignatureCoversBusyScanDepth() {
        func pane(spinner: String) -> String {
            (
                [spinner]
                + (1...20).map { "□ Todo item number \($0)" }
                + ["❯", "Model · Fable 5 · xhigh", "⏵⏵ auto mode on · ← for agents"]
            ).joined(separator: "\n")
        }
        let before = HolySession.visibleActivitySignatureForTesting(preview: pane(spinner: "✻ Frolicking… (2m 3s · ↓ 8.1k tokens)"))
        let after = HolySession.visibleActivitySignatureForTesting(preview: pane(spinner: "✽ Frolicking… (2m 4s · ↓ 8.2k tokens)"))
        #expect(before != after)
    }

    // The shell census feeds the watcher eye from the input-box footer only.
    // The mid-turn epitaph ("· 1 shell still running") freezes into
    // scrollback when the turn ends, so it must never count — that is the
    // exact false-permanence HolySession's working rules already refuse.
    @Test func backgroundShellCensusReadsTheFooterSegment() {
        let pane = [
            "✳ Cogitated for 27s · 1 shell still running",
            "❯",
            "Model · Fable 5 · xhigh",
            "⏵⏵ auto mode on · 2 shells · ← for agents",
        ].joined(separator: "\n")
        #expect(HolySession.backgroundShellCountForTesting(fromActiveContents: pane) == 2)
    }

    @Test func backgroundShellCensusIgnoresTheFrozenEpitaph() {
        let pane = [
            "Transcript prose about work",
            "✻ Churned for 7m 12s · 1 shell still running",
            "❯",
            "Model · Fable 5 · xhigh",
            "⏵⏵ auto mode on (shift+tab to cycle) · ← for agents",
        ].joined(separator: "\n")
        #expect(HolySession.backgroundShellCountForTesting(fromActiveContents: pane) == 0)
    }

    @Test func backgroundShellCensusIgnoresTranscriptAboveTheChromeWindow() {
        let pane = [
            "At the time the footer read auto mode on · 3 shells",
            "More transcript prose",
            "❯",
            "Model · Fable 5 · xhigh",
            "⏵⏵ auto mode on · ← for agents",
        ].joined(separator: "\n")
        #expect(HolySession.backgroundShellCountForTesting(fromActiveContents: pane) == 0)
    }

    @Test func backgroundShellCensusHandlesTheSingularFooter() {
        let pane = [
            "❯",
            "Model · Fable 5 · xhigh",
            "⏵⏵ auto mode on · 1 shell · ← for agents",
        ].joined(separator: "\n")
        #expect(HolySession.backgroundShellCountForTesting(fromActiveContents: pane) == 1)
    }

    // MARK: - Codex runtime chrome (v0.151, captured 2026-09-01)

    // Exact live loading frame from session 7A72011F. The shortcut hint is
    // shared with Claude; the Codex-owned prompt line must win before it.
    @Test func codexLoadingFrameDoesNotFallIntoTheClaudeLane() {
        let pane = [
            "│ model:       loading   /model to change   │",
            "│ directory:   ~/Custom-Coding/holy-ghostty │",
            "│ permissions: YOLO mode                    │",
            "╰───────────────────────────────────────────╯",
            "› Ask Codex to do anything",
            "? for shortcuts",
        ].joined(separator: "\n")

        #expect(HolySession.inferredRuntimeForTesting(preview: pane) == .codex)
    }

    // Exact live queue/context footer from session 7A72011F, sequence 5.
    @Test func codexQueueContextFooterInfersCodex() {
        let footer = "tab to queue message                                                                                                                                                                                                                                                100% context left"
        #expect(HolySession.inferredRuntimeForTesting(preview: footer) == .codex)
    }

    @Test func codexBannerMustOwnItsLine() {
        #expect(HolySession.inferredRuntimeForTesting(preview: "OpenAI Codex") == .codex)
        #expect(
            HolySession.inferredRuntimeForTesting(
                preview: "Harness: OpenAI Codex session browser row"
            ) == nil
        )
    }

    // MARK: - Codex background-terminal census (footer pinned 2026-08-10)

    // Fixture captured verbatim from the live pane 2026-08-10: the census
    // line sits FOURTH from the bottom, above the command continuation, the
    // input box, and the status line — a three-line window never reaches it.
    @Test func codexCensusReadsTheLiveBackgroundTerminalFooter() {
        let pane = [
            "─────────────────────────────",
            "• No error has surfaced. The promise verifier is a silent all-in-one gate.",
            "• Waiting for background terminal (1m 50s • esc to interrupt) · 1 background terminal running · /ps to view · /stop to close",
            "└ EPHEM_PATH=/Users/operator/.local/share/acme-platform/ephemeris cargo run --locked --offline -p dm-ephemeris-oracle --bin verify-promise",
            "› Find and fix a bug in @filename",
            "gpt-5.6-sol xhigh fast · ~/Custom-Coding/acme-platform",
        ].joined(separator: "\n")
        #expect(HolySession.backgroundShellCountForTesting(
            fromActiveContents: pane, runtime: .codex
        ) == 1)
    }

    @Test func codexCensusCountsPluralTerminalsAndIgnoresTranscriptMentions() {
        // The prose line quotes the fenced count phrase inside the window but
        // carries no same-line live-chrome marker, so it cannot poison.
        let pane = [
            "At one point the footer said · 5 background terminals running · but that is prose",
            "More transcript history",
            "Working (2m 03s • esc to interrupt) · 3 background terminals running · /ps to view",
            "❯",
            "gpt-5.6-sol xhigh · ~/Custom-Coding/acme-platform",
        ].joined(separator: "\n")
        #expect(HolySession.backgroundShellCountForTesting(
            fromActiveContents: pane, runtime: .codex
        ) == 3)
    }

    @Test func codexCensusIgnoresPastTenseAndUnfencedPhrases() {
        let pane = [
            "• Waited for background terminal · EPHEM_PATH=... cargo test --workspace",
            "❯",
            "gpt-5.6-sol xhigh · ~/Custom-Coding/acme-platform",
        ].joined(separator: "\n")
        #expect(HolySession.backgroundShellCountForTesting(
            fromActiveContents: pane, runtime: .codex
        ) == 0)
    }

    @Test func censusVocabulariesDoNotCrossRuntimes() {
        // Claude's footer read by a codex census (and vice versa) is silence,
        // not a miscount: each runtime speaks only its own chrome.
        let claudeFooter = [
            "❯",
            "Model · Fable 5 · xhigh",
            "⏵⏵ auto mode on · 2 shells · ← for agents",
        ].joined(separator: "\n")
        let codexFooter = [
            "Working (10s · esc to interrupt) · 2 background terminals running · /ps to view",
            "❯",
            "gpt-5.6-sol xhigh · ~/Custom-Coding/acme-platform",
        ].joined(separator: "\n")
        #expect(HolySession.backgroundShellCountForTesting(
            fromActiveContents: claudeFooter, runtime: .codex
        ) == 0)
        #expect(HolySession.backgroundShellCountForTesting(
            fromActiveContents: codexFooter, runtime: .claude
        ) == 0)
        #expect(HolySession.backgroundShellCountForTesting(
            fromActiveContents: codexFooter, runtime: .opencode
        ) == 0)
    }
}

/// Read-only capture from holy-worker-bf685295 / pane %31 on 2026-09-09.
/// The filing receipt cut each line at 110 characters. Prompt/finish below
/// retain its exact events; working is the later complete event captured in
/// this lane, with pane_dead=0 and pane_current_command=bash. Other sources
/// and lifecycle values are deliberate mutations, not additional live claims.
enum HolyCapturedCodexStateFixture {
    static let working = "v1|codex|working|1788976911699|1788976911699-48023|01a086b7-655d-7993-b433-4a9c7e18191f|tool-complete"
    static let lastUsed = "v1|codex|working|1788976540068|1788976540068-69719|01a086b7-655d-7993-b433-4a9c7e18191f|user-prompt"
    static let lastFinished = "v1|codex|finished|1788975832632|1788975832632-60460|01a086b7-655d-7993-b433-4a9c7e18191f:01a08719-4003-7a82-88c0-0f1a26f655e4|turn-finished"
    static let seen = "v1|seen|1788976911699|1788976911888"
    static let observedAt = Date(timeIntervalSince1970: 1_788_976_912)

    static func observation(
        source: String = "codex",
        lifecycle: HolyAgentLifecycleState = .working,
        command: String = "bash",
        dead: Bool = false
    ) throws -> HolyTmuxAgentStateObservation {
        let captured = try HolyAgentStateEnvelope(wireValue: working)
        let current = lifecycle == .working ? working : try HolyAgentStateEnvelope(
            source: "codex",
            lifecycle: lifecycle,
            occurredAtMilliseconds: captured.occurredAtMilliseconds + 1_000,
            eventToken: "fixture-\(lifecycle.rawValue)",
            sessionID: captured.sessionID
        ).wireValue
        let row = [
            "holy-worker-bf685295-f346-4ac5-9344-c259da0c7995", "%31",
            current, lifecycle == .finished ? current : lastFinished,
            lastUsed, seen, dead ? "1" : "0", command, "1788976911", "",
        ].map { $0.replacingOccurrences(of: "|codex|", with: "|\(source)|") }
            .joined(separator: "\u{1F}")
        let observations = try HolyTmuxAgentStateMonitor.parse(
            stdout: row,
            endpoint: .init(
                hostID: UUID(uuidString: "88A70BD5-A783-4CD3-9727-69C34450D719")!,
                hostLabel: "This Mac", location: .local, socketName: "holy"
            ),
            observedAt: observedAt
        )
        return try #require(observations.values.first)
    }

    static func kind(
        _ observation: HolyTmuxAgentStateObservation,
        at now: Date = observedAt.addingTimeInterval(1),
        scrapePhase: HolySessionPhase = .active,
        seen: HolyAgentSeenState? = nil
    ) throws -> HolySessionAttentionKind {
        var metadata = HolySessionAttentionMetadata(sessionID: UUID())
        let envelope = try #require(observation.envelope)
        _ = metadata.recordFinished(
            envelope: try #require(observation.lastFinishedEnvelope), observedAt: observation.observedAt
        )
        _ = metadata.recordUsed(
            envelope: try #require(observation.lastUsedEnvelope), observedAt: observation.observedAt
        )
        _ = metadata.record(envelope: envelope, observedAt: observation.observedAt)
        if let seen = seen ?? observation.seenState {
            _ = metadata.applySharedSeenState(seen, observedAt: observation.observedAt)
        }
        return HolySessionIndicatorPolicy.kind(for: .init(
            lifecycle: envelope.lifecycle,
            lifecycleOccurredAt: envelope.occurredAt,
            processExited: false,
            lastAgentFinishedAt: metadata.lastAgentFinishedAt,
            lastSeenAt: metadata.lastSeenAt,
            lastSeenAuthoritativeEventAt: metadata.acknowledgedAuthoritativeEventAt,
            lastUsedAt: try #require(metadata.lastUsedAt),
            producerProcessAlive: observation.producerHasLiveProcess,
            producerLastOutputAt: observation.producerLastOutputAt,
            lastActivityAt: [
                metadata.lastUsedAt, metadata.lastAgentFinishedAt,
                metadata.lastSeenAt, metadata.lastAuthoritativeEventOccurredAt,
            ].compactMap { $0 }.max(),
            scrapePhase: scrapePhase,
            now: now
        ))
    }
}
