import Foundation

/// A journal on the producer host, independent of roster membership. Live tmux
/// options remain authoritative; the journal fills missing registers only.
/// The same program runs from hooks, acknowledgements, launch, and discovery,
/// including over SSH. It never opens a viewer's database for a remote session.
enum HolyHostStateMirror {
    static let schema = """
    CREATE TABLE IF NOT EXISTS host_indicator_state (
        socket_name TEXT NOT NULL,
        session_name TEXT NOT NULL,
        pane_key TEXT NOT NULL,
        option_name TEXT NOT NULL,
        wire_value TEXT NOT NULL,
        PRIMARY KEY (socket_name, session_name, pane_key, option_name)
    );
    """

    /// How long the journal waits for the host database's writer lock, as the
    /// seconds argument of Python's `sqlite3.connect(timeout:)`: the same
    /// authority the app's own writers use (`HolyDatabaseSchema`), never a
    /// shorter literal. Receipt: the 2026-10-15 cold-boot Restore All of 96
    /// rows failed 22 with "mirror failed: OperationalError" because this
    /// waited 1 s while four concurrent restores, per-row workspace saves,
    /// and the retention worker held the lock.
    static var busyTimeoutSecondsArgument: String {
        String(Double(HolyDatabaseSchema.busyTimeoutMilliseconds) / 1_000)
    }

    static func command(
        tmuxPrefix: [String],
        target: String = "",
        databasePath: String = "",
        restore: Bool = true,
        monitor: Bool = false
    ) -> String {
        let prefix = jsonLiteral(tmuxPrefix)
        return [
            "python3", "-c", script, monitor ? "monitor" : (restore ? "sync" : "snapshot"),
            databasePath, prefix, busyTimeoutSecondsArgument, target,
        ].map(quote).joined(separator: " ")
    }

    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    /// The exact same journal implementation is bundled into Host Link.
    /// Producer hooks retain their independent entry point and CLI contract.
    static let script: String = {
        do { return try HolyHostLinkLaunch.journalSource() + "\njournal_main()\n" } catch {
            return "raise SystemExit('Holy host state mirror failed: bundled journal missing')\n"
        }
    }()

    private static func jsonLiteral<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let text = String(data: data, encoding: .utf8) else {
            preconditionFailure("Cannot encode host journal command arguments")
        }
        return text
    }
}
