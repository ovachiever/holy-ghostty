import Foundation
import Testing
@testable import Ghostty

struct HolyMannaBoardActionsTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOLY_MANNA_CANDIDATE_AGENT_DO"] != nil))
    func authenticatedGUICompletesAgainstTheCandidateCLI() async throws {
        let fixture = try await MannaOperatorCandidateFixture()
        let client = HolyMannaBoardClient(identityStore: fixture.identityStore,
            locateBinary: { fixture.binary }, runner: { invocation, timeout in
                try await fixture.run(invocation, timeout: timeout)
            })
        for kind in ["open", "[FIELD CHECK]", "dead", "gone"] {
            let id = try await fixture.create(kind)
            if kind == "dead" || kind == "gone" {
                let claim = try await fixture.command(["manna", "claim", id], environment: [
                    "MANNA_SESSION_ID": "codex-exited-\(kind)", "MANNA_SESSION_TOKEN": String(repeating: "b", count: 64),
                ])
                #expect(claim.exitCode == 0, Comment(rawValue: claim.stdout + claim.stderr))
            }
            let receipts = try await client.perform(.done(id), in: .init(boardRoot: fixture.root.path, remoteHost: nil))
            #expect(receipts.count == 1)
            #expect(receipts.first?.output.contains("authority: operator") == true)
            let row = try await fixture.command(["manna", "show", id, "--json"])
            let payload = try #require(JSONSerialization.jsonObject(with: Data(row.stdout.utf8)) as? [String: Any])
            #expect((payload["issue"] as? [String: Any])?["status"] as? String == "done")
        }
        let unborn = try await fixture.command(["rev-parse", "--verify", "HEAD"], executable: "/usr/bin/git")
        #expect(unborn.exitCode != 0, "These completions must have no commit evidence")
        let id = try await fixture.create("forgery refusal")
        let identity = try await fixture.identityStore.identity()
        for marker in ["CODEX_THREAD_ID", "CLAUDE_SESSION_ID", "ANTIGRAVITY_CONVERSATION_ID", "OPENCODE_SESSION_ID"] {
            let refused = try await fixture.command(["manna", "done", id], environment:
                identity.environment.merging(["MANNA_OPERATOR": "holy-gui", marker: ""]) { _, new in new })
            #expect(refused.exitCode != 0, "Even an empty \(marker) must refuse")
        }
        let row = try await fixture.command(["manna", "show", id, "--json"])
        #expect(row.stdout.contains("\"status\":\"open\""))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOLY_MANNA_CANDIDATE_AGENT_DO"] != nil))
    func authenticatedHostLinkCompletesAgainstTheCandidateCLI() async throws {
        let fixture = try await MannaOperatorCandidateFixture()
        let sourceRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let result = try await fixture.command(["-m", "unittest", "test_board_archive.BoardOperatorCandidateTests"],
            executable: "/opt/homebrew/bin/python3", environment: [
                "PYTHONPATH": sourceRoot.appendingPathComponent("macos/Tests/HostLink").path,
                "HOLY_MANNA_CANDIDATE_AGENT_DO": fixture.binary,
            ], timeout: 120)
        #expect(result.exitCode == 0, Comment(rawValue: result.stdout + result.stderr))
    }

    @Test @MainActor func operatorDoneVisibilityUsesStatusOwnershipLivenessAndLandedEvidence() async throws {
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        fixture.store.present(context: WarPlanFixtures.context)
        try await fixture.loaded()
        try await fixture.eventually { fixture.store.actorID != nil }
        let owner = try #require(fixture.store.actorID)
        let cases: [(String, [String: Any], Bool)] = [
            ("open", [:], true),
            ("blocked", ["status": "blocked"], true),
            ("operator field check", ["title": "[FIELD CHECK] Verify release", "dispatch": ["actor": "operator"]], true),
            ("owned", ["status": "in_progress", "claimed_by": owner], true),
            ("dead claimant", operatorCompletionFields("dead"), true),
            ("gone claimant", operatorCompletionFields("gone"), true),
            ("landed live claimant", operatorCompletionFields("landed"), true),
            ("live claimant", operatorCompletionFields("live"), false),
            ("unknown claimant liveness", ["status": "in_progress", "claimed_by": "codex-peer"], false),
            ("no owner", ["status": "in_progress"], false),
            ("finished", ["status": "done"], false),
            ("dream", ["kind": "dream"], false),
            ("unknown kind", ["kind": "unknown"], false),
        ]
        for (label, fields, expected) in cases {
            let row = itemJSON().merging(fields) { _, replacement in replacement }
            let item = try JSONDecoder().decode(HolyMannaBoardItem.self, from: JSONSerialization.data(withJSONObject: row))
            let actions = fixture.store.availableMutations(for: item)
            #expect(actions.contains(.done(item.id)) == expected, "\(label)")
            #expect(actions.contains(.abandon(item.id)) == (label == "owned"), "\(label)")
        }
        // A missing GUI identity and a missing claimant do not form ownership.
        let unprepared = makeStore(calls: ActionCalls())
        #expect(unprepared.availableMutations(for: try item(status: "in_progress")).isEmpty)
    }

    @Test @MainActor func operatorDoneRequiresKnownCompleteTrackChildren() throws {
        let store = makeStore(calls: ActionCalls())
        let cases: [([String: Any], Bool)] = [
            (["total": 2, "done": 2], true),
            (["total": 0, "done": 0], false),
            (["total": 2, "done": 1], false),
            (["total": 2], false),
            (["done": 2], false),
            ([:], false),
            (["total": "2", "done": "2"], false),
        ]
        for (children, expected) in cases {
            let row = try track(overriding: ["children": children])
            #expect(store.availableMutations(for: row).contains(.done(row.id)) == expected)
        }
        let missing = try track(overriding: ["children": NSNull()])
        #expect(!store.availableMutations(for: missing).contains(.done(missing.id)))
        let done = try track(overriding: ["status": "done", "children": ["total": 2, "done": 2]])
        #expect(!store.availableMutations(for: done).contains(.done(done.id)))
    }

    @Test(arguments: ["open", "blocked", "field-check", "dead", "gone", "landed"])
    @MainActor func operatorDoneExecutesOnlyAfterConfirmationAndRefreshes(kind: String) async throws {
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        let fields = operatorCompletionFields(kind)
        await fixture.replies.set(try operatorCompletionState(fields))
        let store = fixture.store
        store.present(context: WarPlanFixtures.context)
        try await fixture.loaded()
        try await fixture.eventually { store.actorID != nil }
        let id = WarPlanFixtures.IDs.interface
        let item = try #require(store.state?.item(id: id))
        #expect(store.availableMutations(for: item).contains(.done(id)))

        store.requestMutation(.done(id))
        #expect(store.pendingMutation == .done(id))
        #expect(await fixture.replies.mutations.isEmpty)
        store.pendingMutation = nil
        #expect(await fixture.replies.mutations.isEmpty)
        store.requestMutation(.done(id))
        #expect(store.pendingMutationDetail?.contains("manna done \(id)") == true)
        #expect(store.pendingMutationDetail?.contains("live worker") == (kind == "landed"))

        await fixture.replies.set(try operatorCompletionState(fields.merging(["status": "done"]) { _, new in new }))
        let reads = fixture.readCount
        store.confirmPendingMutation()
        try await fixture.eventually { !store.isMutating && store.mutationMessage != nil }
        try await fixture.reads(atLeast: reads + 1)
        let invocations = await fixture.replies.mutations
        #expect(invocations.count == 1)
        let invocation = try #require(invocations.first)
        #expect(invocation.arguments == ["manna", "done", id])
        #expect(invocation.environment["MANNA_SESSION_ID"] == store.actorID)
        #expect(invocation.environment["MANNA_SESSION_ID"]?.hasPrefix("holy-") == true)
        #expect(invocation.environment["MANNA_SESSION_TOKEN"] != nil)
        #expect(store.state?.item(id: id)?.status == "done")
        #expect(fixture.launched.isEmpty)
    }

    @Test @MainActor func inboxLandedCloseRunsDirectDoneWithoutClaimingTheExitedWorkersItem() async throws {
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        let id = WarPlanFixtures.IDs.interface
        await fixture.replies.set(try operatorCompletionState(operatorCompletionFields("dead"), landedAsk: true))
        let store = fixture.store
        store.present(context: WarPlanFixtures.context)
        try await fixture.loaded()
        let ask = try #require(store.state?.asks.first { $0.itemID == id && $0.verb == "close" })
        let action = try #require(ask.action)
        #expect(action == .close(id))
        store.requestMutation(action)
        #expect(store.pendingMutation == action)
        let detail = try #require(store.pendingMutationDetail)
        #expect(!detail.contains("manna claim"))
        #expect(await fixture.replies.mutations.isEmpty)
        store.confirmPendingMutation()
        try await fixture.eventually { store.mutationMessage != nil }
        #expect(await fixture.replies.mutations.map(\.arguments) == [["manna", "done", id]])
    }

    @Test @MainActor func cliCompletionRefusalStaysVisibleWithoutAClaimRetryOrSuccessMessage() async throws {
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let id = WarPlanFixtures.IDs.interface
        let reason = "Cannot complete issue with status 'open', must be 'in_progress'"
        await fixture.replies.refuseMutation(reason)
        store.present(context: WarPlanFixtures.context)
        try await fixture.loaded()
        let reads = fixture.readCount
        store.requestMutation(.done(id))
        store.confirmPendingMutation()
        try await fixture.eventually { store.mutationFailure != nil }
        try await fixture.reads(atLeast: reads + 1)
        #expect(store.mutationFailure?.contains(reason) == true)
        #expect(store.mutationMessage == nil && !store.isMutating)
        #expect(store.state?.item(id: id)?.status == "open")
        #expect(await fixture.replies.mutations.map(\.arguments) == [["manna", "done", id]])
    }

    @Test @MainActor func liveWorkerClaimChangesRefuseOrRequireANewNamedConfirmation() async throws {
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let id = WarPlanFixtures.IDs.interface
        store.present(context: WarPlanFixtures.context)
        try await fixture.loaded()
        store.requestMutation(.done(id))
        await fixture.replies.set(try operatorCompletionState(operatorCompletionFields("live")))
        store.requestStateRefresh(force: true)
        try await fixture.loaded()
        store.confirmPendingMutation()
        #expect(store.pendingMutation == nil && store.mutationFailure != nil)
        #expect(await fixture.replies.mutations.isEmpty)

        await fixture.replies.set(try operatorCompletionState(operatorCompletionFields("gone")))
        store.requestStateRefresh(force: true)
        try await fixture.loaded()
        store.requestMutation(.done(id))
        await fixture.replies.set(try operatorCompletionState(operatorCompletionFields("landed")))
        store.requestStateRefresh(force: true)
        try await fixture.loaded()
        store.confirmPendingMutation()
        #expect(store.pendingMutation == .done(id))
        #expect(store.pendingMutationDetail?.contains("Currently claimed by live worker Codex peer. Mark \(id) done anyway?") == true)
        #expect(await fixture.replies.mutations.isEmpty)
        store.confirmPendingMutation()
        try await fixture.eventually { store.mutationMessage != nil }
        #expect(await fixture.replies.mutations.map(\.arguments) == [["manna", "done", id]])
    }

    @Test @MainActor func workerPickerOffersEachRuntimeAndOnlyItsSupportedLevels() {
        #expect(HolyMannaWorkerProfile.runtimes == [.codex, .claude, .antigravity])
        let store = makeStore(calls: ActionCalls())
        for runtime in HolyMannaWorkerProfile.runtimes {
            store.workerRuntime = runtime
            let levels = runtime == .antigravity
                ? ["low", "med", "high", "xhigh"]
                : ["low", "med", "high", "xhigh", "max"]
            #expect(store.workerLevels.map(\.rawValue) == levels)
            #expect(store.workerLevel == (runtime == .antigravity ? .high : .max))
            #expect(HolyMannaWorkerProfile(runtime: runtime).level == store.workerLevel)
        }
    }

    @Test @MainActor func workerLevelsPersistIndependentlyAcrossSwitchesAndStoreRecreation() {
        let defaults = ActionWorkerDefaults()
        let store = makeStore(calls: ActionCalls(), workerDefaults: defaults)
        store.workerRuntime = .codex
        store.workerLevel = .max
        store.workerModel = "codex-model"
        store.workerRuntime = .antigravity
        #expect(store.workerLevel == .high)
        #expect(store.workerModel.isEmpty)
        store.workerLevel = .med
        store.workerModel = "agy-model"
        store.workerRuntime = .claude
        store.workerLevel = .low
        store.workerRuntime = .codex
        #expect(store.workerLevel == .max)
        #expect(store.workerModel == "codex-model")
        store.workerRuntime = .antigravity
        #expect(store.workerLevel == .med)
        #expect(store.workerModel == "agy-model")
        store.workerLevel = .high
        #expect(defaults.string(forKey: "holy.board.worker.codex.level") == "max")
        #expect(defaults.string(forKey: "holy.board.worker.antigravity.level") == "high")
        #expect(defaults.string(forKey: "holy.board.worker.claude.level") == "low")

        let reopened = makeStore(calls: ActionCalls(), workerDefaults: defaults)
        #expect(reopened.workerRuntime == .antigravity)
        #expect(reopened.workerLevel == .high)
        reopened.workerRuntime = .codex
        #expect(reopened.workerLevel == .max)
        reopened.workerRuntime = .claude
        #expect(reopened.workerLevel == .low)
    }

    @Test @MainActor func antigravityClampsMaxToXhighWhilePreservingExplicitXhigh() {
        let defaults = ActionWorkerDefaults()
        defaults.set(HolyMannaWorkerLevel.max.rawValue, forKey: "holy.board.worker.antigravity.level")
        let store = makeStore(calls: ActionCalls(), workerDefaults: defaults)
        store.workerLevel = .max
        store.workerRuntime = .antigravity
        #expect(store.workerLevel == .xhigh)
        #expect(defaults.string(forKey: "holy.board.worker.antigravity.level") == "xhigh")
        store.workerLevel = .xhigh
        #expect(store.workerLevel == .xhigh)
        #expect(defaults.string(forKey: "holy.board.worker.antigravity.level") == "xhigh")
        store.workerLevel = .max
        #expect(store.workerLevel == .xhigh)
        store.workerRuntime = .codex
        #expect(store.workerLevel == .max)

        defaults.set("antigravity", forKey: "holy.board.worker.runtime")
        defaults.set(HolyMannaWorkerLevel.max.rawValue, forKey: "holy.board.worker.antigravity.level")
        let reopened = makeStore(calls: ActionCalls(), workerDefaults: defaults)
        #expect(reopened.workerLevel == .xhigh)
        #expect(HolyMannaWorkerProfile(runtime: .antigravity, level: .xhigh).level == .xhigh)
        #expect(HolyMannaWorkerProfile(runtime: .antigravity, level: .max).level == .xhigh)
    }

    @Test @MainActor func invalidSavedWorkerLevelUsesRuntimeDefault() {
        let defaults = ActionWorkerDefaults()
        for runtime in HolyMannaWorkerProfile.runtimes {
            defaults.set(runtime.rawValue, forKey: "holy.board.worker.runtime")
            defaults.set("unsupported", forKey: "holy.board.worker.\(runtime.rawValue).level")
            let store = makeStore(calls: ActionCalls(), workerDefaults: defaults)
            #expect(store.workerLevel == (runtime == .antigravity ? .high : .max))
        }
    }

    @Test func antigravityUsesNativeArgumentsAndExactAssignmentMetadata() throws {
        for host in [String?.none, "remote-fixture"] {
            var board = context
            board.remoteHost = host
            let request = HolyMannaWorkerDispatch(item: try item(), context: board,
                profile: .init(runtime: .antigravity, model: "native-model", level: .med))
            let spec = try request.fixtureLaunchSpec(executablePath: "/host/.local/bin/agy")
            #expect(spec.runtime == .antigravity)
            #expect(spec.note == "mn-123456")
            #expect(spec.workingDirectory == board.boardRoot! + "/.dev/worktrees/manna-mn-123456")
            #expect(spec.transport.sshDestination == host)
            let command = try #require(spec.command)
            #expect(command.hasPrefix("'/host/.local/bin/agy' '--model' 'native-model' '--effort' 'medium' '--prompt-interactive'"))
            #expect(!command.contains("'--no-daemon'"))
            #expect(!command.contains("model_reasoning_effort"))
            #expect(command.contains("First run: agent-do manna claim mn-123456"))
            // agent-do mn-77b683 keeps the root conversation's identity across
            // subagent hooks, so the brief no longer forbids subagents.
            #expect(!request.fixtureBrief.contains("subagents"))
            #expect(spec.initialInput == nil)
        }
    }

    @Test(arguments: [HolySessionRuntime.codex, .claude]) @MainActor
    func workerIntelligenceDefaultsToMax(runtime: HolySessionRuntime) {
        #expect(HolyMannaWorkerProfile(runtime: runtime).level == .max)
        let store = makeStore(calls: ActionCalls())
        store.workerRuntime = runtime
        #expect(store.workerLevel == .max)
        #expect(HolyMannaWorkerLevel.allCases.map(\.rawValue) == ["low", "med", "high", "xhigh", "max"])
    }

    // Exact dispatch-host receipts: Codex 0.154.0, Claude Code 2.1.272 (mn-d9e12d).
    @Test @MainActor func antigravityConfirmationCapturesClampedLevelBeforeRuntimeChanges() async throws {
        let store = makeStore(calls: ActionCalls(), launcher: { _ in UUID() })
        defer { store.dismiss() }
        store.workerRuntime = .antigravity
        store.workerLevel = .max
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        store.requestWorker(try item())
        store.workerRuntime = .codex
        let request = try #require(store.pendingDispatch)
        #expect(request.profile.runtime == .antigravity)
        #expect(request.profile.level == .xhigh)
        #expect(request.confirmation.contains("worker (intelligence xhigh)"))
        #expect(try request.fixtureLaunchSpec(executablePath: "/host/.local/bin/agy").command?
            .contains("'--effort' 'xhigh' '--prompt-interactive'") == true)
    }

    @Test(arguments: [HolySessionRuntime.codex, .claude]) @MainActor
    func confirmationFreezesSelectedWorkerProfile(runtime: HolySessionRuntime) async throws {
        var launched: HolySessionLaunchSpec?
        let store = makeStore(calls: ActionCalls(), launcher: { launched = $0; return UUID() })
        store.workerRuntime = runtime
        let previousModel = store.workerModel
        defer { store.workerModel = previousModel; store.dismiss() }
        store.workerLevel = .xhigh
        store.workerModel = "explicit-model"
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        store.requestWorker(try item())
        #expect(store.pendingDispatch?.profile == .init(runtime: runtime, model: "explicit-model", level: .xhigh))
        store.workerLevel = .low
        store.workerModel = "later-model"
        store.confirmWorker()
        try await eventually { !store.isDispatching }
        let command = try #require(launched?.command)
        #expect(command.contains("'--model' 'explicit-model'"))
        #expect(command.contains(runtime == .codex ? "'-c' 'model_reasoning_effort=\"xhigh\"'" : "'--effort' 'xhigh'"))
        #expect(!command.contains("later-model"))
    }

    @Test(arguments: HolyMannaWorkerProfile.runtimes, HolyMannaWorkerLevel.allCases)
    func workerLevelsPreserveRefusalGates(runtime: HolySessionRuntime, level: HolyMannaWorkerLevel) throws {
        let profile = HolyMannaWorkerProfile(runtime: runtime, level: level)
        let invalidFields: [[String: Any]] = [
            ["kind": "dream"], ["claimed_by": "codex-owner"], ["status": "done"], ["effective": "blocked"],
            ["prompt": NSNull()], ["handoff_exists": false], ["handoff_digest": NSNull()]
        ]
        for fields in invalidFields {
            let row = itemJSON().merging(fields) { _, replacement in replacement }
            let invalid = try JSONDecoder().decode(HolyMannaBoardItem.self, from: JSONSerialization.data(withJSONObject: row))
            #expect(HolyMannaWorkerDispatch.refusal(for: invalid, context: context) != nil)
            let request = HolyMannaWorkerDispatch(item: invalid, context: context, profile: profile)
            #expect(throws: (any Error).self) { try request.fixtureLaunchSpec(executablePath: "/synthetic/\(runtime.rawValue)") }
        }
        for root in [nil, "relative/board", "/board\u{0}"] as [String?] {
            let invalidContext = HolyMannaBoardContext(boardRoot: root, remoteHost: nil)
            let request = HolyMannaWorkerDispatch(item: try item(), context: invalidContext, profile: profile)
            #expect(throws: (any Error).self) { try request.fixtureLaunchSpec(executablePath: "/synthetic/\(runtime.rawValue)") }
        }
    }

    @Test(arguments: [HolySessionRuntime.codex, .claude])
    func runtimeLookupIsSharedAndScopedToExecutionHost(runtime: HolySessionRuntime) async throws {
        let calls = ActionCalls()
        let resolver = HolyMannaWorkerExecutableResolver { runtime, host in
            await calls.record("\(host ?? "local")/\(runtime.rawValue)")
            try await Task.sleep(for: .milliseconds(40))
            return "/\(host ?? "local")/bin/\(runtime.rawValue)"
        }
        try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<16 {
                group.addTask { try await resolver.binaryPath(runtime: runtime, remoteHost: nil) }
            }
            for try await path in group { #expect(path == "/local/bin/\(runtime.rawValue)") }
        }
        #expect(try await resolver.binaryPath(runtime: runtime, remoteHost: "builder") == "/builder/bin/\(runtime.rawValue)")
        #expect(try await resolver.binaryPath(runtime: runtime, remoteHost: nil) == "/local/bin/\(runtime.rawValue)")
        #expect(await calls.values.count == 2)
    }

    @Test(arguments: [HolySessionRuntime.codex, .claude]) @MainActor
    func missingRuntimeRefusesBeforeSpawnOrClaim(runtime: HolySessionRuntime) async throws {
        let calls = ActionCalls()
        let probes = ActionCalls()
        var spawns = 0
        let resolver = HolyMannaWorkerExecutableResolver { runtime, _ in
            await probes.record(runtime.rawValue)
            return nil
        }
        let store = makeStore(calls: calls, resolver: resolver, launcher: { _ in spawns += 1; return UUID() })
        store.workerRuntime = runtime
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        for _ in 0..<2 {
            store.requestWorker(try item())
            store.confirmWorker()
            try await eventually { !store.isDispatching }
            #expect(store.dispatchNotice?.contains("The \(runtime.rawValue) executable was not found on this Mac") == true)
        }
        #expect(spawns == 0)
        #expect(await probes.values == [runtime.rawValue])
        #expect(store.state?.item(id: "mn-123456")?.status == "open")
        #expect(await calls.values.allSatisfy { $0.contains("manna state") || $0.contains("manna estate") })
        do {
            _ = try await resolver.binaryPath(runtime: runtime, remoteHost: nil)
            Issue.record("Missing runtime unexpectedly resolved")
        } catch {
            #expect(error as? HolyMannaWorkerLaunchError == .runtimeMissing(runtime, host: nil))
        }
        store.dismiss()
    }

    @Test @MainActor func confirmedWorkerReceivesResolvedRuntimeAndFullMannaNote() async throws {
        var launched: HolySessionLaunchSpec?
        let store = makeStore(calls: ActionCalls(), launcher: { launched = $0; return UUID() })
        store.workerRuntime = .codex
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        store.requestWorker(try item())
        #expect(launched == nil)
        store.confirmWorker()
        try await eventually { !store.isDispatching }
        let spec = try #require(launched)
        #expect(spec.command?.contains("'/synthetic/codex'") == true)
        #expect(spec.note == "mn-123456")
        #expect(spec.noteUpdatedAtMilliseconds != nil)
        #expect(spec.initialInput == nil)
        #expect(spec.title == "board")
        store.dismiss()
    }

    /// mn-9682f6: session 985BC829 was recorded in
    /// "/Users/operator/Custom-Coding/Research Comprehensive App Security | Custom-Coding".
    /// A board whose display name differs from its path dispatches into the path.
    @Test @MainActor func boardDisplayNameNeverBecomesTheWorkerDirectory() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("holy-board-root-\(UUID())")
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("acme-supply-intelligence").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        let displayName = "Research Comprehensive App Security | Custom-Coding"
        var launched: HolySessionLaunchSpec?
        let store = makeStore(calls: ActionCalls(), directoryProbe: .live,
                              client: fixtureClient(calls: ActionCalls(), name: displayName, root: root),
                              launcher: { launched = $0; return UUID() })
        store.prepare(context: .init(boardRoot: root, remoteHost: nil))
        try await requireBoardLoaded(store)
        #expect(store.state?.name == displayName)
        store.requestWorker(try item())
        store.confirmWorker()
        try await eventually { !store.isDispatching }
        let spec = try #require(launched)
        #expect(spec.workingDirectory == root + "/.dev/worktrees/manna-mn-123456")
        #expect(spec.title == "acme-supply-intelligence")
        #expect(spec.objective == "Claim and build mn-123456")
        #expect(spec.note == "mn-123456")
        for field in [spec.workingDirectory, spec.title, spec.objective, spec.command] {
            #expect(field?.contains(displayName) != true)
        }
        // The brief's report line carries " | " by design; the path and labels never do.
        for field in [spec.workingDirectory, spec.title, spec.objective] {
            #expect(field?.contains(" | ") != true)
        }
        #expect(store.dispatchFeedback(for: "mn-123456")?.isWaiting == true)
        store.dismiss()
    }

    @Test @MainActor func missingBoardDirectoryRefusesWithNamedReasonBeforeSpawn() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-board-absent-\(UUID())")
            .appendingPathComponent("Research Comprehensive App Security | Custom-Coding").path
        #expect(!FileManager.default.fileExists(atPath: root))
        let calls = ActionCalls()
        var spawns = 0
        let store = makeStore(calls: calls, directoryProbe: .live,
                              client: fixtureClient(calls: calls, root: root),
                              launcher: { _ in spawns += 1; return UUID() })
        store.prepare(context: .init(boardRoot: root, remoteHost: nil))
        try await requireBoardLoaded(store)
        store.requestWorker(try item())
        store.confirmWorker()
        try await eventually { !store.isDispatching && store.dispatchNotice != nil }
        #expect(spawns == 0)
        #expect(store.dispatchNotice == "Worker not started: "
            + HolyMannaWorkerLaunchError.workingDirectoryMissing(path: root, host: nil).localizedDescription)
        #expect(store.dispatchNotice?.contains("\(root) does not exist on this Mac") == true)
        #expect(store.dispatchFeedback(for: "mn-123456") == nil)
        #expect(store.state?.item(id: "mn-123456")?.status == "open")
        #expect(await calls.values.allSatisfy { !$0.contains("manna claim") })
        store.dismiss()
    }

    @Test func remoteDirectoryCheckRunsOnTheHostQuotedAndNamesTheHost() async throws {
        let path = "/srv/it's a board; touch forbidden"
        let invocation = try HolyMannaWorkerDirectoryProbe.remoteInvocation(path: path, remoteHost: "worker@example.com")
        #expect(invocation.remoteHost == "worker@example.com")
        #expect(invocation.remoteOperation?.arguments == ["directory": path])
        #expect(invocation.displayCommand == "worker@example.com: test -d \(path)")
        #expect(throws: (any Error).self) {
            try HolyMannaWorkerDirectoryProbe.remoteInvocation(path: path, remoteHost: "-oProxyCommand=bad")
        }
        let absent = HolyMannaWorkerDirectoryProbe { checked, host in
            #expect(checked == "/srv/board" && host == "builder")
            return false
        }
        await #expect(throws: HolyMannaWorkerLaunchError.workingDirectoryMissing(path: "/srv/board", host: "builder")) {
            try await absent.requireDirectory("/srv/board", remoteHost: "builder")
        }
        #expect(HolyMannaWorkerLaunchError.workingDirectoryMissing(path: "/srv/board", host: "builder")
            .localizedDescription.contains("/srv/board does not exist on builder"))
    }

    @Test func relativeOrMalformedRuntimePathsCannotBecomeLaunchCommands() throws {
        let request = HolyMannaWorkerDispatch(item: try item(), context: context, profile: .init())
        for path in ["codex", "./codex", "/bin/codex\nextra", "/bin/codex\u{0}"] {
            #expect(throws: HolyMannaWorkerLaunchError.runtimeMissing(.codex, host: nil)) {
                try request.fixtureLaunchSpec(executablePath: path)
            }
        }
    }

    @Test(arguments: [HolySessionRuntime.codex, .claude])
    func probeRunsOnRequestedHostAndRejectsInvalidSSH(runtime: HolySessionRuntime) throws {
        let local = try HolyMannaWorkerExecutableResolver.probeInvocation(runtime: runtime, remoteHost: nil)
        #expect(local.executablePath == "/bin/zsh")
        #expect(local.arguments.first == "-lc")
        #expect(local.arguments.last?.contains("command -v \(runtime.rawValue)") == true)
        let remote = try HolyMannaWorkerExecutableResolver.probeInvocation(runtime: runtime, remoteHost: "worker@example.com")
        #expect(remote.executablePath.isEmpty && remote.arguments.isEmpty)
        #expect(remote.remoteHost == "worker@example.com")
        #expect(remote.remoteOperation?.kind == .workerPreflight)
        #expect(remote.remoteOperation?.arguments == ["executable": runtime.rawValue])
        #expect(throws: (any Error).self) {
            try HolyMannaWorkerExecutableResolver.probeInvocation(runtime: runtime, remoteHost: "-oProxyCommand=bad")
        }
    }

    @Test(arguments: [HolySessionRuntime.codex, .claude], HolyMannaWorkerLevel.allCases)
    func fallbackFindsOlderNvmRuntimeAndLaunchWorksWithBareSystemPath(runtime: HolySessionRuntime, level: HolyMannaWorkerLevel) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("holy-worker-'\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let bin = root.appendingPathComponent(".nvm/versions/node/v22.16.0/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".nvm/versions/node/v24.19.0/bin"),
                                                withIntermediateDirectories: true)
        // A provider shim with an env shebang, like the installed npm Codex.
        let executable = bin.appendingPathComponent(runtime.rawValue)
        try "#!/usr/bin/env holy-worker-interpreter\n".write(to: executable, atomically: true, encoding: .utf8)
        let interpreter = bin.appendingPathComponent("holy-worker-interpreter")
        try "#!/bin/sh\nprintf '%s\\n' \"$@\"\n".write(to: interpreter, atomically: true, encoding: .utf8)
        for file in [executable, interpreter] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let script = HolyMannaWorkerExecutableResolver.probeScript(runtime: runtime)
        // Disable user rc files only for this fixture, so the real machine's
        // installations cannot hide the fallback regression.
        let output = try await actionShell(script, shell: "/bin/zsh", flags: ["-f", "-c"],
                                           environment: ["HOME": root.path, "PATH": "/usr/bin:/bin"])
        #expect(output.exitCode == 0)
        #expect(output.stdout == "HOLY_WORKER_EXECUTABLE=\(executable.path)\n")
        let request = HolyMannaWorkerDispatch(item: try item(), context: context,
                                            profile: .init(runtime: runtime, model: "model'$(touch forbidden)", level: level))
        let spec = try request.fixtureLaunchSpec(executablePath: executable.path)
        let launched = try await actionShell(try #require(spec.command), environment: ["PATH": "/usr/bin:/bin"])
        #expect(launched.exitCode == 0)
        let effortArguments = runtime == .codex ? "-c\nmodel_reasoning_effort=\"\(level.effort)\"\n--config\ncheck_for_update_on_startup=false\n--no-daemon" : "--effort\n\(level.effort)"
        #expect(launched.stdout == "\(executable.path)\n--model\nmodel'$(touch forbidden)\n\(effortArguments)\n--\n\(request.fixtureBrief)\n")
        #expect(launched.stderr.isEmpty)
    }

    @Test func dispatchNoteSurvivesTmuxDetachDiscoveryAndReadoption() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("holy-worker-test-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("worker")
        // Dispatch execs the worker. /usr/bin/true immediately destroys the
        // only pane and its server before the mirror or discovery can read it.
        // Keep this synthetic worker alive on its PTY until fixture cleanup.
        try "#!/bin/sh\nexec /bin/cat\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let environment = ["HOLY_HOST_STATE_DATABASE": root.appendingPathComponent("host.sqlite3").path]
        let request = HolyMannaWorkerDispatch(item: try item(), context: context, profile: .init())
        var spec = try request.fixtureLaunchSpec(executablePath: executable.path)
        let socket = "holy-worker-test-\(UUID().uuidString.lowercased())"
        let name = try #require(spec.tmux?.sessionName)
        spec.tmux?.socketName = socket
        spec.workingDirectory = root.path
        let command = try #require(HolyTmuxCommandBuilder.detachedCreateCommand(for: spec))
        defer {
            let cleanup = Process()
            cleanup.executableURL = URL(fileURLWithPath: "/bin/zsh")
            cleanup.arguments = ["-lc", "unset TMUX TMUX_PANE TMUX_TMPDIR; tmux -L '\(socket)' kill-server; "
                + "rm -f -- /tmp/tmux-$(id -u)/'\(socket)'"]
            cleanup.standardOutput = FileHandle.nullDevice
            cleanup.standardError = FileHandle.nullDevice
            if (try? cleanup.run()) != nil { cleanup.waitUntilExit() }
        }
        // This custom socket is a test-owned server, not Holy's managed
        // socket. Start it independently of personal tmux settings, which
        // may destroy every unattached session. The production create and
        // metadata commands below still execute unchanged on that server.
        let server = try await actionShell(
            "unset TMUX TMUX_PANE TMUX_TMPDIR; tmux -L '\(socket)' -f /dev/null "
                + "new-session -d -s fixture-keeper /bin/cat",
            shell: "/bin/zsh", flags: ["-lc"]
        )
        try #require(server.exitCode == 0, Comment(rawValue: server.stderr))
        let created = try await HolyMannaProcessRunner.run(.init(
            executablePath: command.executablePath, arguments: command.arguments,
            currentDirectoryPath: nil, environment: environment, stdin: nil, displayCommand: "create isolated note test"
        ), 10)
        try #require(created.exitCode == 0, Comment(rawValue: created.stderr))
        // No viewer is attached. Discovery must still recover the initial note
        // from the server, before any later local note edit or sync poll.
        let discovered = try await HolyRemoteTmuxDiscoveryService.shared.discoverLocalSessionsThrowing(
            hostID: UUID(), hostLabel: "Test", tmuxSocketName: socket, timeout: 15, includeHiddenSessions: true
        )
        let live = try #require(discovered.first { $0.sessionName == name })
        #expect(live.synchronizedMetadata.note?.value == "mn-123456")
        #expect(live.synchronizedMetadata.note?.updatedAtMilliseconds == spec.noteUpdatedAtMilliseconds)
        let action = HolyTmuxSessionMetadataMerge.action(
            local: .init(value: Optional<String>.none, updatedAtMilliseconds: nil, isPresent: false),
            remote: live.synchronizedMetadata.note
        )
        #expect(action == .applyRemote(value: "mn-123456", updatedAtMilliseconds: try #require(spec.noteUpdatedAtMilliseconds)))
        let record = HolySessionRecord(launchSpec: spec)
        let archived = HolyArchivedSession(sourceSessionID: record.id, record: record, phase: .completed,
            preview: "", signals: [], commandTelemetry: .empty, budgetTelemetry: .empty, runtimeTelemetry: .empty,
            gitSnapshot: nil, lastKnownWorkingDirectory: nil, lastActivityAt: .now, archivedAt: .now)
        var reattach = spec
        reattach.tmux?.createIfMissing = false
        reattach.note = nil
        let readopted = HolySessionSupervisor.readoptedRecordForTesting(archived, launchSpec: reattach, updatedAt: .now)
        #expect(readopted.id == record.id)
        #expect(readopted.launchSpec.note == "mn-123456")
        #expect(readopted.launchSpec.noteUpdatedAtMilliseconds == spec.noteUpdatedAtMilliseconds)

        var edited = spec
        edited.note = "mn-123456: human follow-up"
        edited.noteUpdatedAtMilliseconds = (try #require(spec.noteUpdatedAtMilliseconds)) + 1
        let payload = try #require(HolyTmuxSessionMetadataPayload(launchSpec: edited))
        let update = try #require(HolyTmuxSessionMetadataUpdateCommand.command(for: edited, payload: payload))
        #expect(update.run())
        // Running the original create-if-missing spec again must not replace
        // a later user edit with the initial ticket-only note.
        let repeated = try await HolyMannaProcessRunner.run(.init(
            executablePath: command.executablePath, arguments: command.arguments,
            currentDirectoryPath: nil, environment: environment, stdin: nil, displayCommand: "reopen isolated note test"
        ), 10)
        #expect(repeated.exitCode == 0)
        let notes = try await actionShell("tmux -L '\(socket)' show-options -qv -t '\(name)' @holy_note_v1",
                                          shell: "/bin/zsh", flags: ["-lc"])
        #expect(HolyTmuxSessionMetadataCodec.decodeNote(notes.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
                == .value(edited.note))
    }

    @Test func hostMirrorFailureNamesTheFailedTmuxCommand() async throws {
        let target = "=missing-fixture:"
        let command = HolyHostStateMirror.command(tmuxPrefix: ["/usr/bin/false"], target: target)
        let result = try await actionShell(command)
        #expect(result.exitCode == 1)
        #expect(result.stdout.isEmpty)
        #expect(result.stderr.contains("Holy host state mirror failed: tmux command"))
        #expect(result.stderr.contains("/usr/bin/false"))
        #expect(result.stderr.contains("list-panes"))
        #expect(result.stderr.contains(target))
        #expect(result.stderr.contains("exited 1"))
    }

    @Test func concurrentBinaryLookupWaitsForTheSameSuccessfulProbe() async {
        await checkConcurrentLookup(result: "/synthetic/agent-do")
    }

    @Test func concurrentBinaryLookupDoesNotReportMissingBeforeProbeFinishes() async {
        await checkConcurrentLookup(result: nil)
    }

    @Test func honestyLawMatchesWebAndCitationsOnlyUseSuppliedRows() throws {
        #expect(HolyMannaBoardQuestion.system == "You answer questions about a software project board using only the rows you are given. Read every row before answering, including rows marked done: a done item that covers the question means the board covers it and the work is finished; say which state each cited item is in. Cite the item id (mn-xxxxxx) inline for every item you mention, and never cite an id that is not in the rows. If nothing on the board covers the question, say so plainly. Two short paragraphs at most; no headings, no bullet lists, no preamble.")
        let request = try fixtureQuestion()
        let result = HolyMannaBoardAnswer.validated(
            "Done: mn-abcdef. Unknown: mn-ffffff. Ready: mn-123456. Again mn-abcdef.", for: request
        )
        #expect(result.citedIDs == ["mn-abcdef", "mn-123456"])
        #expect(!result.text.contains("mn-ffffff"))
        #expect(request.rows.contains("done"))
        #expect(request.allowedIDs == ["mn-123456", "mn-abcdef"])
    }

    @Test func cacheIgnoresReadTimestampButInvalidatesOnContentAndModel() async throws {
        let calls = ActionCalls()
        let service = HolyMannaBoardAskService { _ in
            await calls.record("model")
            return "mn-123456 is ready."
        }
        let first = try await service.answer(fixtureQuestion())
        let repeated = try await service.answer(fixtureQuestion(timestamp: "later", question: "  what\n is ready?  "))
        #expect(!first.wasCached)
        #expect(repeated.wasCached)
        _ = try await service.answer(fixtureQuestion(title: "Different work"))
        _ = try await service.answer(fixtureQuestion(model: "gpt-5.6"))
        _ = try await service.answer(fixtureQuestion(source: .codexCLI))
        _ = try await service.answer(fixtureQuestion(effort: "low"))
        #expect(await calls.values.count == 5)
    }

    @Test @MainActor func typingGrepsAndOnlyEnterAsksThenCitationsSelectBoardRows() async throws {
        let calls = ActionCalls()
        let store = makeStore(calls: calls, asker: HolyMannaBoardAskService { _ in
            await calls.record("model")
            return "mn-abcdef is done."
        })
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        store.grep = "ready"
        #expect(!store.isAsking)
        #expect(await calls.values.allSatisfy { $0 != "model" })
        #expect(store.boardSections.flatMap(\.items).allSatisfy { $0.title.contains("ready") })
        store.grep = "what is ready?"
        store.submitQuestion()
        try await eventually { store.answer != nil }
        #expect(store.boardSections.first?.id == "cited")
        #expect(store.boardSections.first?.items.map(\.id) == ["mn-abcdef"])
        store.selectItem("mn-abcdef")
        #expect(store.selectedItem?.status == "done")
        #expect(store.answer != nil)
        store.grep = "changed"
        #expect(store.answer == nil)
        #expect(await calls.values.filter { $0 == "model" }.count == 1)
        #expect(await calls.values.allSatisfy { !$0.contains("manna claim") })
        store.dismiss()
    }

    @Test @MainActor func timeoutIsTypedAndLateAnswerCannotOverwriteIt() async throws {
        let store = makeStore(calls: ActionCalls(), asker: SlowAnswer(), timeout: .milliseconds(5))
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        store.grep = "question"
        store.submitQuestion()
        try await eventually { store.askFailure != nil }
        #expect(store.askFailure == .timedOut)
        #expect(store.askFailure?.localizedDescription.contains("60 seconds") == true)
        try await Task.sleep(for: .milliseconds(70))
        #expect(store.askFailure == .timedOut)
        #expect(store.answer == nil)
        #expect(!store.isAsking)
        store.dismiss()
    }

    @Test @MainActor func boardChangeCancelsAnswer() async throws {
        let store = makeStore(calls: ActionCalls(), asker: SlowAnswer())
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        store.grep = "question"
        store.submitQuestion()
        store.prepare(context: .init(boardRoot: nil, remoteHost: nil))
        try await Task.sleep(for: .milliseconds(70))
        #expect(store.answer == nil)
        #expect(!store.isAsking)
        store.dismiss()
    }

    @Test func dreamsAndClaimsAreRefusedWithReasons() throws {
        let dream = try item(kind: "dream")
        #expect(HolyMannaWorkerDispatch.refusal(for: dream, context: context)?.contains("Dreams") == true)
        let claimed = try item(status: "in_progress", claimant: "codex-owner")
        #expect(HolyMannaWorkerDispatch.refusal(for: claimed, context: context)?.contains("codex-owner") == true)
        #expect(HolyMannaWorkerDispatch.refusal(for: try item(), context: context) == nil)
        let request = HolyMannaWorkerDispatch(item: dream, context: context, profile: .init())
        #expect(throws: (any Error).self) { try request.fixtureLaunchSpec(executablePath: "/synthetic/codex") }
    }

    @Test(arguments: ["", "/macos/Sources", "/"])
    func worktreeCoordinatesKeepCanonicalRepositoryFromNestedDirectories(suffix: String) {
        let coordinates = HolyMannaWorkerWorktrees.coordinates("/work/holy-ghostty/.dev/worktrees/manna-mn-78B91F" + suffix)
        #expect(coordinates?.root == "/work/holy-ghostty")
        #expect(coordinates?.item == "mn-78b91f")
        #expect(HolyMannaWorkerWorktrees.coordinates("/work/holy-ghostty/.dev/worktrees/manna-mn-78b91ff") == nil)
        #expect(HolyMannaWorkerWorktrees.coordinates("/work/holy-ghostty/other/manna-mn-78b91f") == nil)
    }

    @Test func worktreeIsolationAndCheckoutPolicyKeepCanonicalTitleAndAuthority() throws {
        let isolated = HolyMannaWorkerDispatch(item: try item(), context: context, profile: .init())
        let spec = try isolated.fixtureLaunchSpec(executablePath: "/synthetic/codex")
        #expect(spec.workingDirectory == "/synthetic/board/.dev/worktrees/manna-mn-123456")
        #expect(spec.title == "board")
        #expect(isolated.workingDirectory == "/synthetic/board/.dev/worktrees/manna-mn-123456")
        #expect(isolated.confirmation.contains("Assigned isolated worktree:"))
        let checkout = HolyMannaWorkerDispatch(item: try item(), context: context, profile: .init(), defaultIsolation: " CHECKOUT ")
        #expect(try checkout.fixtureLaunchSpec(executablePath: "/synthetic/codex").workingDirectory == context.boardRoot)
        let wholeTrack = HolyMannaWorkerDispatch(item: try track(), context: context, profile: .init(), defaultIsolation: "worktree")
        #expect(wholeTrack.effectiveIsolation == "checkout")
        let explicit = try track(overriding: ["dispatch": ["isolation": "WORKTREE"]])
        #expect(HolyMannaWorkerDispatch(item: explicit, context: context, profile: .init()).effectiveIsolation == "worktree")
    }

    @Test @MainActor func checkoutDefaultLaunchesWithoutProvisioning() async throws {
        var document = try #require(JSONSerialization.jsonObject(with: Data(stateJSON().utf8)) as? [String: Any])
        document["staffing"] = ["defaults": ["isolation": "checkout"], "valid": true]
        let payload = try #require(String(bytes: JSONSerialization.data(withJSONObject: document), encoding: .utf8))
        let client = HolyMannaBoardClient { _, _ in .init(stdout: payload, stderr: "", exitCode: 0) }
        var launched: HolySessionLaunchSpec?
        let store = makeStore(calls: ActionCalls(), worktrees: .init { _, _, _, _, _ in
            Issue.record("Checkout must not provision a worktree")
            throw CancellationError()
        }, client: client, launcher: { launched = $0; return UUID() })
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        store.requestWorker(try item())
        store.confirmWorker()
        try await eventually { launched != nil }
        #expect(launched?.workingDirectory == context.boardRoot)
        store.dismiss()
    }

    @Test @MainActor func worktreeFailureBlocksSpawnAndFailedSpawnRollsBackOnlyNewCheckout() async throws {
        for created in [true, false] {
            let calls = WorktreeCalls()
            let worktrees = HolyMannaWorkerWorktrees { action, root, item, _, _ in
                await calls.record(action)
                return ["path": root + "/.dev/worktrees/manna-" + item, "created": String(created), "zpc_store": root + "/.zpc"]
            }
            let store = makeStore(calls: ActionCalls(), worktrees: worktrees, launcher: { _ in
                throw HolyMannaAskError.unavailable("spawn failed")
            })
            store.prepare(context: context)
            try await requireBoardLoaded(store)
            store.requestWorker(try item())
            store.confirmWorker()
            try await eventually { store.dispatchNotice != nil }
            #expect(await calls.actions == (created ? ["prepare", "rollback"] : ["prepare"]))
            store.dismiss()
        }
        var spawns = 0
        let store = makeStore(calls: ActionCalls(), worktrees: .init { _, _, _, _, _ in
            throw HolyMannaAskError.unavailable("dirty worktree")
        }, launcher: { _ in spawns += 1; return UUID() })
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        store.requestWorker(try item())
        store.confirmWorker()
        try await eventually { store.dispatchNotice != nil }
        #expect(spawns == 0)
        #expect(store.dispatchNotice?.contains("dirty worktree") == true)
        store.dismiss()
    }

    @Test func reconnectRecognizesCanonicalRootAndAssignedWorktreeOnlyForSameItem() throws {
        let request = HolyMannaWorkerDispatch(item: try item(), context: context, profile: .init(runtime: .antigravity))
        var prior = try request.fixtureLaunchSpec(executablePath: "/synthetic/agy")
        let next = prior
        prior.workingDirectory = context.boardRoot
        #expect(HolyMannaWorkerDispatch.matchesPriorAntigravityLaunch(prior, request: next))
        prior.note = "mn-ffffff"
        #expect(!HolyMannaWorkerDispatch.matchesPriorAntigravityLaunch(prior, request: next))
        #expect(HolyMannaWorkerWorktrees.coordinates(context.boardRoot!) == nil)
        #expect(HolyMannaWorkerWorktrees.coordinates(next.workingDirectory!)?.root == context.boardRoot)
    }

    @Test @MainActor func failedSpawnNeverClaimsAndConfirmationIsRequired() async throws {
        let calls = ActionCalls()
        var spawns = 0
        let store = makeStore(calls: calls, launcher: { _ in
            spawns += 1
            throw HolyMannaAskError.unavailable("synthetic spawn failure")
        })
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        store.requestWorker(try item())
        #expect(store.pendingDispatch != nil)
        #expect(spawns == 0)
        #expect(store.state?.item(id: "mn-123456")?.status == "open")
        store.confirmWorker()
        try await eventually { store.dispatchNotice != nil }
        #expect(spawns == 1)
        #expect(store.dispatchNotice?.contains("synthetic spawn failure") == true)
        #expect(store.state?.item(id: "mn-123456")?.status == "open")
        #expect(store.dispatchFeedback(for: "mn-123456") == nil)
        #expect(await calls.values.allSatisfy { $0.contains("manna state") || $0.contains("manna estate") })
        #expect(store.workerRefusal(for: try item()) == nil)
        store.dismiss()
    }

    @Test @MainActor func dispatchShowsFeedbackThenMovesOnlyOnCanonicalClaimAndStopsPolling() async throws {
        let calls = ActionCalls()
        let gate = DispatchReadGate()
        let sessionID = UUID()
        var spawns = 0
        let client = fixtureClient(calls: calls) { reads in
            if reads >= 4 { await gate.wait() }
            return try stateJSON(claimed: reads >= 4)
        }
        let store = HolyMannaBoardModeStore(workerPlanner: .fixture, client: client, workerLauncher: { _ in
            spawns += 1
            return sessionID
        }, workerExecutableResolver: fixtureWorkerResolver(), workerDirectoryProbe: fixtureDirectoryProbe, workerWorktrees: fixtureWorktrees,
            workerConvergence: .init(interval: .milliseconds(10), timeout: .seconds(1)), workerDefaults: ActionWorkerDefaults(), prewarmer: ActionPrewarmer())
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        store.requestWorker(try item())
        #expect(store.dispatchFeedback(for: "mn-123456") == nil)
        store.confirmWorker()
        try await eventually { store.dispatchFeedback(for: "mn-123456") != nil }
        let feedback = try #require(store.dispatchFeedback(for: "mn-123456"))
        #expect(feedback.sessionID == sessionID)
        #expect(feedback.message == "dispatched · worker booting")
        #expect(feedback.isWaiting)
        #expect(store.state?.now.isEmpty == true)
        #expect(store.state?.next.map(\.id) == ["mn-123456"])
        #expect(store.state?.item(id: "mn-123456")?.claimedBy == nil)
        #expect(store.workerRefusal(for: try item())?.contains("waiting") == true)
        store.requestWorker(try item())
        #expect(store.pendingDispatch == nil)
        #expect(spawns == 1)
        await gate.release()
        try await eventually { store.dispatchFeedback(for: "mn-123456") == nil }
        #expect(store.state?.now.first?.claimedBy == "codex-owner")
        #expect(store.state?.next.isEmpty == true)
        let count = await calls.stateReadCount()
        try await Task.sleep(for: .milliseconds(60))
        #expect(await calls.stateReadCount() == count)
        #expect(await calls.values.allSatisfy { !$0.contains("manna claim") })
    }

    @Test @MainActor func dispatchExpiryKeepsSessionLinkAndCanonicalRowAndStopsPolling() async throws {
        let calls = ActionCalls()
        let sessionID = UUID()
        let store = HolyMannaBoardModeStore(workerPlanner: .fixture, client: fixtureClient(calls: calls), workerLauncher: { _ in sessionID },
            workerExecutableResolver: fixtureWorkerResolver(), workerDirectoryProbe: fixtureDirectoryProbe, workerWorktrees: fixtureWorktrees,
            workerConvergence: .init(interval: .milliseconds(10), timeout: .milliseconds(70)), workerDefaults: ActionWorkerDefaults(), prewarmer: ActionPrewarmer())
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        store.requestWorker(try item())
        store.confirmWorker()
        try await eventually { store.dispatchFeedback(for: "mn-123456")?.isWaiting == false }
        #expect(store.dispatchFeedback(for: "mn-123456")?.sessionID == sessionID)
        #expect(store.dispatchFeedback(for: "mn-123456")?.message == "Worker did not claim within 60s.")
        #expect(store.state?.now.isEmpty == true)
        #expect(store.state?.next.first?.status == "open")
        #expect(store.workerRefusal(for: try item()) == nil)
        let count = await calls.stateReadCount()
        #expect(count >= 4) // Initial read, confirmation, immediate refresh, cadence.
        try await Task.sleep(for: .milliseconds(60))
        #expect(await calls.stateReadCount() == count)
    }

    @Test(arguments: [false, true]) @MainActor
    func expiredAntigravityDispatchBlocksOnlyWhileItsLiveOrPendingRowExists(pendingCreate: Bool) async throws {
        let calls = ActionCalls()
        let sessionID = UUID()
        var liveIDs: Set<UUID> = []
        var pendingCreateIDs: [UUID: UUID] = [:]
        let store = HolyMannaBoardModeStore(workerPlanner: .fixture, client: fixtureClient(calls: calls), workerLauncher: { _ in UUID() },
            hasUnresolvedWorkerSession: { liveIDs.contains($0) || pendingCreateIDs[$0] != nil },
            workerExecutableResolver: fixtureWorkerResolver(), workerDirectoryProbe: fixtureDirectoryProbe, workerWorktrees: fixtureWorktrees,
            workerConvergence: .init(interval: .milliseconds(10), timeout: .milliseconds(70)), workerDefaults: ActionWorkerDefaults(), prewarmer: ActionPrewarmer())
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        // Start at the production post-launch boundary, without native auth or
        // a provider conversation. Canonical Manna remains unclaimed throughout.
        store.trackWorker(sessionID, itemID: "mn-123456", context: context, runtime: .antigravity)
        store.reconcileWorkerSessions()
        #expect(store.dispatchFeedback(for: "mn-123456")?.isWaiting == true)
        #expect(store.workerRefusal(for: try item())?.contains("waiting") == true)
        if pendingCreate {
            pendingCreateIDs[sessionID] = UUID()
        } else {
            liveIDs.insert(sessionID)
        }
        try await eventually { store.dispatchFeedback(for: "mn-123456")?.isWaiting == false }
        store.reconcileWorkerSessions()
        #expect(store.dispatchFeedback(for: "mn-123456")?.sessionID == sessionID)
        #expect(store.workerRefusal(for: try item())?.contains("unresolved") == true)
        store.requestWorker(try item())
        #expect(store.pendingDispatch == nil)
        liveIDs.remove(sessionID)
        pendingCreateIDs[sessionID] = nil
        // Unrelated rows must not retain this item's stale feedback.
        liveIDs.insert(UUID())
        pendingCreateIDs[UUID()] = UUID()
        store.reconcileWorkerSessions()
        #expect(store.dispatchFeedback(for: "mn-123456") == nil)
        #expect(store.workerRefusal(for: try item()) == nil)
        #expect(store.state?.item(id: "mn-123456")?.claimedBy == nil)
        #expect(store.state?.next.first?.status == "open")
        store.requestWorker(try item())
        #expect(store.pendingDispatch?.item.id == "mn-123456")
        #expect(await calls.values.allSatisfy { !$0.contains("manna claim") })
    }

    @Test @MainActor func slowReadCannotExtendDispatchDeadlineOrQueuePollsAfterExpiry() async throws {
        let calls = ActionCalls()
        let gate = DispatchReadGate()
        let client = fixtureClient(calls: calls) { reads in
            if reads >= 3 { await gate.wait() }
            return try stateJSON()
        }
        let store = HolyMannaBoardModeStore(workerPlanner: .fixture, client: client, workerLauncher: { _ in UUID() },
            workerExecutableResolver: fixtureWorkerResolver(), workerDirectoryProbe: fixtureDirectoryProbe, workerWorktrees: fixtureWorktrees,
            workerConvergence: .init(interval: .milliseconds(10), timeout: .milliseconds(60)), workerDefaults: ActionWorkerDefaults(), prewarmer: ActionPrewarmer())
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        store.requestWorker(try item())
        store.confirmWorker()
        try await eventually { store.dispatchFeedback(for: "mn-123456")?.isWaiting == false }
        #expect(store.isRefreshing)
        #expect(await calls.stateReadCount() == 3)
        await gate.release()
        try await eventually { !store.isRefreshing }
        try await Task.sleep(for: .milliseconds(40))
        #expect(await calls.stateReadCount() == 3)
        #expect(store.state?.next.first?.status == "open")
    }

    @Test @MainActor func failedReadsKeepFeedbackUntilDeadlineWithoutMovingTheRow() async throws {
        let calls = ActionCalls()
        let client = fixtureClient(calls: calls) { reads in
            if reads >= 3 { throw HolyMannaAskError.unavailable("synthetic read failure") }
            return try stateJSON()
        }
        let store = HolyMannaBoardModeStore(workerPlanner: .fixture, client: client, workerLauncher: { _ in UUID() },
            workerExecutableResolver: fixtureWorkerResolver(), workerDirectoryProbe: fixtureDirectoryProbe, workerWorktrees: fixtureWorktrees,
            workerConvergence: .init(interval: .milliseconds(10), timeout: .milliseconds(80)), workerDefaults: ActionWorkerDefaults(), prewarmer: ActionPrewarmer())
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        store.requestWorker(try item())
        store.confirmWorker()
        try await eventually { store.boardFailure != nil }
        #expect(store.dispatchFeedback(for: "mn-123456")?.isWaiting == true)
        #expect(store.state?.next.first?.status == "open")
        try await eventually { store.dispatchFeedback(for: "mn-123456")?.isWaiting == false }
        let count = await calls.stateReadCount()
        try await Task.sleep(for: .milliseconds(40))
        #expect(await calls.stateReadCount() == count)
    }

    @Test @MainActor func pendingDispatchRemainsScopedAcrossBoardNavigation() async throws {
        let calls = ActionCalls()
        let sessionID = UUID()
        let store = HolyMannaBoardModeStore(workerPlanner: .fixture, client: fixtureClient(calls: calls), workerLauncher: { _ in sessionID },
            workerExecutableResolver: fixtureWorkerResolver(), workerDirectoryProbe: fixtureDirectoryProbe, workerWorktrees: fixtureWorktrees,
            workerConvergence: .init(interval: .milliseconds(10), timeout: .milliseconds(70)), workerDefaults: ActionWorkerDefaults(), prewarmer: ActionPrewarmer())
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        store.requestWorker(try item())
        store.confirmWorker()
        try await eventually { store.dispatchFeedback(for: "mn-123456") != nil }
        store.prepare(context: .init(boardRoot: nil, remoteHost: "other-host"))
        #expect(store.dispatchFeedback(for: "mn-123456") == nil)
        #expect(store.state == nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.state == nil)
        store.prepare(context: context)
        #expect(store.dispatchFeedback(for: "mn-123456")?.sessionID == sessionID)
        #expect(store.dispatchFeedback(for: "mn-123456")?.isWaiting == false)
    }

    @Test @MainActor func confirmedWorkerCompletesWhenNavigatingAwayOrDismissingBoard() async throws {
        let calls = ActionCalls()
        let gate = DispatchReadGate()
        let sessionID = UUID()
        var launchedSpecs: [HolySessionLaunchSpec] = []
        let client = fixtureClient(calls: calls) { reads in
            if reads == 2 { await gate.wait() }
            return try stateJSON()
        }
        let store = HolyMannaBoardModeStore(workerPlanner: .fixture, client: client, workerLauncher: { spec in
            launchedSpecs.append(spec)
            return sessionID
        }, workerExecutableResolver: fixtureWorkerResolver(), workerDirectoryProbe: fixtureDirectoryProbe, workerWorktrees: fixtureWorktrees,
            workerConvergence: .init(interval: .milliseconds(50), timeout: .seconds(2)), workerDefaults: ActionWorkerDefaults(), prewarmer: ActionPrewarmer())

        store.present(context: context)
        try await requireBoardLoaded(store)
        store.requestWorker(try item())
        store.confirmWorker()
        #expect(store.isDispatching)
        #expect(store.isDispatchingItem("mn-123456"))
        #expect(store.dispatchingRuntime(for: "mn-123456") == store.workerRuntime)
        #expect(store.toast?.contains("Launching") == true)

        // Leave the board and switch context before preflight finishes; the
        // confirmed worker launch must still complete against its captured root.
        store.prepare(context: .init(boardRoot: "/other/board", remoteHost: "other-host"))
        store.dismiss()

        await gate.release()
        try await eventually { !store.isDispatching && launchedSpecs.count == 1 }
        #expect(launchedSpecs.first?.workingDirectory == context.boardRoot! + "/.dev/worktrees/manna-mn-123456")
        #expect(launchedSpecs.first?.note == "mn-123456")

        store.prepare(context: context)
        #expect(store.dispatchFeedback(for: "mn-123456")?.sessionID == sessionID)
        #expect(store.dispatchFeedback(for: "mn-123456")?.isWaiting == true)
    }

    @Test @MainActor func claimAndBuildStampsTheParentLeadForTheItemsAppointment() async throws {
        let appointment: [String: Any] = ["mode": "lead", "principal": ["session": "antigravity-58fbbcdc545b4e53", "proof": "sha256:x"]]
        let cases: [(responsibility: Any?, appointed: String?)] = [
            (["appointment": appointment, "status": "missing_lead"], "antigravity-58fbbcdc545b4e53"),
            (["appointment": ["mode": "independent", "principal": NSNull()]], nil),
            (["appointment": NSNull()], nil),
            ("a shape from a later core", nil),
            (nil, nil),
        ]
        for (responsibility, appointed) in cases {
            for token in ["antigravity-58fbbcdc545b4e53", "none", nil] as [String?] {
                let reply = try stateJSON(responsibility: responsibility)
                var asked: [(String?, HolyMannaBoardContext)] = []
                var launched: [HolySessionLaunchSpec] = []
                let store = HolyMannaBoardModeStore(
                    workerPlanner: .fixture, client: fixtureClient(calls: ActionCalls()) { _ in reply },
                    workerLauncher: { launched.append($0); return UUID() },
                    parentLeadResolver: { asked.append(($0, $1)); return token },
                    workerExecutableResolver: fixtureWorkerResolver(), workerDirectoryProbe: fixtureDirectoryProbe,
                    workerWorktrees: fixtureWorktrees, workerDefaults: ActionWorkerDefaults(), prewarmer: ActionPrewarmer())
                store.present(context: context)
                try await requireBoardLoaded(store)
                store.requestWorker(try item())
                store.confirmWorker()
                try await eventually { launched.count == 1 }
                #expect(asked.map(\.0) == [appointed] && asked.map(\.1) == [context])
                #expect(launched.first?.parentLead == token)
                #expect((launched.first?.parentLeadUpdatedAtMilliseconds != nil) == (token != nil))
                store.dismiss()
            }
        }
    }

    @Test @MainActor func forcedRefreshDuringExistingReadRunsAgainAfterItLands() async throws {
        let calls = ActionCalls()
        let gate = DispatchReadGate()
        let client = fixtureClient(calls: calls) { reads in
            if reads == 1 { await gate.wait() }
            return try stateJSON(claimed: reads > 1)
        }
        let store = HolyMannaBoardModeStore(workerPlanner: .fixture, client: client, workerDefaults: ActionWorkerDefaults(), prewarmer: ActionPrewarmer())
        store.prepare(context: context)
        store.requestStateRefresh(force: true)
        await gate.release()
        try await eventually { store.state?.now.first?.claimedBy == "codex-owner" }
        #expect(await calls.stateReadCount() == 2)
    }

    @Test @MainActor func claimWonByAnotherWorkerDuringConfirmationPreventsSpawn() async throws {
        let calls = ActionCalls()
        let client = fixtureClient(calls: calls, claimAfterFirstRead: true)
        var spawns = 0
        let store = HolyMannaBoardModeStore(workerPlanner: .fixture, client: client, workerLauncher: { _ in
            spawns += 1
            return UUID()
        }, workerExecutableResolver: fixtureWorkerResolver(), workerDirectoryProbe: fixtureDirectoryProbe, workerWorktrees: fixtureWorktrees, workerDefaults: ActionWorkerDefaults(), prewarmer: ActionPrewarmer())
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        store.requestWorker(try item())
        store.confirmWorker()
        try await eventually { store.dispatchNotice != nil }
        #expect(spawns == 0)
        #expect(store.dispatchNotice?.contains("codex-owner") == true)
        #expect(await calls.values.allSatisfy { !$0.contains("manna claim") })
        store.dismiss()
    }

    // MARK: Tracks as whole-track assignments (agent-do mn-9b4359 · Holy mn-72a933)

    /// agent-do 8e78689: a track carrying a sealed dispatch work order derives
    /// `ready` and enters `next` while the board offers an item to claim. The
    /// kind guard used to refuse it with "This item is not ready to claim (ready)".
    @Test(arguments: [HolySessionRuntime.codex, .claude])
    func readySealedTrackPassesTheGuardAndBriefsOneTrackWorker(runtime: HolySessionRuntime) throws {
        let track = try track()
        #expect(HolyMannaWorkerDispatch.refusal(for: track, context: context) == nil)
        let request = HolyMannaWorkerDispatch(item: track, context: context, profile: .init(runtime: runtime))
        let spec = try request.fixtureLaunchSpec(executablePath: "/synthetic/\(runtime.rawValue)")
        #expect(spec.objective == "Claim and build mn-7a0000")
        #expect(spec.note == "mn-7a0000")
        #expect(spec.workingDirectory == context.boardRoot)
        #expect(spec.runtime == runtime)
        #expect(spec.initialInput == nil)
        #expect(request.confirmation.contains("for track mn-7a0000?"))
        #expect(request.confirmation.contains("claim the track first and read .handoff/track.md"))
        #expect(request.confirmation.contains("no item workers are opened automatically"))
        #expect(spec.command == HolyMannaDispatchFixture.plan(request, executablePath: "/synthetic/\(runtime.rawValue)").command)
        // The track's items are the worker's to claim from the live board; Holy names none of them.
        for child in ["mn-7a0001", "mn-7a0002"] {
            #expect(!request.fixtureBrief.contains(child))
            #expect(!request.confirmation.contains(child))
        }
        #expect(spec.command?.contains("First run: agent-do manna claim mn-7a0000") == true)
    }

    /// Every state the core derives for a track other than ready, unclaimed,
    /// and paired stays refused, each with its own reason; so does a kind that
    /// is neither item nor track, and so does a board without an absolute root.
    @Test func tracksThatAreNotReadyAreRefusedWithTheirReason() throws {
        let cases: [(String, [String: Any], String)] = [
            ("unpaired container",
             ["effective": "track", "prompt": NSNull(), "handoff_digest": NSNull(), "handoff_exists": NSNull()],
             "This track has no dispatch work order. Attach one with agent-do manna handoff attach mn-7a0000 before building it."),
            ("attached but unsealed", ["effective": "track", "handoff_digest": NSNull()],
             "Seal the track's dispatch work order (agent-do manna handoff seal mn-7a0000) before starting a worker."),
            ("waiting: nothing dispatchable", ["effective": "waiting"], "This track is not ready to claim (waiting)."),
            ("blocked", ["status": "blocked", "effective": "waiting", "blocked_by": ["mn-7a0009"]],
             "This track is not ready to claim (waiting)."),
            ("decision", ["effective": "decision", "decision": true], "This track is not ready to claim (decision)."),
            ("claimed", ["status": "in_progress", "effective": "active", "claimed_by": "codex-owner"], "Claimed by codex-owner."),
            ("done", ["status": "done", "effective": "done"], "This track is not ready to claim (done)."),
            ("document missing on disk", ["handoff_exists": false], "This track needs a handoff before a worker can start."),
            ("digest missing on a ready row", ["handoff_digest": NSNull()], "Seal the handoff before starting a worker."),
        ]
        for (name, fields, expected) in cases {
            let refused = try track(overriding: fields)
            let reason = HolyMannaWorkerDispatch.refusal(for: refused, context: context)
            #expect(reason == expected, "\(name): \(reason ?? "accepted")")
            let request = HolyMannaWorkerDispatch(item: refused, context: context, profile: .init())
            #expect(throws: (any Error).self, "\(name) launched") {
                try request.fixtureLaunchSpec(executablePath: "/synthetic/codex")
            }
        }
        for kind in ["", "epic", "Item", "TRACK"] {
            let reason = HolyMannaWorkerDispatch.refusal(for: try track(overriding: ["kind": kind]), context: context)
            #expect(reason?.hasPrefix("Only an item or a track can be claimed and built") == true,
                    "kind \(kind): \(reason ?? "accepted")")
        }
        let dream = try track(overriding: ["kind": "dream", "effective": "dream"])
        #expect(HolyMannaWorkerDispatch.refusal(for: dream, context: context)?.contains("Dreams") == true)
        for root in [nil, "relative/board", "/board\u{0}"] as [String?] {
            #expect(HolyMannaWorkerDispatch.refusal(for: try track(), context: .init(boardRoot: root, remoteHost: nil))
                    == "The board needs an absolute repository path.")
        }
    }

    /// A ready track is a `next` row like any ready item, so the ledger lists
    /// it; Claim & build takes the same confirmation path and opens one worker
    /// briefed with the track id and its work order. No child is launched or
    /// claimed, and every child keeps its own door.
    @Test @MainActor func trackDispatchConfirmsAndLaunchesOneTrackWorkerOnly() async throws {
        let calls = ActionCalls()
        var launched: [HolySessionLaunchSpec] = []
        let sessionID = UUID()
        let store = makeStore(calls: calls, client: fixtureClient(calls: calls) { _ in try trackStateJSON() },
                              launcher: { launched.append($0); return sessionID })
        store.workerRuntime = .claude
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        #expect(store.boardSections.first { $0.id == "next" }?.items.map(\.id) == ["mn-7a0000", "mn-7a0001"])
        let track = try #require(store.state?.item(id: "mn-7a0000"))
        #expect(track.kind == "track")
        #expect(store.workerRefusal(for: track) == nil)
        store.requestWorker(track)
        let pending = try #require(store.pendingDispatch)
        #expect(pending.item.id == "mn-7a0000")
        #expect(pending.confirmation.contains("for track mn-7a0000?"))
        #expect(launched.isEmpty)
        store.confirmWorker()
        try await eventually { !store.isDispatching }
        #expect(launched.count == 1)
        let spec = try #require(launched.first)
        #expect(spec.objective == "Claim and build mn-7a0000")
        #expect(spec.note == "mn-7a0000")
        #expect(spec.runtime == .claude)
        #expect(spec.workingDirectory == context.boardRoot)
        #expect(spec.command?.contains("First run: agent-do manna claim mn-7a0000") == true)
        #expect(spec.command?.contains("sealed handoff at .handoff/track.md") == true)
        for child in ["mn-7a0001", "mn-7a0002"] {
            #expect(spec.command?.contains(child) != true)
            #expect(store.dispatchFeedback(for: child) == nil)
            #expect(store.state?.item(id: child)?.claimedBy == nil)
        }
        #expect(store.dispatchFeedback(for: "mn-7a0000")?.sessionID == sessionID)
        #expect(store.dispatchFeedback(for: "mn-7a0000")?.isWaiting == true)
        #expect(await calls.values.allSatisfy { !$0.contains("manna claim") })
        #expect(store.workerRefusal(for: try #require(store.state?.item(id: "mn-7a0001"))) == nil)
        #expect(store.workerRefusal(for: try #require(store.state?.item(id: "mn-7a0002")))
                == "This item is not ready to claim (waiting).")
        store.dismiss()
    }

    /// Confirmation is permission for this exact track and work order. The
    /// canonical re-read before launch still refuses a track claimed elsewhere
    /// or resealed in the meantime.
    @Test(arguments: [("claimed", "codex-owner"), ("resealed", "The handoff changed")]) @MainActor
    func trackChangedDuringConfirmationPreventsSpawn(change: (String, String)) async throws {
        let (scenario, notice) = change
        let calls = ActionCalls()
        var spawns = 0
        let client = fixtureClient(calls: calls) { reads in
            guard reads > 1 else { return try trackStateJSON() }
            return try trackStateJSON(claimed: scenario == "claimed",
                                      trackDigest: scenario == "resealed" ? "sha256:resealed" : "sha256:track")
        }
        let store = makeStore(calls: calls, client: client, launcher: { _ in spawns += 1; return UUID() })
        store.prepare(context: context)
        try await requireBoardLoaded(store)
        store.requestWorker(try #require(store.state?.item(id: "mn-7a0000")))
        store.confirmWorker()
        try await eventually { store.dispatchNotice != nil }
        #expect(spawns == 0)
        #expect(store.dispatchNotice?.contains(notice) == true, "\(scenario): \(store.dispatchNotice ?? "")")
        #expect(store.dispatchFeedback(for: "mn-7a0000") == nil)
        #expect(await calls.values.allSatisfy { !$0.contains("manna claim") })
        store.dismiss()
    }

    /// Command-click stays navigation: a track id from scrollback selects the
    /// track row and nothing more. Dispatch still takes the button and the
    /// confirmation.
    @Test @MainActor func trackLinkSelectsWithoutDispatching() async throws {
        let calls = ActionCalls()
        var launches = 0
        let client = fixtureClient(calls: calls, locateReply: """
        {"success":true,"id":"mn-7a0000","examined":1,"unreadable":[],"absent":[],
         "matches":[{"name":"board","slug":"board","root":"\(context.boardRoot!)",
                     "type":"track","status":"open","title":"Alpha program"}]}
        """) { _ in try trackStateJSON() }
        let store = makeStore(calls: calls, client: client,
                              launcher: { _ in launches += 1; return UUID() })
        defer { store.dismiss() }
        store.openItemLink("mn-7a0000", from: context)
        try await eventually { !store.isResolvingItemLink }
        let selected = try #require(store.selectedItem, Comment(rawValue: store.dispatchNotice ?? "No selected track"))
        #expect(selected.id == "mn-7a0000" && selected.kind == "track")
        let navigation = await calls.values
        #expect(navigation.count == 2)
        #expect(navigation.first?.contains("manna locate mn-7a0000 --json") == true)
        #expect(navigation.last?.contains("manna state --json") == true)
        #expect(store.pendingDispatch == nil && launches == 0)
        store.confirmWorker()
        #expect(launches == 0)
        #expect(await calls.values.allSatisfy { !$0.contains("manna claim") })
        store.requestWorker(selected)
        #expect(store.pendingDispatch?.item.id == "mn-7a0000" && launches == 0)
    }

    /// Individual item dispatch is byte-for-byte what it was before tracks
    /// could pass: the same confirmation, the same brief, no track wording.
    @Test func realMannaCoreTrackRowsDecodeListAndGateAsTheCoreDerivesThem() throws {
        let payload = try JSONDecoder().decode(HolyMannaStatePayload.self, from: Data(realTrackStateJSON().utf8))
        #expect(payload.next.map(\.id) == ["mn-88a25d", "mn-9c53cb"])
        let ready = try #require(payload.item(id: "mn-88a25d"))
        #expect(ready.kind == "track" && ready.effective == "ready" && ready.handoffExists == true)
        #expect(HolyMannaWorkerDispatch.refusal(for: ready, context: context) == nil)
        let request = HolyMannaWorkerDispatch(item: ready, context: context, profile: .init(), defaultIsolation: "checkout")
        #expect(try request.fixtureLaunchSpec(executablePath: "/synthetic/codex").objective == "Claim and build mn-88a25d")
        #expect(HolyMannaDispatchFixture.plan(request).handoffDigest == ready.handoffDigest)
        let waiting = try #require(payload.item(id: "mn-a745b6"))
        #expect(HolyMannaWorkerDispatch.refusal(for: waiting, context: context) == "This track is not ready to claim (waiting).")
        #expect(HolyMannaWorkerDispatch.refusal(for: try #require(payload.item(id: "mn-9c53cb")), context: context) == nil)
        #expect(HolyMannaWorkerDispatch.refusal(for: try #require(payload.item(id: "mn-769096")), context: context)
                == "This item is not ready to claim (waiting).")
        let sections = HolyMannaBoardPresentation.sections(state: payload, filter: .live, track: nil, grep: "")
        #expect(sections.first { $0.id == "next" }?.items.map(\.id) == ["mn-88a25d", "mn-9c53cb"])
    }

}

