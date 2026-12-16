import Foundation
import Testing
@testable import Ghostty

/// Focused app-hosted coverage of identifier routing and board-link behavior.
struct HolyMannaBoardLinkTests {
    @Test(arguments: ["mn-abcdef", "mn-012345", "mn-0123456789abcdef"])
    func validIdentifiersAndURLRoundTrip(id: String) throws {
        #expect(HolyMannaLink.isIdentifier(id))
        let url = try #require(HolyMannaLink.url(for: id))
        #expect(HolyAutomationURLParser.boardItemID(from: url) == id)
        #expect(HolyAutomationURLParser.launchSpec(from: url) == nil)
    }

    @Test(arguments: ["", "mn-", "mn-abcde", "MN-abcdef", "mn-ABCDEF", "xmn-abcdef",
                      "_mn-abcdef", "émn-abcdef", "mn-abcdefg", "mn-abcdef_", "mn-abcdefé"])
    func invalidPatternsNeverLink(text: String) {
        #expect(!HolyMannaLink.isIdentifier(text))
        for offset in 0..<(text as NSString).length {
            #expect(HolyMannaLink.match(in: text, atUTF16Offset: offset) == nil)
        }
    }

    @Test func onlyTheIdentifierCellsInProseLink() {
        let line = "界 🔭 cite (`mn-abcdef`), then mn-123456."
        let first = (line as NSString).range(of: "mn-abcdef")
        let second = (line as NSString).range(of: "mn-123456")
        for offset in 0..<(line as NSString).length {
            let expected: NSRange? = NSLocationInRange(offset, first) ? first
                : (NSLocationInRange(offset, second) ? second : nil)
            #expect(HolyMannaLink.match(in: line, atUTF16Offset: offset) == expected)
        }
        #expect(HolyMannaLink.match(in: line, atUTF16Offset: -1) == nil)
    }

    @Test(arguments: ["https://board?item=mn-abcdef", "holy-ghostty://board?item=mn-ABCDEF",
                      "holy-ghostty://board?item=mn-abcdef&item=mn-123456",
                      "holy-ghostty://board?item=mn-abcdef&initialInput=touch+file",
                      "holy-ghostty://board/extra?item=mn-abcdef", "holy-ghostty://board?item=mn-abcdef%0A",
                      "holy-ghostty://user@board?item=mn-abcdef"])
    func malformedBoardRoutesRefuse(value: String) throws {
        #expect(HolyAutomationURLParser.boardItemID(from: try #require(URL(string: value))) == nil)
    }

