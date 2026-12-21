import AppKit
import Foundation
import Testing
@testable import Ghostty

/// Sweep Done Workers (mn-09a6c7). Facts are fixture `holy-roster/1`
/// documents; kills go to an injected killer. No tmux server, host, board
/// or estate is read, and no session is spawned beyond sleeping fixture
/// terminals on absent, unique tmux sockets.
@MainActor
@Suite(.serialized)
struct HolyWorkerSweepTests {
    // MARK: Pure policy and matching

    @Test func parseKeepsNullFactsUnknownAndRejectsOtherSchemas() throws {
        let data = report([row("w", facts: ["git_clean": NSNull(), "linked": true])])
        let parsed = try HolyWorkerSweep.parse(data)
        #expect(parsed.rows.first?.facts["git_clean"] == nil)
        #expect(parsed.rows.first?.facts["linked"] == true)
        #expect(throws: HolyWorkerSweep.ParseError.notRoster) {
            try HolyWorkerSweep.parse(Data(#"{"schema":"holy-roster/2","sessions":[]}"#.utf8))
        }
    }

    @Test func onlyRowsBothSidesCallSafeAreReadyAndEveryHeldRowSaysWhy() throws {
        let policy = try HolyWorkerReapPolicy.bundledPolicy()
        let target = HolyWorkerSweep.Target(route: "", socket: "holy")
        let entries = [
            entry("done", target: target),
            entry("lead", target: target, isLead: true),
            entry("pinned", target: target, isTodayPinned: true),
            entry("dirty", target: target),
            entry("active", target: target),
            entry("working", target: target),
            entry("rebound", target: target, bound: "$1"),
            entry("disagree", target: target),
            entry("unknown", target: target),
            entry("manual", target: target),
            entry("gone", target: target),
        ]
        let rows = [
            row("done"), row("lead"), row("pinned"),
            row("dirty", facts: ["git_clean": false], verdict: "keep_uncommitted_changes"),
            row("active", status: "in_progress", facts: ["tickets_done": false], verdict: "keep_ticket_active"),
            row("working", facts: ["not_working": false], verdict: "keep_working"),
            row("rebound", sessionID: "$9"),
            // The host says safe while its own facts say otherwise: fail closed.
            row("disagree", facts: ["drops_clear": false]),
            row("unknown", facts: ["evidence_complete": NSNull()], verdict: "keep_unknown"),
            row("manual", items: [], facts: ["linked": false], verdict: "keep_unlinked_manual_session"),
        ]
        let evaluation = HolyWorkerSweep.evaluate(
            entries: entries, reports: [target: .success(try HolyWorkerSweep.parse(report(rows)))], policy: policy)

        #expect(evaluation.ready.map(\.tmuxSessionName) == ["done"])
        #expect(evaluation.unlinkedCount == 1)
        let held = Dictionary(uniqueKeysWithValues: evaluation.held.map { ($0.tmuxSessionName, $0) })
        #expect(held["lead"]?.verdict == "keep_lead")
        #expect(held["pinned"]?.verdict == "keep_today_pinned")
        #expect(held["dirty"]?.verdict == "keep_uncommitted_changes")
        #expect(held["dirty"]?.reasons == ["The worktree has uncommitted changes."])
        #expect(held["active"]?.verdict == "keep_ticket_active")
        #expect(held["working"]?.verdict == "keep_working")
        #expect(held["rebound"]?.verdict == "keep_identity_changed")
        #expect(held["disagree"]?.verdict == "keep_unresolved_drops")
        #expect(held["disagree"]?.reasons.first == HolyWorkerSweep.disagreementReason)
        #expect(held["unknown"]?.reasons.contains { $0.hasPrefix("Unknown: ") } == true)
        #expect(held["manual"] == nil && held["gone"] == nil)
        #expect(Set(evaluation.held.map(\.tmuxSessionName)).count == evaluation.held.count)
    }

    @Test func anUnreachableHostListsNothingFromItAndSaysSo() throws {
        let policy = try HolyWorkerReapPolicy.bundledPolicy()
        let studio = HolyWorkerSweep.Target(route: "studio", socket: "holy")
        let local = HolyWorkerSweep.Target(route: "", socket: "holy")
        let evaluation = HolyWorkerSweep.evaluate(
            entries: [entry("a", target: studio, host: "Studio"), entry("b", target: studio, host: "Studio"), entry("c", target: local)],
            reports: [studio: .failure(CocoaError(.fileReadUnknown)), local: .success(try HolyWorkerSweep.parse(report([row("c")])))],
            policy: policy)
        #expect(evaluation.ready.map(\.tmuxSessionName) == ["c"])
        #expect(evaluation.hostIssues.count == 1)
        #expect(evaluation.hostIssues.first?.hostLabel == "Studio")
        #expect(evaluation.hostIssues.first?.sessionCount == 2)
    }

    @Test func confirmClosesOnlyRowsStillReadyOnTheSameTmuxSession() throws {
        let policy = try HolyWorkerReapPolicy.bundledPolicy()
        let target = HolyWorkerSweep.Target(route: "", socket: "holy")
        let entries = [entry("a", target: target), entry("b", target: target), entry("c", target: target)]
        let first = HolyWorkerSweep.evaluate(entries: entries, reports: [target: .success(try HolyWorkerSweep.parse(
            report([row("a"), row("b"), row("c")])))], policy: policy)
        #expect(first.ready.count == 3)
        let fresh = HolyWorkerSweep.evaluate(entries: entries, reports: [target: .success(try HolyWorkerSweep.parse(
            report([row("a"), row("b", facts: ["not_working": false], verdict: "keep_working"), row("c", sessionID: "$77")])))],
            policy: policy)
        let decision = HolyWorkerSweep.confirm(selected: first.ready, fresh: fresh)
        #expect(decision.close.map(\.tmuxSessionName) == ["a"])
        #expect(decision.spared.map(\.tmuxSessionName) == ["b", "c"])
        #expect(decision.spared.first?.verdict == "keep_working")
    }

    // MARK: Store and sheet model

    @Test func sweepKillsOnlyReverifiedRowsAndNeverMovesSelectionOrFocus() async throws {
        let fixture = try SweepFixture()
        defer { fixture.close() }
        let done = try fixture.add("Done worker", note: "Claim and build mn-aaaaaa")
        let lead = try fixture.add("Lead", note: "Lead: wave three", lead: true)
        let dirty = try fixture.add("Dirty worker", note: "Claim and build mn-bbbbbb")
        let active = try fixture.add("Active worker", note: "Claim and build mn-cccccc")
        let reader = try fixture.add("Reader", tmux: false)
        #expect(fixture.store.selectedSessionID == reader.id)
        let responder = await settledResponder(of: fixture.window)

        fixture.facts[fixture.socket(done)] = [row("adopted-fixture")]
        fixture.facts[fixture.socket(lead)] = [row("adopted-fixture")]
        fixture.facts[fixture.socket(dirty)] = [row("adopted-fixture", facts: ["git_clean": false], verdict: "keep_uncommitted_changes")]
        fixture.facts[fixture.socket(active)] = [row("adopted-fixture", status: "in_progress", facts: ["tickets_done": false], verdict: "keep_ticket_active")]

        let model = HolyWorkerSweepModel(store: fixture.store, fetch: fixture.fetch)
        await model.load()
        #expect(model.phase == .ready)
        #expect(model.evaluation.ready.map(\.id) == [done.id])
        #expect(Set(model.evaluation.held.map(\.id)) == [lead.id, dirty.id, active.id])
        #expect(model.selection == [done.id], "Ready rows are preselected for one-click confirmation")

        model.deselectAll()
        #expect(model.selection.isEmpty)

        // Held rows cannot be selected, even by id.
        model.toggle(lead.id)
        model.toggle(dirty.id)
        #expect(model.selection.isEmpty)
        model.selectAllReady()
        #expect(model.selection == [done.id])

        let readsBefore = fixture.fetchCount
        await model.closeSelected()
        #expect(fixture.fetchCount > readsBefore, "Closing re-reads facts first")
        #expect(model.phase == .closing)
        #expect(model.closing.map(\.id) == [done.id])
        await waitForKills(fixture.store)

        #expect(fixture.killed == [fixture.socket(done)])
        let remaining = Set(fixture.store.sessions.map(\.id))
        #expect(!remaining.contains(done.id))
        #expect(remaining.isSuperset(of: [lead.id, dirty.id, active.id, reader.id]))
        #expect(fixture.store.archivedSessions.contains { $0.sourceSessionID == done.id })
        #expect(fixture.store.selectedSessionID == reader.id)
        #expect(fixture.window.firstResponder === responder)
    }

    @Test func aRowThatStartsWorkingBeforeConfirmIsSparedAndNothingIsKilled() async throws {
        let fixture = try SweepFixture()
        defer { fixture.close() }
        let worker = try fixture.add("Worker", note: "Claim and build mn-aaaaaa")
        fixture.facts[fixture.socket(worker)] = [row("adopted-fixture")]
        let model = HolyWorkerSweepModel(store: fixture.store, fetch: fixture.fetch)
        await model.load()
        model.selectAllReady()
        #expect(model.selection == [worker.id])

        fixture.facts[fixture.socket(worker)] = [row("adopted-fixture", facts: ["not_working": false], verdict: "keep_working")]
        await model.closeSelected()
        #expect(model.closing.isEmpty)
        #expect(model.spared.map(\.id) == [worker.id])
        #expect(model.spared.first?.verdict == "keep_working")
        await waitForKills(fixture.store)
        #expect(fixture.killed.isEmpty)
        #expect(fixture.store.sessions.contains { $0.id == worker.id })
    }

    @Test func aFailedFactReadClosesNothing() async throws {
        let fixture = try SweepFixture()
        defer { fixture.close() }
        let worker = try fixture.add("Worker", note: "Claim and build mn-aaaaaa")
        fixture.facts[fixture.socket(worker)] = [row("adopted-fixture")]
        let model = HolyWorkerSweepModel(store: fixture.store, fetch: fixture.fetch)
        await model.load()
        model.selectAllReady()
        fixture.failing = true
        await model.closeSelected()
        #expect(model.closing.isEmpty)
        #expect(model.spared.map(\.id) == [worker.id])
        #expect(fixture.killed.isEmpty)
    }

    @Test func successfulClosePrunesAssignedWorktreeButPrimaryAndSharedCheckoutsStay() async throws {
        let fixture = try SweepFixture()
        defer { fixture.close() }
        let calls = SweepWorktreeCalls()
        fixture.store.workerWorktrees = .init { action, root, item, host, _ in
            await calls.record([action, root, item, host ?? "local"])
            return ["removed": "true"]
        }
        let path = "/fixture/board/.dev/worktrees/manna-mn-aaaaaa"
        let done = try fixture.add("Done", directory: path)
        fixture.facts[fixture.socket(done)] = [row("adopted-fixture")]
        fixture.store.workerSweepFetch = fixture.fetch
        let model = HolyWorkerSweepModel(store: fixture.store, fetch: fixture.fetch)
        await model.load()
        model.selectAllReady()
        await model.closeSelected()
        await waitForKills(fixture.store)
        #expect(await calls.values == [["prune", "/fixture/board", "mn-aaaaaa", "local"]])
        #expect(fixture.killed == [fixture.socket(done)])

        var primary = HolySessionLaunchSpec.interactiveShell(title: "Primary")
        primary.workingDirectory = "/fixture/board"
        try await fixture.store.pruneFinishedWorkerWorktree(primary, closedSessionID: UUID())
        let shared = try fixture.add("Still using checkout", directory: path)
        try await fixture.store.pruneFinishedWorkerWorktree(shared.record.launchSpec, closedSessionID: UUID())
        #expect(await calls.values.count == 1)
    }

    @Test func autoReapClosesOnlyIdleOffscreenMergedDoneWorkersAndSkipsWhenNoCandidatesExist() async throws {
        let fixture = try SweepFixture()
        defer { fixture.close() }
        let calls = SweepWorktreeCalls()
        fixture.store.workerWorktrees = .init { action, root, item, host, _ in
            await calls.record([action, root, item, host ?? "local"])
            return ["removed": "true"]
        }
        fixture.store.workerSweepFetch = fixture.fetch

        let lead = try fixture.add("Lead", note: "Lead: wave", lead: true)
        let doneOffscreen = try fixture.add(
            "Done offscreen",
            note: "mn-111111",
            directory: "/fixture/board/.dev/worktrees/manna-mn-111111"
        )
        let dirtyOffscreen = try fixture.add(
            "Dirty offscreen",
            note: "mn-222222",
            directory: "/fixture/board/.dev/worktrees/manna-mn-222222"
        )
        let doneSelected = try fixture.add(
            "Done selected",
            note: "mn-333333",
            directory: "/fixture/board/.dev/worktrees/manna-mn-333333"
        )
        // doneSelected is the most recently added session, so it is currently selected.
        #expect(fixture.store.selectedSessionID == doneSelected.id)

        fixture.facts[fixture.socket(lead)] = [row("adopted-fixture")]
        fixture.facts[fixture.socket(doneOffscreen)] = [row("adopted-fixture")]
        fixture.facts[fixture.socket(dirtyOffscreen)] = [
            row("adopted-fixture", facts: ["git_clean": false], verdict: "keep_uncommitted_changes")
        ]
        fixture.facts[fixture.socket(doneSelected)] = [row("adopted-fixture")]

        // Disabled by default under XCTest until explicitly enabled.
        #expect(!fixture.store.autoReapDoneWorkers)
        #expect(await fixture.store.runAutoReapPass().isEmpty)
        #expect(fixture.fetchCount == 0)

        fixture.store.autoReapDoneWorkers = true
        let reaped = await fixture.store.runAutoReapPass()
        #expect(reaped == [doneOffscreen.id])
        await waitForKills(fixture.store)

        let remaining = Set(fixture.store.sessions.map(\.id))
        #expect(!remaining.contains(doneOffscreen.id))
        #expect(remaining.isSuperset(of: [lead.id, dirtyOffscreen.id, doneSelected.id]))
        #expect(fixture.store.archivedSessions.contains { $0.sourceSessionID == doneOffscreen.id })
        #expect(await calls.values == [["prune", "/fixture/board", "mn-111111", "local"]])

        // When only a Lead remains (and we close the non-Lead workers), runAutoReapPass short-circuits with 0 fetches.
        let fetchesBeforeQuiet = fixture.fetchCount
        fixture.store.close(dirtyOffscreen)
        fixture.store.close(doneSelected)
        #expect(await fixture.store.runAutoReapPass().isEmpty)
        #expect(fixture.fetchCount == fetchesBeforeQuiet, "Zero host probes when no candidate Manna workers exist")
    }

    // MARK: Helpers

    private func entry(_ name: String, target: HolyWorkerSweep.Target, host: String = "This Mac", bound: String? = nil,
                       isLead: Bool = false, isTodayPinned: Bool = false) -> HolyWorkerSweep.RosterEntry {
        .init(sessionID: UUID(), title: name, runtime: "codex", hostLabel: host, target: target, tmuxSessionName: name,
              boundTmuxSessionID: bound, isLead: isLead, isTodayPinned: isTodayPinned)
    }

    private func settledResponder(of window: NSWindow) async -> NSResponder? {
        for _ in 0..<20 { await Task.yield() }
        return window.firstResponder
    }

    private func waitForKills(_ store: HolyWorkspaceStore) async {
        let deadline = Date().addingTimeInterval(5)
        while !store.pendingRosterKills.isEmpty, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.pendingRosterKills.isEmpty)
    }
}

