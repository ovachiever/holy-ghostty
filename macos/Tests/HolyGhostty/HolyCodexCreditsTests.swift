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
        """
        let lines = try fixture.run(harness)
        try #require(lines.count >= 5)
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
    }

    @Test func snapshotCarriesTheCodexCreditsAndTheSheetLineReadsThem() throws {
        let json = """
        {"schema": 1, "fetched_at": 1793649855, "account": {"email": "erik@example.com"},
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
        func run(_ harness: String) throws -> [String] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-c", harness, paths.probeURL.path]
            let stdout = Pipe()
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            try process.run()
            let output = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
            return output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        }
    }
}
