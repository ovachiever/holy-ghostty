import Foundation
import Darwin
import GhosttyKit

enum HolyTmuxCommandBuilder {
    static func realizedLaunchSpec(_ launchSpec: HolySessionLaunchSpec) -> HolySessionLaunchSpec {
        var copy = launchSpec
        copy.transport = copy.transport.normalized
        if shouldDisableImplicitTmux(for: copy) {
            copy.tmux = nil
        }

        var tmux = copy.tmux?.normalized
        if tmux?.sessionName == nil, tmux != nil {
            tmux?.sessionName = suggestedSessionName(for: copy)
        }
        copy.tmux = tmux
        return copy
    }

    static func surfaceConfiguration(for launchSpec: HolySessionLaunchSpec, viewerID: UUID? = nil) -> Ghostty.SurfaceConfiguration {
        let realizedLaunchSpec = realizedLaunchSpec(launchSpec)
        let launchCommand = command(for: realizedLaunchSpec, viewerID: viewerID)

        var config = Ghostty.SurfaceConfiguration()
        config.workingDirectory = realizedLaunchSpec.transport.isRemote ? nil : realizedLaunchSpec.workingDirectory
        config.command = launchCommand
        config.initialInput = realizedLaunchSpec.initialInput
        config.waitAfterCommand = false
        config.environmentVariables = sanitizedEnvironment(realizedLaunchSpec.environment)
        return config
    }

    static func suggestedSessionName(for launchSpec: HolySessionLaunchSpec) -> String {
        let base = sanitizedSessionComponent(launchSpec.resolvedTitle)
        let runtime = sanitizedSessionComponent(launchSpec.runtime.displayName)
        let prefix = [base, runtime]
            .compactMap { value -> String? in
                guard !value.isEmpty else { return nil }
                return value
            }
            .joined(separator: "-")

        let stem = prefix.isEmpty ? "session" : prefix
        let suffix = UUID().uuidString
            .replacingOccurrences(of: "-", with: "")
            .prefix(8)

        return "holy-\(stem)-\(suffix)"
    }

    static func command(for launchSpec: HolySessionLaunchSpec, viewerID: UUID? = nil) -> String? {
        launchScript(for: launchSpec, viewerID: viewerID)
    }

    /// Create-only variant for the crash-restore engine: identical tmux
    /// create/metadata/ownership script, no attach, no surface. Deliberately
    /// never realizes the spec — restore must target the exact persisted
    /// identity, not a synthesized one. Local transport only (restore v1).
    static func detachedCreateCommand(
        for launchSpec: HolySessionLaunchSpec
    ) -> HolyTmuxDetachedCreateCommand? {
        guard !launchSpec.transport.normalized.isRemote,
              let tmux = launchSpec.tmux?.normalized,
              tmux.createIfMissing,
              let localScript = localLaunchScript(for: launchSpec, attach: false) else {
            return nil
        }

        return .init(
            executablePath: "/bin/zsh",
            arguments: ["-lc", "unset TMUX TMUX_PANE TMUX_TMPDIR; \(localScript)"]
        )
    }

    private static func launchScript(for launchSpec: HolySessionLaunchSpec, viewerID: UUID?) -> String? {
        guard let localScript = localLaunchScript(for: launchSpec, attach: true) else {
            return launchSpec.command?.holyTrimmed.nilIfEmpty
        }

        if launchSpec.transport.isRemote {
            guard let destination = launchSpec.transport.sshDestination?.holyTrimmed.nilIfEmpty else {
                return shellCommand(["zsh", "-lc", localScript])
            }

            let sessionKey = [
                launchSpec.tmux?.socketName?.holyTrimmed.nilIfEmpty ?? "default",
                launchSpec.tmux?.sessionName?.holyTrimmed.nilIfEmpty ?? launchSpec.resolvedTitle,
            ].joined(separator: ":")
            guard let remoteWrapper = try? remoteLaunchWrapper(
                destination: destination,
                sessionKey: sessionKey,
                localScript: "export HOLY_VIEWER_ID=\(posixQuote((viewerID ?? UUID()).uuidString)); \(localScript)"
            ) else {
                return nil
            }
            return shellCommand([
                "zsh", "-lc",
                remoteWrapper,
            ])
        }

        return shellCommand(["zsh", "-lc", localScript])
    }

