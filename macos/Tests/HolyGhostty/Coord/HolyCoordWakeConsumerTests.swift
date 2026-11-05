import Foundation
import Testing
@testable import Ghostty

/// A scripted coord ledger: real fixture payloads, mutated per scenario, with
/// every verb Holy calls recorded in order.
final class HolyCoordWakeLedgerFixture: HolyCoordWakeLedger, @unchecked Sendable {
    let consumer: String
    private let lock = NSLock()
    var listings: [HolyCoordWakeDemandList] = []
    var hostName: String? = "Eriks-Mac-Studio.local"
    var listError: (any Error)?
    var requestReplies: [HolyCoordWakeReply] = []
    var dispatchingReplies: [HolyCoordWakeReply] = []
    var outcomeReplies: [HolyCoordWakeReply] = []
    var waitingReplies: [HolyCoordWakeReply] = []
    private var nextRequestNumber = 1
    private(set) var calls: [String] = []

    init(consumer: String = "holy:eriks-mac-studio.local") {
        self.consumer = consumer
    }

    func declareReadOnlyRole(board: HolyCoordWakeBoard) async throws {
        lock.withLock { calls.append("role") }
    }

    func list(board: HolyCoordWakeBoard) async throws -> HolyCoordWakeLedgerListing {
        try lock.withLock {
            calls.append("list")
            if let listError { throw listError }
            guard !listings.isEmpty else { throw HolyCoordWakeLedgerError.malformed("fixture has no listing") }
            let listing = listings.count > 1 ? listings.removeFirst() : listings[0]
            return .init(list: listing, hostName: hostName)
        }
    }

    func request(board: HolyCoordWakeBoard, dropID: String, revision: Int?, after: String?, evidence: String?) async throws -> HolyCoordWakeReply {
        lock.withLock {
            calls.append("request \(dropID) r\(revision.map(String.init) ?? "-")" + (after.map { " after \($0)" } ?? ""))
            if !requestReplies.isEmpty { return requestReplies.removeFirst() }
            let id = "wrq-" + String(nextRequestNumber)
            nextRequestNumber += 1
            return .receipt(.init(success: true, change: "requested", duplicate: false,
                                  request: .init(id: id, dropId: dropID, consumer: consumer),
                                  instruction: HolyCoordWakeContract.fallbackInstruction))
        }
    }

    func waiting(board: HolyCoordWakeBoard, dropID: String, requestID: String, reason: String) async throws -> HolyCoordWakeReply {
        lock.withLock {
            calls.append("waiting \(requestID): \(reason)")
            if !waitingReplies.isEmpty { return waitingReplies.removeFirst() }
            return .receipt(.init(success: true, change: "recorded", phase: "reservation", request: .init(id: requestID, consumer: consumer)))
        }
    }

    func dispatching(board: HolyCoordWakeBoard, dropID: String, requestID: String, evidence: String) async throws -> HolyCoordWakeReply {
        lock.withLock {
            calls.append("dispatching \(requestID): \(evidence)")
            if !dispatchingReplies.isEmpty { return dispatchingReplies.removeFirst() }
            return .receipt(.init(success: true, change: "recorded", phase: "dispatch-started", request: .init(id: requestID, consumer: consumer)))
        }
    }

    func outcome(board: HolyCoordWakeBoard, dropID: String, requestID: String, outcome: HolyCoordWakeOutcome, evidence: String) async throws -> HolyCoordWakeReply {
        lock.withLock {
            calls.append("outcome \(requestID) \(outcome.rawValue): \(evidence)")
            if !outcomeReplies.isEmpty { return outcomeReplies.removeFirst() }
            return .receipt(.init(success: true, change: "recorded", request: .init(id: requestID, consumer: consumer)))
        }
    }

    var verbs: [String] { lock.withLock { calls.map { String($0.split(separator: " ")[0]) } } }
}

final class HolyCoordWakeTransportFixture: HolyCoordWakeTransport, @unchecked Sendable {
    private let lock = NSLock()
    var deliverResults: [HolyCoordWakeDeliveryResult] = []
    var reconcileResults: [HolyCoordWakeDeliveryResult] = []
    private(set) var delivered: [HolyCoordWakeDeliveryTarget] = []
    private(set) var reconciled: [HolyCoordWakeDeliveryTarget] = []

