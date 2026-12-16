import Foundation

/// How close a Claude.ai subscription window is to the cap that would kill
/// running work. Ordered so a snapshot's worst bucket decides the whole level.
/// `warn` only informs the user; `restrain` stops new spawns while the work in
/// hand continues; `critical` and `capped` wrap up now.
enum HolyClaudeUsageLevel: Int, Comparable, Codable, Sendable {
    case normal = 0
    case warn = 1
    case restrain = 2
    case critical = 3
    case capped = 4

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .normal: "Normal"
        case .warn: "Approaching cap"
        case .restrain: "No new spawns"
        case .critical: "Wrap up now"
        case .capped: "Capped"
        }
    }
}

/// One rate-limit window as Anthropic reports it for the signed-in account.
///
/// `key` is stable across polls (`session`, `weekly_all`,
/// `weekly_scoped:<model>`) so level transitions can be tracked per window.
struct HolyClaudeUsageBucket: Equatable, Identifiable, Sendable {
    let key: String
    let label: String
    let percent: Double?
    let severity: String?
    let resetsAt: Date?
    let windowSeconds: TimeInterval
    let isActive: Bool
    var remainingAmount: Double?
    var status: String?

    var isClaude: Bool {
        key == "session" || key == "weekly_all" || key.hasPrefix("weekly_scoped:")
    }

    var isCodex: Bool { key.hasPrefix("codex:") }

    var id: String { key }

    var shortLabel: String {
        switch key {
        case "session": return "5h"
        case "weekly_all": return "wk"
        default:
            if key.hasPrefix("weekly_scoped:") {
                return String(key.dropFirst("weekly_scoped:".count))
            }
            return key
        }
    }
}

struct HolyClaudeUsageAccount: Equatable, Sendable {
    var email: String?
    var accountUUID: String?
    var organization: String?
    var subscription: String?
    var tier: String?
    var tokenExpiresAt: Date?

    var displayName: String {
        email ?? accountUUID ?? "unknown account"
    }
}

/// Codex's credit balance beside its plan windows, as the probe reads it
/// from the app server (or, as a fallback, the newest rollout). `onCredits`
/// is the moment that matters: the plan window is spent and every turn is
/// drawing on the balance.
struct HolyClaudeUsageCodexCredits: Equatable, Sendable {
    let balance: Double?
    let hasCredits: Bool
    let unlimited: Bool
    let onCredits: Bool
    let overageEnabled: Bool

    init(
        balance: Double?,
        hasCredits: Bool,
        unlimited: Bool,
        onCredits: Bool,
        overageEnabled: Bool = true
    ) {
        self.balance = balance
        self.hasCredits = hasCredits
        self.unlimited = unlimited
        self.onCredits = onCredits
        self.overageEnabled = overageEnabled
    }

    var amountText: String {
        if unlimited { return "unlimited" }
        guard let balance else { return "—" }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter.string(from: NSNumber(value: balance.rounded(.down))) ?? String(Int(balance))
    }
}

struct HolyClaudeUsageCodexStatus: Equatable, Sendable {
    let plan: String?
    let resetCredits: Int?
    let credits: HolyClaudeUsageCodexCredits?

    /// One line for the detail sheet and the capped alert.
    var summaryText: String {
        var parts: [String] = []
        if let credits, credits.hasCredits {
            parts.append(credits.onCredits ? "on credits · \(credits.amountText) left" : "credits \(credits.amountText)")
        }
        if let resetCredits {
            parts.append("\(resetCredits) reset\(resetCredits == 1 ? "" : "s") banked")
        }
        return parts.joined(separator: " · ")
    }
}

/// The probe's normalized `latest.json`.
struct HolyClaudeUsageSnapshot: Equatable, Sendable {
    let fetchedAt: Date
    let account: HolyClaudeUsageAccount
    let buckets: [HolyClaudeUsageBucket]
    let extraUsageEnabled: Bool
    let error: String?
    /// Set when `buckets` were carried forward from an earlier successful
    /// probe because the latest one failed.
    let staleSince: Date?
    var codex: HolyClaudeUsageCodexStatus?
    var gemini: HolyGeminiUsageStatus?

    var isStale: Bool { staleSince != nil }

    func bucket(_ key: String) -> HolyClaudeUsageBucket? {
        buckets.first { $0.key == key }
    }
}

/// Native Antigravity account quota. Kept outside Claude's enforceable
/// buckets, just as Codex credit metadata has its own provider boundary.
struct HolyGeminiUsageStatus: Equatable, Sendable {
    let status: String
    let source: String?
    let accountEmail: String?
    let observedAt: Date?
    let cliVersion: String?
    let buckets: [HolyClaudeUsageBucket]
    let credits: HolyClaudeUsageCodexCredits?

