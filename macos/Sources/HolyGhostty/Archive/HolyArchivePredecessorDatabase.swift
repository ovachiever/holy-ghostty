import CryptoKit
import Foundation
import SQLite3

// MARK: - Provenance

/// Keys the agent-sessions import writes into a session's `extra`, so every
/// reader can tell a conversation Holy indexed from a provider transcript
/// apart from one it holds only because agent-sessions retained the text.
enum HolyArchiveOrigin {
    static let key = "holy.archive.origin"
    static let agentSessionsIndex = "agent-sessions-index"
    static let importedAt = "holy.archive.origin.imported-at"
    static let sourcePin = "holy.archive.origin.source-pin"
    static let transcriptPresentAtImport = "holy.archive.origin.transcript-present-at-import"

    /// Set on a retained-text session: the id of the conversation Holy
    /// indexed itself whose predecessor messages it stores.
    static let conversation = "holy.archive.origin.text-of-conversation"
    /// Where each stored message sat in the predecessor's order for that
    /// conversation: zero-based positions among all its rows, comma-separated.
    static let positions = "holy.archive.origin.predecessor-positions"
    /// How many rows the predecessor held for that conversation.
    static let predecessorMessageCount = "holy.archive.origin.predecessor-messages"
    /// The `child_type` a retained-text session is listed under.
    static let retainedTextChildType = "retained text"

    /// The exact text JSONEncoder writes into `extra_json` for a retained
    /// session. Neither side holds a character JSON escapes, so a LIKE on
    /// this fragment selects retained rows without decoding the column.
    static let retainedExtraFragment = "\"\(key)\":\"\(agentSessionsIndex)\""

    /// The session that stores, verbatim, the predecessor messages of a
    /// conversation Holy indexed itself and does not provably hold. No
    /// provider names a session this way, so native indexing never writes,
    /// rewrites or removes it.
    static func retainedTextSessionID(for conversationID: String) -> String {
        "\(conversationID)~agent-sessions-text"
    }
}

extension HolyArchiveSession {
    /// Holy holds these messages because agent-sessions retained their text;
    /// no provider transcript supplied them.
    var isRetainedFromAgentSessions: Bool {
        extra[HolyArchiveOrigin.key] == HolyArchiveOrigin.agentSessionsIndex
    }

    /// The conversation whose predecessor messages this session stores, when
    /// it is a retained-text session and not a whole retained conversation.
    var retainedTextConversationID: String? {
        guard isRetainedFromAgentSessions else { return nil }
        return extra[HolyArchiveOrigin.conversation]?.holyArchiveNilIfBlank
    }

    /// Why Holy offers no resume for this session, or nil when the stored
    /// resume command rests on a transcript native discovery owns. Reading
    /// and searching retained text never implies that a provider can resume
    /// it.
    var resumeUnavailableReason: String? {
        guard isRetainedFromAgentSessions else { return nil }
        if let conversation = retainedTextConversationID {
            return "Text the agent-sessions index held for conversation \(conversation) that Holy's own transcript does not hold word for word. It can be read and searched; resume that conversation, not this text."
        }
        if extra[HolyArchiveOrigin.transcriptPresentAtImport] == "true" {
            return "Retained from the agent-sessions index. Holy has not verified a provider resume for this conversation; it can be read and searched."
        }
        return "Retained from the agent-sessions index. Its provider transcript was not on this Mac when Holy imported it, so this conversation can be read and searched but not resumed."
    }
}

// MARK: - Predecessor schema

/// index/database.py as this importer was written against it. Every table
/// has a named disposition; a table or column the importer has never seen
/// stops the import instead of being left behind unannounced.
enum HolyArchivePredecessorSchema {
    /// database.py SCHEMA_VERSION.
    static let supportedVersion: Int64 = 4

    enum Disposition: String, Codable, Sendable {
        /// Durable history or user data: copied through the repository.
        case migrated
        /// Derived state Holy regenerates from the migrated text.
        case rebuilt
        /// Predecessor bookkeeping that carries no user content.
        case notMigrated
    }

    struct Table: Sendable {
        let name: String
        let disposition: Disposition
        let destination: String
        let columns: Set<String>
        let required: Set<String>
    }

