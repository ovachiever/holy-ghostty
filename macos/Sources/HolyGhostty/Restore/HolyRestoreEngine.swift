import Foundation
import OSLog

/// tmux side effects the engine needs, behind a seam so the orchestration
/// logic is testable without a server. The production implementation defers
/// to the sanctioned lifecycle primitives — it never reimplements liveness.
protocol HolyRestoreTmuxControlling: Sendable {
    func liveness(for identity: HolyTmuxLiveIdentity) async -> HolyTmuxLiveness
    /// Creates the session detached. Returns nil on success, or a
    /// human-readable failure reason.
    func createDetached(for launchSpec: HolySessionLaunchSpec) async -> String?
    /// The global PATH of the live tmux server behind `socketName` — the PATH
    /// every session created on it inherits, and therefore the PATH a restored
    /// command actually runs under. Nil when the server is not running or the
    /// query failed; absence is a fall-through, never a verdict.
    func serverGlobalPath(socketName: String?) async -> String?
    func target(for spec: HolySessionLaunchSpec) async -> HolyRestoreTarget
    func createRecovery(_ record: HolySessionRecord) async -> HolyRestoreCreation
    func observeRecovery(spec: HolySessionLaunchSpec, attempt: HolyRestoreAttempt) async -> HolyRestoreObservation
    func rekey(spec: HolySessionLaunchSpec, confirmed: HolyRestoreLiveIdentity, attempt: HolyRestoreAttempt) async -> HolyRestoreRekeyResult
}

extension HolyRestoreTmuxControlling {
    func target(for spec: HolySessionLaunchSpec) async -> HolyRestoreTarget {
        guard let identity = HolyTmuxLiveIdentity(exactLaunchSpec: spec) else {
            return .init(liveness: nil, identity: nil)
        }
        return .init(liveness: await liveness(for: identity), identity: spec.tmux?.observedIdentity)
    }
    func createRecovery(_ record: HolySessionRecord) async -> HolyRestoreCreation {
        if let reason = await createDetached(for: record.launchSpec) { return .unconfirmed(reason) }
        return .created(nil)
    }
    func observeRecovery(spec: HolySessionLaunchSpec, attempt: HolyRestoreAttempt) async -> HolyRestoreObservation {
        .unconfirmed("No supported native confirmation was supplied for this recovery attempt.")
    }
    func rekey(spec: HolySessionLaunchSpec, confirmed: HolyRestoreLiveIdentity, attempt: HolyRestoreAttempt) async -> HolyRestoreRekeyResult {
        .notApplied("This controller does not support verified re-key.")
    }
}

struct HolyRestoreTarget: Sendable {
    var liveness: HolyTmuxLiveness?
    var identity: HolyHostLinkSessionIdentity?
    var liveIdentity: HolyRestoreLiveIdentity?
    var identityFailure: String?
}

enum HolyRestoreCreation: Sendable {
    case created(HolyHostLinkSessionIdentity?)
    case unconfirmed(String)
}

enum HolyRestoreRekeyResult: Sendable {
    case dispatched
    case notApplied(String)
    case unknown(String)
}

protocol HolyRestoreEnvironmentProbing: Sendable {
    func directoryExists(_ path: String) -> Bool
    /// Layered discovery for a provider executable, recording *where* the hit
    /// came from so the caller knows whether argv may keep the bare name.
    /// `tmuxServerPath` is the live server's PATH when it could be read.
    func discoverExecutable(
        _ name: String,
        tmuxServerPath: String?
    ) async -> HolyRestoreExecutableDiscovery
    func directoryExists(_ path: String, on spec: HolySessionLaunchSpec) async throws -> Bool
    func discoverExecutable(_ name: String, on spec: HolySessionLaunchSpec) async throws -> HolyRestoreExecutableDiscovery
}

extension HolyRestoreEnvironmentProbing {
    func directoryExists(_ path: String, on spec: HolySessionLaunchSpec) async throws -> Bool { directoryExists(path) }
    func discoverExecutable(_ name: String, on spec: HolySessionLaunchSpec) async throws -> HolyRestoreExecutableDiscovery {
        await discoverExecutable(name, tmuxServerPath: nil)
    }
}

/// The slice of workspace state the engine reads and writes. The store
/// conforms; tests use a fake. Adoption goes through the supervisor's
/// readopt path so Holy UUIDs, notes, titles, and pins survive restore.
@MainActor
protocol HolyRestoreWorkspaceAdapting: AnyObject {
    /// Cold-boot candidates split into the most recent boot event (`fresh`)
    /// and every earlier unrestored interruption (`older`).
    var restoreCandidateBatch: HolyCrashRestoreBatch { get }
    func rosterOwnsSession(withHolyID id: UUID) -> Bool
    func rosterOwnsTmuxSessionName(_ name: String) -> Bool
    func rosterOwnsTarget(_ spec: HolySessionLaunchSpec) -> Bool
    func rosterOwnsConversation(_ id: String, spec: HolySessionLaunchSpec) -> Bool
    /// Uses ordinary session creation, never archive readoption.
    func launchSibling(_ spec: HolySessionLaunchSpec) -> UUID?
    /// Persists a planned or restored launch spec back onto the archived
    /// record so identities stay stable across retries and app relaunches.
    func persistPlannedLaunchSpec(archiveID: UUID, launchSpec: HolySessionLaunchSpec)
    /// A failed durable write must prevent dispatch.
    func persistRecoveryLaunchSpec(archiveID: UUID, launchSpec: HolySessionLaunchSpec) throws
    /// Readopts the archived session with an attach-only spec. Returns
    /// whether adoption succeeded.
    func attachRestoredArchive(archiveID: UUID, launchSpec: HolySessionLaunchSpec) -> Bool
    /// Deletes archived records outright, through the same removal path
    /// Session History uses. Restore never invents a second way to delete.
    func deleteArchives(archiveIDs: [UUID])
    /// The last shutdown as the store reconciled it at launch (kind, boot,
    /// what was live). Nil until a liveness ledger from a previous run exists.
    var lastShutdown: HolyRestoreShutdownEvent? { get }
    /// Appends one restore pass to the durable run history that Session
    /// History shows. Called once per pass, after every row settled.
    func recordRestoreRun(_ run: HolyRestoreRunRecord) throws
}

extension HolyRestoreWorkspaceAdapting {
    func rosterOwnsTarget(_ spec: HolySessionLaunchSpec) -> Bool {
        rosterOwnsTmuxSessionName(spec.tmux?.sessionName ?? "")
    }
    var lastShutdown: HolyRestoreShutdownEvent? { nil }
    func recordRestoreRun(_ run: HolyRestoreRunRecord) {}
    func persistRecoveryLaunchSpec(archiveID: UUID, launchSpec: HolySessionLaunchSpec) throws {
        persistPlannedLaunchSpec(archiveID: archiveID, launchSpec: launchSpec)
    }
}

struct HolyRestoreRow: Identifiable, Equatable {
    /// The archive id; stable across retries.
    let id: UUID
    var archived: HolyArchivedSession
    /// The exact spec restore will create: persisted identity (generated
    /// once when missing), original command until restore swaps in the
    /// resolved resume command.
    var plannedLaunchSpec: HolySessionLaunchSpec
    var state: HolyRestoreRowState
    var phase: HolyRestoreRowPhase
    var isSelected: Bool
    /// True when the row belongs to the most recent cold-boot batch. Older
    /// rows render collapsed, are never preselected, and are excluded from
    /// Restore All and the interrupted count.
    let isFresh: Bool
    /// Where restore will run and where that answer came from, refreshed by
    /// every preflight pass so a directory recreated between retries counts.
    var workingDirectoryResolution: HolyRestoreWorkingDirectoryResolution
    var route: HolyRestoreAttempt.Route = .savedIdentity
    var historyCandidates: [HolyRestoreResolveCandidate] = []
    /// Ordered by the human: first keeps the archive identity, the rest are siblings.
    var selectedCandidateIDs: [String] = []
    var launchedSiblings: [String: UUID] = [:]
    var siblingLaunchError: String?

    var canRecreateShell: Bool {
        guard phase == .ready, selectedCandidateIDs.isEmpty else { return false }
        switch state {
        case .missingHistory, .ambiguous: return true
        default: return false
        }
    }

    /// The directory line the row shows: the path restore will use, naming
    /// its source whenever the first recorded directory no longer exists.
    var workingDirectoryDisplay: String {
        workingDirectoryResolution.displayLine
    }

    /// True when the archived title carries Holy's machine-generated
    /// adoption suffix — almost always a sub-agent's helper shell rather
    /// than a session a human named and would miss. Provenance heuristic;
    /// see `HolyRestoreProvenance` for what it costs when it is wrong.
    var isHelperSession: Bool {
        HolyRestoreProvenance.isHelperSessionTitle(archived.title)
    }

    /// Longest note the row renders. Past this the line stops being a clue
    /// and starts being a paragraph competing with the title.
    static let noteDisplayLimit = 90

