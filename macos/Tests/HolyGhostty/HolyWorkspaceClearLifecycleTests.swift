import AppKit
import GhosttyKit
import Testing
@testable import Ghostty

/// App-hosted: compile during a no-launch lane, execute only in the coordinated
/// synthetic acceptance run. No default/holy tmux server or live roster is used.
@MainActor
@Suite(.serialized)
struct HolyWorkspaceClearLifecycleTests {
    @Test func clearReadoptAndDeleteRetainOnlyOwnedAttentionMetadata() throws {
        var savedSnapshot: HolyWorkspaceSnapshot?
        let fixture = try HolyHostsStoreFixture(saveWorkspace: { snapshot, _, _, _ in
            savedSnapshot = snapshot
        })
        defer { fixture.close() }
        var spec = HolySessionLaunchSpec.interactiveShell(title: "Attention round trip")
        spec.command = "/bin/sleep 60"
        spec.workingDirectory = fixture.directory.path
        spec.tmux = .init(socketName: fixture.socket, sessionName: "attention", createIfMissing: false)
        let session = try #require(fixture.store.createSession(with: spec))
        let seen = Date(timeIntervalSince1970: 2_000_000_000)
        let metadata = HolySessionAttentionMetadata(
            sessionID: session.id, lastSeenAt: seen,
            lastAgentFinishedAt: seen.addingTimeInterval(10),
            seenTrackingVersion: HolySessionAttentionMetadata.currentSeenTrackingVersion,
            lastUsedAt: seen.addingTimeInterval(-60),
            notificationTrackingVersion: HolySessionAttentionMetadata.currentNotificationTrackingVersion,
            notificationTrackingStartedAt: seen,
            lastNotifiedAuthoritativeEventID: "previous-notification", updatedAt: seen
        )
        fixture.store.applySessionStoreStateForTesting(.init(
            sessions: [session], savedTemplates: [], archivedSessions: [],
            selectedSessionID: nil, selectedArchivedSessionID: nil,
            attentionMetadata: [metadata]
        ))
        fixture.store.detachAllSessions()
        #expect(fixture.store.attentionMetadataBySessionID[session.id] == metadata)
        #expect(savedSnapshot?.attentionMetadata == [metadata])
        let archive = try #require(fixture.store.archivedSessions.first)
        #expect(fixture.store.attachRestoredArchivedSession(archiveID: archive.id, launchSpec: spec))
        #expect(fixture.store.sessions.first?.id == session.id)
        #expect(fixture.store.attentionMetadataBySessionID[session.id] == metadata)
        fixture.store.detachAllSessions()
        fixture.store.deleteArchives(withIDs: fixture.store.archivedSessions.map(\.id))
        #expect(fixture.store.attentionMetadataBySessionID.isEmpty)
        #expect(savedSnapshot?.attentionMetadata.isEmpty == true)
    }

    @Test func queuedMouseShapeAfterViewReleaseDoesNotDereferenceFreedView() async throws {
        let config = try TemporaryConfig("command = /bin/sleep 60\nshell-integration = none\nwindow-vsync = false\n")
        let ghostty = Ghostty.App(configPath: config.temporaryFile.path)
        let app = try #require(ghostty.app)

        // Keep only the C-surface owner. This deterministically opens the same
        // lifetime gap as Clear, without relying on main-queue scheduling luck.
        weak var callbackUserdata: Ghostty.SurfaceUserdata?
        var model: Ghostty.Surface? = try autoreleasepool {
            let view = Ghostty.SurfaceView(app)
            let surface = try #require(view.surface)
            let userdata = ghostty_surface_userdata(surface)
            callbackUserdata = view.callbackUserdata
            #expect(Ghostty.App.surfaceUserdata(from: userdata) === view)
            return view.surfaceModel
        }
        let surface = try #require(model?.unsafeCValue)
        #expect(Ghostty.App.surfaceUserdata(from: ghostty_surface_userdata(surface)) == nil)

        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_SURFACE
        target.target.surface = surface
        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_MOUSE_SHAPE
        action.action.mouse_shape = GHOSTTY_MOUSE_SHAPE_DEFAULT
        let handled = Ghostty.App.action(app, target: target, action: action)
        #expect(handled)
        Ghostty.App.closeSurface(ghostty_surface_userdata(surface), processAlive: false)
        #expect(Ghostty.App.surfaceUserdata(from: nil) == nil)

        model = nil
        // Let the real deferred destructor finish while its app is still alive.
        for _ in 0..<100 where callbackUserdata != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(callbackUserdata == nil)
        withExtendedLifetime(ghostty) {}
    }

