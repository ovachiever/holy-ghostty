import Foundation

enum HolyAgentStateBridgeError: Error, Equatable, LocalizedError {
    case malformedHooksContainer
    case malformedHookGroups(String)
    case malformedHookHandlers(String)

    var errorDescription: String? {
        switch self {
        case .malformedHooksContainer:
            "The hooks configuration is not a JSON object"
        case let .malformedHookGroups(event):
            "The hook groups for \(event) are malformed"
        case let .malformedHookHandlers(event):
            "A hook group for \(event) has malformed handlers"
        }
    }
}

/// Pure generators for the harness side of Holy's agent-state protocol.
///
/// The merge functions do not write user files and never touch Codex's hook
/// trust records. A UI integration can preview and explicitly write the
/// returned configuration while letting Codex perform its normal trust flow.
enum HolyAgentStateBridge {
    /// Generation ownership is deliberately separate from the v1 wire
    /// protocol. Bumping it lets the installer replace an older Holy-owned
    /// helper/plugin without treating a modified current generation as ours.
    ///
    /// Generations 8 and 9 changed only the helper's body. In 8, a working
    /// report that is not a prompt is progress and renews the claim. In 9,
    /// the lifecycle register is written by tmux's compare-and-set, so a
    /// hook can no longer replace a value committed after it last read the
    /// register; 8 did not pass independent review. Hook commands, the
    /// Codex notify adapter and the wire format are byte-for-byte what
    /// generation 7 installed. Generation 10 adds native ownership admission
    /// and bounded stdin metadata; its changed Codex handlers require native
    /// approval again. Generation 11 preserves Antigravity model publication
    /// and admits ended root conversation handover atomically. The installer
    /// never edits the native approval store. Generation 12 admits Shoggoth
    /// process ownership and its explicit exit/fork lifecycle. Generation 13
    /// adds the owned Antigravity adapter and guarded schedule metadata.
    /// Generation 14 guarantees `/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin` on `PATH` inside `agent-state-hook.sh` under GUI `launchd`.
    /// Generation 15 admits native Manna workers before Holy metadata exists.
    /// Generation 16 routes Codex daemon callbacks to their unique live client pane.
    /// Generation 17 replaces the OpenCode v1 plugin with a v2 one and admits OpenCode process ownership.
    /// Generation 18 isolates OpenCode root sessions and routes shared-service callbacks to foreground clients.
    /// Generation 19 skips dead OpenCode routing sockets, admits proven shell wrappers, and renews tool progress.
    /// Generation 20 makes admission observational and preserves arbitrary Codex notifiers.
    /// Generation 21 adds observational Droid, Cursor CLI and Amp adapters.
    /// Generation 22 preserves live root ownership across unrelated completion callbacks.
    static let generationVersion = 22
    /// Release-scoped capability input for readiness diagnostics.
    /// These describe evidence paths, not installation/trust or field health.
    static var nativeCapabilities: [[String: Any]] { [
        ["runtime": "claude", "executable": "claude", "eventSource": "claude", "release": "2.1.337",
         "identity": "native-session-id-and-process-incarnation", "model": "native-status-line",
         "events": ["SessionStart", "UserPromptSubmit", "Notification:permission_prompt", "PostToolUse",
                    "PostToolUseFailure", "PermissionDenied", "Stop", "StopFailure", "SessionEnd"],
         "derivations": ["Stop-as-finished-until-continuation", "tool-failure-is-progress-not-turn-failure"],
         "unavailable": ["committed-AskUserQuestion-display", "general-user-interruption", "permission-answer-correlation"],
         "requiresCommandHashApproval": false],
        ["runtime": "codex", "executable": "codex", "eventSource": "codex", "release": "0.157.1",
         "identity": "native-session-id-and-process-incarnation", "model": "native-session-start-and-user-prompt-model",
         "events": ["SessionStart", "UserPromptSubmit", "PostToolUse",
                    "Interrupt", "SessionEnd", "notify:agent-turn-complete"],
         "derivations": ["model-at-last-native-selection-event"],
         "unavailable": ["committed-question-or-permission-display", "final-turn-failure", "idle-model-selection-before-next-request"],
         "requiresCommandHashApproval": true],
        ["runtime": "antigravity", "executable": "agy", "eventSource": "gemini", "release": "1.5.26",
         "identity": "native-session-id-and-process-incarnation", "model": "native-PreInvocation-modelName",
         "events": ["SessionStart", "PreInvocation", "PreToolUse", "PostToolUse", "Stop"],
         "derivations": ["PreInvocation-as-prompt", "Stop-as-finished-until-continuation"],
         "unavailable": ["committed-question-or-permission-display", "native-session-end"],
         "integrationOwner": "holy-ghostty", "requiresCommandHashApproval": false],
        ["runtime": "droid", "executable": "droid", "eventSource": "droid", "release": "1.38.0",
         "identity": "native-session-id-and-process-incarnation", "model": "unavailable",
         "events": ["SessionStart", "PreToolUse", "PostToolUse", "Stop", "SessionEnd"],
         "derivations": ["Stop-as-finished-until-continuation"],
         "unavailable": ["committed-question-or-permission-display", "prompt-submission"],
         "requiresCommandHashApproval": false],
        ["runtime": "cursor", "executable": "cursor-agent", "eventSource": "cursor", "release": "2026.12.15",
         "identity": "native-session-id-and-process-incarnation", "model": "unavailable",
         "events": ["sessionStart", "beforeSubmitPrompt", "preToolUse", "afterFileEdit", "afterShellExecution", "stop"],
         "derivations": ["stop-as-finished-until-continuation"],
         "unavailable": ["committed-question-or-permission-display", "native-session-end"],
         "requiresCommandHashApproval": false],
        ["runtime": "amp", "executable": "amp", "eventSource": "amp", "release": "2026-12-19",
         "identity": "native-thread-id-and-process-incarnation", "model": "unavailable",
         "events": ["session.start", "agent.start", "tool.call", "tool.result", "agent.end"],
         "derivations": [],
         "unavailable": ["committed-question-or-permission-display", "native-session-end", "server-tool-progress"],
         "requiresCommandHashApproval": false],
        // Shared-service events require one verified foreground client; ambiguous panes are refused.
        ["runtime": "opencode", "executable": "opencode", "eventSource": "opencode", "release": "2.5.1",
         "identity": "native-session-id-and-process-incarnation", "model": "native-session-context-model",
         "events": ["session.prompt", "session.context", "tool.execute.after", "session.created", "session.execution.started",
                    "session.execution.succeeded", "session.execution.failed", "session.execution.interrupted",
                    "session.deleted", "permission.asked", "permission.replied",
                    "form.created", "form.replied", "form.cancelled"],
         "derivations": ["opened-conversation-from-private-client-arguments"],
         "unavailable": ["idle-model-selection-before-next-request", "native-session-end"],
         "requiresCommandHashApproval": false],
        ["runtime": "shoggoth", "executable": "holy-shoggoth", "eventSource": "shoggoth", "release": "bundled CLI",
         "identity": "native-session-id-and-process-incarnation", "model": "backend-model-and-frame",
         "events": ["prompt", "turn-complete", "exit"], "derivations": [],
         "unavailable": ["backend-authentication-and-live-events"], "requiresCommandHashApproval": false],
    ] }
    static let openCodePluginFileName = "holy-agent-state.ts"
    static let ampPluginOwnershipMarkerPrefix = "// holy-ghostty-amp-state-plugin v"
    static let codexNotifyAdapterFileName = "holy-codex-turn-complete.py"
    static let helperOwnershipMarkerPrefix =
        "# Generated by Holy Ghostty. Owner: com.holyghostty.agent-state.v"
    static let openCodePluginOwnershipMarkerPrefix =
        "// Generated by Holy Ghostty. Owner: com.holyghostty.agent-state.v"
    static let codexNotifyAdapterOwnershipMarkerPrefix =
        "# Generated by Holy Ghostty. Owner: com.holyghostty.codex-notify.v"
    static let codexNotifyConfigurationMarkerPrefix =
        "# Generated by Holy Ghostty. Owner: com.holyghostty.codex-notify-config.v"
    static let openCodePluginOwnershipMarker =
        "\(openCodePluginOwnershipMarkerPrefix)\(generationVersion)"
    static let helperOwnershipMarker =
        "\(helperOwnershipMarkerPrefix)\(generationVersion)"
    static let codexNotifyAdapterOwnershipMarker =
        "\(codexNotifyAdapterOwnershipMarkerPrefix)\(generationVersion)"
    static let codexNotifyConfigurationMarker =
        "\(codexNotifyConfigurationMarkerPrefix)\(generationVersion)"
    private static let legacyHelperOwnershipMarker =
        "# Generated by Holy Ghostty. Publishes lifecycle metadata only; never reads hook stdin."

    /// Merge supported Claude lifecycle hooks while retaining every unrelated
    /// setting, group, and handler. Only commands invoking this exact helper
    /// path with Holy's controlled metadata shape are considered owned.
    static func mergingClaudeSettings(
        _ settings: [String: Any],
        helperURL: URL
    ) throws -> [String: Any] {
        try mergingHooks(
            into: settings,
            source: HolyAgentStateSource.claude,
            helperURL: helperURL,
            specifications: claudeHookSpecifications
        )
    }

    /// Merge the stable Codex hook events. This intentionally returns only a
    /// hooks.json value: it does not read or mutate config.toml hook trust.
    static func mergingCodexHooks(
        _ hooksJSON: [String: Any],
        helperURL: URL
    ) throws -> [String: Any] {
        try mergingHooks(
            into: hooksJSON,
            source: HolyAgentStateSource.codex,
            helperURL: helperURL,
            specifications: codexHookSpecifications
        )
    }

    static func mergingDroidSettings(_ settings: [String: Any], helperURL: URL, removing: Bool = false) throws -> [String: Any] {
        try mergingHooks(into: settings, source: "droid", helperURL: helperURL,
                         specifications: removing ? [] : droidHookSpecifications)
    }

