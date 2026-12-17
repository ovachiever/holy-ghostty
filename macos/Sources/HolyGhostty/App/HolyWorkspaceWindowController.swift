import AppKit
import Combine
import OSLog
import SwiftUI
import GhosttyKit

private enum HolyWorkspaceKeyCode {
    static let tab: UInt16 = 48
    static let delete: UInt16 = 51
    static let escape: UInt16 = 53
}

@MainActor
final class HolyWorkspaceWindow: NSWindow {
    enum Mode: CaseIterable {
        case board
        case archive
        /// The War Plan popup. It floats over the other two and over the
        /// terminal, and is modal over all of them while it is up.
        case warPlan
    }

    weak var holyWorkspaceController: HolyWorkspaceWindowController?
    private var presentedModes: Set<Mode> = []
    /// What held the keyboard under the popup, to hand it back.
    private weak var responderUnderWarPlan: NSResponder?
    var terminalResponder: (() -> Ghostty.SurfaceView?)?
    var boardCopyText: (() -> String?)?
    var copyPasteboard: NSPasteboard = .general

    var modeOwnsKeyboard: Bool { !presentedModes.isEmpty }

    /// The stores call this synchronously, before SwiftUI removes the pane.
    /// Reject delayed terminal focus requests before AppKit resigns an editor.
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if modeOwnsKeyboard, responder is Ghostty.SurfaceView { return false }
        return super.makeFirstResponder(responder)
    }

    func setMode(_ mode: Mode, presented: Bool) {
        if presented {
            guard presentedModes.insert(mode).inserted else { return }
            if mode == .warPlan {
                // Whatever is underneath gives up the keyboard, so nothing
                // typed at the popup lands in a pane or a search field
                // behind it. A face's editor is remembered and gets it back.
                responderUnderWarPlan = Self.restorableResponder(firstResponder, in: self)
                _ = makeFirstResponder(nil)
            } else if firstResponder is Ghostty.SurfaceView {
                _ = makeFirstResponder(nil)
            }
        } else {
            guard presentedModes.remove(mode) != nil else { return }
            if mode == .warPlan {
                let underneath = responderUnderWarPlan
                responderUnderWarPlan = nil
                if modeOwnsKeyboard {
                    // The Board or the Library is still up: its editor, if
                    // one had the keyboard, has it again.
                    if let view = underneath as? NSView, view.window === self, attachedSheet == nil {
                        _ = makeFirstResponder(view)
                    }
                    return
                }
            }
            guard !modeOwnsKeyboard else { return }
            // The selected pane must be mounted again. Recheck after the view
            // update so a Board/Archive switch never restores terminal focus.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.modeOwnsKeyboard, self.attachedSheet == nil,
                      let surface = self.terminalResponder?() else { return }
                Ghostty.moveFocus(to: surface)
            }
        }
    }

    /// The responder to give the keyboard back to when the popup closes: a
    /// view of this window that is not a terminal pane. A field editor
    /// stands for the field it is editing, since the editor itself is
    /// detached the moment focus leaves.
    static func restorableResponder(_ responder: NSResponder?, in window: NSWindow) -> NSResponder? {
        guard let responder, responder !== window, !(responder is Ghostty.SurfaceView) else { return nil }
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView {
            return field
        }
        return responder as? NSView
    }

    /// Native text responders get copy: first. Only an unhandled copy reaches
    /// this row fallback; selection and editable field clipboard verbs stay native.
    @IBAction func copy(_ sender: Any?) {
        guard canCopyBoardRow, let text = boardCopyText?() else { return }
        copyPasteboard.clearContents()
        copyPasteboard.setString(text, forType: .string)
    }

    private var canCopyBoardRow: Bool {
        presentedModes.contains(.board) && !presentedModes.contains(.archive)
            && !presentedModes.contains(.warPlan)
            && attachedSheet == nil && boardCopyText?() != nil
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(copy(_:)) { return canCopyBoardRow }
        return super.validateMenuItem(menuItem)
    }

    private func copyUnselectedBoardText(with event: NSEvent) -> Bool {
        guard canCopyBoardRow, event.type == .keyDown,
              event.charactersIgnoringModifiers?.lowercased() == "c",
              event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
              let text = firstResponder as? NSTextView, !text.isEditable,
              text.selectedRanges.allSatisfy({ $0.rangeValue.length == 0 }) else { return false }
        // A read-only text view still implements copy: with an empty selection,
        // so the responder chain alone cannot reach the selected-row fallback.
        copy(nil)
        return true
    }

    private func performModeEditingKeyEquivalent(with event: NSEvent) -> Bool {
        guard modeOwnsKeyboard, isKeyWindow, attachedSheet == nil, event.type == .keyDown,
              !(firstResponder is Ghostty.SurfaceView),
              let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])

        if key == "z", flags == .command || flags == [.command, .shift] {
            guard let manager = firstResponder?.undoManager else { return false }
            if flags.contains(.shift) {
                guard manager.canRedo else { return false }
                manager.redo()
            } else {
                guard manager.canUndo else { return false }
                manager.undo()
            }
            return true
        }

        guard flags == .command else { return false }
        let action: Selector
        switch key {
        case "v": action = #selector(NSText.paste(_:))
        case "c": action = #selector(NSText.copy(_:))
        case "x": action = #selector(NSText.cut(_:))
        case "a": action = #selector(NSText.selectAll(_:))
        default: return false
        }

        // Default terminal copy/paste bindings are performable, so Ghostty's
        // reverse lookup deliberately omits them from menu key equivalents.
        // Native mode editors must receive these actions without the surface
        // or the main menu dispatching their shortcuts.
        let target = NSApp.target(forAction: action, to: nil, from: self)
        guard target != nil, !(target is Ghostty.SurfaceView) else { return false }
        if action == #selector(NSText.copy(_:)) {
            // A read-only editor accepts copy: even with no selection. Let the
            // existing Board row fallback handle that case instead.
            if canCopyBoardRow, let text = target as? NSTextView, !text.isEditable,
               text.selectedRanges.allSatisfy({ $0.rangeValue.length == 0 }) { return false }
            // Our window implements copy: for Board rows only. Do not claim
            // an accepted copy when that fallback has nothing to copy.
            if target as? HolyWorkspaceWindow === self, !canCopyBoardRow { return false }
        }
        return NSApp.sendAction(action, to: nil, from: self)
    }

    /// Log Command-key routing at the window boundary so diagnostics distinguish a missing
    /// handler from a key consumed by the responder chain.
    static let keyDebugLogger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.mitchellh.ghostty",
        category: "HolyKeyDebug"
    )

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let editingHandled = performModeEditingKeyEquivalent(with: event)
        let handled = editingHandled
            || holyWorkspaceController?.handleWorkspaceKeyEquivalent(event) == true
            || copyUnselectedBoardText(with: event)
        if handled {
            if event.modifierFlags.contains(.command) {
                let responder = firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
                Self.keyDebugLogger.error(
                    "performKeyEquivalent key=\(event.charactersIgnoringModifiers ?? "?", privacy: .public) flags=\(event.modifierFlags.rawValue) handledByWorkspace=true modeEditing=\(editingHandled) fr=\(responder, privacy: .public) controllerWired=\(self.holyWorkspaceController != nil)"
                )
            }
            return true
        }

        let superHandled = super.performKeyEquivalent(with: event)
        if event.modifierFlags.contains(.command) {
            // superHandled records whether a view consumed the key before the main menu; fr
            // identifies the responder holding keyboard focus.
            let responder = firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
            Self.keyDebugLogger.error(
                "performKeyEquivalent key=\(event.charactersIgnoringModifiers ?? "?", privacy: .public) flags=\(event.modifierFlags.rawValue) handledByWorkspace=false superHandled=\(superHandled) fr=\(responder, privacy: .public) controllerWired=\(self.holyWorkspaceController != nil)"
            )
        }
        return superHandled
    }

    override func performClose(_ sender: Any?) {
        if let closeButton = standardWindowButton(.closeButton),
           sender as AnyObject === closeButton {
            super.performClose(sender)
            return
        }
        if holyWorkspaceController?.closeSelectedSessionIfAvailable() == true {
            return
        }

        super.performClose(sender)
    }
}

