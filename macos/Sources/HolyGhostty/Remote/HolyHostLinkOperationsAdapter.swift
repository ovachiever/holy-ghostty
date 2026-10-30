import Foundation
import SQLite3

/// Remote mutation boundary. The existing app_state table stores the original
/// intent before dispatch. No new database, table, or migration is introduced.
enum HolyHostLinkOperationsAdapter {
    private static let recovery = HolyHostLinkMutationRecovery(load: load, save: save)

    static func mutate(route: String, operation: HolyHostLinkOperation, key: String) async throws -> HolyHostLinkOperationResult {
        guard operation.isMutation else { throw HolyHostLinkFailure(code: "not_a_mutation", stage: "admission") }
        return try await recovery.perform(key: key, route: route, operation: operation) { intent, budget in
            var request = operation
            request.budgetMilliseconds = budget
            request.operationID = intent.id
            request.operationOrder = intent.order
            return try await HolyHostLinkHostsAdapter.routes.perform(route: route, operation: request)
        } reconcile: { intent, budget in
            var arguments = intent.arguments
            arguments["original_op"] = intent.kind.rawValue
            if intent.body != nil { arguments["original_operation_id"] = intent.id.uuidString }
            let result = try await HolyHostLinkHostsAdapter.routes.perform(route: intent.route, operation: .init(
                kind: .reconcile, arguments: arguments, budgetMilliseconds: budget, body: intent.body))
            return ["applied", "preserved_provider_label", "not_applied", "superseded"].contains(result.values["status"] ?? "") ? result : nil
        }
    }

    static func target(_ spec: HolySessionLaunchSpec) async throws -> (route: String, arguments: [String: String]) {
        guard let route = spec.transport.normalized.sshDestination, HolyHostLinkLaunch.isValidDestination(route),
              let tmux = spec.tmux?.normalized, let name = tmux.sessionName else {
            throw HolyHostLinkFailure(code: "missing_target", stage: "admission")
        }
        let host = HolyRemoteHostRecord(label: spec.transport.hostLabel ?? route, sshDestination: route,
                                        tmuxSocketName: tmux.socketName)
        let evidence = try await HolyHostLinkHostsAdapter.shared.evidence(host: host, timeout: 10)
        let scope = tmux.socketName ?? "default"
        guard case let .present(identity) = evidence.presence(scope: scope, name: name, expected: tmux.observedIdentity),
              let pane = evidence.panes.first(where: { $0.identity == identity }) else {
            throw HolyHostLinkFailure(code: "identity_changed", stage: "precondition")
        }
        return (route, ["socket": identity.socket, "server_epoch": identity.serverEpoch,
                        "session_id": identity.sessionID, "created": identity.created, "uid": pane["socket_owner"]])
    }

