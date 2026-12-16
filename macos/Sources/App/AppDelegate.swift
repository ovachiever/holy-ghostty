import AppKit
import SwiftUI
import UserNotifications
import OSLog
import Sparkle
import GhosttyKit
import Carbon

class AppDelegate: NSObject,
                    ObservableObject,
                    NSApplicationDelegate,
                    NSMenuDelegate,
                    UNUserNotificationCenterDelegate,
                    GhosttyAppDelegate {
    static var isHolyGhosttyBundle: Bool {
        Bundle.main.bundleIdentifier?.contains("holyghostty") == true
    }

    // The application logger. We should probably move this at some point to a dedicated
    // class/struct but for now it lives here! 🤷‍♂️
    static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier!,
        category: String(describing: AppDelegate.self)
    )

    /// Various menu items so that we can programmatically sync the keyboard shortcut with the Ghostty config
    @IBOutlet private var menuAbout: NSMenuItem?
    @IBOutlet private var menuServices: NSMenu?
    @IBOutlet private var menuCheckForUpdates: NSMenuItem?
    @IBOutlet private var menuOpenConfig: NSMenuItem?
    @IBOutlet private var menuReloadConfig: NSMenuItem?
    @IBOutlet private var menuClaudeModelIndicator: NSMenuItem?
    private var menuAgentStateIndicators: NSMenuItem?
    private var menuClaudeUsageGuard: NSMenuItem?
    private var menuAllowSpawnURL: NSMenuItem?
    private var menuAllowSpawnURLCommands: NSMenuItem?

    /// Seams for the `holy-ghostty://` route. Production leaves every field
    /// nil; the entry-point tests fill them so both doors can be driven
    /// without a live launch (mn-e9f9a9).
    @MainActor var holyAutomationURLHooks = HolyAutomationURLHooks()
    @IBOutlet private var menuSecureInput: NSMenuItem?
    @IBOutlet private var menuQuit: NSMenuItem?

    @IBOutlet private var menuNewWindow: NSMenuItem?
    @IBOutlet private var menuNewTab: NSMenuItem?
    @IBOutlet private var menuNewSession: NSMenuItem?
    @IBOutlet private var menuNewHarnessSession: NSMenu?
    @IBOutlet private var menuNewShellOn: NSMenu?
    @IBOutlet private var menuSplitRight: NSMenuItem?
    @IBOutlet private var menuSplitLeft: NSMenuItem?
    @IBOutlet private var menuSplitDown: NSMenuItem?
    @IBOutlet private var menuSplitUp: NSMenuItem?
    @IBOutlet private var menuClose: NSMenuItem?
    @IBOutlet private var menuCloseTab: NSMenuItem?
    @IBOutlet private var menuCloseWindow: NSMenuItem?
    @IBOutlet private var menuCloseAllWindows: NSMenuItem?

    @IBOutlet private var menuUndo: NSMenuItem?
    @IBOutlet private var menuRedo: NSMenuItem?
    @IBOutlet private var menuCopy: NSMenuItem?
    @IBOutlet private var menuPaste: NSMenuItem?
    @IBOutlet private var menuPasteSelection: NSMenuItem?
    @IBOutlet private var menuSelectAll: NSMenuItem?
    @IBOutlet private var menuFindParent: NSMenuItem?
    @IBOutlet private var menuFind: NSMenuItem?
    @IBOutlet private var menuSelectionForFind: NSMenuItem?
    @IBOutlet private var menuScrollToSelection: NSMenuItem?
    @IBOutlet private var menuFindNext: NSMenuItem?
    @IBOutlet private var menuFindPrevious: NSMenuItem?
    @IBOutlet private var menuHideFindBar: NSMenuItem?

    @IBOutlet private var menuToggleVisibility: NSMenuItem?
    @IBOutlet private var menuToggleFullScreen: NSMenuItem?
    @IBOutlet private var menuBringAllToFront: NSMenuItem?
    @IBOutlet private var menuZoomSplit: NSMenuItem?
    @IBOutlet private var menuPreviousSplit: NSMenuItem?
    @IBOutlet private var menuNextSplit: NSMenuItem?
    @IBOutlet private var menuSelectSplitAbove: NSMenuItem?
    @IBOutlet private var menuSelectSplitBelow: NSMenuItem?
    @IBOutlet private var menuSelectSplitLeft: NSMenuItem?
    @IBOutlet private var menuSelectSplitRight: NSMenuItem?
    @IBOutlet private var menuReturnToDefaultSize: NSMenuItem?
    @IBOutlet private var menuFloatOnTop: NSMenuItem?
    @IBOutlet private var menuUseAsDefault: NSMenuItem?
    @IBOutlet private var menuSetAsDefaultTerminal: NSMenuItem?

    @IBOutlet private var menuIncreaseFontSize: NSMenuItem?
    @IBOutlet private var menuDecreaseFontSize: NSMenuItem?
    @IBOutlet private var menuResetFontSize: NSMenuItem?
    @IBOutlet private var menuChangeTitle: NSMenuItem?
    @IBOutlet private var menuChangeTabTitle: NSMenuItem?
    @IBOutlet private var menuReadonly: NSMenuItem?
    @IBOutlet private var menuQuickTerminal: NSMenuItem?
    @IBOutlet private var menuTerminalInspector: NSMenuItem?
    @IBOutlet private var menuCommandPalette: NSMenuItem?

    @IBOutlet private var menuEqualizeSplits: NSMenuItem?
    @IBOutlet private var menuMoveSplitDividerUp: NSMenuItem?
    @IBOutlet private var menuMoveSplitDividerDown: NSMenuItem?
    @IBOutlet private var menuMoveSplitDividerLeft: NSMenuItem?
    @IBOutlet private var menuMoveSplitDividerRight: NSMenuItem?

    /// The dock menu
    private var dockMenu: NSMenu = NSMenu()

    /// This is only true before application has become active.
    private var applicationHasBecomeActive: Bool = false

    /// This is set in applicationDidFinishLaunching with the system uptime so we can determine the
    /// seconds since the process was launched.
    private var applicationLaunchTime: TimeInterval = 0

    /// AppKit treats positional command-line arguments as documents to open. This
    /// filter consumes the corresponding open-file events for arguments following
    /// `-e`. It is initialized lazily because most launches never open a file.
    private lazy var commandLineOpenFileFilter = CommandLineOpenFileFilter(
        arguments: CommandLine.arguments,
        workingDirectory: FileManager.default.currentDirectoryPath,
        fileExists: { FileManager.default.fileExists(atPath: $0) }
    )

    /// This is the current configuration from the Ghostty configuration that we need.
    private var derivedConfig: DerivedConfig = DerivedConfig()

    /// The ghostty global state. Only one per process.
    let ghostty: Ghostty.App

    /// The global undo manager for app-level state such as window restoration.
    lazy var undoManager = ExpiringUndoManager()

    /// The current state of the quick terminal.
    private var quickTerminalControllerState: QuickTerminalState = .uninitialized

    /// Whether the quick terminal has already been initialized.
    var quickControllerInitialized: Bool {
        if case .initialized = quickTerminalControllerState {
            return true
        }
        return false
    }

    /// Our quick terminal. This starts out uninitialized and only initializes if used.
    var quickController: QuickTerminalController {
        switch quickTerminalControllerState {
        case .initialized(let controller):
            return controller

        case .pendingRestore(let state):
            let controller = QuickTerminalController(
                ghostty,
                position: derivedConfig.quickTerminalPosition,
                baseConfig: state.baseConfig,
                restorationState: state
            )
            quickTerminalControllerState = .initialized(controller)
            return controller

        case .uninitialized:
            let controller = QuickTerminalController(
                ghostty,
                position: derivedConfig.quickTerminalPosition,
                restorationState: nil
            )
            quickTerminalControllerState = .initialized(controller)
            return controller
        }
    }

    /// Manages updates
    let updateController = UpdateController()
    var updateViewModel: UpdateViewModel {
        updateController.viewModel
    }

    /// The elapsed time since the process was started
    var timeSinceLaunch: TimeInterval {
        return ProcessInfo.processInfo.systemUptime - applicationLaunchTime
    }

    /// Tracks the windows that we hid for toggleVisibility.
    private(set) var hiddenState: ToggleVisibilityState?

    /// The observer for the app appearance.
    private var appearanceObserver: NSKeyValueObservation?

    /// Signals
    private var signals: [DispatchSourceSignal] = []

    private let appIconUpdater = AppIconUpdater()

    @MainActor private lazy var menuShortcutManager = Ghostty.MenuShortcutManager()

    override init() {
#if DEBUG
        ghostty = Ghostty.App(configPath: ProcessInfo.processInfo.environment["GHOSTTY_CONFIG_PATH"])
#else
        ghostty = Ghostty.App()
#endif
        super.init()

        ghostty.delegate = self
    }

    // MARK: - NSApplicationDelegate

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )

        #if DEBUG
        if
            let suite = UserDefaults.ghosttySuite,
            let clear = ProcessInfo.processInfo.environment["GHOSTTY_CLEAR_USER_DEFAULTS"],
            (clear as NSString).boolValue {
            UserDefaults.ghostty.removePersistentDomain(forName: suite)
        }
        #endif
        UserDefaults.ghostty.register(defaults: [
            // Disable the automatic full screen menu item because we handle
            // it manually.
            "NSFullScreenMenuItemEverywhere": false,

            // On macOS 26 RC1, the autofill heuristic controller causes unusable levels
            // of slowdowns and CPU usage in the terminal window under certain [unknown]
            // conditions. We don't know exactly why/how. This disables the full heuristic
            // controller.
            //
            // Practically, this means things like SMS autofill don't work, but that is
            // a desirable behavior to NOT have happen for a terminal, so this is a win.
            // Manual autofill via the `Edit => AutoFill` menu item still work as expected.
            "NSAutoFillHeuristicControllerEnabled": false,
        ])

        if Self.isHolyGhosttyBundle {
            UserDefaults.ghostty.setValue(false, forKey: "NSQuitAlwaysKeepsWindows")
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // App-hosted unit tests construct their own stores and terminal
        // fixtures. They must not restore a user's roster, capture login-shell
        // credentials, or refresh the installed background helpers on launch.
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        #endif
        if Self.isHolyGhosttyBundle {
            Self.purgeStaleDeliveredNotifications()
        }
        HolyDatabase.bootstrapIfNeeded()
        // A Dock launch carries none of the user's shell exports; capture the
        // login shell's now so archive research and embeddings find their
        // keys before anyone asks (see HolyLoginShellEnvironment).
        HolyLoginShellEnvironment.prime()
        HolyMigrationService.importLegacyWorkspaceIfNeeded()
        // Bounded cleanup runs on its own utility timer. A whole-file VACUUM
        // is an explicit menu action, never work on the launch/main thread.
        HolyWorkspaceDatabasePersistence.startRetentionMaintenance()
        // Generated helpers are versioned with the app: refresh Holy-owned
        // bridges the user already enabled so an app update never leaves a
        // stale helper running. A fresh install still goes through the menu.
        if Self.isHolyGhosttyBundle, !HolyCoordWakeConsumer.isHostedByTests {
            HolyAgentStateBridgeInstaller.ensureAutoInstalledRuntimes()
        }
        if HolyClaudeModelBridge.currentUserInstallationState() == .installed {
            _ = HolyClaudeModelBridge.installForCurrentUser()
        }
        if case .needsRepair = HolyClaudeUsageBridge.currentUserInstallationState() {
            _ = HolyClaudeUsageBridge.installForCurrentUser(
                policy: HolyClaudeUsagePolicy.fromUserDefaults()
            )
        }
        refreshClaudeModelIndicatorMenu()

        // System settings overrides
        UserDefaults.ghostty.register(defaults: [
            // Disable this so that repeated key events make it through to our terminal views.
            "ApplePressAndHoldEnabled": false,
        ])

        // Store our start time
        applicationLaunchTime = ProcessInfo.processInfo.systemUptime

        // Check if secure input was enabled when we last quit.
        if UserDefaults.ghostty.bool(forKey: "SecureInput") != SecureInput.shared.enabled {
            toggleSecureInput(self)
        }

        // Initial config loading
        ghosttyConfigDidChange(config: ghostty.config)

        // Start our update checker.
        updateController.startUpdater()

        // Register our service provider. This must happen after everything is initialized.
        NSApp.servicesProvider = ServiceProvider()

        // This registers the Ghostty => Services menu to exist.
        NSApp.servicesMenu = menuServices

        // Setup a local event monitor for app-level keyboard shortcuts. See
        // localEventHandler for more info why.
        _ = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown],
            handler: localEventHandler)

        // Notifications
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidBecomeKey),
            name: NSWindow.didBecomeKeyNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(quickTerminalDidChangeVisibility),
            name: .quickTerminalDidChangeVisibility,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(ghosttyConfigDidChange(_:)),
            name: .ghosttyConfigDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardSelectionDidChange(_:)),
            name: NSTextInputContext.keyboardSelectionDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(ghosttyBellDidRing(_:)),
            name: .ghosttyBellDidRing,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(terminalWindowHasBell(_:)),
            name: .terminalWindowBellDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(ghosttyNewWindow(_:)),
            name: Ghostty.Notification.ghosttyNewWindow,
            object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(ghosttyNewTab(_:)),
            name: Ghostty.Notification.ghosttyNewTab,
            object: nil)

        // Configure user notifications
        let actions = [
            UNNotificationAction(identifier: Ghostty.userNotificationActionShow, title: "Show")
        ]

        let center = UNUserNotificationCenter.current()

        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Ghostty.userNotificationCategory,
                actions: actions,
                intentIdentifiers: [],
                options: [.customDismissAction]
            )
        ])
        center.delegate = self

        // Observe our appearance so we can report the correct value to libghostty.
        self.appearanceObserver = NSApplication.shared.observe(
            \.effectiveAppearance,
             options: [.new, .initial]
        ) { _, change in
            guard let appearance = change.newValue else { return }
            guard let app = self.ghostty.app else { return }
            let scheme: ghostty_color_scheme_e
            if appearance.isDark {
                scheme = GHOSTTY_COLOR_SCHEME_DARK
            } else {
                scheme = GHOSTTY_COLOR_SCHEME_LIGHT
            }

            ghostty_app_set_color_scheme(app, scheme)
        }

        // Setup our menu
        setupMenuImages()

        // In-place compaction remains explicit. Online recovery copies start
        // after launch settles and never run on the main thread.
        if Self.isHolyGhosttyBundle {
            installHolyDatabaseMaintenanceMenuItem()
            HolyDatabaseBackupScheduler.start()
        }

        // Setup signal handlers
        setupSignals()

        switch Ghostty.launchSource {
        case .app:
            // Don't have to do anything.
            break

        case .zig_run, .cli:
            // Part of launch services (clicking an app, using `open`, etc.) activates
            // the application and brings it to the front. When using the CLI we don't
            // get this behavior, so we have to do it manually.

            // This never gets called until we click the dock icon. This forces it
            // activate immediately.
            applicationDidBecomeActive(.init(name: NSApplication.didBecomeActiveNotification))

            // We run in the background, this forces us to the front.
            DispatchQueue.main.async {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
                NSApp.unhide(nil)
                NSApp.arrangeInFront(nil)
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        // The current Apple Event is only valid while this call runs, so the
        // sender is read now and carried into the gate with the URL.
        let origin = HolyAutomationURLOrigin.from(
            appleEvent: NSAppleEventManager.shared().currentAppleEvent
        )
        Task { @MainActor in
            for url in urls {
                self.handleHolyAutomationURL(url, origin: origin)
            }
        }
    }

    /// Keeps explicit compaction and verified recovery export together.
    private func installHolyDatabaseMaintenanceMenuItem() {
        guard let appMenu = NSApp.mainMenu?.item(at: 0)?.submenu else { return }

        let title = "Compact Database Now"
        // Guard against a second insertion if the delegate ever re-runs launch.
        guard appMenu.item(withTitle: title) == nil else { return }

        let item = NSMenuItem(
            title: title,
            action: #selector(holyCompactDatabase(_:)),
            keyEquivalent: ""
        )
        item.target = self

        let export = NSMenuItem(
            title: "Export Recovery Backup…",
            action: #selector(holyExportRecoveryBackup(_:)),
            keyEquivalent: ""
        )
        export.target = self

        // Sit just above Services so the command groups with the app-level
        // actions rather than the window controls below it.
        let servicesIndex = appMenu.indexOfItem(withTitle: "Services")
        if servicesIndex > 0 {
            appMenu.insertItem(item, at: servicesIndex)
            appMenu.insertItem(.separator(), at: servicesIndex)
            appMenu.insertItem(export, at: servicesIndex + 2)
        } else {
            appMenu.addItem(.separator())
            appMenu.addItem(item)
            appMenu.addItem(export)
        }
    }

    @objc
    private func holyExportRecoveryBackup(_ sender: Any?) {
        let panel = NSSavePanel()
        panel.title = "Export Recovery Backup"
        panel.nameFieldStringValue = "holy-recovery-\(HolyDatabaseBackupScheduler.dayString(for: .now)).sqlite"
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            DispatchQueue.global(qos: .utility).async {
                let result = Result {
                    try HolyDatabaseMaintenance.createCompactedAppDatabaseCopy(at: destination)
                }
                DispatchQueue.main.async {
                    let alert = NSAlert()
                    switch result {
                    case let .success(report):
                        alert.alertStyle = .informational
                        alert.messageText = "Recovery Backup Exported"
                        let size = ByteCountFormatter.string(fromByteCount: report.compactedBytes, countStyle: .file)
                        alert.informativeText = "Verified \(size) (\(report.compactedBytes) bytes).\n\(report.destinationURL.path)"
                    case let .failure(error):
                        alert.alertStyle = .warning
                        alert.messageText = "Couldn’t Export Recovery Backup"
                        alert.informativeText = error.localizedDescription
                    }
                    alert.runModal()
                }
            }
        }
    }

    @objc
    private func holyCompactDatabase(_ sender: Any?) {
        // Force past the bloat gate — the user asked for it explicitly — while
        // still honoring the disk-space gate. The rewrite runs off the main
        // thread so a large reclaim never spins the UI.
        DispatchQueue.global(qos: .userInitiated).async {
            let decision = HolyDatabaseCompactor.maintainAppDatabaseIfNeeded(force: true)
            DispatchQueue.main.async {
                self.presentHolyCompactionResult(decision)
            }
        }
    }

    private func presentHolyCompactionResult(_ decision: HolyDatabaseCompactor.Decision?) {
        let alert = NSAlert()
        alert.alertStyle = .informational

        switch decision {
        case let .compacted(before, after):
            let reclaimed = ByteCountFormatter.string(
                fromByteCount: max(0, before.totalBytes - after.totalBytes),
                countStyle: .file
            )
            alert.messageText = "Database Compacted"
            alert.informativeText = "Reclaimed \(reclaimed) of disk space."
        case .skippedNotBloated:
            alert.messageText = "Database Already Compact"
            alert.informativeText = "There was no meaningful space to reclaim."
        case let .skippedInsufficientDisk(assessment, availableBytes):
            let needed = ByteCountFormatter.string(fromByteCount: assessment.totalBytes, countStyle: .file)
            let available = ByteCountFormatter.string(fromByteCount: availableBytes, countStyle: .file)
            alert.messageText = "Not Enough Free Disk"
            alert.informativeText = "Compaction needs about \(needed) of temporary free space; only \(available) is available."
        case .skippedUnknownDisk:
            alert.messageText = "Couldn’t Check Free Disk Space"
            alert.informativeText = "Compaction did not run because available disk space could not be verified."
        case nil:
            alert.messageText = "Couldn’t Compact the Database"
            alert.informativeText = "The database is busy or its preservation checks failed. Try again when sessions are quiet."
        }

        alert.runModal()
    }

    /// Internal rather than private so the entry-point tests can drive the
    /// exact path Launch Services uses for the URL scheme (mn-e9f9a9).
    @objc
    func handleGetURLEvent(
        _ event: NSAppleEventDescriptor,
        withReplyEvent replyEvent: NSAppleEventDescriptor
    ) {
        guard let urlString = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: urlString) else {
            return
        }

        let origin = HolyAutomationURLOrigin.from(appleEvent: event)
        Task { @MainActor in
            self.handleHolyAutomationURL(url, origin: origin)
        }
    }

    func applicationDidHide(_ notification: Notification) {
        // Keep track of our hidden state to restore properly
        self.hiddenState = .init()
    }

    @MainActor
    func applicationDidBecomeActive(_ notification: Notification) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        #endif
        // If we're back manually then clear the hidden state because macOS handles it.
        self.hiddenState = nil

        // First launch stuff
        if !applicationHasBecomeActive {
            applicationHasBecomeActive = true

            if Self.isHolyGhosttyBundle {
                undoManager.disableUndoRegistration()
                discardStandaloneTerminalWindowsForHolyWorkspaceLaunch()
                if HolyWorkspaceWindowController.all.isEmpty {
                    openWorkspaceWindow()
                } else {
                    HolyWorkspaceWindowController.preferred?.showAndActivate()
                }
                undoManager.enableUndoRegistration()
                // Once per Mac: finishing or dismissing it ends it for good.
                if let workspace = HolyWorkspaceWindowController.preferred {
                    HolyWelcomeSetupPresenter.shared.presentIfFirstRun(for: workspace.workspaceStore)
                }
                return
            }

            // Let's launch our first window. We only do this if we have no other windows. It
            // is possible to have other windows in a few scenarios:
            //   - if we're opening a URL since `application(_:openFile:)` is called before this.
            //   - if we're restoring from persisted state
            if HolyWorkspaceWindowController.all.isEmpty &&
                TerminalController.all.isEmpty &&
                derivedConfig.initialWindow {
                undoManager.disableUndoRegistration()
                openWorkspaceWindow()
                undoManager.enableUndoRegistration()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        Self.shouldAutomaticallyQuitAfterLastWindowClosed(configured: derivedConfig.shouldQuitAfterLastWindowClosed)
    }

    @MainActor
    static func shouldAutomaticallyQuitAfterLastWindowClosed(configured: Bool) -> Bool {
        // A workspace owns the empty roster as well as its terminal surfaces.
        // Surface teardown must never make it eligible for automatic quitting.
        return HolyWorkspaceWindowController.all.isEmpty && configured
    }

    @MainActor
    static func shouldConfirmQuit(
        isHolyBundle: Bool = AppDelegate.isHolyGhosttyBundle,
        ghosttyNeedsConfirm: Bool
    ) -> Bool {
        // Every Holy session is backed by tmux (local or over SSH), so closing
        // or quitting Holy only detaches viewers while sessions keep running.
        if isHolyBundle { return false }
        return ghosttyNeedsConfirm
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppDelegate.logger.error(
            "lifecycle: applicationShouldTerminate — windows=\(NSApplication.shared.windows.count) visible=\(NSApplication.shared.windows.filter(\.isVisible).count)"
        )
        let windows = NSApplication.shared.windows
        if windows.isEmpty { return .terminateNow }

        // If we've already accepted to install an update, then we don't need to
        // confirm quit. The user is already expecting the update to happen.
        if updateController.shouldTerminateWithoutWarning {
            return .terminateNow
        }

        // If the user is shutting down, restarting, or logging out, we don't confirm quit.
        why: if let event = NSAppleEventManager.shared().currentAppleEvent {
            // If all Ghostty windows are in the background (i.e. you Cmd-Q from the Cmd-Tab
            // view), then this is null. I don't know why (pun intended) but we have to
            // guard against it.
            guard let keyword = AEKeyword("why?") else { break why }

            if let why = event.attributeDescriptor(forKeyword: keyword) {
                switch why.typeCodeValue {
                case kAEShutDown, kAERestart, kAEReallyLogOut:
                    return .terminateNow

                default:
                    break
                }
            }
        }

        // If our app says we don't need to confirm, we can exit now.
        if !Self.shouldConfirmQuit(ghosttyNeedsConfirm: ghostty.needsConfirmQuit) {
            return .terminateNow
        }

        return terminate()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if !Self.isHolyGhosttyBundle {
            // Preserve upstream Ghostty behavior. Holy's authoritative agent
            // alerts must survive a clean relaunch because their event
            // watermark has already been persisted as delivered — but only
            // those; generic surface-bound banners are purged at next launch
            // (purgeStaleDeliveredNotifications), since a scoped async removal
            // cannot be trusted to complete during terminate.
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        }
    }

    /// Generic terminal banners (bell, command-finished) reference surface
    /// UUIDs that do not survive relaunch; left in Notification Center they
    /// are permanent dead clutter. Agent alerts (holy-agent| prefix) stay:
    /// their persisted watermark marks them delivered and they replay safely.
    private static func purgeStaleDeliveredNotifications() {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { delivered in
            let stale = delivered
                .map(\.request.identifier)
                .filter { !$0.hasPrefix(HolyAgentNotificationPolicy.requestIdentifierPrefix) }
            guard !stale.isEmpty else { return }
            center.removeDeliveredNotifications(withIdentifiers: stale)
        }
    }

    /// This is called when the application is already open and someone double-clicks the icon
    /// or clicks the dock icon.
    @MainActor
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // If we have visible windows then we allow macOS to do its default behavior
        // of focusing one of them.
        guard !flag else { return true }

        // If we have any windows in our terminal manager we don't do anything.
        // This is possible with flag set to false if there a race where the
        // window is still initializing and is not visible but the user clicked
        // the dock icon.
        guard HolyWorkspaceWindowController.all.isEmpty && TerminalController.all.isEmpty else { return true }

        // If the application isn't active yet then we don't want to process
        // this because we're not ready. This happens sometimes in Xcode runs
        // but I haven't seen it happen in releases. I'm unsure why.
        guard applicationHasBecomeActive else { return true }

        if #available(macOS 27.0, *) {
            // It seems that with macOS 27, running an App Intent against an already
            // running app (from Shortcuts, Spotlight, the `shortcuts` CLI, ...)
            // opens the app through LaunchServices in the background before the
            // intent is delivered, which we receive as a reopen event.
            //
            // Ignore reopens from the intents runner unless it asked for us to come to
            // the front to prevent creating two windows (#14107).
            let appIntentsRunnerBundleIdentifiers: Set<String> = [
                "com.apple.WorkflowKit.BackgroundShortcutRunner",
                "com.apple.shortcuts",
                "com.apple.siriactionsd",
            ]

            if let event = NSAppleEventManager.shared().currentAppleEvent,
               let sender = event.senderBundleIdentifier,
               appIntentsRunnerBundleIdentifiers.contains(sender),
               !event.expectsActivation {
                AppDelegate.logger.info("reopen triggered by shortcuts (\(sender)), ignoring...")
                return true
            }
        }

        // No visible windows, open a new one.
        openWorkspaceWindow()
        return false
    }

    @MainActor
    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        // `-e` makes existing path arguments part of the child command, but
        // AppKit also reports those paths as documents to open. Only consume
        // matching command arguments so unrelated Finder or Dock requests work.
        if commandLineOpenFileFilter.shouldIgnore(filename) {
            Self.logger.debug("ignoring command argument open-file event path=\(filename, privacy: .public)")
            return true
        }

        // Ghostty will validate as well but we can avoid creating an entirely new
        // surface by doing our own validation here. We can also show a useful error
        // this way.

        var isDirectory = ObjCBool(true)
        guard FileManager.default.fileExists(atPath: filename, isDirectory: &isDirectory) else { return false }

        // Set to true if confirmation is required before starting up the
        // new terminal.
        var requiresConfirm: Bool = false

        // Initialize the surface config which will be used to create the tab or window for the opened file.
        var config = Ghostty.SurfaceConfiguration()

        if isDirectory.boolValue {
            // When opening a directory, check the configuration to decide
            // whether to open in a new tab or new window.
            config.workingDirectory = filename
        } else {
            // Unconditionally require confirmation in the file execution case.
            // In the future I have ideas about making this more fine-grained if
            // we can not inherit of unsandboxed state. For now, we need to confirm
            // because there is a sandbox escape possible if a sandboxed application
            // somehow is tricked into `open`-ing a non-sandboxed application.
            requiresConfirm = true

            // Refuse to execute a file whose path contains control characters.
            //
            // We run the file by typing its quoted path into the shell (see
            // `initialInput` below). Quoting can't protect against control
            // characters, because they act as keys while being typed. For
            // example, a file named "Foo<Ctrl-U>ls<Return>" erases the quoted
            // path and runs `ls` instead. These characters are also invisible
            // in the confirmation dialog, so the user would be approving a
            // command they can't see. No legitimate file needs them, so we
            // reject the file outright. See
            // `Ghostty.Shell.containsControlCharacters` for more detail.
            guard !Ghostty.Shell.containsControlCharacters(filename) else {
                // `debugDescription` makes the hidden characters visible in the log.
                Self.logger.warning("refusing to execute file with control characters path=\(filename.debugDescription, privacy: .public)")
                let alert = NSAlert()
                alert.messageText = "Cannot Execute File"
                alert.informativeText = "This file's path contains hidden control characters, which could make Ghostty run a different command than the one shown."
                alert.addButton(withTitle: "OK")
                alert.alertStyle = .warning
                alert.runModal()
                return false
            }

            // When opening a file, we want to execute the file. To do this, we
            // don't override the command directly, because it won't load the
            // profile/rc files for the shell, which is super important on macOS
            // due to things like Homebrew. Instead, we set the command to
            // `<filename>; exit` which is what Terminal and iTerm2 do.
            config.initialInput = "\(Ghostty.Shell.quote(filename)); exit\n"

            // For commands executed directly, we want to ensure we wait after exit
            // because in most cases scripts don't block on exit and we don't want
            // the window to just flash closed once complete.
            config.waitAfterCommand = true

            // Set the parent directory to our working directory so that relative
            // paths in scripts work.
            config.workingDirectory = (filename as NSString).deletingLastPathComponent
        }

        if requiresConfirm {
            // Confirmation required. We use an app-wide NSAlert for now. In the future we
            // may want to show this as a sheet on the focused window (especially if we're
            // opening a tab). I'm not sure.
            let alert = NSAlert()
            alert.messageText = "Allow Holy Ghostty to execute \"\(filename)\"?"
            alert.addButton(withTitle: "Allow")
            alert.addButton(withTitle: "Cancel")
            alert.alertStyle = .warning
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                break

            default:
                return false
            }
        }

        switch ghostty.config.macosDockDropBehavior {
        case .new_tab:
            if let workspace = preferredWorkspace(createIfNeeded: false) {
                workspace.createSession(from: config)
            } else {
                openWorkspaceWindow(initialConfig: config)
            }
        case .new_window:
            openWorkspaceWindow(initialConfig: config)
        }

        return true
    }

    /// Setup signal handlers
    private func setupSignals() {
        // Register a signal handler for config reloading. It appears that all
        // of this is required. I've commented each line because its a bit unclear.
        // Warning: signal handlers don't work when run via Xcode. They have to be
        // run on a real app bundle.

        // We need to ignore signals we register with makeSignalSource or they
        // don't seem to handle.
        signal(SIGUSR2, SIG_IGN)

        // Make the signal source and register our event handle. We keep a weak
        // ref to ourself so we don't create a retain cycle.
        let sigusr2 = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
        sigusr2.setEventHandler { [weak self] in
            guard let self else { return }
            Ghostty.logger.info("reloading configuration in response to SIGUSR2")
            self.ghostty.reloadConfig()
        }

        // The signal source starts unactivated, so we have to resume it once
        // we setup the event handler.
        sigusr2.resume()

        // We need to keep a strong reference to it so it isn't disabled.
        signals.append(sigusr2)
    }

    // MARK: Notifications and Events

    /// This handles events from the NSEvent.addLocalEventMonitor. We use this so we can get
    /// events without any terminal windows open.
    private func localEventHandler(_ event: NSEvent) -> NSEvent? {
        return switch event.type {
        case .keyDown:
            localEventKeyDown(event)

        default:
            event
        }
    }

    private func localEventKeyDown(_ event: NSEvent) -> NSEvent? {
        // If the tab overview is visible and escape is pressed, close it.
        // This can't POSSIBLY be right and is probably a FirstResponder problem
        // that we should handle elsewhere in our program. But this works and it
        // is guarded by the tab overview currently showing.
        if event.keyCode == 0x35, // Escape key
           let window = NSApp.keyWindow,
           let tabGroup = window.tabGroup,
           tabGroup.isOverviewVisible {
            window.toggleTabOverview(nil)
            return nil
        }

        // If we have a main window then we don't process any of the keys
        // because we let it capture and propagate.
        guard NSApp.mainWindow == nil else { return event }

        // If this event as-is would result in a key binding then we send it.
        if let app = ghostty.app, let config = ghostty.config.config {
            var ghosttyEvent = event.ghosttyKeyEvent(GHOSTTY_ACTION_PRESS)
            let match = (event.characters ?? "").withCString { ptr in
                ghosttyEvent.text = ptr
                if !ghostty_config_key_is_binding(config, ghosttyEvent) {
                    return false
                }

                return ghostty_app_key(app, ghosttyEvent)
            }

            // If the key was handled by Ghostty we stop the event chain. If
            // the key wasn't handled then we let it fall through and continue
            // processing. This is important because some bindings may have no
            // affect at this scope.
            if match {
                return nil
            }
        }

        // If this event would be handled by our menu then we do nothing.
        if let mainMenu = NSApp.mainMenu,
           mainMenu.performKeyEquivalent(with: event) {
            return nil
        }

        // If we reach this point then we try to process the key event
        // through the Ghostty key mechanism.

        // Ghostty must be loaded
        guard let ghostty = self.ghostty.app else { return event }

        // Build our event input and call ghostty
        if ghostty_app_key(ghostty, event.ghosttyKeyEvent(GHOSTTY_ACTION_PRESS)) {
            // The key was used so we want to stop it from going to our Mac app
            Ghostty.logger.debug("local key event handled event=\(event, privacy: .public)")
            return nil
        }

        return event
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        syncFloatOnTopMenu(notification.object as? NSWindow)
    }

    @objc private func quickTerminalDidChangeVisibility(_ notification: Notification) {
        guard let quickController = notification.object as? QuickTerminalController else { return }
        self.menuQuickTerminal?.state = if quickController.visible { .on } else { .off }
    }

    @objc private func ghosttyConfigDidChange(_ notification: Notification) {
        // We only care if the configuration is a global configuration, not a surface one.
        guard notification.object == nil else { return }

        // Get our managed configuration object out
        guard let config = notification.userInfo?[
            Notification.Name.GhosttyConfigChangeKey
        ] as? Ghostty.Config else { return }

        ghosttyConfigDidChange(config: config)
    }

    @MainActor @objc private func keyboardSelectionDidChange(_ notification: Notification) {
        syncMenuShortcuts(ghostty.config)
        TerminalController.all.forEach { $0.relabelTabs() }
    }

    @objc private func ghosttyBellDidRing(_ notification: Notification) {
        if ghostty.config.bellFeatures.contains(.system) {
            NSSound.beep()
        }

        if ghostty.config.bellFeatures.contains(.audio) {
            if let configPath = ghostty.config.bellAudioPath,
               let sound = NSSound(contentsOfFile: configPath.path, byReference: false) {
                sound.volume = ghostty.config.bellAudioVolume
                sound.play()
            }
        }

        if ghostty.config.bellFeatures.contains(.attention) {
            // Bounce the dock icon if we're not focused.
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    @objc private func terminalWindowHasBell(_ notification: Notification) {
        guard notification.object is BaseTerminalController else { return }
        syncDockBadge()
    }

    private func requestBadgeAuthorizationAndSet(_ center: UNUserNotificationCenter) {
        center.requestAuthorization(options: [.badge]) { granted, error in
            if let error = error {
                Self.logger.warning("Error requesting badge authorization: \(error, privacy: .public)")
                return
            }

            // Permission granted, set the badge
            if granted {
                DispatchQueue.main.async {
                    self.setDockBadge()
                }
            }
        }
    }

    private func syncDockBadge() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized:
                // If we're authorized and allow badges, then set the badge.
                if settings.badgeSetting == .enabled {
                    DispatchQueue.main.async {
                        self.setDockBadge()
                    }
                } else if settings.badgeSetting == .notSupported {
                    // If badge setting is not supported, we may be in a sandbox that doesn't allow it.
                    // We can still attempt to set the badge and hope for the best, but we should also
                    // request authorization just in case it is a permissions issue.
                    self.requestBadgeAuthorizationAndSet(center)
                }

            case .notDetermined:
                // Not determined yet, request authorization for badge
                self.requestBadgeAuthorizationAndSet(center)

            case .denied, .provisional, .ephemeral:
                // In these known non-authorized states, do not attempt to set the badge.
                break

            @unknown default:
                // Handle future unknown states by doing nothing.
                break
            }
        }
    }

    @MainActor
    @objc private func ghosttyNewWindow(_ notification: Notification) {
        let configAny = notification.userInfo?[Ghostty.Notification.NewSurfaceConfigKey]
        let config = configAny as? Ghostty.SurfaceConfiguration
        if let surfaceView = notification.object as? Ghostty.SurfaceView,
           let workspace = surfaceView.window?.windowController as? HolyWorkspaceWindowController {
            workspace.createSession(from: config)
        } else {
            if let workspace = preferredWorkspace(createIfNeeded: false) {
                workspace.createSession(from: config)
            } else {
                openWorkspaceWindow(initialConfig: config)
            }
        }
    }

    @MainActor
    @objc private func ghosttyNewTab(_ notification: Notification) {
        guard let surfaceView = notification.object as? Ghostty.SurfaceView else { return }
        let configAny = notification.userInfo?[Ghostty.Notification.NewSurfaceConfigKey]
        let config = configAny as? Ghostty.SurfaceConfiguration
        if let workspace = surfaceView.window?.windowController as? HolyWorkspaceWindowController {
            workspace.createSession(from: config)
            return
        }

        guard let window = surfaceView.window else { return }
        guard window.windowController is TerminalController else { return }
        _ = TerminalController.newTab(ghostty, from: window, withBaseConfig: config)
    }

    private func setDockBadge() {
        let bellCount = NSApp.windows
            .compactMap { $0.windowController as? BaseTerminalController }
            .reduce(0) { $0 + ($1.bell ? 1 : 0) }
        let wantsBadge = ghostty.config.bellFeatures.contains(.attention) && bellCount > 0
        let label = wantsBadge ? (bellCount > 99 ? "99+" : String(bellCount)) : nil
        NSApp.dockTile.badgeLabel = label
        NSApp.dockTile.display()
    }

    private func ghosttyConfigDidChange(config: Ghostty.Config) {
        // Update the config we need to store
        self.derivedConfig = DerivedConfig(config)

        // Depending on the "window-save-state" setting we have to set the NSQuitAlwaysKeepsWindows
        // configuration. This is the only way to carefully control whether macOS invokes the
        // state restoration system.
        if Self.isHolyGhosttyBundle {
            UserDefaults.ghostty.setValue(false, forKey: "NSQuitAlwaysKeepsWindows")
        } else {
            switch config.windowSaveState {
            case "never": UserDefaults.ghostty.setValue(false, forKey: "NSQuitAlwaysKeepsWindows")
            case "always": UserDefaults.ghostty.setValue(true, forKey: "NSQuitAlwaysKeepsWindows")
            case "default": fallthrough
            default: UserDefaults.ghostty.removeObject(forKey: "NSQuitAlwaysKeepsWindows")
            }
        }

        // Sync our auto-update settings. If SUEnableAutomaticChecks (in our Info.plist) is
        // explicitly false (NO), auto-updates are disabled. Otherwise, we use the behavior
        // defined by our "auto-update" configuration (if set) or fall back to Sparkle
        // user-based defaults.
        if Bundle.main.infoDictionary?["SUEnableAutomaticChecks"] as? Bool == false {
            updateController.updater.automaticallyChecksForUpdates = false
            updateController.updater.automaticallyDownloadsUpdates = false
        } else if let autoUpdate = config.autoUpdate {
            updateController.updater.automaticallyChecksForUpdates =
                autoUpdate == .check || autoUpdate == .download
            updateController.updater.automaticallyDownloadsUpdates =
                autoUpdate == .download
            /*
             To test `auto-update` easily, uncomment the line below and
             delete `SUEnableAutomaticChecks` in Ghostty-Info.plist.

             Note: When `auto-update = download`, you may need to
             `Clean Build Folder` if a background install has already begun.
             */
            // updateController.updater.checkForUpdatesInBackground()
        }

        // Config could change keybindings, so update everything that depends on that
        DispatchQueue.main.async {
            self.syncMenuShortcuts(config)
        }
        TerminalController.all.forEach { $0.relabelTabs() }

        // Update our badge since config can change what we show.
        syncDockBadge()

        // Config could change window appearance. We wrap this in an async queue because when
        // this is called as part of application launch it can deadlock with an internal
        // AppKit mutex on the appearance.
        DispatchQueue.main.async { self.syncAppearance(config: config) }

        // Decide whether to hide/unhide app from dock and app switcher
        switch config.macosHidden {
        case .never:
            NSApp.setActivationPolicy(.regular)

        case .always:
            NSApp.setActivationPolicy(.accessory)
        }

        // If we have configuration errors, we need to show them.
        let c = ConfigurationErrorsController.sharedInstance
        c.errors = config.errors
        if c.errors.count > 0 {
            if c.window == nil || !c.window!.isVisible {
                c.showWindow(self)
            }
        }

        // We need to handle our global event tap depending on if there are global
        // events that we care about in Ghostty.
        if ghostty_app_has_global_keybinds(ghostty.app!) {
            if timeSinceLaunch > 5 {
                // If the process has been running for awhile we enable right away
                // because no windows are likely to pop up.
                GlobalEventTap.shared.enable()
            } else {
                // If the process just started, we wait a couple seconds to allow
                // the initial windows and so on to load so our permissions dialog
                // doesn't get buried.
                DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(2)) {
                    GlobalEventTap.shared.enable()
                }
            }
        } else {
            GlobalEventTap.shared.disable()
        }

        updateAppIcon(from: config)
    }

    /// Sync the appearance of our app with the theme specified in the config.
    private func syncAppearance(config: Ghostty.Config) {
        NSApplication.shared.appearance = .init(ghosttyConfig: config)
    }

    private func updateAppIcon(from config: Ghostty.Config) {
        Task.detached {
            await self.appIconUpdater.update(icon: AppIcon(config: config))
        }
    }

    // MARK: - Restorable State

    /// We support NSSecureCoding for restorable state. Required as of macOS Sonoma (14) but a good idea anyways.
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        return !Self.isHolyGhosttyBundle
    }

    func application(_ app: NSApplication, willEncodeRestorableState coder: NSCoder) {
        Self.logger.debug("application will save window state")

        guard !Self.isHolyGhosttyBundle else { return }
        guard ghostty.config.windowSaveState != "never" else { return }

        // Encode our quick terminal state if we have it.
        switch quickTerminalControllerState {
        case .initialized(let controller) where controller.restorable:
            let data = QuickTerminalRestorableState(from: controller)
            data.encode(with: coder)

        case .pendingRestore(let state):
            state.encode(with: coder)

        default:
            break
        }
    }

    func application(_ app: NSApplication, didDecodeRestorableState coder: NSCoder) {
        Self.logger.debug("application will restore window state")

        // Decode our quick terminal state.
        if !Self.isHolyGhosttyBundle,
            ghostty.config.windowSaveState != "never",
            let state = QuickTerminalRestorableState(coder: coder) {
            quickTerminalControllerState = .pendingRestore(state)
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor [weak self] in
            self?.ghostty.handleUserNotification(response: didReceive)
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        Task { @MainActor [weak self] in
            let shouldPresent = self?.ghostty.shouldPresentNotification(notification: willPresent) ?? false
            let options: UNNotificationPresentationOptions = shouldPresent ? [.banner, .sound] : []
            completionHandler(options)
        }
    }

    // MARK: - GhosttyAppDelegate

    @MainActor
    func findSurface(forUUID uuid: UUID) -> Ghostty.SurfaceView? {
        for workspace in HolyWorkspaceWindowController.all {
            if let view = workspace.findSurface(id: uuid) {
                return view
            }
        }

        for c in TerminalController.all {
            for view in c.surfaceTree where view.id == uuid {
                return view
            }
        }

        return nil
    }

    // MARK: - Global State

    func setSecureInput(_ mode: Ghostty.SetSecureInput) {
        let input = SecureInput.shared
        switch mode {
        case .on:
            input.global = true

        case .off:
            input.global = false

        case .toggle:
            input.global.toggle()
        }
        self.menuSecureInput?.state = if input.global { .on } else { .off }
        UserDefaults.ghostty.set(input.global, forKey: "SecureInput")
    }

    // MARK: - IB Actions

    @IBAction func openConfig(_ sender: Any?) {
        ghostty.openConfig()
    }

    @IBAction func reloadConfig(_ sender: Any?) {
        ghostty.reloadConfig()
    }

    @IBAction func toggleClaudeModelIndicator(_ sender: Any?) {
        switch HolyClaudeModelBridge.currentUserInstallationState() {
        case .notInstalled:
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Enable Claude model indicator?"
            alert.informativeText = "Holy will add a Claude Code status-line command to ~/.claude/settings.json. It reports the live model to Holy's green tmux bar. Existing custom status lines are never replaced."
            alert.addButton(withTitle: "Enable")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            _ = HolyClaudeModelBridge.installForCurrentUser()

        case .installed:
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Disable Claude model indicator?"
            alert.informativeText = "Holy will remove only its own Claude status-line command and generated helper. Your other Claude settings stay unchanged."
            alert.addButton(withTitle: "Disable")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            _ = HolyClaudeModelBridge.removeForCurrentUser()

        case .blockedByExistingStatusLine:
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Claude already has a custom status line"
            alert.informativeText = "Holy left it unchanged. Remove or combine that status line yourself before enabling Holy's model indicator."
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }

        refreshClaudeModelIndicatorMenu()
    }

    @objc
    private func toggleAgentStateIndicators(_ sender: Any?) {
        presentManageHosts(sender)
    }

    private func installAgentStateIndicatorMenuIfNeeded() {
        guard Self.isHolyGhosttyBundle,
              menuAgentStateIndicators == nil,
              let modelItem = menuClaudeModelIndicator,
              let menu = modelItem.menu else { return }

        let item = NSMenuItem(
            title: "CLI Readiness and Agent Indicators…",
            action: #selector(toggleAgentStateIndicators(_:)),
            keyEquivalent: ""
        )
        item.target = self
        let modelIndex = menu.index(of: modelItem)
        menu.insertItem(item, at: max(0, modelIndex))
        menuAgentStateIndicators = item

        let usageItem = NSMenuItem(
            title: "Enable Claude Usage Guard…",
            action: #selector(toggleClaudeUsageGuard(_:)),
            keyEquivalent: ""
        )
        usageItem.target = self
        menu.insertItem(usageItem, at: max(0, menu.index(of: modelItem) + 1))
        menuClaudeUsageGuard = usageItem

        // The holy-ghostty://spawn route ships refused; these two checkboxes
        // are the opt-in the gate reads (mn-e9f9a9).
        let spawnItem = NSMenuItem(
            title: "Allow Spawn URLs",
            action: #selector(toggleAllowSpawnURL(_:)),
            keyEquivalent: ""
        )
        spawnItem.target = self
        menu.insertItem(spawnItem, at: max(0, menu.index(of: usageItem) + 1))
        menuAllowSpawnURL = spawnItem

        let commandsItem = NSMenuItem(
            title: "Allow Commands in Spawn URLs",
            action: #selector(toggleAllowSpawnURLCommands(_:)),
            keyEquivalent: ""
        )
        commandsItem.target = self
        menu.insertItem(commandsItem, at: max(0, menu.index(of: spawnItem) + 1))
        menuAllowSpawnURLCommands = commandsItem
    }

    @IBAction func toggleAllowSpawnURL(_ sender: Any?) {
        defer { refreshHolyAutomationURLMenu() }
        let key = HolyAutomationURLGate.Policy.DefaultsKey.allowSpawnURL
        if UserDefaults.standard.bool(forKey: key) {
            UserDefaults.standard.set(false, forKey: key)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Allow spawn URLs?"
        alert.informativeText = """
        Any web page, mail, document, or app can open a holy-ghostty://spawn link. With this on, Holy shows each request in a confirmation sheet naming its runtime, host, directory, and command, and nothing runs until you click Create Session. Commands and initial input stay refused unless Allow Commands in Spawn URLs is also on. Every request is logged with its full URL.
        """
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Allow")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        UserDefaults.standard.set(true, forKey: key)
    }

    @IBAction func toggleAllowSpawnURLCommands(_ sender: Any?) {
        defer { refreshHolyAutomationURLMenu() }
        let key = HolyAutomationURLGate.Policy.DefaultsKey.allowSpawnURLCommands
        if UserDefaults.standard.bool(forKey: key) {
            UserDefaults.standard.set(false, forKey: key)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Allow commands in spawn URLs?"
        alert.informativeText = """
        A spawn link may then carry a command, a bootstrap command, or initial input, which Holy runs in the new session's shell once you click Create Session in the confirmation sheet. Leave this off unless your own automations need it; Allow Spawn URLs must also be on for any spawn link to be considered.
        """
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Allow")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        UserDefaults.standard.set(true, forKey: key)
    }

    private func refreshHolyAutomationURLMenu() {
        guard Self.isHolyGhosttyBundle else {
            menuAllowSpawnURL?.isHidden = true
            menuAllowSpawnURLCommands?.isHidden = true
            return
        }
        let policy = HolyAutomationURLGate.Policy.fromUserDefaults()
        menuAllowSpawnURL?.isHidden = false
        menuAllowSpawnURL?.state = policy.allowSpawnURL ? .on : .off
        menuAllowSpawnURLCommands?.isHidden = false
        menuAllowSpawnURLCommands?.state = policy.allowSpawnURLCommands ? .on : .off
    }

    @IBAction func toggleClaudeUsageGuard(_ sender: Any?) {
        defer { refreshClaudeUsageGuardMenu() }
        let policy = HolyClaudeUsagePolicy.fromUserDefaults()
        switch HolyClaudeUsageBridge.currentUserInstallationState() {
        case .notInstalled, .needsRepair:
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Enable Claude usage guard?"
            alert.informativeText = """
            Holy will poll Anthropic's usage endpoint with the signed-in Claude Code account's keychain token (read over a pipe, sent only as a header) and show the 5-hour, weekly, and per-model windows in the sidebar. It also adds a Holy-owned hook on PreToolUse and UserPromptSubmit that tells every running Claude session to mention the limit at \(Int(policy.warnPercent))%, to start no new subagents at \(Int(policy.restrainPercent))%, and to pause with a note at \(Int(policy.criticalPercent))%. Percent is the only trigger: Holy never projects time to a cap. Other hooks and settings stay unchanged. Settings: defaults write org.holyghostty.app holy.claudeUsage.warnPercent | restrainPercent | criticalPercent | pollSeconds | leadMinutes (how long a manual wrap-up stands).
            """
            alert.addButton(withTitle: "Enable")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            guard HolyClaudeUsageBridge.installForCurrentUser(policy: policy) != nil else {
                let failure = NSAlert()
                failure.alertStyle = .warning
                failure.messageText = "Could not enable Claude usage guard"
                failure.informativeText = "Holy left other Claude settings unchanged. Check the app log for the exact file error."
                failure.addButton(withTitle: "OK")
                failure.runModal()
                return
            }
            if HolyClaudeModelBridge.currentUserInstallationState() == .notInstalled {
                let hint = NSAlert()
                hint.alertStyle = .informational
                hint.messageText = "Claude usage guard enabled"
                hint.informativeText = "Tip: also enable the Claude Model Indicator. Its status line reports each session's own 5-hour and weekly windows, which keeps the guard accurate for sessions still running under a previous account after you switch."
                hint.addButton(withTitle: "OK")
                hint.runModal()
            }

        case .installed:
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Disable Claude usage guard?"
            alert.informativeText = "Holy will remove only its own usage hooks and generated helpers. Usage history stays on disk so re-enabling starts with context."
            alert.addButton(withTitle: "Disable")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            _ = HolyClaudeUsageBridge.removeForCurrentUser()
        }
    }

    private func refreshClaudeUsageGuardMenu() {
        guard Self.isHolyGhosttyBundle else {
            menuClaudeUsageGuard?.isHidden = true
            return
        }
        menuClaudeUsageGuard?.isHidden = false
        switch HolyClaudeUsageBridge.currentUserInstallationState() {
        case .notInstalled:
            menuClaudeUsageGuard?.title = "Enable Claude Usage Guard…"
        case .installed:
            menuClaudeUsageGuard?.title = "Disable Claude Usage Guard…"
        case .needsRepair:
            menuClaudeUsageGuard?.title = "Repair Claude Usage Guard…"
        }
    }

    private func refreshAgentStateIndicatorMenu() {
        installAgentStateIndicatorMenuIfNeeded()
        guard Self.isHolyGhosttyBundle else {
            menuAgentStateIndicators?.isHidden = true
            return
        }
        menuAgentStateIndicators?.isHidden = false
        menuAgentStateIndicators?.title = "CLI Readiness and Agent Indicators…"
    }

    private func refreshClaudeModelIndicatorMenu() {
        refreshAgentStateIndicatorMenu()
        refreshClaudeUsageGuardMenu()
        refreshHolyAutomationURLMenu()
        guard Self.isHolyGhosttyBundle else {
            menuClaudeModelIndicator?.isHidden = true
            return
        }
        menuClaudeModelIndicator?.isHidden = false
        switch HolyClaudeModelBridge.currentUserInstallationState() {
        case .notInstalled:
            menuClaudeModelIndicator?.title = "Enable Claude Model Indicator…"
        case .installed:
            menuClaudeModelIndicator?.title = "Disable Claude Model Indicator…"
        case .blockedByExistingStatusLine:
            menuClaudeModelIndicator?.title = "Claude Model Indicator Unavailable…"
        }
    }

    @IBAction func checkForUpdates(_ sender: Any?) {
        updateController.checkForUpdates()
        // UpdateSimulator.happyPath.simulate(with: updateViewModel)
    }

    @MainActor
    @IBAction func newWindow(_ sender: Any?) {
        if let workspace = preferredWorkspace(createIfNeeded: true) {
            workspace.createSession(from: nil)
        }
    }

    /// The workspace the menu bar should act on: the key window's, else the
    /// preferred/first existing workspace. Used by the session/pane menu items
    /// so they behave like the in-window rail controls regardless of focus.
    @MainActor
    private var menuTargetWorkspace: HolyWorkspaceWindowController? {
        (NSApp.keyWindow?.windowController as? HolyWorkspaceWindowController)
            ?? HolyWorkspaceWindowController.preferred
            ?? HolyWorkspaceWindowController.all.first
    }

    // "New tmux" — mirrors the roster's New button: add a tmux-backed shell to
    // the current workspace in place. Only opens a window if none exists.
    @MainActor
    @IBAction func newTab(_ sender: Any?) {
        guard let workspace = menuTargetWorkspace else {
            openWorkspaceWindow()
            return
        }
        _ = workspace.workspaceStore.createSessionFromDefaultLaunchProfile()
    }

    @MainActor
    @IBAction func splitRight(_ sender: Any?) {
        menuTargetWorkspace?.workspaceStore.splitPaneRight()
    }

    @MainActor
    @IBAction func splitDown(_ sender: Any?) {
        menuTargetWorkspace?.workspaceStore.splitPaneDown()
    }

    @MainActor
    @IBAction func close(_ sender: Any?) {
        guard let keyWindow = NSApp.keyWindow,
              let workspace = keyWindow.windowController as? HolyWorkspaceWindowController else {
            return
        }

        workspace.closeSelectedSessionIfAvailable()
    }

    @MainActor
    @IBAction func closeWindow(_ sender: Any?) {
        guard let keyWindow = NSApp.keyWindow else { return }
        if let workspace = keyWindow.windowController as? HolyWorkspaceWindowController {
            workspace.closeWorkspaceWindow()
        } else {
            keyWindow.performClose(sender)
        }
    }

    @MainActor
    @IBAction func closeAllWindows(_ sender: Any?) {
        HolyWorkspaceWindowController.all.forEach { $0.close() }
        TerminalController.closeAllWindows()
        AboutController.shared.hide()
    }

    @IBAction func showAbout(_ sender: Any?) {
        AboutController.shared.show()
    }

    @IBAction func presentWelcomeSetup(_ sender: Any?) {
        guard let workspace = preferredWorkspace(createIfNeeded: true) else { return }
        workspace.showAndActivate()
        HolyWelcomeSetupPresenter.shared.present(for: workspace.workspaceStore)
    }

    @IBAction func showHelp(_ sender: Any) {
        guard let url = URL(string: "https://ghostty.org/docs") else { return }
        NSWorkspace.shared.open(url)
    }

    @IBAction func toggleSecureInput(_ sender: Any) {
        setSecureInput(.toggle)
    }

    @discardableResult
    @MainActor
    private func openWorkspaceWindow(
        initialConfig: Ghostty.SurfaceConfiguration? = nil
    ) -> HolyWorkspaceWindowController {
        if let controller = HolyWorkspaceWindowController.preferred {
            if let initialConfig {
                controller.createSession(from: initialConfig)
            } else {
                controller.showAndActivate()
            }
            return controller
        }

        let controller = HolyWorkspaceWindowController(
            ghostty: ghostty,
            initialConfig: initialConfig,
            seedDefaultSession: Self.isHolyGhosttyBundle ? false : nil
        )
        controller.showAndActivate()
        return controller
    }

    @MainActor
    private func discardStandaloneTerminalWindowsForHolyWorkspaceLaunch() {
        TerminalController.all.forEach { controller in
            controller.closeWindowImmediately()
        }
    }

    @MainActor
    func automationWorkspaceController() -> HolyWorkspaceWindowController {
        if let preferred = HolyWorkspaceWindowController.preferred {
            return preferred
        }

        return HolyWorkspaceWindowController(
            ghostty: ghostty,
            initialConfig: nil,
            seedDefaultSession: false
        )
    }

    @discardableResult
    @MainActor
    func createAutomatedHolySession(
        with launchSpec: HolySessionLaunchSpec,
        origin: HolySessionEventOrigin = .automation
    ) -> HolySession? {
        automationWorkspaceController().createSession(with: launchSpec, origin: origin)
    }

    @MainActor
    private func preferredWorkspace(
        createIfNeeded: Bool,
        initialConfig: Ghostty.SurfaceConfiguration? = nil
    ) -> HolyWorkspaceWindowController? {
        if let preferred = HolyWorkspaceWindowController.preferred {
            return preferred
        }

        guard createIfNeeded else { return nil }
        return openWorkspaceWindow(initialConfig: initialConfig)
    }

    @IBAction func toggleQuickTerminal(_ sender: Any) {
        quickController.toggle()
    }

    /// App-level fallback for View ▸ Restore Sessions…. The menu item
    /// targets the first responder; when the key window's chain misses the
    /// workspace controller (an open sheet, a plain terminal window), the
    /// chain still ends at this delegate — without this the "durable" entry
    /// greys out and reads as gone (mn-9a6145 D5b).
    @IBAction func presentCrashRestore(_ sender: Any?) {
        guard let workspace = preferredWorkspace(createIfNeeded: false) else { return }
        workspace.showAndActivate()
        workspace.workspaceStore.presentRestore()
    }

    /// Keep the Inbox Panel action enabled so Command-I can restore its workspace.
    @IBAction func toggleInboxPanel(_ sender: Any?) {
        guard let workspace = preferredWorkspace(createIfNeeded: false) else { return }
        workspace.showAndActivate()
        workspace.workspaceStore.toggleInboxPanel()
    }

    @IBAction func createRemoteSSHHost(_ sender: Any?) {
        guard let workspace = preferredWorkspace(createIfNeeded: false) else { return }
        workspace.showAndActivate()
        workspace.workspaceStore.createAndPresentManageHosts()
    }

    @IBAction func importHostsFromSSHConfig(_ sender: Any?) {
        guard let workspace = preferredWorkspace(createIfNeeded: false) else { return }
        workspace.showAndActivate()
        workspace.workspaceStore.importRemoteHostsFromSSHConfig()
        workspace.workspaceStore.presentManageHosts()
    }

    @IBAction func importHostsFromTailscale(_ sender: Any?) {
        guard let workspace = preferredWorkspace(createIfNeeded: false) else { return }
        workspace.showAndActivate()
        workspace.workspaceStore.importRemoteHostsFromTailscale()
        workspace.workspaceStore.presentManageHosts()
    }

    @IBAction func presentManageHosts(_ sender: Any?) {
        guard let workspace = preferredWorkspace(createIfNeeded: false) else { return }
        workspace.showAndActivate()
        workspace.workspaceStore.presentManageHosts()
    }

    @IBAction func presentAttachSessions(_ sender: Any?) {
        guard let workspace = preferredWorkspace(createIfNeeded: false) else { return }
        workspace.showAndActivate()
        workspace.workspaceStore.presentRemoteHosts()
    }

    @IBAction func createNewDefaultSession(_ sender: Any?) {
        guard let workspace = preferredWorkspace(createIfNeeded: true) else { return }
        workspace.showAndActivate()
        _ = workspace.workspaceStore.createSessionFromDefaultLaunchProfile()
    }

    @IBAction func presentShellFolderLaunchSheet(_ sender: Any?) {
        guard let workspace = preferredWorkspace(createIfNeeded: true) else { return }
        workspace.showAndActivate()
        workspace.presentShellFolderLaunchSheet(sender)
    }

    @IBAction func presentHarnessLaunchMenuItem(_ sender: NSMenuItem?) {
        guard let workspace = preferredWorkspace(createIfNeeded: true) else { return }
        workspace.showAndActivate()
        workspace.presentHarnessLaunchMenuItem(sender)
    }

    @IBAction func launchSessionHostMenuItem(_ sender: NSMenuItem?) {
        guard let workspace = preferredWorkspace(createIfNeeded: true) else { return }
        workspace.showAndActivate()
        workspace.launchSessionHostMenuItem(sender)
    }

    @IBAction func selectDefaultSessionHostMenuItem(_ sender: NSMenuItem?) {
        guard let workspace = preferredWorkspace(createIfNeeded: false) else { return }
        workspace.selectDefaultSessionHostMenuItem(sender)
    }

    @IBAction func duplicateSelectedRosterSession(_ sender: Any?) {
        guard let workspace = preferredWorkspace(createIfNeeded: false) else { return }
        workspace.duplicateSelectedRosterSession(sender)
    }

    @IBAction func reattachSelectedRosterSession(_ sender: Any?) {
        guard let workspace = preferredWorkspace(createIfNeeded: false) else { return }
        workspace.reattachSelectedRosterSession(sender)
    }

    @IBAction func detachSelectedRosterSession(_ sender: Any?) {
        guard let workspace = preferredWorkspace(createIfNeeded: false) else { return }
        workspace.detachSelectedRosterSession(sender)
    }

    @IBAction func killSelectedRosterSession(_ sender: Any?) {
        guard let workspace = preferredWorkspace(createIfNeeded: false) else { return }
        workspace.killSelectedRosterSession(sender)
    }

    @IBAction func presentWorkerSweep(_ sender: Any?) {
        guard let workspace = preferredWorkspace(createIfNeeded: false) else { return }
        workspace.showAndActivate()
        workspace.presentWorkerSweep(sender)
    }

    @IBAction func presentSessionHistory(_ sender: Any?) {
        guard let workspace = preferredWorkspace(createIfNeeded: false) else { return }
        workspace.showAndActivate()
        workspace.presentSessionHistory(sender)
    }

    @IBAction func presentClaudeUsage(_ sender: Any?) {
        guard let workspace = preferredWorkspace(createIfNeeded: false) else { return }
        workspace.showAndActivate()
        workspace.presentClaudeUsage(sender)
    }

    @IBAction func toggleKeepAwakeWhileRemoteAttached(_ sender: Any?) {
        let controllers = HolyWorkspaceWindowController.all
        if let first = controllers.first {
            first.toggleKeepAwakeWhileRemoteAttached(sender)
        } else {
            let next = !HolyWorkspaceStore.readKeepAwakePreference()
            UserDefaults.standard.set(next, forKey: HolyWorkspaceStore.keepAwakeDefaultsKey)
        }
    }

    @MainActor
    func menuNeedsUpdate(_ menu: NSMenu) {
        let store = menuTargetWorkspace?.workspaceStore
        if menu === menuNewHarnessSession {
            HolySessionMenuBuilder.populateHarnessesMenu(menu, from: store)
        } else if menu === menuNewShellOn {
            HolySessionMenuBuilder.populateHostsMenu(menu, from: store)
        }
    }

    /// Every `holy-ghostty://` URL lands here, from Launch Services, from the
    /// Apple Event handler, or from a Command-click on a Manna link. The gate
    /// decides; this method only carries out its verdict and writes the audit
    /// line. A spawn creates nothing until the confirmation sheet's
    /// non-default button is clicked (mn-e9f9a9).
    @MainActor
    func handleHolyAutomationURL(
        _ url: URL,
        from source: Ghostty.SurfaceView? = nil,
        origin: HolyAutomationURLOrigin? = nil
    ) {
        let hooks = holyAutomationURLHooks
        let policy = hooks.policy?() ?? HolyAutomationURLGate.Policy.fromUserDefaults()
        let audit: @MainActor (HolyAutomationURLAuditEntry) -> Void = hooks.audit ?? { entry in
            HolyAutomationURLAudit.log(entry)
        }

        switch HolyAutomationURLGate.decide(url, policy: policy) {
        case let .board(id):
            let sourceWorkspace = source?.window?.windowController as? HolyWorkspaceWindowController
            // A Board URL must never seed a default terminal session.
            let workspace = sourceWorkspace ?? preferredWorkspace(createIfNeeded: false)
                ?? HolyWorkspaceWindowController(ghostty: ghostty, seedDefaultSession: false)
            let session = source.flatMap { source in
                workspace.workspaceStore.sessions.first { $0.surfaceView === source }
            } ?? (source == nil ? workspace.workspaceStore.selectedSession : nil)
            let context = session.map { HolyMannaBoardContext.focused(session: $0) }
                ?? HolyMannaBoardContext(boardRoot: source?.pwd, remoteHost: nil)
            let board = workspace.boardModeStore
            if source != nil, !board.isPresented, !board.isWarPlanPresented,
               !workspace.archiveModeStore.isPresented {
                // A click in a terminal stays there: War Plan's Claim & build
                // sheet opens over the panes (mn-8b31bf).
                board.inspectItemLink(id, from: context)
            } else {
                workspace.archiveModeStore.dismiss()
                board.openItemLink(id, from: context)
            }
            workspace.showAndActivate()

        case .unsupported:
            audit(.init(verdict: .unsupported, detail: "no such route", url: url))

        case let .refused(refusal):
            audit(.init(verdict: .refused, detail: refusal.reason, url: url))

        case let .confirmSpawn(request):
            audit(.init(verdict: .prompted, detail: request.auditDetail, url: url))
            let confirm = hooks.confirm ?? { [weak self] request, origin, completion in
                self?.presentHolyAutomationSpawnConfirmation(request, origin: origin, completion: completion)
            }
            confirm(request, origin) { [weak self] accepted in
                guard let self else { return }
                guard accepted else {
                    audit(.init(verdict: .cancelled, detail: request.auditDetail, url: url))
                    return
                }
                audit(.init(verdict: .confirmed, detail: request.auditDetail, url: url))
                if let launch = hooks.launch {
                    _ = launch(request.launchSpec)
                } else {
                    _ = self.createAutomatedHolySession(with: request.launchSpec, origin: .automation)
                }
            }
        }
    }

    /// Sheet on the workspace window when one is showing, app-modal otherwise
    /// (a URL can arrive at cold launch before any window exists).
    @MainActor
    private func presentHolyAutomationSpawnConfirmation(
        _ request: HolyAutomationSpawnRequest,
        origin: HolyAutomationURLOrigin?,
        completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        let alert = HolyAutomationSpawnConfirmation.makeAlert(for: request, origin: origin)
        NSApp.activate(ignoringOtherApps: true)
        if let window = preferredWorkspace(createIfNeeded: false)?.window, window.isVisible {
            alert.beginSheetModal(for: window) { response in
                MainActor.assumeIsolated {
                    completion(response == HolyAutomationSpawnConfirmation.createResponse)
                }
            }
            return
        }
        completion(alert.runModal() == HolyAutomationSpawnConfirmation.createResponse)
    }

    /// Toggles visibility of all Ghosty Terminal windows. When hidden, activates Ghostty as the frontmost application
    @IBAction func toggleVisibility(_ sender: Any) {
        // If we have focus, then we hide all windows.
        if NSApp.isActive {
            // Toggle visibility doesn't do anything if the focused window is native
            // fullscreen. This is only relevant if Ghostty is active.
            guard let keyWindow = NSApp.keyWindow,
                  !keyWindow.styleMask.contains(.fullScreen) else { return }

            NSApp.hide(nil)
            return
        }

        // If we're not active, we want to become active
        NSApp.activate(ignoringOtherApps: true)

        // Bring all windows to the front. Note: we don't use NSApp.unhide because
        // that will unhide ALL hidden windows. We want to only bring forward the
        // ones that we hid.
        hiddenState?.restore()
        hiddenState = nil
    }

    @IBAction func bringAllToFront(_ sender: Any) {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }

        NSApplication.shared.arrangeInFront(sender)
    }

    @IBAction func undo(_ sender: Any?) {
        undoManager.undo()
    }

    @IBAction func redo(_ sender: Any?) {
        undoManager.redo()
    }

    private struct DerivedConfig {
        let initialWindow: Bool
        let shouldQuitAfterLastWindowClosed: Bool
        let quickTerminalPosition: QuickTerminalPosition

        init() {
            self.initialWindow = true
            self.shouldQuitAfterLastWindowClosed = false
            self.quickTerminalPosition = .top
        }

        init(_ config: Ghostty.Config) {
            self.initialWindow = config.initialWindow
            self.shouldQuitAfterLastWindowClosed = config.shouldQuitAfterLastWindowClosed
            self.quickTerminalPosition = config.quickTerminalPosition
        }
    }

    struct ToggleVisibilityState {
        let hiddenWindows: [Weak<NSWindow>]
        let keyWindow: Weak<NSWindow>?

        fileprivate init() {
            // We need to know the key window so that we can bring focus back to the
            // right window if it was hidden.
            self.keyWindow = if let keyWindow = NSApp.keyWindow {
                .init(keyWindow)
            } else {
                nil
            }

            // We need to keep track of the windows that were visible because we only
            // want to bring back these windows if we remove the toggle.
            //
            // We also ignore fullscreen windows because they don't hide anyways.
            var visibleWindows = [Weak<NSWindow>]()
            NSApp.windows.filter {
                $0.isVisible &&
                !$0.styleMask.contains(.fullScreen)
            }.forEach { window in
                // We only keep track of selectedWindow if it's in a tabGroup,
                // so we can keep its selection state when restoring
                let windowToHide = window.tabGroup?.selectedWindow ?? window
                if !visibleWindows.contains(where: { $0.value === windowToHide }) {
                    visibleWindows.append(Weak(windowToHide))
                }
            }
            self.hiddenWindows = visibleWindows
        }

        func restore() {
            hiddenWindows.forEach { $0.value?.orderFrontRegardless() }
            keyWindow?.value?.makeKey()
        }
    }
}

// MARK: Menu

extension AppDelegate {
    /// This is called for the dock right-click menu.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        return dockMenu
    }

    private func reloadDockMenu() {
        let newWindow = NSMenuItem(title: "New Window", action: #selector(newWindow), keyEquivalent: "")
        let newTab = NSMenuItem(title: "New Tab", action: #selector(newTab), keyEquivalent: "")

        dockMenu.removeAllItems()
        dockMenu.addItem(newWindow)
        dockMenu.addItem(newTab)
    }

    /// Setup all the images for our menu items.
    private func setupMenuImages() {
        // Note: This COULD Be done all in the xib file, but I find it easier to
        // modify this stuff as code.
        self.menuAbout?.setImageIfDesired(systemSymbolName: "info.circle")
        self.menuCheckForUpdates?.setImageIfDesired(systemSymbolName: "square.and.arrow.down")
        self.menuOpenConfig?.setImageIfDesired(systemSymbolName: "gear")
        self.menuReloadConfig?.setImageIfDesired(systemSymbolName: "arrow.trianglehead.2.clockwise.rotate.90")
        self.menuSecureInput?.setImageIfDesired(systemSymbolName: "lock.display")
        self.menuNewWindow?.setImageIfDesired(systemSymbolName: "macwindow.badge.plus")
        self.menuNewTab?.setImageIfDesired(systemSymbolName: "macwindow")
        self.menuSplitRight?.setImageIfDesired(systemSymbolName: "rectangle.righthalf.inset.filled")
        self.menuSplitLeft?.setImageIfDesired(systemSymbolName: "rectangle.leadinghalf.inset.filled")
        self.menuSplitUp?.setImageIfDesired(systemSymbolName: "rectangle.tophalf.inset.filled")
        self.menuSplitDown?.setImageIfDesired(systemSymbolName: "rectangle.bottomhalf.inset.filled")
        self.menuClose?.setImageIfDesired(systemSymbolName: "xmark")
        self.menuPasteSelection?.setImageIfDesired(systemSymbolName: "doc.on.clipboard.fill")
        self.menuIncreaseFontSize?.setImageIfDesired(systemSymbolName: "textformat.size.larger")
        self.menuResetFontSize?.setImageIfDesired(systemSymbolName: "textformat.size")
        self.menuDecreaseFontSize?.setImageIfDesired(systemSymbolName: "textformat.size.smaller")
        self.menuCommandPalette?.setImageIfDesired(systemSymbolName: "filemenu.and.selection")
        self.menuQuickTerminal?.setImageIfDesired(systemSymbolName: "apple.terminal")
        self.menuChangeTabTitle?.setImageIfDesired(systemSymbolName: "pencil.line")
        self.menuTerminalInspector?.setImageIfDesired(systemSymbolName: "scope")
        self.menuReadonly?.setImageIfDesired(systemSymbolName: "eye.fill")
        self.menuSetAsDefaultTerminal?.setImageIfDesired(systemSymbolName: "star.fill")
        self.menuToggleFullScreen?.setImageIfDesired(systemSymbolName: "square.arrowtriangle.4.outward")
        self.menuToggleVisibility?.setImageIfDesired(systemSymbolName: "eye")
        self.menuZoomSplit?.setImageIfDesired(systemSymbolName: "arrow.up.left.and.arrow.down.right")
        self.menuPreviousSplit?.setImageIfDesired(systemSymbolName: "chevron.backward.2")
        self.menuNextSplit?.setImageIfDesired(systemSymbolName: "chevron.forward.2")
        self.menuEqualizeSplits?.setImageIfDesired(systemSymbolName: "inset.filled.topleft.topright.bottomleft.bottomright.rectangle")
        self.menuSelectSplitLeft?.setImageIfDesired(systemSymbolName: "arrow.left")
        self.menuSelectSplitRight?.setImageIfDesired(systemSymbolName: "arrow.right")
        self.menuSelectSplitAbove?.setImageIfDesired(systemSymbolName: "arrow.up")
        self.menuSelectSplitBelow?.setImageIfDesired(systemSymbolName: "arrow.down")
        self.menuMoveSplitDividerUp?.setImageIfDesired(systemSymbolName: "arrow.up.to.line")
        self.menuMoveSplitDividerDown?.setImageIfDesired(systemSymbolName: "arrow.down.to.line")
        self.menuMoveSplitDividerLeft?.setImageIfDesired(systemSymbolName: "arrow.left.to.line")
        self.menuMoveSplitDividerRight?.setImageIfDesired(systemSymbolName: "arrow.right.to.line")
        self.menuFloatOnTop?.setImageIfDesired(systemSymbolName: "square.filled.on.square")
        self.menuFindParent?.setImageIfDesired(systemSymbolName: "text.page.badge.magnifyingglass")
    }

    /// Sync all of our menu item keyboard shortcuts with the Ghostty configuration.
    @MainActor private func syncMenuShortcuts(_ config: Ghostty.Config) {
        guard ghostty.readiness == .ready else { return }

        menuShortcutManager.reset()

        syncMenuShortcut(config, action: "check_for_updates", menuItem: self.menuCheckForUpdates)
        syncMenuShortcut(config, action: "open_config", menuItem: self.menuOpenConfig)
        syncMenuShortcut(config, action: "reload_config", menuItem: self.menuReloadConfig)
        syncMenuShortcut(config, action: "quit", menuItem: self.menuQuit)

        if let shortcut = config.keyboardShortcut(for: "new_window"),
           shortcut.key.character == "n",
           NSEvent.ModifierFlags(swiftUIFlags: shortcut.modifiers).intersection([.command, .shift, .option, .control]) == .command {
            self.menuNewWindow?.keyEquivalent = ""
            self.menuNewWindow?.keyEquivalentModifierMask = []
            syncMenuShortcut(config, action: "new_window", menuItem: self.menuNewSession)
        } else {
            syncMenuShortcut(config, action: "new_window", menuItem: self.menuNewWindow)
            if let menuNewSession = self.menuNewSession {
                menuNewSession.keyEquivalent = "n"
                menuNewSession.keyEquivalentModifierMask = [.command]
            }
        }
        syncMenuShortcut(config, action: "new_tab", menuItem: self.menuNewTab)
        syncMenuShortcut(config, action: "close_surface", menuItem: self.menuClose)
        syncMenuShortcut(config, action: "close_tab", menuItem: self.menuCloseTab)
        syncMenuShortcut(config, action: "close_window", menuItem: self.menuCloseWindow)
        syncMenuShortcut(config, action: "close_all_windows", menuItem: self.menuCloseAllWindows)
        syncMenuShortcut(config, action: "new_split:right", menuItem: self.menuSplitRight)
        syncMenuShortcut(config, action: "new_split:left", menuItem: self.menuSplitLeft)
        syncMenuShortcut(config, action: "new_split:down", menuItem: self.menuSplitDown)
        syncMenuShortcut(config, action: "new_split:up", menuItem: self.menuSplitUp)

        syncMenuShortcut(config, action: "undo", menuItem: self.menuUndo)
        syncMenuShortcut(config, action: "redo", menuItem: self.menuRedo)
        syncMenuShortcut(config, action: "copy_to_clipboard", menuItem: self.menuCopy)
        syncMenuShortcut(config, action: "paste_from_clipboard", menuItem: self.menuPaste)
        syncMenuShortcut(config, action: "paste_from_selection", menuItem: self.menuPasteSelection)
        syncMenuShortcut(config, action: "select_all", menuItem: self.menuSelectAll)
        syncMenuShortcut(config, action: "start_search", menuItem: self.menuFind)
        syncMenuShortcut(config, action: "end_search", menuItem: self.menuHideFindBar)
        syncMenuShortcut(config, action: "search_selection", menuItem: self.menuSelectionForFind)
        syncMenuShortcut(config, action: "scroll_to_selection", menuItem: self.menuScrollToSelection)
        syncMenuShortcut(config, action: "navigate_search:next", menuItem: self.menuFindNext)
        syncMenuShortcut(config, action: "navigate_search:previous", menuItem: self.menuFindPrevious)

        syncMenuShortcut(config, action: "toggle_split_zoom", menuItem: self.menuZoomSplit)
        syncMenuShortcut(config, action: "goto_split:previous", menuItem: self.menuPreviousSplit)
        syncMenuShortcut(config, action: "goto_split:next", menuItem: self.menuNextSplit)
        syncMenuShortcut(config, action: "goto_split:up", menuItem: self.menuSelectSplitAbove)
        syncMenuShortcut(config, action: "goto_split:down", menuItem: self.menuSelectSplitBelow)
        syncMenuShortcut(config, action: "goto_split:left", menuItem: self.menuSelectSplitLeft)
        syncMenuShortcut(config, action: "goto_split:right", menuItem: self.menuSelectSplitRight)
        syncMenuShortcut(config, action: "resize_split:up,10", menuItem: self.menuMoveSplitDividerUp)
        syncMenuShortcut(config, action: "resize_split:down,10", menuItem: self.menuMoveSplitDividerDown)
        syncMenuShortcut(config, action: "resize_split:right,10", menuItem: self.menuMoveSplitDividerRight)
        syncMenuShortcut(config, action: "resize_split:left,10", menuItem: self.menuMoveSplitDividerLeft)
        syncMenuShortcut(config, action: "equalize_splits", menuItem: self.menuEqualizeSplits)
        syncMenuShortcut(config, action: "reset_window_size", menuItem: self.menuReturnToDefaultSize)

        syncMenuShortcut(config, action: "increase_font_size:1", menuItem: self.menuIncreaseFontSize)
        syncMenuShortcut(config, action: "decrease_font_size:1", menuItem: self.menuDecreaseFontSize)
        syncMenuShortcut(config, action: "reset_font_size", menuItem: self.menuResetFontSize)
        syncMenuShortcut(config, action: "prompt_surface_title", menuItem: self.menuChangeTitle)
        syncMenuShortcut(config, action: "prompt_tab_title", menuItem: self.menuChangeTabTitle)
        syncMenuShortcut(config, action: "toggle_quick_terminal", menuItem: self.menuQuickTerminal)
        syncMenuShortcut(config, action: "toggle_visibility", menuItem: self.menuToggleVisibility)
        syncMenuShortcut(config, action: "toggle_window_float_on_top", menuItem: self.menuFloatOnTop)
        syncMenuShortcut(config, action: "inspector:toggle", menuItem: self.menuTerminalInspector)
        syncMenuShortcut(config, action: "toggle_command_palette", menuItem: self.menuCommandPalette)

        syncMenuShortcut(config, action: "toggle_secure_input", menuItem: self.menuSecureInput)

        // This menu item is NOT synced with the configuration because it disables macOS
        // global fullscreen keyboard shortcut. The shortcut in the Ghostty config will continue
        // to work but it won't be reflected in the menu item.
        //
        // syncMenuShortcut(config, action: "toggle_fullscreen", menuItem: self.menuToggleFullScreen)

        // Dock menu
        reloadDockMenu()
    }

    @MainActor private func syncMenuShortcut(_ config: Ghostty.Config, action: String, menuItem: NSMenuItem?) {
        menuShortcutManager.syncMenuShortcut(config, action: action, menuItem: menuItem)
    }

    @MainActor func performGhosttyBindingMenuKeyEquivalent(with event: NSEvent) -> Bool {
        menuShortcutManager.performGhosttyBindingMenuKeyEquivalent(with: event)
    }
}

// MARK: Floating Windows

extension AppDelegate {
    func syncFloatOnTopMenu(_ window: NSWindow?) {
        guard let window = (window ?? NSApp.keyWindow) as? TerminalWindow else {
            // If some other window became key we always turn this off
            self.menuFloatOnTop?.state = .off
            return
        }

        self.menuFloatOnTop?.state = window.level == .floating ? .on : .off
    }

    @IBAction func floatOnTop(_ menuItem: NSMenuItem) {
        menuItem.state = menuItem.state == .on ? .off : .on
        guard let window = NSApp.keyWindow else { return }
        window.level = menuItem.state == .on ? .floating : .normal
    }

    @IBAction func useAsDefault(_ sender: NSMenuItem) {
        let ud = UserDefaults.ghostty
        let key = TerminalWindow.defaultLevelKey
        if menuFloatOnTop?.state == .on {
            ud.set(NSWindow.Level.floating, forKey: key)
        } else {
            ud.removeObject(forKey: key)
        }
    }

    @IBAction func setAsDefaultTerminal(_ sender: NSMenuItem) {
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: .unixExecutable) { error in
            guard let error else { return }
            Task { @MainActor in
                let alert = NSAlert()
                alert.messageText = "Failed to Set Default Terminal"
                alert.informativeText = """
                Ghostty could not be set as the default terminal application.

                Error: \(error.localizedDescription)
                """
                alert.alertStyle = .warning
                alert.runModal()
            }
        }
    }
}

// MARK: NSMenuItemValidation

extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(setAsDefaultTerminal(_:)):
            return NSWorkspace.shared.defaultTerminal != Bundle.main.bundleURL

        case #selector(presentCrashRestore(_:)),
            #selector(toggleInboxPanel(_:)),
            #selector(createRemoteSSHHost(_:)),
            #selector(importHostsFromSSHConfig(_:)),
            #selector(importHostsFromTailscale(_:)),
            #selector(presentManageHosts(_:)),
            #selector(presentAttachSessions(_:)),
            #selector(presentSessionHistory(_:)),
            #selector(presentWorkerSweep(_:)),
            #selector(selectDefaultSessionHostMenuItem(_:)):
            return HolyWorkspaceWindowController.preferred != nil

        case #selector(createNewDefaultSession(_:)),
            #selector(presentShellFolderLaunchSheet(_:)),
            #selector(presentHarnessLaunchMenuItem(_:)),
            #selector(launchSessionHostMenuItem(_:)):
            return true

        case #selector(duplicateSelectedRosterSession(_:)),
            #selector(detachSelectedRosterSession(_:)):
            return HolyWorkspaceWindowController.preferred?.workspaceStore.selectedSession != nil

        case #selector(reattachSelectedRosterSession(_:)):
            guard let store = HolyWorkspaceWindowController.preferred?.workspaceStore,
                  let selected = store.selectedSession else { return false }
            return store.canReattachSession(selected)

        case #selector(killSelectedRosterSession(_:)):
            guard let store = HolyWorkspaceWindowController.preferred?.workspaceStore,
                  let selected = store.selectedSession else { return false }
            return store.canKillTmuxSession(selected)

        case #selector(presentClaudeUsage(_:)):
            return HolyWorkspaceWindowController.preferred?.workspaceStore.claudeUsageGuardInstalled == true

        case #selector(toggleKeepAwakeWhileRemoteAttached(_:)):
            let enabled = HolyWorkspaceWindowController.preferred?.workspaceStore.keepAwakeWhileRemoteAttached
                ?? HolyWorkspaceStore.readKeepAwakePreference()
            item.state = enabled ? .on : .off
            return true

        case #selector(floatOnTop(_:)),
            #selector(useAsDefault(_:)):
            // Float on top items only active if the key window is a primary
            // terminal window (not quick terminal).
            return NSApp.keyWindow is TerminalWindow

        case #selector(undo(_:)):
            if undoManager.canUndo {
                item.title = "Undo \(undoManager.undoActionName)"
            } else {
                item.title = "Undo"
            }
            return undoManager.canUndo

        case #selector(redo(_:)):
            if undoManager.canRedo {
                item.title = "Redo \(undoManager.redoActionName)"
            } else {
                item.title = "Redo"
            }
            return undoManager.canRedo

        default:
            return true
        }
    }
}

