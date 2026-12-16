import Foundation
import Testing
@testable import Ghostty

struct HolyArchiveResearchModelTests {
    @Test func openAIIntelligenceIsModelSpecific() {
        #expect(HolyArchiveResearchModelOption.openAI("gpt-4.1").efforts == ["default"])
        #expect(!HolyArchiveResearchModelOption.openAI("gpt-5").efforts.contains("xhigh"))
        #expect(HolyArchiveResearchModelOption.openAI("gpt-6.1-sol").efforts.contains("max"))
        #expect(!HolyArchiveResearchModelOption.openAI("gpt-6.1-sol").efforts.contains("none"))
        #expect(HolyArchiveResearchModelOption.openAI("gpt-6-luna").efforts.contains("none"))
        #expect(!HolyArchiveResearchModelOption.openAI("gpt-5.2-codex").efforts.contains("none"))
        #expect(!HolyArchiveResearchModelOption.openAI("gpt-5-codex").efforts.contains("minimal"))
        #expect(HolyArchiveResearchModelOption.openAI("future-model").efforts.contains("max"))
        #expect(HolyArchiveResearchModelOption.openAI("ft:gpt-4.1:org:custom:id").id == "ft:gpt-4.1:org:custom:id")
    }

    @Test func openAIWireOmitsDefaultReasoningAndPreservesExplicitEffort() {
        let automatic = HolyArchiveOpenAIResearchModel.body(request())
        #expect(automatic["reasoning"] == nil)
        let explicit = HolyArchiveOpenAIResearchModel.body(request(effort: "max"))
        #expect((explicit["reasoning"] as? [String: String])?["effort"] == "max")
        #expect(explicit["output_config"] == nil)
    }

