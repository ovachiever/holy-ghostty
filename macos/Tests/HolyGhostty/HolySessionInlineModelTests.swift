import Foundation
import Testing
@testable import Ghostty

struct HolySessionInlineModelTests {
    @Test func realClaudeNativeModelPublication() throws {
        let fixture = try HolyHostStateTestFixture(runtime: "claude")
        defer { fixture.stop() }
        try fixture.create()
        try fixture.nativeHelper(fixture.helper, arguments: ["claude", "idle", "session-start", "--native"],
            json: #"{"session_id":"model-fixture","hook_event_name":"SessionStart","model":{"id":"claude-fable-5-1"},"effort":{"level":"medium"}}"#)
        #expect(try fixture.option("@holy_model_label") == "claude-fable-5-1 · medium")
    }

    @Test func canonicalShorthandFormatsIDsDisplayNamesAndEmbeddedEffort() {
        let cases: [(String, String?, String)] = [
            ("claude-fable-5-1", "medium", "Fable 5.1 · medium"),
            ("Claude Fable 5.1", "medium", "Fable 5.1 · medium"),
            ("claude-fable-1-2", "medium", "Fable 1.2 · medium"),
            ("claude-fable-5-2", "xhigh", "Fable 5.2 · xhigh"),
            ("claude-fable-5", "xhigh", "Fable 5 · xhigh"),
            ("claude-opus-5-5", "medium", "Opus 5.5 · medium"),
            ("claude-opus-4-8", nil, "Opus 4.8"),
            ("claude-sonnet-4-6-20260217", nil, "Sonnet 4.6"),
            ("claude-haiku-4-5", nil, "Haiku 4.5"),
            ("gpt-6-astra", "max", "GPT-6 Astra · max"),
            ("GPT-6-Astra", "xhigh", "GPT-6 Astra · xhigh"),
            ("gpt-5.4-mini", "high", "GPT-5.4 Mini · high"),
            ("o3", nil, "o3"), ("o4-mini", nil, "o4 Mini"), ("codex-mini", nil, "Codex Mini"),
            ("gemini-4-carbon-high", nil, "Gemini 4 Carbon · high"),
            ("Gemini 4 Carbon (High)", nil, "Gemini 4 Carbon · high"),
            ("Gemini 4 Carbon (Medium)", nil, "Gemini 4 Carbon · medium"),
            ("gemini-4-carbon-high", "max", "Gemini 4 Carbon · max"),
            ("Gemini 4 Carbon · high", "high", "Gemini 4 Carbon · high"),
        ]
        for (model, effort, expected) in cases {
            #expect(HolyModelShorthand.label(model, qualifier: effort) == expected)
        }
        for unknown in ["<synthetic>", "", "  ", "Model unavailable", "Model unknown", "bad\nmodel"] {
            #expect(HolyModelShorthand.label(unknown) == nil)
        }
    }

    @Test func maxCodexAndRightAlignedAntigravityChromeAreRecognized() {
        #expect(HolySessionModelSelectionParser.selection(from: "GPT-6-Astra max · ~/project", expectedRuntime: .codex)?.shorthand == "GPT-6 Astra · max")
        #expect(HolySessionModelSelectionParser.selection(from: "~/project       auto · Gemini 4 Carbon · high\n\n", expectedRuntime: .antigravity)?.shorthand == "Gemini 4 Carbon · high")
        for spoof in ["I use auto · Gemini 4 Carbon · high", "auto · Gemini 4 Carbon · high", "  auto · Gemini 4 Carbon · high\noutput\nshell prompt", "  auto · Gemini 4 Carbon · high\n  text\n  more text"] {
            #expect(HolySessionModelSelectionParser.selection(from: spoof, expectedRuntime: .antigravity) == nil)
        }
        #expect(HolySessionModelSelectionParser.selection(from: "  auto · Gemini 4 Carbon · high", expectedRuntime: .claude) == nil)
    }

    @MainActor
    @Test func claudeStatuslineModelAndEffortReplaceSeedImmediately() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let session = try session(.claude, fixture: fixture)
        session.applyArchivedModelSeed(seed(.claude, "claude-fable-1-2"))
        #expect(session.modelSelection?.source == .archivedSeed)
        _ = session.applyNativeHarnessMetadata(try metadata("claude", model: "claude-fable-5-1", effort: "medium", stamp: 3_000))
        #expect(HolySessionPresentation.modelLabel(for: session) == "Fable 5.1 · medium")
        _ = session.applyNativeHarnessMetadata(try metadata("claude", model: "Claude Opus 5.5", effort: "high", stamp: 4_000))
        #expect(HolySessionPresentation.modelLabel(for: session) == "Opus 5.5 · high")
        session.applyArchivedModelSeed(seed(.claude, "claude-fable-1-2"))
        #expect(session.modelSelection?.source == .nativeHook)
        _ = session.applyNativeHarnessMetadata(nil)
        session.applyArchivedModelSeed(seed(.claude, "claude-fable-1-2"))
        #expect(HolySessionPresentation.inlineModelLabel(for: session) == nil)
    }

