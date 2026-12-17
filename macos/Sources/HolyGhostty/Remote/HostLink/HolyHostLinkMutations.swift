import Foundation
import SQLite3

/// The production mutation adapter uses an explicit database and route owner.
/// The app supplies its existing database URL; tests supply an isolated one.
final class HolyHostLinkOperationsAdapter: Sendable {
    let databaseURL: URL
    let registry: HolyHostLinkRegistry
    let hosts: HolyHostLinkHostsAdapter
    private let recovery: HolyHostLinkMutationRecovery

    init(databaseURL: URL, registry: HolyHostLinkRegistry, hosts: HolyHostLinkHostsAdapter) {
        self.databaseURL = databaseURL
        self.registry = registry
        self.hosts = hosts
        recovery = .init(load: { try Self.load($0, at: databaseURL) }, save: { try Self.save($0, $1, at: databaseURL) })
    }

    func mutate(route: String, operation: HolyHostLinkOperation, key: String) async throws -> HolyHostLinkOperationResult {
        guard operation.isMutation else { throw HolyHostLinkFailure(code: "not_a_mutation", stage: "admission") }
        return try await recovery.perform(key: key, route: route, operation: operation) { [registry] intent, budget in
            var request = operation
            request.budgetMilliseconds = budget
            request.operationID = intent.id
            request.operationOrder = intent.order
            return try await registry.perform(route: route, operation: request)
        } reconcile: { [registry] intent, budget in
            var arguments = intent.arguments
            arguments["original_op"] = intent.kind.rawValue
            if intent.body != nil { arguments["original_operation_id"] = intent.id.uuidString }
            let result = try await registry.perform(route: intent.route, operation: .init(
                kind: .reconcile, arguments: arguments, budgetMilliseconds: budget, body: intent.body))
            return ["applied", "preserved_provider_label", "not_applied", "superseded"].contains(result.values["status"] ?? "") ? result : nil
        }
    }

    func target(route: String, tmux: HolySessionTmuxSpec,
                minimumInterval: TimeInterval = HolyHostLinkRegistry.observationReuseInterval) async throws -> [String: String] {
        guard HolyHostLinkLaunch.isValidDestination(route), let name = tmux.normalized.sessionName else {
            throw HolyHostLinkFailure(code: "missing_target", stage: "admission")
        }
        let scope = tmux.normalized.socketName ?? "default"
        let request = HolyHostLinkHostRequest(id: UUID(), route: route, scopes: [scope], configurationRevision: .now)
        let evidence = try await hosts.evidence(request, timeout: 20, minimumInterval: minimumInterval)
        let identity: HolyHostLinkSessionIdentity
        switch evidence.presence(scope: scope, name: name, expected: tmux.observedIdentity) {
        case let .present(present): identity = present
        case let .unknown(reason) where !["server_identity_changed", "socket_identity_changed", "session_name_reused"].contains(reason):
            throw HolyHostLinkFailure(code: "observation_incomplete", stage: "transport", evidence: reason)
        case .absent, .unknown:
            throw HolyHostLinkFailure(code: "identity_changed", stage: "precondition")
        }
        guard let pane = evidence.completePanes.first(where: { $0.identity == identity }) else {
            throw HolyHostLinkFailure(code: "observation_incomplete", stage: "transport", evidence: "pane_not_observed")
        }
        return ["socket": identity.socket, "server_epoch": identity.serverEpoch,
                "session_id": identity.sessionID, "created": identity.created, "uid": pane["socket_owner"]]
    }

    /// Retire only this viewer. A rejected durable intent may belong to an
    /// older incarnation; discard it and prove the caller's unchanged target
    /// again before issuing its detach. Missing evidence never permits repair.
    func detachViewer(route: String, tmux: HolySessionTmuxSpec, viewerID: UUID,
                      budgetMilliseconds: Int) async throws {
        let key = "host_link_viewer_" + viewerID.uuidString
        for attempt in 0..<2 {
            do {
                var arguments = try await target(route: route, tmux: tmux, minimumInterval: 0)
                arguments["viewer_id"] = viewerID.uuidString
                _ = try await mutate(route: route, operation: .init(kind: .viewerDetach,
                    arguments: arguments, budgetMilliseconds: budgetMilliseconds), key: key)
                return
            } catch let failure as HolyHostLinkFailure where failure.code == "identity_changed" {
                try deleteIntent(key: key)
                if attempt == 1 { throw failure }
            }
        }
    }

    func deleteIntent(key: String) throws {
        let database = try HolyDatabase.openDurableWriter(at: databaseURL)
        defer { database.close() }
        try database.execute("DELETE FROM app_state WHERE key = ?", bindings: [.text(key)])
    }

    /// Read the durable target first. Reconnecting an unchanged row must not
    /// rewrite every session and decode every saved git snapshot in the fleet.
    /// A save is still required for a missing/changed intent, and verified after.
    func ensurePersisted(sessionID: UUID, matches: (Data) throws -> Bool, persist: () throws -> Void) throws {
        if let data = try persistedLaunchSpec(sessionID: sessionID), try matches(data) { return }
        try persist()
        guard let data = try persistedLaunchSpec(sessionID: sessionID), try matches(data) else {
            throw HolyHostLinkFailure(code: "session_intent_not_persisted", stage: "admission")
        }
    }

    func persistedLaunchSpec(sessionID: UUID, includingArchived: Bool = false) throws -> Data? {
        let database = try HolyDatabase.open(at: databaseURL, readOnly: true)
        defer { database.close() }
        var result: Data?
        let activeFilter = includingArchived ? "" : " AND archived_at IS NULL"
        try database.query("SELECT launch_spec_json FROM sessions WHERE id = ? AND purge_pending_at IS NULL" + activeFilter,
                           bindings: [.text(sessionID.uuidString)]) { statement in
            guard let text = sqlite3_column_text(statement, 0) else { throw CocoaError(.coderValueNotFound) }
            result = Data(String(cString: text).utf8)
        }
        return result
    }

    static func key(route: String, kind: HolyHostLinkOperation.Kind, target: [String: String]) throws -> String {
        let coordinates = target.filter { ["socket", "server_epoch", "session_id", "created", "uid"].contains($0.key) }
        let data = try JSONSerialization.data(withJSONObject: ["route": route, "kind": kind.rawValue, "target": coordinates], options: [.sortedKeys])
        return "host_link_intent_" + HolyHostLinkLaunch.hash(data)
    }

    private static func load(_ key: String, at url: URL) throws -> HolyHostLinkMutationIntent? {
        let database = try HolyDatabase.open(at: url, readOnly: true)
        defer { database.close() }
        var result: HolyHostLinkMutationIntent?
        try database.query("SELECT value_json FROM app_state WHERE key = ?", bindings: [.text(key)]) { statement in
            guard let text = sqlite3_column_text(statement, 0) else { throw CocoaError(.coderValueNotFound) }
            result = try JSONDecoder().decode(HolyHostLinkMutationIntent.self, from: Data(String(cString: text).utf8))
        }
        return result
    }

    private static func save(_ key: String, _ intent: HolyHostLinkMutationIntent, at url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let value = String(data: try encoder.encode(intent), encoding: .utf8) else { throw CocoaError(.coderInvalidValue) }
        let database = try HolyDatabase.openDurableWriter(at: url)
        defer { database.close() }
        try database.execute("""
            INSERT INTO app_state(key, value_json, updated_at) VALUES (?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json, updated_at = excluded.updated_at
            """, bindings: [.text(key), .text(value), .text(ISO8601DateFormatter().string(from: .now))])
    }
}