    static let tables: [Table] = [
        .init(
            name: "sessions", disposition: .migrated, destination: "archive_sessions",
            columns: [
                "id", "harness", "project_path", "project_name", "timestamp", "timestamp_end",
                "is_child", "parent_id", "child_type", "message_count", "turn_count",
                "first_prompt_preview", "last_response_preview", "file_path", "file_mtime",
                "indexed_at", "auto_tags",
            ],
            required: ["id", "harness", "timestamp"]
        ),
        .init(
            name: "messages", disposition: .migrated, destination: "archive_messages",
            columns: ["id", "session_id", "role", "content", "timestamp", "sequence", "has_code", "tool_mentions"],
            required: ["id", "session_id", "role", "content", "timestamp", "sequence"]
        ),
        .init(
            name: "summaries", disposition: .migrated, destination: "archive_summaries",
            columns: ["session_id", "summary", "model", "content_hash", "created_at"],
            required: ["session_id", "summary"]
        ),
        .init(
            name: "annotations", disposition: .migrated, destination: "archive_annotations",
            columns: ["id", "session_id", "timestamp", "type", "value", "source"],
            required: ["id", "session_id", "type", "value"]
        ),
        .init(
            name: "chats", disposition: .migrated, destination: "archive_research_chats",
            columns: ["id", "title", "created_at", "updated_at", "backend", "model", "state_json", "metadata"],
            required: ["id", "created_at", "updated_at", "backend", "model"]
        ),
        .init(
            name: "chat_messages", disposition: .migrated, destination: "archive_research_messages",
            columns: [
                "id", "chat_id", "sequence", "role", "content", "tool_call_json",
                "tool_output_json", "cited_session_ids", "created_at",
            ],
            required: ["id", "chat_id", "sequence", "role", "created_at"]
        ),
        .init(
            name: "semantic_searches", disposition: .migrated, destination: "archive_search_history",
            columns: ["id", "query", "result_count", "top_session_ids", "search_time_ms", "timestamp"],
            required: ["id", "query"]
        ),
        .init(
            name: "chunks", disposition: .rebuilt,
            destination: "archive_chunks (text rebuilt; embeddings kept where the chunk text is identical)",
            columns: [
                "id", "session_id", "message_id", "chunk_index", "chunk_type", "content",
                "metadata", "embedding", "embedding_model", "created_at",
            ],
            required: []
        ),
        .init(
            name: "project_stats", disposition: .rebuilt, destination: "archive_project_stats",
            columns: [
                "project_path", "project_name", "total_sessions", "parent_sessions", "child_sessions",
                "first_session_time", "last_session_time", "harness_counts", "total_messages",
                "common_tags", "updated_at",
            ],
            required: []
        ),
        .init(
            name: "index_meta", disposition: .notMigrated,
            destination: "none: reindex throttle stamps and the annotation sync time",
            columns: ["key", "value"], required: []
        ),
        .init(
            name: "schema_meta", disposition: .notMigrated,
            destination: "none: the schema version is recorded in the import pin",
            columns: ["version", "applied_at", "description"], required: []
        ),
    ]

    /// FTS5 indexes and their shadow tables: rebuilt by Holy's own triggers.
    static let rebuiltSearchTables = ["messages_fts", "sessions_fts"]

    static func disposition(of table: String) -> Disposition? {
        if let known = tables.first(where: { $0.name == table }) { return known.disposition }
        if rebuiltSearchTables.contains(where: { table == $0 || table.hasPrefix("\($0)_") }) { return .rebuilt }
        if table.hasPrefix("sqlite_") { return .notMigrated }
        return nil
    }
}

// MARK: - Read-only access

enum HolyArchivePredecessorError: LocalizedError {
    case open(path: String, code: Int32, message: String)
    case statement(sql: String, code: Int32, message: String)
    case invalidText(column: Int32)
    case snapshot(String)
    case unrecoveredLog(path: String)

    var errorDescription: String? {
        switch self {
        case let .unrecoveredLog(path):
            "The agent-sessions index at \(path) has a write-ahead log with no index beside it, in a folder that cannot take one. Holy reads that index strictly read-only: it will not read around the log or recover it. Open agent-sessions once so it can, then reopen the Archive."

        case let .open(path, code, message):
            "The agent-sessions index at \(path) could not be opened read-only (SQLite \(code)): \(message)"
        case let .statement(sql, code, message):
            "Reading the agent-sessions index failed (SQLite \(code)): \(message)\n\(sql)"
        case let .invalidText(column):
            "Column \(column) does not hold valid UTF-8 text."
        case let .snapshot(message):
            "The agent-sessions index could not be pinned: \(message)"
        }
    }
}

