import Foundation

/// The canonical `manna locate <id> --json` contract (agent-do mn-67ea8d).
/// These are locations, not derived board states. Only a chosen holder is read.
struct HolyMannaBoardLinkResolution: Decodable, Sendable {
    let success: Bool
    let id: String
    let matches: [HolyMannaLocatedBoard]
    let unreadable: [HolyMannaUnreadableBoard]
    let absent: [String]
    let examined: Int

    var warning: String? {
        guard !unreadable.isEmpty else { return nil }
        return "Could not read: " + unreadable.map { "\($0.root): \($0.reason)" }.joined(separator: "; ")
    }
}

struct HolyMannaLocatedBoard: Decodable, Equatable, Identifiable, Sendable {
    let name: String
    let slug: String
    let root: String
    let type: String
    let status: String
    let title: String
    var id: String { root }
}

struct HolyMannaUnreadableBoard: Decodable, Sendable {
    let root: String
    let reason: String
}

struct HolyMannaBoardLinkResolver: Sendable {
    let client: HolyMannaBoardClient

    func resolve(_ id: String, from origin: HolyMannaBoardContext) async throws -> HolyMannaBoardLinkResolution {
        guard HolyMannaLink.isIdentifier(id) else {
            throw HolyMannaAskError.unavailable("Invalid Manna item id.")
        }
        try Task.checkCancellation()
        return try await client.locate(id, for: origin)
    }

    static func isAbsentBoard(_ error: Error) -> Bool {
        (error as? HolyMannaBoardClientError)?.isAbsentBoard == true
    }
}
