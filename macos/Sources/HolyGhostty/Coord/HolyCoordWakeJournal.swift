import Foundation
import SQLite3

/// Holy's own send journal, keyed by coord request id (contract: host
/// obligations 1 and 4). Stored in the existing `app_state` table, no schema
/// migration. A step is written before the action it names is taken, and what
/// each step proves is exactly this, no more:
///
/// - `reserved`: the request exists. Holy has not invoked the transport; it
///   does so only after `dispatchRecorded` is durably saved.
/// - `dispatchRecorded`: Coord's dispatch mark succeeded and the recipient it
///   pinned is saved here. From this step on the transport may have been
///   invoked: a crash leaves the outcome unknown, never "not sent".
/// - `sent`: the transport returned and its result is saved in `outcome`.
/// - `receiptRecorded`: Coord accepted that outcome.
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
    /// Coord's canonical id of the consumer holding the request, as Coord returned it.
    var consumer: String?
    var step: Step
    /// The recipient incarnation Coord pinned in its dispatch receipt: the only
    /// one this request may be delivered to. Recovery keeps this binding.
    var recipient: HolyCoordWakeIncarnation?
    /// Coord's own dispatch time (`request.dispatch.at`).
    var dispatchedAt: String?
    /// Identity of the worker host's send-record store, read before the
    /// dispatch mark. Only the store that existed before dispatch can
    /// establish that nothing was sent.
    var sendStore: String?
    var outcome: String?
    var evidence: String?
    var sentAtMilliseconds: Int64?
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

/// The durable consumer identity of this Holy install, kept in `app_state`
/// beside the send journal it answers for. The first launch mints it; every
/// later launch reads the same value, so a restarted Holy is the same Coord
/// consumer and settles its own open requests first.
struct HolyCoordWakeConsumerIdentityStore: Sendable {
    static let key = "coord_wake_consumer_identity"
    let databaseURL: URL

    func identity() throws -> String {
        if let stored = try read() { return stored }
        var generator = SystemRandomNumberGenerator()
        let minted = HolyCoordWakeContract.mintConsumerIdentity(using: &generator)
        let value = String(data: try JSONSerialization.data(withJSONObject: ["identity": minted], options: [.sortedKeys]), encoding: .utf8) ?? ""
        let stamp = ISO8601DateFormatter().string(from: .now)
        let database = try HolyDatabase.openDurableWriter(at: databaseURL)
        defer { database.close() }
        // The first writer wins: a process racing this one keeps the stored value.
        try database.execute("INSERT INTO app_state(key, value_json, updated_at) VALUES (?, ?, ?) ON CONFLICT(key) DO NOTHING",
                             bindings: [.text(Self.key), .text(value), .text(stamp)])
        if let stored = try read() { return stored }
        // A row exists and holds no valid identity: replace it.
        try database.execute("UPDATE app_state SET value_json = ?, updated_at = ? WHERE key = ?",
                             bindings: [.text(value), .text(stamp), .text(Self.key)])
        guard let stored = try read() else {
            throw HolyCoordWakeLedgerError.unavailable("the consumer identity could not be stored in Holy's database")
        }
        return stored
    }

    /// The stored identity when it is a valid one.
    private func read() throws -> String? {
        guard let value = try raw(), HolyCoordWakeContract.isConsumerIdentity(value) else { return nil }
        return value
    }

    private func raw() throws -> String? {
        let database = try HolyDatabase.open(at: databaseURL, readOnly: true)
        defer { database.close() }
        var result: String?
        try database.query("SELECT value_json FROM app_state WHERE key = ?", bindings: [.text(Self.key)]) { statement in
            guard let text = sqlite3_column_text(statement, 0),
                  let object = try? JSONSerialization.jsonObject(with: Data(String(cString: text).utf8)) as? [String: Any] else { return }
            result = object["identity"] as? String
        }
        return result
    }
}

/// Isolated journal for tests and previews. Same contract, no disk.
final class HolyCoordWakeMemoryJournal: HolyCoordWakeJournaling, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: HolyCoordWakeJournalEntry] = [:]
    var rejectWrites = false
    /// Saves of an entry at one of these steps fail; every other save succeeds.
    var rejectSteps: Set<HolyCoordWakeJournalEntry.Step> = []

    init(entries: [HolyCoordWakeJournalEntry] = []) {
        for entry in entries { self.entries[entry.requestID] = entry }
    }

    func load(requestID: String) throws -> HolyCoordWakeJournalEntry? {
        lock.withLock { entries[requestID] }
    }

    func save(_ entry: HolyCoordWakeJournalEntry) throws {
        try lock.withLock {
            if rejectWrites || rejectSteps.contains(entry.step) { throw CocoaError(.fileWriteNoPermission) }
            entries[entry.requestID] = entry
        }
    }

    func all() throws -> [HolyCoordWakeJournalEntry] {
        lock.withLock { Array(entries.values) }
    }
}