private let context = HolyMannaBoardContext(boardRoot: "/synthetic/board", remoteHost: nil)

private func actionShell(_ script: String, shell: String = "/bin/sh", flags: [String] = ["-c"],
                         environment: [String: String] = [:]) async throws -> HolyMannaProcessOutput {
    try await HolyMannaProcessRunner.run(.init(executablePath: shell, arguments: flags + [script],
        currentDirectoryPath: nil, environment: environment, stdin: nil, displayCommand: "worker shell regression"), 10)
}

private func operatorCompletionFields(_ kind: String) -> [String: Any] {
    switch kind {
    case "open": return [:]
    case "blocked": return ["status": "blocked"]
    case "field-check": return ["title": "[FIELD CHECK] Verify release", "dispatch": ["actor": "operator"]]
    default:
        var fields: [String: Any] = [
            "status": "in_progress", "claimed_by": "codex-peer",
            "claimant": ["label": "Codex peer", "liveness": kind == "landed" ? "alive" : kind, "attention": "working"],
        ]
        if kind == "landed" {
            fields["commits"] = [["sha": "abc123", "at": "2026-11-26", "subject": "fix: landed work"]]
        }
        return fields
    }
}

private func operatorCompletionState(_ fields: [String: Any], landedAsk: Bool = false) throws -> String {
    try WarPlanFixtures.json(.firstBuilderClaimed, edit: { payload in
        if landedAsk {
            payload["drift"] = ["present": true, "count": 1, "kinds": ["landed_open": 1],
                                "findings": [["kind": "landed_open", "issue_id": WarPlanFixtures.IDs.interface,
                                              "evidence": "abc123"]]]
        }
    }, editRow: { row in
        guard row["id"] as? String == WarPlanFixtures.IDs.interface else { return }
        row.merge(fields) { _, replacement in replacement }
    })
}

