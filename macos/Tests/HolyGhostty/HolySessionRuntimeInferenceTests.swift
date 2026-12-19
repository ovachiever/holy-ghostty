import Foundation
import Testing
@testable import Ghostty

@MainActor
struct HolySessionRuntimeInferenceTests {
    @Test func newHarnessCommandsWinOverModelNamesButProseDoesNotIdentifyRuntime() {
        for (command, runtime) in [("droid --model claude", HolySessionRuntime.droid),
                                   ("cursor-agent --model codex", .cursor),
                                   ("amp --model anthropic/claude", .amp),
                                   ("/Users/fixture/.local/share/cursor-agent/versions/build/agent", .cursor)] {
            #expect(Self.inferredRuntime(command: command) == runtime)
        }
        for command in ["agent", "/usr/bin/agent", "echo droid", "cat amp", "printf cursor-agent"] {
            #expect(Self.inferredRuntime(command: command) == nil)
        }
        #expect(Self.inferredRuntime(preview: "Use droid, cursor-agent or amp for this task") == nil)
    }

    @Test func shoggothUsesExecutableAndStructuralBannerEvidenceOnly() {
        for command in ["holy-shoggoth --frame salon", "/app/holy-shoggoth.py --session abc", "python3 /repo/scripts/holy-shoggoth.py"] {
            #expect(Self.inferredRuntime(command: command) == .shoggoth)
        }
        #expect(Self.inferredRuntime(preview: "=== Holy Shoggoth | salon ===") == .shoggoth)
        #expect(Self.inferredRuntime(preview: "We discussed holy-shoggoth.py and Claude") == nil)
    }

    @Test(arguments: ["gemini", "claude", "codex", "shoggoth", "opencode"])
    func firstNativeEnvelopePromotesShellBeforeProcessDiscovery(source: String) throws {
        let runtime: HolySessionRuntime = source == "gemini" ? .antigravity : try #require(HolySessionRuntime(rawValue: source))
        let id = "67cd735b-91cb-4931-ad5b-f58e28774933"
        let session = try makeSession()
        let envelope = try HolyAgentStateEnvelope(source: source, lifecycle: .idle,
            occurredAtMilliseconds: 3000, eventToken: "first-hook", sessionID: id, reasonCode: "session-start")
        #expect(session.applyAgentStateEnvelope(envelope))
        #expect(session.runtime == runtime)
        #expect(session.displayRuntime == runtime)
        #expect(session.inferredRuntime == nil)
        #expect(session.record.harnessSessionID == id)
        #expect(session.record.launchSpec.providerSessionID == id)
        #expect(session.record.updatedAt > Date(timeIntervalSince1970: 1))
        #expect(!session.applyAgentStateEnvelope(envelope))
        try assertPersistedIdentity(session, runtime: runtime, id: id)
    }

    @Test(arguments: ["gemini", "claude", "codex", "shoggoth"])
    func nativeMetadataPromotesShellBeforeProcessDiscovery(source: String) throws {
        let runtime: HolySessionRuntime = source == "gemini" ? .antigravity : try #require(HolySessionRuntime(rawValue: source))
        let session = try makeSession()
        let metadata = try nativeMetadata(source: source)
        #expect(session.applyNativeHarnessMetadata(metadata))
        #expect(session.runtime == runtime)
        #expect(session.displayRuntime == runtime)
        #expect(session.inferredRuntime == nil)
        #expect(session.record.harnessSessionID == metadata.conversationID)
        #expect(session.record.launchSpec.providerSessionID == metadata.conversationID)
        #expect(session.record.launchSpec.recoveryIdentity?.runtime == runtime)
        #expect(session.record.launchSpec.recoveryIdentity?.conversationID == metadata.conversationID)
        #expect(session.modelSelection?.runtime == runtime)
        #expect(session.modelSelection?.modelName == "native-model")
        #expect(session.record.updatedAt > Date(timeIntervalSince1970: 1))
        #expect(!session.applyNativeHarnessMetadata(metadata))
        try assertPersistedIdentity(session, runtime: runtime, id: metadata.conversationID)
    }