    /// The session note as one capped line, or nil when there is none.
    ///
    /// The note is the only human-authored clue that tells two rows in the
    /// same directory running the same runtime apart, so the row shows it.
    /// Newlines collapse to spaces and the tail is cut, because a note is
    /// usually written front-loaded: "rebasing the auth branch, do not kill".
    var noteDisplay: String? {
        guard let raw = archived.record.launchSpec.note else { return nil }
        let flattened = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !flattened.isEmpty else { return nil }
        guard flattened.count > Self.noteDisplayLimit else { return flattened }
        return String(flattened.prefix(Self.noteDisplayLimit - 1)) + "…"
    }
}

/// Plans recovery from saved identity or explicit history selection, persists
/// each attempt before dispatch, and confirms it using execution-host native
/// evidence. Reconciliation never treats a live pane as a resumed conversation.
@MainActor
final class HolyRestoreEngine: ObservableObject {
    /// Every silent decision — a skipped row, a guard rejection, a resolver
    /// verdict — leaves a line here, because "clicking Restore does nothing"
    /// must never again be undiagnosable from the outside.
    static let logger = Logger(subsystem: "org.holyghostty.app", category: "HolyRestoreEngine")

    static let maxConcurrentRestores = 4
    /// Fresh batches at or under this size open fully selected — one glance,
    /// one click. Bigger batches open with nothing selected, so no stressed
    /// human ever faces "Restore Selected (54)" as the default.
    static let freshPreselectionLimit = 12

    @Published private(set) var rows: [HolyRestoreRow] = []
    @Published private(set) var isPreflighting = false
    @Published private(set) var isRestoring = false

    private let batchResolver: any HolyRestoreBatchResolving
    private let tmux: any HolyRestoreTmuxControlling
    private let environment: any HolyRestoreEnvironmentProbing
    // Held strongly: the engine owns its adapter's lifetime. Production
    // passes a thin box that references the store weakly, so no cycle.
    private let adapter: any HolyRestoreWorkspaceAdapting

    init(
        batchResolver: any HolyRestoreBatchResolving,
        tmux: any HolyRestoreTmuxControlling,
        environment: any HolyRestoreEnvironmentProbing,
        adapter: any HolyRestoreWorkspaceAdapting
    ) {
        self.batchResolver = batchResolver
        self.tmux = tmux
        self.environment = environment
        self.adapter = adapter
    }

    var freshRows: [HolyRestoreRow] { rows.filter(\.isFresh) }

    var olderRows: [HolyRestoreRow] { rows.filter { !$0.isFresh } }

    /// The last shutdown the fresh section speaks for, when the store knows
    /// it: the header names a reboot, a clean quit, or an unclean relaunch
    /// instead of leaving "the last shutdown" to the reader's imagination.
    var lastShutdown: HolyRestoreShutdownEvent? { adapter.lastShutdown }

    /// Fresh rows split by provenance. Parents render first; helpers group
    /// under their own disclosure so a swarm's scaffolding never buries the
    /// three sessions the human actually lost.
    var freshParentRows: [HolyRestoreRow] { freshRows.filter { !$0.isHelperSession } }

    var freshHelperRows: [HolyRestoreRow] { freshRows.filter(\.isHelperSession) }

    var olderParentRows: [HolyRestoreRow] { olderRows.filter { !$0.isHelperSession } }

    var olderHelperRows: [HolyRestoreRow] { olderRows.filter(\.isHelperSession) }

    // MARK: - Crash groups

    /// One crash event inside the older section: its rows split by
    /// provenance, plus the recency rank that names its hue. The fresh
    /// section is rank 0 by definition — it IS the newest crash — so older
    /// sections rank from 1, ordered by their newest archive time. Rank is
    /// pure data: no disclosure state feeds it, so a batch keeps its color
    /// whether it is open or shut.
    struct OlderCrashSection: Equatable, Identifiable {
        let key: HolyRestoreCrashGroupKey
        let rank: Int
        let newestArchivedAt: Date
        let parentRows: [HolyRestoreRow]
        let helperRows: [HolyRestoreRow]

        var id: HolyRestoreCrashGroupKey { key }
        var sectionID: HolyRestoreCrashSectionID { .older(key) }
        var totalCount: Int { parentRows.count + helperRows.count }
    }

    /// The recency rank of the fresh section, fixed by definition.
    static let freshCrashRank = 0

    /// The older rows partitioned per crash event, newest crash first.
    /// Freshness itself is never re-derived here — the adapter's fresh/older
    /// split stays the single authority; this only subdivides `older`.
    var olderCrashSections: [OlderCrashSection] {
        let groups = HolyRestoreCrashGrouping.groups(from: olderRows.map(\.archived))
        let rowsByID = Dictionary(uniqueKeysWithValues: olderRows.map { ($0.id, $0) })
        return groups.enumerated().map { index, group in
            let groupRows = group.sessions.compactMap { rowsByID[$0.id] }
            return OlderCrashSection(
                key: group.key,
                rank: index + 1,
                newestArchivedAt: group.newestArchivedAt,
                parentRows: groupRows.filter { !$0.isHelperSession },
                helperRows: groupRows.filter(\.isHelperSession)
            )
        }
    }

    // MARK: - Lineage

    /// A row's presence in a crash OTHER than its own: the same Holy session
    /// (by `sourceSessionID`) also left an archive in that crash. Membership
    /// stays singular — the row belongs to its own batch; the tick is
    /// information about a sibling archive, never dual membership.
    struct LineageTick: Equatable, Identifiable {
        let sectionID: HolyRestoreCrashSectionID
        /// The other crash's recency rank, which is also its hue.
        let rank: Int
        /// The other crash's newest archive time, for a relative-time tooltip.
        let occurredAt: Date

        var id: HolyRestoreCrashSectionID { sectionID }
    }

    /// Every section each source session has an archive in. Kept as its own
    /// map, not fused into row building, so flipping ticks to true dual
    /// membership later is a render change: the memberships are already here.
    var crashLineageBySourceSession: [UUID: Set<HolyRestoreCrashSectionID>] {
        var memberships: [UUID: Set<HolyRestoreCrashSectionID>] = [:]
        for row in freshRows {
            memberships[row.archived.sourceSessionID, default: []].insert(.fresh)
        }
        for section in olderCrashSections {
            for row in section.parentRows + section.helperRows {
                memberships[row.archived.sourceSessionID, default: []]
                    .insert(section.sectionID)
            }
        }
        return memberships
    }

    /// The ticks a row renders: every OTHER crash holding an archive of the
    /// same source session, sorted newest crash first. Empty for the common
    /// row that died exactly once.
    func lineageTicks(for row: HolyRestoreRow) -> [LineageTick] {
        let memberships = crashLineageBySourceSession[row.archived.sourceSessionID] ?? []
        guard memberships.count > 1 else { return [] }

        let ownSectionID: HolyRestoreCrashSectionID = row.isFresh
            ? .fresh
            : olderCrashSections
                .first { section in
                    (section.parentRows + section.helperRows).contains { $0.id == row.id }
                }
                .map(\.sectionID) ?? .fresh

        var facts: [HolyRestoreCrashSectionID: (rank: Int, occurredAt: Date)] = [:]
        if let freshNewest = freshRows.map(\.archived.archivedAt).max() {
            facts[.fresh] = (Self.freshCrashRank, freshNewest)
        }
        for section in olderCrashSections {
            facts[section.sectionID] = (section.rank, section.newestArchivedAt)
        }

        return memberships
            .filter { $0 != ownSectionID }
            .compactMap { sectionID in
                facts[sectionID].map {
                    LineageTick(sectionID: sectionID, rank: $0.rank, occurredAt: $0.occurredAt)
                }
            }
            .sorted { $0.rank < $1.rank }
    }

    /// The honest headline count: this boot's interruptions, parents only.
    ///
    /// A helper shell is scaffolding a sub-agent run created and the crash
    /// took with it; counting forty of them as "forty sessions interrupted"
    /// makes a stressed human brace for work that was never theirs. Same
    /// dishonesty the fresh/older split already removed once. Helpers stay
    /// restorable — by explicit selection, never by a bulk button.
    var interruptedCount: Int { freshParentRows.count }

    /// Named separately so the header can itemize instead of hiding them.
    var freshHelperCount: Int { freshHelperRows.count }

    /// Every older row, parents and helpers. Unlike the fresh count this one
    /// labels a container ("Older interruptions (51)") whose contents are
    /// itemized one level down, so the total is the honest number here.
    var olderCount: Int { olderRows.count }

    var selectedCount: Int { rows.filter(\.isSelected).count }

    /// The ids Select All / Select None may touch, given which disclosures
    /// the sheet currently has open.
    ///
    /// The law lives here, not in the view, so it can be checked without
    /// rendering anything: a bulk button acts on exactly what the user can
    /// see. Rows behind a shut disclosure — older interruptions, helper
    /// shells — are not selectable by a button the user cannot see them
    /// under.
    func visibleRowIDs(
        freshHelpersExpanded: Bool,
        expandedOlderGroups: Set<HolyRestoreCrashGroupKey>,
        expandedOlderHelperGroups: Set<HolyRestoreCrashGroupKey>
    ) -> [UUID] {
        var ids = freshParentRows.map(\.id)
        if freshHelpersExpanded {
            ids += freshHelperRows.map(\.id)
        }
        for section in olderCrashSections where expandedOlderGroups.contains(section.key) {
            ids += section.parentRows.map(\.id)
            if expandedOlderHelperGroups.contains(section.key) {
                ids += section.helperRows.map(\.id)
            }
        }
        return ids
    }

