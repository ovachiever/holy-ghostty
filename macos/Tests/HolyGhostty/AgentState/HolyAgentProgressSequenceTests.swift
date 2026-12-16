import Foundation
import Testing
@testable import Ghostty

/// Producer-to-policy sequences for the working indicator (mn-81584f).
///
/// Every case runs the real generated helper, reads its registers back
/// through the app's own register parser, and asks the real indicator policy
/// what the roster would draw. `tmux` on the helper's PATH is a file-backed
/// stand-in: no tmux server, pane, app database or home directory is touched.
struct HolyAgentProgressSequenceTests {
    @Test(arguments: ["codex", "claude", "gemini"])
    func unmarkedMannaPanePublishesLiveStateAndIdentity(source: String) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source == "gemini" ? "antigravity" : source,
                                                     mannaSession: "manna-worker-mn-a1b2c3-12345678")
        defer { fixture.remove() }
        let report = try fixture.report([source, "working", "user-prompt", "manna-conversation"])
        #expect(report.status == 0, Comment(rawValue: report.complaint))
        #expect(fixture.register("@holy_agent_state_owner_v1") == "holy")
        #expect(fixture.register("@holy_runtime") == (source == "gemini" ? "antigravity" : source))
        #expect(try fixture.latest().lifecycle == .working)
        #expect(fixture.register("@holy_harness_identity_v1")?.contains("manna-conversation") == true)
    }

    private let lease = HolySessionIndicatorPolicy.workingLease

    // Distinct tool completions must renew a working claim even when the lifecycle value
    // remains unchanged; deduplicating by lifecycle alone expires active agents.
    @Test(arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex])
    func distinctToolCompletionsRenewTheWorkingClaimAcrossExpiry(source: String) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-renewal"
        let stale = try fixture.seed(
            source: source, lifecycle: .working, reason: "tool-complete",
            session: session, age: lease + 60
        )
        var viewer = HolyAgentProgressViewer()
        try viewer.poll(fixture)
        #expect(viewer.kind() == .unverifiedWork)
        let quietTTY = try fixture.ttyBytes()

        #expect(try fixture.run(source, "working", "tool-complete", session) == 0)
        let first = try fixture.latest()
        #expect(first.lifecycle == .working)
        #expect(first.reasonCode == "tool-complete")
        #expect(first.sessionID == session)
        #expect(first.eventIdentity != stale.eventIdentity)
        #expect(first.occurredAt > stale.occurredAt.addingTimeInterval(lease))
        // Progress owns the even milliseconds and its token is its
        // timestamp, so two hooks reporting in one instant write one value.
        #expect(first.occurredAtMilliseconds % 2 == 0)
        #expect(first.eventToken == "\(first.occurredAtMilliseconds)-progress")
        try viewer.poll(fixture)
        #expect(viewer.kind() == .working)

        // The next completion is its own event even though source, lifecycle,
        // session and reason all repeat.
        #expect(try fixture.run(source, "working", "tool-complete", session) == 0)
        let second = try fixture.latest()
        #expect(second.occurredAtMilliseconds > first.occurredAtMilliseconds)
        #expect(second.eventIdentity != first.eventIdentity)
        // One lifecycle fact, restated: a viewer records no new transition
        // and, inside one tick of its lease clock, keeps the claim it holds.
        #expect(second.lifecycleFactIdentity == first.lifecycleFactIdentity)
        #expect(second.renewsWorkingClaim(of: first))
        try viewer.poll(fixture)
        #expect(viewer.envelope == first)
        #expect(viewer.kind() == .working)

        // The pane goes quiet. One tick later the viewer has taken the last
        // completion, so pane and viewer name the same event, and when that
        // claim's lease runs out the one alert a stall deserves still fires.
        let tick = HolySessionIndicatorPolicy.leaseClockResolution
        try viewer.poll(fixture.observation(observedAt: Date().addingTimeInterval(tick)))
        #expect(viewer.envelope == second)
        let expiry = second.occurredAt.addingTimeInterval(lease)
        #expect(viewer.kind(now: expiry.addingTimeInterval(-1)) == .working)
        #expect(viewer.kind(now: expiry) == .unverifiedWork)
        #expect(HolyAgentNotificationPolicy.shouldNotify(for: .init(
            envelope: second, observedAt: Date(), trackingStartedAt: stale.occurredAt,
            lastNotifiedEventID: nil, lastNotifiedOccurredAtMilliseconds: nil,
            processExited: false, producerProcessAlive: true, now: expiry
        )))

        // Progress is neither a human prompt nor a finished reply, and a
        // renewal announces nothing: the register alone carries it.
        #expect(fixture.register(HolyAgentStateTransport.tmuxLastUsedOption) == nil)
        #expect(fixture.register(HolyAgentStateTransport.tmuxLastFinishedOption) == nil)
        #expect(try fixture.ttyBytes() == quietTTY)
    }

    // The second half of the report: looking at the warned row turned it
    // blue, as if reading a session could prove its agent had stopped.
    @Test(arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex])
    func aSilentWorkingClaimNeitherAsksAQuestionNorTurnsBlueWhenRead(source: String) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-silent"
        #expect(try fixture.run(source, "working", "user-prompt", session) == 0)
        #expect(try fixture.run(source, "working", "tool-complete", session) == 0)
        let claim = try fixture.latest()
        var viewer = HolyAgentProgressViewer()
        try viewer.poll(fixture)

        // One long operation: no completion event arrives for the whole lease.
        let deadline = claim.occurredAt.addingTimeInterval(lease)
        #expect(viewer.kind(now: deadline.addingTimeInterval(-1)) == .working)
        #expect(viewer.kind(now: deadline) == .unverifiedWork)

        // A read while the claim was still live settles nothing about the
        // later silence: the alert for it is still owed.
        try viewer.read(at: deadline.addingTimeInterval(-60))
        #expect(viewer.kind(now: deadline) == .unverifiedWork)
        #expect(!HolyAgentNotificationPolicy.sharedSeenAcknowledges(claim, state: viewer.metadata.sharedSeenState))

        // Focused viewing after the deadline acknowledges the alert only.
        try viewer.read(at: deadline.addingTimeInterval(30))
        #expect(HolyAgentNotificationPolicy.sharedSeenAcknowledges(claim, state: viewer.metadata.sharedSeenState))
        #expect(viewer.kind(now: deadline.addingTimeInterval(31)) == .unverifiedWork)
        #expect(viewer.kind(now: deadline.addingTimeInterval(24 * 60 * 60)) == .unverifiedWork)

        // The operation ends and the agent reports its next completion.
        #expect(try fixture.run(source, "working", "tool-complete", session) == 0)
        try viewer.poll(fixture)
        #expect(viewer.kind() == .working)
    }

    // The three rows in the two screenshots, replayed from the registers
    // captured read-only at 15:02:36Z that morning.
    @Test func theCapturedScreenshotRowsNoLongerWarnAndThenTurnBlue() throws {
        for row in HolyCapturedIndicatorScreenshotFixture.rows {
            var viewer = HolyAgentProgressViewer()
            try viewer.poll(row.observation())
            let shown = viewer.kind(now: row.screenshotAt)
            #expect(shown != .needsUser, "\(row.name) showed the question bubble")
            #expect(shown != .usedToday, "\(row.name) showed the blue dot")
            // The captured registers hold the frozen timestamp the old helper
            // left behind, so the honest reading of them is "unverified".
            #expect(shown == .unverifiedWork, "\(row.name) had no progress report inside the lease")
            try viewer.read(at: row.screenshotAt)
            #expect(viewer.kind(now: row.screenshotAt) == .unverifiedWork, "\(row.name) turned blue when read")

            // What the corrected helper publishes for the tool completion
            // those agents were in fact still producing.
            let held = try #require(viewer.envelope)
            let renewal = try HolyAgentStateEnvelope(
                source: held.source, lifecycle: .working,
                occurredAt: row.screenshotAt.addingTimeInterval(-5),
                eventToken: "renewal", sessionID: held.sessionID, reasonCode: held.reasonCode
            )
            try viewer.poll(row.observation(state: renewal.wireValue))
            #expect(viewer.kind(now: row.screenshotAt) == .working, "\(row.name) did not regain its spinner")
        }
    }

    // A session at its completed return: a hook delayed past the finish
    // (its clock reading predates the finish it finds) must not put the
    // spinner back.
    @Test(arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex])
    func aLateToolCompletionCannotResurrectWorkAfterAFinish(source: String) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-late-finish"
        // The finish landed after this hook took its clock reading.
        let finished = try fixture.seed(
            source: source, lifecycle: .finished, reason: "turn-finished",
            session: session, age: -5, alsoLastFinished: true
        )
        let quietTTY = try fixture.ttyBytes()

        #expect(try fixture.run(source, "working", "tool-complete", session) == 0)
        #expect(try fixture.latest() == finished)
        #expect(try fixture.ttyBytes() == quietTTY)
        var viewer = HolyAgentProgressViewer()
        try viewer.poll(fixture)
        #expect(viewer.kind(now: finished.occurredAt.addingTimeInterval(1)) == .unread)
    }

    @Test(arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex])
    func aLateToolCompletionCannotAnswerARealQuestion(source: String) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-question"
        let question = try fixture.seed(
            source: source, lifecycle: .needsUser, reason: "permission", session: session, age: -5
        )

        #expect(try fixture.run(source, "working", "tool-complete", session) == 0)
        #expect(try fixture.latest() == question)
        var viewer = HolyAgentProgressViewer()
        try viewer.poll(fixture)
        let asked = question.occurredAt.addingTimeInterval(1)
        #expect(viewer.kind(now: asked) == .needsUser)
        // Viewing an unanswered question resolves nothing.
        try viewer.read(at: asked)
        #expect(viewer.kind(now: asked.addingTimeInterval(1)) == .needsUser)

        // The answer arrives, the tool runs, and its completion is newer.
        let answered = try HolyAgentStateEnvelope(
            source: source, lifecycle: .working,
            occurredAtMilliseconds: question.occurredAtMilliseconds + 20_000,
            eventToken: "after-approval", sessionID: session, reasonCode: "tool-complete"
        )
        try viewer.poll(fixture.observation(state: answered.wireValue))
        #expect(viewer.kind(now: answered.occurredAt.addingTimeInterval(1)) == .working)
    }

    // A completion that really follows the finish (a sibling hook continued
    // the turn, or background work is still running) is work again.
    @Test(arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex])
    func aGenuinelyLaterToolCompletionAfterAFinishIsWorkAgain(source: String) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-later-completion"
        let finished = try fixture.seed(
            source: source, lifecycle: .finished, reason: "turn-finished",
            session: session, age: 10, alsoLastFinished: true
        )

        #expect(try fixture.run(source, "working", "tool-complete", session) == 0)
        let working = try fixture.latest()
        #expect(working.lifecycle == .working)
        #expect(working.occurredAtMilliseconds > finished.occurredAtMilliseconds)
        #expect(fixture.register(HolyAgentStateTransport.tmuxLastFinishedOption) == finished.wireValue)
        var viewer = HolyAgentProgressViewer()
        try viewer.poll(fixture)
        #expect(viewer.kind() == .working)
    }

    // A whole turn, as either runtime reports it: prompt, tools, finish,
    // read. Replayed deliveries of the finish and of the prompt stay single
    // facts, and no heartbeat moves the prompt or the reply register.
    @Test(arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex])
    func aTurnEndsUnreadThenReadAndReplaysStayIdempotent(source: String) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-whole-turn"
        let completion = source == HolyAgentStateSource.codex ? session + ":turn-1" : session
        var viewer = HolyAgentProgressViewer()

        #expect(try fixture.run(source, "working", "user-prompt", session) == 0)
        let prompt = try fixture.latest()
        // A transition owns the odd milliseconds: it can never share a
        // timestamp with a progress report, and inside one tick it is newer.
        #expect(prompt.occurredAtMilliseconds % 2 == 1)
        #expect(try fixture.run(source, "working", "user-prompt", session) == 0)
        #expect(try fixture.latest() == prompt)
        #expect(fixture.register(HolyAgentStateTransport.tmuxLastUsedOption) == prompt.wireValue)

        // The first completion after the prompt is a transition and is
        // announced; the ones after it renew that claim in silence.
        #expect(try fixture.run(source, "working", "tool-complete", session) == 0)
        let firstTool = try fixture.latest()
        let afterFirstTool = try fixture.ttyBytes()
        #expect(afterFirstTool.count > 0)
        for _ in 0 ..< 2 {
            #expect(try fixture.run(source, "working", "tool-complete", session) == 0)
        }
        #expect(try fixture.latest().occurredAtMilliseconds > firstTool.occurredAtMilliseconds)
        #expect(try fixture.ttyBytes() == afterFirstTool)
        #expect(fixture.register(HolyAgentStateTransport.tmuxLastUsedOption) == prompt.wireValue)
        #expect(fixture.register(HolyAgentStateTransport.tmuxLastFinishedOption) == nil)
        try viewer.poll(fixture)
        #expect(viewer.kind() == .working)

        #expect(try fixture.run(source, "finished", "turn-finished", completion, identity: session) == 0)
        let finished = try fixture.latest()
        #expect(finished.occurredAtMilliseconds % 2 == 1)
        let announced = try fixture.ttyBytes()
        #expect(try fixture.run(source, "finished", "turn-finished", completion, identity: session) == 0)
        #expect(try fixture.latest() == finished)
        #expect(try fixture.ttyBytes() == announced)
        #expect(fixture.register(HolyAgentStateTransport.tmuxLastFinishedOption) == finished.wireValue)

        try viewer.poll(fixture)
        #expect(viewer.kind() == .unread)
        try viewer.read(at: Date())
        #expect(viewer.kind() == .usedToday)

        // A delivery that arrives late and out of order changes nothing.
        try viewer.poll(fixture.observation(state: firstTool.wireValue))
        #expect(viewer.envelope == finished)
        #expect(viewer.kind() == .usedToday)
    }

    // Another hook commits a finish between this hook's read and its write.
    @Test(arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex])
    func aRenewalYieldsToAFactCommittedWhileItRan(source: String) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-yielding"
        let claim = try fixture.seed(
            source: source, lifecycle: .working, reason: "tool-complete", session: session, age: 120
        )
        let finished = try HolyAgentStateEnvelope(
            source: source, lifecycle: .finished,
            occurredAtMilliseconds: claim.occurredAtMilliseconds + 60_000,
            eventToken: "concurrent-stop", sessionID: session, reasonCode: "turn-finished"
        )

        #expect(try fixture.run(
            source, "working", "tool-complete", session,
            committing: finished, afterStateRead: 1
        ) == 0)
        #expect(try fixture.latest() == finished)
        var viewer = HolyAgentProgressViewer()
        try viewer.poll(fixture)
        #expect(viewer.kind(now: finished.occurredAt.addingTimeInterval(1)) == .unread)
    }

    // The independent review's blocker (2026-11-06). A progress hook had
    // taken its last look at the register; a question was committed; the
    // progress write then landed on top of it and the pane showed a spinner
    // over a request for input. Both hooks here are the real helper. The
    // stand-in parks the progress hook with its write issued and not yet at
    // the server, which is the latest moment another hook can still commit.
    @Test(
        arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex],
        HolyAgentTransitionFixture.allCases
    )
    func aFactCommittedWhileProgressWaitsToWriteIsNotReplaced(
        source: String, fact: HolyAgentTransitionFixture
    ) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-write-boundary"
        let claim = try fixture.seed(
            source: source, lifecycle: .working, reason: "tool-complete", session: session, age: 120
        )
        var warmViewer = HolyAgentProgressViewer()
        try warmViewer.poll(fixture)
        #expect(warmViewer.envelope == claim)

        let progress = try fixture.park(
            [source, "working", "tool-complete", session], at: .beforeStateWrite
        )
        #expect(try fixture.run(fact.arguments(source: source, session: session)) == 0)
        let committed = try fixture.latest()
        #expect(committed.lifecycle == fact.lifecycle)
        #expect(committed.reasonCode == fact.reason)
        #expect(committed.occurredAtMilliseconds > claim.occurredAtMilliseconds)

        #expect(try progress.resume() == 0)
        #expect(try fixture.latest() == committed)
        #expect(try fixture.journaled(HolyAgentStateTransport.tmuxOption) == committed.wireValue)
        if let durable = fact.durableOption {
            #expect(fixture.register(durable) == committed.wireValue)
        }
        // A viewer that was watching, and one that arrives afterwards (a
        // relaunch, another Mac): both read the fact, neither a spinner.
        var coldViewer = HolyAgentProgressViewer()
        try coldViewer.poll(fixture)
        try warmViewer.poll(fixture)
        let after = committed.occurredAt.addingTimeInterval(1)
        #expect(coldViewer.envelope == committed)
        #expect(warmViewer.envelope == committed)
        #expect(coldViewer.kind(now: after) == fact.kind)
        #expect(warmViewer.kind(now: after) == fact.kind)
        #expect(fixture.unconditionalStateWrites == 0)
    }

    // The same boundary in the order the review replayed it: the question
    // hook has committed and not yet mirrored; the progress hook, parked at
    // its write, runs to its end first; then the question hook finishes.
    @Test(arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex])
    func bothHooksRunToTheirEndAndTheQuestionStands(source: String) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-two-hooks"
        try fixture.seed(source: source, lifecycle: .working, reason: "tool-complete", session: session, age: 120)

        let progress = try fixture.park(
            [source, "working", "tool-complete", session], at: .beforeStateWrite
        )
        let asking = try fixture.park(
            HolyAgentTransitionFixture.question.arguments(source: source, session: session),
            at: .afterStateWrite
        )
        let question = try fixture.latest()
        #expect(question.lifecycle == .needsUser)

        #expect(try progress.resume() == 0)
        #expect(try fixture.latest() == question)
        #expect(try asking.resume() == 0)
        #expect(try fixture.latest() == question)
        #expect(try fixture.journaled(HolyAgentStateTransport.tmuxOption) == question.wireValue)
        var viewer = HolyAgentProgressViewer()
        try viewer.poll(fixture)
        #expect(viewer.kind(now: question.occurredAt.addingTimeInterval(1)) == .needsUser)
        #expect(fixture.unconditionalStateWrites == 0)
    }

    // The boundary from the other side. A question, a finish or a prompt is
    // held up after reading its clock; a tool completion that read a later
    // clock commits first. The fact is still the last thing that happened,
    // so it must also carry the later timestamp: a viewer or a journal that
    // already holds the completion would otherwise discard the fact as old
    // and keep the spinner.
    @Test(
        arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex],
        HolyAgentTransitionFixture.allCases
    )
    func aFactHeldUpPastNewerProgressIsStampedAfterIt(
        source: String, fact: HolyAgentTransitionFixture
    ) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-held-up"
        try fixture.seed(source: source, lifecycle: .working, reason: "tool-complete", session: session, age: 120)
        var warmViewer = HolyAgentProgressViewer()
        try warmViewer.poll(fixture)

        let delayed = try fixture.park(
            fact.arguments(source: source, session: session), at: .beforeStateWrite
        )
        #expect(try fixture.run([source, "working", "tool-complete", session]) == 0)
        let completion = try fixture.latest()
        #expect(completion.reasonCode == "tool-complete")
        try warmViewer.poll(fixture)
        #expect(warmViewer.envelope == completion)

        #expect(try delayed.resume() == 0)
        let committed = try fixture.latest()
        #expect(committed.lifecycle == fact.lifecycle)
        #expect(committed.reasonCode == fact.reason)
        #expect(committed.occurredAtMilliseconds > completion.occurredAtMilliseconds)
        #expect(committed.occurredAtMilliseconds % 2 == 1)
        #expect(try fixture.journaled(HolyAgentStateTransport.tmuxOption) == committed.wireValue)
        if let durable = fact.durableOption {
            #expect(fixture.register(durable) == committed.wireValue)
        }
        try warmViewer.poll(fixture)
        #expect(warmViewer.envelope == committed)
        #expect(warmViewer.kind(now: committed.occurredAt.addingTimeInterval(1)) == fact.kind)
        #expect(fixture.unconditionalStateWrites == 0)
    }

    // A harness can deliver one fact twice at once. The delivery that loses
    // the write finds its own fact already in the register and stands down:
    // one event, one announcement, one durable copy.
    @Test(
        arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex],
        HolyAgentTransitionFixture.allCases
    )
    func aFactDeliveredTwiceAtOnceStaysOneEvent(
        source: String, fact: HolyAgentTransitionFixture
    ) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-delivered-twice"
        try fixture.seed(source: source, lifecycle: .working, reason: "tool-complete", session: session, age: 120)

        let first = try fixture.park(
            fact.arguments(source: source, session: session), at: .beforeStateWrite
        )
        #expect(try fixture.run(fact.arguments(source: source, session: session)) == 0)
        let committed = try fixture.latest()
        let announced = try fixture.ttyBytes()
        #expect(announced.count > 0)

        #expect(try first.resume() == 0)
        #expect(try fixture.latest() == committed)
        #expect(try fixture.ttyBytes() == announced)
        if let durable = fact.durableOption {
            #expect(fixture.register(durable) == committed.wireValue)
        }
        #expect(try fixture.journaled(HolyAgentStateTransport.tmuxOption) == committed.wireValue)
        #expect(fixture.unconditionalStateWrites == 0)
    }

    // The write is one tmux command, not a lock a hook holds. A hook killed
    // with its write issued, or with its write committed and nothing after
    // it done, leaves nothing for a later hook to wait on.
    @Test(arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex])
    func aHookKilledAtItsWriteStrandsNoLaterHook(source: String) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-killed"
        let claim = try fixture.seed(
            source: source, lifecycle: .working, reason: "tool-complete", session: session, age: 120
        )

        let unwritten = try fixture.park(
            [source, "working", "tool-complete", session], at: .beforeStateWrite
        )
        unwritten.kill()
        #expect(try fixture.latest() == claim)
        #expect(try fixture.run(HolyAgentTransitionFixture.question.arguments(source: source, session: session)) == 0)
        let question = try fixture.latest()
        #expect(question.lifecycle == .needsUser)

        // Dead with the finish in the latest register and no durable copy,
        // no journal row and no announcement.
        let finish = HolyAgentTransitionFixture.finish.arguments(source: source, session: session)
        let halfDone = try fixture.park(finish, at: .afterStateWrite)
        halfDone.kill()
        let finished = try fixture.latest()
        #expect(finished.lifecycle == .finished)
        #expect(finished.occurredAtMilliseconds > question.occurredAtMilliseconds)
        #expect(fixture.register(HolyAgentStateTransport.tmuxLastFinishedOption) == nil)

        // The harness delivers the finish again: the same event is repaired,
        // not a second one minted.
        #expect(try fixture.run(finish) == 0)
        #expect(try fixture.latest() == finished)
        #expect(fixture.register(HolyAgentStateTransport.tmuxLastFinishedOption) == finished.wireValue)
        #expect(try fixture.journaled(HolyAgentStateTransport.tmuxOption) == finished.wireValue)

        #expect(try fixture.run([source, "working", "user-prompt", session]) == 0)
        #expect(try fixture.run([source, "working", "tool-complete", session]) == 0)
        var viewer = HolyAgentProgressViewer()
        try viewer.poll(fixture)
        #expect(viewer.kind() == .working)
        #expect(fixture.unconditionalStateWrites == 0)
    }

    // The review's guardrail (2026-11-06): no path may write past the
    // comparison. If tmux refuses a comparison and the register then reads
    // exactly as it did, the comparison cannot be trusted for that pane, and
    // a reread followed by a plain write would reopen the very window this
    // change closes. The hook ends, having written nothing, and says so.
    @Test(arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex])
    func aComparisonThatNeverAgreesEndsTheHookWithNothingWritten(source: String) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-refused"
        // Establish the independently guarded owner first. This test refuses
        // lifecycle comparisons; initial ownership refusal is covered separately.
        #expect(try fixture.run(source, "idle", "session-start", session) == 0)
        let initialOSC = try fixture.ttyBytes()
        let claim = try fixture.seed(
            source: source, lifecycle: .working, reason: "tool-complete", session: session, age: 120
        )

        for fact in HolyAgentTransitionFixture.allCases {
            let refused = try fixture.report(
                fact.arguments(source: source, session: session), refusingComparison: true
            )
            #expect(refused.status == 1)
            #expect(refused.complaint.contains("tmux refused the comparison"))
            #expect(refused.complaint.contains("nothing was written"))
            #expect(try fixture.latest() == claim)
            if let durable = fact.durableOption {
                #expect(fixture.register(durable) == nil)
            }
        }
        // Progress that is refused is progress that lost: nothing to report.
        #expect(try fixture.run(
            [source, "working", "tool-complete", session], refusingComparison: true
        ) == 0)
        #expect(try fixture.latest() == claim)
        #expect(try fixture.ttyBytes() == initialOSC)
        #expect(fixture.unconditionalStateWrites == 0)

        // The same pane, once tmux answers again.
        #expect(try fixture.run(HolyAgentTransitionFixture.question.arguments(source: source, session: session)) == 0)
        #expect(try fixture.latest().lifecycle == .needsUser)
    }

    // A register holding something no hook wrote cannot be named inside a
    // tmux comparison. It is not written over without one either: that it
    // is malformed says nothing about whether a real question is about to
    // land on it. Every hook on that pane fails until the value is gone.
    @Test(arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex])
    func aRegisterOutsideTheWireAlphabetIsNeverWrittenOver(source: String) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-foreign-register"
        let foreign = "left by #{pane_id}, somebody else"
        try fixture.set(HolyAgentStateTransport.tmuxOption, to: foreign)

        let hooks = [[source, "working", "tool-complete", session]]
            + HolyAgentTransitionFixture.allCases.map { $0.arguments(source: source, session: session) }
        for arguments in hooks {
            let refused = try fixture.report(arguments)
            #expect(refused.status == 1)
            #expect(refused.complaint.contains("a value no Holy hook writes"))
            #expect(refused.complaint.contains("nothing was written"))
            // The reason, never the value: a foreign register is not Holy's to repeat.
            #expect(!refused.complaint.contains("somebody else"))
        }
        for fact in HolyAgentTransitionFixture.allCases {
            if let durable = fact.durableOption {
                #expect(fixture.register(durable) == nil)
            }
        }
        #expect(fixture.register(HolyAgentStateTransport.tmuxOption) == foreign)
        #expect(try fixture.ttyBytes().isEmpty)
        #expect(fixture.unconditionalStateWrites == 0)
        #expect(fixture.comparisonsIssued == 0)
    }

    // Hooks of every kind running at once, round after round. Whatever
    // order the server takes their writes in, the lifecycle register only
    // moves forward: no value is replaced by an older one, so no viewer and
    // no journal is left holding a fact the pane has gone behind.
    @Test(arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex])
    func hooksOfEveryKindRunningTogetherOnlyMoveTheRegisterForward(source: String) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-mixed"
        #expect(try fixture.run([source, "working", "user-prompt", session]) == 0)

        for _ in 0 ..< HolyAgentStateHelperFixture.parallelBatches {
            var hooks = Array(
                repeating: [source, "working", "tool-complete", session],
                count: HolyAgentStateHelperFixture.hooksPerParallelBatch
            )
            hooks += HolyAgentTransitionFixture.allCases.map { $0.arguments(source: source, session: session) }
            let statuses = try fixture.runTogether(hooks.shuffled())
            #expect(statuses.allSatisfy { $0 == 0 }, "a hook failed: \(statuses)")
        }

        let history = try fixture.stateHistory()
        #expect(history.count > HolyAgentStateHelperFixture.parallelBatches)
        for (earlier, later) in zip(history, history.dropFirst()) {
            #expect(
                later == earlier || later.occurredAtMilliseconds > earlier.occurredAtMilliseconds,
                "\(later.wireValue) replaced the newer \(earlier.wireValue)"
            )
        }
        #expect(try fixture.latest() == history.last)
        #expect(fixture.unconditionalStateWrites == 0)

        // One more hook on its own: pane and journal agree exactly.
        #expect(try fixture.run([source, "working", "tool-complete", session]) == 0)
        #expect(try fixture.journaled(HolyAgentStateTransport.tmuxOption) == fixture.latest().wireValue)
    }

    // A register can still be found behind its finish: helpers before
    // generation 9 wrote without the comparison, and a host keeps its helper
    // until its bridge is upgraded. The durable finish register witnesses
    // the order, and every viewer reads the session as finished.
    @Test(arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex])
    func aRegisterLeftBehindItsFinishStillReadsAsFinished(source: String) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-left-behind"
        let overwritten = try fixture.seed(
            source: source, lifecycle: .working, reason: "tool-complete", session: session, age: 30
        )
        let finished = try HolyAgentStateEnvelope(
            source: source, lifecycle: .finished,
            occurredAtMilliseconds: overwritten.occurredAtMilliseconds + 5_000,
            eventToken: "earlier-generation-stop", sessionID: session, reasonCode: "turn-finished"
        )
        try fixture.set(HolyAgentStateTransport.tmuxLastFinishedOption, to: finished.wireValue)

        // A viewer that never saw the finish arrive (a relaunch, another Mac).
        var coldViewer = HolyAgentProgressViewer()
        try coldViewer.poll(fixture)
        #expect(coldViewer.envelope == finished)
        #expect(coldViewer.kind(now: finished.occurredAt.addingTimeInterval(1)) == .unread)
        #expect(coldViewer.kind(now: finished.occurredAt.addingTimeInterval(lease + 60)) == .unread)
    }

    // Tools that run in parallel finish together, and so do their hooks.
    // Reports that read the clock in the same millisecond must not leave two
    // different values under one timestamp: the host journal refuses to
    // settle that, the hook fails, and every viewer of the host stops
    // reading registers until the pane publishes again.
    @Test(arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex])
    func toolCompletionsThatFinishTogetherNeverConflictInTheJournal(source: String) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-parallel"
        #expect(try fixture.run(source, "working", "user-prompt", session) == 0)

        for _ in 0 ..< HolyAgentStateHelperFixture.parallelBatches {
            let statuses = try fixture.runTogether(
                source, "working", "tool-complete", session,
                count: HolyAgentStateHelperFixture.hooksPerParallelBatch
            )
            #expect(statuses.allSatisfy { $0 == 0 }, "a hook failed: \(statuses)")
            let latest = try fixture.latest()
            #expect(latest.lifecycle == .working)
            #expect(latest.reasonCode == "tool-complete")
            #expect(latest.eventToken == "\(latest.occurredAtMilliseconds)-progress")
            // The journal never refuses the pane's value: it holds the same
            // event or a newer report from the same batch, and where the two
            // share a timestamp they are one and the same value.
            let journaled = try HolyAgentStateEnvelope(
                wireValue: try #require(try fixture.journaled(HolyAgentStateTransport.tmuxOption))
            )
            #expect(journaled.occurredAtMilliseconds >= latest.occurredAtMilliseconds)
            if journaled.occurredAtMilliseconds == latest.occurredAtMilliseconds {
                #expect(journaled == latest)
            }
            #expect(journaled.lifecycleFactIdentity == latest.lifecycleFactIdentity)
        }

        // One more completion on its own: pane and journal agree exactly.
        #expect(try fixture.run(source, "working", "tool-complete", session) == 0)
        #expect(try fixture.journaled(HolyAgentStateTransport.tmuxOption) == fixture.latest().wireValue)

        // The turn can still end, be announced, and be read as finished.
        let completion = source == HolyAgentStateSource.codex ? session + ":turn-1" : session
        #expect(try fixture.run(source, "finished", "turn-finished", completion, identity: session) == 0)
        let finished = try fixture.latest()
        #expect(finished.lifecycle == .finished)
        #expect(try fixture.journaled(HolyAgentStateTransport.tmuxOption) == finished.wireValue)
        var viewer = HolyAgentProgressViewer()
        try viewer.poll(fixture)
        #expect(viewer.kind() == .unread)
    }

    // Writes the generated helper where TEST_RUNNER_HOLY_AGENT_HELPER_EXPORT
    // names, so the saved investigation probe can be pointed at the exact
    // script this build would install. Without the variable it only checks
    // that the script is the generation the installer will accept.
    @Test func theGeneratedHelperCanBeExportedForTheSavedProbe() throws {
        #expect(HolyAgentStateBridge.isOwnedHelperScript(HolyAgentStateBridge.helperScript))
        let environment = ProcessInfo.processInfo.environment
        // The stand-in goes out beside it, so a replay outside this suite
        // runs the same two files these cases ran.
        for (variable, script) in [
            ("HOLY_AGENT_HELPER_EXPORT", HolyAgentStateBridge.helperScript),
            ("HOLY_AGENT_TMUX_STAND_IN_EXPORT", HolyAgentStateHelperFixture.standIn),
        ] {
            guard let path = environment[variable] else { continue }
            try Data(script.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
            #expect(try String(contentsOfFile: path, encoding: .utf8) == script)
        }
    }

    // A register write that fails is reported, announces nothing, and leaves
    // the claim that was there.
    @Test func aRenewalThatCannotBeWrittenFailsWithoutSideEffects() throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: HolyAgentStateSource.claude)
        defer { fixture.remove() }
        let session = "conversation-unwritable"
        let claim = try fixture.seed(
            source: HolyAgentStateSource.claude, lifecycle: .working,
            reason: "tool-complete", session: session, age: 120
        )
        #expect(try fixture.run(
            HolyAgentStateSource.claude, "working", "tool-complete", session,
            failingOption: HolyAgentStateTransport.tmuxOption
        ) == 1)
        #expect(try fixture.latest() == claim)
        #expect(try fixture.ttyBytes().isEmpty)
    }
}

