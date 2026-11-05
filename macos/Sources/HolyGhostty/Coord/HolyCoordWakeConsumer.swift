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
    var deliveredToAgent: Bool?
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
@MainActor
final class HolyCoordWakeConsumer: ObservableObject {
    @Published private(set) var statusBySessionID: [UUID: HolyCoordWakeSessionStatus] = [:]
    @Published private(set) var boardIssues: [String: String] = [:]
    @Published private(set) var lastPollAt: Date?

    /// Repeated failed deliveries stop at Holy's existing delivery retry ceiling.
    static var maximumFailedAttempts: Int { HolyTmuxSessionMetadataDeliveryState.maximumRetryAttempts }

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

    func start() {
        guard pollTask == nil else { return }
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
                if !declaredRoles.contains(board) {
                    try await ledger.declareReadOnlyRole(board: board)
                    declaredRoles.insert(board)
                }
                let listing = try await ledger.list(board: board)
                await process(listing, board: board, members: members, statuses: &statuses, observed: observed)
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

    /// One demand, the roster session it addresses and the board it came from.
    private struct Scope {
        let demand: HolyCoordWakeDemand
        let member: HolyCoordWakeSessionFacts
        let board: HolyCoordWakeBoard
        let instruction: String
        let hostNames: [String]
    }

    // MARK: - One board

    private func process(
        _ listing: HolyCoordWakeLedgerListing, board: HolyCoordWakeBoard, members: [HolyCoordWakeSessionFacts],
        statuses: inout [UUID: HolyCoordWakeSessionStatus], observed: Date
    ) async {
        let hostNames = board.isRemote ? [listing.hostName].compactMap { $0 } : deliveryHostNames
        let instruction = listing.list.instruction ?? HolyCoordWakeContract.fallbackInstruction
        for demand in listing.list.demands {
            guard let demandID = demand.demandId, !inFlightDemandIDs.contains(demandID),
                  let member = Self.resolve(demand, among: members) else { continue }
            var status = statuses[member.sessionID] ?? .init(phase: .nothingPending, boardLabel: board.label, observedAt: observed)
            Self.describe(demand, into: &status)
            let request = demand.notification.request
            let mine = request?.consumer == ledger.consumer
            let scope = Scope(demand: demand, member: member, board: board, instruction: instruction, hostNames: hostNames)
            switch demand.notification.state {
            case "wanted":
                await handleWanted(scope, status: &status)
            case "requested", "pending readiness":
                if mine {
                    await handleReservation(scope, status: &status)
                } else {
                    status.phase = .heldByOther
                    status.reason = "held by \(request?.consumerLabel ?? request?.consumer ?? "another consumer") since \(request?.requestedAt ?? "?")"
                }
            case "dispatching":
                if mine {
                    await settleDispatching(scope, status: &status)
                } else {
                    status.phase = .uncertain
                    status.reason = "\(request?.consumerLabel ?? "another consumer") entered dispatch at \(request?.dispatch?.at ?? "?"); its outcome is not recorded yet"
                }
            case "submitted":
                status.phase = .submitted
                status.reason = "awaiting the worker's own acknowledgment"
                status.lastReceipt = "submitted \(request?.outcome?.at ?? "") by \(request?.consumerLabel ?? request?.consumer ?? "?")"
                if let requestID = request?.id, let entry = try? journal.load(requestID: requestID) {
                    status.deliveredToAgent = entry.deliveredToAgent
                }
            case "unknown":
                await settleUnknown(scope, mine: mine, status: &status)
            default:
                status.phase = .pending
                status.reason = "notification state \(demand.notification.state)"
            }
            statuses[member.sessionID] = status
        }
        for demand in listing.list.held {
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
        for demand in listing.list.demands {
            Self.recordOwnership(of: demand, members: members, statuses: &statuses)
        }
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
        let (demand, member, board) = (scope.demand, scope.member, scope.board)
        let readiness = HolyCoordWakeReadinessPolicy.evaluate(member.evidence, recipient: demand.recipientHarness,
                                                              deliveryHostNames: scope.hostNames, now: now())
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
            guard let requestID = receipt.request?.id, let demandID = demand.demandId else {
                status.phase = .pending
                status.reason = "coord returned no request id"
                return
            }
            status.requestID = requestID
            var entry = HolyCoordWakeJournalEntry(requestID: requestID, demandID: demandID, dropID: demand.drop.id,
                                                  boardRoot: board.root, route: board.route, sessionID: member.sessionID,
                                                  step: .reserved, updatedAt: now())
            try? journal.save(entry)
            switch readiness {
            case let .waiting(reason):
                await recordWaiting(reason, board: board, dropID: demand.drop.id, requestID: requestID, status: &status)
            case let .ready(evidence):
                await dispatch(scope, requestID: requestID, evidence: evidence, entry: &entry, status: &status)
            case .undeliverable:
                break
            }
        }
    }

    private func handleReservation(_ scope: Scope, status: inout HolyCoordWakeSessionStatus) async {
        let (demand, member, board) = (scope.demand, scope.member, scope.board)
        guard let requestID = demand.notification.request?.id, let demandID = demand.demandId else { return }
        let readiness = HolyCoordWakeReadinessPolicy.evaluate(member.evidence, recipient: demand.recipientHarness,
                                                              deliveryHostNames: scope.hostNames, now: now())
        switch readiness {
        case let .waiting(reason):
            await recordWaiting(reason, board: board, dropID: demand.drop.id, requestID: requestID, status: &status)
        case let .undeliverable(reason):
            _ = try? await ledger.outcome(board: board, dropID: demand.drop.id, requestID: requestID, outcome: .released,
                                          evidence: "reservation released: \(reason)")
            status.phase = .pending
            status.reason = reason
        case let .ready(evidence):
            var entry = (try? journal.load(requestID: requestID)) ?? HolyCoordWakeJournalEntry(
                requestID: requestID, demandID: demandID, dropID: demand.drop.id, boardRoot: board.root,
                route: board.route, sessionID: member.sessionID, step: .reserved, updatedAt: now())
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

    static func deliveryTarget(
        _ demand: HolyCoordWakeDemand, member: HolyCoordWakeSessionFacts, requestID: String, instruction: String
    ) -> HolyCoordWakeDeliveryTarget? {
        guard let harness = demand.recipientHarness, let pid = harness.pid, let pidStart = harness.pidStart,
              let pane = harness.pane ?? (member.evidence.paneIDs.count == 1 ? member.evidence.paneIDs.first : nil) else {
            return nil
        }
        return .init(sessionID: member.sessionID, launchSpec: member.launchSpec, pane: pane, runtime: member.evidence.runtime,
                     expectedPID: pid, expectedPIDStart: pidStart,
                     expectedSession: harness.session ?? member.evidence.harnessSessionID ?? "",
                     instruction: instruction, requestID: requestID)
    }

    private func dispatch(
        _ scope: Scope, requestID: String, evidence: String,
        entry: inout HolyCoordWakeJournalEntry, status: inout HolyCoordWakeSessionStatus
    ) async {
        let (demand, member, board) = (scope.demand, scope.member, scope.board)
        guard let demandID = demand.demandId else { return }
        guard let target = Self.deliveryTarget(demand, member: member, requestID: requestID, instruction: scope.instruction) else {
            status.phase = .pending
            status.reason = "coord recorded no process anchor or pane for the worker"
            return
        }
        inFlightDemandIDs.insert(demandID)
        defer { inFlightDemandIDs.remove(demandID) }
        let dispatchEvidence = "\(evidence); request \(requestID)"
        let reply: HolyCoordWakeReply
        do {
            reply = try await ledger.dispatching(board: board, dropID: demand.drop.id, requestID: requestID, evidence: dispatchEvidence)
        } catch {
            status.phase = .pending
            status.reason = "dispatch mark not recorded: \((error as? LocalizedError)?.errorDescription ?? String(describing: error))"
            return
        }
        if case let .refusal(refusal) = reply {
            status.phase = refusal.isDoNotSend ? .pending : .uncertain
            status.reason = refusal.error
            entry.step = .receiptRecorded
            entry.outcome = "not sent"
            entry.evidence = "dispatch refused: \(refusal.error)"
            entry.updatedAt = now()
            try? journal.save(entry)
            return
        }
        entry.step = .dispatchRecorded
        entry.updatedAt = now()
        do {
            try journal.save(entry)
        } catch {
            // Obligation 1: never send for a request the journal does not show as dispatch recorded.
            let failure = "send journal write failed before the transport was touched: \(error)"
            _ = try? await ledger.outcome(board: board, dropID: demand.drop.id, requestID: requestID, outcome: .failed, evidence: failure)
            status.phase = .pending
            status.reason = failure
            return
        }
        status.phase = .dispatching
        status.reason = nil
        let result = await transport.deliver(target)
        entry.step = .sent
        entry.updatedAt = now()
        try? journal.save(entry)
        await record(result, demand: demand, board: board, requestID: requestID, entry: &entry, status: &status)
    }

    private func record(
        _ result: HolyCoordWakeDeliveryResult, demand: HolyCoordWakeDemand, board: HolyCoordWakeBoard, requestID: String,
        entry: inout HolyCoordWakeJournalEntry, status: inout HolyCoordWakeSessionStatus
    ) async {
        let outcome: HolyCoordWakeOutcome
        let evidence: String
        switch result {
        case let .submitted(detail, sentAt, delivered):
            outcome = .submitted
            evidence = detail
            entry.sentAtMilliseconds = sentAt
            entry.deliveredToAgent = delivered
            status.phase = .submitted
            status.reason = "awaiting the worker's own acknowledgment"
            status.deliveredToAgent = delivered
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
        entry.outcome = outcome.rawValue
        entry.evidence = evidence
        let recorded = try? await ledger.outcome(board: board, dropID: demand.drop.id, requestID: requestID, outcome: outcome, evidence: evidence)
        if case .receipt = recorded {
            entry.step = .receiptRecorded
        }
        entry.updatedAt = now()
        try? journal.save(entry)
        status.lastReceipt = "\(outcome.rawValue) \(ISO8601DateFormatter().string(from: now())): \(evidence)"
    }

    // MARK: - Recovery

    /// A dispatch mark of this consumer with no outcome: settle it from the
    /// journal and the transport, never from the absence of a receipt.
    private func settleDispatching(_ scope: Scope, status: inout HolyCoordWakeSessionStatus) async {
        let (demand, member, board, instruction) = (scope.demand, scope.member, scope.board, scope.instruction)
        guard let requestID = demand.notification.request?.id, let demandID = demand.demandId else { return }
        var entry = (try? journal.load(requestID: requestID)) ?? HolyCoordWakeJournalEntry(
            requestID: requestID, demandID: demandID, dropID: demand.drop.id, boardRoot: board.root, route: board.route,
            sessionID: member.sessionID, step: .reserved, updatedAt: now())
        let journaled = (try? journal.load(requestID: requestID)) != nil
        switch (journaled, entry.step) {
        case (false, _):
            await record(.unknown(evidence: "no send journal entry for \(requestID); a missing receipt proves nothing"),
                         demand: demand, board: board, requestID: requestID, entry: &entry, status: &status)
        case (true, .reserved), (true, .dispatchRecorded):
            await record(.notSent(reason: "send journal: dispatch recorded, transport never called"),
                         demand: demand, board: board, requestID: requestID, entry: &entry, status: &status)
        case (true, .sent), (true, .receiptRecorded):
            if let outcome = entry.outcome.flatMap(HolyCoordWakeOutcome.init(rawValue:)), outcome != .released {
                let result: HolyCoordWakeDeliveryResult = switch outcome {
                case .submitted: .submitted(evidence: entry.evidence ?? "journal", sentAtMilliseconds: entry.sentAtMilliseconds,
                                            deliveredToAgent: entry.deliveredToAgent ?? false)
                case .failed: .notSent(reason: entry.evidence ?? "journal")
                case .unknown, .released: .unknown(evidence: entry.evidence ?? "journal")
                }
                await record(result, demand: demand, board: board, requestID: requestID, entry: &entry, status: &status)
                return
            }
            guard let target = Self.deliveryTarget(demand, member: member, requestID: requestID, instruction: instruction) else {
                await record(.unknown(evidence: "sent per journal; the worker's process anchor is gone so nothing can re-check it"),
                             demand: demand, board: board, requestID: requestID, entry: &entry, status: &status)
                return
            }
            let result = await transport.reconcile(target, sentAtMilliseconds: entry.sentAtMilliseconds)
            switch result {
            case .submitted:
                await record(result, demand: demand, board: board, requestID: requestID, entry: &entry, status: &status)
            case let .notSent(reason):
                await record(.unknown(evidence: "sent per journal; reconciliation could not re-check the worker: \(reason)"),
                             demand: demand, board: board, requestID: requestID, entry: &entry, status: &status)
            case .unknown:
                await record(result, demand: demand, board: board, requestID: requestID, entry: &entry, status: &status)
            }
        }
    }

    /// An unknown outcome holds the demand until transport evidence settles it.
    private func settleUnknown(_ scope: Scope, mine: Bool, status: inout HolyCoordWakeSessionStatus) async {
        let (demand, member, board, instruction) = (scope.demand, scope.member, scope.board, scope.instruction)
        status.phase = .uncertain
        status.reason = demand.notification.unknown?.detail ?? "the transport outcome is unknown"
        guard let request = demand.notification.request else { return }
        let holderGone = request.consumerPresence != "active"
        guard mine || holderGone, let target = Self.deliveryTarget(demand, member: member, requestID: request.id, instruction: instruction) else { return }
        let entry = try? journal.load(requestID: request.id)
        let result = await transport.reconcile(target, sentAtMilliseconds: entry?.sentAtMilliseconds)
        guard case let .submitted(evidence, _, delivered) = result else { return }
        let reply = try? await ledger.outcome(board: board, dropID: demand.drop.id, requestID: request.id, outcome: .submitted,
                                              evidence: "established by reconciliation: \(evidence)")
        if case .receipt = reply {
            status.phase = .submitted
            status.reason = "awaiting the worker's own acknowledgment"
            status.deliveredToAgent = delivered
            status.lastReceipt = "submitted (reconciled) \(ISO8601DateFormatter().string(from: now()))"
            if var saved = entry {
                saved.outcome = HolyCoordWakeOutcome.submitted.rawValue
                saved.evidence = evidence
                saved.deliveredToAgent = delivered
                saved.step = .receiptRecorded
                saved.updatedAt = now()
                try? journal.save(saved)
            }
        }
    }
}

extension HolyCoordWakeContract {
    /// coord-wake/1's own fixed instruction, used only if a listing omits it.
    static let fallbackInstruction = "The ledger has entries concerning you; run `agent-do coord interrupts` and `agent-do coord drops --for-me`."
}
