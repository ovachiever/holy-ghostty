import AppKit
import Foundation
import SwiftUI

struct HolySessionRosterView: View {
    @ObservedObject var store: HolyWorkspaceStore
    var compact: Bool = false
    var titlebarInset: CGFloat = 0
    var paneLabelsBySessionID: [UUID: String] = [:]
    var paneSlotsBySessionID: [UUID: Int] = [:]
    var onPresentRemoteHosts: () -> Void = {}
    var onPresentRestore: () -> Void = {}
    var onPresentHistory: () -> Void = {}
    /// Archive, Board, and Inbox actions sit below New and Clear with consistent naming.
    var onPresentArchive: () -> Void = {}
    var onPresentBoard: () -> Void = {}
    var inboxEngine: HolyInboxEngine?
    var onToggleCollapse: (() -> Void)?

    @AppStorage(HolyRosterLayout.defaultsKey) private var rosterLayoutRaw = HolyRosterLayout.classic.rawValue

    private var layout: HolyRosterLayout {
        HolyRosterLayout(rawValue: rosterLayoutRaw) ?? .classic
    }

    @State private var pointerInRoster = false

    private var sections: [HolyRosterSection] {
        _ = store.rosterGroupingRevision
        return HolyRosterSections(store: store, layout: layout).sections
    }

    // Split a section's sessions into agent runs (preserving order). Used to
    // draw agent sub-headers, but only when a section spans more than one
    // agent — a single-agent lane stays flat, so there is no header tax.
    private func agentGroups(
        in sessions: [HolySession]
    ) -> [(runtime: HolySessionRuntime, sessions: [HolySession])] {
        HolyRosterSections.agentGroups(in: sessions)
    }

    private func rosterRow(
        for session: HolySession, dimmed: Bool, parentage: HolyLeadParentage
    ) -> some View {
        HolyRosterRow(
            session: session,
            primaryTitle: HolySessionRosterOrdering.primaryTitle(for: session),
            paneLabel: paneLabelsBySessionID[session.id],
            paneSlot: paneSlotsBySessionID[session.id],
            coordination: store.coordination(for: session),
            attention: store.attentionPresentation(for: session),
            watcherFireAt: store.watcherFireAt(for: session),
            isSelected: store.selectedSessionID == session.id,
            layout: layout,
            dimmed: dimmed,
            compact: compact,
            onSelect: { store.handleRosterSelect(session.id) },
            onAssignToPane: { store.assignSession(session.id, toSlot: $0) },
            isPaneZoomed: store.soloSessionID == session.id && store.paneSlotsBySessionID[session.id] != nil,
            onTogglePaneZoom: { store.togglePaneZoom(session.id) },
            onRemoveFromSplit: { store.removeFromLinkage(session.id) },
            onBreakSplit: { store.breakLinkage() },
            onDuplicate: { store.duplicate(session.id) },
            canReattach: store.canReattachSession(session),
            onReattach: { store.reattach(session) },
            onArchive: { store.close(session) },
            canKillTmux: store.canKillTmuxSession(session),
            onKillTmux: { store.killTmuxSession(session) },
            commandHeld: store.rosterCommandHeld,
            pointerInRoster: pointerInRoster,
            killPending: store.pendingRosterKills.contains(session.id),
            onInstantKill: { event in
                store.killSessionFromRoster(session, click: event.map(HolyRosterKillClick.init(event:)))
            },
            onRename: { store.rename(session, to: $0) },
            onSetNote: { store.setNote(session, to: $0) },
            onSetFocus: { store.setFocus(session, $0) },
            onSetLead: { store.setLead(session, $0) },
            parentLeadChoices: parentage.choices(for: session),
            onSetParentLead: { store.setParentLead($0, for: session.id) },
            canMarkUnread: store.canMarkSessionUnread(session.id),
            onMarkUnread: { store.markSessionUnread(session.id) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            workspaceToolbar

            Rectangle()
                .fill(HolyGhosttyTheme.border)
                .frame(height: 0.5)

            sessionToolbar

            Rectangle()
                .fill(HolyGhosttyTheme.border)
                .frame(height: 0.5)

            if store.sessions.isEmpty {
                HolyGhosttyEmptyStateView(
                    title: "No sessions",
                    subtitle: "Start tmux from the session controls.",
                    symbol: "rectangle.stack.badge.plus"
                )
                .frame(maxHeight: .infinity)
            } else {
                let parentage = HolyRosterSections(store: store, layout: layout).parentage
                ScrollView {
                    // VStack (not LazyVStack) so the ScrollView knows the full
                    // content height up front and the scrollbar thumb stays a
                    // stable size while scrolling. LazyVStack only measures rows
                    // as they appear, so it constantly re-estimated total height
                    // and resized the scroller mid-scroll. Rows are cheap to build
                    // now (the action menu is a lazy on-demand NSMenu and the pane
                    // layout is memoized), so eager layout of a few dozen rows is
                    // fine.
                    VStack(spacing: 6) {
                        ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                            VStack(alignment: .leading, spacing: 0) {
                                if let zoneBanner = section.zoneBanner {
                                    HolyRosterZoneBannerView(
                                        banner: zoneBanner,
                                        hasPrecedingZone: index > 0
                                    )
                                }

                                HolyRosterSectionHeader(
                                    title: section.title,
                                    count: section.headerCount,
                                    accent: section.accent
                                )

                                if section.id == "lead.leads" {
                                    ForEach(section.sessions) { session in
                                        HStack(spacing: 2) {
                                            rosterRow(for: session, dimmed: section.dimmed, parentage: parentage)
                                            if let drawer = section.drawers[session.id] {
                                                Button {
                                                    store.toggleWorkerDrawer(drawer)
                                                } label: {
                                                    HStack(spacing: 3) {
                                                        Image(systemName: drawer.isOpen ? "chevron.down" : "chevron.right")
                                                        Text("\(drawer.workers.count)")
                                                    }
                                                    .font(.system(size: 9, weight: .semibold))
                                                    .foregroundStyle(drawer.needsUser ? HolyGhosttyTheme.warning : HolyGhosttyTheme.textSecondary)
                                                    .padding(5)
                                                    .background(Capsule().fill(HolyGhosttyTheme.bgElevated))
                                                }
                                                .buttonStyle(.plain)
                                                .help(drawer.isOpen ? "Collapse workers" : "Show all workers")
                                                .accessibilityLabel("\(drawer.isOpen ? "Collapse" : "Expand") \(drawer.workers.count) workers")
                                            }
                                        }
                                        .padding(.leading, section.childIDs.contains(session.id) ? 18 : 0)
                                    }
                                } else {
                                    let groups = agentGroups(in: section.sessions)
                                    let showAgentSubheaders = groups.count > 1
                                    ForEach(groups, id: \.runtime) { group in
                                        if showAgentSubheaders {
                                            HolyRosterAgentSubheader(runtime: group.runtime, count: group.sessions.count)
                                        }
                                        ForEach(group.sessions) { session in
                                            rosterRow(for: session, dimmed: section.dimmed, parentage: parentage)
                                        }
                                    }
                                }
                            }
                        }

                        Color.clear.frame(height: 16)
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                }
                .scrollIndicators(.hidden)
            }
        }
        .onHover { pointerInRoster = $0 }
        .onDisappear { pointerInRoster = false }
    }

    private var workspaceToolbar: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 4) {
                Image("HolyGhosttyLogo")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(height: 58)

                (Text("HOLY ").foregroundColor(.white.opacity(0.94))
                    + Text("GHOSTTY").foregroundColor(HolyGhosttyTheme.halo))
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .tracking(2.2)
                    .lineLimit(1)
                    .accessibilityLabel("Holy Ghostty")
            }
            .frame(maxWidth: .infinity)

            if let onToggleCollapse {
                HStack {
                    Spacer(minLength: 0)
                    Button(action: onToggleCollapse) {
                        Image(systemName: "sidebar.leading")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(HolyGhosttyTheme.textSecondary)
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Collapse session sidebar")
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 2 + titlebarInset)
        .padding(.bottom, 10)
        .background(HolyGhosttyTheme.bgElevated)
    }

    struct NewPullDownSummary: Equatable {
        let harnessTitles: [String]
        let hostNames: [String]
        let defaultHostID: UUID?
    }

    var newPullDownSummary: NewPullDownSummary {
        .init(
            harnessTitles: store.supportedHarnesses.map(\.menuTitle),
            hostNames: store.launchProfiles.map(\.name),
            defaultHostID: store.defaultLaunchProfile?.id
        )
    }

    static let hasLegacyOverflowMenu = false

    private func rosterNewSplitButton(descriptor: ToolbarActionDescriptor) -> some View {
        HStack(spacing: 0) {
            Button {
                _ = store.createSessionFromDefaultLaunchProfile()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: descriptor.symbol)
                        .font(.system(size: 10, weight: .medium))
                    Text(descriptor.title)
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }
                .foregroundStyle(HolyGhosttyTheme.textSecondary)
                .padding(.leading, 6)
                .padding(.trailing, 5)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(descriptor.help)
            .keyboardShortcut("n", modifiers: [.command])

            Rectangle()
                .fill(HolyGhosttyTheme.borderActive)
                .frame(width: 0.5, height: 14)

            HolyNewPullDownChevronButton(store: store)
                .frame(width: 16, height: 22)
                .help("Launch a harness, choose a folder, or select default host")
        }
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(HolyGhosttyTheme.bg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .stroke(HolyGhosttyTheme.borderActive, lineWidth: 0.5)
        )
    }

    struct ToolbarActionDescriptor: Equatable {
        let title: String
        let symbol: String
        let help: String
        let isEnabled: Bool
    }

    var primaryToolbarActions: [ToolbarActionDescriptor] {
        [
            .init(
                title: "New",
                symbol: "rectangle.stack.badge.plus",
                help: "Start a new shell on \(store.defaultLaunchProfileName)",
                isEnabled: true
            ),
            .init(
                title: "Clear",
                symbol: "rectangle.stack.badge.minus",
                help: "Detach every session from this roster without stopping tmux",
                isEnabled: !store.sessions.isEmpty
            ),
            .init(
                title: "Attach",
                symbol: "link",
                help: "Attach running tmux sessions from any host",
                isEnabled: true
            ),
            .init(
                title: "Restore",
                symbol: "clock.arrow.trianglehead.counterclockwise.rotate.90",
                help: "Resume any saved session: after a crash, a reboot, or from history",
                isEnabled: true
            ),
        ]
    }

