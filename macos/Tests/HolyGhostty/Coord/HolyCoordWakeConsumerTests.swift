import Foundation
import Testing
@testable import Ghostty

/// A scripted coord ledger: real fixture payloads, mutated per scenario, with
/// every verb Holy calls recorded in order. Like the real CLI, it answers under
/// Coord's canonical id for the consumer and never echoes the name Holy pinned.
final class HolyCoordWakeLedgerFixture: HolyCoordWakeLedger, @unchecked Sendable {
    /// What agent-do 882291a returns for the pinned name `holy1a2b3c4d`
    /// (read from the real CLI; `HolyCoordWakeRealContractTests` re-reads it).
    static let canonical = "session-holy1a2b3c4d"
    static let otherInstall = "session-holy9z8y7x6w"

    let canonical: String
    private let lock = NSLock()
    var listings: [HolyCoordWakeDemandList] = []
    var hostName: String? = "Alpha-Mac-Studio.local"
    var listError: (any Error)?
    /// nil omits the listing's `consumer` record altogether.
    var listedConsumer: String?
    var requestReplies: [HolyCoordWakeReply] = []
    var dispatchingReplies: [HolyCoordWakeReply] = []
    var outcomeReplies: [HolyCoordWakeReply] = []
    var waitingReplies: [HolyCoordWakeReply] = []
    /// Rewrites the recipient the dispatch receipt pins; the default pins the listed one unchanged.
    var pin: (HolyCoordWakeDispatchRecipient) -> HolyCoordWakeDispatchRecipient? = { $0 }
    private var nextRequestNumber = 1
    private var lastListing: HolyCoordWakeDemandList?
    private(set) var calls: [String] = []

    init(canonical: String = HolyCoordWakeLedgerFixture.canonical) {
        self.canonical = canonical
        listedConsumer = canonical
    }

    func declareReadOnlyRole(board: HolyCoordWakeBoard) async throws {
        lock.withLock { calls.append("role") }
    }

    func list(board: HolyCoordWakeBoard) async throws -> HolyCoordWakeLedgerListing {
        try lock.withLock {
            calls.append("list")
            if let listError { throw listError }
            guard !listings.isEmpty else { throw HolyCoordWakeLedgerError.malformed("fixture has no listing") }
            var listing = listings.count > 1 ? listings.removeFirst() : listings[0]
            listing.consumer = listedConsumer.map { .init(agentId: $0, presence: "active") }
            lastListing = listing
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
                                  request: .init(id: id, dropId: dropID, consumer: canonical),
                                  instruction: HolyCoordWakeContract.fallbackInstruction))
        }
    }

    func waiting(board: HolyCoordWakeBoard, dropID: String, requestID: String, reason: String) async throws -> HolyCoordWakeReply {
        lock.withLock {
            calls.append("waiting \(requestID): \(reason)")
            if !waitingReplies.isEmpty { return waitingReplies.removeFirst() }
            return .receipt(.init(success: true, change: "recorded", phase: "reservation", request: .init(id: requestID, consumer: canonical)))
        }
    }

    func dispatching(board: HolyCoordWakeBoard, dropID: String, requestID: String, evidence: String) async throws -> HolyCoordWakeReply {
        lock.withLock {
            calls.append("dispatching \(requestID): \(evidence)")
            if !dispatchingReplies.isEmpty { return dispatchingReplies.removeFirst() }
            // Coord pins the recipient it sees under its lock: by default, the listed one.
            let demand = lastListing?.demands.first { $0.drop.id == dropID }
            let harness = demand?.recipientHarness
            let listed = HolyCoordWakeDispatchRecipient(agentId: demand?.recipient.agentId, presence: demand?.recipient.presence,
                                                        session: harness?.session, pid: harness?.pid, pidStart: harness?.pidStart,
                                                        pane: harness?.pane, process: harness?.process)
            let mark = HolyCoordWakeDispatch(at: "2026-11-05T19:00:01Z", by: canonical, evidence: evidence,
                                             instruction: HolyCoordWakeContract.fallbackInstruction, recipient: pin(listed))
            return .receipt(.init(success: true, change: "recorded", phase: "dispatch-started",
                                  request: .init(id: requestID, consumer: canonical, dispatch: mark)))
        }
    }

    func outcome(board: HolyCoordWakeBoard, dropID: String, requestID: String, outcome: HolyCoordWakeOutcome, evidence: String) async throws -> HolyCoordWakeReply {
        lock.withLock {
            calls.append("outcome \(requestID) \(outcome.rawValue): \(evidence)")
            if !outcomeReplies.isEmpty { return outcomeReplies.removeFirst() }
            return .receipt(.init(success: true, change: "recorded", request: .init(id: requestID, consumer: canonical)))
        }
    }

    var verbs: [String] { lock.withLock { calls.map { String($0.split(separator: " ")[0]) } } }
}

/// The host's side: a send-record store identity, deliveries, and what the
/// send record says about a request. Records every call.
final class HolyCoordWakeTransportFixture: HolyCoordWakeTransport, @unchecked Sendable {
    static let store = "0123456789abcdef0123456789abcdef"
    static let written = "send record wrq-1: frame written to /tmp/cc-socks/88879.sock (pid 88879), 264 bytes; a socket write, not a runtime receipt"

    private let lock = NSLock()
    var store: String? = HolyCoordWakeTransportFixture.store
    var deliverResults: [HolyCoordWakeDeliveryResult] = []
    var receiptResults: [HolyCoordWakeDeliveryResult] = []
    /// Never returns from `deliver`: the consumer dies after the frame left and before anything was saved.
    var hangAfterDelivering = false
    private(set) var delivered: [HolyCoordWakeDeliveryTarget] = []
    private(set) var receipts: [String] = []
    private(set) var storeReads: [String?] = []

    func sendStore(route: String?) async -> String? {
        lock.withLock {
            storeReads.append(route)
            return store
        }
    }

