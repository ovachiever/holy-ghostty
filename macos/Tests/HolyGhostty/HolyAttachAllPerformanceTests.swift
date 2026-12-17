import Foundation
import GhosttyKit
import Testing
@testable import Ghostty

/// Actual workspace -> renderer -> pane owner -> SSH -> tmux -> exact proof.
/// All remote processes and state belong to ssh_fixture.py, never the user's hosts.
@MainActor
@Suite(.serialized)
struct HolyAttachAllPerformanceTests {
    @Test func fiftyLiveSessionsAttachWithLargeHistoryWithoutSerialProofOrRepeatedSaves() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixture = Process(), input = Pipe(), output = Pipe()
        try #require(fcntl(input.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0)
        try #require(fcntl(output.fileHandleForReading.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0)
        fixture.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        fixture.arguments = ["-B", root.appendingPathComponent("macos/Tests/HostLink/ssh_fixture.py").path,
            "--terminfo", try #require(Bundle.main.resourceURL).appendingPathComponent("terminfo").path]
        fixture.environment = ProcessInfo.processInfo.environment.merging(
            ["HOLY_TEST_SSH_MAX_SESSIONS": "10", "HOLY_TEST_SSH_SESSION_COUNT": "50"], uniquingKeysWith: { _, new in new })
        fixture.standardInput = input; fixture.standardOutput = output
        try fixture.run()
        defer {
            try? input.fileHandleForWriting.write(contentsOf: Data("stop\n".utf8))
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            if fixture.isRunning { fixture.terminate() }
        }
        try input.fileHandleForReading.close(); try output.fileHandleForWriting.close()
        var line = Data()
        while let byte = try output.fileHandleForReading.read(upToCount: 1), !byte.isEmpty {
            if byte == Data([10]) { break }
            line.append(byte)
        }
        let manifest = try #require(JSONSerialization.jsonObject(with: line) as? [String: Any])
        let route = try #require(manifest["route"] as? String)
        let config = try #require(manifest["config"] as? String), scope = try #require(manifest["socket"] as? String)
        let folder = URL(fileURLWithPath: try #require(manifest["folder"] as? String))
        let base = try HolyHostLinkLaunch.ssh(destination: route)
        let registry = HolyHostLinkRegistry(launch: { _ in
            .init(executable: base.executable, arguments: ["-F", config] + base.arguments, source: base.source, digest: base.digest)
        })
        let host = HolyRemoteHostRecord(label: "Private lab", sshDestination: route, tmuxSocketName: scope)
        let observed = try await registry.read(route: host.sshDestination, owner: "bulk-test", scopes: [scope], budgetMilliseconds: 10_000)
        let evidence = try HolyHostLinkEvidence(route: host.sshDestination, observation: observed)
        let rows = HolyHostLinkHostsAdapter.sessions(evidence.completePanes, host: host)
        try #require(rows.count == 50)
        let beforePIDs = Dictionary(uniqueKeysWithValues: evidence.completePanes.map { ($0.identity, $0["pane_pid"]) })
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hlp-" + UUID().uuidString.prefix(8).lowercased())
        let pool = HolySSHPanePool(directory: directory, sshConfig: config) { route, identity, viewer in
            try await registry.inspectViewer(route: route, identity: identity, viewer: viewer)
        }
        defer { pool.drain() }
        let environment = HolySessionEnvironment(panePool: pool, surfaceConfiguration: { spec, viewer, pool in
            HolyTmuxCommandBuilder.surfaceConfiguration(for: spec, viewerID: viewer, panePool: pool)
        }, deliverModelLabel: { _ in true }, deliverSessionMetadata: { _ in true },
           alertHistory: nil, requestsNotificationAuthorization: false)
        let core = try HolyHostsTestHost.shared.get()
        let writer = HolyWorkspaceDatabaseWriter(databaseURL: folder.appendingPathComponent("workspace.sqlite3"))
        try HolyDatabaseMigrator.migrate(try writer.openConnection())
        var saves = 0
        let jsonURL = folder.appendingPathComponent("workspace-state.json")
        let supervisor = HolySessionSupervisor(ghostty: core.ghostty, seedDefaultSession: false, saveWorkspace: { snapshot, sessions, attention, events in
            saves += 1
            do {
                _ = try writer.save(.init(snapshot: snapshot, liveSessionStates: sessions.map(HolyWorkspaceLiveSessionState.init(session:)),
                    attentionBySessionID: attention, pendingEvents: events))
                #expect(HolyWorkspacePersistence.save(snapshot, to: jsonURL) != .failed)
            } catch { Issue.record(error) }
        }, sessionEnvironment: environment)
        let adapter = HolyHostLinkHostsAdapter(registry: registry)
        var dependencies = HolyHostsRestoreDependencies.production
        dependencies.observeTargets = { targets, host in
            guard let host else { return [:] }
            do {
                let fresh = try await adapter.evidence(HolyHostLinkHostRequest(host), timeout: 10)
                return HolyHostsRestoreDependencies.remoteObservations(of: targets, route: host.sshDestination, in: fresh)
            } catch { return Dictionary(uniqueKeysWithValues: targets.map { ($0.rowID, .unavailable(error.localizedDescription)) }) }
        }
        dependencies.remoteViewerStatus = { route, identity, viewer in
            try await registry.inspectViewer(route: route, identity: identity, viewer: viewer)["status"] ?? ""
        }
        let store = HolyWorkspaceStore(sessionSupervisor: supervisor, restoreStateDirectory: folder,
            localDiscovery: { _, _ in [] }, remoteDiscovery: { _, _ in [] },
            agentStateMonitor: HolyTmuxAgentStateMonitor(snapshotProvider: { endpoint in
                .init(endpoint: endpoint, observedAt: .now, observations: [:], failure: nil)
            }), hostsRestore: dependencies,
            repositories: .init(saveRemoteHosts: { _ in }, saveLaunchProfiles: { _ in }, saveTasks: { _ in }))
        store.setBulkAttachWarmViewerCapForTesting(nil)
        defer { store.applySessionStoreStateForTesting(.empty) }
        let history = (0..<256).map { index -> HolyArchivedSession in
            let record = HolySessionRecord(launchSpec: .interactiveShell(title: "History \(index)"))
            return .init(sourceSessionID: record.id, record: record, phase: .completed,
                preview: String(repeating: "history ", count: 16_384), signals: [], commandTelemetry: .empty,
                budgetTelemetry: .empty, runtimeTelemetry: .empty, gitSnapshot: nil,
                lastKnownWorkingDirectory: nil, lastActivityAt: .distantPast)
        }
        store.applySessionStoreStateForTesting(.init(sessions: [], savedTemplates: [], archivedSessions: history,
            selectedSessionID: nil, selectedArchivedSessionID: nil))
        store.setRemoteHostsForTesting([host])
        store.hosts.setSessions(rows, for: .remote(host.id))
        store.hosts.selection = Set(rows.map(\.id))
        let started = ContinuousClock.now
        let batch = Task { await store.restoreDiscoveredSessions(rows, on: host) }
        var firstRoster: Duration?, firstSurface: Duration?
        var sized = Set<UUID>()
        let deadline = started + .seconds(45)
        while store.hosts.bulkRestore?.isFinished != true && ContinuousClock.now < deadline {
            if store.sessions.count == 50 && firstRoster == nil { firstRoster = started.duration(to: .now) }
            for session in store.sessions where !sized.contains(session.id) && session.surfaceView.surface != nil {
                session.surfaceView.sizeDidChange(CGSize(width: 800, height: 600))
                sized.insert(session.id)
                if firstSurface == nil { firstSurface = started.duration(to: .now) }
            }
            core.ghostty.appTick()
            try await Task.sleep(for: .milliseconds(10))
        }
        if store.hosts.bulkRestore?.isFinished != true {
            store.applySessionStoreStateForTesting(.empty)
            await pool.launches.stop("fixture deadline")
        }
        let report = await batch.value
        let elapsed = started.duration(to: .now)
        #expect(report.isCompleteSuccess, "\(report.failed)")
        #expect(elapsed < .seconds(15), "A fleet cannot take a minute on loopback: \(elapsed)")
        #expect(store.sessions.count == 50)
        #expect(store.hosts.selection.isEmpty)
        #expect(try Data(contentsOf: jsonURL).count >= 32 * 1_024 * 1_024)
        #expect(store.archivedSessions == history)
        let statusData = try Data(contentsOf: directory.appendingPathComponent("status.json"))
        let status = try #require(JSONSerialization.jsonObject(with: statusData) as? [String: Any])
        let counts = try #require(status["counts"] as? [String: Int])
        #expect(counts["attached"] == 50)
        #expect(counts["masters_started"] == 6, "One foreground master plus five shared masters for 49 background sessions")
        #expect(counts["uncertain"] == 0)
        #expect(status["max_opening"] as? Int == HolySSHPaneLaunchQueue.width)
        try statusData.write(to: folder.appendingPathComponent("pool-receipt.json"))
        let after = try await registry.read(route: host.sshDestination, owner: "bulk-test", scopes: [scope], budgetMilliseconds: 10_000)
        let afterEvidence = try HolyHostLinkEvidence(route: host.sshDestination, observation: after)
        #expect(Dictionary(uniqueKeysWithValues: afterEvidence.completePanes.map { ($0.identity, $0["pane_pid"]) }) == beforePIDs)
        print("REAL ATTACH ALL: 50 sessions, 32 MiB history, roster \(String(describing: firstRoster)), first surface \(String(describing: firstSurface)), all proven \(elapsed), saves \(saves), receipt \(folder.path)")
        // Only fixture viewers are disposed. Every original fixture tmux
        // session survived attachment; ssh_fixture owns final lab teardown.
        store.applySessionStoreStateForTesting(.empty)
        pool.drain()
        await adapter.remove(hostID: host.id)
        await registry.release(owner: "bulk-test")
        await registry.release(owner: "pane-pool:" + host.sshDestination)
        try input.fileHandleForWriting.write(contentsOf: Data("stop\n".utf8))
        try input.fileHandleForWriting.close()
        let shutdownDeadline = ContinuousClock.now + .seconds(5)
        while fixture.isRunning && ContinuousClock.now < shutdownDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!fixture.isRunning && fixture.terminationStatus == 0)
    }
}
