import Darwin
import Foundation
import Testing
@testable import Ghostty

/// Finds an `agent-do` that speaks coord-wake/1. The contract is not merged
/// yet, so the installed CLI refuses `--wake`; the contract's own checkout
/// beside this repository does not.
enum HolyCoordWakeRealCLI {
    static let repositoryRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The login shell's PATH, as Holy's own agent-do calls resolve tools.
    static let loginPath: String = run("/bin/zsh", ["-lc", "printf %s \"$PATH\""], environment: ProcessInfo.processInfo.environment).stdout

    static let agentDo: String? = {
        let workspace = repositoryRoot.deletingLastPathComponent()
        var candidates = [ProcessInfo.processInfo.environment["HOLY_COORD_WAKE_AGENT_DO"]].compactMap { $0 }
        candidates += ["agent-do-mn-88d1ac-coord-wake/agent-do", "agent-do/agent-do"].map { workspace.appendingPathComponent($0).path }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("holy-coord-probe-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        return candidates.first { path in
            FileManager.default.isExecutableFile(atPath: path)
                && run(path, ["coord", "drops", "--help"], environment: baseEnvironment(home: scratch.path)).stdout.contains("--wake")
        }
    }()

    /// No harness identity of whoever started the tests, a private HOME, no telemetry.
    static func baseEnvironment(home: String) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment.filter { key, _ in
            !["MANNA_", "AGENT_DO_", "CLAUDE", "CODEX_", "TMUX"].contains { key.hasPrefix($0) }
        }
        environment["PATH"] = loginPath
        environment.merge(privateEnvironment(home: home)) { _, new in new }
        return environment
    }

    static func privateEnvironment(home: String) -> [String: String] {
        ["HOME": home, "AGENT_DO_HOME": home + "/agent-do", "AGENT_DO_TELEMETRY_SUPPRESS": "1", "AGENT_DO_HOOK_AI": "off"]
    }

    @discardableResult
    static func run(_ executable: String, _ arguments: [String], environment: [String: String], directory: String? = nil) -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
        let (out, err) = (Pipe(), Pipe())
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "", String(describing: error)) }
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        let stderr = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(bytes: stdout, encoding: .utf8) ?? "", String(bytes: stderr, encoding: .utf8) ?? "")
    }

    static func processStart(_ pid: Int32) -> String {
        run("/bin/ps", ["-p", String(pid), "-o", "lstart="], environment: [:]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A private board served by the real coord CLI: a git repository, a private
/// HOME, a live fixture process standing in for the worker's harness, and one
/// action drop addressed to it. Nothing here is a real board or a real worker.
final class HolyCoordWakeRealBoard: @unchecked Sendable {
    let agentDo: String
    let root: URL
    let board: URL
    let home: URL
    let workerSession = UUID().uuidString.lowercased()
    let workerPane = "%5"
    private(set) var workerAgent = ""
    private(set) var dropID = ""
    private var processes: [Process] = []
    let worker: Process

    init() throws {
        agentDo = try #require(HolyCoordWakeRealCLI.agentDo)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("holy-coord-real-" + UUID().uuidString)
        board = root.appendingPathComponent("board")
        home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: board, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        #expect(HolyCoordWakeRealCLI.run("/usr/bin/git", ["init", "-q", board.path], environment: HolyCoordWakeRealCLI.baseEnvironment(home: home.path)).status == 0)
        worker = Process()
        worker.executableURL = URL(fileURLWithPath: "/bin/sleep")
        worker.arguments = ["600"]
        try worker.run()
        processes.append(worker)
        // The worker's own process registers itself, as a Claude session in a tmux pane does.
        let touched = try cli(["coord", "touch", "--json"], identity: workerIdentity())
        workerAgent = try #require((touched["agent"] as? [String: Any])?["agent_id"] as? String)
        let owner = identity("owner-" + String(UUID().uuidString.lowercased().prefix(8)), pid: getpid())
        let added = try cli(["coord", "drop", "add", ".dev/fixture-approval.md", "--for", workerAgent, "--action", "--note", "fixture approval", "--json"], identity: owner)
        dropID = try #require((added["drop"] as? [String: Any])?["id"] as? String)
    }

    func close() {
        for process in processes where process.isRunning { process.terminate() }
        for process in processes { process.waitUntilExit() }
        try? FileManager.default.removeItem(at: root)
    }

    /// A live process this fixture owns, for a coord participant to anchor to.
    func anchor() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["600"]
        try process.run()
        processes.append(process)
        return process
    }

    func identity(_ session: String, pid: Int32) -> [String: String] {
        ["AGENT_DO_COORD_SESSION": session, "AGENT_DO_COORD_PID": String(pid), "AGENT_DO_COORD_PID_START": HolyCoordWakeRealCLI.processStart(pid)]
    }

    func workerIdentity() -> [String: String] {
        identity(workerSession, pid: worker.processIdentifier).merging(["TMUX_PANE": workerPane, "CLAUDECODE": "1"]) { _, new in new }
    }

    /// One raw CLI call as some other coord participant (the worker, a drop owner, an earlier Holy build).
    @discardableResult
    func cli(_ arguments: [String], identity: [String: String]) throws -> [String: Any] {
        let environment = HolyCoordWakeRealCLI.baseEnvironment(home: home.path).merging(identity) { _, new in new }
        let result = HolyCoordWakeRealCLI.run(agentDo, arguments, environment: environment, directory: board.path)
        let object = try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any]
        return try #require(object, "agent-do \(arguments.joined(separator: " ")) exited \(result.status): \(result.stderr)")
    }

    /// The coord store's own agent records.
    func agents() throws -> [String: [String: Any]] {
        let url = board.appendingPathComponent(".git/agent-do/coord/agents.json")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try #require((object["agents"] as? [String: [String: Any]]) ?? (object as? [String: [String: Any]]))
    }

    var wakeBoard: HolyCoordWakeBoard { .init(root: board.path, route: nil) }

    func facts(lifecycle: HolyAgentLifecycleState = .finished, age: TimeInterval = 120, reason: String = "turn-finished", now: Date = Date()) -> HolyCoordWakeSessionFacts {
        let evidence = HolyCoordWakeSessionEvidence(
            runtime: .claude, lifecycle: lifecycle, lifecycleOccurredAt: now.addingTimeInterval(-age), lifecycleReasonCode: reason,
            lifecycleSource: "claude", processExited: false, producerProcessAlive: true, harnessSessionID: workerSession, paneIDs: [workerPane])
        return .init(sessionID: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
                     launchSpec: .localTmuxClientShell(title: "worker", workingDirectory: board.path), evidence: evidence, boardRoot: board.path)
    }
}

