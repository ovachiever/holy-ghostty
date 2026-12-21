import SwiftUI
import GhosttyKit
#if os(macOS)
import AppKit
#endif

enum HolyWorkspaceLayout {
    static let rosterMinWidth: CGFloat = 180
    static let rosterInteractiveMinWidth: CGFloat = 248
    static let rosterDefaultWidth: CGFloat = 272
    static let rosterAutoFitMinWidth: CGFloat = 284
    static let rosterAutoFitMaxWidth: CGFloat = 460
    static let rosterMaxWidth: CGFloat = 560
    static let rosterCollapsedWidth: CGFloat = 34
    static let detailMinimumVisibleWidth: CGFloat = 420
    static let splitHandleWidth: CGFloat = 8
    static let titlebarControlInset: CGFloat = 42
    static let rosterCustomWidthDefaultsKey = "holy.workspace.rosterCustomWidth.v1"
}

/// Dismissal is scoped to the session and the exact issue, so another session
/// or a changed failure can never inherit a hidden warning.
struct HolySessionIssueDismissals {
    private var dismissed: [UUID: Set<String>] = [:]

    func visibleIssue(sessionID: UUID, issues: [String?]) -> String? {
        issues.compactMap { $0 }.first {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !(dismissed[sessionID]?.contains($0) ?? false)
        }
    }

    mutating func dismiss(_ issue: String, sessionID: UUID) {
        dismissed[sessionID, default: []].insert(issue)
    }
}

struct HolySessionIssueStrip: View {
    let issue: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
            Text(issue.components(separatedBy: .newlines).joined(separator: " "))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss session issue")
        }
        .font(.system(size: 10))
        .foregroundStyle(HolyGhosttyTheme.textSecondary)
        .padding(.horizontal, 10)
        .frame(height: 22)
        .background(HolyGhosttyTheme.bgElevated)
        .help(issue)
    }
}

#if os(macOS)
private struct HolyWindowDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        HolyWindowDragRegionView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class HolyWindowDragRegionView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

private struct HolyPaneFocusBridge: NSViewRepresentable {
    let onFocus: (NSEvent.EventType) -> Void

    func makeNSView(context: Context) -> HolyPaneFocusBridgeView {
        HolyPaneFocusBridgeView(onFocus: onFocus)
    }

    func updateNSView(_ nsView: HolyPaneFocusBridgeView, context: Context) {
        nsView.onFocus = onFocus
    }
}

private final class HolyPaneFocusBridgeView: NSView {
    var onFocus: (NSEvent.EventType) -> Void
    private var monitor: Any?

    init(onFocus: @escaping (NSEvent.EventType) -> Void) {
        self.onFocus = onFocus
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        removeMonitor()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            removeMonitor()
        } else {
            installMonitorIfNeeded()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    private func installMonitorIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            self?.handle(event) ?? event
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent {
        guard let window,
              event.window == window else {
            return event
        }

        let location = convert(event.locationInWindow, from: nil)
        guard bounds.contains(location) else { return event }

        onFocus(event.type)
        return event
    }
}
#endif

struct HolyWorkspaceRootView: View {
    @EnvironmentObject private var ghostty: Ghostty.App
    @ObservedObject var store: HolyWorkspaceStore
    @ObservedObject var boardModeStore: HolyMannaBoardModeStore
    @ObservedObject var archiveModeStore: HolyArchiveModeStore
    @ObservedObject private var welcomeSetup = HolyWelcomeSetupPresenter.shared
    @ObservedObject private var terminalIntro = HolyTerminalIntroPresenter.shared
    @State private var diffCompareSessionIDRaw: String?
    @State private var lastFocusedSurface: Weak<Ghostty.SurfaceView>?
    @FocusState private var workspaceFocused: Bool
    @FocusedValue(\.ghosttySurfaceView) private var focusedSurface
    @AppStorage(HolyWorkspaceLayout.rosterCustomWidthDefaultsKey) private var rosterCustomWidthRaw: Double = 0
    @AppStorage(HolyRosterLayout.defaultsKey) private var rosterLayoutRaw = HolyRosterLayout.classic.rawValue
    @AppStorage("holy.workspace.rosterCollapsed.v1") private var rosterCollapsed = false
    @AppStorage("holy.workspace.inboxWidth.v1") private var inboxWidthRaw = Double(HolyInboxPanelLayout.defaultWidth)
    @State private var rosterDragStartWidth: CGFloat?
    @State private var inboxDragStartWidth: CGFloat?

