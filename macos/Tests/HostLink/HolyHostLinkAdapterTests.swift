import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import HolyHostLinkCore
#else
@testable import Ghostty
#endif

private actor HostsPublications {
    var count = 0
    func received() { count += 1 }
}

// The real registry, SSH helper, tmux and SQLite adapter run here. Only their
// route, namespace and database are isolated; no installed app is launched.
extension HolyHostLinkProcessTests {
    @Test func repairAdmissionRetriesUseExistingBackoffAndStopForInvalidAuthority() {
        var backoff = HolyRepairBackoff()
        let id = UUID()
        for (failure, delay) in zip([
            HolyHostLinkFailure(code: "overloaded", stage: "admission"),
            HolyHostLinkFailure(code: "deadline_before_start", stage: "admission"),
            HolyHostLinkFailure(code: "outcome_unknown", stage: "reconciliation"),
        ], HolyRepairBackoff.delays) {
            #expect(HolyRepairBackoff.canRetry(failure))
            #expect(backoff.nextDelay(for: id) == delay)
        }
        #expect(backoff.nextDelay(for: id) == nil)
        for failure in [
            HolyHostLinkFailure(code: "identity_changed", stage: "precondition"),
            HolyHostLinkFailure(code: "invalid_metadata", stage: "admission"),
            HolyHostLinkFailure(code: "authentication_failed", stage: "connect", blocked: true),
        ] { #expect(!HolyRepairBackoff.canRetry(failure)) }
        #expect(!HolyRepairBackoff.canRetry(CancellationError()))
    }

    @Test func incompleteMutationTargetRetriesButChangedIdentityStops() async throws {
        let fixture = try MonitoringSSHFixture()
        let launch = try fixture.launch()
        let registry = HolyHostLinkRegistry(launch: { _ in launch })
        let adapter = HolyHostLinkOperationsAdapter(databaseURL: fixture.folder.appendingPathComponent("target.sqlite3"),
            registry: registry, hosts: .init(registry: registry))
        do {
            let before = try await fixture.read(registry, owner: "target", journal: false)
            let identity = try #require(HolyHostLinkEvidence(route: fixture.route, observation: before).completePanes.first?.identity)
            let missing = "missing-" + UUID().uuidString
            do {
                _ = try await adapter.target(route: fixture.route,
                    tmux: .init(socketName: missing, sessionName: "preserved", createIfMissing: false, observedIdentity: identity))
                Issue.record("An incomplete census must refuse mutation")
            } catch let failure as HolyHostLinkFailure {
                #expect(failure.code == "observation_incomplete")
                #expect(failure.stage == "transport")
                #expect(HolyRepairBackoff.canRetry(failure))
            }
            _ = try fixture.tmux(["rename-session", "-t", "preserved", "original"])
            _ = try fixture.tmux(["new-session", "-d", "-s", "preserved", "sleep 600"])
            _ = try fixture.tmux(["kill-session", "-t", "original"])
            do {
                _ = try await adapter.target(route: fixture.route,
                    tmux: .init(socketName: fixture.socket, sessionName: "preserved", createIfMissing: false, observedIdentity: identity),
                    minimumInterval: 0)
                Issue.record("A reused session name must refuse mutation")
            } catch let failure as HolyHostLinkFailure {
                #expect(failure.code == "identity_changed")
                #expect(failure.stage == "precondition")
                #expect(!HolyRepairBackoff.canRetry(failure))
            }
        } catch {
            await registry.remove(route: fixture.route)
            try await fixture.close()
            throw error
        }
        await registry.remove(route: fixture.route)
        try await fixture.close()
    }

    @Test func staleViewerDetachIntentRecoversOnlyForTheStillPresentTarget() async throws {
        let fixture = try MonitoringSSHFixture()
        let launch = try fixture.launch()
        let registry = HolyHostLinkRegistry(launch: { _ in launch })
        let databaseURL = fixture.folder.appendingPathComponent("detach.sqlite3")
        let database = try HolyDatabase.openDurableWriter(at: databaseURL)
        defer { database.close() }
        try database.execute("CREATE TABLE app_state(key TEXT PRIMARY KEY, value_json TEXT NOT NULL, updated_at TEXT NOT NULL)")
        let adapter = HolyHostLinkOperationsAdapter(databaseURL: databaseURL, registry: registry, hosts: .init(registry: registry))
        do {
            let before = try await fixture.read(registry, owner: "detach", journal: false)
            let identity = try #require(HolyHostLinkEvidence(route: fixture.route, observation: before).completePanes.first?.identity)
            let spec = HolySessionTmuxSpec(socketName: fixture.socket, sessionName: "preserved", createIfMissing: false,
                                          observedIdentity: identity)
            let viewerID = UUID(), key = "host_link_viewer_" + viewerID.uuidString
            var arguments = try await adapter.target(route: fixture.route, tmux: spec)
            arguments["server_epoch"] = String(repeating: "0", count: 64)
            arguments["viewer_id"] = viewerID.uuidString
            let stale = HolyHostLinkMutationIntent(id: UUID(), order: 1, route: fixture.route, kind: .viewerDetach,
                                                  arguments: arguments, state: .unknown)
            let saved = try #require(String(data: JSONEncoder().encode(stale), encoding: .utf8))
            try database.execute("INSERT INTO app_state VALUES (?, ?, ?)", bindings: [.text(key), .text(saved), .text("fixture")])
            try database.execute("INSERT INTO app_state VALUES ('unrelated', '{}', 'fixture')")
            var incomplete = spec
            incomplete.socketName = "missing-" + UUID().uuidString
            do {
                try await adapter.detachViewer(route: fixture.route, tmux: incomplete, viewerID: viewerID, budgetMilliseconds: 5000)
                Issue.record("An incomplete observation must not discard an unresolved intent")
            } catch let failure as HolyHostLinkFailure {
                #expect(failure.code == "observation_incomplete")
            }
            var preservedKeys = 0
            try database.query("SELECT key FROM app_state") { _ in preservedKeys += 1 }
            #expect(preservedKeys == 2)
            try await adapter.detachViewer(route: fixture.route, tmux: spec, viewerID: viewerID, budgetMilliseconds: 5000)
            #expect(try fixture.tmux(["display-message", "-p", "-t", "preserved", "#{session_id}"]) == identity.sessionID)
            // A genuinely ended incarnation stays refused, but its poisoned
            // durable intent is removed and other app state is untouched.
            _ = try fixture.tmux(["new-session", "-d", "-s", "survivor", "sleep 600"])
            _ = try fixture.tmux(["kill-session", "-t", "preserved"])
            do {
                try await adapter.detachViewer(route: fixture.route, tmux: spec, viewerID: viewerID, budgetMilliseconds: 5000)
                Issue.record("An ended target must not be replaced")
            } catch let failure as HolyHostLinkFailure {
                #expect(failure.code == "identity_changed")
            }
            var remainingKeys = 0
            try database.query("SELECT key FROM app_state") { _ in remainingKeys += 1 }
            #expect(remainingKeys == 1)
        } catch {
            await registry.remove(route: fixture.route)
            try await fixture.close()
            throw error
        }
        await registry.remove(route: fixture.route)
        try await fixture.close()
    }

    @Test func hostsRefreshUsesHealthyScopesAndReleasesItsObserverAfterRichInspection() async throws {
        let fixture = try MonitoringSSHFixture()
        let launch = try fixture.launch()
        let registry = HolyHostLinkRegistry(launch: { _ in launch })
        let adapter = HolyHostLinkHostsAdapter(registry: registry)
        let publications = HostsPublications()
        let missing = "missing-" + UUID().uuidString
        let request = HolyHostLinkHostRequest(id: UUID(), route: fixture.route,
            scopes: [missing, fixture.socket], configurationRevision: .now)
        do {
            _ = try await fixture.read(registry, owner: "standing-monitor", journal: false)
            let result = try await adapter.discover(request, timeout: 10) { inventory in
                await publications.received()
                if inventory.observation.state == .ready {
                    _ = try? fixture.tmux(["set-option", "-t", "preserved", "@holy_title", "Changed while inspecting"])
                }
            }
            #expect(result.completedScopes == [fixture.socket])
            #expect(result.issues[missing] == "tmux_exit_1")
            #expect(result.inspections.count == 1)
            #expect(result.inspections.first?.output.contains("Changed while inspecting") == true)
            let count = await publications.count
            #expect(count > 0)
            _ = try await fixture.read(registry, owner: "standing-monitor", journal: false)
            #expect(await publications.count == count)
            #expect(try fixture.sshSessionCount() == 1)
            let failed = HolyHostLinkHostRequest(id: UUID(), route: fixture.route, scopes: [missing], configurationRevision: .now)
            await #expect(throws: HolyHostLinkFailure.self) {
                try await adapter.discover(failed, timeout: 10) { _ in }
            }
            await registry.release(owner: "standing-monitor")
            #expect(await registry.metrics(route: fixture.route) == nil)
        } catch {
            await registry.remove(route: fixture.route)
            try await fixture.close()
            throw error
        }
        try await fixture.close()
    }