    static func create(_ record: HolySessionRecord) async throws -> HolyHostLinkOperationResult {
        try requirePersisted(record)
        let spec = record.launchSpec
        guard let tmux = spec.tmux, let pendingID = tmux.pendingCreateID,
              tmux.createIfMissing, tmux.observedIdentity == nil,
              let name = tmux.sessionName, let route = spec.transport.normalized.sshDestination else {
            throw HolyHostLinkFailure(code: "creation_not_authorized", stage: "admission")
        }
        let context = try await HolyHostLinkHostsAdapter.routes.perform(route: route,
            operation: .init(kind: .sessionCreateContext, arguments: [:], budgetMilliseconds: 30_000))
        let note = HolyTmuxSessionMetadataPayload(launchSpec: spec, includeTodayPin: false)
        let body: [String: Any] = [
            "runtime": spec.runtime.rawValue, "command": spec.command ?? "", "initial_input": spec.initialInput ?? "", "directory": spec.workingDirectory ?? "",
            "title": spec.resolvedTitle, "objective": spec.objective ?? "", "task_title": spec.task?.title ?? "",
            "task_source": spec.task?.sourceSummary ?? "", "transport_target": spec.transport.destinationDisplayName,
            "note": note?.encodedNote ?? "", "note_stamp": note?.noteUpdatedAtMilliseconds.map(String.init) ?? "",
            "journal_timeout_ms": String(HolyDatabaseSchema.busyTimeoutMilliseconds), "environment": spec.environment,
        ]
        return try await mutate(route: route, operation: .init(kind: .sessionCreate,
            arguments: ["socket": tmux.socketName ?? "default", "name": name, "uid": context.require("uid"),
                        "host_boot_id": context.require("host_boot_id"), "creation_id": pendingID.uuidString,
                        "holy_session_id": record.id.uuidString], budgetMilliseconds: 30_000,
            body: JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])), key: "host_link_create_" + pendingID.uuidString)
    }

    /// Workspace saves historically report failures through logging. Remote
    /// create/attach must additionally prove that the intended row committed.
    static func requirePersisted(_ record: HolySessionRecord) throws {
        let database = try HolyDatabase.openAppDatabase(readOnly: true)
        defer { database.close() }
        var persisted: HolySessionLaunchSpec?
        try database.query("SELECT launch_spec_json FROM sessions WHERE id = ? AND archived_at IS NULL AND purge_pending_at IS NULL",
                           bindings: [.text(record.id.uuidString)]) { statement in
            guard let text = sqlite3_column_text(statement, 0) else { throw CocoaError(.coderValueNotFound) }
            persisted = try HolyPersistenceCoders.decodeJSON(HolySessionLaunchSpec.self, from: String(cString: text))
        }
        guard persisted == record.launchSpec else {
            throw HolyHostLinkFailure(code: "session_intent_not_persisted", stage: "admission")
        }
    }

    static func lifecycleTarget(_ identity: HolyTmuxLiveIdentity, timeout: TimeInterval) async throws -> (String, [String: String]) {
        guard let route = identity.transport.sshDestination, let expected = identity.observedIdentity,
              expected.socket == (identity.socketName ?? "default") else {
            throw HolyHostLinkFailure(code: "identity_not_bound", stage: "precondition")
        }
        let host = HolyRemoteHostRecord(label: identity.transport.hostLabel ?? route,
                                       sshDestination: route, tmuxSocketName: identity.socketName)
        let evidence = try await HolyHostLinkHostsAdapter.shared.evidence(host: host, timeout: timeout)
        switch evidence.presence(scope: expected.socket, name: identity.sessionName, expected: expected) {
        case .present, .absent: break
        case let .unknown(reason): throw HolyHostLinkFailure(code: reason, stage: "precondition")
        }
        guard let pane = evidence.completePanes.first(where: { $0.identity.serverEpoch == expected.serverEpoch }) else {
            throw HolyHostLinkFailure(code: "server_identity_unavailable", stage: "precondition")
        }
        return (route, ["socket": expected.socket, "server_epoch": expected.serverEpoch,
                        "session_id": expected.sessionID, "created": expected.created, "uid": pane["socket_owner"]])
    }

    static func key(route: String, kind: HolyHostLinkOperation.Kind, target: [String: String]) throws -> String {
        let coordinates = target.filter { ["socket", "server_epoch", "session_id", "created", "uid"].contains($0.key) }
        let data = try JSONSerialization.data(withJSONObject: ["route": route, "kind": kind.rawValue, "target": coordinates], options: [.sortedKeys])
        return "host_link_intent_" + HolyHostLinkLaunch.hash(data)
    }

    private static func load(_ key: String) throws -> HolyHostLinkMutationIntent? {
        let database = try HolyDatabase.openAppDatabase(readOnly: true)
        defer { database.close() }
        var result: HolyHostLinkMutationIntent?
        try database.query("SELECT value_json FROM app_state WHERE key = ?", bindings: [.text(key)]) { statement in
            guard let text = sqlite3_column_text(statement, 0) else { throw CocoaError(.coderValueNotFound) }
            result = try JSONDecoder().decode(HolyHostLinkMutationIntent.self, from: Data(String(cString: text).utf8))
        }
        return result
    }

    private static func save(_ key: String, _ intent: HolyHostLinkMutationIntent) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let value = String(data: try encoder.encode(intent), encoding: .utf8) else {
            throw CocoaError(.coderInvalidValue)
        }
        let database = try HolyDatabase.openDurableWriter(at: HolyDatabasePaths.databaseURL)
        defer { database.close() }
        try database.execute("""
            INSERT INTO app_state(key, value_json, updated_at) VALUES (?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json, updated_at = excluded.updated_at
            """, bindings: [.text(key), .text(value), .text(ISO8601DateFormatter().string(from: .now))])
    }
}