/// One `holy-roster/1` session row; every fact defaults to true.
private func row(_ name: String, sessionID: String = "$3", items: [[String: String]]? = nil, status: String = "done",
                 facts: [String: Any] = [:], verdict: String = "safe_to_close_done_worker") -> [String: Any] {
    var all: [String: Any] = ["not_lead": true, "not_today_pinned": true, "linked": true, "tickets_done": true,
                              "not_working": true, "not_needs_user": true, "git_clean": true, "commits_merged": true,
                              "drops_clear": true, "evidence_complete": true]
    all.merge(facts) { _, new in new }
    return ["tmux_session_name": name, "tmux_session_id": sessionID, "runtime": "codex", "title": name,
            "manna_item": items ?? [["id": "mn-aaaaaa", "board": "/fixture/board", "status": status]],
            "facts": all, "reap_verdict": verdict]
}

private func report(_ rows: [[String: Any]], errors: [String] = []) -> Data {
    // swiftlint:disable:next force_try
    try! JSONSerialization.data(withJSONObject: ["schema": "holy-roster/1", "sessions": rows, "errors": errors])
}

/// Surface.deinit queues ghostty_surface_free on the main actor; one core
/// outlives every fixture, as in the roster kill suite.
@MainActor
private final class SweepTestHost {
    static let shared = Result { try SweepTestHost() }
    let config: TemporaryConfig
    let ghostty: Ghostty.App

