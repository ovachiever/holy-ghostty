import AppKit
import SwiftUI
import Testing
@testable import Ghostty

/// App-hosted: compile in the no-launch lane, execute at coordinated acceptance.
/// Store fixtures use disposable sleeping terminals and absent, unique tmux
/// sockets. Transport construction tests do not connect to any SSH host.
@MainActor
@Suite(.serialized)
struct HolyRosterInstantKillTests {
    @Test func indicatorsSwapOnlyWithCommandOverRosterAndRestoreOnRelease() async {
        let hosting = NSHostingView(rootView: indicator(command: false, hover: true))
        hosting.frame = NSRect(x: 0, y: 0, width: 18, height: 18)
        for (command, hover, expected) in [
            (false, true, false), (true, false, false), (true, true, true),
            (false, true, false), (true, true, true), (true, false, false),
        ] {
            hosting.rootView = indicator(command: command, hover: hover)
            hosting.layoutSubtreeIfNeeded()
            await Task.yield()
            #expect(!killButtons(in: hosting).isEmpty == expected)
            #expect(hosting.frame.size == NSSize(width: 18, height: 18))
        }
    }

    @Test func commandClickKillsWithoutSelectingVictimOrPresentingSheet() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let victim = try fixture.add("Alpha")
        let selected = try fixture.add("Beta")
        let button = HolyRosterKillButtonView()
        button.onKill = { _ in fixture.store.killSessionFromRoster(victim) }
        fixture.window.contentView?.addSubview(button)
        let responder = fixture.window.firstResponder

        button.mouseDown(with: try mouseEvent(in: fixture.window, flags: .command))

