import AppKit
import Foundation

/// One registered route is persistent demand. Removing or editing that route
/// retires only its control link. The legacy monitor, Sync and metadata paths
/// keep their existing authority until their own phases migrate them.
actor HolyHostLinkHostsAdapter {
    static let shared = HolyHostLinkHostsAdapter()
    private struct Entry {
        let token: UUID
        let destination: String
        let configurationRevision: Date
        let scopes: [String]
        let link: HolyHostLink
        var cache = HolyHostLinkInventoryCache()
    }
    private var entries: [UUID: Entry] = [:]
    private var retirements: [UUID: Task<Void, Never>] = [:]
    private var wakeObserver: NSObjectProtocol?

    func refresh(
        host: HolyRemoteHostRecord,
        timeout: TimeInterval,
        onProgress: @escaping HolyRemoteTmuxDiscoveryService.HostsProgress
    ) async throws -> [HolyDiscoveredTmuxSession] {
        if let retirement = retirements[host.id] { await retirement.value }
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
            ) { _ in Task { await Self.shared.invalidateAll() } }
        }
        let scopes = host.tmuxSocketName.map { [$0] } ?? ["default", HolySessionTmuxSpec.defaultSocketName]
        if let entry = entries[host.id], entry.destination != host.sshDestination || entry.scopes != scopes
            || entry.configurationRevision != host.updatedAt {
            await remove(hostID: host.id)
        }
        if entries[host.id] == nil {
            let launch = try HolyHostLinkLaunch.ssh(destination: host.sshDestination)
            entries[host.id] = .init(token: UUID(), destination: host.sshDestination, configurationRevision: host.updatedAt, scopes: scopes,
                                     link: HolyHostLink(launch: launch))
        }
        guard let entry = entries[host.id] else { throw HolyHostLinkFailure(code: "route_retired", stage: "route") }
        // Hosts refresh is explicit viewer demand, not the monitor's timer.
        // Blocked owners never retry themselves.
        if case .blocked = await entry.link.observation().state { await entry.link.invalidate() }
        let snapshot = try await entry.link.inventory(scopes: scopes, budgetMilliseconds: Int(timeout * 1000)) { observation in
            await self.publish(observation, host: host, token: entry.token, onProgress: onProgress)
        }
        // Completion of the wire transaction precedes consumption of its rows.
        await publish(await entry.link.observation(), host: host, token: entry.token, onProgress: onProgress)
        guard snapshot.coverage.values.allSatisfy(\.isComplete) else {
            throw HolyHostLinkFailure(code: "observation_incomplete", stage: "inventory", evidence: Self.coverageFailure(snapshot))
        }
        guard let current = entries[host.id], current.token == entry.token else {
            throw HolyHostLinkFailure(code: "route_retired", stage: "route")
        }
        return Self.sessions(current.cache.panes, host: host)
    }

    func remove(hostID: UUID) async {
        if let retirement = retirements[hostID] { await retirement.value; return }
        guard let entry = entries.removeValue(forKey: hostID) else { return }
        let retirement = Task { await entry.link.stop() }
        retirements[hostID] = retirement
        await retirement.value
        retirements[hostID] = nil
    }

    private func invalidateAll() async {
        for entry in entries.values { await entry.link.invalidate() }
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
        progress.isStale = !observation.isFresh
        switch observation.state {
        case let .backoff(error), let .blocked(error): progress.failure = error.localizedDescription
        case .connecting, .negotiating, .synchronizing: progress.linkStatus = "Refreshing remote inventory."
        case .stopped: progress.failure = "Control link stopped."
        case .ready: break
        }
        if let snapshot = observation.snapshot {
            do {
                try entry.cache.apply(snapshot)
                progress.inspectedSocketCount = snapshot.coverage.values.filter(\.isComplete).count
                if !snapshot.coverage.values.allSatisfy(\.isComplete), progress.failure == nil {
                    progress.failure = Self.coverageFailure(snapshot)
                }
            } catch {
                progress.failure = "Invalid inventory identity: \(error.localizedDescription)"
                progress.isStale = true
            }
        }
        entries[host.id] = entry
        await onProgress(Self.sessions(entry.cache.panes, host: host), progress)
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
            return session
        }
    }
}
