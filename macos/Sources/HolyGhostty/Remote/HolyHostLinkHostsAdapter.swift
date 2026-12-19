import AppKit
import Foundation

extension HolyHostLinkHostRequest {
    init(_ host: HolyRemoteHostRecord, discoversSources: Bool = false) {
        let host = host.normalized()
        self.init(id: host.id, route: host.sshDestination,
                  scopes: host.tmuxSocketName.map { [$0] } ?? ["default", HolySessionTmuxSpec.defaultSocketName],
                  configurationRevision: host.updatedAt, discoversSources: discoversSources && host.tmuxSocketName == nil)
    }
}

private final class HolyHostLinkWakeObserver: @unchecked Sendable {
    let token: NSObjectProtocol
    init() {
        token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
        ) { _ in Task { await HolyHostLinkHostsAdapter.routes.invalidateAll() } }
    }
}

/// App model conversion and wake wiring. Coverage and refresh ownership live
/// in the same adapter's standalone-tested implementation.
extension HolyHostLinkHostsAdapter {
    static let routes = HolyHostLinkRegistry()
    static let shared = HolyHostLinkHostsAdapter(registry: routes)
    private static let wakeObserver = HolyHostLinkWakeObserver()

    private static func observeWake() { _ = wakeObserver }

    static func cleanupBlocks(on host: HolyRemoteHostRecord) async throws -> [HolyHostLinkCleanupBlock] {
        let result = try await routes.perform(route: host.normalized().sshDestination,
            operation: .init(kind: .cleanupStatus, arguments: [:], budgetMilliseconds: 10_000))
        return try HolyHostLinkCleanupBlock.decode(result)
    }

    static func unlockCleanup(_ block: HolyHostLinkCleanupBlock, on host: HolyRemoteHostRecord,
                              reason: String) async throws {
        let route = host.normalized().sshDestination
        let actor = NSUserName() + "@" + (Host.current().localizedName ?? "this Mac")
        let result = try await HolyHostLinkOperationsAdapter.mutate(route: route,
            operation: block.unlockOperation(actor: actor, reason: reason),
            key: "host_link_cleanup_" + HolyHostLinkLaunch.hash(Data((route + block.marker + block.digest).utf8)))
        guard result.values["status"] == "applied" else {
            throw HolyHostLinkFailure(code: "cleanup_unlock_unconfirmed", stage: "cleanup")
        }
    }

    func discover(host: HolyRemoteHostRecord, timeout: TimeInterval, discoversSources: Bool = false,
                  onProgress: @escaping HolyRemoteTmuxDiscoveryService.HostsProgress) async throws -> Discovery {
        Self.observeWake()
        return try await discover(HolyHostLinkHostRequest(host, discoversSources: discoversSources), timeout: timeout, knownSources: host.knownTmuxSources) { inventory in
            var progress = HolyHostsDiscoveryProgress(socketCount: inventory.scopes.count)
            progress.coreInventoryOnly = true
            progress.inspectedSocketCount = inventory.completeScopes.count
            progress.checkedSocketCount = inventory.observation.state == .ready ? inventory.scopes.count : 0
            progress.observedSocketNames = inventory.completeScopes
            progress.scopeIssues = inventory.issues
            progress.lastSuccessAt = inventory.observation.observedAt
            progress.isStale = inventory.observation.state != .ready
            progress.journalIssue = inventory.observation.journal?.issue
            switch inventory.observation.state {
            case let .backoff(error), let .blocked(error): progress.failure = error.localizedDescription
            case .connecting, .negotiating, .synchronizing: progress.linkStatus = "Refreshing remote inventory."
            case .stopped: progress.failure = "Control link stopped."
            case .ready: break
            }
            let sessions = Self.sessions(inventory.panes, host: host).map { session in
                var session = session
                session.isStale = progress.isStale || inventory.issues[session.tmuxSocketName ?? "default"] != nil
                return session
            }
            await onProgress(sessions, progress)
        }
    }

    func evidence(host: HolyRemoteHostRecord, timeout: TimeInterval,
                  minimumInterval: TimeInterval = 0) async throws -> HolyHostLinkEvidence {
        Self.observeWake()
        return try await evidence(HolyHostLinkHostRequest(host), timeout: timeout, minimumInterval: minimumInterval)
    }

    func retainEvidence(for hosts: [HolyRemoteHostRecord]) async throws {
        try await retainEvidence(for: hosts.map { HolyHostLinkHostRequest($0) })
    }

    private struct MonitorDecodeCacheKey: Hashable {
        let destination: String
        let scope: String
    }

    private struct MonitorDecodeCacheEntry {
        let connectionID: String
        let generation: String
        let serverEpoch: String?
        let rows: [Data]
        let panes: [HolyHostLinkPane]
    }

    private static let monitorDecodeCacheLock = NSLock()
    private static var monitorDecodeCache: [MonitorDecodeCacheKey: MonitorDecodeCacheEntry] = [:]