    /// tmux resolves a bare `-t name` by exact match, then by prefix, then by
    /// pattern: with only `lane-2` alive, `has-session -t lane` succeeds and
    /// `attach -t lane` joins lane-2. Measured on tmux 3.7c with a throwaway
    /// socket (lane mn-8905ec): the leading `=` forces an exact session match,
    /// but only commands that resolve a *session* target honor it bare.
    /// `has-session` and `attach-session` take a session target, so `=name`
    /// is exact there.
    static func exactSessionTarget(_ sessionName: String) -> String {
        "=\(sessionName)"
    }

    /// `set-option` resolves a pane target and `list-panes -s` a window
    /// target; given `=name` with no colon they either fail ("no such
    /// session: =name", which `set-option -q` swallows with exit 0) or fall
    /// back to prefix matching (`list-panes -s -t =lane` listed lane-2).
    /// Measured on tmux 3.7c: `=name:` resolves exactly the session `name`,
    /// its current window and active pane, and session-scoped options set
    /// through it land on that session. Same form as the model-label writer.
    static func exactSessionPaneTarget(_ sessionName: String) -> String {
        "=\(sessionName):"
    }

    private static func localLaunchScript(
        for launchSpec: HolySessionLaunchSpec,
        attach: Bool
    ) -> String? {
        guard let tmux = launchSpec.tmux?.normalized,
              let sessionName = tmux.sessionName?.holyTrimmed.nilIfEmpty else {
            return nil
        }
        let sessionTarget = exactSessionTarget(sessionName)
        let paneTarget = exactSessionPaneTarget(sessionName)

        let usesManagedServer = tmux.createIfMissing && tmux.socketName == HolySessionTmuxSpec.defaultSocketName
        let tmuxPrefix = tmuxPrefixArguments(for: tmux, useCleanConfig: usesManagedServer)
        let bootstrapCommand = bootstrapCommand(for: launchSpec)
        let metadataCommands = metadataCommands(
            for: launchSpec,
            tmuxPrefix: tmuxPrefix,
            tmux: tmux,
            sessionName: sessionName,
            target: paneTarget
        )
        // The bridge validates the bare name (its allowlist has no `=`), then
        // the stamp is retargeted to the exact form.
        let ownershipStampCommand = HolyAgentStateBridge
            .tmuxOwnershipStampArguments(forTarget: sessionName)
            .map { retargeted($0, from: sessionName, to: paneTarget) }
            .map { shellCommand(tmuxPrefix + $0) }

        var lines: [String] = []
        if tmux.createIfMissing {
            if usesManagedServer {
                lines.append(contentsOf: managedServerConfigurationCommands(tmuxPrefix: tmuxPrefix))
            }

            var createArguments = tmuxPrefix + ["new-session", "-d", "-s", sessionName]
            if let workingDirectory = launchSpec.workingDirectory?.holyTrimmed.nilIfEmpty {
                createArguments += ["-c", workingDirectory]
            }
            createArguments.append(bootstrapCommand)

            let hasSessionArguments = tmuxPrefix + ["has-session", "-t", sessionTarget]
            let createCommands = [shellCommand(createArguments)] + initialNoteCommands(
                for: launchSpec, tmuxPrefix: tmuxPrefix, target: paneTarget
            )
            let ensureSessionCommand = "\(shellCommand(hasSessionArguments)) 2>/dev/null || { "
                + createCommands.joined(separator: " && ") + "; }"

            if metadataCommands.isEmpty {
                lines.append(ensureSessionCommand)
            } else {
                let metadataScript = (metadataCommands + [ownershipStampCommand].compactMap(\.self))
                    .joined(separator: "; ")
                lines.append("if \(ensureSessionCommand); then \(metadataScript); else exit 1; fi")
            }
        } else {
            lines.append("\(shellCommand(tmuxPrefix + ["has-session", "-t", sessionTarget])) >/dev/null")
            if let ownershipStampCommand {
                lines.append(ownershipStampCommand)
            }
        }

        let databasePath = launchSpec.transport.isRemote ? "" : HolyDatabasePaths.databaseURL.path
        if !databasePath.isEmpty {
            lines.append(shellCommand(tmuxPrefix + [
                "set-option", "-q", "-t", paneTarget, "@holy_host_state_db_v1", databasePath,
            ]))
        }
        // The journal fills missing registers only; live tmux options stay
        // authoritative and the agent-state monitor repeats this same sync on
        // its own cadence. A journal failure (a held writer lock during the
        // 96-row Restore All of 2026-10-15) must never abort the session it
        // describes: the python reports to stderr and the launch goes on.
        lines.append(HolyHostStateMirror.command(
            tmuxPrefix: tmuxPrefix, target: paneTarget, databasePath: databasePath
        ) + " || true")
        if attach {
            lines.append("exec \(shellCommand(tmuxPrefix + ["attach", "-t", sessionTarget]))")
        }
        return lines.joined(separator: "; ")
    }

