import Foundation

/// Publishes full sidebar membership, independently of surface/PTY temperature.
/// One coalescing writer per host keeps Clear ahead of older queued snapshots.
@MainActor
final class HolyRosterMembershipPublisher {
    typealias Send = @Sendable (String, Data) async throws -> Void
    private let viewerID: UUID
    private let label: String
    private let send: Send
    private let defaults: UserDefaults
    private var revision: Int64 = 0
    private var pending: [String: Data] = [:]
    private var running: Set<String> = []
    private var knownRoutes: Set<String>
    private(set) var issues: [String: String] = [:]

    init(viewerID: UUID, label: String, defaults: UserDefaults, send: @escaping Send) {
        self.viewerID = viewerID
        self.label = label
        self.defaults = defaults
        self.send = send
        revision = (defaults.object(forKey: "HolyRosterMembershipRevision") as? NSNumber)?.int64Value ?? 0
        knownRoutes = Set(defaults.stringArray(forKey: "HolyRosterMembershipRoutes") ?? [])
    }

    static func production() -> HolyRosterMembershipPublisher {
        let defaults = UserDefaults.standard
        let key = "HolyRosterMembershipViewerID"
        let id = defaults.string(forKey: key).flatMap(UUID.init(uuidString:)) ?? UUID()
        defaults.set(id.uuidString, forKey: key)
        return .init(viewerID: id, label: Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
                     defaults: defaults) { route, body in
            if !route.isEmpty {
                _ = try await HolyHostLinkOperationsAdapter.mutate(route: route,
                    operation: .init(kind: .rosterReplace, arguments: [:], budgetMilliseconds: 10_000, body: body),
                    key: "host_roster_" + id.uuidString + "_" + HolyHostLinkLaunch.hash(Data(route.utf8)))
            } else {
                let program = try HolyHostLinkLaunch.bundledProgram("holy_host_roster")
                    + "\nimport sys\nprint(json.dumps(roster_replace(json.load(sys.stdin))))\n"
                let quoted = "'" + program.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
                let invocation = HolyMannaProcessInvocation(executablePath: "/bin/zsh",
                    arguments: ["-lc", "exec python3 -c " + quoted], currentDirectoryPath: nil,
                    environment: [:], stdin: body, displayCommand: "holy roster membership")
                let output = try await HolyMannaProcessRunner.run(invocation, 10)
                guard output.exitCode == 0 else { throw CocoaError(.fileWriteUnknown) }
            }
        }
    }

    func publish(_ sessions: [HolySession]) {
        var byRoute: [String: [[String: Any]]] = [:]
        for session in sessions {
            let spec = session.record.launchSpec
            guard let tmux = spec.tmux?.normalized, let name = tmux.sessionName else { continue }
            let route = spec.transport.normalized.sshDestination ?? ""
            byRoute[route, default: []].append([
                "session_uuid": session.id.uuidString, "tmux_socket": tmux.socketName ?? "default",
                "tmux_session_name": name, "runtime": spec.runtime.rawValue,
                "title": session.title, "note": session.note ?? "",
                "is_lead": session.isLeadSession, "today_pinned": spec.isFocused ?? false,
            ])
        }
        enqueue(byRoute)
    }

    /// Data-only boundary also used by isolated tests. Empty host snapshots are
    /// retained across reconnect and app restart until their replacement succeeds.
    func enqueue(_ byRoute: [String: [[String: Any]]]) {
        knownRoutes.formUnion(byRoute.keys)
        defaults.set(Array(knownRoutes).sorted(), forKey: "HolyRosterMembershipRoutes")
        revision = max(revision + 1, Int64(Date().timeIntervalSince1970 * 1_000_000))
        defaults.set(NSNumber(value: revision), forKey: "HolyRosterMembershipRevision")
        for route in knownRoutes {
            let document: [String: Any] = ["schema": "holy-roster-membership/1",
                "viewer_instance_id": viewerID.uuidString, "viewer_host_label": label,
                "revision": revision, "rows": byRoute[route] ?? []]
            do {
                pending[route] = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
                if running.insert(route).inserted {
                    Task { await drain(route) }
                }
            } catch { issues[route] = error.localizedDescription }
        }
    }

    private func drain(_ route: String) async {
        defer { running.remove(route) }
        while let body = pending.removeValue(forKey: route) {
            do {
                try await send(route, body)
                issues[route] = nil
                if pending[route] == nil,
                   let document = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                   let rows = document["rows"] as? [[String: Any]], rows.isEmpty {
                    knownRoutes.remove(route)
                    defaults.set(Array(knownRoutes).sorted(), forKey: "HolyRosterMembershipRoutes")
                }
            } catch {
                issues[route] = error.localizedDescription
                // Retain the newest intent. The ten-second tick retries with a
                // newer revision; old leases remain explicitly stale meanwhile.
                if pending[route] == nil { pending[route] = body }
                return
            }
        }
    }
}
