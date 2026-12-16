import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Ghostty

/// War Plan's face (mn-4e80f3; a popup since mn-64d75e): which menu item
/// wears ⌘W, that the name it had for a day is gone from everything a person
/// reads, that a row grows to hold its longest cell, and the popup and the
/// pre-flight sheet drawn offscreen. No window is ordered and nothing is
/// launched; the renders exist so the layout can be looked at without the app.
@MainActor
@Suite(.serialized)
struct HolyWarPlanFaceTests {
    typealias IDs = WarPlanFixtures.IDs

    // MARK: The key's label

    @Test func theKeysLabelFollowsTheKey() {
        let (menu, close, warPlan) = Self.menu(closeKey: "w", closeMask: [.command])
        let label = HolyWarPlanMenuKey()

        // At rest: what the shortcut sync left. File ▸ Close has the key.
        #expect(Self.shortcut(close) == "⌘W" && Self.shortcut(warPlan) == "")

        // A workspace owns the key: the label moves, and is never on both.
        label.present(in: menu, workspaceOwnsKey: true)
        #expect(Self.shortcut(close) == "" && Self.shortcut(warPlan) == "⌘W")
        #expect(label.closeLentKey)
        // Asked again with the same answer, nothing changes.
        label.present(in: menu, workspaceOwnsKey: true)
        #expect(Self.shortcut(close) == "" && Self.shortcut(warPlan) == "⌘W")

        // The menu closes, or another window is key: back where it was.
        label.present(in: menu, workspaceOwnsKey: false)
        #expect(Self.shortcut(close) == "⌘W" && Self.shortcut(warPlan) == "")
        #expect(!label.closeLentKey)
        label.present(in: menu, workspaceOwnsKey: false)
        #expect(Self.shortcut(close) == "⌘W" && Self.shortcut(warPlan) == "")
    }

    @Test func aRemappedCloseKeepsItsOwnChord() {
        // close_surface bound elsewhere: there is nothing to borrow, and
        // the workspace still takes bare ⌘W for War Plan.
        let (menu, close, warPlan) = Self.menu(closeKey: "w", closeMask: [.command, .shift])
        let label = HolyWarPlanMenuKey()
        label.present(in: menu, workspaceOwnsKey: true)
        #expect(Self.shortcut(close) == "⇧⌘W" && Self.shortcut(warPlan) == "⌘W")
        #expect(!label.closeLentKey)
        label.present(in: menu, workspaceOwnsKey: false)
        #expect(Self.shortcut(close) == "⇧⌘W" && Self.shortcut(warPlan) == "")

        // No binding at all on Close.
        let (bare, bareClose, bareWarPlan) = Self.menu(closeKey: "", closeMask: [])
        label.present(in: bare, workspaceOwnsKey: true)
        #expect(Self.shortcut(bareClose) == "" && Self.shortcut(bareWarPlan) == "⌘W")
        label.present(in: bare, workspaceOwnsKey: false)
        #expect(Self.shortcut(bareClose) == "" && Self.shortcut(bareWarPlan) == "")
    }

    @Test func aShortcutSyncWhileTheMenuIsOpenIsNotUndone() {
        let (menu, close, warPlan) = Self.menu(closeKey: "w", closeMask: [.command])
        let label = HolyWarPlanMenuKey()
        label.present(in: menu, workspaceOwnsKey: true)
        // The configuration reloads and gives Close a new chord.
        close.keyEquivalent = "x"
        close.keyEquivalentModifierMask = [.command, .option]
        label.present(in: menu, workspaceOwnsKey: false)
        #expect(Self.shortcut(close) == "⌥⌘X" && Self.shortcut(warPlan) == "")

        // A menu with no War Plan item is left exactly as it is.
        let plain = NSMenu(title: "Main")
        let file = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        file.submenu = NSMenu(title: "File")
        let plainClose = NSMenuItem(title: "Close", action: #selector(AppDelegate.close(_:)), keyEquivalent: "w")
        file.submenu?.addItem(plainClose)
        plain.addItem(file)
        label.present(in: plain, workspaceOwnsKey: true)
        #expect(Self.shortcut(plainClose) == "⌘W")
    }

    @Test func theRealMenuBarNeverShowsTheKeyTwiceAndIsLeftAsItWas() throws {
        let mainMenu = try #require(NSApp.mainMenu)
        let warPlan = try #require(HolyWarPlanMenuKey.item(
            in: mainMenu, action: #selector(HolyWorkspaceWindowController.toggleWarPlan(_:))
        ))
        let close = try #require(HolyWarPlanMenuKey.item(in: mainMenu, action: #selector(AppDelegate.close(_:))))
        #expect(warPlan.title == "War Plan" && close.title == "Close")
        let closeAtRest = Self.shortcut(close)
        #expect(Self.shortcut(warPlan) == "")
        #expect(Self.collisions(in: mainMenu).isEmpty)