/// A connection that can only read. It is opened with SQLITE_OPEN_READONLY,
/// never read-write, so closing it cannot checkpoint the predecessor's WAL
/// into its database file, and `query_only` refuses any write statement.
///
/// A read-only handle reads a WAL database through the log's `-shm` index,
/// which SQLite builds beside the log when it is missing; the database and
/// the log are not written. It cannot create the log file itself, so a WAL
/// database with no `-wal` beside it answers SQLITE_CANTOPEN (reproduced on
/// the linked SQLite 3.51.0). In that case there is no log content, every
/// committed page is in the database file, and the file is read as
/// immutable. A log with content that cannot be indexed is not opened at
/// all: nothing here reads around committed transactions or opens the
/// predecessor read-write to recover them.
final class HolyArchivePredecessorDatabase {
    enum Access: String, Codable, Sendable {
        /// SQLITE_OPEN_READONLY beside a live write-ahead log index.
        case readOnly = "read-only"
        /// No log to read: the database file alone, with no lock taken.
        case immutable
    }

    enum Binding {
        case text(String)
        case int64(Int64)
    }

    struct Row {
        fileprivate let statement: OpaquePointer

        func isNull(_ column: Int32) -> Bool {
            sqlite3_column_type(statement, column) == SQLITE_NULL
        }

        func storageClass(_ column: Int32) -> Int32 {
            sqlite3_column_type(statement, column)
        }

        func int64(_ column: Int32) -> Int64? {
            isNull(column) ? nil : sqlite3_column_int64(statement, column)
        }

        func double(_ column: Int32) -> Double? {
            isNull(column) ? nil : sqlite3_column_double(statement, column)
        }

        func data(_ column: Int32) -> Data? {
            guard !isNull(column) else { return nil }
            let bytes = sqlite3_column_blob(statement, column)
            let count = Int(sqlite3_column_bytes(statement, column))
            guard count > 0, let bytes else { return Data() }
            return Data(bytes: bytes, count: count)
        }

