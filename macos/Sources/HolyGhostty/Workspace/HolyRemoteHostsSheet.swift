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
    @State private var editorHost: HolyRemoteHostRecord?
    @State private var killConfirmation: HolyDiscoveredKillRequest?
    @State private var agentBridgeStatuses: [UUID: HolyRemoteAgentBridgeHostStatus] = [:]
    @State private var agentBridgeBusyHostIDs: Set<UUID> = []
    @State private var agentBridgeConfirmation: HolyRemoteAgentBridgeConfirmation?
    @State private var showsHostSettings = false
    @State private var showsStatusDetails = false
    @State private var showsBulkResults = false
    @State private var cleanupHost: HolyRemoteHostRecord?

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
            reloadEditor()
            store.refreshConnectionOverview()
        }
        .sheet(item: $cleanupHost) { host in
            HolyHostLinkCleanupSheet(host: host)
        }
        .onChange(of: selectedConnection) { _ in
            reloadEditor()
            // Another connection's list was not on screen, so it may arrive in
            // order. The search stays: it is what the user is looking for.
            hosts.sortRows(for: currentScope)
            // Selection is per row and every action counts only the rows in
            // view, so each connection keeps its own: the failures of a bulk
            // restore stay selected while the user looks at another host.
            showsHostSettings = false
            showsStatusDetails = false
            refreshIfNeeded()
        }
        .onChange(of: hosts.remoteHosts.map(\.id)) { _ in
            ensureSelection()
            reloadEditor()
            let liveHostIDs = Set(hosts.remoteHosts.map(\.id))
            agentBridgeStatuses = agentBridgeStatuses.filter { liveHostIDs.contains($0.key) }
        }
        .confirmationDialog(
            agentBridgeConfirmation?.title ?? "",
            isPresented: Binding(
                get: { agentBridgeConfirmation != nil },
                set: { if !$0 { agentBridgeConfirmation = nil } }
            ),
            titleVisibility: .visible,
            presenting: agentBridgeConfirmation
        ) { request in
            Button(
                request.actionTitle,
                role: request.action == .remove ? .destructive : nil
            ) {
                performAgentBridgeAction(request)
                agentBridgeConfirmation = nil
            }
            Button("Cancel", role: .cancel) { agentBridgeConfirmation = nil }
        } message: { request in
            Text(request.message)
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
                Text("Connections")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(HolyGhosttyTheme.halo)

                Text(connectionCountText)
                    .font(.system(size: 11))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)

                Spacer()

                Button("Restore Sessions…") {
                    store.remoteHostsPresented = false
                    store.presentRestore()
                }
                .buttonStyle(HolyGhosttyActionButtonStyle())
                .help("Recreate missing sessions and resume their conversations after a crash or reboot.")
                .accessibilityIdentifier("hosts-crash-restore")

                Button("Refresh All") { store.refreshConnectionOverview() }
                    .buttonStyle(HolyGhosttyActionButtonStyle())

                Menu("Add Host") {
                    Button("New SSH Host") { addRemoteHost() }
                    Divider()
                    Button("Import from SSH Config") { store.importRemoteHostsFromSSHConfig() }
                    Button("Import Tailscale Macs") { store.importRemoteHostsFromTailscale() }
                }
                .buttonStyle(HolyGhosttyActionButtonStyle())
                .fixedSize()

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

    // MARK: - Host selector

    private var connectionList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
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
                    Text("Add or import SSH hosts. Local devices and phones are filtered out.")
                        .font(.system(size: 11))
                        .foregroundStyle(HolyGhosttyTheme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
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

            Button("Refresh") { refreshCurrentConnection() }
                .buttonStyle(HolyGhosttyActionButtonStyle())

            if let host = selectedRemoteHost {
                Button("Cleanup Blocks") { cleanupHost = host }
                    .buttonStyle(HolyGhosttyActionButtonStyle())
                    .help("Inspect Host Link cleanup evidence and explicitly unlock an affected socket.")
                    .accessibilityIdentifier("hosts-cleanup-blocks")
                Button("Host Settings") { showsHostSettings.toggle() }
                    .buttonStyle(HolyGhosttyActionButtonStyle())
                    .popover(isPresented: $showsHostSettings, arrowEdge: .bottom) {
                        hostSettings(for: host)
                    }
            }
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
        } else if let error = activity.error {
            HolyGhosttyEmptyStateView(
                title: "Could not read sessions",
                subtitle: error,
                symbol: "exclamationmark.triangle"
            )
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

    // MARK: - Host settings

    private func hostSettings(for host: HolyRemoteHostRecord) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                editorSection

                HStack(spacing: 8) {
                    Button("Save", action: saveEditor)
                        .buttonStyle(HolyGhosttyActionButtonStyle())

                    Spacer()

                    Button("Delete Host") {
                        showsHostSettings = false
                        store.deleteRemoteHost(host)
                    }
                    .buttonStyle(HolyGhosttyActionButtonStyle())
                    .tint(HolyGhosttyTheme.danger)
                }

                remoteAgentBridgeSection(for: host)
            }
            .padding(14)
        }
        .frame(width: 460)
        .frame(minHeight: 380)
        .background(HolyGhosttyTheme.bg)
        .onAppear { refreshAgentBridgeStatus(for: host) }
    }

    private var editorSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionLabel("Remote SSH")

            labeledField("Name", text: editorBinding(\.label), placeholder: "Workstation")
            labeledField("SSH Destination", text: editorBinding(\.sshDestination), placeholder: "workstation")

            DisclosureGroup("Advanced") {
                VStack(alignment: .leading, spacing: 8) {
                    labeledField("Tmux Socket Override", text: editorOptionalBinding(\.tmuxSocketName), placeholder: "holy")

                    Text("Leave this blank for automatic discovery. Holy checks both the default tmux server and the holy socket.")
                        .font(.system(size: 11))
                        .foregroundStyle(HolyGhosttyTheme.textTertiary)
                }
                .padding(.top, 4)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(HolyGhosttyTheme.textSecondary)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(HolyGhosttyTheme.bgElevated)
        )
    }

    private func remoteAgentBridgeSection(for host: HolyRemoteHostRecord) -> some View {
        let entry = currentAgentBridgeStatus(for: host)
        let isBusy = agentBridgeBusyHostIDs.contains(host.id)

        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                sectionLabel("Authoritative Agent Indicators")
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(HolyGhosttyTheme.halo)
                }
                Spacer()

                Button("Check") { refreshAgentBridgeStatus(for: host, force: true) }
                    .buttonStyle(HolyGhosttyActionButtonStyle())
                    .disabled(isBusy)

                if let result = entry?.result {
                    switch result.state {
                    case .notInstalled:
                        Button("Set Up…") {
                            requestAgentBridgeAction(.install, on: host)
                        }
                        .buttonStyle(HolyGhosttyActionButtonStyle())
                        .disabled(isBusy)
                    case .partial:
                        Button("Finish Setup…") {
                            requestAgentBridgeAction(.install, on: host)
                        }
                        .buttonStyle(HolyGhosttyActionButtonStyle())
                        .disabled(isBusy)
                    case .installed:
                        Button("Remove…") {
                            requestAgentBridgeAction(.remove, on: host)
                        }
                        .buttonStyle(HolyGhosttyActionButtonStyle())
                        .disabled(isBusy)
                    case .blocked:
                        EmptyView()
                    }
                }
            }

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: agentBridgeStatusSymbol(entry: entry, isBusy: isBusy))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(agentBridgeStatusColor(entry: entry, isBusy: isBusy))
                    .frame(width: 14)

                VStack(alignment: .leading, spacing: 4) {
                    Text(agentBridgeStatusText(entry: entry, isBusy: isBusy))
                        .font(.system(size: 11))
                        .foregroundStyle(HolyGhosttyTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Claude Code, Codex, OpenCode, and future adapters publish the same state-only protocol. Remote settings stay on this host; Holy never downloads their contents.")
                        .font(.system(size: 10))
                        .foregroundStyle(HolyGhosttyTheme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)

                    if entry?.result?.manualTrustHarnesses.contains("codex") == true {
                        Text("Codex still requires you to run /hooks once in a Codex session on this host and approve Holy’s exact handlers.")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(HolyGhosttyTheme.halo.opacity(0.86))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(HolyGhosttyTheme.bgElevated)
        )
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

    private func reloadEditor() {
        editorHost = selectedRemoteHost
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

    private func addRemoteHost() {
        store.createRemoteHost()
        if let selectedRemoteHostID = store.selectedRemoteHostID {
            selectedConnection = .remote(selectedRemoteHostID)
        }
        reloadEditor()
        showsHostSettings = true
    }

    private func selectRemoteHost(_ host: HolyRemoteHostRecord) {
        store.selectedRemoteHostID = host.id
        selectedConnection = .remote(host.id)
    }

    private func saveEditor() {
        guard let editorHost else { return }
        store.upsertRemoteHost(editorHost)
        selectedConnection = .remote(editorHost.id)
        agentBridgeStatuses.removeValue(forKey: editorHost.id)
        refreshAgentBridgeStatus(for: editorHost, force: true)
        reloadEditor()
    }

    // MARK: - Agent bridge

    private func currentAgentBridgeStatus(
        for host: HolyRemoteHostRecord
    ) -> HolyRemoteAgentBridgeHostStatus? {
        guard let entry = agentBridgeStatuses[host.id],
              entry.sshDestination == host.normalized().sshDestination else {
            return nil
        }
        return entry
    }

    private func refreshAgentBridgeStatus(
        for host: HolyRemoteHostRecord,
        force: Bool = false
    ) {
        let normalized = host.normalized()
        guard !normalized.sshDestination.isEmpty,
              !agentBridgeBusyHostIDs.contains(host.id) else { return }
        if !force, currentAgentBridgeStatus(for: normalized) != nil { return }

        agentBridgeBusyHostIDs.insert(host.id)
        Task {
            do {
                let result = try await HolyRemoteAgentStateBridgeService.shared.inspect(normalized)
                await MainActor.run {
                    agentBridgeBusyHostIDs.remove(host.id)
                    guard store.remoteHosts.first(where: { $0.id == host.id })?
                        .normalized().sshDestination == normalized.sshDestination else { return }
                    agentBridgeStatuses[host.id] = .init(
                        sshDestination: normalized.sshDestination,
                        result: result,
                        errorMessage: nil
                    )
                }
            } catch {
                await MainActor.run {
                    agentBridgeBusyHostIDs.remove(host.id)
                    guard store.remoteHosts.first(where: { $0.id == host.id })?
                        .normalized().sshDestination == normalized.sshDestination else { return }
                    agentBridgeStatuses[host.id] = .init(
                        sshDestination: normalized.sshDestination,
                        result: nil,
                        errorMessage: error.localizedDescription
                    )
                }
            }
        }
    }

    private func requestAgentBridgeAction(
        _ action: HolyRemoteAgentStateBridgeService.Action,
        on host: HolyRemoteHostRecord
    ) {
        guard action == .install || action == .remove else { return }
        agentBridgeConfirmation = .init(action: action, host: host.normalized())
    }

    private func performAgentBridgeAction(_ request: HolyRemoteAgentBridgeConfirmation) {
        let host = request.host
        guard !agentBridgeBusyHostIDs.contains(host.id) else { return }
        agentBridgeBusyHostIDs.insert(host.id)

        Task {
            do {
                let result: HolyRemoteAgentStateBridgeResult
                switch request.action {
                case .install:
                    result = try await HolyRemoteAgentStateBridgeService.shared.install(on: host)
                case .remove:
                    result = try await HolyRemoteAgentStateBridgeService.shared.remove(from: host)
                case .inspect:
                    return
                }
                await MainActor.run {
                    agentBridgeBusyHostIDs.remove(host.id)
                    guard store.remoteHosts.first(where: { $0.id == host.id })?
                        .normalized().sshDestination == host.sshDestination else { return }
                    agentBridgeStatuses[host.id] = .init(
                        sshDestination: host.sshDestination,
                        result: result,
                        errorMessage: nil
                    )
                }
            } catch {
                await MainActor.run {
                    agentBridgeBusyHostIDs.remove(host.id)
                    guard store.remoteHosts.first(where: { $0.id == host.id })?
                        .normalized().sshDestination == host.sshDestination else { return }
                    agentBridgeStatuses[host.id] = .init(
                        sshDestination: host.sshDestination,
                        result: nil,
                        errorMessage: error.localizedDescription
                    )
                }
            }
        }
    }

    private func agentBridgeStatusText(
        entry: HolyRemoteAgentBridgeHostStatus?,
        isBusy: Bool
    ) -> String {
        if isBusy { return "Checking this host without copying its configuration…" }
        if let error = entry?.errorMessage?.nilIfBlank { return error }
        guard let result = entry?.result else {
            return "Not checked on this host yet."
        }
        switch result.state {
        case .notInstalled:
            return "Not set up on this host."
        case .partial:
            return "A partial Holy-owned setup was found. Finish Setup will safely reconcile it."
        case .installed:
            return "Installed on this host for the current adapter manifest."
        case let .blocked(reason):
            return "Blocked without changing files: \(reason)"
        }
    }

    private func agentBridgeStatusSymbol(
        entry: HolyRemoteAgentBridgeHostStatus?,
        isBusy: Bool
    ) -> String {
        if isBusy { return "arrow.trianglehead.2.clockwise.rotate.90" }
        if entry?.errorMessage != nil { return "exclamationmark.triangle" }
        guard let state = entry?.result?.state else { return "questionmark.circle" }
        switch state {
        case .notInstalled: return "circle"
        case .partial: return "circle.lefthalf.filled"
        case .installed: return "checkmark.circle.fill"
        case .blocked: return "exclamationmark.triangle.fill"
        }
    }

    private func agentBridgeStatusColor(
        entry: HolyRemoteAgentBridgeHostStatus?,
        isBusy: Bool
    ) -> Color {
        if isBusy { return HolyGhosttyTheme.halo }
        if entry?.errorMessage != nil { return HolyGhosttyTheme.danger }
        guard let state = entry?.result?.state else { return HolyGhosttyTheme.textTertiary }
        switch state {
        case .installed: return HolyGhosttyTheme.success
        case .partial: return HolyGhosttyTheme.warning
        case .blocked: return HolyGhosttyTheme.danger
        case .notInstalled: return HolyGhosttyTheme.textTertiary
        }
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
        return [("Type", "Local"), ("Address", "This Mac"), ("Probe", "Default tmux + holy")]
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
            return "No sessions were found on the default tmux server or the holy socket."
        }
        return "No sessions were found on \(host.tmuxSummary.lowercased())."
    }

    /// How the fleet divides by agent, read in place of group headers. A row
    /// keeps its position while its details arrive, so the grouping is told
    /// here and on each row instead of by moving rows between sections.
    static func runtimeTally(of rows: [HolyHostsRow]) -> String {
        var counts: [HolySessionRuntime?: Int] = [:]
        for row in rows { counts[row.runtime, default: 0] += 1 }
        let order: [HolySessionRuntime?] = [.claude, .codex, .opencode, .shell, nil]
        return order.compactMap { runtime in
            guard let count = counts[runtime], count > 0 else { return nil }
            return "\(runtime?.displayName ?? "Unclassified") \(count)"
        }
        .joined(separator: " · ")
    }

    // MARK: - Small pieces

    private func labeledField(_ label: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(HolyGhosttyTheme.textTertiary)

            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(HolyGhosttyTheme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(HolyGhosttyTheme.bgSurface)
                )
        }
    }

    private func editorBinding(_ keyPath: WritableKeyPath<HolyRemoteHostRecord, String>) -> Binding<String> {
        Binding(
            get: { editorHost?[keyPath: keyPath] ?? "" },
            set: { value in
                guard var editorHost else { return }
                editorHost[keyPath: keyPath] = value
                self.editorHost = editorHost
            }
        )
    }

    private func editorOptionalBinding(_ keyPath: WritableKeyPath<HolyRemoteHostRecord, String?>) -> Binding<String> {
        Binding(
            get: { editorHost?[keyPath: keyPath] ?? "" },
            set: { value in
                guard var editorHost else { return }
                editorHost[keyPath: keyPath] = value.nilIfBlank
                self.editorHost = editorHost
            }
        )
    }

    private func connectionGroupLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(HolyGhosttyTheme.textTertiary)
            .textCase(.uppercase)
            .tracking(0.5)
            .padding(.horizontal, 6)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(HolyGhosttyTheme.halo.opacity(0.75))
            .textCase(.uppercase)
            .tracking(0.5)
    }
}

