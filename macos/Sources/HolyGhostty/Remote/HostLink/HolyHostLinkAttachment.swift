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
        let observation = try await read(route: route, owner: "pane-pool:" + route, scopes: [identity.socket],
            budgetMilliseconds: 5_000, minimumInterval: Self.observationReuseInterval)
        let evidence = try HolyHostLinkEvidence(route: route, observation: observation)
        guard let pane = evidence.completePanes.first(where: { $0.identity == identity }) else {
            throw HolyHostLinkFailure(code: "attachment_identity_missing", stage: "attachment_preparation")
        }
        return try await perform(route: route, operation: .init(kind: .viewerInspect,
            arguments: ["socket": identity.socket, "server_epoch": identity.serverEpoch,
                "session_id": identity.sessionID, "created": identity.created,
                "uid": pane["socket_owner"], "viewer_id": viewer.uuidString], budgetMilliseconds: 5_000)).values
    }
}
