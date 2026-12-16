import Foundation

/// The application supplies its host identity/configuration; the adapter owns
/// coverage, observation lifetime and enrichment. No app database or UI is
/// needed to execute this production boundary in a test.
struct HolyHostLinkHostRequest: Sendable, Equatable {
    let id: UUID
    let route: String
    var scopes: [String]
    let configurationRevision: Date
    var discoversSources = false
}

struct HolyHostLinkHostsInventory: Sendable {
    let observation: HolyHostLinkObservation
    let panes: [HolyHostLinkPane]
    let scopes: [String]
    var sourceIssues: [String: String] = [:]

    var completeScopes: Set<String> {
        Set(scopes.filter { observation.snapshot?.coverage[$0]?.isComplete == true })
    }

    var issues: [String: String] {
        Dictionary(uniqueKeysWithValues: scopes.compactMap { scope in
            guard let coverage = observation.snapshot?.coverage[scope] else { return (scope, "socket_not_observed") }
            return coverage.isComplete ? nil : (scope, coverage.reason ?? coverage.status)
        }).merging(sourceIssues) { _, source in source }
    }
}

actor HolyHostLinkHostsAdapter {
    typealias Progress = @Sendable (HolyHostLinkHostsInventory) async -> Void
    struct Inspection: Sendable {
        let identity: HolyHostLinkSessionIdentity
        let name: String
        let output: String
    }
    struct Discovery: Sendable {
        let inventory: HolyHostLinkHostsInventory
        let inspections: [Inspection]
        let completedScopes: Set<String>
        let issues: [String: String]
    }
    private struct Entry {
        let request: HolyHostLinkHostRequest
        let token = UUID()
        var cache = HolyHostLinkInventoryCache()
        var parsedRevision: UUID?
        var knownScopes = Set<String>()
    }
    let registry: HolyHostLinkRegistry
    private var entries: [UUID: Entry] = [:]
    private var refreshes: [UUID: (token: UUID, owner: String)] = [:]
    private var evidenceOwners: [String: String] = [:]

    init(registry: HolyHostLinkRegistry) { self.registry = registry }

    /// One refresh owns its observer only during census, and its demand through
    /// enrichment. Successful scopes remain useful when a sibling is absent.
    func discover(_ request: HolyHostLinkHostRequest, timeout: TimeInterval, knownSources: Set<String> = [],
                  onProgress: @escaping Progress) async throws -> Discovery {
        if let entry = entries[request.id], entry.request != request {
            await remove(hostID: request.id)
        }
        if entries[request.id] == nil { entries[request.id] = Entry(request: request) }
        guard let token = entries[request.id]?.token else { throw retired() }
        let owner = "hosts:" + request.id.uuidString + ":" + UUID().uuidString
        if let old = refreshes[request.id] { await registry.release(owner: old.owner) }
        refreshes[request.id] = (token, owner)
        do {
            var request = request
            var sourceIssues: [String: String] = [:]
            if request.discoversSources {
                // Hold the route across enumeration and inventory. All reads
                // use the existing owned link, including its initial handshake.
                let initial = try await registry.read(route: request.route, owner: owner, scopes: request.scopes,
                    budgetMilliseconds: Int(timeout * 1000), retryBlocked: true)
                let known = knownSources.union(entries[request.id]?.knownScopes ?? [])
                let encoded = String(data: try JSONEncoder().encode(known.sorted()), encoding: .utf8)!
                let reply = try await registry.perform(route: request.route,
                    operation: .init(kind: .sourcesDiscover, arguments: ["known": encoded], budgetMilliseconds: Int(timeout * 1000)))
                let sources = try JSONDecoder().decode(HolyTmuxSources.self, from: Data(try reply.require("sources").utf8))
                guard entries[request.id]?.token == token, refreshes[request.id]?.owner == owner else { throw retired() }
                request.scopes = Array(Set(sources.scopes)).sorted()
                sourceIssues = sources.issues
                entries[request.id]?.knownScopes.formUnion(sources.scopes)
                if request.scopes.isEmpty {
                    guard sourceIssues.isEmpty else {
                        throw HolyHostLinkFailure(code: "source_discovery_incomplete", stage: "inventory", evidence: Self.describe(sourceIssues))
                    }
                    let empty = HolyHostLinkHostsInventory(observation: initial, panes: [], scopes: [])
                    await onProgress(empty)
                    await finishRefresh(request.id, owner: owner)
                    return .init(inventory: empty, inspections: [], completedScopes: [], issues: [:])
                }
            }
            let resolvedRequest = request
            let enumerationIssues = sourceIssues
            let before = try await registry.read(route: request.route, owner: owner, scopes: request.scopes,
                budgetMilliseconds: Int(timeout * 1000), retryBlocked: true) { observation in
                    guard var inventory = await self.consume(observation, request: resolvedRequest, token: token, owner: owner) else { return }
                    inventory.sourceIssues = enumerationIssues
                    await onProgress(inventory)
                }
            await registry.stopObserving(owner: owner)
            guard let inventory = consume(before, request: request, token: token, owner: owner) else { throw retired() }
            let evidence = try HolyHostLinkEvidence(route: request.route, observation: before)
            let scopes = inventory.completeScopes
            guard !scopes.isEmpty else {
                throw HolyHostLinkFailure(code: "observation_incomplete", stage: "inventory", evidence: Self.describe(inventory.issues))
            }
            var inspections: [Inspection] = []
            var issues = inventory.issues.merging(sourceIssues) { _, source in source }
            var completed = Set<String>()
            for scope in scopes.sorted() {
                do {
                    var scopeRows: [Inspection] = []
                    let sessions = Dictionary(grouping: evidence.completePanes.filter { $0.identity.socket == scope }, by: \.identity)
                    guard let samplePane = sessions.values.first?.first else {
                        completed.insert(scope)
                        continue
                    }
                    let sortedIdentities = sessions.keys.sorted(by: { $0.sessionID < $1.sessionID })
                    do {
                        try Task.checkCancellation()
                        let batch = try await registry.perform(route: request.route,
                            operation: .init(kind: .sessionsInspect, arguments: [
                                "socket": scope,
                                "server_epoch": samplePane.identity.serverEpoch,
                                "uid": samplePane["socket_owner"],
                            ], budgetMilliseconds: Int(timeout * 1000)))
                        let rawSessions = Data((try batch.require("sessions")).utf8)
                        guard let outputs = try JSONSerialization.jsonObject(with: rawSessions) as? [String: String] else {
                            throw HolyHostLinkWireError.invalidSnapshot
                        }
                        for identity in sortedIdentities {
                            try Task.checkCancellation()
                            guard let pane = sessions[identity]?.first,
                                  let output = outputs[identity.sessionID] else {
                                throw HolyHostLinkWireError.invalidSnapshot
                            }
                            scopeRows.append(.init(identity: identity, name: pane["session_name"], output: output))
                        }
                    } catch let failure as HolyHostLinkFailure where failure.code == "invalid_request" {
                        for identity in sortedIdentities {
                            try Task.checkCancellation()
                            guard let pane = sessions[identity]?.first else { throw HolyHostLinkWireError.invalidSnapshot }
                            let result = try await registry.perform(route: request.route,
                                operation: .init(kind: .sessionInspect, arguments: [
                                    "socket": identity.socket, "server_epoch": identity.serverEpoch,
                                    "session_id": identity.sessionID, "created": identity.created, "uid": pane["socket_owner"],
                                ], budgetMilliseconds: Int(timeout * 1000)))
                            scopeRows.append(.init(identity: identity, name: pane["session_name"], output: try result.require("stdout")))
                        }
                    }
                    inspections += scopeRows
                    completed.insert(scope)
                } catch is CancellationError { throw CancellationError() } catch { issues[scope] = error.localizedDescription }
            }
            let after = try await registry.read(route: request.route, owner: owner, scopes: request.scopes,
                                                budgetMilliseconds: Int(timeout * 1000))
            let latest = try HolyHostLinkEvidence(route: request.route, observation: after)
            for scope in completed where !evidence.agrees(with: latest, scope: scope) {
                completed.remove(scope)
                issues[scope] = "identity_changed_during_inspection"
            }
            guard !completed.isEmpty else {
                throw HolyHostLinkFailure(code: "observation_incomplete", stage: "enrichment", evidence: Self.describe(issues))
            }
            guard let current = consume(after, request: request, token: token, owner: owner) else { throw retired() }
            let result = Discovery(inventory: current, inspections: inspections.filter { completed.contains($0.identity.socket) },
                                   completedScopes: completed, issues: issues)
            await finishRefresh(request.id, owner: owner)
            return result
        } catch {
            await finishRefresh(request.id, owner: owner)
            throw error
        }
    }

    func evidence(_ request: HolyHostLinkHostRequest, timeout: TimeInterval,
                  minimumInterval: TimeInterval = 0) async throws -> HolyHostLinkEvidence {
        let owner = try evidenceOwner(request)
        evidenceOwners[owner] = request.route
        let observation = try await registry.read(route: request.route, owner: owner, scopes: request.scopes,
            budgetMilliseconds: Int(timeout * 1000), minimumInterval: minimumInterval, retryBlocked: true)
        guard evidenceOwners[owner] == request.route else { throw retired() }
        return try .init(route: request.route, observation: observation)
    }

    func retainEvidence(for requests: [HolyHostLinkHostRequest]) async throws {
        let retained = try Set(requests.map(evidenceOwner))
        for owner in Array(evidenceOwners.keys) where !retained.contains(owner) {
            evidenceOwners[owner] = nil
            await registry.release(owner: owner)
        }
    }

    func remove(hostID: UUID, destination: String? = nil) async {
        let route = destination ?? entries[hostID]?.request.route
        entries[hostID] = nil
        if let refresh = refreshes.removeValue(forKey: hostID) { await registry.release(owner: refresh.owner) }
        for owner in Array(evidenceOwners.keys) where evidenceOwners[owner] == route {
            evidenceOwners[owner] = nil
            await registry.release(owner: owner)
        }
    }

    private func finishRefresh(_ hostID: UUID, owner: String) async {
        if refreshes[hostID]?.owner == owner { refreshes[hostID] = nil }
        await registry.release(owner: owner)
    }

    private func consume(_ observation: HolyHostLinkObservation, request: HolyHostLinkHostRequest,
                         token: UUID, owner: String) -> HolyHostLinkHostsInventory? {
        guard var entry = entries[request.id], entry.token == token, refreshes[request.id]?.owner == owner else { return nil }
        if let snapshot = observation.snapshot, observation.revision == nil || observation.revision != entry.parsedRevision {
            do { try entry.cache.apply(snapshot) } catch { return nil }
            entry.parsedRevision = observation.revision
        }
        entries[request.id] = entry
        return .init(observation: observation, panes: entry.cache.panes.filter { request.scopes.contains($0.identity.socket) }, scopes: request.scopes)
    }

    private func evidenceOwner(_ request: HolyHostLinkHostRequest) throws -> String {
        "sync:" + String(bytes: try JSONEncoder().encode([request.route] + request.scopes), encoding: .utf8)!
    }

    static func describe(_ issues: [String: String]) -> String {
        issues.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "; ")
    }

    private func retired() -> HolyHostLinkFailure { .init(code: "route_retired", stage: "route") }
}
