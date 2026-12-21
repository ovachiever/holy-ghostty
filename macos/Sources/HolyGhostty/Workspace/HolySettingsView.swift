import AppKit
import SwiftUI

enum HolySettingsTab: String, CaseIterable, Identifiable {
    case general, aiAndModels, harnessesAndIndicators, securityAndAutomation, dataAndRecovery

    var id: Self { self }
    var title: String {
        switch self {
        case .general: "General"
        case .aiAndModels: "AI & Models"
        case .harnessesAndIndicators: "Harnesses & Indicators"
        case .securityAndAutomation: "Security & Automation"
        case .dataAndRecovery: "Data & Recovery"
        }
    }
}

/// The app menu and Board share one window and one selected tab.
@MainActor
final class HolySettingsPresenter: ObservableObject {
    static let shared = HolySettingsPresenter()
    @Published var selectedTab: HolySettingsTab = .general
    private(set) var presentedOwner: ObjectIdentifier?
    private var controller: NSWindowController?
    var window: NSWindow? { controller?.window }

    func select(_ tab: HolySettingsTab, for owner: AnyObject) {
        presentedOwner = ObjectIdentifier(owner)
        selectedTab = tab
    }

    func presentFromKeyWindow(tab: HolySettingsTab) {
        HolyWorkspaceWindowController.preferred?.presentSettings(tab: tab)
    }

    func present(in workspace: HolyWorkspaceWindowController, tab: HolySettingsTab) {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        let ownerChanged = presentedOwner != ObjectIdentifier(workspace.workspaceStore)
        select(tab, for: workspace.workspaceStore)
        if controller == nil || ownerChanged {
            controller?.close()
            let view = HolySettingsView(store: workspace.workspaceStore, board: workspace.boardModeStore,
                                        archive: workspace.archiveModeStore, app: app, presenter: self)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Settings"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 900, height: 700))
            window.minSize = NSSize(width: 850, height: 600)
            window.isReleasedWhenClosed = false
            window.center()
            controller = NSWindowController(window: window)
        }
        controller?.showWindow(nil)
        controller?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func dismiss(for owner: AnyObject) {
        guard presentedOwner == ObjectIdentifier(owner) else { return }
        controller?.close()
        controller = nil
        presentedOwner = nil
    }

    func yieldToWorkspace() {
        controller?.window?.orderOut(nil)
        HolyWorkspaceWindowController.all.first {
            ObjectIdentifier($0.workspaceStore) == presentedOwner
        }?.showAndActivate()
    }
}

struct HolySettingsView: View {
    @ObservedObject var store: HolyWorkspaceStore
    @ObservedObject var board: HolyMannaBoardModeStore
    @ObservedObject var archive: HolyArchiveModeStore
    @ObservedObject var app: AppDelegate
    @ObservedObject var presenter: HolySettingsPresenter
    @AppStorage("SecureInput", store: .ghostty) private var secureInput = false
    @AppStorage(HolyWelcomeSetupGate.startupAnimationEnabledKey) private var startupAnimationEnabled = true
    @AppStorage(HolyAutomationURLGate.Policy.DefaultsKey.allowSpawnURL) private var allowSpawn = false
    @AppStorage(HolyAutomationURLGate.Policy.DefaultsKey.allowSpawnURLCommands) private var allowCommands = false

    var body: some View {
        TabView(selection: $presenter.selectedTab) {
            ForEach(HolySettingsTab.allCases) { tab in
                ScrollView {
                    content(tab).frame(maxWidth: .infinity, alignment: .leading).padding(24)
                }
                .tabItem { Text(tab.title) }.tag(tab)
            }
        }
        .padding(16)
        .frame(minWidth: 820, minHeight: 540)
    }

    @ViewBuilder
    private func content(_ tab: HolySettingsTab) -> some View {
        switch tab {
        case .general: general
        case .aiAndModels: HolyIntelligenceSettingsView(board: board, archive: archive, embedded: true)
        case .harnessesAndIndicators:
            HolySettingsHarnessesView(store: store, board: board, archive: archive, app: app, presenter: presenter)
        case .securityAndAutomation: security
        case .dataAndRecovery: data
        }
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 24) {
            GroupBox("Default Terminal") {
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    VStack(alignment: .leading, spacing: 10) {
                        let isDefault = NSWorkspace.shared.defaultTerminal == Bundle.main.bundleURL
                        Text(isDefault ? "Holy Ghostty is your default terminal." : "Holy Ghostty is not your default terminal.")
                            .foregroundStyle(.secondary)
                        Button("Make Holy Ghostty the Default Terminal") { app.setAsDefaultTerminal(nil) }
                            .disabled(isDefault)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
            }
            Toggle("Keep Mac Awake While Remote Sessions Are Attached", isOn: Binding(
                get: { store.keepAwakeWhileRemoteAttached },
                set: { _ in app.toggleKeepAwakeWhileRemoteAttached(nil) }
            ))
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Show Command Deck Startup Animation on Launch", isOn: $startupAnimationEnabled)
                Text("Plays a brief startup sweep while tmux and remote hosts reconnect (skippable anytime with any key or click), and checks whether required tools or agent hooks changed.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Automatically Reap Finished & Merged Manna Workers", isOn: Binding(
                    get: { store.autoReapDoneWorkers },
                    set: { store.autoReapDoneWorkers = $0 }
                ))
                Text("Quietly closes idle background Manna workers, archives them to Session History, and prunes their linked worktrees once their Manna ticket is done, commits are integrated, the checkout is clean, and no open action drops remain.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            GroupBox("Ghostty Terminal Configuration") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Configure fonts, colors, terminal behavior, and key bindings in the Ghostty config file.")
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Edit Config File…") { app.ghostty.openConfig() }
                        Button("Reload Configuration") { app.ghostty.reloadConfig() }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
        }
    }

