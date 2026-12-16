import Foundation

/// How foggy one lead's context is, read from its own local transcript: the
/// number of compactions the harness recorded and the latest input/context
/// size it reported. Nothing here blocks a prompt or raises an alert; the
/// header shows a quiet tag and the user decides.
struct HolySessionFreshnessReading: Equatable, Sendable {
    enum Level: Equatable, Sendable {
        /// Below every threshold: nothing is shown.
        case clear
        /// One compaction, or a context at or above the haze threshold.
        case haze
        /// Two or more compactions: the amber `fog` tag.
        case fog
    }

    var compactions: Int
    /// Latest input + cached context the harness reported for one request.
    var contextTokens: Int?

    var level: Level {
        if compactions >= HolySessionFreshnessPolicy.fogCompactions { return .fog }
        if compactions >= 1 { return .haze }
        if let contextTokens, contextTokens >= HolySessionFreshnessPolicy.hazeContextTokens { return .haze }
        return .clear
    }

    /// The header tag, or nil while the lead is clear.
    var tagText: String? {
        switch level {
        case .clear:
            return nil
        case .fog:
            return "fog · \(compactions)x compact"
        case .haze:
            if compactions >= 1 { return "\(compactions)x compact" }
            return contextTokens.map { "\(Self.thousands($0)) ctx" }
        }
    }

    /// Hover text with the measured facts behind the tag.
    var detailText: String {
        let compacted = compactions == 1 ? "1 compaction" : "\(compactions) compactions"
        let context = contextTokens.map { "latest context \(Self.thousands($0)) tokens" } ?? "no context size reported yet"
        return "\(compacted) in this conversation; \(context). Fresh Lead starts a clean conversation in this slot."
    }

    static func thousands(_ tokens: Int) -> String {
        tokens >= 1_000 ? "\(tokens / 1_000)K" : "\(tokens)"
    }
}

/// Show no freshness tag below 320K context tokens without compaction. Show a quiet tag at
/// 320K or one compaction and an amber tag at two compactions.
enum HolySessionFreshnessPolicy {
    /// Context-token threshold for the quiet freshness tag.
    static let hazeContextTokens = 320_000
    /// Compaction-count threshold for the amber freshness tag.
    static let fogCompactions = 2
}

/// One transcript read line by line, resumable from where it stopped. Only
/// rows carrying a marker are decoded; the substring prefilter keeps a large
/// transcript cheap to follow. Supported transcript markers:
/// - Claude Code: `{"type":"system","subtype":"compact_boundary",...}` and
///   assistant `message.usage` (input + cache creation + cache read).
/// - Codex: a top-level `{"type":"compacted",...}` row and `event_msg`
///   `token_count` rows (`info.last_token_usage.input_tokens`).
/// - Antigravity: `CHECKPOINT` rows ("# Resuming from a compaction", all 67
///   on disk) and `PLANNER_RESPONSE` `input_tokens` + `cache_read_tokens`.
///   `CONTEXT_SUMMARY` is accepted as the same marker.
struct HolyTranscriptFreshnessScanner: Equatable, Sendable {
    let runtime: HolySessionRuntime
    private(set) var offset: UInt64 = 0
    private(set) var reading = HolySessionFreshnessReading(compactions: 0, contextTokens: nil)
    private var partialLine = Data()

    init(runtime: HolySessionRuntime) {
        self.runtime = runtime
    }

    /// Bytes appended to the transcript since `offset`. A trailing line
    /// without its newline waits for the next read.
    mutating func consume(_ data: Data) {
        offset += UInt64(data.count)
        var buffer = partialLine
        buffer.append(data)
        var start = buffer.startIndex
        while let newline = buffer[start...].firstIndex(of: 10) {
            ingest(buffer[start ..< newline])
            start = buffer.index(after: newline)
        }
        partialLine = Data(buffer[start...])
    }

    private static let markers: [HolySessionRuntime: [Data]] = [
        .claude: ["compact_boundary", "\"usage\""].map { Data($0.utf8) },
        .codex: ["\"compacted\"", "token_count"].map { Data($0.utf8) },
        .antigravity: ["CHECKPOINT", "CONTEXT_SUMMARY", "input_tokens"].map { Data($0.utf8) },
    ]

    private mutating func ingest(_ line: Data) {
        guard let markers = Self.markers[runtime], markers.contains(where: { line.range(of: $0) != nil }),
              let row = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
        switch Self.observation(row, runtime: runtime) {
        case let .compaction(postTokens)?:
            reading.compactions += 1
            if let postTokens { reading.contextTokens = postTokens }
        case let .context(tokens)?:
            reading.contextTokens = tokens
        case nil:
            break
        }
    }

