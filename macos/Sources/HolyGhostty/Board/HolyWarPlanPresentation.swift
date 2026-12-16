import AppKit
import SwiftUI

private typealias BoardPresent = HolyMannaBoardPresentation

// War Plan renders a terminal-style dispatch table with seven bordered columns, wrapped
// cells, and semantic token colors. Its presentation contract is independent of the Board
// ledger.

/// War Plan's own colors: a deep slate canvas, slate rules, and one hue per
/// kind of token.
enum HolyWarPlanPalette {
    /// What dims the workspace behind the popup.
    static let backdrop = Color.black.opacity(0.48)
    static let card = Color(holyHex: 0x171A23)
    static let canvas = Color(holyHex: 0x13161E)
    static let headerFill = Color(holyHex: 0x1B1F2A)
    static let band = Color(holyHex: 0x191D27)
    static let rule = Color(holyHex: 0x2E3440)
    static let ruleStrong = Color(holyHex: 0x3B4252)
    /// Titles and everything set bold.
    static let white = Color(holyHex: 0xECEFF4)
    /// Prose.
    static let text = Color(holyHex: 0xD8DEE9)
    /// Asides, set italic.
    static let note = Color(holyHex: 0xA7B0C0)
    /// Placeholders. 4.9:1 on the canvas, above the 4.5:1 floor.
    static let faint = Color(holyHex: 0x7B8698)
    /// Manna ids, and the people in the plan.
    static let gold = Color(holyHex: 0xE5C07B)
    static let sky = Color(holyHex: 0x61AFEF)
    static let violet = Color(holyHex: 0xC678DD)
    static let cyan = Color(holyHex: 0x56B6C2)
    static let emerald = Color(holyHex: 0x6FCF97)
    static let green = Color(holyHex: 0x98C379)
    static let coral = Color(holyHex: 0xE06C75)
    static let amber = Color(holyHex: 0xE5A04B)
    /// The popup's border runs steel to indigo to amber.
    static let steel = Color(holyHex: 0x9FB4D8)
    static let indigo = Color(holyHex: 0x7C8CF8)
    /// The shading under every other row, and under the pointer.
    static let alternateRow = Color.white.opacity(0.022)
    static let hoveredRow = Color.white.opacity(0.055)

    static func color(forBoardTone tone: HolyWarPlanBoardTone) -> Color {
        switch tone {
        case .indigo: indigo
        case .emerald: emerald
        case .cyan: cyan
        }
    }

    static func color(for role: HolyWarPlanToken.Role) -> Color {
        switch role {
        case .plain: text
        case .bright: white
        case .note: note
        case .faint: faint
        case .id: gold
        case .priority, .code: sky
        case .tag, .flag: violet
        case .path, .active, .repoCyan: cyan
        case .good, .repoEmerald: emerald
        case .ready: green
        case .blocked: coral
        case .check: amber
        case .repoIndigo: indigo
        }
    }
}

/// The popup's measures, in points.
enum HolyWarPlanMetrics {
    // The popup floats over the whole window and leaves the workspace
    // visible on every side; the top margin clears the traffic lights.
    static let sideMargin: CGFloat = 28
    static let topMargin: CGFloat = 38
    static let bottomMargin: CGFloat = 28
    static let cornerRadius: CGFloat = 10
    static let borderWidth: CGFloat = 1.5
    static let cardPadding: CGFloat = 16

    static let bodySize: CGFloat = 12
    static let titleSize: CGFloat = 15
    static let badgeSize: CGFloat = 11
    static let lineSpacing: CGFloat = 3
    static let ruleWidth: CGFloat = 1
    static let cellHorizontalPadding: CGFloat = 10
    static let cellVerticalPadding: CGFloat = 8
    static let headerRowHeight: CGFloat = 30
    static let searchFieldWidth: CGFloat = 220
    static let searchFieldHeight: CGFloat = 24
    static let footerHeight: CGFloat = 28

    /// Four calm columns: `item` takes all remaining horizontal room so titles
    /// read cleanly on one or two lines; `lab`, `blocked`, and `scope` hold
    /// concise, non-repetitive facts.
    static let fixedColumns: [(column: HolyWarPlanColumn, share: CGFloat, floor: CGFloat)] = [
        (.scope, 0.29, 250),
        (.lab, 0.095, 98),
        (.blocked, 0.135, 140),
        (.action, 0.145, 168),
    ]
    static let itemFloor: CGFloat = 280
    static let minimumTableWidth: CGFloat = fixedColumns.reduce(itemFloor) { $0 + $1.floor }

    /// The strip at the table's right edge a scroll bar stands in when the
    /// system draws one that takes room. Reserved always, so the columns do
    /// not move when a mouse is plugged in or the rows outgrow the popup.
    static var scrollerGutter: CGFloat {
        NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
    }

    /// Where the popup sits in a window of `size`.
    static func cardRect(in size: CGSize) -> CGRect {
        CGRect(
            x: sideMargin,
            y: topMargin,
            width: max(0, size.width - 2 * sideMargin),
            height: max(0, size.height - topMargin - bottomMargin)
        )
    }

    /// A click on the dimmed margin closes the popup; a click on it does not.
    static func closesOnClick(at point: CGPoint, in size: CGSize) -> Bool {
        !cardRect(in: size).contains(point)
    }
}

enum HolyWarPlanColumn: String, CaseIterable, Identifiable, Sendable {
    case item
    case scope
    case lab
    case blocked
    case action

    var id: String { rawValue }

    var title: String {
        switch self {
        case .item: "Item"
        case .scope: "Summary"
        case .lab: "Agent"
        case .blocked: "Waits On"
        case .action: "Action"
        }
    }

    var help: String {
        switch self {
        case .item: "Ticket ID, priority, and clean title"
        case .scope: "Plain-English summary of what this ticket does and what it unlocks"
        case .lab: "Assigned runtime and thinking level"
        case .blocked: "Standing blockers or shared-file wave spacing (quiet when clear)"
        case .action: "Dedicated launch and completion controls"
        }
    }
}

/// The seven columns' widths, in column order, and the rules between them.
struct HolyWarPlanColumnWidths: Equatable, Sendable {
    let widths: [CGFloat]

    func width(_ column: HolyWarPlanColumn) -> CGFloat {
        guard let index = HolyWarPlanColumn.allCases.firstIndex(of: column), widths.indices.contains(index) else {
            return 0
        }
        return widths[index]
    }

    var total: CGFloat { widths.reduce(0, +) }

    /// The x of the rule between each pair of neighbouring columns.
    var dividers: [CGFloat] {
        var edge: CGFloat = 0
        return widths.dropLast().map { width in
            edge += width
            return edge
        }
    }
}

/// One run of a cell's text: the words and what kind of thing they are.
struct HolyWarPlanToken: Equatable, Sendable {
    enum Role: Equatable, Sendable {
        case plain
        case bright
        /// An aside.
        case note
        case faint
        /// A Manna id.
        case id
        /// A priority or phase tag: `[P0]`, `P1.1`.
        case priority
        case tag
        /// An identifier, a call, a setting.
        case code
        /// A file or folder path, and a checkout's isolation.
        case path
        case flag
        case good
        case active
        case ready
        case blocked
        case check
        case repoIndigo
        case repoEmerald
        case repoCyan
    }

    let text: String
    let role: Role
    var bold = false
    var italic = false
    var struck = false

