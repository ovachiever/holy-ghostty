import AppKit
import SwiftUI
import UserNotifications

// MARK: - First-run gate

/// Welcome & Setup appears once on first launch and always under Holy Ghostty and Help.
/// Finishing or dismissing it records one defaults flag; every readiness
/// answer comes from HolyCLIReadinessService and the bridge installer.
enum HolyWelcomeSetupGate {
    static let finishedKey = "holy.welcomeSetup.finished.v1"
    static let startupAnimationEnabledKey = "holy.startup.animation.enabled.v1"

    /// Test hosts, the HolyQuiet plan included, never present it.
    static func isSuppressed(environment: [String: String]) -> Bool {
        environment["XCTestConfigurationFilePath"] != nil || environment["HOLY_INTERACTIVE_TESTS"] != nil
    }

    static func shouldPresentAutomatically(defaults: UserDefaults, environment: [String: String]) -> Bool {
        !isSuppressed(environment: environment) && !defaults.bool(forKey: finishedKey)
    }

    static func isStartupAnimationEnabled(defaults: UserDefaults) -> Bool {
        if defaults.object(forKey: startupAnimationEnabledKey) == nil {
            return true
        }
        return defaults.bool(forKey: startupAnimationEnabledKey)
    }

    static func shouldRunWarmBootSequence(defaults: UserDefaults, environment: [String: String]) -> Bool {
        !isSuppressed(environment: environment) && defaults.bool(forKey: finishedKey)
    }
}

/// Detects missing required foundations (`tmux`, `agent-do v2+`) or newly
/// installed unwired AI harnesses after initial setup has completed, while
/// remembering acknowledged findings so Holy never nags on subsequent launches.
enum HolyStartupReadinessDrift {
    static let baselineKey = "holy.startup.readinessDriftBaseline.v2"

    /// Actionable hook/integration/helper failure codes that genuinely indicate a
    /// missing or broken installation (excluding informational `hooks_native_review`
    /// on Claude Code and user-owned Codex `notify` conflicts).
    private static let actionableHookCodes: Set<String> = [
        "hooks_missing",
        "agy_hooks_missing",
        "integration_missing",
        "helper_missing",
        "helper_mismatch",
    ]

    struct Finding: Equatable, Sendable {
        let key: String
        let summary: String
    }

    static func findings(
        prerequisites: HolySetupPrerequisites,
        readiness: HolyCLIReadinessSnapshot,
        bridgeState: HolyAgentStateBridgeInstallationState
    ) -> [Finding] {
        var list: [Finding] = []

        if !prerequisites.tmux {
            list.append(Finding(key: "foundation:tmux-missing", summary: "tmux is missing on this Mac."))
        }
        if !prerequisites.agentDo {
            list.append(Finding(key: "foundation:agent-do-missing", summary: "agent-do is missing on this Mac."))
        } else if !prerequisites.agentDoV2 {
            list.append(Finding(key: "foundation:agent-do-v1", summary: "agent-do needs an upgrade to v2+."))
        }

        let bridgeHasBeenEnabled: Bool = {
            switch bridgeState {
            case .installed, .needsRepair:
                return true
            case .notInstalled, .blocked:
                return false
            }
        }()

        let agentNames = Dictionary(uniqueKeysWithValues: HolySetupAccount.agents.map { ($0.rawValue, $0.title) })
        for row in readiness.runtimes {
            guard let title = agentNames[row.runtime], row.binary.code != "executable_missing" else { continue }
            if row.binary.code == "version_unsupported" {
                list.append(Finding(
                    key: "runtime:\(row.runtime):version",
                    summary: "\(title) needs a CLI upgrade."
                ))
            } else if bridgeHasBeenEnabled,
                      actionableHookCodes.contains(row.hooks.code)
                        || actionableHookCodes.contains(row.integration.code)
                        || actionableHookCodes.contains(row.helper.code) {
                list.append(Finding(
                    key: "runtime:\(row.runtime):hooks",
                    summary: "\(title) was installed or updated and needs its Holy indicator hooks enabled."
                ))
            }
        }
        return list
    }