    @Test func mutationAdapterReconcilesUnappliedIntentThroughRealSQLiteAndHelper() async throws {
        let fixture = try MonitoringSSHFixture()
        let launch = try fixture.launch()
        let registry = HolyHostLinkRegistry(launch: { _ in launch })
        let hosts = HolyHostLinkHostsAdapter(registry: registry)
        let databaseURL = fixture.folder.appendingPathComponent("adapter.sqlite3")
        let database = try HolyDatabase.openDurableWriter(at: databaseURL)
        defer { database.close() }
        try database.execute("CREATE TABLE app_state(key TEXT PRIMARY KEY, value_json TEXT NOT NULL, updated_at TEXT NOT NULL)")
        try database.execute("CREATE TABLE sessions(id TEXT PRIMARY KEY, launch_spec_json TEXT, archived_at TEXT, purge_pending_at TEXT)")
        let adapter = HolyHostLinkOperationsAdapter(databaseURL: databaseURL, registry: registry, hosts: hosts)
        do {
            let before = try await fixture.read(registry, owner: "adapter", journal: false)
            let identity = try #require(HolyHostLinkEvidence(route: fixture.route, observation: before).completePanes.first?.identity)
            let target = try await adapter.target(route: fixture.route,
                tmux: .init(socketName: fixture.socket, sessionName: "preserved", createIfMissing: false, observedIdentity: identity))
            let reused = try await registry.read(route: fixture.route, owner: "adapter", scopes: [fixture.socket],
                budgetMilliseconds: 5000, minimumInterval: HolyHostLinkRegistry.observationReuseInterval)
            #expect(reused.revision == before.revision)

            // Persist the state of an interrupted, never-applied original
            // request, then restart the production adapter's recovery path.
            let old = HolyHostLinkMutationIntent(id: UUID(), order: 1, route: fixture.route, kind: .metadata,
                arguments: target.merging(["title": Data("old".utf8).base64EncodedString(), "title_stamp": "100"]) { _, new in new }, state: .unknown)
            let key = try HolyHostLinkOperationsAdapter.key(route: fixture.route, kind: .metadata, target: target)
            let saved = try #require(String(data: JSONEncoder().encode(old), encoding: .utf8))
            try database.execute("INSERT INTO app_state VALUES (?, ?, ?)", bindings: [.text(key), .text(saved), .text("fixture")])
            let next = target.merging(["title": Data("recovered".utf8).base64EncodedString(), "title_stamp": "200"]) { _, new in new }
            let result = try await adapter.mutate(route: fixture.route,
                operation: .init(kind: .metadata, arguments: next, budgetMilliseconds: 5000), key: key)
            #expect(result.values["status"] == "applied")
            #expect(try fixture.tmux(["show-option", "-qv", "-t", "preserved", "@holy_title"]) == "recovered")
            let restarted = HolyHostLinkOperationsAdapter(databaseURL: databaseURL, registry: registry, hosts: hosts)
            let replay = try await restarted.mutate(route: fixture.route,
                operation: .init(kind: .metadata, arguments: next, budgetMilliseconds: 5000), key: key)
            #expect(replay.values == result.values)

            let sessionID = UUID(), spec = #"{"fixture":"persisted"}"#
            try database.execute("INSERT INTO sessions VALUES (?, ?, NULL, NULL)", bindings: [.text(sessionID.uuidString), .text(spec)])
            #expect(try adapter.persistedLaunchSpec(sessionID: sessionID) == Data(spec.utf8))
            try database.execute("UPDATE sessions SET archived_at = 'fixture'")
            #expect(try adapter.persistedLaunchSpec(sessionID: sessionID) == nil)
            #expect(try fixture.sshSessionCount() == 1)
        } catch {
            await registry.remove(route: fixture.route)
            try await fixture.close()
            throw error
        }
        await registry.remove(route: fixture.route)
        try await fixture.close()
    }
}
