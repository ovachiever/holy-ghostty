import Darwin
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import HolyHostLinkCore
#else
@testable import Ghostty
#endif

// The process suite serializes descriptor-accounting tests across both files.
extension HolyHostLinkProcessTests {
    @Test func detachedCreationUsesSharedSSHAndRecoveryReturnsTheOriginalIdentity() async throws {
        let fixture = try MonitoringSSHFixture()
        let launch = try fixture.launch()
        let registry = HolyHostLinkRegistry(launch: { _ in launch })
        do {
            _ = try await fixture.read(registry, owner: "create", journal: false)
            let context = try await registry.perform(route: fixture.route,
                operation: .init(kind: .sessionCreateContext, arguments: [:], budgetMilliseconds: 5_000))
            let args = ["socket": fixture.socket, "name": "typed-created", "uid": try context.require("uid"),
                        "host_boot_id": try context.require("host_boot_id"), "creation_id": UUID().uuidString,
                        "holy_session_id": UUID().uuidString]
            let payload: [String: Any] = ["runtime": "shell", "command": "sleep 600", "initial_input": "", "directory": fixture.folder.path,
                "title": "Typed created", "objective": "", "task_title": "", "task_source": "", "transport_target": "fixture",
                "note": "", "note_stamp": "", "journal_timeout_ms": "5000", "environment": ["HOME": fixture.folder.path]]
            let body = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            let operationID = UUID()
            let created = try await registry.perform(route: fixture.route, operation: .init(kind: .sessionCreate,
                arguments: args, budgetMilliseconds: 10_000, operationID: operationID, operationOrder: 1, body: body))
            #expect(created.values["status"] == "applied" && created.values["journal_issue"] == "")
            let census = try await fixture.read(registry, owner: "create", journal: false)
            let panes = try #require(census.snapshot).rows.map(HolyHostLinkPane.init)
            let createdPane = try #require(panes.first { $0["session_name"] == "typed-created" })
            #expect(createdPane.identity.sessionID == created.values["session_id"])
            #expect(createdPane["session_attached"] == "0" && createdPane["@holy_agent_state_owner_v1"] == "holy")
            let recovered = try await registry.perform(route: fixture.route, operation: .init(kind: .reconcile,
                arguments: args.merging(["original_op": "session.create", "original_operation_id": operationID.uuidString]) { _, new in new },
                budgetMilliseconds: 5_000, body: body))
            #expect(recovered.values == created.values)
            #expect(try fixture.sshSessionCount() == 1)
            let retired = try #require(await registry.remove(route: fixture.route))
            #expect(retired.started == retired.reaped && retired.openDescriptors == 0)
            #expect(try fixture.tmux(["display-message", "-p", "-t", "=typed-created:", "#{pane_dead}"]) == "0")
        } catch {
            await registry.remove(route: fixture.route)
            try await fixture.close()
            throw error
        }
        try await fixture.close()
    }

    @Test func typedReadsShareTheRealSSHLinkAndInventory() async throws {
        let fixture = try MonitoringSSHFixture()
        let launch = try fixture.launch()
        let registry = HolyHostLinkRegistry(launch: { _ in launch })
        do {
            _ = try await fixture.read(registry, owner: "operations-test", journal: false)
            let operation = HolyHostLinkOperation(kind: .workerPreflight,
                arguments: ["directory": fixture.folder.path], budgetMilliseconds: 15_000)
            async let first = registry.perform(route: fixture.route, operation: operation)
            async let second = registry.perform(route: fixture.route, operation: operation)
            async let census = fixture.read(registry, owner: "operations-test", journal: false)
            let replies = try await (first, second, census)
            #expect(try replies.0.require("exists") == "true")
            #expect(try replies.1.require("exists") == "true")
            #expect(replies.2.snapshot?.coverage[fixture.socket]?.isComplete == true)
            let missing = try await registry.perform(route: fixture.route, operation: .init(
                kind: .workerPreflight, arguments: ["directory": fixture.folder.appendingPathComponent("missing").path],
                budgetMilliseconds: 15_000))
            #expect(try missing.require("exists") == "false")
            #expect(try fixture.sshSessionCount() == 1)
            let ended = try #require(await registry.remove(route: fixture.route))
            #expect(ended.started == 1 && ended.reaped == 1 && ended.openDescriptors == 0)
            #expect(ended.requests == ended.completed + ended.failed)
        } catch {
            await registry.remove(route: fixture.route)
            try await fixture.close()
            throw error
        }
        try await fixture.close()
    }