    @Test func wrappedIdentifierUnderlineUsesViewportCellsAndBaseline() {
        let lines = HolyMannaLink.underlines(for: "mn-abcdef", startingAt: 18, columns: 10,
                                           origin: CGPoint(x: 8, y: 13), cellSize: CGSize(width: 9, height: 18))
        #expect(lines == [CGRect(x: 80, y: 32, width: 18, height: 1),
                          CGRect(x: 8, y: 50, width: 63, height: 1)])
    }

    @Test func wrappedPunctuationAndOtherWordsStayOutsideTheLink() {
        let word = "see/mn-abcdef."
        for offset in 0..<word.count {
            let match = HolyMannaLink.wrappedMatch(in: word, startingAt: 37, columns: 40,
                                                   clickedColumn: (37 + offset) % 40)
            #expect(match == ((4..<13).contains(offset) ? NSRange(location: 4, length: 9) : nil))
        }
        #expect(HolyMannaLink.wrappedMatch(in: "mn-abcdef", startingAt: 37, columns: 40, clickedColumn: 20) == nil)
        #expect(HolyMannaLink.wrappedMatch(in: "xmn-abcdef", startingAt: 37, columns: 40, clickedColumn: 0) == nil)
    }

    @Test func wrappedLongIdentifierRefusesAColumnSharedWithPunctuation() {
        let id = "mn-0123456789abcdef"
        #expect(HolyMannaLink.wrappedMatch(in: id, startingAt: 7, columns: 10, clickedColumn: 7)
                == NSRange(location: 0, length: id.count))
        #expect(HolyMannaLink.wrappedMatch(in: id + ".", startingAt: 7, columns: 10,
                                         clickedColumn: (7 + id.count) % 10) == nil)
    }

    @Test func allHoldersAreLocatedEvenWhenTheOriginHoldsTheItem() async throws {
        let calls = LinkCalls()
        let client = linkClient(states: ["/a": try linkState(root: "/a"), "/b": try linkState(root: "/b")], calls: calls)
        let result = try await HolyMannaBoardLinkResolver(client: client).resolve("mn-abcdef", from: linkOrigin)
        #expect(result.matches.map(\.root) == ["/a", "/b"])
        #expect(await calls.values.count == 1)
    }

    @Test(arguments: [Optional<String>.none, "builder@example.com"])
    func uniqueCrossBoardMatchUsesOneHostLookup(host: String?) async throws {
        let calls = LinkCalls()
        let client = linkClient(states: ["/a": try linkState(root: "/a", includesItem: false),
                                         "/b": try linkState(root: "/b")], calls: calls)
        let result = try await HolyMannaBoardLinkResolver(client: client).resolve(
            "mn-abcdef", from: .init(boardRoot: "/a", remoteHost: host))
        #expect(result.matches.map(\.root) == ["/b"])
        let invocations = await calls.values
        #expect(invocations.count == 1)
        #expect(invocations[0].displayCommand.contains("manna locate mn-abcdef --json"))
        #expect(invocations[0].remoteHost == host)
        if host != nil {
            #expect(invocations[0].remoteOperation?.kind == .boardLocate)
            #expect(invocations[0].remoteOperation?.isMutation == false)
            #expect(invocations[0].remoteOperation?.arguments == ["id": "mn-abcdef"])
        }
    }

    @Test func ambiguityAndUnknownRemainUnselectedSearches() async throws {
        for includesItem in [false, true] {
            let client = linkClient(states: ["/a": try linkState(root: "/a", includesItem: false),
                                             "/b": try linkState(root: "/b", includesItem: includesItem),
                                             "/c": try linkState(root: "/c", includesItem: includesItem)])
            let result = try await HolyMannaBoardLinkResolver(client: client).resolve("mn-abcdef", from: linkOrigin)
            #expect(result.matches.count == (includesItem ? 2 : 0))
            await verifySearch(client: client)
        }
    }

    @Test func unreadableBoardIsReportedBesideTheMatch() async throws {
        let client = linkClient(states: ["/b": try linkState(root: "/b"), "/c": "invalid JSON"])
        let result = try await HolyMannaBoardLinkResolver(client: client).resolve("mn-abcdef", from: linkOrigin)
        #expect(result.matches.map(\.root) == ["/b"])
        #expect(result.unreadable.map(\.root) == ["/c"])
    }

    @Test(arguments: ["wrong-id", "under-count", "relative-root", "duplicate-root"])
    func inconsistentLookupRepliesRefuse(shape: String) async throws {
        let match: [String: Any] = ["name": "board", "slug": "board", "root": shape == "relative-root" ? "relative" : "/board",
                                    "type": "item", "status": "open", "title": "target"]
        let data = try linkJSON(["success": true, "id": shape == "wrong-id" ? "mn-123456" : "mn-abcdef",
            "matches": shape == "duplicate-root" ? [match, match] : [match], "unreadable": [], "absent": [],
            "examined": shape == "under-count" ? 0 : 2])
        let client = HolyMannaBoardClient { _, _ in .init(stdout: data, stderr: "", exitCode: 0) }
        await #expect(throws: HolyMannaBoardClientError.self) {
            try await client.locate("mn-abcdef", for: linkOrigin)
        }
    }

    @Test @MainActor func unknownWithoutAFocusedBoardStillOpensBoardSearch() async throws {
        let store = linkStore(client: linkClient(states: [:]))
        store.openItemLink("mn-abcdef", from: .init(boardRoot: nil, remoteHost: nil))
        try await linkSettled(store)
        #expect(store.isPresented && store.surface == .board)
        #expect(store.grep == "mn-abcdef" && store.grepFocusRequest > 0)
        #expect(store.selectedItem == nil && store.dispatchNotice != nil)
        store.dismiss()
    }

    @Test @MainActor func scrollbackDoneCitationLandsOnItsDoneRowWithoutDispatch() async throws {
        let scrollback = "Earlier: mn-abcdef completed."
        let range = try #require(HolyMannaLink.match(in: scrollback, atUTF16Offset: 12))
        let id = (scrollback as NSString).substring(with: range)
        let calls = LinkCalls()
        let store = linkStore(client: linkClient(states: ["/a": try linkState(root: "/a", includesItem: false),
                                                         "/b": try linkState(root: "/b", status: "done")], calls: calls))
        store.boardFilter = .live
        store.trackFilter = "unrelated-track"
        store.openItemLink(id, from: linkOrigin)
        try await linkSettled(store)
        #expect(store.context.boardRoot == "/b")
        #expect(store.selectedItemID == id)
        #expect(store.boardFilter == .done)
        #expect(store.trackFilter == nil)
        #expect(store.boardSections.flatMap(\.items).map(\.id) == [id])
        #expect(store.selectedItem?.effective == "done")
        #expect(store.pendingDispatch == nil && store.pendingMutation == nil)
        #expect(await calls.values.allSatisfy { !$0.displayCommand.contains("manna claim") })
        store.dismiss()
    }

    @Test @MainActor func linkAndWorkerRequestCannotDispatchBeforeConfirmation() async throws {
        var launches = 0
        let store = linkStore(client: linkClient(states: ["/a": try linkState(root: "/a")]),
                              launcher: { _ in launches += 1; return UUID() })
        store.openItemLink("mn-abcdef", from: linkOrigin)
        try await linkSettled(store)
        #expect(launches == 0 && store.pendingDispatch == nil && store.pendingMutation == nil)
        store.confirmWorker()
        #expect(launches == 0)
        store.requestWorker(try #require(store.selectedItem))
        #expect(store.pendingDispatch != nil && launches == 0)
        store.confirmWorker()
        for _ in 0..<200 where store.isDispatching { try await Task.sleep(for: .milliseconds(5)) }
        #expect(launches == 1)
        store.dismiss()
    }

    @Test(arguments: ["dream", "claimed"]) @MainActor
    func linkedDreamsRefuseAndClaimsNameTheOwner(kind: String) async throws {
        let store = linkStore(client: linkClient(states: ["/a": try linkState(
            root: "/a", status: kind == "claimed" ? "in_progress" : "open", kind: kind == "dream" ? "dream" : "item")]))
        store.openItemLink("mn-abcdef", from: linkOrigin)
        try await linkSettled(store)
        store.requestWorker(try #require(store.selectedItem))
        #expect(store.pendingDispatch == nil)
        #expect(store.dispatchNotice != nil)
        if kind == "claimed" { #expect(store.dispatchNotice?.contains("other-worker") == true) }
        store.dismiss()
    }

    @Test @MainActor func dismissedOrEditedSearchCannotBeReopenedByLateResolution() async throws {
        let store = linkStore(client: linkClient(states: ["/a": try linkState(root: "/a")], delay: .milliseconds(60)))
        store.openItemLink("mn-abcdef", from: linkOrigin)
        store.grep = "different search"
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.grep == "different search")
        #expect(!store.isResolvingItemLink)
        store.openItemLink("mn-abcdef", from: linkOrigin)
        store.dismiss()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!store.isPresented)
        #expect(store.pendingDispatch == nil && store.pendingMutation == nil)
    }
}

