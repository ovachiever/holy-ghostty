import Foundation
import Testing
@testable import Ghostty

/// Drives the real store selection/status paths, with only the writer and
/// external terminal dependencies isolated. A queue-only test cannot detect a
/// UI caller accidentally choosing the synchronous persistence entry point.
@MainActor
@Suite(.serialized)
struct HolyWorkspaceNavigationPersistenceTests {
    @Test func switchingPanesDoesNotWaitForDiskAndRetainsEverySelection() throws {
        let writer = HeldNavigationWriter()
        let queue = HolyWorkspaceSaveQueue(persist: writer.write)
        let fixture = try makeFixture(queue: queue)
        defer { writer.release(); queue.finish(); fixture.close() }
        let sessions = try seedSessions(in: fixture)
        writer.holdNextWrite(on: queue)
        let synchronousSaves = fixture.savedSnapshots

        let began = ContinuousClock.now
        for session in [sessions[1], sessions[0], sessions[1]] {
            fixture.store.handleRosterSelect(session.id)
            #expect(fixture.store.selectedSessionID == session.id)
            #expect(fixture.store.paneLayout.sessionIDs == [session.id])
        }
        #expect(!writer.timedOut, "Session selection must return while the disk writer is still held")
        #expect(fixture.savedSnapshots == synchronousSaves, "Neither selection nor pane layout may wait for disk")
        print("NAVIGATION with held writer: three switches \(began.duration(to: .now))")

        writer.release()
        queue.finish()
        #expect(writer.inputs.last?.snapshot.selectedSessionID == sessions[1].id)
        #expect(writer.inputs.last?.snapshot.paneLayout.sessionIDs == [sessions[1].id])
        let selections = writer.inputs.flatMap(\.pendingEvents).filter { $0.eventType == .selected }
        #expect(selections.map(\.sessionID) == [sessions[1].id, sessions[0].id, sessions[1].id])
        #expect(writer.inputs.count == 2, "Pending UI values collapse to one save behind the busy writer")
    }

    @Test func incomingHostProgressDoesNotBlockTheUIOrLoseFinishReceipts() throws {
        let writer = HeldNavigationWriter()
        let queue = HolyWorkspaceSaveQueue(persist: writer.write)
        let fixture = try makeFixture(queue: queue)
        defer { writer.release(); queue.finish(); fixture.close() }
        let sessions = try seedSessions(in: fixture)
        let endpoint = HolyTmuxAgentStateEndpoint(hostID: HolyHostsStoreFixture.localHostID,
            hostLabel: "Fixture", location: .local, socketName: fixture.socket)
        let date = Date.now.addingTimeInterval(-60)
        var observations: [HolyTmuxAgentStateObservationKey: HolyTmuxAgentStateObservation] = [:]
        for (index, session) in sessions.enumerated() {
            let key = HolyTmuxAgentStateObservationKey(hostID: endpoint.hostID,
                socketName: fixture.socket, sessionName: try #require(session.record.launchSpec.tmux?.sessionName))
            let finished = try HolyAgentStateEnvelope(source: "claude", lifecycle: .finished,
                occurredAtMilliseconds: Int64(date.timeIntervalSince1970 * 1_000),
                eventToken: "finish-\(index)", sessionID: UUID().uuidString)
            let used = try HolyAgentStateEnvelope(source: "claude", lifecycle: .working,
                occurredAtMilliseconds: finished.occurredAtMilliseconds - 1_000,
                eventToken: "use-\(index)", sessionID: finished.sessionID)
            observations[key] = .init(key: key, observedAt: date, paneIDs: ["%\(index)"], integrity: .valid,
                envelope: nil, lastFinishedEnvelope: finished, lastUsedEnvelope: used, seenState: nil,
                rawWireValue: nil, rawLastFinishedWireValue: nil, rawLastUsedWireValue: nil,
                producerHasLiveProcess: nil, producerLastOutputAt: nil, watcherFireAt: nil)
        }
        let snapshot = HolyTmuxAgentStateSnapshot(endpoint: endpoint, observedAt: date,
            observations: observations, failure: nil)
        writer.holdNextWrite(on: queue)
        let synchronousSaves = fixture.savedSnapshots
        fixture.store.applyAgentStateSnapshotForTesting(snapshot)
        #expect(!writer.timedOut, "Applying a host snapshot must not wait for disk")
        #expect(fixture.savedSnapshots == synchronousSaves)
        writer.release()
        queue.finish()
        #expect(writer.inputs.last?.snapshot.attentionMetadata.count == sessions.count)
        let events = writer.inputs.flatMap(\.pendingEvents)
        #expect(Set(events.map(\.sessionID)) == Set(sessions.map(\.id)))
        #expect(events.count == sessions.count, "Every finish receipt survives batching")
    }

    private func makeFixture(queue: HolyWorkspaceSaveQueue) throws -> HolyHostsStoreFixture {
        try HolyHostsStoreFixture(
            saveWorkspace: { snapshot, _, attention, events in
                queue.save(.init(snapshot: snapshot, attentionBySessionID: attention, pendingEvents: events))
            },
            scheduleWorkspaceSave: { snapshot, _, attention, events in
                queue.schedule(.init(snapshot: snapshot, attentionBySessionID: attention, pendingEvents: events))
            }
        )
    }

    private func seedSessions(in fixture: HolyHostsStoreFixture) throws -> [HolySession] {
        let sessions = try (0..<2).map { index in
            var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Navigation \(index)")
            spec.workingDirectory = nil
            spec.tmux = .init(socketName: fixture.socket, sessionName: "navigation-\(index)", createIfMissing: false)
            return HolySession(record: .init(launchSpec: spec), app: try #require(fixture.host.ghostty.app),
                               environment: fixture.viewers.environment)
        }
        fixture.store.applySessionStoreStateForTesting(.init(sessions: sessions, savedTemplates: [],
            archivedSessions: [], selectedSessionID: sessions[0].id, selectedArchivedSessionID: nil))
        return sessions
    }
}

private final class HeldNavigationWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let started = DispatchSemaphore(value: 0)
    private let unblocked = DispatchSemaphore(value: 0)
    private let marker = UUID()
    private var saved: [HolyWorkspaceSaveInput] = []
    private var didTimeout = false
    var timedOut: Bool { lock.withLock { didTimeout } }
    var inputs: [HolyWorkspaceSaveInput] { lock.withLock { saved } }

    func holdNextWrite(on queue: HolyWorkspaceSaveQueue) {
        var snapshot = HolyWorkspaceSnapshot.empty
        snapshot.selectedSessionID = marker
        queue.schedule(.init(snapshot: snapshot))
        #expect(started.wait(timeout: .now() + 2) == .success)
    }

    func write(_ input: HolyWorkspaceSaveInput) {
        if input.snapshot.selectedSessionID == marker {
            started.signal()
            // An old synchronous UI call fails after this bounded timeout,
            // rather than hanging the test runner indefinitely.
            if unblocked.wait(timeout: .now() + 3) != .success {
                lock.withLock { didTimeout = true }
            }
        }
        lock.withLock { saved.append(input) }
    }

    func release() { unblocked.signal() }
}