    @Test(arguments: [false, true])
    func clearPopulatedStorePreservesKeyWorkspaceAndEmptyPane(quitAfterLastWindow: Bool) async throws {
        let config = try TemporaryConfig("""
        command = /bin/sleep 60
        shell-integration = none
        window-vsync = false
        quit-after-last-window-closed = \(quitAfterLastWindow)
        """)
        let ghostty = Ghostty.App(configPath: config.temporaryFile.path)
        _ = try #require(ghostty.app)
        var savedSnapshot: HolyWorkspaceSnapshot?
        let supervisor = HolySessionSupervisor(
            ghostty: ghostty,
            seedDefaultSession: false,
            saveWorkspace: { snapshot, _, _, _ in savedSnapshot = snapshot }
        )
        let store = HolyWorkspaceStore(sessionSupervisor: supervisor)
        let archiveURL = config.temporaryFile.deletingPathExtension().appendingPathExtension("sqlite3")
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: archiveURL.path + suffix)
            }
        }
        let controller = HolyWorkspaceWindowController(
            ghostty: ghostty,
            seedDefaultSession: false,
            workspaceStore: store,
            archiveDatabaseURL: archiveURL
        )
        let window = try #require(controller.window)
        let contentController = try #require(window.contentViewController)
        defer { window.close() }
        window.orderFront(nil)
        var spec = HolySessionLaunchSpec.interactiveShell(title: "Synthetic Clear regression")
        spec.command = "/bin/sleep 60"
        spec.workingDirectory = config.temporaryFile.deletingLastPathComponent().path
        for _ in 0..<3 {
            let created = autoreleasepool { store.createSession(with: spec) != nil }
            #expect(created)
        }
        let originalIDs = Set(store.sessions.map(\.id))
        #expect(originalIDs.count == 3)

        store.detachAllSessions()
        for _ in 0..<10 { await Task.yield() }
        #expect(store.sessions.isEmpty)
        #expect(store.selectedSession == nil)
        #expect(store.visiblePaneSessions.isEmpty)
        #expect(Set(store.archivedSessions.map(\.sourceSessionID)) == originalIDs)
        #expect(savedSnapshot?.sessions.isEmpty == true)
        #expect(window.isVisible)
        #expect(controller.window === window)
        #expect(window.contentViewController === contentController)
        // An inactive app cannot own the system key window. Clear's invariant
        // is that the same mounted workspace still accepts a first responder.
        let acceptsEmptyResponder = window.makeFirstResponder(nil)
        #expect(acceptsEmptyResponder)
        #expect(window.firstResponder === window)
        #expect(HolyWorkspaceWindowController.all.contains { $0 === controller })
        #expect(!AppDelegate.shouldAutomaticallyQuitAfterLastWindowClosed(configured: quitAfterLastWindow))

        // Clear is idempotent and the surviving workspace still accepts sessions.
        store.detachAllSessions()
        let created = store.createSession(with: spec) != nil
        #expect(created)
        #expect(store.sessions.count == 1)
        let acceptsResponderAfterReuse = window.makeFirstResponder(nil)
        #expect(acceptsResponderAfterReuse)
        #expect(window.firstResponder === window)
        store.detachAllSessions()
        for _ in 0..<10 { await Task.yield() }
        withExtendedLifetime(ghostty) {}
    }

    @Test func tmuxEnforcementAndSilentQuitLifecycle() throws {
        #expect(!AppDelegate.shouldConfirmQuit(isHolyBundle: true, ghosttyNeedsConfirm: true))
        #expect(AppDelegate.shouldConfirmQuit(isHolyBundle: false, ghosttyNeedsConfirm: true))
        #expect(!AppDelegate.shouldConfirmQuit(isHolyBundle: false, ghosttyNeedsConfirm: false))

        let draft = HolySessionDraft()
        #expect(draft.useTmuxBacking)
        #expect(draft.launchSpec.tmux != nil)

        let firstRealized = HolyTmuxCommandBuilder.realizedLaunchSpec(.interactiveTmuxShell(title: "Shell"))
        let secondRealized = HolyTmuxCommandBuilder.realizedLaunchSpec(firstRealized)
        #expect(firstRealized.tmux != nil)
        #expect(secondRealized.tmux == firstRealized.tmux)

        let spawnURL = try #require(URL(string: "holy-ghostty://spawn?runtime=shell"))
        #expect(HolyAutomationURLParser.launchSpec(from: spawnURL)?.tmux != nil)

        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let archiveURL = fixture.directory.appendingPathComponent("close.sqlite3")
        let controller = HolyWorkspaceWindowController(
            ghostty: fixture.host.ghostty,
            seedDefaultSession: false,
            workspaceStore: fixture.store,
            archiveDatabaseURL: archiveURL
        )
        let window = try #require(controller.window)
        window.orderFront(nil)
        var cloneConfig = Ghostty.SurfaceConfiguration()
        cloneConfig.workingDirectory = fixture.directory.path
        let cloned = try #require(fixture.store.createSession(from: cloneConfig))
        #expect(cloned.record.launchSpec.tmux != nil)
        #expect(fixture.store.sessions.count == 1)

        fixture.store.splitPaneRight(cloning: cloneConfig, from: cloned.id)
        #expect(fixture.store.sessions.count == 2)
        #expect(fixture.store.sessions.allSatisfy { $0.record.launchSpec.tmux != nil })

        let closeButton = try #require(window.standardWindowButton(.closeButton))
        window.performClose(closeButton)
        #expect(!window.isVisible)
        #expect(fixture.store.sessions.count == 2)
        #expect(HolyWorkspaceWindowController.all.isEmpty)
    }
}
