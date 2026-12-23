import Foundation
import Darwin
import GhosttyKit

enum HolyTmuxCommandBuilder {
    /// Keep embedded programs on one physical config line, including indentation.
    static func tmuxSourceWord(_ value: String) -> String {
        var bytes: [UInt8] = [34]
        for byte in value.utf8 {
            switch byte {
            case 92, 34, 36, 126: bytes += [92, byte]
            case 10: bytes += [92, 110]
            case 9: bytes += [92, 116]
            case 13: bytes += [92, 114]
            case 0..<32, 127:
                bytes += [92, 48 + byte / 64, 48 + (byte / 8) % 8, 48 + byte % 8]
            default: bytes.append(byte)
            }
        }
        bytes.append(34)
        return String(decoding: bytes, as: UTF8.self)
    }

    static func tmuxSourceCommand(tmuxPrefix: [String], startServer: Bool = false, command: [String]) -> String {
        let sourceLine = command.map(tmuxSourceWord).joined(separator: " ")
        let client = tmuxPrefix + (startServer ? ["start-server", ";", "source-file", "-"] : ["source-file", "-"])
        return "printf '%s\\n' \(posixQuote(sourceLine)) | \(shellCommand(client))"
    }

    /// A saved launch describes the worker, but does not authorize recreating
    /// it or resubmitting its prompt. Only explicit creation/Restore uses the
    /// original creation spec. Reconnect and workspace loading use this copy.
    static func attachmentLaunchSpec(_ launchSpec: HolySessionLaunchSpec) -> HolySessionLaunchSpec {
        guard launchSpec.tmux != nil else { return launchSpec }
        var copy = launchSpec
        copy.tmux?.createIfMissing = false
        copy.initialInput = nil
        return copy
    }

    static func realizedLaunchSpec(_ launchSpec: HolySessionLaunchSpec) -> HolySessionLaunchSpec {
        var copy = launchSpec
        copy.transport = copy.transport.normalized

        var tmux = copy.tmux?.normalized
        if tmux?.sessionName == nil, tmux != nil {
            tmux?.sessionName = suggestedSessionName(for: copy)
        }
        copy.tmux = tmux
        return copy
    }