    /// Compares current findings against the persisted baseline:
    /// - On upgrade before a baseline exists, seeds the baseline silently and
    ///   triggers ONLY if a required foundation (`tmux` or `agent-do v2+`) is missing.
    /// - On subsequent launches, returns a summary banner ONLY when at least one new
    ///   finding key appears that was not already present at the previous launch.
    static func evaluateAndRecord(
        current: [Finding],
        defaults: UserDefaults
    ) -> String? {
        let currentKeys = current.map(\.key)
        let hadBaseline = defaults.object(forKey: baselineKey) != nil
        let previousKeys = Set(defaults.stringArray(forKey: baselineKey) ?? [])
        defaults.set(currentKeys, forKey: baselineKey)

        let triggered: [Finding]
        if hadBaseline {
            triggered = current.filter { !previousKeys.contains($0.key) }
        } else {
            triggered = current.filter { $0.key.hasPrefix("foundation:") }
        }
        guard !triggered.isEmpty else { return nil }
        let details = triggered.prefix(2).map(\.summary).joined(separator: " ")
        return "Setup changed since your last launch: \(details)"
    }
}

enum HolyWelcomeSetupStep: Int, CaseIterable, Sendable {
    case howHolyWorks
    case foundations
    case libraryKeys
    case start

    var title: String {
        switch self {
        case .howHolyWorks: "How Holy works"
        case .foundations: "Tools, sign-in and indicators"
        case .libraryKeys: "AI & models (optional)"
        case .start: "Start working"
        }
    }
}

/// One app-wide presenter, so the Holy Ghostty and Help menus and the first-run check reach the
/// same sheet. A sign-in or install pane needs the keyboard, so opening one
/// steps the sheet aside until the task ends or the user chooses Back to Setup.
@MainActor
final class HolyWelcomeSetupPresenter: ObservableObject {
    static let shared = HolyWelcomeSetupPresenter()

    @Published private(set) var presentedOwner: ObjectIdentifier?
    @Published private(set) var suspendedOwner: ObjectIdentifier?
    @Published private(set) var suspendedCommand: HolySetupCommand?
    @Published private(set) var suspendedSessionID: UUID?
    @Published private(set) var resumeRevision = 0
    @Published var driftNotice: String?
    var shouldAutoResumeOnActivation: (UUID) -> Bool = { _ in false }
    @Published var step: HolyWelcomeSetupStep = .howHolyWorks
    let defaults: UserDefaults
    private var activationObserver: NSObjectProtocol?
    private let notificationCenter: NotificationCenter

    init(defaults: UserDefaults = .standard, notificationCenter: NotificationCenter = .default) {
        self.defaults = defaults
        self.notificationCenter = notificationCenter
        activationObserver = notificationCenter.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumeAfterActivationIfReady() }
        }
    }

    deinit {
        if let activationObserver { notificationCenter.removeObserver(activationObserver) }
    }

    private func clearSuspendedTask() {
        suspendedOwner = nil
        suspendedCommand = nil
        suspendedSessionID = nil
        shouldAutoResumeOnActivation = { _ in false }
    }

    private func resumeAfterActivationIfReady() {
        guard case .signIn = suspendedCommand,
              let suspendedSessionID,
              shouldAutoResumeOnActivation(suspendedSessionID) else { return }
        resume()
    }

    func present(for owner: AnyObject) {
        step = .howHolyWorks
        driftNotice = nil
        clearSuspendedTask()
        presentedOwner = ObjectIdentifier(owner)
    }

    /// Opens Setup directly to Step 2 (`Tools, sign-in and indicators`) when a
    /// cold-launch readiness check detects a new environment change or regression.
    func presentForDrift(for owner: AnyObject, notice: String) {
        guard presentedOwner == nil, suspendedOwner == nil else { return }
        step = .foundations
        driftNotice = notice
        clearSuspendedTask()
        presentedOwner = ObjectIdentifier(owner)
    }

    @discardableResult
    func presentIfFirstRun(
        for owner: AnyObject,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard presentedOwner == nil, suspendedOwner == nil,
              HolyWelcomeSetupGate.shouldPresentAutomatically(defaults: defaults, environment: environment) else {
            return false
        }
        present(for: owner)
        return true
    }

    func suspend(for command: HolySetupCommand, sessionID: UUID) {
        guard let presentedOwner else { return }
        suspendedCommand = command
        suspendedSessionID = sessionID
        suspendedOwner = presentedOwner
        self.presentedOwner = nil
    }

    func resume() {
        guard let suspendedOwner else { return }
        presentedOwner = suspendedOwner
        clearSuspendedTask()
        resumeRevision += 1
    }

    /// Finish, Skip and Escape all end setup for good: it never nags again.
    func finish() {
        presentedOwner = nil
        driftNotice = nil
        clearSuspendedTask()
        step = .howHolyWorks
        defaults.set(true, forKey: HolyWelcomeSetupGate.finishedKey)
    }

    func isPresented(for owner: AnyObject) -> Binding<Bool> {
        let id = ObjectIdentifier(owner)
        return Binding(
            get: { self.presentedOwner == id },
            // A programmatic suspend has already cleared presentedOwner;
            // only a user dismissal of the visible sheet arrives here as one.
            set: { if !$0, self.presentedOwner == id { self.finish() } }
        )
    }

    func isSuspended(for owner: AnyObject) -> Bool {
        suspendedOwner == ObjectIdentifier(owner)
    }
}