    private static func retargeted(
        _ arguments: [String],
        from bareTarget: String,
        to exactTarget: String
    ) -> [String] {
        var arguments = arguments
        for index in arguments.indices.dropLast()
        where arguments[index] == "-t" && arguments[index + 1] == bareTarget {
            arguments[index + 1] = exactTarget
        }
        return arguments
    }

    private static func bootstrapCommand(for launchSpec: HolySessionLaunchSpec) -> String {
        let shellScript: String
        if let command = launchSpec.command?.holyTrimmed.nilIfEmpty {
            if launchSpec.runtime == .claude {
                shellScript = "\(command); \(clearClaudeOwnedModelLabelCommand); exec ${SHELL:-/bin/zsh} -l"
            } else {
                shellScript = "\(command); exec ${SHELL:-/bin/zsh} -l"
            }
        } else {
            shellScript = "exec ${SHELL:-/bin/zsh} -l"
        }

        // The new pane can execute before new-session returns to its parent.
        // Stamp ownership and restore durable registers inside the pane before
        // starting the provider, so its SessionStart hook cannot miss ownership.
        let databasePath = launchSpec.transport.isRemote ? "" : HolyDatabasePaths.databaseURL.path
        var preamble = [
            "tmux set-option -pq -t \"$TMUX_PANE\" @holy_agent_state_owner_v1 holy || exit 1",
        ]
        if !databasePath.isEmpty {
            preamble.append("tmux set-option -q -t \"$TMUX_PANE\" @holy_host_state_db_v1 \(posixQuote(databasePath)) || exit 1")
        }
        // Best effort for the same reason as the launch script's mirror: a
        // pane that exits here takes its session with it, which is how four
        // restored rows reported "can't find session" on 2026-10-15.
        preamble.append(HolyHostStateMirror.command(
            tmuxPrefix: ["tmux"], databasePath: databasePath
        ) + " || true")
        return "sh -lc \(posixQuote((preamble + [shellScript]).joined(separator: "; ")))"
    }

    private static let clearClaudeOwnedModelLabelCommand = """
    if [ -n "${TMUX_PANE:-}" ] && command -v tmux >/dev/null 2>&1; then tmux if-shell -F -t "$TMUX_PANE" '#{==:#{@holy_model_source},claude}' "set-option -pu -t '$TMUX_PANE' @holy_model_label ; set-option -pu -t '$TMUX_PANE' @holy_model_source" 2>/dev/null || true; fi
    """

    private static func remoteLaunchWrapper(
        destination: String,
        sessionKey: String,
        localScript: String
    ) throws -> String {
        let sshCommand = try HolySSHTransportManager.shared.command(
            destination: destination,
            purpose: .interactive(sessionKey: sessionKey),
            options: [
                "-tt",
                "-o", "ServerAliveInterval=\(HolySSHTransportManager.serverAliveIntervalSeconds)",
                "-o", "ServerAliveCountMax=\(HolySSHTransportManager.serverAliveCountMax)",
                "-o", "TCPKeepAlive=no",
                "-o", "ConnectTimeout=\(HolySSHTransportManager.interactiveLaneConnectTimeoutSeconds)",
            ],
            remoteCommand: [shellCommand(["zsh", "-lc", localScript])]
        ).shellInvocation
        let failureMessage = "The SSH session to \(destination) ended. The classified failure is printed above; reattach after correcting that specific cause."

        return [
            terminalInputFlushCommand,
            sshCommand,
            "holy_status=$?",
            "if [ \"$holy_status\" -ne 0 ]; then",
            "  \(terminalModeResetCommand)",
            "  printf '\n%s\n' \(posixQuote(failureMessage))",
            "  printf 'SSH exited with status %s.\n' \"$holy_status\"",
            "  sleep 2",
            "  exit \"$holy_status\"",
            "fi",
            "exit 0",
        ].joined(separator: "; ")
    }

