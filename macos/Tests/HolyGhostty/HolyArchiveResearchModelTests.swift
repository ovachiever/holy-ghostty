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
        let content: [[String: Any]] = [
            ["type": "thinking", "thinking": "plan", "signature": "signed-content"],
            ["type": "tool_use", "id": "a", "name": "today", "input": [:]],
            ["type": "tool_use", "id": "b", "name": "today", "input": [:]],
        ]
        let response = try HolyArchiveAnthropicResearchModel.response(
            ["id": "msg-first", "stop_reason": "tool_use", "content": content],
            messages: [["role": "user", "content": [["type": "text", "text": "question"]]]]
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
        let outputs = try #require(messages[2]["content"] as? [[String: Any]])
        #expect(outputs.compactMap { $0["tool_use_id"] as? String } == ["a", "b"])
        #expect(outputs.last?["text"] as? String == "Finish now")
        #expect((body["tool_choice"] as? [String: String])?["type"] == "none")
    }

    @Test func truncatedAndMalformedResponsesFailClosed() {
        #expect(throws: (any Error).self) {
            try HolyArchiveAnthropicResearchModel.response(["id": "msg", "stop_reason": "max_tokens", "content": []], messages: [])
        }
        #expect(throws: (any Error).self) {
            try HolyArchiveAnthropicResearchModel.response([
                "id": "msg", "stop_reason": "tool_use", "content": [["type": "tool_use", "name": "today"]],
            ], messages: [])
        }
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
