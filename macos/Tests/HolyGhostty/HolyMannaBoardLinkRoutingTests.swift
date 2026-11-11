import AppKit
import Foundation
import GhosttyKit
import SwiftUI
import Testing
@testable import Ghostty

// mn-8993cd. Two Command-clicks, one failure.
//
// 2026-11-03: `mn-9b4359`, cited in an agent-do conversation, opened the
// Board on `Custom-Coding via eriks-mac-studio-1` with "Storage not
// initialized". The session had been created at the umbrella and moved into
// agent-do; Host Link's census reported the creation register in place of
// the live pane path, so the link started from a directory with no board.
//
// 2026-11-11: `mn-f568d0`, an agent-do item cited in a holy-ghostty session,
// opened the holy-ghostty board filtered to the id with no rows. The origin
// board was real and simply was not the owner.
//
// Both clicks then needed the search of the host's other boards, and both
// searches failed. Measured on the Studio's own estate on 2026-11-11 with
// the production client and the real CLI: 35 registered roots, one of them
// (`fritsch-food`) an empty `.manna` that answers "Storage not initialized".
// That one refusal ended every cross-board search, 39.6 s and 43.3 s in.
// A remote origin never got that far: Host Link answers a directory without
// `.manna` with a typed failure, never the CLI's refusal, and the search read
// it as a transport error.
//
// Nothing here reaches a board, a host, a tmux server or a session. The
// client under test is the production one; only its process runner is
// scripted, with the replies each transport really gives (the remote ones
// measured against the real host helper, pinned by `test_board_archive.py`).

private let citedID = "mn-f568d0"
private let umbrellaRoot = "/Users/fixture/Custom-Coding"
private let wrongRoot = umbrellaRoot + "/holy-ghostty"
private let ownerRoot = umbrellaRoot + "/agent-do"
private let strayRoot = umbrellaRoot + "/fritsch-food"
private let remoteHost = "builder@example.com"
private let linkHosts: [String?] = [nil, remoteHost]

/// How one directory answers `manna state --json`.
private enum LinkBoard: Sendable {
    /// An initialized board holding these item ids.
    case board(ids: [String], status: String = "open", total: Int? = nil)
    /// `.manna` exists and nothing ever initialized it. The CLI refuses in
    /// its own words with exit 2, and Host Link carries that reply unchanged.
    case uninitialized
    /// No `.manna`, or no directory. The local CLI refuses in the same
    /// words; a remote host answers with Host Link's typed failure before
    /// any CLI runs.
    case absent
    /// The command ran and failed for a reason that is not absence.
    case broken(stdout: String, stderr: String, exitCode: Int32)
    /// The transport failed before any reply.
    case unreachable(code: String, stage: String)
}

private enum LinkEstate: Sendable {
    case registry
    case broken(stdout: String, stderr: String, exitCode: Int32)
    case unreachable(code: String, stage: String)
}

/// The shape of the directory a click starts from.
enum HolyMannaLinkOriginShape: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// The umbrella a session was created in: no `.manna`.
    case absent
    /// A directory whose `.manna` was never initialized.
    case uninitialized
    /// A real board that does not hold the cited id.
    case wrongBoard

    var testDescription: String {
        switch self {
        case .absent: "origin without a board"
        case .uninitialized: "origin with an uninitialized .manna"
        case .wrongBoard: "origin board that is not the owner"
        }
    }

    fileprivate var root: String { self == .wrongBoard ? wrongRoot : umbrellaRoot }

    fileprivate var board: LinkBoard {
        switch self {
        case .absent: .absent
        case .uninitialized: .uninitialized
        case .wrongBoard: .board(ids: ["mn-0a0a0a"])
        }
    }

    /// The umbrella is never a registered board.
    fileprivate var isRegistered: Bool { self == .wrongBoard }
}

private typealias OriginShape = HolyMannaLinkOriginShape

