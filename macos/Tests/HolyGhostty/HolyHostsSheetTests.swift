import AppKit
import Combine
import Foundation
import SwiftUI
import Testing
@testable import Ghostty

/// The production Hosts sheet over an isolated store.
///
/// The sheet lives in a window that is fully transparent and placed far from
/// every screen, so nothing appears on the display and the app never becomes
/// active. Clicks are real mouse events sent to that window, which is the path
/// a click takes; what a row shows is read from the pixels it drew and from
/// the AppKit views SwiftUI created for it. Every session name is synthetic.
@MainActor
@Suite(.serialized, .enabled(if: holyInteractiveTestsEnabled))
struct HolyHostsSheetTests {

    /// Compiled with the candidate; execution belongs to the coordinated
    /// app-hosted gate. Only synthetic rows enter the production view.
    @Test func connectionDiscoveryStatesRenderInTheProductionSheet() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        store.presentRemoteHosts()
        let sheet = HolyHostsSheetHarness(store: store)
        defer { sheet.close() }
        await sheet.settle()
        #expect(await holyHostsWait { !store.localTmuxDiscoveryBusy })
        let row = fixture.local("holy-source-fixture", title: "Source fixture")
        for state in ["normal", "loading", "empty", "stale", "partial"] {
            var progress = HolyHostsDiscoveryProgress(socketCount: state == "empty" ? 0 : 2)
            progress.checkedSocketCount = state == "loading" ? 1 : progress.socketCount
            progress.inspectedSocketCount = state == "empty" ? 0 : 1
            progress.isFinished = state != "loading"
            progress.isStale = state == "stale"
            if state == "partial" { progress.scopeIssues = ["research": "Fixture permission denied"] }
            var visibleRow = row
            visibleRow.isStale = state == "stale"
            store.hosts.setSessions(state == "empty" ? [] : [visibleRow], for: .local)
            store.hosts.updateActivity(for: .local) {
                $0 = .init(isBusy: state == "loading", progress: progress)
            }
            await sheet.settle()
            #expect(try sheet.drawnRows().count == (state == "empty" ? 0 : 1))
            try sheet.snapshot("connections-discovery-" + state)
        }
    }

    // MARK: Row states

    @Test func rowsShowRestoreConnectingOpenAndTheFailureWithItsRetry() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let rows = (0..<60).map { index in
            fixture.local(String(format: "holy-project-%02d-claude-%08x", index, index * 2_654_435),
                          runtime: index.isMultiple(of: 3) ? "codex" : "claude",
                          title: String(format: "Project %02d", index),
                          objective: "Synthetic fixture task \(index)")
        }
        store.hosts.setSessions(rows, for: .local)
        store.presentRemoteHosts()
        let sheet = HolyHostsSheetHarness(store: store)
        defer { sheet.close() }
        await sheet.settle()

        // Eager stack (mn-15fcc3): every row in the bounded list is built without lazy phase churn.
        let drawn = try sheet.drawnRows()
        #expect(drawn == Array(0..<rows.count))
        let placed = try sheet.listState()
        #expect(try sheet.spinnerRows().isEmpty)
        try sheet.snapshot("hosts-normal-list")

        // Row 0 restored, row 1 still connecting, row 2 failed.
        let ordered = store.hosts.rows(for: .local)
        fixture.server.script(ordered[0].id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        _ = await store.restoreDiscoveredSession(ordered[0].session, on: nil)
        fixture.server.script(ordered[2].id, .absent)
        _ = await store.restoreDiscoveredSession(ordered[2].session, on: nil)
        let gate = fixture.server.hold(ordered[1].id)
        fixture.server.script(ordered[1].id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        let pending = Task { await store.restoreDiscoveredSession(ordered[1].session, on: nil) }
        #expect(await holyHostsWait { store.hosts.status(for: ordered[1].id) == .connecting })
        await sheet.settle()

        #expect(store.hosts.status(for: ordered[0].id) == .open)
        #expect(try sheet.marks(inRow: 0, .action).open > 0, "Open carries its green mark")
        #expect(try sheet.marks(inRow: 0, .action).failure == 0)
        #expect(try sheet.spinnerRows() == [1], "Connecting shows its spinner on the affected row only")
        #expect(try sheet.marks(inRow: 2, .action).failure > 0, "Retry is outlined on the failed row")
        #expect(try sheet.marks(inRow: 2, .text).failure > 0, "The failure is written on the affected row")
        #expect(try sheet.marks(inRow: 3, .action) == .init(open: 0, failure: 0), "An untouched row offers plain Restore")
        #expect(try sheet.marks(inRow: 3, .text).failure == 0)
        #expect(try sheet.listState() == placed, "Row states changed nothing about where rows are")
        #expect(try sheet.drawnRows() == drawn)
        // A click on a connecting row asks for nothing and selects nothing.
        let attempts = store.hostsRestoreAttemptsForTesting
        #expect(try sheet.clickAction(ofRow: 1))
        await sheet.settle()
        #expect(store.hostsRestoreAttemptsForTesting == attempts)
        #expect(store.hosts.selection.isEmpty)
        try sheet.snapshot("hosts-row-states")

        gate.open()
        #expect(await pending.value.isSuccess)
        await sheet.settle()
        #expect(try sheet.spinnerRows().isEmpty)
        #expect(try sheet.marks(inRow: 1, .action).open > 0)
    }

    @Test func clickingRestoreRunsTheRealRestoreAndOpensTheTerminal() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let rows = ["alpha", "bravo", "charlie"].map { fixture.local("holy-\($0)-claude-0a1b2c3d", title: $0.capitalized) }
        store.hosts.setSessions(rows, for: .local)
        store.presentRemoteHosts()
        let sheet = HolyHostsSheetHarness(store: store)
        defer { sheet.close() }
        await sheet.settle()
        let ordered = store.hosts.rows(for: .local)
        fixture.server.script(ordered[1].id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        let gate = fixture.server.hold(ordered[1].id, fromAnswer: 1)

        #expect(try sheet.clickAction(ofRow: 1), "The row's own Restore button was clicked")

        #expect(await holyHostsWait { store.hosts.status(for: ordered[1].id) == .connecting })
        await sheet.settle()
        #expect(try sheet.spinnerRows() == [1], "Connecting is visible at once")
        #expect(store.remoteHostsPresented)
        gate.open()
        #expect(await holyHostsWait { !store.remoteHostsPresented }, "A successful restore closes Hosts")
        let session = try #require(fixture.session(named: ordered[1].session.sessionName))
        #expect(store.selectedSessionID == session.id, "and brings its terminal forward")
        #expect(session.viewerState == .running)
        #expect(fixture.viewers.launches(of: ordered[1].session.sessionName).count == 1)

        // Clicking a row whose server cannot be asked leaves Hosts open with the reason.
        store.presentRemoteHosts()
        await sheet.settle()
        fixture.server.script(ordered[2].id, .unavailable("no server running on the fixture socket"))
        #expect(try sheet.clickAction(ofRow: 2))
        #expect(await holyHostsWait {
            if case .failed = store.hosts.status(for: ordered[2].id) { return true }
            return false
        })
        await sheet.settle()
        #expect(store.remoteHostsPresented, "A failure leaves Hosts open")
        #expect(try sheet.marks(inRow: 2, .action).failure > 0)
        #expect(try sheet.marks(inRow: 2, .text).failure > 0)
        #expect(store.sessions.count == 1, "Nothing was started for the row that failed")

        // Retry on the same row, now that the server answers.
        fixture.server.script(ordered[2].id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        #expect(try sheet.clickAction(ofRow: 2))
        #expect(await holyHostsWait { !store.remoteHostsPresented })
        #expect(store.selectedSessionID == fixture.session(named: ordered[2].session.sessionName)?.id)
    }

    // MARK: Bulk

    @Test func attachAllAfterClearReusesTheRosterAndIncludesSearchHiddenRows() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let rows = (1...3).map { fixture.local("holy-attach-\($0)", title: "Attachment \($0)") }
        for row in rows {
            fixture.server.script(row.id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
            #expect((await store.restoreDiscoveredSession(row, on: nil)).isSuccess)
        }
        let ids = Set(store.sessions.map(\.id))
        let original = try #require(store.sessions.first)
        store.setNote(original, to: "keep the conversation")
        store.detachAllSessions() // Fixture viewers only, never a live session.
        #expect(store.sessions.isEmpty)
        #expect(store.archivedSessions.count == 3)
        for row in rows {
            fixture.server.script(row.id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        }
        store.hosts.setSessions(rows, for: .local)
        store.presentRemoteHosts()
        let sheet = HolyHostsSheetHarness(store: store)
        defer { sheet.close() }
        await sheet.settle()
        #expect(sheet.setSearch("Attachment 1"))
        await sheet.settle()
        #expect(store.hosts.selection.isEmpty, "Attach All needs no manual selection")
        #expect(sheet.clickAttachAll())
        #expect(await holyHostsWait { store.hosts.bulkRestore?.isFinished == true })
        #expect(store.hosts.bulkRestore?.requestedCount == 3, "All on this connection, including hidden rows")
        #expect(store.hosts.bulkRestore?.isCompleteSuccess == true)
        #expect(Set(store.sessions.map(\.id)) == ids, "Clear followed by Attach All keeps the roster identities")
        #expect(store.sessions.first { $0.id == original.id }?.note == "keep the conversation")
        #expect(store.restorePresented == false, "Attachment does not enter crash recovery")
        #expect(fixture.viewers.launches.allSatisfy { $0.mayCreateSession == false })
        #expect(store.archivedSessions.isEmpty)
        await sheet.settle()
        try sheet.snapshot("hosts-attach-all-after-clear")
    }

    @Test func aBulkRestoreShowsItsProgressAndEveryOutcome() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let rows = (1...6).map { fixture.local("holy-batch-\($0)-claude-0000000\($0)", title: "Batch \($0)") }
        store.hosts.setSessions(rows, for: .local)
        store.presentRemoteHosts()
        let sheet = HolyHostsSheetHarness(store: store)
        defer { sheet.close() }
        await sheet.settle()
        let ordered = store.hosts.rows(for: .local)
        for index in 0..<2 {
            fixture.server.script(ordered[index].id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        }
        fixture.server.script(ordered[2].id, .absent)
        fixture.viewers.behaviorBySessionName[ordered[3].session.sessionName] = .exits
        fixture.server.script(ordered[3].id, .present(attachedClientCount: 0))

        // Four rows are selected by clicking them.
        for index in 0..<4 {
            #expect(try sheet.clickBody(ofRow: index))
            await sheet.settle()
        }
        #expect(store.hosts.selection == Set(ordered.prefix(4).map(\.id)))

        #expect(try sheet.clickRestoreSelected(), "Restore Selected was clicked")
        #expect(await holyHostsWait { store.hosts.bulkRestore?.isFinished == true })
        await sheet.settle()

        let report = try #require(store.hosts.bulkRestore)
        #expect(report.requestedCount == 4)
        #expect(report.entries.allSatisfy { $0.outcome != nil })
        #expect(report.succeededCount == 2)
        #expect(report.summary == "2 of 4 attached · 2 failed and stayed selected")
        #expect(store.hosts.selection == [ordered[2].id, ordered[3].id], "The two failures are still selected")
        #expect(store.remoteHostsPresented, "A bulk restore keeps Hosts open")
        #expect(try sheet.marks(inRow: 0, .action).open > 0)
        #expect(try sheet.marks(inRow: 1, .action).open > 0)
        #expect(try sheet.marks(inRow: 2, .text).failure > 0)
        #expect(try sheet.marks(inRow: 3, .text).failure > 0)
        #expect(try sheet.marks(inRow: 4, .action) == .init(open: 0, failure: 0), "An unselected row was left alone")
        try sheet.snapshot("hosts-bulk-outcome")
    }

    // MARK: Stability

    private typealias Reply = HolyRemoteTmuxDiscoveryService.HostsTestReply

    fileprivate nonisolated static func line(_ name: String, runtime: String = "", title: String = "") -> String {
        [name, "0", "1", title, runtime, "", "/fixture/\(name)", "", "", ""].joined(separator: "\u{1F}")
    }

    private actor Fleet {
        var names: [String]
        var titles: [String: String] = [:]
        private(set) var refreshes = 0

        init(names: [String]) { self.names = names }

        func remove(_ name: String) { names.removeAll { $0 == name } }
        func retitle(_ name: String, _ title: String) { titles[name] = title }

        func discover(
            host: HolyRemoteHostRecord,
            progress: @escaping HolyRemoteTmuxDiscoveryService.HostsProgress
        ) async throws -> [HolyDiscoveredTmuxSession] {
            refreshes += 1
            let titles = titles
            let census = names.map { HolyHostsSheetTests.line($0) }.joined(separator: "\n")
            return try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
                host: host,
                inventory: ["default": .output(""), "holy": .output(census)],
                detailPublicationInterval: .zero,
                onProgress: progress
            ) { _, name in
                try? await Task.sleep(for: .milliseconds(1))
                let index = Int(name.suffix(3)) ?? 0
                return .output(HolyHostsSheetTests.line(
                    name, runtime: index.isMultiple(of: 2) ? "claude" : "codex",
                    title: titles[name] ?? "Project \(name.suffix(3))"
                ))
            }
        }
    }

    @Test func scrollPositionSelectionAndRowsHoldThroughRefreshAndEnrichment() async throws {
        let names = (0..<120).map { String(format: "holy-worker-%03d", $0) }
        let fleet = Fleet(names: names)
        let fixture = try HolyHostsStoreFixture(localDiscovery: { host, progress in
            try await fleet.discover(host: host, progress: progress)
        })
        defer { fixture.close() }
        let store = fixture.store
        store.refreshLocalTmuxSessions()
        #expect(await holyHostsWait { !store.localTmuxDiscoveryBusy && store.hosts.rows(for: .local).count == 120 })
        store.presentRemoteHosts()
        let sheet = HolyHostsSheetHarness(store: store)
        defer { sheet.close() }
        await sheet.settle()
        // The sheet asks for a refresh as it appears. Let it finish first.
        #expect(await holyHostsWait { !store.localTmuxDiscoveryBusy })
        await sheet.settle()

        // The reader is forty rows down, with two rows selected.
        let ordered = store.hosts.rows(for: .local)
        let offset = try sheet.scrollList(toRow: 40)
        store.hosts.selection = [ordered[41].id, ordered[44].id]
        await sheet.settle()
        let before = try sheet.listState()
        #expect(before.offset == offset)
        #expect(try sheet.isRowOnScreen(42))
        let published = store.hosts.rowPublicationCount
        let picture = try sheet.listPicture()

        // Three refreshes of an unchanged fleet: each is a census followed by
        // one hundred and twenty inspections, every one free to publish.
        let refreshesBefore = await fleet.refreshes
        for _ in 0..<3 {
            #expect(await holyHostsWait { !store.localTmuxDiscoveryBusy })
            store.refreshLocalTmuxSessions()
            #expect(await holyHostsWait { !store.localTmuxDiscoveryBusy })
            await sheet.settle()
        }

        #expect(await fleet.refreshes == refreshesBefore + 3)
        #expect(try sheet.listState() == before, "Same offset and the same height")
        #expect(store.hosts.rowPublicationCount == published)
        #expect(store.hosts.selection == [ordered[41].id, ordered[44].id])
        #expect(try sheet.listPicture() == picture, "The list is drawn identically, pixel for pixel")

        // A session far above the reader ends, and one in view is renamed.
        await fleet.remove(ordered[5].session.sessionName)
        await fleet.retitle(ordered[42].session.sessionName, "Renamed In Place")
        store.refreshLocalTmuxSessions()
        #expect(await holyHostsWait { !store.localTmuxDiscoveryBusy })
        await sheet.settle()

        let changed = try sheet.listState()
        let current = store.hosts.rows(for: .local)
        #expect(current.count == 119, "Genuine absence is applied")
        #expect(current.map(\.id) == ordered.map(\.id).filter { $0 != ordered[5].id }, "Nothing else moved")
        #expect(current.first { $0.id == ordered[42].id }?.title == "Renamed In Place", "A real change arrives in its row")
        #expect(changed.documentHeight == before.documentHeight - HolyHostsSheetHarness.rowHeight)
        // Under the plain stack (mn-15fcc3), NSScrollView preserves its exact
        // clip origin instead of resetting to the top when a row leaves.
        #expect(changed.offset == before.offset,
                "The scrollview kept its exact scroll offset without jumping to the top")
        #expect(try sheet.listPicture() != picture, "The list was redrawn for a real change")
        #expect(store.hosts.selection == [ordered[41].id, ordered[44].id])
    }

    // MARK: Open, close, search and host switching

    @Test func openingClosingSearchingAndSwitchingHostsDuringARefreshLeaveNothingBehind() async throws {
        let names = (0..<40).map { String(format: "holy-worker-%03d", $0) }
        let fleet = Fleet(names: names)
        let identity = HolyHostLinkSessionIdentity(
            socket: "holy", serverEpoch: String(repeating: "b", count: 64), sessionID: "$1", created: "1700000000"
        )
        let remoteReads = HolyHostsDeliveryLog()
        let fixture = try HolyHostsStoreFixture(
            localDiscovery: { host, progress in try await fleet.discover(host: host, progress: progress) },
            remoteDiscovery: { host, progress in
                remoteReads.record(host.displayTitle)
                // A census row first, then the inspected row: remote-shaped data.
                var census = HolyDiscoveredTmuxSession(
                    hostID: host.id, hostLabel: host.displayTitle, hostDestination: host.sshDestination,
                    tmuxSocketName: "holy", sessionName: "studio-ledger", title: nil,
                    runtimeRawValue: nil, objective: nil, workingDirectory: nil, bootstrapCommand: nil,
                    taskTitle: nil, taskSource: nil, gitSummary: nil,
                    attachedClientCount: 0, windowCount: 2, discoveredAt: .now
                )
                census.liveIdentity = identity
                census.isMetadataComplete = false
                var first = HolyHostsDiscoveryProgress(socketCount: 1)
                first.coreInventoryOnly = true
                first.inspectedSocketCount = 1
                await progress([census], first)
                var inspected = HolyDiscoveredTmuxSession(
                    hostID: host.id, hostLabel: host.displayTitle, hostDestination: host.sshDestination,
                    tmuxSocketName: "holy", sessionName: "studio-ledger", title: "Studio Ledger",
                    runtimeRawValue: "codex", objective: nil, workingDirectory: nil, bootstrapCommand: nil,
                    taskTitle: nil, taskSource: nil, gitSummary: nil,
                    attachedClientCount: 0, windowCount: 2, discoveredAt: .now
                )
                inspected.liveIdentity = identity
                var done = HolyHostsDiscoveryProgress(socketCount: 1)
                done.inspectedSocketCount = 1
                done.lastSuccessAt = .now
                await progress([inspected], done)
                return [inspected]
            }
        )
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost("Fixture Studio")
        store.setRemoteHostsForTesting([host])

        // Open and close five times while refreshes are in flight.
        weak var lastView: NSView?
        for round in 0..<5 {
            store.presentRemoteHosts()
            let sheet = HolyHostsSheetHarness(store: store)
            lastView = sheet.hosting
            await sheet.settle()
            if round == 2 {
                #expect(await holyHostsWait { !store.localTmuxDiscoveryBusy })
                #expect(sheet.setSearch("worker-01"), "The search field accepts text")
                await sheet.settle()
                #expect(try sheet.listState().documentHeight == 10 * HolyHostsSheetHarness.rowHeight,
                        "Search narrows the list to its ten matches")
                // A refresh during the search leaves the search and its rows alone.
                store.refreshLocalTmuxSessions()
                #expect(await holyHostsWait { !store.localTmuxDiscoveryBusy })
                await sheet.settle()
                #expect(try sheet.listState().documentHeight == 10 * HolyHostsSheetHarness.rowHeight)
                #expect(sheet.searchText == "worker-01", "A refresh does not clear the search")
                #expect(sheet.setSearch(""))
                await sheet.settle()
                #expect(try sheet.listState().documentHeight == 40 * HolyHostsSheetHarness.rowHeight)
            }
            if round == 3 {
                #expect(await holyHostsWait { store.hosts.rows(for: .remote(host.id)).first?.title == "Studio Ledger" })
                // A search that matches twenty of this Mac's forty sessions and
                // the other host's one.
                #expect(sheet.setSearch("codex"))
                await sheet.settle()
                #expect(try sheet.listState().documentHeight == 20 * HolyHostsSheetHarness.rowHeight)
                // One of this Mac's rows is selected before the switch.
                let chosen = try #require(store.hosts.rows(for: .local).first).id
                store.hosts.selection = [chosen]
                // Clicking the other host in the selector shows that host's
                // session, still under the same search.
                #expect(await sheet.selectConnection {
                    (try? sheet.listState().documentHeight) == HolyHostsSheetHarness.rowHeight
                }, "The host selector switches connections")
                #expect(sheet.searchText == "codex", "Switching hosts keeps the search")
                #expect(store.hosts.selection == [chosen], "Each connection keeps its own selection")
                store.hosts.selection = []
            }
            store.remoteHostsPresented = false
            sheet.close()
        }
        #expect(await holyHostsWait { !store.localTmuxDiscoveryBusy && !store.isRemoteDiscoveryBusy(for: host) })
        for _ in 0..<50 where lastView != nil { try await Task.sleep(for: .milliseconds(20)) }

        #expect(lastView == nil, "A closed sheet's view is released: no refresh still holds it")
        #expect(store.hosts.rows(for: .local).count == 40)
        #expect(store.hosts.rows(for: .remote(host.id)).map(\.title) == ["Studio Ledger"])
        // A completed remote read stamps its host, and the store saves the
        // host list. Under a fixture that save stops in the fixture.
        #expect(fixture.saves.recorded.contains("remote-hosts"))
        #expect(store.hosts.rows(for: .remote(host.id)).first?.runtime == .codex)
        #expect(store.hosts.rows(for: .local).allSatisfy { $0.session.hostDestination == "localhost" },
                "A completion lands only under its own connection")
        #expect(Set(remoteReads.recorded) == ["Fixture Studio"])
        // The background refresh that keeps roster names current still runs.
        let refreshes = await fleet.refreshes
        store.refreshLocalTmuxSessions()
        #expect(await holyHostsWait { !store.localTmuxDiscoveryBusy })
        #expect(await fleet.refreshes == refreshes + 1)
    }
}

