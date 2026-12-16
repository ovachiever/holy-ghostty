import Foundation

enum HolyMannaWorkerLevel: String, CaseIterable, Identifiable {
    case low, med, high, xhigh, max

    var id: String { rawValue }
    var effort: String { self == .med ? "medium" : rawValue }

    static func supported(for runtime: HolySessionRuntime) -> [Self] {
        runtime == .antigravity ? [.low, .med, .high, .xhigh] : allCases
    }

    static func defaultLevel(for runtime: HolySessionRuntime) -> Self {
        runtime == .antigravity ? .high : .max
    }

    func clamped(for runtime: HolySessionRuntime) -> Self {
        runtime == .antigravity && self == .max ? .xhigh : self
    }
}

struct HolyMannaWorkerProfile: Equatable {
    static let runtimes: [HolySessionRuntime] = [.codex, .claude, .antigravity]

    let runtime: HolySessionRuntime
    let model: String
    let level: HolyMannaWorkerLevel

    init(runtime: HolySessionRuntime = .codex, model: String = "", level: HolyMannaWorkerLevel? = nil) {
        self.runtime = runtime
        self.model = model
        self.level = (level ?? .defaultLevel(for: runtime)).clamped(for: runtime)
    }

    var modelDescription: String { resolvedModel.isEmpty ? "" : ", model \(resolvedModel)" }

    var resolvedModel: String {
        let override = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !override.isEmpty { return override }
        switch runtime {
        case .codex: return "gpt-6-astra"
        case .claude: return "fable"
        default: return ""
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

/// Validate the directory on the execution host immediately before opening a worker. tmux can
/// silently substitute another directory for a missing -c path, so spawn success alone is not
/// evidence of a valid working directory.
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
        guard HolyMannaWorkerProfile.runtimes.contains(runtime) else {
            throw HolyMannaAskError.unavailable("Choose Codex, Claude or Antigravity for the board worker.")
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
        let name = runtime.executableName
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
                remoteOperation: .init(kind: .workerPreflight, arguments: ["executable": runtime.executableName],
                                       budgetMilliseconds: Int(probeTimeout * 1000)))
        }
        return .init(executablePath: "/bin/zsh", arguments: ["-lc", script],
                     currentDirectoryPath: nil, environment: [:], stdin: nil,
                     displayCommand: "locate \(runtime.rawValue)")
    }

