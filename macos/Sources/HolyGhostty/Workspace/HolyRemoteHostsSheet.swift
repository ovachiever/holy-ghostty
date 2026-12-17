import SwiftUI

/// Attach to running tmux sessions. Crash recovery remains in Session Restore.
///
/// The sheet observes `HolyHostsPresentation`, not the workspace store: a
/// roster or attention update elsewhere never repaints it, and a discovery
/// update here never repaints the workspace. Host choice, search, selection
/// and scroll position are the user's; a refresh updates rows where they stand.
struct HolyRemoteHostsSheet: View {
    /// Actions only. Never observed.
    let store: HolyWorkspaceStore
    @ObservedObject private var hosts: HolyHostsPresentation
    @State private var selectedConnection: HolyConnectionSelection = .local
    @State private var searchText = ""
    @State private var killConfirmation: HolyDiscoveredKillRequest?
    @State private var showsStatusDetails = false
    @State private var showsBulkResults = false

    static func interruptedWaitingLine(freshCount: Int) -> String? {
        guard freshCount > 0 else { return nil }
        return freshCount == 1
            ? "1 interrupted session is waiting in Restore"
            : "\(freshCount) interrupted sessions are waiting in Restore"
    }

    init(store: HolyWorkspaceStore) {
        self.store = store
        self.hosts = store.hosts
    }

