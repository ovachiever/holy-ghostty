import Darwin
import Foundation

// Fresh Lead: replace a tired lead in place with a clean
// conversation and warm it up over three loose, open-ended rounds. Nothing
// from the outgoing conversation crosses over: no summary, no prose handoff,
// no memory dump. A baton anchors the new lead onto the old blind spots.

/// The three cold-boot rounds. The defaults are the work order's exact loose
/// prompts; `~/.agent-do/holy/fresh-lead.yaml` may replace any of them.
struct HolyFreshLeadPrompts: Codable, Equatable, Sendable {
    static let round1Default = "review this repo through the code, recent commits, the live manna board (tracks, open/blocked items, and any federated estate), and live coord peers/drops; don't rely on static documents unless timestamped in the past 60 days, and take your time with open-ended discovery of how everything works and where every active lane stands right now"
    static let round2Default = "explain to me what this all is, in detail, without all the technical work or commits: I'm asking the meaning of what we're building, in plain language, so I know you deeply understand the vision"
    static let round3Default = "you are the Lead orchestrator for this workspace — register 'agent-do coord role set overseer' now and lock in how you operate: (1) you NEVER build product code on main and NEVER offer 'file & build' yourself — you design and file Manna tickets, dispatch isolated workers, answer worker coord questions directly on coord without asking me to relay, independently verify finished branches in a disposable scratch worktree (never running git/build/test inside a worker's live worktree), and merge accepted commits onto main; (2) you NEVER create schedule timers, cron jobs, or sleep loops to check on workers or wait for manna done — end your turn idle with zero running background tasks (or run one background 'agent-do coord watch --items <ids>' if unmanaged); (3) never install or restart the live app without my explicit go-ahead. With those rules locked in, give me our real-time war plan in plain language: where we've been, where we're going, where we're at, and what's next"

    static let standard = HolyFreshLeadPrompts(round1: round1Default, round2: round2Default, round3: round3Default)
    static let overrideRelativePath = ".agent-do/holy/fresh-lead.yaml"

    var round1: String
    var round2: String
    var round3: String
    /// Why an override file was not (fully) used, for the hover text.
    var overrideNote: String?

    func prompt(round: Int) -> String? {
        switch round {
        case 1: return round1
        case 2: return round2
        case 3: return round3
        default: return nil
        }
    }

