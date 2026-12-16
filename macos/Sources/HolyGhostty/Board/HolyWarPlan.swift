import Foundation

// War Plan layers one or more Manna boards into launch waves. Canonical manna state payloads
// supply the dispatch plan, sections, and launch sets; graph edges provide navigation and
// track filtering.

/// Who performs a plan row (agent-manna `DispatchActor`). Launch Wave opens
/// workers for builders and leaves the other rows where they are.
enum HolyWarPlanActor: Equatable, Sendable {
    case builder
    /// A lead's review. No worker is opened for it.
    case reviewer
    /// The owner's own check: a decision, a field check, a sign-off.
    case owner
    /// A value this build does not know. It is shown as written and never
    /// launched: a row is not treated as a builder by elimination.
    case unrecognized(String)

    /// The core resolves an unset actor to `builder` (staffing.rs `resolve`),
    /// except when v2 intent classification marks an un-annotated human row as `operator`.
    init(dispatch actor: String?, intent: String? = nil) {
        switch actor?.lowercased() {
        case nil where intent?.lowercased() == "operator": self = .owner
        case nil, "builder": self = .builder
        case "reviewer": self = .reviewer
        case "operator": self = .owner
        case let .some(other): self = .unrecognized(other)
        }
    }

    var launchesWorker: Bool { self == .builder }

    /// The words a ready row of this kind shows where a builder shows "ready".
    var gateLabel: String? {
        switch self {
        case .builder: nil
        case .reviewer: "lead review"
        case .owner: "your check"
        case let .unrecognized(value): value
        }
    }
}

/// Distinct visual accent assigned to a repository when rows from more than
/// one board share the dispatch table.
enum HolyWarPlanBoardTone: Equatable, Hashable, Sendable {
    /// Indigo/sky family (e.g. `[holy-ghostty]`).
    case indigo
    /// Emerald family (e.g. `[agent-do]`).
    case emerald
    /// Cyan family for additional linked repositories.
    case cyan

    static func assign(for boardNames: [String]) -> [HolyWarPlanBoardTone] {
        var used: Set<HolyWarPlanBoardTone> = []
        let palette: [HolyWarPlanBoardTone] = [.indigo, .emerald, .cyan]
        return boardNames.enumerated().map { index, rawName in
            let lowered = rawName.lowercased()
            let preferred: HolyWarPlanBoardTone? = if lowered == "agent-do" {
                .emerald
            } else if lowered == "holy-ghostty" {
                .indigo
            } else {
                nil
            }
            if let preferred, !used.contains(preferred) {
                used.insert(preferred)
                return preferred
            }
            if let available = palette.first(where: { !used.contains($0) }) {
                used.insert(available)
                return available
            }
            return palette[index % palette.count]
        }
    }
}

/// One ticket reference in `Parallel w/`, `Blocked By`, or `Unlocks`.
/// Same-board references print `mn-xxxxxx`; cross-board references print
/// `<board>:mn-xxxxxx`.
struct HolyWarPlanItemRef: Equatable, Hashable, Sendable {
    let boardName: String?
    let boardTone: HolyWarPlanBoardTone?
    let issueID: String
    var isMissing = false

    var displayID: String {
        boardName.map { "\($0):\(issueID)" } ?? issueID
    }
}

/// One board participating in a War Plan build.
struct HolyWarPlanBoardSource: Equatable, Sendable {
    let context: HolyMannaBoardContext
    let state: HolyMannaStatePayload

    var boardName: String {
        let trimmed = state.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let root = context.boardRoot, !root.isEmpty {
            return URL(fileURLWithPath: root).lastPathComponent
        }
        return URL(fileURLWithPath: state.root).lastPathComponent
    }
}

/// The worker profile a ticket's dispatch block resolves to: the three
/// values the pickers hold, plus what the plan prints beside them.
struct HolyWarPlanStaffing: Equatable, Sendable {
    let runtime: HolySessionRuntime
    /// `flagship` or `fast`; nil when the ticket names an explicit model.
    let tier: String?
    /// Empty when staffing.yaml names no model for the tier: the launch then
    /// uses the runtime's own default, exactly as an empty override does.
    let model: String
    let modelSource: String?
    /// The level as the ticket states it.
    let plannedLevel: HolyMannaWorkerLevel
    let isolation: String?

    /// Nil unless the block resolves one of the runtimes Holy can launch.
    /// A level the core did not send, or one this build does not know,
    /// takes the runtime's default.
    init?(dispatch: HolyMannaDispatch?) {
        guard let dispatch,
              let runtime = dispatch.runtime.flatMap(HolySessionRuntime.init(rawValue:)),
              HolyMannaWorkerProfile.runtimes.contains(runtime) else { return nil }
        self.runtime = runtime
        tier = dispatch.tier
        model = dispatch.model ?? ""
        modelSource = dispatch.modelSource
        plannedLevel = dispatch.level.flatMap(HolyMannaWorkerLevel.init(rawValue:))
            ?? .defaultLevel(for: runtime)
        isolation = dispatch.isolation
    }

    /// The level the launch uses: Antigravity has no xhigh or max.
    var level: HolyMannaWorkerLevel { plannedLevel.clamped(for: runtime) }

    var profile: HolyMannaWorkerProfile { .init(runtime: runtime, model: model, level: level) }

    /// The tier, or the explicit model that stands in its place.
    private var tierOrModel: String? {
        modelSource == "explicit" && !model.isEmpty ? model : (tier ?? (model.isEmpty ? nil : model))
    }

    /// "claude · flagship · high": the lab, then the tier or the explicit
    /// model, then the level that will run.
    var label: String {
        [runtime.rawValue, tierOrModel, level.rawValue].compactMap { $0 }.joined(separator: " · ")
    }

    /// "flagship · high": the label without its lab, for a cell that
    /// already names it.
    var detail: String {
        [tierOrModel, level.rawValue].compactMap { $0 }.joined(separator: " · ")
    }

    /// Changes exactly when the pickers would have to move.
    var signature: String { "\(runtime.rawValue)|\(model)|\(level.rawValue)" }
}

