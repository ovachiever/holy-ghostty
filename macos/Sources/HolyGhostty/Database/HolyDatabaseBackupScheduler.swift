import Foundation
import OSLog

/// Online recovery copies share the maintenance path and the SQLite ledger.
/// The serial utility queue prevents overlapping automatic backups in this app.
enum HolyDatabaseBackupScheduler {
    enum Outcome: Equatable {
        case created(HolyDatabaseCompactionReport)
        case alreadyExists(URL)
    }

    private static let logger = Logger(subsystem: "com.mitchellh.ghostty", category: "database-backup")
    private static let timer: DispatchSourceTimer = {
        let queue = DispatchQueue(label: "com.mitchellh.ghostty.database-backup", qos: .utility)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 30, repeating: 24 * 60 * 60, leeway: .seconds(60))
        timer.setEventHandler {
            do {
                try runDailyBackup()
            } catch {
                logger.warning("Recovery backup failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        timer.resume()
        return timer
    }()

    static func start() {
        guard !HolyRestoreTestIsolation.isTesting else { return }
        _ = timer
    }

    /// Uses the local calendar day, formatted independently of locale/calendar
    /// preferences so names sort chronologically and remain stable across launches.
    static func dayString(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    @discardableResult
    static func runDailyBackup(
        now: Date = .now,
        directory: URL = HolyDatabasePaths.backupsDirectoryURL,
        createCopy: (URL) throws -> HolyDatabaseCompactionReport = {
            try HolyDatabaseMaintenance.createCompactedAppDatabaseCopy(at: $0)
        }
    ) throws -> Outcome {
        let manager = FileManager.default
        try manager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let attributes = try manager.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

        let destination = directory.appendingPathComponent("holy-\(dayString(for: now)).sqlite")
        let outcome: Outcome
        if manager.fileExists(atPath: destination.path) {
            let attributes = try manager.attributesOfItem(atPath: destination.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            outcome = .alreadyExists(destination)
        } else {
            let report = try createCopy(destination)
            // Maintenance also applies this before publishing the staged copy.
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            logger.notice("Created recovery backup \(destination.lastPathComponent, privacy: .public), \(report.compactedBytes) bytes")
            outcome = .created(report)
        }
        // Retention also runs after a same-day skip, allowing an interrupted
        // prune to complete without rewriting today's snapshot.
        try prune(in: directory)
        return outcome
    }

    private static func prune(in directory: URL) throws {
        let manager = FileManager.default
        let snapshots = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { url in
                guard isAutomaticSnapshotName(url.lastPathComponent) else { return false }
                let attributes = try manager.attributesOfItem(atPath: url.path)
                return attributes[.type] as? FileAttributeType == .typeRegular
            }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        for url in snapshots.dropFirst(7) {
            try manager.removeItem(at: url)
            logger.notice("Pruned recovery backup \(url.lastPathComponent, privacy: .public)")
        }
    }

    private static func isAutomaticSnapshotName(_ name: String) -> Bool {
        guard name.range(of: #"^holy-[0-9]{4}-[0-9]{2}-[0-9]{2}\.sqlite$"#, options: .regularExpression) != nil else {
            return false
        }
        let day = String(name.dropFirst(5).dropLast(7))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        guard let date = formatter.date(from: day) else { return false }
        return formatter.string(from: date) == day
    }
}