    /// The defaults, with any round the override file names replaced. An
    /// unreadable or malformed file changes nothing and says why.
    static func load(home: URL) -> HolyFreshLeadPrompts {
        let url = home.appendingPathComponent(overrideRelativePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return standard }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            var prompts = standard
            prompts.overrideNote = "\(overrideRelativePath) could not be read; using the default rounds"
            return prompts
        }
        return parse(text)
    }

    /// The override grammar: top-level `round1:`, `round2:`, `round3:` keys,
    /// each a plain or quoted scalar or a `|` / `>` block. `#` comment lines
    /// and blank lines are ignored; any other top-level key is refused.
    static func parse(_ text: String) -> HolyFreshLeadPrompts {
        var prompts = standard
        var values: [String: String] = [:]
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard !line.hasPrefix(" "), !line.hasPrefix("\t"), let colon = line.firstIndex(of: ":") else {
                prompts.overrideNote = "\(overrideRelativePath) is not in the round1/round2/round3 form; using the default rounds"
                return prompts
            }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            guard ["round1", "round2", "round3"].contains(key) else {
                prompts.overrideNote = "\(overrideRelativePath) has an unknown key \(key); using the default rounds"
                return prompts
            }
            let rest = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if rest == "|" || rest == ">" {
                var block: [String] = []
                while index < lines.count, lines[index].isEmpty || lines[index].hasPrefix(" ") || lines[index].hasPrefix("\t") {
                    block.append(lines[index])
                    index += 1
                }
                let indent = block.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    .map { $0.prefix(while: { $0 == " " || $0 == "\t" }).count }.min() ?? 0
                let body = block.map { $0.count >= indent ? String($0.dropFirst(indent)) : "" }
                values[key] = (rest == "|" ? body.joined(separator: "\n") : body.joined(separator: " "))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                values[key] = unquoted(rest)
            }
        }
        for (key, value) in values where !value.isEmpty {
            switch key {
            case "round1": prompts.round1 = value
            case "round2": prompts.round2 = value
            default: prompts.round3 = value
            }
        }
        return prompts
    }

    private static func unquoted(_ value: String) -> String {
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            return String(value.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
        }
        if value.count >= 2, value.hasPrefix("'"), value.hasSuffix("'") {
            return String(value.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        return value
    }
}

enum HolyFreshLeadError: LocalizedError, Equatable {
    case unsupportedRuntime(HolySessionRuntime)
    case notTmux
    case noWorkingDirectory
    case modelUnknown(HolySessionRuntime)
    case effortUnknown(HolySessionRuntime, String?)
    case alreadyReplacing
    case killFailed(String)
    case launchFailed

    var errorDescription: String? {
        switch self {
        case let .unsupportedRuntime(runtime):
            return "Fresh Lead supports Claude Code, Codex, Antigravity, OpenCode, Droid, Cursor and Amp sessions; this row runs \(runtime.displayName)."
        case .notTmux:
            return "Fresh Lead needs a tmux-backed lead so the outgoing session can be closed exactly."
        case .noWorkingDirectory:
            return "Holy does not know this lead's repository directory, so it opened nothing."
        case let .modelUnknown(runtime):
            return "Holy has not observed which model this \(runtime.displayName) lead runs. Fresh Lead keeps the model unchanged, so it opened nothing."
        case let .effortUnknown(runtime, value):
            let seen = value.map { " (saw \($0))" } ?? ""
            return "Holy has not observed a usable effort for this \(runtime.displayName) lead\(seen). Fresh Lead keeps the effort unchanged, so it opened nothing."
        case .alreadyReplacing:
            return "A Fresh Lead is already replacing this session."
        case let .killFailed(message):
            return "The outgoing lead was not closed, so no new lead was opened. \(message)"
        case .launchFailed:
            return "Holy could not open the fresh lead session; your current session was left untouched."
        }
    }
}

/// Everything a fresh lead keeps from the session it is spawned from: the
/// slot's title, repository directory, host, and tmux server, while pinning
/// the new Lead to Antigravity (`gemini-4-carbon`, `medium` effort).
struct HolyFreshLeadLaunchPlan: Equatable {
    /// Fresh Lead admission is independent of the Board's worker staffing catalog.
    static let sourceRuntimes: Set<HolySessionRuntime> = [
        .claude, .codex, .antigravity, .opencode, .droid, .cursor, .amp,
    ]
    static let pinnedLeadRuntime: HolySessionRuntime = .antigravity
    static let pinnedLeadModel = "gemini-4-carbon"
    static let pinnedLeadEffort: HolyMannaWorkerLevel = .med

    let title: String
    let runtime: HolySessionRuntime
    let model: String?
    let effort: HolyMannaWorkerLevel?
    let workingDirectory: String
    let transport: HolySessionTransportSpec
    let tmuxSocketName: String?

    var remoteHost: String? { transport.isRemote ? transport.normalized.sshDestination : nil }

    private static let antigravityDisplayModels: [String: String] = [
        "gemini 4 carbon": "gemini-4-carbon",
        "gemini 4 neon": "gemini-4-neon",
        "gemini 4 hydrogen": "gemini-4-hydrogen",
        "orchestrator (carbon)": "gemini-pro-orchestrator",
        "orchestrator (neon)": "gemini-pro-orchestrator-neon",
        "orchestrator (argon)": "gemini-pro-orchestrator-argon",
        "claude opus 5.5": "claude-opus-5-5",
        "claude sonnet 5.5": "claude-sonnet-5-5",
    ]

    /// - Parameters:
    ///   - selection: observed model evidence on the source session (unused while
    ///     Fresh Lead is pinned to Antigravity `gemini-4-carbon` `medium`).
    ///   - workingDirectory: the live pane directory, else the launch directory.
    static func make(
        runtime: HolySessionRuntime,
        launchSpec: HolySessionLaunchSpec,
        selection _: HolySessionModelSelection?,
        workingDirectory: String?,
        isLead: Bool = false
    ) throws -> HolyFreshLeadLaunchPlan {
        guard sourceRuntimes.contains(runtime) || isLead else {
            throw HolyFreshLeadError.unsupportedRuntime(runtime)
        }
        guard launchSpec.tmux != nil else { throw HolyFreshLeadError.notTmux }
        guard let directory = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines), directory.hasPrefix("/") else {
            throw HolyFreshLeadError.noWorkingDirectory
        }
        return .init(
            title: launchSpec.title,
            runtime: pinnedLeadRuntime,
            model: pinnedLeadModel,
            effort: pinnedLeadEffort,
            workingDirectory: directory,
            transport: launchSpec.transport.normalized,
            tmuxSocketName: launchSpec.tmux?.normalized.socketName
        )
    }

    static func isModelIdentifier(_ value: String) -> Bool {
        value.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._:/-]{0,127}\z"#, options: .regularExpression) != nil
    }

    static func level(_ effort: String) -> HolyMannaWorkerLevel? {
        let value = effort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value == "medium" ? .med : HolyMannaWorkerLevel(rawValue: value)
    }

    /// Translates Antigravity's suffixed model labels (`gemini-4-carbon-medium`)
    /// and footer/catalog display names (`Gemini 4 Carbon`, `Orchestrator (Carbon)`)
    /// into the base `--model` slug and optional `--effort` value `agy` accepts.
    static func parseAntigravityModelAndEffort(_ raw: String?) -> (model: String?, effort: String?) {
        guard var text = raw?.nilIfBlankFreshLead else { return (nil, nil) }
        var parenEffort: String?
        if let range = text.range(of: #"\s+\((low|med|medium|high|xhigh|max)\)\z"#,
                                  options: [.regularExpression, .caseInsensitive]) {
            let suffix = text[range].trimmingCharacters(in: .whitespaces)
            parenEffort = String(suffix.dropFirst().dropLast()).lowercased()
            text = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        let normalizedDisplay = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if let mapped = antigravityDisplayModels[normalizedDisplay] {
            return (mapped, parenEffort)
        }
        guard isModelIdentifier(text) else { return (nil, parenEffort) }
        if let range = text.range(of: #"-(low|med|medium|high|xhigh|max)\z"#,
                                  options: [.regularExpression, .caseInsensitive]) {
            let base = String(text[..<range.lowerBound])
            let suffix = String(text[range].dropFirst()).lowercased()
            if isModelIdentifier(base) {
                return (base, parenEffort ?? suffix)
            }
        }
        return (text, parenEffort)
    }

    /// `--model`, `--effort` and Codex's `model_reasoning_effort` as the
    /// outgoing lead was started with them, from its command or typed input.
    static func launchFlags(_ spec: HolySessionLaunchSpec) -> (model: String?, effort: String?) {
        let text = [spec.command, spec.initialInput].compactMap { $0 }.joined(separator: " ")
        let tokens = shellSplit(text) ?? text.split(whereSeparator: { $0.isWhitespace }).map {
            String($0).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        }
        var model: String?
        var effort: String?
        for (index, token) in tokens.enumerated() {
            let next = index + 1 < tokens.count ? tokens[index + 1] : nil
            if token == "--model" { model = next } else if token.hasPrefix("--model=") { model = String(token.dropFirst(8)) }
            if token == "--effort" { effort = next } else if token.hasPrefix("--effort=") { effort = String(token.dropFirst(9)) }
            if token.hasPrefix("model_reasoning_effort=") {
                effort = String(token.dropFirst("model_reasoning_effort=".count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "'\"\\"))
            }
        }
        return (model, effort)
    }

    /// Splits a POSIX-style shell command into unquoted argv tokens; returns
    /// nil when quotes or trailing escapes are unfinished.
    static func shellSplit(_ command: String) -> [String]? {
        var tokens: [String] = []
        var current = ""
        var inToken = false
        var quote: Character?
        var escaping = false
        for char in command {
            if escaping {
                current.append(char)
                inToken = true
                escaping = false
                continue
            }
            if let activeQuote = quote {
                if char == activeQuote {
                    quote = nil
                } else if char == "\\", activeQuote == "\"" {
                    escaping = true
                } else {
                    current.append(char)
                }
                continue
            }
            if char == "\\" {
                escaping = true
                inToken = true
            } else if char == "'" || char == "\"" {
                quote = char
                inToken = true
            } else if char.isWhitespace {
                if inToken {
                    tokens.append(current)
                    current = ""
                    inToken = false
                }
            } else {
                current.append(char)
                inToken = true
            }
        }
        guard quote == nil, !escaping else { return nil }
        if inToken { tokens.append(current) }
        return tokens
    }

    /// The fresh session: a clean conversation whose only input is Round 1,
    /// carried as one startup argument (the board worker's launch shape,
    /// never terminal keystrokes). It shares no conversation id with the
    /// outgoing lead.
    func launchSpec(executablePath: String, round1: String) -> HolySessionLaunchSpec {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: title)
        spec.runtime = runtime
        spec.objective = "Fresh Lead"
        let createdMillis = Int64(Date().timeIntervalSince1970 * 1_000)
        spec.isLead = true
        spec.leadUpdatedAtMilliseconds = createdMillis
        spec.note = HolyFreshLeadWarmup.initialSessionNote
        spec.noteUpdatedAtMilliseconds = createdMillis
        spec.workingDirectory = workingDirectory
        spec.transport = transport
        spec.tmux?.socketName = tmuxSocketName ?? HolySessionTmuxSpec.defaultSocketName
        spec.tmux?.sessionName = "holy-lead-\(UUID().uuidString.lowercased())"
        spec.providerSessionID = nil
        var runtimeArguments: [String] = []
        if let model {
            runtimeArguments += ["--model", model]
        }
        if let effort {
            if runtime == .codex {
                runtimeArguments += ["-c", "model_reasoning_effort=\"\(effort.effort)\""]
            } else {
                runtimeArguments += ["--effort", effort.effort]
            }
        }
        if runtime == .codex {
            runtimeArguments += HolyRestoreCommandBuilder.codexUnattendedLaunchOverrides
        }
        let arguments = [executablePath] + runtimeArguments
            + (runtime == .antigravity ? ["--prompt-interactive", round1] : ["--", round1])
        let quote: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let nativeCommand = arguments.map(quote).joined(separator: " ")
        let binaryDirectory = URL(fileURLWithPath: executablePath).deletingLastPathComponent().path
        // exec makes the harness the pane process: the follow-up channel
        // verifies the runtime pid against the pane.
        spec.command = runtime == .antigravity ? nativeCommand
            : "export PATH=\(quote(binaryDirectory)):\"/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH\"; exec " + nativeCommand
        spec.initialInput = nil
        return spec
    }
}

/// What the warm-up reads about the fresh session: hook lifecycle and the
/// harness identity. Never screen text.
struct HolyFreshLeadEvidence: Equatable, Sendable {
    var lifecycle: HolyAgentLifecycleState?
    var occurredAt: Date?
    var reasonCode: String?
    var harnessSessionID: String?
}