struct HolyWarPlanRow: Identifiable, Equatable, Sendable {
    let id: String
    let item: HolyMannaBoardItem
    let context: HolyMannaBoardContext
    let boardName: String
    let boardTone: HolyWarPlanBoardTone
    let showsBoardBadge: Bool
    /// False only when built from a bare `HolyMannaStatePayload` without an
    /// explicit `HolyMannaBoardContext`, allowing `launchableRows(in:context:)`
    /// callers in single-board tests to supply the execution context.
    let hasExplicitContext: Bool
    /// Nil for a finished row with no wave on record and for a row caught
    /// in a dependency cycle.
    let wave: Int?
    let actor: HolyWarPlanActor
    /// Nil when the ticket has no dispatch block, or names no lab.
    let staffing: HolyWarPlanStaffing?
    /// The other unfinished rows sharing this row's wave, in plan order,
    /// whatever a search hides. Empty for a finished row and for a row
    /// with no wave.
    let peerIDs: [String]
    let peerRefs: [HolyWarPlanItemRef]
    let blockerRefs: [HolyWarPlanItemRef]
    let unlockRefs: [HolyWarPlanItemRef]
    /// Unfinished cross-board `depends_on` prerequisites.
    let crossBoardBlockers: [String]
    /// Earlier-wave rows on the same board whose overlapping `touch_paths`
    /// spaced this builder into a later wave without adding fake `blocked_by` edges.
    var pacedAfterRefs: [HolyWarPlanItemRef] = []
    var pacedSharedPath: String?
    var section: HolyWarPlanSection = .unavailable
    var dispatchReason: String?
    /// Board Steward's unpersisted blocker suggestions for this row, from its
    /// own board's `steward.missing_blockers`. Each one leaves this row out
    /// of every launch until [Block] writes it to `blocked_by`.
    var suspectedMissingBlockers: [HolyMannaStewardMissingBlocker] = []

    var isDone: Bool { HolyWarPlan.isDone(item) }
    var isBlockedByCrossBoard: Bool { !isDone && !crossBoardBlockers.isEmpty }
    var isLiveRun: Bool { section == .liveRuns || item.steward?.isLiveRun == true }
    var liveSurfaces: [String] { item.steward?.liveSurfaces ?? [] }
    /// Held back because Steward suspects a blocker the board does not record.
    var hasSuspectedBlocker: Bool {
        !isDone && (dispatchReason == HolyWarPlan.suspectedMissingBlockerReason || !suspectedMissingBlockers.isEmpty)
    }
    var isolation: String? { item.staffedDispatch?.isolation }
    var rationale: String? { item.staffedDispatch?.rationale }
    /// Human/author-written rationale on `item.dispatch`, excluding AI-inferred
    /// `dispatch_resolved.rationale` restatements.
    var authoredRationale: String? { item.dispatch?.rationale }
    var circuitID: String? { item.steward?.circuit }
    var circuitLabel: String? { item.steward?.circuitLabel }
    var touchPaths: [String] { item.steward?.touchPaths ?? [] }
    var boardRoot: String? { context.boardRoot }
    var remoteHost: String? { context.remoteHost }

    var effectiveWorkflowState: String {
        if isDone { return "done" }
        if section == .waiting || section == .unavailable { return "waiting" }
        if section == .builders || section == .liveRuns { return "ready" }
        if section == .active { return "active" }
        let state = HolyMannaBoardPresentation.workflowState(for: item)
        if isBlockedByCrossBoard, state == "ready" || state == "open" {
            return "waiting"
        }
        return state
    }

    var crossBoardRefusal: String? {
        guard isBlockedByCrossBoard else { return nil }
        return "This \(item.kind) is waiting on \(crossBoardBlockers.joined(separator: ", "))."
    }

    func effectiveContext(fallback: HolyMannaBoardContext) -> HolyMannaBoardContext {
        hasExplicitContext ? context : fallback
    }

    var cacheIdentity: String {
        "\(context.remoteHost ?? "local"):\(context.boardRoot ?? boardName):\(id)"
    }
}

struct HolyWarPlanWave: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// Finished rows with no wave on record. Listed above the plan.
        case earlier
        case numbered(Int)
        /// Rows a dependency cycle keeps out of every wave.
        case unplaced
    }

    let kind: Kind
    /// The rows a search left on screen.
    let rows: [HolyWarPlanRow]
    /// The wave's rows in scope, whatever the search hides.
    let total: Int
    let done: Int
    /// Unfinished rows in scope the board calls ready, and those in progress.
    var ready = 0
    var active = 0
    /// Unblocked live runs: launched one by one, never by the wave.
    var liveRuns = 0
    /// The nearest earlier numbered wave that still holds open work. Nil
    /// when nothing stands ahead: this wave's unblocked rows can start now.
    var waitsOnWave: Int?
    /// The plan's last wave, one open row wide, with nothing waiting on it.
    var isFinalGate = false

    var id: String {
        switch kind {
        case .earlier: "earlier"
        case let .numbered(wave): "wave-\(wave)"
        case .unplaced: "unplaced"
        }
    }

    var number: Int? {
        if case let .numbered(wave) = kind { return wave }
        return nil
    }

    var open: Int { total - done }
    var isFinished: Bool { total > 0 && done == total }

    /// "Wave 2", "Done earlier", "Unplaced".
    var title: String {
        switch kind {
        case .earlier: "Done earlier"
        case let .numbered(wave): "Wave \(wave)"
        case .unplaced: "Unplaced"
        }
    }

    /// "3/4 done"; a finished wave is all there is to say about it.
    var progress: String { "\(done)/\(total) done" }

    /// The words under the wave's title: when its rows can start.
    /// "Launch all 3 now", "4 parallel after Wave 1", "Final Gate".
    var cadence: String {
        switch kind {
        case .earlier: return "no wave on record"
        case .unplaced: return "canonical dispatch plan unavailable"
        case .numbered: break
        }
        if isFinished { return total == 1 ? "done" : "all \(total) done" }
        if isFinalGate { return "Final Gate" }
        if let waitsOnWave {
            return open == 1 ? "Single lane after Wave \(waitsOnWave)" : "\(open) parallel after Wave \(waitsOnWave)"
        }
        if ready == open {
            return open == 1 ? "Launch now" : "Launch all \(open) now"
        }
        var parts: [String] = []
        if ready > 0 { parts.append("\(ready) ready now") }
        if active > 0 { parts.append("\(active) in progress") }
        if liveRuns > 0 { parts.append("\(liveRuns) live \(liveRuns == 1 ? "run" : "runs")") }
        let held = open - ready - active - liveRuns
        if held > 0 { parts.append("\(held) blocked") }
        return parts.joined(separator: " · ")
    }
}

/// A parent track of the rows a plan lists: the scope its items belong to.
struct HolyWarPlanTrack: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    /// Unfinished rows of this track in the plan's scope.
    let open: Int
    var boardName: String?
    var boardTone: HolyWarPlanBoardTone?

    var legendID: String {
        boardName.map { "\($0):\(id)" } ?? id
    }
}

/// A cross-track thematic circuit curated by Board Steward.
struct HolyWarPlanCircuit: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let summary: String
    let open: Int
}

struct HolyWarPlan: Equatable, Sendable {
    let waves: [HolyWarPlanWave]
    /// Rows in scope, whatever the search hides.
    let total: Int
    let done: Int
    let active: Int
    let ready: Int
    let blocked: Int
    /// The parent tracks of the plan's unfinished rows, most open work
    /// first. A plan with nothing left open names every track it lists.
    var tracks: [HolyWarPlanTrack] = []
    /// Cross-track Steward circuits represented on the participating boards.
    var circuits: [HolyWarPlanCircuit] = []
    /// True whenever rows from more than one board appear in this plan.
    var isMultiBoard = false