    /// The pre-crash-sections projection of the same law: one switch for the
    /// whole older region, one for all its helper disclosures. Delegates to
    /// the per-group law with every group in the named state.
    func visibleRowIDs(
        olderExpanded: Bool,
        freshHelpersExpanded: Bool,
        olderHelpersExpanded: Bool
    ) -> [UUID] {
        let allKeys = Set(olderCrashSections.map(\.key))
        return visibleRowIDs(
            freshHelpersExpanded: freshHelpersExpanded,
            expandedOlderGroups: olderExpanded ? allKeys : [],
            expandedOlderHelperGroups: olderHelpersExpanded ? allKeys : []
        )
    }

    // MARK: - Plan

    /// Rebuilds rows from the adapter's candidate batch: fresh rows first,
    /// older after. Fresh PARENT rows preselect only when there are few of
    /// them (`freshPreselectionLimit`); helper shells and older rows never
    /// preselect at any batch size. Records without a complete tmux identity
    /// get one generated and persisted immediately, so the identity is
    /// stable for idempotent retries and later cold boots.
    ///
    /// The limit counts parents because parents are the only rows it can be
    /// about: it exists so nobody opens this sheet facing
    /// "Restore Selected (54)", and helpers contribute zero to that number.
    func buildPlan() {
        guard !isRestoring, !isPreflighting else { return }
        // Readoption removes the primary archive. Keep an unfinished sibling
        // choice visible when the sheet is reopened in this app session.
        let unfinished = rows.filter {
            $0.selectedCandidateIDs.count > 1
                && $0.launchedSiblings.count < $0.selectedCandidateIDs.count - 1
                && ($0.phase == .restored(attached: true) || $0.phase == .existingAttached(attached: true))
        }
        lastRestoreSkippedCount = 0
        let batch = adapter.restoreCandidateBatch
        Self.logger.error(
            "plan: fresh=\(batch.fresh.count) parents=\(batch.freshParentCount) older=\(batch.older.count)"
        )
        rows = batch.fresh.map {
            let isHelper = HolyRestoreProvenance.isHelperSessionTitle($0.title)
            return plannedRow(
                from: $0,
                isFresh: true,
                isSelected: !isHelper
            )
        } + batch.older.map {
            plannedRow(from: $0, isFresh: false, isSelected: false)
        }
        for row in unfinished where !rows.contains(where: { $0.id == row.id }) {
            rows.append(row)
        }
    }

    private func plannedRow(
        from archived: HolyArchivedSession,
        isFresh: Bool,
        isSelected: Bool
    ) -> HolyRestoreRow {
        var planned = archived.record.launchSpec
        if planned.restoreAttempt?.route != .rekey { planned.restoreAttempt = nil }
        if planned.tmux == nil {
            planned.tmux = .holyManagedDefault
        }
        planned.tmux?.pendingCreateID = nil
        planned.tmux?.createIfMissing = true
        if planned.tmux?.normalized.sessionName == nil {
            planned = HolyTmuxCommandBuilder.realizedLaunchSpec(planned)
            adapter.persistPlannedLaunchSpec(archiveID: archived.id, launchSpec: planned)
        }

        return HolyRestoreRow(
            id: archived.id,
            archived: archived,
            plannedLaunchSpec: planned,
            state: .blocked("Preflight has not run yet."),
            phase: .pending,
            isSelected: isSelected,
            isFresh: isFresh,
            workingDirectoryResolution: Self.workingDirectoryResolution(
                archived: archived,
                plannedLaunchSpec: planned,
                directoryExists: environment.directoryExists
            )
        )
    }

    // MARK: - Preflight

    /// Checks fresh interrupted rows first so today's crash batch is ready
    /// immediately without waiting behind collapsed historical batches.
    func runPreflight() async {
        guard !isPreflighting, !isRestoring else {
            Self.logger.error("preflight: REJECTED — a previous preflight is still in flight")
            return
        }
        isPreflighting = true
        Self.logger.error("preflight: start rows=\(self.rows.count)")
        defer {
            isPreflighting = false
            let ready = rows.filter { $0.phase == .ready }.count
            let actionable = rows.filter { $0.state.isActionable }.count
            Self.logger.error(
                "preflight: end ready=\(ready) actionable=\(actionable) of \(self.rows.count)"
            )
        }

        pendingResolutions.removeAll()
        serverGlobalPathTasks.removeAll()
        localExecutableTasks.removeAll()
        let conflictReasons = planConflictReasons()
        let storedIDGrants = storedProviderSessionIDGrants()
        preassignedProviderSessionIDs = Set(storedIDGrants.values)

        let freshIDs = freshRows.map(\.id)
        if !freshIDs.isEmpty {
            await runBounded(rowIDs: freshIDs) { [weak self] rowID in
                await self?.preflightLocalFacts(
                    rowID: rowID,
                    conflictReasons: conflictReasons,
                    storedIDGrants: storedIDGrants
                )
            }
            await resolvePendingRowsInOneBatch()
            pendingResolutions.removeAll()
        }

        let olderIDs = olderRows.map(\.id)
        if !olderIDs.isEmpty {
            await runBounded(rowIDs: olderIDs) { [weak self] rowID in
                await self?.preflightLocalFacts(
                    rowID: rowID,
                    conflictReasons: conflictReasons,
                    storedIDGrants: storedIDGrants
                )
            }
            await resolvePendingRowsInOneBatch()
            pendingResolutions.removeAll()
        }
        preassignedProviderSessionIDs.removeAll()
    }

    /// A saved identity bypasses recent-history discovery. Conflicting saved
    /// bindings within the same freshness tier remain unresolved; older
    /// unpurged crash rows never veto a unique fresh session.
    private func storedProviderSessionIDGrants() -> [UUID: String] {
        var grants: [UUID: String] = [:]
        var claimed: Set<String> = []
        let freshKeys = freshRows.compactMap { row -> String? in
            guard let id = row.archived.record.effectiveHarnessSessionID else { return nil }
            return conversationKey(id, spec: row.plannedLaunchSpec)
        }
        let olderKeys = olderRows.compactMap { row -> String? in
            guard let id = row.archived.record.effectiveHarnessSessionID else { return nil }
            return conversationKey(id, spec: row.plannedLaunchSpec)
        }
        let freshCounts = Dictionary(freshKeys.map { ($0, 1) }, uniquingKeysWith: +)
        let olderCounts = Dictionary(olderKeys.map { ($0, 1) }, uniquingKeysWith: +)
        for row in rows {
            let tierCounts = row.isFresh ? freshCounts : olderCounts
            guard [.claude, .codex, .opencode, .antigravity].contains(row.plannedLaunchSpec.runtime),
                  let id = row.archived.record.effectiveHarnessSessionID,
                  HolyRestoreCommandBuilder.resumeArguments(runtime: row.plannedLaunchSpec.runtime, providerSessionID: id) != nil,
                  tierCounts[conversationKey(id, spec: row.plannedLaunchSpec)] == 1,
                  claimed.insert(conversationKey(id, spec: row.plannedLaunchSpec)).inserted else { continue }
            grants[row.id] = id
        }
        return grants
    }

    /// Conversation ids already spent by stored-id rows this preflight pass.
    /// The batch assignment must never hand one of these to a fallback row.
    private var preassignedProviderSessionIDs: Set<String> = []

    private func conversationKey(_ id: String, spec: HolySessionLaunchSpec) -> String {
        [HolyRestoreAttempt.host(spec), spec.runtime.rawValue, id.lowercased()].joined(separator: "|")
    }

    /// Identity collisions visible from the plan itself: two rows targeting
    /// the same tmux session name, or a roster session (with a different
    /// Holy UUID) already owning a row's name.
    private func planConflictReasons() -> [UUID: String] {
        var rowIDsBySessionName: [String: [UUID]] = [:]
        for row in rows {
            guard let sessionName = row.plannedLaunchSpec.tmux?.normalized.sessionName else { continue }
            let key = [HolyRestoreAttempt.host(row.plannedLaunchSpec), row.plannedLaunchSpec.tmux?.socketName ?? "default", sessionName].joined(separator: "|")
            rowIDsBySessionName[key, default: []].append(row.id)
        }

        var reasons: [UUID: String] = [:]
        for (sessionName, rowIDs) in rowIDsBySessionName {
            if rowIDs.count > 1 {
                for rowID in rowIDs {
                    reasons[rowID] = "Another interrupted session targets the same tmux identity (\(sessionName))."
                }
                continue
            }
            if let rowID = rowIDs.first,
                let row = rows.first(where: { $0.id == rowID }),
                adapter.rosterOwnsTarget(row.plannedLaunchSpec),
                !adapter.rosterOwnsSession(withHolyID: row.archived.sourceSessionID) {
                reasons[rowID] = "A different roster session already owns tmux identity \(sessionName)."
            }
        }
        return reasons
    }

