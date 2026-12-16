import Foundation

/// One spelling for model IDs, status-line display names, and archived models.
enum HolyModelShorthand {
    private static let efforts = "none|minimal|low|medium|high|xhigh|max|ultra"

    static func label(_ model: String, qualifier: String? = nil) -> String? {
        var name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 256,
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !["<synthetic>", "model unavailable", "model unknown", "unknown"].contains(name.lowercased()) else { return nil }
        let suffix = #"(?i)(?:\s*·\s*|\s*\(\s*|[- ])("# + efforts + #")\)?$"#
        var embeddedEffort: String?
        if let match = captures(name, pattern: suffix) {
            embeddedEffort = match[1].lowercased()
            name = String(name.dropLast(match[0].count)).trimmingCharacters(in: .whitespaces)
        }
        guard !name.isEmpty else { return nil }
        let explicitEffort = qualifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let effort = explicitEffort?.isEmpty == false ? explicitEffort : embeddedEffort
        name = name.replacingOccurrences(of: #"(?i)^claude[- ]"#, with: "", options: .regularExpression)
        name = name.replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression)
        if let parts = captures(name, pattern: #"(?i)^(fable|opus|sonnet|haiku)[ -]+(\d+(?:[. -]\d+)*)$"#) {
            let version = parts[2].replacingOccurrences(of: #"[ -]"#, with: ".", options: .regularExpression)
            name = "\(parts[1].capitalized) \(version)"
        } else if let parts = captures(name, pattern: #"(?i)^gpt[- ](\d+(?:\.\d+)*)(.*)$"#) {
            name = "GPT-\(parts[1])" + words(parts[2]).map { " \($0)" }.joined()
        } else if let parts = captures(name, pattern: #"(?i)^(o[1-9][0-9]*)(.*)$"#) {
            name = parts[1].lowercased() + words(parts[2]).map { " \($0)" }.joined()
        } else if name.lowercased().hasPrefix("gemini") || name.lowercased().hasPrefix("codex-") {
            name = words(name).joined(separator: " ")
        }
        return [name, effort].compactMap { $0 }.joined(separator: " · ")
    }

    private static func words(_ value: String) -> [String] {
        value.split(whereSeparator: { $0 == "-" || $0.isWhitespace }).map { $0.capitalized }
    }

    private static func captures(_ value: String, pattern: String) -> [String]? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: value).map { String(value[$0]) } ?? ""
        }
    }
}