// MARK: - Harness

/// The production sheet in a window nobody can see: fully transparent, placed
/// far from every screen, never key, in an app that never becomes active.
@MainActor
final class HolyHostsSheetHarness {
    static let rowHeight = HolyHostsRowMetrics.height

    enum Region {
        /// The primary action cell of a row.
        case action
        /// The title and detail lines of a row.
        case text
    }

    /// Pixels of the two state colours a row can carry.
    struct Marks: Equatable {
        /// The green of an open connection.
        var open: Int
        /// The red of a failed restore.
        var failure: Int
    }

    struct ListState: Equatable {
        let offset: CGFloat
        let documentHeight: CGFloat
    }

    let hosting: NSHostingView<HolyRemoteHostsSheet>
    private let window: NSWindow

    init(store: HolyWorkspaceStore, size: NSSize = .init(width: 1_180, height: 760)) {
        hosting = NSHostingView(rootView: HolyRemoteHostsSheet(store: store))
        hosting.frame = NSRect(origin: .zero, size: size)
        window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -30_000, y: -30_000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.hasShadow = false
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.transient, .ignoresCycle, .stationary]
        window.contentView = hosting
        // Ordered in so the view receives events as it would in the app. The
        // window stays invisible and is never made key.
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
    }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    /// Lets published changes reach the view and lays it out.
    func settle() async {
        for _ in 0..<4 {
            try? await Task.sleep(for: .milliseconds(15))
            hosting.needsLayout = true
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
    }

    // MARK: Views SwiftUI created

    private func views(under root: NSView? = nil) -> [NSView] {
        var found: [NSView] = []
        var queue: [NSView] = [root ?? hosting]
        while !queue.isEmpty {
            let view = queue.removeFirst()
            found.append(view)
            queue.append(contentsOf: view.subviews)
        }
        return found
    }

    private func views(named fragment: String, under root: NSView? = nil) -> [NSView] {
        views(under: root).filter { String(describing: type(of: $0)).contains(fragment) }
    }

    /// The scroll view of the session list: the widest one in the sheet.
    private func listScrollView() throws -> NSScrollView {
        try #require(views().compactMap { $0 as? NSScrollView }.max { $0.frame.width < $1.frame.width })
    }

    /// The scroll view of the host selector: the narrowest one in the sheet.
    private func hostScrollView() throws -> NSScrollView {
        try #require(views().compactMap { $0 as? NSScrollView }.min { $0.frame.width < $1.frame.width })
    }

    // MARK: Rows

    /// Row `index` in the list's own document coordinates. Rows are a fixed
    /// height in one plain column, so a row's place follows from its index.
    private func rowRect(_ index: Int, in document: NSView) -> NSRect {
        let y = CGFloat(index) * Self.rowHeight
        return NSRect(
            x: 0, y: document.isFlipped ? y : document.bounds.height - y - Self.rowHeight,
            width: document.bounds.width, height: Self.rowHeight
        )
    }

    /// Whether row `index` exists and lies wholly inside the part of the list
    /// that is on screen.
    func isRowOnScreen(_ index: Int) throws -> Bool {
        let scrollView = try listScrollView()
        let document = try #require(scrollView.documentView)
        guard index >= 0, CGFloat(index + 1) * Self.rowHeight <= document.bounds.height else { return false }
        return scrollView.contentView.documentVisibleRect.contains(rowRect(index, in: document))
    }

    /// Where the primary action cell of a row ends, from the row's own frame.
    private func actionEnd(of rowFrame: NSRect) -> CGFloat {
        rowFrame.maxX - HolyHostsRowMetrics.horizontalPadding - HolyHostsRowMetrics.moreWidth
            - HolyHostsRowMetrics.spacing
    }

    /// The rows the list has drawn, by index. A lazy list draws the rows it
    /// has built and leaves the rest of its document empty, so a row's place
    /// holding one flat colour is a row that was never built.
    func drawnRows() throws -> [Int] {
        let document = try #require(try listScrollView().documentView)
        let bitmap = try picture(of: document)
        let data = try #require(bitmap.bitmapData)
        let scale = CGFloat(bitmap.pixelsHigh) / document.bounds.height
        let bytesPerPixel = bitmap.bitsPerPixel / 8
        try #require(bytesPerPixel >= 3)
        func pixel(_ x: Int, _ y: Int) -> UInt32 {
            let bytes = data + y * bitmap.bytesPerRow + x * bytesPerPixel
            return UInt32(bytes[0]) << 16 | UInt32(bytes[1]) << 8 | UInt32(bytes[2])
        }
        var drawn: [Int] = []
        for index in 0..<Int(document.bounds.height / Self.rowHeight) {
            // Inside the row, clear of the hairline between rows.
            let top = Int((CGFloat(index) * Self.rowHeight + 6) * scale)
            let bottom = min(Int((CGFloat(index + 1) * Self.rowHeight - 6) * scale), bitmap.pixelsHigh)
            guard top < bottom else { continue }
            let first = pixel(0, top)
            var varied = false
            scan: for y in stride(from: top, to: bottom, by: 2) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) where pixel(x, y) != first {
                    varied = true
                    break scan
                }
            }
            if varied { drawn.append(index) }
        }
        return drawn
    }

    /// Rows that show a progress spinner in the list.
    func spinnerRows() throws -> [Int] {
        let document = try #require(try listScrollView().documentView)
        return views(under: document).compactMap { $0 as? NSProgressIndicator }
            .map { Int($0.convert($0.bounds, to: document).midY / Self.rowHeight) }
            .sorted()
    }

    // MARK: Clicks

    private func click(_ point: NSPoint) {
        for (type, number) in [(NSEvent.EventType.leftMouseDown, 1), (.leftMouseUp, 2)] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: number, clickCount: 1, pressure: 1
            ) else { continue }
            window.sendEvent(event)
        }
    }

    /// Clicks a row's primary action cell. False when the row is not on screen.
    func clickAction(ofRow index: Int) throws -> Bool {
        guard try isRowOnScreen(index) else { return false }
        let document = try #require(try listScrollView().documentView)
        let frame = document.convert(rowRect(index, in: document), to: nil)
        click(NSPoint(x: actionEnd(of: frame) - 30, y: frame.midY))
        return true
    }

    /// Clicks a row away from its controls, which selects or deselects it.
    func clickBody(ofRow index: Int) throws -> Bool {
        guard try isRowOnScreen(index) else { return false }
        let document = try #require(try listScrollView().documentView)
        let frame = document.convert(rowRect(index, in: document), to: nil)
        click(NSPoint(x: frame.minX + 320, y: frame.midY))
        return true
    }

    /// Clicks Restore Selected: the button beside the bulk bar's own menu,
    /// which is the lowest menu button in the sheet. Rows hold none.
    func clickRestoreSelected() throws -> Bool {
        guard let menu = views(named: "PopupButton").min(by: {
            $0.convert($0.bounds, to: nil).midY < $1.convert($1.bounds, to: nil).midY
        }) else { return false }
        let frame = menu.convert(menu.bounds, to: nil)
        click(NSPoint(x: frame.minX - 70, y: frame.midY))
        return true
    }

    /// Attach All is immediately beside the search field, above selection.
    func clickAttachAll() -> Bool {
        guard let field = searchField else { return false }
        let frame = field.convert(field.bounds, to: nil)
        click(NSPoint(x: frame.maxX + 50, y: frame.midY))
        return true
    }

    /// Clicks down the host selector until the given condition holds.
    func selectConnection(until isSelected: @MainActor () -> Bool) async -> Bool {
        guard let list = try? hostScrollView() else { return false }
        let frame = list.convert(list.bounds, to: nil)
        var y = frame.maxY - 12
        while y > frame.minY {
            click(NSPoint(x: frame.midX - 30, y: y))
            await settle()
            if isSelected() { return true }
            y -= 14
        }
        return false
    }

    // MARK: Search

    private var searchField: NSTextField? {
        views().compactMap { $0 as? NSTextField }.first { $0.isEditable }
    }

    var searchText: String? { searchField?.stringValue }

    /// Types into the search field the way an edit does.
    @discardableResult
    func setSearch(_ text: String) -> Bool {
        guard let field = searchField else { return false }
        field.stringValue = text
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        return true
    }

    // MARK: Scrolling and pictures

    @discardableResult
    func scrollList(toRow index: Int) throws -> CGFloat {
        let scrollView = try listScrollView()
        let offset = CGFloat(index) * Self.rowHeight
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        return offset
    }

    func listState() throws -> ListState {
        let scrollView = try listScrollView()
        return ListState(
            offset: scrollView.contentView.bounds.origin.y,
            documentHeight: scrollView.documentView?.frame.height ?? 0
        )
    }

    private func picture(of view: NSView) throws -> NSBitmapImageRep {
        let bounds = view.bounds
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: bounds))
        view.cacheDisplay(in: bounds, to: bitmap)
        return bitmap
    }

    /// The list region as drawn.
    func listPicture() throws -> Data {
        try #require(try picture(of: try listScrollView()).representation(using: .png, properties: [:]))
    }

    /// Counts the state colours a row drew in one of its regions.
    func marks(inRow index: Int, _ region: Region) throws -> Marks {
        try #require(try isRowOnScreen(index), "Row \(index) is not on screen")
        let document = try #require(try listScrollView().documentView)
        let bitmap = try picture(of: hosting)
        let scale = CGFloat(bitmap.pixelsWide) / hosting.bounds.width
        let frame = document.convert(rowRect(index, in: document), to: hosting)
        let actionEnd = actionEnd(of: frame)
        let columns: ClosedRange<CGFloat>
        switch region {
        case .action: columns = (actionEnd - HolyHostsRowMetrics.actionWidth)...actionEnd
        case .text: columns = (frame.minX + 70)...(actionEnd - 310)
        }
        let top = hosting.isFlipped ? frame.midY - 21 : hosting.bounds.height - frame.midY - 21
        var marks = Marks(open: 0, failure: 0)
        for y in Int(top * scale)..<Int((top + 42) * scale) {
            for x in Int(columns.lowerBound * scale)..<Int(columns.upperBound * scale) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let red = color.redComponent, green = color.greenComponent, blue = color.blueComponent
                if green > 0.5, green - red > 0.2, green - blue > 0.1 { marks.open += 1 }
                if red > 0.6, red - green > 0.3, red - blue > 0.3 { marks.failure += 1 }
            }
        }
        return marks
    }

    /// Writes the whole sheet as drawn to `.dev/hosts-visuals` at the root of
    /// this checkout.
    func snapshot(_ name: String, file: String = #filePath) throws {
        let png = try #require(try picture(of: hosting).representation(using: .png, properties: [:]))
        let root = URL(fileURLWithPath: file)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let directory = root.appendingPathComponent(".dev/hosts-visuals", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appendingPathComponent(name + ".png"))
    }
}
