import Foundation
import Darwin
import Testing
#if SWIFT_PACKAGE
@testable import HolyHostLinkCore
#else
@testable import Ghostty
#endif

private final class HostLinkLab {
    let socket = "holy-p1-swift-" + UUID().uuidString.lowercased()
    let tmux: String

    init() throws {
        tmux = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/tmux") ? "/opt/homebrew/bin/tmux" : "/usr/local/bin/tmux"
        _ = try command(["-f", "/dev/null", "new-session", "-d", "-s", "fixture", "sleep 600"])
    }

    func command(_ args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tmux)
        process.arguments = ["-L", socket] + args
        process.environment = ProcessInfo.processInfo.environment.filter { !["TMUX", "TMUX_PANE", "TMUX_TMPDIR"].contains($0.key) }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw HolyHostLinkFailure(code: "fixture_tmux_failed", stage: "test") }
        return try #require(String(data: data, encoding: .utf8))
    }

    func close() throws {
        // tmux leaves the socket file behind. The environment has no TMUX_TMPDIR.
        defer { try? FileManager.default.removeItem(atPath: "/tmp/tmux-\(getuid())/\(socket)") }
        _ = try command(["kill-server"])
    }
}

private func localLaunch(source: Data? = nil) throws -> HolyHostLinkLaunch {
    let resources = try HolyHostLinkLaunch.resources()
    let bytes = source ?? resources.source
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    return .init(executable: URL(fileURLWithPath: "/usr/bin/python3"),
                 arguments: ["-u", "-c", resources.loader, String(bytes.count)], environment: env,
                 source: bytes, digest: HolyHostLinkLaunch.hash(bytes))
}

private func makeProcess(launch: HolyHostLinkLaunch? = nil, policy: HolyHostLinkPolicy = .production) throws -> HolyHostLinkProcess {
    try .init(launch: launch ?? localLaunch(), identity: .init(connectionID: UUID().uuidString, generation: "1"), policy: policy)
}

@Suite(.serialized)
struct HolyHostLinkProcessTests {
    @Test func automaticHostsDiscoveryUsesOneLinkAndRetainsLostSources() async throws {
        let original = try #require(String(data: HolyHostLinkLaunch.resources().source, encoding: .utf8))
        let boundary = try #require(original.range(of: "if __name__ == \"__main__\":"))
        // The fixture supplies host observations. Framing, registry, adapter,
        // coverage, cache and enrichment are the production implementations.
        let source = String(original[..<boundary.lowerBound]) + """
        class SourcesFixture(Collector):
            source_reads = 0
            def sources(self, known=()):
                self.source_reads += 1
                return {'scopes': sorted(set(['holy', 'research'] if self.source_reads == 1 else ['holy']) | set(known)), 'issues': {}}
            def collect(self, scope, cancel, budget, consume):
                if scope == 'default' or (scope == 'research' and self.source_reads > 1):
                    raise LinkError('tmux_exit_1')
                row = {field: '' for field in FIELDS}
                row.update(socket_id=scope, server_epoch='e'*64, session_id='$0', session_created='1',
                           session_name='same', window_id='@0', session_attached='0', session_windows='1',
                           socket_path='/fixture/'+scope, socket_owner=str(os.getuid()), pane_id='%0')
                consume(row)
                return 'e'*64
        class InspectionFixture(Operation):
            def execute(self):
                if self.request['op'] == 'sessions.inspect':
                    return {'sessions': json.dumps({'$0': chr(31).join(['same','0','1','','codex','','/fixture','','',''])})}
                return super().execute()
        Collector = SourcesFixture
        Operation = InspectionFixture
        if __name__ == '__main__':
            sys.exit(main())
        """
        let launch = try localLaunch(source: Data(source.utf8))
        let registry = HolyHostLinkRegistry(launch: { _ in launch })
        let adapter = HolyHostLinkHostsAdapter(registry: registry)
        let request = HolyHostLinkHostRequest(id: UUID(), route: "fixture", scopes: ["default", "holy"],
                                             configurationRevision: .now, discoversSources: true)
        do {
            _ = try await registry.read(route: "fixture", owner: "standing", scopes: ["holy"], budgetMilliseconds: 5000)
            let first = try await adapter.discover(request, timeout: 5) { _ in }
            #expect(first.issues.isEmpty)
            #expect(first.completedScopes == ["holy", "research"])
            #expect(first.inspections.count == 2)
            #expect(Set(first.inspections.map(\.identity)).count == 2)
            let second = try await adapter.discover(request, timeout: 5) { _ in }
            #expect(second.completedScopes == ["holy"])
            #expect(second.issues == ["research": "tmux_exit_1"])
            #expect(second.inventory.panes.count == 2)
            #expect(await registry.metrics(route: "fixture")?.started == 1)
            let evidence = try HolyHostLinkEvidence(route: "fixture", observation: second.inventory.observation)
            #expect(!evidence.completeScopes.contains("research"))
            await registry.release(owner: "standing")
        } catch {
            await registry.remove(route: "fixture")
            throw error
        }
    }

