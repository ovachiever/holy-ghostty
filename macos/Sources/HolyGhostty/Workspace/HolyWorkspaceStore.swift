import AppKit
import Combine
import Darwin
import Foundation
import OSLog
import SwiftUI
import UserNotifications

enum HolySessionCycleDirection {
    case next
    case previous
}

enum HolyConvergeReason: String {
    case launch
    case wake
    case paneExit
    case periodic
    case observation
}

enum HolyRestoreSectionTarget: Equatable {
    case history
}

private struct PaneLayoutMemoKey: Equatable {
    let sessionIDs: [UUID]
    let paneLayout: HolyPaneLayout
    let selectedSessionID: UUID?
}

private struct HolyConvergeRosterSnapshot {
    let sessionID: UUID
    let launchSpec: HolySessionLaunchSpec
    let title: String
    let localProcessExited: Bool
}

private struct HolyAgentStateConflictEvidence: Equatable {
    let firstObservedAt: Date
    let paneIDs: [String]
}

/// Only inputs that can move a row or change its Lead owner. Worker activity
/// and terminal titles deliberately do not participate in roster invalidation.
private struct HolyRosterGroupingKey: Equatable {
    let isLeadSession: Bool
    let assignedMannaItemID: String?
    let isFocused: Bool
    let displayRuntime: HolySessionRuntime
    let host: String
    let canonicalRepoRoot: String?
    let orderingKey: HolyRosterSortKey
    let leadActivityAt: Date?
    let parentLead: String?
    let leadIdentity: String?
    let workerRequiresDrawerVisibility: Bool

    @MainActor
    init(_ session: HolySession) {
        isLeadSession = session.isLeadSession
        assignedMannaItemID = session.assignedMannaItemID
        isFocused = session.isFocused
        displayRuntime = session.displayRuntime
        host = session.record.launchSpec.transport.normalized.sshDestination ?? "local"
        canonicalRepoRoot = HolyRosterSections.canonicalRepoRoot(session.gitSnapshot?.repositoryRoot ?? session.workingDirectory)
        orderingKey = HolySessionRosterOrdering.orderingKey(for: session)
        leadActivityAt = session.isLeadSession ? HolyLeadParentage.lastActivity(of: session) : nil
        parentLead = session.parentLead
        leadIdentity = session.isLeadSession ? session.harnessSessionID : nil

        let isWorker = HolyLeadParentage.isWorker(session)
        let activeLifecycle: Bool = {
            guard !session.surfaceView.processProvablyExited,
                  let lifecycle = session.agentStateEnvelope?.lifecycle else { return false }
            switch lifecycle {
            case .working, .needsUser, .failed:
                return true
            case .finished, .idle, .ended:
                return false
            }
        }()
        let hasAttachmentIssue = !(session.remoteAttachmentIssue?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        workerRequiresDrawerVisibility = isWorker && (activeLifecycle || session.backgroundShellCount > 0 || hasAttachmentIssue)
    }
}

@MainActor
final class HolyWorkspaceStore: ObservableObject {
    @Published private(set) var sessions: [HolySession] = [] {
        didSet {
            synchronizeSessionObservations()
            workerDrawers.observe(Set(sessions.map(\.id)), at: .now)
            scheduleWorkerPeekExpiry()
        }
    }
    @Published private(set) var rosterGroupingRevision: UInt64 = 0
    private var rosterGroupingKeys: [UUID: HolyRosterGroupingKey] = [:]
    @Published private(set) var workerDrawers = HolyLeadWorkerDrawerState()
    @Published var sessionIssueDismissals = HolySessionIssueDismissals()
    private var workerPeekExpiryTask: Task<Void, Never>?

    func toggleWorkerDrawer(_ drawer: HolyLeadWorkerDrawer) {
        workerDrawers.toggle(drawer.leadID, isOpen: drawer.isOpen, at: .now)
    }

    /// Moves a worker under a Lead, or to no Lead with
    /// `HolyLeadParentage.unassignedToken`. The worker peeks in its new drawer
    /// as a fresh launch does, so the move is visible where it landed.
    func setParentLead(_ token: String, for sessionID: UUID) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        session.setParentLead(token)
        workerDrawers.peek(sessionID, at: .now)
        scheduleWorkerPeekExpiry()
        persist()
    }