    /// One row's question awaiting the batch resolver, with the local facts
    /// already gathered so the final verdict is a pure mapping.
    private struct PendingResolution {
        let rowID: UUID
        let workingDirectory: String
        let harness: String
        let nearUnixSeconds: Int
        var context: HolyRestorePreflightContext
    }

    private var pendingResolutions: [UUID: PendingResolution] = [:]
    private var serverGlobalPathTasks: [String: Task<String?, Never>] = [:]
    private var localExecutableTasks: [String: Task<HolyRestoreExecutableDiscovery, Never>] = [:]

    private func discoverExecutable(
        _ name: String,
        spec: HolySessionLaunchSpec
    ) async -> HolyRestoreExecutableDiscovery {
        if spec.transport.isRemote {
            return (try? await environment.discoverExecutable(name, on: spec)) ?? .missing
        }
        let socketName = spec.tmux?.normalized.socketName
        let socketKey = socketName ?? ""
        let execKey = "\(socketKey)|\(name)"
        if let existing = localExecutableTasks[execKey] {
            return await existing.value
        }
        let pathQuery: Task<String?, Never>
        if let existingPath = serverGlobalPathTasks[socketKey] {
            pathQuery = existingPath
        } else {
            let tmux = self.tmux
            pathQuery = Task { await tmux.serverGlobalPath(socketName: socketName) }
            serverGlobalPathTasks[socketKey] = pathQuery
        }
        let environment = self.environment
        let task = Task { await environment.discoverExecutable(name, tmuxServerPath: pathQuery.value) }
        localExecutableTasks[execKey] = task
        return await task.value
    }

    private func preflightLocalFacts(
        rowID: UUID,
        conflictReasons: [UUID: String],
        storedIDGrants: [UUID: String]
    ) async {
        guard let index = rows.firstIndex(where: { $0.id == rowID }) else { return }
        let row = rows[index]
        if row.plannedLaunchSpec.restoreAttempt?.route == .rekey {
            await confirmRekey(rowID: rowID, attach: false)
            return
        }
        // Explicit choices and dispatched rows survive a preflight refresh.
        guard row.selectedCandidateIDs.isEmpty else { return }
        updateRow(rowID) { $0.phase = .preflighting }

        if let conflict = conflictReasons[rowID] {
            updateRow(rowID) { $0.state = .conflict(conflict); $0.phase = .ready }
            return
        }

        let spec = row.plannedLaunchSpec
        let runtime = spec.runtime
        // Re-resolved every pass, not read off the plan: a directory the
        // user recreated between retries must count the moment it exists.
        let resolution: HolyRestoreWorkingDirectoryResolution
        do { resolution = try await checkedWorkingDirectory(for: row) } catch {
            updateRow(rowID) { $0.state = .blocked("The execution host could not verify the project directory: \(error.localizedDescription)"); $0.phase = .ready }
            return
        }
        updateRow(rowID) { $0.workingDirectoryResolution = resolution }
        let workingDirectory = resolution.path

        var context = HolyRestorePreflightContext(
            hostSupported: !spec.transport.isRemote || spec.transport.normalized.sshDestination != nil,
            workingDirectoryExists: resolution.hasRecordedDirectory ? (workingDirectory != nil) : nil,
            workingDirectory: workingDirectory,
            executable: nil,
            resolveOutcome: nil,
            liveness: nil,
            conflictReason: conflictReasons[rowID],
            workingDirectoryResolution: resolution
        )

        if context.hostSupported {
            let target = await tmux.target(for: spec)
            context.liveness = target.liveness
            context.expectedConversationID = row.archived.record.effectiveHarnessSessionID
            context.liveIdentity = target.liveIdentity
            context.liveIdentityFailure = target.identityFailure
            if let identity = target.identity { updateRow(rowID) { $0.plannedLaunchSpec.tmux?.observedIdentity = identity } }
        }

        if runtime != .shell, context.liveness != .present {
            context.executable = await discoverExecutable(runtime.executableName, spec: spec)
        }

        // Only provider rows that pass every local gate go to the resolver;
        // everything else already has its final verdict in the local facts.
        let needsResolution = runtime != .shell
            && context.hostSupported
            && context.conflictReason == nil
            && (context.liveness == .absent || context.liveness == nil)
            && context.workingDirectoryExists == true
            && context.executable?.isFound == true
            && workingDirectory != nil

        if needsResolution, let workingDirectory {
            // Identity short-circuit: a live-captured provider session id
            // answers the resolver's question outright. It flows through the
            // same synthesized resolve outcome the batch resolver would
            // produce, so the preflight precedence law (conflict, liveness,
            // cwd, executable) has already gated it above and stays one
            // total function.
            if let storedID = storedIDGrants[rowID] {
                context.resolveOutcome = .resolved(.init(
                    matched: true,
                    providerSessionID: storedID,
                    harness: runtime.rawValue,
                    runtime: runtime.rawValue,
                    projectPath: workingDirectory,
                    resumeCommand: nil,
                    confidence: .exact,
                    candidates: []
                ))
                let state = HolyRestorePreflight.rowState(runtime: runtime, context: context)
                updateRow(rowID) {
                    $0.state = state
                    $0.phase = .ready
                }
                return
            }

            if row.archived.record.effectiveHarnessSessionID != nil || spec.recoveryIdentity != nil {
                updateRow(rowID) {
                    $0.state = .blocked("The saved conversation identity is malformed, contradictory, or claimed by another recovery row. Select a verified target before restoring.")
                    $0.phase = .ready
                }
                return
            }

            if spec.transport.isRemote {
                updateRow(rowID) {
                    $0.state = .blocked("No exact conversation identity is saved for this execution host. Select its conversation in the host's Archive; local history cannot identify it.")
                    $0.phase = .ready
                }
                return
            }

            // The row keeps phase .preflighting (rendered "Checking…") and a
            // blocked state, so a mid-preflight Restore skips it honestly.
            pendingResolutions[rowID] = .init(
                rowID: rowID,
                workingDirectory: workingDirectory,
                harness: runtime.rawValue,
                nearUnixSeconds: Int(row.archived.lastActivityAt.timeIntervalSince1970),
                context: context
            )
            return
        }

        let state = HolyRestorePreflight.rowState(runtime: runtime, context: context)
        updateRow(rowID) {
            $0.state = state
            $0.phase = .ready
        }
    }

    /// Stage two: one resolve-batch call for every pending row, then global
    /// unique assignment. On resolver failure every pending row degrades to
    /// a retryable blocked state — nothing restores blind.
    private func resolvePendingRowsInOneBatch() async {
        // Preserve sheet order for positional resolver replies. Each row sees
        // first and the result is deterministic across runs.
        let pending = rows.compactMap { pendingResolutions[$0.id] }
        guard !pending.isEmpty else { return }

        let outcome = await batchResolver.resolveBatch(pending.map {
            .init(cwd: $0.workingDirectory, harness: $0.harness, near: $0.nearUnixSeconds)
        })

        switch outcome {
        case let .resolverUnavailable(reason):
            Self.logger.error(
                "preflight: resolver unavailable for \(pending.count) rows: \(reason, privacy: .public)"
            )
            for item in pending {
                finalizePendingRow(item, resolveOutcome: .resolverUnavailable(reason))
            }
        case let .resolved(results):
            // POSITIONAL pairing is the contract: results[i] answers
            // requests[i], duplicates included. Coordinates cannot key the
            // match — the CLI canonicalizes the echoed harness ("claude" in,
            // "claude-code" out), and two same-cwd rows are two distinct
            // questions. A count mismatch is a contract violation, and
            // fail-closed beats guessing which row lost its answer.
            guard results.count == pending.count else {
                let reason = "resolve-batch returned \(results.count) results for \(pending.count) requests."
                for item in pending {
                    finalizePendingRow(item, resolveOutcome: .resolverUnavailable(reason))
                }
                return
            }

            // Rows whose result carries a per-request error are blocked
            // (retryable), never demoted to shell-only: "the resolver could
            // not answer" is not "no history exists".
            var assignmentRows: [HolyRestoreAssignment.Row] = []
            var errorsByRowID: [UUID: String] = [:]
            for (item, result) in zip(pending, results) {
                if let error = result.error {
                    errorsByRowID[item.rowID] = error
                    continue
                }
                let expectedHarness = item.harness == "claude" ? "claude-code" : item.harness
                guard result.cwd == item.workingDirectory, result.runtime == item.harness,
                      [item.harness, expectedHarness].contains(result.harness) else {
                    errorsByRowID[item.rowID] = "History returned a different project or runtime. No candidate was accepted."
                    continue
                }
                assignmentRows.append(.init(
                    id: item.rowID,
                    lastActivityUnixSeconds: item.nearUnixSeconds,
                    candidates: result.candidates.filter { candidate in
                        guard let row = rows.first(where: { $0.id == item.rowID }) else { return false }
                        return !conversationIsClaimed(candidate.id, excluding: row)
                    }
                ))
            }

            var verdicts = HolyRestoreAssignment.assign(
                rows: assignmentRows,
                spentProviderSessionIDs: preassignedProviderSessionIDs
            )
            // Preserve global identity exclusions, but never grant an automatic
            // match from history outside the lookup window, even for one result.
            for row in assignmentRows where row.candidates.contains(where: \.isFallbackOutsideWindow) {
                switch verdicts[row.id] {
                case let .exact(id):
                    verdicts[row.id] = .ambiguous(candidates: row.candidates.filter { $0.id == id })
                case let .ambiguous(candidates):
                    verdicts[row.id] = .ambiguous(candidates: candidates.sorted {
                        $0.timestampEnd == $1.timestampEnd ? $0.id < $1.id : $0.timestampEnd > $1.timestampEnd
                    })
                case .unmatched, nil:
                    break
                }
            }

            for item in pending {
                if let error = errorsByRowID[item.rowID] {
                    finalizePendingRow(item, resolveOutcome: .resolverUnavailable(error))
                    continue
                }
                finalizePendingRow(
                    item,
                    resolveOutcome: .resolved(resolution(
                        for: verdicts[item.rowID] ?? .unmatched,
                        item: item
                    ))
                )
            }
            assertUniqueExactAssignments()
        }
    }