private let linkOrigin = HolyMannaBoardContext(boardRoot: "/a", remoteHost: nil)

private actor LinkCalls {
    var values: [HolyMannaProcessInvocation] = []
    func record(_ value: HolyMannaProcessInvocation) { values.append(value) }
}

private func linkClient(states: [String: String], calls: LinkCalls = LinkCalls(), missingRoot: String? = nil,
                        delay: Duration = .zero) -> HolyMannaBoardClient {
    let identity = HolyMannaActorIdentityStore(fileURL: FileManager.default.temporaryDirectory
        .appendingPathComponent("holy-link-tests-\(UUID()).json"))
    let roots = Array(states.keys) + (missingRoot.map { [$0] } ?? [])
    return HolyMannaBoardClient(identityStore: identity) { invocation, _ in
        await calls.record(invocation)
        if delay > .zero { try? await Task.sleep(for: delay) }
        if invocation.displayCommand.contains("manna locate") {
            var matches: [[String: Any]] = []
            var unreadable: [[String: Any]] = []
            for root in states.keys.sorted() {
                guard let data = states[root]?.data(using: .utf8),
                      let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let items = payload["all"] as? [[String: Any]] else {
                    unreadable.append(["root": root, "reason": "invalid fixture ledger"])
                    continue
                }
                if let item = items.first(where: { $0["id"] as? String == "mn-abcdef" }) {
                    matches.append(["name": root, "slug": root, "root": payload["root"] ?? root,
                                    "type": item["kind"] ?? "item", "status": item["status"] ?? "open",
                                    "title": item["title"] ?? "item"])
                }
            }
            return .init(stdout: try linkJSON(["success": true, "id": "mn-abcdef", "matches": matches,
                "unreadable": unreadable, "absent": missingRoot.map { [$0] } ?? [], "examined": roots.count]),
                stderr: "", exitCode: 0)
        }
        if invocation.displayCommand.contains("estate") {
            return .init(stdout: try linkEstate(roots: states.keys.sorted()), stderr: "", exitCode: 0)
        }
        // A remote read names its directory as the typed Host Link operation's
        // argument. Until 2026-11-11 this fixture looked for it in the quoted
        // argv of the ssh command that Host Link replaced, found nothing for
        // any remote read, and both remote cases here failed on their first
        // executed run (mn-8993cd baseline: 2 of 20). `roots` is all a remote
        // read may name.
        let root = invocation.currentDirectoryPath
            ?? invocation.remoteOperation?.arguments["directory"].flatMap { roots.contains($0) ? $0 : nil }
        if let missingRoot, root == missingRoot {
            return .init(stdout: #"{"success":false,"error":"Storage not initialized. Run 'manna-core init' first."}"#,
                         stderr: "", exitCode: 2)
        }
        return .init(stdout: states[root ?? ""] ?? "invalid fixture root", stderr: "", exitCode: 0)
    }
}

