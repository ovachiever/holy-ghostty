import Foundation
import SQLite3

/// Holy's own send journal, keyed by coord request id (contract: host
/// obligations 1 and 4). Stored in the existing `app_state` table, no schema
/// migration. A step is written before the action it names is taken.
struct HolyCoordWakeJournalEntry: Codable, Equatable, Sendable {
    enum Step: String, Codable, Sendable {
        case reserved
        case dispatchRecorded = "dispatch_recorded"
        case sent
        case receiptRecorded = "receipt_recorded"
    }

    let requestID: String
    let demandID: String
    let dropID: String
    let boardRoot: String
    /// SSH route for a remote board; nil when the board and worker are local.
    let route: String?
    let sessionID: UUID?
    var step: Step
    var outcome: String?
    var evidence: String?
    var sentAtMilliseconds: Int64?
    /// The runtime's committed-prompt register advanced after the send.
    var deliveredToAgent: Bool?
    var updatedAt: Date
}

protocol HolyCoordWakeJournaling: Sendable {
    func load(requestID: String) throws -> HolyCoordWakeJournalEntry?
    func save(_ entry: HolyCoordWakeJournalEntry) throws
    func all() throws -> [HolyCoordWakeJournalEntry]
}

enum HolyCoordWakeJournalKeys {
    static let prefix = "coord_wake_request_"
    static func key(_ requestID: String) -> String { prefix + requestID }
}

/// The production journal in the app database's `app_state` table.
final class HolyCoordWakeDatabaseJournal: HolyCoordWakeJournaling {
    private let databaseURL: URL

    init(databaseURL: URL) {
        self.databaseURL = databaseURL
    }

    func load(requestID: String) throws -> HolyCoordWakeJournalEntry? {
        let database = try HolyDatabase.open(at: databaseURL, readOnly: true)
        defer { database.close() }
        var result: HolyCoordWakeJournalEntry?
        try database.query("SELECT value_json FROM app_state WHERE key = ?",
                           bindings: [.text(HolyCoordWakeJournalKeys.key(requestID))]) { statement in
            guard let text = sqlite3_column_text(statement, 0) else { throw CocoaError(.coderValueNotFound) }
            result = try Self.decoder.decode(HolyCoordWakeJournalEntry.self, from: Data(String(cString: text).utf8))
        }
        return result
    }

    func save(_ entry: HolyCoordWakeJournalEntry) throws {
        guard let value = String(data: try Self.encoder.encode(entry), encoding: .utf8) else { throw CocoaError(.coderInvalidValue) }
        let database = try HolyDatabase.openDurableWriter(at: databaseURL)
        defer { database.close() }
        try database.execute("""
            INSERT INTO app_state(key, value_json, updated_at) VALUES (?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json, updated_at = excluded.updated_at
            """, bindings: [.text(HolyCoordWakeJournalKeys.key(entry.requestID)), .text(value),
                            .text(ISO8601DateFormatter().string(from: entry.updatedAt))])
    }

    func all() throws -> [HolyCoordWakeJournalEntry] {
        let database = try HolyDatabase.open(at: databaseURL, readOnly: true)
        defer { database.close() }
        var result: [HolyCoordWakeJournalEntry] = []
        try database.query("SELECT value_json FROM app_state WHERE key LIKE ? ESCAPE '\\'",
                           bindings: [.text(HolyCoordWakeJournalKeys.prefix.replacingOccurrences(of: "_", with: "\\_") + "%")]) { statement in
            guard let text = sqlite3_column_text(statement, 0) else { return }
            if let entry = try? Self.decoder.decode(HolyCoordWakeJournalEntry.self, from: Data(String(cString: text).utf8)) {
                result.append(entry)
            }
        }
        return result
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// Isolated journal for tests and previews. Same contract, no disk.
final class HolyCoordWakeMemoryJournal: HolyCoordWakeJournaling, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: HolyCoordWakeJournalEntry] = [:]
    var rejectWrites = false

    init(entries: [HolyCoordWakeJournalEntry] = []) {
        for entry in entries { self.entries[entry.requestID] = entry }
    }

    func load(requestID: String) throws -> HolyCoordWakeJournalEntry? {
        lock.withLock { entries[requestID] }
    }

    func save(_ entry: HolyCoordWakeJournalEntry) throws {
        try lock.withLock {
            if rejectWrites { throw CocoaError(.fileWriteNoPermission) }
            entries[entry.requestID] = entry
        }
    }

    func all() throws -> [HolyCoordWakeJournalEntry] {
        lock.withLock { Array(entries.values) }
    }
}