    @Test func richInspectionAndVerifiedKillShareSSHAndPreserveOtherSessions() async throws {
        let fixture = try MonitoringSSHFixture()
        let launch = try fixture.launch()
        let registry = HolyHostLinkRegistry(launch: { _ in launch })
        do {
            _ = try fixture.tmux(["new-session", "-d", "-s", "typed-victim", "sleep 600"])
            let observation = try await fixture.read(registry, owner: "lifecycle", journal: false)
            let panes = try #require(observation.snapshot).rows.map(HolyHostLinkPane.init)
            let pane = try #require(panes.first { $0["session_name"] == "typed-victim" })
            let args = ["socket": fixture.socket, "server_epoch": pane.identity.serverEpoch,
                        "session_id": pane.identity.sessionID, "created": pane.identity.created, "uid": pane["socket_owner"]]
            let rich = try await registry.perform(route: fixture.route, operation: .init(
                kind: .sessionInspect, arguments: args, budgetMilliseconds: 5_000))
            #expect(try rich.require("stdout").hasPrefix("typed-victim\u{1F}"))
            let killed = try await registry.perform(route: fixture.route, operation: .init(
                kind: .sessionKill, arguments: args, budgetMilliseconds: 5_000, operationID: UUID(), operationOrder: 1))
            #expect(killed.values["outcome"] == "killed")
            let probe = try await registry.perform(route: fixture.route, operation: .init(
                kind: .sessionProbe, arguments: args, budgetMilliseconds: 5_000))
            #expect(probe.values["status"] == "absent")
            #expect(try fixture.tmux(["display-message", "-p", "-t", "=preserved:", "#{session_id}"]) == "$0")
            #expect(try fixture.sshSessionCount() == 1)
            let retired = try #require(await registry.remove(route: fixture.route))
            #expect(retired.started == 1 && retired.reaped == 1 && retired.openDescriptors == 0)
        } catch {
            await registry.remove(route: fixture.route)
            try await fixture.close()
            throw error
        }
        try await fixture.close()
    }