        // The notifications the menu bar posts drive the same swap. The
        // answer to "does a workspace own the key" is supplied here: the
        // quiet host has no key window.
        let label = HolyWarPlanMenuKey.shared
        label.observeMenuTracking()
        let ownership = label.workspaceOwnsKey
        defer { label.workspaceOwnsKey = ownership }

        label.workspaceOwnsKey = { true }
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: mainMenu)
        #expect(Self.shortcut(warPlan) == "⌘W")
        #expect(Self.shortcut(close) == (closeAtRest == "⌘W" ? "" : closeAtRest))
        #expect(Self.collisions(in: mainMenu).isEmpty)
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: mainMenu)
        #expect(Self.shortcut(warPlan) == "" && Self.shortcut(close) == closeAtRest)

        // Another window is key (a sheet, About): the menu does not move.
        label.workspaceOwnsKey = { false }
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: mainMenu)
        #expect(Self.shortcut(warPlan) == "" && Self.shortcut(close) == closeAtRest)
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: mainMenu)

        // A context menu's tracking is not the menu bar's.
        label.workspaceOwnsKey = { true }
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu(title: "Context"))
        #expect(Self.shortcut(warPlan) == "" && Self.shortcut(close) == closeAtRest)
        #expect(Self.collisions(in: mainMenu).isEmpty)
    }

    // MARK: The name

    @Test func theOldNameIsNowhereAPersonReads() throws {
        let needle = ["watch", "tower"].joined()
        // The menu bar the app loaded.
        var titles: [String] = []
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                titles.append(item.title)
                if let submenu = item.submenu, item.title != "Services" { walk(submenu) }
            }
        }
        walk(try #require(NSApp.mainMenu))
        #expect(titles.contains("War Plan"))
        #expect(titles.filter { $0.localizedCaseInsensitiveContains(needle) }.isEmpty)

        // Every source the app is built from, and the four documents that
        // describe it. The tests and the handoffs are history and may say
        // what the feature used to be called; these may not.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let sources = root.appendingPathComponent("macos/Sources", isDirectory: true)
        let textual: Set<String> = ["swift", "xib", "strings", "xcstrings", "plist", "storyboard", "md", "json"]
        var read = 0
        var residue: [String] = []
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let file as URL in files where textual.contains(file.pathExtension.lowercased()) {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            read += 1
            if text.localizedCaseInsensitiveContains(needle) { residue.append(file.lastPathComponent) }
        }
        #expect(read > 100, "the sources were not found under \(sources.path)")
        for document in ["README.md", "CHANGELOG.md", "docs/holy-ghostty/README.md", "docs/holy-ghostty/engineering-spec.md"] {
            let text = try String(contentsOf: root.appendingPathComponent(document), encoding: .utf8)
            if text.localizedCaseInsensitiveContains(needle) { residue.append(document) }
            #expect(text.contains("War Plan"), "\(document) does not describe War Plan")
        }
        #expect(residue.isEmpty, "the old name is still in: \(residue.sorted().joined(separator: ", "))")
    }

    // MARK: Wrapping

    /// A row is as tall as the words of its longest cell need. A cell held
    /// to one line would leave the row one line tall, whatever it carried.
    @Test func aRowGrowsToHoldEveryWordOfItsLongestCell() throws {
        typealias Plan = HolyWarPlanPresentation
        typealias Measure = HolyWarPlanMetrics
        let title = "Attach, Restore and the menu bar: every door to a session says where it leads, "
            + "keeps its own name whole, and never trades a word for an ellipsis"
        let scope = "Signature dispatch surface: reads `publish_run_plan_batch` through "
            + "macos/Sources/HolyGhostty/Board/HolyWarPlanView.swift, keeps mn-64491c and mn-0b9280 in step, "
            + "and holds the plan's seven columns at every width the workspace window can take, so the "
            + "longest rationale an author writes is on screen in full and no reader has to open the ticket "
            + "to learn what the row is for."
        var row = WarPlanFixtures.row(
            "mn-aaaaa1", title: "[P1][ROSTER] " + title, plain: title,
            blockers: [("mn-bbbbb1", "open"), ("mn-bbbbb2", "open"), ("mn-bbbbb3", "open"), ("mn-bbbbb4", "open")]
        )
        row["dispatch"] = ["runtime": "claude", "rationale": scope]
        row["dispatch_resolved"] = ["actor": "builder", "runtime": "claude", "tier": "flagship", "level": "max",
                                    "isolation": "worktree", "rationale": scope]
        let blockers = (1...4).map { WarPlanFixtures.row("mn-bbbbb\($0)") }
        let state = try WarPlanFixtures.synthetic([row] + blockers)
        let plan = HolyWarPlan.build(state: state, track: nil, grep: "")
        let wave = try #require(plan.waves.last)
        let planRow = try #require(plan.row(id: "mn-aaaaa1"))
        let facts = HolyWarPlanWaveFacts(wave)
        let entry = try #require(Plan.entries(for: plan, foldsFinished: false, search: "", scoped: false)
            .first { $0.id == "mn-aaaaa1" })
        let cells = HolyWarPlanRowCells(
            row: planRow, wave: facts, pickerDefault: .init(runtime: .codex), trackOf: { _ in nil }
        )
        let joiner = "\u{2060}"
        #expect(String(cells.scope.characters).replacingOccurrences(of: joiner, with: "")
            == scope.replacingOccurrences(of: "`", with: ""))

        let regular = NSFont.monospacedSystemFont(ofSize: Measure.bodySize, weight: .regular)
        let bold = NSFont.monospacedSystemFont(ofSize: Measure.bodySize, weight: .bold)
        let lineHeight = ceil(regular.ascender - regular.descender + regular.leading)
        func lines(_ text: String, font: NSFont, column: HolyWarPlanColumn, in widths: HolyWarPlanColumnWidths) -> Int {
            let width = widths.width(column) - 2 * Measure.cellHorizontalPadding
            let box = (text as NSString).boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin], attributes: [.font: font]
            )
            return Int((box.height / lineHeight).rounded())
        }

        for window: CGFloat in [1_600, 1_440, 1_180] {
            let widths = Plan.columnWidths(
                tableWidth: window - 2 * Measure.sideMargin - 2 * Measure.cardPadding - Measure.scrollerGutter
            )
            let view = HolyWarPlanRowView(
                entry: entry, row: planRow, cells: cells, widths: widths, status: .init(),
                actions: .init(claim: {}, openSession: { _ in }, openWorker: { _ in }, launchWave: {})
            )
            let hosting = NSHostingView(rootView: view)
            let height = hosting.fittingSize.height
            let scopeLines = lines(String(cells.scope.characters), font: regular, column: .scope, in: widths)
            let titleLines = lines(String(cells.item.characters), font: bold, column: .item, in: widths)
            let blockedLines = lines(String(cells.blocked.characters), font: regular, column: .blocked, in: widths)
            let needed = CGFloat(max(scopeLines, titleLines, blockedLines)) * lineHeight
                + 2 * Measure.cellVerticalPadding
            #expect(scopeLines >= 4 && titleLines >= 2, "the fixture no longer wraps at \(window) pt")
            #expect(height >= needed,
                    "at \(window) pt the row is \(height) pt tall and its longest cell needs \(needed) pt")
            #expect(abs(hosting.fittingSize.width - widths.total) < 1)
        }
    }

    @Test func operatorDoneUsesTheVisibleSurfacesConfirmationAndInvalidatesTheRow() async throws {
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        store.present(context: WarPlanFixtures.context)
        try await fixture.loaded()
        store.presentWarPlan(context: WarPlanFixtures.context)
        let plan = store.warPlan
        let row = try #require(plan.row(id: IDs.fieldCheck))
        let entry = try #require(HolyWarPlanPresentation.entries(
            for: plan, foldsFinished: false, search: "", scoped: false, expandedCheckWaveIDs: Set(plan.waves.map(\.id))
        ).first { $0.id == row.id })
        let surface = HolyWarPlanView(store: store, onDismiss: {}, onFocusPeer: { _ in false })
        let status = surface.rowStatus(of: row, entry: entry, plan: plan)
        #expect(status.canMarkDone && !status.isMutating)
        let cells = HolyWarPlanRowCells(
            row: row, wave: try #require(entry.wave), pickerDefault: .init(), trackOf: { _ in nil }
        )
        let actions = surface.rowActions(for: row)
        let view = HolyWarPlanRowView(
            entry: entry, row: row, cells: cells,
            widths: HolyWarPlanPresentation.columnWidths(tableWidth: 1_180), status: status, actions: actions
        )
        var protected = status
        protected.canMarkDone = false
        let withoutDone = HolyWarPlanRowView(
            entry: entry, row: row, cells: cells, widths: view.widths, status: protected, actions: actions
        )
        #expect(view != withoutDone, "Equatable rows must redraw when completion eligibility changes")
        actions.markDone()
        #expect(store.pendingMutation == .done(row.id))
        #expect(HolyMannaMutationConfirmation(store: store, isActive: true).isPresented)
        #expect(!HolyMannaMutationConfirmation(store: store, isActive: !store.isWarPlanPresented).isPresented)
        #expect(await fixture.replies.mutations.isEmpty)

        let live = try #require(plan.row(id: IDs.systems))
        #expect(!surface.rowStatus(of: live, entry: entry, plan: plan).canMarkDone)
        // Closing the dialog is cancellation; neither view owns an unconfirmed write.
        store.pendingMutation = nil
        #expect(!HolyMannaMutationConfirmation(store: store, isActive: true).isPresented)
        #expect(await fixture.replies.mutations.isEmpty)
    }

    // MARK: Suspected blockers and live runs (mn-4467a8)

    /// Every pill and the Block control fit the Action column at the
    /// popup's narrowest table; Block goes through the visible surface's
    /// confirmation; and the popup with live runs renders offscreen.
    @Test func suspectedAndLiveRowsFitTheActionColumnAndBlockThroughTheConfirmation() async throws {
        typealias Plan = HolyWarPlanPresentation
        typealias Measure = HolyWarPlanMetrics
        typealias Live = WarPlanFixtures.Live

        // Widths as drawn: monospaced at the badge size, with the pill's
        // tracking and padding and the check's fixed 22 pt beside it.
        let action = Plan.columnWidths(tableWidth: Measure.minimumTableWidth).width(.action)
            - 2 * Measure.cellHorizontalPadding
        func width(_ text: String, weight: NSFont.Weight, tracking: CGFloat = 0) -> CGFloat {
            let font = NSFont.monospacedSystemFont(ofSize: Measure.badgeSize, weight: weight)
            return ceil((text as NSString).size(withAttributes: [.font: font]).width
                + tracking * CGFloat(text.count))
        }
        func pill(_ label: String) -> CGFloat {
            width(label, weight: .bold, tracking: 0.06 * Measure.badgeSize) + 2 * HolyMannaBoardMetrics.s1
        }
        let check: CGFloat = 22 + 6
        let longestBeside = String(repeating: "W", count: Plan.badgeCharactersBesideCheck)
        #expect(pill(longestBeside) + check <= action, "a pill the check stays beside must fit with it")
        #expect(pill(Plan.suspectedBlockerBadge.label) + check > action, "the check must wrap under this pill")
        #expect(!Plan.badgeLeavesRoomForCheck(Plan.suspectedBlockerBadge))
        #expect(Plan.badgeLeavesRoomForCheck(.init(label: "IN PROGRESS", tone: .active)))
        #expect(pill(Plan.suspectedBlockerBadge.label) <= action)
        #expect(pill(Plan.liveRunBadge.label) + check <= action)
        #expect(width("[Block \(Live.export)]", weight: .semibold) <= action)
        #expect(width("[Claim & build]", weight: .semibold) <= action)

        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        await fixture.replies.set(try WarPlanFixtures.liveRunJSON())
        store.toggleWarPlan(context: WarPlanFixtures.context)
        try await fixture.loaded()
        let plan = store.warPlan
        let entries = Plan.entries(for: plan, foldsFinished: true, search: "", scoped: false)
        let surface = HolyWarPlanView(store: store, onDismiss: {}, onFocusPeer: { _ in false })

        // Each row lays out to the table's width, every cell inside its column.
        for id in [Live.live, Live.suspected, Live.blockedLive] {
            let row = try #require(plan.row(id: id))
            let entry = try #require(entries.first { $0.id == row.id })
            let cells = HolyWarPlanRowCells(row: row, wave: try #require(entry.wave), pickerDefault: .init())
            let status = surface.rowStatus(of: row, entry: entry, plan: plan)
            let widths = Plan.columnWidths(tableWidth: Measure.minimumTableWidth)
            let hosting = NSHostingView(rootView: HolyWarPlanRowView(
                entry: entry, row: row, cells: cells, widths: widths, status: status, actions: surface.rowActions(for: row)
            ))
            #expect(abs(hosting.fittingSize.width - widths.total) < 1, "\(id) overflows the table")
        }

        // The blocked live run shows both facts and its Block control.
        let blocked = try #require(plan.row(id: Live.blockedLive))
        let blockedEntry = try #require(entries.first { $0.id == blocked.id })
        let blockedCells = HolyWarPlanRowCells(row: blocked, wave: try #require(blockedEntry.wave), pickerDefault: .init())
        #expect(blockedCells.badge == Plan.suspectedBlockerBadge && blockedCells.secondaryBadge == Plan.liveRunBadge)
        #expect(blockedCells.blockTitle == "[Block \(Live.export)]")
        // A pending write redraws the row with Block disabled.
        let status = surface.rowStatus(of: blocked, entry: blockedEntry, plan: plan)
        var busy = status
        busy.isMutating = true
        let widths = Plan.columnWidths(tableWidth: 1_180)
        let actions = surface.rowActions(for: blocked)
        #expect(HolyWarPlanRowView(entry: blockedEntry, row: blocked, cells: blockedCells, widths: widths,
                                   status: status, actions: actions)
            != HolyWarPlanRowView(entry: blockedEntry, row: blocked, cells: blockedCells, widths: widths,
                                  status: busy, actions: actions))
        actions.blockSuspected()
        #expect(store.pendingMutation == .block(issueID: Live.blockedLive, blockerID: Live.export))
        #expect(HolyMannaMutationConfirmation(store: store, isActive: true).isPresented)
        #expect(await fixture.replies.mutations.isEmpty)
        store.pendingMutation = nil

        // The popup itself, with the live area showing, for a look offscreen.
        let outputDirectory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOLY_WAR_PLAN_RENDER_DIR"]
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("holy-war-plan-render").path)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: HolyWarPlanView.foldKey)
        defer {
            if let previous {
                defaults.set(previous, forKey: HolyWarPlanView.foldKey)
            } else {
                defaults.removeObject(forKey: HolyWarPlanView.foldKey)
            }
        }
        defaults.set(true, forKey: HolyWarPlanView.foldKey)
        for (name, size) in [("popup-live-runs-1180x820", CGSize(width: 1_180, height: 820)),
                             ("popup-live-runs-1600x960", CGSize(width: 1_600, height: 960))] {
            let hosting = NSHostingView(rootView: ZStack {
                WarPlanWorkspaceStandIn()
                HolyWarPlanOverlay(store: store, onDismiss: {}, onFocusPeer: { _ in false })
            })
            hosting.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            defer {
                window.contentView = nil
                window.close()
            }
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            hosting.layoutSubtreeIfNeeded()
            let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: outputDirectory.appendingPathComponent("\(name).png"))
            #expect(png.count > 4_000, "\(name) rendered nothing")
        }
        #expect(fixture.launched.isEmpty)
    }

    // MARK: Renders

    @Test func thePopupAndThePreflightSheetRenderOffscreen() async throws {
        let environment = ProcessInfo.processInfo.environment
        let outputDirectory = URL(fileURLWithPath: environment["HOLY_WAR_PLAN_RENDER_DIR"]
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("holy-war-plan-render").path)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let defaults = UserDefaults.standard
        let foldKey = HolyWarPlanView.foldKey
        let previous = defaults.object(forKey: foldKey)
        defer {
            if let previous { defaults.set(previous, forKey: foldKey) } else { defaults.removeObject(forKey: foldKey) }
        }
        defaults.set(false, forKey: foldKey)

        var written: [String: Int] = [:]
        func render<Content: View>(_ name: String, width: CGFloat, height: CGFloat, _ view: Content) async throws {
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            defer {
                window.contentView = nil
                window.close()
            }
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            hosting.layoutSubtreeIfNeeded()
            let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: outputDirectory.appendingPathComponent("\(name).png"))
            #expect(png.count > 4_000, "\(name) rendered nothing")
            written[name] = png.count
        }
        /// The popup where it is mounted: over a workspace, which shows in
        /// the margin around it.
        func popup(_ store: HolyMannaBoardModeStore) -> some View {
            ZStack {
                WarPlanWorkspaceStandIn()
                HolyWarPlanOverlay(store: store, onDismiss: {}, onFocusPeer: { _ in false })
            }
        }

        // A campaign with a plan author's words in it: tags, reasons that
        // name code, paths and other tickets.
        let campaign = try WarPlanFixtures.json(.firstBuilderClaimed, editRow: WarPlanFixtures.dress)
        let live = try WarPlanStoreFixture()
        defer { live.close() }
        await live.replies.set(campaign)
        live.store.toggleWarPlan(context: WarPlanFixtures.context)
        try await live.loaded()
        #expect(live.store.warPlan.waves.map(\.title) == ["Wave 1", "Wave 2", "Wave 3"])
        try await render("popup-1600x960", width: 1_600, height: 960, popup(live.store))
        try await render("popup-1440x900", width: 1_440, height: 900, popup(live.store))
        try await render("popup-1180x820", width: 1_180, height: 820, popup(live.store))
        // Narrower than seven columns: the table scrolls, the header wraps.
        try await render("popup-920x620", width: 920, height: 620, popup(live.store))
        live.store.warPlanSearch = "codex"
        try await render("popup-search", width: 1_440, height: 900, popup(live.store))
        live.store.warPlanSearch = ""

        // The pre-flight for wave 1, as opened and after a refused check;
        // then one row's own Claim & build.
        live.store.requestWaveLaunch(live.store.warPlan.waves[0])
        let opened = try #require(live.store.warPlanPreflight)
        try await render("preflight-wave-opened", width: HolyWarPlanPreflightSheet.width, height: 260,
                         HolyWarPlanPreflightSheet(store: live.store, opened: opened))
        await live.replies.set(try WarPlanFixtures.json(.firstBuilderClaimed, editRow: { row in
            WarPlanFixtures.dress(&row)
            guard row["id"] as? String == IDs.interface else { return }
            row["status"] = "in_progress"
            row["effective"] = "active"
            row["claimed_by"] = "codex-other-worker"
        }))
        live.store.confirmWaveLaunch()
        try await live.eventually { live.store.warPlanPreflight?.phase == .editing }
        try await render("preflight-wave-refused", width: HolyWarPlanPreflightSheet.width, height: 300,
                         HolyWarPlanPreflightSheet(store: live.store, opened: opened))
        #expect(live.launched.isEmpty)
        live.store.cancelWaveLaunch()
        live.store.requestRowLaunch(try #require(live.store.warPlan.row(id: IDs.unstaffed)))
        let single = try #require(live.store.warPlanPreflight)
        try await render("preflight-one-row", width: HolyWarPlanPreflightSheet.width, height: 220,
                         HolyWarPlanPreflightSheet(store: live.store, opened: single))
        live.store.cancelWaveLaunch()

        // Progress: one finished row with no wave on record, a finished
        // first wave, and live rows behind it. Crossed off in place, then
        // folded with `c`.
        let progress = try WarPlanFixtures.json(.firstBuilderDone, editRow: { row in
            WarPlanFixtures.dress(&row)
            let id = row["id"] as? String ?? ""
            if id == IDs.systems {
                row["dispatch"] = nil
                row["dispatch_resolved"] = nil
            } else if [IDs.interface, IDs.unstaffed].contains(id) {
                row["status"] = "done"
                row["effective"] = "done"
                if id == IDs.unstaffed {
                    row["dispatch"] = ["wave_hint": 1]
                    row["dispatch_resolved"] = ["actor": "builder", "wave_hint": 1]
                }
            } else if id == IDs.explicit {
                row["dispatch"] = ["runtime": "codex", "model": "fixture-explicit-model", "level": "xhigh", "wave_hint": 2]
                row["dispatch_resolved"] = ["actor": "builder", "runtime": "codex", "model": "fixture-explicit-model",
                                            "model_source": "explicit", "level": "xhigh", "isolation": "worktree",
                                            "wave_hint": 2]
            } else if id == IDs.blockedUnstaffed {
                row["status"] = "open"
                row["effective"] = "ready"
                row["blocked_by"] = [String]()
                row["blockers"] = [[String: Any]]()
                row["dispatch"] = ["wave_hint": 2]
                row["dispatch_resolved"] = ["actor": "builder", "runtime": "codex", "tier": "flagship",
                                            "model": "fixture-codex-flagship", "model_source": "staffing_yaml",
                                            "level": "max", "isolation": "worktree", "wave_hint": 2]
            }
        })
        let moving = try WarPlanStoreFixture()
        defer { moving.close() }
        await moving.replies.set(progress)
        moving.store.toggleWarPlan(context: WarPlanFixtures.context)
        try await moving.loaded()
        let folding = moving.store.warPlan
        #expect(folding.waves.map(\.title) == ["Done earlier", "Wave 1", "Wave 2", "Wave 3"])
        #expect(folding.waves.map(\.isFinished) == [true, false, false, false])
        try await render("popup-progress-crossed-off", width: 1_600, height: 960, popup(moving.store))
        defaults.set(true, forKey: foldKey)
        try await render("popup-progress-folded", width: 1_600, height: 960, popup(moving.store))
        defaults.set(false, forKey: foldKey)

        // No board in focus: the popup offers the boards there are.
        let lost = try WarPlanStoreFixture(estate: WarPlanFixtures.estateJSON)
        defer { lost.close() }
        lost.store.toggleWarPlan(context: .init(boardRoot: nil, remoteHost: nil))
        try await lost.eventually { lost.store.estate != nil }
        try await render("popup-choose-board", width: 1_440, height: 900, popup(lost.store))

        print("HOLY_WAR_PLAN_RENDER wrote to \(outputDirectory.path): \(written.keys.sorted())")
        #expect(written.count == 11)
        // Folding the finished waves changes what is drawn.
        #expect(written["popup-progress-crossed-off"] != written["popup-progress-folded"])

        // HOLY_WAR_PLAN_RENDER_STATE_JSON points at a captured
        // `manna state --json`, to look at a real board's plan at its real
        // size. Nothing is asserted about a board this test does not own.
        guard let capturedPath = environment["HOLY_WAR_PLAN_RENDER_STATE_JSON"] else { return }
        let captured = try String(contentsOfFile: capturedPath, encoding: .utf8)
        let capturedState = try JSONDecoder().decode(HolyMannaStatePayload.self, from: Data(captured.utf8))
        let real = try WarPlanStoreFixture()
        defer { real.close() }
        await real.replies.set(captured)
        real.store.toggleWarPlan(context: .init(boardRoot: capturedState.root, remoteHost: nil))
        try await real.loaded()
        let realPlan = real.store.warPlan
        print("HOLY_WAR_PLAN_RENDER real board: \(realPlan.summary); waves "
            + realPlan.waves.map { "\($0.title) \($0.progress) (\($0.cadence))" }.joined(separator: ", "))
        defaults.set(true, forKey: foldKey)
        try await render("real-folded-1600x960", width: 1_600, height: 960, popup(real.store))
        try await render("real-folded-1440x900", width: 1_440, height: 900, popup(real.store))
        try await render("real-folded-1180x820", width: 1_180, height: 820, popup(real.store))
        // A tall window, to read many rows of a real board at once.
        try await render("real-folded-1600x2400", width: 1_600, height: 2_400, popup(real.store))
        defaults.set(false, forKey: foldKey)
        try await render("real-crossed-off-1600x960", width: 1_600, height: 960, popup(real.store))
    }

    @Test func federatedCrossRepoWarPlanAndMixedPreflightRenderOffscreen() async throws {
        let environment = ProcessInfo.processInfo.environment
        let outputDirectory = URL(fileURLWithPath: environment["HOLY_WAR_PLAN_RENDER_DIR"]
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("holy-war-plan-render").path)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let defaults = UserDefaults.standard
        let foldKey = HolyWarPlanView.foldKey
        let previous = defaults.object(forKey: foldKey)
        defer {
            if let previous { defaults.set(previous, forKey: foldKey) } else { defaults.removeObject(forKey: foldKey) }
        }
        defaults.set(false, forKey: foldKey)

        var written: [String: Int] = [:]
        func render<Content: View>(_ name: String, width: CGFloat, height: CGFloat, _ view: Content) async throws {
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            defer {
                window.contentView = nil
                window.close()
            }
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.fittingSize.width <= width + 1, "\(name) overflowed width \(width)")
            let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: outputDirectory.appendingPathComponent("\(name).png"))
            #expect(png.count > 4_000, "\(name) rendered nothing")
            written[name] = png.count
        }
        func popup(_ store: HolyMannaBoardModeStore) -> some View {
            ZStack {
                WarPlanWorkspaceStandIn()
                HolyWarPlanOverlay(store: store, onDismiss: {}, onFocusPeer: { _ in false })
            }
        }

        let campaign = try WarPlanFixtures.federatedCampaign(miGateStatus: "in_progress")
        let federated = try WarPlanStoreFixture()
        defer { federated.close() }
        await federated.replies.set(campaign.holyJSON, forRoot: WarPlanFixtures.holyRoot)
        await federated.replies.set(campaign.agentDoJSON, forRoot: WarPlanFixtures.agentDoRoot)
        federated.store.toggleWarPlan(context: .init(boardRoot: WarPlanFixtures.holyRoot, remoteHost: nil))
        try await federated.loaded()
        federated.store.selectWarPlanActiveCampaignTracks()
        try await federated.eventually {
            federated.store.warPlan.isMultiBoard && !federated.store.isWarPlanRefreshing
        }

        let plan = federated.store.warPlan
        #expect(plan.isMultiBoard)
        #expect(plan.row(id: "mn-08c810")?.isBlockedByCrossBoard == true)
        try await render("federated-1600x960", width: 1_600, height: 960, popup(federated.store))
        try await render("federated-1440x900", width: 1_440, height: 900, popup(federated.store))
        try await render("federated-1180x820", width: 1_180, height: 820, popup(federated.store))

        let wave1 = try #require(plan.waves.first { $0.number == 1 })
        federated.store.requestWaveLaunch(wave1)
        let mixedPreflight = try #require(federated.store.warPlanPreflight)
        #expect(mixedPreflight.isMultiBoard)
        try await render(
            "federated-preflight-mixed",
            width: HolyWarPlanPreflightSheet.multiRepoWidth,
            height: 280,
            HolyWarPlanPreflightSheet(store: federated.store, opened: mixedPreflight)
        )
        federated.store.cancelWaveLaunch()
        #expect(written.count == 4)

        guard let primaryPath = environment["HOLY_WAR_PLAN_RENDER_STATE_JSON"],
              let linkedPath = environment["HOLY_WAR_PLAN_RENDER_LINKED_STATE_JSON"] else { return }
        let primaryRaw = try String(contentsOfFile: primaryPath, encoding: .utf8)
        let linkedRaw = try String(contentsOfFile: linkedPath, encoding: .utf8)
        let primaryDecoded = try JSONDecoder().decode(HolyMannaStatePayload.self, from: Data(primaryRaw.utf8))
        let linkedDecoded = try JSONDecoder().decode(HolyMannaStatePayload.self, from: Data(linkedRaw.utf8))

        let real = try WarPlanStoreFixture()
        defer { real.close() }
        await real.replies.set(primaryRaw, forRoot: primaryDecoded.root)
        await real.replies.set(linkedRaw, forRoot: linkedDecoded.root)
        real.store.toggleWarPlan(context: .init(boardRoot: primaryDecoded.root, remoteHost: nil))
        try await real.loaded()
        real.store.selectWarPlanActiveCampaignTracks()
        try await real.eventually { real.store.warPlan.isMultiBoard && !real.store.isWarPlanRefreshing }
        defaults.set(true, forKey: foldKey)
        try await render("real-federated-folded-1600x960", width: 1_600, height: 960, popup(real.store))
        try await render("real-federated-folded-1440x900", width: 1_440, height: 900, popup(real.store))
        try await render("real-federated-folded-1180x820", width: 1_180, height: 820, popup(real.store))
        defaults.set(false, forKey: foldKey)
        try await render("real-federated-unfolded-1600x1800", width: 1_600, height: 1_800, popup(real.store))
    }

    // MARK: Helpers

    /// File ▸ Close and View ▸ War Plan, as the nib wires them.
    private static func menu(
        closeKey: String,
        closeMask: NSEvent.ModifierFlags
    ) -> (menu: NSMenu, close: NSMenuItem, warPlan: NSMenuItem) {
        let menu = NSMenu(title: "Main")
        let file = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        file.submenu = NSMenu(title: "File")
        let close = NSMenuItem(title: "Close", action: #selector(AppDelegate.close(_:)), keyEquivalent: closeKey)
        close.keyEquivalentModifierMask = closeMask
        file.submenu?.addItem(close)
        let view = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        view.submenu = NSMenu(title: "View")
        let warPlan = NSMenuItem(
            title: "War Plan",
            action: #selector(HolyWorkspaceWindowController.toggleWarPlan(_:)),
            keyEquivalent: ""
        )
        view.submenu?.addItem(warPlan)
        menu.addItem(file)
        menu.addItem(view)
        return (menu, close, warPlan)
    }

    private static func shortcut(_ item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        let mask = item.keyEquivalentModifierMask
        var glyphs = ""
        if mask.contains(.control) { glyphs += "⌃" }
        if mask.contains(.option) { glyphs += "⌥" }
        if mask.contains(.shift) { glyphs += "⇧" }
        if mask.contains(.command) { glyphs += "⌘" }
        return glyphs + item.keyEquivalent.uppercased()
    }

    /// The whole-menu walk HolySessionMenuAndOverflowRetirementTests makes:
    /// every pair of items that carry the same chord.
    private static func collisions(in menu: NSMenu) -> [String] {
        var seen: [String: String] = [:]
        var found: [String] = []
        func walk(_ menu: NSMenu, path: String) {
            for item in menu.items {
                let itemPath = "\(path) > \(item.title)"
                if !item.keyEquivalent.isEmpty {
                    let mods = item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control])
                    let signature = "\(mods.rawValue):\(item.keyEquivalent.lowercased())"
                    if let other = seen[signature] { found.append("\(other) and \(itemPath)") }
                    seen[signature] = itemPath
                }
                if let submenu = item.submenu, item.title != "Services" {
                    walk(submenu, path: itemPath)
                }
            }
        }
        walk(menu, path: "MainMenu")
        return found
    }
}

/// What the popup floats over in a render: a roster and a pane, so the
/// margin around the popup has a workspace showing through it. Like the
/// real workspace, it takes the size it is given: its lines are drawn over
/// two fills and never ask for room of their own.
private struct WarPlanWorkspaceStandIn: View {
    var body: some View {
        HStack(spacing: 0) {
            HolyGhosttyTheme.bgElevated
                .frame(width: 248)
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(0 ..< 28, id: \.self) { index in
                            Text("session \(index + 1)")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.7))
                        }
                    }
                    .padding(.top, 48)
                    .padding(.horizontal, 14)
                    .fixedSize()
                }
                .clipped()
            HolyGhosttyTheme.bg
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(0 ..< 60, id: \.self) { line in
                            Text("$ pane output line \(line + 1) — the terminal stays where it was")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(Color.green.opacity(0.75))
                        }
                    }
                    .padding(12)
                    .fixedSize()
                }
                .clipped()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
