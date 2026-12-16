import Foundation
import Testing
@testable import Ghostty

struct HolyDatabaseBackupSchedulerTests {
    @Test func dailySnapshotAcceptsWritesAfterSourceValidation() throws {
        try withDatabase { database, directory in
            let writer = try HolyDatabase.open(at: database.url)
            let backups = directory.appendingPathComponent("Backups")
            var wroteDuringCopy = false
            let result = try HolyDatabaseBackupScheduler.runDailyBackup(directory: backups) { destination in
                try HolyDatabaseMaintenance.createCompactedCopy(
                    of: database,
                    at: destination,
                    afterSourceValidation: {
                        // A second live connection commits after the source count
                        // was read, before VACUUM INTO takes its own snapshot.
                        try writer.execute("INSERT INTO app_state(key, value_json, updated_at) VALUES ('during-copy', '{}', '2026-01-01');")
                        wroteDuringCopy = true
                        let temporary = try #require(FileManager.default.contentsOfDirectory(
                            at: backups, includingPropertiesForKeys: nil
                        ).first { $0.lastPathComponent.contains(".building-") })
                        #expect(try permissions(temporary) == 0o700)
                        #expect(try FileManager.default.contentsOfDirectory(atPath: temporary.path).isEmpty)
                    }
                )
            }
            guard case let .created(report) = result else {
                Issue.record("Expected a newly created daily snapshot")
                return
            }
            #expect(wroteDuringCopy)
            #expect(try permissions(backups) == 0o700)
            #expect(try permissions(report.destinationURL) == 0o600)
            let copy = try HolyDatabase.open(at: report.destinationURL, readOnly: true)
            #expect(try copy.scalarText("PRAGMA integrity_check;") == "ok")
            #expect(try copy.scalarInt64("SELECT COUNT(*) FROM pragma_foreign_key_check;") == 0)
            #expect(try copy.scalarText("SELECT key FROM app_state;") == "during-copy")
            #expect(report.rowCounts[.appState] == 1)
            #expect(report.compactedBytes > 0)
        }
    }

    @Test func sameDaySkipsDuplicateCopy() throws {
        try withDatabase { database, directory in
            let backups = directory.appendingPathComponent("Backups")
            let now = Date()
            var copies = 0
            let create: (URL) throws -> HolyDatabaseCompactionReport = {
                copies += 1
                return try HolyDatabaseMaintenance.createCompactedCopy(of: database, at: $0)
            }
            let first = try HolyDatabaseBackupScheduler.runDailyBackup(now: now, directory: backups, createCopy: create)
            let second = try HolyDatabaseBackupScheduler.runDailyBackup(now: now, directory: backups, createCopy: create)
            guard case let .created(report) = first else {
                Issue.record("Expected a new snapshot")
                return
            }
            #expect(second == .alreadyExists(report.destinationURL))
            #expect(copies == 1)
        }
    }

    @Test func retentionKeepsNewestSevenAndLeavesOtherEntriesUntouched() throws {
        try withDatabase { database, directory in
            let backups = directory.appendingPathComponent("Backups")
            try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
            for day in 1...10 {
                try Data().write(to: backups.appendingPathComponent(String(format: "holy-2000-01-%02d.sqlite", day)))
            }
            let unrelated = ["notes.txt", "holy-recovery-2000-01-01.sqlite", "holy-2000-02-30.sqlite", "holy-2000-01-01.sqlite-wal", ".holy-2000-01-01.sqlite.building-test"]
            for name in unrelated {
                try Data("keep".utf8).write(to: backups.appendingPathComponent(name))
            }
            let subdirectory = backups.appendingPathComponent("holy-1999-01-01.sqlite")
            try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: false)
            let symlink = backups.appendingPathComponent("holy-1999-01-02.sqlite")
            try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: database.url)

            let outcome = try HolyDatabaseBackupScheduler.runDailyBackup(directory: backups) {
                try HolyDatabaseMaintenance.createCompactedCopy(of: database, at: $0)
            }
            guard case let .created(report) = outcome else {
                Issue.record("Expected a new snapshot")
                return
            }
            let names = Set(try FileManager.default.contentsOfDirectory(atPath: backups.path))
            for day in 1...4 {
                #expect(!names.contains(String(format: "holy-2000-01-%02d.sqlite", day)))
            }
            for day in 5...10 {
                #expect(names.contains(String(format: "holy-2000-01-%02d.sqlite", day)))
            }
            #expect(names.contains(report.destinationURL.lastPathComponent))
            for name in unrelated { #expect(names.contains(name)) }
            #expect(names.contains(subdirectory.lastPathComponent))
            #expect(names.contains(symlink.lastPathComponent))
            #expect(FileManager.default.fileExists(atPath: database.url.path))
        }
    }

    @Test func failedCopyKeepsOlderBackupsAndRemovesPartialFile() throws {
        try withDatabase { database, directory in
            let backups = directory.appendingPathComponent("Backups")
            try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
            for day in 1...8 {
                try Data().write(to: backups.appendingPathComponent(String(format: "holy-2000-01-%02d.sqlite", day)))
            }
            #expect(throws: CocoaError.self) {
                try HolyDatabaseBackupScheduler.runDailyBackup(directory: backups) { destination in
                    try HolyDatabaseMaintenance.createCompactedCopy(
                        of: database, at: destination,
                        afterSourceValidation: { throw CocoaError(.fileWriteOutOfSpace) }
                    )
                }
            }
            let names = try FileManager.default.contentsOfDirectory(atPath: backups.path)
            #expect(names.count == 8)
            #expect(names.allSatisfy { !$0.contains(".building-") })
        }
    }

    @Test func copyRejectsForeignKeyViolationsIntroducedAfterSourceValidation() throws {
        try withDatabase { database, directory in
            let writer = try HolyDatabase.open(at: database.url)
            let destination = directory.appendingPathComponent("invalid.sqlite")
            #expect(throws: HolyDatabaseMaintenanceError.self) {
                try HolyDatabaseMaintenance.createCompactedCopy(
                    of: database, at: destination,
                    afterSourceValidation: {
                        try writer.execute("PRAGMA foreign_keys = OFF;")
                        try writer.execute("INSERT INTO session_events(session_id, sequence, occurred_at, event_type) VALUES ('missing', 1, '2026-01-01', 'test');")
                    }
                )
            }
            #expect(!FileManager.default.fileExists(atPath: destination.path))
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).allSatisfy {
                !$0.contains(".building-")
            })
        }
    }

    @Test func copyNeverOverwritesExistingDestination() throws {
        try withDatabase { database, directory in
            let destination = directory.appendingPathComponent("export.sqlite")
            let original = Data("existing export".utf8)
            try original.write(to: destination)
            #expect(throws: HolyDatabaseMaintenanceError.self) {
                try HolyDatabaseMaintenance.createCompactedCopy(of: database, at: destination)
            }
            #expect(try Data(contentsOf: destination) == original)
        }
    }

    @Test func sameDaySkipFinishesRetentionWithoutRewritingTheSnapshot() throws {
        try withDatabase { database, directory in
            let backups = directory.appendingPathComponent("Backups")
            let now = Date()
            let initial = try HolyDatabaseBackupScheduler.runDailyBackup(now: now, directory: backups) {
                try HolyDatabaseMaintenance.createCompactedCopy(of: database, at: $0)
            }
            guard case let .created(report) = initial else {
                Issue.record("Expected a new snapshot")
                return
            }
            for day in 1...8 {
                try Data().write(to: backups.appendingPathComponent(String(format: "holy-2000-01-%02d.sqlite", day)))
            }
            let result = try HolyDatabaseBackupScheduler.runDailyBackup(now: now, directory: backups) { _ in
                throw CocoaError(.fileWriteUnknown)
            }
            #expect(result == .alreadyExists(report.destinationURL))
            #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path).count == 7)
            #expect(!FileManager.default.fileExists(atPath: backups.appendingPathComponent("holy-2000-01-01.sqlite").path))
            #expect(!FileManager.default.fileExists(atPath: backups.appendingPathComponent("holy-2000-01-02.sqlite").path))
        }
    }

    @Test func sameDaySymlinkDoesNotCountAsARecoverySnapshot() throws {
        try withDatabase { database, directory in
            let backups = directory.appendingPathComponent("Backups")
            try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
            let now = Date()
            let destination = backups.appendingPathComponent("holy-\(HolyDatabaseBackupScheduler.dayString(for: now)).sqlite")
            try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: database.url)
            #expect(throws: CocoaError.self) {
                try HolyDatabaseBackupScheduler.runDailyBackup(now: now, directory: backups) { _ in
                    Issue.record("A symlink must fail before creating or pruning backups")
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            #expect(FileManager.default.fileExists(atPath: database.url.path))
        }
    }

    private func permissions(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.posixPermissions] as? NSNumber).intValue
    }

    private func withDatabase(_ body: (HolyDatabase, URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("holy-backup-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try HolyDatabase.open(at: directory.appendingPathComponent("source.sqlite"))
        try HolyDatabaseMigrator.migrate(database)
        try body(database, directory)
    }
}
