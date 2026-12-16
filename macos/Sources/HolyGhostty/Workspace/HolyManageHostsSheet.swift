import SwiftUI

struct HolyManageHostsDependencies: Sendable {
    var loadCleanupBlocks: @Sendable (HolyRemoteHostRecord) async throws -> [HolyHostLinkCleanupBlock]
    var unlockCleanupBlock: @Sendable (HolyHostLinkCleanupBlock, HolyRemoteHostRecord, String) async throws -> Void

    static let production = Self(
        loadCleanupBlocks: { try await HolyHostLinkHostsAdapter.cleanupBlocks(on: $0) },
        unlockCleanupBlock: { block, host, reason in
            try await HolyHostLinkHostsAdapter.unlockCleanup(block, on: host, reason: reason)
        }
    )
}

/// Host maintenance moved out of Attach: SSH configuration, host deletion,
/// authoritative agent-indicator setup, and Host Link cleanup unlocks live here.
struct HolyManageHostsSheet: View {
    let store: HolyWorkspaceStore
    let dependencies: HolyManageHostsDependencies
    @ObservedObject private var hosts: HolyHostsPresentation
    @State private var selectedConnection: Selection = .local
    @State private var editorHost: HolyRemoteHostRecord?
    @State private var deleteConfirmationHost: HolyRemoteHostRecord?
    @State private var cleanupHost: HolyRemoteHostRecord?
    @State private var localSourceText = ""

    enum Selection: Equatable {
        case local
        case remote(UUID)
    }

