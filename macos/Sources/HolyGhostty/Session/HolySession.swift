import AppKit
import Combine
import Foundation
import GhosttyKit

struct HolySessionModelSelection: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case codexFooter
        case openCodePrompt
        case nativeHook
        case antigravityFooter
        case tmuxGeminiLabel
        case archivedSeed
    }

    let runtime: HolySessionRuntime
    let modelName: String
    let provider: String?
    let qualifier: String?
    let source: Source

    var shorthand: String? { HolyModelShorthand.label(modelName, qualifier: qualifier) }
    var statusLabel: String { shorthand ?? "" }
}

enum HolySessionModelSelectionParser {
    /// Normalize producer-reported model evidence. Launch preferences and text
    /// containing CLI flags are not observations of the live selected model.
    static func nativeSelection(runtime: HolySessionRuntime, model: String, effort: String?) -> HolySessionModelSelection? {
        var name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        var qualifier = effort
        var provider: String?
        if runtime == .cursor, name.contains("[") || name.contains("]") {
            guard name.hasSuffix("]"), let start = name.firstIndex(of: "["),
                  name[..<start].range(of: #"\A[A-Za-z0-9][A-Za-z0-9._:/-]*\z"#, options: .regularExpression) != nil else { return nil }
            let options = name[name.index(after: start)..<name.index(before: name.endIndex)]
            var seen: Set<String> = []
            for option in options.split(separator: ",", omittingEmptySubsequences: false) {
                let pair = option.split(separator: "=", omittingEmptySubsequences: false)
                guard pair.count == 2 else { return nil }
                let key = pair[0].trimmingCharacters(in: .whitespaces)
                let value = pair[1].trimmingCharacters(in: .whitespaces)
                guard seen.insert(key).inserted,
                      key.range(of: #"\A[a-z][a-z_]*\z"#, options: .regularExpression) != nil,
                      value.range(of: #"\A[A-Za-z0-9._-]+\z"#, options: .regularExpression) != nil else { return nil }
                if key == "effort" {
                    guard ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"].contains(value) else { return nil }
                    qualifier = effort ?? value
                }
            }
            name = String(name[..<start])
        }
        if runtime == .amp, let slash = name.firstIndex(of: "/") {
            provider = String(name[..<slash])
            name = String(name[name.index(after: slash)...])
            guard let provider, !provider.isEmpty,
                  provider.range(of: #"\A[A-Za-z0-9._-]+\z"#, options: .regularExpression) != nil else { return nil }
        }
        guard HolyModelShorthand.label(name, qualifier: qualifier) != nil,
              qualifier?.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) != true else { return nil }
        return .init(runtime: runtime, modelName: name, provider: provider, qualifier: qualifier, source: .nativeHook)
    }

    private static let codexFooterPattern = try? NSRegularExpression(
        pattern: #"(?i)^\s*((?:gpt-[a-z0-9][a-z0-9._-]*|o[1-9](?:-[a-z0-9._-]+)?|codex-[a-z0-9][a-z0-9._-]*))\s+(?:fast\s+)?(none|minimal|low|medium|high|xhigh|max|ultra)(?:\s+fast)?(?:\s+·\s+.+)?\s*$"#
    )
    private static let antigravityFooterPattern = try? NSRegularExpression(
        pattern: #"(?i)^(?:.*\S[ \t]{2,}|[ \t]{2,})(?:auto|plan|fast|manual)\s+·\s+((?:gemini|claude|gpt)[a-z0-9 ._-]{1,80}?)\s+·\s+(minimal|low|medium|high|xhigh|max|ultra)\s*$"#
    )
    private static let openCodePromptPattern = try? NSRegularExpression(
        pattern: #"(?i)^\s*(?:build|plan)\s*(?:-|·)\s*(.{1,56}?)\s+(anthropic|openai|google|xai|deepseek|mistral|openrouter)\s*(?:-|·)\s*([a-z0-9][a-z0-9._-]{0,31})\s*$"#
    )
    static func selection(
        from visibleContents: String,
        expectedRuntime: HolySessionRuntime? = nil
    ) -> HolySessionModelSelection? {
        // These are persistent live UI rows, not transcript evidence. Codex's
        // footer is the final row. OpenCode can render a prompt plus two
        // metadata rows, so it gets a slightly wider live-chrome window.
        // Looking farther back allows pasted examples and exited-TUI remnants
        // to masquerade as the selected model.
        let liveChromeLineCount = expectedRuntime == .opencode ? 4 : 2
        let lines = visibleContents.components(separatedBy: .newlines)
        let candidateLines = (expectedRuntime == .antigravity
            ? lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } : lines).suffix(liveChromeLineCount)

        for rawLine in candidateLines.reversed() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            if expectedRuntime == .antigravity,
               let captures = match(rawLine, regex: antigravityFooterPattern) {
                return .init(runtime: .antigravity, modelName: captures[1], provider: "Google",
                             qualifier: captures[2].lowercased(), source: .antigravityFooter)
            }

            if let selection = match(line, regex: codexFooterPattern).map({ captures in
                HolySessionModelSelection(
                    runtime: .codex,
                    modelName: captures[1],
                    provider: "OpenAI",
                    qualifier: captures[2].lowercased(),
                    source: .codexFooter
                )
            }), expectedRuntime == nil || selection.runtime == expectedRuntime {
                return selection
            }
            if let selection = match(line, regex: openCodePromptPattern).map({ captures in
                HolySessionModelSelection(
                    runtime: .opencode,
                    modelName: captures[1],
                    provider: captures[2],
                    qualifier: captures[3].lowercased(),
                    source: .openCodePrompt
                )
            }), expectedRuntime == nil || selection.runtime == expectedRuntime {
                return selection
            }
        }

        return nil
    }

    static func containsCodexFooter(in visibleContents: String) -> Bool {
        visibleContents
            .components(separatedBy: .newlines)
            .contains { match($0.trimmingCharacters(in: .whitespacesAndNewlines), regex: codexFooterPattern) != nil }
    }

    private static func match(
        _ line: String,
        regex: NSRegularExpression?
    ) -> [String]? {
        guard let regex else { return nil }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let result = regex.firstMatch(in: line, range: range) else { return nil }

        return (0..<result.numberOfRanges).map { index in
            let captureRange = result.range(at: index)
            guard captureRange.location != NSNotFound,
                  let swiftRange = Range(captureRange, in: line) else {
                return ""
            }
            return String(line[swiftRange])
        }
    }
}

struct HolyTmuxModelLabelDeliveryState {
    struct Attempt: Equatable, Sendable {
        let label: String?
    }

    private(set) var desired: Attempt?
    private(set) var delivered: Attempt?
    private(set) var inFlight: Attempt?
    private(set) var retryAttempt = 0
    private(set) var retryNotBefore: Date = .distantPast

    mutating func request(_ label: String?) {
        desired = .init(label: label)
    }

    mutating func beginAttempt(now: Date = .init()) -> Attempt? {
        guard inFlight == nil,
              let desired,
              desired != delivered,
              now >= retryNotBefore else {
            return nil
        }
        inFlight = desired
        return desired
    }

    mutating func complete(
        _ attempt: Attempt,
        succeeded: Bool,
        now: Date = .init()
    ) {
        guard inFlight == attempt else { return }
        inFlight = nil
        if succeeded {
            delivered = attempt
            retryAttempt = 0
            retryNotBefore = .distantPast
        } else {
            retryAttempt = min(retryAttempt + 1, 5)
            retryNotBefore = now.addingTimeInterval(
                pow(2, Double(retryAttempt - 1))
            )
        }
    }
}

/// Everything a supervisor and its sessions reach outside the app: the
/// terminal command of a viewer, the pool that admits remote viewers, the
/// writes a session sends to the tmux server that owns it, and the database
/// its alert history is recorded in. Production renders the real tmux and
/// Host Link commands and records to the app database. An isolated fixture
/// owns an inert process and inert writes and records no history, so a test
/// session can carry a real tmux identity without ever reaching a tmux
/// server, an SSH host or a database.
struct HolySessionEnvironment {
    var panePool: HolySSHPanePool
    var modelSeedHomeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    var surfaceConfiguration: @MainActor (HolySessionLaunchSpec, UUID, HolySSHPanePool) -> Ghostty.SurfaceConfiguration
    var deliverModelLabel: @Sendable (HolyTmuxModelLabelUpdateCommand) async throws -> Bool
    var deliverSessionMetadata: @Sendable (HolyTmuxSessionMetadataUpdateCommand) async throws -> Bool
    /// Where alert deliveries are recorded beside their notification. Nil
    /// records nothing and opens no database.
    var alertHistory: HolyInboxAlertStore?
    /// Whether the supervisor may ask macOS for permission to notify.
    var requestsNotificationAuthorization: Bool

    static var production: HolySessionEnvironment {
        .init(
            panePool: .shared,
            surfaceConfiguration: { launchSpec, viewerID, panePool in
                HolyTmuxCommandBuilder.surfaceConfiguration(for: launchSpec, viewerID: viewerID, panePool: panePool)
            },
            deliverModelLabel: { try await $0.deliver() },
            deliverSessionMetadata: { try await $0.deliver() },
            alertHistory: HolyInboxAlertStore(),
            requestsNotificationAuthorization: true
        )
    }
}

@MainActor
final class HolySession: ObservableObject, Identifiable {
    let id: UUID
    let surfaceView: Ghostty.SurfaceView
    let awaitsRemoteObservation: Bool
    let viewerID = UUID()
    @Published private(set) var paneAttachmentQueued = false
    @Published private(set) var isRemoteViewerHibernated = false
    private(set) var lastRemoteViewerActiveAt: Date = .now
    private var reportsPaneLaunchExit = false
    private let ghosttyApp: ghostty_app_t
    private let panePool: HolySSHPanePool
    private let environment: HolySessionEnvironment

    @Published private(set) var record: HolySessionRecord
    @Published private(set) var phase: HolySessionPhase = .active
    @Published private(set) var preview: String = ""
    @Published private(set) var signals: [HolySessionSignal] = []
    @Published private(set) var commandTelemetry: HolySessionCommandTelemetry = .empty
    @Published private(set) var budgetTelemetry: HolySessionBudgetTelemetry = .empty
    @Published private(set) var runtimeTelemetry: HolySessionRuntimeTelemetry = .empty
    @Published private(set) var gitSnapshot: HolyGitSnapshot?
    @Published private(set) var activityAt: Date
    @Published private(set) var inferredRuntime: HolySessionRuntime?
    @Published private var modelEvidence = HolySessionModelEvidence()
    private(set) var modelSelection: HolySessionModelSelection? {
        get { modelEvidence.selection }
        set {
            var next = modelEvidence
            next.receiveNative(newValue, metadata: nativeHarnessMetadata)
            if next != modelEvidence { modelEvidence = next }
        }
    }
    private var archivedModelSeedIdentity: String?
    private(set) var nativeHarnessMetadata: HolyHarnessMetadata?
    private var nativeModelRuntime: HolySessionRuntime?
    /// Last valid state emitted by the harness running in this exact pane.
    /// Screen-derived telemetry never writes this value.
    @Published private(set) var agentStateEnvelope: HolyAgentStateEnvelope?
    @Published private(set) var agentStateObservedAt: Date?
    /// Last working directory tmux discovery reported for this pane that
    /// exists on its host. Observed state only: the launch spec keeps the
    /// directory Holy recorded at creation.
    @Published private(set) var observedWorkingDirectory: String? {
        didSet { record.lastObservedWorkingDirectory = observedWorkingDirectory }
    }
    @Published private(set) var metadataSyncIssue: String?
    @Published var remoteAttachmentIssue: String?
    private var metadataConflicts: Set<HolyTmuxSessionMetadataMerge.Field> = []
    private var discoveredMetadata: HolyTmuxSessionMetadataSnapshot = .empty
    /// Shared identity used by roster, board/coord joins, archive, and restore.
    var harnessSessionID: String? { record.effectiveHarnessSessionID }
    /// Live count of Claude Code background shells, read from the input-box
    /// footer chrome ("⏵⏵ auto mode on · 1 shell · ← for agents"). Feeds the
    /// watcher eye alongside armed /loop wakeups; never a working claim.
    @Published private(set) var backgroundShellCount: Int = 0

    private var cancellables: Set<AnyCancellable> = []
    private var gitRefreshTask: Task<Void, Never>?
    private var lastGitRefreshDirectory: String?
    private var lastGitRefreshAt: Date = .distantPast
    private var previewEvidenceSignature: String?
    private var previewEvidenceFirstObservedAt: Date = .now
    private var repeatedPreviewEvidenceCount = 0
    private var visibleActivitySignature: String?
    private var visibleActivityChangedAt: Date = .distantPast
    private var isPresentedInWorkspace = false
    private var surfaceOcclusionVisible: Bool?
    private var lastDerivedStateRefreshAt: Date = .distantPast
    private var tmuxModelLabelSyncTask: Task<Void, Never>?
    private var tmuxModelLabelDelivery = HolyTmuxModelLabelDeliveryState()
    private var tmuxSessionMetadataSyncTask: Task<Void, Never>?
    private var tmuxSessionMetadataRetryTask: Task<Void, Never>?
    private var tmuxSessionMetadataDelivery = HolyTmuxSessionMetadataDeliveryState()
    private var lastModelEvidenceAt: Date?

    private static let visibleDerivedStateRefreshInterval: TimeInterval = 1.25
    /// Shared background cadence: derived-state polls and the coord wake consumer.
    nonisolated static let backgroundDerivedStateRefreshInterval: TimeInterval = 15
    private static let activeProgressActivityRefreshInterval: TimeInterval = 10
    private static let visibleGitRefreshInterval: TimeInterval = 10
    private static let backgroundGitRefreshInterval: TimeInterval = 120
    private static let minimumModelEvidenceGraceInterval: TimeInterval = 10