    init(_ text: String, _ role: Role = .plain, bold: Bool = false, italic: Bool = false, struck: Bool = false) {
        self.text = text
        self.role = role
        self.bold = bold
        self.italic = italic
        self.struck = struck
    }
}

extension [HolyWarPlanToken] {
    /// The cell as plain words.
    var plain: String { map(\.text).joined() }

    func texts(_ role: HolyWarPlanToken.Role) -> [String] {
        filter { $0.role == role }.map(\.text)
    }
}

/// Where a row stands, as the compact badge under its title says it.
struct HolyWarPlanBadge: Equatable, Sendable {
    enum Tone: Equatable, Sendable {
        case done
        case active
        case ready
        case blocked
        case review
        case check
        case quiet
    }

    let label: String
    let tone: Tone
}

/// Who performs a row, as the Lab column says it.
struct HolyWarPlanLab: Equatable, Sendable {
    enum Tone: Equatable, Sendable {
        case codex
        case claude
        case antigravity
        /// The owner's own check, and a lead's review.
        case human
        /// No dispatch block: the worker pickers' saved choice will run.
        case pickerDefault
        case other
    }

    let name: String
    let tone: Tone
    /// "flagship · max", "your check", "picker default · high".
    let detail: String
    let help: String
}

/// What a wave says to each of its rows.
struct HolyWarPlanWaveFacts: Equatable, Sendable {
    let title: String
    let cadence: String
    let number: Int?
    let isFinalGate: Bool

    init(_ wave: HolyWarPlanWave) {
        title = wave.title
        cadence = wave.cadence
        number = wave.number
        isFinalGate = wave.isFinalGate
    }
}

/// One line of the table: a row, a finished wave folded to a line, or a
/// sentence standing where rows would be.
struct HolyWarPlanTableEntry: Identifiable, Equatable {
    enum Kind: Equatable {
        case waveHeader
        case areaHeader(label: String)
        case folded
        case foldedMaintenance(waveID: String, count: Int, expanded: Bool)
        case foldedVerifyAndSpecs(waveID: String, count: Int, expanded: Bool)
        case foldedChecks(waveID: String, count: Int, expanded: Bool)
        case row(HolyWarPlanRow)
        case message(String)
    }

    let id: String
    let kind: Kind
    var wave: HolyWarPlanWaveFacts?
    /// The wave's "3/4 done".
    var progress = ""
    var doneCount = 0
    var totalCount = 0
    var isFrontier = false
    /// The row's place among the rows on screen, for the alternate shading.
    var stripe = 0
    /// The first row of its wave on screen.
    var leadsWave = false
    /// The last row of its wave: the rule under it is the stronger one.
    var closesWave = false

    /// Where an arrival scrolls to: the head of a numbered wave.
    var anchor: String? {
        guard let number = wave?.number else { return nil }
        switch kind {
        case .waveHeader, .folded: return HolyWarPlanPresentation.anchor(wave: number)
        case .areaHeader, .foldedMaintenance, .foldedVerifyAndSpecs, .foldedChecks, .row, .message: return nil
        }
    }
}

/// War Plan's rendering rules, as pure functions the view and the tests
/// share.
enum HolyWarPlanPresentation {
    // MARK: Words

    static let name = "War Plan"
    static let title = "War Plan"
    /// The Board's door to the popup, with the key that opens it anywhere.
    static let launchControlTitle = "[war plan · ⌘W]"
    static let closeControlTitle = "[× Esc / ⌘W]"
    /// What the popup says when no board is in focus to layer.
    static let chooseBoardPrompt = "Choose a board to open its War Plan."

    static func footerHint(foldsFinished: Bool) -> String {
        "⌘W war plan · c \(foldsFinished ? "show" : "fold") finished waves · Esc close"
    }

    /// The wave's own control.
    static func launchTitle(wave: Int, count: Int? = nil) -> String {
        if let count, count > 0 {
            return count == 1 ? "[Launch Wave \(wave) · 1 builder]" : "[Launch Wave \(wave) · \(count) builders]"
        }
        return "[Launch Wave \(wave)]"
    }

    static func linkedBoardsTitle(_ boardNames: [String]) -> String {
        "[+ linked: \(boardNames.joined(separator: ", "))]"
    }

    static func repoRole(for tone: HolyWarPlanBoardTone) -> HolyWarPlanToken.Role {
        switch tone {
        case .indigo: .repoIndigo
        case .emerald: .repoEmerald
        case .cyan: .repoCyan
        }
    }

    static func referenceTokens(_ ref: HolyWarPlanItemRef) -> [HolyWarPlanToken] {
        guard let boardName = ref.boardName, !boardName.isEmpty else {
            return [.init(ref.issueID, .id)]
        }
        return [
            .init("\(boardName):", repoRole(for: ref.boardTone ?? .cyan)),
            .init(ref.issueID, .id),
        ]
    }

    static func launchHelp(wave: Int, count: Int) -> String {
        "Review wave \(wave)'s \(count) unlocked builder \(count == 1 ? "row" : "rows"), then check and launch \(count == 1 ? "it" : "them")"
    }

    // MARK: Columns

    static func columnWidths(tableWidth: CGFloat) -> HolyWarPlanColumnWidths {
        let width = max(tableWidth, HolyWarPlanMetrics.minimumTableWidth)
        let fixed = HolyWarPlanMetrics.fixedColumns.map { max($0.floor, (width * $0.share).rounded()) }
        let item = max(HolyWarPlanMetrics.itemFloor, width - fixed.reduce(0, +))
        return .init(widths: [item] + fixed)
    }

    /// "Blocked By (Waits On)" keeps its aside in the aside's color.
    static func headerTokens(_ column: HolyWarPlanColumn) -> [HolyWarPlanToken] {
        let title = column.title
        guard let open = title.firstIndex(of: "("), let close = title.lastIndex(of: ")"), open < close else {
            return [.init(title, .bright, bold: true)]
        }
        return [
            .init(String(title[..<open]) + "(", .bright, bold: true),
            .init(String(title[title.index(after: open) ..< close]), .code),
            .init(String(title[close...]), .bright, bold: true),
        ]
    }

    // MARK: The header block

    /// "(Parent tracks: mn-60fd9a Phase 1 · mn-8a23d1 Phase 2 — launch the
    /// items below, not the parent tracks, when fanning out in parallel.)"
    static func legend(_ tracks: [HolyWarPlanTrack]) -> [HolyWarPlanToken] {
        guard !tracks.isEmpty else {
            return [.init("(These rows belong to no parent track — each one is its own lane.)", .note, italic: true)]
        }
        var tokens: [HolyWarPlanToken] = [
            .init(tracks.count == 1 ? "(Parent track: " : "(Parent tracks: ", .note, italic: true),
        ]
        for (index, track) in tracks.enumerated() {
            if index > 0 { tokens.append(.init(" · ", .note, italic: true)) }
            if let boardName = track.boardName, !boardName.isEmpty {
                tokens.append(.init("\(boardName):", repoRole(for: track.boardTone ?? .indigo), italic: true))
            }
            tokens.append(.init(track.id, .id))
            let name = trackName(track.title)
            if !name.isEmpty { tokens.append(.init(" " + name, .note, italic: true)) }
        }
        tokens.append(.init(" — launch the ", .note, italic: true))
        tokens.append(.init("items", .bright, bold: true, italic: true))
        tokens.append(.init(
            " below, not the parent \(tracks.count == 1 ? "track" : "tracks"), when fanning out in parallel.)",
            .note, italic: true
        ))
        return tokens
    }

