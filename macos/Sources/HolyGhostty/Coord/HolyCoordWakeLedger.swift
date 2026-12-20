import Darwin
import Foundation

/// One coord ledger: a repository root, local or on a Host Link route.
struct HolyCoordWakeBoard: Hashable, Sendable {
    let root: String
    /// SSH destination when the board lives on a remote host; nil locally.
    let route: String?

    var isRemote: Bool { route != nil }
    var label: String { route.map { "\($0):\(root)" } ?? root }
}

enum HolyCoordWakeOutcome: String, Sendable, Equatable {
    case submitted, unknown, failed, released
}

struct HolyCoordWakeLedgerListing: Equatable, Sendable {
    let list: HolyCoordWakeDemandList
    /// The hostname of the machine the ledger was read on. Remote helpers report
    /// theirs; locally Holy supplies its own names.
    let hostName: String?

    /// Who Coord says this consumer is (`consumer.agent_id`). Coord maps the
    /// pinned name to its own id; requests carry that id, so ownership is
    /// decided on it and never on the name Holy passed in.
    var canonicalConsumer: String? {
        guard let value = list.consumer?.agentId?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

enum HolyCoordWakeLedgerError: Error, Equatable, LocalizedError {
    /// agent-do is missing or the installed build lacks `coord-wake/1`.
    case unavailable(String)
    case malformed(String)
    case transport(String)

    var errorDescription: String? {
        switch self {
        case let .unavailable(detail): "coord wake contract unavailable: \(detail)"
        case let .malformed(detail): "coord wake reply malformed: \(detail)"
        case let .transport(detail): "coord wake transport: \(detail)"
        }
    }
}

/// The coord-wake/1 verbs. Every implementation runs agent-do's own CLI; Holy
/// never edits the ledger files.
protocol HolyCoordWakeLedger: Sendable {
    func declareReadOnlyRole(board: HolyCoordWakeBoard) async throws
    func list(board: HolyCoordWakeBoard) async throws -> HolyCoordWakeLedgerListing
    func request(board: HolyCoordWakeBoard, dropID: String, revision: Int?, after: String?, evidence: String?) async throws -> HolyCoordWakeReply
    func waiting(board: HolyCoordWakeBoard, dropID: String, requestID: String, reason: String) async throws -> HolyCoordWakeReply
    func dispatching(board: HolyCoordWakeBoard, dropID: String, requestID: String, evidence: String) async throws -> HolyCoordWakeReply
    func outcome(board: HolyCoordWakeBoard, dropID: String, requestID: String, outcome: HolyCoordWakeOutcome, evidence: String) async throws -> HolyCoordWakeReply
}

/// The fixed argv of every verb. Shared by the local runner and mirrored by the
/// Host Link helper's `coord.wake` validator, so both sides speak one vocabulary.
enum HolyCoordWakeVerb: Equatable, Sendable {
    case list
    case role
    case request(dropID: String, revision: Int?, after: String?, evidence: String?)
    case waiting(dropID: String, requestID: String, reason: String)
    case dispatching(dropID: String, requestID: String, evidence: String)
    case outcome(dropID: String, requestID: String, outcome: HolyCoordWakeOutcome, evidence: String)

    var arguments: [String] {
        switch self {
        case .list:
            return ["coord", "drops", "--wake", "--json"]
        case .role:
            return ["coord", "role", "set", "overseer", "--territory", "."]
        case let .request(dropID, revision, after, evidence):
            var command = ["coord", "drop", "wake", dropID]
            if let revision { command += ["--revision", String(revision)] }
            if let after, let evidence { command += ["--after", after, "--evidence", evidence] }
            return command + ["--json"]
        case let .waiting(dropID, requestID, reason):
            return ["coord", "drop", "wake", dropID, "--request", requestID, "--waiting", reason, "--json"]
        case let .dispatching(dropID, requestID, evidence):
            return ["coord", "drop", "wake", dropID, "--request", requestID, "--dispatching", evidence, "--json"]
        case let .outcome(dropID, requestID, outcome, evidence):
            return ["coord", "drop", "wake", dropID, "--request", requestID, "--outcome", outcome.rawValue, "--evidence", evidence, "--json"]
        }
    }

    /// The typed Host Link form of the same verb.
    var hostLinkArguments: [String: String] {
        switch self {
        case .list: return ["verb": "list"]
        case .role: return ["verb": "role"]
        case let .request(dropID, revision, after, evidence):
            var fields = ["verb": "request", "drop_id": dropID]
            if let revision { fields["revision"] = String(revision) }
            if let after, let evidence { fields["after"] = after; fields["evidence"] = evidence }
            return fields
        case let .waiting(dropID, requestID, reason):
            return ["verb": "waiting", "drop_id": dropID, "request_id": requestID, "waiting": reason]
        case let .dispatching(dropID, requestID, evidence):
            return ["verb": "dispatching", "drop_id": dropID, "request_id": requestID, "dispatching": evidence]
        case let .outcome(dropID, requestID, outcome, evidence):
            return ["verb": "outcome", "drop_id": dropID, "request_id": requestID, "outcome": outcome.rawValue, "evidence": evidence]
        }
    }

    var isRead: Bool {
        switch self {
        case .list, .role: true
        default: false
        }
    }
}

/// Runs the verbs through agent-do: locally with Holy's own process as the
/// consumer anchor, remotely through the typed `coord.wake` operation whose
/// helper is the consumer's process on that host.
final class HolyCoordWakeCLILedger: HolyCoordWakeLedger, @unchecked Sendable {
    typealias LocalRunner = @Sendable (HolyMannaProcessInvocation, TimeInterval) async throws -> HolyMannaProcessOutput
    typealias RemoteRunner = @Sendable (String, HolyHostLinkOperation) async throws -> HolyHostLinkOperationResult
    typealias BinaryLocator = @Sendable () async -> String?
    typealias Identity = @Sendable () throws -> String

    /// Everything agent-do, coord or manna would read as the caller's own
    /// harness identity (agent-do `PROBE_STRIP`, coord `THREAD_CANDIDATES` and
    /// `detect_runtime`, manna's session pins). Holy is often launched from an
    /// agent's shell and inherits that agent's environment; its consumer must
    /// never register as that agent, carry its claim proof, or anchor to its
    /// pane. The Host Link helper strips the same names (`COORD_CONSUMER_STRIP`).
    static let strippedEnvironment = [
        "MANNA_SESSION_ID", "MANNA_SESSION_TOKEN", "MANNA_OPERATOR", "CLAUDE_SESSION_ID", "CLAUDE_CODE_SESSION_ID",
        "CLAUDE_THREAD_ID", "CLAUDE_AGENT_ID", "CLAUDECODE", "CODEX_THREAD_ID",
        "OPENCODE_SESSION_ID", "OPENCODE", "OPENCODE_CLIENT",
        "ANTIGRAVITY_CONVERSATION_ID", "AGY_SESSION_ID",
        "TMUX", "TMUX_PANE",
        "AGENT_DO_COORD_SESSION", "AGENT_DO_COORD_PID", "AGENT_DO_COORD_PID_START", "AGENT_DO_COORD_RUNTIME",
        "AGENT_DO_COORD_MODEL", "AGENT_DO_COORD_WAKE_RUNTIMES",
    ] + HolyRuntimeRegistry.sessionIdentityEnvironmentKeys
    /// Coord's runtime label for a participant that is no agent harness (`RUNTIMES`).
    static let consumerRuntime = "other"
    static let deliverableRuntimesHeader = "claude,antigravity,codex,opencode"

    private let identity: Identity
    private let localRunner: LocalRunner
    private let remoteRunner: RemoteRunner
    private let locateBinary: BinaryLocator
    private let lock = NSLock()
    private var ownStart: String?
    private var resolvedIdentity: String?

    /// Reads and ledger writes reuse the Board's existing agent-do budgets.
    static var readTimeout: TimeInterval { HolyMannaBoardClient.estateTimeout }
    static var writeTimeout: TimeInterval { HolyMannaBoardClient.mutationTimeout }
    /// The Board client's stderr detail bound (`HolyMannaBoardClient.checkedRun` keeps 400 characters).
    static let diagnosticTailCharacters = 400

    /// `identity` is the durable install identity. It is resolved at the first
    /// ledger call, not at construction, so building the adapter writes nothing.
    init(
        identity: @escaping Identity,
        localRunner: @escaping LocalRunner = { try await HolyMannaProcessRunner.run($0, $1) },
        remoteRunner: @escaping RemoteRunner = { try await HolyHostLinkHostsAdapter.routes.perform(route: $0, operation: $1) },
        locateBinary: @escaping BinaryLocator = { await HolyBoardExecutableResolver.agentDo.binaryPath() }
    ) {
        self.identity = identity
        self.localRunner = localRunner
        self.remoteRunner = remoteRunner
        self.locateBinary = locateBinary
    }

    /// The name Holy pins as `AGENT_DO_COORD_SESSION`. Coord's own id for it
    /// comes back in every listing and receipt; that id decides ownership.
    func consumerName() throws -> String {
        if let cached = lock.withLock({ resolvedIdentity }) { return cached }
        let value: String
        do {
            value = try identity()
        } catch let error as HolyCoordWakeLedgerError {
            throw error
        } catch {
            throw HolyCoordWakeLedgerError.unavailable("consumer identity: \(error.localizedDescription)")
        }
        guard HolyCoordWakeContract.isConsumerIdentity(value) else {
            throw HolyCoordWakeLedgerError.unavailable("consumer identity \(value) is not a Holy install identity")
        }
        lock.withLock { resolvedIdentity = value }
        return value
    }

    /// The local invocation: `env -u` removes every inherited harness identity,
    /// then agent-do runs as Holy's own consumer anchored to Holy's pid.
    static func localInvocation(binary: String, verb: HolyCoordWakeVerb, root: String, consumer: String,
                                processID: Int32, processStart: String) -> HolyMannaProcessInvocation {
        .init(
            executablePath: "/usr/bin/env",
            arguments: strippedEnvironment.flatMap { ["-u", $0] } + [
                "AGENT_DO_COORD_SESSION=" + consumer, "AGENT_DO_COORD_PID=" + String(processID),
                "AGENT_DO_COORD_PID_START=" + processStart, "AGENT_DO_COORD_RUNTIME=" + consumerRuntime,
                "AGENT_DO_COORD_WAKE_RUNTIMES=" + deliverableRuntimesHeader, binary,
            ] + verb.arguments,
            currentDirectoryPath: root, environment: [:], stdin: nil,
            displayCommand: "agent-do " + verb.arguments.joined(separator: " "))
    }

    func declareReadOnlyRole(board: HolyCoordWakeBoard) async throws {
        _ = try await run(.role, board: board)
    }

    func list(board: HolyCoordWakeBoard) async throws -> HolyCoordWakeLedgerListing {
        let reply = try await run(.list, board: board)
        guard reply.exitCode == 0 else {
            throw Self.failure(reply, verb: .list, board: board)
        }
        do {
            let list = try HolyCoordWakeDemandList.decode(Data(reply.stdout.utf8))
            guard list.contract == nil || list.contract == HolyCoordWakeContract.version else {
                throw HolyCoordWakeLedgerError.unavailable("contract \(list.contract ?? "?") is not \(HolyCoordWakeContract.version)")
            }
            return .init(list: list, hostName: reply.hostName)
        } catch let error as HolyCoordWakeLedgerError {
            throw error
        } catch {
            throw HolyCoordWakeLedgerError.malformed("drops --wake: \(error)")
        }
    }

    func request(board: HolyCoordWakeBoard, dropID: String, revision: Int?, after: String?, evidence: String?) async throws -> HolyCoordWakeReply {
        try await reply(.request(dropID: dropID, revision: revision, after: after, evidence: evidence), board: board)
    }

    func waiting(board: HolyCoordWakeBoard, dropID: String, requestID: String, reason: String) async throws -> HolyCoordWakeReply {
        try await reply(.waiting(dropID: dropID, requestID: requestID, reason: reason), board: board)
    }

    func dispatching(board: HolyCoordWakeBoard, dropID: String, requestID: String, evidence: String) async throws -> HolyCoordWakeReply {
        try await reply(.dispatching(dropID: dropID, requestID: requestID, evidence: evidence), board: board)
    }

    func outcome(board: HolyCoordWakeBoard, dropID: String, requestID: String, outcome: HolyCoordWakeOutcome, evidence: String) async throws -> HolyCoordWakeReply {
        try await reply(.outcome(dropID: dropID, requestID: requestID, outcome: outcome, evidence: evidence), board: board)
    }

    struct Output: Equatable, Sendable {
        let stdout: String
        let stderr: String
        let exitCode: Int32
        let hostName: String?
    }

    private func reply(_ verb: HolyCoordWakeVerb, board: HolyCoordWakeBoard) async throws -> HolyCoordWakeReply {
        let output = try await run(verb, board: board)
        do {
            return try HolyCoordWakeReply.decode(Data(output.stdout.utf8))
        } catch {
            throw Self.failure(output, verb: verb, board: board)
        }
    }

    private func run(_ verb: HolyCoordWakeVerb, board: HolyCoordWakeBoard) async throws -> Output {
        let timeout = verb.isRead ? Self.readTimeout : Self.writeTimeout
        let consumer = try consumerName()
        if let route = board.route {
            var arguments = verb.hostLinkArguments
            arguments["directory"] = board.root
            arguments["consumer"] = consumer
            do {
                let result = try await remoteRunner(route, .init(kind: .coordWake, arguments: arguments, budgetMilliseconds: Int(timeout * 1000)))
                return .init(stdout: try result.require("stdout"), stderr: try result.require("stderr"),
                             exitCode: Int32(try result.require("exit_code")) ?? -1, hostName: result.values["host"])
            } catch let error as HolyCoordWakeLedgerError {
                throw error
            } catch let failure as HolyHostLinkFailure {
                if failure.code == "dependency_missing" { throw HolyCoordWakeLedgerError.unavailable("agent-do is not installed on \(route)") }
                throw HolyCoordWakeLedgerError.transport(failure.localizedDescription)
            } catch {
                throw HolyCoordWakeLedgerError.transport(String(describing: error))
            }
        }
        guard let binary = await locateBinary() else {
            throw HolyCoordWakeLedgerError.unavailable("agent-do was not found in Holy's runtime environment")
        }
        let invocation = Self.localInvocation(binary: binary, verb: verb, root: board.root, consumer: consumer,
                                              processID: getpid(), processStart: await ownProcessStart())
        do {
            let output = try await localRunner(invocation, timeout)
            return .init(stdout: output.stdout, stderr: output.stderr, exitCode: output.exitCode, hostName: nil)
        } catch let error as HolyMannaBoardClientError {
            throw HolyCoordWakeLedgerError.transport(error.localizedDescription)
        }
    }

    /// `ps -o lstart=` of Holy's own pid, the same anchor coord verifies.
    private func ownProcessStart() async -> String {
        if let cached = lock.withLock({ ownStart }) { return cached }
        let probe = HolyMannaProcessInvocation(executablePath: "/bin/ps", arguments: ["-p", String(getpid()), "-o", "lstart="],
                                               currentDirectoryPath: nil, environment: [:], stdin: nil, displayCommand: "ps lstart")
        let value = (try? await localRunner(probe, Self.readTimeout))?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        lock.withLock { ownStart = value }
        return value
    }

    private static func failure(_ output: Output, verb: HolyCoordWakeVerb, board: HolyCoordWakeBoard) -> HolyCoordWakeLedgerError {
        let stderr = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if stderr.contains("unrecognized arguments: --wake") || stderr.contains("invalid choice: 'wake'") {
            return .unavailable("the agent-do serving \(board.label) predates \(HolyCoordWakeContract.version)")
        }
        let tail = stderr.split(separator: "\n").last.map(String.init) ?? "exit \(output.exitCode) without a reply"
        let command = verb.arguments.prefix(while: { !$0.hasPrefix("-") }).joined(separator: " ")
        return .malformed("\(command) on \(board.label): \(String(tail.prefix(diagnosticTailCharacters)))")
    }
}
