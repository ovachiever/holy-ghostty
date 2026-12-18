import SwiftUI

/// The crash-restore surface: this reboot's interruptions as one honest
/// section, helper shells grouped one click away inside it, older
/// interruptions grouped per crash event beneath, every row restored only on
/// explicit action. Each crash wears its recency hue — a wash and a leading
/// edge, never a status — so a whole holy experience can be spotted and
/// restored as one. Restore Selected attaches as each row verifies; Restore
/// All recreates the fresh batch's parent rows headless and lets attach
/// happen lazily. Nothing here launches without a click, and nothing is
/// deleted without a confirmation that states the count.
struct HolyRestoreSheet: View {
    @ObservedObject var store: HolyWorkspaceStore
    @ObservedObject var engine: HolyRestoreEngine
    @State private var freshHelpersExpanded = false
    @State private var expandedOlderGroups: Set<HolyRestoreCrashGroupKey> = []
    @State private var expandedOlderHelperGroups: Set<HolyRestoreCrashGroupKey> = []
    @State private var clearOlderConfirmationPresented = false
    @State private var historySearchText = ""
    @State private var inspectedHistoryArchiveID: UUID?

    static let historySectionAnchorID = "holy.restore.history-section"

    init(store: HolyWorkspaceStore) {
        self.store = store
        self.engine = store.restoreEngine
    }

    /// Archived sessions not already in the fresh or earlier crash batches,
    /// ordered newest first.
    var historySessions: [HolyArchivedSession] {
        let engineIDs = Set(engine.rows.map(\.id))
        return store.archivedSessions
            .filter { !engineIDs.contains($0.id) }
            .sorted { $0.archivedAt > $1.archivedAt }
    }

    private var filteredHistorySessions: [HolyArchivedSession] {
        historySessions.filter { HolySessionHistorySheet.matchesSearch($0, query: historySearchText) }
    }

    enum SectionKind: Equatable {
        case interrupted
        case earlierInterruptions
        case history
    }

    var hasAnySavedSessions: Bool {
        !engine.rows.isEmpty || !historySessions.isEmpty
    }

    var emptyStateTitle: String? {
        hasAnySavedSessions ? nil : "Nothing saved yet"
    }

    var visibleSectionKinds: [SectionKind] {
        guard hasAnySavedSessions else { return [] }
        var kinds: [SectionKind] = []
        if !engine.freshRows.isEmpty {
            kinds.append(.interrupted)
        }
        if engine.olderCount > 0 {
            kinds.append(.earlierInterruptions)
        }
        if !historySessions.isEmpty || store.restoreScrollTarget == .history {
            kinds.append(.history)
        }
        return kinds
    }