        /// The column's exact bytes as text, or a thrown error. Decoding
        /// repairs an invalid sequence with U+FFFD, so text that does not
        /// encode back to the same bytes was not valid UTF-8 and is never
        /// passed on as if it were. The failable Foundation initializer is
        /// not used: it drops a leading byte-order mark, which is content.
        func text(_ column: Int32) throws -> String? {
            guard !isNull(column) else { return nil }
            let bytes = sqlite3_column_blob(statement, column)
            let count = Int(sqlite3_column_bytes(statement, column))
            guard count > 0, let bytes else { return "" }
            let source = UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: count)
            // swiftlint:disable:next optional_data_string_conversion
            let value = String(decoding: source, as: UTF8.self)
            guard HolyArchivePredecessorText.bytes(of: value, equal: source) else {
                throw HolyArchivePredecessorError.invalidText(column: column)
            }
            return value
        }
    }

    let url: URL
    let access: Access
    private let handle: OpaquePointer

    init(url: URL) throws {
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        var opened = try Self.open(url.path, flags: flags, describedAs: url.path)
        var access = Access.readOnly
        let probe = Self.readProbe(opened)
        if probe != SQLITE_ROW {
            let message = String(cString: sqlite3_errmsg(opened))
            sqlite3_close_v2(opened)
            // Only "cannot open" means the WAL index is missing; anything
            // else is a database this importer should not read around.
            guard probe & 0xFF == SQLITE_CANTOPEN else {
                throw HolyArchivePredecessorError.open(path: url.path, code: probe, message: message)
            }
            let log = try? FileManager.default.attributesOfItem(atPath: url.path + "-wal")
            guard ((log?[.size] as? NSNumber)?.int64Value ?? 0) == 0 else {
                throw HolyArchivePredecessorError.unrecoveredLog(path: url.path)
            }
            opened = try Self.open(
                url.absoluteString + "?immutable=1", flags: flags | SQLITE_OPEN_URI, describedAs: url.path
            )
            let retry = Self.readProbe(opened)
            guard retry == SQLITE_ROW else {
                let detail = String(cString: sqlite3_errmsg(opened))
                sqlite3_close_v2(opened)
                throw HolyArchivePredecessorError.open(path: url.path, code: retry, message: detail)
            }
            access = .immutable
        }
        sqlite3_busy_timeout(opened, Self.busyTimeoutMilliseconds)
        self.url = url
        self.access = access
        self.handle = opened
        try query("PRAGMA query_only = ON;") { _ in }
    }

    private static func open(_ name: String, flags: Int32, describedAs path: String) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(name, &handle, flags, nil)
        guard result == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite error"
            if let handle { sqlite3_close_v2(handle) }
            throw HolyArchivePredecessorError.open(path: path, code: result, message: message)
        }
        sqlite3_extended_result_codes(handle, 1)
        return handle
    }

    /// The first statement that actually reads the file; opening alone does not.
    private static func readProbe(_ handle: OpaquePointer) -> Int32 {
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM sqlite_master;", -1, &statement, nil)
        guard prepared == SQLITE_OK, let statement else { return prepared == SQLITE_OK ? SQLITE_ERROR : prepared }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement)
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    /// database.py sets `PRAGMA busy_timeout = 30000` on its own connections;
    /// a reader of its index waits as long as the predecessor itself would.
    static let busyTimeoutMilliseconds: Int32 = 30_000

    func query(_ sql: String, _ bindings: [Binding] = [], row: (Row) throws -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw failure(sql)
        }
        defer { sqlite3_finalize(statement) }
        for (offset, binding) in bindings.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch binding {
            case let .text(value):
                result = value.withCString {
                    sqlite3_bind_text(statement, index, $0, -1, holyPredecessorTransientDestructor)
                }
            case let .int64(value):
                result = sqlite3_bind_int64(statement, index, value)
            }
            guard result == SQLITE_OK else { throw failure(sql) }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try row(Row(statement: statement))
            case SQLITE_DONE: return
            default: throw failure(sql)
            }
        }
    }

    func scalarInt64(_ sql: String, _ bindings: [Binding] = []) throws -> Int64 {
        var value: Int64 = 0
        try query(sql, bindings) { row in value = row.int64(0) ?? 0 }
        return value
    }

    func tableNames() throws -> [String] {
        var names: [String] = []
        try query("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name;") { row in
            if let name = try row.text(0) { names.append(name) }
        }
        return names
    }

    func columns(of table: String) throws -> [String] {
        var names: [String] = []
        try query("PRAGMA table_info(\(Self.quoted(table)));") { row in
            if let name = try row.text(1) { names.append(name) }
        }
        return names
    }

    static func quoted(_ identifier: String) -> String {
        "\"\(identifier.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    /// Copies the index into `destination` with SQLite's online backup. The
    /// backup reads through this connection's snapshot, so the copy holds
    /// every transaction committed to the WAL and none that is half written.
    /// The copy is then taken out of WAL mode: nothing will ever write it.
    func snapshot(to destination: URL, isCancelled: () -> Bool) throws {
        var target: OpaquePointer?
        let opened = sqlite3_open_v2(
            destination.path, &target,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil
        )
        guard opened == SQLITE_OK, let target else {
            if let target { sqlite3_close_v2(target) }
            throw HolyArchivePredecessorError.snapshot("the working copy could not be created at \(destination.path)")
        }
        defer { sqlite3_close_v2(target) }
        guard let backup = sqlite3_backup_init(target, "main", handle, "main") else {
            throw HolyArchivePredecessorError.snapshot(String(cString: sqlite3_errmsg(target)))
        }
        let pageSize = max(1, try scalarInt64("PRAGMA page_size;"))
        let pagesPerStep = Int32(clamping: max(1, Self.snapshotStepBytes / pageSize))
        let deadline = Date().addingTimeInterval(TimeInterval(Self.busyTimeoutMilliseconds) / 1_000)
        var result = SQLITE_OK
        while true {
            result = sqlite3_backup_step(backup, pagesPerStep)
            if result == SQLITE_DONE { break }
            if result == SQLITE_BUSY || result == SQLITE_LOCKED {
                guard Date() < deadline else { break }
                sqlite3_sleep(Self.snapshotRetryMilliseconds)
                continue
            }
            guard result == SQLITE_OK else { break }
            if isCancelled() {
                sqlite3_backup_finish(backup)
                throw CancellationError()
            }
        }
        let finished = sqlite3_backup_finish(backup)
        guard result == SQLITE_DONE, finished == SQLITE_OK else {
            throw HolyArchivePredecessorError.snapshot(
                "SQLite backup stopped with code \(result): \(String(cString: sqlite3_errmsg(target)))"
            )
        }
        guard sqlite3_exec(target, "PRAGMA journal_mode = DELETE;", nil, nil, nil) == SQLITE_OK else {
            throw HolyArchivePredecessorError.snapshot(String(cString: sqlite3_errmsg(target)))
        }
    }

    /// One backup step moves at most the Archive's own WAL bound, so a quit
    /// or a cancelled task is noticed between steps of that size.
    static let snapshotStepBytes = HolyArchiveDatabaseSchema.journalSizeLimitBytes
    /// SQLite's own default busy-handler nap between lock retries.
    static let snapshotRetryMilliseconds: Int32 = 25

    private func failure(_ sql: String) -> HolyArchivePredecessorError {
        .statement(sql: sql, code: sqlite3_extended_errcode(handle), message: String(cString: sqlite3_errmsg(handle)))
    }
}

