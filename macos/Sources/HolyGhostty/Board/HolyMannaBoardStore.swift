import Foundation
import SwiftUI

/// Which face the board mode shows: the estate table (every registered
/// board) or one board's cockpit.
enum HolyMannaBoardSurface: Equatable, Sendable {
    case estate
    case board
}

/// Dispatch receipt only. Row membership and ownership always come from Manna.
struct HolyMannaWorkerFeedback: Equatable {
    let sessionID: UUID
    var runtime: HolySessionRuntime = .codex
    var isWaiting = true

    var message: String {
        isWaiting ? "dispatched · worker booting" : "Worker did not claim within 60s."
    }
}

struct HolyMannaWorkerConvergence {
    var interval: Duration = .seconds(3)
    var timeout: Duration = .seconds(60)
}

/// The one line a link search owns on the board sheet: what it is doing, or
/// how it ended when it did not reach a board. It is separate from the
/// focused board's own read failure, which every live read rewrites: the
/// outcome of a click must not be erased by the refusal of the directory
/// the click started from.
struct HolyMannaLinkNotice: Equatable, Sendable {
    let text: String
    let isSearching: Bool
    /// When the search began: the seconds a waiting line counts from.
    let since: Date
}

@MainActor
final class HolyMannaBoardModeStore: ObservableObject {
    @Published private(set) var isPresented = false {
        didSet {
            if isPresented != oldValue { presentationChanged(isPresented) }
        }
    }
    private let presentationChanged: @MainActor (Bool) -> Void
    /// War Plan is a popup over the workspace, not one of this face's
    /// sheets: it has its own presentation, search and track scope, and
    /// shares only the board being read and the worker machinery.
    @Published private(set) var isWarPlanPresented = false {
        didSet {
            if isWarPlanPresented != oldValue { warPlanPresentationChanged(isWarPlanPresented) }
        }
    }
    private let warPlanPresentationChanged: @MainActor (Bool) -> Void
    @Published var warPlanSearch = "" {
        didSet {
            if warPlanSearch != oldValue { warPlanCache = nil }
        }
    }
    /// Selected track IDs (and/or `HolyMannaBoardPresentation.untrackedFilter`)
    /// in War Plan. Empty means every track.
    @Published var warPlanSelectedTracks: Set<String> = [] {
        didSet {
            let normalized = warPlanSelectedTracks.filter { !$0.isEmpty }
            if normalized != warPlanSelectedTracks {
                warPlanSelectedTracks = normalized
                return
            }
            if warPlanSelectedTracks != oldValue {
                warPlanCache = nil
                syncWarPlanLinkedBoards()
            }
        }
    }
    /// Single-track accessor retained for callers and single-track tests.
    var warPlanTrackFilter: String? {
        get { warPlanSelectedTracks.count == 1 ? warPlanSelectedTracks.first : nil }
        set {
            let next: Set<String> = if let newValue, !newValue.isEmpty { [newValue] } else { [] }
            if warPlanSelectedTracks != next { warPlanSelectedTracks = next }
        }
    }
    /// Selected cross-track Board Steward circuit IDs in War Plan. Empty means every circuit.
    @Published var warPlanSelectedCircuits: Set<String> = [] {
        didSet {
            let normalized = warPlanSelectedCircuits.filter { !$0.isEmpty }
            if normalized != warPlanSelectedCircuits {
                warPlanSelectedCircuits = normalized
                return
            }
            if warPlanSelectedCircuits != oldValue {
                warPlanCache = nil
            }
        }
    }
    /// Nil uses the default (enabled automatically when filtering to federated
    /// tracks; off on an unfiltered whole-board view); non-nil records the
    /// operator's explicit toggle on `[+ linked: …]`.
    @Published var warPlanLinkedBoardsOverride: Bool? {
        didSet {
            if warPlanLinkedBoardsOverride != oldValue {
                warPlanCache = nil
                syncWarPlanLinkedBoards()
            }
        }
    }
    private var stateReadPlanRoots: [String: Set<String>] = [:]
    @Published private(set) var linkedBoardStates: [String: HolyMannaStatePayload] = [:]
    @Published private(set) var linkedBoardFailures: [String: String] = [:]
    /// Incremented when a key (/, ⌘F) asks the popup's search field to take focus.
    @Published private(set) var warPlanSearchFocusRequest = 0
    /// Mirrored from the popup so Escape knows whether it is clearing a search.
    @Published var isWarPlanSearchFocused = false
    @Published private(set) var surface: HolyMannaBoardSurface = .board
    @Published var selectedSheet: HolyMannaBoardSheet = .board
    @Published var boardFilter: HolyMannaBoardFilter = .live
    /// A track id, `HolyMannaBoardPresentation.untrackedFilter`, or nil for every track.
    @Published var trackFilter: String?
    @Published var grep = "" {
        didSet {
            if grep != oldValue {
                clearAnswer()
                cancelItemLink()
                linkedItemID = nil
            }
        }
    }
    @Published private(set) var state: HolyMannaStatePayload? {
        didSet {
            warPlanCache = nil
            syncWorkerPickersToSelection()
        }
    }
    @Published private(set) var estate: HolyMannaEstatePayload?
    @Published private(set) var boardFailure: String?
    @Published private(set) var estateFailure: String?
    /// A local git repository whose read answered "no board here": the estate
    /// offers `agent-do manna init` for exactly this root.
    @Published private(set) var absentBoardRoot: String?
    @Published private(set) var isInitializingBoard = false
    @Published private(set) var boardInitFailure: String?
    /// A read of the focused board is in flight (the topbar's "reading…").
    @Published private(set) var isRefreshing = false
    @Published private(set) var isEstateRefreshing = false
    /// When the surface on screen last landed a read: the board's own stamp
    /// on the board, the estate's on the estate.
    @Published private(set) var lastRefreshedAt: Date?
    @Published var selectedItemID: String? {
        didSet {
            if selectedItemID != oldValue { syncWorkerPickersToSelection() }
        }
    }
    @Published var selectedPeerID: String?
    @Published private(set) var actorID: String?
    @Published var pendingMutation: HolyMannaMutation? {
        didSet {
            if pendingMutation == nil { pendingMutationContext = nil }
        }
    }
    private var pendingMutationContext: HolyMannaBoardContext?
    @Published private(set) var pendingMutationDetail: String?
    @Published private(set) var activeMutation: HolyMannaMutation?
    @Published private(set) var isMutating = false
    @Published private(set) var mutationMessage: String?
    @Published private(set) var mutationFailure: String?
    @Published private(set) var toast: String?
    @Published private(set) var digestText: String?
    @Published private(set) var digestModel: String?
    @Published private(set) var digestWasCached = false
    @Published private(set) var digestFailure: String?
    @Published private(set) var isDigestLoading = false
    /// Incremented when a key (⌘F, /) asks the grep field to take focus.
    @Published private(set) var grepFocusRequest = 0
    /// Mirrored from the view so key handling knows whether "/" is typing.
    @Published var isGrepFocused = false

    @Published private(set) var answer: HolyMannaBoardAnswer?
    @Published private(set) var askFailure: HolyMannaAskError?
    @Published private(set) var isAsking = false
    @Published var fastIntelligence: HolyIntelligenceSelection {
        didSet {
            fastIntelligence.save(.fast, defaults: workerDefaults)
            digestFailures.removeAll()
            loadSelectedDigest()
            if let state { scheduleFocusedWarm(state, context: context) }
        }
    }
    @Published var deepIntelligence: HolyIntelligenceSelection {
        didSet {
            deepIntelligence.save(.deep, defaults: workerDefaults)
            clearAnswer()
        }
    }
    @Published var workerRuntime: HolySessionRuntime {
        didSet {
            if savesWorkerPickers {
                workerDefaults.set(workerRuntime.rawValue, forKey: "holy.board.worker.runtime")
            }
            workerModel = workerDefaults.string(forKey: "holy.board.worker.\(workerRuntime.rawValue).model") ?? ""
            workerLevel = Self.savedWorkerLevel(for: workerRuntime, defaults: workerDefaults)
        }
    }
    @Published var workerModel: String {
        didSet {
            guard savesWorkerPickers else { return }
            workerDefaults.set(workerModel, forKey: "holy.board.worker.\(workerRuntime.rawValue).model")
        }
    }
    @Published var workerLevel: HolyMannaWorkerLevel {
        didSet {
            let clamped = workerLevel.clamped(for: workerRuntime)
            if workerLevel != clamped { workerLevel = clamped }
            guard savesWorkerPickers else { return }
            workerDefaults.set(workerLevel.rawValue, forKey: "holy.board.worker.\(workerRuntime.rawValue).level")
        }
    }
    var workerLevels: [HolyMannaWorkerLevel] { HolyMannaWorkerLevel.supported(for: workerRuntime) }
    private let workerDefaults: UserDefaults
    /// The board, item and staffing the pickers were last set from; nil
    /// while they show the user's own saved choice.
    @Published private(set) var snappedDispatchKey: String?
    private var isApplyingWorkerProfile = false
    /// The saved choice is the user's own habit. A ticket's staffing shown
    /// in the pickers, and an audible made over it, are neither.
    private var savesWorkerPickers: Bool { snappedDispatchKey == nil && !isApplyingWorkerProfile }
    @Published var warPlanPreflight: HolyWarPlanPreflight?
    private struct WarPlanCacheKey: Equatable {
        let selectedTracks: Set<String>
        let selectedCircuits: Set<String>
        let search: String
        let primaryStewardSignature: String
        let linkedSignatures: [String]
    }
    private var warPlanCache: (key: WarPlanCacheKey, plan: HolyWarPlan)?
    @Published var pendingDispatch: HolyMannaWorkerDispatch?
    @Published private(set) var isDispatching = false
    @Published private(set) var dispatchNotice: String?
    @Published private var dispatchingItems: [String: [String: HolySessionRuntime]] = [:]
    @Published private var workerFeedback: [String: [String: HolyMannaWorkerFeedback]] = [:]
    private var workerPolls: [UUID: Task<Void, Never>] = [:]
    private var workerDeadlines: [UUID: Task<Void, Never>] = [:]
    private let workerConvergence: HolyMannaWorkerConvergence
    private let asker: any HolyMannaBoardAsking
    private let askTimeout: Duration
    private let workerLauncher: (@MainActor (HolySessionLaunchSpec) throws -> UUID)?
    /// The parent Lead for a launch, from the Lead appointed to its item and
    /// the board it runs on. Nil leaves the worker untagged.
    private let parentLeadResolver: @MainActor (String?, HolyMannaBoardContext) -> String?
    private let hasUnresolvedWorkerSession: @MainActor (UUID) -> Bool
    private let workerExecutableResolver: HolyMannaWorkerExecutableResolver
    private let workerDirectoryProbe: HolyMannaWorkerDirectoryProbe
    private let workerWorktrees: HolyMannaWorkerWorktrees
    private let workerPlanner: HolyMannaWorkerPlanner
    private var askTask: Task<Void, Never>?
    private var askDeadline: Task<Void, Never>?
    private var askGeneration = UUID()
    private var askingHash: String?

    private(set) var context = HolyMannaBoardContext(boardRoot: nil, remoteHost: nil)
    private let client: HolyMannaBoardClient
    private let checkoutInspector: HolyMannaBoardCheckoutInspector
    private let prewarmer: any HolyMannaBoardPrewarming
    private let usageAssessmentProvider: () -> HolyClaudeUsageAssessment
    /// Every board read that lands is kept, keyed by host and root, so a
    /// board seen once shows instantly and refreshes behind its own rows.
    private var stateCache: [String: HolyMannaStatePayload] = [:]
    private var stateRefreshedAt: [String: Date] = [:]
    @Published private var stateReadsInFlight: Set<String> = []
    private var stateReadsNeedingRefresh: Set<String> = []
    private var coordinationLoadedKeys: Set<String> = []
    private var coordinationHydrationTask: Task<Void, Never>?
    private var estateRefreshedAt: Date?
    private var estateReadInFlight = false
    private var liveTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var digestCache: [String: HolyMannaPresentationResult] = [:]
    private var digestFailures: [String: String] = [:]
    private var itemLinkTask: Task<Void, Never>?
    private var itemLinkGeneration = UUID()
    /// The search behind a sheet a terminal link opened.
    private var itemLookupTask: Task<Void, Never>?
    /// Called just before the sheet's "Open in Board" presents the Board,
    /// so the window can put away the Library the Board replaces.
    var boardDoorOpening: @MainActor () -> Void = {}
    /// The id the board is showing a link search for. Its notice lives and
    /// dies with it.
    private var linkedItemID: String? {
        didSet {
            if linkedItemID == nil, linkNotice != nil { linkNotice = nil }
        }
    }
    private var linkAllowsSelection = false
    @Published private(set) var isResolvingItemLink = false
    @Published private(set) var linkNotice: HolyMannaLinkNotice?
    @Published private(set) var linkChoices: [HolyMannaLocatedBoard] = []
    /// Canonical lookup fields render immediately while the chosen board derives.
    @Published private(set) var linkDestination: HolyMannaLocatedBoard?
    private var itemLinkResolution: HolyMannaBoardLinkResolution?

