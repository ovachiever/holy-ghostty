import CryptoKit
import Foundation
import SQLite3

struct HolyArchiveProviderRegistry: Sendable {
    let providers: [any HolyArchiveProviding]

    init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        providers = [
            HolyClaudeArchiveProvider(homeDirectory: homeDirectory),
            HolyCodexArchiveProvider(homeDirectory: homeDirectory),
            HolyAntigravityArchiveProvider(homeDirectory: homeDirectory),
            HolyDroidArchiveProvider(homeDirectory: homeDirectory),
            HolyCursorArchiveProvider(homeDirectory: homeDirectory),
            HolyAmpArchiveProvider(homeDirectory: homeDirectory),
            HolyOpenCodeArchiveProvider(homeDirectory: homeDirectory),
            HolyShoggothArchiveProvider(homeDirectory: homeDirectory),
        ]
    }

    init(providers: [any HolyArchiveProviding]) {
        self.providers = providers
    }

    func provider(for harness: HolyArchiveHarness) -> (any HolyArchiveProviding)? {
        providers.first { $0.harness == harness }
    }

    var availableProviders: [any HolyArchiveProviding] {
        providers.filter(\.isAvailable)
    }
}

/// A project label is derived only from provider evidence about where the
/// session ran. Harness stores are archives, not projects, and `/` carries no
/// useful identity. Keeping the path and label in one value prevents search,
/// grouping, and presentation from disagreeing about the same session.
struct HolyArchiveProjectIdentity: Equatable, Sendable {
    static let missingName = "(no project)"

    let path: String?
    let name: String

    init(candidatePath: String?, homeDirectory: URL) {
        guard let raw = candidatePath?.holyArchiveNilIfBlank,
              raw.hasPrefix("/")
        else {
            path = nil
            name = Self.missingName
            return
        }

        let resolved = URL(fileURLWithPath: raw).standardizedFileURL.path
        guard resolved != "/", !Self.isHarnessStorage(resolved, homeDirectory: homeDirectory) else {
            path = nil
            name = Self.missingName
            return
        }

        path = resolved
        name = URL(fileURLWithPath: resolved).lastPathComponent.holyArchiveNilIfBlank
            ?? Self.missingName
    }

    private static func isHarnessStorage(_ path: String, homeDirectory: URL) -> Bool {
        let home = homeDirectory.standardizedFileURL.path
        guard path.hasPrefix(home + "/") else { return false }

        let relative = String(path.dropFirst(home.count + 1))
        let components = relative.split(separator: "/").map(String.init)
        guard let first = components.first else { return true }
        if first == ".codex" || first == ".claude" || first.hasPrefix(".claude-")
            || first == ".factory" || first == ".gemini" || first == ".amp" || first == ".cursor" {
            return true
        }
        if components.starts(with: [".cache", "opensession"])
            || components.starts(with: [".config", "amp"])
            || components.starts(with: [".local", "share", "amp"])
            || components.starts(with: [".local", "share", "opencode"])
            || components.starts(with: [".local", "share", "holy-shoggoth"])
            || components.starts(with: ["Library", "Application Support", "Cursor"])
            || components.starts(with: ["Documents", "Codex"]) {
            return true
        }
        return false
    }
}

// MARK: - Amp

struct HolyAmpArchiveProvider: HolyArchiveProviding {
    let harness = HolyArchiveHarness.amp
    let homeDirectory: URL

    var sessionsDirectory: URL {
        homeDirectory.appendingPathComponent(".local/share/amp/threads", isDirectory: true)
    }

    func discoverSessionFiles() throws -> [URL] {
        try HolyArchiveFiles.files(in: sessionsDirectory, extension: "json").filter {
            let values = try $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values.isRegularFile == true && values.isSymbolicLink != true
                && Self.validID($0.deletingPathExtension().lastPathComponent)
        }.sorted { $0.path < $1.path }
    }

    func discoverSessionFiles(forProjectPath projectPath: String) throws -> [URL]? {
        let target = HolyArchiveFilePath.canonical(URL(fileURLWithPath: projectPath))
        return try discoverSessionFiles().filter { url in
            let object = try HolyArchiveJSON.object(at: url)
            guard let path = projectIdentity(object).path else { return false }
            return HolyArchiveFilePath.canonical(URL(fileURLWithPath: path)) == target
        }
    }

    func parseSession(at url: URL) throws -> (HolyArchiveSession, [HolyArchiveMessage])? {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        let object = try HolyArchiveJSON.object(at: url)
        guard let id = object.string("id"), Self.validID(id),
              id == url.deletingPathExtension().lastPathComponent else { return nil }
        let fileMTime = try modificationDate(for: url)
        var messages: [HolyArchiveMessage] = []
        var tools: [String] = []
        var model = object.string("model")
        var timestamps: [Date] = []
        for row in object["messages"] as? [[String: Any]] ?? [] {
            let timestamp = HolyArchiveDate.parse(row.dictionary("meta")?["sentAt"] ?? row["timestamp"])
            if let timestamp { timestamps.append(timestamp) }
            model = row.dictionary("usage")?.string("model") ?? model
            let role = HolyArchiveJSON.role(row.string("role"))
            guard role == .user || role == .assistant else { continue }
            let blocks = row["content"] as? [[String: Any]] ?? []
            for block in blocks where block.string("type") == "tool_use" {
                if let name = block.string("name"), !tools.contains(name) { tools.append(name) }
            }
            for call in row["toolCalls"] as? [[String: Any]] ?? [] {
                if let name = call.string("name"), !tools.contains(name) { tools.append(name) }
            }
            let content = HolyArchiveJSON.messageContent(row["content"], includeToolResults: false)
            guard !content.isEmpty else { continue }
            messages.append(.init(id: "\(id)_\(messages.count)", sessionID: id, role: role,
                                  content: content, timestamp: timestamp, sequence: messages.count))
        }
        let project = projectIdentity(object)
        let firstPrompt = HolyArchiveText.firstRealPrompt(in: messages)
        let lastResponse = HolyArchiveText.lastRealResponse(in: messages)
        let parent = object.string("mainThreadID").flatMap { $0 != id && Self.validID($0) ? $0 : nil }
        let agentMode = object.string("agentMode")
        var session = HolyArchiveSession(
            id: id, harness: harness, rawPath: url.path, projectPath: project.path, projectName: project.name,
            title: object.string("title")?.holyArchiveNilIfBlank ?? HolyArchiveText.preview(firstPrompt, limit: 80),
            firstPrompt: firstPrompt, lastPrompt: HolyArchiveText.lastRealPrompt(in: messages), lastResponse: lastResponse,
            createdAt: HolyArchiveDate.parse(object["created"]) ?? timestamps.min() ?? fileMTime,
            modifiedAt: max(fileMTime, timestamps.max() ?? fileMTime),
            isChild: parent != nil, childType: parent == nil ? nil : "subthread", parentID: parent,
            model: model ?? agentMode, toolCalls: tools, tokensUsed: Self.tokens(object.dictionary("usageLedger")),
            summary: nil, contentHash: HolyArchiveContentHash.make(firstPrompt: firstPrompt, lastResponse: lastResponse),
            extra: agentMode.map { ["agent_mode": $0] } ?? [:], resumeCommand: nil,
            messageCount: messages.count, turnCount: messages.filter { $0.role == .user }.count,
            fileMTime: fileMTime, indexedAt: .now, autoTags: []
        )
        session.resumeCommand = resumeCommand(for: session)
        return (session, messages)
    }

    func resumeCommand(for session: HolyArchiveSession) -> String? {
        guard Self.validID(session.id) else { return nil }
        return "amp --no-ide threads continue \(session.id)"
    }

    private static func validID(_ id: String) -> Bool {
        id.hasPrefix("T-") && UUID(uuidString: String(id.dropFirst(2))) != nil
    }

    private func projectIdentity(_ object: [String: Any]) -> HolyArchiveProjectIdentity {
        let initial = object.dictionary("env")?.dictionary("initial") ?? [:]
        var candidates = [initial.string("cwd"), initial.string("workspaceUri")].compactMap { $0 }
        for key in ["trees", "workspaceFolders"] {
            for entry in initial[key] as? [Any] ?? [] {
                if let value = entry as? String { candidates.append(value) }
                if let value = entry as? [String: Any], let uri = value.string("uri") { candidates.append(uri) }
            }
        }
        for raw in candidates {
            let path: String
            if raw.hasPrefix("/") { path = raw }
            else if let url = URL(string: raw), url.isFileURL,
                    url.host == nil || url.host == "" || url.host == "localhost" { path = url.path }
            else { continue }
            let identity = HolyArchiveProjectIdentity(candidatePath: path, homeDirectory: homeDirectory)
            if identity.path != nil { return identity }
        }
        return .init(candidatePath: nil, homeDirectory: homeDirectory)
    }

    private static func tokens(_ ledger: [String: Any]?) -> Int? {
        guard let events = ledger?["events"] as? [[String: Any]] else { return nil }
        var total = 0
        var found = false
        for event in events {
            guard let tokens = event.dictionary("tokens") else { continue }
            for key in ["input", "output"] {
                guard let value = tokens[key] as? NSNumber,
                      CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite,
                      value.doubleValue >= 0, value.doubleValue < Double(Int.max),
                      value.doubleValue.rounded(.towardZero) == value.doubleValue else { continue }
                let sum = total.addingReportingOverflow(value.intValue)
                guard !sum.overflow else { return nil }
                total = sum.partialValue
                found = true
            }
        }
        return found ? total : nil
    }
}

// MARK: - Holy Shoggoth

struct HolyShoggothArchiveProvider: HolyArchiveProviding {
    let harness = HolyArchiveHarness.shoggoth
    let homeDirectory: URL

    var sessionsDirectory: URL {
        homeDirectory.appendingPathComponent(".local/share/holy-shoggoth/sessions", isDirectory: true)
    }

    func discoverSessionFiles() throws -> [URL] {
        try HolyArchiveFiles.files(in: sessionsDirectory, extension: "jsonl").filter {
            let values = try $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values.isRegularFile == true && values.isSymbolicLink != true
        }.sorted { $0.path < $1.path }
    }