// MARK: - Setup commands

/// The account a "Sign In…" button signs in to, through its own CLI.
enum HolySetupAccount: String, CaseIterable, Sendable {
    case claude
    case codex
    case antigravity
    case opencode
    case droid
    case cursor
    case amp
    case gh

    /// The agents Welcome & Setup signs in and reports on, in display order.
    static let agents: [HolySetupAccount] = [.claude, .codex, .antigravity, .droid, .cursor, .amp, .opencode]

    var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .opencode: "OpenCode"
        case .droid: "Factory Droid"
        case .cursor: "Cursor Agent"
        case .amp: "Amp"
        case .gh: "GitHub CLI"
        }
    }

    /// The official login of each CLI. Holy runs no OAuth of its own.
    var loginCommand: String {
        switch self {
        case .claude: "claude auth login"
        case .codex: "codex login"
        case .antigravity: "agy"
        case .opencode: "opencode auth login"
        case .droid: "droid"
        case .cursor: "cursor-agent login"
        case .amp: "amp login"
        case .gh: "gh auth login"
        }
    }
}

enum HolySetupTool: String, CaseIterable, Sendable {
    case tmux
    case agentDo

    var title: String {
        switch self {
        case .tmux: "tmux"
        case .agentDo: "agent-do"
        }
    }

    var installCommand: String {
        switch self {
        case .tmux: "brew install tmux"
        case .agentDo: "curl -fsSL https://raw.githubusercontent.com/ovachiever/agent-do/main/bootstrap.sh | bash"
        }
    }
}

/// A visible shell pane Welcome & Setup opens. A sign-in runs its CLI's login
/// at once: the click is the consent. An install command is only typed, for
/// the user to read and confirm with Return. Neither carries any other
/// control byte.
enum HolySetupCommand: Equatable, Sendable {
    case signIn(HolySetupAccount)
    case install(HolySetupTool)
    case updateAgentDo

    var commandLine: String {
        switch self {
        case let .signIn(account): account.loginCommand
        case let .install(tool): tool.installCommand
        case .updateAgentDo:
            #"if [ -d "$(cat ~/.agent-do/install-path 2>/dev/null)/.git" ]; then cd "$(cat ~/.agent-do/install-path)" && git pull --ff-only && ./install.sh --lazy-browsers; else curl -fsSL https://raw.githubusercontent.com/ovachiever/agent-do/main/bootstrap.sh | bash; fi"#
        }
    }

    var runsImmediately: Bool {
        if case .signIn = self { return true }
        return false
    }

    var title: String {
        switch self {
        case let .signIn(account): "Sign in · \(account.title)"
        case let .install(tool): "Install · \(tool.title)"
        case .updateAgentDo: "Update · agent-do"
        }
    }

