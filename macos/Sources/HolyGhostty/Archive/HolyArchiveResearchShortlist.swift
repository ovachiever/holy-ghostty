import Foundation

/// The composer's model menu: the newest member of every top-tier family each
/// lab currently serves, computed from the live catalogs on every open so the
/// list follows the labs without a Holy release (Erik, 2026-10-28: "in a year
/// from now if we're on gpt-8 it lists that").
enum HolyArchiveResearchShortlist {
    struct Group: Equatable, Sendable {
        let provider: HolyArchiveResearchProvider
        let models: [HolyArchiveResearchModelOption]
    }

    static func groups(
        openAI: [HolyArchiveResearchModelOption],
        anthropic: [HolyArchiveResearchModelOption],
        now: Date = .now
    ) -> [Group] {
        [
            Group(provider: .anthropic, models: latestAnthropic(anthropic, now: now)),
            Group(provider: .openai, models: latestOpenAI(openAI, now: now)),
        ].filter { !$0.models.isEmpty }
    }

    // MARK: Anthropic

    /// Anthropic names the family (`line`) and the lifecycle on every row.
    /// Haiku is the small tier and stays out. One entry per family: the
    /// highest version, an undated alias ahead of a dated snapshot. Families
    /// rank by tier where the tier is known, newest first otherwise.
    static let excludedAnthropicFamilies: Set<String> = ["haiku"]
    static let anthropicTierOrder = ["mythos", "fable", "opus", "sonnet"]

    static func latestAnthropic(_ options: [HolyArchiveResearchModelOption], now: Date = .now) -> [HolyArchiveResearchModelOption] {
        var best: [String: HolyArchiveResearchModelOption] = [:]
        for option in options {
            if let lifecycle = option.lifecycle, lifecycle != "active" { continue }
            if let deprecated = option.deprecatedAt, deprecated <= now { continue }
            let family = anthropicFamily(of: option)
            guard !family.isEmpty, !excludedAnthropicFamilies.contains(family) else { continue }
            if let current = best[family], !outranks(option, current) { continue }
            best[family] = option
        }
        return best.sorted { lhs, rhs in
            let left = anthropicTierOrder.firstIndex(of: lhs.key) ?? anthropicTierOrder.count
            let right = anthropicTierOrder.firstIndex(of: rhs.key) ?? anthropicTierOrder.count
            if left != right { return left < right }
            if let order = newer(lhs.value, rhs.value) { return order }
            return lhs.key < rhs.key
        }.map(\.value)
    }

    /// The catalog's `line` when present; otherwise the one word in the id that
    /// is neither `claude`, a version number, nor a date.
    static func anthropicFamily(of option: HolyArchiveResearchModelOption) -> String {
        if let line = option.line?.lowercased(), !line.isEmpty { return line }
        return option.id.lowercased().split(separator: "-")
            .map(String.init)
            .first { $0 != "claude" && $0 != "latest" && Int($0) == nil } ?? ""
    }

    // MARK: OpenAI

    /// OpenAI's catalog is flat, so the family is read off the id:
    /// `gpt-<version>[-<codename>…][-<date>]`. Only the GPT line at its highest
    /// major version qualifies; small, coding, audio, image, search, realtime
    /// and chat-alias variants stay out; a dated snapshot yields to its alias.
    static let excludedOpenAITokens: Set<String> = [
        "mini", "nano", "codex", "chat", "latest", "realtime", "audio", "transcribe", "translate",
        "tts", "whisper", "search", "image", "instruct", "live", "api", "diarize", "embedding", "moderation",
    ]

    struct ParsedOpenAI: Equatable {
        let option: HolyArchiveResearchModelOption
        let version: [Int]
        let family: String
        let dated: Bool
        var major: Int { version.first ?? 0 }
    }

    static func latestOpenAI(_ options: [HolyArchiveResearchModelOption], now: Date = .now) -> [HolyArchiveResearchModelOption] {
        let parsed = options.compactMap { option -> ParsedOpenAI? in
            if let shutdown = option.shutdownDate, shutdown <= now { return nil }
            return parseOpenAI(option)
        }
        guard let topMajor = parsed.map(\.major).max() else { return [] }
        var best: [String: ParsedOpenAI] = [:]
        for candidate in parsed where candidate.major == topMajor {
            guard let current = best[candidate.family] else { best[candidate.family] = candidate; continue }
            if current.dated != candidate.dated {
                if current.dated { best[candidate.family] = candidate }
            } else if newer(candidate.option, current.option) == true {
                best[candidate.family] = candidate
            }
        }
        return best.values.sorted { lhs, rhs in
            if lhs.version != rhs.version { return rhs.version.lexicographicallyPrecedes(lhs.version) }
            if let order = newer(lhs.option, rhs.option) { return order }
            return lhs.option.id < rhs.option.id
        }.map(\.option)
    }

    static func parseOpenAI(_ option: HolyArchiveResearchModelOption) -> ParsedOpenAI? {
        let tokens = option.id.lowercased().split(separator: "-").map(String.init)
        guard tokens.count >= 2, tokens[0] == "gpt" else { return nil }
        let version = tokens[1].split(separator: ".").map(String.init)
        guard !version.isEmpty, version.allSatisfy({ Int($0) != nil }) else { return nil }
        var variant: [String] = []
        var dated = false
        for token in tokens.dropFirst(2) {
            if Int(token) != nil { dated = true; continue }
            guard !dated else { return nil }
            if excludedOpenAITokens.contains(token) { return nil }
            variant.append(token)
        }
        return ParsedOpenAI(
            option: option,
            version: version.compactMap(Int.init),
            family: (["gpt", tokens[1]] + variant).joined(separator: "-"),
            dated: dated
        )
    }

    // MARK: Shared

    /// Version numbers in an id, dates excluded: `claude-opus-4-5-20251101` → [4, 5].
    static func versionNumbers(in id: String) -> [Int] {
        id.split(whereSeparator: { $0 == "-" || $0 == "." })
            .compactMap { token -> Int? in
                guard token.count < 8, let value = Int(token) else { return nil }
                return value
            }
    }

    static func isDatedSnapshot(_ id: String) -> Bool {
        id.split(separator: "-").contains { $0.count >= 8 && Int($0) != nil }
    }

    /// Higher version first; at equal version an alias beats a snapshot;
    /// then the newer row.
    static func outranks(_ candidate: HolyArchiveResearchModelOption, _ current: HolyArchiveResearchModelOption) -> Bool {
        let left = versionNumbers(in: candidate.id), right = versionNumbers(in: current.id)
        if left != right { return right.lexicographicallyPrecedes(left) }
        let candidateDated = isDatedSnapshot(candidate.id), currentDated = isDatedSnapshot(current.id)
        if candidateDated != currentDated { return currentDated }
        return newer(candidate, current) == true
    }

    /// True when `lhs` was created after `rhs`; nil when either date is unknown or they tie.
    static func newer(_ lhs: HolyArchiveResearchModelOption, _ rhs: HolyArchiveResearchModelOption) -> Bool? {
        guard let left = lhs.createdAt, let right = rhs.createdAt, left != right else { return nil }
        return left > right
    }
}