private func itemJSON(id: String = "mn-123456", title: String = "ready work", kind: String = "item",
                      status: String = "open", claimant: String? = nil,
                      track: String? = nil, trackTitle: String? = nil) -> [String: Any] {
    var value: [String: Any] = ["id": id, "title": title, "title_plain": title, "status": status,
        "effective": status == "open" ? "ready" : status, "kind": kind, "decision": false,
        "blocked_by": [], "blockers": [], "dependents": [], "commits": [],
        "prompt": ".handoff/work.md", "handoff_digest": "sha256:synthetic", "handoff_exists": true]
    value["claimed_by"] = claimant
    value["track"] = track
    value["track_title"] = trackTitle
    return value
}

private func item(kind: String = "item", status: String = "open", claimant: String? = nil) throws -> HolyMannaBoardItem {
    try JSONDecoder().decode(HolyMannaBoardItem.self, from: JSONSerialization.data(
        withJSONObject: itemJSON(kind: kind, status: status, claimant: claimant)))
}

/// A paired track row as `agent-do manna state --json` shapes it (agent-do
/// 8e78689): kind and type both read "track", the derived `children` summary
/// rides along, and Holy reads none of it.
private func trackJSON(id: String = "mn-7a0000", title: String = "Alpha program", status: String = "open",
                       claimant: String? = nil) -> [String: Any] {
    var value: [String: Any] = ["id": id, "title": title, "title_plain": title, "status": status,
        "effective": status == "open" ? "ready" : (status == "in_progress" ? "active" : status),
        "kind": "track", "type": "track", "decision": false, "managed": NSNull(),
        "blocked_by": [], "blockers": [], "dependents": [], "commits": [], "relations": [],
        "prompt": ".handoff/track.md", "handoff_digest": "sha256:track", "handoff_exists": true,
        "children": ["total": 2, "done": 0, "open": 2, "eligible": ["mn-7a0001"], "next": "mn-7a0001", "held": [],
                     "waiting": [["id": "mn-7a0002", "blocked_by": ["mn-7a0001"], "missing": [], "cycle": false]],
                     "decisions": [], "dreams": 0, "added_since_claim": [], "stall": NSNull()]]
    value["claimed_by"] = claimant
    return value
}