    static let empty = HolyWarPlan(waves: [], total: 0, done: 0, active: 0, ready: 0, blocked: 0)

    var isEmpty: Bool { total == 0 }

    /// The first numbered wave that still has work in it.
    var frontier: Int? {
        waves.first { $0.number != nil && !$0.isFinished }?.number
    }

    /// "26 items · 7 done · 3 in progress · 2 ready · 14 blocked".
    var summary: String {
        var parts = ["\(total) \(total == 1 ? "item" : "items")", "\(done) done"]
        if active > 0 { parts.append("\(active) in progress") }
        if ready > 0 { parts.append("\(ready) ready") }
        if blocked > 0 { parts.append("\(blocked) blocked") }
        return parts.joined(separator: " · ")
    }

    func row(id: String?) -> HolyWarPlanRow? {
        guard let id else { return nil }
        for wave in waves {
            if let row = wave.rows.first(where: { $0.id == id || $0.item.id == id }) { return row }
        }
        return nil
    }

    func trackScopeKey(forPeer displayID: String) -> String? {
        for wave in waves {
            for row in wave.rows where row.id == displayID || "\(row.boardName):\(row.item.id)" == displayID || row.item.id == displayID {
                guard let track = row.item.track else { return nil }
                return "\(row.boardName):\(track)"
            }
        }
        return nil
    }

    // MARK: Build

    static func isDone(_ item: HolyMannaBoardItem) -> Bool {
        item.status == "done" || item.effective == "done"
    }

    /// The plan lists items. A track is the scope a plan is read in and a
    /// dream is not claimable, so neither is a row; both still stand in the
    /// dependency graph when an item waits on one.
    static func isPlanRow(_ item: HolyMannaBoardItem) -> Bool {
        item.kind == "item"
    }

    /// The wave an author pinned, read from the block as written.
    static func waveHint(_ item: HolyMannaBoardItem) -> Int? {
        item.dispatch?.waveHint ?? item.dispatchResolved?.waveHint
    }