    private static let terminalInputFlushCommand = "python3 -c 'import sys, termios; termios.tcflush(sys.stdin.fileno(), termios.TCIFLUSH)' 2>/dev/null || true"

    private static let terminalModeResetCommand = [
        "printf '\\033[?1000l\\033[?1002l\\033[?1003l\\033[?1006l\\033[?1015l\\033[?2004l\\033[?25h'",
        "stty sane 2>/dev/null || true",
        terminalInputFlushCommand,
    ].joined(separator: "; ")

    private static func sanitizedEnvironment(_ environment: [String: String]) -> [String: String] {
        var sanitized = environment
        for key in inheritedDirenvStateKeys {
            sanitized[key] = ""
        }
        return sanitized
    }

    private static let inheritedDirenvStateKeys = [
        "DIRENV_DIR",
        "DIRENV_DIFF",
        "DIRENV_FILE",
        "DIRENV_LAYOUT",
        "DIRENV_WATCHES",
    ]

    private static func tmuxPrefixArguments(
        for tmux: HolySessionTmuxSpec,
        useCleanConfig: Bool = false
    ) -> [String] {
        var arguments = ["tmux"]
        if let socketName = tmux.socketName?.holyTrimmed.nilIfEmpty {
            arguments += ["-L", socketName]
        }
        if useCleanConfig {
            if let configPath = managedTmuxConfigPath() {
                arguments += ["-f", configPath]
            }
        }
        return arguments
    }

    private static func managedServerConfigurationCommands(tmuxPrefix: [String]) -> [String] {
        let optionCommands = [
            ["set-option", "-gq", "destroy-unattached", "off"],
            ["set-option", "-gq", "prefix", "`"],
            ["set-option", "-gq", "mouse", "on"],
            ["set-option", "-gq", "history-limit", managedTmuxHistoryLimit],
            ["set-option", "-sq", "escape-time", "0"],
            ["set-option", "-gq", "default-terminal", "tmux-256color"],
            ["set-option", "-gq", "terminal-overrides", managedTmuxTerminalOverrides],
            ["set-option", "-gq", "terminal-features", managedTmuxTerminalFeatures],
            ["set-option", "-gq", "allow-passthrough", "on"],
            ["set-option", "-gq", "set-clipboard", "on"],
            ["set-option", "-gq", "status-left-length", managedTmuxStatusLeftLength],
            ["set-option", "-gq", "status-left", managedTmuxStatusLeft],
            ["set-option", "-gq", "status-right-length", managedTmuxStatusRightLength],
            ["set-option", "-gq", "status-right", managedTmuxStatusRight],
            // Earlier builds centred the usage segment through a custom
            // status-format[0]; the segment rides status-right now, so heal
            // any server still carrying the override. Unset the whole array:
            // unsetting only index 0 of an array option deletes the index —
            // a blank first status line — instead of restoring the default.
            ["set-option", "-gqu", "status-format"],
            ["set-window-option", "-gq", "aggressive-resize", "on"],
        ]

        return optionCommands.map { command in
            "\(shellCommand(tmuxPrefix + command)) 2>/dev/null || true"
        }
    }

    private static func managedTmuxConfigPath() -> String? {
        let fileManager = FileManager.default
        guard let supportRoot = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }

        let holyDirectory = supportRoot.appendingPathComponent("Holy Ghostty", isDirectory: true)
        do {
            try fileManager.createDirectory(at: holyDirectory, withIntermediateDirectories: true)
        } catch {
            return nil
        }

        let configURL = holyDirectory.appendingPathComponent("managed-tmux.conf")
        do {
            try managedTmuxConfigBody.write(to: configURL, atomically: true, encoding: .utf8)
        } catch {
            return nil
        }

