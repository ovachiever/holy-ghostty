import Foundation

/// Archive research uses the providers' APIs, independently of coding-session models.
enum HolyArchiveResearchProvider: String, CaseIterable, Sendable {
    case openai, anthropic

    var title: String { self == .openai ? "OpenAI" : "Anthropic" }
    var keyName: String { self == .openai ? "OPENAI_API_KEY" : "ANTHROPIC_API_KEY" }
    var baseURL: URL {
        URL(string: self == .openai ? "https://api.openai.com/v1/" : "https://api.anthropic.com/v1/")!
    }
    static func infer(_ model: String) -> Self { model.hasPrefix("claude-") ? .anthropic : .openai }
}

struct HolyArchiveResearchModelOption: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let efforts: [String]
    var adaptiveThinking = false
    var budgetThinking = false
    var maxTokens = 16_384
    /// Catalog provenance the shortlist reads: when the row was created, the
    /// lab's own family name (Anthropic `line`), and retirement markers.
    var createdAt: Date?
    var line: String?
    var lifecycle: String?
    var deprecatedAt: Date?
    var shutdownDate: Date?

    static let effortOrder = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    /// The OpenAI models endpoint lists IDs, not reasoning capabilities. Keep known
    /// families explicit. Unknown IDs expose the API effort vocabulary so a new
    /// model is not blocked by a Holy release; its API remains the authority.
    static func openAI(_ id: String) -> Self {
        let name = id.hasPrefix("ft:") ? String(id.split(separator: ":").dropFirst().first ?? "") : id
        let efforts: [String]
        if name.contains("chat-latest") || name.hasPrefix("gpt-4") || name.hasPrefix("gpt-3") {
            efforts = []
        } else if name.hasPrefix("gpt-6-astra") || name.hasPrefix("gpt-6.1-sol") {
            efforts = ["low", "medium", "high", "xhigh", "max"]
        } else if ["gpt-6-sol", "gpt-6-luna", "gpt-6.1-terra", "gpt-5.6"].contains(where: name.hasPrefix) {
            efforts = ["none", "low", "medium", "high", "xhigh", "max"]
        } else if name.hasPrefix("gpt-5.2-codex") || name.hasPrefix("gpt-5.3-codex") || name.hasPrefix("gpt-5.1-codex-max") {
            efforts = ["low", "medium", "high", "xhigh"]
        } else if name.hasPrefix("gpt-5-codex") || name.hasPrefix("gpt-5.1-codex") || name.hasPrefix("codex-mini") {
            efforts = ["low", "medium", "high"]
        } else if name.hasPrefix("gpt-5.2-pro") || name.hasPrefix("gpt-5.4-pro") {
            efforts = ["medium", "high", "xhigh"]
        } else if ["gpt-5.2", "gpt-5.3", "gpt-5.4", "gpt-5.5"].contains(where: name.hasPrefix) {
            efforts = ["none", "low", "medium", "high", "xhigh"]
        } else if name.hasPrefix("gpt-5.1") {
            efforts = ["none", "low", "medium", "high"]
        } else if name.hasPrefix("gpt-5-pro") {
            efforts = ["high"]
        } else if name.hasPrefix("gpt-5") {
            efforts = ["minimal", "low", "medium", "high"]
        } else if name.hasPrefix("o1") || name.hasPrefix("o3") || name.hasPrefix("o4") {
            efforts = ["low", "medium", "high"]
        } else {
            efforts = effortOrder
        }
        return .init(id: id, title: id, efforts: ["default"] + efforts)
    }

    /// A catalog row: the id's capabilities plus `created` and `shutdown_date`.
    static func openAI(_ object: [String: Any]) throws -> Self {
        guard let id = object["id"] as? String else {
            throw HolyArchiveResearchError.invalidResponse("A catalog model had no ID.")
        }
        var option = openAI(id)
        if let created = object["created"] as? NSNumber {
            option.createdAt = Date(timeIntervalSince1970: created.doubleValue)
        }
        option.shutdownDate = (object["shutdown_date"] as? String).flatMap(Self.date)
        return option
    }

    static func anthropic(_ object: [String: Any]) throws -> Self {
        guard let id = object["id"] as? String else {
            throw HolyArchiveResearchError.invalidResponse("A catalog model had no ID.")
        }
        let capabilities = object["capabilities"] as? [String: Any] ?? [:]
        let effort = capabilities["effort"] as? [String: Any] ?? [:]
        let thinking = capabilities["thinking"] as? [String: Any] ?? [:]
        let types = thinking["types"] as? [String: Any] ?? [:]
        func supported(_ object: Any?) -> Bool {
            (object as? [String: Any])?["supported"] as? Bool == true
        }
        let efforts = effortOrder.filter { supported(effort[$0]) }
        let adaptive = supported(types["adaptive"])
        let budget = !adaptive && supported(types["enabled"]) && efforts.isEmpty
        var option = Self(
            id: id, title: object["display_name"] as? String ?? id,
            efforts: ["default"] + (budget ? ["1024", "4096", "8192"] : efforts),
            adaptiveThinking: adaptive, budgetThinking: budget,
            maxTokens: min(object["max_tokens"] as? Int ?? 16_384, 64_000)
        )
        option.createdAt = (object["created_at"] as? String).flatMap(Self.date)
        option.deprecatedAt = (object["deprecated_at"] as? String).flatMap(Self.date)
        option.line = object["line"] as? String
        option.lifecycle = object["lifecycle"] as? String
        return option
    }

    private static let timestampFormatter = ISO8601DateFormatter()
    private static let dayFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withDashSeparatorInDate]
        return formatter
    }()

    /// Anthropic stamps `2026-10-07T18:00:00Z`; OpenAI's shutdown is a day, `2026-10-23`.
    static func date(_ value: String) -> Date? {
        timestampFormatter.date(from: value) ?? dayFormatter.date(from: value)
    }

    static func effortTitle(_ value: String) -> String {
        if value == "default" { return "Model default" }
        if Int(value) != nil { return "Thinking: \(value) tokens" }
        return value
    }
}

