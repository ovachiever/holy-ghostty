import AppKit
import Testing
@testable import Ghostty

/// The workspace's bare-Command family (mn-edaa8d): ⌘B Board, ⌘L Library,
/// ⌘I Inbox, ⌘R Restore, ⌘N New Session, and ⌘W War Plan (mn-4e80f3; a
/// popup over the workspace since mn-64d75e).
/// The menu is read from the nib the test host loaded; synthetic key
/// equivalents go straight to the controller. No window is ordered and no
/// SwiftUI face is mounted, and the Board's commands go to a fixture
/// runner, so nothing here starts a board read, an index pass, or a GitHub
/// sweep.
@MainActor
@Suite(.serialized)
struct HolyWorkspaceShortcutTests {
    @Test func mainMenuCarriesTheBareCommandFamilyAndDropsTheRetiredChords() throws {
        let mainMenu = try #require(NSApp.mainMenu)
        let viewMenu = try #require(mainMenu.item(withTitle: "View")?.submenu)
        let sessionMenu = try #require(mainMenu.item(withTitle: "Session")?.submenu)
        let hostsMenu = try #require(mainMenu.item(withTitle: "Hosts")?.submenu)

        #expect(viewMenu.item(withTitle: "Archive Mode") == nil)
        let library = try #require(viewMenu.item(withTitle: "Library Mode"))
        let inbox = try #require(viewMenu.item(withTitle: "Inbox Panel"))
        let restore = try #require(viewMenu.item(withTitle: "Restore Sessions…"))
        let board = try #require(viewMenu.item(withTitle: "Board Mode"))
        let newSession = try #require(sessionMenu.item(withTitle: "New Session"))
        #expect(shortcut(of: library) == "⌘L")
        #expect(shortcut(of: inbox) == "⌘I")
        #expect(shortcut(of: restore) == "⌘R")
        #expect(shortcut(of: board) == "⌘B")
        #expect(shortcut(of: newSession) == "⌘N")

        // The face changed its name, not its wiring.
        #expect(library.action == #selector(HolyWorkspaceWindowController.toggleArchiveMode(_:)))
        #expect(inbox.action == #selector(HolyWorkspaceWindowController.toggleInboxPanel(_:)))
        #expect(restore.action == #selector(HolyWorkspaceWindowController.presentCrashRestore(_:)))

        let detach = try #require(sessionMenu.item(withTitle: "Detach From Roster"))
        let history = try #require(sessionMenu.item(withTitle: "Session History…"))
        let usage = try #require(sessionMenu.item(withTitle: "Claude Usage…"))
        let attach = try #require(hostsMenu.item(withTitle: "Attach…"))
        #expect(shortcut(of: detach) == "")
        #expect(shortcut(of: history) == "")
        #expect(shortcut(of: usage) == "")
        #expect(shortcut(of: attach) == "")

        // War Plan sits beside the Board it layers, wired to its own
        // action. At rest it shows no key: ⌘W is File ▸ Close's until a
        // workspace owns it (HolyWarPlanMenuKey).
        let titles = viewMenu.items.map(\.title)
        let warPlan = try #require(viewMenu.item(withTitle: "War Plan"))
        #expect(titles.firstIndex(of: "War Plan") == titles.firstIndex(of: "Board Mode").map { $0 + 1 })
        #expect(warPlan.action == #selector(HolyWorkspaceWindowController.toggleWarPlan(_:)))
        #expect(shortcut(of: warPlan) == "")
        // The name it had for a day is nowhere on the menu bar.
        #expect(viewMenu.item(withTitle: "Watchtower") == nil)
    }