    private func finalizePendingRow(
        _ item: PendingResolution,
        resolveOutcome: HolyRestoreResolveOutcome
    ) {
        guard let row = rows.first(where: { $0.id == item.rowID }) else { return }
        var context = item.context
        context.resolveOutcome = resolveOutcome
        let state = HolyRestorePreflight.rowState(
            runtime: row.plannedLaunchSpec.runtime,
            context: context
        )
        updateRow(item.rowID) {
            $0.state = state
            $0.phase = .ready
        }
    }

    /// Bridges an assignment verdict back into the resolve-outcome shape the
    /// preflight matrix speaks, so the precedence law and its tests stay one
    /// total function.
    private func resolution(
        for verdict: HolyRestoreAssignmentVerdict,
        item: PendingResolution
    ) -> HolyRestoreResolution {
        switch verdict {
        case let .exact(providerSessionID):
            return .init(
                matched: true,
                providerSessionID: providerSessionID,
                harness: item.harness,
                runtime: item.harness,
                projectPath: item.workingDirectory,
                resumeCommand: nil,
                confidence: .exact,
                candidates: []
            )
        case let .ambiguous(candidates):
            return .init(
                matched: false,
                providerSessionID: nil,
                harness: item.harness,
                runtime: item.harness,
                projectPath: item.workingDirectory,
                resumeCommand: nil,
                confidence: .ambiguous,
                candidates: candidates
            )
        case .unmatched:
            return .init(
                matched: false,
                providerSessionID: nil,
                harness: item.harness,
                runtime: item.harness,
                projectPath: item.workingDirectory,
                resumeCommand: nil,
                confidence: .none,
                candidates: []
            )
        }
    }

    /// Debug backstop for the uniqueness law. The assignment algorithm and
    /// the pickCandidates guard enforce it structurally; this catches any
    /// future regression the moment it happens instead of in the operator's roster.
    private func assertUniqueExactAssignments() {
        var seen: Set<String> = []
        for row in rows {
            var ids = Array(row.selectedCandidateIDs.dropFirst())
            if case let .exactResume(id) = row.state { ids.append(id) }
            for id in ids {
                assert(
                    seen.insert(conversationKey(id, spec: row.plannedLaunchSpec)).inserted,
                    "Two restore rows carry the same conversation id (\(id))."
                )
            }
        }
    }

    // MARK: - Restore

    /// Restores every fresh-batch parent row directly into the sidebar roster.
    func restoreAll() async {
        Self.logger.error(
            "restoreAll: parents=\(self.freshParentRows.count) preflighting=\(self.isPreflighting) restoring=\(self.isRestoring)"
        )
        await restore(rowIDs: freshParentRows.map(\.id), attach: true, trigger: .restoreAll)
    }

    /// Restores the selected rows and attaches each one into the sidebar roster.
    func restoreSelected() async {
        Self.logger.error(
            "restoreSelected: selected=\(self.rows.filter(\.isSelected).count) preflighting=\(self.isPreflighting) restoring=\(self.isRestoring)"
        )
        await restore(rowIDs: rows.filter(\.isSelected).map(\.id), attach: true, trigger: .restoreSelected)
    }

    /// The older crash group currently mid-restore, so its header can show
    /// progress in place. Nil the moment the batch settles.
    @Published private(set) var restoringCrashGroupKey: HolyRestoreCrashGroupKey?

    /// Restores one older crash's parent rows into the sidebar roster.
    func restoreCrashGroup(key: HolyRestoreCrashGroupKey) async {
        guard let section = olderCrashSections.first(where: { $0.key == key }),
              !section.parentRows.isEmpty else {
            return
        }
        restoringCrashGroupKey = key
        defer { restoringCrashGroupKey = nil }
        await restore(rowIDs: section.parentRows.map(\.id), attach: true, trigger: .restoreShutdownGroup)
    }

    func retry(rowID: UUID) async {
        await restore(rowIDs: [rowID], attach: true, trigger: .retry)
    }

    /// Restores (or adopts, when already live) one row and attaches it to the roster.
    func attach(rowID: UUID) async {
        await restore(rowIDs: [rowID], attach: true, trigger: .attach)
    }

    /// Only the separate confirmation dialog calls this. Batch Restore and Retry
    /// can observe a saved attempt, but can never dispatch a second replacement.
    func rekey(rowID: UUID, expectedConversationID: String, confirmed: HolyRestoreLiveIdentity) async {
        guard !isRestoring, !isPreflighting,
              let row = rows.first(where: { $0.id == rowID }),
              row.state == .rekeyRequired(expected: expectedConversationID, observed: confirmed),
              row.plannedLaunchSpec.restoreAttempt == nil else { return }
        isRestoring = true
        defer { isRestoring = false }
        let startedAt = Date(), runID = UUID()
        do {
            guard storedProviderSessionIDGrants()[rowID] == expectedConversationID,
                  planConflictReasons()[rowID] == nil,
                  !adapter.rosterOwnsConversation(expectedConversationID, spec: row.plannedLaunchSpec),
                  !adapter.rosterOwnsTarget(row.plannedLaunchSpec) else {
                updateRow(rowID) { $0.phase = .failed("The saved conversation or target is already claimed. Clear its roster attachment before re-keying.") }
                return
            }
            let target = await tmux.target(for: row.plannedLaunchSpec)
            guard target.liveness == .present, target.identityFailure == nil,
                  target.liveIdentity == confirmed else {
                updateRow(rowID) { $0.state = .blocked("The live pane changed after confirmation. Refresh its identity before re-keying."); $0.phase = .ready }
                return
            }
            var spec = row.plannedLaunchSpec
            if let identity = target.identity { spec.tmux?.observedIdentity = identity }
            let resolution = try await checkedWorkingDirectory(for: row)
            guard let directory = resolution.path else {
                updateRow(rowID) { $0.phase = .failed(resolution.missingReason) }
                return
            }
            let executable = await discoverExecutable(spec.runtime.executableName, spec: spec)
            guard executable.isFound,
                  let command = HolyRestoreCommandBuilder.renderedResumeCommand(runtime: spec.runtime,
                    providerSessionID: expectedConversationID, executablePath: executable.pinnedArgvPath) else {
                updateRow(rowID) { $0.phase = .failed("The execution host cannot resume the saved conversation.") }
                return
            }
            spec.command = command
            spec.workingDirectory = directory
            spec.providerSessionID = expectedConversationID
            spec.initialInput = nil
            let attempt = HolyRestoreAttempt(route: .rekey, spec: spec, providerSessionID: expectedConversationID,
                originalLaunchDirectory: row.archived.record.launchSpec.workingDirectory)
            spec.restoreAttempt = attempt
            try persistRecoverySpec(rowID: rowID, spec: spec)
            updateRow(rowID) { $0.route = .rekey; $0.phase = .restoring; $0.workingDirectoryResolution = resolution }
            try recordRun(id: runID, startedAt: startedAt, trigger: .rekey, attach: true, rowIDs: [rowID], pending: true)
            switch await tmux.rekey(spec: spec, confirmed: confirmed, attempt: attempt) {
            case let .unknown(reason):
                updateRow(rowID) { $0.phase = .unconfirmed(reason) }
            case let .notApplied(reason):
                // A positive refusal receipt proves no kill occurred. Save that
                // receipt before allowing a new, separately confirmed attempt.
                updateRow(rowID) { $0.phase = .failed(reason) }
                try recordRun(id: runID, startedAt: startedAt, trigger: .rekey, attach: true, rowIDs: [rowID])
                spec.restoreAttempt = nil
                try persistRecoverySpec(rowID: rowID, spec: spec)
                updateRow(rowID) { $0.state = .blocked(reason + " Refresh to inspect the current conversation."); $0.phase = .ready }
                return
            case .dispatched:
                await confirmRekey(rowID: rowID, attach: true)
            }
            try recordRun(id: runID, startedAt: startedAt, trigger: .rekey, attach: true, rowIDs: [rowID])
        } catch {
            updateRow(rowID) { $0.phase = .failed(error.localizedDescription) }
        }
    }

