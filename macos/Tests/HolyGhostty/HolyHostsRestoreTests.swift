import AppKit
import Combine
import Foundation
import Testing
@testable import Ghostty

/// The Hosts restore path through the production store, supervisor and
/// session code, with every outside dependency owned by the fixture.
///
/// App-hosted and isolated: a fixture viewer runs `/bin/sleep` or
/// `/usr/bin/false`, the tmux server's answers are scripted, and no test here
/// contacts a tmux server, an SSH host, a live board or a user database.
@MainActor
@Suite(.serialized)
struct HolyHostsRestoreTests {
    @Test(arguments: [0, 4])
    func bulkRemoteAttachCountsExistingViewersAndConfirmsColdOverflow(existingCount: Int) async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        let rows = (0..<12).map { fixture.remote("warm-cap-\($0)", on: host, identity: fixture.identity("$\($0 + 1)")) }
        for row in rows { fixture.server.script(row.id, .present(attachedClientCount: 1)) }
        fixture.server.scriptViewer(route: host.sshDestination, "attached")
        for row in rows.prefix(existingCount) {
            #expect((await store.restoreDiscoveredSession(row, on: host)).isSuccess)
        }
        store.hosts.setSessions(rows, for: .remote(host.id))
        store.hosts.selection = Set(rows.map(\.id))
        let report = await store.restoreDiscoveredSessions(rows, on: host)
        #expect(report.isFinished && report.failed.isEmpty)
        #expect(store.sessions.count == 12)
        #expect(fixture.viewers.launches.count == 9)
        #expect(store.sessions.filter(\.isRemoteViewerHibernated).count == 3)
        #expect(store.hosts.selection.isEmpty)
        #expect(rows.allSatisfy { store.hosts.status(for: $0.id) == .open })
        for session in store.sessions where session.isRemoteViewerHibernated {
            #expect(session.surfaceView.surface == nil && !session.paneAttachmentQueued)
        }
        // Repeating the bulk action must not wake the cold rows.
        let repeated = await store.restoreDiscoveredSessions(rows, on: host)
        #expect(repeated.failed.isEmpty)
        #expect(fixture.viewers.launches.count == 9)

        // Readoption goes through the same cap and preserves the roster UUID.
        let cold = try #require(store.sessions.first { $0.isRemoteViewerHibernated })
        let coldID = cold.id
        store.close(cold)
        let readopted = await store.restoreDiscoveredSessions(rows, on: host)
        #expect(readopted.failed.isEmpty)
        #expect(store.session(withID: coldID)?.isRemoteViewerHibernated == true)
        #expect(fixture.viewers.launches.count == 9)

