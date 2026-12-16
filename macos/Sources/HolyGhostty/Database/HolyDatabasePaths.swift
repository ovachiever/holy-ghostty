import Foundation

enum HolyDatabasePaths {
    static var containerDirectory: URL {
        if HolyRestoreTestIsolation.isTesting {
            guard let root = try? HolyRestoreTestIsolation.stateDirectory() else {
                preconditionFailure("App-hosted tests require runner-owned Holy state. Use scripts/test-holy-quiet-host.py.")
            }
            return root.appendingPathComponent(Bundle.main.bundleIdentifier ?? "test-host", isDirectory: true)
                .appendingPathComponent("HolyGhostty", isDirectory: true)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let bundleID = Bundle.main.bundleIdentifier ?? "com.mitchellh.ghostty"

        return appSupport
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("HolyGhostty", isDirectory: true)
    }

    static var databaseURL: URL {
        containerDirectory.appendingPathComponent(HolyDatabaseSchema.filename, isDirectory: false)
    }

    static var archiveDatabaseURL: URL {
        containerDirectory.appendingPathComponent(HolyArchiveDatabaseSchema.filename, isDirectory: false)
    }

    static var backupsDirectoryURL: URL {
        containerDirectory.appendingPathComponent("Backups", isDirectory: true)
    }

    static var legacyWorkspaceStateURL: URL {
        containerDirectory.appendingPathComponent("workspace-state.json", isDirectory: false)
    }

    static func ensureContainerDirectory() throws {
        try FileManager.default.createDirectory(
            at: containerDirectory,
            withIntermediateDirectories: true
        )
    }
}