// MARK: - Termination Flow

extension AppDelegate {
    func terminate() -> NSApplication.TerminateReply {
        let controllersNeedConfirmation = NSApplication.shared.windows
            .compactMap { $0.windowController as? BaseTerminalController }
            .filter { !$0.windowCanBeClosedWithoutConfirmation() }

        guard !controllersNeedConfirmation.isEmpty else {
            return .terminateNow
        }

        if controllersNeedConfirmation.count == 1 {
            Task {
                let response = await controllersNeedConfirmation[0].confirmCloseAsync(
                    messageText: "Quit Holy Ghostty?",
                    informativeText: "The terminal still has a running process. If you quit, the process will be killed.",
                    confirmButtonTitle: "Terminate",
                )

                if [.OK, .alertFirstButtonReturn].contains(response) {
                    await NSApp.reply(toApplicationShouldTerminate: true)
                } else {
                    await NSApp.reply(toApplicationShouldTerminate: false)
                }
            }

            return .terminateLater
        } else {
            let alert = NSAlert.reviewWindowsAlert(
                messageText: "You have \(controllersNeedConfirmation.count) windows with running processes. Do you want to review these windows before quitting?"
            )

            switch alert.runModal() {
            case .alertFirstButtonReturn:
                reviewWindows(controllersNeedConfirmation)
                return .terminateLater
            case .alertSecondButtonReturn:
                return .terminateNow
            default:
                return .terminateCancel
            }
        }
    }

    private func reviewWindows(_ controllers: [BaseTerminalController]) {
        Task {
            for controller in controllers {
                let response = await controller.confirmCloseAsync(
                    messageText: "Quit Holy Ghostty?",
                    informativeText: "The terminal still has a running process. If you quit, the process will be killed.",
                    confirmButtonTitle: "Terminate",
                )

                if [.OK, .alertFirstButtonReturn].contains(response) {
                    // Close this window and until next review is cancelled
                    await controller.window?.close()
                    continue
                } else {
                    await NSApp.reply(toApplicationShouldTerminate: false)
                    // Cancel the review
                    return
                }
            }
            await NSApp.reply(toApplicationShouldTerminate: true)
        }
    }
}

/// Represents the state of the quick terminal controller.
private enum QuickTerminalState {
    /// Controller has not been initialized and has no pending restoration state.
    case uninitialized
    /// Restoration state is pending; controller will use this when first accessed.
    case pendingRestore(QuickTerminalRestorableState)
    /// Controller has been initialized.
    case initialized(QuickTerminalController)
}