/// One Holy install: its own database (identity and send journal), the
/// production ledger adapter running the real CLI, and a fixture transport.
@MainActor
final class HolyCoordWakeRealInstall {
    let databaseURL: URL
    let ledger: HolyCoordWakeCLILedger
    let journal: HolyCoordWakeDatabaseJournal
    var transport = HolyCoordWakeTransportFixture()
    private let board: HolyCoordWakeRealBoard

    /// `leaking` is what the process that launched Holy left in its environment.
    init(_ board: HolyCoordWakeRealBoard, leaking: [String: String] = [:]) throws {
        self.board = board
        databaseURL = board.root.appendingPathComponent("holy-" + UUID().uuidString + ".sqlite3")
        let database = try HolyDatabase.open(at: databaseURL)
        try HolyDatabaseMigrator.migrate(database)
        database.close()
        let url = databaseURL
        let overlay = HolyCoordWakeRealCLI.privateEnvironment(home: board.home.path)
            .merging(["PATH": HolyCoordWakeRealCLI.loginPath]) { _, new in new }.merging(leaking) { _, new in new }
        let agentDo = board.agentDo
        ledger = HolyCoordWakeCLILedger(
            identity: { try HolyCoordWakeConsumerIdentityStore(databaseURL: url).identity() },
            localRunner: { invocation, timeout in
                // The production invocation, byte for byte, in a private HOME.
                try await HolyMannaProcessRunner.run(.init(
                    executablePath: invocation.executablePath, arguments: invocation.arguments,
                    currentDirectoryPath: invocation.currentDirectoryPath,
                    environment: invocation.environment.merging(overlay) { _, new in new },
                    stdin: nil, displayCommand: invocation.displayCommand), timeout)
            },
            remoteRunner: { _, _ in throw HolyHostLinkFailure(code: "unused", stage: "test") },
            locateBinary: { agentDo })
        journal = HolyCoordWakeDatabaseJournal(databaseURL: databaseURL)
    }

    /// A consumer object over this install's durable state. Building another one is a restart.
    func consumer(_ facts: HolyCoordWakeFactsBox, now: @escaping () -> Date = Date.init) -> HolyCoordWakeConsumer {
        .init(ledger: ledger, transport: transport, journal: journal, deliveryHostNames: HolyWorkspaceStore.localDeliveryHostNames(),
              now: now, facts: { [facts.value] })
    }