    /// Place actions before the labeled filter row; no redundant session-section heading is
    /// needed.
    private var sessionToolbar: some View {
        let actions = primaryToolbarActions
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                rosterNewSplitButton(descriptor: actions[0])

                rosterActionButton(
                    title: actions[1].title,
                    symbol: actions[1].symbol,
                    help: actions[1].help,
                    action: { store.detachAllSessions() }
                )
                .disabled(!actions[1].isEnabled)

                rosterActionButton(
                    title: actions[2].title,
                    symbol: actions[2].symbol,
                    help: actions[2].help,
                    action: onPresentRemoteHosts
                )

                rosterActionButton(
                    title: actions[3].title,
                    symbol: actions[3].symbol,
                    help: actions[3].help,
                    action: onPresentRestore
                )
            }

            HStack(spacing: 6) {
                rosterActionButton(
                    title: "Library",
                    symbol: "archivebox",
                    help: "Library (Command-L)",
                    action: onPresentArchive
                )

                rosterActionButton(
                    title: "Board",
                    symbol: "scroll",
                    help: "Board (Command-B)",
                    action: onPresentBoard
                )

                if let inboxEngine {
                    HolyInboxRosterButton(store: store, engine: inboxEngine)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(HolyGhosttyTheme.bgElevated)
    }

    private func rosterActionButton(
        title: String,
        symbol: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .medium))
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(HolyRosterActionButtonStyle())
        .help(help)
    }

}

@MainActor
enum HolySessionRosterOrdering {
    private static let cache = HolyRosterOrderingCache()
    static func orderedSessions(_ sessions: [HolySession]) -> [HolySession] {
        cache.orderedSessions(sessions)
    }

    static func orderedSessions(
        _ sessions: [HolySession],
        matching runtime: HolySessionRuntime
    ) -> [HolySession] {
        orderedSessions(sessions).filter { $0.displayRuntime == runtime }
    }

    static func primaryTitle(for session: HolySession) -> String {
        cache.key(for: session).primary
    }

    static func orderingKey(for session: HolySession) -> HolyRosterSortKey {
        cache.key(for: session)
    }

    fileprivate static func makeSortKey(for session: HolySession) -> HolyRosterSortKey {
        let primary = session.rosterTitleOverride?.holyRosterTrimmed.nilIfEmpty
            ?? session.displayProjectName?.holyRosterTrimmed.nilIfEmpty
            ?? folderName(from: session.workingDirectory)
            ?? session.displayTitle
        return HolyRosterSortKey(
            primary: primary,
            parent: parentFolderName(from: session.workingDirectory) ?? "",
            identity: launchIdentity(for: session),
            displayTitle: session.displayTitle
        )
    }

    private static func launchIdentity(for session: HolySession) -> String {
        let launchSpec = session.record.launchSpec
        var parts: [String] = [
            launchSpec.transport.isRemote ? launchSpec.transport.destinationDisplayName : "Local"
        ]

        if let tmux = launchSpec.tmux {
            if let sessionName = tmux.sessionName?.holyRosterTrimmed.nilIfEmpty {
                parts.append(sessionName)
            } else if let serverName = tmux.socketName?.holyRosterTrimmed.nilIfEmpty {
                parts.append(serverName)
            } else {
                parts.append("tmux")
            }
        }

        return parts
            .compactMap(\.holyRosterTrimmed.nilIfEmpty)
            .joined(separator: "/")
    }

    private static func folderName(from directory: String?) -> String? {
        pathComponent(from: directory, parent: false)
    }

    private static func parentFolderName(from directory: String?) -> String? {
        pathComponent(from: directory, parent: true)
    }

    private static func pathComponent(from directory: String?, parent: Bool) -> String? {
        guard let directory = directory?.holyRosterTrimmed.nilIfEmpty else {
            return nil
        }

        let root = HolyMannaWorkerWorktrees.coordinates(directory)?.root ?? directory
        let url = URL(fileURLWithPath: root).standardizedFileURL
        let target = parent ? url.deletingLastPathComponent() : url
        return target.lastPathComponent.holyRosterTrimmed.nilIfEmpty
    }
}

struct HolyRosterZoneBanner: Equatable {
    let title: String
    let count: Int
}

struct HolyRosterSection: Identifiable {
    let id: String
    let title: String
    let sessions: [HolySession]
    var accent: Color?
    var dimmed: Bool = false
    var zoneBanner: HolyRosterZoneBanner?
    var drawers: [UUID: HolyLeadWorkerDrawer] = [:]
    var childIDs: Set<UUID> = []

    /// Stable count of rows owned by this section: for `Leads & Workers`,
    /// counts every Lead plus all nested Workers across its drawers whether
    /// those drawers are currently expanded, peeking, or collapsed.
    var headerCount: Int {
        let topLevel = sessions.count - childIDs.count
        let nestedWorkers = drawers.values.reduce(0) { $0 + $1.workers.count }
        return topLevel + nestedWorkers
    }
}

struct HolyLeadWorkerDrawer {
    let leadID: UUID
    let workers: [HolySession]
    let isOpen: Bool
    let needsUser: Bool
}

/// Ephemeral workspace presentation, independent of layout changes and row
/// recreation. Observation time belongs to roster admission, never rendering.
struct HolyLeadWorkerDrawerState {
    static let workerLaunchPeekDuration: TimeInterval = 213
    private(set) var firstObservedAt: [UUID: Date] = [:]
    private(set) var expanded: Set<UUID> = []
    private(set) var collapsedAt: [UUID: Date] = [:]

    mutating func observe(_ ids: Set<UUID>, at now: Date) {
        firstObservedAt = firstObservedAt.filter { ids.contains($0.key) }
        expanded.formIntersection(ids)
        collapsedAt = collapsedAt.filter { ids.contains($0.key) }
        for id in ids where firstObservedAt[id] == nil { firstObservedAt[id] = now }
    }

    /// Restarts one worker's peek, for a move the operator just made.
    mutating func peek(_ worker: UUID, at now: Date) {
        firstObservedAt[worker] = now
    }

    func launchPeeks(_ worker: UUID, under lead: UUID, at now: Date) -> Bool {
        guard let birth = firstObservedAt[worker],
              now.timeIntervalSince(birth) < Self.workerLaunchPeekDuration else { return false }
        return collapsedAt[lead].map { birth > $0 } ?? true
    }

    func isVisible(
        _ worker: UUID,
        under lead: UUID,
        at now: Date,
        active: Bool,
        needsUser: Bool,
        nonIdle: Bool = false,
        demandAt: Date? = nil
    ) -> Bool {
        if active || expanded.contains(lead) {
            return true
        }
        if launchPeeks(worker, under: lead, at: now) {
            return true
        }
        guard needsUser || nonIdle else { return false }
        guard let cutoff = collapsedAt[lead], let demandAt else { return true }
        return demandAt > cutoff
    }

    mutating func toggle(_ lead: UUID, isOpen: Bool, at now: Date) {
        if isOpen {
            expanded.remove(lead)
            collapsedAt[lead] = now
        } else {
            expanded.insert(lead)
        }
    }

    func nextExpiry(after now: Date) -> Date? {
        firstObservedAt.values.map { $0.addingTimeInterval(Self.workerLaunchPeekDuration) }
            .filter { $0 > now }.min()
    }
}

/// Shared by rendering and post-kill selection, including triage and Today.
/// A row whose kill is in flight is already gone from what the operator sees: the click answers at once, and a failed kill brings the row
/// back at its own position because the store never moved it.
@MainActor
struct HolyRosterSections {
    let store: HolyWorkspaceStore
    let layout: HolyRosterLayout
    /// The one pending row post-kill selection measures from; rendering
    /// reveals none.
    var revealing: UUID?
    var now: Date?

    static func agentGroups(
        in sessions: [HolySession]
    ) -> [(runtime: HolySessionRuntime, sessions: [HolySession])] {
        HolySessionRuntime.rosterOrder.compactMap { runtime in
            let matching = sessions.filter { $0.displayRuntime == runtime }
            return matching.isEmpty ? nil : (runtime, matching)
        }
    }

    private var ordered: [HolySession] {
        let hidden = store.pendingRosterKills.subtracting(revealing.map { [$0] } ?? [])
        let visible = hidden.isEmpty ? store.sessions : store.sessions.filter { !hidden.contains($0.id) }
        return HolySessionRosterOrdering.orderedSessions(visible)
    }

    /// The Leads and workers these sections draw, for a row's own menu.
    var parentage: HolyLeadParentage { HolyLeadParentage(ordered) }

    var sections: [HolyRosterSection] {
        let ordered = self.ordered
        switch layout {
        case .classic:
            return runtimeSections(ordered)
        case .triage:
            return triageSections(ordered)
        case .focus:
            return focusSections(ordered)
        case .lead:
            return leadSections(ordered)
        }
    }

    // Classic / Calm — sessions grouped by runtime (Codex, Claude, …).
    private func runtimeSections(_ ordered: [HolySession]) -> [HolyRosterSection] {
        HolySessionRuntime.rosterOrder.compactMap { runtime in
            let sessions = ordered.filter { $0.displayRuntime == runtime }
            guard !sessions.isEmpty else { return nil }
            return HolyRosterSection(id: "runtime.\(runtime.rawValue)", title: runtime.displayName, sessions: sessions)
        }
    }

    // Triage — sessions regrouped into status lanes so what needs you floats up.
    private func triageSections(_ ordered: [HolySession]) -> [HolyRosterSection] {
        let lanes = Dictionary(grouping: ordered) { session in
            HolyRosterTriageLane(kind: store.attentionPresentation(for: session).kind)
        }
        return HolyRosterTriageLane.allCases.compactMap { lane in
            guard let sessions = lanes[lane], !sessions.isEmpty else { return nil }
            return HolyRosterSection(
                id: "lane.\(lane.rawValue)",
                title: lane.title,
                sessions: sessions,
                accent: lane.accent
            )
        }
    }

    // Focus — pinned "Today" sessions float to a zone on top; the rest dim back.
    private func focusSections(_ ordered: [HolySession]) -> [HolyRosterSection] {
        let pinned = ordered.filter(\.isFocused)
        guard !pinned.isEmpty else { return runtimeSections(ordered) }

        var result: [HolyRosterSection] = [
            HolyRosterSection(
                id: "focus.today",
                title: "Today",
                sessions: pinned,
                accent: HolyGhosttyTheme.halo
            )
        ]
        for runtime in HolySessionRuntime.rosterOrder {
            let rest = ordered.filter { !$0.isFocused && $0.displayRuntime == runtime }
            guard !rest.isEmpty else { continue }
            result.append(HolyRosterSection(id: "focus.\(runtime.rawValue)", title: runtime.displayName, sessions: rest, dimmed: true))
        }
        return result
    }

