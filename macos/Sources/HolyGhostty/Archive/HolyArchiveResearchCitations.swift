import Foundation

/// Search hits are candidates, not citations. Only sessions actually mentioned
/// by an answer get links; a shared short prefix must never select a random hit.
enum HolyArchiveResearchCitations {
    private static let tokens = try? NSRegularExpression(pattern: "[A-Za-z0-9_-]+")

    static func mentionedIDs(
        in text: String, candidates: [String], labels: [String: Set<String>] = [:]
    ) -> [String] {
        guard !text.hasPrefix(HolyArchiveResearchAgent.failurePrefix) else { return [] }
        let ids = Set(candidates)
        let fullIDs = Dictionary(grouping: ids, by: { $0.lowercased() })
        let shortIDs = Dictionary(grouping: ids, by: { String($0.prefix(8)).lowercased() })
        let source = text as NSString
        var positions: [String: Int] = [:]
        for match in tokens?.matches(in: text, range: NSRange(location: 0, length: source.length)) ?? [] {
            let token = source.substring(with: match.range).lowercased()
            guard let matches = fullIDs[token] ?? shortIDs[token], matches.count == 1,
                  let id = matches.first else { continue }
            positions[id] = min(positions[id] ?? Int.max, match.range.location)
        }
        for (label, matches) in labels where matches.count == 1 {
            guard let id = matches.first, ids.contains(id) else { continue }
            let range = source.range(of: label, options: .caseInsensitive)
            if range.location != NSNotFound {
                positions[id] = min(positions[id] ?? Int.max, range.location)
            }
        }
        return positions.keys.sorted {
            let left = positions[$0] ?? Int.max
            let right = positions[$1] ?? Int.max
            return left == right ? $0 < $1 : left < right
        }
    }

    /// Clean up old cumulative reference lists on load, without changing stored
    /// evidence or parsing tool payloads again on every SwiftUI render.
    static func displayMessages(_ messages: [HolyArchiveResearchMessage]) -> [HolyArchiveResearchMessage] {
        var labels: [String: Set<String>] = [:]
        return messages.map { message in
            if let output = message.toolOutputJSON { collectLabels(fromJSON: output, into: &labels) }
            guard message.role == .assistant, message.toolCallJSON == nil else { return message }
            return .init(
                id: message.id, chatID: message.chatID, sequence: message.sequence, role: message.role,
                content: message.content, toolCallJSON: nil, toolOutputJSON: message.toolOutputJSON,
                citedSessionIDs: mentionedIDs(in: message.content, candidates: message.citedSessionIDs, labels: labels),
                createdAt: message.createdAt
            )
        }
    }

    static func collectLabels(fromJSON json: String, into labels: inout [String: Set<String>]) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) else { return }
        func walk(_ value: Any) {
            if let dictionary = value as? [String: Any] {
                if let id = dictionary["session_id"] as? String,
                   let label = dictionary["citation_label"] as? String {
                    labels[label.lowercased(), default: []].insert(id)
                }
                for child in dictionary.values { walk(child) }
            } else if let array = value as? [Any] {
                for child in array { walk(child) }
            }
        }
        walk(object)
    }
}