    private static func fastLocalExecutable(runtime: HolySessionRuntime) -> String? {
        let name = runtime.executableName
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let nvmRoot = URL(fileURLWithPath: home).appendingPathComponent(".nvm/versions/node", isDirectory: true)
        let nvmDirs = ((try? fm.contentsOfDirectory(atPath: nvmRoot.path)) ?? [])
            .filter { $0.hasPrefix("v") }
            .sorted(by: >)
        let candidates = HolyRestoreExecutableSearch.wellKnownCandidates(
            name: name,
            home: home,
            nvmVersionDirectoryNames: nvmDirs
        ) + ["\(home)/.npm-global/bin/\(name)", "\(home)/.npm/bin/\(name)"]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    private static func locate(runtime: HolySessionRuntime, remoteHost: String?) async throws -> String? {
        if remoteHost == nil, let localPath = fastLocalExecutable(runtime: runtime) {
            return localPath
        }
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
    var defaultIsolation: String?

    var effectiveIsolation: String {
        let explicit = item.staffedDispatch?.isolation?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if isTrack && explicit != "worktree" { return "checkout" }
        return explicit ?? defaultIsolation?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "worktree"
    }

    var workingDirectory: String? {
        guard let root = context.boardRoot else { return nil }
        return effectiveIsolation == "worktree" ? root + "/.dev/worktrees/manna-" + item.id : root
    }

    var isolationBrief: String {
        guard effectiveIsolation == "worktree" else { return "" }
        return "Canonical board root: \(context.boardRoot ?? "") (canonical .manna/ and sealed .handoff/ authority). "
            + "Assigned isolated worktree: \(workingDirectory ?? "") on branch manna/\(item.id). "
            + "Do all edits, tests, and commits here; never switch branches or edit the canonical board root directly. "
            + "Read the sealed handoff from the canonical board root. agent-do manna commands here resolve there automatically."
    }

    /// Unconfirmed persisted create intent survives Board/app recreation.
    /// Reconnect that row through Host Link reconciliation before any retry.
    static func matchesPriorAntigravityLaunch(_ prior: HolySessionLaunchSpec, request: HolySessionLaunchSpec) -> Bool {
        request.runtime == .antigravity && prior.runtime == .antigravity
            && request.note?.hasPrefix("mn-") == true && prior.note == request.note
            && matchingDirectory(prior.workingDirectory, request.workingDirectory, itemID: request.note!)
            && prior.transport.normalized.kind == request.transport.normalized.kind
            && prior.transport.normalized.sshDestination == request.transport.normalized.sshDestination
    }

    private static func matchingDirectory(_ lhs: String?, _ rhs: String?, itemID: String) -> Bool {
        guard let lhs, let rhs else { return false }
        let suffix = "/.dev/worktrees/manna-" + itemID
        let root: (String) -> String = { $0.hasSuffix(suffix) ? String($0.dropLast(suffix.count)) : $0 }
        return root(lhs) == root(rhs)
    }

    /// Only explicitly supported kinds may be claimed: items and tracks with sealed dispatch
    /// work orders. Dreams and unknown kinds are refused.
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
        let opening = "Start a new \(profile.runtime.rawValue) worker (intelligence \(profile.level.rawValue)\(profile.modelDescription)) "
            + "in \(context.remoteHost.map { "\($0):" } ?? "")\(context.boardRoot ?? "")"
        if effectiveIsolation == "worktree" {
            return opening + " for \(item.id)? " + isolationBrief + " The worker will claim first. No launches, installs, screenshots, or push."
        }
        if isTrack {
            return opening + " for track \(item.id)? "
                + "The worker will claim the track first and read \(item.prompt ?? ""), then claim and build its items "
                + "one at a time in dependency order; no item workers are opened automatically. "
                + "No launches, installs, screenshots, or push."
        }
        return opening + " for \(item.id)? "
            + "The worker will claim first and read \(item.prompt ?? ""). No launches, installs, screenshots, or push."
    }

    func launchSpec(plan: HolyMannaWorkerPlan) throws -> HolySessionLaunchSpec {
        if let reason = Self.refusal(for: item, context: context) { throw HolyMannaAskError.unavailable(reason) }
        guard HolyMannaWorkerProfile.runtimes.contains(profile.runtime) else {
            throw HolyMannaAskError.unavailable("Choose Codex, Claude or Antigravity for the board worker.")
        }
        guard plan.id == item.id, plan.prompt == item.prompt, plan.handoffDigest == item.handoffDigest,
              plan.runtime == profile.runtime.rawValue, plan.model == profile.resolvedModel,
              plan.level == profile.level.rawValue, plan.isolation == effectiveIsolation,
              plan.workingDirectory == workingDirectory,
              !plan.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !plan.brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw HolyMannaAskError.unavailable("Dispatch plan no longer matches the confirmed work order.")
        }
        guard HolyMannaWorkerExecutableResolver.isAbsoluteExecutablePath(plan.executable) else {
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
        guard ["worktree", "checkout"].contains(effectiveIsolation) else {
            throw HolyMannaAskError.unavailable("Unsupported worker isolation: \(effectiveIsolation).")
        }
        if effectiveIsolation == "worktree", item.id.range(of: "^mn-[0-9a-f]{6}$", options: .regularExpression) == nil {
            throw HolyMannaAskError.unavailable("Invalid worktree item identifier.")
        }
        spec.workingDirectory = plan.workingDirectory
        if let host = context.remoteHost {
            spec.transport = .init(kind: .ssh, hostLabel: host, sshDestination: host)
        }
        spec.tmux?.sessionName = "holy-worker-\(UUID().uuidString.lowercased())"
        if profile.runtime == .antigravity {
            // Holy's native adapter owns the environment and readiness boundary.
            // Use agent-do's exact native argv, not its shell entrypoint.
            guard plan.argv.first == plan.executable,
                  URL(fileURLWithPath: plan.executable).lastPathComponent == "agy",
                  plan.argv.last == plan.brief else {
                throw HolyMannaAskError.unavailable("Dispatch plan has invalid Antigravity arguments.")
            }
            spec.command = plan.argv.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
                .joined(separator: " ")
        } else {
            spec.command = plan.command
        }
        spec.initialInput = nil
        return spec
    }
}

/// agent-do owns the executable, native arguments and complete startup brief.
struct HolyMannaWorkerPlan: Decodable, Equatable {
    let id: String
    let prompt: String
    let handoffDigest: String
    let runtime: String
    let model: String
    let level: String
    let isolation: String
    let executable: String
    let workingDirectory: String
    let command: String
    let brief: String
    let argv: [String]

    enum CodingKeys: String, CodingKey {
        case id, prompt, runtime, model, level, isolation, executable, command, brief, argv
        case handoffDigest = "handoff_digest"
        case workingDirectory = "working_directory"
    }
}

struct HolyMannaWorkerPlanner {
    var plan: (HolyMannaWorkerDispatch) async throws -> HolyMannaWorkerPlan
    static let live = Self(plan: execute)

    static func arguments(for request: HolyMannaWorkerDispatch) -> [String] {
        ["manna", "dispatch", request.item.id, "--plan-only", "--json",
         "--runtime", request.profile.runtime.rawValue, "--model", request.profile.resolvedModel,
         "--level", request.profile.level.rawValue, "--isolation", request.effectiveIsolation]
    }

