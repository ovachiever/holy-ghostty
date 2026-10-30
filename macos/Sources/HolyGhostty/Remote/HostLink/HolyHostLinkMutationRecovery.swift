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
    private var tails: [String: (UUID, Task<HolyHostLinkOperationResult, any Error>)] = [:]
    private var queued: [String: Int] = [:]

    init(load: @escaping Load, save: @escaping Save) {
        self.load = load
        self.save = save
    }

    func perform(key: String, route: String, operation: HolyHostLinkOperation,
                 dispatch: @escaping Dispatch, reconcile: @escaping Reconcile) async throws -> HolyHostLinkOperationResult {
        // Preserve the old control lane's eight outstanding operations while
        // the helper's mutation lane serializes dispatch. This is admission,
        // never a limit on retained sessions or a reason to drop a batch row.
        guard queued[route, default: 0] < 8 else { throw HolyHostLinkFailure(code: "overloaded", stage: "admission") }
        queued[route, default: 0] += 1
        let previous = tails[route]?.1
        let id = UUID()
        let deadline = ProcessInfo.processInfo.systemUptime + Double(operation.budgetMilliseconds) / 1000
        let task = Task {
            if let previous { _ = try? await previous.value }
            try Task.checkCancellation()
            let remaining = Int((deadline - ProcessInfo.processInfo.systemUptime) * 1000)
            guard remaining > 0 else { throw HolyHostLinkFailure(code: "deadline_before_start", stage: "admission") }
            var bounded = operation
            bounded.budgetMilliseconds = remaining
            return try await self.performOwned(key: key, route: route, operation: bounded, dispatch: dispatch, reconcile: reconcile)
        }
        tails[route] = (id, task)
        defer {
            queued[route, default: 1] -= 1
            if queued[route] == 0 { queued[route] = nil }
            if tails[route]?.0 == id { tails[route] = nil }
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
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
