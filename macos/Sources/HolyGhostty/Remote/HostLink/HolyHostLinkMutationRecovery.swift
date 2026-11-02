import Foundation

/// Stored in the existing app_state recovery database, before any wire send.
/// Claimant credentials are intentionally not part of the durable arguments.
struct HolyHostLinkMutationIntent: Codable, Sendable, Equatable {
    enum State: String, Codable, Sendable { case prepared, dispatched, completed, rejected, unknown }
    let id: UUID
    let order: UInt64
    let route: String
    let kind: HolyHostLinkOperation.Kind
    let arguments: [String: String]
    var state: State
    var result: [String: String]?
    var failure: String?
    var body: Data?
}

/// Persistence is injected so the same recovery path runs against isolated
/// storage in tests. The app adapter uses app_state, with no schema migration.
actor HolyHostLinkMutationRecovery {
    typealias Load = @Sendable (String) throws -> HolyHostLinkMutationIntent?
    typealias Save = @Sendable (String, HolyHostLinkMutationIntent) throws -> Void
    typealias Dispatch = @Sendable (HolyHostLinkMutationIntent, Int) async throws -> HolyHostLinkOperationResult
    typealias Reconcile = @Sendable (HolyHostLinkMutationIntent, Int) async throws -> HolyHostLinkOperationResult?

    private let load: Load
    private let save: Save
    private var active = Set<String>()
    private var lastOrder: UInt64 = 0
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
        let expiry: Task<Void, Never>
    }
    private var busyRoutes = Set<String>()
    private var waiting: [String: [Waiter]] = [:]

    init(load: @escaping Load, save: @escaping Save) {
        self.load = load
        self.save = save
    }

    func perform(key: String, route: String, operation: HolyHostLinkOperation,
                 dispatch: @escaping Dispatch, reconcile: @escaping Reconcile) async throws -> HolyHostLinkOperationResult {
        let deadline = ProcessInfo.processInfo.systemUptime + Double(operation.budgetMilliseconds) / 1000
        try await acquire(route: route, budgetMilliseconds: operation.budgetMilliseconds)
        defer { release(route: route) }
        try Task.checkCancellation()
        let remaining = Int((deadline - ProcessInfo.processInfo.systemUptime) * 1000)
        guard remaining > 0 else { throw HolyHostLinkFailure(code: "deadline_before_start", stage: "admission") }
        var bounded = operation
        bounded.budgetMilliseconds = remaining
        return try await performOwned(key: key, route: route, operation: bounded, dispatch: dispatch, reconcile: reconcile)
    }

    /// Retain FIFO caller work instead of rejecting the ninth row. Only one
    /// mutation dispatches per route. Caller deadlines include queue wait;
    /// canceled/expired waiters are removed promptly and can never dispatch.
    private func acquire(route: String, budgetMilliseconds: Int) async throws {
        try Task.checkCancellation()
        guard budgetMilliseconds > 0 else { throw HolyHostLinkFailure(code: "deadline_before_start", stage: "admission") }
        if busyRoutes.insert(route).inserted { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                let expiry = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(budgetMilliseconds)) } catch { return }
                    await self?.removeWaiter(id, route: route,
                        error: HolyHostLinkFailure(code: "deadline_before_start", stage: "admission"))
                }
                waiting[route, default: []].append(.init(id: id, continuation: continuation, expiry: expiry))
            }
        } onCancel: {
            Task { await self.removeWaiter(id, route: route, error: CancellationError()) }
        }
    }

    private func removeWaiter(_ id: UUID, route: String, error: any Error) {
        guard let index = waiting[route]?.firstIndex(where: { $0.id == id }),
              let waiter = waiting[route]?.remove(at: index) else { return }
        if waiting[route]?.isEmpty == true { waiting[route] = nil }
        waiter.expiry.cancel()
        waiter.continuation.resume(throwing: error)
    }

    private func release(route: String) {
        if var queue = waiting[route], !queue.isEmpty {
            let next = queue.removeFirst()
            waiting[route] = queue.isEmpty ? nil : queue
            next.expiry.cancel()
            next.continuation.resume()
        } else { busyRoutes.remove(route) }
    }

    private func performOwned(key: String, route: String, operation: HolyHostLinkOperation,
                              dispatch: Dispatch, reconcile: Reconcile) async throws -> HolyHostLinkOperationResult {
        guard active.insert(key).inserted else { throw HolyHostLinkFailure(code: "mutation_in_progress", stage: "admission") }
        defer { active.remove(key) }
        let deadline = ProcessInfo.processInfo.systemUptime + Double(operation.budgetMilliseconds) / 1000
        func remainingBudget() throws -> Int {
            let remaining = Int((deadline - ProcessInfo.processInfo.systemUptime) * 1000)
            guard remaining > 0 else { throw HolyHostLinkFailure(code: "deadline_before_start", stage: "admission") }
            return remaining
        }
        var intent = try load(key)
        if var prior = intent, prior.state == .dispatched || prior.state == .unknown {
            guard let result = try await reconcile(prior, remainingBudget()) else {
                throw HolyHostLinkFailure(code: "outcome_unknown", stage: "reconciliation", evidence: prior.id.uuidString)
            }
            prior.state = result.values["status"] == "not_applied" ? .rejected : .completed
            prior.result = result.values
            prior.failure = nil
            try save(key, prior)
            intent = prior
        }
        let arguments = operation.arguments.filter { $0.key != "claimant_token" }
        if let prior = intent, prior.route == route, prior.kind == operation.kind, prior.arguments == arguments, prior.body == operation.body,
           prior.state == .completed, let result = prior.result {
            // Reconciliation just proved this intent, or its prior reply was
            // durably saved. Do not turn a caller retry into another mutation.
            return .init(values: result)
        }
        if let prior = intent, prior.kind == .sessionCreate, prior.state == .completed {
            // A changed launch payload is not a second create authorization.
            // The original receipt remains available for exact reconciliation.
            throw HolyHostLinkFailure(code: "creation_intent_changed", stage: "precondition", evidence: prior.id.uuidString)
        }
        if let prior = intent, prior.state == .prepared,
           prior.route != route || prior.kind != operation.kind || prior.arguments != arguments || prior.body != operation.body {
            throw HolyHostLinkFailure(code: "conflicting_pending_intent", stage: "admission")
        }
        if intent?.state != .prepared {
            let now = UInt64(Date().timeIntervalSince1970 * 1_000_000)
            lastOrder = max(lastOrder, max(intent?.order ?? 0, now)) + 1
            intent = .init(id: UUID(), order: lastOrder, route: route, kind: operation.kind,
                           arguments: arguments, state: .prepared, body: operation.body)
            try save(key, intent!)
        }
        var dispatched = intent!
        dispatched.state = .dispatched
        try save(key, dispatched)
        do {
            let result = try await dispatch(dispatched, remainingBudget())
            dispatched.state = .completed
            dispatched.result = result.values
            try save(key, dispatched)
            return result
        } catch {
            let failure = error as? HolyHostLinkFailure
            dispatched.state = failure?.stage == "admission" || failure?.stage == "precondition" ? .rejected : .unknown
            dispatched.failure = failure?.code ?? "outcome_unknown"
            // A failed completion write leaves the already durable dispatched
            // state unresolved. Never hide this by returning a successful value.
            try save(key, dispatched)
            throw error
        }
    }
}