/// One host's directories, as the Board client's process runner sees them:
/// process output for a local invocation, the typed Host Link reply for a
/// remote one. Reads can be held so a test decides which one lands first.
private actor LinkHost {
    static let refusal = #"{"success":false,"error":"Storage not initialized. Run 'manna-core init' first."}"#

    fileprivate enum Reply: Sendable {
        case output(HolyMannaProcessOutput)
        case failure(HolyHostLinkFailure)
    }

    private var boards: [String: LinkBoard]
    private let registered: [String]
    private let estate: LinkEstate
    private(set) var calls: [HolyMannaProcessInvocation] = []
    private var stateReads: [String: Int] = [:]
    private(set) var estateReadCount = 0
    private var stateHolds: [String: (ordinal: Int, gate: HolyHostsGate)] = [:]
    private var estateHold: HolyHostsGate?

    /// Every listed directory is registered unless `registered` says otherwise.
    init(_ boards: KeyValuePairs<String, LinkBoard>, registered: [String]? = nil, estate: LinkEstate = .registry) {
        self.boards = Dictionary(uniqueKeysWithValues: boards.map { ($0.key, $0.value) })
        self.registered = registered ?? boards.map(\.key)
        self.estate = estate
    }

    func stateReadCount(_ root: String) -> Int { stateReads[root] ?? 0 }

    /// Holds the nth `manna state` of one directory, counted from one.
    func holdStateRead(_ ordinal: Int, of root: String) -> HolyHostsGate {
        let gate = HolyHostsGate()
        stateHolds[root] = (ordinal, gate)
        return gate
    }

    func holdEstate() -> HolyHostsGate {
        let gate = HolyHostsGate()
        estateHold = gate
        return gate
    }

    fileprivate func admit(_ invocation: HolyMannaProcessInvocation) throws -> (HolyHostsGate?, Reply) {
        calls.append(invocation)
        let remote = invocation.remoteHost != nil
        let isEstate = remote
            ? invocation.remoteOperation?.kind == .boardEstate
            : invocation.arguments == ["manna", "estate", "--json"]
        if isEstate {
            estateReadCount += 1
            switch estate {
            case .registry:
                return (estateHold, .output(.init(stdout: try linkEstateJSON(roots: registered), stderr: "", exitCode: 0)))
            case let .broken(stdout, stderr, exitCode):
                return (estateHold, .output(.init(stdout: stdout, stderr: stderr, exitCode: exitCode)))
            case let .unreachable(code, stage):
                return (estateHold, .failure(.init(code: code, stage: stage)))
            }
        }
        let isState = remote
            ? invocation.remoteOperation?.kind == .boardState
            : invocation.arguments == ["manna", "state", "--json"]
        let root = remote ? invocation.remoteOperation?.arguments["directory"] : invocation.currentDirectoryPath
        guard isState, let root else {
            return (nil, .output(.init(
                stdout: "", stderr: "fixture: unscripted command \(invocation.displayCommand)", exitCode: 64
            )))
        }
        let ordinal = (stateReads[root] ?? 0) + 1
        stateReads[root] = ordinal
        let gate = stateHolds[root].flatMap { $0.ordinal == ordinal ? $0.gate : nil }
        switch boards[root] ?? .absent {
        case let .board(ids, status, total):
            return (gate, .output(.init(
                stdout: try linkBoardJSON(root: root, ids: ids, status: status, total: total), stderr: "", exitCode: 0
            )))
        case .uninitialized:
            return (gate, .output(.init(stdout: Self.refusal, stderr: "", exitCode: 2)))
        case .absent:
            return remote
                ? (gate, .failure(.init(code: "FileNotFoundError", stage: "operation")))
                : (gate, .output(.init(stdout: Self.refusal, stderr: "", exitCode: 2)))
        case let .broken(stdout, stderr, exitCode):
            return (gate, .output(.init(stdout: stdout, stderr: stderr, exitCode: exitCode)))
        case let .unreachable(code, stage):
            return (gate, .failure(.init(code: code, stage: stage)))
        }
    }

    /// The production client over this host.
    nonisolated var client: HolyMannaBoardClient {
        let identity = HolyMannaActorIdentityStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-link-routing-\(UUID()).json"))
        return HolyMannaBoardClient(identityStore: identity) { [self] invocation, _ in
            let (gate, reply) = try await admit(invocation)
            await gate?.wait()
            switch reply {
            case let .output(output): return output
            case let .failure(failure): throw failure
            }
        }
    }
}

private actor ProgressLog {
    private(set) var events: [HolyMannaBoardLinkProgress] = []
    func append(_ event: HolyMannaBoardLinkProgress) { events.append(event) }
}

private func linkBoardJSON(root: String, ids: [String], status: String = "open", total: Int? = nil) throws -> String {
    let items: [[String: Any]] = ids.map { id in
        ["id": id, "title": "work \(id)", "title_plain": "work \(id)", "status": status,
         "effective": status == "open" ? "ready" : status, "kind": "item", "decision": false,
         "blocked_by": [], "blockers": [], "dependents": [], "commits": [],
         "prompt": ".handoff/\(id).md", "handoff_digest": "sha256:synthetic", "handoff_exists": true]
    }
    return try linkJSON(["success": true, "generated_at": "now",
        "name": URL(fileURLWithPath: root).lastPathComponent, "root": root,
        "total": total ?? items.count, "counts": [:], "status_counts": [:],
        "now": [], "next": status == "open" ? items : [],
        "dreams": [], "waves": [], "decisions": [], "tracks": [], "peers": [],
        "attention": [:], "coord": [:], "board": [:], "all": items,
        "drift": ["present": false, "count": 0, "kinds": [:], "findings": []],
        "git": ["dirty_paths": 0, "is_repo": true]])
}

private func linkEstateJSON(roots: [String]) throws -> String {
    let boards: [[String: Any]] = roots.map { root in
        let name = URL(fileURLWithPath: root).lastPathComponent
        return ["name": name, "root": root, "exists": true, "total": 1, "status_counts": [:], "dreams": 0,
                "decisions": 0, "drift_count": 0, "slug": name, "url": "/\(name)",
                "coord": ["attention": [:], "needs_you": 0, "working": 0, "here": 0, "gone": 0]]
    }
    return try linkJSON(["generated_at": "now", "boards": boards, "count": boards.count,
                         "registry": "synthetic", "building": 0, "totals": ["needs_you": 0, "working": 0, "here": 0]])
}

private func linkJSON(_ value: [String: Any]) throws -> String {
    try #require(String(bytes: JSONSerialization.data(withJSONObject: value), encoding: .utf8))
}

/// True for the two read-only verbs a link may run, on either transport.
private func isBoardRead(_ invocation: HolyMannaProcessInvocation) -> Bool {
    if invocation.remoteHost != nil {
        return invocation.remoteOperation?.kind == .boardState || invocation.remoteOperation?.kind == .boardEstate
    }
    return invocation.arguments == ["manna", "state", "--json"] || invocation.arguments == ["manna", "estate", "--json"]
}

@MainActor private func routingStore(
    client: HolyMannaBoardClient,
    launcher: (@MainActor (HolySessionLaunchSpec) throws -> UUID)? = nil
) -> HolyMannaBoardModeStore {
    HolyMannaBoardModeStore(client: client, workerLauncher: launcher,
                           workerExecutableResolver: .init { _, _ in "/synthetic/codex" },
                           workerDirectoryProbe: .init { _, _ in true }, prewarmer: RoutingPrewarmer())
}

@MainActor private func settled(_ store: HolyMannaBoardModeStore) async throws {
    for _ in 0..<400 where store.isResolvingItemLink { try await Task.sleep(for: .milliseconds(5)) }
    try #require(!store.isResolvingItemLink, "the link search did not settle")
}

