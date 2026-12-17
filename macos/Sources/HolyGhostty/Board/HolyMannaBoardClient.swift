import Foundation

struct HolyMannaProcessInvocation: Equatable, Sendable {
    let executablePath: String
    let arguments: [String]
    let currentDirectoryPath: String?
    let environment: [String: String]
    let stdin: Data?
    let displayCommand: String
    var remoteHost: String?
    var remoteOperation: HolyHostLinkOperation?
}

struct HolyMannaProcessOutput: Equatable, Sendable {
    let stdout: String
    let stderr: String
    let exitCode: Int32
}

enum HolyMannaBoardClientError: LocalizedError, Equatable {
    case noFocusedBoard
    case localBinaryMissing
    case launchFailed(String)
    case timedOut(String)
    case outputTooLarge(String)
    case commandFailed(command: String, code: Int32, detail: String?)
    /// The output was not the canonical JSON contract; `detail` names the
    /// first field the decoder tripped on, so a shape mismatch is diagnosable.
    case invalidPayload(command: String, detail: String)
    /// The command ran and answered `{"success": false, "error": …}`: its
    /// own words, plus the directory it was asked about.
    case rejected(command: String, error: String, directory: String?)
    /// A remote host answered that the directory is gone or holds no `.manna`.
    /// Host Link opens the board directory before it runs the CLI, so this
    /// absence never arrives in the CLI's own words.
    case noBoard(command: String, directory: String?)

    var errorDescription: String? {
        switch self {
        case .noFocusedBoard:
            "Select a session with a repository or working directory, or choose a board from the estate."
        case .localBinaryMissing:
            "The agent-do CLI was not found in the runtime environment Holy uses."
        case let .launchFailed(detail):
            "The Manna command could not start: \(detail)"
        case let .timedOut(command):
            "\(command) did not finish before the safety deadline."
        case let .outputTooLarge(command):
            "\(command) exceeded Holy's 8 MB structured-output limit."
        case let .commandFailed(command, code, detail):
            "\(command) exited with status \(code)." + (detail.map { " \($0)" } ?? "")
        case let .invalidPayload(command, detail):
            "\(command) returned data outside the canonical JSON contract: \(detail)"
        case let .rejected(command, error, directory):
            "\(command) refused: \(error)" + (directory.map { " (in \($0))" } ?? "")
        case let .noBoard(command, directory):
            "\(command) found no Manna board" + (directory.map { " in \($0)" } ?? "") + "."
        }
    }

    /// True when the directory simply holds no board: the estate is the
    /// honest surface, not an alarm.
    var meansNoBoardHere: Bool {
        switch self {
        case .noFocusedBoard, .noBoard: true
        case let .rejected(_, error, _): error.localizedCaseInsensitiveContains("not initialized")
        default: false
        }
    }

    /// The canonical answer of a directory that holds no board: the CLI's own
    /// refusal, or a remote host's typed absence. A link search reads either
    /// as "no item lives here"; every other failure stays a failure.
    var isAbsentBoard: Bool {
        switch self {
        case .noBoard:
            return true
        case let .rejected(_, reason, _):
            return reason.hasPrefix(Self.uninitializedRefusalPrefix)
        case let .commandFailed(_, _, detail):
            guard let detail,
                  let reply = try? JSONDecoder().decode(HolyMannaReplyEnvelope.self, from: Data(detail.utf8)) else {
                return false
            }
            return reply.success == false
                && (reply.error ?? "").hasPrefix(Self.uninitializedRefusalPrefix)
        default:
            return false
        }
    }

    /// manna-core's refusal for a directory without an initialized board.
    static let uninitializedRefusalPrefix = "Storage not initialized."
}

/// The first thing every manna reply is read as. A refusal carries only
/// these two keys; a full payload carries `success: true` and the rest.
private struct HolyMannaReplyEnvelope: Decodable {
    let success: Bool?
    let error: String?
}

struct HolyMannaMutationReceipt: Equatable, Sendable {
    let command: String
    let output: String
}

enum HolyMannaStateReadMode: String, Equatable, Sendable {
    /// Core board payload + cached drift (`MANNA_STATE_LIVE_DRIFT=0`,
    /// `MANNA_STATE_AGENT_DO=none`), skipping synchronous markdown drift walks
    /// and Python coord sweeps so cold board opens settle in ~0.35s.
    case fast
    /// Core board payload + cached drift + live coordination (`peers`,
    /// `claims`, `drops`, `needs`, `attention`).
    case full
}