/// Explicit recovery stays separate from refresh and session attachment.
/// Loading this sheet reads evidence; only a reviewed Unlock writes anything.
private struct HolyHostLinkCleanupSheet: View {
    let host: HolyRemoteHostRecord
    @Environment(\.dismiss) private var dismiss
    @State private var blocks: [HolyHostLinkCleanupBlock] = []
    @State private var selected: HolyHostLinkCleanupBlock?
    @State private var reason = ""
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cleanup Blocks: \(host.displayTitle)").font(.headline)
            Text("A helper whose cleanup could not be confirmed can block writes to its socket. Unlock allows writes without stopping that helper.")
                .fixedSize(horizontal: false, vertical: true)
            if let message { Text(message).textSelection(.enabled) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(blocks) { block in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(block.evidenceDescription)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                            Button("Review Unlock…") { selected = block; reason = "" }
                                .disabled(busy)
                                .accessibilityIdentifier("hosts-cleanup-review-\(block.marker)")
                        }
                        Divider()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let selected {
                Text("Unlock \(selected.scopeDescription) on \(selected.host)? The evidence and your account will be recorded.")
                TextField("Reason it is safe to allow writes", text: $reason)
                    .accessibilityIdentifier("hosts-cleanup-reason")
                HStack {
                    Button("Unlock", role: .destructive) { unlock(selected) }
                        .disabled(busy || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("hosts-cleanup-unlock")
                    Button("Cancel") { self.selected = nil }
                        .disabled(busy)
                }
            }
            HStack {
                Button("Refresh Evidence") { refresh() }.disabled(busy)
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Done") { dismiss() }.disabled(busy)
            }
        }
        .padding(20)
        .frame(width: 640, height: 520)
        .onAppear { refresh() }
    }

