import Foundation
import Testing
@testable import Ghostty

struct HolyAgentStateEnvelopeTests {
    @Test func lifecycleHooksCaptureTheHarnessIdentityForEveryRuntime() throws {
        let cases: [(HolySessionRuntime, String, String)] = [
            (.claude, HolyAgentStateSource.claude, "3c15edbd-4860-45ef-a705-8d6f4916f911"),
            (.codex, HolyAgentStateSource.codex, "019f6280-5fc7-7093-a705-8d6f4916f911"),
            (.opencode, HolyAgentStateSource.openCode, "ses_4f2c67d0"),
            (.droid, HolyAgentStateSource.droid, "019b1234-5678-7abc-9def-0123456789ab"),
            (.cursor, HolyAgentStateSource.cursor, "019b1234-5678-7abc-9def-0123456789ab"),
            (.amp, HolyAgentStateSource.amp, "T-019b1234-5678-7abc-9def-0123456789ab"),
        ]

        for (runtime, source, harnessSessionID) in cases {
            var launchSpec = HolySessionLaunchSpec.interactiveTmuxShell(title: runtime.displayName)
            launchSpec.runtime = runtime
            var record = HolySessionRecord(launchSpec: launchSpec)
            let envelope = try HolyAgentStateEnvelope(
                source: source,
                lifecycle: .working,
                occurredAtMilliseconds: 1_752_500_123_456,
                eventToken: "capture-\(source)",
                sessionID: harnessSessionID,
                reasonCode: "user-prompt"
            )

            let captured = record.captureHarnessSessionIdentity(from: envelope)
            #expect(captured)
            #expect(record.harnessSessionID == harnessSessionID)
            #expect(record.launchSpec.providerSessionID == harnessSessionID)
            let recaptured = record.captureHarnessSessionIdentity(from: envelope)
            #expect(!recaptured)
        }
    }

    @Test func ampThreadIdentityJoinsFromTheUUIDPrefixOnly() {
        let thread = "T-019b1234-5678-7abc-9def-0123456789ab"
        #expect(HolyHarnessSessionIdentity.matches(thread, "amp-019b123456787abc"))
        #expect(HolyHarnessSessionIdentity.matches(thread.lowercased(), "session-019b12345678"))
        #expect(!HolyHarnessSessionIdentity.matches(thread, "session-0123456789ab"))
        #expect(!HolyHarnessSessionIdentity.matches(thread, "amp-119b123456787abc"))
    }

    @Test func syntheticCodexTurnTokenCannotReplaceTheHookSessionIdentity() throws {
        var launchSpec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Codex")
        launchSpec.runtime = .codex
        var record = HolySessionRecord(
            launchSpec: launchSpec,
            harnessSessionID: "019f6280-5fc7-7093-a705-8d6f4916f911"
        )
        let notification = try HolyAgentStateEnvelope(
            source: HolyAgentStateSource.codex,
            lifecycle: .finished,
            occurredAtMilliseconds: 1_752_500_123_457,
            eventToken: "notify-turn",
            sessionID: "thread-42:turn-7",
            reasonCode: "turn-finished"
        )

        let captured = record.captureHarnessSessionIdentity(from: notification)
        #expect(!captured)
        #expect(record.harnessSessionID == "019f6280-5fc7-7093-a705-8d6f4916f911")
    }