struct HolyMannaBoardClient: Sendable {
    typealias Runner = @Sendable (HolyMannaProcessInvocation, TimeInterval) async throws -> HolyMannaProcessOutput
    /// Finds the local agent-do. A local command is refused before it runs
    /// when this answers nil.
    typealias BinaryLocator = @Sendable () async -> String?

    /// The path a local invocation carries when its client was given a
    /// runner. Nothing can exist under /dev/null, so it names the tool
    /// without being a file anyone could run by mistake.
    static let injectedRunnerBinaryPath = "/dev/null/agent-do"

    static let stateTimeout: TimeInterval = 90
    static let estateTimeout: TimeInterval = 60
    static let locateTimeout: TimeInterval = 10
    static let mutationTimeout: TimeInterval = 60

    private let runner: Runner
    private let identityStore: HolyMannaActorIdentityStore
    private let locateBinary: BinaryLocator

    /// The live client: commands run as processes, through the agent-do the
    /// login shell resolves.
    init(identityStore: HolyMannaActorIdentityStore = .shared) {
        self.init(
            identityStore: identityStore,
            locateBinary: { await HolyBoardExecutableResolver.agentDo.binaryPath() },
            runner: { invocation, timeout in try await HolyMannaProcessRunner.run(invocation, timeout) }
        )
    }

    /// A client whose commands are handed to `runner` instead of being run.
    /// Whoever supplies the runner decides what a command means, so no
    /// executable is looked up on its behalf: a fixture must not pass or
    /// fail by what is installed on the machine that runs it. A runner that
    /// does execute the command passes the locator it needs.
    init(
        identityStore: HolyMannaActorIdentityStore = .shared,
        locateBinary: @escaping BinaryLocator = { HolyMannaBoardClient.injectedRunnerBinaryPath },
        runner: @escaping Runner
    ) {
        self.identityStore = identityStore
        self.locateBinary = locateBinary
        self.runner = runner
    }

    func actorIdentityLabel() async throws -> String {
        (try await identityStore.identity()).sessionID
    }

