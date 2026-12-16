import Foundation
import Testing
@testable import Ghostty

/// 2026-11-02: the weekly Codex window hit 100% at 13:08 and the bar kept
/// saying 100% while every lane kept working, because the account's
/// promotional credit balance (62,500 granted 2026-09-30) started paying in
/// the same minute. The bar now says so: the balance beside the window, and
/// a yellow `on credits` chip the moment the plan stops paying.
struct HolyCodexCreditsTests {
    private let policy = HolyClaudeUsagePolicy.default

    @Test func probeReadsTheBalanceAndNamesTheMomentCodexDrawsOnIt() throws {
        let fixture = try CreditsFixture()
        defer { fixture.remove() }
        try fixture.install(policy: policy)
        let harness = """
        import json, runpy, sys, time
        module = runpy.run_path(sys.argv[1], run_name="probe_test")
        now = time.time()
        policy = {"warn_percent": \(policy.warnPercent), "restrain_percent": \(policy.restrainPercent),
                  "critical_percent": \(policy.criticalPercent),
                  "lead_minutes": \(policy.leadMinutes), "poll_seconds": \(policy.pollSeconds)}
        spent = [{"key": "codex:codex:primary", "percent": 100.0, "short": "wk", "bar": True}]
        healthy = [{"key": "codex:codex:primary", "percent": 40.0, "short": "wk", "bar": True}]
        rpc_credits = {"hasCredits": True, "unlimited": False, "balance": "58467.7903000000"}
        drawing = module["codex_credits_meta"](rpc_credits, False, spent)
        paying = module["codex_credits_meta"](rpc_credits, True, healthy)
        rollout = module["codex_credits_meta"]({"has_credits": True, "unlimited": False, "balance": "62500.0000000000"}, None, spent)
        rollout_healthy = module["codex_credits_meta"]({"has_credits": True, "unlimited": False, "balance": "62500.0"}, None, healthy)
        none = module["codex_credits_meta"]({"hasCredits": False, "unlimited": False, "balance": "0"}, False, spent)
        print(json.dumps([drawing, paying, rollout, rollout_healthy, none, module["codex_credits_meta"](None, False, spent)]))
        print(module["compose_segment"](spent, policy, now, codex_resets=3, codex_credits=drawing))
        print(module["compose_segment"](healthy, policy, now, codex_resets=3, codex_credits=paying))
        print(module["compose_segment"](healthy, policy, now, codex_credits={"has": True, "unlimited": True, "balance": None, "on_credits": False}))
        print(module["compose_segment"](spent, policy, now, codex_resets=3, codex_credits=none))
        gemini = {"status": "current", "buckets": [
            {"key": "gemini:gemini-weekly", "short": "wk", "percent": 6.22, "status": "current"}]}
        print(module["compose_segment"](healthy, policy, now, codex_resets=3, codex_credits=paying, gemini=gemini))
        print(module["compose_segment"](spent, policy, now, codex_resets=0, codex_credits=drawing, gemini=gemini, compact=True))
        """
        let lines = try fixture.run(harness)
        try #require(lines.count >= 7)
        let metas = try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [Any])
        let drawing = try #require(metas[0] as? [String: Any])
        #expect(drawing["balance"] as? Double == 58467.7903)
        #expect(drawing["has"] as? Bool == true)
        #expect(drawing["on_credits"] as? Bool == true)
        let paying = try #require(metas[1] as? [String: Any])
        #expect(paying["on_credits"] as? Bool == false)
        // A rollout snapshot has no ordinaryUsageAllowed flag: the balance plus
        // a spent primary window is the only honest reading of "on credits".
        let rollout = try #require(metas[2] as? [String: Any])
        #expect(rollout["balance"] as? Double == 62500)
        #expect(rollout["on_credits"] as? Bool == true)
        let rolloutHealthy = try #require(metas[3] as? [String: Any])
        #expect(rolloutHealthy["on_credits"] as? Bool == false)
        let none = try #require(metas[4] as? [String: Any])
        #expect(none["has"] as? Bool == false)
        #expect(none["on_credits"] as? Bool == false)
        #expect(metas[5] is NSNull)