/// The consumer half, in the order the workspace store applies one monitor
/// observation: durable finish, durable prompt, latest lifecycle, shared seen.
/// The latest lifecycle goes through `HolyAgentStateIngestion`, the same two
/// rules the store and `HolySession` apply.
struct HolyAgentProgressViewer {
    private(set) var envelope: HolyAgentStateEnvelope?
    private(set) var observedAt: Date?
    private(set) var metadata = HolySessionAttentionMetadata(sessionID: UUID())
    private var producerProcessAlive: Bool?

    mutating func poll(_ fixture: HolyAgentStateHelperFixture) throws {
        try poll(fixture.observation())
    }

    mutating func poll(_ observation: HolyTmuxAgentStateObservation) throws {
        producerProcessAlive = observation.producerHasLiveProcess
        if let finished = observation.lastFinishedEnvelope {
            _ = metadata.recordFinished(envelope: finished, observedAt: observation.observedAt)
        }
        if let used = observation.lastUsedEnvelope {
            _ = metadata.recordUsed(envelope: used, observedAt: observation.observedAt)
        }
        if let incoming = HolyAgentStateIngestion.latest(
            current: observation.envelope, lastFinished: observation.lastFinishedEnvelope
        ), HolyAgentStateIngestion.replaces(
            incoming, held: envelope, heldSince: observedAt, at: observation.observedAt
        ) {
            envelope = incoming
            observedAt = observation.observedAt
        }
        if let envelope {
            _ = metadata.record(envelope: envelope, observedAt: observedAt ?? observation.observedAt)
        }
        if let seen = observation.seenState {
            _ = metadata.applySharedSeenState(seen, observedAt: observation.observedAt)
        }
    }