    private func scheduleWorkerPeekExpiry() {
        workerPeekExpiryTask?.cancel()
        let now = Date.now
        guard let expiry = workerDrawers.nextExpiry(after: now) else { return }
        workerPeekExpiryTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(expiry.timeIntervalSince(now))) } catch { return }
            guard let self else { return }
            self.attentionClock = .now
            self.scheduleWorkerPeekExpiry()
        }
    }
    @Published private(set) var savedTemplates: [HolySessionTemplate] = []
    @Published private(set) var archivedSessions: [HolyArchivedSession] = []
    @Published private(set) var externalTasks: [HolyExternalTaskRecord] = []
    @Published private(set) var remoteHosts: [HolyRemoteHostRecord] = [] {
        didSet { hosts.setRemoteHosts(remoteHosts) }
    }
    @Published private(set) var launchProfiles: [HolyLaunchProfile] = []
    @Published private(set) var defaultLaunchProfileID: UUID?
    /// What the Hosts sheet shows: inventories, refresh activity and restore
    /// state. It publishes on its own, so a discovery update repaints that
    /// sheet and never the roster or the rest of the workspace.
    let hosts = HolyHostsPresentation()
    var discoveredLocalTmuxSessions: [HolyDiscoveredTmuxSession] { hosts.sessions(for: .local) }
    var localTmuxDiscoveryError: String? { hosts.activity(for: .local).error }
    var localTmuxDiscoveryBusy: Bool { hosts.activity(for: .local).isBusy }
    var localHostsDiscoveryProgress: HolyHostsDiscoveryProgress? { hosts.activity(for: .local).progress }
    private var remoteMetadataRefreshHostIDs: Set<UUID> = []
    private(set) var remoteHostImportMessage: String? {
        didSet { hosts.setImportMessage(remoteHostImportMessage) }
    }
    /// One restore in flight per Hosts row. A second request for the same row
    /// joins the first and receives its outcome.
    private var hostsRestoreTasks: [String: Task<HolyHostsRestoreOutcome, Never>] = [:]
    /// The reason each row's last restore failed, until it is retried.
    private var hostsRestoreFailures: [String: String] = [:]
    /// Viewers a restore proved attached. Each stands until a refresh that
    /// began after the proof reports the server's own client count.
    private var hostsConfirmedViewers: [String: (viewerID: UUID, confirmedAt: Date)] = [:]
    /// Local viewers a restore started and could not prove, with the client
    /// count the server gave before each started. The same count is not proof
    /// of that viewer on the next attempt either.
    private var hostsUnprovenViewers: [String: (viewerID: UUID, clientCountBefore: Int)] = [:]
    /// The newest single restore. Only it may bring its terminal forward.
    private var hostsFocusRequest: UUID?
    /// Restore attempts actually begun. A joined repeat does not count.
    private var hostsRestoreAttemptsStarted = 0
    private let hostsRestore: HolyHostsRestoreDependencies
    static let hostsRestoreLogger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "org.holyghostty.app",
        category: "HolyHostsRestore"
    )
    @Published private(set) var coordinationBySessionID: [UUID: HolySessionCoordination] = [:]
    @Published private(set) var attentionMetadataBySessionID: [UUID: HolySessionAttentionMetadata] = [:]
    /// A delivery problem never clears the authoritative in-app indicator.
    /// Keeping the explanation here surfaces the pending macOS notification
    /// without inventing a seventh roster glyph.
    @Published private(set) var notificationIssuesBySessionID: [UUID: String] = [:]
    @Published private(set) var draftLaunchGuardrail: HolyLaunchGuardrail = .clear
    @Published private(set) var draftOwnershipPreview: HolySessionOwnership?
    @Published private(set) var draftLaunchGuardrailRefreshing: Bool = false
    @Published private(set) var attentionClock: Date = .now
    /// Machine-wide Claude usage as of the last probe; `.empty` until the
    /// usage guard is installed and has run once.
    @Published var claudeUsage: HolyClaudeUsageReport = .empty
    @Published var claudeUsageAssessment: HolyClaudeUsageAssessment = .init(level: .normal, decidingBucket: nil, reason: nil)
    @Published var claudeUsageGuardInstalled: Bool = false
    @Published var claudeUsagePresented: Bool = false
    /// Session ▸ Sweep Done Workers…
    @Published var workerSweepPresented: Bool = false
    /// Where the sweep sheet reads `holy-roster/1` facts; fixtures replace it.
    var workerSweepFetch: HolyWorkerSweep.Fetch = HolyWorkerSweep.productionFetch
    var workerWorktrees: HolyMannaWorkerWorktrees = .live
    var claudeUsagePolicy: HolyClaudeUsagePolicy = .default
    let claudeUsageMonitor = HolyClaudeUsageMonitor()
    var claudeUsageAnnouncedLevelByBucket: [String: HolyClaudeUsageLevel] = [:]
    /// One contradiction log per session per launch.
    private var attentionContradictionLoggedSessionIDs: Set<UUID> = []
    static let attentionDebugLogger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.mitchellh.ghostty",
        category: "HolyAttentionDebug"
    )
    private(set) var isConverging = false
    private var localTmuxServerIncarnations = HolyLocalTmuxServerIncarnationTracker()
    private var localConvergeFailure: String?
    private var lastConvergeStartedAt: Date?
    private(set) var observedConvergeTask: Task<Void, Never>?
    private var observedConvergePending = false
    private var observedWorkerGate = HolyObservedWorkerConvergeGate()
    private var remoteCreationsInFlight = Set<UUID>()
    private var remoteCreationsAttempted = Set<UUID>()
    /// Existing inspection deadline: remote rich discovery uses it per socket;
    /// local discovery uses it per census/session, so fleet size is not a cap.
    /// Hosts has a separate deadline that also includes SSH admission.
    private static let convergeDiscoveryTimeoutSeconds: TimeInterval = 5
    /// Kill preflight uses a constant-time identity inventory rather than rich
    /// discovery. Keep it bounded independently from converge so a wedged local
    /// server or SSH hop fails closed without inheriting converge-only policy.
    private static let terminationDiscoveryTimeoutSeconds: TimeInterval = lifecycleIdentityBudget
    /// One identity read before a lifecycle action: the kill preflight above,
    /// and the check a Hosts restore makes before it starts or reconnects a
    /// viewer.
    nonisolated static let lifecycleIdentityBudget: TimeInterval = 20
    @Published var paneLayout: HolyPaneLayout = .single {
        didSet {
            refreshSessionPresentationState()
            guard !suppressAutomaticSelectionPersistence,
                  oldValue != paneLayout else { return }
            persist(waitForDisk: false)
        }
    }
    @Published var selectedSessionID: UUID? {
        didSet {
            guard !suppressAutomaticSelectionPersistence,
                  oldValue != selectedSessionID else { return }
            refreshSessionPresentationState()
            scheduleSelectedSessionSeenMark()
            persist(pendingEvents: selectionEvents(from: oldValue, to: selectedSessionID), waitForDisk: false)
        }
    }
    @Published var soloSessionID: UUID? {
        didSet {
            guard oldValue != soloSessionID else { return }
            refreshSessionPresentationState()
        }
    }
    @Published private(set) var focusedPaneSlot: Int?
    @Published var selectedArchivedSessionID: UUID?
    @Published var selectedTaskID: UUID?
    @Published var selectedRemoteHostID: UUID?
    @Published var commandPaletteIsShowing: Bool = false
    @Published var launchSheetPresented: Bool = false
    @Published var launchSheetDraft: HolyHarnessLaunchDraft = .init(
        mode: .shell,
        selectedProfileID: nil,
        workingDirectory: ""
    )
    @Published var launchSheetErrorMessage: String?
    @Published private(set) var launchSheetChecking = false
    @Published var composerBusy: Bool = false
    @Published var composerErrorMessage: String?
    @Published var tmuxSessionTerminationError: String?
    @Published var rosterCommandHeld = false
    @Published private(set) var rosterKillErrors: [UUID: String] = [:]
    @Published private(set) var pendingRosterKills: Set<UUID> = []
    /// The last pointer kill, for the collapse guard.
    private var lastRosterKillClick: HolyRosterKillClick?
    @Published var historyPresented: Bool = false
    /// Which pane the single right-hand region hosts (nil = hidden). Inbox
    /// today; the archive surface adds its case, never a second panel.
    @Published var rightPanelSelection: HolyWorkspaceRightPanel?
    @Published var restorePresented: Bool = false
    @Published private(set) var restoreScrollTarget: HolyRestoreSectionTarget?
    @Published private(set) var restoreScrollRevision: Int = 0
    @Published var restoreBannerDismissed: Bool = false
    @Published var tasksPresented: Bool = false
    @Published var remoteHostsPresented: Bool = false
    @Published var manageHostsPresented: Bool = false
    @Published var draft: HolySessionDraft = .init()
    @Published var keepAwakeWhileRemoteAttached: Bool {
        didSet {
            keepAwakeDefaults.set(keepAwakeWhileRemoteAttached, forKey: Self.keepAwakeDefaultsKey)
            updatePowerAssertion()
        }
    }
    @Published var autoReapDoneWorkers: Bool {
        didSet {
            keepAwakeDefaults.set(autoReapDoneWorkers, forKey: Self.autoReapDoneWorkersDefaultsKey)
            if autoReapDoneWorkers {
                scheduleAutoReapIfNeeded(delay: 2.0)
            } else {
                autoReapScheduledTask?.cancel()
                autoReapScheduledTask = nil
            }
        }
    }

    private let keepAwakeDefaults: UserDefaults

    private let sessionSupervisor: HolySessionSupervisor
    private let tmuxSessionKiller: (HolyTmuxLiveIdentity) async -> Result<HolyTmuxKillOutcome, HolyTmuxLifecycleFailure>
    private let restoreBatchResolver: any HolyRestoreBatchResolving
    private let restoreTmuxController: any HolyRestoreTmuxControlling
    private let restoreEnvironmentProbe: any HolyRestoreEnvironmentProbing
    private(set) lazy var restoreEngine = HolyRestoreEngine(
        batchResolver: restoreBatchResolver,
        tmux: restoreTmuxController,
        environment: restoreEnvironmentProbe,
        adapter: HolyWorkspaceRestoreAdapter(store: self)
    )
    private let inboxRepoSlugResolver = HolyGitHubRepoSlugResolver()

    /// Adopted or restored sessions can lack ownership metadata. Resolve the repository from
    /// the working directory using git -C; for remote sessions, execute that lookup on the
    /// owning host.
    func focusedRepoSlug() async -> String? {
        guard let session = selectedSession else { return nil }
        let root = session.ownership.repositoryRoot ?? session.workingDirectory
        guard let root else { return nil }
        let transport = session.record.launchSpec.transport.normalized
        return await inboxRepoSlugResolver.slug(
            forRepositoryRoot: root,
            sshDestination: transport.isRemote ? transport.sshDestination : nil
        )
    }
    /// The right dock is a GitHub view. Board work lives in the full-screen
    /// board workspace, and alerts retain their existing notification path.
    private(set) lazy var inboxEngine: HolyInboxEngine = {
        let resolver = inboxRepoSlugResolver
        return HolyInboxEngine(
            sources: [
                HolyGitHubInboxSource(),
            ],
            // Same ownership-or-cwd fallback and host awareness as
            // focusedRepoSlug(): this context determines which GitHub rows
            // belong in the project tab.
            focusedRepoSlugProvider: { [weak self] in
                let context = await MainActor.run { () -> (String, String?)? in
                    guard let session = self?.selectedSession,
                          let root = session.ownership.repositoryRoot
                              ?? session.workingDirectory else { return nil }
                    let transport = session.record.launchSpec.transport.normalized
                    return (root, transport.isRemote ? transport.sshDestination : nil)
                }
                guard let (root, destination) = context else { return nil }
                return await resolver.slug(forRepositoryRoot: root, sshDestination: destination)
            },
            // Loaded GitHub commands run only at the authoritative local
            // repository root. A working-directory or remote-path fallback
            // could target the wrong checkout, so absence means no button.
            focusedRepoPathProvider: { [weak self] in
                await MainActor.run {
                    guard let session = self?.selectedSession,
                          !session.record.launchSpec.transport.normalized.isRemote
                    else { return nil }
                    return session.ownership.repositoryRoot
                }
            }
        )
    }()
    private let agentStateMonitor: HolyTmuxAgentStateMonitor
    /// Header fog readings and Fresh Lead warm-ups.
    let freshLead = HolyFreshLeadCoordinator()
    /// Holy as a coord-wake/1 host adapter: one durable consumer identity per
    /// Holy database (minted at the first ledger call and kept beside the send
    /// journal), Holy's own pid as the liveness anchor, every board its
    /// sessions work in.
    private(set) lazy var coordWakeConsumer: HolyCoordWakeConsumer = {
        let identity = HolyCoordWakeConsumerIdentityStore(databaseURL: HolyDatabasePaths.databaseURL)
        return HolyCoordWakeConsumer(
            ledger: HolyCoordWakeCLILedger(identity: { try identity.identity() }),
            transport: HolyCoordWakeHostTransport(),
            journal: HolyCoordWakeDatabaseJournal(databaseURL: HolyDatabasePaths.databaseURL),
            deliveryHostNames: Self.localDeliveryHostNames(),
            facts: { [weak self] in self?.coordWakeFacts() ?? [] }
        )
    }()
    private let workspaceStartedAt = Date()
    private let powerAssertionManager = HolyPowerAssertionManager()
    private var refreshCoordinator: HolySessionRefreshCoordinator?
    private var paneLayoutMemo: (key: PaneLayoutMemoKey, layout: HolyPaneLayout, labels: [UUID: String])?
    private var sessionObservationCancellables: Set<AnyCancellable> = []
    private lazy var sessionMutationBatch = HolySessionMutationBatch { [weak self] ids in
        self?.handleSessionMutations(for: ids)
    }
    private var cancellables: Set<AnyCancellable> = []
    private var repairBackoff = HolyRepairBackoff()
    private var repairTasks: [UUID: Task<Void, Never>] = [:]
    nonisolated static let warmRemoteViewerLimit = 8
    private var bulkAttachWarmViewerCap: Int? = 1 + HolyWorkspaceStore.warmRemoteViewerLimit
    nonisolated static let coldRemoteViewerGraceInterval: TimeInterval = 20
    private var remotePresentationMRU: [UUID] = []
    private var remoteHibernationsInFlight: Set<UUID> = []
    private var activeTmuxMetadataRefreshCancellable: AnyCancellable?
    private var localTmuxMetadataRefreshCancellable: AnyCancellable?
    private var remoteWarmCacheSweepCancellable: AnyCancellable?
    private var attentionClockCancellable: AnyCancellable?
    private var autoReapTimerCancellable: AnyCancellable?
    private var autoReapScheduledTask: Task<Void, Never>?
    private var autoReapInFlight = false
    private(set) var monitoredAgentStateEndpoints: Set<HolyTmuxAgentStateEndpoint> = []
    private var agentStateMonitorConfigurationGeneration: UInt64 = 0
    /// Latest producer-process evidence per session from the tmux monitor.
    /// Absent means unknown, which the indicator policy treats as lease-only.
    private var producerProcessAliveBySessionID: [UUID: Bool] = [:]
    private var producerLastOutputAtBySessionID: [UUID: Date] = [:]
    /// Pane ids of each session's tmux session in its latest register observation.
    private var agentStatePaneIDsBySessionID: [UUID: [String]] = [:]
    /// Equal-authority lifecycle values are uncertainty, not work. Preserve
    /// the first observed time so the static conflict glyph carries an age.
    private var agentStateConflictBySessionID: [UUID: HolyAgentStateConflictEvidence] = [:]
    /// Armed /loop wakeup fire times per session, from the
    /// @holy_watcher_v1 register. Feeds the static watcher eye only; never
    /// touches the indicator policy.
    private var watcherFireAtBySessionID: [UUID: Date] = [:]
    private var agentStateArrivalCancellable: AnyCancellable?
    private var draftLaunchGuardrailTask: Task<Void, Never>?
    private var selectedSessionReadTask: Task<Void, Never>?
    private var selectedSessionReadTaskKey: String?
    private var selectedSessionAttentionDwell = HolySessionAttentionDwell()
    private var pendingAgentNotificationEventIDs: [UUID: String] = [:]
    private var agentNotificationRetryEventIDs: [UUID: String] = [:]
    private var agentNotificationRetryAttempts: [UUID: Int] = [:]
    private var agentNotificationRetryNotBefore: [UUID: Date] = [:]
    private var agentNotificationRetryTasks: [UUID: Task<Void, Never>] = [:]
    /// Agent-alert retractions reach Notification Center only for
    /// identifiers this ledger knows may be pending or delivered.
    let agentNotificationLedger: HolyAgentNotificationLedger
    private var suppressAutomaticSelectionPersistence = false
    static let keepAwakeDefaultsKey = "HolyKeepAwakeWhileRemoteAttached"
    static let autoReapDoneWorkersDefaultsKey = "holy.workspace.autoReapDoneWorkers.v1"

    nonisolated static func readKeepAwakePreference(from defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: keepAwakeDefaultsKey) as? Bool ?? true
    }

    nonisolated static func readAutoReapPreference(from defaults: UserDefaults = .standard) -> Bool {
        if NSClassFromString("XCTestCase") != nil, defaults === UserDefaults.standard {
            return false
        }
        if let stored = defaults.object(forKey: autoReapDoneWorkersDefaultsKey) as? Bool {
            return stored
        }
        return NSClassFromString("XCTestCase") == nil
    }
    typealias LocalDiscovery = @Sendable (HolyRemoteHostRecord, @escaping HolyRemoteTmuxDiscoveryService.HostsProgress) async throws -> [HolyDiscoveredTmuxSession]
    private let localDiscovery: LocalDiscovery
    private let hostsSourceDefaults: UserDefaults
    private static let localSourceDefaultsKey = "HolyConnectionsLocalTmuxSource"
    var localTmuxSourceOverride: String? {
        hostsSourceDefaults.string(forKey: Self.localSourceDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
    }

    @discardableResult
    func setLocalTmuxSourceOverride(_ value: String) -> Bool {
        let source = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard source.isEmpty || HolyTmuxSource.isValid(source), !localTmuxDiscoveryBusy else { return false }
        hostsSourceDefaults.set(source.isEmpty ? nil : source, forKey: Self.localSourceDefaultsKey)
        forgetHostsRestoreState(of: hosts.removeScope(.local))
        return true
    }
    /// The Hosts read of one SSH connection. Production asks Host Link.
    typealias RemoteDiscovery = LocalDiscovery
    private let remoteDiscovery: RemoteDiscovery

    /// The store's own writes to the app database: saved hosts, launch
    /// profiles and tasks. Roster state is written by the supervisor's
    /// `saveWorkspace`. An isolated fixture replaces every one of them, so a
    /// refresh or an edit made under test can never reach a database.
    struct Repositories {
        var saveRemoteHosts: ([HolyRemoteHostRecord]) -> Void
        var saveLaunchProfiles: (HolyLaunchProfileState) -> Void
        var saveTasks: ([HolyExternalTaskRecord]) -> Void

        static var appDatabase: Repositories {
            .init(
                saveRemoteHosts: { HolyRemoteHostRepository.save($0) },
                saveLaunchProfiles: { HolyLaunchProfileRepository.save($0) },
                saveTasks: { HolyTaskRepository.save($0) }
            )
        }
    }
    private let repositories: Repositories
    private var rosterMembershipPublisher: HolyRosterMembershipPublisher?

    /// An explicitly supplied supervisor allows isolated lifecycle tests to
    /// exercise real roster mutations without restoring or polling live hosts.
    init(
        sessionSupervisor: HolySessionSupervisor,
        tmuxSessionKiller: @escaping (HolyTmuxLiveIdentity) async -> Result<HolyTmuxKillOutcome, HolyTmuxLifecycleFailure> = {
            await HolyTmuxLifecycleService.killVerified($0)
        },
        restoreStateDirectory: URL = HolyDatabasePaths.containerDirectory,
        detachedLivenessProbe: @escaping ([HolyRestoreLivenessLedger.LiveSession]) -> Set<UUID> = {
            HolyRestoreDetachedLiveness.stillRunningSourceIDs(of: $0)
        },
        agentNotificationLedger: HolyAgentNotificationLedger? = nil,
        localDiscovery: @escaping LocalDiscovery = { host, progress in
            try await HolyRemoteTmuxDiscoveryService.shared.discoverHostsSessions(
                for: host, usesSSH: false, onProgress: progress
            )
        },
        remoteDiscovery: @escaping RemoteDiscovery = { host, progress in
            try await HolyRemoteTmuxDiscoveryService.shared.discoverHostsSessions(
                for: host, usesSSH: true, onProgress: progress
            )
        },
        agentStateMonitor: HolyTmuxAgentStateMonitor = HolyTmuxAgentStateMonitor(),
        hostsRestore: HolyHostsRestoreDependencies = .production,
        restoreBatchResolver: any HolyRestoreBatchResolving = HolyArchiveRestoreResolver(),
        restoreTmuxController: any HolyRestoreTmuxControlling = HolyRestoreTmuxService(),
        restoreEnvironmentProbe: any HolyRestoreEnvironmentProbing = HolyRestoreEnvironmentProbe(),
        keepAwakeDefaults: UserDefaults = .standard,
        hostsSourceDefaults: UserDefaults = .standard,
        repositories: Repositories = .appDatabase
    ) {
        self.sessionSupervisor = sessionSupervisor
        self.tmuxSessionKiller = tmuxSessionKiller
        self.restoreStateDirectory = restoreStateDirectory
        self.detachedLivenessProbe = detachedLivenessProbe
        self.agentNotificationLedger = agentNotificationLedger ?? HolyAgentNotificationLedger()
        self.localDiscovery = localDiscovery
        self.hostsSourceDefaults = hostsSourceDefaults
        self.remoteDiscovery = remoteDiscovery
        self.agentStateMonitor = agentStateMonitor
        self.hostsRestore = hostsRestore
        self.restoreBatchResolver = restoreBatchResolver
        self.restoreTmuxController = restoreTmuxController
        self.restoreEnvironmentProbe = restoreEnvironmentProbe
        self.keepAwakeDefaults = keepAwakeDefaults
        self.keepAwakeWhileRemoteAttached = Self.readKeepAwakePreference(from: keepAwakeDefaults)
        self.autoReapDoneWorkers = Self.readAutoReapPreference(from: keepAwakeDefaults)
        self.repositories = repositories
        for notification in [
            NSApplication.didResignActiveNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didMiniaturizeNotification,
        ] {
            NotificationCenter.default.publisher(for: notification)
                .sink { [weak self] _ in self?.cancelSelectedSessionSeenMark() }
                .store(in: &cancellables)
        }
    }

    convenience init(ghostty: Ghostty.App, seedDefaultSession: Bool = true) {
        self.init(sessionSupervisor: HolySessionSupervisor(
            ghostty: ghostty,
            seedDefaultSession: seedDefaultSession
        ))
        // Agent alerts survive relaunch; learn which ones once, so focusing a
        // session can still retract a banner the previous run posted.
        let ledger = agentNotificationLedger
        Task { @MainActor in await ledger.seedFromCenter() }
        rosterMembershipPublisher = .production()
        restore()
        let coordinator = HolySessionRefreshCoordinator { [weak self] in
            self?.sessions ?? []
        }
        self.refreshCoordinator = coordinator
        coordinator.start()
        coordWakeConsumer.start()
        freshLead.track($sessions)

        NotificationCenter.default.publisher(for: .holyRemoteSessionPaneDied)
            .compactMap { $0.userInfo?["sessionID"] as? UUID }
            .sink { [weak self] sessionID in
                self?.scheduleRepair(sessionID: sessionID)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    // Re-evaluate the strict focus gate even when AppKit kept
                    // the same first responder while the app was backgrounded.
                    self.scheduleSelectedSessionSeenMark()
                    self.retryPendingAgentNotificationsAfterActivation()
                    self.scheduleObservedConverge()
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .holyClaudeUsageBridgeDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.startClaudeUsageMonitoringIfInstalled()
            }
            .store(in: &cancellables)
        startClaudeUsageMonitoringIfInstalled()
    }

    var selectedSession: HolySession? {
        guard let selectedSessionID else { return sessions.first }
        return sessions.first(where: { $0.id == selectedSessionID }) ?? sessions.first
    }

    var soloSession: HolySession? {
        guard let soloSessionID else { return nil }
        return session(withID: soloSessionID)
    }

    var visiblePaneLayoutKind: HolyPaneLayoutKind {
        soloSession == nil ? normalizedPaneLayout.kind : .single
    }

    var isShowingLinkedSplit: Bool {
        soloSession == nil && normalizedPaneLayout.kind.isSplit
    }

    var visiblePaneSlots: [HolySession?] {
        if let soloSession {
            return [soloSession]
        }

        let layout = normalizedPaneLayout
        return layout.renderedSlotSessionIDs.map { sessionID in
            sessionID.flatMap(session(withID:))
        }
    }

    var visiblePaneSessions: [HolySession] {
        visiblePaneSlots.compactMap(\.self)
    }

    var normalizedPaneLayout: HolyPaneLayout {
        paneLayoutMemoEntry().layout
    }

    var paneLabelsBySessionID: [UUID: String] {
        paneLayoutMemoEntry().labels
    }

    var paneSlotsBySessionID: [UUID: Int] {
        guard normalizedPaneLayout.kind.isSplit else { return [:] }

        return Dictionary(
            uniqueKeysWithValues: normalizedPaneLayout.sessionIDs.compactMap { id in
                normalizedPaneLayout.slot(for: id).map { (id, $0) }
            }
        )
    }

    /// Memoized normalized pane layout + per-session labels.
    ///
    /// Both values are O(sessions) to derive and were previously recomputed for
    /// every roster row on every layout pass: O(rows²) per frame, which froze
    /// the main thread while scrolling a large roster. They only change when the
    /// session id list, the pane layout, or the selection changes, so cache them
    /// keyed on exactly those inputs and rebuild only when one of them moves.
    private func paneLayoutMemoEntry() -> (layout: HolyPaneLayout, labels: [UUID: String]) {
        let key = PaneLayoutMemoKey(
            sessionIDs: sessions.map(\.id),
            paneLayout: paneLayout,
            selectedSessionID: selectedSessionID
        )

        if let memo = paneLayoutMemo, memo.key == key {
            return (memo.layout, memo.labels)
        }

        let layout = paneLayout.normalized(
            availableSessionIDs: key.sessionIDs,
            selectedSessionID: selectedSessionID
        )
        let labels = Dictionary(
            uniqueKeysWithValues: layout.sessionIDs.compactMap { id in
                layout.label(for: id).map { (id, $0) }
            }
        )

        paneLayoutMemo = (key, layout, labels)
        return (layout, labels)
    }

    var selectedArchivedSession: HolyArchivedSession? {
        guard let selectedArchivedSessionID else { return archivedSessions.first }
        return archivedSessions.first(where: { $0.id == selectedArchivedSessionID }) ?? archivedSessions.first
    }

    var selectedTask: HolyExternalTaskRecord? {
        guard let selectedTaskID else { return externalTasks.first }
        return externalTasks.first(where: { $0.id == selectedTaskID }) ?? externalTasks.first
    }

    var selectedRemoteHost: HolyRemoteHostRecord? {
        guard let selectedRemoteHostID else { return remoteHosts.first }
        return remoteHosts.first(where: { $0.id == selectedRemoteHostID }) ?? remoteHosts.first
    }

    var defaultLaunchProfile: HolyLaunchProfile? {
        guard let defaultLaunchProfileID else { return launchProfiles.first }
        return launchProfiles.first(where: { $0.id == defaultLaunchProfileID }) ?? launchProfiles.first
    }

    var defaultLaunchProfileName: String {
        defaultLaunchProfile?.name ?? "Local Mac"
    }

    var localMachineDisplayName: String {
        HolyLocalMachineIdentity.current.displayName
    }

    var supportedHarnesses: [HolyHarnessDescriptor] {
        HolyHarnessCatalog.all
    }

    var sessionCountText: String {
        "\(sessions.count) session" + (sessions.count == 1 ? "" : "s")
    }

    var conflictCountText: String {
        let count = coordinationBySessionID.values.filter(\.hasBlockingConflict).count
        return count == 1 ? "1 collision" : "\(count) collisions"
    }

    var archiveCountText: String {
        let count = archivedSessions.count
        return count == 1 ? "1 archived" : "\(count) archived"
    }

    var taskCountText: String {
        let count = externalTasks.count
        return count == 1 ? "1 task" : "\(count) tasks"
    }

    func coordination(for session: HolySession) -> HolySessionCoordination {
        coordinationBySessionID[session.id] ?? .empty
    }

    func attentionPresentation(for session: HolySession) -> HolySessionAttentionPresentation {
        attentionPresentation(for: session, coordination: coordination(for: session))
    }

    /// Coord wake delivery state for the context panel; nil before the first poll.
    func coordWakeStatus(for session: HolySession) -> HolyCoordWakeSessionStatus? {
        coordWakeConsumer.status(for: session.id)
    }

    /// The names coord may record as a local worker's host. Coord writes
    /// `socket.gethostname()`, the kernel's own host name, so that exact value
    /// comes first; the resolver's names follow, and they can be wrong or
    /// change with the network (this machine has answered with another
    /// machine's name).
    static func localDeliveryHostNames() -> [String] {
        var buffer = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        let kernelName = gethostname(&buffer, buffer.count) == 0 ? String(cString: buffer) : ""
        var names = [kernelName, ProcessInfo.processInfo.hostName] + Host.current().names
        names += names.compactMap { $0.hasSuffix(".local") ? String($0.dropLast(6)) : nil }
        return Array(Set(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }))
    }

    /// Everything the wake consumer reads about the roster: identity, lifecycle
    /// registers, process evidence and the board each session works in. No
    /// screen text and no selection state cross this boundary.
    func coordWakeFacts() -> [HolyCoordWakeSessionFacts] {
        sessions.compactMap { session in
            guard session.displayRuntime != .shell else { return nil }
            let launchSpec = session.record.launchSpec
            guard launchSpec.tmux?.normalized.sessionName?.isEmpty == false else { return nil }
            let envelope = session.agentStateEnvelope
            let evidence = HolyCoordWakeSessionEvidence(
                runtime: session.displayRuntime,
                lifecycle: envelope?.lifecycle,
                lifecycleOccurredAt: envelope?.occurredAt,
                lifecycleReasonCode: envelope?.reasonCode,
                lifecycleSource: envelope?.source,
                processExited: session.surfaceView.processProvablyExited,
                producerProcessAlive: producerProcessAliveBySessionID[session.id],
                harnessSessionID: session.harnessSessionID,
                paneIDs: agentStatePaneIDsBySessionID[session.id] ?? [],
                transportIssue: launchSpec.transport.normalized.isRemote ? session.remoteAttachmentIssue : nil
            )
            let boardRoot = session.ownership.repositoryRoot
                ?? launchSpec.workspace?.repositoryRoot
                ?? session.workingDirectory
            return HolyCoordWakeSessionFacts(sessionID: session.id, launchSpec: launchSpec, evidence: evidence,
                                             boardRoot: boardRoot)
        }
    }

    /// When this session's armed /loop wakeup will fire, if any.
    func watcherFireAt(for session: HolySession) -> Date? {
        watcherFireAtBySessionID[session.id]
    }

    func session(withID id: UUID) -> HolySession? {
        sessions.first(where: { $0.id == id })
    }

    func selectSession(_ sessionID: UUID) {
        selectedSessionID = sessionID
        if soloSessionID == nil,
           let slot = normalizedPaneLayout.slot(for: sessionID) {
            focusedPaneSlot = slot
        }
    }

    /// Selection is navigation state, not proof that the user saw new output.
    /// The focused surface reports this only after AppKit has actually focused
    /// it in an active, visible key window.
    func sessionSurfaceDidReceiveUserFocus(_ sessionID: UUID) {
        clearUnreadAttentionIfNeeded(for: sessionID)
    }

    func sessionSurfaceDidLoseUserFocus() {
        cancelSelectedSessionSeenMark()
    }

    func handleRosterSelect(_ sessionID: UUID) {
        if let clicked = session(withID: sessionID), clicked.paneAttachmentQueued {
            clicked.markForegroundPaneLaunch()
            Task { await clicked.promotePaneLaunch() }
        }
        selectSession(sessionID)

        let layout = normalizedPaneLayout
        if layout.kind.isSplit,
           let slot = layout.slot(for: sessionID) {
            enterSplit(focusedSlot: slot)
        } else if layout.kind.isSplit {
            soloSessionID = sessionID
            focusedPaneSlot = nil
        } else {
            soloSessionID = nil
            focusedPaneSlot = nil
            paneLayout = HolyPaneLayout(kind: .single, sessionIDs: [sessionID])
        }
    }

    @discardableResult
    func cycleSelectedSession(_ direction: HolySessionCycleDirection) -> Bool {
        let orderedSessions = HolySessionRosterOrdering.orderedSessions(sessions)
        guard orderedSessions.count > 1 else { return false }

        let selectedIndex = selectedSessionID.flatMap { selectedID in
            orderedSessions.firstIndex { $0.id == selectedID }
        }

        let nextIndex: Int
        if let selectedIndex {
            switch direction {
            case .next:
                nextIndex = (selectedIndex + 1) % orderedSessions.count
            case .previous:
                nextIndex = (selectedIndex - 1 + orderedSessions.count) % orderedSessions.count
            }
        } else {
            nextIndex = direction == .next ? 0 : orderedSessions.count - 1
        }

        handleRosterSelect(orderedSessions[nextIndex].id)
        return true
    }

    func showSinglePane() {
        let selectedID = selectedSession?.id ?? sessions.first?.id
        if normalizedPaneLayout.kind.isSplit,
           let selectedID {
            soloSessionID = selectedID
            focusedPaneSlot = nil
        } else {
            paneLayout = .init(kind: .single, sessionIDs: selectedID.map { [$0] } ?? [])
            soloSessionID = nil
            focusedPaneSlot = nil
        }
    }

    func splitPaneRight(
        cloning baseConfig: Ghostty.SurfaceConfiguration? = nil,
        from sourceSessionID: UUID? = nil
    ) {
        applyPaneLayout(
            kind: .splitRight,
            sourceSessionID: sourceSessionID,
            cloneConfig: baseConfig
        )
    }

    func splitPaneDown(
        cloning baseConfig: Ghostty.SurfaceConfiguration? = nil,
        from sourceSessionID: UUID? = nil
    ) {
        applyPaneLayout(
            kind: .splitDown,
            sourceSessionID: sourceSessionID,
            cloneConfig: baseConfig
        )
    }

    func showTriplePaneLayout() {
        applyPaneLayout(kind: .triple)
    }

    func showQuadPaneLayout() {
        applyPaneLayout(kind: .quad)
    }

    func assignCurrentSessionToSlot(_ slot: Int) {
        guard let selectedSessionID else { return }
        assignSession(selectedSessionID, toSlot: slot)
    }

    func assignSession(_ sessionID: UUID, toSlot slot: Int) {
        guard sessions.contains(where: { $0.id == sessionID }),
              (1...HolyPaneLayout.maxSlotCount).contains(slot) else {
            return
        }

        selectedSessionID = sessionID
        paneLayout = normalizedPaneLayout
            .assigning(sessionID, toSlot: slot)
            .normalized(
                availableSessionIDs: sessions.map(\.id),
                selectedSessionID: sessionID
            )
        soloSessionID = nil
        focusedPaneSlot = slot
        clearUnreadAttentionIfNeeded(for: sessionID)
    }

    func removeFromLinkage(_ sessionID: UUID) {
        guard normalizedPaneLayout.slot(for: sessionID) != nil else { return }

        let shouldSoloRemovedSession = selectedSessionID == sessionID || soloSessionID == sessionID
        paneLayout = normalizedPaneLayout
            .removingSession(sessionID)
            .normalized(
                availableSessionIDs: sessions.map(\.id),
                selectedSessionID: selectedSessionID,
                fillsEmptySlots: false
            )

        if shouldSoloRemovedSession,
           sessions.contains(where: { $0.id == sessionID }) {
            soloSessionID = sessionID
            focusedPaneSlot = nil
        } else if focusedPaneSlot.flatMap({ paneLayout.sessionID(atSlot: $0) }) == nil {
            focusedPaneSlot = paneLayout.highestOccupiedSlot
        }
    }

    func breakLinkage() {
        let selectedID = selectedSession?.id ?? sessions.first?.id
        paneLayout = HolyPaneLayout(kind: .single, sessionIDs: selectedID.map { [$0] } ?? [])
        soloSessionID = nil
        focusedPaneSlot = nil
    }

    func maximize(_ sessionID: UUID) {
        guard normalizedPaneLayout.slot(for: sessionID) != nil,
              sessions.contains(where: { $0.id == sessionID }) else {
            return
        }

        selectedSessionID = sessionID
        soloSessionID = sessionID
        focusedPaneSlot = nil
        clearUnreadAttentionIfNeeded(for: sessionID)
    }

    func togglePaneZoom(_ sessionID: UUID) {
        guard let slot = normalizedPaneLayout.slot(for: sessionID) else { return }

        if soloSessionID == sessionID {
            enterSplit(focusedSlot: slot)
        } else {
            maximize(sessionID)
        }
    }

    func enterSplit(focusedSlot: Int? = nil) {
        guard normalizedPaneLayout.kind.isSplit else { return }
        soloSessionID = nil

        if let focusedSlot,
           let focusedSessionID = normalizedPaneLayout.sessionID(atSlot: focusedSlot) {
            selectedSessionID = focusedSessionID
            self.focusedPaneSlot = focusedSlot
            clearUnreadAttentionIfNeeded(for: focusedSessionID)
        } else if let selectedSessionID,
                  let slot = normalizedPaneLayout.slot(for: selectedSessionID) {
            self.focusedPaneSlot = slot
        } else if let firstSessionID = normalizedPaneLayout.sessionIDs.first,
                  let slot = normalizedPaneLayout.slot(for: firstSessionID) {
            selectedSessionID = firstSessionID
            self.focusedPaneSlot = slot
            clearUnreadAttentionIfNeeded(for: firstSessionID)
        }
    }

    func restore() {
        let launchStartedAt = Date()
        let restoration = sessionSupervisor.restoreWorkspace()
        applySessionStoreState(restoration.state)
        // Freshness keyed on reality: what the previous run last
        // saw live, against the kernel's boot identity, corrects whatever
        // the sweep could not see. Persisted by the launch persist below.
        reconcileRestoreFreshnessAtLaunch(launchStartedAt: launchStartedAt)
        loadTasks()
        loadRemoteHosts()
        loadLaunchProfiles()
        refreshLocalTmuxSessions()
        refreshActiveRemoteTmuxSessionMetadata()
        startActiveTmuxMetadataRefresh()
        startAttentionClock()
        startAutoReapMonitor()
        persist(pendingEvents: restoration.pendingEvents)
        convergeRoster(reason: .launch)
    }

    @discardableResult
    func createSession(
        with launchSpec: HolySessionLaunchSpec,
        origin: HolySessionEventOrigin = .directLaunch,
        sourceTemplateID: UUID? = nil,
        relaunchedFrom archivedSession: HolyArchivedSession? = nil
    ) -> HolySession? {
        if shouldBootstrapDefaultTmuxServer(for: launchSpec) {
            HolyLocalTmuxDefaults.ensureDefaultServerStartedIfNeeded()
        }

        if let existingRemoteSession = prepareRemoteTmuxLaunch(for: launchSpec) {
            return existingRemoteSession
        }

        guard let result = sessionSupervisor.createSession(
            with: launchSpec,
            in: currentSessionStoreState,
            origin: origin,
            sourceTemplateID: sourceTemplateID,
            relaunchedFrom: archivedSession,
            userAction: origin == .directLaunch
        ) else {
            return nil
        }

        let previousSelectedSessionID = selectedSessionID
        applySessionStoreState(result.state)
        if normalizedPaneLayout.kind.isSplit {
            soloSessionID = result.sessionID
            focusedPaneSlot = nil
        }
        composerBusy = false
        composerErrorMessage = nil
        launchSheetPresented = false
        launchSheetErrorMessage = nil
        draftLaunchGuardrail = .clear
        draftOwnershipPreview = nil
        draft = .init()
        var pendingEvents = result.pendingEvents
        pendingEvents.append(contentsOf: selectionEvents(from: previousSelectedSessionID, to: result.sessionID))
        persist(pendingEvents: pendingEvents)
        return sessions.first(where: { $0.id == result.sessionID })
    }

    @discardableResult
    func createSession(from baseConfig: Ghostty.SurfaceConfiguration?) -> HolySession? {
        let launchSpec: HolySessionLaunchSpec
        if let baseConfig {
            var spec = HolySessionLaunchSpec(config: baseConfig, fallbackTitle: nextShellTitle())
            spec.tmux = .holyManagedDefault
            if spec.workingDirectory == nil {
                spec.workingDirectory = contextualWorkingDirectory
            }
            launchSpec = spec
        } else {
            launchSpec = newDefaultLaunchProfileSpec()
        }

        return createSession(
            with: launchSpec,
            origin: baseConfig == nil ? .directLaunch : .surfaceClone
        )
    }

    /// Detach: the row leaves the window and tmux keeps running the session.
    func close(_ session: HolySession) {
        recordDetachedWhileLive([session])
        archive(session, selecting: rosterSuccessorIfSelected(session.id), waitForDisk: false)
    }

    func detachAllSessions() {
        guard !sessions.isEmpty else { return }
        Self.attentionDebugLogger.error(
            "lifecycle: detachAllSessions (Clear) archiving \(self.sessions.count) sessions"
        )
        recordDetachedWhileLive(sessions)

        let previousSelectedSessionID = selectedSessionID
        var nextState = currentSessionStoreState
        var pendingEvents: [HolySessionEventDraft] = []

        for session in sessions.reversed() {
            let result = sessionSupervisor.archive(session, in: nextState)
            nextState = result.state
            pendingEvents.append(contentsOf: result.pendingEvents)
        }

        nextState.selectedSessionID = nil
        applySessionStoreState(nextState)
        Self.attentionDebugLogger.error("lifecycle: detachAllSessions (Clear) applied empty roster")
        pendingEvents.append(contentsOf: selectionEvents(from: previousSelectedSessionID, to: selectedSessionID))
        persist(pendingEvents: pendingEvents)
    }

    func canReattachSession(_ session: HolySession) -> Bool {
        !session.paneAttachmentQueued && Self.canReattachLaunchSpec(session.record.launchSpec)
    }

    nonisolated private static func canReattachLaunchSpec(_ launchSpec: HolySessionLaunchSpec) -> Bool {
        HolyLocalTmuxSessionKey(launchSpec: launchSpec) != nil
            || HolyRemoteTmuxSessionKey(launchSpec: launchSpec) != nil
    }

    private func updatePowerAssertion() {
        let hasRemoteSessions = sessions.contains {
            HolyRemoteTmuxSessionKey(launchSpec: $0.record.launchSpec) != nil
        }
        powerAssertionManager.setActive(keepAwakeWhileRemoteAttached && hasRemoteSessions)
    }

    func reattach(_ session: HolySession) {
        Task {
            _ = await repairAttachment(sessionID: session.id, userAction: true)
        }
    }

    private func repairAttachment(
        sessionID: UUID,
        remoteEvidence: HolyHostLinkEvidence? = nil,
        userAction: Bool = false
    ) async -> Bool {
        guard let session = sessions.first(where: { $0.id == sessionID }),
              canReattachSession(session) else { return false }
        if session.record.launchSpec.tmux?.pendingCreateID != nil {
            await prepareRemoteCreation(sessionID: sessionID)
            return sessions.first(where: { $0.id == sessionID })?.awaitsRemoteObservation == false
        }
        if session.awaitsRemoteObservation, remoteEvidence == nil {
            repairBackoff.resetAll()
            convergeRoster(reason: .wake)
            return false
        }
        if session.record.launchSpec.transport.isRemote {
            do {
                try HolyHostLinkOperationsAdapter.ensurePersisted(session.record) { persist() }
            } catch {
                session.remoteAttachmentIssue = error.localizedDescription
                return false
            }
        }
        let intendedSpec = session.record.launchSpec
        if !session.awaitsRemoteObservation, !session.isRemoteViewerHibernated, intendedSpec.transport.isRemote {
            do {
                // A planned zombie repair can become unnecessary while Sync
                // awaits another row. Recheck this viewer, not fleet metadata.
                if remoteEvidence != nil, !session.surfaceView.processExited,
                   let route = intendedSpec.transport.sshDestination,
                   let identity = intendedSpec.tmux?.observedIdentity,
                   try await HolyHostLinkHostsAdapter.routes.inspectViewer(route: route, identity: identity,
                       viewer: session.viewerID)["status"] == "attached",
                   sessions.contains(where: { $0 === session && $0.record.launchSpec == intendedSpec }) { return true }
                try await HolyHostLinkOperationsAdapter.detachViewer(
                    intendedSpec, viewerID: session.viewerID, budgetMilliseconds: 12_000
                )
            } catch {
                session.remoteAttachmentIssue = "Could not safely detach this terminal: \(error.localizedDescription)"
                if HolyRepairBackoff.canRetry(error) {
                    scheduleRepair(sessionID: sessionID)
                }
                return false
            }
        }
        if let remoteEvidence {
            guard await HolyHostLinkHostsAdapter.routes.isCurrent(remoteEvidence, scope: session.record.launchSpec.tmux?.socketName ?? "default") else { return false }
        }
        let presentedIDs = currentPresentedSessionIDs()
        let isForeground = presentedIDs.contains(sessionID)
        let shouldHibernate = !userAction
            && session.awaitsRemoteObservation
            && intendedSpec.transport.isRemote
            && intendedSpec.tmux != nil
            && !isForeground
            && !warmEligibleRemoteSessionIDs(presentedIDs: presentedIDs).contains(sessionID)
        guard let currentSession = sessions.first(where: { $0.id == sessionID }),
              currentSession.record.launchSpec.transport == intendedSpec.transport,
              currentSession.record.launchSpec.tmux == intendedSpec.tmux,
              let result = sessionSupervisor.reattach(
                currentSession,
                in: currentSessionStoreState,
                userAction: userAction,
                hibernateRemoteViewer: shouldHibernate,
                foreground: isForeground || userAction
              ),
              let replacement = result.state.sessions.first(where: { $0.id == sessionID }),
              replacement.isRemoteViewerHibernated || replacement.paneAttachmentQueued || replacement.surfaceView.surface != nil else {
            return false
        }
        applySessionStoreState(result.state)
        persist(pendingEvents: result.pendingEvents)
        return true
    }

    private func scheduleRepair(sessionID: UUID) {
        guard repairTasks[sessionID] == nil, let delay = repairBackoff.nextDelay(for: sessionID) else { return }

        repairTasks[sessionID] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self else { return }
            self.repairTasks[sessionID] = nil
            guard let session = self.sessions.first(where: { $0.id == sessionID }),
                  !session.isRemoteViewerHibernated,
                  session.surfaceView.processExited, self.canReattachSession(session) else { return }
            _ = await self.repairAttachment(sessionID: sessionID)
        }
    }

    func convergeOnSystemWake() {
        repairBackoff.resetAll()
        convergeRoster(reason: .wake)
    }

    static func shouldStartConverge(
        now: Date,
        lastStartedAt: Date?,
        isRunning: Bool,
        reason: HolyConvergeReason
    ) -> Bool {
        if isRunning { return false }
        if reason == .launch || reason == .observation { return true }
        guard let lastStartedAt else { return true }
        return now.timeIntervalSince(lastStartedAt) >= 10
    }

    /// Coalesce a dispatch burst or repeated activation into one existing
    /// converge pass. An in-flight pass retains one follow-up, never overlaps.
    private func scheduleObservedConverge() {
        guard observedConvergeTask == nil else { return }
        observedConvergeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            self.observedConvergeTask = nil
            if self.isConverging {
                self.observedConvergePending = true
            } else {
                self.convergeRoster(reason: .observation)
            }
        }
    }

    /// Admit a local inventory only while its previous kernel owner is gone
    /// or still owns the socket. The warning also gates reachability/publication.
    nonisolated static func localConvergeWarning(
        socketName: String?, observedPID: Int32?, tracker: inout HolyLocalTmuxServerIncarnationTracker,
        roster: [UUID: HolySessionLaunchSpec], protectedSessionIDs: inout Set<UUID>
    ) -> String? {
        let observation = tracker.observe(socketName: socketName, observedPID: observedPID)
        guard let warning = observation.warning(socketName: socketName) else { return nil }
        protectedSessionIDs.formUnion(roster.compactMap { id, spec in
            guard !spec.transport.isRemote, let tmux = spec.tmux,
                  (tmux.normalized.socketName ?? "default") == (socketName ?? "default") else { return nil }
            return id
        })
        return warning
    }

    func updateLocalConvergeFailure(_ failure: String?) {
        // Hosts may retain its own progress/error. Clear only the failure this
        // converge path owns, even when publication leaves that inventory alone.
        if failure != nil || hosts.activity(for: .local).error == localConvergeFailure {
            hosts.updateActivity(for: .local) { $0.error = failure }
        }
        localConvergeFailure = failure
    }

    func convergeRoster(reason: HolyConvergeReason) {
        guard Self.shouldStartConverge(
            now: Date(),
            lastStartedAt: lastConvergeStartedAt,
            isRunning: isConverging,
            reason: reason
        ) else { return }

        isConverging = true
        lastConvergeStartedAt = Date()
        // This sweep answers every observation made so far, including one
        // still waiting out its debounce. Only a later one earns a follow-up.
        observedConvergeTask?.cancel()
        observedConvergeTask = nil
        observedWorkerGate.beginSweep(reconsideringSettled: reason != .observation)

        // Keep incomplete legacy specs intact until the live inventory exists.
        // Building identity here would re-realize a missing name and recreate
        // the phantom-target bug. The task below resolves each snapshot only
        // against sessions discovery actually observed.
        let rosterSnapshots = sessions.map { session in
            HolyConvergeRosterSnapshot(
                sessionID: session.id,
                launchSpec: session.record.launchSpec,
                title: session.title,
                localProcessExited: session.awaitsRemoteObservation || (!session.paneAttachmentQueued
                    && !session.isRemoteViewerHibernated
                    && session.remoteAttachmentIssue == nil && session.surfaceView.processExited)
            )
        }
        let archivedSnapshots = archivedSessions

        // Hosts to sweep: every saved remote host plus hosts inferable from
        // live roster records (covers sessions on unsaved hosts).
        var hostsByKey: [String: HolyRemoteHostRecord] = [:]
        for host in remoteHosts + activeRemoteTmuxDiscoveryHosts() {
            let normalized = host.normalized()
            let key = Self.convergeHostKey(
                destination: normalized.sshDestination,
                socketName: normalized.tmuxSocketName?.nilIfBlank
            )
            if hostsByKey[key] == nil { hostsByKey[key] = host }
        }
        // A roster attached only to -L holy still has workers on default.
        // This is another scope on the same owned Host Link, not another SSH.
        for host in activeRemoteTmuxDiscoveryHosts() {
            let normalized = host.normalized()
            let key = Self.convergeHostKey(destination: normalized.sshDestination, socketName: nil)
            if hostsByKey[key] == nil {
                hostsByKey[key] = remoteDiscoveryHost(destination: normalized.sshDestination,
                    label: normalized.label, socketName: nil)
            }
        }
        for archived in archivedSnapshots {
            let spec = archived.record.launchSpec
            guard spec.transport.kind == .ssh,
                  spec.tmux != nil,
                  let destination = spec.transport.normalized.sshDestination?.nilIfBlank else {
                continue
            }

            let socketName = spec.tmux?.normalized.socketName?.nilIfBlank
            let host = remoteDiscoveryHost(
                destination: destination,
                label: spec.transport.hostLabel,
                socketName: socketName
            )
            let key = Self.convergeHostKey(destination: destination, socketName: socketName)
            if hostsByKey[key] == nil { hostsByKey[key] = host }
        }
        let remoteSweep = hostsByKey

        Task { [weak self] in
            var discoveredEntries: [HolyConvergeDiscoveredEntry] = []
            var reachable: Set<String> = []
            var discoveredByMatchKey: [String: (session: HolyDiscoveredTmuxSession, host: HolyRemoteHostRecord?)] = [:]
            var successfulRemoteHostIDs: Set<UUID> = []
            var completedRemoteScopes: [UUID: Set<String>] = [:]
            var completedLocalScopes: Set<String> = []
            var unreachableHosts: [String] = []
            var remoteFailures: [UUID: String] = [:]
            var remoteEvidence: [String: HolyHostLinkEvidence] = [:]
            var protectedSessionIDs: Set<UUID> = []
            var localFailures: [String] = []

            do {
                try await HolyHostLinkHostsAdapter.shared.retainEvidence(for: Array(remoteSweep.values))
            } catch {
                unreachableHosts.append("Remote demand could not be reconciled: \(error.localizedDescription)")
            }

            await withTaskGroup(of: (HolyRemoteHostRecord?, [HolyDiscoveredTmuxSession]?, HolyHostLinkEvidence?, String?, [String?]).self) { group in
                // Every process is bounded. Local inspections are incremental;
                // a healthy fleet may take longer than one process deadline.
                // A failed sweep preserves its roster and is named in the report.
                let timeout = Self.convergeDiscoveryTimeoutSeconds
                for host in remoteSweep.values {
                    group.addTask {
                        let sockets = HolyRemoteTmuxDiscoveryService.shared.probedSocketNames(for: host)
                        do {
                            let evidence = try await HolyHostLinkHostsAdapter.shared.evidence(host: host, timeout: timeout)
                            let scopes = sockets.map { $0 ?? "default" }
                            let panes = evidence.completePanes.filter { scopes.contains($0.identity.socket) }
                            let sessions = HolyHostLinkHostsAdapter.sessions(panes, host: host.normalized())
                            let failures = scopes.compactMap { scope -> String? in
                                guard !evidence.completeScopes.contains(scope) else { return nil }
                                return "\(scope): \(evidence.snapshot.coverage[scope]?.reason ?? "not observed")"
                            }
                            return (host, sessions, evidence, failures.isEmpty ? nil : failures.joined(separator: "; "), sockets)
                        } catch {
                            return (host, nil, nil, error.localizedDescription, sockets)
                        }
                    }
                }
                for socket in HolyRemoteTmuxDiscoveryService.shared.localProbedSocketNames {
                  group.addTask {
                    do {
                        let sessions = try await HolyRemoteTmuxDiscoveryService.shared.discoverLocalSessionsThrowing(
                            hostID: UUID(),
                            hostLabel: "This Mac",
                            tmuxSocketName: socket ?? "default",
                            timeout: timeout,
                            includeHiddenSessions: true
                        )
                        return (nil, sessions, nil, nil, [socket])
                    } catch {
                        return (nil, nil, nil, error.localizedDescription, [socket])
                    }
                  }
                }

                for await (host, result, evidence, error, probedSockets) in group {
                    if let host, let error { remoteFailures[host.id] = error }
                    if host == nil, let self {
                        let socket = probedSockets.first ?? nil
                        if let warning = Self.localConvergeWarning(
                            socketName: socket, observedPID: result?.first?.serverPID, tracker: &self.localTmuxServerIncarnations,
                            roster: Dictionary(uniqueKeysWithValues: rosterSnapshots.map { ($0.sessionID, $0.launchSpec) }),
                            protectedSessionIDs: &protectedSessionIDs
                        ) {
                            localFailures.append(warning)
                            unreachableHosts.append(warning)
                            continue
                        }
                        if let error { localFailures.append("This Mac (\(socket ?? "default")): \(error)") }
                    }
                    guard let sessions = result else {
                        unreachableHosts.append("\(host?.displayTitle ?? "This Mac"): \(error ?? "Discovery unavailable")")
                        continue
                    }
                    if let error { unreachableHosts.append("\(host?.displayTitle ?? "This Mac"): \(error)") }
                    if let host, let evidence {
                        let completed = evidence.completeScopes.intersection(probedSockets.map { $0 ?? "default" })
                        completedRemoteScopes[host.id] = completed
                        if !completed.isEmpty { successfulRemoteHostIDs.insert(host.id) }
                    } else if host == nil {
                        completedLocalScopes.formUnion(probedSockets.map { $0 ?? "default" })
                    }

                    // Reachability = probe coverage, not the sockets we happened
                    // to find sessions on. A vanished session may only be
                    // archived when discovery actually inspected its socket
                    // namespace, so mark reachable every socket the service
                    // probes on this host. The probe list is owned by the
                    // discovery service (single source of truth).
                    let reachableDestination = host?.normalized().sshDestination ?? "local"
                    for socketName in probedSockets {
                        let key = Self.convergeHostKey(destination: reachableDestination, socketName: socketName)
                        if let evidence {
                            remoteEvidence[key] = evidence
                            guard evidence.completeScopes.contains(socketName ?? "default") else { continue }
                        }
                        reachable.insert(key)
                    }

                    for discovered in sessions {
                        // Key the discovered entry from the SESSION's own socket
                        // (mirrors the roster snapshot). Keying from the sweep
                        // host's recorded socket would let a live "holy"-socket
                        // session look "new" and get duplicated.
                        let entryHostKey = Self.convergeHostKey(
                            destination: host == nil ? "local" : discovered.hostDestination,
                            socketName: discovered.tmuxSocketName
                        )
                        let matchKey = Self.convergeMatchKey(hostKey: entryHostKey, sessionName: discovered.sessionName)
                        discoveredEntries.append(HolyConvergeDiscoveredEntry(
                            matchKey: matchKey,
                            hostKey: entryHostKey,
                            attachedClientCount: discovered.attachedClientCount
                        ))
                        if discoveredByMatchKey[matchKey] == nil {
                            discoveredByMatchKey[matchKey] = (discovered, host)
                        }
                    }
                }
            }

            let allDiscoveredSessions = discoveredByMatchKey.values.map(\.session)
            let activeMatches = HolyTmuxIdentityResolver.resolveOneToOne(
                launchSpecsByID: Dictionary(
                    uniqueKeysWithValues: rosterSnapshots.map { ($0.sessionID, $0.launchSpec) }
                ),
                among: allDiscoveredSessions
            )
            var reconciledIdentityBySessionID: [UUID: HolyDiscoveredTmuxSession] = [:]
            var unresolvedRosterSnapshots: [HolyConvergeRosterSnapshot] = []
            let rosterEntries = rosterSnapshots.map { snapshot -> HolyConvergeRosterEntry in
                guard let discovered = activeMatches[snapshot.sessionID] else {
                    if snapshot.launchSpec.tmux != nil {
                        unresolvedRosterSnapshots.append(snapshot)
                    }
                    return Self.storedConvergeRosterEntry(snapshot)
                }

                let destination = snapshot.launchSpec.transport.isRemote
                    ? discovered.hostDestination
                    : "local"
                reconciledIdentityBySessionID[snapshot.sessionID] = discovered
                return Self.convergeRosterEntry(
                    sessionID: snapshot.sessionID,
                    destination: destination,
                    socketName: discovered.tmuxSocketName,
                    sessionName: discovered.sessionName,
                    couldBeHidden: false,
                    localProcessExited: snapshot.localProcessExited
                )
            }

            // Positive membership and absence have different proof requirements.
            // Saved legacy names can bind to a unique live session, but cannot
            // authorize removal until an exact incarnation has been observed.
            for stored in rosterSnapshots where stored.launchSpec.transport.isRemote {
                guard let tmux = stored.launchSpec.tmux,
                      let route = stored.launchSpec.transport.normalized.sshDestination else {
                    protectedSessionIDs.insert(stored.sessionID); continue
                }
                let candidate = activeMatches[stored.sessionID]?.liveIdentity
                let scope = tmux.observedIdentity?.socket ?? candidate?.socket ?? tmux.socketName ?? "default"
                let key = Self.convergeHostKey(destination: route, socketName: activeMatches[stored.sessionID]?.tmuxSocketName ?? tmux.socketName)
                let requiredScopes = tmux.observedIdentity == nil && tmux.socketName == nil
                    ? ["default", HolySessionTmuxSpec.defaultSocketName] : [scope]
                guard let evidence = remoteEvidence[key],
                      await HolyHostLinkHostsAdapter.routes.isCurrent(evidence, scopes: requiredScopes) else {
                    protectedSessionIDs.insert(stored.sessionID); continue
                }
                if case .unknown = HolySessionSupervisor.remotePresence(launchSpec: stored.launchSpec, evidence: evidence, resolvedIdentity: candidate) {
                    protectedSessionIDs.insert(stored.sessionID)
                }
            }
            let activeMatchKeys = Set(rosterEntries.compactMap(\.matchKey))
            var protectedArchiveIDs: Set<UUID> = []
            var archivedCandidatesByMatchKey: [String: [(archive: HolyArchivedSession, discovered: HolyDiscoveredTmuxSession)]] = [:]
            for archived in archivedSnapshots {
                let resolution = HolyTmuxIdentityResolver.resolve(
                    launchSpec: archived.record.launchSpec,
                    among: allDiscoveredSessions
                )
                guard case let .matched(discovered) = resolution else {
                    if resolution == .ambiguous,
                       allDiscoveredSessions.contains(where: {
                           HolyTmuxIdentityResolver.couldRefer(
                               launchSpec: archived.record.launchSpec,
                               to: $0
                           )
                       }) {
                        // Ambiguity blocks adoption, but it is still positive
                        // evidence that this archive may reference a live
                        // session. Keep it until identity becomes unique.
                        protectedArchiveIDs.insert(archived.id)
                    }
                    continue
                }

                let hostKey = Self.convergeHostKey(
                    destination: archived.record.launchSpec.transport.isRemote
                        ? discovered.hostDestination
                        : "local",
                    socketName: discovered.tmuxSocketName
                )
                let matchKey = Self.convergeMatchKey(
                    hostKey: hostKey,
                    sessionName: discovered.sessionName
                )
                protectedArchiveIDs.insert(archived.id)
                // Clear is durable membership intent. A background sweep may
                // discover a worker, but only explicit Attach reopens history.
                guard !activeMatchKeys.contains(matchKey),
                      !HolyDiscoveredTmuxSession.isHolyManagedWorkerSession(discovered.sessionName) else { continue }
                archivedCandidatesByMatchKey[matchKey, default: []].append((archived, discovered))
            }

            var archivedSessionIDByMatchKey: [String: UUID] = [:]
            for (matchKey, candidates) in archivedCandidatesByMatchKey {
                guard candidates.count == 1, let candidate = candidates.first else { continue }
                let conflictsWithUnresolvedRoster = unresolvedRosterSnapshots.contains {
                    HolyTmuxIdentityResolver.couldRefer(
                        launchSpec: $0.launchSpec,
                        to: candidate.discovered
                    )
                }
                guard !conflictsWithUnresolvedRoster else { continue }
                archivedSessionIDByMatchKey[matchKey] = candidate.archive.id
            }
            var uncoveredArchiveIDs: Set<UUID> = []
            for archived in archivedSnapshots {
                let spec = archived.record.launchSpec
                if let (key, scope) = Self.remoteEvidenceTarget(spec) {
                    guard let evidence = remoteEvidence[key],
                          await HolyHostLinkHostsAdapter.routes.isCurrent(evidence, scope: scope),
                          case .absent = HolySessionSupervisor.remotePresence(launchSpec: spec, evidence: evidence) else {
                        uncoveredArchiveIDs.insert(archived.id); continue
                    }
                } else if !Self.archiveDiscoveryCovered(archived, reachableHostKeys: reachable) {
                    uncoveredArchiveIDs.insert(archived.id)
                }
            }

            let knownLaunchSpecs = rosterSnapshots.map(\.launchSpec) + archivedSnapshots.map { $0.record.launchSpec }
            let discoveredAdoptionMatchKeys = Set(discoveredByMatchKey.compactMap { key, found in
                HolyConvergePlanner.canAdoptDiscovered(found.session, knownLaunchSpecs: knownLaunchSpecs) ? key : nil
            })
            let actions = HolyConvergePlanner.plan(
                roster: rosterEntries,
                discovered: discoveredEntries,
                reachableHostKeys: reachable,
                adoptableMatchKeys: reason == .observation ? [] : Set(archivedSessionIDByMatchKey.keys),
                discoveredAdoptionMatchKeys: discoveredAdoptionMatchKeys,
                protectedSessionIDs: protectedSessionIDs
            )

            if let self {
                for host in remoteSweep.values where successfulRemoteHostIDs.contains(host.id) {
                    let normalized = host.normalized()
                    let key = Self.convergeHostKey(destination: normalized.sshDestination, socketName: normalized.tmuxSocketName)
                    let scopes = Array(completedRemoteScopes[host.id] ?? [])
                    guard let evidence = remoteEvidence[key],
                          await HolyHostLinkHostsAdapter.routes.isCurrent(evidence, scopes: scopes) else {
                        successfulRemoteHostIDs.remove(host.id)
                        remoteFailures[host.id] = "Remote observation changed during Sync."
                        continue
                    }
                }
                self.publishConvergeDiscoveries(
                    discoveredByMatchKey,
                    completedLocalScopes: completedLocalScopes,
                    successfulRemoteHostIDs: successfulRemoteHostIDs,
                    completedRemoteScopes: completedRemoteScopes
                )
                self.updateLocalConvergeFailure(localFailures.isEmpty ? nil : localFailures.joined(separator: "; "))
                for (hostID, failure) in remoteFailures {
                    self.hosts.updateActivity(for: .remote(hostID)) { $0.error = failure }
                }
                var identityChanged = false
                for (sessionID, discovered) in reconciledIdentityBySessionID {
                    guard let expected = rosterSnapshots.first(where: { $0.sessionID == sessionID })?.launchSpec else { continue }
                    if expected.transport.isRemote {
                        let key = Self.convergeHostKey(destination: discovered.hostDestination, socketName: discovered.tmuxSocketName)
                        let scopes = expected.tmux?.observedIdentity == nil && expected.tmux?.socketName == nil
                            ? ["default", HolySessionTmuxSpec.defaultSocketName] : [discovered.tmuxSocketName ?? "default"]
                        guard let evidence = remoteEvidence[key],
                              await HolyHostLinkHostsAdapter.routes.isCurrent(evidence, scopes: scopes) else { continue }
                    }
                    if let session = self.sessions.first(where: { $0.id == sessionID }),
                       session.record.launchSpec.transport == expected.transport,
                       session.record.launchSpec.tmux == expected.tmux,
                       !protectedSessionIDs.contains(sessionID) {
                        identityChanged = session.applyDiscoveredTmuxIdentity(discovered) || identityChanged
                        let discoveredSpec: HolySessionLaunchSpec
                        if session.record.launchSpec.transport.isRemote,
                           let host = discoveredByMatchKey.values.first(where: {
                               $0.session.id == discovered.id
                           })?.host {
                            discoveredSpec = self.remoteTmuxLaunchSpec(for: discovered, on: host)
                        } else {
                            discoveredSpec = self.localTmuxLaunchSpec(for: discovered)
                        }
                        identityChanged = self.applyDiscoveredSessionMetadata(
                            discovered, launchSpec: discoveredSpec, to: session
                        ) || identityChanged
                    }
                }
                let report = await self.applyConvergeActions(
                    actions,
                    discoveredByMatchKey: discoveredByMatchKey,
                    archivedSessionIDByMatchKey: archivedSessionIDByMatchKey,
                    rosterMatchKeys: Dictionary(uniqueKeysWithValues: rosterEntries.compactMap { entry in
                        entry.matchKey.map { (entry.sessionID, $0) }
                    }),
                    unreachableHosts: unreachableHosts,
                    proof: (remoteEvidence, Dictionary(uniqueKeysWithValues: rosterSnapshots.map { ($0.sessionID, $0.launchSpec) }))
                )
                for archived in archivedSnapshots {
                    if let (key, scope) = Self.remoteEvidenceTarget(archived.record.launchSpec),
                       let evidence = remoteEvidence[key],
                       !(await HolyHostLinkHostsAdapter.routes.isCurrent(evidence, scope: scope)) {
                        uncoveredArchiveIDs.insert(archived.id)
                    }
                }
                let retentionChanged = self.applyArchiveRetention(
                    protectedArchiveIDs: protectedArchiveIDs.union(uncoveredArchiveIDs)
                )
                if identityChanged || retentionChanged {
                    self.persist()
                }
                AppDelegate.logger.notice("\(report.details, privacy: .public)")
                self.isConverging = false
                self.observedWorkerGate.finishSweep(at: Date()) { worker in
                    guard case .skipped = report.entries[Self.convergeMatchKey(for: worker)]?.outcome else { return false }
                    return true
                }
                if self.observedConvergePending {
                    self.observedConvergePending = false
                    self.scheduleObservedConverge()
                }
            }
        }
    }

    private func applyConvergeActions(
        _ actions: [HolyConvergeAction],
        discoveredByMatchKey: [String: (session: HolyDiscoveredTmuxSession, host: HolyRemoteHostRecord?)],
        archivedSessionIDByMatchKey: [String: UUID],
        rosterMatchKeys: [UUID: String],
        unreachableHosts: [String],
        proof: (evidence: [String: HolyHostLinkEvidence], expectedSpecs: [UUID: HolySessionLaunchSpec])
    ) async -> HolyConvergeReport {
        let (remoteEvidence, expectedSpecs) = proof
        var report = HolyConvergeReport(unreachableHosts: unreachableHosts)
        for (key, found) in discoveredByMatchKey {
            report.entries[key] = .init(
                host: found.host?.displayTitle ?? "This Mac",
                session: found.session.sessionName,
                outcome: .unchanged
            )
        }
        for action in actions {
            // Recheck after every awaited action. User edits, link loss and a
            // newer changed census revoke decisions from this sweep.
            let target: (String, String)?
            let intended: (UUID, HolySessionLaunchSpec)?
            switch action {
            case let .archive(id), let .repair(id):
                guard let current = sessions.first(where: { $0.id == id }), let expected = expectedSpecs[id],
                      current.record.launchSpec.transport == expected.transport,
                      current.record.launchSpec.tmux?.observedIdentity == (reconciledIdentity(expected: expected, discoveries: discoveredByMatchKey)) else { continue }
                target = Self.remoteEvidenceTarget(current.record.launchSpec)
                intended = (id, current.record.launchSpec)
            case let .adoptArchived(key), let .adoptDiscovered(key), let .surfaceOrphan(key):
                intended = nil
                target = discoveredByMatchKey[key].flatMap { found in
                    found.host.map { (Self.convergeHostKey(destination: $0.sshDestination, socketName: found.session.tmuxSocketName), found.session.tmuxSocketName ?? "default") }
                }
            }
            if let (key, scope) = target {
                guard let evidence = remoteEvidence[key],
                      await HolyHostLinkHostsAdapter.routes.isCurrent(evidence, scope: scope) else {
                    report.unreachableHosts.append("Remote evidence changed during Sync")
                    continue
                }
            }
            if let (id, spec) = intended {
                guard let current = sessions.first(where: { $0.id == id }),
                      current.record.launchSpec.transport == spec.transport,
                      current.record.launchSpec.tmux == spec.tmux else { continue }
            }
            switch action {
            case let .adoptArchived(matchKey):
                guard let found = discoveredByMatchKey[matchKey],
                      let archivedSessionID = archivedSessionIDByMatchKey[matchKey],
                      let archivedSession = archivedSessions.first(where: { $0.id == archivedSessionID }),
                      case .matched = HolyTmuxIdentityResolver.resolve(launchSpec: archivedSession.record.launchSpec, among: [found.session]),
                      !sessions.contains(where: {
                          HolyTmuxIdentityResolver.couldRefer(launchSpec: $0.record.launchSpec, to: found.session)
                              || HolyTmuxIdentityResolver.resolve(launchSpec: $0.record.launchSpec, among: [found.session]) == .matched(found.session)
                      }) else {
                    report.entries[matchKey]?.outcome = .skipped("history changed during Sync")
                    break
                }

                let launchSpec = reconciledArchivedLaunchSpec(
                    archivedSession,
                    discovered: found.session,
                    host: found.host
                )
                if let result = sessionSupervisor.readoptArchivedSession(
                    archivedSession,
                    with: launchSpec,
                    in: currentSessionStoreState
                ), let adopted = result.state.sessions.first(where: { $0.id == result.sessionID }),
                   adopted.paneAttachmentQueued || adopted.surfaceView.surface != nil {
                    applySessionStoreState(result.state)
                    sessions.first(where: { $0.id == result.sessionID })?
                        .applyDiscoveredLaunchMetadata(
                            from: launchSpec,
                            synchronizedMetadata: found.session.synchronizedMetadata,
                            refreshGitSnapshot: false
                        )
                    persist(pendingEvents: result.pendingEvents)
                    report.entries[matchKey]?.outcome = .attached
                } else {
                    report.entries[matchKey]?.outcome = .skipped("terminal surface unavailable")
                }
            case let .adoptDiscovered(matchKey):
                guard let found = discoveredByMatchKey[matchKey] else { break }
                // Recheck after any awaited repair: a user may have attached
                // the same identity while this sweep was in progress.
                let currentSpecs = sessions.map { $0.record.launchSpec } + archivedSessions.map { $0.record.launchSpec }
                guard HolyConvergePlanner.canAdoptDiscovered(found.session, knownLaunchSpecs: currentSpecs) else {
                    report.entries[matchKey]?.outcome = .skipped("identity changed or became ambiguous during Sync")
                    break
                }
                let spec = if let host = found.host {
                    remoteTmuxLaunchSpec(for: found.session, on: host)
                } else {
                    localTmuxLaunchSpec(for: found.session)
                }
                guard spec.tmux?.createIfMissing == false,
                      let result = sessionSupervisor.createSession(
                        with: spec, in: currentSessionStoreState, origin: .workspaceRestore
                      ), let adopted = result.state.sessions.first(where: { $0.id == result.sessionID }),
                      adopted.paneAttachmentQueued || adopted.surfaceView.surface != nil else {
                    report.entries[matchKey]?.outcome = .skipped("terminal surface unavailable")
                    break
                }
                var state = result.state
                state.selectedSessionID = selectedSessionID
                applySessionStoreState(state)
                persist(pendingEvents: result.pendingEvents)
                report.entries[matchKey]?.outcome = .adopted
            case let .surfaceOrphan(matchKey):
                let isHoly = discoveredByMatchKey[matchKey]?.session.hasHolyProvenance == true
                report.entries[matchKey]?.outcome = .skipped(isHoly ? "ambiguous saved identity" : "not Holy-born")
            case let .repair(sessionID):
                // Await the actual repair before reporting it as completed.
                let repaired = await repairAttachment(sessionID: sessionID, remoteEvidence: target.flatMap { remoteEvidence[$0.0] })
                if let matchKey = rosterMatchKeys[sessionID] {
                    report.entries[matchKey]?.outcome = repaired ? .repaired : .skipped("attachment repair failed")
                }
            case let .archive(sessionID):
                if let session = sessions.first(where: { $0.id == sessionID }) {
                    archive(session)
                    report.archivedCount += 1
                }
            }
        }
        updatePowerAssertion()
        return report
    }

    private func reconciledIdentity(
        expected: HolySessionLaunchSpec,
        discoveries: [String: (session: HolyDiscoveredTmuxSession, host: HolyRemoteHostRecord?)]
    ) -> HolyHostLinkSessionIdentity? {
        if let identity = expected.tmux?.observedIdentity { return identity }
        guard case let .matched(found) = HolyTmuxIdentityResolver.resolve(launchSpec: expected, among: discoveries.values.map(\.session)) else { return nil }
        return found.liveIdentity
    }

    nonisolated private static func remoteEvidenceTarget(_ spec: HolySessionLaunchSpec) -> (String, String)? {
        guard spec.transport.isRemote, let route = spec.transport.normalized.sshDestination else { return nil }
        let socket = spec.tmux?.socketName
        return (convergeHostKey(destination: route, socketName: socket), socket ?? "default")
    }

    private func publishConvergeDiscoveries(
        _ discoveredByMatchKey: [String: (session: HolyDiscoveredTmuxSession, host: HolyRemoteHostRecord?)],
        completedLocalScopes: Set<String>,
        successfulRemoteHostIDs: Set<UUID>,
        completedRemoteScopes: [UUID: Set<String>]
    ) {
        let discoveries = Array(discoveredByMatchKey.values)
        // Once Hosts owns an inventory, only its complete discovery path may
        // replace it. A concurrent converge result cannot erase partial/error
        // state or reintroduce classification-based omissions.
        if !completedLocalScopes.isEmpty && localHostsDiscoveryProgress == nil {
            let retained = discoveredLocalTmuxSessions.filter {
                !completedLocalScopes.contains($0.tmuxSocketName ?? "default")
            }
            publishHostsSessions(retained + discoveries.filter { $0.host == nil }.map(\.session), for: .local)
            hosts.updateActivity(for: .local) { $0.error = nil }
        }

        for hostID in successfulRemoteHostIDs where hosts.activity(for: .remote(hostID)).progress == nil {
            let retained = hosts.sessions(for: .remote(hostID)).filter {
                !(completedRemoteScopes[hostID] ?? []).contains($0.tmuxSocketName ?? "default")
            }
            publishHostsSessions(
                retained + discoveries.filter { $0.host?.id == hostID }.map(\.session),
                for: .remote(hostID)
            )
            hosts.updateActivity(for: .remote(hostID)) { $0.error = nil }
        }
        refreshHostsRowStatusesIfShown()
    }

    @discardableResult
    private func applyArchiveRetention(
        protectedArchiveIDs: Set<UUID>
    ) -> Bool {
        let retained = HolyWorkspaceRetentionPolicy.retainedArchivedSessions(
            archivedSessions,
            activeSessionIDs: Set(sessions.map(\.id)),
            protectedArchiveIDs: protectedArchiveIDs
        )
        guard retained.map(\.id) != archivedSessions.map(\.id) else {
            return false
        }

        archivedSessions = retained
        dropSettledDetachedSessions()
        if let selectedArchivedSessionID,
           !retained.contains(where: { $0.id == selectedArchivedSessionID }) {
            self.selectedArchivedSessionID = retained.first?.id
        }
        return true
    }

    private func reconciledArchivedLaunchSpec(
        _ archivedSession: HolyArchivedSession,
        discovered: HolyDiscoveredTmuxSession,
        host: HolyRemoteHostRecord?
    ) -> HolySessionLaunchSpec {
        let discoveredSpec = if let host {
            remoteTmuxLaunchSpec(for: discovered, on: host)
        } else {
            localTmuxLaunchSpec(for: discovered)
        }

        return reconciledArchivedLaunchSpec(
            archivedSession,
            discoveredLaunchSpec: discoveredSpec,
            synchronizedMetadata: discovered.synchronizedMetadata
        )
    }

    private func reconciledArchivedLaunchSpec(
        _ archivedSession: HolyArchivedSession,
        discoveredLaunchSpec discoveredSpec: HolySessionLaunchSpec,
        synchronizedMetadata: HolyTmuxSessionMetadataSnapshot
    ) -> HolySessionLaunchSpec {
        var launchSpec = archivedSession.record.launchSpec
        launchSpec.transport = discoveredSpec.transport
        launchSpec.tmux = discoveredSpec.tmux
        if launchSpec.runtime == .shell, discoveredSpec.runtime != .shell {
            launchSpec.runtime = discoveredSpec.runtime
        }
        if launchSpec.workingDirectory?.nilIfBlank == nil {
            launchSpec.workingDirectory = discoveredSpec.workingDirectory
        }
        if launchSpec.objective?.nilIfBlank == nil {
            launchSpec.objective = discoveredSpec.objective
        }
        if launchSpec.command?.nilIfBlank == nil {
            launchSpec.command = discoveredSpec.command
        }
        launchSpec = mergingSynchronizedMetadata(
            into: launchSpec,
            from: synchronizedMetadata
        )
        return launchSpec
    }

    // MARK: - Converge key construction (single source of truth)
    //
    // Both the roster snapshot and the discovery loop build identity keys here
    // so a session is keyed identically on both sides. The identity socket is
    // always the SESSION's own socket, normalized the same way everywhere:
    // blank and tmux's explicit "default" share the default namespace;
    // other named socket case is preserved.

    nonisolated private static func convergeHostKey(destination: String, socketName: String?) -> String {
        let scheme = destination == "local" ? "local" : "ssh"
        let socket = socketName?.nilIfBlank
        let normalizedSocket = socket == "default" ? "auto" : socket ?? "auto"
        return [scheme, destination.lowercased(), normalizedSocket].joined(separator: "|")
    }

    nonisolated private static func convergeMatchKey(hostKey: String, sessionName: String) -> String {
        "\(hostKey)|\(sessionName)"
    }

    nonisolated private static func convergeMatchKey(for worker: HolyObservedWorker) -> String {
        let destination = switch worker.endpoint.location {
        case .local: "local"
        case let .remote(sshDestination): sshDestination
        }
        return convergeMatchKey(
            hostKey: convergeHostKey(destination: destination, socketName: worker.endpoint.socketName),
            sessionName: worker.sessionName
        )
    }

    /// Builds a roster entry from a session's own identity. Any session that
    /// discovery could hide - a generated bare shell, a symbol-only shell title,
    /// or a Holy-managed shell whose only identity is a generic workspace name -
    /// is filtered out of discovery, so it can never be matched. Keep its
    /// matchKey so a discovered twin can never duplicate it, but drop its hostKey
    /// so the planner never archives or repairs a session discovery cannot see.
    /// A hidden session is by definition absent from discovery, so its repair
    /// path is never reachable regardless of host. Dropping its hostKey also
    /// prevents convergence from archiving it as missing.
    nonisolated private static func convergeRosterEntry(
        sessionID: UUID,
        destination: String,
        socketName: String?,
        sessionName: String,
        couldBeHidden: Bool,
        localProcessExited: Bool
    ) -> HolyConvergeRosterEntry {
        let hostKey = convergeHostKey(destination: destination, socketName: socketName)
        let matchKey = convergeMatchKey(hostKey: hostKey, sessionName: sessionName)
        return HolyConvergeRosterEntry(
            sessionID: sessionID,
            matchKey: matchKey,
            hostKey: couldBeHidden ? nil : hostKey,
            localProcessExited: localProcessExited
        )
    }

    /// Fallback used only when discovery could not resolve a roster snapshot.
    /// A nil socket is treated as incomplete legacy identity and therefore has
    /// no hostKey: it may prevent a duplicate default-socket attach by matchKey,
    /// but it can never authorize archival as "missing".
    nonisolated private static func storedConvergeRosterEntry(
        _ snapshot: HolyConvergeRosterSnapshot
    ) -> HolyConvergeRosterEntry {
        let spec = snapshot.launchSpec
        guard let tmux = spec.tmux?.normalized,
              let sessionName = tmux.sessionName?.nilIfBlank else {
            return .init(
                sessionID: snapshot.sessionID,
                matchKey: nil,
                hostKey: nil,
                localProcessExited: snapshot.localProcessExited
            )
        }

        let destination: String
        if spec.transport.isRemote {
            guard let sshDestination = spec.transport.normalized.sshDestination?.nilIfBlank else {
                return .init(
                    sessionID: snapshot.sessionID,
                    matchKey: nil,
                    hostKey: nil,
                    localProcessExited: snapshot.localProcessExited
                )
            }
            destination = sshDestination
        } else {
            destination = "local"
        }

        let socketName = tmux.socketName?.nilIfBlank
        let legacyCouldBeHidden = socketName == nil || HolyDiscoveredTmuxSession.rosterEntryCouldBeHiddenFromDiscovery(
            sessionName: sessionName,
            title: snapshot.title,
            workingDirectory: spec.workingDirectory,
            runtime: spec.runtime
        )
        return convergeRosterEntry(
            sessionID: snapshot.sessionID,
            destination: destination,
            socketName: socketName,
            sessionName: sessionName,
            couldBeHidden: spec.transport.isRemote && tmux.observedIdentity != nil ? false : legacyCouldBeHidden,
            localProcessExited: snapshot.localProcessExited
        )
    }

    /// Whether converge positively inspected every socket namespace an archive
    /// could refer to. Uncovered archives are protected from retention, while
    /// covered hosts still compact even when an unrelated host is offline.
    nonisolated private static func archiveDiscoveryCovered(
        _ archivedSession: HolyArchivedSession,
        reachableHostKeys: Set<String>
    ) -> Bool {
        let launchSpec = archivedSession.record.launchSpec
        guard let tmux = launchSpec.tmux?.normalized else { return true }

        let destination: String
        if launchSpec.transport.isRemote {
            guard let sshDestination = launchSpec.transport.normalized.sshDestination?.nilIfBlank else {
                return true
            }
            destination = sshDestination
        } else {
            destination = "local"
        }

        if let socketName = tmux.socketName?.nilIfBlank {
            return reachableHostKeys.contains(
                convergeHostKey(destination: destination, socketName: socketName)
            )
        }

        // Nil is an incomplete legacy socket, not permission to assume the
        // default server. The standard unconstrained probe inspects both.
        return [nil, HolySessionTmuxSpec.defaultSocketName].allSatisfy { socketName in
            reachableHostKeys.contains(
                convergeHostKey(destination: destination, socketName: socketName)
            )
        }
    }

    func canKillTmuxSession(_ session: HolySession) -> Bool {
        let launchSpec = session.record.launchSpec
        guard launchSpec.tmux != nil else { return false }
        return !launchSpec.transport.isRemote
            || launchSpec.transport.sshDestination?.holyTerminatorTrimmed.nilIfEmpty != nil
    }

    /// Both rapid-cull gestures enter here without selecting the target first.
    /// A tmux target leaves the rendered roster at once and returns to its own
    /// position if the kill fails. `click` is the pointer event
    /// that asked, when one did; Command-Delete and accessibility pass none.
    func killSessionFromRoster(_ session: HolySession, click: HolyRosterKillClick? = nil) {
        guard sessions.contains(where: { $0.id == session.id }),
              !pendingRosterKills.contains(session.id) else { return }
        if let click, !admitRosterKillClick(click) { return }
        rosterKillErrors[session.id] = nil
        if session.record.launchSpec.tmux == nil {
            guard !session.record.launchSpec.transport.isRemote else {
                rosterKillErrors[session.id] = "Holy Ghostty left \(session.displayTitle) in the roster because its remote tmux identity is missing. Use Hosts to choose the exact session."
                return
            }
            // Plain terminals own their child process through the surface;
            // the existing close path releases it and preserves the archive.
            archive(session, selecting: rosterSuccessorIfSelected(session.id), waitForDisk: false)
        } else {
            killTmuxSession(session, inline: true)
        }
    }

    /// A pointer kill collapses its row, and the row below slides up under a
    /// pointer that has not moved. A second kill at the same point inside the
    /// cooldown is the same gesture repeated (a double-click, or a click
    /// sent again because the first looked lost), never a request for the
    /// neighbor. Moving the pointer, or waiting the cooldown out, kills again.
    private func admitRosterKillClick(_ click: HolyRosterKillClick) -> Bool {
        defer { lastRosterKillClick = click }
        guard let last = lastRosterKillClick else { return true }
        return !click.repeatsCollapsedKill(last)
    }

    /// Navigation follows a close only when the closed row is the one the
    /// operator is reading; a background row never moves selection, panes,
    /// or terminal focus.
    private func rosterSuccessorIfSelected(_ sessionID: UUID) -> UUID? {
        guard selectedSessionID == sessionID else { return nil }
        return rosterSuccessor(after: sessionID)
    }

    private func rosterSuccessor(after sessionID: UUID) -> UUID? {
        let layout = HolyRosterLayout(rawValue: UserDefaults.standard.string(forKey: HolyRosterLayout.defaultsKey) ?? "") ?? .classic
        // The closing row may already be hidden as a pending kill; measure
        // from its place, and never hand selection to another vanishing row.
        let orderedIDs = HolyRosterSections(store: self, layout: layout, revealing: sessionID)
            .sections.flatMap { $0.sessions.map(\.id) }
        guard let index = orderedIDs.firstIndex(of: sessionID) else { return nil }
        return orderedIDs.dropFirst(index + 1).first ?? orderedIDs.prefix(index).last
    }

    func killTmuxSession(
        _ session: HolySession,
        inline: Bool = false,
        verifiedReapEligible: Bool = false,
        silentWorktreeRetention: Bool = false
    ) {
        let sessionID = session.id
        let sessionTitle = session.displayTitle
        let launchSpec = session.record.launchSpec
        // Inserting hides the row now; the deferred removal below either
        // follows the archive or brings the row back beside its error.
        guard pendingRosterKills.insert(sessionID).inserted else { return }
        if !inline { tmuxSessionTerminationError = nil }
        let reportError: (String) -> Void = { [weak self] message in
            if inline {
                self?.rosterKillErrors[sessionID] = message
            } else {
                self?.tmuxSessionTerminationError = message
            }
        }

        Task { [weak self] in
            guard let self else { return }
            defer { self.pendingRosterKills.remove(sessionID) }

            // Closing itself remains the operator's choice (or a verified
            // auto-reap pass). Automatic pruning requires the complete reap
            // policy while the session is observable; when Sweep or Auto-Reap
            // already verified this exact row moments ago, reuse that proof
            // and let worker_worktree("prune") re-verify ticket + git under LOCK_EX.
            let reapVerified = verifiedReapEligible
                ? self.hasWorkerWorktreeCoordinates(session)
                : await self.workerWorktreeReapEligible(session)
            let identity: HolyTmuxLiveIdentity
            if let exactIdentity = HolyTmuxLiveIdentity(exactLaunchSpec: launchSpec) {
                identity = exactIdentity
            } else {
                let discoveredSessions: [HolyDiscoveredTmuxSession]
                do {
                    discoveredSessions = try await self.discoverLiveTmuxSessions(for: launchSpec)
                } catch {
                    AppDelegate.logger.error(
                        "Holy Ghostty could not inspect tmux before killing \(sessionTitle, privacy: .public): \(error.localizedDescription, privacy: .public)"
                    )
                    reportError("Holy Ghostty left \(sessionTitle) in the roster because its saved tmux identity is incomplete and the app could not inspect the server. \(error.localizedDescription)")
                    return
                }

                let discoveredSession: HolyDiscoveredTmuxSession
                switch HolyTmuxIdentityResolver.resolve(
                    launchSpec: launchSpec,
                    among: discoveredSessions
                ) {
                case let .matched(match):
                    discoveredSession = match
                case .notFound:
                    reportError("Holy Ghostty did not kill \(sessionTitle) because no live tmux session could be matched safely. Refresh Hosts and attach or kill the exact discovered session there.")
                    return
                case .ambiguous:
                    reportError("Holy Ghostty did not kill \(sessionTitle) because more than one live tmux session matched its saved metadata. Use Hosts to choose the exact session.")
                    return
                }

                let activeMatches = HolyTmuxIdentityResolver.resolveOneToOne(
                    launchSpecsByID: Dictionary(
                        uniqueKeysWithValues: self.sessions.compactMap { activeSession in
                            guard activeSession.record.launchSpec.tmux != nil else { return nil }
                            return (activeSession.id, activeSession.record.launchSpec)
                        }
                    ),
                    among: discoveredSessions
                )
                guard activeMatches[sessionID] == discoveredSession else {
                    reportError("Holy Ghostty did not kill \(sessionTitle) because another roster record resolves to the same live tmux session. Resolve the duplicate in Attach before killing it.")
                    return
                }

                guard let discoveredIdentity = HolyTmuxLiveIdentity(
                    transport: launchSpec.transport,
                    discoveredSession: discoveredSession
                ) else {
                    reportError("Holy Ghostty did not kill \(sessionTitle) because the discovered tmux identity did not match its transport.")
                    return
                }
                identity = discoveredIdentity

                if let currentSession = self.sessions.first(where: { $0.id == sessionID }),
                   currentSession.applyDiscoveredTmuxIdentity(discoveredSession) {
                    self.persist(waitForDisk: false)
                }
            }

            switch await self.tmuxSessionKiller(identity) {
            case let .failure(failure):
                AppDelegate.logger.error(
                    "Holy Ghostty failed to kill tmux session \(sessionTitle, privacy: .public): \(failure.message, privacy: .public)"
                )
                reportError("Holy Ghostty left \(sessionTitle) in the roster. \(failure.message)")
                return
            case let .success(outcome):
                if outcome == .alreadyAbsent {
                    AppDelegate.logger.notice(
                        "Holy Ghostty archived \(sessionTitle, privacy: .public): its exact tmux identity was already gone before the kill ran"
                    )
                }
                // Clear may have detached this row while the kill ran.
                self.forgetDetachedSession(killed: identity)
            }

            do {
                if reapVerified {
                    try await self.pruneFinishedWorkerWorktree(launchSpec, closedSessionID: sessionID)
                }
            } catch {
                // The session is closed, and the checkout is safely preserved.
                // Background auto-reaping logs quietly without popping a modal alert.
                AppDelegate.logger.warning(
                    "Worker \(sessionTitle, privacy: .public) closed; worktree retained: \(error.localizedDescription, privacy: .public)"
                )
                if !silentWorktreeRetention, !inline {
                    self.tmuxSessionTerminationError = "Worker closed; worktree retained: \(error.localizedDescription)"
                }
            }
            guard let currentSession = self.sessions.first(where: { $0.id == sessionID }) else {
                return
            }

            // Measured now, not at the click: the operator may have moved on
            // while the kill ran, and then selection stays where they went.
            self.archive(
                currentSession,
                selecting: self.rosterSuccessorIfSelected(sessionID),
                waitForDisk: false
            )
        }
    }

    private func hasWorkerWorktreeCoordinates(_ session: HolySession) -> Bool {
        let spec = session.record.launchSpec
        guard let path = spec.workingDirectory,
              HolyMannaWorkerWorktrees.coordinates(path) != nil,
              !session.isLeadSession,
              spec.isFocused != true else { return false }
        return true
    }

    private func workerWorktreeReapEligible(_ session: HolySession) async -> Bool {
        guard hasWorkerWorktreeCoordinates(session),
              let tmux = session.record.launchSpec.tmux?.normalized,
              let name = tmux.sessionName else { return false }
        let spec = session.record.launchSpec
        do {
            let target = HolyWorkerSweep.Target(route: spec.transport.normalized.sshDestination ?? "",
                                                socket: tmux.socketName ?? "default")
            let report = try HolyWorkerSweep.parse(await workerSweepFetch(target))
            let policy = try HolyWorkerReapPolicy.bundledPolicy()
            let matches = report.rows.filter { $0.sessionName == name }
            guard matches.count == 1, let row = matches.first,
                  tmux.observedIdentity == nil || row.sessionID == tmux.observedIdentity?.sessionID else { return false }
            return row.hostVerdict == policy.safe_verdict
                && HolyWorkerReapPolicy.evaluate(row.facts, policy: policy).reapVerdict == policy.safe_verdict
        } catch {
            return false
        }
    }

    func pruneFinishedWorkerWorktree(_ spec: HolySessionLaunchSpec, closedSessionID: UUID) async throws {
        guard let directory = spec.workingDirectory,
              let coordinates = HolyMannaWorkerWorktrees.coordinates(directory) else { return }
        let host = spec.transport.normalized.sshDestination
        guard !sessions.contains(where: {
            $0.id != closedSessionID && $0.record.launchSpec.workingDirectory == directory
                && $0.record.launchSpec.transport.normalized.sshDestination == host
        }) else { return }
        _ = try await workerWorktrees.run("prune", coordinates.root, coordinates.item, host, UUID().uuidString.lowercased())
    }

    private func discoverLiveTmuxSessions(
        for launchSpec: HolySessionLaunchSpec
    ) async throws -> [HolyDiscoveredTmuxSession] {
        if launchSpec.transport.isRemote {
            let transport = launchSpec.transport.normalized
            guard let destination = transport.sshDestination?.holyTerminatorTrimmed.nilIfEmpty else {
                return []
            }

            let savedHost = remoteHosts.first {
                $0.sshDestination.holyTerminatorTrimmed.caseInsensitiveCompare(destination) == .orderedSame
            }
            let host = HolyRemoteHostRecord(
                id: savedHost?.id ?? UUID(),
                label: savedHost?.displayTitle ?? transport.hostLabel ?? destination,
                sshDestination: destination,
                // A missing stored socket is exactly what this probe must
                // recover, so leave it unconstrained and inspect both default
                // and holy. Never inherit a saved host's preferred socket here.
                tmuxSocketName: launchSpec.tmux?.normalized.socketName
            )
            return try await HolyRemoteTmuxDiscoveryService.shared.discoverIdentitySessionsThrowing(
                for: host,
                timeout: Self.terminationDiscoveryTimeoutSeconds,
                includeHiddenSessions: true
            )
        }

        return try await HolyRemoteTmuxDiscoveryService.shared.discoverLocalIdentitySessionsThrowing(
            hostID: HolyLocalMachineIdentity.localHostID,
            hostLabel: HolyLocalMachineIdentity.current.displayName,
            tmuxSocketName: launchSpec.tmux?.normalized.socketName,
            timeout: Self.terminationDiscoveryTimeoutSeconds,
            includeHiddenSessions: true
        )
    }

    func killDiscoveredLocalTmuxSession(_ session: HolyDiscoveredTmuxSession) {
        let launchSpec = localTmuxLaunchSpec(for: session)
        killDiscoveredTmuxSession(launchSpec: launchSpec) { [weak self] in
            self?.refreshLocalTmuxSessions()
        }
    }

    func killDiscoveredRemoteTmuxSession(_ session: HolyDiscoveredTmuxSession, on host: HolyRemoteHostRecord) {
        let launchSpec = remoteTmuxLaunchSpec(for: session, on: host)
        killDiscoveredTmuxSession(launchSpec: launchSpec) { [weak self] in
            self?.refreshRemoteSessions(for: host)
        }
    }

    private func killDiscoveredTmuxSession(
        launchSpec: HolySessionLaunchSpec,
        onCompletion: @escaping @MainActor () -> Void
    ) {
        guard let tmux = launchSpec.tmux?.normalized,
              let sessionName = tmux.sessionName?.holyTerminatorTrimmed.nilIfEmpty else {
            return
        }
        guard let identity = HolyTmuxLiveIdentity(
            transport: launchSpec.transport.normalized,
            socketName: tmux.socketName?.holyTerminatorTrimmed.nilIfEmpty,
            sessionName: sessionName
        ) else { return }

        tmuxSessionTerminationError = nil

        Task {
            switch await HolyTmuxLifecycleService.killVerified(identity) {
            case .success:
                forgetDetachedSession(killed: identity)
                onCompletion()
            case let .failure(failure):
                AppDelegate.logger.error(
                    "Holy Ghostty failed to kill discovered tmux session: \(failure.message, privacy: .public)"
                )
                tmuxSessionTerminationError = "Holy Ghostty left the tmux session running. \(failure.message)"
            }
        }
    }

    func moveSession(_ sessionID: UUID, to targetSessionID: UUID) {
        guard sessionID != targetSessionID,
              let sourceIndex = sessions.firstIndex(where: { $0.id == sessionID }),
              let targetIndex = sessions.firstIndex(where: { $0.id == targetSessionID }) else {
            return
        }

        var reordered = sessions
        let session = reordered.remove(at: sourceIndex)
        reordered.insert(session, at: min(targetIndex, reordered.count))
        sessions = reordered
    }

    func moveSessionToEnd(_ sessionID: UUID) {
        guard let sourceIndex = sessions.firstIndex(where: { $0.id == sessionID }),
              sourceIndex != sessions.index(before: sessions.endIndex) else {
            return
        }

        var reordered = sessions
        let session = reordered.remove(at: sourceIndex)
        reordered.append(session)
        sessions = reordered
    }

    func persistSessionOrder() {
        for (order, session) in sessions.enumerated() {
            session.setRosterOrder(order)
        }
        persist()
    }

    /// `waitForDisk: false` schedules the save off the click;
    /// callers that must be on disk before returning keep the default.
    func archive(_ session: HolySession, selecting successorID: UUID? = nil, waitForDisk: Bool = true) {
        let previousSelectedSessionID = selectedSessionID
        let previousSoloSessionID = soloSessionID
        let previousFocusedPaneSlot = focusedPaneSlot
        let result = sessionSupervisor.archive(session, in: currentSessionStoreState)
        var state = result.state
        if previousSelectedSessionID == session.id,
           let successorID, state.sessions.contains(where: { $0.id == successorID }) {
            state.selectedSessionID = successorID
        }
        rosterKillErrors[session.id] = nil
        applySessionStoreState(state)
        if previousSelectedSessionID != session.id {
            preservePaneFocus(solo: previousSoloSessionID, focusedSlot: previousFocusedPaneSlot, removing: session.id)
        }
        var pendingEvents = result.pendingEvents
        pendingEvents.append(contentsOf: selectionEvents(from: previousSelectedSessionID, to: selectedSessionID))
        persist(pendingEvents: pendingEvents, waitForDisk: waitForDisk)
    }

    /// Applying a store state resets zoom and recomputes the focused pane.
    /// Archiving a row the operator is not reading must leave both alone,
    /// unless the archived row was itself the zoomed or focused pane.
    private func preservePaneFocus(solo: UUID?, focusedSlot: Int?, removing sessionID: UUID) {
        if let solo, solo != sessionID, sessions.contains(where: { $0.id == solo }) {
            soloSessionID = solo
            focusedPaneSlot = nil
        } else if solo == nil, let focusedSlot,
                  let occupant = normalizedPaneLayout.sessionID(atSlot: focusedSlot),
                  occupant != sessionID {
            focusedPaneSlot = focusedSlot
        }
    }

    func rename(_ session: HolySession, to newTitle: String) {
        session.rename(to: newTitle)
        persist()
    }

    func setNote(_ session: HolySession, to note: String?) {
        session.setNote(note)
        persist()
    }

    func setFocus(_ session: HolySession, _ focused: Bool) {
        session.setFocused(focused)
        // The roster's Focus layout groups by session.isFocused, but that lives on
        // the session, not a @Published store property: so toggling it does not by
        // itself re-run the roster body. Republish the store so the session moves
        // into/out of the Today section immediately, instead of only after the next
        // unrelated store change (e.g. selecting another session).
        objectWillChange.send()
        persist()
    }

    func duplicate(_ session: HolySession) {
        var launchSpec = session.record.launchSpec
        launchSpec.title = "\(session.title) Copy"
        if launchSpec.tmux == nil {
            launchSpec.tmux = .holyManagedDefault
        } else {
            launchSpec.tmux?.sessionName = nil
            launchSpec.tmux?.observedIdentity = nil
            launchSpec.tmux?.pendingCreateID = nil
            launchSpec.tmux?.createIfMissing = true
        }
        // A duplicate is a new pane, not the same conversation. Its own hooks
        // stamp the real id on first event; inheriting the original's would
        // let a crash restore resume one conversation into two rows.
        launchSpec.providerSessionID = nil

        if var workspace = launchSpec.workspace,
           workspace.strategy == .createManagedWorktree {
            workspace.branchName = HolyWorktreeManager.suggestedBranchName(
                for: launchSpec.title,
                runtime: launchSpec.runtime
            )
            launchSpec.workspace = workspace
            launchSpec.workingDirectory = nil
            resolveAndCreateSession(with: launchSpec, origin: .duplicate)
            return
        }

        _ = createSession(with: launchSpec, origin: .duplicate)
    }

    func duplicate(_ sessionID: UUID) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        duplicate(session)
    }

    /// Setup tasks reuse their live shell and always reveal the terminal.
    @MainActor
    @discardableResult
    func openOrFocusSetupSession(
        for command: HolySetupCommand,
        board: HolyMannaBoardModeStore? = nil,
        archive: HolyArchiveModeStore? = nil,
        host: HolyRemoteHostRecord? = nil,
        executablePath: String? = nil,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> HolySession? {
        if let host, host.normalized().sshDestination.isEmpty { return nil }
        if let executablePath, !HolyMannaWorkerExecutableResolver.isAbsoluteExecutablePath(executablePath) { return nil }
        board?.dismissWarPlan()
        board?.dismiss()
        archive?.dismiss()
        let spec = command.launchSpec(homeDirectory: homeDirectory, host: host, executablePath: executablePath)
        if let existing = sessions.first(where: {
            $0.title == spec.title && $0.record.launchSpec.transport == spec.transport && !$0.surfaceView.processProvablyExited
        }) {
            revealAndFocusNewSession(existing)
            return existing
        }
        guard let session = createSession(with: spec, origin: .directLaunch) else {
            return nil
        }
        revealAndFocusNewSession(session)
        return session
    }

    @discardableResult
    func createSessionFromDefaultLaunchProfile() -> HolySession? {
        guard let session = createSession(with: newDefaultLaunchProfileSpec(), origin: .directLaunch) else {
            return nil
        }
        revealAndFocusNewSession(session)
        return session
    }

    @discardableResult
    func createSession(using profile: HolyLaunchProfile) -> HolySession? {
        guard let session = createSession(with: launchSpec(for: profile), origin: .directLaunch) else {
            return nil
        }
        revealAndFocusNewSession(session)
        return session
    }

    /// Bring a user-created session fully to the foreground: switch the visible
    /// pane to it (identical to clicking its roster row) and move keyboard focus
    /// into its terminal. Only explicit "New" actions call this; bulk creation
    /// (restore, converge attach, duplicate) must not steal the pane or focus.
    private func revealAndFocusNewSession(_ session: HolySession) {
        handleRosterSelect(session.id)
        Ghostty.moveFocus(to: session.surfaceView)
    }

    @discardableResult
    func createLocalSession() -> HolySession? {
        createSession(with: launchSpec(for: HolyLaunchProfile.localDefault()), origin: .directLaunch)
    }

    func setDefaultLaunchProfile(_ profile: HolyLaunchProfile) {
        guard launchProfiles.contains(where: { $0.id == profile.id }) else { return }
        defaultLaunchProfileID = profile.id
        persistLaunchProfiles()
    }

    func defaultDirectory(for profile: HolyLaunchProfile) -> String {
        profile.launchSpec.workingDirectory?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfBlank
            ?? HolyLocalTmuxDefaults.workingDirectory
    }

    func presentShellFolderLaunchSheet() {
        let profile = defaultLaunchProfile ?? HolyLaunchProfile.localDefault()
        launchSheetDraft = .init(
            mode: .shell,
            selectedProfileID: profile.id,
            workingDirectory: defaultDirectory(for: profile)
        )
        launchSheetErrorMessage = nil
        launchSheetPresented = true
    }

    func presentHarnessLaunchSheet(_ kind: HolyHarnessKind) {
        let profile = defaultLaunchProfile ?? HolyLaunchProfile.localDefault()
        launchSheetDraft = .init(
            mode: .harness(kind),
            selectedProfileID: profile.id,
            workingDirectory: defaultDirectory(for: profile)
        )
        launchSheetErrorMessage = nil
        launchSheetPresented = true
    }

    func selectLaunchSheetHost(profileID: UUID) {
        let previousProfile = launchSheetDraft.selectedProfileID.flatMap { id in
            launchProfiles.first(where: { $0.id == id })
        } ?? defaultLaunchProfile ?? HolyLaunchProfile.localDefault()
        guard let nextProfile = launchProfiles.first(where: { $0.id == profileID }) else { return }

        let previousDefaultDir = defaultDirectory(for: previousProfile)
        let currentTrimmed = launchSheetDraft.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        launchSheetDraft.selectedProfileID = nextProfile.id
        if currentTrimmed.isEmpty || currentTrimmed == previousDefaultDir {
            launchSheetDraft.workingDirectory = defaultDirectory(for: nextProfile)
        }
        launchSheetErrorMessage = nil
    }

    func recentDirectories(for profile: HolyLaunchProfile) -> [String] {
        let targetDestination = profile.launchSpec.transport.normalized.sshDestination
        var seen = Set<String>()
        var result: [String] = []

        func appendIfValid(_ raw: String?) {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  trimmed.hasPrefix("/"),
                  seen.insert(trimmed).inserted else {
                return
            }
            result.append(trimmed)
        }

        appendIfValid(defaultDirectory(for: profile))

        for session in sessions {
            let transport = session.record.launchSpec.transport.normalized
            if profile.isRemote {
                guard transport.isRemote, transport.sshDestination == targetDestination else { continue }
            } else {
                guard !transport.isRemote else { continue }
            }
            appendIfValid(session.workingDirectory ?? session.record.launchSpec.workingDirectory)
        }

        for archived in archivedSessions {
            let transport = archived.record.launchSpec.transport.normalized
            if profile.isRemote {
                guard transport.isRemote, transport.sshDestination == targetDestination else { continue }
            } else {
                guard !transport.isRemote else { continue }
            }
            appendIfValid(archived.record.launchSpec.workingDirectory)
        }

        return result
    }

    func dismissLaunchSheet() {
        launchSheetPresented = false
        launchSheetErrorMessage = nil
    }

    @discardableResult
    func launchFromSheetDraft() -> HolySession? {
        guard !launchSheetChecking else { return nil }
        if launchSheetDraft.hasNewlineInOptions {
            launchSheetErrorMessage = "Flags must fit on a single line."
            return nil
        }

        let profile = launchSheetDraft.selectedProfileID.flatMap { id in
            launchProfiles.first(where: { $0.id == id })
        } ?? defaultLaunchProfile ?? HolyLaunchProfile.localDefault()

        let rawDirectory = launchSheetDraft.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawDirectory.isEmpty else {
            launchSheetErrorMessage = "Enter a starting directory."
            return nil
        }

        let resolvedDirectory: String
        if profile.isRemote {
            if rawDirectory == "~" || rawDirectory.hasPrefix("~/") {
                if let remoteHome = inferredRemoteHomeDirectory(for: profile) {
                    let suffix = rawDirectory == "~" ? "" : String(rawDirectory.dropFirst(1))
                    resolvedDirectory = remoteHome + suffix
                } else {
                    launchSheetErrorMessage = "Enter an absolute path starting with / on remote hosts."
                    return nil
                }
            } else if rawDirectory.hasPrefix("/") {
                resolvedDirectory = rawDirectory
            } else {
                launchSheetErrorMessage = "Enter an absolute path starting with / on remote hosts."
                return nil
            }
        } else {
            let expanded = (rawDirectory as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/") else {
                launchSheetErrorMessage = "Enter an absolute path or ~/ path."
                return nil
            }
            resolvedDirectory = expanded
        }

        let folderTitle = URL(fileURLWithPath: resolvedDirectory).lastPathComponent.nilIfBlank ?? nextShellTitle()
        let spec = launchSheetDraft.launchSpec(profile: profile, directory: resolvedDirectory, title: folderTitle)

        if spec.runtime == .antigravity {
            launchSheetChecking = true
            launchSheetErrorMessage = nil
            let capturedDraft = launchSheetDraft
            Task { [weak self] in
                guard let self else { return }
                defer { self.launchSheetChecking = false }
                do {
                    try await HolyAntigravityLaunch.requireReady(command: spec.command ?? "agy",
                        directory: resolvedDirectory, remoteHost: spec.transport.isRemote ? spec.transport.normalized.sshDestination : nil,
                        environment: spec.environment, socketName: spec.tmux?.socketName)
                    // Editing or dismissing while readiness is in flight revokes
                    // this launch intent; never launch a stale project/profile.
                    guard self.launchSheetPresented, self.launchSheetDraft == capturedDraft else { return }
                    _ = self.finishSheetLaunch(spec)
                } catch {
                    if self.launchSheetPresented, self.launchSheetDraft == capturedDraft {
                        self.launchSheetErrorMessage = error.localizedDescription
                    }
                }
            }
            return nil
        }
        return finishSheetLaunch(spec)
    }

    private func finishSheetLaunch(_ spec: HolySessionLaunchSpec) -> HolySession? {
        guard let session = createSession(with: spec, origin: .directLaunch) else {
            launchSheetErrorMessage = "Couldn’t start session."
            return nil
        }
        revealAndFocusNewSession(session)
        launchSheetPresented = false
        launchSheetErrorMessage = nil
        return session
    }

    private func inferredRemoteHomeDirectory(for profile: HolyLaunchProfile) -> String? {
        for candidate in recentDirectories(for: profile) {
            let parts = candidate.split(separator: "/", omittingEmptySubsequences: true)
            if parts.count >= 2, ["Users", "home"].contains(String(parts[0])) {
                return "/\(parts[0])/\(parts[1])"
            }
        }
        return nil
    }

    func relaunch(_ archivedSession: HolyArchivedSession) {
        // Cold-boot rows must resume the exact provider conversation.
        // Replaying the original launch command would silently open a fresh
        // one, so those rows route through the restore engine (resolver,
        // candidate picker, verified adoption) instead.
        if Self.isCrashRestoreCandidate(archivedSession) {
            historyPresented = false
            presentRestore()
            return
        }

        var relaunchDraft = makeDraft(from: archivedSession.record.launchSpec)
        relaunchDraft.useTmuxBacking = true
        if relaunchDraft.transportKind == .ssh {
            // Relaunch is an explicit new hosted execution. Existing archived
            // sessions are re-adopted by Hosts/Sync using their exact identity.
            relaunchDraft.tmuxCreateIfMissing = true
            relaunchDraft.tmuxSessionName = ""
        }
        resolveAndCreateSession(
            with: relaunchDraft.launchSpec,
            origin: .archiveRelaunch,
            relaunchedFrom: archivedSession
        )
    }

    // MARK: - Crash restore

    nonisolated static func isCrashRestoreCandidate(_ archivedSession: HolyArchivedSession) -> Bool {
        guard archivedSession.record.launchSpec.transport.kind == .local else { return false }
        guard let reason = archivedSession.recoveryReason else { return false }
        return reason.hasPrefix(HolySessionSupervisor.coldBootRecoveryReasonPrefix)
            || reason.hasPrefix("Recovery archived this session because its tmux session is no longer available:")
            || reason.hasPrefix("Recovery archived this session because Holy could not inspect its tmux server for ")
    }

    /// Rows persisted before the boot-batch marker existed carry no batch id.
    /// One supervisor cold-boot pass writes its rows within seconds, and
    /// distinct reboots sit hours apart, so for those legacy rows proximity
    /// to the newest candidate is the only available batch boundary.
    nonisolated static let legacyColdBootClusterWindow: TimeInterval = 10 * 60

    /// Splits cold-boot candidates into the most recent boot event (`fresh`)
    /// and everything earlier (`older`), newest first in both. Batch-stamped
    /// rows scope by exact id; legacy nil-id rows fall back to clustering
    /// within `legacyColdBootClusterWindow` of the newest candidate.
    nonisolated static func crashRestoreBatch(
        from archivedSessions: [HolyArchivedSession]
    ) -> HolyCrashRestoreBatch {
        let candidates = archivedSessions
            .filter(isCrashRestoreCandidate)
            .sorted { $0.archivedAt > $1.archivedAt }
        guard let newest = candidates.first else { return .empty }

        let isInNewestBootBatch: (HolyArchivedSession) -> Bool
        if let batchID = newest.recoveryBootBatchID {
            isInNewestBootBatch = { $0.recoveryBootBatchID == batchID }
        } else {
            let horizon = newest.archivedAt.addingTimeInterval(-legacyColdBootClusterWindow)
            isInNewestBootBatch = { $0.recoveryBootBatchID == nil && $0.archivedAt >= horizon }
        }

        var fresh: [HolyArchivedSession] = []
        var older: [HolyArchivedSession] = []
        for candidate in candidates {
            if isInNewestBootBatch(candidate) {
                fresh.append(candidate)
            } else {
                older.append(candidate)
            }
        }
        return .init(fresh: fresh, older: older)
    }

    /// When the last shutdown is known, fresh is exactly its batch: possibly
    /// empty once everything in it was restored: and never an older group
    /// promoted by recency. Without a ledger (first launch of this build)
    /// the newest-batch law above still governs.
    nonisolated static func crashRestoreBatch(
        from archivedSessions: [HolyArchivedSession],
        freshBatchID: UUID?
    ) -> HolyCrashRestoreBatch {
        guard let freshBatchID else { return crashRestoreBatch(from: archivedSessions) }
        let candidates = archivedSessions
            .filter(isCrashRestoreCandidate)
            .sorted { $0.archivedAt > $1.archivedAt }
        return .init(
            fresh: candidates.filter { $0.recoveryBootBatchID == freshBatchID },
            older: candidates.filter { $0.recoveryBootBatchID != freshBatchID }
        )
    }

    var crashRestoreBatch: HolyCrashRestoreBatch {
        Self.crashRestoreBatch(from: archivedSessions, freshBatchID: lastShutdown?.interruptionBatchID)
    }

    // MARK: - Crash restore: freshness keyed on reality

    /// The last shutdown as reconciled at launch. Nil until a previous run
    /// of this build left a liveness ledger behind.
    @Published private(set) var lastShutdown: HolyRestoreShutdownEvent?
    /// Every restore pass ever recorded, newest first. Session History
    /// renders it; the engine appends to it through the adapter.
    @Published private(set) var restoreRuns: [HolyRestoreRunRecord] = []

    /// Where restore keeps its own files (the liveness ledger and the run
    /// log). The app's data container by default; tests pass a temp dir.
    private let restoreStateDirectory: URL
    /// The kernel's identity for THIS boot, read once.
    private let currentBoot = HolyBootIdentity.current()
    /// The previous run's ledger, read once at launch and kept: a later
    /// re-reconcile must never mistake this run's own ledger for it.
    private var restoreLedgerAtLaunch: HolyRestoreLivenessLedger?
    private var restoreLaunchStartedAt: Date?
    /// Every session seen in the roster during this run. A session that was
    /// live at any point since launch was not interrupted by the last
    /// shutdown, whatever happens to it later.
    private var sessionsObservedLiveThisRun: Set<UUID> = []
    /// Local tmux sessions detached from the window while tmux kept running
    /// them, keyed by Holy id. Killing, re-attaching or deleting one settles
    /// its record; everything else here is lost if the tmux server dies.
    private var detachedLiveSessionsBySourceID: [UUID: HolyRestoreLivenessLedger.LiveSession] = [:]
    /// The previous run's detached sessions that tmux still ran at launch.
    private var stillRunningDetachedSourceIDs: Set<UUID> = []
    private let detachedLivenessProbe: ([HolyRestoreLivenessLedger.LiveSession]) -> Set<UUID>
    /// The sessions the ledger on disk currently names, to skip rewrites
    /// (each write is an F_FULLFSYNC) when membership did not change.
    private var restoreLedgerWrittenMembership: RestoreLedgerMembership?

    private struct RestoreLedgerMembership: Equatable {
        let liveIDs: Set<UUID>
        let detached: [HolyRestoreLivenessLedger.LiveSession]
    }

    static let restoreFreshnessLogger = Logger(
        subsystem: "org.holyghostty.app",
        category: "HolyRestoreFreshness"
    )

    private var restoreLivenessLedgerURL: URL {
        HolyRestoreLivenessLedgerStore.url(in: restoreStateDirectory)
    }

    private var restoreRunLogURL: URL {
        HolyRestoreRunLogStore.url(in: restoreStateDirectory)
    }

    /// Launch-time reconciliation: reads the previous run's ledger once, asks
    /// tmux which of its detached sessions still run, renews the interruption
    /// record of every session it saw live that is archived now, loads the run
    /// history, writes this boot's ledger, and keeps the ledger current from
    /// then on. The caller persists.
    func reconcileRestoreFreshnessAtLaunch(launchStartedAt: Date, now: Date = .now) {
        restoreLaunchStartedAt = launchStartedAt
        restoreLedgerAtLaunch = HolyRestoreLivenessLedgerStore.load(from: restoreLivenessLedgerURL)
        adoptDetachedSessionsFromPreviousRun()
        sessionsObservedLiveThisRun = Set(sessions.map(\.id))
        reconcileRestoreFreshness(now: now)
        restoreRuns = HolyRestoreRunLogStore.load(from: restoreRunLogURL)
        writeRestoreLivenessLedger(sessions: sessions)
        installRestoreLivenessObservers()
    }

    /// Idempotent: safe to run again whenever the sheet opens, so an archive
    /// that appeared after launch for a session the ledger saw live (and
    /// that was never live in this run) still joins the fresh batch.
    /// Returns whether any archive changed; the caller persists.
    @discardableResult
    func reconcileRestoreFreshness(now: Date = .now) -> Bool {
        guard let launchStartedAt = restoreLaunchStartedAt else { return false }
        sessionsObservedLiveThisRun.formUnion(sessions.map(\.id))

        let reconciliation = HolyRestoreFreshness.reconcile(
            archivedSessions: archivedSessions,
            liveSessionIDs: sessionsObservedLiveThisRun,
            stillRunningDetachedSourceIDs: stillRunningDetachedSourceIDs,
            ledger: restoreLedgerAtLaunch,
            currentBoot: currentBoot,
            launchStartedAt: launchStartedAt,
            preferredBatchID: lastShutdown?.interruptionBatchID,
            now: now
        )
        lastShutdown = reconciliation.shutdown
        if let shutdown = reconciliation.shutdown {
            Self.restoreFreshnessLogger.error(
                "reconcile: kind=\(shutdown.kind.rawValue, privacy: .public) liveAtExit=\(shutdown.liveAtExitCount) interrupted=\(shutdown.interruptedSourceSessionIDs.count) renewed=\(shutdown.renewedArchiveIDs.count) batch=\(shutdown.interruptionBatchID?.uuidString ?? "none", privacy: .public) boot=\(self.currentBoot.sessionUUID ?? "unknown", privacy: .public)"
            )
        } else {
            Self.restoreFreshnessLogger.error("reconcile: no previous ledger; the sweep's batch law stands")
        }

        guard reconciliation.didChange else { return false }
        archivedSessions = reconciliation.archivedSessions
        return true
    }

    /// Sessions that survived detached stay on record, across any number of
    /// clean relaunches, until a reboot or a server death takes them. A
    /// reboot needs no probe: no local tmux server outlives it.
    private func adoptDetachedSessionsFromPreviousRun() {
        guard let ledger = restoreLedgerAtLaunch, !ledger.detachedLiveSessions.isEmpty,
              ledger.shutdownKind(currentBoot: currentBoot) != .reboot else { return }
        let detached = ledger.detachedLiveSessions
        stillRunningDetachedSourceIDs = detachedLivenessProbe(detached)
        for entry in detached where stillRunningDetachedSourceIDs.contains(entry.sourceSessionID) {
            detachedLiveSessionsBySourceID[entry.sourceSessionID] = entry
        }
        Self.restoreFreshnessLogger.error(
            "detached: previous=\(detached.count) stillRunning=\(self.stillRunningDetachedSourceIDs.count)"
        )
    }

    /// Called before the rows leave the roster, so the write that records the
    /// new roster records these with it. A surface that never started is
    /// unknown, not exited; the next launch asks tmux either way.
    private func recordDetachedWhileLive(_ detaching: [HolySession]) {
        for session in detaching where !session.surfaceView.processProvablyExited {
            let entry = Self.restoreLedgerEntry(for: session)
            guard entry.localTmuxTarget != nil else { continue }
            detachedLiveSessionsBySourceID[session.id] = entry
        }
    }

    /// A killed session was ended on purpose and is never offered back.
    private func forgetDetachedSession(killed identity: HolyTmuxLiveIdentity) {
        guard !identity.transport.isRemote else { return }
        let target = HolyRestoreDetachedLiveness.Target(
            socketName: identity.socketName, sessionName: identity.sessionName
        )
        setDetachedLiveSessions(detachedLiveSessionsBySourceID.filter { $0.value.localTmuxTarget != target })
    }

    /// Runs after every roster or archive change: re-attached, restored and
    /// deleted sessions stop being detached ones.
    private func dropSettledDetachedSessions() {
        guard !detachedLiveSessionsBySourceID.isEmpty else { return }
        setDetachedLiveSessions(HolyRestoreDetachedLiveness.standing(
            detachedLiveSessionsBySourceID,
            attached: sessions.map(Self.restoreLedgerEntry),
            archivedSourceIDs: Set(archivedSessions.map(\.sourceSessionID))
        ))
    }

    private func setDetachedLiveSessions(_ detached: [UUID: HolyRestoreLivenessLedger.LiveSession]) {
        guard detached != detachedLiveSessionsBySourceID else { return }
        detachedLiveSessionsBySourceID = detached
        writeRestoreLivenessLedgerIfChanged(sessions: sessions)
    }

    private static func restoreLedgerEntry(for session: HolySession) -> HolyRestoreLivenessLedger.LiveSession {
        let spec = session.record.launchSpec
        return .init(
            sourceSessionID: session.id,
            title: session.title,
            isLocal: spec.transport.kind == .local,
            tmuxSocketName: spec.tmux?.normalized.socketName,
            tmuxSessionName: spec.tmux?.normalized.sessionName
        )
    }

    /// Nothing is written before launch has read the previous run's ledger.
    private func writeRestoreLivenessLedgerIfChanged(sessions liveSessions: [HolySession]) {
        guard restoreLaunchStartedAt != nil else { return }
        let entries = liveSessions.map(Self.restoreLedgerEntry)
        guard restoreLedgerWrittenMembership != restoreLedgerMembership(entries) else { return }
        writeRestoreLivenessLedger(sessions: liveSessions)
    }

    private func restoreLedgerMembership(
        _ entries: [HolyRestoreLivenessLedger.LiveSession]
    ) -> RestoreLedgerMembership {
        .init(
            liveIDs: Set(entries.map(\.sourceSessionID)),
            detached: HolyRestoreDetachedLiveness.ordered(
                HolyRestoreDetachedLiveness.standing(detachedLiveSessionsBySourceID, attached: entries)
            )
        )
    }

    /// The store's own record of what is live right now, under this boot.
    /// Built from the sessions handed in (the `@Published` stream delivers
    /// the NEW value before the property changes, so the property itself
    /// must not be read there).
    private func writeRestoreLivenessLedger(sessions liveSessions: [HolySession], cleanExitAt: Date? = nil) {
        let entries = liveSessions.map(Self.restoreLedgerEntry)
        let membership = restoreLedgerMembership(entries)
        let ledger = HolyRestoreLivenessLedger(
            boot: currentBoot,
            recordedAt: .now,
            liveSessions: entries,
            detachedLiveSessions: membership.detached,
            cleanExitAt: cleanExitAt,
            lastInterruptionBatchID: lastShutdown?.interruptionBatchID,
            lastInterruptionKind: lastShutdown?.kind,
            lastInterruptionBoot: lastShutdown?.currentBoot
        )
        do {
            try HolyRestoreLivenessLedgerStore.save(ledger, to: restoreLivenessLedgerURL)
            restoreLedgerWrittenMembership = membership
        } catch {
            Self.restoreFreshnessLogger.error(
                "ledger: write failed: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private func installRestoreLivenessObservers() {
        $sessions
            .removeDuplicates { Set($0.map(\.id)) == Set($1.map(\.id)) }
            .dropFirst()
            .sink { [weak self] liveSessions in
                guard let self else { return }
                self.sessionsObservedLiveThisRun.formUnion(liveSessions.map(\.id))
                self.writeRestoreLivenessLedgerIfChanged(sessions: liveSessions)
            }
            .store(in: &cancellables)

        // An orderly quit is the one exit the app can vouch for. An
        // installer kill (SIGTERM) or a crash never reaches this, which is
        // exactly how the next launch tells the two apart.
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                self.writeRestoreLivenessLedger(sessions: self.sessions, cleanExitAt: .now)
            }
            .store(in: &cancellables)
    }

    /// Appends one restore pass to the durable run log and publishes it.
    func recordRestoreRun(_ run: HolyRestoreRunRecord) throws {
        var next = restoreRuns.filter { $0.id != run.id }
        next.insert(run, at: 0)
        try HolyRestoreRunLogStore.save(next, to: restoreRunLogURL)
        restoreRuns = next
        HolyGitHubInboxSource.logger.error(
            "lifecycle: restore run \(run.trigger.rawValue, privacy: .public) requested=\(run.requestedCount) restored=\(run.restoredCount) failed=\(run.failedCount) skipped=\(run.skippedCount)"
        )
    }

    /// Seeds roster and archive state without touching any repository, so a
    /// test can exercise freshness reconciliation against fixtures.
    func applySessionStoreStateForTesting(_ state: HolySessionStoreState) {
        applySessionStoreState(state)
    }

    func applyAgentStateSnapshotForTesting(_ snapshot: HolyTmuxAgentStateSnapshot) {
        applyAgentStateSnapshot(snapshot)
    }

    /// The banner speaks only for the freshest boot batch, parents only:
    /// older unrestored interruptions never inflate its count or summon it,
    /// and neither do the helper shells a sub-agent run left behind. A boot
    /// batch made entirely of helpers raises no alarm: nothing a human
    /// named was lost: and stays reachable through the View menu and
    /// Session History, which enable on any cold-boot archive.
    nonisolated static func shouldOfferCrashRestore(
        bannerDismissed: Bool,
        restorePresented: Bool,
        freshParentCount: Int
    ) -> Bool {
        !bannerDismissed && !restorePresented && freshParentCount > 0
    }

    /// Fingerprint the current crash batch so banner dismissal survives relaunches. Use the
    /// boot ID for stamped rows and the newest archive timestamp for legacy rows. A new crash
    /// produces a new fingerprint and therefore a new banner.
    nonisolated static func crashRestoreBatchFingerprint(
        _ batch: HolyCrashRestoreBatch
    ) -> String? {
        guard let newest = batch.fresh.first else { return nil }
        if let batchID = newest.recoveryBootBatchID {
            return "batch:\(batchID)"
        }
        return "legacy:\(Int(newest.archivedAt.timeIntervalSince1970))"
    }

    private static let dismissedRestoreBatchDefaultsKey =
        "holy.restore.dismissedBatchFingerprint.v1"

    var shouldOfferCrashRestore: Bool {
        let batch = crashRestoreBatch
        let durablyDismissed = Self.crashRestoreBatchFingerprint(batch) != nil
            && Self.crashRestoreBatchFingerprint(batch)
                == UserDefaults.standard.string(forKey: Self.dismissedRestoreBatchDefaultsKey)
        return Self.shouldOfferCrashRestore(
            bannerDismissed: restoreBannerDismissed || durablyDismissed,
            restorePresented: restorePresented,
            freshParentCount: batch.freshParentCount
        )
    }

    var nonCrashArchivedSessions: [HolyArchivedSession] {
        let batch = crashRestoreBatch
        let candidateIDs = Set((batch.fresh + batch.older).map(\.id))
        return archivedSessions
            .filter { !candidateIDs.contains($0.id) }
            .sorted { $0.archivedAt > $1.archivedAt }
    }

    func presentRestore(scrollTo target: HolyRestoreSectionTarget? = nil) {
        // Archives that appeared after launch for sessions the ledger saw
        // live join the fresh batch before the plan is built from it.
        if reconcileRestoreFreshness() {
            persist()
        }
        restoreScrollTarget = target
        restoreScrollRevision &+= 1
        restoreEngine.buildPlan()
        restorePresented = true
        Task { [weak self] in
            await self?.restoreEngine.runPreflight()
        }
    }

    func dismissRestoreBanner() {
        restoreBannerDismissed = true
        // Durable: this batch stays dismissed across relaunches; the durable
        // View ▸ Restore Sessions… entry remains the road back, and a NEW
        // crash batch re-arms the banner by fingerprint.
        if let fingerprint = Self.crashRestoreBatchFingerprint(crashRestoreBatch) {
            UserDefaults.standard.set(
                fingerprint,
                forKey: Self.dismissedRestoreBatchDefaultsKey
            )
        }
    }

    /// Restore persists identities and resume commands onto the archived
    /// record the moment they are decided, so retries and later cold boots
    /// replay the same exact conversation, never a fresh one.
    func updateArchivedSessionLaunchSpecForRestore(
        archiveID: UUID,
        launchSpec: HolySessionLaunchSpec
    ) {
        guard let index = archivedSessions.firstIndex(where: { $0.id == archiveID }) else { return }
        archivedSessions[index].record.launchSpec = launchSpec
        archivedSessions[index].record.updatedAt = .now
        persist()
    }

    func persistRecoveryLaunchSpec(archiveID: UUID, launchSpec: HolySessionLaunchSpec) throws {
        guard let archived = archivedSessions.first(where: { $0.id == archiveID }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        updateArchivedSessionLaunchSpecForRestore(archiveID: archiveID, launchSpec: launchSpec)
        var record = archived.record
        record.launchSpec = launchSpec
        do {
            try HolyHostLinkOperationsAdapter.requirePersisted(record, includingArchived: true)
        } catch {
            if let index = archivedSessions.firstIndex(where: { $0.id == archiveID }) {
                archivedSessions[index].record = archived.record
                persist()
            }
            throw error
        }
    }

    /// Adopts a verified-live restored session into the roster through the
    /// supervisor's readopt path, preserving the Holy UUID, note, title,
    /// and Today pin, and retiring the archive row.
    func attachRestoredArchivedSession(
        archiveID: UUID,
        launchSpec: HolySessionLaunchSpec
    ) -> Bool {
        guard let archivedSession = archivedSessions.first(where: { $0.id == archiveID }),
              let result = sessionSupervisor.readoptArchivedSession(
                  archivedSession,
                  with: launchSpec,
                  in: currentSessionStoreState
              ) else {
            return false
        }

        applySessionStoreState(result.state)
        persist(pendingEvents: result.pendingEvents)
        return true
    }

    func deleteArchive(_ archivedSession: HolyArchivedSession) {
        let result = sessionSupervisor.deleteArchive(archivedSession, in: currentSessionStoreState)
        applySessionStoreState(result.state)
        persist()
    }

    /// Bulk archive removal for "Clear older interruptions". Folds the exact
    /// primitive `deleteArchive` uses over every id, then applies and
    /// persists once: one removal mechanism, one write, no second code path
    /// that could drift from the Session History delete flow. Ids that no
    /// longer exist are simply absent from the fold.
    func deleteArchives(withIDs archiveIDs: [UUID]) {
        let targets = Set(archiveIDs)
        guard !targets.isEmpty else { return }

        var state = currentSessionStoreState
        let doomed = state.archivedSessions.filter { targets.contains($0.id) }
        guard !doomed.isEmpty else { return }

        for archivedSession in doomed {
            state = sessionSupervisor.deleteArchive(archivedSession, in: state).state
        }

        applySessionStoreState(state)
        persist()
    }

    func presentHistory() {
        historyPresented = false
        let historyOnly = nonCrashArchivedSessions
        if let selectedID = selectedArchivedSessionID,
           historyOnly.contains(where: { $0.id == selectedID }) {
            // Keep existing selection inside History.
        } else {
            selectedArchivedSessionID = historyOnly.first?.id ?? archivedSessions.first?.id
        }
        presentRestore(scrollTo: .history)
    }

    func toggleInboxPanel() {
        rightPanelSelection = HolyInboxPanelLayout.toggled(rightPanelSelection)
    }

    func presentTasks() {
        selectedTaskID = selectedTask?.id ?? externalTasks.first?.id
        tasksPresented = true
    }

    func presentRemoteHosts() {
        manageHostsPresented = false
        selectedRemoteHostID = selectedRemoteHost?.id ?? remoteHosts.first?.id
        // Opening the list is the moment it may be put in order. After that a
        // row keeps its place while discovery fills in around it.
        hosts.sortAllRows()
        remoteHostsPresented = true
        refreshHostsRowStatuses()
        refreshConnectionOverview()
    }

    func presentManageHosts(selecting hostID: UUID? = nil) {
        remoteHostsPresented = false
        selectedRemoteHostID = hostID ?? selectedRemoteHost?.id ?? remoteHosts.first?.id
        manageHostsPresented = true
    }

    func createAndPresentManageHosts() {
        createRemoteHost()
        presentManageHosts(selecting: selectedRemoteHostID)
    }

    nonisolated static func isHostConfigurationError(_ error: String) -> Bool {
        let lowercased = error.lowercased()
        return lowercased.contains("ssh destination")
            || lowercased.contains("cleanup blocks")
            || lowercased.contains("cleanup-blocked")
            || lowercased.contains("manage hosts")
            || lowercased.contains("host alias")
    }

    func createTask() {
        let task = HolyExternalTaskRecord(
            preferredWorkingDirectory: contextualWorkingDirectory,
            preferredRepositoryRoot: contextualRepositoryRoot
        )
        externalTasks.insert(task, at: 0)
        selectedTaskID = task.id
        persistTasks()
    }

    func createRemoteHost() {
        let host = HolyRemoteHostRecord()
        remoteHosts.insert(host, at: 0)
        selectedRemoteHostID = host.id
        persistRemoteHosts()
    }

    func importRemoteHostsFromSSHConfig() {
        Task { [weak self] in
            let importedHosts = await HolyRemoteHostImportService.shared.importSSHConfigHosts()
            await MainActor.run {
                self?.mergeImportedRemoteHosts(importedHosts, sourceLabel: "SSH Config")
            }
        }
    }

    func importRemoteHostsFromTailscale() {
        Task { [weak self] in
            let importedHosts = await HolyRemoteHostImportService.shared.importTailscaleHosts()
            await MainActor.run {
                self?.mergeImportedRemoteHosts(importedHosts, sourceLabel: "Tailscale")
            }
        }
    }

    func upsertTask(_ task: HolyExternalTaskRecord) {
        let normalizedTask = task.normalized()
        var updatedTask = normalizedTask
        updatedTask = HolyExternalTaskRecord(
            id: normalizedTask.id,
            sourceKind: normalizedTask.sourceKind,
            sourceLabel: normalizedTask.sourceLabel,
            externalID: normalizedTask.externalID,
            canonicalURL: normalizedTask.canonicalURL,
            title: normalizedTask.title,
            summary: normalizedTask.summary,
            preferredRuntime: normalizedTask.preferredRuntime,
            preferredWorkingDirectory: normalizedTask.preferredWorkingDirectory,
            preferredRepositoryRoot: normalizedTask.preferredRepositoryRoot,
            preferredCommand: normalizedTask.preferredCommand,
            preferredInitialInput: normalizedTask.preferredInitialInput,
            status: normalizedTask.status,
            linkedSessionID: normalizedTask.linkedSessionID,
            linkedSessionTitle: normalizedTask.linkedSessionTitle,
            linkedSessionPhase: normalizedTask.linkedSessionPhase,
            createdAt: normalizedTask.createdAt,
            updatedAt: .now,
            lastImportedAt: normalizedTask.lastImportedAt
        )

        if let index = externalTasks.firstIndex(where: { $0.id == updatedTask.id }) {
            externalTasks[index] = updatedTask
        } else {
            externalTasks.insert(updatedTask, at: 0)
        }

        selectedTaskID = updatedTask.id
        reconcileExternalTasks()
    }

    func deleteTask(_ task: HolyExternalTaskRecord) {
        externalTasks.removeAll { $0.id == task.id }
        if selectedTaskID == task.id {
            selectedTaskID = externalTasks.first?.id
        }
        persistTasks()
    }

    func upsertRemoteHost(_ host: HolyRemoteHostRecord) {
        let normalized = host.normalized()
        let normalizedHost = HolyRemoteHostRecord(
            id: host.id,
            label: normalized.label,
            sshDestination: normalized.sshDestination,
            tmuxSocketName: normalized.tmuxSocketName,
            createdAt: host.createdAt,
            updatedAt: .now,
            lastDiscoveredAt: host.lastDiscoveredAt
        )

        if let index = remoteHosts.firstIndex(where: { $0.id == normalizedHost.id }) {
            let previous = remoteHosts[index].normalized()
            if previous.sshDestination != normalizedHost.sshDestination || previous.tmuxSocketName != normalizedHost.tmuxSocketName {
                forgetHostsRestoreState(of: hosts.removeScope(.remote(host.id)))
            }
            remoteHosts[index] = normalizedHost
        } else {
            remoteHosts.insert(normalizedHost, at: 0)
        }

        selectedRemoteHostID = normalizedHost.id
        persistRemoteHosts()
        reconcileLaunchProfiles()
    }

    func deleteRemoteHost(_ host: HolyRemoteHostRecord) {
        Task { await HolyHostLinkHostsAdapter.shared.remove(hostID: host.id, destination: host.normalized().sshDestination) }
        remoteHosts.removeAll { $0.id == host.id }
        forgetHostsRestoreState(of: hosts.removeScope(.remote(host.id)))

        if selectedRemoteHostID == host.id {
            selectedRemoteHostID = remoteHosts.first?.id
        }

        persistRemoteHosts()
        reconcileLaunchProfiles()
    }

    func refreshConnectionOverview() {
        refreshLocalTmuxSessions()

        for host in remoteHosts where !host.sshDestination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            refreshRemoteSessions(for: host)
        }
    }

    func launchTask(_ task: HolyExternalTaskRecord) {
        resolveAndCreateSession(with: makeDraft(from: task).launchSpec, origin: .directLaunch)
    }

    func remoteSessions(for host: HolyRemoteHostRecord) -> [HolyDiscoveredTmuxSession] {
        hosts.sessions(for: .remote(host.id))
    }

    func remoteDiscoveryError(for host: HolyRemoteHostRecord) -> String? {
        hosts.activity(for: .remote(host.id)).error
    }

    func isRemoteDiscoveryBusy(for host: HolyRemoteHostRecord) -> Bool {
        hosts.activity(for: .remote(host.id)).isBusy
    }

    func refreshLocalTmuxSessions() {
        guard !localTmuxDiscoveryBusy else { return }

        let startedAt = Date()
        hosts.updateActivity(for: .local) {
            $0.isBusy = true
            $0.error = nil
            $0.progress = .init(socketCount: 0)
        }
        let discover = localDiscovery

        Task { [weak self] in
            do {
                var host = HolyRemoteHostRecord(
                    id: HolyLocalMachineIdentity.localHostID,
                    label: HolyLocalMachineIdentity.current.displayName,
                    sshDestination: "localhost",
                    tmuxSocketName: self?.localTmuxSourceOverride
                )
                host.knownTmuxSources = self?.knownHostsSources(for: .local, destination: nil) ?? []
                let sessions = try await discover(host) { [weak self] sessions, progress in
                    guard let self else { return }
                    // The list changes only where a row would be drawn
                    // differently. Counting progress repaints the status line.
                    self.publishHostsSessions(
                        progress.merging(sessions, retaining: self.discoveredLocalTmuxSessions), for: .local
                    )
                    self.hosts.updateActivity(for: .local) { $0.progress = progress }
                    self.refreshHostsRowStatusesIfShown()
                }
                await MainActor.run {
                    guard let self else { return }
                    let visible = self.localHostsDiscoveryProgress?
                        .merging(sessions, retaining: self.discoveredLocalTmuxSessions) ?? sessions
                    self.publishHostsSessions(visible, for: .local)
                    // Roster metadata follows this refresh's own inspections,
                    // never a remembered row and never a census row whose
                    // inspection failed: a census reports the directory a
                    // session was created in, not the one it is in now.
                    if self.applyDiscoveredLocalSessionMetadata(sessions) {
                        self.persist()
                    }
                    self.hosts.updateActivity(for: .local) {
                        $0.isBusy = false
                        $0.error = nil
                        $0.lastCompletedAt = .now
                    }
                    self.finishHostsRefresh(of: .local, startedAt: startedAt)
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.hosts.updateActivity(for: .local) {
                        $0.isBusy = false
                        $0.error = error.localizedDescription
                    }
                    self.markHostsRowsStale(in: .local)
                }
            }
        }
    }

    func refreshRemoteSessions(for host: HolyRemoteHostRecord) {
        let scope = HolyHostsScope.remote(host.id)
        guard !hosts.activity(for: scope).isBusy else { return }
        var host = host
        host.knownTmuxSources = knownHostsSources(for: scope, destination: host.normalized().sshDestination)

        let startedAt = Date()
        // A failed observation cannot erase the last known remote fleet.
        hosts.updateActivity(for: scope) {
            $0.isBusy = true
            $0.error = nil
            $0.progress = .init(socketCount: 0)
        }

        let discover = remoteDiscovery
        Task { [weak self] in
            do {
                let sessions = try await discover(host) { [weak self] sessions, progress in
                    guard let self, self.matchesRemoteHostsConfiguration(host), self.hosts.activity(for: scope).progress != nil else { return }
                    self.publishHostsSessions(progress.merging(sessions, retaining: self.hosts.sessions(for: scope)), for: scope)
                    self.hosts.updateActivity(for: scope) {
                        $0.progress = progress
                        if let failure = progress.failure {
                            $0.error = failure
                        } else if !progress.isStale {
                            $0.error = nil
                        }
                    }
                    self.refreshHostsRowStatusesIfShown()
                }
                await MainActor.run {
                    guard let self, self.matchesRemoteHostsConfiguration(host), self.hosts.activity(for: scope).progress != nil else { return }
                    self.publishHostsSessions(self.hosts.activity(for: scope).progress?.merging(sessions, retaining: self.hosts.sessions(for: scope)) ?? sessions, for: scope)
                    self.hosts.updateActivity(for: scope) {
                        $0.isBusy = false
                        $0.error = nil
                        $0.lastCompletedAt = $0.progress?.lastSuccessAt ?? .now
                    }
                    // A completed rich pass stamps the scopes it could inspect.
                    // Unavailable sibling scopes remain named in progress and
                    // never gain absence authority from this presentation date.
                    if let progress = self.hosts.activity(for: scope).progress,
                       !progress.coreInventoryOnly, !progress.isStale, progress.inspectedSocketCount > 0,
                       let completedAt = progress.lastSuccessAt,
                       let index = self.remoteHosts.firstIndex(where: {
                           $0.id == host.id && $0.normalized().sshDestination == host.normalized().sshDestination
                               && $0.normalized().tmuxSocketName == host.normalized().tmuxSocketName
                       }) {
                        self.remoteHosts[index].lastDiscoveredAt = completedAt
                        self.persistRemoteHosts()
                    }
                    self.finishHostsRefresh(of: scope, startedAt: startedAt)
                }
            } catch {
                await MainActor.run {
                    guard let self, self.matchesRemoteHostsConfiguration(host), self.hosts.activity(for: scope).progress != nil else { return }
                    self.hosts.updateActivity(for: scope) {
                        $0.isBusy = false
                        $0.error = error.localizedDescription
                    }
                    self.markHostsRowsStale(in: scope)
                }
            }
        }
    }

    private func markHostsRowsStale(in scope: HolyHostsScope) {
        publishHostsSessions(hosts.sessions(for: scope).map { session in
            var session = session
            session.isStale = true
            return session
        }, for: scope)
    }

    private func matchesRemoteHostsConfiguration(_ host: HolyRemoteHostRecord) -> Bool {
        remoteHosts.contains {
            $0.id == host.id && $0.normalized().sshDestination == host.normalized().sshDestination
                && $0.normalized().tmuxSocketName == host.normalized().tmuxSocketName
        }
    }

    private func knownHostsSources(for scope: HolyHostsScope, destination: String?) -> Set<String> {
        var sources = Set(hosts.sessions(for: scope).map { $0.tmuxSocketName ?? "default" })
        for session in sessions {
            let spec = session.record.launchSpec
            guard let tmux = spec.tmux,
                  spec.transport.normalized.sshDestination == destination else { continue }
            sources.insert(tmux.normalized.socketName ?? "default")
        }
        return sources
    }

    /// The one way an inventory reaches the Hosts list. A row that leaves the
    /// list takes its restore state with it, so a session that later appears
    /// under the same name starts clean.
    private func publishHostsSessions(_ sessions: [HolyDiscoveredTmuxSession], for scope: HolyHostsScope) {
        forgetHostsRestoreState(of: hosts.setSessions(sessions, for: scope))
    }

    private func forgetHostsRestoreState(of rowIDs: [String]) {
        for rowID in rowIDs {
            hostsRestoreFailures[rowID] = nil
            hostsConfirmedViewers[rowID] = nil
            hostsUnprovenViewers[rowID] = nil
        }
    }

    /// A proof that a viewer is attached is as old as the moment it was
    /// taken. A refresh that began after it brings newer word from the server.
    ///
    /// Locally that word is the client count, which speaks from here on. For
    /// a remote session a count of zero says nobody is attached, and ends the
    /// proof. Any other count says only that somebody is, so the host is
    /// asked about this exact viewer again and the proof stands or falls on
    /// its answer.
    private func finishHostsRefresh(of scope: HolyHostsScope, startedAt: Date) {
        let rows = hosts.rows(for: scope)
        switch scope {
        case .local:
            for row in rows where (hostsConfirmedViewers[row.id]?.confirmedAt).map({ $0 < startedAt }) == true {
                hostsConfirmedViewers[row.id] = nil
            }
        case let .remote(hostID):
            let route = remoteHosts.first(where: { $0.id == hostID })?.normalized().sshDestination
            var unverified: [(rowID: String, viewerID: UUID, identity: HolyHostLinkSessionIdentity)] = []
            for row in rows {
                guard let proof = hostsConfirmedViewers[row.id], proof.confirmedAt < startedAt else { continue }
                guard row.session.attachedClientCount > 0, let identity = row.session.liveIdentity else {
                    hostsConfirmedViewers[row.id] = nil
                    continue
                }
                unverified.append((row.id, proof.viewerID, identity))
            }
            if let route, !unverified.isEmpty {
                Task { [weak self] in await self?.reverifyHostsViewers(unverified, route: route) }
            } else {
                for entry in unverified { hostsConfirmedViewers[entry.rowID] = nil }
            }
        }
        refreshHostsRowStatusesIfShown()
    }

    /// Asks the host about each viewer whose proof a refresh has outlived.
    /// Only "attached", for that exact viewer, keeps the proof.
    private func reverifyHostsViewers(
        _ entries: [(rowID: String, viewerID: UUID, identity: HolyHostLinkSessionIdentity)],
        route: String
    ) async {
        guard !entries.isEmpty else {
            refreshHostsRowStatusesIfShown()
            return
        }
        let restore = hostsRestore
        let statuses = await withTaskGroup(of: (String, UUID, String?).self) { group in
            for entry in entries {
                group.addTask {
                    let status = try? await restore.remoteViewerStatus(route, entry.identity, entry.viewerID)
                    return (entry.rowID, entry.viewerID, status)
                }
            }
            var collected: [(String, UUID, String?)] = []
            collected.reserveCapacity(entries.count)
            for await item in group {
                collected.append(item)
            }
            return collected
        }
        for (rowID, viewerID, status) in statuses {
            // A restore may have proven a newer viewer while the host was asked.
            guard hostsConfirmedViewers[rowID]?.viewerID == viewerID else { continue }
            hostsConfirmedViewers[rowID] = status == "attached" ? (viewerID, .now) : nil
        }
        refreshHostsRowStatusesIfShown()
    }

    // MARK: - Hosts restore

    /// Restores one Hosts row. When it succeeds and is still the newest
    /// request, its terminal comes forward and Hosts closes. A failure leaves
    /// Hosts open with the reason on the row.
    func requestHostsRestore(_ session: HolyDiscoveredTmuxSession, on host: HolyRemoteHostRecord?) {
        let request = UUID()
        hostsFocusRequest = request
        Task { [weak self] in
            guard let self else { return }
            let outcome = await self.restoreDiscoveredSession(session, on: host)
            // Hosts dismissed while this was connecting: the terminal is
            // restored all the same, and whatever the user moved on to keeps
            // the keyboard.
            guard let sessionID = outcome.sessionID, self.hostsFocusRequest == request,
                  self.remoteHostsPresented,
                  self.sessions.contains(where: { $0.id == sessionID }) else { return }
            self.hostsFocusRequest = nil
            self.handleRosterSelect(sessionID)
            self.remoteHostsPresented = false
        }
    }

    /// Restores the given rows of one connection and keeps Hosts open. Every
    /// row ends with one outcome. Rows that succeed leave the selection; rows
    /// that fail stay selected for a deliberate retry.
    func requestHostsBulkRestore(_ sessions: [HolyDiscoveredTmuxSession], on host: HolyRemoteHostRecord?) {
        // A bulk restore never brings a terminal forward on its own.
        hostsFocusRequest = nil
        Task { [weak self] in
            _ = await self?.restoreDiscoveredSessions(sessions, on: host)
        }
    }

    @discardableResult
    func restoreDiscoveredSessions(
        _ sessions: [HolyDiscoveredTmuxSession],
        on host: HolyRemoteHostRecord?
    ) async -> HolyHostsBulkRestore {
        var seen = Set<String>()
        let requested = sessions.filter { seen.insert($0.id).inserted }
        var report = HolyHostsBulkRestore(requested.map { (id: $0.id, title: $0.hostsDisplayTitle) })
        hosts.setBulkRestore(report)
        guard !requested.isEmpty else { return report }

        // One census per selected host/socket, one roster mutation and save.
        // Final proof belongs to each viewer and never blocks another viewer
        // from starting. The remote pane pool still bounds SSH admission.
        let observations = await hostsRestore.observeTargets(
            requested.map { HolyHostsRestoreTarget($0, on: host) }, host
        )
        let prepared = prepareHostsAttachments(requested, on: host, observations: observations)
        await withTaskGroup(of: (String, HolyHostsRestoreOutcome).self) { group in
            for next in requested {
                let observation = observations[next.id] ?? .unavailable("The host did not report this session.")
                group.addTask { @MainActor [weak self] in
                    let outcome = await self?.restoreDiscoveredSession(
                        next, on: host, observedTarget: observation, prepared: prepared[next.id]
                    )
                    return (next.id, outcome ?? .failed(.closedBeforeConnecting))
                }
            }
            while let (rowID, outcome) = await group.next() {
                report.record(outcome, for: rowID)
                if outcome.isSuccess { hosts.selection.remove(rowID) }
                hosts.setBulkRestore(report)
            }
        }
        return report
    }

    func dismissHostsBulkRestore() {
        hosts.setBulkRestore(nil)
    }

    /// The one path from a Hosts row to a usable terminal. At most one runs per
    /// row: a repeated request joins the attempt in flight.
    @discardableResult
    func restoreDiscoveredSession(
        _ session: HolyDiscoveredTmuxSession,
        on host: HolyRemoteHostRecord?
    ) async -> HolyHostsRestoreOutcome {
        await restoreDiscoveredSession(session, on: host, observedTarget: nil)
    }

    /// Only the batch path can supply its shared current census. Other
    /// callers must obtain fresh evidence through the public entry above.
    private func restoreDiscoveredSession(
        _ session: HolyDiscoveredTmuxSession,
        on host: HolyRemoteHostRecord?,
        observedTarget: HolyHostsTargetObservation?,
        prepared: HostsPreparedAttachment? = nil
    ) async -> HolyHostsRestoreOutcome {
        let rowID = session.id
        if let running = hostsRestoreTasks[rowID] {
            return await running.value
        }

        hostsRestoreFailures[rowID] = nil
        hostsRestoreAttemptsStarted += 1
        let attempt = Task { @MainActor [weak self] () -> HolyHostsRestoreOutcome in
            guard let self else { return .failed(.closedBeforeConnecting) }
            return await self.performHostsRestore(of: session, on: host, observedTarget: observedTarget, prepared: prepared)
        }
        hostsRestoreTasks[rowID] = attempt
        hosts.setStatus(.connecting, for: rowID)

        let outcome = await attempt.value
        hostsRestoreTasks[rowID] = nil
        if let failure = outcome.failure {
            // A row that left the list while it was connecting has nowhere to
            // show a reason, and must not hand one to a later namesake.
            if hosts.containsRow(rowID) { hostsRestoreFailures[rowID] = failure.summary }
            Self.hostsRestoreLogger.notice(
                "Hosts restore failed for \(session.sessionName, privacy: .public): \(failure.logSummary, privacy: .public)"
            )
        }
        refreshHostsRowStatuses()
        return outcome
    }

    private func performHostsRestore(
        of discovered: HolyDiscoveredTmuxSession,
        on host: HolyRemoteHostRecord?,
        observedTarget: HolyHostsTargetObservation? = nil,
        prepared: HostsPreparedAttachment? = nil
    ) async -> HolyHostsRestoreOutcome {
        let target = HolyHostsRestoreTarget(discovered, on: host)

        // Ask the server (or use this batch's census) before attaching. A row is
        // what discovery saw a moment ago; only the server knows what is true
        // now, and a name alone never selects a session.
        let attachedClientCount: Int
        let observation: HolyHostsTargetObservation
        if let observedTarget {
            observation = observedTarget
        } else {
            observation = await hostsRestore.observeTarget(target)
        }
        switch observation {
        case let .present(count):
            attachedClientCount = count
        case .absent:
            return .failed(.sessionEnded(host: target.hostLabel))
        case .replaced:
            return .failed(.sessionReplaced(host: target.hostLabel))
        case let .unavailable(detail):
            return .failed(.hostUnavailable(host: target.hostLabel, detail: detail))
        }

        let launchSpec = host.map { remoteTmuxLaunchSpec(for: discovered, on: $0) }
            ?? localTmuxLaunchSpec(for: discovered)
        guard let launchKey = HolyTmuxSessionKey(launchSpec: launchSpec),
              launchSpec.tmux?.normalized.createIfMissing == false else {
            return .failed(.terminalUnavailable)
        }

        let sessionID: UUID
        // Whether this restore put the row in the roster. Only then may it
        // take the row back out.
        var openedHere = false
        if let prepared {
            // Batch preparation is synchronous. If another action replaced
            // its viewer since then, this attempt must not adopt that action.
            guard let current = sessions.first(where: { $0.id == prepared.sessionID }),
                  current.viewerID == prepared.viewerID,
                  Self.identity(of: current.record.launchSpec, admits: discovered) else {
                return .failed(.closedBeforeConnecting)
            }
            sessionID = prepared.sessionID
            openedHere = true
        } else if let existing = hostsRosterSession(for: discovered, on: host, key: launchKey) {
            // The roster may already name another incarnation of this session
            // name. It is never retargeted to the one the row describes.
            guard Self.identity(of: existing.record.launchSpec, admits: discovered) else {
                return .failed(.rosterConflict(title: existing.displayTitle))
            }
            // A record Holy is still creating would be created, not restored.
            guard existing.record.launchSpec.tmux?.pendingCreateID == nil else {
                return .failed(.creationPending(title: existing.displayTitle))
            }
            let existingID = existing.id
            var askedViewer = existing.viewerID
            var evidence = await hostsViewerEvidence(existing, target: target, attachedClientCount: attachedClientCount)
            // Another path may have replaced the session object, and with it
            // the viewer, while the host was asked. The record is the same;
            // the answer is about the viewer it was asked for, and it says
            // nothing about a replacement. A replacement is asked about in
            // its own right, once: a terminal that changes again during that
            // question is left exactly as it is.
            guard var current = sessions.first(where: { $0.id == existingID }) else {
                return .failed(.closedBeforeConnecting)
            }
            if current.viewerID != askedViewer {
                askedViewer = current.viewerID
                evidence = await hostsViewerEvidence(current, target: target, attachedClientCount: attachedClientCount)
                guard let replacement = sessions.first(where: { $0.id == existingID }) else {
                    return .failed(.closedBeforeConnecting)
                }
                guard replacement.viewerID == askedViewer else {
                    return .failed(.hostUnavailable(
                        host: target.hostLabel,
                        detail: "The terminal was replaced while the host was asked about it, twice. Retry."
                    ))
                }
                current = replacement
            }
            switch evidence {
            case .connected:
                hostsUnprovenViewers[target.rowID] = nil
                if hosts.containsRow(target.rowID) { hostsConfirmedViewers[target.rowID] = (askedViewer, .now) }
                return .opened(sessionID: existingID)
            case let .unknown(detail):
                // The host could not be asked about this terminal, which may
                // be working. Nothing is detached or restarted on a question
                // that went unanswered.
                return .failed(.hostUnavailable(host: target.hostLabel, detail: detail))
            case .notConnected:
                break
            }
            if current.viewerState == .starting {
                // A pane already waiting for admission is the reconnection; a
                // second one would only queue behind it. The user has now
                // asked for this one, so it takes a user's turn.
                await current.promotePaneLaunch()
            } else if let failure = await reconnectHostsSession(current, to: discovered, launchSpec: launchSpec) {
                return .failed(failure)
            }
            sessionID = existingID
        } else if let archived = archivedSessions.first(where: {
            HolyTmuxSessionKey(launchSpec: $0.record.launchSpec) == launchKey
                && Self.identity(of: $0.record.launchSpec, admits: discovered)
        }) {
            guard let readopted = readoptArchivedSession(
                archived, discoveredLaunchSpec: launchSpec, synchronizedMetadata: discovered.synchronizedMetadata
            ) else {
                return .failed(.terminalUnavailable)
            }
            sessionID = readopted
            openedHere = true
        } else {
            guard let adopted = adoptDiscoveredSession(with: launchSpec) else {
                return .failed(.terminalUnavailable)
            }
            sessionID = adopted
            openedHere = true
        }

        let outcome = await confirmHostsViewer(of: sessionID, target: target, clientCountBefore: attachedClientCount)
        // The session ended or changed hands while the viewer was starting.
        // A terminal this restore opened must not stay on whatever answers to
        // the name now: it goes back to history, detached.
        if openedHere, let failure = outcome.failure, failure.isIdentityLoss,
           let opened = sessions.first(where: { $0.id == sessionID }) {
            archive(opened)
        }
        return outcome
    }

    private struct HostsPreparedAttachment: Sendable {
        let sessionID: UUID
        let viewerID: UUID
    }

    /// Adopt a census as one workspace mutation. These specs attach only:
    /// they cannot create a tmux session. Remote viewers within the warm cap
    /// enter the pane queue; overflow retains verified roster bindings without
    /// starting a PTY. Publish and save the complete roster once.
    /// Existing viewers still take the ordinary identity/turnover path below.
    private func prepareHostsAttachments(
        _ discovered: [HolyDiscoveredTmuxSession],
        on host: HolyRemoteHostRecord?,
        observations: [String: HolyHostsTargetObservation]
    ) -> [String: HostsPreparedAttachment] {
        persistenceBatchDepth += 1
        defer { finishPersistenceBatch() }
        var state = currentSessionStoreState
        var events: [HolySessionEventDraft] = []
        var prepared: [String: HostsPreparedAttachment] = [:]
        var liveRemoteViewers = state.sessions.filter {
            $0.record.launchSpec.transport.isRemote && !$0.isRemoteViewerHibernated
                && ($0.viewerState == .running || $0.viewerState == .starting || $0.paneAttachmentQueued)
        }.count
        for row in discovered {
            let spec = host.map { remoteTmuxLaunchSpec(for: row, on: $0) } ?? localTmuxLaunchSpec(for: row)
            guard hostsRestoreTasks[row.id] == nil,
                  case .some(.present) = observations[row.id],
                  spec.tmux?.createIfMissing == false,
                  let key = HolyTmuxSessionKey(launchSpec: spec) else { continue }
            if let existing = state.sessions.first(where: {
                HolyTmuxSessionKey(launchSpec: $0.record.launchSpec) == key
                    || (host != nil && row.liveIdentity != nil
                        && $0.record.launchSpec.transport.normalized.sshDestination == host?.normalized().sshDestination
                        && $0.record.launchSpec.tmux?.observedIdentity == row.liveIdentity)
            }) {
                // Repeating Attach All keeps an already adopted cold row cold.
                // Single-row Attach takes the ordinary wake path instead.
                if host != nil, existing.isRemoteViewerHibernated, row.liveIdentity != nil,
                   existing.record.launchSpec.tmux?.observedIdentity == row.liveIdentity {
                    prepared[row.id] = .init(sessionID: existing.id, viewerID: existing.viewerID)
                }
                continue
            }
            let hibernate = host != nil && row.liveIdentity != nil
                && bulkAttachWarmViewerCap.map { liveRemoteViewers >= $0 } == true
            let result: HolySessionCreationResult?
            if let archived = state.archivedSessions.first(where: {
                HolyTmuxSessionKey(launchSpec: $0.record.launchSpec) == key
                    && Self.identity(of: $0.record.launchSpec, admits: row)
            }) {
                let reconciled = reconciledArchivedLaunchSpec(
                    archived, discoveredLaunchSpec: spec, synchronizedMetadata: row.synchronizedMetadata
                )
                result = sessionSupervisor.readoptArchivedSession(archived, with: reconciled, in: state,
                    userAction: true, hibernateRemoteViewer: hibernate)
                if let result {
                    result.state.sessions.first(where: { $0.id == result.sessionID })?
                        .applyDiscoveredLaunchMetadata(from: reconciled, synchronizedMetadata: row.synchronizedMetadata,
                                                      refreshGitSnapshot: false)
                }
            } else {
                result = sessionSupervisor.createSession(with: spec, in: state, origin: .directLaunch,
                    userAction: true, hibernateRemoteViewer: hibernate)
            }
            guard let result, let viewer = result.state.sessions.first(where: { $0.id == result.sessionID }) else { continue }
            if host != nil, !viewer.isRemoteViewerHibernated { liveRemoteViewers += 1 }
            state = result.state
            events.append(contentsOf: result.pendingEvents)
            prepared[row.id] = .init(sessionID: result.sessionID, viewerID: viewer.viewerID)
        }
        if !prepared.isEmpty {
            state.selectedSessionID = selectedSessionID
            applySessionStoreState(state)
            persist(pendingEvents: events)
        }
        return prepared
    }

    /// The roster record a row stands for. A remote row is its incarnation: a
    /// session renamed on its host is still the same record, whatever name the
    /// row was drawn with. Everything else is found by host, socket and name.
    private func hostsRosterSession(
        for discovered: HolyDiscoveredTmuxSession,
        on host: HolyRemoteHostRecord?,
        key: HolyTmuxSessionKey
    ) -> HolySession? {
        if let host, let identity = discovered.liveIdentity {
            let route = host.normalized().sshDestination
            if let bound = sessions.first(where: {
                $0.record.launchSpec.tmux?.observedIdentity == identity
                    && $0.record.launchSpec.transport.normalized.sshDestination == route
            }) {
                return bound
            }
        }
        return sessions.first(where: { HolyTmuxSessionKey(launchSpec: $0.record.launchSpec) == key })
    }

    private enum HostsViewerEvidence {
        case connected
        case notConnected
        /// The host could not be asked. Nothing is known either way.
        case unknown(String)
    }

    /// Whether the roster's own viewer is on the session right now. A remote
    /// viewer is asked for by its exact id, so a client another machine holds
    /// on the same session never stands in for it. Local tmux reports clients
    /// only as a count, so a local viewer is held to the converge rule.
    private func hostsViewerEvidence(
        _ session: HolySession,
        target: HolyHostsRestoreTarget,
        attachedClientCount: Int
    ) async -> HostsViewerEvidence {
        guard session.holdsUsableConnection(attachedClientCount: attachedClientCount) else { return .notConnected }
        guard let route = target.route else {
            // A viewer the last attempt started and could not prove is not
            // proven by the count it failed on. Only a client more than that
            // says something has attached since.
            if let unproven = hostsUnprovenViewers[target.rowID], unproven.viewerID == session.viewerID,
               attachedClientCount <= unproven.clientCountBefore {
                return .notConnected
            }
            return .connected
        }
        guard let identity = session.record.launchSpec.tmux?.observedIdentity ?? target.identity else {
            return .notConnected
        }
        do {
            let status = try await hostsRestore.remoteViewerStatus(route, identity, session.viewerID)
            return status == "attached" ? .connected : .notConnected
        } catch {
            return .unknown(error.localizedDescription)
        }
    }

    /// A stored remote binding must be this exact incarnation, or be absent on
    /// a legacy record that discovery may still bind. Local records carry the
    /// name contract only.
    nonisolated private static func identity(
        of launchSpec: HolySessionLaunchSpec,
        admits discovered: HolyDiscoveredTmuxSession
    ) -> Bool {
        guard launchSpec.transport.isRemote, let stored = launchSpec.tmux?.observedIdentity else { return true }
        return stored == discovered.liveIdentity
    }

    /// Runs the existing reconnection path for a roster row whose viewer is
    /// gone. Returns the reason when that path declines.
    private func reconnectHostsSession(
        _ session: HolySession,
        to discovered: HolyDiscoveredTmuxSession,
        launchSpec: HolySessionLaunchSpec
    ) async -> HolyHostsRestoreFailure? {
        let sessionID = session.id
        let issueBefore = session.remoteAttachmentIssue
        var changed = session.applyDiscoveredTmuxIdentity(discovered)
        changed = session.applyDiscoveredLaunchMetadata(
            from: launchSpec,
            synchronizedMetadata: discovered.synchronizedMetadata
        ) || changed
        if changed { persist() }

        let reconnected: Bool
        if session.record.launchSpec.transport.isRemote {
            reconnected = await reconnectRemoteHostsSession(sessionID)
        } else {
            // The server said the session is there. If it has gone by the time
            // the viewer runs, the viewer fails; it never makes a new session.
            reconnected = await repairAttachment(sessionID: sessionID, userAction: true)
        }
        guard !reconnected else { return nil }
        // Only a reason this attempt produced. An older note on the row is
        // not why this one was declined.
        let issue = sessions.first(where: { $0.id == sessionID })?.remoteAttachmentIssue
        return .reconnectRefused(
            (issue != issueBefore ? issue : nil) ?? "Holy could not reconnect this terminal. Open Attach, then try again."
        )
    }

    private func reconnectRemoteHostsSession(_ sessionID: UUID) async -> Bool {
        if let reconnect = hostsRestore.reconnectRemoteSession {
            return await reconnect(sessionID)
        }
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return false }
        guard session.awaitsRemoteObservation else {
            return await repairAttachment(sessionID: sessionID, userAction: true)
        }
        // A session still waiting to be verified reconnects only on current
        // evidence from its host, the same order remote creation follows.
        let spec = session.record.launchSpec
        guard let route = spec.transport.normalized.sshDestination, let tmux = spec.tmux?.normalized else {
            return false
        }
        do {
            let evidence = try await HolyHostLinkHostsAdapter.shared.evidence(
                host: HolyRemoteHostRecord(
                    label: spec.transport.hostLabel ?? route,
                    sshDestination: route,
                    tmuxSocketName: tmux.observedIdentity?.socket ?? tmux.socketName
                ),
                timeout: Self.lifecycleIdentityBudget
            )
            return await repairAttachment(sessionID: sessionID, remoteEvidence: evidence, userAction: true)
        } catch {
            sessions.first(where: { $0.id == sessionID })?.remoteAttachmentIssue =
                "Could not verify this session before reconnecting: \(error.localizedDescription)"
            return false
        }
    }

    /// Re-links an archived record to its live session through the existing
    /// re-adoption path, keeping its notes, pins, task context and identity.
    /// Selection is left alone: the caller decides what comes forward.
    private func readoptArchivedSession(
        _ archivedSession: HolyArchivedSession,
        discoveredLaunchSpec launchSpec: HolySessionLaunchSpec,
        synchronizedMetadata: HolyTmuxSessionMetadataSnapshot
    ) -> UUID? {
        let reconciledLaunchSpec = reconciledArchivedLaunchSpec(
            archivedSession,
            discoveredLaunchSpec: launchSpec,
            synchronizedMetadata: synchronizedMetadata
        )
        guard let result = sessionSupervisor.readoptArchivedSession(
            archivedSession,
            with: reconciledLaunchSpec,
            in: currentSessionStoreState,
            userAction: true
        ) else {
            return nil
        }

        applySessionStoreState(result.state)
        sessions.first(where: { $0.id == result.sessionID })?
            .applyDiscoveredLaunchMetadata(
                from: reconciledLaunchSpec,
                synchronizedMetadata: synchronizedMetadata,
                refreshGitSnapshot: false
            )
        persist(pendingEvents: result.pendingEvents)
        return result.sessionID
    }

    /// Adds a roster row for a discovered session Holy has never held, the way
    /// Sync adopts one: attach only, never create, and selection left alone.
    private func adoptDiscoveredSession(with launchSpec: HolySessionLaunchSpec) -> UUID? {
        guard launchSpec.tmux?.createIfMissing == false,
              let result = sessionSupervisor.createSession(
                with: launchSpec, in: currentSessionStoreState, origin: .directLaunch, userAction: true
              ) else {
            return nil
        }
        var state = result.state
        state.selectedSessionID = selectedSessionID
        applySessionStoreState(state)
        persist(pendingEvents: result.pendingEvents)
        return result.sessionID
    }

    /// Waits for proof that the viewer is attached, or for the reason it is
    /// not. A remote viewer is proven by Host Link for that exact viewer. A
    /// local tmux server reports clients only as a count, so a local viewer is
    /// proven by its running process together with the server counting one
    /// client more than it did before the viewer started.
    ///
    /// Queue time is not an attachment failure. The proof budget starts only
    /// when the viewer process starts. Queue rejection, cancellation and
    /// terminal exit are observed independently of that budget.
    private func confirmHostsViewer(
        of sessionID: UUID,
        target: HolyHostsRestoreTarget,
        clientCountBefore: Int
    ) async -> HolyHostsRestoreOutcome {
        let clock = ContinuousClock()
        var deadline = clock.now + hostsRestore.confirmationBudget
        var startedViewerID: UUID?

        while true {
            guard !Task.isCancelled else { return .failed(.closedBeforeConnecting) }
            guard let session = sessions.first(where: { $0.id == sessionID }) else {
                return .failed(.closedBeforeConnecting)
            }
            if session.isRemoteViewerHibernated, target.route != nil, target.identity != nil,
               session.record.launchSpec.tmux?.observedIdentity == target.identity,
               let outcome = confirmedHostsViewer(session.viewerID, of: sessionID, target: target) {
                return outcome
            }
            switch session.viewerState {
            case let .failed(reason):
                return .failed(.viewerFailed(reason))
            case .exited:
                return .failed(.viewerExited(session.lastTerminalLine))
            case .starting:
                startedViewerID = nil
            case .running:
                if startedViewerID != session.viewerID {
                    startedViewerID = session.viewerID
                    deadline = clock.now + hostsRestore.confirmationBudget
                }
                let viewerID = session.viewerID
                if let route = target.route {
                    // The proof is asked for the row's own incarnation and
                    // for no other the record might be bound to.
                    if let identity = session.record.launchSpec.tmux?.observedIdentity, identity == target.identity,
                       (try? await hostsRestore.remoteViewerStatus(route, identity, viewerID)) == "attached",
                       let outcome = confirmedHostsViewer(viewerID, of: sessionID, target: target) {
                        return outcome
                    }
                } else {
                    switch await hostsRestore.observeTarget(target) {
                    case let .present(count) where count > clientCountBefore:
                        if let outcome = confirmedHostsViewer(viewerID, of: sessionID, target: target) {
                            return outcome
                        }
                    case .absent:
                        return .failed(.sessionEnded(host: target.hostLabel))
                    case .replaced:
                        return .failed(.sessionReplaced(host: target.hostLabel))
                    case .present, .unavailable:
                        break
                    }
                }
            }

            // A proof await may replace the viewer. Its successor owns a
            // new admission and budget, even if the old question took longer
            // than the old viewer's budget.
            if sessions.first(where: { $0.id == sessionID })?.viewerID != session.viewerID {
                startedViewerID = nil
                continue
            }
            guard startedViewerID == nil || clock.now < deadline else {
                if target.route == nil, hosts.containsRow(target.rowID) {
                    hostsUnprovenViewers[target.rowID] = (session.viewerID, clientCountBefore)
                }
                return .failed(.timedOut(seconds: Int(hostsRestore.confirmationBudget.components.seconds)))
            }
            await hostsRestore.sleep(hostsRestore.confirmationPollInterval)
        }
    }

    /// The proof is only as good as the viewer it was about. Nil when another
    /// path replaced or lost that viewer while the server was being asked:
    /// the answer was about the old one, so the caller looks again.
    private func confirmedHostsViewer(
        _ viewerID: UUID,
        of sessionID: UUID,
        target: HolyHostsRestoreTarget
    ) -> HolyHostsRestoreOutcome? {
        guard let session = sessions.first(where: { $0.id == sessionID }) else {
            return .failed(.closedBeforeConnecting)
        }
        let verifiedHibernation = session.isRemoteViewerHibernated && target.route != nil && target.identity != nil
            && session.record.launchSpec.tmux?.observedIdentity == target.identity
        guard session.viewerID == viewerID, session.viewerState == .running || verifiedHibernation else { return nil }
        hostsUnprovenViewers[target.rowID] = nil
        if hosts.containsRow(target.rowID) {
            // A cold roster binding proves adoption, not a live PTY. Once it
            // wakes, the new viewer must earn its own attachment proof.
            hostsConfirmedViewers[target.rowID] = verifiedHibernation ? nil : (viewerID, .now)
        }
        return .restored(sessionID: sessionID)
    }

    /// What each Hosts row offers, from what Holy can prove right now.
    ///
    /// A restore that failed keeps its reason on the row until that row is
    /// tried again, whatever attaches to the session in the meantime.
    ///
    /// A verified hibernated remote row is Open for on-demand viewing. A live
    /// row requires evidence about Holy's own viewer. For a remote row that
    /// is the proof a restore or an open recorded for this exact
    /// viewer: a client another machine holds on the same session counts for
    /// nothing. A local tmux server reports its clients only as a count, so a
    /// local row also accepts the converge rule, a running viewer on a session
    /// the server counts a client on.
    func refreshHostsRowStatuses() {
        var rosterByKey: [HolyTmuxSessionKey: HolySession] = [:]
        for session in sessions {
            guard let key = HolyTmuxSessionKey(launchSpec: session.record.launchSpec),
                  rosterByKey[key] == nil else { continue }
            rosterByKey[key] = session
        }

        var next: [String: HolyHostsRowStatus] = [:]
        for (scope, rows) in hosts.rows {
            let destination: String?
            let clientCountIsEvidence: Bool
            switch scope {
            case .local:
                destination = nil
                clientCountIsEvidence = true
            case let .remote(hostID):
                guard let host = remoteHosts.first(where: { $0.id == hostID }) else { continue }
                destination = host.normalized().sshDestination
                clientCountIsEvidence = false
            }
            for row in rows {
                if hostsRestoreTasks[row.id] != nil {
                    next[row.id] = .connecting
                    continue
                }
                if let failure = hostsRestoreFailures[row.id] {
                    next[row.id] = .failed(failure)
                    continue
                }
                if let key = HolyTmuxSessionKey(discovered: row.session, sshDestination: destination),
                   let session = rosterByKey[key],
                   Self.identity(of: session.record.launchSpec, admits: row.session) {
                    let verifiedHibernation = session.isRemoteViewerHibernated && destination != nil
                        && row.session.liveIdentity != nil && !row.session.isStale
                        && session.record.launchSpec.tmux?.observedIdentity == row.session.liveIdentity
                    let verifiedViewer = session.viewerState == .running
                        && (hostsConfirmedViewers[row.id]?.viewerID == session.viewerID
                            || (clientCountIsEvidence && row.session.attachedClientCount > 0))
                    if verifiedHibernation || verifiedViewer { next[row.id] = .open }
                }
            }
        }
        hosts.setStatuses(next)
    }

    /// Row state is only ever read by the Hosts sheet and by a restore in
    /// flight. Nothing is computed for a closed sheet.
    private func refreshHostsRowStatusesIfShown() {
        guard remoteHostsPresented || !hostsRestoreTasks.isEmpty else { return }
        refreshHostsRowStatuses()
    }

    func resolveAndCreateSession(
        with launchSpec: HolySessionLaunchSpec,
        origin: HolySessionEventOrigin = .directLaunch,
        sourceTemplateID: UUID? = nil,
        relaunchedFrom archivedSession: HolyArchivedSession? = nil
    ) {
        guard !composerBusy else { return }
        composerBusy = true
        composerErrorMessage = nil

        Task { [weak self] in
            do {
                let resolved = try await HolyWorktreeManager.shared.prepareLaunchSpec(launchSpec)
                await MainActor.run {
                    guard let self else { return }
                    _ = self.createSession(
                        with: resolved,
                        origin: origin,
                        sourceTemplateID: sourceTemplateID,
                        relaunchedFrom: archivedSession
                    )
                }
            } catch {
                await MainActor.run {
                    self?.composerBusy = false
                    self?.composerErrorMessage = error.localizedDescription
                }
            }
        }
    }

    private func evaluateLaunchAssessment(for draft: HolySessionDraft) async -> HolyDraftLaunchAssessment {
        let intent = await draftIntent(for: draft)
        let ownershipPreview = makeDraftOwnershipPreview(for: draft, intent: intent)
        guard let intendedWorktreePath = intent.worktreePath else {
            return .init(guardrail: .clear, ownershipPreview: ownershipPreview)
        }

        var conflicts: [HolyLaunchConflict] = []
        var sharedWorktreeTitles: [String] = []
        var sharedBranchTitles: [String] = []

        for session in sessions {
            let otherTitle = session.title
            let otherWorktreePath = normalizedPath(
                session.ownership.worktreePath
            )

            if let otherWorktreePath, otherWorktreePath == intendedWorktreePath {
                sharedWorktreeTitles.append(otherTitle)
                continue
            }

            guard let intendedRepositoryRoot = intent.repositoryRoot,
                  let intendedBranchName = intent.branchName,
                  let otherOwnershipRepositoryRoot = normalizedPath(session.ownership.repositoryRoot),
                  let otherOwnershipBranchName = session.ownership.branchName,
                  otherOwnershipRepositoryRoot == intendedRepositoryRoot,
                  otherOwnershipBranchName == intendedBranchName else {
                continue
            }

            sharedBranchTitles.append(otherTitle)
        }

        if !sharedWorktreeTitles.isEmpty {
            conflicts.append(
                .init(
                    kind: .sharedWorktree,
                    severity: .blocking,
                    headline: "Worktree already active",
                    detail: "The target worktree `\(intendedWorktreePath)` is already owned by \(sharedWorktreeTitles.joined(separator: ", ")). Choose a new worktree or archive the current owner first.",
                    relatedSessionTitles: sharedWorktreeTitles
                )
            )
        }

        if !sharedBranchTitles.isEmpty,
           let intendedBranchName = intent.branchName {
            conflicts.append(
                .init(
                    kind: .sharedBranch,
                    severity: .warning,
                    headline: "Branch ownership overlaps",
                    detail: "The branch `\(intendedBranchName)` is already active in \(sharedBranchTitles.joined(separator: ", ")). Continue only if you want multiple sessions sharing that branch.",
                    relatedSessionTitles: sharedBranchTitles
                )
            )
        }

        let guardrail = conflicts.isEmpty ? HolyLaunchGuardrail.clear : .init(conflicts: conflicts)
        return .init(guardrail: guardrail, ownershipPreview: ownershipPreview)
    }

    // Scoped to synchronous main-actor mutations only, never across an await.
    // A host snapshot can update finish, use and seen registers for every row;
    // write their final state and all event receipts in one durable save.
    private var persistenceBatchDepth = 0
    private var persistenceBatchRequested = false
    private var persistenceBatchEvents: [HolySessionEventDraft] = []
    private var persistenceBatchWaitsForDisk = false

    private func finishPersistenceBatch() {
        persistenceBatchDepth -= 1
        guard persistenceBatchDepth == 0, persistenceBatchRequested else { return }
        let events = persistenceBatchEvents
        let waitForDisk = persistenceBatchWaitsForDisk
        persistenceBatchEvents.removeAll()
        persistenceBatchRequested = false
        persistenceBatchWaitsForDisk = false
        persist(pendingEvents: events, waitForDisk: waitForDisk)
    }

    func persist(pendingEvents: [HolySessionEventDraft] = [], waitForDisk: Bool = true) {
        if persistenceBatchDepth > 0 {
            persistenceBatchRequested = true
            persistenceBatchEvents.append(contentsOf: pendingEvents)
            persistenceBatchWaitsForDisk = persistenceBatchWaitsForDisk || waitForDisk
            return
        }
        sessionSupervisor.persist(
            state: currentSessionStoreState,
            attentionBySessionID: coordinationBySessionID.mapValues(\.attention),
            pendingEvents: pendingEvents,
            waitForDisk: waitForDisk
        )
        rosterMembershipPublisher?.publish(sessions)
    }

    private var currentSessionStoreState: HolySessionStoreState {
        .init(
            sessions: sessions,
            savedTemplates: savedTemplates,
            archivedSessions: archivedSessions,
            selectedSessionID: selectedSessionID,
            selectedArchivedSessionID: selectedArchivedSessionID,
            paneLayout: normalizedPaneLayout,
            attentionMetadata: attentionMetadataForPersistence()
        )
    }

    private func attentionMetadataForPersistence() -> [HolySessionAttentionMetadata] {
        let retainedIDs = Set(sessions.map(\.id)).union(archivedSessions.map(\.sourceSessionID))
        return attentionMetadataBySessionID.values
            .filter { retainedIDs.contains($0.sessionID) }
            .sorted { $0.sessionID.uuidString < $1.sessionID.uuidString }
    }

    func canMarkSessionUnread(_ sessionID: UUID) -> Bool {
        guard let metadata = attentionMetadataBySessionID[sessionID] else { return false }
        return metadata.lastAgentFinishedAt != nil && !metadata.hasUnreadAgentReply
    }

    func markSessionUnread(_ sessionID: UUID, at date: Date = .init()) {
        guard let session = session(withID: sessionID),
              var metadata = attentionMetadataBySessionID[sessionID] else { return }
        let previousSharedState = metadata.sharedSeenState
        guard metadata.markUnread(at: date),
              let unreadState = HolyAgentSeenState.unread(
                  at: date,
                  after: previousSharedState
              ) else { return }
        _ = metadata.applySharedSeenState(unreadState, observedAt: date)
        attentionMetadataBySessionID[sessionID] = metadata
        session.publishTmuxSeenState(unreadState)
        // A pending selected-seen mark would immediately re-read the session.
        cancelSelectedSessionSeenMark()
        persist(waitForDisk: false)
    }

    private func clearUnreadAttentionIfNeeded(for sessionID: UUID) {
        guard sessionID == selectedSessionID else { return }
        scheduleSelectedSessionSeenMark()
    }

    private func hasFocusedVisibility(_ session: HolySession) -> Bool {
        guard !suppressAutomaticSelectionPersistence,
              selectedSessionID == session.id,
              NSApp.isActive,
              session.surfaceView.surface != nil,
              !session.surfaceView.isHiddenOrHasHiddenAncestor,
              let window = session.surfaceView.window,
              window.isVisible, window.isKeyWindow, !window.isMiniaturized,
              window.firstResponder === session.surfaceView,
              session.surfaceView.focused else { return false }
        return true
    }

    @discardableResult
    private func markSessionSeenIfNeeded(_ sessionID: UUID, at date: Date = .init()) -> Bool {
        guard let session = session(withID: sessionID),
              selectedSessionAttentionDwell.observe(
                sessionID: sessionID, eligible: hasFocusedVisibility(session),
                now: ProcessInfo.processInfo.systemUptime
              ) else {
            return false
        }

        let didMarkSeen = updateAttentionMetadata(
            for: session,
            markSeen: true,
            existing: &attentionMetadataBySessionID,
            at: date
        )

        // Actual focused visibility is stronger evidence than a desktop
        // banner. Treat it as handled so a previously denied/transient request
        // cannot appear after the user has already looked at the session.
        var handledEvents: [(eventID: String, occurredAtMilliseconds: Int64)] = []
        if let envelope = session.agentStateEnvelope,
           envelope.lifecycle == .finished
            || envelope.lifecycle == .needsUser
            || envelope.lifecycle == .failed
            || HolyAgentNotificationPolicy.isWorkingLeaseExpired(envelope, at: date) {
            handledEvents.append((
                HolyAgentNotificationPolicy.eventID(for: envelope),
                HolyAgentNotificationPolicy.alertOccurredAtMilliseconds(
                    envelope: envelope,
                    observedAt: session.agentStateObservedAt ?? date
                )
            ))
        }
        if let metadata = attentionMetadataBySessionID[sessionID],
           let finishedEventID = metadata.lastAuthoritativeFinishedEventID,
           let finishedAt = metadata.lastAgentFinishedAt {
            handledEvents.append((
                finishedEventID,
                HolyAgentNotificationPolicy.timestampMilliseconds(for: finishedAt)
            ))
        }

        var didAcknowledgeNotification = false
        if let newestHandledEvent = handledEvents.max(by: { lhs, rhs in
            if lhs.occurredAtMilliseconds != rhs.occurredAtMilliseconds {
                return lhs.occurredAtMilliseconds < rhs.occurredAtMilliseconds
            }
            return lhs.eventID < rhs.eventID
        }), var metadata = attentionMetadataBySessionID[sessionID] {
            didAcknowledgeNotification = metadata.acknowledgeAuthoritativeNotification(
                eventID: newestHandledEvent.eventID,
                occurredAtMilliseconds: newestHandledEvent.occurredAtMilliseconds,
                at: date
            )
            attentionMetadataBySessionID[sessionID] = metadata
        }

        // Remove both pending and delivered forms. The second removal in the
        // completion path closes the race where `add` finishes after focus.
        let notificationIdentifiers = handledEvents.map { event in
            HolyAgentNotificationPolicy.requestIdentifier(
                sessionID: sessionID,
                eventID: event.eventID
            )
        }
        agentNotificationLedger.retract(notificationIdentifiers)
        notificationIssuesBySessionID.removeValue(forKey: sessionID)
        pendingAgentNotificationEventIDs.removeValue(forKey: sessionID)
        clearAgentNotificationRetryState(for: sessionID)
        return didMarkSeen || didAcknowledgeNotification
    }

    private func scheduleSelectedSessionSeenMark() {
        guard let session = selectedSession, hasFocusedVisibility(session) else {
            cancelSelectedSessionSeenMark()
            return
        }
        let key = "\(session.id)|\(ObjectIdentifier(session.surfaceView))"
        if selectedSessionReadTaskKey != key {
            cancelSelectedSessionSeenMark()
            selectedSessionReadTaskKey = key
        }
        let now = ProcessInfo.processInfo.systemUptime
        if selectedSessionAttentionDwell.observe(sessionID: session.id, eligible: true, now: now) {
            if markSessionSeenIfNeeded(session.id) { persist(waitForDisk: false) }
            return
        }
        guard selectedSessionReadTask == nil else { return }
        let remaining = selectedSessionAttentionDwell.remaining(at: now)
        selectedSessionReadTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            guard let self, !Task.isCancelled, self.selectedSessionReadTaskKey == key else { return }
            self.selectedSessionReadTask = nil
            self.scheduleSelectedSessionSeenMark()
        }
    }

    private func cancelSelectedSessionSeenMark() {
        selectedSessionReadTask?.cancel()
        selectedSessionReadTask = nil
        selectedSessionReadTaskKey = nil
        selectedSessionAttentionDwell = .init()
    }

    private func reconcileAttentionMetadata(
        markSelectedSeen: Bool,
        migratePersistedRows: Bool = false,
        at date: Date = .init()
    ) {
        // Clear changes roster membership, not the stable session identity.
        // Keep the cache until neither an active nor an archived record owns it.
        let retainedIDs = Set(sessions.map(\.id)).union(archivedSessions.map(\.sourceSessionID))
        var next = attentionMetadataBySessionID.filter { retainedIDs.contains($0.key) }
        var changed = next.count != attentionMetadataBySessionID.count

        for session in sessions {
            let shouldMarkSeen = markSelectedSeen && session.id == selectedSessionID
            if updateAttentionMetadata(
                for: session,
                markSeen: shouldMarkSeen,
                migrateSeenTracking: migratePersistedRows,
                existing: &next,
                at: date
            ) {
                changed = true
            }
        }

        if changed {
            attentionMetadataBySessionID = next
        }
    }

    @discardableResult
    private func updateAttentionMetadata(
        for session: HolySession,
        markSeen: Bool,
        migrateSeenTracking: Bool = false,
        existing: inout [UUID: HolySessionAttentionMetadata],
        at date: Date = .init()
    ) -> Bool {
        let hadExistingMetadata = existing[session.id] != nil
        var metadata = existing[session.id] ?? HolySessionAttentionMetadata(sessionID: session.id)
        var changed = false

        // Migrate restored rows and stamp newly created rows with the current
        // cache schema before consuming host registers. Migration deliberately
        // creates no seen baseline: absent shared evidence cannot clear unread.
        if metadata.seenTrackingVersion != HolySessionAttentionMetadata.currentSeenTrackingVersion,
           migrateSeenTracking || !hadExistingMetadata {
            changed = metadata.migrateSeenTracking(at: date) || changed
        }
        if migrateSeenTracking || !hadExistingMetadata {
            changed = metadata.baselineNotificationTracking(at: date) || changed
        }

        if let envelope = session.agentStateEnvelope {
            let observedAt = session.agentStateObservedAt ?? date
            changed = metadata.record(envelope: envelope, observedAt: observedAt) || changed
        }

        if markSeen {
            // Share the newest observed producer event or derived lease
            // deadline. Reading before expiry cannot acknowledge a later stall.
            var eventAtMilliseconds = metadata.latestAuthoritativeEventAtMilliseconds
            if let envelope = session.agentStateEnvelope,
               HolyAgentNotificationPolicy.isWorkingLeaseExpired(envelope, at: date) {
                eventAtMilliseconds = max(
                    eventAtMilliseconds ?? 0,
                    HolyAgentNotificationPolicy.alertOccurredAtMilliseconds(envelope: envelope, observedAt: date)
                )
            }
            if let eventAtMilliseconds,
               metadata.sharedSeenState?.acknowledges(
                   eventAtMilliseconds: eventAtMilliseconds
               ) != true,
               let sharedSeenState = HolyAgentSeenState.seen(
                   acknowledgingEventAtMilliseconds: eventAtMilliseconds,
                   at: date,
                   after: metadata.sharedSeenState
               ) {
                changed = metadata.applySharedSeenState(
                    sharedSeenState,
                    observedAt: date
                ) || changed
                session.publishTmuxSeenState(sharedSeenState)
            }
        }

        if changed {
            metadata.updatedAt = date
            existing[session.id] = metadata
        } else if existing[session.id] == nil {
            existing[session.id] = metadata
            changed = true
        }

        return changed
    }

    private func attentionPresentation(
        for session: HolySession,
        coordination _: HolySessionCoordination
    ) -> HolySessionAttentionPresentation {
        let metadata = attentionMetadataBySessionID[session.id]
        let finishedAt = metadata?.lastAgentFinishedAt
        let observedAt = session.agentStateObservedAt
        let envelope = session.agentStateEnvelope
        let sourceDetail = envelope.map { envelope in
            [envelope.source, envelope.reasonCode]
                .compactMap { value -> String? in
                    guard let value else { return nil }
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : trimmed
                }
                .joined(separator: " · ")
        }
        let finishedSourceDetail = [metadata?.lastAgentFinishedSource, metadata?.lastAgentFinishedReasonCode]
            .compactMap { value -> String? in
                guard let value else { return nil }
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            .joined(separator: " · ")
        let deliveryIssueDetail = notificationIssuesBySessionID[session.id]
        let currentDetail = [sourceDetail?.nilIfEmpty, deliveryIssueDetail]
            .compactMap(\.self)
            .joined(separator: " · ")
            .nilIfEmpty
        let completedDetail = [finishedSourceDetail.nilIfEmpty, deliveryIssueDetail]
            .compactMap(\.self)
            .joined(separator: " · ")
            .nilIfEmpty
        let eventOccurredAt = envelope?.occurredAt
        let lifecycleOccurredAt = envelope.map {
            $0.lifecycle == .working ? $0.occurredAt : min($0.occurredAt, observedAt ?? .now)
        }
        // Unknown human use earns no blue. Freshly re-attaching a historical
        // tmux session must not turn the local row-creation time into a prompt.
        let lastUsedAt = metadata?.lastUsedAt ?? .distantPast
        let lastActivityAt = [
            lastUsedAt,
            finishedAt,
            metadata?.lastSeenAt,
            metadata?.lastAuthoritativeEventOccurredAt,
        ]
        .filter { $0 != .distantPast }
        .compactMap(\.self)
        .max()
        let stateConflict = agentStateConflictBySessionID[session.id]
        let kind: HolySessionAttentionKind
        if stateConflict != nil {
            kind = .conflict
        } else {
            kind = HolySessionIndicatorPolicy.kind(for: .init(
                lifecycle: envelope?.lifecycle,
                lifecycleOccurredAt: lifecycleOccurredAt,
                processExited: session.surfaceView.processProvablyExited,
                lastAgentFinishedAt: finishedAt,
                lastSeenAt: metadata?.lastSeenAt,
                lastSeenAuthoritativeEventAt: metadata?.acknowledgedAuthoritativeEventAt,
                lastUsedAt: lastUsedAt,
                producerProcessAlive: producerProcessAliveBySessionID[session.id],
                producerLastOutputAt: producerLastOutputAtBySessionID[session.id],
                lastActivityAt: lastActivityAt,
                scrapePhase: session.phase,
                now: attentionClock
            ))
        }

        // A working envelope must render a working orb. Log the policy inputs once per
        // session per launch when those states disagree.
        if envelope?.lifecycle == .working, kind != .working,
           attentionContradictionLoggedSessionIDs.insert(session.id).inserted {
            let envelopeAge = lifecycleOccurredAt.map { attentionClock.timeIntervalSince($0) } ?? -1
            Self.attentionDebugLogger.error(
                "attention contradiction \(session.id, privacy: .public) [\(session.title, privacy: .public)]: kind=\(String(describing: kind), privacy: .public) envelopeAge=\(Int(envelopeAge))s processExited=\(session.surfaceView.processProvablyExited) producerAlive=\(String(describing: self.producerProcessAliveBySessionID[session.id]), privacy: .public) producerOutAge=\(String(describing: self.producerLastOutputAtBySessionID[session.id].map { Int(self.attentionClock.timeIntervalSince($0)) }), privacy: .public)"
            )
        }

        switch kind {
        case .conflict:
            let paneCount = stateConflict?.paneIDs.count ?? 0
            let detail = paneCount == 1
                ? "Lifecycle register is ambiguous in one session pane"
                : "Lifecycle producers disagree across \(paneCount) session panes"
            return .init(
                kind: .conflict,
                symbolName: "exclamationmark.triangle.fill",
                title: "Agent state conflict",
                detail: detail,
                isProminent: true,
                becameAvailableAt: stateConflict?.firstObservedAt
            )
        case .working:
            return .init(
                kind: .working,
                symbolName: "circle.dotted",
                title: "Working",
                detail: currentDetail,
                isProminent: true,
                becameAvailableAt: eventOccurredAt
            )
        case .unverifiedWork:
            // An expired working claim is a diagnostic about Holy's evidence,
            // never a request for the human: it has its own face and label.
            return .unverifiedWork(envelope: envelope, deliveryIssueDetail: deliveryIssueDetail)
        case .needsUser:
            // The question bubble is reserved for an agent that literally has
            // questions (an ordered list awaiting your pick). A failed turn
            // demands the same attention but must not wear that face.
            let agentFailed = envelope?.lifecycle == .failed
            return .init(
                kind: .needsUser,
                symbolName: agentFailed ? "exclamationmark.bubble.fill" : "questionmark.bubble.fill",
                title: agentFailed ? "Needs you: agent failed" : "Needs you",
                detail: currentDetail,
                isProminent: true,
                becameAvailableAt: eventOccurredAt
            )
        case .unread:
            return .init(
                kind: .unread,
                symbolName: "circle.fill",
                title: "Unread agent update",
                detail: completedDetail,
                isProminent: true,
                becameAvailableAt: finishedAt
            )
        case .usedToday:
            return .init(
                kind: .usedToday,
                symbolName: "circle.fill",
                title: "You used this in the last 24 hours",
                detail: "Advances only when you submit a prompt here",
                isProminent: false,
                becameAvailableAt: lastUsedAt
            )
        case .inactive:
            return .init(
                kind: .inactive,
                symbolName: "circle.fill",
                title: "No prompt from you in 24+ hours",
                detail: "Recent activity is keeping it awake",
                isProminent: false,
                becameAvailableAt: lastActivityAt
            )
        case .sleeping:
            return .init(
                kind: .sleeping,
                symbolName: "zzz",
                title: "No activity at all for 48+ hours",
                detail: nil,
                isProminent: false,
                becameAvailableAt: lastActivityAt
            )
        }
    }

    private func applySessionStoreState(_ state: HolySessionStoreState) {
        cancelSelectedSessionSeenMark()
        suppressAutomaticSelectionPersistence = true
        sessions = state.sessions
        savedTemplates = state.savedTemplates
        archivedSessions = state.archivedSessions
        attentionMetadataBySessionID = Dictionary(uniqueKeysWithValues: state.attentionMetadata.map { ($0.sessionID, $0) })
        selectedArchivedSessionID = state.selectedArchivedSessionID
        selectedSessionID = state.selectedSessionID
        paneLayout = state.paneLayout.normalized(
            availableSessionIDs: state.sessions.map(\.id),
            selectedSessionID: state.selectedSessionID
        )
        soloSessionID = nil
        focusedPaneSlot = state.selectedSessionID.flatMap { paneLayout.slot(for: $0) }
        suppressAutomaticSelectionPersistence = false
        refreshSessionPresentationState()
        bindSessions(migratePersistedAttention: true)
        reconcileExternalTasks()
        scheduleSelectedSessionSeenMark()
        updatePowerAssertion()
        dropSettledDetachedSessions()
        for session in sessions where session.record.launchSpec.transport.isRemote {
            guard let pendingID = session.record.launchSpec.tmux?.pendingCreateID,
                  remoteCreationsAttempted.insert(pendingID).inserted else { continue }
            Task { [weak self] in await self?.prepareRemoteCreation(sessionID: session.id) }
        }
    }

    private func prepareRemoteCreation(sessionID: UUID) async {
        guard let session = sessions.first(where: { $0.id == sessionID }),
              let pendingID = session.record.launchSpec.tmux?.pendingCreateID,
              remoteCreationsInFlight.insert(pendingID).inserted else { return }
        defer { remoteCreationsInFlight.remove(pendingID) }
        session.remoteAttachmentIssue = nil
        persist()
        let record = session.record
        do {
            let result = try await HolyHostLinkOperationsAdapter.create(record)
            let identity = try HolyHostLinkSessionIdentity(socket: result.require("socket"), serverEpoch: result.require("server_epoch"),
                sessionID: result.require("session_id"), created: result.require("created"))
            guard let current = sessions.first(where: { $0.id == sessionID }),
                  current.completeRemoteCreation(identity, name: try result.require("name"), pendingID: pendingID) else { return }
            persist()
            try HolyHostLinkOperationsAdapter.requirePersisted(current.record)
            let host = HolyRemoteHostRecord(label: record.launchSpec.transport.hostLabel ?? "Remote",
                sshDestination: record.launchSpec.transport.sshDestination ?? "", tmuxSocketName: identity.socket)
            let evidence = try await HolyHostLinkHostsAdapter.shared.evidence(host: host, timeout: 30)
            guard case .present = evidence.presence(scope: identity.socket, name: current.record.launchSpec.tmux?.sessionName, expected: identity) else {
                throw HolyHostLinkFailure(code: "created_session_not_observed", stage: "attachment")
            }
            _ = await repairAttachment(sessionID: sessionID, remoteEvidence: evidence, userAction: true)
            if result.values["journal_issue"]?.isEmpty == false {
                sessions.first(where: { $0.id == sessionID })?.remoteAttachmentIssue = "Session created; the host journal could not be restored."
            }
        } catch {
            sessions.first(where: { $0.id == sessionID })?.remoteAttachmentIssue = HolyHostLinkCleanupBlock.preparationMessage(error)
        }
    }

    private func currentPresentedSessionIDs() -> Set<UUID> {
        var presentedIDs = Set(visiblePaneSessions.map(\.id))
        if presentedIDs.isEmpty, let selectedSessionID = selectedSession?.id {
            presentedIDs.insert(selectedSessionID)
        }
        return presentedIDs
    }

    func warmEligibleRemoteSessionIDs(presentedIDs: Set<UUID>? = nil) -> Set<UUID> {
        let activePresented = presentedIDs ?? currentPresentedSessionIDs()
        var eligible = activePresented.union(normalizedPaneLayout.sessionIDs)
        if let selectedID = selectedSession?.id {
            eligible.insert(selectedID)
        }
        var nonPresentedCount = 0
        for id in remotePresentationMRU where !eligible.contains(id) {
            guard nonPresentedCount < Self.warmRemoteViewerLimit else { break }
            eligible.insert(id)
            nonPresentedCount += 1
        }
        return eligible
    }

    private func refreshSessionPresentationState() {
        let presentedIDs = currentPresentedSessionIDs()
        let liveIDs = Set(sessions.map(\.id))
        remotePresentationMRU.removeAll { !liveIDs.contains($0) }
        for session in visiblePaneSessions where session.record.launchSpec.transport.isRemote {
            remotePresentationMRU.removeAll { $0 == session.id }
            remotePresentationMRU.insert(session.id, at: 0)
        }
        if let selected = selectedSession,
           selected.record.launchSpec.transport.isRemote,
           presentedIDs.contains(selected.id) {
            remotePresentationMRU.removeAll { $0 == selected.id }
            remotePresentationMRU.insert(selected.id, at: 0)
        }

        for session in sessions {
            session.setPresentedInWorkspace(presentedIDs.contains(session.id))
        }
    }

    private func createSplitSession(
        from sourceSessionID: UUID?,
        cloneConfig: Ghostty.SurfaceConfiguration
    ) -> HolySession? {
        let source = sourceSessionID.flatMap { id in sessions.first(where: { $0.id == id }) } ?? selectedSession
        if let source, source.record.launchSpec.transport.isRemote {
            let socketName = source.record.launchSpec.tmux?.normalized.socketName ?? HolySessionTmuxSpec.defaultSocketName
            let spec = HolySessionLaunchSpec(
                runtime: .shell,
                title: nextShellTitle(),
                objective: nil,
                transport: source.record.launchSpec.transport,
                tmux: .init(socketName: socketName, sessionName: nil, createIfMissing: true),
                workingDirectory: source.workingDirectory,
                command: nil,
                initialInput: nil,
                waitAfterCommand: false,
                environment: [:],
                workspace: nil
            )
            return createSession(with: spec, origin: .surfaceClone)
        }
        var adjustedConfig = cloneConfig
        if adjustedConfig.workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            adjustedConfig.workingDirectory = source?.workingDirectory ?? contextualWorkingDirectory
        }
        return createSession(from: adjustedConfig)
    }

    private func applyPaneLayout(
        kind: HolyPaneLayoutKind,
        sourceSessionID: UUID? = nil,
        cloneConfig: Ghostty.SurfaceConfiguration? = nil
    ) {
        var layout = normalizedPaneLayout

        if let cloneConfig,
           kind.maxPaneCount > 1,
           let session = createSplitSession(from: sourceSessionID, cloneConfig: cloneConfig) {
            let targetSlot = sourceSessionID.flatMap { layout.slot(for: $0).map { min($0 + 1, kind.maxPaneCount) } }
                ?? min(max(layout.highestOccupiedSlot ?? 0, 1) + 1, kind.maxPaneCount)
            layout = layout.assigning(session.id, toSlot: targetSlot)
        }

        if layout.sessionIDs.isEmpty,
           let selectedID = selectedSession?.id ?? sessions.first?.id {
            layout = layout.assigning(selectedID, toSlot: 1)
        }

        paneLayout = layout
            .normalized(
                availableSessionIDs: sessions.map(\.id),
                selectedSessionID: selectedSessionID
            )
            .oriented(kind)
        let focusedSlot = selectedSessionID.flatMap { paneLayout.slot(for: $0) }
            ?? paneLayout.highestOccupiedSlot
        enterSplit(focusedSlot: focusedSlot)
    }

    private func prepareRemoteTmuxLaunch(for launchSpec: HolySessionLaunchSpec) -> HolySession? {
        guard let launchKey = HolyRemoteTmuxSessionKey(launchSpec: launchSpec) else { return nil }

        let matchingSessions = sessions.filter {
            HolyRemoteTmuxSessionKey(launchSpec: $0.record.launchSpec) == launchKey
        }

        if let reusableSession = matchingSessions.first(where: { session in
            switch session.phase {
            case .active, .working, .waitingInput:
                return true
            case .completed, .failed:
                return false
            }
        }) {
            reusableSession.applyDiscoveredLaunchMetadata(from: launchSpec)
            selectedSessionID = reusableSession.id
            composerBusy = false
            composerErrorMessage = nil
            launchSheetPresented = false
            launchSheetErrorMessage = nil
            remoteHostsPresented = false
            return reusableSession
        }

        for staleSession in matchingSessions where staleSession.phase == .completed || staleSession.phase == .failed {
            archive(staleSession)
        }

        return nil
    }

    /// Reconfigures the lightweight durable lifecycle reader only when the set
    /// of exact tmux servers changes. One grouped query serves every session on
    /// a host/socket; duplicate roster identities never receive an event.
    private func refreshAgentStateMonitorIfNeeded() {
        var endpoints = Set(sessions.compactMap { agentStateEndpoint(for: $0) })
        endpoints.insert(.init(hostID: HolyLocalMachineIdentity.localHostID, hostLabel: "This Mac",
                               location: .local, socketName: HolySessionTmuxSpec.defaultSocketName))
        let discoverySockets: [String?] = [nil, HolySessionTmuxSpec.defaultSocketName]
        for endpoint in Array(endpoints) {
            for socket in discoverySockets {
                endpoints.insert(.init(hostID: endpoint.hostID, hostLabel: endpoint.hostLabel,
                                       location: endpoint.location, socketName: socket))
            }
        }
        guard endpoints != monitoredAgentStateEndpoints else { return }
        monitoredAgentStateEndpoints = endpoints
        agentStateMonitorConfigurationGeneration &+= 1
        let configurationGeneration = agentStateMonitorConfigurationGeneration

        let monitor = agentStateMonitor
        Task { [weak self] in
            await monitor.start(
                endpoints: Array(endpoints),
                requestedGeneration: configurationGeneration
            ) { [weak self] snapshot in
                self?.applyAgentStateSnapshot(snapshot)
            }
        }
    }

    private func agentStateEndpoint(for session: HolySession) -> HolyTmuxAgentStateEndpoint? {
        let launchSpec = session.record.launchSpec
        guard let tmux = launchSpec.tmux?.normalized,
              tmux.sessionName?.holyTerminatorTrimmed.nilIfEmpty != nil else {
            return nil
        }

        let recordedSocket = tmux.socketName?.holyTerminatorTrimmed.nilIfEmpty
        let socketName = recordedSocket == "default" ? nil : recordedSocket
        switch launchSpec.transport.normalized.kind {
        case .local:
            return .init(
                hostID: HolyLocalMachineIdentity.localHostID,
                hostLabel: "This Mac",
                location: .local,
                socketName: socketName
            )
        case .ssh:
            guard let destination = launchSpec.transport.normalized.sshDestination?
                .holyTerminatorTrimmed.nilIfEmpty else {
                return nil
            }
            let host = remoteDiscoveryHost(
                destination: destination,
                label: launchSpec.transport.hostLabel,
                socketName: socketName
            )
            return .init(
                hostID: host.id,
                hostLabel: host.displayTitle,
                location: .remote(sshDestination: destination),
                socketName: socketName
            )
        }
    }

    private func applyAgentStateSnapshot(_ snapshot: HolyTmuxAgentStateSnapshot) {
        persistenceBatchDepth += 1
        defer { finishPersistenceBatch() }
        if case .remote = snapshot.endpoint.location, let journal = snapshot.journal {
            hosts.updateActivity(for: .remote(snapshot.endpoint.hostID)) {
                $0.progress?.journalIssue = journal.issue
            }
        }
        guard snapshot.failure == nil else { return }

        observedWorkerGate.retain(
            sessionNames: Set(snapshot.observations.keys.map(\.sessionName)), on: snapshot.endpoint
        )
        var attentionEvidenceChanged = false
        for observation in snapshot.observations.values {
            let matchingSessions = sessions.filter { session in
                sessionMatches(
                    session.record.launchSpec,
                    endpoint: snapshot.endpoint,
                    sessionName: observation.key.sessionName
                )
            }
            let worker = HolyObservedWorker(endpoint: snapshot.endpoint, sessionName: observation.key.sessionName)
            if matchingSessions.isEmpty,
               HolyDiscoveredTmuxSession.isHolyManagedWorkerSession(worker.sessionName),
               !archivedSessions.contains(where: {
                   sessionMatches($0.record.launchSpec, endpoint: snapshot.endpoint,
                                  sessionName: worker.sessionName)
               }) {
                if observedWorkerGate.shouldRequestConverge(for: worker, at: Date()) {
                    scheduleObservedConverge()
                }
            } else {
                observedWorkerGate.forget(worker)
            }
            guard matchingSessions.count == 1, let session = matchingSessions.first else {
                // A duplicated or incomplete roster identity is not a license
                // to guess which row owns a producer event.
                continue
            }

            agentStatePaneIDsBySessionID[session.id] = observation.paneIDs
            let previousConflict = agentStateConflictBySessionID[session.id]
            if observation.integrity == .conflicting {
                agentStateConflictBySessionID[session.id] = .init(
                    firstObservedAt: previousConflict?.firstObservedAt ?? observation.observedAt,
                    paneIDs: observation.paneIDs
                )
            } else {
                agentStateConflictBySessionID.removeValue(forKey: session.id)
            }
            if previousConflict != agentStateConflictBySessionID[session.id] {
                attentionEvidenceChanged = true
            }

            // Producer-process evidence may invalidate a working claim, but it
            // cannot renew the hook lease. Repaint on a process transition so
            // a killed agent stops spinning within a second.
            let previousAlive = producerProcessAliveBySessionID[session.id]
            if let alive = observation.producerHasLiveProcess {
                producerProcessAliveBySessionID[session.id] = alive
            } else {
                producerProcessAliveBySessionID.removeValue(forKey: session.id)
            }
            if previousAlive != observation.producerHasLiveProcess {
                attentionEvidenceChanged = true
            }
            // Output recency is retained for the stalled-agent diagnostic lane.
            // It is not hook traffic and never renews or repaints a lease.
            if let outputAt = observation.producerLastOutputAt {
                producerLastOutputAtBySessionID[session.id] = outputAt
            } else {
                producerLastOutputAtBySessionID.removeValue(forKey: session.id)
            }

            // A dead producer cannot wake itself; its armed watcher is void.
            let previousWatcher = watcherFireAtBySessionID[session.id]
            let watcher = observation.producerHasLiveProcess == false
                ? nil
                : observation.watcherFireAt
            if let watcher {
                watcherFireAtBySessionID[session.id] = watcher
            } else {
                watcherFireAtBySessionID.removeValue(forKey: session.id)
            }
            if previousWatcher != watcher {
                attentionEvidenceChanged = true
            }

            if let finishedEnvelope = observation.lastFinishedEnvelope {
                recordDurableFinishedEnvelope(
                    finishedEnvelope,
                    for: session,
                    observedAt: observation.observedAt,
                    emitTimelineEvent: observation.envelope?.isDuplicate(of: finishedEnvelope) != true
                )
            }
            if let usedEnvelope = observation.lastUsedEnvelope,
               recordDurableUsedEnvelope(
                   usedEnvelope,
                   for: session,
                   observedAt: observation.observedAt
               ) {
                attentionEvidenceChanged = true
            }
            if session.applyNativeHarnessMetadata(observation.harnessMetadata) {
                attentionEvidenceChanged = true
            }
            if let identity = observation.harnessIdentityEnvelope,
               session.captureHarnessSessionIdentity(from: identity) {
                attentionEvidenceChanged = true
            }
            // The durable finish register is also an ordering witness: a
            // latest register older than it is a hook that committed out of
            // order, and the finish is what this session last did.
            if let envelope = HolyAgentStateIngestion.latest(
                current: observation.envelope,
                lastFinished: observation.lastFinishedEnvelope
            ) {
                if session.applyAgentStateEnvelope(envelope, observedAt: observation.observedAt) {
                    attentionEvidenceChanged = true
                }
            }
            if let seenState = observation.seenState,
               applySharedSeenState(
                   seenState,
                   for: session,
                   observedAt: observation.observedAt
               ) {
                attentionEvidenceChanged = true
            }

            // Cross the lease boundary on the first poll even when process
            // and pane-output facts remain unchanged. Screen redraws cannot
            // suppress the expired-claim warning.
            if let envelope = session.agentStateEnvelope,
               envelope.lifecycle == .working {
                let leaseExpiresAt = envelope.occurredAt.addingTimeInterval(
                    HolySessionIndicatorPolicy.workingLease
                )
                if observation.observedAt >= leaseExpiresAt,
                   attentionClock < leaseExpiresAt {
                    attentionEvidenceChanged = true
                }
            }

            // Notification retry is independent of whether metadata changed on
            // this poll. That is what lets a failed offline-finish delivery be
            // retried after the finish register has already been incorporated.
            retireSupersededWorkingLeaseNotification(for: session)
            let notificationCandidate = [
                observation.lastFinishedEnvelope,
                observation.envelope,
            ]
                .compactMap(\.self)
                .filter { envelope in
                    envelope.lifecycle == .finished
                        || envelope.lifecycle == .needsUser
                        || envelope.lifecycle == .failed
                        || HolyAgentNotificationPolicy.isWorkingLeaseExpired(envelope, at: observation.observedAt)
                }
                .max { lhs, rhs in rhs.isNewer(than: lhs) }
            if let notificationCandidate {
                scheduleAuthoritativeAgentNotificationIfNeeded(
                    for: session,
                    envelope: notificationCandidate,
                    observedAt: observation.observedAt
                )
            }
        }

        // Attention presentations are recomputed against the published clock.
        // Advancing it on real evidence changes repaints the roster within
        // one poll instead of waiting out the periodic minute tick.
        if attentionEvidenceChanged {
            attentionClock = .now
        }
    }

    private func recordDurableFinishedEnvelope(
        _ envelope: HolyAgentStateEnvelope,
        for session: HolySession,
        observedAt: Date,
        emitTimelineEvent: Bool
    ) {
        var metadata = attentionMetadataBySessionID[session.id]
            ?? HolySessionAttentionMetadata(sessionID: session.id)
        if metadata.seenTrackingVersion != HolySessionAttentionMetadata.currentSeenTrackingVersion {
            _ = metadata.migrateSeenTracking(at: workspaceStartedAt)
        }
        _ = metadata.baselineNotificationTracking(at: workspaceStartedAt)
        guard metadata.recordFinished(envelope: envelope, observedAt: observedAt) else { return }
        attentionMetadataBySessionID[session.id] = metadata
        if session.id == selectedSessionID {
            scheduleSelectedSessionSeenMark()
        }
        let events: [HolySessionEventDraft]
        if emitTimelineEvent {
            events = [HolySessionEventDraft.agentStateChanged(
                session: session,
                envelope: envelope,
                observedAt: observedAt,
                attention: coordinationBySessionID[session.id]?.attention
            )]
        } else {
            events = []
        }
        persist(pendingEvents: events, waitForDisk: false)
    }

    @discardableResult
    private func recordDurableUsedEnvelope(
        _ envelope: HolyAgentStateEnvelope,
        for session: HolySession,
        observedAt: Date
    ) -> Bool {
        var metadata = attentionMetadataBySessionID[session.id]
            ?? HolySessionAttentionMetadata(sessionID: session.id)
        if metadata.seenTrackingVersion != HolySessionAttentionMetadata.currentSeenTrackingVersion {
            _ = metadata.migrateSeenTracking(at: workspaceStartedAt)
        }
        _ = metadata.baselineNotificationTracking(at: workspaceStartedAt)
        guard metadata.recordUsed(envelope: envelope, observedAt: observedAt) else {
            return false
        }
        attentionMetadataBySessionID[session.id] = metadata
        persist(waitForDisk: false)
        return true
    }

    @discardableResult
    private func applySharedSeenState(
        _ seenState: HolyAgentSeenState,
        for session: HolySession,
        observedAt: Date
    ) -> Bool {
        var metadata = attentionMetadataBySessionID[session.id]
            ?? HolySessionAttentionMetadata(sessionID: session.id)
        if metadata.seenTrackingVersion != HolySessionAttentionMetadata.currentSeenTrackingVersion {
            _ = metadata.migrateSeenTracking(at: workspaceStartedAt)
        }
        _ = metadata.baselineNotificationTracking(at: workspaceStartedAt)
        if let cachedState = metadata.sharedSeenState,
           cachedState != seenState,
           cachedState.isNewer(than: seenState) {
            // A delayed write or poll exposed an older server value. Reuse the
            // note/pin self-heal rail so all viewers converge on the newer
            // atomic state instead of letting transport order reverse intent.
            session.publishTmuxSeenState(cachedState)
            return false
        }
        guard metadata.applySharedSeenState(seenState, observedAt: observedAt) else {
            return false
        }
        attentionMetadataBySessionID[session.id] = metadata
        persist(waitForDisk: false)
        return true
    }

    private func sessionMatches(
        _ launchSpec: HolySessionLaunchSpec,
        endpoint: HolyTmuxAgentStateEndpoint,
        sessionName: String
    ) -> Bool {
        guard let tmux = launchSpec.tmux?.normalized,
              tmux.sessionName?.holyTerminatorTrimmed.nilIfEmpty == sessionName,
              (tmux.socketName?.holyTerminatorTrimmed.nilIfEmpty ?? "default") == (endpoint.socketName ?? "default") else {
            return false
        }

        switch (launchSpec.transport.normalized.kind, endpoint.location) {
        case (.local, .local):
            return true
        case let (.ssh, .remote(endpointDestination)):
            guard let sessionDestination = launchSpec.transport.normalized.sshDestination?
                .holyTerminatorTrimmed.nilIfEmpty else {
                return false
            }
            return sessionDestination.caseInsensitiveCompare(endpointDestination) == .orderedSame
        case (.local, .remote), (.ssh, .local):
            return false
        }
    }

    private func startActiveTmuxMetadataRefresh() {
        guard activeTmuxMetadataRefreshCancellable == nil else { return }

        activeTmuxMetadataRefreshCancellable = Timer.publish(every: 300, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.convergeRoster(reason: .periodic)
                // Rich inspection still refreshes fields outside the fast
                // Host Link census, such as git details.
                self?.refreshActiveTmuxSessionMetadata()
            }

        // A resumed-but-idle agent pane emits no OSC 7 until its next turn,
        // so tmux pane_current_path is the only prompt source for the
        // cwd-derived sidebar name. Local discovery is one cheap subprocess;
        // don't make the name wait on the 300s converge.
        localTmuxMetadataRefreshCancellable = Timer.publish(every: 15, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self, self.hasActiveLocalTmuxSessions else { return }
                self.refreshLocalTmuxSessions()
            }

        remoteWarmCacheSweepCancellable = Timer.publish(every: 10, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self else { return }
                self.rosterMembershipPublisher?.publish(self.sessions)
                Task { await self.evictColdRemoteViewersIfNeeded() }
            }
    }

    func evictColdRemoteViewersIfNeeded(
        now: Date = .now,
        graceInterval: TimeInterval = HolyWorkspaceStore.coldRemoteViewerGraceInterval,
        detachRemoteViewer: (@Sendable (HolySessionLaunchSpec, UUID) async throws -> Void)? = nil
    ) async {
        guard !remoteHostsPresented, hostsRestoreTasks.isEmpty, !isConverging else { return }

        let presentedIDs = currentPresentedSessionIDs()
        var keepWarm = warmEligibleRemoteSessionIDs(presentedIDs: presentedIDs)
        let warmNonPresentedCount = keepWarm.subtracting(presentedIDs).count
        if warmNonPresentedCount < Self.warmRemoteViewerLimit {
            let extraSlots = Self.warmRemoteViewerLimit - warmNonPresentedCount
            let recentRunningRemotes = sessions
                .filter {
                    $0.record.launchSpec.transport.isRemote
                        && !keepWarm.contains($0.id)
                        && $0.viewerState == .running
                }
                .sorted { $0.lastRemoteViewerActiveAt > $1.lastRemoteViewerActiveAt }
                .prefix(extraSlots)
            for session in recentRunningRemotes {
                keepWarm.insert(session.id)
            }
        }

        let candidates = sessions
            .filter { session in
                session.record.launchSpec.transport.isRemote
                    && session.record.launchSpec.tmux?.observedIdentity != nil
                    && session.record.launchSpec.tmux?.pendingCreateID == nil
                    && !session.awaitsRemoteObservation
                    && !session.isRemoteViewerHibernated
                    && !session.paneAttachmentQueued
                    && !keepWarm.contains(session.id)
                    && !remoteHibernationsInFlight.contains(session.id)
                    && session.viewerState == .running
                    && now.timeIntervalSince(session.lastRemoteViewerActiveAt) >= graceInterval
            }
            .sorted { $0.lastRemoteViewerActiveAt < $1.lastRemoteViewerActiveAt }
            .prefix(4)

        for candidate in candidates {
            await hibernateColdRemoteSession(candidate.id, detachRemoteViewer: detachRemoteViewer)
        }
    }

    private func hibernateColdRemoteSession(
        _ sessionID: UUID,
        detachRemoteViewer: (@Sendable (HolySessionLaunchSpec, UUID) async throws -> Void)? = nil
    ) async {
        guard let session = sessions.first(where: { $0.id == sessionID }),
              !session.isRemoteViewerHibernated,
              !session.awaitsRemoteObservation,
              !session.paneAttachmentQueued,
              session.viewerState == .running,
              remoteHibernationsInFlight.insert(sessionID).inserted else { return }
        defer { remoteHibernationsInFlight.remove(sessionID) }

        let intendedSpec = session.record.launchSpec
        let viewerID = session.viewerID
        do {
            if let detachRemoteViewer {
                try await detachRemoteViewer(intendedSpec, viewerID)
            } else {
                try await HolyHostLinkOperationsAdapter.detachViewer(
                    intendedSpec, viewerID: viewerID, budgetMilliseconds: 8_000
                )
            }
        } catch {
            return
        }

        guard let currentSession = sessions.first(where: { $0.id == sessionID }),
              currentSession.viewerID == viewerID,
              currentSession.record.launchSpec.transport == intendedSpec.transport,
              currentSession.record.launchSpec.tmux == intendedSpec.tmux else { return }

        let presentedNow = currentPresentedSessionIDs()
        let becameForeground = presentedNow.contains(sessionID)
        guard let result = sessionSupervisor.reattach(
            currentSession,
            in: currentSessionStoreState,
            userAction: becameForeground,
            hibernateRemoteViewer: !becameForeground,
            foreground: becameForeground
        ) else { return }
        applySessionStoreState(result.state)
    }

    private func refreshActiveTmuxSessionMetadata() {
        if hasActiveLocalTmuxSessions {
            refreshLocalTmuxSessions()
        }

        refreshActiveRemoteTmuxSessionMetadata()
    }

    private func startAutoReapMonitor() {
        guard autoReapTimerCancellable == nil else { return }
        if autoReapDoneWorkers {
            scheduleAutoReapIfNeeded(delay: 12.0)
        }
        autoReapTimerCancellable = Timer.publish(every: 60.0, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self, self.autoReapDoneWorkers else { return }
                Task { @MainActor [weak self] in
                    _ = await self?.runAutoReapPass()
                }
            }
    }

    func scheduleAutoReapIfNeeded(delay: TimeInterval = 8.0) {
        guard autoReapDoneWorkers else { return }
        autoReapScheduledTask?.cancel()
        autoReapScheduledTask = Task { @MainActor [weak self] in
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
            guard let self, !Task.isCancelled else { return }
            _ = await self.runAutoReapPass()
        }
    }

    private func isAutoReapCandidate(_ session: HolySession, visibleIDs: Set<UUID>) -> Bool {
        let spec = session.record.launchSpec
        guard !pendingRosterKills.contains(session.id),
              !session.isLeadSession,
              spec.isFocused != true,
              !visibleIDs.contains(session.id),
              spec.tmux?.normalized.sessionName != nil else {
            return false
        }
        let isLinkedWorker = HolyLeadParentage.isWorker(session)
            || (spec.workingDirectory.flatMap { HolyMannaWorkerWorktrees.coordinates($0) } != nil)
        guard isLinkedWorker else { return false }
        if let lifecycle = session.agentStateEnvelope?.lifecycle {
            switch lifecycle {
            case .working, .needsUser, .failed:
                return false
            case .finished, .idle, .ended:
                break
            }
        }
        return true
    }

    /// Evaluates idle background Manna workers through the dual host + Swift
    /// `HolyWorkerReapPolicy` contract and closes only rows proven done, clean,
    /// merged, and unaddressed by open action drops without touching selected
    /// or visible split-pane sessions.
    @discardableResult
    func runAutoReapPass() async -> [UUID] {
        guard autoReapDoneWorkers, !workerSweepPresented, !autoReapInFlight else { return [] }
        let visibleIDs = Set(visiblePaneSlots.compactMap { $0?.id })
            .union(selectedSessionID.map { [$0] } ?? [])
        let candidateIDs = Set(sessions.filter { isAutoReapCandidate($0, visibleIDs: visibleIDs) }.map(\.id))
        guard !candidateIDs.isEmpty else { return [] }

        let entries = HolyWorkerSweepModel.entries(from: self).filter { candidateIDs.contains($0.sessionID) }
        guard !entries.isEmpty else { return [] }
        let policy: HolyWorkerReapPolicy.Policy
        do {
            policy = try HolyWorkerReapPolicy.bundledPolicy()
        } catch {
            return []
        }

        autoReapInFlight = true
        defer { autoReapInFlight = false }

        let fetch = workerSweepFetch
        let targets = Set(entries.map(\.target))
        var reports: [HolyWorkerSweep.Target: Result<HolyWorkerSweep.Report, any Error>] = [:]
        await withTaskGroup(of: (HolyWorkerSweep.Target, Result<HolyWorkerSweep.Report, any Error>).self) { group in
            for target in targets {
                group.addTask {
                    do {
                        return (target, .success(try HolyWorkerSweep.parse(try await fetch(target))))
                    } catch {
                        return (target, .failure(error))
                    }
                }
            }
            for await (target, result) in group { reports[target] = result }
        }

        guard autoReapDoneWorkers, !workerSweepPresented else { return [] }
        let evaluation = HolyWorkerSweep.evaluate(entries: entries, reports: reports, policy: policy)
        guard !evaluation.ready.isEmpty else { return [] }

        let currentVisibleIDs = Set(visiblePaneSlots.compactMap { $0?.id })
            .union(selectedSessionID.map { [$0] } ?? [])
        var reaped: [UUID] = []
        for row in evaluation.ready {
            guard let session = sessions.first(where: { $0.id == row.id }),
                  isAutoReapCandidate(session, visibleIDs: currentVisibleIDs) else {
                continue
            }
            let bound = session.record.launchSpec.tmux?.normalized.observedIdentity?.sessionID
            if let bound, let observed = row.tmuxSessionID, bound != observed {
                continue
            }
            killTmuxSession(
                session,
                inline: true,
                verifiedReapEligible: true,
                silentWorktreeRetention: true
            )
            reaped.append(session.id)
        }
        return reaped
    }

    private func startAttentionClock() {
        guard attentionClockCancellable == nil else { return }

        attentionClockCancellable = Timer.publish(
            every: HolySessionIndicatorPolicy.leaseClockResolution, on: .main, in: .common
        )
            .autoconnect()
            .sink { [weak self] date in
                self?.attentionClock = date
            }

        // The immediate OSC delivery path lands on the session object without
        // touching any store-published state, so the roster would not learn
        // about a fresh working claim until the next minute tick. Nudge the
        // clock on arrival, coalescing bursts.
        agentStateArrivalCancellable = NotificationCenter.default
            .publisher(for: .holyAgentStateEnvelopeDidArrive)
            .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.attentionClock = .now
            }
    }

    private var hasActiveLocalTmuxSessions: Bool {
        sessions.contains { session in
            HolyLocalTmuxSessionKey(launchSpec: session.record.launchSpec) != nil
        }
    }

    private func refreshActiveRemoteTmuxSessionMetadata() {
        for host in activeRemoteTmuxDiscoveryHosts() where !remoteMetadataRefreshHostIDs.contains(host.id) {
            remoteMetadataRefreshHostIDs.insert(host.id)
            // An active session can name just one socket under the saved
            // automatic host's ID. That narrower probe updates metadata only;
            // it must never replace the Hosts sheet's complete inventory.
            Task { [weak self] in
                defer { self?.remoteMetadataRefreshHostIDs.remove(host.id) }
                do {
                    let discovered = try await HolyRemoteTmuxDiscoveryService.shared.discoverSessionsThrowing(
                        for: host,
                        includeHiddenSessions: true
                    )
                    if let self, self.applyDiscoveredRemoteSessionMetadata(discovered, on: host) {
                        self.persist()
                    }
                } catch {
                    Self.attentionDebugLogger.notice("Remote metadata refresh incomplete for \(host.displayTitle, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    private func activeRemoteTmuxDiscoveryHosts() -> [HolyRemoteHostRecord] {
        var hosts: [HolyRemoteHostRecord] = []
        var seenKeys: Set<String> = []

        for session in sessions {
            let launchSpec = session.record.launchSpec
            guard launchSpec.transport.kind == .ssh,
                  let destination = launchSpec.transport.sshDestination?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank,
                  let tmux = launchSpec.tmux?.normalized else {
                continue
            }

            let socketName = tmux.socketName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
            let host = remoteDiscoveryHost(
                destination: destination,
                label: launchSpec.transport.hostLabel,
                socketName: socketName
            )
            let normalizedHost = host.normalized()
            let key = [
                normalizedHost.sshDestination.lowercased(),
                normalizedHost.tmuxSocketName ?? "auto",
            ].joined(separator: "|")

            guard seenKeys.insert(key).inserted else { continue }
            hosts.append(host)
        }

        return hosts
    }

    private func remoteDiscoveryHost(
        destination: String,
        label: String?,
        socketName: String?
    ) -> HolyRemoteHostRecord {
        if let exact = remoteHosts.first(where: { host in
            let normalized = host.normalized()
            return normalized.sshDestination.caseInsensitiveCompare(destination) == .orderedSame
                && normalized.tmuxSocketName == socketName
        }) {
            return exact
        }

        // A saved "automatic" host is useful for its stable ID/label, but an
        // exact record socket must still drive probe coverage. Copy rather than
        // returning the auto host, or a custom-socket record would be marked
        // covered after probing only default+holy.
        if let automatic = remoteHosts.first(where: { host in
            let normalized = host.normalized()
            return normalized.sshDestination.caseInsensitiveCompare(destination) == .orderedSame
                && normalized.tmuxSocketName == nil
        }) {
            return HolyRemoteHostRecord(
                id: automatic.id,
                label: automatic.displayTitle,
                sshDestination: destination,
                tmuxSocketName: socketName,
                createdAt: automatic.createdAt,
                updatedAt: automatic.updatedAt,
                lastDiscoveredAt: automatic.lastDiscoveredAt
            )
        }

        return HolyRemoteHostRecord(
            label: label ?? destination,
            sshDestination: destination,
            tmuxSocketName: socketName
        )
    }

    private func localTmuxLaunchSpec(for session: HolyDiscoveredTmuxSession) -> HolySessionLaunchSpec {
        discoveredTmuxLaunchSpec(
            HolySessionLaunchSpec(
                runtime: session.runtime ?? .shell,
                title: session.displayTitle,
                objective: session.objective,
                budget: nil,
                transport: .local,
                tmux: .init(
                    socketName: session.tmuxSocketName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank,
                    sessionName: session.sessionName,
                    createIfMissing: false
                ),
                workingDirectory: session.workingDirectory,
                command: session.bootstrapCommand,
                initialInput: nil,
                waitAfterCommand: false,
                environment: [:],
                workspace: nil
            ),
            synchronizedMetadata: session.synchronizedMetadata
        )
    }

    private func remoteTmuxLaunchSpec(
        for session: HolyDiscoveredTmuxSession,
        on host: HolyRemoteHostRecord
    ) -> HolySessionLaunchSpec {
        discoveredTmuxLaunchSpec(
            HolySessionLaunchSpec(
                runtime: session.runtime ?? .shell,
                title: session.displayTitle,
                objective: session.objective,
                budget: nil,
                transport: .init(
                    kind: .ssh,
                    hostLabel: host.displayTitle,
                    sshDestination: host.sshDestination
                ),
                tmux: .init(
                    socketName: session.tmuxSocketName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank,
                    sessionName: session.sessionName,
                    createIfMissing: false,
                    observedIdentity: session.liveIdentity
                ),
                workingDirectory: session.workingDirectory,
                command: session.bootstrapCommand,
                initialInput: nil,
                waitAfterCommand: false,
                environment: [:],
                workspace: nil
            ),
            synchronizedMetadata: session.synchronizedMetadata
        )
    }

    func discoveredTmuxLaunchSpec(
        _ launchSpec: HolySessionLaunchSpec,
        synchronizedMetadata: HolyTmuxSessionMetadataSnapshot
    ) -> HolySessionLaunchSpec {
        var launchSpec = launchSpec
        if let title = synchronizedMetadata.title,
           title.isValid,
           !HolyTmuxSessionTitle.isGenerated(title.value),
           let stamp = title.updatedAtMilliseconds {
            launchSpec.title = title.value
            launchSpec.titleUpdatedAtMilliseconds = stamp
        }
        if let note = synchronizedMetadata.note,
           note.isValid,
           let updatedAtMilliseconds = note.updatedAtMilliseconds {
            launchSpec.note = note.value
            launchSpec.noteUpdatedAtMilliseconds = updatedAtMilliseconds
        }
        if let todayPin = synchronizedMetadata.todayPin,
           todayPin.isValid,
           let updatedAtMilliseconds = todayPin.updatedAtMilliseconds {
            launchSpec.isFocused = todayPin.value ? true : nil
            launchSpec.todayPinUpdatedAtMilliseconds = updatedAtMilliseconds
        }
        if let lead = synchronizedMetadata.lead,
           lead.isValid,
           let updatedAtMilliseconds = lead.updatedAtMilliseconds {
            launchSpec.isLead = lead.value
            launchSpec.leadUpdatedAtMilliseconds = updatedAtMilliseconds
        }
        if let parentLead = synchronizedMetadata.parentLead,
           parentLead.isValid,
           let updatedAtMilliseconds = parentLead.updatedAtMilliseconds {
            launchSpec.parentLead = parentLead.value
            launchSpec.parentLeadUpdatedAtMilliseconds = updatedAtMilliseconds
        }
        if let directory = launchSpec.workingDirectory,
           let (root, item) = HolyMannaWorkerWorktrees.coordinates(directory) {
            let title = launchSpec.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let explicitTitle = synchronizedMetadata.title.map {
                $0.isValid && !HolyTmuxSessionTitle.isGenerated($0.value) && $0.updatedAtMilliseconds != nil
            } ?? false
            if !explicitTitle && !HolyTmuxSessionTitle.isUserAuthored(in: launchSpec),
               HolyTmuxSessionTitle.isMannaWorkerPlaceholder(title) {
                let name = URL(fileURLWithPath: root).lastPathComponent
                launchSpec.title = HolyDiscoveredTmuxSession.displayName(fromPathComponent: name) ?? name
            }
            if synchronizedMetadata.note == nil,
               launchSpec.noteUpdatedAtMilliseconds == nil,
               launchSpec.note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                launchSpec.note = item
            }
            if launchSpec.objective?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                launchSpec.objective = "Claim and build \(item)"
            }
        }
        return launchSpec
    }

    private func mergingSynchronizedMetadata(
        into launchSpec: HolySessionLaunchSpec,
        from synchronizedMetadata: HolyTmuxSessionMetadataSnapshot
    ) -> HolySessionLaunchSpec {
        HolyTmuxSessionMetadataMerge.resolve(launchSpec, from: synchronizedMetadata).launchSpec
    }

    /// A fast census carries synchronized registers, not a rich inspection.
    /// Feed only those registers and generated worker repairs into the same
    /// session merge used by rich discovery; preserve every uninspected field.
    @discardableResult
    func applyDiscoveredSessionMetadata(
        _ discovered: HolyDiscoveredTmuxSession,
        launchSpec: HolySessionLaunchSpec,
        to session: HolySession,
        refreshGitSnapshot: Bool = false
    ) -> Bool {
        guard !discovered.isStale else { return false }
        var metadataSpec = discovered.isMetadataComplete ? launchSpec : session.record.launchSpec
        if !discovered.isMetadataComplete {
            metadataSpec.workingDirectory = session.workingDirectory
        }
        if !discovered.isMetadataComplete,
           HolyMannaWorkerWorktrees.coordinates(discovered.workingDirectory ?? "") != nil,
           !HolyTmuxSessionTitle.isUserAuthored(in: metadataSpec),
           HolyTmuxSessionTitle.isMannaWorkerPlaceholder(metadataSpec.title) {
            metadataSpec.title = launchSpec.title
        }
        let synchronized = discovered.isMetadataComplete || discovered.hasHolySessionOptions
            || discovered.synchronizedMetadata != .empty
        var changed = session.applyDiscoveredLaunchMetadata(
            from: metadataSpec,
            synchronizedMetadata: synchronized ? discovered.synchronizedMetadata : nil,
            refreshGitSnapshot: refreshGitSnapshot && discovered.isMetadataComplete
        )
        // Apply host tombstones first. A deliberate empty note is never a
        // missing note, even when its value option was unset on another Mac.
        if discovered.synchronizedMetadata.note == nil,
           session.record.launchSpec.noteUpdatedAtMilliseconds == nil,
           session.record.launchSpec.note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
           let note = launchSpec.note {
            session.setNote(note)
            changed = true
        }
        return changed
    }

    private func applyDiscoveredLocalSessionMetadata(_ discoveredSessions: [HolyDiscoveredTmuxSession]) -> Bool {
        var changed = false

        for session in sessions where session.record.launchSpec.transport.kind == .local {
            guard case let .matched(discoveredSession) = HolyTmuxIdentityResolver.resolve(
                launchSpec: session.record.launchSpec,
                among: discoveredSessions
            ) else { continue }

            let launchSpec = localTmuxLaunchSpec(for: discoveredSession)
            changed = session.applyDiscoveredTmuxIdentity(discoveredSession) || changed
            changed = applyDiscoveredSessionMetadata(discoveredSession, launchSpec: launchSpec, to: session) || changed
        }

        if changed { refreshAgentStateMonitorIfNeeded() }
        return changed
    }

    private func applyDiscoveredRemoteSessionMetadata(
        _ discoveredSessions: [HolyDiscoveredTmuxSession],
        on host: HolyRemoteHostRecord
    ) -> Bool {
        var changed = false

        for session in sessions where session.record.launchSpec.transport.kind == .ssh {
            guard case let .matched(discoveredSession) = HolyTmuxIdentityResolver.resolve(
                launchSpec: session.record.launchSpec,
                among: discoveredSessions
            ) else { continue }

            let launchSpec = remoteTmuxLaunchSpec(for: discoveredSession, on: host)
            changed = session.applyDiscoveredTmuxIdentity(discoveredSession) || changed
            changed = applyDiscoveredSessionMetadata(discoveredSession, launchSpec: launchSpec, to: session,
                                                      refreshGitSnapshot: true) || changed
        }

        if changed { refreshAgentStateMonitorIfNeeded() }
        return changed
    }

    private func selectionEvents(from previousSessionID: UUID?, to nextSessionID: UUID?) -> [HolySessionEventDraft] {
        guard previousSessionID != nextSessionID,
              let nextSessionID,
              let session = sessions.first(where: { $0.id == nextSessionID }) else {
            return []
        }

        return [
            .selected(
                session: session,
                previousSessionID: previousSessionID,
                attention: coordinationBySessionID[nextSessionID]?.attention
            ),
        ]
    }

    private func nextShellTitle() -> String {
        "Shell \(sessions.count + 1)"
    }

    private func draftForNewSession() -> HolySessionDraft {
        HolySessionDraft(
            launchSpec: newDefaultLaunchProfileSpec(),
            contextualWorkingDirectory: contextualWorkingDirectory,
            contextualRepositoryRoot: contextualRepositoryRoot
        )
    }

    private func newDefaultLaunchProfileSpec() -> HolySessionLaunchSpec {
        let profile = defaultLaunchProfile ?? HolyLaunchProfile.localDefault()
        return launchSpec(for: profile)
    }

    private func launchSpec(for profile: HolyLaunchProfile) -> HolySessionLaunchSpec {
        contextualizedLaunchSpec(from: profile.launchSpecForNewSession(fallbackTitle: nextShellTitle()))
    }

    private func shouldBootstrapDefaultTmuxServer(for launchSpec: HolySessionLaunchSpec) -> Bool {
        guard launchSpec.transport.kind == .local,
              launchSpec.tmux == nil,
              launchSpec.command?.trimmingCharacters(in: .whitespacesAndNewlines) == "tmux" else {
            return false
        }

        return true
    }

    private func makeDraft(from launchSpec: HolySessionLaunchSpec) -> HolySessionDraft {
        HolySessionDraft(
            launchSpec: contextualizedLaunchSpec(from: launchSpec),
            contextualWorkingDirectory: contextualWorkingDirectory,
            contextualRepositoryRoot: contextualRepositoryRoot
        )
    }

    private func makeDraft(from task: HolyExternalTaskRecord) -> HolySessionDraft {
        let workingDirectory = task.preferredWorkingDirectory
            ?? task.preferredRepositoryRoot
            ?? contextualWorkingDirectory

        let launchSpec = HolySessionLaunchSpec(
            runtime: task.preferredRuntime,
            title: task.title,
            objective: task.summary.nilIfBlank,
            task: task.reference,
            budget: nil,
            tmux: .holyManagedDefault,
            workingDirectory: workingDirectory,
            command: task.preferredCommand,
            initialInput: task.preferredInitialInput,
            waitAfterCommand: false,
            environment: [:],
            workspace: nil
        )

        return HolySessionDraft(
            launchSpec: launchSpec,
            contextualWorkingDirectory: contextualWorkingDirectory,
            contextualRepositoryRoot: contextualRepositoryRoot
        )
    }

    private func loadTasks() {
        externalTasks = HolyTaskRepository.load()
        selectedTaskID = selectedTask?.id ?? externalTasks.first?.id
        reconcileExternalTasks(persistIfChanged: false)
    }

    private func loadRemoteHosts() {
        let loadedHosts = HolyRemoteHostRepository.load()
        let migratedHosts = loadedHosts.map(migrateRemoteHostIfNeeded(_:))
        let reconciledHosts = reconcileRemoteHosts(migratedHosts)
        remoteHosts = reconciledHosts
        if let selectedRemoteHostID,
           remoteHosts.contains(where: { $0.id == selectedRemoteHostID }) {
            self.selectedRemoteHostID = selectedRemoteHostID
        } else {
            self.selectedRemoteHostID = remoteHosts.first?.id
        }

        if reconciledHosts != loadedHosts {
            persistRemoteHosts()
        }
    }

    private func loadLaunchProfiles() {
        let state = HolyLaunchProfileRepository.loadState(remoteHosts: remoteHosts)
        launchProfiles = state.profiles
        defaultLaunchProfileID = state.defaultProfileID
    }

    private func persistTasks() {
        repositories.saveTasks(externalTasks)
    }

    private func persistRemoteHosts() {
        repositories.saveRemoteHosts(remoteHosts)
    }

    private func persistLaunchProfiles() {
        repositories.saveLaunchProfiles(
            .init(
                profiles: launchProfiles,
                defaultProfileID: defaultLaunchProfileID
            )
        )
    }

    private func reconcileLaunchProfiles(persistIfChanged: Bool = true) {
        let nextState = HolyLaunchProfileRepository.reconciledState(
            loadedProfiles: launchProfiles,
            loadedDefaultID: defaultLaunchProfileID,
            remoteHosts: remoteHosts
        )

        guard nextState.profiles != launchProfiles || nextState.defaultProfileID != defaultLaunchProfileID else {
            return
        }

        launchProfiles = nextState.profiles
        defaultLaunchProfileID = nextState.defaultProfileID
        if persistIfChanged {
            persistLaunchProfiles()
        }
    }

    private func mergeImportedRemoteHosts(_ importedHosts: [HolyRemoteHostRecord], sourceLabel: String) {
        guard !importedHosts.isEmpty else {
            remoteHostImportMessage = "No machines found in \(sourceLabel.lowercased())."
            return
        }

        let previousHostCount = remoteHosts.count
        var existingHostsByDestination: [String: HolyRemoteHostRecord] = [:]
        for host in remoteHosts {
            existingHostsByDestination[host.sshDestination.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = host
        }

        for importedHost in importedHosts {
            let normalizedHost = importedHost.normalized()
            let key = normalizedHost.sshDestination.lowercased()

            guard existingHostsByDestination[key] == nil else { continue }
            remoteHosts.append(normalizedHost)
            existingHostsByDestination[key] = normalizedHost
        }

        remoteHosts = reconcileRemoteHosts(remoteHosts)
        remoteHosts.sort { lhs, rhs in
            lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle) == .orderedAscending
        }

        if let selectedRemoteHostID,
           remoteHosts.contains(where: { $0.id == selectedRemoteHostID }) {
            self.selectedRemoteHostID = selectedRemoteHostID
        } else {
            self.selectedRemoteHostID = remoteHosts.first?.id
        }

        persistRemoteHosts()
        reconcileLaunchProfiles()

        let addedHosts = max(0, remoteHosts.count - previousHostCount)
        if addedHosts == 0 {
            remoteHostImportMessage = "No new machines found in \(sourceLabel.lowercased())."
        } else if addedHosts == 1 {
            remoteHostImportMessage = "Added 1 machine from \(sourceLabel)."
        } else {
            remoteHostImportMessage = "Added \(addedHosts) machines from \(sourceLabel)."
        }
    }

    private func migrateRemoteHostIfNeeded(_ host: HolyRemoteHostRecord) -> HolyRemoteHostRecord {
        // An explicit namespace is user configuration, not an old spelling of
        // automatic discovery. In particular, holy does not imply default.
        host.normalized()
    }

    private func reconcileRemoteHosts(_ hosts: [HolyRemoteHostRecord]) -> [HolyRemoteHostRecord] {
        var hostsByConnectionKey: [String: HolyRemoteHostRecord] = [:]

        for host in hosts.map(migrateRemoteHostIfNeeded(_:)) {
            let normalizedHost = host.normalized()
            guard !HolyLocalMachineIdentity.current.shouldHideAsRemote(normalizedHost) else { continue }

            let connectionKey = remoteHostConnectionKey(for: normalizedHost)
            if let existingHost = hostsByConnectionKey[connectionKey] {
                hostsByConnectionKey[connectionKey] = mergedRemoteHost(existingHost, normalizedHost, connectionKey: connectionKey)
            } else {
                hostsByConnectionKey[connectionKey] = canonicalRemoteHost(normalizedHost, connectionKey: connectionKey)
            }
        }

        return hostsByConnectionKey.values.sorted { lhs, rhs in
            lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle) == .orderedAscending
        }
    }

    private func remoteHostConnectionKey(for host: HolyRemoteHostRecord) -> String {
        let destination = host.sshDestination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !destination.isEmpty else { return "manual:\(host.id.uuidString)" }

        let candidates = [
            host.label,
            destination,
            destination.components(separatedBy: ".").first ?? destination,
        ]

        if let firstUsefulToken = candidates
            .flatMap(\.holyConnectionTokenSet)
            .first(where: { !Self.remoteHostIgnoredConnectionTokens.contains($0) }) {
            return firstUsefulToken
        }

        return destination.holyMachineIdentityKey.nilIfBlank ?? destination.lowercased()
    }

    private func mergedRemoteHost(
        _ lhs: HolyRemoteHostRecord,
        _ rhs: HolyRemoteHostRecord,
        connectionKey: String
    ) -> HolyRemoteHostRecord {
        let preferred = preferredRemoteHost(lhs, rhs)
        let fallback = preferred.id == lhs.id ? rhs : lhs

        return canonicalRemoteHost(
            HolyRemoteHostRecord(
                id: preferred.id,
                label: preferred.label,
                sshDestination: preferred.sshDestination,
                tmuxSocketName: preferred.tmuxSocketName ?? fallback.tmuxSocketName,
                createdAt: min(lhs.createdAt, rhs.createdAt),
                updatedAt: max(lhs.updatedAt, rhs.updatedAt),
                lastDiscoveredAt: latestDate(lhs.lastDiscoveredAt, rhs.lastDiscoveredAt)
            ),
            connectionKey: connectionKey
        )
    }

    private func canonicalRemoteHost(
        _ host: HolyRemoteHostRecord,
        connectionKey: String
    ) -> HolyRemoteHostRecord {
        host.normalized()
    }

    private func preferredRemoteHost(
        _ lhs: HolyRemoteHostRecord,
        _ rhs: HolyRemoteHostRecord
    ) -> HolyRemoteHostRecord {
        remoteHostPreferenceScore(lhs) >= remoteHostPreferenceScore(rhs) ? lhs : rhs
    }

    private func remoteHostPreferenceScore(_ host: HolyRemoteHostRecord) -> Int {
        let destination = host.sshDestination.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let label = host.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var score = 0

        if !destination.contains(".tail") { score += 40 }
        if destination == label { score += 30 }
        if !destination.contains("-lan") && !label.contains("-lan") { score += 20 }
        if host.lastDiscoveredAt != nil { score += 10 }
        return score
    }

    private func latestDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case let (lhs?, rhs?):
            return max(lhs, rhs)
        case let (lhs?, nil):
            return lhs
        case let (nil, rhs?):
            return rhs
        case (nil, nil):
            return nil
        }
    }

    private func reconcileExternalTasks(persistIfChanged: Bool = true) {
        guard !externalTasks.isEmpty else { return }

        var nextTasks: [HolyExternalTaskRecord] = []
        nextTasks.reserveCapacity(externalTasks.count)

        for task in externalTasks {
            var nextTask = task.normalized()

            if let session = sessions.first(where: { $0.record.launchSpec.task?.id == task.id }) {
                nextTask.linkedSessionID = session.id
                nextTask.linkedSessionTitle = session.title
                nextTask.linkedSessionPhase = session.phase
                nextTask.status = taskStatus(for: session.phase)
            } else if let archivedSession = archivedSessions.first(where: { $0.record.launchSpec.task?.id == task.id }) {
                nextTask.linkedSessionID = archivedSession.sourceSessionID
                nextTask.linkedSessionTitle = archivedSession.title
                nextTask.linkedSessionPhase = archivedSession.phase
                nextTask.status = taskStatus(for: archivedSession.phase)
            } else {
                nextTask.linkedSessionID = nil
                nextTask.linkedSessionTitle = nil
                nextTask.linkedSessionPhase = nil
            }

            if nextTask != task {
                nextTask = HolyExternalTaskRecord(
                    id: nextTask.id,
                    sourceKind: nextTask.sourceKind,
                    sourceLabel: nextTask.sourceLabel,
                    externalID: nextTask.externalID,
                    canonicalURL: nextTask.canonicalURL,
                    title: nextTask.title,
                    summary: nextTask.summary,
                    preferredRuntime: nextTask.preferredRuntime,
                    preferredWorkingDirectory: nextTask.preferredWorkingDirectory,
                    preferredRepositoryRoot: nextTask.preferredRepositoryRoot,
                    preferredCommand: nextTask.preferredCommand,
                    preferredInitialInput: nextTask.preferredInitialInput,
                    status: nextTask.status,
                    linkedSessionID: nextTask.linkedSessionID,
                    linkedSessionTitle: nextTask.linkedSessionTitle,
                    linkedSessionPhase: nextTask.linkedSessionPhase,
                    createdAt: nextTask.createdAt,
                    updatedAt: .now,
                    lastImportedAt: nextTask.lastImportedAt
                )
            }

            nextTasks.append(nextTask)
        }

        guard nextTasks != externalTasks else { return }
        externalTasks = nextTasks
        if persistIfChanged {
            persistTasks()
        }
    }

    private func taskStatus(for phase: HolySessionPhase) -> HolyExternalTaskStatus {
        switch phase {
        case .active, .working:
            return .active
        case .waitingInput:
            return .waitingInput
        case .completed:
            return .done
        case .failed:
            return .failed
        }
    }

    private func makeDraftOwnershipPreview(
        for draft: HolySessionDraft,
        intent: HolyDraftLaunchIntent
    ) -> HolySessionOwnership? {
        guard draft.transportKind == .local else {
            return nil
        }

        let fallbackWorktreePath: String?
        switch draft.workspaceStrategy {
        case .createManagedWorktree:
            fallbackWorktreePath = HolyWorktreeManager.predictedManagedWorktreePath(
                repositoryRoot: draft.repositoryRoot.nilIfBlank,
                branchName: draft.branchName.nilIfBlank,
                runtime: draft.runtime,
                title: draft.launchSpec.title
            )
        case .directDirectory, .attachExistingWorktree:
            fallbackWorktreePath = normalizedPath(draft.workingDirectory.nilIfBlank)
        }

        let repositoryRoot = intent.repositoryRoot
            ?? normalizedPath(draft.repositoryRoot.nilIfBlank)
        let worktreePath = intent.worktreePath ?? fallbackWorktreePath
        let branchName = intent.branchName ?? draft.branchName.nilIfBlank

        guard repositoryRoot != nil || worktreePath != nil || branchName != nil else {
            return nil
        }

        return .preview(
            strategy: draft.workspaceStrategy,
            repositoryRoot: repositoryRoot,
            worktreePath: worktreePath,
            branchName: branchName
        )
    }

    private func contextualizedLaunchSpec(from templateLaunchSpec: HolySessionLaunchSpec) -> HolySessionLaunchSpec {
        var spec = templateLaunchSpec
        let defaultWorkingDirectory = contextualWorkingDirectory
        let defaultRepositoryRoot = contextualRepositoryRoot

        if spec.transport.isRemote {
            spec.workspace = nil
            return spec
        }

        if spec.workingDirectory == nil,
           spec.workspace?.strategy != .createManagedWorktree {
            spec.workingDirectory = defaultWorkingDirectory
        }

        if spec.workspace == nil,
           spec.workingDirectory == nil {
            spec.workingDirectory = defaultWorkingDirectory
        }

        if var workspace = spec.workspace {
            switch workspace.strategy {
            case .directDirectory:
                spec.workingDirectory = spec.workingDirectory ?? defaultWorkingDirectory
            case .attachExistingWorktree:
                spec.workingDirectory = spec.workingDirectory ?? defaultWorkingDirectory
            case .createManagedWorktree:
                workspace.repositoryRoot = workspace.repositoryRoot ?? defaultRepositoryRoot ?? defaultWorkingDirectory
                if workspace.branchName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                    workspace.branchName = nil
                }
                spec.workspace = workspace
                spec.workingDirectory = nil
            }
        }

        return spec
    }

    private var contextualWorkingDirectory: String? {
        selectedSession?.workingDirectory ?? FileManager.default.homeDirectoryForCurrentUser.path
    }

    private var contextualRepositoryRoot: String? {
        selectedSession?.gitSnapshot?.repositoryRoot
    }

    private func draftIntent(for draft: HolySessionDraft) async -> HolyDraftLaunchIntent {
        let launchSpec = contextualizedLaunchSpec(from: draft.launchSpec)

        guard draft.transportKind == .local else {
            return .empty
        }

        switch draft.workspaceStrategy {
        case .createManagedWorktree:
            let repositoryRoot = normalizedPath(
                draft.repositoryRoot.nilIfBlank ?? launchSpec.workspace?.repositoryRoot
            )
            let branchName = draft.branchName.nilIfBlank
                ?? launchSpec.workspace?.branchName
                ?? HolyWorktreeManager.suggestedBranchName(for: launchSpec.title, runtime: launchSpec.runtime)
            let predictedPath = normalizedPath(
                HolyWorktreeManager.predictedManagedWorktreePath(
                    repositoryRoot: repositoryRoot,
                    branchName: branchName,
                    runtime: launchSpec.runtime,
                    title: launchSpec.title
                )
            )

            return .init(
                worktreePath: predictedPath,
                repositoryRoot: repositoryRoot,
                branchName: branchName
            )

        case .directDirectory, .attachExistingWorktree:
            let requestedDirectory = normalizedPath(launchSpec.workingDirectory)
            guard let requestedDirectory else {
                return .empty
            }

            guard let snapshot = await HolyGitClient.shared.snapshot(for: requestedDirectory) else {
                return .init(
                    worktreePath: requestedDirectory,
                    repositoryRoot: nil,
                    branchName: nil
                )
            }

            return .init(
                worktreePath: normalizedPath(snapshot.worktreePath),
                repositoryRoot: normalizedPath(snapshot.repositoryRoot),
                branchName: snapshot.isDetachedHead ? nil : snapshot.branch.nilIfBlank
            )
        }
    }

    private func normalizedPath(_ path: String?) -> String? {
        guard let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }

        return URL(fileURLWithPath: trimmed).standardizedFileURL.path
    }

    private func filesystemNamespaceKey(for session: HolySession) -> String? {
        filesystemNamespaceKey(for: session.record.launchSpec)
    }

    private func filesystemNamespaceKey(for launchSpec: HolySessionLaunchSpec) -> String? {
        let transport = launchSpec.transport.normalized
        switch transport.kind {
        case .local:
            return "local"
        case .ssh:
            guard let destination = transport.sshDestination?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .nilIfBlank else {
                return nil
            }

            return "ssh:\(destination.lowercased())"
        }
    }

    private func synchronizeSessionObservations() {
        sessionObservationCancellables.removeAll()
        sessionMutationBatch.reset()
        rosterGroupingKeys = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, HolyRosterGroupingKey($0)) })

        for session in sessions {
            session.objectWillChange
                .sink { [weak self, weak session] _ in
                    MainActor.assumeIsolated {
                        guard let self, let session else { return }
                        self.sessionMutationBatch.enqueue(session.id)
                    }
                }
                .store(in: &sessionObservationCancellables)
        }
    }

    private func bindSessions(migratePersistedAttention: Bool = false) {
        recomputeCoordination()
        reconcileAttentionMetadata(
            markSelectedSeen: false,
            migratePersistedRows: migratePersistedAttention
        )
        refreshAgentStateMonitorIfNeeded()
        sessionSupervisor.sessionBindingsDidChange(for: currentSessionStoreState)
        refreshHostsRowStatusesIfShown()
    }

    private func handleSessionMutations(for ids: [UUID]) {
        let changedIDs = Set(ids)
        let changedSessions = sessions.filter { changedIDs.contains($0.id) }
        guard !changedSessions.isEmpty else { return }
        // Published emits before assignment. The existing main-queue batch
        // reads completed mutations, including a lone git/cwd/activity update.
        for session in changedSessions {
            let key = HolyRosterGroupingKey(session)
            guard rosterGroupingKeys[session.id] != key else { continue }
            rosterGroupingKeys[session.id] = key
            rosterGroupingRevision &+= 1
        }
        if let latestAgentEvent = changedSessions.compactMap({ $0.agentStateEnvelope?.occurredAt }).max(),
           latestAgentEvent > attentionClock {
            attentionClock = max(.now, latestAgentEvent)
        }
        reconcileAttentionMetadata(markSelectedSeen: false)
        for session in changedSessions {
            scheduleAuthoritativeAgentNotificationIfNeeded(for: session)
        }
        recomputeCoordination()
        if let selectedSessionID, changedIDs.contains(selectedSessionID) {
            scheduleSelectedSessionSeenMark()
        }
        let state = currentSessionStoreState
        let attention = coordinationBySessionID.mapValues(\.attention)
        for session in changedSessions {
            sessionSupervisor.sessionDidMutate(session, in: state, attentionBySessionID: attention)
        }
        if autoReapDoneWorkers,
           changedSessions.contains(where: { session in
               guard HolyLeadParentage.isWorker(session), !session.isLeadSession,
                     let lifecycle = session.agentStateEnvelope?.lifecycle else { return false }
               return lifecycle == .finished || lifecycle == .idle || lifecycle == .ended
           }) {
            scheduleAutoReapIfNeeded(delay: 8.0)
        }
        refreshHostsRowStatusesIfShown()
    }

    private func scheduleAuthoritativeAgentNotificationIfNeeded(
        for session: HolySession,
        envelope explicitEnvelope: HolyAgentStateEnvelope? = nil,
        observedAt explicitObservedAt: Date? = nil
    ) {
        retireSupersededWorkingLeaseNotification(for: session)
        guard let envelope = explicitEnvelope ?? session.agentStateEnvelope,
              envelope.lifecycle == .finished
                || envelope.lifecycle == .needsUser
                || envelope.lifecycle == .failed
                || HolyAgentNotificationPolicy.isWorkingLeaseExpired(envelope, at: .now),
              var metadata = attentionMetadataBySessionID[session.id] else {
            return
        }

        // An expired claim is actionable only while it is still the latest
        // unambiguous hook. A delayed retry must not resurrect a resolved stall.
        if envelope.lifecycle == .working {
            guard session.agentStateEnvelope?.eventIdentity == envelope.eventIdentity,
                  agentStateConflictBySessionID[session.id] == nil,
                  producerProcessAliveBySessionID[session.id] != false,
                  !session.surfaceView.processProvablyExited else { return }
        }

        let eventID = HolyAgentNotificationPolicy.eventID(for: envelope)
        let sessionID = session.id

        // Cross-host seen truth suppresses or retracts finish/failure alerts on
        // this viewer too. Questions and permissions remain demanding because
        // a read acknowledgement does not resolve their producer lifecycle.
        if HolyAgentNotificationPolicy.sharedSeenAcknowledges(envelope, state: metadata.sharedSeenState) {
            let committedAtMilliseconds = HolyAgentNotificationPolicy.alertOccurredAtMilliseconds(
                envelope: envelope,
                observedAt: explicitObservedAt ?? session.agentStateObservedAt ?? .now
            )
            let didAcknowledge = metadata.acknowledgeAuthoritativeNotification(
                eventID: eventID,
                occurredAtMilliseconds: committedAtMilliseconds,
                at: .now
            )
            attentionMetadataBySessionID[sessionID] = metadata
            notificationIssuesBySessionID.removeValue(forKey: sessionID)
            pendingAgentNotificationEventIDs.removeValue(forKey: sessionID)
            clearAgentNotificationRetryState(for: sessionID)
            let identifier = HolyAgentNotificationPolicy.requestIdentifier(
                sessionID: sessionID,
                eventID: eventID
            )
            agentNotificationLedger.retract([identifier])
            if didAcknowledge {
                persist(waitForDisk: false)
            }
            return
        }

        guard pendingAgentNotificationEventIDs[sessionID] == nil else { return }

        if agentNotificationRetryEventIDs[sessionID] != eventID {
            agentNotificationRetryTasks.removeValue(forKey: sessionID)?.cancel()
            agentNotificationRetryEventIDs[sessionID] = eventID
            agentNotificationRetryAttempts[sessionID] = 0
            agentNotificationRetryNotBefore[sessionID] = .distantPast
        }
        guard Date.now >= (agentNotificationRetryNotBefore[sessionID] ?? .distantPast) else {
            return
        }

        if metadata.notificationTrackingVersion != HolySessionAttentionMetadata.currentNotificationTrackingVersion {
            metadata.notificationTrackingVersion = HolySessionAttentionMetadata.currentNotificationTrackingVersion
            metadata.notificationTrackingStartedAt = workspaceStartedAt
        }

        // On the first hook-aware launch, adopt pre-existing durable state
        // without replaying a banner for every historical session. The cutoff
        // persists, so an event committed while Holy is closed is still replayed
        // exactly once on the next launch.
        let notificationTrackingStartedAt = metadata.notificationTrackingStartedAt ?? workspaceStartedAt
        let observedAt = explicitObservedAt ?? session.agentStateObservedAt ?? .now
        guard HolyAgentNotificationPolicy.shouldNotify(for: .init(
            envelope: envelope,
            observedAt: observedAt,
            trackingStartedAt: notificationTrackingStartedAt,
            lastNotifiedEventID: metadata.lastNotifiedAuthoritativeEventID,
            lastNotifiedOccurredAtMilliseconds: metadata.lastNotifiedEventAtMilliseconds,
            processExited: session.surfaceView.processProvablyExited,
            producerProcessAlive: producerProcessAliveBySessionID[session.id],
            now: .now
        )) else {
            let committedAtMilliseconds = HolyAgentNotificationPolicy.alertOccurredAtMilliseconds(
                envelope: envelope,
                observedAt: observedAt
            )
            guard metadata.acknowledgeAuthoritativeNotification(
                eventID: eventID,
                occurredAtMilliseconds: committedAtMilliseconds,
                at: .now
            ) else {
                notificationIssuesBySessionID.removeValue(forKey: sessionID)
                clearAgentNotificationRetryState(for: sessionID)
                return
            }
            attentionMetadataBySessionID[session.id] = metadata
            notificationIssuesBySessionID.removeValue(forKey: sessionID)
            clearAgentNotificationRetryState(for: session.id)
            persist(waitForDisk: false)
            return
        }

        let title: String
        let requestAttention: Bool
        switch envelope.lifecycle {
        case .finished:
            title = "Agent replied"
            requestAttention = false
        case .failed:
            title = "Agent failed: needs you"
            requestAttention = true
        case .needsUser:
            title = "Agent needs you"
            requestAttention = true
        case .working:
            // The lease-expiry alert: the same plain diagnostic the roster
            // shows, never worded as a question or a failure.
            title = HolySessionIndicatorPolicy.unverifiedWorkTitle
            requestAttention = true
        case .idle, .ended:
            return
        }

        if requestAttention,
           agentNotificationRetryAttempts[sessionID, default: 0] == 0 {
            NSApp.requestUserAttention(.criticalRequest)
        }
        pendingAgentNotificationEventIDs[sessionID] = eventID
        agentNotificationLedger.notePosting(
            HolyAgentNotificationPolicy.requestIdentifier(sessionID: sessionID, envelope: envelope)
        )
        session.surfaceView.showUserNotification(
            title: "\(title): \(session.title)",
            body: ([session.displayTitle] + (envelope.lifecycle == .working
                ? [
                    HolySessionIndicatorPolicy.unverifiedWorkExplanation,
                    HolyAgentNotificationPolicy.workingLeaseEvidenceDetail(for: envelope),
                ]
                : [envelope.reasonCode]))
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
                .joined(separator: " · "),
            requireFocus: false,
            identifier: HolyAgentNotificationPolicy.requestIdentifier(
                sessionID: session.id,
                envelope: envelope
            ),
            holySessionID: session.id
        ) { [weak self] result in
            self?.completeAuthoritativeAgentNotification(
                result,
                sessionID: sessionID,
                envelope: envelope,
                observedAt: observedAt
            )
        }
    }

    private func completeAuthoritativeAgentNotification(
        _ result: Result<Void, GhosttyNotificationSchedulingError>,
        sessionID: UUID,
        envelope: HolyAgentStateEnvelope,
        observedAt: Date
    ) {
        let eventID = HolyAgentNotificationPolicy.eventID(for: envelope)
        if pendingAgentNotificationEventIDs[sessionID] == eventID {
            pendingAgentNotificationEventIDs.removeValue(forKey: sessionID)
        }
        let identifier = HolyAgentNotificationPolicy.requestIdentifier(
            sessionID: sessionID,
            envelope: envelope
        )
        switch result {
        case .success:
            // The center accepted it, even if a focus retraction already
            // dropped the identifier while `add` was in flight.
            agentNotificationLedger.notePosting(identifier)
        case .failure:
            agentNotificationLedger.noteNotPosted(identifier)
        }
        guard agentNotificationRetryEventIDs[sessionID] == eventID else {
            if case .success = result {
                // Focus can acknowledge and remove a request while the system
                // is still accepting it. Remove it again after that late add.
                agentNotificationLedger.retract([identifier])
            }
            return
        }

        switch result {
        case .success:
            guard var metadata = attentionMetadataBySessionID[sessionID] else { return }
            metadata.notificationTrackingVersion = HolySessionAttentionMetadata.currentNotificationTrackingVersion
            _ = metadata.acknowledgeAuthoritativeNotification(
                eventID: eventID,
                occurredAtMilliseconds: HolyAgentNotificationPolicy.alertOccurredAtMilliseconds(
                    envelope: envelope,
                    observedAt: observedAt
                ),
                at: .now
            )
            attentionMetadataBySessionID[sessionID] = metadata
            notificationIssuesBySessionID.removeValue(forKey: sessionID)
            clearAgentNotificationRetryState(for: sessionID)
            persist(waitForDisk: false)

            // A newer actionable event may have arrived while this session's
            // earlier request was in flight. Serialize delivery per session so
            // an older callback can never overwrite the newer acknowledgement.
            if let session = session(withID: sessionID),
               let current = session.agentStateEnvelope,
               current.eventIdentity != envelope.eventIdentity {
                scheduleAuthoritativeAgentNotificationIfNeeded(for: session)
            }

        case let .failure(error):
            notificationIssuesBySessionID[sessionID] =
                "Desktop notification pending: \(error.localizedDescription)"

            if error == .authorizationDenied {
                // Do not spin while macOS permission is off. Returning to Holy
                // rechecks permission; the durable roster state remains visible.
                agentNotificationRetryNotBefore[sessionID] = .distantFuture
                return
            }

            let attempt = min(agentNotificationRetryAttempts[sessionID, default: 0] + 1, 7)
            agentNotificationRetryAttempts[sessionID] = attempt
            let delay = min(pow(2, Double(attempt)), 60)
            agentNotificationRetryNotBefore[sessionID] = .now.addingTimeInterval(delay)
            agentNotificationRetryTasks.removeValue(forKey: sessionID)?.cancel()
            agentNotificationRetryTasks[sessionID] = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: .seconds(delay))
                } catch {
                    return
                }
                guard let self,
                      self.agentNotificationRetryEventIDs[sessionID] == eventID,
                      let session = self.session(withID: sessionID) else { return }
                self.agentNotificationRetryTasks.removeValue(forKey: sessionID)
                self.scheduleAuthoritativeAgentNotificationIfNeeded(
                    for: session,
                    envelope: envelope,
                    observedAt: observedAt
                )
            }
        }
    }

    private func retireSupersededWorkingLeaseNotification(for session: HolySession) {
        let currentEventID = session.agentStateEnvelope.map(HolyAgentNotificationPolicy.eventID(for:))
        let workingClaimStillValid = producerProcessAliveBySessionID[session.id] != false
            && !session.surfaceView.processProvablyExited
            && agentStateConflictBySessionID[session.id] == nil
        let previousEventIDs = [
            attentionMetadataBySessionID[session.id]?.lastNotifiedAuthoritativeEventID,
            pendingAgentNotificationEventIDs[session.id],
            agentNotificationRetryEventIDs[session.id],
        ].compactMap(\.self)
        for eventID in Set(previousEventIDs) where HolyAgentNotificationPolicy.isWorkingLeaseEventID(eventID)
            && (eventID != currentEventID || !workingClaimStillValid) {
            agentNotificationLedger.retract([
                HolyAgentNotificationPolicy.requestIdentifier(sessionID: session.id, eventID: eventID),
            ])
            if pendingAgentNotificationEventIDs[session.id] == eventID {
                pendingAgentNotificationEventIDs.removeValue(forKey: session.id)
            }
            if agentNotificationRetryEventIDs[session.id] == eventID {
                clearAgentNotificationRetryState(for: session.id)
                notificationIssuesBySessionID.removeValue(forKey: session.id)
            }
        }
    }

    private func clearAgentNotificationRetryState(for sessionID: UUID) {
        agentNotificationRetryTasks.removeValue(forKey: sessionID)?.cancel()
        agentNotificationRetryEventIDs.removeValue(forKey: sessionID)
        agentNotificationRetryAttempts.removeValue(forKey: sessionID)
        agentNotificationRetryNotBefore.removeValue(forKey: sessionID)
    }

    private func retryPendingAgentNotificationsAfterActivation() {
        for session in sessions where notificationIssuesBySessionID[session.id] != nil {
            agentNotificationRetryNotBefore[session.id] = .distantPast
            scheduleAuthoritativeAgentNotificationIfNeeded(for: session)
        }
    }

    /// Cheap fingerprint of every input `makeCoordination` reads. Terminal
    /// output (scrolling, redraws) churns `HolySession` constantly but never
    /// touches these fields, so when the fingerprint is unchanged we skip the
    /// O(N^2) coordination recompute entirely.
    private var lastCoordinationInputSignature: [HolyCoordinationInput]?

    private func coordinationInputSignature(for session: HolySession) -> HolyCoordinationInput {
        let ownership = session.ownership
        let snapshot = session.gitSnapshot
        return .init(
            id: session.id,
            runtime: session.displayRuntime.rawValue,
            namespace: filesystemNamespaceKey(for: session),
            repositoryRoot: ownership.repositoryRoot,
            worktreePath: ownership.worktreePath,
            branchName: ownership.branchName,
            snapshotRepositoryRoot: snapshot?.repositoryRoot,
            changedFiles: snapshot?.changedFiles,
            phase: session.phase.rawValue,
            title: title(forSessionID: session.id),
            hasOwnershipDrift: session.hasBranchOwnershipDrift,
            ownershipStatusText: session.ownershipStatusText,
            runtimeActivityKind: session.runtimeTelemetry.activityKind.rawValue
        )
    }

    private struct PreparedDirtySet {
        let files: [HolyGitFileChange]
        let paths: [String]
        let set: Set<String>
        let sorted: [String]
    }

    private struct DirtySetWorktreeKey: Hashable {
        let namespace: String?
        let worktreePath: String
    }

    private struct PreparedCoordinationSession {
        let session: HolySession
        let namespace: String?
        let repositoryRoot: String?
        let worktreePath: String?
        let branchName: String?
        let snapshotRepositoryRoot: String?
        let dirtySet: PreparedDirtySet?
        let title: String
    }

    private func recomputeCoordination() {
        let signature = sessions.map { coordinationInputSignature(for: $0) }
        if let lastCoordinationInputSignature,
           lastCoordinationInputSignature == signature {
            return
        }
        lastCoordinationInputSignature = signature

        var dirtySetsByWorktree: [DirtySetWorktreeKey: [PreparedDirtySet]] = [:]
        var titlesByID: [UUID: String] = [:]
        titlesByID.reserveCapacity(sessions.count)

        let prepared: [PreparedCoordinationSession] = sessions.map { session in
            let sessionTitle = title(forSessionID: session.id)
            titlesByID[session.id] = sessionTitle
            let namespace = filesystemNamespaceKey(for: session)
            let ownership = session.ownership
            let repoRoot = normalizedPath(ownership.repositoryRoot)
            let worktree = normalizedPath(ownership.worktreePath)
            let snapshot = session.gitSnapshot
            let snapshotRepoRoot = normalizedPath(snapshot?.repositoryRoot)

            let dirtySet: PreparedDirtySet?
            if let snapshot {
                let key = DirtySetWorktreeKey(
                    namespace: namespace,
                    worktreePath: normalizedPath(snapshot.worktreePath) ?? snapshot.worktreePath
                )
                if let existing = dirtySetsByWorktree[key]?.first(where: { $0.files == snapshot.changedFiles }) {
                    dirtySet = existing
                } else {
                    // CoW-shared [String] buffer lets Swift Array == short-circuit
                    // in O(1) across sessions sharing the same worktree snapshot.
                    let paths = snapshot.changedFiles.map(\.path)
                    let pathSet = Set(paths)
                    let built = PreparedDirtySet(
                        files: snapshot.changedFiles,
                        paths: paths,
                        set: pathSet,
                        sorted: pathSet.sorted()
                    )
                    dirtySetsByWorktree[key, default: []].append(built)
                    dirtySet = built
                }
            } else {
                dirtySet = nil
            }

            return PreparedCoordinationSession(
                session: session,
                namespace: namespace,
                repositoryRoot: repoRoot,
                worktreePath: worktree,
                branchName: ownership.branchName,
                snapshotRepositoryRoot: snapshotRepoRoot,
                dirtySet: dirtySet,
                title: sessionTitle
            )
        }

        var next: [UUID: HolySessionCoordination] = [:]
        next.reserveCapacity(prepared.count)
        for entry in prepared {
            next[entry.session.id] = makeCoordination(for: entry, allPrepared: prepared, titlesByID: titlesByID)
        }

        sessionSupervisor.reconcileAlerts(
            sessions: sessions,
            coordinationBySessionID: next
        )

        if next != coordinationBySessionID {
            coordinationBySessionID = next
        }
    }

    private func makeCoordination(
        for entry: PreparedCoordinationSession,
        allPrepared: [PreparedCoordinationSession],
        titlesByID: [UUID: String]
    ) -> HolySessionCoordination {
        let session = entry.session
        if session.displayRuntime == .shell {
            return coordinationWithoutOwnershipConflict(for: session)
        }

        let sessionRepositoryRoot = entry.repositoryRoot
        let sessionWorktreePath = entry.worktreePath
        let sessionBranchName = entry.branchName
        let sessionNamespaceKey = entry.namespace

        if sessionRepositoryRoot == nil,
           sessionWorktreePath == nil,
           session.gitSnapshot == nil {
            return coordinationWithoutOwnershipConflict(for: session)
        }

        var sharedWorktreeSessionIDs: Set<UUID> = []
        var sharedBranchSessionIDs: Set<UUID> = []
        var attributionPeers: [HolyCoordinationFileAttribution.Peer] = []

        let sessionFiles = entry.dirtySet?.set ?? []

        for other in allPrepared where other.session.id != session.id {
            guard let sessionNamespaceKey,
                  other.namespace == sessionNamespaceKey else {
                continue
            }

            var sharesWorktree = false
            if let sessionWorktreePath,
               let otherWorktreePath = other.worktreePath,
               otherWorktreePath == sessionWorktreePath {
                sharedWorktreeSessionIDs.insert(other.session.id)
                sharesWorktree = true
            }

            if let sessionRepositoryRoot,
               let otherRepositoryRoot = other.repositoryRoot,
               sessionRepositoryRoot == otherRepositoryRoot,
               let sessionBranchName,
               let otherBranchName = other.branchName,
               sessionBranchName == otherBranchName {
                sharedBranchSessionIDs.insert(other.session.id)
            }

            var comparableFiles: [String]?
            if let otherDirty = other.dirtySet,
               let sessionRepositoryRoot,
               other.snapshotRepositoryRoot == sessionRepositoryRoot {
                comparableFiles = otherDirty.paths
            }

            guard sharesWorktree || comparableFiles != nil else { continue }

            attributionPeers.append(.init(
                id: other.session.id,
                sharesWorktree: sharesWorktree,
                changedFiles: comparableFiles
            ))
        }

        let attribution = HolyCoordinationFileAttribution.attribute(
            sessionFiles: sessionFiles,
            peers: attributionPeers
        )
        let overlappingSessionIDs = attribution.overlappingSessionIDs
        let overlappingFiles = attribution.overlappingFiles

        let titleLookup: (UUID) -> String = { titlesByID[$0] ?? self.title(forSessionID: $0) }
        let orderedSharedWorktreeIDs = sharedWorktreeSessionIDs.sorted { lhs, rhs in
            titleLookup(lhs) < titleLookup(rhs)
        }
        let orderedSharedBranchIDs = sharedBranchSessionIDs.sorted { lhs, rhs in
            titleLookup(lhs) < titleLookup(rhs)
        }
        let orderedOverlapIDs = overlappingSessionIDs.sorted { lhs, rhs in
            titleLookup(lhs) < titleLookup(rhs)
        }
        let orderedOverlapFiles = overlappingFiles.sorted()
        let orderedSharedWorktreeFiles: [String]
        if attribution.sharedWorktreeChangedFiles.isEmpty {
            orderedSharedWorktreeFiles = []
        } else if let ownDirty = entry.dirtySet,
                  attribution.sharedWorktreeChangedFiles.count == ownDirty.set.count,
                  attribution.sharedWorktreeChangedFiles == ownDirty.set {
            orderedSharedWorktreeFiles = ownDirty.sorted
        } else {
            orderedSharedWorktreeFiles = attribution.sharedWorktreeChangedFiles.sorted()
        }

        return .init(
            attention: attention(
                for: session.phase,
                hasBlockingConflict: !orderedSharedWorktreeIDs.isEmpty || !orderedOverlapFiles.isEmpty,
                hasSharedBranch: !orderedSharedBranchIDs.isEmpty,
                hasOwnershipDrift: session.hasBranchOwnershipDrift,
                runtimeActivityKind: session.runtimeTelemetry.activityKind
            ),
            summary: summary(
                .init(
                    phase: session.phase,
                    sharedWorktreeCount: orderedSharedWorktreeIDs.count,
                    sharedWorktreeChangedFileCount: orderedSharedWorktreeFiles.count,
                    sharedBranchCount: orderedSharedBranchIDs.count,
                    overlappingFileCount: orderedOverlapFiles.count,
                    overlappingSessionCount: orderedOverlapIDs.count,
                    hasOwnershipDrift: session.hasBranchOwnershipDrift,
                    ownershipStatusText: session.ownershipStatusText,
                    runtimeActivityKind: session.runtimeTelemetry.activityKind
                )
            ),
            sharedWorktreeSessionIDs: orderedSharedWorktreeIDs,
            sharedWorktreeSessionTitles: orderedSharedWorktreeIDs.map(titleLookup),
            sharedWorktreeChangedFiles: orderedSharedWorktreeFiles,
            sharedBranchSessionIDs: orderedSharedBranchIDs,
            sharedBranchSessionTitles: orderedSharedBranchIDs.map(titleLookup),
            overlappingSessionIDs: orderedOverlapIDs,
            overlappingSessionTitles: orderedOverlapIDs.map(titleLookup),
            overlappingFiles: orderedOverlapFiles
        )
    }

    private func coordinationWithoutOwnershipConflict(for session: HolySession) -> HolySessionCoordination {
        .init(
            attention: attention(
                for: session.phase,
                hasBlockingConflict: false,
                hasSharedBranch: false,
                hasOwnershipDrift: session.hasBranchOwnershipDrift,
                runtimeActivityKind: session.runtimeTelemetry.activityKind
            ),
            summary: summary(
                for: session.phase,
                hasOwnershipDrift: session.hasBranchOwnershipDrift,
                ownershipStatusText: session.ownershipStatusText,
                runtimeActivityKind: session.runtimeTelemetry.activityKind
            ),
            sharedWorktreeSessionIDs: [],
            sharedWorktreeSessionTitles: [],
            sharedWorktreeChangedFiles: [],
            sharedBranchSessionIDs: [],
            sharedBranchSessionTitles: [],
            overlappingSessionIDs: [],
            overlappingSessionTitles: [],
            overlappingFiles: []
        )
    }

    private func attention(
        for phase: HolySessionPhase,
        hasBlockingConflict: Bool,
        hasSharedBranch: Bool,
        hasOwnershipDrift: Bool,
        runtimeActivityKind: HolySessionActivityKind
    ) -> HolySessionAttention {
        if phase == .failed { return .failure }
        if hasBlockingConflict { return .conflict }
        if phase == .waitingInput { return .needsInput }
        if runtimeActivityKind == .stalled || runtimeActivityKind == .looping { return .watch }
        if hasOwnershipDrift || hasSharedBranch || phase == .working { return .watch }
        if phase == .completed { return .done }
        return .none
    }

    private func summary(
        for phase: HolySessionPhase,
        hasOwnershipDrift: Bool,
        ownershipStatusText: String,
        runtimeActivityKind: HolySessionActivityKind
    ) -> String {
        summary(
            .init(
                phase: phase,
                sharedWorktreeCount: 0,
                sharedWorktreeChangedFileCount: 0,
                sharedBranchCount: 0,
                overlappingFileCount: 0,
                overlappingSessionCount: 0,
                hasOwnershipDrift: hasOwnershipDrift,
                ownershipStatusText: ownershipStatusText,
                runtimeActivityKind: runtimeActivityKind
            )
        )
    }

    private func summary(_ context: HolyCoordinationSummaryContext) -> String {
        if context.overlappingFileCount > 0 {
            return context.overlappingFileCount == 1
                ? "1 overlapping file across \(context.overlappingSessionCount) session"
                : "\(context.overlappingFileCount) overlapping files across \(context.overlappingSessionCount) sessions"
        }

        if context.sharedWorktreeCount > 0 {
            return HolyCoordinationPhrase.sharedWorktree(
                sessionCount: context.sharedWorktreeCount,
                changedFileCount: context.sharedWorktreeChangedFileCount
            )
        }

        if context.sharedBranchCount > 0 {
            return context.sharedBranchCount == 1
                ? "Shared branch ownership with 1 session"
                : "Shared branch ownership with \(context.sharedBranchCount) sessions"
        }

        if context.hasOwnershipDrift {
            return context.ownershipStatusText
        }

        if context.runtimeActivityKind == .looping {
            return "Session appears to be repeating the same work."
        }

        if context.runtimeActivityKind == .stalled {
            return "Session has not made visible progress recently."
        }

        if context.runtimeActivityKind == .swarming {
            return "Agent swarm is running."
        }

        switch context.phase {
        case .active:
            return "No active coordination issues."
        case .working:
            return "Session is actively working."
        case .waitingInput:
            return "Waiting for your input."
        case .completed:
            return "Completed and ready for review."
        case .failed:
            return "Session reported a failure."
        }
    }

    private func title(forSessionID id: UUID) -> String {
        sessions.first(where: { $0.id == id })?.title ?? id.uuidString
    }
}