        return configURL.path
    }

    private static let managedTmuxHistoryLimit = "50000"
    private static let managedTmuxTerminalOverrides = "linux*:AX@,xterm-256color:RGB,xterm-ghostty:RGB"
    private static let managedTmuxTerminalFeatures = "xterm*:clipboard:ccolour:cstyle:focus:title,screen*:title,rxvt*:ignorefkeys,xterm-ghostty:clipboard:ccolour:cstyle:focus:title"
    // The green bar, Erik's layout: session name then the quoted pane title
    // on the left, the machine-global usage segment beside the clock on the
    // right. Model and effort never ride the bar — they live in the status
    // row Claude prints inside its own pane. The usage probe publishes
    // @holy_usage_v1 server-wide, so every session shows the same value;
    // percent signs arrive doubled because the status line is strftimed.
    // Left length: a bracketed 40-column session-name slice (Holy's machine
    // names like holy-<project>-shell-XXXXXXXX run past 30), the quoted
    // 21-column title slice, and their separators — 40 + 21 + 7 chrome. A
    // budget that lands short of the sum swallows the closing quote and jams
    // the window list against the title.
    fileprivate static let managedTmuxStatusLeftLength = "68"
    fileprivate static let managedTmuxStatusLeft = "[#{=40:session_name}] \"#{=21:pane_title}\" "
    fileprivate static let managedTmuxStatusRightLength = "96"
    fileprivate static let managedTmuxStatusRight = "#{?@holy_usage_v1,#{E:@holy_usage_v1} · ,}%H:%M %d-%b-%y"
    private static let managedTmuxConfigBody = """
    # Holy Ghostty managed tmux server config.
    # This file is regenerated by the app and applies only to Holy's `tmux -L holy` server.
    set -g destroy-unattached off
    set -g mouse on
    set -g history-limit \(managedTmuxHistoryLimit)
    set -s escape-time 0
    set -g default-terminal "tmux-256color"
    set -g terminal-overrides "\(managedTmuxTerminalOverrides)"
    set -g terminal-features "\(managedTmuxTerminalFeatures)"
    set -g allow-passthrough on
    set -g set-clipboard on
    set -g status-left-length \(managedTmuxStatusLeftLength)
    set -g status-left '\(managedTmuxStatusLeft)'
    set -g status-right-length \(managedTmuxStatusRightLength)
    set -g status-right '\(managedTmuxStatusRight)'
    setw -g aggressive-resize on

    # Prefix: backtick instead of C-b. Press `` to type a literal backtick.
    unbind C-b
    set -g prefix `
    bind ` send-prefix

    # `<prefix> a` copies the entire pane history (full scrollback) to the
    # macOS clipboard — the "select everything" the terminal's own select-all
    # can't do while tmux owns the screen.
    bind a run-shell 'tmux capture-pane -pJ -S - -t "#{pane_id}" | pbcopy'
    """

    private static func metadataCommands(
        for launchSpec: HolySessionLaunchSpec,
        tmuxPrefix: [String],
        tmux: HolySessionTmuxSpec,
        sessionName: String,
        target: String
    ) -> [String] {
        guard tmux.createIfMissing else { return [] }

        let metadata: [(String, String)] = [
            ("@holy_title", launchSpec.resolvedTitle),
            ("@holy_runtime", launchSpec.runtime.rawValue),
            ("@holy_transport", launchSpec.transport.kind.rawValue),
            ("@holy_transport_target", launchSpec.transport.destinationDisplayName),
            ("@holy_session_name", sessionName),
            ("@holy_working_directory", launchSpec.workingDirectory?.holyTrimmed.nilIfEmpty ?? ""),
            ("@holy_objective", launchSpec.objective?.holyTrimmed.nilIfEmpty ?? ""),
            ("@holy_command", launchSpec.command?.holyTrimmed.nilIfEmpty ?? ""),
            ("@holy_task_title", launchSpec.task.map { $0.title.holyTrimmed.nilIfEmpty ?? "" } ?? ""),
            ("@holy_task_source", launchSpec.task?.sourceSummary ?? ""),
        ]

        return metadata.map { key, value in
            shellCommand(tmuxPrefix + ["set-option", "-q", "-t", target, key, value])
        }
    }

    private static func initialNoteCommands(
        for launchSpec: HolySessionLaunchSpec, tmuxPrefix: [String], target: String
    ) -> [String] {
        // Stamp only after creation, never on attach to an existing session:
        // a persisted launch spec must not overwrite a newer human note.
        guard let payload = HolyTmuxSessionMetadataPayload(launchSpec: launchSpec, includeTodayPin: false),
              let encodedNote = payload.encodedNote,
              let timestamp = payload.noteUpdatedAtMilliseconds else { return [] }
        return [("@holy_note_v1", encodedNote), ("@holy_note_updated_at_v1", String(timestamp))].map { key, value in
            shellCommand(tmuxPrefix + ["set-option", "-q", "-t", target, key, value])
        }
    }

    private static func shellCommand(_ arguments: [String]) -> String {
        arguments.map(posixQuote).joined(separator: " ")
    }

    private static func posixQuote(_ value: String) -> String {
        if value.isEmpty {
            return "''"
        }

        let escaped = value.replacingOccurrences(of: "'", with: "'\"'\"'")
        return "'\(escaped)'"
    }

    private static func sanitizedSessionComponent(_ value: String) -> String {
        let filtered = value
            .lowercased()
            .map { character -> Character in
                if character.isLetter || character.isNumber {
                    return character
                }

                return "-"
            }

        let collapsed = String(filtered)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")

        return String(collapsed.prefix(24))
    }

    private static func shouldDisableImplicitTmux(for launchSpec: HolySessionLaunchSpec) -> Bool {
        guard let tmux = launchSpec.tmux?.normalized,
              let sessionName = tmux.sessionName?.holyTrimmed.nilIfEmpty,
              HolyDiscoveredTmuxSession.isGeneratedHolyShellSessionName(sessionName) else {
            return false
        }

        guard launchSpec.runtime == .shell,
              launchSpec.transport.kind == .local,
              launchSpec.workspace == nil,
              launchSpec.task == nil,
              launchSpec.budget == nil,
              launchSpec.command?.holyTrimmed.nilIfEmpty == nil,
              launchSpec.initialInput?.holyTrimmed.nilIfEmpty == nil,
              launchSpec.objective?.holyTrimmed.nilIfEmpty == nil else {
            return false
        }

        guard launchSpec.resolvedTitle == "Shell" else {
            return false
        }

        return tmux.socketName?.holyTrimmed.nilIfEmpty == HolySessionTmuxSpec.defaultSocketName
    }
}