@MainActor private func eventually(_ what: String, _ predicate: @MainActor () async -> Bool) async throws {
    for _ in 0..<400 {
        if await predicate() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(await predicate(), Comment(rawValue: what))
}

private struct RoutingPrewarmer: HolyMannaBoardPrewarming {
    func enqueueFocused(_ payload: HolyMannaStatePayload, context: HolyMannaBoardContext,
                        allowGeneration: Bool, usageGuardReason: String?, sink: @escaping HolyMannaWarmSink) async {}
    func enqueueEstate(_ payload: HolyMannaEstatePayload, baseContext: HolyMannaBoardContext,
                       focusedRoot: String?, allowGeneration: Bool, usageGuardReason: String?, sink: @escaping HolyMannaWarmSink) async {}
    func waitUntilIdle() async {}
}

/// One selected pane as Host Link's census reports it.
private func censusPane(sessionName: String, createdIn: String?, livePath: String?) throws -> HolyHostLinkPane {
    let fields: [String: String] = [
        "socket_id": "holy", "server_epoch": String(repeating: "a", count: 64), "session_id": "$55",
        "session_created": "1700000000", "pane_id": "%145", "window_id": "@55",
        "socket_path": "/private/tmp/tmux-501/holy", "socket_owner": "501",
        "session_attached": "1", "session_windows": "1", "session_name": sessionName,
        "window_active": "1", "pane_active": "1", "pane_current_command": "codex",
        "pane_current_path": livePath ?? "", "@holy_working_directory": createdIn ?? "",
        "@holy_runtime": "codex",
    ]
    return try HolyHostLinkPane(JSONEncoder().encode(fields))
}

// MARK: - The reply of a directory without a board

struct HolyMannaBoardLinkAbsentBoardTests {
    @Test func remoteDirectoryWithoutABoardAnswersNoBoardNotATransportFailure() async throws {
        let host = LinkHost([umbrellaRoot: .absent, strayRoot: .uninitialized])
        let client = host.client

        // No `.manna`: Host Link's typed failure becomes the client's own word for absence.
        let noBoard = HolyMannaBoardClientError.noBoard(
            command: "\(remoteHost): agent-do manna state --json", directory: "\(remoteHost):\(umbrellaRoot)"
        )
        await #expect(throws: noBoard) {
            _ = try await client.state(for: .init(boardRoot: umbrellaRoot, remoteHost: remoteHost))
        }
        #expect(noBoard.isAbsentBoard && noBoard.meansNoBoardHere)
        #expect(noBoard.localizedDescription
            == "\(remoteHost): agent-do manna state --json found no Manna board in \(remoteHost):\(umbrellaRoot).")
        #expect(HolyMannaBoardLinkResolver.isAbsentBoard(noBoard))

        // An uninitialized `.manna`: the CLI's own refusal, carried unchanged.
        let refusal = HolyMannaBoardClientError.rejected(
            command: "\(remoteHost): agent-do manna state --json",
            error: "Storage not initialized. Run 'manna-core init' first.",
            directory: "\(remoteHost):\(strayRoot)"
        )
        await #expect(throws: refusal) {
            _ = try await client.state(for: .init(boardRoot: strayRoot, remoteHost: remoteHost))
        }
        #expect(refusal.isAbsentBoard && HolyMannaBoardLinkResolver.isAbsentBoard(refusal))
    }

    @Test(arguments: [
        ["deadline_before_start", "admission"], ["FileNotFoundError", "bootstrap"],
        ["NotADirectoryError", "operation"], ["PermissionError", "operation"], ["ssh_exit_255", "connect"],
    ])
    func everyOtherHostLinkFailureStaysAFailure(pair: [String]) async throws {
        let failure = HolyHostLinkFailure(code: pair[0], stage: pair[1])
        let host = LinkHost([umbrellaRoot: .unreachable(code: pair[0], stage: pair[1])])
        await #expect(throws: failure) {
            _ = try await host.client.state(for: .init(boardRoot: umbrellaRoot, remoteHost: remoteHost))
        }
        #expect(!HolyMannaBoardClient.isAbsentBoardReply(failure))
        #expect(!HolyMannaBoardLinkResolver.isAbsentBoard(failure))
    }

    @Test func estateReadNeverTakesATypedFailureForAbsence() async throws {
        // The estate is not a board: the same failure there is a failed read.
        let failure = HolyHostLinkFailure(code: "FileNotFoundError", stage: "operation")
        let host = LinkHost([:], estate: .unreachable(code: failure.code, stage: failure.stage))
        await #expect(throws: failure) {
            _ = try await host.client.estate(for: .init(boardRoot: umbrellaRoot, remoteHost: remoteHost))
        }
    }

    @Test func refusalsThatAreNotAbsenceStillBlock() {
        let other = HolyMannaBoardClientError.rejected(command: "c", error: "board is locked by another writer", directory: "d")
        #expect(!other.isAbsentBoard)
        #expect(!HolyMannaBoardClientError.timedOut("c").isAbsentBoard)
        #expect(!HolyMannaBoardClientError.invalidPayload(command: "c", detail: "d").isAbsentBoard)
        #expect(!HolyMannaBoardClientError.commandFailed(command: "c", code: 255, detail: "ssh: closed").isAbsentBoard)
        #expect(HolyMannaBoardClientError.commandFailed(command: "c", code: 2, detail: LinkHost.refusal).isAbsentBoard)
        #expect(!HolyMannaBoardLinkResolver.isAbsentBoard(CancellationError()))
    }
}

// MARK: - The search

struct HolyMannaBoardLinkSearchTests {
    @Test(arguments: linkHosts, OriginShape.allCases)
    func originWithoutTheItemResolvesToItsOwnerOnTheSameHost(host: String?, shape: HolyMannaLinkOriginShape) async throws {
        let estate = LinkHost(
            [shape.root: shape.board, ownerRoot: .board(ids: ["mn-111111", citedID])],
            registered: (shape.isRegistered ? [shape.root] : []) + [ownerRoot]
        )
        let result = try await HolyMannaBoardLinkResolver(client: estate.client)
            .resolve(citedID, from: .init(boardRoot: shape.root, remoteHost: host))

        #expect(result.matches.map(\.root) == [ownerRoot])
        #expect(result.estate?.boards.map(\.root) == (shape.isRegistered ? [shape.root] : []) + [ownerRoot])
        #expect(result.absentRoots == (shape == .wrongBoard ? [] : [shape.root]))
        #expect(result.readRoots == (shape == .wrongBoard ? [wrongRoot, ownerRoot] : [ownerRoot]))
        let calls = await estate.calls
        #expect(calls.allSatisfy { $0.remoteHost == host }, "a search never leaves the host the click came from")
        #expect(calls.allSatisfy(isBoardRead))
    }

