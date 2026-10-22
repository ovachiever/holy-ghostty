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
    }
    private let launch: Launch
    private let policy: HolyHostLinkPolicy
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
                guard entries[route]?.token == token else { throw retired() }
                // Do not overwrite a flight started during the observation await.
                if entries[route]?.flight != nil { continue }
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
            entries[route] = entry
            if entry.demand.isEmpty { _ = await remove(route: route) }
        }
    }

    @discardableResult
    func remove(route: String) async -> HolyHostLinkProcessMetrics? {
        if let retiring = retirements[route] { return await retiring.value }
        guard let entry = entries.removeValue(forKey: route) else { return nil }
        entry.flight?.task.cancel()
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

    private func publish(_ observation: HolyHostLinkObservation, route: String, token: UUID) async {
        guard let entry = entries[route], entry.token == token else { return }
        for observer in entry.demand.values.compactMap(\.observer) { await observer(observation) }
    }

    private func retired() -> HolyHostLinkFailure { .init(code: "route_retired", stage: "route") }
}