    var body: some View {
        ZStack {
            HolyGhosttyBackdrop()
            VStack(spacing: 0) {
                if welcomeSetup.isSuspended(for: store) {
                    HolyWelcomeSetupResumeBar(presenter: welcomeSetup)
                }
                workspaceContent
            }
            if !boardModeStore.isPresented,
               !boardModeStore.isWarPlanPresented,
               !archiveModeStore.isPresented,
               let selectedSession = store.selectedSession {
                TerminalCommandPaletteView(
                    surfaceView: selectedSession.surfaceView,
                    isPresented: $store.commandPaletteIsShowing,
                    ghosttyConfig: ghostty.config,
                    updateViewModel: (NSApp.delegate as? AppDelegate)?.updateViewModel
                ) { action in
                    performCommandPaletteAction(action, on: selectedSession.surfaceView)
                }
            }
            // War Plan floats over everything the workspace shows: the
            // roster, the panes, the Board, the Library and the right
            // panel. None of them changes while it is up.
            if boardModeStore.isWarPlanPresented {
                HolyWarPlanOverlay(
                    store: boardModeStore,
                    onDismiss: { boardModeStore.dismissWarPlan() },
                    onFocusPeer: { identity in
                        guard focusMannaPeer(identity) else { return false }
                        revealTerminal()
                        return true
                    },
                    onFocusWorker: { id in
                        guard let session = store.sessions.first(where: { $0.id == id }) else { return false }
                        revealTerminal()
                        focus(session)
                        return true
                    }
                )
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
        .clipped()
        .focused($workspaceFocused)
        .ghosttyLastFocusedSurface(lastFocusedSurface)
        .sheet(isPresented: $store.claudeUsagePresented) {
            HolyClaudeUsageDetailView(store: store, showsClose: true)
        }
        .sheet(isPresented: $store.workerSweepPresented) {
            HolyWorkerSweepSheet(store: store)
        }
        .sheet(isPresented: $store.launchSheetPresented) {
            HolyHarnessLaunchSheet(store: store)
        }
        .sheet(isPresented: $store.restorePresented) {
            HolyRestoreSheet(store: store)
        }
        .sheet(isPresented: $store.tasksPresented) {
            HolyTaskInboxSheet(store: store)
        }
        .sheet(isPresented: $store.remoteHostsPresented) {
            HolyRemoteHostsSheet(store: store)
        }
        .sheet(isPresented: $store.manageHostsPresented) {
            HolyManageHostsSheet(store: store)
        }
        .sheet(isPresented: welcomeSetup.isPresented(for: store)) {
            HolyWelcomeSetupView(store: store, presenter: welcomeSetup, board: boardModeStore, archive: archiveModeStore)
        }
        // War Plan's Claim & build sheet when the popup is not up to carry
        // it: a terminal Command-click on an item id opens it over the panes. While the popup is up, the popup's own sheet shows it.
        .sheet(item: Binding(
            get: { boardModeStore.isWarPlanPresented ? nil : boardModeStore.warPlanPreflight },
            set: { next in
                if next == nil, !boardModeStore.isWarPlanPresented { boardModeStore.cancelWaveLaunch() }
            }
        )) { preflight in
            HolyWarPlanPreflightSheet(store: boardModeStore, opened: preflight)
        }
        .alert(
            "Couldn’t Kill tmux Session",
            isPresented: Binding(
                get: { store.tmuxSessionTerminationError != nil },
                set: { if !$0 { store.tmuxSessionTerminationError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                store.tmuxSessionTerminationError = nil
            }
        } message: {
            Text(store.tmuxSessionTerminationError ?? "tmux did not confirm the session was killed.")
        }
        .alert(
            "Couldn’t Start New Lead",
            isPresented: Binding(
                get: { store.freshLead.standaloneLaunchError != nil },
                set: { if !$0 { store.freshLead.standaloneLaunchError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                store.freshLead.standaloneLaunchError = nil
            }
        } message: {
            Text(store.freshLead.standaloneLaunchError ?? "Holy could not open the new Lead session.")
        }
        .onAppear {
            workspaceFocused = true
            if boardModeStore.isPresented {
                boardModeStore.prepare(context: focusedBoardContext)
            } else if !archiveModeStore.isPresented {
                focusSelectedSession()
            }
        }
        .onChange(of: store.selectedSessionID) { _ in
            guard !archiveModeStore.isPresented else { return }
            // Only refresh Board over SSH/CLI while Board is actually presented;
            // opening Board passes focusedBoardContext into present(context:).
            guard !boardModeStore.isPresented else {
                boardModeStore.prepare(context: focusedBoardContext)
                return
            }
            // The popup keeps the board it opened on: a worker it launched
            // becoming the selected session is not a request for another.
            focusSelectedSession()
        }
        .onChange(of: selectedSessionObjectIdentifier) { _ in
            guard !boardModeStore.isPresented else { return }
            focusSelectedSession()
        }
        .onChange(of: boardModeStore.isPresented) { isPresented in
            if !isPresented, !archiveModeStore.isPresented {
                focusSelectedSession()
            }
        }
        .onChange(of: boardModeStore.isWarPlanPresented) { isPresented in
            if !isPresented, !boardModeStore.isPresented, !archiveModeStore.isPresented {
                focusSelectedSession()
            }
        }
        .onChange(of: archiveModeStore.isPresented) { isPresented in
            if !isPresented, !boardModeStore.isPresented {
                focusSelectedSession()
            }
        }
        .onChange(of: focusedSurface) { handleFocusedSurfaceChange($0) }
    }

    // MARK: - Helpers

    /// Keep the roster and right panel mounted when switching the central pane between
    /// terminals, Board, and Archive.
    private var workspaceContent: some View {
        standardContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
    }

    private var standardContent: some View {
        GeometryReader { geometry in
            let expandedRosterWidth = clampedRosterWidth(for: geometry.size.width)
            let rosterWidth = rosterCollapsed ? HolyWorkspaceLayout.rosterCollapsedWidth : expandedRosterWidth

            HStack(spacing: 0) {
                Group {
                    if rosterCollapsed {
                        collapsedRosterRail
                    } else {
                        VStack(spacing: 0) {
                            HolySessionRosterView(
                                store: store,
                                titlebarInset: HolyWorkspaceLayout.titlebarControlInset,
                                paneLabelsBySessionID: store.paneLabelsBySessionID,
                                paneSlotsBySessionID: store.paneSlotsBySessionID,
                                onPresentRemoteHosts: { store.presentRemoteHosts() },
                                onPresentRestore: { store.presentRestore() },
                                onPresentHistory: { store.presentHistory() },
                                onPresentArchive: { showArchive() },
                                onPresentBoard: { showBoard() },
                                inboxEngine: store.inboxEngine,
                                onToggleCollapse: { toggleRosterCollapsed() }
                            )
                            .frame(maxHeight: .infinity)

                            leftRailViewControls
                        }
                    }
                }
                .frame(width: rosterWidth)
                .frame(maxHeight: .infinity)
                .background(HolyGhosttyTheme.bgElevated)

                if !rosterCollapsed {
                    HolyWorkspaceSplitHandle(
                        help: "Drag to resize session sidebar (double-click to auto-fit longest session)",
                        onDrag: { translation in
                            let startWidth = rosterDragStartWidth ?? expandedRosterWidth
                            rosterDragStartWidth = startWidth
                            // Ignore 0-point clicks and uninitialized window frames so a click or
                            // layout transition never overwrites auto-fit or clobbers saved width.
                            guard abs(translation) >= 2.0,
                                  geometry.size.width >= HolyWorkspaceLayout.rosterInteractiveMinWidth
                                      + HolyWorkspaceLayout.detailMinimumVisibleWidth
                            else { return }
                            setRosterWidth(startWidth + translation, availableWidth: geometry.size.width)
                        },
                        onEnd: { rosterDragStartWidth = nil },
                        onDoubleClick: { resetRosterWidthToAutoFit() }
                    )
                    .frame(width: HolyWorkspaceLayout.splitHandleWidth)
                    .frame(maxHeight: .infinity)
                }

                mainWorkspaceContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if store.rightPanelSelection != nil {
                    HolyWorkspaceSplitHandle(
                        help: "Drag to resize the right panel",
                        onDrag: { translation in
                            let startWidth = inboxDragStartWidth
                                ?? clampedInboxWidth(for: geometry.size.width, rosterWidth: rosterWidth)
                            inboxDragStartWidth = startWidth
                            setInboxWidth(
                                startWidth - translation,
                                availableWidth: geometry.size.width,
                                rosterWidth: rosterWidth
                            )
                        },
                        onEnd: { inboxDragStartWidth = nil }
                    )
                    .frame(width: HolyWorkspaceLayout.splitHandleWidth)
                    .frame(maxHeight: .infinity)

                    HolyWorkspaceRightPanelHost(store: store)
                        .frame(width: clampedInboxWidth(for: geometry.size.width, rosterWidth: rosterWidth))
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(width: max(0, geometry.size.width), height: max(0, geometry.size.height))
            .clipped()
            .animation(.easeInOut(duration: 0.18), value: rosterCollapsed)
        }
    }

    @ViewBuilder
    private var mainWorkspaceContent: some View {
        if archiveModeStore.isPresented {
            HolyArchiveModeView(
                store: archiveModeStore,
                onDismiss: { archiveModeStore.dismiss() }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if boardModeStore.isPresented {
            HolyMannaBoardView(
                store: boardModeStore,
                onDismiss: { boardModeStore.dismiss() },
                onFocusPeer: focusMannaPeer,
                onFocusWorker: { id in
                    guard let session = store.sessions.first(where: { $0.id == id }) else { return false }
                    focus(session)
                    return true
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if terminalIntro.isPresented(for: store) {
            HolyWorkspaceIntroHost(
                owner: store,
                archiveStore: archiveModeStore
            )
            .equatable()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        } else {
            terminalPaneContent
        }
    }

    private var terminalPaneContent: some View {
        VStack(spacing: 0) {
            if store.shouldOfferCrashRestore {
                // Parents only in the headline count; helper shells are
                // itemized inside the sheet, never counted at the alarm.
                let batch = store.crashRestoreBatch
                HolyRestoreBanner(
                    interruptedCount: batch.freshParentCount,
                    interruptedAt: batch.fresh.first?.archivedAt,
                    onRestore: { store.presentRestore() },
                    onDismiss: { store.dismissRestoreBanner() }
                )
                // Position the restore banner below the transparent titlebar and native tabs
                // so its full message and controls remain visible.
                .padding(.top, HolyWorkspaceLayout.titlebarControlInset)
            }

            primaryWorkspaceContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)

            if let session = store.selectedSession {
                HolyObservedSessionContent(session: session) { observed in
                    if let issue = store.sessionIssueDismissals.visibleIssue(sessionID: observed.id, issues: [
                        store.rosterKillErrors[observed.id], observed.remoteAttachmentIssue, observed.metadataSyncIssue,
                    ]) {
                        HolySessionIssueStrip(issue: issue) {
                            store.sessionIssueDismissals.dismiss(issue, sessionID: observed.id)
                        }
                    }
                }
            }

            bottomSessionStatusRail
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HolyGhosttyTheme.bg)
    }

    @ViewBuilder
    private var primaryWorkspaceContent: some View {
        switch store.visiblePaneLayoutKind {
        case .single:
            singlePaneContent
        case .splitRight:
            HSplitView {
                paneView(atSlot: 1)
                paneView(atSlot: 2)
            }
        case .splitDown:
            VSplitView {
                paneView(atSlot: 1)
                paneView(atSlot: 2)
            }
        case .triple:
            HSplitView {
                paneView(atSlot: 1)

                VSplitView {
                    paneView(atSlot: 2)
                    paneView(atSlot: 3)
                }
            }
        case .quad:
            VSplitView {
                HSplitView {
                    paneView(atSlot: 1)
                    paneView(atSlot: 2)
                }

                HSplitView {
                    paneView(atSlot: 3)
                    paneView(atSlot: 4)
                }
            }
        }
    }

    private var bottomSessionStatusRail: some View {
        let activeSession = store.selectedSession
            ?? (store.visiblePaneLayoutKind == .single ? store.visiblePaneSlots.compactMap(\.self).first : nil)
        return HStack(spacing: 8) {
            if let activeSession {
                HolyObservedSessionContent(session: activeSession) { session in
                    HolySessionFreshLeadAccessory(
                        session: session,
                        coordinator: store.freshLead,
                        canOffer: store.canOfferFreshLead(session),
                        onFreshLead: { store.startFreshLead(replacing: session) }
                    )
                    .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 12)

                    HStack(spacing: 7) {
                        ForEach(Array(sessionRiskStatusItems(for: session).enumerated()), id: \.offset) { entry in
                            statusRailPill(
                                symbol: entry.element.symbol,
                                text: entry.element.text,
                                color: entry.element.color
                            )
                        }
                    }
                    .lineLimit(1)
                }
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(height: 22)
        .padding(.horizontal, 10)
        .background(HolyGhosttyTheme.bgElevated.opacity(0.96))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(HolyGhosttyTheme.border)
                .frame(height: 0.5)
        }
    }

    @ViewBuilder
    private var singlePaneContent: some View {
        if let session = store.visiblePaneSlots.compactMap(\.self).first ?? store.selectedSession {
            let zoomedSlot = store.soloSessionID == session.id ? store.normalizedPaneLayout.slot(for: session.id) : nil
            paneSurface(for: session, slot: zoomedSlot)
        } else {
            switch HolyWorkspaceEmptyState.terminal(sessionCount: store.sessions.count) {
            case .firstWorkspace:
                HolyFirstWorkspaceCard(store: store)
            case .noSelection:
                HolyGhosttyEmptyStateView(
                    title: "No session selected",
                    subtitle: "Start or attach a tmux session from the left rail.",
                    symbol: "terminal"
                )
            }
        }
    }

    /// The footer must survive any roster width down to `rosterMinWidth`:
    /// keep Panes and Sort together and centered, stacking at narrow widths.
    /// Selected-session status belongs in the rail beneath the terminal.
    private var leftRailViewControls: some View {
        HolyRosterFooterControls(store: store)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, HolyRosterFooterControls.horizontalInset)
            .padding(.vertical, 8)
            .background(HolyGhosttyTheme.bgElevated)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(HolyGhosttyTheme.border)
                    .frame(height: 0.5)
            }
    }

    private var collapsedRosterRail: some View {
        VStack(spacing: 10) {
            Button(action: toggleRosterCollapsed) {
                Image(systemName: "sidebar.leading")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(HolyGhosttyTheme.halo)
            .help("Expand session sidebar")

            sessionCountCapsule

            Spacer(minLength: 0)

            collapsedRailButton(
                title: "New Session",
                systemName: "rectangle.stack.badge.plus"
            ) {
                _ = store.createSessionFromDefaultLaunchProfile()
            }

            collapsedRailButton(
                title: "Attach",
                systemName: "link"
            ) {
                store.presentRemoteHosts()
            }

            collapsedRailButton(
                title: "Restore",
                systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90"
            ) {
                store.presentRestore()
            }

            collapsedRailButton(title: "Board (Command-B)", systemName: "scroll") {
                showBoard()
            }
            collapsedRailButton(title: "Library (Command-L)", systemName: "archivebox") {
                showArchive()
            }
            HolyInboxToggleButton(store: store, engine: store.inboxEngine)
        }
        .padding(.top, HolyWorkspaceLayout.titlebarControlInset + 8)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(HolyGhosttyTheme.border)
                .frame(width: 0.5)
        }
    }

    private var sessionCountCapsule: some View {
        Text("\(store.sessions.count)")
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundStyle(HolyGhosttyTheme.textSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .frame(width: 24, height: 18)
            .background(
                Capsule(style: .continuous)
                    .fill(HolyGhosttyTheme.bg.opacity(0.84))
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(HolyGhosttyTheme.borderActive, lineWidth: 0.5)
            )
            .help("\(store.sessions.count) sessions")
    }

    private func collapsedRailButton(
        title: String,
        systemName: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(HolyGhosttyTheme.textSecondary)
        .accessibilityLabel(title)
        .help(title)
    }

    @ViewBuilder
    private func paneView(atSlot slot: Int) -> some View {
        let panes = store.visiblePaneSlots
        if slot - 1 < panes.count,
           let session = panes[slot - 1] {
            paneSurface(for: session, slot: slot)
        } else {
            HolyGhosttyEmptyStateView(
                title: "Empty pane",
                subtitle: "Use Command-\(slot) or a session menu to assign this pane.",
                symbol: "rectangle.dashed"
            )
            .frame(minWidth: 220, maxWidth: .infinity, maxHeight: .infinity)
            .background(HolyGhosttyTheme.bg)
            .overlay(alignment: .topTrailing) {
                paneSlotBadge(slot: slot, session: nil)
            }
        }
    }

    private func paneSurface(for session: HolySession, slot: Int?) -> some View {
        HolySessionDetailView(
            session: session,
            coordination: store.coordination(for: session),
            ghosttyApp: ghostty,
            showsSessionHeader: false,
            splitSurface: store.visiblePaneLayoutKind != .single
        )
        .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
        .background(HolyGhosttyTheme.bg)
        #if os(macOS)
        .background {
            HolyPaneFocusBridge { eventType in
                focus(session, eventType: eventType)
            }
        }
        #endif
        .overlay {
            if let slot,
               store.focusedPaneSlot == slot,
               store.isShowingLinkedSplit {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(HolyGhosttyTheme.halo.opacity(0.62), lineWidth: 1)
                    .padding(1)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let slot {
                paneSlotBadge(slot: slot, session: session)
            }
        }
        .layoutPriority(1)
    }

    private func paneSlotBadge(slot: Int, session: HolySession?) -> some View {
        let isZoomed = session.map { store.soloSessionID == $0.id } ?? false

        return HStack(spacing: 4) {
            Image(systemName: "link")
                .font(.system(size: 8, weight: .bold))

            Text("\(slot)")
                .font(.system(size: 9, weight: .bold, design: .rounded))

            if session != nil {
                Image(systemName: isZoomed ? "rectangle.split.2x1" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 8, weight: .bold))
            }
        }
        .foregroundStyle(HolyGhosttyTheme.halo)
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(
            Capsule(style: .continuous)
                .fill(HolyGhosttyTheme.bgElevated.opacity(0.92))
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(HolyGhosttyTheme.halo.opacity(0.38), lineWidth: 0.7)
        )
        .padding(7)
        .contentShape(Capsule(style: .continuous))
        .onTapGesture {
            if let session {
                if isZoomed {
                    store.enterSplit(focusedSlot: slot)
                    focus(session)
                } else {
                    focus(session)
                    store.enterSplit(focusedSlot: slot)
                }
            }
        }
        .onTapGesture(count: 2) {
            if let session {
                store.togglePaneZoom(session.id)
                focus(session)
            }
        }
        .help(session == nil ? "Pane \(slot)" : "Pane \(slot). Double-click to \(isZoomed ? "show split" : "zoom").")
    }

    private var standardSessionDetail: some View {
        HolySessionDetailView(
            session: store.selectedSession,
            coordination: store.selectedSession.map(store.coordination(for:)) ?? .empty,
            ghosttyApp: ghostty,
            showsSessionHeader: false
        )
        .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
        .background(HolyGhosttyTheme.bg)
        .layoutPriority(1)
    }

    private var standardContextPanel: some View {
        HolyContextPanelView(
            session: store.selectedSession,
            coordination: store.selectedSession.map(store.coordination(for:)) ?? .empty,
            store: store
        )
        .frame(minWidth: 220, idealWidth: 280, maxWidth: 360, maxHeight: .infinity)
        .background(HolyGhosttyTheme.bgElevated)
    }

    private var activeRosterLayout: HolyRosterLayout {
        HolyRosterLayout(rawValue: rosterLayoutRaw) ?? .classic
    }

    private func clampedRosterWidth(for availableWidth: CGFloat) -> CGFloat {
        let _ = store.rosterGroupingRevision
        let desiredWidth: CGFloat
        if rosterCustomWidthRaw > 0 {
            desiredWidth = max(HolyWorkspaceLayout.rosterInteractiveMinWidth, CGFloat(rosterCustomWidthRaw))
        } else {
            desiredWidth = HolyRosterWidthEstimator.idealWidth(store: store, layout: activeRosterLayout)
        }
        guard availableWidth > 0 else { return desiredWidth }
        return clampedRosterWidth(desiredWidth, availableWidth: availableWidth)
    }

    private func inboxReservedLeft(rosterWidth: CGFloat) -> CGFloat {
        rosterWidth
            + HolyWorkspaceLayout.splitHandleWidth * 2
            + HolyWorkspaceLayout.detailMinimumVisibleWidth
    }

    private func clampedInboxWidth(for availableWidth: CGFloat, rosterWidth: CGFloat) -> CGFloat {
        HolyInboxPanelLayout.clampedWidth(
            CGFloat(inboxWidthRaw),
            available: availableWidth,
            reservedLeft: inboxReservedLeft(rosterWidth: rosterWidth)
        )
    }

    private func setInboxWidth(_ proposedWidth: CGFloat, availableWidth: CGFloat, rosterWidth: CGFloat) {
        inboxWidthRaw = Double(HolyInboxPanelLayout.clampedWidth(
            proposedWidth,
            available: availableWidth,
            reservedLeft: inboxReservedLeft(rosterWidth: rosterWidth)
        ))
    }

    private func clampedRosterWidth(_ proposedWidth: CGFloat, availableWidth: CGFloat) -> CGFloat {
        let windowConstrainedMax = max(
            HolyWorkspaceLayout.rosterMinWidth,
            availableWidth - HolyWorkspaceLayout.detailMinimumVisibleWidth
        )
        let maxWidth = min(HolyWorkspaceLayout.rosterMaxWidth, windowConstrainedMax)
        return min(max(proposedWidth, HolyWorkspaceLayout.rosterMinWidth), maxWidth)
    }

    private func setRosterWidth(_ proposedWidth: CGFloat, availableWidth: CGFloat) {
        let interactiveFloor = HolyWorkspaceLayout.rosterInteractiveMinWidth
        let clamped = max(interactiveFloor, clampedRosterWidth(proposedWidth, availableWidth: availableWidth))
        rosterCustomWidthRaw = Double(clamped)
    }

    private func resetRosterWidthToAutoFit() {
        rosterDragStartWidth = nil
        rosterCustomWidthRaw = 0
    }

    private func toggleRosterCollapsed() {
        rosterCollapsed.toggle()
        rosterDragStartWidth = nil
    }

    private var gridContent: some View {
        // Dormant: preserved for a later explicit agent/worktree comparison pass.
        // Level 1 uses direct terminal pane layouts instead of these old view modes.
        GeometryReader { geometry in
            let sessions = visibleGridSessions
            let columns = gridColumns(for: geometry.size.width, sessionCount: sessions.count)
            let tileHeight = gridTileHeight(
                totalHeight: geometry.size.height,
                sessionCount: sessions.count,
                columnCount: columns.count
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Grid Mode")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(HolyGhosttyTheme.halo)
                                .textCase(.uppercase)
                                .tracking(0.6)

                            Text(gridSummaryText)
                                .font(.system(size: 11))
                                .foregroundStyle(HolyGhosttyTheme.textSecondary)
                        }

                        Spacer()

                        if store.sessions.count > sessions.count {
                            Text("Showing \(sessions.count) of \(store.sessions.count)")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(HolyGhosttyTheme.textTertiary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)

                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(sessions) { session in
                            HolySessionGridTile(
                                session: session,
                                coordination: store.coordination(for: session),
                                ghosttyApp: ghostty,
                                isSelected: store.selectedSessionID == session.id,
                                onSelect: { select(session) },
                                onPromote: { promote(session) }
                            )
                            .frame(height: tileHeight)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
            }
            .scrollIndicators(.hidden)
            .background(HolyGhosttyTheme.bg)
        }
    }

    @ViewBuilder
    private var diffContent: some View {
        if let primarySession = store.selectedSession,
           let compareSession = resolvedComparisonSession(for: primarySession) {
            VStack(spacing: 0) {
                diffHeader(primary: primarySession, compare: compareSession)

                Rectangle()
                    .fill(HolyGhosttyTheme.border)
                    .frame(height: 0.5)

                HSplitView {
                    HolySessionDiffPane(
                        label: "Primary",
                        session: primarySession,
                        coordination: store.coordination(for: primarySession),
                        ghosttyApp: ghostty,
                        isPrimary: true,
                        onPromote: {}
                    )
                    .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)

                    HolySessionDiffPane(
                        label: "Compare",
                        session: compareSession,
                        coordination: store.coordination(for: compareSession),
                        ghosttyApp: ghostty,
                        isPrimary: false,
                        onPromote: { select(compareSession) }
                    )
                    .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
                }

                diffComparisonStrip(primary: primarySession, compare: compareSession)
            }
            .background(HolyGhosttyTheme.bg)
        } else {
            HolyGhosttyEmptyStateView(
                title: "Diff mode needs two sessions",
                subtitle: "Create or relaunch another session to compare live work side by side.",
                symbol: "rectangle.split.2x1"
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var focusOverlay: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Focus Mode")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(HolyGhosttyTheme.halo)
                .textCase(.uppercase)
                .tracking(0.6)

            Text(focusSummaryText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HolyGhosttyTheme.textPrimary)

            if let runtimeSummary = store.selectedSession?.runtimeTelemetrySummaryText {
                Text(runtimeSummary)
                    .font(.system(size: 10))
                    .foregroundStyle(HolyGhosttyTheme.textSecondary)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(HolyGhosttyTheme.bgElevated.opacity(0.92))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(HolyGhosttyTheme.borderActive, lineWidth: 0.5)
        )
    }

    private func diffHeader(primary: HolySession, compare: HolySession) -> some View {
        let comparison = HolySessionDiffComparison(primary: primary, compare: compare)

        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Diff Mode")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HolyGhosttyTheme.halo)
                    .textCase(.uppercase)
                    .tracking(0.6)

                Text("\(primary.title) vs \(compare.title)")
                    .font(.system(size: 11))
                    .foregroundStyle(HolyGhosttyTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer()

            HolySessionDiffRiskBadge(risk: comparison.mergeRisk)

            Menu {
                ForEach(diffCandidates(for: primary)) { candidate in
                    Button(candidate.title) {
                        diffCompareSessionIDRaw = candidate.id.uuidString
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(compare.title)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
            }
            .buttonStyle(HolyGhosttyActionButtonStyle())

            Button("Swap") {
                diffCompareSessionIDRaw = primary.id.uuidString
                select(compare)
            }
            .buttonStyle(HolyGhosttyActionButtonStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(HolyGhosttyTheme.bgElevated)
    }

    private func diffComparisonStrip(primary: HolySession, compare: HolySession) -> some View {
        let comparison = HolySessionDiffComparison(primary: primary, compare: compare)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Comparison")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HolyGhosttyTheme.halo)
                    .textCase(.uppercase)
                    .tracking(0.6)

                Spacer()

                Text(comparison.overlapSummary)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(comparison.mergeRisk.color)
            }

            HStack(alignment: .top, spacing: 18) {
                diffMetric("Merge Risk", comparison.mergeRisk.title)
                diffMetric("Repository", comparison.repositorySummary)
                diffMetric("Worktree", comparison.worktreeSummary)
                diffMetric("Branch", comparison.branchSummary)
                diffMetric("Coordination", comparison.coordinationSummary)
                diffMetric("Primary", comparison.primaryFilesSummary)
                diffMetric("Compare", comparison.compareFilesSummary)
            }

            Text(comparison.mergeRisk.detail)
                .font(.system(size: 10))
                .foregroundStyle(HolyGhosttyTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if comparison.hasFileBuckets {
                HStack(alignment: .top, spacing: 12) {
                    HolySessionDiffFileBucket(
                        title: "Overlap",
                        files: comparison.overlapFiles,
                        emptyState: "No overlapping files",
                        tint: comparison.overlapFiles.isEmpty ? HolyGhosttyTheme.textTertiary : HolyGhosttyTheme.warning
                    )

                    HolySessionDiffFileBucket(
                        title: "Primary Only",
                        files: comparison.primaryOnlyFiles,
                        emptyState: "No primary-only changes",
                        tint: HolyGhosttyTheme.accent
                    )

                    HolySessionDiffFileBucket(
                        title: "Compare Only",
                        files: comparison.compareOnlyFiles,
                        emptyState: "No compare-only changes",
                        tint: HolyGhosttyTheme.success
                    )
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(HolyGhosttyTheme.bgElevated)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(HolyGhosttyTheme.border)
                .frame(height: 0.5)
        }
    }

    private func diffMetric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(HolyGhosttyTheme.textTertiary)
                .textCase(.uppercase)
                .tracking(0.5)

            Text(value)
                .font(.system(size: 11))
                .foregroundStyle(HolyGhosttyTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var selectedSessionObjectIdentifier: ObjectIdentifier? {
        store.selectedSession.map(ObjectIdentifier.init)
    }

    private func focusSelectedSession() {
        guard !boardModeStore.isPresented, !boardModeStore.isWarPlanPresented,
              !archiveModeStore.isPresented else { return }
        guard let session = store.selectedSession else { return }
        lastFocusedSurface = Weak(session.surfaceView)
        Ghostty.moveFocus(to: session.surfaceView)
        session.surfaceView.refreshTerminalClientSize()
    }

    private var focusedBoardContext: HolyMannaBoardContext {
        HolyMannaBoardContext.focused(session: store.selectedSession)
    }
    private func showBoard(sheet: HolyMannaBoardSheet? = nil) {
        archiveModeStore.dismiss()
        if let sheet {
            boardModeStore.selectedSheet = sheet
        }
        boardModeStore.present(context: focusedBoardContext)
    }

    private func showArchive() {
        boardModeStore.dismiss()
        archiveModeStore.present()
    }

    /// A session was asked for from the popup: the popup closes, and so
    /// does the face that was covering the panes, so the session is seen.
    private func revealTerminal() {
        boardModeStore.dismissWarPlan()
        boardModeStore.dismiss()
        archiveModeStore.dismiss()
    }

    private func focusMannaPeer(_ identity: String) -> Bool {
        guard let session = HolyHarnessSessionIdentity.uniqueMatch(
            for: identity,
            in: store.sessions,
            identityOf: { $0.harnessSessionID }
        ) else {
            return false
        }
        store.selectSession(session.id)
        return true
    }

    private func handleFocusedSurfaceChange(_ surfaceView: Ghostty.SurfaceView?) {
        guard let surfaceView,
              let session = store.sessions.first(where: { $0.surfaceView === surfaceView }) else {
            store.sessionSurfaceDidLoseUserFocus()
            return
        }

        lastFocusedSurface = Weak(surfaceView)
        if store.selectedSessionID != session.id {
            store.selectSession(session.id)
        }
        store.sessionSurfaceDidReceiveUserFocus(session.id)
    }

    private func performCommandPaletteAction(_ action: String, on surfaceView: Ghostty.SurfaceView) {
        guard let surface = surfaceView.surface else { return }
        if !ghostty_surface_binding_action(surface, action, UInt(action.lengthOfBytes(using: .utf8))) {
            AppDelegate.logger.warning("action failed action=\(action)")
        }
    }

    private func select(_ session: HolySession) {
        focus(session)
    }

    private func promote(_ session: HolySession) {
        focus(session)
    }

    private func focus(_ session: HolySession, eventType: NSEvent.EventType? = nil) {
        store.selectSession(session.id)
        lastFocusedSurface = Weak(session.surfaceView)

        #if os(macOS)
        if eventType != nil {
            session.surfaceView.window?.makeFirstResponder(session.surfaceView)
        }
        #endif

        Ghostty.moveFocus(to: session.surfaceView)
        session.surfaceView.refreshTerminalClientSize()
    }

    private func sessionRiskStatusItems(
        for session: HolySession
    ) -> [(symbol: String, text: String, color: Color)] {
        store
            .coordination(for: session)
            .riskStatusItems(hasBranchOwnershipDrift: session.hasBranchOwnershipDrift)
            .map { (symbol: $0.symbol, text: $0.text, color: color(for: $0.emphasis)) }
    }

    private func color(for emphasis: HolyCoordinationRiskItem.Emphasis) -> Color {
        switch emphasis {
        case .danger: HolyGhosttyTheme.danger
        case .warning: HolyGhosttyTheme.warning
        case .secondary: HolyGhosttyTheme.textSecondary
        }
    }

    private func statusRailPill(symbol: String, text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 12, height: 12)

            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(HolyGhosttyTheme.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(color.opacity(0.10))
        )
    }

    private func approvalLooksExplicit(for session: HolySession) -> Bool {
        guard session.runtimeTelemetry.activityKind == .approval else { return false }

        let evidence = [
            session.runtimeTelemetry.headline,
            session.runtimeTelemetry.detail,
            session.runtimeTelemetry.nextStepHint,
        ]
        .compactMap { $0?.lowercased() }
        .joined(separator: "\n")

        return [
            "approval",
            "approve",
            "confirm",
            "allow",
            "permission",
            "continue?",
            "[y/n]",
            "(y/n)",
        ].contains { evidence.contains($0) }
    }

    private var focusSummaryText: String {
        let working = store.sessions.filter { $0.phase == .working }.count
        let waiting = store.sessions.filter { $0.phase == .waitingInput }.count
        let done = store.sessions.filter { $0.phase == .completed }.count
        let failure = store.sessions.filter { $0.phase == .failed }.count

        var parts: [String] = []
        if working > 0 {
            parts.append("\(working) working")
        }
        if waiting > 0 {
            parts.append("\(waiting) waiting")
        }
        if done > 0 {
            parts.append("\(done) done")
        }
        if failure > 0 {
            parts.append("\(failure) failed")
        }

        if parts.isEmpty {
            return "\(store.sessions.count) active"
        }

        return parts.joined(separator: " · ")
    }

    private var gridSummaryText: String {
        if let selected = store.selectedSession {
            return "\(store.sessions.count) sessions · selected: \(selected.title)"
        }

        return "\(store.sessions.count) sessions"
    }

    private func diffCandidates(for primary: HolySession) -> [HolySession] {
        orderedSessions.filter { $0.id != primary.id }
    }

    private func resolvedComparisonSession(for primary: HolySession) -> HolySession? {
        let candidates = diffCandidates(for: primary)
        guard !candidates.isEmpty else { return nil }

        if let diffCompareSessionID,
           let session = candidates.first(where: { $0.id == diffCompareSessionID }) {
            return session
        }

        return candidates.first
    }

    private var orderedSessions: [HolySession] {
        store.sessions
    }

    private var visibleGridSessions: [HolySession] {
        let limit = 4
        let sorted = orderedSessions
        return Array(sorted.prefix(limit))
    }

    private var diffCompareSessionID: UUID? {
        guard let diffCompareSessionIDRaw else { return nil }
        return UUID(uuidString: diffCompareSessionIDRaw)
    }

    private func gridColumns(for width: CGFloat, sessionCount: Int) -> [GridItem] {
        let count = if width < 980 || sessionCount <= 1 {
            1
        } else {
            2
        }

        return Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: count)
    }

    private func gridTileHeight(totalHeight: CGFloat, sessionCount: Int, columnCount: Int) -> CGFloat {
        let rows = max(1, Int(ceil(Double(sessionCount) / Double(max(1, columnCount)))))
        let verticalChrome: CGFloat = 88
        let spacing: CGFloat = CGFloat(max(0, rows - 1)) * 12
        let available = max(260, totalHeight - verticalChrome - spacing)
        return max(260, available / CGFloat(rows))
    }
}

private struct HolySessionGridTile: View {
    @ObservedObject var session: HolySession
    let coordination: HolySessionCoordination
    let ghosttyApp: Ghostty.App
    let isSelected: Bool
    let onSelect: () -> Void
    let onPromote: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            HolyGhosttySurfaceFrame(halo: isSelected) {
                if session.awaitsRemoteObservation {
                    HolyGhosttyEmptyStateView(title: "Waiting for remote session",
                        subtitle: session.remoteAttachmentIssue ?? "Open Attach to check again.", symbol: "network")
                } else {
                    Ghostty.SurfaceWrapper(surfaceView: session.surfaceView, isSplit: true)
                        .environmentObject(ghosttyApp)
                        .id(ObjectIdentifier(session))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            footer
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(HolyGhosttyTheme.bgElevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isSelected ? tileTint.opacity(0.35) : HolyGhosttyTheme.border, lineWidth: 0.7)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onTapGesture(count: 2, perform: onPromote)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            HolyGhosttyStatusDot(color: tileTint)

            VStack(alignment: .leading, spacing: 2) {
                Text(session.displayLineTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HolyGhosttyTheme.textPrimary)
                    .lineLimit(1)

                Text(session.runtimeTelemetrySummaryText ?? session.primarySignalHeadline)
                    .font(.system(size: 10))
                    .foregroundStyle(HolyGhosttyTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer()

            Button("Open", action: onPromote)
                .buttonStyle(HolyGhosttyActionButtonStyle())
                .font(.system(size: 10, weight: .medium))
        }
        .padding(.bottom, 8)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            footerItem(session.statusText, color: tileTint)

            if let branch = session.gitSnapshot?.branchDisplayName {
                footerItem(branch, color: session.hasBranchOwnershipDrift ? HolyGhosttyTheme.warning : HolyGhosttyTheme.textSecondary)
            }

            if let runtimeSummary = session.runtimeTelemetrySummaryText {
                footerItem(runtimeSummary, color: runtimeColor(for: session.runtimeTelemetry.activityKind))
            }

            Spacer()
        }
        .padding(.top, 8)
    }

    private func footerItem(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(color)
            .lineLimit(1)
    }

    private var tileTint: Color {
        switch coordination.attention {
        case .none:
            return phaseColor(for: session.phase)
        case .watch:
            return HolyGhosttyTheme.accent
        case .needsInput:
            return HolyGhosttyTheme.warning
        case .failure, .conflict:
            return HolyGhosttyTheme.danger
        case .done:
            return HolyGhosttyTheme.success
        }
    }

    private func phaseColor(for phase: HolySessionPhase) -> Color {
        switch phase {
        case .active:
            return HolyGhosttyTheme.success
        case .working:
            return HolyGhosttyTheme.accent
        case .waitingInput:
            return HolyGhosttyTheme.warning
        case .completed:
            return HolyGhosttyTheme.success
        case .failed:
            return HolyGhosttyTheme.danger
        }
    }

    private func runtimeColor(for kind: HolySessionActivityKind) -> Color {
        switch kind {
        case .approval:
            return HolyGhosttyTheme.warning
        case .planningQuestion:
            return HolyAgentPalette.planningQuestion
        case .stalled, .looping:
            return HolyGhosttyTheme.warning
        case .failure:
            return HolyGhosttyTheme.danger
        case .completion:
            return HolyGhosttyTheme.success
        case .swarming:
            return HolyAgentPalette.swarmGold
        case .progress, .reading, .editing, .command:
            return HolyGhosttyTheme.accent
        case .idle:
            return HolyGhosttyTheme.textTertiary
        }
    }
}

private struct HolySessionDiffPane: View {
    let label: String
    @ObservedObject var session: HolySession
    let coordination: HolySessionCoordination
    let ghosttyApp: Ghostty.App
    let isPrimary: Bool
    let onPromote: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HolyGhosttyTheme.halo)
                    .textCase(.uppercase)
                    .tracking(0.6)

                Spacer()

                if !isPrimary {
                    Button("Make Primary", action: onPromote)
                        .buttonStyle(HolyGhosttyActionButtonStyle())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(HolyGhosttyTheme.bgElevated)

            HolySessionDetailView(
                session: session,
                coordination: coordination,
                ghosttyApp: ghosttyApp,
                showsSessionHeader: false,
                splitSurface: true
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(HolyGhosttyTheme.bg)
    }
}

@MainActor
private struct HolySessionDiffComparison {
    let primary: HolySession
    let compare: HolySession

    var primaryFiles: [String] {
        primary.gitSnapshot?.changedFiles.map(\.path) ?? []
    }

    var compareFiles: [String] {
        compare.gitSnapshot?.changedFiles.map(\.path) ?? []
    }

    var overlapFiles: [String] {
        Array(Set(primaryFiles).intersection(Set(compareFiles))).sorted()
    }

    var primaryOnlyFiles: [String] {
        Array(Set(primaryFiles).subtracting(Set(compareFiles))).sorted()
    }

    var compareOnlyFiles: [String] {
        Array(Set(compareFiles).subtracting(Set(primaryFiles))).sorted()
    }

    var repositorySummary: String {
        let primaryRepo = primary.repositoryName ?? "No repo"
        let compareRepo = compare.repositoryName ?? "No repo"
        return primaryRepo == compareRepo ? primaryRepo : "\(primaryRepo) / \(compareRepo)"
    }

    var worktreeSummary: String {
        switch (primary.ownership.worktreePath, compare.ownership.worktreePath) {
        case let (lhs?, rhs?) where lhs == rhs:
            return "Shared"
        case let (lhs?, rhs?):
            return "\(lastPath(lhs)) / \(lastPath(rhs))"
        case let (lhs?, nil):
            return "\(lastPath(lhs)) / none"
        case let (nil, rhs?):
            return "none / \(lastPath(rhs))"
        case (nil, nil):
            return "No worktree"
        }
    }

    var branchSummary: String {
        let primaryBranch = primary.observedBranchName ?? primary.branchDisplayName
        let compareBranch = compare.observedBranchName ?? compare.branchDisplayName
        return primaryBranch == compareBranch ? primaryBranch : "\(primaryBranch) / \(compareBranch)"
    }

    var overlapSummary: String {
        overlapFiles.isEmpty
            ? "No overlapping changed files"
            : overlapFiles.count == 1
                ? "1 overlapping changed file"
                : "\(overlapFiles.count) overlapping changed files"
    }

    var primaryFilesSummary: String {
        fileSummary(total: primaryFiles.count, unique: primaryOnlyFiles.count)
    }

    var compareFilesSummary: String {
        fileSummary(total: compareFiles.count, unique: compareOnlyFiles.count)
    }

    var coordinationSummary: String {
        if sharesWorktree {
            return "Shared worktree"
        }

        if !overlapFiles.isEmpty {
            return overlapSummary
        }

        if sharesBranch {
            return "Shared branch"
        }

        if primary.hasBranchOwnershipDrift || compare.hasBranchOwnershipDrift {
            return "Branch drift detected"
        }

        if hasComparableRepositories {
            return "No active overlap"
        }

        return "Limited git context"
    }

    var mergeRisk: HolySessionDiffRisk {
        if !hasComparableRepositories {
            return .limitedContext
        }

        if sharesWorktree || !overlapFiles.isEmpty || hasGitConflicts {
            return .critical
        }

        if sharesBranch || primary.hasBranchOwnershipDrift || compare.hasBranchOwnershipDrift {
            return .review
        }

        return .clear
    }

    var hasFileBuckets: Bool {
        !overlapFiles.isEmpty || !primaryOnlyFiles.isEmpty || !compareOnlyFiles.isEmpty
    }

    private var hasComparableRepositories: Bool {
        guard let primaryRepositoryRoot = normalized(primary.ownership.repositoryRoot ?? primary.gitSnapshot?.repositoryRoot),
              let compareRepositoryRoot = normalized(compare.ownership.repositoryRoot ?? compare.gitSnapshot?.repositoryRoot) else {
            return false
        }

        return primaryRepositoryRoot == compareRepositoryRoot
    }

    private var sharesWorktree: Bool {
        guard let primaryWorktreePath = normalized(primary.ownership.worktreePath),
              let compareWorktreePath = normalized(compare.ownership.worktreePath) else {
            return false
        }

        return primaryWorktreePath == compareWorktreePath
    }

    private var sharesBranch: Bool {
        guard hasComparableRepositories else { return false }

        let primaryBranch = primary.ownership.branchName ?? primary.observedBranchName
        let compareBranch = compare.ownership.branchName ?? compare.observedBranchName
        guard let primaryBranch, let compareBranch else { return false }
        return primaryBranch == compareBranch
    }

    private var hasGitConflicts: Bool {
        primary.gitSnapshot?.hasConflicts == true || compare.gitSnapshot?.hasConflicts == true
    }

    private func fileSummary(total: Int, unique: Int) -> String {
        switch (total, unique) {
        case (0, _):
            return "No changes"
        case let (total, unique) where unique == total:
            return total == 1 ? "1 file" : "\(total) files"
        default:
            return "\(total) files · \(unique) unique"
        }
    }

    private func normalized(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private func lastPath(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }
}

private enum HolySessionDiffRisk {
    case clear
    case review
    case critical
    case limitedContext

    var title: String {
        switch self {
        case .clear:
            return "Low"
        case .review:
            return "Review"
        case .critical:
            return "High"
        case .limitedContext:
            return "Limited"
        }
    }

    var detail: String {
        switch self {
        case .clear:
            return "These sessions appear to be working independently. Review diffs before merging, but there is no immediate overlap signal."
        case .review:
            return "These sessions share branch responsibility or ownership drift is present. Merge review is needed before combining their work."
        case .critical:
            return "These sessions have direct collision risk through a shared worktree, overlapping changed files, or git conflict state."
        case .limitedContext:
            return "Holy Ghostty cannot compare repository state cleanly yet because one or both sessions lack usable git context."
        }
    }

    var color: Color {
        switch self {
        case .clear:
            return HolyGhosttyTheme.success
        case .review:
            return HolyGhosttyTheme.warning
        case .critical:
            return HolyGhosttyTheme.danger
        case .limitedContext:
            return HolyGhosttyTheme.textTertiary
        }
    }
}

private struct HolySessionDiffRiskBadge: View {
    let risk: HolySessionDiffRisk

    var body: some View {
        HStack(spacing: 6) {
            HolyGhosttyStatusDot(color: risk.color)
            Text("Merge Risk: \(risk.title)")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(risk.color)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule(style: .continuous)
                .fill(risk.color.opacity(0.10))
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(risk.color.opacity(0.20), lineWidth: 0.6)
        )
    }
}

private struct HolySessionDiffFileBucket: View {
    let title: String
    let files: [String]
    let emptyState: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
                    .textCase(.uppercase)
                    .tracking(0.5)

                Text(fileCountLabel)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
            }

            if files.isEmpty {
                Text(emptyState)
                    .font(.system(size: 10))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(files.prefix(6).enumerated()), id: \.offset) { _, file in
                        Text(file)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(HolyGhosttyTheme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    if files.count > 6 {
                        Text("+\(files.count - 6) more")
                            .font(.system(size: 10))
                            .foregroundStyle(HolyGhosttyTheme.textTertiary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(tint.opacity(0.14), lineWidth: 0.5)
        )
    }

    private var fileCountLabel: String {
        files.count == 1 ? "1 file" : "\(files.count) files"
    }
}

/// Matching bookend pills keep the session count centered in the footer.
/// Narrow rails stack the count above the two menus.
struct HolyRosterFooterControls: View {
    enum Arrangement {
        case adaptive
        case row
        case stacked
    }

    static let horizontalInset: CGFloat = 10

    @ObservedObject var store: HolyWorkspaceStore
    var arrangement: Arrangement = .adaptive

    var body: some View {
        switch arrangement {
        case .adaptive:
            ViewThatFits(in: .horizontal) {
                controlsRow
                controlsStack
            }
        case .row:
            controlsRow
        case .stacked:
            controlsStack
        }
    }

    private var controlsRow: some View {
        HStack(spacing: 0) {
            paneLayoutControls
            Spacer(minLength: 8)
            sessionCount
            Spacer(minLength: 8)
            rosterLayoutControls
        }
    }

    private var controlsStack: some View {
        VStack(spacing: 4) {
            sessionCount
            HStack(spacing: 0) {
                paneLayoutControls
                Spacer(minLength: 8)
                rosterLayoutControls
            }
        }
    }

    private var paneLayoutControls: some View {
        let layout = store.visiblePaneLayoutKind
        return HStack(spacing: 5) {
            Image(systemName: layout.footerSymbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(layout.isSplit ? HolyGhosttyTheme.halo : HolyGhosttyTheme.textSecondary)
            Image(systemName: "chevron.down")
                .font(.system(size: 7.5, weight: .bold))
                .foregroundStyle(HolyGhosttyTheme.textTertiary)
        }
        .frame(width: 40, height: 24)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(layout.isSplit ? HolyGhosttyTheme.halo.opacity(0.10) : HolyGhosttyTheme.bg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(layout.isSplit ? HolyGhosttyTheme.halo.opacity(0.35) : HolyGhosttyTheme.borderActive, lineWidth: 0.5)
        )
        .accessibilityHidden(true)
        .overlay(HolyPaneLayoutMenuButton(store: store))
    }

    private var rosterLayoutControls: some View {
        HolyRosterLayoutSwitcher()
    }

    private var sessionCount: some View {
        Text(Self.formattedSessionCount(store.sessions.count))
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(HolyGhosttyTheme.halo.opacity(0.76))
            .lineLimit(1)
            .fixedSize()
            .help("\(store.sessions.count) sessions in the roster")
    }

    static func formattedSessionCount(_ count: Int) -> String {
        let small = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
                     "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen",
                     "seventeen", "eighteen", "nineteen"]
        let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
        let number: String
        switch count {
        case 0..<20:
            number = small[count]
        case 20..<100:
            number = tens[count / 10] + (count % 10 == 0 ? "" : "-" + small[count % 10])
        default:
            number = String(count)
        }
        return "\(number) \(count == 1 ? "session" : "sessions")"
    }

    @MainActor
    static func makePaneLayoutMenu(store: HolyWorkspaceStore) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let layouts: [HolyPaneLayoutKind] = [.single, .splitRight, .splitDown, .triple, .quad]
        for layout in layouts {
            let item = HolyBlockMenuItem(title: layout.footerTitle) { [weak store] in
                guard let store else { return }
                withAnimation(.easeInOut(duration: 0.18)) {
                    switch layout {
                    case .single: store.showSinglePane()
                    case .splitRight: store.splitPaneRight()
                    case .splitDown: store.splitPaneDown()
                    case .triple: store.showTriplePaneLayout()
                    case .quad: store.showQuadPaneLayout()
                    }
                }
            }
            item.image = nil
            item.state = store.visiblePaneLayoutKind == layout ? .on : .off
            menu.addItem(item)
        }
        return menu
    }
}

private extension HolyPaneLayoutKind {
    var footerTitle: String {
        switch self {
        case .single: return "Single Pane"
        case .splitRight: return "Split Right"
        case .splitDown: return "Split Down"
        case .triple: return "Triple Pane"
        case .quad: return "Quad Grid"
        }
    }

    var footerSymbol: String {
        switch self {
        case .single: return "rectangle"
        case .splitRight: return "rectangle.split.2x1"
        case .splitDown: return "rectangle.split.1x2"
        case .triple: return "rectangle.split.3x1"
        case .quad: return "square.grid.2x2"
        }
    }
}

/// The native button owns interaction; menu construction happens only on click.
private struct HolyPaneLayoutMenuButton: NSViewRepresentable {
    @ObservedObject var store: HolyWorkspaceStore

    func makeNSView(context: Context) -> PaneButton {
        let button = PaneButton()
        button.title = ""
        button.isBordered = false
        button.setButtonType(.momentaryChange)
        button.target = button
        button.action = #selector(PaneButton.presentMenu(_:))
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentHuggingPriority(.defaultLow, for: .vertical)
        return button
    }

    func updateNSView(_ button: PaneButton, context: Context) {
        button.store = store
        button.setAccessibilityLabel("Pane layout: \(store.visiblePaneLayoutKind.footerTitle)")
        button.toolTip = "Change pane layout"
    }

    final class PaneButton: NSButton {
        weak var store: HolyWorkspaceStore?

        @objc func presentMenu(_ sender: Any?) {
            guard let store else { return }
            let menu = HolyRosterFooterControls.makePaneLayoutMenu(store: store)
            let top = isFlipped ? -menu.size.height - 4 : bounds.height + menu.size.height + 4
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: top), in: self)
        }
    }
}