    enum Observation: Equatable {
        case compaction(postTokens: Int?)
        case context(tokens: Int)
    }

    static func observation(_ row: [String: Any], runtime: HolySessionRuntime) -> Observation? {
        let type = row["type"] as? String
        switch runtime {
        case .claude:
            if type == "system", row["subtype"] as? String == "compact_boundary" {
                let metadata = row["compactMetadata"] as? [String: Any]
                return .compaction(postTokens: metadata.flatMap { integer($0["postTokens"]) })
            }
            // Subagent rows report their own, separate context.
            guard type == "assistant", row["isSidechain"] as? Bool != true,
                  let usage = (row["message"] as? [String: Any])?["usage"] as? [String: Any] else { return nil }
            let parts = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"].compactMap { integer(usage[$0]) }
            return parts.isEmpty ? nil : .context(tokens: parts.reduce(0, +))
        case .codex:
            if type == "compacted" { return .compaction(postTokens: nil) }
            guard type == "event_msg", let payload = row["payload"] as? [String: Any],
                  payload["type"] as? String == "token_count",
                  let last = ((payload["info"] as? [String: Any])?["last_token_usage"]) as? [String: Any],
                  let input = integer(last["input_tokens"]) else { return nil }
            return .context(tokens: input)
        case .antigravity:
            if type == "CHECKPOINT" || type == "CONTEXT_SUMMARY" { return .compaction(postTokens: nil) }
            guard type == "PLANNER_RESPONSE", let input = integer(row["input_tokens"]) else { return nil }
            return .context(tokens: input + (integer(row["cache_read_tokens"]) ?? 0))
        default:
            return nil
        }
    }

    private static func integer(_ value: Any?) -> Int? {
        switch value {
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID():
            return number.intValue
        case let text as String:
            return Int(text.trimmingCharacters(in: .whitespaces))
        default:
            return nil
        }
    }
}

/// Follows each bound conversation's transcript off the main actor. The file
/// is resolved once per conversation and then read from its last offset, so a
/// turn-finish update costs only the bytes appended since the previous one.
actor HolySessionFreshnessReader {
    static let shared = HolySessionFreshnessReader()

    private struct Followed {
        let url: URL
        var fileNumber: UInt64?
        var scanner: HolyTranscriptFreshnessScanner
    }

    private var followed: [String: Followed] = [:]
    private let resolve: @Sendable (HolySessionRuntime, String, URL) -> URL?

    init(resolve: @escaping @Sendable (HolySessionRuntime, String, URL) -> URL? = { runtime, id, home in
        HolyArchivedModelSeed.transcriptFile(runtime: runtime, id: id, home: home)
    }) {
        self.resolve = resolve
    }

    /// I/O granularity for following a transcript; every appended byte is
    /// still read. 1 MiB matches the model seed's single tail read.
    static let readChunkBytes = HolyArchivedModelSeed.maximumReadBytes

    func read(runtime: HolySessionRuntime, conversationID: String, home: URL) -> HolySessionFreshnessReading? {
        guard [.claude, .codex, .antigravity].contains(runtime),
              HolyRestoreCommandBuilder.isSafeProviderSessionID(conversationID) else { return nil }
        let key = "\(runtime.rawValue)|\(conversationID)"
        var entry: Followed
        if let known = followed[key] {
            entry = known
        } else {
            guard let url = resolve(runtime, conversationID, home) else { return nil }
            entry = Followed(url: url, fileNumber: nil, scanner: .init(runtime: runtime))
        }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: entry.url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.uint64Value else {
            followed[key] = nil
            return nil
        }
        let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        // A replaced or truncated transcript is read again from its start.
        if fileNumber != entry.fileNumber || size < entry.scanner.offset {
            entry.fileNumber = fileNumber
            entry.scanner = .init(runtime: runtime)
        }
        if size > entry.scanner.offset, let handle = try? FileHandle(forReadingFrom: entry.url) {
            defer { try? handle.close() }
            if (try? handle.seek(toOffset: entry.scanner.offset)) != nil {
                while let chunk = try? handle.read(upToCount: Self.readChunkBytes), !chunk.isEmpty {
                    entry.scanner.consume(chunk)
                }
            }
        }
        followed[key] = entry
        return entry.scanner.reading
    }

    func forget(runtime: HolySessionRuntime, conversationID: String) {
        followed["\(runtime.rawValue)|\(conversationID)"] = nil
    }
}