    @Test func libraryAndInboxAnswerTheirBareCommandKeys() async throws {
        let fixture = try ShortcutFixture()
        defer { fixture.close() }
        let archive = fixture.controller.archiveModeStore

        #expect(!archive.isPresented)
        let opened = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("l", code: 37))
        #expect(opened)
        #expect(archive.isPresented)
        #expect(!fixture.controller.boardModeStore.isPresented)
        // Let the store finish reading its empty fixture database before the
        // fixture removes it.
        let settled = await holyHostsWait { archive.isLoading == false && archive.isIndexing == false }
        #expect(settled)
        let closed = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("l", code: 37))
        #expect(closed)
        #expect(!archive.isPresented)

        #expect(fixture.store.rightPanelSelection == nil)
        let shown = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("i", code: 34))
        #expect(shown)
        #expect(fixture.store.rightPanelSelection == .inbox)
        let hidden = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("i", code: 34))
        #expect(hidden)
        #expect(fixture.store.rightPanelSelection == nil)
    }

    @Test func retiredChordsNoLongerReachTheWorkspace() throws {
        let fixture = try ShortcutFixture()
        defer { fixture.close() }
        let shiftCommand: NSEvent.ModifierFlags = [.command, .shift]

        // ⌘P toggled the Inbox, ⇧⌘H opened Attach, ⇧⌘A opened the Archive.
        // The Archive chord goes last: an open face would answer the keys
        // after it and hide a chord that still worked.
        let inboxChord = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("p", code: 35))
        #expect(!inboxChord)
        #expect(fixture.store.rightPanelSelection == nil)

        let attachChord = fixture.controller.handleWorkspaceKeyEquivalent(
            try fixture.key("H", code: 4, flags: shiftCommand)
        )
        #expect(!attachChord)
        #expect(!fixture.store.remoteHostsPresented)

        // ⌘R is the Restore menu item's alone: the workspace passes it on,
        // and the item's action opens the Restore screen.
        let restoreKey = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("r", code: 15))
        #expect(!restoreKey)
        #expect(!fixture.store.restorePresented)
        fixture.controller.presentCrashRestore(nil)
        #expect(fixture.store.restorePresented)

        let archiveChord = fixture.controller.handleWorkspaceKeyEquivalent(
            try fixture.key("A", code: 0, flags: shiftCommand)
        )
        #expect(!archiveChord)
        #expect(!fixture.controller.archiveModeStore.isPresented)
    }

    @Test func bareCommandWDetachesNothingAndDetachStaysOnTheMenu() throws {
        let fixture = try ShortcutFixture()
        defer { fixture.close() }
        let session = try fixture.addSession()
        #expect(fixture.store.selectedSessionID == session.id)

        // No sheet: the workspace takes the key and the roster keeps its row.
        let held = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("w", code: 13))
        #expect(held)
        #expect(fixture.store.sessions.map(\.id) == [session.id])
        #expect(fixture.store.archivedSessions.isEmpty)
        #expect(fixture.store.selectedSessionID == session.id)
        // The key opened the War Plan popup, and no face under it; a second
        // press hands the terminal back.
        #expect(fixture.controller.boardModeStore.isWarPlanPresented)
        #expect(!fixture.controller.boardModeStore.isPresented)
        let left = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("w", code: 13))
        #expect(left)
        #expect(!fixture.controller.boardModeStore.isWarPlanPresented)
        #expect(fixture.store.sessions.map(\.id) == [session.id])

        // Detach From Roster lost its shortcut, not its action.
        fixture.controller.detachSelectedRosterSession(nil)
        #expect(fixture.store.sessions.isEmpty)
        #expect(fixture.store.archivedSessions.map(\.sourceSessionID) == [session.id])
    }

    @Test func bareCommandWOpensThePopupOverTheTerminalTheBoardAndTheLibraryAndLeavesEachAsItWas() async throws {
        let fixture = try ShortcutFixture()
        defer { fixture.close() }
        let board = fixture.controller.boardModeStore
        let archive = fixture.controller.archiveModeStore
        let window = try #require(fixture.controller.window as? HolyWorkspaceWindow)

        // Over the terminal: the popup opens and no face does.
        #expect(!board.isWarPlanPresented && !window.modeOwnsKeyboard)
        let opened = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("w", code: 13))
        #expect(opened)
        #expect(board.isWarPlanPresented && !board.isPresented && !archive.isPresented)
        // The popup is modal over the workspace: no pane takes the keyboard.
        #expect(window.modeOwnsKeyboard)
        // A held key repeats. One press is one toggle, and the repeat is
        // still the workspace's: it never falls through to File ▸ Close.
        let repeated = fixture.controller.handleWorkspaceKeyEquivalent(
            try fixture.key("w", code: 13, isARepeat: true)
        )
        #expect(repeated)
        #expect(board.isWarPlanPresented)
        let closed = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("w", code: 13))
        #expect(closed)
        #expect(!board.isWarPlanPresented && !board.isPresented && !window.modeOwnsKeyboard)

        // Over the Board: the Board stays, on the tab it was on.
        let boardKey = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("b", code: 11))
        #expect(boardKey)
        #expect(board.isPresented && board.selectedSheet == .board)
        board.selectSheet(.asks)
        let overBoard = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("w", code: 13))
        #expect(overBoard)
        #expect(board.isWarPlanPresented && board.isPresented && board.selectedSheet == .asks)
        // Escape closes the popup and only the popup.
        let escaped = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("\u{1B}", code: 53, flags: []))
        #expect(escaped)
        #expect(!board.isWarPlanPresented && board.isPresented && board.selectedSheet == .asks)
        #expect(window.modeOwnsKeyboard)
        fixture.controller.toggleBoardMode(nil)
        #expect(!board.isPresented)

        // Over the Library: the Library stays.
        let library = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("l", code: 37))
        #expect(library)
        #expect(archive.isPresented)
        let settled = await holyHostsWait { archive.isLoading == false && archive.isIndexing == false }
        #expect(settled)
        let overLibrary = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("w", code: 13))
        #expect(overLibrary)
        #expect(board.isWarPlanPresented && archive.isPresented && !board.isPresented)
        // The menu item and the key are one action.
        fixture.controller.toggleWarPlan(nil)
        #expect(!board.isWarPlanPresented && archive.isPresented)

        // File ▸ Close with the popup up closes the popup, and nothing else.
        fixture.controller.toggleWarPlan(nil)
        #expect(fixture.controller.closeSelectedSessionIfAvailable())
        #expect(!board.isWarPlanPresented && archive.isPresented)
        let leftLibrary = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("l", code: 37))
        #expect(leftLibrary && !archive.isPresented)
    }

    @Test func thePopupIsModalOverTheWorkspaceAndStepsAsideForAFaceAskedForByName() async throws {
        let fixture = try ShortcutFixture()
        defer { fixture.close() }
        let board = fixture.controller.boardModeStore
        let archive = fixture.controller.archiveModeStore
        let session = try fixture.addSession()
        fixture.controller.toggleWarPlan(nil)
        #expect(board.isWarPlanPresented)

        // Keys that kill, cycle or reassign the session the popup covers do
        // nothing while it is up, and stay the workspace's.
        let optionQ = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("q", code: 12, flags: .option))
        let deleteKey = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("\u{7F}", code: 51))
        let slot = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("1", code: 18))
        let cycle = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("\t", code: 48, flags: .control))
        let inbox = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("i", code: 34))
        #expect(optionQ && deleteKey && slot && cycle && inbox)
        #expect(fixture.store.sessions.map(\.id) == [session.id])
        #expect(fixture.store.archivedSessions.isEmpty)
        #expect(fixture.store.selectedSessionID == session.id)
        #expect(fixture.store.rightPanelSelection == nil)
        #expect(board.isWarPlanPresented)
        // ⌘F and ⌘K are the popup's search, not the Board's.
        let find = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("f", code: 3))
        let jump = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("k", code: 40))
        #expect(find && jump)
        #expect(board.warPlanSearchFocusRequest == 2 && board.grepFocusRequest == 0)
        // A key that is nobody's here goes on to the menu.
        let other = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("r", code: 15))
        #expect(!other && board.isWarPlanPresented)
        // The command palette does not open under the popup.
        fixture.controller.toggleCommandPalette()
        #expect(!fixture.store.commandPaletteIsShowing)

        // ⌘B and ⌘L ask for a face by name: the popup closes and the key
        // does what it always does.
        let boardKey = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("b", code: 11))
        #expect(boardKey)
        #expect(!board.isWarPlanPresented && board.isPresented)
        fixture.controller.toggleWarPlan(nil)
        let libraryKey = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("l", code: 37))
        #expect(libraryKey)
        #expect(!board.isWarPlanPresented && !board.isPresented && archive.isPresented)
        let settled = await holyHostsWait { archive.isLoading == false && archive.isIndexing == false }
        #expect(settled)
    }

    @Test func whileThePopupIsUpEachKeyHasOneMeaning() {
        typealias Controller = HolyWorkspaceWindowController
        let command: NSEvent.ModifierFlags = .command
        #expect(Controller.warPlanKey("w", keyCode: 13, flags: command) == .toggle)
        #expect(Controller.warPlanKey("\u{1B}", keyCode: 53, flags: []) == .close)
        #expect(Controller.warPlanKey("f", keyCode: 3, flags: command) == .search)
        #expect(Controller.warPlanKey("k", keyCode: 40, flags: command) == .search)
        #expect(Controller.warPlanKey("b", keyCode: 11, flags: command) == .leaveForFace)
        #expect(Controller.warPlanKey("l", keyCode: 37, flags: command) == .leaveForFace)
        // The session keys: kill, cycle both ways, slots, tmux kill, inbox.
        #expect(Controller.warPlanKey("\u{7F}", keyCode: 51, flags: command) == .swallow)
        #expect(Controller.warPlanKey("\t", keyCode: 48, flags: .control) == .swallow)
        #expect(Controller.warPlanKey("\t", keyCode: 48, flags: [.control, .shift]) == .swallow)
        #expect(Controller.warPlanKey("1", keyCode: 18, flags: command) == .swallow)
        #expect(Controller.warPlanKey("q", keyCode: 12, flags: .option) == .swallow)
        #expect(Controller.warPlanKey("i", keyCode: 34, flags: command) == .swallow)
        // Everything else is the menu's or a field's: copy and paste, the
        // Restore item, ⇧⌘W, plain Tab, plain typing, a modified Escape.
        #expect(Controller.warPlanKey("c", keyCode: 8, flags: command) == .pass)
        #expect(Controller.warPlanKey("v", keyCode: 9, flags: command) == .pass)
        #expect(Controller.warPlanKey("r", keyCode: 15, flags: command) == .pass)
        #expect(Controller.warPlanKey("w", keyCode: 13, flags: [.command, .shift]) == .pass)
        #expect(Controller.warPlanKey("0", keyCode: 29, flags: command) == .pass)
        #expect(Controller.warPlanKey("\t", keyCode: 48, flags: []) == .pass)
        #expect(Controller.warPlanKey("c", keyCode: 8, flags: []) == .pass)
        #expect(Controller.warPlanKey("\u{1B}", keyCode: 53, flags: .shift) == .pass)
    }

    @Test func thePopupTakesTheKeyboardFromWhatIsUnderItAndHandsItBack() throws {
        let fixture = try ShortcutFixture()
        defer { fixture.close() }
        let board = fixture.controller.boardModeStore
        let window = try #require(fixture.controller.window as? HolyWorkspaceWindow)
        let nowhere = HolyMannaBoardContext(boardRoot: nil, remoteHost: nil)

        // What can be given the keyboard back: a view of this window that
        // is not a terminal pane; a field editor stands for its field.
        let field = ShortcutSearchField(string: "search")
        let editor = NSTextView()
        editor.isFieldEditor = true
        editor.delegate = field
        #expect(HolyWorkspaceWindow.restorableResponder(nil, in: window) == nil)
        #expect(HolyWorkspaceWindow.restorableResponder(window, in: window) == nil)
        #expect(HolyWorkspaceWindow.restorableResponder(field, in: window) === field)
        #expect(HolyWorkspaceWindow.restorableResponder(editor, in: window) === field)

        // A face's search field holds the keyboard; the popup opens over it.
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        field.frame = NSRect(x: 10, y: 10, width: 200, height: 24)
        host.addSubview(field)
        window.contentView = host
        board.present(context: nowhere)
        #expect(window.makeFirstResponder(field))
        #expect(Self.holdsKeyboard(field, in: window))
        board.presentWarPlan(context: nowhere)
        // Nothing typed at the popup lands in the field behind it.
        #expect(window.firstResponder === window)
        #expect(window.modeOwnsKeyboard)
        // Closed, with the face still up: the field has the keyboard again.
        board.dismissWarPlan()
        #expect(Self.holdsKeyboard(field, in: window))
        #expect(window.modeOwnsKeyboard)

        // The Board's row copy is the Board's: not offered under the popup.
        board.presentWarPlan(context: nowhere)
        let copy = NSMenuItem(title: "Copy", action: #selector(HolyWorkspaceWindow.copy(_:)), keyEquivalent: "c")
        #expect(!window.validateMenuItem(copy))
        board.dismissWarPlan()
        board.dismiss()
        #expect(!window.modeOwnsKeyboard)
    }

    /// True when `field`, or the editor editing it, is the first responder.
    private static func holdsKeyboard(_ field: NSTextField, in window: NSWindow) -> Bool {
        window.firstResponder === field
            || ((window.firstResponder as? NSTextView)?.delegate as? NSTextField) === field
    }

    @Test func warPlanKeyIsBareCommandWAndYieldsToASheet() {
        typealias Controller = HolyWorkspaceWindowController
        #expect(Controller.holdsWarPlanKey("w", flags: .command, sheetAttached: false))
        // A presented sheet keeps the key: the workspace passes it on.
        #expect(!Controller.holdsWarPlanKey("w", flags: .command, sheetAttached: true))
        // ⇧⌘W (Close Window), other chords and plain typing are not held.
        #expect(!Controller.holdsWarPlanKey("w", flags: [.command, .shift], sheetAttached: false))
        #expect(!Controller.holdsWarPlanKey("w", flags: [.command, .control], sheetAttached: false))
        #expect(!Controller.holdsWarPlanKey("w", flags: [.command, .option], sheetAttached: false))
        #expect(!Controller.holdsWarPlanKey("w", flags: [], sheetAttached: false))
        #expect(!Controller.holdsWarPlanKey("q", flags: .command, sheetAttached: false))
    }

    @Test func slotKeysKeepTheirWorkspaceMeaning() throws {
        let fixture = try ShortcutFixture()
        defer { fixture.close() }
        let session = try fixture.addSession()

        let assigned = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("1", code: 18))
        #expect(assigned)
        #expect(fixture.store.sessions.map(\.id) == [session.id])
        // A digit past the slot count is not the workspace's key.
        let beyond = fixture.controller.handleWorkspaceKeyEquivalent(try fixture.key("0", code: 29))
        #expect(!beyond)
    }

    private func shortcut(of item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        let mask = item.keyEquivalentModifierMask
        var glyphs = ""
        if mask.contains(.control) { glyphs += "⌃" }
        if mask.contains(.option) { glyphs += "⌥" }
        if mask.contains(.shift) { glyphs += "⇧" }
        if mask.contains(.command) { glyphs += "⌘" }
        return glyphs + item.keyEquivalent.uppercased()
    }
}

