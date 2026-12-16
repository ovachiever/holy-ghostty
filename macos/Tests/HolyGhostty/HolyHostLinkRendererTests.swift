import AppKit
import Combine
import Darwin
import Foundation
import GhosttyKit
import Testing
@testable import Ghostty

/// The production command builder and Ghostty terminal, with a private SSH
/// server and tmux namespace. No installed app or existing session is a fixture.
@MainActor
@Suite(.serialized)
struct HolyHostLinkRendererTests {
    @Test func workspaceConsumesAFleetNotificationBurstOnOneMainQueueTurn() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let app = try #require(fixture.host.ghostty.app)
        let store = fixture.store
        let sessions = (0..<168).map { index in
            HolySession(record: .init(launchSpec: .interactiveShell(title: "Fixture \(index)")), app: app,
                deferRemoteAttachment: true, environment: fixture.viewers.environment)
        }
        store.applySessionStoreStateForTesting(.init(sessions: sessions, savedTemplates: [], archivedSessions: [],
                                                     selectedSessionID: nil, selectedArchivedSessionID: nil))
        var publications = 0
        let observation = store.$attentionMetadataBySessionID.dropFirst().sink { _ in publications += 1 }
        let start = ContinuousClock.now
        let now = Int64(Date.now.timeIntervalSince1970 * 1000)
        for index in 0..<12 {
            // Genuine transitions must coalesce into one publication. Working
            // renewals within a lease-clock tick are deliberately deferred by
            // ingestion, so they cannot stand in for 12 accepted changes.
            let lifecycle: HolyAgentLifecycleState = index.isMultiple(of: 2) ? .idle : .working
            let envelope = try HolyAgentStateEnvelope(source: "codex", lifecycle: lifecycle,
                occurredAtMilliseconds: now + Int64(index), eventToken: "burst-\(index)")
            for session in sessions { #expect(session.applyAgentStateEnvelope(envelope)) }
        }
        #expect(publications == 0) // Published setters must finish before delivery.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(publications == 1)
        #expect(store.attentionMetadataBySessionID.count == 168)
        #expect(store.attentionMetadataBySessionID.values.allSatisfy { $0.latestAuthoritativeEventAtMilliseconds == now + 11 })
        #expect(sessions.allSatisfy { $0.agentStateEnvelope?.eventToken == "burst-11" })
        #expect(sessions.allSatisfy { $0.surfaceView.surface == nil })
        print("Host Link workspace: 2016 events across 168 rows delivered in \(start.duration(to: .now)), one publication")
        observation.cancel()
        store.applySessionStoreStateForTesting(.empty)
    }