    init(
        workerPlanner: HolyMannaWorkerPlanner = .live,
        client: HolyMannaBoardClient = .init(),
        asker: any HolyMannaBoardAsking = HolyMannaBoardAskService.shared,
        askTimeout: Duration = .seconds(60),
        workerLauncher: (@MainActor (HolySessionLaunchSpec) throws -> UUID)? = nil,
        parentLeadResolver: @escaping @MainActor (String?, HolyMannaBoardContext) -> String? = { _, _ in nil },
        hasUnresolvedWorkerSession: @escaping @MainActor (UUID) -> Bool = { _ in true },
        workerExecutableResolver: HolyMannaWorkerExecutableResolver = .shared,
        workerDirectoryProbe: HolyMannaWorkerDirectoryProbe = .live,
        workerWorktrees: HolyMannaWorkerWorktrees = .live,
        checkoutInspector: HolyMannaBoardCheckoutInspector = .live,
        workerConvergence: HolyMannaWorkerConvergence = .init(),
        workerDefaults: UserDefaults = .standard,
        digestService: any HolyMannaBoardDigesting = HolyMannaBoardDigestService.shared,
        prewarmer: (any HolyMannaBoardPrewarming)? = nil,
        usageAssessmentProvider: @escaping () -> HolyClaudeUsageAssessment = {
            .init(level: .normal, decidingBucket: nil, reason: nil)
        },
        presentationChanged: @escaping @MainActor (Bool) -> Void = { _ in },
        warPlanPresentationChanged: @escaping @MainActor (Bool) -> Void = { _ in }
    ) {
        self.presentationChanged = presentationChanged
        self.warPlanPresentationChanged = warPlanPresentationChanged
        self.asker = asker
        self.askTimeout = askTimeout
        self.workerLauncher = workerLauncher
        self.parentLeadResolver = parentLeadResolver
        self.hasUnresolvedWorkerSession = hasUnresolvedWorkerSession
        self.workerExecutableResolver = workerExecutableResolver
        self.workerDirectoryProbe = workerDirectoryProbe
        self.workerWorktrees = workerWorktrees
        self.workerPlanner = workerPlanner
        self.checkoutInspector = checkoutInspector
        self.workerConvergence = workerConvergence
        self.workerDefaults = workerDefaults
        self.fastIntelligence = HolyIntelligenceSelection.load(.fast, defaults: workerDefaults)
        self.deepIntelligence = HolyIntelligenceSelection.load(.deep, defaults: workerDefaults)
        let runtime = HolySessionRuntime(rawValue: workerDefaults.string(forKey: "holy.board.worker.runtime") ?? "codex") ?? .codex
        self.workerRuntime = runtime
        self.workerModel = workerDefaults.string(forKey: "holy.board.worker.\(runtime.rawValue).model") ?? ""
        self.workerLevel = Self.savedWorkerLevel(for: runtime, defaults: workerDefaults)
        self.client = client
        self.prewarmer = prewarmer ?? HolyMannaBoardPrewarmer(
            client: client,
            digestService: digestService
        )
        self.usageAssessmentProvider = usageAssessmentProvider
    }

    // MARK: Derived

    private static func savedWorkerLevel(for runtime: HolySessionRuntime, defaults: UserDefaults) -> HolyMannaWorkerLevel {
        let saved = defaults.string(forKey: "holy.board.worker.\(runtime.rawValue).level")
            .flatMap(HolyMannaWorkerLevel.init(rawValue:))
        return (saved ?? .defaultLevel(for: runtime)).clamped(for: runtime)
    }

    var selectedItem: HolyMannaBoardItem? {
        state?.item(id: selectedItemID)
    }

    var selectedRowCopyText: String? {
        guard surface == .board, selectedPeerID == nil, let item = selectedItem else { return nil }
        return "\(item.id) \(item.titlePlain)"
    }

    var selectedPeer: HolyMannaPeer? {
        state?.peer(id: selectedPeerID)
    }

    var boardName: String {
        state?.name
            ?? context.boardRoot.map { URL(fileURLWithPath: $0).lastPathComponent }
            ?? "board"
    }

    /// The estate in serve's order; missing boards trail, dimmed.
    var sortedEstateBoards: [HolyMannaEstateBoard] {
        HolyMannaBoardPresentation.estateRows(estate?.boards ?? [])
    }

    var boardSections: [HolyMannaBoardSectionModel] {
        guard let state else { return [] }
        var sections = HolyMannaBoardPresentation.sections(
            state: state,
            filter: boardFilter,
            track: trackFilter,
            grep: answer == nil ? grep : ""
        )
        if let answer {
            let cited = Set(answer.citedIDs)
            if !cited.isEmpty {
                sections = sections.map {
                    .init(id: $0.id, prompt: $0.prompt, items: $0.items.filter { cited.contains($0.id) },
                          emptyText: $0.emptyText, showsAge: $0.showsAge)
                }
            }
            sections.insert(.init(id: "cited", prompt: "manna cited",
                                  items: answer.citedIDs.compactMap { state.item(id: $0) },
                                  emptyText: "no board items cited", showsAge: false), at: 0)
        }
        return sections
    }

    var inboxRows: [HolyMannaInboxRowModel] {
        guard let state else { return [] }
        return HolyMannaBoardPresentation.inboxRows(state: state, grep: grep)
    }

    /// The board's items layered into waves, in the popup's own track
    /// selection, linked-board federation mode, and search.
    var warPlan: HolyWarPlan {
        guard let state else { return .empty }
        let linkedSources: [HolyWarPlanBoardSource] = isWarPlanLinkedBoardsEnabled
            ? warPlanLinkedBoards.compactMap { board in
                let linkedContext = context.selecting(boardRoot: board.root)
                let key = Self.cacheKey(linkedContext)
                guard let linkedState = linkedBoardStates[key] ?? stateCache[key] else { return nil }
                return .init(context: linkedContext, state: linkedState)
            }
            : []
        let cacheKey = WarPlanCacheKey(
            selectedTracks: warPlanSelectedTracks,
            selectedCircuits: warPlanSelectedCircuits,
            search: warPlanSearch,
            primaryStewardSignature: state.steward?.signature ?? "none",
            linkedSignatures: linkedSources.map {
                "\(Self.cacheKey($0.context)):\($0.state.generatedAt):\($0.state.total):\($0.state.steward?.signature ?? "none")"
            }
        )
        if let cache = warPlanCache, cache.key == cacheKey {
            return cache.plan
        }
        let plan = HolyWarPlan.build(
            primary: .init(context: context, state: state),
            linked: linkedSources,
            selectedTracks: warPlanSelectedTracks,
            selectedCircuits: warPlanSelectedCircuits,
            grep: warPlanSearch
        )
        warPlanCache = (cacheKey, plan)
        return plan
    }

    var warPlanActiveCampaignTracks: Set<String> {
        guard let state else { return [] }
        return HolyWarPlan.activeCampaignTrackIDs(in: state)
    }

    /// Canonical available boards on the same host linked to the focused board
    /// (or to `warPlanSelectedTracks` when track filtering is active) by
    /// `counterpart` or `depends_on` federation edges.
    var warPlanLinkedBoards: [HolyMannaEstateBoard] {
        guard let state else { return [] }
        let selected = warPlanSelectedTracks
        let primaryBoardID = state.boardID
        var orderedBoardIDs: [String] = []
        var resolutionsByBoardID: [String: [HolyMannaFederationResolution]] = [:]

        for relation in state.federationRelations {
            guard relation.kind == "counterpart" || relation.kind == "depends_on",
                  let target = relation.target,
                  target.boardID != primaryBoardID else { continue }
            let sourceItem = state.item(id: relation.from)
            if sourceItem?.kind == "dream" { continue }
            if !selected.isEmpty {
                let matchesSelectedTrack = selected.contains(relation.from)
                    || (sourceItem.map { HolyWarPlan.isPlanRow($0) && HolyWarPlan.trackMatches($0, selectedTracks: selected) } ?? false)
                guard matchesSelectedTrack else { continue }
            }
            if resolutionsByBoardID[target.boardID] == nil {
                orderedBoardIDs.append(target.boardID)
                resolutionsByBoardID[target.boardID] = []
            }
            if let resolution = relation.resolution {
                resolutionsByBoardID[target.boardID, default: []].append(resolution)
            }
        }

        // Include resolutions from any non-filtered relation on the board so a
        // target board_id whose path was resolved once still resolves cleanly.
        for relation in state.federationRelations {
            guard let target = relation.target,
                  resolutionsByBoardID[target.boardID] != nil,
                  let resolution = relation.resolution else { continue }
            resolutionsByBoardID[target.boardID, default: []].append(resolution)
        }

        var seenRoots: Set<String> = []
        var resolved: [HolyMannaEstateBoard] = []
        for boardID in orderedBoardIDs {
            guard let board = canonicalLinkedBoard(
                for: boardID,
                resolutions: resolutionsByBoardID[boardID] ?? []
            ) else { continue }
            if seenRoots.insert(board.root).inserted {
                resolved.append(board)
            }
        }
        return resolved
    }

    var isWarPlanLinkedBoardsEnabled: Bool {
        guard !warPlanLinkedBoards.isEmpty else { return false }
        if let override = warPlanLinkedBoardsOverride {
            return override
        }
        return !warPlanSelectedTracks.isEmpty
    }

    var isWarPlanRefreshing: Bool {
        if isRefreshing { return true }
        guard isWarPlanLinkedBoardsEnabled else { return false }
        return warPlanLinkedBoards.contains { board in
            stateReadsInFlight.contains(Self.cacheKey(context.selecting(boardRoot: board.root)))
        }
    }

    var warPlanLinkedBoardFailure: String? {
        guard isWarPlanLinkedBoardsEnabled else { return nil }
        for board in warPlanLinkedBoards {
            let key = Self.cacheKey(context.selecting(boardRoot: board.root))
            if linkedBoardStates[key] == nil, stateCache[key] == nil, let failure = linkedBoardFailures[key] {
                return "\(board.name): \(failure)"
            }
        }
        return nil
    }

    func canonicalLinkedBoard(
        for boardID: String,
        resolutions: [HolyMannaFederationResolution] = []
    ) -> HolyMannaEstateBoard? {
        let resolvedRoots = Set(resolutions.compactMap { res -> String? in
            guard res.state == "resolved",
                  let raw = res.boardRoot?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { return nil }
            if checkoutInspector.checkoutKind(raw, context.remoteHost) == .gitFileWorktree,
               let primary = checkoutInspector.primaryCheckoutRoot(raw, context.remoteHost) {
                return primary
            }
            return raw
        })

        if let estate {
            let orderedEstate = HolyMannaBoardPresentation.estateRows(estate.boards)
                .filter { $0.exists && $0.root != context.boardRoot }
            let candidates = orderedEstate.enumerated().filter { _, candidate in
                let cachedID = stateCache[Self.cacheKey(context.selecting(boardRoot: candidate.root))]?.boardID
                let knownID = candidate.boardID
                    ?? cachedID
                    ?? checkoutInspector.federationBoardID(candidate.root, context.remoteHost)
                if let knownID {
                    return knownID == boardID
                }
                return resolvedRoots.contains(candidate.root)
            }
            guard !candidates.isEmpty else { return nil }
            let ranked = candidates.sorted { lhs, rhs in
                let lhsKind = checkoutInspector.checkoutKind(lhs.element.root, context.remoteHost)
                let rhsKind = checkoutInspector.checkoutKind(rhs.element.root, context.remoteHost)
                if lhsKind != rhsKind { return lhsKind < rhsKind }
                let lhsResolved = resolvedRoots.contains(lhs.element.root)
                let rhsResolved = resolvedRoots.contains(rhs.element.root)
                if lhsResolved != rhsResolved { return lhsResolved }
                if lhs.element.root.count != rhs.element.root.count {
                    return lhs.element.root.count < rhs.element.root.count
                }
                return lhs.offset < rhs.offset
            }
            return ranked.first?.element
        }

        for res in resolutions where res.state == "resolved" {
            guard let raw = res.boardRoot?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { continue }
            let canonicalRoot: String
            if checkoutInspector.checkoutKind(raw, context.remoteHost) == .gitFileWorktree,
               let primary = checkoutInspector.primaryCheckoutRoot(raw, context.remoteHost) {
                canonicalRoot = primary
            } else {
                canonicalRoot = raw
            }
            guard canonicalRoot != context.boardRoot else { continue }
            let fallbackName = URL(fileURLWithPath: canonicalRoot).lastPathComponent
            let name = Self.nonblank(res.boardName) ?? fallbackName
            return .synthesized(boardID: boardID, name: name, root: canonicalRoot)
        }
        return nil
    }

    func toggleWarPlanTrack(_ id: String) {
        guard !id.isEmpty else { return }
        var next = warPlanSelectedTracks
        if !next.insert(id).inserted {
            next.remove(id)
        }
        warPlanSelectedTracks = next
    }