/// A create-only tmux invocation for headless restore. Run directly via
/// Process with a scrubbed TMUX environment; nothing here attaches.
struct HolyTmuxDetachedCreateCommand: Sendable, Equatable {
    let executablePath: String
    let arguments: [String]
}

struct HolyTmuxModelLabelUpdateCommand: Sendable, Equatable {
    let executableURL: URL
    let arguments: [String]
    var remoteSpec: HolySessionLaunchSpec?
    var remoteLabel: String?

    static func command(
        for launchSpec: HolySessionLaunchSpec,
        label: String?
    ) -> Self? {
        // Model metadata is advisory, but it still must target stored identity.
        // Never realize an incomplete spec here: doing so can invent a session
        // name and publish authoritative-looking state to the wrong target.
        guard let tmux = launchSpec.tmux?.normalized,
              let socketName = tmux.socketName?.holyTrimmed.nilIfEmpty,
              let sessionName = tmux.sessionName?.holyTrimmed.nilIfEmpty else {
            return nil
        }

        if launchSpec.transport.isRemote {
            guard let route = launchSpec.transport.sshDestination, HolyHostLinkLaunch.isValidDestination(route) else { return nil }
            return .init(executableURL: URL(fileURLWithPath: "/"), arguments: [], remoteSpec: launchSpec,
                         remoteLabel: sanitizedLabel(label))
        }

        let tmuxArguments = ["tmux", "-L", socketName]
        // `set-option -p` expects a pane target. The leading `=` disables
        // tmux's dangerous prefix matching; the trailing `:` resolves the
        // active pane only within that exact session.
        let exactPaneTarget = HolyTmuxCommandBuilder.exactSessionPaneTarget(sessionName)

        var commandScripts: [String] = []
        if socketName == HolySessionTmuxSpec.defaultSocketName {
            commandScripts.append(shellCommand(tmuxArguments + [
                "set-option", "-gq", "status-left-length",
                HolyTmuxCommandBuilder.managedTmuxStatusLeftLength,
            ]))
            commandScripts.append(shellCommand(tmuxArguments + [
                "set-option", "-gq", "status-left",
                HolyTmuxCommandBuilder.managedTmuxStatusLeft,
            ]))
            commandScripts.append(shellCommand(tmuxArguments + [
                "set-option", "-gq", "status-right-length",
                HolyTmuxCommandBuilder.managedTmuxStatusRightLength,
            ]))
            commandScripts.append(shellCommand(tmuxArguments + [
                "set-option", "-gq", "status-right",
                HolyTmuxCommandBuilder.managedTmuxStatusRight,
            ]))
        }

        if let label = sanitizedLabel(label) {
            commandScripts.append(shellCommand(tmuxArguments + [
                "set-option", "-p", "-t", exactPaneTarget,
                "@holy_model_label", label,
            ]))
            commandScripts.append(shellCommand(tmuxArguments + [
                "set-option", "-p", "-t", exactPaneTarget,
                "@holy_model_source", "app",
            ]))
        } else {
            let sourceCommand = shellCommand(tmuxArguments + [
                "show-options", "-pqv", "-t", exactPaneTarget,
                "@holy_model_source",
            ])
            let clearLabelCommand = shellCommand(tmuxArguments + [
                "set-option", "-pu", "-t", exactPaneTarget,
                "@holy_model_label",
            ])
            let clearSourceCommand = shellCommand(tmuxArguments + [
                "set-option", "-pu", "-t", exactPaneTarget,
                "@holy_model_source",
            ])
            commandScripts.append(
                "if [ \"$(\(sourceCommand))\" != 'claude' ]; then "
                    + "\(clearLabelCommand); \(clearSourceCommand); fi"
            )
        }

        let tmuxScript = commandScripts.joined(separator: "; ")
        return .init(
            executableURL: URL(fileURLWithPath: "/bin/zsh"),
            arguments: [
                "-lc",
                "unset TMUX TMUX_PANE TMUX_TMPDIR; \(tmuxScript)",
            ]
        )
    }

