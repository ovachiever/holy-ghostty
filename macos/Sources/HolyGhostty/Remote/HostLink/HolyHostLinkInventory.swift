import Foundation

struct HolyHostLinkSessionIdentity: Codable, Equatable, Hashable, Sendable {
    let socket: String
    let serverEpoch: String
    let sessionID: String
    let created: String
}

struct HolyHostLinkPane: Sendable {
    let fields: [String: String]
    let identity: HolyHostLinkSessionIdentity

    init(_ data: Data) throws {
        let fields = try JSONDecoder().decode([String: String].self, from: data)
        func text(_ key: String) throws -> String {
            guard let value = fields[key], !value.isEmpty else { throw HolyHostLinkWireError.invalidSnapshot }
            return value
        }
        let socket = try text("socket_id")
        let epoch = try text("server_epoch")
        let session = try text("session_id")
        let created = try text("session_created")
        let pane = try text("pane_id")
        let window = try text("window_id")
        guard session.first == "$", pane.first == "%", window.first == "@",
              [String(session.dropFirst()), String(pane.dropFirst()), String(window.dropFirst()), created]
                .allSatisfy(HolyHostLinkIdentity.isCounter),
              epoch.count == 64, epoch.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              try text("socket_path").hasPrefix("/"), UInt32(try text("socket_owner")) != nil,
              Int(try text("session_attached")).map({ $0 >= 0 }) == true,
              Int(try text("session_windows")).map({ $0 > 0 }) == true else {
            throw HolyHostLinkWireError.invalidSnapshot
        }
        _ = try text("session_name")
        self.fields = fields
        identity = .init(socket: socket, serverEpoch: epoch, sessionID: session, created: created)
    }

    var isSelectedPane: Bool { fields["window_active"] == "1" && fields["pane_active"] == "1" }
    subscript(_ key: String) -> String { fields[key] ?? "" }
}

/// Presentation cache only. Partial scopes retain prior identities; authority
/// remains in the validated current snapshot, never in this merged row set.
struct HolyHostLinkInventoryCache: Sendable {
    private var byScope: [String: [String: HolyHostLinkPane]] = [:]
    var panes: [HolyHostLinkPane] { byScope.values.flatMap { Array($0.values) } }

    mutating func apply(_ snapshot: HolyHostLinkSnapshot) throws {
        let panes = try snapshot.rows.map(HolyHostLinkPane.init)
        var next = byScope
        for (scope, coverage) in snapshot.coverage where coverage.isComplete { next[scope] = [:] }
        for pane in panes {
            guard let coverage = snapshot.coverage[pane.identity.socket], coverage.serverEpoch == pane.identity.serverEpoch else {
                throw HolyHostLinkWireError.invalidSnapshot
            }
            let key = [pane.identity.serverEpoch, pane.identity.sessionID, pane.identity.created, pane["pane_id"]].joined(separator: ":")
            next[pane.identity.socket, default: [:]][key] = pane
        }
        byScope = next
    }
}