    func clearWarPlanTracks() {
        warPlanSelectedTracks = []
    }

    func toggleWarPlanCircuit(_ id: String) {
        guard !id.isEmpty else { return }
        var next = warPlanSelectedCircuits
        if !next.insert(id).inserted {
            next.remove(id)
        }
        warPlanSelectedCircuits = next
    }

    func clearWarPlanCircuits() {
        warPlanSelectedCircuits = []
    }

    var warPlanCircuits: [HolyWarPlanCircuit] {
        guard let state else { return [] }
        let items = state.all.isEmpty ? state.allVisibleItems : state.all
        var openByCircuit: [String: Int] = [:]
        var fallbackLabels: [String: String] = [:]
        for item in items where HolyWarPlan.isPlanRow(item) && !HolyWarPlan.isDone(item) {
            guard let id = item.steward?.circuit, !id.isEmpty else { continue }
            openByCircuit[id, default: 0] += 1
            if fallbackLabels[id] == nil, let label = item.steward?.circuitLabel {
                fallbackLabels[id] = label
            }
        }
        var seen: Set<String> = []
        var list: [HolyWarPlanCircuit] = []
        for circuit in state.steward?.circuits ?? [] where seen.insert(circuit.id).inserted {
            let count = openByCircuit[circuit.id] ?? circuit.open
            if count > 0 {
                list.append(.init(id: circuit.id, label: circuit.label, summary: circuit.summary, open: count))
            }
        }
        for (id, count) in openByCircuit where count > 0 && seen.insert(id).inserted {
            list.append(.init(id: id, label: fallbackLabels[id] ?? id, summary: "", open: count))
        }
        return list.sorted { ($1.open, $0.label) < ($0.open, $1.label) }
    }

    var warPlanStewardMissingBlockers: [HolyMannaStewardMissingBlocker] {
        guard let state, let steward = state.steward else { return [] }
        return steward.missingBlockers.filter { entry in
            guard let issue = state.item(id: entry.issueID),
                  let blocker = state.item(id: entry.blockedBy),
                  !HolyWarPlan.isDone(issue),
                  !HolyWarPlan.isDone(blocker) else { return false }
            return !issue.blockedBy.contains(entry.blockedBy)
        }
    }

    var warPlanStewardFindings: [HolyMannaStewardFinding] {
        guard let state, let steward = state.steward else { return [] }
        return steward.findings.filter { finding in
            finding.ids.contains { id in
                guard let item = state.item(id: id) else { return false }
                return !HolyWarPlan.isDone(item)
            }
        }
    }

    /// Standing `blocked_by` edges flagged as `bad_blocker` by Board Steward
    /// (for example, file-collision blockers that `touch_paths` wave packing
    /// now spaces automatically without hard board locks).
    var warPlanStewardBadBlockerEdges: [HolyMannaBlockerEdge] {
        guard let state else { return [] }
        var seen: Set<HolyMannaBlockerEdge> = []
        var edges: [HolyMannaBlockerEdge] = []
        for finding in warPlanStewardFindings where finding.kind == "bad_blocker" {
            let idSet = Set(finding.ids)
            for issueID in finding.ids {
                guard let item = state.item(id: issueID), !HolyWarPlan.isDone(item) else { continue }
                for blockerID in item.blockedBy where idSet.contains(blockerID) {
                    let edge = HolyMannaBlockerEdge(issueID: issueID, blockerID: blockerID)
                    if seen.insert(edge).inserted {
                        edges.append(edge)
                    }
                }
            }
        }
        return edges
    }

    /// A War Plan row's one-click [Block]: Steward's suspected blockers for
    /// that row, written on the row's own board through the standard
    /// confirmation. One suggestion is one `block`; several are one batch.
    func requestSuspectedBlockers(for row: HolyWarPlanRow) {
        let edges = row.suspectedMissingBlockers.map {
            HolyMannaBlockerEdge(issueID: row.item.id, blockerID: $0.blockedBy)
        }
        guard !row.isDone, let first = edges.first else { return }
        let rowContext = row.effectiveContext(fallback: context)
        if edges.count == 1 {
            requestMutation(.block(issueID: first.issueID, blockerID: first.blockerID), in: rowContext)
        } else {
            requestMutation(.applyBlockers(edges), in: rowContext)
        }
    }

    func applyStewardMissingBlockers() {
        let edges = warPlanStewardMissingBlockers.map {
            HolyMannaBlockerEdge(issueID: $0.issueID, blockerID: $0.blockedBy)
        }
        guard !edges.isEmpty else { return }
        requestMutation(.applyBlockers(edges))
    }

    func parkStewardFindingAsDream(_ id: String) {
        guard !isMutating, warPlanStewardFindings.contains(where: {
            $0.kind == "park_as_dream" && $0.ids.contains(id)
        }), let item = state?.item(id: id), item.kind == "item", item.status == "open" else { return }
        requestMutation(.parkAsDream(id))
        confirmPendingMutation()
    }

    func removeStewardBadBlockers(_ edges: [HolyMannaBlockerEdge]? = nil) {
        let target = edges ?? warPlanStewardBadBlockerEdges
        guard !target.isEmpty else { return }
        requestMutation(.removeBlockers(target))
    }

    func selectWarPlanActiveCampaignTracks() {
        let active = warPlanActiveCampaignTracks
        guard !active.isEmpty else { return }
        warPlanSelectedTracks = active
    }

    func toggleWarPlanLinkedBoards() {
        guard !warPlanLinkedBoards.isEmpty else { return }
        warPlanLinkedBoardsOverride = !isWarPlanLinkedBoardsEnabled
    }

    private func syncWarPlanLinkedBoards(forceRefresh: Bool = false) {
        let linked = warPlanLinkedBoards
        var nextStates = linkedBoardStates
        for board in linked {
            let linkedContext = context.selecting(boardRoot: board.root)
            let key = Self.cacheKey(linkedContext)
            if let cached = stateCache[key], nextStates[key] != cached {
                nextStates[key] = cached
            }
        }
        if nextStates != linkedBoardStates {
            linkedBoardStates = nextStates
        }
        guard isWarPlanPresented else { return }
        let expectedRoots = Set([context.boardRoot].compactMap { $0 }
            + (isWarPlanLinkedBoardsEnabled ? linked.map(\.root) : []))
        if stateReadPlanRoots[Self.cacheKey(context)] != expectedRoots {
            requestStateRefresh(force: true)
        }
        guard isWarPlanLinkedBoardsEnabled else { return }
        for board in linked {
            let linkedContext = context.selecting(boardRoot: board.root)
            let key = Self.cacheKey(linkedContext)
            requestStateRefresh(
                for: linkedContext,
                force: forceRefresh || stateCache[key] == nil,
                mode: .full
            )
        }
    }

    /// Names one arrival at a plan: the board and the track scope it is read in.
    /// Nil while the popup is closed or its board has not been read;
    /// unchanged by a refresh, so only an arrival moves the reader's place.
    var warPlanArrival: String? {
        guard isWarPlanPresented, state != nil else { return nil }
        let tracks = warPlanSelectedTracks.sorted().joined(separator: ",")
        let circuits = warPlanSelectedCircuits.sorted().joined(separator: ",")
        return circuits.isEmpty
            ? "\(Self.cacheKey(context)):\(tracks)"
            : "\(Self.cacheKey(context)):\(tracks):\(circuits)"
    }

    /// What a ticket with no dispatch block starts with: the worker
    /// pickers' saved choice.
    var pickerDefaultProfile: HolyMannaWorkerProfile { savedWorkerProfile }

    /// The staffing the pickers are showing in place of the saved choice,
    /// for the line under them that says where their values came from.
    var snappedStaffing: HolyWarPlanStaffing? {
        guard snappedDispatchKey != nil else { return nil }
        return HolyWarPlanStaffing(dispatch: selectedItem?.staffedDispatch)
    }

    /// True while the board is being re-read on the visible cadence and its
    /// last read landed: the topbar's lit mark.
    var isLive: Bool {
        liveTask != nil && state != nil && boardFailure == nil
    }

    /// Badge-worthy board asks only. A ready backlog remains visible in the
    /// inbox without turning routine availability into alarm noise.
    var humanAttentionAskCount: Int {
        state?.humanAttentionAskCount ?? 0
    }

    var isCoordinationLoaded: Bool {
        coordinationLoadedKeys.contains(Self.cacheKey(context))
            || (state?.hasNonEmptyCoordination == true)
    }

    var humanAttentionPeerIDs: [String] {
        state?.peers.compactMap { peer in
            (peer.attention == "needs-user" || peer.attention == "failed") ? peer.agentID : nil
        } ?? []
    }

    // MARK: Presentation lifecycle

    /// The Board door: ⌘B, View ▸ Board Mode, the roster's Board button.
    func present(context: HolyMannaBoardContext) {
        presentFace(context: context)
    }

    private func presentFace(context: HolyMannaBoardContext) {
        // A sheet a terminal link opened belongs to the terminal.
        if warPlanPreflight?.lookup != nil { cancelWaveLaunch() }
        isPresented = true
        surface = context.boardRoot == nil ? .estate : .board
        prepare(context: context)
        // A board the War Plan popup kept current was read fast, without
        // its coordination. The Board reads that part now.
        if state != nil {
            scheduleCoordinationHydrationIfNeeded(for: self.context, key: Self.cacheKey(self.context))
        }
        loadSelectedDigest()
        mutationMessage = nil
        mutationFailure = nil
        if surface == .estate {
            requestEstateRefresh(force: estate == nil)
        }
        startLiveRefresh()
    }

    func prepare(context: HolyMannaBoardContext) {
        let priorRoot = self.context.boardRoot
        let contextChanged = self.context != context
        if contextChanged {
            cancelItemLink()
            linkedItemID = nil
        }
        self.context = context
        if contextChanged {
            clearAnswer()
            pendingDispatch = nil
            cancelWaveLaunch()
            dispatchNotice = nil
            linkedBoardStates = [:]
            if priorRoot != nil {
                warPlanSelectedTracks = []
                warPlanSelectedCircuits = []
                warPlanLinkedBoardsOverride = nil
            }
            // A different root is a different board: show what was last
            // read for it, at once, and never the old board's rows under
            // the new board's name.
            state = stateCache[Self.cacheKey(context)]
            boardFailure = nil
            selectedPeerID = nil
            selectedItemID = nil
            digestText = nil
            digestFailure = nil
            lastRefreshedAt = stateRefreshedAt[Self.cacheKey(context)]
            if let state {
                selectedItemID = Self.defaultSelection(in: state)
            }
            // A session chosen while the board is on screen is a request
            // for that session's board; the estate returns only if it has none.
            if isPresented {
                surface = context.boardRoot == nil ? .estate : .board
                loadSelectedDigest()
            }
        }
        requestStateRefresh(force: state == nil)
        loadActorID()
    }

    func toggle(context: HolyMannaBoardContext) {
        if isPresented {
            dismiss()
        } else {
            present(context: context)
        }
    }

    // MARK: War Plan presentation

    /// The War Plan door: bare ⌘W, View ▸ War Plan, and the Board's launch
    /// control. It opens the popup over whatever the workspace is showing
    /// and closes it when it is up. Nothing underneath changes mode.
    func toggleWarPlan(context focused: HolyMannaBoardContext) {
        if isWarPlanPresented {
            dismissWarPlan()
        } else {
            presentWarPlan(context: focused)
        }
    }

    /// The plan of the board the Board face is on, when that face is up;
    /// otherwise of the focused session's board. With no board to layer,
    /// the popup opens on the list of boards to choose from.
    func presentWarPlan(context focused: HolyMannaBoardContext) {
        guard !isWarPlanPresented else { return }
        if warPlanPreflight?.lookup != nil { cancelWaveLaunch() }
        // Up first: the read asked for below is then the popup's own, and
        // takes the fast path when the Board is not presented.
        isWarPlanPresented = true
        if isPresented {
            requestStateRefresh()
        } else {
            prepare(context: focused)
        }
        syncWarPlanLinkedBoards()
        if context.boardRoot == nil || state == nil {
            requestEstateRefresh(force: estate == nil)
        }
        startLiveRefresh()
    }

    func dismissWarPlan() {
        guard isWarPlanPresented else { return }
        pendingMutation = nil
        isWarPlanPresented = false
        isWarPlanSearchFocused = false
        cancelWaveLaunch()
        if !isPresented {
            liveTask?.cancel()
            liveTask = nil
        }
    }

    /// The popup's board switcher: read another registered board's plan.
    /// The Board face, when it is up underneath, follows to the same board.
    func selectWarPlanBoard(_ board: HolyMannaEstateBoard) {
        guard board.exists else { return }
        cancelWaveLaunch()
        selectEstateBoard(board)
        warPlanSelectedTracks = []
        warPlanSelectedCircuits = []
        warPlanLinkedBoardsOverride = nil
    }

    func requestWarPlanSearchFocus() {
        warPlanSearchFocusRequest += 1
    }