    /// Remote paths are normalized lexically, never against this Mac's disk.
    static func canonicalRepoRoot(_ path: String?) -> String? {
        guard let path = path?.holyRosterTrimmed.nilIfEmpty else { return nil }
        let root = (path as NSString).standardizingPath
        if let range = root.range(of: "/.dev/worktrees/"), range.lowerBound != root.startIndex,
           !root[range.upperBound...].isEmpty {
            return String(root[..<range.lowerBound])
        }
        return root
    }

    private func workerDemandsUserOrHasIssue(_ worker: HolySession) -> Bool {
        let kind = store.attentionPresentation(for: worker).kind
        if kind == .needsUser || kind == .conflict {
            return true
        }
        let issues = [
            store.rosterKillErrors[worker.id],
            worker.remoteAttachmentIssue,
        ]
        return issues.contains { !($0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
    }

    /// True whenever a nested worker is actively working (within its active
    /// hook lease), running a live background shell, waiting on human input,
    /// or reporting a session/attachment error. Multi-day expired `.unverifiedWork`
    /// and finished/idle states return `false` so only live workers auto-surface.
    func isNonIdleWorker(_ worker: HolySession) -> Bool {
        if workerDemandsUserOrHasIssue(worker) {
            return true
        }
        switch store.attentionPresentation(for: worker).kind {
        case .working, .needsUser, .conflict:
            return true
        case .unverifiedWork, .unread, .usedToday, .inactive, .sleeping:
            break
        }
        return worker.backgroundShellCount > 0
    }

    private func workerDemandTimestamp(_ worker: HolySession, fallbackBirth: Date?) -> Date {
        var candidates: [Date] = []
        if let birth = fallbackBirth {
            candidates.append(birth)
        }
        if let envelope = worker.agentStateEnvelope,
           [.working, .needsUser, .failed].contains(envelope.lifecycle) {
            candidates.append(envelope.occurredAt)
            if let observed = worker.agentStateObservedAt {
                candidates.append(observed)
            }
        }
        if let available = store.attentionPresentation(for: worker).becameAvailableAt {
            candidates.append(available)
        }
        return candidates.max() ?? .distantPast
    }

    private func leadSections(_ ordered: [HolySession]) -> [HolyRosterSection] {
        let parentage = HolyLeadParentage(ordered)
        let standalone = ordered.filter { !$0.isLeadSession && !HolyLeadParentage.isWorker($0) }
        let active = Set(store.visiblePaneSlots.compactMap { $0?.id })
            .union(store.selectedSessionID.map { [$0] } ?? [])
        // The scheduled expiry invalidates the view; read wall time here so
        // a roster update at the deadline cannot reuse an older minute tick.
        let clock = now ?? .now
        let state = store.workerDrawers
        var leadRows: [HolySession] = []
        var drawers: [UUID: HolyLeadWorkerDrawer] = [:]
        var childIDs: Set<UUID> = []
        for lead in parentage.leads {
            leadRows.append(lead)
            guard let matched = parentage.workersByLead[lead.id] else { continue }
            let needsUser = Set(matched.filter(workerDemandsUserOrHasIssue).map(\.id))
            let nonIdle = Set(matched.filter(isNonIdleWorker).map(\.id))
            let demandByID = Dictionary(uniqueKeysWithValues: matched.map {
                ($0.id, workerDemandTimestamp($0, fallbackBirth: state.firstObservedAt[$0.id]))
            })
            let expanded = state.expanded.contains(lead.id)
            let drawerRevealed = matched.filter {
                state.isVisible(
                    $0.id,
                    under: lead.id,
                    at: clock,
                    active: false,
                    needsUser: needsUser.contains($0.id),
                    nonIdle: nonIdle.contains($0.id),
                    demandAt: demandByID[$0.id]
                )
            }
            drawers[lead.id] = HolyLeadWorkerDrawer(
                leadID: lead.id,
                workers: matched,
                isOpen: expanded || !drawerRevealed.isEmpty,
                needsUser: !needsUser.isEmpty
            )
            let visible = matched.filter {
                state.isVisible(
                    $0.id,
                    under: lead.id,
                    at: clock,
                    active: active.contains($0.id) || revealing == $0.id,
                    needsUser: needsUser.contains($0.id),
                    nonIdle: nonIdle.contains($0.id),
                    demandAt: demandByID[$0.id]
                )
            }
            leadRows.append(contentsOf: visible)
            childIDs.formUnion(visible.map(\.id))
        }
        var tiers: [HolyRosterSection] = [
            HolyRosterSection(id: "lead.leads", title: "Leads & Workers", sessions: leadRows, accent: HolyGhosttyTheme.leadAccent,
                              drawers: drawers, childIDs: childIDs),
            HolyRosterSection(id: "lead.workers", title: "Unassigned Workers", sessions: parentage.unassignedWorkers, accent: HolyGhosttyTheme.noteAccent),
        ]
        var addedStandaloneBanner = false
        for runtime in HolySessionRuntime.rosterOrder {
            let matching = standalone.filter { $0.displayRuntime == runtime }
            guard !matching.isEmpty else { continue }
            let banner: HolyRosterZoneBanner? = addedStandaloneBanner
                ? nil
                : HolyRosterZoneBanner(title: "Standalone", count: standalone.count)
            addedStandaloneBanner = true
            tiers.append(HolyRosterSection(
                id: "lead.standalone.\(runtime.rawValue)",
                title: runtime.displayName,
                sessions: matching,
                zoneBanner: banner
            ))
        }
        return tiers.filter { !$0.sessions.isEmpty }
    }

}

enum HolyRosterWidthEstimator {
    private static let titleFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    private static let drawerCountFont = NSFont.systemFont(ofSize: 9, weight: .semibold)

    /// Measures the natural width needed so the longest visible session row
    /// (including status orb, pin star, LEAD pill, title, age, action menu, and
    /// Lead worker drawer badge or nested worker indent) renders without `...`
    /// truncation, bounded between `rosterAutoFitMinWidth` and `rosterAutoFitMaxWidth`.
    @MainActor
    static func idealWidth(
        store: HolyWorkspaceStore,
        layout: HolyRosterLayout = .lead
    ) -> CGFloat {
        let visible = store.sessions.filter { !store.pendingRosterKills.contains($0.id) }
        guard !visible.isEmpty else { return HolyWorkspaceLayout.rosterAutoFitMinWidth }

        let parentage = layout == .lead ? HolyLeadParentage(visible) : nil
        let paneSlots = store.paneSlotsBySessionID
        var widest = HolyWorkspaceLayout.rosterAutoFitMinWidth

        for session in visible {
            let title = HolySessionRosterOrdering.primaryTitle(for: session)
            let titleWidth = ceil((title as NSString).size(withAttributes: [.font: titleFont]).width)

            // Outer ScrollView horizontal padding (12) + row horizontal padding (20)
            // + status orb & spacing (26) + trailing age & menu button (64) + breathing buffer (12)
            var rowWidth: CGFloat = 12 + 20 + 26 + titleWidth + 30 + 34 + 12

            if session.record.launchSpec.transport.isRemote {
                rowWidth += 14
            }
            if session.isFocused {
                rowWidth += 13
            }
            if paneSlots[session.id] != nil {
                rowWidth += 30
            }
            if session.isLeadSession {
                rowWidth += 40
            }
            if store.watcherFireAt(for: session) != nil {
                rowWidth += 26
            }
            if session.backgroundShellCount > 0 {
                rowWidth += 26
            }

            if let parentage {
                if let workers = parentage.workersByLead[session.id], !workers.isEmpty {
                    let countText = "\(workers.count)" as NSString
                    let digitsWidth = ceil(countText.size(withAttributes: [.font: drawerCountFont]).width)
                    rowWidth += 2 + 10 + 9 + 3 + digitsWidth
                } else if HolyLeadParentage.isWorker(session) {
                    rowWidth += 18
                }
            }

            if rowWidth > widest {
                widest = rowWidth
            }
        }

        return min(HolyWorkspaceLayout.rosterAutoFitMaxWidth, max(HolyWorkspaceLayout.rosterAutoFitMinWidth, widest))
    }
}

enum HolyRosterLayout: String, CaseIterable, Identifiable {
    static let defaultsKey = "holy.workspace.rosterLayout.v1"
    case classic
    case triage
    case focus
    case lead

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .classic: return "Classic"
        case .triage:  return "Triage"
        case .focus:   return "Focus"
        case .lead:    return "Lead"
        }
    }

    var menuTitle: String {
        switch self {
        case .classic: return "By Agent"
        case .triage: return "Triage"
        case .focus: return "Pinned Today"
        case .lead: return "Leads & Workers"
        }
    }

    var symbol: String {
        switch self {
        case .classic: return "person.2"
        case .triage:  return "arrow.up.to.line"
        case .focus:   return "pin"
        case .lead:    return "crown"
        }
    }

    var helpText: String {
        switch self {
        case .classic: return "Grouped by agent, canonical status vocabulary"
        case .triage:  return "Lanes by status: what needs you floats up"
        case .focus:   return "Pinned Today sessions on top, the rest dimmed"
        case .lead:    return "Workers nested under their own Lead, then unassigned and standalone sessions"
        }
    }
}

private enum HolyRosterTriageLane: String, CaseIterable {
    case needsYou
    /// Working claims nobody has confirmed. Its own lane: filing them under
    /// "Needs You" would pose as a request, under "Working" as a fact, and
    /// under "Idle" as a rest.
    case unverified
    case working
    case idle

    init(kind: HolySessionAttentionKind) {
        switch kind {
        case .conflict, .needsUser, .unread:
            self = .needsYou
        case .unverifiedWork:
            self = .unverified
        case .working:
            self = .working
        case .usedToday, .inactive, .sleeping:
            self = .idle
        }
    }

    var title: String {
        switch self {
        case .needsYou: return "Needs You"
        case .unverified: return "No Progress Report"
        case .working:  return "Working"
        case .idle:     return "Idle"
        }
    }

    var accent: Color {
        switch self {
        case .needsYou: return HolyAgentPalette.approvalNeeded
        case .unverified: return HolyAgentPalette.unverifiedWork
        case .working:  return HolyAgentPalette.workingBlue
        case .idle:     return HolyGhosttyTheme.textTertiary
        }
    }
}

struct HolyRosterSortKey: Equatable {
    let primary: String
    let parent: String
    let identity: String
    let displayTitle: String
}

