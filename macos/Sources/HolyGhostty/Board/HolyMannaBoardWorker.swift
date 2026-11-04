import Foundation

enum HolyMannaWorkerLevel: String, CaseIterable, Identifiable {
    case low, med, high, xhigh, max

    var id: String { rawValue }
    var effort: String { self == .med ? "medium" : rawValue }
}

struct HolyMannaWorkerProfile: Equatable {
    var runtime: HolySessionRuntime = .codex
    var model = ""
    var level: HolyMannaWorkerLevel = .max

    var resolvedModel: String {
        let override = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !override.isEmpty { return override }
        switch runtime {
        case .codex: return "gpt-6-astra"
        case .claude: return "fable"
        default: return ""
        }
    }

    /// Dispatch-host probes: Codex 0.154.0 help + bundled Astra catalog,
    /// Claude Code 2.1.272 help (2026-09-15). Full mapping/receipts: mn-d9e12d handoff.
    /// A model override changes only the model; the selected effort stays explicit.
    var launchArguments: [String] {
        switch runtime {
        case .codex:
            // Dispatched workers are unattended: the update prompt or the shared
            // daemon's feature-mismatch menu would block the claim, and a
            // daemon-hosted worker's hooks would report to the wrong pane
            // (see HolyRestoreCommandBuilder.codexUnattendedLaunchOverrides).
            return ["--model", resolvedModel, "-c", "model_reasoning_effort=\"\(level.effort)\""]
                + HolyRestoreCommandBuilder.codexUnattendedLaunchOverrides
        case .claude:
            return ["--model", resolvedModel, "--effort", level.effort]
        default:
            return []
        }
    }
}

enum HolyMannaWorkerLaunchError: LocalizedError, Equatable {
    case runtimeMissing(HolySessionRuntime, host: String?)
    case workingDirectoryMissing(path: String, host: String?)

    var errorDescription: String? {
        switch self {
        case let .runtimeMissing(runtime, host):
            return "The \(runtime.rawValue) executable was not found on \(host ?? "this Mac"). "
                + "Checked the login-shell PATH and known tool directories. No worker was opened."
        case let .workingDirectoryMissing(path, host):
            return "The board's repository directory \(path) does not exist on \(host ?? "this Mac"). "
                + "No worker was opened."
        }
    }
}

/// Asked on the execution host immediately before a worker is opened
/// (mn-9682f6): a worker is never created into a directory that is not
/// there. tmux silently falls back to another directory for a missing
/// `-c` path, so the spawn itself cannot be trusted to refuse.
struct HolyMannaWorkerDirectoryProbe: Sendable {
    typealias Check = @Sendable (_ path: String, _ remoteHost: String?) async throws -> Bool
    static let live = HolyMannaWorkerDirectoryProbe(check: HolyMannaWorkerDirectoryProbe.exists)

    let check: Check

    func requireDirectory(_ path: String, remoteHost: String?) async throws {
        guard try await check(path, remoteHost) else {
            throw HolyMannaWorkerLaunchError.workingDirectoryMissing(path: path, host: remoteHost)
        }
    }

    static func remoteInvocation(path: String, remoteHost: String) throws -> HolyMannaProcessInvocation {
        guard HolyHostLinkLaunch.isValidDestination(remoteHost) else {
            throw HolyMannaBoardClientError.launchFailed("invalid remote host")
        }
        return .init(executablePath: "", arguments: [], currentDirectoryPath: nil, environment: [:], stdin: nil,
            displayCommand: "\(remoteHost): test -d \(path)", remoteHost: remoteHost,
            remoteOperation: .init(kind: .workerPreflight, arguments: ["directory": path],
                                   budgetMilliseconds: Int(HolyMannaWorkerExecutableResolver.probeTimeout * 1000)))
    }