    init(
        record: HolySessionRecord,
        app: ghostty_app_t,
        deferRemoteAttachment: Bool = false,
        hibernateRemoteViewer: Bool = false,
        paneLaunchIsUserAction: Bool = false,
        attachOnly: Bool = false,
        panePool: HolySSHPanePool? = nil,
        environment: HolySessionEnvironment = .production
    ) {
        var environment = environment
        if let panePool { environment.panePool = panePool }
        let panePool = environment.panePool
        // A reconnect asked for from Hosts attaches or fails. The stored
        // record keeps its own launch spec; only this viewer's command is told
        // not to create a session that is no longer there. A remote viewer is
        // already an identity-guarded attach.
        let viewerLaunchSpec = attachOnly
            ? HolyTmuxCommandBuilder.attachmentLaunchSpec(record.launchSpec) : record.launchSpec
        self.id = record.id
        self.record = record
        if record.launchSpec.runtime == .shell,
           let resumedRuntime = record.launchSpec.recoveryIdentity?.runtime,
           resumedRuntime != .shell {
            self.inferredRuntime = resumedRuntime
        }
        self.observedWorkingDirectory = record.lastObservedWorkingDirectory
        self.ghosttyApp = app
        self.panePool = panePool
        self.environment = environment
        let shouldDefer = deferRemoteAttachment || (record.launchSpec.transport.isRemote && record.launchSpec.tmux != nil
            && (record.launchSpec.tmux?.pendingCreateID != nil || record.launchSpec.tmux?.observedIdentity == nil))
        self.awaitsRemoteObservation = shouldDefer
        let shouldHibernate = hibernateRemoteViewer && !shouldDefer
            && record.launchSpec.transport.isRemote && record.launchSpec.tmux != nil
        self.isRemoteViewerHibernated = shouldHibernate
        let queuePane = !shouldDefer && !shouldHibernate && record.launchSpec.transport.isRemote && record.launchSpec.tmux != nil
        self.surfaceView = Ghostty.SurfaceView(app, baseConfig: shouldHibernate || shouldDefer || queuePane ? nil : environment.surfaceConfiguration(viewerLaunchSpec, viewerID, panePool),
            uuid: record.id, startImmediately: !shouldDefer && !queuePane && !shouldHibernate)
        self.surfaceView.isRemoteSession = record.launchSpec.transport.isRemote
        self.activityAt = record.updatedAt
        self.lastRemoteViewerActiveAt = .now
        surfaceView.setFrameSize(Self.detachedSurfaceFallbackSize)
        surfaceView.sizeDidChange(Self.detachedSurfaceFallbackSize)
        setSurfaceOcclusionVisible(false)
        bind()
        if queuePane { enqueuePaneAttachment(app: app, userAction: paneLaunchIsUserAction) }
        refreshDerivedState(forceGitRefresh: true)
    }

    private func enqueuePaneAttachment(app: ghostty_app_t, userAction: Bool) {
        guard let route = record.launchSpec.transport.sshDestination else { return }
        paneAttachmentQueued = true
        let viewer = viewerID
        let pool = panePool
        // The pointer is used only by this main-actor closure. Queued rows have
        // no renderer process/PTY until their opening permit is granted.
        let start: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self else {
                Task { await pool.launches.complete(viewer) }
                return
            }
            self.paneAttachmentQueued = false
            self.reportsPaneLaunchExit = true
            self.lastRemoteViewerActiveAt = .now
            if self.isPresentedInWorkspace {
                pool.setForegroundLane(true, for: viewer)
            }
            self.surfaceView.startTerminalIO(app,
                baseConfig: self.environment.surfaceConfiguration(self.record.launchSpec, viewer, pool))
            self.surfaceView.sizeDidChange(self.surfaceView.bounds.size)
            self.setSurfaceOcclusionVisible(self.isPresentedInWorkspace)
            if self.surfaceView.surface == nil {
                Task { await pool.launches.complete(viewer) }
                self.remoteAttachmentIssue = "The terminal could not start."
            }
        }
        Task {
            await pool.launches.enqueue(.init(id: viewer, route: route, userAction: userAction,
                start: { await start() }, fail: { [weak self] reason in
                    await MainActor.run {
                        self?.paneAttachmentQueued = false
                        self?.remoteAttachmentIssue = reason
                    }
                }))
        }
    }

    func markForegroundPaneLaunch() {
        panePool.setForegroundLane(true, for: viewerID)
    }

    func wakeHibernatedRemoteViewer(userAction: Bool = true, foreground: Bool = true) {
        guard isRemoteViewerHibernated else { return }
        isRemoteViewerHibernated = false
        remoteAttachmentIssue = nil
        lastRemoteViewerActiveAt = .now
        if foreground {
            panePool.setForegroundLane(true, for: viewerID)
        }
        enqueuePaneAttachment(app: ghosttyApp, userAction: userAction)
    }

    func inheritPresentationSnapshot(from prior: HolySession) {
        phase = prior.phase
        if !prior.preview.isEmpty {
            preview = prior.preview
        }
        signals = prior.signals
        commandTelemetry = prior.commandTelemetry
        budgetTelemetry = prior.budgetTelemetry
        runtimeTelemetry = prior.runtimeTelemetry
        gitSnapshot = prior.gitSnapshot
        activityAt = prior.activityAt
        inferredRuntime = prior.inferredRuntime
        modelEvidence = prior.modelEvidence
        archivedModelSeedIdentity = prior.archivedModelSeedIdentity
        nativeHarnessMetadata = prior.nativeHarnessMetadata
        nativeModelRuntime = prior.nativeModelRuntime
        agentStateEnvelope = prior.agentStateEnvelope
        agentStateObservedAt = prior.agentStateObservedAt
        observedWorkingDirectory = prior.observedWorkingDirectory
        discoveredMetadata = prior.discoveredMetadata
        backgroundShellCount = prior.backgroundShellCount
    }

    /// The user has asked for this terminal while its pane still waits its
    /// turn to open a connection: it takes a user's turn from here on.
    func promotePaneLaunch() async {
        guard paneAttachmentQueued else { return }
        await panePool.launches.promote(viewerID)
    }

    deinit {
        let viewer = viewerID
        let pool = panePool
        Task { await pool.launches.complete(viewer) }
    }

    private static let detachedSurfaceFallbackSize = CGSize(width: 1_240, height: 820)

    var title: String {
        let configured = record.launchSpec.resolvedTitle
        guard configured == "Shell" else { return configured }
        return Self.normalizedTerminalTitle(surfaceView.title) ?? configured
    }

    var runtime: HolySessionRuntime {
        record.launchSpec.runtime
    }

    var displayRuntime: HolySessionRuntime {
        Self.resolvedDisplayRuntime(
            launchRuntime: runtime,
            inferredRuntime: inferredRuntime
        )
    }

    var displayTitle: String {
        let configured = record.launchSpec.resolvedTitle
        guard Self.isDefaultTitle(configured, for: runtime) else {
            return configured
        }

        // Placeholder/default title. Derive a STABLE name from the session's
        // identity — its repository or working directory — and fall back to the
        // runtime name. Never the live terminal title: agents such as Claude
        // Code rewrite the OSC title to a per-task summary that churns as they
        // work (and produced garbage roster names like "Lives" scraped from
        // on-screen prose).
        if let project = displayProjectName {
            return project
        }

        return displayRuntime.displayName
    }

    var displayLineTitle: String {
        guard let project = displayProjectName,
              !displayTitle.localizedCaseInsensitiveContains(project) else {
            return displayTitle
        }

        return "\(displayTitle) — \(project)"
    }

    var rosterTitleOverride: String? {
        Self.rosterTitleOverride(
            from: record.launchSpec.title,
            runtime: runtime,
            transport: record.launchSpec.transport
        )
    }

    var note: String? {
        Self.normalizedMetadataString(record.launchSpec.note)
    }

    /// The Lead this worker names, `"none"` for an explicit choice of no Lead,
    /// or nil when it was never tagged.
    var parentLead: String? { Self.normalizedMetadataString(record.launchSpec.parentLead) }

    var isFocused: Bool {
        record.launchSpec.isFocused ?? false
    }

    var displayProjectName: String? {
        // Stable identity only — repository name, then working directory.
        // Deliberately NOT inferred from live screen content (it produced
        // churning, wrong names like a word scraped from chat prose).
        if let directory = workingDirectory, let root = HolyMannaWorkerWorktrees.coordinates(directory)?.root {
            return Self.displayName(fromPathComponent: URL(fileURLWithPath: root).lastPathComponent)
        }

        if let repositoryName = gitSnapshot?.repositoryName {
            return Self.displayName(fromPathComponent: repositoryName)
        }

        if let directory = workingDirectory {
            return Self.displayName(fromPathComponent: URL(fileURLWithPath: directory).lastPathComponent)
        }

        return nil
    }

    var budget: HolySessionBudget {
        record.launchSpec.budget ?? .none
    }

    /// Where the session is now. tmux discovery's observed pane path wins:
    /// the launch spec keeps the directory Holy recorded at creation, and
    /// since 1a04ce38c (2026-09-26) discovery no longer rewrites it, so a
    /// shell created at `~/Custom-Coding` and moved into a project stayed at
    /// the umbrella for the roster, the git snapshot, new shells, and the
    /// board (`manna state` refuses non-board roots).
    /// The surface pwd is the outer shell's, so an attached tmux session
    /// without an observation keeps its recorded directory.
    var workingDirectory: String? {
        if let observedWorkingDirectory {
            return observedWorkingDirectory
        }
        let recordedWorkingDirectory = Self.normalizedMetadataString(record.launchSpec.workingDirectory)
        if prefersTmuxWorkingDirectory,
           let recordedWorkingDirectory {
            return recordedWorkingDirectory
        }

        return surfaceView.pwd ?? recordedWorkingDirectory
    }

    var repositoryName: String? {
        gitSnapshot?.repositoryName
    }

    var branchDisplayName: String {
        gitSnapshot?.branchDisplayName ?? "No Repository"
    }

