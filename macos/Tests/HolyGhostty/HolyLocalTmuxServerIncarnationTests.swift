import Foundation
import Testing
@testable import Ghostty

struct HolyLocalTmuxServerIncarnationTests {
    private let original = HolyKernelProcessIncarnation(pid: 101, startSeconds: 100, startMicroseconds: 1)
    private let replacement = HolyKernelProcessIncarnation(pid: 202, startSeconds: 200, startMicroseconds: 2)

    @Test func initialBindAndSameIncarnationAreAuthoritative() {
        var tracker = HolyLocalTmuxServerIncarnationTracker { $0 == original.pid ? original : nil }
        #expect(tracker.observe(socketName: "holy", observedPID: original.pid) == .authoritative)
        #expect(tracker.observe(socketName: "holy", observedPID: original.pid) == .authoritative)
        #expect(tracker.observe(socketName: "default", observedPID: nil) == .authoritative)
    }

    @Test(arguments: [Int32(202), nil])
    func shadowedOrUnlinkedSocketPreservesOriginalUntilReconnection(observedPID: Int32?) {
        var tracker = HolyLocalTmuxServerIncarnationTracker { $0 == original.pid ? original : replacement }
        #expect(tracker.observe(socketName: "holy", observedPID: original.pid) == .authoritative)
        for _ in 0..<3 {
            let observation = tracker.observe(socketName: "holy", observedPID: observedPID)
            #expect(observation == .shadowed(liveServerPID: original.pid, observedServerPID: observedPID))
            #expect(observation.warning(socketName: "holy")?.contains("server PID 101") == true)
        }
        let reconnected = tracker.observe(socketName: "holy", observedPID: original.pid)
        #expect(reconnected == .authoritative)
        #expect(reconnected.warning(socketName: "holy") == nil)
    }

    @Test(arguments: [false, true])
    func exitedOrRecycledOriginalAllowsNewServer(recycled: Bool) {
        var oldProcess: HolyKernelProcessIncarnation? = original
        var tracker = HolyLocalTmuxServerIncarnationTracker { pid in
            pid == original.pid ? oldProcess : replacement
        }
        #expect(tracker.observe(socketName: "holy", observedPID: original.pid) == .authoritative)
        oldProcess = recycled ? .init(pid: original.pid, startSeconds: 300, startMicroseconds: 1) : nil
        let restart = tracker.observe(socketName: "holy", observedPID: replacement.pid)
        #expect(restart == .authoritative)
        #expect(tracker.observe(socketName: "holy", observedPID: nil) == .shadowed(liveServerPID: replacement.pid, observedServerPID: nil))
    }

    @Test func samePIDWithDifferentMicrosecondStartIsANewIncarnation() {
        var process = original
        var tracker = HolyLocalTmuxServerIncarnationTracker { _ in process }
        #expect(tracker.observe(socketName: "holy", observedPID: original.pid) == .authoritative)
        process = .init(pid: original.pid, startSeconds: original.startSeconds, startMicroseconds: 99)
        #expect(tracker.observe(socketName: "holy", observedPID: original.pid) == .authoritative)
        #expect(tracker.observe(socketName: "holy", observedPID: nil) == .shadowed(liveServerPID: process.pid, observedServerPID: nil))
    }

    @Test func deadServerClearsBindingAndSocketsRemainIndependent() {
        var oldProcess: HolyKernelProcessIncarnation? = original
        var tracker = HolyLocalTmuxServerIncarnationTracker { pid in
            pid == original.pid ? oldProcess : replacement
        }
        #expect(tracker.observe(socketName: nil, observedPID: original.pid) == .authoritative)
        #expect(tracker.observe(socketName: "holy", observedPID: replacement.pid) == .authoritative)
        #expect(tracker.observe(socketName: "default", observedPID: nil) == .shadowed(liveServerPID: original.pid, observedServerPID: nil))
        oldProcess = nil
        #expect(tracker.observe(socketName: "default", observedPID: nil) == .authoritative)
        oldProcess = original
        #expect(tracker.observe(socketName: nil, observedPID: nil) == .authoritative, "A cleared binding must not resurrect")
        #expect(tracker.observe(socketName: "holy", observedPID: nil) == .shadowed(liveServerPID: replacement.pid, observedServerPID: nil))
    }