    @Test func providerCatalogFollowsPaginationAndUsesProviderAuthentication() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ArchiveCatalogProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let api = HolyArchiveResearchAPI(
            keyLookup: .fixed(["OPENAI_API_KEY": "fixture", "ANTHROPIC_API_KEY": "fixture"]), session: session
        )
        let claude = try await api.models(provider: .anthropic)
        #expect(claude.map(\.id) == ["claude-a", "claude-b"])
        #expect(claude[0].efforts == ["default", "high"])
        let openai = try await api.models(provider: .openai)
        #expect(openai.map(\.id) == ["gpt-4.1", "gpt-6-astra"])
        #expect(openai[1].efforts.contains("max"))
    }

    @Test func anthropicCapabilitiesDriveEffortAndBudgetOptions() throws {
        let adaptive = try HolyArchiveResearchModelOption.anthropic([
            "id": "claude-future", "max_tokens": 128_000,
            "capabilities": [
                "effort": ["low": ["supported": true], "max": ["supported": true], "xhigh": ["supported": false]],
                "thinking": ["types": ["adaptive": ["supported": true], "enabled": ["supported": true]]],
            ],
        ])
        #expect(adaptive.efforts == ["default", "low", "max"])
        #expect(adaptive.adaptiveThinking)
        #expect(!adaptive.budgetThinking)
        #expect(adaptive.maxTokens == 64_000)
        let legacy = try HolyArchiveResearchModelOption.anthropic([
            "id": "claude-legacy", "capabilities": ["thinking": ["types": ["enabled": ["supported": true]]]],
        ])
        #expect(legacy.efforts == ["default", "1024", "4096", "8192"])
        #expect(legacy.budgetThinking)
    }

    @Test func anthropicWireUsesNativeToolsAndEffort() throws {
        let option = HolyArchiveResearchModelOption(id: "claude-test", title: "Claude", efforts: ["default", "max"], adaptiveThinking: true)
        let body = try HolyArchiveAnthropicResearchModel.body(request(effort: "max"), option: option)
        #expect((body["output_config"] as? [String: String])?["effort"] == "max")
        #expect((body["thinking"] as? [String: String])?["type"] == "adaptive")
        #expect(body["reasoning"] == nil)
        let tools = try #require(body["tools"] as? [[String: Any]])
        #expect(tools.first?["input_schema"] != nil)
        #expect(tools.first?["parameters"] == nil)
        #expect(throws: (any Error).self) {
            try HolyArchiveAnthropicResearchModel.body(request(effort: "xhigh"), option: option)
        }
        let defaultBody = try HolyArchiveAnthropicResearchModel.body(request(), option: option)
        #expect(defaultBody["thinking"] == nil)
        #expect(defaultBody["output_config"] == nil)
    }

    @Test func signedThinkingAndParallelToolResultsSurviveRestart() throws {
        let option = HolyArchiveResearchModelOption(id: "claude-test", title: "Claude", efforts: ["default"])
        let firstBody = try HolyArchiveAnthropicResearchModel.body(request(), option: option)
        let content: [[String: Any]] = [
            ["type": "thinking", "thinking": "plan", "signature": "signed-content"],
            ["type": "thinking", "thinking": "", "signature": "opaque-empty-thinking"],
            ["type": "redacted_thinking", "data": "opaque-redacted-thinking"],
            ["type": "tool_use", "id": "a", "name": "today", "input": [:]],
            ["type": "tool_use", "id": "b", "name": "today", "input": [:]],
        ]
        let response = try HolyArchiveAnthropicResearchModel.response(
            ["id": "msg-first", "stop_reason": "tool_use", "content": content],
            requestBody: firstBody
        )
        #expect(response.toolCalls.map(\.callID) == ["a", "b"])
        var next = request()
        next.stateJSON = try #require(response.stateJSON)
        next = .init(model: next.model, reasoningEffort: "default", instructions: next.instructions,
                     input: [
                        ["type": "function_call_output", "call_id": "a", "output": "first"],
                        ["type": "function_call_output", "call_id": "b", "output": "second"],
                        ["role": "developer", "content": [["type": "input_text", "text": "Finish now"]]],
                     ], previousResponseID: nil, tools: next.tools, allowTools: false, stateJSON: next.stateJSON)
        let body = try HolyArchiveAnthropicResearchModel.body(next, option: .init(id: "claude-test", title: "Claude", efforts: ["default"]))
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.count == 3)
        let preserved = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(preserved[0]["signature"] as? String == "signed-content")
        #expect(NSArray(array: preserved).isEqual(to: content))
        #expect(body["system"] as? String == firstBody["system"] as? String)
        #expect(NSArray(array: try #require(body["tools"] as? [Any])).isEqual(to: try #require(firstBody["tools"] as? [Any])))
        let outputs = try #require(messages[2]["content"] as? [[String: Any]])
        #expect(outputs.compactMap { $0["tool_use_id"] as? String } == ["a", "b"])
        #expect(outputs.last?["text"] as? String == "Finish now")
        #expect((body["tool_choice"] as? [String: String])?["type"] == "none")

        let completed = try HolyArchiveAnthropicResearchModel.response([
            "id": "msg-finished", "stop_reason": "end_turn", "content": [["type": "text", "text": "Answer"]],
        ], requestBody: body)
        var followUp = request()
        followUp.stateJSON = try #require(completed.stateJSON)
        let resumed = try HolyArchiveAnthropicResearchModel.body(followUp, option: option)
        let resumedMessages = try #require(resumed["messages"] as? [[String: Any]])
        #expect(NSArray(array: Array(resumedMessages.prefix(messages.count))).isEqual(to: messages))
    }

    @Test func changedOrMissingClaudePrefixCannotReuseSignedThinking() throws {
        let option = HolyArchiveResearchModelOption(id: "claude-test", title: "Claude", efforts: ["default"])
        let original = request()
        let body = try HolyArchiveAnthropicResearchModel.body(original, option: option)
        let response = try HolyArchiveAnthropicResearchModel.response([
            "id": "msg", "stop_reason": "end_turn",
            "content": [["type": "thinking", "thinking": "", "signature": "bound-to-original-prefix"]],
        ], requestBody: body)
        let state = try #require(response.stateJSON)
        #expect(HolyArchiveAnthropicResearchModel.canContinue(stateJSON: state, instructions: original.instructions, tools: original.tools))
        #expect(!HolyArchiveAnthropicResearchModel.canContinue(stateJSON: state, instructions: "new date", tools: original.tools))
        #expect(!HolyArchiveAnthropicResearchModel.canContinue(stateJSON: state, instructions: original.instructions, tools: []))
        #expect(!HolyArchiveAnthropicResearchModel.canContinue(stateJSON: #"{"messages":[]}"#, instructions: original.instructions, tools: original.tools))
        let changed = HolyArchiveResearchRequest(
            model: original.model, reasoningEffort: original.reasoningEffort, instructions: "new date",
            input: original.input, previousResponseID: nil, tools: original.tools, allowTools: true, stateJSON: state
        )
        #expect(throws: (any Error).self) { try HolyArchiveAnthropicResearchModel.body(changed, option: option) }
    }

    @Test func currentTimeBelongsToTheNewTurnAndNeverTheSystemPrefix() {
        let first = HolyArchiveResearchAgent.turnContext(now: Date(timeIntervalSince1970: 0))
        let next = HolyArchiveResearchAgent.turnContext(now: Date(timeIntervalSince1970: 86_400))
        #expect(first != next)
        #expect(!HolyArchiveResearchAgent.systemPrompt.contains(first))
        #expect(!HolyArchiveResearchAgent.systemPrompt.contains(next))
    }

    @Test func truncatedAndMalformedResponsesFailClosed() {
        #expect(throws: (any Error).self) {
            try HolyArchiveAnthropicResearchModel.response(["id": "msg", "stop_reason": "max_tokens", "content": []], requestBody: [:])
        }
        #expect(throws: (any Error).self) {
            try HolyArchiveAnthropicResearchModel.response([
                "id": "msg", "stop_reason": "tool_use", "content": [["type": "tool_use", "name": "today"]],
            ], requestBody: [:])
        }
    }

    /// Ids and families as both catalogs listed them on 2026-10-28.
    @Test func shortlistIsTheNewestOfEveryTopTierFamilyPerLab() {
        let openai = [
            "gpt-6.1-terra", "gpt-6.1-sol", "gpt-6-luna", "gpt-6-sol", "gpt-6-astra", "gpt-live-1",
            "gpt-image-2.5-sunburst", "gpt-5.6-sol", "gpt-5.5-pro", "gpt-5.5-2026-04-23", "gpt-5.4-mini",
            "gpt-5.3-codex", "gpt-5.3-chat-latest", "gpt-realtime-2.1", "gpt-4o", "gpt-4", "o3-pro", "chatgpt-image-latest",
        ].enumerated().map { index, id in
            var option = HolyArchiveResearchModelOption.openAI(id)
            option.createdAt = Date(timeIntervalSince1970: Double(1_000 - index))
            return option
        }
        let anthropic = [
            ("claude-haiku-5-5", "haiku"), ("claude-sonnet-5-5", "sonnet"), ("claude-opus-5-5", "opus"),
            ("claude-fable-5-1", "fable"), ("claude-opus-5", "opus"), ("claude-sonnet-4-5-20250929", "sonnet"),
        ].enumerated().map { index, row in
            var option = HolyArchiveResearchModelOption(id: row.0, title: row.0, efforts: ["default"])
            option.line = row.1
            option.lifecycle = "active"
            option.createdAt = Date(timeIntervalSince1970: Double(1_000 - index))
            return option
        }
        let groups = HolyArchiveResearchShortlist.groups(openAI: openai, anthropic: anthropic)
        #expect(groups.map(\.provider) == [.anthropic, .openai])
        #expect(groups[0].models.map(\.id) == ["claude-fable-5-1", "claude-opus-5-5", "claude-sonnet-5-5"])
        #expect(groups[1].models.map(\.id) == ["gpt-6.1-terra", "gpt-6.1-sol", "gpt-6-luna", "gpt-6-sol", "gpt-6-astra"])
    }

    @Test func shortlistFollowsTheLabsForward() {
        func gpt(_ id: String, created: Double) -> HolyArchiveResearchModelOption {
            var option = HolyArchiveResearchModelOption.openAI(id)
            option.createdAt = Date(timeIntervalSince1970: created)
            return option
        }
        let latest = HolyArchiveResearchShortlist.latestOpenAI([
            gpt("gpt-6.1-sol", created: 1_000), gpt("gpt-8-nova-2027-03-01", created: 2_001), gpt("gpt-8-nova", created: 2_000),
        ])
        #expect(latest.map(\.id) == ["gpt-8-nova"])
        var retiredGPT = gpt("gpt-6-astra", created: 1_000)
        retiredGPT.shutdownDate = Date(timeIntervalSince1970: 0)
        #expect(HolyArchiveResearchShortlist.latestOpenAI([retiredGPT]).isEmpty)

        func claude(_ id: String, line: String, lifecycle: String = "active") -> HolyArchiveResearchModelOption {
            var option = HolyArchiveResearchModelOption(id: id, title: id, efforts: ["default"])
            option.line = line
            option.lifecycle = lifecycle
            return option
        }
        let families = HolyArchiveResearchShortlist.latestAnthropic([
            claude("claude-opus-5", line: "opus"), claude("claude-opus-5-5", line: "opus", lifecycle: "deprecated"),
            claude("claude-mythos-6", line: "mythos"), claude("claude-haiku-6", line: "haiku"),
        ])
        #expect(families.map(\.id) == ["claude-mythos-6", "claude-opus-5"])
        let unlabeled = HolyArchiveResearchModelOption(id: "claude-3-7-sonnet-20250219", title: "", efforts: ["default"])
        #expect(HolyArchiveResearchShortlist.anthropicFamily(of: unlabeled) == "sonnet")
        #expect(HolyArchiveResearchShortlist.latestAnthropic([
            unlabeled, HolyArchiveResearchModelOption(id: "claude-sonnet-4-5", title: "", efforts: ["default"]),
        ]).map(\.id) == ["claude-sonnet-4-5"])
    }

    @Test func catalogRowsCarryTheirProvenance() throws {
        let astra = try HolyArchiveResearchModelOption.openAI(["id": "gpt-6-astra", "created": 1_787_853_604, "shutdown_date": NSNull()])
        #expect(astra.createdAt == Date(timeIntervalSince1970: 1_787_853_604))
        #expect(astra.shutdownDate == nil)
        let retired = try HolyArchiveResearchModelOption.openAI(["id": "gpt-4", "created": 1, "shutdown_date": "2026-10-23"])
        #expect(retired.shutdownDate == ISO8601DateFormatter().date(from: "2026-10-23T00:00:00Z"))
        let opus = try HolyArchiveResearchModelOption.anthropic([
            "id": "claude-opus-5-5", "display_name": "Claude Opus 5.5", "created_at": "2026-09-21T16:24:00Z",
            "line": "opus", "lifecycle": "active",
        ])
        #expect(opus.line == "opus")
        #expect(opus.lifecycle == "active")
        #expect(opus.createdAt == ISO8601DateFormatter().date(from: "2026-09-21T16:24:00Z"))
        #expect(throws: (any Error).self) { try HolyArchiveResearchModelOption.openAI(["created": 1]) }
    }

    @Test func toollessRequestsCarryNoToolFields() throws {
        let plain = HolyArchiveResearchRequest(
            model: "claude-test", reasoningEffort: "default", instructions: "title",
            input: [["role": "user", "content": [["type": "input_text", "text": "question"]]]],
            previousResponseID: nil, tools: [], allowTools: false
        )
        let openai = HolyArchiveOpenAIResearchModel.body(plain)
        #expect(openai["tools"] == nil)
        #expect(openai["tool_choice"] == nil)
        #expect(openai["parallel_tool_calls"] == nil)
        let claude = try HolyArchiveAnthropicResearchModel.body(
            plain, option: .init(id: "claude-test", title: "Claude", efforts: ["default"])
        )
        #expect(claude["tools"] == nil)
        #expect(claude["tool_choice"] == nil)
    }

    private func request(effort: String = "default") -> HolyArchiveResearchRequest {
        .init(model: "claude-test", reasoningEffort: effort, instructions: "system",
              input: [["role": "user", "content": [["type": "input_text", "text": "question"]]]],
              previousResponseID: nil, tools: HolyArchiveResearchTools.definitions, allowTools: true)
    }
}

private final class ArchiveCatalogProtocol: URLProtocol, @unchecked Sendable {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let url = try #require(request.url)
            #expect(request.httpMethod == "GET")
            let payload: [String: Any]
            if url.host == "api.openai.com" {
                #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)
                #expect(request.value(forHTTPHeaderField: "x-api-key") == nil)
                payload = ["data": [["id": "gpt-6-astra"], ["id": "gpt-4.1"]]]
            } else {
                #expect(url.host == "api.anthropic.com")
                #expect(request.value(forHTTPHeaderField: "x-api-key") != nil)
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
                if url.query?.contains("after_id=claude-a") == true {
                    payload = ["data": [["id": "claude-b"]], "has_more": false]
                } else {
                    payload = ["data": [["id": "claude-a", "capabilities": ["effort": ["high": ["supported": true]]]]],
                               "has_more": true, "last_id": "claude-a"]
                }
            }
            let data = try JSONSerialization.data(withJSONObject: payload)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}