    @Test(arguments: linkHosts)
    func registeredRootWithoutABoardNeverBlocksTheSearch(host: String?) async throws {
        // The measured cause: the estate lists a root whose own reply says no
        // board lives there. Uninitialized, or gone since it was registered.
        let removed = umbrellaRoot + "/removed-project"
        let estate = LinkHost([wrongRoot: .board(ids: ["mn-0a0a0a"]), strayRoot: .uninitialized,
                               removed: .absent, ownerRoot: .board(ids: [citedID])])
        let result = try await HolyMannaBoardLinkResolver(client: estate.client)
            .resolve(citedID, from: .init(boardRoot: wrongRoot, remoteHost: host))

        #expect(result.matches.map(\.root) == [ownerRoot])
        #expect(result.readRoots == [wrongRoot, ownerRoot])
        #expect(result.absentRoots == [strayRoot, removed])
        #expect(await estate.stateReadCount(strayRoot) == 1, "absence is proved by asking, never assumed")
        #expect(await estate.stateReadCount(removed) == 1)
    }

    @Test(arguments: linkHosts)
    func focusedBoardThatHoldsTheItemAnswersWithoutReadingTheEstate(host: String?) async throws {
        // The origin wins even where a copy elsewhere would make the id ambiguous.
        let copy = umbrellaRoot + "/agent-do-worktree"
        let estate = LinkHost([ownerRoot: .board(ids: [citedID]), copy: .board(ids: [citedID])])
        let result = try await HolyMannaBoardLinkResolver(client: estate.client)
            .resolve(citedID, from: .init(boardRoot: ownerRoot, remoteHost: host))

        #expect(result.matches.map(\.root) == [ownerRoot])
        #expect(result.estate == nil && result.readRoots == [ownerRoot] && result.absentRoots.isEmpty)
        #expect(await estate.estateReadCount == 0)
        #expect(await estate.stateReadCount(copy) == 0)
    }

    @Test(arguments: linkHosts)
    func missingIDIsReportedWithEveryBoardThatWasRead(host: String?) async throws {
        let estate = LinkHost([wrongRoot: .board(ids: ["mn-0a0a0a"]), ownerRoot: .board(ids: ["mn-111111"]),
                               strayRoot: .uninitialized])
        let result = try await HolyMannaBoardLinkResolver(client: estate.client)
            .resolve(citedID, from: .init(boardRoot: wrongRoot, remoteHost: host))

        #expect(result.matches.isEmpty)
        #expect(result.readRoots == [wrongRoot, ownerRoot])
        #expect(result.absentRoots == [strayRoot])
    }

    @Test(arguments: linkHosts)
    func ambiguousIDNamesEveryBoardAndPicksNone(host: String?) async throws {
        // A git worktree carries a copy of its repository's board.
        let copy = umbrellaRoot + "/agent-do-worktree"
        let estate = LinkHost([wrongRoot: .board(ids: ["mn-0a0a0a"]), copy: .board(ids: [citedID]),
                               ownerRoot: .board(ids: [citedID])])
        let result = try await HolyMannaBoardLinkResolver(client: estate.client)
            .resolve(citedID, from: .init(boardRoot: wrongRoot, remoteHost: host))

        #expect(result.matches.map(\.root) == [ownerRoot, copy])
        #expect(result.matches.map(\.name) == ["agent-do", "agent-do-worktree"])
    }

    @Test(arguments: [false, true])
    func failedEstateReadRefusesInItsOwnWords(remote: Bool) async throws {
        let estate = LinkHost(
            [wrongRoot: .board(ids: ["mn-0a0a0a"]), ownerRoot: .board(ids: [citedID])],
            estate: remote
                ? .unreachable(code: "ssh_exit_255", stage: "connect")
                : .broken(stdout: "", stderr: "registry unreadable\n", exitCode: 1)
        )
        do {
            _ = try await HolyMannaBoardLinkResolver(client: estate.client)
                .resolve(citedID, from: .init(boardRoot: wrongRoot, remoteHost: remote ? remoteHost : nil))
            Issue.record("a failed estate read cannot say where an id lives")
        } catch {
            #expect(error.localizedDescription.contains(remote ? "ssh_exit_255" : "registry unreadable"))
            #expect(!HolyMannaBoardLinkResolver.isAbsentBoard(error))
        }
        #expect(await estate.stateReadCount(ownerRoot) == 0, "no board is read, and none guessed, past a failed estate")
    }

    enum Unreadable: String, CaseIterable, Sendable {
        case malformed, unreachable, incomplete
    }

    @Test(arguments: Unreadable.allCases)
    func boardThatCannotBeReadBlocksAUniqueMatchAndNamesItself(kind: Unreadable) async throws {
        let blocked = umbrellaRoot + "/versova"
        let board: LinkBoard = switch kind {
        case .malformed: .broken(stdout: "not json", stderr: "", exitCode: 0)
        case .unreachable: .unreachable(code: "deadline_before_start", stage: "admission")
        // Rows omitted from the reply could be the cited one.
        case .incomplete: .board(ids: ["mn-0b0b0b"], total: 9)
        }
        let estate = LinkHost([wrongRoot: .board(ids: ["mn-0a0a0a"]), ownerRoot: .board(ids: [citedID]), blocked: board])
        do {
            _ = try await HolyMannaBoardLinkResolver(client: estate.client).resolve(
                citedID, from: .init(boardRoot: wrongRoot, remoteHost: kind == .unreachable ? remoteHost : nil)
            )
            Issue.record("one unread board leaves the match on agent-do unproven")
        } catch {
            #expect(error.localizedDescription.contains("versova"), "\(error.localizedDescription)")
            if kind != .incomplete {
                guard case let HolyMannaBoardLinkError.unreadableBoard(root, reason) = error else {
                    Issue.record("expected the unread board to be named, got \(error)")
                    return
                }
                #expect(root == blocked && !reason.isEmpty)
                #expect(error.localizedDescription.contains("a unique match is not proven"))
            }
        }
    }

