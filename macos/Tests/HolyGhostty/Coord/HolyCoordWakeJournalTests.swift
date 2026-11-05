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
        entry.evidence = "inbox line written"
        entry.deliveredToAgent = true
        try journal.save(entry)
        let loaded = try #require(try journal.load(requestID: "wrq-1"))
        #expect(loaded.step == .receiptRecorded && loaded.outcome == "submitted" && loaded.deliveredToAgent == true)
        #expect(loaded.sentAtMilliseconds == 1_800_000_000_000 && loaded.route == "studio")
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
}