    init(
        status: String,
        source: String?,
        accountEmail: String?,
        observedAt: Date?,
        cliVersion: String?,
        buckets: [HolyClaudeUsageBucket],
        credits: HolyClaudeUsageCodexCredits? = nil
    ) {
        self.status = status
        self.source = source
        self.accountEmail = accountEmail
        self.observedAt = observedAt
        self.cliVersion = cliVersion
        self.buckets = buckets
        self.credits = credits
    }

    var creditsSummaryText: String {
        guard let credits, credits.hasCredits else { return "" }
        if credits.onCredits {
            return "on credits · \(credits.amountText) left"
        }
        if !credits.overageEnabled {
            return "credits \(credits.amountText) · overage off"
        }
        return "credits \(credits.amountText)"
    }
}

/// A running Claude session's own view of its 5-hour and weekly windows, as
/// written by Holy's status-line helper from Claude's `rate_limits` JSON.
/// This is the only source that stays accurate for a session whose account
/// differs from the one currently in the keychain.
struct HolyClaudeUsageSessionReading: Equatable, Identifiable, Sendable {
    let sessionID: String
    let observedAt: Date
    let paneID: String?
    let workingDirectory: String?
    let fiveHour: HolyClaudeUsageBucket?
    let sevenDay: HolyClaudeUsageBucket?

    var id: String { sessionID }

    var buckets: [HolyClaudeUsageBucket] {
        [fiveHour, sevenDay].compactMap { $0 }
    }
}

/// Usage thresholds encode the operator-selected safety margin below provider limits. Each
/// default documents its rationale so later changes remain deliberate.
struct HolyClaudeUsagePolicy: Equatable, Codable, Sendable {
    /// Percent of any window at which sessions tell the user about the limit
    /// and otherwise keep working as they were: switching accounts is the
    /// user's call, not the agent's. A quarter of a window is early enough to
    /// plan that switch without changing pace.
    var warnPercent: Double
    /// Percent at which new subagents, workflows, and long tasks stop while the
    /// work in hand continues; spawns are denied from here. One tenth of a
    /// window is the margin that lets a subagent-heavy swarm at >150k context
    /// finish its current step.
    var restrainPercent: Double
    /// Percent at which sessions must wrap up now and pause with a written
    /// note. One twentieth of a window is the margin between "commit and write
    /// the note" and "the API refuses the call".
    var criticalPercent: Double
    /// Minutes a manual wrap-up request stands before it expires on its own,
    /// and twice the cadence at which the notice and no-spawn tiers are
    /// repeated to a session. Long enough for a human to run /login on another
    /// account. Never a projection: the guard reads percent, not time-to-cap,
    /// because a usage percentage says nothing about how long it will last.
    var leadMinutes: Double
    /// Seconds between probes. One minute keeps the meter within a minute of
    /// truth at the cost of a light request per minute.
    var pollSeconds: Double

    static let `default` = HolyClaudeUsagePolicy(
        warnPercent: 75,
        restrainPercent: 90,
        criticalPercent: 95,
        leadMinutes: 20,
        pollSeconds: 60
    )

    enum DefaultsKey {
        static let warnPercent = "holy.claudeUsage.warnPercent"
        static let restrainPercent = "holy.claudeUsage.restrainPercent"
        static let criticalPercent = "holy.claudeUsage.criticalPercent"
        static let leadMinutes = "holy.claudeUsage.leadMinutes"
        static let pollSeconds = "holy.claudeUsage.pollSeconds"
    }

    /// Reads overrides from `UserDefaults`; any key that is absent, zero, or
    /// out of order falls back to the default so a typo cannot silence the guard.
    static func fromUserDefaults(_ defaults: UserDefaults = .standard) -> HolyClaudeUsagePolicy {
        var policy = HolyClaudeUsagePolicy.default
        func override(_ key: String, into value: inout Double, valid: (Double) -> Bool) {
            guard defaults.object(forKey: key) != nil else { return }
            let candidate = defaults.double(forKey: key)
            if valid(candidate) { value = candidate }
        }
        override(DefaultsKey.warnPercent, into: &policy.warnPercent) { $0 > 0 && $0 < 100 }
        override(DefaultsKey.restrainPercent, into: &policy.restrainPercent) { $0 > 0 && $0 < 100 }
        override(DefaultsKey.criticalPercent, into: &policy.criticalPercent) { $0 > 0 && $0 <= 100 }
        override(DefaultsKey.leadMinutes, into: &policy.leadMinutes) { $0 > 0 }
        override(DefaultsKey.pollSeconds, into: &policy.pollSeconds) { $0 > 0 }
        if policy.restrainPercent < policy.warnPercent {
            policy.restrainPercent = policy.warnPercent
        }
        if policy.criticalPercent < policy.restrainPercent {
            policy.criticalPercent = policy.restrainPercent
        }
        return policy
    }