        #expect(!fixture.store.sessions.contains { $0.id == victim.id })
        #expect(fixture.store.selectedSessionID == selected.id)
        #expect(fixture.window.firstResponder === responder)
        #expect(fixture.window.attachedSheet == nil)
        #expect(fixture.store.tmuxSessionTerminationError == nil)
        #expect(fixture.store.archivedSessions.contains { $0.sourceSessionID == victim.id })
    }

    @Test func staleXAfterCommandReleaseAndDisabledXNeverKill() throws {
        // This handler reads only the event's flags and the button's enabled
        // state. An unrelated NSWindow.close can terminate the app-hosted test
        // runner; no window lifecycle belongs in this control-state test.
        let button = HolyRosterKillButtonView()
        var kills = 0
        button.onKill = { _ in kills += 1 }
        button.mouseDown(with: try mouseEvent(flags: []))
        #expect(kills == 0)
        button.isEnabled = false
        button.mouseDown(with: try mouseEvent(flags: .command))
        #expect(kills == 0)
        button.isEnabled = true
        button.mouseDown(with: try mouseEvent(flags: .command))
        #expect(kills == 1, "The same event path must still accept an enabled Command-click")
    }

    @Test(arguments: HolyRosterLayout.allCases)
    func commandDeleteChainsInDisplayedOrder(layout: HolyRosterLayout) throws {
        let previousLayout = UserDefaults.standard.object(forKey: HolyRosterLayout.defaultsKey)
        UserDefaults.standard.set(layout.rawValue, forKey: HolyRosterLayout.defaultsKey)
        defer { UserDefaults.standard.set(previousLayout, forKey: HolyRosterLayout.defaultsKey) }
        let fixture = try Fixture()
        defer { fixture.close() }
        // Creation order deliberately disagrees with the rendered order.
        _ = try fixture.add("Charlie")
        _ = try fixture.add("Alpha", pinned: true)
        _ = try fixture.add("Bravo", pinned: true)
        let ordered = HolyRosterSections(store: fixture.store, layout: layout).sections.flatMap(\.sessions)
        let ids = ordered.map(\.id)
        #expect(ids.count == 3)
        fixture.store.selectSession(ids[1])

        #expect(fixture.controller.handleWorkspaceKeyEquivalent(try deleteEvent(in: fixture.window)))
        #expect(fixture.store.selectedSessionID == ids[2])
        #expect(fixture.window.attachedSheet == nil)
        #expect(fixture.controller.handleWorkspaceKeyEquivalent(try deleteEvent(in: fixture.window)))
        #expect(fixture.store.selectedSessionID == ids[0])
        #expect(fixture.controller.handleWorkspaceKeyEquivalent(try deleteEvent(in: fixture.window)))
        #expect(fixture.store.sessions.isEmpty)
        #expect(fixture.store.selectedSessionID == nil)
        #expect(fixture.store.archivedSessions.count == 3)
    }

    @Test func commandDeletePreservesTextEditingAndIgnoresKeyRepeat() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        _ = try fixture.add("Alpha")
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 24))
        fixture.window.contentView?.addSubview(field)
        #expect(fixture.window.makeFirstResponder(field))
        #expect(!fixture.controller.handleWorkspaceKeyEquivalent(try deleteEvent(in: fixture.window)))
        #expect(fixture.store.sessions.count == 1)
        fixture.window.makeFirstResponder(nil)
        #expect(fixture.controller.handleWorkspaceKeyEquivalent(try deleteEvent(in: fixture.window, repeatKey: true)))
        #expect(fixture.store.sessions.count == 1)
        #expect(!fixture.controller.handleWorkspaceKeyEquivalent(try deleteEvent(in: fixture.window, flags: [])))
        #expect(fixture.store.sessions.count == 1)
    }

    @Test func pendingAdoptedKillDeduplicatesAndFailureStaysInlineThenRetries() async throws {
        var identities: [HolyTmuxLiveIdentity] = []
        var fail = true
        let fixture = try Fixture { identity in
            identities.append(identity)
            if fail {
                return .failure(.init(
                    stage: .connect, socketName: identity.socketName, target: "=\(identity.sessionName)",
                    stderr: "Transport unavailable", underlyingDescription: nil
                ))
            }
            return .success(.alreadyAbsent)
        }
        defer { fixture.close() }
        let session = try fixture.add("Adopted", tmux: true)
        fixture.store.killSessionFromRoster(session)
        fixture.store.killSessionFromRoster(session)
        #expect(fixture.store.pendingRosterKills.contains(session.id))
        await waitForKills(in: fixture.store)
        #expect(identities.count == 1)
        #expect(identities.first?.sessionName == session.record.launchSpec.tmux?.sessionName)
        #expect(identities.first?.socketName == session.record.launchSpec.tmux?.socketName)
        #expect(fixture.store.sessions.count == 1)
        #expect(fixture.store.selectedSessionID == session.id)
        #expect(fixture.store.rosterKillErrors[session.id]?.contains("Transport unavailable") == true)
        #expect(fixture.store.tmuxSessionTerminationError == nil)
        #expect(fixture.window.attachedSheet == nil)

        fail = false
        fixture.store.killSessionFromRoster(session)
        #expect(fixture.store.rosterKillErrors[session.id] == nil)
        await waitForKills(in: fixture.store)
        #expect(identities.count == 2)
        #expect(fixture.store.sessions.isEmpty)
        #expect(fixture.store.archivedSessions.count == 1)
    }

    @Test func remoteKillIdentityRetainsTransportAndCannotRenderLegacySSH() throws {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Remote")
        spec.transport = .init(kind: .ssh, hostLabel: "Studio", sshDestination: "operator@example-host")
        spec.tmux = .init(socketName: "custom-socket", sessionName: "adopted-worker", createIfMissing: false)
        #expect(HolyTmuxLiveIdentity(exactLaunchSpec: spec) == nil, "A remote name alone cannot authorize a kill")
        spec.tmux?.observedIdentity = .init(socket: "custom-socket", serverEpoch: String(repeating: "a", count: 64),
                                          sessionID: "$42", created: "10")
        let identity = try #require(HolyTmuxLiveIdentity(exactLaunchSpec: spec))
        let command = HolyTmuxLifecycleCommand.killCommand(for: identity)
        #expect(identity.transport.sshDestination == "operator@example-host")
        #expect(identity.socketName == "custom-socket")
        #expect(HolyTmuxLifecycleCommand.exactTarget(for: identity) == "=adopted-worker")
        #expect(command.executablePath == "/usr/bin/false")
        #expect(command.arguments.isEmpty)
    }

    @Test func remoteRowWithoutTmuxIdentityFailsInlineWithoutDetaching() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        // A malformed legacy spec must never turn remote kill into detach.
        var spec = HolySessionLaunchSpec.interactiveShell(title: "Incomplete remote")
        spec.transport = .init(kind: .ssh, hostLabel: "Studio", sshDestination: "operator@example-host")
        spec.command = "/bin/sleep 60"
        let session = try #require(fixture.store.createSession(with: spec))
        fixture.store.killSessionFromRoster(session)
        #expect(fixture.store.sessions.contains { $0.id == session.id })
        #expect(fixture.store.archivedSessions.isEmpty)
        #expect(fixture.store.rosterKillErrors[session.id]?.contains("identity is missing") == true)
        #expect(fixture.store.tmuxSessionTerminationError == nil)
        #expect(fixture.window.attachedSheet == nil)
    }

    @Test func windowResignAndModifierReleaseClearCommand() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.store.rosterCommandHeld = true
        fixture.controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        #expect(!fixture.store.rosterCommandHeld)
        fixture.store.rosterCommandHeld = true
        let release = try #require(NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: [], timestamp: 1,
            windowNumber: fixture.window.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: 0x37
        ))
        fixture.controller.updateRosterModifiers(release)
        #expect(!fixture.store.rosterCommandHeld)
    }

    // MARK: mn-0415e6 — focus stays put, close is instant, no neighbor kills

    @Test func killingAnUnselectedRowNeverMovesSelectionOrFocus() async throws {
        let gate = KillGate()
        let fixture = try Fixture { _ in
            await gate.wait()
            return .success(.killed)
        }
        defer { fixture.close() }
        let victim = try fixture.add("Victim", tmux: true)
        let reader = try fixture.add("Reader")
        #expect(fixture.store.selectedSessionID == reader.id)
        // A new window hands first responder to its hosting view over its
        // first run-loop turns; measure focus only once that has settled, so
        // a change below can only come from the kill.
        let responder = await settledFirstResponder(of: fixture.window)

        fixture.store.killSessionFromRoster(victim)

        #expect(fixture.store.pendingRosterKills.contains(victim.id))
        #expect(fixture.store.selectedSessionID == reader.id)
        gate.release()
        await waitForKills(in: fixture.store)
        #expect(!fixture.store.sessions.contains { $0.id == victim.id })
        #expect(fixture.store.archivedSessions.contains { $0.sourceSessionID == victim.id })
        #expect(fixture.store.selectedSessionID == reader.id)
        #expect(fixture.window.firstResponder === responder)
    }

    @Test(arguments: HolyRosterLayout.allCases)
    func killingTheSelectedRowStillSelectsItsRosterSuccessor(layout: HolyRosterLayout) async throws {
        let previousLayout = UserDefaults.standard.object(forKey: HolyRosterLayout.defaultsKey)
        UserDefaults.standard.set(layout.rawValue, forKey: HolyRosterLayout.defaultsKey)
        defer { UserDefaults.standard.set(previousLayout, forKey: HolyRosterLayout.defaultsKey) }
        let gate = KillGate()
        let fixture = try Fixture { _ in
            await gate.wait()
            return .success(.killed)
        }
        defer { fixture.close() }
        _ = try fixture.add("Charlie", tmux: true)
        _ = try fixture.add("Alpha", pinned: true, tmux: true)
        _ = try fixture.add("Bravo", tmux: true)
        let ids = renderedIDs(fixture.store, layout: layout)
        #expect(ids.count == 3)
        let victim = try #require(fixture.store.session(withID: ids[1]))
        fixture.store.selectSession(victim.id)

        fixture.store.killSessionFromRoster(victim)
        #expect(!renderedIDs(fixture.store, layout: layout).contains(victim.id))
        gate.release()
        await waitForKills(in: fixture.store)

        #expect(fixture.store.selectedSessionID == ids[2])
    }

    @Test func pendingKillHidesAtOnceThenFinalizesOrReturnsInPlaceWithItsError() async throws {
        let gate = KillGate()
        var fail = true
        let fixture = try Fixture { identity in
            await gate.wait()
            if fail {
                return .failure(.init(
                    stage: .connect, socketName: identity.socketName, target: "=\(identity.sessionName)",
                    stderr: "Transport unavailable", underlyingDescription: nil
                ))
            }
            return .success(.killed)
        }
        defer { fixture.close() }
        _ = try fixture.add("Alpha")
        let victim = try fixture.add("Bravo", tmux: true)
        let reader = try fixture.add("Charlie")
        let before = renderedIDs(fixture.store)

        fixture.store.killSessionFromRoster(victim)
        #expect(!renderedIDs(fixture.store).contains(victim.id), "The row leaves on the click, not after the round-trip")
        #expect(fixture.store.sessions.contains { $0.id == victim.id }, "The session is held until the kill resolves")
        gate.release()
        await waitForKills(in: fixture.store)

        #expect(renderedIDs(fixture.store) == before, "A failed kill returns the row to its own place")
        #expect(fixture.store.rosterKillErrors[victim.id]?.contains("Transport unavailable") == true)
        #expect(fixture.store.selectedSessionID == reader.id)
        #expect(fixture.store.archivedSessions.isEmpty)

        fail = false
        gate.reset()
        fixture.store.killSessionFromRoster(victim)
        #expect(!renderedIDs(fixture.store).contains(victim.id))
        gate.release()
        await waitForKills(in: fixture.store)
        #expect(!fixture.store.sessions.contains { $0.id == victim.id })
        #expect(fixture.store.rosterKillErrors[victim.id] == nil)
        #expect(fixture.store.archivedSessions.contains { $0.sourceSessionID == victim.id })
        #expect(fixture.store.selectedSessionID == reader.id)
    }

    @Test func repeatedCommandClickAtAnUnmovedPointerNeverKillsTheRowThatSlidUp() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let first = try fixture.add("First")
        let second = try fixture.add("Second")
        let third = try fixture.add("Third")
        let reader = try fixture.add("Reader")
        let window = fixture.window.windowNumber
        let spot = CGPoint(x: 18, y: 120)
        let elsewhere = CGPoint(x: 18, y: 150)
        let start: TimeInterval = 1000
        func click(_ point: CGPoint, after seconds: TimeInterval) -> HolyRosterKillClick {
            .init(windowNumber: window, locationInWindow: point, timestamp: start + seconds)
        }
        func alive(_ session: HolySession) -> Bool {
            fixture.store.sessions.contains { $0.id == session.id }
        }

        fixture.store.killSessionFromRoster(first, click: click(spot, after: 0))
        #expect(!alive(first))
        // The neighbor is now under the same pointer; the second press of a
        // double-click must not take it.
        fixture.store.killSessionFromRoster(second, click: click(spot, after: 0.1))
        #expect(alive(second))
        // A deliberate move to another row kills at once.
        fixture.store.killSessionFromRoster(third, click: click(elsewhere, after: 0.15))
        #expect(!alive(third))
        // Same point again after the cooldown: deliberate, so it kills.
        fixture.store.killSessionFromRoster(
            second, click: click(elsewhere, after: 0.15 + HolyRosterKillClick.collapseCooldown * 2)
        )
        #expect(!alive(second))
        #expect(fixture.store.selectedSessionID == reader.id)
        #expect(fixture.store.archivedSessions.count == 3)
    }

    @Test func archivingABackgroundRowKeepsTheZoomedPane() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let left = try fixture.add("Left")
        let right = try fixture.add("Right")
        let background = try fixture.add("Background")
        fixture.store.assignSession(left.id, toSlot: 1)
        fixture.store.assignSession(right.id, toSlot: 2)
        fixture.store.maximize(left.id)
        #expect(fixture.store.soloSessionID == left.id)

        fixture.store.killSessionFromRoster(background)
        #expect(fixture.store.soloSessionID == left.id)
        #expect(fixture.store.selectedSessionID == left.id)
        #expect(fixture.store.normalizedPaneLayout.slot(for: right.id) == 2)

        fixture.store.close(right)
        #expect(fixture.store.soloSessionID == left.id)
        #expect(fixture.store.selectedSessionID == left.id)
    }

    @Test func commandClickTargetIsWiderThanTheOrbAndReadsTheLiveClick() async throws {
        let hosting = NSHostingView(rootView: indicator(command: false, hover: false))
        hosting.frame = NSRect(x: 0, y: 0, width: 18, height: 18)
        hosting.layoutSubtreeIfNeeded()
        await Task.yield()
        let zone = try #require(killZones(in: hosting).first)
        let frame = hosting.convert(zone.bounds, from: zone)
        let side = HolyRosterIndicator.commandKillTargetSide
        #expect(frame.size == NSSize(width: side, height: side))
        #expect(abs(frame.midX - 9) < 0.5 && abs(frame.midY - 9) < 0.5)

        // Two points beyond the orb's edge, with no X drawn: still a kill.
        let nearMiss = zone.superview.map { $0.convert(NSPoint(x: frame.minX + 2, y: frame.midY), from: hosting) }
        let point = try #require(nearMiss)
        #expect(zone.claims(point, event: try mouseEvent(flags: .command)))
        #expect(!zone.claims(point, event: try mouseEvent(flags: [])), "A plain click falls through to select")
        #expect(!zone.claims(point, event: try mouseEvent(flags: [.command, .control])), "Control-click is the menu")

        var kills = 0
        zone.onKill = { event in
            #expect(event != nil)
            kills += 1
        }
        zone.mouseDown(with: try mouseEvent(flags: []))
        #expect(kills == 0)
        zone.mouseDown(with: try mouseEvent(flags: .command))
        #expect(kills == 1)
        zone.isEnabled = false
        zone.mouseDown(with: try mouseEvent(flags: .command))
        #expect(kills == 1, "A pending kill cannot be asked twice")
    }

    @Test func commandStateFollowsTheClickBeforeTheRenderedFlag() throws {
        #expect(HolyRosterCommandClick.isCommandHeld(event: try mouseEvent(flags: .command), rendered: false))
        #expect(!HolyRosterCommandClick.isCommandHeld(event: try mouseEvent(flags: []), rendered: true))
        #expect(HolyRosterCommandClick.isCommandHeld(event: nil, rendered: true))
        #expect(!HolyRosterCommandClick.isCommandHeld(event: nil, rendered: false))
    }

    @Test func fixtureTeardownDrainsSurfacesBeforeTheNextFixture() async throws {
        weak var retiredUserdata: Ghostty.SurfaceUserdata?
        let host = try RosterTestHost.shared.get()
        try autoreleasepool {
            let fixture = try Fixture()
            defer { fixture.close() }
            let session = try fixture.add("Retiring fixture")
            retiredUserdata = session.surfaceView.callbackUserdata
        }
        for _ in 0..<100 where retiredUserdata != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(retiredUserdata == nil)
        let next = try Fixture()
        defer { next.close() }
        #expect(next.ghostty === host.ghostty)
        let session = try next.add("Next fixture")
        #expect(session.surfaceView.surface != nil)
    }

    private func indicator(command: Bool, hover: Bool) -> HolyRosterIndicator {
        HolyRosterIndicator(
            attention: .init(kind: .inactive, symbolName: "circle.fill", title: "Inactive", detail: nil,
                             isProminent: false, becameAvailableAt: nil),
            commandHeld: command, pointerInRoster: hover, killPending: false,
            sessionTitle: "Fixture", onKill: { _ in }
        )
    }

    private func settledFirstResponder(of window: NSWindow) async -> NSResponder? {
        var current = window.firstResponder
        var unchangedTurns = 0
        for _ in 0..<100 where unchangedTurns < 5 {
            try? await Task.sleep(for: .milliseconds(10))
            let next = window.firstResponder
            unchangedTurns = next === current ? unchangedTurns + 1 : 0
            current = next
        }
        return current
    }

    private func renderedIDs(_ store: HolyWorkspaceStore, layout: HolyRosterLayout = .classic) -> [UUID] {
        HolyRosterSections(store: store, layout: layout).sections.flatMap { $0.sessions.map(\.id) }
    }

    private func killZones(in view: NSView) -> [HolyRosterCommandKillZoneView] {
        if let zone = view as? HolyRosterCommandKillZoneView { return [zone] }
        return view.subviews.flatMap { killZones(in: $0) }
    }

    private func killButtons(in view: NSView) -> [HolyRosterKillButtonView] {
        if let button = view as? HolyRosterKillButtonView { return [button] }
        return view.subviews.flatMap { killButtons(in: $0) }
    }

    private func mouseEvent(in window: NSWindow? = nil, flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: flags, timestamp: 1,
            windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
    }

    private func deleteEvent(
        in window: NSWindow, flags: NSEvent.ModifierFlags = .command, repeatKey: Bool = false
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1,
            windowNumber: window.windowNumber, context: nil, characters: "\u{7f}",
            charactersIgnoringModifiers: "\u{7f}", isARepeat: repeatKey, keyCode: 51
        ))
    }

    private func waitForKills(in store: HolyWorkspaceStore) async {
        for _ in 0..<100 where !store.pendingRosterKills.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.pendingRosterKills.isEmpty)
    }
}

