import AppKit
import Foundation
import GhosttyKit
import Testing
@testable import Ghostty

// Isolated fixtures for the Hosts suites.
//
// Nothing here reaches a tmux server, an SSH host, a live board or a user
// database. A fixture viewer runs `/bin/sleep` or `/usr/bin/false` in place of
// the tmux or Host Link command, the tmux server's answers are scripted, the
// background agent-state reader is given an inert provider, writes to tmux
// options are recorded and dropped, and remote-shaped fixtures use an SSH
// destination Host Link refuses before it builds a command.

/// One Ghostty core for every Hosts fixture. A surface frees itself on the
/// main queue after its owner is gone, so the core must outlive each fixture.
@MainActor
final class HolyHostsTestHost {
    static let shared = Result { try HolyHostsTestHost() }
    let config: TemporaryConfig
    let ghostty: Ghostty.App

    private init() throws {
        config = try TemporaryConfig("command = /bin/sleep 600\nshell-integration = none\nwindow-vsync = false\n")
        ghostty = Ghostty.App(configPath: config.temporaryFile.path)
        _ = try #require(ghostty.app)
    }
}

/// The rows a fixture connection reports, changeable between refreshes.
final class HolyHostsRowBox: @unchecked Sendable {
    private let lock = NSLock()
    private var held: [HolyDiscoveredTmuxSession] = []

    var rows: [HolyDiscoveredTmuxSession] {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }
}

/// Everything a fixture session tried to send to its tmux server.
final class HolyHostsDeliveryLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    func record(_ entry: String) {
        lock.lock()
        entries.append(entry)
        lock.unlock()
    }

    var recorded: [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}

/// What each fixture viewer runs in place of tmux or SSH: a viewer that stays
/// connected sleeps, and one that fails to attach exits at once.
@MainActor
final class HolyHostsViewerScript {
    enum Behavior {
        case stays
        case exits
    }

    struct Launch {
        let sessionName: String?
        let viewerID: UUID
        let behavior: Behavior
        /// Whether the viewer's command was allowed to create its session.
        let mayCreateSession: Bool?
        let initialInput: String?
    }

    private(set) var launches: [Launch] = []
    var behaviorBySessionName: [String: Behavior] = [:]
    let deliveries = HolyHostsDeliveryLog()
    /// Owned by this fixture: no test shares the app's pane launch queue.
    let panePool = HolySSHPanePool(
        directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-hosts-fixture-" + UUID().uuidString.prefix(8).lowercased()),
        observe: { _, _, _ in ["status": "prepared"] }
    )

    func launches(of sessionName: String) -> [Launch] {
        launches.filter { $0.sessionName == sessionName }
    }

    var environment: HolySessionEnvironment {
        let deliveries = deliveries
        return HolySessionEnvironment(
            panePool: panePool,
            surfaceConfiguration: { [self] launchSpec, viewerID, _ in
                let name = launchSpec.tmux?.sessionName
                let behavior = name.flatMap { behaviorBySessionName[$0] } ?? .stays
                launches.append(.init(
                    sessionName: name, viewerID: viewerID, behavior: behavior,
                    mayCreateSession: launchSpec.tmux?.createIfMissing,
                    initialInput: launchSpec.initialInput
                ))
                var config = Ghostty.SurfaceConfiguration()
                config.command = behavior == .stays ? "/bin/sleep 600" : "/usr/bin/false"
                config.waitAfterCommand = false
                return config
            },
            deliverModelLabel: { _ in
                deliveries.record("model-label")
                return true
            },
            deliverSessionMetadata: { _ in
                deliveries.record("session-metadata")
                return true
            },
            // No alert history and no permission request: a fixture
            // supervisor opens no database and asks macOS for nothing.
            alertHistory: nil,
            requestsNotificationAuthorization: false
        )
    }
}

/// Holds an answer until a test lets it through.
final class HolyHostsGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if isOpen {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let waiting = waiters
        waiters = []
        lock.unlock()
        waiting.forEach { $0.resume() }
    }
}