private func track(overriding fields: [String: Any] = [:]) throws -> HolyMannaBoardItem {
    let row = trackJSON().merging(fields) { _, replacement in replacement }
    return try JSONDecoder().decode(HolyMannaBoardItem.self, from: JSONSerialization.data(withJSONObject: row))
}

/// The board `agent-do manna state --json` produced for a paired track on
/// 2026-11-04 (agent-do 8e78689), in synthetic ids: the ready track and its
/// eligible child both sit in `next`, the blocked child waits in a wave, and
/// the `tracks` bucket lists children only, never the track row itself.
private func trackStateJSON(claimed: Bool = false, trackDigest: String = "sha256:track") throws -> String {
    var track = trackJSON(status: claimed ? "in_progress" : "open", claimant: claimed ? "codex-owner" : nil)
    track["handoff_digest"] = trackDigest
    let first = itemJSON(id: "mn-7a0001", title: "first child", track: "mn-7a0000", trackTitle: "Alpha program")
    var second = itemJSON(id: "mn-7a0002", title: "second child", status: "blocked", track: "mn-7a0000", trackTitle: "Alpha program")
    second["effective"] = "waiting"
    second["blocked_by"] = ["mn-7a0001"]
    second["blockers"] = [["id": "mn-7a0001", "status": "open", "title": "first child"]]
    let value: [String: Any] = ["success": true, "generated_at": "now", "name": "board", "root": context.boardRoot!,
        "total": 3, "counts": [:], "status_counts": [:],
        "now": claimed ? [track] : [], "next": claimed ? [first] : [track, first],
        "waves": [["wave": 1, "items": [second]]], "dreams": [], "decisions": [], "peers": [], "attention": [:], "coord": [:],
        "tracks": [["id": "mn-7a0000", "title": "Alpha program", "status": claimed ? "in_progress" : "open", "items": [first, second]]],
        "drift": ["present": false, "count": 0, "kinds": [:], "findings": []],
        "git": ["dirty_paths": 0, "is_repo": true], "board": [:], "all": [track, first, second]]
    return String(bytes: try JSONSerialization.data(withJSONObject: value), encoding: .utf8)!
}

