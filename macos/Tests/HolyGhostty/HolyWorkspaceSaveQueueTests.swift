import Foundation
import Testing
@testable import Ghostty

struct HolyWorkspaceSaveQueueTests {
    @MainActor
    @Test func routineSaveReturnsWhileIOIsHeldAndExplicitSaveIsAnOrderedBarrier() {
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let observations = SaveObservations()
        let firstID = UUID(), secondID = UUID()
        let queue = HolyWorkspaceSaveQueue { input in
            observations.record(input.snapshot.selectedSessionID, onMain: Thread.isMainThread)
            if input.snapshot.selectedSessionID == firstID {
                started.signal()
                #expect(release.wait(timeout: .now() + 3) == .success)
            }
        }
        var first = HolyWorkspaceSnapshot.empty
        first.selectedSessionID = firstID
        queue.schedule(.init(snapshot: first))
        // The writer is stalled; the caller has already regained control.
        #expect(started.wait(timeout: .now() + 2) == .success)
        var second = first
        second.selectedSessionID = secondID
        release.signal()
        queue.save(.init(snapshot: second))
        #expect(observations.ids == [firstID, secondID])
        #expect(observations.onMain.first == false)
        // Explicit save is intentionally synchronous; only routine saves
        // promise to release the UI before the write completes.
        var terminationRan = false
        queue.finish { terminationRan = true }
        #expect(terminationRan)
    }

    @Test func quitDrainsCapturedSnapshotsBeforeCheckpoint() {
        let observations = SaveObservations()
        let queue = HolyWorkspaceSaveQueue { input in
            observations.record(input.snapshot.selectedSessionID, onMain: Thread.isMainThread)
        }
        var snapshot = HolyWorkspaceSnapshot.empty
        let ids = [UUID(), UUID(), UUID()]
        for id in ids {
            snapshot.selectedSessionID = id
            queue.schedule(.init(snapshot: snapshot))
        }
        queue.finish { #expect(observations.ids == ids.map(Optional.some)) }
    }
}

private final class SaveObservations: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [(UUID?, Bool)] = []
    func record(_ id: UUID?, onMain: Bool) { lock.withLock { values.append((id, onMain)) } }
    var ids: [UUID?] { lock.withLock { values.map { $0.0 } } }
    var onMain: [Bool] { lock.withLock { values.map { $0.1 } } }
}
