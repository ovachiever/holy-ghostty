import Foundation

/// Bound PTY/launcher creation before Ghostty starts I/O. Rows remain in the
/// roster while queued; neither this queue nor the SSH pool caps live panes.
actor HolySSHPaneLaunchQueue {
    struct Work: Sendable {
        let id: UUID
        let route: String
        let userAction: Bool
        let start: @Sendable () async -> Void
        let fail: @Sendable (String) async -> Void
    }
    private var waiting: [Work] = []
    private var active: [UUID: Work] = [:]
    private var lastWasUser = false
    private var stopped: String?
    // Matches the owner: at most four unresolved opens globally and one per
    // route. This is a process-start bound, never an established-pane budget.
    static let width = 4

    func enqueue(_ work: Work) async {
        if let stopped { await work.fail(stopped); return }
        guard active[work.id] == nil, !waiting.contains(where: { $0.id == work.id }) else { return }
        waiting.append(work)
        pump()
    }

    func complete(_ id: UUID) {
        active.removeValue(forKey: id)
        waiting.removeAll { $0.id == id }
        pump()
    }

    func stop(_ reason: String) async {
        stopped = reason
        let pending = waiting
        waiting.removeAll()
        for work in pending { await work.fail(reason) }
        // Started terminals keep their own lifetime. No surface is closed.
    }

    func rejectQueued(route: String, reason: String) async {
        let pending = waiting.filter { $0.route == route }
        waiting.removeAll { $0.route == route }
        for work in pending { await work.fail(reason) }
    }

    var counts: (waiting: Int, opening: Int) { (waiting.count, active.count) }

    /// Waiting openings a user asked for, as opposed to background ones.
    var userWaitingCount: Int { waiting.filter(\.userAction).count }

    /// A waiting opening the user has now asked for takes a user's turn. It
    /// keeps its place among user requests; nothing already opening is touched.
    func promote(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }), !waiting[index].userAction else { return }
        let work = waiting[index]
        waiting[index] = Work(id: work.id, route: work.route, userAction: true, start: work.start, fail: work.fail)
    }

    func isOpening(_ id: UUID) -> Bool { active[id] != nil }

    private func pump() {
        while active.count < Self.width {
            let routes = Set(active.values.map(\.route))
            let eligible = waiting.indices.filter { !routes.contains(waiting[$0].route) }
            guard let index = eligible.first(where: { waiting[$0].userAction != lastWasUser }) ?? eligible.first else { return }
            let work = waiting.remove(at: index)
            lastWasUser = work.userAction
            active[work.id] = work
            Task { await work.start() }
        }
    }
}