/// Shares Holy's app-owned credential lookup with the research path.
/// No credentials, catalogs, or provider conversation state are written to defaults.
struct HolyArchiveResearchAPI: Sendable {
    var keyLookup: HolyLoginShellEnvironment.Lookup = HolyArchiveProviderCredentials.lookup
    var session: URLSession = .shared

    func json(provider: HolyArchiveResearchProvider, path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
        let key = await keyLookup.value(provider.keyName)
        guard let key, !key.isEmpty else {
            throw HolyArchiveProviderCredentials.CredentialError.unavailable(provider.keyName)
        }
        guard let url = URL(string: path, relativeTo: provider.baseURL) else {
            throw HolyArchiveResearchError.invalidResponse("Invalid provider request URL.")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = body == nil ? 30 : 300
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if provider == .openai {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        } else {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HolyArchiveResearchError.invalidResponse("No HTTP response was returned.")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw HolyArchiveResearchError.requestFailed(
                status: http.statusCode,
                detail: String(bytes: data.prefix(1_200), encoding: .utf8) ?? "Non-UTF-8 response"
            )
        }
        guard let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HolyArchiveResearchError.invalidResponse("Expected a JSON object.")
        }
        return payload
    }

    func models(provider: HolyArchiveResearchProvider) async throws -> [HolyArchiveResearchModelOption] {
        var result: [HolyArchiveResearchModelOption] = []
        var path = provider == .anthropic ? "models?limit=1000" : "models"
        var cursors = Set<String>()
        while true {
            let payload = try await json(provider: provider, path: path)
            guard let rows = payload["data"] as? [[String: Any]] else {
                throw HolyArchiveResearchError.invalidResponse("Model catalog data was missing.")
            }
            for row in rows {
                result.append(try provider == .openai ? .openAI(row) : .anthropic(row))
            }
            guard provider == .anthropic, payload["has_more"] as? Bool == true else { break }
            guard let cursor = payload["last_id"] as? String, cursors.insert(cursor).inserted else {
                throw HolyArchiveResearchError.invalidResponse("Model catalog pagination did not advance.")
            }
            var components = URLComponents()
            components.queryItems = [URLQueryItem(name: "limit", value: "1000"), URLQueryItem(name: "after_id", value: cursor)]
            path = "models" + (components.string ?? "")
        }
        return result.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }
}

