import SwiftUI

/// Session ▸ Sweep Done Workers… Ready rows are preselected for
/// one-click confirmation while Return cancels: closing requires clicking
/// Close Selected, after which every selected row is re-read before its
/// tmux session is killed through the roster's own verified kill.
struct HolyWorkerSweepSheet: View {
    @ObservedObject var store: HolyWorkspaceStore
    @StateObject private var model: HolyWorkerSweepModel
    @State private var heldExpanded = false

    init(store: HolyWorkspaceStore) {
        self.store = store
        _model = StateObject(wrappedValue: HolyWorkerSweepModel(store: store, fetch: store.workerSweepFetch))
    }

    var body: some View {
        ZStack {
            HolyGhosttyBackdrop()
            VStack(spacing: 0) {
                header
                divider
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) { content }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                divider
                footer
            }
        }
        .frame(minWidth: 620, idealWidth: 760, minHeight: 420, idealHeight: 560)
        .task { await model.load() }
        .accessibilityIdentifier("holy-worker-sweep-sheet")
    }

    private var divider: some View {
        Rectangle().fill(HolyGhosttyTheme.border).frame(height: 0.5)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Text("Sweep Done Workers")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(HolyGhosttyTheme.halo)
            if model.phase == .ready || model.phase == .closing {
                Text("\(model.evaluation.ready.count) ready · \(model.evaluation.held.count) held")
                    .font(.system(size: 11))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
            }
            if model.phase == .loading || model.phase == .verifying {
                ProgressView().controlSize(.small)
                Text(model.phase == .loading ? "Reading roster, Manna, Git and Coord…" : "Re-checking before closing…")
                    .font(.system(size: 11))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
            }
            Spacer()
            HolyGhosttyCloseButton(action: dismiss, label: "Close", isCancelAction: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(HolyGhosttyTheme.bgElevated)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            note("Holy reads each host's tmux sessions, Manna boards, Git worktrees and Coord drops. Nothing closes until you choose.")
        case let .failed(message):
            VStack(alignment: .leading, spacing: 8) {
                Text("Holy Ghostty could not read worker evidence, so nothing was closed.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(HolyGhosttyTheme.danger)
                Text(message).font(.system(size: 11)).foregroundStyle(HolyGhosttyTheme.textSecondary).textSelection(.enabled)
                Button("Try Again") { Task { await model.load() } }.buttonStyle(HolyGhosttyActionButtonStyle())
            }
        case .closing:
            closingList
        case .ready, .verifying:
            readyList
            hostIssues
            heldList
            if model.evaluation.unlinkedCount > 0 {
                note("\(model.evaluation.unlinkedCount) left-menu session\(model.evaluation.unlinkedCount == 1 ? "" : "s") with no Manna item \(model.evaluation.unlinkedCount == 1 ? "is" : "are") not listed.")
            }
        }
    }

    @ViewBuilder
    private var readyList: some View {
        sectionTitle("Ready to close", count: model.evaluation.ready.count)
        if model.evaluation.ready.isEmpty {
            note("No worker session is safe to close right now.")
        } else {
            VStack(spacing: 4) {
                ForEach(model.evaluation.ready) { row in
                    Button { model.toggle(row.id) } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: model.selection.contains(row.id) ? "checkmark.square.fill" : "square")
                                .font(.system(size: 13))
                                .foregroundStyle(model.selection.contains(row.id) ? HolyGhosttyTheme.halo : HolyGhosttyTheme.textSecondary)
                            rowSummary(row, showReasons: false)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.phase != .ready)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(HolyGhosttyTheme.bgSurface.opacity(0.6)))
                    .accessibilityAddTraits(model.selection.contains(row.id) ? .isSelected : [])
                }
            }
        }
    }

    @ViewBuilder
    private var hostIssues: some View {
        ForEach(model.evaluation.hostIssues, id: \.self) { issue in
            Text("\(issue.hostLabel) (\(issue.socket)): evidence unavailable for \(issue.sessionCount) session\(issue.sessionCount == 1 ? "" : "s"), so none of them is listed. \(issue.detail)")
                .font(.system(size: 11))
                .foregroundStyle(HolyGhosttyTheme.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var heldList: some View {
        if !model.evaluation.held.isEmpty {
            DisclosureGroup(isExpanded: $heldExpanded) {
                VStack(spacing: 4) {
                    ForEach(model.evaluation.held) { row in
                        rowSummary(row, showReasons: true)
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 6).fill(HolyGhosttyTheme.bgSurface.opacity(0.35)))
                    }
                }
                .padding(.top, 6)
            } label: {
                sectionTitle("Held, staying open", count: model.evaluation.held.count)
            }
        }
    }

    @ViewBuilder
    private var closingList: some View {
        sectionTitle("Closing", count: model.closing.count)
        ForEach(model.closing) { row in
            HStack(alignment: .top, spacing: 10) {
                rowSummary(row, showReasons: false)
                Spacer(minLength: 8)
                Text(status(of: row.id))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(store.rosterKillErrors[row.id] == nil ? HolyGhosttyTheme.textSecondary : HolyGhosttyTheme.danger)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 260, alignment: .trailing)
            }
            .padding(8)
        }
        if !model.spared.isEmpty {
            sectionTitle("Not closed after re-check", count: model.spared.count)
            ForEach(model.spared) { row in
                rowSummary(row, showReasons: true).padding(8)
            }
        }
    }

    private func status(of id: UUID) -> String {
        if let error = store.rosterKillErrors[id] { return error }
        if store.pendingRosterKills.contains(id) { return "Closing…" }
        return store.sessions.contains(where: { $0.id == id }) ? "Left open" : "Closed"
    }

    private func rowSummary(_ row: HolyWorkerSweep.Row, showReasons: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(row.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(HolyGhosttyTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(row.runtime)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(HolyGhosttyTheme.textSecondary)
                Text(row.hostLabel)
                    .font(.system(size: 10))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
                if showReasons {
                    Text(HolyWorkerSweep.verdictLabel(row.verdict))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(HolyGhosttyTheme.warning)
                }
            }
            HStack(spacing: 8) {
                Text(row.items.map { "\($0.id) · \($0.boardName) · \($0.status)" }.joined(separator: ", "))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(HolyGhosttyTheme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("tmux \(row.tmuxSessionName)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if showReasons {
                ForEach(row.reasons, id: \.self) { reason in
                    Text(reason)
                        .font(.system(size: 10))
                        .foregroundStyle(HolyGhosttyTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionTitle(_ title: String, count: Int) -> some View {
        Text("\(title) (\(count))")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(HolyGhosttyTheme.textSecondary)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(HolyGhosttyTheme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            if model.phase == .closing {
                Spacer()
                Button("Done", action: dismiss)
                    .buttonStyle(HolyGhosttyProminentButtonStyle())
                    .keyboardShortcut(.defaultAction)
            } else {
                let allSelected = !model.evaluation.ready.isEmpty
                    && model.selection.count == model.evaluation.ready.count
                Button(allSelected ? "Deselect All" : "Select All Ready (\(model.evaluation.ready.count))") {
                    if allSelected { model.deselectAll() } else { model.selectAllReady() }
                }
                    .buttonStyle(HolyGhosttyActionButtonStyle())
                    .disabled(model.phase != .ready || model.evaluation.ready.isEmpty)
                Toggle("Auto-reap in background", isOn: $store.autoReapDoneWorkers)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .foregroundStyle(HolyGhosttyTheme.textSecondary)
                    .padding(.leading, 6)
                Spacer()
                Button("Cancel", action: dismiss)
                    .buttonStyle(HolyGhosttyActionButtonStyle())
                    .keyboardShortcut(.defaultAction)
                Button { Task { await model.closeSelected() } } label: {
                    // The label's own color wins over the style's: this is the one destructive control.
                    Text("Close Selected (\(model.selection.count))").foregroundStyle(HolyGhosttyTheme.danger)
                }
                    .buttonStyle(HolyGhosttyActionButtonStyle())
                    .disabled(model.phase != .ready || model.selection.isEmpty)
                    .opacity(model.phase != .ready || model.selection.isEmpty ? 0.45 : 1)
                    .accessibilityIdentifier("holy-worker-sweep-close-selected")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(HolyGhosttyTheme.bgElevated)
    }

    private func dismiss() { store.workerSweepPresented = false }
}
