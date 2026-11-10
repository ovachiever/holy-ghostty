import Foundation

/// UI and routine saves leave the main actor. Pending snapshots coalesce to
/// the newest values, retaining every event in order. Explicit mutation and
/// quit boundaries seal that batch and wait for all preceding saves.
final class HolyWorkspaceSaveQueue {
    static let shared = HolyWorkspaceSaveQueue { input in
        HolyWorkspaceDatabasePersistence.saveCapturedInput(input)
        HolyWorkspacePersistence.save(input.snapshot)
    }

    private let queue = DispatchQueue(label: "org.holyghostty.workspace-save", qos: .utility)
    private let persist: (HolyWorkspaceSaveInput) -> Void
    private let lock = NSLock()
    private final class PendingSave {
        var input: HolyWorkspaceSaveInput
        init(_ input: HolyWorkspaceSaveInput) { self.input = input }
    }
    private var pending: PendingSave?

    init(persist: @escaping (HolyWorkspaceSaveInput) -> Void) {
        self.persist = persist
    }

    func schedule(_ input: HolyWorkspaceSaveInput) {
        lock.withLock {
            if let pending {
                var newest = input
                newest.pendingEvents = pending.input.pendingEvents + input.pendingEvents
                pending.input = newest
                return
            }
            let batch = PendingSave(input)
            pending = batch
            queue.async {
                let captured = self.lock.withLock {
                    if self.pending === batch { self.pending = nil }
                    return batch.input
                }
                self.persist(captured)
            }
        }
    }

    func save(_ input: HolyWorkspaceSaveInput) {
        finish { self.persist(input) }
    }

    func finish(_ body: @escaping () -> Void = {}) {
        let completion = DispatchWorkItem(block: body)
        lock.withLock {
            // A subsequent UI save must not be folded into a batch preceding
            // this durability boundary. Enqueue while holding the same lock.
            pending = nil
            queue.async(execute: completion)
        }
        completion.wait()
    }
}