    private static func exists(path: String, remoteHost: String?) async throws -> Bool {
        guard let host = remoteHost else {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
        let invocation = try remoteInvocation(path: path, remoteHost: host)
        let output = try await HolyMannaProcessRunner.run(invocation, HolyMannaWorkerExecutableResolver.probeTimeout)
        // test(1): 0 = a directory, 1 = not one. Anything else (ssh's 255)
        // is a transport failure, never proof that the directory is absent.
        switch output.exitCode {
        case 0: return true
        case 1: return false
        default:
            throw HolyMannaBoardClientError.commandFailed(
                command: invocation.displayCommand, code: output.exitCode, detail: String(output.stderr.suffix(400))
            )
        }
    }
}

/// One completed lookup per runtime and execution host for this app lifetime.
/// An in-flight lookup is shared too; a pending probe is never a missing tool.
actor HolyMannaWorkerExecutableResolver {
    typealias Probe = @Sendable (HolySessionRuntime, String?) async throws -> String?
    static let shared = HolyMannaWorkerExecutableResolver()
    /// The bounded ceiling this lookup has always used for one host probe.
    static let probeTimeout: TimeInterval = 15

    private struct Key: Hashable {
        let runtime: HolySessionRuntime
        let remoteHost: String?
    }

    private let probe: Probe
    private var resolutions: [Key: Task<String?, Error>] = [:]

    init(probe: @escaping Probe = HolyMannaWorkerExecutableResolver.locate) {
        self.probe = probe
    }

    func binaryPath(runtime: HolySessionRuntime, remoteHost: String?) async throws -> String {
        guard runtime == .codex || runtime == .claude else {
            throw HolyMannaAskError.unavailable("Choose Codex or Claude for the board worker.")
        }
        let key = Key(runtime: runtime, remoteHost: remoteHost)
        let task: Task<String?, Error>
        if let pending = resolutions[key] {
            task = pending
        } else {
            task = Task { [probe] in try await probe(runtime, remoteHost) }
            resolutions[key] = task
        }
        let path: String?
        do {
            path = try await task.value
        } catch {
            // A transport/probe failure is not proof that the tool is absent.
            resolutions[key] = nil
            throw error
        }
        guard let path, Self.isAbsoluteExecutablePath(path) else {
            throw HolyMannaWorkerLaunchError.runtimeMissing(runtime, host: remoteHost)
        }
        return path
    }

    static func isAbsoluteExecutablePath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// The same bounded zsh login-shell probe runs on the execution host.
    /// Reuse restore's known installer locations, including every nvm version.
    static func probeScript(runtime: HolySessionRuntime) -> String {
        let name = runtime.rawValue
        let candidates = HolyRestoreExecutableSearch.wellKnownCandidates(
            name: name, home: "$HOME", nvmVersionDirectoryNames: []
        ) + ["$HOME/.npm-global/bin/\(name)", "$HOME/.npm/bin/\(name)"]
        let candidateArguments = candidates.map { "\"\($0)\"" }.joined(separator: " ")
        return """
        holy_worker_path=$(command -v \(name) 2>/dev/null)
        if [[ "$holy_worker_path" == /* && -f "$holy_worker_path" && -x "$holy_worker_path" ]]; then
          printf 'HOLY_WORKER_EXECUTABLE=%s\\n' "$holy_worker_path"
          exit 0
        fi
        for holy_worker_path in "$HOME"/.nvm/versions/node/v*/bin/\(name)(NnOn) \(candidateArguments); do
          if [[ -f "$holy_worker_path" && -x "$holy_worker_path" ]]; then
            printf 'HOLY_WORKER_EXECUTABLE=%s\\n' "$holy_worker_path"
            exit 0
          fi
        done
        exit 1
        """
    }

    static func probeInvocation(runtime: HolySessionRuntime, remoteHost: String?) throws -> HolyMannaProcessInvocation {
        let script = probeScript(runtime: runtime)
        if let host = remoteHost {
            guard HolyHostLinkLaunch.isValidDestination(host) else {
                throw HolyMannaBoardClientError.launchFailed("invalid remote host")
            }
            return .init(executablePath: "", arguments: [], currentDirectoryPath: nil, environment: [:], stdin: nil,
                displayCommand: "\(host): locate \(runtime.rawValue)", remoteHost: host,
                remoteOperation: .init(kind: .workerPreflight, arguments: ["executable": runtime.rawValue],
                                       budgetMilliseconds: Int(probeTimeout * 1000)))
        }
        return .init(executablePath: "/bin/zsh", arguments: ["-lc", script],
                     currentDirectoryPath: nil, environment: [:], stdin: nil,
                     displayCommand: "locate \(runtime.rawValue)")
    }

    private static func locate(runtime: HolySessionRuntime, remoteHost: String?) async throws -> String? {
        let invocation = try probeInvocation(runtime: runtime, remoteHost: remoteHost)
        let output = try await HolyMannaProcessRunner.run(invocation, probeTimeout)
        if output.exitCode == 1 { return nil }
        guard output.exitCode == 0 else {
            throw HolyMannaBoardClientError.commandFailed(
                command: invocation.displayCommand, code: output.exitCode, detail: String(output.stderr.suffix(400))
            )
        }
        let prefix = "HOLY_WORKER_EXECUTABLE="
        return output.stdout.components(separatedBy: .newlines)
            .last { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }
}

struct HolyMannaWorkerDispatch: Equatable {
    let item: HolyMannaBoardItem
    let context: HolyMannaBoardContext
    let profile: HolyMannaWorkerProfile

    /// The kinds this flow may claim and build, named rather than inferred.
    /// Items always; tracks since agent-do mn-9b4359 (8e78689) made a track
    /// carrying a sealed dispatch work order a claimable, launchable
    /// whole-track assignment through the same board flow. Dreams are never
    /// claimable, and a kind this list does not name is refused, never guessed.
    static let dispatchableKinds: Set<String> = ["item", "track"]

    static func isTrack(_ item: HolyMannaBoardItem) -> Bool { item.kind == "track" }

    static func refusal(for item: HolyMannaBoardItem, context: HolyMannaBoardContext) -> String? {
        if item.kind == "dream" { return "Dreams cannot be claimed. Promote this dream before building it." }
        if item.status == "in_progress" || item.claimedBy != nil {
            return "Claimed by \(item.claimant?.label ?? item.claimedBy ?? "another worker")."
        }
        guard dispatchableKinds.contains(item.kind) else {
            let kind = item.kind.isEmpty ? "missing" : "“\(item.kind)”"
            return "Only an item or a track can be claimed and built; this row's kind is \(kind)."
        }
        // The core derives an unpaired track as `track`, never `ready`: it is
        // an organizational container until it carries a sealed work order.
        // Name the remedy, as `agent-do manna claim` does for the same track.
        if isTrack(item), item.effective == "track" {
            if item.prompt?.isEmpty != false {
                return "This track has no dispatch work order. "
                    + "Attach one with agent-do manna handoff attach \(item.id) before building it."
            }
            if item.handoffDigest?.isEmpty != false {
                return "Seal the track's dispatch work order (agent-do manna handoff seal \(item.id)) before starting a worker."
            }
        }
        guard item.status == "open", item.effective == "ready" else {
            return "This \(item.kind) is not ready to claim (\(item.effective))."
        }
        guard let root = context.boardRoot, root.hasPrefix("/"), !root.contains("\u{0}") else {
            return "The board needs an absolute repository path."
        }
        guard let prompt = item.prompt, !prompt.isEmpty, item.handoffExists != false else {
            return "This \(item.kind) needs a handoff before a worker can start."
        }
        guard item.handoffDigest?.isEmpty == false else { return "Seal the handoff before starting a worker." }
        return nil
    }

    var isTrack: Bool { Self.isTrack(item) }

    var confirmation: String {
        let opening = "Start a new \(profile.runtime.rawValue) worker (intelligence \(profile.level.rawValue), model \(profile.resolvedModel)) "
            + "in \(context.remoteHost.map { "\($0):" } ?? "")\(context.boardRoot ?? "")"
        if isTrack {
            return opening + " for track \(item.id)? "
                + "The worker will claim the track first and read \(item.prompt ?? ""), then claim and build its items "
                + "one at a time in dependency order; no item workers are opened automatically. "
                + "No launches, installs, screenshots, or push."
        }
        return opening + " for \(item.id)? "
            + "The worker will claim first and read \(item.prompt ?? ""). No launches, installs, screenshots, or push."
    }

    /// One startup argument. The item brief is unchanged by track support; a
    /// track brief passes the track id and its sealed work order, which
    /// governs how the worker claims the track's items one at a time (agent-do
    /// mn-9b4359). Holy launches one worker and never a worker per child.
    var brief: String {
        let noun = isTrack ? "track" : "item"
        var lines = [
            "Claim and build \(item.id) in \(context.boardRoot ?? "").",
            "",
            "Worker profile: \(profile.runtime.rawValue), intelligence level \(profile.level.rawValue), model \(profile.resolvedModel).",
            "",
            "First run: agent-do manna claim \(item.id)",
            "If the claim fails or another worker owns the \(noun), stop and report the refusal. Never steal a claim.",
            "Then read the sealed handoff at \(item.prompt ?? "") (expected binding \(item.handoffDigest ?? "")).",
            "Verify the handoff against canonical Manna state; if missing, changed, or unsealed, stop and report.",
        ]
        if isTrack {
            lines += [
                "\(item.id) is a track: that handoff is the whole-track dispatch work order, and it governs this assignment.",
                "Follow its protocol exactly. agent-do manna show \(item.id) --json names children.next, the one item to claim now.",
                "Claim that item individually, build it under its own sealed handoff, commit it with its own trailer (Manna: <item-id>),",
                "close it, re-read the board, and continue while children.next is non-null: one worker, one item at a time, in dependency order.",
                "Never open other workers for the track's items, and never claim an item the board does not list as eligible.",
            ]
        }
        lines += [
            "Read the nearest AGENTS.md and obey the repository's work order.",
            "Establish agent-do coord focus and path claims before editing. Preserve other workers' changes.",
            isTrack ? "Implement each item's acceptance requirements and keep the tree buildable."
                : "Implement the handoff's acceptance requirements and keep the tree buildable.",
            "Run focused test suites only, using the repository's canonical validation commands.",
            "Execute them: the receipt is an executed run (xcodebuild test), never build-for-testing alone.",
            "App-hosted test targets start their test host when executed; that is expected and is not an app launch.",
            "No launches of the installed app, installs, screenshots, or live session spawning mid-lane.",
            "Coordinate the live/visual acceptance pass at close.",
        ]
        if isTrack {
            lines += [
                "Commit each item's verified change with a Conventional Commit and that item's own trailer (Manna: <item-id>).",
                "Use this exact trailer only on a commit that advances the track itself:",
                "Manna: \(item.id)",
                "Never push or create a pull request.",
                "Update and seal the track handoff only when continuation context changed. Run agent-do manna done \(item.id) "
                    + "only when every item in the track is done; when children.next is null while items remain open, record the "
                    + "blocker in the handoff, reseal, and release the track with agent-do manna abandon \(item.id).",
                "Standard report: outcome; items claimed, built, and closed; focused test/build commands and actual results; commits;",
                "remaining items, acceptance, or blockers. Distinguish compiled tests from executed tests.",
            ]
        } else {
            lines += [
                "Commit the verified change with a Conventional Commit and this exact trailer:",
                "Manna: \(item.id)",
                "Never push or create a pull request.",
                "Update and seal the handoff with verification receipts. Mark done only after required acceptance is verified.",
                "Standard report: outcome; changes; focused test/build commands and actual results; commit;",
                "remaining acceptance or blockers. Distinguish compiled tests from executed tests.",
            ]
        }
        lines += [
            "Include Lessons logged: N (new) | Decisions logged: N (new).",
            "End the report with TL;DR (12th grade): a plain-language summary.",
        ]
        return lines.joined(separator: "\n")
    }

    func launchSpec(executablePath: String) throws -> HolySessionLaunchSpec {
        if let reason = Self.refusal(for: item, context: context) { throw HolyMannaAskError.unavailable(reason) }
        guard profile.runtime == .codex || profile.runtime == .claude else {
            throw HolyMannaAskError.unavailable("Choose Codex or Claude for the board worker.")
        }
        guard HolyMannaWorkerExecutableResolver.isAbsoluteExecutablePath(executablePath) else {
            throw HolyMannaWorkerLaunchError.runtimeMissing(profile.runtime, host: context.remoteHost)
        }
        if let host = context.remoteHost {
            // Reuse canonical SSH validation, including option-injection rejection.
            guard HolyMannaBoardClient.isValidRemoteHost(host) else {
                throw HolyMannaBoardClientError.launchFailed("invalid remote host")
            }
        }
        // Title = the repository folder (roster ruling 2026-08-22); the item id
        // rides in the objective and note. Never the board's display name.
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(
            title: URL(fileURLWithPath: context.boardRoot!).lastPathComponent
        )
        spec.runtime = profile.runtime
        spec.objective = "Claim and build \(item.id)"
        spec.note = item.id
        spec.noteUpdatedAtMilliseconds = HolyTmuxSessionMetadataClock.next(after: nil)
        spec.workingDirectory = context.boardRoot
        if let host = context.remoteHost {
            spec.transport = .init(kind: .ssh, hostLabel: host, sshDestination: host)
        }
        spec.tmux?.sessionName = "holy-worker-\(UUID().uuidString.lowercased())"
        let arguments = [executablePath] + profile.launchArguments + ["--", brief]
        // The prompt is one startup argument, never terminal input or an executable claim command.
        let quote: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        // npm's Codex entry point uses /usr/bin/env node. Its sibling node
        // must resolve even when the pane inherited only the system PATH.
        let binaryDirectory = URL(fileURLWithPath: executablePath).deletingLastPathComponent().path
        // exec replaces the pane's shell with the runtime: the agent IS the
        // pane process, so discovery, the hosts sheet, kill targeting, and
        // liveness all see codex/claude instead of a bash wrapper (mn-37c1b4:
        // six invisible workers were bash-leader panes).
        spec.command = "export PATH=\(quote(binaryDirectory)):\"$PATH\"; exec "
            + arguments.map(quote).joined(separator: " ")
        spec.initialInput = nil
        return spec
    }
}