    /// The JSON the generated guard hook reads so both sides apply one policy.
    func policyFileJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self) + Data("\n".utf8)
    }

    private enum CodingKeys: String, CodingKey {
        case warnPercent = "warn_percent"
        case restrainPercent = "restrain_percent"
        case criticalPercent = "critical_percent"
        case leadMinutes = "lead_minutes"
        case pollSeconds = "poll_seconds"
    }
}

struct HolyClaudeUsageAssessment: Equatable, Sendable {
    let level: HolyClaudeUsageLevel
    /// The bucket that set the level, if any bucket reported a number.
    let decidingBucket: HolyClaudeUsageBucket?
    let reason: String?
}

/// The one place a usage number becomes a level. Percent and the provider's
/// own severity are the only inputs: there is no burn rate and no projected
/// time-to-cap, because a percentage says nothing about how long it lasts.
/// (A six-hour-old projection once read as "cap in ~0 min" and paused a
/// session at 2%.) The generated guard hook carries a Python mirror of
/// exactly these rules; `HolyClaudeUsageGuardTests` runs both against the
/// same fixtures.
enum HolyClaudeUsageEvaluator {
    static func level(
        for bucket: HolyClaudeUsageBucket,
        policy: HolyClaudeUsagePolicy,
        now: Date
    ) -> (level: HolyClaudeUsageLevel, reason: String)? {
        guard bucket.isClaude || bucket.isCodex else { return nil }
        guard let percent = bucket.percent else { return nil }
        if percent >= 100 {
            return (.capped, "\(bucket.label) is at \(formatPercent(percent))")
        }
        if percent >= policy.criticalPercent {
            return (.critical, "\(bucket.label) at \(formatPercent(percent))")
        }
        if percent >= policy.restrainPercent {
            return (.restrain, "\(bucket.label) at \(formatPercent(percent))")
        }
        if percent >= policy.warnPercent {
            return (.warn, "\(bucket.label) at \(formatPercent(percent))")
        }
        if let severity = bucket.severity?.lowercased(), severity != "normal", !severity.isEmpty {
            return (.warn, "\(bucket.label) reported severity \(severity) at \(formatPercent(percent))")
        }
        return (.normal, "\(bucket.label) at \(formatPercent(percent))")
    }

    static func assess(
        buckets: [HolyClaudeUsageBucket],
        policy: HolyClaudeUsagePolicy,
        now: Date
    ) -> HolyClaudeUsageAssessment {
        var worst: (level: HolyClaudeUsageLevel, bucket: HolyClaudeUsageBucket, reason: String)?
        for bucket in buckets {
            guard let verdict = level(for: bucket, policy: policy, now: now) else { continue }
            if worst == nil || verdict.level > worst!.level
                || (verdict.level == worst!.level && (bucket.percent ?? 0) > (worst!.bucket.percent ?? 0)) {
                worst = (verdict.level, bucket, verdict.reason)
            }
        }
        guard let worst else {
            return HolyClaudeUsageAssessment(level: .normal, decidingBucket: nil, reason: nil)
        }
        return HolyClaudeUsageAssessment(level: worst.level, decidingBucket: worst.bucket, reason: worst.reason)
    }

    static func formatPercent(_ value: Double) -> String {
        "\(Int(value.rounded()))%"
    }
}

enum HolyClaudeUsageSnapshotParserError: Error, Equatable {
    case notAnObject
    case unsupportedSchema(Int)
}

/// Decodes the probe's `latest.json` and the status-line helper's per-session
/// files. Tolerant of missing optional fields; strict about the schema number.
enum HolyClaudeUsageSnapshotParser {
    static let supportedSchema = 1