    /// Escape while the popup's search field has focus clears the search
    /// instead of closing the popup. Returns true when it consumed the key.
    func consumeWarPlanEscape() -> Bool {
        guard isWarPlanSearchFocused else { return false }
        warPlanSearch = ""
        isWarPlanSearchFocused = false
        return true
    }

    func dismiss() {
        cancelItemLink()
        linkedItemID = nil
        isPresented = false
        clearAnswer()
        pendingDispatch = nil
        pendingMutation = nil
        coordinationHydrationTask?.cancel()
        coordinationHydrationTask = nil
        // The popup keeps the board current while it is up.
        if !isWarPlanPresented {
            liveTask?.cancel()
            liveTask = nil
        }
    }

    /// The crumb's "estate": the table of every board, the board kept warm.
    func showEstate() {
        cancelItemLink()
        surface = .estate
        selectedSheet = .board
        lastRefreshedAt = estateRefreshedAt
        requestEstateRefresh(force: estate == nil)
    }

    func selectSheet(_ sheet: HolyMannaBoardSheet) {
        cancelItemLink()
        selectedSheet = sheet
        if sheet == .coordination, !isCoordinationLoaded {
            coordinationHydrationTask?.cancel()
            coordinationHydrationTask = nil
            requestStateRefresh(for: context, force: true, mode: .full)
        }
    }

    func selectFilter(_ filter: HolyMannaBoardFilter) {
        cancelItemLink()
        boardFilter = filter
    }

    func selectItem(_ id: String?) {
        cancelItemLink()
        linkedItemID = nil
        selectedItemID = id
        if id != nil {
            selectedPeerID = nil
        }
        loadSelectedDigest()
    }

    func selectPeer(_ id: String?) {
        cancelItemLink()
        linkedItemID = nil
        selectedPeerID = id
        if id != nil {
            selectedItemID = nil
            isDigestLoading = false
        }
    }

    /// Follow an inbox row to what it is about.
    func follow(_ target: HolyMannaAsk.Target) {
        switch target {
        case let .item(id):
            selectedSheet = .board
            selectItem(id)
        case let .peer(id):
            selectedSheet = .coordination
            selectPeer(id)
        case let .sheet(sheet):
            selectedSheet = sheet
        }
    }

    func selectEstateBoard(_ board: HolyMannaEstateBoard) {
        guard board.exists else { return }
        cancelItemLink()
        // The board was chosen by hand: the search's question is answered.
        linkNotice = nil
        linkAllowsSelection = true
        let next = context.selecting(boardRoot: board.root)
        if next != context {
            clearAnswer()
            pendingDispatch = nil
            dispatchNotice = nil
            context = next
            state = stateCache[Self.cacheKey(next)]
            boardFailure = nil
            selectedPeerID = nil
            selectedItemID = state.flatMap { payload in
                if let linkedItemID { return payload.item(id: linkedItemID)?.id }
                return Self.defaultSelection(in: payload)
            }
            digestText = nil
            digestFailure = nil
        }
        surface = .board
        selectedSheet = .board
        lastRefreshedAt = stateRefreshedAt[Self.cacheKey(context)]
        loadSelectedDigest()
        requestStateRefresh(force: state == nil)
    }

    // MARK: Keys

    /// Navigation only. The shipped Claim & build button owns confirmation and
    /// dispatch; reading scrollback must never request a mutation or a worker.
    ///
    /// Locate on the originating host before presenting any board. Neither a
    /// cached origin nor an estate read belongs on the click-to-item path.
    func openItemLink(_ id: String, from origin: HolyMannaBoardContext) {
        guard HolyMannaLink.isIdentifier(id) else { return }
        cancelItemLink()
        coordinationHydrationTask?.cancel()
        coordinationHydrationTask = nil
        liveTask?.cancel()
        liveTask = nil
        context = .init(boardRoot: nil, remoteHost: origin.remoteHost)
        state = nil
        boardFailure = nil
        isRefreshing = false
        lastRefreshedAt = nil
        digestText = nil
        digestFailure = nil
        isDigestLoading = false
        isPresented = true
        surface = .board
        clearAnswer()
        selectedSheet = .board
        boardFilter = .all
        trackFilter = nil
        grep = id
        linkedItemID = id
        linkAllowsSelection = false
        selectedItemID = nil
        selectedPeerID = nil
        pendingMutation = nil
        pendingDispatch = nil
        let since = Date.now
        showLinkSearch("Finding \(id) on \(origin.remoteHost ?? "this Mac")…", since: since)
        isResolvingItemLink = true
        requestGrepFocus()
        let generation = itemLinkGeneration
        itemLinkTask = Task { [weak self, client] in
            do {
                let result = try await HolyMannaBoardLinkResolver(client: client).resolve(id, from: origin)
                guard let self, self.itemLinkGeneration == generation, self.isPresented else { return }
                self.itemLinkResolution = result
                if result.matches.count == 1, let match = result.matches.first {
                    await self.openLocatedBoard(match, id: id, generation: generation, since: since)
                } else {
                    self.linkChoices = result.matches
                    let answer = result.matches.isEmpty
                        ? "No item \(id) was found among the readable boards on \(origin.remoteHost ?? "this Mac") (\(result.examined) checked)."
                        : "\(id) exists on several boards. Choose its board:"
                    self.endItemLinkWithoutDestination(self.withLinkWarning(answer), since: since)
                }
            } catch {
                guard let self, self.itemLinkGeneration == generation, self.isPresented else { return }
                self.endItemLinkWithoutDestination("Could not locate \(id): \(error.localizedDescription)", since: since)
            }
        }
    }

    // MARK: Terminal links

    /// A Command-click on an item id in a terminal. With neither the Board
    /// nor War Plan up, it stays over the terminal: War Plan's Claim & build
    /// sheet opens at once, finds the item's board on the click's host, and
    /// then holds the item's row, or says in the board's words why no worker
    /// can start for it. Nothing here presents the Board or the popup; the
    /// sheet's "Open in Board" is the way there. With either face up, the
    /// link navigates that face as it always has.
    func inspectItemLink(_ id: String, from origin: HolyMannaBoardContext) {
        guard HolyMannaLink.isIdentifier(id) else { return }
        guard !isPresented, !isWarPlanPresented else {
            openItemLink(id, from: origin)
            return
        }
        reconcileWorkerSessions()
        cancelWaveLaunch()
        let sheet = HolyWarPlanPreflight(
            scope: .item(id),
            context: origin,
            rows: [],
            lookup: .init(itemID: id, origin: origin),
            linkedRoots: []
        )
        warPlanPreflight = sheet
        let sheetID = sheet.id
        itemLookupTask = Task { [weak self, client] in
            do {
                let result = try await HolyMannaBoardLinkResolver(client: client).resolve(id, from: origin)
                guard let self, self.warPlanPreflight?.id == sheetID else { return }
                self.updateLookup(sheetID) { $0.warning = result.warning }
                // The click's own board wins when it is one of several.
                let chosen = result.matches.count == 1
                    ? result.matches.first
                    : result.matches.first { $0.root == origin.boardRoot }
                if let chosen {
                    await self.readLookupBoard(chosen, sheetID: sheetID)
                } else if result.matches.isEmpty {
                    let answer = "No item \(id) was found among the readable boards on "
                        + "\(origin.remoteHost ?? "this Mac") (\(result.examined) checked)."
                    self.updateLookup(sheetID) { $0.stage = .failed(answer) }
                } else {
                    self.updateLookup(sheetID) { $0.stage = .choosing(result.matches) }
                }
            } catch {
                guard let self, !Task.isCancelled, self.warPlanPreflight?.id == sheetID else { return }
                self.updateLookup(sheetID) { $0.stage = .failed("Could not locate \(id): \(error.localizedDescription)") }
            }
        }
    }

    /// The sheet's answer when several boards hold the id.
    func chooseLookupBoard(_ board: HolyMannaLocatedBoard) {
        guard let sheet = warPlanPreflight, let lookup = sheet.lookup,
              lookup.choices.contains(board) else { return }
        let sheetID = sheet.id
        itemLookupTask = Task { [weak self] in
            await self?.readLookupBoard(board, sheetID: sheetID)
        }
    }

    /// Read the owning board in full, the read War Plan's own launch check
    /// makes, and put the item's row on the sheet or its refusal beside it.
    /// The read is kept like any other, so the Board opens on it at once;
    /// the board the Board and the popup are focused on does not move.
    private func readLookupBoard(_ board: HolyMannaLocatedBoard, sheetID: UUID) async {
        guard let lookup = warPlanPreflight?.lookup, warPlanPreflight?.id == sheetID else { return }
        let id = lookup.itemID
        let target = lookup.origin.selecting(boardRoot: board.root)
        updateLookup(sheetID) { lookup in
            lookup.board = board
            lookup.stage = .reading
        }
        do {
            let payload = try await client.state(for: target, mode: .full)
            guard warPlanPreflight?.id == sheetID else { return }
            guard payload.root == board.root, let item = payload.item(id: id) else {
                throw HolyMannaAskError.unavailable("The located board no longer contains \(id). Follow the link again.")
            }
            applyState(.success(payload), for: target, key: Self.cacheKey(target), mode: .full)
            let plan = HolyWarPlan.build(primary: .init(context: target, state: payload))
            let row = plan.row(id: id)
            let refusal = lookupRefusal(item: item, row: row, context: target)
            let saved = savedWorkerProfile
            updatePreflight(sheetID) { sheet in
                sheet.context = target
                sheet.lookup?.item = item
                sheet.lookup?.refusal = refusal
                sheet.lookup?.stage = .found
                if refusal == nil, let row {
                    sheet.rows = [HolyWarPlanPreflightRow(row: row, saved: saved, fallbackContext: target)]
                    sheet.openBefore = row.wave.map { plan.openRows(before: $0) } ?? 0
                }
            }
            if let launchRow = warPlanPreflight?.rows.first {
                // Warm executable discovery while the sheet is on screen.
                Task { [workerExecutableResolver] in
                    _ = try? await workerExecutableResolver.binaryPath(
                        runtime: launchRow.runtime, remoteHost: launchRow.context.remoteHost
                    )
                }
            }
        } catch {
            guard !Task.isCancelled, warPlanPreflight?.id == sheetID else { return }
            updateLookup(sheetID) { $0.stage = .failed("Could not open \(board.name): \(error.localizedDescription)") }
        }
    }

    /// Why the sheet cannot start a worker for the item: the board's own
    /// words first, then the plan's, then this window's. Nil when it can.
    private func lookupRefusal(
        item: HolyMannaBoardItem,
        row: HolyWarPlanRow?,
        context target: HolyMannaBoardContext
    ) -> String? {
        if let reason = HolyMannaWorkerDispatch.refusal(for: item, context: target) { return reason }
        guard let row else {
            return "War Plan launches items; \(item.id) is a \(item.kind). Open it in Board to claim and build it."
        }
        guard row.actor.launchesWorker else {
            return "\(item.id) is \(row.actor.gateLabel ?? "not a builder row"): no worker is opened for it from the plan."
        }
        if let reason = HolyWarPlan.individualLaunchRefusal(for: row, context: target) { return reason }
        return workerRefusal(for: row)
    }

    private func updateLookup(_ sheetID: UUID, _ change: (inout HolyWarPlanItemLookup) -> Void) {
        updatePreflight(sheetID) { sheet in
            guard var lookup = sheet.lookup else { return }
            change(&lookup)
            sheet.lookup = lookup
        }
    }

    /// The sheet's "Open in Board": the sheet and the popup close, and the
    /// Board opens on the item's own board, searched to its id, with the
    /// item selected whatever its state.
    func openPreflightItemInBoard() {
        guard let target = warPlanPreflight?.boardTarget else { return }
        cancelWaveLaunch()
        dismissWarPlan()
        boardDoorOpening()
        presentFace(context: target.context)
        selectedSheet = .board
        trackFilter = nil
        boardFilter = .all
        grep = target.itemID
        selectItem(target.itemID)
    }

    func selectItemLinkBoard(_ board: HolyMannaLocatedBoard) {
        guard let id = linkedItemID, linkChoices.contains(board), !isResolvingItemLink else { return }
        let generation = itemLinkGeneration
        let since = linkNotice?.since ?? Date.now
        linkChoices = []
        isResolvingItemLink = true
        itemLinkTask = Task { [weak self] in
            await self?.openLocatedBoard(board, id: id, generation: generation, since: since)
        }
    }