    static func matches(_ item: HolyMannaBoardItem, boardName: String? = nil, grep: String) -> Bool {
        if HolyMannaBoardPresentation.matches(item, grep: grep) { return true }
        let needle = grep.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return true }
        let dispatch = item.staffedDispatch
        let steward = item.steward
        let fields = [
            boardName,
            dispatch?.rationale,
            dispatch?.runtime,
            dispatch?.actor,
            steward?.circuit,
            steward?.circuitLabel,
            steward?.displayTitle,
            steward?.summary,
            steward?.workKind,
        ] + (steward?.touchPaths ?? [])
        return fields
            .compactMap { $0?.lowercased() }
            .contains { $0.contains(needle) }
    }

    static func trackMatches(_ item: HolyMannaBoardItem, selectedTracks: Set<String>) -> Bool {
        let active = selectedTracks.filter { !$0.isEmpty }
        guard !active.isEmpty else { return true }
        return active.contains { HolyMannaBoardPresentation.trackMatches(item, track: $0) }
    }

    static func circuitMatches(_ item: HolyMannaBoardItem, selectedCircuits: Set<String>) -> Bool {
        let active = selectedCircuits.filter { !$0.isEmpty }
        guard !active.isEmpty else { return true }
        guard let circuit = item.steward?.circuit, !circuit.isEmpty else { return false }
        return active.contains(circuit)
    }

    /// Unfinished tracks participating in an active War Plan campaign:
    /// federated (`counterpart` / `depends_on`), dispatch-staffed, blocking a
    /// campaign track, or carrying a live in-progress claim.
    static func activeCampaignTrackIDs(in state: HolyMannaStatePayload) -> Set<String> {
        let board = state.all.isEmpty ? state.allVisibleItems : state.all
        let relations = state.federationRelations.filter {
            $0.kind == "counterpart" || $0.kind == "depends_on"
        }
        let relationSources = Set(relations.map(\.from))
        let generatedDate = HolyMannaBoardPresentation.parseDate(state.generatedAt)

        func hasFreshInProgressClaim(_ item: HolyMannaBoardItem) -> Bool {
            guard item.status == "in_progress" else { return false }
            guard let liveness = item.claimant?.liveness else {
                return true
            }
            if ["gone", "dead"].contains(liveness) { return false }
            if liveness != "unseen" { return true }
            guard let claimedDate = HolyMannaBoardPresentation.parseDate(item.claimedAt),
                  let reference = generatedDate else {
                return false
            }
            return reference.timeIntervalSince(claimedDate) <= 48 * 3_600
        }

        var candidateTrackIDs: [String] = []
        var itemsByTrack: [String: [HolyMannaBoardItem]] = [:]
        for item in board where isPlanRow(item) {
            if let track = item.track, !track.isEmpty {
                itemsByTrack[track, default: []].append(item)
            }
        }
        for track in state.tracks {
            guard let trackID = track.trackID, !trackID.isEmpty, track.status != "done" else { continue }
            let trackItem = state.item(id: trackID)
            if trackItem.map(isDone) == true { continue }
            let children = itemsByTrack[trackID] ?? []
            let openChildren = children.filter { !isDone($0) }
            let trackFederated = relationSources.contains(trackID)
            guard !openChildren.isEmpty || trackFederated || trackItem?.status == "in_progress" else { continue }
            candidateTrackIDs.append(trackID)
        }

        var matched: Set<String> = []
        for trackID in candidateTrackIDs {
            let trackItem = state.item(id: trackID)
            let children = itemsByTrack[trackID] ?? []
            let openChildren = children.filter { !isDone($0) }
            let isFederated = relationSources.contains(trackID)
                || children.contains { relationSources.contains($0.id) }
            let isStaffed = trackItem?.staffedDispatch != nil
                || children.contains { $0.staffedDispatch != nil }
            let isLive = (trackItem.map(hasFreshInProgressClaim) ?? false)
                || openChildren.contains(where: hasFreshInProgressClaim)
            if isFederated || isStaffed || isLive {
                matched.insert(trackID)
            }
        }

        if !matched.isEmpty {
            let openTrackByItemID: [String: String] = Dictionary(
                board.compactMap { item in
                    guard isPlanRow(item), !isDone(item), let track = item.track, !track.isEmpty else { return nil }
                    return (item.id, track)
                },
                uniquingKeysWith: { first, _ in first }
            )
            var changed = true
            while changed {
                changed = false
                for item in board where isPlanRow(item) && !isDone(item) {
                    guard let track = item.track, matched.contains(track) else { continue }
                    for blocker in item.blockers where blocker.status != "done" {
                        if let prereqTrack = openTrackByItemID[blocker.id],
                           candidateTrackIDs.contains(prereqTrack),
                           matched.insert(prereqTrack).inserted {
                            changed = true
                        }
                    }
                }
            }
            return matched
        }

        // Fallback when no track carries federation, dispatch staffing, or a
        // verified live claim: include open tracks with non-dead in_progress work.
        for trackID in candidateTrackIDs {
            let trackItem = state.item(id: trackID)
            let openChildren = (itemsByTrack[trackID] ?? []).filter { !isDone($0) }
            let anyInProgress = trackItem?.status == "in_progress" || openChildren.contains {
                $0.status == "in_progress" && !["gone", "dead"].contains($0.claimant?.liveness ?? "")
            }
            if anyInProgress {
                matched.insert(trackID)
            }
        }
        return matched
    }

    static func build(state: HolyMannaStatePayload, track: String?, grep: String) -> HolyWarPlan {
        let selected: Set<String> = if let track, !track.isEmpty { [track] } else { [] }
        return build(state: state, selectedTracks: selected, grep: grep)
    }

    static func build(
        state: HolyMannaStatePayload,
        selectedTracks: Set<String>,
        selectedCircuits: Set<String> = [],
        grep: String
    ) -> HolyWarPlan {
        build(
            primary: .init(context: .init(boardRoot: state.root, remoteHost: nil), state: state),
            linked: [],
            selectedTracks: selectedTracks,
            selectedCircuits: selectedCircuits,
            grep: grep,
            hasExplicitContext: false
        )
    }

    static func build(
        primary: HolyWarPlanBoardSource,
        linked: [HolyWarPlanBoardSource] = [],
        selectedTracks: Set<String> = [],
        selectedCircuits: Set<String> = [],
        grep: String = "",
        hasExplicitContext: Bool = true
    ) -> HolyWarPlan {
        let sources = deduplicatedSources(primary: primary, linked: linked)
        let tones = HolyWarPlanBoardTone.assign(for: sources.map(\.boardName))
        let graph = FederatedGraph(sources: sources, tones: tones)
        let scope = graph.selectScope(selectedTracks: selectedTracks, selectedCircuits: selectedCircuits)
        let isMultiBoard = Set(scope.map(\.boardIndex)).count > 1
        let scopeKeys = Set(scope.map(\.key))
        let idCounts = Dictionary(grouping: scope, by: { $0.item.id }).mapValues(\.count)
        let canonical = primary.state.dispatchPlan
        let expectedRoots = Set(sources.map { $0.state.root })
        var entries: [PlacedEntry] = []
        var seen: Set<FederatedNodeKey> = []
        var valid = canonical?.isSupported == true
            && Set(canonical?.boards.map(\.root) ?? []) == expectedRoots
            && canonical?.boards.count == sources.count
        var numbers: Set<Int> = []
        for wave in canonical?.waves ?? [] {
            if wave.number < 1 || !numbers.insert(wave.number).inserted { valid = false }
            let grouped = wave.circuitGroups.flatMap(\.items)
            if Set(grouped.map(\.key)) != Set(wave.launchableBuilders.map(\.key))
                || grouped.count != wave.launchableBuilders.count { valid = false }
            // Use the canonical circuit order, without re-sorting or repacking.
            // Live runs leave the verify drawer and stand right after the
            // builders, still outside the wave's launch set.
            let liveRuns = wave.foldedVerifyAndSpecs.filter(isLiveSurfaceSerial)
            let sections: [(HolyWarPlanSection, [HolyMannaDispatchRow])] = [
                (.active, wave.active), (.builders, grouped), (.liveRuns, liveRuns),
                (.maintenance, wave.foldedMaintenance),
                (.verifyAndSpecs, wave.foldedVerifyAndSpecs.filter { !isLiveSurfaceSerial($0) }),
                (.checks, wave.foldedChecks), (.waiting, wave.waiting),
            ]
            for (section, rows) in sections {
                for row in rows {
                    guard let boardIndex = sources.firstIndex(where: { $0.state.root == row.boardRoot }),
                          sources[boardIndex].state.boardID == row.boardID else { valid = false; continue }
                    let key = FederatedNodeKey(boardIndex: boardIndex, issueID: row.item.id)
                    guard let node = graph.byKey[key], seen.insert(key).inserted else { valid = false; continue }
                    if scopeKeys.contains(key) {
                        entries.append(.init(node: node, number: wave.number, section: section, reason: row.dispatchReason))
                    }
                }
            }
        }
        if !valid { entries = []; seen = [] }

        func makeRow(_ node: FederatedNode, number: Int?, section: HolyWarPlanSection,
                     reason: String?, peers: [FederatedNode]) -> HolyWarPlanRow {
            let refs = peers.filter { $0.key != node.key }.map { peer in
                HolyWarPlanItemRef(
                    boardName: peer.boardIndex == node.boardIndex ? nil : peer.boardName,
                    boardTone: peer.boardIndex == node.boardIndex ? nil : peer.boardTone,
                    issueID: peer.item.id
                )
            }
            let edges = graph.edges(for: node)
            var row = HolyWarPlanRow(
                id: (idCounts[node.item.id] ?? 0) > 1 ? "\(node.boardName):\(node.item.id)" : node.item.id,
                item: node.item, context: node.context, boardName: node.boardName, boardTone: node.boardTone,
                showsBoardBadge: isMultiBoard, hasExplicitContext: hasExplicitContext, wave: number,
                actor: .init(dispatch: node.item.staffedDispatch?.actor, intent: node.item.staffedDispatch?.intent),
                staffing: .init(dispatch: node.item.staffedDispatch), peerIDs: refs.map(\.displayID), peerRefs: refs,
                blockerRefs: section == .builders ? [] : edges.blockers, unlockRefs: edges.unlocks,
                crossBoardBlockers: section == .builders ? [] : edges.crossBoardBlockers,
                section: section, dispatchReason: reason
            )
            if section != .done {
                row.suspectedMissingBlockers = graph.suspectedMissingBlockers(for: node)
            }
            return row
        }
        var allRows: [HolyWarPlanRow] = []
        var waves: [HolyWarPlanWave] = []
        func appendWave(_ kind: HolyWarPlanWave.Kind, rows: [HolyWarPlanRow]) {
            guard !rows.isEmpty else { return }
            allRows += rows
            waves.append(.init(
                kind: kind,
                rows: rows.filter { matches($0.item, boardName: isMultiBoard ? $0.boardName : nil, grep: grep) },
                total: rows.count, done: rows.filter(\.isDone).count,
                ready: rows.filter { $0.section == .builders }.count,
                active: rows.filter { $0.section == .active }.count,
                liveRuns: rows.filter { $0.section == .liveRuns }.count
            ))
        }
        appendWave(.earlier, rows: scope.filter { isDone($0.item) }.map {
            makeRow($0, number: nil, section: .done, reason: nil, peers: [])
        })
        for number in valid ? (canonical?.waves.map(\.number) ?? []) : [] {
            let members = entries.filter { $0.number == number }
            let builders = members.filter { $0.section == .builders }.map(\.node)
            appendWave(.numbered(number), rows: members.map {
                makeRow($0.node, number: number, section: $0.section, reason: $0.reason,
                        peers: $0.section == .builders ? builders : [])
            })
        }
        appendWave(.unplaced, rows: scope.filter { !isDone($0.item) && !seen.contains($0.key) }.map {
            makeRow($0, number: nil, section: .unavailable, reason: "canonical_dispatch_plan_unavailable", peers: [])
        })
        return .init(
            waves: waves, total: allRows.count, done: allRows.filter(\.isDone).count,
            active: allRows.filter { $0.section == .active }.count,
            ready: allRows.filter { $0.section == .builders }.count,
            blocked: allRows.filter { $0.section == .waiting || $0.section == .unavailable }.count,
            tracks: graph.parentTracks(of: scope, selectedTracks: selectedTracks, isMultiBoard: isMultiBoard),
            circuits: graph.circuits(), isMultiBoard: isMultiBoard
        )
    }

    /// One canonical placement: the row, its wave, its section, and why.
    private struct PlacedEntry {
        let node: FederatedNode
        let number: Int
        let section: HolyWarPlanSection
        let reason: String?
    }

    private static func deduplicatedSources(
        primary: HolyWarPlanBoardSource,
        linked: [HolyWarPlanBoardSource]
    ) -> [HolyWarPlanBoardSource] {
        var seenRoots: Set<String> = []
        var seenBoardIDs: Set<String> = []
        var result: [HolyWarPlanBoardSource] = []
        for source in [primary] + linked {
            let rootKey = "\(source.context.remoteHost ?? "local"):\(source.context.boardRoot ?? source.state.root)"
            guard seenRoots.insert(rootKey).inserted else { continue }
            if let boardID = source.state.boardID {
                guard seenBoardIDs.insert(boardID).inserted else { continue }
            }
            result.append(source)
        }
        return result
    }

    /// Single-board track summary helper retained for callers and tests.
    static func parentTracks(of scope: [HolyMannaBoardItem], board: [HolyMannaBoardItem]) -> [HolyWarPlanTrack] {
        var order: [String] = []
        var titles: [String: String] = [:]
        var open: [String: Int] = [:]
        for item in scope {
            guard let track = item.track, !track.isEmpty else { continue }
            if titles[track] == nil {
                order.append(track)
                titles[track] = item.trackTitle ?? ""
            }
            if !isDone(item) { open[track, default: 0] += 1 }
        }
        for item in board where HolyMannaBoardPresentation.isTrack(item) && titles[item.id] != nil {
            titles[item.id] = item.titlePlain
        }
        let all = order.enumerated().map { index, id in
            (index: index, track: HolyWarPlanTrack(id: id, title: titles[id] ?? "", open: open[id, default: 0]))
        }
        let live = all.filter { $0.track.open > 0 }
        return (live.isEmpty ? all : live)
            .sorted { ($1.track.open, $0.index) < ($0.track.open, $1.index) }
            .map(\.track)
    }

    // MARK: Launch

    static let suspectedMissingBlockerReason = "suspected_missing_blocker"
    static let liveSurfaceSerialReason = "live_surface_serial"

    /// An unblocked live run as the core places it: `live_surface_serial` in
    /// `folded_verify_and_specs`, or a `live_run` from a core that names no
    /// reason. A stale or unspecified live run keeps its own reason and stays
    /// in the verify drawer, so this view never launches what the core held.
    static func isLiveSurfaceSerial(_ row: HolyMannaDispatchRow) -> Bool {
        let reason = row.dispatchReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if reason == liveSurfaceSerialReason { return true }
        return reason.isEmpty && row.item.steward?.isLiveRun == true
    }

    /// The core's `dispatch_reason` in plain words.
    static func reasonText(_ reason: String?) -> String? {
        guard let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else {
            return nil
        }
        return switch reason {
        case "dependencies_not_done": "Waiting on unfinished blockers"
        case suspectedMissingBlockerReason: "Steward suspects a missing blocker"
        case "live_coord_overlap": "A live worker is editing the same files"
        case "observation_unavailable": "A linked board could not be read"
        case liveSurfaceSerialReason: "Live staging / batch run"
        case "uncataloged_or_stale": "Steward has not catalogued this item yet"
        case "needs_spec_or_non_build": "Needs a spec, or is not a build"
        case "missing_or_invalid_footprint": "No usable file footprint"
        case "operator_check": "An owner's check"
        case "maintenance": "Test & maintenance"
        case "canonical_dispatch_plan_unavailable": "The dispatch plan is unavailable"
        default: {
            let words = reason.replacingOccurrences(of: "_", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }()
        }
    }

    /// Why a row stands outside a launch, in plain words.
    private static func heldReason(_ row: HolyWarPlanRow) -> String {
        if row.hasSuspectedBlocker {
            let ids = row.suspectedMissingBlockers.map(\.blockedBy)
            let named = ids.isEmpty ? "" : " (\(ids.joined(separator: ", ")))"
            return "Steward suspects a missing blocker\(named). Block it first"
        }
        if !row.blockerRefs.isEmpty {
            return "Waiting on unfinished blockers: \(row.blockerRefs.map(\.displayID).joined(separator: ", "))"
        }
        if let text = reasonText(row.dispatchReason) { return text }
        return switch row.section {
        case .active: "Already active and in progress"
        case .waiting: "Waiting on unfinished blockers"
        case .unavailable: "The dispatch plan is unavailable"
        case .done: "Already done"
        case .checks: "An owner's check"
        case .maintenance: "Test & maintenance"
        case .verifyAndSpecs: "Needs a spec, or is not a build"
        case .liveRuns: "Live staging / batch run"
        case .builders: "Ready"
        }
    }

    private static func sharedRefusal(for row: HolyWarPlanRow, context: HolyMannaBoardContext) -> String? {
        if context.boardRoot == nil {
            return "The board needs an absolute repository path."
        }
        return row.crossBoardRefusal
    }

    /// Launch Wave's gate: only the core's launchable builders, so a live
    /// run or a maintenance row is never started by surprise.
    static func waveLaunchRefusal(for row: HolyWarPlanRow, context: HolyMannaBoardContext) -> String? {
        if let shared = sharedRefusal(for: row, context: context) { return shared }
        guard row.section == .builders else {
            let reason = row.section == .liveRuns ? "Live staging / batch run; launch it on its own" : heldReason(row)
            return "Manna has not authorized this row for wave launch: \(reason)."
        }
        return HolyMannaWorkerDispatch.refusal(for: row.item, context: row.effectiveContext(fallback: context))
    }

    /// A row's own Claim & build: builders, unblocked live runs, and
    /// unblocked maintenance builders. Waiting, suspected and unplaced rows
    /// are refused in plain words.
    static func individualLaunchRefusal(for row: HolyWarPlanRow, context: HolyMannaBoardContext) -> String? {
        if let shared = sharedRefusal(for: row, context: context) { return shared }
        guard row.actor.launchesWorker else {
            return "\(row.id) is \(row.actor.gateLabel ?? "not a builder row"): no worker is opened for it from the plan."
        }
        let individually: Bool = switch row.section {
        case .builders: true
        case .liveRuns: !row.hasSuspectedBlocker
        case .maintenance: row.blockerRefs.isEmpty && !row.hasSuspectedBlocker
        default: false
        }
        guard individually else {
            return "\(row.id) cannot be launched yet: \(heldReason(row))."
        }
        return HolyMannaWorkerDispatch.refusal(for: row.item, context: row.effectiveContext(fallback: context))
    }

    /// The rows Launch Wave opens workers for: builders the board would let
    /// a worker claim this second. Reviewer, owner, live-run, and cross-board
    /// blocked rows are never here.
    static func launchableRows(
        in wave: HolyWarPlanWave,
        context: HolyMannaBoardContext
    ) -> [HolyWarPlanRow] {
        guard wave.number != nil else { return [] }
        return wave.rows.filter {
            $0.actor.launchesWorker && waveLaunchRefusal(for: $0, context: context) == nil
        }
    }

    /// Claimable rows a wave launch leaves alone, counted by what they wait
    /// on: "1 lead review", "2 your check".
    static func skippedRows(
        in wave: HolyWarPlanWave,
        context: HolyMannaBoardContext
    ) -> [String] {
        var counts: [(label: String, count: Int)] = []
        for row in wave.rows {
            guard let label = row.actor.gateLabel,
                  row.section == .checks || row.section == .builders else { continue }
            if let index = counts.firstIndex(where: { $0.label == label }) {
                counts[index].count += 1
            } else {
                counts.append((label, 1))
            }
        }
        let live = wave.rows.filter { $0.section == .liveRuns && $0.actor.launchesWorker }.count
        if live > 0 {
            counts.append(("live \(live == 1 ? "run" : "runs") · launch individually", live))
        }
        return counts.map { "\($0.count) \($0.label)" }
    }

    /// Unfinished rows in the numbered waves ahead of `wave`.
    func openRows(before wave: Int) -> Int {
        waves.reduce(0) { total, candidate in
            guard let number = candidate.number, number < wave else { return total }
            return total + (candidate.total - candidate.done)
        }
    }
}