// Verbatim `all` rows from `agent-do manna state --json` on a scratch board, 2026-11-04 (agent-do 8e78689).
private let realReadyTrackRow = #"{"blocked_by":[],"blockers":[],"children":{"added_since_claim":[],"decisions":[],"done":0,"dreams":0,"eligible":["mn-9c53cb"],"held":[],"next":"mn-9c53cb","open":2,"stall":null,"total":2,"waiting":[{"blocked_by":["mn-9c53cb"],"cycle":false,"id":"mn-769096","missing":[]}]},"claimant":null,"commits":[],"created_at":"2026-11-04T17:16:22.229979Z","decision":false,"dependents":[],"description":"Ship the alpha program end to end","effective":"ready","handoff_digest":"sha256:417ff17d0985b9c6252d669c2ba0cd36cdd85e6731185b38f80f7d75af500ec1","handoff_exists":true,"id":"mn-88a25d","kind":"track","managed":null,"order":null,"prompt":".handoff/mn-88a25d-alpha-program.md","relations":[],"source":"track dispatch fixture","status":"open","title":"Alpha program","title_plain":"Alpha program","track_title":null,"type":"track","updated_at":"2026-11-04T17:16:22.245802Z"}"#
private let realEligibleChildRow = #"{"blocked_by":[],"blockers":[],"claimant":null,"commits":[],"created_at":"2026-11-04T17:16:22.651579Z","decision":false,"dependents":["mn-769096"],"description":"first child","effective":"ready","handoff_digest":"sha256:ab9e9efe86d7c51745aac989c6fb7720a074828f6dba61bd1f35e43ed5394b8f","handoff_exists":true,"id":"mn-9c53cb","kind":"item","managed":null,"order":null,"prompt":".handoff/mn-9c53cb-child-a.md","relations":[],"status":"open","title":"Child A","title_plain":"Child A","track":"mn-88a25d","track_title":"Alpha program","updated_at":"2026-11-04T17:16:22.666309Z"}"#
private let realBlockedChildRow = #"{"blocked_by":["mn-9c53cb"],"blockers":[{"id":"mn-9c53cb","status":"open","title":"Child A"}],"claimant":null,"commits":[],"created_at":"2026-11-04T17:16:23.058610Z","decision":false,"dependents":[],"description":"second child","effective":"waiting","handoff_digest":"sha256:d2b5c8daa74984413b8972b3dc0dbc25526d0de7f1acfd6256b41b06b15e596b","handoff_exists":true,"id":"mn-769096","kind":"item","managed":null,"order":null,"prompt":".handoff/mn-769096-child-b.md","relations":[],"status":"blocked","title":"Child B","title_plain":"Child B","track":"mn-88a25d","track_title":"Alpha program","updated_at":"2026-11-04T17:16:23.461398Z"}"#
private let realEmptyTrackRow = #"{"blocked_by":[],"blockers":[],"children":{"added_since_claim":[],"decisions":[],"done":0,"dreams":0,"eligible":[],"held":[],"next":null,"open":0,"stall":"no items in this track","total":0,"waiting":[]},"claimant":null,"commits":[],"created_at":"2026-11-04T17:16:23.798645Z","decision":false,"dependents":[],"description":"a track with no items","effective":"waiting","handoff_digest":"sha256:069e24f800c111568a18c2d370cd148b3f45f951017be6e009d96eae53054315","handoff_exists":true,"id":"mn-a745b6","kind":"track","managed":null,"order":null,"prompt":".handoff/mn-a745b6-empty-program.md","relations":[],"status":"open","title":"Empty program","title_plain":"Empty program","track_title":null,"type":"track","updated_at":"2026-11-04T17:16:23.812489Z"}"#