    @Test(arguments: [false, true])
    func rendererAttachesThroughTheProductionCommandAndPreservesTheSession(queued: Bool) async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixture = Process(), input = Pipe(), output = Pipe()
        try #require(fcntl(input.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0)
        fixture.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        let terminfo = try #require(Bundle.main.resourceURL?.appendingPathComponent("terminfo"))
        #expect(FileManager.default.fileExists(atPath: terminfo.appendingPathComponent("78/xterm-ghostty").path))
        fixture.arguments = ["-B", root.appendingPathComponent("macos/Tests/HostLink/ssh_fixture.py").path,
                             "--terminfo", terminfo.path]
        fixture.standardInput = input
        fixture.standardOutput = output
        try fixture.run()
        defer {
            try? input.fileHandleForWriting.write(contentsOf: Data("stop\n".utf8))
            try? input.fileHandleForWriting.close()
            if fixture.isRunning { fixture.terminate() }
        }
        try input.fileHandleForReading.close()
        try output.fileHandleForWriting.close()
        var line = Data()
        while let byte = try output.fileHandleForReading.read(upToCount: 1), !byte.isEmpty {
            if byte == Data([10]) { break }
            line.append(byte)
        }
        let manifest = try #require(JSONSerialization.jsonObject(with: line) as? [String: Any])
        let route = try #require(manifest["route"] as? String)
        let config = try #require(manifest["config"] as? String)
        let scope = try #require(manifest["socket"] as? String)
        let base = try HolyHostLinkLaunch.ssh(destination: route)
        let registry = HolyHostLinkRegistry(launch: { _ in
            .init(executable: base.executable, arguments: ["-F", config] + base.arguments, source: base.source, digest: base.digest)
        })
        let observation = try await registry.read(route: route, owner: "renderer-test", scopes: [scope], budgetMilliseconds: 10_000)
        let evidence = try HolyHostLinkEvidence(route: route, observation: observation)
        let identity = try #require(evidence.completePanes.first?.identity)
        // Keep the owned Unix socket within sockaddr_un's path budget even
        // when this suite is compiled from an isolated validation worktree.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hlp-" + UUID().uuidString.prefix(8).lowercased())
        let pool = HolySSHPanePool(directory: directory, sshConfig: config) { route, identity, viewer in
            try await registry.inspectViewer(route: route, identity: identity, viewer: viewer)
        }
        defer { pool.drain() }
        let temporaryConfig = try TemporaryConfig("shell-integration = none\nwindow-vsync = false\n")
        let ghostty = Ghostty.App(configPath: temporaryConfig.temporaryFile.path)
        let app = try #require(ghostty.app)
        var spec = HolySessionLaunchSpec.interactiveTmuxShell()
        spec.transport = .init(kind: .ssh, sshDestination: route)
        spec.tmux = .init(socketName: scope, sessionName: "preserved", createIfMissing: false, observedIdentity: identity)
        var sessions: [HolySession] = []
        var views: [(id: UUID, view: Ghostty.SurfaceView)] = []
        if queued {
            // Three real rows exceed this lab's one-channel server limit.
            // They must all advance through HolySession's production queue.
            for _ in 0..<3 {
                let session = HolySession(record: .init(launchSpec: spec), app: app, panePool: pool)
                sessions.append(session)
                views.append((session.viewerID, session.surfaceView))
                #expect(session.paneAttachmentQueued)
                #expect(session.surfaceView.surface == nil)
            }
        } else {
            let viewer = UUID()
            let config = HolyTmuxCommandBuilder.surfaceConfiguration(for: spec, viewerID: viewer, panePool: pool)
            views.append((viewer, Ghostty.SurfaceView(app, baseConfig: config)))
        }
        for entry in views { entry.view.sizeDidChange(CGSize(width: 1000, height: 700)) }
        do {
            var attached = Set<UUID>()
            for _ in 0..<150 {
                for entry in views where !attached.contains(entry.id) {
                    let state = try await registry.inspectViewer(route: route, identity: identity, viewer: entry.id)
                    if state["status"] == "attached" { attached.insert(entry.id) }
                }
                if attached.count == views.count { break }
                ghostty.appTick()
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(attached.count == views.count)
            for entry in views {
                #expect(attached.contains(entry.id), "Terminal output: \(entry.view.cachedScreenContents.get())")
                guard attached.contains(entry.id) else { continue }
                entry.view.surfaceModel?.sendKeyEvent(.init(key: .b, mods: [.ctrl]))
                entry.view.surfaceModel?.sendKeyEvent(.init(key: .d, text: "d"))
                for _ in 0..<100 {
                    let state = try await registry.inspectViewer(route: route, identity: identity, viewer: entry.id)
                    if state["status"] == "prepared" { break }
                    ghostty.appTick()
                    try await Task.sleep(for: .milliseconds(50))
                }
                let state = try await registry.inspectViewer(route: route, identity: identity, viewer: entry.id)
                #expect(state["status"] == "prepared")
            }
            #expect(sessions.allSatisfy { !$0.paneAttachmentQueued && $0.remoteAttachmentIssue == nil })
            #expect(await pool.launches.counts == (0, 0))
        } catch {
            views.removeAll()
            sessions.removeAll()
            await registry.release(owner: "renderer-test")
            await registry.release(owner: "pane-pool:" + route)
            throw error
        }
        views.removeAll()
        sessions.removeAll()
        await registry.release(owner: "renderer-test")
        await registry.release(owner: "pane-pool:" + route)
        pool.drain()
        try input.fileHandleForWriting.write(contentsOf: Data("stop\n".utf8))
        try input.fileHandleForWriting.close()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while fixture.isRunning && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!fixture.isRunning && fixture.terminationStatus == 0)
        withExtendedLifetime(ghostty) {}
    }
}