private struct HolyDraftLaunchIntent {
    let worktreePath: String?
    let repositoryRoot: String?
    let branchName: String?

    static let empty = Self(
        worktreePath: nil,
        repositoryRoot: nil,
        branchName: nil
    )
}

private struct HolyDraftLaunchAssessment {
    let guardrail: HolyLaunchGuardrail
    let ownershipPreview: HolySessionOwnership?
}

struct HolyLocalTmuxSessionKey: Hashable {
    let tmuxSocketName: String?
    let tmuxSessionName: String

    init?(tmuxSocketName: String?, tmuxSessionName: String) {
        guard let tmuxSessionName = tmuxSessionName.nilIfBlank else { return nil }
        self.tmuxSocketName = tmuxSocketName?.nilIfBlank
        self.tmuxSessionName = tmuxSessionName
    }

    init?(launchSpec: HolySessionLaunchSpec) {
        guard launchSpec.transport.normalized.kind == .local,
              let tmux = launchSpec.tmux?.normalized,
              let tmuxSessionName = tmux.sessionName?.nilIfBlank else {
            return nil
        }

        self.tmuxSocketName = tmux.socketName?.nilIfBlank
        self.tmuxSessionName = tmuxSessionName
    }
}

struct HolyRemoteTmuxSessionKey: Hashable {
    let sshDestination: String
    let tmuxSocketName: String?
    let tmuxSessionName: String