    private init() throws {
        config = try TemporaryConfig("command = /bin/sleep 60\nshell-integration = none\nwindow-vsync = false\n")
        ghostty = Ghostty.App(configPath: config.temporaryFile.path)
        _ = try #require(ghostty.app)
    }
}

@MainActor
private final class SweepFixture {
    let config: TemporaryConfig
    let ghostty: Ghostty.App
    let store: HolyWorkspaceStore
    let defaultsSuiteName: String
    let defaults: UserDefaults
    let controller: HolyWorkspaceWindowController
    let archiveURL: URL
    var facts: [String: [[String: Any]]] = [:]
    var killed: [String] = []
    var fetchCount = 0
    var failing = false
    var window: NSWindow { controller.window! }

    init() throws {
        let host = try SweepTestHost.shared.get()
        config = host.config
        ghostty = host.ghostty
        let supervisor = HolySessionSupervisor(ghostty: ghostty, seedDefaultSession: false, saveWorkspace: { _, _, _, _ in })
        defaultsSuiteName = "holy-sweep-fixture-\(UUID().uuidString.lowercased())"
        defaults = UserDefaults(suiteName: defaultsSuiteName)!
        weak var weakSelf: SweepFixture?
        store = HolyWorkspaceStore(
            sessionSupervisor: supervisor,
            tmuxSessionKiller: { identity in
                await MainActor.run { weakSelf?.killed.append(identity.socketName ?? "") }
                return .success(.killed)
            },
            keepAwakeDefaults: defaults
        )
        archiveURL = config.temporaryFile.deletingLastPathComponent().appendingPathComponent("sweep-fixture-\(UUID()).sqlite3")
        controller = HolyWorkspaceWindowController(
            ghostty: ghostty, seedDefaultSession: false, workspaceStore: store, archiveDatabaseURL: archiveURL)
        weakSelf = self
        store.workerSweepFetch = { _ in throw CancellationError() }
    }

