import Foundation
import Testing
@testable import Ghostty

/// The guard has two halves that must agree: the Swift evaluator behind the
/// meter and notifications, and the Python mirror inside the generated hook.
/// These tests drive both from the same fixtures.
struct HolyClaudeUsageGuardTests {
    private let policy = HolyClaudeUsagePolicy.default
    private let now = Date(timeIntervalSince1970: 1_787_000_000)

    // MARK: - Evaluator

    @Test func percentThresholdsDecideLevels() {
        #expect(level(percent: 10) == .normal)
        #expect(level(percent: policy.warnPercent) == .warn)
        #expect(level(percent: policy.restrainPercent) == .restrain)
        #expect(level(percent: policy.criticalPercent) == .critical)
        #expect(level(percent: 100) == .capped)
    }

    @Test func providerSeverityCountsAsWarning() {
        let bucket = bucket(percent: 20, severity: "warning")
        #expect(HolyClaudeUsageEvaluator.level(for: bucket, policy: policy, now: now)?.level == .warn)
    }

    @Test func assessmentPicksTheWorstBucket() {
        let buckets = [
            bucket(key: "session", percent: 30),
            bucket(key: "weekly_all", percent: policy.criticalPercent + 2),
            bucket(key: "weekly_scoped:Fable", percent: policy.warnPercent + 1),
        ]
        let assessment = HolyClaudeUsageEvaluator.assess(buckets: buckets, policy: policy, now: now)
        #expect(assessment.level == .critical)
        #expect(assessment.decidingBucket?.key == "weekly_all")
    }

    @Test func geminiAndUnknownProvidersCannotTriggerClaudePolicy() {
        let gemini = bucket(key: "gemini:gemini-weekly", percent: 100)
        let unknown = bucket(key: "future-provider:weekly", percent: 100)
        #expect(HolyClaudeUsageEvaluator.level(for: gemini, policy: policy, now: now) == nil)
        #expect(HolyClaudeUsageEvaluator.level(for: unknown, policy: policy, now: now) == nil)
        let assessment = HolyClaudeUsageEvaluator.assess(
            buckets: [bucket(percent: 10), gemini, unknown], policy: policy, now: now
        )
        #expect(assessment.level == .normal)
        #expect(assessment.decidingBucket?.isClaude == true)
    }

    @Test func policyDefaultsSurviveBadOverrides() {
        let defaults = UserDefaults(suiteName: "holy.claudeUsage.tests.\(UUID().uuidString)")!
        defaults.set(0, forKey: HolyClaudeUsagePolicy.DefaultsKey.warnPercent)
        defaults.set(50, forKey: HolyClaudeUsagePolicy.DefaultsKey.criticalPercent)
        defaults.set(-3, forKey: HolyClaudeUsagePolicy.DefaultsKey.leadMinutes)
        let policy = HolyClaudeUsagePolicy.fromUserDefaults(defaults)
        #expect(policy.warnPercent == HolyClaudeUsagePolicy.default.warnPercent)
        // critical below restrain is clamped up to restrain rather than inverting the order.
        #expect(policy.restrainPercent == HolyClaudeUsagePolicy.default.restrainPercent)
        #expect(policy.criticalPercent == HolyClaudeUsagePolicy.default.restrainPercent)
        #expect(policy.leadMinutes == HolyClaudeUsagePolicy.default.leadMinutes)
    }

    // MARK: - Parser

    @Test func parsesProbeSnapshotAndSessionReading() throws {
        let snapshot = try HolyClaudeUsageSnapshotParser.parseSnapshot(
            Data(latestJSON(percent: 42, resetsAt: now.addingTimeInterval(3_600)).utf8)
        )
        #expect(snapshot.account.email == "alice@example.com")
        #expect(snapshot.buckets.count == 3)
        #expect(snapshot.bucket("weekly_scoped:Fable")?.label == "Week (Fable)")
        #expect(snapshot.bucket("session")?.percent == 42)
        #expect(snapshot.bucket("session")?.resetsAt == now.addingTimeInterval(3_600))
        #expect(!snapshot.isStale)

        let reading = try HolyClaudeUsageSnapshotParser.parseSessionReading(Data(sessionJSON(fiveHour: 88).utf8))
        #expect(reading.sessionID == "abc-123")
        #expect(reading.fiveHour?.percent == 88)
        #expect(reading.fiveHour?.key == "session")
        #expect(reading.sevenDay?.percent == 5)
        #expect(reading.workingDirectory == "/Users/operator/proj")
    }

    @Test func rejectsUnknownSchema() {
        let data = Data(#"{"schema": 99, "buckets": []}"#.utf8)
        #expect(throws: HolyClaudeUsageSnapshotParserError.unsupportedSchema(99)) {
            try HolyClaudeUsageSnapshotParser.parseSnapshot(data)
        }
    }

    // MARK: - Bridge install / remove

    @Test func installIsIdempotentAndRemovalPreservesForeignHooks() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeJSON([
            "model": "opus",
            "hooks": [
                "PreToolUse": [["matcher": "Bash", "hooks": [["type": "command", "command": "keep-pre"]]]],
                "Stop": [["hooks": [["type": "command", "command": "keep-stop"]]]],
            ],
        ], to: fixture.paths.settingsURL)

        #expect(try HolyClaudeUsageBridge.install(paths: fixture.paths, policy: policy) == .installed)
        #expect(try HolyClaudeUsageBridge.installationState(paths: fixture.paths) == .installed)
        #expect(try HolyClaudeUsageBridge.install(paths: fixture.paths, policy: policy) == .alreadyInstalled)
        #expect(try String(contentsOf: fixture.paths.guardURL, encoding: .utf8) == HolyClaudeUsageBridge.guardScript)
        #expect(try String(contentsOf: fixture.paths.probeURL, encoding: .utf8) == HolyClaudeUsageBridge.probeScript)
        #expect(FileManager.default.fileExists(atPath: fixture.paths.policyURL.path))

        var settings = try fixture.readJSON(fixture.paths.settingsURL)
        #expect(settings["model"] as? String == "opus")
        let installedCommands = fixture.commands(in: settings)
        #expect(installedCommands.contains("keep-pre"))
        #expect(installedCommands.contains("keep-stop"))
        #expect(installedCommands.filter { $0.contains("claude-usage-guard.py") }.count == 2)

        // A policy change alone re-installs so the hook reads the new numbers.
        var tighter = policy
        tighter.warnPercent = 50
        #expect(try HolyClaudeUsageBridge.install(paths: fixture.paths, policy: tighter) == .installed)
        #expect(try HolyClaudeUsageBridge.policyIsCurrent(paths: fixture.paths, policy: tighter))