    static func monitor(endpoint: HolyTmuxAgentStateEndpoint, owner: String) async throws -> HolyTmuxAgentStateSnapshot {
        guard case let .remote(destination) = endpoint.location else {
            throw HolyTmuxAgentStateMonitorFailure(kind: .invalidEndpoint, context: endpoint.hostLabel)
        }
        observeWake()
        let scope = endpoint.socketName ?? "default"
        let observation = try await routes.read(route: destination, owner: owner, scopes: [scope],
            budgetMilliseconds: Int(endpoint.commandTimeout * 1000),
            journalTimeoutMilliseconds: Int(HolyDatabaseSchema.busyTimeoutMilliseconds),
            minimumInterval: endpoint.pollInterval)
        guard observation.state == .ready, let snapshot = observation.snapshot,
              snapshot.coverage[scope]?.isComplete == true, let observedAt = observation.observedAt else {
            throw HolyTmuxAgentStateMonitorFailure(kind: .commandFailed,
                context: observation.snapshot.map(coverageFailure) ?? "Host Link is not synchronized")
        }
        let cacheKey = MonitorDecodeCacheKey(destination: destination, scope: scope)
        let serverEpoch = snapshot.coverage[scope]?.serverEpoch
        let panes: [HolyHostLinkPane]
        if let cached = monitorDecodeCacheLock.withLock({ monitorDecodeCache[cacheKey] }),
           cached.connectionID == snapshot.identity.connectionID,
           cached.generation == snapshot.identity.generation,
           cached.serverEpoch == serverEpoch,
           cached.rows == snapshot.rows {
            panes = cached.panes
        } else {
            let decoded = try snapshot.rows.map(HolyHostLinkPane.init).filter { $0.identity.socket == scope }
            monitorDecodeCacheLock.withLock {
                monitorDecodeCache[cacheKey] = .init(
                    connectionID: snapshot.identity.connectionID,
                    generation: snapshot.identity.generation,
                    serverEpoch: serverEpoch,
                    rows: snapshot.rows,
                    panes: decoded
                )
            }
            panes = decoded
        }
        return .init(endpoint: endpoint, observedAt: observedAt,
                     observations: try HolyAgentStateParser.parse(panes: panes, endpoint: endpoint, observedAt: observedAt),
                     failure: nil, journal: observation.journal)
    }

    private static func coverageFailure(_ snapshot: HolyHostLinkSnapshot) -> String {
        snapshot.coverage.sorted { $0.key < $1.key }.compactMap { scope, coverage in
            coverage.isComplete ? nil : "\(scope): \(coverage.reason ?? coverage.status)"
        }.joined(separator: "; ")
    }

    static func sessions(_ panes: [HolyHostLinkPane], host: HolyRemoteHostRecord) -> [HolyDiscoveredTmuxSession] {
        return Dictionary(grouping: panes, by: \.identity).values.map { panes in
            // Stable fallback if a tmux session has no active window during a
            // concurrent change. No runtime inference becomes Holy provenance.
            let pane = panes.first(where: \.isSelectedPane) ?? panes[0]
            func optional(_ field: String) -> String? { pane[field].isEmpty ? nil : pane[field] }
            let foreground = pane["pane_current_command"]
            let runtime = optional("@holy_runtime")
                ?? (foreground == "holy-shoggoth" ? "shoggoth" : nil)
                ?? (foreground == "cursor-agent" ? "cursor" : nil)
                ?? (["claude", "codex", "opencode", "shoggoth", "droid", "amp"].contains(foreground) ? foreground : nil)
            var metadata = HolyTmuxSessionMetadataCodec.decodeSnapshot(
                encodedNote: pane["@holy_note_v1"], noteUpdatedAt: pane["@holy_note_updated_at_v1"],
                todayPin: pane["@holy_today_pin_v1"], todayPinUpdatedAt: pane["@holy_today_pin_updated_at_v1"],
                encodedTitle: pane["@holy_title_v1"], titleUpdatedAt: pane["@holy_title_updated_at_v1"],
                lead: pane["@holy_lead_v1"], leadUpdatedAt: pane["@holy_lead_updated_at_v1"],
                parentLead: pane["@holy_parent_lead_v1"], parentLeadUpdatedAt: pane["@holy_parent_lead_updated_at_v1"]
            )
            metadata.modelLabel = optional("@holy_model_label")
            metadata.modelSource = optional("@holy_model_source")
            var session = HolyDiscoveredTmuxSession(
                hostID: host.id, hostLabel: host.displayTitle, hostDestination: host.sshDestination,
                tmuxSocketName: pane.identity.socket == "default" && host.tmuxSocketName == nil ? nil : pane.identity.socket,
                sessionName: pane["session_name"], title: optional("@holy_title"), runtimeRawValue: runtime,
                objective: optional("@holy_objective"),
                // Where the session is now, by the rule the rich inspector
                // uses: the live pane path, and the creation register only
                // when tmux reports no path. The register rides separately.
                workingDirectory: optional("pane_current_path") ?? optional("@holy_working_directory"),
                bootstrapCommand: optional("@holy_command"), taskTitle: optional("@holy_task_title"),
                taskSource: optional("@holy_task_source"), gitSummary: nil, synchronizedMetadata: metadata,
                hasHolySessionOptions: pane.fields.contains { $0.key.hasPrefix("@holy_") && !$0.value.isEmpty },
                attachedClientCount: Int(pane["session_attached"]) ?? 0,
                windowCount: Int(pane["session_windows"]) ?? 0, discoveredAt: .now
            )
            session.liveIdentity = pane.identity
            session.isMetadataComplete = false
            session.launchWorkingDirectory = optional("@holy_working_directory")
            return session
        }
    }
}
