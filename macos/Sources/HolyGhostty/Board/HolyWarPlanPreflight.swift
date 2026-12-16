import Foundation

/// Where a pre-flight row's lab, model and level came from.
enum HolyWarPlanStaffingSource: Equatable, Sendable {
    /// The ticket's dispatch block, as the core resolved it.
    case ticket
    /// The ticket carries no dispatch block: the worker pickers' saved choice.
    case pickers

    var label: String {
        switch self {
        case .ticket: "ticket"
        case .pickers: "pickers"
        }
    }

    var help: String {
        switch self {
        case .ticket: "Staffed by this ticket's Manna dispatch block."
        case .pickers: "This ticket has no dispatch block. It starts with the worker pickers' saved choice."
        }
    }
}

/// One builder row on the pre-flight: the ticket, its owning repository
/// context, the worker it will start with, and what readiness last said.
struct HolyWarPlanPreflightRow: Identifiable, Equatable {
    enum Readiness: Equatable {
        case unchecked
        case checking
        case ready
        /// The readiness check refused the row. Nothing was launched.
        case refused(String)
        case launched
        /// The check passed and the worker still could not be opened.
        case failed(String)

        var isProblem: Bool {
            switch self {
            case .refused, .failed: true
            default: false
            }
        }
    }

    let id: String
    let item: HolyMannaBoardItem
    let context: HolyMannaBoardContext
    let boardName: String
    let boardTone: HolyWarPlanBoardTone
    let source: HolyWarPlanStaffingSource
    /// `flagship` or `fast`, for looking up another lab's model.
    let tier: String?
    let isolation: String?
    /// The worker the plan named, before any change made on the sheet.
    let planned: HolyMannaWorkerProfile
    /// The planned level before the planned lab's ceiling: a ticket that
    /// asks Antigravity for max gets max back if the row moves to Codex.
    let plannedLevel: HolyMannaWorkerLevel
    var included = true
    var runtime: HolySessionRuntime
    var model: String
    var level: HolyMannaWorkerLevel
    var levelEdited = false
    var readiness: Readiness = .unchecked

    var boardRoot: String? { context.boardRoot }
    var remoteHost: String? { context.remoteHost }

    var profile: HolyMannaWorkerProfile { .init(runtime: runtime, model: model, level: level) }

    /// True once anything on the row differs from what the plan named.
    var isOverridden: Bool { profile != planned }

    init(
        row: HolyWarPlanRow,
        saved: HolyMannaWorkerProfile,
        fallbackContext: HolyMannaBoardContext? = nil
    ) {
        id = row.id
        item = row.item
        context = fallbackContext.map { row.effectiveContext(fallback: $0) } ?? row.context
        boardName = row.boardName
        boardTone = row.boardTone
        isolation = row.isolation
        if let staffing = row.staffing {
            source = .ticket
            tier = staffing.tier
            planned = staffing.profile
            plannedLevel = staffing.plannedLevel
        } else {
            source = .pickers
            tier = nil
            planned = saved
            plannedLevel = saved.level
        }
        runtime = planned.runtime
        model = planned.model
        level = planned.level
    }

    /// Move the row to another lab. The model follows the lab, because one
    /// lab's model name means nothing to another: back on the planned lab it
    /// is the planned model, on any other it is what the staffing policy
    /// names for the ticket's tier, or the pickers' saved model for a ticket
    /// that carries no staffing. A level chosen by hand on the sheet is
    /// kept; every level is held to the new lab's ceiling.
    mutating func setRuntime(
        _ next: HolySessionRuntime,
        policy: HolyMannaStaffingPolicy?,
        saved: HolyMannaWorkerProfile
    ) {
        guard next != runtime else { return }
        runtime = next
        if next == planned.runtime {
            model = planned.model
        } else if source == .ticket {
            model = policy?.model(runtime: next.rawValue, tier: tier) ?? ""
        } else {
            model = saved.model
        }
        let base: HolyMannaWorkerLevel
        if levelEdited {
            base = level
        } else if source == .ticket || next == planned.runtime {
            base = plannedLevel
        } else {
            base = saved.level
        }
        level = base.clamped(for: next)
    }
}