    private func confirmRekey(rowID: UUID, attach: Bool) async {
        guard let row = rows.first(where: { $0.id == rowID }),
              var attempt = row.plannedLaunchSpec.restoreAttempt, attempt.route == .rekey else { return }
        guard attempt.matches(row.plannedLaunchSpec) else {
            updateRow(rowID) { $0.phase = .failed("The saved re-key target changed. No replacement will be repeated.") }
            return
        }
        let observation = await tmux.observeRecovery(spec: row.plannedLaunchSpec, attempt: attempt)
        attempt.observation = observation
        var spec = row.plannedLaunchSpec
        spec.restoreAttempt = attempt
        do { try persistRecoverySpec(rowID: rowID, spec: spec) } catch {
            updateRow(rowID) { $0.phase = .failed(error.localizedDescription) }
            return
        }
        updateRow(rowID) { $0.route = .rekey }
        switch observation.outcome {
        case .confirmed:
            guard let id = attempt.providerSessionID else { return }
            updateRow(rowID) { $0.state = .exactResume(providerSessionID: id) }
            adopt(rowID: rowID, attach: attach, outcome: .rekey)
        case .unconfirmed:
            updateRow(rowID) { $0.phase = .unconfirmed(observation.reason) }
        case .rejected, .absent, .conflict:
            updateRow(rowID) { $0.phase = .failed(observation.reason) }
        }
    }

    /// Applied at both adoption entry points, not just preflight: a different
    /// conversation can appear while the sheet is open or creation is pending.
    private func refuseMismatchedTarget(_ target: HolyRestoreTarget, row: HolyRestoreRow, expected: String?) -> Bool {
        guard row.plannedLaunchSpec.runtime != .shell else { return false }
        if let failure = target.identityFailure {
            updateRow(row.id) { $0.state = .blocked(failure); $0.phase = .ready }
            return true
        }
        if let expected, let live = target.liveIdentity,
           live.runtime != row.plannedLaunchSpec.runtime || live.conversationID != expected {
            updateRow(row.id) { $0.state = .rekeyRequired(expected: expected, observed: live); $0.phase = .ready }
            return true
        }
        return false
    }

    func setSelected(_ selected: Bool, rowID: UUID) {
        updateRow(rowID) { $0.isSelected = selected }
    }

    /// Deletes every older archived record and drops those rows from the
    /// sheet. This boot's interruptions are untouched — the one thing the
    /// surface exists to protect is never in range of this button.
    @discardableResult
    func clearOlderInterruptions() -> Int {
        let archiveIDs = olderRows.map(\.id)
        guard !archiveIDs.isEmpty else { return 0 }
        HolyGitHubInboxSource.logger.error(
            "lifecycle: clearOlderInterruptions (restore-sheet Clear) deleting \(archiveIDs.count) archives"
        )
        adapter.deleteArchives(archiveIDs: archiveIDs)
        rows.removeAll { !$0.isFresh }
        return archiveIDs.count
    }

    /// Bulk selection for Select All / Select None.
    func setSelection(_ selected: Bool, rowIDs: [UUID]) {
        let targets = Set(rowIDs)
        for index in rows.indices where targets.contains(rows[index].id) {
            rows[index].isSelected = selected
        }
    }

    func availableCandidates(rowID: UUID) -> [HolyRestoreResolveCandidate] {
        guard let row = rows.first(where: { $0.id == rowID }) else { return [] }
        let candidates: [HolyRestoreResolveCandidate]
        if case let .ambiguous(matches) = row.state {
            candidates = matches
        } else {
            candidates = row.historyCandidates
        }
        return candidates.filter { !conversationIsClaimed($0.id, excluding: row) }
    }

    private func conversationIsClaimed(_ id: String, excluding row: HolyRestoreRow) -> Bool {
        if adapter.rosterOwnsConversation(id, spec: row.plannedLaunchSpec) { return true }
        return rows.contains { other in
            guard other.id != row.id,
                  conversationKey(id, spec: other.plannedLaunchSpec) == conversationKey(id, spec: row.plannedLaunchSpec) else { return false }
            return other.state == .exactResume(providerSessionID: id)
                || other.selectedCandidateIDs.contains(id)
                || other.archived.record.effectiveHarnessSessionID == id
        }
    }

    /// Validates the complete choice atomically. Picking never launches anything.
    @discardableResult
    func pickCandidates(rowID: UUID, candidateIDs: [String]) -> Bool {
        guard !isRestoring, !isPreflighting,
              let row = rows.first(where: { $0.id == rowID }),
              row.phase == .ready,
              let primary = candidateIDs.first,
              Set(candidateIDs).count == candidateIDs.count else { return false }
        let candidates = availableCandidates(rowID: rowID)
        guard candidateIDs.allSatisfy({ id in
            candidates.contains { $0.id == id }
                && HolyRestoreCommandBuilder.resumeArguments(runtime: row.plannedLaunchSpec.runtime, providerSessionID: id) != nil
        }) else { return false }
        updateRow(rowID) {
            if case let .ambiguous(matches) = row.state { $0.historyCandidates = matches }
            $0.selectedCandidateIDs = candidateIDs
            $0.state = .exactResume(providerSessionID: primary)
            $0.route = .selectedHistory
            $0.isSelected = true
        }
        assertUniqueExactAssignments()
        return true
    }

    /// Rows a restore pass skipped because they still require user input or a path fix.
    @Published private(set) var lastRestoreSkippedCount = 0

    private func restore(
        rowIDs: [UUID],
        attach: Bool,
        trigger: HolyRestoreRunRecord.Trigger
    ) async {
        guard !isRestoring else {
            Self.logger.error("restore: REJECTED — a previous restore pass is still running")
            return
        }
        isRestoring = true
        defer { isRestoring = false }

        lastRestoreSkippedCount = rowIDs.reduce(into: 0) { count, rowID in
            guard let row = rows.first(where: { $0.id == rowID }) else { return }
            if case .ambiguous = row.state {
                count += 1
            } else if !row.state.isActionable {
                count += 1
            }
        }

        let startedAt = Date()
        let runID = UUID()
        await runBounded(rowIDs: rowIDs) { [weak self] rowID in
            await self?.restoreOne(rowID: rowID, attach: attach)
            await self?.launchSelectedSiblings(rowID: rowID)
        }
        try? recordRun(id: runID, startedAt: startedAt, trigger: trigger, attach: attach, rowIDs: rowIDs)
    }

    /// One durable receipt per pass for the run history view.
    private func recordRun(
        id: UUID,
        startedAt: Date,
        trigger: HolyRestoreRunRecord.Trigger,
        attach: Bool,
        rowIDs: [UUID],
        pending: Bool = false
    ) throws {
        let results: [HolyRestoreRunRecord.RowResult] = rowIDs.compactMap { rowID in
            guard let row = rows.first(where: { $0.id == rowID }) else { return nil }
            var outcome: HolyRestoreRunRecord.Outcome
            switch row.phase {
            case let .restored(attached):
                outcome = .conversationResumed(attached: attached)
            case let .existingAttached(attached):
                outcome = .existingAttached(attached: attached)
            case let .shellRecreated(attached):
                outcome = .shellRecreated(attached: attached)
            case let .unconfirmed(reason):
                outcome = .unconfirmed(reason)
            case let .failed(reason):
                outcome = .failed(reason)
            case .pending, .preflighting, .ready, .restoring:
                outcome = pending ? .unconfirmed("Recovery request recorded.") : .skipped(row.state.skipSummary)
            }
            if let reason = row.siblingLaunchError {
                outcome = .failed("Primary attached; \(row.launchedSiblings.count) sibling launches requested. \(reason)")
            }
            var providerSessionID: String?
            if case let .exactResume(id) = row.state {
                providerSessionID = id
            }
            return .init(
                archiveID: row.id,
                sourceSessionID: row.archived.sourceSessionID,
                title: row.archived.title,
                runtime: row.archived.record.launchSpec.runtime.rawValue,
                workingDirectory: row.workingDirectoryResolution.path,
                providerSessionID: providerSessionID,
                outcome: outcome,
                route: row.route,
                executionHost: HolyRestoreAttempt.host(row.plannedLaunchSpec),
                attempt: row.plannedLaunchSpec.restoreAttempt
            )
        }
        guard !results.isEmpty else { return }

        let record = HolyRestoreRunRecord(
            id: id,
            startedAt: startedAt,
            finishedAt: Date(),
            trigger: trigger,
            attach: attach,
            rows: results
        )
        Self.logger.error(
            "restore: run \(trigger.rawValue, privacy: .public) requested=\(record.requestedCount) restored=\(record.restoredCount) failed=\(record.failedCount) skipped=\(record.skippedCount)"
        )
        try adapter.recordRestoreRun(record)
    }