private func realTrackStateJSON() -> String {
    """
    {"success":true,"generated_at":"2026-11-04T17:16:25Z","name":"track-fixture","root":"\(context.boardRoot!)","total":4,
     "counts":{},"status_counts":{},"now":[],"next":[\(realReadyTrackRow),\(realEligibleChildRow)],
     "waves":[{"wave":1,"items":[\(realBlockedChildRow),\(realEmptyTrackRow)]}],
     "dreams":[],"decisions":[],"peers":[],"attention":{},"coord":{},
     "tracks":[{"id":"mn-88a25d","title":"Alpha program","status":"open","items":[\(realEligibleChildRow),\(realBlockedChildRow)]},
               {"id":"mn-a745b6","title":"Empty program","status":"open","items":[]}],
     "drift":{"present":false,"count":0,"kinds":{},"findings":[]},"git":{"dirty_paths":0,"is_repo":true},"board":{},
     "all":[\(realReadyTrackRow),\(realEligibleChildRow),\(realBlockedChildRow),\(realEmptyTrackRow)]}
    """
}

/// The synthetic board root is not on disk; store fixtures that dispatch into
/// it answer the directory check themselves. Real-directory tests use `.live`.
private let fixtureDirectoryProbe = HolyMannaWorkerDirectoryProbe { _, _ in true }