// MARK: - Federated DAG & Layering

private struct FederatedNodeKey: Hashable, Sendable {
    let boardIndex: Int
    let issueID: String
}

private struct FederatedNode: Sendable {
    let key: FederatedNodeKey
    let boardIndex: Int
    let boardName: String
    let boardTone: HolyWarPlanBoardTone
    let context: HolyMannaBoardContext
    let item: HolyMannaBoardItem

    var boardOrderKey: Int { -boardIndex }
}

private struct FederatedStandingBlocker: Sendable {
    /// Non-nil when the prerequisite lives on a board loaded in `sources`.
    let targetNode: FederatedNodeKey?
    let ref: HolyWarPlanItemRef
    let isCrossBoard: Bool
}

private struct FederatedRowEdges: Sendable {
    let blockers: [HolyWarPlanItemRef]
    let unlocks: [HolyWarPlanItemRef]
    let crossBoardBlockers: [String]
}

private struct FederatedGraph {
    let sources: [HolyWarPlanBoardSource]
    let tones: [HolyWarPlanBoardTone]
    let nodes: [FederatedNode]
    let byKey: [FederatedNodeKey: FederatedNode]
    let boardIndexByID: [String: Int]
    let boardIndexByRoot: [String: Int]
    private var standingBlockersByNode: [FederatedNodeKey: [FederatedStandingBlocker]] = [:]
    private var crossBoardUnlocksByNode: [FederatedNodeKey: [HolyWarPlanItemRef]] = [:]
    private var crossBoardPrereqsByNode: [FederatedNodeKey: [FederatedNodeKey]] = [:]
    private var crossBoardDependentsByNode: [FederatedNodeKey: [FederatedNodeKey]] = [:]
    private var counterpartTracksByPrimaryTrack: [String: Set<FederatedNodeKey>] = [:]