    func deliver(_ target: HolyCoordWakeDeliveryTarget) async -> HolyCoordWakeDeliveryResult {
        lock.withLock {
            delivered.append(target)
            if !deliverResults.isEmpty { return deliverResults.removeFirst() }
            return .submitted(evidence: "inbox /tmp/cc-socks/88879.sock; 264 bytes", sentAtMilliseconds: 1_800_000_000_000, deliveredToAgent: true)
        }
    }

    func reconcile(_ target: HolyCoordWakeDeliveryTarget, sentAtMilliseconds: Int64?) async -> HolyCoordWakeDeliveryResult {
        lock.withLock {
            reconciled.append(target)
            if !reconcileResults.isEmpty { return reconcileResults.removeFirst() }
            return .unknown(evidence: "no committed prompt newer than the send")
        }
    }
}

@MainActor
struct HolyCoordWakeConsumerTests {
    static let harnessID = "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6"
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let board = "/Users/erik/Custom-Coding/holy-ghostty"

    /// The real `demands-wanted` payload re-addressed to the roster session under test.
    static func wantedListing(state: String = "wanted", consumer: String? = nil, pane: String? = "%5",
                              process: String = "alive", attempts: Int = 0) throws -> HolyCoordWakeDemandList {
        var list = try HolyCoordWakeFixtures.list("demands-wanted")
        var demand = list.demands[0]
        demand.recipient.session?.harness?.session = harnessID
        demand.recipient.session?.harness?.pane = pane
        demand.recipient.session?.harness?.process = process
        demand.notification.state = state
        demand.notification.attempts = attempts
        if let consumer {
            demand.notification.request = .init(id: "wrq-1", consumer: consumer, consumerLabel: consumer, consumerPresence: "active",
                                                requestedAt: "2026-11-05T19:00:00Z", phase: state == "dispatching" ? "dispatch-started" : "reservation",
                                                dispatch: state == "dispatching" ? .init(at: "2026-11-05T19:00:01Z", by: consumer, evidence: "fixture") : nil)
        }
        list.demands = [demand]
        return list
    }

    static func facts(lifecycle: HolyAgentLifecycleState? = .finished, age: TimeInterval = 120, reason: String = "turn-finished",
                      exited: Bool = false, remote: Bool = false, transportIssue: String? = nil) -> HolyCoordWakeSessionFacts {
        var spec = HolySessionLaunchSpec.localTmuxClientShell(title: "worker", workingDirectory: board)
        if remote {
            spec.transport = .init(kind: .ssh, hostLabel: "Studio", sshDestination: "studio")
        }
        let evidence = HolyCoordWakeSessionEvidence(
            runtime: .claude, lifecycle: lifecycle, lifecycleOccurredAt: now.addingTimeInterval(-age), lifecycleReasonCode: reason,
            lifecycleSource: "claude", processExited: exited, producerProcessAlive: true, harnessSessionID: harnessID,
            paneIDs: ["%5"], transportIssue: transportIssue)
        return .init(sessionID: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, launchSpec: spec, evidence: evidence, boardRoot: board)
    }

    static func consumer(ledger: HolyCoordWakeLedgerFixture, transport: HolyCoordWakeTransportFixture,
                         journal: HolyCoordWakeMemoryJournal = .init(), facts: HolyCoordWakeSessionFacts) -> HolyCoordWakeConsumer {
        .init(ledger: ledger, transport: transport, journal: journal, deliveryHostNames: ["Eriks-Mac-Studio.local"],
              now: { now }, facts: { [facts] })
    }

