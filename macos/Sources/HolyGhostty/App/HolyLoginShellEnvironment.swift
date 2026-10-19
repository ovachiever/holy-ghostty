import Foundation
import OSLog

/// The user's login-shell exports, captured once per app lifetime so a
/// feature that needs a shell-exported secret behaves the same however the
/// app was started.
///
/// A Dock or Spotlight launch hands the app launchd's environment: fourteen
/// variables, none of them from `~/.zshenv` or `~/.zprofile`. An `open` from
/// a terminal hands it that shell's whole world. Archive research read
/// `OPENAI_API_KEY` straight from the process environment, so it worked after
/// an agent's post-install `open` and failed after the next Dock relaunch
/// (measured 2026-10-19: 14 variables and no key under the Dock, 90 with the
/// key under `open`). This capture asks `/bin/zsh -lc` for its exports and
/// overlays only what the process lacks: a launch that already carries a
/// variable keeps it, a blank value counts as absent, and a shell that fails
/// or times out leaves the process environment exactly as it was.
enum HolyLoginShellEnvironment {
    static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.mitchellh.ghostty",
        category: "HolyLoginShellEnvironment"
    )

    /// Same bound as the inbox's login-shell PATH probe: a login shell that
    /// has not answered by then is wedged on rc files or a network mount, and
    /// nothing may hang behind it.
    static var probeTimeout: TimeInterval { HolyGitHubInboxSource.loginShellProbeTimeout }

    /// Variables that describe the probe shell itself rather than anything
    /// the user exported; they never ride along into the overlay.
    static let shellInternalNames: Set<String> = ["_", "SHLVL", "PWD", "OLDPWD"]

    struct Probe: Equatable, Sendable {
        let executablePath: String
        let arguments: [String]
    }

    /// A non-interactive login shell (`.zshenv`, `.zprofile`, `.zlogin`; never
    /// `.zshrc`) printing its environment NUL-separated between two copies of
    /// a per-run marker, so rc-file chatter on stdout cannot be mistaken for
    /// an export. The marker travels as a positional argument, never
    /// interpolated into the script.
    static func probe(marker: String) -> Probe {
        .init(
            executablePath: "/bin/zsh",
            arguments: [
                "-lc",
                #"printf %s "$1"; command env -0; printf %s "$1""#,
                "holy-login-env",
                marker,
            ]
        )
    }

    /// The exports between the markers, or nil when the markers are missing:
    /// a shell that never reached the script has nothing to say.
    static func parse(_ stdout: String, marker: String) -> [String: String]? {
        guard !marker.isEmpty,
              let open = stdout.range(of: marker),
              let close = stdout.range(of: marker, options: .backwards),
              open.upperBound <= close.lowerBound else { return nil }
        let body = stdout[open.upperBound..<close.lowerBound]
        var exports: [String: String] = [:]
        for entry in body.split(separator: "\0", omittingEmptySubsequences: true) {
            guard let separator = entry.firstIndex(of: "=") else { continue }
            let name = String(entry[entry.startIndex..<separator])
            guard !name.isEmpty else { continue }
            exports[name] = String(entry[entry.index(after: separator)...])
        }
        return exports
    }

    /// `exports` laid under `process`: a name the process already carries with
    /// a non-blank value is untouched, a blank or missing one takes the login
    /// shell's value, and shell-internal names are skipped.
    static func overlay(_ exports: [String: String], onto process: [String: String]) -> [String: String] {
        var merged = process
        for (name, value) in exports {
            guard !shellInternalNames.contains(name),
                  value.holyArchiveNilIfBlank != nil,
                  process[name]?.holyArchiveNilIfBlank == nil else { continue }
            merged[name] = value
        }
        return merged
    }

    /// One capture per app lifetime, started on first use or by `prime()`.
    static let exports = Task<[String: String], Never> {
        let marker = UUID().uuidString
        let captured = await capture(probe: probe(marker: marker), marker: marker, timeout: probeTimeout)
        cache.store(captured)
        return captured
    }

    /// Start the capture now so the first consumer finds it finished.
    static func prime() {
        _ = exports
    }

    /// Runs `probe` and returns its exports, or an empty set when the shell
    /// failed, timed out, or never printed the markers. Empty is the safe
    /// answer: consumers fall through to the process environment they had.
    static func capture(probe: Probe, marker: String, timeout: TimeInterval) async -> [String: String] {
        let result = await HolyRestoreProcessRunner.run(
            executablePath: probe.executablePath,
            arguments: probe.arguments,
            timeout: timeout,
            stdinData: Data()
        )
        switch result {
        case let .success(output):
            guard output.exitCode == 0 else {
                logger.error("login shell exited \(output.exitCode): \(output.stderr.holyArchiveFirstLine ?? "", privacy: .public)")
                return [:]
            }
            guard let exports = parse(output.stdout, marker: marker) else {
                logger.error("login shell printed no environment markers; exports unavailable")
                return [:]
            }
            let usable = exports.filter { !shellInternalNames.contains($0.key) && $0.value.holyArchiveNilIfBlank != nil }
            logger.notice("login shell exported \(usable.count) variables")
            return usable
        case let .failure(message):
            logger.error("login shell probe failed: \(message, privacy: .public)")
            return [:]
        }
    }

    /// The exports once the capture has finished, nil while it is still running.
    static func resolvedExports() -> [String: String]? {
        cache.load()
    }

    /// `name` from the process environment, else from the login shell once
    /// the capture completes. Blank counts as unset in both.
    static func value(
        _ name: String,
        processEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) async -> String? {
        if let value = processEnvironment[name]?.holyArchiveNilIfBlank { return value }
        return await exports.value[name]?.holyArchiveNilIfBlank
    }

    /// `value(_:)` without waiting: whatever is known right now.
    static func peek(
        _ name: String,
        processEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        if let value = processEnvironment[name]?.holyArchiveNilIfBlank { return value }
        return resolvedExports()?[name]?.holyArchiveNilIfBlank
    }

    /// The process environment with every finished login-shell export laid
    /// under it; identical to the process environment until the capture ends.
    static func snapshot(
        processEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        guard let exports = resolvedExports() else { return processEnvironment }
        return overlay(exports, onto: processEnvironment)
    }

    /// What a feature says when a variable is set nowhere Holy can see.
    static func missingVariableMessage(_ name: String) -> String {
        "\(name) is not set. Holy looked in its own environment and in your login shell (/bin/zsh -lc); export it from ~/.zshenv or ~/.zprofile and relaunch Holy."
    }

    /// How a consumer asks for a shell-exported variable. `.shared` is the
    /// live capture; tests pass `.none` or `.fixed` so no test ever reaches a
    /// real key through a developer's login shell.
    struct Lookup: Sendable {
        let peek: @Sendable (String) -> String?
        let value: @Sendable (String) async -> String?

        static let shared = Lookup(
            peek: { HolyLoginShellEnvironment.peek($0) },
            value: { await HolyLoginShellEnvironment.value($0) }
        )

        static let none = Lookup(peek: { _ in nil }, value: { _ in nil })

        static func fixed(_ exports: [String: String]) -> Lookup {
            Lookup(
                peek: { exports[$0]?.holyArchiveNilIfBlank },
                value: { exports[$0]?.holyArchiveNilIfBlank }
            )
        }
    }

    private static let cache = Cache()

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var exports: [String: String]?

        func store(_ exports: [String: String]) {
            lock.lock()
            defer { lock.unlock() }
            self.exports = exports
        }

        func load() -> [String: String]? {
            lock.lock()
            defer { lock.unlock() }
            return exports
        }
    }
}