    @Test func realHelperLifecycleKeepsOneProcessAndRestoresDescriptors() async throws {
        let fixture = try HostLinkLab()
        defer { try? fixture.close() }
        let child = try makeProcess()
        let descriptorBaseline = try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
        do {
            try await child.start(onLoss: { _ in })
            for _ in 0..<20 {
                let snapshot = try await child.inventory(scopes: [fixture.socket], budgetMilliseconds: 30_000)
                #expect(snapshot.rows.count == 1)
                #expect(snapshot.coverage[fixture.socket]?.isComplete == true)
            }
            let live = await child.metrics()
            #expect(live.started == 1 && live.requests == 20 && live.completed == 20)
            #expect(live.remoteStarted == live.remoteReaped && live.remoteLive == "0")
            await child.stop()
            let ended = await child.metrics()
            #expect(ended.started == ended.reaped && ended.openDescriptors == 0)
            #expect(ended.cleanExits == 1 && ended.signaledExits == 0 && ended.lastExitStatus == 0)
            #expect(try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count <= descriptorBaseline)
            #expect(try fixture.command(["list-sessions", "-F", "#{session_id}:#{session_created}"]).hasPrefix("$0:"))
        } catch { await child.stop(); throw error }
    }

    @Test func missingSocketIsUnavailableWithNamedCause() async throws {
        let child = try makeProcess()
        do {
            try await child.start(onLoss: { _ in })
            let scope = "holy-p1-missing-" + UUID().uuidString
            let result = try await child.inventory(scopes: [scope], budgetMilliseconds: 30_000)
            #expect(result.rows.isEmpty)
            #expect(result.coverage[scope]?.isComplete == false)
            #expect(result.coverage[scope]?.reason == "tmux_exit_1")
        } catch { await child.stop(); throw error }
        await child.stop()
    }