/// The three-round cold boot, bound to one fresh session. Each later round
/// fires at most once, only after the previous round actually ran (entered
/// `working`, or finished after it was sent) and then settled.
struct HolyFreshLeadWarmup: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Equatable, Sendable {
        case round1Sent, round2Pending, round2Sent, round3Pending, round3Sent, completed
    }

    static let initialSessionNote = "Round 1/3 · code & commits"
    static let antigravitySettleInterval: TimeInterval = 2

    enum Step: Equatable, Sendable {
        case none
        case deliver(round: Int, prompt: String, requestID: String)
    }

    enum DeliveryOutcome: Equatable, Sendable {
        /// The frame reached the runtime's own channel (a socket write).
        case submitted(evidence: String)
        /// Positive non-delivery: safe to try again with a new request id.
        case notSent(reason: String)
        /// The channel may have been touched; never resent.
        case unknown(evidence: String)
    }

    private enum CodingKeys: String, CodingKey {
        case sessionID
        case prompts
        case settleInterval
        case phase
        case conversationID
        case roundSentAt
        case roundSawWorking
        case deliveryInFlight
        case attempt
        case hold
        case failure
        case receipts
    }

    let sessionID: UUID
    let prompts: HolyFreshLeadPrompts
    var settleInterval: TimeInterval
    private(set) var phase: Phase = .round1Sent
    /// The fresh conversation, pinned on its first published identity.
    private(set) var conversationID: String?
    private(set) var roundSentAt: Date
    private(set) var roundSawWorking = false
    private(set) var deliveryInFlight = false
    private(set) var attempt = 0
    private(set) var hold: String?
    private(set) var failure: String?
    private(set) var receipts: [String] = []

    init(
        sessionID: UUID,
        prompts: HolyFreshLeadPrompts,
        launchedAt: Date,
        settleInterval: TimeInterval = HolyCoordWakeReadinessPolicy.runtimeIdleInterval
    ) {
        self.sessionID = sessionID
        self.prompts = prompts
        self.settleInterval = settleInterval
        roundSentAt = launchedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(UUID.self, forKey: .sessionID)
        prompts = try container.decode(HolyFreshLeadPrompts.self, forKey: .prompts)
        settleInterval = try container.decodeIfPresent(TimeInterval.self, forKey: .settleInterval)
            ?? HolyCoordWakeReadinessPolicy.runtimeIdleInterval
        phase = try container.decode(Phase.self, forKey: .phase)
        conversationID = try container.decodeIfPresent(String.self, forKey: .conversationID)
        roundSentAt = try container.decode(Date.self, forKey: .roundSentAt)
        roundSawWorking = try container.decode(Bool.self, forKey: .roundSawWorking)
        deliveryInFlight = try container.decode(Bool.self, forKey: .deliveryInFlight)
        attempt = try container.decode(Int.self, forKey: .attempt)
        hold = try container.decodeIfPresent(String.self, forKey: .hold)
        failure = try container.decodeIfPresent(String.self, forKey: .failure)
        receipts = try container.decode([String].self, forKey: .receipts)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sessionID, forKey: .sessionID)
        try container.encode(prompts, forKey: .prompts)
        try container.encode(settleInterval, forKey: .settleInterval)
        try container.encode(phase, forKey: .phase)
        try container.encodeIfPresent(conversationID, forKey: .conversationID)
        try container.encode(roundSentAt, forKey: .roundSentAt)
        try container.encode(roundSawWorking, forKey: .roundSawWorking)
        try container.encode(deliveryInFlight, forKey: .deliveryInFlight)
        try container.encode(attempt, forKey: .attempt)
        try container.encodeIfPresent(hold, forKey: .hold)
        try container.encodeIfPresent(failure, forKey: .failure)
        try container.encode(receipts, forKey: .receipts)
    }

    var round: Int {
        switch phase {
        case .round1Sent: return 1
        case .round2Pending, .round2Sent: return 2
        case .round3Pending, .round3Sent, .completed: return 3
        }
    }

    var isFinished: Bool { phase == .completed || failure != nil }

    /// The quiet header text while the warm-up runs; nil once it completes.
    var statusText: String? {
        if let failure { return "Boot stopped · \(failure)" }
        switch phase {
        case .completed: return nil
        case .round1Sent, .round2Sent, .round3Sent: return "Booting \(round)/3"
        case .round2Pending, .round3Pending: return "Booting \(round)/3 · " + (hold.map { "held: \($0)" } ?? "queued")
        }
    }

    /// Human-readable sidebar session note tracking the Lead's cold-boot stage
    /// without repeating `"Lead"` under the `LEAD` badge, clearing to `nil`
    /// once all three rounds complete.
    var sessionNoteText: String? {
        if failure != nil { return "Warmup stopped" }
        switch phase {
        case .round1Sent: return Self.initialSessionNote
        case .round2Pending: return "Round 2/3 · \(hold ?? "queued")"
        case .round2Sent: return "Round 2/3 · vision"
        case .round3Pending: return "Round 3/3 · \(hold ?? "queued")"
        case .round3Sent: return "Round 3/3 · war plan"
        case .completed: return nil
        }
    }

    func restoredFromDisk() -> Self {
        var copy = self
        copy.deliveryInFlight = false
        return copy
    }

    static func requestID(sessionID: UUID, round: Int, attempt: Int) -> String {
        "wrq-" + sessionID.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
            + "0\(round)0" + String(attempt, radix: 16)
    }

    mutating func observe(_ evidence: HolyFreshLeadEvidence, now: Date) -> Step {
        guard !isFinished else { return .none }
        if let identity = evidence.harnessSessionID?.nilIfBlankFreshLead {
            if let pinned = conversationID {
                guard HolyHarnessSessionIdentity.matches(pinned, identity) else {
                    failure = "the slot now runs another conversation; no further rounds are sent"
                    return .none
                }
            } else {
                conversationID = identity
            }
        }
        guard let lifecycle = evidence.lifecycle else { return .none }
        if lifecycle == .ended {
            failure = "the lead's session ended during round \(round)"
            return .none
        }
        switch phase {
        case .round1Sent, .round2Sent, .round3Sent:
            let afterSend = (evidence.occurredAt ?? .distantPast) > roundSentAt
            switch lifecycle {
            case .working:
                if afterSend || phase == .round1Sent { roundSawWorking = true }
                hold = nil
                return .none
            case .needsUser:
                hold = "round \(round) is waiting on you"
                return .none
            case .failed where roundSawWorking || afterSend:
                failure = "round \(round) ended in a failed turn; later rounds were not sent"
                return .none
            case .idle where evidence.reasonCode == "user-canceled" && (roundSawWorking || afterSend):
                hold = "round \(round) was canceled"
                return .none
            case .finished, .idle:
                let ran = roundSawWorking ? true : (lifecycle == .finished && afterSend)
                guard ran else { return .none }
                advance()
                if phase == .completed { return .none }
            default:
                return .none
            }
            return pending(evidence, lifecycle: lifecycle, now: now)
        case .round2Pending, .round3Pending:
            return pending(evidence, lifecycle: lifecycle, now: now)
        case .completed:
            return .none
        }
    }

    /// Seconds until a finished round counts as settled, or nil when no
    /// timed re-check is needed.
    func settleRemaining(_ evidence: HolyFreshLeadEvidence, now: Date) -> TimeInterval? {
        guard !isFinished, !deliveryInFlight, phase == .round2Pending || phase == .round3Pending,
              let lifecycle = evidence.lifecycle, lifecycle == .finished || lifecycle == .failed,
              !isSettled(evidence, now: now) else { return nil }
        let age = now.timeIntervalSince(evidence.occurredAt ?? now)
        return max(0, settleInterval - age)
    }

    mutating func record(_ outcome: DeliveryOutcome, now: Date) {
        guard deliveryInFlight else { return }
        deliveryInFlight = false
        switch outcome {
        case let .submitted(evidence):
            phase = phase == .round2Pending ? .round2Sent : .round3Sent
            roundSentAt = now
            roundSawWorking = false
            attempt = 0
            hold = nil
            receipts.append("round \(round): \(evidence)")
        case let .notSent(reason):
            hold = reason
        case let .unknown(evidence):
            failure = "round \(round) delivery is uncertain (\(evidence)); it is never resent"
        }
    }

    private mutating func advance() {
        roundSawWorking = false
        hold = nil
        attempt = 0
        switch phase {
        case .round1Sent: phase = .round2Pending
        case .round2Sent: phase = .round3Pending
        case .round3Sent: phase = .completed
        default: break
        }
    }

    private mutating func pending(_ evidence: HolyFreshLeadEvidence, lifecycle: HolyAgentLifecycleState, now: Date) -> Step {
        guard !deliveryInFlight else { return .none }
        switch lifecycle {
        case .working:
            hold = "busy: another turn is running"
            return .none
        case .needsUser:
            hold = "waiting on you"
            return .none
        case .finished, .failed, .idle:
            guard isSettled(evidence, now: now) else {
                hold = "settling after round \(round - 1)"
                return .none
            }
            guard let prompt = prompts.prompt(round: round) else { return .none }
            attempt += 1
            deliveryInFlight = true
            return .deliver(round: round, prompt: prompt,
                            requestID: Self.requestID(sessionID: sessionID, round: round, attempt: attempt))
        case .ended:
            return .none
        }
    }

    func isSettled(_ evidence: HolyFreshLeadEvidence, now: Date) -> Bool {
        Self.isSettled(evidence, now: now, interval: settleInterval)
    }

    static func isSettled(
        _ evidence: HolyFreshLeadEvidence,
        now: Date,
        interval: TimeInterval = HolyCoordWakeReadinessPolicy.runtimeIdleInterval
    ) -> Bool {
        guard let lifecycle = evidence.lifecycle else { return false }
        if lifecycle == .idle || evidence.reasonCode == HolyCoordWakeReadinessPolicy.runtimeIdleReasonCode { return true }
        let age = now.timeIntervalSince(evidence.occurredAt ?? now)
        return age >= interval
    }
}

