import Foundation
import Testing
@testable import Ghostty

struct HolyTmuxAgentStateMonitorTests {
    @MainActor
    @Test func holyOnlyRosterMonitorsBothSocketsOnLocalAndRemoteHosts() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let app = try #require(fixture.host.ghostty.app)
        let sessions = [false, true].map { remote in
            var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Holy Ghostty")
            spec.tmux = .init(socketName: "holy", sessionName: remote ? "remote" : "local", createIfMissing: false)
            if remote { spec.transport = .init(kind: .ssh, hostLabel: "Fixture", sshDestination: "fixture.invalid") }
            return HolySession(record: .init(launchSpec: spec), app: app, environment: fixture.viewers.environment)
        }
        fixture.store.applySessionStoreStateForTesting(.init(sessions: sessions, savedTemplates: [], archivedSessions: [],
            selectedSessionID: sessions.first?.id, selectedArchivedSessionID: nil))
        let endpoints = fixture.store.monitoredAgentStateEndpoints
        for location: HolyTmuxAgentStateEndpoint.Location in [.local, .remote(sshDestination: "fixture.invalid")] {
            #expect(endpoints.contains { $0.location == location && $0.socketName == nil })
            #expect(endpoints.contains { $0.location == location && $0.socketName == "holy" })
        }
        #expect(endpoints.count == 4)
        // An absent default server is failed evidence, never a roster removal
        // or a surfaced Host error. The next ordinary poll may discover it.
        let endpoint = try #require(endpoints.first { $0.location == .local && $0.socketName == nil })
        fixture.store.applyAgentStateSnapshotForTesting(.init(endpoint: endpoint, observedAt: .now, observations: [:],
            failure: .init(kind: .commandFailed, context: "no server running")))
        #expect(fixture.store.sessions.map(\.id) == sessions.map(\.id))
        #expect(fixture.store.observedConvergeTask == nil)
        #expect(fixture.store.localTmuxDiscoveryError == nil)
    }

    @MainActor
    @Test func unknownWorkerBurstCoalescesAndArchivedWorkerDoesNotRequestConvergence() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.store.observedConvergeTask?.cancel(); fixture.close() }
        let endpoint = localEndpoint(socketName: nil)
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Holy Ghostty")
        spec.tmux = .init(socketName: "default", sessionName: "manna-worker-mn-123456-abcdef", createIfMissing: false)
        let session = HolySession(record: .init(launchSpec: spec), app: try #require(fixture.host.ghostty.app),
                                  environment: fixture.viewers.environment)
        fixture.store.applySessionStoreStateForTesting(.init(sessions: [], savedTemplates: [],
            archivedSessions: [session.archiveSnapshot()], selectedSessionID: nil, selectedArchivedSessionID: nil))
        func snapshot(_ name: String) throws -> HolyTmuxAgentStateSnapshot {
            .init(endpoint: endpoint, observedAt: observedAt,
                observations: try HolyTmuxAgentStateMonitor.parse(stdout: row(session: name, pane: "%1", wire: nil),
                    endpoint: endpoint, observedAt: observedAt), failure: nil)
        }
        fixture.store.applyAgentStateSnapshotForTesting(try snapshot("manna-worker-mn-123456-abcdef"))
        fixture.store.applyAgentStateSnapshotForTesting(try snapshot("ordinary-terminal"))
        #expect(fixture.store.observedConvergeTask == nil)
        fixture.store.applyAgentStateSnapshotForTesting(try snapshot("manna-worker-mn-654321-abcdef"))
        let pending = try #require(fixture.store.observedConvergeTask)
        for index in 0..<12 {
            fixture.store.applyAgentStateSnapshotForTesting(try snapshot("holy-worker-\(index)"))
        }
        #expect(fixture.store.observedConvergeTask == pending)
        #expect(HolyWorkspaceStore.shouldStartConverge(now: observedAt, lastStartedAt: observedAt,
            isRunning: false, reason: .observation))
        #expect(!HolyWorkspaceStore.shouldStartConverge(now: observedAt, lastStartedAt: nil,
            isRunning: true, reason: .observation))
    }

    private let hostID = UUID(uuidString: "88A70BD5-A783-4CD3-9727-69C34450D719")!
    private let observedAt = Date(timeIntervalSince1970: 1_752_500_000)

    @Test func localPlanIsOneGroupedListPanesQueryForTheExactSocket() throws {
        let endpoint = localEndpoint(socketName: "holy state")
        let plan = try HolyTmuxAgentStateMonitor.commandPlan(for: endpoint)
        let command = try #require(plan.arguments.last)

        #expect(plan.executablePath == "/bin/zsh")
        #expect(plan.arguments.first == "-lc")
        #expect(plan.arguments.count == 2)
        #expect(command.hasPrefix("unset TMUX TMUX_PANE TMUX_TMPDIR; exec 'python3'"))
        #expect(command.contains("[\"tmux\",\"-L\",\"holy state\"]"))
        #expect(command.contains("'monitor'"))
        #expect(command.components(separatedBy: "list-panes").count == 2)
        #expect(!command.contains("show-options"))
        #expect(command.contains("host_indicator_state"))
        #expect(plan.scrubLocalTmuxEnvironment)
        #expect(endpoint.pollInterval == 1)
        #expect(endpoint.commandTimeout < endpoint.pollInterval)
    }

    @Test func localPlanFindsProfileTmuxWhenInheritedPathLacksHomebrew() async throws {
        let fileManager = FileManager.default
        let fixtureURL = fileManager.temporaryDirectory
            .appendingPathComponent("holy-tmux-monitor-\(UUID().uuidString)", isDirectory: true)
        let binURL = fixtureURL.appendingPathComponent("bin", isDirectory: true)
        try fileManager.createDirectory(
            at: binURL,
            withIntermediateDirectories: true
        )
        defer { try? fileManager.removeItem(at: fixtureURL) }

        try "export PATH=\"$ZDOTDIR/bin:$PATH\"\n".write(
            to: fixtureURL.appendingPathComponent(".zprofile"),
            atomically: true,
            encoding: .utf8
        )
        let fakeTmuxURL = binURL.appendingPathComponent("tmux")
        try """
        #!/bin/sh
        {
          printf '<%s>\\n' "$@"
          printf 'TMUX=%s\\n' "${TMUX-unset}"
          printf 'TMUX_PANE=%s\\n' "${TMUX_PANE-unset}"
          printf 'TMUX_TMPDIR=%s\\n' "${TMUX_TMPDIR-unset}"
        } >> "$ZDOTDIR/tmux-trace"
        python3 -c 'print("\\x1f".join(["socket", "fixture", "$1", "%1", "0", "0"] + [""] * 12))'
        """.write(to: fakeTmuxURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeTmuxURL.path
        )

        let plan = try HolyTmuxAgentStateMonitor.commandPlan(
            for: localEndpoint(socketName: "holy state")
        )
        var inheritedEnvironment = ProcessInfo.processInfo.environment
        inheritedEnvironment["HOME"] = fixtureURL.path
        inheritedEnvironment["ZDOTDIR"] = fixtureURL.path
        inheritedEnvironment["PATH"] = "/usr/bin:/bin"
        inheritedEnvironment["TMUX"] = "ambient-server"
        inheritedEnvironment["TMUX_PANE"] = "%99"
        inheritedEnvironment["TMUX_TMPDIR"] = "/ambient/tmux"

        let result = await HolyTmuxAgentStateMonitor.run(
            plan: plan,
            timeout: 6,
            inheritedEnvironment: inheritedEnvironment
        )
        switch result {
        case let .completed(stdout, stderr, exitCode, outputOverflowed):
            #expect(exitCode == 0)
            #expect(stderr.isEmpty)
            #expect(!outputOverflowed)
            let trace = try String(contentsOf: fixtureURL.appendingPathComponent("tmux-trace"), encoding: .utf8)
            #expect(stdout.hasPrefix("fixture\u{1F}%1"))
            #expect(trace.components(separatedBy: "<list-panes>").count == 2)
            #expect(trace.contains("<holy state>"))
            #expect(trace.contains("<list-panes>"))
            #expect(trace.contains("#{@holy_agent_state_v1}"))
            #expect(trace.contains("TMUX=unset"))
            #expect(trace.contains("TMUX_PANE=unset"))
            #expect(trace.contains("TMUX_TMPDIR=unset"))
        case .launchFailed:
            Issue.record("Login-shell tmux fixture failed to launch")
        case .timedOut:
            Issue.record("Login-shell tmux fixture timed out")
        }
    }

    @Test func remoteMonitorCannotBuildALegacySshPollingCommand() {
        let endpoint = HolyTmuxAgentStateEndpoint(hostID: hostID, hostLabel: "Build Host",
            location: .remote(sshDestination: "build@example.test"), socketName: "holy")
        #expect(throws: HolyTmuxAgentStateMonitorFailure.self) {
            _ = try HolyTmuxAgentStateMonitor.commandPlan(for: endpoint)
        }
        #expect(endpoint.pollInterval == 0.75)
        #expect(endpoint.pollInterval + endpoint.commandTimeout < 2)
    }

    @Test func duplicatePaneProducersCollapseToOneValidEnvelope() throws {
        let wire = try envelope(
            lifecycle: .finished,
            timestamp: 1_752_500_123_456,
            token: "event-1"
        ).wireValue
        let output = [
            row(session: "alpha", pane: "%1", wire: wire),
            row(session: "alpha", pane: "%2", wire: wire),
            row(session: "alpha", pane: "%3", wire: nil),
        ].joined(separator: "\n")

        let observations = try parse(output)
        let observation = try #require(observations.values.first)

        #expect(observations.count == 1)
        #expect(observation.integrity == .valid)
        #expect(observation.envelope?.eventToken == "event-1")
        #expect(observation.rawWireValue == wire)
        #expect(observation.paneIDs == ["%1", "%2", "%3"])
        #expect(observation.observedAt == observedAt)
    }

    @Test func newerValidPaneProducerSupersedesStaleValue() throws {
        let first = try envelope(
            lifecycle: .working,
            timestamp: 1_752_500_123_456,
            token: "event-1"
        ).wireValue
        let second = try envelope(
            lifecycle: .needsUser,
            timestamp: 1_752_500_123_457,
            token: "event-2"
        ).wireValue
        let observations = try parse([
            row(session: "alpha", pane: "%1", wire: first),
            row(session: "alpha", pane: "%2", wire: second),
        ].joined(separator: "\n"))
        let observation = try #require(observations.values.first)

        #expect(observation.integrity == .valid)
        #expect(observation.envelope?.eventToken == "event-2")
        #expect(observation.rawWireValue == second)
    }

    @Test func equalFormatAndTimestampDisagreementStillFailsClosed() throws {
        let first = try envelope(
            lifecycle: .working,
            timestamp: 1_752_500_123_456,
            token: "event-1"
        ).wireValue
        let second = try envelope(
            lifecycle: .needsUser,
            timestamp: 1_752_500_123_456,
            token: "event-2"
        ).wireValue
        let observations = try parse([
            row(session: "alpha", pane: "%1", wire: first),
            row(session: "alpha", pane: "%2", wire: second),
        ].joined(separator: "\n"))
        let observation = try #require(observations.values.first)

        #expect(observation.integrity == .conflicting)
        #expect(observation.envelope == nil)
        #expect(observation.rawWireValue == nil)
    }

    @Test func conflictingRegisterSelfHealsWhenOneProducerAdvances() throws {
        let first = try envelope(
            lifecycle: .working,
            timestamp: 1_752_500_123_456,
            token: "event-1"
        ).wireValue
        let tied = try envelope(
            lifecycle: .needsUser,
            timestamp: 1_752_500_123_456,
            token: "event-2"
        ).wireValue
        let healed = try envelope(
            lifecycle: .idle,
            timestamp: 1_752_500_123_457,
            token: "event-3"
        ).wireValue

        let conflict = try parse([
            row(session: "alpha", pane: "%1", wire: first),
            row(session: "alpha", pane: "%2", wire: tied),
        ].joined(separator: "\n")).values.first
        let nextPoll = try parse([
            row(session: "alpha", pane: "%1", wire: first),
            row(session: "alpha", pane: "%2", wire: healed),
        ].joined(separator: "\n")).values.first

        #expect(conflict?.integrity == .conflicting)
        #expect(nextPoll?.integrity == .valid)
        #expect(nextPoll?.envelope?.eventToken == "event-3")
    }

    @Test func identifiedWireSupersedesLegacyBlankSessionShape() throws {
        // The legacy pane is deliberately one millisecond newer. Identified
        // hook state has stronger format authority than migration residue.
        let legacy = try envelope(
            lifecycle: .working,
            timestamp: 1_752_500_123_457,
            token: "legacy"
        ).wireValue
        let identified = try envelope(
            lifecycle: .idle,
            timestamp: 1_752_500_123_456,
            token: "identified",
            sessionID: "0b15c3a3-1d98-4498-96fd-a6dc20d4a521"
        ).wireValue
        let observations = try parse([
            row(session: "alpha", pane: "%1", wire: legacy),
            row(session: "alpha", pane: "%2", wire: identified),
        ].joined(separator: "\n"))
        let observation = try #require(observations.values.first)

        #expect(observation.integrity == .valid)
        #expect(observation.envelope?.eventToken == "identified")
        #expect(observation.envelope?.sessionID == "0b15c3a3-1d98-4498-96fd-a6dc20d4a521")
        #expect(observation.rawWireValue == identified)
    }

    @Test func laterEndedStateDoesNotEraseDurableFinishedEnvelope() throws {
        let finished = try envelope(
            lifecycle: .finished,
            timestamp: 1_752_500_123_456,
            token: "finish-1"
        ).wireValue
        let ended = try envelope(
            lifecycle: .ended,
            timestamp: 1_752_500_123_457,
            token: "ended-1"
        ).wireValue
        let observations = try parse(row(
            session: "alpha",
            pane: "%1",
            wire: ended,
            lastFinishedWire: finished
        ))
        let observation = try #require(observations.values.first)

        #expect(observation.integrity == .valid)
        #expect(observation.envelope?.lifecycle == .ended)
        #expect(observation.lastFinishedEnvelope?.lifecycle == .finished)
        #expect(observation.lastFinishedEnvelope?.eventToken == "finish-1")
    }

    @Test func laterLifecycleDoesNotEraseDurableHumanUseOrSharedSeenState() throws {
        let prompt = try HolyAgentStateEnvelope(
            source: "future-harness.v1",
            lifecycle: .working,
            occurredAtMilliseconds: 1_752_500_123_456,
            eventToken: "prompt-1",
            reasonCode: HolySessionAttentionMetadata.humanUseReasonCode
        ).wireValue
        let ended = try envelope(
            lifecycle: .ended,
            timestamp: 1_752_500_123_458,
            token: "ended-1"
        ).wireValue
        let seen = try #require(HolyAgentSeenState.seen(
            acknowledgingEventAtMilliseconds: 1_752_500_123_457,
            at: Date(timeIntervalSince1970: 1_752_500_124),
            after: nil
        ))

        let observations = try parse(row(
            session: "alpha",
            pane: "%1",
            wire: ended,
            lastUsedWire: prompt,
            seen: seen.wireValue
        ))
        let observation = try #require(observations.values.first)

        #expect(observation.lastUsedEnvelope?.eventToken == "prompt-1")
        #expect(observation.rawLastUsedWireValue == prompt)
        #expect(observation.seenState == seen)
    }

    @Test func malformedOrConflictingSharedSeenStateFailsClosed() throws {
        let malformed = try parse(row(
            session: "alpha",
            pane: "%1",
            wire: nil,
            seen: "v2|seen|1752500123456|1752500124000"
        ))
        #expect(malformed.values.first?.seenState == nil)

        let conflicting = try parse([
            row(session: "alpha", pane: "%1", wire: nil, seen: "v1|seen|1752500123456|1752500124000"),
            row(session: "alpha", pane: "%2", wire: nil, seen: "v1|unread||1752500124001"),
        ].joined(separator: "\n"))
        #expect(conflicting.values.first?.seenState == nil)

        let mixedScope = try parse([
            row(session: "alpha", pane: "%1", wire: nil, seen: "v1|seen|1752500123456|1752500124000"),
            row(session: "alpha", pane: "%2", wire: nil),
        ].joined(separator: "\n"))
        #expect(mixedScope.values.first?.seenState == nil)
    }

    @Test func newestFinishedRegisterSupersedesStalePaneValue() throws {
        let stale = try envelope(
            lifecycle: .finished,
            timestamp: 1_752_500_123_456,
            token: "finish-old"
        ).wireValue
        let newest = try envelope(
            lifecycle: .finished,
            timestamp: 1_752_500_123_457,
            token: "finish-new"
        ).wireValue
        let observations = try parse([
            row(session: "alpha", pane: "%1", wire: nil, lastFinishedWire: stale),
            row(session: "alpha", pane: "%2", wire: nil, lastFinishedWire: newest),
        ].joined(separator: "\n"))
        let observation = try #require(observations.values.first)

        #expect(observation.integrity == .valid)
        #expect(observation.lastFinishedEnvelope?.eventToken == "finish-new")
        #expect(observation.rawLastFinishedWireValue == newest)
    }

    @Test func malformedLatestCannotEraseIndependentValidFinish() throws {
        let finished = try envelope(
            lifecycle: .finished,
            timestamp: 1_752_500_123_456,
            token: "finish-1"
        ).wireValue
        let observations = try parse(row(
            session: "alpha",
            pane: "%1",
            wire: "v999|future-format",
            lastFinishedWire: finished
        ))
        let observation = try #require(observations.values.first)

        #expect(observation.integrity == .invalid)
        #expect(observation.envelope == nil)
        #expect(observation.lastFinishedEnvelope?.eventToken == "finish-1")
    }

    @Test func malformedFinishedRegisterCannotPoisonValidLatestState() throws {
        let current = try envelope(
            lifecycle: .working,
            timestamp: 1_752_500_123_457,
            token: "working-1"
        ).wireValue
        let observations = try parse(row(
            session: "alpha",
            pane: "%1",
            wire: current,
            lastFinishedWire: "not-a-finish"
        ))
        let observation = try #require(observations.values.first)

        #expect(observation.integrity == .invalid)
        #expect(observation.envelope?.eventToken == "working-1")
        #expect(observation.lastFinishedEnvelope == nil)
    }

    @Test func validAndMalformedProducersAlsoFailClosed() throws {
        let valid = try envelope(
            lifecycle: .working,
            timestamp: 1_752_500_123_456,
            token: "event-1"
        ).wireValue
        let observations = try parse([
            row(session: "alpha", pane: "%1", wire: valid),
            row(session: "alpha", pane: "%2", wire: "not-an-envelope"),
        ].joined(separator: "\n"))
        let observation = try #require(observations.values.first)

        #expect(observation.integrity == .conflicting)
        #expect(observation.envelope == nil)
        #expect(observation.rawWireValue == nil)
    }

    @Test func validAndMalformedFinishedProducersHideRawCandidates() throws {
        let valid = try envelope(
            lifecycle: .finished,
            timestamp: 1_752_500_123_456,
            token: "finish-1"
        ).wireValue
        let observations = try parse([
            row(
                session: "alpha",
                pane: "%1",
                wire: nil,
                lastFinishedWire: valid
            ),
            row(
                session: "alpha",
                pane: "%2",
                wire: nil,
                lastFinishedWire: "not-an-envelope"
            ),
        ].joined(separator: "\n"))
        let observation = try #require(observations.values.first)

        #expect(observation.integrity == .conflicting)
        #expect(observation.lastFinishedEnvelope == nil)
        #expect(observation.rawLastFinishedWireValue == nil)
    }

    @Test func stoppedGenerationCannotPublishAnInFlightSnapshot() async throws {
        let endpoint = localEndpoint(socketName: "old")
        let provider = ControlledSnapshotSource()
        let recorder = await MainActor.run {
            HolyTmuxAgentStateSnapshotRecorder()
        }
        let monitor = HolyTmuxAgentStateMonitor { endpoint in
            await provider.snapshot(for: endpoint)
        }

        await monitor.start(endpoints: [endpoint]) { snapshot in
            recorder.record(snapshot)
        }
        await provider.waitUntilRequested(socketName: "old")
        await monitor.stop()
        await provider.resume(snapshot(for: endpoint), socketName: "old")
        try await Task.sleep(for: .milliseconds(100))

        let deliveredSockets = await MainActor.run { recorder.socketNames }
        #expect(deliveredSockets.isEmpty)
    }

    @Test func replacedGenerationCannotPublishIntoNewConfiguration() async throws {
        let oldEndpoint = localEndpoint(socketName: "old")
        let currentEndpoint = localEndpoint(socketName: "current")
        let provider = ControlledSnapshotSource()
        let recorder = await MainActor.run {
            HolyTmuxAgentStateSnapshotRecorder()
        }
        let monitor = HolyTmuxAgentStateMonitor { endpoint in
            await provider.snapshot(for: endpoint)
        }

        await monitor.start(endpoints: [oldEndpoint]) { snapshot in
            recorder.record(snapshot)
        }
        await provider.waitUntilRequested(socketName: "old")

        await monitor.start(endpoints: [currentEndpoint]) { snapshot in
            recorder.record(snapshot)
        }
        await provider.waitUntilRequested(socketName: "current")
        await provider.resume(snapshot(for: oldEndpoint), socketName: "old")
        await provider.resume(snapshot(for: currentEndpoint), socketName: "current")
        try await Task.sleep(for: .milliseconds(100))
        await monitor.stop()

        let deliveredSockets = await MainActor.run { recorder.socketNames }
        #expect(deliveredSockets == ["current"])
    }

    @Test func callerGenerationRejectsOutOfOrderConfigurationTasks() async throws {
        let staleEndpoint = localEndpoint(socketName: "stale")
        let currentEndpoint = localEndpoint(socketName: "current")
        let provider = ControlledSnapshotSource()
        let recorder = await MainActor.run {
            HolyTmuxAgentStateSnapshotRecorder()
        }
        let monitor = HolyTmuxAgentStateMonitor { endpoint in
            await provider.snapshot(for: endpoint)
        }

        await monitor.start(endpoints: [currentEndpoint], requestedGeneration: 2) { snapshot in
            recorder.record(snapshot)
        }
        await provider.waitUntilRequested(socketName: "current")
        await monitor.start(endpoints: [staleEndpoint], requestedGeneration: 1) { snapshot in
            recorder.record(snapshot)
        }
        await provider.resume(snapshot(for: currentEndpoint), socketName: "current")
        try await Task.sleep(for: .milliseconds(100))
        await monitor.stop()

        let requestedSockets = await provider.requestedSocketNames
        let deliveredSockets = await MainActor.run { recorder.socketNames }
        #expect(!requestedSockets.contains("stale"))
        #expect(deliveredSockets == ["current"])
    }

    @Test func invalidOnlyAndEmptySessionsRemainExplicitlyUnknown() throws {
        let observations = try parse([
            row(session: "invalid", pane: "%1", wire: "not-an-envelope"),
            row(session: "empty", pane: "%2", wire: nil),
        ].joined(separator: "\n"))
        let invalidKey = HolyTmuxAgentStateObservationKey(
            hostID: hostID,
            socketName: "holy",
            sessionName: "invalid"
        )
        let emptyKey = HolyTmuxAgentStateObservationKey(
            hostID: hostID,
            socketName: "holy",
            sessionName: "empty"
        )

        #expect(observations[invalidKey]?.integrity == .invalid)
        #expect(observations[invalidKey]?.rawWireValue == "not-an-envelope")
        #expect(observations[invalidKey]?.envelope == nil)
        #expect(observations[emptyKey]?.integrity == .noState)
        #expect(observations[emptyKey]?.rawWireValue == nil)
        #expect(observations[emptyKey]?.envelope == nil)
    }

    // Producer-process evidence: known only for a single unambiguous
    // producer pane. A dead pane proves exit; a shell may be a tool child.
    @Test func producerProcessEvidenceReadsTheProducerPaneForeground() throws {
        let working = try envelope(
            lifecycle: .working,
            timestamp: 1_752_500_123_456,
            token: "working-1"
        ).wireValue

        let alive = try parse(row(session: "alpha", pane: "%1", wire: working, command: "claude.exe"))
        #expect(alive.values.first?.producerHasLiveProcess == true)

        let fellBackToShell = try parse(row(session: "alpha", pane: "%1", wire: working, command: "zsh"))
        #expect(fellBackToShell.values.first?.producerHasLiveProcess == nil)

        let deadPane = try parse(row(session: "alpha", pane: "%1", wire: working, dead: true, command: "claude.exe"))
        #expect(deadPane.values.first?.producerHasLiveProcess == false)

        let unknownCommand = try parse(row(session: "alpha", pane: "%1", wire: working))
        #expect(unknownCommand.values.first?.producerHasLiveProcess == nil)

        let withActivity = try parse(row(
            session: "alpha",
            pane: "%1",
            wire: working,
            command: "claude.exe",
            activityAt: 1_752_500_100
        ))
        #expect(withActivity.values.first?.producerLastOutputAt
            == Date(timeIntervalSince1970: 1_752_500_100))
        #expect(unknownCommand.values.first?.producerLastOutputAt == nil)

        let ambiguousProducers = try parse([
            row(session: "alpha", pane: "%1", wire: working, command: "claude.exe"),
            row(session: "alpha", pane: "%2", wire: working, command: "zsh"),
        ].joined(separator: "\n"))
        #expect(ambiguousProducers.values.first?.producerHasLiveProcess == nil)

        let noState = try parse(row(session: "alpha", pane: "%1", wire: nil, command: "claude.exe"))
        #expect(noState.values.first?.producerHasLiveProcess == nil)
    }

    @Test(arguments: ["claude", "codex", "opencode", "future-harness.v1"])
    func shellEvidenceDoesNotInvalidateAnyWireSource(source: String) throws {
        for command in ["sh", "bash", "zsh", "fish", "BASH"] {
            let observation = try HolyCapturedCodexStateFixture.observation(
                source: source, command: command
            )
            #expect(observation.integrity == .valid)
            #expect(observation.envelope?.source == source)
            #expect(observation.producerHasLiveProcess == nil)

            let dead = try HolyCapturedCodexStateFixture.observation(
                source: source, command: command, dead: true
            )
            #expect(dead.producerHasLiveProcess == false)
        }
    }

    @Test func capturedCodexTripletPreservesAllRegisters() throws {
        let observation = try HolyCapturedCodexStateFixture.observation()
        #expect(observation.paneIDs == ["%31"])
        #expect(observation.integrity == .valid)
        #expect(observation.envelope?.wireValue == HolyCapturedCodexStateFixture.working)
        #expect(observation.lastUsedEnvelope?.wireValue == HolyCapturedCodexStateFixture.lastUsed)
        #expect(observation.lastFinishedEnvelope?.wireValue == HolyCapturedCodexStateFixture.lastFinished)
        #expect(observation.producerHasLiveProcess == nil)
    }

    // Watcher register (mn-f4d77b): one distinct valid claim per session, or
    // nothing. Works with or without a lifecycle register on the same pane.
    @Test func watcherRegisterParsesOneValidClaimAndFailsClosed() throws {
        let working = try envelope(
            lifecycle: .working,
            timestamp: 1_752_500_123_456,
            token: "working-1"
        ).wireValue

        let armed = try parse(row(
            session: "alpha",
            pane: "%1",
            wire: working,
            watcher: "v1|claude|watching|1752500600000|loop-wakeup"
        ))
        #expect(armed.values.first?.watcherFireAt == Date(timeIntervalSince1970: 1_752_500_600))

        let armedWithoutLifecycle = try parse(row(
            session: "alpha",
            pane: "%1",
            wire: nil,
            watcher: "v1|claude|watching|1752500600000|loop-wakeup"
        ))
        #expect(armedWithoutLifecycle.values.first?.watcherFireAt
            == Date(timeIntervalSince1970: 1_752_500_600))

        let disarmed = try parse(row(session: "alpha", pane: "%1", wire: working))
        #expect(disarmed.values.first?.watcherFireAt == nil)

        let malformed = try parse(row(session: "alpha", pane: "%1", wire: working, watcher: "v1|claude|watching|not-a-time|x"))
        #expect(malformed.values.first?.watcherFireAt == nil)

        let conflicting = try parse([
            row(session: "alpha", pane: "%1", wire: working, watcher: "v1|claude|watching|1752500600000|loop-wakeup"),
            row(session: "alpha", pane: "%2", wire: nil, watcher: "v1|claude|watching|1752500700000|loop-wakeup"),
        ].joined(separator: "\n"))
        #expect(conflicting.values.first?.watcherFireAt == nil)
    }

    @Test func malformedGroupedRowsRejectTheWholeSnapshot() {
        do {
            _ = try parse("alpha\u{1F}%1")
            Issue.record("Expected malformed grouped output to fail")
        } catch let failure as HolyTmuxAgentStateMonitorFailure {
            #expect(failure.kind == .malformedOutput)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func legacyPromptSuppliesIdentityButMalformedRegisterCannotDowngradeToIt() throws {
        let used = "v1|codex|working|1752500123456|prompt-1|legacy-thread|user-prompt"
        let legacy = row(session: "alpha", pane: "%1", wire: nil, lastUsedWire: used)
        let before = try parse(legacy)
        #expect(before.values.first?.harnessIdentityEnvelope?.sessionID == "legacy-thread")
        let malformed = try parse(legacy + "\u{1F}invalid")
        #expect(malformed.values.first?.harnessIdentityEnvelope == nil)
        let valid = try parse(legacy + "\u{1F}v1|codex|idle|1752500123457|identity-1|actual-thread|identity")
        #expect(valid.values.first?.harnessIdentityEnvelope?.sessionID == "actual-thread")
    }

    @Test func observationKeysKeepHostsAndSocketsDistinct() throws {
        let wire = try envelope(
            lifecycle: .idle,
            timestamp: 1_752_500_123_456,
            token: "event-1"
        ).wireValue
        let observations = try parse(row(session: "alpha", pane: "%1", wire: wire))
        let key = try #require(observations.keys.first)

        #expect(key.hostID == hostID)
        #expect(key.socketName == "holy")
        #expect(key.sessionName == "alpha")
    }

    private func parse(
        _ output: String
    ) throws -> [HolyTmuxAgentStateObservationKey: HolyTmuxAgentStateObservation] {
        try HolyTmuxAgentStateMonitor.parse(
            stdout: output,
            endpoint: localEndpoint(socketName: "holy"),
            observedAt: observedAt
        )
    }

    private func localEndpoint(socketName: String?) -> HolyTmuxAgentStateEndpoint {
        HolyTmuxAgentStateEndpoint(
            hostID: hostID,
            hostLabel: "This Mac",
            location: .local,
            socketName: socketName
        )
    }

    private func row(
        session: String,
        pane: String,
        wire: String?,
        lastFinishedWire: String? = nil,
        lastUsedWire: String? = nil,
        seen: String? = nil,
        dead: Bool = false,
        command: String? = nil,
        activityAt: Int64? = nil,
        watcher: String? = nil
    ) -> String {
        [
            session,
            pane,
            wire ?? "",
            lastFinishedWire ?? "",
            lastUsedWire ?? "",
            seen ?? "",
            dead ? "1" : "0",
            command ?? "",
            activityAt.map(String.init) ?? "",
            watcher ?? "",
        ].joined(separator: "\u{1F}")
    }

    private func envelope(
        lifecycle: HolyAgentLifecycleState,
        timestamp: Int64,
        token: String,
        sessionID: String? = nil
    ) throws -> HolyAgentStateEnvelope {
        try HolyAgentStateEnvelope(
            source: "future-harness.v1",
            lifecycle: lifecycle,
            occurredAtMilliseconds: timestamp,
            eventToken: token,
            sessionID: sessionID,
            reasonCode: "test"
        )
    }

    private func snapshot(
        for endpoint: HolyTmuxAgentStateEndpoint
    ) -> HolyTmuxAgentStateSnapshot {
        HolyTmuxAgentStateSnapshot(
            endpoint: endpoint,
            observedAt: observedAt,
            observations: [:],
            failure: nil
        )
    }
}

