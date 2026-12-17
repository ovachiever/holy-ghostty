import Foundation

/// The foreground pane command has only an identity guard and attach. It cannot
/// create, bootstrap, install hooks or restore a journal on an automatic retry.
enum HolyHostLinkAttachment {
    static func command(identity: HolyHostLinkSessionIdentity, viewerID: UUID) throws -> String {
        let target = ["socket": identity.socket, "server_epoch": identity.serverEpoch,
                      "session_id": identity.sessionID, "created": identity.created, "viewer_id": viewerID.uuidString]
        let body = try JSONSerialization.data(withJSONObject: target, options: [.sortedKeys])
        guard let json = String(data: body, encoding: .utf8) else { throw HolyHostLinkWireError.invalidEnvelope }
        return ["python3", "-c", try HolyHostLinkLaunch.attachmentSource(), json]
            .map { "'" + $0.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }.joined(separator: " ")
    }
}

extension HolyHostLinkRegistry {
    /// Existing remote-monitor cadence; reuse only a completed observation
    /// younger than this interval. Target operations still validate on-host.
    static let observationReuseInterval: TimeInterval = 0.75
    /// A route-lifetime pane owner shares the existing control connection.
    /// Releasing demand after each probe would recreate per-question SSH churn.
    func inspectViewer(route: String, identity: HolyHostLinkSessionIdentity, viewer: UUID) async throws -> [String: String] {
        let result = try await withCheckedThrowingContinuation { continuation in
            viewerQueries[route, default: []].append(.init(identity: identity, viewer: viewer, continuation: continuation))
            if viewerReaders.insert(route).inserted {
                Task {
                    // Collect callers already runnable on this actor, without
                    // adding a timer to every attachment proof.
                    await Task.yield()
                    await drainViewerQueries(route: route)
                }
            }
        }
        try Task.checkCancellation()
        return result
    }

    private func drainViewerQueries(route: String) async {
        defer { viewerReaders.remove(route) }
        while let waiting = viewerQueries.removeValue(forKey: route), !waiting.isEmpty {
            // Chunk by encoded request size, not a fleet-size limit. Leave
            // room for the enclosing Host Link operation envelope and uid.
            var batch: [ViewerQuery] = []
            var bytes = 0
            for query in waiting {
                let size = (try? JSONSerialization.data(withJSONObject: viewerArguments(query, uid: "4294967295"))).map { $0.count * 2 + 1 } ?? 65_536
                if !batch.isEmpty && bytes + size > 60_000 {
                    await inspectViewerBatch(batch, route: route)
                    batch.removeAll(keepingCapacity: true)
                    bytes = 0
                }
                batch.append(query)
                bytes += size
            }
            if !batch.isEmpty { await inspectViewerBatch(batch, route: route) }
        }
    }

    private func viewerArguments(_ query: ViewerQuery, uid: String) -> [String: String] {
        ["key": query.key, "socket": query.identity.socket, "server_epoch": query.identity.serverEpoch,
         "session_id": query.identity.sessionID, "created": query.identity.created,
         "uid": uid, "viewer_id": query.viewer.uuidString]
    }

    private func inspectViewerBatch(_ batch: [ViewerQuery], route: String) async {
        do {
            let observation = try await read(route: route, owner: "pane-pool:" + route,
                scopes: Array(Set(batch.map { $0.identity.socket })).sorted(),
                budgetMilliseconds: 15_000, minimumInterval: Self.observationReuseInterval)
            let evidence = try HolyHostLinkEvidence(route: route, observation: observation)
            var queries: [[String: String]] = []
            var admitted: [ViewerQuery] = []
            for query in batch {
                guard let pane = evidence.completePanes.first(where: { $0.identity == query.identity }) else {
                    query.continuation.resume(throwing: HolyHostLinkFailure(code: "attachment_identity_missing", stage: "attachment_preparation"))
                    continue
                }
                queries.append(viewerArguments(query, uid: pane["socket_owner"]))
                admitted.append(query)
            }
            guard !admitted.isEmpty else { return }
            // Every admitted continuation is completed here exactly once.
            do {
                let data = try JSONSerialization.data(withJSONObject: queries, options: [.sortedKeys])
                guard let text = String(data: data, encoding: .utf8) else { throw HolyHostLinkWireError.invalidEnvelope }
                let result = try await perform(route: route, operation: .init(kind: .viewersInspect,
                    arguments: ["queries": text], budgetMilliseconds: 15_000))
                let body = Data(try result.require("viewers").utf8)
                guard let replies = try JSONSerialization.jsonObject(with: body) as? [String: [String: String]],
                      Set(replies.keys) == Set(admitted.map(\.key)) else {
                    throw HolyHostLinkWireError.invalidEnvelope
                }
                for query in admitted {
                    let values = replies[query.key]!
                    if let error = values["error"] {
                        query.continuation.resume(throwing: HolyHostLinkFailure(code: error, stage: values["stage"] ?? "viewer_inspect"))
                    } else {
                        query.continuation.resume(returning: values)
                    }
                }
            } catch {
                for query in admitted { query.continuation.resume(throwing: error) }
            }
        } catch {
            for query in batch { query.continuation.resume(throwing: error) }
        }
    }
}