    func parseSession(at url: URL) throws -> (HolyArchiveSession, [HolyArchiveMessage])? {
        // Do not silently discard a damaged head event and index the wrong branch.
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let rows = try text.split(separator: "\n").map { line in
            guard let row = HolyArchiveJSON.object(from: Data(line.utf8)) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return row
        }
        guard let header = rows.first,
              header.string("schema") == "holy-shoggoth-session/1",
              header.string("type") == "session_start",
              let sessionID = header.string("session_id"), UUID(uuidString: sessionID) != nil,
              url.deletingPathExtension().lastPathComponent == sessionID
        else { return nil }
        let turns = try activeTurns(rows)
        let messages = turns.enumerated().map { index, turn in
            HolyArchiveMessage(
                id: "\(sessionID):\(turn.string("turn_id") ?? String(index))",
                sessionID: sessionID,
                role: turn.string("role") == "shoggoth" ? .assistant
                    : turn.string("role") == "file" ? .tool : HolyArchiveJSON.role(turn.string("role")),
                content: annotatedContent(turn, header: header),
                timestamp: HolyArchiveDate.parse(turn["created_at"]),
                sequence: index
            )
        }
        let fileMTime = try modificationDate(for: url)
        let project = HolyArchiveProjectIdentity(candidatePath: header.string("cwd"), homeDirectory: homeDirectory)
        let prompts = turns.filter { $0.string("role") == "user" }.compactMap { $0.string("text") }
        let firstPrompt = prompts.first ?? ""
        let lastResponse = turns.last { $0.string("role") == "shoggoth" }?.string("text") ?? ""
        let current = turns.last ?? header
        let extra = ["frame", "backend", "model"].reduce(into: [String: String]()) { result, key in
            result[key] = current.string(key) ?? header.string(key)
        }
        let session = HolyArchiveSession(
            id: sessionID, harness: harness, rawPath: url.path,
            projectPath: project.path, projectName: project.name,
            title: firstPrompt.holyArchiveFirstLine.map { HolyArchiveText.preview($0, limit: 80) }
                ?? "Holy Shoggoth Session",
            firstPrompt: firstPrompt, lastPrompt: prompts.last ?? "", lastResponse: lastResponse,
            createdAt: HolyArchiveDate.parse(header["created_at"]) ?? fileMTime,
            modifiedAt: fileMTime, isChild: false, childType: nil, parentID: nil,
            model: extra["model"], toolCalls: [], tokensUsed: nil, summary: nil,
            contentHash: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
            extra: extra, resumeCommand: "holy-shoggoth --session \(sessionID)",
            messageCount: messages.count, turnCount: prompts.count,
            fileMTime: fileMTime, indexedAt: .now, autoTags: []
        )
        return (session, messages)
    }

    func resumeCommand(for session: HolyArchiveSession) -> String? {
        guard UUID(uuidString: session.id) != nil else { return nil }
        return "holy-shoggoth --session \(session.id)"
    }

    private func activeTurns(_ rows: [[String: Any]]) throws -> [[String: Any]] {
        var turns: [String: [String: Any]] = [:]
        var latest: String?
        var head: String?
        var hasHead = false
        for row in rows.dropFirst() {
            switch row.string("type") {
            case "turn":
                guard let id = row.string("turn_id"), turns[id] == nil,
                      row.string("text") != nil else { throw CocoaError(.fileReadCorruptFile) }
                turns[id] = row
                latest = id
            case "head":
                guard row["active_turn_id"] is NSNull || row.string("active_turn_id") != nil else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                head = row.string("active_turn_id")
                hasHead = true
            default: break
            }
        }
        var cursor = hasHead ? head : latest
        var visited = Set<String>()
        var path: [[String: Any]] = []
        while let id = cursor {
            guard visited.insert(id).inserted, let turn = turns[id] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            path.append(turn)
            cursor = turn.string("parent_turn_id")
        }
        return path.reversed()
    }

    /// Keep the annotation in the persisted message: FTS, remote transport,
    /// transcript reading and copying must all retain the same Loom evidence.
    private func annotatedContent(_ turn: [String: Any], header: [String: Any]) -> String {
        var parts = [turn.string("text") ?? ""]
        let labels = [("frame", "Reality Frame"), ("backend", "Backend"), ("model", "Model")]
        let metadata = labels.compactMap { key, label -> String? in
            (turn.string(key) ?? header.string(key)).map { "\(label): \($0)" }
        }
        if !metadata.isEmpty { parts.append(metadata.joined(separator: " · ")) }
        if turn.string("role") == "shoggoth", let candidates = turn["candidates"] as? [String], candidates.count > 1 {
            let selected = turn["selected_index"] as? Int ?? 0
            parts.append("Loom branches — selected \(selected + 1) of \(candidates.count)")
            for (index, candidate) in candidates.enumerated() where index != selected {
                parts.append("Alternate Loom branch \(index + 1) (unchosen):\n\(candidate)")
            }
        }
        return parts.joined(separator: "\n\n")
    }
}

// MARK: - Claude Code

struct HolyClaudeArchiveProvider: HolyArchiveProviding {
    let harness = HolyArchiveHarness.claudeCode
    let homeDirectory: URL

    var sessionsDirectory: URL {
        homeDirectory.appendingPathComponent(".claude/projects", isDirectory: true)
    }

    func discoverSessionFiles() throws -> [URL] {
        try allSessionDirectories().flatMap { root in
            try HolyArchiveFiles.childDirectories(of: root).flatMap { project in
                try HolyArchiveFiles.files(in: project, extension: "jsonl")
            }
        }
    }

    func discoverSessionFiles(forProjectPath projectPath: String) throws -> [URL]? {
        let encoded = Self.encodeProjectPath(projectPath)
        return try allSessionDirectories().flatMap { root in
            let directory = root.appendingPathComponent(encoded, isDirectory: true)
            guard FileManager.default.fileExists(atPath: directory.path) else { return [URL]() }
            return try HolyArchiveFiles.files(in: directory, extension: "jsonl")
        }
    }

    func parseSession(at url: URL) throws -> (HolyArchiveSession, [HolyArchiveMessage])? {
        let rows = try HolyArchiveJSON.lines(at: url)
        let fileMTime = try modificationDate(for: url)
        var sessionID = url.deletingPathExtension().lastPathComponent
        var cwd: String?
        var version: String?
        var branch: String?
        var model: String?
        var sidechain = false
        var messages: [HolyArchiveMessage] = []
        var taskInvocations: [[String: Any]] = []

        for row in rows {
            let type = row.string("type")
            if type == "file-history-snapshot" || type == "progress" { continue }
            guard type == "user" || type == "assistant" else { continue }

            if type == "user" {
                cwd = cwd ?? row.string("cwd")
                version = version ?? row.string("version")
                branch = branch ?? row.string("gitBranch")
                sessionID = row.string("sessionId")?.holyArchiveNilIfBlank ?? sessionID
                sidechain = sidechain || row.bool("isSidechain")
            }

            let message = row.dictionary("message") ?? [:]
            let role = HolyArchiveJSON.role(message.string("role") ?? type)
            if role == .assistant, model == nil {
                model = message.string("model")?.holyArchiveNilIfBlank
            }
            let content = HolyArchiveJSON.messageContent(
                message["content"],
                includeToolResults: role != .user
            )
            guard !content.isEmpty,
                  !content.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<system-reminder>")
            else { continue }
            messages.append(.init(
                id: row.string("uuid") ?? "\(sessionID)_\(messages.count)",
                sessionID: sessionID,
                role: role,
                content: content,
                timestamp: HolyArchiveDate.parse(row["timestamp"]),
                sequence: messages.count
            ))

            if role == .assistant, let blocks = message["content"] as? [[String: Any]] {
                for block in blocks where block.string("name") == "Task" {
                    let input = block.dictionary("input") ?? [:]
                    guard let childType = input.string("subagent_type")?.holyArchiveNilIfBlank else { continue }
                    taskInvocations.append([
                        "subagent_type": childType,
                        "timestamp": row["timestamp"] as Any,
                        "description": input.string("description") ?? "",
                    ])
                }
            }
        }

        guard !messages.isEmpty else { return nil }
        let projectDirectory = url.deletingLastPathComponent().lastPathComponent
        let project = HolyArchiveProjectIdentity(candidatePath: cwd, homeDirectory: homeDirectory)
        let firstPrompt = HolyArchiveText.firstRealPrompt(in: messages)
        var childType: String?
        var isChild = sidechain
        if sidechain {
            childType = "sidechain"
        } else if let detected = Self.workerType(prompt: firstPrompt, projectDirectory: projectDirectory) {
            isChild = true
            childType = detected
        }
        let lastPrompt = HolyArchiveText.lastRealPrompt(in: messages)
        let lastResponse = HolyArchiveText.lastRealResponse(in: messages)
        let createdAt = messages.compactMap(\.timestamp).min() ?? fileMTime
        let extra = [
            "version": version ?? "",
            "git_branch": branch ?? "",
            "task_invocations": HolyArchiveJSON.string(taskInvocations) ?? "[]",
        ]
        var session = HolyArchiveSession(
            id: sessionID,
            harness: harness,
            rawPath: url.path,
            projectPath: project.path,
            projectName: project.name,
            title: firstPrompt.holyArchiveFirstLine.map { HolyArchiveText.preview($0, limit: 80) } ?? "Claude Code Session",
            firstPrompt: firstPrompt,
            lastPrompt: lastPrompt,
            lastResponse: lastResponse,
            createdAt: createdAt,
            modifiedAt: fileMTime,
            isChild: isChild,
            childType: childType,
            parentID: nil,
            model: model,
            toolCalls: [],
            tokensUsed: nil,
            summary: nil,
            contentHash: HolyArchiveContentHash.make(firstPrompt: firstPrompt, lastResponse: lastResponse),
            extra: extra,
            resumeCommand: nil,
            messageCount: messages.count,
            turnCount: messages.filter { $0.role == .user }.count,
            fileMTime: fileMTime,
            indexedAt: .now,
            autoTags: []
        )
        session.resumeCommand = resumeCommand(for: session)
        return (session, messages)
    }

    func resumeCommand(for session: HolyArchiveSession) -> String? {
        let components = URL(fileURLWithPath: session.rawPath).pathComponents
        guard let alternate = components.first(where: { $0.hasPrefix(".claude-") }) else {
            return "claude --resume \(session.id)"
        }
        let suffix = alternate.dropFirst(".claude-".count)
        let commandFile = homeDirectory
            .appendingPathComponent(alternate, isDirectory: true)
            .appendingPathComponent(".resume-cmd")
        if let command = try? String(contentsOf: commandFile, encoding: .utf8).holyArchiveNilIfBlank {
            return "\(command) --resume \(session.id)"
        }
        return "claude-\(suffix) --resume \(session.id)"
    }