/// The tmux server, as a fixture scripts it. It answers the questions a
/// restore asks and counts how often each was asked.
final class HolyHostsServerScript: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: [HolyHostsTargetObservation]] = [:]
    private var observeCounts: [String: Int] = [:]
    private var gates: [String: (gate: HolyHostsGate, fromAnswer: Int)] = [:]
    private var viewerStatuses: [String: [String]] = [:]
    private var viewerStatusCounts: [String: Int] = [:]
    private var askedViewers: [UUID] = []
    private var remoteReconnects: [UUID] = []
    private var beforeViewerAnswer: (@MainActor @Sendable () async -> Void)?
    private var viewerGates: [String: HolyHostsGate] = [:]
    private var batchReads = 0

    var batchReadCount: Int { lock.withLock { batchReads } }

    func holdViewer(_ identity: HolyHostLinkSessionIdentity) -> HolyHostsGate {
        let gate = HolyHostsGate()
        lock.withLock { viewerGates[identity.sessionID] = gate }
        return gate
    }

    /// The answers for one row, in order, counted from this call. The last
    /// one repeats.
    func script(_ rowID: String, _ sequence: HolyHostsTargetObservation...) {
        lock.lock()
        answers[rowID] = sequence
        observeCounts[rowID] = 0
        lock.unlock()
    }

    /// Answers for this row, from the given one on, wait until the returned
    /// gate opens. Answer 0 is the check before a restore acts; later answers
    /// are the looks at a viewer that is already running.
    @discardableResult
    func hold(_ rowID: String, fromAnswer index: Int = 0) -> HolyHostsGate {
        let gate = HolyHostsGate()
        lock.lock()
        gates[rowID] = (gate, index)
        lock.unlock()
        return gate
    }

    /// Host Link's answers about a viewer on one route, in order, counted
    /// from this call. The last one repeats.
    func scriptViewer(route: String, _ statuses: String...) {
        lock.lock()
        viewerStatuses[route] = statuses
        viewerStatusCounts[route] = 0
        lock.unlock()
    }

    /// Runs on the main actor before each answer about a viewer, so a test
    /// can change the roster while the host is being asked.
    func whileAnsweringViewer(_ action: (@MainActor @Sendable () async -> Void)?) {
        lock.withLock { beforeViewerAnswer = action }
    }

    /// Every viewer Host Link was asked about, in order.
    var viewerQuestions: [UUID] {
        lock.lock()
        defer { lock.unlock() }
        return askedViewers
    }

    func observeCount(_ rowID: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return observeCounts[rowID] ?? 0
    }

    var remoteReconnectRequests: [UUID] {
        lock.lock()
        defer { lock.unlock() }
        return remoteReconnects
    }

    func recordRemoteReconnect(_ sessionID: UUID) {
        lock.lock()
        remoteReconnects.append(sessionID)
        lock.unlock()
    }

    private func observe(_ target: HolyHostsRestoreTarget) async -> HolyHostsTargetObservation {
        let (held, asked) = lock.withLock { (gates[target.rowID], observeCounts[target.rowID] ?? 0) }
        if let held, asked >= held.fromAnswer { await held.gate.wait() }

        return lock.withLock {
            let index = observeCounts[target.rowID] ?? 0
            observeCounts[target.rowID] = index + 1
            guard let sequence = answers[target.rowID], !sequence.isEmpty else {
                return .unavailable("The fixture scripted no answer for this session.")
            }
            return sequence[min(index, sequence.count - 1)]
        }
    }

    /// Scripted in place of a status: the host could not be asked.
    static let unanswered = "unanswered"

    private func viewerStatus(route: String, viewer: UUID) throws -> String {
        let status: String = lock.withLock {
            askedViewers.append(viewer)
            let index = viewerStatusCounts[route] ?? 0
            viewerStatusCounts[route] = index + 1
            guard let sequence = viewerStatuses[route], !sequence.isEmpty else { return "prepared" }
            return sequence[min(index, sequence.count - 1)]
        }
        if status == Self.unanswered {
            throw HolyHostLinkFailure(code: "deadline_before_start", stage: "fixture")
        }
        return status
    }

    func dependencies(
        budget: Duration = .seconds(10),
        pollInterval: Duration = .milliseconds(25),
        reconnectRemoteSession: (@MainActor (UUID) async -> Bool)? = nil
    ) -> HolyHostsRestoreDependencies {
        HolyHostsRestoreDependencies(
            observeTarget: { [self] in await observe($0) },
            observeTargets: { [self] targets, _ in
                lock.withLock { batchReads += 1 }
                var observations: [String: HolyHostsTargetObservation] = [:]
                for target in targets { observations[target.rowID] = await observe(target) }
                return observations
            },
            remoteViewerStatus: { [self] route, identity, viewer in
                if let gate = lock.withLock({ viewerGates[identity.sessionID] }) { await gate.wait() }
                if let action = lock.withLock({ beforeViewerAnswer }) { await action() }
                return try viewerStatus(route: route, viewer: viewer)
            },
            // Never nil: with no stand-in the store would run its own remote
            // repair, which talks to Host Link. A fixture that scripts no
            // reconnection declines it.
            reconnectRemoteSession: reconnectRemoteSession ?? { _ in false },
            confirmationBudget: budget,
            confirmationPollInterval: pollInterval,
            sleep: { try? await Task.sleep(for: $0) }
        )
    }
}