/// Holds a fake kill open so a test can observe the pending state.
@MainActor
private final class KillGate {
    private var released = false

    func release() { released = true }
    func reset() { released = false }

    func wait() async {
        while !released {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

@MainActor
private final class RosterTestHost {
    static let shared = Result { try RosterTestHost() }
    let config: TemporaryConfig
    let ghostty: Ghostty.App

    private init() throws {
        config = try TemporaryConfig("command = /bin/sleep 60\nshell-integration = none\nwindow-vsync = false\n")
        ghostty = Ghostty.App(configPath: config.temporaryFile.path)
        _ = try #require(ghostty.app)
    }
}

@MainActor
private final class Fixture {
    let config: TemporaryConfig
    let ghostty: Ghostty.App
    let store: HolyWorkspaceStore
    let controller: HolyWorkspaceWindowController
    let archiveURL: URL
    var window: NSWindow { controller.window! }

    init(
        killer: @escaping (HolyTmuxLiveIdentity) async -> Result<HolyTmuxKillOutcome, HolyTmuxLifecycleFailure> = { _ in
            .success(.killed)
        }
    ) throws {
        // Surface.deinit queues ghostty_surface_free on the main actor. Keep
        // its owning core alive after synchronous fixture teardown returns.
        let host = try RosterTestHost.shared.get()
        config = host.config
        ghostty = host.ghostty
        let supervisor = HolySessionSupervisor(ghostty: ghostty, seedDefaultSession: false, saveWorkspace: { _, _, _, _ in })
        store = HolyWorkspaceStore(sessionSupervisor: supervisor, tmuxSessionKiller: killer)
        archiveURL = config.temporaryFile.deletingLastPathComponent()
            .appendingPathComponent("roster-fixture-\(UUID()).sqlite3")
        controller = HolyWorkspaceWindowController(
            ghostty: ghostty, seedDefaultSession: false, workspaceStore: store, archiveDatabaseURL: archiveURL
        )
    }

    func add(_ title: String, pinned: Bool = false, tmux: Bool = false) throws -> HolySession {
        var spec = HolySessionLaunchSpec.interactiveShell(title: title)
        spec.command = "/bin/sleep 60"
        spec.isFocused = pinned
        if tmux {
            spec.tmux = .init(
                socketName: "holy-roster-test-\(UUID().uuidString.lowercased())",
                sessionName: "adopted-fixture", createIfMissing: false
            )
        }
        return try #require(store.createSession(with: spec))
    }

    func close() {
        store.detachAllSessions()
        window.close()
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: archiveURL.path + suffix)
        }
    }
}