    static func encodeProjectPath(_ path: String) -> String {
        path.replacingOccurrences(of: #"[^a-zA-Z0-9]"#, with: "-", options: .regularExpression)
    }

    private func allSessionDirectories() throws -> [URL] {
        var roots = [sessionsDirectory]
        let children = try FileManager.default.contentsOfDirectory(
            at: homeDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        )
        for child in children where child.lastPathComponent.hasPrefix(".claude-") {
            let projects = child.appendingPathComponent("projects", isDirectory: true)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: projects.path, isDirectory: &isDirectory), isDirectory.boolValue {
                roots.append(projects)
            }
        }
        return roots
    }

    private static func workerType(prompt: String, projectDirectory: String) -> String? {
        if let automated = HolyArchiveText.automatedSessionType(prompt) { return automated }
        let lower = String(prompt.prefix(800)).lowercased()
        let path = projectDirectory.lowercased()
        if lower.trimmingCharacters(in: .whitespacesAndNewlines) == "warmup" { return "warmup" }
        if lower.contains("torus loop") { return "torus-loop" }
        if lower.contains("autopilot") && (lower.contains("no human review") || lower.contains("no questions")) {
            return "autopilot"
        }
        if lower.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("@")
            && (lower.contains("@spirit.md") || lower.contains("@wheel.md")) {
            return "torus-orchestrated"
        }
        if path.contains("merkabah-workers") { return numberedWorker("merkabah", in: path) }
        if path.contains("torusv3-workers") || lower.contains("# worker prompt") && lower.contains("torusv3") {
            return numberedWorker("torusv3", in: path)
        }
        if lower.contains("# worker prompt") && lower.contains("one task") {
            return "torusv3-worker"
        }
        if path.contains("ophanim")
            || lower.contains("@vision.md") && lower.contains("@altar.json")
            || lower.contains("# wings.md") && lower.contains("one task") {
            return "ophanim-worker"
        }
        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("# Worker Prompt") {
            return "worker"
        }
        if lower.contains("subagent_type") {
            if let match = lower.firstMatch(#"subagent_type[\"\s:]+([a-zA-Z0-9_-]+)"#, group: 1) {
                return match
            }
            return "task-subagent"
        }
        return nil
    }

    private static func numberedWorker(_ family: String, in value: String) -> String {
        value.firstMatch(#"worker-(\d+)"#, group: 1).map { "\(family)-worker-\($0)" }
            ?? "\(family)-worker"
    }
}

// MARK: - Codex

struct HolyCodexArchiveProvider: HolyArchiveProviding {
    private struct ChildContext {
        let isChild: Bool
        let parentID: String?
        let childType: String?
        let nickname: String?
    }

    let harness = HolyArchiveHarness.codex
    let homeDirectory: URL

    var sessionsDirectory: URL {
        homeDirectory.appendingPathComponent(".codex/sessions", isDirectory: true)
    }

    func discoverSessionFiles() throws -> [URL] {
        try HolyArchiveFiles.recursiveFiles(in: sessionsDirectory, extension: "jsonl")
    }

    func discoverSessionFiles(forProjectPath projectPath: String) throws -> [URL]? {
        // Codex's date tree cannot be narrowed by cwd without reading rows.
        nil
    }

    func parseSession(at url: URL) throws -> (HolyArchiveSession, [HolyArchiveMessage])? {
        let rows = try HolyArchiveJSON.lines(at: url)
        let fileMTime = try modificationDate(for: url)
        let pathStem = url.deletingPathExtension().lastPathComponent
        var sessionMeta: [String: Any] = [:]
        var metaLocked = false
        var eventMessages: [HolyArchiveMessage] = []
        var fallbackMessages: [HolyArchiveMessage] = []
        var tools = Set<String>()
        var model: String?
        var turnCWD: String?
        var timestamps: [Date] = []

        for row in rows {
            if let timestamp = HolyArchiveDate.parse(row["timestamp"]) { timestamps.append(timestamp) }
            switch row.string("type") {
            case "session_meta":
                guard !metaLocked, let payload = row.dictionary("payload") else { continue }
                if payload.string("id") == pathStem {
                    sessionMeta = payload
                    metaLocked = true
                } else if sessionMeta.isEmpty {
                    sessionMeta = payload
                }
            case "turn_context":
                let payload = row.dictionary("payload")
                model = model ?? payload?.string("model")
                turnCWD = turnCWD ?? payload?.string("cwd")?.holyArchiveNilIfBlank
            case "event_msg":
                guard let payload = row.dictionary("payload"),
                      let role = Self.eventRole(payload.string("type")),
                      let content = HolyArchiveJSON.firstString(in: payload, keys: ["text", "content", "message", "delta"])?
                        .holyArchiveNilIfBlank
                else { continue }
                eventMessages.append(.init(
                    id: payload.string("id") ?? "\(pathStem)_event_\(eventMessages.count)",
                    sessionID: pathStem,
                    role: role,
                    content: content,
                    timestamp: HolyArchiveDate.parse(row["timestamp"] ?? payload["timestamp"]),
                    sequence: eventMessages.count
                ))
            case "response_item":
                guard let payload = row.dictionary("payload") else { continue }
                if payload.string("type") == "function_call", let name = payload.string("name") {
                    tools.insert(name)
                }
                guard payload.string("type") == "message",
                      let role = Self.responseRole(payload.string("role"))
                else { continue }
                let content = HolyArchiveJSON.responseItemContent(payload["content"], role: role)
                guard !content.isEmpty else { continue }
                fallbackMessages.append(.init(
                    id: payload.string("id") ?? "\(pathStem)_response_\(fallbackMessages.count)",
                    sessionID: pathStem,
                    role: role,
                    content: content,
                    timestamp: HolyArchiveDate.parse(row["timestamp"] ?? payload["timestamp"]),
                    sequence: fallbackMessages.count
                ))
            default:
                continue
            }
        }

        let sessionID = sessionMeta.string("id") ?? pathStem
        var messages = eventMessages.isEmpty ? fallbackMessages : eventMessages
        messages = messages.enumerated().map { offset, message in
            .init(
                id: message.id,
                sessionID: sessionID,
                role: message.role,
                content: message.content,
                timestamp: message.timestamp,
                sequence: offset
            )
        }
        guard !messages.isEmpty || !sessionMeta.isEmpty else { return nil }
        let project = HolyArchiveProjectIdentity(
            candidatePath: sessionMeta.string("cwd")?.holyArchiveNilIfBlank ?? turnCWD,
            homeDirectory: homeDirectory
        )
        let firstPrompt = HolyArchiveText.firstRealPrompt(in: messages)
        let lastPrompt = HolyArchiveText.lastRealPrompt(in: messages)
        let lastResponse = HolyArchiveText.lastRealResponse(in: messages)
        let child = Self.childContext(from: sessionMeta)
        let threadName = sessionTitles()[sessionID]
        let createdAt = HolyArchiveDate.parse(sessionMeta["timestamp"])
            ?? messages.compactMap(\.timestamp).min()
            ?? timestamps.min()
            ?? fileMTime
        let modifiedAt = timestamps.max() ?? messages.compactMap(\.timestamp).max() ?? fileMTime
        var session = HolyArchiveSession(
            id: sessionID,
            harness: harness,
            rawPath: url.path,
            projectPath: project.path,
            projectName: project.name,
            title: threadName?.holyArchiveNilIfBlank
                ?? firstPrompt.holyArchiveFirstLine.map { HolyArchiveText.preview($0, limit: 80) }
                ?? "Codex Session",
            firstPrompt: firstPrompt,
            lastPrompt: lastPrompt,
            lastResponse: lastResponse,
            createdAt: createdAt,
            modifiedAt: modifiedAt,
            isChild: child.isChild,
            childType: child.childType,
            parentID: child.parentID,
            model: model,
            toolCalls: tools.sorted(),
            tokensUsed: nil,
            summary: nil,
            contentHash: HolyArchiveContentHash.make(firstPrompt: firstPrompt, lastResponse: lastResponse),
            extra: [
                "originator": sessionMeta.string("originator") ?? "",
                "cli_version": sessionMeta.string("cli_version") ?? "",
                "model_provider": sessionMeta.string("model_provider") ?? "",
                "agent_nickname": child.nickname ?? "",
                "thread_name": threadName ?? "",
            ],
            resumeCommand: nil,
            messageCount: messages.count,
            turnCount: messages.filter { $0.role == .user }.count,
            fileMTime: fileMTime,
            indexedAt: .now,
            autoTags: []
        )
        session.resumeCommand = resumeCommand(for: session)
        return (session, messages)
    }

    func resumeCommand(for session: HolyArchiveSession) -> String? {
        "codex resume \(session.id)"
    }

    private func sessionTitles() -> [String: String] {
        let url = homeDirectory.appendingPathComponent(".codex/session_index.jsonl")
        guard let rows = try? HolyArchiveJSON.lines(at: url) else { return [:] }
        var result: [String: String] = [:]
        for row in rows {
            guard let id = row.string("id") ?? row.string("thread_id"),
                  let title = row.string("thread_name")?.holyArchiveNilIfBlank
            else { continue }
            result[id] = title
        }
        return result
    }

    private static func eventRole(_ type: String?) -> HolyArchiveMessageRole? {
        switch type {
        case "user_message": .user
        case "agent_message": .assistant
        default: nil
        }
    }

    private static func responseRole(_ role: String?) -> HolyArchiveMessageRole? {
        switch role {
        case "user": .user
        case "assistant": .assistant
        default: nil
        }
    }

    private static func childContext(from meta: [String: Any]) -> ChildContext {
        let source = meta.dictionary("source")
        let subagent = source?.dictionary("subagent")
        let spawn = subagent?.dictionary("thread_spawn")
        let parent = spawn?.string("parent_thread_id")
            ?? subagent?.string("parent_thread_id")
            ?? meta.string("parent_thread_id")
            ?? meta.string("forked_from_id")
        let nickname = spawn?.string("agent_nickname")
            ?? subagent?.string("agent_nickname")
            ?? meta.string("agent_nickname")
        let role = spawn?.string("agent_role")
            ?? subagent?.string("agent_role")
            ?? meta.string("agent_role")
        let isChild = subagent != nil || parent != nil || nickname != nil || role != nil
        return .init(
            isChild: isChild,
            parentID: parent,
            childType: isChild ? role ?? nickname ?? "subagent" : nil,
            nickname: nickname
        )
    }
}

// MARK: - Antigravity CLI

/// Antigravity 1.5.18+: summary schema 3, conversation schema 1, and structured
/// JSONL transcripts under `brain/<id>/.system_generated/logs/transcript.jsonl`
/// (`transcript_full.jsonl` when fields are truncated). When the brain log is
/// absent, keep the summary-only distinction visible instead of manufacturing a
/// transcript from a preview.
struct HolyAntigravityArchiveProvider: HolyArchiveProviding {
    private struct ParsedTranscript {
        let messages: [HolyArchiveMessage]
        let model: String?
        let toolCalls: [String]
        let tokensUsed: Int?
        let timestamps: [Date]
    }