    @Test func sharedIdentityJoinResolvesRosterClaimantCoordArchiveAndRestore() throws {
        let harnessSessionID = "3C15EDBD-4860-45EF-A705-8D6F4916F911"
        let rosterRow = HolySessionRecord(
            launchSpec: .interactiveTmuxShell(title: "Keystone"),
            harnessSessionID: harnessSessionID
        )
        let unrelatedRow = HolySessionRecord(
            launchSpec: .interactiveTmuxShell(title: "Other"),
            harnessSessionID: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        )
        let rows = [rosterRow, unrelatedRow]
        let mannaClaimant = "claude-3c15edbd486045ef"
        let coordPeer = "session-3c15edbd4860"
        let archiveTranscript = harnessSessionID.lowercased()
        let restoreTarget = harnessSessionID

        for identity in [mannaClaimant, coordPeer, archiveTranscript, restoreTarget] {
            let match = HolyHarnessSessionIdentity.uniqueMatch(
                for: identity,
                in: rows,
                identityOf: \.effectiveHarnessSessionID
            )
            #expect(match?.id == rosterRow.id)
            #expect(rosterRow.matchesHarnessSessionIdentity(identity))
        }

        #expect(HolyHarnessSessionIdentity.matches(mannaClaimant, coordPeer))
        #expect(!HolyHarnessSessionIdentity.matches(mannaClaimant, "session-ffffffffffff"))
        #expect(!HolyHarnessSessionIdentity.matches("session-ab", "claude-ab"))

        let prefixCollision = HolySessionRecord(
            launchSpec: .interactiveTmuxShell(title: "Collision"),
            harnessSessionID: "3c15edbd-4860-ffff-b111-222222222222"
        )
        #expect(
            HolyHarnessSessionIdentity.uniqueMatch(
                for: coordPeer,
                in: [rosterRow, prefixCollision],
                identityOf: \.effectiveHarnessSessionID
            ) == nil
        )
    }

    @Test func wireValueRoundTripsWithoutTranscriptText() throws {
        let envelope = try HolyAgentStateEnvelope(
            source: "future-harness.v2",
            lifecycle: .needsUser,
            occurredAtMilliseconds: 1_752_500_123_456,
            eventToken: "1752500123456-42",
            sessionID: "session-abc/child:1",
            reasonCode: "permission"
        )

        #expect(
            envelope.wireValue
                == "v1|future-harness.v2|needs-user|1752500123456|1752500123456-42|session-abc/child:1|permission"
        )
        #expect(try HolyAgentStateEnvelope(wireValue: envelope.wireValue) == envelope)
        #expect(envelope.source == "future-harness.v2")
        #expect(envelope.lifecycle == .needsUser)
    }

    @Test func parserRejectsUnknownVersionsAndLifecycleValues() {
        expectEnvelopeError(.unsupportedVersion("v2")) {
            try HolyAgentStateEnvelope(
                wireValue: "v2|codex|working|1752500123456|event-1||user-prompt"
            )
        }
        expectEnvelopeError(.invalidLifecycle("thinking")) {
            try HolyAgentStateEnvelope(
                wireValue: "v1|codex|thinking|1752500123456|event-1||user-prompt"
            )
        }
    }

    @Test func parserFailsClosedOnSeparatorsControlsAndProse() {
        expectEnvelopeError(.invalidFieldCount) {
            try HolyAgentStateEnvelope(
                wireValue: "v1|codex|working|1752500123456|event-1||user|prompt"
            )
        }
        expectEnvelopeError(.invalidReasonCode) {
            try HolyAgentStateEnvelope(
                wireValue: "v1|codex|working|1752500123456|event-1||user prompt"
            )
        }
        expectEnvelopeError(.invalidSource) {
            try HolyAgentStateEnvelope(
                wireValue: "v1|codex\u{1B}|working|1752500123456|event-1||user-prompt"
            )
        }
        expectEnvelopeError(.invalidTimestamp) {
            try HolyAgentStateEnvelope(
                wireValue: "v1|codex|working|-1|event-1||user-prompt"
            )
        }
    }

    @Test func parserCapsTheEntireTransportValue() {
        let oversized = "v1|codex|working|1752500123456|"
            + String(repeating: "a", count: HolyAgentStateEnvelope.maximumWireLength)
            + "||"
        expectEnvelopeError(.wireValueTooLong) {
            try HolyAgentStateEnvelope(wireValue: oversized)
        }
    }

    @Test func orderingRejectsDuplicatesAndOlderDeliveries() throws {
        let first = try envelope(timestamp: 100, token: "100-1")
        let duplicate = try HolyAgentStateEnvelope(wireValue: first.wireValue)
        let sameTimeLaterToken = try envelope(timestamp: 100, token: "100-2")
        let later = try envelope(timestamp: 101, token: "101-1")

        #expect(duplicate.isDuplicate(of: first))
        #expect(!duplicate.isNewer(than: first))
        #expect(sameTimeLaterToken.isNewer(than: first))
        #expect(later.isNewer(than: sameTimeLaterToken))
        #expect(!first.isNewer(than: later))
        #expect(HolyAgentStateEnvelope.monotonicTimestamp(nowMilliseconds: 99, after: later) == 102)
        #expect(HolyAgentStateEnvelope.monotonicTimestamp(nowMilliseconds: 200, after: later) == 200)
    }

    @Test func identifiedWireShapeSupersedesNewerLegacyTimestamp() throws {
        let legacy = try envelope(timestamp: 101, token: "legacy")
        let identified = try envelope(
            timestamp: 100,
            token: "identified",
            sessionID: "0b15c3a3-1d98-4498-96fd-a6dc20d4a521"
        )

        #expect(identified.isNewer(than: legacy))
        #expect(!legacy.isNewer(than: identified))
    }

    @Test func transportUsesReservedOSC777TitleAndTmuxOption() throws {
        let envelope = try envelope(timestamp: 1_752_500_123_456, token: "event-1")
        let sequence = HolyAgentStateTransport.osc777Sequence(for: envelope)

        #expect(HolyAgentStateTransport.tmuxOption == "@holy_agent_state_v1")
        #expect(HolyAgentStateTransport.tmuxLastFinishedOption == "@holy_agent_last_finished_v1")
        #expect(HolyAgentStateTransport.tmuxLastUsedOption == "@holy_agent_last_used_v1")
        #expect(HolyAgentStateTransport.tmuxSeenOption == "@holy_seen_v1")
        #expect(HolyAgentStateTransport.tmuxOwnershipOption == "@holy_agent_state_owner_v1")
        #expect(HolyAgentStateTransport.tmuxOwnershipValue == "holy")
        #expect(HolyAgentStateTransport.notificationTitle == "com.holyghostty.agent-state.v1")
        #expect(
            sequence
                == "\u{1B}]777;notify;com.holyghostty.agent-state.v1;\(envelope.wireValue)\u{7}"
        )
        #expect(
            try HolyAgentStateTransport.envelope(
                notificationTitle: HolyAgentStateTransport.notificationTitle,
                body: envelope.wireValue
            ) == envelope
        )
        expectEnvelopeError(.unexpectedNotificationTitle("other")) {
            try HolyAgentStateTransport.envelope(
                notificationTitle: "other",
                body: envelope.wireValue
            )
        }
    }

    @Test func sharedSeenStateRoundTripsAnEventWatermarkAndExplicitUnreadTombstone() throws {
        let firstSeen = try #require(HolyAgentSeenState.seen(
            acknowledgingEventAtMilliseconds: 1_752_500_123_456,
            at: Date(timeIntervalSince1970: 1_752_500_124),
            after: nil
        ))
        #expect(firstSeen.wireValue == "v1|seen|1752500123456|1752500124000")
        #expect(try HolyAgentSeenState(wireValue: firstSeen.wireValue) == firstSeen)
        #expect(firstSeen.acknowledges(eventAtMilliseconds: 1_752_500_123_456))
        #expect(!firstSeen.acknowledges(eventAtMilliseconds: 1_752_500_123_457))
        let finished = try HolyAgentStateEnvelope(
            source: "claude",
            lifecycle: .finished,
            occurredAtMilliseconds: 1_752_500_123_456,
            eventToken: "finish-1"
        )
        let question = try HolyAgentStateEnvelope(
            source: "claude",
            lifecycle: .needsUser,
            occurredAtMilliseconds: 1_752_500_123_456,
            eventToken: "question-1",
            reasonCode: "permission"
        )
        #expect(firstSeen.acknowledgesNotification(for: finished))
        #expect(!firstSeen.acknowledgesNotification(for: question))
        let failed = try HolyAgentStateEnvelope(
            source: "claude",
            lifecycle: .failed,
            occurredAtMilliseconds: 1_752_500_123_456,
            eventToken: "failed-1"
        )
        #expect(firstSeen.acknowledgesNotification(for: failed))

        let unread = try #require(HolyAgentSeenState.unread(
            at: Date(timeIntervalSince1970: 1_752_500_123),
            after: firstSeen
        ))
        #expect(unread.wireValue == "v1|unread||1752500124001")
        #expect(try HolyAgentSeenState(wireValue: unread.wireValue) == unread)
        #expect(unread.seenAt == nil)
        #expect(!unread.acknowledges(eventAtMilliseconds: 1))
        #expect(unread.isNewer(than: firstSeen))

        let tiedSeen = try HolyAgentSeenState(
            wireValue: "v1|seen|1752500123456|1752500124001"
        )
        #expect(unread.isNewer(than: tiedSeen))
        #expect(!tiedSeen.isNewer(than: unread))
    }

    @Test func sharedSeenStateFailsClosedOnMalformedOrContradictoryValues() {
        expectSeenStateError(.unsupportedVersion("v2")) {
            try HolyAgentSeenState(wireValue: "v2|seen|1752500123456|1752500124000")
        }
        expectSeenStateError(.invalidAcknowledgedTimestamp) {
            try HolyAgentSeenState(wireValue: "v1|seen||1752500124000")
        }
        expectSeenStateError(.invalidAcknowledgedTimestamp) {
            try HolyAgentSeenState(wireValue: "v1|unread|1752500123456|1752500124000")
        }
        expectSeenStateError(.invalidChangedTimestamp) {
            try HolyAgentSeenState(wireValue: "v1|seen|1752500124001|1752500124000")
        }
        expectSeenStateError(.invalidChangedTimestamp) {
            try HolyAgentSeenState(wireValue: "v1|unread||not-a-time")
        }
        expectSeenStateError(.invalidDisposition("maybe")) {
            try HolyAgentSeenState(wireValue: "v1|maybe||1752500124000")
        }
    }

    private func envelope(
        timestamp: Int64,
        token: String,
        sessionID: String? = nil
    ) throws -> HolyAgentStateEnvelope {
        try HolyAgentStateEnvelope(
            source: HolyAgentStateSource.codex,
            lifecycle: .finished,
            occurredAtMilliseconds: timestamp,
            eventToken: token,
            sessionID: sessionID,
            reasonCode: "turn-finished"
        )
    }

    // mn-81584f: each completed tool is its own working event. A consumer
    // must tell that renewal (one fact, later evidence) from a transition.
    @Test func onlyALaterRestatementOfTheSameWorkingFactIsARenewal() throws {
        let claim = try working(at: 1_000, event: "tool-1")
        #expect(try working(at: 2_000, event: "tool-2").renewsWorkingClaim(of: claim))
        // Not later, another conversation, another harness, another reason.
        #expect(!(try working(at: 1_000, event: "tool-2").renewsWorkingClaim(of: claim)))
        #expect(!(try working(at: 999, event: "tool-0").renewsWorkingClaim(of: claim)))
        #expect(!(try working(at: 2_000, event: "tool-2", session: "other").renewsWorkingClaim(of: claim)))
        #expect(!(try working(at: 2_000, event: "tool-2", source: "codex").renewsWorkingClaim(of: claim)))
        #expect(!(try working(at: 2_000, event: "tool-2", reason: "input-resolved").renewsWorkingClaim(of: claim)))
        // A prompt is human use, never progress; and no other lifecycle renews.
        let prompt = try working(at: 1_000, event: "prompt-1", reason: HolyAgentStateTransport.humanUseReasonCode)
        #expect(!(try working(at: 2_000, event: "prompt-2", reason: HolyAgentStateTransport.humanUseReasonCode)
                .renewsWorkingClaim(of: prompt)))
        #expect(!(try working(at: 2_000, event: "tool-1").renewsWorkingClaim(of: prompt)))
        let finished = try HolyAgentStateEnvelope(
            source: HolyAgentStateSource.claude, lifecycle: .finished, occurredAtMilliseconds: 1_000,
            eventToken: "finish-1", sessionID: "conversation", reasonCode: "tool-complete"
        )
        #expect(!(try working(at: 2_000, event: "tool-2").renewsWorkingClaim(of: finished)))
        #expect(!finished.renewsWorkingClaim(of: claim))
    }

    @Test func renewalsShareOneLifecycleFactAndEverythingElseKeepsItsOwn() throws {
        let first = try working(at: 1_000, event: "tool-1")
        let second = try working(at: 2_000, event: "tool-2")
        #expect(first.eventIdentity != second.eventIdentity)
        #expect(first.lifecycleFactIdentity == second.lifecycleFactIdentity)
        #expect(first.lifecycleFactIdentity != (try working(at: 2_000, event: "tool-2", session: "other")).lifecycleFactIdentity)
        #expect(first.lifecycleFactIdentity != (try working(at: 2_000, event: "tool-2", source: "codex")).lifecycleFactIdentity)

        // Prompts and every non-working lifecycle are one fact per event.
        let promptA = try working(at: 1_000, event: "prompt-1", reason: HolyAgentStateTransport.humanUseReasonCode)
        let promptB = try working(at: 2_000, event: "prompt-2", reason: HolyAgentStateTransport.humanUseReasonCode)
        #expect(promptA.lifecycleFactIdentity == promptA.eventIdentity)
        #expect(promptA.lifecycleFactIdentity != promptB.lifecycleFactIdentity)
        for lifecycle in HolyAgentLifecycleState.allCases where lifecycle != .working {
            let envelope = try HolyAgentStateEnvelope(
                source: HolyAgentStateSource.claude, lifecycle: lifecycle, occurredAtMilliseconds: 1_000,
                eventToken: "event-\(lifecycle.rawValue)", sessionID: "conversation", reasonCode: "tool-complete"
            )
            #expect(envelope.lifecycleFactIdentity == envelope.eventIdentity)
        }
    }

    // A session holds a renewal back for at most one tick of the lease
    // clock. It defers; it never loses: the pane and its session must end up
    // on the same event, because a later expiry alert is keyed on it.
    @Test func aSessionDefersARenewalForAtMostOneLeaseClockTick() throws {
        let tick = HolySessionIndicatorPolicy.leaseClockResolution
        let tickMilliseconds = Int64(tick * 1_000)
        let acceptedAt = Date(timeIntervalSince1970: 1_750_000_000)
        let held = try working(at: 10_000_000, event: "tool-1")
        func replaces(_ incoming: HolyAgentStateEnvelope, after seconds: TimeInterval) -> Bool {
            HolyAgentStateIngestion.replaces(
                incoming, held: held, heldSince: acceptedAt, at: acceptedAt.addingTimeInterval(seconds)
            )
        }
        #expect(HolyAgentStateIngestion.replaces(held, held: nil, heldSince: nil, at: acceptedAt))

        // Inside the tick on both clocks: nothing the roster could draw.
        let close = try working(at: 10_000_000 + tickMilliseconds - 1, event: "tool-2")
        #expect(!replaces(close, after: 1))
        #expect(!replaces(close, after: tick - 1))
        // The same renewal once the session has held its claim for a tick:
        // taken, so a pane that has gone quiet and its session agree.
        #expect(replaces(close, after: tick))
        // A renewal the clock can resolve is taken at once, however lately
        // the session accepted its claim. That includes a revival.
        #expect(replaces(try working(at: 10_000_000 + tickMilliseconds, event: "tool-3"), after: 0))
        let lease = Int64(HolySessionIndicatorPolicy.workingLease * 1_000)
        #expect(replaces(try working(at: 10_000_000 + lease + 1, event: "tool-4"), after: 0))

        // Transitions are never held back, however close.
        let finished = try HolyAgentStateEnvelope(
            source: HolyAgentStateSource.claude, lifecycle: .finished, occurredAtMilliseconds: 10_000_001,
            eventToken: "finish-1", sessionID: "conversation", reasonCode: "turn-finished"
        )
        #expect(replaces(finished, after: 0))
        #expect(replaces(
            try working(at: 10_000_001, event: "prompt-1", reason: HolyAgentStateTransport.humanUseReasonCode),
            after: 0
        ))
        #expect(HolyAgentStateIngestion.replaces(
            try working(at: 10_000_002, event: "tool-5"), held: finished, heldSince: acceptedAt, at: acceptedAt
        ))

        // Replays and late deliveries never replace anything, tick or not.
        #expect(!replaces(held, after: tick * 10))
        #expect(!replaces(try working(at: 9_999_999, event: "tool-0"), after: tick * 10))
        #expect(!HolyAgentStateIngestion.replaces(
            held, held: finished, heldSince: acceptedAt, at: acceptedAt.addingTimeInterval(tick * 10)
        ))
    }

    // A hook that commits out of order can leave the latest register behind
    // the durable finish. The finish is then the newest fact.
    @Test func theDurableFinishOutranksAnOlderLatestRegister() throws {
        let finished = try HolyAgentStateEnvelope(
            source: HolyAgentStateSource.claude, lifecycle: .finished, occurredAtMilliseconds: 5_000,
            eventToken: "finish-1", sessionID: "conversation", reasonCode: "turn-finished"
        )
        let regressed = try working(at: 4_000, event: "late-tool")
        #expect(HolyAgentStateIngestion.latest(current: regressed, lastFinished: finished) == finished)

        let resumed = try working(at: 6_000, event: "next-tool")
        #expect(HolyAgentStateIngestion.latest(current: resumed, lastFinished: finished) == resumed)
        #expect(HolyAgentStateIngestion.latest(current: finished, lastFinished: finished) == finished)
        #expect(HolyAgentStateIngestion.latest(current: resumed, lastFinished: nil) == resumed)
        // No readable latest register: nothing to order, nothing elected.
        #expect(HolyAgentStateIngestion.latest(current: nil, lastFinished: finished) == nil)
    }

    private func working(
        at milliseconds: Int64,
        event token: String,
        source: String = HolyAgentStateSource.claude,
        session: String = "conversation",
        reason: String = "tool-complete"
    ) throws -> HolyAgentStateEnvelope {
        try HolyAgentStateEnvelope(
            source: source, lifecycle: .working, occurredAtMilliseconds: milliseconds,
            eventToken: token, sessionID: session, reasonCode: reason
        )
    }

    private func expectEnvelopeError<Result>(
        _ expected: HolyAgentStateEnvelopeError,
        operation: () throws -> Result
    ) {
        do {
            _ = try operation()
            Issue.record("Expected agent-state envelope parsing to fail")
        } catch let error as HolyAgentStateEnvelopeError {
            #expect(error == expected)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    private func expectSeenStateError<Result>(
        _ expected: HolyAgentSeenStateError,
        operation: () throws -> Result
    ) {
        do {
            _ = try operation()
            Issue.record("Expected shared seen-state parsing to fail")
        } catch let error as HolyAgentSeenStateError {
            #expect(error == expected)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}
