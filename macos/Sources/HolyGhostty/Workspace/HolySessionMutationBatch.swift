import Foundation

/// A burst of Published changes is one roster update. Delivery runs on a later
/// main-queue turn, after the setters finish, and never recursively drains.
@MainActor
final class HolySessionMutationBatch {
    typealias Schedule = (@escaping @MainActor @Sendable () -> Void) -> Void

    private let schedule: Schedule
    private let receive: ([UUID]) -> Void
    private var pending: [UUID] = []
    private var membership: Set<UUID> = []
    private var scheduled = false
    private var generation = UUID()

    init(schedule: @escaping Schedule = { action in DispatchQueue.main.async(execute: action) },
         receive: @escaping ([UUID]) -> Void) {
        self.schedule = schedule
        self.receive = receive
    }

    func enqueue(_ id: UUID) {
        if membership.insert(id).inserted { pending.append(id) }
        guard !scheduled else { return }
        scheduled = true
        let expectedGeneration = generation
        schedule { [weak self] in
            guard let self, self.generation == expectedGeneration else { return }
            let batch = self.pending
            self.pending.removeAll(keepingCapacity: true)
            self.membership.removeAll(keepingCapacity: true)
            self.scheduled = false
            self.receive(batch)
        }
    }

    func reset() {
        generation = UUID()
        pending.removeAll(keepingCapacity: true)
        membership.removeAll(keepingCapacity: true)
        scheduled = false
    }
}

/// Keep values as values: debug-printing every changed path on every roster
/// notification dominated the main thread in the MacBook launch sample.
struct HolyCoordinationInput: Equatable {
    let id: UUID
    let runtime: String
    let namespace: String?
    let repositoryRoot: String?
    let worktreePath: String?
    let branchName: String?
    let snapshotRepositoryRoot: String?
    let changedFiles: [HolyGitFileChange]?
    let phase: String
    let title: String
    let hasOwnershipDrift: Bool
    let ownershipStatusText: String
    let runtimeActivityKind: String
}
