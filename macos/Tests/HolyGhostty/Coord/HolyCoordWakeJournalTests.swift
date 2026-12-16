import Foundation
import Testing
@testable import Ghostty

struct HolyCoordWakeJournalTests {
    @Test func entriesSurviveInTheExistingAppStateTableUnderTheirRequestKey() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("holy-coord-wake-" + UUID().uuidString + ".sqlite3")
        defer { try? FileManager.default.removeItem(at: url) }
        let database = try HolyDatabase.open(at: url)
        try HolyDatabaseMigrator.migrate(database)
        try database.execute("INSERT INTO app_state(key, value_json, updated_at) VALUES ('coord_wake_requestX', '{}', 'now')")
        database.close()

        let journal = HolyCoordWakeDatabaseJournal(databaseURL: url)
        #expect(try journal.load(requestID: "wrq-1") == nil)
        var entry = HolyCoordWakeJournalEntry(requestID: "wrq-1", demandID: "drp-1:r1:abc", dropID: "drp-1", boardRoot: "/repo", route: "studio",
                                              sessionID: UUID(), step: .reserved, updatedAt: Date(timeIntervalSince1970: 1_800_000_000))
        try journal.save(entry)
        #expect(try journal.load(requestID: "wrq-1") == entry)
        entry.step = .sent
        entry.sentAtMilliseconds = 1_800_000_000_000
        entry.updatedAt = Date(timeIntervalSince1970: 1_800_000_001)
        try journal.save(entry)
        entry.step = .receiptRecorded
        entry.outcome = "submitted"
        entry.evidence = "send record wrq-1: frame written"
        entry.consumer = "session-holy1a2b3c4d"
        entry.recipient = .init(agentID: "session-fixtureworke", session: "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6", pid: 88879,
                                pidStart: "Tue Nov  3 11:05:03 2026", pane: "%5")
        entry.dispatchedAt = "2026-11-05T19:00:01Z"
        entry.sendStore = "0123456789abcdef0123456789abcdef"
        try journal.save(entry)
        let loaded = try #require(try journal.load(requestID: "wrq-1"))
        #expect(loaded.step == .receiptRecorded && loaded.outcome == "submitted")
        #expect(loaded.sentAtMilliseconds == 1_800_000_000_000 && loaded.route == "studio")
        // The dispatch receipt's binding and the pinned store survive a restart.
        #expect(loaded.recipient?.pid == 88879 && loaded.recipient?.pane == "%5" && loaded.recipient?.session == "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6")
        #expect(loaded.consumer == "session-holy1a2b3c4d" && loaded.sendStore == "0123456789abcdef0123456789abcdef" && loaded.dispatchedAt == "2026-11-05T19:00:01Z")
        #expect(loaded == entry)
        try journal.save(.init(requestID: "wrq-2", demandID: "d", dropID: "drp-2", boardRoot: "/repo", route: nil, sessionID: nil,
                               step: .dispatchRecorded, updatedAt: .init(timeIntervalSince1970: 1)))
        // The prefix filter is literal: the foreign `coord_wake_requestX` row is not an entry.
        #expect(Set(try journal.all().map(\.requestID)) == ["wrq-1", "wrq-2"])
        let reopened = try HolyDatabase.open(at: url, readOnly: true)
        defer { reopened.close() }
        // GLOB has no single-character wildcard here, so the foreign row is not counted.
        #expect(try reopened.scalarInt64("SELECT COUNT(*) FROM app_state WHERE key GLOB 'coord_wake_request_wrq-*'") == 2)
        #expect(try reopened.scalarInt64("SELECT COUNT(*) FROM app_state WHERE key GLOB 'coord_wake_request*'") == 3)
    }

    @Test func anEntryWrittenBeforeTheCorrectionStillDecodes() throws {
        // The first build stored `deliveredToAgent` and none of the binding fields.
        let url = try Self.database()
        defer { try? FileManager.default.removeItem(at: url) }
        let old = #"{"boardRoot":"/repo","deliveredToAgent":true,"demandID":"drp-1:r1:abc","dropID":"drp-1","outcome":"submitted","requestID":"wrq-old","sentAtMilliseconds":5,"step":"receipt_recorded","updatedAt":"2026-11-05T19:00:00Z"}"#
        let database = try HolyDatabase.open(at: url)
        try database.execute("INSERT INTO app_state(key, value_json, updated_at) VALUES (?, ?, 'now')",
                             bindings: [.text(HolyCoordWakeJournalKeys.key("wrq-old")), .text(old)])
        database.close()
        let loaded = try #require(try HolyCoordWakeDatabaseJournal(databaseURL: url).load(requestID: "wrq-old"))
        #expect(loaded.step == .receiptRecorded && loaded.outcome == "submitted" && loaded.recipient == nil && loaded.sendStore == nil && loaded.consumer == nil)
    }

    @Test func theConsumerIdentityIsMintedOnceAndIsTheSameAfterARestart() throws {
        let url = try Self.database()
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try HolyCoordWakeConsumerIdentityStore(databaseURL: url).identity()
        #expect(HolyCoordWakeContract.isConsumerIdentity(first))
        // A restarted Holy opens the same database: the same consumer.
        #expect(try HolyCoordWakeConsumerIdentityStore(databaseURL: url).identity() == first)
        #expect(try HolyCoordWakeConsumerIdentityStore(databaseURL: url).identity() == first)
        // The identity is not a journal row.
        #expect(try HolyCoordWakeDatabaseJournal(databaseURL: url).all().isEmpty)

        // Another install has another database: another consumer. This is the Studio and the MacBook.
        let other = try Self.database()
        defer { try? FileManager.default.removeItem(at: other) }
        let second = try HolyCoordWakeConsumerIdentityStore(databaseURL: other).identity()
        #expect(HolyCoordWakeContract.isConsumerIdentity(second) && second != first)

        // A row that holds no valid identity is replaced once, then kept.
        let database = try HolyDatabase.open(at: url)
        try database.execute("UPDATE app_state SET value_json = ? WHERE key = ?",
                             bindings: [.text(#"{"identity":"holy:alpha-mac-studio.local"}"#), .text(HolyCoordWakeConsumerIdentityStore.key)])
        database.close()
        let repaired = try HolyCoordWakeConsumerIdentityStore(databaseURL: url).identity()
        #expect(HolyCoordWakeContract.isConsumerIdentity(repaired))
        #expect(try HolyCoordWakeConsumerIdentityStore(databaseURL: url).identity() == repaired)
    }

    @Test func theLedgerResolvesItsIdentityAtTheFirstCallAndRefusesAnythingElse() async throws {
        let counter = HolyCoordWakeCounter()
        let ledger = HolyCoordWakeCLILedger(identity: { counter.increment(); return "holy1a2b3c4d" })
        #expect(counter.value == 0, "constructing the adapter resolves and writes nothing")
        #expect(try ledger.consumerName() == "holy1a2b3c4d")
        #expect(try ledger.consumerName() == "holy1a2b3c4d")
        #expect(counter.value == 1)
        let legacy = HolyCoordWakeCLILedger(identity: { "holy:alpha-mac-studio.local" })
        #expect(throws: HolyCoordWakeLedgerError.self) { try legacy.consumerName() }
        let broken = HolyCoordWakeCLILedger(identity: { throw CocoaError(.fileReadNoPermission) },
                                            localRunner: { _, _ in Issue.record("no process may run without an identity"); return .init(stdout: "", stderr: "", exitCode: 0) },
                                            locateBinary: { "/usr/bin/true" })
        await #expect(throws: HolyCoordWakeLedgerError.self) { try await broken.list(board: .init(root: "/tmp", route: nil)) }
    }

    private static func database() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("holy-coord-wake-" + UUID().uuidString + ".sqlite3")
        let database = try HolyDatabase.open(at: url)
        try HolyDatabaseMigrator.migrate(database)
        database.close()
        return url
    }
}

final class HolyCoordWakeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
