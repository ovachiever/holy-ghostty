import Foundation

struct HolyArchiveRemoteHost: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let label: String
    let sshDestination: String
    let tmuxSocketName: String?

    init(_ host: HolyRemoteHostRecord) {
        let normalized = host.normalized()
        id = normalized.id
        label = normalized.displayTitle
        sshDestination = normalized.sshDestination
        tmuxSocketName = normalized.tmuxSocketName
    }

    init(id: UUID, label: String, sshDestination: String, tmuxSocketName: String? = nil) {
        self.id = id
        self.label = label
        self.sshDestination = sshDestination
        self.tmuxSocketName = tmuxSocketName
    }
}

struct HolyArchiveRemoteFilter: Codable, Equatable, Sendable {
    let harness: String?
    let project: String?
    let after: Double?
    let before: Double?
    let tags: [String]

    init(_ query: HolyArchiveSearchQuery) {
        harness = query.rawHarness ?? query.harness?.rawValue
        project = query.project?.holyArchiveNilIfBlank
        after = query.after?.timeIntervalSince1970
        before = query.before?.timeIntervalSince1970
        tags = query.tags
    }
}

struct HolyArchiveRemoteRequest: Codable, Equatable, Sendable {
    enum Operation: String, Codable, Hashable, Sendable {
        case parents
        case search
        case children
        case messages
        case annotations
    }

    let operation: Operation
    let filter: HolyArchiveRemoteFilter?
    let text: String?
    let ftsQuery: String?
    let semanticQueryVector: [Float]?
    let sessionID: String?
    let parentID: String?
    let limit: Int
    let offset: Int
    let ftsWeight: Double
    let semanticWeight: Double
    let minimumCosine: Double
    let minimumCombinedScore: Double
    let normalizationFloor: Double
    let supportedSchemaVersion: Int32
    let bundleIdentifiers: [String]

    static func parents(
        query: HolyArchiveSearchQuery,
        limit: Int,
        offset: Int = 0
    ) -> Self {
        base(
            operation: .parents,
            filter: .init(query),
            limit: limit,
            offset: offset
        )
    }

    static func search(
        query: HolyArchiveSearchQuery,
        semanticQueryVector: [Float]? = nil,
        limit: Int
    ) -> Self {
        base(
            operation: .search,
            filter: .init(query),
            text: query.text,
            ftsQuery: HolyArchiveRepository.ftsQuery(query.text),
            semanticQueryVector: semanticQueryVector,
            limit: limit
        )
    }

    static func children(parentID: String, limit: Int = 500) -> Self {
        base(operation: .children, parentID: parentID, limit: limit)
    }

    static func messages(sessionID: String, limit: Int = 250, offset: Int = 0) -> Self {
        base(
            operation: .messages,
            sessionID: sessionID,
            limit: limit,
            offset: offset
        )
    }

    static func annotations(sessionID: String, limit: Int = 500) -> Self {
        base(operation: .annotations, sessionID: sessionID, limit: limit)
    }

    private static func base(
        operation: Operation,
        filter: HolyArchiveRemoteFilter? = nil,
        text: String? = nil,
        ftsQuery: String? = nil,
        semanticQueryVector: [Float]? = nil,
        sessionID: String? = nil,
        parentID: String? = nil,
        limit: Int,
        offset: Int = 0
    ) -> Self {
        let currentBundle = Bundle.main.bundleIdentifier?.holyArchiveNilIfBlank
        let bundles = [currentBundle, "org.holyghostty.app", "com.mitchellh.ghostty"]
            .compactMap { $0 }
            .reduce(into: [String]()) { values, bundle in
                if !values.contains(bundle) { values.append(bundle) }
            }
        return .init(
            operation: operation,
            filter: filter,
            text: text,
            ftsQuery: ftsQuery,
            semanticQueryVector: semanticQueryVector,
            sessionID: sessionID,
            parentID: parentID,
            limit: min(max(1, limit), 500),
            offset: max(0, offset),
            ftsWeight: HolyArchiveHybridSearch.defaultFTSWeight,
            semanticWeight: HolyArchiveHybridSearch.defaultSemanticWeight,
            minimumCosine: HolyArchiveHybridSearch.minimumCosine,
            minimumCombinedScore: HolyArchiveHybridSearch.minimumCombinedScore,
            normalizationFloor: HolyArchiveHybridSearch.normalizationFloor,
            supportedSchemaVersion: HolyArchiveDatabaseSchema.currentUserVersion,
            bundleIdentifiers: bundles
        )
    }
}

struct HolyArchiveRemoteSession: Codable, Equatable, Sendable {
    let id: String
    let harness: String
    let rawPath: String
    let projectPath: String?
    let projectName: String
    let title: String
    let firstPrompt: String
    let lastPrompt: String
    let lastResponse: String
    let createdAt: Double
    let modifiedAt: Double?
    let isChild: Bool
    let childType: String?
    let parentID: String?
    let model: String?
    let toolCalls: [String]
    let tokensUsed: Int?
    let summary: String?
    let contentHash: String
    let extra: [String: String]
    let resumeCommand: String?
    let messageCount: Int
    let turnCount: Int
    let fileMTime: Double
    let indexedAt: Double
    let autoTags: [String]