private struct HolyHostsFixtureRestoreResolver: HolyRestoreBatchResolving {
    func resolveBatch(_ requests: [HolyRestoreResolveBatchRequest]) async -> HolyRestoreBatchResolveOutcome {
        .resolved(requests.map {
            .init(cwd: $0.cwd, harness: $0.harness, runtime: $0.harness, candidates: [], error: nil)
        })
    }
}

private struct HolyHostsFixtureRestoreTmux: HolyRestoreTmuxControlling {
    func liveness(for identity: HolyTmuxLiveIdentity) async -> HolyTmuxLiveness { .absent }
    func createDetached(for launchSpec: HolySessionLaunchSpec) async -> String? {
        "fixture restore tmux never creates real sessions"
    }
    func serverGlobalPath(socketName: String?) async -> String? { "/usr/bin:/bin" }
}

private struct HolyHostsFixtureRestoreEnvironment: HolyRestoreEnvironmentProbing {
    func directoryExists(_ path: String) -> Bool { true }
    func discoverExecutable(_ name: String, tmuxServerPath: String?) async -> HolyRestoreExecutableDiscovery {
        .tmuxServerPath("/usr/bin/\(name)")
    }
}

/// A store whose every outside dependency is owned by the fixture.
@MainActor
final class HolyHostsStoreFixture {
    /// The host id local discovery rows carry.
    static let localHostID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    let host: HolyHostsTestHost
    let viewers = HolyHostsViewerScript()
    let server = HolyHostsServerScript()
    /// What the store asked to save. A fixture store has no database: each
    /// save lands here, by name, and goes no further.
    let saves = HolyHostsDeliveryLog()
    let store: HolyWorkspaceStore
    let directory: URL
    let keepAwakeDefaults: UserDefaults
    private let keepAwakeDefaultsSuiteName: String
    /// Unique to this fixture. No tmux server answers on it, and nothing here
    /// would ask one.
    let socket = "holy-fixture-" + UUID().uuidString.prefix(8).lowercased()
    var savedSnapshots: Int { saves.recorded.filter { $0 == "workspace" }.count }

    init(
        budget: Duration = .seconds(10),
        pollInterval: Duration = .milliseconds(25),
        localDiscovery: HolyWorkspaceStore.LocalDiscovery? = nil,
        remoteDiscovery: HolyWorkspaceStore.RemoteDiscovery? = nil,
        reconnectRemoteSession: (@MainActor (UUID) async -> Bool)? = nil,
        saveWorkspace: HolySessionSupervisor.SaveWorkspace? = nil,
        scheduleWorkspaceSave: HolySessionSupervisor.SaveWorkspace? = nil
    ) throws {
        host = try HolyHostsTestHost.shared.get()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-hosts-fixture-" + UUID().uuidString.lowercased())
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suiteName = "org.holyghostty.fixture." + UUID().uuidString.lowercased()
        keepAwakeDefaultsSuiteName = suiteName
        keepAwakeDefaults = UserDefaults(suiteName: suiteName) ?? .standard

        let supervisor = HolySessionSupervisor(
            ghostty: host.ghostty,
            seedDefaultSession: false,
            saveWorkspace: { [saves] snapshot, sessions, attention, events in
                saves.record("workspace")
                saveWorkspace?(snapshot, sessions, attention, events)
            },
            scheduleWorkspaceSave: scheduleWorkspaceSave,
            sessionEnvironment: viewers.environment
        )
        store = HolyWorkspaceStore(
            sessionSupervisor: supervisor,
            tmuxSessionKiller: { _ in .success(.alreadyAbsent) },
            restoreStateDirectory: directory,
            localDiscovery: localDiscovery ?? { _, _ in [] },
            // An unscripted remote read fails here. It never reaches Host Link.
            remoteDiscovery: remoteDiscovery ?? { host, _ in
                throw HolyHostLinkFailure(code: "fixture_has_no_remote", stage: "fixture", evidence: host.displayTitle)
            },
            agentStateMonitor: HolyTmuxAgentStateMonitor(snapshotProvider: { endpoint in
                .init(endpoint: endpoint, observedAt: .now, observations: [:], failure: nil)
            }),
            hostsRestore: server.dependencies(
                budget: budget, pollInterval: pollInterval, reconnectRemoteSession: reconnectRemoteSession
            ),
            restoreBatchResolver: HolyHostsFixtureRestoreResolver(),
            restoreTmuxController: HolyHostsFixtureRestoreTmux(),
            restoreEnvironmentProbe: HolyHostsFixtureRestoreEnvironment(),
            keepAwakeDefaults: keepAwakeDefaults,
            hostsSourceDefaults: keepAwakeDefaults,
            repositories: .init(
                saveRemoteHosts: { [saves] _ in saves.record("remote-hosts") },
                saveLaunchProfiles: { [saves] _ in saves.record("launch-profiles") },
                saveTasks: { [saves] _ in saves.record("tasks") }
            )
        )
    }