/// Holy's verified native follow-up channel per harness. Claude Code takes
/// the round through its own inbox socket (the Coord wake transport, which
/// re-verifies pane, pid, start time, conversation and lifecycle on the host
/// before it writes). Antigravity delivers Rounds 2 and 3 via Option 1
/// Always-Terminal Reload (`agy --conversation <id> --prompt-interactive <round>`
/// through `holy_host_antigravity.py` + `tmux respawn-pane -k`) once settled,
/// idle, and draft-free. Codex holds until its native follow-up adapter lands.
struct HolyFreshLeadFollowUp: Sendable {
    struct Request: Equatable, Sendable {
        let launchSpec: HolySessionLaunchSpec
        let runtime: HolySessionRuntime
        let harnessSessionID: String?
        let round: Int
        let prompt: String
        let requestID: String
    }

    struct PaneAnchor: Equatable, Sendable {
        let pane: String
        let pid: Int
        let pidStart: String
    }

    struct AntigravityPaneState: Equatable, Sendable {
        let pane: String
        let pid: Int
        let lifecycle: String
        var cursorX: Int?
    }

    private struct ReloadSendRecord: Codable, Equatable {
        var requestID: String
        var conversationID: String
        var round: Int
        var pane: String
        var previousPID: Int
        var state: String
        var recordedAtMilliseconds: Int64
    }

    typealias Probe = @Sendable (HolySessionLaunchSpec) async -> PaneAnchor?
    typealias AntigravityDeliver = @Sendable (Request, String) async -> HolyFreshLeadWarmup.DeliveryOutcome
    typealias ProcessRunner = @Sendable (HolyMannaProcessInvocation, TimeInterval) async throws -> HolyMannaProcessOutput

    static let sendRecordRelativePath = ".agent-do/holy/fresh-lead-sends"
    static let remotePathExport = "export PATH=\"/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH\""

    let probe: Probe
    let transport: any HolyCoordWakeTransport
    let antigravityDeliver: AntigravityDeliver
    let remoteAntigravityDeliver: AntigravityDeliver

    init(
        probe: @escaping Probe = localPaneAnchor,
        transport: any HolyCoordWakeTransport = HolyCoordWakeHostTransport(),
        antigravityDeliver: @escaping AntigravityDeliver = { request, session in
            await performAntigravityReload(request, expectedSession: session)
        },
        remoteAntigravityDeliver: @escaping AntigravityDeliver = { request, session in
            await performRemoteAntigravityReload(request, expectedSession: session)
        }
    ) {
        self.probe = probe
        self.transport = transport
        self.antigravityDeliver = antigravityDeliver
        self.remoteAntigravityDeliver = remoteAntigravityDeliver
    }

    static let live = HolyFreshLeadFollowUp()

    static func unavailableReason(runtime: HolySessionRuntime, launchSpec: HolySessionLaunchSpec) -> String? {
        switch runtime {
        case .claude:
            return launchSpec.transport.isRemote
                ? "a remote Claude Code round needs the remote pane anchor, which is not built; send it yourself" : nil
        case .antigravity:
            if launchSpec.transport.isRemote {
                guard let route = launchSpec.transport.normalized.sshDestination?.nilIfBlankFreshLead,
                      HolyHostLinkLaunch.isValidDestination(route) else {
                    return "the remote Antigravity session has no valid SSH destination"
                }
            }
            return nil
        case .codex:
            return "Codex has no native follow-up adapter yet; send this round yourself"
        default:
            return "\(runtime.displayName) has no native follow-up channel"
        }
    }

    func deliver(_ request: Request) async -> HolyFreshLeadWarmup.DeliveryOutcome {
        if let reason = Self.unavailableReason(runtime: request.runtime, launchSpec: request.launchSpec) {
            return .notSent(reason: reason)
        }
        guard let session = request.harnessSessionID?.nilIfBlankFreshLead else {
            return .notSent(reason: "the fresh lead has published no conversation identity yet")
        }
        if request.runtime == .antigravity {
            if request.launchSpec.transport.isRemote {
                return await remoteAntigravityDeliver(request, session)
            }
            return await antigravityDeliver(request, session)
        }
        guard let anchor = await probe(request.launchSpec) else {
            return .notSent(reason: "the fresh lead's pane and process could not be read")
        }
        let target = HolyCoordWakeDeliveryTarget(
            sessionID: UUID(), launchSpec: request.launchSpec, pane: anchor.pane, runtime: request.runtime,
            expectedPID: anchor.pid, expectedPIDStart: anchor.pidStart, expectedSession: session,
            instruction: request.prompt, requestID: request.requestID, sendStore: nil
        )
        switch await transport.deliver(target) {
        case let .submitted(evidence, _): return .submitted(evidence: evidence)
        case let .notSent(reason): return .notSent(reason: reason)
        case let .unknown(evidence): return .unknown(evidence: evidence)
        }
    }

    // MARK: - Antigravity Option 1 Always-Terminal Reload