    private enum CodingKeys: String, CodingKey {
        case id
        case harness
        case rawPath
        case projectPath
        case projectName
        case title
        case firstPrompt
        case lastPrompt
        case lastResponse
        case createdAt
        case modifiedAt
        case isChild
        case childType
        case parentID = "parentId"
        case model
        case toolCalls
        case tokensUsed
        case summary
        case contentHash
        case extra
        case resumeCommand
        case messageCount
        case turnCount
        case fileMTime
        case indexedAt
        case autoTags
    }
}

struct HolyArchiveRemoteMessage: Codable, Equatable, Sendable {
    let id: String
    let sessionID: String
    let role: String
    let content: String
    let timestamp: Double?
    let sequence: Int

    private enum CodingKeys: String, CodingKey {
        case id
        case sessionID = "sessionId"
        case role
        case content
        case timestamp
        case sequence
    }
}

struct HolyArchiveRemoteAnnotation: Codable, Equatable, Sendable {
    let id: Int64
    let sessionID: String
    let timestamp: Double
    let kind: String
    let value: String
    let source: String

    private enum CodingKeys: String, CodingKey {
        case id
        case sessionID = "sessionId"
        case timestamp
        case kind
        case value
        case source
    }
}

struct HolyArchiveRemoteMatch: Codable, Equatable, Sendable {
    let score: Double
    let keywordScore: Double?
    let semanticScore: Double?
    let snippet: String?
    let source: String
}

struct HolyArchiveRemotePage: Codable, Equatable, Sendable {
    let total: Int
    let sessions: [HolyArchiveRemoteSession]
    let messages: [HolyArchiveRemoteMessage]
    let annotations: [HolyArchiveRemoteAnnotation]
    let childCounts: [String: Int]
    let matches: [String: HolyArchiveRemoteMatch]
    let matchingChildren: [String: [HolyArchiveRemoteSession]]

    var rowCount: Int {
        max(1, sessions.count + messages.count + annotations.count)
    }
}

protocol HolyArchiveRemoteQuerying: Sendable {
    func query(_ request: HolyArchiveRemoteRequest, on host: HolyArchiveRemoteHost) async throws
        -> HolyArchiveRemotePage
}

enum HolyArchiveRemoteQueryError: LocalizedError, Equatable {
    case emptyDestination
    case launchFailed(String)
    case commandFailed(host: String, exitCode: Int32, detail: String)
    case oversizedResponse(host: String, bytes: Int)
    case invalidResponse(host: String, detail: String)

    var errorDescription: String? {
        switch self {
        case .emptyDestination:
            "The remote archive host has no SSH destination."
        case let .launchFailed(detail):
            "The managed SSH archive query could not launch: \(detail)"
        case let .commandFailed(host, exitCode, detail):
            "\(host) archive query exited \(exitCode): \(detail)"
        case let .oversizedResponse(host, bytes):
            "\(host) archive query returned \(bytes) bytes, above the 16 MB page limit."
        case let .invalidResponse(host, detail):
            "\(host) returned an invalid archive page: \(detail)"
        }
    }
}

struct HolyArchiveRemoteSSHQueryClient: HolyArchiveRemoteQuerying {
    static let maximumResponseBytes = 16 * 1_024 * 1_024

    private let timeout: TimeInterval

    init(timeout: TimeInterval = 30) { self.timeout = timeout }

    func query(_ request: HolyArchiveRemoteRequest, on host: HolyArchiveRemoteHost) async throws
        -> HolyArchiveRemotePage {
        guard host.sshDestination.holyArchiveNilIfBlank != nil else {
            throw HolyArchiveRemoteQueryError.emptyDestination
        }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        let requestData = try encoder.encode(request)
        let reply = try await HolyHostLinkHostsAdapter.routes.perform(route: host.sshDestination,
            operation: operation(requestData: requestData))
        guard let code = Int32(try reply.require("exit_code")) else {
            throw HolyHostLinkFailure(code: "invalid_response", stage: "archive")
        }
        guard code == 0 else {
            throw HolyArchiveRemoteQueryError.commandFailed(host: host.label, exitCode: code,
                detail: HolyArchiveText.preview(try reply.require("stderr"), limit: 800))
        }
        let output = try reply.require("stdout")
        let data = Data(output.utf8)
        guard data.count <= Self.maximumResponseBytes else {
            throw HolyArchiveRemoteQueryError.oversizedResponse(host: host.label, bytes: data.count)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(HolyArchiveRemotePage.self, from: data)
        } catch {
            throw HolyArchiveRemoteQueryError.invalidResponse(
                host: host.label,
                detail: error.localizedDescription
            )
        }
    }

    func operation(requestData: Data) -> HolyHostLinkOperation {
        .init(kind: .archiveQuery, arguments: [:], budgetMilliseconds: max(1, Int(timeout * 1000)), body: requestData)
    }

    // The program accepts only JSON over stdin, binds every SQLite value, opens
    // the database with mode=ro, and enables query_only before inspecting it.
    // It intentionally exposes no mutation operation.
    static var pythonProgram: String {
        get throws { try HolyHostLinkLaunch.bundledProgram("holy_host_archive") }
    }

}