private func fixtureWorkerResolver() -> HolyMannaWorkerExecutableResolver {
    .init { runtime, host in "/\(host ?? "synthetic")/\(runtime.rawValue)" }
}

private func stateJSON(timestamp: String = "now", title: String = "ready work", claimed: Bool = false,
                       name: String = "board", root: String = context.boardRoot!,
                       responsibility: Any? = nil) throws -> String {
    var ready = itemJSON(title: title, status: claimed ? "in_progress" : "open", claimant: claimed ? "codex-owner" : nil)
    ready["responsibility"] = responsibility
    let done = itemJSON(id: "mn-abcdef", title: "finished work", status: "done")
    let value: [String: Any] = ["success": true, "generated_at": timestamp, "name": name, "root": root,
        "total": 2, "counts": [:], "status_counts": [:], "now": claimed ? [ready] : [], "next": claimed ? [] : [ready], "waves": [],
        "dreams": [], "decisions": [], "tracks": [], "peers": [], "attention": [:], "coord": [:],
        "drift": ["present": false, "count": 0, "kinds": [:], "findings": []],
        "git": ["dirty_paths": 0, "is_repo": true], "board": [:], "all": [ready, done]]
    return String(bytes: try JSONSerialization.data(withJSONObject: value), encoding: .utf8)!
}

