import Combine
import Foundation
import Testing
@testable import Ghostty

/// The Hosts list as the sheet draws it: rows that hold their place, an
/// unchanged refresh that publishes nothing, and a refresh through the real
/// store that neither downgrades what is known nor repaints the workspace.
@MainActor
@Suite(.serialized)
struct HolyHostsPresentationTests {
    @Test func changingAnExplicitRemoteSourceRemovesRowsFromThePreviousChoice() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        var host = HolyRemoteHostRecord(label: "Fixture", sshDestination: "fixture.invalid", tmuxSocketName: "holy")
        store.upsertRemoteHost(host)
        let scope = HolyHostsScope.remote(host.id)
        let row = session("old-source")
        store.hosts.setSessions([row], for: scope)
        store.hosts.selection = [row.id]
        host.tmuxSocketName = "/custom/socket"
        store.upsertRemoteHost(host)
        #expect(store.hosts.rows(for: scope).isEmpty)
        #expect(store.hosts.selection.isEmpty)
    }

    @Test func localSourcePreferenceReachesDiscoveryWithoutBroadening() async throws {
        actor Sources {
            var received: [String?] = []
            func record(_ source: String?) { received.append(source) }
        }
        let sources = Sources()
        let fixture = try HolyHostsStoreFixture(localDiscovery: { host, _ in
            await sources.record(host.tmuxSocketName)
            return []
        })
        defer { fixture.close() }
        let store = fixture.store
        #expect(store.setLocalTmuxSourceOverride("/custom/socket with spaces"))
        #expect(!store.setLocalTmuxSourceOverride("relative/socket"))
        #expect(store.localTmuxSourceOverride == "/custom/socket with spaces")
        store.refreshLocalTmuxSessions()
        #expect(await holyHostsWait { !store.localTmuxDiscoveryBusy })
        #expect(await sources.received == ["/custom/socket with spaces"])
        #expect(store.setLocalTmuxSourceOverride(""))
        #expect(store.localTmuxSourceOverride == nil)
    }

    private func session(
        _ name: String,
        title: String? = nil,
        runtime: String? = nil,
        objective: String? = nil,
        task: String? = nil,
        attached: Int = 0,
        complete: Bool = true,
        at date: Date = .init(timeIntervalSince1970: 1_000)
    ) -> HolyDiscoveredTmuxSession {
        var session = HolyDiscoveredTmuxSession(
            hostID: HolyHostsStoreFixture.localHostID, hostLabel: "This Mac", hostDestination: "localhost",
            tmuxSocketName: "holy-fixture", sessionName: name, title: title, runtimeRawValue: runtime,
            objective: objective, workingDirectory: "/Users/fixture/Projects/\(name)", bootstrapCommand: nil,
            taskTitle: task, taskSource: nil, gitSummary: nil,
            attachedClientCount: attached, windowCount: 1, discoveredAt: date
        )
        session.isMetadataComplete = complete
        return session
    }

    // MARK: Stable rows

    @Test func aRowKeepsItsPlaceWhileItsDetailsArrive() {
        let hosts = HolyHostsPresentation()
        // The census: three sessions, none classified yet.
        hosts.setSessions([
            session("zeta", complete: false), session("alpha", complete: false), session("mid", complete: false),
        ], for: .local)
        let censusOrder = hosts.rows(for: .local).map(\.session.sessionName)
        #expect(censusOrder == ["alpha", "mid", "zeta"], "A list that was empty fills in order")

        // Inspections land: runtimes and titles that would sort differently.
        hosts.setSessions([
            session("zeta", title: "Aardvark", runtime: "claude"),
            session("alpha", title: "Zebra", runtime: "shell"),
            session("mid", complete: false),
        ], for: .local)

        let rows = hosts.rows(for: .local)
        #expect(rows.map(\.session.sessionName) == censusOrder, "Enrichment never moves a row")
        #expect(rows.map(\.runtime) == [.shell, nil, .claude], "Each row shows its own runtime where it stands")
        #expect(rows.map(\.title) == ["Zebra", "mid", "Aardvark"])
        #expect(HolyRemoteHostsSheet.runtimeTally(of: rows) == "Claude 1 · Shell 1 · Unclassified 1")

        // Only the user puts the list back in order.
        hosts.sortRows(for: .local)
        #expect(hosts.rows(for: .local).map(\.session.sessionName) == ["zeta", "alpha", "mid"])
    }

    @Test func anUnchangedRefreshPublishesNothing() {
        let hosts = HolyHostsPresentation()
        let fleet = (0..<50).map { session("holy-worker-\($0)", title: "Project \($0)", runtime: "claude") }
        hosts.setSessions(fleet, for: .local)
        let rows = hosts.rows(for: .local)
        let published = hosts.rowPublicationCount
        var changes = 0
        let observation = hosts.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }

        // The same fleet, seen later: first as a census, then inspected again.
        let later = Date(timeIntervalSince1970: 5_000)
        hosts.setSessions(fleet.map { var row = $0.observed(at: later); row.isMetadataComplete = false; return row }, for: .local)
        hosts.setSessions(fleet.map { $0.observed(at: later) }.shuffled(), for: .local)

        #expect(hosts.rowPublicationCount == published)
        #expect(changes == 0, "Nothing a view observes changed")
        #expect(hosts.rows(for: .local) == rows, "The rows are the same values, observation time included")
        #expect(hosts.sessions(for: .local).allSatisfy { $0.discoveredAt == later }, "The inventory itself is current")
    }

    @Test func realChangesTouchOnlyTheirOwnRows() {
        let hosts = HolyHostsPresentation()
        hosts.setSessions(["a", "b", "c", "d"].map { session($0, title: $0.uppercased(), runtime: "claude") }, for: .local)
        let before = hosts.rows(for: .local)
        hosts.selection = [before[1].id, before[2].id]
        hosts.setStatus(.failed("gone"), for: before[1].id)
        hosts.setStatus(.open, for: before[3].id)
        let later = Date(timeIntervalSince1970: 7_000)

        // b ended, c changed, e is new.
        hosts.setSessions([
            session("a", title: "A", runtime: "claude", at: later),
            session("c", title: "C", runtime: "claude", attached: 3, at: later),
            session("d", title: "D", runtime: "claude", at: later),
            session("e", title: "0 sorts first", runtime: "claude", at: later),
        ], for: .local)

        let after = hosts.rows(for: .local)
        #expect(after.map(\.session.sessionName) == ["a", "c", "d", "e"], "A new session joins at the end; nothing shuffles")
        #expect(after[0] == before[0], "An untouched row is the same value")
        #expect(after[2] == before[3])
        #expect(after[1].session.attachedClientCount == 3, "A real change arrives")
        #expect(after[1].activity == "3 clients · 1 window")
        #expect(hosts.selection == [before[2].id], "Selection keeps what still exists")
        #expect(hosts.status(for: before[1].id) == .needsViewer, "Row state for a session that ended is dropped")
        #expect(hosts.status(for: before[3].id) == .open)
    }

    /// An update that changes nothing adds no connection and publishes
    /// nothing, even for a connection nobody has refreshed.
    @Test func anUpdateThatChangesNothingAddsNoConnection() {
        let hosts = HolyHostsPresentation()
        var publications = 0
        let observation = hosts.objectWillChange.sink { publications += 1 }
        defer { observation.cancel() }
        let stranger = HolyHostsScope.remote(UUID())

        hosts.updateActivity(for: stranger) { $0.progress?.journalIssue = "journal" }
        #expect(hosts.activity[stranger] == nil)
        #expect(publications == 0)

        hosts.updateActivity(for: stranger) { $0.isBusy = true }
        #expect(hosts.activity[stranger]?.isBusy == true)
        #expect(publications == 1)
    }

    @Test func searchCoversProjectAgentTaskAndSessionLabels() {
        let row = HolyHostsRow(session(
            "holy-ledger-codex-1a2b3c4d", title: "Ledger Service", runtime: "codex",
            objective: "Reconcile the journal", task: "mn-bad108 restore sheet"
        ))
        for needle in ["ledger service", "codex", "mn-bad108", "reconcile", "1a2b3c4d", "projects/holy-ledger", "this mac"] {
            #expect(row.matches(needle), "\(needle) must find the row")
        }
        #expect(!row.matches("claude"))
        #expect(row.matches(""))
    }

    @Test func theStatusLineSaysWhatIsKnownAndHowFreshItIs() {
        let noon = Date(timeIntervalSince1970: 43_200)
        let time = noon.formatted(date: .omitted, time: .standard)
        var progress = HolyHostsDiscoveryProgress(socketCount: 2)

        #expect(HolyHostsActivity(isBusy: true).statusLine(sessionCount: 0)
            == .init(text: "Looking for sessions…", tone: .normal, isBusy: true))
        #expect(HolyHostsActivity(isBusy: true, progress: progress).statusLine(sessionCount: 0).text
            == "Looking for sessions…")

        progress.inspectedSocketCount = 1
        progress.checkedSocketCount = 1
        progress.observedSocketNames = ["default"]
        progress.detailCount = 40
        #expect(HolyHostsActivity(isBusy: true, progress: progress, lastCompletedAt: noon).statusLine(sessionCount: 93).text
            == "93 sessions · checking sources, 1 of 2")

        progress.inspectedSocketCount = 2
        progress.checkedSocketCount = 2
        progress.detailCount = 93
        progress.inspectedDetailCount = 37
        #expect(HolyHostsActivity(isBusy: true, progress: progress, lastCompletedAt: noon).statusLine(sessionCount: 93)
            == .init(text: "93 sessions · reading details, 37 of 93", tone: .normal, isBusy: true))

        progress.inspectedDetailCount = 93
        #expect(HolyHostsActivity(progress: progress, lastCompletedAt: noon).statusLine(sessionCount: 93)
            == .init(text: "93 sessions · updated \(time)", tone: .normal, isBusy: false))

        progress.scopeIssues["default"] = "no server running"
        #expect(HolyHostsActivity(progress: progress, lastCompletedAt: noon).statusLine(sessionCount: 1)
            == .init(text: "1 session · partial results, retry unavailable sources", tone: .warning, isBusy: false))

        let failed = HolyHostsActivity(progress: progress, error: "timed out", lastCompletedAt: noon)
        #expect(failed.statusLine(sessionCount: 93)
            == .init(text: "Refresh failed · showing 93 retained sessions · retry · last updated \(time)", tone: .danger, isBusy: false))
        let details = Dictionary(uniqueKeysWithValues: failed.technicalDetails().map { ($0.label, $0.value) })
        #expect(details["Last error"] == "timed out")
        #expect(details["Unavailable"] == "default: no server running")
        #expect(details["Sources"] == "2 of 2 checked; 2 answered")
    }

    // MARK: Refresh through the store

    private typealias Reply = HolyRemoteTmuxDiscoveryService.HostsTestReply

    private nonisolated static func line(_ name: String, runtime: String = "", title: String = "", cwd: String = "/fixture") -> String {
        [name, "0", "1", title, runtime, "", cwd, "", "", ""].joined(separator: "\u{1F}")
    }

    /// A fixture tmux: what each socket's census and each session's inspection
    /// answer, changeable between refreshes.
    private actor FixtureTmux {
        var census: [String: Reply]
        var details: [String: String]
        private(set) var refreshes = 0
        let detailDelay: Duration

        init(census: [String: Reply], details: [String: String], detailDelay: Duration = .zero) {
            self.census = census
            self.details = details
            self.detailDelay = detailDelay
        }

        func set(census: [String: Reply], details: [String: String]) {
            self.census = census
            self.details = details
        }

        func discover(
            host: HolyRemoteHostRecord,
            interval: Duration,
            progress: @escaping HolyRemoteTmuxDiscoveryService.HostsProgress
        ) async throws -> [HolyDiscoveredTmuxSession] {
            refreshes += 1
            let details = details, delay = detailDelay
            return try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
                host: host, inventory: census, detailPublicationInterval: interval, onProgress: progress
            ) { _, name in
                if delay > .zero { try? await Task.sleep(for: delay) }
                return details[name].map { Reply.output($0) }
            }
        }
    }

    private func refresh(_ store: HolyWorkspaceStore) async {
        store.refreshLocalTmuxSessions()
        _ = await holyHostsWait { !store.localTmuxDiscoveryBusy }
    }

    @Test func anUnchangedFleetRefreshesWithoutRepaintingRowsOrTheWorkspace() async throws {
        let names = (0..<60).map { "holy-worker-\($0)" }
        let tmux = FixtureTmux(
            census: ["default": .output(""), "holy": .output(names.map { Self.line($0) }.joined(separator: "\n"))],
            details: Dictionary(uniqueKeysWithValues: names.enumerated().map { index, name in
                (name, Self.line(name, runtime: index.isMultiple(of: 2) ? "claude" : "codex", title: "Project \(index)"))
            })
        )
        // No cadence between repaints: every inspection may publish, which is
        // the worst case for the list.
        let fixture = try HolyHostsStoreFixture(localDiscovery: { host, progress in
            try await tmux.discover(host: host, interval: .zero, progress: progress)
        })
        defer { fixture.close() }
        let store = fixture.store
        // With Hosts on screen, so each result also recomputes what rows offer.
        store.remoteHostsPresented = true
        var workspaceChanges = 0
        let workspace = store.objectWillChange.sink { workspaceChanges += 1 }
        defer { workspace.cancel() }
        var downgraded: [String] = []
        var known: [String: HolySessionRuntime] = [:]
        let rowsObservation = store.hosts.$rows.sink { rows in
            for row in rows[.local] ?? [] {
                if let runtime = row.runtime {
                    known[row.id] = runtime
                } else if known[row.id] != nil {
                    downgraded.append(row.id)
                }
            }
        }
        defer { rowsObservation.cancel() }

        await refresh(store)
        let first = store.hosts.rows(for: .local)
        #expect(first.count == 60)
        #expect(first.allSatisfy { $0.runtime != nil })
        let published = store.hosts.rowPublicationCount
        store.hosts.selection = [first[7].id, first[41].id]

        await refresh(store)
        await refresh(store)

        #expect(await tmux.refreshes == 3)
        #expect(store.hosts.rowPublicationCount == published, "Two unchanged refreshes repaint no row")
        #expect(store.hosts.rows(for: .local) == first, "Same rows, same order, same values")
        #expect(downgraded.isEmpty, "A census never takes back a known runtime")
        #expect(store.hosts.selection == [first[7].id, first[41].id])
        #expect(workspaceChanges == 0, "A discovery refresh never invalidates the workspace store")
        #expect(store.hosts.activity(for: .local).lastCompletedAt != nil)
        #expect(store.hosts.activity(for: .local).progress?.inspectedDetailCount == 60)
        #expect(store.localTmuxDiscoveryError == nil)
    }

    @Test func realChangesArriveAbsenceIsAuthoritativeAndAFailedServerStaysLabeled() async throws {
        let tmux = FixtureTmux(
            census: [
                "default": .output([Self.line("adopted-one"), Self.line("adopted-two")].joined(separator: "\n")),
                "holy": .output(["holy-a", "holy-b", "holy-c"].map { Self.line($0) }.joined(separator: "\n")),
            ],
            details: [
                "adopted-one": Self.line("adopted-one", runtime: "codex", title: "Research"),
                "adopted-two": Self.line("adopted-two", runtime: "shell", title: "Scratch"),
                "holy-a": Self.line("holy-a", runtime: "claude", title: "Alpha"),
                "holy-b": Self.line("holy-b", runtime: "claude", title: "Bravo"),
                "holy-c": Self.line("holy-c", runtime: "claude", title: "Charlie"),
            ]
        )
        let fixture = try HolyHostsStoreFixture(localDiscovery: { host, progress in
            try await tmux.discover(host: host, interval: .seconds(3_600), progress: progress)
        })
        defer { fixture.close() }
        let store = fixture.store
        await refresh(store)
        let before = store.hosts.rows(for: .local)
        #expect(before.count == 5)
        let order = before.map(\.session.sessionName)

        // The default server stops answering. On holy: a is renamed, b ended,
        // d is new.
        await tmux.set(
            census: [
                "default": .failure(1, "no server running on the fixture default socket"),
                "holy": .output(["holy-a", "holy-c", "holy-d"].map { Self.line($0) }.joined(separator: "\n")),
            ],
            details: [
                "holy-a": Self.line("holy-a", runtime: "claude", title: "Alpha Prime"),
                "holy-c": Self.line("holy-c", runtime: "claude", title: "Charlie"),
                "holy-d": Self.line("holy-d", runtime: "codex", title: "Delta"),
            ]
        )
        await refresh(store)

        let after = store.hosts.rows(for: .local)
        let names = after.map(\.session.sessionName)
        #expect(names == order.filter { $0 != "holy-b" } + ["holy-d"], "Rows hold their place; the new one joins at the end")
        #expect(after.first { $0.session.sessionName == "holy-a" }?.title == "Alpha Prime", "A new fact arrives")
        #expect(!names.contains("holy-b"), "A complete census is authority for absence")
        let retained = after.filter { $0.session.sessionName.hasPrefix("adopted") }
        #expect(retained.map(\.runtime) == before.filter { $0.session.sessionName.hasPrefix("adopted") }.map(\.runtime),
                "A server that did not answer keeps its rows and their details")
        #expect(after.first { $0.session.sessionName == "holy-d" }?.runtime == .codex, "The final update is delivered")

        let activity = store.hosts.activity(for: .local)
        #expect(!activity.isBusy)
        #expect(activity.progress?.scopeIssues["default"] == "no server running on the fixture default socket")
        let line = activity.statusLine(sessionCount: after.count)
        #expect(line.tone == .warning)
        #expect(line.text.hasPrefix("5 sessions · partial results"))
    }

    @Test func aRefreshLeavesNothingBehindWhenHostsClosesAndASecondRequestIsNotASecondRefresh() async throws {
        let names = (0..<12).map { "holy-worker-\($0)" }
        let tmux = FixtureTmux(
            census: ["default": .output(""), "holy": .output(names.map { Self.line($0) }.joined(separator: "\n"))],
            details: Dictionary(uniqueKeysWithValues: names.map { ($0, Self.line($0, runtime: "claude")) }),
            detailDelay: .milliseconds(15)
        )
        let fixture = try HolyHostsStoreFixture(localDiscovery: { host, progress in
            try await tmux.discover(host: host, interval: .zero, progress: progress)
        })
        defer { fixture.close() }
        let store = fixture.store
        let remote = fixture.remoteHost()
        store.setRemoteHostsForTesting([remote])

        store.presentRemoteHosts()
        #expect(store.localTmuxDiscoveryBusy)
        // Hosts closes and reopens while the refresh is still reading details.
        store.remoteHostsPresented = false
        store.refreshLocalTmuxSessions()
        store.remoteHostsPresented = true
        store.refreshLocalTmuxSessions()
        #expect(await holyHostsWait { !store.localTmuxDiscoveryBusy })

        #expect(await tmux.refreshes == 1, "A refresh in flight is the refresh; a second request starts no second one")
        #expect(store.hosts.rows(for: .local).count == 12)
        #expect(store.hosts.rows(for: .remote(remote.id)).isEmpty, "A local result never lands under another connection")
        // Background monitoring is the same refresh, still able to run.
        await refresh(store)
        #expect(await tmux.refreshes == 2)
    }

    /// A local row is known by its name, so a new session under an old name
    /// gets the old row id. It must not inherit what a restore said about the
    /// session that held the name before.
    @Test func aRowThatLeavesTheListTakesItsFailureWithIt() async throws {
        let listed: [String: Reply] = ["default": .output(""), "holy": .output(Self.line("holy-worker"))]
        let details = ["holy-worker": Self.line("holy-worker", runtime: "claude", title: "Ledger")]
        let tmux = FixtureTmux(census: listed, details: details)
        let fixture = try HolyHostsStoreFixture(localDiscovery: { host, progress in
            try await tmux.discover(host: host, interval: .zero, progress: progress)
        })
        defer { fixture.close() }
        let store = fixture.store
        store.presentRemoteHosts()
        await refresh(store)
        let row = try #require(store.hosts.rows(for: .local).first)

        // The session ended, and the restore says so on its row.
        fixture.server.script(row.id, .absent)
        let outcome = await store.restoreDiscoveredSession(row.session, on: nil)
        guard case .failed(.sessionEnded) = outcome, case .failed = store.hosts.status(for: row.id) else {
            Issue.record("An ended session is reported on its row, got \(outcome)")
            return
        }

        await tmux.set(census: ["default": .output(""), "holy": .output("")], details: [:])
        await refresh(store)
        #expect(store.hosts.rows(for: .local).isEmpty, "The next refresh no longer lists it")

        await tmux.set(census: listed, details: details)
        await refresh(store)
        let namesake = try #require(store.hosts.rows(for: .local).first)
        #expect(namesake.id == row.id)
        #expect(store.hosts.status(for: namesake.id) == .needsViewer, "A new session under the name is offered plainly")
        #expect(fixture.viewers.launches.isEmpty)
    }
}