/// A text field that says in Swift what every text field is at run time:
/// the delegate of the editor that edits it.
private final class ShortcutSearchField: NSTextField, NSTextViewDelegate {}

@MainActor
private final class ShortcutFixture {
    let hosts: HolyHostsStoreFixture
    let controller: HolyWorkspaceWindowController
    var store: HolyWorkspaceStore { hosts.store }

    init() throws {
        hosts = try HolyHostsStoreFixture()
        controller = HolyWorkspaceWindowController(
            ghostty: hosts.host.ghostty,
            seedDefaultSession: false,
            workspaceStore: hosts.store,
            archiveDatabaseURL: hosts.directory.appendingPathComponent("archive.sqlite"),
            // No provider: opening the Library reads the fixture database
            // and never the operator's own history.
            archiveRegistry: .init(providers: []),
            // No process: the Board's commands answer from a fixture, and
            // an estate nobody registered is what War Plan opens over.
            boardClient: HolyMannaBoardClient(
                identityStore: .init(fileURL: hosts.directory.appendingPathComponent("manna-actor.json"))
            ) { _, _ in
                .init(stdout: #"{"success":false,"error":"No boards are registered in this fixture."}"#,
                      stderr: "", exitCode: 1)
            },
            frameAutosaveName: nil
        )
        // The handler under test needs no view. Unmounting the root keeps the
        // Library and Inbox faces, and the work they start on appearing, out
        // of this run.
        controller.window?.contentViewController = nil
    }

    func addSession() throws -> HolySession {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Shortcut Fixture Shell")
        spec.transport = .local
        spec.tmux = .init(socketName: hosts.socket, sessionName: "fixture-shortcut", createIfMissing: false)
        let profile = HolyLaunchProfile(name: "Local Mac", sourceKind: .localDefault, launchSpec: spec)
        store.setLaunchProfilesForTesting([profile], defaultProfileID: profile.id)
        controller.createNewDefaultSession(nil)
        return try #require(store.sessions.first)
    }

    func key(
        _ characters: String,
        code: UInt16,
        flags: NSEvent.ModifierFlags = .command,
        isARepeat: Bool = false
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1,
            windowNumber: controller.window?.windowNumber ?? 0, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: isARepeat, keyCode: code
        ))
    }

    func close() {
        controller.boardModeStore.dismissWarPlan()
        controller.boardModeStore.dismiss()
        controller.archiveModeStore.dismiss()
        controller.window?.close()
        HolyWorkspaceWindowController.release(controller)
        hosts.close()
    }
}