    private struct RawTranscriptRow {
        let stepIndex: Int
        let role: HolyArchiveMessageRole
        let content: String?
        let timestamp: Date?
    }

    let harness = HolyArchiveHarness.antigravity
    let homeDirectory: URL
    static let pageSize = 256

    var sessionsDirectory: URL {
        homeDirectory.appendingPathComponent(".gemini/antigravity-cli/conversations", isDirectory: true)
    }

    var summariesURL: URL {
        sessionsDirectory.deletingLastPathComponent().appendingPathComponent("conversation_summaries.db")
    }

    var brainDirectory: URL {
        sessionsDirectory.deletingLastPathComponent().appendingPathComponent("brain", isDirectory: true)
    }

    func transcriptURL(for id: String) -> URL {
        brainDirectory
            .appendingPathComponent(id, isDirectory: true)
            .appendingPathComponent(".system_generated/logs/transcript.jsonl")
    }

    func transcriptFullURL(for id: String) -> URL {
        brainDirectory
            .appendingPathComponent(id, isDirectory: true)
            .appendingPathComponent(".system_generated/logs/transcript_full.jsonl")
    }

    var isAvailable: Bool { FileManager.default.fileExists(atPath: summariesURL.path) }

    func discoverSessionFiles() throws -> [URL] {
        try discoverSessionFiles(projectPath: nil)
    }

    func discoverSessionFiles(forProjectPath projectPath: String) throws -> [URL]? {
        try discoverSessionFiles(projectPath: HolyArchiveFilePath.canonical(URL(fileURLWithPath: projectPath)))
    }

    private func discoverSessionFiles(projectPath: String?) throws -> [URL] {
        guard isAvailable else { return [] }
        return try withSummaries { database in
            var result: [URL] = []
            var after = ""
            while true {
                try Task.checkCancellation()
                var rows: [(id: String, workspaces: String)] = []
                try HolyArchiveForeignSQLite.query(database, sql: """
                    SELECT conversation_id, substr(workspace_uris, 1, 16384) FROM conversation_summaries
                    WHERE conversation_id > ? ORDER BY conversation_id LIMIT \(Self.pageSize);
                    """, text: after) { row in
                    if let id = HolyArchiveForeignSQLite.text(row, 0) {
                        rows.append((id, HolyArchiveForeignSQLite.text(row, 1) ?? ""))
                    }
                }
                for row in rows {
                    guard Self.validID(row.id) else { continue }
                    // Read only the summary index to narrow discovery. Native
                    // conversation databases outside this workspace stay closed.
                    if let projectPath, projectIdentity(row.workspaces).path != projectPath { continue }
                    let file = sessionsDirectory.appendingPathComponent(row.id + ".db")
                    if FileManager.default.fileExists(atPath: file.path) { result.append(file) }
                }
                guard rows.count == Self.pageSize, let last = rows.last else { break }
                after = last.id
            }
            return result
        }
    }

    func modificationDate(for url: URL) throws -> Date {
        let id = url.deletingPathExtension().lastPathComponent
        var files = [
            url,
            summariesURL,
            URL(fileURLWithPath: url.path + "-wal"),
            URL(fileURLWithPath: summariesURL.path + "-wal"),
        ]
        if Self.validID(id) {
            files.append(transcriptURL(for: id))
            files.append(transcriptFullURL(for: id))
        }
        return try files.filter { FileManager.default.fileExists(atPath: $0.path) }
            .map { try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast }
            .max() ?? .distantPast
    }

    func needsTranscriptBackfill(for url: URL, existing: HolyArchiveIndexRow) -> Bool {
        guard existing.messageCount == 0 else { return false }
        let id = url.deletingPathExtension().lastPathComponent
        guard Self.validID(id) else { return false }
        let compactURL = transcriptURL(for: id)
        guard FileManager.default.fileExists(atPath: compactURL.path),
              let data = try? Data(contentsOf: compactURL, options: .mappedIfSafe)
        else { return false }
        return data.range(of: Data("\"USER_INPUT\"".utf8)) != nil
            || data.range(of: Data("\"PLANNER_RESPONSE\"".utf8)) != nil
    }

    func parseSession(at url: URL) throws -> (HolyArchiveSession, [HolyArchiveMessage])? {
        let id = url.deletingPathExtension().lastPathComponent
        guard Self.validID(id), url.pathExtension == "db",
              HolyArchiveFilePath.canonical(url.deletingLastPathComponent()) == HolyArchiveFilePath.canonical(sessionsDirectory),
              HolyArchiveFilePath.canonical(url) == HolyArchiveFilePath.canonical(sessionsDirectory) + "/" + id + ".db",
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        // A summary title is never identity evidence. The backing native
        // conversation must name exactly this cascade UUID, not a similar name.
        try HolyArchiveForeignSQLite.withReadOnlyDatabase(at: url) { database in
            try Self.requireVersion(1, database: database)
            var identities: [String] = []
            try HolyArchiveForeignSQLite.query(database, sql: "SELECT cascade_id FROM trajectory_meta LIMIT 2;") { row in
                if let value = HolyArchiveForeignSQLite.text(row, 0) { identities.append(value) }
            }
            guard identities == [id] else { throw NativeHistoryError.identityMismatch }
        }
        let transcript = parseTranscript(sessionID: id)
        let messages = transcript?.messages ?? []
        return try withSummaries { database in
            var session: HolyArchiveSession?
            try HolyArchiveForeignSQLite.query(database, sql: """
                SELECT substr(title, 1, 1024), substr(preview, 1, 4096), last_modified_time,
                       substr(workspace_uris, 1, 16384), parent_conversation_id, step_count
                FROM conversation_summaries WHERE conversation_id = ? LIMIT 1;
                """, text: id) { row in
                let text: (Int32) -> String? = { HolyArchiveForeignSQLite.text(row, $0) }
                guard let rawDate = text(2), let modified = Self.nativeDate(rawDate) else {
                    throw NativeHistoryError.invalidSummary
                }
                let project = projectIdentity(text(3) ?? "")
                let summaryTitle = text(0)?.holyArchiveNilIfBlank
                let firstPrompt = messages.isEmpty ? "" : HolyArchiveText.firstRealPrompt(in: messages)
                let lastPrompt = messages.isEmpty ? "" : HolyArchiveText.lastRealPrompt(in: messages)
                let lastResponse = messages.isEmpty ? "" : HolyArchiveText.lastRealResponse(in: messages)
                let title = summaryTitle
                    ?? firstPrompt.holyArchiveFirstLine.map { HolyArchiveText.preview($0, limit: 80) }
                    ?? "Antigravity \(id.prefix(8))"
                let preview = text(1) ?? ""
                // Even a malformed parent reference still identifies a child;
                // dropping it must never promote a subagent into root restore.
                let parent = text(4).flatMap { $0.isEmpty ? nil : $0 }
                let mtime = try modificationDate(for: url)
                let createdAt = transcript?.timestamps.min().map { min($0, modified) } ?? modified
                let modifiedAt = transcript?.timestamps.max().map { max($0, modified) } ?? modified
                var extra = [
                    "holy.archive.native-format": messages.isEmpty
                        ? "antigravity-summary/3-conversation/1"
                        : "antigravity-summary/3-conversation/1-transcript/1",
                    "native_preview": preview,
                    "native_step_count": String(sqlite3_column_int64(row, 5)),
                ]
                if messages.isEmpty {
                    extra["holy.archive.transcript-unavailable"] =
                        "Native Antigravity summary only. Transcript unavailable; use explicit Resume to open the conversation in agy."
                }
                let hashPayload = messages.isEmpty
                    ? "\(title)\n\(preview)\n\(rawDate)"
                    : "\(title)\n\(preview)\n\(rawDate)\n\(firstPrompt)\n\(lastResponse)\n\(messages.count)"
                session = HolyArchiveSession(
                    id: id, harness: harness, rawPath: url.path,
                    projectPath: project.path, projectName: project.name, title: title,
                    firstPrompt: firstPrompt, lastPrompt: lastPrompt, lastResponse: lastResponse,
                    createdAt: createdAt, modifiedAt: modifiedAt,
                    isChild: parent != nil, childType: parent == nil ? nil : "subagent",
                    parentID: parent, model: transcript?.model,
                    toolCalls: transcript?.toolCalls ?? [],
                    tokensUsed: transcript?.tokensUsed,
                    summary: messages.isEmpty ? nil : summaryTitle,
                    contentHash: SHA256.hash(data: Data(hashPayload.utf8))
                        .map { String(format: "%02x", $0) }.joined(),
                    extra: extra,
                    resumeCommand: HolyRestoreCommandBuilder.renderedResumeCommand(runtime: .antigravity, providerSessionID: id),
                    messageCount: messages.count,
                    turnCount: messages.filter { $0.role == .user }.count,
                    fileMTime: mtime, indexedAt: .now, autoTags: []
                )
            }
            return session.map { ($0, messages) }
        }
    }

