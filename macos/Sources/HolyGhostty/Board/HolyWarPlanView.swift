import AppKit
import SwiftUI

private typealias BoardPalette = HolyMannaBoardPalette
private typealias BoardMetrics = HolyMannaBoardMetrics
private typealias BoardPresent = HolyMannaBoardPresentation
private typealias Plan = HolyWarPlanPresentation
private typealias Ink = HolyWarPlanPalette
private typealias Measure = HolyWarPlanMetrics

/// The Escape key's virtual code (kVK_Escape).
private let escapeKeyCode: UInt16 = 53
private let spinnerFrames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
private let spinnerInterval: TimeInterval = 0.12
private let clockInterval: TimeInterval = 1

private func mono(_ size: CGFloat = Measure.bodySize, weight: Font.Weight = .regular) -> Font {
    .system(size: size, weight: weight, design: .monospaced)
}

// MARK: - The popup

/// War Plan: a popup over the whole workspace window. It dims
/// the roster, the panes, the Board or the Library and leaves them where
/// they are; the margin around it stays visible and a click there closes it.
struct HolyWarPlanOverlay: View {
    @ObservedObject var store: HolyMannaBoardModeStore
    let onDismiss: () -> Void
    /// Focus the Holy session that holds a claim. True when one was found.
    let onFocusPeer: (String) -> Bool
    var onFocusWorker: (UUID) -> Bool = { _ in false }

    var body: some View {
        GeometryReader { geometry in
            let card = Measure.cardRect(in: geometry.size)
            let shape = RoundedRectangle(cornerRadius: Measure.cornerRadius, style: .continuous)
            ZStack(alignment: .topLeading) {
                Ink.backdrop
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { location in
                        if Measure.closesOnClick(at: location, in: geometry.size) { onDismiss() }
                    }
                    .accessibilityLabel("Close War Plan")
                    .accessibilityAddTraits(.isButton)
                HolyWarPlanView(
                    store: store,
                    onDismiss: onDismiss,
                    onFocusPeer: onFocusPeer,
                    onFocusWorker: onFocusWorker
                )
                .frame(width: card.width, height: card.height)
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [Ink.steel, Ink.indigo, Ink.amber],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: Measure.borderWidth
                    )
                }
                // A faint second frame just outside the border, then depth.
                .background { shape.stroke(Color.white.opacity(0.08), lineWidth: 1).padding(-3) }
                .shadow(color: .black.opacity(0.62), radius: 28, x: 0, y: 14)
                .offset(x: card.minX, y: card.minY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onExitCommand(perform: onDismiss)
        .modifier(HolyMannaMutationConfirmation(store: store, isActive: true))
        .sheet(item: $store.warPlanPreflight) { preflight in
            HolyWarPlanPreflightSheet(store: store, opened: preflight)
        }
    }
}

/// The popup's contents: the title and its controls, the legend, the tally,
/// and the dispatch table.
struct HolyWarPlanView: View {
    @ObservedObject var store: HolyMannaBoardModeStore
    let onDismiss: () -> Void
    let onFocusPeer: (String) -> Bool
    var onFocusWorker: (UUID) -> Bool = { _ in false }

    /// Finished waves fold to one line each. On by default: the popup opens
    /// on the work that is left, and `c` shows the rows crossed off in place.
    @AppStorage(HolyWarPlanView.foldKey) private var foldsFinished = true
    @FocusState private var searchFocused: Bool
    @State private var keyMonitor: Any?
    @State private var cache = HolyWarPlanCellCache()
    @State private var readingSince: Date?
    @State private var expandedVerifyWaveIDs: Set<String> = []
    @State private var cleanupPopoverPresented = false
    @State private var expandedCheckWaveIDs: Set<String> = []
    @State private var expandedMaintenanceWaveIDs: Set<String> = []

    static let foldKey = "holy.warPlan.foldFinished.v1"

