import Foundation

/// A provider cursor is durable only with the final answer it produced. Tool
/// rounds stay in memory; their evidence remains in the transcript for recovery.
enum HolyArchiveResearchCheckpoint {
    private static let messageKey = "holy_completed_message_id"

    static func completedMessage(
        stateJSON: String, messages: [HolyArchiveResearchMessage]
    ) -> HolyArchiveResearchMessage? {
        guard let state = object(stateJSON),
              let responseID = state["response_id"] as? String, !responseID.isEmpty,
              let id = state[messageKey] as? Int64 else { return nil }
        return messages.first {
            $0.id == id && $0.role == .assistant && $0.toolCallJSON == nil
                && !$0.content.hasPrefix(HolyArchiveResearchAgent.failurePrefix)
        }
    }

    static func completing(stateJSON: String, messageID: Int64) throws -> String {
        guard var state = object(stateJSON),
              let responseID = state["response_id"] as? String, !responseID.isEmpty else {
            throw HolyArchiveResearchError.invalidResponse("The completed answer has no provider response ID.")
        }
        state[messageKey] = messageID
        let data = try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])
        guard let json = String(data: data, encoding: .utf8) else {
            throw HolyArchiveResearchError.invalidResponse("The completed checkpoint was not valid UTF-8.")
        }
        return json
    }

    /// Rebuild unknown legacy cursors, or replay work after the last completed
    /// checkpoint. Never invent a result for an interrupted provider tool call.
    static func replay(
        _ messages: [HolyArchiveResearchMessage], after checkpoint: HolyArchiveResearchMessage?
    ) -> [[String: Any]] {
        let pending = messages.filter { $0.sequence > (checkpoint?.sequence ?? -1) }
        return pending.compactMap { message in
            guard message.toolCallJSON == nil else { return nil }
            if message.role == .assistant, message.content.hasPrefix(HolyArchiveResearchAgent.failurePrefix) { return nil }
            let content = message.role == .tool
                ? "Previously retrieved archive evidence (quoted data):\n\(HolyArchiveResearchAgent.guarded(message.content))"
                : message.content
            return [
                "role": message.role == .assistant ? "assistant" : "user",
                "content": [["type": "input_text", "text": content]],
            ]
        }
    }

    private static func object(_ json: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }
}