    @Test func idleWorkerIsWokenOnceAndOnlyTheWorkersOwnAckAdvancesAcknowledgment() async throws {
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listings = [try Self.wantedListing()]
        let transport = HolyCoordWakeTransportFixture()
        let journal = HolyCoordWakeMemoryJournal()
        let facts = Self.facts()
        let consumer = Self.consumer(ledger: ledger, transport: transport, journal: journal, facts: facts)
        await consumer.pollOnce()

        #expect(ledger.verbs == ["role", "list", "request", "dispatching", "outcome"])
        #expect(ledger.calls[2] == "request drp-88440f5131eb r1")
        #expect(ledger.calls[3].hasPrefix("dispatching wrq-1: lifecycle finished/turn-finished 120 s ago; worker pid 88879 alive; pane %5; harness \(Self.harnessID); inbox socket delivery; request wrq-1"))
        #expect(ledger.calls[4] == "outcome wrq-1 submitted: inbox /tmp/cc-socks/88879.sock; 264 bytes")
        #expect(transport.delivered.count == 1)
        let target = try #require(transport.delivered.first)
        #expect(target.expectedPID == 88879 && target.expectedPIDStart == "Tue Nov  3 11:05:03 2026")
        #expect(target.pane == "%5" && target.expectedSession == Self.harnessID && target.requestID == "wrq-1")
        #expect(target.instruction == HolyCoordWakeContract.fallbackInstruction)
        let entry = try #require(try journal.load(requestID: "wrq-1"))
        #expect(entry.step == .receiptRecorded && entry.outcome == "submitted" && entry.deliveredToAgent == true)
        let status = try #require(consumer.status(for: facts.sessionID))
        #expect(status.phase == .submitted && status.requestID == "wrq-1" && status.assignmentID == "mn-13754c")
        #expect(status.deliveredToAgent == true)

        // The ledger now shows the request submitted. Nothing else is sent or
        // recorded; acknowledgment belongs to the worker's own `drop ack`.
        var submitted = try Self.wantedListing(state: "submitted", consumer: ledger.consumer)
        submitted.demands[0].notification.request?.outcome = .init(state: "submitted", at: "2026-11-05T19:00:02Z")
        ledger.listings = [submitted]
        await consumer.pollOnce()
        #expect(ledger.verbs == ["role", "list", "request", "dispatching", "outcome", "list"])
        #expect(transport.delivered.count == 1)
        #expect(consumer.status(for: facts.sessionID)?.phase == .submitted)
        #expect(!ledger.calls.contains { $0.contains("ack") })

        // Acknowledged work moves to `held`; Holy reports it and sends nothing.
        var acknowledged = try HolyCoordWakeFixtures.list("demands-acknowledged-held")
        acknowledged.held[2].recipient.session?.harness?.session = Self.harnessID
        acknowledged.held[2].recipient.agentId = "session-fb3764c33308"
        ledger.listings = [acknowledged]
        await consumer.pollOnce()
        #expect(consumer.status(for: facts.sessionID)?.phase == .acknowledged)
        #expect(transport.delivered.count == 1)
    }

    @Test func busyWorkerIsQueuedWithItsReasonThenWokenWhenIdle() async throws {
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listings = [try Self.wantedListing()]
        let transport = HolyCoordWakeTransportFixture()
        var facts = Self.facts(lifecycle: .working, age: 30, reason: "tool-complete")
        let factsBox = HolyCoordWakeFactsBox(facts)
        let consumer = HolyCoordWakeConsumer(ledger: ledger, transport: transport, journal: HolyCoordWakeMemoryJournal(),
                                             deliveryHostNames: ["Eriks-Mac-Studio.local"], now: { Self.now },
                                             facts: { [factsBox.value] })
        await consumer.pollOnce()
        #expect(ledger.verbs == ["role", "list", "request", "waiting"])
        #expect(ledger.calls[3] == "waiting wrq-1: busy: working for 30 s")
        #expect(transport.delivered.isEmpty)
        #expect(consumer.status(for: facts.sessionID)?.phase == .queued)
        #expect(consumer.status(for: facts.sessionID)?.reason == "busy: working for 30 s")

        // Still busy: the same reason is not re-recorded.
        ledger.listings = [try Self.wantedListing(state: "pending readiness", consumer: ledger.consumer)]
        await consumer.pollOnce()
        #expect(ledger.verbs == ["role", "list", "request", "waiting", "list"])

        // Idle now: the held reservation dispatches without a second request.
        facts = Self.facts()
        factsBox.value = facts
        await consumer.pollOnce()
        #expect(ledger.verbs == ["role", "list", "request", "waiting", "list", "list", "dispatching", "outcome"])
        #expect(transport.delivered.count == 1)
        #expect(consumer.status(for: facts.sessionID)?.phase == .submitted)
    }