@MainActor
final class HolyWorkspaceWindowController: NSWindowController, NSWindowDelegate {
    let workspaceStore: HolyWorkspaceStore
    let boardModeStore: HolyMannaBoardModeStore
    let archiveModeStore: HolyArchiveModeStore
    private var modifierEventMonitor: Any?
    private var workerSessionObservation: AnyCancellable?

    init(
        ghostty: Ghostty.App,
        initialConfig: Ghostty.SurfaceConfiguration? = nil,
        seedDefaultSession: Bool? = nil,
        workspaceStore suppliedWorkspaceStore: HolyWorkspaceStore? = nil,
        archiveDatabaseURL: URL = HolyDatabasePaths.archiveDatabaseURL,
        archiveRegistry: HolyArchiveProviderRegistry = .init(),
        boardClient: HolyMannaBoardClient = .init(),
        frameAutosaveName: String? = "HolyGhosttyWorkspaceWindow"
    ) {
        let resolvedSeedDefaultSession = seedDefaultSession ?? (initialConfig == nil)
        let workspaceStore = suppliedWorkspaceStore ?? HolyWorkspaceStore(
            ghostty: ghostty,
            seedDefaultSession: resolvedSeedDefaultSession
        )
        self.workspaceStore = workspaceStore
        let window = HolyWorkspaceWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1580, height: 980),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        self.boardModeStore = HolyMannaBoardModeStore(
            client: boardClient,
            workerLauncher: { spec in
                let live = workspaceStore.sessions.map(\.record.launchSpec)
                let uncertain = workspaceStore.archivedSessions.map(\.record.launchSpec)
                    .filter { $0.tmux?.pendingCreateID != nil }
                if (live + uncertain).contains(where: { HolyMannaWorkerDispatch.matchesPriorAntigravityLaunch($0, request: spec) }) {
                    throw HolyMannaAskError.unavailable("This Antigravity assignment already has a session or unresolved launch. Reconnect that existing row to reconcile it before starting another worker.")
                }
                guard let session = workspaceStore.createSession(with: spec, origin: .directLaunch),
                      session.surfaceView.error == nil else {
                    throw HolyMannaAskError.unavailable("The terminal surface could not be created.")
                }
                return session.id
            },
            parentLeadResolver: { appointedLead, context in
                HolyRosterSections(store: workspaceStore, layout: .lead).parentage.launchToken(
                    appointedLead: appointedLead, boardRoot: context.boardRoot, remoteHost: context.remoteHost
                )
            },
            hasUnresolvedWorkerSession: { sessionID in
                workspaceStore.sessions.contains { $0.id == sessionID }
                    || workspaceStore.archivedSessions.contains {
                        $0.sourceSessionID == sessionID && $0.record.launchSpec.tmux?.pendingCreateID != nil
                    }
            },
            usageAssessmentProvider: { workspaceStore.claudeUsageAssessment },
            presentationChanged: { [weak window] in window?.setMode(.board, presented: $0) },
            warPlanPresentationChanged: { [weak window] in window?.setMode(.warPlan, presented: $0) }
        )
        self.archiveModeStore = HolyArchiveModeStore(
            registry: archiveRegistry,
            databaseURL: archiveDatabaseURL,
            remoteHostsProvider: { workspaceStore.remoteHosts },
            resumeHandler: { session in
                guard let spec = HolyArchiveResumeLaunchSpec.make(for: session) else { return false }
                return workspaceStore.createSession(with: spec, origin: .directLaunch) != nil
            },
            presentationChanged: { [weak window] in window?.setMode(.archive, presented: $0) }
        )
        // The Claim & build sheet's "Open in Board" replaces the Library.
        boardModeStore.boardDoorOpening = { [weak archiveModeStore] in archiveModeStore?.dismiss() }
        window.terminalResponder = { [weak workspaceStore] in workspaceStore?.selectedSession?.surfaceView }
        window.boardCopyText = { [weak boardModeStore] in boardModeStore?.selectedRowCopyText }

