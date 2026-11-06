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
    private let lease = HolySessionIndicatorPolicy.workingLease

    // Erik's 2026-11-06 screenshots: two working agents lost their spinner
    // after 30 minutes because every tool completion after the first was
    // discarded as a repeat of the same lifecycle fact.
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

    // The one interleaving a shell hook cannot close: the finish lands
    // after the helper's last look and before its write, so the latest
    // register ends up behind the finish. The durable finish register still
    // witnesses the order, and every viewer reads the session as finished.
    @Test(arguments: [HolyAgentStateSource.claude, HolyAgentStateSource.codex])
    func aRegisterLeftBehindItsFinishStillReadsAsFinished(source: String) throws {
        let fixture = try HolyAgentStateHelperFixture(runtime: source)
        defer { fixture.remove() }
        let session = "conversation-left-behind"
        try fixture.seed(source: source, lifecycle: .working, reason: "tool-complete", session: session, age: 120)
        // Stamped after this hook's clock reading, as a concurrent Stop is.
        let finished = try HolyAgentStateEnvelope(
            source: source, lifecycle: .finished,
            occurredAtMilliseconds: Int64((Date().timeIntervalSince1970 + 30) * 1_000),
            eventToken: "concurrent-stop", sessionID: session, reasonCode: "turn-finished"
        )

        #expect(try fixture.run(
            source, "working", "tool-complete", session,
            committing: finished, afterStateRead: 2
        ) == 0)
        let overwritten = try fixture.latest()
        #expect(overwritten.lifecycle == .working)
        #expect(overwritten.occurredAtMilliseconds < finished.occurredAtMilliseconds)
        #expect(fixture.register(HolyAgentStateTransport.tmuxLastFinishedOption) == finished.wireValue)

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
        guard let path = ProcessInfo.processInfo.environment["HOLY_AGENT_HELPER_EXPORT"] else { return }
        try Data(HolyAgentStateBridge.helperScript.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
        #expect(try String(contentsOfFile: path, encoding: .utf8) == HolyAgentStateBridge.helperScript)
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

/// The real generated helper beside a file-backed tmux stand-in.
final class HolyAgentStateHelperFixture {
    let root: URL
    private let helperURL: URL
    private let binURL: URL
    private let stateURL: URL
    private let ttyURL: URL
    private let runtime: String
    private let endpoint = HolyTmuxAgentStateEndpoint(
        hostID: UUID(), hostLabel: "Fixture", location: .local, socketName: "fixture"
    )

    init(runtime: String, helperScript: String = HolyAgentStateBridge.helperScript) throws {
        self.runtime = runtime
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
        for url in [helperURL, binURL.appendingPathComponent("tmux")] {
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
            "TMUX": "fixture,1,0",
            "TMUX_PANE": "%1",
            "HOLY_AGENT_STATE_TTY": ttyURL.path,
            "HOLY_HOST_STATE_DATABASE": journalURL.path,
            "HOLY_FAKE_TMUX_STATE_DIR": stateURL.path,
            "HOLY_FAKE_TMUX_RUNTIME": runtime,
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
        let processes = try (0 ..< count).map { _ -> Process in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [helperURL.path, source, lifecycle, reason, session]
            process.environment = baseEnvironment
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            return process
        }
        return processes.map { process in
            process.waitUntilExit()
            return process.terminationStatus
        }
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

    /// `tmux` as the helper and its journal call it, backed by one file per
    /// option. `HOLY_FAKE_TMUX_COMMIT_AFTER_STATE_READ` lets a test commit
    /// another hook's fact right after the helper's Nth read of the
    /// lifecycle register, which is how two hooks interleave on a real pane.
    private static let tmuxStandIn = #"""
    #!/bin/sh
    state=${HOLY_FAKE_TMUX_STATE_DIR:?}
    last=""
    for argument in "$@"; do last=$argument; done
    case "$1" in
      list-panes)
        /usr/bin/python3 - "$last" "$state" <<'PYTMUX'
    import os, pathlib, re, sys
    fmt, state = sys.argv[1:]
    root = pathlib.Path(state)
    values = {
        "socket_path": str(root / "socket"), "session_name": "fixture", "session_id": "$1",
        "pane_id": "%1", "window_index": "0", "pane_index": "0", "pane_dead": "0",
        "pane_current_command": "node", "window_activity": "0",
        "@holy_runtime": os.environ.get("HOLY_FAKE_TMUX_RUNTIME", ""),
        "@holy_agent_state_owner_v1": os.environ.get("HOLY_FAKE_TMUX_OWNER", ""),
        "@holy_host_state_db_v1": str(root / "host.sqlite3"),
    }
    for key in ("@holy_agent_state_v1", "@holy_agent_last_finished_v1", "@holy_agent_last_used_v1",
                "@holy_harness_identity_v1", "@holy_seen_v1", "@holy_watcher_v1"):
        path = root / key[1:]
        values[key] = path.read_text() if path.exists() else ""
    print(re.sub(r"#\{([^}]+)\}", lambda match: values.get(match[1], ""), fmt))
    PYTMUX
        ;;
      display-message)
        case "$last" in
          '#{@holy_agent_state_owner_v1}') printf '%s\n' "${HOLY_FAKE_TMUX_OWNER:-}" ;;
          '#{@holy_runtime}') printf '%s\n' "${HOLY_FAKE_TMUX_RUNTIME:-}" ;;
        esac
        ;;
      show-options)
        name=$(printf '%s' "$last" | sed 's/^@//')
        if [ -f "$state/$name" ]; then cat "$state/$name"; fi
        if [ "$last" = "@holy_agent_state_v1" ] && [ -n "${HOLY_FAKE_TMUX_COMMIT_AFTER_STATE_READ:-}" ]; then
          reads=$(( $(cat "$state/.state-reads" 2>/dev/null || printf 0) + 1 ))
          printf '%s' "$reads" > "$state/.state-reads"
          if [ "$reads" -eq "$HOLY_FAKE_TMUX_COMMIT_AFTER_STATE_READ" ]; then
            printf '%s' "$HOLY_FAKE_TMUX_COMMIT_WIRE" > "$state/$name"
            if [ -n "${HOLY_FAKE_TMUX_COMMIT_FINISHED:-}" ]; then
              printf '%s' "$HOLY_FAKE_TMUX_COMMIT_WIRE" > "$state/holy_agent_last_finished_v1"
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
        if [ -n "${HOLY_FAKE_TMUX_FAIL_OPTION:-}" ] && [ "$option" = "$HOLY_FAKE_TMUX_FAIL_OPTION" ]; then
          exit 1
        fi
        if [ -n "$option" ]; then
          printf '%s' "$value" > "$state/$(printf '%s' "$option" | sed 's/^@//')"
        fi
        ;;
      *) exit 1 ;;
    esac
    """# + "\n"
}

/// The three roster rows in Erik's 2026-11-06 screenshots (08:58:39 and
/// 09:00:02 America/Chicago), as their pane registers read at 15:02:36Z.
/// Lifecycle metadata only; nothing here is prompt or terminal text.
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
