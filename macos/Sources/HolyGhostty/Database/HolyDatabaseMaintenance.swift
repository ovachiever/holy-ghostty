import Foundation

enum HolyDatabaseMaintenanceError: LocalizedError {
    case sourceAndDestinationMatch(URL)
    case destinationAlreadyExists(URL)
    case capacityUnavailable(URL)
    case insufficientCapacity(requiredBytes: Int64, availableBytes: Int64)
    case integrityCheckFailed(destination: URL, result: String)
    case foreignKeyCheckFailed(destination: URL, violationCount: Int)
    case schemaVersionMismatch(source: Int32, destination: Int32)
    case rowCountMismatch(table: HolyDatabaseTable, source: Int64, destination: Int64)
    case concurrentWrite

    var errorDescription: String? {
        switch self {
        case let .sourceAndDestinationMatch(url):
            return "Compaction destination must differ from the source database at \(url.path)."
        case let .destinationAlreadyExists(url):
            return "Compaction destination already exists at \(url.path); refusing to overwrite it."
        case let .capacityUnavailable(url):
            return "Could not determine free capacity for \(url.path); refusing to start compaction."
        case let .insufficientCapacity(requiredBytes, availableBytes):
            return "Compaction requires at least \(requiredBytes) free bytes; only \(availableBytes) are available."
        case let .integrityCheckFailed(destination, result):
            return "Compacted database at \(destination.path) failed integrity_check: \(result)"
        case let .foreignKeyCheckFailed(destination, violationCount):
            return "Compacted database at \(destination.path) has \(violationCount) foreign-key violations."
        case let .schemaVersionMismatch(source, destination):
            return "Compacted database schema changed from version \(source) to \(destination)."
        case let .rowCountMismatch(table, source, destination):
            return "Compacted \(table.rawValue) row count changed from \(source) to \(destination)."
        case .concurrentWrite:
            return "Database writes overlapped compaction; preservation could not be verified."
        }
    }
}

struct HolyDatabaseCompactionReport: Equatable {
    let destinationURL: URL
    let sourceBytes: Int64
    let compactedBytes: Int64
    let schemaVersion: Int32
    let rowCounts: [HolyDatabaseTable: Int64]
}

struct HolyDatabaseValidationSnapshot: Equatable {
    let schemaVersion: Int32
    let rowCounts: [HolyDatabaseTable: Int64]
}

/// Shared preservation checks for explicit in-place compaction and online copies.
/// Whole-file work must run off the foreground persistence path.
enum HolyDatabaseMaintenance {
    static func createCompactedAppDatabaseCopy(
        at destinationURL: URL
    ) throws -> HolyDatabaseCompactionReport {
        let database = try HolyDatabase.openAppDatabase()
        return try createCompactedCopy(of: database, at: destinationURL)
    }

    static func createCompactedCopy(
        of database: HolyDatabase,
        at destinationURL: URL,
        requireSourceSizedFreeSpace: Bool = true,
        afterSourceValidation: (() throws -> Void)? = nil
    ) throws -> HolyDatabaseCompactionReport {
        let sourceURL = database.url.standardizedFileURL.resolvingSymlinksInPath()
        let destinationURL = destinationURL.standardizedFileURL

        guard sourceURL != destinationURL.resolvingSymlinksInPath() else {
            throw HolyDatabaseMaintenanceError.sourceAndDestinationMatch(sourceURL)
        }
        guard !FileManager.default.fileExists(atPath: destinationURL.path) else {
            throw HolyDatabaseMaintenanceError.destinationAlreadyExists(destinationURL)
        }

        let destinationDirectory = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: destinationDirectory,
            withIntermediateDirectories: true
        )

        let sourceBytes = try sourceFootprintBytes(at: sourceURL)
        if requireSourceSizedFreeSpace {
            guard let availableBytes = try availableCapacity(at: destinationDirectory) else {
                throw HolyDatabaseMaintenanceError.capacityUnavailable(destinationDirectory)
            }
            if availableBytes < sourceBytes {
                throw HolyDatabaseMaintenanceError.insufficientCapacity(
                    requiredBytes: sourceBytes,
                    availableBytes: availableBytes
                )
            }
        }

        let source = try validatedSnapshot(in: database)
        let temporaryDirectory = destinationDirectory.appendingPathComponent(
            ".\(destinationURL.lastPathComponent).building-\(UUID().uuidString)",
            isDirectory: true
        )
        // The platform SQLite requires an absent VACUUM INTO destination.
        // A private staging directory protects the copy while SQLite creates it,
        // including exports outside the application container.
        try FileManager.default.createDirectory(
            at: temporaryDirectory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        defer {
            try? FileManager.default.removeItem(at: temporaryDirectory)
        }
        let temporaryURL = temporaryDirectory.appendingPathComponent("snapshot.sqlite")
        try afterSourceValidation?()

        // PASSIVE never forces active readers/writers out. VACUUM INTO then
        // creates a transactionally consistent, compact copy at a new path.
        try database.execute("PRAGMA wal_checkpoint(PASSIVE);")
        try database.execute(
            "VACUUM INTO ?;",
            bindings: [.text(temporaryURL.path)]
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporaryURL.path)

        let validation = try validateCompactedCopy(
            at: temporaryURL,
            source: source
        )
        try FileManager.default.moveItem(at: temporaryURL, to: destinationURL)

        return .init(
            destinationURL: destinationURL,
            sourceBytes: sourceBytes,
            compactedBytes: validation.bytes,
            schemaVersion: validation.schemaVersion,
            rowCounts: validation.rowCounts
        )
    }

