import Foundation

/// App model/database bindings. The adapter itself is executed in standalone
/// tests using the same SQLite persistence and registry dispatch.
extension HolyHostLinkOperationsAdapter {
    static let shared = HolyHostLinkOperationsAdapter(databaseURL: HolyDatabasePaths.databaseURL,
        registry: HolyHostLinkHostsAdapter.routes, hosts: HolyHostLinkHostsAdapter.shared)

    static func mutate(route: String, operation: HolyHostLinkOperation, key: String) async throws -> HolyHostLinkOperationResult {
        try await shared.mutate(route: route, operation: operation, key: key)
    }

    static func target(_ spec: HolySessionLaunchSpec) async throws -> (route: String, arguments: [String: String]) {
        guard let route = spec.transport.normalized.sshDestination, let tmux = spec.tmux?.normalized else {
            throw HolyHostLinkFailure(code: "missing_target", stage: "admission")
        }
        return (route, try await shared.target(route: route, tmux: tmux))
    }

    static func detachViewer(_ spec: HolySessionLaunchSpec, viewerID: UUID, budgetMilliseconds: Int) async throws {
        guard let route = spec.transport.normalized.sshDestination, let tmux = spec.tmux?.normalized else {
            throw HolyHostLinkFailure(code: "missing_target", stage: "admission")
        }
        try await shared.detachViewer(route: route, tmux: tmux, viewerID: viewerID, budgetMilliseconds: budgetMilliseconds)
    }

    static func create(_ record: HolySessionRecord, restoringArchive: Bool = false) async throws -> HolyHostLinkOperationResult {
        try requirePersisted(record, includingArchived: restoringArchive)
        let spec = record.launchSpec
        guard let tmux = spec.tmux, let pendingID = tmux.pendingCreateID,
              tmux.createIfMissing, tmux.observedIdentity == nil,
              let name = tmux.sessionName, let route = spec.transport.normalized.sshDestination else {
            throw HolyHostLinkFailure(code: "creation_not_authorized", stage: "admission")
        }
        let context = try await HolyHostLinkHostsAdapter.routes.perform(route: route,
            operation: .init(kind: .sessionCreateContext, arguments: [:], budgetMilliseconds: 30_000))
        let note = HolyTmuxSessionMetadataPayload(launchSpec: spec, includeTodayPin: false)
        var body: [String: Any] = [
            "runtime": spec.runtime.rawValue, "command": spec.command ?? "", "initial_input": spec.initialInput ?? "", "directory": spec.workingDirectory ?? "",
            "title": spec.resolvedTitle, "objective": spec.objective ?? "", "task_title": spec.task?.title ?? "",
            "task_source": spec.task?.sourceSummary ?? "", "transport_target": spec.transport.destinationDisplayName,
            "note": note?.encodedNote ?? "", "note_stamp": note?.noteUpdatedAtMilliseconds.map(String.init) ?? "",
            "journal_timeout_ms": String(HolyDatabaseSchema.busyTimeoutMilliseconds), "environment": spec.environment,
        ]
        if let attempt = spec.restoreAttempt { body["restore_attempt"] = attempt.id.uuidString }
        if let lead = note?.lead, let leadStamp = note?.leadUpdatedAtMilliseconds {
            body["lead"] = lead ? "1" : "0"
            body["lead_stamp"] = String(leadStamp)
        }
        if let parentLead = note?.parentLead, let parentLeadStamp = note?.parentLeadUpdatedAtMilliseconds {
            body["parent_lead"] = parentLead
            body["parent_lead_stamp"] = String(parentLeadStamp)
        }
        return try await mutate(route: route, operation: .init(kind: .sessionCreate,
            arguments: ["socket": tmux.socketName ?? "default", "name": name, "uid": context.require("uid"),
                        "host_boot_id": context.require("host_boot_id"), "creation_id": pendingID.uuidString,
                        "holy_session_id": record.id.uuidString], budgetMilliseconds: 30_000,
            body: JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])), key: "host_link_create_" + pendingID.uuidString)
    }

    static func ensurePersisted(_ record: HolySessionRecord, persist: () throws -> Void) throws {
        try shared.ensurePersisted(sessionID: record.id, matches: { data in
            guard let json = String(data: data, encoding: .utf8) else { return false }
            return try HolyPersistenceCoders.decodeJSON(HolySessionLaunchSpec.self, from: json) == record.launchSpec
        }, persist: persist)
    }

    static func requirePersisted(_ record: HolySessionRecord, includingArchived: Bool = false) throws {
        guard let data = try shared.persistedLaunchSpec(sessionID: record.id, includingArchived: includingArchived),
              let json = String(data: data, encoding: .utf8),
              try HolyPersistenceCoders.decodeJSON(HolySessionLaunchSpec.self, from: json) == record.launchSpec else {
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

}