    private func parseTranscript(sessionID id: String) -> ParsedTranscript? {
        let compactURL = transcriptURL(for: id)
        guard FileManager.default.fileExists(atPath: compactURL.path),
              let compactData = try? Data(contentsOf: compactURL, options: .mappedIfSafe)
        else { return nil }

        guard let compactText = String(bytes: compactData, encoding: .utf8) else { return nil }
        var rawRows: [RawTranscriptRow] = []
        var truncatedSteps = Set<Int>()
        var tools = Set<String>()
        var model: String?
        var totalTokens = 0
        var hasTokens = false
        var timestamps: [Date] = []
        var fallbackStep = 0

        for line in compactText.split(whereSeparator: \.isNewline) {
            let isUser = line.contains("\"USER_INPUT\"")
            let isPlanner = !isUser && line.contains("\"PLANNER_RESPONSE\"")
            guard isUser || isPlanner,
                  let row = HolyArchiveJSON.object(from: Data(line.utf8))
            else {
                fallbackStep += 1
                continue
            }
            let rowType = row.string("type")
            let stepIndex = (row["step_index"] as? Int) ?? fallbackStep
            fallbackStep = max(fallbackStep + 1, stepIndex + 1)
            let timestamp = HolyArchiveDate.parse(row["created_at"] ?? row["timestamp"])
            if let timestamp { timestamps.append(timestamp) }

            switch rowType {
            case "USER_INPUT":
                let truncated = (row["truncated_fields"] as? [String])?.contains("content") == true
                if truncated { truncatedSteps.insert(stepIndex) }
                rawRows.append(.init(
                    stepIndex: stepIndex,
                    role: .user,
                    content: row.string("content"),
                    timestamp: timestamp
                ))
            case "PLANNER_RESPONSE":
                if let rowModel = row.string("model")?.holyArchiveNilIfBlank {
                    model = rowModel
                }
                if let calls = row["tool_calls"] as? [[String: Any]] {
                    for call in calls {
                        if let name = call.string("name")?.holyArchiveNilIfBlank {
                            tools.insert(name)
                        }
                    }
                }
                let inputTokens = (row["input_tokens"] as? Int) ?? 0
                let outputTokens = (row["output_tokens"] as? Int) ?? 0
                if inputTokens > 0 || outputTokens > 0 {
                    totalTokens += inputTokens + outputTokens
                    hasTokens = true
                }
                let content = row.string("content") ?? row.string("response")
                let truncatedFields = row["truncated_fields"] as? [String] ?? []
                if content != nil,
                   truncatedFields.contains("content") || truncatedFields.contains("response") {
                    truncatedSteps.insert(stepIndex)
                }
                rawRows.append(.init(
                    stepIndex: stepIndex,
                    role: .assistant,
                    content: content,
                    timestamp: timestamp
                ))
            default:
                continue
            }
        }

        var fullContentByStep: [Int: String] = [:]
        if !truncatedSteps.isEmpty {
            let fullURL = transcriptFullURL(for: id)
            if FileManager.default.fileExists(atPath: fullURL.path),
               let fullData = try? Data(contentsOf: fullURL, options: .mappedIfSafe),
               let fullText = String(bytes: fullData, encoding: .utf8) {
                for line in fullText.split(whereSeparator: \.isNewline) {
                    guard line.contains("\"USER_INPUT\"") || line.contains("\"PLANNER_RESPONSE\""),
                          let row = HolyArchiveJSON.object(from: Data(line.utf8)),
                          let stepIndex = row["step_index"] as? Int,
                          truncatedSteps.contains(stepIndex),
                          let full = row.string("content") ?? row.string("response")
                    else { continue }
                    fullContentByStep[stepIndex] = full
                    if fullContentByStep.count == truncatedSteps.count { break }
                }
            }
        }

        var messages: [HolyArchiveMessage] = []
        messages.reserveCapacity(rawRows.count)
        for item in rawRows {
            guard let rawContent = fullContentByStep[item.stepIndex] ?? item.content else { continue }
            let cleaned: String?
            switch item.role {
            case .user:
                cleaned = Self.extractUserRequest(from: rawContent)?.holyArchiveNilIfBlank
            case .assistant:
                cleaned = rawContent.holyArchiveNilIfBlank
            default:
                cleaned = nil
            }
            guard let cleaned else { continue }
            messages.append(.init(
                id: "step_\(item.stepIndex)",
                sessionID: id,
                role: item.role,
                content: cleaned,
                timestamp: item.timestamp,
                sequence: messages.count
            ))
        }

        return .init(
            messages: messages,
            model: model,
            toolCalls: tools.sorted(),
            tokensUsed: hasTokens && totalTokens > 0 ? totalTokens : nil,
            timestamps: timestamps
        )
    }