private func fixtureQuestion(timestamp: String = "now", title: String = "ready work",
                             question: String = "what is ready?", model: String = "opus",
                             source: HolyIntelligenceSource = .auto, effort: String = "high") throws -> HolyMannaBoardQuestion {
    let state = try JSONDecoder().decode(HolyMannaStatePayload.self, from: Data(stateJSON(timestamp: timestamp, title: title).utf8))
    return try .init(question: question, state: state, context: context, selection: .init(source: source, model: model, effort: effort))
}

private actor ActionCalls {
    var values: [String] = []
    func record(_ value: String) { values.append(value) }
    func stateReadCount() -> Int { values.filter { $0.contains("manna state") }.count }
}

private func fixtureClient(calls: ActionCalls, claimAfterFirstRead: Bool = false,
                           name: String = "board", root: String = context.boardRoot!,
                           locateReply: String? = nil,
                           stateReply: (@Sendable (Int) async throws -> String)? = nil) -> HolyMannaBoardClient {
    let identity = HolyMannaActorIdentityStore(fileURL: FileManager.default.temporaryDirectory
        .appendingPathComponent("holy-board-actions-\(UUID()).json"))
    return HolyMannaBoardClient(identityStore: identity) { invocation, _ in
        await calls.record(invocation.displayCommand)
        if invocation.displayCommand.contains("manna locate") {
            guard let locateReply else { throw HolyMannaAskError.unavailable("No synthetic locate reply") }
            return .init(stdout: locateReply, stderr: "", exitCode: 0)
        }
        if invocation.displayCommand.contains("estate") {
            throw HolyMannaAskError.unavailable("No synthetic estate")
        }
        let reads = await calls.stateReadCount()
        if let stateReply {
            return .init(stdout: try await stateReply(reads), stderr: "", exitCode: 0)
        }
        return .init(stdout: try stateJSON(claimed: claimAfterFirstRead && reads > 1, name: name, root: root),
                     stderr: "", exitCode: 0)
    }
}

private actor DispatchReadGate {
    private var isReleased = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isReleased else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        isReleased = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

@MainActor private func makeStore(
    calls: ActionCalls,
    asker: any HolyMannaBoardAsking = HolyMannaBoardAskService { _ in "answer" },
    timeout: Duration = .seconds(60),
    resolver: HolyMannaWorkerExecutableResolver = fixtureWorkerResolver(),
    directoryProbe: HolyMannaWorkerDirectoryProbe = fixtureDirectoryProbe,
    worktrees: HolyMannaWorkerWorktrees = fixtureWorktrees,
    workerDefaults: UserDefaults = ActionWorkerDefaults(),
    client: HolyMannaBoardClient? = nil,
    launcher: (@MainActor (HolySessionLaunchSpec) throws -> UUID)? = nil
) -> HolyMannaBoardModeStore {
    HolyMannaBoardModeStore(workerPlanner: .fixture, client: client ?? fixtureClient(calls: calls), asker: asker, askTimeout: timeout,
                           workerLauncher: launcher, workerExecutableResolver: resolver,
                           workerDirectoryProbe: directoryProbe, workerWorktrees: worktrees, workerDefaults: workerDefaults, prewarmer: ActionPrewarmer())
}

/// Each fixture owns a real preferences domain, including its cleanup. No
/// worker selection test reads or writes the operator's saved Board profile.
private final class ActionWorkerDefaults: UserDefaults, @unchecked Sendable {
    private let domain = "HolyMannaBoardActionsTests.\(UUID().uuidString)"

    init() { super.init(suiteName: domain)! }

    deinit { removePersistentDomain(forName: domain) }
}

private struct ActionPrewarmer: HolyMannaBoardPrewarming {
    func enqueueFocused(_ payload: HolyMannaStatePayload, context: HolyMannaBoardContext,
                        allowGeneration: Bool, usageGuardReason: String?, sink: @escaping HolyMannaWarmSink) async {}
    func enqueueEstate(_ payload: HolyMannaEstatePayload, baseContext: HolyMannaBoardContext,
                       focusedRoot: String?, allowGeneration: Bool, usageGuardReason: String?, sink: @escaping HolyMannaWarmSink) async {}
    func waitUntilIdle() async {}
}

private struct SlowAnswer: HolyMannaBoardAsking {
    func answer(_ request: HolyMannaBoardQuestion) async throws -> HolyMannaBoardAnswer {
        // Deliberately finishes after cancellation to exercise the store's generation guard.
        try? await Task.sleep(for: .milliseconds(50))
        return .validated("mn-123456", for: request)
    }
}

@MainActor private func eventually(_ predicate: () -> Bool) async throws {
    for _ in 0..<200 {
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(predicate(), "Synthetic operation did not settle")
}

@MainActor private func requireBoardLoaded(_ store: HolyMannaBoardModeStore) async throws {
    try await eventually { store.state != nil || store.boardFailure != nil }
    try #require(store.boardFailure == nil, Comment(rawValue: store.boardFailure ?? "Board read completed"))
    _ = try #require(store.state)
}

private actor DelayedExecutableProbe {
    private(set) var calls = 0
    private(set) var finished = false

    func resolve(_ result: String?) async -> String? {
        calls += 1
        // Keep the I/O boundary suspended so the other callers reenter the resolver.
        try? await Task.sleep(for: .milliseconds(50))
        finished = true
        return result
    }
}

private func checkConcurrentLookup(result: String?) async {
    let probe = DelayedExecutableProbe()
    let resolver = HolyBoardExecutableResolver { await probe.resolve(result) }
    await withTaskGroup(of: Void.self) { group in
        for _ in 0..<16 {
            group.addTask {
                let path = await resolver.binaryPath()
                #expect(await probe.finished, "A pending lookup must never appear to be a missing executable")
                #expect(path == result)
            }
        }
    }
    #expect(await resolver.binaryPath() == result)
    #expect(await probe.calls == 1)
}

/// Runs production processes in a private board and HOME. No canned CLI replies
/// or production authentication switches are used by these opt-in cross-repo tests.
private struct MannaOperatorCandidateFixture: Sendable {
    let root: URL
    let home: URL
    let binary: String
    let identityStore: HolyMannaActorIdentityStore

    init() async throws {
        binary = try #require(ProcessInfo.processInfo.environment["HOLY_MANNA_CANDIDATE_AGENT_DO"])
        let state = try HolyRestoreTestIsolation.stateDirectory()
        home = state.appendingPathComponent("manna-operator-\(UUID().uuidString)", isDirectory: true)
        root = home.appendingPathComponent("board", isDirectory: true)
        let actor = home.appendingPathComponent("Library/Application Support/org.holyghostty.app/HolyGhostty/manna-actor.json")
        try FileManager.default.createDirectory(at: actor.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        identityStore = HolyMannaActorIdentityStore(fileURL: actor)
        _ = try await identityStore.identity()
        let git = try await command(["init", "-q"], executable: "/usr/bin/git")
        #expect(git.exitCode == 0)
        let initialized = try await command(["manna", "init"])
        #expect(initialized.exitCode == 0, Comment(rawValue: initialized.stdout + initialized.stderr))
    }

    func create(_ title: String) async throws -> String {
        let dispatch = title == "[FIELD CHECK]" ? ["--actor", "operator"] : []
        let result = try await command(["manna", "create", title] + dispatch)
        try #require(result.exitCode == 0, Comment(rawValue: result.stdout + result.stderr))
        let rows = try String(contentsOf: root.appendingPathComponent(".manna/issues.jsonl"), encoding: .utf8)
        for line in rows.split(separator: "\n") {
            let row = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            if row["title"] as? String == title {
                if title == "[FIELD CHECK]" {
                    #expect((row["dispatch"] as? [String: Any])?["actor"] as? String == "operator")
                }
                return try #require(row["id"] as? String)
            }
        }
        throw HolyMannaBoardClientError.launchFailed("Candidate CLI did not create fixture item")
    }

    func command(_ arguments: [String], executable: String? = nil,
                 environment: [String: String] = [:], timeout: TimeInterval = 60) async throws -> HolyMannaProcessOutput {
        try await run(.init(executablePath: executable ?? binary, arguments: arguments, currentDirectoryPath: root.path,
            environment: environment, stdin: nil, displayCommand: "candidate fixture " + arguments.joined(separator: " ")),
            timeout: timeout)
    }

    func run(_ invocation: HolyMannaProcessInvocation, timeout: TimeInterval) async throws -> HolyMannaProcessOutput {
        var environment = invocation.environment
        environment["HOME"] = home.path
        environment["AGENT_DO_HOME"] = home.appendingPathComponent(".agent-do").path
        environment["PATH"] = "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        let owned = HolyMannaProcessInvocation(executablePath: invocation.executablePath, arguments: invocation.arguments,
            currentDirectoryPath: invocation.currentDirectoryPath, environment: environment,
            stdin: invocation.stdin, displayCommand: invocation.displayCommand)
        return try await HolyMannaProcessRunner.run(owned, timeout)
    }
}

private let fixtureWorktrees = HolyMannaWorkerWorktrees { _, root, item, _, _ in
    ["path": root + "/.dev/worktrees/manna-" + item, "created": "false", "zpc_store": root + "/.zpc"]
}

private actor WorktreeCalls {
    var actions: [String] = []
    func record(_ action: String) { actions.append(action) }
}