    /// A track's name as the legend prints it: its title without the
    /// subtitle a colon or a dash sets off. "The Second Chair: co-coder
    /// companion for the focused session" is The Second Chair.
    static func trackName(_ title: String) -> String {
        let short = BoardPresent.shortTrack(title)
        let cut = [": ", " — ", " – ", " - "]
            .compactMap { short.range(of: $0)?.lowerBound }
            .filter { $0 != short.startIndex }
            .min()
        guard let cut else { return short }
        return short[..<cut].trimmingCharacters(in: .whitespaces)
    }

    /// The legend's tooltip: every parent track's whole title and how much
    /// of it is still open.
    static func legendHelp(_ tracks: [HolyWarPlanTrack]) -> String {
        tracks.map { "\($0.legendID)  \(BoardPresent.shortTrack($0.title))  ·  \($0.open) open" }.joined(separator: "\n")
    }

    /// "26 items · 7 done · 3 in progress · 2 ready · 14 blocked · Wave 2
    /// is current", each count in its state's color.
    static func tally(_ plan: HolyWarPlan) -> [HolyWarPlanToken] {
        var tokens: [HolyWarPlanToken] = [
            .init("\(plan.total) \(plan.total == 1 ? "item" : "items")", .bright, bold: true),
            .init(" · "), .init("\(plan.done) done", .good),
        ]
        if plan.active > 0 { tokens += [.init(" · "), .init("\(plan.active) in progress", .active)] }
        if plan.ready > 0 { tokens += [.init(" · "), .init("\(plan.ready) ready", .ready)] }
        if plan.blocked > 0 { tokens += [.init(" · "), .init("\(plan.blocked) blocked", .blocked)] }
        if let frontier = plan.frontier {
            // The first wave with work left in it, running or not.
            tokens += [.init(" · "), .init("Wave \(frontier) is current", .note, italic: true)]
        }
        return tokens
    }

    /// The line the plan prints when the staffing file cannot be trusted.
    static func staffingNotice(_ policy: HolyMannaStaffingPolicy?) -> String? {
        guard let policy, !policy.valid else { return nil }
        return "staffing.yaml is not usable"
            + (policy.error.map { ": \($0)" } ?? "")
            + " · tickets resolve against built-in defaults until it is fixed"
    }

    // MARK: Wave

    /// "Wave 2 (4 parallel after Wave 1)": the title bold, the cadence an aside.
    static func waveTokens(_ wave: HolyWarPlanWaveFacts, done: Bool = false) -> [HolyWarPlanToken] {
        [
            .init(wave.title, done ? .note : .bright, bold: true),
            .init(" (\(wave.cadence))", .note, italic: true),
        ]
    }

    /// A finished wave folds to one line while the fold is on. A search
    /// unfolds everything: a match inside a folded wave must not hide.
    static func isCollapsed(_ wave: HolyWarPlanWave, foldsFinished: Bool, searching: Bool) -> Bool {
        foldsFinished && wave.isFinished && !searching
    }

    /// The scroll position of a numbered wave's first row.
    static func anchor(wave: Int) -> String {
        "war-plan-wave-\(wave)"
    }

    // MARK: Manna Item

    /// The catalog owns title cleanup and priority. A missing catalog leaves
    /// the authored title intact, including brackets, without local guessing.
    static func itemTokens(_ row: HolyWarPlanRow) -> [HolyWarPlanToken] {
        let item = row.item
        let done = row.isDone
        var tokens: [HolyWarPlanToken] = [.init(item.id, .id, bold: true)]
        if row.showsBoardBadge {
            tokens.append(.init(" "))
            tokens.append(.init("[\(row.boardName)]", repoRole(for: row.boardTone), bold: !done))
        }
        if let priority = nonblank(item.steward?.priority) {
            tokens.append(.init(" [\(priority.uppercased())]", done ? .faint : .priority))
        }
        tokens.append(.init(" "))
        tokens.append(.init(item.steward?.displayTitle ?? item.title,
                            done ? .note : .bright, bold: !done, struck: done))
        return tokens
    }

    static func cleanItemTokens(_ row: HolyWarPlanRow) -> [HolyWarPlanToken] { itemTokens(row) }

    /// Where the row stands. A finished row says done; a claimable row that
    /// is a review or the owner's own check says whose it is, where a
    /// builder row says ready. Blocker ids have their own column, so a
    /// blocked row keeps only the word.
    static func stateCell(for row: HolyWarPlanRow) -> HolyMannaStateCell {
        if row.isDone { return .init(word: "done", keepCase: nil, cls: "done") }
        let state = row.effectiveWorkflowState
        if state == "ready", let gate = row.actor.gateLabel {
            return .init(word: gate, keepCase: nil, cls: row.actor == .owner ? "decision" : "dream")
        }
        if state == "waiting" {
            return .init(word: "blocked", keepCase: nil, cls: "waiting")
        }
        return BoardPresent.stateCell(for: row.item)
    }

    static let liveRunBadge = HolyWarPlanBadge(label: "LIVE RUN", tone: .check)
    static let suspectedBlockerBadge = HolyWarPlanBadge(label: "SUSPECTED BLOCKER", tone: .check)
    static let liveRunsAreaLabel = "Live Staging & Batch · Launch Individually"

    static func badge(for row: HolyWarPlanRow) -> HolyWarPlanBadge {
        if !row.isDone, row.section == .waiting || row.section == .liveRuns, row.hasSuspectedBlocker {
            return suspectedBlockerBadge
        }
        if !row.isDone, row.section == .liveRuns { return liveRunBadge }
        let cell = stateCell(for: row)
        let tone: HolyWarPlanBadge.Tone = switch cell.cls {
        case "done": .done
        case "active", "working": .active
        case "ready": .ready
        case "waiting", "failed": .blocked
        case "dream": .review
        case "decision", "needs-user": .check
        default: .quiet
        }
        return .init(label: cell.word.uppercased(), tone: tone)
    }

    /// The longest badge that still shares its line with the 22 pt done check
    /// in the narrowest Action column: `IN PROGRESS`, `LEAD REVIEW` and the
    /// rest fit; `SUSPECTED BLOCKER` moves the check to the line below.
    static let badgeCharactersBesideCheck = 12

    static func badgeLeavesRoomForCheck(_ badge: HolyWarPlanBadge) -> Bool {
        badge.label.count <= badgeCharactersBesideCheck
    }

    /// The pill beside the state badge when a live run is held somewhere
    /// other than its own area, so both facts read at a glance.
    static func secondaryBadge(for row: HolyWarPlanRow) -> HolyWarPlanBadge? {
        guard !row.isDone, row.isLiveRun, badge(for: row) != liveRunBadge else { return nil }
        return liveRunBadge
    }

    /// The row's one-click Block control: `[Block mn-xxxxxx]`, or
    /// `[Block N]` when Steward suspects several.
    static func blockControlTitle(for row: HolyWarPlanRow) -> String? {
        guard !row.isDone else { return nil }
        switch row.suspectedMissingBlockers.count {
        case 0: return nil
        case 1: return "[Block \(row.suspectedMissingBlockers[0].blockedBy)]"
        case let count: return "[Block \(count)]"
        }
    }

