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
    /// Persists a planned or restored launch spec back onto the archived
    /// record so identities stay stable across retries and app relaunches.
    func persistPlannedLaunchSpec(archiveID: UUID, launchSpec: HolySessionLaunchSpec)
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
    func recordRestoreRun(_ run: HolyRestoreRunRecord)
}

extension HolyRestoreWorkspaceAdapting {
    var lastShutdown: HolyRestoreShutdownEvent? { nil }
    func recordRestoreRun(_ run: HolyRestoreRunRecord) {}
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

/// Orchestrates crash restore: plan from cold-boot archives, preflight local
/// facts per row, resolve every provider row's conversation through ONE
/// batch call with globally unique assignment, create detached tmux
/// sessions in bounded batches, and adopt instead of duplicating on every
/// retry. The identity guarantee is the argv: restore launches
/// `claude --resume <exact id>` as an argument array, and a provider that
/// accepts it has resumed exactly that conversation — no post-restore
/// re-resolve exists, because re-resolving near "now" against a forked
/// session file can only lie in both directions.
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
        lastRestoreSkippedCount = 0
        let batch = adapter.restoreCandidateBatch
        Self.logger.error(
            "plan: fresh=\(batch.fresh.count) parents=\(batch.freshParentCount) older=\(batch.older.count)"
        )
        let preselectFresh = batch.freshParentCount <= Self.freshPreselectionLimit
        rows = batch.fresh.map {
            let isHelper = HolyRestoreProvenance.isHelperSessionTitle($0.title)
            return plannedRow(
                from: $0,
                isFresh: true,
                isSelected: preselectFresh && !isHelper
            )
        } + batch.older.map {
            plannedRow(from: $0, isFresh: false, isSelected: false)
        }
    }

    private func plannedRow(
        from archived: HolyArchivedSession,
        isFresh: Bool,
        isSelected: Bool
    ) -> HolyRestoreRow {
        var planned = archived.record.launchSpec
        if planned.tmux == nil {
            planned.tmux = .holyManagedDefault
        }
        // Restore exists because the session is dead, so the plan is always
        // a CREATE spec. Adopted archives carry attach-only identities
        // (createIfMissing false) that the create guard rightly refuses —
        // an entire sheet of adopted rows once failed on it. Adoption
        // re-normalizes to attach-only after the create (see adopt()).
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

    /// Two-stage preflight. Stage one gathers local facts per row (tmux
    /// liveness, cwd, provider executable) with bounded concurrency; every
    /// row that needs no conversation resolution reaches its final verdict
    /// there and is immediately restorable — a slow resolver never holds the
    /// whole sheet hostage. Stage two ships every remaining question as ONE
    /// resolve-batch subprocess call and assigns candidates to rows
    /// globally, each conversation id spent at most once.
    func runPreflight() async {
        guard !isPreflighting else {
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
        // A fresh pass re-asks the server: it may have been restarted, or
        // started for the first time, since the last preflight.
        serverGlobalPathTasks.removeAll()
        let conflictReasons = planConflictReasons()
        let storedIDGrants = storedProviderSessionIDGrants()
        preassignedProviderSessionIDs = Set(storedIDGrants.values)
        await runBounded(rowIDs: rows.map(\.id)) { [weak self] rowID in
            await self?.preflightLocalFacts(
                rowID: rowID,
                conflictReasons: conflictReasons,
                storedIDGrants: storedIDGrants
            )
        }
        await resolvePendingRowsInOneBatch()
        pendingResolutions.removeAll()
        preassignedProviderSessionIDs.removeAll()
    }

    /// Rows whose archived record carries a live-captured harness session id
    /// (stamped by the agent-state bridge while the pane ran). Identity beats
    /// proximity for every supported provider: these rows never enter the
    /// timestamp assignment at all. Sheet order arbitrates the pathological
    /// duplicate — two archives claiming one conversation — so the first row
    /// keeps the id and the second falls back to the resolver.
    private func storedProviderSessionIDGrants() -> [UUID: String] {
        var grants: [UUID: String] = [:]
        var claimed: Set<String> = []
        for row in rows {
            guard [.claude, .codex, .opencode].contains(row.plannedLaunchSpec.runtime),
                  let id = row.archived.record.effectiveHarnessSessionID,
                  HolyRestoreCommandBuilder.isSafeProviderSessionID(id),
                  claimed.insert(id).inserted else { continue }
            grants[row.id] = id
        }
        return grants
    }

    /// Conversation ids already spent by stored-id rows this preflight pass.
    /// The batch assignment must never hand one of these to a fallback row.
    private var preassignedProviderSessionIDs: Set<String> = []

    /// Identity collisions visible from the plan itself: two rows targeting
    /// the same tmux session name, or a roster session (with a different
    /// Holy UUID) already owning a row's name.
    private func planConflictReasons() -> [UUID: String] {
        var rowIDsBySessionName: [String: [UUID]] = [:]
        for row in rows {
            guard let sessionName = row.plannedLaunchSpec.tmux?.normalized.sessionName else { continue }
            rowIDsBySessionName[sessionName, default: []].append(row.id)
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
               adapter.rosterOwnsTmuxSessionName(sessionName),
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

    /// The in-flight or finished query for one tmux server's global PATH,
    /// memoized per socket for one preflight pass. Every row in a batch shares
    /// one server and the answer costs a subprocess, so 54 rows must not mean
    /// 54 identical queries. Storing the *task* rather than the value makes
    /// this true under the bounded concurrency preflight runs with: rows race
    /// to the cache, but the lookup and the insert both happen on the main
    /// actor with no await between them, so only the first row spawns a query
    /// and the rest await its result.
    /// Keyed by socket name; "" stands for the default socket.
    private var serverGlobalPathTasks: [String: Task<String?, Never>] = [:]

    /// One discovery path for both the check and the launch, so a row can
    /// never pass preflight on evidence the runtime does not share. The
    /// verdict carries where the hit came from, which decides argv.
    private func discoverExecutable(
        _ name: String,
        spec: HolySessionLaunchSpec
    ) async -> HolyRestoreExecutableDiscovery {
        let socketName = spec.tmux?.normalized.socketName
        let cacheKey = socketName ?? ""
        let query: Task<String?, Never>
        if let existing = serverGlobalPathTasks[cacheKey] {
            query = existing
        } else {
            let tmux = self.tmux
            query = Task { await tmux.serverGlobalPath(socketName: socketName) }
            serverGlobalPathTasks[cacheKey] = query
        }
        return await environment.discoverExecutable(name, tmuxServerPath: query.value)
    }

    private func preflightLocalFacts(
        rowID: UUID,
        conflictReasons: [UUID: String],
        storedIDGrants: [UUID: String]
    ) async {
        guard let index = rows.firstIndex(where: { $0.id == rowID }) else { return }
        let row = rows[index]
        updateRow(rowID) { $0.phase = .preflighting }

        // A roster session with this Holy UUID means restore already
        // happened (revival or an earlier adoption). Nothing to probe.
        if adapter.rosterOwnsSession(withHolyID: row.archived.sourceSessionID) {
            updateRow(rowID) {
                $0.state = .alreadyRestored
                $0.phase = .ready
            }
            return
        }

        let spec = row.plannedLaunchSpec
        let runtime = spec.runtime
        // Re-resolved every pass, not read off the plan: a directory the
        // user recreated between retries must count the moment it exists.
        let resolution = workingDirectoryResolution(for: row)
        updateRow(rowID) { $0.workingDirectoryResolution = resolution }
        let workingDirectory = resolution.path

        var context = HolyRestorePreflightContext(
            hostSupported: !spec.transport.normalized.isRemote,
            workingDirectoryExists: resolution.hasRecordedDirectory ? (workingDirectory != nil) : nil,
            workingDirectory: workingDirectory,
            executable: nil,
            resolveOutcome: nil,
            liveness: nil,
            conflictReason: conflictReasons[rowID],
            workingDirectoryResolution: resolution
        )

        if context.hostSupported, let identity = HolyTmuxLiveIdentity(exactLaunchSpec: spec) {
            context.liveness = await tmux.liveness(for: identity)
        }

        if runtime != .shell {
            context.executable = await discoverExecutable(runtime.rawValue, spec: spec)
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
        // Sheet order, so assignment tie-breaks favor the row the user sees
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
                assignmentRows.append(.init(
                    id: item.rowID,
                    lastActivityUnixSeconds: item.nearUnixSeconds,
                    candidates: result.candidates
                ))
            }

            let verdicts = HolyRestoreAssignment.assign(
                rows: assignmentRows,
                spentProviderSessionIDs: preassignedProviderSessionIDs
            )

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
    /// the pickCandidate guard enforce it structurally; this catches any
    /// future regression the moment it happens instead of in Erik's roster.
    private func assertUniqueExactAssignments() {
        var seen: Set<String> = []
        for row in rows {
            if case let .exactResume(id) = row.state {
                assert(
                    seen.insert(id).inserted,
                    "Two restore rows carry the same conversation id (\(id))."
                )
            }
        }
    }

    // MARK: - Restore

    /// Restores every fresh-batch PARENT row headless. Older interruptions
    /// and helper shells restore only through explicit selection or a
    /// per-row action — a bulk button must never quietly recreate weeks of
    /// history, nor forty empty scaffolding shells whose scrollback is gone
    /// either way. Attach stays lazy: selected flows attach explicitly,
    /// everything else is adopted by converge or by the user when they are
    /// ready.
    func restoreAll() async {
        Self.logger.error(
            "restoreAll: parents=\(self.freshParentRows.count) preflighting=\(self.isPreflighting) restoring=\(self.isRestoring)"
        )
        await restore(rowIDs: freshParentRows.map(\.id), attach: false, trigger: .restoreAll)
    }

    /// Restores the selected rows and attaches each one as it verifies.
    func restoreSelected() async {
        Self.logger.error(
            "restoreSelected: selected=\(self.rows.filter(\.isSelected).count) preflighting=\(self.isPreflighting) restoring=\(self.isRestoring)"
        )
        await restore(rowIDs: rows.filter(\.isSelected).map(\.id), attach: true, trigger: .restoreSelected)
    }

    /// The older crash group currently mid-restore, so its header can show
    /// progress in place. Nil the moment the batch settles.
    @Published private(set) var restoringCrashGroupKey: HolyRestoreCrashGroupKey?

    /// Restores one older crash's PARENT rows headless — the same scope law
    /// as Restore All, applied to exactly that batch. Helper shells stay out
    /// of every bulk path; they restore only by explicit selection or a
    /// per-row action.
    func restoreCrashGroup(key: HolyRestoreCrashGroupKey) async {
        guard let section = olderCrashSections.first(where: { $0.key == key }),
              !section.parentRows.isEmpty else {
            return
        }
        restoringCrashGroupKey = key
        defer { restoringCrashGroupKey = nil }
        await restore(rowIDs: section.parentRows.map(\.id), attach: false, trigger: .restoreShutdownGroup)
    }

    func retry(rowID: UUID) async {
        await restore(rowIDs: [rowID], attach: false, trigger: .retry)
    }

    /// Restores (or adopts, when already live/restored) one row and attaches
    /// its surface. The lazy-attach path for headless rows.
    func attach(rowID: UUID) async {
        await restore(rowIDs: [rowID], attach: true, trigger: .attach)
    }

    func setSelected(_ selected: Bool, rowID: UUID) {
        updateRow(rowID) { $0.isSelected = selected }
    }

    /// Deletes every older archived record and drops those rows from the
    /// sheet. This boot's interruptions are untouched — the one thing the
    /// surface exists to protect is never in range of this button.
    ///
    /// Deletion goes through the adapter's archive-removal path, the same
    /// one Session History uses; nothing here knows how records are stored.
    /// Returns how many records were removed, so the caller can confirm what
    /// it just did rather than assume.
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

    /// Bulk selection for Select All / Select None. The caller passes the
    /// row ids currently visible (fresh, plus older when expanded), so the
    /// buttons act on what the user can see and nothing hidden.
    func setSelection(_ selected: Bool, rowIDs: [UUID]) {
        let targets = Set(rowIDs)
        for index in rows.indices where targets.contains(rows[index].id) {
            rows[index].isSelected = selected
        }
    }

    /// Resolves an ambiguous row to the candidate the user picked. The
    /// uniqueness law holds here too: a conversation id another row already
    /// carries (two ambiguous rows can list the same unclaimed candidate)
    /// can never be picked into a duplicate.
    func pickCandidate(rowID: UUID, candidateID: String) {
        guard let row = rows.first(where: { $0.id == rowID }),
              case let .ambiguous(candidates) = row.state,
              candidates.contains(where: { $0.id == candidateID }),
              HolyRestoreCommandBuilder.isSafeProviderSessionID(candidateID),
              !rows.contains(where: {
                  $0.id != rowID && $0.state == .exactResume(providerSessionID: candidateID)
              }) else {
            return
        }
        updateRow(rowID) { $0.state = .exactResume(providerSessionID: candidateID) }
        assertUniqueExactAssignments()
    }

    /// Rows a restore pass skipped because they were not actionable
    /// (blocked, ambiguous, conflicted, wrong host). Without this count a
    /// sheet full of blocked rows makes the restore buttons silent no-ops.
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
            if !row.state.isActionable { count += 1 }
        }

        let startedAt = Date()
        await runBounded(rowIDs: rowIDs) { [weak self] rowID in
            await self?.restoreOne(rowID: rowID, attach: attach)
        }
        recordRun(startedAt: startedAt, trigger: trigger, attach: attach, rowIDs: rowIDs)
    }

    /// One durable receipt per pass: every requested row with its outcome,
    /// handed to the store the moment the pass settles. Erik restored about
    /// 38 sessions on 2026-09-26 and nothing recorded it.
    private func recordRun(
        startedAt: Date,
        trigger: HolyRestoreRunRecord.Trigger,
        attach: Bool,
        rowIDs: [UUID]
    ) {
        let results: [HolyRestoreRunRecord.RowResult] = rowIDs.compactMap { rowID in
            guard let row = rows.first(where: { $0.id == rowID }) else { return nil }
            let outcome: HolyRestoreRunRecord.Outcome
            switch row.phase {
            case let .restored(attached):
                outcome = .restored(attached: attached)
            case let .failed(reason):
                outcome = .failed(reason)
            case .pending, .preflighting, .ready, .restoring:
                outcome = .skipped(row.state.skipSummary)
            }
            var providerSessionID: String?
            if case let .exactResume(id) = row.state {
                providerSessionID = id
            }
            return .init(
                archiveID: row.id,
                sourceSessionID: row.archived.sourceSessionID,
                title: row.archived.title,
                runtime: row.plannedLaunchSpec.runtime.rawValue,
                workingDirectory: row.workingDirectoryResolution.path,
                providerSessionID: providerSessionID,
                outcome: outcome
            )
        }
        guard !results.isEmpty else { return }

        let record = HolyRestoreRunRecord(
            startedAt: startedAt,
            finishedAt: Date(),
            trigger: trigger,
            attach: attach,
            rows: results
        )
        Self.logger.error(
            "restore: run \(trigger.rawValue, privacy: .public) requested=\(record.requestedCount) restored=\(record.restoredCount) failed=\(record.failedCount) skipped=\(record.skippedCount)"
        )
        adapter.recordRestoreRun(record)
    }

    private func restoreOne(rowID: UUID, attach: Bool) async {
        guard let row = rows.first(where: { $0.id == rowID }) else { return }

        switch row.state {
        case .ambiguous, .conflict, .blocked, .wrongHost:
            Self.logger.error(
                "restore: skipped '\(row.archived.title, privacy: .public)' state=\(String(describing: row.state), privacy: .public)"
            )
            return
        case .alreadyRestored:
            adopt(rowID: rowID, attach: attach)
        case let .exactResume(providerSessionID):
            await restoreExact(rowID: rowID, providerSessionID: providerSessionID, attach: attach)
        case .shellOnly:
            await recreate(rowID: rowID, demoteToShell: false, attach: attach)
        case .missingHistory:
            await recreate(rowID: rowID, demoteToShell: true, attach: attach)
        }
    }

    private func restoreExact(rowID: UUID, providerSessionID: String, attach: Bool) async {
        guard let row = rows.first(where: { $0.id == rowID }) else { return }
        updateRow(rowID) { $0.phase = .restoring }

        // Re-run the same layered discovery preflight ran — one function, so
        // the check and the runtime cannot disagree. Only a hit on the tmux
        // server's own PATH earns a bare name; anything found elsewhere is
        // pinned absolute, because the pane's PATH may not carry that
        // directory. A miss here after preflight passed is a race; the bare
        // name keeps the failure visible in the pane instead of inventing a
        // block.
        let discovery = await discoverExecutable(
            row.plannedLaunchSpec.runtime.rawValue,
            spec: row.plannedLaunchSpec
        )
        // Candidate resume commands are evidence for the human-facing
        // archive, never executable shell source. Re-render the invocation
        // from the validated runtime and provider id so an indexed command
        // cannot smuggle shell syntax into a restored tmux pane.
        let resumeCommand = HolyRestoreCommandBuilder.renderedResumeCommand(
            runtime: row.plannedLaunchSpec.runtime,
            providerSessionID: providerSessionID,
            executablePath: discovery.pinnedArgvPath
        )
        guard let resumeCommand else {
            updateRow(rowID) {
                $0.phase = .failed("No exact resume command exists for this runtime and id.")
            }
            return
        }

        var spec = row.plannedLaunchSpec
        spec.command = resumeCommand
        // The restored record carries its conversation identity from the
        // first moment, before any hook fires — the next crash restores by
        // id even if this pane never publishes another envelope.
        spec.providerSessionID = providerSessionID
        spec.initialInput = nil
        if let workingDirectory = workingDirectoryResolution(for: row).path {
            spec.workingDirectory = workingDirectory
        }

        guard await createIfAbsent(rowID: rowID, spec: spec) else { return }

        // No post-restore re-resolve: the identity guarantee is the argv.
        // We launched `--resume <exact id>` as an argument array; a provider
        // that accepted it resumed that conversation, and `--resume` forks a
        // NEW session file, so re-resolving near "now" would contradict even
        // a perfectly correct restore.
        adopt(rowID: rowID, attach: attach)
    }

    private func recreate(rowID: UUID, demoteToShell: Bool, attach: Bool) async {
        guard let row = rows.first(where: { $0.id == rowID }) else { return }
        updateRow(rowID) { $0.phase = .restoring }

        var spec = row.plannedLaunchSpec
        if demoteToShell {
            // No history means no honest provider relaunch: replaying
            // `claude` would open a fresh conversation while the row claims
            // restore. Recreate a labeled shell in the cwd instead. The
            // stored conversation id goes with it — a shell runs nothing.
            spec.runtime = .shell
            spec.command = nil
            spec.providerSessionID = nil
        }
        spec.initialInput = nil
        if let workingDirectory = workingDirectoryResolution(for: row).path {
            spec.workingDirectory = workingDirectory
        }

        guard await createIfAbsent(rowID: rowID, spec: spec) else { return }
        adopt(rowID: rowID, attach: attach)
    }

    /// Creates the exact identity unless it is already live (idempotency:
    /// retries adopt, never duplicate), then proves the session exists by
    /// inventory before reporting success.
    private func createIfAbsent(rowID: UUID, spec: HolySessionLaunchSpec) async -> Bool {
        guard let identity = HolyTmuxLiveIdentity(exactLaunchSpec: spec) else {
            updateRow(rowID) {
                $0.phase = .failed("The restored session has no complete tmux identity.")
            }
            return false
        }

        adapter.persistPlannedLaunchSpec(archiveID: rowID, launchSpec: spec)
        updateRow(rowID) { $0.plannedLaunchSpec = spec }

        switch await tmux.liveness(for: identity) {
        case .present:
            return true
        case let .undetermined(failure):
            updateRow(rowID) { $0.phase = .failed(failure.message) }
            return false
        case .absent:
            break
        }

        if let createFailure = await tmux.createDetached(for: spec) {
            Self.logger.error(
                "restore: createDetached failed for \(identity.sessionName, privacy: .public): \(createFailure, privacy: .public)"
            )
            updateRow(rowID) { $0.phase = .failed(createFailure) }
            return false
        }

        switch await tmux.liveness(for: identity) {
        case .present:
            return true
        case .absent:
            updateRow(rowID) {
                $0.phase = .failed("tmux did not report the restored session after creation.")
            }
            return false
        case let .undetermined(failure):
            updateRow(rowID) { $0.phase = .failed(failure.message) }
            return false
        }
    }

    private func adopt(rowID: UUID, attach: Bool) {
        guard let row = rows.first(where: { $0.id == rowID }) else { return }
        // A roster session with this Holy UUID means adoption already
        // happened (the archive row is retired); re-adopting would fail.
        if adapter.rosterOwnsSession(withHolyID: row.archived.sourceSessionID) {
            updateRow(rowID) { $0.phase = .restored(attached: true) }
            return
        }
        guard attach else {
            updateRow(rowID) { $0.phase = .restored(attached: false) }
            return
        }

        var attachSpec = row.plannedLaunchSpec
        attachSpec.tmux?.createIfMissing = false
        let attached = adapter.attachRestoredArchive(
            archiveID: rowID,
            launchSpec: attachSpec
        )
        updateRow(rowID) {
            $0.phase = attached
                ? .restored(attached: true)
                : .failed("The restored tmux session is live but could not be adopted into the roster.")
        }
    }

    // MARK: - Helpers

    /// Every directory the row recorded, evidence order, existence checked
    /// against the live filesystem: the pane's last observed directory, the
    /// launch directory, the git worktree, the repository root, and — only
    /// when all of those are gone — the parent of a recorded path. Restore
    /// runs in the first that exists; the row names the source.
    static func workingDirectoryResolution(
        archived: HolyArchivedSession,
        plannedLaunchSpec: HolySessionLaunchSpec,
        directoryExists: (String) -> Bool
    ) -> HolyRestoreWorkingDirectoryResolution {
        HolyRestoreWorkingDirectoryResolution.resolve(
            lastKnownWorkingDirectory: archived.lastKnownWorkingDirectory,
            launchWorkingDirectory: plannedLaunchSpec.workingDirectory
                ?? archived.record.launchSpec.workingDirectory,
            gitWorktreePath: archived.gitSnapshot?.worktreePath,
            repositoryRoot: plannedLaunchSpec.workspace?.repositoryRoot
                ?? archived.gitSnapshot?.repositoryRoot,
            directoryExists: directoryExists
        )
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

    func liveness(for identity: HolyTmuxLiveIdentity) async -> HolyTmuxLiveness {
        Self.restoreLiveness(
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
        await HolyTmuxServerEnvironment.globalPath(socketName: socketName)
    }

    func createDetached(for launchSpec: HolySessionLaunchSpec) async -> String? {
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
            nvmVersionDirectoryNames: Self.nvmVersionDirectoryNames(home: home)
        )
        if let path = candidates.first(where: isExecutable) {
            return .wellKnownDirectory(path)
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
