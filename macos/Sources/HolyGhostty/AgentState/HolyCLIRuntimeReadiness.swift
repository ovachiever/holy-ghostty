import Foundation

/// A diagnostic snapshot, never a launch policy or a replacement lifecycle store.
struct HolyCLIReadinessFact: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case missing, unavailable, unsupported, stale, healthy }
    let state: State
    let code: String

    var explanation: String {
        switch code {
        case "executable_missing": "CLI missing from this host's launch paths. Install it on this host, then Check again."
        case "version_unsupported": "Installed CLI version is older than Holy requires (OpenCode v2+ required). Upgrade this CLI, then Check Again."
        case "version_unverified": "The CLI version could not be verified. Check the executable on this host."
        case "cli_help_verified": "The launcher successfully displayed Holy Shoggoth help on this host."
        case "backend_auth_unverified": "Backend access is checked when you choose and use a backend. No model request was made."
        case "native_events_unverified": "Live lifecycle and model evidence has not been checked. Confirm it in a Holy Shoggoth session."
        case "executable_current": "Executable and version verified on this host."
        case "helper_missing": "Holy's helper is missing. Repair the selected runtime on this host."
        case "helper_mismatch": "Holy's helper is outdated, modified or not executable. Repair this runtime."
        case "helper_current": "Holy's helper matches the current generation and protocol."
        case "auth_present": "Native authentication is configured. Account entitlement and usage remain separate."
        case "auth_required": "Sign in through this CLI's native login on this host, then Check again."
        case "auth_unverified": "Native authentication could not be checked. Holy has not changed the account or billing."
        case "hooks_missing": "Required Holy lifecycle handlers are missing. Repair this runtime, then review its native hooks."
        case "hooks_disabled": "Required lifecycle hooks are disabled. Review the native hook settings on this host."
        case "hooks_unapproved": "Codex has not approved Holy's lifecycle hooks. Open /hooks in Codex on this host and review them."
        case "hooks_changed": "Codex's approved hook definitions changed. Open /hooks on this host and review the changed handlers."
        case "hooks_mismatch": "Holy's expected hook execution settings differ from the native handlers. Repair this runtime, then review /hooks."
        case "hooks_approved": "Codex reports the exact lifecycle handlers enabled and trusted. Notifications alone do not prove this."
        case "hooks_configured": "Required lifecycle handlers are configured. Session evidence is checked separately below."
        case "hooks_native_review": "Holy's handlers are installed. Review /hooks in Claude Code on this host to check effective native policy; installed files alone do not prove it."
        case "hooks_unverified": "Effective lifecycle hooks could not be verified. Check the native hook settings on this host."
        case "agy_hooks_missing": "Antigravity registration is missing or conflicted. Use agent-do's Antigravity hook registration status and repair on this host."
        case "events_unsupported": "This release does not expose every event Holy needs. The limitations below remain visible."
        case "events_supported": "The selected release supports the declared native event contract."
        case "release_unverified": "This CLI release differs from Holy's accepted capability record. Its event support needs verification."
        case "integration_missing": "Required adapter files or completion configuration are missing or outdated. Repair this runtime."
        case "integration_current": "The runtime's adapter files and completion configuration match Holy's manifest."
        case "config_override": "A custom CLI configuration location needs native review. Holy will not repair the default location for it."
        case "config_changed": "Configuration or executable changed during this check. Check again for a current result."
        default: "This diagnostic is unavailable. Check this host again."
        }
    }
}

struct HolyCLIRuntimeReadiness: Decodable, Equatable, Identifiable, Sendable {
    let runtime: String
    let executable: String
    let version: String
    let expectedVersion: String
    let helperGeneration: Int
    let binary: HolyCLIReadinessFact
    let authentication: HolyCLIReadinessFact
    let helper: HolyCLIReadinessFact
    let integration: HolyCLIReadinessFact
    let hooks: HolyCLIReadinessFact
    let capabilities: HolyCLIReadinessFact
    let unavailableEvents: [String]
    var id: String { runtime }

    var title: String {
        HolySessionRuntime(rawValue: runtime).map { HolyRuntimeRegistry.spec(for: $0).fullDisplayName } ?? runtime
    }

    var facts: [(String, HolyCLIReadinessFact)] {
        [("Executable", binary), ("Authentication", authentication), ("Holy helper", helper),
         ("Integration", integration), ("Lifecycle hooks", hooks), ("Event support", capabilities)]
    }