    /// Focused viewing, as `updateAttentionMetadata(markSeen:)` shares it:
    /// the newest producer event, or the lease deadline once it has passed.
    mutating func read(at date: Date) throws {
        var eventAt = metadata.latestAuthoritativeEventAtMilliseconds
        if let envelope, HolyAgentNotificationPolicy.isWorkingLeaseExpired(envelope, at: date) {
            eventAt = max(
                eventAt ?? 0,
                HolyAgentNotificationPolicy.alertOccurredAtMilliseconds(envelope: envelope, observedAt: date)
            )
        }
        let watermark = try #require(eventAt)
        let seen = try #require(HolyAgentSeenState.seen(
            acknowledgingEventAtMilliseconds: watermark,
            at: date,
            after: metadata.sharedSeenState
        ))
        _ = metadata.applySharedSeenState(seen, observedAt: date)
    }

    func kind(now: Date = Date()) -> HolySessionAttentionKind {
        let lifecycleOccurredAt = envelope.map {
            $0.lifecycle == .working ? $0.occurredAt : min($0.occurredAt, observedAt ?? now)
        }
        let lastUsedAt = metadata.lastUsedAt ?? .distantPast
        return HolySessionIndicatorPolicy.kind(for: .init(
            lifecycle: envelope?.lifecycle,
            lifecycleOccurredAt: lifecycleOccurredAt,
            processExited: false,
            lastAgentFinishedAt: metadata.lastAgentFinishedAt,
            lastSeenAt: metadata.lastSeenAt,
            lastSeenAuthoritativeEventAt: metadata.acknowledgedAuthoritativeEventAt,
            lastUsedAt: lastUsedAt,
            producerProcessAlive: producerProcessAlive,
            producerLastOutputAt: nil,
            lastActivityAt: [
                lastUsedAt, metadata.lastAgentFinishedAt,
                metadata.lastSeenAt, metadata.lastAuthoritativeEventOccurredAt,
            ].compactMap { $0 }.filter { $0 != .distantPast }.max(),
            scrapePhase: .working,
            now: now
        ))
    }
}