    private func openLocatedBoard(_ board: HolyMannaLocatedBoard, id: String, generation: UUID, since: Date) async {
        let target = context.selecting(boardRoot: board.root)
        let key = Self.cacheKey(target)
        context = target
        selectedItemID = id
        if let cached = stateCache[key], cached.root == board.root, let cachedItem = cached.item(id: id) {
            state = cached
            boardFailure = nil
            lastRefreshedAt = stateRefreshedAt[key]
            linkAllowsSelection = true
            boardFilter = cachedItem.effective == "done" ? .done : .all
            linkDestination = nil
            loadSelectedDigest()
        } else {
            linkDestination = board
        }
        showLinkSearch(withLinkWarning("Opening \(board.name) · \(id)…"), since: since)
        isRefreshing = true
        do {
            let payload = try await client.state(for: target, mode: .fast)
            guard itemLinkGeneration == generation, isPresented else { return }
            guard payload.root == board.root, let item = payload.item(id: id) else {
                linkDestination = nil
                state = nil
                linkAllowsSelection = false
                throw HolyMannaAskError.unavailable("The located board no longer contains \(id). Follow the link again.")
            }
            isResolvingItemLink = false
            isRefreshing = false
            linkAllowsSelection = true
            selectedItemID = id
            boardFilter = item.effective == "done" ? .done : .all
            applyState(.success(payload), for: target, key: key, mode: .fast)
            linkDestination = nil
            dispatchNotice = itemLinkResolution?.warning
            linkNotice = itemLinkResolution?.warning.map { .init(text: $0, isSearching: false, since: since) }
            loadActorID()
            startLiveRefresh()
        } catch {
            guard itemLinkGeneration == generation, isPresented else { return }
            isRefreshing = false
            if linkAllowsSelection {
                state = nil
                linkAllowsSelection = false
            }
            endItemLinkWithoutDestination(withLinkWarning("Could not open \(board.name): \(error.localizedDescription)"), since: since)
        }
    }

    private func withLinkWarning(_ text: String) -> String {
        text + (itemLinkResolution?.warning.map { " " + $0 } ?? "")
    }

    private func cancelItemLink() {
        itemLinkTask?.cancel()
        itemLinkTask = nil
        itemLinkGeneration = UUID()
        linkChoices = []
        linkDestination = nil
        itemLinkResolution = nil
        if let notice = linkNotice, notice.isSearching {
            if dispatchNotice == notice.text { dispatchNotice = nil }
            linkNotice = nil
        }
        isResolvingItemLink = false
    }

    private func showLinkSearch(_ text: String, since: Date) {
        dispatchNotice = text
        linkNotice = .init(text: text, isSearching: true, since: since)
    }

    private func endItemLinkWithoutDestination(_ notice: String, since: Date) {
        isResolvingItemLink = false
        selectedItemID = nil
        dispatchNotice = notice
        linkNotice = .init(text: notice, isSearching: false, since: since)
        showToast(notice)
        requestGrepFocus()
    }

    func requestGrepFocus() {
        grepFocusRequest += 1
    }

    /// Escape while the grep field has focus clears the filter instead of
    /// leaving the board. Returns true when it consumed the key.
    func consumeEscape() -> Bool {
        guard isGrepFocused else { return false }
        grep = ""
        isGrepFocused = false
        return true
    }

    // MARK: Read-only questions and worker dispatch

    func clearAnswer() {
        askGeneration = UUID()
        askTask?.cancel()
        askDeadline?.cancel()
        askTask = nil
        askDeadline = nil
        answer = nil
        askFailure = nil
        isAsking = false
        askingHash = nil
    }

    /// Only Enter calls this. Editing grep never invokes a model.
    func submitQuestion() {
        clearAnswer()
        guard let state, boardFailure == nil, surface == .board else {
            askFailure = .unavailable("Read a board before asking a question.")
            return
        }
        let request: HolyMannaBoardQuestion
        do {
            request = try HolyMannaBoardQuestion(question: grep, state: state, context: context,
                                                selection: deepIntelligence)
        } catch {
            askFailure = .unavailable(error.localizedDescription)
            return
        }
        guard !request.question.isEmpty else { return }
        selectedSheet = .board
        isAsking = true
        askingHash = request.contentHash
        let generation = askGeneration
        askDeadline = Task { [weak self, askTimeout] in
            do { try await Task.sleep(for: askTimeout) } catch { return }
            guard let self, self.askGeneration == generation, self.isAsking else { return }
            self.clearAnswer()
            self.askFailure = .timedOut
        }
        askTask = Task { [weak self, asker] in
            do {
                let result = try await asker.answer(request)
                guard let self, self.askGeneration == generation else { return }
                self.askDeadline?.cancel()
                self.answer = result
                self.isAsking = false
                self.askingHash = nil
            } catch {
                guard let self, self.askGeneration == generation else { return }
                self.askDeadline?.cancel()
                self.isAsking = false
                self.askingHash = nil
                if case HolyMannaBoardClientError.timedOut = error {
                    self.askFailure = .timedOut
                } else if (error as NSError).code == NSURLErrorTimedOut {
                    self.askFailure = .timedOut
                } else {
                    self.askFailure = error as? HolyMannaAskError ?? .unavailable(error.localizedDescription)
                }
            }
        }
    }

    func state(for targetContext: HolyMannaBoardContext) -> HolyMannaStatePayload? {
        if targetContext == context { return state }
        let key = Self.cacheKey(targetContext)
        return linkedBoardStates[key] ?? stateCache[key]
    }

    func boardFailure(for targetContext: HolyMannaBoardContext) -> String? {
        if targetContext == context { return boardFailure }
        return linkedBoardFailures[Self.cacheKey(targetContext)]
    }

    func workerRefusal(for item: HolyMannaBoardItem, in targetContext: HolyMannaBoardContext? = nil) -> String? {
        let resolved = targetContext ?? context
        if let reason = HolyMannaWorkerDispatch.refusal(for: item, context: resolved) { return reason }
        if let runtime = dispatchingRuntime(for: item.id, in: resolved) { return "Launching \(runtime.rawValue) worker…" }
        if dispatchFeedback(for: item.id, in: resolved)?.isWaiting == true { return "Dispatched; waiting for the worker's claim." }
        if dispatchFeedback(for: item.id, in: resolved)?.runtime == .antigravity {
            return "The Antigravity launch is unresolved. Open the existing worker and reconcile its outcome before starting another."
        }
        if workerLauncher == nil { return "Worker launching is unavailable in this window." }
        if boardFailure(for: resolved) != nil { return "Refresh the board before starting a worker." }
        return nil
    }

    func workerRefusal(for row: HolyWarPlanRow) -> String? {
        if let crossBoard = row.crossBoardRefusal { return crossBoard }
        return workerRefusal(for: row.item, in: row.effectiveContext(fallback: context))
    }

    func dispatchingRuntime(for itemID: String, in targetContext: HolyMannaBoardContext? = nil) -> HolySessionRuntime? {
        dispatchingItems[Self.cacheKey(targetContext ?? context)]?[itemID]
    }

    func isDispatchingItem(_ itemID: String, in targetContext: HolyMannaBoardContext? = nil) -> Bool {
        dispatchingRuntime(for: itemID, in: targetContext) != nil
    }

    func requestWorker(_ item: HolyMannaBoardItem) {
        reconcileWorkerSessions()
        if let reason = workerRefusal(for: item) { dispatchNotice = reason; return }
        // The pickers follow the selection. A row launched from its own
        // button becomes the selection first, so the profile confirmed is
        // that row's staffing and never the staffing of the row beside it.
        if selectedItemID != item.id { selectItem(item.id) }
        let profile = HolyMannaWorkerProfile(runtime: workerRuntime, model: workerModel, level: workerLevel)
        let requestContext = context
        pendingDispatch = .init(item: item, context: requestContext, profile: profile,
                                defaultIsolation: state?.staffing?.defaults?.isolation)
        dispatchNotice = nil
        // Warm executable discovery while the confirmation alert is on screen.
        Task { [workerExecutableResolver] in
            _ = try? await workerExecutableResolver.binaryPath(
                runtime: profile.runtime,
                remoteHost: requestContext.remoteHost
            )
        }
    }