    var fetch: HolyWorkerSweep.Fetch {
        { [weak self] target in
            try await MainActor.run {
                guard let self else { throw CancellationError() }
                self.fetchCount += 1
                if self.failing { throw CocoaError(.fileReadUnknown) }
                return report(self.facts[target.socket] ?? [])
            }
        }
    }

    func socket(_ session: HolySession) -> String { session.record.launchSpec.tmux?.socketName ?? "" }

    func add(_ title: String, note: String? = nil, lead: Bool = false, tmux: Bool = true, directory: String? = nil) throws -> HolySession {
        var spec = HolySessionLaunchSpec.interactiveShell(title: title)
        spec.command = "/bin/sleep 60"
        spec.workingDirectory = directory
        if lead { spec.isLead = true }
        if tmux {
            spec.tmux = .init(socketName: "holy-sweep-test-\(UUID().uuidString.lowercased())",
                              sessionName: "adopted-fixture", createIfMissing: false)
        }
        let session = try #require(store.createSession(with: spec))
        // Facts come from the fixture report; the note only names the row for a reader.
        _ = note
        return session
    }

    func close() {
        store.autoReapDoneWorkers = false
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        store.detachAllSessions()
        window.close()
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: archiveURL.path + suffix)
        }
    }
}

private actor SweepWorktreeCalls {
    var values: [[String]] = []
    func record(_ value: [String]) { values.append(value) }
}