/// A terminal Command-click on an item id: the same sheet,
/// opened before the item's board is known. It finds the board on the
/// host the click came from, reads it, and then either holds the item's
/// row, ready to launch, or says why it cannot be launched.
struct HolyWarPlanItemLookup: Equatable {
    enum Stage: Equatable {
        /// `manna locate` is running on the origin's host.
        case finding
        /// More than one board holds the id: the sheet asks which.
        case choosing([HolyMannaLocatedBoard])
        /// The owning board's state is being read.
        case reading
        /// The board was read: the sheet holds the row or the refusal.
        case found
        /// Nothing could be shown for the id. The reason is the stage's.
        case failed(String)
    }

    let itemID: String
    /// Where the click came from: its host is the host searched.
    let origin: HolyMannaBoardContext
    var stage: Stage = .finding
    /// The board that holds the item, once it is known.
    var board: HolyMannaLocatedBoard?
    /// The item as its board's canonical state gives it.
    var item: HolyMannaBoardItem?
    /// Why no worker can be started for the item from this sheet; nil when
    /// its row is on the sheet.
    var refusal: String?
    /// Boards the search could not read, said once beside the answer.
    var warning: String?

    var hostLabel: String { origin.remoteHost ?? "this Mac" }

    /// The board the item lives on, on the origin's host.
    var boardContext: HolyMannaBoardContext? {
        board.map { origin.selecting(boardRoot: $0.root) }
    }

    /// The sheet's line about the search, while it has one to say.
    var progress: String? {
        switch stage {
        case .finding: "Finding \(itemID) on \(hostLabel)…"
        case .choosing: "\(itemID) exists on several boards. Choose its board:"
        case .reading: "Reading \(board?.name ?? "its board") · \(itemID)…"
        case .found: nil
        case let .failed(reason): reason
        }
    }

    /// "in_progress · active · holy-ghostty · claimed by codex-1".
    var statusLine: String? {
        guard let item else { return nil }
        var parts = [item.status]
        if !item.effective.isEmpty, item.effective != item.status { parts.append(item.effective) }
        if let board { parts.append(board.name) }
        if let claimant = item.claimant?.label ?? item.claimedBy { parts.append("claimed by \(claimant)") }
        return parts.joined(separator: " · ")
    }

    var isWorking: Bool {
        switch stage {
        case .finding, .reading: true
        default: false
        }
    }

    var choices: [HolyMannaLocatedBoard] {
        if case let .choosing(boards) = stage { return boards }
        return []
    }

    var failure: String? {
        if case let .failed(reason) = stage { return reason }
        return nil
    }
}

/// The pre-flight: one screen of the rows about to be launched, each with
/// the worker and repository it will start with. Return checks every
/// included row and launches only a set that passed whole.
struct HolyWarPlanPreflight: Identifiable, Equatable {
    enum Phase: Equatable {
        case editing
        case checking
    }

    /// What the sheet was opened for.
    enum Scope: Equatable {
        case wave(Int)
        /// One row, by its own button.
        case item(String)
    }

    let id = UUID()
    let scope: Scope
    /// The board the sheet is about. A lookup moves it to the item's own
    /// board once that is found.
    var context: HolyMannaBoardContext
    var rows: [HolyWarPlanPreflightRow]
    /// Claimable rows the launch leaves alone: "1 lead review", "2 your check".
    let skipped: [String]
    /// Unfinished rows in the waves ahead of the one being launched.
    var openBefore: Int
    var phase: Phase = .editing
    var notice: String?
    /// Set when a terminal link opened the sheet: the search for the item.
    var lookup: HolyWarPlanItemLookup?
    /// The boards whose plan the launch must be checked against, besides
    /// each row's own. Nil follows War Plan's linked boards at Return; a
    /// sheet opened outside War Plan names its own (none), so the popup's
    /// federation never decides a launch it did not show.
    let linkedRoots: [String]?

    init(
        scope: Scope,
        context: HolyMannaBoardContext,
        rows: [HolyWarPlanPreflightRow],
        skipped: [String] = [],
        openBefore: Int = 0,
        lookup: HolyWarPlanItemLookup? = nil,
        linkedRoots: [String]? = nil
    ) {
        self.scope = scope
        self.context = context
        self.rows = rows
        self.skipped = skipped
        self.openBefore = openBefore
        self.lookup = lookup
        self.linkedRoots = linkedRoots
    }