    init(sources: [HolyWarPlanBoardSource], tones: [HolyWarPlanBoardTone]) {
        self.sources = sources
        self.tones = tones

        var builtNodes: [FederatedNode] = []
        var keyed: [FederatedNodeKey: FederatedNode] = [:]
        var byID: [String: Int] = [:]
        var byRoot: [String: Int] = [:]

        for (index, source) in sources.enumerated() {
            if let boardID = source.state.boardID { byID[boardID] = index }
            byRoot[source.state.root] = index
            if let root = source.context.boardRoot { byRoot[root] = index }
            var items = source.state.all.isEmpty ? source.state.allVisibleItems : source.state.all
            if let plan = sources.first?.state.dispatchPlan, plan.isSupported {
                var observed: [HolyMannaDispatchRow] = []
                for wave in plan.waves {
                    observed += wave.active
                    observed += wave.launchableBuilders
                    observed += wave.foldedMaintenance
                    observed += wave.foldedVerifyAndSpecs
                    observed += wave.foldedChecks
                    observed += wave.waiting
                }
                observed = observed.filter { $0.boardRoot == source.state.root }
                for row in observed {
                    if let index = items.firstIndex(where: { $0.id == row.item.id }) {
                        items[index] = row.item
                    } else {
                        items.append(row.item)
                    }
                }
            }
            let boardName = source.boardName
            let tone = tones[index]
            for item in items {
                let key = FederatedNodeKey(boardIndex: index, issueID: item.id)
                guard keyed[key] == nil else { continue }
                let node = FederatedNode(
                    key: key,
                    boardIndex: index,
                    boardName: boardName,
                    boardTone: tone,
                    context: source.context,
                    item: item
                )
                keyed[key] = node
                builtNodes.append(node)
            }
        }

        nodes = builtNodes
        byKey = keyed
        boardIndexByID = byID
        boardIndexByRoot = byRoot

        // 1. Intra-board standing blockers.
        for node in builtNodes {
            var list: [FederatedStandingBlocker] = []
            for blocker in node.item.blockers {
                let targetKey = FederatedNodeKey(boardIndex: node.boardIndex, issueID: blocker.id)
                if let target = keyed[targetKey], HolyWarPlan.isDone(target.item) {
                    continue
                }
                let isMissing = blocker.status == "missing" || keyed[targetKey] == nil
                list.append(.init(
                    targetNode: keyed[targetKey] != nil ? targetKey : nil,
                    ref: .init(boardName: nil, boardTone: nil, issueID: blocker.id, isMissing: isMissing),
                    isCrossBoard: false
                ))
            }
            standingBlockersByNode[node.key] = list
        }

        // 2. Cross-board `counterpart` and `depends_on` edges across all loaded boards.
        var seenDependsOn: Set<String> = []
        for (sourceIndex, source) in sources.enumerated() {
            for relation in source.state.federationRelations {
                guard let targetURI = relation.target else { continue }
                let fromKey = FederatedNodeKey(boardIndex: sourceIndex, issueID: relation.from)
                let targetBoardIndex = resolveTargetBoardIndex(uri: targetURI, resolution: relation.resolution)

                if relation.kind == "counterpart" {
                    registerCounterpart(
                        fromKey: fromKey,
                        targetBoardIndex: targetBoardIndex,
                        targetIssueID: targetURI.issueID
                    )
                    continue
                }

                guard relation.kind == "depends_on" else { continue }
                guard keyed[fromKey] != nil else { continue }
                let dedupKey = "\(sourceIndex):\(relation.from)->\(targetURI.rawValue)"
                guard seenDependsOn.insert(dedupKey).inserted else { continue }

                if let targetBoardIndex {
                    let toKey = FederatedNodeKey(boardIndex: targetBoardIndex, issueID: targetURI.issueID)
                    if let targetNode = keyed[toKey] {
                        crossBoardPrereqsByNode[fromKey, default: []].append(toKey)
                        crossBoardDependentsByNode[toKey, default: []].append(fromKey)
                        guard !HolyWarPlan.isDone(targetNode.item) else { continue }
                        let cross = targetBoardIndex != sourceIndex
                        standingBlockersByNode[fromKey, default: []].append(.init(
                            targetNode: toKey,
                            ref: .init(
                                boardName: cross ? targetNode.boardName : nil,
                                boardTone: cross ? targetNode.boardTone : nil,
                                issueID: targetURI.issueID,
                                isMissing: false
                            ),
                            isCrossBoard: cross
                        ))
                        if cross, let fromNode = keyed[fromKey], !HolyWarPlan.isDone(fromNode.item) {
                            crossBoardUnlocksByNode[toKey, default: []].append(.init(
                                boardName: fromNode.boardName,
                                boardTone: fromNode.boardTone,
                                issueID: fromNode.item.id
                            ))
                        }
                    } else {
                        let targetBoardName = sources[targetBoardIndex].boardName
                        let targetTone = tones[targetBoardIndex]
                        let cross = targetBoardIndex != sourceIndex
                        standingBlockersByNode[fromKey, default: []].append(.init(
                            targetNode: nil,
                            ref: .init(
                                boardName: cross ? targetBoardName : nil,
                                boardTone: cross ? targetTone : nil,
                                issueID: targetURI.issueID,
                                isMissing: true
                            ),
                            isCrossBoard: cross
                        ))
                    }
                } else {
                    // Target board is not loaded in `sources`: consult canonical
                    // resolution from `manna state --json` and fail closed unless done.
                    if relation.resolution?.state == "resolved",
                       relation.resolution?.issue?.status == "done" {
                        continue
                    }
                    let externalName = Self.nonblank(relation.resolution?.boardName) ?? targetURI.boardID
                    let externalTone: HolyWarPlanBoardTone = externalName == "agent-do" ? .emerald : .cyan
                    let isMissing = relation.resolution?.state == "missing"
                    standingBlockersByNode[fromKey, default: []].append(.init(
                        targetNode: nil,
                        ref: .init(
                            boardName: externalName,
                            boardTone: externalTone,
                            issueID: targetURI.issueID,
                            isMissing: isMissing
                        ),
                        isCrossBoard: true
                    ))
                }
            }
        }
    }