    @Test func progressNamesTheEstateThenCountsEveryReply() async throws {
        let estate = LinkHost([wrongRoot: .board(ids: ["mn-0a0a0a"]), ownerRoot: .board(ids: [citedID]),
                               strayRoot: .uninitialized])
        let log = ProgressLog()
        _ = try await HolyMannaBoardLinkResolver(client: estate.client)
            .resolve(citedID, from: .init(boardRoot: wrongRoot, remoteHost: nil)) { await log.append($0) }
        let events = await log.events
        #expect(events == [.readingEstate, .readingBoards(answered: 0, total: 2),
                           .readingBoards(answered: 1, total: 2), .readingBoards(answered: 2, total: 2)])

        // A hit on the origin has nothing to wait for and reports nothing.
        let direct = ProgressLog()
        _ = try await HolyMannaBoardLinkResolver(client: estate.client)
            .resolve(citedID, from: .init(boardRoot: ownerRoot, remoteHost: nil)) { await direct.append($0) }
        #expect(await direct.events.isEmpty)
    }
}

// MARK: - The Board

struct HolyMannaBoardLinkDestinationTests {
    @Test(arguments: linkHosts, OriginShape.allCases) @MainActor
    func clickOnAnotherBoardsItemLandsOnThatBoardWithTheItemSelected(host: String?, shape: HolyMannaLinkOriginShape) async throws {
        let estate = LinkHost(
            [shape.root: shape.board, ownerRoot: .board(ids: ["mn-111111", citedID]), strayRoot: .uninitialized],
            registered: (shape.isRegistered ? [shape.root] : []) + [ownerRoot, strayRoot]
        )
        var launches = 0
        let store = routingStore(client: estate.client, launcher: { _ in launches += 1; return UUID() })
        defer { store.dismiss() }

        store.openItemLink(citedID, from: .init(boardRoot: shape.root, remoteHost: host))
        #expect(store.linkNotice?.isSearching == true && store.linkNotice?.text == "Finding \(citedID)…")
        try await settled(store)

        #expect(store.context == .init(boardRoot: ownerRoot, remoteHost: host), "same host, the owning board")
        #expect(store.surface == .board && store.selectedSheet == .board)
        #expect(store.state?.root == ownerRoot && store.boardName == "agent-do")
        #expect(store.selectedItemID == citedID && store.selectedItem?.id == citedID)
        #expect(store.boardSections.flatMap(\.items).map(\.id) == [citedID])
        #expect(store.boardFailure == nil && store.linkNotice == nil && store.dispatchNotice == nil)
        #expect(!store.isRefreshing)

        // Its normal action is offered, and nothing was asked for on the way.
        #expect(store.workerRefusal(for: try #require(store.selectedItem)) == nil)
        #expect(store.pendingDispatch == nil && store.pendingMutation == nil && launches == 0)
        let calls = await estate.calls
        #expect(calls.allSatisfy(isBoardRead), "navigation reads; it never claims, launches or initializes")
        #expect(calls.allSatisfy { $0.remoteHost == host })
    }

    @Test(arguments: [OriginShape.absent, .wrongBoard]) @MainActor
    func originReadThatFinishesAfterTheDestinationCannotReplaceIt(shape: HolyMannaLinkOriginShape) async throws {
        let estate = LinkHost(
            [shape.root: shape.board, ownerRoot: .board(ids: [citedID])],
            registered: (shape.isRegistered ? [shape.root] : []) + [ownerRoot]
        )
        // The Board's own read of the origin, begun before the click, is the
        // first read of that directory. It is held past the destination.
        let staleRead = await estate.holdStateRead(1, of: shape.root)
        let store = routingStore(client: estate.client)
        defer { store.dismiss() }
        let origin = HolyMannaBoardContext(boardRoot: shape.root, remoteHost: nil)
        store.present(context: origin)
        try await eventually("the Board began reading the origin") { await estate.stateReadCount(shape.root) == 1 }

        store.openItemLink(citedID, from: origin)
        try await settled(store)
        #expect(store.context.boardRoot == ownerRoot && store.selectedItemID == citedID)

        // The held read lands now, a refusal or another board's rows, and the
        // refresh queued behind it follows.
        staleRead.open()
        try await eventually("the stale origin reads finished") { await estate.stateReadCount(shape.root) >= 3 }
        try await Task.sleep(for: .milliseconds(50))

        #expect(store.context == .init(boardRoot: ownerRoot, remoteHost: nil))
        #expect(store.state?.root == ownerRoot && store.boardName == "agent-do")
        #expect(store.selectedItemID == citedID && store.selectedItem?.id == citedID)
        #expect(store.surface == .board && store.boardFailure == nil && store.linkNotice == nil)
        #expect(!store.isRefreshing)
    }