    static var defaultSendRecordDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(sendRecordRelativePath, isDirectory: true)
    }

    static func isCanonicalUUID(_ value: String) -> Bool {
        value.range(
            of: #"\A[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\z"#,
            options: .regularExpression
        ) != nil
    }

    /// Rebuilds the Antigravity launch spec for Always-Terminal Reload: strips
    /// any prior startup prompt or conversation flag while keeping the binary,
    /// model, effort, and permitted session flags, then appends `--conversation`
    /// and `--prompt-interactive` for the next round.
    static func antigravityReloadSpec(
        from launchSpec: HolySessionLaunchSpec,
        conversationID: String,
        prompt: String
    ) -> HolySessionLaunchSpec? {
        guard isCanonicalUUID(conversationID), !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let fullCommand = launchSpec.command?.nilIfBlankFreshLead ?? "agy"
        let rawCommand: String = {
            if let execRange = fullCommand.range(of: "; exec ") {
                return String(fullCommand[execRange.upperBound...])
            }
            return fullCommand
        }()
        guard let tokens = HolyFreshLeadLaunchPlan.shellSplit(rawCommand), let executable = tokens.first,
              URL(fileURLWithPath: executable).lastPathComponent == "agy" else {
            return nil
        }
        let stripWithValue: Set<String> = ["-i", "--prompt-interactive", "-r", "--resume", "--conversation", "--settings"]
        let stripStandalone: Set<String> = ["-c", "--continue"]
        let keepWithValue: Set<String> = ["--model", "--effort", "--mode", "--add-dir"]
        let keepStandalone: Set<String> = ["--dangerously-skip-permissions"]

        var kept: [String] = [executable]
        var index = 1
        while index < tokens.count {
            let flag = tokens[index]
            if stripStandalone.contains(flag) {
                index += 1
            } else if stripWithValue.contains(flag) {
                guard index + 1 < tokens.count else { return nil }
                index += 2
            } else if keepStandalone.contains(flag) {
                kept.append(flag)
                index += 1
            } else if keepWithValue.contains(flag) {
                guard index + 1 < tokens.count, !tokens[index + 1].isEmpty else { return nil }
                kept += [flag, tokens[index + 1]]
                index += 2
            } else {
                return nil
            }
        }
        kept += ["--conversation", conversationID.lowercased(), "--prompt-interactive", prompt]
        let quote: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var reloadSpec = launchSpec
        reloadSpec.runtime = .antigravity
        reloadSpec.command = kept.map(quote).joined(separator: " ")
        reloadSpec.initialInput = nil
        return reloadSpec
    }

    /// Rebuilds an exact Codex resume while retaining the worker's executable
    /// and nvm PATH prefix. Prior prompts and resume selectors never carry over.
    static func codexReloadSpec(
        from launchSpec: HolySessionLaunchSpec,
        sessionID: String,
        prompt: String
    ) -> HolySessionLaunchSpec? {
        guard HolyRestoreCommandBuilder.isSafeProviderSessionID(sessionID),
              !sessionID.hasPrefix("-"),
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let command = launchSpec.command?.nilIfBlankFreshLead ?? "codex"
        var prefix = ""
        var rawCommand = command
        if command.hasPrefix("export PATH="), let range = command.range(of: "; exec ") {
            prefix = String(command[..<range.upperBound])
            // Only the generated, quoted PATH assignment is preserved as shell source.
            let assignment = String(command[..<range.lowerBound])
            guard assignment.range(of: #"\Aexport PATH='[^'\n]*':"\$PATH"\z"#,
                                   options: .regularExpression) != nil else { return nil }
            rawCommand = String(command[range.upperBound...])
        }
        guard let tokens = HolyFreshLeadLaunchPlan.shellSplit(rawCommand), let executable = tokens.first,
              URL(fileURLWithPath: executable).lastPathComponent == "codex" else { return nil }
        let valueFlags: Set<String> = ["--model", "-m", "--config", "-c", "--sandbox", "-s",
                                       "--ask-for-approval", "-a", "--add-dir", "--profile", "-p"]
        let switches: Set<String> = ["--full-auto", "--dangerously-bypass-approvals-and-sandbox", "--oss"]
        var kept = [executable]
        var index = 1
        while index < tokens.count {
            let flag = tokens[index]
            if flag == "resume" || flag == "--" || !flag.hasPrefix("-") { break }
            if flag == "--no-daemon" {
                index += 1 // Reinsert the canonical unattended overrides exactly once.
            } else if switches.contains(flag) {
                kept.append(flag)
                index += 1
            } else {
                let parts = flag.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let name = String(parts[0])
                guard valueFlags.contains(name) else { return nil }
                let value: String
                if parts.count == 2 {
                    value = String(parts[1])
                    index += 1
                } else {
                    guard index + 1 < tokens.count else { return nil }
                    value = tokens[index + 1]
                    index += 2
                }
                guard !value.isEmpty else { return nil }
                let configKey = value.split(separator: "=", maxSplits: 1).first?
                    .trimmingCharacters(in: .whitespaces)
                if (name == "--config" || name == "-c") && configKey == "check_for_update_on_startup" { continue }
                kept += [name, value]
            }
        }
        kept += HolyRestoreCommandBuilder.codexUnattendedLaunchOverrides + ["resume", sessionID, prompt]
        if executable == "codex", prefix.isEmpty { prefix = barePathBootstrap + "exec " }
        let quote: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var reloadSpec = launchSpec
        reloadSpec.runtime = .codex
        reloadSpec.command = prefix + kept.map(quote).joined(separator: " ")
        reloadSpec.initialInput = nil
        return reloadSpec
    }

    /// The pane's login shell misses installs that only .zshrc puts on PATH.
    private static let barePathBootstrap = """
    [ -z "${ZSH_VERSION:-}" ] || setopt nonomatch;
    export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH";
    for holy_node_bin in "$HOME"/.nvm/versions/node/v*/bin; do
      [ ! -d "$holy_node_bin" ] || export PATH="$holy_node_bin:$PATH";
    done;
    """ + " "

    static func isSafeOpenCodeSessionID(_ value: String) -> Bool {
        value.range(of: #"\Ases_[A-Za-z0-9._-]{1,124}\z"#, options: .regularExpression) != nil
    }

    /// Verified interactive CLI contracts only. Admission remains disabled until
    /// Host Link has runtime-specific composer evidence. Coord's shortened ID is
    /// never passed to a provider as a conversation selector.
    static func cliReloadSpec(from launchSpec: HolySessionLaunchSpec, runtime: HolySessionRuntime,
                              sessionID: String, prompt: String) -> HolySessionLaunchSpec? {
        guard runtime == .droid || runtime == .cursor,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !prompt.contains("\0") else { return nil }
        let nativeID: String
        if isCanonicalUUID(sessionID) {
            nativeID = sessionID
        } else if let candidate = launchSpec.providerSessionID, isCanonicalUUID(candidate),
                  HolyHarnessSessionIdentity.matches(candidate, sessionID) {
            nativeID = candidate
        } else { return nil }
        let runtimeSpec = HolyRuntimeRegistry.spec(for: runtime)
        var command = launchSpec.command?.nilIfBlankFreshLead ?? runtimeSpec.primaryExecutable
        var prefix = ""
        if command.hasPrefix("export PATH="), let range = command.range(of: "; exec ") {
            let assignment = String(command[..<range.lowerBound])
            guard assignment.range(of: #"\Aexport PATH='[^'\n]*':"\$PATH"\z"#,
                                   options: .regularExpression) != nil else { return nil }
            prefix = String(command[..<range.upperBound])
            command = String(command[range.upperBound...])
        }
        guard var tokens = HolyFreshLeadLaunchPlan.shellSplit(command) else { return nil }
        if tokens.first == "exec" { tokens.removeFirst() }
        guard let executable = tokens.first,
              HolyRuntimeRegistry.runtime(invokedCommand: quoteReload(executable)) == runtime else { return nil }
        let values: Set<String> = runtime == .droid
            ? ["--settings", "--auto", "--append-system-prompt", "--append-system-prompt-file"]
            : ["--model", "--mode", "--sandbox", "--add-dir", "--plugin-dir"]
        let switches: Set<String> = runtime == .droid
            ? ["--no-telemetry", "--no-cloud-sync", "--use-spec", "--disable-builtin-skills"]
            : ["--plan", "--force", "-f", "--yolo", "--auto-review", "--approve-mcps", "--trust"]
        var kept = [executable]
        var index = 1
        while index < tokens.count {
            let flag = tokens[index]
            if flag == "--" { break }
            if runtime == .droid, flag == "resume" { break }
            if !flag.hasPrefix("-") {
                // Unknown subcommands and unrecorded positional prompts cannot
                // be distinguished safely, so do not rebuild either.
                return nil
            }
            let parts = flag.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(parts[0])
            if ["--continue", "--last"].contains(key), parts.count == 1 {
                index += 1
                continue
            }
            let resume = key == "--resume" || (runtime == .droid && key == "-r")
            if switches.contains(key), parts.count == 1 {
                kept.append(key)
                index += 1
                continue
            }
            guard values.contains(key) || resume else { return nil }
            let value: String
            if parts.count == 2 {
                value = String(parts[1])
                index += 1
            } else {
                guard index + 1 < tokens.count else { return nil }
                value = tokens[index + 1]
                index += 2
            }
            guard !value.isEmpty, !value.hasPrefix("-"), !value.contains("\0") else { return nil }
            if !resume { kept += [key, value] }
        }
        kept += ["--resume", nativeID, "--", prompt]
        if !executable.hasPrefix("/"), prefix.isEmpty {
            let paths = runtimeSpec.extraSearchPaths.map { "$HOME/\($0)" }.joined(separator: ":")
            prefix = "export PATH=\"\(paths):$PATH\"; exec "
        }
        var result = launchSpec
        result.runtime = runtime
        result.command = prefix + kept.map(quoteReload).joined(separator: " ")
        result.initialInput = nil
        return result
    }

    private static func quoteReload(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Rebuilds an OpenCode v2 launch as an exact resume that submits `prompt`
    /// (`opencode --standalone --session <id> --prompt=<text>`, verified on
    /// 2.5.1). The executable, its PATH export, the permission switch and the
    /// in-memory model configuration carry over. Earlier prompts and session
    /// selectors do not. Anything else, a subcommand included, is refused.
    static func opencodeReloadSpec(
        from launchSpec: HolySessionLaunchSpec,
        sessionID: String,
        prompt: String
    ) -> HolySessionLaunchSpec? {
        guard isSafeOpenCodeSessionID(sessionID),
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var rawCommand = launchSpec.command?.nilIfBlankFreshLead ?? "opencode"
        var prefix = ""
        // Only these two exports are kept as shell source, and neither form can run a command.
        let export = #"\Aexport (?:PATH=(?:'[^'\n]*'|"(?:[^"`$\\\n]|\$HOME|\$PATH)*"|[A-Za-z0-9_@%+:,./-])+"#
            + #"|OPENCODE_CONFIG_CONTENT=(?:'[^'\n]*'|\\'|"'")+); "#
        while let range = rawCommand.range(of: export, options: .regularExpression) {
            prefix += rawCommand[range]
            rawCommand.removeSubrange(range)
        }
        guard var tokens = HolyFreshLeadLaunchPlan.shellSplit(rawCommand) else { return nil }
        let quote: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let configuration = "OPENCODE_CONFIG_CONTENT="
        if let assignment = tokens.first, assignment.hasPrefix(configuration) {
            prefix += configuration + quote(String(assignment.dropFirst(configuration.count))) + " "
            tokens.removeFirst()
        }
        if tokens.first == "exec" {
            prefix += "exec "
            tokens.removeFirst()
        }
        guard let executable = tokens.first,
              URL(fileURLWithPath: executable).lastPathComponent == "opencode" else { return nil }
        var kept = [executable, "--standalone"]
        var index = 1
        while index < tokens.count {
            let parts = tokens[index].split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            switch (String(parts[0]), parts.count) {
            case ("--auto", 1), ("--no-auto", 1):
                kept.append(tokens[index])
            case ("--standalone", 1), ("-c", 1), ("--continue", 1), ("--no-continue", 1):
                break
            case ("-s", _), ("--session", _), ("-p", _), ("--prompt", _):
                if parts.count == 1 { index += 1 }
                guard index < tokens.count else { return nil }
            default:
                return nil
            }
            index += 1
        }
        // One word: as its own argument, a prompt that starts with a dash is parsed as a flag.
        kept += ["--session", sessionID, "--prompt=\(prompt)"]
        if executable == "opencode", !prefix.contains("export PATH=") {
            prefix = barePathBootstrap + "export PATH=\"$HOME/.opencode/bin:$PATH\"; " + prefix
        }
        var reloadSpec = launchSpec
        reloadSpec.runtime = .opencode
        reloadSpec.command = prefix + kept.map(quote).joined(separator: " ")
        reloadSpec.initialInput = nil
        return reloadSpec
    }

    enum AntigravityPaneVerdict: Equatable, Sendable {
        case ready(AntigravityPaneState)
        case hold(String)
    }

    /// Parses `list-panes` output (`pane_id\x1fpane_pid\x1fpane_dead\x1fpane_in_mode\x1fstate\x1fidentity[\x1fcursor_x]`)
    /// and verifies a single live, un-scrolled Antigravity pane settled on `expectedSession`.
    static func parseAntigravityPaneReadiness(
        _ stdout: String,
        expectedSession: String
    ) -> AntigravityPaneVerdict {
        let rows = stdout.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard rows.count == 1 else {
            return .hold("expected one pane in tmux session")
        }
        let fields = rows[0].components(separatedBy: "\u{1F}")
        guard fields.count == 6 || fields.count == 7,
              fields[0].range(of: #"\A%[0-9]+\z"#, options: .regularExpression) != nil,
              let pid = Int(fields[1]), pid > 1 else {
            return .hold("pane state could not be read")
        }
        let cursorX: Int?
        if fields.count == 7, !fields[6].isEmpty {
            guard let parsedCursorX = Int(fields[6]), parsedCursorX >= 0 else {
                return .hold("pane state could not be read")
            }
            cursorX = parsedCursorX
        } else {
            cursorX = nil
        }
        if fields[2] == "1" {
            return .hold("pane process has exited")
        }
        if fields[3] != "0" {
            return .hold("pane is in scroll/copy mode")
        }
        let stateParts = fields[4].components(separatedBy: "|")
        guard stateParts.count == 7, stateParts[0] == "v1" else {
            return .hold("no lifecycle register on pane")
        }
        guard stateParts[1] == "gemini" || stateParts[1] == "antigravity" else {
            return .hold("pane lifecycle belongs to \(stateParts[1])")
        }
        let lifecycle = stateParts[2]
        guard lifecycle == "finished" || lifecycle == "idle" else {
            return .hold("lifecycle_\(lifecycle)")
        }
        guard HolyHarnessSessionIdentity.matches(expectedSession, stateParts[5]) else {
            return .hold("conversation identity changed in pane")
        }
        if !fields[5].isEmpty {
            let idParts = fields[5].components(separatedBy: "|")
            if idParts.count == 7, idParts[0] == "v1", !idParts[5].isEmpty,
               !HolyHarnessSessionIdentity.matches(expectedSession, idParts[5]) {
                return .hold("harness identity register changed in pane")
            }
        }
        return .ready(.init(pane: fields[0], pid: pid, lifecycle: lifecycle, cursorX: cursorX))
    }

    static func isAntigravityPromptPlaceholder(_ afterPrompt: String, cursorX: Int? = nil) -> Bool {
        let trimmed = afterPrompt.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return true }
        if let cursorX, cursorX > 4 { return false }
        return trimmed.range(
            of: #"\(shift\+tab\s+to\s+cycle\)\z"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    private static func inspectAntigravityPromptLines(_ promptLines: [String], cursorX: Int?) -> String? {
        guard let first = promptLines.first else {
            return "prompt box is not idle"
        }
        let firstTrimmed = first.trimmingCharacters(in: .whitespaces)
        if promptLines.count > 1 {
            guard firstTrimmed.hasPrefix(">") || firstTrimmed.hasPrefix("❯") else {
                return "unsent draft in prompt"
            }
            let fragments = ([String(firstTrimmed.dropFirst())] + Array(promptLines.dropFirst()))
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            let joinedAfter = fragments.joined(separator: " ")
            return !joinedAfter.isEmpty && isAntigravityPromptPlaceholder(joinedAfter, cursorX: cursorX)
                ? nil
                : "unsent draft in prompt"
        }
        guard firstTrimmed.hasPrefix(">") || firstTrimmed.hasPrefix("❯") else {
            return "prompt box is not idle"
        }
        let afterPrompt = String(firstTrimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
        guard isAntigravityPromptPlaceholder(afterPrompt, cursorX: cursorX) else {
            return "unsent draft in prompt"
        }
        return nil
    }

    static func inspectAntigravityVisibleScreen(_ screen: String, cursorX: Int? = nil) -> String? {
        var lines = screen.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        let window = Array(lines.suffix(24))
        let dividerIndices = window.indices.filter { index in
            let trimmed = window[index].trimmingCharacters(in: .whitespaces)
            return trimmed.count >= 10 && trimmed.allSatisfy { $0 == "─" }
        }
        guard dividerIndices.count >= 2 else {
            return "prompt box is not idle"
        }
        let topBorder = dividerIndices[dividerIndices.count - 2]
        let bottomBorder = dividerIndices[dividerIndices.count - 1]
        guard bottomBorder > topBorder + 1 else {
            return "prompt box is not idle"
        }
        let promptLines = Array(window[(topBorder + 1) ..< bottomBorder])
        if let promptHold = inspectAntigravityPromptLines(promptLines, cursorX: cursorX) {
            return promptHold
        }
        let footer = window[(bottomBorder + 1)...].joined(separator: "\n")
        if footer.range(of: #"(?i)\besc\s+to\s+cancel\b"#, options: .regularExpression) != nil {
            return "turn still running"
        }
        if footer.range(of: #"(?i)\b[1-9][0-9]*\s+tasks?(?:\(s\))?\b"#, options: .regularExpression) != nil
            || footer.contains("/tasks") {
            return "background tasks still running"
        }
        return nil
    }

    @Sendable static func performAntigravityReload(
        _ request: Request,
        expectedSession: String,
        sendRecordDirectory: URL = defaultSendRecordDirectory,
        bootstrapBuilder: (HolySessionLaunchSpec) -> String = HolyTmuxCommandBuilder.paneBootstrapCommand,
        runProcess: ProcessRunner = { try await HolyMannaProcessRunner.run($0, $1) }
    ) async -> HolyFreshLeadWarmup.DeliveryOutcome {
        guard !request.launchSpec.transport.isRemote else {
            return .notSent(reason: "missing local tmux session or working directory")
        }
        return await executeLocalAntigravityReload(
            request,
            expectedSession: expectedSession,
            sendRecordDirectory: sendRecordDirectory,
            bootstrapBuilder: bootstrapBuilder,
            runProcess: runProcess
        )
    }

    typealias RemoteHostLinkPerform = @Sendable (String, HolyHostLinkOperation) async throws -> HolyHostLinkOperationResult

    @Sendable static func performRemoteAntigravityReload(
        _ request: Request,
        expectedSession: String,
        remotePerform: RemoteHostLinkPerform = { try await HolyHostLinkHostsAdapter.routes.perform(route: $0, operation: $1) }
    ) async -> HolyFreshLeadWarmup.DeliveryOutcome {
        guard request.launchSpec.transport.isRemote,
              let route = request.launchSpec.transport.normalized.sshDestination?.nilIfBlankFreshLead,
              HolyHostLinkLaunch.isValidDestination(route) else {
            return .notSent(reason: "the remote Antigravity session has no valid SSH destination")
        }
        guard request.requestID.range(of: #"\Awrq-[0-9a-f]{1,64}\z"#, options: .regularExpression) != nil else {
            return .notSent(reason: "invalid follow-up request id")
        }
        guard isCanonicalUUID(expectedSession) else {
            return .notSent(reason: "the Antigravity conversation UUID is invalid")
        }
        guard let sessionName = request.launchSpec.tmux?.normalized.sessionName?.nilIfBlankFreshLead,
              let workingDirectory = request.launchSpec.workingDirectory?.nilIfBlankFreshLead,
              workingDirectory.hasPrefix("/") else {
            return .notSent(reason: "missing remote tmux session or working directory")
        }
        guard let reloadSpec = antigravityReloadSpec(
            from: request.launchSpec, conversationID: expectedSession, prompt: request.prompt
        ) else {
            return .notSent(reason: "could not construct Antigravity reload command")
        }
        guard let command = reloadSpec.command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !command.contains("\0"), command.utf8.count <= 32768 else {
            return .notSent(reason: "Antigravity reload command is invalid")
        }
        let socket = request.launchSpec.tmux?.normalized.socketName?.nilIfBlankFreshLead
            ?? HolySessionTmuxSpec.defaultSocketName
        let operation = HolyHostLinkOperation(
            kind: .sessionAntigravityReload,
            arguments: [
                "socket": socket,
                "session_name": sessionName,
                "working_directory": workingDirectory,
                "expected_session": expectedSession.lowercased(),
                "round": String(request.round),
                "request_id": request.requestID,
                "antigravity_command": command,
            ],
            budgetMilliseconds: Int(HolyCoordWakeHostTransport.budget * 1_000)
        )
        do {
            let reply = try await remotePerform(route, operation)
            switch reply.values["outcome"] {
            case "submitted":
                let evidence = reply.values["evidence"] ?? "remote antigravity reload \(request.requestID) on \(route)"
                return .submitted(evidence: evidence)
            case "not_sent":
                return .notSent(reason: reply.values["reason"] ?? "remote Antigravity pane refused reload")
            default:
                return .unknown(evidence: reply.values["evidence"] ?? "remote Antigravity reload outcome unknown")
            }
        } catch let failure as HolyHostLinkFailure where failure.stage == "admission" || failure.stage == "precondition" {
            return .notSent(reason: failure.code)
        } catch {
            return .notSent(reason: "remote Host Link connection unavailable")
        }
    }

    private static func localShellInvocation(
        script: String,
        displayCommand: String
    ) -> HolyMannaProcessInvocation {
        .init(
            executablePath: "/bin/zsh",
            arguments: ["-lc", "\(remotePathExport); \(script)"],
            currentDirectoryPath: nil,
            environment: [:],
            stdin: nil,
            displayCommand: displayCommand
        )
    }

    private static func executeLocalAntigravityReload(
        _ request: Request,
        expectedSession: String,
        sendRecordDirectory: URL,
        bootstrapBuilder: (HolySessionLaunchSpec) -> String,
        runProcess: ProcessRunner
    ) async -> HolyFreshLeadWarmup.DeliveryOutcome {
        guard request.requestID.range(of: #"\Awrq-[0-9a-f]{1,64}\z"#, options: .regularExpression) != nil else {
            return .notSent(reason: "invalid follow-up request id")
        }
        guard isCanonicalUUID(expectedSession) else {
            return .notSent(reason: "the Antigravity conversation UUID is invalid")
        }
        guard let sessionName = request.launchSpec.tmux?.normalized.sessionName?.nilIfBlankFreshLead,
              let workingDirectory = request.launchSpec.workingDirectory?.nilIfBlankFreshLead,
              workingDirectory.hasPrefix("/") else {
            return .notSent(reason: "missing local tmux session or working directory")
        }
        guard let reloadSpec = antigravityReloadSpec(
            from: request.launchSpec, conversationID: expectedSession, prompt: request.prompt
        ) else {
            return .notSent(reason: "could not construct Antigravity reload command")
        }
        let bootstrapCommand = bootstrapBuilder(reloadSpec)
        if bootstrapCommand.contains("Antigravity not started: launch helper or project directory missing.") {
            return .notSent(reason: "Antigravity launch helper is unavailable")
        }

        let recordURL = sendRecordDirectory.appendingPathComponent("\(request.requestID).json")
        if FileManager.default.fileExists(atPath: recordURL.path) {
            return .unknown(evidence: "request \(request.requestID) already recorded")
        }

        let quote: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }
        let socket = request.launchSpec.tmux?.normalized.socketName?.nilIfBlankFreshLead.map { "-L \(quote($0)) " } ?? ""
        let sessionTarget = HolyTmuxCommandBuilder.exactSessionPaneTarget(sessionName)
        let format = "#{pane_id}\u{1F}#{pane_pid}\u{1F}#{pane_dead}\u{1F}#{pane_in_mode}\u{1F}#{@holy_agent_state_v1}\u{1F}#{@holy_harness_identity_v1}\u{1F}#{cursor_x}"
        let listScript = "unset TMUX TMUX_PANE TMUX_TMPDIR; tmux \(socket)list-panes -s -t \(quote(sessionTarget)) -F \(quote(format))"
        let listInvocation = localShellInvocation(
            script: listScript,
            displayCommand: "holy fresh-lead antigravity inspect \(sessionName)"
        )
        guard let listOutput = try? await runProcess(listInvocation, HolyCoordWakeHostTransport.budget),
              listOutput.exitCode == 0 else {
            return .notSent(reason: "the fresh lead's tmux pane could not be inspected")
        }

        let paneState: AntigravityPaneState
        switch parseAntigravityPaneReadiness(listOutput.stdout, expectedSession: expectedSession) {
        case let .ready(ready): paneState = ready
        case let .hold(reason): return .notSent(reason: reason)
        }

        let captureScript = "unset TMUX TMUX_PANE TMUX_TMPDIR; tmux \(socket)capture-pane -p -t \(quote(paneState.pane))"
        let captureInvocation = localShellInvocation(
            script: captureScript,
            displayCommand: "holy fresh-lead antigravity screen \(paneState.pane)"
        )
        guard let captureOutput = try? await runProcess(captureInvocation, HolyCoordWakeHostTransport.budget),
              captureOutput.exitCode == 0 else {
            return .notSent(reason: "the fresh lead's prompt box could not be inspected")
        }
        if let holdReason = inspectAntigravityVisibleScreen(captureOutput.stdout, cursorX: paneState.cursorX) {
            return .notSent(reason: holdReason)
        }

        // Persist durable uncertainty exclusively BEFORE touching the pane so an
        // interrupted reload is never resent under the same request id.
        var record = ReloadSendRecord(
            requestID: request.requestID, conversationID: expectedSession.lowercased(), round: request.round,
            pane: paneState.pane, previousPID: paneState.pid, state: "dispatching",
            recordedAtMilliseconds: Int64(Date().timeIntervalSince1970 * 1_000)
        )
        do {
            try writeReloadRecordExclusively(record, to: recordURL)
        } catch {
            return FileManager.default.fileExists(atPath: recordURL.path)
                ? .unknown(evidence: "request \(request.requestID) already recorded")
                : .notSent(reason: "could not persist reload send record")
        }

        let tmuxPrefix = ["tmux"] + (request.launchSpec.tmux?.normalized.socketName?.nilIfBlankFreshLead
            .map { ["-L", $0] } ?? [])
        let respawnScript = "unset TMUX TMUX_PANE TMUX_TMPDIR; "
            + HolyTmuxCommandBuilder.tmuxSourceCommand(tmuxPrefix: tmuxPrefix, command: [
                "respawn-pane", "-k", "-t", paneState.pane, "-c", workingDirectory, bootstrapCommand,
            ]) + " || exit $?;"
            + " tmux \(socket)clear-history -t \(quote(paneState.pane)) 2>/dev/null || true"
        let respawnInvocation = localShellInvocation(
            script: respawnScript,
            displayCommand: "holy fresh-lead antigravity reload \(paneState.pane)"
        )
        do {
            let respawnOutput = try await runProcess(respawnInvocation, HolyCoordWakeHostTransport.budget)
            guard respawnOutput.exitCode == 0 else {
                record.state = "unknown_exit_\(respawnOutput.exitCode)"
                try? overwriteReloadRecord(record, at: recordURL)
                return .unknown(evidence: "respawn-pane exited \(respawnOutput.exitCode)")
            }
            record.state = "submitted"
            try? overwriteReloadRecord(record, at: recordURL)
            return .submitted(evidence: "antigravity reload \(request.requestID) on \(paneState.pane)")
        } catch {
            record.state = "unknown_interrupted"
            try? overwriteReloadRecord(record, at: recordURL)
            return .unknown(evidence: "respawn-pane interrupted")
        }
    }

    private static func writeReloadRecordExclusively(_ record: ReloadSendRecord, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let data = try JSONEncoder().encode(record)
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteFileExists) }
        defer { _ = Darwin.close(fd) }
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if count < 0 { throw CocoaError(.fileWriteUnknown) }
                written += count
            }
        }
        _ = Darwin.fsync(fd)
    }

    private static func overwriteReloadRecord(_ record: ReloadSendRecord, at url: URL) throws {
        let tempURL = url.appendingPathExtension("tmp.\(UUID().uuidString)")
        let data = try JSONEncoder().encode(record)
        try data.write(to: tempURL, options: .atomic)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
    }

    /// The fresh session's one pane and its process, read through the same
    /// login shell the delivery program runs under so `ps` renders the start
    /// time identically. The program re-checks every fact before it writes.
    @Sendable static func localPaneAnchor(_ spec: HolySessionLaunchSpec) async -> PaneAnchor? {
        guard !spec.transport.isRemote, let name = spec.tmux?.normalized.sessionName else { return nil }
        let quote: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }
        let socket = spec.tmux?.normalized.socketName.map { "-L \(quote($0)) " } ?? ""
        let target = HolyTmuxCommandBuilder.exactSessionPaneTarget(name)
        let script = "unset TMUX TMUX_PANE TMUX_TMPDIR; rows=$(tmux \(socket)list-panes -s -t \(quote(target)) "
            + "-F '#{pane_id} #{pane_pid}') || exit 3; printf '%s\\n' \"$rows\"; "
            + "[ \"$(printf '%s\\n' \"$rows\" | wc -l | tr -d ' ')\" = 1 ] || exit 4; ps -p \"${rows##* }\" -o lstart="
        let invocation = HolyMannaProcessInvocation(
            executablePath: "/bin/zsh", arguments: ["-lc", script], currentDirectoryPath: nil, environment: [:],
            stdin: nil, displayCommand: "holy fresh-lead pane anchor \(name)"
        )
        guard let output = try? await HolyMannaProcessRunner.run(invocation, HolyCoordWakeHostTransport.budget),
              output.exitCode == 0 else { return nil }
        return parseAnchor(output.stdout)
    }

    /// Queries tmux for the live pane's `#{pane_current_path}` when a local
    /// shell-started session has no recorded working directory yet.
    @Sendable static func localPaneWorkingDirectory(_ spec: HolySessionLaunchSpec) async -> String? {
        guard !spec.transport.isRemote, let name = spec.tmux?.normalized.sessionName?.nilIfBlankFreshLead else { return nil }
        let quote: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }
        let socket = spec.tmux?.normalized.socketName?.nilIfBlankFreshLead.map { "-L \(quote($0)) " } ?? ""
        let target = HolyTmuxCommandBuilder.exactSessionPaneTarget(name)
        let script = "unset TMUX TMUX_PANE TMUX_TMPDIR; rows=$(tmux \(socket)list-panes -s -t \(quote(target)) "
            + "-F '#{pane_current_path}') || exit 3; "
            + "[ \"$(printf '%s\\n' \"$rows\" | wc -l | tr -d ' ')\" = 1 ] || exit 4; printf '%s\\n' \"$rows\""
        let invocation = HolyMannaProcessInvocation(
            executablePath: "/bin/zsh", arguments: ["-lc", script], currentDirectoryPath: nil, environment: [:],
            stdin: nil, displayCommand: "holy fresh-lead pane pwd \(name)"
        )
        guard let output = try? await HolyMannaProcessRunner.run(invocation, HolyCoordWakeHostTransport.budget),
              output.exitCode == 0,
              let path = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlankFreshLead,
              path.hasPrefix("/") else { return nil }
        return path
    }

    static func parseAnchor(_ stdout: String) -> PaneAnchor? {
        let lines = stdout.split(separator: "\n", omittingEmptySubsequences: true).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard lines.count == 2 else { return nil }
        let fields = lines[0].split(separator: " ")
        guard fields.count == 2, fields[0].range(of: #"\A%[0-9]+\z"#, options: .regularExpression) != nil,
              let pid = Int(fields[1]), pid > 1, !lines[1].isEmpty else { return nil }
        return .init(pane: String(fields[0]), pid: pid, pidStart: lines[1])
    }
}

extension String {
    fileprivate var nilIfBlankFreshLead: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