    static func extractUserRequest(from raw: String) -> String? {
        let openTag = "<USER_REQUEST>"
        let closeTag = "</USER_REQUEST>"
        if let openRange = raw.range(of: openTag) {
            let remainder = raw[openRange.upperBound...]
            if let closeRange = remainder.range(of: closeTag, options: .backwards) {
                return String(remainder[..<closeRange.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            var fallback = String(remainder)
            for trailingTag in ["<ADDITIONAL_METADATA>", "<USER_SETTINGS_CHANGE>"] {
                if let range = fallback.range(of: trailingTag) {
                    fallback = String(fallback[..<range.lowerBound])
                }
            }
            return fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func resumeCommand(for session: HolyArchiveSession) -> String? {
        guard session.harness == harness, Self.validID(session.providerSessionID) else { return nil }
        return HolyRestoreCommandBuilder.renderedResumeCommand(runtime: .antigravity, providerSessionID: session.providerSessionID)
    }

    private func projectIdentity(_ workspaceURIs: String) -> HolyArchiveProjectIdentity {
        let workspaces = (try? JSONSerialization.jsonObject(with: Data(workspaceURIs.utf8))) as? [String] ?? []
        let paths = workspaces.compactMap { raw -> String? in
            guard let uri = URL(string: raw), uri.isFileURL,
                  uri.host == nil || uri.host == "" || uri.host == "localhost" else { return nil }
            return HolyArchiveFilePath.canonical(uri)
        }
        return HolyArchiveProjectIdentity(candidatePath: paths.first, homeDirectory: homeDirectory)
    }

    private func withSummaries<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        try HolyArchiveForeignSQLite.withReadOnlyDatabase(at: summariesURL) { database in
            try Self.requireVersion(3, database: database)
            return try body(database)
        }
    }

    private static func requireVersion(_ expected: Int, database: OpaquePointer) throws {
        sqlite3_busy_timeout(database, 100)
        sqlite3_limit(database, SQLITE_LIMIT_LENGTH, 1_048_576)
        var version = -1
        try HolyArchiveForeignSQLite.query(database, sql: "PRAGMA user_version;") { row in
            version = Int(sqlite3_column_int(row, 0))
        }
        guard version == expected else { throw NativeHistoryError.unsupportedSchema }
    }

    private static func validID(_ value: String) -> Bool {
        UUID(uuidString: value)?.uuidString.lowercased() == value
    }

    private static func nativeDate(_ raw: String) -> Date? {
        // SQLite's native Go timestamp uses a space before the time, while
        // the rest of Archive consumes ISO 8601. Keep the timezone intact.
        var normalized = raw
        if normalized.count > 10 {
            let separator = normalized.index(normalized.startIndex, offsetBy: 10)
            if normalized[separator] == " " { normalized.replaceSubrange(separator...separator, with: "T") }
        }
        return HolyArchiveDate.parse(normalized)
    }

    private enum NativeHistoryError: LocalizedError {
        case unsupportedSchema, identityMismatch, invalidSummary

        var errorDescription: String? {
            switch self {
            case .unsupportedSchema: "Antigravity history format is unsupported. No conversation was launched."
            case .identityMismatch: "Antigravity history identity does not match its native conversation file."
            case .invalidSummary: "Antigravity history has malformed summary metadata."
            }
        }
    }
}

// MARK: - Factory Droid

struct HolyDroidArchiveProvider: HolyArchiveProviding {
    let harness = HolyArchiveHarness.droid
    let homeDirectory: URL

    var sessionsDirectory: URL {
        homeDirectory.appendingPathComponent(".factory/sessions", isDirectory: true)
    }

    func discoverSessionFiles() throws -> [URL] {
        try ([sessionsDirectory] + HolyArchiveFiles.childDirectories(of: sessionsDirectory)).flatMap {
            try HolyArchiveFiles.files(in: $0, extension: "jsonl")
        }.filter {
            let values = try $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values.isRegularFile == true && values.isSymbolicLink != true
        }.sorted { $0.path < $1.path }
    }

    func parseSession(at url: URL) throws -> (HolyArchiveSession, [HolyArchiveMessage])? {
        let rows = try HolyArchiveJSON.lines(at: url)
        let fileMTime = try modificationDate(for: url)
        let sessionID = url.deletingPathExtension().lastPathComponent
        var title = "Untitled Session"
        var cwd: String?
        var model: String?
        var isChild = false
        var childType: String?
        var messages: [HolyArchiveMessage] = []
        var taskInvocations: [[String: Any]] = []

        let settings = url.deletingPathExtension().appendingPathExtension("settings.json")
        if let object = try? HolyArchiveJSON.object(at: settings) {
            model = object.string("model")
        }

        for row in rows {
            if row.string("type") == "session_start" {
                title = HolyArchiveText.preview(
                    row.string("title") ?? row.string("sessionTitle") ?? title,
                    limit: 80
                )
                cwd = row.string("cwd") ?? cwd
                if title.hasPrefix("# Task Tool Invocation") {
                    isChild = true
                    childType = title.firstMatch(#"Subagent type: ([a-zA-Z0-9_-]+)"#, group: 1)
                        ?? "task-subagent"
                }
                continue
            }
            guard row.string("type") == "message",
                  let message = row.dictionary("message") else { continue }
            let role = HolyArchiveJSON.role(message.string("role"))
            guard role == .user || role == .assistant else { continue }
            let content = HolyArchiveJSON.messageContent(message["content"], includeToolResults: role != .user)
            guard !content.isEmpty,
                  !content.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<system-reminder>")
            else { continue }
            messages.append(.init(
                id: row.string("uuid") ?? "\(sessionID)_\(messages.count)",
                sessionID: sessionID,
                role: role,
                content: content,
                timestamp: HolyArchiveDate.parse(row["timestamp"]),
                sequence: messages.count
            ))
            if role == .assistant, let blocks = message["content"] as? [[String: Any]] {
                for block in blocks where block.string("name") == "Task" {
                    let input = block.dictionary("input") ?? [:]
                    guard let type = input.string("subagent_type") else { continue }
                    taskInvocations.append([
                        "subagent_type": type,
                        "timestamp": row["timestamp"] as Any,
                        "description": input.string("description") ?? "",
                    ])
                }
            }
        }

        guard !messages.isEmpty else { return nil }
        let project = HolyArchiveProjectIdentity(candidatePath: cwd, homeDirectory: homeDirectory)
        let firstPrompt = HolyArchiveText.firstRealPrompt(in: messages)
        if !isChild, let automated = HolyArchiveText.automatedSessionType(firstPrompt) {
            isChild = true
            childType = automated
        }
        let lastPrompt = HolyArchiveText.lastRealPrompt(in: messages)
        let lastResponse = HolyArchiveText.lastRealResponse(in: messages)
        var session = HolyArchiveSession(
            id: sessionID,
            harness: harness,
            rawPath: url.path,
            projectPath: project.path,
            projectName: project.name,
            title: title,
            firstPrompt: firstPrompt,
            lastPrompt: lastPrompt,
            lastResponse: lastResponse,
            createdAt: messages.compactMap(\.timestamp).min() ?? fileMTime,
            modifiedAt: fileMTime,
            isChild: isChild,
            childType: childType,
            parentID: nil,
            model: model,
            toolCalls: [],
            tokensUsed: nil,
            summary: nil,
            contentHash: HolyArchiveContentHash.make(firstPrompt: firstPrompt, lastResponse: lastResponse),
            extra: [
                "settings_path": settings.path,
                "task_invocations": HolyArchiveJSON.string(taskInvocations) ?? "[]",
            ],
            resumeCommand: nil,
            messageCount: messages.count,
            turnCount: messages.filter { $0.role == .user }.count,
            fileMTime: fileMTime,
            indexedAt: .now,
            autoTags: []
        )
        session.resumeCommand = resumeCommand(for: session)
        return (session, messages)
    }

    func resumeCommand(for session: HolyArchiveSession) -> String? {
        guard HolyRestoreCommandBuilder.isSafeProviderSessionID(session.id) else { return nil }
        return "droid --resume \(session.id)"
    }
}

// MARK: - Cursor

struct HolyCursorArchiveProvider: HolyArchiveProviding {
    let harness = HolyArchiveHarness.cursor
    let homeDirectory: URL

    var sessionsDirectory: URL {
        homeDirectory.appendingPathComponent("Library/Application Support/Cursor", isDirectory: true)
    }

    var cliSessionsDirectory: URL {
        homeDirectory.appendingPathComponent(".cursor/chats", isDirectory: true)
    }

    var isAvailable: Bool {
        FileManager.default.fileExists(atPath: databaseURL.path)
            || FileManager.default.fileExists(atPath: cliSessionsDirectory.path)
    }

    private var databaseURL: URL {
        sessionsDirectory.appendingPathComponent("User/globalStorage/state.vscdb")
    }

    func discoverSessionFiles() throws -> [URL] {
        // CLI and IDE histories are different native stores. An IDE composer id
        // alone is not proof that cursor-agent can resume that conversation.
        var files: [URL] = []
        for workspace in try HolyArchiveFiles.childDirectories(of: cliSessionsDirectory) {
            guard try workspace.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { continue }
            for thread in try HolyArchiveFiles.childDirectories(of: workspace) {
                guard UUID(uuidString: thread.lastPathComponent) != nil,
                      try thread.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { continue }
                let store = thread.appendingPathComponent("store.db")
                let values = try? store.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                if values?.isRegularFile == true, values?.isSymbolicLink != true { files.append(store) }
            }
        }
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return files.sorted { $0.path < $1.path } }
        let ideFiles = try HolyArchiveForeignSQLite.withReadOnlyDatabase(at: databaseURL, allowsCopyFallback: true) { database in
            let sql = "SELECT key FROM cursorDiskKV WHERE key LIKE 'backgroundComposerModalInputData:%';"
            return try HolyArchiveForeignSQLite.strings(database, sql: sql).compactMap { key in
                key.split(separator: ":", maxSplits: 1).last.map { id in
                    sessionsDirectory
                        .appendingPathComponent("sessions", isDirectory: true)
                        .appendingPathComponent("\(id).cursor")
                }
            }
        }
        let cliIDs = Set(try files.compactMap { try parseCLIStore(at: $0)?.0.id })
        return (files + ideFiles.filter { !cliIDs.contains($0.deletingPathExtension().lastPathComponent) })
            .sorted { $0.path < $1.path }
    }

    func modificationDate(for url: URL) throws -> Date {
        let database = url.lastPathComponent == "store.db" ? url : databaseURL
        let writeAheadLog = URL(fileURLWithPath: database.path + "-wal")
        let sidecar = url.deletingLastPathComponent().appendingPathComponent("meta.json")
        return try HolyArchiveFiles.newestModificationDate(
            for: [database, writeAheadLog] + (url.lastPathComponent == "store.db" ? [sidecar] : [])
        )
    }

    func parseSession(at url: URL) throws -> (HolyArchiveSession, [HolyArchiveMessage])? {
        if url.lastPathComponent == "store.db" { return try parseCLIStore(at: url) }
        let id = url.deletingPathExtension().lastPathComponent
        let stamp = try modificationDate(for: url)
        return try HolyArchiveForeignSQLite.withReadOnlyDatabase(at: databaseURL, allowsCopyFallback: true) { database in
            guard let inputData = try HolyArchiveForeignSQLite.value(
                database,
                sql: "SELECT value FROM cursorDiskKV WHERE key = ? LIMIT 1;",
                text: "backgroundComposerModalInputData:\(id)"
            ),
            let input = HolyArchiveJSON.object(from: inputData)
            else { return nil }
            let composer = input.dictionary("composerData") ?? input
            let richText = composer["richText"] ?? input["richText"]
            let firstPrompt = Self.lexicalText(richText)
            guard !firstPrompt.isEmpty else { return nil }
            let detailsData = try HolyArchiveForeignSQLite.value(
                database,
                sql: "SELECT value FROM cursorDiskKV WHERE key = ? LIMIT 1;",
                text: "bcCachedDetails:\(id)"
            )
            let details = detailsData.flatMap(HolyArchiveJSON.object(from:)) ?? [:]
            let referencedPath = Self.referencedFilePath(in: richText)
                ?? HolyArchiveJSON.findFirstString(key: "fsPath", in: input)
            let projectPath = referencedPath.map(Self.projectRoot(for:))
            let lastResponse = HolyArchiveJSON.firstString(in: details, keys: ["lastResponse", "last_response"]) ?? ""
            let model = HolyArchiveJSON.firstString(in: details, keys: ["model", "modelName"])
            var messages = [HolyArchiveMessage(
                id: "\(id)_0",
                sessionID: id,
                role: .user,
                content: firstPrompt,
                timestamp: stamp,
                sequence: 0
            )]
            if !lastResponse.isEmpty {
                messages.append(.init(
                    id: "\(id)_1",
                    sessionID: id,
                    role: .assistant,
                    content: lastResponse,
                    timestamp: stamp,
                    sequence: 1
                ))
            }
            let automated = HolyArchiveText.automatedSessionType(firstPrompt)
            let project = HolyArchiveProjectIdentity(
                candidatePath: projectPath,
                homeDirectory: homeDirectory
            )
            let session = HolyArchiveSession(
                id: id,
                harness: harness,
                rawPath: url.path,
                projectPath: project.path,
                projectName: project.name,
                title: HolyArchiveText.preview(firstPrompt.holyArchiveFirstLine ?? "Cursor Session", limit: 80),
                firstPrompt: firstPrompt,
                lastPrompt: firstPrompt,
                lastResponse: HolyArchiveText.preview(lastResponse, limit: 2_000),
                createdAt: stamp,
                modifiedAt: stamp,
                isChild: automated != nil,
                childType: automated,
                parentID: nil,
                model: model,
                toolCalls: [],
                tokensUsed: nil,
                summary: nil,
                contentHash: HolyArchiveContentHash.make(firstPrompt: firstPrompt, lastResponse: lastResponse),
                extra: [:],
                // An IDE composer id does not prove native CLI resume capability.
                resumeCommand: nil,
                messageCount: messages.count,
                turnCount: 1,
                fileMTime: stamp,
                indexedAt: .now,
                autoTags: []
            )
            return (session, messages)
        }
    }

    func resumeCommand(for session: HolyArchiveSession) -> String? {
        guard session.extra["cursor_store"] == "cli", UUID(uuidString: session.id) != nil else { return nil }
        return "cursor-agent --resume \(session.id)"
    }

    private func parseCLIStore(at url: URL) throws -> (HolyArchiveSession, [HolyArchiveMessage])? {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        return try HolyArchiveForeignSQLite.withReadOnlyDatabase(at: url) { database in
            // Cursor 2026.12.15 stores its native metadata as hex-encoded UTF-8
            // JSON in meta[0]. The transcript blobs are not a JSON transcript.
            guard let raw = try HolyArchiveForeignSQLite.value(database,
                sql: "SELECT value FROM meta WHERE key = ? LIMIT 1;", text: "0"),
                  let hex = String(data: raw, encoding: .utf8), hex.count <= 2_000_000,
                  hex.count.isMultiple(of: 2) else { return nil }
            let chars = Array(hex.utf8)
            var data = Data()
            for index in stride(from: 0, to: chars.count, by: 2) {
                guard let byte = UInt8(String(decoding: chars[index..<(index + 2)], as: UTF8.self), radix: 16) else { return nil }
                data.append(byte)
            }
            guard let metadata = HolyArchiveJSON.object(from: data),
                  let id = metadata.string("agentId"), UUID(uuidString: id) != nil,
                  id == url.deletingLastPathComponent().lastPathComponent else { return nil }
            let stamp = try modificationDate(for: url)
            let title = metadata.string("name") ?? "Cursor CLI conversation"
            // Cursor's own sidecar declares cwd. Check it against the native
            // workspace directory digest; never turn the digest into a path.
            let sidecarURL = url.deletingLastPathComponent().appendingPathComponent("meta.json")
            let sidecarIsLink = (try? sidecarURL.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
            let sidecar = sidecarIsLink ? nil : (try? HolyArchiveJSON.object(at: sidecarURL))
            var project = HolyArchiveProjectIdentity(candidatePath: nil, homeDirectory: homeDirectory)
            if let cwd = sidecar?.string("cwd"), cwd.hasPrefix("/") {
                let path = URL(fileURLWithPath: cwd).standardizedFileURL.path
                let digest = Insecure.MD5.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
                if digest == url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent {
                    project = .init(candidatePath: path, homeDirectory: homeDirectory)
                }
            }
            var session = HolyArchiveSession(
                id: id, harness: harness, rawPath: url.path, projectPath: project.path,
                projectName: project.name, title: title,
                firstPrompt: "", lastPrompt: "", lastResponse: "",
                createdAt: HolyArchiveDate.parse(metadata["createdAt"]) ?? stamp, modifiedAt: stamp,
                isChild: metadata.dictionary("subagentInfo") != nil,
                childType: metadata.dictionary("subagentInfo")?.string("typeName"),
                parentID: metadata.dictionary("subagentInfo")?.string("parentAgentId"),
                model: metadata.string("lastUsedModel"), toolCalls: [], tokensUsed: nil, summary: nil,
                contentHash: HolyArchiveContentHash.make(firstPrompt: title, lastResponse: ""),
                extra: ["cursor_store": "cli", "transcript_status": "metadata-only"], resumeCommand: nil,
                messageCount: 0, turnCount: 0, fileMTime: stamp, indexedAt: .now, autoTags: []
            )
            session.resumeCommand = resumeCommand(for: session)
            return (session, [])
        }
    }

    private static func projectRoot(for referencedPath: String) -> String {
        let file = URL(fileURLWithPath: referencedPath).standardizedFileURL
        var candidate = file.deletingLastPathComponent()
        let fileManager = FileManager.default
        while candidate.path != "/" {
            if fileManager.fileExists(atPath: candidate.appendingPathComponent(".git").path)
                || fileManager.fileExists(atPath: candidate.appendingPathComponent("package.json").path) {
                return candidate.path
            }
            candidate.deleteLastPathComponent()
        }
        return file.deletingLastPathComponent().path
    }

    private static func referencedFilePath(in value: Any?) -> String? {
        if let raw = value as? String,
           let data = raw.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) {
            return HolyArchiveJSON.findFirstString(key: "fsPath", in: object)
        }
        guard let value else { return nil }
        return HolyArchiveJSON.findFirstString(key: "fsPath", in: value)
    }

    private static func lexicalText(_ value: Any?) -> String {
        let root: Any?
        if let raw = value as? String,
           let data = raw.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) {
            root = object
        } else {
            root = value
        }
        var parts: [String] = []
        func walk(_ node: Any?) {
            if let dictionary = node as? [String: Any] {
                if let text = dictionary["text"] as? String { parts.append(text) }
                if let mention = dictionary["name"] as? String,
                   dictionary["type"] as? String == "mention" { parts.append("@\(mention)") }
                if let children = dictionary["children"] as? [Any] { children.forEach(walk) }
                if let nested = dictionary["root"] { walk(nested) }
            } else if let array = node as? [Any] {
                array.forEach(walk)
            }
        }
        walk(root)
        return parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - OpenCode

/// OpenCode 2.x keeps every conversation in `opencode.db`: `session_v2`,
/// `session_message` and `session_part`. The 1.x tables (`session`,
/// `message`, `part`) and the `storage/` JSON tree are not read.
struct HolyOpenCodeArchiveProvider: HolyArchiveProviding {
    let harness = HolyArchiveHarness.opencode
    let homeDirectory: URL

    var sessionsDirectory: URL {
        homeDirectory.appendingPathComponent(".local/share/opencode", isDirectory: true)
    }

    private var databaseURL: URL { sessionsDirectory.appendingPathComponent("opencode.db") }

    /// Names rows, not files. The archive keys its existing OpenCode sessions
    /// by this spelling, so changing it would re-index every one of them.
    private func virtualURL(id: String) -> URL {
        sessionsDirectory.appendingPathComponent("storage/sessions/\(id).opencode")
    }

    func discoverSessionFiles() throws -> [URL] {
        try withSessionStore { database in
            try HolyArchiveForeignSQLite.strings(database, sql: "SELECT id FROM session_v2 ORDER BY id;")
        }?.map(virtualURL) ?? []
    }

    /// The store narrows by the session's working directory. Without a store
    /// there are no sessions, which is an empty answer, not an unknown one.
    func discoverSessionFiles(forProjectPath projectPath: String) throws -> [URL]? {
        try withSessionStore { database in
            var ids: [String] = []
            try HolyArchiveForeignSQLite.query(
                database,
                sql: "SELECT id FROM session_v2 WHERE directory = ? ORDER BY id;",
                text: projectPath
            ) { statement in
                if let id = HolyArchiveForeignSQLite.text(statement, 0) { ids.append(id) }
            }
            return ids
        }?.map(virtualURL) ?? []
    }

    func modificationDate(for url: URL) throws -> Date {
        let updated = try withSessionStore { database in
            var result: Date?
            try HolyArchiveForeignSQLite.query(
                database,
                sql: "SELECT time_updated FROM session_v2 WHERE id = ?;",
                text: url.deletingPathExtension().lastPathComponent
            ) { statement in
                result = Self.date(statement, 0)
            }
            return result
        }
        guard let updated = updated ?? nil else { throw CocoaError(.fileNoSuchFile) }
        return updated
    }

    func parseSession(at url: URL) throws -> (HolyArchiveSession, [HolyArchiveMessage])? {
        let id = url.deletingPathExtension().lastPathComponent
        let parsed = try withSessionStore { database -> (HolyArchiveSession, [HolyArchiveMessage])? in
            let transcript = try transcript(id: id, in: database)
            guard !transcript.messages.isEmpty else { return nil }
            var session: HolyArchiveSession?
            try HolyArchiveForeignSQLite.query(
                database,
                sql: """
                SELECT parent_id, directory, title, model, agent, time_created, time_updated,
                       tokens_input + tokens_output + tokens_reasoning
                FROM session_v2 WHERE id = ?;
                """,
                text: id
            ) { statement in
                session = makeSession(id: id, url: url, transcript: transcript, row: statement)
            }
            return session.map { ($0, transcript.messages) }
        }
        return parsed ?? nil
    }

    /// `--standalone` keeps the conversation in the pane's own process; see
    /// `HolyRestoreCommandBuilder.resumeArguments`.
    func resumeCommand(for session: HolyArchiveSession) -> String? {
        "opencode --standalone --session \(session.id)"
    }

    private struct Transcript {
        var messages: [HolyArchiveMessage] = []
        var tools = Set<String>()
        var model: String?
        var agent: String?
    }

    /// Nil when there is no database, or when it predates `session_v2`. Any
    /// other failure is thrown, so an unreadable store is never mistaken for
    /// an empty one.
    private func withSessionStore<T>(_ body: (OpaquePointer) throws -> T) throws -> T? {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return nil }
        return try HolyArchiveForeignSQLite.withReadOnlyDatabase(at: databaseURL) { database in
            guard try !HolyArchiveForeignSQLite.strings(
                database,
                sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'session_v2';"
            ).isEmpty else { return nil }
            return try body(database)
        }
    }

    /// A user message carries its prompt in `session_message.data.text`. An
    /// assistant message carries blocks of one shape in one of two places:
    /// `session_part` rows for conversations held by 2.x, or inline in
    /// `session_message.data.content` for the ones 2.x carried over from 1.x.
    /// Measured on a live 2.5.1 store: 5,938 messages inline, 59 in parts,
    /// none in both. `seq` is the conversation order; timestamps can tie or
    /// run backwards.
    private func transcript(id: String, in database: OpaquePointer) throws -> Transcript {
        var partBlocks: [String: [[String: Any]]] = [:]
        try HolyArchiveForeignSQLite.query(
            database,
            sql: """
            SELECT message_id, data FROM session_part
            WHERE session_id = ? AND type IN ('text', 'tool') ORDER BY message_id, ordinal;
            """,
            text: id
        ) { statement in
            guard let messageID = HolyArchiveForeignSQLite.text(statement, 0),
                  let block = Self.object(statement, 1) else { return }
            partBlocks[messageID, default: []].append(block)
        }

        var transcript = Transcript()
        try HolyArchiveForeignSQLite.query(
            database,
            sql: """
            SELECT id, type, time_created, data FROM session_message
            WHERE session_id = ? AND type IN ('user', 'assistant') ORDER BY seq;
            """,
            text: id
        ) { statement in
            guard let messageID = HolyArchiveForeignSQLite.text(statement, 0),
                  let data = Self.object(statement, 3) else { return }
            let role = HolyArchiveJSON.role(HolyArchiveForeignSQLite.text(statement, 1))
            let content: String
            if role == .user {
                content = data.string("text") ?? ""
            } else {
                transcript.model = data.dictionary("model")?.string("id") ?? transcript.model
                transcript.agent = data.string("agent") ?? transcript.agent
                let blocks = (data["content"] as? [[String: Any]] ?? []) + partBlocks[messageID, default: []]
                transcript.tools.formUnion(
                    blocks.filter { $0.string("type") == "tool" }.compactMap { $0.string("name") }
                )
                content = blocks.filter { $0.string("type") == "text" }
                    .compactMap { $0.string("text")?.holyArchiveNilIfBlank }
                    .joined(separator: "\n")
            }
            guard content.holyArchiveNilIfBlank != nil else { return }
            transcript.messages.append(.init(
                id: messageID,
                sessionID: id,
                role: role,
                content: content,
                timestamp: Self.date(statement, 2),
                sequence: transcript.messages.count
            ))
        }
        return transcript
    }

    private func makeSession(
        id: String,
        url: URL,
        transcript: Transcript,
        row: OpaquePointer
    ) -> HolyArchiveSession {
        let messages = transcript.messages
        let parentID = HolyArchiveForeignSQLite.text(row, 0)?.holyArchiveNilIfBlank
        let model = Self.object(row, 3)?.string("id") ?? transcript.model
        let agent = HolyArchiveForeignSQLite.text(row, 4) ?? transcript.agent
        let modifiedAt = Self.date(row, 6)
        let tokens = Int(sqlite3_column_int64(row, 7))
        let firstPrompt = HolyArchiveText.firstRealPrompt(in: messages)
        let lastPrompt = HolyArchiveText.lastRealPrompt(in: messages)
        let lastResponse = HolyArchiveText.lastRealResponse(in: messages)
        let childType = parentID != nil
            ? Self.childType(for: firstPrompt)
            : HolyArchiveText.automatedSessionType(firstPrompt)
        let project = HolyArchiveProjectIdentity(
            candidatePath: HolyArchiveForeignSQLite.text(row, 1),
            homeDirectory: homeDirectory
        )
        let title = HolyArchiveForeignSQLite.text(row, 2)?.holyArchiveNilIfBlank
            ?? firstPrompt.split(separator: "\n").prefix(5)
                .map(String.init)
                .first(where: { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("<") })
                .map { HolyArchiveText.preview($0, limit: 80) }
            ?? "OpenCode Session"
        var session = HolyArchiveSession(
            id: id,
            harness: harness,
            rawPath: url.path,
            projectPath: project.path,
            projectName: project.name,
            title: title,
            firstPrompt: firstPrompt,
            lastPrompt: lastPrompt,
            lastResponse: lastResponse,
            createdAt: Self.date(row, 5),
            modifiedAt: modifiedAt,
            isChild: childType != nil,
            childType: childType,
            parentID: parentID,
            model: model,
            toolCalls: transcript.tools.sorted(),
            tokensUsed: tokens > 0 ? tokens : nil,
            summary: nil,
            contentHash: HolyArchiveContentHash.make(firstPrompt: firstPrompt, lastResponse: lastResponse),
            extra: ["agent": agent ?? ""],
            resumeCommand: nil,
            messageCount: messages.count,
            turnCount: messages.filter { $0.role == .user }.count,
            fileMTime: modifiedAt,
            indexedAt: .now,
            autoTags: []
        )
        session.resumeCommand = resumeCommand(for: session)
        return session
    }

    /// Every `time_*` column is milliseconds since 1970.
    private static func date(_ statement: OpaquePointer, _ index: Int32) -> Date {
        Date(timeIntervalSince1970: sqlite3_column_double(statement, index) / 1_000)
    }

    private static func object(_ statement: OpaquePointer, _ index: Int32) -> [String: Any]? {
        HolyArchiveForeignSQLite.text(statement, index).flatMap { HolyArchiveJSON.object(from: Data($0.utf8)) }
    }

    private static func childType(for prompt: String) -> String {
        let upper = String(prompt.prefix(500)).uppercased()
        if upper.contains("PROMETHEUS") { return "prometheus" }
        if upper.contains("SINGLE TASK ONLY") { return "single-task" }
        if upper.contains("OH-MY-OPENCODE") { return "oh-my-opencode" }
        if upper.contains("FILE-ANALYSIS") || prompt.hasPrefix("Analyze this file") { return "file-analysis" }
        return "worker"
    }
}

// MARK: - Shared provider helpers

enum HolyArchiveContentHash {
    static func make(firstPrompt: String, lastResponse: String) -> String {
        let input = String(firstPrompt.prefix(500)) + "|" + String(lastResponse.prefix(500))
        let digest = Insecure.MD5.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(12).description
    }
}

private enum HolyArchiveFiles {
    static func childDirectories(of url: URL) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsPackageDescendants]
        ).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    static func files(in url: URL, extension fileExtension: String) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsPackageDescendants]
        ).filter { $0.pathExtension.lowercased() == fileExtension.lowercased() }
    }