    @Test func nativeIdentityRefusesCrossHarnessAndMalformedGeminiIDs() throws {
        let metadata = try nativeMetadata(source: "gemini")
        let envelope = try #require(metadata.identityEnvelope)
        let claude = try makeSession(runtime: .claude)
        #expect(!claude.captureHarnessSessionIdentity(from: envelope))
        #expect(!claude.applyNativeHarnessMetadata(metadata))
        _ = claude.applyAgentStateEnvelope(envelope)
        #expect(claude.runtime == .claude)
        #expect(claude.record.effectiveHarnessSessionID == nil)
        #expect(claude.nativeHarnessMetadata == nil)

        let shell = try makeSession()
        let malformed = try nativeMetadata(source: "gemini", id: "not-a-native-uuid")
        let malformedEnvelope = try #require(malformed.identityEnvelope)
        #expect(!shell.captureHarnessSessionIdentity(from: malformedEnvelope))
        #expect(!shell.applyNativeHarnessMetadata(malformed))
        _ = shell.applyAgentStateEnvelope(malformedEnvelope)
        #expect(shell.runtime == .shell)
        #expect(shell.displayRuntime == .shell)
        #expect(shell.record.effectiveHarnessSessionID == nil)
        #expect(shell.nativeHarnessMetadata == nil)
    }

    @Test func lateIdentityCapturePromotesShellAndRepairsBothSavedMirrors() throws {
        let session = try makeSession()
        let identity = try #require(nativeMetadata(source: "gemini").identityEnvelope)
        #expect(session.captureHarnessSessionIdentity(from: identity))
        #expect(session.runtime == .antigravity)
        #expect(session.displayRuntime == .antigravity)
        #expect(session.record.harnessSessionID == identity.sessionID)
        #expect(session.record.launchSpec.providerSessionID == identity.sessionID)
        var partial = session.record
        partial.launchSpec.providerSessionID = nil
        let repaired = partial.captureHarnessSessionIdentity(from: identity)
        #expect(repaired)
        #expect(partial.launchSpec.providerSessionID == identity.sessionID)
    }

    @Test(arguments: ["harness", "provider", "recovery", "attempt"])
    func shellPromotionCannotOverwriteConflictingSavedIdentity(field: String) throws {
        let native = try nativeMetadata(source: "gemini")
        let identity = try #require(native.identityEnvelope)
        let previous = try nativeMetadata(source: "claude")
        let session = try makeSession { record in
            var priorSpec = record.launchSpec
            priorSpec.runtime = .claude
            switch field {
            case "harness": record.harnessSessionID = "previous-conversation"
            case "provider": record.launchSpec.providerSessionID = "previous-conversation"
            case "recovery": record.launchSpec.recoveryIdentity = .init(metadata: previous, spec: priorSpec)
            default:
                record.launchSpec.restoreAttempt = .init(route: .savedIdentity, spec: priorSpec,
                    providerSessionID: previous.conversationID, originalLaunchDirectory: nil)
            }
        }
        let saved = session.record
        #expect(!session.applyNativeHarnessMetadata(native))
        #expect(!session.captureHarnessSessionIdentity(from: identity))
        _ = session.applyAgentStateEnvelope(identity)
        #expect(session.runtime == .shell)
        #expect(session.record.launchSpec == saved.launchSpec)
        #expect(session.record.harnessSessionID == saved.harnessSessionID)
        #expect(session.nativeHarnessMetadata == nil)
    }

    @Test func recreatedShellStillAcceptsItsFirstNativeHook() throws {
        let session = try makeSession { record in
            record.launchSpec.restoreAttempt = .init(route: .shellRecreation, spec: record.launchSpec,
                providerSessionID: nil, originalLaunchDirectory: nil)
        }
        let native = try nativeMetadata(source: "gemini")
        #expect(session.applyNativeHarnessMetadata(native))
        #expect(session.runtime == .antigravity)
        #expect(session.record.effectiveHarnessSessionID == native.conversationID)
    }