    private func resolveTargetBoardIndex(
        uri: HolyMannaFederationURI,
        resolution: HolyMannaFederationResolution?
    ) -> Int? {
        if let index = boardIndexByID[uri.boardID] { return index }
        if let root = resolution?.boardRoot, let index = boardIndexByRoot[root] { return index }
        if let name = Self.nonblank(resolution?.boardName) {
            return sources.firstIndex { $0.boardName == name && $0.state.boardID == nil }
        }
        return nil
    }

    private mutating func registerCounterpart(
        fromKey: FederatedNodeKey,
        targetBoardIndex: Int?,
        targetIssueID: String
    ) {
        guard let targetBoardIndex else { return }
        let toKey = FederatedNodeKey(boardIndex: targetBoardIndex, issueID: targetIssueID)
        if fromKey.boardIndex == 0, targetBoardIndex != 0 {
            if let fromItem = byKey[fromKey]?.item, fromItem.kind == "dream" { return }
            counterpartTracksByPrimaryTrack[fromKey.issueID, default: []].insert(toKey)
        } else if targetBoardIndex == 0, fromKey.boardIndex != 0 {
            if let fromItem = byKey[fromKey]?.item, fromItem.kind == "dream" { return }
            counterpartTracksByPrimaryTrack[targetIssueID, default: []].insert(fromKey)
        }
    }

    func standingBlockers(of key: FederatedNodeKey) -> [FederatedStandingBlocker] {
        standingBlockersByNode[key] ?? []
    }

    /// Steward's suggestions for this row on its own board, less any the
    /// board already records and any whose blocker is already finished.
    func suspectedMissingBlockers(for node: FederatedNode) -> [HolyMannaStewardMissingBlocker] {
        guard !HolyWarPlan.isDone(node.item) else { return [] }
        var seen: Set<String> = []
        return (sources[node.boardIndex].state.steward?.missingBlockers ?? []).filter { entry in
            let blocker = entry.blockedBy.trimmingCharacters(in: .whitespacesAndNewlines)
            guard entry.issueID == node.item.id, !blocker.isEmpty,
                  !node.item.blockedBy.contains(blocker),
                  seen.insert(blocker).inserted else { return false }
            let target = byKey[.init(boardIndex: node.boardIndex, issueID: blocker)]
            return target.map { !HolyWarPlan.isDone($0.item) } ?? true
        }
    }

    func edges(for node: FederatedNode) -> FederatedRowEdges {
        var seenBlockers: Set<HolyWarPlanItemRef> = []
        var blockers: [HolyWarPlanItemRef] = []
        var crossBoard: [String] = []
        for entry in standingBlockersByNode[node.key] ?? [] {
            if seenBlockers.insert(entry.ref).inserted {
                blockers.append(entry.ref)
            }
            if entry.isCrossBoard {
                let display = entry.ref.displayID
                if !crossBoard.contains(display) {
                    crossBoard.append(display)
                }
            }
        }

        var unlocks: [HolyWarPlanItemRef] = []
        if !HolyWarPlan.isDone(node.item) {
            var seenUnlocks: Set<HolyWarPlanItemRef> = []
            for dependent in node.item.dependents {
                let ref = HolyWarPlanItemRef(boardName: nil, boardTone: nil, issueID: dependent)
                if seenUnlocks.insert(ref).inserted { unlocks.append(ref) }
            }
            for ref in crossBoardUnlocksByNode[node.key] ?? [] where seenUnlocks.insert(ref).inserted {
                unlocks.append(ref)
            }
        }
        return .init(blockers: blockers, unlocks: unlocks, crossBoardBlockers: crossBoard)
    }