    init?(sshDestination: String, tmuxSocketName: String?, tmuxSessionName: String) {
        guard let sshDestination = sshDestination.nilIfBlank,
              let tmuxSessionName = tmuxSessionName.nilIfBlank else { return nil }
        self.sshDestination = sshDestination
        self.tmuxSocketName = tmuxSocketName?.nilIfBlank
        self.tmuxSessionName = tmuxSessionName
    }

    init?(launchSpec: HolySessionLaunchSpec) {
        let transport = launchSpec.transport.normalized
        guard transport.kind == .ssh,
              let sshDestination = transport.sshDestination?.nilIfBlank,
              let tmux = launchSpec.tmux?.normalized,
              let tmuxSessionName = tmux.sessionName?.nilIfBlank else {
            return nil
        }

        self.sshDestination = sshDestination
        self.tmuxSocketName = tmux.socketName?.nilIfBlank
        self.tmuxSessionName = tmuxSessionName
    }
}

enum HolyTmuxSessionKey: Hashable {
    case local(HolyLocalTmuxSessionKey)
    case remote(HolyRemoteTmuxSessionKey)

    /// The key a roster record would carry for this discovered session:
    /// the same fields the launch spec built from the row would hold.
    init?(discovered session: HolyDiscoveredTmuxSession, sshDestination: String?) {
        if let sshDestination {
            guard let key = HolyRemoteTmuxSessionKey(
                sshDestination: sshDestination,
                tmuxSocketName: session.tmuxSocketName,
                tmuxSessionName: session.sessionName
            ) else { return nil }
            self = .remote(key)
        } else {
            guard let key = HolyLocalTmuxSessionKey(
                tmuxSocketName: session.tmuxSocketName,
                tmuxSessionName: session.sessionName
            ) else { return nil }
            self = .local(key)
        }
    }