    static func blockControlHelp(for row: HolyWarPlanRow) -> String {
        let ids = row.suspectedMissingBlockers.map(\.blockedBy).joined(separator: ", ")
        return "Record \(ids) as a blocker of \(row.item.id) on the \(row.boardName) board"
    }

    // MARK: Lab

    static func lab(for row: HolyWarPlanRow, pickerDefault: HolyMannaWorkerProfile) -> HolyWarPlanLab {
        switch row.actor {
        case .owner:
            return .init(name: "Human", tone: .human, detail: "your check",
                         help: "The owner's own check: no worker is opened for it")
        case .reviewer:
            return .init(name: "Lead", tone: .human,
                         detail: (["review"] + [row.staffing?.label].compactMap { $0 }).joined(separator: " · "),
                         help: "A lead's review: no worker is opened for it")
        case let .unrecognized(value):
            return .init(name: value, tone: .other, detail: "not launched from the plan",
                         help: "This build does not know the actor “\(value)” and never launches it by elimination")
        case .builder:
            break
        }
        if row.isDone, row.staffing == nil {
            // Nothing on a finished ticket says who did it.
            return .init(name: "—", tone: .other, detail: "", help: "This ticket carried no lab when it closed")
        }
        if let staffing = row.staffing {
            let tone: HolyWarPlanLab.Tone = switch staffing.runtime {
            case .codex: .codex
            case .claude: .claude
            case .antigravity: .antigravity
            default: .other
            }
            return .init(name: staffing.runtime.displayName, tone: tone, detail: staffing.detail,
                         help: "Staffed by this ticket's Manna dispatch block: \(staffing.label)")
        }
        if let named = row.item.staffedDispatch?.runtime {
            return .init(name: named, tone: .other, detail: "not launchable here",
                         help: "This ticket names a lab Holy cannot launch. Started from here, it takes the worker pickers' saved choice.")
        }
        return .init(name: pickerDefault.runtime.displayName, tone: .pickerDefault,
                     detail: "default · \(pickerDefault.level.rawValue)",
                     help: "This ticket names no lab: it starts with the worker pickers' saved choice")
    }

    /// A ticket's dispatch block on one line, for the Board's inspector.
    static func dispatchSummary(_ dispatch: HolyMannaDispatch) -> String {
        var parts: [String] = []
        let actor = HolyWarPlanActor(dispatch: dispatch.actor)
        parts.append(actor.gateLabel ?? "builder")
        if let staffing = HolyWarPlanStaffing(dispatch: dispatch) {
            parts.append(staffing.label)
            if staffing.modelSource == "staffing_yaml", !staffing.model.isEmpty {
                parts.append("model \(staffing.model)")
            } else if staffing.modelSource == "unconfigured" {
                parts.append("model not set in staffing.yaml")
            }
        }
        if let isolation = dispatch.isolation { parts.append(isolation) }
        if let wave = dispatch.waveHint { parts.append("wave \(wave) or later") }
        return parts.joined(separator: " · ")
    }

    // MARK: Parallelism & Isolation

    /// How many of a row's wave-mates are named before the rest are
    /// counted. A campaign's waves are this size or smaller and name every
    /// mate. A backlog's first wave can hold most of a board: there a row
    /// names the mates of its own track and counts the others.
    static let namedPeerLimit = 5

    /// "(Worktree)", "(Checkout)", or the ticket's own word.
    static func isolationNote(_ isolation: String?) -> String? {
        guard let isolation = isolation?.trimmingCharacters(in: .whitespaces), !isolation.isEmpty else { return nil }
        return "(" + isolation.prefix(1).uppercased() + isolation.dropFirst() + ")"
    }

    /// "Parallel w/ mn-64491c, mn-0b9280 (Worktree)", "Single lane",
    /// "Final release gate". A wave short enough to name whole names every
    /// mate, the row's own track first. In a longer wave a row names the
    /// mates of its own track when those are few enough to name, and
    /// otherwise says how many it runs beside. No list is cut short at an
    /// arbitrary mate.
    static func parallelTokens(_ row: HolyWarPlanRow, wave: HolyWarPlanWaveFacts, trackOf: (String) -> String? = { _ in nil }) -> [HolyWarPlanToken] {
        guard !row.isDone, let number = row.wave else { return [.init("—", .faint)] }
        var tokens: [HolyWarPlanToken] = []
        if wave.isFinalGate {
            tokens.append(.init("Final release gate"))
        } else if row.peerRefs.isEmpty {
            if !row.pacedAfterRefs.isEmpty {
                tokens.append(.init("After ", .note, italic: true))
                for (index, ref) in row.pacedAfterRefs.enumerated() {
                    if index > 0 { tokens.append(.init(", ", .note, italic: true)) }
                    tokens += referenceTokens(ref)
                }
                if let shared = row.pacedSharedPath, !shared.isEmpty {
                    tokens.append(.init(" · shares ", .note, italic: true))
                    tokens.append(.init(shared, .path))
                }
            } else {
                tokens.append(.init("Single lane"))
            }
        } else {
            let own = row.item.track
            let scopedOwn = own.map { "\(row.boardName):\($0)" }
            let mates: [HolyWarPlanItemRef] = if let own {
                row.peerRefs.filter { ref in
                    let candidate = trackOf(ref.displayID) ?? (ref.boardName == nil ? trackOf(ref.issueID) : nil)
                    return candidate == scopedOwn || (ref.boardName == nil && candidate == own)
                }
            } else {
                []
            }
            let named: [HolyWarPlanItemRef]
            if row.peerRefs.count <= namedPeerLimit {
                named = mates + row.peerRefs.filter { !mates.contains($0) }
            } else {
                named = mates.count <= namedPeerLimit ? mates : []
            }
            let rest = row.peerRefs.count - named.count
            tokens.append(.init("Parallel w/ "))
            for (index, ref) in named.enumerated() {
                if index > 0 { tokens.append(.init(", ")) }
                tokens += referenceTokens(ref)
            }
            if named.isEmpty {
                tokens.append(.init("\(rest) others in Wave \(number)"))
                if !mates.isEmpty { tokens.append(.init(" (\(mates.count) in its track)", .note, italic: true)) }
            } else if rest > 0 {
                tokens.append(.init(" + \(rest) more in Wave \(number)", .note, italic: true))
            }
            if !row.pacedAfterRefs.isEmpty {
                tokens.append(.init(" · after ", .note, italic: true))
                for (index, ref) in row.pacedAfterRefs.enumerated() {
                    if index > 0 { tokens.append(.init(", ", .note, italic: true)) }
                    tokens += referenceTokens(ref)
                }
                if let shared = row.pacedSharedPath, !shared.isEmpty {
                    tokens.append(.init(" (shares ", .note, italic: true))
                    tokens.append(.init(shared, .path))
                    tokens.append(.init(")", .note, italic: true))
                }
            }
        }
        if let note = isolationNote(row.isolation) {
            tokens.append(.init(" "))
            tokens.append(.init(note, .path, italic: true))
        }
        return tokens
    }

    // MARK: Blocked By, Unlocks

    static func blockedTokens(_ row: HolyWarPlanRow) -> [HolyWarPlanToken] {
        guard !row.isDone else { return [.init("—", .faint)] }
        guard !row.blockerRefs.isEmpty else { return [.init("None", .bright, bold: true)] }
        var tokens: [HolyWarPlanToken] = []
        for (index, blocker) in row.blockerRefs.enumerated() {
            if index > 0 { tokens.append(.init(", ")) }
            tokens += referenceTokens(blocker)
            if blocker.isMissing { tokens.append(.init(" (missing)", .blocked, italic: true)) }
        }
        return tokens
    }