/// The lifecycle facts a harness reports beside its tool completions, as
/// the installed hooks pass them to the helper. Claude reports all three.
/// Codex reports the prompt and the finish; the helper takes a question
/// from any source, so the cases hold it to the same law.
enum HolyAgentTransitionFixture: String, CaseIterable, Sendable {
    case question
    case finish
    case prompt

    var lifecycle: HolyAgentLifecycleState {
        switch self {
        case .question: .needsUser
        case .finish: .finished
        case .prompt: .working
        }
    }

    var reason: String {
        switch self {
        case .question: "permission"
        case .finish: "turn-finished"
        case .prompt: "user-prompt"
        }
    }

    /// The independent register this fact is also copied to, if it has one.
    var durableOption: String? {
        switch self {
        case .question: nil
        case .finish: HolyAgentStateTransport.tmuxLastFinishedOption
        case .prompt: HolyAgentStateTransport.tmuxLastUsedOption
        }
    }

    /// What the roster draws once this fact is the newest and unread.
    var kind: HolySessionAttentionKind {
        switch self {
        case .question: .needsUser
        case .finish: .unread
        case .prompt: .working
        }
    }

    /// The helper's arguments. Codex names a finished turn by its own
    /// identifier and passes the conversation beside it.
    func arguments(source: String, session: String) -> [String] {
        let head = [source, lifecycle.rawValue, reason]
        if self == .finish, source == HolyAgentStateSource.codex {
            return head + [session + ":turn-1", session]
        }
        return head + [session]
    }
}

