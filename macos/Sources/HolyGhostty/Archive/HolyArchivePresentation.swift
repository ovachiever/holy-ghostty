import AppKit
import Foundation
import SwiftUI

// The archive face wears the board cockpit's tokens (HolyMannaBoardPalette,
// HolyMannaBoardMetrics) and behaves like the agent-sessions TUI
// (agent_sessions/app.py, ui/widgets.py). Every rule below is transcribed
// from the TUI; the look comes from the cockpit so Holy's two faces read
// as one design.

/// Sizes the TUI decides in characters or fractions, in the cockpit's points.
enum HolyArchiveMetrics {
    /// The TUI gives details 45% of the width; within the cockpit's 220–600
    /// bounds this keeps a 2,000-character prompt readable at 12px mono.
    static let inspectorDefaultWidth: CGFloat = 440
    /// styles.py: parent list 60%, sub-agent pane 40% of the left column.
    static let childPaneFraction: CGFloat = 0.4
    static let projectCharacters = 12 // widgets.py project[:12]; the native column fits the whole name
    static let detailTitleCharacters = 50 // truncate(display_title, 50)
    static let promptCharacters = 2_000 // first prompt / parent last response cap
    static let childResponseCharacters = 1_000 // child last response cap
    static let childTypeCharacters = 18 // sub-agent child_type padded to 18
    /// The composer grows with its draft until it would crowd the transcript:
    /// it takes at most the share the TUI gives the left column's secondary
    /// pane (childPaneFraction), and scrolls inside past that.
    static let composerHeightFraction = childPaneFraction
}

/// One exchange in the Ask chat: what you sent, the researcher's steps
/// (tool calls and their outputs, in order), and its answer.
struct HolyArchiveResearchTurn: Identifiable, Equatable {
    let id: Int64
    let user: HolyArchiveResearchMessage?
    let activity: [HolyArchiveResearchMessage]
    let answer: HolyArchiveResearchMessage?
}

/// An answer split at its fenced code blocks, so resume commands render as
/// copyable blocks.
enum HolyArchiveAnswerBlock: Equatable {
    case prose(String)
    case code(String)
}

struct HolyArchiveListHead: Equatable, Sendable {
    let prompt: String
    let count: String
}

struct HolyArchiveRowText: Equatable, Sendable {
    let text: String
    /// True when no AI summary exists and the first prompt (or title) stands in.
    let isFallback: Bool
}

struct HolyArchiveColumnWidths: Equatable, Sendable {
    let date: CGFloat
    let harness: CGFloat
    let project: CGFloat
    let children: CGFloat
}

struct HolyArchiveChildColumnWidths: Equatable, Sendable {
    let type: CGFloat
}

enum HolyArchivePresentation {
    // MARK: Harness

    /// The TUI's provider colors (cyan, yellow, green, blue, magenta) mapped
    /// onto the cockpit's five hues; cursor takes the muted register because
    /// the cockpit's blue already belongs to Claude Code.
    static func colorClass(for harness: HolyArchiveHarness) -> String {
        switch harness {
        case .claudeCode: "active"
        case .codex: "decision"
        case .antigravity: "ready"
        case .droid: "ready"
        case .opencode: "dream"
        case .shoggoth: "dream"
        case .cursor: "muted"
        case .amp: "active"
        }
    }

    static func shortLabel(for harness: HolyArchiveHarness) -> String {
        switch harness {
        case .claudeCode: "claude"
        case .codex: "codex"
        case .antigravity: "agy"
        case .droid: "droid"
        case .cursor: "cursor"
        case .amp: "amp"
        case .opencode: "opencode"
        case .shoggoth: "shoggoth"
        }
    }

    static func sourceLabel(for session: HolyArchiveSession) -> String {
        let source = session.archiveSource
        let stale = source.isStale ? " [stale]" : ""
        return "\(source.hostLabel)\(stale) · \(shortLabel(for: session.harness))"
    }