    init?(launchSpec: HolySessionLaunchSpec) {
        if let remoteKey = HolyRemoteTmuxSessionKey(launchSpec: launchSpec) {
            self = .remote(remoteKey)
        } else if let localKey = HolyLocalTmuxSessionKey(launchSpec: launchSpec) {
            self = .local(localKey)
        } else {
            return nil
        }
    }
}

private struct HolyCoordinationSummaryContext {
    let phase: HolySessionPhase
    let sharedWorktreeCount: Int
    let sharedWorktreeChangedFileCount: Int
    let sharedBranchCount: Int
    let overlappingFileCount: Int
    let overlappingSessionCount: Int
    let hasOwnershipDrift: Bool
    let ownershipStatusText: String
    let runtimeActivityKind: HolySessionActivityKind
}

private extension String {
    var holyTerminatorTrimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

private extension HolyWorkspaceStore {
    static let remoteHostIgnoredConnectionTokens: Set<String> = [
        "lan",
        "local",
        "mac",
        "pro",
        "tail",
        "tailscale",
        "ts",
    ]
}

private struct HolyLocalMachineIdentity {
    static let localHostID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static let current = HolyLocalMachineIdentity()

    let displayName: String
    private let localKeys: Set<String>

    private init() {
        let processInfo = ProcessInfo.processInfo
        let candidateNames = [
            Self.scutilValue("ComputerName"),
            Self.scutilValue("LocalHostName"),
            Host.current().localizedName,
            processInfo.hostName,
            processInfo.environment["HOSTNAME"],
        ]
        .compactMap { $0?.nilIfBlank }

        displayName = candidateNames.first ?? "This Mac"
        localKeys = Set(candidateNames.compactMap { $0.holyMachineIdentityKey.nilIfBlank })
    }