    @Test func syntheticCodexFinishCannotPromoteShellOrReplaceIdentity() throws {
        let session = try makeSession()
        let envelope = try HolyAgentStateEnvelope(source: "codex", lifecycle: .finished,
            occurredAtMilliseconds: 3000, eventToken: "turn-notification",
            sessionID: "thread:turn", reasonCode: "turn-finished")
        _ = session.applyAgentStateEnvelope(envelope)
        #expect(session.runtime == .shell)
        #expect(session.record.harnessSessionID == nil)
        #expect(session.record.launchSpec.providerSessionID == nil)
    }

    private func makeSession(
        runtime: HolySessionRuntime = .shell,
        configure: (inout HolySessionRecord) -> Void = { _ in }
    ) throws -> HolySession {
        let host = try HolyHostsTestHost.shared.get()
        let viewers = HolyHostsViewerScript()
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "First hook fixture")
        spec.runtime = runtime
        var record = HolySessionRecord(launchSpec: spec, updatedAt: Date(timeIntervalSince1970: 1))
        configure(&record)
        return HolySession(record: record,
            app: try #require(host.ghostty.app), environment: viewers.environment)
    }

    private func assertPersistedIdentity(_ session: HolySession, runtime: HolySessionRuntime, id: String) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("holy-first-hook-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try HolyDatabase.open(at: directory.appendingPathComponent("workspace.db"))
        defer { database.close() }
        try HolyDatabaseMigrator.migrate(database)
        try HolyWorkspaceDatabasePersistence.save(
            .init(sessions: [session.record], selectedSessionID: session.id),
            activeSessions: [session], attentionBySessionID: [:], pendingEvents: [], in: database)
        #expect(try database.scalarText("SELECT harness_session_id FROM sessions;") == id)
        let loaded = try #require(try HolyWorkspaceDatabasePersistence.load(from: database)?.sessions.first)
        #expect(loaded.launchSpec.runtime == runtime)
        #expect(loaded.harnessSessionID == id)
        #expect(loaded.launchSpec.providerSessionID == id)
    }

    private func nativeMetadata(
        source: String,
        id: String = "67cd735b-91cb-4931-ad5b-f58e28774933"
    ) throws -> HolyHarnessMetadata {
        let owner = "v1|\(source)|100|1|200|300|0123456789abcdef01234567|\(id)"
        let metadata: [String: Any] = ["version": 1, "source": source, "conversation": id,
            "owner": owner, "observed_ms": 3000, "model_observed_ms": 3000, "model": "native-model"]
        let fields = ["pid": "100", "start_time": "1", "pane_pid": "200", "pane_dead": "0",
            "socket_id": "fixture", "server_epoch": String(repeating: "a", count: 64), "session_id": "$1",
            "session_created": "1", "pane_id": "%1", "window_id": "@1", "socket_path": "/fixture/socket",
            "socket_owner": "501", "session_attached": "1", "session_windows": "1", "session_name": "fixture",
            "@holy_hook_owner_v1": owner,
            "@holy_harness_metadata_v1": try JSONSerialization.data(withJSONObject: metadata).base64EncodedString()]
        return try #require(HolyHarnessMetadata(pane: HolyHostLinkPane(JSONSerialization.data(withJSONObject: fields))))
    }

    @Test func openCodeLandingScreenWinsOverClaudeModelLabel() {
        let preview = """
        opencode
        Ask anything... "What is the tech stack of this project?"
        Build - Claude Opus 4.6 Anthropic - max
        """

        #expect(Self.inferredRuntime(preview: preview) == .opencode)
    }