    var observedBranchName: String? {
        guard let gitSnapshot,
              !gitSnapshot.isDetachedHead else {
            return nil
        }

        let trimmed = gitSnapshot.branch.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var ownership: HolySessionOwnership {
        HolySessionOwnership.derived(
            workspace: record.launchSpec.workspace,
            gitSnapshot: gitSnapshot,
            fallbackWorktreePath: workingDirectory
        )
    }

    var hasBranchOwnershipDrift: Bool {
        ownership.hasDrift(
            observedBranchName: observedBranchName,
            isDetachedHead: gitSnapshot?.isDetachedHead == true
        )
    }

    private var prefersTmuxWorkingDirectory: Bool {
        guard let tmux = record.launchSpec.tmux?.normalized else {
            return false
        }

        return tmux.createIfMissing == false
    }

    var ownershipStatusText: String {
        ownership.branchStatusText(
            observedBranchName: observedBranchName,
            observedBranchDisplayName: branchDisplayName,
            isDetachedHead: gitSnapshot?.isDetachedHead == true
        )
    }

    var changeSummaryText: String {
        gitSnapshot?.changeSummaryText ?? "No git context"
    }

    var commandDisplay: String {
        if let command = record.launchSpec.command, !command.isEmpty {
            return command
        }
        return record.launchSpec.runtime.displayName
    }

    var statusText: String {
        phase.displayName
    }

    var compactStatusText: String {
        switch phase {
        case .active:
            return phase.displayName
        case .working:
            switch runtimeTelemetry.activityKind {
            case .planningQuestion:
                return "Planning"
            case .swarming:
                return "Swarming"
            case .reading:
                return "Reading"
            case .editing:
                return "Editing"
            case .command:
                return "Running"
            case .stalled:
                return "Stalled"
            case .looping:
                return "Looping"
            default:
                return "Working"
            }
        case .waitingInput:
            if runtimeTelemetry.activityKind == .planningQuestion {
                return "Planning"
            }
            return "Needs Input"
        case .completed:
            return "Done"
        case .failed:
            return "Issue"
        }
    }

    var activityHelpText: String {
        guard phase != .active else {
            return "\(displayRuntime.displayName): Ready"
        }

        if phase == .working, runtimeTelemetry.activityKind == .failure {
            return "\(displayRuntime.displayName): Working"
        }

        return Self.normalizedMetadataString(runtimeTelemetry.headline)
            ?? Self.normalizedMetadataString(runtimeTelemetry.detail)
            ?? "\(displayRuntime.displayName): \(compactStatusText)"
    }

    var missionDisplay: String {
        record.launchSpec.objective ?? "No mission defined"
    }

    var budgetStatus: HolySessionBudgetStatus {
        guard budget.isConfigured else { return .none }

        let tokenUtilization = utilization(used: budgetTelemetry.resolvedTotalTokens, limit: budget.tokenLimit)
        let costUtilization = utilization(used: budgetTelemetry.estimatedCostUSD, limit: budget.costLimitUSD)
        let utilization = max(tokenUtilization ?? 0, costUtilization ?? 0)

        if utilization >= 1 {
            return .exceeded
        }

        if utilization >= budget.warningThreshold {
            return .warning
        }

        return .healthy
    }

    var budgetSummaryText: String {
        let parts = [
            budgetTelemetry.resolvedTotalTokens.map(Self.tokenCountText),
            budgetTelemetry.estimatedCostUSD.map(Self.currencyText),
        ].compactMap { $0 }

        if !parts.isEmpty {
            return parts.joined(separator: " · ")
        }

        if budget.isConfigured {
            return "Budget configured, no usage detected yet"
        }

        return "No budget configured"
    }

    var budgetRemainingText: String {
        guard budget.isConfigured else { return "No limit" }

        var parts: [String] = []
        if let tokenLimit = budget.tokenLimit {
            let used = budgetTelemetry.resolvedTotalTokens ?? 0
            let remaining = max(0, tokenLimit - used)
            parts.append("\(Self.tokenCountText(remaining)) left")
        }

        if let costLimitUSD = budget.costLimitUSD {
            let used = budgetTelemetry.estimatedCostUSD ?? 0
            let remaining = max(0, costLimitUSD - used)
            parts.append("\(Self.currencyText(remaining)) left")
        }

        return parts.isEmpty ? "No limit" : parts.joined(separator: " · ")
    }

    var budgetBurnRateText: String {
        let elapsedMinutes = max(1 / 60, activityAt.timeIntervalSince(record.createdAt) / 60)
        var parts: [String] = []

        if let totalTokens = budgetTelemetry.resolvedTotalTokens, totalTokens > 0 {
            parts.append("\(Self.tokenCountText(Int(Double(totalTokens) / elapsedMinutes)))/min")
        }

        if let estimatedCostUSD = budgetTelemetry.estimatedCostUSD, estimatedCostUSD > 0 {
            let hourly = estimatedCostUSD / max(1 / 3600, activityAt.timeIntervalSince(record.createdAt) / 3600)
            parts.append("\(Self.currencyText(hourly))/hr")
        }

        return parts.isEmpty ? "Unknown" : parts.joined(separator: " · ")
    }

    var runtimeTelemetrySummaryText: String? {
        guard runtimeTelemetry.isMeaningful else { return nil }

        var segments: [String] = []
        if let headline = runtimeTelemetry.headline, !headline.isEmpty {
            segments.append(headline)
        }
        if segments.isEmpty, let artifactSummary = runtimeTelemetry.artifactSummary, !artifactSummary.isEmpty {
            segments.append(artifactSummary)
        }
        if segments.isEmpty, let progressPercent = runtimeTelemetry.progressPercent {
            segments.append("\(progressPercent)%")
        }

        if segments.isEmpty, let command = runtimeTelemetry.command, !command.isEmpty {
            segments.append(command)
        }

        if segments.isEmpty,
           let filePath = runtimeTelemetry.filePath,
           !filePath.isEmpty {
            segments.append(filePath)
        }

        if segments.isEmpty,
           let nextStepHint = runtimeTelemetry.nextStepHint,
           !nextStepHint.isEmpty {
            segments.append(nextStepHint)
        }

        return segments.isEmpty ? nil : segments.joined(separator: " · ")
    }

    var primarySignal: HolySessionSignal? {
        signals.first ?? commandTelemetry.recentSignal
    }

    var primarySignalHeadline: String {
        primarySignal?.headline ?? HolySessionAdapterRegistry.adapter(for: displayRuntime).idleHeadline
    }

    var primarySignalDetail: String {
        if let primarySignal {
            return primarySignal.detail
        }

        if preview == "Interactive shell ready." {
            return HolySessionAdapterRegistry.adapter(for: displayRuntime).idleDetail
        }

        return preview
    }

    func rename(to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        record.launchSpec.title = title
        record.launchSpec.titleUpdatedAtMilliseconds = HolyTmuxSessionTitle.isGenerated(title) ? nil : nextMetadataStamp(
            local: record.launchSpec.titleUpdatedAtMilliseconds,
            remote: discoveredMetadata.title?.updatedAtMilliseconds
        )
        clearMetadataConflict(.title)
        markUpdated()
        objectWillChange.send()
        if record.launchSpec.titleUpdatedAtMilliseconds != nil {
            requestTmuxSessionMetadataSync(includeTitle: true)
        }
    }

    func setNote(_ note: String?) {
        let normalizedNote = Self.normalizedMetadataString(note)
        guard record.launchSpec.note != normalizedNote
                || record.launchSpec.noteUpdatedAtMilliseconds == nil
                || metadataConflicts.contains(.note) else {
            return
        }
        let now = Date()
        record.launchSpec.note = normalizedNote
        record.launchSpec.noteUpdatedAtMilliseconds = nextMetadataStamp(
            local: record.launchSpec.noteUpdatedAtMilliseconds,
            remote: discoveredMetadata.note?.updatedAtMilliseconds
        )
        clearMetadataConflict(.note)
        markUpdated(at: now)
        objectWillChange.send()
        requestTmuxSessionMetadataSync(includeNote: true)
    }

    func setFocused(_ focused: Bool) {
        guard isFocused != focused
                || record.launchSpec.todayPinUpdatedAtMilliseconds == nil
                || metadataConflicts.contains(.todayPin) else {
            return
        }
        let now = Date()
        // Store nil when unfocused so launch specs stay clean / template-safe.
        record.launchSpec.isFocused = focused ? true : nil
        record.launchSpec.todayPinUpdatedAtMilliseconds = nextMetadataStamp(
            local: record.launchSpec.todayPinUpdatedAtMilliseconds,
            remote: discoveredMetadata.todayPin?.updatedAtMilliseconds
        )
        clearMetadataConflict(.todayPin)
        markUpdated(at: now)
        objectWillChange.send()
        requestTmuxSessionMetadataSync(includeTodayPin: true)
    }

    func setLead(_ lead: Bool) {
        guard isLeadSession != lead
                || record.launchSpec.isLead != lead
                || record.launchSpec.leadUpdatedAtMilliseconds == nil
                || metadataConflicts.contains(.lead) else {
            return
        }
        let now = Date()
        record.launchSpec.isLead = lead
        record.launchSpec.leadUpdatedAtMilliseconds = nextMetadataStamp(
            local: record.launchSpec.leadUpdatedAtMilliseconds,
            remote: discoveredMetadata.lead?.updatedAtMilliseconds
        )
        clearMetadataConflict(.lead)
        markUpdated(at: now)
        objectWillChange.send()
        if record.launchSpec.tmux != nil {
            requestTmuxSessionMetadataSync(includeLead: true)
        }
    }

    /// Names this worker's Lead. A token the register cannot carry is refused
    /// here, before it becomes a local value no host would accept.
    func setParentLead(_ value: String?) {
        let parentLead = Self.normalizedMetadataString(value)
        guard parentLead.map(HolyTmuxSessionMetadataCodec.isValidParentLead) ?? true else { return }
        guard record.launchSpec.parentLead != parentLead
                || record.launchSpec.parentLeadUpdatedAtMilliseconds == nil
                || metadataConflicts.contains(.parentLead) else {
            return
        }
        record.launchSpec.parentLead = parentLead
        record.launchSpec.parentLeadUpdatedAtMilliseconds = nextMetadataStamp(
            local: record.launchSpec.parentLeadUpdatedAtMilliseconds,
            remote: discoveredMetadata.parentLead?.updatedAtMilliseconds
        )
        clearMetadataConflict(.parentLead)
        markUpdated()
        objectWillChange.send()
        if record.launchSpec.tmux != nil {
            requestTmuxSessionMetadataSync(includeParentLead: true)
        }
    }

    /// Bind the exact result of this persisted creation intent before attachment.
    @discardableResult
    func completeRemoteCreation(_ identity: HolyHostLinkSessionIdentity, name: String, pendingID: UUID) -> Bool {
        guard record.launchSpec.transport.isRemote, var tmux = record.launchSpec.tmux,
              tmux.pendingCreateID == pendingID, identity.socket == (tmux.socketName ?? "default") else { return false }
        tmux.pendingCreateID = nil
        tmux.observedIdentity = identity
        tmux.sessionName = name
        tmux.createIfMissing = false
        record.launchSpec.tmux = tmux
        record.launchSpec.initialInput = nil // Delivered once by the hosted bootstrap.
        markUpdated()
        objectWillChange.send()
        return true
    }

    /// Repairs legacy identity from positive observation without retargeting an
    /// existing binding or adopting an unresolved creation by its name.
    @discardableResult
    func applyDiscoveredTmuxIdentity(_ discoveredSession: HolyDiscoveredTmuxSession) -> Bool {
        guard var tmux = record.launchSpec.tmux?.normalized, tmux.pendingCreateID == nil else { return false }

        if record.launchSpec.transport.isRemote, let expected = tmux.observedIdentity {
            guard discoveredSession.liveIdentity == expected else { return false }
            // A rename of this exact incarnation is safe; a reused name is not.
            guard tmux.sessionName != discoveredSession.sessionName else { return false }
            tmux.sessionName = discoveredSession.sessionName
            record.launchSpec.tmux = tmux
            markUpdated()
            objectWillChange.send()
            return true
        }

        let discoveredName = discoveredSession.sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !discoveredName.isEmpty else { return false }

        if let storedName = tmux.sessionName,
           storedName != discoveredName {
            return false
        }

        let trimmedDiscoveredSocket = discoveredSession.tmuxSocketName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let discoveredSocket = trimmedDiscoveredSocket?.isEmpty == false ? trimmedDiscoveredSocket : nil
        if let storedSocket = tmux.socketName,
           storedSocket != (discoveredSocket ?? "default") {
            return false
        }

        var changed = false
        if record.launchSpec.transport.isRemote, let identity = discoveredSession.liveIdentity {
            tmux.observedIdentity = identity
            tmux.createIfMissing = false
            changed = true
        }
        if tmux.sessionName == nil {
            tmux.sessionName = discoveredName
            changed = true
        }
        if tmux.socketName == nil, let discoveredSocket {
            tmux.socketName = discoveredSocket
            changed = true
        }

        guard changed else { return false }
        record.launchSpec.tmux = tmux
        markUpdated()
        objectWillChange.send()
        return true
    }

    /// How a discovery-reported working directory lands on a session.
    ///
    /// - The launch spec directory is creation state. Discovery fills it only
    ///   when it is blank (an adopted session learning where it lives) and
    ///   never overwrites a directory Holy already recorded.
    /// - Any reported directory that exists becomes observed state, which
    ///   archive snapshots carry as `lastKnownWorkingDirectory`.
    /// - A reported directory that does not exist is dropped entirely.
    ///
    /// Existence is checked with the local file system for local sessions.
    /// For remote sessions the discovery script already ran on the host: the
    /// directory is the pane's own `pane_current_path`, or a child of it that
    /// passed `-d` there, so the host's answer is the existence receipt.
    static func resolvedDiscoveredWorkingDirectory(
        recorded: String?,
        discovered: String?,
        transport: HolySessionTransportSpec,
        directoryExists: (String) -> Bool = HolySession.localDirectoryExists
    ) -> (launchSpec: String?, observed: String?) {
        guard let discovered = normalizedMetadataString(discovered) else {
            return (nil, nil)
        }
        guard transport.isRemote || directoryExists(discovered) else {
            return (nil, nil)
        }
        let launchSpec = normalizedMetadataString(recorded) == nil ? discovered : nil
        return (launchSpec, discovered)
    }

    static func localDirectoryExists(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    @discardableResult
    func applyDiscoveredLaunchMetadata(
        from launchSpec: HolySessionLaunchSpec,
        synchronizedMetadata: HolyTmuxSessionMetadataSnapshot? = nil,
        refreshGitSnapshot: Bool = true
    ) -> Bool {
        let discoveredLaunchSpec = HolyTmuxCommandBuilder.realizedLaunchSpec(launchSpec)
        var changed = false
        var synchronizedMetadataToPublish: Set<HolyTmuxSessionMetadataMerge.Field> = []
        var titleRepair: HolyTmuxSessionTitleRepair?

        if record.launchSpec.runtime == .shell || discoveredLaunchSpec.runtime == .antigravity,
           record.launchSpec.runtime != discoveredLaunchSpec.runtime,
           discoveredLaunchSpec.runtime != .shell {
            record.launchSpec.runtime = discoveredLaunchSpec.runtime
            reconcileInferredRuntime(detectedRuntime: nil)
            changed = true
        }

        let workingDirectoryResolution = Self.resolvedDiscoveredWorkingDirectory(
            recorded: record.launchSpec.workingDirectory,
            discovered: discoveredLaunchSpec.workingDirectory,
            transport: record.launchSpec.transport
        )
        if let launchSpecWorkingDirectory = workingDirectoryResolution.launchSpec {
            record.launchSpec.workingDirectory = launchSpecWorkingDirectory
            changed = true
        }
        if let observed = workingDirectoryResolution.observed,
           observedWorkingDirectory != observed {
            // A moved pane is a changed session: persist the directory and
            // let the git snapshot follow it.
            observedWorkingDirectory = observed
            changed = true
        }

        if let title = Self.normalizedMetadataString(discoveredLaunchSpec.title),
           shouldApplyDiscoveredTitle(title) {
            record.launchSpec.title = title
            record.launchSpec.titleUpdatedAtMilliseconds = nil
            changed = true
        }

        if let objective = Self.normalizedMetadataString(discoveredLaunchSpec.objective),
           Self.normalizedMetadataString(record.launchSpec.objective) == nil {
            record.launchSpec.objective = objective
            changed = true
        }

        if let command = Self.normalizedMetadataString(discoveredLaunchSpec.command),
           Self.normalizedMetadataString(record.launchSpec.command) == nil {
            record.launchSpec.command = command
            changed = true
        }

        if let synchronizedMetadata {
            var next = modelEvidence
            next.receivePaneLabel(synchronizedMetadata.modelLabel, source: synchronizedMetadata.modelSource,
                                  runtime: displayRuntime)
            if next != modelEvidence {
                modelEvidence = next
                changed = true
            }
            let synchronizedMerge = applyDiscoveredSynchronizedMetadata(synchronizedMetadata)
            changed = synchronizedMerge.changed || changed
            synchronizedMetadataToPublish = synchronizedMerge.fieldsToPublish
            titleRepair = synchronizedMerge.titleRepair
        }

        guard changed else {
            if !synchronizedMetadataToPublish.isEmpty || titleRepair != nil {
                requestTmuxSessionMetadataSync(
                    includeNote: synchronizedMetadataToPublish.contains(.note),
                    includeTodayPin: synchronizedMetadataToPublish.contains(.todayPin),
                    includeTitle: synchronizedMetadataToPublish.contains(.title),
                    includeLead: synchronizedMetadataToPublish.contains(.lead),
                    includeParentLead: synchronizedMetadataToPublish.contains(.parentLead),
                    repairingTitle: titleRepair
                )
            }
            return false
        }

        markUpdated()
        if refreshGitSnapshot {
            refreshGitSnapshotIfNeeded(force: true)
        }
        objectWillChange.send()
        if !synchronizedMetadataToPublish.isEmpty || titleRepair != nil {
            requestTmuxSessionMetadataSync(
                includeNote: synchronizedMetadataToPublish.contains(.note),
                includeTodayPin: synchronizedMetadataToPublish.contains(.todayPin),
                includeTitle: synchronizedMetadataToPublish.contains(.title),
                includeLead: synchronizedMetadataToPublish.contains(.lead),
                includeParentLead: synchronizedMetadataToPublish.contains(.parentLead),
                repairingTitle: titleRepair
            )
        }
        return true
    }

    private func applyDiscoveredSynchronizedMetadata(
        _ metadata: HolyTmuxSessionMetadataSnapshot
    ) -> (changed: Bool, fieldsToPublish: Set<HolyTmuxSessionMetadataMerge.Field>, titleRepair: HolyTmuxSessionTitleRepair?) {
        discoveredMetadata = metadata
        let resolved = HolyTmuxSessionMetadataMerge.resolve(record.launchSpec, from: metadata)
        var spec = resolved.launchSpec
        var fieldsToPublish = resolved.fieldsToPublish
        // Discovery can overtake a queued write. Replace that stale desired
        // field with the adopted host value so its retry cannot run forever.
        if tmuxSessionMetadataDelivery.desired != tmuxSessionMetadataDelivery.delivered {
            if spec.titleUpdatedAtMilliseconds != nil,
               spec.titleUpdatedAtMilliseconds != record.launchSpec.titleUpdatedAtMilliseconds
                || tmuxSessionMetadataDelivery.desired?.payload.titleRepair != nil && resolved.titleRepair == nil {
                fieldsToPublish.insert(.title)
            }
            if spec.noteUpdatedAtMilliseconds != record.launchSpec.noteUpdatedAtMilliseconds {
                fieldsToPublish.insert(.note)
            }
            if spec.todayPinUpdatedAtMilliseconds != record.launchSpec.todayPinUpdatedAtMilliseconds {
                fieldsToPublish.insert(.todayPin)
            }
            if spec.leadUpdatedAtMilliseconds != record.launchSpec.leadUpdatedAtMilliseconds {
                fieldsToPublish.insert(.lead)
            }
            if spec.parentLeadUpdatedAtMilliseconds != record.launchSpec.parentLeadUpdatedAtMilliseconds {
                fieldsToPublish.insert(.parentLead)
            }
        }
        for field in resolved.fieldsToPublish {
            switch field {
            case .title:
                break // Only explicit renames mint title stamps.
            case .note:
                if spec.noteUpdatedAtMilliseconds == nil {
                    spec.noteUpdatedAtMilliseconds = HolyTmuxSessionMetadataClock.next(after: nil)
                }
            case .todayPin:
                if spec.todayPinUpdatedAtMilliseconds == nil {
                    spec.todayPinUpdatedAtMilliseconds = HolyTmuxSessionMetadataClock.next(after: nil)
                }
            case .lead:
                if spec.leadUpdatedAtMilliseconds == nil {
                    spec.leadUpdatedAtMilliseconds = HolyTmuxSessionMetadataClock.next(after: nil)
                }
            case .parentLead:
                if spec.parentLeadUpdatedAtMilliseconds == nil {
                    spec.parentLeadUpdatedAtMilliseconds = HolyTmuxSessionMetadataClock.next(after: nil)
                }
            }
        }
        let changed = record.launchSpec != spec || metadataConflicts != resolved.conflicts
        if record.launchSpec != spec { record.launchSpec = spec }
        metadataConflicts = resolved.conflicts
        refreshMetadataConflictMessage()
        return (changed, fieldsToPublish, resolved.titleRepair)
    }

    private func nextMetadataStamp(local: Int64?, remote: Int64?) -> Int64 {
        HolyTmuxSessionMetadataClock.next(after: [local, remote].compactMap { $0 }.max())
    }

    private func clearMetadataConflict(_ field: HolyTmuxSessionMetadataMerge.Field) {
        metadataConflicts.remove(field)
        refreshMetadataConflictMessage()
    }

    private func refreshMetadataConflictMessage() {
        let fields = metadataConflicts.map(\.rawValue).sorted().joined(separator: ", ")
        metadataSyncIssue = fields.isEmpty ? nil
            : "Conflicting \(fields) edits. Local values kept. Edit these fields to resolve."
    }

    func setRosterOrder(_ order: Int) {
        guard record.launchSpec.rosterOrder != order else { return }
        record.launchSpec.rosterOrder = order
    }

    private func shouldApplyDiscoveredTitle(_ discoveredTitle: String) -> Bool {
        guard !HolyTmuxSessionTitle.isUserAuthored(in: record.launchSpec) else { return false }
        guard Self.normalizedMetadataString(record.launchSpec.title) != discoveredTitle else {
            return false
        }

        // Never adopt a live agent status line (e.g. "✱ Verify auto-commit") as
        // the persistent session title.
        if Self.isLiveAgentStatusTitle(discoveredTitle) {
            return false
        }

        if Self.isGenericLocalTitle(discoveredTitle, transport: record.launchSpec.transport) {
            return false
        }

        if HolyMannaWorkerWorktrees.coordinates(workingDirectory ?? "") != nil,
           HolyTmuxSessionTitle.isMannaWorkerPlaceholder(record.launchSpec.title) {
            return true
        }

        if HolyTmuxSessionTitle.isGenerated(record.launchSpec.title) ||
            Self.isGenericLocalTitle(record.launchSpec.title, transport: record.launchSpec.transport) {
            return true
        }

        guard let tmux = record.launchSpec.tmux?.normalized,
              tmux.createIfMissing == false else {
            return false
        }

        let currentTitle = record.launchSpec.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if currentTitle == tmux.sessionName {
            return true
        }

        return currentTitle.contains("/")
    }

    func archiveSnapshot(at archivedAt: Date = .init()) -> HolyArchivedSession {
        HolyArchivedSession(
            sourceSessionID: id,
            record: record,
            phase: phase,
            preview: preview,
            signals: signals,
            commandTelemetry: commandTelemetry,
            budgetTelemetry: budgetTelemetry,
            runtimeTelemetry: runtimeTelemetry,
            gitSnapshot: gitSnapshot,
            lastKnownWorkingDirectory: observedWorkingDirectory ?? workingDirectory,
            lastActivityAt: activityAt,
            archivedAt: archivedAt
        )
    }

    func refreshDerivedState(forceGitRefresh: Bool = false) {
        requestArchivedModelSeedIfNeeded()
        if paneAttachmentQueued {
            preview = "Waiting for a remote terminal connection."
            return
        }
        if reportsPaneLaunchExit, surfaceView.processProvablyExited {
            reportsPaneLaunchExit = false
            let viewer = viewerID
            let pool = panePool
            Task { await pool.launches.complete(viewer) }
        }
        guard !awaitsRemoteObservation else {
            preview = "Waiting to verify the remote session. Open Attach to check again."
            return
        }
        guard !isRemoteViewerHibernated else {
            lastDerivedStateRefreshAt = Date()
            return
        }
        let now = Date()
        lastDerivedStateRefreshAt = now
        let previousPreview = preview
        let previousPhase = phase
        let previousInferredRuntime = inferredRuntime
        // Derived agent state follows the live terminal screen. The user's
        // scrollback viewport is presentation state and must not create fake
        // activity, roster invalidations, or persistence while they browse it.
        let activeContents = surfaceView.cachedActiveContents.get()
        let nextPreview = Self.previewText(from: activeContents)
        let detectedRuntime = Self.inferredRuntime(
            launchRuntime: runtime,
            surfaceTitle: surfaceView.title,
            preview: nextPreview,
            command: record.launchSpec.command,
            initialInput: record.launchSpec.initialInput,
            metadataValues: [record.launchSpec.resolvedTitle, record.launchSpec.tmux?.sessionName,
                             record.launchSpec.tmux?.socketName, record.launchSpec.objective]
        )
        reconcileInferredRuntime(detectedRuntime: detectedRuntime)

        let effectiveRuntime = displayRuntime
        var modelSelectionChanged = refreshLiveModelSelection(from: activeContents, isVisible: isPresentedInWorkspace, at: now)
        if effectiveRuntime == .codex || effectiveRuntime == .antigravity || nativeModelRuntime == effectiveRuntime {
            // Hooks and idle chrome are observations, not leases. An empty or
            // hidden pane must retain its last model until fresh evidence.
        } else if effectiveRuntime == .claude {
            // Claude's explicit status-line integration writes its structured
            // model JSON directly to the tmux pane. Never re-read terminal
            // text here: ordinary shell output could impersonate that row.
            // Clear stale app-owned state once, then yield this pane to the
            // Claude helper. Delivery deduplication prevents repeated clears.
            if effectiveRuntime == .claude { requestTmuxModelLabel(nil) }
        } else {
            let nextModelSelection = HolySessionModelSelectionParser.selection(
                from: activeContents,
                expectedRuntime: effectiveRuntime
            )
            if let nextModelSelection,
               nextModelSelection == modelSelection {
                lastModelEvidenceAt = now
                // Poll delivery even when the model itself is stable.
                // Successful writes deduplicate in the delivery state; failed
                // writes become eligible again after its bounded backoff.
                requestTmuxModelLabel(nextModelSelection.statusLabel)
            } else if let nextModelSelection {
                lastModelEvidenceAt = now
                var next = modelEvidence
                next.receiveFooter(nextModelSelection, at: now)
                modelEvidence = next
                requestTmuxModelLabel(nextModelSelection.statusLabel)
                modelSelectionChanged = true
            } else {
                let graceInterval = max(
                    Self.minimumModelEvidenceGraceInterval,
                    derivedStateRefreshInterval * 2.5
                )
                if modelSelection != nil,
                   let lastModelEvidenceAt,
                   now.timeIntervalSince(lastModelEvidenceAt) >= graceInterval {
                    modelSelection = nil
                    self.lastModelEvidenceAt = nil
                    modelSelectionChanged = true
                }

                if modelSelection == nil {
                    requestTmuxModelLabel(effectiveRuntime == .shell ? nil : "Model unknown")
                }
            }
        }

        let detectionText = Self.detectionText(from: activeContents)
        let previewChangedRecently = updateVisibleActivity(for: detectionText, surfaceTitle: surfaceView.title)
        var nextSignals = Self.detectSignals(
            runtime: effectiveRuntime,
            surfaceView: surfaceView,
            preview: detectionText,
            previewChangedRecently: previewChangedRecently
        )
        let previewStability = updatePreviewStability(for: nextPreview)
        let nextBudgetTelemetry = HolySessionBudgetParser.updatedTelemetry(
            from: nextPreview,
            current: budgetTelemetry
        )
        let effectiveBudgetTelemetry = nextBudgetTelemetry ?? budgetTelemetry
        if let budgetSignal = Self.budgetSignal(for: budget, telemetry: effectiveBudgetTelemetry) {
            nextSignals.insert(budgetSignal, at: 0)
        }
        let nextPhase = Self.classifyPhase(
            surfaceView: surfaceView,
            signals: nextSignals,
            stability: previewStability
        )
        let nextRuntimeTelemetry = HolySessionRuntimeTelemetryParser.telemetry(
            from: .init(
                runtime: effectiveRuntime,
                surfaceView: surfaceView,
                preview: nextPreview,
                signals: nextSignals,
                phase: nextPhase,
                stability: previewStability
            ),
            current: runtimeTelemetry
        )
        let nextBackgroundShellCount = Self.backgroundShellCount(
            fromActiveContents: activeContents,
            runtime: effectiveRuntime
        )
        if backgroundShellCount != nextBackgroundShellCount {
            backgroundShellCount = nextBackgroundShellCount
        }
        let budgetTelemetryChanged = nextBudgetTelemetry.map { $0 != budgetTelemetry } ?? false
        let runtimeTelemetryChanged = nextRuntimeTelemetry.map { $0 != runtimeTelemetry } ?? false

        if preview != nextPreview {
            preview = nextPreview
        }
        if signals != nextSignals {
            signals = nextSignals
        }
        if phase != nextPhase {
            phase = nextPhase
            notifyIfRemotePaneDied(previousPhase: previousPhase, nextPhase: nextPhase)
        }
        if let nextBudgetTelemetry,
           budgetTelemetry != nextBudgetTelemetry {
            budgetTelemetry = nextBudgetTelemetry
        }
        if let nextRuntimeTelemetry,
           runtimeTelemetry != nextRuntimeTelemetry {
            runtimeTelemetry = nextRuntimeTelemetry
        }

        let activeProgressReport = Self.activeProgressReport(from: surfaceView.progressReport)
        let shouldRefreshProgressActivity = activeProgressReport != nil
            && Date().timeIntervalSince(activityAt) >= Self.activeProgressActivityRefreshInterval

        if previousPreview != nextPreview
            || previousPhase != nextPhase
            || previousInferredRuntime != inferredRuntime
            || modelSelectionChanged
            || budgetTelemetryChanged
            || runtimeTelemetryChanged
            || shouldRefreshProgressActivity {
            markUpdated()
        }

        refreshGitSnapshotIfNeeded(force: forceGitRefresh)
    }

    @discardableResult
    func refreshLiveModelSelection(from contents: String, isVisible: Bool, at now: Date = .now) -> Bool {
        guard isVisible, agentStateEnvelope?.lifecycle != .working, nativeHarnessMetadata?.ended != true,
              displayRuntime == .codex || displayRuntime == .antigravity,
              let footer = HolySessionModelSelectionParser.selection(from: contents, expectedRuntime: displayRuntime) else { return false }
        var next = modelEvidence
        next.receiveFooter(footer, at: now)
        guard next != modelEvidence else { return false }
        let changed = next.selection != modelSelection
        modelEvidence = next
        // App-owned Codex labels can be synchronized. Gemini's register is
        // producer-owned; preserve the newer local observation until that
        // producer reports a changed value, never write over its ownership.
        if displayRuntime == .codex { requestTmuxModelLabel(footer.statusLabel) }
        return changed
    }

    func requestArchivedModelSeedIfNeeded() {
        guard record.launchSpec.transport == .local, nativeModelRuntime == nil,
              !modelEvidence.hasLiveSource, let identity = harnessSessionID,
              [.claude, .codex, .antigravity].contains(displayRuntime), archivedModelSeedIdentity == nil else { return }
        archivedModelSeedIdentity = identity
        let runtime = displayRuntime
        let home = environment.modelSeedHomeDirectory
        Task { [weak self] in
            let seed = await Task.detached(priority: .utility) {
                HolyArchivedModelSeed.read(runtime: runtime, conversationID: identity, home: home)
            }.value
            guard let self, self.harnessSessionID == identity, self.displayRuntime == runtime,
                  self.nativeModelRuntime == nil, let seed else { return }
            self.applyArchivedModelSeed(seed)
        }
    }

    func applyArchivedModelSeed(_ seed: HolySessionModelSelection) {
        guard nativeModelRuntime == nil, seed.runtime == displayRuntime else { return }
        var next = modelEvidence
        next.receiveSeed(seed)
        if next != modelEvidence { modelEvidence = next }
    }

    private func requestTmuxModelLabel(_ label: String?) {
        guard !awaitsRemoteObservation else { return }
        let trimmedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedLabel = trimmedLabel?.isEmpty == false ? trimmedLabel : nil
        // Fail closed before entering the retry loop. Incomplete stored tmux
        // identity must never be realized or aimed at the default server.
        guard HolyTmuxModelLabelUpdateCommand.command(
            for: record.launchSpec,
            label: normalizedLabel
        ) != nil else {
            return
        }

        tmuxModelLabelDelivery.request(normalizedLabel)
        startTmuxModelLabelSyncIfNeeded()
    }

    private func reconcileInferredRuntime(detectedRuntime: HolySessionRuntime?) {
        let nextRuntime = Self.reconciledInferredRuntime(
            launchRuntime: runtime,
            currentInferredRuntime: inferredRuntime,
            detectedRuntime: detectedRuntime
        )
        if inferredRuntime != nextRuntime {
            inferredRuntime = nextRuntime
        }
    }

    private static func resolvedDisplayRuntime(
        launchRuntime: HolySessionRuntime,
        inferredRuntime: HolySessionRuntime?
    ) -> HolySessionRuntime {
        guard launchRuntime == .shell else { return launchRuntime }
        return inferredRuntime ?? launchRuntime
    }

    private static func reconciledInferredRuntime(
        launchRuntime: HolySessionRuntime,
        currentInferredRuntime: HolySessionRuntime?,
        detectedRuntime: HolySessionRuntime?
    ) -> HolySessionRuntime? {
        guard launchRuntime == .shell else { return nil }
        return detectedRuntime ?? currentInferredRuntime
    }

    private func startTmuxModelLabelSyncIfNeeded() {
        guard tmuxModelLabelSyncTask == nil,
              let attempt = tmuxModelLabelDelivery.beginAttempt() else { return }
        guard let command = HolyTmuxModelLabelUpdateCommand.command(
            for: record.launchSpec,
            label: attempt.label
        ) else {
            tmuxModelLabelDelivery.complete(attempt, succeeded: false)
            return
        }

        let deliver = environment.deliverModelLabel
        let work = Task {
            do { return try await deliver(command) } catch { return false }
        }
        tmuxModelLabelSyncTask = Task { [weak self] in
            let succeeded = await work.value
            guard let self else { return }
            self.tmuxModelLabelSyncTask = nil
            self.tmuxModelLabelDelivery.complete(attempt, succeeded: succeeded)
            self.startTmuxModelLabelSyncIfNeeded()
        }
    }

    private func requestTmuxSessionMetadataSync(
        includeNote: Bool = false,
        includeTodayPin: Bool = false,
        includeTitle: Bool = false,
        includeLead: Bool = false,
        includeParentLead: Bool = false,
        repairingTitle: HolyTmuxSessionTitleRepair? = nil
    ) {
        guard !awaitsRemoteObservation else { return }
        // Invalid or over-cap notes produce no note payload, and incomplete
        // identity produces no command. Both fail closed without redirecting
        // user metadata to an inferred/default tmux server.
        guard let payload = HolyTmuxSessionMetadataPayload(
                  launchSpec: record.launchSpec,
                  includeNote: includeNote,
                  includeTodayPin: includeTodayPin,
                  includeTitle: includeTitle,
                  includeLead: includeLead,
                  includeParentLead: includeParentLead,
                  repairingTitle: repairingTitle
              ),
              HolyTmuxSessionMetadataUpdateCommand.command(
                  for: record.launchSpec,
                  payload: payload
              ) != nil else {
            metadataSyncIssue = "Metadata could not be sent. Local edits are saved; check the session identity and field size."
            return
        }

        tmuxSessionMetadataDelivery.request(payload)
        startTmuxSessionMetadataSyncIfNeeded()
    }

    /// Publishes human acknowledgement through the same exact-identity,
    /// bounded-retry rail used by notes and Today pins. The workspace owns the
    /// focus gate; this method only delivers its already validated state to the
    /// tmux server that owns this session.
    func publishTmuxSeenState(_ seenState: HolyAgentSeenState) {
        let payload = HolyTmuxSessionMetadataPayload(seenState: seenState)
        guard HolyTmuxSessionMetadataUpdateCommand.command(
            for: record.launchSpec,
            payload: payload
        ) != nil else {
            return
        }

        tmuxSessionMetadataDelivery.request(payload)
        startTmuxSessionMetadataSyncIfNeeded()
    }

    private func startTmuxSessionMetadataSyncIfNeeded() {
        guard tmuxSessionMetadataSyncTask == nil else { return }
        guard let attempt = tmuxSessionMetadataDelivery.beginAttempt() else {
            scheduleTmuxSessionMetadataRetryIfNeeded()
            return
        }
        guard let command = HolyTmuxSessionMetadataUpdateCommand.command(
            for: record.launchSpec,
            payload: attempt.payload
        ) else {
            tmuxSessionMetadataDelivery.complete(attempt, succeeded: false)
            scheduleTmuxSessionMetadataRetryIfNeeded()
            return
        }

        tmuxSessionMetadataRetryTask?.cancel()
        tmuxSessionMetadataRetryTask = nil
        let deliver = environment.deliverSessionMetadata
        let work = Task { () -> (Bool, String?) in
            do { return (try await deliver(command), nil) } catch { return (false, error.localizedDescription) }
        }
        tmuxSessionMetadataSyncTask = Task { [weak self] in
            let (succeeded, failure) = await work.value
            guard let self else { return }
            self.tmuxSessionMetadataSyncTask = nil
            self.tmuxSessionMetadataDelivery.complete(attempt, succeeded: succeeded)
            if succeeded {
                self.refreshMetadataConflictMessage()
                self.startTmuxSessionMetadataSyncIfNeeded()
            } else {
                self.metadataSyncIssue = "Metadata sync: \(failure ?? "refused or unavailable"). Local edits are saved. Open Attach to inspect the host values."
                self.scheduleTmuxSessionMetadataRetryIfNeeded()
            }
        }
    }

    private func scheduleTmuxSessionMetadataRetryIfNeeded() {
        guard tmuxSessionMetadataRetryTask == nil,
              let delay = tmuxSessionMetadataDelivery.retryDelay() else {
            return
        }
        tmuxSessionMetadataRetryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.tmuxSessionMetadataRetryTask = nil
            self.startTmuxSessionMetadataSyncIfNeeded()
        }
    }

    private func notifyIfRemotePaneDied(previousPhase: HolySessionPhase, nextPhase: HolySessionPhase) {
        guard nextPhase == .completed || nextPhase == .failed,
              previousPhase != .completed, previousPhase != .failed,
              record.launchSpec.transport.isRemote,
              record.launchSpec.tmux?.sessionName?.isEmpty == false else {
            return
        }

        NotificationCenter.default.post(
            name: .holyRemoteSessionPaneDied,
            object: nil,
            userInfo: ["sessionID": id]
        )
    }

    func setPresentedInWorkspace(_ isPresented: Bool) {
        guard isPresentedInWorkspace != isPresented else { return }

        isPresentedInWorkspace = isPresented
        lastRemoteViewerActiveAt = .now
        if isPresented {
            if isRemoteViewerHibernated {
                wakeHibernatedRemoteViewer(userAction: true, foreground: true)
            } else if paneAttachmentQueued {
                panePool.setForegroundLane(true, for: viewerID)
            }
        }
        setSurfaceOcclusionVisible(isPresented)
        if isPresented {
            let needsGitRefresh = gitSnapshot == nil || Date().timeIntervalSince(lastGitRefreshAt) >= 4
            refreshDerivedStateIfNeeded(force: true, forceGitRefresh: needsGitRefresh)
        }
    }

    private func bind() {
        // Compare semantic titles before scheduling main-queue work. Frames
        // never reach session observers, activity detection, or persistence.
        // A semantic change arrives on the next main-queue turn after the
        // surface publishes it (its existing 75 ms coalescer is upstream).
        // There is no session debounce that continuous output can postpone.
        surfaceView.$title
            .map { Self.normalizedTerminalTitle($0) }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.objectWillChange.send()
                self.refreshDerivedStateIfNeeded(force: true)
            }
            .store(in: &cancellables)

        // Published delivers in willSet. Read the effective cwd only after
        // assignment; otherwise a lone directory change refreshes the old
        // path and waits for the background polling cadence to catch up.
        surfaceView.$pwd
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshDerivedStateIfNeeded(force: true)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .ghosttyCommandDidFinish, object: surfaceView)
            .sink { [weak self] notification in
                self?.recordCommandFinished(from: notification)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .holyAgentStateEnvelopeDidArrive, object: surfaceView)
            .compactMap { notification in
                notification.userInfo?[Notification.Name.HolyAgentStateWireValueKey] as? String
            }
            .compactMap { wireValue in
                try? HolyAgentStateEnvelope(wireValue: wireValue)
            }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] envelope in
                self?.applyAgentStateEnvelope(envelope)
            }
            .store(in: &cancellables)

        // Derived-state polling is driven by HolySessionRefreshCoordinator, a single
        // shared cadence owned by the workspace store. Per-session Timers were removed
        // because N RunLoop timers each woke the main actor every 1.25s, which stalled
        // the main thread with large session rosters.
    }

    /// Ingests either the immediate OSC delivery or a durable tmux discovery
    /// read. Duplicate and out-of-order observations are ignored, so polling a
    /// pane option cannot recreate notifications or extend a stale spinner.
    @discardableResult
    func applyAgentStateEnvelope(
        _ envelope: HolyAgentStateEnvelope,
        observedAt: Date = .now
    ) -> Bool {
        // One acceptance law for both delivery paths: replays and
        // out-of-order deliveries are dropped, and a renewal waits at most
        // one tick of the lease clock.
        guard HolyAgentStateIngestion.replaces(
            envelope, held: agentStateEnvelope, heldSince: agentStateObservedAt, at: observedAt
        ) else {
            return false
        }

        agentStateEnvelope = envelope
        agentStateObservedAt = observedAt
        activityAt = max(activityAt, observedAt)
        record.captureHarnessSessionIdentity(from: envelope)
        reconcileInferredRuntime(detectedRuntime: record.harnessRuntime(for: envelope))
        markUpdated()
        return true
    }

    /// Independent identity may be discovered after lifecycle has advanced.
    @discardableResult
    func captureHarnessSessionIdentity(from envelope: HolyAgentStateEnvelope) -> Bool {
        guard record.captureHarnessSessionIdentity(from: envelope) else { return false }
        reconcileInferredRuntime(detectedRuntime: record.harnessRuntime(for: envelope))
        markUpdated()
        return true
    }

    /// Preserve exact identity through the existing record, while exposing the
    /// current process-incarnation evidence to the separate Restore consumer.
    @discardableResult
    func applyNativeHarnessMetadata(_ metadata: HolyHarnessMetadata?) -> Bool {
        guard let metadata else {
            nativeHarnessMetadata = nil
            guard modelSelection?.source == .nativeHook else { return false }
            modelSelection = nil
            // Once native reporting owns this runtime's label, a missing or
            // ambiguous snapshot is unknown. An old footer cannot replace it.
            markUpdated()
            return true
        }
        guard let identity = metadata.identityEnvelope,
              let nativeRuntime = record.harnessRuntime(for: identity) else { return false }
        if let held = nativeHarnessMetadata, held.owner == metadata.owner,
           held.observedAtMilliseconds > metadata.observedAtMilliseconds || held == metadata { return false }
        nativeHarnessMetadata = metadata
        // Native identity is stronger than a display inference and can arrive
        // before the first process poll. Validate before mutating either one.
        var changed = record.captureHarnessSessionIdentity(from: identity)
        reconcileInferredRuntime(detectedRuntime: nativeRuntime)
        nativeModelRuntime = nativeRuntime
        let evidence = HolyRestoreIdentityEvidence(metadata: metadata, spec: record.launchSpec)
        if record.launchSpec.recoveryIdentity != evidence {
            record.launchSpec.recoveryIdentity = evidence
            changed = true
        }
        if let directory = metadata.workingDirectory, directory != observedWorkingDirectory {
            observedWorkingDirectory = directory
            changed = true
        }
        let selection = metadata.model.flatMap {
            HolySessionModelSelectionParser.nativeSelection(runtime: nativeRuntime, model: $0, effort: metadata.effort)
        }
        if selection != modelSelection {
            modelSelection = selection
            changed = true
        }
        if changed { markUpdated() }
        return changed
    }

    /// Minimum interval before this session is eligible for another derived-state poll,
    /// based on whether it is currently presented in the workspace.
    var derivedStateRefreshInterval: TimeInterval {
        isPresentedInWorkspace
            ? Self.visibleDerivedStateRefreshInterval
            : Self.backgroundDerivedStateRefreshInterval
    }

    /// Whether enough time has elapsed since the last derived-state poll for this session
    /// to be refreshed again. Cheap to evaluate; used by the shared coordinator to scan.
    func isDueForDerivedStateRefresh(at now: Date = .init()) -> Bool {
        now.timeIntervalSince(lastDerivedStateRefreshAt) >= derivedStateRefreshInterval
    }

    func refreshDerivedStateIfNeeded(force: Bool = false, forceGitRefresh: Bool = false) {
        if !force {
            guard isDueForDerivedStateRefresh() else {
                return
            }
        }

        refreshDerivedState(forceGitRefresh: forceGitRefresh)
    }

    private func setSurfaceOcclusionVisible(_ visible: Bool) {
        guard surfaceOcclusionVisible != visible,
              let surface = surfaceView.surface else {
            return
        }

        ghostty_surface_set_occlusion(surface, visible)
        surfaceOcclusionVisible = visible
    }

    private func recordCommandFinished(from notification: Notification) {
        guard let duration = notification.userInfo?[Notification.Name.CommandDurationKey] as? UInt64 else {
            return
        }

        let exitCodeRaw = notification.userInfo?[Notification.Name.CommandExitCodeKey] as? Int
        let exitCode = exitCodeRaw.flatMap { $0 >= 0 ? $0 : nil }

        commandTelemetry.recordCompletion(
            exitCode: exitCode,
            durationNanoseconds: duration,
            completedAt: .now
        )
        markUpdated()
        objectWillChange.send()
    }

    private func refreshGitSnapshotIfNeeded(force: Bool = false) {
        guard !isRemoteViewerHibernated else { return }
        let currentDirectory = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines)
        let directoryChanged = currentDirectory != lastGitRefreshDirectory

        if directoryChanged {
            lastGitRefreshDirectory = currentDirectory
            markUpdated()
        }

        let gitRefreshInterval = isPresentedInWorkspace
            ? Self.visibleGitRefreshInterval
            : Self.backgroundGitRefreshInterval

        guard force
            || directoryChanged
            || Date().timeIntervalSince(lastGitRefreshAt) >= gitRefreshInterval else {
            return
        }

        lastGitRefreshAt = .init()
        let transport = record.launchSpec.transport
        gitRefreshTask?.cancel()
        gitRefreshTask = Task { [weak self, currentDirectory, transport] in
            let snapshot = await HolyGitClient.shared.snapshot(for: currentDirectory, transport: transport)
            guard !Task.isCancelled else { return }
            self?.applyGitSnapshot(snapshot)
        }
    }

    private func applyGitSnapshot(_ snapshot: HolyGitSnapshot?) {
        if gitSnapshot != snapshot {
            gitSnapshot = snapshot
            markUpdated()
        }
    }

    private func markUpdated(at date: Date = .init()) {
        activityAt = date
        record.updatedAt = date
    }

    private func updateVisibleActivity(for preview: String, surfaceTitle: String) -> Bool {
        let signature = Self.normalizedVisibleActivitySignature(from: preview, surfaceTitle: surfaceTitle)
        let now = Date()

        guard visibleActivitySignature != nil else {
            visibleActivitySignature = signature
            return false
        }

        if visibleActivitySignature != signature {
            visibleActivitySignature = signature
            visibleActivityChangedAt = now
            return true
        }

        return now.timeIntervalSince(visibleActivityChangedAt) <= Self.agentScreenActivityFreshnessInterval
    }

    private func updatePreviewStability(for preview: String) -> HolySessionPreviewStability {
        let evidence = Self.lastMeaningfulLine(from: preview) ?? preview
        let signature = Self.normalizedEvidenceSignature(from: evidence)

        guard let signature else {
            previewEvidenceSignature = nil
            previewEvidenceFirstObservedAt = .now
            repeatedPreviewEvidenceCount = 0
            return .init(repeatedEvidenceCount: 0, stagnantDuration: 0)
        }

        if previewEvidenceSignature == signature {
            repeatedPreviewEvidenceCount += 1
        } else {
            previewEvidenceSignature = signature
            previewEvidenceFirstObservedAt = .now
            repeatedPreviewEvidenceCount = 1
        }

        return .init(
            repeatedEvidenceCount: repeatedPreviewEvidenceCount,
            stagnantDuration: Date().timeIntervalSince(previewEvidenceFirstObservedAt)
        )
    }

    private func utilization(used: Int?, limit: Int?) -> Double? {
        guard let used, let limit, limit > 0 else { return nil }
        return Double(used) / Double(limit)
    }

    private func utilization(used: Double?, limit: Double?) -> Double? {
        guard let used, let limit, limit > 0 else { return nil }
        return used / limit
    }

    private static func utilization(used: Int?, limit: Int?) -> Double? {
        guard let used, let limit, limit > 0 else { return nil }
        return Double(used) / Double(limit)
    }

    private static func utilization(used: Double?, limit: Double?) -> Double? {
        guard let used, let limit, limit > 0 else { return nil }
        return used / limit
    }

    private static func previewText(from content: String) -> String {
        let trimmed = content
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .suffix(8)
            .joined(separator: "\n")
        return trimmed.isEmpty ? "Interactive shell ready." : trimmed
    }

    // The footer's shell segment renders as "· 1 shell ·" between chrome
    // segments; the mid-turn epitaph renders "· 1 shell still running" and
    // freezes into scrollback when the turn ends. The lookahead demands a
    // following separator or end-of-line, so only the retractable footer
    // segment ever counts.
    private static let backgroundShellCensusPattern = try? NSRegularExpression(
        pattern: #"·\s*([0-9]{1,2})\s+shells?(?=\s*·|\s*$)"#
    )

    // Codex and Claude use different live footer labels for background work. Match each
    // runtime at its own footer boundaries instead of treating arbitrary transcript text as
    // activity.
    private static let codexBackgroundTerminalCensusPattern = try? NSRegularExpression(
        pattern: #"·\s*([0-9]{1,2})\s+background terminals?\s+running(?=\s*·|\s*$)"#
    )

    // Codex's census line carries live-only chrome on the same row ("esc to
    // interrupt" while waiting, "/ps to view" always); the past-tense
    // transcript form ("Waited for background terminal · EPHEM_PATH=…")
    // carries neither. Requiring one makes the wider window safe.
    private static let codexLiveChromeMarkerPattern = try? NSRegularExpression(
        pattern: #"esc to interrupt|/ps to view"#
    )

    /// Census of live background shells (Claude) or background terminals
    /// (Codex) from the input-box footer. Only the trailing live-chrome rows
    /// qualify — the footer is chrome the harness retracts when the work
    /// finishes, while transcript text above the input box is history and
    /// must never arm the roster glyph. The window is per-runtime: Claude's
    /// census rides the last footer row (3 covers input + status), while
    /// Codex's sits above a command continuation, the input box, and the
    /// status line (captured live 2026-08-10: 4th from the bottom, more when
    /// the composer grows — 8 gives headroom, the same-line marker keeps it
    /// honest). Runtimes whose footer vocabulary is unsighted (opencode,
    /// shell) always census zero.
    private static func backgroundShellCount(
        fromActiveContents contents: String,
        runtime: HolySessionRuntime
    ) -> Int {
        let pattern: NSRegularExpression?
        let window: Int
        let requiredMarker: NSRegularExpression?
        switch runtime {
        case .claude:
            pattern = backgroundShellCensusPattern
            window = 3
            requiredMarker = nil
        case .codex:
            pattern = codexBackgroundTerminalCensusPattern
            window = 8
            requiredMarker = codexLiveChromeMarkerPattern
        case .opencode, .antigravity, .shoggoth, .droid, .cursor, .amp, .shell:
            pattern = nil
            window = 0
            requiredMarker = nil
        }
        guard let pattern else { return 0 }
        let liveChromeLines = contents
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .suffix(window)
        for line in liveChromeLines.reversed() {
            let range = NSRange(line.startIndex..., in: line)
            if let requiredMarker,
               requiredMarker.firstMatch(in: line, range: range) == nil {
                continue
            }
            guard let match = pattern.firstMatch(in: line, range: range),
                  let countRange = Range(match.range(at: 1), in: line),
                  let count = Int(line[countRange]) else { continue }
            return count
        }
        return 0
    }

    // Detection needs a deeper window than the 8-line display preview:
    // Claude Code renders its live spinner ABOVE tool output and todo
    // checklists, so an 8-line tail loses the only line proving the agent
    // is working the moment a checklist grows.
    private static func detectionText(from content: String) -> String {
        content
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .suffix(40)
            .joined(separator: "\n")
    }

    private static func classifyPhase(
        surfaceView: Ghostty.SurfaceView,
        signals: [HolySessionSignal],
        stability: HolySessionPreviewStability
    ) -> HolySessionPhase {
        if surfaceView.processExited {
            if signals.contains(where: { $0.kind == .failure }) {
                return .failed
            }
            return .completed
        }

        if activeProgressReport(from: surfaceView.progressReport) != nil {
            return .working
        }

        if signals.contains(where: { $0.kind == .progress }) {
            return .working
        }

        if signals.contains(where: { $0.kind == .failure }) {
            return .failed
        }

        if signals.contains(where: { $0.kind == .approval }) {
            return .waitingInput
        }

        if signals.contains(where: {
            switch $0.kind {
            case .reading, .editing, .command:
                return true
            default:
                return false
            }
        }) {
            if stability.repeatedEvidenceCount <= 2 || stability.stagnantDuration < 8 {
                return .working
            }
        }

        if signals.contains(where: { $0.kind == .completion }) {
            return .completed
        }

        return .active
    }

    private static func detectSignals(
        runtime: HolySessionRuntime,
        surfaceView: Ghostty.SurfaceView,
        preview: String,
        previewChangedRecently: Bool = false
    ) -> [HolySessionSignal] {
        let adapter = HolySessionAdapterRegistry.adapter(for: runtime)
        let evidence = lastMeaningfulLine(from: preview) ?? preview
        // Prompt lines carry the user's draft text; a draft containing
        // "confirm" or "failed" is not the agent asking or reporting anything.
        let activePreview = recentMeaningfulLines(from: preview, maxCount: 3)
            .filter { !isAgentPromptLine($0) }
            .joined(separator: "\n")
        let lowerActivePreview = activePreview.lowercased()
        let evidenceLooksReady = isReadyLine(evidence)
        // Deep enough that a spinner sitting above a todo checklist plus the
        // prompt and footer chrome still lands inside the busy scans.
        let meaningfulLines = recentMeaningfulLines(from: preview, maxCount: agentDetectionScanDepth)
        let swarmEvidence = agentSwarmEvidence(
            runtime: runtime,
            lines: meaningfulLines,
            previewChangedRecently: previewChangedRecently
        )
        let liveAgentWorkingEvidence = agentWorkingEvidence(
            runtime: runtime,
            surfaceTitle: surfaceView.title,
            lines: meaningfulLines,
            previewChangedRecently: previewChangedRecently
        )
        let activeProgressReport = activeProgressReport(from: surfaceView.progressReport)
        let hasFreshTerminalActivity = liveAgentWorkingEvidence != nil
            || swarmEvidence != nil
            || activeProgressReport != nil
        var results: [HolySessionSignal] = []

        func append(_ signal: HolySessionSignal) {
            guard !signal.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            guard !results.contains(where: { $0.kind == signal.kind && $0.headline == signal.headline }) else { return }
            results.append(signal)
        }

        if activeProgressReport != nil {
            append(.init(
                kind: .progress,
                headline: progressHeadline(for: activeProgressReport),
                detail: evidence
            ))
        }

        if let swarmEvidence {
            append(.init(
                kind: .progress,
                headline: "\(runtime.displayName) is coordinating a swarm",
                detail: swarmEvidence
            ))
        }

        if let liveAgentWorkingEvidence {
            append(.init(
                kind: .progress,
                headline: "\(runtime.displayName) is working",
                detail: liveAgentWorkingEvidence
            ))
        } else if let planningQuestionEvidence = agentPlanningQuestionEvidence(runtime: runtime, lines: meaningfulLines) {
            append(.init(
                kind: .approval,
                headline: "\(runtime.displayName) has planning questions",
                detail: planningQuestionEvidence
            ))
        } else if let waitingEvidence = agentWaitingEvidence(runtime: runtime, lines: meaningfulLines) {
            append(.init(
                kind: .approval,
                headline: "\(runtime.displayName) is waiting on you",
                detail: waitingEvidence
            ))
        }

        let approvalMarkers = [
            "waiting for input",
            "waiting on your input",
            "needs approval",
            "awaiting approval",
            "press enter",
            "continue?",
            "approve",
            "approval",
            "allow",
            "confirm",
            "[y/n]",
            "(y/n)",
        ] + adapter.approvalMarkers
        if liveAgentWorkingEvidence == nil, approvalMarkers.contains(where: lowerActivePreview.contains) {
            append(.init(
                kind: .approval,
                headline: "\(adapter.runtime.displayName) needs approval or confirmation",
                detail: evidence
            ))
        }

        let failureHeadlines: [(String, String)] = [
            ("build failed", "Build failed"),
            ("test failed", "Tests failed"),
            ("tests failed", "Tests failed"),
            ("failing test", "Tests failed"),
            ("traceback", "Runtime exception reported"),
            ("exception", "Runtime exception reported"),
            ("fatal:", "Fatal error reported"),
            ("error:", "Command reported an error"),
            ("failed with exit code", "Command exited with failure"),
            ("ssh: could not resolve hostname", "SSH host resolution failed"),
            ("host key verification failed", "SSH host verification failed"),
            ("permission denied (publickey", "SSH authentication failed"),
            ("connection timed out", "SSH connection timed out"),
            ("connection refused", "SSH connection refused"),
            ("no server running", "Tmux server not running"),
            ("can't find session", "Tmux session not found"),
            ("no sessions", "Tmux has no sessions"),
        ] + adapter.failureHeadlines
        if liveAgentWorkingEvidence == nil || surfaceView.processExited,
           let failure = failureHeadlines.first(where: { lowerActivePreview.contains($0.0) }) {
            append(.init(kind: .failure, headline: failure.1, detail: evidence))
        }

        let readingMarkers = [
            "reading ",
            "read file",
            "inspecting ",
            "reviewing ",
            "scanning ",
            "searching ",
            "doodling",
        ] + adapter.readingMarkers
        if !evidenceLooksReady,
           hasFreshTerminalActivity,
           readingMarkers.contains(where: lowerActivePreview.contains) {
            append(.init(kind: .reading, headline: "\(adapter.runtime.displayName) is reading code and context", detail: evidence))
        }

        let editingMarkers = [
            "editing ",
            "writing ",
            "apply_patch",
            "patching ",
            "updated ",
            "modifying ",
        ] + adapter.editingMarkers
        if !evidenceLooksReady,
           hasFreshTerminalActivity,
           editingMarkers.contains(where: lowerActivePreview.contains) {
            append(.init(kind: .editing, headline: "\(adapter.runtime.displayName) is editing project files", detail: evidence))
        }

        let commandMarkers = [
            "running ",
            "executing ",
            "xcodebuild",
            "zig build",
            "pytest",
            "npm ",
            "pnpm ",
            "yarn ",
            "git ",
            "bash(",
        ] + adapter.commandMarkers
        if !evidenceLooksReady,
           hasFreshTerminalActivity,
           commandMarkers.contains(where: lowerActivePreview.contains) {
            append(.init(kind: .command, headline: "\(adapter.runtime.displayName) is running commands", detail: evidence))
        }

        let completionMarkers = [
            "task complete",
            "task completed",
            "completed successfully",
            "finished successfully",
            "done",
        ] + adapter.completionMarkers
        if (!evidenceLooksReady && completionMarkers.contains(where: lowerActivePreview.contains)) || surfaceView.processExited {
            append(.init(kind: .completion, headline: "\(adapter.runtime.displayName) session completed", detail: evidence))
        }

        return results.sorted { lhs, rhs in
            rank(for: lhs.kind) < rank(for: rhs.kind)
        }
    }

    private static func budgetSignal(
        for budget: HolySessionBudget,
        telemetry: HolySessionBudgetTelemetry
    ) -> HolySessionSignal? {
        guard budget.isConfigured,
              budget.enforcementPolicy == .requireApproval,
              budgetStatus(for: budget, telemetry: telemetry) == .exceeded else {
            return nil
        }

        let detailParts = [
            telemetry.resolvedTotalTokens.map(tokenCountText),
            telemetry.estimatedCostUSD.map(currencyText),
        ].compactMap { $0 }

        let detail = detailParts.isEmpty
            ? "Budget exceeded. Operator approval is required to continue."
            : "\(detailParts.joined(separator: " · ")) used. Operator approval is required to continue."

        return .init(
            kind: .approval,
            headline: "Budget approval required",
            detail: detail
        )
    }

    private static func progressHeadline(for report: Ghostty.Action.ProgressReport?) -> String {
        guard let report else { return "Progress reported" }

        switch report.state {
        case .remove:
            return "Progress finished"
        case .set:
            if let progress = report.progress {
                return "Progress \(progress)%"
            }
            return "Progress updated"
        case .error:
            return "Progress reported an error"
        case .indeterminate:
            return "Working"
        case .pause:
            return "Progress paused"
        }
    }

    private static func activeProgressReport(
        from report: Ghostty.Action.ProgressReport?
    ) -> Ghostty.Action.ProgressReport? {
        guard let report else { return nil }
        switch report.state {
        case .set, .indeterminate:
            return report
        case .remove, .error, .pause:
            return nil
        }
    }

    private static let agentScreenActivityFreshnessInterval: TimeInterval = 4

    // Shared depth for busy scans AND the freshness signature — these must
    // never drift apart (see normalizedVisibleActivitySignature).
    private static let agentDetectionScanDepth = 24

    // Title-only spinner prefixes. Claude Code's flower frames (✢✳✶✻✽) are
    // deliberately absent: it freezes the last frame into the title when a
    // turn ends, so a flower-prefixed title is not evidence of live work.
    private static let agentSpinnerTitlePrefixes: Set<Character> = [
        "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏",
        "◐", "◓", "◑", "◒"
    ]

    // Glyphs that open a live status/ticker line at the bottom of an agent
    // TUI. Rules keyed to these prefixes can't be poisoned by transcript
    // prose that merely quotes footer phrases mid-sentence.
    private static let agentLiveStatusGlyphPrefixes: Set<Character> = [
        "·", "✢", "✳", "✶", "✻", "✽",
        "○", "◔", "◐", "◓", "◑", "◕", "◒", "●", "⏺",
        "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"
    ]

    private static func hasAgentStatusGlyphPrefix(_ line: String) -> Bool {
        guard let first = line.trimmingCharacters(in: .whitespacesAndNewlines).first else {
            return false
        }
        return agentLiveStatusGlyphPrefixes.contains(first)
    }

    private static func isAgentRuntime(_ runtime: HolySessionRuntime) -> Bool {
        HolyRuntimeRegistry.spec(for: runtime).isAgent
    }

    private static func agentWorkingEvidence(
        runtime: HolySessionRuntime,
        surfaceTitle: String,
        lines: [String],
        previewChangedRecently: Bool
    ) -> String? {
        guard isAgentRuntime(runtime), previewChangedRecently else { return nil }

        if let liveStatusEvidence = lines.suffix(8).reversed().first(where: isLiveAgentStatusLine) {
            return liveStatusEvidence
        }

        if previewChangedRecently, isBusyAgentTitle(surfaceTitle) {
            return normalizedTerminalTitle(surfaceTitle)
        }

        guard previewChangedRecently else { return nil }

        for line in lines.reversed() where isAgentBusyStatusLine(line) {
            return line
        }

        return nil
    }

    private static func agentSwarmEvidence(
        runtime: HolySessionRuntime,
        lines: [String],
        previewChangedRecently: Bool
    ) -> String? {
        guard isAgentRuntime(runtime), previewChangedRecently else { return nil }

        let recent = Array(lines.suffix(18))
        if let liveLine = recent.reversed().first(where: isLiveAgentSwarmLine) {
            return liveLine
        }

        return recent.reversed().first(where: isAgentSwarmLine)
    }

    private static func isLiveAgentSwarmLine(_ line: String) -> Bool {
        let lower = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.contains("teammates running")
            || lower.contains("show teammates")
            || lower.range(of: #"\b[2-9][0-9]*\s+teammates?\b"#, options: .regularExpression) != nil
            // Workflow fan-out ticker: "○ … 2/5 agents done · 7m 12s · ↓ 598.5k
            // tokens". Glyph-anchored so prose quoting the count can't match.
            || (hasAgentStatusGlyphPrefix(line)
                && lower.range(of: #"\b[0-9]+/[0-9]+\s+agents?\b"#, options: .regularExpression) != nil)
    }

    private static func isAgentSwarmLine(_ line: String) -> Bool {
        let lower = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.contains("background agents launched")
            || lower.contains("agents working in parallel")
            || lower.contains("build swarm")
            || lower.contains("agent swarm")
            || lower.range(
                of: #"\b[2-9][0-9]*\s+(background\s+)?agents?\s+(launched|running|working)\b"#,
                options: .regularExpression
            ) != nil
    }

    private static func agentWaitingEvidence(runtime: HolySessionRuntime, lines: [String]) -> String? {
        guard isAgentRuntime(runtime) else { return nil }
        let recent = lines.suffix(8)
        guard recent.contains(where: isAgentPromptLine) else { return nil }

        // Claude's "← N agents" footer reports background presence. Those
        // agents can outlive the foreground turn, so the count is not a request
        // for input and cannot turn an idle composer into approval activity.
        guard !recent.contains(where: isAgentPresenceFooterLine) else { return nil }

        // Never echo the prompt line itself: it carries the user's draft, and
        // that text flows into telemetry detail where words like "confirmed"
        // or "allow" masquerade as the agent requesting approval.
        return "Prompt is ready for your next message"
    }

    private static func isAgentPresenceFooterLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("⏵⏵") else { return false }
        return trimmed.range(
            of: #"^⏵⏵\s+auto mode on(?:\s+\([^)]*\))?\s*·\s*←\s*[0-9]+\s+agents?\s*$"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    private static func agentPlanningQuestionEvidence(runtime: HolySessionRuntime, lines: [String]) -> String? {
        guard isAgentRuntime(runtime) else { return nil }

        // Drop prompt lines so a draft like "how should we…?" can't read as
        // the agent asking planning questions.
        let recent = Array(lines.suffix(16)).filter { !isAgentPromptLine($0) }
        let joined = recent.joined(separator: "\n")
        let lower = joined.lowercased()
        guard lower.contains("planning:")
            || lower.contains("plan mode")
            || lower.contains("enter to select")
            || lower.contains("how should ")
            || lower.contains("questions i need from you") else {
            return nil
        }

        if let questionLine = recent.reversed().first(where: isPlanningQuestionLine) {
            return questionLine
        }

        return recent.reversed().first(where: isPlanningPromptLine)
    }

    private static func isPlanningQuestionLine(_ line: String) -> Bool {
        let lower = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasSuffix("?")
            || lower.hasPrefix("how should ")
            || lower.contains("questions i need from you")
    }

    private static func isPlanningPromptLine(_ line: String) -> Bool {
        let lower = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.contains("planning:")
            || lower.contains("plan mode")
            || lower.contains("enter to select")
    }

    private static func isBusyAgentTitle(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if let first = trimmed.first, agentSpinnerTitlePrefixes.contains(first) {
            return true
        }

        let lower = trimmed.lowercased()
        return lower.range(
            of: #"\b(working|thinking|reasoning|running|searching|editing|writing|doodling|tooling)\b"#,
            options: .regularExpression
        ) != nil
    }

    private static func isLiveAgentStatusLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let lower = trimmed.lowercased()
        if lower.contains("esc to interrupt") || lower.contains("ctrl-c to interrupt") || lower.contains("ctrl+c to interrupt") {
            return true
        }

        // OpenCode shows "esc interrupt" (no "to") in its footer only while generating.
        if lower.contains("esc interrupt") {
            return true
        }

        if lower.contains("thinking with high effort")
            || lower.contains("thinking with medium effort")
            || lower.contains("thinking with low effort")
            || lower.contains("thinking with xhigh effort")
            || lower.contains("almost done thinking") {
            return true
        }

        // A Claude Code REPL parked on a background workflow renders only this
        // wait line at the prompt — "waiting" here means agents are running,
        // not that the user owes a reply. Glyph-anchored so transcript prose
        // quoting the phrase can't match.
        if hasAgentStatusGlyphPrefix(trimmed), lower.range(
            of: #"\bwaiting for [0-9]+ .*workflows? to finish\b"#,
            options: .regularExpression
        ) != nil {
            return true
        }

        // NOTE deliberately absent: "N shells still running" is NOT working
        // evidence. Background shells outlive turns, so the idle residue line
        // ("✻ Churned for 7m 12s · 1 shell still running") carries the same
        // suffix indefinitely and a rule here pins a permanent false throbber.

        // A live elapsed-time + token counter ("1m 45s · ↓ 4.3k tokens") only
        // renders mid-turn. The workflow ticker draws it without the
        // parentheses the verb rule below requires, and spinner-line variants
        // omit the verb entirely. Glyph-anchored for the same reason as above.
        if hasAgentStatusGlyphPrefix(trimmed), lower.range(
            of: #"\b[0-9]+(?:h\s*[0-9]+m|m\s*[0-9]+s|[hms])\s*·\s*[↑↓]\s*[0-9][0-9.,]*[kmb]?\s*tokens\b"#,
            options: .regularExpression
        ) != nil {
            return true
        }

        return lower.range(
            of: #"\([0-9]+(?:h|m|s)(?:\s+[0-9]+s)?[^)]*\b(thinking|reasoning|working|running|reading|searching|executing|editing|writing|applying|patching|tooling|scaffolding|implementing|installing|creating|fixing)\b"#,
            options: .regularExpression
        ) != nil
    }

    private static func isAgentBusyStatusLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if isLiveAgentStatusLine(trimmed) {
            return true
        }

        let lower = trimmed.lowercased()
        if lower.range(of: #"\bworking\s*\([0-9]"#, options: .regularExpression) != nil {
            return true
        }

        let statusBody = agentStatusBody(from: trimmed)

        if statusBody.range(
            of: #"^\s*(working|thinking|reasoning|reading|searching|running|executing|editing|writing|applying|patching|doodling|tooling|scaffolding|implementing|installing|creating|fixing)\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil {
            return true
        }

        // Claude Code labels busy turns with invented gerunds ("Finagling…",
        // "Moseying…") no fixed verb list can track. A spinner glyph followed
        // by a gerund and ellipsis only renders while a turn is running.
        return statusBody != trimmed && statusBody.range(
            of: #"^[A-Z][a-zA-Z]*ing(…|\.\.\.)"#,
            options: .regularExpression
        ) != nil
    }

    private static func agentStatusBody(from line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first,
              "•·✻✢✳✶✽⏺●○◐◓◑◒".contains(first) || agentSpinnerTitlePrefixes.contains(first) else {
            return trimmed
        }

        return String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isAgentRecentOutputLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 1,
              !isAgentPromptLine(trimmed),
              !isAgentFooterLine(trimmed),
              !isTerminalChromeLine(trimmed) else {
            return false
        }

        return true
    }

    private static func isAgentPromptLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        if lower.hasPrefix("? for shortcuts") || lower.contains("new task?") {
            return true
        }

        if trimmed == "›" || trimmed.hasPrefix("› ") {
            return true
        }

        if trimmed == "❯" || trimmed.hasPrefix("❯ ") {
            return true
        }

        if trimmed == ">" || trimmed.hasPrefix("> ") || trimmed.contains("│ >") {
            return true
        }

        return lower.contains("type a message") || lower.contains("send a message")
    }

    private static func isAgentFooterLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        return isAgentPresenceFooterLine(line)
            || lower.range(of: #"\bgpt-[0-9a-z][0-9a-z.\-]*\b"#, options: .regularExpression) != nil
            || lower.contains("tokens")
            || lower.contains("context left")
    }

    private static func normalizedVisibleActivitySignature(from preview: String, surfaceTitle: String) -> String? {
        // Must watch at least as many lines as the busy scans read: a spinner
        // animating at scan depth but outside the signature window would flap
        // the freshness gate and read as idle (or stay stale-busy while the
        // user types below it).
        var lines = recentMeaningfulLines(from: preview, maxCount: agentDetectionScanDepth)
        if let title = normalizedTerminalTitle(surfaceTitle) {
            lines.append("title: \(title)")
        }
        guard !lines.isEmpty else { return nil }
        return lines.joined(separator: "\n")
    }

    private static func lastMeaningfulLine(from preview: String) -> String? {
        recentMeaningfulLines(from: preview, maxCount: .max).last
    }

    private static func recentMeaningfulLines(from preview: String, maxCount: Int) -> [String] {
        preview
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !isTerminalChromeLine($0) }
            .suffix(maxCount)
            .map { $0 }
    }

    private static func isTerminalChromeLine(_ line: String) -> Bool {
        isTmuxStatusLine(line) || isSeparatorLine(line)
    }

    private static func isTmuxStatusLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("[") else { return false }
        return trimmed.range(
            of: #"\b\d{1,2}:\d{2}\s+\d{2}-[A-Za-z]{3}-\d{2}\b"#,
            options: .regularExpression
        ) != nil
    }

    private static func isSeparatorLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else { return false }
        return trimmed.allSatisfy { "─━═- ".contains($0) }
    }

    private static func isReadyLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("? for shortcuts") || lower.contains("new task?") {
            return true
        }

        return trimmed.range(
            of: #"(^|\s)[^\n]*[%$#]\s*$"#,
            options: .regularExpression
        ) != nil
    }

    private static func normalizedEvidenceSignature(from evidence: String) -> String? {
        let normalized = evidence
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        guard !normalized.isEmpty,
              normalized != "interactive shell ready." else {
            return nil
        }

        return normalized
    }

    private static func normalizedMetadataString(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }

        return trimmed
    }

    private static func isDefaultTitle(_ title: String, for runtime: HolySessionRuntime) -> Bool {
        let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.range(
            of: #"^Shell\s+\d+$"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil {
            return true
        }

        return normalized.isEmpty
            || normalized == "Shell"
            || normalized == runtime.displayName
    }

    private static func normalizedTerminalTitle(_ title: String) -> String? {
        // Reuse the status-glyph vocabulary for Claude, Codex, and OpenCode.
        // Keep the text verbatim, including unknown harness names and task
        // summaries. Raw titles still supply the separate busy-state hint.
        let normalized = agentStatusBody(from: title)
        guard !normalized.isEmpty,
              normalized != "Shell" else {
            return nil
        }

        return normalized
    }

    private static func rosterTitleOverride(
        from title: String,
        runtime: HolySessionRuntime,
        transport: HolySessionTransportSpec
    ) -> String? {
        guard let normalized = normalizedMetadataString(title),
              !isDefaultTitle(normalized, for: runtime),
              !isGenericLocalTitle(normalized, transport: transport),
              !isInternalHolyTmuxTitle(normalized),
              !isLiveAgentStatusTitle(normalized) else {
            return nil
        }

        return displayName(fromPathComponent: normalized) ?? normalized
    }

    /// True when a title is actually an agent's live status line (a Claude/Codex
    /// task summary prefixed with a status glyph like ✱ ✻ ⏺). These churn per
    /// task and must never become a session's persistent name.
    private static func isLiveAgentStatusTitle(_ title: String) -> Bool {
        guard let first = title.trimmingCharacters(in: .whitespacesAndNewlines).first else {
            return false
        }
        return "✱✳✻✽✢⏺●○◐◓◑◒•·⠂⠄⠆⠇⠋⠐⠴⠼⠿".contains(first)
    }

    private static func isGenericLocalTitle(_ title: String, transport: HolySessionTransportSpec) -> Bool {
        guard !transport.isRemote else { return false }

        let titleKey = normalizedLocalMachineTitleKey(title)
        guard !titleKey.isEmpty else { return true }

        if genericLocalTitleKeys.contains(titleKey) {
            return true
        }

        return localMachineTitleCandidateKeys.contains(titleKey)
    }

    private static let genericLocalTitleKeys: Set<String> = [
        "local",
        "local mac",
        "mac",
        "machine",
        "this mac",
        "localhost",
    ]

    private static let localMachineTitleCandidateKeys: Set<String> = {
        let processInfo = ProcessInfo.processInfo
        let candidates = [
            Host.current().localizedName,
            processInfo.hostName,
            processInfo.environment["HOSTNAME"],
        ].compactMap { value -> String? in
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else {
                return nil
            }
            return normalizedLocalMachineTitleKey(trimmed)
        }
        return Set(candidates.filter { !$0.isEmpty })
    }()

    private static func normalizedLocalMachineTitleKey(_ value: String) -> String {
        let scalars = value
            .lowercased()
            .unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }

        return String(scalars)
            .split(separator: " ")
            .joined(separator: " ")
    }

    private static func isInternalHolyTmuxTitle(_ title: String) -> Bool {
        title.range(
            of: #"^holy-[a-z0-9-]+-[0-9A-Fa-f]{8}$"#,
            options: .regularExpression
        ) != nil
    }

    private static func displayName(fromPathComponent component: String) -> String? {
        let normalized = component
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        let words = normalized
            .split(separator: " ")
            .map(String.init)
        guard !words.isEmpty else { return nil }

        return words.map { word in
            if word.contains(".") || word == word.uppercased() {
                return word
            }

            return word.prefix(1).uppercased() + String(word.dropFirst())
        }
        .joined(separator: " ")
    }

    private static func inferredAgentProjectName(
        runtime: HolySessionRuntime,
        surfaceTitle: String,
        preview: String
    ) -> String? {
        guard HolyRuntimeRegistry.spec(for: runtime).isAgent else { return nil }

        let evidence = [surfaceTitle, preview]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        guard !evidence.isEmpty else { return nil }

        var seen: Set<String> = []
        for candidate in inferredAgentProjectCandidates(from: evidence) {
            guard let projectName = normalizedAgentProjectCandidate(candidate) else { continue }
            let key = projectName.lowercased()
            guard seen.insert(key).inserted else { continue }
            return projectName
        }

        return nil
    }

    private static func inferredAgentProjectCandidates(from evidence: String) -> [String] {
        let patterns = [
            #"/Custom[-_]Coding/([A-Za-z][A-Za-z0-9._-]{1,47})(?:[/\s]|$)"#,
            #"(?i)\bon\s+`?([A-Z][A-Za-z0-9._-]{2,47})`?\s+itself\b"#,
            #"(?i)\b(?:in|inside|within|for|on)\s+`?([A-Z][A-Za-z0-9._-]{2,47})`?\s+(?:repo|repository|project|app|codebase|workspace)\b"#,
            #"(?i)\b(?:project|repo|repository|workspace|app)\s+(?:called|named|is|for|on|to)?\s*`?([A-Z][A-Za-z0-9._-]{2,47})`?"#,
            #"`([A-Za-z][A-Za-z0-9._-]{2,47})`\s+(?:repo|repository|project|app|codebase|workspace)\b"#,
        ]

        return patterns.flatMap { capturedMatches(in: evidence, pattern: $0) }
    }

    private static func capturedMatches(in text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }

        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        return regex.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges > 1 else { return nil }
            let captureRange = match.range(at: 1)
            guard captureRange.location != NSNotFound else { return nil }
            return nsText.substring(with: captureRange)
        }
    }

    private static func normalizedAgentProjectCandidate(_ candidate: String) -> String? {
        var trimCharacters = CharacterSet.whitespacesAndNewlines
        trimCharacters.insert(charactersIn: "`'\".,;:()[]{}<>")

        let trimmed = candidate.trimmingCharacters(in: trimCharacters)
        guard trimmed.count >= 3,
              trimmed.count <= 48,
              trimmed.range(of: #"^[A-Za-z][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil else {
            return nil
        }

        let lower = trimmed.lowercased()
        let ignoredNames: Set<String> = [
            "app",
            "claude",
            "claude.md",
            "codebase",
            "codex",
            "custom",
            "custom_coding",
            "docs",
            "documentation",
            "firebase",
            "ghostty",
            "holy",
            "opencode",
            "project",
            "readme",
            "readme.md",
            "repo",
            "repository",
            "root",
            "shell",
            "supabase",
            "swift",
            "workspace",
        ]
        guard !ignoredNames.contains(lower),
              !lower.hasSuffix(".md"),
              !lower.hasSuffix(".json"),
              !lower.hasSuffix(".swift"),
              !lower.hasSuffix(".txt") else {
            return nil
        }

        return displayName(fromPathComponent: trimmed)
    }