    func shouldHideAsRemote(_ host: HolyRemoteHostRecord) -> Bool {
        let label = host.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let destination = host.sshDestination.trimmingCharacters(in: .whitespacesAndNewlines)
        let loweredLabel = label.lowercased()
        let loweredDestination = destination.lowercased()

        if loweredLabel == "localhost" || loweredDestination == "localhost" {
            return true
        }

        if ["127.0.0.1", "::1"].contains(loweredDestination) {
            return true
        }

        let isMobileTailnetHost = loweredDestination.contains("iphone") || loweredDestination.contains("ipad")
        if loweredDestination.contains(".tail"),
           isMobileTailnetHost {
            return true
        }

        let hostKeys = [
            label,
            destination,
            destination.components(separatedBy: ".").first ?? destination,
        ]
        .compactMap { $0.holyMachineIdentityKey.nilIfBlank }

        if hostKeys.contains(where: { localKeys.contains($0) }) {
            return true
        }

        return false
    }

    /// Runs inside the lazy initializer of `current`, usually on the main
    /// thread. `waitUntilExit()` spins the run loop while it waits, and a view
    /// laid out during that spin reads `current` again: a second entry into
    /// the same once-initializer, which traps. Reading the pipe to its end and
    /// waiting on the termination handler blocks without running anything.
    private static func scutilValue(_ key: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/scutil")
        process.arguments = ["--get", key]

        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        do {
            try process.run()
        } catch {
            return nil
        }

        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        exited.wait()
        guard process.terminationStatus == 0 else { return nil }

        return String(data: data, encoding: .utf8)?.nilIfBlank
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var nilIfAttentionBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var holyConnectionTokenSet: [String] {
        folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty && !$0.allSatisfy(\.isNumber) }
    }