    private var searching: Bool {
        !store.warPlanSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasBoard: Bool {
        store.context.boardRoot != nil && !(store.state == nil && store.boardFailure != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            footer
        }
        .font(mono())
        .foregroundStyle(Ink.text)
        .background(Ink.card)
        .overlay(alignment: .bottomTrailing) { toast }
        .textSelection(.disabled)
        .onAppear(perform: installKeyMonitor)
        .onDisappear(perform: removeKeyMonitor)
        .onChange(of: store.warPlanSearchFocusRequest) { _ in
            searchFocused = true
        }
        .onChange(of: searchFocused) { focused in
            store.isWarPlanSearchFocused = focused
        }
        .onChange(of: store.isWarPlanSearchFocused) { focused in
            if !focused, searchFocused { searchFocused = false }
        }
        .onChange(of: HolyMannaBoardModeStore.cacheKey(store.context)) { _ in
            cache.reset()
            cleanupPopoverPresented = false
            expandedCheckWaveIDs = []
            expandedMaintenanceWaveIDs = []
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Plan.name)
    }

    // MARK: Header

    private var header: some View {
        let plan = store.warPlan
        return VStack(alignment: .leading, spacing: BoardMetrics.s2) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: BoardMetrics.s2) {
                    titleText
                    Spacer(minLength: BoardMetrics.s3)
                    controls
                    closeButton
                }
                VStack(alignment: .leading, spacing: BoardMetrics.s2) {
                    HStack(spacing: BoardMetrics.s2) {
                        titleText
                        Spacer(minLength: BoardMetrics.s3)
                        closeButton
                    }
                    HStack(spacing: BoardMetrics.s2) {
                        controls
                        Spacer(minLength: 0)
                    }
                }
            }
            if hasBoard, store.state != nil {
                HStack(alignment: .firstTextBaseline, spacing: BoardMetrics.s3) {
                    Text(AttributedString(warPlan: Plan.tally(plan)))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(plan.summary)
                    Spacer(minLength: BoardMetrics.s2)
                    HolyWarPlanLiveMark(store: store)
                }
                if let notice = Plan.staffingNotice(store.state?.staffing) {
                    Text(notice)
                        .foregroundStyle(Ink.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let linkedFailure = store.warPlanLinkedBoardFailure {
                    Text("Linked board could not be read: \(linkedFailure)")
                        .foregroundStyle(Ink.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let notice = store.dispatchNotice {
                    Text(notice)
                        .foregroundStyle(Ink.note)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, Measure.cardPadding)
        .padding(.top, BoardMetrics.s3)
        .padding(.bottom, BoardMetrics.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var titleText: some View {
        Text(Plan.title)
            .font(mono(Measure.titleSize, weight: .bold))
            .foregroundStyle(Ink.white)
            .lineLimit(1)
            .fixedSize()
            .accessibilityAddTraits(.isHeader)
    }

    private var stewardItemCount: Int {
        store.warPlanStewardMissingBlockers.count + store.warPlanStewardFindings.count
    }

    private var controls: some View {
        HStack(spacing: BoardMetrics.s2) {
            boardSwitcher
            if hasBoard, !store.warPlanLinkedBoards.isEmpty {
                linkedBoardsButton
            }
            if hasBoard {
                trackPicker
                if !store.warPlanCircuits.isEmpty || !store.warPlanSelectedCircuits.isEmpty {
                    circuitPicker
                }
                if stewardItemCount > 0 {
                    cleanupButton
                }
                searchField
                Button {
                    foldsFinished.toggle()
                } label: {
                    pill("fold finished", active: foldsFinished)
                }
                .buttonStyle(.plain)
                .help("Fold finished waves to one line each (c)")
                .accessibilityLabel("Fold finished waves")
                .accessibilityValue(foldsFinished ? "on" : "off")
            }
        }
    }

    private var cleanupButton: some View {
        let count = stewardItemCount
        let hasMissing = !store.warPlanStewardMissingBlockers.isEmpty
        return Button {
            cleanupPopoverPresented.toggle()
        } label: {
            Text("cleanup (\(count))")
                .foregroundStyle(hasMissing ? Ink.amber : Ink.note)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: BoardMetrics.chipRadius, style: .continuous)
                        .fill(hasMissing ? Ink.amber.opacity(0.10) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: BoardMetrics.chipRadius, style: .continuous)
                        .stroke(hasMissing ? Ink.amber.opacity(0.45) : Ink.rule, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Review \(count) plain-English board cleanup suggestion\(count == 1 ? "" : "s")")
        .accessibilityLabel("Board cleanup suggestions")
        .accessibilityValue("\(count)")
        .popover(isPresented: $cleanupPopoverPresented, arrowEdge: .bottom) {
            HolyWarPlanCleanupPopover(store: store, onDismiss: { cleanupPopoverPresented = false })
        }
    }

    private var linkedBoardsButton: some View {
        let linked = store.warPlanLinkedBoards
        let names = linked.map(\.name)
        let active = store.isWarPlanLinkedBoardsEnabled
        let label = Plan.linkedBoardsTitle(names)
        let roots = linked.map(\.root).joined(separator: ", ")
        return Button {
            store.toggleWarPlanLinkedBoards()
        } label: {
            Text(label)
                .foregroundStyle(active ? Ink.emerald : Ink.note)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: BoardMetrics.chipRadius, style: .continuous)
                        .fill(active ? Ink.emerald.opacity(0.11) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: BoardMetrics.chipRadius, style: .continuous)
                        .stroke(active ? Ink.emerald.opacity(0.55) : Ink.rule, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(active
            ? "Federated War Plan active with \(roots). Click to hide linked boards."
            : "Include federated counterpart tracks and cross-repo blockers from \(roots).")
        .accessibilityLabel("Linked boards: \(names.joined(separator: ", "))")
        .accessibilityValue(active ? "on" : "off")
    }

    private var closeButton: some View {
        Button(action: onDismiss) {
            Text(Plan.closeControlTitle)
                .foregroundStyle(Ink.sky)
                .lineLimit(1)
                .fixedSize()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Close War Plan (Escape or ⌘W)")
        .accessibilityLabel("Close War Plan")
    }

    /// The board whose plan this is, and the way to another one. The list
    /// is the estate: every board registered on the same host.
    private var boardSwitcher: some View {
        let boards = store.sortedEstateBoards.filter(\.exists)
        let current = store.context.boardRoot
        return Menu {
            if boards.isEmpty {
                Text(store.estate == nil ? "reading the boards…" : "No boards registered yet.")
            }
            ForEach(boards) { board in
                Button {
                    store.selectWarPlanBoard(board)
                } label: {
                    Text(board.root == current ? "✓ \(board.name)" : board.name)
                }
            }
        } label: {
            pill(
                (hasBoard ? "board: \(store.boardName)" : "choose a board")
                    + (store.context.remoteHost.map { " via \($0)" } ?? "") + " ▾",
                active: true
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(current ?? "Choose a board")
        .accessibilityLabel("Board")
        .accessibilityValue(hasBoard ? store.boardName : "none")
    }

    private var trackPicker: some View {
        let tracks = store.state?.tracks ?? []
        let selectedIDs = store.warPlanSelectedTracks
        let campaignIDs = store.warPlanActiveCampaignTracks
        let selectedNames = tracks.compactMap { track -> String? in
            let id = track.trackID ?? BoardPresent.untrackedFilter
            guard selectedIDs.contains(id) else { return nil }
            return BoardPresent.shortTrack(track.title)
        }
        let pillLabel: String = if selectedIDs.isEmpty {
            "track ▾"
        } else if selectedIDs.count == 1, let single = selectedNames.first {
            "\(single) ▾"
        } else if !campaignIDs.isEmpty, selectedIDs == campaignIDs {
            "campaign (\(selectedIDs.count)) ▾"
        } else {
            "\(selectedIDs.count) tracks ▾"
        }
        return Menu {
            Button(selectedIDs.isEmpty ? "✓ Every track (clear)" : "Every track (clear)") {
                store.clearWarPlanTracks()
            }
            if !campaignIDs.isEmpty {
                Button(selectedIDs == campaignIDs
                    ? "✓ Active campaign tracks (\(campaignIDs.count))"
                    : "Active campaign tracks (\(campaignIDs.count))") {
                    store.selectWarPlanActiveCampaignTracks()
                }
            }
            Divider()
            ForEach(tracks) { track in
                let id = track.trackID ?? BoardPresent.untrackedFilter
                let short = BoardPresent.shortTrack(track.title)
                Button(selectedIDs.contains(id) ? "✓ \(short)" : short) {
                    store.toggleWarPlanTrack(id)
                }
            }
        } label: {
            pill(pillLabel, active: !selectedIDs.isEmpty)
                .frame(maxWidth: Measure.searchFieldWidth)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(selectedNames.isEmpty ? "Filter by one or more tracks" : selectedNames.joined(separator: "\n"))
        .accessibilityLabel("Track")
        .accessibilityValue(selectedIDs.isEmpty ? "every track" : selectedNames.joined(separator: ", "))
    }

    private var circuitPicker: some View {
        let circuits = store.warPlanCircuits
        let selectedIDs = store.warPlanSelectedCircuits
        let selectedLabels = circuits.compactMap { circuit -> String? in
            selectedIDs.contains(circuit.id) ? circuit.label : nil
        }
        let pillLabel: String = if selectedIDs.isEmpty {
            "circuit ▾"
        } else if selectedIDs.count == 1, let single = selectedLabels.first ?? selectedIDs.first {
            "\(single) ▾"
        } else {
            "\(selectedIDs.count) circuits ▾"
        }
        return Menu {
            Button(selectedIDs.isEmpty ? "✓ Every circuit (clear)" : "Every circuit (clear)") {
                store.clearWarPlanCircuits()
            }
            Divider()
            ForEach(circuits) { circuit in
                let title = "\(circuit.label) (\(circuit.open))"
                Button(selectedIDs.contains(circuit.id) ? "✓ \(title)" : title) {
                    store.toggleWarPlanCircuit(circuit.id)
                }
            }
        } label: {
            pill(pillLabel, active: !selectedIDs.isEmpty)
                .frame(maxWidth: Measure.searchFieldWidth)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(selectedLabels.isEmpty
            ? "Filter across tracks by Board Steward circuits"
            : selectedLabels.joined(separator: "\n"))
        .accessibilityLabel("Circuit")
        .accessibilityValue(selectedIDs.isEmpty ? "every circuit" : selectedLabels.joined(separator: ", "))
    }

    private var searchField: some View {
        TextField("search · /", text: $store.warPlanSearch)
            .textFieldStyle(.plain)
            .focused($searchFocused)
            .padding(.horizontal, BoardMetrics.s2)
            .frame(
                minWidth: Measure.searchFieldWidth / 2,
                idealWidth: Measure.searchFieldWidth,
                maxWidth: Measure.searchFieldWidth,
                minHeight: Measure.searchFieldHeight,
                maxHeight: Measure.searchFieldHeight
            )
            .background(Ink.canvas)
            .overlay(Rectangle().stroke(searchFocused ? Ink.sky : Ink.ruleStrong, lineWidth: 1))
            .accessibilityLabel("Search the plan")
    }

    private func pill(_ text: String, active: Bool) -> some View {
        Text(text)
            .foregroundStyle(active ? Ink.white : Ink.note)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: BoardMetrics.chipRadius, style: .continuous)
                    .fill(active ? Color.white.opacity(0.06) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: BoardMetrics.chipRadius, style: .continuous)
                    .stroke(active ? Ink.ruleStrong : Ink.rule, lineWidth: 1)
            )
            .contentShape(Rectangle())
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if !hasBoard {
            boardChooser
        } else if store.state != nil {
            GeometryReader { geometry in
                table(available: geometry.size.width)
            }
            .padding(.horizontal, Measure.cardPadding)
        } else {
            readingLine("reading the board…")
                .padding(.horizontal, Measure.cardPadding)
        }
    }

    /// No board in focus, or one that could not be read: the boards there
    /// are, each one click from its plan.
    private var boardChooser: some View {
        let boards = store.sortedEstateBoards.filter(\.exists)
        return ScrollView {
            VStack(alignment: .leading, spacing: BoardMetrics.s3) {
                Text(Plan.chooseBoardPrompt)
                    .font(mono(Measure.titleSize, weight: .semibold))
                    .foregroundStyle(Ink.white)
                if let failure = store.boardFailure, store.context.boardRoot != nil {
                    Text(failure)
                        .foregroundStyle(Ink.amber)
                        .fixedSize(horizontal: false, vertical: true)
                } else if store.context.boardRoot == nil {
                    Text("The focused session has no repository or working directory that holds a Manna board.")
                        .foregroundStyle(Ink.note)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if boards.isEmpty {
                    if let failure = store.estateFailure {
                        Text(failure)
                            .foregroundStyle(Ink.coral)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if store.estate == nil {
                        readingLine("reading the boards…")
                    } else {
                        Text("No boards registered yet.").foregroundStyle(Ink.faint)
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(boards) { board in
                        Button {
                            store.selectWarPlanBoard(board)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: BoardMetrics.s3) {
                                Text(board.name)
                                    .fontWeight(.bold)
                                    .foregroundStyle(Ink.sky)
                                Text(board.root)
                                    .foregroundStyle(Ink.faint)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: BoardMetrics.s2)
                                Text(Self.boardCounts(board))
                                    .foregroundStyle(Ink.note)
                            }
                            .padding(.horizontal, Measure.cellHorizontalPadding)
                            .padding(.vertical, Measure.cellVerticalPadding)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .overlay(alignment: .bottom) { Rectangle().fill(Ink.rule).frame(height: Measure.ruleWidth) }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open the War Plan of \(board.name)")
                    }
                }
                .background(Ink.canvas)
                .overlay { Rectangle().strokeBorder(Ink.ruleStrong, lineWidth: boards.isEmpty ? 0 : Measure.ruleWidth) }
            }
            .padding(.horizontal, Measure.cardPadding)
            .padding(.bottom, BoardMetrics.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func boardCounts(_ board: HolyMannaEstateBoard) -> String {
        let ready = BoardPresent.estateStatusCount(board, "ready", "open") ?? 0
        let active = BoardPresent.estateStatusCount(board, "active", "in_progress") ?? 0
        let blocked = BoardPresent.estateStatusCount(board, "blocked") ?? 0
        return "\(ready) ready · \(active) in progress · \(blocked) blocked"
    }

    // MARK: Table

    /// The bordered grid. The column heads stay put and the rows scroll;
    /// the rules run the table's whole height behind them, so the grid is
    /// drawn even where a short plan leaves the canvas empty.
    @ViewBuilder
    private func table(available: CGFloat) -> some View {
        let plan = store.warPlan
        let gutter = Measure.scrollerGutter
        let widths = Plan.columnWidths(tableWidth: available - gutter)
        let tableWidth = widths.total + gutter
        let entries = Plan.entries(
            for: plan,
            foldsFinished: foldsFinished,
            search: store.warPlanSearch,
            scoped: !store.warPlanSelectedTracks.isEmpty || !store.warPlanSelectedCircuits.isEmpty,
            expandedCheckWaveIDs: expandedCheckWaveIDs,
            expandedMaintenanceWaveIDs: expandedMaintenanceWaveIDs,
            expandedVerifyWaveIDs: expandedVerifyWaveIDs
        )
        let grid = VStack(alignment: .leading, spacing: 0) {
            columnHeads(widths, tableWidth: tableWidth)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    // Eager on purpose, as on the board.
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(entries) { entry in
                            line(entry, plan: plan, widths: widths)
                        }
                    }
                    // The rows span the scroll bar's strip too, and start
                    // at the table's left edge whether or not a bar is
                    // standing in it.
                    .frame(width: tableWidth, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // A refresh is not an arrival and moves nothing under the
                // reader; another board or another track is one.
                .task(id: store.warPlanArrival) {
                    guard store.warPlanArrival != nil, let frontier = plan.frontier else { return }
                    await Task.yield()
                    proxy.scrollTo(Plan.anchor(wave: frontier), anchor: .top)
                }
            }
        }
        .frame(width: tableWidth, alignment: .leading)
        .background {
            ZStack {
                Ink.canvas
                HolyWarPlanGridRules(dividers: widths.dividers).fill(Ink.rule)
            }
        }
        .overlay { Rectangle().strokeBorder(Ink.ruleStrong, lineWidth: Measure.ruleWidth) }
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Dispatch table, \(plan.summary)")

        if tableWidth > available + 0.5 {
            // A window too narrow for seven columns scrolls sideways
            // before it drops or squeezes one.
            ScrollView(.horizontal) { grid }
        } else {
            grid
        }
    }

    /// The column heads wrap like the cells under them: a head too long
    /// for its column takes a second line, and the row grows to hold it.
    private func columnHeads(_ widths: HolyWarPlanColumnWidths, tableWidth: CGFloat) -> some View {
        HStack(alignment: .center, spacing: 0) {
            ForEach(HolyWarPlanColumn.allCases) { column in
                Text(AttributedString(warPlan: Plan.headerTokens(column)))
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Measure.cellHorizontalPadding)
                    .padding(.vertical, Measure.cellVerticalPadding)
                    .frame(width: widths.width(column), alignment: .leading)
                    .help(column.help)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .frame(minHeight: Measure.headerRowHeight)
        .frame(width: tableWidth, alignment: .leading)
        .background(Ink.headerFill)
        .overlay(alignment: .leading) {
            HolyWarPlanGridRules(dividers: widths.dividers).fill(Ink.ruleStrong)
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.ruleStrong).frame(height: Measure.ruleWidth) }
    }

    @ViewBuilder
    private func line(
        _ entry: HolyWarPlanTableEntry,
        plan: HolyWarPlan,
        widths: HolyWarPlanColumnWidths
    ) -> some View {
        switch entry.kind {
        case let .message(text):
            band {
                Text(text).foregroundStyle(Ink.faint)
            }
        case .waveHeader:
            waveHeaderBand(entry, plan: plan)
        case let .areaHeader(label):
            areaHeaderBand(label)
        case .folded:
            foldedWave(entry)
        case let .foldedMaintenance(waveID, count, expanded):
            foldedMaintenanceBand(waveID: waveID, count: count, expanded: expanded, waveTitle: entry.wave?.title ?? "Wave")
        case let .foldedVerifyAndSpecs(waveID, count, expanded):
            band {
                Button("\(expanded ? "▾" : "▸") \(count) verification & specification items") {
                    if !expandedVerifyWaveIDs.insert(waveID).inserted { expandedVerifyWaveIDs.remove(waveID) }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Ink.note)
            }
        case let .foldedChecks(waveID, count, expanded):
            foldedChecksBand(waveID: waveID, count: count, expanded: expanded, waveTitle: entry.wave?.title ?? "Wave")
        case let .row(row):
            let facts = entry.wave ?? HolyWarPlanWaveFacts(.init(kind: .unplaced, rows: [], total: 0, done: 0))
            HolyWarPlanRowView(
                entry: entry,
                row: row,
                cells: cache.cells(
                    for: row,
                    wave: facts,
                    pickerDefault: store.pickerDefaultProfile,
                    trackOf: { plan.trackScopeKey(forPeer: $0) ?? store.state?.item(id: $0)?.track }
                ),
                widths: widths,
                status: rowStatus(of: row, entry: entry, plan: plan),
                actions: rowActions(for: row)
            )
            .equatable()
            .id(entry.anchor ?? entry.id)
        }
    }

    private func waveHeaderBand(_ entry: HolyWarPlanTableEntry, plan: HolyWarPlan) -> some View {
        let number = entry.wave?.number
        let matchingWave = number.flatMap { num in plan.waves.first { $0.number == num } }
        let launchable = matchingWave.map { HolyWarPlan.launchableRows(in: $0, context: store.context).count } ?? 0
        let accentColor: Color = entry.isFrontier
            ? Ink.emerald
            : (number != nil ? Ink.indigo : Ink.faint)
        let subtitle = matchingWave.map(Plan.waveHeaderSubtitle) ?? entry.wave?.cadence ?? ""
        return HStack(alignment: .center, spacing: BoardMetrics.s3) {
            Text(entry.wave?.title ?? "")
                .font(mono(13, weight: .bold))
                .foregroundStyle(Ink.white)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(mono(Measure.bodySize))
                    .foregroundStyle(Ink.note)
            }
            if entry.doneCount > 0 {
                Text("· \(entry.progress)")
                    .font(mono(Measure.badgeSize, weight: .semibold))
                    .foregroundStyle(Ink.emerald)
            }
            Spacer(minLength: BoardMetrics.s2)
            if let number, launchable > 0, let matchingWave {
                Button {
                    store.requestWaveLaunch(matchingWave)
                } label: {
                    Text(Plan.launchTitle(wave: number, count: launchable))
                        .font(mono(Measure.badgeSize, weight: .semibold))
                        .foregroundStyle(Ink.sky)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: BoardMetrics.chipRadius, style: .continuous)
                                .fill(Ink.sky.opacity(0.13))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: BoardMetrics.chipRadius, style: .continuous)
                                .stroke(Ink.sky.opacity(0.55), lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(store.warPlanPreflight != nil)
                .help(Plan.launchHelp(wave: number, count: launchable))
                .accessibilityLabel("Launch wave \(number), \(launchable) ready")
            }
        }
        .padding(.horizontal, Measure.cellHorizontalPadding + 2)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(holyHex: 0x1B202C))
        .overlay(alignment: .leading) {
            Rectangle().fill(accentColor).frame(width: 3)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Ink.ruleStrong).frame(height: Measure.ruleWidth)
        }
        .id(entry.anchor ?? entry.id)
    }

    func rowStatus(
        of row: HolyWarPlanRow,
        entry: HolyWarPlanTableEntry,
        plan: HolyWarPlan
    ) -> HolyWarPlanRowStatus {
        let rowContext = row.effectiveContext(fallback: store.context)
        var status = HolyWarPlanRowStatus()
        status.launchingRuntime = store.dispatchingRuntime(for: row.item.id, in: rowContext)
        status.feedback = store.dispatchFeedback(for: row.item.id, in: rowContext)
        // The plan's own reason first, in words; then this window's.
        status.refusal = HolyWarPlan.individualLaunchRefusal(for: row, context: store.context)
            ?? store.workerRefusal(for: row)
        status.preflightOpen = store.warPlanPreflight != nil
        status.canMarkDone = store.availableMutations(for: row.item).contains(.done(row.item.id))
        status.isMutating = store.isMutating
        if entry.leadsWave, let wave = plan.waves.first(where: { $0.number != nil && $0.number == row.wave }) {
            status.launchable = HolyWarPlan.launchableRows(in: wave, context: store.context).count
        }
        return status
    }

    /// What a row's controls do. A row is redrawn only when what it shows
    /// changes, so each action reads the plan as it stands when pressed,
    /// never the plan the row was last drawn from.
    func rowActions(for row: HolyWarPlanRow) -> HolyWarPlanRowActions {
        let id = row.id
        let issueID = row.item.id
        let rowContext = row.effectiveContext(fallback: store.context)
        return .init(
            claim: {
                guard let current = store.warPlan.row(id: id) else { return }
                store.requestRowLaunch(current)
            },
            openSession: { identity in
                if !onFocusPeer(identity) {
                    store.showToast("No unique Holy session proves the harness identity \(identity).")
                }
            },
            openWorker: { sessionID in
                if !onFocusWorker(sessionID) {
                    store.showToast("Worker session is no longer in this window.")
                }
            },
            launchWave: {
                let plan = store.warPlan
                guard let number = plan.row(id: id)?.wave,
                      let wave = plan.waves.first(where: { $0.number == number }) else { return }
                store.requestWaveLaunch(wave)
            },
            markDone: {
                store.requestMutation(.done(issueID), in: rowContext)
            },
            blockSuspected: {
                let current = store.warPlan.row(id: id) ?? row
                store.requestSuspectedBlockers(for: current)
            }
        )
    }

    /// A finished wave, folded: `▸ Wave 1  ✓ 3/3 done  (all 3 done)`.
    private func foldedWave(_ entry: HolyWarPlanTableEntry) -> some View {
        band {
            HStack(alignment: .firstTextBaseline, spacing: BoardMetrics.s2) {
                Text("▸").foregroundStyle(Ink.faint)
                Text(entry.wave?.title ?? "")
                    .fontWeight(.bold)
                    .foregroundStyle(Ink.note)
                Text("✓ \(entry.progress)").foregroundStyle(Ink.emerald)
                Text("(\(entry.wave?.cadence ?? ""))")
                    .italic()
                    .foregroundStyle(Ink.faint)
                Spacer(minLength: 0)
                Text("c shows the rows").foregroundStyle(Ink.faint)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { foldsFinished = false }
        .help("Show finished waves (c)")
        .id(entry.anchor ?? entry.id)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func areaHeaderBand(_ label: String) -> some View {
        HStack(spacing: BoardMetrics.s2) {
            Text(label.uppercased())
                .font(mono(10.5, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(Ink.indigo)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Measure.cellHorizontalPadding)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(holyHex: 0x161923))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Ink.rule).frame(height: Measure.ruleWidth)
        }
    }

    private func foldedMaintenanceBand(waveID: String, count: Int, expanded: Bool, waveTitle: String) -> some View {
        band {
            HStack(alignment: .firstTextBaseline, spacing: BoardMetrics.s2) {
                Text(expanded ? "▾" : "▸").foregroundStyle(Ink.note)
                Text("\(count) test & maintenance item\(count == 1 ? "" : "s") in \(waveTitle)")
                    .fontWeight(.semibold)
                    .foregroundStyle(Ink.note)
                Spacer(minLength: 0)
                Text(expanded ? "click to fold" : "click to show")
                    .foregroundStyle(Ink.faint)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if !expandedMaintenanceWaveIDs.insert(waveID).inserted {
                expandedMaintenanceWaveIDs.remove(waveID)
            }
        }
        .help(expanded ? "Fold test and maintenance items in \(waveTitle)" : "Show \(count) test and maintenance items in \(waveTitle)")
    }

    private func foldedChecksBand(waveID: String, count: Int, expanded: Bool, waveTitle: String) -> some View {
        band {
            HStack(alignment: .firstTextBaseline, spacing: BoardMetrics.s2) {
                Text(expanded ? "▾" : "▸").foregroundStyle(Ink.amber)
                Text("\(count) human check\(count == 1 ? "" : "s") in \(waveTitle)")
                    .fontWeight(.semibold)
                    .foregroundStyle(Ink.gold)
                Spacer(minLength: 0)
                Text(expanded ? "click to fold" : "click to show")
                    .foregroundStyle(Ink.faint)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if !expandedCheckWaveIDs.insert(waveID).inserted {
                expandedCheckWaveIDs.remove(waveID)
            }
        }
        .help(expanded ? "Fold human field-check items in \(waveTitle)" : "Show \(count) human field-check items in \(waveTitle)")
    }

    /// One line across all seven columns, opaque: the column rules stop at
    /// it and start again below.
    private func band<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .lineLimit(1)
            .padding(.horizontal, Measure.cellHorizontalPadding)
            .padding(.vertical, Measure.cellVerticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Ink.band)
            .overlay(alignment: .bottom) { Rectangle().fill(Ink.ruleStrong).frame(height: Measure.ruleWidth) }
    }

    // MARK: Footer, toast, loading

    private var footer: some View {
        let linkedRoots = store.isWarPlanLinkedBoardsEnabled
            ? store.warPlanLinkedBoards.map(\.root)
            : []
        return HStack(spacing: BoardMetrics.s4) {
            if let root = store.context.boardRoot {
                let hostPrefix = store.context.remoteHost.map { "\($0):" } ?? ""
                let allRoots = ([root] + linkedRoots).map { hostPrefix + $0 }
                Text(allRoots.joined(separator: " + "))
                    .foregroundStyle(Ink.faint)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(-1)
                    .help(allRoots.joined(separator: "\n"))
            }
            Spacer(minLength: 0)
            if let failure = store.state != nil ? store.boardFailure : nil {
                Text(failure)
                    .foregroundStyle(Ink.coral)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(failure)
            }
            Text(Plan.footerHint(foldsFinished: foldsFinished))
                .foregroundStyle(Ink.faint)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, Measure.cardPadding)
        .frame(height: Measure.footerHeight)
    }

    @ViewBuilder
    private var toast: some View {
        if let toast = store.toast {
            Text(toast)
                .foregroundStyle(Ink.white)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Ink.headerFill)
                .overlay(Rectangle().stroke(Ink.ruleStrong, lineWidth: 1))
                .padding(.trailing, Measure.cardPadding)
                .padding(.bottom, Measure.footerHeight + BoardMetrics.s2)
                .transition(.opacity)
        }
    }

    /// Honest loading: a working line with a spinner and the seconds spent.
    private func readingLine(_ text: String) -> some View {
        TimelineView(.periodic(from: .now, by: spinnerInterval)) { timeline in
            HStack(alignment: .firstTextBaseline, spacing: BoardMetrics.s2) {
                let frame = Int(timeline.date.timeIntervalSinceReferenceDate / spinnerInterval) % spinnerFrames.count
                Text(spinnerFrames[frame]).foregroundStyle(Ink.emerald)
                Text(text).foregroundStyle(Ink.note)
                if let since = readingSince {
                    Text("· \(Int(timeline.date.timeIntervalSince(since)))s").foregroundStyle(Ink.faint)
                }
            }
            .padding(.vertical, BoardMetrics.s2)
        }
        .onAppear { readingSince = Date() }
        .onDisappear { readingSince = nil }
    }

    // MARK: Keys

    /// `/` and ⌘F take the search field; `c` folds finished waves; Escape
    /// inside the search clears it instead of closing the popup. Every
    /// other plain key is typed at nothing: the popup is modal over the
    /// workspace, so it does not fall through to a pane or ring the bell.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard store.isWarPlanPresented,
                  let window = event.window,
                  (window.windowController as? HolyWorkspaceWindowController)?.boardModeStore === store,
                  window.attachedSheet == nil else {
                return event
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let key = event.charactersIgnoringModifiers ?? ""
            if ["f", "k"].contains(key.lowercased()), flags == .command {
                store.requestWarPlanSearchFocus()
                return nil
            }
            let editing = (window.firstResponder as? NSTextView)?.isEditable == true
                || window.firstResponder is NSTextField
            if key == "/", flags.isEmpty, !editing {
                store.requestWarPlanSearchFocus()
                return nil
            }
            if Plan.togglesFold(
                key: key, flags: flags, editing: editing,
                warPlanPresented: true, sheetAttached: false
            ) {
                foldsFinished.toggle()
                return nil
            }
            if event.keyCode == escapeKeyCode, flags.isEmpty, store.isWarPlanSearchFocused {
                searchFocused = false
                _ = store.consumeWarPlanEscape()
                return nil
            }
            if Self.typesAtNothing(key: key, flags: flags, editing: editing, responderIsWindow: window.firstResponder === window) {
                return nil
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
    }

    /// A letter, digit or mark pressed while nothing in the popup holds the
    /// keyboard. Tab, Return, Space and the arrows keep their meaning.
    static func typesAtNothing(
        key: String,
        flags: NSEvent.ModifierFlags,
        editing: Bool,
        responderIsWindow: Bool
    ) -> Bool {
        guard responderIsWindow, !editing, flags.subtracting(.shift).isEmpty,
              key.count == 1, let scalar = key.unicodeScalars.first else { return false }
        return scalar.properties.isAlphabetic || scalar.properties.numericType != nil
            || (scalar.isASCII && scalar.properties.generalCategory.isPunctuationOrSymbol)
    }
}

private extension Unicode.GeneralCategory {
    var isPunctuationOrSymbol: Bool {
        switch self {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
             .finalPunctuation, .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            true
        default:
            false
        }
    }
}

/// `updated 4s ago  ● live  refresh`, redrawn once a second on its own so
/// the clock never redraws the table.
private struct HolyWarPlanLiveMark: View {
    @ObservedObject var store: HolyMannaBoardModeStore

    var body: some View {
        TimelineView(.periodic(from: .now, by: clockInterval)) { timeline in
            HStack(spacing: BoardMetrics.s2) {
                Text(BoardPresent.updatedLabel(since: store.lastRefreshedAt, now: timeline.date))
                Text(store.isLive ? "●" : "○")
                    .foregroundStyle(store.isLive ? Ink.emerald : Ink.faint)
                Text(BoardPresent.connectionLabel(
                    isLive: store.isLive,
                    isRefreshing: store.isWarPlanRefreshing,
                    hasState: store.state != nil,
                    failed: store.boardFailure != nil
                ))
                if store.isWarPlanRefreshing {
                    Text("reading…").foregroundStyle(Ink.faint)
                } else {
                    Button {
                        store.requestRefresh(force: true)
                    } label: {
                        Text("refresh")
                            .foregroundStyle(Ink.sky)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .foregroundStyle(Ink.note)
            .lineLimit(1)
            .fixedSize()
        }
    }
}

/// The rules between the table's columns, drawn in one pass. Each rule is
/// the last point of the column to its left, so every one lands on whole
/// pixels.
struct HolyWarPlanGridRules: Shape {
    let dividers: [CGFloat]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for divider in dividers {
            path.addRect(CGRect(
                x: rect.minX + divider - Measure.ruleWidth,
                y: rect.minY,
                width: Measure.ruleWidth,
                height: rect.height
            ))
        }
        return path
    }
}

// MARK: - A row

/// What the store knows about a row beyond the plan: a launch in flight,
/// a worker that was opened, and why a worker cannot be.
struct HolyWarPlanRowStatus: Equatable {
    /// Workers a launch of this row's wave would open. Zero on every row
    /// but the one that leads its wave.
    var launchable = 0
    var launchingRuntime: HolySessionRuntime?
    var feedback: HolyMannaWorkerFeedback?
    var refusal: String?
    var preflightOpen = false
    var canMarkDone = false
    var isMutating = false
}

struct HolyWarPlanRowActions {
    let claim: () -> Void
    let openSession: (String) -> Void
    let openWorker: (UUID) -> Void
    let launchWave: () -> Void
    var markDone: () -> Void = {}
    /// Records Steward's suspected blockers on the row's own board, through
    /// the standard confirmation.
    var blockSuspected: () -> Void = {}
}

/// One ticket across the seven columns. Every cell wraps; none truncates.
/// The row is compared by what it shows, so a refresh that changed nothing
/// about it does not lay it out again.
struct HolyWarPlanRowView: View, Equatable {
    let entry: HolyWarPlanTableEntry
    let row: HolyWarPlanRow
    let cells: HolyWarPlanRowCells
    let widths: HolyWarPlanColumnWidths
    let status: HolyWarPlanRowStatus
    let actions: HolyWarPlanRowActions

    @State private var hovered = false
    @State private var checkHovered = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry == rhs.entry && lhs.cells == rhs.cells && lhs.widths == rhs.widths && lhs.status == rhs.status
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            cell(.item) { itemCell }
            cell(.scope) { prose(cells.scope) }
            cell(.lab) { labCell }
            cell(.blocked) { prose(cells.blocked) }
            cell(.action) { actionCell }
        }
        .frame(width: widths.total, alignment: .leading)
        // The shading and the rule under the row run on past the last
        // column, to the table's edge.
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovered ? Ink.hoveredRow : (entry.stripe.isMultiple(of: 2) ? Color.clear : Ink.alternateRow))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(entry.closesWave ? Ink.ruleStrong : Ink.rule)
                .frame(height: Measure.ruleWidth)
        }
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.id), \(row.item.titlePlain), \(cells.badge.label.lowercased())")
    }

    /// A cell is a frame, its padding, and a clip. Nothing inside it is
    /// limited to a line.
    private func cell<Content: View>(_ column: HolyWarPlanColumn, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, Measure.cellHorizontalPadding)
            .padding(.vertical, Measure.cellVerticalPadding)
            .frame(width: widths.width(column), alignment: .topLeading)
            .clipped()
    }

    private func prose(_ text: AttributedString) -> some View {
        Text(text)
            .lineLimit(nil)
            .lineSpacing(Measure.lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Item & Action

    private var itemCell: some View {
        prose(cells.item)
            .help(row.item.title)
    }

    private var isLaunchableReadyBuilder: Bool {
        !row.isDone
            && status.launchingRuntime == nil
            && status.feedback == nil
            && row.actor.launchesWorker
            && row.section == .builders
            && row.effectiveWorkflowState == "ready"
    }

    /// Fixed-footprint completion check (`22x22` pt). Never enters, leaves, or
    /// resizes on hover, so sweeping the pointer across rows causes zero
    /// vertical height jitter.
    @ViewBuilder
    private var doneCheckControl: some View {
        if row.isDone {
            Text("✓")
                .font(mono(Measure.badgeSize, weight: .bold))
                .foregroundStyle(Ink.emerald)
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: BoardMetrics.chipRadius, style: .continuous)
                        .fill(Ink.emerald.opacity(0.24))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: BoardMetrics.chipRadius, style: .continuous)
                        .stroke(Ink.emerald.opacity(0.85), lineWidth: 1)
                )
                .help("\(row.id) is done")
                .accessibilityLabel("\(row.id) done")
        } else if status.canMarkDone {
            let disabled = status.isMutating || status.preflightOpen || status.launchingRuntime != nil
            let fgOpacity: Double = disabled ? 0.25 : (checkHovered ? 1.0 : (hovered ? 0.90 : 0.55))
            let fillOpacity: Double = disabled ? 0.0 : (checkHovered ? 0.26 : (hovered ? 0.15 : 0.07))
            let strokeOpacity: Double = disabled ? 0.18 : (checkHovered ? 0.90 : (hovered ? 0.58 : 0.32))
            Button(action: actions.markDone) {
                Text("✓")
                    .font(mono(Measure.badgeSize, weight: .bold))
                    .foregroundStyle(Ink.emerald.opacity(fgOpacity))
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: BoardMetrics.chipRadius, style: .continuous)
                            .fill(Ink.emerald.opacity(fillOpacity))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: BoardMetrics.chipRadius, style: .continuous)
                            .stroke(Ink.emerald.opacity(strokeOpacity), lineWidth: 1)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(disabled)
            .onHover { checkHovered = $0 }
            .help("Confirm that \(row.id) is done")
            .accessibilityLabel("Mark \(row.id) done")
        }
    }

    private var actionCell: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isLaunchableReadyBuilder {
                HStack(alignment: .center, spacing: 6) {
                    Button(action: actions.claim) {
                        Text("Claim & build")
                            .font(mono(Measure.badgeSize, weight: .bold))
                            .foregroundStyle(status.refusal == nil ? Ink.sky : Ink.faint)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: BoardMetrics.chipRadius, style: .continuous)
                                    .fill(status.refusal == nil ? Ink.sky.opacity(0.16) : Color.clear)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: BoardMetrics.chipRadius, style: .continuous)
                                    .stroke(status.refusal == nil ? Ink.sky.opacity(0.65) : Ink.rule, lineWidth: 1)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(status.refusal != nil || status.preflightOpen)
                    .help(status.refusal ?? "Check this row, then start a worker on it")
                    doneCheckControl
                }
            } else {
                HStack(alignment: .center, spacing: 6) {
                    if row.isDone {
                        doneCheckControl
                    }
                    pill(cells.badge)
                    if !row.isDone, Plan.badgeLeavesRoomForCheck(cells.badge) { doneCheckControl }
                }
                // A second line: the Action column is too narrow for both
                // pills, or for a long pill and the check, side by side.
                let checkWraps = !row.isDone && !Plan.badgeLeavesRoomForCheck(cells.badge)
                if cells.secondaryBadge != nil || checkWraps {
                    HStack(alignment: .center, spacing: 6) {
                        if let secondary = cells.secondaryBadge { pill(secondary) }
                        if checkWraps { doneCheckControl }
                    }
                }
                action
                if let title = cells.blockTitle {
                    link(title, color: status.isMutating || status.preflightOpen ? Ink.faint : Ink.amber,
                         help: Plan.blockControlHelp(for: row), action: actions.blockSuspected)
                        .disabled(status.isMutating || status.preflightOpen)
                        .accessibilityLabel("Block \(row.item.id) on Steward's suspected blockers")
                }
                if let detail = standing {
                    Text(detail.text)
                        .font(mono(10))
                        .foregroundStyle(detail.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }

    private func pill(_ badge: HolyWarPlanBadge) -> some View {
        let color = Self.color(for: badge.tone)
        return Text(badge.label)
            .font(mono(Measure.badgeSize, weight: .bold))
            .tracking(0.06 * Measure.badgeSize)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, BoardMetrics.s1)
            .padding(.vertical, 1)
            .background(color.opacity(0.13))
            .overlay(Rectangle().stroke(color.opacity(0.5), lineWidth: 1))
    }

    /// Worker navigation and dispatch stay separate from operator completion.
    /// A review or an owner's check never opens a worker.
    @ViewBuilder
    private var action: some View {
        let item = row.item
        if status.launchingRuntime != nil {
            EmptyView()
        } else if let feedback = status.feedback {
            link("[Open worker]", color: Ink.sky, help: "Focus the worker session opened for this row") {
                actions.openWorker(feedback.sessionID)
            }
        } else if !row.isDone, item.status == "in_progress", let claimant = item.claimedBy {
            link("[Open]", color: Ink.cyan,
                 help: "Focus the Holy session that holds this claim: \(item.claimant?.label ?? claimant)") {
                actions.openSession(claimant)
            }
        } else if !row.isDone, row.actor.launchesWorker, row.effectiveWorkflowState == "ready" {
            link("[Claim & build]", color: status.refusal == nil ? Ink.sky : Ink.faint,
                 help: status.refusal ?? "Check this row, then start a worker on it",
                 action: actions.claim)
                .disabled(status.refusal != nil || status.preflightOpen)
        }
    }

    private func link(_ title: String, color: Color, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(mono(Measure.badgeSize, weight: .semibold))
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// The line under the badge: a launch in flight, a worker that has not
    /// claimed, or who holds the claim.
    private var standing: (text: String, color: Color)? {
        if let runtime = status.launchingRuntime {
            return ("launching \(runtime.rawValue) worker…", Ink.sky)
        }
        if let feedback = status.feedback {
            return (feedback.message, feedback.isWaiting ? Ink.sky : Ink.coral)
        }
        if !row.isDone, row.item.status == "in_progress",
           let holder = row.item.claimant?.label ?? row.item.claimedBy {
            return (holder, Ink.faint)
        }
        return nil
    }

    static func color(for tone: HolyWarPlanBadge.Tone) -> Color {
        switch tone {
        case .done: Ink.emerald
        case .active: Ink.cyan
        case .ready: Ink.green
        case .blocked: Ink.coral
        case .review: Ink.violet
        case .check: Ink.amber
        case .quiet: Ink.note
        }
    }

    // MARK: Lab

    private var labCell: some View {
        let lab = cells.lab
        let details = Plan.compactLabDetail(lab)
        return VStack(alignment: .leading, spacing: 2) {
            Text(lab.name)
                .fontWeight(.bold)
                .italic(lab.tone == .pickerDefault)
                .foregroundStyle(row.isDone ? Ink.note : Self.color(for: lab.tone))
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
            if !details.isEmpty {
                Text(details.joined(separator: " · "))
                    .italic(lab.tone == .pickerDefault)
                    .foregroundStyle(lab.tone == .pickerDefault ? Ink.faint : Ink.note)
                    .lineLimit(nil)
                    .lineSpacing(Measure.lineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help(lab.help)
    }

    static func color(for tone: HolyWarPlanLab.Tone) -> Color {
        switch tone {
        case .codex: Ink.cyan
        case .claude: Ink.violet
        case .antigravity: Ink.sky
        case .human: Ink.gold
        case .pickerDefault: Ink.note
        case .other: Ink.text
        }
    }
}

// MARK: - Board Cleanup Popover

private struct HolyWarPlanCleanupPopover: View {
    @ObservedObject var store: HolyMannaBoardModeStore
    let onDismiss: () -> Void

    private func itemTitle(_ id: String) -> String {
        if let title = store.state?.item(id: id)?.titlePlain, !title.isEmpty {
            return "\(id) — \(title)"
        }
        return id
    }

    var body: some View {
        let missing = store.warPlanStewardMissingBlockers
        let badEdges = store.warPlanStewardBadBlockerEdges
        let otherFindings = store.warPlanStewardFindings.filter { $0.kind != "bad_blocker" }

        VStack(alignment: .leading, spacing: BoardMetrics.s3) {
            HStack {
                Text("Board Cleanup Suggestions")
                    .font(mono(13, weight: .bold))
                    .foregroundStyle(Ink.white)
                Spacer()
                Button("[close]") { onDismiss() }
                    .buttonStyle(.plain)
                    .foregroundStyle(Ink.note)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: BoardMetrics.s3) {
                    if !missing.isEmpty {
                        VStack(alignment: .leading, spacing: BoardMetrics.s2) {
                            HStack {
                                Text("Missing dependencies")
                                    .font(mono(Measure.bodySize, weight: .bold))
                                    .foregroundStyle(Ink.amber)
                                Spacer()
                                if missing.count > 1 {
                                    Button("[Add all \(missing.count)]") {
                                        onDismiss()
                                        store.applyStewardMissingBlockers()
                                    }
                                    .buttonStyle(.plain)
                                    .font(mono(Measure.badgeSize, weight: .semibold))
                                    .foregroundStyle(Ink.emerald)
                                }
                            }
                            ForEach(missing) { entry in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(itemTitle(entry.issueID))
                                        .font(mono(Measure.badgeSize, weight: .semibold))
                                        .foregroundStyle(Ink.white)
                                    Text("Needs first: \(itemTitle(entry.blockedBy))")
                                        .font(mono(Measure.badgeSize))
                                        .foregroundStyle(Ink.gold)
                                    HStack(alignment: .firstTextBaseline) {
                                        Text(entry.rationale)
                                            .font(mono(Measure.badgeSize))
                                            .foregroundStyle(Ink.note)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: BoardMetrics.s2)
                                        Button("[Add blocker]") {
                                            onDismiss()
                                            store.requestMutation(.block(issueID: entry.issueID, blockerID: entry.blockedBy))
                                        }
                                        .buttonStyle(.plain)
                                        .font(mono(Measure.badgeSize, weight: .semibold))
                                        .foregroundStyle(Ink.emerald)
                                    }
                                }
                                .padding(8)
                                .background(Ink.canvas)
                                .overlay(Rectangle().stroke(Ink.rule, lineWidth: 1))
                            }
                        }
                    }

                    if !badEdges.isEmpty {
                        VStack(alignment: .leading, spacing: BoardMetrics.s2) {
                            HStack {
                                Text("Shared-file blockers you can remove")
                                    .font(mono(Measure.bodySize, weight: .bold))
                                    .foregroundStyle(Ink.sky)
                                Spacer()
                                Button(badEdges.count == 1 ? "[Remove 1 blocker]" : "[Remove \(badEdges.count) blockers]") {
                                    onDismiss()
                                    store.removeStewardBadBlockers(badEdges)
                                }
                                .buttonStyle(.plain)
                                .font(mono(Measure.badgeSize, weight: .semibold))
                                .foregroundStyle(Ink.sky)
                            }
                            Text("These manual blockers were added only because the tickets edit the same file. War Plan already spaces shared-file tickets into separate waves automatically.")
                                .font(mono(Measure.badgeSize))
                                .foregroundStyle(Ink.note)
                                .fixedSize(horizontal: false, vertical: true)
                            ForEach(Array(badEdges.enumerated()), id: \.offset) { _, edge in
                                Text("• \(edge.issueID) waiting on \(edge.blockerID)")
                                    .font(mono(Measure.badgeSize))
                                    .foregroundStyle(Ink.text)
                            }
                        }
                        .padding(8)
                        .background(Ink.canvas)
                        .overlay(Rectangle().stroke(Ink.rule, lineWidth: 1))
                    }

                    if !otherFindings.isEmpty {
                        VStack(alignment: .leading, spacing: BoardMetrics.s2) {
                            Text("Notes to double-check")
                                .font(mono(Measure.bodySize, weight: .bold))
                                .foregroundStyle(Ink.note)
                            ForEach(otherFindings) { finding in
                                let heading: String = switch finding.kind {
                                case "duplicate": "Possible duplicate"
                                case "stale_or_shipped": "Check if already shipped"
                                case "park_as_dream": "Park as dream"
                                default: "Board note"
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(heading): \(finding.ids.joined(separator: ", "))")
                                        .font(mono(Measure.badgeSize, weight: .semibold))
                                        .foregroundStyle(Ink.white)
                                    ForEach(finding.ids, id: \.self) { id in
                                        if let title = store.state?.item(id: id)?.titlePlain, !title.isEmpty {
                                            Text("• \(id): \(title)")
                                                .font(mono(Measure.badgeSize))
                                                .foregroundStyle(Ink.gold)
                                        }
                                    }
                                    if finding.kind == "park_as_dream" {
                                        ForEach(finding.ids, id: \.self) { id in
                                            Button("[Park as dream] \(id)") { store.parkStewardFindingAsDream(id) }
                                                .buttonStyle(.plain)
                                                .foregroundStyle(Ink.sky)
                                                .disabled(store.isMutating)
                                        }
                                    }
                                    Text(finding.summary)
                                        .font(mono(Measure.badgeSize))
                                        .foregroundStyle(Ink.note)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(8)
                                .background(Ink.canvas)
                                .overlay(Rectangle().stroke(Ink.rule, lineWidth: 1))
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 380)
        }
        .padding(BoardMetrics.s3)
        .frame(width: 540)
        .background(Ink.card)
    }
}

// MARK: - Pre-flight

/// One screen: the rows about to be launched, each with the lab, model and
/// level it will start with. Return checks every included row and launches
/// only if every one of them passed; Escape leaves.
struct HolyWarPlanPreflightSheet: View {
    @ObservedObject var store: HolyMannaBoardModeStore
    /// The sheet as it was opened; the store holds the live copy.
    let opened: HolyWarPlanPreflight

    private var preflight: HolyWarPlanPreflight {
        store.warPlanPreflight ?? opened
    }

    var body: some View {
        let preflight = preflight
        let editing = preflight.phase == .editing
        let showRepo = preflight.showsRepoBadges(focusedRoot: store.context.boardRoot)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: BoardMetrics.s1) {
                HStack(spacing: BoardMetrics.s3) {
                    Text(preflight.title)
                        .font(mono(BoardMetrics.headingSize, weight: .semibold))
                        .foregroundStyle(BoardPalette.text)
                    Spacer(minLength: 0)
                    if preflight.rows.count > 1 {
                        // A long wave is trimmed by starting from none.
                        Text("include").foregroundStyle(BoardPalette.faint)
                        ForEach([true, false], id: \.self) { included in
                            Button(included ? "all" : "none") { store.setPreflightAllIncluded(included) }
                                .buttonStyle(.plain)
                                .foregroundStyle(BoardPalette.blue)
                                .disabled(!editing)
                                .accessibilityLabel(included ? "Include every row" : "Include no row")
                        }
                    }
                }
                Text(preflight.subtitle + " · " + preflight.destinationLabel)
                    .foregroundStyle(BoardPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(preflight.destinationHelp)
                if let caution = preflight.earlierWavesCaution {
                    Text(caution).foregroundStyle(BoardPalette.amber)
                }
            }
            .padding(BoardMetrics.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) { Rectangle().fill(BoardPalette.line).frame(height: 1) }

            if let lookup = preflight.lookup, preflight.rows.isEmpty {
                lookupView(lookup)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(preflight.rows.enumerated()), id: \.element.id) { index, row in
                            rowView(row, index: index, editing: editing, showRepo: showRepo)
                        }
                    }
                }
                .frame(maxHeight: Self.listMaximumHeight)
                .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: BoardMetrics.s2) {
                if let notice = preflight.notice {
                    Text(notice)
                        .foregroundStyle(BoardPalette.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: BoardMetrics.s3) {
                    Text("Each worker claims first, then reads its sealed handoff.")
                        .foregroundStyle(BoardPalette.faint)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: BoardMetrics.s2)
                    if preflight.boardTarget != nil {
                        // The way to the item's own board, only when asked.
                        Button(Self.openInBoardTitle) { store.openPreflightItemInBoard() }
                            .buttonStyle(.link)
                            .disabled(!editing)
                            .help("Close this sheet and open the Board on this item")
                    }
                    Button("Cancel") { store.cancelWaveLaunch() }
                        .keyboardShortcut(.cancelAction)
                    Button(preflight.confirmTitle) { store.confirmWaveLaunch() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!preflight.canConfirm)
                }
            }
            .padding(BoardMetrics.s4)
            .overlay(alignment: .top) { Rectangle().fill(BoardPalette.line).frame(height: 1) }
        }
        .font(mono(BoardMetrics.bodySize))
        .foregroundStyle(BoardPalette.text)
        .frame(width: showRepo ? Self.multiRepoWidth : Self.width)
        .background(BoardPalette.surface)
        .background {
            // ⌘W closes the sheet. A sheet is its own key window, so the key
            // would otherwise reach File ▸ Close, which acts on the session
            // behind it, never on the sheet.
            Button("") { store.cancelWaveLaunch() }
                .keyboardShortcut("w", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }

    static let openInBoardTitle = "Open in Board"

    /// A sheet a terminal link opened, before or instead of a launchable
    /// row: the search, the boards to choose from, and the item's state
    /// and the reason it cannot be launched from here.
    private func lookupView(_ lookup: HolyWarPlanItemLookup) -> some View {
        VStack(alignment: .leading, spacing: BoardMetrics.s2) {
            if let progress = lookup.progress {
                HStack(spacing: BoardMetrics.s2) {
                    if lookup.isWorking {
                        ProgressView().controlSize(.small)
                    }
                    Text(progress)
                        .foregroundStyle(lookup.failure == nil ? BoardPalette.muted : BoardPalette.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(lookup.choices) { board in
                Button("\(board.name) · \(board.status)") { store.chooseLookupBoard(board) }
                    .buttonStyle(.plain)
                    .foregroundStyle(BoardPalette.blue)
                    .help(board.root)
                    .accessibilityLabel("Open \(lookup.itemID) on \(board.name)")
            }
            if let status = lookup.statusLine {
                Text(status)
                    .foregroundStyle(BoardPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let refusal = lookup.refusal {
                Text(refusal)
                    .foregroundStyle(BoardPalette.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let warning = lookup.warning {
                Text(warning)
                    .foregroundStyle(BoardPalette.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(BoardMetrics.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static let width: CGFloat = 860
    static let multiRepoWidth: CGFloat = 1_020
    /// Twelve rows before the list scrolls: the sheet stays one screen at
    /// the workspace's minimum window height.
    static let listMaximumHeight: CGFloat = 12 * rowHeight
    static let rowHeight: CGFloat = 34

    private func rowView(
        _ row: HolyWarPlanPreflightRow,
        index: Int,
        editing: Bool,
        showRepo: Bool
    ) -> some View {
        let locked = !editing || row.readiness == .launched
        let repoColor = Ink.color(forBoardTone: row.boardTone)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: BoardMetrics.s2) {
                Toggle("", isOn: Binding(
                    get: { row.included },
                    set: { store.setPreflightIncluded(row.id, $0) }
                ))
                .labelsHidden()
                .toggleStyle(.checkbox)
                .disabled(locked)
                .accessibilityLabel("Include \(row.item.id)")
                Text(row.item.id)
                    .foregroundStyle(BoardPalette.muted)
                    .lineLimit(1)
                    .fixedSize()
                if showRepo {
                    Text("[\(row.boardName)]")
                        .font(mono(Measure.badgeSize, weight: .semibold))
                        .foregroundStyle(repoColor)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, BoardMetrics.s1)
                        .padding(.vertical, 1)
                        .background(repoColor.opacity(0.11))
                        .overlay(Rectangle().stroke(repoColor.opacity(0.45), lineWidth: 1))
                        .help((row.context.remoteHost.map { "\($0):" } ?? "") + (row.context.boardRoot ?? row.boardName))
                }
                Text(row.item.titlePlain)
                    .foregroundStyle(row.included ? BoardPalette.text : BoardPalette.faint)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(row.item.title)
                Picker("Runtime", selection: Binding(
                    get: { row.runtime },
                    set: { store.setPreflightRuntime(row.id, $0) }
                )) {
                    ForEach(HolyMannaWorkerProfile.runtimes) { runtime in
                        Text(runtime.displayName).tag(runtime)
                    }
                }
                .labelsHidden()
                .frame(width: 116)
                .disabled(locked || !row.included)
                TextField(
                    Self.modelPlaceholder(for: row.runtime),
                    text: Binding(get: { row.model }, set: { store.setPreflightModel(row.id, $0) })
                )
                .textFieldStyle(.plain)
                .padding(.horizontal, BoardMetrics.s1)
                .frame(width: 168, height: BoardMetrics.grepFieldHeight)
                .overlay(Rectangle().stroke(BoardPalette.line, lineWidth: 1))
                .disabled(locked || !row.included)
                .help("Model for this worker. Empty uses the runtime's default.")
                Picker("Intelligence level", selection: Binding(
                    get: { row.level },
                    set: { store.setPreflightLevel(row.id, $0) }
                )) {
                    ForEach(HolyMannaWorkerLevel.supported(for: row.runtime)) { level in
                        Text(level.rawValue).tag(level)
                    }
                }
                .labelsHidden()
                .frame(width: 76)
                .disabled(locked || !row.included)
                Text(row.isolation ?? "—")
                    .foregroundStyle(BoardPalette.muted)
                    .lineLimit(1)
                    .frame(width: 66, alignment: .leading)
                    .help("Checkout isolation named by the ticket")
                Text(row.isOverridden ? "changed" : row.source.label)
                    .foregroundStyle(row.isOverridden ? BoardPalette.amber : BoardPalette.faint)
                    .lineLimit(1)
                    .frame(width: 58, alignment: .leading)
                    .help(row.isOverridden ? "Changed on this sheet for this launch only." : row.source.help)
                readinessMark(row.readiness)
                    .frame(width: 64, alignment: .leading)
            }
            .frame(minHeight: Self.rowHeight)
            if case let .refused(reason) = row.readiness {
                problemLine(reason)
            } else if case let .failed(reason) = row.readiness {
                problemLine(reason)
            }
        }
        .padding(.horizontal, BoardMetrics.s4)
        .background(index % 2 == 1 ? BoardPalette.zebra : Color.clear)
    }

    private func problemLine(_ reason: String) -> some View {
        Text(reason)
            .foregroundStyle(BoardPalette.red)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, BoardMetrics.s5)
            .padding(.bottom, BoardMetrics.s2)
    }

    @ViewBuilder
    private func readinessMark(_ readiness: HolyWarPlanPreflightRow.Readiness) -> some View {
        switch readiness {
        case .unchecked: Text("")
        case .checking: Text("checking").foregroundStyle(BoardPalette.muted)
        case .ready: Text("ready").foregroundStyle(BoardPalette.green)
        case .refused: Text("refused").foregroundStyle(BoardPalette.red)
        case .launched: Text("opened").foregroundStyle(BoardPalette.green)
        case .failed: Text("failed").foregroundStyle(BoardPalette.red)
        }
    }

    /// What an empty model field launches: the runtime's own default.
    static func modelPlaceholder(for runtime: HolySessionRuntime) -> String {
        let fallback = HolyMannaWorkerProfile(runtime: runtime).resolvedModel
        return fallback.isEmpty ? "runtime default" : "default: \(fallback)"
    }
}