/// Cache only roster identity inputs, never live telemetry or attention.
/// Weak ownership prevents cleared/archived sessions accumulating here.
@MainActor
final class HolyRosterOrderingCache {
    private struct Identity: Equatable {
        let title: String?
        let runtime: HolySessionRuntime
        let displayRuntime: HolySessionRuntime
        let directory: String?
        let repositoryRoot: String?
        let transport: HolySessionTransportSpec
        let tmuxSession: String?
        let tmuxSocket: String?
    }
    private struct Entry {
        weak var session: HolySession?
        let identity: Identity
        let key: HolyRosterSortKey
    }
    private var entries: [UUID: Entry] = [:]
    private(set) var computationCount = 0
    private(set) var orderComputationCount = 0
    private struct OrderInput: Equatable {
        let id: UUID
        let runtime: HolySessionRuntime
        let key: HolyRosterSortKey
    }
    private var lastOrderInput: [OrderInput] = []
    private var orderedIndices: [Int] = []

    func orderedSessions(_ sessions: [HolySession]) -> [HolySession] {
        let input = sessions.map { OrderInput(id: $0.id, runtime: $0.displayRuntime, key: key(for: $0)) }
        if input != lastOrderInput {
            let runtimes = HolySessionRuntime.rosterOrder
            orderedIndices = input.indices.sorted { lhs, rhs in
                let left = input[lhs], right = input[rhs]
                let leftRuntime = runtimes.firstIndex(of: left.runtime) ?? runtimes.count
                let rightRuntime = runtimes.firstIndex(of: right.runtime) ?? runtimes.count
                if leftRuntime != rightRuntime { return leftRuntime < rightRuntime }
                for pair in [(left.key.primary, right.key.primary), (left.key.parent, right.key.parent),
                             (left.key.identity, right.key.identity), (left.key.displayTitle, right.key.displayTitle)] {
                    let comparison = pair.0.localizedStandardCompare(pair.1)
                    if comparison != .orderedSame { return comparison == .orderedAscending }
                }
                return left.id.uuidString < right.id.uuidString
            }
            lastOrderInput = input
            orderComputationCount += 1
        }
        pruneReleasedSessions()
        // Return current objects, even when a viewer was replaced under an ID.
        return orderedIndices.map { sessions[$0] }
    }

    func key(for session: HolySession) -> HolyRosterSortKey {
        let spec = session.record.launchSpec
        let identity = Identity(title: spec.title, runtime: session.runtime,
            displayRuntime: session.displayRuntime, directory: session.workingDirectory,
            repositoryRoot: session.gitSnapshot?.repositoryRoot, transport: spec.transport,
            tmuxSession: spec.tmux?.sessionName, tmuxSocket: spec.tmux?.socketName)
        if let entry = entries[session.id], entry.session === session, entry.identity == identity {
            return entry.key
        }
        let key = HolySessionRosterOrdering.makeSortKey(for: session)
        entries[session.id] = Entry(session: session, identity: identity, key: key)
        computationCount += 1
        return key
    }

    func pruneReleasedSessions() {
        entries = entries.filter { $0.value.session != nil }
    }
}

private struct HolyRosterActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.isPressed ? HolyGhosttyTheme.textPrimary : HolyGhosttyTheme.textSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(configuration.isPressed ? HolyGhosttyTheme.bgSurface : HolyGhosttyTheme.bg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(HolyGhosttyTheme.borderActive, lineWidth: 0.5)
            )
    }
}

private struct HolyRosterZoneBannerView: View {
    let banner: HolyRosterZoneBanner
    let hasPrecedingZone: Bool