        window.minSize = NSSize(width: 920, height: 620)
        window.title = "Holy Ghostty"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovable = true
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary, .managed]
        if let frameAutosaveName {
            window.setFrameAutosaveName(frameAutosaveName)
        }

        let hostingController = NSHostingController(
            rootView: HolyWorkspaceRootView(
                store: workspaceStore,
                boardModeStore: boardModeStore,
                archiveModeStore: archiveModeStore
            )
                .environmentObject(ghostty)
        )
        // The geometry-driven hosting view must not determine window size. Use the saved
        // frame or the default frame instead of its minimal fitting size.
        hostingController.sizingOptions = []
        window.contentViewController = hostingController
        if let frameAutosaveName, window.setFrameUsingName(frameAutosaveName) {
            // Restored from saved frame.
        } else {
            window.setContentSize(NSSize(width: 1580, height: 980))
            window.center()
        }

        super.init(window: window)
        workerSessionObservation = workspaceStore.$sessions.combineLatest(workspaceStore.$archivedSessions)
            // Published emits before assignment. Reconcile after the workspace
            // has installed both rows, outside SwiftUI's rendering pass.
            .receive(on: RunLoop.main)
            .sink { [weak boardModeStore] _ in boardModeStore?.reconcileWorkerSessions() }
        window.holyWorkspaceController = self
        window.delegate = self
        Self.retain(self)
        HolyWarPlanMenuKey.shared.observeMenuTracking()
        // BaseTerminalController supplies this for stock windows. Workspace
        // windows have their own controller, so visible unfocused panes need
        // the same modifier updates to refresh a stationary link hover.
        modifierEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            guard let self, let window = self.window else { return event }
            self.updateRosterModifiers(event)
            guard !self.boardModeStore.isPresented,
                  !self.boardModeStore.isWarPlanPresented,
                  !self.archiveModeStore.isPresented else { return event }
            return Self.forwardModifierEvent(
                event,
                in: window,
                to: self.workspaceStore.visiblePaneSessions.map(\.surfaceView)
            )
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(ghosttyDidNewSplit(_:)),
            name: Ghostty.Notification.ghosttyNewSplit,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(holySystemDidWake(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )

        if let initialConfig {
            _ = createSession(from: initialConfig)
        }
    }

    deinit {
        if let modifierEventMonitor {
            NSEvent.removeMonitor(modifierEventMonitor)
        }
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func holySystemDidWake(_ notification: Notification) {
        Task { @MainActor [weak self] in
            // Tailscale and Wi-Fi need a moment after wake before SSH works.
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            self?.workspaceStore.convergeOnSystemWake()
        }
    }

    /// Keep AppKit's normal first-responder delivery intact and update only
    /// the other mounted panes. In particular, do not send modifier keys to
    /// detached sessions or twice to the pane receiving keyboard input.
    static func forwardModifierEvent(_ event: NSEvent, in window: NSWindow, to surfaces: [NSView]) -> NSEvent {
        guard event.type == .flagsChanged, let contentView = window.contentView else { return event }
        for surface in surfaces {
            guard surface.window === window,
                  !surface.isHiddenOrHasHiddenAncestor,
                  !surface.visibleRect.isEmpty else { continue }
            // With non-clipping ancestors, visibleRect can extend beyond the
            // pane. Its own bounds must overlap the window's content viewport.
            let frameInContent = contentView.convert(surface.bounds, from: surface)
            guard frameInContent.intersects(contentView.bounds) else { continue }
            if event.window === window && window.firstResponder === surface { continue }
            surface.flagsChanged(with: event)
        }
        return event
    }

    func updateRosterModifiers(_ event: NSEvent) {
        guard event.type == .flagsChanged else { return }
        workspaceStore.rosterCommandHeld = window?.isKeyWindow == true && event.modifierFlags.contains(.command)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func presentSettings(tab: HolySettingsTab) {
        showAndActivate()
        HolySettingsPresenter.shared.present(in: self, tab: tab)
    }

    func showAndActivate() {
        showWindow(nil)
        constrainToVisibleScreen()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        if !boardModeStore.isPresented,
           !boardModeStore.isWarPlanPresented,
           !archiveModeStore.isPresented,
           let selected = workspaceStore.selectedSession {
            Ghostty.moveFocus(to: selected.surfaceView)
        }
    }

    @discardableResult
    func createSession(from baseConfig: Ghostty.SurfaceConfiguration? = nil) -> HolySession? {
        let session = workspaceStore.createSession(from: baseConfig)
        if let session {
            workspaceStore.selectSession(session.id)
            showAndActivate()
        }
        return session
    }

    @discardableResult
    func createSession(
        with launchSpec: HolySessionLaunchSpec,
        origin: HolySessionEventOrigin = .directLaunch
    ) -> HolySession? {
        let session = workspaceStore.createSession(with: launchSpec, origin: origin)
        if let session {
            workspaceStore.selectSession(session.id)
            showAndActivate()
        }
        return session
    }

    func duplicateSelectedSession() {
        guard let selected = workspaceStore.selectedSession else { return }
        workspaceStore.duplicate(selected)
    }

    func closeSelectedSession() {
        closeSelectedSessionIfAvailable()
    }

    func closeWorkspaceWindow() {
        HolyWorkspaceWindow.keyDebugLogger.error(
            "lifecycle: closeWorkspaceWindow(): whole-window close requested"
        )
        close()
    }

    @discardableResult
    func closeSelectedSessionIfAvailable() -> Bool {
        // File ▸ Close with the popup up closes the popup, never the
        // session or the window behind it.
        if boardModeStore.isWarPlanPresented {
            boardModeStore.dismissWarPlan()
            return true
        }
        guard !boardModeStore.isPresented,
              !archiveModeStore.isPresented,
              let selected = workspaceStore.selectedSession else { return false }
        workspaceStore.close(selected)
        return true
    }

    func splitPaneRight(
        cloning baseConfig: Ghostty.SurfaceConfiguration? = nil,
        from sourceSessionID: UUID? = nil
    ) {
        workspaceStore.splitPaneRight(cloning: baseConfig, from: sourceSessionID)
    }

    func splitPaneDown(
        cloning baseConfig: Ghostty.SurfaceConfiguration? = nil,
        from sourceSessionID: UUID? = nil
    ) {
        workspaceStore.splitPaneDown(cloning: baseConfig, from: sourceSessionID)
    }

    func toggleCommandPalette() {
        guard !boardModeStore.isPresented, !boardModeStore.isWarPlanPresented,
              !archiveModeStore.isPresented else { return }
        workspaceStore.commandPaletteIsShowing.toggle()
    }

    @IBAction func toggleGhosttyFullScreen(_ sender: Any?) {
        window?.toggleFullScreen(sender)
    }

    @discardableResult
    func killSelectedTmuxSessionIfAvailable() -> Bool {
        guard let selected = workspaceStore.selectedSession,
              workspaceStore.canKillTmuxSession(selected) else {
            return false
        }

        workspaceStore.killTmuxSession(selected)
        return true
    }

    func handleWorkspaceKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              let key = event.charactersIgnoringModifiers?.lowercased() else {
            return false
        }

        let relevantFlags = event.modifierFlags.intersection([.command, .option, .control, .shift])

        if boardModeStore.isWarPlanPresented, window?.attachedSheet == nil {
            switch Self.warPlanKey(key, keyCode: event.keyCode, flags: relevantFlags) {
            case .toggle:
                // A held key repeats; one press is one toggle.
                if !event.isARepeat { toggleWarPlan(nil) }
                return true
            case .close:
                boardModeStore.dismissWarPlan()
                return true
            case .search:
                boardModeStore.requestWarPlanSearchFocus()
                return true
            case .leaveForFace:
                // ⌘B and ⌘L are asked for by name: the popup steps aside
                // and the key does what it always does.
                boardModeStore.dismissWarPlan()
            case .swallow:
                // Session keys act on a pane the popup is covering.
                let editing = window?.firstResponder is NSTextView || window?.firstResponder is NSTextField
                return !editing
            case .pass:
                return false
            }
        }

        if event.keyCode == HolyWorkspaceKeyCode.delete, relevantFlags == .command {
            // Preserve editing shortcuts in notes, search, and presented sheets.
            guard window?.attachedSheet == nil,
                  !(window?.firstResponder is NSTextView),
                  !(window?.firstResponder is NSTextField),
                  !workspaceStore.commandPaletteIsShowing,
                  let selected = workspaceStore.selectedSession else { return false }
            // Repeated key-down events must not consume the next row merely
            // because the user has not yet released Delete.
            if !event.isARepeat { workspaceStore.killSessionFromRoster(selected) }
            return true
        }

        // L for Library, the Archive face under the name people see.
        if key == "l", relevantFlags == .command {
            boardModeStore.dismiss()
            archiveModeStore.toggle()
            workspaceStore.commandPaletteIsShowing = false
            return true
        }

        if Self.holdsWarPlanKey(key, flags: relevantFlags, sheetAttached: window?.attachedSheet != nil) {
            // A held key repeats; one press is one toggle.
            if !event.isARepeat { toggleWarPlan(nil) }
            return true
        }

        if archiveModeStore.isPresented {
            let textInputActive = (window?.firstResponder as? NSTextView)?.isEditable == true
                || window?.firstResponder is NSTextField
            return archiveModeStore.handleKeyEquivalent(event, textInputActive: textInputActive)
        }

        if event.keyCode == HolyWorkspaceKeyCode.escape,
           relevantFlags.isEmpty,
           boardModeStore.isPresented {
            boardModeStore.dismiss()
            return true
        }

        if key == "b", relevantFlags == .command {
            archiveModeStore.dismiss()
            boardModeStore.toggle(context: .focused(session: workspaceStore.selectedSession))
            workspaceStore.commandPaletteIsShowing = false
            return true
        }

        if boardModeStore.isPresented, key == "k", relevantFlags == .command {
            boardModeStore.requestGrepFocus()
            return true
        }

        guard !boardModeStore.isPresented else { return false }

        if handleSessionCycleKey(event) {
            return true
        }

        if relevantFlags == .command,
           let slot = Int(key),
           (1...HolyPaneLayout.maxSlotCount).contains(slot) {
            workspaceStore.assignCurrentSessionToSlot(slot)
            return true
        }

        if key == "q", relevantFlags == .option {
            return killSelectedTmuxSessionIfAvailable()
        }

        // I for Inbox.
        if key == "i", relevantFlags == .command {
            workspaceStore.toggleInboxPanel()
            return true
        }

        return false
    }

    /// Bare ⌘W belongs to War Plan and detaches
    /// nothing. The workspace takes the key before Ghostty's default
    /// `close_surface` binding can carry it to File ▸ Close, which detaches
    /// the selected session. A presented sheet keeps the key.
    static func holdsWarPlanKey(_ key: String, flags: NSEvent.ModifierFlags, sheetAttached: Bool) -> Bool {
        key == "w" && flags == .command && !sheetAttached
    }

    /// What a key does while the War Plan popup is up and no sheet is.
    enum WarPlanKey: Equatable {
        /// ⌘W: the key that opened the popup closes it.
        case toggle
        /// Escape. A search field that holds the keyboard takes it first.
        case close
        /// ⌘F and ⌘K.
        case search
        /// ⌘B and ⌘L: the popup closes and the key goes on to its face.
        case leaveForFace
        /// A key that would kill, cycle or reassign the session the popup
        /// is covering: it does nothing, unless a field is being edited.
        case swallow
        /// Everything else is the menu's or the field's.
        case pass
    }

    static func warPlanKey(_ key: String, keyCode: UInt16, flags: NSEvent.ModifierFlags) -> WarPlanKey {
        if keyCode == HolyWorkspaceKeyCode.escape, flags.isEmpty { return .close }
        if keyCode == HolyWorkspaceKeyCode.delete, flags == .command { return .swallow }
        if keyCode == HolyWorkspaceKeyCode.tab, flags.contains(.control) { return .swallow }
        if flags == .command {
            switch key {
            case "w": return .toggle
            case "f", "k": return .search
            case "b", "l": return .leaveForFace
            case "i": return .swallow
            default:
                if let slot = Int(key), (1...HolyPaneLayout.maxSlotCount).contains(slot) { return .swallow }
            }
        }
        if key == "q", flags == .option { return .swallow }
        return .pass
    }

    /// First-responder target of View ▸ War Plan, and what bare ⌘W does
    /// from the terminal, the Board or the Library: open the popup on the
    /// wave plan of the board in focus, or close it when it is up. The
    /// face underneath stays exactly as it was.
    @objc func toggleWarPlan(_ sender: Any?) {
        workspaceStore.commandPaletteIsShowing = false
        boardModeStore.toggleWarPlan(context: .focused(session: workspaceStore.selectedSession))
    }

    /// First-responder target of the View ▸ Inbox Panel menu item. The menu
    /// carries the same ⌘I equivalent for discoverability; the key itself is
    /// consumed by `handleWorkspaceKeyEquivalent` before menu dispatch, so
    /// both paths land on the same toggle.
    @objc func toggleInboxPanel(_ sender: Any?) {
        workspaceStore.toggleInboxPanel()
    }

    /// First-responder target of View > Board Mode. Keyboard and menu entry
    /// share the same full-screen workspace face and focused board.
    @objc func toggleBoardMode(_ sender: Any?) {
        archiveModeStore.dismiss()
        boardModeStore.toggle(context: .focused(session: workspaceStore.selectedSession))
        workspaceStore.commandPaletteIsShowing = false
    }

    /// First-responder target of View > Library Mode. The Library is the
    /// Archive store's face: a third full-width workspace face, mutually
    /// exclusive with Board and terminal focus, that resumes conversations
    /// directly into this controller's roster.
    @objc func toggleArchiveMode(_ sender: Any?) {
        boardModeStore.dismiss()
        archiveModeStore.toggle()
        workspaceStore.commandPaletteIsShowing = false
    }

    /// First-responder target of View ▸ Restore Sessions… Always enabled
    /// while a workspace exists: opens the unified Restore screen over fresh
    /// interruptions, earlier batches, and Session History.
    @objc func presentCrashRestore(_ sender: Any?) {
        workspaceStore.presentRestore()
    }

    // MARK: - Hosts menu first-responder targets

    @objc func createRemoteSSHHost(_ sender: Any?) {
        workspaceStore.createAndPresentManageHosts()
    }

    @objc func importHostsFromSSHConfig(_ sender: Any?) {
        workspaceStore.importRemoteHostsFromSSHConfig()
        workspaceStore.presentManageHosts()
    }

    @objc func importHostsFromTailscale(_ sender: Any?) {
        workspaceStore.importRemoteHostsFromTailscale()
        workspaceStore.presentManageHosts()
    }

    @objc func presentManageHosts(_ sender: Any?) {
        workspaceStore.presentManageHosts()
    }

    @objc func presentAttachSessions(_ sender: Any?) {
        workspaceStore.presentRemoteHosts()
    }

    // MARK: - Session and App menu first-responder targets

    @objc func createNewDefaultSession(_ sender: Any?) {
        _ = workspaceStore.createSessionFromDefaultLaunchProfile()
    }

    @objc func presentShellFolderLaunchSheet(_ sender: Any?) {
        workspaceStore.presentShellFolderLaunchSheet()
    }

    @objc func presentNewLeadFolderPicker(_ sender: Any?) {
        workspaceStore.presentNewLeadFolderPicker()
    }

    @objc func presentHarnessLaunchMenuItem(_ sender: NSMenuItem?) {
        guard let sender else { return }
        if let rawKind = sender.representedObject as? String,
           let kind = HolyHarnessKind(rawValue: rawKind) {
            workspaceStore.presentHarnessLaunchSheet(kind)
            return
        }
        let harnesses = workspaceStore.supportedHarnesses
        if sender.tag >= 0, sender.tag < harnesses.count {
            workspaceStore.presentHarnessLaunchSheet(harnesses[sender.tag].kind)
            return
        }
        if let match = harnesses.first(where: { $0.menuTitle == sender.title || $0.displayName == sender.title }) {
            workspaceStore.presentHarnessLaunchSheet(match.kind)
        }
    }

    @objc func launchSessionHostMenuItem(_ sender: NSMenuItem?) {
        guard let uuidString = sender?.representedObject as? String,
              let id = UUID(uuidString: uuidString),
              let profile = workspaceStore.launchProfiles.first(where: { $0.id == id }) else {
            return
        }
        _ = workspaceStore.createSession(using: profile)
    }

    @objc func selectDefaultSessionHostMenuItem(_ sender: NSMenuItem?) {
        guard let uuidString = sender?.representedObject as? String,
              let id = UUID(uuidString: uuidString),
              let profile = workspaceStore.launchProfiles.first(where: { $0.id == id }) else {
            return
        }
        workspaceStore.setDefaultLaunchProfile(profile)
    }

    @objc func duplicateSelectedRosterSession(_ sender: Any?) {
        duplicateSelectedSession()
    }

    @objc func reattachSelectedRosterSession(_ sender: Any?) {
        guard let selected = workspaceStore.selectedSession,
              workspaceStore.canReattachSession(selected) else { return }
        workspaceStore.reattach(selected)
    }

    @objc func detachSelectedRosterSession(_ sender: Any?) {
        closeSelectedSession()
    }

    @objc func killSelectedRosterSession(_ sender: Any?) {
        _ = killSelectedTmuxSessionIfAvailable()
    }

    @objc func presentWorkerSweep(_ sender: Any?) {
        workspaceStore.workerSweepPresented = true
    }

    @objc func presentSessionHistory(_ sender: Any?) {
        workspaceStore.presentHistory()
    }

    @objc func presentClaudeUsage(_ sender: Any?) {
        guard workspaceStore.claudeUsageGuardInstalled else { return }
        workspaceStore.claudeUsagePresented = true
    }

    @objc func toggleKeepAwakeWhileRemoteAttached(_ sender: Any?) {
        let next = !workspaceStore.keepAwakeWhileRemoteAttached
        for controller in Self.all {
            controller.workspaceStore.keepAwakeWhileRemoteAttached = next
        }
        if !Self.all.contains(where: { $0 === self }) {
            workspaceStore.keepAwakeWhileRemoteAttached = next
        }
    }

    func handleSessionCycleKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.keyCode == HolyWorkspaceKeyCode.tab else {
            return false
        }

        // Plain Tab and Shift-Tab belong to the pane for shell completion and runtime
        // shortcuts. Session cycling uses Control-Tab and Control-Shift-Tab so the app does
        // not intercept those terminal keys.
        let relevantFlags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if relevantFlags == .control {
            return workspaceStore.cycleSelectedSession(.next)
        }

        if relevantFlags == [.control, .shift] {
            return workspaceStore.cycleSelectedSession(.previous)
        }

        return false
    }

    func focus(surfaceView: Ghostty.SurfaceView) {
        workspaceStore.selectSession(surfaceView.id)
        showAndActivate()
    }

    func noteSurfaceFocused(_ surfaceView: Ghostty.SurfaceView) {
        workspaceStore.selectSession(surfaceView.id)
    }

    /// A frame restored onto a shorter display can leave its title bar off screen. AppKit
    /// constrains the frame to keep the title bar reachable.
    private func constrainToVisibleScreen() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let constrained = window.constrainFrameRect(window.frame, to: screen)
        if constrained != window.frame {
            window.setFrame(constrained, display: true)
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        workspaceStore.rosterCommandHeld = NSEvent.modifierFlags.contains(.command)
        constrainToVisibleScreen()
        for session in workspaceStore.visiblePaneSessions {
            session.surfaceView.refreshTerminalClientSize()
        }
        guard !boardModeStore.isPresented,
              !archiveModeStore.isPresented,
              let selected = workspaceStore.selectedSession else { return }
        Ghostty.moveFocus(to: selected.surfaceView)
    }

    func windowDidResignKey(_ notification: Notification) {
        workspaceStore.rosterCommandHeld = false
    }

    func windowWillClose(_ notification: Notification) {
        HolySettingsPresenter.shared.dismiss(for: workspaceStore)
        workspaceStore.rosterCommandHeld = false
        HolyWorkspaceWindow.keyDebugLogger.error(
            "lifecycle: workspace windowWillClose: sessions=\(self.workspaceStore.sessions.count)"
        )
        window?.delegate = nil
        window?.windowController = nil
        Self.release(self)
    }

    func findSurface(id: UUID) -> Ghostty.SurfaceView? {
        workspaceStore.sessions.first(where: { $0.id == id })?.surfaceView
    }

    var allSurfaceViews: [Ghostty.SurfaceView] {
        workspaceStore.sessions.map(\.surfaceView)
    }

    @objc private func ghosttyDidNewSplit(_ notification: Notification) {
        guard let surfaceView = notification.object as? Ghostty.SurfaceView,
              let sourceSession = workspaceStore.sessions.first(where: { $0.surfaceView === surfaceView }) else {
            return
        }

        guard let directionAny = notification.userInfo?["direction"],
              let direction = directionAny as? ghostty_action_split_direction_e else {
            return
        }

        let config = notification.userInfo?[Ghostty.Notification.NewSurfaceConfigKey] as? Ghostty.SurfaceConfiguration
        switch direction {
        case GHOSTTY_SPLIT_DIRECTION_RIGHT, GHOSTTY_SPLIT_DIRECTION_LEFT:
            splitPaneRight(cloning: config, from: sourceSession.id)
        case GHOSTTY_SPLIT_DIRECTION_DOWN, GHOSTTY_SPLIT_DIRECTION_UP:
            splitPaneDown(cloning: config, from: sourceSession.id)
        default:
            return
        }
    }

    /// NSWindow.windowController is an ASSIGN property and nothing else held
    /// these controllers, so every instance deallocated moments after launch
    /// silently killing the workspace key family (⌘P, ⌘W, ⌘1-9), both
    /// View-menu entries, and every `.preferred` lookup. Found via the
    /// instrumentation: `controllerWired=false` on every ⌘-key.
    /// The registry holds them for their window's lifetime.
    private static var strongRegistry: [HolyWorkspaceWindowController] = []

    static func retain(_ controller: HolyWorkspaceWindowController) {
        strongRegistry.append(controller)
    }

    static func release(_ controller: HolyWorkspaceWindowController) {
        strongRegistry.removeAll { $0 === controller }
    }

    static var all: [HolyWorkspaceWindowController] {
        NSApp.windows.compactMap { $0.windowController as? HolyWorkspaceWindowController }
    }

    static var preferred: HolyWorkspaceWindowController? {
        all.first(where: { $0.window?.isMainWindow ?? false })
        ?? all.first(where: { $0.window?.isKeyWindow ?? false })
        ?? all.last
    }
}