    @Test func noisyBootstrapIsBlockedAndCleanedUp() async throws {
        var launch = try localLaunch()
        launch = .init(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "printf 'noise\\n'; exec sleep 30"],
                       source: launch.source, digest: launch.digest)
        let child = try makeProcess(launch: launch)
        do {
            try await child.start(onLoss: { _ in })
            Issue.record("noisy stdout accepted")
        } catch {
            #expect((error as? HolyHostLinkFailure)?.blocked == true)
        }
        await child.stop()
        let metrics = await child.metrics()
        #expect(metrics.started == metrics.reaped && metrics.openDescriptors == 0)
    }

    @Test func canceledBeforeStartNeverStartsTransport() async throws {
        let child = try makeProcess()
        let task = Task {
            try await Task.sleep(for: .milliseconds(100))
            try await child.start(onLoss: { _ in })
        }
        task.cancel()
        _ = try? await task.value
        await child.stop()
        #expect(await child.metrics().started == 0)
    }

    @Test func cancellationSettlesOnceAndAllowsNextRequestOnSameHelper() async throws {
        let fixture = try HostLinkLab()
        defer { try? fixture.close() }
        let child = try makeProcess()
        do {
            try await child.start(onLoss: { _ in })
            let socket = fixture.socket
            for _ in 0..<10 {
                let task = Task { try await child.inventory(scopes: [socket], budgetMilliseconds: 30_000) }
                await Task.yield()
                task.cancel()
                _ = try? await task.value
                let next = try await child.inventory(scopes: [socket], budgetMilliseconds: 30_000)
                #expect(next.coverage[socket]?.isComplete == true)
            }
            let metrics = await child.metrics()
            #expect(metrics.started == 1 && metrics.requests == metrics.completed + metrics.failed)
        } catch { await child.stop(); throw error }
        await child.stop()
        #expect(await child.metrics().cleanExits == 1)
    }

    @Test(arguments: [
        ("Host key verification failed.", "host_key_rejected"),
        ("Permission denied (publickey).", "auth_required"),
        ("holy_host_link: python3_missing", "dependency_missing"),
        ("holy_host_bootstrap: digest mismatch", "incompatible_handshake"),
    ])
    func terminalBootstrapFailuresAreBlocked(message: String, code: String) async throws {
        let bytes = try HolyHostLinkLaunch.resources().source
        let launch = HolyHostLinkLaunch(executable: URL(fileURLWithPath: "/bin/sh"),
                                        arguments: ["-c", "printf '%s\\n' \"$1\" >&2; exit 255", "fixture", message],
                                        source: bytes, digest: HolyHostLinkLaunch.hash(bytes))
        let child = try makeProcess(launch: launch)
        do { try await child.start(onLoss: { _ in }); Issue.record("blocked failure accepted") } catch {
            let failure = try #require(error as? HolyHostLinkFailure)
            #expect(failure.blocked && failure.code == code)
        }
        await child.stop()
        #expect(await child.metrics().openDescriptors == 0)
    }

    @Test(arguments: [
        "ssh: Could not resolve hostname fixture.invalid",
        "ssh: connect to host fixture port 22: Connection refused",
        "kex_exchange_identification: read: Connection reset by peer",
    ])
    func transientTransportFailureRetainsEvidenceWithoutInventingItsCause(message: String) async throws {
        let bytes = try HolyHostLinkLaunch.resources().source
        let launch = HolyHostLinkLaunch(executable: URL(fileURLWithPath: "/bin/sh"),
                                        arguments: ["-c", "printf '%s\\n' \"$1\" >&2; exit 255", "fixture", message],
                                        source: bytes, digest: HolyHostLinkLaunch.hash(bytes))
        let child = try makeProcess(launch: launch)
        do {
            try await child.start(onLoss: { _ in })
            Issue.record("Failed transport was accepted")
        } catch {
            let failure = try #require(error as? HolyHostLinkFailure)
            #expect(failure.code == "transport_exited_255" && !failure.blocked)
            #expect(failure.evidence.contains(message))
        }
        await child.stop()
        let metrics = await child.metrics()
        #expect(metrics.started == metrics.reaped && metrics.openDescriptors == 0)
    }

    @Test func coalescedReadsAndWakeUseOneOwnerAndNewGeneration() async throws {
        let fixture = try HostLinkLab()
        defer { try? fixture.close() }
        let owner = HolyHostLink(launch: try localLaunch())
        let socket = fixture.socket
        do {
            let snapshots = try await withThrowingTaskGroup(of: HolyHostLinkSnapshot.self) { group in
                for _ in 0..<12 {
                    group.addTask { try await owner.inventory(scopes: [socket], budgetMilliseconds: 30_000) }
                }
                var result: [HolyHostLinkSnapshot] = []
                for try await value in group { result.append(value) }
                return result
            }
            #expect(Set(snapshots.map(\.snapshotID)).count == 1)
            #expect(await owner.metrics().started == 1)
            let before = try #require(snapshots.first?.identity)
            await owner.invalidate()
            let after = try await owner.inventory(scopes: [fixture.socket], budgetMilliseconds: 30_000)
            #expect(before != after.identity)
            #expect(after.coverage[fixture.socket]?.isComplete == true)
            let ownedHelper = try #require(await owner.metrics().foregroundPID)
            #expect(kill(ownedHelper, SIGKILL) == 0)
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            var recovered = false
            repeat {
                let observation = await owner.observation()
                if observation.isFresh, observation.snapshot?.identity != after.identity { recovered = true; break }
                try await Task.sleep(for: .milliseconds(25))
            } while ContinuousClock.now < deadline
            #expect(recovered)
            await owner.stop()
            let counts = await owner.metrics()
            #expect(counts.started == 3 && counts.reaped == 3 && counts.openDescriptors == 0)
            #expect(counts.cleanExits == 2 && counts.signaledExits == 1)
        } catch { await owner.stop(); throw error }
    }

    @Test func refreshDuringWakeNotificationCannotReuseRetiringGeneration() async throws {
        let fixture = try HostLinkLab()
        defer { try? fixture.close() }
        let owner = HolyHostLink(launch: try localLaunch())
        do {
            let before = try await owner.inventory(scopes: [fixture.socket], budgetMilliseconds: 30_000) { observation in
                if observation.state == .synchronizing, observation.snapshot != nil {
                    try? await Task.sleep(for: .milliseconds(100)) // Model a suspended UI callback.
                }
            }
            let wake = Task { await owner.invalidate() }
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while await owner.observation().isFresh && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            let duringWake = try await owner.inventory(scopes: [fixture.socket], budgetMilliseconds: 30_000)
            await wake.value
            #expect(duringWake.identity != before.identity)
            #expect(await owner.observation().isFresh)
            await owner.stop()
            let counts = await owner.metrics()
            #expect(counts.started == 2 && counts.cleanExits == 2 && counts.openDescriptors == 0)
        } catch { await owner.stop(); throw error }
    }

    @Test func syntheticThousandSessionsAcrossFormerSnapshotThresholdAndLargeRow() async throws {
        let original = try #require(String(data: HolyHostLinkLaunch.resources().source, encoding: .utf8))
        let prefix = try #require(original.range(of: "if __name__ == \"__main__\":"))
        let fixture = String(original[..<prefix.lowerBound]) + """
        class SyntheticCollector(Collector):
            def collect(self, scope, cancel, budget, consume):
                for index in range(4000):
                    if cancel.is_set():
                        raise LinkError('canceled')
                    row = {field: '' for field in FIELDS}
                    row.update(socket_id=scope, server_epoch='e'*64, session_id='$'+str(index//4), session_created='1',
                               session_name='session-'+str(index//4), window_id='@'+str(index//4),
                               session_attached='0', session_windows='1', socket_path='/synthetic', socket_owner=str(os.getuid()),
                               pane_id='%'+str(index), title='x' * (200000 if index == 0 else 18000))
                    consume(row)
                return 'e'*64
        Collector = SyntheticCollector
        if __name__ == '__main__':
            sys.exit(main())
        """
        let child = try makeProcess(launch: localLaunch(source: Data(fixture.utf8)))
        do {
            try await child.start(onLoss: { _ in })
            let result = try await child.inventory(scopes: ["synthetic"], budgetMilliseconds: 30_000)
            #expect(result.rows.count == 4000)
            #expect(result.coverage["synthetic"]?.isComplete == true)
            let retained = result.rows.reduce(0) { $0 + $1.count }
            #expect(retained > 64 * 1024 * 1024)
            let first = try JSONSerialization.jsonObject(with: #require(result.rows.first)) as? [String: String]
            #expect(first?["title"]?.count == 200_000)
            let observation = HolyHostLinkObservation(state: .ready, snapshot: result, observedAt: .now,
                                                      isFresh: true, revision: UUID())
            let evidence = try HolyHostLinkEvidence(route: "synthetic", observation: observation)
            let start = ContinuousClock.now
            for index in 0..<1000 {
                #expect(evidence.remainsCurrent(in: observation, scope: "synthetic"))
                #expect(evidence.presence(scope: "synthetic", name: "session-\(index)", expected: nil)
                    == .present(.init(socket: "synthetic", serverEpoch: String(repeating: "e", count: 64), sessionID: "$\(index)", created: "1")))
            }
            print("P3 SYNTHETIC: 1000 current-evidence checks + indexed identity lookups over 4000 panes in \(start.duration(to: .now))")
            let counts = await child.metrics()
            print("P1 SYNTHETIC: 1000 sessions / 4000 panes, retained=\(retained) wire=\(counts.receivedBytes), processes=\(counts.started), requests=\(counts.requests)")
        } catch { await child.stop(); throw error }
        await child.stop()
        #expect(await child.metrics().openDescriptors == 0)
        #expect(await child.metrics().cleanExits == 1)
    }

    @Test func productionSSHArgumentsKeepTrustAndRouteAndDisableSharing() throws {
        let launch = try HolyHostLinkLaunch.ssh(destination: "user@host")
        #expect(launch.executable.path == "/usr/bin/ssh")
        for option in ["ControlMaster=no", "ControlPath=none", "ControlPersist=no", "BatchMode=yes", "ClearAllForwardings=yes"] {
            #expect(launch.arguments.contains(option))
        }
        #expect(!launch.arguments.contains(where: { $0.contains("StrictHostKeyChecking=no") || $0.contains("ProxyCommand=") }))
        #expect(throws: HolyHostLinkFailure.self) { _ = try HolyHostLinkLaunch.ssh(destination: "-oProxyCommand=bad") }
    }

    @Test func realSSHReusesOneServerSessionAndReconnectPreservesTmux() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let lab = Process()
        lab.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        lab.arguments = ["-B", root.appendingPathComponent("ssh_fixture.py").path]
        let input = Pipe(), output = Pipe()
        try #require(fcntl(input.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0)
        lab.standardInput = input
        lab.standardOutput = output
        lab.standardError = FileHandle.standardError
        try lab.run()
        try input.fileHandleForReading.close()
        try output.fileHandleForWriting.close()
        defer {
            try? input.fileHandleForWriting.write(contentsOf: Data("stop\n".utf8))
            try? input.fileHandleForWriting.close()
        }
        var line = Data()
        while let byte = try output.fileHandleForReading.read(upToCount: 1), !byte.isEmpty {
            if byte == Data([10]) { break }
            line.append(byte)
        }
        let manifest = try JSONSerialization.jsonObject(with: line) as? [String: Any]
        let route = try #require(manifest?["route"] as? String)
        let config = try #require(manifest?["config"] as? String)
        let socket = try #require(manifest?["socket"] as? String)
        let logPath = try #require(manifest?["log"] as? String)
        let folder = try #require(manifest?["folder"] as? String)
        let production = try HolyHostLinkLaunch.ssh(destination: route)
        let launch = HolyHostLinkLaunch(executable: production.executable, arguments: ["-F", config] + production.arguments,
                                        source: production.source, digest: production.digest)
        var policy = HolyHostLinkPolicy.production
        policy.retryBaseSeconds = 0.05
        policy.retryMaxSeconds = 0.1
        let owner = HolyHostLink(launch: launch, policy: policy)
        do {
            for (options, code) in [
                (["-o", "UserKnownHostsFile=\(folder)/wrong_known_hosts"], "host_key_rejected"),
                (["-l", "holy-p1-no-such-user"], "auth_required"),
            ] {
                let rejected = try makeProcess(launch: .init(executable: launch.executable,
                    arguments: options + launch.arguments, source: launch.source, digest: launch.digest))
                do { try await rejected.start(onLoss: { _ in }); Issue.record("SSH rejection accepted") } catch {
                    #expect((error as? HolyHostLinkFailure)?.code == code)
                    #expect((error as? HolyHostLinkFailure)?.blocked == true)
                }
                await rejected.stop()
                #expect(await rejected.metrics().openDescriptors == 0)
            }
            var original: HolyHostLinkSnapshot?
            for _ in 0..<10 {
                let snapshot = try await owner.inventory(scopes: [socket], budgetMilliseconds: 30_000)
                #expect(snapshot.coverage[socket]?.isComplete == true)
                #expect(snapshot.rows.count == 1)
                original = snapshot
            }
            let before = await owner.metrics()
            #expect(before.started == 1 && before.requests == 10)
            let log = try String(contentsOfFile: logPath, encoding: .utf8)
            #expect(log.components(separatedBy: "Starting session: command").count - 1 == 1)
            let ownedPID = try #require(before.foregroundPID)
            #expect(kill(ownedPID, SIGKILL) == 0) // Only the process this owner just created.
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            var recovered: HolyHostLinkObservation?
            repeat {
                let value = await owner.observation()
                if value.isFresh, value.snapshot?.identity != original?.identity { recovered = value; break }
                try await Task.sleep(for: .milliseconds(25))
            } while ContinuousClock.now < deadline
            let after = try #require(recovered?.snapshot)
            let firstPane = try HolyHostLinkPane(#require(original?.rows.first))
            let afterPane = try HolyHostLinkPane(#require(after.rows.first))
            #expect(firstPane.identity == afterPane.identity)
            await owner.stop()
            let counts = await owner.metrics()
            #expect(counts.started == 2 && counts.reaped == 2 && counts.openDescriptors == 0)
            #expect(counts.cleanExits == 1 && counts.signaledExits == 1)
            try input.fileHandleForWriting.write(contentsOf: Data("stop\n".utf8))
            try input.fileHandleForWriting.close()
            try await waitForLabExit(lab)
            #expect(lab.terminationStatus == 0)
            let finalLog = try String(contentsOfFile: logPath, encoding: .utf8)
            let sessions = finalLog.components(separatedBy: "Starting session: command").count - 1
            #expect(sessions == 2)
            print("P1 REAL SSH: 10 refreshes + reconnect, 2 owned client processes, \(sessions) independently logged sshd sessions, MaxSessions=1; preserved \(firstPane.identity.sessionID)")
        } catch {
            await owner.stop()
            try? input.fileHandleForWriting.write(contentsOf: Data("stop\n".utf8))
            try? input.fileHandleForWriting.close()
            try await waitForLabExit(lab)
            throw error
        }
    }
}

private func waitForLabExit(_ process: Process) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while process.isRunning && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(25))
    }
    guard !process.isRunning else {
        process.terminate()
        throw HolyHostLinkFailure(code: "fixture_cleanup_timed_out", stage: "test")
    }
}