        #expect(try HolyClaudeUsageBridge.remove(paths: fixture.paths) == .removed)
        settings = try fixture.readJSON(fixture.paths.settingsURL)
        #expect(fixture.commands(in: settings) == ["keep-pre", "keep-stop"])
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.guardURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.probeURL.path))
        #expect(try HolyClaudeUsageBridge.installationState(paths: fixture.paths) == .notInstalled)
        #expect(try HolyClaudeUsageBridge.remove(paths: fixture.paths) == .notInstalled)
    }

    @Test func antigravityCallbackInstallsWithoutReplacingForeignSettings() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var paths = fixture.paths
        let settingsURL = fixture.root.appendingPathComponent(".gemini/antigravity-cli/settings.json")
        paths.antigravitySettingsURL = settingsURL
        try fixture.writeJSON(["model": "native-choice", "useG1Credits": false], to: settingsURL)
        #expect(try HolyClaudeUsageBridge.install(paths: paths, policy: policy) == .installed)
        var settings = try fixture.readJSON(settingsURL)
        let statusLine = try #require(settings["statusLine"] as? [String: Any])
        #expect((statusLine["command"] as? String)?.hasSuffix(" --antigravity-statusline") == true)
        #expect(statusLine["stack_with_default"] as? Bool == true)
        #expect(settings["model"] as? String == "native-choice")
        #expect(settings["useG1Credits"] as? Bool == false)
        #expect(try HolyClaudeUsageBridge.install(paths: paths, policy: policy) == .alreadyInstalled)
        #expect(try HolyClaudeUsageBridge.remove(paths: paths) == .removed)
        settings = try fixture.readJSON(settingsURL)
        #expect(settings["statusLine"] == nil)
        settings["statusLine"] = ["type": "command", "command": "keep-my-status"]
        try fixture.writeJSON(settings, to: settingsURL)
        let before = try Data(contentsOf: settingsURL)
        _ = try HolyClaudeUsageBridge.install(paths: paths, policy: policy)
        _ = try HolyClaudeUsageBridge.remove(paths: paths)
        #expect(try Data(contentsOf: settingsURL) == before)
    }

    @Test func missingOrMalformedGeminiSettingsDoNotDisableOtherProviders() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var paths = fixture.paths
        paths.antigravitySettingsURL = fixture.root.appendingPathComponent(".gemini/antigravity-cli/settings.json")
        #expect(try HolyClaudeUsageBridge.install(paths: paths, policy: policy) == .installed)
        #expect(try HolyClaudeUsageBridge.installationState(paths: paths) == .installed)
        let url = try #require(paths.antigravitySettingsURL)
        try fixture.write("{malformed user settings", to: url)
        #expect(try HolyClaudeUsageBridge.installationState(paths: paths) == .installed)
        #expect(try HolyClaudeUsageBridge.install(paths: paths, policy: policy) == .alreadyInstalled)
        #expect(try String(contentsOf: url, encoding: .utf8) == "{malformed user settings")
    }

    @Test func nativeGeminiQuotaUsesRemainingFractionAndNamedPoolsOnly() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        // Synthetic fixture matching Google's documented statusLine shape.
        // This is not an observation of the operator's signed-in quota.
        let lines = try fixture.runProbeHarness("""
        payload = {"product": "antigravity", "email": "one@example.com", "version": "1.5.12",
                   "context_window": {"used_percentage": 99}, "quota": {
            "gemini-weekly": {"remaining_fraction": 0.9378, "reset_time": "2026-11-20T00:00:00Z"},
            "gemini-special-pool": {"remaining_fraction": 0.2, "reset_in_seconds": 300},
            "claude-weekly": {"remaining_fraction": 0}}}
        reading = m["normalize_gemini"](payload, now)
        print(json.dumps(reading))
        print(m["compose_segment"]([{"key": "session", "percent": 10}], policy, now, gemini=reading))
        """)
        let reading = try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        let parsed = try #require(HolyClaudeUsageSnapshotParser.geminiStatus(from: reading))
        #expect(parsed.accountEmail == "one@example.com")
        #expect(parsed.buckets.count == 2)
        let weekly = try #require(parsed.buckets.first { $0.key == "gemini:gemini-weekly" })
        #expect(abs((weekly.percent ?? -1) - 6.22) < 0.00001)
        #expect(weekly.windowSeconds == 604_800)
        #expect(parsed.buckets.first { $0.key == "gemini:gemini-special-pool" }?.windowSeconds == 0)
        #expect(lines[1].contains("⌁ gemini"))
        #expect(lines[1].contains("wk 6%%"))
        #expect(lines[1].contains("special-pool 80%%"))
        #expect(!lines[1].contains("99%%"))
        #expect(!lines[1].contains("100%%"))
    }

    @Test func geminiAccountSwitchAndSignOutNeverCarryPreviousNumbers() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        _ = try fixture.captureGemini(#"{"product":"antigravity","email":"one@example.com","quota":{"gemini-weekly":{"remaining_fraction":0.4}}}"#)
        var reading = try fixture.readJSON(fixture.paths.usageDirectoryURL.appendingPathComponent("antigravity-status.json"))
        #expect(reading["account_email"] as? String == "one@example.com")
        #expect((reading["buckets"] as? [[String: Any]])?.count == 1)
        // Without an explicit /logout (`signed_out`), a lingering background pane
        // from another account must not overwrite the active account.
        _ = try fixture.captureGemini(#"{"product":"antigravity","email":"two@example.com","quota":{}}"#)
        reading = try fixture.readJSON(fixture.paths.usageDirectoryURL.appendingPathComponent("antigravity-status.json"))
        #expect(reading["account_email"] as? String == "one@example.com")
        // Explicit /logout clears status and arms the one-shot account switch latch.
        _ = try fixture.captureGemini(#"{"product":"antigravity","agent_state":"idle","quota":{}}"#)
        reading = try fixture.readJSON(fixture.paths.usageDirectoryURL.appendingPathComponent("antigravity-status.json"))
        #expect(reading["status"] as? String == "signed_out")
        #expect(reading["account_email"] == nil)
        #expect((reading["buckets"] as? [[String: Any]])?.isEmpty == true)
        // Signing into the new account switches cleanly without carrying old quota numbers.
        _ = try fixture.captureGemini(#"{"product":"antigravity","email":"two@example.com","quota":{}}"#)
        reading = try fixture.readJSON(fixture.paths.usageDirectoryURL.appendingPathComponent("antigravity-status.json"))
        #expect(reading["account_email"] as? String == "two@example.com")
        #expect((reading["buckets"] as? [[String: Any]])?.isEmpty == true)
    }

    @Test func geminiLogoutAccountSwitchSpawnsAgyRotateReloadProtectingVisiblePanes() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let lines = try fixture.runProbeHarness("""
        import io, types
        spawned = []
        m["subprocess"].Popen = lambda cmd, **kw: spawned.append((cmd, kw.get("start_new_session")))
        os.environ["HOLY_AGY_ROTATE_BIN"] = sys.executable
        os.environ["TMUX_PANE"] = "%46"
        for payload in (
            {"product": "antigravity", "email": "old@example.com", "quota": {}},
            {"product": "antigravity", "agent_state": "idle", "quota": {}},
            {"product": "antigravity", "email": "new@example.com", "quota": {}},
        ):
            m["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(payload).encode()))
            assert m["capture_gemini_status"](root, now) == 0
        os.environ["TMUX_PANE"] = ""
        for payload in (
            {"product": "antigravity", "agent_state": "idle", "quota": {}},
            {"product": "antigravity", "email": "third@example.com", "quota": {}},
        ):
            m["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(payload).encode()))
            assert m["capture_gemini_status"](root, now + 5) == 0
        print(json.dumps(spawned))
        """)
        let spawned = try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [[Any]])
        #expect(spawned.count == 2)
        let firstArgs = try #require(spawned[0].first as? [String])
        #expect(Array(firstArgs.dropFirst()) == ["reload", "--exclude-pane", "%46"])
        #expect(spawned[0].last as? Bool == true)
        let secondArgs = try #require(spawned[1].first as? [String])
        #expect(Array(secondArgs.dropFirst()) == ["reload"])
        #expect(spawned[1].last as? Bool == true)
    }

    @Test func geminiAuthenticationHandshakeNeverArmsLogout() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let lines = try fixture.runProbeHarness(#"""
        import io, types
        for payload in (
            {"product": "antigravity", "email": "one@example.com", "quota": {}},
            {"product": "antigravity", "agent_state": "authenticating"},
            {"product": "antigravity", "email": "straggler@example.com", "quota": {}},
        ):
            m["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(payload).encode()))
            m["capture_gemini_status"](root, now)
        assert m["normalize_gemini"]({"product": "antigravity", "agent_state": "authenticating"}, now)["status"] == "unavailable"
        state = m["read_gemini_account_state"](root)
        assert state["active_email"] == "one@example.com"
        assert state["logout_armed"] is False
        print("handshake held")
        """#)
        #expect(lines.first == "handshake held")
    }

    @Test func geminiDiskAccountPreventsPingPongAndRetriesOnlyStragglerPane() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let lines = try fixture.runProbeHarness(#"""
        import io, types
        home = os.path.join(os.environ["HOME"], "agy")
        os.makedirs(home)
        os.environ["HOLY_ANTIGRAVITY_HOME"] = home
        os.environ["HOLY_AGY_ROTATE_BIN"] = sys.executable
        os.environ["TMUX_PANE"] = "%46"
        spawned = []
        m["subprocess"].Popen = lambda cmd, **kw: spawned.append((cmd[1:], kw["env"].get("TMUX_PANE")))
        def auth(email):
            with open(os.path.join(home, "antigravity-oauth-token-unified"), "w") as handle:
                json.dump({"id_token_email": email, "token": "never-persist-fixture"}, handle)
        def capture(email, t, state=None):
            payload = {"product": "antigravity", "email": email, "quota": {"gemini-weekly": {"remaining_fraction": 0.5}}}
            if state:
                payload["agent_state"] = state
            m["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(payload).encode()))
            m["capture_gemini_status"](root, t)
        auth("old@example.com")
        capture("old@example.com", now)
        assert spawned == []
        for name in ("antigravity-cli.json", "antigravity-credits.json"):
            m["write_atomic"](os.path.join(root, name), "{}")
        auth("new@example.com")
        capture("new@example.com", now + 1)
        assert not os.path.exists(os.path.join(root, "antigravity-cli.json"))
        assert not os.path.exists(os.path.join(root, "antigravity-credits.json"))
        for t, email, state in ((2, None, "authenticating"), (3, "old@example.com", None),
                                (4, None, "initializing"), (5, "new@example.com", None),
                                (6, "old@example.com", None), (18, "old@example.com", None)):
            capture(email, now + t, state)
        state = m["read_gemini_account_state"](root)
        assert state["active_email"] == "new@example.com" and state["logout_armed"] is False
        assert state["pending_panes"] == ["%46"]
        assert state["switched_at"] == now + 1
        assert m["read_gemini_status"](root)["account_email"] == "new@example.com"
        assert spawned == [(["reload", "--exclude-pane", "%46"], "%46"),
                           (["reload", "--no-notify", "--only-pane", "%46"], None),
                           (["reload", "--no-notify", "--only-pane", "%46"], None)], spawned
        for name in ("antigravity-status.json", "antigravity-last-account.json"):
            assert "never-persist-fixture" not in open(os.path.join(root, name)).read()
        print("single switch and bounded catch-up")
        """#)
        #expect(lines.first == "single switch and bounded catch-up")
    }

    @Test func geminiStragglerFirstCallbackObservesAuthoritativeSwitchOnce() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let lines = try fixture.runProbeHarness(#"""
        import io, types
        home = os.path.join(os.environ["HOME"], "agy")
        os.makedirs(home)
        os.environ["HOLY_ANTIGRAVITY_HOME"] = home
        with open(os.path.join(home, "antigravity-oauth-token-unified"), "w") as handle:
            json.dump({"id_token_email": "new@example.com"}, handle)
        m["write_gemini_account_state"](root, {"active_email": "old@example.com", "logout_armed": True})
        spawned = []
        os.environ["HOLY_AGY_ROTATE_BIN"] = sys.executable
        m["subprocess"].Popen = lambda cmd, **kw: spawned.append(cmd[1:])
        for email in ("old@example.com", "new@example.com", "old@example.com"):
            payload = {"product": "antigravity", "email": email, "quota": {}}
            m["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(payload).encode()))
            m["capture_gemini_status"](root, now)
        assert spawned == [["reload"]], spawned
        assert m["read_gemini_account_state"](root)["active_email"] == "new@example.com"
        print("straggler cannot reverse authority")
        """#)
        #expect(lines.first == "straggler cannot reverse authority")
    }

    @Test func geminiBackgroundProbeRetriesPendingPanesWithPerPaneRateLimit() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let lines = try fixture.runProbeHarness(#"""
        os.environ["HOLY_AGY_ROTATE_BIN"] = sys.executable
        spawned = []
        m["subprocess"].Popen = lambda cmd, **kw: spawned.append(cmd[1:])
        g = m["collect_gemini"].__globals__
        g["_attach_gemini_credits"] = lambda root, reading, *a, **kw: reading
        reading = m["normalize_gemini"]({"product": "antigravity", "email": "new@example.com",
            "quota": {"gemini-weekly": {"remaining_fraction": 0.5}}}, now)
        m["write_atomic"](os.path.join(root, "antigravity-status.json"), json.dumps(reading))
        m["write_gemini_account_state"](root, {"active_email": "new@example.com", "pending_panes": ["%1", "%2"],
            "last_straggler_attempt_at": {"%1": now - 10}})
        m["collect_gemini"](root, now, 0)
        assert spawned == []
        m["collect_gemini"](root, now, 10)
        m["collect_gemini"](root, now + 1, 10)
        m["collect_gemini"](root, now + 5, 10)
        m["collect_gemini"](root, now + 15, 10)
        assert spawned == [["reload", "--no-notify", "--only-pane", "%2"],
                           ["reload", "--no-notify", "--only-pane", "%1"],
                           ["reload", "--no-notify", "--only-pane", "%2"]], spawned
        print("background retry paced")
        """#)
        #expect(lines.first == "background retry paced")
    }

    @Test func geminiCollectRejectsOldAccountQuotaAndUnreadableAuthority() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let lines = try fixture.runProbeHarness(#"""
        home = os.path.join(os.environ["HOME"], "agy")
        os.makedirs(home)
        os.environ["HOLY_ANTIGRAVITY_HOME"] = home
        path = os.path.join(home, "antigravity-oauth-token-unified")
        with open(path, "w") as handle:
            json.dump({"id_token_email": "new@example.com"}, handle)
        reading = m["normalize_gemini"]({"product": "antigravity", "email": "old@example.com",
            "quota": {"gemini-weekly": {"remaining_fraction": 0}}}, now)
        m["write_atomic"](os.path.join(root, "antigravity-status.json"), json.dumps(reading))
        assert m["collect_gemini"](root, now, 0)["buckets"] == []
        seen = []
        g = m["collect_gemini"].__globals__
        g["collect_gemini_cli"] = lambda *a, **kw: seen.append(kw["account_email"])
        m["collect_gemini"](root, now, 10)
        assert seen == ["new@example.com"]
        for contents in ('{broken', '[]', '{"id_token_email":"invalid"}', 'x' * 16384):
            with open(path, "w") as handle:
                handle.write(contents)
            assert m["read_authoritative_gemini_email"]() == (None, "unavailable")
            assert m["collect_gemini"](root, now, 10)["buckets"] == []
        assert seen == ["new@example.com"]
        os.unlink(path)
        assert m["read_authoritative_gemini_email"]() == (None, "missing")
        print("authority bounds quota")
        """#)
        #expect(lines.first == "authority bounds quota")
    }

    @Test(arguments: [false, true])
    func geminiConcurrentCallbacksScheduleOnlyOneFleetReload(keychain: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let lines = try fixture.runProbeHarness(#"""
        import subprocess
        home = os.path.join(os.environ["HOME"], "agy")
        os.makedirs(home)
        os.environ["HOLY_ANTIGRAVITY_HOME"] = home
        if \#(keychain ? "True" : "False"):
            os.environ["HOLY_GEMINI_KEYCHAIN_STATE"] = "cdat:new"
        else:
            with open(os.path.join(home, "antigravity-oauth-token-unified"), "w") as handle:
                json.dump({"id_token_email": "new@example.com"}, handle)
        m["write_gemini_account_state"](root, {"active_email": "old@example.com", "logout_armed": True,
            "keychain_gen": "old"})
        marker = os.path.join(root, "reloads")
        rotator = os.path.join(root, "rotator")
        with open(rotator, "w") as handle:
            handle.write("#!/bin/sh\nprintf 'reload\n' >> " + __import__("shlex").quote(marker) + "\n")
        os.chmod(rotator, 0o700)
        os.environ["HOLY_AGY_ROTATE_BIN"] = rotator
        payload = json.dumps({"product": "antigravity", "email": "new@example.com", "quota": {}}).encode()
        children = [subprocess.Popen([sys.executable, m["__file__"], "--antigravity-statusline"],
                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE) for _ in range(12)]
        for child in children:
            child.stdin.write(payload)
            child.stdin.close()
        for child in children:
            assert child.wait(timeout=10) == 0, child.stderr.read().decode()
            child.stdout.close()
            child.stderr.close()
        until = time.monotonic() + 5
        while not os.path.exists(marker) and time.monotonic() < until:
            time.sleep(0.01)
        assert open(marker).read().splitlines() == ["reload"]
        assert m["read_gemini_account_state"](root)["active_email"] == "new@example.com"
        print("concurrent switch serialized")
        """#)
        #expect(lines.first == "concurrent switch serialized")
    }

    @Test func geminiKeychainProbeReadsOnlyBoundedMetadataAndIsolatesFixtures() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let lines = try fixture.runProbeHarness(#"""
        import types
        from unittest.mock import patch
        probe = m["read_gemini_keychain_generation"]
        with patch.object(m["subprocess"], "run", side_effect=AssertionError("unexpected Keychain access")):
            assert probe()[:2] == (None, "disabled")
            for value, expected in (("missing", (None, "signed_out")), ("signed_out", (None, "signed_out")),
                                    ("unavailable", (None, "unavailable")), ("cdat:20261216003007Z", ("20261216003007Z", "signed_in")),
                                    ("cdat:", (None, "unavailable")), ("cdat:" + "x" * 129, (None, "unavailable")),
                                    ("cdat:bad token", (None, "unavailable"))):
                os.environ["HOLY_GEMINI_KEYCHAIN_STATE"] = value
                assert probe()[:2] == expected, value
            del os.environ["HOLY_GEMINI_KEYCHAIN_STATE"]
            del os.environ["HOLY_ANTIGRAVITY_HOME"]
            os.environ["XCTestConfigurationFilePath"] = "isolated-test"
            assert probe()[:2] == (None, "disabled")
            del os.environ["XCTestConfigurationFilePath"]
        with patch.object(os.path, "exists", return_value=False), patch.object(m["subprocess"], "run") as run:
            assert probe()[:2] == (None, "unavailable")
            run.assert_not_called()
        cases = [
            (44, "", (None, "signed_out")), (1, "", (None, "unavailable")),
            (0, '    "cdat"<timedate>="20261216003007Z"', ("20261216003007Z", "signed_in")),
            (0, '    "cdat"<timedate>=0x32303236 "20261216003007Z"\n    "mdat"<timedate>="20261216003008Z"',
                ("20261216003007Z:20261216003008Z", "signed_in")),
            (0, '"cdat"<timedate>=0x32303236', ("0x32303236", "signed_in")),
            (0, '"mdat"<timedate>="20261216003008Z"', (None, "unavailable")),
            (0, '"cdat"<timedate>="bad token"', (None, "unavailable")),
            (0, '"cdat"<timedate>="' + "x" * 65 + '"', (None, "unavailable")),
            (0, "x" * 16385, (None, "unavailable")),
        ]
        with patch.object(os.path, "exists", return_value=True):
            for rc, output, expected in cases:
                with patch.object(m["subprocess"], "run", return_value=types.SimpleNamespace(returncode=rc, stdout=output)) as run:
                    assert probe()[:2] == expected, output
                    run.assert_called_once_with(
                        ["/usr/bin/security", "find-generic-password", "-s", "gemini", "-a", "antigravity-unified"],
                        stdin=m["subprocess"].DEVNULL, stdout=m["subprocess"].PIPE, stderr=m["subprocess"].DEVNULL,
                        text=True, timeout=2)
            for error in (OSError("fixture"), m["subprocess"].TimeoutExpired("security", 2)):
                with patch.object(m["subprocess"], "run", side_effect=error):
                    assert probe()[:2] == (None, "unavailable")
        os.environ["HOLY_GEMINI_KEYCHAIN_STATE"] = "cdat:created:modified@1000"
        assert probe() == ("created:modified", "signed_in", 1000.0)
        os.environ["HOLY_GEMINI_KEYCHAIN_STATE"] = "cdat:20261220000000Z:20261221185425Z"
        assert probe()[2] == 1797879265
        print("metadata only and isolated")
        """#)
        #expect(lines.first == "metadata only and isolated")
    }

    @Test func geminiAccountStateValidatesGenerationAndLogoutPane() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let lines = try fixture.runProbeHarness(#"""
        for generation, pane in (("20261216003007Z:20261216003008Z", "%46"), ("x" * 128, "%1")):
            m["write_gemini_account_state"](root, {"keychain_gen": generation, "logout_pane": pane})
            state = m["read_gemini_account_state"](root)
            assert state["keychain_gen"] == generation and state["logout_pane"] == pane
        for generation, pane in ((None, None), (42, 46), ("", ""), ("x" * 129, "46"), ("bad token", "%1;bad")):
            m["write_gemini_account_state"](root, {"keychain_gen": generation, "logout_pane": pane})
            state = m["read_gemini_account_state"](root)
            assert "keychain_gen" not in state and "logout_pane" not in state
        print("state validated")
        """#)
        #expect(lines.first == "state validated")
    }

    @Test func geminiKeychainLogoutRejectsStaleRAMUntilNewLoginReports() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let lines = try fixture.runProbeHarness(#"""
        import io, types
        from unittest.mock import patch
        os.environ["HOLY_AGY_ROTATE_BIN"] = sys.executable
        spawned = []
        m["subprocess"].Popen = lambda cmd, **kw: spawned.append(cmd[1:])
        def capture(email, pane, t):
            os.environ["TMUX_PANE"] = pane
            payload = {"product": "antigravity", "email": email, "quota": {}}
            m["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(payload).encode()))
            assert m["capture_gemini_status"](root, now + t) == 0
        os.environ["HOLY_GEMINI_KEYCHAIN_STATE"] = "cdat:old"
        capture("old@example.com", "%1", 0)
        for name in ("antigravity-cli.json", "antigravity-credits.json"):
            m["write_atomic"](os.path.join(root, name), "{}")
        # Exercise the actual rc=44 path without touching the machine's Keychain.
        del os.environ["HOLY_GEMINI_KEYCHAIN_STATE"]
        del os.environ["HOLY_ANTIGRAVITY_HOME"]
        with patch.object(os.path, "exists", return_value=True), patch.object(m["subprocess"], "run",
                return_value=types.SimpleNamespace(returncode=44, stdout="")):
            capture(None, "%1", 1)
            capture("old@example.com", "%46", 2)
            capture("straggler@example.com", "%46", 3)
        state = m["read_gemini_account_state"](root)
        assert state["active_email"] == "old@example.com" and state["logout_armed"]
        assert state["logout_pane"] == "%1" and state["keychain_gen"] == "old"
        assert m["read_gemini_status"](root)["status"] == "signed_out"
        for name in ("antigravity-cli.json", "antigravity-credits.json"):
            assert not os.path.exists(os.path.join(root, name))
        os.environ["HOLY_GEMINI_KEYCHAIN_STATE"] = "cdat:new"
        capture("old@example.com", "%46", 4)
        assert m["read_gemini_account_state"](root) == state
        assert m["read_gemini_status"](root)["status"] == "signed_out"
        capture("new@example.com", "%1", 5)
        capture("new@example.com", "%1", 6)
        state = m["read_gemini_account_state"](root)
        assert state["active_email"] == "new@example.com" and not state["logout_armed"]
        assert state["keychain_gen"] == "new" and "logout_pane" not in state
        assert state["switched_at"] == now + 5 and state["last_straggler_attempt_at"] == {}
        assert m["read_gemini_status"](root)["account_email"] == "new@example.com"
        assert spawned == [["reload", "--exclude-pane", "%1"]], spawned
        print("browser OAuth race held")
        """#)
        #expect(lines.first == "browser OAuth race held")
    }

    @Test(arguments: ["disabled", "unavailable", "cdat:old"])
    func geminiLogoutPaneCannotBeHijacked(keychainState: String) throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let lines = try fixture.runProbeHarness(#"""
        import io, types
        if "\#(keychainState)" != "disabled":
            os.environ["HOLY_GEMINI_KEYCHAIN_STATE"] = "\#(keychainState)"
        m["write_gemini_account_state"](root, {"active_email": "old@example.com", "logout_armed": True,
            "logout_pane": "%1", "keychain_gen": "old"})
        original = m["read_gemini_account_state"](root)
        os.environ["TMUX_PANE"] = "%46"
        payload = {"product": "antigravity", "email": "other@example.com", "quota": {}}
        m["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(payload).encode()))
        m["capture_gemini_status"](root, now)
        assert m["read_gemini_account_state"](root) == original
        assert m["read_gemini_status"](root) == {}
        print("logout pane protected")
        """#)
        #expect(lines.first == "logout pane protected")
    }

    @Test func geminiKeychainGenerationSwitchesWithoutLogoutAndIgnoresEmptyFrames() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let lines = try fixture.runProbeHarness(#"""
        import io, types
        os.environ["TMUX_PANE"] = "%1"
        os.environ["HOLY_AGY_ROTATE_BIN"] = sys.executable
        spawned = []
        m["subprocess"].Popen = lambda cmd, **kw: spawned.append(cmd[1:])
        def capture(email, generation):
            os.environ["HOLY_GEMINI_KEYCHAIN_STATE"] = "cdat:" + generation
            payload = {"product": "antigravity", "email": email, "quota": {}}
            m["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(payload).encode()))
            m["capture_gemini_status"](root, now)
        capture("old@example.com", "old")
        for name in ("antigravity-cli.json", "antigravity-credits.json"):
            m["write_atomic"](os.path.join(root, name), "{}")
        capture(None, "old")
        assert not m["read_gemini_account_state"](root)["logout_armed"]
        assert m["read_gemini_status"](root)["account_email"] == "old@example.com"
        assert os.path.exists(os.path.join(root, "antigravity-cli.json"))
        capture("new@example.com", "new")
        capture("new@example.com", "new")
        assert m["read_gemini_account_state"](root)["active_email"] == "new@example.com"
        assert m["read_gemini_account_state"](root)["keychain_gen"] == "new"
        assert spawned == [["reload", "--exclude-pane", "%1"]], spawned
        for name in ("antigravity-cli.json", "antigravity-credits.json"):
            assert not os.path.exists(os.path.join(root, name))
        capture("new@example.com", "new:refresh")
        assert m["read_gemini_account_state"](root)["keychain_gen"] == "new:refresh"
        assert len(spawned) == 1
        # Same-email re-login is authoritative when the logout pane reports.
        state = m["read_gemini_account_state"](root)
        state.update(logout_armed=True, logout_pane="%1")
        m["write_gemini_account_state"](root, state)
        capture("new@example.com", "third")
        capture("new@example.com", "third")
        assert len(spawned) == 2 and not m["read_gemini_account_state"](root)["logout_armed"]
        print("generation switches exactly once")
        """#)
        #expect(lines.first == "generation switches exactly once")
    }

    @Test func geminiNonFileStragglersQueueAndRetryWithoutReversingAccount() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let lines = try fixture.runProbeHarness(#"""
        import io, types
        os.environ["HOLY_AGY_ROTATE_BIN"] = sys.executable
        spawned = []
        m["subprocess"].Popen = lambda cmd, **kw: spawned.append((cmd[1:], kw["env"].get("TMUX_PANE")))
        def capture(email, pane, t):
            os.environ["TMUX_PANE"] = pane
            payload = {"product": "antigravity", "email": email, "quota": {}}
            m["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(payload).encode()))
            m["capture_gemini_status"](root, now + t)
        capture("new@example.com", "%7", 0)
        for pane, t in (("%1", 1), ("%46", 2), ("%1", 3), ("%46", 4), ("%1", 16), ("bad", 17)):
            capture("old@example.com", pane, t)
        state = m["read_gemini_account_state"](root)
        assert state["pending_panes"] == ["%1", "%46"]
        assert state["last_straggler_attempt_at"] == {"%1": now + 16, "%46": now + 2}
        assert state["active_email"] == "new@example.com" and not state["logout_armed"]
        assert m["read_gemini_status"](root)["account_email"] == "new@example.com"
        assert spawned == [(["reload", "--no-notify", "--only-pane", "%1"], None),
                           (["reload", "--no-notify", "--only-pane", "%46"], None),
                           (["reload", "--no-notify", "--only-pane", "%1"], None)], spawned
        print("fallback catch-up queued and paced")
        """#)
        #expect(lines.first == "fallback catch-up queued and paced")
    }

    @Test func geminiCallbackIsBoundedAndPersistsNoUnrelatedOrSecretFields() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        #expect(try fixture.captureGemini(#"{"product":"antigravity","email":"one@example.com","access_token":"secret-fixture","transcript_path":"private-fixture","quota":{"gemini-weekly":{"remaining_fraction":0.5}}}"#).isEmpty)
        let url = fixture.paths.usageDirectoryURL.appendingPathComponent("antigravity-status.json")
        let saved = try String(contentsOf: url, encoding: .utf8)
        #expect(!saved.contains("secret-fixture"))
        #expect(!saved.contains("private-fixture"))
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
        _ = try fixture.captureGemini(String(repeating: "x", count: 65_537))
        #expect(try fixture.readJSON(url)["status"] as? String == "unavailable")
        _ = try fixture.captureGemini("{broken")
        #expect(try fixture.readJSON(url)["status"] as? String == "unavailable")
    }

    @Test func geminiFreshnessResetDisabledAndUnknownUnitsStayExplicit() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let lines = try fixture.runProbeHarness("""
        payload = {"product": "antigravity", "email": "one@example.com", "quota": {
          "gemini-weekly": {"remaining_fraction": 0.1, "reset_in_seconds": 10},
          "gemini-disabled": {"remaining_fraction": 0, "disabled": True},
          "gemini-amount": {"remaining_amount": 42},
          "gemini-bad": {"remaining_fraction": 2},
          "gemini-bool": {"remaining_fraction": True},
          "gemini-nan": {"remaining_fraction": float("nan")}}}
        value = m["normalize_gemini"](payload, now)
        print(m["compose_segment"]([], policy, now, gemini=value))
        m["write_atomic"](os.path.join(root, "antigravity-status.json"), json.dumps(value))
        print(m["compose_segment"]([], policy, now + 11, gemini=m["collect_gemini"](root, now + 11)))
        print(json.dumps(m["collect_gemini"](root, now + 121)))
        print(json.dumps(m["collect_gemini"](root, now - 10)))
        """)
        #expect(lines[0].contains("wk 90%%"))
        #expect(lines[0].contains("disabled disabled"))
        #expect(lines[0].contains("amount unit?"))
        #expect(lines[0].contains("bad unavailable"))
        #expect(lines[0].contains("bool unavailable"))
        #expect(lines[0].contains("nan unavailable"))
        #expect(!lines[1].contains("90%%"))
        #expect(lines[1].contains("wk stale"))
        for line in lines[2...3] {
            let reading = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            #expect(reading["status"] as? String == "stale")
            #expect((reading["buckets"] as? [[String: Any]])?.isEmpty == true)
        }
    }

    @Test func geminiAndProviderLabelsRemainInertAndIndependent() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let lines = try fixture.runProbeHarness("""
        value = m["normalize_gemini"]({"product": "antigravity", "email": "one@example.com", "quota": {
            "gemini-#(touch SECRET)%H#{E:status-left}" + "x" * 70: {"remaining_fraction": 0.5}}}, now)
        buckets = [{"key": "session", "percent": 10}, {"key": "gemini:fake", "percent": 100},
                   {"key": "unknown", "percent": 100},
                   {"key": "codex:test", "percent": 20, "short": "#(unsafe)%H"}]
        print(m["compose_segment"](buckets, policy, now, gemini=value, stale_seconds=300))
        print(m["compose_segment"](buckets, policy, now, gemini={"status": "unavailable"}))
        """)
        #expect(!lines[0].contains("#("))
        #expect(!lines[0].contains("#{"))
        #expect(!lines[0].contains("%H"))
        #expect(!lines[0].contains("100%%"))
        #expect(lines[0].contains("50%%"))
        #expect(lines[0].range(of: "stale")!.lowerBound < lines[0].range(of: "⌁ codex")!.lowerBound)
        #expect(lines[1].contains("5h 10%%"))
        #expect(lines[1].contains("unsafeH 20%%"))
        #expect(lines[1].contains("gemini#[nodim] unavailable"))
    }

    @Test func geminiCLIPollReadsSignedInUsageCachesAndNeverOpensOAuthWhenSignedOut() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let agyHome = fixture.root.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        try FileManager.default.createDirectory(at: agyHome, withIntermediateDirectories: true)
        let invocationsLog = fixture.root.appendingPathComponent("agy-invocations.log")
        let authMarker = fixture.root.appendingPathComponent("keychain-signed-in")
        let fakeAgy = fixture.root.appendingPathComponent(".local/bin/agy")
        try fixture.write("""
        #!/usr/bin/python3
        import json, os, pathlib, sys
        log = pathlib.Path(\(String(reflecting: invocationsLog.path)))
        marker = pathlib.Path(\(String(reflecting: authMarker.path)))
        ssh_present = any(k in os.environ for k in ("SSH_CLIENT", "SSH_CONNECTION", "SSH_TTY"))
        with log.open("a", encoding="utf-8") as handle:
            handle.write(("ssh=" + str(ssh_present) + " ") + " ".join(sys.argv[1:]) + "\\n")
        if ssh_present or not marker.exists():
            sys.stderr.write("Please sign in to view available models.\\n")
            sys.exit(1)
        if sys.argv[1:] == ["models"]:
            print("gemini-4-carbon-medium\\tGemini 4 Carbon (Medium)")
            sys.exit(0)
        usage_calls = [line for line in log.read_text().splitlines() if "/usage" in line]
        fraction_5h = 0.9254 if len(usage_calls) <= 1 else 0.50
        print(json.dumps({
            "conversation_id": "",
            "status": "SUCCESS",
            "duration_seconds": 0,
            "num_turns": 0,
            "usage": {"total_tokens": 0},
            "command": {
                "name": "usage",
                "data": {
                    "groups": [
                        {
                            "name": "Gemini Models",
                            "buckets": [
                                {"id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.9734, "reset_time": "2099-01-01T00:00:00Z"},
                                {"id": "gemini-5h", "window": "5h", "remaining_fraction": fraction_5h, "reset_time": "2099-01-01T00:00:00Z"}
                            ]
                        },
                        {
                            "name": "Claude and GPT models",
                            "buckets": [
                                {"id": "3p-weekly", "window": "weekly", "remaining_fraction": 0.0, "reset_time": "2099-01-01T00:00:00Z"}
                            ]
                        }
                    ]
                }
            }
        }))
        """, to: fakeAgy)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeAgy.path)

        let lines = try fixture.runProbeHarness("""
        os.environ["SSH_CONNECTION"] = "192.0.2.1 50000 192.0.2.2 22"
        signed_out = m["collect_gemini"](root, now, 10.0)
        print(json.dumps(signed_out))
        with open(\(String(reflecting: authMarker.path)), "w", encoding="utf-8") as handle:
            handle.write("1")
        # A known identity binds the first headless result. Untagged legacy
        # caches are covered separately and must be discarded, not relabeled.
        identity = m["normalize_gemini"]({"product": "antigravity", "email": "one@example.com", "quota": {}}, now - 121)
        m["write_atomic"](os.path.join(root, "antigravity-status.json"), json.dumps(identity))
        first = m["collect_gemini"](root, now, 10.0)
        half_stale_statusline = m["normalize_gemini"]({
            "product": "antigravity",
            "email": "one@example.com",
            "version": "1.5.14",
            "quota": {
                "gemini-5h": {"remaining_fraction": 0.88, "reset_time": "2020-01-01T00:00:00Z"},
                "gemini-weekly": {"remaining_fraction": 0.96, "reset_time": "2099-01-01T00:00:00Z"}
            }
        }, now + 60)
        m["write_atomic"](os.path.join(root, "antigravity-status.json"), json.dumps(half_stale_statusline))
        cached = m["collect_gemini"](root, now + 60, 10.0)
        print(json.dumps(first))
        print(json.dumps(cached))
        print(m["compose_segment"]([], policy, now + 60, gemini=cached))
        os.remove(os.path.join(root, "antigravity-status.json"))
        forced = m["collect_gemini"](root, now + 61, 10.0, force=True)
        print(m["compose_segment"]([], policy, now + 61, gemini=forced))
        os.remove(\(String(reflecting: authMarker.path)))
        after_logout = m["collect_gemini"](root, now + 62, 10.0, force=True)
        print(json.dumps(after_logout))
        """)

        let signedOut = try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        #expect(signedOut["status"] as? String == "signed_out")
        let first = try #require(try JSONSerialization.jsonObject(with: Data(lines[1].utf8)) as? [String: Any])
        #expect(first["account_email"] as? String == "one@example.com")
        let parsed = try #require(HolyClaudeUsageSnapshotParser.geminiStatus(from: first))
        #expect(parsed.status == "current")
        #expect(parsed.source == "antigravity-cli")
        #expect(parsed.buckets.map(\.key) == ["gemini:gemini-5h", "gemini:gemini-weekly"])
        #expect(parsed.buckets.first { $0.key == "gemini:gemini-5h" }?.windowSeconds == 18_000)
        #expect(parsed.buckets.first { $0.key == "gemini:gemini-weekly" }?.windowSeconds == 604_800)
        let recovered = try #require(try JSONSerialization.jsonObject(with: Data(lines[2].utf8)) as? [String: Any])
        #expect(recovered["account_email"] as? String == "one@example.com")
        #expect(recovered["cli_version"] as? String == "1.5.14")
        #expect(lines[3].contains("⌁ gemini#[nodim] 5h 7%% · wk 3%%"))
        #expect(!lines[3].contains("stale"))
        #expect(!lines[3].contains("100%%"))
        #expect(lines[4].contains("⌁ gemini#[nodim] 5h 50%% · wk 3%%"))
        let afterLogout = try #require(try JSONSerialization.jsonObject(with: Data(lines[5].utf8)) as? [String: Any])
        #expect(afterLogout["status"] as? String == "signed_out")
        let calls = try String(contentsOf: invocationsLog, encoding: .utf8).split(separator: "\n")
        // Signed-out runs only called `models` and never `-p /usage`; SSH_* was stripped on macOS; +60s used cache.
        #expect(calls.allSatisfy { $0.hasPrefix("ssh=False ") })
        #expect(calls.filter { $0.contains("/usage") }.count == 2)
    }

    @Test func wrapUpRequestExpiresAndCancels() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try HolyClaudeUsageBridge.requestWrapUp(
            paths: fixture.paths,
            policy: policy,
            accountEmail: "alice@example.com",
            reason: "test",
            now: now
        )
        #expect(HolyClaudeUsageBridge.activeWrapUpRequest(paths: fixture.paths, now: now)?.reason == "test")
        #expect(HolyClaudeUsageBridge.activeWrapUpRequest(
            paths: fixture.paths,
            now: now.addingTimeInterval(policy.leadMinutes * 60 + 1)
        ) == nil)
        try HolyClaudeUsageBridge.cancelWrapUp(paths: fixture.paths)
        #expect(HolyClaudeUsageBridge.activeWrapUpRequest(paths: fixture.paths, now: now) == nil)
    }

    // MARK: - Generated guard hook (Python mirror)

    @Test func guardStaysSilentAtNormalUsage() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        try fixture.write(latestJSON(percent: 10), to: fixture.paths.latestURL)
        let output = try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "s1")
        #expect(output == nil)
    }

    @Test func guardWarnsOncePerLevelAcrossSessions() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        try fixture.write(latestJSON(percent: policy.warnPercent + 1), to: fixture.paths.latestURL)

        let first = try #require(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "s1"))
        let context = try #require(first["additionalContext"] as? String)
        #expect(context.contains("HOLY USAGE NOTICE"))
        #expect(context.contains("keep working exactly as you were"))
        #expect(context.contains("Session (5h) 76%"))
        #expect(first["permissionDecision"] == nil)

        // Same level again, in this session or any other: suppressed.
        #expect(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "s1") == nil)
        #expect(try fixture.runGuard(event: "UserPromptSubmit", tool: nil, sessionID: "s9") == nil)

        // Crossing into restrain announces once more, then goes quiet too.
        try fixture.write(latestJSON(percent: policy.restrainPercent + 1), to: fixture.paths.latestURL)
        let restrain = try #require(try fixture.runGuard(event: "UserPromptSubmit", tool: nil, sessionID: "s9"))
        #expect((restrain["additionalContext"] as? String)?.contains("no new subagents") == true)
        #expect(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "s1") == nil)

        // Falling back to warn inside the same window stays quiet.
        try fixture.write(latestJSON(percent: policy.warnPercent + 1), to: fixture.paths.latestURL)
        #expect(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "s1") == nil)

        // Once the window that raised it has reset, a fresh crossing announces.
        let stateURL = fixture.paths.usageDirectoryURL
            .appendingPathComponent("guard-state", isDirectory: true)
            .appendingPathComponent("announced.json")
        try fixture.write(
            #"{"account": "alice@example.com", "level": "restrain", "until": \#(Date().timeIntervalSince1970 - 1)}"#,
            to: stateURL
        )
        #expect(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "s1") != nil)

        // Another account starts its own count.
        try fixture.write(latestJSON(percent: policy.warnPercent + 1, email: "other@example.com"), to: fixture.paths.latestURL)
        #expect(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "s1") != nil)
    }

    @Test func guardDeniesSubagentSpawnsAtCritical() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        try fixture.write(latestJSON(percent: policy.criticalPercent + 3), to: fixture.paths.latestURL)

        let spawn = try #require(try fixture.runGuard(event: "PreToolUse", tool: "Agent", sessionID: "s2"))
        #expect(spawn["permissionDecision"] as? String == "deny")
        #expect((spawn["permissionDecisionReason"] as? String)?.contains("Subagent spawns are denied") == true)
        #expect((spawn["additionalContext"] as? String)?.contains("PAUSED (usage cap):") == true)

        // Every ordinary tool call carries the instruction at critical.
        let bash1 = try #require(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "s2"))
        let bash2 = try #require(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "s2"))
        #expect(bash1["permissionDecision"] == nil)
        #expect((bash1["additionalContext"] as? String)?.contains("wrap up NOW") == true)
        #expect(bash2["additionalContext"] != nil)

        // A user prompt is never blocked, only informed.
        let prompt = try #require(try fixture.runGuard(event: "UserPromptSubmit", tool: nil, sessionID: "s2"))
        #expect(prompt["permissionDecision"] == nil)
        #expect(prompt["additionalContext"] != nil)
    }

    @Test func guardRestrainsSpawnsButKeepsWorkMovingAtRestrain() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        try fixture.write(latestJSON(percent: policy.restrainPercent + 1), to: fixture.paths.latestURL)

        // New subagents are refused, with a reason that says to keep going here.
        let spawn = try #require(try fixture.runGuard(event: "PreToolUse", tool: "Agent", sessionID: "s3"))
        #expect(spawn["permissionDecision"] as? String == "deny")
        #expect((spawn["permissionDecisionReason"] as? String)?.contains("No new subagents from here") == true)
        let context = try #require(spawn["additionalContext"] as? String)
        #expect(context.contains("no new subagents"))
        #expect(context.contains("Keep the work in hand moving"))
        #expect(!context.contains("PAUSED (usage cap):"))

        // Ordinary work is not blocked, and the notice follows the warn cadence:
        // a denial does not count as an announcement, so the next call announces
        // once, then stays quiet.
        let bash1 = try #require(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "s3"))
        #expect(bash1["permissionDecision"] == nil)
        #expect((bash1["additionalContext"] as? String)?.contains("no new subagents") == true)
        #expect(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "s3") == nil)
    }

    @Test func guardIgnoresProjectionFieldsLeftInOlderSnapshots() throws {
        // 2026-10-08: a snapshot six hours old still carried a burn-rate ETA
        // that had already passed, and "cap in ~0 min" paused a session at 2%.
        // Projection fields are no longer read, from any snapshot.
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let stale = latestJSON(percent: 2).replacingOccurrences(
            of: "\"is_active\": true",
            with: "\"is_active\": true, \"rate_percent_per_hour\": 48.0, \"eta_full_at\": \(Int(Date().timeIntervalSince1970) - 4 * 3_600)"
        )
        try fixture.write(stale, to: fixture.paths.latestURL)
        #expect(try fixture.runGuard(event: "PreToolUse", tool: "Agent", sessionID: "s10") == nil)
        #expect(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "s10") == nil)
    }

    @Test func guardIgnoresMachineWindowsThatAlreadyReset() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        // The probe last ran inside a session window that has since reset:
        // its number describes headroom that no longer exists.
        try fixture.write(
            latestJSON(percent: policy.criticalPercent + 2, resetsAt: Date().addingTimeInterval(-600)),
            to: fixture.paths.latestURL
        )
        #expect(try fixture.runGuard(event: "PreToolUse", tool: "Agent", sessionID: "s11") == nil)
        #expect(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "s11") == nil)
    }

    @Test func guardPrefersTheSessionsOwnReading() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        // Machine-wide says calm; this session's own status line says it is
        // nearly capped (it runs under a different account).
        try fixture.write(latestJSON(percent: 5), to: fixture.paths.latestURL)
        try fixture.write(
            sessionJSON(fiveHour: policy.criticalPercent + 1, resetsAt: Date().addingTimeInterval(3_600)),
            to: fixture.paths.sessionsDirectoryURL.appendingPathComponent("abc-123.json")
        )
        let own = try #require(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "abc-123"))
        #expect((own["additionalContext"] as? String)?.contains("wrap up NOW") == true)
        #expect(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "other") == nil)
    }

    @Test func guardHonorsWrapUpRequestUntilAccountChanges() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        try fixture.write(latestJSON(percent: 5), to: fixture.paths.latestURL)
        try HolyClaudeUsageBridge.requestWrapUp(
            paths: fixture.paths,
            policy: policy,
            accountEmail: "alice@example.com",
            reason: "switching accounts"
        )
        let paused = try #require(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "s3"))
        #expect((paused["additionalContext"] as? String)?.contains("asked every session to pause") == true)
        let spawn = try #require(try fixture.runGuard(event: "PreToolUse", tool: "Task", sessionID: "s3"))
        #expect(spawn["permissionDecision"] as? String == "deny")

        // The keychain moved to another account: the request no longer applies.
        try fixture.write(latestJSON(percent: 5, email: "second@example.com"), to: fixture.paths.latestURL)
        #expect(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "s3") == nil)
    }

    @Test func guardDropsMachineSnapshotFromAPreviousAccount() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        // This test proves refresh scheduling, not authenticated acquisition.
        // The child must remain a disposable recorder, never a real Keychain,
        // provider-network or user-tmux probe.
        try fixture.write("""
        #!/usr/bin/python3
        import json, pathlib, sys
        pathlib.Path(__file__).with_name("refresh-fixture-args.json").write_text(json.dumps(sys.argv[1:]))
        """, to: fixture.paths.probeURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.paths.probeURL.path)
        // The keychain (as Claude records it) has moved to a second account,
        // but the probe's last snapshot — critical — still belongs to the first.
        try fixture.write(
            #"{"oauthAccount": {"emailAddress": "second@example.com"}}"#,
            to: fixture.root.appendingPathComponent(".claude.json")
        )
        try fixture.write(latestJSON(percent: policy.criticalPercent + 5), to: fixture.paths.latestURL)

        // Someone else's headroom is not this account's emergency.
        #expect(try fixture.runGuard(event: "PreToolUse", tool: "Agent", sessionID: "s5") == nil)
        // And the guard asked the probe for a fresh read (forced through any backoff).
        #expect(FileManager.default.fileExists(
            atPath: fixture.paths.usageDirectoryURL.appendingPathComponent("refresh-requested").path
        ))
        let argumentsURL = fixture.paths.probeURL.deletingLastPathComponent().appendingPathComponent("refresh-fixture-args.json")
        let deadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: argumentsURL.path), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(try JSONSerialization.jsonObject(with: Data(contentsOf: argumentsURL)) as? [String] == ["--force"])

        // This session's own reading still counts, whichever account it came from.
        try fixture.write(
            sessionJSON(fiveHour: policy.criticalPercent + 1, resetsAt: Date().addingTimeInterval(3_600)),
            to: fixture.paths.sessionsDirectoryURL.appendingPathComponent("abc-123.json")
        )
        let own = try #require(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "abc-123"))
        #expect((own["additionalContext"] as? String)?.contains("second@example.com") == true)
    }

    @Test func guardMirrorsSwiftEvaluatorAcrossFixtures() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let cases: [(percent: Double, severity: String?)] = [
            (10, nil),
            (policy.warnPercent - 0.5, nil),
            (policy.warnPercent, nil),
            (policy.restrainPercent - 0.5, nil),
            (policy.restrainPercent, nil),
            (policy.criticalPercent - 0.5, nil),
            (policy.criticalPercent, nil),
            (100, nil),
            (20, "warning"),
        ]
        for testCase in cases {
            let sessionID = "mirror-\(Int(testCase.percent))-\(testCase.severity ?? "n")"
            let swiftBucket = bucket(percent: testCase.percent, severity: testCase.severity)
            let swiftLevel = HolyClaudeUsageEvaluator.level(for: swiftBucket, policy: policy, now: Date())?.level ?? .normal
            try fixture.write(
                latestJSON(percent: testCase.percent, severity: testCase.severity, singleBucket: true),
                to: fixture.paths.latestURL
            )
            // Warn announces once across sessions; silence here must mean normal.
            try? FileManager.default.removeItem(at: fixture.paths.usageDirectoryURL
                .appendingPathComponent("guard-state", isDirectory: true)
                .appendingPathComponent("announced.json"))
            let output = try fixture.runGuard(event: "PreToolUse", tool: "Agent", sessionID: sessionID)
            let pythonLevel: HolyClaudeUsageLevel
            if output == nil {
                pythonLevel = .normal
            } else if output?["permissionDecision"] as? String == "deny" {
                let text = output?["additionalContext"] as? String ?? ""
                if text.contains("REACHED") {
                    pythonLevel = .capped
                } else if text.contains("wrap up NOW") {
                    pythonLevel = .critical
                } else {
                    pythonLevel = .restrain
                }
            } else {
                pythonLevel = .warn
            }
            #expect(pythonLevel == swiftLevel, "percent \(testCase.percent) severity \(String(describing: testCase.severity))")
        }
    }

    @Test func probeComposesGreenBarSegmentMirroringLevels() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let harness = """
        import runpy, sys, time
        module = runpy.run_path(sys.argv[1], run_name="probe_test")
        now = time.time()
        buckets = [
            {"key": "session", "percent": 30.0},
            {"key": "weekly_all", "percent": \(policy.warnPercent + 1)},
            {"key": "weekly_scoped:Fable", "percent": \(policy.criticalPercent + 1)},
            {"key": "weekly_scoped:Fa#(whoami)%H;'`ble", "percent": 10.0},
        ]
        policy = {"warn_percent": \(policy.warnPercent), "restrain_percent": \(policy.restrainPercent),
                  "critical_percent": \(policy.criticalPercent),
                  "lead_minutes": \(policy.leadMinutes), "poll_seconds": \(policy.pollSeconds)}
        print(module["compose_segment"](buckets, policy, now))
        print(module["compose_segment"]([], policy, now))
        print(module["compose_segment"](buckets, policy, now, stale_seconds=300, wrap_up=True))
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", harness, fixture.paths.probeURL.path]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        let output = String(
            data: stdout.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines.count >= 3)
        // Calm window stays plain; warn becomes a yellow chip; critical a red one.
        #expect(lines[0].contains("⌁ claude"))
        #expect(lines[0].contains("5h 30%%"))
        #expect(!lines[0].contains("bg=yellow,bold] 5h"))
        #expect(lines[0].contains("#[fg=black,bg=yellow,bold] wk \(Int(policy.warnPercent + 1))%% #[default]"))
        #expect(lines[0].contains("#[fg=white,bg=red,bold] Fable \(Int(policy.criticalPercent + 1))%% #[default]"))
        // A hostile scoped-model name from the API cannot smuggle tmux format
        // syntax into the #{E:...}-expanded option: #( would run a command.
        #expect(lines[0].contains("FawhoamiHble 10%%"))
        #expect(!lines[0].contains("#(whoami)"))
        #expect(!lines[0].contains("%H"))
        // No numbers, no segment: the green bar returns to stock.
        #expect(lines[1].isEmpty)
        // Wrap-up and staleness are visible in the bar itself.
        #expect(lines[2].contains("⏸ WRAP UP"))
        #expect(lines[2].contains("(stale 5m)"))
    }

    @Test func probeNormalizesCodexAndGroupsItsChips() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        // A rollout tail in the codex snake_case shape, for the fallback path.
        let rolloutDir = fixture.root.appendingPathComponent(".codex-home/sessions/2026/09/02")
        try fixture.write(
            #"{"timestamp":"2026-09-02T12:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":41.0,"window_minutes":10080,"resets_at":1788786264},"secondary":null,"plan_type":"pro"}}}"#,
            to: rolloutDir.appendingPathComponent("rollout-2026-09-02T12-00-00-abc.jsonl")
        )
        let harness = """
        import runpy, sys, json, os, time
        module = runpy.run_path(sys.argv[1], run_name="probe_test")
        now = time.time()
        raw = {"rateLimitsByLimitId": {
            "codex": {"limitId": "codex", "limitName": None,
                      "primary": {"usedPercent": 8, "windowDurationMins": 10080, "resetsAt": 1788786264}},
            "codex_topmodel": {"limitId": "codex_topmodel", "limitName": "GPT-5.6-Sol",
                               "primary": {"usedPercent": 12, "windowDurationMins": 300, "resetsAt": 1788385515},
                               "secondary": {"usedPercent": 0, "windowDurationMins": 10080, "resetsAt": 1788972315}},
        }}
        buckets = module["normalize_codex"](raw)
        print(json.dumps(buckets))
        policy = {"warn_percent": \(policy.warnPercent), "restrain_percent": \(policy.restrainPercent),
                  "critical_percent": \(policy.criticalPercent),
                  "lead_minutes": \(policy.leadMinutes), "poll_seconds": \(policy.pollSeconds)}
        claude = [{"key": "session", "label": "Session (5h)", "percent": 30.0}]
        print(module["compose_segment"](claude + buckets, policy, now, codex_resets=1))
        print(json.dumps(module["codex_fallback_buckets"](now)))
        print(module["compose_segment"](claude + buckets, policy, now))
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", harness, fixture.paths.probeURL.path]
        process.environment = [
            "HOLY_CODEX_HOME": fixture.root.appendingPathComponent(".codex-home").path,
            "PATH": "/usr/bin:/bin",
        ]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        let output = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines.count >= 3)

        // Dynamic model naming: whatever limit ids arrive get buckets.
        let buckets = try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [[String: Any]])
        let keys = buckets.compactMap { $0["key"] as? String }
        #expect(keys.contains("codex:codex:primary"))
        #expect(keys.contains("codex:codex_topmodel:primary"))
        #expect(keys.contains("codex:codex_topmodel:secondary"))
        let top = try #require(buckets.first { $0["key"] as? String == "codex:codex_topmodel:primary" })
        #expect(top["short"] as? String == "5.6-Sol 5h")
        #expect(top["label"] as? String == "Codex GPT-5.6-Sol (5h)")
        #expect(top["window_seconds"] as? Int == 300 * 60)

        // The bar groups by vendor and hides zero-percent model chips.
        #expect(lines[1].contains("⌁ claude"))
        #expect(lines[1].contains("⌁ codex"))
        #expect(lines[1].contains("wk 8%%"))
        #expect(lines[1].contains("5.6-Sol 5h 12%%"))
        #expect(!lines[1].contains("5.6-Sol wk"))
        #expect(lines[1].range(of: "⌁ claude")!.lowerBound < lines[1].range(of: "⌁ codex")!.lowerBound)

        // The rollout fallback parses the snake_case snapshot.
        let fallback = try #require(try JSONSerialization.jsonObject(with: Data(lines[2].utf8)) as? [[String: Any]])
        #expect(fallback.count == 1)
        #expect(fallback[0]["key"] as? String == "codex:codex:primary")
        #expect((fallback[0]["percent"] as? NSNumber)?.doubleValue == 41.0)

        // The banked reset-credit counter rides the codex group; without a
        // reported number it is absent, never a phantom zero.
        #expect(lines[1].contains("↻1"))
        #expect(lines.count >= 4)
        #expect(!lines[3].contains("↻"))
    }

    @Test func guardNeverActsOnCodexGeminiOrUnknownBuckets() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let resets = Int(Date().timeIntervalSince1970) + 3_600
        try fixture.write("""
        {"schema": 1, "fetched_at": \(Int(Date().timeIntervalSince1970)),
         "account": {"email": "alice@example.com"},
         "buckets": [
           {"key": "session", "label": "Session (5h)", "percent": 10, "severity": "normal", "resets_at": \(resets), "window_seconds": 18000, "is_active": true},
           {"key": "codex:codex:primary", "label": "Codex (week)", "percent": 99, "severity": null, "resets_at": \(resets), "window_seconds": 604800, "is_active": true},
           {"key": "gemini:gemini-weekly", "label": "Gemini", "percent": 100, "resets_at": \(resets)},
           {"key": "future-provider:weekly", "label": "Unknown", "percent": 100, "resets_at": \(resets)}
         ],
         "extra_usage": {"enabled": false}, "error": null}
        """, to: fixture.paths.latestURL)
        // Other providers must not pause Claude work or deny spawns.
        #expect(try fixture.runGuard(event: "PreToolUse", tool: "Agent", sessionID: "s9") == nil)
        #expect(try fixture.runGuard(event: "PreToolUse", tool: "Bash", sessionID: "s9") == nil)
    }

    @Test func probeHonorsRateLimitBackoffWithoutTouchingTheNetwork() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.installGuard(policy: policy)
        let backoffUntil = Int(Date().timeIntervalSince1970) + Int(policy.pollSeconds) * 5
        let held = latestJSON(percent: 40).replacingOccurrences(
            of: "\"error\": null",
            with: "\"error\": null, \"backoff_until\": \(backoffUntil)"
        )
        try fixture.write(held, to: fixture.paths.latestURL)
        let before = try fixture.readJSON(fixture.paths.latestURL)
        _ = try fixture.captureGemini(#"{"product":"antigravity","email":"one@example.com","quota":{"gemini-weekly":{"remaining_fraction":0.5}}}"#)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [fixture.paths.probeURL.path]
        process.environment = [
            "HOLY_USAGE_DIR": fixture.paths.usageDirectoryURL.path,
            "HOLY_TMUX_BIN": "/usr/bin/true",
            "HOME": fixture.root.path,
            "PATH": "/usr/bin:/bin",
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()

        // Claude's backoff must not prevent a fresh Gemini observation.
        #expect(process.terminationStatus == 1)
        var after = try fixture.readJSON(fixture.paths.latestURL)
        let gemini = try #require(after.removeValue(forKey: "gemini") as? [String: Any])
        #expect(gemini["status"] as? String == "current")
        #expect((gemini["buckets"] as? [[String: Any]])?.first?["percent"] as? Double == 50)
        #expect(NSDictionary(dictionary: after).isEqual(to: before))
    }

    // MARK: - Helpers

    private func level(percent: Double) -> HolyClaudeUsageLevel? {
        HolyClaudeUsageEvaluator.level(for: bucket(percent: percent), policy: policy, now: now)?.level
    }

    private func bucket(
        key: String = "session",
        percent: Double,
        severity: String? = nil
    ) -> HolyClaudeUsageBucket {
        HolyClaudeUsageBucket(
            key: key,
            label: key == "session" ? "Session (5h)" : key,
            percent: percent,
            severity: severity,
            resetsAt: now.addingTimeInterval(3_600),
            windowSeconds: 5 * 3_600,
            isActive: true
        )
    }

    /// A probe snapshot. Reset times default to an hour from the real clock
    /// because the guard ignores machine-wide windows that have already reset.
    private func latestJSON(
        percent: Double,
        email: String = "alice@example.com",
        severity: String? = nil,
        singleBucket: Bool = false,
        resetsAt: Date? = nil
    ) -> String {
        let sev = severity.map { "\"\($0)\"" } ?? "\"normal\""
        let resets = Int((resetsAt ?? Date().addingTimeInterval(3_600)).timeIntervalSince1970)
        let weekly = singleBucket ? "" : """
            ,{"key": "weekly_all", "label": "Week (all models)", "percent": 4, "severity": "normal", "resets_at": \(resets + 86_400), "window_seconds": 604800, "is_active": false},
            {"key": "weekly_scoped:Fable", "label": "Week (Fable)", "percent": 7, "severity": "normal", "resets_at": \(resets + 86_400), "window_seconds": 604800, "is_active": false}
            """
        return """
        {"schema": 1, "fetched_at": \(Int(Date().timeIntervalSince1970)),
         "account": {"email": "\(email)", "account_uuid": "u1", "organization": "org", "subscription": "max", "tier": "default_claude_max_20x", "token_expires_at": \(resets)},
         "buckets": [
           {"key": "session", "label": "Session (5h)", "percent": \(percent), "severity": \(sev), "resets_at": \(resets), "window_seconds": 18000, "is_active": true}
           \(weekly)
         ],
         "extra_usage": {"enabled": false, "spend_limit_reached": false},
         "error": null}
        """
    }

    private func sessionJSON(fiveHour: Double, resetsAt: Date? = nil) -> String {
        let resets = Int((resetsAt ?? now.addingTimeInterval(3_600)).timeIntervalSince1970)
        return """
        {"t": \(Int(Date().timeIntervalSince1970)), "session_id": "abc-123", "pane": "%7", "cwd": "/Users/operator/proj",
         "five_hour": {"percent": \(fiveHour), "resets_at": \(resets)},
         "seven_day": {"percent": 5, "resets_at": \(resets + 86_400)}}
        """
    }

    private struct Fixture {
        let root: URL
        let paths: HolyClaudeUsageBridgePaths

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("holy-claude-usage-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            paths = HolyClaudeUsageBridgePaths(
                settingsURL: root.appendingPathComponent(".claude/settings.json"),
                probeURL: root.appendingPathComponent("Holy/claude-usage-probe.py"),
                guardURL: root.appendingPathComponent("Holy/claude-usage-guard.py"),
                usageDirectoryURL: root.appendingPathComponent("Holy/usage", isDirectory: true)
            )
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }

        func installGuard(policy: HolyClaudeUsagePolicy) throws {
            _ = try HolyClaudeUsageBridge.install(paths: paths, policy: policy)
        }

        func runProbeHarness(_ body: String) throws -> [String] {
            let harness = """
            import json, os, runpy, sys, time
            m = runpy.run_path(sys.argv[1], run_name="probe_fixture")
            root = os.environ["HOLY_USAGE_DIR"]
            policy = m["load_policy"](root)
            now = time.time()
            \(body)
            """
            return try runPython(["-c", harness, paths.probeURL.path])
                .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        }

        func captureGemini(_ payload: String) throws -> String {
            try runPython([paths.probeURL.path, "--antigravity-statusline"], input: payload)
        }

        private func runPython(_ arguments: [String], input: String = "") throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = arguments
            process.environment = [
                "HOLY_USAGE_DIR": paths.usageDirectoryURL.path, "HOME": root.path,
                "HOLY_ANTIGRAVITY_HOME": root.appendingPathComponent(".gemini/antigravity-cli").path,
                "PATH": "/usr/bin:/bin", "HOLY_TMUX_BIN": "/usr/bin/false",
            ]
            let stdin = Pipe()
            let stdout = Pipe()
            let stderr = Pipe()
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = stderr
            try process.run()
            stdin.fileHandleForWriting.write(Data(input.utf8))
            try stdin.fileHandleForWriting.close()
            let output = stdout.fileHandleForReading.readDataToEndOfFile()
            let error = stderr.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0, "\(String(data: error, encoding: .utf8) ?? "")")
            return String(data: output, encoding: .utf8) ?? ""
        }

        func write(_ contents: String, to url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url, options: .atomic)
        }

        func writeJSON(_ object: [String: Any], to url: URL) throws {
            let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }

        func readJSON(_ url: URL) throws -> [String: Any] {
            let data = try Data(contentsOf: url)
            return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        func commands(in settings: [String: Any]) -> [String] {
            guard let hooks = settings["hooks"] as? [String: Any] else { return [] }
            return hooks.keys.sorted().flatMap { event -> [String] in
                let groups = hooks[event] as? [[String: Any]] ?? []
                return groups.flatMap { group in
                    (group["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
                }
            }
        }

        /// Runs the generated hook exactly as Claude Code would: hook JSON on
        /// stdin, `hookSpecificOutput` JSON on stdout, or nothing.
        func runGuard(event: String, tool: String?, sessionID: String) throws -> [String: Any]? {
            var input: [String: Any] = ["hook_event_name": event, "session_id": sessionID, "cwd": "/tmp"]
            if let tool { input["tool_name"] = tool }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = [paths.guardURL.path]
            process.environment = ["HOLY_USAGE_DIR": paths.usageDirectoryURL.path, "HOME": root.path, "PATH": "/usr/bin:/bin"]
            let stdin = Pipe()
            let stdout = Pipe()
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            try process.run()
            stdin.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: input))
            try stdin.fileHandleForWriting.close()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
            guard !data.isEmpty else { return nil }
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try #require(object["hookSpecificOutput"] as? [String: Any])
        }
    }
}