// MARK: NSMenuItemValidation

extension HolyWorkspaceWindowController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(duplicateSelectedRosterSession(_:)),
             #selector(detachSelectedRosterSession(_:)):
            return workspaceStore.selectedSession != nil

        case #selector(reattachSelectedRosterSession(_:)):
            guard let selected = workspaceStore.selectedSession else { return false }
            return workspaceStore.canReattachSession(selected)

        case #selector(killSelectedRosterSession(_:)):
            guard let selected = workspaceStore.selectedSession else { return false }
            return workspaceStore.canKillTmuxSession(selected)

        case #selector(presentClaudeUsage(_:)):
            return workspaceStore.claudeUsageGuardInstalled

        case #selector(toggleKeepAwakeWhileRemoteAttached(_:)):
            menuItem.state = workspaceStore.keepAwakeWhileRemoteAttached ? .on : .off
            return true

        default:
            return true
        }
    }
}

enum HolySessionMenuBuilder {
    @MainActor
    static func populateHarnessesMenu(_ menu: NSMenu, from store: HolyWorkspaceStore?) {
        menu.removeAllItems()
        let harnesses = store?.supportedHarnesses ?? HolyHarnessCatalog.all
        for (index, harness) in harnesses.enumerated() {
            let item = NSMenuItem(
                title: harness.menuTitle,
                action: #selector(HolyWorkspaceWindowController.presentHarnessLaunchMenuItem(_:)),
                keyEquivalent: ""
            )
            item.tag = index
            item.representedObject = harness.kind.rawValue
            menu.addItem(item)
        }
    }

