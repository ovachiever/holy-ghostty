import Foundation

/// Routine saves leave the main actor, but never overtake a later explicit
/// save. Captured value inputs contain no HolySession or terminal surface.
/// Explicit mutation and quit boundaries wait for all preceding saves.
final class HolyWorkspaceSaveQueue {
    static let shared = HolyWorkspaceSaveQueue { input in
        HolyWorkspaceDatabasePersistence.saveCapturedInput(input)
        HolyWorkspacePersistence.save(input.snapshot)
    }

    private let queue = DispatchQueue(label: "org.holyghostty.workspace-save", qos: .utility)
    private let persist: (HolyWorkspaceSaveInput) -> Void

    init(persist: @escaping (HolyWorkspaceSaveInput) -> Void) {
        self.persist = persist
    }

    func schedule(_ input: HolyWorkspaceSaveInput) {
        queue.async { self.persist(input) }
    }

    func save(_ input: HolyWorkspaceSaveInput) {
        queue.sync { persist(input) }
    }

    func finish(_ body: () -> Void = {}) {
        queue.sync(execute: body)
    }
}
