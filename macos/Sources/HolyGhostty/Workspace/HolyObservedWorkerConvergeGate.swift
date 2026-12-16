import Foundation

/// One worker the agent-state monitor sees running on a tmux server.
struct HolyObservedWorker: Hashable, Sendable {
    let endpoint: HolyTmuxAgentStateEndpoint
    let sessionName: String
}

/// Decides when an observed worker missing from the roster may request a
/// converge. The monitor repeats every observation about once a second, so a
/// request per observation would sweep every host without pause.
struct HolyObservedWorkerConvergeGate {
    /// Waits after consecutive sweeps that could not decide a worker. The last
    /// one repeats, because the host may return at any time.
    static let retryDelays: [TimeInterval] = [5, 15, 30, 60]

    private enum Phase: Equatable {
        /// Waiting for a sweep that has not started yet.
        case requested
        /// Covered by the running sweep.
        case sweeping
        /// A complete sweep saw this worker and deliberately left it alone.
        case settled
        case retrying(after: Date)
    }

    private struct Entry {
        var phase: Phase
        var failures = 0
    }

    private var entries: [HolyObservedWorker: Entry] = [:]

    /// True when this observation of an unadopted worker needs a new sweep.
    mutating func shouldRequestConverge(for worker: HolyObservedWorker, at now: Date) -> Bool {
        guard let entry = entries[worker] else {
            entries[worker] = Entry(phase: .requested)
            return true
        }
        guard case let .retrying(after) = entry.phase, now >= after else { return false }
        entries[worker]?.phase = .requested
        return true
    }

    /// A sweep answers only for workers known when it starts. One that appears
    /// later may be missing from its inventory and keeps its own request.
    mutating func beginSweep(reconsideringSettled: Bool) {
        for (worker, entry) in entries where entry.phase != .settled || reconsideringSettled {
            entries[worker]?.phase = .sweeping
        }
    }

    /// `wasSkipped` reports whether the sweep saw the worker and chose not to
    /// adopt it. Anything else left unadopted was unreachable or lost its
    /// evidence. An adopted worker is forgotten at its next observation.
    mutating func finishSweep(at now: Date, wasSkipped: (HolyObservedWorker) -> Bool) {
        for (worker, entry) in entries where entry.phase == .sweeping {
            if wasSkipped(worker) {
                entries[worker] = Entry(phase: .settled)
            } else {
                let delay = Self.retryDelays[min(entry.failures, Self.retryDelays.count - 1)]
                entries[worker] = Entry(phase: .retrying(after: now.addingTimeInterval(delay)), failures: entry.failures + 1)
            }
        }
    }

    /// The worker joined the roster or its history.
    mutating func forget(_ worker: HolyObservedWorker) {
        entries.removeValue(forKey: worker)
    }

    /// Drops workers that left a server, so a recreated session starts afresh.
    mutating func retain(sessionNames: Set<String>, on endpoint: HolyTmuxAgentStateEndpoint) {
        entries = entries.filter { $0.key.endpoint != endpoint || sessionNames.contains($0.key.sessionName) }
    }
}