    private var security: some View {
        VStack(alignment: .leading, spacing: 24) {
            securityToggle("Secure Keyboard Entry", explanation: "Prevents other applications from reading keystrokes while Holy Ghostty is active.",
                           binding: Binding(get: { secureInput }, set: { app.setSecureInput($0 ? .on : .off) }))
            securityToggle("Allow holy-ghostty://spawn URLs", explanation: "Allows links to request sessions, with your confirmation required before each session is created.",
                           binding: Binding(get: { allowSpawn }, set: { _ in app.toggleAllowSpawnURL(nil) }))
            securityToggle("Allow Commands in Spawn URLs", explanation: "Allows a spawn link to include shell commands or initial input that run only after you confirm the session.",
                           binding: Binding(get: { allowCommands }, set: { _ in app.toggleAllowSpawnURLCommands(nil) }))
                .disabled(!allowSpawn)
                .padding(.leading, 20)
        }
    }

    private func securityToggle(_ title: String, explanation: String, binding: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(title, isOn: binding)
            Text(explanation).font(.callout).foregroundStyle(.secondary)
        }
    }

    private var data: some View {
        VStack(alignment: .leading, spacing: 24) {
            TimelineView(.periodic(from: .now, by: 3)) { _ in
                VStack(alignment: .leading, spacing: 18) {
                    database("Workspace", url: HolyDatabasePaths.databaseURL)
                    database("Library", url: HolyDatabasePaths.archiveDatabaseURL)
                }
            }
            Text("Sizes include each database's journal files. Recovery exports a verified compact copy of the app database.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Compact Database Now") { app.holyCompactDatabase(nil) }
                Button("Export Recovery Backup…") { app.holyExportRecoveryBackup(nil) }
            }
        }
    }

    private func database(_ title: String, url: URL) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(url.path).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            Text(HolySettingsDatabaseSize.description(at: url)).foregroundStyle(.secondary)
        }
    }
}