    /// A plain shell, not tmux: it must work before tmux is installed.
    func launchSpec(homeDirectory: String, host: HolyRemoteHostRecord? = nil, executablePath: String? = nil) -> HolySessionLaunchSpec {
        var spec = HolySessionLaunchSpec.interactiveShell(title: title)
        if let host = host?.normalized() {
            spec.title = title + " · " + host.sshDestination
            spec.transport = .init(kind: .ssh, hostLabel: host.displayTitle, sshDestination: host.sshDestination)
        } else {
            spec.workingDirectory = homeDirectory
        }
        var command = commandLine
        if case .signIn = self, let executablePath {
            let arguments = commandLine.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init)
            command = HolyHostStateMirror.quote(executablePath) + (arguments.map { " " + $0 } ?? "")
        }
        spec.initialInput = Self.typeable(command) + (runsImmediately ? "\n" : "")
        return spec
    }

    static func typeable(_ command: String) -> String {
        String(String.UnicodeScalarView(command.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
            .trimmingCharacters(in: .whitespaces)
    }
}

/// What a harness row in step 2 offers, read from one readiness row.
enum HolyWelcomeHarnessStatus: Equatable, Sendable {
    case notChecked
    case notInstalled
    case signInRequired
    case signedIn
    case unverified(String)
    case unsupportedVersion(String)

    static func of(_ row: HolyCLIRuntimeReadiness?) -> Self {
        guard let row else { return .notChecked }
        if row.binary.code == "executable_missing" { return .notInstalled }
        if row.binary.code == "version_unsupported" || row.binary.state == .unsupported {
            return .unsupportedVersion(row.binary.explanation)
        }
        switch row.authentication.code {
        case "auth_required": return .signInRequired
        case "auth_present": return .signedIn
        default: return .unverified(row.authentication.explanation)
        }
    }
}

// MARK: - Empty workspace

enum HolyWorkspaceEmptyState: Equatable, Sendable {
    /// No sessions at all: the first-workspace card.
    case firstWorkspace
    /// Sessions exist, none is in this pane.
    case noSelection

    static func terminal(sessionCount: Int) -> Self {
        sessionCount == 0 ? .firstWorkspace : .noSelection
    }
}

enum HolyFirstWorkspaceRuntime: String, CaseIterable, Identifiable, Sendable {
    case claude
    case codex
    case antigravity
    case opencode
    case shell

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .opencode: "OpenCode"
        case .shell: "Shell"
        }
    }

    var harnessKind: HolyHarnessKind? {
        switch self {
        case .claude: .claude
        case .codex: .codex
        case .antigravity: .antigravity
        case .opencode: .opencode
        case .shell: nil
        }
    }

    /// Launches through the existing launch sheet's own draft and checks, so
    /// a refusal (an Antigravity readiness failure, a bad folder) is shown
    /// there instead of being lost.
    @MainActor
    func launch(in store: HolyWorkspaceStore, directory: String) {
        if let harnessKind {
            store.presentHarnessLaunchSheet(harnessKind)
        } else {
            store.presentShellFolderLaunchSheet()
        }
        store.launchSheetDraft.workingDirectory = directory
        store.launchFromSheetDraft()
    }

    @MainActor
    static func chooseFolder() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the project folder your session starts in."
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}

