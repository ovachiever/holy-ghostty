import Foundation

/// Model observations have their own freshness, independent of lifecycle and
/// conversation identity. A hidden pane's cached screen is never a new report.
struct HolySessionModelEvidence: Equatable {
    private(set) var selection: HolySessionModelSelection?
    private(set) var hasLiveSource = false
    private(set) var lastFooterOverrideMilliseconds: Int64?
    private var nativeOwner: String?
    private var lastFooterLabel: String?
    private var lastPaneLabel: String?

    mutating func receiveNative(_ value: HolySessionModelSelection?, metadata: HolyHarnessMetadata?) {
        hasLiveSource = true
        let changedOwner = nativeOwner != nil && metadata?.owner != nil && metadata?.owner != nativeOwner
        if metadata?.source == "gemini", metadata?.modelObservedAtMilliseconds == nil, let value {
            // The adapter can publish a new pane value before its next hook.
            // Admit a changed register through the same unclocked observation
            // rule used by discovery, retaining a repeated pre-footer value.
            receivePaneLabel(value.modelName, source: "gemini", runtime: .antigravity)
        }
        if !changedOwner, let stamp = lastFooterOverrideMilliseconds,
           let metadata, !metadata.ended, metadata.observedAtMilliseconds <= stamp { return }
        if metadata?.source == "gemini", let value { lastPaneLabel = value.shorthand }
        nativeOwner = metadata?.owner ?? nativeOwner
        if changedOwner || metadata?.ended == true {
            lastFooterLabel = nil
        }
        lastFooterOverrideMilliseconds = nil
        selection = value?.shorthand == nil ? nil : value
    }

    mutating func receivePaneLabel(_ label: String?, source: String?, runtime: HolySessionRuntime) {
        guard runtime == .antigravity, source == "gemini", let label,
              let shorthand = HolyModelShorthand.label(label) else { return }
        hasLiveSource = true
        let previous = lastPaneLabel
        lastPaneLabel = shorthand
        // The register has no clock. A repeated pre-/model value cannot undo
        // the footer, including the first discovery after an unvisited pane.
        if lastFooterOverrideMilliseconds != nil, previous == nil || previous == shorthand { return }
        guard previous != shorthand || selection == nil || selection?.source == .archivedSeed else { return }
        selection = .init(runtime: .antigravity, modelName: label, provider: "Google",
                          qualifier: nil, source: .tmuxGeminiLabel)
    }

    mutating func receiveFooter(_ value: HolySessionModelSelection, at now: Date) {
        guard let label = value.shorthand else { return }
        hasLiveSource = true
        guard lastFooterLabel != label else { return }
        lastFooterLabel = label
        // Equal live evidence still promotes a disk seed out of seed status.
        guard selection?.shorthand != label || selection?.source == .archivedSeed else { return }
        selection = value
        lastFooterOverrideMilliseconds = Int64(now.timeIntervalSince1970 * 1_000)
    }

    mutating func receiveSeed(_ value: HolySessionModelSelection) {
        guard !hasLiveSource, selection == nil, value.source == .archivedSeed, value.shorthand != nil else { return }
        selection = value
    }
}

/// Best-effort seed of one verified local conversation. Both discovery and
/// reads are bounded; no archive indexing or transcript work runs on the UI.
enum HolyArchivedModelSeed {
    static let maximumReadBytes = 1_048_576
    static let maximumEntries = 8_192

    static func read(runtime: HolySessionRuntime, conversationID: String, home: URL) -> HolySessionModelSelection? {
        guard conversationID.range(of: #"\A[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil,
              let url = file(runtime: runtime, id: conversationID, home: home),
              let kind = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              kind.isRegularFile == true, kind.isSymbolicLink != true,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        if runtime == .codex {
            guard (try? handle.seek(toOffset: 0)) != nil,
                  let header = try? handle.read(upToCount: 65_536),
                  let firstLine = header.split(separator: 10).first,
                  let row = (try? JSONSerialization.jsonObject(with: Data(firstLine))) as? [String: Any],
                  row["type"] as? String == "session_meta",
                  (row["payload"] as? [String: Any])?["id"] as? String == conversationID else { return nil }
        }
        let offset = size > UInt64(maximumReadBytes) ? size - UInt64(maximumReadBytes) : 0
        guard (try? handle.seek(toOffset: offset)) != nil,
              var data = try? handle.read(upToCount: maximumReadBytes) else { return nil }
        if offset > 0 {
            guard let newline = data.firstIndex(of: 10) else { return nil }
            data = data.suffix(from: data.index(after: newline))
        }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return selection(lines: text.components(separatedBy: .newlines), runtime: runtime, conversationID: conversationID)
    }

    static func selection(lines: [String], runtime: HolySessionRuntime, conversationID: String) -> HolySessionModelSelection? {
        for line in lines.reversed() {
            guard let data = line.data(using: .utf8),
                  let row = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            let message = row["message"] as? [String: Any] ?? [:]
            let payload = row["payload"] as? [String: Any] ?? [:]
            let details: [String: Any]
            switch runtime {
            case .claude:
                guard row["sessionId"] as? String == conversationID, row["type"] as? String == "assistant" else { continue }
                details = message
            case .codex:
                guard row["type"] as? String == "turn_context" else { continue }
                details = payload
            case .antigravity:
                // Native transcript metadata only, never text inside a turn.
                guard row["type"] as? String == "PLANNER_RESPONSE" else { continue }
                details = row
            default: return nil
            }
            guard let model = (details["model"] as? String ?? details["modelName"] as? String),
                  HolyModelShorthand.label(model) != nil else { continue }
            let effort = details["effort"] as? String ?? details["reasoning_effort"] as? String
                ?? (details["reasoning"] as? [String: Any])?["effort"] as? String
            return .init(runtime: runtime, modelName: model, provider: nil, qualifier: effort, source: .archivedSeed)
        }
        return nil
    }

    /// The one verified local transcript of a conversation, shared with the
    /// freshness reader. Nil when it is missing or ambiguous.
    static func transcriptFile(runtime: HolySessionRuntime, id: String, home: URL) -> URL? {
        file(runtime: runtime, id: id, home: home)
    }

    private static func file(runtime: HolySessionRuntime, id: String, home: URL) -> URL? {
        if runtime == .antigravity {
            return home.appendingPathComponent(".gemini/antigravity-cli/brain/\(id)/.system_generated/logs/transcript.jsonl")
        }
        let root: URL
        switch runtime {
        case .claude: root = home.appendingPathComponent(".claude/projects")
        case .codex: root = home.appendingPathComponent(".codex/sessions")
        default: return nil
        }
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                                        options: [.skipsHiddenFiles]) else { return nil }
        var candidates: [URL] = []
        for (index, item) in files.enumerated() {
            guard index < maximumEntries else { return nil }
            guard let url = item as? URL else { continue }
            if files.level > (runtime == .claude ? 2 : 4) { files.skipDescendants(); continue }
            guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true else { continue }
            let name = url.lastPathComponent
            let matches = runtime == .claude ? name == "\(id).jsonl" : (name == "\(id).jsonl" || name.hasSuffix("-\(id).jsonl"))
            if matches { candidates.append(url) }
            if candidates.count > 1 { return nil }
        }
        return candidates.count == 1 ? candidates[0] : nil
    }
}