    var limitations: [String] {
        unavailableEvents.map { code in
            switch code {
            case "committed-AskUserQuestion-display": "Question display is not reported."
            case "committed-question-or-permission-display": "Question and permission display are not reported."
            case "general-user-interruption": "General user interruptions are not reported."
            case "permission-answer-correlation": "Permission answers cannot be matched to their requests."
            case "final-turn-failure": "Final turn failure is not reported."
            case "idle-model-selection-before-next-request": "A model change while idle appears after the next request."
            case "backend-authentication-and-live-events": "Backend access and live lifecycle events require session acceptance."
            case "native-session-end": "Session exit is not reported."
            case "shared-service-sessions": "Sessions opened through OpenCode's shared background service are not reported. Start OpenCode with --standalone."
            case "cwd-forwarding-to-Holy-helper": "The current project folder is not supplied for confirmed Restore."
            case "prompt-submission": "Work starts reporting when the first tool runs."
            case "server-tool-progress": "Tools running on Amp's servers do not publish local progress."
            default: "Additional native event evidence is unavailable."
            }
        }
    }

    // Missing usage is intentionally absent here. This status never blocks launch.
    var state: HolyCLIReadinessFact.State {
        for state in [HolyCLIReadinessFact.State.missing, .stale, .unavailable, .unsupported] where facts.contains(where: { $0.1.state == state }) {
            return state
        }
        return .healthy
    }

    static func sessionEvidence(metadata: HolyHarnessMetadata?, restore: HolyRestoreObservation?) -> String {
        if let restore, restore.outcome != .confirmed {
            return "Restore \(restore.outcome.rawValue): \(restore.reason). A terminal or fallback shell does not confirm the conversation."
        }
        guard let metadata, !metadata.ended else {
            return "Exact conversation identity has not been observed in this session's current process. A live terminal is not proof of working hooks."
        }
        return "Exact native conversation: \(metadata.conversationID). Current process evidence is present."
    }
}

struct HolyCLIReadinessSnapshot: Sendable {
    let directory: String
    let runtimes: [HolyCLIRuntimeReadiness]
    let checkedAt: Date

    static func decode(_ data: Data, now: Date = .now) throws -> Self {
        struct Wire: Decodable {
            let protocolVersion: Int
            let directory: String
            let runtimes: [HolyCLIRuntimeReadiness]
        }
        guard data.count <= 65_536 else { throw HolyRemoteAgentStateBridgeServiceError.outputTooLarge }
        let wire = try JSONDecoder().decode(Wire.self, from: data)
        let keys = Set(wire.runtimes.map(\.runtime))
        let known: Set<String> = ["claude", "codex", "antigravity", "droid", "cursor", "amp", "opencode", "shoggoth"]
        guard wire.protocolVersion == 1, (1...16).contains(wire.runtimes.count),
              keys.count == wire.runtimes.count, keys.isSubset(of: known),
              wire.runtimes.allSatisfy({ $0.unavailableEvents.count <= 32 && $0.executable.utf8.count <= 4096 }) else {
            throw HolyRemoteAgentStateBridgeServiceError.malformedResponse
        }
        return .init(directory: wire.directory, runtimes: wire.runtimes, checkedAt: now)
    }
}

/// The local foundations Welcome & Setup lists beside the harness rows. Read
/// fresh on every check, never cached: installing a tool or signing in to gh
/// must flip its row the next time Holy becomes active.
struct HolySetupPrerequisites: Equatable, Sendable {
    var tmux = false
    var agentDo = false
    var agentDoV2 = true
    var gh = false
    /// gh holds a token for some host. Read from gh's local store only.
    var ghSignedIn = false

    /// One login shell answers every tool: a Dock launch inherits launchd's
    /// PATH, so `command -v` must run where the user's PATH is set. `gh auth
    /// token` reads gh's local credential store without a network request.
    static var probeScript: String {
        """
        tmux_bin=$(\(HolyHostToolchain.resolutionScript(name: "tmux")))
        agent_do_bin=$(\(HolyHostToolchain.resolutionScript(name: "agent-do")))
        gh_bin=$(\(HolyHostToolchain.resolutionScript(name: "gh")))
        if [[ -n "$tmux_bin" ]]; then echo "tmux=1"; else echo "tmux=0"; fi
        if [[ -n "$agent_do_bin" ]]; then
          echo "agent-do=1"
          if "$agent_do_bin" manna state --help >/dev/null 2>&1; then echo "agent-do-v2=1"; else echo "agent-do-v2=0"; fi
        else
          echo "agent-do=0"
        fi
        if [[ -n "$gh_bin" ]]; then echo "gh=1"; else echo "gh=0"; fi
        if [[ -n "$gh_bin" ]] && "$gh_bin" auth token >/dev/null 2>&1; then echo "gh-auth=1"; else echo "gh-auth=0"; fi
        """
    }