    func state(
        for context: HolyMannaBoardContext,
        mode: HolyMannaStateReadMode = .full,
        linkedRoots: [String] = []
    ) async throws -> HolyMannaStatePayload {
        guard context.boardRoot != nil else { throw HolyMannaBoardClientError.noFocusedBoard }
        guard linkedRoots.allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") }) else {
            throw HolyMannaBoardClientError.launchFailed("Linked boards need absolute repository paths.")
        }
        let arguments = ["manna", "state", "--json"]
            + Array(Set(linkedRoots)).sorted().flatMap { ["--linked", $0] }
        let stateEnvironment: [String: String] = mode == .fast
            ? ["MANNA_STATE_LIVE_DRIFT": "0", "MANNA_STATE_AGENT_DO": "none"]
            : ["MANNA_STATE_LIVE_DRIFT": "0"]
        let invocation = try await invocation(
            arguments: arguments,
            context: context,
            needsBoardRoot: true,
            identity: nil,
            stateMode: mode,
            extraEnvironment: stateEnvironment
        )
        let output: HolyMannaProcessOutput
        do {
            output = try await checkedRun(invocation, context: context, timeout: Self.stateTimeout)
        } catch let failure as HolyHostLinkFailure where Self.isAbsentBoardReply(failure) {
            throw HolyMannaBoardClientError.noBoard(
                command: invocation.displayCommand,
                directory: Self.directoryDescription(invocation: invocation, context: context)
            )
        }
        let payload = try Self.decodeReply(
            HolyMannaStatePayload.self,
            from: output.stdout,
            command: invocation.displayCommand,
            directory: Self.directoryDescription(invocation: invocation, context: context)
        )
        guard payload.success else {
            throw HolyMannaBoardClientError.rejected(
                command: invocation.displayCommand,
                error: "the reply carried success=false without a reason",
                directory: Self.directoryDescription(invocation: invocation, context: context)
            )
        }
        return payload
    }

    /// Host Link's reply to `board.state` for a directory that is gone or
    /// holds no `.manna`: the host helper opens both before it runs the CLI
    /// (`holy_host_agent.py`, `board`), and an open that finds nothing is
    /// reported as this failure. Measured against the real helper on
    /// 2026-11-11; `test_board_archive.py` pins the reply. A directory whose
    /// `.manna` exists but was never initialized passes that open, so it
    /// still answers in the CLI's own words.
    static func isAbsentBoardReply(_ failure: HolyHostLinkFailure) -> Bool {
        failure.stage == "operation" && failure.code == "FileNotFoundError"
    }

    func estate(for context: HolyMannaBoardContext) async throws -> HolyMannaEstatePayload {
        let invocation = try await invocation(
            arguments: ["manna", "estate", "--json"],
            context: context,
            needsBoardRoot: false,
            identity: nil
        )
        let output = try await checkedRun(invocation, context: context, timeout: Self.estateTimeout)
        return try Self.decodeReply(
            HolyMannaEstatePayload.self,
            from: output.stdout,
            command: invocation.displayCommand,
            directory: Self.directoryDescription(invocation: invocation, context: context)
        )
    }

    func locate(_ id: String, for context: HolyMannaBoardContext) async throws -> HolyMannaBoardLinkResolution {
        guard HolyMannaLink.isIdentifier(id) else {
            throw HolyMannaAskError.unavailable("Invalid Manna item id.")
        }
        // A location lookup belongs to the host, even when the origin directory
        // disappeared. Do not require, open or read the origin board.
        let host = HolyMannaBoardContext(boardRoot: nil, remoteHost: context.remoteHost)
        let invocation = try await invocation(
            arguments: ["manna", "locate", id, "--json"], context: host, needsBoardRoot: false, identity: nil
        )
        let output = try await checkedRun(invocation, context: host, timeout: Self.locateTimeout)
        let payload = try Self.decodeReply(
            HolyMannaBoardLinkResolution.self, from: output.stdout, command: invocation.displayCommand, directory: nil
        )
        let roots = payload.matches.map(\.root) + payload.unreadable.map(\.root) + payload.absent
        guard payload.success, payload.id == id, payload.examined >= roots.count,
              Set(roots).count == roots.count, roots.allSatisfy({ $0.hasPrefix("/") }),
              payload.matches.allSatisfy({ !$0.name.isEmpty && !$0.slug.isEmpty }) else {
            throw HolyMannaBoardClientError.invalidPayload(
                command: invocation.displayCommand, detail: "inconsistent locate id, board roots or examined count"
            )
        }
        return payload
    }

    /// Decode compact replies envelope-first so refusals surface in the CLI's
    /// own words; for multi-kilobyte payloads, decode `Payload` in one pass
    /// and inspect the envelope only if `Payload` fails to decode.
    static func decodeReply<Payload: Decodable>(
        _ type: Payload.Type,
        from stdout: String,
        command: String,
        directory: String?
    ) throws -> Payload {
        let data = Data(stdout.utf8)
        let decoder = JSONDecoder()
        if data.count >= 4_096 {
            do {
                return try decoder.decode(Payload.self, from: data)
            } catch let payloadError {
                if let envelope = try? decoder.decode(HolyMannaReplyEnvelope.self, from: data),
                   envelope.success == false {
                    throw HolyMannaBoardClientError.rejected(
                        command: command,
                        error: envelope.error ?? "the command reported failure without a reason",
                        directory: directory
                    )
                }
                throw HolyMannaBoardClientError.invalidPayload(command: command, detail: describe(payloadError))
            }
        }
        let envelope: HolyMannaReplyEnvelope
        do {
            envelope = try decoder.decode(HolyMannaReplyEnvelope.self, from: data)
        } catch {
            throw HolyMannaBoardClientError.invalidPayload(command: command, detail: describe(error))
        }
        if envelope.success == false {
            throw HolyMannaBoardClientError.rejected(
                command: command,
                error: envelope.error ?? "the command reported failure without a reason",
                directory: directory
            )
        }
        do {
            return try decoder.decode(Payload.self, from: data)
        } catch {
            throw HolyMannaBoardClientError.invalidPayload(command: command, detail: describe(error))
        }
    }

    /// A DecodingError in one line: what went wrong and where.
    static func describe(_ error: Error) -> String {
        guard let decodingError = error as? DecodingError else {
            return error.localizedDescription
        }
        func path(_ context: DecodingError.Context) -> String {
            let joined = context.codingPath.map { key in
                key.intValue.map { "[\($0)]" } ?? key.stringValue
            }.joined(separator: ".")
            return joined.isEmpty ? "the root" : joined
        }
        switch decodingError {
        case let .keyNotFound(key, context):
            return "missing key '\(key.stringValue)' at \(path(context))"
        case let .typeMismatch(type, context):
            return "expected \(type) at \(path(context)): \(context.debugDescription)"
        case let .valueNotFound(type, context):
            return "null where \(type) was required at \(path(context))"
        case let .dataCorrupted(context):
            return "unreadable data at \(path(context)): \(context.debugDescription)"
        @unknown default:
            return String(describing: decodingError)
        }
    }

    private static func directoryDescription(
        invocation: HolyMannaProcessInvocation,
        context: HolyMannaBoardContext
    ) -> String? {
        if let host = context.remoteHost {
            return "\(host):\(context.boardRoot ?? "~")"
        }
        return invocation.currentDirectoryPath ?? context.boardRoot
    }

    /// `agent-do manna init` in a local repository root that holds no board.
    /// Local only: a remote repository is set up on its own host.
    func initializeBoard(at root: String) async throws -> HolyMannaMutationReceipt {
        guard root.hasPrefix("/"), !root.contains("\0") else { throw HolyMannaBoardClientError.noFocusedBoard }
        let context = HolyMannaBoardContext(boardRoot: root, remoteHost: nil)
        let invocation = try await invocation(
            arguments: ["manna", "init"],
            context: context,
            needsBoardRoot: true,
            identity: nil
        )
        let output = try await checkedRun(invocation, context: context, timeout: Self.mutationTimeout)
        return .init(
            command: invocation.displayCommand,
            output: output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    func perform(
        _ mutation: HolyMannaMutation,
        in context: HolyMannaBoardContext
    ) async throws -> [HolyMannaMutationReceipt] {
        guard context.boardRoot != nil else { throw HolyMannaBoardClientError.noFocusedBoard }
        let identity = try await identityStore.identity()
        if context.remoteHost != nil, mutation.completionItemID != nil {
            // Prove the originating GUI before crossing SSH, where the
            // originating machine's process ancestry is no longer visible.
            let local = HolyMannaBoardContext(boardRoot: nil, remoteHost: nil)
            let probe = try await invocation(arguments: ["manna", "identity", "--json"], context: local,
                needsBoardRoot: false, identity: identity, extraEnvironment: ["MANNA_OPERATOR": "holy-gui"])
            let output = try await checkedRun(probe, context: local, timeout: Self.mutationTimeout)
            let reply = try JSONDecoder().decode(HolyMannaOperatorIdentityReply.self, from: Data(output.stdout.utf8))
            guard reply.success, reply.operatorAuthority else {
                throw HolyMannaBoardClientError.rejected(command: probe.displayCommand,
                    error: "Manna did not verify Holy's operator authority.", directory: nil)
            }
        }
        var receipts: [HolyMannaMutationReceipt] = []
        for command in mutation.commands {
            let invocation = try await invocation(
                arguments: command,
                context: context,
                needsBoardRoot: true,
                identity: identity
            )
            let output = try await checkedRun(invocation, context: context, timeout: Self.mutationTimeout)
            receipts.append(.init(
                command: invocation.displayCommand,
                output: output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            ))
        }
        return receipts
    }

    /// The structured state transport accepts only repeated absolute --linked roots.
    static func stateLinkedRoots(_ arguments: [String]) -> [String]? {
        guard arguments.count >= 3, Array(arguments.prefix(3)) == ["manna", "state", "--json"],
              (arguments.count - 3).isMultiple(of: 2) else { return nil }
        var roots: [String] = []
        for index in stride(from: 3, to: arguments.count, by: 2) {
            guard arguments[index] == "--linked", arguments[index + 1].hasPrefix("/"),
                  !arguments[index + 1].contains("\0") else { return nil }
            roots.append(arguments[index + 1])
        }
        return roots
    }

    static func remoteInvocation(
        arguments: [String],
        context: HolyMannaBoardContext,
        needsBoardRoot: Bool,
        identity: HolyMannaActorIdentity?,
        stateMode: HolyMannaStateReadMode = .full
    ) throws -> HolyMannaProcessInvocation {
        guard let remoteHost = context.remoteHost else {
            preconditionFailure("remoteInvocation requires a remote host")
        }
        guard isValidRemoteHost(remoteHost) else {
            throw HolyMannaBoardClientError.launchFailed("invalid remote host")
        }
        if needsBoardRoot, context.boardRoot == nil {
            throw HolyMannaBoardClientError.noFocusedBoard
        }

        let kind: HolyHostLinkOperation.Kind
        let timeout: TimeInterval
        var payload: [String: String] = [:]
        if let root = context.boardRoot { payload["directory"] = root }
        if let linkedRoots = stateLinkedRoots(arguments) {
            kind = .boardState
            timeout = Self.stateTimeout
            if !linkedRoots.isEmpty {
                payload["linked"] = String(data: try JSONEncoder().encode(linkedRoots), encoding: .utf8)
            }
            if stateMode == .fast {
                payload["mode"] = "fast"
            }
        } else if arguments.count == 4, arguments.prefix(2) == ["manna", "locate"],
                  arguments[3] == "--json", HolyMannaLink.isIdentifier(arguments[2]) {
            kind = .boardLocate
            timeout = Self.locateTimeout
            payload = ["id": arguments[2]]
        } else if arguments == ["manna", "estate", "--json"] {
            kind = .boardEstate
            timeout = Self.estateTimeout
        } else {
            guard let identity else { throw HolyMannaBoardClientError.launchFailed("missing mutation identity") }
            kind = .boardAction
            timeout = Self.mutationTimeout
            payload["argv"] = String(data: try JSONEncoder().encode(arguments), encoding: .utf8)
            payload["action_id"] = UUID().uuidString
            payload["claimant_id"] = identity.sessionID
            payload["claimant_token"] = identity.token
            if arguments.prefix(2) == ["manna", "done"] {
                payload["operator"] = "holy-gui"
            }
        }
        return .init(executablePath: "", arguments: [], currentDirectoryPath: nil, environment: [:], stdin: nil,
            displayCommand: "\(remoteHost): agent-do \(arguments.joined(separator: " "))", remoteHost: remoteHost,
            remoteOperation: .init(kind: kind, arguments: payload, budgetMilliseconds: Int(timeout * 1000)))
    }

    static func isValidRemoteHost(_ value: String) -> Bool {
        guard let first = value.utf8.first,
              (48...57).contains(first)
                || (65...90).contains(first)
                || (97...122).contains(first) else {
            return false
        }

        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._@:-[]")
        return !value.isEmpty
            && value.unicodeScalars.allSatisfy(allowed.contains)
    }

    private func invocation(
        arguments: [String],
        context: HolyMannaBoardContext,
        needsBoardRoot: Bool,
        identity: HolyMannaActorIdentity?,
        stateMode: HolyMannaStateReadMode = .full,
        extraEnvironment: [String: String] = [:]
    ) async throws -> HolyMannaProcessInvocation {
        if context.remoteHost != nil {
            return try Self.remoteInvocation(
                arguments: arguments,
                context: context,
                needsBoardRoot: needsBoardRoot,
                identity: identity,
                stateMode: stateMode
            )
        }

        if needsBoardRoot, context.boardRoot == nil {
            throw HolyMannaBoardClientError.noFocusedBoard
        }
        guard let binaryPath = await locateBinary() else {
            throw HolyMannaBoardClientError.localBinaryMissing
        }
        var environment = identity?.environment ?? [:]
        if identity != nil, arguments.prefix(2) == ["manna", "done"] {
            environment["MANNA_OPERATOR"] = "holy-gui"
        }
        environment.merge(extraEnvironment) { _, override in override }
        return .init(
            executablePath: binaryPath,
            arguments: arguments,
            currentDirectoryPath: context.boardRoot ?? FileManager.default.homeDirectoryForCurrentUser.path,
            environment: environment,
            stdin: nil,
            displayCommand: "agent-do \(arguments.joined(separator: " "))"
        )
    }

    private func checkedRun(
        _ invocation: HolyMannaProcessInvocation,
        context: HolyMannaBoardContext,
        timeout: TimeInterval
    ) async throws -> HolyMannaProcessOutput {
        let output = try await runner(invocation, timeout)
        guard output.exitCode == 0 else {
            // Canonical JSON refusals use stdout even with a nonzero exit.
            // Preserve their reason so an absent board can reach estate search.
            if let envelope = try? JSONDecoder().decode(HolyMannaReplyEnvelope.self, from: Data(output.stdout.utf8)),
               envelope.success == false {
                throw HolyMannaBoardClientError.rejected(
                    command: invocation.displayCommand,
                    error: envelope.error ?? "the command reported failure without a reason",
                    directory: Self.directoryDescription(invocation: invocation, context: context)
                )
            }
            // Mutation verbs return YAML on stdout. If stderr is empty,
            // retain that diagnostic instead of hiding the core's refusal
            // behind a bare exit code. JSON replies were handled above.
            let diagnostic = [output.stderr, output.stdout].first {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            } ?? ""
            let detail = diagnostic
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .last { !$0.isEmpty }
                .map { String($0.prefix(400)) }
            throw HolyMannaBoardClientError.commandFailed(
                command: invocation.displayCommand,
                code: output.exitCode,
                detail: detail
            )
        }
        return output
    }
}

private struct HolyMannaOperatorIdentityReply: Decodable {
    let success: Bool
    let operatorAuthority: Bool

    enum CodingKeys: String, CodingKey {
        case success
        case operatorAuthority = "operator"
    }
}

/// One lookup task per executable. Actor isolation does not prevent reentry
/// while a shell probe is suspended: every caller must await that same task,
/// including when its eventual result is genuinely missing.
actor HolyBoardExecutableResolver {
    static let agentDo = HolyBoardExecutableResolver(name: "agent-do", candidates: [
        FileManager.default.homeDirectoryForCurrentUser.path + "/.local/bin/agent-do",
        "/opt/homebrew/bin/agent-do",
        "/usr/local/bin/agent-do",
    ])
    static let claude = HolyBoardExecutableResolver(name: "claude", candidates: [
        "/opt/homebrew/bin/claude",
        "/usr/local/bin/claude",
        FileManager.default.homeDirectoryForCurrentUser.path + "/.local/bin/claude",
    ])

    static let codex = HolyBoardExecutableResolver(name: "codex", candidates: [
        "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
        FileManager.default.homeDirectoryForCurrentUser.path + "/.local/bin/codex",
    ])
    static let agy = HolyBoardExecutableResolver(name: "agy", candidates: [
        "/opt/homebrew/bin/agy", "/usr/local/bin/agy",
        FileManager.default.homeDirectoryForCurrentUser.path + "/.local/bin/agy",
    ])

    private let probe: @Sendable () async -> String?
    private var resolution: Task<String?, Never>?

    init(probe: @escaping @Sendable () async -> String?) {
        self.probe = probe
    }

    private init(name: String, candidates: [String]) {
        self.probe = { await Self.locate(name: name, candidates: candidates) }
    }

    func binaryPath() async -> String? {
        if let resolution, let path = await resolution.value { return path }
        let task = Task { [probe] in await probe() }
        resolution = task
        return await task.value
    }

    private static func locate(name: String, candidates: [String]) async -> String? {
        let probe = HolyMannaProcessInvocation(
            executablePath: "/bin/zsh",
            arguments: ["-lc", "command -v " + name],
            currentDirectoryPath: nil,
            environment: [:],
            stdin: nil,
            displayCommand: "locate " + name
        )
        if let output = try? await HolyMannaProcessRunner.run(probe, 15),
           output.exitCode == 0 {
            let path = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

enum HolyMannaProcessRunner {
    private static let maximumOutputBytes = 8 * 1_024 * 1_024

    static func directMannaCoreExecutable(forAgentDoPath executablePath: String) -> String? {
        guard !executablePath.isEmpty else { return nil }
        let resolvedRouter = URL(fileURLWithPath: executablePath).resolvingSymlinksInPath()
        guard resolvedRouter.lastPathComponent == "agent-do" else { return nil }
        let toolDir = resolvedRouter
            .deletingLastPathComponent()
            .appendingPathComponent("tools", isDirectory: true)
            .appendingPathComponent("agent-manna", isDirectory: true)
        let candidate = toolDir
            .appendingPathComponent("target", isDirectory: true)
            .appendingPathComponent("release", isDirectory: true)
            .appendingPathComponent("manna-core", isDirectory: false)
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: candidate.path),
              let binaryDate = (try? fm.attributesOfItem(atPath: candidate.path))?[.modificationDate] as? Date else {
            return nil
        }
        let cargoToml = toolDir.appendingPathComponent("Cargo.toml", isDirectory: false)
        if let cargoDate = (try? fm.attributesOfItem(atPath: cargoToml.path))?[.modificationDate] as? Date,
           cargoDate > binaryDate {
            return nil
        }
        let srcDir = toolDir.appendingPathComponent("src", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(
            at: srcDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for entry in entries where entry.pathExtension == "rs" {
            if let mtime = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
               mtime > binaryDate {
                return nil
            }
        }
        return candidate.path
    }

    private static func isDirectMannaCoreRead(_ arguments: [String]) -> Bool {
        if HolyMannaBoardClient.stateLinkedRoots(arguments) != nil {
            return true
        }
        if arguments.count == 4,
           arguments[0] == "manna",
           arguments[1] == "locate",
           arguments[3] == "--json",
           HolyMannaLink.isIdentifier(arguments[2]) {
            return true
        }
        return false
    }

    static func run(
        _ invocation: HolyMannaProcessInvocation,
        _ timeout: TimeInterval
    ) async throws -> HolyMannaProcessOutput {
        if let host = invocation.remoteHost, let operation = invocation.remoteOperation {
            let reply: HolyHostLinkOperationResult
            if operation.kind == .boardAction {
                let deadline = ProcessInfo.processInfo.systemUptime + timeout
                guard let root = operation.arguments["directory"] else { throw HolyMannaBoardClientError.noFocusedBoard }
                let identity = try await HolyHostLinkHostsAdapter.routes.perform(route: host, operation: .init(
                    kind: .boardState, arguments: ["directory": root, "mode": "fast"], budgetMilliseconds: Int(timeout * 1000)))
                guard try identity.require("exit_code") == "0" else {
                    return .init(stdout: try identity.require("stdout"), stderr: try identity.require("stderr"), exitCode: 1)
                }
                var request = operation
                for field in ["root_device", "root_inode", "uid", "host_boot_id"] { request.arguments[field] = try identity.require(field) }
                request.budgetMilliseconds = Int((deadline - ProcessInfo.processInfo.systemUptime) * 1000)
                guard request.budgetMilliseconds > 0 else { throw HolyHostLinkFailure(code: "deadline_before_start", stage: "admission") }
                // One recovery slot per board/action. A later explicit confirmation
                // has a new action_id; unresolved prior intent must reconcile first.
                let coordinates = ["route": host, "directory": root, "argv": request.arguments["argv"] ?? ""]
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let key = "host_link_board_" + HolyHostLinkLaunch.hash(try encoder.encode(coordinates))
                reply = try await HolyHostLinkOperationsAdapter.mutate(route: host, operation: request, key: key)
            } else {
                reply = try await HolyHostLinkHostsAdapter.routes.perform(route: host, operation: operation)
            }
            if operation.kind == .workerPreflight {
                if operation.arguments["runtime"] == "antigravity" {
                    return .init(stdout: try reply.require("readiness"), stderr: "", exitCode: 0)
                }
                if operation.arguments["directory"] != nil {
                    return .init(stdout: "", stderr: "", exitCode: try reply.require("exists") == "true" ? 0 : 1)
                }
                let path = try reply.require("path")
                return .init(stdout: path.isEmpty ? "" : "HOLY_WORKER_EXECUTABLE=\(path)\n", stderr: "", exitCode: path.isEmpty ? 1 : 0)
            }
            guard [.boardState, .boardEstate, .boardLocate, .boardAction].contains(operation.kind),
                  let code = Int32(try reply.require("exit_code")) else {
                throw HolyHostLinkFailure(code: "invalid_response", stage: "board")
            }
            return .init(stdout: try reply.require("stdout"), stderr: try reply.require("stderr"), exitCode: code)
        }
        let process = Process()
        let directMannaCore = isDirectMannaCoreRead(invocation.arguments)
            ? directMannaCoreExecutable(forAgentDoPath: invocation.executablePath)
            : nil
        if let directMannaCore {
            process.executableURL = URL(fileURLWithPath: directMannaCore)
            process.arguments = Array(invocation.arguments.dropFirst())
        } else {
            process.executableURL = URL(fileURLWithPath: invocation.executablePath)
            process.arguments = invocation.arguments
        }
        if let currentDirectoryPath = invocation.currentDirectoryPath {
            process.currentDirectoryURL = URL(fileURLWithPath: currentDirectoryPath)
        }

        var environment = ProcessInfo.processInfo.environment
        // Overlay Holy's claim identity, but preserve runtime markers. Manna
        // must refuse operator elevation if an agent launched this process.
        for key in ["MANNA_SESSION_ID", "MANNA_SESSION_TOKEN", "MANNA_OPERATOR"] {
            environment.removeValue(forKey: key)
        }
        environment.merge(invocation.environment) { _, holyValue in holyValue }
        if HolyMannaBoardClient.stateLinkedRoots(invocation.arguments) != nil,
           environment["MANNA_STATE_AGENT_DO"] == nil,
           !invocation.executablePath.isEmpty {
            environment["MANNA_STATE_AGENT_DO"] = invocation.executablePath
        }
        process.environment = environment

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        let stdin = invocation.stdin.map { _ in Pipe() }
        if let stdin {
            process.standardInput = stdin
        } else {
            process.standardInput = FileHandle.nullDevice
        }

        let continuationBox = HolyMannaContinuationBox()
        return try await withCheckedThrowingContinuation { continuation in
            continuationBox.store(continuation)
            let stdoutBox = HolyMannaDataBox()
            let stderrBox = HolyMannaDataBox()
            let drainGroup = DispatchGroup()

            process.terminationHandler = { finished in
                drainGroup.notify(queue: .global(qos: .utility)) {
                    let stdoutData = stdoutBox.take()
                    let stderrData = stderrBox.take()
                    guard stdoutData.count <= maximumOutputBytes,
                          stderrData.count <= maximumOutputBytes else {
                        continuationBox.resume(throwing: HolyMannaBoardClientError.outputTooLarge(
                            invocation.displayCommand
                        ))
                        return
                    }
                    continuationBox.resume(returning: .init(
                        stdout: String(bytes: stdoutData, encoding: .utf8) ?? "",
                        stderr: String(bytes: stderrData, encoding: .utf8) ?? "",
                        exitCode: finished.terminationStatus
                    ))
                }
            }

            do {
                try process.run()
            } catch {
                continuationBox.resume(throwing: HolyMannaBoardClientError.launchFailed(
                    holyDetailedProcessLaunchErrorDescription(error)
                ))
                return
            }

            drainGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                stdoutBox.store(stdout.fileHandleForReading.readDataToEndOfFile())
                drainGroup.leave()
            }
            drainGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                stderrBox.store(stderr.fileHandleForReading.readDataToEndOfFile())
                drainGroup.leave()
            }

            if let input = invocation.stdin, let stdin {
                DispatchQueue.global(qos: .utility).async {
                    do {
                        try stdin.fileHandleForWriting.write(contentsOf: input)
                    } catch {
                        // The command's exit and stderr remain the canonical
                        // failure receipt. Never retry a board mutation here.
                    }
                    try? stdin.fileHandleForWriting.close()
                }
            }

            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                guard continuationBox.resume(throwing: HolyMannaBoardClientError.timedOut(
                    invocation.displayCommand
                )) else { return }
                if process.isRunning {
                    process.terminate()
                }
            }
        }
    }
}

private final class HolyMannaDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func store(_ value: Data) {
        lock.lock()
        data = value
        lock.unlock()
    }

    func take() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

private final class HolyMannaContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<HolyMannaProcessOutput, Error>?
    private var completed = false

    func store(_ continuation: CheckedContinuation<HolyMannaProcessOutput, Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    @discardableResult
    func resume(returning output: HolyMannaProcessOutput) -> Bool {
        complete { $0.resume(returning: output) }
    }

    @discardableResult
    func resume(throwing error: Error) -> Bool {
        complete { $0.resume(throwing: error) }
    }

    private func complete(_ body: (CheckedContinuation<HolyMannaProcessOutput, Error>) -> Void) -> Bool {
        lock.lock()
        guard !completed, let continuation else {
            lock.unlock()
            return false
        }
        completed = true
        self.continuation = nil
        lock.unlock()
        body(continuation)
        return true
    }
}

private func posixQuote(_ value: String) -> String {
    value.isEmpty
        ? "''"
        : "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
}