    func deliver(timeout: TimeInterval = 10) async throws -> Bool {
        guard let spec = remoteSpec else {
            return await Task.detached(priority: .utility) { run(timeout: timeout) }.value
        }
        let target = try await HolyHostLinkOperationsAdapter.target(spec)
        var arguments = target.arguments
        arguments["label"] = remoteLabel ?? ""
        let key = try HolyHostLinkOperationsAdapter.key(route: target.route, kind: .modelLabel, target: target.arguments)
        let result = try await HolyHostLinkOperationsAdapter.mutate(route: target.route,
            operation: .init(kind: .modelLabel, arguments: arguments, budgetMilliseconds: Int(timeout * 1000)), key: key)
        return ["applied", "preserved_provider_label"].contains(result.values["status"] ?? "")
    }

    @discardableResult
    func run(timeout: TimeInterval = 10) -> Bool {
        guard remoteSpec == nil else { return false }
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardOutput = Pipe()
        process.standardError = Pipe()

        do {
            try process.run()
            let deadline = Date().addingTimeInterval(timeout)
            while process.isRunning, Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            guard !process.isRunning else {
                process.terminate()
                let terminationDeadline = Date().addingTimeInterval(0.5)
                while process.isRunning, Date() < terminationDeadline {
                    Thread.sleep(forTimeInterval: 0.025)
                }
                if process.isRunning {
                    _ = Darwin.kill(process.processIdentifier, SIGKILL)
                }
                return false
            }
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    private static func sanitizedLabel(_ label: String?) -> String? {
        guard let label = label?.holyTrimmed.nilIfEmpty else { return nil }

        let scalars = label.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar)
                && scalar != "#"
        }
        let clean = String(String.UnicodeScalarView(scalars)).holyTrimmed
        return clean.isEmpty ? nil : String(clean.prefix(64))
    }

    private static func shellCommand(_ arguments: [String]) -> String {
        arguments.map(posixQuote).joined(separator: " ")
    }

    private static func posixQuote(_ value: String) -> String {
        if value.isEmpty { return "''" }
        return "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
    }
}

private extension String {
    var holyTrimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

#if DEBUG
extension HolyTmuxCommandBuilder {
    static func remoteLaunchWrapperForTesting(
        destination: String,
        sessionKey: String = "test-session",
        localScript: String
    ) throws -> String {
        try remoteLaunchWrapper(
            destination: destination,
            sessionKey: sessionKey,
            localScript: localScript
        )
    }

    static var managedTmuxStatusRightForTesting: String {
        managedTmuxStatusRight
    }

    static var managedTmuxStatusLeftForTesting: String {
        managedTmuxStatusLeft
    }
}
#endif