    static func surfaceConfiguration(for launchSpec: HolySessionLaunchSpec, viewerID: UUID? = nil,
                                     panePool: HolySSHPanePool = .shared,
                                     isTesting: Bool = HolyRestoreTestIsolation.isTesting) -> Ghostty.SurfaceConfiguration {
        let realizedLaunchSpec = realizedLaunchSpec(launchSpec)

        var config = Ghostty.SurfaceConfiguration()
        config.workingDirectory = realizedLaunchSpec.transport.isRemote ? nil : realizedLaunchSpec.workingDirectory
        config.waitAfterCommand = false
        config.environmentVariables = sanitizedEnvironment(realizedLaunchSpec.environment)
        if isTesting, !realizedLaunchSpec.transport.isRemote,
           let tmux = realizedLaunchSpec.tmux,
           [nil, "default", HolySessionTmuxSpec.defaultSocketName].contains(tmux.socketName) {
            config.command = "printf '%s\\n' 'Test surface refused: production tmux socket is forbidden under XCTest.' >&2; exit 1"
            config.initialInput = nil
            return config
        }
        config.command = command(for: realizedLaunchSpec, viewerID: viewerID, panePool: panePool)
        config.initialInput = realizedLaunchSpec.tmux == nil ? realizedLaunchSpec.initialInput : nil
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

    static func command(for launchSpec: HolySessionLaunchSpec, viewerID: UUID? = nil,
                        panePool: HolySSHPanePool = .shared) -> String? {
        launchScript(for: launchSpec, viewerID: viewerID, panePool: panePool)
    }

    /// Create-only variant for the crash-restore engine: identical tmux
    /// create/metadata/ownership script, no attach, no surface. Deliberately
    /// never realizes the spec: restore must target the exact persisted
    /// identity, not a synthesized one. Local transport only (restore v1).
    static func detachedCreateCommand(
        for launchSpec: HolySessionLaunchSpec,
        isTesting: Bool = HolyRestoreTestIsolation.isTesting
    ) -> HolyTmuxDetachedCreateCommand? {
        guard !launchSpec.transport.normalized.isRemote,
              let tmux = launchSpec.tmux?.normalized,
              tmux.createIfMissing,
              let localScript = localLaunchScript(for: launchSpec, attach: false, isTesting: isTesting) else {
            return nil
        }

        return .init(
            executablePath: "/bin/zsh",
            arguments: ["-lc", "unset TMUX TMUX_PANE TMUX_TMPDIR; \(localScript)"]
        )
    }

    private static func launchScript(for launchSpec: HolySessionLaunchSpec, viewerID: UUID?, panePool: HolySSHPanePool) -> String? {
        if launchSpec.transport.isRemote, let tmux = launchSpec.tmux {
            guard !tmux.createIfMissing, tmux.pendingCreateID == nil,
                  let identity = tmux.observedIdentity,
                  identity.socket == (tmux.socketName ?? "default"),
                  let destination = launchSpec.transport.sshDestination?.holyTrimmed.nilIfEmpty else {
                return "printf '%s\\n' 'Remote session identity must be prepared before attachment' >&2; exit 1"
            }
            do {
                let wrapper = try panePool.command(route: destination,
                    identity: identity, viewer: viewerID ?? UUID())
                return wrapper
            } catch {
                return "printf '%s\\n' \(posixQuote("Remote pane could not start: \(error)")) >&2; exit 1"
            }
        }
        guard let localScript = localLaunchScript(for: launchSpec, attach: true) else {
            if launchSpec.runtime == .antigravity {
                return "printf '%s\\n' 'Antigravity requires a managed tmux session identity.' >&2; exit 1"
            }
            return launchSpec.command?.holyTrimmed.nilIfEmpty
        }
        return shellCommand(["zsh", "-lc", localScript])
    }

    /// tmux resolves a bare `-t name` by exact match, then by prefix, then by
    /// pattern: with only `lane-2` alive, `has-session -t lane` succeeds and
    /// `attach -t lane` joins lane-2. Measured on tmux 3.7c with a throwaway
    /// socket: the leading `=` forces an exact session match,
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
        attach: Bool,
        isTesting: Bool = HolyRestoreTestIsolation.isTesting
    ) -> String? {
        guard let tmux = launchSpec.tmux?.normalized,
              let sessionName = tmux.sessionName?.holyTrimmed.nilIfEmpty else {
            return nil
        }
        let sessionTarget = exactSessionTarget(sessionName)
        let paneTarget = exactSessionPaneTarget(sessionName)

        let usesManagedServer = tmux.createIfMissing && tmux.socketName == HolySessionTmuxSpec.defaultSocketName
        let configPath = usesManagedServer || isTesting ? managedTmuxConfigPath() : nil
        let tmuxPrefix = tmuxPrefixArguments(for: tmux, configPath: configPath)
        // Tests never reach launchd: the job is the operator's live server.
        let serverPlistPath = usesManagedServer && !isTesting
            ? configPath.flatMap(HolyManagedTmuxServer.writePropertyList(configPath:)) : nil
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

            var createArguments = ["new-session", "-d", "-s", sessionName]
            if let workingDirectory = launchSpec.workingDirectory?.holyTrimmed.nilIfEmpty {
                createArguments += ["-c", workingDirectory]
            }
            for key in HolyRuntimeRegistry.sessionIdentityEnvironmentKeys {
                createArguments += ["-e", "\(key)="]
            }
            createArguments.append(bootstrapCommand)

            let hasSessionArguments = tmuxPrefix + ["has-session", "-t", sessionTarget]
            var createCommands = [tmuxSourceCommand(tmuxPrefix: tmuxPrefix, startServer: true, command: createArguments)]
            var ensureServerCommand = ""
            if let serverPlistPath {
                ensureServerCommand = HolyManagedTmuxServer.ensureServerRunningCommand(
                    tmuxPrefix: tmuxPrefix, plistPath: serverPlistPath
                ) + "; "
                createCommands.append(shellCommand(tmuxPrefix + HolyManagedTmuxServer.exitWithLastSessionArguments))
            }
            createCommands += initialNoteCommands(
                for: launchSpec, tmuxPrefix: tmuxPrefix, target: paneTarget
            )
            lines.append("holy_created_session=0")
            createCommands.append("holy_created_session=1")
            let ensureSessionCommand = "\(shellCommand(hasSessionArguments)) 2>/dev/null || { "
                + ensureServerCommand + "ulimit -n 65536 2>/dev/null || ulimit -n 10240 2>/dev/null || true; "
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
        let mirrorCommand = HolyHostStateMirror.command(
            tmuxPrefix: tmuxPrefix, target: paneTarget, databasePath: databasePath
        ) + " || true"
        // A new pane hydrates before its runtime starts. Only existing sessions
        // need the outer sync; do not run the journal twice at birth.
        lines.append(tmux.createIfMissing
            ? "if [ \"$holy_created_session\" = 0 ]; then \(mirrorCommand); fi"
            : mirrorCommand)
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

    static func paneBootstrapCommand(for launchSpec: HolySessionLaunchSpec) -> String {
        bootstrapCommand(for: launchSpec)
    }

    private static func bootstrapCommand(for launchSpec: HolySessionLaunchSpec) -> String {
        let shellScript: String
        if let command = launchSpec.command?.holyTrimmed.nilIfEmpty {
            var after = "; holy_status=$?; "
            if let attempt = launchSpec.restoreAttempt {
                after += "tmux set-option -pq -t \"$TMUX_PANE\" @holy_restore_exit_v1 \"\(attempt.id.uuidString)|$holy_status\"; "
            }
            after += "if [ \"$holy_status\" -ne 0 ]; then printf '\\n[holy] command exited with status %s; keeping shell open in %s\\n' \"$holy_status\" \"$PWD\"; fi"
            if launchSpec.runtime == .antigravity {
                shellScript = HolyAntigravityLaunch.paneCommand(command: command, directory: launchSpec.workingDirectory)
                    + after + "; exec ${SHELL:-/bin/zsh} -l"
            } else if launchSpec.runtime == .claude {
                shellScript = "\(command)\(after); \(clearClaudeOwnedModelLabelCommand); exec ${SHELL:-/bin/zsh} -l"
            } else {
                shellScript = "\(command)\(after); exec ${SHELL:-/bin/zsh} -l"
            }
        } else {
            shellScript = "exec ${SHELL:-/bin/zsh} -l"
        }

        // The new pane can execute before new-session returns to its parent.
        // Stamp ownership and restore durable registers inside the pane before
        // starting the provider, so its SessionStart hook cannot miss ownership.
        let databasePath = launchSpec.transport.isRemote ? "" : HolyDatabasePaths.databaseURL.path
        var preamble = [
            "unset " + HolyRuntimeRegistry.sessionIdentityEnvironmentKeys.joined(separator: " "),
            "tmux set-option -pq -t \"$TMUX_PANE\" @holy_agent_state_owner_v1 holy || exit 1",
            "tmux set-option -pq -t \"$TMUX_PANE\" @holy_runtime \(posixQuote(launchSpec.runtime.rawValue)) || exit 1",
        ]
        if let attempt = launchSpec.restoreAttempt {
            preamble.append("tmux set-option -pq -t \"$TMUX_PANE\" @holy_restore_attempt_v1 \(posixQuote(attempt.id.uuidString)) || exit 1")
        }
        if HolyRestoreTestIsolation.isTesting, let run = ProcessInfo.processInfo.environment["HOLY_TEST_RUN_ID"] {
            preamble.append("tmux set-option -pq -t \"$TMUX_PANE\" @holy_test_run \(posixQuote(run)) || exit 1")
        }
        if !databasePath.isEmpty {
            preamble.append("tmux set-option -q -t \"$TMUX_PANE\" @holy_host_state_db_v1 \(posixQuote(databasePath)) || exit 1")
        }
        // Best effort for the same reason as the launch script's mirror: a
        // pane that exits here takes its session with it, which is how four
        // restored rows reported "can't find session" on 2026-10-15.
        preamble.append(HolyHostStateMirror.command(
            tmuxPrefix: ["tmux"], databasePath: databasePath
        ) + " || true")
        if let initialInput = launchSpec.initialInput, !initialInput.isEmpty {
            preamble.append("tmux send-keys -l -t \"$TMUX_PANE\" -- \(posixQuote(initialInput))")
        }
        return "sh -lc \(posixQuote((preamble + [shellScript]).joined(separator: "; ")))"
    }

    private static let clearClaudeOwnedModelLabelCommand = """
    if [ -n "${TMUX_PANE:-}" ] && command -v tmux >/dev/null 2>&1; then tmux if-shell -F -t "$TMUX_PANE" '#{==:#{@holy_model_source},claude}' "set-option -pu -t '$TMUX_PANE' @holy_model_label ; set-option -pu -t '$TMUX_PANE' @holy_model_source" 2>/dev/null || true; fi
    """

    private static func sanitizedEnvironment(_ environment: [String: String]) -> [String: String] {
        var sanitized = environment
        for key in inheritedDirenvStateKeys + HolyRuntimeRegistry.sessionIdentityEnvironmentKeys {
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
        configPath: String?
    ) -> [String] {
        var arguments = ["tmux"]
        if let socketName = tmux.socketName?.holyTrimmed.nilIfEmpty {
            arguments += HolyTmuxSource.arguments(socketName)
        }
        if let configPath {
            arguments += ["-f", configPath]
        }
        return arguments
    }

    static func managedServerConfigurationCommands(tmuxPrefix: [String]) -> [String] {
        let optionCommands = [
            ["set-option", "-gq", "destroy-unattached", "off"],
            ["set-option", "-gq", "prefix", "`"],
            ["set-option", "-gq", "mouse", "on"],
            ["set-option", "-gq", "window-size", "latest"],
            ["set-option", "-gq", "focus-events", "on"],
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
            // unsetting only index 0 of an array option deletes the index,
            // a blank first status line: instead of restoring the default.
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
    // Leave session/title identity in metadata and the roster. The bar keeps
    // window navigation, provider usage and the clock. The existing probe
    // publishes measured full/compact widths; tiny windows explicitly elide
    // detail for every provider instead of clipping the final provider away.
    fileprivate static let managedTmuxStatusLeftLength = "0"
    fileprivate static let managedTmuxStatusLeft = ""
    fileprivate static let managedTmuxStatusRightLength = "512"
    fileprivate static let managedTmuxStatusRight = "#{?@holy_usage_compact_v1,"
        + "#{?#{e|>=:#{client_width},#{@holy_usage_full_width_v1}},#{E:@holy_usage_v1} · %H:%M %d-%b-%y,"
        + "#{?#{e|>=:#{client_width},#{@holy_usage_compact_width_v1}},"
        + "#{E:@holy_usage_compact_v1},#{E:@holy_usage_tiny_v1}} · %H:%M},"
        + "#{?@holy_usage_v1,#{E:@holy_usage_v1} · ,}%H:%M %d-%b-%y}"
    private static var managedTmuxConfigBody: String {
        get throws { try HolyHostLinkLaunch.bundledProgram("holy_managed_tmux", extension: "conf") }
    }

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
        // a persisted launch spec must not overwrite a newer human note, Lead toggle or parent Lead.
        guard let payload = HolyTmuxSessionMetadataPayload(launchSpec: launchSpec, includeTodayPin: false) else {
            return []
        }
        var pairs: [(String, String)] = []
        if let encodedNote = payload.encodedNote,
           let timestamp = payload.noteUpdatedAtMilliseconds {
            pairs += [("@holy_note_v1", encodedNote), ("@holy_note_updated_at_v1", String(timestamp))]
        }
        if let lead = payload.lead,
           let timestamp = payload.leadUpdatedAtMilliseconds {
            pairs += [("@holy_lead_v1", lead ? "1" : "0"), ("@holy_lead_updated_at_v1", String(timestamp))]
        }
        if let parentLead = payload.parentLead,
           let timestamp = payload.parentLeadUpdatedAtMilliseconds {
            pairs += [("@holy_parent_lead_v1", parentLead), ("@holy_parent_lead_updated_at_v1", String(timestamp))]
        }
        return pairs.map { key, value in
            shellCommand(tmuxPrefix + ["set-option", "-q", "-t", target, key, value])
        }
    }

    fileprivate static func shellCommand(_ arguments: [String]) -> String {
        arguments.map(posixQuote).joined(separator: " ")
    }

    fileprivate static func posixQuote(_ value: String) -> String {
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
}

/// Hosts the managed `-L holy` server in its own user launchd job. A server
/// forked by Holy joins the app's coalition, and a Dock Force Quit kills that
/// whole coalition: the server and every agent in it. A launchd job gets a
/// coalition of its own (measured with proc_pidinfo: server and panes share
/// the job's coalition ids, never the app's).
enum HolyManagedTmuxServer {
    static let label = "org.holyghostty.tmux"

    /// `-D` also turns exit-empty off, but the supervisor reads a live server
    /// as proof that sessions exist. Restoring the default once a session
    /// exists keeps the server exiting with its last one.
    static let exitWithLastSessionArguments = ["set-option", "-s", "exit-empty", "on"]

    static func propertyList(configPath: String) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": label,
            "ProgramArguments": [
                "/bin/zsh", "-lc",
                "unset TMUX TMUX_PANE TMUX_TMPDIR; ulimit -n 65536 2>/dev/null || ulimit -n 10240 2>/dev/null || true; exec tmux -L \(HolySessionTmuxSpec.defaultSocketName) -f \"$1\" -D",
                "holy-tmux-server", configPath,
            ],
            "RunAtLoad": false,
            "KeepAlive": false,
            "ProcessType": "Interactive",
            "SoftResourceLimits": ["NumberOfFiles": 65_536],
        ], format: .xml, options: 0)
    }

    /// Written beside the managed config; nil leaves the plain launch path.
    static func writePropertyList(configPath: String) -> String? {
        let url = URL(fileURLWithPath: configPath).deletingLastPathComponent()
            .appendingPathComponent(label + ".plist")
        do {
            try propertyList(configPath: configPath).write(to: url, options: .atomic)
        } catch {
            return nil
        }
        return url.path
    }

    /// A server that answers is never touched. Otherwise unload the cached
    /// definition before loading the current plist and starting the job.
    /// The launchctl calls may fail (already
    /// loaded by a concurrent launch, or no GUI domain); `new-session` follows
    /// either way and starts a server itself if none appeared.
    static func ensureServerRunningCommand(tmuxPrefix: [String], plistPath: String) -> String {
        let probe = HolyTmuxCommandBuilder.shellCommand(tmuxPrefix + ["display-message", "-p", "#{pid}"])
            + " >/dev/null 2>&1"
        return "\(probe) || { holy_domain=\"gui/$(id -u)\"; "
            + "launchctl bootout \"$holy_domain/\(label)\" >/dev/null 2>&1 || true; "
            + "launchctl bootstrap \"$holy_domain\" \(HolyTmuxCommandBuilder.posixQuote(plistPath)) >/dev/null 2>&1 || true; "
            + "launchctl kickstart \"$holy_domain/\(label)\" >/dev/null 2>&1 || true; "
            + "for _ in {1..25}; do \(probe) && break; sleep 0.02; done; }"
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

        let tmuxArguments = ["tmux"] + HolyTmuxSource.arguments(socketName)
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

        var modelCommands: [String] = []
        if let label = sanitizedLabel(label) {
            modelCommands.append(shellCommand([
                "set-option", "-p", "-t", exactPaneTarget,
                "@holy_model_label", label,
            ]))
            modelCommands.append(shellCommand([
                "set-option", "-p", "-t", exactPaneTarget,
                "@holy_model_source", "app",
            ]))
        } else {
            let clearLabelCommand = shellCommand([
                "set-option", "-pu", "-t", exactPaneTarget,
                "@holy_model_label",
            ])
            let clearSourceCommand = shellCommand([
                "set-option", "-pu", "-t", exactPaneTarget,
                "@holy_model_source",
            ])
            modelCommands += [clearLabelCommand, clearSourceCommand]
        }
        // Native model evidence owns its label on both transports. Checking
        // and writing in tmux prevents an app poll racing a native update.
        commandScripts.append(shellCommand(tmuxArguments + [
            "if-shell", "-F", "-t", exactPaneTarget,
            "#{||:#{==:#{@holy_model_source},},#{==:#{@holy_model_source},app}}",
            modelCommands.joined(separator: "; "),
        ]))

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
    static var managedTmuxStatusRightForTesting: String {
        managedTmuxStatusRight
    }

    static var managedTmuxStatusLeftForTesting: String {
        managedTmuxStatusLeft
    }

    static var managedTmuxStatusLeftLengthForTesting: String {
        managedTmuxStatusLeftLength
    }
}
#endif