    @Test func actualBridgeManifestInstallsAndRemovesOverRealSSHWithoutTouchingTheHostedSession() async throws {
        let fixture = try MonitoringSSHFixture()
        let launch = try fixture.launch()
        let registry = HolyHostLinkRegistry(launch: { _ in launch })
        let settings = fixture.folder.appendingPathComponent(".claude/settings.json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"keep\":\"private fixture setting\"}".utf8).write(to: settings)
        do {
            _ = try await fixture.read(registry, owner: "bridge-test", journal: false)
            let home = try await registry.perform(route: fixture.route,
                operation: .init(kind: .bridgeHome, arguments: [:], budgetMilliseconds: 10_000))
            let path = try home.require("home")
            let helper = URL(fileURLWithPath: path).appendingPathComponent(".local/share/holy-ghostty/agent-state-hook.sh")
            let manifest = try JSONSerialization.jsonObject(with: HolyAgentStateBridge.remoteInstallationManifest(helperURL: helper))
            let args = ["expected_home": path, "uid": try home.require("uid"),
                        "host_boot_id": try home.require("host_boot_id"), "action_id": UUID().uuidString]
            func body(_ action: String) throws -> Data {
                try JSONSerialization.data(withJSONObject: ["action": action, "expectedHome": path, "manifest": manifest], options: [.sortedKeys])
            }
            let install = try await registry.perform(route: fixture.route, operation: .init(kind: .bridgeInstall,
                arguments: args, budgetMilliseconds: 20_000, operationID: UUID(), operationOrder: 1, body: body("install")))
            let installedText = try install.require("stdout")
            let installed = try #require(JSONSerialization.jsonObject(with: Data(installedText.utf8)) as? [String: Any])
            #expect(installed["state"] as? String == "installed")
            #expect(installed["manualTrust"] as? [String] == ["codex"])
            #expect(!installedText.contains("private fixture setting"))
            #expect(FileManager.default.isExecutableFile(atPath: helper.path))
            let removed = try await registry.perform(route: fixture.route, operation: .init(kind: .bridgeRemove,
                arguments: args, budgetMilliseconds: 20_000, operationID: UUID(), operationOrder: 2, body: body("remove")))
            #expect(try removed.require("status") == "applied")
            #expect(!FileManager.default.fileExists(atPath: helper.path))
            let remaining = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: String])
            #expect(remaining == ["keep": "private fixture setting"])
            #expect(try fixture.sshSessionCount() == 1)
            let ended = try #require(await registry.remove(route: fixture.route))
            #expect(ended.started == ended.reaped && ended.openDescriptors == 0)
            #expect(try fixture.tmux(["display-message", "-p", "-t", "preserved", "#{session_id}"]) == "$0")
        } catch {
            await registry.remove(route: fixture.route)
            try await fixture.close()
            throw error
        }
        try await fixture.close()
    }

    @Test func archiveBodiesAndRepliesCrossFramesOnTheRealSharedSSHLink() async throws {
        let fixture = try MonitoringSSHFixture()
        try fixture.prepareArchive()
        let launch = try fixture.launch()
        let registry = HolyHostLinkRegistry(launch: { _ in launch })
        do {
            _ = try await fixture.read(registry, owner: "archive-test", journal: false)
            let body = try JSONSerialization.data(withJSONObject: [
                "operation": "messages", "session_id": "fixture", "limit": 1, "offset": 0,
                "supported_schema_version": 1, "bundle_identifiers": ["org.holyghostty.app"],
                "text": String(repeating: "query data ' \n雪", count: 12_000),
            ])
            #expect(body.count > HolyHostLinkPolicy.production.frameBytes)
            async let query = registry.perform(route: fixture.route, operation: .init(
                kind: .archiveQuery, arguments: [:], budgetMilliseconds: 15_000, body: body))
            async let census = fixture.read(registry, owner: "archive-test", journal: false)
            let (reply, inventory) = try await (query, census)
            let raw = try reply.require("stdout")
            #expect(raw.utf8.count > HolyHostLinkPolicy.production.frameBytes)
            let page = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
            #expect(page["total"] as? Int == 1)
            #expect(inventory.snapshot?.coverage[fixture.socket]?.isComplete == true)
            #expect(try fixture.sshSessionCount() == 1)
            let ended = try #require(await registry.remove(route: fixture.route))
            #expect(ended.started == ended.reaped && ended.openDescriptors == 0)
            #expect(ended.requests == ended.completed + ended.failed)
        } catch {
            await registry.remove(route: fixture.route)
            try await fixture.close()
            throw error
        }
        try await fixture.close()
    }

    @Test func durableMetadataUsesRealSSHAndPreservesHostedSession() async throws {
        let fixture = try MonitoringSSHFixture()
        let launch = try fixture.launch()
        let registry = HolyHostLinkRegistry(launch: { _ in launch })
        let storage = try IntentFixture()
        let recovery = storage.recovery()
        do {
            let observation = try await fixture.read(registry, owner: "metadata-test", journal: false)
            let pane = try HolyHostLinkPane(#require(observation.snapshot?.rows.first))
            let operation = HolyHostLinkOperation(kind: .metadata, arguments: [
                "socket": pane.identity.socket, "server_epoch": pane.identity.serverEpoch,
                "session_id": pane.identity.sessionID, "created": pane.identity.created,
                "uid": pane["socket_owner"], "note": Data("literal ' $() 雪".utf8).base64EncodedString(),
                "note_stamp": "100",
            ], budgetMilliseconds: 10_000)
            let result = try await recovery.perform(key: "intent", route: fixture.route, operation: operation,
                dispatch: { intent, budget in
                    #expect(try storage.load("intent")?.state == .dispatched)
                    var request = operation
                    request.operationID = intent.id
                    request.operationOrder = intent.order
                    request.budgetMilliseconds = budget
                    return try await registry.perform(route: fixture.route, operation: request)
                }, reconcile: { _, _ in nil })
            #expect(result.values["status"] == "applied")
            #expect(try fixture.tmux(["show-option", "-v", "-t", pane.identity.sessionID, "@holy_note_v1"]) == operation.arguments["note"])
            let completed = try storage.load("intent")
            #expect(completed?.state == .completed)
            #expect(try fixture.sshSessionCount() == 1)
            let ended = try #require(await registry.remove(route: fixture.route))
            #expect(ended.started == ended.reaped && ended.openDescriptors == 0)
            #expect(try fixture.tmux(["display-message", "-p", "-t", pane.identity.sessionID, "#{session_id}"]) == pane.identity.sessionID)
        } catch {
            await registry.remove(route: fixture.route)
            try await fixture.close()
            throw error
        }
        try await fixture.close()
    }

    @Test func syncEvidenceSurvivesPartialScopesRenameReuseAndReconnect() async throws {
        let fixture = try MonitoringSSHFixture()
        var policy = HolyHostLinkPolicy.production
        policy.retryBaseSeconds = 0.05
        policy.retryMaxSeconds = 0.1
        let launch = try fixture.launch()
        let registry = HolyHostLinkRegistry(policy: policy, launch: { _ in launch })
        func census() async throws -> HolyHostLinkEvidence {
            try await .init(route: fixture.route, observation: fixture.read(registry, owner: "sync", journal: false))
        }
        do {
            let original = try await census()
            let identity = try #require(original.panes.first?.identity)
            #expect(await registry.isCurrent(original, scope: fixture.socket))
            _ = try await census()
            for _ in 0..<1000 { #expect(await registry.isCurrent(original, scope: fixture.socket)) }
            _ = try fixture.tmux(["rename-session", "-t", identity.sessionID, "renamed"])
            let renamed = try await census()
            #expect(renamed.presence(scope: fixture.socket, name: "preserved", expected: identity) == .present(identity))
            #expect(!(await registry.isCurrent(original, scope: fixture.socket)))

            let missing = "holy-p3-missing-" + UUID().uuidString
            let partial = try await HolyHostLinkEvidence(route: fixture.route, observation: registry.read(
                route: fixture.route, owner: "partial", scopes: [fixture.socket, missing], budgetMilliseconds: 1200))
            #expect(partial.completeScopes.contains(fixture.socket))
            #expect(!partial.completeScopes.contains(missing))
            #expect(partial.snapshot.coverage[missing]?.reason?.isEmpty == false)
            #expect(partial.presence(scope: fixture.socket, name: "renamed", expected: identity) == .present(identity))
            let preserved = UUID(), unknown = UUID()
            let actions = HolyConvergePlanner.plan(roster: [
                .init(sessionID: preserved, matchKey: "present", hostKey: fixture.socket, localProcessExited: true),
                .init(sessionID: unknown, matchKey: "missing", hostKey: missing, localProcessExited: true),
            ], discovered: [.init(matchKey: "present", hostKey: fixture.socket, attachedClientCount: 0)],
                reachableHostKeys: partial.completeScopes, protectedSessionIDs: [unknown])
            #expect(actions == [.repair(sessionID: preserved)])
            await registry.release(owner: "partial")

            // Keep this fixture's server alive to distinguish verified session
            // absence from the unavailability caused by stopping the server.
            _ = try fixture.tmux(["new-session", "-d", "-s", "keeper", "sleep 600"])
            _ = try fixture.tmux(["kill-session", "-t", identity.sessionID])
            let absent = try await census()
            #expect(absent.presence(scope: fixture.socket, name: "renamed", expected: identity) == .absent)
            _ = try fixture.tmux(["new-session", "-d", "-s", "renamed", "sleep 600"])
            let reused = try await census()
            #expect(reused.presence(scope: fixture.socket, name: "renamed", expected: identity) == .unknown("session_name_reused"))

            _ = try fixture.tmux(["kill-server"])
            let stopped = try await census()
            #expect(!stopped.completeScopes.contains(fixture.socket))
            if case .unknown = stopped.presence(scope: fixture.socket, name: "renamed", expected: identity) {} else {
                Issue.record("Stopped server authorized absence")
            }
            _ = try fixture.tmux(["-f", "/dev/null", "new-session", "-d", "-s", "renamed", "sleep 600"])
            let restarted = try await census()
            #expect(restarted.presence(scope: fixture.socket, name: "renamed", expected: identity) == .unknown("server_identity_changed"))
            let restartedIdentity = try #require(restarted.panes.first?.identity)
            #expect(restartedIdentity.sessionID == identity.sessionID)
            let running = try #require(await registry.metrics(route: fixture.route))
            #expect(running.started == 1)
            #expect(try fixture.sshSessionCount() == 1)
            #expect(kill(try #require(running.foregroundPID), SIGKILL) == 0)
            let recovered = try await fixture.eventually(registry) { $0.snapshot?.identity != restarted.snapshot.identity }
            #expect(!(await registry.isCurrent(restarted, scope: fixture.socket)))
            let fresh = try HolyHostLinkEvidence(route: fixture.route, observation: recovered)
            #expect(fresh.presence(scope: fixture.socket, name: "renamed", expected: restartedIdentity) == .present(restartedIdentity))
            let retired = try #require(await registry.remove(route: fixture.route))
            #expect(retired.started == 2 && retired.reaped == 2 && retired.openDescriptors == 0)
            #expect(retired.cleanExits == 1 && retired.signaledExits == 1)
            #expect(try fixture.sshSessionCount() == 2)
            print("P3 REAL SSH: partial/complete Sync, rename, absence, name reuse, stopped/restarted server with reused ID, lost link; 2 SSH sessions, MaxSessions=1, 0 retained descriptors")
        } catch {
            await registry.remove(route: fixture.route)
            try await fixture.close()
            throw error
        }
        try await fixture.close()
    }

    @Test func journalStatusRejectsInvalidCountersAndOverflowWithoutTrapping() throws {
        let healthy: [String: Any] = [
            "state": "healthy", "error": "", "last_success_ms": NSNull(), "lag_ms": 0,
            "pending_scopes": 0, "active_workers": 0, "retained_scopes": 0,
            "staged": 1, "completed": 1, "failed": 0, "coalesced": 0, "unsaved_departed": 0,
        ]
        #expect(try HolyHostLinkJournalStatus(healthy).lastSuccessAt == nil)
        var overflow = healthy
        for key in ["staged", "completed", "failed"] { overflow[key] = Int(1) << 62 }
        #expect(throws: HolyHostLinkWireError.self) { _ = try HolyHostLinkJournalStatus(overflow) }
        for invalid: Any in [true, -1, 1.5, Int.max, "1"] {
            var value = healthy
            value["staged"] = invalid
            #expect(throws: HolyHostLinkWireError.self) { _ = try HolyHostLinkJournalStatus(value) }
            value = healthy
            value["last_success_ms"] = invalid
            #expect(throws: HolyHostLinkWireError.self) { _ = try HolyHostLinkJournalStatus(value) }
        }
    }

    @Test func hostsAndRealProducerMonitoringShareSSHAndSurviveReconnectAndDetachedWrites() async throws {
        let fixture = try MonitoringSSHFixture()
        var policy = HolyHostLinkPolicy.production
        policy.retryBaseSeconds = 0.05
        policy.retryMaxSeconds = 0.1
        let launch = try fixture.launch()
        let first = HolyHostLinkRegistry(policy: policy, launch: { _ in launch })
        let second = HolyHostLinkRegistry(policy: policy, launch: { _ in launch })
        do {
            try fixture.prepareProducer()
            try await fixture.hook(["codex", "working", "user-prompt", "real-thread"])
            try await fixture.hook(["codex", "finished", "turn-finished", "turn-1", "real-thread"])
            try await fixture.hook(["codex", "needs-user", "permission", "real-thread"])
            let owner = try fixture.tmux(["display-message", "-p", "-t", "preserved", "#{@holy_hook_owner_v1}"])
            let fields = owner.components(separatedBy: "|")
            try #require(fields.count == 8)
            let panePID = try fixture.tmux(["display-message", "-p", "-t", "preserved", "#{pane_pid}"])
            #expect(fields[1] == "codex" && fields[4] == panePID && fields[5] == panePID && fields[7] == "real-thread")
            let original = try await fixture.read(first, owner: "hosts", journal: false)
            async let hosts = fixture.read(first, owner: "hosts", journal: false)
            async let monitor = fixture.read(first, owner: "monitor", journal: true)
            let (hostsValue, monitorValue) = try await (hosts, monitor)
            #expect(hostsValue.snapshot?.identity == monitorValue.snapshot?.identity)
            let firstPane = try HolyHostLinkPane(#require(original.snapshot?.rows.first))
            for _ in 0..<10 {
                let viewOne = try await fixture.read(first, owner: "monitor", journal: true)
                let viewTwo = try await fixture.read(second, owner: "monitor", journal: true)
                for value in [viewOne, viewTwo] {
                    let observation = try fixture.observation(value)
                    #expect(observation.envelope?.lifecycle == .needsUser)
                    #expect(observation.lastFinishedEnvelope?.lifecycle == .finished)
                    #expect(observation.lastUsedEnvelope?.reasonCode == "user-prompt")
                    #expect(observation.harnessIdentityEnvelope?.sessionID == "real-thread")
                    let question = try #require(observation.envelope)
                    let seen = try HolyAgentSeenState(wireValue: "v1|seen|\(question.occurredAtMilliseconds)|\(question.occurredAtMilliseconds + 1)")
                    #expect(!seen.acknowledgesNotification(for: question))
                }
            }
            #expect(try fixture.sshSessionCount() == 2)
            let before = try #require(await first.metrics(route: fixture.route))
            #expect(before.started == 1)
            await first.release(owner: "hosts")
            #expect(await first.metrics(route: fixture.route)?.started == 1)
            #expect(kill(try #require(before.foregroundPID), SIGKILL) == 0)
            let recovered = try await fixture.eventually(first) { $0.snapshot?.identity != original.snapshot?.identity }
            let recoveredPane = try HolyHostLinkPane(#require(recovered.snapshot?.rows.first))
            #expect(recoveredPane.identity == firstPane.identity)
            #expect(try fixture.observation(recovered).envelope?.lifecycle == .needsUser)
            let retiredFirst = try #require(await first.remove(route: fixture.route))
            let retiredSecond = try #require(await second.remove(route: fixture.route))
            #expect(retiredFirst.started == 2 && retiredFirst.reaped == 2 && retiredFirst.openDescriptors == 0)
            #expect(retiredFirst.cleanExits == 1 && retiredFirst.signaledExits == 1)
            #expect(retiredSecond.started == 1 && retiredSecond.cleanExits == 1 && retiredSecond.openDescriptors == 0)

            // The exact shipped hook generator continues persisting with both
            // viewers gone. Clear only the fixture register, then reattach.
            try await fixture.hook(["codex", "finished", "turn-finished", "turn-2", "real-thread"])
            #expect(try fixture.tmux(["display-message", "-p", "-t", "preserved", "#{@holy_hook_owner_v1}"]) == owner)
            let savedFinish = try fixture.tmux(["display-message", "-p", "-t", "preserved", "#{@holy_agent_last_finished_v1}"])
            _ = try fixture.tmux(["set-option", "-pq", "-t", "preserved", "@holy_agent_last_finished_v1", ""])
            let restored = try await fixture.eventually(first) { value in
                try fixture.observation(value).lastFinishedEnvelope?.wireValue == savedFinish
            }
            #expect(try fixture.observation(restored).lastUsedEnvelope?.sessionID == "real-thread")
            let finalCounts = try #require(await first.remove(route: fixture.route))
            #expect(finalCounts.started == 1 && finalCounts.cleanExits == 1 && finalCounts.openDescriptors == 0)
            #expect(try fixture.sshSessionCount() == 4)
            #expect(!FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("Library/Application Support/org.holyghostty.app/HolyGhostty/holy-ghostty.sqlite3").path))
            print("P2 REAL SSH: Hosts + monitor, 2 real viewers, 10 paired reads, real producer hooks, reconnect + detached restore; 4 total SSH sessions, MaxSessions=1; preserved \(firstPane.identity.sessionID)")
        } catch {
            await first.remove(route: fixture.route)
            await second.remove(route: fixture.route)
            try await fixture.close()
            throw error
        }
        try await fixture.close()
    }

    @Test func framedRegistersMatchLegacySemanticsAndKeepLiteralNames() throws {
        let endpoint = HolyTmuxAgentStateEndpoint(hostID: UUID(), hostLabel: "fixture", location: .remote(sshDestination: "fixture"), socketName: "fixture")
        let stamp = Date(timeIntervalSince1970: 200)
        let current = "v1|codex|needs-user|100|question|thread|permission"
        let finished = "v1|codex|finished|90|finish|thread|turn-finished"
        let used = "v1|codex|working|80|prompt|thread|user-prompt"
        let fields = ["literal", "%0", current, finished, used, "v1|seen|90|101", "0", "codex", "100", "v1|codex|watching|300000|token", "v1|codex|idle|80|identity|thread|identity"]
        let legacy = try HolyAgentStateParser.parse(stdout: fields.joined(separator: "\u{1F}"), endpoint: endpoint, observedAt: stamp)
        let keys = ["session_name", "pane_id", "@holy_agent_state_v1", "@holy_agent_last_finished_v1", "@holy_agent_last_used_v1", "@holy_seen_v1", "pane_dead", "pane_current_command", "window_activity", "@holy_watcher_v1", "@holy_harness_identity_v1"]
        var row = Dictionary(uniqueKeysWithValues: zip(keys, fields))
        row.merge(["socket_id": "fixture", "server_epoch": String(repeating: "a", count: 64), "session_id": "$0", "session_created": "1", "window_id": "@0", "socket_path": "/fixture", "socket_owner": String(getuid()), "session_attached": "0", "session_windows": "1"]) { old, _ in old }
        func parse(_ value: [String: String]) throws -> [HolyTmuxAgentStateObservationKey: HolyTmuxAgentStateObservation] {
            let pane = try HolyHostLinkPane(JSONEncoder().encode(value))
            return try HolyAgentStateParser.parse(panes: [pane], endpoint: endpoint, observedAt: stamp)
        }
        #expect(try parse(row) == legacy)
        row["session_name"] = "name\nwith\tseparators\u{1F}雪"
        #expect(try parse(row).values.first?.key.sessionName == row["session_name"])
        row["@holy_agent_state_v1"] = nil
        #expect(throws: HolyTmuxAgentStateMonitorFailure.self) { _ = try parse(row) }
    }
}

final class MonitoringSSHFixture: @unchecked Sendable {
    let route: String
    let process: Process
    let input: Pipe
    let folder: URL
    let socket: String
    let config: String
    let log: String
    let tmuxPath: String

    init() throws {
        process = Process()
        input = Pipe()
        try #require(fcntl(input.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0)
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-B", URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("ssh_fixture.py").path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.standardError
        try process.run()
        try input.fileHandleForReading.close()
        try output.fileHandleForWriting.close()
        var line = Data()
        while let byte = try output.fileHandleForReading.read(upToCount: 1), !byte.isEmpty {
            if byte == Data([10]) { break }
            line.append(byte)
        }
        try output.fileHandleForReading.close()
        let manifest = try #require(JSONSerialization.jsonObject(with: line) as? [String: Any])
        route = try #require(manifest["route"] as? String)
        config = try #require(manifest["config"] as? String)
        socket = try #require(manifest["socket"] as? String)
        log = try #require(manifest["log"] as? String)
        folder = URL(fileURLWithPath: try #require(manifest["folder"] as? String))
        tmuxPath = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/tmux") ? "/opt/homebrew/bin/tmux" : "/usr/local/bin/tmux"
        _ = try tmux(["set-option", "-t", "preserved", "@holy_runtime", "codex"])
        try HolyAgentStateBridge.helperScript.write(to: folder.appendingPathComponent("producer.sh"), atomically: true, encoding: .utf8)
    }

    func launch() throws -> HolyHostLinkLaunch {
        let production = try HolyHostLinkLaunch.ssh(destination: route)
        return .init(executable: production.executable, arguments: ["-F", config] + production.arguments,
                     source: production.source, digest: production.digest)
    }

    func read(_ registry: HolyHostLinkRegistry, owner: String, journal: Bool) async throws -> HolyHostLinkObservation {
        try await registry.read(route: route, owner: owner, scopes: [socket], budgetMilliseconds: 1200,
                                journalTimeoutMilliseconds: journal ? Int(HolyDatabaseSchema.busyTimeoutMilliseconds) : nil)
    }

    func eventually(_ registry: HolyHostLinkRegistry, predicate: (HolyHostLinkObservation) throws -> Bool) async throws -> HolyHostLinkObservation {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        var last = "No observation"
        while ContinuousClock.now < deadline {
            do {
                let value = try await read(registry, owner: "monitor", journal: true)
                if try predicate(value) { return value }
                last = "state=\(value.state), journal=\(String(describing: value.journal)), identity=\(String(describing: value.snapshot?.identity))"
                if let row = value.snapshot?.rows.first { last += ", row=" + (String(data: row, encoding: .utf8) ?? "Invalid UTF-8") }
            } catch { last = String(describing: error) }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw HolyHostLinkFailure(code: "monitor_recovery_timeout", stage: "test", evidence: last)
    }

    func observation(_ value: HolyHostLinkObservation) throws -> HolyTmuxAgentStateObservation {
        let snapshot = try #require(value.snapshot)
        #expect(snapshot.coverage[socket]?.isComplete == true)
        let endpoint = HolyTmuxAgentStateEndpoint(hostID: UUID(), hostLabel: "fixture", location: .remote(sshDestination: route), socketName: socket)
        let observedAt = try #require(value.observedAt)
        return try #require(HolyAgentStateParser.parse(panes: snapshot.rows.map(HolyHostLinkPane.init), endpoint: endpoint,
                                                      observedAt: observedAt).values.first)
    }

    func sshSessionCount() throws -> Int {
        try String(contentsOfFile: log, encoding: .utf8).components(separatedBy: "Starting session: command").count - 1
    }

    func tmux(_ arguments: [String]) throws -> String { try run(tmuxPath, ["-L", socket] + arguments) }

    /// Match the native producer fixture used by HolyHostStateTestFixture:
    /// a compiled provider-named parent supplies real pane/terminal ancestry.
    /// This exercises the shipped hook, not an actual model-provider session.
    func prepareProducer() throws {
        let native = folder.appendingPathComponent("codex")
        let source = native.appendingPathExtension("c")
        try """
        #include <unistd.h>
        #include <sys/wait.h>
        #include <errno.h>
        int main(int argc, char **argv) {
            if (argc < 2) return 64;
            pid_t child = fork();
            if (child < 0) return 71;
            if (child == 0) { argv[0] = "/bin/sh"; execv(argv[0], argv); _exit(127); }
            int status;
            while (waitpid(child, &status, 0) < 0) { if (errno != EINTR) return 71; }
            return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
        }
        """.write(to: source, atomically: true, encoding: .utf8)
        _ = try run("/usr/bin/cc", [source.path, "-o", native.path])
        let command = ["/usr/bin/env", "HOLY_HOST_STATE_DATABASE=" + folder.appendingPathComponent("host.sqlite3").path,
                       "HOLY_AGENT_STATE_TTY=" + folder.appendingPathComponent("osc").path, native.path, "-s"]
            .map(HolyHostStateMirror.quote).joined(separator: " ")
        _ = try tmux(["respawn-pane", "-k", "-t", "preserved", "exec " + command])
    }

    func hook(_ arguments: [String]) async throws {
        let request = folder.appendingPathComponent(UUID().uuidString)
        let status = request.appendingPathExtension("status")
        let output = request.appendingPathExtension("output")
        let quote = HolyHostStateMirror.quote
        let command = (["/bin/sh", folder.appendingPathComponent("producer.sh").path] + arguments)
            .map(quote).joined(separator: " ")
        try """
        \(command) < /dev/null > \(quote(output.path)) 2>&1
        printf '%s' $? > \(quote(status.path + ".tmp"))
        mv \(quote(status.path + ".tmp")) \(quote(status.path))
        """.write(to: request, atomically: true, encoding: .utf8)
        // Keep the same native parent alive across every event and detach.
        // Send only the script path, below the terminal's input-line limit.
        _ = try tmux(["send-keys", "-t", "preserved", "-l", "/bin/sh " + quote(request.path)])
        _ = try tmux(["send-keys", "-t", "preserved", "Enter"])
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !FileManager.default.fileExists(atPath: status.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let evidence = (try? String(contentsOf: output, encoding: .utf8)) ?? "No producer output"
        guard FileManager.default.fileExists(atPath: status.path) else {
            throw HolyHostLinkFailure(code: "producer_fixture_timeout", stage: "test", evidence: evidence)
        }
        guard try String(contentsOf: status, encoding: .utf8) == "0" else {
            throw HolyHostLinkFailure(code: "producer_fixture_failed", stage: "test", evidence: evidence)
        }
    }

    func prepareArchive() throws {
        let database = folder.appendingPathComponent("Library/Application Support/org.holyghostty.app/HolyGhostty/holy-archive.sqlite3")
        try FileManager.default.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try run("/usr/bin/sqlite3", [database.path, """
            CREATE TABLE archive_messages(id TEXT, session_id TEXT, role TEXT, content TEXT, timestamp REAL, sequence INTEGER);
            INSERT INTO archive_messages VALUES('one', 'fixture', 'assistant', hex(randomblob(65536)), NULL, 0);
            PRAGMA user_version=1;
            """])
    }

    private func run(_ executable: String, _ arguments: [String]) throws -> String {
        let child = Process(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: executable)
        child.arguments = arguments
        var env = ProcessInfo.processInfo.environment.filter { !["TMUX", "TMUX_PANE", "TMUX_TMPDIR"].contains($0.key) }
        env["HOLY_HOST_STATE_DATABASE"] = folder.appendingPathComponent("host.sqlite3").path
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        child.environment = env
        child.standardOutput = output
        child.standardError = output
        try child.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        let text = try #require(String(data: bytes, encoding: .utf8))
        guard child.terminationStatus == 0 else { throw HolyHostLinkFailure(code: "producer_fixture_failed", stage: "test", evidence: text) }
        return text.trimmingCharacters(in: .newlines)
    }

    func close() async throws {
        try input.fileHandleForWriting.write(contentsOf: Data("stop\n".utf8))
        try input.fileHandleForWriting.close()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while process.isRunning && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        #expect(!process.isRunning && process.terminationStatus == 0)
    }
}
