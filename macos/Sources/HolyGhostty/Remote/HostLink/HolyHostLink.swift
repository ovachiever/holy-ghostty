import Foundation

enum HolyHostLinkState: Sendable, Equatable {
    case stopped, connecting, negotiating, synchronizing, ready
    case backoff(HolyHostLinkFailure)
    case blocked(HolyHostLinkFailure)
}

struct HolyHostLinkObservation: Sendable {
    let state: HolyHostLinkState
    let snapshot: HolyHostLinkSnapshot?
    let observedAt: Date?
    let isFresh: Bool
    var journal: HolyHostLinkJournalStatus?
    /// Local publication identity, never supplied by the remote peer.
    var revision: UUID?
}

/// The route's lifetime is demand; individual refreshes are not connections.
/// Removing/reconfiguring a route or shutting down its registry releases demand.
/// Hosts and monitoring share this owner. No pane-master API is reachable.
actor HolyHostLink {
    typealias Observer = @Sendable (HolyHostLinkObservation) async -> Void
    private let launch: HolyHostLinkLaunch
    private let policy: HolyHostLinkPolicy
    private var process: HolyHostLinkProcess?
    private var retirement: Task<HolyHostLinkProcessMetrics, Never>?
    private var generation: UInt64 = 0
    private var state = HolyHostLinkState.stopped
    private var snapshot: HolyHostLinkSnapshot?
    private var snapshotRevision: UUID?
    private var observedAt: Date?
    private var observer: Observer?
    private var waiters: [UUID: CheckedContinuation<HolyHostLinkSnapshot, any Error>] = [:]
    private var operation: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var enabled = true
    private var scopes: [String] = []
    private var budgetMilliseconds = 30_000
    private var failureCount = 0
    private var readyAt: TimeInterval?
    private var retiredMetrics = HolyHostLinkProcessMetrics()
    private var operationID = UUID()
    private var journalTimeoutMilliseconds: Int?
    private var journal: HolyHostLinkJournalStatus?

    init(launch: HolyHostLinkLaunch, policy: HolyHostLinkPolicy = .production) {
        self.launch = launch
        self.policy = policy
    }

    func inventory(scopes: [String], budgetMilliseconds: Int, journalTimeoutMilliseconds: Int? = nil,
                   observer: Observer? = nil) async throws -> HolyHostLinkSnapshot {
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                guard enabled else {
                    continuation.resume(throwing: HolyHostLinkFailure(code: "route_retired", stage: "route"))
                    return
                }
                if let observer { self.observer = observer }
                if case let .blocked(error) = state { continuation.resume(throwing: error); return }
                if operation != nil && (self.scopes != scopes || (journalTimeoutMilliseconds != nil && self.journalTimeoutMilliseconds == nil)) {
                    continuation.resume(throwing: HolyHostLinkFailure(code: "different_scope_busy", stage: "admission"))
                    return
                }
                waiters[waiterID] = continuation
                self.scopes = scopes
                self.budgetMilliseconds = budgetMilliseconds
                if let journalTimeoutMilliseconds { self.journalTimeoutMilliseconds = journalTimeoutMilliseconds }
                if operation == nil { startOperation() }
            }
        } onCancel: { Task { await self.cancel(waiterID) } }
    }

    /// Wake and route-generation invalidation revoke authority immediately.
    /// Only the foreground process created here is retired before resnapshot.
    func invalidate() async {
        guard enabled else { return }
        retry?.cancel()
        retry = nil
        operation?.cancel()
        operationID = UUID()
        operation = nil
        readyAt = nil
        journal = nil
        state = .synchronizing
        let retiring = process
        startRetirement()
        await publish()
        if let retiring { await retireProcess(expected: retiring) }
        if !scopes.isEmpty, state == .synchronizing { startOperation() }
    }

    func stop() async {
        enabled = false
        retry?.cancel()
        retry = nil
        operation?.cancel()
        operationID = UUID()
        operation = nil
        settle(.failure(HolyHostLinkFailure(code: "route_retired", stage: "route")))
        state = .stopped
        await publish()
        observer = nil
        await retireProcess()
    }

    func observation() -> HolyHostLinkObservation {
        .init(state: state, snapshot: snapshot, observedAt: observedAt,
              isFresh: state == .ready && snapshot?.coverage.values.allSatisfy(\.isComplete) == true,
              journal: journal, revision: snapshotRevision)
    }

    func metrics() async -> HolyHostLinkProcessMetrics {
        var result = retiredMetrics
        if let process { result.add(await process.metrics()) }
        return result
    }

    func perform(_ operation: HolyHostLinkOperation) async throws -> HolyHostLinkOperationResult {
        guard enabled, retirement == nil, let process, state == .ready || state == .synchronizing else {
            throw HolyHostLinkFailure(code: "not_ready", stage: "admission")
        }
        return try await process.perform(operation)
    }

    private func cancel(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
        if waiters.isEmpty { operation?.cancel() }
    }

    private func startOperation() {
        guard enabled, operation == nil else { return }
        retry?.cancel()
        retry = nil
        let id = UUID()
        operationID = id
        operation = Task {
            do {
                let value = try await self.collect(id: id)
                await self.finished(id, result: .success(value))
            } catch { await self.finished(id, result: .failure(error)) }
        }
    }

    private func startFreshProcess(id: UUID) async throws {
        generation += 1
        state = .connecting
        await publish()
        try checkOperation(id)
        let identity = try HolyHostLinkIdentity(connectionID: UUID().uuidString, generation: String(generation))
        let child = try HolyHostLinkProcess(launch: launch, identity: identity, policy: policy)
        process = child
        state = .negotiating
        await publish()
        try checkOperation(id)
        try await child.start(onJournal: { [weak self] status in
            Task { await self?.updateJournal(status, generation: identity.generation) }
        }, onLoss: { [weak self] error in
            Task { await self?.lost(error, generation: identity.generation) }
        })
    }

    private func collect(id: UUID) async throws -> HolyHostLinkSnapshot {
        if retirement != nil { await retireProcess() }
        try checkOperation(id)
        if process == nil {
            do {
                try await startFreshProcess(id: id)
            } catch let failure as HolyHostLinkFailure where failure.code == "helper_cache_miss" {
                if let cacheDestination = launch.cacheDestination {
                    HolyHostLinkRemoteHelperCache.invalidate(destination: cacheDestination)
                }
                generation += 1
                await retireProcess()
                try checkOperation(id)
                try await startFreshProcess(id: id)
            }
        }
        try checkOperation(id)
        guard let process else { throw HolyHostLinkFailure(code: "generation_retired", stage: "transport") }
        state = .synchronizing
        await publish()
        try checkOperation(id)
        return try await process.inventory(scopes: scopes, budgetMilliseconds: budgetMilliseconds,
                                           journalTimeoutMilliseconds: journalTimeoutMilliseconds)
    }

    private func checkOperation(_ id: UUID) throws {
        try Task.checkCancellation()
        guard enabled, id == operationID else { throw CancellationError() }
    }

    private func updateJournal(_ status: HolyHostLinkJournalStatus, generation: String) async {
        guard enabled, generation == String(self.generation), retirement == nil else { return }
        journal = status
        await publish()
    }

    private func finished(_ id: UUID, result: Result<HolyHostLinkSnapshot, any Error>) async {
        guard operationID == id, enabled else { return }
        operation = nil
        switch result {
        case let .success(value):
            snapshot = value
            snapshotRevision = UUID()
            observedAt = .now
            state = .ready
            if readyAt == nil { readyAt = ProcessInfo.processInfo.systemUptime }
            settle(.success(value))
            await publish()
        case let .failure(error):
            settle(.failure(error))
            if error is CancellationError || (error as? HolyHostLinkFailure)?.code == "canceled" {
                state = .synchronizing
                await publish()
            } else if case .backoff = state { scheduleRetry() } else if case .blocked = state { return } else {
                await lost((error as? HolyHostLinkFailure) ?? .init(code: "collection_failed", stage: "inventory",
                                                                 evidence: String(describing: error)), generation: String(generation))
            }
        }
    }

    private func lost(_ error: HolyHostLinkFailure, generation: String) async {
        guard enabled, generation == String(self.generation) else { return }
        if case .blocked = state { return }
        if case .backoff = state { return }
        if let readyAt, ProcessInfo.processInfo.systemUptime - readyAt >= policy.stableSeconds { failureCount = 0 }
        readyAt = nil
        failureCount += 1
        state = error.blocked ? .blocked(error) : .backoff(error)
        let retiring = process
        startRetirement()
        await publish()
        if let retiring { await retireProcess(expected: retiring) }
        if !error.blocked, generation == String(self.generation) { scheduleRetry() }
    }

    private func scheduleRetry() {
        guard enabled, retry == nil, !scopes.isEmpty else { return }
        let exponential = policy.retryBaseSeconds * pow(2, Double(min(failureCount - 1, 10)))
        let delay = min(policy.retryMaxSeconds, exponential) * Double.random(in: 0.8...1.2)
        retry = Task {
            do { try await Task.sleep(for: .seconds(delay)); self.retry = nil; self.startOperation() } catch { /* Explicit route retirement cancels this one scheduled retry. */ }
        }
    }

    private func startRetirement() {
        guard retirement == nil, let child = process else { return }
        retirement = Task { await child.stop(); return await child.metrics() }
    }

    private func retireProcess(expected: HolyHostLinkProcess? = nil) async {
        guard let child = process, expected == nil || child === expected else { return }
        // Keep the slot occupied across await so a second connection cannot
        // start while the previous owned process is still being reaped.
        startRetirement()
        guard let task = retirement else { return }
        let metrics = await task.value
        if process === child {
            retiredMetrics.add(metrics)
            process = nil
            retirement = nil
        }
    }

    private func settle(_ result: Result<HolyHostLinkSnapshot, any Error>) {
        let current = waiters
        waiters = [:]
        current.values.forEach { $0.resume(with: result) }
    }

    private func publish() async { await observer?(observation()) }
}

private extension HolyHostLinkProcessMetrics {
    mutating func add(_ other: Self) {
        foregroundPID = other.foregroundPID
        started += other.started
        reaped += other.reaped
        cleanExits += other.cleanExits
        signaledExits += other.signaledExits
        lastExitStatus = other.lastExitStatus
        requests += other.requests
        completed += other.completed
        failed += other.failed
        receivedBytes += other.receivedBytes
        sentBytes += other.sentBytes
        openDescriptors += other.openDescriptors
        remoteStarted = other.remoteStarted
        remoteReaped = other.remoteReaped
        remoteLive = other.remoteLive
    }
}
