import AppKit
import Foundation
import GhosttyKit
import SwiftUI
import Testing
@testable import Ghostty

// mn-8993cd. Two Command-clicks, one failure.
//
// 2026-11-03: `mn-9b4359`, cited in an agent-do conversation, opened the
// Board on `Custom-Coding via alpha-mac-studio-1` with "Storage not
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
    private(set) var locateReadCount = 0
    private var locateHold: HolyHostsGate?
    private var stateHolds: [String: (ordinal: Int, gate: HolyHostsGate)] = [:]
    private var estateHold: HolyHostsGate?

    /// Every listed directory is registered unless `registered` says otherwise.
    init(_ boards: KeyValuePairs<String, LinkBoard>, registered: [String]? = nil, estate: LinkEstate = .registry) {
        self.boards = Dictionary(uniqueKeysWithValues: boards.map { ($0.key, $0.value) })
        self.registered = registered ?? boards.map(\.key)
        self.estate = estate
    }

    init(boards: [String: LinkBoard]) {
        self.boards = boards
        self.registered = boards.keys.sorted()
        self.estate = .registry
    }

    func holdLocate() -> HolyHostsGate {
        let gate = HolyHostsGate()
        locateHold = gate
        return gate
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
        let isLocate = remote ? invocation.remoteOperation?.kind == .boardLocate
            : invocation.arguments.prefix(2) == ["manna", "locate"]
        if isLocate {
            locateReadCount += 1
            switch estate {
            case let .broken(stdout, stderr, exitCode):
                return (locateHold, .output(.init(stdout: stdout, stderr: stderr, exitCode: exitCode)))
            case let .unreachable(code, stage):
                return (locateHold, .failure(.init(code: code, stage: stage)))
            case .registry: break
            }
            let id = remote ? invocation.remoteOperation?.arguments["id"] ?? "" : invocation.arguments[2]
            var matches: [[String: Any]] = []
            var unreadable: [[String: Any]] = []
            var absent: [String] = []
            for root in registered {
                switch boards[root] ?? .absent {
                case let .board(ids, status, _):
                    if ids.contains(id) {
                        let name = URL(fileURLWithPath: root).lastPathComponent
                        matches.append(["name": name, "slug": name, "root": root,
                                        "type": "item", "status": status, "title": "work " + id])
                    }
                case .absent, .uninitialized: absent.append(root)
                case .broken, .unreachable: unreadable.append(["root": root, "reason": "fixture ledger could not be read"])
                }
            }
            return (locateHold, .output(.init(stdout: try linkJSON(["success": true, "id": id,
                "matches": matches, "unreadable": unreadable, "absent": absent, "examined": registered.count]),
                stderr: "", exitCode: 0)))
        }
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
        return invocation.remoteOperation?.kind == .boardState || invocation.remoteOperation?.kind == .boardLocate
    }
    return invocation.arguments == ["manna", "state", "--json"] || invocation.arguments.prefix(2) == ["manna", "locate"]
}