    @Test func needsUserAndStopThenContinuationWaitWithoutTouchingTheTransport() async throws {
        for (facts, expected) in [
            (Self.facts(lifecycle: .needsUser, age: 3, reason: "permission"), "waiting wrq-1: waiting on you (permission); a wake is not an answer to its question"),
            (Self.facts(lifecycle: .finished, age: 5, reason: "turn-finished"), "waiting wrq-1: settling: finished 5 s ago; a Stop hook may still continue the turn (55 s)"),
        ] {
            let ledger = HolyCoordWakeLedgerFixture()
            ledger.listings = [try Self.wantedListing()]
            let transport = HolyCoordWakeTransportFixture()
            let consumer = Self.consumer(ledger: ledger, transport: transport, facts: facts)
            await consumer.pollOnce()
            #expect(ledger.calls.last == expected)
            #expect(transport.delivered.isEmpty)
            #expect(consumer.status(for: facts.sessionID)?.phase == .queued)
        }
    }

    @Test func competingHolyClientsAreReportedNeverRaced() async throws {
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listings = [try Self.wantedListing(state: "requested", consumer: "holy:eriks-macbook-pro-1.local")]
        let transport = HolyCoordWakeTransportFixture()
        let facts = Self.facts()
        let consumer = Self.consumer(ledger: ledger, transport: transport, facts: facts)
        await consumer.pollOnce()
        #expect(ledger.verbs == ["role", "list"])
        #expect(consumer.status(for: facts.sessionID)?.phase == .heldByOther)
        #expect(consumer.status(for: facts.sessionID)?.reason?.contains("holy:eriks-macbook-pro-1.local") == true)

        // A race that loses at the ledger is a refusal, not a send.
        let racing = HolyCoordWakeLedgerFixture()
        racing.listings = [try Self.wantedListing()]
        racing.requestReplies = [try HolyCoordWakeFixtures.reply("refusal-held-by-other")]
        let racingConsumer = Self.consumer(ledger: racing, transport: transport, facts: facts)
        await racingConsumer.pollOnce()
        #expect(racing.verbs == ["role", "list", "request"])
        #expect(transport.delivered.isEmpty)
        #expect(racingConsumer.status(for: facts.sessionID)?.phase == .heldByOther)
    }

    @Test func exitedWorkersRecycledPanesAndUnrelatedWorkersAreNeverRequested() async throws {
        let transport = HolyCoordWakeTransportFixture()
        for (listing, facts, expectedReason) in [
            (try Self.wantedListing(), Self.facts(exited: true), "the session's process exited"),
            (try Self.wantedListing(process: "gone"), Self.facts(), "coord verified the worker process is gone"),
            (try Self.wantedListing(pane: "%9"), Self.facts(), "worker pane %9 is not a pane of this session"),
            (try Self.wantedListing(attempts: HolyCoordWakeConsumer.maximumFailedAttempts), Self.facts(), "delivery was attempted 5 times without a submission; not requesting again"),
        ] {
            let ledger = HolyCoordWakeLedgerFixture()
            ledger.listings = [listing]
            let consumer = Self.consumer(ledger: ledger, transport: transport, facts: facts)
            await consumer.pollOnce()
            #expect(ledger.verbs == ["role", "list"], Comment(rawValue: expectedReason))
            #expect(consumer.status(for: facts.sessionID)?.phase == .pending)
            #expect(consumer.status(for: facts.sessionID)?.reason == expectedReason)
        }
        #expect(transport.delivered.isEmpty)

        // A demand for a worker Holy does not host is left to another adapter.
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listings = [try HolyCoordWakeFixtures.list("demands-wanted")]
        let consumer = Self.consumer(ledger: ledger, transport: transport, facts: Self.facts())
        await consumer.pollOnce()
        #expect(ledger.verbs == ["role", "list"])
        #expect(consumer.status(for: Self.facts().sessionID)?.phase == .nothingPending)
    }

