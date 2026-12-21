import Foundation

/// What the workspace knows about one roster session that the wake consumer
/// needs: identity, lifecycle evidence and the board it works in.
struct HolyCoordWakeSessionFacts: Equatable, Sendable {
    let sessionID: UUID
    let launchSpec: HolySessionLaunchSpec
    let evidence: HolyCoordWakeSessionEvidence
    /// Repository root whose coord ledger this session participates in.
    let boardRoot: String?

    var board: HolyCoordWakeBoard? {
        guard let boardRoot else { return nil }
        let transport = launchSpec.transport.normalized
        return .init(root: boardRoot, route: transport.isRemote ? transport.sshDestination : nil)
    }
}

/// The compact, inspectable delivery state of one session: what Coord wants
/// from it, where delivery stands, and why. Shown on the context panel.
///
/// `submitted` means one thing: the host's send record shows this request's
/// frame written to the worker's inbox socket. Whether the runtime accepted it
/// is not observable and is never shown; `acknowledged` is the worker's own
/// `drop ack`; a resolved drop leaves the ledger's demands altogether.
struct HolyCoordWakeSessionStatus: Equatable, Sendable {
    enum Phase: String, Equatable, Sendable, CaseIterable {
        case nothingPending = "nothing pending"
        case pending = "pending"
        case queued = "queued while busy"
        case heldByOther = "held by another Holy"
        case dispatching = "dispatching"
        case submitted = "notification submitted"
        case acknowledged = "worker acknowledged"
        case uncertain = "uncertain"
    }

    var phase: Phase
    var reason: String?
    var assignmentID: String?
    var assignmentTitle: String?
    var dropID: String?
    var requestID: String?
    var boardLabel: String?
    var observedAt: Date
    /// Last verified transport result, with its source and time.
    var lastReceipt: String?
    /// A held reason only a human can settle (pending or ambiguous recipient).
    var needsYou: String?
    /// Drops this session filed that still wait on another agent.
    var waitingOnOthers: [String] = []

    init(phase: Phase, reason: String? = nil, boardLabel: String? = nil, observedAt: Date) {
        self.phase = phase
        self.reason = reason
        self.boardLabel = boardLabel
        self.observedAt = observedAt
    }
}

/// Holy as a `coord-wake/1` host adapter. It reads every board its roster
/// sessions work in, holds one reservation per demand, waits while the worker
/// is busy, delivers through the runtime's inbox when the worker is idle, and
/// records every transport fact separately from the worker's own ack. It never
/// selects a session, focuses a window or touches the terminal.
///
/// Three rules carry the safety of it:
/// - Ownership is decided on Coord's own id for this consumer, and sending is
///   authorized only by Holy's own journal entry for the request.
/// - A delivery is bound to the recipient Coord pinned in its dispatch
///   receipt; a missing or changed recipient is refused.
/// - Once the transport may have started, the outcome is unknown until the
///   host's send record for that exact request says otherwise. Silence, a
///   missing receipt and unrelated terminal activity establish nothing.
@MainActor
final class HolyCoordWakeConsumer: ObservableObject {
    @Published private(set) var statusBySessionID: [UUID: HolyCoordWakeSessionStatus] = [:]
    @Published private(set) var boardIssues: [String: String] = [:]
    @Published private(set) var lastPollAt: Date?

    /// Repeated failed deliveries stop at Holy's existing delivery retry ceiling.
    static var maximumFailedAttempts: Int { HolyTmuxSessionMetadataDeliveryState.maximumRetryAttempts }

