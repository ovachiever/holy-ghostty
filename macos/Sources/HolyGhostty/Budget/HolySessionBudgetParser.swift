import Foundation

enum HolySessionBudgetParser {
    // CLI counters abbreviate decimal thousands/millions. A boundary prevents
    // malformed values (1,2 or 1.2.3) from being accepted as smaller integers.
    private static let tokenCount = #"(?<![0-9.,A-Za-z+-])((?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?[kKmM]?)(?![0-9.,A-Za-z])"#
    static func updatedTelemetry(
        from preview: String,
        current: HolySessionBudgetTelemetry
    ) -> HolySessionBudgetTelemetry? {
        let lines = preview
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !lines.isEmpty else { return nil }

        var parsedInputTokens: Int?
        var parsedOutputTokens: Int?
        var parsedTotalTokens: Int?
        var parsedCostUSD: Double?
        var evidence: String?

        for line in lines.reversed() {
            if parsedInputTokens == nil {
                parsedInputTokens = firstIntMatch(
                    in: line,
                    patterns: [
                        #"\b(?:input|prompt)\s+tokens?[ \t:=]+"# + tokenCount,
                        tokenCount + #"\s+(?:input|prompt)\s+tokens?\b"#,
                    ]
                )
            }

            if parsedOutputTokens == nil {
                parsedOutputTokens = firstIntMatch(
                    in: line,
                    patterns: [
                        #"\b(?:output|completion)\s+tokens?[ \t:=]+"# + tokenCount,
                        tokenCount + #"\s+(?:output|completion)\s+tokens?\b"#,
                    ]
                )
            }

            if parsedTotalTokens == nil {
                parsedTotalTokens = firstIntMatch(
                    in: line,
                    patterns: [
                        #"\btotal\s+tokens?[ \t:=]+"# + tokenCount,
                        tokenCount + #"\s+total\s+tokens?\b"#,
                        #"(?:^|[·|])\s*tokens?[ \t:=]+"# + tokenCount,
                    ]
                )
            }

            if parsedCostUSD == nil {
                parsedCostUSD = firstDoubleMatch(
                    in: line,
                    patterns: [
                        #"(?:total\s+)?cost\D+\$?([0-9]+(?:,[0-9]{3})*(?:\.[0-9]+)?)"#,
                        #"\$([0-9]+(?:,[0-9]{3})*(?:\.[0-9]+)?)"#,
                    ]
                )
            }

            if evidence == nil,
               parsedInputTokens != nil || parsedOutputTokens != nil || parsedTotalTokens != nil || parsedCostUSD != nil {
                evidence = line
            }
        }

        guard parsedInputTokens != nil || parsedOutputTokens != nil || parsedTotalTokens != nil || parsedCostUSD != nil else {
            return nil
        }
        let combined = (parsedInputTokens ?? current.inputTokens ?? 0)
            .addingReportingOverflow(parsedOutputTokens ?? current.outputTokens ?? 0)
        guard !combined.overflow else { return nil }

        var next = current
        next.inputTokens = parsedInputTokens ?? current.inputTokens
        next.outputTokens = parsedOutputTokens ?? current.outputTokens
        next.totalTokens = parsedTotalTokens
            ?? {
                if parsedInputTokens != nil || parsedOutputTokens != nil {
                    return combined.partialValue
                }
                return current.totalTokens
            }()
        next.estimatedCostUSD = parsedCostUSD ?? current.estimatedCostUSD
        next.evidence = evidence ?? current.evidence

        if next != current {
            next.lastUpdatedAt = .now
            return next
        }

        return nil
    }

    private static func firstIntMatch(in text: String, patterns: [String]) -> Int? {
        for pattern in patterns {
            if let value = firstMatch(in: text, pattern: pattern) {
                var number = value.replacingOccurrences(of: ",", with: "").lowercased()
                let multiplier: Double
                if number.hasSuffix("k") { multiplier = 1_000; number.removeLast() }
                else if number.hasSuffix("m") { multiplier = 1_000_000; number.removeLast() }
                else { return Int(number) }
                guard let count = Double(number), count.isFinite else { return nil }
                return Int(exactly: count * multiplier)
            }
        }
        return nil
    }

    private static func firstDoubleMatch(in text: String, patterns: [String]) -> Double? {
        for pattern in patterns {
            if let value = firstMatch(in: text, pattern: pattern) {
                return Double(value.replacingOccurrences(of: ",", with: ""))
            }
        }
        return nil
    }

    private static func firstMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }

        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let valueRange = Range(match.range(at: 1), in: text) else {
            return nil
        }

        return String(text[valueRange])
    }
}