    func confirmWorker() {
        guard let request = pendingDispatch, let workerLauncher else { return }
        pendingDispatch = nil
        let key = Self.cacheKey(request.context)
        guard dispatchingItems[key]?[request.item.id] == nil else { return }
        dispatchingItems[key, default: [:]][request.item.id] = request.profile.runtime
        isDispatching = true
        if context == request.context {
            dispatchNotice = nil
        }
        showToast("Launching \(request.profile.runtime.rawValue) worker for \(request.item.id)…")
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.dispatchingItems[key]?[request.item.id] = nil
                if self.dispatchingItems[key]?.isEmpty == true {
                    self.dispatchingItems[key] = nil
                }
                self.isDispatching = !self.dispatchingItems.values.allSatisfy(\.isEmpty)
            }
            do {
                async let resolvedExecutable = self.workerExecutableResolver.binaryPath(
                    runtime: request.profile.runtime, remoteHost: request.context.remoteHost
                )
                // A confirmation is permission for this exact item/handoff, not a
                // stale claim. Read canonical state again; never mutate it here.
                // Confirmed launches capture `request.context` so leaving the board
                // or switching sessions never drops an already-confirmed worker.
                async let resolvedState = self.client.state(for: request.context, mode: .fast)
                _ = try await resolvedExecutable
                let fresh = try await resolvedState
                let (item, launch) = try await self.verifiedLaunch(
                    request, fresh: fresh
                )
                let sessionID = try await self.launchPreparedWorker(launch, request: request, launcher: workerLauncher)
                if self.context == request.context {
                    self.dispatchNotice = nil
                }
                self.trackWorker(sessionID, itemID: item.id, context: request.context, runtime: request.profile.runtime)
                self.showToast("Worker opened for \(item.id) · waiting for claim.")
            } catch {
                let failureMessage = "Worker not started: \(error.localizedDescription)"
                if self.context == request.context {
                    self.dispatchNotice = failureMessage
                }
                self.showToast(failureMessage)
            }
        }
    }

    /// Everything between a confirmation and a spawn, checked against the
    /// canonical state just read. Claim & build and Launch Wave both end
    /// here, so a wave is these checks once per row and never a looser path.
    private func verifiedLaunch(
        _ request: HolyMannaWorkerDispatch,
        fresh: HolyMannaStatePayload
    ) async throws -> (item: HolyMannaBoardItem, launch: HolySessionLaunchSpec) {
        guard fresh.root == request.context.boardRoot,
              let item = fresh.item(id: request.item.id) else {
            throw HolyMannaAskError.unavailable("The \(request.item.kind) is no longer on this board.")
        }
        if let reason = HolyMannaWorkerDispatch.refusal(for: item, context: request.context) {
            throw HolyMannaAskError.unavailable(reason)
        }
        guard item.prompt == request.item.prompt, item.handoffDigest == request.item.handoffDigest else {
            throw HolyMannaAskError.unavailable("The handoff changed. Refresh and confirm the new work order.")
        }
        // The worker opens in the root canonical state just named, and
        // only if that directory is on the execution host.
        try await workerDirectoryProbe.requireDirectory(
            fresh.root, remoteHost: request.context.remoteHost
        )
        let resolved = HolyMannaWorkerDispatch(item: item, context: request.context, profile: request.profile,
                                               defaultIsolation: fresh.staffing?.defaults?.isolation)
        let plan = try await workerPlanner.plan(resolved)
        var launch = try resolved.launchSpec(plan: plan)
        if launch.parentLead == nil,
           let parentLead = parentLeadResolver(item.responsibility?.leadSession, request.context) {
            launch.parentLead = parentLead
            launch.parentLeadUpdatedAtMilliseconds = HolyTmuxSessionMetadataClock.next(after: nil)
        }
        if launch.runtime == .antigravity {
            try await HolyAntigravityLaunch.requireReady(command: launch.command ?? "agy",
                directory: fresh.root, remoteHost: request.context.remoteHost,
                socketName: launch.tmux?.socketName)
        }
        return (item, launch)
    }

    /// Runs only after the whole wave passes preflight. Rollback is restricted
    /// to this attempt's newly created, still unchanged and unoccupied checkout.
    private func launchPreparedWorker(
        _ launch: HolySessionLaunchSpec, request: HolyMannaWorkerDispatch,
        launcher: @MainActor (HolySessionLaunchSpec) throws -> UUID
    ) async throws -> UUID {
        guard let root = request.context.boardRoot, launch.workingDirectory != root else { return try launcher(launch) }
        let token = UUID().uuidString.lowercased()
        let receipt = try await workerWorktrees.run("prepare", root, request.item.id, request.context.remoteHost, token)
        do {
            guard receipt["path"] == launch.workingDirectory,
                  receipt["zpc_store"] == root + "/.zpc" else {
                throw HolyMannaAskError.unavailable("Worktree provisioner returned a different checkout or memory binding.")
            }
            return try launcher(launch)
        } catch {
            if receipt["created"] == "true" {
                do {
                    _ = try await workerWorktrees.run("rollback", root, request.item.id, request.context.remoteHost, token)
                } catch let rollbackError {
                    throw HolyMannaAskError.unavailable("\(error.localizedDescription) Cleanup also failed: \(rollbackError.localizedDescription)")
                }
            }
            throw error
        }
    }

    // MARK: Worker pickers and the ticket's own staffing

    /// A ticket that carries a dispatch block sets the pickers to the lab,
    /// model and level the core resolved for it, so the launch is staffed
    /// by the plan and not by whatever was picked last. A ticket that
    /// carries none leaves the pickers on the user's saved choice. A change
    /// made over a ticket's staffing lasts until the selection moves or the
    /// ticket's staffing changes, and is never saved.
    private func syncWorkerPickersToSelection() {
        guard let item = selectedItem,
              let staffing = HolyWarPlanStaffing(dispatch: item.staffedDispatch) else {
            guard snappedDispatchKey != nil else { return }
            snappedDispatchKey = nil
            applyWorkerProfile(savedWorkerProfile)
            return
        }
        let key = "\(Self.cacheKey(context)):\(item.id):\(staffing.signature)"
        guard key != snappedDispatchKey else { return }
        snappedDispatchKey = key
        applyWorkerProfile(staffing.profile)
    }

    private func applyWorkerProfile(_ profile: HolyMannaWorkerProfile) {
        isApplyingWorkerProfile = true
        defer { isApplyingWorkerProfile = false }
        workerRuntime = profile.runtime
        workerModel = profile.model
        workerLevel = profile.level
    }

    /// The pickers' saved choice, read where the pickers save it.
    private var savedWorkerProfile: HolyMannaWorkerProfile {
        let runtime = HolySessionRuntime(
            rawValue: workerDefaults.string(forKey: "holy.board.worker.runtime") ?? "codex"
        ) ?? .codex
        return savedWorkerProfile(for: runtime)
    }

    private func savedWorkerProfile(for runtime: HolySessionRuntime) -> HolyMannaWorkerProfile {
        .init(
            runtime: runtime,
            model: workerDefaults.string(forKey: "holy.board.worker.\(runtime.rawValue).model") ?? "",
            level: Self.savedWorkerLevel(for: runtime, defaults: workerDefaults)
        )
    }

    // MARK: Launch Wave

    /// Open the pre-flight for a wave: its unlocked builder rows, each
    /// staffed from its ticket, or from the pickers' saved choice when the
    /// ticket carries no dispatch block. Reviewer and owner rows are left
    /// out. Nothing is launched until the sheet is confirmed.
    func requestWaveLaunch(_ wave: HolyWarPlanWave) {
        reconcileWorkerSessions()
        guard let number = wave.number else { return }
        let requestContext = context
        let candidates = HolyWarPlan.launchableRows(in: wave, context: requestContext)
        openPreflight(
            scope: .wave(number),
            sheetContext: requestContext,
            candidates: candidates,
            skipped: HolyWarPlan.skippedRows(in: wave, context: requestContext),
            openBefore: warPlan.openRows(before: number),
            emptyNotice: "Wave \(number) has no unlocked builder rows to launch."
        )
    }

    /// A row's own Claim & build, from the plan: the same pre-flight, one
    /// row long. The popup has no inspector, so the sheet is where that
    /// row's lab, model and level are seen and changed before it starts.
    func requestRowLaunch(_ row: HolyWarPlanRow) {
        reconcileWorkerSessions()
        guard row.actor.launchesWorker else {
            let notice = "\(row.id) is \(row.actor.gateLabel ?? "not a builder row"): no worker is opened for it from the plan."
            dispatchNotice = notice
            showToast(notice)
            return
        }
        let rowContext = row.effectiveContext(fallback: context)
        if let reason = HolyWarPlan.individualLaunchRefusal(for: row, context: context) {
            dispatchNotice = reason
            showToast(reason)
            return
        }
        openPreflight(
            scope: .item(row.item.id),
            sheetContext: rowContext,
            candidates: [row],
            skipped: [],
            openBefore: row.wave.map { warPlan.openRows(before: $0) } ?? 0,
            emptyNotice: "\(row.id) cannot be launched right now."
        )
    }

    private func openPreflight(
        scope: HolyWarPlanPreflight.Scope,
        sheetContext: HolyMannaBoardContext,
        candidates: [HolyWarPlanRow],
        skipped: [String],
        openBefore: Int,
        emptyNotice: String
    ) {
        let fallbackContext = context
        let refusals = candidates.compactMap { workerRefusal(for: $0) }
        let saved = savedWorkerProfile
        let rows = candidates
            .filter { workerRefusal(for: $0) == nil }
            .map { HolyWarPlanPreflightRow(row: $0, saved: saved, fallbackContext: fallbackContext) }
        guard !rows.isEmpty else {
            let notice = refusals.first ?? emptyNotice
            dispatchNotice = notice
            showToast(notice)
            return
        }
        dispatchNotice = nil
        warPlanPreflight = .init(
            scope: scope,
            context: sheetContext,
            rows: rows,
            skipped: skipped,
            openBefore: openBefore
        )
        // Warm executable discovery while the sheet is on screen.
        for row in rows {
            Task { [workerExecutableResolver] in
                _ = try? await workerExecutableResolver.binaryPath(
                    runtime: row.runtime, remoteHost: row.context.remoteHost
                )
            }
        }
    }

    func cancelWaveLaunch() {
        itemLookupTask?.cancel()
        itemLookupTask = nil
        warPlanPreflight = nil
    }

    func setPreflightIncluded(_ id: String, _ included: Bool) {
        editPreflightRow(id) { $0.included = included }
    }

    /// Every row that has not been launched, in or out at once.
    func setPreflightAllIncluded(_ included: Bool) {
        for id in warPlanPreflight?.rows.map(\.id) ?? [] {
            setPreflightIncluded(id, included)
        }
    }

    /// A row moved to another lab takes that lab's model: the ticket's own
    /// when it returns to the planned lab, the staffing policy's for a
    /// staffed ticket, the pickers' saved model otherwise.
    func setPreflightRuntime(_ id: String, _ runtime: HolySessionRuntime) {
        let rowContext = warPlanPreflight?.rows.first(where: { $0.id == id })?.context
        let policy = rowContext.flatMap { state(for: $0)?.staffing } ?? state?.staffing
        let saved = savedWorkerProfile(for: runtime)
        editPreflightRow(id) { $0.setRuntime(runtime, policy: policy, saved: saved) }
    }

    func setPreflightModel(_ id: String, _ model: String) {
        editPreflightRow(id) { $0.model = model }
    }

    func setPreflightLevel(_ id: String, _ level: HolyMannaWorkerLevel) {
        editPreflightRow(id) {
            $0.level = level.clamped(for: $0.runtime)
            $0.levelEdited = true
        }
    }

    private func editPreflightRow(_ id: String, _ change: (inout HolyWarPlanPreflightRow) -> Void) {
        guard var preflight = warPlanPreflight, preflight.phase == .editing,
              let index = preflight.rows.firstIndex(where: { $0.id == id || $0.item.id == id }),
              preflight.rows[index].readiness != .launched else { return }
        change(&preflight.rows[index])
        // An edited row has not passed the check it last showed.
        preflight.rows[index].readiness = .unchecked
        preflight.notice = nil
        warPlanPreflight = preflight
    }

    private func updatePreflight(_ id: UUID, _ change: (inout HolyWarPlanPreflight) -> Void) {
        guard var preflight = warPlanPreflight, preflight.id == id else { return }
        change(&preflight)
        warPlanPreflight = preflight
    }

    /// Return on the pre-flight: check every included row against its own
    /// repository's canonical board state, then launch.
    ///
    /// One canonical read per distinct repository serves the wave. Each row
    /// passes the same checks a single Claim & build passes (plus cross-board
    /// `depends_on` verification). If any row is refused, nothing is launched.
    /// Whether the fresh canonical plan still lets this launch start. A wave
    /// launch (`wave` set) takes only `launchable_builders`. A single row's
    /// Claim & build also takes an unblocked live run (`live_surface_serial`)
    /// and a maintenance row with no blocker left standing or suspected; the
    /// fresh item's own refusal still runs after this.
    nonisolated static func freshPlanAuthorizes(
        _ plan: HolyMannaDispatchPlan,
        fresh: HolyMannaStatePayload,
        itemID: String,
        boardRoot: String?,
        wave: Int?
    ) -> Bool {
        func matches(_ row: HolyMannaDispatchRow) -> Bool {
            row.item.id == itemID && row.boardRoot == boardRoot
        }
        if plan.waves.contains(where: { (wave == nil || $0.number == wave) && $0.launchableBuilders.contains(where: matches) }) {
            return true
        }
        guard wave == nil else { return false }
        let suspected = (fresh.steward?.missingBlockers ?? []).contains { entry in
            entry.issueID == itemID && !(fresh.item(id: itemID)?.blockedBy.contains(entry.blockedBy) ?? false)
        }
        guard !suspected else { return false }
        return plan.waves.contains { candidate in
            candidate.foldedVerifyAndSpecs.contains { matches($0) && HolyWarPlan.isLiveSurfaceSerial($0) }
                || candidate.foldedMaintenance.contains {
                    matches($0) && $0.item.blockers.allSatisfy { $0.status == "done" }
                }
        }
    }

    func confirmWaveLaunch() {
        guard let preflight = warPlanPreflight, preflight.phase == .editing,
              let workerLauncher else { return }
        let pending = preflight.rows.filter { $0.included && $0.readiness != .launched }
        guard !pending.isEmpty else { return }
        let sheetID = preflight.id
        // The boards checked beside each row's own: the sheet's, when it
        // names them, else War Plan's linked boards as they are now.
        let federated = preflight.linkedRoots.map { !$0.isEmpty } ?? isWarPlanLinkedBoardsEnabled
        let planRoots = preflight.linkedRoots
            ?? ([context.boardRoot].compactMap { $0 } + warPlanLinkedBoards.map(\.root))
        let pendingEntries = pending.map { row in
            (
                rowID: row.id,
                request: HolyMannaWorkerDispatch(item: row.item, context: row.context, profile: row.profile)
            )
        }
        var distinctContexts: [HolyMannaBoardContext] = []
        var seenContextKeys: Set<String> = []
        for entry in pendingEntries {
            let key = Self.cacheKey(entry.request.context)
            if seenContextKeys.insert(key).inserted {
                distinctContexts.append(entry.request.context)
            }
        }
        updatePreflight(sheetID) { sheet in
            sheet.phase = .checking
            sheet.notice = nil
            for index in sheet.rows.indices where sheet.rows[index].included
                && sheet.rows[index].readiness != .launched {
                sheet.rows[index].readiness = .checking
            }
        }
        Task { [weak self] in
            guard let self else { return }
            var freshByContextKey: [String: HolyMannaStatePayload] = [:]
            var contextReadErrors: [String: String] = [:]
            for boardContext in distinctContexts {
                let key = Self.cacheKey(boardContext)
                do {
                    freshByContextKey[key] = try await self.client.state(
                        for: boardContext, mode: .full,
                        linkedRoots: federated ? planRoots.filter { $0 != boardContext.boardRoot } : []
                    )
                } catch {
                    contextReadErrors[key] = error.localizedDescription
                }
            }

            var ready: [(rowID: String, request: HolyMannaWorkerDispatch, launch: HolySessionLaunchSpec)] = []
            var refusals: [String: String] = [:]
            for entry in pendingEntries {
                let request = entry.request
                let key = Self.cacheKey(request.context)
                if let readError = contextReadErrors[key] {
                    refusals[entry.rowID] = readError
                    continue
                }
                guard let fresh = freshByContextKey[key] else {
                    refusals[entry.rowID] = "The board could not be read."
                    continue
                }
                do {
                    let expectedRoots = Set(([request.context.boardRoot].compactMap { $0 })
                        + (federated ? planRoots : []))
                    guard let plan = fresh.dispatchPlan, plan.isSupported,
                          plan.boards.contains(where: { $0.root == fresh.root && $0.boardID == fresh.boardID }),
                          Set(plan.boards.map(\.root)) == expectedRoots,
                          Self.freshPlanAuthorizes(
                              plan, fresh: fresh, itemID: request.item.id,
                              boardRoot: request.context.boardRoot, wave: preflight.wave
                          ) else {
                        throw HolyMannaAskError.unavailable("Manna no longer includes this item in the wave's launch set.")
                    }
                    if self.dispatchingItems[key]?[request.item.id] != nil
                        || self.workerFeedback[key]?[request.item.id]?.isWaiting == true {
                        throw HolyMannaAskError.unavailable("A worker is already starting for this item.")
                    }
                    _ = try await self.workerExecutableResolver.binaryPath(
                        runtime: request.profile.runtime, remoteHost: request.context.remoteHost
                    )
                    let verified = try await self.verifiedLaunch(
                        request, fresh: fresh
                    )
                    ready.append((entry.rowID, request, verified.launch))
                } catch {
                    refusals[entry.rowID] = error.localizedDescription
                }
            }
            // The sheet was closed while the check ran: the launch is off.
            guard self.warPlanPreflight?.id == sheetID else { return }
            guard refusals.isEmpty else {
                self.updatePreflight(sheetID) { sheet in
                    sheet.phase = .editing
                    for index in sheet.rows.indices {
                        let id = sheet.rows[index].id
                        if let reason = refusals[id] {
                            sheet.rows[index].readiness = .refused(reason)
                        } else if ready.contains(where: { $0.rowID == id }) {
                            sheet.rows[index].readiness = .ready
                        }
                    }
                    let count = refusals.count
                    sheet.notice = "Nothing was launched: \(count) \(count == 1 ? "row is" : "rows are") not ready. "
                        + "Fix or uncheck \(count == 1 ? "it" : "them"), then check again."
                }
                return
            }
            var failures: [String: String] = [:]
            var launched: Set<String> = []
            for entry in ready {
                do {
                    let sessionID = try await self.launchPreparedWorker(entry.launch, request: entry.request, launcher: workerLauncher)
                    self.trackWorker(
                        sessionID,
                        itemID: entry.request.item.id,
                        context: entry.request.context,
                        runtime: entry.request.profile.runtime
                    )
                    launched.insert(entry.rowID)
                } catch {
                    failures[entry.rowID] = error.localizedDescription
                }
            }
            if failures.isEmpty {
                self.warPlanPreflight = nil
                self.showToast(preflight.launchedToast(count: launched.count))
                return
            }
            self.updatePreflight(sheetID) { sheet in
                sheet.phase = .editing
                for index in sheet.rows.indices {
                    let id = sheet.rows[index].id
                    if launched.contains(id) {
                        sheet.rows[index].readiness = .launched
                    } else if let reason = failures[id] {
                        sheet.rows[index].readiness = .failed(reason)
                    }
                }
                sheet.notice = "\(launched.count) of \(ready.count) workers opened. "
                    + "The rows that did not start say why."
            }
        }
    }

    func dispatchFeedback(for itemID: String, in targetContext: HolyMannaBoardContext? = nil) -> HolyMannaWorkerFeedback? {
        workerFeedback[Self.cacheKey(targetContext ?? context)]?[itemID]
    }

    func trackWorker(_ sessionID: UUID, itemID: String, context: HolyMannaBoardContext, runtime: HolySessionRuntime) {
        let key = Self.cacheKey(context)
        workerFeedback[key, default: [:]][itemID] = .init(sessionID: sessionID, runtime: runtime)
        requestStateRefresh(for: context, force: true, queueIfReading: false, mode: .fast)
        workerPolls[sessionID] = Task { [weak self, workerConvergence] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: workerConvergence.interval) } catch { return }
                guard let self,
                      self.workerFeedback[key]?[itemID]?.sessionID == sessionID,
                      self.workerFeedback[key]?[itemID]?.isWaiting == true else { return }
                self.requestStateRefresh(for: context, force: true, queueIfReading: false, mode: .fast)
            }
        }
        // Independent of CLI completion: a slow or hung read cannot extend the window.
        workerDeadlines[sessionID] = Task { [weak self, workerConvergence] in
            do { try await Task.sleep(for: workerConvergence.timeout) } catch { return }
            guard let self, self.workerFeedback[key]?[itemID]?.sessionID == sessionID else { return }
            self.workerFeedback[key]?[itemID]?.isWaiting = false
            self.stopWorkerPolling(sessionID)
            self.reconcileWorkerSessions()
        }
    }

    /// Closing an unclaimed worker permits retry only after the claim window
    /// ends and both its live row and any unresolved creation row are gone.
    func reconcileWorkerSessions() {
        for (key, feedbackByItem) in workerFeedback {
            for (itemID, feedback) in feedbackByItem where !feedback.isWaiting {
                guard !hasUnresolvedWorkerSession(feedback.sessionID) else { continue }
                workerFeedback[key]?[itemID] = nil
                stopWorkerPolling(feedback.sessionID)
            }
            if workerFeedback[key]?.isEmpty == true { workerFeedback[key] = nil }
        }
    }

    private func stopWorkerPolling(_ sessionID: UUID) {
        workerPolls.removeValue(forKey: sessionID)?.cancel()
        workerDeadlines.removeValue(forKey: sessionID)?.cancel()
    }

    private func reconcileWorkers(_ payload: HolyMannaStatePayload, context: HolyMannaBoardContext, key: String) {
        reconcileWorkerSessions()
        guard payload.root == context.boardRoot else { return }
        for (itemID, feedback) in workerFeedback[key] ?? [:] {
            guard let item = payload.item(id: itemID),
                  (item.status == "in_progress" && item.claimedBy != nil) || item.status == "done" else { continue }
            workerFeedback[key]?[itemID] = nil
            stopWorkerPolling(feedback.sessionID)
        }
    }

    // MARK: Refresh

    /// The refresh button: the face on screen, active linked boards in War Plan,
    /// and the estate only when it is the face on screen.
    func requestRefresh(force: Bool = false) {
        requestStateRefresh(force: force)
        if isWarPlanPresented, isWarPlanLinkedBoardsEnabled {
            syncWarPlanLinkedBoards(forceRefresh: force)
        }
        if surface == .estate {
            requestEstateRefresh(force: force)
        }
    }

    /// Read the focused board. A read already running for the same root is
    /// left to finish; a finished read is always kept, so switching away
    /// and back never throws work away or spawns a second CLI.
    func requestStateRefresh(force: Bool = false) {
        requestStateRefresh(for: context, force: force)
    }

    /// The focused root when it can take a fresh board: local, a git
    /// repository, and refused by Manna as uninitialized on the last read.
    var initializableBoardRoot: String? {
        guard let root = absentBoardRoot, context.remoteHost == nil,
              context.boardRoot == root, state == nil else { return nil }
        return root
    }

    static func isLocalGitRepository(_ root: String) -> Bool {
        FileManager.default.fileExists(atPath: URL(fileURLWithPath: root).appendingPathComponent(".git").path)
    }

    func initializeBoard() {
        guard let root = initializableBoardRoot, !isInitializingBoard else { return }
        isInitializingBoard = true
        boardInitFailure = nil
        let client = self.client
        Task { [weak self] in
            let result = await Self.capture { [client] in try await client.initializeBoard(at: root) }
            guard let self else { return }
            self.isInitializingBoard = false
            switch result {
            case .success:
                self.absentBoardRoot = nil
                self.boardFailure = nil
                self.surface = .board
                self.selectedSheet = .board
                self.requestStateRefresh(force: true)
                self.requestEstateRefresh(force: true)
            case let .failure(error):
                self.boardInitFailure = error.localizedDescription
            }
        }
    }

    private func requestStateRefresh(
        for context: HolyMannaBoardContext,
        force: Bool,
        queueIfReading: Bool = true,
        mode: HolyMannaStateReadMode? = nil
    ) {
        guard context.boardRoot != nil else {
            isRefreshing = false
            return
        }
        let key = Self.cacheKey(context)
        if !force,
           let refreshedAt = stateRefreshedAt[key],
           Date.now.timeIntervalSince(refreshedAt) < 10 {
            return
        }
        guard stateReadsInFlight.insert(key).inserted else {
            if force && queueIfReading { stateReadsNeedingRefresh.insert(key) }
            if key == Self.cacheKey(self.context) { isRefreshing = true }
            return
        }
        if key == Self.cacheKey(self.context) { isRefreshing = true }
        // Dispatch plans require observed Coord state. A fast read deliberately
        // omits that observation and must never be used for the War Plan.
        let resolvedMode: HolyMannaStateReadMode = isWarPlanPresented ? .full : (mode ?? (
            isPresented && stateCache[key] == nil
                && (key != Self.cacheKey(self.context) || selectedSheet != .coordination) ? .fast : .full
        ))
        let linkedRoots = isWarPlanPresented && isWarPlanLinkedBoardsEnabled
            ? ([self.context.boardRoot].compactMap { $0 } + warPlanLinkedBoards.map(\.root))
                .filter { $0 != context.boardRoot }
            : []
        stateReadPlanRoots[key] = Set([context.boardRoot].compactMap { $0 } + linkedRoots)
        let client = self.client

        Task { [weak self] in
            let result = await Self.capture { [client] in try await client.state(for: context, mode: resolvedMode, linkedRoots: linkedRoots) }
            guard let self else { return }
            self.stateReadsInFlight.remove(key)
            self.applyState(result, for: context, key: key, mode: resolvedMode)
            if self.stateReadsNeedingRefresh.remove(key) != nil {
                self.requestStateRefresh(for: context, force: true)
            }
        }
    }

    func requestEstateRefresh(force: Bool = false) {
        if !force,
           let estateRefreshedAt,
           Date.now.timeIntervalSince(estateRefreshedAt) < 10 {
            return
        }
        guard !estateReadInFlight else { return }
        estateReadInFlight = true
        isEstateRefreshing = true
        let context = context
        let client = self.client

        Task { [weak self] in
            let result = await Self.capture { [client] in try await client.estate(for: context) }
            guard let self else { return }
            self.estateReadInFlight = false
            self.applyEstate(result)
        }
    }

    /// While the board is on screen it re-reads on the same cadence a
    /// visible inbox panel polls at; the topbar's mark is lit only then.
    private func startLiveRefresh() {
        liveTask?.cancel()
        let interval = HolyInboxEngine.pollInterval(panelVisible: true)
        liveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self, self.isPresented || self.isWarPlanPresented else { return }
                self.requestRefresh(force: true)
            }
        }
    }

    static func cacheKey(_ context: HolyMannaBoardContext) -> String {
        "\(context.remoteHost ?? "local"):\(context.boardRoot ?? "")"
    }

    private static func defaultSelection(in payload: HolyMannaStatePayload) -> String? {
        payload.now.first?.id
            ?? payload.next.first?.id
            ?? payload.waves.first?.items.first?.id
    }

    // MARK: Mutations

    func requestMutation(_ mutation: HolyMannaMutation, in targetContext: HolyMannaBoardContext? = nil) {
        guard !isMutating else { return }
        let mutationContext = targetContext ?? context
        guard validateCompletion(mutation, in: mutationContext) else { return }
        pendingMutationContext = mutationContext
        pendingMutation = mutation
        pendingMutationDetail = confirmationDetail(for: mutation, in: mutationContext)
        mutationFailure = nil
        mutationMessage = nil
    }

    func clearNotice() {
        mutationMessage = nil
        mutationFailure = nil
    }

    func showToast(_ text: String) {
        toastTask?.cancel()
        toast = text
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(HolyMannaBoardMetrics.toastSeconds))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func confirmPendingMutation() {
        guard let mutation = pendingMutation, !isMutating else { return }
        let mutationContext = pendingMutationContext ?? context
        guard validateCompletion(mutation, in: mutationContext) else {
            pendingMutation = nil
            return
        }
        // A refresh can change the claimant while the confirmation is up.
        // A newly required warning needs another explicit confirmation.
        let detail = confirmationDetail(for: mutation, in: mutationContext)
        guard pendingMutationDetail == detail else {
            pendingMutationDetail = detail
            showToast("Item ownership changed. Review the confirmation again.")
            return
        }
        pendingMutation = nil
        isMutating = true
        activeMutation = mutation
        mutationFailure = nil
        mutationMessage = nil
        let originContext = context

        Task { [weak self] in
            guard let self else { return }
            do {
                let receipts = try await self.client.perform(mutation, in: mutationContext)
                self.isMutating = false
                self.activeMutation = nil
                guard self.context == originContext else { return }
                let message = receipts.count == 1
                    ? "\(mutation.label) completed."
                    : "\(mutation.label) completed in \(receipts.count) verified CLI steps."
                self.mutationMessage = message
                self.showToast(message)
                self.requestStateRefresh(for: mutationContext, force: true)
            } catch {
                self.isMutating = false
                self.activeMutation = nil
                guard self.context == originContext else { return }
                self.mutationFailure = error.localizedDescription
                self.showToast("refused: \(error.localizedDescription)")
                // Multi-step actions can fail after an earlier CLI verb
                // succeeded. Re-read canonical state instead of leaving a
                // stale pre-action picture on screen.
                self.requestStateRefresh(for: mutationContext, force: true)
            }
        }
    }

    func availableMutations(for item: HolyMannaBoardItem) -> [HolyMannaMutation] {
        var actions: [HolyMannaMutation] = []
        if item.kind == "dream" {
            actions += [.promote(item.id), .delete(item.id)]
        } else {
            if canMarkDone(item) { actions.append(.done(item.id)) }
            if item.status == "in_progress", let actorID, item.claimedBy == actorID {
                actions.append(.abandon(item.id))
            }
        }

        actions += item.blockers.compactMap { blocker in
            blocker.status == "done"
                ? .unblock(issueID: item.id, blockerID: blocker.id)
                : nil
        }
        return actions
    }

    private func canMarkDone(_ item: HolyMannaBoardItem) -> Bool {
        guard item.status != "done" else { return false }
        if item.kind == "track" {
            guard let total = item.children?.total, let done = item.children?.done,
                  total > 0, total == done else { return false }
        } else if item.kind != "item" {
            return false
        }
        return item.status == "open" || item.status == "blocked"
            || (actorID != nil && item.claimedBy == actorID)
            || ["gone", "dead"].contains(item.claimant?.liveness ?? "")
            || !item.commits.isEmpty
    }

    private func validateCompletion(_ mutation: HolyMannaMutation, in targetContext: HolyMannaBoardContext? = nil) -> Bool {
        guard let id = mutation.completionItemID else { return true }
        let boardState = state(for: targetContext ?? context)
        guard let item = boardState?.item(id: id), canMarkDone(item) else {
            let failure = "\(id) is no longer available to mark done. Refresh and review its status, claim, and children."
            mutationFailure = failure
            showToast(failure)
            return false
        }
        return true
    }

    private func confirmationDetail(for mutation: HolyMannaMutation, in targetContext: HolyMannaBoardContext? = nil) -> String {
        let boardState = state(for: targetContext ?? context)
        guard let id = mutation.completionItemID, let item = boardState?.item(id: id),
              item.status == "in_progress", let claimant = item.claimedBy, claimant != actorID,
              !["gone", "dead"].contains(item.claimant?.liveness ?? "") else {
            return mutation.confirmationDetail
        }
        // Missing liveness is not proof that a claimant has gone away.
        let label = item.claimant?.label ?? claimant
        return "Currently claimed by live worker \(label). Mark \(id) done anyway?\n\n\(mutation.confirmationDetail)"
    }

    /// The handoff document for an item, read from the board's own tree; a
    /// remote board yields only the path.
    func handoffCopy(for item: HolyMannaBoardItem) -> (text: String, note: String)? {
        guard let prompt = item.prompt, !prompt.isEmpty else { return nil }
        guard context.remoteHost == nil, let root = context.boardRoot else {
            return (prompt, "handoff path \(prompt)")
        }
        let url = prompt.hasPrefix("/")
            ? URL(fileURLWithPath: prompt)
            : URL(fileURLWithPath: root).appendingPathComponent(prompt)
        guard let data = FileManager.default.contents(atPath: url.path),
              let content = String(data: data, encoding: .utf8),
              !content.isEmpty else {
            return (prompt, "handoff path \(prompt)")
        }
        return (content, "handoff \(prompt) (\(content.count) chars)")
    }

    // MARK: Apply

    private func applyState(
        _ result: Result<HolyMannaStatePayload, Error>,
        for refreshed: HolyMannaBoardContext,
        key: String,
        mode: HolyMannaStateReadMode = .full
    ) {
        let isCurrent = key == Self.cacheKey(context)
        switch result {
        case let .success(rawPayload):
            let payload: HolyMannaStatePayload
            if mode == .full || rawPayload.hasNonEmptyCoordination {
                payload = rawPayload
                coordinationLoadedKeys.insert(key)
            } else if coordinationLoadedKeys.contains(key), let prior = stateCache[key] {
                payload = rawPayload.mergingCoordination(from: prior)
            } else {
                payload = rawPayload
            }
            stateCache[key] = payload
            stateRefreshedAt[key] = .now
            linkedBoardFailures[key] = nil
            reconcileWorkers(payload, context: refreshed, key: key)
            scheduleFocusedWarm(payload, context: refreshed)
            guard isCurrent else {
                let isLinked = warPlanLinkedBoards.contains {
                    Self.cacheKey(context.selecting(boardRoot: $0.root)) == key
                }
                if isLinked || linkedBoardStates[key] != nil {
                    linkedBoardStates[key] = payload
                    warPlanCache = nil
                }
                return
            }
            if let hash = askingHash ?? answer?.contentHash,
               hash != HolyMannaBoardQuestion.contentHash(payload) {
                clearAnswer()
            }
            state = payload
            boardFailure = nil
            if absentBoardRoot == refreshed.boardRoot { absentBoardRoot = nil }
            lastRefreshedAt = stateRefreshedAt[key]
            syncWarPlanLinkedBoards()
            if let linkedItemID {
                selectedItemID = linkAllowsSelection ? payload.item(id: linkedItemID)?.id : nil
            } else if selectedPeerID == nil, payload.item(id: selectedItemID) == nil {
                selectedItemID = Self.defaultSelection(in: payload)
            }
            if let selectedPeerID, payload.peer(id: selectedPeerID) == nil {
                self.selectedPeerID = nil
            }
            if isPresented {
                loadSelectedDigest()
                scheduleCoordinationHydrationIfNeeded(for: refreshed, key: key)
            }
            if estate == nil, linkedItemID == nil {
                requestEstateRefresh()
            }
        case let .failure(error):
            guard isCurrent else {
                let isLinked = warPlanLinkedBoards.contains {
                    Self.cacheKey(context.selecting(boardRoot: $0.root)) == key
                }
                if isLinked {
                    linkedBoardFailures[key] = error.localizedDescription
                    warPlanCache = nil
                }
                return
            }
            boardFailure = error.localizedDescription
            if (error as? HolyMannaBoardClientError)?.isAbsentBoard == true, refreshed.remoteHost == nil,
               let root = refreshed.boardRoot, Self.isLocalGitRepository(root) {
                if absentBoardRoot != root { boardInitFailure = nil }
                absentBoardRoot = root
            } else if absentBoardRoot == refreshed.boardRoot {
                absentBoardRoot = nil
            }
            // No usable board for this root: the estate is the honest
            // surface, with the failure printed on it. A transient failure
            // on a board already on screen keeps the board and reports.
            if state == nil || state?.root != refreshed.boardRoot {
                state = nil
                stateCache[key] = nil
                coordinationLoadedKeys.remove(key)
                if isPresented {
                    surface = linkedItemID == nil ? .estate : .board
                    requestEstateRefresh(force: estate == nil)
                } else if isWarPlanPresented {
                    requestEstateRefresh(force: estate == nil)
                }
            }
        }
        isRefreshing = false
    }

    private func scheduleCoordinationHydrationIfNeeded(for target: HolyMannaBoardContext, key: String) {
        coordinationHydrationTask?.cancel()
        coordinationHydrationTask = nil
        guard isPresented, key == Self.cacheKey(context), !isCoordinationLoaded else { return }
        coordinationHydrationTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled,
                  let self,
                  self.isPresented,
                  Self.cacheKey(self.context) == key,
                  !self.isCoordinationLoaded else { return }
            self.requestStateRefresh(for: target, force: true, mode: .full)
        }
    }

    private func applyEstate(_ result: Result<HolyMannaEstatePayload, Error>) {
        switch result {
        case let .success(payload):
            estate = payload
            estateFailure = nil
            estateRefreshedAt = .now
            warPlanCache = nil
            syncWarPlanLinkedBoards()
            scheduleEstateWarm(payload)
            if surface == .estate {
                lastRefreshedAt = estateRefreshedAt
            }
        case let .failure(error):
            estateFailure = error.localizedDescription
        }
        isEstateRefreshing = false
    }

    private func loadActorID() {
        guard actorID == nil else { return }
        Task { [weak self] in
            guard let self else { return }
            self.actorID = try? await self.client.actorIdentityLabel()
        }
    }

    private func loadSelectedDigest() {
        guard let item = selectedItem else {
            digestText = nil
            digestModel = nil
            digestFailure = nil
            isDigestLoading = false
            return
        }

        if let presentation = presentation(for: item),
           let summary = presentation.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty {
            applyDigest(presentation)
            return
        }

        digestText = nil
        digestModel = nil
        digestFailure = digestFailures[Self.failureKey(context: context, itemID: item.id)]
        isDigestLoading = fastIntelligence.source != .off && digestFailure == nil
    }

    private func applyDigest(_ presentation: HolyMannaPresentationResult) {
        digestText = presentation.summary
        digestModel = presentation.model
        digestWasCached = presentation.wasCached
        digestFailure = nil
        isDigestLoading = false
    }

    func presentationDigest(for item: HolyMannaBoardItem) -> String? {
        Self.nonblank(presentation(for: item)?.digest)
    }

    func hasPresentationDigest(for item: HolyMannaBoardItem) -> Bool {
        presentationDigest(for: item) != nil
    }

    private func presentation(for item: HolyMannaBoardItem) -> HolyMannaPresentationResult? {
        let contentHash = HolyMannaBoardDigestService.contentHash(for: item)
        let cached = digestCache[Self.presentationKey(
            context: context,
            itemID: item.id,
            contentHash: contentHash
        )]
        let digest = Self.nonblank(item.digest)
            ?? cached?.digest
        let summary = Self.nonblank(item.summary)
            ?? cached?.summary
        guard digest != nil || summary != nil else { return nil }
        return .init(
            itemID: item.id,
            digest: digest,
            summary: summary,
            contentHash: contentHash,
            model: (item.digest != nil || item.summary != nil) ? "manna-state-cache" : cached?.model ?? "cache",
            wasCached: cached?.wasCached ?? true
        )
    }

    private func scheduleFocusedWarm(
        _ payload: HolyMannaStatePayload,
        context: HolyMannaBoardContext
    ) {
        let usage = usageAssessmentProvider()
        let source = fastIntelligence.source
        let estate = estate
        let prewarmer = prewarmer
        let sink = warmSink()
        Task {
            await HolyIntelligenceRouter.shared.setClaudeUsageReason(usage.level < .restrain ? nil : usage.reason ?? "cap protection is active")
            await prewarmer.enqueueFocused(
                payload,
                context: context,
                allowGeneration: source != .claudeCLI || usage.level < .restrain,
                usageGuardReason: usage.reason,
                sink: sink
            )
            if let estate {
                await prewarmer.enqueueEstate(
                    estate,
                    baseContext: context,
                    focusedRoot: context.boardRoot,
                    allowGeneration: source != .claudeCLI || usage.level < .restrain,
                    usageGuardReason: usage.reason,
                    sink: sink
                )
            }
        }
    }

    private func scheduleEstateWarm(_ payload: HolyMannaEstatePayload) {
        let usage = usageAssessmentProvider()
        let source = fastIntelligence.source
        let prewarmer = prewarmer
        let context = context
        let sink = warmSink()
        Task {
            await HolyIntelligenceRouter.shared.setClaudeUsageReason(usage.level < .restrain ? nil : usage.reason ?? "cap protection is active")
            await prewarmer.enqueueEstate(
                payload,
                baseContext: context,
                focusedRoot: context.boardRoot,
                allowGeneration: source != .claudeCLI || usage.level < .restrain,
                usageGuardReason: usage.reason,
                sink: sink
            )
        }
    }

    private func warmSink() -> HolyMannaWarmSink {
        { [weak self] event in
            self?.applyWarmEvent(event)
        }
    }

    private func applyWarmEvent(_ event: HolyMannaWarmEvent) {
        let eventContext: HolyMannaBoardContext
        switch event {
        case let .resolved(context, results):
            eventContext = context
            for result in results {
                digestCache[Self.presentationKey(
                    context: context,
                    itemID: result.itemID,
                    contentHash: result.contentHash
                )] = result
                digestFailures[Self.failureKey(context: context, itemID: result.itemID)] = nil
            }
        case let .pending(context, itemIDs):
            eventContext = context
            for itemID in itemIDs {
                digestFailures[Self.failureKey(context: context, itemID: itemID)] = nil
            }
        case let .failed(context, itemIDs, message):
            eventContext = context
            for itemID in itemIDs {
                digestFailures[Self.failureKey(context: context, itemID: itemID)] = message
            }
        }
        if eventContext == context {
            loadSelectedDigest()
        }
    }

    private static func presentationKey(
        context: HolyMannaBoardContext,
        itemID: String,
        contentHash: String
    ) -> String {
        "\(cacheKey(context)):\(itemID):\(contentHash)"
    }

    private static func failureKey(context: HolyMannaBoardContext, itemID: String) -> String {
        "\(cacheKey(context)):\(itemID)"
    }

    private static func nonblank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func capture<Value: Sendable>(
        _ operation: @escaping @Sendable () async throws -> Value
    ) async -> Result<Value, Error> {
        do {
            return .success(try await operation())
        } catch {
            return .failure(error)
        }
    }
}