    private func restoreOne(rowID: UUID, attach: Bool) async {
        guard let row = rows.first(where: { $0.id == rowID }) else { return }
        switch row.phase {
        case .restored(attached: true), .existingAttached(attached: true), .shellRecreated(attached: true):
            return
        default:
            break
        }
        if row.plannedLaunchSpec.restoreAttempt?.route == .rekey {
            await confirmRekey(rowID: rowID, attach: attach)
            return
        }
        switch row.state {
        case .ambiguous, .conflict, .blocked, .wrongHost, .missingHistory, .rekeyRequired:
            return
        case .alreadyRestored:
            let target = await tmux.target(for: row.plannedLaunchSpec)
            if target.liveness == .present {
                guard !refuseMismatchedTarget(target, row: row, expected: row.archived.record.effectiveHarnessSessionID) else { return }
                if let identity = target.identity {
                    updateRow(rowID) { $0.plannedLaunchSpec.tmux?.observedIdentity = identity }
                }
                updateRow(rowID) { $0.route = .existingTarget }
                adopt(rowID: rowID, attach: attach, outcome: .existingTarget)
            } else {
                let providerID = row.plannedLaunchSpec.runtime == .shell
                    ? nil
                    : row.archived.record.effectiveHarnessSessionID
                await startRecovery(rowID: rowID, providerSessionID: providerID, attach: attach)
            }
        case let .exactResume(providerSessionID):
            await startRecovery(rowID: rowID, providerSessionID: providerSessionID, attach: attach)
        case .shellOnly:
            await startRecovery(rowID: rowID, providerSessionID: nil, attach: attach)
        }
    }

    private func launchSelectedSiblings(rowID: UUID) async {
        guard let row = rows.first(where: { $0.id == rowID }),
              row.phase == .restored(attached: true) || row.phase == .existingAttached(attached: true) else { return }
        updateRow(rowID) { $0.siblingLaunchError = nil }
        for candidateID in row.selectedCandidateIDs.dropFirst() {
            guard rows.first(where: { $0.id == rowID })?.launchedSiblings[candidateID] == nil else { continue }
            do {
                let resolution = try await checkedWorkingDirectory(for: row)
                guard let directory = resolution.path else { throw SiblingLaunchFailure(reason: resolution.missingReason) }
                let executable = await discoverExecutable(row.plannedLaunchSpec.runtime.executableName, spec: row.plannedLaunchSpec)
                guard executable.isFound,
                      let spec = HolyRestoreCommandBuilder.siblingLaunchSpec(
                          primary: row.plannedLaunchSpec, providerSessionID: candidateID,
                          workingDirectory: directory, executablePath: executable.pinnedArgvPath
                      ) else { throw SiblingLaunchFailure(reason: "The execution host cannot run the sibling resume command.") }
                // Recheck after async preflight, immediately before the normal launch path.
                guard !conversationIsClaimed(candidateID, excluding: row) else {
                    throw SiblingLaunchFailure(reason: "Conversation \(candidateID) is already claimed by another session.")
                }
                guard let sessionID = adapter.launchSibling(spec) else {
                    throw SiblingLaunchFailure(reason: "Could not create sibling \(candidateID). Retry to launch remaining choices.")
                }
                updateRow(rowID) { $0.launchedSiblings[candidateID] = sessionID }
            } catch {
                updateRow(rowID) { $0.siblingLaunchError = error.localizedDescription; $0.isSelected = true }
                return
            }
        }
        updateRow(rowID) { $0.isSelected = false }
    }

    private struct SiblingLaunchFailure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    /// Explicit per-row choice when history is absent or still unselected.
    func recreateShell(rowID: UUID) async {
        guard !isRestoring, let row = rows.first(where: { $0.id == rowID }),
              row.canRecreateShell else { return }
        updateRow(rowID) {
            $0.route = .shellRecreation
            $0.state = .shellOnly
            $0.plannedLaunchSpec.restoreAttempt = nil
            $0.plannedLaunchSpec.runtime = .shell
            $0.plannedLaunchSpec.command = nil
            $0.plannedLaunchSpec.providerSessionID = nil
        }
        await restore(rowIDs: [rowID], attach: true, trigger: .restoreSelected)
    }

    private func startRecovery(rowID: UUID, providerSessionID: String?, attach: Bool) async {
        guard let row = rows.first(where: { $0.id == rowID }) else { return }
        updateRow(rowID) { $0.phase = .restoring }
        var spec = row.plannedLaunchSpec
        spec.restoreAttempt = nil
        do {
            let resolution = try await checkedWorkingDirectory(for: row)
            guard let directory = resolution.path else {
                updateRow(rowID) { $0.phase = .failed(resolution.missingReason) }
                return
            }
            spec.workingDirectory = directory
            updateRow(rowID) { $0.workingDirectoryResolution = resolution }
            if let providerSessionID {
                let executable = await discoverExecutable(spec.runtime.executableName, spec: spec)
                guard executable.isFound,
                      let command = HolyRestoreCommandBuilder.renderedResumeCommand(
                          runtime: spec.runtime,
                          providerSessionID: providerSessionID,
                          executablePath: executable.pinnedArgvPath
                      ) else {
                    updateRow(rowID) { $0.phase = .failed("The execution host cannot run the requested native resume command.") }
                    return
                }
                spec.command = command
            }
            spec.providerSessionID = providerSessionID
            spec.initialInput = nil

            let target = await tmux.target(for: spec)
            switch target.liveness {
            case .present:
                guard !refuseMismatchedTarget(target, row: row, expected: providerSessionID) else { return }
                if let identity = target.identity { spec.tmux?.observedIdentity = identity }
                updateRow(rowID) { $0.plannedLaunchSpec = spec; $0.route = .existingTarget }
                adopt(rowID: rowID, attach: attach, outcome: .existingTarget)
                return
            case let .undetermined(failure):
                updateRow(rowID) { $0.phase = .failed(failure.message) }
                return
            case .absent:
                break
            case nil:
                updateRow(rowID) { $0.phase = .failed("The recovery target has no complete tmux identity.") }
                return
            }

            let route: HolyRestoreAttempt.Route = spec.runtime == .shell ? .shellRecreation : row.route
            if route == .selectedHistory, let providerSessionID,
               conversationIsClaimed(providerSessionID, excluding: row) {
                updateRow(rowID) { $0.phase = .failed("The selected conversation is now claimed by another session.") }
                return
            }
            spec.tmux?.observedIdentity = nil
            if spec.transport.isRemote {
                spec.tmux?.pendingCreateID = UUID()
                try persistRecoverySpec(rowID: rowID, spec: spec)
                let record = HolySessionRecord(
                    id: row.archived.sourceSessionID,
                    launchSpec: spec,
                    harnessSessionID: providerSessionID ?? row.archived.record.harnessSessionID,
                    lastObservedWorkingDirectory: directory
                )
                switch await tmux.createRecovery(record) {
                case let .unconfirmed(reason):
                    updateRow(rowID) { $0.phase = .failed(reason) }
                    return
                case let .created(identity):
                    spec.tmux?.observedIdentity = identity
                    spec.tmux?.pendingCreateID = nil
                    updateRow(rowID) { $0.plannedLaunchSpec = spec }
                    adopt(rowID: rowID, attach: attach, outcome: route)
                }
            } else {
                spec.tmux?.pendingCreateID = nil
                updateRow(rowID) { $0.plannedLaunchSpec = spec }
                if let failureReason = await tmux.createDetached(for: spec) {
                    updateRow(rowID) { $0.phase = .failed(failureReason) }
                    return
                }
                adopt(rowID: rowID, attach: attach, outcome: route)
            }
        } catch {
            updateRow(rowID) { $0.phase = .failed(error.localizedDescription) }
        }
    }

    private func persistRecoverySpec(rowID: UUID, spec: HolySessionLaunchSpec) throws {
        try adapter.persistRecoveryLaunchSpec(archiveID: rowID, launchSpec: spec)
        updateRow(rowID) { $0.plannedLaunchSpec = spec }
    }

    private func adopt(rowID: UUID, attach: Bool, outcome: HolyRestoreAttempt.Route) {
        guard let row = rows.first(where: { $0.id == rowID }) else { return }
        var attached = adapter.rosterOwnsSession(withHolyID: row.archived.sourceSessionID)
        if attach && !attached {
            var spec = row.plannedLaunchSpec
            spec.restoreAttempt = nil
            spec.tmux?.createIfMissing = false
            spec.tmux?.pendingCreateID = nil
            attached = adapter.attachRestoredArchive(archiveID: rowID, launchSpec: spec)
            guard attached else {
                updateRow(rowID) { $0.phase = .failed("The target could not be attached to the roster.") }
                return
            }
        }
        updateRow(rowID) {
            if attached { $0.isSelected = false }
            switch outcome {
            case .existingTarget: $0.phase = .existingAttached(attached: attached)
            case .shellRecreation: $0.phase = .shellRecreated(attached: attached)
            case .savedIdentity, .selectedHistory, .rekey: $0.phase = .restored(attached: attached)
            }
        }
    }

    // MARK: - Helpers

    /// Prefer the observed project. Older paths remain provenance; a missing
    /// recorded project never authorizes an automatic umbrella-directory fallback.
    static func workingDirectoryResolution(
        archived: HolyArchivedSession,
        plannedLaunchSpec: HolySessionLaunchSpec,
        directoryExists: (String) -> Bool
    ) -> HolyRestoreWorkingDirectoryResolution {
        HolyRestoreWorkingDirectoryResolution.resolve(
            lastKnownWorkingDirectory: archived.lastKnownWorkingDirectory ?? archived.record.lastObservedWorkingDirectory,
            launchWorkingDirectory: plannedLaunchSpec.workingDirectory
                ?? archived.record.launchSpec.workingDirectory,
            gitWorktreePath: archived.gitSnapshot?.worktreePath,
            repositoryRoot: plannedLaunchSpec.workspace?.repositoryRoot
                ?? archived.gitSnapshot?.repositoryRoot,
            directoryExists: plannedLaunchSpec.transport.isRemote ? { _ in false } : directoryExists
        )
    }

