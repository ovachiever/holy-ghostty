import Foundation

/// Shared demand and serialization for every consumer of an SSH route. A
/// monitor may join Hosts during an in-flight read; it waits for that read,
/// then adds missing scopes/journal work on the same owned connection.
actor HolyHostLinkRegistry {
    typealias Launch = @Sendable (String) throws -> HolyHostLinkLaunch
    private struct Demand {
        let scopes: [String]
        let journalTimeoutMilliseconds: Int?
        var observer: HolyHostLink.Observer?
    }
    private struct Flight {
        let id: UUID
        let scopes: Set<String>
        let journal: Bool
        let task: Task<HolyHostLinkSnapshot, any Error>
    }
    private struct Entry {
        let token = UUID()
        let link: HolyHostLink
        var demand: [String: Demand] = [:]
        var flight: Flight?
        var lastReadUptime: TimeInterval?
        var proofs: [String: Proof] = [:]
        var enrichment: OperationFlight?
        var interactive: OperationFlight?
        var mutation: OperationFlight?
        var viewer: OperationFlight?
    }
    private struct OperationFlight {
        let id: UUID
        let operation: HolyHostLinkOperation
        let task: Task<HolyHostLinkOperationResult, any Error>
    }
    private struct Proof {
        let evidenceRevision: UUID
        let currentRevision: UUID
        let agrees: Bool
    }
    private let launch: Launch
    private let policy: HolyHostLinkPolicy
    struct ViewerQuery {
        let key = UUID().uuidString
        let identity: HolyHostLinkSessionIdentity
        let viewer: UUID
        let continuation: CheckedContinuation<[String: String], any Error>
    }
    var viewerQueries: [String: [ViewerQuery]] = [:]
    var viewerReaders: Set<String> = []
    private var entries: [String: Entry] = [:]
    private var retirements: [String: Task<HolyHostLinkProcessMetrics, Never>] = [:]

    init(policy: HolyHostLinkPolicy = .production, launch: @escaping Launch = { try .ssh(destination: $0) }) {
        self.launch = launch
        self.policy = policy
    }

    func read(route: String, owner: String, scopes: [String], budgetMilliseconds: Int,
              journalTimeoutMilliseconds: Int? = nil, minimumInterval: TimeInterval = 0,
              retryBlocked: Bool = false, observer: HolyHostLink.Observer? = nil) async throws -> HolyHostLinkObservation {
        try await withTaskCancellationHandler {
            try await readOwned(route: route, owner: owner,
                demand: .init(scopes: scopes, journalTimeoutMilliseconds: journalTimeoutMilliseconds, observer: observer),
                budgetMilliseconds: budgetMilliseconds, minimumInterval: minimumInterval, retryBlocked: retryBlocked)
        } onCancel: {
            Task { await self.release(owner: owner) }
        }
    }

    private func readOwned(route: String, owner: String, demand: Demand, budgetMilliseconds: Int,
                           minimumInterval: TimeInterval, retryBlocked: Bool) async throws -> HolyHostLinkObservation {
        let scopes = demand.scopes
        let journalTimeoutMilliseconds = demand.journalTimeoutMilliseconds
        if let retiring = retirements[route] { _ = await retiring.value }
        try Task.checkCancellation()
        if entries[route] == nil { entries[route] = Entry(link: HolyHostLink(launch: try launch(route), policy: policy)) }
        guard var entry = entries[route] else { throw retired() }
        entry.demand[owner] = demand
        entries[route] = entry
        let token = entry.token
        if retryBlocked, case .blocked = await entry.link.observation().state { await entry.link.invalidate() }
        while true {
            try Task.checkCancellation()
            guard var current = entries[route], current.token == token, current.demand[owner] != nil else { throw retired() }
            let wanted = Set(current.demand.values.flatMap(\.scopes))
            let timeout = current.demand.values.compactMap(\.journalTimeoutMilliseconds).first
            if current.flight == nil {
                let observation = await current.link.observation()
                guard let resumed = entries[route], resumed.token == token else { throw retired() }
                current = resumed
                // Do not overwrite a flight started during the observation await.
                if current.flight != nil { continue }
                if minimumInterval > 0, let last = current.lastReadUptime,
                   ProcessInfo.processInfo.systemUptime - last < minimumInterval,
                   observation.state == .ready, let snapshot = observation.snapshot,
                   wanted.isSubset(of: Set(snapshot.coverage.keys)),
                   timeout == nil || observation.journal != nil {
                    return observation
                }
                let flightID = UUID()
                let link = current.link
                let task = Task {
                    try await link.inventory(scopes: wanted.sorted(), budgetMilliseconds: budgetMilliseconds,
                                             journalTimeoutMilliseconds: timeout) { observation in
                        await self.publish(observation, route: route, token: token)
                    }
                }
                current.flight = .init(id: flightID, scopes: wanted, journal: timeout != nil, task: task)
                // Preserve demand registered by a different consumer across await.
                current.demand = entries[route]?.demand ?? [:]
                entries[route] = current
            }
            guard let flight = entries[route]?.flight else { continue }
            do {
                _ = try await flight.task.value
                guard var completed = entries[route], completed.token == token else { throw retired() }
                if completed.flight?.id == flight.id {
                    completed.flight = nil
                    completed.lastReadUptime = ProcessInfo.processInfo.systemUptime
                    entries[route] = completed
                }
                if Set(scopes).isSubset(of: flight.scopes), journalTimeoutMilliseconds == nil || flight.journal {
                    try Task.checkCancellation()
                    return await completed.link.observation()
                }
            } catch {
                if entries[route]?.token == token, entries[route]?.flight?.id == flight.id { entries[route]?.flight = nil }
                throw error
            }
        }
    }

    func release(owner: String) async {
        for route in Array(entries.keys) {
            guard var entry = entries[route], entry.demand.removeValue(forKey: owner) != nil else { continue }
            let scopes = Set(entry.demand.values.flatMap(\.scopes))
            entry.proofs = entry.proofs.filter { scopes.contains($0.key) }
            entries[route] = entry
            if entry.demand.isEmpty { _ = await remove(route: route) }
        }
    }

    func stopObserving(owner: String) {
        for route in entries.keys { entries[route]?.demand[owner]?.observer = nil }
    }

    /// Coalesce identical enrichment and serialize different reads. Inventory
    /// uses its reserved path while enrichment waits or a tool is stalled.
    func perform(route: String, operation: HolyHostLinkOperation) async throws -> HolyHostLinkOperationResult {
        let owner = "operation:" + UUID().uuidString
        do {
            let result = try await performOwned(route: route, owner: owner, operation: operation)
            await release(owner: owner)
            return result
        } catch {
            await release(owner: owner)
            throw error
        }
    }

    private func performOwned(route: String, owner: String, operation: HolyHostLinkOperation) async throws -> HolyHostLinkOperationResult {
        let deadline = ProcessInfo.processInfo.systemUptime + Double(operation.budgetMilliseconds) / 1000
        // Hold demand before the first suspension. An inventory owner releasing
        // its view must not retire a connection underneath an active operation.
        if entries[route] != nil {
            entries[route]?.demand[owner] = .init(scopes: [], journalTimeoutMilliseconds: nil)
        }
        let observation = await entries[route]?.link.observation()
        if observation?.state != .ready && observation?.state != .synchronizing {
            _ = try await read(route: route, owner: owner, scopes: ["default", "holy"],
                               budgetMilliseconds: operation.budgetMilliseconds, minimumInterval: 1)
        }
        guard let token = entries[route]?.token else { throw retired() }
        while true {
            try Task.checkCancellation()
            guard let entry = entries[route], entry.token == token else { throw retired() }
            let existingFlight: OperationFlight?
            if operation.isViewerRead {
                existingFlight = entry.viewer
            } else if operation.isInteractiveRead {
                existingFlight = entry.interactive
            } else if operation.isMutation {
                existingFlight = entry.mutation
            } else {
                existingFlight = entry.enrichment
            }
            if let flight = existingFlight {
                if !operation.isMutation, flight.operation == operation { return try await flight.task.value }
                _ = try? await flight.task.value
                clearOperation(route: route, token: token, id: flight.id, operation: operation)
                continue
            }
            let remaining = Int((deadline - ProcessInfo.processInfo.systemUptime) * 1000)
            guard remaining > 0 else { throw HolyHostLinkFailure(code: "deadline_before_start", stage: "admission") }
            var dispatched = operation
            dispatched.budgetMilliseconds = remaining
            let id = UUID()
            let task = Task { try await entry.link.perform(dispatched) }
            let flight = OperationFlight(id: id, operation: operation, task: task)
            if operation.isViewerRead {
                entries[route]?.viewer = flight
            } else if operation.isInteractiveRead {
                entries[route]?.interactive = flight
            } else if operation.isMutation {
                entries[route]?.mutation = flight
            } else {
                entries[route]?.enrichment = flight
            }
            do {
                let result = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: { task.cancel() }
                clearOperation(route: route, token: token, id: id, operation: operation)
                return result
            } catch {
                clearOperation(route: route, token: token, id: id, operation: operation)
                throw error
            }
        }
    }

    private func clearOperation(route: String, token: UUID, id: UUID, operation: HolyHostLinkOperation) {
        guard entries[route]?.token == token else { return }
        if operation.isViewerRead, entries[route]?.viewer?.id == id { entries[route]?.viewer = nil }
        else if operation.isInteractiveRead, entries[route]?.interactive?.id == id { entries[route]?.interactive = nil }
        else if operation.isMutation, entries[route]?.mutation?.id == id { entries[route]?.mutation = nil }
        else if !operation.isMutation && !operation.isViewerRead && !operation.isInteractiveRead,
                entries[route]?.enrichment?.id == id { entries[route]?.enrichment = nil }
    }

    @discardableResult
    func remove(route: String) async -> HolyHostLinkProcessMetrics? {
        if let retiring = retirements[route] { return await retiring.value }
        guard let entry = entries.removeValue(forKey: route) else { return nil }
        entry.flight?.task.cancel()
        entry.enrichment?.task.cancel()
        entry.interactive?.task.cancel()
        entry.viewer?.task.cancel()
        entry.mutation?.task.cancel()
        let task = Task { await entry.link.stop(); return await entry.link.metrics() }
        retirements[route] = task
        let metrics = await task.value
        retirements[route] = nil
        return metrics
    }

    func invalidateAll() async {
        for entry in entries.values { await entry.link.invalidate() }
    }

    func metrics(route: String) async -> HolyHostLinkProcessMetrics? { await entries[route]?.link.metrics() }

    func isCurrent(_ evidence: HolyHostLinkEvidence, scope: String) async -> Bool {
        await isCurrent(evidence, scopes: [scope])
    }

    func isCurrent(_ evidence: HolyHostLinkEvidence, scopes: [String]) async -> Bool {
        guard let entry = entries[evidence.route] else { return false }
        // A poll already in flight is not a lost connection. Let its atomic
        // snapshot settle before deciding whether this sweep still agrees.
        if let flight = entry.flight {
            do { _ = try await flight.task.value } catch { return false }
        }
        let observation = await entry.link.observation()
        guard entries[evidence.route]?.token == entry.token, observation.state == .ready else { return false }
        for scope in scopes {
            if let old = evidence.revision, let current = observation.revision {
                if let proof = entries[evidence.route]?.proofs[scope],
                   proof.evidenceRevision == old, proof.currentRevision == current {
                    if !proof.agrees { return false }
                    continue
                }
                let agrees = evidence.remainsCurrent(in: observation, scope: scope)
                entries[evidence.route]?.proofs[scope] = .init(evidenceRevision: old, currentRevision: current, agrees: agrees)
                if !agrees { return false }
            } else if !evidence.remainsCurrent(in: observation, scope: scope) { return false }
        }
        return true
    }

    private func publish(_ observation: HolyHostLinkObservation, route: String, token: UUID) async {
        guard let entry = entries[route], entry.token == token else { return }
        for observer in entry.demand.values.compactMap(\.observer) { await observer(observation) }
    }

    private func retired() -> HolyHostLinkFailure { .init(code: "route_retired", stage: "route") }
}