    func listing() async throws -> HolyCoordWakeLedgerListing { try await ledger.list(board: board.wakeBoard) }

    /// The demand for the fixture drop, wherever the ledger lists it.
    func demand() async throws -> HolyCoordWakeDemand {
        let list = try await listing().list
        return try #require((list.demands + list.held).first { $0.drop.id == board.dropID })
    }
}

/// The production consumer and ledger adapter against the real coord CLI.
/// Only the transport is a fixture: no frame leaves this process.
@MainActor
@Suite(.serialized, .enabled(if: HolyCoordWakeRealCLI.agentDo != nil, "no agent-do with coord-wake/1 beside this checkout"))
struct HolyCoordWakeRealContractTests {
    @Test func twoInstallsAreTwoConsumersAndABusyWorkersReservationContinuesWhenItGoesIdle() async throws {
        let board = try HolyCoordWakeRealBoard()
        defer { board.close() }
        var now = Date()
        // The Studio's Holy was launched from the worker's own shell: that session's pane, session
        // id and manna pins are all in its environment.
        let studio = try HolyCoordWakeRealInstall(board, leaking: [
            "TMUX_PANE": board.workerPane, "TMUX": "/tmp/tmux-501/default,1,0", "CLAUDE_SESSION_ID": board.workerSession,
            "CLAUDE_CODE_SESSION_ID": board.workerSession, "CLAUDECODE": "1", "MANNA_SESSION_ID": "claude-leaked",
            "AGENT_DO_COORD_SESSION": board.workerSession, "AGENT_DO_COORD_RUNTIME": "claude",
        ])
        let macbook = try HolyCoordWakeRealInstall(board)
        let (studioName, macbookName) = (try studio.ledger.consumerName(), try macbook.ledger.consumerName())
        #expect(studioName != macbookName)

        // Coord's own ids for the two installs: distinct, and one to one with the pinned names.
        let studioID = try #require(try await studio.listing().canonicalConsumer)
        let macbookID = try #require(try await macbook.listing().canonicalConsumer)
        #expect(studioID != macbookID)
        #expect(studioID == "session-" + studioName && macbookID == "session-" + macbookName)

        // The worker is busy: the Studio reserves the demand and records why it waits.
        // Fixture evidence and readiness share one clock, regardless of real CLI latency.
        let facts = HolyCoordWakeFactsBox(board.facts(lifecycle: .working, age: 30, reason: "tool-complete", now: now))
        let studioConsumer = studio.consumer(facts, now: { now })
        await studioConsumer.pollOnce()
        #expect(studio.transport.frames == 0)
        #expect(studioConsumer.status(for: facts.value.sessionID)?.phase == .queued)
        var demand = try await macbook.demand()
        #expect(demand.notification.state == "pending readiness")
        #expect(demand.notification.request?.consumer == studioID, "Coord names the holder by its own id")
        #expect(demand.notification.request?.waiting?.reason == "busy: working for 30 s")
        let requestID = try #require(demand.notification.request?.id)
        #expect(try studio.journal.load(requestID: requestID)?.consumer == studioID)

        // The same evidence becomes 31 seconds old solely by advancing readiness's clock.
        // This reproduces the former race without sleeping or relaxing the reason contract.
        now = now.addingTimeInterval(1)
        await studioConsumer.pollOnce()
        demand = try await macbook.demand()
        #expect(demand.notification.state == "pending readiness")
        #expect(demand.notification.request?.id == requestID)
        #expect(demand.notification.request?.consumer == studioID)
        #expect(demand.notification.request?.waiting?.reason == "busy: working for 31 s")
        #expect(studioConsumer.status(for: facts.value.sessionID)?.phase == .queued)
        #expect(studio.transport.frames == 0)

        // The MacBook's Holy sees another consumer's reservation. It neither takes it nor sends.
        let idle = HolyCoordWakeFactsBox(board.facts(now: now))
        let macbookConsumer = macbook.consumer(idle, now: { now })
        await macbookConsumer.pollOnce()
        #expect(macbookConsumer.status(for: idle.value.sessionID)?.phase == .heldByOther)
        #expect(macbook.transport.frames == 0)
        #expect(try macbook.journal.all().isEmpty)

        // The worker goes idle. The Studio recognizes its own reservation under Coord's id and
        // delivers once, to exactly the recipient Coord's dispatch receipt pinned.
        facts.value = board.facts(now: now)
        await studioConsumer.pollOnce()
        #expect(studio.transport.frames == 1)
        let target = try #require(studio.transport.delivered.first)
        #expect(target.requestID == requestID && target.expectedPID == Int(board.worker.processIdentifier))
        #expect(target.expectedPIDStart == HolyCoordWakeRealCLI.processStart(board.worker.processIdentifier))
        #expect(target.expectedSession == board.workerSession && target.pane == board.workerPane)
        #expect(target.instruction == HolyCoordWakeContract.fallbackInstruction)
        demand = try await macbook.demand()
        #expect(demand.notification.state == "submitted")
        #expect(demand.notification.request?.outcome?.state == "submitted" && demand.notification.request?.outcome?.by == studioID)
        let pinned = try #require(demand.notification.request?.dispatch?.recipient)
        #expect(pinned.pid == target.expectedPID && pinned.pidStart == target.expectedPIDStart && pinned.session == target.expectedSession && pinned.pane == target.pane)
        // A submission is a transport fact. Only the worker's own ack acknowledges.
        #expect(demand.acknowledged == nil)
        let entry = try #require(try studio.journal.load(requestID: requestID))
        #expect(entry.step == .receiptRecorded && entry.outcome == "submitted" && entry.recipient?.pid == target.expectedPID)

        await studioConsumer.pollOnce()
        await macbookConsumer.pollOnce()
        #expect(studio.transport.frames == 1 && macbook.transport.frames == 0)

        // The consumer registered as itself: no pane, no claim proof, not a harness; and the
        // worker whose environment leaked into it is still one live, exactly resolved recipient.
        let agents = try board.agents()
        let record = try #require(agents[studioID])
        #expect(record["identity_raw"] as? String == studioName && record["runtime"] as? String == "other")
        #expect(record["pane"] == nil || record["pane"] is NSNull)
        #expect(record["manna"] == nil || record["manna"] is NSNull)
        #expect(agents[board.workerAgent]?["dead"] == nil)
        #expect(demand.recipient.state == "resolved" && demand.recipient.agentId == board.workerAgent)
        // Coord wrote the host name the kernel reports; Holy's own list of its names contains it.
        let host = try #require(demand.recipientHarness?.host)
        #expect(HolyWorkspaceStore.localDeliveryHostNames().contains { $0.caseInsensitiveCompare(host) == .orderedSame })

        // The worker reads coord and acks. Holy reports it and still sends nothing.
        try board.cli(["coord", "drop", "ack", board.dropID, "--json"], identity: board.workerIdentity())
        await studioConsumer.pollOnce()
        #expect(studioConsumer.status(for: facts.value.sessionID)?.phase == .acknowledged)
        #expect(studio.transport.frames == 1)
    }