private let holyPredecessorTransientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Whole-buffer checks over a string's UTF-8 storage. The corpus is hundreds
/// of megabytes of text, and each of these is one library call per value.
enum HolyArchivePredecessorText {
    static func bytes(of value: String, equal source: UnsafeBufferPointer<UInt8>) -> Bool {
        let compared = value.utf8.withContiguousStorageIfAvailable { stored in
            stored.count == source.count
                && (stored.isEmpty || memcmp(stored.baseAddress, source.baseAddress, stored.count) == 0)
        }
        return compared ?? value.utf8.elementsEqual(source)
    }

    static func containsNUL(_ value: String) -> Bool {
        let found = value.utf8.withContiguousStorageIfAvailable { stored in
            !stored.isEmpty && memchr(stored.baseAddress, 0, stored.count) != nil
        }
        return found ?? value.utf8.contains(0)
    }
}

// MARK: - Values as the predecessor stored them

/// index/database.py stores times three ways: integer Unix seconds (Codex,
/// OpenCode, every session column), ISO-8601 text (Claude, Droid messages
/// and annotations, the latter with microseconds), and NULL.
enum HolyArchivePredecessorTime {
    enum Parsed: Equatable {
        case absent
        case date(Date)
        case unreadable(String)
    }

    private static let wholeSeconds: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func parse(_ row: HolyArchivePredecessorDatabase.Row, _ column: Int32) throws -> Parsed {
        switch row.storageClass(column) {
        case SQLITE_NULL:
            return .absent
        case SQLITE_INTEGER, SQLITE_FLOAT:
            return .date(date(unix: row.double(column) ?? 0))
        default:
            guard let raw = try row.text(column) else { return .absent }
            return parse(text: raw)
        }
    }

    static func parse(text raw: String) -> Parsed {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return .absent }
        if let seconds = Double(value) { return .date(date(unix: seconds)) }
        // ISO8601DateFormatter keeps three fractional digits; isoformat()
        // writes six. Parse the whole second, then add the written fraction.
        guard let dot = value.firstIndex(of: ".") else {
            return wholeSeconds.date(from: value).map { .date(stored($0)) } ?? .unreadable(raw)
        }
        let afterDot = value[value.index(after: dot)...]
        let digits = afterDot.prefix { $0.isASCII && $0.isNumber }
        let zone = afterDot.dropFirst(digits.count)
        guard !digits.isEmpty,
              let base = wholeSeconds.date(from: String(value[..<dot]) + String(zone)),
              let fraction = Double("0." + digits) else { return .unreadable(raw) }
        return .date(stored(base.addingTimeInterval(fraction)))
    }

    /// The date a REAL column hands back for `date`. A Date counts from 2001
    /// and the Archive stores Unix seconds; a fractional time can differ by
    /// one unit in the last place between the two until it has made that
    /// trip once. Every parsed time is put in the stored form here, so a time
    /// read from the predecessor equals the same time read from the Archive.
    static func stored(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970)
    }

    /// HolyArchiveDate's rule for provider numbers: a value past the year
    /// 2286 in seconds is milliseconds.
    private static func date(unix value: Double) -> Date {
        stored(Date(timeIntervalSince1970: value > 10_000_000_000 ? value / 1_000 : value))
    }
}

/// A stored message exactly as the importer will keep it.
struct HolyArchivePredecessorMessage: Equatable, Sendable {
    let id: String
    let role: HolyArchiveMessageRole
    let content: String
    let timestamp: Date?
}

// MARK: - Hashing

enum HolyArchivePredecessorDigest {
    static func sha256(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunk = Int(HolyArchivePredecessorDatabase.snapshotStepBytes)
        while let data = try handle.read(upToCount: chunk), !data.isEmpty {
            hasher.update(data: data)
        }
        return hex(hasher.finalize())
    }

    /// One session's ordered rows: role, exact text, and the stored time.
    /// Equal digests over the predecessor's rows and Holy's rows mean the
    /// same messages in the same order, without holding either side whole.
    static func session(
        id: String, harness: String, rows: [(role: HolyArchiveMessageRole, content: String, timestamp: Date?)]
    ) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(harness.utf8))
        hasher.update(data: Data([0]))
        hasher.update(data: Data(id.utf8))
        hasher.update(data: Data([0]))
        for row in rows {
            hasher.update(data: Data(row.role.rawValue.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: Data(row.content.utf8))
            hasher.update(data: Data([0]))
            var bits = (row.timestamp?.timeIntervalSince1970 ?? -.infinity).bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { hasher.update(bufferPointer: $0) }
            hasher.update(data: Data([1]))
        }
        return hex(hasher.finalize())
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