actor HolyArchiveAnthropicResearchModel: HolyArchiveResearchModeling {
    nonisolated let backend = "anthropic"
    private let api = HolyArchiveResearchAPI()
    private var options: [String: HolyArchiveResearchModelOption] = [:]

    func respond(_ request: HolyArchiveResearchRequest) async throws -> HolyArchiveResearchModelResponse {
        let encodedModel = request.model.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? request.model
        let option: HolyArchiveResearchModelOption
        if let cached = options[request.model] {
            option = cached
        } else {
            option = try HolyArchiveResearchModelOption.anthropic(
                await api.json(provider: .anthropic, path: "models/\(encodedModel)")
            )
            options[request.model] = option
        }
        let body = try Self.body(request, option: option)
        let payload = try await api.json(provider: .anthropic, path: "messages", body: body)
        return try Self.response(payload, requestBody: body)
    }

    static func prefix(instructions: String, tools: [[String: Any]]) -> [String: Any] {
        ["system": instructions, "tools": tools.map { tool in
            ["name": tool["name"] ?? "", "description": tool["description"] ?? "",
             "input_schema": tool["parameters"] ?? [:]]
        }]
    }

    static func canContinue(stateJSON: String, instructions: String, tools: [[String: Any]]) -> Bool {
        guard let state = try? JSONSerialization.jsonObject(with: Data(stateJSON.utf8)) as? [String: Any],
              let saved = state["prefix"] as? [String: Any], state["messages"] is [[String: Any]] else { return false }
        return NSDictionary(dictionary: saved).isEqual(to: prefix(instructions: instructions, tools: tools))
    }

    static func body(_ request: HolyArchiveResearchRequest, option: HolyArchiveResearchModelOption) throws -> [String: Any] {
        guard option.efforts.contains(request.reasoningEffort) else {
            throw HolyArchiveResearchError.invalidResponse("\(request.model) does not support intelligence \(request.reasoningEffort). Choose Model default or a supported level.")
        }
        guard let state = try JSONSerialization.jsonObject(with: Data(request.stateJSON.utf8)) as? [String: Any] else {
            throw HolyArchiveResearchError.invalidResponse("Saved Claude conversation state is invalid.")
        }
        var messages = state["messages"] as? [[String: Any]] ?? []
        guard messages.isEmpty || canContinue(stateJSON: request.stateJSON, instructions: request.instructions, tools: request.tools) else {
            throw HolyArchiveResearchError.invalidResponse("Claude's saved conversation has a different system prompt or tools. Rebuild the conversation before continuing.")
        }
        for item in request.input {
            let role: String
            let blocks: [[String: Any]]
            if item["type"] as? String == "function_call_output" {
                guard let callID = item["call_id"] as? String, let output = item["output"] as? String else {
                    throw HolyArchiveResearchError.invalidResponse("Tool output was missing its call ID or result.")
                }
                role = "user"
                blocks = [["type": "tool_result", "tool_use_id": callID, "content": output]]
            } else {
                role = item["role"] as? String == "assistant" ? "assistant" : "user"
                blocks = (item["content"] as? [[String: Any]] ?? []).compactMap { content in
                    guard let text = content["text"] as? String, !text.isEmpty else { return nil }
                    return ["type": "text", "text": text]
                }
            }
            guard !blocks.isEmpty else { continue }
            if messages.last?["role"] as? String == role {
                let previous = messages.removeLast()
                messages.append(["role": role, "content": (previous["content"] as? [[String: Any]] ?? []) + blocks])
            } else {
                messages.append(["role": role, "content": blocks])
            }
        }
        var body: [String: Any] = [
            "model": request.model, "max_tokens": option.maxTokens,
            "system": request.instructions, "messages": messages,
        ]
        if !request.tools.isEmpty {
            body["tools"] = prefix(instructions: request.instructions, tools: request.tools)["tools"]
            body["tool_choice"] = ["type": request.allowTools ? "auto" : "none"]
        }
        if request.reasoningEffort != "default" {
            if option.budgetThinking, let budget = Int(request.reasoningEffort) {
                guard budget < option.maxTokens else {
                    throw HolyArchiveResearchError.invalidResponse("Thinking budget must leave room for the answer.")
                }
                body["thinking"] = ["type": "enabled", "budget_tokens": budget]
            } else {
                body["output_config"] = ["effort": request.reasoningEffort]
                if option.adaptiveThinking { body["thinking"] = ["type": "adaptive"] }
            }
        }
        return body
    }

    static func response(_ payload: [String: Any], requestBody: [String: Any]) throws -> HolyArchiveResearchModelResponse {
        guard let id = payload["id"] as? String, let content = payload["content"] as? [[String: Any]],
              let stop = payload["stop_reason"] as? String else {
            throw HolyArchiveResearchError.invalidResponse("Claude response ID, content, or stop reason was missing.")
        }
        guard ["end_turn", "tool_use", "stop_sequence"].contains(stop) else {
            throw HolyArchiveResearchError.invalidResponse("Claude stopped with \(stop); the answer is incomplete.")
        }
        var calls: [HolyArchiveResearchToolCall] = []
        var texts: [String] = []
        for block in content {
            if block["type"] as? String == "text", let text = block["text"] as? String { texts.append(text) }
            if block["type"] as? String == "tool_use" {
                guard let callID = block["id"] as? String, let name = block["name"] as? String,
                      let input = block["input"] as? [String: Any] else {
                    throw HolyArchiveResearchError.invalidResponse("Claude tool call was malformed.")
                }
                let arguments = try JSONSerialization.data(withJSONObject: input, options: [.sortedKeys])
                guard let argumentsJSON = String(data: arguments, encoding: .utf8) else {
                    throw HolyArchiveResearchError.invalidResponse("Could not encode Claude tool arguments.")
                }
                calls.append(.init(callID: callID, name: name, argumentsJSON: argumentsJSON))
            }
        }
        // Preserve signed thinking and all tool-use blocks verbatim across turns/restarts.
        let messages = requestBody["messages"] as? [[String: Any]] ?? []
        let state = try JSONSerialization.data(withJSONObject: [
            "response_id": id,
            "prefix": ["system": requestBody["system"] ?? "", "tools": requestBody["tools"] ?? []],
            "messages": messages + [["role": "assistant", "content": content]],
        ])
        guard let stateJSON = String(data: state, encoding: .utf8) else {
            throw HolyArchiveResearchError.invalidResponse("Could not encode Claude conversation state.")
        }
        return .init(responseID: id, text: texts.joined(separator: "\n"), toolCalls: calls, stateJSON: stateJSON)
    }
}