    static func decode(_ output: HolyMannaProcessOutput, root: String) throws -> HolyMannaWorkerPlan {
        guard output.exitCode == 0 else {
            throw HolyMannaAskError.unavailable("Dispatch planning failed: \(output.stderr.isEmpty ? output.stdout : output.stderr)")
        }
        struct Reply: Decodable {
            let contract: String
            let mode: String
            let board_root: String
            let items: [HolyMannaWorkerPlan]
        }
        let reply = try JSONDecoder().decode(Reply.self, from: Data(output.stdout.utf8))
        guard reply.contract == "manna-dispatch/1", reply.mode == "plan",
              reply.board_root == root, reply.items.count == 1 else {
            throw HolyMannaAskError.unavailable("Dispatch planner returned an unexpected board or plan.")
        }
        return reply.items[0]
    }

    private static func execute(_ request: HolyMannaWorkerDispatch) async throws -> HolyMannaWorkerPlan {
        guard let root = request.context.boardRoot else { throw HolyMannaBoardClientError.noFocusedBoard }
        let output: HolyMannaProcessOutput
        if let host = request.context.remoteHost {
            let reply = try await HolyHostLinkHostsAdapter.routes.perform(route: host, operation: .init(
                kind: .workerPreflight, arguments: ["dispatch_item": request.item.id, "directory": root,
                    "runtime": request.profile.runtime.rawValue, "model": request.profile.resolvedModel,
                    "level": request.profile.level.rawValue, "isolation": request.effectiveIsolation],
                budgetMilliseconds: 60_000))
            guard let code = Int32(try reply.require("exit_code")) else {
                throw HolyHostLinkFailure(code: "invalid_response", stage: "dispatch")
            }
            output = .init(stdout: try reply.require("stdout"), stderr: try reply.require("stderr"), exitCode: code)
        } else {
            guard let binary = await HolyBoardExecutableResolver.agentDo.binaryPath() else {
                throw HolyMannaAskError.unavailable("agent-do is unavailable.")
            }
            output = try await HolyMannaProcessRunner.run(.init(executablePath: binary,
                arguments: arguments(for: request), currentDirectoryPath: root, environment: [:], stdin: nil,
                displayCommand: "agent-do manna dispatch \(request.item.id) --plan-only --json"), 60)
        }
        return try decode(output, root: root)
    }
}

/// Shared host-side implementation also backs scripts/holy-roster.py. No shell
/// receives repository paths as code, and a failed prepare never yields a launch.
struct HolyMannaWorkerWorktrees: Sendable {
    typealias Run = @Sendable (_ action: String, _ root: String, _ item: String,
                              _ host: String?, _ token: String) async throws -> [String: String]
    let run: Run
    static let live = Self(run: execute)

    static func coordinates(_ path: String) -> (root: String, item: String)? {
        guard let range = path.range(of: #"/\.dev/worktrees/manna-mn-[0-9a-fA-F]{6}(?:/.*)?$"#, options: .regularExpression),
              range.lowerBound != path.startIndex else { return nil }
        let worktree = path[range].dropFirst("/.dev/worktrees/manna-".count)
        return (String(path[..<range.lowerBound]), String(worktree.prefix(9)).lowercased())
    }

    static func execute(action: String, root: String, item: String, host: String?, token: String) async throws -> [String: String] {
        let output: HolyMannaProcessOutput
        if let host {
            let reply = try await HolyHostLinkOperationsAdapter.mutate(route: host, operation: .init(
                kind: .workerWorktree, arguments: ["directory": root, "item": item, "action": action, "token": token],
                budgetMilliseconds: 60_000), key: "host_link_worktree_" + host + "_" + root + "_" + item + "_" + action)
            output = .init(stdout: try reply.require("stdout"), stderr: try reply.require("stderr"),
                           exitCode: Int32(try reply.require("exit_code")) ?? 1)
        } else {
            #if SWIFT_PACKAGE
            let bundle = Bundle.module
            #else
            let bundle = Bundle.main
            #endif
            guard let script = bundle.url(forResource: "holy_host_reap", withExtension: "py"),
                  let binary = await HolyBoardExecutableResolver.agentDo.binaryPath() else {
                throw HolyMannaAskError.unavailable("Worker worktree tooling is unavailable.")
            }
            let invocation = HolyMannaProcessInvocation(executablePath: "/bin/zsh",
                arguments: ["-lc", "exec python3 -B \"$0\" --worktree-action \"$1\" --board-root \"$2\" --item \"$3\" --token \"$4\"",
                            script.path, action, root, item, token],
                currentDirectoryPath: root, environment: ["HOLY_REAP_AGENT_DO": binary], stdin: nil,
                displayCommand: "worker worktree " + action)
            output = try await HolyMannaProcessRunner.run(invocation, 60)
        }
        guard output.exitCode == 0 else {
            throw HolyMannaAskError.unavailable("Worktree \(action) failed: \(output.stderr.suffix(800))")
        }
        return try JSONDecoder().decode([String: String].self, from: Data(output.stdout.utf8))
    }
}