    @Test @MainActor func originFailureDuringTheSearchShowsTheSearchThenTheDestination() async throws {
        let estate = LinkHost([umbrellaRoot: .absent, ownerRoot: .board(ids: [citedID])], registered: [ownerRoot])
        let heldEstate = await estate.holdEstate()
        let store = routingStore(client: estate.client)
        defer { store.dismiss() }

        store.openItemLink(citedID, from: .init(boardRoot: umbrellaRoot, remoteHost: remoteHost))
        try await eventually("the origin's own read failed while the search waited on the estate") {
            store.boardFailure != nil && store.linkNotice?.text.contains("reading the boards") == true
        }
        // The umbrella's refusal is on screen, and so is the search: the
        // board stays up for the link instead of falling back to the estate.
        #expect(store.boardFailure?.contains("found no Manna board") == true)
        #expect(store.surface == .board && store.state == nil)
        #expect(store.isResolvingItemLink && store.linkNotice?.isSearching == true)
        #expect(store.linkNotice?.text.contains("reading the boards registered on \(remoteHost)") == true)
        #expect(store.selectedItemID == nil)

        heldEstate.open()
        try await settled(store)
        #expect(store.context == .init(boardRoot: ownerRoot, remoteHost: remoteHost))
        #expect(store.state?.root == ownerRoot && store.selectedItemID == citedID)
        #expect(store.boardFailure == nil && store.linkNotice == nil)
    }

    @Test @MainActor func outcomeOfASearchThatFoundNothingSurvivesTheOriginsLiveRefresh() async throws {
        // The first screenshot's state: the origin's refusal is rewritten on
        // every live read, and it used to replace the answer to the click.
        let estate = LinkHost([umbrellaRoot: .absent, ownerRoot: .board(ids: ["mn-111111"])], registered: [ownerRoot])
        let store = routingStore(client: estate.client)
        defer { store.dismiss() }
        let origin = HolyMannaBoardContext(boardRoot: umbrellaRoot, remoteHost: nil)

        store.openItemLink(citedID, from: origin)
        try await settled(store)
        let outcome = try #require(store.linkNotice)
        #expect(!outcome.isSearching)
        #expect(outcome.text == "No item \(citedID) was found on the 1 board read on this Mac."
            + " Search this board or choose another from estate.")
        #expect(store.dispatchNotice == outcome.text && store.toast == outcome.text)

        let readsBefore = await estate.stateReadCount(umbrellaRoot)
        store.requestRefresh(force: true)
        try await eventually("the live read of the origin landed") {
            await estate.stateReadCount(umbrellaRoot) > readsBefore && !store.isRefreshing
        }
        #expect(store.boardFailure?.contains("Storage not initialized") == true, "the origin's own words stay its own line")
        #expect(store.linkNotice == outcome, "the click's answer is still on screen")
        #expect(store.surface == .board && store.context == origin && store.selectedItemID == nil)
        #expect(store.grep == citedID)
    }

    enum DeadEnd: String, CaseIterable, Sendable {
        case missing, ambiguous, estateFailed, unreadableBoard
    }

    @Test(arguments: DeadEnd.allCases) @MainActor
    func searchWithoutAProvenOwnerStaysOnTheOriginAndSaysWhy(end: DeadEnd) async throws {
        let copy = umbrellaRoot + "/agent-do-worktree"
        let blocked = umbrellaRoot + "/versova"
        let estate: LinkHost = switch end {
        case .missing:
            LinkHost([wrongRoot: .board(ids: ["mn-0a0a0a"]), ownerRoot: .board(ids: ["mn-111111"])])
        case .ambiguous:
            LinkHost([wrongRoot: .board(ids: ["mn-0a0a0a"]), ownerRoot: .board(ids: [citedID]), copy: .board(ids: [citedID])])
        case .estateFailed:
            LinkHost([wrongRoot: .board(ids: ["mn-0a0a0a"]), ownerRoot: .board(ids: [citedID])],
                     estate: .broken(stdout: "", stderr: "registry unreadable\n", exitCode: 1))
        case .unreadableBoard:
            LinkHost([wrongRoot: .board(ids: ["mn-0a0a0a"]), ownerRoot: .board(ids: [citedID]),
                      blocked: .broken(stdout: "not json", stderr: "", exitCode: 0)])
        }
        var launches = 0
        let store = routingStore(client: estate.client, launcher: { _ in launches += 1; return UUID() })
        defer { store.dismiss() }
        let origin = HolyMannaBoardContext(boardRoot: wrongRoot, remoteHost: nil)

        store.openItemLink(citedID, from: origin)
        try await settled(store)
        try await eventually("the Board's own read of the origin landed") { store.state?.root == wrongRoot }

        let notice = try #require(store.linkNotice)
        #expect(!notice.isSearching && store.dispatchNotice == notice.text)
        switch end {
        case .missing:
            #expect(notice.text.hasPrefix("No item \(citedID) was found on the 2 boards read on this Mac."))
        case .ambiguous:
            #expect(notice.text == "\(citedID) exists on agent-do, agent-do-worktree. Choose its board from estate.")
        case .estateFailed:
            #expect(notice.text.hasPrefix("Could not resolve \(citedID): agent-do manna estate --json exited with status 1."))
            #expect(notice.text.contains("registry unreadable"))
        case .unreadableBoard:
            #expect(notice.text.hasPrefix("Could not resolve \(citedID): \(blocked) could not be read, so a unique match is not proven."))
        }
        #expect(store.context == origin && store.state?.root == wrongRoot, "no board is guessed")
        #expect(store.surface == .board && store.grep == citedID && store.grepFocusRequest > 0)
        #expect(store.selectedItemID == nil && store.selectedItem == nil)
        #expect(store.pendingDispatch == nil && store.pendingMutation == nil && launches == 0)
        #expect(await estate.calls.allSatisfy(isBoardRead))

        if end == .ambiguous {
            // Choosing by hand is the way through, and it selects the item.
            let chosen = try #require(store.sortedEstateBoards.first { $0.root == ownerRoot })
            store.selectEstateBoard(chosen)
            #expect(store.linkNotice == nil)
            try await eventually("the chosen board was read") { store.state?.root == ownerRoot }
            #expect(store.selectedItemID == citedID)
        }
    }

    @Test @MainActor func stoppingASearchRemovesItsLineAndALateAnswerChangesNothing() async throws {
        let estate = LinkHost([wrongRoot: .board(ids: ["mn-0a0a0a"]), ownerRoot: .board(ids: [citedID])])
        let heldEstate = await estate.holdEstate()
        let store = routingStore(client: estate.client)
        defer { store.dismiss() }
        let origin = HolyMannaBoardContext(boardRoot: wrongRoot, remoteHost: nil)

        store.openItemLink(citedID, from: origin)
        try await eventually("the search reached the estate") { await estate.estateReadCount >= 1 }
        #expect(store.linkNotice?.isSearching == true)

        store.selectFilter(.live)
        #expect(store.linkNotice == nil && store.dispatchNotice == nil && !store.isResolvingItemLink)

        heldEstate.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.context == origin && store.selectedItemID == nil && store.linkNotice == nil)
        #expect(await estate.stateReadCount(ownerRoot) == 0)
    }

    @Test @MainActor func sessionWithoutADirectoryEndsWithAReasonNotASpinner() async throws {
        let estate = LinkHost([ownerRoot: .board(ids: ["mn-111111"])])
        let store = routingStore(client: estate.client)
        defer { store.dismiss() }

        store.openItemLink(citedID, from: .init(boardRoot: nil, remoteHost: nil))
        try await settled(store)
        #expect(store.surface == .board && store.state == nil)
        #expect(store.linkNotice?.text.hasPrefix("No item \(citedID) was found on the 1 board read on this Mac.") == true)
        #expect(store.boardFailure == HolyMannaBoardClientError.noFocusedBoard.localizedDescription)

        // With an owner on the host, the same click lands on it.
        let owned = LinkHost([ownerRoot: .board(ids: [citedID])])
        let second = routingStore(client: owned.client)
        defer { second.dismiss() }
        second.openItemLink(citedID, from: .init(boardRoot: nil, remoteHost: nil))
        try await settled(second)
        #expect(second.context.boardRoot == ownerRoot && second.selectedItemID == citedID)
    }

    /// Draws the line the Board shows for a search and for its dead end.
    /// TEST_RUNNER_HOLY_BOARD_RENDER_DIR chooses where the PNGs land.
    @Test @MainActor func searchLineIsDrawnWhileItWaitsAndWhenItEnds() async throws {
        let outputDirectory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOLY_BOARD_RENDER_DIR"]
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("holy-board-link-render").path)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        func render(_ store: HolyMannaBoardModeStore, _ name: String) async throws {
            let view = HolyMannaBoardView(store: store, onDismiss: {}, onFocusPeer: { _ in false })
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: 1_480, height: 520)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 150_000_000)
            hosting.layoutSubtreeIfNeeded()
            let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            let url = outputDirectory.appendingPathComponent("\(name).png")
            try png.write(to: url)
            #expect(png.count > 1_000, "\(name) rendered nothing")
            print("HOLY_BOARD_LINK_RENDER wrote: \(url.path)")
            window.contentView = nil
        }

        // Waiting: the origin board is loaded, filtered to an id it does not hold.
        let waiting = LinkHost([wrongRoot: .board(ids: ["mn-0a0a0a"]), ownerRoot: .board(ids: [citedID])])
        let heldEstate = await waiting.holdEstate()
        let store = routingStore(client: waiting.client)
        defer { store.dismiss() }
        store.openItemLink(citedID, from: .init(boardRoot: wrongRoot, remoteHost: nil))
        try await eventually("the origin board loaded while the search waited") {
            await waiting.estateReadCount >= 1 && store.state?.root == wrongRoot
        }
        #expect(store.linkNotice?.isSearching == true && store.boardSections.flatMap(\.items).isEmpty)
        try await render(store, "link-search-waiting")
        heldEstate.open()
        try await settled(store)
        #expect(store.context.boardRoot == ownerRoot)
        try await render(store, "link-search-landed")

        // Dead end from a directory with no board: the answer above the origin's refusal.
        let nowhere = LinkHost([umbrellaRoot: .absent, ownerRoot: .board(ids: ["mn-111111"])], registered: [ownerRoot])
        let ended = routingStore(client: nowhere.client)
        defer { ended.dismiss() }
        ended.openItemLink(citedID, from: .init(boardRoot: umbrellaRoot, remoteHost: nil))
        try await settled(ended)
        try await eventually("the origin's own read failed") { ended.boardFailure != nil }
        #expect(ended.linkNotice?.isSearching == false)
        try await render(ended, "link-search-dead-end")
    }
}