    /// App-hosted tests start the host app. A consumer polling there would
    /// register on, and deliver to, the developer's live boards and workers.
    static var isHostedByTests: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }

    private let ledger: any HolyCoordWakeLedger
    private let transport: any HolyCoordWakeTransport
    private let journal: any HolyCoordWakeJournaling
    private let facts: @MainActor () -> [HolyCoordWakeSessionFacts]
    private let deliveryHostNames: [String]
    private let now: () -> Date
    private let pollInterval: TimeInterval
    private var pollTask: Task<Void, Never>?
    private var declaredRoles: Set<HolyCoordWakeBoard> = []
    private var inFlightDemandIDs: Set<String> = []
    private var lastWaitingReasonByRequestID: [String: String] = [:]
    private var pollInProgress = false

    init(
        ledger: any HolyCoordWakeLedger,
        transport: any HolyCoordWakeTransport,
        journal: any HolyCoordWakeJournaling,
        deliveryHostNames: [String],
        pollInterval: TimeInterval = HolySession.backgroundDerivedStateRefreshInterval,
        now: @escaping () -> Date = Date.init,
        facts: @escaping @MainActor () -> [HolyCoordWakeSessionFacts]
    ) {
        self.ledger = ledger
        self.transport = transport
        self.journal = journal
        self.deliveryHostNames = deliveryHostNames
        self.pollInterval = pollInterval
        self.now = now
        self.facts = facts
    }

    var isRunning: Bool { pollTask != nil }

    func start() {
        guard pollTask == nil, !Self.isHostedByTests else { return }
        let interval = pollInterval
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollOnce()
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    func status(for sessionID: UUID) -> HolyCoordWakeSessionStatus? {
        statusBySessionID[sessionID]
    }

    /// One pass over every board. Also the test entry point.
    func pollOnce() async {
        guard !pollInProgress else { return }
        pollInProgress = true
        defer { pollInProgress = false }
        let facts = facts()
        let observed = now()
        var boards: [HolyCoordWakeBoard: [HolyCoordWakeSessionFacts]] = [:]
        var statuses: [UUID: HolyCoordWakeSessionStatus] = [:]
        for fact in facts {
            statuses[fact.sessionID] = .init(phase: .nothingPending, boardLabel: fact.board?.label, observedAt: observed)
            if let board = fact.board { boards[board, default: []].append(fact) }
        }
        var issues: [String: String] = [:]
        for (board, members) in boards.sorted(by: { $0.key.label < $1.key.label }) {
            do {
                // Listing first: a board whose agent-do predates the contract
                // refuses here, before Holy has registered anything on it.
                let listing = try await ledger.list(board: board)
                guard let consumer = listing.canonicalConsumer else {
                    throw HolyCoordWakeLedgerError.malformed("coord did not say who this consumer is; whose requests are whose cannot be decided")
                }
                if !declaredRoles.contains(board) {
                    try await ledger.declareReadOnlyRole(board: board)
                    declaredRoles.insert(board)
                }
                let context = Context(board: board, consumer: consumer,
                                      instruction: listing.list.instruction ?? HolyCoordWakeContract.fallbackInstruction,
                                      hostNames: board.isRemote ? [listing.hostName].compactMap { $0 } : deliveryHostNames,
                                      observed: observed)
                await process(listing.list, context, members: members, statuses: &statuses)
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                issues[board.label] = message
                for member in members {
                    statuses[member.sessionID] = .init(phase: .pending, reason: "coord ledger unavailable: \(message)",
                                                       boardLabel: board.label, observedAt: observed)
                }
            }
        }
        if statusBySessionID != statuses { statusBySessionID = statuses }
        if boardIssues != issues { boardIssues = issues }
        lastPollAt = observed
    }

    /// One board's listing and who Coord says this consumer is on it.
    private struct Context {
        let board: HolyCoordWakeBoard
        /// Coord's canonical id for this consumer, from the listing.
        let consumer: String
        let instruction: String
        let hostNames: [String]
        let observed: Date
    }

    /// One demand and the roster session it addresses.
    private struct Scope {
        let demand: HolyCoordWakeDemand
        let member: HolyCoordWakeSessionFacts
        let context: Context
    }

    // MARK: - One board

    private func process(
        _ list: HolyCoordWakeDemandList, _ context: Context, members: [HolyCoordWakeSessionFacts],
        statuses: inout [UUID: HolyCoordWakeSessionStatus]
    ) async {
        let blank = HolyCoordWakeSessionStatus(phase: .nothingPending, boardLabel: context.board.label, observedAt: context.observed)
        // Host obligation 4: before claiming anything, settle every request
        // already in dispatch or unknown that this consumer can speak for.
        for demand in list.demands where Self.isOutstanding(demand) {
            let member = Self.resolve(demand, among: members)
            var status = member.flatMap { statuses[$0.sessionID] } ?? blank
            Self.describe(demand, into: &status)
            await settleOutstanding(demand, member: member, context, status: &status)
            if let member { statuses[member.sessionID] = status }
        }
        for demand in list.demands where !Self.isOutstanding(demand) {
            guard let demandID = demand.demandId, !inFlightDemandIDs.contains(demandID),
                  let member = Self.resolve(demand, among: members) else { continue }
            var status = statuses[member.sessionID] ?? blank
            Self.describe(demand, into: &status)
            let request = demand.notification.request
            let scope = Scope(demand: demand, member: member, context: context)
            switch demand.notification.state {
            case "wanted":
                await handleWanted(scope, status: &status)
            case "requested", "pending readiness":
                // Coord's id for the holder against Coord's id for this consumer: never the name Holy pinned.
                if request?.consumer == context.consumer {
                    await handleReservation(scope, status: &status)
                } else {
                    status.phase = .heldByOther
                    status.reason = "held by \(request?.consumerLabel ?? request?.consumer ?? "another consumer") since \(request?.requestedAt ?? "?")"
                }
            case "submitted":
                status.phase = .submitted
                status.reason = Self.awaitingAcknowledgment
                status.lastReceipt = "submitted \(request?.outcome?.at ?? "") by \(request?.consumerLabel ?? request?.consumer ?? "?")"
            default:
                status.phase = .pending
                status.reason = "notification state \(demand.notification.state)"
            }
            statuses[member.sessionID] = status
        }
        for demand in list.held {
            if let member = Self.resolve(demand, among: members),
               var status = statuses[member.sessionID], status.phase == .nothingPending {
                Self.describe(demand, into: &status)
                if demand.acknowledged != nil {
                    status.phase = .acknowledged
                    status.reason = demand.reason
                    if let request = demand.notification.request {
                        status.lastReceipt = "\(request.outcome?.state ?? request.phase ?? "requested") \(request.outcome?.at ?? request.requestedAt ?? "")"
                    }
                } else {
                    status.phase = .pending
                    status.reason = demand.reason
                    if demand.recipient.state != "resolved" { status.needsYou = demand.reason }
                }
                statuses[member.sessionID] = status
            }
            Self.recordOwnership(of: demand, members: members, statuses: &statuses)
        }
        for demand in list.demands {
            Self.recordOwnership(of: demand, members: members, statuses: &statuses)
        }
    }

    static let awaitingAcknowledgment = "submitted to the worker's runtime; awaiting the worker's own acknowledgment"

    /// Dispatch started, or an outcome nobody could establish: settled before anything is claimed.
    private static func isOutstanding(_ demand: HolyCoordWakeDemand) -> Bool {
        demand.notification.state == "dispatching" || demand.notification.state == "unknown"
    }

    private static func describe(_ demand: HolyCoordWakeDemand, into status: inout HolyCoordWakeSessionStatus) {
        status.assignmentID = demand.assignment?.id
        status.assignmentTitle = demand.assignment?.title
        status.dropID = demand.drop.id
        status.requestID = demand.notification.request?.id
    }

    /// A drop this session filed that still waits on another agent.
    private static func recordOwnership(
        of demand: HolyCoordWakeDemand, members: [HolyCoordWakeSessionFacts],
        statuses: inout [UUID: HolyCoordWakeSessionStatus]
    ) {
        guard let owner = demand.drop.owner else { return }
        for member in members where HolyHarnessSessionIdentity.matches(member.evidence.harnessSessionID, owner) {
            let recipient = demand.recipient.agentId ?? demand.recipient.state
            let line = "\(demand.drop.id) → \(recipient): \(demand.stage ?? demand.notification.state)"
            if statuses[member.sessionID]?.waitingOnOthers.contains(line) == false {
                statuses[member.sessionID]?.waitingOnOthers.append(line)
            }
        }
    }

    /// The one roster session a demand addresses, or nil. Prefix collisions are
    /// ambiguity, never permission to pick a row.
    static func resolve(_ demand: HolyCoordWakeDemand, among members: [HolyCoordWakeSessionFacts]) -> HolyCoordWakeSessionFacts? {
        let candidates = [demand.recipientHarness?.session, demand.recipient.agentId, demand.assignment?.claimant]
        for identity in candidates.compactMap({ $0 }) {
            if let match = HolyHarnessSessionIdentity.uniqueMatch(for: identity, in: members, identityOf: { $0.evidence.harnessSessionID }) {
                return match
            }
        }
        return nil
    }

    // MARK: - Wanted

    private func handleWanted(_ scope: Scope, status: inout HolyCoordWakeSessionStatus) async {
        let (demand, member, board) = (scope.demand, scope.member, scope.context.board)
        let readiness = HolyCoordWakeReadinessPolicy.evaluate(member.evidence, recipient: demand.recipientHarness,
                                                              deliveryHostNames: scope.context.hostNames, now: now(),
                                                              isExplicitContinue: demand.drop.forWorkAction == "continue")
        if case let .undeliverable(reason) = readiness {
            status.phase = .pending
            status.reason = reason
            return
        }
        let attempts = demand.notification.attempts ?? 0
        if attempts >= Self.maximumFailedAttempts {
            status.phase = .pending
            status.reason = "delivery was attempted \(attempts) times without a submission; not requesting again"
            return
        }
        let reply: HolyCoordWakeReply
        do {
            reply = try await ledger.request(board: board, dropID: demand.drop.id, revision: demand.drop.revision, after: nil, evidence: nil)
        } catch {
            status.phase = .pending
            status.reason = "could not reserve the demand: \((error as? LocalizedError)?.errorDescription ?? String(describing: error))"
            return
        }
        switch reply {
        case let .refusal(refusal):
            status.phase = refusal.isHeldByAnotherConsumer ? .heldByOther : (refusal.isOutstandingUnknown ? .uncertain : .pending)
            status.reason = refusal.error
        case let .receipt(receipt):
            guard let request = receipt.request, let demandID = demand.demandId else {
                status.phase = .pending
                status.reason = "coord returned no request id"
                return
            }
            status.requestID = request.id
            guard request.consumer == scope.context.consumer else {
                status.phase = .pending
                status.reason = "coord attributed request \(request.id) to \(request.consumer ?? "nobody"), not to this consumer (\(scope.context.consumer)); not acting on it"
                return
            }
            // The journal entry is what authorizes a send. No entry, no reservation.
            var entry: HolyCoordWakeJournalEntry
            do {
                entry = try journal.load(requestID: request.id) ?? HolyCoordWakeJournalEntry(
                    requestID: request.id, demandID: demandID, dropID: demand.drop.id, boardRoot: board.root, route: board.route,
                    sessionID: member.sessionID, consumer: scope.context.consumer, step: .reserved, updatedAt: now())
                try journal.save(entry)
            } catch {
                let failure = "send journal unavailable: \(error.localizedDescription)"
                _ = try? await ledger.outcome(board: board, dropID: demand.drop.id, requestID: request.id, outcome: .released,
                                              evidence: "reservation released: \(failure)")
                status.phase = .pending
                status.reason = "\(failure); the reservation was released"
                return
            }
            switch readiness {
            case let .waiting(reason):
                await recordWaiting(reason, board: board, dropID: demand.drop.id, requestID: request.id, status: &status)
            case let .ready(evidence):
                await dispatch(scope, requestID: request.id, evidence: evidence, entry: &entry, status: &status)
            case .undeliverable:
                break
            }
        }
    }

    /// A reservation Coord attributes to this consumer. A reservation has no
    /// dispatch mark, so nothing can have been sent for it; a restarted
    /// consumer under the same id is the same consumer and carries it on.
    /// Holy journals it before going further: without a journal entry there is
    /// no send.
    private func handleReservation(_ scope: Scope, status: inout HolyCoordWakeSessionStatus) async {
        let (demand, member, board) = (scope.demand, scope.member, scope.context.board)
        guard let requestID = demand.notification.request?.id, let demandID = demand.demandId else { return }
        var entry: HolyCoordWakeJournalEntry
        do {
            entry = try journal.load(requestID: requestID) ?? HolyCoordWakeJournalEntry(
                requestID: requestID, demandID: demandID, dropID: demand.drop.id, boardRoot: board.root, route: board.route,
                sessionID: member.sessionID, consumer: scope.context.consumer, step: .reserved, updatedAt: now())
            try journal.save(entry)
        } catch {
            let failure = "send journal unavailable: \(error.localizedDescription)"
            _ = try? await ledger.outcome(board: board, dropID: demand.drop.id, requestID: requestID, outcome: .released,
                                          evidence: "reservation released: \(failure)")
            status.phase = .pending
            status.reason = "\(failure); the reservation was released"
            return
        }
        let readiness = HolyCoordWakeReadinessPolicy.evaluate(member.evidence, recipient: demand.recipientHarness,
                                                              deliveryHostNames: scope.context.hostNames, now: now(),
                                                              isExplicitContinue: demand.drop.forWorkAction == "continue")
        switch readiness {
        case let .waiting(reason):
            await recordWaiting(reason, board: board, dropID: demand.drop.id, requestID: requestID, status: &status)
        case let .undeliverable(reason):
            _ = try? await ledger.outcome(board: board, dropID: demand.drop.id, requestID: requestID, outcome: .released,
                                          evidence: "reservation released: \(reason)")
            status.phase = .pending
            status.reason = reason
        case let .ready(evidence):
            await dispatch(scope, requestID: requestID, evidence: evidence, entry: &entry, status: &status)
        }
    }

    private func recordWaiting(_ reason: String, board: HolyCoordWakeBoard, dropID: String, requestID: String,
                               status: inout HolyCoordWakeSessionStatus) async {
        status.phase = .queued
        status.reason = reason
        guard lastWaitingReasonByRequestID[requestID] != reason else { return }
        if case .receipt = (try? await ledger.waiting(board: board, dropID: dropID, requestID: requestID, reason: reason)) ?? .refusal(.init(success: false, error: "unrecorded")) {
            lastWaitingReasonByRequestID[requestID] = reason
        }
    }

    // MARK: - Dispatch

    /// The delivery target is the recipient Coord pinned, nothing else.
    static func deliveryTarget(
        _ recipient: HolyCoordWakeIncarnation, member: HolyCoordWakeSessionFacts, requestID: String, instruction: String, sendStore: String?,
        isExplicitContinue: Bool = false
    ) -> HolyCoordWakeDeliveryTarget {
        .init(sessionID: member.sessionID, launchSpec: member.launchSpec, pane: recipient.pane, runtime: member.evidence.runtime,
              expectedPID: recipient.pid, expectedPIDStart: recipient.pidStart, expectedSession: recipient.session,
              instruction: instruction, requestID: requestID, sendStore: sendStore,
              allowFailedReload: isExplicitContinue || member.evidence.lifecycleReasonCode == "turn-failed-capacity")
    }

    private func dispatch(
        _ scope: Scope, requestID: String, evidence: String,
        entry: inout HolyCoordWakeJournalEntry, status: inout HolyCoordWakeSessionStatus
    ) async {
        let (demand, member, board) = (scope.demand, scope.member, scope.context.board)
        guard let demandID = demand.demandId else { return }
        guard let listed = HolyCoordWakeIncarnation(listed: demand) else {
            status.phase = .pending
            status.reason = "coord recorded no complete process, session and pane for the worker"
            return
        }
        // Obligation 3: at most one send per request id. A journal already
        // past `reserved` means the transport may have run for this request,
        // whatever the ledger shows now.
        guard entry.step == .reserved else {
            status.phase = .uncertain
            status.reason = "the send journal for \(requestID) is already at \(entry.step.rawValue); it is not sent again"
            return
        }
        inFlightDemandIDs.insert(demandID)
        defer { inFlightDemandIDs.remove(demandID) }
        // Pin the worker host's send-record store before the dispatch mark.
        // Only a store that existed before dispatch can later establish that
        // nothing was sent.
        entry.sendStore = await transport.sendStore(route: board.route)
        entry.updatedAt = now()
        do {
            try journal.save(entry)
        } catch {
            status.phase = .pending
            status.reason = "send journal unavailable before dispatch: \(error.localizedDescription)"
            return
        }
        let reply: HolyCoordWakeReply
        do {
            reply = try await ledger.dispatching(board: board, dropID: demand.drop.id, requestID: requestID,
                                                 evidence: "\(evidence); request \(requestID)")
        } catch {
            status.phase = .pending
            status.reason = "dispatch mark not recorded: \((error as? LocalizedError)?.errorDescription ?? String(describing: error))"
            return
        }
        let receipt: HolyCoordWakeReceipt
        switch reply {
        case let .refusal(refusal):
            // Nothing was marked and nothing is sent; the reservation stands or the demand moved.
            status.phase = refusal.isDoNotSend ? .pending : .uncertain
            status.reason = refusal.error
            entry.evidence = "dispatch refused: \(refusal.error)"
            entry.updatedAt = now()
            try? journal.save(entry)
            return
        case let .receipt(value):
            receipt = value
        }
        // Coord's mark stands from here. Holy has not touched the transport yet,
        // so every refusal below is a recorded failure with nothing sent.
        guard receipt.request?.id == requestID, let mark = receipt.request?.dispatch else {
            await record(.notSent(reason: "coord's dispatch receipt carried no dispatch record for \(requestID)"),
                         demand: demand, board: board, requestID: requestID, entry: &entry, status: &status)
            return
        }
        guard let pinned = HolyCoordWakeIncarnation(pinned: mark.recipient) else {
            let missing = HolyCoordWakeIncarnation.missingParts(of: mark.recipient).joined(separator: ", ")
            await record(.notSent(reason: "coord's dispatch receipt pinned no complete recipient (missing \(missing)); a delivery cannot be bound to it"),
                         demand: demand, board: board, requestID: requestID, entry: &entry, status: &status)
            return
        }
        let changed = pinned.differences(from: listed)
        guard changed.isEmpty else {
            // Readiness was established for the listed incarnation and Coord
            // pinned another. Neither is sent to: the old one is no longer the
            // authorized recipient and the new one has not been found ready.
            await record(.notSent(reason: "the recipient changed between the listing and the dispatch mark (\(changed.joined(separator: "; "))); neither incarnation was sent to"),
                         demand: demand, board: board, requestID: requestID, entry: &entry, status: &status)
            return
        }
        entry.step = .dispatchRecorded
        entry.recipient = pinned
        entry.dispatchedAt = mark.at
        entry.updatedAt = now()
        do {
            try journal.save(entry)
        } catch {
            // Obligation 1: never send for a request the journal does not show as dispatch recorded.
            await record(.notSent(reason: "send journal write failed before the transport was touched: \(error.localizedDescription)"),
                         demand: demand, board: board, requestID: requestID, entry: &entry, status: &status)
            return
        }
        status.phase = .dispatching
        status.reason = nil
        let target = Self.deliveryTarget(pinned, member: member, requestID: requestID,
                                         instruction: mark.instruction ?? scope.context.instruction, sendStore: entry.sendStore,
                                         isExplicitContinue: demand.drop.forWorkAction == "continue")
        let result = await transport.deliver(target)
        await record(result, demand: demand, board: board, requestID: requestID, entry: &entry, status: &status)
    }

    /// Save what the transport established, then tell Coord. The result is
    /// durable in the journal before the ledger hears it, so a crash between
    /// the two replays the same result instead of asking again.
    private func record(
        _ result: HolyCoordWakeDeliveryResult, demand: HolyCoordWakeDemand, board: HolyCoordWakeBoard, requestID: String,
        entry: inout HolyCoordWakeJournalEntry, status: inout HolyCoordWakeSessionStatus
    ) async {
        let outcome: HolyCoordWakeOutcome
        let evidence: String
        switch result {
        case let .submitted(detail, sentAt):
            outcome = .submitted
            evidence = detail
            entry.sentAtMilliseconds = sentAt
            status.phase = .submitted
            status.reason = Self.awaitingAcknowledgment
        case let .notSent(reason):
            outcome = .failed
            evidence = "nothing sent: \(reason)"
            status.phase = .pending
            status.reason = "not sent: \(reason)"
        case let .unknown(detail):
            outcome = .unknown
            evidence = detail
            status.phase = .uncertain
            status.reason = detail
        }
        entry.step = .sent
        entry.outcome = outcome.rawValue
        entry.evidence = evidence
        entry.updatedAt = now()
        try? journal.save(entry)
        let recorded = try? await ledger.outcome(board: board, dropID: demand.drop.id, requestID: requestID, outcome: outcome, evidence: evidence)
        if case .receipt = recorded {
            entry.step = .receiptRecorded
            entry.updatedAt = now()
            try? journal.save(entry)
        }
        status.lastReceipt = "\(outcome.rawValue) \(ISO8601DateFormatter().string(from: now())): \(evidence)"
    }

    // MARK: - Recovery

    /// A determinate transport result Holy already saved for this request.
    private static func savedResult(_ entry: HolyCoordWakeJournalEntry) -> HolyCoordWakeDeliveryResult? {
        guard entry.step == .sent || entry.step == .receiptRecorded, let evidence = entry.evidence else { return nil }
        switch entry.outcome.flatMap(HolyCoordWakeOutcome.init(rawValue:)) {
        case .submitted:
            return .submitted(evidence: evidence, sentAtMilliseconds: entry.sentAtMilliseconds)
        case .failed:
            let prefix = "nothing sent: "
            return .notSent(reason: evidence.hasPrefix(prefix) ? String(evidence.dropFirst(prefix.count)) : evidence)
        case .unknown, .released, nil:
            return nil
        }
    }

    /// A request in dispatch or unknown. A journal entry at `dispatchRecorded`
    /// means the transport may have started: only the host's send record for
    /// this request id settles it. `submitted` needs the record of the written
    /// frame; `failed` needs the record sealed unsent or a refusal the host
    /// recorded. Everything else stays unknown and nothing is requested again.
    private func settleOutstanding(
        _ demand: HolyCoordWakeDemand, member: HolyCoordWakeSessionFacts?, _ context: Context,
        status: inout HolyCoordWakeSessionStatus
    ) async {
        let dispatching = demand.notification.state == "dispatching"
        status.phase = .uncertain
        status.reason = demand.notification.unknown?.detail ?? "the transport outcome is unknown"
        guard let request = demand.notification.request, let demandID = demand.demandId else { return }
        let mine = request.consumer == context.consumer
        let label = request.consumerLabel ?? request.consumer ?? "another consumer"
        if dispatching {
            status.reason = mine
                ? "dispatch started at \(request.dispatch?.at ?? "?"); what the transport did is not recorded yet"
                : "\(label) entered dispatch at \(request.dispatch?.at ?? "?"); its outcome is not recorded yet"
        }
        // A live holder records its own outcome. Nobody speaks for it.
        guard mine || request.consumerPresence != "active", !inFlightDemandIDs.contains(demandID) else { return }
        let saved = try? journal.load(requestID: request.id)
        // Holy speaks only for requests it made (its journal has them, under
        // this identity or an earlier one) and for workers on its own roster.
        guard mine || saved != nil || member != nil else { return }
        var entry = saved ?? HolyCoordWakeJournalEntry(
            requestID: request.id, demandID: demandID, dropID: demand.drop.id, boardRoot: context.board.root, route: context.board.route,
            sessionID: member?.sessionID, consumer: request.consumer, step: .reserved, updatedAt: now())
        if let replay = Self.savedResult(entry) {
            // The transport returned and Holy saved its result; Coord never heard it.
            await record(replay, demand: demand, board: context.board, requestID: request.id, entry: &entry, status: &status)
            return
        }
        let result = await transport.receipt(requestID: request.id, route: context.board.route, sendStore: entry.sendStore)
        switch result {
        case .submitted, .notSent:
            await record(result, demand: demand, board: context.board, requestID: request.id, entry: &entry, status: &status)
        case let .unknown(evidence):
            let journalState = saved.map { "send journal at \($0.step.rawValue)" } ?? "no send journal entry for \(request.id)"
            let detail = "\(journalState); \(evidence)"
            if dispatching {
                // Say so in the ledger instead of leaving a dispatch mark with no outcome.
                await record(.unknown(evidence: detail), demand: demand, board: context.board, requestID: request.id,
                             entry: &entry, status: &status)
            } else {
                status.reason = detail
            }
        }
    }
}

extension HolyCoordWakeContract {
    /// coord-wake/1's own fixed instruction, used only if a listing omits it.
    static let fallbackInstruction = "The ledger has entries concerning you; run `agent-do coord interrupts` and `agent-do coord drops --for-me`."
}