    static func parseSnapshot(_ data: Data) throws -> HolyClaudeUsageSnapshot {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HolyClaudeUsageSnapshotParserError.notAnObject
        }
        let schema = (object["schema"] as? NSNumber)?.intValue ?? 0
        guard schema == supportedSchema else {
            throw HolyClaudeUsageSnapshotParserError.unsupportedSchema(schema)
        }
        let accountObject = object["account"] as? [String: Any] ?? [:]
        let account = HolyClaudeUsageAccount(
            email: accountObject["email"] as? String,
            accountUUID: accountObject["account_uuid"] as? String,
            organization: accountObject["organization"] as? String,
            subscription: accountObject["subscription"] as? String,
            tier: accountObject["tier"] as? String,
            tokenExpiresAt: date(from: accountObject["token_expires_at"])
        )
        let buckets = (object["buckets"] as? [[String: Any]] ?? []).compactMap(bucket(from:))
        let extra = object["extra_usage"] as? [String: Any]
        return HolyClaudeUsageSnapshot(
            fetchedAt: date(from: object["fetched_at"]) ?? .distantPast,
            account: account,
            buckets: buckets,
            extraUsageEnabled: (extra?["enabled"] as? Bool) ?? false,
            error: object["error"] as? String,
            staleSince: date(from: object["stale_since"]),
            codex: codexStatus(from: object["codex"] as? [String: Any]),
            gemini: geminiStatus(from: object["gemini"] as? [String: Any])
        )
    }

    static func geminiStatus(from object: [String: Any]?) -> HolyGeminiUsageStatus? {
        guard let object else { return nil }
        return HolyGeminiUsageStatus(
            status: object["status"] as? String ?? "unavailable",
            source: object["source"] as? String,
            accountEmail: object["account_email"] as? String,
            observedAt: date(from: object["observed_at"]),
            cliVersion: object["cli_version"] as? String,
            buckets: (object["buckets"] as? [[String: Any]] ?? []).compactMap(bucket(from:)),
            credits: credits(from: object["credits"] as? [String: Any])
        )
    }

    static func codexStatus(from object: [String: Any]?) -> HolyClaudeUsageCodexStatus? {
        guard let object else { return nil }
        return HolyClaudeUsageCodexStatus(
            plan: object["plan"] as? String,
            resetCredits: number(object["reset_credits"]).map { Int($0) },
            credits: credits(from: object["credits"] as? [String: Any])
        )
    }

    private static func credits(from raw: [String: Any]?) -> HolyClaudeUsageCodexCredits? {
        guard let raw else { return nil }
        return HolyClaudeUsageCodexCredits(
            balance: number(raw["balance"]),
            hasCredits: (raw["has"] as? Bool) ?? false,
            unlimited: (raw["unlimited"] as? Bool) ?? false,
            onCredits: (raw["on_credits"] as? Bool) ?? false,
            overageEnabled: (raw["overage_enabled"] as? Bool) ?? true
        )
    }

    static func parseSessionReading(_ data: Data) throws -> HolyClaudeUsageSessionReading {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HolyClaudeUsageSnapshotParserError.notAnObject
        }
        let sessionID = object["session_id"] as? String ?? ""
        func window(_ key: String, bucketKey: String, label: String, seconds: TimeInterval) -> HolyClaudeUsageBucket? {
            guard let entry = object[key] as? [String: Any],
                  let percent = number(entry["percent"]) else { return nil }
            return HolyClaudeUsageBucket(
                key: bucketKey,
                label: label,
                percent: percent,
                severity: nil,
                resetsAt: date(from: entry["resets_at"]),
                windowSeconds: seconds,
                isActive: true
            )
        }
        return HolyClaudeUsageSessionReading(
            sessionID: sessionID,
            observedAt: date(from: object["t"]) ?? .distantPast,
            paneID: object["pane"] as? String,
            workingDirectory: object["cwd"] as? String,
            fiveHour: window("five_hour", bucketKey: "session", label: "Session (5h)", seconds: 5 * 60 * 60),
            sevenDay: window("seven_day", bucketKey: "weekly_all", label: "Week (all models)", seconds: 7 * 24 * 60 * 60)
        )
    }

    private static func bucket(from object: [String: Any]) -> HolyClaudeUsageBucket? {
        guard let key = object["key"] as? String else { return nil }
        return HolyClaudeUsageBucket(
            key: key,
            label: object["label"] as? String ?? key,
            percent: number(object["percent"]),
            severity: object["severity"] as? String,
            resetsAt: date(from: object["resets_at"]),
            windowSeconds: number(object["window_seconds"]) ?? 0,
            isActive: (object["is_active"] as? Bool) ?? false,
            remainingAmount: number(object["remaining_amount"]),
            status: object["status"] as? String
        )
    }

    /// JSON `0` and `1` arrive as NSNumbers that also bridge to Bool, so a
    /// plain `is Bool` test threw away one banked reset and a 1% window;
    /// the Core Foundation type id tells a real boolean apart.
    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        return number.doubleValue
    }

    private static func date(from value: Any?) -> Date? {
        guard let seconds = number(value) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}