#if DEBUG
    static func inferredRuntimeForTesting(
        launchRuntime: HolySessionRuntime = .shell,
        preview: String = "",
        command: String? = nil,
        initialInput: String? = nil,
        surfaceTitle: String = ""
    ) -> HolySessionRuntime? {
        inferredRuntime(
            launchRuntime: launchRuntime,
            surfaceTitle: surfaceTitle,
            preview: preview,
            command: command,
            initialInput: initialInput,
            metadataValues: ["Shell", "holy-shell0", nil, nil]
        )
    }

    static func resolvedDisplayRuntimeForTesting(
        launchRuntime: HolySessionRuntime,
        inferredRuntime: HolySessionRuntime?
    ) -> HolySessionRuntime {
        resolvedDisplayRuntime(
            launchRuntime: launchRuntime,
            inferredRuntime: inferredRuntime
        )
    }

    static func reconciledInferredRuntimeForTesting(
        launchRuntime: HolySessionRuntime,
        currentInferredRuntime: HolySessionRuntime?,
        detectedRuntime: HolySessionRuntime?
    ) -> HolySessionRuntime? {
        reconciledInferredRuntime(
            launchRuntime: launchRuntime,
            currentInferredRuntime: currentInferredRuntime,
            detectedRuntime: detectedRuntime
        )
    }

    static func isLiveAgentStatusLineForTesting(_ line: String) -> Bool {
        isLiveAgentStatusLine(line)
    }

    static func isAgentBusyStatusLineForTesting(_ line: String) -> Bool {
        isAgentBusyStatusLine(line)
    }

    static func isLiveAgentSwarmLineForTesting(_ line: String) -> Bool {
        isLiveAgentSwarmLine(line)
    }

    static func isBusyAgentTitleForTesting(_ title: String) -> Bool {
        isBusyAgentTitle(title)
    }

    static func isAgentPromptLineForTesting(_ line: String) -> Bool {
        isAgentPromptLine(line)
    }

    static func agentWaitingEvidenceForTesting(lines: [String]) -> String? {
        agentWaitingEvidence(runtime: .claude, lines: lines)
    }

    static func agentPlanningQuestionEvidenceForTesting(lines: [String]) -> String? {
        agentPlanningQuestionEvidence(runtime: .claude, lines: lines)
    }

    static func agentWorkingEvidenceForTesting(lines: [String]) -> String? {
        agentWorkingEvidence(
            runtime: .claude,
            surfaceTitle: "",
            lines: lines,
            previewChangedRecently: true
        )
    }

    static func detectionTextForTesting(from content: String) -> String {
        detectionText(from: content)
    }

    static func visibleActivitySignatureForTesting(preview: String, surfaceTitle: String = "") -> String? {
        normalizedVisibleActivitySignature(from: preview, surfaceTitle: surfaceTitle)
    }

    static func backgroundShellCountForTesting(
        fromActiveContents contents: String,
        runtime: HolySessionRuntime = .claude
    ) -> Int {
        backgroundShellCount(fromActiveContents: contents, runtime: runtime)
    }