    @MainActor
    static func populateHostsMenu(_ menu: NSMenu, from store: HolyWorkspaceStore?) {
        menu.removeAllItems()
        let profiles = store?.launchProfiles ?? []
        let defaultID = store?.defaultLaunchProfile?.id
        guard !profiles.isEmpty else {
            let placeholder = NSMenuItem(title: "No Hosts Available", action: nil, keyEquivalent: "")
            placeholder.isEnabled = false
            menu.addItem(placeholder)
            return
        }

        for profile in profiles {
            let item = NSMenuItem(
                title: profile.name,
                action: #selector(HolyWorkspaceWindowController.launchSessionHostMenuItem(_:)),
                keyEquivalent: ""
            )
            item.representedObject = profile.id.uuidString
            item.state = (profile.id == defaultID) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let defaultSubmenuItem = NSMenuItem(title: "Default Host", action: nil, keyEquivalent: "")
        let defaultSubmenu = NSMenu(title: "Default Host")
        for profile in profiles {
            let item = NSMenuItem(
                title: profile.name,
                action: #selector(HolyWorkspaceWindowController.selectDefaultSessionHostMenuItem(_:)),
                keyEquivalent: ""
            )
            item.representedObject = profile.id.uuidString
            item.state = (profile.id == defaultID) ? .on : .off
            defaultSubmenu.addItem(item)
        }
        defaultSubmenuItem.submenu = defaultSubmenu
        menu.addItem(defaultSubmenuItem)
    }

    @MainActor
    private static func makeSectionHeader(_ title: String) -> NSMenuItem {
        if #available(macOS 14.0, *) {
            return .sectionHeader(title: title)
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    @MainActor
    static func makeNewPullDownMenu(from store: HolyWorkspaceStore) -> NSMenu {
        let menu = NSMenu(title: "New")
        menu.autoenablesItems = false

        menu.addItem(
            HolyBlockMenuItem(title: "New Lead in Folder…") { [weak store] in
                store?.presentNewLeadFolderPicker()
            }
        )
        menu.addItem(.separator())

        menu.addItem(makeSectionHeader("Harnesses"))
        for harness in store.supportedHarnesses {
            menu.addItem(
                HolyBlockMenuItem(title: harness.menuTitle) { [weak store] in
                    store?.presentHarnessLaunchSheet(harness.kind)
                }
            )
        }

        menu.addItem(.separator())
        menu.addItem(
            HolyBlockMenuItem(title: "New Shell in Folder…") { [weak store] in
                store?.presentShellFolderLaunchSheet()
            }
        )

        let profiles = store.launchProfiles
        let defaultID = store.defaultLaunchProfile?.id
        if !profiles.isEmpty {
            if profiles.count > 1 {
                menu.addItem(.separator())
                menu.addItem(makeSectionHeader("New Shell On"))
                for profile in profiles {
                    menu.addItem(
                        HolyBlockMenuItem(title: profile.name) { [weak store] in
                            _ = store?.createSession(using: profile)
                        }
                    )
                }
            }

            menu.addItem(.separator())
            menu.addItem(makeSectionHeader("Default Host"))
            for profile in profiles {
                let item = HolyBlockMenuItem(title: profile.name) { [weak store] in
                    store?.setDefaultLaunchProfile(profile)
                }
                item.state = (profile.id == defaultID) ? .on : .off
                menu.addItem(item)
            }
        }

        return menu
    }
}

@MainActor
final class HolyBlockMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invokeHandler(_:)), keyEquivalent: "")
        self.target = self
        self.isEnabled = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc func invokeHandler(_ sender: Any?) {
        handler()
    }
}