    /// Cursor uses flat handlers and executes them from ~/.cursor, so all
    /// commands use the quoted absolute helper path, never a relative script.
    static func mergingCursorHooks(_ root: [String: Any], helperURL: URL, removing: Bool = false) throws -> [String: Any] {
        var result = root
        if let version = root["version"],
           !((version as? NSNumber) == 1 && (version as? NSNumber).map { String(cString: $0.objCType) != "c" } == true) {
            throw HolyAgentStateBridgeError.malformedHookGroups("Unsupported Cursor hooks version")
        }
        guard root["hooks"] == nil || root["hooks"] is [String: Any] else {
            throw HolyAgentStateBridgeError.malformedHooksContainer
        }
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        let desired = Dictionary(grouping: cursorHookSpecifications, by: \.event)
        for event in Set(hooks.keys).union(desired.keys) {
            guard hooks[event] == nil || hooks[event] is [[String: Any]] else {
                throw HolyAgentStateBridgeError.malformedHookHandlers(event)
            }
            let existing = hooks[event] as? [[String: Any]] ?? []
            var retained: [[String: Any]] = []
            var insertion: Int?
            for handler in existing {
                if let command = handler["command"] as? String,
                   isOwnedHookCommand(command, helperURL: helperURL, source: "cursor") {
                    if insertion == nil { insertion = retained.count }
                } else { retained.append(handler) }
            }
            let wanted: [[String: Any]] = removing ? [] : (desired[event] ?? []).map {
                ["command": hookCommand(helperURL: helperURL, source: "cursor", lifecycle: $0.lifecycle, reasonCode: $0.reasonCode)]
            }
            retained.insert(contentsOf: wanted, at: insertion ?? retained.count)
            if retained.isEmpty { hooks.removeValue(forKey: event) } else { hooks[event] = retained }
        }
        if hooks.isEmpty { result.removeValue(forKey: "hooks") } else { result["hooks"] = hooks }
        if !removing { result["version"] = 1 }
        return result
    }

    static func isOwnedAmpPlugin(_ contents: String, helperURL: URL) -> Bool {
        contents == ampPlugin(helperURL: helperURL)
            || alternateHelperURL(for: helperURL).map { contents == ampPlugin(helperURL: $0) } == true
            || isPriorGenerationMarker(in: contents, lineIndex: 0, markerPrefix: ampPluginOwnershipMarkerPrefix)
    }