    var holyMachineIdentityKey: String {
        holyConnectionTokenSet.joined()
    }
}

private extension HolySessionActivityKind {
    var isActiveWork: Bool {
        switch self {
        case .progress, .swarming, .reading, .editing, .command:
            return true
        case .idle, .approval, .planningQuestion, .stalled, .looping, .failure, .completion:
            return false
        }
    }
}

#if DEBUG
extension HolyWorkspaceStore {
    /// Lists remote hosts without saving them, so a fixture can show a remote
    /// connection that exists nowhere else.
    func setRemoteHostsForTesting(_ hosts: [HolyRemoteHostRecord]) {
        remoteHosts = hosts
    }

    func setLaunchProfilesForTesting(_ profiles: [HolyLaunchProfile], defaultProfileID: UUID? = nil) {
        launchProfiles = profiles
        defaultLaunchProfileID = defaultProfileID ?? profiles.first?.id
    }

    func setBulkAttachWarmViewerCapForTesting(_ cap: Int?) {
        bulkAttachWarmViewerCap = cap
    }

    /// Restores still in flight. Zero once every request has an outcome.
    var hostsRestoresInFlightForTesting: Int { hostsRestoreTasks.count }

    /// Marks a pending remote creation as already attempted, so a fixture can
    /// hold such a record without the store trying to create it on a host.
    func markRemoteCreationAttemptedForTesting(_ pendingID: UUID) {
        remoteCreationsAttempted.insert(pendingID)
    }

