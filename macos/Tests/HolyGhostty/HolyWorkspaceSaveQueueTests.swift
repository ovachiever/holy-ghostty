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

    @Test func aBusyWriterCoalescesSnapshotsButQuitDrainsEveryEventBeforeCheckpoint() {
        let observations = SaveObservations()
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let heldID = UUID()
        let queue = HolyWorkspaceSaveQueue { input in
            observations.record(input.snapshot.selectedSessionID, onMain: Thread.isMainThread)
            observations.record(events: input.pendingEvents)
            if input.snapshot.selectedSessionID == heldID {
                started.signal()
                #expect(release.wait(timeout: .now() + 3) == .success)
            }
        }
        var snapshot = HolyWorkspaceSnapshot.empty
        snapshot.selectedSessionID = heldID
        queue.schedule(.init(snapshot: snapshot))
        #expect(started.wait(timeout: .now() + 2) == .success)
        let ids = [UUID(), UUID(), UUID()]
        let events = ids.map {
            HolySessionEventDraft(sessionID: $0, occurredAt: .now, eventType: .selected,
                                  phase: nil, attention: nil, payload: nil)
        }
        for (id, event) in zip(ids, events) {
            snapshot.selectedSessionID = id
            queue.schedule(.init(snapshot: snapshot, pendingEvents: [event]))
        }
        release.signal()
        queue.finish {
            #expect(observations.ids == [heldID, ids.last!])
            #expect(observations.events == events)
        }
    }
}

private final class SaveObservations: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [(UUID?, Bool)] = []
    private var savedEvents: [HolySessionEventDraft] = []
    func record(_ id: UUID?, onMain: Bool) { lock.withLock { values.append((id, onMain)) } }
    func record(events: [HolySessionEventDraft]) { lock.withLock { savedEvents.append(contentsOf: events) } }
    var ids: [UUID?] { lock.withLock { values.map { $0.0 } } }
    var onMain: [Bool] { lock.withLock { values.map { $0.1 } } }
    var events: [HolySessionEventDraft] { lock.withLock { savedEvents } }
}