struct HolyFirstWorkspaceCard: View {
    @ObservedObject var store: HolyWorkspaceStore
    @State private var folder: String?
    @State private var runtime: HolyFirstWorkspaceRuntime = .claude

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Start your first workspace")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(HolyGhosttyTheme.textPrimary)
            Text("Pick a project folder and an agent. Holy opens it in a session that keeps running even when you close the window.")
                .font(.system(size: 12))
                .foregroundStyle(HolyGhosttyTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Choose Project Folder…") {
                    if let chosen = HolyFirstWorkspaceRuntime.chooseFolder() { folder = chosen }
                }
                Text(folder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "No folder chosen")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(folder == nil ? HolyGhosttyTheme.textTertiary : HolyGhosttyTheme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Picker("Runtime", selection: $runtime) {
                ForEach(HolyFirstWorkspaceRuntime.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            HStack {
                Button("Attach Existing tmux Sessions…") { store.presentRemoteHosts() }
                    .buttonStyle(.link)
                Spacer()
                Button("Launch Session") {
                    if let folder { runtime.launch(in: store, directory: folder) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(folder == nil)
            }
        }
        .padding(22)
        .frame(maxWidth: 560)
        .background(RoundedRectangle(cornerRadius: 12).fill(HolyGhosttyTheme.bgElevated))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(HolyGhosttyTheme.borderActive))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Welcome & Setup sheet

enum HolyWelcomeStepOneContent {
    struct Pillar: Equatable, Identifiable, Sendable {
        let symbol: String
        let title: String
        let body: String

        var id: String { title }
    }

    static let headerTitle = "Welcome to Holy Ghostty"
    static let leadIn = "Your workstation, your laptop, and every AI lab, wired together as one durable workspace for running multiple labs across multiple repositories and Macs at once."

    static let pillars: [Pillar] = [
        Pillar(
            symbol: "square.stack.3d.up",
            title: "Every harness, one roster",
            body: "Pair Claude Code, Codex, Antigravity, OpenCode, and local models on the same project (with room for every new harness ahead), complete with unified status orbs, model and effort tags, and live multi-lab credit and rate-limit meters on one rail."
        ),
        Pillar(
            symbol: "sidebar.left",
            title: "Visible panes instead of hidden swarms",
            body: "Every Lead and Worker runs in a real tmux pane you can inspect at any second, nested cleanly into collapsible drawers under its repo's Lead and surviving app restarts, SSH drops, or laptop sleep."
        ),
        Pillar(
            symbol: "network",
            title: "Desktop power from your laptop (Host Link)",
            body: "Persistent single-SSH multiplexing streams remote tmux fleets at native Metal speed. Quitting Holy, shutting your laptop mid-wave, or clicking Clear only detaches the window (Attach reconnects; Command-click an orb stops one for good), and Restore recovers exact sessions even after a reboot."
        ),
        Pillar(
            symbol: "checkmark.seal",
            title: "Self-coordinating work, reaped only on verified done",
            body: "Workers branch into isolated Git worktrees, coordinate file ownership while building, and wake their Lead automatically; finished workers reap cleanly (pane, worktree, and branch) only when their commits and board state are actually done, leaving no zombie panes or orphaned worktrees."
        ),
        Pillar(
            symbol: "square.grid.2x2",
            title: "Four faces, one keystroke (‹ terminal · ⌘B/⌘W · ⌘L · ⌘I)",
            body: "Move instantly from live terminals to Board and War Plan (⌘B / ⌘W) to plan and launch waves, Library (⌘L) to search and resume every past session across labs, and GitHub Inbox (⌘I) to triage PRs and CI."
        ),
    ]

    static func libraryBadgeText(count: Int) -> String {
        "Your Library already holds \(count.formatted()) past AI sessions from this Mac."
    }
}

struct HolyWelcomeSetupView: View {
    static let libraryKeysNote = "Optional: use signed-in CLIs for Board AI, or configure API models and Library search. Keyword search works offline with zero keys."
    @ObservedObject var store: HolyWorkspaceStore
    @ObservedObject var presenter: HolyWelcomeSetupPresenter
    @ObservedObject var board: HolyMannaBoardModeStore
    @ObservedObject var archive: HolyArchiveModeStore
    @State private var readiness: HolyCLIReadinessSnapshot?
    @State private var prerequisites: HolySetupPrerequisites?
    @State private var checking = false
    @State private var checkFailure: String?
    @State private var requestID = UUID()
    @State private var bridgeState: HolyAgentStateBridgeInstallationState?
    @State private var enabling = false
    @State private var indicatorMessage: String?
    @State private var libraryCount: Int?
    @State private var launchRuntime: HolyFirstWorkspaceRuntime = .claude

    private var step: HolyWelcomeSetupStep { presenter.step }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
            }
            Divider()
            footer
        }
        .padding(24)
        .frame(width: 680, height: 650)
        .onAppear {
            loadLibraryCount()
            if step == .foundations || step == .start { check() }
        }
        .onChange(of: presenter.resumeRevision) { _ in check() }
        .onChange(of: presenter.step) { next in
            if (next == .foundations || next == .start) && readiness == nil && !checking { check() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Returning from a browser sign-in must discard the old answer.
            if readiness != nil || prerequisites != nil { check() }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach(HolyWelcomeSetupStep.allCases, id: \.self) { candidate in
                    Capsule()
                        .fill(candidate.rawValue <= step.rawValue ? HolyGhosttyTheme.accent : HolyGhosttyTheme.borderActive)
                        .frame(width: 28, height: 4)
                }
                Spacer()
                Text("Step \(step.rawValue + 1) of \(HolyWelcomeSetupStep.allCases.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(step == .howHolyWorks ? HolyWelcomeStepOneContent.headerTitle : step.title)
                .font(.title2.weight(.semibold))
        }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .howHolyWorks: howHolyWorks
        case .foundations: foundations
        case .libraryKeys: libraryKeys
        case .start: start
        }
    }

    private var footer: some View {
        HStack {
            Button("Skip Setup") { presenter.finish() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            if step != .howHolyWorks {
                Button("Back") { move(by: -1) }
            }
            if step == .start {
                Button("Finish") { presenter.finish() }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(step == .libraryKeys ? "Skip or Continue" : "Continue") { move(by: 1) }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Step 1

    private var howHolyWorks: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(HolyWelcomeStepOneContent.leadIn)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(HolyWelcomeStepOneContent.pillars) { pillar in
                idea(symbol: pillar.symbol, title: pillar.title, body: pillar.body)
            }
            if let libraryCount, libraryCount > 0 {
                Label(HolyWelcomeStepOneContent.libraryBadgeText(count: libraryCount), systemImage: "books.vertical")
                    .font(.callout)
                    .foregroundStyle(HolyGhosttyTheme.accent)
            }
        }
    }

    private func idea(symbol: String, title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .foregroundStyle(HolyGhosttyTheme.accent)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(body)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Step 2

    private var foundations: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let driftNotice = presenter.driftNotice {
                Label(driftNotice, systemImage: "sparkles")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(HolyGhosttyTheme.accent)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(HolyGhosttyTheme.accent.opacity(0.10)))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(HolyGhosttyTheme.accent.opacity(0.30)))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("Holy checks this Mac without starting any conversation.")
                    .foregroundStyle(.secondary)
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                Button("Check Again") { check() }.disabled(checking)
            }
            if let checkFailure {
                Label(checkFailure, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(HolyGhosttyTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            group("Foundations") {
                toolRow(.tmux, installed: prerequisites?.tmux, note: "Keeps agents running when Holy closes.")
                toolRow(.agentDo, installed: prerequisites?.agentDo, note: "Powers the Board and agent coordination.")
                setupRow(title: "GitHub CLI (optional)", note: "Feeds the GitHub Inbox.") {
                    if let prerequisites {
                        if !prerequisites.gh {
                            Text("Not installed").foregroundStyle(.secondary)
                        } else if prerequisites.ghSignedIn {
                            ready("Signed in")
                        } else {
                            Button("Sign In…") { open(.signIn(.gh)) }
                        }
                    } else {
                        unknown
                    }
                }
            }
            group("AI agents") {
                ForEach(HolySetupAccount.agents, id: \.self) { account in
                    harnessRow(account)
                }
            }
            group("Agent indicators") {
                VStack(alignment: .leading, spacing: 8) {
                    indicatorControl
                    if let indicatorMessage {
                        Text(indicatorMessage).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var indicatorControl: some View {
        switch bridgeState {
        case .installed?:
            ready("Indicators and notifications are on")
        case let .blocked(reason)?:
            Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(HolyGhosttyTheme.warning)
        default:
            HStack {
                Button(bridgeState == .notInstalled || bridgeState == nil
                       ? "Enable Agent Indicators & Notifications"
                       : "Repair Agent Indicators & Notifications") { enableIndicators() }
                    .buttonStyle(.borderedProminent)
                    .disabled(enabling)
                if enabling { ProgressView().controlSize(.small) }
            }
            Text("Lets each agent report working, waiting and finished to its orb, and lets Holy notify you.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func toolRow(_ tool: HolySetupTool, installed: Bool?, note: String) -> some View {
        setupRow(title: tool.title, note: note) {
            switch installed {
            case true?:
                if tool == .agentDo && prerequisites?.agentDoV2 == false {
                    Label("Update to v2+ required", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(HolyGhosttyTheme.warning)
                    Button("Open Update Command in Terminal") { open(.updateAgentDo) }
                } else {
                    ready("Installed")
                }
            case false?:
                Button("Open Install Command in Terminal") { open(.install(tool)) }
                    .help(tool == .tmux ? "Types \(tool.installCommand) (needs Homebrew) for you to run." : "Types the install command for you to run.")
            case nil: unknown
            }
        }
    }

    private func harnessRow(_ account: HolySetupAccount) -> some View {
        let row = readiness?.runtimes.first { $0.runtime == account.rawValue }
        let status = HolyWelcomeHarnessStatus.of(row)
        return setupRow(title: account.title, note: nil) {
            switch status {
            case .notChecked: if checking { unknown } else { Text("Not checked").foregroundStyle(.secondary) }
            case .notInstalled: Text("Not installed").foregroundStyle(.secondary)
            case .signInRequired: Button("Sign In…") { open(.signIn(account)) }
            case .signedIn: ready("Signed in")
            case let .unsupportedVersion(explanation):
                Label("Requires v2+", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(HolyGhosttyTheme.warning)
                    .help(explanation)
            case let .unverified(explanation):
                Button("Sign In…") { open(.signIn(account)) }.help(explanation)
            }
            if let row, ["droid", "cursor", "amp"].contains(account.rawValue),
               row.integration.state != .healthy || row.helper.state != .healthy {
                Button("Repair") {
                    Task {
                        do {
                            try await HolyCLIReadinessService.shared.repair(runtime: account.rawValue, host: nil, remove: false)
                            check()
                        } catch {
                            checkFailure = "Repair was refused. Check for a foreign adapter file or custom configuration."
                        }
                    }
                }.disabled(checking)
            }
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(HolyGhosttyTheme.bgElevated))
    }

    private func setupRow<Trailing: View>(title: String, note: String?, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            trailing()
        }
    }

    private func ready(_ text: String) -> some View {
        Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(HolyGhosttyTheme.success)
    }

    private var unknown: some View {
        Text("Checking…").foregroundStyle(.secondary)
    }

    // MARK: Step 3

    private var libraryKeys: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Self.libraryKeysNote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HolyIntelligenceSettingsView(board: board, archive: archive, embedded: true)
        }
    }

    // MARK: Step 4

    private var readyAgents: [HolySetupAccount] {
        HolySetupAccount.agents.filter { account in
            HolyWelcomeHarnessStatus.of(readiness?.runtimes.first { $0.runtime == account.rawValue }) == .signedIn
        }
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 14) {
            if checking && readiness == nil {
                unknown
            } else if readyAgents.isEmpty {
                Text("No AI agent is signed in yet. You can still start a shell, and sign in later from Help ▸ Welcome & Setup….")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(readyAgents, id: \.self) { account in ready("\(account.title) is ready") }
            }
            Divider()
            Text("Open your first project now, or finish and use the workspace's Start card.")
                .foregroundStyle(.secondary)
            HStack {
                Picker("Start with", selection: $launchRuntime) {
                    ForEach(HolyFirstWorkspaceRuntime.allCases) { Text($0.title).tag($0) }
                }
                .frame(maxWidth: 260)
                Button("Choose Project Folder & Launch…") { chooseAndLaunch() }
            }
        }
        .onAppear {
            if let first = readyAgents.first, let runtime = HolyFirstWorkspaceRuntime(rawValue: first.rawValue) {
                launchRuntime = runtime
            }
        }
    }

    // MARK: Actions

    private func move(by offset: Int) {
        guard let next = HolyWelcomeSetupStep(rawValue: step.rawValue + offset) else { return }
        presenter.step = next
    }

    private func check() {
        let token = UUID()
        requestID = token
        checking = true
        checkFailure = nil
        Task {
            async let tools = try? HolyCLIReadinessService.localPrerequisites()
            let snapshot = try? await HolyCLIReadinessService.shared.check(host: nil, directory: nil)
            let found = await tools
            let bridge = await Task.detached(priority: .userInitiated) {
                HolyAgentStateBridgeInstaller.currentUserInstallationState()
            }.value
            guard requestID == token else { return }
            prerequisites = found
            readiness = snapshot
            bridgeState = bridge
            checking = false
            if let found, let snapshot {
                let current = HolyStartupReadinessDrift.findings(
                    prerequisites: found,
                    readiness: snapshot,
                    bridgeState: bridge
                )
                presenter.defaults.set(current.map(\.key), forKey: HolyStartupReadinessDrift.baselineKey)
            }
            if snapshot == nil || found == nil {
                checkFailure = "Part of this Mac's setup could not be read. Check Again after installing missing tools."
            }
        }
    }

    private func enableIndicators() {
        enabling = true
        indicatorMessage = nil
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                HolyAgentStateBridgeInstaller.installForCurrentUser()
            }.value
            let granted = (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            bridgeState = await Task.detached(priority: .userInitiated) {
                HolyAgentStateBridgeInstaller.currentUserInstallationState()
            }.value
            if let prerequisites, let readiness, let bridgeState {
                let current = HolyStartupReadinessDrift.findings(
                    prerequisites: prerequisites,
                    readiness: readiness,
                    bridgeState: bridgeState
                )
                presenter.defaults.set(current.map(\.key), forKey: HolyStartupReadinessDrift.baselineKey)
            }
            enabling = false
            var lines: [String] = []
            if outcome == nil {
                lines.append("Holy could not enable indicators: a file it does not own sits where its hooks go. Settings > Harnesses & Indicators shows readiness.")
            } else {
                lines.append("Codex asks you to approve Holy's hooks once: type /hooks in a Codex session.")
            }
            if !granted {
                lines.append("Notifications are off. Turn them on in System Settings ▸ Notifications ▸ Holy Ghostty.")
            }
            indicatorMessage = lines.joined(separator: " ")
        }
    }

    private func open(_ command: HolySetupCommand) {
        let executable: String?
        if case let .signIn(account) = command {
            executable = readiness?.runtimes.first { $0.runtime == account.rawValue && !$0.executable.isEmpty }?.executable
        } else {
            executable = nil
        }
        guard let session = store.openOrFocusSetupSession(for: command, board: board, archive: archive,
                                                        executablePath: executable) else {
            checkFailure = "Holy could not open a terminal pane for \(command.title)."
            return
        }
        presenter.shouldAutoResumeOnActivation = { [weak store] sessionID in
            guard let store else { return false }
            guard let session = store.sessions.first(where: { $0.id == sessionID }) else { return true }
            return session.surfaceView.processProvablyExited
        }
        presenter.suspend(for: command, sessionID: session.id)
    }

    private func chooseAndLaunch() {
        guard let folder = HolyFirstWorkspaceRuntime.chooseFolder() else { return }
        let runtime = launchRuntime
        presenter.finish()
        // The launch sheet may need to show; let this sheet leave first.
        DispatchQueue.main.async { runtime.launch(in: store, directory: folder) }
    }

    private func loadLibraryCount() {
        let url = HolyDatabasePaths.archiveDatabaseURL
        guard libraryCount == nil, FileManager.default.fileExists(atPath: url.path) else { return }
        Task {
            let count = try? await Task.detached(priority: .utility) {
                try HolyArchiveRepository(databaseURL: url).parentSessionCount()
            }.value
            libraryCount = count
        }
    }
}

/// Shown on the workspace while setup has stepped aside for a pane.
struct HolyWelcomeSetupResumeBar: View {
    @ObservedObject var presenter: HolyWelcomeSetupPresenter

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checklist").foregroundStyle(HolyGhosttyTheme.accent)
            Text("Setup paused · \(presenter.suspendedCommand?.title ?? "Terminal task")")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(HolyGhosttyTheme.textPrimary)
            Spacer()
            Button("Back to Setup") { presenter.resume() }
                .controlSize(.small)
        }
        // The workspace extends under the titlebar; keep native window controls clear.
        .padding(.leading, 80)
        .padding(.trailing, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: HolyWorkspaceLayout.titlebarControlInset)
        .background(HolyGhosttyTheme.bgSurface)
        .overlay(alignment: .bottom) { Divider() }
    }
}