    func close() {
        store.applySessionStoreStateForTesting(.init(
            sessions: [], savedTemplates: [], archivedSessions: [],
            selectedSessionID: nil, selectedArchivedSessionID: nil
        ))
        keepAwakeDefaults.removePersistentDomain(forName: keepAwakeDefaultsSuiteName)
        try? FileManager.default.removeItem(at: directory)
    }

    /// A row as local discovery would report it.
    func local(
        _ name: String,
        runtime: String? = "claude",
        title: String? = nil,
        objective: String? = nil,
        command: String? = nil,
        attached: Int = 0,
        complete: Bool = true
    ) -> HolyDiscoveredTmuxSession {
        var session = HolyDiscoveredTmuxSession(
            hostID: Self.localHostID, hostLabel: "This Mac", hostDestination: "localhost",
            tmuxSocketName: socket, sessionName: name, title: title, runtimeRawValue: runtime,
            objective: objective, workingDirectory: directory.path, bootstrapCommand: command,
            taskTitle: nil, taskSource: nil, gitSummary: nil,
            attachedClientCount: attached, windowCount: 1, discoveredAt: .now
        )
        session.isMetadataComplete = complete
        return session
    }

    /// A remote connection that exists only here. The destination carries a
    /// space, which Host Link refuses before it builds any command.
    func remoteHost(_ label: String = "Fixture Studio") -> HolyRemoteHostRecord {
        HolyRemoteHostRecord(label: label, sshDestination: "fixture host " + UUID().uuidString.prefix(8).lowercased())
    }

    func identity(_ sessionID: String, created: String = "1700000000") -> HolyHostLinkSessionIdentity {
        .init(socket: socket, serverEpoch: String(repeating: "a", count: 64), sessionID: sessionID, created: created)
    }

    /// A row as Host Link would report it, bound to one incarnation.
    func remote(
        _ name: String,
        on host: HolyRemoteHostRecord,
        identity: HolyHostLinkSessionIdentity,
        runtime: String? = "codex",
        attached: Int = 0
    ) -> HolyDiscoveredTmuxSession {
        var session = HolyDiscoveredTmuxSession(
            hostID: host.id, hostLabel: host.displayTitle, hostDestination: host.sshDestination,
            tmuxSocketName: socket, sessionName: name, title: nil, runtimeRawValue: runtime,
            objective: nil, workingDirectory: nil, bootstrapCommand: nil,
            taskTitle: nil, taskSource: nil, gitSummary: nil,
            attachedClientCount: attached, windowCount: 1, discoveredAt: .now
        )
        session.liveIdentity = identity
        return session
    }

    func session(named name: String) -> HolySession? {
        store.sessions.first { $0.record.launchSpec.tmux?.sessionName == name }
    }
}

/// Polls a condition on the main actor until it holds or the wait runs out.
@MainActor
func holyHostsWait(
    for duration: Duration = .seconds(10),
    until condition: @MainActor () -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + duration
    while !condition() {
        guard clock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

/// The tmux socket files on this machine. A tmux server creates its socket
/// file when it starts and leaves it behind when it exits, so an unchanged
/// listing across a run is evidence that the run started no server.
func holyHostsTmuxSocketFiles() -> Set<String> {
    let root = ProcessInfo.processInfo.environment["TMUX_TMPDIR"] ?? "/private/tmp"
    let directory = root + "/tmux-\(getuid())"
    return Set((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [])
}

/// A fixture reference a closure can read once the fixture it is part of
/// exists.
@MainActor
final class HolyHostsStoreLater {
    var fixture: HolyHostsStoreFixture?
}