        // The bar: red window, yellow `on credits` chip with the whole-credit
        // balance, the banked resets after it.
        #expect(lines[1].contains("#[fg=white,bg=red,bold] wk 100%% #[default]"))
        #expect(lines[1].contains("#[fg=black,bg=yellow,bold] on credits 58,467 #[default] #[dim]↻3#[nodim]"))
        // The plan still paying: the balance rides along dim, no chip.
        #expect(lines[2].contains("wk 40%% #[dim]credits 58,467#[nodim] #[dim]↻3#[nodim]"))
        #expect(!lines[2].contains("on credits"))
        #expect(lines[3].contains("#[dim]credits unlimited#[nodim]"))
        // No credits on the account: the bar says nothing about them.
        #expect(!lines[4].contains("credits"))
        #expect(lines[4].contains("↻3"))
        #expect(lines[5].contains("credits 58,467"))
        #expect(lines[5].contains("gemini#[nodim] wk 6%%"))
        #expect(lines[6].contains("on cr 58,467"))
        #expect(lines[6].contains("↻0"))
        #expect(lines[6].contains("gemini#[nodim] wk6%%"))
    }

    @Test func snapshotCarriesTheCodexCreditsAndTheSheetLineReadsThem() throws {
        let json = """
        {"schema": 1, "fetched_at": 1793649855, "account": {"email": "alice@example.com"},
         "buckets": [{"key": "codex:codex:primary", "label": "Codex (week)", "percent": 100.0,
                      "resets_at": 1793799563, "window_seconds": 604800, "is_active": true}],
         "codex": {"source": "rpc", "plan": "pro", "reset_credits": 3,
                   "ordinary_usage_allowed": false,
                   "credits": {"balance": 58467.7903, "has": true, "unlimited": false, "on_credits": true}}}
        """
        let snapshot = try HolyClaudeUsageSnapshotParser.parseSnapshot(Data(json.utf8))
        let codex = try #require(snapshot.codex)
        #expect(codex.plan == "pro")
        #expect(codex.resetCredits == 3)
        let credits = try #require(codex.credits)
        #expect(credits.onCredits)
        #expect(credits.amountText == "58,467")
        #expect(codex.summaryText == "on credits · 58,467 left · 3 resets banked")

        // JSON 1 and 0 are NSNumbers that also bridge to Bool: one banked
        // reset and a 1% window must survive the parser.
        let quiet = try HolyClaudeUsageSnapshotParser.parseSnapshot(Data("""
        {"schema": 1, "fetched_at": 1, "account": {},
         "buckets": [{"key": "session", "label": "Session (5h)", "percent": 1, "window_seconds": 18000, "is_active": true}],
         "codex": {"source": "rollout", "reset_credits": 1,
                   "credits": {"balance": 62500.0, "has": true, "unlimited": false, "on_credits": false}}}
        """.utf8))
        #expect(quiet.codex?.summaryText == "credits 62,500 · 1 reset banked")
        #expect(quiet.bucket("session")?.percent == 1)

        let bare = try HolyClaudeUsageSnapshotParser.parseSnapshot(Data("""
        {"schema": 1, "fetched_at": 1, "account": {}, "buckets": []}
        """.utf8))
        #expect(bare.codex == nil)
    }

    @Test func geminiProbeReadsCreditsAndNamesWhenAntigravityDrawsOnThem() throws {
        let fixture = try CreditsFixture()
        defer { fixture.remove() }
        try fixture.install(policy: policy)
        let harness = """
        import json, os, runpy, stat, sys, time
        module = runpy.run_path(sys.argv[1], run_name="probe_test")
        root = sys.argv[2]
        now = int(time.time())
        policy = {"warn_percent": \(policy.warnPercent), "restrain_percent": \(policy.restrainPercent),
                  "critical_percent": \(policy.criticalPercent),
                  "lead_minutes": \(policy.leadMinutes), "poll_seconds": \(policy.pollSeconds)}

        agy_home = os.path.join(root, "agy-home")
        usage_root = os.path.join(root, "usage-test")
        os.makedirs(agy_home, exist_ok=True)
        os.makedirs(usage_root, exist_ok=True)
        fake_agy = os.path.join(root, "fake-agy")
        with open(fake_agy, "w", encoding="utf-8") as fh:
            fh.write('#!/bin/sh\\ncase "$*" in\\n  */credits*) printf \\x27{"status":"SUCCESS","command":{"name":"credits","data":{"remaining_credits":20000}}}\\n\\x27 ;;\\nesac\\nexit 0\\n')
        os.chmod(fake_agy, stat.S_IRWXU)
        os.environ["HOLY_AGY_BIN"] = fake_agy
        os.environ["HOLY_ANTIGRAVITY_HOME"] = agy_home

        # 1. Plan still paying (84% wk) with useG1Credits enabled -> dim `credits 20,000`
        with open(os.path.join(agy_home, "settings.json"), "w", encoding="utf-8") as fh:
            json.dump({"useG1Credits": True}, fh)
        with open(os.path.join(usage_root, "antigravity-status.json"), "w", encoding="utf-8") as fh:
            json.dump({
                "source": "antigravity-statusline",
                "observed_at": now,
                "status": "current",
                "account_email": "alice@example.com",
                "buckets": [
                    {"key": "gemini:gemini-5h", "label": "Gemini 5h", "short": "5h", "percent": 8.0, "status": "current"},
                    {"key": "gemini:gemini-weekly", "label": "Gemini wk", "short": "wk", "percent": 84.0, "status": "current"},
                ],
            }, fh)
        healthy = module["collect_gemini"](usage_root, now, deadline_seconds=10)
        print(json.dumps(healthy["credits"]))
        print(module["compose_segment"]([], policy, now, gemini=healthy))
        print(module["compose_segment"]([], policy, now, gemini=healthy, compact=True))

        # 2. Weekly window hits 100% with useG1Credits enabled -> yellow `on credits 20,000`
        with open(os.path.join(usage_root, "antigravity-status.json"), "w", encoding="utf-8") as fh:
            json.dump({
                "source": "antigravity-statusline",
                "observed_at": now,
                "status": "current",
                "account_email": "alice@example.com",
                "buckets": [
                    {"key": "gemini:gemini-5h", "label": "Gemini 5h", "short": "5h", "percent": 8.0, "status": "current"},
                    {"key": "gemini:gemini-weekly", "label": "Gemini wk", "short": "wk", "percent": 100.0, "status": "current"},
                ],
            }, fh)
        drawing = module["collect_gemini"](usage_root, now, deadline_seconds=10)
        print(json.dumps(drawing["credits"]))
        print(module["compose_segment"]([], policy, now, gemini=drawing))
        print(module["compose_segment"]([], policy, now, gemini=drawing, compact=True))

        # 3. useG1Credits disabled -> never claims `on_credits`, tags `(off)`
        with open(os.path.join(agy_home, "settings.json"), "w", encoding="utf-8") as fh:
            json.dump({"useG1Credits": False}, fh)
        disabled = module["collect_gemini"](usage_root, now, deadline_seconds=10)
        print(json.dumps(disabled["credits"]))
        print(module["compose_segment"]([], policy, now, gemini=disabled))
        """
        let lines = try fixture.run(harness, extraArgs: [fixture.root.path])
        try #require(lines.count >= 8)

        let healthyMeta = try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        #expect(healthyMeta["balance"] as? Double == 20000)
        #expect(healthyMeta["has"] as? Bool == true)
        #expect(healthyMeta["overage_enabled"] as? Bool == true)
        #expect(healthyMeta["on_credits"] as? Bool == false)
        #expect(lines[1].contains("gemini#[nodim] 5h 8%% · #[fg=black,bg=yellow,bold] wk 84%% #[default] #[dim]credits 20,000#[nodim]"))
        #expect(lines[2].contains("#[dim]cr 20,000#[nodim]"))

        let drawingMeta = try #require(try JSONSerialization.jsonObject(with: Data(lines[3].utf8)) as? [String: Any])
        #expect(drawingMeta["on_credits"] as? Bool == true)
        #expect(lines[4].contains("#[fg=white,bg=red,bold] wk 100%% #[default] #[fg=black,bg=yellow,bold] on credits 20,000 #[default]"))
        #expect(lines[5].contains("#[fg=black,bg=yellow,bold] on cr 20,000 #[default]"))

        let disabledMeta = try #require(try JSONSerialization.jsonObject(with: Data(lines[6].utf8)) as? [String: Any])
        #expect(disabledMeta["overage_enabled"] as? Bool == false)
        #expect(disabledMeta["on_credits"] as? Bool == false)
        #expect(lines[7].contains("#[dim]credits 20,000 (off)#[nodim]"))
    }

    @Test(arguments: [false, true])
    func geminiAccountBoundaryImmediatelyEvictsUsageAndCredits(signedOut: Bool) throws {
        let fixture = try CreditsFixture()
        defer { fixture.remove() }
        try fixture.install(policy: policy)
        let harness = geminiRotationHarness + #"""
        signed_out = sys.argv[3] == "true"
        seed("a@gmail.com")
        payload = {"product": "antigravity", "email": "b@gmail.com",
                   "quota": {"gemini-weekly": {"remaining_fraction": 1}}}
        if signed_out:
            payload = {"product": "antigravity", "agent_state": "signed_out"}
        module["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(payload).encode()))
        assert module["capture_gemini_status"](root, now) == 0
        assert not os.path.exists(os.path.join(root, "antigravity-cli.json"))
        assert not os.path.exists(os.path.join(root, "antigravity-credits.json"))
        # An expired logout observation still blocks a newly written old cache.
        if signed_out:
            put("antigravity-cli.json", cached_usage("a@gmail.com"))
            put("antigravity-credits.json", {"observed_at": now, "remaining_credits": 99000,
                                            "account_email": "a@gmail.com"})
        result = module["collect_gemini"](root, now + (121 if signed_out else 0), 10)
        assert "a@gmail.com" not in json.dumps(result)
        if signed_out:
            assert result["status"] == "signed_out" and not result["buckets"]
            assert "credits" not in result and calls == []
        else:
            assert result["account_email"] == "b@gmail.com"
            assert result["buckets"][0]["percent"] == 0
            assert result["credits"]["balance"] == 200
        print(json.dumps(result))
        """#
        let lines = try fixture.run(harness, extraArgs: [fixture.root.path, String(signedOut)])
        let result = try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        #expect(result["status"] as? String == (signedOut ? "signed_out" : "current"))
    }

    @Test func geminiHeadlessFallbackRejectsAnotherAccountsFreshCacheAndStampsIdentity() throws {
        let fixture = try CreditsFixture()
        defer { fixture.remove() }
        try fixture.install(policy: policy)
        let harness = geminiRotationHarness + #"""
        for old_email in ("a@gmail.com", None):
            seed(old_email)
            status = cached_usage("b@gmail.com")
            status.update(source="antigravity-statusline", observed_at=now - 121)
            put("antigravity-status.json", status)
            result = module["collect_gemini"](root, now, 10)
            assert result["account_email"] == "b@gmail.com"
            assert result["buckets"][0]["percent"] == 0
            assert result["credits"]["balance"] == 200
            for name in ("antigravity-cli.json", "antigravity-credits.json"):
                assert json.load(open(os.path.join(root, name)))["account_email"] == "b@gmail.com"
        assert calls.count("/usage") == 2 and calls.count("/credits") == 2
        print("account-bound fallback passed")
        """#
        #expect(try fixture.run(harness, extraArgs: [fixture.root.path]).first == "account-bound fallback passed")
    }

    @Test func geminiLogoutRequiresForcedFreshProofAndNeverCarriesOldEmail() throws {
        let fixture = try CreditsFixture()
        defer { fixture.remove() }
        try fixture.install(policy: policy)
        let harness = geminiRotationHarness + #"""
        seed("a@gmail.com")
        put("antigravity-status.json", {"source": "antigravity-statusline", "status": "signed_out",
            "observed_at": now, "account_email": "a@gmail.com", "buckets": []})
        original_run = module["subprocess"].run
        module["subprocess"].run = lambda *a, **k: types.SimpleNamespace(returncode=1, stdout="", stderr="offline")
        failed = module["collect_gemini"](root, now, 10, force=True)
        assert failed["status"] == "signed_out" and "account_email" not in failed
        module["subprocess"].run = original_run
        result = module["collect_gemini"](root, now, 10, force=True)
        assert result["status"] == "current" and "account_email" not in result
        assert result["buckets"][0]["percent"] == 0 and result["credits"]["balance"] == 200
        assert calls == ["models", "/usage", "/credits"]
        print("fresh sign-in proof passed")
        """#
        #expect(try fixture.run(harness, extraArgs: [fixture.root.path]).first == "fresh sign-in proof passed")
    }

    @Test func geminiAccountSwitchSpawnsNonBlockingBackgroundReloadExcludingCallerPane() throws {
        let fixture = try CreditsFixture()
        defer { fixture.remove() }
        try fixture.install(policy: policy)
        let harness = geminiRotationHarness + #"""
        spawned = []
        module["subprocess"].Popen = lambda cmd, **kw: spawned.append((cmd, kw.get("start_new_session")))
        os.environ["HOLY_AGY_ROTATE_BIN"] = sys.executable
        os.environ["TMUX_PANE"] = "%46"

        # Same account redraw: never spawns reload.
        seed("a@gmail.com")
        same_payload = {"product": "antigravity", "email": "a@gmail.com",
                        "quota": {"gemini-weekly": {"remaining_fraction": 0.5}}}
        module["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(same_payload).encode()))
        assert module["capture_gemini_status"](root, now) == 0
        assert spawned == []

        # Sign-out redraw: clears caches, never spawns reload while signed out.
        out_payload = {"product": "antigravity", "agent_state": "signed_out"}
        module["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(out_payload).encode()))
        assert module["capture_gemini_status"](root, now) == 0
        assert spawned == []

        # Genuine Account A -> signed_out (/logout) -> Account B switch: spawns detached reload excluding %46.
        seed("a@gmail.com")
        module["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(same_payload).encode()))
        assert module["capture_gemini_status"](root, now) == 0
        module["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(out_payload).encode()))
        assert module["capture_gemini_status"](root, now) == 0
        assert spawned == []
        switch_payload = {"product": "antigravity", "email": "b@gmail.com",
                          "quota": {"gemini-weekly": {"remaining_fraction": 1.0}}}
        module["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(switch_payload).encode()))
        assert module["capture_gemini_status"](root, now) == 0
        assert spawned == [([sys.executable, "reload", "--exclude-pane", "%46"], True)]

        # A stale background pane gets a targeted retry without overwriting Account B or repeating the fleet reload.
        os.environ["TMUX_PANE"] = "%47"
        module["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(same_payload).encode()))
        assert module["capture_gemini_status"](root, now + 5) == 0
        assert json.load(open(os.path.join(root, "antigravity-status.json")))["account_email"] == "b@gmail.com"
        assert spawned == [
            ([sys.executable, "reload", "--exclude-pane", "%46"], True),
            ([sys.executable, "reload", "--no-notify", "--only-pane", "%47"], True),
        ]
        module["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(same_payload).encode()))
        assert module["capture_gemini_status"](root, now + 6) == 0
        assert len(spawned) == 2
        os.environ["TMUX_PANE"] = "%46"
        module["sys"].stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(switch_payload).encode()))
        assert module["capture_gemini_status"](root, now + 10) == 0
        assert len(spawned) == 2
        print("auto-reload spawn proof passed")
        """#
        #expect(try fixture.run(harness, extraArgs: [fixture.root.path]).first == "auto-reload spawn proof passed")
    }

    private var geminiRotationHarness: String {
        #"""
        import io, json, os, runpy, sys, types
        module = runpy.run_path(sys.argv[1], run_name="probe_test")
        root = os.path.join(sys.argv[2], "rotation")
        os.makedirs(root)
        now = 1800000000
        calls = []
        os.environ["HOLY_ANTIGRAVITY_HOME"] = root
        os.environ["HOLY_AGY_BIN"] = sys.executable
        def put(name, value):
            with open(os.path.join(root, name), "w") as handle:
                json.dump(value, handle)
        def cached_usage(email):
            result = {"source": "antigravity-cli", "status": "current", "observed_at": now,
                      "buckets": [{"key": "gemini:gemini-weekly", "short": "wk", "percent": 100,
                                   "status": "current"}]}
            if email:
                result["account_email"] = email
            return result
        def seed(email):
            put("antigravity-cli.json", cached_usage(email))
            put("antigravity-credits.json", {"observed_at": now, "remaining_credits": 99000,
                                            "account_email": email})
            put("antigravity-status.json", dict(cached_usage(email), source="antigravity-statusline"))
        def run(argv, **kwargs):
            command = argv[-1]
            calls.append(command)
            if command == "models":
                payload = {}
            elif command == "/usage":
                payload = {"status": "SUCCESS", "command": {"name": "usage", "data": {"groups": [
                    {"buckets": [{"id": "gemini-weekly", "remaining_fraction": 1}]}]}}}
            elif command == "/credits":
                payload = {"status": "SUCCESS", "command": {"name": "credits", "data": {"remaining_credits": 200}}}
            else:
                raise AssertionError("unexpected subprocess")
            return types.SimpleNamespace(returncode=0, stdout=json.dumps(payload), stderr="")
        module["subprocess"].run = run

        """#
    }

    @Test func snapshotAndGeminiPresentationCarryCreditsOnlyWhenFresh() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = try HolyClaudeUsageSnapshotParser.parseSnapshot(Data("""
        {"schema": 1, "fetched_at": 1800000000, "account": {}, "buckets": [],
         "gemini": {"source": "antigravity-statusline", "observed_at": 1800000000, "status": "current",
                    "account_email": "alice@example.com",
                    "buckets": [{"key": "gemini:gemini-weekly", "label": "Gemini wk", "percent": 100.0,
                                 "resets_at": 1800060000, "window_seconds": 604800, "is_active": true, "status": "current"}],
                    "credits": {"balance": 20000, "has": true, "unlimited": false, "overage_enabled": true, "on_credits": true}}}
        """.utf8))
        let gemini = try #require(snapshot.gemini)
        #expect(gemini.credits?.amountText == "20,000")
        #expect(gemini.credits?.onCredits == true)
        #expect(gemini.creditsSummaryText == "on credits · 20,000 left")

        let freshView = HolyGeminiUsagePresentation(status: gemini, now: now)
        #expect(freshView.accountLabel == "Antigravity account: alice@example.com")
        #expect(freshView.creditsSummaryText == "on credits · 20,000 left")

        let staleView = HolyGeminiUsagePresentation(status: gemini, now: now.addingTimeInterval(121))
        #expect(staleView.credits == nil)
        #expect(staleView.creditsSummaryText == nil)
    }

    private struct CreditsFixture {
        let root: URL
        let paths: HolyClaudeUsageBridgePaths

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("holy-codex-credits-\(UUID().uuidString)", isDirectory: true)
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

        func install(policy: HolyClaudeUsagePolicy) throws {
            _ = try HolyClaudeUsageBridge.install(paths: paths, policy: policy)
        }

        /// Runs a Python harness against the generated probe and returns its
        /// stdout lines.
        func run(_ harness: String, extraArgs: [String] = []) throws -> [String] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-c", harness, paths.probeURL.path] + extraArgs
            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr
            try process.run()
            let output = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let error = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            process.waitUntilExit()
            #expect(process.terminationStatus == 0, "\(error)")
            return output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        }
    }
}