    @Test func crashAfterTheDispatchMarkIsSettledFromTheJournalNeverFromSilence() async throws {
        let facts = Self.facts()
        let crashed = try Self.wantedListing(state: "dispatching", consumer: "holy:eriks-mac-studio.local")
        let base = HolyCoordWakeJournalEntry(requestID: "wrq-1", demandID: crashed.demands[0].demandId!, dropID: "drp-88440f5131eb",
                                             boardRoot: Self.board, route: nil, sessionID: facts.sessionID, step: .reserved, updatedAt: Self.now)
        // Dispatch recorded, transport never called: nothing can have been sent.
        var recorded = base
        recorded.step = .dispatchRecorded
        let ledgerA = HolyCoordWakeLedgerFixture()
        ledgerA.listings = [crashed]
        let transportA = HolyCoordWakeTransportFixture()
        await Self.consumer(ledger: ledgerA, transport: transportA, journal: .init(entries: [recorded]), facts: facts).pollOnce()
        #expect(ledgerA.calls.last == "outcome wrq-1 failed: nothing sent: send journal: dispatch recorded, transport never called")
        #expect(transportA.delivered.isEmpty && transportA.reconciled.isEmpty)

        // Sent, receipt lost: only the runtime's committed-prompt register establishes it.
        var sent = base
        sent.step = .sent
        sent.sentAtMilliseconds = 1_800_000_000_000
        let ledgerB = HolyCoordWakeLedgerFixture()
        ledgerB.listings = [crashed]
        let transportB = HolyCoordWakeTransportFixture()
        transportB.reconcileResults = [.submitted(evidence: "user-prompt register at 1800000000500 after send 1800000000000", sentAtMilliseconds: nil, deliveredToAgent: true)]
        let journalB = HolyCoordWakeMemoryJournal(entries: [sent])
        await Self.consumer(ledger: ledgerB, transport: transportB, journal: journalB, facts: facts).pollOnce()
        #expect(transportB.reconciled.count == 1 && transportB.delivered.isEmpty)
        #expect(ledgerB.calls.last == "outcome wrq-1 submitted: user-prompt register at 1800000000500 after send 1800000000000")
        #expect(try journalB.load(requestID: "wrq-1")?.step == .receiptRecorded)

        // Sent, and the register is silent: unknown, with the reason.
        let ledgerC = HolyCoordWakeLedgerFixture()
        ledgerC.listings = [crashed]
        let transportC = HolyCoordWakeTransportFixture()
        await Self.consumer(ledger: ledgerC, transport: transportC, journal: .init(entries: [sent]), facts: facts).pollOnce()
        #expect(ledgerC.calls.last == "outcome wrq-1 unknown: no committed prompt newer than the send")

        // No journal at all: a missing receipt proves nothing.
        let ledgerD = HolyCoordWakeLedgerFixture()
        ledgerD.listings = [crashed]
        await Self.consumer(ledger: ledgerD, transport: HolyCoordWakeTransportFixture(), facts: facts).pollOnce()
        #expect(ledgerD.calls.last == "outcome wrq-1 unknown: no send journal entry for wrq-1; a missing receipt proves nothing")
    }

    @Test func uncertainSubmissionStaysUncertainUntilTransportEvidenceSettlesIt() async throws {
        let facts = Self.facts()
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listings = [try Self.wantedListing()]
        let transport = HolyCoordWakeTransportFixture()
        transport.deliverResults = [.unknown(evidence: "inbox_send_interrupted:timeout")]
        let journal = HolyCoordWakeMemoryJournal()
        let consumer = Self.consumer(ledger: ledger, transport: transport, journal: journal, facts: facts)
        await consumer.pollOnce()
        #expect(ledger.calls.last == "outcome wrq-1 unknown: inbox_send_interrupted:timeout")
        #expect(consumer.status(for: facts.sessionID)?.phase == .uncertain)

        var unknown = try Self.wantedListing(state: "unknown", consumer: ledger.consumer)
        unknown.demands[0].notification.unknown = .init(how: "recorded", request: "wrq-1", detail: "inbox_send_interrupted:timeout")
        ledger.listings = [unknown]
        await consumer.pollOnce()
        // Reconciliation found nothing: no second send, no new outcome.
        #expect(transport.reconciled.count == 1 && transport.delivered.count == 1)
        #expect(ledger.verbs.filter { $0 == "outcome" }.count == 1)
        #expect(consumer.status(for: facts.sessionID)?.phase == .uncertain)

        transport.reconcileResults = [.submitted(evidence: "user-prompt register advanced", sentAtMilliseconds: nil, deliveredToAgent: true)]
        await consumer.pollOnce()
        #expect(ledger.calls.last == "outcome wrq-1 submitted: established by reconciliation: user-prompt register advanced")
        #expect(consumer.status(for: facts.sessionID)?.phase == .submitted)
        #expect(transport.delivered.count == 1)
    }