    static func sourceDetail(for session: HolyArchiveSession) -> String {
        let source = session.archiveSource
        guard source.isRemote else {
            return session.isRetainedFromAgentSessions
                ? "\(source.hostLabel) · retained from agent-sessions"
                : source.hostLabel
        }
        var parts = [source.hostLabel]
        if let destination = source.sshDestination { parts.append(destination) }
        if let fetchedAt = source.fetchedAt {
            parts.append("cached \(longDate(fetchedAt))")
        }
        if source.isStale { parts.append("stale") }
        if let error = source.error?.holyArchiveNilIfBlank {
            parts.append(HolyArchiveText.preview(error, limit: 180))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Rows

    private static func formatter(_ format: String, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }

    /// widgets.py: `MM-DD HH:MM`.
    static func dateStamp(_ date: Date?, timeZone: TimeZone = .current) -> String {
        guard let date else { return "??-?? ??:??" }
        return formatter("MM-dd HH:mm", timeZone: timeZone).string(from: date)
    }

    /// widgets.py detail panel: `%Y-%m-%d %H:%M:%S`, or Unknown.
    static func longDate(_ date: Date?, timeZone: TimeZone = .current) -> String {
        guard let date else { return "Unknown" }
        return formatter("yyyy-MM-dd HH:mm:ss", timeZone: timeZone).string(from: date)
    }

    /// widgets.py row: the AI summary in full color, else the first prompt,
    /// else the title, else "(no prompt)" dimmed. Newlines are flattened.
    static func rowText(for session: HolyArchiveSession) -> HolyArchiveRowText {
        if let summary = session.summary?.holyArchiveNilIfBlank {
            return .init(text: flatten(summary), isFallback: false)
        }
        if let prompt = HolyArchiveText.firstRealLine(in: session.firstPrompt) {
            return .init(text: flatten(prompt), isFallback: true)
        }
        if let title = session.title.holyArchiveNilIfBlank {
            return .init(text: flatten(title), isFallback: true)
        }
        return .init(text: "(no prompt)", isFallback: true)
    }

    static func flatten(_ value: String) -> String {
        value.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Project columns fit the full name by default; the user can narrow them by dragging.
    static func projectLabel(_ session: HolyArchiveSession) -> String {
        session.projectName
    }

    static func childCountText(_ count: Int) -> String {
        count > 0 ? String(count) : "·"
    }

    // MARK: Heads

    /// app.py parent header: "All Sessions (500/78927 newest first)",
    /// "🧠 Claude Code (123 sessions)", or in search mode
    /// "Search: q (N sessions, M matches · by relevance)" — as a `$` prompt.
    static func listHead(
        query: String,
        filter: HolyArchiveHarness?,
        shown: Int,
        total: Int,
        sort: HolyArchiveSort,
        matchingChildren: Int
    ) -> HolyArchiveListHead {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return .init(
                prompt: "agent-sessions search \"\(trimmed)\"",
                count: "\(shown) sessions · \(matchingChildren) child matches · \(sort.label)"
            )
        }
        let countText = total > shown ? "\(shown)/\(total) newest first" : "\(total) newest first"
        if let filter {
            return .init(prompt: "agent-sessions list --harness \(filter.rawValue)", count: countText)
        }
        return .init(prompt: "agent-sessions list", count: countText)
    }

    static func childrenHead(searching: Bool, count: Int) -> HolyArchiveListHead {
        .init(
            prompt: searching ? "agent-sessions children --matching" : "agent-sessions children",
            count: String(count)
        )
    }

    // MARK: Details

    /// widgets.py: `PARENT SESSION` (+ sub-agent count) or `SUB-AGENT` + agent.
    static func typeLine(for session: HolyArchiveSession, childCount: Int) -> String {
        if session.retainedTextConversationID != nil {
            // Not a sub-agent: predecessor messages of the parent conversation
            // that Holy's own transcript does not hold word for word.
            return "retained text · agent-sessions"
        }
        if session.isChild {
            return "sub-agent · \(session.childType ?? "unknown")"
        }
        return childCount > 0 ? "parent session · \(childCount) sub-agents" : "parent session"
    }

    /// widgets.py display title: child → child type; empty or "New Session"
    /// → project name; clipped at 50.
    static func detailTitle(for session: HolyArchiveSession) -> String {
        var title = session.title
        if session.isChild {
            title = session.childType ?? session.title
        } else if title.holyArchiveNilIfBlank == nil || title == "New Session" {
            title = session.projectName
        }
        return HolyMannaBoardPresentation.clip(title, HolyArchiveMetrics.detailTitleCharacters)
    }

    /// widgets.py excerpt boxes: the first N characters with a truncation note.
    static func excerpt(_ text: String, limit: Int, empty: String) -> String {
        guard let value = text.holyArchiveNilIfBlank else { return empty }
        guard value.count > limit else { return value }
        return String(value.prefix(limit)) + "\n... (truncated)"
    }

    static func responseLimit(for session: HolyArchiveSession) -> Int {
        session.isChild ? HolyArchiveMetrics.childResponseCharacters : HolyArchiveMetrics.promptCharacters
    }

    // MARK: Ask chat

    /// Rows become turns: a user message opens one; tool calls and tool
    /// outputs are its steps; the first plain assistant message closes it.
    static func researchTurns(_ messages: [HolyArchiveResearchMessage]) -> [HolyArchiveResearchTurn] {
        var turns: [HolyArchiveResearchTurn] = []
        var user: HolyArchiveResearchMessage?
        var activity: [HolyArchiveResearchMessage] = []
        var answer: HolyArchiveResearchMessage?
        var open = false
        func flush() {
            guard open else { return }
            turns.append(.init(id: user?.id ?? activity.first?.id ?? answer?.id ?? Int64(turns.count), user: user, activity: activity, answer: answer))
            user = nil
            activity = []
            answer = nil
            open = false
        }
        for message in messages {
            switch message.role {
            case .user:
                flush()
                user = message
                open = true
            case .assistant where message.toolCallJSON == nil:
                if answer != nil { flush() }
                answer = message
                open = true
            default:
                if answer != nil { flush() }
                activity.append(message)
                open = true
            }
        }
        flush()
        return turns
    }

    /// The folded steps line: "3 steps · scoped projects · searched “kernel zone” · read 2 sessions".
    static func activitySummary(_ activity: [HolyArchiveResearchMessage]) -> String {
        var scoped: [String] = []
        var listed = false
        var searches: [String] = []
        var sessions: [String] = []
        var others: [String] = []
        var steps = 0
        for message in activity where message.toolCallJSON != nil {
            steps += 1
            guard let call = toolCall(message) else { continue }
            switch call.name {
            case "today": continue
            case "list_projects": if !scoped.contains("projects") { scoped.append("projects") }
            case "list_tags": if !scoped.contains("tags") { scoped.append("tags") }
            case "find_sessions": listed = true
            case "search_sessions":
                let query = (call.arguments["query"] as? String)?.holyArchiveNilIfBlank
                let phrase = query.map { "searched \u{201C}\($0)\u{201D}" } ?? "searched the library"
                if !searches.contains(phrase) { searches.append(phrase) }
            case "get_session", "get_messages", "get_chunks":
                if let id = call.arguments["session_id"] as? String, !sessions.contains(id) { sessions.append(id) }
            default:
                if !others.contains(call.name) { others.append(call.name) }
            }
        }
        var parts: [String] = []
        if !scoped.isEmpty { parts.append("scoped " + scoped.joined(separator: " and ")) }
        if listed { parts.append("listed sessions") }
        parts += searches
        if !sessions.isEmpty { parts.append("read \(sessions.count) session\(sessions.count == 1 ? "" : "s")") }
        parts += others
        let head = "\(steps) step\(steps == 1 ? "" : "s")"
        return parts.isEmpty ? head : head + " · " + parts.joined(separator: " · ")
    }

    /// The recorded call behind a tool-call row: `{"call_id","name","arguments"}`,
    /// arguments being the model's JSON text.
    static func toolCall(_ message: HolyArchiveResearchMessage) -> (name: String, arguments: [String: Any])? {
        guard let json = message.toolCallJSON,
              let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let name = object["name"] as? String else { return nil }
        let text = object["arguments"] as? String ?? "{}"
        let arguments = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
        return (name, arguments)
    }

    /// Fenced code blocks out, prose between them kept whole; an unterminated
    /// fence still renders as code.
    static func answerBlocks(_ text: String) -> [HolyArchiveAnswerBlock] {
        var blocks: [HolyArchiveAnswerBlock] = []
        var prose: [String] = []
        var code: [String] = []
        var inCode = false
        func flushProse() {
            let joined = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.isEmpty { blocks.append(.prose(joined)) }
            prose = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inCode {
                    blocks.append(.code(code.joined(separator: "\n")))
                    code = []
                } else {
                    flushProse()
                }
                inCode.toggle()
                continue
            }
            if inCode { code.append(String(line)) } else { prose.append(String(line)) }
        }
        if inCode { blocks.append(.code(code.joined(separator: "\n"))) }
        flushProse()
        return blocks
    }

    /// Inline markdown (emphasis, code spans, links) for prose; the text
    /// itself when it does not parse.
    static func inlineMarkdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    /// The intelligence menu's words, in the cockpit's lowercase.
    static func effortLabel(_ value: String) -> String {
        if value == "default" { return "model default" }
        if Int(value) != nil { return "\(value) thinking tokens" }
        return value
    }

    /// The footer's key legend, as the TUI prints it.
    static let keyLegend = "enter copy · r resume · t transcript · / search · f filter · s sort · i reindex · ? ask · ^t tag · ^n note · esc back"
    static let remoteKeyLegend = "r resume on host · t transcript · / search · f filter · s sort · i reindex · ? ask · esc back"
    static let transcriptLegend = "c copy all · / find · n next · esc back"
    static let askLegend = "return send · shift-return newline · esc sessions"

    // MARK: Columns

    static func columns(for sessions: [HolyArchiveSession], childCounts: [String: Int]) -> HolyArchiveColumnWidths {
        let projects = sessions.map { projectLabel($0).count }.max() ?? 0
        let sources = sessions.map { sourceLabel(for: $0).count }.max() ?? 0
        let children = sessions.map { childCountText(childCounts[$0.id] ?? 0).count }.max() ?? 0
        return .init(
            date: HolyMannaBoardMetrics.columnWidth(contentCharacters: "00-00 00:00".count, headerCharacters: "date".count),
            harness: HolyMannaBoardMetrics.columnWidth(contentCharacters: sources, headerCharacters: "source".count),
            project: HolyMannaBoardMetrics.columnWidth(contentCharacters: projects, headerCharacters: "project".count),
            children: HolyMannaBoardMetrics.columnWidth(contentCharacters: children, headerCharacters: "sub".count)
        )
    }

    static func childColumns(for children: [HolyArchiveSession]) -> HolyArchiveChildColumnWidths {
        let types = min(
            children.map { ($0.childType ?? "sub-agent").count }.max() ?? 0,
            HolyArchiveMetrics.childTypeCharacters
        )
        return .init(type: HolyMannaBoardMetrics.columnWidth(contentCharacters: types, headerCharacters: "type".count))
    }
}