private actor ControlledSnapshotSource {
    private var snapshotContinuations: [
        String: CheckedContinuation<HolyTmuxAgentStateSnapshot, Never>
    ] = [:]
    private var requestContinuations: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var requestedSocketNameSet: Set<String> = []

    var requestedSocketNames: Set<String> {
        requestedSocketNameSet
    }

    func snapshot(
        for endpoint: HolyTmuxAgentStateEndpoint
    ) async -> HolyTmuxAgentStateSnapshot {
        let socketName = endpoint.socketName ?? ""
        requestedSocketNameSet.insert(socketName)
        return await withCheckedContinuation { continuation in
            snapshotContinuations[socketName] = continuation
            let waiters = requestContinuations.removeValue(forKey: socketName) ?? []
            for waiter in waiters {
                waiter.resume()
            }
        }
    }

    func waitUntilRequested(socketName: String) async {
        guard snapshotContinuations[socketName] == nil else { return }
        await withCheckedContinuation { continuation in
            requestContinuations[socketName, default: []].append(continuation)
        }
    }

    func resume(
        _ snapshot: HolyTmuxAgentStateSnapshot,
        socketName: String
    ) {
        snapshotContinuations.removeValue(forKey: socketName)?.resume(returning: snapshot)
    }
}

@MainActor
private final class HolyTmuxAgentStateSnapshotRecorder {
    private(set) var socketNames: [String] = []

    func record(_ snapshot: HolyTmuxAgentStateSnapshot) {
        socketNames.append(snapshot.endpoint.socketName ?? "")
    }
}
