import Foundation

/// The foreground pane command has only an identity guard and attach. It cannot
/// create, bootstrap, install hooks or restore a journal on an automatic retry.
enum HolyHostLinkAttachment {
    static func command(identity: HolyHostLinkSessionIdentity, viewerID: UUID) throws -> String {
        let target = ["socket": identity.socket, "server_epoch": identity.serverEpoch,
                      "session_id": identity.sessionID, "created": identity.created, "viewer_id": viewerID.uuidString]
        let body = try JSONSerialization.data(withJSONObject: target, options: [.sortedKeys])
        guard let json = String(data: body, encoding: .utf8) else { throw HolyHostLinkWireError.invalidEnvelope }
        return ["python3", "-c", try HolyHostLinkLaunch.bundledProgram("holy_host_attach"), json]
            .map { "'" + $0.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }.joined(separator: " ")
    }
}