    static func unlocksTokens(_ row: HolyWarPlanRow, wave: HolyWarPlanWaveFacts) -> [HolyWarPlanToken] {
        guard !row.unlockRefs.isEmpty else {
            if row.isDone { return [.init("—", .faint)] }
            return [.init(wave.isFinalGate ? "Final Gate" : "None", .bright, bold: true)]
        }
        var tokens: [HolyWarPlanToken] = []
        for (index, unlock) in row.unlockRefs.enumerated() {
            if index > 0 { tokens.append(.init(", ")) }
            tokens += referenceTokens(unlock)
        }
        return tokens
    }

    // MARK: Scope & Why This Lab

    /// A lead runs to the end of the sentence that carries it past this
    /// many characters: about two lines of the scope column in a window of
    /// the workspace's default size, so a one-clause opener ("Revised per
    /// review.") is never the whole cell.
    static let scopeLeadFloor = 140
    /// A lead longer than this is one sentence that never ends: it is cut
    /// at a word and says so. About seven lines of the same column.
    static let scopeLeadCeiling = 440

    /// What the row is for: the plan author's reason for staffing it this
    /// way; else the ticket's summary; else the lead of its description. A
    /// ticket nobody staffed still says what it is.
    static func scopeText(_ row: HolyWarPlanRow) -> String {
        if let summary = row.item.steward?.summary { return summary }
        if let rationale = nonblank(row.authoredRationale) { return collapse(rationale) }
        if let summary = nonblank(row.item.summary) { return lead(summary) }
        if let description = nonblank(row.item.description) { return lead(description) }
        return nonblank(row.item.digest).map(collapse) ?? ""
    }

    static func scopeTokens(_ row: HolyWarPlanRow) -> [HolyWarPlanToken] {
        let text = scopeText(row)
        guard !text.isEmpty else { return [.init("—", .faint)] }
        let tokens = prose(text)
        guard row.isDone else { return tokens }
        // A finished row's scope is history: its tokens keep their words
        // and give up their colors.
        return [.init(tokens.plain, .note)]
    }

    /// Calm Waits On / Pacing cell: quiet `—` when clear; speaks up only when
    /// blocked, spaced behind a shared-file mate, or pinned to main checkout.
    static func waitsAndPacingTokens(_ row: HolyWarPlanRow, wave: HolyWarPlanWaveFacts) -> [HolyWarPlanToken] {
        guard !row.isDone else { return [.init("—", .faint)] }
        var tokens: [HolyWarPlanToken] = []
        func newline() {
            if !tokens.isEmpty, tokens.last?.text != "\n" { tokens.append(.init("\n")) }
        }
        if !row.suspectedMissingBlockers.isEmpty {
            for suspect in row.suspectedMissingBlockers {
                newline()
                tokens.append(.init("Suspected: ", .check, bold: true))
                tokens.append(.init(suspect.blockedBy, .id, bold: true))
                let rationale = collapse(suspect.rationale)
                if !rationale.isEmpty {
                    tokens.append(.init("\n"))
                    tokens.append(.init(rationale, .note))
                }
            }
            newline()
        } else if row.section == .liveRuns {
            // The live note below says it; the raw reason would repeat it.
        } else if let reason = HolyWarPlan.reasonText(row.dispatchReason) {
            tokens.append(.init(reason, .note))
            tokens.append(.init("\n"))
        }
        if !row.blockerRefs.isEmpty {
            tokens.append(.init("Waits on ", .note))
            for (index, blocker) in row.blockerRefs.enumerated() {
                if index > 0 { tokens.append(.init(", ", .note)) }
                tokens += referenceTokens(blocker)
                if blocker.isMissing { tokens.append(.init(" (missing)", .blocked, italic: true)) }
            }
        } else if !row.pacedAfterRefs.isEmpty {
            tokens.append(.init("After ", .note))
            for (index, ref) in row.pacedAfterRefs.enumerated() {
                if index > 0 { tokens.append(.init(", ", .note)) }
                tokens += referenceTokens(ref)
            }
            if let shared = row.pacedSharedPath, !shared.isEmpty {
                tokens.append(.init(" · ", .faint))
                tokens.append(.init(shared, .path))
            }
        } else if wave.isFinalGate {
            tokens.append(.init("Final gate", .note, italic: true))
        }
        if row.isolation?.lowercased() == "checkout" {
            if !tokens.isEmpty, tokens.last?.text != "\n" { tokens.append(.init(" · ", .faint)) }
            tokens.append(.init("Main checkout", .check))
        }
        if row.isLiveRun {
            newline()
            tokens.append(.init(row.section == .liveRuns ? "Live staging / batch · launch individually"
                                                         : "Live staging / batch", .check))
            if !row.liveSurfaces.isEmpty {
                tokens.append(.init(" · ", .faint))
                for (index, surface) in row.liveSurfaces.enumerated() {
                    if index > 0 { tokens.append(.init(", ", .faint)) }
                    tokens.append(.init(surface, .code))
                }
            }
        }
        while tokens.last?.text == "\n" { tokens.removeLast() }
        return tokens.isEmpty ? [.init("—", .faint)] : tokens
    }