    @MainActor
    @Test func reconnectionClearsOwnedWarningWithoutErasingAnotherHostsError() throws {
        let config = try TemporaryConfig("shell-integration = none\nwindow-vsync = false\n")
        let ghostty = Ghostty.App(configPath: config.temporaryFile.path)
        let supervisor = HolySessionSupervisor(ghostty: ghostty, seedDefaultSession: false, saveWorkspace: { _, _, _, _ in })
        let store = HolyWorkspaceStore(sessionSupervisor: supervisor)
        store.hosts.updateActivity(for: .local) { $0.progress = .init(socketCount: 2) }
        store.updateLocalConvergeFailure("Socket shadowed; sessions preserved.")
        #expect(store.localTmuxDiscoveryError == "Socket shadowed; sessions preserved.")
        store.updateLocalConvergeFailure(nil)
        #expect(store.localTmuxDiscoveryError == nil)
        store.updateLocalConvergeFailure("Socket shadowed; sessions preserved.")
        store.hosts.updateActivity(for: .local) { $0.error = "Another discovery failed." }
        store.updateLocalConvergeFailure(nil)
        #expect(store.localTmuxDiscoveryError == "Another discovery failed.")
    }

    @MainActor
    @Test(arguments: [Int32(202), nil])
    func workspaceAdmissionProtectsEntireSocketAndClearsOnReconnection(observedPID: Int32?) {
        var tracker = HolyLocalTmuxServerIncarnationTracker { $0 == original.pid ? original : replacement }
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Live worker")
        spec.tmux?.socketName = "holy"
        let localIDs = (0..<55).map { _ in UUID() }
        var roster = Dictionary(uniqueKeysWithValues: localIDs.map { ($0, spec) })
        spec.tmux?.socketName = nil
        roster[UUID()] = spec
        spec.tmux?.socketName = "holy"
        spec.transport = .init(kind: .ssh, hostLabel: "Other Mac", sshDestination: "operator@other")
        roster[UUID()] = spec
        let previouslyProtected = UUID()
        var protectedIDs: Set<UUID> = [previouslyProtected]
        #expect(HolyWorkspaceStore.localConvergeWarning(
            socketName: "holy", observedPID: original.pid, tracker: &tracker,
            roster: roster, protectedSessionIDs: &protectedIDs) == nil)
        let warning = HolyWorkspaceStore.localConvergeWarning(
            socketName: "holy", observedPID: observedPID, tracker: &tracker,
            roster: roster, protectedSessionIDs: &protectedIDs)
        #expect(warning?.contains("existing sessions preserved") == true)
        #expect(protectedIDs == Set(localIDs + [previouslyProtected]), "Only the shadowed local scope is protected")
        let entries = localIDs.enumerated().map { index, id in
            HolyConvergeRosterEntry(sessionID: id, matchKey: "local|local|holy|worker-\(index)",
                                   hostKey: "local|local|holy", localProcessExited: index.isMultiple(of: 2))
        }
        #expect(HolyConvergePlanner.plan(roster: entries, discovered: [], reachableHostKeys: [],
                                        protectedSessionIDs: protectedIDs).isEmpty)
        // Protection itself must hold even if another source marks the scope reachable.
        #expect(HolyConvergePlanner.plan(roster: entries, discovered: [], reachableHostKeys: ["local|local|holy"],
                                        protectedSessionIDs: protectedIDs).isEmpty)
        protectedIDs = []
        #expect(HolyWorkspaceStore.localConvergeWarning(
            socketName: "holy", observedPID: original.pid, tracker: &tracker,
            roster: roster, protectedSessionIDs: &protectedIDs) == nil)
        #expect(protectedIDs.isEmpty)
        #expect(HolyConvergePlanner.plan(roster: entries, discovered: [], reachableHostKeys: ["local|local|holy"],
                                        protectedSessionIDs: protectedIDs) == localIDs.map { .archive(sessionID: $0) })
    }
}