    @Test func disconnectedRemoteHostLeavesTheDemandPendingWithTheLinkReason() async throws {
        let remote = Self.facts(remote: true)
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listError = HolyCoordWakeLedgerError.transport("Host Link transport: peer_silent")
        let transport = HolyCoordWakeTransportFixture()
        let consumer = Self.consumer(ledger: ledger, transport: transport, facts: remote)
        await consumer.pollOnce()
        #expect(consumer.boardIssues["studio:\(Self.board)"] == "coord wake transport: Host Link transport: peer_silent")
        #expect(consumer.status(for: remote.sessionID)?.phase == .pending)
        #expect(consumer.status(for: remote.sessionID)?.reason == "coord ledger unavailable: coord wake transport: Host Link transport: peer_silent")
        #expect(transport.delivered.isEmpty)

        // The ledger answers but the session's own link is down: wait, say why.
        let flaky = HolyCoordWakeLedgerFixture()
        flaky.listings = [try Self.wantedListing()]
        let degraded = Self.facts(remote: true, transportIssue: "Host Link transport: peer_silent")
        let waiting = Self.consumer(ledger: flaky, transport: transport, facts: degraded)
        await waiting.pollOnce()
        #expect(flaky.calls.last == "waiting wrq-1: host link: Host Link transport: peer_silent")
        #expect(transport.delivered.isEmpty)

        // An installed agent-do without the contract is named, not guessed around.
        let old = HolyCoordWakeLedgerFixture()
        old.listError = HolyCoordWakeLedgerError.unavailable("the agent-do serving \(Self.board) predates coord-wake/1")
        let unavailable = Self.consumer(ledger: old, transport: transport, facts: Self.facts())
        await unavailable.pollOnce()
        #expect(unavailable.boardIssues[Self.board]?.contains("predates coord-wake/1") == true)
    }

    @Test func heldDemandsExplainWhatNeedsYouAndWhatWaitsOnOthers() async throws {
        let facts = Self.facts()
        var listing = try HolyCoordWakeFixtures.list("demands-wanted")
        // The pending-recipient drop was filed by this session: it waits on another worker.
        listing.held[0].drop.owner = "session-fb3764c33308"
        // And a drop addressed to this session cannot resolve yet: that needs a human.
        listing.held[0].recipient.session = .init(agentId: nil, harness: .init(runtime: "claude", session: Self.harnessID))
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listings = [listing]
        let consumer = Self.consumer(ledger: ledger, transport: HolyCoordWakeTransportFixture(), facts: facts)
        await consumer.pollOnce()
        let status = try #require(consumer.status(for: facts.sessionID))
        #expect(status.phase == .pending)
        #expect(status.needsYou?.hasPrefix("recipient pending") == true)
        #expect(status.waitingOnOthers == ["drp-5484e99b3338 → pending: recorded"])
        #expect(ledger.verbs == ["role", "list"])
    }

    @Test func journalWriteFailureBeforeTheSendBlocksTheSend() async throws {
        let facts = Self.facts()
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listings = [try Self.wantedListing()]
        let transport = HolyCoordWakeTransportFixture()
        let journal = HolyCoordWakeMemoryJournal()
        journal.rejectWrites = true
        let consumer = Self.consumer(ledger: ledger, transport: transport, journal: journal, facts: facts)
        await consumer.pollOnce()
        #expect(transport.delivered.isEmpty)
        #expect(ledger.calls.last?.hasPrefix("outcome wrq-1 failed: send journal write failed before the transport was touched") == true)
        #expect(consumer.status(for: facts.sessionID)?.phase == .pending)
    }
}

/// Lets a test change the roster facts between polls.
final class HolyCoordWakeFactsBox: @unchecked Sendable {
    var value: HolyCoordWakeSessionFacts
    init(_ value: HolyCoordWakeSessionFacts) { self.value = value }
}