enum HolySettingsDatabaseSize {
    static func description(at url: URL) -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "Not created yet" }
        var bytes: Int64 = 0
        for suffix in ["", "-wal", "-shm"] {
            let path = url.path + suffix
            guard FileManager.default.fileExists(atPath: path) else { continue }
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let size = attributes[.size] as? NSNumber else { return "Size unavailable" }
            bytes += size.int64Value
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct HolySettingsHarnessesView: View {
    @ObservedObject var store: HolyWorkspaceStore
    let board: HolyMannaBoardModeStore
    let archive: HolyArchiveModeStore
    let app: AppDelegate
    let presenter: HolySettingsPresenter
    @State private var readiness: HolyCLIReadinessSnapshot?
    @State private var prerequisites: HolySetupPrerequisites?
    @State private var bridge: HolyAgentStateBridgeInstallationState?
    @State private var model: HolyClaudeModelBridgeInstallationState?
    @State private var usage: HolyClaudeUsageBridgeInstallationState?
    @State private var checking = false
    @State private var requestID = UUID()
    @State private var enabling = false
    @State private var message: String?
    @State private var checkFailure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Tools & Sign-in").font(.headline)
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                Button("Check Again") { Task { await refresh() } }.disabled(checking || enabling)
            }
            tool("agent-do", installed: prerequisites?.agentDo)
            tool("tmux", installed: prerequisites?.tmux)
            ForEach([HolySetupAccount.gh] + HolySetupAccount.agents, id: \.self) { account in
                HStack {
                    Text(account.title)
                    Spacer()
                    if case let .unsupportedVersion(explanation) = harnessStatus(account) {
                        Label("Requires v2+", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(HolyGhosttyTheme.warning)
                            .help(explanation)
                    } else {
                        Text(status(account)).foregroundStyle(.secondary)
                        Button("Sign In…") { open(.signIn(account)) }
                            .disabled(!canSignIn(account))
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("Local Lifecycle Orb Indicators").font(.headline)
                Text(bridgeStatus).foregroundStyle(.secondary)
                HStack {
                    Button(bridge == .notInstalled ? "Enable Indicators" : "Repair Indicators") { enableIndicators() }
                        .disabled(bridge == nil || enabling)
                    Button("Manage Remote Host Indicators…") {
                        presenter.yieldToWorkspace()
                        app.presentManageHosts(nil)
                    }
                }
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Claude Status-Bar Model Indicator").font(.headline)
                    Text(modelStatus).foregroundStyle(.secondary)
                }
                Spacer()
                Button(model == .installed ? "Disable…" : "Enable…") {
                    app.toggleClaudeModelIndicator(nil)
                    Task { await refresh() }
                }.disabled(model == nil)
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Claude Usage Guard").font(.headline)
                    Text(usageStatus).foregroundStyle(.secondary)
                }
                Spacer()
                Button(usageAction) {
                    app.toggleClaudeUsageGuard(nil)
                    Task { await refresh() }
                }.disabled(usage == nil)
            }
            if let checkFailure { Text(checkFailure).font(.callout).foregroundStyle(.secondary) }
            if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
        }
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            if let window = notification.object as? NSWindow, window === presenter.window {
                Task { await refresh() }
            }
        }
    }

    private func tool(_ title: String, installed: Bool?) -> some View {
        HStack {
            Text(title)
            Spacer()
            if title == "agent-do", installed == true, prerequisites?.agentDoV2 == false {
                Label("Update to v2+ required", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(HolyGhosttyTheme.warning)
                Button("Open Update Command in Terminal") { open(.updateAgentDo) }
            } else {
                Text(installed.map { $0 ? "Installed" : "Not installed" } ?? "Not checked").foregroundStyle(.secondary)
            }
        }
    }

    private func harnessStatus(_ account: HolySetupAccount) -> HolyWelcomeHarnessStatus {
        HolyWelcomeHarnessStatus.of(readiness?.runtimes.first { $0.runtime == account.rawValue })
    }

    private func status(_ account: HolySetupAccount) -> String {
        if account == .gh {
            guard let prerequisites else { return "Not checked" }
            return !prerequisites.gh ? "Not installed" : prerequisites.ghSignedIn ? "Signed in" : "Sign in required"
        }
        switch harnessStatus(account) {
        case .notChecked: return "Not checked"
        case .notInstalled: return "Not installed"
        case .signInRequired: return "Sign in required"
        case .signedIn: return "Signed in"
        case .unverified: return "Sign-in unverified"
        case .unsupportedVersion: return "Requires v2+"
        }
    }

    private func canSignIn(_ account: HolySetupAccount) -> Bool {
        if account == .gh { return prerequisites?.gh == true }
        guard let row = readiness?.runtimes.first(where: { $0.runtime == account.rawValue }) else { return false }
        return row.binary.code != "executable_missing" && row.binary.code != "version_unsupported"
            && row.binary.state != .unsupported
    }

    private var bridgeStatus: String {
        switch bridge {
        case .installed?: "Enabled"
        case .notInstalled?: "Not enabled"
        case let .blocked(reason)?: reason
        case .needsRepair?: "Repair needed"
        case nil: "Not checked"
        }
    }

    private var modelStatus: String {
        switch model {
        case .installed?: "Enabled"
        case .notInstalled?: "Not enabled"
        case .blockedByExistingStatusLine?: "A custom Claude status line needs your attention."
        case nil: "Not checked"
        }
    }

    private var usageStatus: String {
        switch usage {
        case .installed?: "Enabled"
        case .notInstalled?: "Not enabled"
        case .needsRepair?: "Repair needed"
        case nil: "Not checked"
        }
    }

    private var usageAction: String {
        switch usage {
        case .installed?: "Disable…"
        case .needsRepair?: "Repair…"
        default: "Enable…"
        }
    }

    private func refresh() async {
        guard !enabling else { return }
        let token = UUID()
        requestID = token
        checking = true
        checkFailure = nil
        readiness = nil
        prerequisites = nil
        async let tools = try? HolyCLIReadinessService.localPrerequisites()
        let snapshot = try? await HolyCLIReadinessService.shared.check(host: nil, directory: nil)
        let found = await tools
        let bridgeState = await Task.detached { HolyAgentStateBridgeInstaller.currentUserInstallationState() }.value
        guard requestID == token else { return }
        readiness = snapshot
        prerequisites = found
        bridge = bridgeState
        model = HolyClaudeModelBridge.currentUserInstallationState()
        usage = HolyClaudeUsageBridge.currentUserInstallationState()
        checking = false
        if snapshot == nil || found == nil {
            checkFailure = "Some readiness checks failed. Check again after installing missing tools."
        }
    }

    private func open(_ command: HolySetupCommand) {
        guard store.openOrFocusSetupSession(for: command, board: board, archive: archive) != nil else {
            message = "Holy could not open a terminal pane for \(command.title)."
            return
        }
        presenter.yieldToWorkspace()
    }

    private func enableIndicators() {
        enabling = true
        Task {
            let outcome = await Task.detached { HolyAgentStateBridgeInstaller.installForCurrentUser() }.value
            enabling = false
            message = outcome == nil ? "Indicators could not be installed. Review CLI readiness for details."
                : "Indicators updated. Review Holy's hooks with /hooks in Codex when prompted."
            await refresh()
        }
    }
}