    private static func validateCompactedCopy(
        at url: URL,
        source: HolyDatabaseValidationSnapshot
    ) throws -> (
        bytes: Int64,
        schemaVersion: Int32,
        rowCounts: [HolyDatabaseTable: Int64]
    ) {
        let database = try HolyDatabase.open(at: url, readOnly: true)
        // VACUUM INTO owns one consistent SQLite read snapshot. Live writers may
        // commit after the earlier source validation, so those row counts cannot
        // be compared across transactions. Validate and report the copy's own
        // integrity, foreign keys and row counts. In-place compaction still uses
        // validateUnchanged to enforce exact preservation under its writer gate.
        let destination = try validatedSnapshot(in: database)
        guard destination.schemaVersion == source.schemaVersion else {
            throw HolyDatabaseMaintenanceError.schemaVersionMismatch(
                source: source.schemaVersion,
                destination: destination.schemaVersion
            )
        }
        return (
            bytes: try fileSize(at: url),
            schemaVersion: destination.schemaVersion,
            rowCounts: destination.rowCounts
        )
    }

    /// A WAL read transaction gives every integrity/count query the same
    /// snapshot without taking the foreground writer lock.
    static func validatedSnapshot(in database: HolyDatabase) throws -> HolyDatabaseValidationSnapshot {
        try database.execute("BEGIN DEFERRED TRANSACTION;")
        do {
            let snapshot = try readValidatedSnapshot(in: database)
            try database.execute("COMMIT;")
            return snapshot
        } catch {
            try? database.execute("ROLLBACK;")
            throw error
        }
    }

    private static func readValidatedSnapshot(in database: HolyDatabase) throws -> HolyDatabaseValidationSnapshot {
        let integrityResult = try database.scalarText("PRAGMA integrity_check;")
        guard integrityResult.lowercased() == "ok" else {
            throw HolyDatabaseMaintenanceError.integrityCheckFailed(
                destination: database.url,
                result: integrityResult
            )
        }

        var foreignKeyViolationCount = 0
        try database.query("PRAGMA foreign_key_check;") { _ in
            foreignKeyViolationCount += 1
        }
        guard foreignKeyViolationCount == 0 else {
            throw HolyDatabaseMaintenanceError.foreignKeyCheckFailed(
                destination: database.url,
                violationCount: foreignKeyViolationCount
            )
        }

        return .init(schemaVersion: try database.userVersion(), rowCounts: try rowCounts(in: database))
    }

    @discardableResult
    static func validateUnchanged(
        in database: HolyDatabase,
        from source: HolyDatabaseValidationSnapshot
    ) throws -> HolyDatabaseValidationSnapshot {
        let destination = try validatedSnapshot(in: database)
        guard destination.schemaVersion == source.schemaVersion else {
            throw HolyDatabaseMaintenanceError.schemaVersionMismatch(
                source: source.schemaVersion,
                destination: destination.schemaVersion
            )
        }

        for table in HolyDatabaseTable.allCases {
            let sourceCount = source.rowCounts[table] ?? 0
            let destinationCount = destination.rowCounts[table] ?? 0
            guard sourceCount == destinationCount else {
                throw HolyDatabaseMaintenanceError.rowCountMismatch(
                    table: table,
                    source: sourceCount,
                    destination: destinationCount
                )
            }
        }

        return destination
    }

    private static func rowCounts(
        in database: HolyDatabase
    ) throws -> [HolyDatabaseTable: Int64] {
        try Dictionary(uniqueKeysWithValues: HolyDatabaseTable.allCases.map { table in
            let count = try database.scalarInt64("SELECT COUNT(*) FROM \(table.rawValue);")
            return (table, count)
        })
    }

    private static func sourceFootprintBytes(at databaseURL: URL) throws -> Int64 {
        let sidecars = [
            databaseURL,
            URL(fileURLWithPath: databaseURL.path + "-wal"),
            URL(fileURLWithPath: databaseURL.path + "-shm"),
        ]
        return try sidecars.reduce(into: Int64(0)) { total, url in
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            total += try fileSize(at: url)
        }
    }

    private static func fileSize(at url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.int64Value ?? 0
    }

    private static func availableCapacity(at directoryURL: URL) throws -> Int64? {
        let values = try directoryURL.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ])
        let conservativeCapacity = values.volumeAvailableCapacity.map(Int64.init)
        if let conservativeCapacity,
           let importantUsageCapacity = values.volumeAvailableCapacityForImportantUsage {
            // "Important usage" may count purgeable space that is not
            // immediately writable. Use the smaller value for a 50 GB-class
            // copy gate rather than promising space that may not materialize.
            return min(conservativeCapacity, importantUsageCapacity)
        }
        return conservativeCapacity ?? values.volumeAvailableCapacityForImportantUsage
    }
}