    static func compactPathLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let parts = trimmed.split(separator: "/").map(String.init)
        guard let last = parts.last else { return trimmed }
        if last.contains(".") {
            return last
        }
        return parts.suffix(2).joined(separator: "/")
    }

    /// Concrete Touches & Unlocks cell: touched files/modules and downstream
    /// items unlocked, falling back only to an explicit human-authored note.
    static func touchesAndUnlocksTokens(_ row: HolyWarPlanRow) -> [HolyWarPlanToken] {
        guard !row.isDone else { return [.init("—", .faint)] }
        var tokens: [HolyWarPlanToken] = []

        var seenPaths: Set<String> = []
        var shortPaths: [String] = []
        for raw in row.touchPaths {
            let short = compactPathLabel(raw)
            guard !short.isEmpty else { continue }
            if seenPaths.insert(short.lowercased()).inserted {
                shortPaths.append(short)
            }
        }
        if !shortPaths.isEmpty {
            let shown = Array(shortPaths.prefix(3))
            for (index, path) in shown.enumerated() {
                if index > 0 { tokens.append(.init(", ", .faint)) }
                tokens.append(.init(path, .path))
            }
            let extra = shortPaths.count - shown.count
            if extra > 0 {
                tokens.append(.init(" +\(extra)", .faint))
            }
        }

        if !row.unlockRefs.isEmpty {
            if !tokens.isEmpty { tokens.append(.init("\n")) }
            tokens.append(.init("→ ", .good))
            let shown = Array(row.unlockRefs.prefix(4))
            for (index, unlock) in shown.enumerated() {
                if index > 0 { tokens.append(.init(", ", .faint)) }
                tokens += referenceTokens(unlock)
            }
            let extra = row.unlockRefs.count - shown.count
            if extra > 0 {
                tokens.append(.init(" +\(extra)", .faint))
            }
        }

        if tokens.isEmpty, let authored = nonblank(row.authoredRationale) {
            return prose(lead(authored))
        }
        return tokens.isEmpty ? [.init("—", .faint)] : tokens
    }

    /// Strips default "flagship" chatter so the Agent cell reads cleanly
    /// ("high", "max", "fast · low", or an explicit model override).
    static func compactLabDetail(_ lab: HolyWarPlanLab) -> [String] {
        lab.detail
            .components(separatedBy: " · ")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "flagship" }
    }

    private static func nonblank(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func collapse(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The opening of a longer text: its first paragraph, sentence by
    /// sentence, until it has said enough.
    static func lead(_ text: String) -> String {
        let paragraph = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n\n")
            .first ?? ""
        let words = collapse(paragraph)
        // Sentences are taken whole until one ends past the floor. A
        // paragraph that never gets there is the lead, all of it.
        var end = words.endIndex
        var index = words.startIndex
        while index < words.endIndex {
            let next = words.index(after: index)
            if ".!?".contains(words[index]), next < words.endIndex, words[next] == " " {
                let after = words.index(after: next)
                // A sentence ends where the next one visibly starts.
                if after < words.endIndex,
                   words[after].isUppercase || words[after].isNumber || "([\"'“‘`".contains(words[after]),
                   words.distance(from: words.startIndex, to: next) >= scopeLeadFloor {
                    end = next
                    break
                }
            }
            index = next
        }
        var lead = String(words[..<end])
        if lead.count > scopeLeadCeiling {
            let cut = lead.prefix(scopeLeadCeiling)
            let boundary = cut.lastIndex(of: " ") ?? cut.endIndex
            lead = String(cut[..<boundary]).trimmingCharacters(in: CharacterSet(charactersIn: " ,;:—-")) + "…"
        }
        return lead
    }

    // MARK: Prose

    /// Prose with its technical words marked: Manna ids, `backticked`
    /// spans, file and folder paths, flags, and identifiers written the
    /// way code writes them.
    static func prose(_ text: String) -> [HolyWarPlanToken] {
        var tokens: [HolyWarPlanToken] = []
        var pending = ""
        func emit(_ token: HolyWarPlanToken) {
            if token.role == .plain {
                pending += token.text
                return
            }
            if !pending.isEmpty {
                tokens.append(.init(pending))
                pending = ""
            }
            tokens.append(token)
        }
        let segments = collapse(text).split(separator: "`", omittingEmptySubsequences: false)
        // An unpaired backtick is punctuation, not a span.
        let paired = segments.count % 2 == 1
        for (index, segment) in segments.enumerated() {
            if paired, index % 2 == 1 {
                let span = String(segment)
                if !span.isEmpty { emit(.init(span, role(ofCode: span))) }
            } else {
                if !paired, index > 0 { emit(.init("`")) }
                for token in words(segment) { emit(token) }
            }
        }
        if !pending.isEmpty { tokens.append(.init(pending)) }
        return tokens
    }

    private static func role(ofCode span: String) -> HolyWarPlanToken.Role {
        if isManna(id: span) { return .id }
        if isFlag(span) { return .flag }
        if isPath(span) { return .path }
        return .code
    }

    private static let leadingPunctuation: Set<Character> = ["(", "[", "{", "\"", "'", "“", "‘", "<"]
    private static let trailingPunctuation: Set<Character> = [
        ")", "]", "}", "\"", "'", "”", "’", ">", ".", ",", ";", ":", "!", "?", "…",
    ]

    private static func words(_ segment: Substring) -> [HolyWarPlanToken] {
        var tokens: [HolyWarPlanToken] = []
        var first = true
        for word in segment.split(separator: " ", omittingEmptySubsequences: false) {
            if !first { tokens.append(.init(" ")) }
            first = false
            guard !word.isEmpty else { continue }
            tokens += classify(word)
        }
        return tokens
    }

    /// One word: its punctuation peeled off, and what is left named.
    private static func classify(_ word: Substring) -> [HolyWarPlanToken] {
        if let ids = mannaIDs(in: word) { return ids }
        var core = word
        var lead = ""
        while let first = core.first, leadingPunctuation.contains(first), core.count > 1 {
            lead.append(first)
            core = core.dropFirst()
        }
        var trail = ""
        while let last = core.last, trailingPunctuation.contains(last), core.count > 1 {
            // A call's own parentheses, and a path's, stay with it.
            if last == ")", core.filter({ $0 == "(" }).count >= core.filter({ $0 == ")" }).count { break }
            trail.insert(last, at: trail.startIndex)
            core = core.dropLast()
        }
        let text = String(core)
        let role: HolyWarPlanToken.Role? = isFlag(text) ? .flag : (isPath(text) ? .path : (isCode(text) ? .code : nil))
        guard let role else { return [.init(String(word))] }
        var tokens: [HolyWarPlanToken] = []
        if !lead.isEmpty { tokens.append(.init(lead)) }
        tokens.append(.init(text, role))
        if !trail.isEmpty { tokens.append(.init(trail)) }
        return tokens
    }

    static func isManna(id text: String) -> Bool {
        HolyMannaLink.isIdentifier(text)
    }

    /// A word that holds Manna ids, split around them: "(mn-f044d0/mn-ac0b36)".
    private static func mannaIDs(in word: Substring) -> [HolyWarPlanToken]? {
        guard word.contains("mn-") else { return nil }
        var tokens: [HolyWarPlanToken] = []
        var plain = ""
        var index = word.startIndex
        var found = false
        while index < word.endIndex {
            if word[index...].hasPrefix("mn-") {
                let start = word.index(index, offsetBy: 3)
                var end = start
                while end < word.endIndex, word[end].isHexDigit, word[end].isLowercase || word[end].isNumber { end = word.index(after: end) }
                let boundedBefore = index == word.startIndex || !(word[word.index(before: index)].isLetter || word[word.index(before: index)].isNumber)
                let boundedAfter = end == word.endIndex || !(word[end].isLetter || word[end].isNumber)
                let candidate = String(word[index ..< end])
                if boundedBefore, boundedAfter, isManna(id: candidate) {
                    if !plain.isEmpty {
                        tokens.append(.init(plain))
                        plain = ""
                    }
                    tokens.append(.init(candidate, .id))
                    found = true
                    index = end
                    continue
                }
            }
            plain.append(word[index])
            index = word.index(after: index)
        }
        guard found else { return nil }
        if !plain.isEmpty { tokens.append(.init(plain)) }
        return tokens
    }

    /// `--json`, `-only-testing`.
    static func isFlag(_ text: String) -> Bool {
        guard text.hasPrefix("-") else { return false }
        let name = text.drop(while: { $0 == "-" })
        let dashes = text.count - name.count
        guard dashes <= 2, let first = name.first, first.isLetter, first.isASCII else { return false }
        let head = name.prefix(while: { $0 != "=" })
        guard head.count > 1 || dashes == 2 else { return false }
        return head.allSatisfy { ($0.isLetter && $0.isASCII) || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private static let fileExtensions: Set<String> = [
        "swift", "md", "json", "jsonl", "yaml", "yml", "py", "sh", "zsh", "xib", "ts", "tsx", "js", "rs", "zig",
        "sqlite3", "png", "toml", "plist", "log", "txt", "sql", "html", "css", "tsv", "csv", "command", "pbxproj",
    ]

    /// `macos/Sources/Board/Thing.swift:222`, `.dev/x.png`, `packages/domain/`,
    /// `staffing.yaml`. A slash alone is not a path: "read/write" is prose.
    static func isPath(_ text: String) -> Bool {
        guard text.count > 2, !text.contains("://") else { return false }
        let allowed: (Character) -> Bool = { character in
            (character.isLetter && character.isASCII) || character.isNumber || "/._-~+@*:()".contains(character)
        }
        guard text.allSatisfy(allowed) else { return false }
        // A trailing ":222" is a line number.
        let file = text.split(separator: ":", omittingEmptySubsequences: false).first.map(String.init) ?? text
        let hasExtension: Bool = {
            guard let dot = file.lastIndex(of: "."), dot != file.startIndex else { return false }
            return fileExtensions.contains(file[file.index(after: dot)...].lowercased())
        }()
        let slashes = text.filter { $0 == "/" }.count
        if slashes == 0 { return hasExtension }
        guard text.contains(where: \.isLetter) else { return false }
        return hasExtension || slashes > 1 || text.hasSuffix("/")
            || text.hasPrefix("/") || text.hasPrefix(".") || text.hasPrefix("~")
    }

    /// Product names written with an inner capital are words, not code.
    private static let camelWords: Set<String> = [
        "iOS", "macOS", "iPadOS", "tvOS", "watchOS", "visionOS", "iPhone", "iPad", "iCloud", "iMac", "iTerm", "eBay",
    ]

    /// `snake_case`, `lowerCamelCase`, `Type.member`, `call()`, `key=value`,
    /// and a type name three words long. Two-word capitalized names
    /// ("MacBook", "GitHub") are left as prose.
    static func isCode(_ text: String) -> Bool {
        guard let first = text.first, first.isASCII, first.isLetter || first == "_",
              !camelWords.contains(where: text.hasPrefix) else {
            return false
        }
        var name = Substring(text)
        if name.hasSuffix("()") { name = name.dropLast(2) }
        if let equals = name.firstIndex(of: "="), equals != name.startIndex {
            let key = name[..<equals]
            return isIdentifierPath(key) && key.count > 1 && name.index(after: equals) < name.endIndex
        }
        guard isIdentifierPath(name) else { return false }
        if name.count < text.count { return true }
        if name.contains("_") { return name.contains(where: \.isLetter) && name.count > 2 }
        let humps = zip(name, name.dropFirst()).filter { $0.isLowercase && $1.isUppercase }.count
        if name.contains(".") { return humps > 0 }
        return first.isLowercase ? humps > 0 : humps > 1
    }

    /// Letters, digits and underscores, in dot-separated parts that each
    /// start with a letter or an underscore.
    private static func isIdentifierPath(_ name: Substring) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.allSatisfy { part in
            guard let first = part.first, first.isASCII, first.isLetter || first == "_" else { return false }
            return part.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "_" }
        }
    }

    // MARK: Table

    /// The table, top to bottom: a folded wave is one line, an open wave is
    /// its rows, and a table with nothing to show says why.
    /// Clear subtitle for a horizontal Wave header bar, separating AI builder
    /// counts from human field checks so `[Launch Wave N · M builders]` matches.
    static func waveHeaderSubtitle(for wave: HolyWarPlanWave) -> String {
        if wave.number == nil { return wave.cadence }
        if wave.isFinished { return wave.cadence }
        if wave.isFinalGate { return "Final Gate" }
        let openRows = wave.rows.filter { !$0.isDone }
        let activeCount = openRows.filter { $0.effectiveWorkflowState == "active" }.count
        let readyBuilders = openRows.filter { $0.section == .builders }.count
        let readyGates = openRows.filter { $0.section == .checks }.count
        let liveCount = openRows.filter { $0.section == .liveRuns }.count
        let waitingCount = openRows.filter { $0.section == .waiting || $0.section == .unavailable }.count

        if let ahead = wave.waitsOnWave {
            let countLabel = openRows.count == 1 ? "1 item" : "\(openRows.count) items"
            return "After Wave \(ahead) · \(countLabel)"
        }
        var parts: [String] = []
        if readyBuilders > 0 {
            parts.append(readyGates > 0
                ? "\(readyBuilders) \(readyBuilders == 1 ? "builder" : "builders") ready"
                : "\(readyBuilders) ready now")
        }
        if activeCount > 0 { parts.append("\(activeCount) in progress") }
        if liveCount > 0 { parts.append("\(liveCount) live \(liveCount == 1 ? "run" : "runs")") }
        if readyGates > 0 { parts.append("\(readyGates) \(readyGates == 1 ? "human check" : "human checks")") }
        if waitingCount > 0 { parts.append("\(waitingCount) blocked") }
        return parts.isEmpty ? wave.cadence : parts.joined(separator: " · ")
    }

    /// Plain-English AI / ticket summary plus downstream unlocks.
    static func summaryAndUnlocksTokens(_ row: HolyWarPlanRow) -> [HolyWarPlanToken] {
        var tokens = scopeTokens(row)
        guard !row.isDone, !row.unlockRefs.isEmpty else { return tokens }
        if tokens == [.init("—", .faint)] { tokens = [] }
        if !tokens.isEmpty { tokens.append(.init("\n")) }
        tokens.append(.init("→ Unlocks ", .good))
        let shown = Array(row.unlockRefs.prefix(4))
        for (index, unlock) in shown.enumerated() {
            if index > 0 { tokens.append(.init(", ", .faint)) }
            tokens += referenceTokens(unlock)
        }
        let extra = row.unlockRefs.count - shown.count
        if extra > 0 {
            tokens.append(.init(" +\(extra)", .faint))
        }
        return tokens
    }

    static func entries(
        for plan: HolyWarPlan,
        foldsFinished: Bool,
        search: String,
        scoped: Bool,
        expandedCheckWaveIDs: Set<String> = [],
        expandedMaintenanceWaveIDs: Set<String> = [],
        expandedVerifyWaveIDs: Set<String> = []
    ) -> [HolyWarPlanTableEntry] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plan.isEmpty else {
            return [.init(id: "empty", kind: .message(scoped ? "No items in this filter." : "No items on this board."))]
        }
        var entries: [HolyWarPlanTableEntry] = []
        var stripe = 0
        let frontier = plan.frontier
        for wave in plan.waves {
            let facts = HolyWarPlanWaveFacts(wave)
            if isCollapsed(wave, foldsFinished: foldsFinished, searching: !needle.isEmpty) {
                entries.append(.init(
                    id: "folded-\(wave.id)",
                    kind: .folded,
                    wave: facts,
                    progress: wave.progress,
                    doneCount: wave.done,
                    totalCount: wave.total
                ))
                continue
            }
            guard !wave.rows.isEmpty else { continue }
            entries.append(.init(
                id: "header-\(wave.id)",
                kind: .waveHeader,
                wave: facts,
                progress: wave.progress,
                doneCount: wave.done,
                totalCount: wave.total,
                isFrontier: wave.number != nil && wave.number == frontier
            ))

            let isMaint: (HolyWarPlanRow) -> Bool = { $0.section == .maintenance }
            let maintRows = wave.rows.filter(isMaint)
            let canFoldMaint = needle.isEmpty && !maintRows.isEmpty
            let maintExpanded = expandedMaintenanceWaveIDs.contains(wave.id)
            let ownerChecks = wave.rows.filter { $0.section == .checks }
            let canFoldChecks = needle.isEmpty && !ownerChecks.isEmpty
            let checksExpanded = expandedCheckWaveIDs.contains(wave.id)
            let verifyRows = wave.rows.filter { $0.section == .verifyAndSpecs }
            let canFoldVerify = needle.isEmpty && !verifyRows.isEmpty
            let verifyExpanded = expandedVerifyWaveIDs.contains(wave.id)

            let primaryRows = wave.rows.filter { row in
                if canFoldMaint, !maintExpanded, isMaint(row) { return false }
                if canFoldChecks, !checksExpanded, row.section == .checks { return false }
                if canFoldVerify, !verifyExpanded, row.section == .verifyAndSpecs { return false }
                return true
            }

            let distinctAreas = Set(primaryRows.compactMap { row -> String? in
                guard row.section == .builders || row.section == .active else { return nil }
                return row.circuitLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty })
            // Live runs always stand under their own header, so every area
            // after them needs one too: nothing reads as a live run that is not.
            let hasLiveRuns = primaryRows.contains { $0.section == .liveRuns }
            let showAreaHeaders = distinctAreas.count >= 2 || hasLiveRuns
            var currentArea: String?

            for (index, row) in primaryRows.enumerated() {
                if showAreaHeaders {
                    let rowArea: String? = switch row.section {
                    case .active: "Active Right Now"
                    case .builders: row.circuitLabel
                    case .liveRuns: liveRunsAreaLabel
                    case .maintenance: "Test & Maintenance"
                    case .verifyAndSpecs: "Verification & Specification"
                    case .checks: "Human Checks"
                    case .waiting: "Waiting"
                    case .unavailable, .done: nil
                    }
                    if let rowArea, !rowArea.isEmpty, rowArea != currentArea {
                        currentArea = rowArea
                        entries.append(.init(
                            id: "area-\(wave.id)-\(rowArea)-\(index)",
                            kind: .areaHeader(label: rowArea),
                            wave: facts
                        ))
                    }
                }
                entries.append(.init(
                    id: row.id,
                    kind: .row(row),
                    wave: facts,
                    progress: wave.progress,
                    doneCount: wave.done,
                    totalCount: wave.total,
                    isFrontier: wave.number != nil && wave.number == frontier,
                    stripe: stripe,
                    leadsWave: index == 0,
                    closesWave: !canFoldMaint && !canFoldChecks && !canFoldVerify && index == primaryRows.count - 1
                ))
                stripe += 1
            }
            if canFoldMaint {
                entries.append(.init(
                    id: "maint-\(wave.id)",
                    kind: .foldedMaintenance(waveID: wave.id, count: maintRows.count, expanded: maintExpanded),
                    wave: facts,
                    closesWave: !canFoldChecks
                ))
            }
            if canFoldVerify {
                entries.append(.init(
                    id: "verify-\(wave.id)",
                    kind: .foldedVerifyAndSpecs(waveID: wave.id, count: verifyRows.count, expanded: verifyExpanded),
                    wave: facts, closesWave: !canFoldChecks
                ))
            }
            if canFoldChecks {
                entries.append(.init(
                    id: "checks-\(wave.id)",
                    kind: .foldedChecks(waveID: wave.id, count: ownerChecks.count, expanded: checksExpanded),
                    wave: facts,
                    closesWave: true
                ))
            }
        }
        if stripe == 0, !needle.isEmpty {
            entries.insert(.init(id: "no-match", kind: .message("No row matches “\(needle)”.")), at: 0)
        }
        return entries
    }

    // MARK: Keys

    /// Bare `c` while the popup is up and nothing is typing.
    static func togglesFold(
        key: String,
        flags: NSEvent.ModifierFlags,
        editing: Bool,
        warPlanPresented: Bool,
        sheetAttached: Bool
    ) -> Bool {
        key.lowercased() == "c" && flags.isEmpty && !editing && warPlanPresented && !sheetAttached
    }
}