    func selectScope(selectedTracks: Set<String>, selectedCircuits: Set<String> = []) -> [FederatedNode] {
        let activeTracks = selectedTracks.filter { !$0.isEmpty }
        let activeCircuits = selectedCircuits.filter { !$0.isEmpty }
        guard !activeTracks.isEmpty || !activeCircuits.isEmpty else {
            return nodes.filter { HolyWarPlan.isPlanRow($0.item) }
        }

        var includedKeys: Set<FederatedNodeKey> = []

        // 1. Primary board rows matching selected tracks and/or selected circuits.
        for node in nodes where node.boardIndex == 0 && HolyWarPlan.isPlanRow(node.item) {
            let matchesTrack = HolyWarPlan.trackMatches(node.item, selectedTracks: activeTracks)
            let matchesCircuit = HolyWarPlan.circuitMatches(node.item, selectedCircuits: activeCircuits)
            if matchesTrack && matchesCircuit {
                includedKeys.insert(node.key)
            }
        }

        // 2. Counterpart tracks or matching circuits on linked boards.
        if !activeTracks.isEmpty {
            var linkedCounterpartTracks: Set<FederatedNodeKey> = []
            for trackID in activeTracks {
                for counterpart in counterpartTracksByPrimaryTrack[trackID] ?? [] {
                    linkedCounterpartTracks.insert(counterpart)
                }
            }
            if !linkedCounterpartTracks.isEmpty {
                for node in nodes where node.boardIndex != 0 && HolyWarPlan.isPlanRow(node.item) {
                    let matchesCounterpart: Bool = if let track = node.item.track {
                        linkedCounterpartTracks.contains(.init(boardIndex: node.boardIndex, issueID: track))
                    } else {
                        linkedCounterpartTracks.contains(node.key)
                    }
                    if matchesCounterpart && HolyWarPlan.circuitMatches(node.item, selectedCircuits: activeCircuits) {
                        includedKeys.insert(node.key)
                    }
                }
            }
        } else if !activeCircuits.isEmpty {
            for node in nodes where node.boardIndex != 0 && HolyWarPlan.isPlanRow(node.item) {
                if HolyWarPlan.circuitMatches(node.item, selectedCircuits: activeCircuits) {
                    includedKeys.insert(node.key)
                }
            }
        }

        // 3. Cross-board `depends_on` prerequisites (transitive) & direct dependents
        // referenced by visible rows while at least one endpoint remains open, or
        // when referenced directly by an unfinished row.
        if sources.count > 1 {
            let baseKeys = includedKeys
            var prereqQueue = Array(baseKeys)
            while let current = prereqQueue.popLast() {
                guard let currentNode = byKey[current] else { continue }
                for prereq in crossBoardPrereqsByNode[current] ?? [] where prereq.boardIndex != current.boardIndex {
                    guard let prereqNode = byKey[prereq], HolyWarPlan.isPlanRow(prereqNode.item) else { continue }
                    guard !HolyWarPlan.isDone(currentNode.item) || !HolyWarPlan.isDone(prereqNode.item) else { continue }
                    if includedKeys.insert(prereq).inserted {
                        prereqQueue.append(prereq)
                    }
                }
            }
            for current in baseKeys {
                guard let currentNode = byKey[current] else { continue }
                for dependent in crossBoardDependentsByNode[current] ?? [] where dependent.boardIndex != current.boardIndex {
                    guard let depNode = byKey[dependent], HolyWarPlan.isPlanRow(depNode.item) else { continue }
                    guard !HolyWarPlan.isDone(currentNode.item) || !HolyWarPlan.isDone(depNode.item) else { continue }
                    includedKeys.insert(dependent)
                }
            }
        }

        return nodes.filter { includedKeys.contains($0.key) }
    }

    func circuits() -> [HolyWarPlanCircuit] {
        var order: [String] = []
        var labels: [String: String] = [:]
        var summaries: [String: String] = [:]
        var openCounts: [String: Int] = [:]

        for source in sources {
            for circuit in source.state.steward?.circuits ?? [] where labels[circuit.id] == nil {
                order.append(circuit.id)
                labels[circuit.id] = circuit.label
                summaries[circuit.id] = circuit.summary
            }
        }
        for node in nodes where HolyWarPlan.isPlanRow(node.item) && !HolyWarPlan.isDone(node.item) {
            guard let id = node.item.steward?.circuit, !id.isEmpty else { continue }
            if labels[id] == nil {
                order.append(id)
                labels[id] = node.item.steward?.circuitLabel ?? id
                summaries[id] = ""
            }
            openCounts[id, default: 0] += 1
        }

        return order.enumerated().map { index, id in
            (
                index: index,
                circuit: HolyWarPlanCircuit(
                    id: id,
                    label: labels[id] ?? id,
                    summary: summaries[id] ?? "",
                    open: openCounts[id, default: 0]
                )
            )
        }
        .filter { entry in
            entry.circuit.open > 0
                || sources.first?.state.steward?.circuits.contains(where: { $0.id == entry.circuit.id }) == true
        }
        .sorted { ($1.circuit.open, $0.index) < ($0.circuit.open, $1.index) }
        .map(\.circuit)
    }

    func parentTracks(
        of scope: [FederatedNode],
        selectedTracks: Set<String>,
        isMultiBoard: Bool
    ) -> [HolyWarPlanTrack] {
        var order: [FederatedNodeKey] = []
        var titles: [FederatedNodeKey: String] = [:]
        var open: [FederatedNodeKey: Int] = [:]
        for node in scope {
            guard let trackID = node.item.track, !trackID.isEmpty else { continue }
            let trackKey = FederatedNodeKey(boardIndex: node.boardIndex, issueID: trackID)
            if titles[trackKey] == nil {
                order.append(trackKey)
                titles[trackKey] = node.item.trackTitle ?? ""
            }
            if !HolyWarPlan.isDone(node.item) {
                open[trackKey, default: 0] += 1
            }
        }
        for node in nodes where HolyMannaBoardPresentation.isTrack(node.item) && titles[node.key] != nil {
            titles[node.key] = node.item.titlePlain
        }

        var pinnedCounterparts: Set<FederatedNodeKey> = []
        for trackID in selectedTracks where !trackID.isEmpty {
            pinnedCounterparts.insert(.init(boardIndex: 0, issueID: trackID))
            for counterpart in counterpartTracksByPrimaryTrack[trackID] ?? [] {
                pinnedCounterparts.insert(counterpart)
            }
        }

        struct TrackCandidate {
            let index: Int
            let key: FederatedNodeKey
            let track: HolyWarPlanTrack
        }

        let all = order.enumerated().map { index, trackKey in
            TrackCandidate(
                index: index,
                key: trackKey,
                track: HolyWarPlanTrack(
                    id: trackKey.issueID,
                    title: titles[trackKey] ?? "",
                    open: open[trackKey, default: 0],
                    boardName: isMultiBoard ? sources[trackKey.boardIndex].boardName : nil,
                    boardTone: isMultiBoard ? tones[trackKey.boardIndex] : nil
                )
            )
        }
        let live = all.filter { $0.track.open > 0 || (isMultiBoard && pinnedCounterparts.contains($0.key)) }
        return (live.isEmpty ? all : live)
            .sorted { ($1.track.open, $0.index) < ($0.track.open, $1.index) }
            .map(\.track)
    }

    private static func nonblank(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