// MARK: - Where the click starts

struct HolyMannaBoardLinkOriginTests {
    private let hostRecord = HolyRemoteHostRecord(label: "Fixture Studio", sshDestination: remoteHost)

    @Test func censusRowReportsWhereThePaneIsAndKeepsWhereItWasCreated() throws {
        // The conflicting pair from the live comparison: stamped at the
        // umbrella, living in agent-do.
        let pane = try censusPane(sessionName: "holy-shell-55-shell-591a3b3d", createdIn: umbrellaRoot, livePath: ownerRoot)
        let row = try #require(HolyHostLinkHostsAdapter.sessions([pane], host: hostRecord).first)

        #expect(row.workingDirectory == ownerRoot, "the current directory is the live pane path")
        #expect(row.launchWorkingDirectory == umbrellaRoot, "the creation register is kept, apart")
        #expect(!row.isMetadataComplete && row.liveIdentity == pane.identity)

        // The register is not drawn, so it never repaints a row by itself.
        var redrawn = row
        redrawn.launchWorkingDirectory = nil
        #expect(row.hasSameDisplay(as: redrawn))
        #expect(row.observed(at: .distantPast).launchWorkingDirectory == umbrellaRoot)
    }

    @Test func censusRowFallsBackToEitherRegisterWhenTheOtherIsEmpty() throws {
        let noLivePath = try censusPane(sessionName: "created-only", createdIn: umbrellaRoot, livePath: nil)
        let created = try #require(HolyHostLinkHostsAdapter.sessions([noLivePath], host: hostRecord).first)
        #expect(created.workingDirectory == umbrellaRoot && created.launchWorkingDirectory == umbrellaRoot)

        let unstamped = try censusPane(sessionName: "adopted", createdIn: nil, livePath: ownerRoot)
        let adopted = try #require(HolyHostLinkHostsAdapter.sessions([unstamped], host: hostRecord).first)
        #expect(adopted.workingDirectory == ownerRoot && adopted.launchWorkingDirectory == nil)
    }