enum HolyAttentionBadgeCounter {
    /// Deduplicate session and board-peer attention through the same harness
    /// identity law the roster and Manna claimant join use. Non-peer board
    /// asks and GitHub attention remain independent facts.
    static func count(
        github: Int,
        boardAsks: Int,
        boardPeerIDs: [String],
        sessionIDs: [String?]
    ) -> Int {
        var unmatchedPeerIDs = boardPeerIDs
        var distinctSessionIDs: [String] = []
        var identitylessSessionCount = 0
        for sessionID in sessionIDs {
            guard let sessionID,
                  !sessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                identitylessSessionCount += 1
                continue
            }
            guard !distinctSessionIDs.contains(where: {
                HolyHarnessSessionIdentity.matches(sessionID, $0)
            }) else { continue }
            distinctSessionIDs.append(sessionID)
        }

        for sessionID in distinctSessionIDs {
            if let index = unmatchedPeerIDs.firstIndex(where: {
                HolyHarnessSessionIdentity.matches(sessionID, $0)
            }) {
                unmatchedPeerIDs.remove(at: index)
            }
        }

        let peerAskCount = boardPeerIDs.count
        let nonPeerBoardAsks = max(0, boardAsks - peerAskCount)
        return max(0, github)
            + nonPeerBoardAsks
            + distinctSessionIDs.count
            + identitylessSessionCount
            + unmatchedPeerIDs.count
    }
}