        // A single explicit attachment is never held back by the bulk cap.
        let single = fixture.remote("single-live", on: host, identity: fixture.identity("$99"))
        fixture.server.script(single.id, .present(attachedClientCount: 1))
        #expect((await store.restoreDiscoveredSession(single, on: host)).isSuccess)
        #expect(fixture.session(named: single.sessionName)?.isRemoteViewerHibernated == false)
        #expect(fixture.viewers.launches.count == 10)
        for session in store.sessions { await fixture.viewers.panePool.launches.complete(session.viewerID) }
    }

    // MARK: Isolation

    @Test func theTestHostAndItsFixturesCannotReachLiveState() throws {
        // The debug test host is its own app: its defaults and database live
        // beside, never inside, the installed app's.
        #expect(ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil)
        #expect(Bundle.main.bundleIdentifier == "org.holyghostty.app.debug")
        #expect(HolyDatabasePaths.containerDirectory.path.contains("org.holyghostty.app.debug"))
        // Launch returned before restoring a roster, so no production store
        // exists to discover, converge or wake anything.
        #expect(HolyWorkspaceWindowController.all.isEmpty)

        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        // A fixture supervisor keeps no alert history, so it opens no database
        // at all: not the installed app's, and not the debug host's own.
        #expect(fixture.viewers.environment.alertHistory == nil)
        #expect(fixture.viewers.environment.requestsNotificationAuthorization == false)
        #expect(HolySessionEnvironment.production.alertHistory?.databaseURL == HolyDatabasePaths.databaseURL)
        // The store has none either. What it would save lands in the fixture
        // and goes no further.
        fixture.store.upsertRemoteHost(fixture.remoteHost())
        #expect(fixture.saves.recorded.contains("remote-hosts"))
        fixture.store.setRemoteHostsForTesting([])
        // A remote-shaped fixture names a destination Host Link refuses before
        // it builds a command.
        let destination = fixture.remoteHost().sshDestination
        #expect(!HolyHostLinkLaunch.isValidDestination(destination))
        #expect(throws: HolyHostLinkFailure.self) {
            _ = try HolyHostLinkLaunch.ssh(destination: destination)
        }
    }

    // MARK: Existing healthy session

    @Test func openBringsTheExistingHealthyTerminalForwardAndStartsNothing() async throws {
        let sockets = holyHostsTmuxSocketFiles()
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let row = fixture.local("holy-alpha-claude-1a2b3c4d")
        fixture.server.script(row.id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        let first = await store.restoreDiscoveredSession(row, on: nil)
        let session = try #require(fixture.session(named: row.sessionName))
        #expect(first == .restored(sessionID: session.id))
        let viewer = session.viewerID
        let other = try #require(store.createSession(with: {
            var spec = HolySessionLaunchSpec.interactiveShell(title: "Elsewhere")
            spec.workingDirectory = fixture.directory.path
            return spec
        }()))
        #expect(store.selectedSessionID == other.id)

        store.presentRemoteHosts()
        // The server now counts a client on the session, and Holy's viewer runs.
        let attached = fixture.local(row.sessionName, attached: 1)
        store.hosts.setSessions([attached], for: .local)
        store.refreshHostsRowStatuses()
        #expect(store.hosts.status(for: row.id) == .open)

        fixture.server.script(row.id, .present(attachedClientCount: 1))
        store.requestHostsRestore(attached, on: nil)
        #expect(await holyHostsWait { !store.remoteHostsPresented })

        #expect(store.selectedSessionID == session.id)
        #expect(store.sessions.count == 2, "Open must not add a roster record")
        #expect(fixture.session(named: row.sessionName)?.viewerID == viewer, "Open must not replace the viewer")
        #expect(fixture.viewers.launches(of: row.sessionName).count == 1, "Open must not start another terminal")
        #expect(store.hostsRestoresInFlightForTesting == 0)
        #expect(holyHostsTmuxSocketFiles() == sockets, "No tmux server was started")
    }

    // MARK: Existing session with an exited viewer

    @Test func restoreReconnectsAnExitedViewerThroughTheRealRepairPath() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let row = fixture.local("holy-beta-codex-5e6f7a8b", runtime: "codex")

        // First attempt: the terminal cannot attach and exits.
        fixture.viewers.behaviorBySessionName[row.sessionName] = .exits
        fixture.server.script(row.id, .present(attachedClientCount: 0))
        let failed = await store.restoreDiscoveredSession(row, on: nil)
        guard case .failed(.viewerExited) = failed else {
            Issue.record("An exited terminal must be reported as such, got \(failed)")
            return
        }
        let dead = try #require(fixture.session(named: row.sessionName))
        #expect(dead.viewerState == .exited)
        let deadViewer = dead.viewerID
        let recordID = dead.id
        store.setNote(dead, to: "keep me")

        // Selecting the row is all the old Attach did. It reconnects nothing.
        store.selectSession(recordID)
        #expect(fixture.session(named: row.sessionName)?.viewerState == .exited)

        // Restore: the viewer is replaced by the store's repair path and then
        // proven attached. Connecting is visible while it is pending.
        store.presentRemoteHosts()
        store.hosts.setSessions([row], for: .local)
        fixture.viewers.behaviorBySessionName[row.sessionName] = .stays
        let gate = fixture.server.hold(row.id)
        fixture.server.script(row.id, .present(attachedClientCount: 0), .present(attachedClientCount: 0),
                              .present(attachedClientCount: 1))
        let attempt = Task { await store.restoreDiscoveredSession(row, on: nil) }
        #expect(await holyHostsWait { store.hosts.status(for: row.id) == .connecting })
        #expect(fixture.session(named: row.sessionName)?.viewerID == deadViewer, "Nothing reconnects before the server answers")
        gate.open()
        let outcome = await attempt.value

        #expect(outcome == .restored(sessionID: recordID))
        let live = try #require(fixture.session(named: row.sessionName))
        #expect(live.id == recordID, "Reconnection keeps the roster identity")
        #expect(live.viewerID != deadViewer, "A real reconnection replaces the exited viewer")
        #expect(live.viewerState == .running)
        #expect(live.note == "keep me", "Reconnection keeps the note")
        #expect(fixture.viewers.launches(of: row.sessionName).count == 2)
        #expect(store.sessions.count == 1)
        #expect(store.hosts.status(for: row.id) == .open)
    }

    // MARK: Archived and newly discovered

    @Test func anArchivedSessionIsReadoptedWithItsIdentityAndSavedMetadata() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let row = fixture.local("holy-gamma-claude-9c0d1e2f")
        fixture.server.script(row.id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        _ = await store.restoreDiscoveredSession(row, on: nil)
        let original = try #require(fixture.session(named: row.sessionName))
        let recordID = original.id
        store.rename(original, to: "Gamma Ledger")
        store.setNote(original, to: "resume at step four")
        store.setFocus(original, true)
        store.close(original)
        #expect(store.sessions.isEmpty)
        #expect(store.archivedSessions.map(\.sourceSessionID) == [recordID])

        fixture.server.script(row.id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        let outcome = await store.restoreDiscoveredSession(row, on: nil)

        #expect(outcome == .restored(sessionID: recordID), "Re-adoption keeps the roster identity")
        let readopted = try #require(fixture.session(named: row.sessionName))
        #expect(readopted.record.launchSpec.title == "Gamma Ledger")
        #expect(readopted.note == "resume at step four")
        #expect(readopted.isFocused)
        #expect(readopted.record.launchSpec.tmux?.createIfMissing == false, "A restore attaches; it never creates")
        #expect(store.archivedSessions.isEmpty)
        #expect(store.sessions.count == 1)
        // Every write a session aimed at its tmux server stopped in the fixture.
        #expect(fixture.viewers.deliveries.recorded.contains("session-metadata"))
    }

    @Test func aNewlyDiscoveredSessionIsAttachedByItsExactIdentity() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let row = fixture.local("adopted-research", runtime: nil, objective: "survey")
        fixture.server.script(row.id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))

        let outcome = await store.restoreDiscoveredSession(row, on: nil)

        let session = try #require(fixture.session(named: row.sessionName))
        #expect(outcome == .restored(sessionID: session.id))
        let tmux = try #require(session.record.launchSpec.tmux)
        #expect(tmux.sessionName == "adopted-research")
        #expect(tmux.socketName == fixture.socket)
        #expect(tmux.createIfMissing == false)
        #expect(session.record.launchSpec.objective == "survey")
        #expect(session.viewerState == .running)
        #expect(store.sessions.count == 1)
    }

    // MARK: Identity

    @Test func aRemoteRowWhoseNameWasReusedIsRefusedBeforeAnythingStarts() async throws {
        let fixture = try HolyHostsStoreFixture(reconnectRemoteSession: { _ in
            Issue.record("A replaced identity must never reach reconnection")
            return false
        })
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        let row = fixture.remote("worker", on: host, identity: fixture.identity("$7"))
        store.hosts.setSessions([row], for: .remote(host.id))
        fixture.server.script(row.id, .replaced)

        let outcome = await store.restoreDiscoveredSession(row, on: host)

        #expect(outcome == .failed(.sessionReplaced(host: host.displayTitle)))
        #expect(store.sessions.isEmpty, "A replacement is never opened by name")
        #expect(fixture.viewers.launches.isEmpty)
        #expect(fixture.server.remoteReconnectRequests.isEmpty)
        guard case let .failed(reason) = store.hosts.status(for: row.id) else {
            Issue.record("The row must keep an actionable result")
            return
        }
        #expect(reason.contains("Another session now uses this name"))
    }

    @Test func aRosterRecordBoundToAnotherIncarnationIsNeverRetargeted() async throws {
        let fixture = try HolyHostsStoreFixture(reconnectRemoteSession: { _ in
            Issue.record("A different incarnation must never be reconnected")
            return false
        })
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        let app = try #require(fixture.host.ghostty.app)

        // The roster holds the old incarnation of a session named "worker".
        var spec = HolySessionLaunchSpec.interactiveShell(title: "Old worker")
        spec.transport = .init(kind: .ssh, hostLabel: host.displayTitle, sshDestination: host.sshDestination)
        spec.tmux = .init(socketName: fixture.socket, sessionName: "worker", createIfMissing: false,
                          observedIdentity: fixture.identity("$3", created: "1600000000"))
        let stale = HolySession(record: .init(launchSpec: spec), app: app, deferRemoteAttachment: true,
                                environment: fixture.viewers.environment)
        store.applySessionStoreStateForTesting(.init(
            sessions: [stale], savedTemplates: [], archivedSessions: [],
            selectedSessionID: nil, selectedArchivedSessionID: nil
        ))

        // Discovery now reports a new session under the same name.
        let row = fixture.remote("worker", on: host, identity: fixture.identity("$9", created: "1700000000"))
        fixture.server.script(row.id, .present(attachedClientCount: 0))
        let outcome = await store.restoreDiscoveredSession(row, on: host)

        #expect(outcome == .failed(.rosterConflict(title: stale.displayTitle)))
        #expect(store.sessions.count == 1)
        #expect(store.sessions.first?.record.launchSpec.tmux?.observedIdentity == fixture.identity("$3", created: "1600000000"))
        #expect(fixture.viewers.launches.isEmpty)
    }

    @Test func aSessionReplacedWhileItsViewerStartsIsNotLeftOpen() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let row = fixture.local("holy-delta-claude-3a4b5c6d", command: "claude")
        store.hosts.setSessions([row], for: .local)
        // Present at the check, replaced by the time the viewer could attach.
        fixture.server.script(row.id, .present(attachedClientCount: 0), .replaced)

        let outcome = await store.restoreDiscoveredSession(row, on: nil)

        #expect(outcome == .failed(.sessionReplaced(host: "This Mac")))
        #expect(store.sessions.isEmpty, "The terminal this restore opened does not stay on another session")
        #expect(store.archivedSessions.count == 1)
        #expect(store.selectedSessionID == nil)
        guard case .failed = store.hosts.status(for: row.id) else {
            Issue.record("The row must keep its result")
            return
        }
    }

    @Test func localRegistersThatDisagreeProveAReplacement() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let row = fixture.local("holy-eps-claude-7e8f9a0b", objective: "ship the ledger", command: "claude")
        let target = HolyHostsRestoreTarget(row, on: nil)

        let same = fixture.local(row.sessionName, objective: "ship the ledger", command: "claude", attached: 2)
        #expect(HolyHostsRestoreDependencies.observation(of: target, among: [same])
            == .present(attachedClientCount: 2))
        let other = fixture.local(row.sessionName, objective: "something else", command: "codex")
        #expect(HolyHostsRestoreDependencies.observation(of: target, among: [other]) == .replaced)
        // The same register read with its line break is not another session.
        let rawlyRead = fixture.local(row.sessionName, objective: "ship the\nledger ", command: "claude")
        #expect(HolyHostsRestoreDependencies.observation(of: target, among: [rawlyRead])
            == .present(attachedClientCount: 0))
        #expect(HolyHostsRestoreDependencies.observation(of: target, among: [fixture.local("unrelated")]) == .absent)
        #expect(HolyHostsRestoreDependencies.observation(of: target, among: []) == .absent)
    }

    /// The remote fence, on Host Link census data built here: no connection is
    /// opened, and the reading is the one production applies to a real census.
    @Test func aRemoteCensusIsHeldToTheRowsExactIncarnation() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let host = fixture.remoteHost()
        let identity = fixture.identity("$7")
        let target = HolyHostsRestoreTarget(fixture.remote("worker", on: host, identity: identity), on: host)
        let socket = fixture.socket

        func pane(_ sessionID: String, name: String = "worker", epoch: String? = nil, attached: String = "0") throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "socket_id": socket, "server_epoch": epoch ?? identity.serverEpoch, "session_id": sessionID,
                "session_created": identity.created, "pane_id": "%0", "window_id": "@0", "session_name": name,
                "session_windows": "1", "session_attached": attached, "socket_owner": "501",
                "socket_path": "/fixture/\(socket)",
            ])
        }
        func census(
            _ rows: [Data], epoch: String? = nil, status: String = "complete", reason: String? = nil
        ) throws -> HolyHostLinkEvidence {
            let coverage = HolyHostLinkSnapshot.Coverage(
                serverEpoch: status == "complete" ? epoch ?? identity.serverEpoch : nil, status: status, reason: reason
            )
            return try HolyHostLinkEvidence(route: host.sshDestination, observation: .init(
                state: .ready,
                snapshot: .init(
                    snapshotID: "1", identity: try .init(connectionID: "fixture", generation: "1"),
                    startedAtNanoseconds: "1", finishedAtNanoseconds: "2", rows: rows, coverage: [socket: coverage]
                ),
                observedAt: .now, isFresh: true
            ))
        }
        func reading(_ evidence: HolyHostLinkEvidence) -> HolyHostsTargetObservation {
            HolyHostsRestoreDependencies.observation(of: target, identity: identity, in: evidence)
        }

        #expect(reading(try census([pane("$7", attached: "2")])) == .present(attachedClientCount: 2))
        #expect(reading(try census([pane("$7", name: "renamed")])) == .present(attachedClientCount: 0),
                "A rename keeps the incarnation")
        #expect(reading(try census([])) == .absent)
        #expect(reading(try census([pane("$4", name: "unrelated")])) == .absent)
        #expect(reading(try census([pane("$9")])) == .replaced, "Its name on another session is a replacement")

        // The tmux server restarted: the row's session went with the old one.
        let restarted = String(repeating: "b", count: 64)
        #expect(reading(try census([], epoch: restarted)) == .absent)
        #expect(reading(try census([pane("$0", epoch: restarted)], epoch: restarted)) == .replaced)

        // A server that could not be read proves nothing either way.
        guard case let .unavailable(detail) = reading(try census([], status: "unavailable", reason: "tmux_exit_1")) else {
            Issue.record("An unread server is neither present nor absent")
            return
        }
        #expect(detail.contains("tmux_exit_1"))
    }

    @Test func theReasonAViewerExitedIsItsOwnLastLineNotTheTerminalsNotice() {
        let rule = String(repeating: "\u{2501}", count: 40)
        let quick = """
        can't find session: holy-ledger-claude-1a2b3c4d
        \(rule)

        Ghostty failed to launch the requested command:

        /usr/bin/login -flp fixture zsh -lc tmux attach

        Runtime: 87 ms

        Press any key to close the window.
        """
        #expect(HolySession.lastCommandLine(in: quick) == "can't find session: holy-ledger-claude-1a2b3c4d")
        let slow = "no server running on /private/tmp/tmux-501/holy\n\nProcess exited. Press any key to close the terminal."
        #expect(HolySession.lastCommandLine(in: slow) == "no server running on /private/tmp/tmux-501/holy")
        let silent = "Ghostty failed to launch the requested command:\n\n/usr/bin/false\n\nRuntime: 3 ms\n\nPress any key to close the window."
        #expect(HolySession.lastCommandLine(in: silent) == nil)
        #expect(HolySession.lastCommandLine(in: "") == nil)
        // What login says before the command runs is not the command's reason.
        let greeted = "Last login: Fri Nov  6 09:03:12 on ttys012\nYou have new mail.\n\(rule)\n\nGhostty failed to launch the requested command:"
        #expect(HolySession.lastCommandLine(in: greeted) == nil)
        #expect(HolySession.lastCommandLine(in: "You have mail.\n\nProcess exited. Press any key to close the terminal.") == nil)
        let greetedThenRefused = "Last login: Fri Nov  6 09:03:12 on ttys012\nYou have new mail.\nno sessions\n\(rule)"
        #expect(HolySession.lastCommandLine(in: greetedThenRefused) == "no sessions")
        #expect(HolyHostsRestoreFailure.viewerExited(nil).summary == "The terminal exited before it connected.")
        #expect(HolyHostsRestoreFailure.viewerExited("can't find session: x").summary
            == "The terminal exited before it connected: can't find session: x")
    }

    // MARK: Slow, failed or refused

    @Test func aSlowAttachmentShowsConnectingAndNeverSucceedsEarly() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let row = fixture.local("holy-zeta-claude-1c2d3e4f")
        store.presentRemoteHosts()
        store.hosts.setSessions([row], for: .local)
        // The terminal runs, but the server counts no client for three looks.
        fixture.server.script(row.id, .present(attachedClientCount: 0), .present(attachedClientCount: 0),
                              .present(attachedClientCount: 0), .present(attachedClientCount: 0),
                              .present(attachedClientCount: 1))
        // The check before the restore passes; the looks at the running viewer wait.
        let gate = fixture.server.hold(row.id, fromAnswer: 1)
        let observation = store.hosts.$statuses.sink { statuses in
            // Open may only ever follow the server's own count.
            if statuses[row.id] == .open { #expect(fixture.server.observeCount(row.id) == 5) }
        }
        defer { observation.cancel() }

        store.requestHostsRestore(row, on: nil)
        #expect(await holyHostsWait { store.hosts.status(for: row.id) == .connecting }, "Pending feedback is immediate")
        #expect(await holyHostsWait { fixture.session(named: row.sessionName)?.viewerState == .running })
        #expect(store.hosts.status(for: row.id) == .connecting, "A running process alone is not a connection")
        #expect(store.remoteHostsPresented, "Hosts stays open until the connection is proven")
        #expect(store.selectedSessionID == nil, "Nothing comes forward before the connection is proven")
        gate.open()
        #expect(await holyHostsWait { !store.remoteHostsPresented })

        #expect(fixture.server.observeCount(row.id) == 5)
        #expect(store.selectedSessionID == fixture.session(named: row.sessionName)?.id)
        #expect(await holyHostsWait { store.hostsRestoresInFlightForTesting == 0 })
    }

    @Test func anAttachmentThatNeverConnectsEndsInsideItsBudget() async throws {
        let fixture = try HolyHostsStoreFixture(budget: .seconds(1), pollInterval: .milliseconds(20))
        defer { fixture.close() }
        let store = fixture.store
        let row = fixture.local("holy-eta-claude-5a6b7c8d")
        store.presentRemoteHosts()
        store.hosts.setSessions([row], for: .local)
        fixture.server.script(row.id, .present(attachedClientCount: 0))
        let clock = ContinuousClock()
        let started = clock.now

        let outcome = await store.restoreDiscoveredSession(row, on: nil)

        #expect(outcome == .failed(.timedOut(seconds: 1)))
        #expect(clock.now - started < .seconds(5), "The wait is bounded")
        #expect(store.remoteHostsPresented, "A failure leaves Hosts open")
        #expect(store.hostsRestoresInFlightForTesting == 0)
        guard case let .failed(reason) = store.hosts.status(for: row.id) else {
            Issue.record("The row must show the failure")
            return
        }
        #expect(reason.contains("could not confirm it connected"))

        // A client turning up on the session afterwards is not a retry. The
        // reason stays on the row until the row is tried again.
        store.hosts.setSessions([fixture.local(row.sessionName, attached: 1)], for: .local)
        store.refreshHostsRowStatuses()
        #expect(store.hosts.status(for: row.id) == .failed(reason))

        fixture.server.script(row.id, .present(attachedClientCount: 1))
        let retried = await store.restoreDiscoveredSession(row, on: nil)
        #expect(retried == .opened(sessionID: try #require(fixture.session(named: row.sessionName)).id))
        #expect(store.hosts.status(for: row.id) == .open)
    }

    @Test func aRefusedAttachmentStartsNothingAndCanBeRetried() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let row = fixture.local("holy-theta-claude-9e0f1a2b")
        store.presentRemoteHosts()
        store.hosts.setSessions([row], for: .local)
        fixture.server.script(row.id, .unavailable("no server running on the fixture socket"))

        let refused = await store.restoreDiscoveredSession(row, on: nil)

        #expect(refused == .failed(.hostUnavailable(host: "This Mac", detail: "no server running on the fixture socket")))
        #expect(store.sessions.isEmpty)
        #expect(fixture.viewers.launches.isEmpty)
        #expect(store.hosts.status(for: row.id) == .failed(
            "Could not verify this session on This Mac, so nothing was started. no server running on the fixture socket"
        ))
        #expect(HolyHostsRowStatus.failed("").actionTitle == "Retry")

        // The server answers again: the same row restores.
        fixture.server.script(row.id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        let retried = await store.restoreDiscoveredSession(row, on: nil)
        #expect(retried.isSuccess)
        #expect(store.hosts.status(for: row.id) == .open)
    }

    @Test func aSessionThatEndedIsReportedAndNothingIsCreated() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let row = fixture.local("holy-iota-claude-3c4d5e6f")
        fixture.server.script(row.id, .absent)

        let outcome = await fixture.store.restoreDiscoveredSession(row, on: nil)

        #expect(outcome == .failed(.sessionEnded(host: "This Mac")))
        #expect(fixture.store.sessions.isEmpty)
        #expect(fixture.viewers.launches.isEmpty)
    }

    // MARK: Repeated clicks and bulk

    @Test func repeatedRequestsForOneSessionShareOneAttempt() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let row = fixture.local("holy-kappa-claude-7a8b9c0d")
        let before = store.hostsRestoreAttemptsForTesting
        let gate = fixture.server.hold(row.id)
        fixture.server.script(row.id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))

        let first = Task { await store.restoreDiscoveredSession(row, on: nil) }
        let second = Task { await store.restoreDiscoveredSession(row, on: nil) }
        store.requestHostsRestore(row, on: nil)
        store.requestHostsRestore(row, on: nil)
        #expect(await holyHostsWait { store.hostsRestoresInFlightForTesting == 1 })
        #expect(store.hostsRestoresInFlightForTesting == 1, "At most one request in flight per identity")
        gate.open()
        let outcomes = [await first.value, await second.value]

        #expect(outcomes[0] == outcomes[1])
        #expect(outcomes[0].isSuccess)
        #expect(store.hostsRestoreAttemptsForTesting - before == 1)
        #expect(store.sessions.count == 1)
        #expect(fixture.viewers.launches(of: row.sessionName).count == 1)
        #expect(await holyHostsWait { store.hostsRestoresInFlightForTesting == 0 })
    }

    @Test func aBulkRestoreReportsEverySessionAndKeepsFailuresSelected() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let rows = [
            fixture.local("holy-bulk-one-11111111"),
            fixture.local("holy-bulk-two-22222222"),
            fixture.local("holy-bulk-three-33333333"),
            fixture.local("holy-bulk-four-44444444"),
        ]
        store.presentRemoteHosts()
        store.hosts.setSessions(rows, for: .local)
        store.hosts.selection = Set(rows.map(\.id))
        fixture.server.script(rows[0].id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        fixture.server.script(rows[1].id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        // Three exits before it attaches; four is gone from its server.
        fixture.viewers.behaviorBySessionName[rows[2].sessionName] = .exits
        fixture.server.script(rows[2].id, .present(attachedClientCount: 0))
        fixture.server.script(rows[3].id, .absent)
        var reports: [HolyHostsBulkRestore] = []
        let observation = store.hosts.$bulkRestore.sink { if let report = $0 { reports.append(report) } }
        defer { observation.cancel() }

        // Once in a list, twice by mistake: the repeat is one request.
        let report = await store.restoreDiscoveredSessions(rows + [rows[0]], on: nil)

        #expect(report.requestedCount == 4)
        #expect(report.entries.allSatisfy { $0.outcome != nil }, "One outcome per selected session")
        #expect(report.succeededCount == 2)
        #expect(report.failed.map(\.id).sorted() == [rows[2].id, rows[3].id].sorted())
        #expect(!report.isCompleteSuccess, "A partial failure is not overall success")
        #expect(report.summary == "2 of 4 attached · 2 failed and stayed selected")
        #expect(store.hosts.selection == [rows[2].id, rows[3].id], "Failures stay selected for a deliberate retry")
        #expect(store.remoteHostsPresented, "A bulk restore keeps Hosts open")
        #expect(store.selectedSessionID == nil, "A bulk restore brings no terminal forward")
        #expect(store.hosts.status(for: rows[0].id) == .open)
        #expect(store.hosts.status(for: rows[1].id) == .open)
        for failed in [rows[2], rows[3]] {
            guard case .failed = store.hosts.status(for: failed.id) else {
                Issue.record("\(failed.sessionName) must stay discoverable as failed")
                continue
            }
        }
        #expect(reports.first?.finishedCount == 0, "Progress is reported from the first moment")
        #expect(reports.last == report)
        #expect(store.hosts.bulkRestore == report)
        #expect(store.hostsRestoresInFlightForTesting == 0)
    }

    @Test func reconnectCannotRecreateAWorkerOrReplayItsInitialInput() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let supervisor = HolySessionSupervisor(ghostty: fixture.host.ghostty, seedDefaultSession: false,
            saveWorkspace: { _, _, _, _ in }, sessionEnvironment: fixture.viewers.environment)
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Previously created worker")
        spec.tmux = .init(socketName: fixture.socket, sessionName: "closed-elsewhere", createIfMissing: true)
        spec.initialInput = "Claim and build mn-fixture\n"
        let original = HolySession(record: .init(launchSpec: spec),
            app: try #require(fixture.host.ghostty.app), environment: fixture.viewers.environment)
        #expect(fixture.viewers.launches.last?.mayCreateSession == true, "A fresh launch can still create")
        let state = HolySessionStoreState(sessions: [original], savedTemplates: [], archivedSessions: [],
            selectedSessionID: original.id, selectedArchivedSessionID: nil)
        let result = try #require(supervisor.reattach(original, in: state))
        #expect(result.state.sessions.first?.id == original.id)
        #expect(fixture.viewers.launches.last?.mayCreateSession == false, "Every reconnect is attach-only")
        #expect(fixture.viewers.launches.last?.initialInput == nil, "Reconnecting must not submit the assignment again")
    }

    @Test func localAttachAllStartsEveryViewerAndSavesOnceBeforeConfirmation() async throws {
        let fixture = try HolyHostsStoreFixture(budget: .seconds(30))
        defer { fixture.close() }
        let store = fixture.store
        let rows = (0..<24).map { fixture.local("local-batch-\($0)") }
        let returning = rows.map { row -> HolyArchivedSession in
            var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: row.sessionName)
            spec.note = "Keep my note"
            spec.initialInput = "Old launch input must not be replayed\n"
            spec.tmux = .init(socketName: fixture.socket, sessionName: row.sessionName, createIfMissing: true)
            let record = HolySessionRecord(launchSpec: spec)
            return .init(sourceSessionID: record.id, record: record, phase: .completed, preview: "", signals: [],
                commandTelemetry: .empty, budgetTelemetry: .empty, runtimeTelemetry: .empty, gitSnapshot: nil,
                lastKnownWorkingDirectory: nil, lastActivityAt: .distantPast)
        }
        store.applySessionStoreStateForTesting(.init(sessions: [], savedTemplates: [], archivedSessions: returning,
            selectedSessionID: nil, selectedArchivedSessionID: nil))
        store.hosts.setSessions(rows, for: .local)
        for row in rows { fixture.server.script(row.id, .present(attachedClientCount: 0), .present(attachedClientCount: 1)) }
        let gates = rows.map { fixture.server.hold($0.id, fromAnswer: 1) }
        defer { gates.forEach { $0.open() } }
        let before = fixture.savedSnapshots
        let began = ContinuousClock.now
        let task = Task { await store.restoreDiscoveredSessions(rows + [rows[0]], on: nil) }
        #expect(await holyHostsWait { fixture.viewers.launches.count == rows.count },
            "An unconfirmed first wave must not delay the remaining local attachments")
        print("LOCAL ATTACH before confirmation: \(fixture.viewers.launches.count) viewers in \(began.duration(to: .now))")
        #expect(fixture.savedSnapshots - before == 1, "One roster write, including archived history")
        #expect(fixture.server.batchReadCount == 1)
        #expect(Set(store.sessions.map(\.id)) == Set(returning.map(\.sourceSessionID)))
        #expect(store.sessions.allSatisfy { $0.record.launchSpec.note == "Keep my note" })
        #expect(fixture.viewers.launches.allSatisfy { $0.mayCreateSession == false && $0.initialInput == nil })
        #expect(store.hosts.bulkRestore?.finishedCount == 0, "Starting a viewer is not attachment proof")
        #expect(!store.restorePresented, "Attach must not invoke crash restoration")
        gates.forEach { $0.open() }
        let report = await task.value
        #expect(report.isCompleteSuccess)
        #expect(report.requestedCount == rows.count)
        #expect(fixture.viewers.launches.count == rows.count)
    }

    @Test func localCensusReadsEachSocketOnceAndKeepsTheirFailuresSeparate() async throws {
        let hostID = UUID()
        func row(_ name: String, socket: String?) -> HolyDiscoveredTmuxSession {
            .init(hostID: hostID, hostLabel: "This Mac", hostDestination: "localhost",
                tmuxSocketName: socket, sessionName: name, title: nil, runtimeRawValue: nil, objective: nil,
                workingDirectory: nil, bootstrapCommand: nil, taskTitle: nil, taskSource: nil, gitSummary: nil,
                attachedClientCount: socket == nil ? 1 : 2, windowCount: 1, discoveredAt: .now)
        }
        // Names overlap on purpose. A row on one server must never be
        // satisfied by the same name on another server.
        let rows = [row("same-name", socket: nil), row("second", socket: nil),
                    row("same-name", socket: "holy"), row("second", socket: "holy")]
        let targets = rows.map { HolyHostsRestoreTarget($0, on: nil) }
        let reads = HolyHostsDeliveryLog()
        let result = await HolyHostsRestoreDependencies.observeLocalTargets(targets) { target in
            reads.record(target.socketName ?? "default")
            return rows
        }
        #expect(reads.recorded.sorted() == ["default", "holy"])
        for row in rows { #expect(result[row.id] == .present(attachedClientCount: row.attachedClientCount)) }

        let partial = await HolyHostsRestoreDependencies.observeLocalTargets(targets) { target in
            if target.socketName == nil { throw NSError(domain: "fixture-unavailable", code: 1) }
            return rows
        }
        for row in rows where row.tmuxSocketName == "holy" { #expect(partial[row.id] == .present(attachedClientCount: 2)) }
        for row in rows where row.tmuxSocketName == nil {
            guard case .some(.unavailable) = partial[row.id] else {
                Issue.record("An unavailable default socket must not borrow the holy socket's rows")
                continue
            }
        }
    }

    @Test func fiftyRemoteAttachmentsDoNotWaitForTheFirstViewersFinalProof() async throws {
        let fixture = try HolyHostsStoreFixture(budget: .seconds(30))
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        let rows = (0..<50).map {
            fixture.remote("studio-bulk-\($0)", on: host, identity: fixture.identity("$\($0)"))
        }
        store.hosts.setSessions(rows, for: .remote(host.id))
        store.hosts.selection = Set(rows.map(\.id))
        for row in rows { fixture.server.script(row.id, .present(attachedClientCount: 0)) }
        fixture.server.scriptViewer(route: host.sshDestination, "attached")
        let gate = fixture.server.holdViewer(try #require(rows[0].liveIdentity))
        defer { gate.open() }
        let openings = (0..<HolySSHPaneLaunchQueue.width).map { _ in UUID() }
        for opening in openings {
            await fixture.viewers.panePool.launches.enqueue(.init(
                id: opening, route: host.sshDestination, userAction: true, start: {}, fail: { _ in }
            ))
        }
        let savedBefore = fixture.savedSnapshots

        let batch = Task { await store.restoreDiscoveredSessions(rows + [rows[0]], on: host) }
        // All targets reach the existing bounded pane queue before ANY final
        // proof arrives. A queued viewer is never reported as Open.
        try #require(await holyHostsWait { store.sessions.count == 50 && store.hostsRestoresInFlightForTesting == 50 })
        #expect(store.hostsRestoresInFlightForTesting == 50)
        #expect(fixture.server.batchReadCount == 1, "One census, not fifty serial census requests")
        #expect(store.hosts.status(for: rows[0].id) == .connecting)
        #expect(store.restorePresented == false, "Attach never opens crash recovery")
        // Roster publication precedes the session's enqueue Task. Wait for
        // that separate actor, while the fixture's opening holds admission.
        let queueDeadline = ContinuousClock.now + .seconds(10)
        while await fixture.viewers.panePool.launches.counts.waiting < 50,
              ContinuousClock.now < queueDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let queued = await fixture.viewers.panePool.launches.counts
        #expect(queued.opening == HolySSHPaneLaunchQueue.width)
        #expect(fixture.savedSnapshots - savedBefore == 1, "One durable roster transaction, not a full workspace rewrite per viewer")
        #expect(queued.waiting == 50)
        for opening in openings { await fixture.viewers.panePool.launches.complete(opening) }

        // The fixture supplies the pool's transport-completion signal. It
        // never runs tmux/SSH. Final app-level proof for row zero stays held.
        var admitted = Set<UUID>()
        for _ in rows {
            #expect(await holyHostsWait {
                store.sessions.contains { $0.viewerState == .running && !admitted.contains($0.viewerID) }
            })
            let viewer = try #require(store.sessions.first {
                $0.viewerState == .running && !admitted.contains($0.viewerID)
            })
            admitted.insert(viewer.viewerID)
            await fixture.viewers.panePool.launches.complete(viewer.viewerID)
        }
        #expect(await holyHostsWait { store.hosts.bulkRestore?.finishedCount == 49 })
        #expect(store.hosts.status(for: rows[0].id) == .connecting)
        #expect(store.hosts.selection == [rows[0].id])
        gate.open()
        let report = await batch.value
        #expect(report.requestedCount == 50)
        #expect(report.isCompleteSuccess)
        #expect(fixture.viewers.launches.count == 50, "Duplicate row does not create another viewer")
        #expect(fixture.viewers.launches.allSatisfy { $0.mayCreateSession == false })
        #expect(store.sessions.allSatisfy { $0.record.launchSpec.tmux?.pendingCreateID == nil })
    }

    @Test func fiftyAttachmentsWithLargeHistorySaveOnceAndSnapshotRegistersSaveOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("holy-bulk-durability-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let jsonURL = folder.appendingPathComponent("workspace-state.json")
        let writer = HolyWorkspaceDatabaseWriter(databaseURL: folder.appendingPathComponent("workspace.sqlite3"))
        try HolyDatabaseMigrator.migrate(try writer.openConnection())
        var savedEvents: [HolySessionEventDraft] = []
        var writeErrors: [String] = []
        let fixture = try HolyHostsStoreFixture(saveWorkspace: { snapshot, sessions, attention, events in
            do {
                _ = try writer.save(.init(snapshot: snapshot,
                    liveSessionStates: sessions.map(HolyWorkspaceLiveSessionState.init(session:)),
                    attentionBySessionID: attention, pendingEvents: events))
                if HolyWorkspacePersistence.save(snapshot, to: jsonURL) == .failed { writeErrors.append("JSON save failed") }
                savedEvents.append(contentsOf: events)
            } catch { writeErrors.append(String(describing: error)) }
        })
        defer { fixture.close() }
        let store = fixture.store, host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        let history = (0..<256).map { index -> HolyArchivedSession in
            let record = HolySessionRecord(launchSpec: .interactiveShell(title: "History \(index)"))
            return .init(sourceSessionID: record.id, record: record, phase: .completed,
                preview: String(repeating: "history ", count: 16_384), signals: [], commandTelemetry: .empty,
                budgetTelemetry: .empty, runtimeTelemetry: .empty, gitSnapshot: nil,
                lastKnownWorkingDirectory: nil, lastActivityAt: .distantPast)
        }
        store.applySessionStoreStateForTesting(.init(sessions: [], savedTemplates: [], archivedSessions: history,
            selectedSessionID: nil, selectedArchivedSessionID: nil))
        let queue = fixture.viewers.panePool.launches
        let holders = (0..<HolySSHPaneLaunchQueue.width).map { _ in UUID() }
        for id in holders { await queue.enqueue(.init(id: id, route: host.sshDestination, userAction: true, start: {}, fail: { _ in })) }
        let rows = (0..<50).map { fixture.remote("large-history-\($0)", on: host, identity: fixture.identity("$\($0)")) }
        store.hosts.setSessions(rows, for: .remote(host.id))
        let returning = rows.enumerated().map { index, row -> HolyArchivedSession in
            var spec = HolySessionLaunchSpec.interactiveTmuxShell()
            spec.title = "My worker \(index)"
            spec.note = "mn-fixture-\(index)"
            spec.transport = .init(kind: .ssh, hostLabel: host.displayTitle, sshDestination: host.sshDestination)
            spec.tmux = .init(socketName: fixture.socket, sessionName: row.sessionName, createIfMissing: false,
                              observedIdentity: row.liveIdentity)
            let record = HolySessionRecord(launchSpec: spec)
            return .init(sourceSessionID: record.id, record: record, phase: .completed, preview: "", signals: [],
                commandTelemetry: .empty, budgetTelemetry: .empty, runtimeTelemetry: .empty, gitSnapshot: nil,
                lastKnownWorkingDirectory: nil, lastActivityAt: .distantPast)
        }
        store.applySessionStoreStateForTesting(.init(sessions: [], savedTemplates: [], archivedSessions: history + returning,
            selectedSessionID: nil, selectedArchivedSessionID: nil))
        for row in rows { fixture.server.script(row.id, .present(attachedClientCount: 0)) }
        let before = fixture.savedSnapshots
        let began = ContinuousClock.now
        let attempt = Task { await store.restoreDiscoveredSessions(rows, on: host) }
        try #require(await holyHostsWait { store.sessions.count == 50 })
        let rosterElapsed = began.duration(to: .now)
        #expect(fixture.savedSnapshots - before == 1)
        #expect(try Data(contentsOf: jsonURL).count >= 32 * 1_024 * 1_024)
        #expect(store.archivedSessions == history)
        #expect(Set(store.sessions.map(\.id)) == Set(returning.map(\.sourceSessionID)))
        #expect(Set(store.sessions.compactMap { $0.record.launchSpec.note }) == Set(returning.compactMap { $0.record.launchSpec.note }))
        #expect(HolyWorkspacePersistence.load(from: jsonURL).sessions.count == 50, "Durable before any viewer starts")
        #expect(fixture.viewers.launches.isEmpty)

        let endpoint = HolyTmuxAgentStateEndpoint(hostID: host.id, hostLabel: host.displayTitle,
            location: .remote(sshDestination: host.sshDestination), socketName: fixture.socket)
        let date = Date.now.addingTimeInterval(-60)
        var observations: [HolyTmuxAgentStateObservationKey: HolyTmuxAgentStateObservation] = [:]
        for (index, row) in rows.enumerated() {
            let key = HolyTmuxAgentStateObservationKey(hostID: host.id, socketName: fixture.socket, sessionName: row.sessionName)
            let finished = try HolyAgentStateEnvelope(source: "claude", lifecycle: .finished,
                occurredAtMilliseconds: Int64(date.timeIntervalSince1970 * 1_000), eventToken: "finish-\(index)", sessionID: UUID().uuidString)
            let used = try HolyAgentStateEnvelope(source: "claude", lifecycle: .working,
                occurredAtMilliseconds: finished.occurredAtMilliseconds - 1_000, eventToken: "use-\(index)", sessionID: finished.sessionID)
            observations[key] = .init(key: key, observedAt: date, paneIDs: ["%\(index)"], integrity: .valid,
                envelope: nil, lastFinishedEnvelope: finished, lastUsedEnvelope: used, seenState: nil,
                rawWireValue: nil, rawLastFinishedWireValue: nil, rawLastUsedWireValue: nil,
                producerHasLiveProcess: nil, producerLastOutputAt: nil, watcherFireAt: nil)
        }
        let snapshot = HolyTmuxAgentStateSnapshot(endpoint: endpoint, observedAt: date, observations: observations, failure: nil)
        let beforeSnapshot = fixture.savedSnapshots, beforeEvents = savedEvents.count
        let snapshotStart = ContinuousClock.now
        store.applyAgentStateSnapshotForTesting(snapshot)
        #expect(fixture.savedSnapshots - beforeSnapshot == 1, "100 register changes in one host snapshot save once")
        #expect(savedEvents.count - beforeEvents == 50, "Every finish receipt survives batching")
        #expect(HolyWorkspacePersistence.load(from: jsonURL).attentionMetadata.count == 50)
        store.applyAgentStateSnapshotForTesting(snapshot)
        #expect(fixture.savedSnapshots - beforeSnapshot == 1, "Replay causes no save")
        #expect(writeErrors.isEmpty)
        print("ATTACH DURABILITY: 50 rows + 32 MiB history, roster \(rosterElapsed), snapshot \(snapshotStart.duration(to: .now)); one save each")
        await queue.stop("fixture finished")
        _ = await attempt.value
        for id in holders { await queue.complete(id) }
    }

    @Test func aSharedCensusStillChecksEveryIncarnationAndSocket() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let host = fixture.remoteHost()
        let first = fixture.identity("$1")
        let replacement = fixture.identity("$2")
        let missing = fixture.identity("$3")
        let other = HolyHostLinkSessionIdentity(socket: "unavailable", serverEpoch: first.serverEpoch,
                                               sessionID: "$4", created: first.created)
        let rows = [first, replacement, missing, other].enumerated().map {
            fixture.remote("session-\($0.offset)", on: host, identity: $0.element)
        }
        let wireRow = try JSONSerialization.data(withJSONObject: [
            "socket_id": first.socket, "server_epoch": first.serverEpoch, "session_id": first.sessionID,
            "session_created": first.created, "pane_id": "%0", "window_id": "@0", "session_name": rows[0].sessionName,
            "session_windows": "1", "session_attached": "2", "socket_owner": "501", "socket_path": "/fixture/socket",
        ])
        // The second target's old name is now held by a different session.
        var changed = try #require(JSONSerialization.jsonObject(with: wireRow) as? [String: String])
        changed["session_id"] = "$99"
        changed["pane_id"] = "%99"
        changed["session_name"] = rows[1].sessionName
        let observation = HolyHostLinkObservation(state: .ready, snapshot: .init(
            snapshotID: "1", identity: try .init(connectionID: "test", generation: "1"),
            startedAtNanoseconds: "1", finishedAtNanoseconds: "2",
            rows: [wireRow, try JSONSerialization.data(withJSONObject: changed)],
            coverage: [first.socket: .init(serverEpoch: first.serverEpoch, status: "complete", reason: nil),
                       other.socket: .init(serverEpoch: nil, status: "unavailable", reason: "unreadable")]
        ), observedAt: .now, isFresh: true)
        let evidence = try HolyHostLinkEvidence(route: host.sshDestination, observation: observation)
        let targets = rows.map { HolyHostsRestoreTarget($0, on: host) }
        let answers = HolyHostsRestoreDependencies.remoteObservations(of: targets, route: host.sshDestination, in: evidence)
        #expect(answers[rows[0].id] == .present(attachedClientCount: 2))
        #expect(answers[rows[1].id] == .replaced)
        #expect(answers[rows[2].id] == .absent)
        guard case .unavailable = answers[rows[3].id] else {
            Issue.record("An unreadable sibling socket must not authorize attachment or recreation")
            return
        }
        #expect(HolyHostsRowStatus.needsViewer.actionTitle == "Attach")
    }

    @Test func aSingleFailureLeavesHostsOpenAndOnlyTheNewestSuccessComesForward() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let slow = fixture.local("holy-slow-claude-aaaaaaaa")
        let quick = fixture.local("holy-quick-claude-bbbbbbbb")
        let gone = fixture.local("holy-gone-claude-cccccccc")
        store.presentRemoteHosts()
        store.hosts.setSessions([slow, quick, gone], for: .local)

        fixture.server.script(gone.id, .absent)
        store.requestHostsRestore(gone, on: nil)
        #expect(await holyHostsWait { store.hostsRestoresInFlightForTesting == 0 })
        #expect(store.remoteHostsPresented, "A failed single restore leaves Hosts open")
        #expect(store.selectedSessionID == nil)

        // Two single restores: the later request is the one that comes forward.
        let gate = fixture.server.hold(slow.id)
        fixture.server.script(slow.id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        fixture.server.script(quick.id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        store.requestHostsRestore(slow, on: nil)
        store.requestHostsRestore(quick, on: nil)
        #expect(await holyHostsWait { !store.remoteHostsPresented })
        #expect(store.selectedSessionID == fixture.session(named: quick.sessionName)?.id)
        gate.open()
        #expect(await holyHostsWait { store.hostsRestoresInFlightForTesting == 0 })
        #expect(store.selectedSessionID == fixture.session(named: quick.sessionName)?.id,
                "An older request finishing later does not take the terminal away")
        #expect(fixture.session(named: slow.sessionName)?.viewerState == .running)
    }

    /// Second review, 2026-11-06: Hosts closed while a restore was still
    /// connecting, and the user moved on.
    @Test func aRestoreThatFinishesAfterHostsWasClosedTakesNothingAway() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let row = fixture.local("holy-theta-claude-1f2e3d4c")
        store.presentRemoteHosts()
        store.hosts.setSessions([row], for: .local)
        let gate = fixture.server.hold(row.id)
        fixture.server.script(row.id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))

        store.requestHostsRestore(row, on: nil)
        #expect(await holyHostsWait { store.hosts.status(for: row.id) == .connecting })
        // Done, then on to other work.
        store.remoteHostsPresented = false
        let elsewhere = try #require(store.createSession(with: {
            var spec = HolySessionLaunchSpec.interactiveShell(title: "Elsewhere")
            spec.workingDirectory = fixture.directory.path
            return spec
        }()))
        #expect(store.selectedSessionID == elsewhere.id)

        gate.open()
        #expect(await holyHostsWait { store.hostsRestoresInFlightForTesting == 0 })
        for _ in 0..<5 { await Task.yield() }

        #expect(fixture.session(named: row.sessionName)?.viewerState == .running, "The restore still completes")
        #expect(store.selectedSessionID == elsewhere.id, "It does not take the keyboard from what the user moved on to")
        #expect(store.remoteHostsPresented == false)
    }

    /// Second review, 2026-11-06: on a session that already has a client, the
    /// server's count is above zero before Holy's viewer has attached.
    @Test func aLocalRestoreIsProvenByOneClientMoreThanBefore() async throws {
        let fixture = try HolyHostsStoreFixture(budget: .seconds(1), pollInterval: .milliseconds(20))
        defer { fixture.close() }
        let store = fixture.store
        let row = fixture.local("holy-iota-claude-9a8b7c6d", attached: 1)
        store.hosts.setSessions([row], for: .local)

        // Somebody else's client is there throughout; Holy's never shows up.
        fixture.server.script(row.id, .present(attachedClientCount: 1))
        let unproven = await store.restoreDiscoveredSession(row, on: nil)
        #expect(unproven == .failed(.timedOut(seconds: 1)), "The other client is not proof of this viewer")

        let unprovenViewer = try #require(fixture.session(named: row.sessionName)).viewerID

        // The retry finds the same count it failed on, so that viewer is still
        // unproven. It is replaced, and the count rises to two: the new viewer
        // and the other client.
        fixture.server.script(row.id, .present(attachedClientCount: 1), .present(attachedClientCount: 1),
                              .present(attachedClientCount: 2))
        let proven = await store.restoreDiscoveredSession(row, on: nil)
        let session = try #require(fixture.session(named: row.sessionName))
        #expect(proven == .restored(sessionID: session.id))
        #expect(session.viewerID != unprovenViewer)
        #expect(fixture.viewers.launches(of: row.sessionName).last?.mayCreateSession == false)
        #expect(store.hosts.status(for: row.id) == .open)
    }

    /// Second review, 2026-11-06: a reconnect asked for from Hosts attaches or
    /// fails. It never makes a new session, whatever the stored record allows.
    @Test func aReconnectFromHostsOnlyEverAttaches() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let app = try #require(fixture.host.ghostty.app)
        let row = fixture.local("holy-kappa-claude-2b3c4d5e")
        store.hosts.setSessions([row], for: .local)

        // A session Holy created: its stored record may create it again.
        var spec = HolySessionLaunchSpec.interactiveShell(title: "Kappa")
        spec.tmux = .init(socketName: fixture.socket, sessionName: row.sessionName, createIfMissing: true)
        fixture.viewers.behaviorBySessionName[row.sessionName] = .exits
        let record = HolySession(record: .init(launchSpec: spec), app: app, environment: fixture.viewers.environment)
        store.applySessionStoreStateForTesting(.init(
            sessions: [record], savedTemplates: [], archivedSessions: [],
            selectedSessionID: nil, selectedArchivedSessionID: nil
        ))
        #expect(await holyHostsWait { fixture.session(named: row.sessionName)?.viewerState == .exited })
        #expect(fixture.viewers.launches(of: row.sessionName).last?.mayCreateSession == true)

        fixture.viewers.behaviorBySessionName[row.sessionName] = .stays
        fixture.server.script(row.id, .present(attachedClientCount: 0), .present(attachedClientCount: 1))
        let outcome = await store.restoreDiscoveredSession(row, on: nil)

        #expect(outcome == .restored(sessionID: record.id))
        #expect(fixture.viewers.launches(of: row.sessionName).last?.mayCreateSession == false,
                "The reconnecting viewer was told to attach only")
        #expect(fixture.session(named: row.sessionName)?.record.launchSpec.tmux?.createIfMissing == true,
                "The stored record is unchanged")
    }

    // MARK: Remote decision path

    @Test func aRemoteRestoreIsProvenByItsExactViewer() async throws {
        let server = HolyHostsServerScript()
        let fixture = try HolyHostsStoreFixture(reconnectRemoteSession: { sessionID in
            server.recordRemoteReconnect(sessionID)
            return true
        })
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        let row = fixture.remote("studio-worker", on: host, identity: fixture.identity("$12"))
        fixture.server.script(row.id, .present(attachedClientCount: 0))
        fixture.server.scriptViewer(route: host.normalized().sshDestination, "prepared", "prepared", "attached")

        let attempt = Task { await store.restoreDiscoveredSession(row, on: host) }
        // The remote viewer waits for the fixture's own pane queue to admit it.
        #expect(await holyHostsWait { fixture.session(named: row.sessionName)?.viewerState == .running })
        let outcome = await attempt.value

        let session = try #require(fixture.session(named: row.sessionName))
        #expect(outcome == .restored(sessionID: session.id))
        #expect(session.record.launchSpec.tmux?.observedIdentity == fixture.identity("$12"))
        #expect(session.record.launchSpec.transport.sshDestination == host.sshDestination)
        #expect(server.remoteReconnectRequests.isEmpty, "A new row is attached, not reconnected")
        #expect(fixture.viewers.launches(of: row.sessionName).count == 1)
        await fixture.viewers.panePool.launches.complete(session.viewerID)
    }

    /// Two machines can hold the same remote session. The server then counts a
    /// client whether or not Holy's own terminal is the one attached.
    @Test func anotherMachinesClientNeverStandsInForHolysOwnRemoteViewer() async throws {
        let reconnects = HolyHostsServerScript()
        let fixture = try HolyHostsStoreFixture(reconnectRemoteSession: { sessionID in
            reconnects.recordRemoteReconnect(sessionID)
            return true
        })
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        let route = host.normalized().sshDestination
        let row = fixture.remote("studio-shared", on: host, identity: fixture.identity("$21"))
        store.hosts.setSessions([row], for: .remote(host.id))
        fixture.server.script(row.id, .present(attachedClientCount: 0))
        fixture.server.scriptViewer(route: route, "attached")
        let first = await store.restoreDiscoveredSession(row, on: host)
        let session = try #require(fixture.session(named: row.sessionName))
        #expect(first == .restored(sessionID: session.id))
        #expect(store.hosts.status(for: row.id) == .open, "The row of a proven remote viewer offers Open")
        let viewer = session.viewerID

        // The server counts a client, and Host Link says it is not this viewer.
        fixture.server.script(row.id, .present(attachedClientCount: 1))
        fixture.server.scriptViewer(route: route, "prepared", "attached")
        let second = await store.restoreDiscoveredSession(row, on: host)

        #expect(second == .restored(sessionID: session.id), "The terminal is reconnected, not merely brought forward")
        #expect(reconnects.remoteReconnectRequests == [session.id])
        #expect(fixture.server.viewerQuestions.allSatisfy { $0 == viewer }, "Only this terminal's own viewer is asked about")

        // Holy's own viewer is on the session: Open, and nothing restarts.
        fixture.server.scriptViewer(route: route, "attached")
        let third = await store.restoreDiscoveredSession(row, on: host)

        #expect(third == .opened(sessionID: session.id))
        #expect(reconnects.remoteReconnectRequests == [session.id])
        #expect(fixture.viewers.launches(of: row.sessionName).count == 1)
        #expect(fixture.session(named: row.sessionName)?.viewerID == viewer)
        await fixture.viewers.panePool.launches.complete(viewer)
    }

    /// Independent review, 2026-11-06: the server counts a client, the
    /// terminal process runs, and Host Link never confirms this viewer. The
    /// row must show the failure and Retry. It must not say Open.
    @Test func aRemoteRestoreThatIsNeverConfirmedKeepsItsFailureWhileAnotherClientIsAttached() async throws {
        let fixture = try HolyHostsStoreFixture(budget: .seconds(2), reconnectRemoteSession: { _ in true })
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        let route = host.normalized().sshDestination
        // Another machine holds a client on the session throughout.
        let row = fixture.remote("studio-shared", on: host, identity: fixture.identity("$31"), attached: 1)
        store.hosts.setSessions([row], for: .remote(host.id))
        fixture.server.script(row.id, .present(attachedClientCount: 1))
        fixture.server.scriptViewer(route: route, "prepared")

        let failed = await store.restoreDiscoveredSession(row, on: host)

        guard case .failed(.timedOut) = failed else {
            Issue.record("An unconfirmed viewer is a failed restore, got \(failed)")
            return
        }
        let session = try #require(fixture.session(named: row.sessionName))
        #expect(session.viewerState == .running, "The terminal process runs. It was never confirmed attached.")
        guard case let .failed(reason) = store.hosts.status(for: row.id) else {
            Issue.record("The row must show the failure, got \(store.hosts.status(for: row.id))")
            return
        }
        #expect(reason.contains("could not confirm it connected"))

        // More clients from elsewhere change nothing about this viewer.
        store.hosts.setSessions(
            [fixture.remote("studio-shared", on: host, identity: fixture.identity("$31"), attached: 2)],
            for: .remote(host.id)
        )
        store.refreshHostsRowStatuses()
        #expect(store.hosts.status(for: row.id) == .failed(reason), "Another machine's client cannot erase the failure")

        // A deliberate retry, and this time the host confirms this viewer.
        fixture.server.script(row.id, .present(attachedClientCount: 2))
        fixture.server.scriptViewer(route: route, "attached")
        let retried = await store.restoreDiscoveredSession(row, on: host)

        #expect(retried == .opened(sessionID: session.id))
        #expect(store.hosts.status(for: row.id) == .open, "Open follows proof of this viewer")
        #expect(fixture.server.viewerQuestions.allSatisfy { $0 == session.viewerID })
        await fixture.viewers.panePool.launches.complete(session.viewerID)
    }

    /// Second review, 2026-11-06: a question the host could not answer is
    /// not an answer. A working terminal is not restarted on it.
    @Test func aViewerQuestionThatGoesUnansweredChangesNothing() async throws {
        let reconnects = HolyHostsServerScript()
        let fixture = try HolyHostsStoreFixture(reconnectRemoteSession: { sessionID in
            reconnects.recordRemoteReconnect(sessionID)
            return true
        })
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        let route = host.normalized().sshDestination
        let row = fixture.remote("studio-busy", on: host, identity: fixture.identity("$51"), attached: 1)
        store.hosts.setSessions([row], for: .remote(host.id))
        fixture.server.script(row.id, .present(attachedClientCount: 0))
        fixture.server.scriptViewer(route: route, "attached")
        _ = await store.restoreDiscoveredSession(row, on: host)
        let session = try #require(fixture.session(named: row.sessionName))
        let viewer = session.viewerID

        fixture.server.script(row.id, .present(attachedClientCount: 1))
        fixture.server.scriptViewer(route: route, HolyHostsServerScript.unanswered)
        let outcome = await store.restoreDiscoveredSession(row, on: host)

        guard case .failed(.hostUnavailable) = outcome else {
            Issue.record("An unanswered question is reported as such, got \(outcome)")
            return
        }
        #expect(reconnects.remoteReconnectRequests.isEmpty, "Nothing was reconnected")
        #expect(fixture.session(named: row.sessionName)?.viewerID == viewer, "The terminal was left as it was")
        #expect(fixture.viewers.launches(of: row.sessionName).count == 1)
        await fixture.viewers.panePool.launches.complete(viewer)
    }

    /// Second review, 2026-11-06: a pane that has not had its turn to open a
    /// connection has not failed to connect, and a restore the user asked for
    /// goes ahead of background openings on its route.
    @Test func aRestoreWaitingItsTurnSaysSoAndGoesAheadOfBackgroundOpenings() async throws {
        let fixture = try HolyHostsStoreFixture(budget: .milliseconds(400))
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        let route = host.normalized().sshDestination
        let queue = fixture.viewers.panePool.launches
        // The route is busy: one opening under way, one background opening waiting.
        let opening = UUID(), background = UUID()
        let otherOpenings = (1..<HolySSHPaneLaunchQueue.width).map { _ in UUID() }
        for id in otherOpenings {
            await queue.enqueue(.init(id: id, route: host.sshDestination, userAction: false, start: {}, fail: { _ in }))
        }
        let started = HolyHostsDeliveryLog()
        await queue.enqueue(.init(id: opening, route: host.sshDestination, userAction: false,
                                  start: { started.record("opening") }, fail: { _ in }))
        await queue.enqueue(.init(id: background, route: host.sshDestination, userAction: false,
                                  start: { started.record("background") }, fail: { _ in }))
        #expect(await holyHostsWait { started.recorded == ["opening"] })

        let row = fixture.remote("studio-queued", on: host, identity: fixture.identity("$61"))
        store.hosts.setSessions([row], for: .remote(host.id))
        fixture.server.script(row.id, .present(attachedClientCount: 0))
        fixture.server.scriptViewer(route: route, "attached")

        let waiting = Task { await store.restoreDiscoveredSession(row, on: host) }
        try #require(await holyHostsWait { fixture.session(named: row.sessionName) != nil })
        try await Task.sleep(for: .milliseconds(600)) // longer than the proof budget
        #expect(store.hosts.status(for: row.id) == .connecting, "Queue time cannot turn a live attempt into a failure")
        #expect(store.hostsRestoresInFlightForTesting == 1)
        let session = try #require(fixture.session(named: row.sessionName))
        #expect(session.viewerState == .starting)
        #expect(fixture.viewers.launches(of: row.sessionName).isEmpty)

        // The opening ahead of it finishes. The restore goes next, before the
        // background opening that was queued first.
        await queue.complete(opening)
        #expect(await holyHostsWait { fixture.session(named: row.sessionName)?.viewerState == .running })
        #expect(started.recorded == ["opening"], "The background opening is still waiting")

        fixture.server.script(row.id, .present(attachedClientCount: 1))
        let result = await waiting.value
        #expect(result == .restored(sessionID: session.id))
        #expect(store.hosts.status(for: row.id) == .open)
        await queue.complete(session.viewerID)
        await queue.complete(background)
        for id in otherOpenings { await queue.complete(id) }
    }

    /// Second review, 2026-11-06: a terminal Holy had already queued in the
    /// background is moved ahead when the user asks for it from Hosts.
    @Test func aPaneAlreadyQueuedTakesAUsersTurnWhenRestored() async throws {
        let fixture = try HolyHostsStoreFixture(budget: .seconds(5))
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        let route = host.normalized().sshDestination
        let queue = fixture.viewers.panePool.launches
        let app = try #require(fixture.host.ghostty.app)
        // The route is busy with one opening, and a background opening waits.
        let opening = UUID(), background = UUID()
        let otherOpenings = (1..<HolySSHPaneLaunchQueue.width).map { _ in UUID() }
        for id in otherOpenings {
            await queue.enqueue(.init(id: id, route: host.sshDestination, userAction: false, start: {}, fail: { _ in }))
        }
        let started = HolyHostsDeliveryLog()
        await queue.enqueue(.init(id: opening, route: host.sshDestination, userAction: false,
                                  start: { started.record("opening") }, fail: { _ in }))
        await queue.enqueue(.init(id: background, route: host.sshDestination, userAction: false,
                                  start: { started.record("background") }, fail: { _ in }))
        #expect(await holyHostsWait { started.recorded == ["opening"] })

        // The roster already holds the session, queued the way Sync queues
        // it: behind the background opening, and not as a user's request.
        let identity = fixture.identity("$65")
        var spec = HolySessionLaunchSpec.interactiveShell(title: "Queued")
        spec.transport = .init(kind: .ssh, hostLabel: host.displayTitle, sshDestination: host.sshDestination)
        spec.tmux = .init(socketName: fixture.socket, sessionName: "studio-waiting", createIfMissing: false,
                          observedIdentity: identity)
        let queued = HolySession(record: .init(launchSpec: spec), app: app, environment: fixture.viewers.environment)
        store.applySessionStoreStateForTesting(.init(
            sessions: [queued], savedTemplates: [], archivedSessions: [],
            selectedSessionID: nil, selectedArchivedSessionID: nil
        ))
        for _ in 0..<400 where await queue.counts.waiting < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await queue.counts.waiting == 2)
        #expect(await queue.userWaitingCount == 0)
        #expect(queued.viewerState == .starting)

        let row = fixture.remote("studio-waiting", on: host, identity: identity)
        store.hosts.setSessions([row], for: .remote(host.id))
        fixture.server.script(row.id, .present(attachedClientCount: 0))
        fixture.server.scriptViewer(route: route, "attached")
        let attempt = Task { await store.restoreDiscoveredSession(row, on: host) }
        for _ in 0..<400 where await queue.userWaitingCount < 1 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await queue.userWaitingCount == 1, "The restore gave the waiting pane a user's turn")

        // The opening ahead finishes. The restored pane goes next, before the
        // background opening that was queued ahead of it.
        await queue.complete(opening)
        let outcome = await attempt.value

        #expect(outcome == .restored(sessionID: queued.id))
        #expect(started.recorded == ["opening"], "The background opening is still waiting")
        #expect(fixture.viewers.launches(of: "studio-waiting").count == 1, "No second viewer was queued")
        #expect(store.sessions.count == 1)
        await queue.complete(queued.viewerID)
        await queue.complete(background)
        for id in otherOpenings { await queue.complete(id) }
    }

    @Test func aReplacementQueuedDuringConfirmationDoesNotInheritTheOldViewersDeadline() async throws {
        let fixture = try HolyHostsStoreFixture(budget: .milliseconds(200))
        defer { fixture.close() }
        let store = fixture.store, host = fixture.remoteHost(), queue = fixture.viewers.panePool.launches
        store.setRemoteHostsForTesting([host])
        let row = fixture.remote("queue-turnover", on: host, identity: fixture.identity("$82"))
        store.hosts.setSessions([row], for: .remote(host.id))
        fixture.server.script(row.id, .present(attachedClientCount: 0))
        fixture.server.scriptViewer(route: host.sshDestination, "attached")
        let holders = (0..<HolySSHPaneLaunchQueue.width).map { _ in UUID() }
        var replacement: HolySession?
        fixture.server.whileAnsweringViewer {
            guard replacement == nil, let old = store.sessions.first else { return }
            for id in holders {
                await queue.enqueue(.init(id: id, route: host.sshDestination, userAction: true, start: {}, fail: { _ in }))
            }
            guard let app = fixture.host.ghostty.app else { return }
            let new = HolySession(record: old.record, app: app, environment: fixture.viewers.environment)
            replacement = new
            store.applySessionStoreStateForTesting(.init(sessions: [new], savedTemplates: [], archivedSessions: [],
                selectedSessionID: nil, selectedArchivedSessionID: nil))
            await queue.complete(old.viewerID)
            try? await Task.sleep(for: .milliseconds(300))
        }
        let attempt = Task { await store.restoreDiscoveredSession(row, on: host) }
        try #require(await holyHostsWait { replacement != nil })
        try await Task.sleep(for: .milliseconds(400))
        #expect(store.hosts.status(for: row.id) == .connecting)
        #expect(replacement?.viewerState == .starting)
        #expect(store.hostsRestoresInFlightForTesting == 1)
        await queue.complete(holders[0])
        let result = await attempt.value
        #expect(result == .restored(sessionID: try #require(replacement?.id)))
        if let replacement { await queue.complete(replacement.viewerID) }
        for id in holders { await queue.complete(id) }
        fixture.server.whileAnsweringViewer(nil)
    }

    // MARK: Viewer turnover during a question

    /// Replaces the roster's terminal for one record the way converge or a
    /// repair does: a new session object for the same record, with a new
    /// viewer, admitted by the fixture's own pane queue.
    @MainActor
    private func replaceViewer(
        of sessionID: UUID, in fixture: HolyHostsStoreFixture
    ) async throws -> HolySession {
        let store = fixture.store
        let old = try #require(store.sessions.first { $0.id == sessionID })
        let app = try #require(fixture.host.ghostty.app)
        let replacement = HolySession(record: old.record, app: app, environment: fixture.viewers.environment)
        store.applySessionStoreStateForTesting(.init(
            sessions: store.sessions.map { $0.id == sessionID ? replacement : $0 },
            savedTemplates: [], archivedSessions: [],
            selectedSessionID: nil, selectedArchivedSessionID: nil
        ))
        await fixture.viewers.panePool.launches.complete(old.viewerID)
        _ = await holyHostsWait { replacement.viewerState == .running }
        return replacement
    }

    /// Independent review, 2026-11-06 (viewer turnover): while the host is
    /// being asked about a terminal, another path replaces it. The answer is
    /// about the old viewer. The replacement is asked about in its own
    /// right before anything is decided, whatever the old answer was.
    @Test(arguments: ["attached", "prepared"])
    func aViewerReplacedDuringItsQuestionIsAskedAboutBeforeAnyDecision(oldAnswer: String) async throws {
        let reconnects = HolyHostsDeliveryLog()
        let fixture = try HolyHostsStoreFixture(reconnectRemoteSession: { _ in
            reconnects.record("reconnect")
            return true
        })
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        let route = host.normalized().sshDestination
        let row = fixture.remote("studio-turnover", on: host, identity: fixture.identity("$75"), attached: 1)
        store.hosts.setSessions([row], for: .remote(host.id))
        fixture.server.script(row.id, .present(attachedClientCount: 0))
        fixture.server.scriptViewer(route: route, "attached")
        _ = await store.restoreDiscoveredSession(row, on: host)
        let first = try #require(fixture.session(named: row.sessionName))
        let old = first.viewerID
        let replaced = HolyHostsDeliveryLog()

        // The next question is answered for the old viewer, but by the time
        // the answer lands the record has a new one, which is attached.
        fixture.server.script(row.id, .present(attachedClientCount: 1))
        fixture.server.scriptViewer(route: route, oldAnswer, "attached")
        fixture.server.whileAnsweringViewer { [self] in
            guard replaced.recorded.isEmpty else { return }
            replaced.record("once")
            _ = try? await self.replaceViewer(of: first.id, in: fixture)
        }
        let outcome = await store.restoreDiscoveredSession(row, on: host)
        fixture.server.whileAnsweringViewer(nil)

        let current = try #require(fixture.session(named: row.sessionName))
        #expect(current.viewerID != old, "The terminal was replaced during the question")
        #expect(fixture.server.viewerQuestions.suffix(2) == [old, current.viewerID],
                "The replacement was asked about in its own right")
        #expect(outcome == .opened(sessionID: first.id), "An attached replacement is opened, not restarted")
        #expect(reconnects.recorded.isEmpty, "The old answer \(oldAnswer) authorized nothing about the replacement")
        #expect(store.hosts.status(for: row.id) == .open, "The proof is about the replacement")
        await fixture.viewers.panePool.launches.complete(current.viewerID)
    }

    /// The same turnover, and the replacement turns out not to be attached:
    /// the ordinary reconnection still runs, for the viewer that was asked,
    /// and only after it was asked.
    @Test func aReplacementFoundDisconnectedIsReconnectedAfterItsOwnQuestion() async throws {
        let reconnects = HolyHostsDeliveryLog()
        let later = HolyHostsStoreLater()
        let fixture = try HolyHostsStoreFixture(reconnectRemoteSession: { sessionID in
            // What is reconnected, and whether the host had been asked about
            // it by then.
            if let fixture = later.fixture,
               let viewer = fixture.store.sessions.first(where: { $0.id == sessionID })?.viewerID {
                let asked = fixture.server.viewerQuestions.contains(viewer)
                reconnects.record(viewer.uuidString + (asked ? " asked first" : " never asked"))
            }
            return true
        })
        defer { fixture.close() }
        let store = fixture.store
        later.fixture = fixture
        let host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        let route = host.normalized().sshDestination
        let row = fixture.remote("studio-turnover-2", on: host, identity: fixture.identity("$76"), attached: 1)
        store.hosts.setSessions([row], for: .remote(host.id))
        fixture.server.script(row.id, .present(attachedClientCount: 0))
        fixture.server.scriptViewer(route: route, "attached")
        _ = await store.restoreDiscoveredSession(row, on: host)
        let first = try #require(fixture.session(named: row.sessionName))
        let old = first.viewerID
        let replaced = HolyHostsDeliveryLog()

        fixture.server.script(row.id, .present(attachedClientCount: 1))
        // Old viewer: not attached. Replacement: not attached either, and
        // attached once it has been reconnected.
        fixture.server.scriptViewer(route: route, "prepared", "prepared", "attached")
        fixture.server.whileAnsweringViewer { [self] in
            guard replaced.recorded.isEmpty else { return }
            replaced.record("once")
            _ = try? await self.replaceViewer(of: first.id, in: fixture)
        }
        let outcome = await store.restoreDiscoveredSession(row, on: host)
        fixture.server.whileAnsweringViewer(nil)

        let current = try #require(fixture.session(named: row.sessionName))
        #expect(current.viewerID != old)
        #expect(Array(fixture.server.viewerQuestions.suffix(3).prefix(2)) == [old, current.viewerID])
        #expect(reconnects.recorded == [current.viewerID.uuidString + " asked first"],
                "Only the viewer that was asked about is reconnected, after its question")
        #expect(outcome == .restored(sessionID: first.id))
        await fixture.viewers.panePool.launches.complete(current.viewerID)
    }

    /// A terminal replaced again while its replacement is being asked about
    /// is left exactly as it is.
    @Test func aTerminalReplacedTwiceDuringItsQuestionsIsLeftAlone() async throws {
        let reconnects = HolyHostsDeliveryLog()
        let fixture = try HolyHostsStoreFixture(reconnectRemoteSession: { _ in
            reconnects.record("reconnect")
            return true
        })
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        let route = host.normalized().sshDestination
        let row = fixture.remote("studio-turnover-3", on: host, identity: fixture.identity("$77"), attached: 1)
        store.hosts.setSessions([row], for: .remote(host.id))
        fixture.server.script(row.id, .present(attachedClientCount: 0))
        fixture.server.scriptViewer(route: route, "attached")
        _ = await store.restoreDiscoveredSession(row, on: host)
        let first = try #require(fixture.session(named: row.sessionName))
        // Every viewer the record has had, oldest first.
        let seen = HolyHostsDeliveryLog()
        seen.record(first.viewerID.uuidString)

        fixture.server.script(row.id, .present(attachedClientCount: 1))
        fixture.server.scriptViewer(route: route, "prepared")
        fixture.server.whileAnsweringViewer { [self] in
            if let replacement = try? await self.replaceViewer(of: first.id, in: fixture) {
                seen.record(replacement.viewerID.uuidString)
            }
        }
        let outcome = await store.restoreDiscoveredSession(row, on: host)
        fixture.server.whileAnsweringViewer(nil)

        guard case .failed(.hostUnavailable) = outcome else {
            Issue.record("A terminal that keeps changing is refused, got \(outcome)")
            return
        }
        let viewers = seen.recorded
        #expect(viewers.count == 3, "Replaced during the first question and again during the second")
        #expect(fixture.server.viewerQuestions.suffix(2).map(\.uuidString) == Array(viewers.prefix(2)))
        #expect(reconnects.recorded.isEmpty, "Nothing was reconnected")
        #expect(fixture.session(named: row.sessionName)?.viewerID.uuidString == viewers.last,
                "The latest terminal is untouched")
        if let last = viewers.last.flatMap(UUID.init(uuidString:)) {
            await fixture.viewers.panePool.launches.complete(last)
        }
    }

    /// Second review, 2026-11-06: a roster record Holy is still creating must
    /// never be "restored" into existence from a Hosts row.
    @Test func aRecordStillBeingCreatedIsNotRestored() async throws {
        let fixture = try HolyHostsStoreFixture(reconnectRemoteSession: { _ in
            Issue.record("A pending creation must never reach reconnection")
            return false
        })
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        let app = try #require(fixture.host.ghostty.app)
        var spec = HolySessionLaunchSpec.interactiveShell(title: "Being created")
        spec.transport = .init(kind: .ssh, hostLabel: host.displayTitle, sshDestination: host.sshDestination)
        let pendingID = UUID()
        spec.tmux = .init(socketName: fixture.socket, sessionName: "studio-new", createIfMissing: true,
                          pendingCreateID: pendingID)
        let pending = HolySession(record: .init(launchSpec: spec), app: app, deferRemoteAttachment: true,
                                  environment: fixture.viewers.environment)
        // The fixture holds the record as it is; nothing tries to create it.
        store.markRemoteCreationAttemptedForTesting(pendingID)
        store.applySessionStoreStateForTesting(.init(
            sessions: [pending], savedTemplates: [], archivedSessions: [],
            selectedSessionID: nil, selectedArchivedSessionID: nil
        ))
        let row = fixture.remote("studio-new", on: host, identity: fixture.identity("$71"))
        fixture.server.script(row.id, .present(attachedClientCount: 0))

        let outcome = await store.restoreDiscoveredSession(row, on: host)

        #expect(outcome == .failed(.creationPending(title: pending.displayTitle)))
        #expect(fixture.viewers.launches.isEmpty)
        #expect(store.sessions.count == 1)
    }

    /// Second review, 2026-11-06: a remote session renamed on its host is the
    /// same incarnation. A row drawn under the old name finds its record.
    @Test func aRenamedRemoteSessionIsFoundByItsIncarnation() async throws {
        let fixture = try HolyHostsStoreFixture(reconnectRemoteSession: { _ in true })
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        let route = host.normalized().sshDestination
        let identity = fixture.identity("$81")
        let renamed = fixture.remote("studio-new-name", on: host, identity: identity)
        fixture.server.script(renamed.id, .present(attachedClientCount: 0))
        fixture.server.scriptViewer(route: route, "attached")
        let first = await store.restoreDiscoveredSession(renamed, on: host)
        let session = try #require(fixture.session(named: "studio-new-name"))
        #expect(first == .restored(sessionID: session.id))

        // A row that still carries the old name, for the same incarnation.
        let stale = fixture.remote("studio-old-name", on: host, identity: identity, attached: 1)
        #expect(stale.id == renamed.id, "A remote row is its incarnation, not its name")
        fixture.server.script(stale.id, .present(attachedClientCount: 1))
        let second = await store.restoreDiscoveredSession(stale, on: host)

        #expect(second == .opened(sessionID: session.id))
        #expect(store.sessions.count == 1, "No second record for the same session")
        #expect(fixture.viewers.launches.count == 1)
        await fixture.viewers.panePool.launches.complete(session.viewerID)
    }

    /// Second review, 2026-11-06: a bulk restore on a connection that does not
    /// answer does not spend a request's budget on every remaining row.
    @Test func aBulkRestoreStopsAskingAConnectionThatDoesNotAnswer() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        let rows = (0..<4).map { fixture.remote("studio-\($0)", on: host, identity: fixture.identity("$9\($0)")) }
        store.hosts.setSessions(rows, for: .remote(host.id))
        store.hosts.selection = Set(rows.map(\.id))
        for row in rows { fixture.server.script(row.id, .unavailable("The link is down.")) }

        let report = await store.restoreDiscoveredSessions(rows, on: host)

        #expect(report.isFinished)
        #expect(report.failed.count == 4, "Every requested session has its outcome")
        #expect(fixture.server.batchReadCount == 1, "The connection was asked once for the whole batch")
        #expect(store.hosts.selection == Set(rows.map(\.id)), "The failures stay selected")
        let statuses = rows.map { store.hosts.status(for: $0.id) }
        let failures = statuses.filter { status in
            if case .failed = status { return true }
            return false
        }
        #expect(failures.count == 4, "Each row shows the reason")
        #expect(fixture.viewers.launches.isEmpty)
    }

    /// Independent review, 2026-11-06: a remote row says Open on proof of
    /// Holy's own viewer and on nothing else, and that proof is asked for
    /// again whenever a refresh brings newer word from the host.
    @Test func aRemoteRowSaysOpenOnlyWhileHolysOwnViewerIsProven() async throws {
        let listed = HolyHostsRowBox()
        let fixture = try HolyHostsStoreFixture(
            remoteDiscovery: { _, _ in listed.rows },
            reconnectRemoteSession: { _ in true }
        )
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost()
        store.setRemoteHostsForTesting([host])
        store.remoteHostsPresented = true
        let route = host.normalized().sshDestination
        let identity = fixture.identity("$41")
        func report(attached: Int) async {
            listed.rows = [fixture.remote("studio-ledger", on: host, identity: identity, attached: attached)]
            store.refreshRemoteSessions(for: host)
            _ = await holyHostsWait { !store.isRemoteDiscoveryBusy(for: host) }
        }
        await report(attached: 0)
        let row = try #require(store.hosts.rows(for: .remote(host.id)).first)
        #expect(store.hosts.status(for: row.id) == .needsViewer)

        // Restored and proven: Open.
        fixture.server.script(row.id, .present(attachedClientCount: 0))
        fixture.server.scriptViewer(route: route, "attached")
        let restored = await store.restoreDiscoveredSession(row.session, on: host)
        let session = try #require(fixture.session(named: row.session.sessionName))
        #expect(restored == .restored(sessionID: session.id))
        #expect(store.hosts.status(for: row.id) == .open)

        // A refresh reports two clients. The host is asked about this viewer
        // again, and its answer keeps the row Open.
        var asked = fixture.server.viewerQuestions.count
        await report(attached: 2)
        #expect(await holyHostsWait { fixture.server.viewerQuestions.count > asked })
        #expect(store.hosts.status(for: row.id) == .open)

        // Holy's viewer drops while the other machine stays attached. The
        // terminal process still runs and the server still counts a client.
        fixture.server.scriptViewer(route: route, "prepared")
        await report(attached: 1)
        #expect(await holyHostsWait { store.hosts.status(for: row.id) == .needsViewer },
                "Another machine's client is not Holy's connection")
        #expect(session.viewerState == .running)

        // A refresh proves nothing on its own. A click does: the host confirms
        // this viewer and the row says Open again.
        fixture.server.scriptViewer(route: route, "attached")
        await report(attached: 1)
        #expect(store.hosts.status(for: row.id) == .needsViewer)
        fixture.server.script(row.id, .present(attachedClientCount: 1))
        let opened = await store.restoreDiscoveredSession(row.session, on: host)
        #expect(opened == .opened(sessionID: session.id))
        #expect(store.hosts.status(for: row.id) == .open)

        // A server that counts no client has answered already: nobody is
        // attached, so the proof ends without another question.
        asked = fixture.server.viewerQuestions.count
        await report(attached: 0)
        #expect(store.hosts.status(for: row.id) == .needsViewer)
        #expect(fixture.server.viewerQuestions.count == asked)
        await fixture.viewers.panePool.launches.complete(session.viewerID)
    }
}