    @Test func creationRegisterStillIdentifiesAPaneThatMoved() throws {
        // A legacy record with no session name is matched on creation
        // metadata. Moving the pane must not read as a different session.
        var legacy = HolySessionLaunchSpec.interactiveShell(title: "Shell")
        legacy.runtime = .codex
        legacy.transport = .init(kind: .ssh, hostLabel: hostRecord.displayTitle, sshDestination: remoteHost)
        legacy.tmux = .init(socketName: "holy", sessionName: nil, createIfMissing: false)
        legacy.workingDirectory = umbrellaRoot

        let moved = try censusPane(sessionName: "holy-shell-55-shell-591a3b3d", createdIn: umbrellaRoot, livePath: ownerRoot)
        let row = try #require(HolyHostLinkHostsAdapter.sessions([moved], host: hostRecord).first)
        #expect(HolyTmuxIdentityResolver.resolve(launchSpec: legacy, among: [row]) == .matched(row))

        // A session stamped elsewhere is still a contradiction, wherever it lives now.
        let other = try censusPane(sessionName: "holy-shell-56-shell-0000", createdIn: wrongRoot, livePath: umbrellaRoot)
        let otherRow = try #require(HolyHostLinkHostsAdapter.sessions([other], host: hostRecord).first)
        #expect(HolyTmuxIdentityResolver.resolve(launchSpec: legacy, among: [otherRow]) == .notFound)
    }

    /// The route from a discovered remote pane to the board its click opens,
    /// through the session Holy keeps for it. No viewer starts: a remote
    /// session without an observed identity defers its attachment.
    @Test @MainActor func movedRemotePaneStartsItsLinkFromItsOwnBoardAndTheUmbrellaStillFindsTheOwner() async throws {
        let pane = try censusPane(sessionName: "holy-shell-55-shell-591a3b3d", createdIn: umbrellaRoot, livePath: ownerRoot)
        let row = try #require(HolyHostLinkHostsAdapter.sessions([pane], host: hostRecord).first)

        let testHost = try HolyHostsTestHost.shared.get()
        let app = try #require(testHost.ghostty.app)
        var spec = HolySessionLaunchSpec.interactiveShell(title: "8993cd")
        spec.transport = .init(kind: .ssh, hostLabel: hostRecord.displayTitle, sshDestination: remoteHost)
        spec.tmux = .init(socketName: "holy", sessionName: row.sessionName, createIfMissing: false)
        spec.workingDirectory = umbrellaRoot
        let session = HolySession(
            record: .init(launchSpec: spec), app: app, deferRemoteAttachment: true,
            environment: .init(
                panePool: HolySSHPanePool(
                    directory: FileManager.default.temporaryDirectory
                        .appendingPathComponent("holy-link-routing-" + UUID().uuidString.prefix(8).lowercased()),
                    observe: { _, _, _ in ["status": "prepared"] }
                ),
                surfaceConfiguration: { _, _, _ in
                    var config = Ghostty.SurfaceConfiguration()
                    config.command = "/usr/bin/false"
                    config.waitAfterCommand = false
                    return config
                },
                deliverModelLabel: { _ in true },
                deliverSessionMetadata: { _ in true },
                alertHistory: nil,
                requestsNotificationAuthorization: false
            )
        )
        #expect(session.awaitsRemoteObservation, "the fixture session never attaches")
        let umbrella = HolyMannaBoardContext(boardRoot: umbrellaRoot, remoteHost: remoteHost)
        let owner = HolyMannaBoardContext(boardRoot: ownerRoot, remoteHost: remoteHost)

        // The observed failure, reproduced: the census used to hand the
        // creation register over as the session's directory, so the click
        // started at the umbrella, on the remote route.
        var stale = spec
        stale.workingDirectory = row.launchWorkingDirectory
        session.applyDiscoveredLaunchMetadata(from: stale, refreshGitSnapshot: false)
        #expect(HolyMannaBoardContext.focused(session: session) == umbrella)

        let estate = LinkHost(
            [umbrellaRoot: .absent, ownerRoot: .board(ids: [citedID]), strayRoot: .uninitialized],
            registered: [ownerRoot, strayRoot]
        )
        let store = routingStore(client: estate.client)
        defer { store.dismiss() }
        store.openItemLink(citedID, from: HolyMannaBoardContext.focused(session: session))
        try await settled(store)
        // Even from there the search now reaches the owner, on the same host.
        #expect(store.context == owner && store.selectedItemID == citedID && store.boardFailure == nil)
        #expect(await estate.stateReadCount(umbrellaRoot) >= 1)
        store.dismiss()

        // What the census reports now: where the pane is. The launch spec
        // keeps the creation directory; the board root follows the pane.
        var live = spec
        live.workingDirectory = row.workingDirectory
        #expect(session.applyDiscoveredLaunchMetadata(from: live, refreshGitSnapshot: false))
        #expect(session.record.launchSpec.workingDirectory == umbrellaRoot)
        #expect(session.workingDirectory == ownerRoot)
        #expect(HolyMannaBoardContext.focused(session: session) == owner)

        let direct = LinkHost(
            [umbrellaRoot: .absent, ownerRoot: .board(ids: [citedID]), strayRoot: .uninitialized],
            registered: [ownerRoot, strayRoot]
        )
        let second = routingStore(client: direct.client)
        defer { second.dismiss() }
        second.openItemLink(citedID, from: HolyMannaBoardContext.focused(session: session))
        try await settled(second)
        #expect(second.context == owner && second.selectedItemID == citedID)
        // The session's own board answers. The Board still fetches the estate
        // table for its crumb, but no other directory is read to find the id.
        #expect(await direct.stateReadCount(umbrellaRoot) == 0)
        #expect(await direct.stateReadCount(strayRoot) == 0)
    }
}