    var body: some View {
        ZStack {
            HolyGhosttyBackdrop()

            VStack(spacing: 0) {
                header

                Rectangle()
                    .fill(HolyGhosttyTheme.border)
                    .frame(height: 0.5)

                interruptedWaitingStrip

                HSplitView {
                    // The split view gives this pane its minimum, so the
                    // minimum is the width a machine name needs.
                    connectionList
                        .frame(minWidth: 300, idealWidth: 310, maxWidth: 360, maxHeight: .infinity)
                        .background(HolyGhosttyTheme.bgElevated)

                    sessionsPane
                        .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                        .layoutPriority(1)
                }
            }
        }
        .frame(minWidth: 1040, minHeight: 700)
        .onAppear {
            ensureSelection()
            store.refreshConnectionOverview()
        }
        .onChange(of: selectedConnection) { _ in
            // Another connection's list was not on screen, so it may arrive in
            // order. The search stays: it is what the user is looking for.
            hosts.sortRows(for: currentScope)
            // Selection is per row and every action counts only the rows in
            // view, so each connection keeps its own: the failures of a bulk
            // restore stay selected while the user looks at another host.
            showsStatusDetails = false
            refreshIfNeeded()
        }
        .onChange(of: hosts.remoteHosts.map(\.id)) { _ in
            ensureSelection()
        }
        .confirmationDialog(
            killConfirmation?.confirmationTitle ?? "",
            isPresented: Binding(
                get: { killConfirmation != nil },
                set: { if !$0 { killConfirmation = nil } }
            ),
            titleVisibility: .visible,
            presenting: killConfirmation
        ) { request in
            Button("Kill \(request.countLabel)", role: .destructive) {
                request.perform()
                hosts.selection.subtract(request.sessionIDs)
                killConfirmation = nil
            }
            Button("Cancel", role: .cancel) { killConfirmation = nil }
        } message: { request in
            Text(request.confirmationMessage)
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Attach")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(HolyGhosttyTheme.halo)

                Text(connectionCountText)
                    .font(.system(size: 11))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)

                Spacer()

                Button("Refresh All") { store.refreshConnectionOverview() }
                    .buttonStyle(HolyGhosttyActionButtonStyle())

                Button("Done") { store.remoteHostsPresented = false }
                    .buttonStyle(HolyGhosttyActionButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, hosts.importMessage == nil ? 10 : 8)

            if let importMessage = hosts.importMessage {
                HStack {
                    Text(importMessage)
                        .font(.system(size: 11))
                        .foregroundStyle(HolyGhosttyTheme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }
        }
        .background(HolyGhosttyTheme.bgElevated)
    }

    @ViewBuilder
    private var interruptedWaitingStrip: some View {
        if let waitingLine = Self.interruptedWaitingLine(freshCount: store.crashRestoreBatch.fresh.count) {
            HStack(spacing: 10) {
                Text(waitingLine)
                    .font(.system(size: 11))
                    .foregroundStyle(HolyGhosttyTheme.textSecondary)

                Spacer()

                Button("Open Restore") {
                    store.remoteHostsPresented = false
                    store.presentRestore()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HolyGhosttyTheme.halo)
                .accessibilityIdentifier("attach-open-restore")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(HolyGhosttyTheme.bgElevated)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(HolyGhosttyTheme.border)
                    .frame(height: 0.5)
            }
        }
    }

    // MARK: - Host selector

    private var connectionList: some View {
        ScrollView {
            // Eager on purpose: LazyVStack has livelocked the main thread under hard scrolling.
            VStack(alignment: .leading, spacing: 8) {
                connectionGroupLabel("This Mac")

                HolyConnectionRow(
                    title: store.localMachineDisplayName,
                    subtitle: "Local tmux on this Mac",
                    symbolName: "laptopcomputer",
                    isSelected: selectedConnection == .local,
                    isBusy: hosts.activity(for: .local).isBusy,
                    sessionCount: hosts.rows(for: .local).count,
                    statusText: connectionStatusText(for: .local, idle: "Default tmux + holy"),
                    statusColor: connectionStatusColor(for: .local),
                    onSelect: { selectedConnection = .local }
                )

                connectionGroupLabel("Remote")
                    .padding(.top, 6)

                if hosts.remoteHosts.isEmpty {
                    HStack(spacing: 8) {
                        Text("No hosts yet")
                            .font(.system(size: 11))
                            .foregroundStyle(HolyGhosttyTheme.textTertiary)

                        Spacer(minLength: 6)

                        Button("Manage Hosts…") {
                            store.remoteHostsPresented = false
                            store.presentManageHosts()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(HolyGhosttyTheme.halo)
                        .accessibilityIdentifier("attach-open-manage-hosts")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(HolyGhosttyTheme.bgSurface.opacity(0.55))
                    )
                } else {
                    ForEach(sortedRemoteHosts) { host in
                        HolyConnectionRow(
                            title: host.displayTitle,
                            subtitle: host.subtitle,
                            symbolName: "desktopcomputer",
                            isSelected: selectedConnection == .remote(host.id),
                            isBusy: hosts.activity(for: .remote(host.id)).isBusy,
                            sessionCount: hosts.rows(for: .remote(host.id)).count,
                            statusText: connectionStatusText(for: .remote(host.id), idle: host.tmuxSummary),
                            statusColor: connectionStatusColor(for: .remote(host.id)),
                            onSelect: { selectRemoteHost(host) }
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: - Sessions

    private var sessionsPane: some View {
        let scope = currentScope
        let rows = hosts.rows(for: scope)
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let visible = needle.isEmpty ? rows : rows.filter { $0.matches(needle) }
        let selected = visible.filter { hosts.selection.contains($0.id) }
        let activity = hosts.activity(for: scope)

        return VStack(spacing: 0) {
            toolbar(visible: visible)

            HolyHostsStatusBar(
                line: activity.statusLine(sessionCount: rows.count),
                tally: needle.isEmpty
                    ? Self.runtimeTally(of: rows)
                    : "\(visible.count) of \(rows.count) match the search",
                details: connectionDetails + activity.technicalDetails(),
                showsDetails: $showsStatusDetails
            )

            Rectangle()
                .fill(HolyGhosttyTheme.border)
                .frame(height: 0.5)

            if visible.isEmpty {
                emptyState(rows: rows, activity: activity, needle: needle)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HolyHostsRowList(
                    rows: visible,
                    statuses: hosts.statuses,
                    selection: hosts.selection,
                    onToggleSelected: toggleSelection,
                    onPrimary: performPrimaryAction,
                    onKill: { requestKill(ofRowIDs: [$0]) }
                )
                .equatable()
            }

            Rectangle()
                .fill(HolyGhosttyTheme.border)
                .frame(height: 0.5)

            bulkBar(selected: selected)
        }
        .background(HolyGhosttyTheme.bg)
    }

    private func toolbar(visible: [HolyHostsRow]) -> some View {
        let visibleIDs = Set(visible.map(\.id))
        let allSelected = !visibleIDs.isEmpty && visibleIDs.isSubset(of: hosts.selection)
        let rows = hosts.rows(for: currentScope)
        let isAttaching = hosts.bulkRestore.map { !$0.isFinished } ?? false

        return HStack(spacing: 8) {
            Text(connectionTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(HolyGhosttyTheme.textPrimary)
                .lineLimit(1)
                .layoutPriority(1)

            HolyHostsSearchField(text: $searchText)
                .frame(minWidth: 180, maxWidth: .infinity)

            Button("Attach All") {
                hosts.selection.formUnion(rows.map(\.id))
                store.requestHostsBulkRestore(rows.map(\.session), on: selectedRemoteHost)
            }
            .buttonStyle(HolyGhosttyProminentButtonStyle())
            .disabled(rows.isEmpty || isAttaching)
            .help("Attach to all \(rows.count) running sessions on \(connectionTitle), including rows hidden by search. No sessions are created or resumed.")
            .accessibilityIdentifier("hosts-attach-all")

            Button(allSelected ? "Clear Selection" : "Select All") {
                if allSelected {
                    hosts.selection.subtract(visibleIDs)
                } else {
                    hosts.selection.formUnion(visibleIDs)
                }
            }
            .buttonStyle(HolyGhosttyActionButtonStyle())
            .disabled(visibleIDs.isEmpty)

            Button(hosts.activity(for: currentScope).needsRetry ? "Retry" : "Refresh") { refreshCurrentConnection() }
                .buttonStyle(HolyGhosttyActionButtonStyle())
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(HolyGhosttyTheme.bgElevated)
    }

    @ViewBuilder
    private func emptyState(rows: [HolyHostsRow], activity: HolyHostsActivity, needle: String) -> some View {
        if !rows.isEmpty {
            HolyGhosttyEmptyStateView(
                title: "No matches",
                subtitle: "No session on \(connectionTitle) matches “\(searchText.trimmingCharacters(in: .whitespacesAndNewlines))”.",
                symbol: "magnifyingglass"
            )
        } else if activity.isBusy {
            HolyGhosttyEmptyStateView(
                title: "Looking for sessions",
                subtitle: "Sessions appear here as each tmux server answers.",
                symbol: "rectangle.stack"
            )
        } else if activity.needsRetry {
            VStack(spacing: 12) {
                HolyGhosttyEmptyStateView(
                    title: "Could not read sessions",
                    subtitle: "Retry the connection. Open Details for the source errors.",
                    symbol: "exclamationmark.triangle"
                )

                if let host = selectedRemoteHost, HolyWorkspaceStore.isHostConfigurationError(activity.error ?? "") {
                    Button("Manage Hosts…") {
                        store.remoteHostsPresented = false
                        store.presentManageHosts(selecting: host.id)
                    }
                    .buttonStyle(HolyGhosttyActionButtonStyle())
                }
            }
        } else {
            HolyGhosttyEmptyStateView(
                title: "No tmux sessions found",
                subtitle: emptyDiscoverySubtitle,
                symbol: "rectangle.stack"
            )
        }
    }

    // MARK: - Bulk bar

    private func bulkBar(selected: [HolyHostsRow]) -> some View {
        let bulk = hosts.bulkRestore
        let isRestoring = bulk.map { !$0.isFinished } ?? false

        return HStack(spacing: 10) {
            Text(selected.isEmpty
                ? "Attach to running sessions after Clear"
                : (selected.count == 1 ? "1 selected" : "\(selected.count) selected"))
                .font(.system(size: 11, weight: selected.isEmpty ? .regular : .semibold, design: .rounded))
                .foregroundStyle(selected.isEmpty ? HolyGhosttyTheme.textTertiary : HolyGhosttyTheme.textPrimary)
                .lineLimit(1)

            if !hosts.selection.isEmpty {
                Button("Clear Selection") { hosts.selection.removeAll() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(HolyGhosttyTheme.halo)
                    .disabled(isRestoring)
                    .accessibilityIdentifier("hosts-clear-selection")
            }

            Spacer(minLength: 8)

            if let bulk {
                HStack(spacing: 6) {
                    HolyHostsSpinnerSlot(isBusy: isRestoring)

                    Text(bulk.summary)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(bulk.failed.isEmpty ? HolyGhosttyTheme.textSecondary : HolyGhosttyTheme.danger)
                        .lineLimit(1)

                    Button("Results") { showsBulkResults.toggle() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(HolyGhosttyTheme.halo)
                        .popover(isPresented: $showsBulkResults, arrowEdge: .top) {
                            HolyHostsBulkResults(restore: bulk)
                        }

                    if bulk.isFinished {
                        HolyGhosttyCloseButton(
                            action: { store.dismissHostsBulkRestore() },
                            size: .compact,
                            label: "Dismiss the attachment results"
                        )
                    }
                }
            }

            Button("Attach Selected") {
                store.requestHostsBulkRestore(selected.map(\.session), on: selectedRemoteHost)
            }
            .buttonStyle(HolyGhosttyProminentButtonStyle())
            .disabled(selected.isEmpty || isRestoring)
            .opacity(selected.isEmpty || isRestoring ? 0.45 : 1)
            .help("Attach to the selected running tmux sessions. Use Restore Sessions for crash recovery.")
            .accessibilityIdentifier("hosts-attach-selected")

            Menu {
                Button("Kill Selected on Server…", role: .destructive) {
                    requestKill(ofRowIDs: selected.map(\.id))
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(selected.isEmpty)
            .help("More actions for the selected sessions")
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(HolyGhosttyTheme.bgElevated)
    }

    // MARK: - Actions

    private func toggleSelection(_ rowID: String) {
        hosts.selection.formSymmetricDifference([rowID])
    }

    /// Restore, retry or open: one request, resolved against the row as it is
    /// now. The store drops a repeat while the same row is connecting.
    private func performPrimaryAction(_ rowID: String) {
        guard let row = hosts.rows(for: currentScope).first(where: { $0.id == rowID }) else { return }
        store.requestHostsRestore(row.session, on: selectedRemoteHost)
    }

    private func refreshCurrentConnection() {
        // The user asked, so the list may be put back in order now. What the
        // refresh then learns is applied to rows where they stand.
        hosts.sortRows(for: currentScope)
        switch selectedConnection {
        case .local:
            store.refreshLocalTmuxSessions()
        case .remote:
            if let host = selectedRemoteHost { store.refreshRemoteSessions(for: host) }
        }
    }

    private func requestKill(ofRowIDs rowIDs: [String]) {
        let wanted = Set(rowIDs)
        let sessions = hosts.rows(for: currentScope).filter { wanted.contains($0.id) }.map(\.session)
        guard !sessions.isEmpty else { return }
        let host = selectedRemoteHost
        let store = store
        killConfirmation = HolyDiscoveredKillRequest(sessions: sessions) { session in
            if let host {
                store.killDiscoveredRemoteTmuxSession(session, on: host)
            } else {
                store.killDiscoveredLocalTmuxSession(session)
            }
        }
    }

    private func ensureSelection() {
        if case let .remote(id) = selectedConnection,
           !hosts.remoteHosts.contains(where: { $0.id == id }) {
            selectedConnection = .local
        }
    }

    private func refreshIfNeeded() {
        switch selectedConnection {
        case .local:
            if hosts.rows(for: .local).isEmpty && !hosts.activity(for: .local).isBusy {
                store.refreshLocalTmuxSessions()
            }
        case .remote:
            guard let host = selectedRemoteHost,
                  hosts.rows(for: .remote(host.id)).isEmpty,
                  !hosts.activity(for: .remote(host.id)).isBusy else {
                return
            }
            store.refreshRemoteSessions(for: host)
        }
    }

    private func selectRemoteHost(_ host: HolyRemoteHostRecord) {
        store.selectedRemoteHostID = host.id
        selectedConnection = .remote(host.id)
    }

    // MARK: - Derived

    private var currentScope: HolyHostsScope {
        if case let .remote(id) = selectedConnection, selectedRemoteHost != nil { return .remote(id) }
        return .local
    }

    private var selectedRemoteHost: HolyRemoteHostRecord? {
        guard case let .remote(id) = selectedConnection else { return nil }
        return hosts.remoteHosts.first(where: { $0.id == id })
    }

    private var connectionTitle: String {
        selectedRemoteHost?.displayTitle ?? store.localMachineDisplayName
    }

    private var connectionDetails: [(label: String, value: String)] {
        if let host = selectedRemoteHost {
            return [("Type", "SSH"), ("Address", host.subtitle), ("Probe", host.tmuxSummary)]
        }
        return [("Type", "Local"), ("Address", "This Mac"), ("Sources", "Available user tmux sockets")]
    }

    private var sortedRemoteHosts: [HolyRemoteHostRecord] {
        hosts.remoteHosts.sorted {
            $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending
        }
    }

    private var connectionCountText: String {
        let count = hosts.remoteHosts.count + 1
        return count == 1 ? "1 connection" : "\(count) connections"
    }

    private func connectionStatusText(for scope: HolyHostsScope, idle: String) -> String {
        hosts.activity(for: scope).error == nil ? idle : "Refresh failed"
    }

    private func connectionStatusColor(for scope: HolyHostsScope) -> Color {
        hosts.activity(for: scope).error == nil ? HolyGhosttyTheme.textTertiary : HolyGhosttyTheme.danger
    }

    private var emptyDiscoverySubtitle: String {
        guard let host = selectedRemoteHost,
              host.tmuxSocketName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank != nil else {
            return "No sessions were found in the available tmux sources."
        }
        return "No sessions were found on \(host.tmuxSummary.lowercased())."
    }

    /// How the fleet divides by agent, read in place of group headers. A row
    /// keeps its position while its details arrive, so the grouping is told
    /// here and on each row instead of by moving rows between sections.
    static func runtimeTally(of rows: [HolyHostsRow]) -> String {
        var counts: [HolySessionRuntime?: Int] = [:]
        for row in rows { counts[row.runtime, default: 0] += 1 }
        let order = HolySessionRuntime.optionalRosterOrder
        return order.compactMap { runtime in
            guard let count = counts[runtime], count > 0 else { return nil }
            return "\(runtime?.displayName ?? "Unclassified") \(count)"
        }
        .joined(separator: " · ")
    }

    // MARK: - Small pieces

    private func connectionGroupLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(HolyGhosttyTheme.textTertiary)
            .textCase(.uppercase)
            .tracking(0.5)
            .padding(.horizontal, 6)
    }
}

private enum HolyConnectionSelection: Equatable {
    case local
    case remote(UUID)
}

// MARK: - Search

private struct HolyHostsSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(HolyGhosttyTheme.textTertiary)

            TextField("Search project, agent, task or session", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(HolyGhosttyTheme.textPrimary)

            Button {
                text = ""
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
            }
            .buttonStyle(.plain)
            .opacity(text.isEmpty ? 0 : 1)
            .disabled(text.isEmpty)
            .help("Clear the search")
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(HolyGhosttyTheme.bgSurface)
        )
    }
}

// MARK: - Status

/// A spinner's place, held whether or not anything is spinning: a refresh
/// starting or ending moves nothing beside it, and nothing animates while idle.
struct HolyHostsSpinnerSlot: View {
    let isBusy: Bool

    var body: some View {
        ZStack {
            if isBusy {
                ProgressView()
                    .controlSize(.small)
                    .tint(HolyGhosttyTheme.halo)
            }
        }
        .frame(width: 16, height: 16)
    }
}

/// Freshness and failure in one line that never changes height.
private struct HolyHostsStatusBar: View {
    let line: HolyHostsStatusLine
    let tally: String
    let details: [(label: String, value: String)]
    @Binding var showsDetails: Bool

    var body: some View {
        HStack(spacing: 8) {
            HolyHostsSpinnerSlot(isBusy: line.isBusy)

            Text(line.text)
                .font(.system(size: 11))
                .foregroundStyle(color)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            Text(tally)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(HolyGhosttyTheme.textTertiary)
                .lineLimit(1)

            Button("Details") { showsDetails.toggle() }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HolyGhosttyTheme.halo)
                .popover(isPresented: $showsDetails, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(Array(details.enumerated()), id: \.offset) { _, detail in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(detail.label)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
                                    .frame(width: 104, alignment: .leading)

                                Text(detail.value)
                                    .font(.system(size: 11))
                                    .foregroundStyle(HolyGhosttyTheme.textPrimary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(14)
                    .frame(width: 440)
                    .background(HolyGhosttyTheme.bg)
                }
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(HolyGhosttyTheme.bg)
    }

    private var color: Color {
        switch line.tone {
        case .normal: return HolyGhosttyTheme.textSecondary
        case .warning: return HolyGhosttyTheme.warning
        case .danger: return HolyGhosttyTheme.danger
        }
    }
}

// MARK: - List

/// The rows of one connection. Equatable on what it draws, so a status-line or
/// progress update elsewhere in the sheet does not rebuild it, and lazy, so a
/// large fleet lays out only the rows on screen.
private struct HolyHostsRowList: View, Equatable {
    let rows: [HolyHostsRow]
    let statuses: [String: HolyHostsRowStatus]
    let selection: Set<String>
    let onToggleSelected: (String) -> Void
    let onPrimary: (String) -> Void
    let onKill: (String) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rows == rhs.rows && lhs.statuses == rhs.statuses && lhs.selection == rhs.selection
    }

    var body: some View {
        ScrollView {
            // Eager on purpose: LazyVStack has livelocked the main thread under hard scrolling.
            VStack(spacing: 0) {
                ForEach(rows) { row in
                    HolyHostsSessionRowView(
                        row: row,
                        status: statuses[row.id] ?? .needsViewer,
                        isSelected: selection.contains(row.id),
                        onToggleSelected: { onToggleSelected(row.id) },
                        onPrimary: { onPrimary(row.id) },
                        onKill: { onKill(row.id) }
                    )
                    .equatable()
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}

/// The fixed measures of a session row. Every row is this tall and ends in
/// the same two cells, so a row's place follows from its index alone.
enum HolyHostsRowMetrics {
    static let height: CGFloat = 46
    static let horizontalPadding: CGFloat = 12
    static let spacing: CGFloat = 10
    /// The primary action cell: Restore, Connecting, Open or Retry.
    static let actionWidth: CGFloat = 112
    /// The cell of the secondary-actions button at the end of the row.
    static let moreWidth: CGFloat = 22
}

/// One session. Its height never changes: a failure takes the place of the
/// second line instead of adding one, so a result never pushes the rows below.
private struct HolyHostsSessionRowView: View, Equatable {
    let row: HolyHostsRow
    let status: HolyHostsRowStatus
    let isSelected: Bool
    let onToggleSelected: () -> Void
    let onPrimary: () -> Void
    let onKill: () -> Void
    @State private var showsMore = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.status == rhs.status && lhs.isSelected == rhs.isSelected
    }

    var body: some View {
        HStack(alignment: .center, spacing: HolyHostsRowMetrics.spacing) {
            Button(action: onToggleSelected) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? HolyGhosttyTheme.halo : HolyGhosttyTheme.textTertiary)
            }
            .buttonStyle(.plain)
            .help(isSelected ? "Deselect session" : "Select session")

            Image(systemName: row.runtime?.connectionSymbolName ?? "square.dashed")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(row.runtime?.connectionTint ?? HolyGhosttyTheme.textTertiary)
                .frame(width: 18)
                .help(row.runtime?.displayName ?? "Unclassified")

            VStack(alignment: .leading, spacing: 3) {
                Text(row.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HolyGhosttyTheme.textPrimary)
                    .lineLimit(1)

                Text(secondaryLine)
                    .font(.system(size: 10))
                    .foregroundStyle(failure == nil ? HolyGhosttyTheme.textSecondary : HolyGhosttyTheme.danger)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(secondaryLine)
            }
            .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 3) {
                Text(row.session.isStale ? "Last known · refresh to verify" : row.activity)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(row.session.isStale ? HolyGhosttyTheme.warning : HolyGhosttyTheme.textSecondary)
                    .lineLimit(1)

                Text(row.location)
                    .font(.system(size: 9))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
                    .lineLimit(1)
            }
            .frame(width: 170, alignment: .trailing)

            primaryAction
                .frame(width: HolyHostsRowMetrics.actionWidth, alignment: .trailing)

            // A plain button and a popover, not a `Menu`. SwiftUI backs every
            // `Menu` with an AppKit pop-up button; on a 200-row list that
            // button measured as the largest single cost of building a row and
            // of scrolling past one.
            Button {
                showsMore = true
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HolyGhosttyTheme.textSecondary)
                    .frame(width: HolyHostsRowMetrics.moreWidth, height: HolyHostsRowMetrics.moreWidth)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("More actions for this session")
            .popover(isPresented: $showsMore, arrowEdge: .trailing) {
                Button("Kill Session on Server…", role: .destructive) {
                    showsMore = false
                    onKill()
                }
                .buttonStyle(HolyGhosttyActionButtonStyle())
                .tint(HolyGhosttyTheme.danger)
                .padding(10)
                .background(HolyGhosttyTheme.bg)
            }
        }
        .padding(.horizontal, HolyHostsRowMetrics.horizontalPadding)
        .frame(height: HolyHostsRowMetrics.height)
        .background(isSelected ? HolyGhosttyTheme.halo.opacity(0.12) : HolyGhosttyTheme.bgElevated.opacity(0.72))
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggleSelected)
        .contextMenu {
            Button(status.actionTitle, action: onPrimary)
                .disabled(status == .connecting)
            Divider()
            Button("Kill Session on Server…", role: .destructive, action: onKill)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(HolyGhosttyTheme.border)
                .frame(height: 0.5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hosts.row.\(row.id)")
    }

    private var failure: String? {
        if case let .failed(reason) = status { return reason }
        return nil
    }

    private var secondaryLine: String {
        failure ?? row.detail
    }

    @ViewBuilder
    private var primaryAction: some View {
        switch status {
        case .connecting:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                    .tint(HolyGhosttyTheme.halo)
                Text(status.actionTitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(HolyGhosttyTheme.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            // A second click while connecting is a request already made. It
            // must not fall through to the row and toggle its selection.
            .contentShape(Rectangle())
            .onTapGesture {}
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("hosts.action.\(row.id)")
        case .needsViewer:
            Button(status.actionTitle, action: onPrimary)
                .buttonStyle(HolyGhosttyActionButtonStyle())
                .accessibilityIdentifier("hosts.action.\(row.id)")
        case .open:
            Button(status.actionTitle, action: onPrimary)
                .buttonStyle(HolyGhosttyActionButtonStyle())
                .tint(HolyGhosttyTheme.success)
                .overlay(alignment: .leading) {
                    Circle()
                        .fill(HolyGhosttyTheme.success)
                        .frame(width: 5, height: 5)
                        .offset(x: -9)
                }
                .accessibilityIdentifier("hosts.action.\(row.id)")
        case .failed:
            Button(status.actionTitle, action: onPrimary)
                .buttonStyle(HolyGhosttyActionButtonStyle())
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(HolyGhosttyTheme.danger.opacity(0.9), lineWidth: 1)
                )
                .accessibilityIdentifier("hosts.action.\(row.id)")
        }
    }
}

// MARK: - Bulk results

/// One line per requested session, with what happened to it.
private struct HolyHostsBulkResults: View {
    let restore: HolyHostsBulkRestore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 7) {
                Text(restore.summary)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HolyGhosttyTheme.textPrimary)

                ForEach(restore.entries) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: symbol(for: entry))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(color(for: entry))
                            .frame(width: 14)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(HolyGhosttyTheme.textPrimary)
                                .lineLimit(1)

                            Text(text(for: entry))
                                .font(.system(size: 10))
                                .foregroundStyle(HolyGhosttyTheme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 440)
        .frame(minHeight: 120, maxHeight: 420)
        .background(HolyGhosttyTheme.bg)
    }

    private func text(for entry: HolyHostsBulkRestore.Entry) -> String {
        switch entry.outcome {
        case nil: return "Waiting or connecting."
        case .opened: return "Already open. Nothing new was started."
        case .restored: return "Attached. The terminal is connected."
        case let .failed(failure): return failure.summary
        }
    }

    private func symbol(for entry: HolyHostsBulkRestore.Entry) -> String {
        switch entry.outcome {
        case nil: return "circle.dotted"
        case .opened, .restored: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private func color(for entry: HolyHostsBulkRestore.Entry) -> Color {
        switch entry.outcome {
        case nil: return HolyGhosttyTheme.textTertiary
        case .opened, .restored: return HolyGhosttyTheme.success
        case .failed: return HolyGhosttyTheme.danger
        }
    }
}

// MARK: - Supporting types

private struct HolyDiscoveredKillRequest: Identifiable {
    let id = UUID()
    let sessions: [HolyDiscoveredTmuxSession]
    let onKill: (HolyDiscoveredTmuxSession) -> Void

    var sessionIDs: Set<String> {
        Set(sessions.map(\.id))
    }

    var countLabel: String {
        sessions.count == 1 ? "Session" : "\(sessions.count) Sessions"
    }

    var confirmationTitle: String {
        sessions.count == 1
            ? "Kill tmux session “\(sessions[0].displayTitle)”?"
            : "Kill \(sessions.count) tmux sessions?"
    }

    var confirmationMessage: String {
        let warning = "This permanently kills the session on its tmux server. Unsaved work in it will be lost and cannot be recovered."
        guard sessions.count > 1 else { return warning }

        if sessions.count <= 5 {
            let names = sessions.map { "• \($0.displayTitle)" }.joined(separator: "\n")
            return "\(warning)\n\n\(names)"
        }

        return warning
    }

    func perform() {
        for session in sessions {
            onKill(session)
        }
    }
}

private extension HolySessionRuntime {
    var connectionSymbolName: String {
        switch self {
        case .claude:
            return "sparkles"
        case .codex:
            return "arrow.triangle.2.circlepath"
        case .opencode:
            return "curlybraces"
        case .antigravity, .shoggoth:
            return "sparkle"
        case .shell:
            return "terminal"
        }
    }

    var connectionTint: Color {
        switch self {
        case .claude:
            return HolyGhosttyTheme.halo
        case .codex:
            return HolyGhosttyTheme.accent
        case .opencode:
            return HolyGhosttyTheme.success
        case .antigravity, .shoggoth:
            return HolyGhosttyTheme.accent
        case .shell:
            return HolyGhosttyTheme.textTertiary
        }
    }
}

struct HolyConnectionRow: View {
    let title: String
    let subtitle: String
    let symbolName: String
    let isSelected: Bool
    let isBusy: Bool
    let sessionCount: Int
    let statusText: String
    let statusColor: Color
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: symbolName)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isSelected ? HolyGhosttyTheme.halo : HolyGhosttyTheme.textTertiary)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(HolyGhosttyTheme.textPrimary)
                        .lineLimit(1)

                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(HolyGhosttyTheme.textSecondary)
                        .lineLimit(1)

                    Text(statusText)
                        .font(.system(size: 10))
                        .foregroundStyle(statusColor)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                HolyHostsSpinnerSlot(isBusy: isBusy)

                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(sessionCount)")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(HolyGhosttyTheme.textPrimary)

                    Text(sessionCount == 1 ? "session" : "sessions")
                        .font(.system(size: 9))
                        .foregroundStyle(HolyGhosttyTheme.textTertiary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(background)
        }
        .buttonStyle(.plain)
    }

    private var background: some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(isSelected ? HolyGhosttyTheme.bgSurface : Color.clear)
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(isSelected ? HolyGhosttyTheme.halo.opacity(0.36) : HolyGhosttyTheme.border.opacity(0.7), lineWidth: 0.8)
            )
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