    @Test func aRestartAfterACrashInsideTheTransportStaysUnknownAndCoordRefusesAnotherRequest() async throws {
        let board = try HolyCoordWakeRealBoard()
        defer { board.close() }
        let install = try HolyCoordWakeRealInstall(board)
        let identity = try install.ledger.consumerName()
        let facts = HolyCoordWakeFactsBox(board.facts())
        // The frame leaves and Holy dies inside the transport call.
        let dying = install.transport
        dying.hangAfterDelivering = true
        let crashed = install.consumer(facts)
        Task { await crashed.pollOnce() }
        while dying.frames == 0 { try await Task.sleep(for: .milliseconds(20)) }
        var demand = try await install.demand()
        #expect(demand.notification.state == "dispatching")
        let requestID = try #require(demand.notification.request?.id)
        let left = try #require(try install.journal.load(requestID: requestID))
        #expect(left.step == .dispatchRecorded && left.outcome == nil && left.recipient?.pid == Int(board.worker.processIdentifier))

        // Restart: the same database, so the same identity and journal; a transport whose send
        // record says nothing about the request.
        #expect(try HolyCoordWakeConsumerIdentityStore(databaseURL: install.databaseURL).identity() == identity)
        install.transport = HolyCoordWakeTransportFixture()
        let restarted = install.consumer(facts)
        await restarted.pollOnce()
        demand = try await install.demand()
        #expect(demand.notification.state == "unknown" && demand.notification.unknown?.how == "recorded")
        #expect(demand.notification.request?.outcome?.state == "unknown")
        #expect(install.transport.receipts.count == 1 && install.transport.frames == 0)
        await restarted.pollOnce()
        await restarted.pollOnce()
        #expect(install.transport.frames == 0 && dying.frames == 1, "one frame from one demand")
        #expect(try await install.demand().notification.state == "unknown")
        // The fence is Coord's own: a new request for this demand is refused while the outcome is unknown.
        let again = try await install.ledger.request(board: board.wakeBoard, dropID: board.dropID, revision: nil, after: nil, evidence: nil)
        #expect(again.refusal?.isOutstandingUnknown == true)
        #expect(again.refusal?.outstanding?.id == requestID)

        // The host's send record for that request speaks: the frame was written.
        install.transport.receiptResults = [.submitted(evidence: "send record \(requestID): frame written", sentAtMilliseconds: nil)]
        await restarted.pollOnce()
        demand = try await install.demand()
        #expect(demand.notification.state == "submitted")
        #expect(demand.notification.request?.outcome?.evidence == "send record \(requestID): frame written")
        #expect(install.transport.frames == 0 && dying.frames == 1)
    }

