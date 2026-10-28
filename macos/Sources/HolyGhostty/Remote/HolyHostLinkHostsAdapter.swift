import AppKit
import Foundation

/// Hosts presentation plus the shared route registry used by remote monitoring.
/// Removing one consumer releases only its demand; panes are independent.
actor HolyHostLinkHostsAdapter {
    static let shared = HolyHostLinkHostsAdapter()
    static let routes = HolyHostLinkRegistry()
    private struct Entry {
        let token: UUID
        let destination: String
        let configurationRevision: Date
        let scopes: [String]
        var cache = HolyHostLinkInventoryCache()
    }
    private var entries: [UUID: Entry] = [:]
    private var evidenceOwners: [String: String] = [:]
    private var wakeObserver: NSObjectProtocol?

    func refresh(
        host: HolyRemoteHostRecord,
        timeout: TimeInterval,
        onProgress: @escaping HolyRemoteTmuxDiscoveryService.HostsProgress
    ) async throws -> [HolyDiscoveredTmuxSession] {
        let entry = try await prepare(host: host)
        let scopes = entry.scopes
        let observation = try await Self.routes.read(route: host.sshDestination, owner: "hosts:" + host.id.uuidString,
            scopes: scopes, budgetMilliseconds: Int(timeout * 1000), retryBlocked: true) { observation in
                await self.publish(observation, host: host, token: entry.token, onProgress: onProgress)
            }
        await publish(observation, host: host, token: entry.token, onProgress: onProgress)
        guard let snapshot = observation.snapshot else { throw HolyHostLinkFailure(code: "snapshot_missing", stage: "inventory") }
        guard scopes.allSatisfy({ snapshot.coverage[$0]?.isComplete == true }) else {
            throw HolyHostLinkFailure(code: "observation_incomplete", stage: "inventory", evidence: Self.coverageFailure(snapshot))
        }
        guard let current = entries[host.id], current.token == entry.token else {
            throw HolyHostLinkFailure(code: "route_retired", stage: "route")
        }
        return Self.sessions(current.cache.panes.filter { current.scopes.contains($0.identity.socket) }, host: host)
    }

    private func prepare(host: HolyRemoteHostRecord) async throws -> Entry {
        observeWake()
        let scopes = host.tmuxSocketName.map { [$0] } ?? ["default", HolySessionTmuxSpec.defaultSocketName]
        if let entry = entries[host.id], entry.destination != host.sshDestination || entry.scopes != scopes
            || entry.configurationRevision != host.updatedAt {
            await remove(hostID: host.id)
        }
        if entries[host.id] == nil {
            entries[host.id] = .init(token: UUID(), destination: host.sshDestination,
                                     configurationRevision: host.updatedAt, scopes: scopes)
        }
        guard let entry = entries[host.id] else { throw HolyHostLinkFailure(code: "route_retired", stage: "route") }
        return entry
    }

    func evidence(host: HolyRemoteHostRecord, timeout: TimeInterval) async throws -> HolyHostLinkEvidence {
        let host = host.normalized()
        observeWake()
        let scopes = host.tmuxSocketName.map { [$0] } ?? ["default", HolySessionTmuxSpec.defaultSocketName]
        // Inferred hosts have ephemeral UUIDs. Demand belongs to the route and
        // scopes, so repeated sweeps cannot accumulate one owner per UUID.
        let owner = try evidenceOwner(host)
        evidenceOwners[owner] = host.sshDestination
        let observation = try await Self.routes.read(route: host.sshDestination, owner: owner,
            scopes: scopes, budgetMilliseconds: Int(timeout * 1000), retryBlocked: true)
        guard evidenceOwners[owner] == host.sshDestination else {
            throw HolyHostLinkFailure(code: "route_retired", stage: "reconcile")
        }
        return try .init(route: host.sshDestination, observation: observation)
    }

    func retainEvidence(for hosts: [HolyRemoteHostRecord]) async throws {
        let retained = try Set(hosts.map { try evidenceOwner($0.normalized()) })
        for owner in Array(evidenceOwners.keys) where !retained.contains(owner) {
            evidenceOwners[owner] = nil
            await Self.routes.release(owner: owner)
        }
    }

    private func evidenceOwner(_ host: HolyRemoteHostRecord) throws -> String {
        let scopes = host.tmuxSocketName.map { [$0] } ?? ["default", HolySessionTmuxSpec.defaultSocketName]
        return "sync:" + String(bytes: try JSONEncoder().encode([host.sshDestination] + scopes), encoding: .utf8)!
    }

    func remove(hostID: UUID, destination: String? = nil) async {
        let route = destination ?? entries[hostID]?.destination
        entries.removeValue(forKey: hostID)
        await Self.routes.release(owner: "hosts:" + hostID.uuidString)
        for owner in Array(evidenceOwners.keys) where evidenceOwners[owner] == route {
            evidenceOwners[owner] = nil
            await Self.routes.release(owner: owner)
        }
    }

    private func observeWake() {
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
            ) { _ in Task { await Self.shared.invalidateAll() } }
        }
    }

    private func invalidateAll() async { await Self.routes.invalidateAll() }

    static func monitor(endpoint: HolyTmuxAgentStateEndpoint, owner: String) async throws -> HolyTmuxAgentStateSnapshot {
        guard case let .remote(destination) = endpoint.location else {
            throw HolyTmuxAgentStateMonitorFailure(kind: .invalidEndpoint, context: endpoint.hostLabel)
        }
        await shared.observeWake()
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
        let panes = try snapshot.rows.map(HolyHostLinkPane.init).filter { $0.identity.socket == scope }
        return .init(endpoint: endpoint, observedAt: observedAt,
                     observations: try HolyAgentStateParser.parse(panes: panes, endpoint: endpoint, observedAt: observedAt),
                     failure: nil, journal: observation.journal)
    }

    private func publish(
        _ observation: HolyHostLinkObservation,
        host: HolyRemoteHostRecord,
        token: UUID,
        onProgress: HolyRemoteTmuxDiscoveryService.HostsProgress
    ) async {
        guard var entry = entries[host.id], entry.token == token else { return }
        var progress = HolyHostsDiscoveryProgress(socketCount: entry.scopes.count)
        progress.coreInventoryOnly = true
        progress.lastSuccessAt = observation.observedAt
        progress.isStale = observation.state != .ready
        progress.journalIssue = observation.journal?.issue
        switch observation.state {
        case let .backoff(error), let .blocked(error): progress.failure = error.localizedDescription
        case .connecting, .negotiating, .synchronizing: progress.linkStatus = "Refreshing remote inventory."
        case .stopped: progress.failure = "Control link stopped."
        case .ready: break
        }
        if let snapshot = observation.snapshot {
            do {
                try entry.cache.apply(snapshot)
                progress.inspectedSocketCount = entry.scopes.filter { snapshot.coverage[$0]?.isComplete == true }.count
                if !entry.scopes.allSatisfy({ snapshot.coverage[$0]?.isComplete == true }), progress.failure == nil {
                    progress.failure = Self.coverageFailure(snapshot)
                }
            } catch {
                progress.failure = "Invalid inventory identity: \(error.localizedDescription)"
                progress.isStale = true
            }
        }
        entries[host.id] = entry
        await onProgress(Self.sessions(entry.cache.panes.filter { entry.scopes.contains($0.identity.socket) }, host: host), progress)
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
                ?? (["claude", "codex", "opencode"].contains(foreground) ? foreground : nil)
            let metadata = HolyTmuxSessionMetadataCodec.decodeSnapshot(
                encodedNote: pane["@holy_note_v1"], noteUpdatedAt: pane["@holy_note_updated_at_v1"],
                todayPin: pane["@holy_today_pin_v1"], todayPinUpdatedAt: pane["@holy_today_pin_updated_at_v1"],
                encodedTitle: pane["@holy_title_v1"], titleUpdatedAt: pane["@holy_title_updated_at_v1"]
            )
            var session = HolyDiscoveredTmuxSession(
                hostID: host.id, hostLabel: host.displayTitle, hostDestination: host.sshDestination,
                tmuxSocketName: pane.identity.socket == "default" && host.tmuxSocketName == nil ? nil : pane.identity.socket,
                sessionName: pane["session_name"], title: optional("@holy_title"), runtimeRawValue: runtime,
                objective: optional("@holy_objective"),
                workingDirectory: optional("@holy_working_directory") ?? optional("pane_current_path"),
                bootstrapCommand: optional("@holy_command"), taskTitle: optional("@holy_task_title"),
                taskSource: optional("@holy_task_source"), gitSummary: nil, synchronizedMetadata: metadata,
                hasHolySessionOptions: pane.fields.contains { $0.key.hasPrefix("@holy_") && !$0.value.isEmpty },
                attachedClientCount: Int(pane["session_attached"]) ?? 0,
                windowCount: Int(pane["session_windows"]) ?? 0, discoveredAt: .now
            )
            session.liveIdentity = pane.identity
            session.isMetadataComplete = false
            return session
        }
    }
}