    var body: some View {
        VStack(spacing: 0) {
            if hasPrecedingZone {
                Rectangle()
                    .fill(HolyGhosttyTheme.borderActive)
                    .frame(height: 0.5)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 6)
            }

            HStack(spacing: 6) {
                Text(banner.title.uppercased())
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(HolyGhosttyTheme.textSecondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text("\(banner.count)")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HolyGhosttyTheme.textSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(HolyGhosttyTheme.bgElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(HolyGhosttyTheme.borderActive, lineWidth: 0.5)
            )
            .padding(.horizontal, 4)
        }
        .padding(.top, hasPrecedingZone ? 8 : 2)
        .padding(.bottom, 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(banner.title), \(banner.count)")
    }
}

private struct HolyRosterSectionHeader: View {
    let title: String
    let count: Int
    var accent: Color?

    var body: some View {
        HStack(spacing: 6) {
            if let accent {
                Circle()
                    .fill(accent)
                    .frame(width: 5, height: 5)
            }

            Text(title.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(accent ?? HolyGhosttyTheme.textTertiary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Text("\(count)")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(HolyGhosttyTheme.textTertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.top, 5)
        .padding(.bottom, 1)
    }
}

// Secondary header — names the agent for a run of rows inside a status/zone
// section. Indented and quieter than the section header so the two levels
// read as a hierarchy, not as competing labels.
private struct HolyRosterAgentSubheader: View {
    let runtime: HolySessionRuntime
    let count: Int

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "chevron.right")
                .font(.system(size: 6.5, weight: .bold))
                .foregroundStyle(HolyGhosttyTheme.textTertiary.opacity(0.7))

            Text(runtime.displayName)
                .font(.system(size: 8.5, weight: .semibold))
                .textCase(.uppercase)
                .tracking(0.5)
                .foregroundStyle(HolyGhosttyTheme.textTertiary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Text("\(count)")
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .foregroundStyle(HolyGhosttyTheme.textTertiary.opacity(0.7))
        }
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .padding(.top, 3)
        .padding(.bottom, 1)
    }
}

// MARK: - Roster Row

struct HolyRosterRow: View {
    @ObservedObject var session: HolySession
    let primaryTitle: String
    let paneLabel: String?
    let paneSlot: Int?
    let coordination: HolySessionCoordination
    let attention: HolySessionAttentionPresentation
    var watcherFireAt: Date?
    let isSelected: Bool
    var layout: HolyRosterLayout = .classic
    var dimmed: Bool = false
    var compact: Bool = false
    let onSelect: () -> Void
    let onAssignToPane: (Int) -> Void
    let isPaneZoomed: Bool
    let onTogglePaneZoom: () -> Void
    let onRemoveFromSplit: () -> Void
    let onBreakSplit: () -> Void
    let onDuplicate: () -> Void
    let canReattach: Bool
    let onReattach: () -> Void
    let onArchive: () -> Void
    let canKillTmux: Bool
    let onKillTmux: () -> Void
    let commandHeld: Bool
    let pointerInRoster: Bool
    let killPending: Bool
    /// The click that asked for the kill, when a pointer asked for it.
    let onInstantKill: (NSEvent?) -> Void
    let onRename: (String) -> Void
    let onSetNote: (String?) -> Void
    let onSetFocus: (Bool) -> Void
    var onSetLead: (Bool) -> Void = { _ in }
    /// The Leads this worker can move under. Empty hides Assign to Lead.
    var parentLeadChoices: [HolyLeadParentage.Choice] = []
    var onSetParentLead: (String) -> Void = { _ in }
    var canMarkUnread: Bool = false
    var onMarkUnread: () -> Void = {}

    @State private var isRenaming = false
    @State private var renameText = ""
    @State private var isEditingNote = false
    @State private var noteDraft = ""
    @FocusState private var focusedEditField: RosterRowEditField?

    private enum RosterRowEditField: Hashable {
        case rename
        case note
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            // Working must be glanceable across the whole roster, not just the
            // selected row (40466c243 fixed this once already). The 15fps
            // periodic tick keeps N concurrent spinners cheap.
            HolyRosterIndicator(
                attention: attention,
                commandHeld: commandHeld,
                pointerInRoster: pointerInRoster,
                killPending: killPending,
                sessionTitle: primaryTitle,
                onKill: onInstantKill
            )
            .frame(width: 18, height: 18)

            if isRenaming {
                TextField("Session name", text: $renameText, onCommit: commitRename)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .focused($focusedEditField, equals: .rename)
            } else {
                displayLine
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Spacer(minLength: 0)

            if !isRenaming && !isEditingNote {
                watcherEye
                backgroundWorkShell
                ageLabel
            }

            if !compact && !isRenaming && !isEditingNote {
                HolyRowActionMenuButton(actions: rowActionMenuActions)
                    .frame(width: 26, height: 22)
                    .contentShape(Rectangle())
                    .opacity(isSelected ? 1 : 0.65)
                    .help("Session actions")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(rowBackgroundColor)
        )
        .overlay(
            HStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(leadingAccentColor)
                    .frame(width: 3)
                    .padding(.vertical, 5)

                Spacer(minLength: 0)
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(isSelected ? rowOutlineColor.opacity(0.55) : Color.clear, lineWidth: 0.8)
        )
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .opacity(dimmed && !isSelected ? 0.45 : 1)
        .onTapGesture {
            // A Command-click is a kill gesture or nothing; it never switches
            // the session the operator is reading. The live event
            // decides, because the rendered Command state can lag activation.
            guard !HolyRosterCommandClick.isCommandHeld(event: NSApp.currentEvent, rendered: commandHeld) else {
                return
            }
            onSelect()
        }
        .overlay {
            // Opening a row's menu acts on that row without selecting it.
            if !isRenaming && !isEditingNote {
                HolyRowActionContextMenuOverlay(actions: rowActionMenuActions)
            }
        }
    }

    // Plain data, built cheaply on each render. The actual NSMenu is constructed
    // only when the button is clicked (see HolyRowActionMenuButton), so SwiftUI
    // never materializes per-row menu items — which previously froze the main
    // thread by resolving SF Symbol accessibility text for every row's menu on
    // every view-graph update.
    private var rowActionMenuActions: [HolyRowMenuAction] {
        var actions: [HolyRowMenuAction] = [
            .item("Rename") { startRename() },
            .item(session.note == nil ? "Add Session Note..." : "Edit Session Note...") { startNoteEdit() },
        ]

        if session.note != nil {
            actions.append(.item("Clear Session Note") { onSetNote(nil) })
        }

        actions.append(.item(session.isFocused ? "Unpin from Today" : "Pin to Today") {
            onSetFocus(!session.isFocused)
        })

        actions.append(.item(session.isLeadSession ? "Unmark as Lead" : "Mark as Lead") {
            onSetLead(!session.isLeadSession)
        })

        if let assign = HolyRowMenuAction.assignToLead(parentLeadChoices, onSelect: onSetParentLead) {
            actions.append(assign)
        }

        if canMarkUnread {
            actions.append(.item("Mark Unread") { onMarkUnread() })
        }

        actions.append(.separator)
        actions.append(.item("Duplicate") { onDuplicate() })

        actions.append(.separator)
        for slot in 1...HolyPaneLayout.maxSlotCount {
            actions.append(.item("Assign to Pane \(slot)") { onAssignToPane(slot) })
        }

        if paneSlot != nil {
            actions.append(.item(isPaneZoomed ? "Show Linked Split" : "Zoom Pane") { onTogglePaneZoom() })
            actions.append(.item("Remove from Split") { onRemoveFromSplit() })
            actions.append(.item("Break Split") { onBreakSplit() })
        }

        if canReattach {
            actions.append(.separator)
            actions.append(.item("Reattach") { onReattach() })
        }

        if let tmuxSessionName = session.record.launchSpec.tmux?.sessionName?
            .trimmingCharacters(in: .whitespacesAndNewlines), !tmuxSessionName.isEmpty {
            actions.append(.separator)
            actions.append(.item("Copy tmux Session ID") { copyTmuxSessionID(tmuxSessionName) })
        }

        actions.append(.separator)
        actions.append(.item("Detach From Roster") { onArchive() })

        if canKillTmux {
            actions.append(.item("Kill from Roster", isDestructive: true) { onKillTmux() })
        }

        return actions
    }

    @ViewBuilder
    private var statusIconRail: some View {
        if hasStatusIcons {
            HStack(spacing: 4) {
                riskIndicator
            }
            .frame(minWidth: 18, alignment: .trailing)
            .contentShape(Rectangle())
        }
    }

    @ViewBuilder
    private var riskIndicator: some View {
        switch riskState {
        case .overlap:
            rosterIcon(
                "exclamationmark.triangle.fill",
                color: HolyGhosttyTheme.warning.opacity(0.75)
            )
        case .sharedWorktree:
            rosterIcon(
                "link",
                color: HolyGhosttyTheme.warning.opacity(0.65)
            )
        case .sharedBranch:
            rosterIcon(
                "arrow.triangle.branch",
                color: HolyGhosttyTheme.warning.opacity(0.65)
            )
        case .drift:
            rosterIcon(
                "arrow.triangle.2.circlepath",
                color: HolyGhosttyTheme.warning.opacity(0.65)
            )
        case .none:
            EmptyView()
        }
    }

    private func rosterIcon(_ systemName: String, color: Color) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 18, height: 18)
            .contentShape(Rectangle())
    }

    // Runtime grouping owns the agent label; dense rows lead with project context only.
    private var displayLine: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                connectionIndicator

                if session.isFocused {
                    Image(systemName: "star.fill")
                        .font(.system(size: 7.5, weight: .semibold))
                        .foregroundStyle(HolyGhosttyTheme.halo.opacity(isSelected ? 1 : 0.85))
                        .help("Pinned to Today")
                }

                linkageMarker

                leadBadge

                Text(primaryTitle)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundColor(isSelected ? .white : HolyGhosttyTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(primaryTitle)
            }

            if !compact {
                noteLine
            }

            if let paneLabel, !isEditingNote {
                Text(paneLabel)
                    .font(.system(size: 8, weight: .semibold, design: .rounded))
                    .textCase(.uppercase)
                    .foregroundStyle(HolyGhosttyTheme.halo.opacity(isSelected ? 0.95 : 0.72))
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var linkageMarker: some View {
        if let paneSlot {
            HStack(spacing: 2) {
                Image(systemName: "link")
                    .font(.system(size: 7, weight: .bold))

                Text("\(paneSlot)")
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }
            .foregroundStyle(HolyGhosttyTheme.halo.opacity(isSelected ? 1 : 0.82))
            .padding(.horizontal, 4)
            .frame(height: 13)
            .background(
                Capsule(style: .continuous)
                    .fill(HolyGhosttyTheme.halo.opacity(isSelected ? 0.18 : 0.1))
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(HolyGhosttyTheme.halo.opacity(isSelected ? 0.38 : 0.24), lineWidth: 0.5)
            )
            .help("Linked split pane \(paneSlot)")
        }
    }

    @ViewBuilder
    private var leadBadge: some View {
        if session.isLeadSession {
            Text("LEAD")
                .font(.system(size: 8, weight: .bold, design: .rounded))
                .foregroundStyle(HolyGhosttyTheme.leadAccent.opacity(isSelected ? 1 : 0.94))
                .padding(.horizontal, 4.5)
                .frame(height: 13)
                .background(
                    Capsule(style: .continuous)
                        .fill(HolyGhosttyTheme.leadAccent.opacity(isSelected ? 0.22 : 0.13))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(HolyGhosttyTheme.leadAccent.opacity(isSelected ? 0.50 : 0.34), lineWidth: 0.5)
                )
                .help("Lead / Orchestrator session")
        }
    }

    @ViewBuilder
    private var noteLine: some View {
        let accent = session.isLeadSession ? HolyGhosttyTheme.leadAccent : HolyGhosttyTheme.noteAccent
        if isEditingNote {
            HStack(spacing: 5) {
                Capsule(style: .continuous)
                    .fill(accent.opacity(isSelected ? 0.85 : 0.64))
                    .frame(width: 3, height: 11)

                TextField("Session note", text: $noteDraft, onCommit: commitNote)
                    .textFieldStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(accent)
                    .focused($focusedEditField, equals: .note)
            }
            .padding(.leading, session.record.launchSpec.transport.isRemote ? 14 : 0)
        } else if let note = session.note {
            HStack(spacing: 5) {
                Capsule(style: .continuous)
                    .fill(accent.opacity(isSelected ? 0.88 : 0.68))
                    .frame(width: 3, height: 11)

                Text(note)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(accent.opacity(isSelected ? 0.98 : 0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.leading, session.record.launchSpec.transport.isRemote ? 14 : 0)
        }
    }

    @ViewBuilder
    private var connectionIndicator: some View {
        if session.record.launchSpec.transport.isRemote {
            Image(systemName: "network")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(connectionColor)
                .frame(width: 10, height: 10)
                .opacity(isSelected ? 0.9 : 0.62)
                .help(connectionHelpText)
        }
    }

    private var connectionColor: Color {
        session.record.launchSpec.transport.isRemote
            ? HolyGhosttyTheme.halo
            : HolyGhosttyTheme.textTertiary
    }

    private var connectionHelpText: String {
        if session.record.launchSpec.transport.isRemote {
            return "SSH: \(session.record.launchSpec.transport.destinationDisplayName)"
        }

        return "Local: This Mac"
    }

    private func startRename() {
        renameText = session.title
        isEditingNote = false
        isRenaming = true
        focusEditField(.rename)
    }

    private func commitRename() {
        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            onRename(trimmed)
        }
        isRenaming = false
        focusedEditField = nil
    }

    private func startNoteEdit() {
        noteDraft = session.note ?? ""
        isRenaming = false
        isEditingNote = true
        focusEditField(.note)
    }

    private func commitNote() {
        onSetNote(noteDraft.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty)
        isEditingNote = false
        focusedEditField = nil
    }

    private func copyTmuxSessionID(_ tmuxSessionName: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(tmuxSessionName, forType: .string)
    }

    private func focusEditField(_ field: RosterRowEditField) {
        focusedEditField = nil
        DispatchQueue.main.async {
            focusedEditField = field
        }
    }

    private var activityColor: Color {
        attention.kind.holyColor
    }

    private var rowOutlineColor: Color {
        activityColor
    }

    // Pinned ("Today") sessions carry a quiet warm wash so they stand out
    // from the roster without shouting; Lead sessions carry a distinct teal-mint
    // wash and leading bar so the orchestrator is unmistakable at a glance.
    private var rowBackgroundColor: Color {
        if isSelected {
            return (session.isLeadSession ? HolyGhosttyTheme.leadAccent : HolyGhosttyTheme.halo).opacity(0.16)
        }
        if session.isLeadSession { return HolyGhosttyTheme.leadAccent.opacity(0.07) }
        if paneSlot != nil { return HolyGhosttyTheme.halo.opacity(0.035) }
        if session.isFocused { return HolyGhosttyTheme.halo.opacity(0.06) }
        return .clear
    }

    private var leadingAccentColor: Color {
        if isSelected {
            return session.isLeadSession ? HolyGhosttyTheme.leadAccent : HolyGhosttyTheme.halo
        }
        if session.isLeadSession { return HolyGhosttyTheme.leadAccent.opacity(0.75) }
        if paneSlot != nil { return HolyGhosttyTheme.halo.opacity(0.68) }
        if session.isFocused { return HolyGhosttyTheme.halo.opacity(0.5) }
        return .clear
    }

    // Age follows the host-derived attention axis. Local surface attachment
    // and cache creation must not make a historical session look freshly used.
    private func ageLabelText(asOf now: Date) -> String? {
        let isConflict = attention.kind == .conflict
        guard let anchor = attention.becameAvailableAt else { return nil }
        let seconds = max(0, now.timeIntervalSince(anchor))
        if isConflict, seconds < 60 { return "<1m" }
        if isConflict, seconds < 3_600 { return "\(max(1, Int(seconds / 60)))m" }
        guard seconds >= 3600 else { return nil }
        let hours = Int(seconds / 3600)
        if hours < 24 { return "\(hours)h" }
        return "\(hours / 24)d"
    }

    // The watcher eye: a static mark, never a throbber, for a
    // session watching something on its own — an armed /loop wakeup or live
    // background shells reported by the runtime's own footer chrome. Motion
    // stays reserved for burning compute; a promise to wake is not burning.
    private static let watcherGrace: TimeInterval = 10 * 60

    private static let watcherTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    /// Armed-wakeup glyph only. Background shells/terminals moved to their
    /// own seashell mark (`backgroundWorkShell`) so an armed loop can no
    /// longer hide the fact that background work is burning.
    @ViewBuilder
    private var watcherEye: some View {
        if let watcherFireAt {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                // The grace window covers the stretch between a wakeup firing
                // and the loop's next turn rescheduling it; a loop that truly
                // died stops earning the eye once the grace lapses.
                if context.date < watcherFireAt.addingTimeInterval(Self.watcherGrace) {
                    trailingMark("eye.fill", help: watcherHelpText(asOf: context.date))
                        .accessibilityLabel("Watching")
                }
            }
        }
    }

    /// A literal seashell for live background shells (Claude) or background
    /// terminals (Codex). Renders beside the eye, never instead of it.
    @ViewBuilder
    private var backgroundWorkShell: some View {
        if session.backgroundShellCount > 0 {
            trailingMark("fossil.shell.fill", help: backgroundShellHelpText)
                .accessibilityLabel("Background work")
        }
    }

    /// Attention glyphs must remain legible at their rendered size and opacity.
    private func trailingMark(_ systemName: String, help: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(HolyGhosttyTheme.textPrimary)
            .opacity(isSelected ? 1.0 : 0.85)
            .help(help)
    }

    private var backgroundShellHelpText: String {
        let count = session.backgroundShellCount
        let noun = session.runtime == .codex ? "background terminal" : "background shell"
        return count == 1
            ? "1 \(noun) running"
            : "\(count) \(noun)s running"
    }

    private func watcherHelpText(asOf now: Date) -> String {
        guard let watcherFireAt else { return "Watching" }
        if watcherFireAt > now {
            let minutes = max(1, Int((watcherFireAt.timeIntervalSince(now) / 60).rounded(.up)))
            return "Watching: next wakeup at \(Self.watcherTimeFormatter.string(from: watcherFireAt)) (in \(minutes)m)"
        }
        return "Watching: wakeup fired, awaiting reschedule"
    }

    @ViewBuilder
    private var ageLabel: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            if let text = ageLabelText(asOf: context.date) {
                Text(text)
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
                    .opacity(isSelected ? 0.95 : 0.7)
                    .help(
                        attention.kind == .conflict
                            ? "Agent state conflict began \(text) ago"
                            : "Last activity \(text) ago"
                    )
            }
        }
    }

    private var displayActivityState: HolySessionAttentionKind {
        attention.kind
    }

    private var riskState: HolyRosterRiskState {
        if !coordination.overlappingFiles.isEmpty {
            return .overlap
        }

        if !coordination.sharedWorktreeSessionIDs.isEmpty {
            return .sharedWorktree
        }

        if coordination.hasSharedBranch {
            return .sharedBranch
        }

        if session.hasBranchOwnershipDrift {
            return .drift
        }

        return .none
    }

    private var hasStatusIcons: Bool {
        riskState != .none
    }

    private var phaseColor: Color {
        switch session.phase {
        case .active:    return HolyGhosttyTheme.textTertiary
        case .working:   return HolyAgentPalette.workingBlue
        case .waitingInput: return attention.kind.holyColor
        case .completed: return HolyAgentPalette.done
        case .failed:    return HolyGhosttyTheme.danger
        }
    }
}

private enum HolyRosterRiskState {
    case none
    case sharedWorktree
    case sharedBranch
    case drift
    case overlap
}

enum HolyAgentPalette {
    static let workingBlue = Color(red: 0.25, green: 0.72, blue: 1.0)
    static let workingViolet = Color(red: 0.68, green: 0.44, blue: 1.0)
    static let workingMint = Color(red: 0.25, green: 0.92, blue: 0.70)
    static let workingGold = Color(red: 1.0, green: 0.78, blue: 0.30)
    static let swarmCyan = Color(red: 0.18, green: 0.88, blue: 1.0)
    static let swarmPink = Color(red: 1.0, green: 0.35, blue: 0.78)
    static let swarmGold = Color(red: 1.0, green: 0.84, blue: 0.28)
    static let done = Color(red: 0.42, green: 0.47, blue: 0.52)
    static let stalled = Color(red: 1.0, green: 0.47, blue: 0.22)
    // A working claim nobody has confirmed. Violet is the one hue no other
    // roster state owns: not the gold and orange of a request, not the blue
    // of live or recent work, not the green of a reply, not the grey of age.
    static let unverifiedWork = Color(red: 0.74, green: 0.62, blue: 0.98)
    static let waitingReply = Color(red: 0.30, green: 0.76, blue: 1.0)
    // Unread must be a live hue, never achromatic: white/grey is the aging
    // family's vocabulary, and "new reply" is the freshest state on the board.
    // Green is otherwise unclaimed in the roster (blue=recent, gold/orange=
    // needs-you, red=danger, grey=old) and reads as "ready for you".
    static let unreadGreen = Color(red: 0.20, green: 0.90, blue: 0.55)
    static let sleepingReply = Color(red: 0.44, green: 0.55, blue: 0.66)
    static let dormantReply = Color(red: 0.58, green: 0.54, blue: 0.48)
    static let approvalNeeded = Color(red: 1.0, green: 0.58, blue: 0.22)
    static let freshWait = Color(red: 0.12, green: 0.86, blue: 1.0)
    static let planningQuestion = Color(red: 1.0, green: 0.78, blue: 0.30)
    static let warmWait = Color(red: 0.43, green: 0.82, blue: 0.52)
    static let agingWait = Color(red: 0.98, green: 0.70, blue: 0.24)
    static let oldWait = Color(red: 0.98, green: 0.43, blue: 0.22)
    static let staleWait = Color(red: 1.0, green: 0.24, blue: 0.56)
}

extension HolySessionAttentionKind {
    var holyColor: Color {
        switch self {
        case .conflict:
            return HolyGhosttyTheme.danger
        case .working:
            return HolyAgentPalette.workingBlue
        case .unverifiedWork:
            return HolyAgentPalette.unverifiedWork
        case .needsUser:
            return HolyAgentPalette.approvalNeeded
        case .unread:
            return HolyAgentPalette.unreadGreen
        case .usedToday:
            return HolyAgentPalette.waitingReply
        case .inactive, .sleeping:
            return HolyGhosttyTheme.textTertiary
        }
    }
}

enum HolyWaitingFreshness {
    case justFinished
    case fresh
    case waiting
    case aging
    case stale