    /// Where the sheet's "Open in Board" goes: the one item it is about, on
    /// that item's own board. Nil for a wave, and for a lookup that has not
    /// found the item's board.
    var boardTarget: (itemID: String, context: HolyMannaBoardContext)? {
        if let lookup {
            return lookup.boardContext.map { (lookup.itemID, $0) }
        }
        guard case .item = scope, let row = rows.first, row.context.boardRoot != nil else { return nil }
        return (row.item.id, row.context)
    }

    /// The wave being launched; nil for a single row.
    var wave: Int? {
        if case let .wave(number) = scope { return number }
        return nil
    }

    var distinctBoardNames: [String] {
        var seen: Set<String> = []
        var names: [String] = []
        for row in rows {
            let key = row.context.boardRoot ?? row.boardName
            if seen.insert(key).inserted {
                names.append(row.boardName)
            }
        }
        return names
    }

    var distinctBoardRoots: [String] {
        var seen: Set<String> = []
        var roots: [String] = []
        for row in rows {
            guard let root = row.context.boardRoot, seen.insert(root).inserted else { continue }
            let host = row.context.remoteHost.map { "\($0):" } ?? ""
            roots.append(host + root)
        }
        return roots
    }

    var isMultiBoard: Bool {
        distinctBoardNames.count > 1
    }

    func showsRepoBadges(focusedRoot: String?) -> Bool {
        isMultiBoard || rows.contains { row in
            guard let root = row.context.boardRoot else { return false }
            return root != focusedRoot
        }
    }

    var destinationLabel: String {
        if let lookup, rows.isEmpty {
            guard let board = lookup.boardContext else { return "on " + lookup.hostLabel }
            return "in " + (board.remoteHost.map { "\($0):" } ?? "") + (board.boardRoot ?? "")
        }
        if isMultiBoard {
            let host = context.remoteHost.map { "\($0): " } ?? ""
            return "across " + host + distinctBoardNames.joined(separator: " + ")
        }
        let targetContext = rows.first?.context ?? context
        let host = targetContext.remoteHost.map { "\($0):" } ?? ""
        return "in " + host + (targetContext.boardRoot ?? "")
    }

    var destinationHelp: String {
        distinctBoardRoots.joined(separator: "\n")
    }

    /// Rows a confirmation would check and launch now.
    var pendingCount: Int {
        rows.filter { $0.included && $0.readiness != .launched }.count
    }

    var canConfirm: Bool { phase == .editing && pendingCount > 0 }

    var title: String {
        switch scope {
        case let .wave(number): "Launch Wave \(number)"
        case let .item(id): "Claim & build \(id)"
        }
    }

    /// "Check & launch 3 workers".
    var confirmTitle: String {
        if rows.isEmpty, case .item = scope { return "Claim & build" }
        switch phase {
        case .checking: return "Checking…"
        case .editing: return "Check & launch \(pendingCount) \(pendingCount == 1 ? "worker" : "workers")"
        }
    }

    /// The line under the title: what is in the sheet and what is not.
    var subtitle: String {
        if case .item = scope {
            return rows.first?.item.titlePlain ?? lookup?.item?.titlePlain ?? lookup?.board?.title ?? ""
        }
        var parts = ["\(rows.count) unlocked builder \(rows.count == 1 ? "row" : "rows")"]
        if !skipped.isEmpty {
            parts.append("left alone: " + skipped.joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }

    /// Said once, above the rows, when earlier waves still hold open work.
    var earlierWavesCaution: String? {
        guard openBefore > 0 else { return nil }
        return "\(openBefore) \(openBefore == 1 ? "row is" : "rows are") still open in earlier waves."
    }

    /// What the store says once every included row has a worker.
    func launchedToast(count: Int) -> String {
        switch scope {
        case let .wave(number):
            "Wave \(number): \(count) \(count == 1 ? "worker" : "workers") opened · waiting for claims."
        case let .item(id):
            "Worker opened for \(id) · waiting for claim."
        }
    }
}