    var body: some View {
        ZStack {
            HolyGhosttyBackdrop()

            VStack(spacing: 0) {
                header

                Rectangle()
                    .fill(HolyGhosttyTheme.border)
                    .frame(height: 0.5)

                HolyRestoreRunsSectionView(store: store)

                if !hasAnySavedSessions {
                    HolyGhosttyEmptyStateView(
                        title: "Nothing saved yet",
                        subtitle: "Interrupted and archived sessions appear here.",
                        symbol: "clock.arrow.trianglehead.counterclockwise.rotate.90"
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    rowList
                }

                Rectangle()
                    .fill(HolyGhosttyTheme.border)
                    .frame(height: 0.5)

                footer
            }
        }
        .holyRestoreSheetSizing()
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            Text("Restore")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(HolyGhosttyTheme.halo)

            Text(headerCounts)
                .font(.system(size: 11))
                .foregroundStyle(HolyGhosttyTheme.textTertiary)

            if engine.isPreflighting {
                ProgressView()
                    .controlSize(.small)
                Text("Checking sessions…")
                    .font(.system(size: 11))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
            }

            Spacer()

            HolyGhosttyCloseButton(
                action: { store.restorePresented = false },
                label: "Close",
                isCancelAction: true
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(HolyGhosttyTheme.bgElevated)
    }

    /// Itemized rather than summed: the interrupted count is parents only,
    /// so helpers, earlier interruptions, and history get their own numbers.
    private var headerCounts: String {
        var parts: [String] = []
        if !engine.freshRows.isEmpty || engine.rows.isEmpty && historySessions.isEmpty {
            parts.append("\(engine.interruptedCount) interrupted")
        }
        if engine.freshHelperCount > 0 {
            parts.append("\(engine.freshHelperCount) helper\(engine.freshHelperCount == 1 ? "" : "s")")
        }
        if engine.olderCount > 0 {
            parts.append("\(engine.olderCount) earlier")
        }
        if !historySessions.isEmpty {
            parts.append("\(historySessions.count) in history")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Rows

    /// The rows the user can currently see. The law itself lives on the
    /// engine (and is tested there); the sheet only reports which
    /// disclosures are open.
    private var visibleRowIDs: [UUID] {
        engine.visibleRowIDs(
            freshHelpersExpanded: freshHelpersExpanded,
            expandedOlderGroups: expandedOlderGroups,
            expandedOlderHelperGroups: expandedOlderHelperGroups
        )
    }

    private var rowList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Eager on purpose: LazyVStack has livelocked the main thread under hard scrolling.
                VStack(spacing: 1) {
                    if !engine.freshRows.isEmpty {
                        freshSectionHeader
                        ForEach(engine.freshParentRows) { row in
                            restoreRow(row, rank: HolyRestoreEngine.freshCrashRank)
                        }
                        helperSection(
                            rows: engine.freshHelperRows,
                            isExpanded: $freshHelpersExpanded,
                            rank: HolyRestoreEngine.freshCrashRank
                        )
                    }

                    if engine.olderCount > 0 {
                        olderSectionHeader
                        ForEach(engine.olderCrashSections) { section in
                            olderCrashSectionView(section)
                        }
                    }

                    if !historySessions.isEmpty || store.restoreScrollTarget == .history {
                        historySection
                            .id(Self.historySectionAnchorID)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.hidden)
            .onAppear {
                applyScrollTargetIfNeeded(using: proxy)
            }
            .onChange(of: store.restoreScrollRevision) { _ in
                applyScrollTargetIfNeeded(using: proxy)
            }
        }
    }

    private func applyScrollTargetIfNeeded(using proxy: ScrollViewProxy) {
        guard store.restoreScrollTarget == .history else { return }
        if inspectedHistoryArchiveID == nil {
            inspectedHistoryArchiveID = store.selectedArchivedSessionID
        }
        DispatchQueue.main.async {
            proxy.scrollTo(Self.historySectionAnchorID, anchor: .top)
        }
    }

    /// One crash event: a header naming when and how much, its parent rows,
    /// and its helper shells nested one more click down. Every row inside
    /// wears the crash's recency hue.
    @ViewBuilder
    private func olderCrashSectionView(_ section: HolyRestoreEngine.OlderCrashSection) -> some View {
        let isExpanded = expandedOlderGroups.contains(section.key)

        HStack(spacing: 8) {
            Button {
                if isExpanded {
                    expandedOlderGroups.remove(section.key)
                } else {
                    expandedOlderGroups.insert(section.key)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(HolyGhosttyTheme.textTertiary)

                    Circle()
                        .fill(
                            HolyGhosttyTheme.crashBatchHue(rank: section.rank)
                                .opacity(HolyGhosttyTheme.crashBatchTickOpacity)
                        )
                        .frame(width: 6, height: 6)

                    Text(crashSectionTitle(section))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(HolyGhosttyTheme.textSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            if engine.restoringCrashGroupKey == section.key {
                ProgressView()
                    .controlSize(.mini)
            } else if !section.parentRows.isEmpty {
                Button("Restore this shutdown (\(section.parentRows.count))") {
                    Task { await engine.restoreCrashGroup(key: section.key) }
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(HolyGhosttyTheme.accent)
                .disabled(engine.isRestoring)
                .help(
                    "Recreates this shutdown's \(section.parentRows.count) named "
                        + "session\(section.parentRows.count == 1 ? "" : "s") headless. "
                        + "Helper shells restore only by explicit selection."
                )
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 8)
        .padding(.bottom, 3)

        if isExpanded {
            ForEach(section.parentRows) { row in
                restoreRow(row, rank: section.rank)
            }
            helperSection(
                rows: section.helperRows,
                isExpanded: helperExpansionBinding(for: section.key),
                rank: section.rank
            )
        }
    }

    /// "Shutdown · 2 days ago · 5 sessions · 3 helpers". Parents and helpers
    /// are itemized separately so the restore action's count is checkable
    /// against the header; a batch with nothing but helpers says so instead of
    /// showing an empty batch. "Shutdown" covers every cold boot the batch can
    /// come from — deliberate reboot, manual tmux server kill, or crash.
    private func crashSectionTitle(_ section: HolyRestoreEngine.OlderCrashSection) -> String {
        var parts = ["Shutdown", Self.relativeTime(section.newestArchivedAt)]
        let parents = section.parentRows.count
        let helpers = section.helperRows.count
        if parents > 0 {
            parts.append("\(parents) session\(parents == 1 ? "" : "s")")
            if helpers > 0 {
                parts.append("\(helpers) helper\(helpers == 1 ? "" : "s")")
            }
        } else {
            parts.append("only helper sessions (\(helpers))")
        }
        return parts.joined(separator: " · ")
    }

    private func helperExpansionBinding(for key: HolyRestoreCrashGroupKey) -> Binding<Bool> {
        Binding(
            get: { expandedOlderHelperGroups.contains(key) },
            set: { expanded in
                if expanded {
                    expandedOlderHelperGroups.insert(key)
                } else {
                    expandedOlderHelperGroups.remove(key)
                }
            }
        )
    }

    static func relativeTime(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named))
    }

    /// "Interrupted by the last shutdown · rebooted Sep 26, 2026 at 6:16 AM".
    /// The shutdown is named from the kernel and the app's own ledger, so a
    /// panic, a clean quit, and an unclean relaunch each read differently.
    static func freshSectionTitle(shutdown: HolyRestoreShutdownEvent?) -> String {
        guard let shutdown else { return "Interrupted by the last shutdown" }
        return "Interrupted by the last shutdown · \(shutdown.summary)"
    }

    /// Helper shells, grouped one click away. Grouped, never hidden: the
    /// count is always visible and every row inside stays fully restorable.
    @ViewBuilder
    private func helperSection(
        rows: [HolyRestoreRow],
        isExpanded: Binding<Bool>,
        rank: Int
    ) -> some View {
        if !rows.isEmpty {
            Button {
                isExpanded.wrappedValue.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded.wrappedValue ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(HolyGhosttyTheme.textTertiary)

                    Text("Helper sessions (\(rows.count))")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(HolyGhosttyTheme.textTertiary)
                        .textCase(.uppercase)
                        .tracking(0.5)

                    Spacer()
                }
                .padding(.leading, 14)
                .padding(.trailing, 4)
                .padding(.top, 8)
                .padding(.bottom, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Named by Holy when it adopted a sub-agent's shell. Grouped, not hidden.")

            if isExpanded.wrappedValue {
                ForEach(rows) { row in
                    restoreRow(row, rank: rank)
                }
            }
        }
    }

    private func restoreRow(_ row: HolyRestoreRow, rank: Int) -> some View {
        RestoreRowView(
            row: row,
            batchHue: HolyGhosttyTheme.crashBatchHue(rank: rank),
            lineageTicks: engine.lineageTicks(for: row).map { tick in
                RestoreLineageTickDisplay(
                    sectionID: tick.sectionID,
                    color: HolyGhosttyTheme.crashBatchHue(rank: tick.rank),
                    tooltip: "Also interrupted in the shutdown of "
                        + "\(Self.relativeTime(tick.occurredAt))."
                )
            },
            isBusy: engine.isRestoring || engine.isPreflighting,
            candidates: engine.availableCandidates(rowID: row.id),
            onToggleSelection: { engine.setSelected(!row.isSelected, rowID: row.id) },
            onPickCandidates: { engine.pickCandidates(rowID: row.id, candidateIDs: $0) },
            onRetry: { Task { await engine.retry(rowID: row.id) } },
            onAttach: { Task { await engine.attach(rowID: row.id) } },
            onRekey: { expected, observed in
                Task { await engine.rekey(rowID: row.id, expectedConversationID: expected, confirmed: observed) }
            },
            onRecreateShell: { Task { await engine.recreateShell(rowID: row.id) } }
        )
    }

    private var freshSectionHeader: some View {
        HStack(spacing: 8) {
            // The fresh batch's hue swatch, mirroring the older crash
            // headers: a blue lineage tick anywhere below points here.
            Circle()
                .fill(
                    HolyGhosttyTheme.crashBatchHue(rank: HolyRestoreEngine.freshCrashRank)
                        .opacity(HolyGhosttyTheme.crashBatchTickOpacity)
                )
                .frame(width: 6, height: 6)

            Text(Self.freshSectionTitle(shutdown: engine.lastShutdown))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(HolyGhosttyTheme.textTertiary)
                .textCase(.uppercase)
                .tracking(0.5)

            Spacer()

            Button("Select All") { engine.setSelection(true, rowIDs: visibleRowIDs) }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(HolyGhosttyTheme.accent)
                .disabled(engine.isRestoring)

            Button("Select None") { engine.setSelection(false, rowIDs: visibleRowIDs) }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(HolyGhosttyTheme.accent)
                .disabled(engine.isRestoring)
        }
        .padding(.horizontal, 4)
        .padding(.top, 4)
        .padding(.bottom, 3)
    }

    /// The umbrella label over the per-crash subsections. Not a disclosure
    /// itself — each crash opens and shuts on its own — but it keeps the
    /// honest region total and carries the one destructive action.
    private var olderSectionHeader: some View {
        HStack(spacing: 8) {
            Text("Earlier interruptions (\(engine.olderCount))")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(HolyGhosttyTheme.textTertiary)
                .textCase(.uppercase)
                .tracking(0.5)

            Spacer()

            // Quiet by weight, danger by color: it sits in a header row, so
            // it must never outrank the restore actions below it, and it
            // must never be mistaken for one of them.
            Button("Clear earlier interruptions…") { clearOlderConfirmationPresented = true }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(HolyGhosttyTheme.danger)
                .disabled(engine.isRestoring)
        }
        .padding(.horizontal, 4)
        .padding(.top, 10)
        .padding(.bottom, 3)
        .confirmationDialog(
            clearOlderConfirmationTitle,
            isPresented: $clearOlderConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button(clearOlderConfirmationAction, role: .destructive) {
                engine.clearOlderInterruptions()
                expandedOlderGroups.removeAll()
                expandedOlderHelperGroups.removeAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Deletes the archived records from Session History. "
                    + "The sessions themselves ended at the last shutdown; "
                    + "this boot's interruptions are not touched."
            )
        }
    }

    private var clearOlderConfirmationTitle: String {
        engine.olderCount == 1
            ? "Clear 1 earlier interruption?"
            : "Clear \(engine.olderCount) earlier interruptions?"
    }

    private var clearOlderConfirmationAction: String {
        engine.olderCount == 1
            ? "Clear 1 record"
            : "Clear \(engine.olderCount) records"
    }

    // MARK: - History section

    @ViewBuilder
    private var historySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("History (\(historySessions.count))")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
                    .textCase(.uppercase)
                    .tracking(0.5)

                Spacer()

                if !historySessions.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(HolyGhosttyTheme.textTertiary)

                        TextField("Search history", text: $historySearchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11))
                            .foregroundStyle(HolyGhosttyTheme.textPrimary)

                        if !historySearchText.isEmpty {
                            Button {
                                historySearchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(width: 240)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(HolyGhosttyTheme.bgSurface)
                    )
                }
            }
            .padding(.horizontal, 4)
            .padding(.top, 12)
            .padding(.bottom, 2)

            if historySessions.isEmpty {
                Text("No other archived sessions.")
                    .font(.system(size: 11))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            } else if filteredHistorySessions.isEmpty {
                Text("No archived sessions match “\(historySearchText.trimmingCharacters(in: .whitespacesAndNewlines))”.")
                    .font(.system(size: 11))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 2) {
                    ForEach(filteredHistorySessions) { archived in
                        let isInspected = inspectedHistoryArchiveID == archived.id
                        VStack(alignment: .leading, spacing: 0) {
                            RestoreHistoryRowView(
                                archived: archived,
                                isInspected: isInspected,
                                onToggleInspect: {
                                    if isInspected {
                                        inspectedHistoryArchiveID = nil
                                    } else {
                                        inspectedHistoryArchiveID = archived.id
                                        store.selectedArchivedSessionID = archived.id
                                    }
                                },
                                onRelaunch: {
                                    let isCrashCandidate = HolyWorkspaceStore.isCrashRestoreCandidate(archived)
                                    store.relaunch(archived)
                                    if !isCrashCandidate {
                                        store.restorePresented = false
                                    }
                                },
                                onDelete: {
                                    if isInspected {
                                        inspectedHistoryArchiveID = nil
                                    }
                                    store.deleteArchive(archived)
                                }
                            )

                            if isInspected {
                                HolyArchivedSessionDetailContent(
                                    store: store,
                                    archived: archived,
                                    onDismissSheet: { store.restorePresented = false }
                                )
                                .padding(14)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(HolyGhosttyTheme.bgElevated.opacity(0.85))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(HolyGhosttyTheme.border, lineWidth: 0.5)
                                )
                                .padding(.top, 2)
                                .padding(.bottom, 6)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            if engine.isRestoring {
                ProgressView()
                    .controlSize(.small)
                Text("Restoring…")
                    .font(.system(size: 11))
                    .foregroundStyle(HolyGhosttyTheme.textSecondary)
            } else {
                Text(footerSummary)
                    .font(.system(size: 11))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
            }

            Spacer()

            if engine.selectedCount > 0 && engine.selectedCount != engine.interruptedCount && engine.interruptedCount > 0 {
                Button("Restore All (\(engine.interruptedCount))") {
                    Task { await engine.restoreAll() }
                }
                .buttonStyle(HolyGhosttyActionButtonStyle())
                .disabled(engine.isRestoring)
                .opacity(engine.isRestoring ? 0.45 : 1)
            }

            if engine.selectedCount > 0 {
                Button("Restore Selected (\(engine.selectedCount))") {
                    Task { await engine.restoreSelected() }
                }
                .buttonStyle(HolyGhosttyProminentButtonStyle())
                .disabled(engine.isRestoring)
                .opacity(engine.isRestoring ? 0.45 : 1)
            } else {
                Button("Restore All (\(engine.interruptedCount))") {
                    Task { await engine.restoreAll() }
                }
                .buttonStyle(HolyGhosttyProminentButtonStyle())
                .disabled(engine.isRestoring || engine.interruptedCount == 0)
                .opacity(engine.isRestoring || engine.interruptedCount == 0 ? 0.45 : 1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(HolyGhosttyTheme.bgElevated)
    }

    private var footerSummary: String {
        let restored = engine.rows.filter {
            if case .restored = $0.phase { return true }
            return false
        }.count
        let failed = engine.rows.filter {
            if case .failed = $0.phase { return true }
            return false
        }.count

        var parts: [String] = []
        let shells = engine.rows.filter { if case .shellRecreated = $0.phase { return true }; return false }.count
        let existing = engine.rows.filter { if case .existingAttached = $0.phase { return true }; return false }.count
        let pending = engine.rows.filter { if case .unconfirmed = $0.phase { return true }; return false }.count
        if restored > 0 { parts.append("\(restored) conversations restored") }
        if existing > 0 { parts.append("\(existing) existing attached") }
        if shells > 0 { parts.append("\(shells) shells recreated") }
        if pending > 0 { parts.append("\(pending) unconfirmed") }
        if failed > 0 { parts.append("\(failed) failed — retry available") }
        if engine.lastRestoreSkippedCount > 0 {
            parts.append(
                "\(engine.lastRestoreSkippedCount) skipped — pick a conversation or recreate shell"
            )
        }
        if parts.isEmpty {
            return engine.rows.isEmpty
                ? "Select a history row to inspect, relaunch, or delete it."
                : "Selected sessions attach; Restore All recreates them headless."
        }
        return parts.joined(separator: " · ")
    }
}

private struct RestoreHistoryRowView: View {
    let archived: HolyArchivedSession
    let isInspected: Bool
    let onToggleInspect: () -> Void
    let onRelaunch: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Button(action: onToggleInspect) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: isInspected ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(HolyGhosttyTheme.textTertiary)
                        .frame(width: 10)

                    HolyGhosttyStatusDot(color: phaseColor)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(archived.title)
                                .font(.system(size: 12, weight: isInspected ? .semibold : .medium))
                                .foregroundStyle(HolyGhosttyTheme.textPrimary)
                                .lineLimit(1)

                            Text(archived.runtime.displayName)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(HolyGhosttyTheme.textTertiary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .fill(HolyGhosttyTheme.bgSurface)
                                )

                            if let recoveryLabel = HolySessionHistorySheet.recoveryStateLabel(for: archived) {
                                Text(recoveryLabel)
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(recoveryLabel == "Interrupted"
                                        ? HolyGhosttyTheme.warning
                                        : HolyGhosttyTheme.danger)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill((recoveryLabel == "Interrupted"
                                                ? HolyGhosttyTheme.warning
                                                : HolyGhosttyTheme.danger).opacity(0.12))
                                    )
                            }
                        }

                        Text(archived.workingDirectoryDisplay)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(HolyGhosttyTheme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.head)

                        Text("\(archived.primarySignal?.headline ?? archived.phase.displayName) · \(archived.archivedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.system(size: 10))
                            .foregroundStyle(HolyGhosttyTheme.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(HolyWorkspaceStore.isCrashRestoreCandidate(archived) ? "Restore" : archived.relaunchActionTitle, action: onRelaunch)
                .buttonStyle(HolyGhosttyActionButtonStyle())

            Button("Delete", action: onDelete)
                .buttonStyle(HolyGhosttyActionButtonStyle())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isInspected ? HolyGhosttyTheme.bgSurface : HolyGhosttyTheme.bgElevated.opacity(0.6))
        )
    }

    private var phaseColor: Color {
        switch archived.phase {
        case .active:       return HolyGhosttyTheme.success
        case .working:      return HolyGhosttyTheme.accent
        case .waitingInput: return HolyGhosttyTheme.warning
        case .completed:    return HolyGhosttyTheme.success
        case .failed:       return HolyGhosttyTheme.danger
        }
    }
}

// MARK: - Row

/// One lineage tick, resolved to render facts: the other crash's hue and a
/// tooltip naming when it happened. Information, never dual membership.
private struct RestoreLineageTickDisplay: Identifiable, Equatable {
    let sectionID: HolyRestoreCrashSectionID
    let color: Color
    let tooltip: String

    var id: HolyRestoreCrashSectionID { sectionID }
}

private struct RestoreRowView: View {
    let row: HolyRestoreRow
    /// The recency hue of the crash this row belongs to.
    let batchHue: Color
    let lineageTicks: [RestoreLineageTickDisplay]
    let isBusy: Bool
    let candidates: [HolyRestoreResolveCandidate]
    let onToggleSelection: () -> Void
    let onPickCandidates: ([String]) -> Bool
    let onRetry: () -> Void
    let onAttach: () -> Void
    let onRekey: (String, HolyRestoreLiveIdentity) -> Void
    let onRecreateShell: () -> Void

    @State private var pickerPresented = false
    @State private var rekeyConfirmation: HolyRestoreRowState?

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Toggle("", isOn: .init(get: { row.isSelected }, set: { _ in onToggleSelection() }))
                .labelsHidden()
                .toggleStyle(.checkbox)
                .disabled(isBusy)

            HolyGhosttyStatusDot(color: stateColor)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.archived.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HolyGhosttyTheme.textPrimary)
                        .lineLimit(1)

                    Text(row.plannedLaunchSpec.runtime.displayName)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(HolyGhosttyTheme.textTertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(HolyGhosttyTheme.bgSurface)
                        )

                    // Lineage: this same session also died in another crash.
                    // A 6pt swatch in that crash's hue — a fact to notice,
                    // not a state to act on.
                    ForEach(lineageTicks) { tick in
                        Circle()
                            .fill(tick.color.opacity(HolyGhosttyTheme.crashBatchTickOpacity))
                            .frame(width: 6, height: 6)
                            .help(tick.tooltip)
                            .accessibilityLabel(tick.tooltip)
                    }
                }

                // The directory restore will actually use. When the first
                // recorded path is gone the line says which source won and
                // which one no longer exists, in the warning hue, so a row
                // restoring somewhere other than its label is never silent.
                Text(row.workingDirectoryDisplay)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(
                        row.workingDirectoryResolution.usedFallback
                            || (row.workingDirectoryResolution.hasRecordedDirectory
                                && row.workingDirectoryResolution.path == nil)
                            ? HolyGhosttyTheme.warning
                            : HolyGhosttyTheme.textTertiary
                    )
                    .lineLimit(row.workingDirectoryResolution.usedFallback ? 2 : 1)
                    .truncationMode(.head)
                    .help(row.workingDirectoryDisplay)

                // The note sits with the identity lines, not the status
                // line: it answers "which one is this?", not "what will
                // restore do?". Five rows in the same worktree are told
                // apart by exactly this.
                if let note = row.noteDisplay {
                    RestoreNoteLine(note: note)
                }

                Text(statusLine)
                    .font(.system(size: 10))
                    .foregroundStyle(statusColor)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if row.selectedCandidateIDs.count > 1 {
                    Text(row.siblingLaunchError ?? (row.phase == .ready
                        ? "\(row.selectedCandidateIDs.count - 1) additional conversations will open as sibling sessions."
                        : "\(row.launchedSiblings.count) of \(row.selectedCandidateIDs.count - 1) sibling launches requested."))
                        .font(.system(size: 10))
                        .foregroundStyle(row.siblingLaunchError == nil ? HolyGhosttyTheme.textSecondary : HolyGhosttyTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            trailingControls
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            // The batch's recency wash over the row surface, plus a leading
            // edge in the same hue: the edge names the batch even where the
            // mist is too soft to call. Neither carries health — status
            // stays with the dot.
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(HolyGhosttyTheme.bgElevated.opacity(0.6))
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(batchHue.opacity(HolyGhosttyTheme.crashBatchWashOpacity))
                Rectangle()
                    .fill(batchHue.opacity(HolyGhosttyTheme.crashBatchEdgeOpacity))
                    .frame(width: HolyGhosttyTheme.crashBatchEdgeWidth)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        )
    }

    @ViewBuilder
    private var trailingControls: some View {
        switch row.phase {
        case .preflighting, .restoring:
            ProgressView()
                .controlSize(.small)
        case .unconfirmed:
            Button("Check Again", action: onRetry)
                .buttonStyle(HolyGhosttyActionButtonStyle())
                .disabled(isBusy)
        case .failed:
            Button("Retry", action: onRetry)
                .buttonStyle(HolyGhosttyActionButtonStyle())
                .disabled(isBusy)
        case .restored(attached: false), .existingAttached(attached: false), .shellRecreated(attached: false):
            Button("Attach", action: onAttach)
                .buttonStyle(HolyGhosttyActionButtonStyle())
                .disabled(isBusy)
        case .restored(attached: true), .existingAttached(attached: true), .shellRecreated(attached: true):
            if row.siblingLaunchError != nil {
                Button("Retry Siblings", action: onRetry)
                    .buttonStyle(HolyGhosttyActionButtonStyle())
                    .disabled(isBusy)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(HolyGhosttyTheme.success)
            }
        case .pending, .ready:
            if case .rekeyRequired = row.state {
                Button("Re-key…") { rekeyConfirmation = row.state }
                    .buttonStyle(HolyGhosttyActionButtonStyle())
                    .disabled(isBusy)
                    .confirmationDialog("Replace the live conversation?", isPresented: .init(
                        get: { rekeyConfirmation != nil }, set: { if !$0 { rekeyConfirmation = nil } }
                    ), titleVisibility: .visible) {
                        if case let .rekeyRequired(expected, observed) = rekeyConfirmation {
                            Button("Replace and Resume Saved Conversation", role: .destructive) {
                                onRekey(expected, observed)
                            }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        if case let .rekeyRequired(expected, observed) = rekeyConfirmation {
                            Text("This stops the live \(observed.runtime.displayName) conversation \(observed.conversationID) and resumes the saved conversation \(expected). Unsubmitted input and running work in this pane will be lost. Holy will recheck the pane before replacing it.")
                        }
                    }
            } else if !candidates.isEmpty {
                Button(row.selectedCandidateIDs.isEmpty ? "Pick…" : "Change…") { pickerPresented = true }
                    .buttonStyle(HolyGhosttyActionButtonStyle())
                    .disabled(isBusy)
                    .popover(isPresented: $pickerPresented, arrowEdge: .bottom) {
                        CandidatePicker(
                            rowTitle: row.archived.title,
                            rowNote: row.noteDisplay,
                            candidates: candidates,
                            initialSelection: row.selectedCandidateIDs
                        ) { candidateIDs in
                            let accepted = onPickCandidates(candidateIDs)
                            if accepted { pickerPresented = false }
                            return accepted
                        }
                    }
            } else if case .alreadyRestored = row.state {
                Button("Attach", action: onAttach)
                    .buttonStyle(HolyGhosttyActionButtonStyle())
                    .disabled(isBusy)
            }
            if row.canRecreateShell {
                Button("Recreate Shell", action: onRecreateShell)
                    .buttonStyle(HolyGhosttyActionButtonStyle())
                    .disabled(isBusy)
            }
        }
    }

    /// One honest line combining the preflight verdict and lifecycle phase.
    private var statusLine: String {
        switch row.phase {
        case let .unconfirmed(reason):
            return "Unconfirmed: \(reason)"
        case let .existingAttached(attached):
            return attached ? "Attached to the existing session." : "Existing session available to attach."
        case let .shellRecreated(attached):
            return attached ? "Intentional shell recreated and attached." : "Intentional shell recreated."
        case let .failed(reason):
            return reason
        case .restoring:
            return "Restoring…"
        case .preflighting, .pending:
            return "Checking…"
        case let .restored(attached):
            if case let .exactResume(providerSessionID) = row.state {
                let shortID = String(providerSessionID.prefix(8))
                return attached
                    ? "Native conversation \(shortID)… confirmed and attached."
                    : "Native conversation \(shortID)… confirmed; attach when ready."
            }
            return attached
                ? "Restored and attached."
                : "Restored headless — attach when ready."
        case .ready:
            break
        }

        switch row.state {
        case let .exactResume(providerSessionID):
            return "Exact resume — conversation \(String(providerSessionID.prefix(8)))…"
        case .ambiguous:
            return candidates.isEmpty
                ? "Matching conversations are already selected or running elsewhere."
                : candidates.contains(where: \.isFallbackOutsideWindow)
                    ? "Older project history is available. Pick a conversation or recreate a shell."
                    : "\(candidates.count) conversations match. Pick one or more to resume."
        case .shellOnly:
            return "Shell only — recreates the directory and command. Processes and scrollback are gone."
        case .missingHistory:
            return "No conversation history found — offers a shell-only recreate, not a resume."
        case .wrongHost:
            return "The execution host is unresolved."
        case .alreadyRestored:
            return "Already live — restoring adopts the existing session."
        case let .rekeyRequired(expected, observed):
            return "Live conversation \(observed.conversationID) differs from saved \(expected). Re-key requires confirmation."
        case let .conflict(reason):
            return reason
        case let .blocked(reason):
            return reason
        }
    }

    private var stateColor: Color {
        switch row.phase {
        case .failed:
            return HolyGhosttyTheme.danger
        case .restored, .existingAttached, .shellRecreated:
            return HolyGhosttyTheme.success
        case .unconfirmed:
            return HolyGhosttyTheme.warning
        case .restoring, .preflighting:
            return HolyGhosttyTheme.accent
        case .pending, .ready:
            break
        }

        switch row.state {
        case .exactResume, .alreadyRestored:
            return HolyGhosttyTheme.success
        case .ambiguous:
            return HolyGhosttyTheme.warning
        case .shellOnly, .missingHistory:
            return HolyGhosttyTheme.accent
        case .wrongHost, .conflict, .blocked, .rekeyRequired:
            return HolyGhosttyTheme.danger
        }
    }

    private var statusColor: Color {
        switch row.phase {
        case .failed:
            return HolyGhosttyTheme.danger
        default:
            return HolyGhosttyTheme.textSecondary
        }
    }
}

// MARK: - Note line

/// The session note, drawn the way the roster draws it — orange rule, warm
/// rounded text — so one note reads as the same object wherever it surfaces.
private struct RestoreNoteLine: View {
    let note: String

    var body: some View {
        HStack(spacing: 5) {
            Capsule(style: .continuous)
                .fill(HolyGhosttyTheme.noteAccent.opacity(0.58))
                .frame(width: 3, height: 10)

            Text(note)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(HolyGhosttyTheme.noteAccent.opacity(0.82))
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

// MARK: - Candidate picker

private struct CandidatePicker: View {
    /// Which row is being answered. The popover floats away from its row and
    /// every candidate here looks like every other, so the question needs to
    /// name the session it is about — the note especially, since two rows in
    /// one worktree differ by nothing else.
    let rowTitle: String
    let rowNote: String?
    let candidates: [HolyRestoreResolveCandidate]
    let initialSelection: [String]
    let onPick: ([String]) -> Bool
    @State private var selection: [String] = []
    @State private var selectionError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Choose conversations to restore")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(HolyGhosttyTheme.textPrimary)

                Text(rowTitle)
                    .font(.system(size: 10))
                    .foregroundStyle(HolyGhosttyTheme.textSecondary)
                    .lineLimit(1)

                if let rowNote {
                    RestoreNoteLine(note: rowNote)
                }
            }

            Text("The first choice keeps this session's title, notes and pins. Additional choices open as separate sessions in the same folder.")
                .font(.system(size: 10))
            Text("Matches can be a parent thread and its fork. Restoring both may duplicate conversation history. Compare previews and timestamps.")
                .font(.system(size: 10))
                .foregroundStyle(HolyGhosttyTheme.warning)

            ForEach(candidates) { candidate in
                Button {
                    if selection.contains(candidate.id) {
                        selection.removeAll { $0 == candidate.id }
                    } else {
                        selection.append(candidate.id)
                    }
                    selectionError = nil
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(selection.first == candidate.id ? "✓ Primary: keeps session identity" : (selection.contains(candidate.id) ? "✓ Sibling session" : "Select conversation"))
                            .font(.system(size: 10, weight: .medium))
                        Text(candidate.preview.isEmpty ? "(no first prompt)" : candidate.preview)
                            .font(.system(size: 11))
                            .foregroundStyle(HolyGhosttyTheme.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        Text("\(endDateText(candidate)) · \(String(candidate.id.prefix(8)))…")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(HolyGhosttyTheme.textTertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(HolyGhosttyTheme.bgSurface)
                    )
                }
                .buttonStyle(.plain)
            }
            if let selectionError {
                Text(selectionError).font(.system(size: 10)).foregroundStyle(HolyGhosttyTheme.danger)
            }
            Button("Use \(selection.count) \(selection.count == 1 ? "Conversation" : "Conversations")") {
                if !onPick(selection) {
                    selectionError = "A choice is no longer available. Review the remaining conversations."
                }
            }
            .disabled(selection.isEmpty)
            Text("This saves your choices. Restore Selected starts the sessions.")
                .font(.system(size: 10)).foregroundStyle(HolyGhosttyTheme.textSecondary)
        }
        .padding(12)
        .frame(width: 380)
        .onAppear { selection = initialSelection }
        .onChange(of: candidates) { available in
            selection.removeAll { id in !available.contains { $0.id == id } }
        }
    }

    private func endDateText(_ candidate: HolyRestoreResolveCandidate) -> String {
        Date(timeIntervalSince1970: TimeInterval(candidate.timestampEnd))
            .formatted(date: .abbreviated, time: .shortened)
    }
}

// MARK: - Cold-boot banner

/// Bar above the workspace after a cold boot: states this reboot's
/// interrupted count and offers the restore sheet as its one primary
/// action. Never launches anything itself. The mount pads below the
/// transparent-titlebar strip (flush to the top, the native
/// tab bar covered everything but the trailing button); the warning tint
/// and accent edge keep it findable in a stressed glance.
struct HolyRestoreBanner: View {
    let interruptedCount: Int
    let interruptedAt: Date?
    let onRestore: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "bolt.trianglebadge.exclamationmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(HolyGhosttyTheme.warning)

            Text(headline)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HolyGhosttyTheme.textPrimary)

            if let interruptedAt {
                Text(interruptedAt.formatted(.relative(presentation: .named)))
                    .font(.system(size: 11))
                    .foregroundStyle(HolyGhosttyTheme.textSecondary)
            }

            Spacer()

            Button("Restore…", action: onRestore)
                .buttonStyle(HolyGhosttyProminentButtonStyle())

            // The bar's one labeled action is gold and to its left; dismiss
            // is the conventional X, so nothing competes with Restore.
            HolyGhosttyCloseButton(
                action: onDismiss,
                size: .compact,
                label: "Dismiss"
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(HolyGhosttyTheme.warning.opacity(0.10))
        .background(HolyGhosttyTheme.bgElevated)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(HolyGhosttyTheme.warning.opacity(0.55))
                .frame(height: 2)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(HolyGhosttyTheme.border)
                .frame(height: 0.5)
        }
    }

    private var headline: String {
        "\(interruptedCount) session\(interruptedCount == 1 ? "" : "s") interrupted by the last shutdown."
    }
}

// MARK: - Sheet sizing

/// The sheet states its own size. With only a minimum, macOS sized the sheet
/// from the scroll view's ideal height, which is the lazy stack's running
/// ESTIMATE of every row; each scroll realized rows, moved the estimate,
/// re-measured the sheet and re-placed the stack, and with 110 rows that
/// never settled (41 s hang, 2026-11-12). A stated ideal height ends the
/// measurement at this frame: the list scrolls inside a size it cannot move.
enum HolyRestoreSheetSizing {
    static let minimumSize = CGSize(width: 760, height: 480)
    /// Share of the screen's usable height the sheet takes, leaving the
    /// window's title bar and the sheet's own drop margin visible.
    static let screenHeightShare: CGFloat = 0.8

    static func idealSize(visibleScreenHeight: CGFloat?) -> CGSize {
        guard let visibleScreenHeight else { return minimumSize }
        return CGSize(
            width: minimumSize.width,
            height: max(minimumSize.height, (visibleScreenHeight * screenHeightShare).rounded(.down))
        )
    }
}

extension View {
    func holyRestoreSheetSizing(
        visibleScreenHeight: CGFloat? = NSScreen.main?.visibleFrame.height
    ) -> some View {
        let ideal = HolyRestoreSheetSizing.idealSize(visibleScreenHeight: visibleScreenHeight)
        return frame(
            minWidth: HolyRestoreSheetSizing.minimumSize.width,
            idealWidth: ideal.width,
            minHeight: HolyRestoreSheetSizing.minimumSize.height,
            idealHeight: ideal.height
        )
    }
}
