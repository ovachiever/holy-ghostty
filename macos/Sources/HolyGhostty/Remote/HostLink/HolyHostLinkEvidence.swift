import Foundation

/// A validated collection, never the presentation cache. A complete healthy
/// socket can answer independently while another socket remains unavailable.
struct HolyHostLinkEvidence: Sendable {
    enum Presence: Equatable {
        case present(HolyHostLinkSessionIdentity)
        case absent
        case unknown(String)
    }

    let route: String
    let snapshot: HolyHostLinkSnapshot
    let panes: [HolyHostLinkPane]
    let revision: UUID?
    let completeScopes: Set<String>
    private let identities: Set<HolyHostLinkSessionIdentity>
    private let identitiesByName: [String: [String: HolyHostLinkSessionIdentity]]

    init(route: String, observation: HolyHostLinkObservation) throws {
        guard observation.state == .ready, let snapshot = observation.snapshot else {
            throw HolyHostLinkFailure(code: "observation_not_current", stage: "reconcile")
        }
        let panes = try snapshot.rows.map(HolyHostLinkPane.init)
        var namesByIdentity: [HolyHostLinkSessionIdentity: String] = [:]
        var identitiesByName: [String: [String: HolyHostLinkSessionIdentity]] = [:]
        for pane in panes {
            guard snapshot.coverage[pane.identity.socket]?.serverEpoch == pane.identity.serverEpoch else {
                throw HolyHostLinkWireError.invalidSnapshot
            }
            let name = pane["session_name"]
            guard namesByIdentity[pane.identity].map({ $0 == name }) ?? true,
                  identitiesByName[pane.identity.socket]?[name].map({ $0 == pane.identity }) ?? true else {
                throw HolyHostLinkWireError.invalidSnapshot
            }
            namesByIdentity[pane.identity] = name
            identitiesByName[pane.identity.socket, default: [:]][name] = pane.identity
        }
        self.route = route
        self.snapshot = snapshot
        self.panes = panes
        self.revision = observation.revision
        self.completeScopes = Set(snapshot.coverage.filter { $0.value.isComplete }.keys)
        self.identities = Set(namesByIdentity.keys)
        self.identitiesByName = identitiesByName
    }

    var completePanes: [HolyHostLinkPane] { panes.filter { completeScopes.contains($0.identity.socket) } }

    /// A legacy missing socket needs complete coverage of both candidate
    /// namespaces before a resolver's unique match can establish identity.
    func presence(tmux: HolySessionTmuxSpec, resolvedIdentity: HolyHostLinkSessionIdentity? = nil) -> Presence {
        if let expected = tmux.observedIdentity {
            guard expected.socket == (tmux.socketName ?? "default") else { return .unknown("socket_identity_changed") }
            return presence(scope: expected.socket, name: tmux.sessionName, expected: expected)
        }
        if tmux.socketName == nil {
            for scope in ["default", HolySessionTmuxSpec.defaultSocketName] where !completeScopes.contains(scope) {
                return .unknown(snapshot.coverage[scope]?.reason ?? "socket_not_observed")
            }
        }
        if let resolvedIdentity {
            guard tmux.socketName == nil || tmux.socketName == resolvedIdentity.socket else {
                return .unknown("socket_identity_changed")
            }
            return presence(scope: resolvedIdentity.socket, name: tmux.sessionName, expected: resolvedIdentity)
        }
        return presence(scope: tmux.socketName ?? "default", name: tmux.sessionName, expected: nil)
    }

    func presence(scope: String, name: String?, expected: HolyHostLinkSessionIdentity?) -> Presence {
        guard let coverage = snapshot.coverage[scope], coverage.isComplete else {
            return .unknown(snapshot.coverage[scope]?.reason ?? "socket_not_observed")
        }
        if let expected {
            guard expected.socket == scope, coverage.serverEpoch == expected.serverEpoch else {
                return .unknown("server_identity_changed")
            }
            if identities.contains(expected) { return .present(expected) }
            if let name, identitiesByName[scope]?[name] != nil {
                return .unknown("session_name_reused")
            }
            return .absent
        }
        // Legacy names can establish a positive binding, never absence.
        guard let name, let identity = identitiesByName[scope]?[name] else { return .unknown("identity_not_bound") }
        return .present(identity)
    }

    /// New complete polls may supersede this snapshot without invalidating a
    /// stable decision. Loss/reconnect, epoch, rename, membership or attachment
    /// changes invalidate it. No stale cache or cross-generation reply can win.
    func remainsCurrent(in observation: HolyHostLinkObservation, scope: String) -> Bool {
        guard observation.state == .ready else { return false }
        if let revision, revision == observation.revision, observation.snapshot?.identity == snapshot.identity {
            return completeScopes.contains(scope)
        }
        guard let latest = try? Self(route: route, observation: observation) else { return false }
        return agrees(with: latest, scope: scope)
    }

    func agrees(with latest: HolyHostLinkEvidence, scope: String) -> Bool {
        guard latest.route == route, latest.snapshot.identity == snapshot.identity,
              completeScopes.contains(scope), latest.completeScopes.contains(scope),
              latest.snapshot.coverage[scope]?.serverEpoch == snapshot.coverage[scope]?.serverEpoch else { return false }
        func membership(_ rows: [HolyHostLinkPane]) -> [HolyHostLinkSessionIdentity: Set<[String]>] {
            Dictionary(grouping: rows.filter { $0.identity.socket == scope }, by: \.identity).mapValues {
                Set($0.map { pane in
                    ["session_name", "pane_id", "session_attached", "@holy_title", "@holy_runtime",
                     "@holy_objective", "@holy_working_directory", "pane_current_path", "@holy_command",
                     "@holy_task_title", "@holy_task_source"].map { pane[$0] }
                })
            }
        }
        return membership(panes) == membership(latest.panes)
    }
}