    private func checkedWorkingDirectory(for row: HolyRestoreRow) async throws -> HolyRestoreWorkingDirectoryResolution {
        let recorded = workingDirectoryResolution(for: row)
        guard row.plannedLaunchSpec.transport.isRemote, let first = recorded.candidates.first else { return recorded }
        let exists = try await environment.directoryExists(first.path, on: row.plannedLaunchSpec)
        return .init(candidates: [.init(path: first.path, source: first.source, exists: exists)] + recorded.candidates.dropFirst())
    }

    private func workingDirectoryResolution(for row: HolyRestoreRow) -> HolyRestoreWorkingDirectoryResolution {
        Self.workingDirectoryResolution(
            archived: row.archived,
            plannedLaunchSpec: row.plannedLaunchSpec,
            directoryExists: environment.directoryExists
        )
    }

    private func updateRow(_ rowID: UUID, _ mutate: (inout HolyRestoreRow) -> Void) {
        guard let index = rows.firstIndex(where: { $0.id == rowID }) else { return }
        mutate(&rows[index])
    }

    /// Runs one async operation per row id with at most
    /// `maxConcurrentRestores` in flight.
    private func runBounded(
        rowIDs: [UUID],
        _ operation: @escaping @Sendable (UUID) async -> Void
    ) async {
        await withTaskGroup(of: Void.self) { group in
            var nextIndex = 0
            while nextIndex < rowIDs.count, nextIndex < Self.maxConcurrentRestores {
                let rowID = rowIDs[nextIndex]
                group.addTask { await operation(rowID) }
                nextIndex += 1
            }
            while await group.next() != nil {
                guard nextIndex < rowIDs.count else { continue }
                let rowID = rowIDs[nextIndex]
                group.addTask { await operation(rowID) }
                nextIndex += 1
            }
        }
    }
}

// MARK: - Production services

/// Real tmux control built on the sanctioned lifecycle primitives and the
/// detached-create script. Never synthesizes identity, never attaches.
struct HolyRestoreTmuxService: HolyRestoreTmuxControlling {
    static let createTimeout: TimeInterval = 20
    var isolation: HolyRestoreTestIsolation?

    func liveness(for identity: HolyTmuxLiveIdentity) async -> HolyTmuxLiveness {
        if let reason = HolyRestoreTestIsolation.refusal(isolation, socket: identity.socketName, session: identity.sessionName) {
            return .undetermined(.init(stage: .probe, socketName: identity.socketName, target: identity.sessionName,
                stderr: reason, underlyingDescription: nil))
        }
        return Self.restoreLiveness(
            await HolyTmuxLifecycleService.verifyLiveIdentity(identity),
            identity: identity
        )
    }

    /// After a reboot no tmux server exists, so every probe of a local
    /// identity reports `.serverAbsent`. For restore that is the expected
    /// starting state, not a blocker: the next step creates the session, and
    /// tmux refuses a duplicate name if a server turns out to hold it.
    /// Remote identities and every other failure keep their uncertainty.
    static func restoreLiveness(
        _ observed: HolyTmuxLiveness,
        identity: HolyTmuxLiveIdentity
    ) -> HolyTmuxLiveness {
        guard case let .undetermined(failure) = observed,
              failure.stage == .serverAbsent,
              !identity.transport.isRemote else {
            return observed
        }
        return .absent
    }

    func serverGlobalPath(socketName: String?) async -> String? {
        if HolyRestoreTestIsolation.isTesting {
            guard let isolation,
                  isolation.refusal(socket: socketName, session: isolation.sessionNames.first) == nil else { return nil }
        }
        return await HolyTmuxServerEnvironment.globalPath(socketName: socketName)
    }

    func createDetached(for launchSpec: HolySessionLaunchSpec) async -> String? {
        if let reason = HolyRestoreTestIsolation.refusal(isolation,
            socket: launchSpec.tmux?.socketName, session: launchSpec.tmux?.sessionName) { return reason }
        if launchSpec.runtime == .antigravity {
            do {
                try await HolyAntigravityLaunch.requireReady(command: launchSpec.command ?? "",
                    directory: launchSpec.workingDirectory ?? "", remoteHost: launchSpec.transport.isRemote ? launchSpec.transport.normalized.sshDestination : nil,
                    environment: launchSpec.environment, socketName: launchSpec.tmux?.socketName)
            } catch { return error.localizedDescription }
        }
        guard let command = HolyTmuxCommandBuilder.detachedCreateCommand(for: launchSpec) else {
            return "The session has no complete local tmux identity to create."
        }

        let result = await HolyRestoreProcessRunner.run(
            executablePath: command.executablePath,
            arguments: command.arguments,
            timeout: Self.createTimeout,
            environment: HolyTmuxLifecycleService.scrubbedTmuxEnvironment(
                ProcessInfo.processInfo.environment
            )
        )

        switch result {
        case let .failure(reason):
            return reason
        case let .success(output):
            guard output.exitCode == 0 else {
                let detail = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                return detail.isEmpty
                    ? "tmux session creation exited with status \(output.exitCode)."
                    : detail
            }
            return nil
        }
    }
}

struct HolyRestoreEnvironmentProbe: HolyRestoreEnvironmentProbing {
    func directoryExists(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    /// Same bound the resolver client's PATH probe uses: a login shell that
    /// hasn't produced `command -v` output in 15s is wedged on rc files or a
    /// network mount, and preflight must not hang the sheet behind it.
    private static let pathProbeTimeoutSeconds: TimeInterval = 15

    /// Layered discovery, strongest evidence first:
    ///
    /// 1. The live tmux server's own PATH. A hit here is the runtime's own
    ///    answer, so the bare name is kept in argv.
    /// 2. Known tool directories — nvm (every installed version, newest
    ///    first), volta, bun, the opencode installer, pyenv, ~/.local/bin,
    ///    homebrew. These initialize in `.zshrc`, which neither a Dock launch
    ///    nor a login shell ever sources, so a hit must be pinned absolute.
    /// 3. A login-shell `command -v`. Its PATH is the app's, not the pane's,
    ///    so a hit is pinned absolute too.
    ///
    /// Only when all three miss does the row fail — and then it fails naming
    /// what was searched.
    func discoverExecutable(
        _ name: String,
        tmuxServerPath: String?
    ) async -> HolyRestoreExecutableDiscovery {
        // Names come from HolySessionRuntime raw values, but stay defensive:
        // this string lands inside a login-shell command line.
        guard HolyRestoreExecutableSearch.isSafeExecutableName(name) else { return .missing }

        let isExecutable = { FileManager.default.isExecutableFile(atPath: $0) }

        if let tmuxServerPath,
           let path = HolyRestoreExecutableSearch.resolve(
               name: name,
               inSearchPath: tmuxServerPath,
               isExecutable: isExecutable
           ) {
            return .tmuxServerPath(path)
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = HolyRestoreExecutableSearch.wellKnownCandidates(
            name: name,
            home: home,
            nvmVersionDirectoryNames: Self.nvmVersionDirectoryNames(home: home),
            cursorVersionDirectoryNames: (try? FileManager.default.contentsOfDirectory(
                atPath: "\(home)/.local/share/cursor-agent/versions"
            )) ?? []
        )
        if let path = candidates.first(where: isExecutable) {
            return .wellKnownDirectory(path)
        }

        if name == "cursor-agent" {
            let aliases = ["\(home)/.local/bin/agent"] + (tmuxServerPath ?? "").split(separator: ":").compactMap {
                $0.hasPrefix("/") ? "\($0)/agent" : nil
            }
            if let alias = aliases.first(where: {
                isExecutable($0) && HolyRestoreExecutableSearch.isCursorAlias(
                    resolvedPath: URL(fileURLWithPath: $0).resolvingSymlinksInPath().path, home: home
                )
            }) { return .wellKnownDirectory(alias) }
        }

        let result = await HolyRestoreProcessRunner.run(
            executablePath: "/bin/zsh",
            arguments: ["-lc", "command -v \(name)"],
            timeout: Self.pathProbeTimeoutSeconds
        )
        if case let .success(output) = result, output.exitCode == 0 {
            let path = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            // Builtins/aliases can answer `command -v` with a non-path word;
            // only an absolute executable path is worth baking into argv.
            if path.hasPrefix("/"), isExecutable(path) {
                return .loginShell(path)
            }
        }
        return .missing
    }

    /// Every node version nvm has installed. Unordered here; the search orders
    /// them newest-first and searches all of them, because probing only the
    /// newest hides a tool installed under an older one.
    private static func nvmVersionDirectoryNames(home: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(
            atPath: "\(home)/.nvm/versions/node"
        )) ?? []
    }
}