    init(age: TimeInterval) {
        switch age {
        case ..<300:
            self = .justFinished
        case ..<1_800:
            self = .fresh
        case ..<7_200:
            self = .waiting
        case ..<86_400:
            self = .aging
        default:
            self = .stale
        }
    }

    var color: Color {
        switch self {
        case .justFinished: return HolyAgentPalette.freshWait
        case .fresh:        return HolyAgentPalette.warmWait
        case .waiting:      return HolyAgentPalette.agingWait
        case .aging:        return HolyAgentPalette.oldWait
        case .stale:        return HolyAgentPalette.staleWait
        }
    }

    var label: String {
        switch self {
        case .justFinished: return "Just finished"
        case .fresh:        return "Fresh handoff"
        case .waiting:      return "Waiting on you"
        case .aging:        return "Aging handoff"
        case .stale:        return "Stale handoff"
        }
    }
}

enum HolyRowMenuAction {
    case item(String, isDestructive: Bool = false, isChecked: Bool = false, action: () -> Void)
    case submenu(String, [HolyRowMenuAction])
    case separator

    /// Nil when there is no Lead to assign a worker to.
    static func assignToLead(
        _ choices: [HolyLeadParentage.Choice], onSelect: @escaping (String) -> Void
    ) -> Self? {
        guard !choices.isEmpty else { return nil }
        return .submenu("Assign to Lead", choices.map { choice in
            .item(choice.title, isChecked: choice.isCurrent) { onSelect(choice.token) }
        } + [
            .separator,
            .item("Unassigned", isChecked: !choices.contains(where: \.isCurrent)) {
                onSelect(HolyLeadParentage.unassignedToken)
            },
        ])
    }
}

class HolyRowActionMenuCoordinator: NSObject {
    var actions: [HolyRowMenuAction]

    init(actions: [HolyRowMenuAction]) {
        self.actions = actions
    }

    func makeMenu() -> NSMenu { makeMenu(actions) }

    private func makeMenu(_ actions: [HolyRowMenuAction]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for action in actions {
            switch action {
            case .separator:
                menu.addItem(.separator())
            case let .submenu(title, children):
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.submenu = makeMenu(children)
                menu.addItem(item)
            case let .item(title, isDestructive, isChecked, handler):
                let item = NSMenuItem(
                    title: title,
                    action: #selector(invoke(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = HolyRowMenuHandler(handler)
                item.state = isChecked ? .on : .off
                if isDestructive {
                    item.attributedTitle = NSAttributedString(
                        string: title,
                        attributes: [.foregroundColor: NSColor.systemRed]
                    )
                }
                menu.addItem(item)
            }
        }
        return menu
    }

    @objc private func invoke(_ sender: NSMenuItem) {
        (sender.representedObject as? HolyRowMenuHandler)?.handler()
    }
}

private final class HolyRowMenuHandler {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
}

/// A roster-row "more actions" button that builds its NSMenu lazily, only when
/// clicked. Using a SwiftUI Menu per row froze the main thread: SwiftUI eagerly
/// materializes every row's menu items during view-graph updates and resolves
/// SF Symbol accessibility text via CFBundle string lookups for each one, so
/// scrolling a large roster spent ~90% of the main thread in
/// AppKitPopUpAdaptor/AXSwiftUIDescriptionForSymbolName. An AppKit NSButton +
/// on-demand NSMenu constructs nothing until the user clicks, and pops up the
/// native menu reliably on the first click.
private struct HolyRowActionMenuButton: NSViewRepresentable {
    let actions: [HolyRowMenuAction]

    func makeCoordinator() -> Coordinator {
        Coordinator(actions: actions)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton()
        button.bezelStyle = .inline
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = NSImage(
            systemSymbolName: "ellipsis",
            accessibilityDescription: "Session actions"
        )
        button.imageScaling = .scaleNone
        button.alignment = .center
        button.contentTintColor = NSColor.tertiaryLabelColor
        button.setButtonType(.momentaryChange)
        button.target = context.coordinator
        button.action = #selector(Coordinator.present(_:))
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentHuggingPriority(.defaultLow, for: .vertical)
        return button
    }

    func updateNSView(_ nsView: NSButton, context: Context) {
        // Only swap the (cheap) action list. No menu is built here.
        context.coordinator.actions = actions
    }

    final class Coordinator: HolyRowActionMenuCoordinator {
        @objc func present(_ sender: NSButton) {
            let origin = NSPoint(x: 0, y: sender.bounds.height + 4)
            makeMenu().popUp(positioning: nil, at: origin, in: sender)
        }
    }
}

private struct HolyRowActionContextMenuOverlay: NSViewRepresentable {
    let actions: [HolyRowMenuAction]

    func makeCoordinator() -> Coordinator {
        Coordinator(actions: actions)
    }

    func makeNSView(context: Context) -> HolyRowContextMenuView {
        let view = HolyRowContextMenuView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: HolyRowContextMenuView, context: Context) {
        context.coordinator.actions = actions
        nsView.coordinator = context.coordinator
    }