    @MainActor
    @Test func codexIdleFooterOverridesHookAndOnlyNewerNativeEvidenceReplacesIt() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let session = try session(.codex, fixture: fixture)
        _ = session.applyNativeHarnessMetadata(try metadata("codex", model: "gpt-6-astra", effort: "xhigh", stamp: 3_000))
        #expect(session.refreshLiveModelSelection(from: "GPT-6-Astra max · ~/project", isVisible: true, at: Date(timeIntervalSince1970: 4)))
        #expect(session.modelSelection?.source == .codexFooter)
        #expect(HolySessionPresentation.modelLabel(for: session) == "GPT-6 Astra · max")
        _ = session.refreshLiveModelSelection(from: "", isVisible: true)
        _ = session.refreshLiveModelSelection(from: "gpt-6-astra low", isVisible: false)
        _ = session.applyNativeHarnessMetadata(try metadata("codex", model: "gpt-6-astra", effort: "xhigh", stamp: 3_500))
        #expect(session.modelSelection?.shorthand == "GPT-6 Astra · max")
        _ = session.applyNativeHarnessMetadata(try metadata("codex", model: "gpt-5.4-mini", effort: "high", stamp: 5_000))
        #expect(session.modelSelection?.shorthand == "GPT-5.4 Mini · high")
        // A cached pre-prompt footer does not become a newer observation.
        _ = session.refreshLiveModelSelection(from: "GPT-6-Astra max · ~/project", isVisible: true)
        #expect(session.modelSelection?.shorthand == "GPT-5.4 Mini · high")
        _ = session.refreshLiveModelSelection(from: "gpt-6-astra xhigh · ~/project", isVisible: true)
        #expect(session.modelSelection?.shorthand == "GPT-6 Astra · xhigh")
        _ = session.applyNativeHarnessMetadata(try metadata("codex", model: "", stamp: 6_000, ended: true))
        #expect(!session.refreshLiveModelSelection(from: "gpt-6-astra max · ~/project", isVisible: true))
        #expect(session.modelSelection == nil)
    }

    @MainActor
    @Test func workingTurnAndHiddenPaneCannotPromoteFooterOutput() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let id = "67cd735b-91cb-4931-ad5b-f58e28774933"
        for (runtime, source, footer) in [(HolySessionRuntime.codex, "codex", "gpt-6-astra max"), (.antigravity, "gemini", "  auto · Gemini 4 Carbon · high")] {
            let session = try session(runtime, fixture: fixture)
            _ = session.applyAgentStateEnvelope(try .init(source: source, lifecycle: .working,
                occurredAtMilliseconds: 3_000, eventToken: "working", sessionID: id))
            #expect(!session.refreshLiveModelSelection(from: footer, isVisible: true))
            #expect(session.modelSelection == nil)
            _ = session.applyAgentStateEnvelope(try .init(source: source, lifecycle: .idle,
                occurredAtMilliseconds: 4_000, eventToken: "idle", sessionID: id))
            #expect(!session.refreshLiveModelSelection(from: footer, isVisible: false))
            #expect(session.refreshLiveModelSelection(from: footer, isVisible: true))
        }
    }

    @MainActor
    @Test func antigravityDiscoveryThenLiveModelChangeSurvivesTabAndViewerReplacement() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let session = try session(.antigravity, fixture: fixture)
        let spec = session.record.launchSpec
        let pane = HolyTmuxSessionMetadataSnapshot(modelLabel: "gemini-4-carbon-high", modelSource: "gemini")
        _ = session.applyDiscoveredLaunchMetadata(from: spec, synchronizedMetadata: pane, refreshGitSnapshot: false)
        #expect(session.modelSelection?.source == .tmuxGeminiLabel)
        #expect(HolySessionPresentation.modelLabel(for: session) == "Gemini 4 Carbon · high")
        #expect(session.refreshLiveModelSelection(from: "~/project       auto · Gemini 4 Carbon · max", isVisible: true, at: Date(timeIntervalSince1970: 4)))
        _ = session.applyDiscoveredLaunchMetadata(from: spec, synchronizedMetadata: pane, refreshGitSnapshot: false)
        _ = session.refreshLiveModelSelection(from: "  auto · Gemini 4 Carbon · high", isVisible: false)
        #expect(session.modelSelection?.shorthand == "Gemini 4 Carbon · max")
        let replacement = try self.session(.antigravity, fixture: fixture)
        replacement.inheritPresentationSnapshot(from: session)
        _ = replacement.applyDiscoveredLaunchMetadata(from: spec, synchronizedMetadata: pane, refreshGitSnapshot: false)
        #expect(replacement.modelSelection?.shorthand == "Gemini 4 Carbon · max")
        _ = replacement.applyNativeHarnessMetadata(try metadata("gemini", model: "gemini-4-carbon-high", stamp: 3_500))
        #expect(replacement.modelSelection?.shorthand == "Gemini 4 Carbon · max")
        _ = replacement.applyNativeHarnessMetadata(try metadata("gemini", model: "gemini-4-carbon-medium", stamp: 5_000))
        #expect(replacement.modelSelection?.shorthand == "Gemini 4 Carbon · medium")
    }

    @MainActor
    @Test func unknownShellAndSyntheticResolveNilInlineModelLabel() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        for runtime in [HolySessionRuntime.shell, .claude, .codex, .antigravity, .opencode, .droid, .cursor, .amp] {
            let session = try session(runtime, fixture: fixture)
            #expect(HolySessionPresentation.inlineModelLabel(for: session) == nil)
            session.applyArchivedModelSeed(seed(runtime, "<synthetic>"))
            #expect(HolySessionPresentation.inlineModelLabel(for: session) == nil)
        }
        #expect(HolyWarPlanActor(dispatch: nil, intent: "operator") == .owner)
        #expect(HolyWarPlanActor(dispatch: nil, intent: "systems_math") == .builder)
    }

    @Test func everyLiveSourceSupersedesArchiveSeedPermanently() {
        var evidence = HolySessionModelEvidence()
        evidence.receiveSeed(seed(.antigravity, "gemini-4-carbon-low"))
        evidence.receivePaneLabel("gemini-4-carbon-high", source: "claude", runtime: .antigravity)
        #expect(evidence.selection?.source == .archivedSeed)
        evidence.receivePaneLabel("gemini-4-carbon-high", source: "gemini", runtime: .antigravity)
        evidence.receiveSeed(seed(.antigravity, "gemini-4-carbon-low"))
        #expect(evidence.selection?.shorthand == "Gemini 4 Carbon · high")
        evidence = .init()
        evidence.receiveSeed(seed(.codex, "gpt-6-astra"))
        evidence.receiveFooter(.init(runtime: .codex, modelName: "gpt-6-astra", provider: nil, qualifier: "max", source: .codexFooter), at: .now)
        evidence.receiveSeed(seed(.codex, "o3"))
        #expect(evidence.selection?.shorthand == "GPT-6 Astra · max")
        evidence.receiveNative(nil, metadata: nil)
        evidence.receiveSeed(seed(.codex, "o3"))
        #expect(evidence.selection == nil)
    }

    @Test func boundedReadersUseLastNativeModelAndIgnoreSyntheticOrForeignRows() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        struct ArchiveCase {
            let runtime: HolySessionRuntime
            let path: String
            let contents: String
            let expected: String
        }
        let cases: [ArchiveCase] = [
            .init(runtime: .claude, path: ".claude/projects/project/seed.jsonl", contents: """
            {"type":"assistant","sessionId":"seed","message":{"model":"claude-fable-5-1","effort":"medium"}}
            {"type":"assistant","sessionId":"other","message":{"model":"claude-opus-4-8"}}
            {"type":"assistant","sessionId":"seed","message":{"model":"<synthetic>"}}
            """, expected: "Fable 5.1 · medium"),
            .init(runtime: .codex, path: ".codex/sessions/2026/11/28/rollout-seed.jsonl", contents: """
            {"type":"session_meta","payload":{"id":"seed"}}
            {"type":"turn_context","payload":{"model":"o3","effort":"low"}}
            {"type":"turn_context","payload":{"model":"gpt-6-astra","effort":"max"}}
            """, expected: "GPT-6 Astra · max"),
            .init(runtime: .antigravity, path: ".gemini/antigravity-cli/brain/seed/.system_generated/logs/transcript.jsonl", contents: """
            {"type":"PLANNER_RESPONSE","model":"gemini-4-carbon-high"}
            {"type":"GENERIC","model":"untrusted-text"}
            """, expected: "Gemini 4 Carbon · high"),
        ]
        for entry in cases {
            try write(entry.contents, to: root.appendingPathComponent(entry.path))
            #expect(HolyArchivedModelSeed.read(runtime: entry.runtime, conversationID: "seed", home: root)?.shorthand == entry.expected)
            #expect(HolyArchivedModelSeed.read(runtime: entry.runtime, conversationID: "../seed", home: root) == nil)
            #expect(HolyArchivedModelSeed.read(runtime: entry.runtime, conversationID: "missing", home: root) == nil)
        }
        let codex = root.appendingPathComponent(cases[1].path)
        try write(cases[1].contents.replacingOccurrences(of: "\"id\":\"seed\"", with: "\"id\":\"foreign\""), to: codex)
        #expect(HolyArchivedModelSeed.read(runtime: .codex, conversationID: "seed", home: root) == nil)
        // A bounded tail may start in the middle of UTF-8 or a JSON row.
        let codexLines = cases[1].contents.components(separatedBy: .newlines)
        let large = codexLines[0] + "\n" + String(repeating: "é", count: HolyArchivedModelSeed.maximumReadBytes) + "\n" + (try #require(codexLines.last))
        try write(large, to: codex)
        #expect(HolyArchivedModelSeed.read(runtime: .codex, conversationID: "seed", home: root)?.shorthand == "GPT-6 Astra · max")
    }

    @MainActor
    @Test func restoredUnvisitedConversationSeedsOnceAndLiveEvidenceWins() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let path = fixture.directory.appendingPathComponent(".claude/projects/project/seed.jsonl")
        try write(#"{"type":"assistant","sessionId":"seed","message":{"model":"claude-fable-5-1"}}"#, to: path)
        let session = try session(.claude, fixture: fixture, identity: "seed")
        session.requestArchivedModelSeedIfNeeded()
        #expect(await holyHostsWait { session.modelSelection?.source == .archivedSeed })
        try write(#"{"type":"assistant","sessionId":"seed","message":{"model":"claude-opus-5-5"}}"#, to: path)
        session.requestArchivedModelSeedIfNeeded()
        #expect(session.modelSelection?.shorthand == "Fable 5.1")
        _ = session.applyNativeHarnessMetadata(try metadata("claude", model: "claude-fable-1-2", effort: "medium", stamp: 3_000))
        #expect(session.modelSelection?.shorthand == "Fable 1.2 · medium")
        session.requestArchivedModelSeedIfNeeded()
        #expect(session.modelSelection?.source == .nativeHook)
    }

    private func seed(_ runtime: HolySessionRuntime, _ model: String) -> HolySessionModelSelection {
        .init(runtime: runtime, modelName: model, provider: nil, qualifier: nil, source: .archivedSeed)
    }

    @MainActor
    private func session(_ runtime: HolySessionRuntime, fixture: HolyHostsStoreFixture, identity: String? = nil) throws -> HolySession {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Inline model fixture")
        spec.runtime = runtime
        var environment = fixture.viewers.environment
        environment.modelSeedHomeDirectory = fixture.directory
        return HolySession(record: .init(launchSpec: spec, harnessSessionID: identity),
                           app: try #require(fixture.host.ghostty.app), environment: environment)
    }

    private func write(_ text: String, to path: URL) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: path, atomically: true, encoding: .utf8)
    }

    private func metadata(_ source: String, model: String, effort: String? = nil, stamp: Int64, ended: Bool = false) throws -> HolyHarnessMetadata {
        let id = "67cd735b-91cb-4931-ad5b-f58e28774933"
        let owner = "v1|\(source)|100|1|200|300|0123456789abcdef01234567|\(id)"
        var wire: [String: Any] = ["version": 1, "source": source, "conversation": id, "owner": owner,
                                   "observed_ms": stamp, "model_observed_ms": stamp, "model": model]
        if let effort { wire["effort"] = effort }
        if ended {
            wire["ended"] = true
            wire.removeValue(forKey: "model")
            wire.removeValue(forKey: "model_observed_ms")
            wire.removeValue(forKey: "effort")
        }
        let fields = ["pid": "100", "start_time": "1", "pane_pid": "200", "pane_dead": "0", "socket_id": "fixture",
                      "server_epoch": String(repeating: "a", count: 64), "session_id": "$1", "session_created": "1",
                      "pane_id": "%1", "window_id": "@1", "socket_path": "/fixture/socket", "socket_owner": "501",
                      "session_attached": "1", "session_windows": "1", "session_name": "fixture", "@holy_hook_owner_v1": owner,
                      "@holy_harness_metadata_v1": try JSONSerialization.data(withJSONObject: wire).base64EncodedString()]
        return try #require(HolyHarnessMetadata(pane: HolyHostLinkPane(JSONSerialization.data(withJSONObject: fields))))
    }
}