private func linkState(root: String, includesItem: Bool = true, status: String = "open", kind: String = "item") throws -> String {
    var item: [String: Any] = ["id": "mn-abcdef", "title": "cited work", "title_plain": "cited work", "status": status,
        "effective": status == "open" ? (kind == "dream" ? "dream" : "ready") : status,
        "kind": kind, "decision": false, "blocked_by": [], "blockers": [], "dependents": [], "commits": [],
        "prompt": ".handoff/cited.md", "handoff_digest": "sha256:synthetic", "handoff_exists": true]
    if status == "in_progress" { item["claimed_by"] = "other-worker" }
    let items = includesItem ? [item] : []
    return try linkJSON(["success": true, "generated_at": "now", "name": root, "root": root,
        "total": items.count, "counts": [:], "status_counts": [:],
        "now": status == "in_progress" ? items : [], "next": status == "open" && kind == "item" ? items : [],
        "dreams": kind == "dream" ? items : [], "waves": [], "decisions": [], "tracks": [], "peers": [],
        "attention": [:], "coord": [:], "board": [:], "all": items,
        "drift": ["present": false, "count": 0, "kinds": [:], "findings": []],
        "git": ["dirty_paths": 0, "is_repo": true]])
}

private func linkEstate(roots: [String]) throws -> String {
    let boards: [[String: Any]] = roots.map { root in
        ["name": root, "root": root, "exists": true, "total": 1, "status_counts": [:], "dreams": 0,
         "decisions": 0, "drift_count": 0, "slug": root, "url": "manna://board",
         "coord": ["attention": [:], "needs_you": 0, "working": 0, "here": 0, "gone": 0]]
    }
    return try linkJSON(["generated_at": "now", "boards": boards, "count": boards.count,
                         "registry": "synthetic", "building": 0, "totals": ["needs_you": 0, "working": 0, "here": 0]])
}

private func linkJSON(_ value: [String: Any]) throws -> String {
    try #require(String(bytes: JSONSerialization.data(withJSONObject: value), encoding: .utf8))
}

@MainActor private func linkStore(
    client: HolyMannaBoardClient,
    launcher: (@MainActor (HolySessionLaunchSpec) throws -> UUID)? = nil
) -> HolyMannaBoardModeStore {
    HolyMannaBoardModeStore(workerPlanner: .fixture, client: client, workerLauncher: launcher,
                           workerExecutableResolver: .init { _, _ in "/synthetic/codex" },
                           workerDirectoryProbe: .init { _, _ in true },
                           workerWorktrees: .init { _, root, item, _, _ in
                               ["path": root + "/.dev/worktrees/manna-" + item,
                                "created": "false", "zpc_store": root + "/.zpc"]
                           }, prewarmer: LinkPrewarmer())
}

@MainActor private func linkSettled(_ store: HolyMannaBoardModeStore) async throws {
    for _ in 0..<200 where store.isResolvingItemLink { try await Task.sleep(for: .milliseconds(5)) }
    try #require(!store.isResolvingItemLink)
}

@MainActor private func verifySearch(client: HolyMannaBoardClient) async {
    let store = linkStore(client: client)
    store.openItemLink("mn-abcdef", from: linkOrigin)
    try? await linkSettled(store)
    #expect(store.grep == "mn-abcdef" && store.grepFocusRequest > 0)
    #expect(store.selectedItem == nil && store.pendingDispatch == nil && store.pendingMutation == nil)
    #expect(store.dispatchNotice != nil)
    store.dismiss()
}

private struct LinkPrewarmer: HolyMannaBoardPrewarming {
    func enqueueFocused(_ payload: HolyMannaStatePayload, context: HolyMannaBoardContext,
                        allowGeneration: Bool, usageGuardReason: String?, sink: @escaping HolyMannaWarmSink) async {}
    func enqueueEstate(_ payload: HolyMannaEstatePayload, baseContext: HolyMannaBoardContext,
                       focusedRoot: String?, allowGeneration: Bool, usageGuardReason: String?, sink: @escaping HolyMannaWarmSink) async {}
    func waitUntilIdle() async {}
}
