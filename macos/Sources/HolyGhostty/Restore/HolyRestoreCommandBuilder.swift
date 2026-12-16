import Foundation

/// Builds the exact resume invocation for each provider runtime. The provider
/// session id is data: it is validated against a strict charset, carried as
/// one argv element, and rendered into tmux bootstrap shell source only
/// through per-element POSIX quoting. Nothing here ever emits `--continue`,
/// `--last`, or a picker.
enum HolyRestoreCommandBuilder {
    /// Provider session ids across claude/codex/opencode are UUIDs or short
    /// token ids: letters, digits, dash, underscore, dot. Anything else is
    /// treated as hostile, even though quoting alone would already contain it.
    static func isSafeProviderSessionID(_ id: String) -> Bool {
        guard (1 ... 128).contains(id.count) else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            switch scalar {
            case "a" ... "z", "A" ... "Z", "0" ... "9", "-", "_", ".":
                return true
            default:
                return false
            }
        }
    }

    /// The exact resume argv per runtime, or nil when no exact resume exists
    /// (shell runtime, or an id that fails validation). `executablePath`
    /// replaces argv[0] with a resolved absolute path: the command executes
    /// under a login-shell PATH that misses .zshrc-initialized managers
    /// (nvm, ~/.opencode/bin), so a bare name may not resolve in the pane.
    /// Overrides every Holy-driven Codex launch carries, because nobody is at
    /// the pane to answer a prompt. Codex checks for updates on startup and
    /// shows "Update available · 0.156.1 → 0.157.0 … enter continue · esc skip",
    /// which waits for a keypress; on 2026-09-26 every crash-restored Codex
    /// session sat on it and none resumed. The key is Codex's top-level
    /// `check_for_update_on_startup` (config_toml.rs: "Defaults to `true`");
    /// the TUI's `get_upgrade_version_for_popup` returns nothing when it is
    /// false (tui/src/updates.rs). Verified on Codex 0.157.1: `codex -c
    /// check_for_update_on_startup=false doctor` reports "startup update check
    /// false", and without the override "true" (same with `--config`). The long
    /// form is used because `-c` is Claude's `--continue` and the builder's
    /// forbidden-flag rule keeps `-c` out of every resume command; `--config`
    /// is a global option and precedes the subcommand. User-started sessions (templates, the New
    /// Session sheet) keep Codex's default so the operator still sees updates.
    ///
    /// `--no-daemon` ("Run without the shared background server, even if it
    /// is already running") keeps the session in the pane's own process.
    /// Since 2026-09-26 Codex attaches sessions to one shared app-server
    /// daemon (`daemon_auto_start`, stable) that auto-updates hourly. On
    /// 2026-10-07 the 0.161.0 daemon turned `api_key_model_discovery` on while
    /// every CLI here (0.157.1, 0.160.1) still defaults it off, and a resume
    /// sat on "Background server has incompatible feature settings" with
    /// Cancel preselected. Worse for Holy, the daemon runs hooks and notify
    /// itself with ONE inherited TMUX_PANE (the pane whose TUI spawned it), so
    /// a daemon-hosted pane's state lands on another pane or nowhere: pane %89
    /// ran a full turn that morning and Holy recorded nothing. Verified:
    /// 0.157.1 and 0.160.1 parse the flag; 0.154.0 rejects it ("unexpected
    /// argument"), so a host still on 0.154.0 fails loudly at launch rather
    /// than stalling silently.
    static let codexUnattendedLaunchOverrides: [String] = ["--config", "check_for_update_on_startup=false", "--no-daemon"]

    static func resumeArguments(
        runtime: HolySessionRuntime,
        providerSessionID: String,
        executablePath: String? = nil
    ) -> [String]? {
        guard isSafeProviderSessionID(providerSessionID) else { return nil }

        switch runtime {
        case .shell:
            return nil
        case .claude:
            return [executablePath ?? "claude", "--resume", providerSessionID]
        case .codex:
            return [executablePath ?? "codex"] + codexUnattendedLaunchOverrides + ["resume", providerSessionID]
        case .antigravity:
            guard UUID(uuidString: providerSessionID) != nil else { return nil }
            return [executablePath ?? "agy", "--conversation", providerSessionID]
        case .shoggoth:
            return [executablePath ?? "holy-shoggoth", "--session", providerSessionID]
        case .opencode:
            // "Run with a private server instead of the background service"
            // (2.5.1 `--help`). Bare `--session` attaches to the shared
            // `opencode service`, which holds neither this pane's TMUX_PANE
            // nor its process: the Codex daemon hazard described above, and
            // native recovery could never be confirmed for the pane.
            return [executablePath ?? "opencode", "--standalone", "--session", providerSessionID]
        }
    }

    /// Renders an argv into shell source for the tmux bootstrap, quoting each
    /// element independently so the shell re-parses exactly the tokens we
    /// built and nothing more.
    static func shellCommand(fromArguments arguments: [String]) -> String {
        arguments.map(posixQuote).joined(separator: " ")
    }

    /// The launch-spec `command` string for a restored session, or nil when
    /// the runtime has no exact resume.
    static func renderedResumeCommand(
        runtime: HolySessionRuntime,
        providerSessionID: String,
        executablePath: String? = nil
    ) -> String? {
        resumeArguments(
            runtime: runtime,
            providerSessionID: providerSessionID,
            executablePath: executablePath
        )
        .map(shellCommand(fromArguments:))
    }

    private static func posixQuote(_ value: String) -> String {
        if value.isEmpty {
            return "''"
        }

        let escaped = value.replacingOccurrences(of: "'", with: "'\"'\"'")
        return "'\(escaped)'"
    }

    /// Start with a fresh identity: archive titles, notes, pins, task ownership,
    /// initial input and recovery evidence belong only to the primary.
    static func siblingLaunchSpec(
        primary: HolySessionLaunchSpec,
        providerSessionID: String,
        workingDirectory: String,
        executablePath: String? = nil
    ) -> HolySessionLaunchSpec? {
        guard let command = renderedResumeCommand(runtime: primary.runtime,
            providerSessionID: providerSessionID, executablePath: executablePath) else { return nil }
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(
            title: "\(primary.runtime.displayName) · \(providerSessionID.prefix(8))"
        )
        spec.runtime = primary.runtime
        spec.transport = primary.transport
        spec.tmux?.socketName = primary.tmux?.socketName
        spec.workingDirectory = workingDirectory
        spec.command = command
        spec.providerSessionID = providerSessionID
        spec.environment = primary.environment
        spec.waitAfterCommand = primary.waitAfterCommand
        return spec
    }
}