    static func recursiveFiles(in url: URL, extension fileExtension: String) throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsPackageDescendants]
        ) else { return [] }
        return enumerator.compactMap { $0 as? URL }
            .filter { $0.pathExtension.lowercased() == fileExtension.lowercased() }
            .sorted { $0.path < $1.path }
    }

    static func newestModificationDate(for urls: [URL]) throws -> Date {
        let dates = urls.compactMap {
            try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
        guard let newest = dates.max() else {
            throw CocoaError(.fileNoSuchFile)
        }
        return newest
    }
}

private enum HolyArchiveJSON {
    static func object(at url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let object = object(from: data) else { throw CocoaError(.fileReadCorruptFile) }
        return object
    }

    static func object(from data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func lines(at url: URL) throws -> [[String: Any]] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let value = String(data: data, encoding: .utf8) else { return [] }
        return value.split(separator: "\n").compactMap { line in
            object(from: Data(line.utf8))
        }
    }

    static func string(_ object: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func role(_ value: String?) -> HolyArchiveMessageRole {
        HolyArchiveMessageRole(rawValue: value ?? "") ?? .unknown
    }

    static func firstString(in object: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = object[key] as? String, !value.isEmpty { return value }
        }
        return nil
    }

    static func messageContent(_ value: Any?, includeToolResults: Bool) -> String {
        if let string = value as? String {
            return string.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<system-reminder>")
                ? ""
                : string
        }
        guard let blocks = value as? [Any] else {
            return value.map { String(describing: $0) } ?? ""
        }
        return blocks.compactMap { block -> String? in
            if let string = block as? String { return string }
            guard let object = block as? [String: Any] else { return nil }
            if object.string("type") == "text",
               let text = object.string("text"),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<system-reminder>") {
                return text
            }
            if includeToolResults, object.string("type") == "tool_result" {
                let content = String(describing: object["content"] ?? "")
                return "(tool_result: \(String(content.prefix(50)))...)"
            }
            return nil
        }.joined(separator: " ")
    }

    static func responseItemContent(_ value: Any?, role: HolyArchiveMessageRole) -> String {
        guard let blocks = value as? [[String: Any]] else { return messageContent(value, includeToolResults: role != .user) }
        let desired = role == .user ? "input_text" : "output_text"
        return blocks.compactMap { block in
            guard block.string("type") == desired || block.string("type") == "text" else { return nil }
            return block.string("text")
        }.joined(separator: "\n")
    }

    static func findFirstString(key: String, in value: Any) -> String? {
        if let object = value as? [String: Any] {
            if let result = object[key] as? String { return result }
            for nested in object.values {
                if let result = findFirstString(key: key, in: nested) { return result }
            }
        } else if let array = value as? [Any] {
            for nested in array {
                if let result = findFirstString(key: key, in: nested) { return result }
            }
        }
        return nil
    }
}

private extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String? { self[key] as? String }
    func bool(_ key: String) -> Bool { self[key] as? Bool ?? false }
    func dictionary(_ key: String) -> [String: Any]? { self[key] as? [String: Any] }
}

private extension String {
    func firstMatch(_ pattern: String, group: Int) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(
                in: self,
                range: NSRange(startIndex..<endIndex, in: self)
              ),
              group < match.numberOfRanges,
              let range = Range(match.range(at: group), in: self)
        else { return nil }
        return String(self[range])
    }
}

private enum HolyArchiveForeignSQLite {
    static func withReadOnlyDatabase<T>(
        at url: URL,
        allowsCopyFallback: Bool = false,
        _ body: (OpaquePointer) throws -> T
    ) throws -> T {
        do {
            return try withReadOnlyForeignStore(at: url, body)
        } catch {
            guard allowsCopyFallback else { throw error }
            return try withTemporaryCopy(of: url, includeWAL: true, body)
        }
    }

    private static func withReadOnlyForeignStore<T>(
        at url: URL,
        _ body: (OpaquePointer) throws -> T
    ) throws -> T {
        let shmURL = URL(fileURLWithPath: url.path + "-shm")
        if FileManager.default.fileExists(atPath: shmURL.path) {
            do {
                return try withOpenDatabase(at: url, immutable: false, body)
            } catch let error as NSError
                where error.domain == "HolyArchiveSQLite" && error.code == Int(SQLITE_CANTOPEN) {
                // Writer closed cleanly and unlinked -shm between the check and prepare.
            }
        }
        let walURL = URL(fileURLWithPath: url.path + "-wal")
        if hasNonEmptyFile(at: walURL) {
            // Crashed writer left uncheckpointed WAL frames without -shm. Replay
            // in a temporary directory with query_only=ON so the foreign store
            // never receives sidecar files from Holy.
            return try withTemporaryCopy(of: url, includeWAL: true, body)
        }
        return try withOpenDatabase(at: url, immutable: true, body)
    }

    private static func withTemporaryCopy<T>(
        of url: URL,
        includeWAL: Bool,
        _ body: (OpaquePointer) throws -> T
    ) throws -> T {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-archive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let copy = tempDir.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: copy)
        let walSource = URL(fileURLWithPath: url.path + "-wal")
        let copiedWAL = includeWAL && hasNonEmptyFile(at: walSource)
        if copiedWAL {
            try FileManager.default.copyItem(
                at: walSource,
                to: URL(fileURLWithPath: copy.path + "-wal")
            )
            var database: OpaquePointer?
            let result = sqlite3_open_v2(copy.path, &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
            guard result == SQLITE_OK, let database else {
                if let database { sqlite3_close_v2(database) }
                throw CocoaError(.fileReadUnknown)
            }
            defer { sqlite3_close_v2(database) }
            guard sqlite3_exec(database, "PRAGMA query_only = ON;", nil, nil, nil) == SQLITE_OK else {
                throw error(database)
            }
            return try body(database)
        }
        return try withOpenDatabase(at: copy, immutable: true, body)
    }

    private static func hasNonEmptyFile(at url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return size > 0
    }

    private static func sqliteImmutableURI(for url: URL) -> String {
        let escaped = url.path
            .replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: "?", with: "%3f")
            .replacingOccurrences(of: "#", with: "%23")
        return "file:\(escaped)?immutable=1"
    }

    static func query(
        _ database: OpaquePointer,
        sql: String,
        text binding: String? = nil,
        row: (OpaquePointer) throws -> Void
    ) throws {
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(database, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK, let statement else { throw error(database) }
        defer { sqlite3_finalize(statement) }
        if let binding {
            guard sqlite3_bind_text(statement, 1, binding, -1, sqliteTransientDestructorArchive) == SQLITE_OK else {
                throw error(database)
            }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try row(statement)
            case SQLITE_DONE: return
            default: throw error(database)
            }
        }
    }

    static func strings(_ database: OpaquePointer, sql: String) throws -> [String] {
        var result: [String] = []
        try query(database, sql: sql) { statement in
            if let value = text(statement, 0) { result.append(value) }
        }
        return result
    }

    static func value(
        _ database: OpaquePointer,
        sql: String,
        text binding: String
    ) throws -> Data? {
        var result: Data?
        try query(database, sql: sql, text: binding) { statement in
            guard result == nil else { return }
            let count = Int(sqlite3_column_bytes(statement, 0))
            guard count > 0, let bytes = sqlite3_column_blob(statement, 0) else { return }
            result = Data(bytes: bytes, count: count)
        }
        return result
    }

    static func text(_ statement: OpaquePointer, _ index: Int32) -> String? {
        sqlite3_column_text(statement, index).map { String(cString: $0) }
    }

    private static func withOpenDatabase<T>(
        at url: URL,
        immutable: Bool,
        _ body: (OpaquePointer) throws -> T
    ) throws -> T {
        var database: OpaquePointer?
        let target = immutable ? sqliteImmutableURI(for: url) : url.path
        let flags = immutable
            ? (SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX)
            : (SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX)
        let result = sqlite3_open_v2(target, &database, flags, nil)
        guard result == SQLITE_OK, let database else {
            if let database { sqlite3_close_v2(database) }
            throw CocoaError(.fileReadUnknown)
        }
        defer { sqlite3_close_v2(database) }
        return try body(database)
    }

    private static func error(_ database: OpaquePointer) -> Error {
        NSError(
            domain: "HolyArchiveSQLite",
            code: Int(sqlite3_errcode(database)),
            userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database))]
        )
    }
}

private let sqliteTransientDestructorArchive = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