@MainActor private func routingStore(
    client: HolyMannaBoardClient,
    launcher: (@MainActor (HolySessionLaunchSpec) throws -> UUID)? = nil
) -> HolyMannaBoardModeStore {
    HolyMannaBoardModeStore(workerPlanner: .fixture, client: client, workerLauncher: launcher,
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

struct HolyMannaBoardLinkRenderTests {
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
        let heldEstate = await waiting.holdLocate()
        let store = routingStore(client: waiting.client)
        defer { store.dismiss() }
        store.openItemLink(citedID, from: .init(boardRoot: wrongRoot, remoteHost: nil))
        try await eventually("the origin board loaded while the search waited") {
            await waiting.locateReadCount >= 1 && store.state == nil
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
        #expect(ended.boardFailure == nil)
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
        #expect(await estate.stateReadCount(umbrellaRoot) == 0)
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

// mn-705d1f: locate first, then read only the chosen holder.
struct HolyMannaBoardLinkDestinationTests {
    @Test(arguments: linkHosts, OriginShape.allCases) @MainActor
    func lookupNeverPresentsOrReadsTheOrigin(host: String?, shape: HolyMannaLinkOriginShape) async throws {
        let estate = LinkHost([shape.root: shape.board, ownerRoot: .board(ids: [citedID])])
        let gate = await estate.holdLocate()
        let store = routingStore(client: estate.client)
        defer { gate.open(); store.dismiss() }
        store.openItemLink(citedID, from: .init(boardRoot: shape.root, remoteHost: host))
        try await eventually("lookup began") { await estate.locateReadCount == 1 }
        #expect(store.context.boardRoot == nil && store.state == nil && store.selectedItemID == nil)
        #expect(store.linkNotice?.isSearching == true)
        #expect(await estate.stateReadCount(shape.root) == 0)
        gate.open()
        try await settled(store)
        #expect(store.context == .init(boardRoot: ownerRoot, remoteHost: host))
        #expect(store.selectedItemID == citedID && store.selectedItem?.id == citedID)
        #expect(await estate.estateReadCount == 0)
        #expect(await estate.stateReadCount(ownerRoot) == 1)
        #expect(await estate.calls.allSatisfy(isBoardRead))
    }

    @Test(arguments: linkHosts, [0, 1, 2]) @MainActor
    func thirtyFiveBoardsWithSlowAndFailedBoardsMeetTheClickBound(host: String?, holders: Int) async throws {
        var boards: [String: LinkBoard] = [:]
        for i in 0..<35 {
            boards["/fixture/board-\(i)"] = .board(ids: i < holders ? [citedID] : ["mn-111111"])
        }
        boards["/fixture/board-33"] = .broken(stdout: "", stderr: "unreadable ledger", exitCode: 1)
        let estate = LinkHost(boards: boards)
        // If routing ever derives this unrelated board, it cannot complete.
        let slow = await estate.holdStateRead(1, of: "/fixture/board-34")
        let store = routingStore(client: estate.client)
        defer { slow.open(); store.dismiss() }
        let start = ContinuousClock.now
        store.openItemLink(citedID, from: .init(boardRoot: "/fixture/board-34", remoteHost: host))
        try await settled(store)
        let elapsed = start.duration(to: .now)
        print("MN705D1F fixture click-to-outcome host=\(host ?? "local") holders=\(holders) elapsed=\(elapsed)")
        #expect(elapsed < .seconds(2))
        #expect(store.linkNotice?.text.contains("/fixture/board-33") == true)
        #expect(await estate.estateReadCount == 0)
        #expect(await estate.stateReadCount("/fixture/board-34") == 0)
        if holders == 1 {
            #expect(store.selectedItemID == citedID && store.context.boardRoot == "/fixture/board-0")
            #expect(store.linkChoices.isEmpty)
        } else if holders == 2 {
            #expect(store.state == nil && store.context.boardRoot == nil && store.selectedItemID == nil)
            #expect(store.linkChoices.count == 2)
            store.selectItemLinkBoard(try #require(store.linkChoices.first { $0.root == "/fixture/board-1" }))
            try await settled(store)
            #expect(store.selectedItemID == citedID && store.context.boardRoot == "/fixture/board-1")
            #expect(store.linkNotice?.text.contains("/fixture/board-33") == true)
            #expect(await estate.stateReadCount("/fixture/board-0") == 0)
        } else {
            #expect(store.state == nil && store.context.boardRoot == nil)
            #expect(store.linkNotice?.text.contains("No item") == true)
        }
        #expect(store.pendingDispatch == nil && store.pendingMutation == nil)
    }

    @Test(arguments: linkHosts) @MainActor
    func locatedItemAppearsBeforeASlowHolderFinishesDeriving(host: String?) async throws {
        let estate = LinkHost([wrongRoot: .board(ids: ["mn-111111"]), ownerRoot: .board(ids: [citedID])])
        let slow = await estate.holdStateRead(1, of: ownerRoot)
        let store = routingStore(client: estate.client)
        defer { slow.open(); store.dismiss() }
        let start = ContinuousClock.now
        store.openItemLink(citedID, from: .init(boardRoot: wrongRoot, remoteHost: host))
        try await eventually("located item is visible while board details are held") { store.linkDestination != nil }
        #expect(start.duration(to: .now) < .seconds(2))
        #expect(store.context == .init(boardRoot: ownerRoot, remoteHost: host))
        #expect(store.linkDestination?.title == "work " + citedID && store.selectedItemID == citedID)
        #expect(store.state == nil && store.selectedItem == nil, "no derived item or lifecycle actions are fabricated")
        #expect(store.pendingDispatch == nil && store.pendingMutation == nil)
        slow.open()
        try await settled(store)
        #expect(store.linkDestination == nil && store.selectedItem?.id == citedID)
    }

    @Test @MainActor func cancellationAndLateOriginReadsCannotReplaceTheDestination() async throws {
        let estate = LinkHost([wrongRoot: .board(ids: ["mn-111111"]), ownerRoot: .board(ids: [citedID])])
        let originRead = await estate.holdStateRead(1, of: wrongRoot)
        let store = routingStore(client: estate.client)
        defer { originRead.open(); store.dismiss() }
        store.present(context: .init(boardRoot: wrongRoot, remoteHost: nil))
        try await eventually("an earlier user navigation is reading") { await estate.stateReadCount(wrongRoot) == 1 }
        store.openItemLink(citedID, from: .init(boardRoot: wrongRoot, remoteHost: nil))
        try await settled(store)
        originRead.open()
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.context.boardRoot == ownerRoot && store.selectedItemID == citedID)
        let gate = await estate.holdLocate()
        store.openItemLink(citedID, from: .init(boardRoot: wrongRoot, remoteHost: nil))
        try await eventually("second lookup began") { await estate.locateReadCount == 2 }
        store.selectFilter(.live)
        gate.open()
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.context.boardRoot == nil && store.selectedItemID == nil && store.linkNotice == nil)
    }

    @Test @MainActor func registryFailureDoesNotDisplayTheOrigin() async throws {
        let estate = LinkHost([wrongRoot: .board(ids: [citedID])],
                             estate: .broken(stdout: #"{"success":false,"error":"registry unreadable"}"#, stderr: "", exitCode: 2))
        let store = routingStore(client: estate.client)
        defer { store.dismiss() }
        store.openItemLink(citedID, from: .init(boardRoot: wrongRoot, remoteHost: nil))
        try await settled(store)
        #expect(store.state == nil && store.context.boardRoot == nil && store.selectedItemID == nil)
        #expect(store.linkNotice?.text.contains("registry unreadable") == true)
        #expect(await estate.stateReadCount(wrongRoot) == 0)
    }

    @Test @MainActor func realCLIThirtyFiveBoardClickToItem() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("holy-locate-live-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var boards: [String: [String: String]] = [:]
        for i in 0..<35 {
            let root = directory.appendingPathComponent("board-\(i)")
            let manna = root.appendingPathComponent(".manna")
            try FileManager.default.createDirectory(at: manna, withIntermediateDirectories: true)
            let item: [String: Any] = ["id": i == 0 ? citedID : "mn-111111", "title": "real CLI item", "status": "open",
                "blocked_by": [], "created_at": "2026-11-12T00:00:00Z", "updated_at": "2026-11-12T00:00:00Z"]
            try JSONSerialization.data(withJSONObject: item).write(to: manna.appendingPathComponent("issues.jsonl"))
            try Data().write(to: manna.appendingPathComponent("sessions.jsonl"))
            boards["board-\(i)"] = ["path": root.path]
        }
        try Data("broken ledger".utf8).write(to: directory.appendingPathComponent("board-33/.manna/issues.jsonl"))
        let registry = directory.appendingPathComponent("registry/manna/serve")
        try FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["boards": boards]).write(to: registry.appendingPathComponent("boards.json"))
        // This runner executes the command, so it asks for the real agent-do.
        let client = HolyMannaBoardClient(
            identityStore: .init(fileURL: directory.appendingPathComponent("actor.json")),
            locateBinary: { await HolyBoardExecutableResolver.agentDo.binaryPath() },
            runner: { invocation, timeout in
                let isolated = HolyMannaProcessInvocation(
                    executablePath: invocation.executablePath, arguments: invocation.arguments,
                    currentDirectoryPath: invocation.currentDirectoryPath,
                    environment: invocation.environment.merging(["AGENT_DO_HOME": directory.appendingPathComponent("registry").path]) { _, new in new },
                    stdin: invocation.stdin, displayCommand: invocation.displayCommand
                )
                let began = ContinuousClock.now
                let reply = try await HolyMannaProcessRunner.run(isolated, timeout)
                print("MN705D1F real command \(invocation.displayCommand) elapsed=\(began.duration(to: .now)) exit=\(reply.exitCode)")
                return reply
            }
        )
        let store = routingStore(client: client)
        defer { store.dismiss() }
        let start = ContinuousClock.now
        store.openItemLink(citedID, from: .init(boardRoot: directory.appendingPathComponent("board-34").path, remoteHost: nil))
        try await eventually("canonical located item appears") { store.linkDestination != nil || store.selectedItem != nil }
        let elapsed = start.duration(to: .now)
        print("MN705D1F real CLI 35-board click-to-visible-item: \(elapsed)")
        #expect(elapsed < .seconds(2))
        for _ in 0..<3_000 where store.isResolvingItemLink { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!store.isResolvingItemLink)
        print("MN705D1F real CLI 35-board full-detail load: \(start.duration(to: .now))")
        #expect(store.selectedItemID == citedID, Comment(rawValue: store.linkNotice?.text ?? "no selection"))
        #expect(store.selectedItem?.title == "real CLI item")
        #expect(store.linkNotice?.text.contains("board-33") == true)
        #expect(elapsed < .seconds(2))
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOLY_LINK_LIVE_ID"] != nil)) @MainActor
    func configuredLiveEstateClickToVisibleItem() async throws {
        let id = try #require(ProcessInfo.processInfo.environment["HOLY_LINK_LIVE_ID"])
        let origin = try #require(ProcessInfo.processInfo.environment["HOLY_LINK_LIVE_ORIGIN"])
        let identity = FileManager.default.temporaryDirectory.appendingPathComponent("holy-live-locate-" + UUID().uuidString)
        let store = routingStore(client: .init(identityStore: .init(fileURL: identity)))
        defer { store.dismiss(); try? FileManager.default.removeItem(at: identity) }
        let start = ContinuousClock.now
        store.openItemLink(id, from: .init(boardRoot: origin, remoteHost: nil))
        try await eventually("live estate locates the clicked item") { store.linkDestination != nil || store.selectedItem != nil }
        let elapsed = start.duration(to: .now)
        let title = store.linkDestination?.title ?? store.selectedItem?.title
        print("MN705D1F LIVE click-to-visible-item \(id): \(elapsed), root=\(store.context.boardRoot ?? ""), title=\(title ?? "")")
        #expect(elapsed < .seconds(2))
        #expect(store.context.boardRoot != origin && store.selectedItemID == id && title?.isEmpty == false)
        for _ in 0..<3_000 where store.isResolvingItemLink { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!store.isResolvingItemLink)
        let fullDetailElapsed = start.duration(to: .now)
        #expect(store.selectedItem?.id == id)
        print("MN705D1F LIVE full-detail load: \(fullDetailElapsed)")
        #expect(fullDetailElapsed < .seconds(2))

        let warmStart = ContinuousClock.now
        store.openItemLink(id, from: .init(boardRoot: origin, remoteHost: nil))
        try await eventually("warm cached board renders item immediately") { store.selectedItem?.id == id }
        let warmElapsed = warmStart.duration(to: .now)
        print("MN962CC2 LIVE warm cached item render: \(warmElapsed)")
        #expect(warmElapsed < .milliseconds(250))
        for _ in 0..<1_000 where store.isResolvingItemLink { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!store.isResolvingItemLink)
    }

    @Test(arguments: [Optional<String>.none, "builder@example.com"]) @MainActor
    func commandClickUsesFastModeAndRendersWarmCacheImmediately(remoteHost: String?) async throws {
        let secondID = "mn-feedbe"
        let estate = LinkHost([ownerRoot: .board(ids: [citedID, secondID])])
        let store = routingStore(client: estate.client)
        defer { store.dismiss() }

        store.openItemLink(citedID, from: .init(boardRoot: wrongRoot, remoteHost: remoteHost))
        try await settled(store)
        #expect(store.selectedItem?.id == citedID)
        #expect(!store.isCoordinationLoaded)

        let firstCalls = await estate.calls
        let firstStateCall = try #require(firstCalls.last)
        if remoteHost == nil {
            #expect(firstStateCall.environment["MANNA_STATE_LIVE_DRIFT"] == "0")
            #expect(firstStateCall.environment["MANNA_STATE_AGENT_DO"] == "none")
        } else {
            #expect(firstStateCall.remoteOperation?.kind == .boardState)
            #expect(firstStateCall.remoteOperation?.arguments == ["directory": ownerRoot, "mode": "fast"])
        }

        let holdRefresh = await estate.holdStateRead(2, of: ownerRoot)
        defer { holdRefresh.open() }
        store.openItemLink(secondID, from: .init(boardRoot: wrongRoot, remoteHost: remoteHost))
        try await eventually("warm cache renders full item while background refresh is held") {
            store.state?.root == ownerRoot && store.selectedItem?.id == secondID
        }
        #expect(store.linkDestination == nil)
        holdRefresh.open()
        try await settled(store)
        #expect(store.selectedItem?.id == secondID)
    }

    @Test @MainActor func coordinationTabHydratesFullStateAndFastHopPreservesWarmPeers() async throws {
        let secondID = "mn-feedbe"
        actor ModeAwareRunner {
            var invocations: [HolyMannaProcessInvocation] = []
            func record(_ invocation: HolyMannaProcessInvocation) -> Int {
                invocations.append(invocation)
                return invocations.count
            }
        }
        let recorder = ModeAwareRunner()
        let identity = HolyMannaActorIdentityStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-fast-coord-\(UUID()).json"))
        let client = HolyMannaBoardClient(identityStore: identity) { invocation, _ in
            _ = await recorder.record(invocation)
            if invocation.arguments.prefix(2) == ["manna", "locate"] {
                let id = invocation.arguments[2]
                return .init(stdout: try linkJSON([
                    "success": true, "id": id, "examined": 1, "unreadable": [], "absent": [],
                    "matches": [["name": "owner", "slug": "owner", "root": ownerRoot,
                                 "type": "item", "status": "open", "title": "work " + id]]
                ]), stderr: "", exitCode: 0)
            }
            let isFast = invocation.environment["MANNA_STATE_AGENT_DO"] == "none"
            let items: [[String: Any]] = [citedID, secondID].map { id in
                ["id": id, "title": "work \(id)", "title_plain": "work \(id)", "status": "open",
                 "effective": "ready", "kind": "item", "decision": false,
                 "blocked_by": [], "blockers": [], "dependents": [], "commits": [],
                 "prompt": ".handoff/\(id).md", "handoff_digest": "sha256:synthetic", "handoff_exists": true]
            }
            let peers: [[String: Any]] = isFast ? [] : [[
                "agent_id": "session-live-1", "status": "active", "attention": "working",
                "goal": "building", "paths": [], "holding": []
            ]]
            return .init(stdout: try linkJSON([
                "success": true, "generated_at": "now", "name": "owner", "root": ownerRoot,
                "total": 2, "counts": [:], "status_counts": [:],
                "now": [], "next": items, "dreams": [], "waves": [], "decisions": [], "tracks": [],
                "peers": peers, "attention": isFast ? [:] : ["working": 1], "coord": [:], "board": [:], "all": items,
                "drift": ["present": false, "count": 0, "kinds": [:], "findings": []],
                "git": ["dirty_paths": 0, "is_repo": true]
            ]), stderr: "", exitCode: 0)
        }
        let store = routingStore(client: client)
        defer { store.dismiss() }

        store.openItemLink(citedID, from: .init(boardRoot: wrongRoot, remoteHost: nil))
        try await settled(store)
        #expect(!store.isCoordinationLoaded)
        #expect(store.state?.peers.isEmpty == true)

        store.selectSheet(.coordination)
        try await eventually("coordination sheet hydrates full state") {
            store.isCoordinationLoaded && store.state?.peers.count == 1
        }
        let fullCall = try #require(await recorder.invocations.last)
        #expect(fullCall.environment["MANNA_STATE_LIVE_DRIFT"] == "0")
        #expect(fullCall.environment["MANNA_STATE_AGENT_DO"] == nil)

        store.openItemLink(secondID, from: .init(boardRoot: wrongRoot, remoteHost: nil))
        try await settled(store)
        #expect(store.selectedItem?.id == secondID)
        #expect(store.isCoordinationLoaded)
        #expect(store.state?.peers.map(\.agentID) == ["session-live-1"])
    }

}