// MARK: - Ink

extension HolyWarPlanToken {
    /// Manna ids and hyphenated repo prefixes never break mid-hyphen; a
    /// `<repo>:` prefix offers a zero-width break right after its colon so
    /// narrow cells break between `holy-ghostty:` and `mn-xxxxxx`.
    var displayText: String {
        switch role {
        case .id:
            return text.replacingOccurrences(of: "-", with: "-\u{2060}")
        case .repoIndigo, .repoEmerald, .repoCyan:
            let joined = text.replacingOccurrences(of: "-", with: "-\u{2060}")
            return joined.hasSuffix(":") ? joined + "\u{200B}" : joined
        default:
            return text
        }
    }
}

extension AttributedString {
    /// A cell's tokens as one styled paragraph.
    init(warPlan tokens: [HolyWarPlanToken], size: CGFloat = HolyWarPlanMetrics.bodySize) {
        self.init()
        for token in tokens {
            var run = AttributedString(token.displayText)
            var font = Font.system(size: size, weight: token.bold ? .bold : .regular, design: .monospaced)
            if token.italic { font = font.italic() }
            run.swiftUI.font = font
            run.swiftUI.foregroundColor = HolyWarPlanPalette.color(for: token.role)
            if token.struck {
                run.swiftUI.strikethroughStyle = Text.LineStyle(pattern: .solid, color: HolyWarPlanPalette.faint)
            }
            append(run)
        }
    }
}