/// The real generated helper beside a file-backed tmux stand-in.
final class HolyAgentStateHelperFixture {
    /// A compiled fixture parent keeps a stable executable name and real
    /// terminal ancestry. Copying Apple's protected shell binaries is killed
    /// by macOS and is not a valid process fixture.
    static func buildNativeProducer(at executable: URL) throws {
        let source = executable.appendingPathExtension("c")
        try """
        #include <unistd.h>
        #include <sys/wait.h>
        #include <errno.h>
        int main(int argc, char **argv) {
            if (argc < 2) return 64;
            pid_t child = fork();
            if (child < 0) return 71;
            if (child == 0) { argv[0] = "/bin/sh"; execv(argv[0], argv); _exit(127); }
            int status;
            while (waitpid(child, &status, 0) < 0) { if (errno != EINTR) return 71; }
            return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
        }
        """.write(to: source, atomically: true, encoding: .utf8)
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
        compiler.arguments = [source.path, "-o", executable.path]
        let output = Pipe()
        compiler.standardOutput = output
        compiler.standardError = output
        try compiler.run()
        let message = String(bytes: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "Invalid compiler output"
        compiler.waitUntilExit()
        try #require(compiler.terminationStatus == 0, "Native fixture compiler: \(message)")
    }

    /// Where the stand-in can park a hook: with its write of the lifecycle
    /// register issued and not yet at the server, or with that write
    /// committed and nothing after it done.
    enum ParkingPoint: String {
        case beforeStateWrite = "before-state-write"
        case afterStateWrite = "after-state-write"
    }

    /// A hook the stand-in is holding at a `ParkingPoint`.
    final class ParkedHook {
        private let process: Process
        private let resumeURL: URL

        fileprivate init(process: Process, resumeURL: URL) {
            self.process = process
            self.resumeURL = resumeURL
        }

        /// Lets the hook run to its end and returns its exit status.
        func resume() throws -> Int32 {
            try Data().write(to: resumeURL)
            process.waitUntilExit()
            return process.terminationStatus
        }

        /// The hook dies where it stands, as it does when its harness is
        /// killed. What it had its stand-in doing is abandoned with it.
        func kill() {
            Darwin.kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
    }

    /// How often `park` looks for the stand-in's "parked" file.
    private static let parkingPollInterval: TimeInterval = 0.005

    let root: URL
    private let helperURL: URL
    private let binURL: URL
    private let stateURL: URL
    private let ttyURL: URL
    private let runtime: String
    private let mannaSession: String?
    private let endpoint = HolyTmuxAgentStateEndpoint(
        hostID: UUID(), hostLabel: "Fixture", location: .local, socketName: "fixture"
    )

    init(runtime: String, helperScript: String = HolyAgentStateBridge.helperScript, mannaSession: String? = nil) throws {
        self.runtime = runtime
        self.mannaSession = mannaSession
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-progress-\(UUID().uuidString)", isDirectory: true)
        helperURL = root.appendingPathComponent("agent-state-hook.sh")
        binURL = root.appendingPathComponent("bin", isDirectory: true)
        stateURL = root.appendingPathComponent("tmux-state", isDirectory: true)
        ttyURL = root.appendingPathComponent("tty-capture")
        try FileManager.default.createDirectory(at: binURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stateURL, withIntermediateDirectories: true)
        try Data(helperScript.utf8).write(to: helperURL, options: .atomic)
        try Data(Self.tmuxStandIn.utf8).write(to: binURL.appendingPathComponent("tmux"), options: .atomic)
        try Data(Self.processStandIn.utf8).write(to: binURL.appendingPathComponent("ps"), options: .atomic)
        for url in [helperURL, binURL.appendingPathComponent("tmux"), binURL.appendingPathComponent("ps")] {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
        try Data().write(to: ttyURL)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    func register(_ option: String) -> String? {
        let url = stateURL.appendingPathComponent(String(option.dropFirst()))
        guard let value = try? String(contentsOf: url, encoding: .utf8), !value.isEmpty else { return nil }
        return value
    }

    func latest() throws -> HolyAgentStateEnvelope {
        try HolyAgentStateEnvelope(wireValue: try #require(register(HolyAgentStateTransport.tmuxOption)))
    }

    func ttyBytes() throws -> Data {
        try Data(contentsOf: ttyURL)
    }

    /// Writes a register the way an earlier hook left it. A negative age
    /// dates the fact after "now": it was committed after the next hook took
    /// its clock reading.
    @discardableResult
    func seed(
        source: String,
        lifecycle: HolyAgentLifecycleState,
        reason: String,
        session: String,
        age: TimeInterval,
        alsoLastFinished: Bool = false
    ) throws -> HolyAgentStateEnvelope {
        let milliseconds = Int64((Date().timeIntervalSince1970 - age) * 1_000)
        let envelope = try HolyAgentStateEnvelope(
            source: source, lifecycle: lifecycle, occurredAtMilliseconds: milliseconds,
            eventToken: "\(milliseconds)-seed", sessionID: session, reasonCode: reason
        )
        try write(envelope.wireValue, to: HolyAgentStateTransport.tmuxOption)
        if alsoLastFinished {
            try write(envelope.wireValue, to: HolyAgentStateTransport.tmuxLastFinishedOption)
        }
        return envelope
    }

    /// One parallel tool batch: Claude Code and Codex both run several tools
    /// at once, and each completion starts its own hook process.
    static let hooksPerParallelBatch = 8
    static let parallelBatches = 6

    private var baseEnvironment: [String: String] {
        [
            "PATH": "\(binURL.path):/usr/bin:/bin",
            "HOME": root.path,
            "TMUX": "\(root.path)/socket,1,0",
            "TMUX_PANE": "%1",
            "HOLY_AGENT_STATE_TTY": ttyURL.path,
            "HOLY_HOST_STATE_DATABASE": journalURL.path,
            "HOLY_FAKE_TMUX_STATE_DIR": stateURL.path,
            "HOLY_FAKE_TMUX_RUNTIME": runtime,
            "HOLY_FAKE_MANNA_SESSION": mannaSession ?? "",
        ]
    }

    private var journalURL: URL {
        root.appendingPathComponent("host.sqlite3")
    }

    /// Starts `count` hooks before waiting on any of them, as a harness does
    /// when parallel tools return together.
    func runTogether(
        _ source: String,
        _ lifecycle: String,
        _ reason: String,
        _ session: String,
        count: Int
    ) throws -> [Int32] {
        try runTogether(Array(repeating: [source, lifecycle, reason, session], count: count))
    }

    /// Starts one hook per argument list before waiting on any of them.
    func runTogether(_ hooks: [[String]]) throws -> [Int32] {
        let processes = try hooks.map { arguments -> Process in
            let process = hook(arguments, environment: baseEnvironment)
            try process.run()
            return process
        }
        return processes.map { process in
            process.waitUntilExit()
            return process.terminationStatus
        }
    }

    /// Runs one hook to its end. `refusingComparison` makes the stand-in
    /// answer every compare-and-set as if the register had changed.
    func run(_ arguments: [String], refusingComparison: Bool = false) throws -> Int32 {
        try report(arguments, refusingComparison: refusingComparison).status
    }

    /// The same, with what the hook wrote to standard error.
    func report(
        _ arguments: [String], refusingComparison: Bool = false
    ) throws -> (status: Int32, complaint: String) {
        var environment = baseEnvironment
        if refusingComparison {
            environment["HOLY_FAKE_TMUX_REFUSE_COMPARISON"] = "1"
        }
        let process = hook(arguments, environment: environment)
        let complaint = Pipe()
        process.standardError = complaint
        try process.run()
        let data = complaint.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(bytes: data, encoding: .utf8) ?? "")
    }

    /// Starts one hook and returns once the stand-in has parked it.
    func park(_ arguments: [String], at point: ParkingPoint) throws -> ParkedHook {
        let name = UUID().uuidString
        var environment = baseEnvironment
        environment["HOLY_FAKE_TMUX_PARK_AT"] = point.rawValue
        environment["HOLY_FAKE_TMUX_PARK_NAME"] = name
        let process = hook(arguments, environment: environment)
        try process.run()
        let parked = stateURL.appendingPathComponent(".parked-\(name)")
        while !FileManager.default.fileExists(atPath: parked.path) {
            try #require(process.isRunning, "the hook ended before it reached \(point.rawValue)")
            Thread.sleep(forTimeInterval: Self.parkingPollInterval)
        }
        return ParkedHook(process: process, resumeURL: stateURL.appendingPathComponent(".resume-\(name)"))
    }

    private func hook(_ arguments: [String], environment: [String: String]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [helperURL.path] + arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    /// Every value the helper committed to the lifecycle register, in the
    /// order the stand-in took the writes.
    func stateHistory() throws -> [HolyAgentStateEnvelope] {
        try String(contentsOf: stateURL.appendingPathComponent(".state-history"), encoding: .utf8)
            .split(separator: "\n")
            .map { try HolyAgentStateEnvelope(wireValue: String($0)) }
    }

    /// How many times a hook wrote the lifecycle register with a plain
    /// `set-option`, which no comparison guards.
    var unconditionalStateWrites: Int {
        lineCount(".unconditional-state-writes")
    }

    /// How many compare-and-set commands hooks issued on the lifecycle
    /// register.
    var comparisonsIssued: Int {
        lineCount(".state-comparisons")
    }

    private func lineCount(_ name: String) -> Int {
        guard let log = try? String(contentsOf: stateURL.appendingPathComponent(name), encoding: .utf8) else {
            return 0
        }
        return log.split(separator: "\n").count
    }

    /// Puts a value in a register without any hook, as a test's starting
    /// state: something an earlier helper, or nobody Holy knows, left there.
    func set(_ option: String, to value: String) throws {
        try write(value, to: option)
    }

    /// The host journal's copy of one register, read with the system sqlite3.
    func journaled(_ option: String) throws -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [
            "-readonly", journalURL.path,
            "SELECT wire_value FROM host_indicator_state WHERE option_name = '\(option)';",
        ]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "sqlite3 could not read the fixture journal")
        let value = try #require(String(bytes: data, encoding: .utf8))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    func run(
        _ source: String,
        _ lifecycle: String,
        _ reason: String,
        _ session: String,
        identity: String? = nil,
        committing concurrent: HolyAgentStateEnvelope? = nil,
        afterStateRead read: Int = 1,
        failingOption: String? = nil
    ) throws -> Int32 {
        var environment = baseEnvironment
        if let concurrent {
            try? FileManager.default.removeItem(at: stateURL.appendingPathComponent(".state-reads"))
            environment["HOLY_FAKE_TMUX_COMMIT_AFTER_STATE_READ"] = String(read)
            environment["HOLY_FAKE_TMUX_COMMIT_WIRE"] = concurrent.wireValue
            if concurrent.lifecycle == .finished {
                environment["HOLY_FAKE_TMUX_COMMIT_FINISHED"] = "1"
            }
        }
        if let failingOption {
            environment["HOLY_FAKE_TMUX_FAIL_OPTION"] = failingOption
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [helperURL.path, source, lifecycle, reason, session] + (identity.map { [$0] } ?? [])
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    func runNative(_ source: String, _ lifecycle: String, _ reason: String, payload: [String: Any]) throws -> Int32 {
        let process = hook([source, lifecycle, reason, "--native"], environment: baseEnvironment)
        let input = Pipe()
        process.standardInput = input
        input.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: payload))
        try input.fileHandleForWriting.close()
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// One monitor row, parsed by the app's own register parser. `state`
    /// substitutes the latest register, for a delivery the pane never held.
    func observation(
        state: String? = nil,
        observedAt: Date = Date()
    ) throws -> HolyTmuxAgentStateObservation {
        let row = [
            "fixture", "%1",
            state ?? register(HolyAgentStateTransport.tmuxOption) ?? "",
            register(HolyAgentStateTransport.tmuxLastFinishedOption) ?? "",
            register(HolyAgentStateTransport.tmuxLastUsedOption) ?? "",
            register(HolyAgentStateTransport.tmuxSeenOption) ?? "",
            "0", "node", "0", "",
            register("@holy_harness_identity_v1") ?? "",
        ].joined(separator: "\u{1F}")
        let observations = try HolyTmuxAgentStateMonitor.parse(
            stdout: row, endpoint: endpoint, observedAt: observedAt
        )
        return try #require(observations.values.first)
    }

    private func write(_ value: String, to option: String) throws {
        try Data(value.utf8).write(to: stateURL.appendingPathComponent(String(option.dropFirst())), options: .atomic)
    }

    /// The stand-in, for the case that exports it beside the helper.
    static var standIn: String { tmuxStandIn }

    /// Process-table evidence for this disposable fixture only. The producer
    /// executes its real admission path; no test bypass exists in production.
    static let processStandIn = #"""
    #!/usr/bin/python3
    import os
    native = os.environ.get("HOLY_FAKE_TMUX_RUNTIME") or "claude"
    native = "agy" if native in ("gemini", "antigravity") else native
    print(str(os.getppid()) + " 3000 ?? Tue Nov 24 00:00:00 2026 /usr/bin/python3")
    print("3000 2000 ttysFixture Tue Nov 24 00:00:00 2026 /fixture/" + native)
    print("2000 1 ttysFixture Tue Nov 24 00:00:00 2026 /bin/zsh")
    """# + "\n"

    /// `tmux` as the helper and its journal call it, backed by one file per
    /// option. Two hooks interleave on a real pane, and a test has three
    /// ways to arrange that: `HOLY_FAKE_TMUX_COMMIT_AFTER_STATE_READ`
    /// commits another hook's fact right after the helper's Nth read of the
    /// lifecycle register; `HOLY_FAKE_TMUX_PARK_AT` holds a real hook at its
    /// write while other real hooks run; and hooks started together simply
    /// race. `if-shell -F` is tmux's compare-and-set: a tmux server runs one
    /// command at a time, and the stand-in takes a lock for the same effect.
    private static let tmuxStandIn = #"""
    #!/bin/sh
    if [ "${1:-}" = "-S" ]; then shift 2; fi
    state=${HOLY_FAKE_TMUX_STATE_DIR:?}
    last=""
    for argument in "$@"; do last=$argument; done
    # Holds this hook at one point of its run until the test resumes it or
    # removes the fixture.
    park() {
      [ "${HOLY_FAKE_TMUX_PARK_AT:-}" = "$1" ] || return 0
      : > "$state/.parked-$HOLY_FAKE_TMUX_PARK_NAME"
      until [ -e "$state/.resume-$HOLY_FAKE_TMUX_PARK_NAME" ]; do
        [ -d "$state" ] || exit 1
        sleep 0.01
      done
    }
    # Replaces a register in one step, so no reader sees half a value, and
    # keeps the lifecycle register's history in the order it was written.
    commit() {
      printf '%s' "$2" > "$state/$1.$$" && mv -f "$state/$1.$$" "$state/$1" || return 1
      [ "$1" != "holy_agent_state_v1" ] || printf '%s\n' "$2" >> "$state/.state-history"
    }
    case "$1" in
      list-panes|display-message)
        /usr/bin/python3 - "$state" "$@" <<'PYTMUX'
    import os, pathlib, re, sys
    root = pathlib.Path(sys.argv[1])
    values = {
        "socket_path": str(root / "socket"), "session_name": os.environ.get("HOLY_FAKE_MANNA_SESSION") or "fixture", "session_id": "$1",
        "pane_id": "%1", "window_index": "0", "pane_index": "0", "pane_dead": "0",
        "pane_current_command": "node", "window_activity": "0",
        "@holy_runtime": "" if os.environ.get("HOLY_FAKE_MANNA_SESSION") else os.environ.get("HOLY_FAKE_TMUX_RUNTIME", ""),
        "@holy_agent_state_owner_v1": os.environ.get("HOLY_FAKE_TMUX_OWNER", ""),
        "@holy_host_state_db_v1": str(root / "host.sqlite3"),
        "pid": "1", "start_time": "1", "pane_pid": "2000", "pane_tty": "/dev/ttysFixture",
    }
    for key in ("@holy_agent_state_v1", "@holy_agent_last_finished_v1", "@holy_agent_last_used_v1",
                "@holy_harness_identity_v1", "@holy_seen_v1", "@holy_watcher_v1", "@holy_hook_owner_v1", "@holy_harness_metadata_v1",
                "@holy_model_label", "@holy_model_source", "@holy_claude_model_enabled",
                "@holy_runtime", "@holy_agent_state_owner_v1"):
        path = root / key[1:]
        values[key] = path.read_text() if path.exists() else values.get(key, "")
    command = []
    for argument in sys.argv[2:] + [";"]:
        if argument == ";":
            print(re.sub(r"#\{([^}]+)\}", lambda match: values.get(match[1], ""), command[-1]))
            command = []
        else:
            command.append(argument)
    PYTMUX
        ;;
      show-options)
        name=$(printf '%s' "$last" | sed 's/^@//')
        if [ -f "$state/$name" ]; then cat "$state/$name"; fi
        if [ "$last" = "@holy_agent_state_v1" ] && [ -n "${HOLY_FAKE_TMUX_COMMIT_AFTER_STATE_READ:-}" ]; then
          reads=$(( $(cat "$state/.state-reads" 2>/dev/null || printf 0) + 1 ))
          printf '%s' "$reads" > "$state/.state-reads"
          if [ "$reads" -eq "$HOLY_FAKE_TMUX_COMMIT_AFTER_STATE_READ" ]; then
            commit "$name" "$HOLY_FAKE_TMUX_COMMIT_WIRE"
            if [ -n "${HOLY_FAKE_TMUX_COMMIT_FINISHED:-}" ]; then
              commit holy_agent_last_finished_v1 "$HOLY_FAKE_TMUX_COMMIT_WIRE"
            fi
          fi
        fi
        ;;
      set-option)
        option=""
        value=""
        while [ "$#" -gt 0 ]; do
          case "$1" in
            @*) option=$1; shift; value=${1:-}; break ;;
          esac
          shift
        done
        if [ "$option" = "@holy_agent_state_v1" ]; then
          # A write no comparison guards. The cases count these.
          printf '%s\n' "$value" >> "$state/.unconditional-state-writes"
          park before-state-write
        fi
        if [ -n "${HOLY_FAKE_TMUX_FAIL_OPTION:-}" ] && [ "$option" = "$HOLY_FAKE_TMUX_FAIL_OPTION" ]; then
          exit 1
        fi
        if [ -n "$option" ]; then
          commit "$(printf '%s' "$option" | sed 's/^@//')" "$value" || exit 1
        fi
        [ "$option" != "@holy_agent_state_v1" ] || park after-state-write
        ;;
      if-shell)
        # The one form the helper issues:
        #   if-shell -F -t <pane> '#{==:#{@<option>},<expected>}' '<then>' '<else>'
        # with branches made of `set-option` and `display-message -p`.
        case "$*" in
          *'#{@holy_agent_state_v1}'*)
            printf '%s\n' "$$" >> "$state/.state-comparisons"
            park before-state-write
            ;;
        esac
        /usr/bin/python3 - "$state" "$$" "$@" <<'PYTMUX' || exit 1
    import fcntl, os, pathlib, re, shlex, sys
    state, owner, words = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[4:]
    formatted = False
    while words and words[0].startswith("-"):
        flag = words.pop(0)
        formatted = formatted or flag == "-F"
        if flag == "-t":
            words.pop(0)
    if not formatted or len(words) not in (2, 3):
        sys.exit(1)
    def evaluates(value):
        if value == "1":
            return True
        if value.startswith("#{&&:"):
            body, depth = value[5:-1], 0
            for index, char in enumerate(body):
                if char == "{": depth += 1
                if char == "}": depth -= 1
                if char == "," and depth == 0:
                    return evaluates(body[:index]) and evaluates(body[index + 1:])
            raise ValueError("Invalid fixture conjunction")
        match = re.fullmatch(r"#\{(==|!=):#\{(@?[a-z0-9_]+)\},([^#,{}]*)\}", value)
        if match is None:
            raise ValueError("Unsupported fixture format")
        op, name, expected = match.groups()
        if name.startswith("@"):
            register = state / name[1:]
            current = register.read_text() if register.exists() else ""
        else:
            current = {"pid": "1", "start_time": "1", "pane_pid": "2000", "pane_tty": "/dev/ttysFixture",
                       "session_name": os.environ.get("HOLY_FAKE_MANNA_SESSION") or "fixture"}.get(name, "")
        return (current == expected) if op == "==" else (current != expected)
    with open(state / ".server", "a") as server:
        fcntl.flock(server, fcntl.LOCK_EX)
        agrees = evaluates(words[0]) and not os.environ.get("HOLY_FAKE_TMUX_REFUSE_COMPARISON")
        branch = words[1] if agrees else (words[2] if len(words) == 3 else "")
        command = []
        for word in shlex.split(branch) + [";"]:
            if word != ";":
                command.append(word)
            elif command[:1] == ["set-option"]:
                option = next(item for item in command if item.startswith("@"))
                if option == os.environ.get("HOLY_FAKE_TMUX_FAIL_OPTION"):
                    sys.exit(1)
                target = state / option[1:]
                if "-pu" in command:
                    target.unlink(missing_ok=True)
                    command = []
                    continue
                scratch = target.with_name(target.name + "." + owner)
                scratch.write_text(command[-1])
                os.replace(scratch, target)
                if option == "@holy_agent_state_v1":
                    with open(state / ".state-history", "a") as history:
                        history.write(command[-1] + "\n")
                    (state / (".wrote-state-" + owner)).touch()
                command = []
            elif command[:2] == ["display-message", "-p"]:
                print(command[-1])
                command = []
            elif command:
                sys.exit(1)
    PYTMUX
        if [ -e "$state/.wrote-state-$$" ]; then
          rm -f "$state/.wrote-state-$$"
          park after-state-write
        fi
        ;;
      *) exit 1 ;;
    esac
    """# + "\n"
}

/// Captured roster lifecycle metadata and observation timestamps used to reproduce indicator
/// transitions. These fixtures contain no prompt or terminal text.
enum HolyCapturedIndicatorScreenshotFixture {
    struct Row {
        let name: String
        let state: String
        let lastFinished: String
        let lastUsed: String
        let seen: String
        let screenshotAt: Date

        func observation(state override: String? = nil) throws -> HolyTmuxAgentStateObservation {
            let row = [name, "%1", override ?? state, lastFinished, lastUsed, seen, "0", "node", "0", ""]
                .joined(separator: "\u{1F}")
            let observations = try HolyTmuxAgentStateMonitor.parse(
                stdout: row,
                endpoint: .init(hostID: UUID(), hostLabel: "This Mac", location: .local, socketName: "holy"),
                observedAt: screenshotAt
            )
            return try #require(observations.values.first)
        }
    }

    private static let aldebaranScreenshotAt = Date(timeIntervalSince1970: 1_793_977_202)
    private static let holyScreenshotAt = Date(timeIntervalSince1970: 1_793_977_119)

    static let rows = [
        Row(
            name: "holy-worker-0d7f976e-c0db-4d26-b66e-26fb33ceed27",
            state: "v1|codex|working|1793972927226|1793972927226-87516|01a1ac29-2252-7051-a36c-471a5b45b597|tool-complete",
            lastFinished: "v1|codex|finished|1793891612785|1793891612785-10260|01a1ac29-2252-7051-a36c-471a5b45b597:01a1ac29-22fc-7c53-a3fb-bb194851e233|turn-finished",
            lastUsed: "v1|codex|working|1793972744913|1793972744913-7082|01a1ac29-2252-7051-a36c-471a5b45b597|user-prompt",
            seen: "v1|seen|1793972744913|1793972745383",
            screenshotAt: aldebaranScreenshotAt
        ),
        Row(
            name: "holy-worker-3e521dfd-3d07-48ea-9682-372ea9eb616c",
            state: "v1|codex|working|1793973427508|1793973427508-33525|01a19efd-d929-7692-9750-a8292ca1168f|tool-complete",
            lastFinished: "v1|codex|finished|1793761984404|1793761984404-42403|01a19efd-d929-7692-9750-a8292ca1168f:01a1a47f-3786-7a12-90bd-26eff8626e4f|turn-finished",
            lastUsed: "v1|codex|working|1793972776752|1793972776752-19820|01a19efd-d929-7692-9750-a8292ca1168f|user-prompt",
            seen: "v1|seen|1793975227508|1793976280953",
            screenshotAt: aldebaranScreenshotAt
        ),
        Row(
            name: "holy-worker-cf520167-be0b-4a56-bf0b-28ad13578a78",
            state: "v1|claude|working|1793975064734|1793975064734-95714|fb3764c3-3308-4e1c-ae86-b69bb5d41cc6|tool-complete",
            lastFinished: "v1|claude|finished|1793908836305|1793908836305-31192|fb3764c3-3308-4e1c-ae86-b69bb5d41cc6|idle-finished",
            lastUsed: "v1|claude|working|1793975049163|1793975049163-89800|fb3764c3-3308-4e1c-ae86-b69bb5d41cc6|user-prompt",
            seen: "v1|seen|1793976864734|1793977093223",
            screenshotAt: holyScreenshotAt
        ),
    ]
}