    init(
        store: HolyWorkspaceStore,
        dependencies: HolyManageHostsDependencies = .production
    ) {
        self.store = store
        self.dependencies = dependencies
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
                    hostList
                        .frame(minWidth: 300, idealWidth: 310, maxWidth: 360, maxHeight: .infinity)
                        .background(HolyGhosttyTheme.bgElevated)

                    detailPane
                        .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
                        .layoutPriority(1)
                }
            }
        }
        .frame(minWidth: 880, minHeight: 580)
        .onAppear {
            localSourceText = store.localTmuxSourceOverride ?? ""
            syncInitialSelection()
            reloadEditor()
        }
        .onChange(of: selectedConnection) { _ in
            reloadEditor()
        }
        .onChange(of: hosts.remoteHosts.map(\.id)) { _ in
            ensureSelectionAfterHostMutation()
            reloadEditor()
        }
        .sheet(item: $cleanupHost) { host in
            HolyHostLinkCleanupSheet(host: host, dependencies: dependencies)
        }
        .confirmationDialog(
            deleteConfirmationHost.map { "Delete SSH host “\($0.displayTitle)”?" } ?? "",
            isPresented: Binding(
                get: { deleteConfirmationHost != nil },
                set: { if !$0 { deleteConfirmationHost = nil } }
            ),
            titleVisibility: .visible,
            presenting: deleteConfirmationHost
        ) { host in
            Button("Delete Host", role: .destructive) {
                store.deleteRemoteHost(host)
                deleteConfirmationHost = nil
            }
            Button("Cancel", role: .cancel) { deleteConfirmationHost = nil }
        } message: { host in
            Text("Removes \(host.displayTitle) from Holy Ghostty’s saved hosts. Running tmux sessions on the server are not stopped.")
        }

    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Manage Hosts")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(HolyGhosttyTheme.halo)

                Text(hostCountText)
                    .font(.system(size: 11))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)

                Spacer()

                Button("New SSH Host") { addRemoteHost() }
                    .buttonStyle(HolyGhosttyActionButtonStyle())

                Button("Import from SSH Config") { store.importRemoteHostsFromSSHConfig() }
                    .buttonStyle(HolyGhosttyActionButtonStyle())

                Button("Import Tailscale Macs") { store.importRemoteHostsFromTailscale() }
                    .buttonStyle(HolyGhosttyActionButtonStyle())

                Button("Done") { store.manageHostsPresented = false }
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

    // MARK: - Host list

    private var hostList: some View {
        ScrollView {
            // Eager on purpose: LazyVStack has livelocked the main thread under hard scrolling.
            VStack(alignment: .leading, spacing: 8) {
                groupLabel("This Mac")

                HolyConnectionRow(
                    title: store.localMachineDisplayName,
                    subtitle: "Local tmux on this Mac",
                    symbolName: "laptopcomputer",
                    isSelected: selectedConnection == .local,
                    isBusy: hosts.activity(for: .local).isBusy,
                    sessionCount: hosts.rows(for: .local).count,
                    statusText: hosts.activity(for: .local).error == nil ? "Default tmux + holy" : "Refresh failed",
                    statusColor: hosts.activity(for: .local).error == nil ? HolyGhosttyTheme.textTertiary : HolyGhosttyTheme.danger,
                    onSelect: { selectedConnection = .local }
                )

                groupLabel("Remote")
                    .padding(.top, 6)

                if hosts.remoteHosts.isEmpty {
                    Text("No SSH hosts saved yet. Add one above or import from SSH config or Tailscale.")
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
                            statusText: hosts.activity(for: .remote(host.id)).error == nil ? host.tmuxSummary : "Refresh failed",
                            statusColor: hosts.activity(for: .remote(host.id)).error == nil ? HolyGhosttyTheme.textTertiary : HolyGhosttyTheme.danger,
                            onSelect: {
                                store.selectedRemoteHostID = host.id
                                selectedConnection = .remote(host.id)
                            }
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

    // MARK: - Detail pane

    @ViewBuilder
    private var detailPane: some View {
        if let host = selectedRemoteHost {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    editorSection

                    HStack(spacing: 8) {
                        Button("Save", action: saveEditor)
                            .buttonStyle(HolyGhosttyProminentButtonStyle())
                            .disabled(!editorSourceIsValid)

                        Spacer()

                        Button("Delete Host…") {
                            deleteConfirmationHost = host
                        }
                        .buttonStyle(HolyGhosttyActionButtonStyle())
                        .tint(HolyGhosttyTheme.danger)
                    }

                    HolyCLIReadinessSection(store: store, host: host)
                    cleanupBlocksSection(for: host)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(HolyGhosttyTheme.bg)
        } else {
            localMachineDetail
                .background(HolyGhosttyTheme.bg)
        }
    }

    private var localMachineDetail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    sectionLabel("Local Host")

                    Text(store.localMachineDisplayName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(HolyGhosttyTheme.textPrimary)

                    Text("Holy discovers available user tmux sockets in standard locations, including the holy socket and previously known sources. No SSH configuration is required for this Mac.")
                        .font(.system(size: 11))
                        .foregroundStyle(HolyGhosttyTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    DisclosureGroup("Advanced") {
                        VStack(alignment: .leading, spacing: 8) {
                            labeledField("Tmux Source Override", text: $localSourceText, placeholder: "Automatic")
                            Text("Use a socket name or an absolute socket path. Leave blank for automatic discovery.")
                                .font(.system(size: 11))
                                .foregroundStyle(HolyGhosttyTheme.textTertiary)
                            Button("Save Source") {
                                if store.setLocalTmuxSourceOverride(localSourceText) { store.refreshLocalTmuxSessions() }
                            }
                            .disabled(hosts.activity(for: .local).isBusy || (!localSourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                && !HolyTmuxSource.isValid(localSourceText.trimmingCharacters(in: .whitespacesAndNewlines))))
                        }
                    }

                    if let error = hosts.activity(for: .local).error {
                        Text(error)
                            .font(.system(size: 11))
                            .foregroundStyle(HolyGhosttyTheme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 8) {
                        Button("Attach…") {
                            store.manageHostsPresented = false
                            store.presentRemoteHosts()
                        }
                        .buttonStyle(HolyGhosttyActionButtonStyle())
                    }
                    .padding(.top, 4)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(HolyGhosttyTheme.bgElevated)
                )
                HolyCLIReadinessSection(store: store, host: nil)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var editorSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionLabel("Remote SSH")

            labeledField("Name", text: editorBinding(\.label), placeholder: "Workstation")
            labeledField("SSH Destination", text: editorBinding(\.sshDestination), placeholder: "workstation")

            DisclosureGroup("Advanced") {
                VStack(alignment: .leading, spacing: 8) {
                    labeledField("Tmux Source Override", text: editorOptionalBinding(\.tmuxSocketName), placeholder: "Automatic")

                    Text("Leave blank to discover available user sockets. Enter a socket name or an absolute socket path to inspect only that source.")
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

    private func cleanupBlocksSection(for host: HolyRemoteHostRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                sectionLabel("Cleanup Blocks")
                Spacer()
                Button("Cleanup Blocks…") {
                    cleanupHost = host
                }
                .buttonStyle(HolyGhosttyActionButtonStyle())
                .accessibilityIdentifier("hosts-cleanup-blocks")
            }

            Text("Inspect Host Link cleanup evidence on this host and explicitly unlock an affected socket with an audited operator reason.")
                .font(.system(size: 11))
                .foregroundStyle(HolyGhosttyTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(HolyGhosttyTheme.bgElevated)
        )
    }

    // MARK: - Actions

    private func syncInitialSelection() {
        if let id = store.selectedRemoteHostID,
           hosts.remoteHosts.contains(where: { $0.id == id }) {
            selectedConnection = .remote(id)
        } else if let first = sortedRemoteHosts.first {
            store.selectedRemoteHostID = first.id
            selectedConnection = .remote(first.id)
        } else {
            selectedConnection = .local
        }
    }

    private func ensureSelectionAfterHostMutation() {
        if let id = store.selectedRemoteHostID,
           hosts.remoteHosts.contains(where: { $0.id == id }) {
            selectedConnection = .remote(id)
            return
        }
        if case let .remote(id) = selectedConnection,
           !hosts.remoteHosts.contains(where: { $0.id == id }) {
            if let first = sortedRemoteHosts.first {
                store.selectedRemoteHostID = first.id
                selectedConnection = .remote(first.id)
            } else {
                selectedConnection = .local
            }
        }
    }

    private func reloadEditor() {
        editorHost = selectedRemoteHost
    }

    func addRemoteHost() {
        store.createRemoteHost()
        if let id = store.selectedRemoteHostID {
            selectedConnection = .remote(id)
        }
        reloadEditor()
    }

    func saveEditor() {
        guard let editorHost, editorSourceIsValid else { return }
        store.upsertRemoteHost(editorHost)
        selectedConnection = .remote(editorHost.id)
        reloadEditor()
    }

    // MARK: - Derived

    private var editorSourceIsValid: Bool {
        guard let source = editorHost?.normalized().tmuxSocketName else { return true }
        return HolyTmuxSource.isValid(source)
    }

    private var selectedRemoteHost: HolyRemoteHostRecord? {
        guard case let .remote(id) = selectedConnection else { return nil }
        return hosts.remoteHosts.first(where: { $0.id == id })
    }

    private var sortedRemoteHosts: [HolyRemoteHostRecord] {
        hosts.remoteHosts.sorted {
            $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending
        }
    }

    private var hostCountText: String {
        let count = hosts.remoteHosts.count + 1
        return count == 1 ? "1 host" : "\(count) hosts"
    }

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
                editorHost[keyPath: keyPath] = value.holyManageHostsNilIfBlank
                self.editorHost = editorHost
            }
        )
    }

    private func groupLabel(_ text: String) -> some View {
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
struct HolyHostLinkCleanupSheet: View {
    let host: HolyRemoteHostRecord
    let dependencies: HolyManageHostsDependencies
    @Environment(\.dismiss) private var dismiss
    @State private var blocks: [HolyHostLinkCleanupBlock] = []
    @State private var selected: HolyHostLinkCleanupBlock?
    @State private var reason = ""
    @State private var message: String?
    @State private var busy = false

    init(
        host: HolyRemoteHostRecord,
        dependencies: HolyManageHostsDependencies = .production
    ) {
        self.host = host
        self.dependencies = dependencies
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cleanup Blocks: \(host.displayTitle)").font(.headline)
            Text("A helper whose cleanup could not be confirmed can block writes to its socket. Unlock allows writes without stopping that helper.")
                .fixedSize(horizontal: false, vertical: true)
            if let message { Text(message).textSelection(.enabled) }
            ScrollView {
                // Eager on purpose: LazyVStack has livelocked the main thread under hard scrolling.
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
        let load = dependencies.loadCleanupBlocks
        Task {
            do {
                let loaded = try await load(host)
                await MainActor.run {
                    blocks = loaded
                    message = loaded.isEmpty ? "No unresolved cleanup blocks on this host." : nil
                    busy = false
                }
            } catch {
                await MainActor.run {
                    message = error.localizedDescription
                    busy = false
                }
            }
        }
    }

    private func unlock(_ block: HolyHostLinkCleanupBlock) {
        busy = true
        let unlockBlock = dependencies.unlockCleanupBlock
        let load = dependencies.loadCleanupBlocks
        let submittedReason = reason
        Task {
            do {
                try await unlockBlock(block, host, submittedReason)
                let reloaded = try await load(host)
                await MainActor.run {
                    selected = nil
                    blocks = reloaded
                    message = "Unlocked \(block.scopeDescription). The host recorded the evidence, account, and reason."
                    busy = false
                }
            } catch {
                await MainActor.run {
                    message = error.localizedDescription
                    busy = false
                }
            }
        }
    }
}

private extension String {
    var holyManageHostsNilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