    static func ampPlugin(helperURL: URL) -> String {
        let helper = pythonStringLiteral(helperURL.path)
        return #"""
        \#(ampPluginOwnershipMarkerPrefix)\#(generationVersion)
        import type { PluginAPI } from '@ampcode/plugin'
        import { spawn } from 'node:child_process'

        export const description = 'Publishes Holy Ghostty terminal lifecycle state for Amp threads'

        const helper = \#(helper)
        export default function (amp: PluginAPI) {
          let root: string | undefined
          function publish(id: string, state: string, reason: string) {
            if (id !== root || !/^T-[A-Za-z0-9._:/-]{1,126}$/.test(id)) return
            try {
              const child = spawn(helper, ['amp', state, reason, id, '--observer'], {
                stdio: 'ignore', timeout: 2000, killSignal: 'SIGKILL',
              })
              child.on('error', () => {})
            } catch {}
          }
          amp.on('session.start', (event) => {
            root = event.thread.id
            publish(event.thread.id, 'idle', 'session-start')
          })
          amp.on('agent.start', (event) => { publish(event.thread.id, 'working', 'user-prompt'); return {} })
          amp.on('tool.call', (event) => { publish(event.thread.id, 'working', 'tool-start'); return { action: 'allow' } })
          amp.on('tool.result', (event) => { publish(event.thread.id, 'working', 'tool-complete') })
          amp.on('agent.end', (event) => {
            publish(event.thread.id, event.status === 'error' ? 'failed' : event.status === 'cancelled' ? 'idle' : 'finished',
              event.status === 'error' ? 'turn-failed' : event.status === 'cancelled' ? 'interrupted' : 'turn-finished')
          })
        }
        """# + "\n"
    }

    /// Current-generation ownership requires exact equality. A strictly older
    /// Holy generation marker is accepted so upgrades and uninstalls remain
    /// possible; unmarked, current-but-modified, and future files fail closed.
    static func isOwnedOpenCodePlugin(
        _ contents: String,
        helperURL: URL
    ) -> Bool {
        if contents == openCodePlugin(helperURL: helperURL)
            || alternateHelperURL(for: helperURL).map({ contents == openCodePlugin(helperURL: $0) }) == true {
            return true
        }
        return isPriorGenerationMarker(
            in: contents,
            lineIndex: 0,
            markerPrefix: openCodePluginOwnershipMarkerPrefix
        )
    }

    /// The helper follows the same ownership contract as the OpenCode plugin.
    /// The unversioned marker recognizes only the one pre-versioning Holy
    /// helper already emitted; it exists solely to make that build upgradeable.
    static func isOwnedHelperScript(_ contents: String) -> Bool {
        if contents == helperScript {
            return true
        }
        let lines = contents.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > 1, lines[0] == "#!/bin/sh" else { return false }
        if lines[1] == Substring(legacyHelperOwnershipMarker) {
            return true
        }
        return isPriorGenerationMarker(
            in: contents,
            lineIndex: 1,
            markerPrefix: helperOwnershipMarkerPrefix
        )
    }

    /// Codex's top-level `notify` callback is the committed-turn producer.
    /// The generated adapter parses the one documented JSON argument and
    /// forwards only type/thread/turn identifiers to Holy's helper. An explicitly
    /// chained user notifier retains the original payload; Holy never logs it.
    static func codexNotifyAdapter(helperURL: URL) -> String {
        let helperLiteral = pythonStringLiteral(helperURL.path)
        return #"""
        #!/usr/bin/env python3
        \#(codexNotifyAdapterOwnershipMarker)
        # Holy consumes only structured identity; the user notifier retains its payload.

        import atexit
        import json
        import subprocess
        import sys

        HELPER = \#(helperLiteral)
        ALLOWED = frozenset("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:/-")

        def metadata(value, maximum):
            return (
                isinstance(value, str)
                and 0 < len(value.encode("utf-8")) <= maximum
                and all(character in ALLOWED for character in value)
            )

        arguments = sys.argv[1:]
        if len(arguments) == 3 and arguments[0] == "--previous-notify":
            try:
                previous = json.loads(arguments[1])
                if not isinstance(previous, list) or not previous or not all(isinstance(v, str) for v in previous) or not previous[0]:
                    raise ValueError()
            except (ValueError, TypeError):
                raise SystemExit(64)
            notification = arguments[2]
            def notify_previous():
                try:
                    subprocess.run(previous + [notification], stdin=subprocess.DEVNULL,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                   timeout=5, check=False, close_fds=True)
                except (OSError, ValueError, subprocess.SubprocessError):
                    pass
            # Holy publishes first. A failing notifier cannot block its update.
            atexit.register(notify_previous)
            arguments = [notification]
        if len(arguments) != 1:
            raise SystemExit(64)

        try:
            payload = json.loads(arguments[0])
        except Exception:
            raise SystemExit(64)

        if not isinstance(payload, dict) or payload.get("type") != "agent-turn-complete":
            # Future notification types are not completion evidence.
            raise SystemExit(0)

        # Keep conversation identity separate from the per-turn completion
        # token. Payloads without thread-id still report completion honestly.
        thread_id = payload.get("thread-id")
        turn_id = payload.get("turn-id")
        if not metadata(turn_id, 64):
            raise SystemExit(64)
        if thread_id is not None and not metadata(thread_id, 64):
            raise SystemExit(64)

        completion_id = turn_id if thread_id is None else thread_id + ":" + turn_id
        if len(completion_id.encode("utf-8")) > 128:
            raise SystemExit(64)

        try:
            result = subprocess.run(
                [HELPER, "codex", "finished", "turn-finished", completion_id, thread_id or ""],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=5,
                check=False,
                close_fds=True,
            )
        except Exception:
            raise SystemExit(1)
        raise SystemExit(result.returncode)
        """# + "\n"
    }

    static func isOwnedCodexNotifyAdapter(
        _ contents: String,
        helperURL: URL
    ) -> Bool {
        let current = codexNotifyAdapter(helperURL: helperURL)
        if contents == current {
            return true
        }
        guard isPriorGenerationMarker(
            in: contents,
            lineIndex: 1,
            markerPrefix: codexNotifyAdapterOwnershipMarkerPrefix
        ) else {
            return false
        }

        var lines = contents.split(separator: "\n", omittingEmptySubsequences: false)
        lines[1] = Substring(codexNotifyAdapterOwnershipMarker)
        let normalized = lines.joined(separator: "\n")
        let previous = current
            .replacingOccurrences(
                of: "[HELPER, \"codex\", \"finished\", \"turn-finished\", completion_id, thread_id or \"\"]",
                with: "[HELPER, \"codex\", \"finished\", \"turn-finished\", completion_id]"
            )
            .replacingOccurrences(
                of: "# Keep conversation identity separate from the per-turn completion\n# token. Payloads without thread-id still report completion honestly.",
                with: "# Codex's documented payload carries turn-id only; thread-id is\n# accepted as optional enrichment if a future Codex adds it."
            )
        return normalized == current || normalized == previous
    }

    /// Arguments only: callers retain control of the exact tmux socket/server
    /// prefix and never interpolate a pane target into shell source. Adoption
    /// must run this after it has positively resolved the pane it owns.
    static func tmuxOwnershipStampArguments(forTarget target: String) -> [String]? {
        let targetBytes = Array(target.utf8)
        let isPaneID = (2 ... 128).contains(targetBytes.count)
            && targetBytes.first == 37
            && targetBytes.dropFirst().allSatisfy { (48 ... 57).contains($0) }
        guard isPaneID || isMetadataIdentifier(target, maximumLength: 128) else { return nil }
        // Pane IDs stamp the exact pane; session names must stamp SESSION
        // scope — `-pq` against a session name resolves to only the active
        // pane, so adopted agents in other panes would read no owner. The
        // helper reads via `#{@option}` format expansion, which inherits
        // pane→session, so session scope reaches every pane.
        return [
            "set-option",
            isPaneID ? "-pq" : "-q",
            "-t",
            target,
            HolyAgentStateTransport.tmuxOwnershipOption,
            HolyAgentStateTransport.tmuxOwnershipValue,
        ]
    }

    static let shoggothOwnershipMarkerPrefix = "# Holy Shoggoth wrapper generation "

    static func shoggothFiles(helperURL: URL, resourceDirectory: String? = nil) -> [String: String] {
        let marker = shoggothOwnershipMarkerPrefix + String(generationVersion)
        let resources = resourceDirectory ?? "/Applications/Holy Ghostty.app/Contents/Resources"
        let launcher = #"""
        #!/bin/sh
        \#(marker)
        set -eu
        if [ -n "${HOLY_SHOGGOTH_SCRIPT:-}" ]; then
          [ -f "$HOLY_SHOGGOTH_SCRIPT" ] || { echo "Holy Shoggoth: configured script is missing" >&2; exit 127; }
          exec python3 "$HOLY_SHOGGOTH_SCRIPT" "$@"
        fi
        for script in \#(HolyHostStateMirror.quote(resources + "/holy-shoggoth.py")) \
          "$HOME/Applications/Holy Ghostty.app/Contents/Resources/holy-shoggoth.py" \
          "$HOME/Custom-Coding/holy-ghostty/scripts/holy-shoggoth.py"; do
          if [ -f "$script" ]; then exec python3 "$script" "$@"; fi
        done
        echo "Holy Shoggoth: install the bundled CLI or set HOLY_SHOGGOTH_SCRIPT" >&2
        exit 127
        """# + "\n"
        let helper = "#!/bin/sh\n" + marker + "\nexec " + HolyHostStateMirror.quote(helperURL.path) + " \"$@\"\n"
        return [".local/bin/holy-shoggoth": launcher, ".local/bin/shoggoth": launcher,
                ".local/share/holy-ghostty/holy-agent-state": helper]
    }

    static let antigravityAdapterFileName = "antigravity-state-hook.py"
    static let antigravityAdapterOwnershipMarkerPrefix =
        "# Generated by Holy Ghostty. Owner: com.holyghostty.antigravity-state.v"
    private static let applicationSupportHelperSuffix =
        "/Library/Application Support/Holy Ghostty/agent-state-hook.sh"
    private static let xdgDataShareHelperSuffix =
        "/.local/share/holy-ghostty/agent-state-hook.sh"

    static func alternateHelperURL(for helperURL: URL) -> URL? {
        for candidate in [helperURL.standardizedFileURL.path, helperURL.path] {
            if candidate.hasSuffix(applicationSupportHelperSuffix) {
                let rawHome = String(candidate.dropLast(applicationSupportHelperSuffix.count))
                guard !rawHome.isEmpty else { continue }
                let homeURL = URL(fileURLWithPath: rawHome, isDirectory: true).standardizedFileURL
                guard !homeURL.path.isEmpty, homeURL.path != "/" else { continue }
                return homeURL
                    .appendingPathComponent(".local/share/holy-ghostty", isDirectory: true)
                    .appendingPathComponent("agent-state-hook.sh")
            }
            if candidate.hasSuffix(xdgDataShareHelperSuffix) {
                let rawHome = String(candidate.dropLast(xdgDataShareHelperSuffix.count))
                guard !rawHome.isEmpty else { continue }
                let homeURL = URL(fileURLWithPath: rawHome, isDirectory: true).standardizedFileURL
                guard !homeURL.path.isEmpty, homeURL.path != "/" else { continue }
                return homeURL
                    .appendingPathComponent("Library/Application Support/Holy Ghostty", isDirectory: true)
                    .appendingPathComponent("agent-state-hook.sh")
            }
        }
        return nil
    }

    static func antigravityAdapterURL(helperURL: URL) -> URL {
        helperURL.deletingLastPathComponent().appendingPathComponent(antigravityAdapterFileName)
    }

    static func mergingAntigravityHooks(
        _ settings: [String: Any], helperURL: URL, removing: Bool = false
    ) throws -> [String: Any] {
        var result = settings
        let command = "/usr/bin/python3 " + shellQuote(antigravityAdapterURL(helperURL: helperURL).path)
        var allowedCommands: Set<String> = [command]
        if let alt = alternateHelperURL(for: helperURL) {
            allowedCommands.insert("/usr/bin/python3 " + shellQuote(antigravityAdapterURL(helperURL: alt).path))
        }
        if let existing = result["holy-ghostty"] {
            guard let group = existing as? [String: Any],
                  let commands = antigravityCommands(group), !commands.isEmpty,
                  commands.allSatisfy({ allowedCommands.contains($0) }) else {
                throw HolyAgentStateBridgeError.malformedHookHandlers("holy-ghostty")
            }
        }
        if let legacy = result["holy-and-agent-do"] as? [String: Any],
           legacy["enabled"] as? Bool == false,
           let commands = antigravityCommands(legacy), !commands.isEmpty,
           commands.allSatisfy({ $0.contains("gemini-hook-bridge.py") }) {
            result.removeValue(forKey: "holy-and-agent-do")
        }
        result.removeValue(forKey: "holy-ghostty")
        if !removing {
            let handler: [String: Any] = ["type": "command", "command": command, "timeout": 15]
            result["holy-ghostty"] = [
                "SessionStart": [handler], "PreInvocation": [handler], "Stop": [handler],
                "PreToolUse": [["matcher": ".*", "hooks": [handler]]],
                "PostToolUse": [["matcher": "*", "hooks": [handler]]],
            ]
        }
        return result
    }

    private static func antigravityCommands(_ group: [String: Any]) -> [String]? {
        var commands: [String] = []
        for (event, value) in group where event != "enabled" {
            guard let handlers = value as? [[String: Any]] else { return nil }
            for handler in handlers {
                if let command = handler["command"] as? String {
                    commands.append(command)
                } else {
                    guard let nested = handler["hooks"] as? [[String: Any]], !nested.isEmpty else { return nil }
                    for item in nested {
                        guard let command = item["command"] as? String else { return nil }
                        commands.append(command)
                    }
                }
            }
        }
        return commands
    }

    static func isOwnedAntigravityAdapter(_ contents: String, helperURL: URL) -> Bool {
        let current = antigravityAdapter(helperURL: helperURL)
        if contents == current { return true }
        guard isPriorGenerationMarker(in: contents, lineIndex: 1,
                                      markerPrefix: antigravityAdapterOwnershipMarkerPrefix) else { return false }
        var lines = contents.split(separator: "\n", omittingEmptySubsequences: false)
        lines[1] = Substring(antigravityAdapterOwnershipMarkerPrefix + String(generationVersion))
        return lines.joined(separator: "\n") == current
    }

    static func antigravityAdapter(helperURL: URL) -> String {
        #"""
        #!/usr/bin/python3
        \#(antigravityAdapterOwnershipMarkerPrefix)\#(generationVersion)
        import json, subprocess, sys
        HELPER = \#(pythonStringLiteral(helperURL.path))

        def main():
            output = {}
            try:
                raw = sys.stdin.buffer.read(1024 * 1024 + 1)
                if len(raw) > 1024 * 1024:
                    return output
                payload = json.loads(raw)
                event = payload.get("hookEventName")
                if event in ("PreToolUse", "Stop"):
                    output = {"decision": "allow"}
                mapping = {
                    "SessionStart": ("idle", "session-start", "SessionStart"),
                    "PreInvocation": ("working", "user-prompt", "UserPromptSubmit"),
                    "PreToolUse": ("working", "tool-use", "PreToolUse"),
                    "PostToolUse": ("working", "tool-complete", "PostToolUse"),
                    "Stop": ("finished", "turn-finished", "Stop"),
                }
                if event not in mapping:
                    return output
                lifecycle, reason, native_event = mapping[event]
                if event == "PreInvocation" and payload.get("lastUserInput", "").startswith(
                        "Initialize this terminal binding only; no assignment is admitted."):
                    lifecycle, reason, native_event = "idle", "session-start", "SessionStart"
                    output = {"terminationBehavior": "terminate"}
                if event == "Stop" and payload.get("fullyIdle") is False:
                    return output
                metadata = {"session_id": payload.get("conversationId"), "hook_event_name": native_event}
                for source, target in (("modelName", "model"), ("cwd", "cwd")):
                    if source in payload:
                        metadata[target] = payload[source]
                tool = payload.get("toolCall") or {}
                if event == "PostToolUse" and (payload.get("toolName") or tool.get("name")) == "schedule" and not payload.get("error"):
                    args = tool.get("args") or {}
                    if isinstance(args, str):
                        args = json.loads(args)
                    if isinstance(args, dict):
                        metadata["watcher"] = {key: args[key] for key in ("delaySeconds", "stop") if key in args}
                subprocess.run([HELPER, "gemini", lifecycle, reason, "--native"],
                               input=json.dumps(metadata).encode(), stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL, timeout=10, check=False)
            except (OSError, ValueError, TypeError, AttributeError, subprocess.SubprocessError):
                pass
            return output

        if __name__ == "__main__":
            print(json.dumps(main(), separators=(",", ":")))
        """# + "\n"
    }

    /// Canonical adapter payload for an on-host remote transaction. The
    /// receiver merges `desiredRoot` into user JSON locally, so existing
    /// settings never leave that host. Relative paths are protocol assertions,
    /// not destinations the receiver may substitute.
    static func remoteInstallationManifest(helperURL: URL, runtime: String? = nil, resourceDirectory: String? = nil) throws -> Data {
        let adapterURL = helperURL.deletingLastPathComponent()
            .appendingPathComponent(codexNotifyAdapterFileName)
        let claudeRoot = try mergingClaudeSettings([:], helperURL: helperURL)
        let codexRoot = try mergingCodexHooks([:], helperURL: helperURL)
        let antigravityRoot = try mergingAntigravityHooks([:], helperURL: helperURL)
        var manifest: [String: Any] = [
            "protocolVersion": 1,
            "generationVersion": generationVersion,
            "nativeCapabilities": nativeCapabilities,
            "lifecycleValues": HolyAgentLifecycleState.allCases.map(\.rawValue),
            "helper": [
                "relativePath": ".local/share/holy-ghostty/agent-state-hook.sh",
                "mode": 0o700,
                "content": helperScript,
                "ownershipMarkerPrefix": helperOwnershipMarkerPrefix,
            ],
            "hookDocuments": [
                [
                    "id": "claude",
                    "source": HolyAgentStateSource.claude,
                    "relativePath": ".claude/settings.json",
                    "desiredRoot": claudeRoot,
                    "manualTrust": false,
                ],
                [
                    "id": "codex",
                    "source": HolyAgentStateSource.codex,
                    "relativePath": ".codex/hooks.json",
                    "desiredRoot": codexRoot,
                    "manualTrust": true,
                ],
                [
                    "id": "antigravity", "source": "gemini",
                    "relativePath": ".gemini/config/hooks.json",
                    "desiredRoot": antigravityRoot, "manualTrust": false,
                ],
                ["id": "droid", "source": "droid", "relativePath": ".factory/settings.json",
                 "desiredRoot": try mergingDroidSettings([:], helperURL: helperURL), "manualTrust": false],
                ["id": "cursor", "source": "cursor", "relativePath": ".cursor/hooks.json",
                 "desiredRoot": try mergingCursorHooks([:], helperURL: helperURL), "manualTrust": false],
            ],
            "guardedTextDocuments": [
                [
                    "id": "codex-notify-config",
                    "relativePath": ".codex/config.toml",
                    "guardedTopLevelKey": "notify",
                    "ownershipMarker": codexNotifyConfigurationMarker,
                    // The marker names the generation that wrote it. The
                    // prefix lets the receiver recognize its own block from
                    // an older generation and restamp it on upgrade.
                    "ownershipMarkerPrefix": codexNotifyConfigurationMarkerPrefix,
                    "desiredLine": codexNotifyConfigurationLine(adapterURL: adapterURL),
                ],
            ],
            "exactFiles": [
                ["id": "amp", "relativePath": ".config/amp/plugins/holy-agent-state.ts", "mode": 0o600,
                 "content": ampPlugin(helperURL: helperURL), "ownershipMarkerPrefix": ampPluginOwnershipMarkerPrefix,
                 "ownershipMarkerLine": 0, "acceptPriorGeneration": true],
                [
                    "id": "opencode",
                    "relativePath": ".config/opencode/plugins/\(openCodePluginFileName)",
                    "mode": 0o600,
                    "content": openCodePlugin(helperURL: helperURL),
                    "ownershipMarkerPrefix": openCodePluginOwnershipMarkerPrefix,
                    "ownershipMarkerLine": 0,
                    "acceptPriorGeneration": true,
                ],
                [
                    "id": "codex-notify",
                    "relativePath": ".local/share/holy-ghostty/\(codexNotifyAdapterFileName)",
                    "mode": 0o700,
                    "content": codexNotifyAdapter(helperURL: helperURL),
                    "ownershipMarkerPrefix": codexNotifyAdapterOwnershipMarkerPrefix,
                    "ownershipMarkerLine": 1,
                    "acceptPriorGeneration": false,
                ],
                [
                    "id": "antigravity",
                    "relativePath": ".local/share/holy-ghostty/\(antigravityAdapterFileName)",
                    "mode": 0o700, "content": antigravityAdapter(helperURL: helperURL),
                    "ownershipMarkerPrefix": antigravityAdapterOwnershipMarkerPrefix,
                    "ownershipMarkerLine": 1, "acceptPriorGeneration": false,
                ],
            ],
        ]
        let shoggoth = shoggothFiles(helperURL: helperURL, resourceDirectory: resourceDirectory).sorted { $0.key < $1.key }.map { path, content -> [String: Any] in
            ["id": "shoggoth", "relativePath": path, "mode": 0o700, "content": content,
             "ownershipMarkerPrefix": shoggothOwnershipMarkerPrefix, "ownershipMarkerLine": 1,
             "acceptPriorGeneration": true]
        }
        manifest["exactFiles"] = (manifest["exactFiles"] as? [[String: Any]] ?? []) + shoggoth
        if let runtime {
            let runtime = runtime == "gemini" ? "antigravity" : runtime
            guard ["claude", "codex", "opencode", "shoggoth", "antigravity", "droid", "cursor", "amp"].contains(runtime) else {
                throw HolyAgentStateBridgeError.malformedHookGroups("Unsupported runtime repair")
            }
            manifest["selectedRuntime"] = runtime
            manifest["hookDocuments"] = (manifest["hookDocuments"] as? [[String: Any]])?
                .filter { $0["source"] as? String == (runtime == "antigravity" ? "gemini" : runtime) }
            manifest["guardedTextDocuments"] = runtime == "codex" ? manifest["guardedTextDocuments"] : []
            manifest["exactFiles"] = (manifest["exactFiles"] as? [[String: Any]])?
                .filter { $0["id"] as? String == (runtime == "codex" ? "codex-notify" : runtime) }
        }
        return try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
    }

    /// An OpenCode v2 plugin, discovered by file name with no configuration.
    ///
    /// `opencode --standalone` runs it in a private child server that inherits
    /// the pane's environment. The shared background service loads it too;
    /// the helper resolves each root to one proven foreground client.
    ///
    /// The pane shows the root conversation last prompted in it. Subagents are
    /// sessions of their own and never take the pane, but a question one of
    /// them asks blocks the same person, so it is reported on its root.
    static func openCodePlugin(helperURL: URL) -> String {
        let helperLiteral = javascriptStringLiteral(helperURL.path)
        return #"""
        \#(openCodePluginOwnershipMarker)
        import { Plugin } from "@opencode/plugin"

        const helperPath = \#(helperLiteral)

        // `opencode --auto` answers its own requests within milliseconds. Only a
        // request still open after this pause is waiting for a person.
        const unansweredRequestMilliseconds = 250

        // Reloads and project contexts share a server, but each root owns its
        // lifecycle and outstanding questions. The queue preserves event order.
        type SessionRecord = {
          cwd: string,
          running: boolean,
          outcome: [string, string, string, object?],
          requests: Map<string, string>,
        }
        const state = ((globalThis as any)[Symbol.for("com.holyghostty.agent-state.v\#(generationVersion)")] ??= {
          sessions: new Map<string, SessionRecord>(),
          standaloneActive: undefined,
          answered: new Set<string>(),
          parents: new Map<string, string | undefined>(),
          queue: Promise.resolve(),
        })

        function enqueue(step: () => Promise<unknown>) {
          state.queue = state.queue.then(step).catch(() => {})
        }

        async function publish(sessionID: string, lifecycle: string, reason: string, event: string, fields = {}) {
          const payload = { session_id: sessionID, cwd: state.sessions.get(sessionID)?.cwd, hook_event_name: event, ...fields }
          const child = Bun.spawn([helperPath, "opencode", lifecycle, reason, "--native"], {
            stdin: new TextEncoder().encode(JSON.stringify(payload)),
            stdout: "ignore",
            stderr: "ignore",
          })
          await child.exited
        }

        // OpenCode names an unselected variant "default"; that is not an effort.
        function selection(model: any) {
          if (!model?.id) return {}
          const effort = model.variant && model.variant !== "default" ? { effort: { level: model.variant } } : {}
          return { model: model.id, ...effort }
        }

        export default Plugin.define({
          id: "holy.agent-state",
          async setup(ctx: any) {
            const isStandalone = Boolean(process.env.TMUX_PANE) && process.argv.includes("--stdio")
            const isSharedService = process.argv.includes("serve") && process.argv.includes("--service")
            if (!isStandalone && !isSharedService) return

            async function rootOf(sessionID: string): Promise<string> {
              if (!state.parents.has(sessionID)) {
                state.parents.set(sessionID, (await ctx.session.get({ sessionID })).parentID)
              }
              const parentID = state.parents.get(sessionID)
              return parentID ? rootOf(parentID) : sessionID
            }

            // Only a private client switches its single pane between roots.
            async function bind(sessionID: string) {
              if ((await rootOf(sessionID)) !== sessionID) return false
              if (isStandalone && state.standaloneActive && state.standaloneActive !== sessionID) {
                await publish(state.standaloneActive, "ended", "session-ended", "SessionEnd")
                state.sessions.delete(state.standaloneActive)
              }
              if (isStandalone) state.standaloneActive = sessionID
              if (!state.sessions.has(sessionID)) state.sessions.set(sessionID, {
                cwd: ctx.location.directory, running: false,
                outcome: ["finished", "session-idle", "Stop"], requests: new Map(),
              })
              return true
            }

            // Opening an existing conversation emits no event. The private
            // client's own arguments name it; the session store must agree.
            async function reportOpenedSession() {
              const client = Bun.spawn(["/bin/ps", "-ww", "-o", "command=", "-p", String(process.ppid)], {
                stdout: "pipe",
                stderr: "ignore",
              })
              const command = (await new Response(client.stdout).text()).trim()
              const sessionID = command.match(/^\S+(?: --[a-z-]+)* (?:--session|-s)[= ](ses_[A-Za-z0-9]+)(?= |$)/)?.[1]
              if (!sessionID || state.standaloneActive) return
              const session = await ctx.session.get({ sessionID })
              if (session.location.directory !== ctx.location.directory || !(await bind(sessionID))) return
              await publish(sessionID, "idle", "session-start", "SessionStart", selection(session.model))
            }

            // The helper lets only an answer or a prompt clear a question.
            async function resume(rootID: string, record: SessionRecord) {
              if (record.running) await publish(rootID, "working", "question-answered", "Notification")
              else await publish(rootID, ...record.outcome)
            }

            // A child's question survives its root's completion until answered.
            async function finish(sessionID: string, lifecycle: string, reason: string, fields = {}) {
              const rootID = await rootOf(sessionID)
              const record = state.sessions.get(rootID) as SessionRecord | undefined
              if (!record) return
              const asking = record.requests.size > 0
              for (const [id, owner] of record.requests) if (owner === sessionID) record.requests.delete(id)
              const open = record.requests.size > 0
              if (sessionID === rootID) {
                record.running = false
                record.outcome = [lifecycle, reason, "Stop", fields]
                if (!open) await publish(rootID, lifecycle, reason, "Stop", fields)
              } else if (asking && !open) await resume(rootID, record)
            }

            function asked(id: string, sessionID: string, reason: string) {
              enqueue(async () => {
                if (!state.answered.has(id)) await Bun.sleep(unansweredRequestMilliseconds)
                if (state.answered.has(id)) return
                const rootID = await rootOf(sessionID)
                const record = state.sessions.get(rootID)
                if (!record) return
                record.requests.set(id, sessionID)
                await publish(rootID, "needs-user", reason, "Notification")
              })
            }

            function answered(id: string) {
              state.answered.add(id)
              enqueue(async () => {
                for (const [rootID, record] of state.sessions) {
                  if (record.requests.delete(id) && record.requests.size === 0) await resume(rootID, record)
                }
              })
            }

            function receive(type: string, data: any) {
              switch (type) {
                case "session.created":
                  state.parents.set(data.sessionID, data.parentID)
                  enqueue(async () => {
                    if ((isStandalone && state.standaloneActive) || state.sessions.has(data.sessionID)
                        || !(await bind(data.sessionID))) return
                    await publish(data.sessionID, "idle", "session-start", "SessionStart", selection(data.model))
                  })
                  break
                case "session.execution.started":
                  enqueue(async () => {
                    if (!state.sessions.has(data.sessionID) && isSharedService) await bind(data.sessionID)
                    const record = state.sessions.get(data.sessionID)
                    if (!record || record.running) return
                    record.running = true
                    await publish(data.sessionID, "working", "session-busy", "UserPromptSubmit")
                  })
                  break
                case "permission.asked":
                  asked(data.id, data.sessionID, "permission")
                  break
                case "form.created":
                  asked(data.form.id, data.form.sessionID, "question")
                  break
                case "permission.replied":
                  answered(data.requestID)
                  break
                case "form.replied":
                case "form.cancelled":
                  answered(data.id)
                  break
                case "session.execution.succeeded":
                  enqueue(() => finish(data.sessionID, "finished", "session-idle"))
                  break
                case "session.execution.failed":
                  enqueue(() => finish(data.sessionID, "failed", "session-error"))
                  break
                case "session.execution.interrupted":
                  enqueue(() => finish(data.sessionID, "finished", "session-interrupted", { is_interrupt: true }))
                  break
                case "session.deleted":
                  enqueue(async () => {
                    if (!state.sessions.has(data.sessionID)) return
                    await publish(data.sessionID, "ended", "session-ended", "SessionEnd")
                    state.sessions.delete(data.sessionID)
                    if (state.standaloneActive === data.sessionID) state.standaloneActive = undefined
                  })
                  break
              }
            }

            // Hooks only enqueue: reporting never delays a prompt or a model call.
            await ctx.session.hook("prompt", async ({ sessionID }: any) => {
              enqueue(async () => {
                if (!(await bind(sessionID))) return
                const record = state.sessions.get(sessionID)
                record.requests.clear()
                record.running = true
                await publish(sessionID, "working", "user-prompt", "UserPromptSubmit")
              })
            })

            // Runs before every model request, so it also renews the working claim.
            await ctx.session.hook("context", async ({ sessionID, model }: any) => {
              enqueue(async () => {
                if (!state.sessions.has(sessionID) && (!isStandalone || !state.standaloneActive)) await bind(sessionID)
                const record = state.sessions.get(sessionID)
                if (!record) return
                record.running = true
                await publish(sessionID, "working", "model-context", "UserPromptSubmit", selection(model))
              })
            })

            if (typeof ctx.tool?.hook === "function") {
              await ctx.tool.hook("execute.after", async (event: any) => {
                enqueue(async () => {
                  const rootID = await rootOf(event.sessionID)
                  const record = state.sessions.get(rootID)
                  if (record?.running && record.requests.size === 0) {
                    await publish(rootID, "working", "tool-complete", "PostToolUse")
                  }
                })
              })
            }

            const controller = new AbortController()
            void (async () => {
              for await (const { type, data } of ctx.event.subscribe({ signal: controller.signal })) receive(type, data)
            })().catch(() => {})
            if (isStandalone) enqueue(reportOpenedSession)
            return () => controller.abort()
          },
        })
        """# + "\n"
    }

    /// A POSIX producer shared by Claude, Codex, OpenCode, and future harness
    /// adapters. It consumes only controlled command arguments; hook stdin is
    /// intentionally never read, which makes transcript leakage impossible.
    ///
    /// It publishes the latest envelope durably in a pane-scoped tmux option
    /// and immediately through Holy's reserved OSC 777 notification. Finished
    /// envelopes and committed user prompts are also copied to independent
    /// registers so neither unread nor human recency can be erased by a later
    /// lifecycle transition.
    ///
    /// Two kinds of report arrive. A transition (a prompt, a question, a
    /// finish, a failure, an end) states a fact once: delivering it again
    /// while it is still current mints nothing. Progress (a working report
    /// that is not a prompt, one per completed tool) is evidence that the
    /// work continues: every report is its own event and moves the claim's
    /// timestamp, because a viewer's lease measures the newest evidence.
    /// Progress never outranks a fact at least as new as itself, so a hook
    /// delayed past a finish or a question cannot put the spinner back.
    ///
    /// Hooks overlap. The lifecycle register is therefore written only by
    /// tmux's compare-and-set (`if-shell -F`): the value a hook measured
    /// itself against must still be the register's value at the instant of
    /// the write, or nothing is written. Progress that loses is dropped; a
    /// transition that loses decides again against the value now there. Any
    /// overlap of hooks ends as if they had run one after another, and the
    /// register only moves forward in time. No path writes it without the
    /// comparison: where the comparison cannot be made, the hook fails.
    static let admissionScript: String = {
        do {
            return try HolyHostLinkLaunch.bundledProgram("holy_host_hook") + "\nraise SystemExit(hook_main())\n"
        } catch {
            return "raise SystemExit('Holy agent state: bundled ownership admission missing')\n"
        }
    }()

    static let helperScript = #"""
    #!/bin/sh
    \#(helperOwnershipMarker)
    # Publishes bounded lifecycle metadata. --native reads only allowlisted hook fields.

    metadata_field_is_valid() {
      value=$1
      maximum=$2
      [ -n "$value" ] || return 1
      [ "${#value}" -le "$maximum" ] || return 1
      case "$value" in
        *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:/-]*) return 1 ;;
      esac
      return 0
    }

    explicit_observer=0
    if [ "$#" -eq 5 ] && [ "$5" = "--observer" ]; then
      explicit_observer=1
      set -- "$1" "$2" "$3" "$4"
      exec >/dev/null 2>&1
      trap 'exit 0' 0
    fi
    [ "$#" -ge 2 ] && [ "$#" -le 5 ] || exit 64
    source=$1
    lifecycle=$2
    reason=${3:-}
    raw_session=${4:-}
    identity=${5:-}
    if [ "$source" != "codex" ] || [ "$reason" != "turn-finished" ]; then
      identity=$raw_session
    fi
    if [ -n "$identity" ]; then
      metadata_field_is_valid "$identity" 128 || identity=""
    fi

    metadata_field_is_valid "$source" 48 || exit 64
    case "$lifecycle" in
      working|needs-user|finished|failed|idle|ended) ;;
      *) exit 64 ;;
    esac
    if [ -n "$reason" ]; then
      metadata_field_is_valid "$reason" 64 || exit 64
    fi

    # Session identifiers are optional adapter metadata. Strip anything that
    # is not in the wire alphabet rather than allowing it into the envelope.
    session=$(printf '%s' "$raw_session" | LC_ALL=C tr -cd 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:/-' | cut -c1-128)

    # These hooks are user-global, but this transport belongs only to a Holy
    # managed tmux pane. In a normal terminal or headless harness run it is a
    # quiet no-op, and it must never emit Holy's reserved OSC into that tty.
    [ -n "${TMUX:-}" ] || [ "$source" = "opencode" ] || exit 0
    PATH="${PATH:+$PATH:}/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin"; export PATH
    command -v tmux >/dev/null 2>&1 || exit 0
    ownership="1"
    new_incarnation=0
    manna_adopt=0
    # Daemon admission must run before consulting the inherited pane. Every
    # other adapter retains the existing quiet no-op outside Holy panes.
    if [ "$source" != "codex" ] && [ "$source" != "opencode" ]; then
      # tmux names a pane `%` and a number. The pane is quoted into a tmux
      # command further down, so nothing else is accepted as one.
      case "$TMUX_PANE" in
        %|%*[!0123456789]*) exit 0 ;;
        %*) ;;
        *) exit 0 ;;
      esac
      holy_owner=$(tmux display-message -p -t "$TMUX_PANE" '#{@holy_agent_state_owner_v1}' 2>/dev/null || true)
      holy_runtime=$(tmux display-message -p -t "$TMUX_PANE" '#{@holy_runtime}' 2>/dev/null || true)
      if [ "$holy_owner" != "holy" ] && [ -z "$holy_runtime" ]; then
        pane_meta=$(tmux display-message -p -t "$TMUX_PANE" '#{session_name}|#{pane_current_path}' 2>/dev/null || true)
        pane_session=${pane_meta%%|*}
        pane_directory=${pane_meta#*|}
        if printf '%s\n' "$pane_session" | LC_ALL=C grep -Eiq '^manna-worker-mn-[0-9a-f]{6}(-[0-9a-f]+)?$'; then
          manna_adopt=1
        else
          case "$pane_directory" in
            */.dev/worktrees/manna-mn-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]|*/.dev/worktrees/manna-mn-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]/*) manna_adopt=1 ;;
            *) exit 0 ;;
          esac
        fi
      fi
    fi
    case "$source" in
      claude|codex|gemini|opencode|shoggoth|droid|cursor|amp)
        observer=--observer
        [ "${HOLY_HOOK_STRICT_EXIT:-}" != "1" ] || [ "$explicit_observer" = "1" ] || observer=""
        admission=$(python3 -c \#(HolyHostStateMirror.quote(admissionScript)) "$source" "$identity" "$reason" "$lifecycle" $observer) || exit 1
        case "$admission" in REFUSED\|*) exit 0 ;; esac
        ownership=$(printf '%s\n' "$admission" | head -n 1)
        new_incarnation=$(printf '%s\n' "$admission" | sed -n '2p')
        identity=$(printf '%s\n' "$admission" | sed -n '3p')
        native_event_ms=$(printf '%s\n' "$admission" | sed -n '4p')
        TMUX_PANE=$(printf '%s\n' "$admission" | sed -n '5p'); export TMUX_PANE
        resolved_tmux=$(printf '%s\n' "$admission" | sed -n '6p')
        if [ -n "$resolved_tmux" ]; then TMUX=$resolved_tmux; export TMUX; fi
        if [ "$raw_session" = "--native" ]; then session=$identity; fi
        [ -n "$ownership" ] || exit 1
        ;;
    esac
    case "$TMUX_PANE" in
      %|%*[!0123456789]*) exit 1 ;;
      %*) ;;
      *) exit 1 ;;
    esac
    if [ "$manna_adopt" = "1" ] && [ "$ownership" = "1" ]; then
      holy_runtime=$source
      [ "$source" != "gemini" ] || holy_runtime=antigravity
      tmux set-option -pq -t "$TMUX_PANE" @holy_agent_state_owner_v1 holy || exit 1
      tmux set-option -pq -t "$TMUX_PANE" @holy_runtime "$holy_runtime" || exit 1
    fi
    # OSC written directly by a pane is consumed by tmux. Enable the pane's
    # documented passthrough path before emitting the DCS-wrapped notification
    # below. `all` is required for agents in panes not currently visible; older
    # tmux builds that only understand on/off retain the visible-pane fallback.
    tmux set-option -pq -t "$TMUX_PANE" allow-passthrough all 2>/dev/null \
      || tmux set-option -pq -t "$TMUX_PANE" allow-passthrough on 2>/dev/null \
      || true

    if [ -x /usr/bin/python3 ]; then
      now_ms=$(/usr/bin/python3 -c 'import time; print(time.time_ns() // 1000000)' 2>/dev/null)
    else
      now_ms="$(date +%s)000"
    fi
    case "$now_ms" in
      ''|*[!0-9]*) exit 70 ;;
    esac
    now_ms=${native_event_ms:-$now_ms}

    # Conversation identity is independent of latest lifecycle and turn tokens.
    if [ "$ownership" = "1" ] && [ -n "$identity" ]; then
      identity_wire="v1|$source|idle|$now_ms|$now_ms-identity|$identity|identity"
      tmux set-option -pq -t "$TMUX_PANE" @holy_harness_identity_v1 "$identity_wire" || exit 1
    fi
    mirror_state() {
      python3 -c \#(HolyHostStateMirror.quote(HolyHostStateMirror.script)) snapshot "" '["tmux"]' \#(HolyHostStateMirror.quote(HolyHostStateMirror.busyTimeoutSecondsArgument)) "$TMUX_PANE"
    }
    if [ "$reason" = "metadata" ]; then
      mirror_state || exit 1
      exit 0
    fi

    # A working report that is not a prompt is progress: the harness sends
    # one for each tool it completes. Each is its own event, even when
    # source, lifecycle, session and reason all repeat, so the claim's
    # timestamp follows the latest completion instead of freezing at the
    # first.
    progress=0
    if [ "$lifecycle" = "working" ] && [ "$reason" != "user-prompt" ] && [ "$reason" != "question-answered" ]; then
      progress=1
    fi

    # Hooks run in parallel, and two can read the clock in one millisecond.
    # The journal that mirrors these registers holds that two different
    # values with one timestamp are a conflict nobody may settle, and every
    # viewer of this host stops reading until one of them moves. So the two
    # kinds of report never share a timestamp: progress takes the even
    # millisecond and a transition the odd one above it. Inside one tick of
    # the clock the transition is therefore the newer, and two progress
    # reports that do collide are, by their token below, the same event.
    if [ "$progress" -eq 1 ]; then
      now_ms=$((now_ms - now_ms % 2))
    else
      now_ms=$((now_ms - now_ms % 2 + 1))
    fi

    # A register value can be named inside a tmux comparison when it is made
    # only of the wire alphabet and the field separator, as everything this
    # helper has ever written is. The empty register can be named too.
    register_is_comparable() {
      case "$1" in
        *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:/\|-]*) return 1 ;;
      esac
      return 0
    }

    # Hooks also interleave. Between this hook's reading of the register and
    # its write another hook can commit a question, a finish or a newer
    # report, and a write that ignored that would put an older value on top
    # of a newer one. So the write is tmux's own compare-and-set. One
    # `if-shell -F` compares the register with the value this hook measured
    # itself against and replaces it only if it still holds; the server runs
    # the comparison and the write as one step, with no other client's
    # command between them, and prints which of the two happened.
    #
    # When the register has moved on, progress is dropped: the newer value
    # stands. A transition is a fact and is not dropped for losing a race.
    # It reads the register again and decides again against what is there
    # now, which may make it a repeat or give it a later timestamp, then
    # tries again. Every further attempt answers a write some other hook
    # completed, so the loop ends when the other hooks do, and the register
    # only moves forward.
    #
    # Nothing is ever written past the comparison. A register that cannot
    # be named in one, or that tmux refused while it reads exactly as it
    # did, is left as it is and the hook reports failure: a write that
    # skipped the comparison could land on a question committed a moment
    # before it, which is the fault the comparison exists to prevent.
    latest_persisted=0
    reuse_previous=0
    renewal=0
    refused=0
    refused_value=""
    refusal=""
    wire=""
    while :; do
      previous=$(tmux show-options -pqv -t "$TMUX_PANE" @holy_agent_state_v1 2>/dev/null || true)
      if ! register_is_comparable "$previous"; then
        refusal="the lifecycle register holds a value no Holy hook writes"
        break
      fi
      if [ "$refused" -eq 1 ] && [ "$previous" = "$refused_value" ]; then
        refusal="tmux refused the comparison and the lifecycle register reads as it did"
        break
      fi
      previous_source=$(printf '%s' "$previous" | cut -d '|' -f 2)
      previous_lifecycle=$(printf '%s' "$previous" | cut -d '|' -f 3)
      previous_session=$(printf '%s' "$previous" | cut -d '|' -f 6)
      previous_reason=$(printf '%s' "$previous" | cut -d '|' -f 7)
      previous_ms=$(printf '%s' "$previous" | cut -d '|' -f 4)
      case "$previous_ms" in
        ''|*[!0-9]*) previous_ms="" ;;
      esac
      # A late startup notification is metadata, not permission to erase a
      # question or work already reported by this same native incarnation.
      if [ "$reason" = "session-start" ] && [ -n "$previous" ] \
        && { [ "$new_incarnation" -eq 0 ] || [ "$previous_session" = "$identity" ]; }; then
        mirror_state || exit 1
        exit 0
      fi
      # Another parallel tool finishing is not proof that the user answered
      # a question. Only a prompt or the native answer event can clear it.
      if [ "$progress" -eq 1 ]; then
        case "$previous_lifecycle" in
          needs-user|ended)
            mirror_state || exit 1
            exit 0
            ;;
        esac
      fi
      same_fact=0
      if [ "$previous_source" = "$source" ] \
        && [ "$previous_lifecycle" = "$lifecycle" ] \
        && [ "$previous_session" = "$session" ] \
        && [ "$previous_reason" = "$reason" ]; then
        same_fact=1
      fi
      reuse_previous=0
      if [ "$progress" -eq 1 ]; then
        # Evidence never outranks a fact at least as new as itself. A hook
        # delayed past a finish, a question or a prompt finds that fact in
        # the register and leaves it alone: stepping the clock forward to
        # win, as a transition does below, would put a stale claim on top.
        if [ -n "$previous_ms" ] && [ "$now_ms" -le "$previous_ms" ]; then
          mirror_state || exit 1
          exit 0
        fi
        renewal=$same_fact
      else
        if [ "$same_fact" -eq 1 ]; then
          # Repeated delivery of the same still-current lifecycle fact is not
          # a new event. A real next turn first transitions through working,
          # while Codex also supplies a different turn identity in the
          # session field.
          durable_copy_required=0
          durable_copy_needs_repair=0
          if [ "$lifecycle" = "finished" ]; then
            durable_copy_required=1
            previous_finish=$(tmux show-options -pqv -t "$TMUX_PANE" @holy_agent_last_finished_v1 2>/dev/null || true)
            if [ "$previous_finish" != "$previous" ]; then
              durable_copy_needs_repair=1
            fi
          fi
          if [ "$reason" = "user-prompt" ]; then
            durable_copy_required=1
            previous_use=$(tmux show-options -pqv -t "$TMUX_PANE" @holy_agent_last_used_v1 2>/dev/null || true)
            if [ "$previous_use" != "$previous" ]; then
              durable_copy_needs_repair=1
            fi
          fi
          if [ "$durable_copy_required" -eq 0 ] || [ "$durable_copy_needs_repair" -eq 0 ]; then
            mirror_state || exit 1
            exit 0
          fi
          # The latest register committed but one of its independent
          # registers did not. Repair the same event identity instead of
          # minting a second.
          reuse_previous=1
        fi
        if [ -n "$previous_ms" ] && [ "$now_ms" -le "$previous_ms" ]; then
          # The next odd millisecond after the value being replaced.
          now_ms=$((previous_ms + 1 + previous_ms % 2))
        fi
      fi

      if [ "$reuse_previous" -eq 1 ]; then
        wire=$previous
      else
        if [ "$progress" -eq 1 ]; then
          # Progress is the same evidence whichever hook reports it, so its
          # token comes from the timestamp alone, as the identity register's
          # does: two reports in one millisecond write one identical value.
          event_token="$now_ms-progress"
        else
          event_token="$now_ms-$$"
        fi
        wire="v1|$source|$lifecycle|$now_ms|$event_token|$session|$reason"
      fi

      verdict=$(tmux if-shell -F -t "$TMUX_PANE" "#{&&:$ownership,#{==:#{@holy_agent_state_v1},$previous}}" \
        "set-option -p -t '$TMUX_PANE' @holy_agent_state_v1 '$wire' ; display-message -p HOLY_APPLIED" \
        "display-message -p HOLY_CONFLICT" 2>/dev/null || true)
      case "$verdict" in
        HOLY_APPLIED)
          latest_persisted=1
          break
          ;;
        HOLY_CONFLICT)
          if [ "$progress" -eq 1 ]; then
            mirror_state || exit 1
            exit 0
          fi
          refused=1
          refused_value=$previous
          ;;
        *)
          # tmux gave no verdict, so nothing was written.
          break
          ;;
      esac
    done
    if [ -n "$refusal" ]; then
      # The reason only. The register's value is never echoed.
      printf 'Holy agent state: %s; nothing was written.\n' "$refusal" >&2
    fi

    persist_durable() {
      # A later prompt may already occupy latest. The completed event must
      # still reach its independent durable register, without replacing a
      # newer finish/use or writing through a changed native owner.
      durable_attempt=0
      while [ "$durable_attempt" -lt 3 ]; do
        durable_attempt=$((durable_attempt + 1))
        durable_previous=$(tmux show-options -pqv -t "$TMUX_PANE" "$1" 2>/dev/null || true)
        register_is_comparable "$durable_previous" || return 1
        if [ -n "$durable_previous" ]; then
          durable_ms=$(printf '%s' "$durable_previous" | cut -d '|' -f 4)
          case "$durable_ms" in ''|*[!0-9]*) return 1 ;; esac
          [ "${#durable_ms}" -le 16 ] || return 1
          if [ "$durable_ms" -ge "$now_ms" ] && [ "$durable_previous" != "$wire" ]; then
            return 1
          fi
        fi
        durable_verdict=$(tmux if-shell -F -t "$TMUX_PANE" "#{&&:$ownership,#{==:#{$1},$durable_previous}}" \
          "set-option -p -t '$TMUX_PANE' '$1' '$wire' ; display-message -p HOLY_DURABLE" \
          "display-message -p HOLY_SUPERSEDED" 2>/dev/null || true)
        [ "$durable_verdict" = "HOLY_DURABLE" ] && return 0
        [ "$durable_verdict" = "HOLY_SUPERSEDED" ] || return 1
      done
      return 1
    }
    finish_persisted=1
    use_persisted=1
    if [ "$lifecycle" = "finished" ]; then
      finish_persisted=0
      if [ "$latest_persisted" -eq 1 ] \
        && persist_durable @holy_agent_last_finished_v1; then
        finish_persisted=1
      fi
    fi
    if [ "$reason" = "user-prompt" ]; then
      use_persisted=0
      if [ "$latest_persisted" -eq 1 ] \
        && persist_durable @holy_agent_last_used_v1; then
        use_persisted=1
      fi
    fi

    mirror_state || exit 1

    # OSC is only an acceleration path for an event that is already durable.
    # Its failure cannot erase a committed event, and its success cannot make
    # an unpersisted event look committed. A renewal needs no acceleration:
    # every viewer reads this register about once a second, and that read
    # carries the new timestamp, including the one that revives a claim past
    # its lease. Announcing one per tool call would put a notification in
    # the terminal stream for nothing a viewer could draw sooner.
    if [ "$latest_persisted" -eq 1 ] \
      && [ "$finish_persisted" -eq 1 ] \
      && [ "$use_persisted" -eq 1 ] \
      && [ "$renewal" -eq 0 ]; then
      tty_path=${HOLY_AGENT_STATE_TTY:-/dev/tty}
      # `-w /dev/tty` is true even for a process with no controlling
      # terminal (a daemon-hosted background session), where the open
      # itself fails with "Device not configured". Redirection errors are
      # reported before a later 2>/dev/null takes effect, so the stderr
      # redirect must come first to keep that noise out of hook output.
      if [ -w "$tty_path" ]; then
        printf '\033Ptmux;\033\033]777;notify;com.holyghostty.agent-state.v1;%s\007\033\\' "$wire" 2>/dev/null > "$tty_path" || true
      fi
    fi

    [ "$latest_persisted" -eq 1 ] || exit 1
    [ "$finish_persisted" -eq 1 ] || exit 1
    [ "$use_persisted" -eq 1 ] || exit 1
    exit 0
    """# + "\n"

    private struct HookSpecification {
        let event: String
        let matcher: String?
        let lifecycle: HolyAgentLifecycleState
        let reasonCode: String
        /// Overrides the helper-based command entirely. Used by the watcher
        /// producer, which lives inline in the hook command so no second
        /// installed artifact is needed.
        var command: String?
        var timeout: Int = 5
    }

    /// Marker embedded in the inline watcher program; ownership detection
    /// keys on it so merges stay idempotent and uninstall strips the hook.
    static let watcherHookCommandMarker = "holy-watcher-v1"

    /// Inline producer for the `@holy_watcher_v1` pane register.
    /// A committed ScheduleWakeup means this session will reawaken itself;
    /// the program reads ONLY delaySeconds and stop from the tool input on
    /// stdin — never the loop prompt — and either arms the register with the
    /// computed fire time or clears it on stop. It always exits 0 so a
    /// register failure can never block the tool.
    static var claudeWatcherHookCommand: String {
        let program = """
        "\(watcherHookCommandMarker)"
        import json,os,subprocess,sys,time
        try:
         payload=json.load(sys.stdin)
        except Exception:
         sys.exit(0)
        tool_input=payload.get("tool_input") or {}
        pane=os.environ.get("TMUX_PANE")
        if not pane:
         sys.exit(0)
        if tool_input.get("stop") is True:
         subprocess.run(["tmux","set-option","-pqu","-t",pane,"@holy_watcher_v1"],check=False)
         sys.exit(0)
        delay=tool_input.get("delaySeconds")
        if not isinstance(delay,(int,float)) or isinstance(delay,bool) or delay<=0 or delay>86400:
         sys.exit(0)
        fire_at_ms=int(time.time()*1000)+int(delay*1000)
        wire="v1|claude|watching|%d|loop-wakeup" % fire_at_ms
        subprocess.run(["tmux","set-option","-pq","-t",pane,"@holy_watcher_v1",wire],check=False)
        sys.exit(0)
        """
        return "/usr/bin/python3 -c \(shellQuote(program))"
    }

    static func isOwnedWatcherHookCommand(_ command: String) -> Bool {
        command.hasPrefix("/usr/bin/python3 -c ")
            && command.contains(watcherHookCommandMarker)
    }

    private static let droidHookSpecifications: [HookSpecification] = [
        .init(event: "SessionStart", matcher: nil, lifecycle: .idle, reasonCode: "session-start"),
        .init(event: "PreToolUse", matcher: nil, lifecycle: .working, reasonCode: "tool-start"),
        .init(event: "PostToolUse", matcher: nil, lifecycle: .working, reasonCode: "tool-complete"),
        .init(event: "Stop", matcher: nil, lifecycle: .finished, reasonCode: "turn-finished"),
        .init(event: "SessionEnd", matcher: nil, lifecycle: .ended, reasonCode: "session-ended"),
    ]

    private static let cursorHookSpecifications: [HookSpecification] = [
        .init(event: "sessionStart", matcher: nil, lifecycle: .idle, reasonCode: "session-start"),
        .init(event: "beforeSubmitPrompt", matcher: nil, lifecycle: .working, reasonCode: "user-prompt"),
        .init(event: "preToolUse", matcher: nil, lifecycle: .working, reasonCode: "tool-start"),
        .init(event: "afterFileEdit", matcher: nil, lifecycle: .working, reasonCode: "tool-complete"),
        .init(event: "afterShellExecution", matcher: nil, lifecycle: .working, reasonCode: "tool-complete"),
        .init(event: "stop", matcher: nil, lifecycle: .finished, reasonCode: "turn-finished"),
    ]

    private static let claudeHookSpecifications: [HookSpecification] = [
        .init(event: "SessionStart", matcher: nil, lifecycle: .idle, reasonCode: "session-start"),
        .init(event: "UserPromptSubmit", matcher: nil, lifecycle: .working, reasonCode: "user-prompt"),
        .init(event: "Notification", matcher: "permission_prompt", lifecycle: .needsUser, reasonCode: "permission"),
        // Claude Stop is a stop attempt — a parallel sibling hook can force
        // continuation, making an immediate `finished` transiently false. That
        // error self-corrects in seconds: the next tool or prompt event
        // publishes a newer working envelope and newest-wins ordering repairs
        // the state. The inverse failure proved unbounded in the field
        // (2026-07-21): idle_prompt has no latency SLA and does not fire for
        // focused sessions, leaving every watched turn-end stuck on working.
        // So Stop publishes finished, and idle_prompt stays as confirmation.
        .init(event: "Stop", matcher: nil, lifecycle: .finished, reasonCode: "turn-finished"),
        .init(event: "Notification", matcher: "idle_prompt", lifecycle: .finished, reasonCode: "idle-finished"),
        .init(event: "PostToolUse", matcher: nil, lifecycle: .working, reasonCode: "tool-complete"),
        // Watcher eye: a scheduled /loop wakeup arms the
        // @holy_watcher_v1 register with its fire time; stop clears it.
        .init(
            event: "PostToolUse",
            matcher: "ScheduleWakeup",
            lifecycle: .idle,
            reasonCode: "wakeup-scheduled",
            command: claudeWatcherHookCommand
        ),
        .init(event: "StopFailure", matcher: nil, lifecycle: .failed, reasonCode: "turn-failed"),
        .init(event: "PostToolUseFailure", matcher: nil, lifecycle: .working, reasonCode: "tool-failed"),
        .init(event: "PermissionDenied", matcher: nil, lifecycle: .working, reasonCode: "permission-denied"),
        .init(event: "SessionEnd", matcher: nil, lifecycle: .ended, reasonCode: "session-ended"),
    ]

    private static let codexHookSpecifications: [HookSpecification] = [
        .init(event: "SessionStart", matcher: nil, lifecycle: .idle, reasonCode: "session-start"),
        .init(event: "UserPromptSubmit", matcher: nil, lifecycle: .working, reasonCode: "user-prompt"),
        // PreToolUse and PermissionRequest run before Codex aggregates every
        // matching hook. A sibling hook may answer or allow the request, so
        // neither event is committed evidence that the user is needed.
        .init(event: "PostToolUse", matcher: nil, lifecycle: .working, reasonCode: "tool-complete"),
        // Release 0.157.1 includes model in session/prompt hook payloads.
        // Pre/PostModelRequest in newer documentation are not in this release.
        .init(event: "Interrupt", matcher: nil, lifecycle: .idle, reasonCode: "interrupted", timeout: 3),
        .init(event: "SessionEnd", matcher: nil, lifecycle: .ended, reasonCode: "session-ended", timeout: 3),
    ]

    private static func mergingHooks(
        into root: [String: Any],
        source: String,
        helperURL: URL,
        specifications: [HookSpecification]
    ) throws -> [String: Any] {
        var result = root
        var hooks: [String: Any]
        if let existing = result["hooks"] {
            guard let dictionary = existing as? [String: Any] else {
                throw HolyAgentStateBridgeError.malformedHooksContainer
            }
            hooks = dictionary
        } else {
            hooks = [:]
        }

        let desiredByEvent = Dictionary(grouping: specifications, by: \.event)
        let allEvents = Set(hooks.keys).union(desiredByEvent.keys)

        for event in allEvents {
            if source == "droid", let rawValue = hooks[event], isDroidHookMetadata(key: event, value: rawValue) {
                continue
            }
            var retainedGroups: [[String: Any]] = []
            var firstOwnedInsertionIndex: Int?
            if let groupsValue = hooks[event] {
                guard let groups = groupsValue as? [[String: Any]] else {
                    throw HolyAgentStateBridgeError.malformedHookGroups(event)
                }
                for existingGroup in groups {
                    guard let handlers = existingGroup["hooks"] as? [[String: Any]] else {
                        throw HolyAgentStateBridgeError.malformedHookHandlers(event)
                    }
                    let retainedHandlers = handlers.filter { handler in
                        guard let command = handler["command"] as? String else { return true }
                        return !isOwnedHookCommand(
                            command,
                            helperURL: helperURL,
                            source: source
                        ) && !isOwnedWatcherHookCommand(command)
                    }
                    if retainedHandlers.count != handlers.count,
                       firstOwnedInsertionIndex == nil {
                        firstOwnedInsertionIndex = retainedGroups.count
                    }
                    guard !retainedHandlers.isEmpty else { continue }
                    var retainedGroup = existingGroup
                    retainedGroup["hooks"] = retainedHandlers
                    retainedGroups.append(retainedGroup)
                }
            }

            let desiredGroups = (desiredByEvent[event] ?? []).map { specification in
                hookGroup(
                    specification,
                    source: source,
                    helperURL: helperURL
                )
            }
            let insertionIndex = min(
                firstOwnedInsertionIndex ?? retainedGroups.endIndex,
                retainedGroups.endIndex
            )
            retainedGroups.insert(contentsOf: desiredGroups, at: insertionIndex)

            if retainedGroups.isEmpty {
                hooks.removeValue(forKey: event)
            } else {
                hooks[event] = retainedGroups
            }
        }

        if hooks.isEmpty {
            result.removeValue(forKey: "hooks")
        } else {
            result["hooks"] = hooks
        }
        return result
    }

    private static func isDroidHookMetadata(key: String, value: Any) -> Bool {
        switch key {
        case "claudeHooksImported":
            guard let number = value as? NSNumber else { return value is Bool }
            return String(cString: number.objCType) == "c"
        case "importedClaudeHooks":
            return value is [String]
        default:
            return false
        }
    }

    private static func hookGroup(
        _ specification: HookSpecification,
        source: String,
        helperURL: URL
    ) -> [String: Any] {
        var group: [String: Any] = [
            "hooks": [
                [
                    "type": "command",
                    "command": specification.command ?? hookCommand(
                        helperURL: helperURL,
                        source: source,
                        lifecycle: specification.lifecycle,
                        reasonCode: specification.reasonCode
                    ),
                    "timeout": specification.timeout,
                ],
            ],
        ]
        if let matcher = specification.matcher {
            group["matcher"] = matcher
        }
        return group
    }

    /// Prior-generation session capture, retained byte-for-byte only for
    /// ownership recognition during upgrade/removal. New commands use the
    /// helper's bounded native-stdin allowlist and require normal reapproval.
    static let hookSessionIDCaptureArgument =
        #""$(/usr/bin/python3 -c 'import json,sys;print(json.load(sys.stdin).get("session_id") or "")' 2>/dev/null)""#

    private static func hookCommand(
        helperURL: URL,
        source: String,
        lifecycle: HolyAgentLifecycleState,
        reasonCode: String
    ) -> String {
        let elements = [
            shellQuote(helperURL.path),
            source,
            lifecycle.rawValue,
            reasonCode,
            "--native",
        ]
        return elements.joined(separator: " ") + (["droid", "cursor"].contains(source) ? " --observer" : "")
    }

    static func isOwnedHookCommand(
        _ command: String,
        helperURL: URL,
        source: String
    ) -> Bool {
        if isOwnedHookCommandExact(command, helperURL: helperURL, source: source) {
            return true
        }
        if let alt = alternateHelperURL(for: helperURL) {
            return isOwnedHookCommandExact(command, helperURL: alt, source: source)
        }
        return false
    }

    private static func isOwnedHookCommandExact(
        _ command: String,
        helperURL: URL,
        source: String
    ) -> Bool {
        let prefix = "\(shellQuote(helperURL.path)) \(source) "
        guard command.hasPrefix(prefix) else { return false }
        var remainder = String(command.dropFirst(prefix.count))
        if remainder.hasSuffix(" --observer") {
            remainder = String(remainder.dropLast(" --observer".count))
        }
        // The current generation appends the session-capture argument to every
        // stdin-backed command. A bare remainder is the prior generation's
        // shape, still owned so upgrades replace instead of stacking handlers.
        let captureSuffix = " \(hookSessionIDCaptureArgument)"
        if remainder.hasSuffix(captureSuffix) {
            remainder = String(remainder.dropLast(captureSuffix.count))
        } else if remainder.hasSuffix(" --native") {
            remainder = String(remainder.dropLast(" --native".count))
        }
        // Keep empty fields so irregular internal whitespace reads as foreign,
        // matching the remote Python's `split(" ")` — Holy never generates
        // doubled spaces, and local/remote must agree on ownership.
        let fields = remainder.split(separator: " ", omittingEmptySubsequences: false)
        guard fields.count == 2,
              HolyAgentLifecycleState(rawValue: String(fields[0])) != nil else {
            return false
        }
        return isMetadataIdentifier(String(fields[1]), maximumLength: 64)
    }

    private static func isMetadataIdentifier(
        _ value: String,
        maximumLength: Int
    ) -> Bool {
        guard !value.isEmpty, value.utf8.count <= maximumLength else { return false }
        return value.utf8.allSatisfy { byte in
            switch byte {
            case 45, 46, 47, 48 ... 57, 58, 65 ... 90, 95, 97 ... 122:
                true
            default:
                false
            }
        }
    }

    private static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
    }

    private static func isPriorGenerationMarker(
        in contents: String,
        lineIndex: Int,
        markerPrefix: String
    ) -> Bool {
        let lines = contents.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.indices.contains(lineIndex) else { return false }
        let line = String(lines[lineIndex])
        guard line.hasPrefix(markerPrefix) else { return false }
        let versionField = line.dropFirst(markerPrefix.count)
        guard !versionField.isEmpty,
              versionField.utf8.allSatisfy({ (48 ... 57).contains($0) }),
              let version = Int(versionField),
              version > 0,
              version < generationVersion else {
            return false
        }
        return true
    }

    private static func javascriptStringLiteral(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: value,
            options: [.fragmentsAllowed, .withoutEscapingSlashes]
        ), let literal = String(data: data, encoding: .utf8) else {
            preconditionFailure("A filesystem path must be JSON encodable")
        }
        return literal
    }

    private static func pythonStringLiteral(_ value: String) -> String {
        javascriptStringLiteral(value)
    }
}