    final class Coordinator: HolyRowActionMenuCoordinator {
        func menuForContextClick() -> NSMenu {
            makeMenu()
        }
    }

    final class HolyRowContextMenuView: NSView {
        weak var coordinator: Coordinator?

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard bounds.contains(point),
                  let event = window?.currentEvent ?? NSApp.currentEvent,
                  Self.isContextMenuEvent(event) else {
                return nil
            }

            return self
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard Self.isContextMenuEvent(event) else {
                return nil
            }

            return coordinator?.menuForContextClick()
        }

        private static func isContextMenuEvent(_ event: NSEvent) -> Bool {
            switch event.type {
            case .rightMouseDown:
                return true
            case .leftMouseDown:
                return event.modifierFlags.contains(.control)
            default:
                return false
            }
        }
    }
}

/// Keeps the orb's existing 18-point slot. AppKit owns the click so the
/// enclosing SwiftUI row gesture cannot select the victim first, and the
/// Command-click target is wider than the glyph: a click that
/// misses the X by a few points kills instead of selecting.
struct HolyRosterIndicator: View {
    /// The handoff's forgiving target: the leading zone around the orb,
    /// inside the row's own padding so it never reaches the title.
    static let commandKillTargetSide: CGFloat = 26

    let attention: HolySessionAttentionPresentation
    let commandHeld: Bool
    let pointerInRoster: Bool
    let killPending: Bool
    let sessionTitle: String
    let onKill: (NSEvent?) -> Void

    var body: some View {
        Group {
            if commandHeld && pointerInRoster {
                HolyRosterKillButton(isEnabled: !killPending, sessionTitle: sessionTitle, onKill: onKill)
            } else {
                HolyAgentStatusOrb(
                    state: attention.kind,
                    isAnimated: true,
                    needsUserSymbolName: attention.symbolName
                )
                .help(attention.helpText)
            }
        }
        .frame(width: 18, height: 18)
        .overlay {
            // Present whether or not the X is drawn: the live click, not the
            // rendered Command state, decides (see HolyRosterCommandKillZoneView).
            HolyRosterCommandKillZone(isEnabled: !killPending, onKill: onKill)
                .frame(width: Self.commandKillTargetSide, height: Self.commandKillTargetSide)
        }
        .transaction { $0.animation = nil }
    }
}

/// Whether a roster click carries Command. The click's own flags are the
/// truth; the rendered state only answers when no pointer event is at hand.
enum HolyRosterCommandClick {
    static func isCommandHeld(event: NSEvent?, rendered: Bool) -> Bool {
        guard let event, isPointerEvent(event) else { return rendered }
        return event.modifierFlags.contains(.command)
    }

    /// A left-button press with Command and without Control (Control-click is
    /// the context menu).
    static func isKillClick(_ event: NSEvent) -> Bool {
        event.type == .leftMouseDown
            && event.modifierFlags.contains(.command)
            && !event.modifierFlags.contains(.control)
    }

    private static func isPointerEvent(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
             .otherMouseDown, .otherMouseUp, .leftMouseDragged, .mouseMoved:
            return true
        default:
            return false
        }
    }
}

/// Where and when a pointer kill landed, in the click's own window and clock.
struct HolyRosterKillClick: Equatable {
    /// A 220 ms collapse guard absorbs the second press of a double-click while allowing a
    /// deliberate subsequent kill at the same position.
    static let collapseCooldown: TimeInterval = 0.22
    /// Hand drift between two presses of one gesture. Moving to another row
    /// always travels farther: a row is at least 26 points tall.
    static let samePointTolerance: CGFloat = 4

    let windowNumber: Int
    let locationInWindow: CGPoint
    let timestamp: TimeInterval

    init(windowNumber: Int, locationInWindow: CGPoint, timestamp: TimeInterval) {
        self.windowNumber = windowNumber
        self.locationInWindow = locationInWindow
        self.timestamp = timestamp
    }

    init(event: NSEvent) {
        self.init(windowNumber: event.windowNumber, locationInWindow: event.locationInWindow, timestamp: event.timestamp)
    }

    /// True when this click is the earlier kill's gesture again: same window,
    /// the same point, inside the cooldown.
    func repeatsCollapsedKill(_ earlier: Self) -> Bool {
        let elapsed = timestamp - earlier.timestamp
        let drift = hypot(
            locationInWindow.x - earlier.locationInWindow.x,
            locationInWindow.y - earlier.locationInWindow.y
        )
        return windowNumber == earlier.windowNumber
            && elapsed >= 0 && elapsed < Self.collapseCooldown
            && drift <= Self.samePointTolerance
    }
}

private struct HolyRosterCommandKillZone: NSViewRepresentable {
    let isEnabled: Bool
    let onKill: (NSEvent?) -> Void

    func makeNSView(context: Context) -> HolyRosterCommandKillZoneView {
        HolyRosterCommandKillZoneView()
    }

    func updateNSView(_ zone: HolyRosterCommandKillZoneView, context: Context) {
        zone.isEnabled = isEnabled
        zone.onKill = onKill
    }
}

/// Transparent to everything except a Command left-click inside it, which it
/// keeps from the row's select gesture and turns into the kill.
final class HolyRosterCommandKillZoneView: NSView {
    var isEnabled = true
    var onKill: (NSEvent?) -> Void = { _ in }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = window?.currentEvent ?? NSApp.currentEvent else { return nil }
        return claims(point, event: event) ? self : nil
    }

    /// `point` is in the superview's coordinates, as `hitTest(_:)` receives it.
    func claims(_ point: NSPoint, event: NSEvent) -> Bool {
        let local = superview.map { convert(point, from: $0) } ?? point
        return isEnabled && bounds.contains(local) && HolyRosterCommandClick.isKillClick(event)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, HolyRosterCommandClick.isKillClick(event) else { return }
        onKill(event)
    }
}

private struct HolyRosterKillButton: NSViewRepresentable {
    let isEnabled: Bool
    let sessionTitle: String
    let onKill: (NSEvent?) -> Void

    func makeNSView(context: Context) -> HolyRosterKillButtonView {
        HolyRosterKillButtonView()
    }

    func updateNSView(_ button: HolyRosterKillButtonView, context: Context) {
        button.isEnabled = isEnabled
        button.onKill = onKill
        button.toolTip = isEnabled ? "Kill \(sessionTitle) immediately (⌘ held)" : "Killing \(sessionTitle)…"
        button.setAccessibilityLabel("Kill \(sessionTitle)")
    }
}

final class HolyRosterKillButtonView: NSButton {
    var onKill: (NSEvent?) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Kill session")
        contentTintColor = .systemRed
        setButtonType(.momentaryChange)
        target = self
        action = #selector(killFromAccessibility)
        setAccessibilityIdentifier("holy-roster-instant-kill")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { false }

    override func mouseDown(with event: NSEvent) {
        // Check the actual event as well as the rendered state: a release can
        // arrive before SwiftUI removes this view. Never fall through to select.
        guard isEnabled, event.type == .leftMouseDown, event.modifierFlags.contains(.command) else { return }
        onKill(event)
    }

    @objc private func killFromAccessibility() {
        guard isEnabled, NSEvent.modifierFlags.contains(.command) else { return }
        onKill(nil)
    }
}

private struct HolyAgentStatusOrb: View {
    let state: HolySessionAttentionKind
    var isAnimated = true
    /// The bubble face for `.needsUser`, from the attention presentation:
    /// questionmark when the agent has questions, exclamationmark when a
    /// turn failed. The kind alone cannot tell those apart.
    var needsUserSymbolName = "questionmark.bubble.fill"

    var body: some View {
        switch state {
        case .conflict:
            HolyAgentStaticOrb(
                color: HolyGhosttyTheme.danger,
                symbol: "exclamationmark.triangle.fill",
                opacity: 1
            )
        case .working:
            if isAnimated {
                HolyAgentWorkingSpinner(size: 13, lineWidth: 2)
                    .frame(width: 13, height: 13)
            } else {
                HolyAgentStaticOrb(color: HolyAgentPalette.workingBlue, symbol: nil, opacity: 0.85)
            }
        case .unverifiedWork:
            HolyAgentUnverifiedWorkOrb()
                .frame(width: 13, height: 13)
        case .needsUser:
            HolyAgentPlanningQuestionOrb(symbolName: needsUserSymbolName)
                .frame(width: 15, height: 15)
        case .unread:
            // Glow separates unread green from used-today blue at 9px: a
            // tight bright halo plus a wider soft bloom, static (motion stays
            // reserved for working states).
            HolyAgentStaticOrb(color: HolyAgentPalette.unreadGreen, symbol: nil, opacity: 1)
                .shadow(color: HolyAgentPalette.unreadGreen.opacity(0.85), radius: 2.5)
                .shadow(color: HolyAgentPalette.unreadGreen.opacity(0.45), radius: 6)
        case .usedToday:
            HolyAgentStaticOrb(color: HolyAgentPalette.waitingReply, symbol: nil, opacity: 0.95)
        case .inactive:
            HolyAgentStaticOrb(color: HolyGhosttyTheme.textTertiary, symbol: nil, opacity: 0.52)
        case .sleeping:
            HolyAgentSleepingOrb()
        }
    }
}

private struct HolyAgentSleepingOrb: View {
    var body: some View {
        ZStack(alignment: .topTrailing) {
            HolyAgentStaticOrb(
                color: HolyGhosttyTheme.textTertiary,
                symbol: nil,
                opacity: 0.38
            )
            Text("z")
                .font(.system(size: 7, weight: .bold, design: .rounded))
                .foregroundStyle(HolyGhosttyTheme.textTertiary)
                .offset(x: 3, y: -4)
        }
        .frame(width: 16, height: 16)
        .accessibilityLabel("Sleeping")
    }
}

/// A working claim nobody has confirmed: the spinner's ring, broken into
/// dashes and still. Motion stays reserved for work Holy can vouch for, and
/// the bubble for a real request, so this shape belongs to neither.
private struct HolyAgentUnverifiedWorkOrb: View {
    /// Eight even dashes around the ring: the stroke's centre line is a
    /// circle of `diameter`, so each dash-and-gap pair is an eighth of its
    /// circumference.
    private static let diameter: CGFloat = 11
    private static let lineWidth: CGFloat = 1.8
    private static let dashCount: CGFloat = 8
    private static var period: CGFloat { .pi * diameter / dashCount }