#endif

    private static func inferredRuntime(
        launchRuntime: HolySessionRuntime,
        surfaceTitle: String,
        preview: String,
        command: String?,
        initialInput: String?,
        metadataValues: [String?]
    ) -> HolySessionRuntime? {
        guard launchRuntime == .shell else { return nil }

        let title = surfaceTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let launchMetadata = metadataValues
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: "\n")
        let strippedInitialInput = Self.strippingLeadingCdPrefix(from: initialInput)
        // A native executable is stronger than model names, titles or prose
        // in a Board work order. Gemini text alone proves nothing.
        for invocation in [command, strippedInitialInput].compactMap({ $0 }) {
            if let runtime = HolyRuntimeRegistry.runtime(invokedCommand: invocation) { return runtime }
        }
        let commandText = [command, strippedInitialInput]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: "\n")

        // Launch intent (what was actually started) is authoritative. Screen
        // scrollback is NOT — agents constantly discuss each other by name, so
        // a bare "opencode"/"codex"/"claude" in the chat body must never decide
        // the runtime. The live terminal title is screen state too (agents
        // write task text into it, editors write filenames like CLAUDE.md),
        // so it joins the structural screen lane, never the launch lane.
        let launchEvidence = [launchMetadata, commandText]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
            .lowercased()
        let previewEvidence = [title, preview]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
            .lowercased()

        if launchEvidence.range(of: #"(?:^|[\s/"'])holy-shoggoth(?:\.py)?(?:[\s"']|$)"#,
                                options: .regularExpression) != nil { return .shoggoth }
        if containsOpenCodeMarker(launchEvidence) { return .opencode }
        if containsCodexMarker(launchEvidence) { return .codex }
        if containsClaudeMarker(launchEvidence) { return .claude }

        // Live, structural screen signals (not prose). Provider/model labels
        // are not runtime labels: OpenCode can run Claude or OpenAI models.
        if previewEvidence.range(of: #"(?m)^\s*=== Holy Shoggoth(?:\s|=|$)"#,
                                 options: [.regularExpression, .caseInsensitive]) != nil { return .shoggoth }
        if containsOpenCodeScreenMarker(previewEvidence) { return .opencode }
        if containsCodexStatusFooter(previewEvidence) { return .codex }
        if containsClaudeScreenMarker(previewEvidence) { return .claude }
        if containsCodexScreenMarker(previewEvidence) { return .codex }

        return nil
    }

    private static func strippingLeadingCdPrefix(from raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        guard trimmed.hasPrefix("cd ") else { return trimmed }
        if let separatorRange = trimmed.range(of: " && ") {
            let remainder = String(trimmed[separatorRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return remainder.isEmpty ? nil : remainder
        }
        return nil
    }

    private static func containsOpenCodeScreenMarker(_ evidence: String) -> Bool {
        evidence.range(
            of: #"(?m)^\s*open\s*code\s*$|^\s*opencode\s*$"#,
            options: .regularExpression
        ) != nil
    }

    private static func containsCodexStatusFooter(_ evidence: String) -> Bool {
        HolySessionModelSelectionParser.containsCodexFooter(in: evidence)
    }

    private static func containsClaudeScreenMarker(_ evidence: String) -> Bool {
        // Structural live chrome only, never prose tokens. Session browsers
        // and transcript viewers render "Claude Code", resume commands, and
        // .claude paths as DATA — a screen about Claude is not a screen of
        // Claude (2026-07-28: the agent-sessions browser TUI reclassified
        // its shell session through exactly those substrings). Real evidence
        // is chrome only Claude Code itself draws: the ⏵⏵ mode footer, the
        // welcome banner, or a tmux status bar whose ACTIVE window is
        // literally running claude. "? for shortcuts" is shared with Codex
        // v0.151 and therefore carries no runtime authority by itself.
        evidence.range(
            of: #"(?m)^\s*⏵⏵\s|^\s*[✢✳✶✻✽·]?\s*welcome to claude code|\[[^\[\]\n]*:claude(\.[a-z0-9]+)?\*"#,
            options: .regularExpression
        ) != nil
    }

    private static func containsCodexScreenMarker(_ evidence: String) -> Bool {
        // Line-anchored for the same reason as the Claude markers above:
        // "OpenAI Codex" as mid-line prose is something browsers print about
        // sessions; the real banner, prompt, and footer chrome own their
        // entire lines. Codex v0.151 can show its queue/context footer before
        // the model footer appears, while it still shares "? for shortcuts"
        // with Claude.
        evidence.range(
            of: #"(?m)^[ \t]*openai codex\b|^[ \t]*codex cli\b|^[ \t]*codex[ \t]*$|^[ \t]*›[ \t]+ask codex to do anything[ \t]*$|^[ \t]*tab to queue message(?:[ \t]+\d{1,3}%[ \t]+context left)?[ \t]*$|^[ \t]*\d{1,3}%[ \t]+context left[ \t]*$|\[[^\[\]\n]*:codex(\.[a-z0-9]+)?\*"#,
            options: .regularExpression
        ) != nil
    }

    private static func containsClaudeMarker(_ evidence: String) -> Bool {
        evidence.contains("claude code")
            || evidence.contains("claude max")
            || evidence.contains("claude.exe")
            || evidence.contains("claude.md")
            || evidence.contains(".claude")
            || evidence.range(
                of: #"(^|[^a-z])claude([^a-z]|$)"#,
                options: .regularExpression
            ) != nil
    }

    private static func containsCodexMarker(_ evidence: String) -> Bool {
        evidence.contains("openai codex")
            || evidence.contains(" codex ")
            || evidence.hasPrefix("codex ")
            || evidence.hasPrefix("codex-")
            || evidence.range(
                of: #"(^|[^a-z])codex([0-9_-]|[^a-z]|$)"#,
                options: .regularExpression
            ) != nil
            || evidence.range(
                of: #"\bgpt-[0-9a-z][0-9a-z.\-]*\s+(fast\s+)?(low|medium|high|xhigh)\b"#,
                options: .regularExpression
            ) != nil
    }

    private static func containsOpenCodeMarker(_ evidence: String) -> Bool {
        evidence.contains("opencode")
            || evidence.contains("open code")
    }

    private static func budgetStatus(
        for budget: HolySessionBudget,
        telemetry: HolySessionBudgetTelemetry
    ) -> HolySessionBudgetStatus {
        guard budget.isConfigured else { return .none }

        let tokenUtilization = utilization(used: telemetry.resolvedTotalTokens, limit: budget.tokenLimit)
        let costUtilization = utilization(used: telemetry.estimatedCostUSD, limit: budget.costLimitUSD)
        let utilization = max(tokenUtilization ?? 0, costUtilization ?? 0)

        if utilization >= 1 {
            return .exceeded
        }

        if utilization >= budget.warningThreshold {
            return .warning
        }

        return .healthy
    }

    private static func rank(for kind: HolySessionSignalKind) -> Int {
        switch kind {
        case .approval: return 0
        case .progress: return 1
        case .failure: return 2
        case .editing: return 3
        case .command: return 4
        case .reading: return 5
        case .completion: return 6
        case .coordination: return 7
        }
    }

    private static func tokenCountText(_ value: Int) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM tokens", Double(value) / 1_000_000)
        }

        if value >= 1_000 {
            return String(format: "%.1fK tokens", Double(value) / 1_000)
        }

        return "\(value) tokens"
    }

    private static func currencyText(_ value: Double) -> String {
        if value >= 100 {
            return String(format: "$%.0f", value)
        }

        if value >= 10 {
            return String(format: "$%.1f", value)
        }

        return String(format: "$%.2f", value)
    }
}

extension Notification.Name {
    static let holyRemoteSessionPaneDied = Notification.Name("holyRemoteSessionPaneDied")
    static let holyAgentStateEnvelopeDidArrive = Notification.Name("holyAgentStateEnvelopeDidArrive")
    static let HolyAgentStateWireValueKey = "holyAgentStateWireValue"
}