    func deliver(_ target: HolyCoordWakeDeliveryTarget) async -> HolyCoordWakeDeliveryResult {
        let (result, hang) = lock.withLock { () -> (HolyCoordWakeDeliveryResult, Bool) in
            delivered.append(target)
            if !deliverResults.isEmpty { return (deliverResults.removeFirst(), hangAfterDelivering) }
            return (.submitted(evidence: Self.written, sentAtMilliseconds: 1_800_000_000_000), hangAfterDelivering)
        }
        if hang { await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in } }
        return result
    }

    func receipt(requestID: String, route: String?, sendStore: String?) async -> HolyCoordWakeDeliveryResult {
        lock.withLock {
            receipts.append("\(requestID) route=\(route ?? "local") store=\(sendStore ?? "none")")
            if !receiptResults.isEmpty { return receiptResults.removeFirst() }
            return .unknown(evidence: "no send record for \(requestID), and absence proves nothing here")
        }
    }

    var frames: Int { lock.withLock { delivered.count } }
}

@MainActor
struct HolyCoordWakeConsumerTests {
    nonisolated static let harnessID = "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6"
    nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)
    nonisolated static let board = "/Users/operator/Custom-Coding/holy-ghostty"
    nonisolated static let mine = HolyCoordWakeLedgerFixture.canonical

    /// The real `demands-wanted` payload re-addressed to the roster session under test.
    static func wantedListing(state: String = "wanted", consumer: String? = nil, presence: String = "active", pane: String? = "%5",
                              process: String = "alive", attempts: Int = 0, pid: Int? = nil) throws -> HolyCoordWakeDemandList {
        var list = try HolyCoordWakeFixtures.list("demands-wanted")
        var demand = list.demands[0]
        demand.recipient.session?.harness?.session = harnessID
        demand.recipient.session?.harness?.pane = pane
        demand.recipient.session?.harness?.process = process
        if let pid { demand.recipient.session?.harness?.pid = pid }
        demand.notification.state = state
        demand.notification.attempts = attempts
        if let consumer {
            let dispatched = state == "dispatching" || state == "unknown"
            let harness = demand.recipient.session?.harness
            demand.notification.request = .init(
                id: "wrq-1", consumer: consumer, consumerLabel: consumer, consumerPresence: presence,
                requestedAt: "2026-11-05T19:00:00Z", phase: dispatched ? "dispatch-started" : "reservation",
                dispatch: dispatched ? .init(at: "2026-11-05T19:00:01Z", by: consumer, evidence: "fixture", recipient: .init(
                    agentId: demand.recipient.agentId, presence: "active", session: harness?.session, pid: harness?.pid,
                    pidStart: harness?.pidStart, pane: harness?.pane, process: "alive")) : nil)
        }
        list.demands = [demand]
        return list
    }

    static func facts(lifecycle: HolyAgentLifecycleState? = .finished, age: TimeInterval = 120, reason: String = "turn-finished",
                      exited: Bool = false, remote: Bool = false, transportIssue: String? = nil,
                      harness: String = harnessID) -> HolyCoordWakeSessionFacts {
        var spec = HolySessionLaunchSpec.localTmuxClientShell(title: "worker", workingDirectory: board)
        if remote {
            spec.transport = .init(kind: .ssh, hostLabel: "Studio", sshDestination: "studio")
        }
        let evidence = HolyCoordWakeSessionEvidence(
            runtime: .claude, lifecycle: lifecycle, lifecycleOccurredAt: now.addingTimeInterval(-age), lifecycleReasonCode: reason,
            lifecycleSource: "claude", processExited: exited, producerProcessAlive: true, harnessSessionID: harness,
            paneIDs: ["%5"], transportIssue: transportIssue)
        return .init(sessionID: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, launchSpec: spec, evidence: evidence, boardRoot: board)
    }

    static func consumer(ledger: HolyCoordWakeLedgerFixture, transport: HolyCoordWakeTransportFixture,
                         journal: HolyCoordWakeMemoryJournal = .init(), facts: HolyCoordWakeSessionFacts) -> HolyCoordWakeConsumer {
        .init(ledger: ledger, transport: transport, journal: journal, deliveryHostNames: ["Alpha-Mac-Studio.local"],
              now: { now }, facts: { [facts] })
    }

    /// A journal entry as production leaves it at one step, for the demand in `wantedListing`.
    static func entry(_ step: HolyCoordWakeJournalEntry.Step, consumer: String? = mine, store: String? = HolyCoordWakeTransportFixture.store,
                      outcome: String? = nil, evidence: String? = nil) throws -> HolyCoordWakeJournalEntry {
        let listing = try wantedListing()
        var entry = HolyCoordWakeJournalEntry(requestID: "wrq-1", demandID: listing.demands[0].demandId!, dropID: "drp-88440f5131eb",
                                              boardRoot: board, route: nil, sessionID: facts().sessionID, consumer: consumer,
                                              step: step, updatedAt: now)
        entry.sendStore = store
        if step != .reserved {
            entry.recipient = .init(listed: listing.demands[0])
            entry.dispatchedAt = "2026-11-05T19:00:01Z"
        }
        entry.outcome = outcome
        entry.evidence = evidence
        return entry
    }

    // MARK: - The delivery itself

    @Test func failedReloadPermissionFlowsThroughWantedAndReservedDemands() async throws {
        for state in ["wanted", "requested"] {
            for (reason, action, allowed) in [("turn-failed-capacity", "notice", true),
                                               ("turn-failed", "continue", true),
                                               ("turn-failed", "notice", false)] {
                let ledger = HolyCoordWakeLedgerFixture()
                var listing = try Self.wantedListing(state: state, consumer: state == "requested" ? Self.mine : nil)
                listing.demands[0].drop.forWorkAction = action
                ledger.listings = [listing]
                let original = Self.facts(lifecycle: .failed, reason: reason)
                var evidence = original.evidence
                evidence.runtime = .codex
                evidence.lifecycleSource = "codex"
                let facts = HolyCoordWakeSessionFacts(sessionID: original.sessionID, launchSpec: original.launchSpec,
                    evidence: evidence, boardRoot: original.boardRoot)
                let transport = HolyCoordWakeTransportFixture()
                let consumer = Self.consumer(ledger: ledger, transport: transport, facts: facts)
                await consumer.pollOnce()
                #expect(transport.frames == (allowed ? 1 : 0))
                if allowed {
                    #expect(transport.delivered.first?.allowFailedReload == true)
                    #expect(ledger.verbs.contains("dispatching"))
                } else {
                    #expect(!ledger.verbs.contains("dispatching"))
                }
            }
        }
    }

    @Test func idleWorkerIsWokenOnceAndOnlyTheWorkersOwnAckAdvancesAcknowledgment() async throws {
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listings = [try Self.wantedListing()]
        let transport = HolyCoordWakeTransportFixture()
        let journal = HolyCoordWakeMemoryJournal()
        let facts = Self.facts()
        let consumer = Self.consumer(ledger: ledger, transport: transport, journal: journal, facts: facts)
        await consumer.pollOnce()

        // Listing first: a board without the contract refuses before Holy registers a role on it.
        #expect(ledger.verbs == ["list", "role", "request", "dispatching", "outcome"])
        #expect(ledger.calls[2] == "request drp-88440f5131eb r1")
        #expect(ledger.calls[3].hasPrefix("dispatching wrq-1: lifecycle finished/turn-finished 120 s ago; worker pid 88879 alive; pane %5; harness \(Self.harnessID); inbox socket delivery; request wrq-1"))
        #expect(ledger.calls[4] == "outcome wrq-1 submitted: \(HolyCoordWakeTransportFixture.written)")
        #expect(transport.frames == 1)
        let target = try #require(transport.delivered.first)
        #expect(target.expectedPID == 88879 && target.expectedPIDStart == "Tue Nov  3 11:05:03 2026")
        #expect(target.pane == "%5" && target.expectedSession == Self.harnessID && target.requestID == "wrq-1")
        #expect(target.instruction == HolyCoordWakeContract.fallbackInstruction)
        #expect(target.sendStore == HolyCoordWakeTransportFixture.store)
        let entry = try #require(try journal.load(requestID: "wrq-1"))
        #expect(entry.step == .receiptRecorded && entry.outcome == "submitted" && entry.consumer == Self.mine)
        #expect(entry.recipient == HolyCoordWakeIncarnation(agentID: "session-fixtureworke", session: Self.harnessID, pid: 88879,
                                                            pidStart: "Tue Nov  3 11:05:03 2026", pane: "%5"))
        #expect(entry.sendStore == HolyCoordWakeTransportFixture.store && entry.dispatchedAt == "2026-11-05T19:00:01Z")
        let status = try #require(consumer.status(for: facts.sessionID))
        #expect(status.phase == .submitted && status.requestID == "wrq-1" && status.assignmentID == "mn-13754c")
        // A socket write is all that is claimed: nothing says the runtime or the agent read it.
        #expect(status.reason == "submitted to the worker's runtime; awaiting the worker's own acknowledgment")
        #expect(!Mirror(reflecting: status).children.contains { $0.label?.lowercased().contains("delivered") == true })

        // The ledger now shows the request submitted. Nothing else is sent or
        // recorded; acknowledgment belongs to the worker's own `drop ack`.
        var submitted = try Self.wantedListing(state: "submitted", consumer: Self.mine)
        submitted.demands[0].notification.request?.outcome = .init(state: "submitted", at: "2026-11-05T19:00:02Z")
        ledger.listings = [submitted]
        await consumer.pollOnce()
        #expect(ledger.verbs == ["list", "role", "request", "dispatching", "outcome", "list"])
        #expect(transport.frames == 1)
        #expect(consumer.status(for: facts.sessionID)?.phase == .submitted)
        #expect(!ledger.calls.contains { $0.contains("ack") })

        // Acknowledged work moves to `held`; Holy reports it and sends nothing.
        var acknowledged = try HolyCoordWakeFixtures.list("demands-acknowledged-held")
        acknowledged.held[2].recipient.session?.harness?.session = Self.harnessID
        acknowledged.held[2].recipient.agentId = "session-fb3764c33308"
        ledger.listings = [acknowledged]
        await consumer.pollOnce()
        #expect(consumer.status(for: facts.sessionID)?.phase == .acknowledged)
        #expect(transport.frames == 1)
    }

    @Test func busyWorkerIsQueuedWithItsReasonThenWokenWhenIdle() async throws {
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listings = [try Self.wantedListing()]
        let transport = HolyCoordWakeTransportFixture()
        var facts = Self.facts(lifecycle: .working, age: 30, reason: "tool-complete")
        let factsBox = HolyCoordWakeFactsBox(facts)
        let consumer = HolyCoordWakeConsumer(ledger: ledger, transport: transport, journal: HolyCoordWakeMemoryJournal(),
                                             deliveryHostNames: ["Alpha-Mac-Studio.local"], now: { Self.now },
                                             facts: { [factsBox.value] })
        await consumer.pollOnce()
        #expect(ledger.verbs == ["list", "role", "request", "waiting"])
        #expect(ledger.calls[3] == "waiting wrq-1: busy: working for 30 s")
        #expect(transport.frames == 0)
        #expect(consumer.status(for: facts.sessionID)?.phase == .queued)
        #expect(consumer.status(for: facts.sessionID)?.reason == "busy: working for 30 s")

        // Still busy: the same reason is not re-recorded. Coord names the holder by its own id.
        ledger.listings = [try Self.wantedListing(state: "pending readiness", consumer: Self.mine)]
        await consumer.pollOnce()
        #expect(ledger.verbs == ["list", "role", "request", "waiting", "list"])
        #expect(consumer.status(for: facts.sessionID)?.phase == .queued)

        // Idle now: the held reservation dispatches without a second request.
        facts = Self.facts()
        factsBox.value = facts
        await consumer.pollOnce()
        #expect(ledger.verbs == ["list", "role", "request", "waiting", "list", "list", "dispatching", "outcome"])
        #expect(transport.frames == 1)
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
            #expect(transport.frames == 0)
            #expect(consumer.status(for: facts.sessionID)?.phase == .queued)
        }
    }

    // MARK: - Finding 1: whose request is it

    @Test func ownershipIsDecidedOnCoordsIdForThisConsumerNeverOnThePinnedName() async throws {
        let facts = Self.facts()
        // Coord shows this consumer holding a reservation whose worker just went idle. The pinned
        // name (holy1a2b3c4d) never appears in the ledger: comparing against it would read
        // "held by another Holy" and the ready worker would never get its own queued wake.
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listings = [try Self.wantedListing(state: "pending readiness", consumer: Self.mine)]
        let transport = HolyCoordWakeTransportFixture()
        let journal = HolyCoordWakeMemoryJournal()
        let consumer = Self.consumer(ledger: ledger, transport: transport, journal: journal, facts: facts)
        await consumer.pollOnce()
        #expect(ledger.verbs == ["list", "role", "dispatching", "outcome"])
        #expect(transport.frames == 1)
        #expect(consumer.status(for: facts.sessionID)?.phase == .submitted)
        // The reservation was journaled before anything was sent for it.
        #expect(try journal.load(requestID: "wrq-1")?.consumer == Self.mine)

        // The pinned name itself is not an owner: only Coord's id is.
        let literal = HolyCoordWakeLedgerFixture()
        literal.listings = [try Self.wantedListing(state: "pending readiness", consumer: "holy1a2b3c4d")]
        let literalTransport = HolyCoordWakeTransportFixture()
        let literalConsumer = Self.consumer(ledger: literal, transport: literalTransport, facts: facts)
        await literalConsumer.pollOnce()
        #expect(literal.verbs == ["list", "role"])
        #expect(literalConsumer.status(for: facts.sessionID)?.phase == .heldByOther)
        #expect(literalTransport.frames == 0)
    }

    @Test func aListingThatDoesNotNameThisConsumerIsNeverActedOn() async throws {
        let facts = Self.facts()
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listedConsumer = nil
        ledger.listings = [try Self.wantedListing()]
        let transport = HolyCoordWakeTransportFixture()
        let consumer = Self.consumer(ledger: ledger, transport: transport, facts: facts)
        await consumer.pollOnce()
        #expect(ledger.verbs == ["list"])
        #expect(transport.frames == 0)
        #expect(consumer.boardIssues[Self.board]?.contains("coord did not say who this consumer is") == true)
        #expect(consumer.status(for: facts.sessionID)?.phase == .pending)

        // A request receipt attributed to someone else is not acted on either.
        let crossed = HolyCoordWakeLedgerFixture()
        crossed.listings = [try Self.wantedListing()]
        crossed.requestReplies = [.receipt(.init(success: true, change: "requested",
                                                 request: .init(id: "wrq-7", consumer: HolyCoordWakeLedgerFixture.otherInstall)))]
        let crossedConsumer = Self.consumer(ledger: crossed, transport: transport, facts: facts)
        await crossedConsumer.pollOnce()
        #expect(crossed.verbs == ["list", "role", "request"])
        #expect(transport.frames == 0)
        #expect(crossedConsumer.status(for: facts.sessionID)?.reason?.contains("coord attributed request wrq-7 to session-holy9z8y7x6w") == true)
    }

    @Test func competingHolyClientsAreReportedNeverRaced() async throws {
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listings = [try Self.wantedListing(state: "requested", consumer: HolyCoordWakeLedgerFixture.otherInstall)]
        let transport = HolyCoordWakeTransportFixture()
        let facts = Self.facts()
        let consumer = Self.consumer(ledger: ledger, transport: transport, facts: facts)
        await consumer.pollOnce()
        #expect(ledger.verbs == ["list", "role"])
        #expect(consumer.status(for: facts.sessionID)?.phase == .heldByOther)
        #expect(consumer.status(for: facts.sessionID)?.reason?.contains(HolyCoordWakeLedgerFixture.otherInstall) == true)

        // A race that loses at the ledger is a refusal, not a send.
        let racing = HolyCoordWakeLedgerFixture()
        racing.listings = [try Self.wantedListing()]
        racing.requestReplies = [try HolyCoordWakeFixtures.reply("refusal-held-by-other")]
        let racingConsumer = Self.consumer(ledger: racing, transport: transport, facts: facts)
        await racingConsumer.pollOnce()
        #expect(racing.verbs == ["list", "role", "request"])
        #expect(transport.frames == 0)
        #expect(racingConsumer.status(for: facts.sessionID)?.phase == .heldByOther)

        // Another install in dispatch: its outcome is its own to record.
        let foreign = HolyCoordWakeLedgerFixture()
        foreign.listings = [try Self.wantedListing(state: "dispatching", consumer: HolyCoordWakeLedgerFixture.otherInstall)]
        let foreignConsumer = Self.consumer(ledger: foreign, transport: transport, facts: facts)
        await foreignConsumer.pollOnce()
        #expect(foreign.verbs == ["list", "role"])
        #expect(transport.receipts.isEmpty && transport.frames == 0)
        #expect(foreignConsumer.status(for: facts.sessionID)?.phase == .uncertain)
    }

    @Test func exitedWorkersRecycledPanesAndUnrelatedWorkersAreNeverRequested() async throws {
        let transport = HolyCoordWakeTransportFixture()
        for (listing, facts, expectedReason) in [
            (try Self.wantedListing(), Self.facts(exited: true), "the session's process exited"),
            (try Self.wantedListing(process: "gone"), Self.facts(), "coord verified the worker process is gone"),
            (try Self.wantedListing(pane: "%9"), Self.facts(), "worker pane %9 is not a pane of this session"),
            (try Self.wantedListing(pane: nil), Self.facts(), "coord recorded no pane for the worker; a delivery cannot be bound to it"),
            (try Self.wantedListing(attempts: HolyCoordWakeConsumer.maximumFailedAttempts), Self.facts(), "delivery was attempted 5 times without a submission; not requesting again"),
        ] {
            let ledger = HolyCoordWakeLedgerFixture()
            ledger.listings = [listing]
            let consumer = Self.consumer(ledger: ledger, transport: transport, facts: facts)
            await consumer.pollOnce()
            #expect(ledger.verbs == ["list", "role"], Comment(rawValue: expectedReason))
            #expect(consumer.status(for: facts.sessionID)?.phase == .pending)
            #expect(consumer.status(for: facts.sessionID)?.reason == expectedReason)
        }
        #expect(transport.frames == 0)

        // A demand for a worker Holy does not host is left to another adapter.
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listings = [try HolyCoordWakeFixtures.list("demands-wanted")]
        let consumer = Self.consumer(ledger: ledger, transport: transport, facts: Self.facts())
        await consumer.pollOnce()
        #expect(ledger.verbs == ["list", "role"])
        #expect(consumer.status(for: Self.facts().sessionID)?.phase == .nothingPending)
    }

    // MARK: - Finding 2: a crash after the transport may have started

    @Test func aCrashAfterTheFrameLeftNeverAuthorizesASecondSend() async throws {
        let facts = Self.facts()
        let journal = HolyCoordWakeMemoryJournal()
        // First Holy: the frame leaves and the process dies inside the transport call,
        // before `sent` or any outcome is saved.
        let first = HolyCoordWakeLedgerFixture()
        first.listings = [try Self.wantedListing()]
        let dying = HolyCoordWakeTransportFixture()
        dying.hangAfterDelivering = true
        let crashed = Self.consumer(ledger: first, transport: dying, journal: journal, facts: facts)
        Task { await crashed.pollOnce() }
        while dying.frames == 0 { await Task.yield() }
        #expect(first.verbs == ["list", "role", "request", "dispatching"])
        let left = try #require(try journal.load(requestID: "wrq-1"))
        #expect(left.step == .dispatchRecorded && left.outcome == nil)
        #expect(left.sendStore == HolyCoordWakeTransportFixture.store && left.recipient?.pid == 88879)

        // Restarted Holy, same identity and journal. Coord shows its own dispatch mark with no
        // outcome. `dispatch_recorded` is not proof that nothing was sent: the frame did leave.
        let second = HolyCoordWakeLedgerFixture()
        second.listings = [try Self.wantedListing(state: "dispatching", consumer: Self.mine)]
        let silent = HolyCoordWakeTransportFixture()
        let restarted = Self.consumer(ledger: second, transport: silent, journal: journal, facts: facts)
        await restarted.pollOnce()
        #expect(second.verbs == ["list", "role", "outcome"])
        #expect(second.calls.last == "outcome wrq-1 unknown: send journal at dispatch_recorded; no send record for wrq-1, and absence proves nothing here")
        #expect(!second.calls.contains { $0.contains("failed") })
        // The host's own send record is asked, for this request, with the store pinned before dispatch.
        #expect(silent.receipts == ["wrq-1 route=local store=\(HolyCoordWakeTransportFixture.store)"])
        #expect(restarted.status(for: facts.sessionID)?.phase == .uncertain)

        // Every later poll: still unknown, nothing requested, nothing sent.
        var unknown = try Self.wantedListing(state: "unknown", consumer: Self.mine)
        unknown.demands[0].notification.unknown = .init(how: "recorded", request: "wrq-1", detail: "send journal at dispatch_recorded")
        second.listings = [unknown]
        await restarted.pollOnce()
        await restarted.pollOnce()
        #expect(second.verbs == ["list", "role", "outcome", "list", "list"])
        #expect(!second.verbs.contains("request") && !second.verbs.contains("dispatching"))
        #expect(silent.frames == 0 && dying.frames == 1)
        #expect(restarted.status(for: facts.sessionID)?.phase == .uncertain)

        // The send record of that exact request finally speaks: the frame was written.
        silent.receiptResults = [.submitted(evidence: HolyCoordWakeTransportFixture.written, sentAtMilliseconds: 1_800_000_000_000)]
        await restarted.pollOnce()
        #expect(second.calls.last == "outcome wrq-1 submitted: \(HolyCoordWakeTransportFixture.written)")
        #expect(restarted.status(for: facts.sessionID)?.phase == .submitted)
        #expect(silent.frames == 0 && dying.frames == 1)
    }

    @Test func recoveryNeedsThatRequestsSendRecordForEitherVerdict() async throws {
        let facts = Self.facts()
        let crashed = try Self.wantedListing(state: "dispatching", consumer: Self.mine)
        // The mark stands in the ledger, whatever step the journal reached. Each case: what the
        // host's send record says, and the one outcome that follows.
        let sealed = "send record wrq-1: sealed unsent at 1800000000123 ms; no delivery claimed the request and none can now"
        let silence = "no send record for wrq-1, and absence proves nothing here"
        let pinned = "wrq-1 route=local store=\(HolyCoordWakeTransportFixture.store)"
        struct Recovery {
            let journal: HolyCoordWakeJournalEntry?
            let sendRecord: HolyCoordWakeDeliveryResult?
            let outcome: String
            let asked: String
        }
        let cases = [
            Recovery(journal: try Self.entry(.dispatchRecorded), sendRecord: .notSent(reason: sealed),
                     outcome: "outcome wrq-1 failed: nothing sent: \(sealed)", asked: pinned),
            Recovery(journal: try Self.entry(.dispatchRecorded),
                     sendRecord: .submitted(evidence: HolyCoordWakeTransportFixture.written, sentAtMilliseconds: 5),
                     outcome: "outcome wrq-1 submitted: \(HolyCoordWakeTransportFixture.written)", asked: pinned),
            // The mark landed and the journal never advanced: still the send record's call, with the store pinned before the mark.
            Recovery(journal: try Self.entry(.reserved), sendRecord: nil,
                     outcome: "outcome wrq-1 unknown: send journal at reserved; \(silence)", asked: pinned),
            // No store was pinned: absence can never be sealed, so it stays unknown.
            Recovery(journal: try Self.entry(.dispatchRecorded, store: nil), sendRecord: nil,
                     outcome: "outcome wrq-1 unknown: send journal at dispatch_recorded; \(silence)", asked: "wrq-1 route=local store=none"),
            // No journal at all: a missing receipt proves nothing.
            Recovery(journal: nil, sendRecord: nil,
                     outcome: "outcome wrq-1 unknown: no send journal entry for wrq-1; \(silence)", asked: "wrq-1 route=local store=none"),
        ]
        for recovery in cases {
            let ledger = HolyCoordWakeLedgerFixture()
            ledger.listings = [crashed]
            let transport = HolyCoordWakeTransportFixture()
            if let sendRecord = recovery.sendRecord { transport.receiptResults = [sendRecord] }
            await Self.consumer(ledger: ledger, transport: transport, journal: .init(entries: recovery.journal.map { [$0] } ?? []), facts: facts).pollOnce()
            #expect(ledger.calls.last == recovery.outcome)
            #expect(transport.receipts == [recovery.asked])
            #expect(transport.frames == 0, "recovery never sends")
        }

        // The transport had returned and Holy had saved its result; only Coord never heard. Replay it, ask nobody.
        for (saved, expected) in [
            (try Self.entry(.sent, outcome: "submitted", evidence: HolyCoordWakeTransportFixture.written), "outcome wrq-1 submitted: \(HolyCoordWakeTransportFixture.written)"),
            (try Self.entry(.sent, outcome: "failed", evidence: "nothing sent: lifecycle_working"), "outcome wrq-1 failed: nothing sent: lifecycle_working"),
        ] {
            let ledger = HolyCoordWakeLedgerFixture()
            ledger.listings = [crashed]
            let transport = HolyCoordWakeTransportFixture()
            let journal = HolyCoordWakeMemoryJournal(entries: [saved])
            await Self.consumer(ledger: ledger, transport: transport, journal: journal, facts: facts).pollOnce()
            #expect(ledger.calls.last == expected)
            #expect(transport.receipts.isEmpty && transport.frames == 0)
            #expect(try journal.load(requestID: "wrq-1")?.step == .receiptRecorded)
        }
    }

    @Test func outstandingRequestsAreSettledBeforeAnythingIsClaimedAndWithoutTheRoster() async throws {
        // Two demands in one listing: one this consumer left in dispatch, one freshly wanted.
        var listing = try Self.wantedListing(state: "dispatching", consumer: Self.mine)
        var wanted = try Self.wantedListing().demands[0]
        wanted.demandId = "drp-aaaaaaaaaaaa:r1:0000"
        wanted.drop.id = "drp-aaaaaaaaaaaa"
        wanted.notification.demandId = wanted.demandId
        listing.demands = [wanted, listing.demands[0]]
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listings = [listing]
        let transport = HolyCoordWakeTransportFixture()
        let journal = HolyCoordWakeMemoryJournal(entries: [try Self.entry(.dispatchRecorded)])
        await Self.consumer(ledger: ledger, transport: transport, journal: journal, facts: Self.facts()).pollOnce()
        let settled = try #require(ledger.calls.firstIndex { $0.hasPrefix("outcome wrq-1 unknown") })
        let claimed = try #require(ledger.calls.firstIndex { $0.hasPrefix("request drp-aaaaaaaaaaaa") })
        #expect(settled < claimed, "coord-wake/1 host obligation 4: settle before claiming")

        // The worker left the roster. The request is still this consumer's to settle.
        let gone = HolyCoordWakeLedgerFixture()
        gone.listings = [try Self.wantedListing(state: "dispatching", consumer: Self.mine)]
        let elsewhere = Self.facts(harness: "0123456789abcdef0123456789abcdef")
        let silent = HolyCoordWakeTransportFixture()
        silent.receiptResults = [.submitted(evidence: HolyCoordWakeTransportFixture.written, sentAtMilliseconds: 5)]
        await Self.consumer(ledger: gone, transport: silent, journal: .init(entries: [try Self.entry(.dispatchRecorded)]), facts: elsewhere).pollOnce()
        #expect(gone.calls.last == "outcome wrq-1 submitted: \(HolyCoordWakeTransportFixture.written)")
    }

    @Test func aRequestMadeUnderAnEarlierIdentityStaysFencedUntilEvidenceSettlesIt() async throws {
        let facts = Self.facts()
        let legacy = "session-holyalphamac"  // what Coord made of `holy:<hostname>` on both machines
        let journal = HolyCoordWakeMemoryJournal(entries: [try Self.entry(.dispatchRecorded, consumer: legacy)])
        // While the earlier identity still reads active, its request is not this consumer's to touch.
        let live = HolyCoordWakeLedgerFixture()
        live.listings = [try Self.wantedListing(state: "dispatching", consumer: legacy)]
        let transport = HolyCoordWakeTransportFixture()
        let consumer = Self.consumer(ledger: live, transport: transport, journal: journal, facts: facts)
        await consumer.pollOnce()
        #expect(live.verbs == ["list", "role"])
        #expect(transport.receipts.isEmpty && transport.frames == 0)
        #expect(consumer.status(for: facts.sessionID)?.phase == .uncertain)

        // Its presence lapsed: Coord reads unknown and refuses every new request. Holy made this
        // request (its journal has it), so it may settle it, from the send record only.
        var lapsed = try Self.wantedListing(state: "unknown", consumer: legacy, presence: "idle")
        lapsed.demands[0].notification.unknown = .init(how: "lapsed after dispatch-started", request: "wrq-1",
                                                       detail: "no receipt exists and the holder is gone")
        live.listings = [lapsed]
        await consumer.pollOnce()
        #expect(live.verbs == ["list", "role", "list"], "no request, no outcome without evidence")
        #expect(transport.receipts == ["wrq-1 route=local store=\(HolyCoordWakeTransportFixture.store)"])
        #expect(transport.frames == 0)
        #expect(consumer.status(for: facts.sessionID)?.phase == .uncertain)

        transport.receiptResults = [.notSent(reason: "send record wrq-1: sealed unsent")]
        await consumer.pollOnce()
        #expect(live.calls.last == "outcome wrq-1 failed: nothing sent: send record wrq-1: sealed unsent")
        #expect(transport.frames == 0)
    }

    @Test func uncertainSubmissionStaysUncertainUntilTheSendRecordSettlesIt() async throws {
        let facts = Self.facts()
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listings = [try Self.wantedListing()]
        let transport = HolyCoordWakeTransportFixture()
        transport.deliverResults = [.unknown(evidence: "the delivery program exited 1 without a receipt")]
        let journal = HolyCoordWakeMemoryJournal()
        let consumer = Self.consumer(ledger: ledger, transport: transport, journal: journal, facts: facts)
        await consumer.pollOnce()
        #expect(ledger.calls.last == "outcome wrq-1 unknown: the delivery program exited 1 without a receipt")
        #expect(consumer.status(for: facts.sessionID)?.phase == .uncertain)

        var unknown = try Self.wantedListing(state: "unknown", consumer: Self.mine)
        unknown.demands[0].notification.unknown = .init(how: "recorded", request: "wrq-1", detail: "the delivery program exited 1 without a receipt")
        ledger.listings = [unknown]
        await consumer.pollOnce()
        // The send record is silent: no second send, no new outcome.
        #expect(transport.receipts.count == 1 && transport.frames == 1)
        #expect(ledger.verbs.filter { $0 == "outcome" }.count == 1)
        #expect(consumer.status(for: facts.sessionID)?.phase == .uncertain)

        transport.receiptResults = [.submitted(evidence: HolyCoordWakeTransportFixture.written, sentAtMilliseconds: nil)]
        await consumer.pollOnce()
        #expect(ledger.calls.last == "outcome wrq-1 submitted: \(HolyCoordWakeTransportFixture.written)")
        #expect(consumer.status(for: facts.sessionID)?.phase == .submitted)
        #expect(transport.frames == 1)
    }

    // MARK: - Finding 3: the recipient the dispatch receipt pinned

    @Test func aRecipientReplacedBetweenTheListingAndTheDispatchMarkIsNeverSentTo() async throws {
        let facts = Self.facts()
        let replacements: [(String, (HolyCoordWakeDispatchRecipient) -> HolyCoordWakeDispatchRecipient?, String)] = [
            ("pid", { var r = $0; r.pid = 99999; return r }, "pid 88879 → 99999"),
            ("process start", { var r = $0; r.pidStart = "Fri Nov  6 08:00:00 2026"; return r }, "process start Tue Nov  3 11:05:03 2026 → Fri Nov  6 08:00:00 2026"),
            ("session", { var r = $0; r.session = "0123456789abcdef0123456789abcdef"; return r }, "session \(Self.harnessID) → 0123456789abcdef0123456789abcdef"),
            ("pane", { var r = $0; r.pane = "%8"; return r }, "pane %5 → %8"),
        ]
        for (part, pin, difference) in replacements {
            let ledger = HolyCoordWakeLedgerFixture()
            ledger.listings = [try Self.wantedListing()]
            ledger.pin = pin
            let transport = HolyCoordWakeTransportFixture()
            let journal = HolyCoordWakeMemoryJournal()
            let consumer = Self.consumer(ledger: ledger, transport: transport, journal: journal, facts: facts)
            await consumer.pollOnce()
            #expect(transport.frames == 0, "a changed \(part) must not be sent to")
            #expect(ledger.calls.last == "outcome wrq-1 failed: nothing sent: the recipient changed between the listing and the dispatch mark (\(difference)); neither incarnation was sent to")
            #expect(consumer.status(for: facts.sessionID)?.phase == .pending)
            let entry = try #require(try journal.load(requestID: "wrq-1"))
            #expect(entry.outcome == "failed" && entry.recipient == nil, "nothing was bound")
        }
    }

    @Test func aDispatchReceiptWithoutACompleteRecipientIsRefused() async throws {
        let facts = Self.facts()
        let gaps: [((HolyCoordWakeDispatchRecipient) -> HolyCoordWakeDispatchRecipient?, String)] = [
            ({ _ in nil }, "missing session, pid, process start, pane"),
            ({ var r = $0; r.pane = nil; return r }, "missing pane"),
            ({ var r = $0; r.session = " "; return r }, "missing session"),
            ({ var r = $0; r.pid = nil; r.pidStart = nil; return r }, "missing pid, process start"),
        ]
        for (pin, missing) in gaps {
            let ledger = HolyCoordWakeLedgerFixture()
            ledger.listings = [try Self.wantedListing()]
            ledger.pin = pin
            let transport = HolyCoordWakeTransportFixture()
            let consumer = Self.consumer(ledger: ledger, transport: transport, facts: facts)
            await consumer.pollOnce()
            #expect(transport.frames == 0)
            #expect(ledger.calls.last == "outcome wrq-1 failed: nothing sent: coord's dispatch receipt pinned no complete recipient (\(missing)); a delivery cannot be bound to it")
        }
        // A receipt that carries no dispatch record at all is no authorization.
        let bare = HolyCoordWakeLedgerFixture()
        bare.listings = [try Self.wantedListing()]
        bare.dispatchingReplies = [.receipt(.init(success: true, change: "recorded", phase: "dispatch-started",
                                                  request: .init(id: "wrq-1", consumer: Self.mine)))]
        let transport = HolyCoordWakeTransportFixture()
        await Self.consumer(ledger: bare, transport: transport, facts: facts).pollOnce()
        #expect(transport.frames == 0)
        #expect(bare.calls.last == "outcome wrq-1 failed: nothing sent: coord's dispatch receipt carried no dispatch record for wrq-1")
    }

    @Test func theUnchangedRecipientIsDeliveredExactlyAsTheReceiptPinnedItAndRecoveryKeepsThatBinding() async throws {
        let facts = Self.facts()
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listings = [try Self.wantedListing()]
        let transport = HolyCoordWakeTransportFixture()
        transport.deliverResults = [.unknown(evidence: "host link transport: peer_silent")]
        let journal = HolyCoordWakeMemoryJournal()
        let consumer = Self.consumer(ledger: ledger, transport: transport, journal: journal, facts: facts)
        await consumer.pollOnce()
        let target = try #require(transport.delivered.first)
        #expect(target.expectedPID == 88879 && target.expectedPIDStart == "Tue Nov  3 11:05:03 2026")
        #expect(target.expectedSession == Self.harnessID && target.pane == "%5")
        let bound = try #require(try journal.load(requestID: "wrq-1")?.recipient)
        #expect(bound.pid == 88879 && bound.pane == "%5" && bound.session == Self.harnessID)

        // Later the listing shows another process in that worker's place. Recovery asks the send
        // record about the request; it never rebuilds a target from the new listing.
        var moved = try Self.wantedListing(state: "unknown", consumer: Self.mine, pid: 99999)
        moved.demands[0].notification.unknown = .init(how: "recorded", request: "wrq-1", detail: "host link transport: peer_silent")
        ledger.listings = [moved]
        await consumer.pollOnce()
        #expect(transport.receipts == ["wrq-1 route=local store=\(HolyCoordWakeTransportFixture.store)"])
        #expect(transport.frames == 1)
        #expect(try journal.load(requestID: "wrq-1")?.recipient == bound)
    }

    // MARK: - The rest of the matrix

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
        #expect(transport.frames == 0)

        // The ledger answers but the session's own link is down: wait, say why.
        let flaky = HolyCoordWakeLedgerFixture()
        flaky.listings = [try Self.wantedListing()]
        let degraded = Self.facts(remote: true, transportIssue: "Host Link transport: peer_silent")
        let waiting = Self.consumer(ledger: flaky, transport: transport, facts: degraded)
        await waiting.pollOnce()
        #expect(flaky.calls.last == "waiting wrq-1: host link: Host Link transport: peer_silent")
        #expect(transport.frames == 0)

        // A remote worker's store and receipts are read over its own route.
        let reachable = HolyCoordWakeLedgerFixture()
        reachable.listings = [try Self.wantedListing()]
        let routed = HolyCoordWakeTransportFixture()
        await Self.consumer(ledger: reachable, transport: routed, facts: remote).pollOnce()
        #expect(routed.storeReads == ["studio"] && routed.frames == 1)

        // An installed agent-do without the contract is named, not guessed around, and
        // nothing is registered on its board: the listing refuses before any role call.
        let old = HolyCoordWakeLedgerFixture()
        old.listError = HolyCoordWakeLedgerError.unavailable("the agent-do serving \(Self.board) predates coord-wake/1")
        let unavailable = Self.consumer(ledger: old, transport: transport, facts: Self.facts())
        await unavailable.pollOnce()
        #expect(unavailable.boardIssues[Self.board]?.contains("predates coord-wake/1") == true)
        #expect(old.verbs == ["list"])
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
        #expect(ledger.verbs == ["list", "role"])
    }

    @Test func noJournalEntryNoSend() async throws {
        let facts = Self.facts()
        // The journal cannot record the reservation: Holy steps back instead of holding it.
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listings = [try Self.wantedListing()]
        let transport = HolyCoordWakeTransportFixture()
        let broken = HolyCoordWakeMemoryJournal()
        broken.rejectWrites = true
        let consumer = Self.consumer(ledger: ledger, transport: transport, journal: broken, facts: facts)
        await consumer.pollOnce()
        #expect(transport.frames == 0)
        #expect(ledger.verbs == ["list", "role", "request", "outcome"])
        #expect(ledger.calls.last?.hasPrefix("outcome wrq-1 released: reservation released: send journal unavailable") == true)
        #expect(consumer.status(for: facts.sessionID)?.phase == .pending)

        // The journal fails exactly at `dispatch_recorded`, after Coord's mark: nothing was sent
        // (the transport is called only after that save), and that is recorded as a failure.
        let marked = HolyCoordWakeLedgerFixture()
        marked.listings = [try Self.wantedListing()]
        let failing = HolyCoordWakeMemoryJournal()
        failing.rejectSteps = [.dispatchRecorded]
        let second = Self.consumer(ledger: marked, transport: transport, journal: failing, facts: facts)
        await second.pollOnce()
        #expect(transport.frames == 0)
        #expect(marked.calls.last?.hasPrefix("outcome wrq-1 failed: nothing sent: send journal write failed before the transport was touched") == true)

        // A journal already past `reserved` for a request the ledger shows as a mere
        // reservation: the transport may have run for it. It is not sent again.
        let inconsistent = HolyCoordWakeLedgerFixture()
        inconsistent.listings = [try Self.wantedListing(state: "requested", consumer: Self.mine)]
        let third = Self.consumer(ledger: inconsistent, transport: transport, journal: .init(entries: [try Self.entry(.dispatchRecorded)]), facts: facts)
        await third.pollOnce()
        #expect(transport.frames == 0)
        #expect(inconsistent.verbs == ["list", "role"])
        #expect(third.status(for: facts.sessionID)?.phase == .uncertain)
    }

    @Test func aConsumerInsideTheTestHostNeverStartsPolling() async throws {
        // App-hosted tests start the host app; a polling consumer there would register on,
        // and deliver to, the developer's live boards.
        #expect(HolyCoordWakeConsumer.isHostedByTests)
        let ledger = HolyCoordWakeLedgerFixture()
        ledger.listings = [try Self.wantedListing()]
        let consumer = Self.consumer(ledger: ledger, transport: HolyCoordWakeTransportFixture(), facts: Self.facts())
        consumer.start()
        #expect(!consumer.isRunning)
        await Task.yield()
        #expect(ledger.calls.isEmpty)
    }
}

/// Lets a test change the roster facts between polls.
final class HolyCoordWakeFactsBox: @unchecked Sendable {
    var value: HolyCoordWakeSessionFacts
    init(_ value: HolyCoordWakeSessionFacts) { self.value = value }
}