    private func refresh() {
        busy = true
        selected = nil
        Task {
            do {
                blocks = try await HolyHostLinkHostsAdapter.cleanupBlocks(on: host)
                message = blocks.isEmpty ? "No unresolved cleanup blocks on this host." : nil
            } catch { message = error.localizedDescription }
            busy = false
        }
    }

    private func unlock(_ block: HolyHostLinkCleanupBlock) {
        busy = true
        Task {
            do {
                try await HolyHostLinkHostsAdapter.unlockCleanup(block, on: host, reason: reason)
                selected = nil
                blocks = try await HolyHostLinkHostsAdapter.cleanupBlocks(on: host)
                message = "Unlocked \(block.scopeDescription). The host recorded the evidence, account, and reason."
            } catch { message = error.localizedDescription }
            busy = false
        }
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
private struct HolyHostsSpinnerSlot: View {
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
            LazyVStack(spacing: 0) {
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
                Text(row.activity)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(HolyGhosttyTheme.textSecondary)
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
            // of scrolling past one (2026-11-06, mn-bad108 return).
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

private struct HolyRemoteAgentBridgeHostStatus {
    let sshDestination: String
    let result: HolyRemoteAgentStateBridgeResult?
    let errorMessage: String?
}

private struct HolyRemoteAgentBridgeConfirmation: Identifiable {
    let action: HolyRemoteAgentStateBridgeService.Action
    let host: HolyRemoteHostRecord

    var id: String {
        "\(host.id.uuidString):\(action.rawValue)"
    }

    var title: String {
        switch action {
        case .install:
            "Set up authoritative indicators on \(host.displayTitle)?"
        case .remove:
            "Remove authoritative indicators from \(host.displayTitle)?"
        case .inspect:
            "Inspect authoritative indicators on \(host.displayTitle)?"
        }
    }

    var actionTitle: String {
        switch action {
        case .install: "Set Up on This Host"
        case .remove: "Remove from This Host"
        case .inspect: "Inspect This Host"
        }
    }

    var message: String {
        switch action {
        case .install:
            "Holy will connect to \(host.sshDestination), merge its exact-owned Claude and Codex lifecycle hooks, configure the Codex committed-turn notifier, and install one Holy-owned helper and OpenCode plugin. Existing settings stay on the remote host and unrelated values are preserved; a foreign Codex notifier blocks setup instead of being overwritten. Codex hook trust still requires /hooks on that host."
        case .remove:
            "Holy will connect to \(host.sshDestination) and remove only its exact-owned handlers, Codex notifier, helper, and OpenCode plugin. Other remote configuration is preserved."
        case .inspect:
            "Holy will read status codes from \(host.sshDestination) without returning its configuration contents."
        }
    }
}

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
        case .shell:
            return HolyGhosttyTheme.textTertiary
        }
    }
}

private struct HolyConnectionRow: View {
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