    @Test func claudeModelLabelAloneDoesNotInferClaudeRuntime() {
        let preview = """
        Ask anything... "What is the tech stack of this project?"
        Build - Claude Opus 4.6 Anthropic - max
        tab agents   ctrl+p commands
        """

        #expect(Self.inferredRuntime(preview: preview) == nil)
    }

    @Test func launchCommandStillInfersClaudeRuntime() {
        #expect(Self.inferredRuntime(command: "claude") == .claude)
    }

    @Test func codexStatusFooterStillInfersCodexRuntime() {
        #expect(Self.inferredRuntime(preview: "gpt-5.1 high") == .codex)
    }

    @Test func explicitLaunchRuntimeOutvotesStaleScreenInference() {
        #expect(
            HolySession.resolvedDisplayRuntimeForTesting(
                launchRuntime: .codex,
                inferredRuntime: .claude
            ) == .codex
        )
        #expect(
            HolySession.inferredRuntimeForTesting(
                launchRuntime: .codex,
                preview: "⏵⏵ auto mode on · ← for agents"
            ) == nil
        )
    }

    @Test func persistedRuntimeUpgradeClearsOnlyTheStaleLatch() {
        #expect(
            HolySession.reconciledInferredRuntimeForTesting(
                launchRuntime: .codex,
                currentInferredRuntime: .claude,
                detectedRuntime: nil
            ) == nil
        )
        #expect(
            HolySession.reconciledInferredRuntimeForTesting(
                launchRuntime: .shell,
                currentInferredRuntime: .claude,
                detectedRuntime: nil
            ) == .claude
        )
    }

    @Test func sharedShortcutHintAloneDoesNotInferClaude() {
        #expect(Self.inferredRuntime(preview: "? for shortcuts") == nil)
    }

    // A session browser displays data about runtimes. Runtime names, resume commands, and
    // archive paths in that data must not reclassify the browser itself.
    @Test func sessionBrowserScreenAboutClaudeDoesNotInferClaude() {
        let preview = """
        Harness: Claude Code
        Type: PARENT SESSION
        Path: /Users/operator/Custom-Coding/agent-sessions
        claude --resume 923572c2-0b4d-439d-a793-c05875070443
        Transcripts live under /Users/operator/.claude/projects and CLAUDE.md rules apply.
        q Quit ? Chat y Copy All c Copy
        """

        #expect(Self.inferredRuntime(preview: preview) == nil)
    }

    @Test func claudeModeFooterChromeInfersClaude() {
        let preview = """
        ❯
        Model · Fable 5 · xhigh
        ⏵⏵ auto mode on (shift+tab to cycle) · ← for agents
        """

        #expect(Self.inferredRuntime(preview: preview) == .claude)
    }

    @Test func tmuxStatusBarWithActiveClaudeWindowInfersClaude() {
        let preview = #"[holy-shel0:claude.exe*   Fable 5 · xhigh 14:46 28-Jul-26"#

        #expect(Self.inferredRuntime(preview: preview) == .claude)
    }

    @Test func midLineOpenAICodexProseDoesNotInferCodex() {
        #expect(Self.inferredRuntime(preview: "Harness: OpenAI Codex session browser row") == nil)
    }

    // The live terminal title is screen state, not launch intent: editors
    // write filenames into it and agents write task text. Neither may
    // reclassify a shell session.
    @Test func liveTitleMentioningClaudeDoesNotInferClaude() {
        #expect(Self.inferredRuntime(surfaceTitle: "vim CLAUDE.md") == nil)
        #expect(Self.inferredRuntime(surfaceTitle: "✳ Condense CLAUDE rules and remove Moon hook") == nil)
    }

    private static func inferredRuntime(
        preview: String = "",
        command: String? = nil,
        surfaceTitle: String = ""
    ) -> HolySessionRuntime? {
        HolySession.inferredRuntimeForTesting(
            preview: preview,
            command: command,
            surfaceTitle: surfaceTitle
        )
    }
}