    /// Restore attempts begun since launch. A repeat that joined one in
    /// flight is not an attempt.
    var hostsRestoreAttemptsForTesting: Int { hostsRestoreAttemptsStarted }

    static func terminationCommandForTesting(
        launchSpec: HolySessionLaunchSpec
    ) -> (executablePath: String, arguments: [String])? {
        let transport = launchSpec.transport.normalized
        guard let tmux = launchSpec.tmux?.normalized,
              let socketName = tmux.socketName?.holyTerminatorTrimmed.nilIfEmpty,
              let sessionName = tmux.sessionName?.holyTerminatorTrimmed.nilIfEmpty,
              let identity = HolyTmuxLiveIdentity(
                transport: transport,
                socketName: socketName,
                sessionName: sessionName
              ) else {
            return nil
        }
        let command = HolyTmuxLifecycleCommand.killCommand(for: identity)
        return (command.executablePath, command.arguments)
    }

    static func discoveredTerminationCommandForTesting(
        transport: HolySessionTransportSpec,
        socketName: String?,
        sessionName: String
    ) -> (executablePath: String, arguments: [String])? {
        guard let identity = HolyTmuxLiveIdentity(
            transport: transport,
            socketName: socketName,
            sessionName: sessionName
        ) else { return nil }
        let command = HolyTmuxLifecycleCommand.killCommand(for: identity)
        return (command.executablePath, command.arguments)
    }

    static func scrubbedTerminationEnvironmentForTesting(
        _ environment: [String: String]
    ) -> [String: String] {
        HolyTmuxLifecycleService.scrubbedTmuxEnvironment(environment)
    }

    static func canReattachLaunchSpecForTesting(_ launchSpec: HolySessionLaunchSpec) -> Bool {
        canReattachLaunchSpec(launchSpec)
    }

    static func convergeHostKeyForTesting(destination: String, socketName: String?) -> String {
        convergeHostKey(destination: destination, socketName: socketName)
    }

    static func convergeMatchKeyForTesting(hostKey: String, sessionName: String) -> String {
        convergeMatchKey(hostKey: hostKey, sessionName: sessionName)
    }

    static func convergeRosterEntryForTesting(
        sessionID: UUID,
        destination: String,
        socketName: String?,
        sessionName: String,
        title: String? = nil,
        workingDirectory: String? = nil,
        runtime: HolySessionRuntime = .shell,
        localProcessExited: Bool
    ) -> HolyConvergeRosterEntry {
        convergeRosterEntry(
            sessionID: sessionID,
            destination: destination,
            socketName: socketName,
            sessionName: sessionName,
            couldBeHidden: HolyDiscoveredTmuxSession.rosterEntryCouldBeHiddenFromDiscovery(
                sessionName: sessionName,
                title: title,
                workingDirectory: workingDirectory,
                runtime: runtime
            ),
            localProcessExited: localProcessExited
        )
    }

    static func archiveDiscoveryCoveredForTesting(
        _ archivedSession: HolyArchivedSession,
        reachableHostKeys: Set<String>
    ) -> Bool {
        archiveDiscoveryCovered(archivedSession, reachableHostKeys: reachableHostKeys)
    }
}
#endif