    static func parse(_ stdout: String) -> Self {
        var found = Self()
        for line in stdout.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            if parts[0] == "agent-do-v2" {
                found.agentDoV2 = parts[1] == "1"
                continue
            }
            guard parts[1] == "1" else { continue }
            switch parts[0] {
            case "tmux": found.tmux = true
            case "agent-do": found.agentDo = true
            case "gh": found.gh = true
            case "gh-auth": found.ghSignedIn = true
            default: break
            }
        }
        return found
    }
}

/// Coalesce consumers of the same host/project. No timer, per-row probe, durable
/// hook state, or network work on session selection. Callers invalidate on refresh.
actor HolyCLIReadinessService {
    /// This Mac's tmux, agent-do and gh, for Welcome & Setup.
    nonisolated static func localPrerequisites() async throws -> HolySetupPrerequisites {
        let invocation = HolyMannaProcessInvocation(
            executablePath: "/bin/zsh",
            arguments: ["-lc", HolySetupPrerequisites.probeScript],
            currentDirectoryPath: FileManager.default.homeDirectoryForCurrentUser.path,
            environment: [:],
            stdin: nil,
            displayCommand: "setup prerequisites on this Mac"
        )
        let output = try await HolyMannaProcessRunner.run(invocation, HolyMannaBoardClient.locateTimeout)
        return HolySetupPrerequisites.parse(output.stdout)
    }

    static let shared = HolyCLIReadinessService()
    private var pending: [String: Task<HolyCLIReadinessSnapshot, Error>] = [:]
    private var revision = 0
    private var repairing = false

    func check(host: HolyRemoteHostRecord?, directory: String?) async throws -> HolyCLIReadinessSnapshot {
        guard !repairing else { throw HolyRemoteAgentStateBridgeServiceError.malformedResponse }
        let expectedRevision = revision
        let key = (host?.normalized().sshDestination ?? "local") + "\n" + (directory ?? "") + "\n\(expectedRevision)"
        if let task = pending[key] {
            let snapshot = try await task.value
            guard revision == expectedRevision else { throw HolyRemoteAgentStateBridgeServiceError.malformedResponse }
            return snapshot
        }
        let task = Task.detached {
            let data: Data
            if let host {
                data = try await HolyRemoteAgentStateBridgeService.shared.readiness(on: host, directory: directory)
            } else {
                data = try await Self.localReadiness(directory: directory)
            }
            return try HolyCLIReadinessSnapshot.decode(data)
        }
        pending[key] = task
        defer { pending[key] = nil }
        let snapshot = try await task.value
        guard revision == expectedRevision else { throw HolyRemoteAgentStateBridgeServiceError.malformedResponse }
        return snapshot
    }

    func repair(runtime: String, host: HolyRemoteHostRecord?, remove: Bool = false) async throws {
        guard !repairing else { throw HolyRemoteAgentStateBridgeServiceError.malformedResponse }
        repairing = true
        revision += 1
        defer { repairing = false; revision += 1 }
        if let host {
            let result = try await remove
                ? HolyRemoteAgentStateBridgeService.shared.remove(runtime: runtime, from: host)
                : HolyRemoteAgentStateBridgeService.shared.install(runtime: runtime, on: host)
            guard result.state == (remove ? .notInstalled : .installed) else {
                throw HolyRemoteAgentStateBridgeServiceError.commandFailed("Selected runtime repair was not completed.")
            }
        } else {
            try await Task.detached {
                guard !Self.usesCustomConfiguration(runtime: runtime, environment: ProcessInfo.processInfo.environment,
                                                    home: FileManager.default.homeDirectoryForCurrentUser) else {
                    throw HolyRemoteAgentStateBridgeServiceError.commandFailed("Custom CLI configuration requires native review.")
                }
                if remove {
                    try HolyAgentStateBridgeInstaller.remove(runtime: runtime, paths: HolyAgentStateBridgeInstaller.currentUserPaths())
                } else {
                    try HolyAgentStateBridgeInstaller.install(runtime: runtime, paths: HolyAgentStateBridgeInstaller.currentUserPaths())
                }
            }.value
        }
    }

    /// Whether the CLI reads another folder than the one Holy repairs. Mirrors
    /// the execution host's check in `holy_host_bridge.py`.
    static func usesCustomConfiguration(runtime: String, environment: [String: String], home: URL) -> Bool {
        func folder(_ variable: String) -> URL? {
            environment[variable].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        }
        let configured: URL?
        let standard: String
        switch runtime {
        case "claude": (configured, standard) = (folder("CLAUDE_CONFIG_DIR"), ".claude")
        case "codex": (configured, standard) = (folder("CODEX_HOME"), ".codex")
        case "opencode":
            // OPENCODE_CONFIG_DIR names the folder itself and wins over XDG_CONFIG_HOME.
            configured = folder("OPENCODE_CONFIG_DIR") ?? folder("XDG_CONFIG_HOME")?.appendingPathComponent("opencode")
            standard = ".config/opencode"
        case "amp":
            configured = folder("XDG_CONFIG_HOME")?.appendingPathComponent("amp")
            standard = ".config/amp"
        default: return false
        }
        guard let configured else { return false }
        return configured.resolvingSymlinksInPath().path != home.appendingPathComponent(standard).resolvingSymlinksInPath().path
    }

    static func localReadinessManifest(
        helperURL: URL,
        resourceDirectory: String? = Bundle.main.resourceURL?.path
    ) throws -> [String: Any] {
        let manifestData = try HolyAgentStateBridge.remoteInstallationManifest(
            helperURL: helperURL,
            resourceDirectory: resourceDirectory
        )
        guard var manifest = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
              var helper = manifest["helper"] as? [String: Any],
              var files = manifest["exactFiles"] as? [[String: Any]] else {
            throw HolyRemoteAgentStateBridgeServiceError.malformedResponse
        }
        helper["relativePath"] = "Library/Application Support/Holy Ghostty/agent-state-hook.sh"
        manifest["helper"] = helper
        for index in files.indices {
            switch files[index]["id"] as? String {
            case "codex-notify":
                files[index]["relativePath"] = "Library/Application Support/Holy Ghostty/"
                    + HolyAgentStateBridge.codexNotifyAdapterFileName
            case "antigravity", "antigravity-state":
                files[index]["relativePath"] = "Library/Application Support/Holy Ghostty/"
                    + HolyAgentStateBridge.antigravityAdapterFileName
            default:
                break
            }
        }
        manifest["exactFiles"] = files
        return manifest
    }

    private static func localReadiness(directory: String?) async throws -> Data {
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        let paths = HolyAgentStateBridgeInstaller.currentUserPaths()
        let manifest = try localReadinessManifest(helperURL: paths.helperURL)
        var executables: [String: String] = [:]
        for runtime in [HolySessionRuntime.claude, .codex, .antigravity, .droid, .cursor, .amp, .opencode, .shoggoth] {
            let invocation = try HolyMannaWorkerExecutableResolver.probeInvocation(runtime: runtime, remoteHost: nil)
            let output = try await HolyMannaProcessRunner.run(invocation, 4)
            let prefix = "HOLY_WORKER_EXECUTABLE="
            executables[runtime.executableName] = output.stdout.split(separator: "\n")
                .first(where: { $0.hasPrefix(prefix) }).map { String($0.dropFirst(prefix.count)) } ?? ""
        }
        let request: [String: Any] = ["action": "inspect", "readiness": true, "expectedHome": home.path,
            "directory": directory ?? home.path, "manifest": manifest, "readinessExecutables": executables,
            "operationID": UUID().uuidString, "payloadDigest": String(repeating: "0", count: 64), "budgetMs": 18_000]
        let program = try HolyHostLinkLaunch.bundledProgram("holy_host_bridge")
        let invocation = HolyMannaProcessInvocation(executablePath: "/bin/zsh",
            arguments: ["-lc", "exec python3 -c " + HolyHostStateMirror.quote(program)],
            currentDirectoryPath: home.path, environment: [:],
            stdin: try JSONSerialization.data(withJSONObject: request), displayCommand: "CLI readiness on this Mac")
        let output = try await HolyMannaProcessRunner.run(invocation, 20)
        guard output.exitCode == 0 else { throw HolyRemoteAgentStateBridgeServiceError.malformedResponse }
        return Data(output.stdout.utf8)
    }
}