/// One row's cells, styled once and kept until the row changes.
struct HolyWarPlanRowCells: Equatable {
    let item: AttributedString
    let blocked: AttributedString
    let scope: AttributedString
    let lab: HolyWarPlanLab
    let badge: HolyWarPlanBadge
    var secondaryBadge: HolyWarPlanBadge?
    var blockTitle: String?

    init(
        row: HolyWarPlanRow,
        wave: HolyWarPlanWaveFacts,
        pickerDefault: HolyMannaWorkerProfile,
        trackOf: (String) -> String? = { _ in nil }
    ) {
        typealias Plan = HolyWarPlanPresentation
        _ = trackOf
        item = .init(warPlan: Plan.cleanItemTokens(row))
        blocked = .init(warPlan: Plan.waitsAndPacingTokens(row, wave: wave))
        scope = .init(warPlan: Plan.summaryAndUnlocksTokens(row))
        lab = Plan.lab(for: row, pickerDefault: pickerDefault)
        badge = Plan.badge(for: row)
        secondaryBadge = Plan.secondaryBadge(for: row)
        blockTitle = Plan.blockControlTitle(for: row)
    }
}

/// Keeps each row's styled cells between renders: a refresh that changed
/// nothing, a keystroke in the search field and a pointer crossing the
/// table all redraw without tokenizing a description again.
@MainActor
final class HolyWarPlanCellCache {
    private struct Entry {
        let row: HolyWarPlanRow
        let wave: HolyWarPlanWaveFacts
        let pickerDefault: HolyMannaWorkerProfile
        let cells: HolyWarPlanRowCells
    }

    private var entries: [String: Entry] = [:]
    private(set) var builds = 0

    func cells(
        for row: HolyWarPlanRow,
        wave: HolyWarPlanWaveFacts,
        pickerDefault: HolyMannaWorkerProfile,
        trackOf: (String) -> String?
    ) -> HolyWarPlanRowCells {
        let key = row.cacheIdentity
        if let entry = entries[key], entry.row == row, entry.wave == wave, entry.pickerDefault == pickerDefault {
            return entry.cells
        }
        let cells = HolyWarPlanRowCells(row: row, wave: wave, pickerDefault: pickerDefault, trackOf: trackOf)
        entries[key] = .init(row: row, wave: wave, pickerDefault: pickerDefault, cells: cells)
        builds += 1
        return cells
    }

    /// Another board's rows are not this board's.
    func reset() {
        entries.removeAll()
    }
}