    @Test func aRequestDispatchedUnderTheHostNameIdentityStaysFencedThroughTheMigration() async throws {
        let board = try HolyCoordWakeRealBoard()
        defer { board.close() }
        // The first build, on this machine: consumer `holy:<hostname>`, which Coord folds to
        // `session-holyalphamac`. It reserved the demand, entered dispatch and never recorded an outcome.
        let anchor = try board.anchor()
        let legacy = board.identity("holy:alpha-mac-studio.local", pid: anchor.processIdentifier)
        let requested = try board.cli(["coord", "drop", "wake", board.dropID, "--json"], identity: legacy)
        let request = try #require(requested["request"] as? [String: Any])
        let requestID = try #require(request["id"] as? String)
        let legacyID = try #require(request["consumer"] as? String)
        #expect(legacyID == "session-holyalphamac")
        try board.cli(["coord", "drop", "wake", board.dropID, "--request", requestID, "--dispatching", "first build", "--json"], identity: legacy)

        // The corrected build opens the same database: the old journal entry is there, the identity is new.
        let install = try HolyCoordWakeRealInstall(board)
        let listed = try await install.demand()
        try install.journal.save(.init(requestID: requestID, demandID: try #require(listed.demandId), dropID: board.dropID,
                                       boardRoot: board.board.path, route: nil, sessionID: nil, step: .dispatchRecorded, updatedAt: Date()))
        let canonical = try #require(try await install.listing().canonicalConsumer)
        #expect(canonical != legacyID)
        let facts = HolyCoordWakeFactsBox(board.facts())
        let consumer = install.consumer(facts)

        // The earlier consumer still reads active: its request is not this consumer's to touch.
        await consumer.pollOnce()
        #expect(try await install.demand().notification.state == "dispatching")
        #expect(install.transport.frames == 0 && install.transport.receipts.isEmpty)
        #expect(consumer.status(for: facts.value.sessionID)?.phase == .uncertain)

        // The earlier Holy process is gone. Coord reads unknown and nothing reclaims it.
        anchor.terminate()
        anchor.waitUntilExit()
        var demand = try await install.demand()
        #expect(demand.notification.state == "unknown" && demand.notification.unknown?.how == "lapsed after dispatch-started")
        #expect(demand.notification.lapsed?.reclaimable == false)
        await consumer.pollOnce()
        #expect(install.transport.frames == 0, "no evidence, no send")
        #expect(install.transport.receipts.count == 1)
        #expect(try await install.demand().notification.state == "unknown")
        let refused = try await install.ledger.request(board: board.wakeBoard, dropID: board.dropID, revision: nil, after: nil, evidence: nil)
        #expect(refused.refusal?.isOutstandingUnknown == true)

        // Evidence that the old request wrote nothing: recorded as a failure by the new consumer,
        // and only then is the demand requested again, under the new identity, and delivered once.
        install.transport.receiptResults = [.notSent(reason: "send record \(requestID): nothing was written")]
        await consumer.pollOnce()
        demand = try await install.demand()
        #expect(demand.notification.state == "wanted", "the established failure reopens the demand")
        #expect(demand.notification.attempts == 1)
        #expect(install.transport.frames == 0, "settling and claiming are separate passes over separate listings")
        let settled = try #require(try install.journal.load(requestID: requestID))
        #expect(settled.step == .receiptRecorded && settled.outcome == "failed")
        await consumer.pollOnce()
        demand = try await install.demand()
        #expect(demand.notification.state == "submitted")
        #expect(demand.notification.request?.consumer == canonical && demand.notification.request?.id != requestID)
        #expect(install.transport.frames == 1)
    }
}
