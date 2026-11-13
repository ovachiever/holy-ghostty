import AppKit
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
    }

    weak var holyWorkspaceController: HolyWorkspaceWindowController?
    private var presentedModes: Set<Mode> = []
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
            if firstResponder is Ghostty.SurfaceView {
                _ = makeFirstResponder(nil)
            }
        } else {
            guard presentedModes.remove(mode) != nil, !modeOwnsKeyboard else { return }
            // The selected pane must be mounted again. Recheck after the view
            // update so a Board/Archive switch never restores terminal focus.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.modeOwnsKeyboard, self.attachedSheet == nil,
                      let surface = self.terminalResponder?() else { return }
                Ghostty.moveFocus(to: surface)
            }
        }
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

    /// mn-7afa94: ⌘P "has never worked" while its handler exists and is
    /// wired. Log every ⌘-key that reaches this override so a single press
    /// answers whether the event arrives at all and who consumed it.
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
            // superHandled says whether a VIEW consumed the key before the
            // main menu could; fr names who holds keyboard focus at that
            // instant (mn-7afa94 / archive-paste hunt).
            let responder = firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
            Self.keyDebugLogger.error(
                "performKeyEquivalent key=\(event.charactersIgnoringModifiers ?? "?", privacy: .public) flags=\(event.modifierFlags.rawValue) handledByWorkspace=false superHandled=\(superHandled) fr=\(responder, privacy: .public) controllerWired=\(self.holyWorkspaceController != nil)"
            )
        }
        return superHandled
    }

    override func performClose(_ sender: Any?) {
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

    init(
        ghostty: Ghostty.App,
        initialConfig: Ghostty.SurfaceConfiguration? = nil,
        seedDefaultSession: Bool? = nil,
        workspaceStore suppliedWorkspaceStore: HolyWorkspaceStore? = nil,
        archiveDatabaseURL: URL = HolyDatabasePaths.archiveDatabaseURL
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
            workerLauncher: { spec in
                guard let session = workspaceStore.createSession(with: spec, origin: .directLaunch),
                      session.surfaceView.error == nil else {
                    throw HolyMannaAskError.unavailable("The terminal surface could not be created.")
                }
                return session.id
            },
            usageAssessmentProvider: { workspaceStore.claudeUsageAssessment },
            presentationChanged: { [weak window] in window?.setMode(.board, presented: $0) }
        )
        self.archiveModeStore = HolyArchiveModeStore(
            databaseURL: archiveDatabaseURL,
            remoteHostsProvider: { workspaceStore.remoteHosts },
            resumeHandler: { session in
                guard let spec = HolyArchiveResumeLaunchSpec.make(for: session) else { return false }
                return workspaceStore.createSession(with: spec, origin: .directLaunch) != nil
            },
            presentationChanged: { [weak window] in window?.setMode(.archive, presented: $0) }
        )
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
        window.setFrameAutosaveName("HolyGhosttyWorkspaceWindow")

        let hostingController = NSHostingController(
            rootView: HolyWorkspaceRootView(
                store: workspaceStore,
                boardModeStore: boardModeStore,
                archiveModeStore: archiveModeStore
            )
                .environmentObject(ghostty)
        )
        // The hosting view must not drive the window's size: the workspace
        // root is geometry-driven, so its fitting size is tiny, and letting
        // it size the window collapsed the frame to minSize and saved that
        // (Erik, 2026-09-02). The saved frame, else the default, decides.
        hostingController.sizingOptions = []
        window.contentViewController = hostingController
        if !window.setFrameUsingName("HolyGhosttyWorkspaceWindow") {
            window.setContentSize(NSSize(width: 1580, height: 980))
            window.center()
        }

        super.init(window: window)
        window.holyWorkspaceController = self
        window.delegate = self
        Self.retain(self)
        // BaseTerminalController supplies this for stock windows. Workspace
        // windows have their own controller, so visible unfocused panes need
        // the same modifier updates to refresh a stationary link hover.
        modifierEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            guard let self, let window = self.window else { return event }
            self.updateRosterModifiers(event)
            guard !self.boardModeStore.isPresented,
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

    func showAndActivate() {
        showWindow(nil)
        constrainToVisibleScreen()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        if !boardModeStore.isPresented,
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
            "lifecycle: closeWorkspaceWindow() — whole-window close requested"
        )
        close()
    }

    @discardableResult
    func closeSelectedSessionIfAvailable() -> Bool {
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
        guard !boardModeStore.isPresented, !archiveModeStore.isPresented else { return }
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

        if key == "a", relevantFlags == [.command, .shift] {
            boardModeStore.dismiss()
            archiveModeStore.toggle()
            workspaceStore.commandPaletteIsShowing = false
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

        if key == "w", relevantFlags == .command {
            return closeSelectedSessionIfAvailable()
        }

        if key == "q", relevantFlags == .option {
            return killSelectedTmuxSessionIfAvailable()
        }

        // P for Panel — sits beside ⌘⇧P (palette) as the workspace P-family.
        if key == "p", relevantFlags == .command {
            workspaceStore.toggleInboxPanel()
            return true
        }

        return false
    }

    /// First-responder target of the View ▸ Inbox Panel menu item. The menu
    /// carries the same ⌘P equivalent for discoverability; the key itself is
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

    /// First-responder target of View > Archive Mode. Archive is a third
    /// full-width workspace face, mutually exclusive with Board and terminal
    /// focus, and resumes conversations directly into this controller's roster.
    @objc func toggleArchiveMode(_ sender: Any?) {
        boardModeStore.dismiss()
        archiveModeStore.toggle()
        workspaceStore.commandPaletteIsShowing = false
    }

    /// First-responder target of View ▸ Restore Sessions…. The durable
    /// entry to the crash-restore sheet: unlike the cold-boot banner it
    /// survives dismissal and relaunches, so a missed banner never strands
    /// the user. Enabled whenever any cold-boot archive exists, fresh or
    /// older (`validateMenuItem`).
    @objc func presentCrashRestore(_ sender: Any?) {
        workspaceStore.presentRestore()
    }

    func handleSessionCycleKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.keyCode == HolyWorkspaceKeyCode.tab else {
            return false
        }

        // Plain Tab and Shift-Tab belong to the PANE: shell completion,
        // and Claude Code's own Shift-Tab mode cycle. The original plain-Tab
        // binding was a zombie — written in July against a controller that
        // deallocated at launch, it never fired until the retention fix
        // (b5825fac0) resurrected it and Tab stopped completing (Erik,
        // 2026-08-11). Session cycling is ⌃Tab / ⌃⇧Tab, the tab-strip
        // convention, which no terminal program expects to receive.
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

    /// A frame restored from another display arrangement can leave the
    /// title bar above the menu bar, where nothing can grab it (Erik,
    /// 2026-09-02: a 920×620 frame saved on a 2560×1410 screen came back on
    /// a shorter one). AppKit's own constraint keeps the title bar on screen.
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
        guard !boardModeStore.isPresented,
              !archiveModeStore.isPresented,
              let selected = workspaceStore.selectedSession else { return }
        Ghostty.moveFocus(to: selected.surfaceView)
    }

    func windowDidResignKey(_ notification: Notification) {
        workspaceStore.rosterCommandHeld = false
    }

    func windowWillClose(_ notification: Notification) {
        workspaceStore.rosterCommandHeld = false
        HolyWorkspaceWindow.keyDebugLogger.error(
            "lifecycle: workspace windowWillClose — sessions=\(self.workspaceStore.sessions.count)"
        )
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
    /// — silently killing the workspace key family (⌘P, ⌘W, ⌘1-9), both
    /// View-menu entries, and every `.preferred` lookup. Found via the
    /// mn-7afa94 instrumentation: `controllerWired=false` on every ⌘-key.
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
    /// Menu auto-enablement would light every item whose action a responder
    /// implements; Restore Sessions… must instead track whether there is
    /// anything to restore. Every other item keeps the default behavior.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(presentCrashRestore(_:)) {
            return !workspaceStore.crashRestoreBatch.isEmpty
        }
        return true
    }
}
