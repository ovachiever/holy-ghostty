import AppKit
import Combine
import Foundation
import Testing
@testable import Ghostty

@Suite(.timeLimit(.minutes(1)))
struct HolyArchiveResearchRecoveryTests {
    @Test(arguments: [HolyArchiveResearchProvider.openai, .anthropic])
    func onlyCompletedAnswersBecomeDurableCursors(provider: HolyArchiveResearchProvider) async throws {
        try await withRepository { repository, _ in
            let model = RecoveryResearchModel(provider: provider, steps: [.tools, .answer], holdAt: 2)
            let agent = makeAgent(repository, model: model)
            let chat = try await agent.startChat(model: model.modelName, reasoningEffort: "default")
            let turn = Task { await agent.runTurn(chatID: chat.id, userText: "Find the archive task") }
            await model.waitUntilHeld()
            let during = try #require(try repository.chat(id: chat.id))
            let evidence = try repository.researchMessages(chatID: chat.id)
            #expect(during.stateJSON == "{}")
            #expect(evidence.filter { $0.role == .tool }.count == 2)
            let requests = await model.history()
            #expect(requests[1].previous == "response-1")
            #expect(requests[1].input.contains("call-projects"))
            #expect(requests[1].input.contains("call-tags"))
            #expect(requests[1].input.contains("function_call_output"))
            if provider == .anthropic { #expect(requests[1].state.contains("signed-thinking")) }
            let duplicate = await agent.runTurn(chatID: chat.id, userText: "Duplicate")
            #expect(duplicate.text == "This chat is still researching.")
            #expect(try repository.researchMessages(chatID: chat.id).count == evidence.count)
            await model.release()
            #expect(await turn.value.text == "Recovered answer")

            let saved = try #require(try repository.chat(id: chat.id))
            let messages = try repository.researchMessages(chatID: chat.id)
            #expect(HolyArchiveResearchCheckpoint.completedMessage(stateJSON: saved.stateJSON, messages: messages)?.id == messages.last?.id)
            let reopenedModel = RecoveryResearchModel(provider: provider, steps: [.answer])
            let reopened = makeAgent(try HolyArchiveRepository(databaseURL: repository.databaseURL), model: reopenedModel)
            _ = await reopened.runTurn(chatID: chat.id, userText: "Continue after reopening")
            let next = try #require(await reopenedModel.history().first)
            #expect(next.previous == "response-2")
            #expect(!next.input.contains("Find the archive task"))
            if provider == .anthropic { #expect(next.state.contains("signed-thinking")) }
        }
    }

    @Test func interruptedLegacyCursorRebuildsFromRealMessagesAndEvidence() async throws {
        try await withRepository { repository, _ in
            let model = RecoveryResearchModel(steps: [.answer])
            let agent = makeAgent(repository, model: model)
            var chat = try await agent.startChat()
            chat.stateJSON = #"{"response_id":"unfinished-response"}"#
            try repository.saveChat(chat)
            _ = try repository.appendResearchMessage(chatID: chat.id, role: .user, content: "Find the Obsidian organization task")
            _ = try repository.appendResearchMessage(chatID: chat.id, role: .tool, content: "Actual retrieved evidence")
            _ = try repository.appendResearchMessage(chatID: chat.id, role: .assistant, content: "Previous candidate")
            _ = try repository.appendResearchMessage(chatID: chat.id, role: .user, content: "That is the wrong session")
            _ = try repository.appendResearchMessage(
                chatID: chat.id, role: .assistant, content: "search_sessions(unfinished)",
                toolCallJSON: #"{"call_id":"call-missing","name":"search_sessions"}"#
            )
            _ = try repository.appendResearchMessage(chatID: chat.id, role: .user, content: "Did we find anything?")
            _ = try repository.appendResearchMessage(
                chatID: chat.id, role: .assistant, content: "\(HolyArchiveResearchAgent.failurePrefix): No tool output found"
            )
            #expect(await agent.runTurn(chatID: chat.id, userText: "Please continue").text == "Recovered answer")
            let request = try #require(await model.history().first)
            #expect(request.previous == nil)
            #expect(request.state == "{}")
            #expect(request.input.contains("Find the Obsidian organization task"))
            #expect(request.input.contains("Actual retrieved evidence"))
            #expect(request.input.contains("That is the wrong session"))
            #expect(request.input.contains("Did we find anything?"))
            #expect(!request.input.contains("call-missing"))
            #expect(!request.input.contains("search_sessions(unfinished)"))
            #expect(!request.input.contains(HolyArchiveResearchAgent.failurePrefix))
            #expect(!request.input.contains("function_call_output"))
        }
    }

    @Test func failedTurnKeepsCheckpointAndReplaysOnlyUnfinishedWork() async throws {
        try await withRepository { repository, _ in
            let model = RecoveryResearchModel(steps: [.answer, .tools, .failure, .answer])
            let agent = makeAgent(repository, model: model)
            let chat = try await agent.startChat()
            _ = await agent.runTurn(chatID: chat.id, userText: "Completed question")
            let original = try #require(try repository.chat(id: chat.id)).stateJSON
            let failed = await agent.runTurn(chatID: chat.id, userText: "Unfinished question")
            #expect(failed.text.hasPrefix(HolyArchiveResearchAgent.failurePrefix))
            #expect(failed.citedSessionIDs.isEmpty)
            #expect(try repository.chat(id: chat.id)?.stateJSON == original)
            _ = await agent.runTurn(chatID: chat.id, userText: "Recover")
            let requests = await model.history()
            #expect(requests[3].previous == "response-1")
            #expect(requests[3].input.contains("Unfinished question"))
            #expect(requests[3].input.contains("Previously retrieved archive evidence"))
            #expect(!requests[3].input.contains("Completed question"))
            #expect(!requests[3].input.contains("call-projects"))
            #expect(!requests[3].input.contains(HolyArchiveResearchAgent.failurePrefix))
        }
    }

    @Test func cancelledTurnCannotCommitItsPendingProviderState() async throws {
        try await withRepository { repository, _ in
            let model = RecoveryResearchModel(steps: [.tools, .answer], holdAt: 2)
            let agent = makeAgent(repository, model: model)
            let chat = try await agent.startChat()
            let turn = Task { await agent.runTurn(chatID: chat.id, userText: "Question") }
            await model.waitUntilHeld()
            turn.cancel()
            await model.release()
            #expect(await turn.value.text.hasPrefix(HolyArchiveResearchAgent.failurePrefix))
            #expect(try repository.chat(id: chat.id)?.stateJSON == "{}")
            #expect(try repository.researchMessages(chatID: chat.id).filter { $0.role == .tool }.count == 2)
        }
    }

    @Test func answerAndCheckpointRollBackTogetherWhenPersistenceFails() async throws {
        try await withRepository { repository, _ in
            let agent = makeAgent(repository, model: RecoveryResearchModel(steps: [.answer]))
            var chat = try await agent.startChat()
            chat.stateJSON = #"{"response_id":"completed-provider-response"}"#
            let database = try HolyDatabase.open(at: repository.databaseURL)
            try database.execute("""
                CREATE TRIGGER reject_research_checkpoint BEFORE UPDATE OF state_json ON archive_research_chats
                BEGIN SELECT RAISE(ABORT, 'injected checkpoint write failure'); END;
                """)
            #expect(throws: (any Error).self) {
                try repository.completeResearchTurn(chat: chat, content: "Must not survive", citedSessionIDs: [])
            }
            #expect(try repository.researchMessages(chatID: chat.id).isEmpty)
            #expect(try repository.chat(id: chat.id)?.stateJSON == "{}")
        }
    }

    @Test func answerLinksExcludeCandidatesAndDisambiguateShortPrefixes() throws {
        let ids = ["019e50f4-one", "019e50f4-two", "aaaaaaaa-three"]
        #expect(HolyArchiveResearchCitations.mentionedIDs(in: "[019e50f4]", candidates: ids).isEmpty)
        #expect(HolyArchiveResearchCitations.mentionedIDs(in: "xaaaaaaaa suffix", candidates: ids).isEmpty)
        #expect(HolyArchiveResearchCitations.mentionedIDs(in: "codex resume 019e50f4-two", candidates: ids) == [ids[1]])
        let label = "[codex/obsidian @ 11-15 14:34 · 019e50f4]"
        var labels: [String: Set<String>] = [:]
        let data = try JSONSerialization.data(withJSONObject: ["session_id": ids[1], "citation_label": label])
        let json = try #require(String(data: data, encoding: .utf8))
        HolyArchiveResearchCitations.collectLabels(fromJSON: json, into: &labels)
        #expect(HolyArchiveResearchCitations.mentionedIDs(in: label, candidates: ids, labels: labels) == [ids[1]])
        labels[label.lowercased(), default: []].insert(ids[0])
        #expect(HolyArchiveResearchCitations.mentionedIDs(in: label, candidates: ids, labels: labels).isEmpty)
    }

    @Test func historicalAnswersLoseUnusedReferencesWithoutChangingToolEvidence() {
        let evidence = message(1, role: .tool, content: "Stored evidence", ids: ["aaaaaaaa-one", "bbbbbbbb-two"])
        let answer = message(2, role: .assistant, content: "Resume aaaaaaaa-one", ids: evidence.citedSessionIDs)
        let failure = message(3, role: .assistant, content: HolyArchiveResearchAgent.failurePrefix, ids: evidence.citedSessionIDs)
        let display = HolyArchiveResearchCitations.displayMessages([evidence, answer, failure])
        #expect(display[0] == evidence)
        #expect(display[1].citedSessionIDs == ["aaaaaaaa-one"])
        #expect(display[2].citedSessionIDs.isEmpty)
        #expect(answer.citedSessionIDs.count == 2)
    }

    @Test @MainActor func navigationKeepsResearchRunningWithoutChangingTheBrowsedSession() async throws {
        try await withRepository { repository, root in
            let model = RecoveryResearchModel(steps: [.answer], holdAt: 1, answer: "Resume recommended-session")
            let setup = makeAgent(repository, model: model)
            let chat = try await setup.startChat(model: model.modelName)
            _ = try repository.appendResearchMessage(chatID: chat.id, role: .user, content: "Earlier question")
            _ = try repository.appendResearchMessage(
                chatID: chat.id, role: .tool, content: "Retrieved candidate", citedSessionIDs: ["recommended-session"]
            )
            let session = ArchiveFixtures.session(id: "recommended-session")
            try repository.replace(session: session, messages: [], chunks: [])
            let store = HolyArchiveModeStore(
                registry: .init(homeDirectory: root), databaseURL: repository.databaseURL,
                copyPasteboard: NSPasteboard(name: .init("archive-background-test-\(UUID().uuidString)")),
                researchClient: model, resumeHandler: { _ in false }
            )
            store.present()
            for await loading in store.$isLoading.values where !loading { break }
            #expect(store.isPresented)
            store.loadChat(chat.id)
            store.chatIsPresented = true
            store.researchDraft = "Continue in the background"
            store.submitResearch()
            let task = try #require(store.researchTask)
            await model.waitUntilHeld()
            store.toggleChat() // Ask -> Sessions
            store.selectedSessionID = "currently-browsed-session"
            store.query = "keep my session search"
            #expect(store.isResearching)
            #expect(store.researchTabTitle == "ask · working")
            store.dismiss() // Archive -> terminal
            #expect(store.isResearching)
            store.showOrFocusChat()
            #expect(store.isResearching)
            #expect(store.researchStatus != nil)
            #expect(store.researchMessages.contains { $0.content == "Continue in the background" })
            store.toggleChat()
            await model.release()
            await task.value
            #expect(!store.isResearching)
            #expect(!store.isPresented)
            #expect(!store.chatIsPresented)
            #expect(store.selectedSessionID == "currently-browsed-session")
            #expect(store.query == "keep my session search")
            #expect(store.hasUnreadResearchAnswer)
            #expect(store.researchTabTitle == "ask · ready")
            #expect(store.researchMessages.last?.content == "Resume recommended-session")
            store.showOrFocusChat()
            #expect(!store.hasUnreadResearchAnswer)
            #expect(store.researchMessages.last?.content == "Resume recommended-session")
            #expect(try repository.researchMessages(chatID: chat.id).last?.content == "Resume recommended-session")
        }
    }

    private func message(_ id: Int64, role: HolyArchiveMessageRole, content: String, ids: [String]) -> HolyArchiveResearchMessage {
        .init(id: id, chatID: "chat", sequence: Int(id), role: role, content: content,
              toolCallJSON: nil, toolOutputJSON: nil, citedSessionIDs: ids, createdAt: .now)
    }

    private func makeAgent(_ repository: HolyArchiveRepository, model: RecoveryResearchModel) -> HolyArchiveResearchAgent {
        .init(repository: repository, tools: .init(
            repository: repository, search: HolyArchiveHybridSearch(repository: repository, embedder: nil)
        ), model: model)
    }

    private func withRepository<T>(_ body: (HolyArchiveRepository, URL) async throws -> T) async throws -> T {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("archive-recovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        return try await body(HolyArchiveRepository(databaseURL: root.appendingPathComponent("archive.sqlite3")), root)
    }
}

private actor RecoveryResearchModel: HolyArchiveResearchModeling {
    enum Step: Sendable { case answer, tools, failure }
    struct Request: Sendable { let previous: String?; let input: String; let state: String }
    nonisolated let backend: String
    nonisolated let modelName: String
    private let steps: [Step]
    private let holdAt: Int?
    private let answer: String
    private var requests: [Request] = []
    private var held: CheckedContinuation<Void, Never>?
    private var ready: [CheckedContinuation<Void, Never>] = []

    init(provider: HolyArchiveResearchProvider = .openai, steps: [Step], holdAt: Int? = nil, answer: String = "Recovered answer") {
        backend = provider.rawValue
        modelName = provider == .openai ? "gpt-test" : "claude-test"
        self.steps = steps
        self.holdAt = holdAt
        self.answer = answer
    }

    func respond(_ request: HolyArchiveResearchRequest) async throws -> HolyArchiveResearchModelResponse {
        let data = try JSONSerialization.data(withJSONObject: request.input)
        requests.append(.init(previous: request.previousResponseID,
                              input: try #require(String(data: data, encoding: .utf8)),
                              state: request.stateJSON))
        let count = requests.count
        if count == holdAt {
            await withCheckedContinuation { held = $0; ready.forEach { $0.resume() }; ready.removeAll() }
        }
        let step = steps[min(count - 1, steps.count - 1)]
        if step == .failure { throw URLError(.networkConnectionLost) }
        let calls: [HolyArchiveResearchToolCall] = step == .tools ? [
            .init(callID: "call-projects", name: "list_projects", argumentsJSON: "{}"),
            .init(callID: "call-tags", name: "list_tags", argumentsJSON: "{}"),
        ] : []
        if backend == "anthropic" {
            let body = try HolyArchiveAnthropicResearchModel.body(request, option: .init(id: modelName, title: modelName, efforts: ["default"]))
            let content: [[String: Any]] = step == .tools
                ? [["type": "thinking", "thinking": "", "signature": "signed-thinking"]]
                    + calls.map { ["type": "tool_use", "id": $0.callID, "name": $0.name, "input": [:]] }
                : [["type": "text", "text": answer]]
            return try HolyArchiveAnthropicResearchModel.response([
                "id": "response-\(count)", "stop_reason": step == .tools ? "tool_use" : "end_turn", "content": content,
            ], requestBody: body)
        }
        return .init(responseID: "response-\(count)", text: calls.isEmpty ? answer : "", toolCalls: calls)
    }

    func history() -> [Request] { requests }
    func waitUntilHeld() async {
        if held != nil { return }
        await withCheckedContinuation { ready.append($0) }
    }
    func release() { held?.resume(); held = nil }
}