    var body: some View {
        Circle()
            .stroke(
                HolyAgentPalette.unverifiedWork,
                style: StrokeStyle(
                    lineWidth: Self.lineWidth,
                    lineCap: .butt,
                    dash: [Self.period * 0.56, Self.period * 0.44]
                )
            )
            .frame(width: Self.diameter, height: Self.diameter)
            .accessibilityLabel(HolySessionIndicatorPolicy.unverifiedWorkTitle)
    }
}

private struct HolyAgentPlanningQuestionOrb: View {
    var symbolName = "questionmark.bubble.fill"

    var body: some View {
        ZStack {
            Circle()
                .fill(HolyAgentPalette.planningQuestion.opacity(0.18))
                .frame(width: 14, height: 14)

            Image(systemName: symbolName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(HolyAgentPalette.planningQuestion)
        }
    }
}

private struct HolyAgentSwarmSpinner: View {
    private static let refreshInterval: TimeInterval = 1.0 / 15.0

    let size: CGFloat

    var body: some View {
        TimelineView(.periodic(from: .now, by: Self.refreshInterval)) { context in
            let cycle = context.date.timeIntervalSinceReferenceDate
                .truncatingRemainder(dividingBy: 1.35) / 1.35
            let colors = [
                HolyAgentPalette.swarmCyan,
                HolyAgentPalette.swarmPink,
                HolyAgentPalette.swarmGold,
            ]

            ZStack {
                Circle()
                    .stroke(HolyAgentPalette.swarmGold.opacity(0.18), lineWidth: 1.2)
                    .frame(width: size - 2, height: size - 2)

                ForEach(0..<3, id: \.self) { index in
                    let radians = (cycle * 2 * Double.pi) + (Double(index) * 2 * Double.pi / 3)
                    Circle()
                        .fill(colors[index])
                        .frame(width: 3.5, height: 3.5)
                        .shadow(color: colors[index].opacity(0.65), radius: 2.5)
                        .offset(
                            x: CGFloat(cos(radians)) * (size * 0.36),
                            y: CGFloat(sin(radians)) * (size * 0.36)
                        )
                }

                Image(systemName: "sparkles")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(HolyAgentPalette.swarmGold)
            }
            .frame(width: size, height: size)
        }
    }
}

private struct HolyAgentWorkingSpinner: View {
    private static let refreshInterval: TimeInterval = 1.0 / 15.0

    let size: CGFloat
    let lineWidth: CGFloat

    var body: some View {
        TimelineView(.periodic(from: .now, by: Self.refreshInterval)) { context in
            let cycle = context.date.timeIntervalSinceReferenceDate
                .truncatingRemainder(dividingBy: 1.15) / 1.15

            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.10), lineWidth: lineWidth)

                Circle()
                    .trim(from: 0.08, to: 0.82)
                    .stroke(
                        AngularGradient(
                            colors: [
                                HolyAgentPalette.workingBlue,
                                HolyAgentPalette.workingViolet,
                                HolyAgentPalette.workingMint,
                                HolyAgentPalette.workingGold,
                                HolyAgentPalette.workingBlue
                            ],
                            center: .center
                        ),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(cycle * 360))

                Circle()
                    .fill(HolyAgentPalette.workingBlue.opacity(0.30))
                    .frame(width: max(3, size * 0.28), height: max(3, size * 0.28))
            }
            .frame(width: size, height: size)
        }
    }
}

private struct HolyAgentWaitingOrb: View {
    private static let freshnessDuration: TimeInterval = 10 * 60
    private static let refreshInterval: TimeInterval = 1

    let becameAvailableAt: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: Self.refreshInterval)) { context in
            let remaining = freshnessRemaining(at: context.date)

            ZStack {
                if remaining > 0 {
                    Circle()
                        .stroke(HolyAgentPalette.waitingReply.opacity(0.18), lineWidth: 1.3)
                        .frame(width: 16, height: 16)

                    Circle()
                        .trim(from: 0, to: remaining)
                        .stroke(
                            HolyAgentPalette.waitingReply.opacity(0.88),
                            style: StrokeStyle(lineWidth: 1.45, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .frame(width: 16, height: 16)
                }

                Circle()
                    .fill(HolyAgentPalette.waitingReply.opacity(0.18))
                    .frame(width: 13.5, height: 13.5)

                Image(systemName: "arrowshape.turn.up.left.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HolyAgentPalette.waitingReply)
                    .frame(width: 13.5, height: 13.5)
            }
            .frame(width: 16, height: 16)
        }
    }

    private func freshnessRemaining(at date: Date) -> CGFloat {
        guard let becameAvailableAt else { return 0 }
        let age = max(0, date.timeIntervalSince(becameAvailableAt))
        guard age < Self.freshnessDuration else { return 0 }
        return CGFloat(max(0, min(1, 1 - (age / Self.freshnessDuration))))
    }
}

private struct HolyAgentSymbolOrb: View {
    let systemName: String
    let color: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.18))
                .frame(width: 14, height: 14)

            Image(systemName: systemName)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 14, height: 14)
        }
    }
}

private struct HolyAgentStaticOrb: View {
    let color: Color
    let symbol: String?
    var opacity: Double = 1

    var body: some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.18 * opacity))
                .frame(width: 13, height: 13)

            Circle()
                .fill(color.opacity(opacity))
                .frame(width: 7, height: 7)

            if let symbol {
                Text(symbol)
                    .font(.system(size: 6, weight: .bold, design: .rounded))
                    .foregroundStyle(.black.opacity(0.70))
            }
        }
    }
}

private extension String {
    var holyRosterTrimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

/// A compact menu bookends the pane layout control across the session count.
struct HolyRosterLayoutSwitcher: View {
    @AppStorage(HolyRosterLayout.defaultsKey) private var rosterLayoutRaw = HolyRosterLayout.classic.rawValue

    private var layout: HolyRosterLayout {
        HolyRosterLayout(rawValue: rosterLayoutRaw) ?? .classic
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(HolyGhosttyTheme.textSecondary)
            Image(systemName: "chevron.down")
                .font(.system(size: 7.5, weight: .bold))
                .foregroundStyle(HolyGhosttyTheme.textTertiary)
        }
        .frame(width: 40, height: 24)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(HolyGhosttyTheme.bg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(HolyGhosttyTheme.borderActive, lineWidth: 0.5)
        )
        .accessibilityHidden(true)
        .overlay(HolyRosterLayoutMenuButton(layout: layout))
    }

    @MainActor
    static func makeRosterLayoutMenu(defaults: UserDefaults = .standard) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let layout = HolyRosterLayout(rawValue: defaults.string(forKey: HolyRosterLayout.defaultsKey) ?? "") ?? .classic
        for option in HolyRosterLayout.allCases {
            let item = HolyBlockMenuItem(title: option.menuTitle) {
                defaults.set(option.rawValue, forKey: HolyRosterLayout.defaultsKey)
            }
            item.image = nil
            item.state = layout == option ? .on : .off
            item.toolTip = option.helpText
            menu.addItem(item)
        }
        return menu
    }
}

/// The native button creates a fresh menu from the persisted choice on click.
private struct HolyRosterLayoutMenuButton: NSViewRepresentable {
    let layout: HolyRosterLayout

    func makeNSView(context: Context) -> RosterButton {
        let button = RosterButton()
        button.title = ""
        button.isBordered = false
        button.setButtonType(.momentaryChange)
        button.target = button
        button.action = #selector(RosterButton.presentMenu(_:))
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentHuggingPriority(.defaultLow, for: .vertical)
        return button
    }

    func updateNSView(_ button: RosterButton, context: Context) {
        button.setAccessibilityLabel("Roster layout: \(layout.menuTitle)")
        button.toolTip = "Change roster layout"
    }

    final class RosterButton: NSButton {
        @objc func presentMenu(_ sender: Any?) {
            let menu = HolyRosterLayoutSwitcher.makeRosterLayoutMenu()
            let top = isFlipped ? -menu.size.height - 4 : bounds.height + menu.size.height + 4
            menu.popUp(positioning: nil, at: NSPoint(x: bounds.width - menu.size.width, y: top), in: self)
        }
    }
}

/// The inbox as a named roster action, with the tray's live badge and its
/// open state; observes the engine so the count moves on its own.
struct HolyInboxRosterButton: View {
    @ObservedObject var store: HolyWorkspaceStore
    @ObservedObject var engine: HolyInboxEngine

    var body: some View {
        let isOpen = store.rightPanelSelection == .inbox
        Button {
            store.toggleInboxPanel()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "tray")
                    .font(.system(size: 10, weight: .medium))
                    .symbolVariant(isOpen ? .fill : .none)
                Text("Inbox")
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                if let badge = HolyInboxBadge.label(for: engine.badgeCount) {
                    Text(badge)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(HolyGhosttyTheme.bg)
                        .padding(.horizontal, 4)
                        .frame(height: 13)
                        .background(Capsule(style: .continuous).fill(HolyGhosttyTheme.halo))
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(HolyRosterActionButtonStyle())
        .foregroundStyle(isOpen ? HolyGhosttyTheme.halo : HolyGhosttyTheme.textSecondary)
        .help("GitHub attention (⌘I)")
    }
}

final class HolyNewPullDownNSButton: NSButton {
    weak var store: HolyWorkspaceStore?

    @MainActor
    func buildPullDownMenu() -> NSMenu? {
        guard let store else { return nil }
        return HolySessionMenuBuilder.makeNewPullDownMenu(from: store)
    }

    @objc func presentPullDownMenu(_ sender: Any?) {
        guard let menu = buildPullDownMenu() else { return }
        let origin = NSPoint(x: 0, y: isFlipped ? bounds.height + 2 : -2)
        menu.popUp(positioning: nil, at: origin, in: self)
    }
}

private struct HolyNewPullDownChevronButton: NSViewRepresentable {
    @ObservedObject var store: HolyWorkspaceStore

    func makeNSView(context: Context) -> HolyNewPullDownNSButton {
        let button = HolyNewPullDownNSButton(frame: NSRect(x: 0, y: 0, width: 16, height: 22))
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.imagePosition = .imageOnly
        if let symbol = NSImage(
            systemSymbolName: "chevron.down",
            accessibilityDescription: "New Session Options"
        )?.withSymbolConfiguration(.init(pointSize: 8, weight: .semibold)) {
            button.image = symbol
        }
        button.contentTintColor = NSColor(HolyGhosttyTheme.textSecondary)
        button.target = button
        button.action = #selector(HolyNewPullDownNSButton.presentPullDownMenu(_:))
        button.store = store
        return button
    }

    func updateNSView(_ nsView: HolyNewPullDownNSButton, context: Context) {
        nsView.store = store
    }
}
