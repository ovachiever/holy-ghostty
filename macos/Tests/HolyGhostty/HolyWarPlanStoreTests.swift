import AppKit
import Foundation
import Testing
@testable import Ghostty

/// War Plan in the Board store (mn-4e80f3; a popup since mn-64d75e): its
/// door, which opens over whatever the workspace shows and changes nothing
/// underneath; the pickers that follow a ticket's staffing; Launch Wave and
/// a row's own Claim & build. Every command goes to a fixture runner fed by
/// the real-core captures; nothing is executed and no worker is opened
/// outside the fixture launcher.
@MainActor
struct HolyWarPlanStoreTests {
    typealias IDs = WarPlanFixtures.IDs
    private let context = WarPlanFixtures.context

    @Test func operatorFieldCheckCompletesInsideWarPlanWithoutOpeningBoardOrWorker() async throws {
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        store.toggleWarPlan(context: context)
        try await fixture.loaded()
        let row = try #require(store.warPlan.row(id: IDs.fieldCheck))
        #expect(HolyWarPlanPresentation.badge(for: row).label == "YOUR CHECK")
        #expect(store.availableMutations(for: row.item).contains(.done(row.id)))
        let view = HolyWarPlanView(store: store, onDismiss: {}, onFocusPeer: { _ in false })
        view.rowActions(for: row).markDone()
        #expect(store.pendingMutation == .done(row.id))
        #expect(await fixture.replies.mutations.isEmpty)
        #expect(store.isWarPlanPresented && !store.isPresented && fixture.launched.isEmpty)

        await fixture.replies.set(try WarPlanFixtures.json(.firstBuilderClaimed, editRow: { item in
            guard item["id"] as? String == IDs.fieldCheck else { return }
            item["status"] = "done"
            item["effective"] = "done"
        }))
        store.confirmPendingMutation()
        try await fixture.eventually { store.warPlan.row(id: IDs.fieldCheck)?.isDone == true }
        #expect(await fixture.replies.mutations.map(\.arguments) == [["manna", "done", row.id]])
        #expect(store.isWarPlanPresented && !store.isPresented && fixture.launched.isEmpty)
        #expect(store.pendingMutation == nil && store.mutationFailure == nil)
    }

    @Test func dismissingWarPlanCancelsCompletionInsteadOfMovingItsDialogToBoard() async throws {
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        store.present(context: context)
        try await fixture.loaded()
        store.presentWarPlan(context: context)
        store.requestMutation(.done(IDs.fieldCheck))
        #expect(store.pendingMutation != nil)
        store.dismissWarPlan()
        #expect(store.pendingMutation == nil && store.isPresented)
        #expect(await fixture.replies.mutations.isEmpty)
    }

    @Test func waveConfirmationRefusesWhenCanonicalLaunchObservationDisappears() async throws {
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        fixture.store.toggleWarPlan(context: context)
        try await fixture.loaded()
        let wave = try #require(fixture.store.warPlan.waves.first { $0.number == 1 })
        fixture.store.requestWaveLaunch(wave)
        try #require(fixture.store.warPlanPreflight != nil)
        await fixture.replies.set(try WarPlanFixtures.json(.firstBuilderClaimed, edit: { $0["dispatch_plan"] = nil }))
        fixture.store.confirmWaveLaunch()
        try await fixture.eventually { fixture.store.warPlanPreflight?.phase == .editing }
        #expect(fixture.launched.isEmpty)
        #expect(await fixture.worktreeCalls.actions.isEmpty)
        #expect(fixture.store.warPlanPreflight?.rows.allSatisfy {
            if case let .refused(reason) = $0.readiness { return reason.contains("launch set") }; return false
        } == true)
    }

    @Test func cleanupParksAnOpenFindingWithOneCanonicalMutation() async throws {
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        await fixture.replies.set(try WarPlanFixtures.json(.firstBuilderClaimed, edit: { payload in
            payload["steward"] = ["present": true, "fresh": true, "findings": [
                ["kind": "park_as_dream", "severity": "warn", "ids": [IDs.interface], "summary": "Future idea."],
            ]]
        }))
        fixture.store.toggleWarPlan(context: context)
        try await fixture.loaded()
        fixture.store.parkStewardFindingAsDream(IDs.interface)
        try await fixture.eventually { !fixture.store.isMutating }
        #expect(fixture.store.pendingMutation == nil)
        #expect(await fixture.replies.mutations.map(\.arguments) == [["manna", "update", IDs.interface, "--type", "dream"]])
        #expect(fixture.launched.isEmpty)
        #expect(await fixture.worktreeCalls.actions.isEmpty)
        fixture.store.parkStewardFindingAsDream(IDs.systems)
        #expect(await fixture.replies.mutations.count == 1)
    }

    @Test func linkedBoardArgumentsUseTheSameStructuredContractLocallyAndOnHostLink() throws {
        let roots = ["/repo with spaces", "/repo with ' 雪"]
        let arguments = ["manna", "state", "--json"] + roots.flatMap { ["--linked", $0] }
        #expect(HolyMannaBoardClient.stateLinkedRoots(arguments) == roots)
        #expect(HolyMannaBoardClient.stateLinkedRoots(["manna", "state", "--json", "--linked", "relative"]) == nil)
        let invocation = try HolyMannaBoardClient.remoteInvocation(arguments: arguments,
            context: .init(boardRoot: "/primary", remoteHost: "macbook"), needsBoardRoot: true, identity: nil)
        #expect(invocation.remoteOperation?.kind == .boardState)
        let encoded = try #require(invocation.remoteOperation?.arguments["linked"])
        #expect(try JSONDecoder().decode([String].self, from: Data(encoded.utf8)) == roots)
        #expect(invocation.remoteOperation?.arguments["mode"] == nil)
    }

    // MARK: The door

    @Test func warPlanDoorOpensOverWhateverIsShowingAndChangesNothingUnderneath() async throws {
        let fixture = try WarPlanStoreFixture()
        let store = fixture.store
        defer { fixture.close() }

        // Over the terminal: the popup opens. The Board face does not.
        #expect(store.warPlanArrival == nil)
        store.toggleWarPlan(context: context)
        #expect(store.isWarPlanPresented && !store.isPresented)
        #expect(fixture.warPlanPresentations == [true])
        // Nothing to arrive at until the board has been read.
        #expect(store.warPlanArrival == nil)
        try await fixture.loaded()
        #expect(store.warPlan.total == 8)

        // An arrival is a board and a track. A refresh is not one.
        let arrival = try #require(store.warPlanArrival)
        let readsBefore = fixture.readCount
        store.requestStateRefresh(force: true)
        try await fixture.reads(atLeast: readsBefore + 1)
        #expect(store.warPlanArrival == arrival)
        store.warPlanTrackFilter = IDs.track
        #expect(store.warPlanArrival != nil && store.warPlanArrival != arrival)
        #expect(store.warPlan.total == 8)
        store.warPlanTrackFilter = HolyMannaBoardPresentation.untrackedFilter
        #expect(store.warPlan.isEmpty)
        store.warPlanTrackFilter = nil

        // The popup's search and track are its own. The Board's stay as
        // they were, and the Board's stay out of the plan.
        store.warPlanSearch = "interface"
        #expect(store.warPlan.waves.flatMap(\.rows).map(\.id) == [IDs.interface])
        #expect(store.warPlan.total == 8)
        #expect(store.grep.isEmpty && store.trackFilter == nil)
        store.warPlanSearch = ""
        store.grep = "plumbing"
        store.trackFilter = HolyMannaBoardPresentation.untrackedFilter
        #expect(store.warPlan.waves.flatMap(\.rows).count == 8)
        store.grep = ""
        store.trackFilter = nil

        // The same key closes it, and nothing else was ever presented.
        store.toggleWarPlan(context: context)
        #expect(!store.isWarPlanPresented && !store.isPresented)
        #expect(store.warPlanArrival == nil)
        #expect(fixture.warPlanPresentations == [true, false])
        #expect(fixture.boardPresentations.isEmpty)

        // Over the Board: the Board stays up, on the tab it was on, with
        // the selection and the search it had.
        store.present(context: context)
        try await fixture.loaded()
        store.selectSheet(.coordination)
        store.selectItem(IDs.followUp)
        store.grep = "plumbing"
        store.toggleWarPlan(context: context)
        #expect(store.isWarPlanPresented && store.isPresented)
        #expect(store.surface == .board && store.selectedSheet == .coordination)
        #expect(store.selectedItemID == IDs.followUp && store.grep == "plumbing")
        #expect(store.warPlanSearch.isEmpty && store.warPlan.total == 8)
        store.toggleWarPlan(context: context)
        #expect(!store.isWarPlanPresented && store.isPresented)
        #expect(store.selectedSheet == .coordination && store.selectedItemID == IDs.followUp)
        #expect(fixture.boardPresentations == [true])

        // The Board's own door is the Board's: ⌘B never opens the popup,
        // and leaving the Board never closes it.
        store.toggle(context: context)
        #expect(!store.isPresented && !store.isWarPlanPresented)
        store.toggle(context: context)
        #expect(store.isPresented && !store.isWarPlanPresented && store.selectedSheet == .coordination)
        store.presentWarPlan(context: context)
        store.dismiss()
        #expect(store.isWarPlanPresented && !store.isPresented)
        // Asked to open twice, it is open once.
        store.presentWarPlan(context: context)
        #expect(fixture.warPlanPresentations == [true, false, true, false, true])
        store.dismissWarPlan()
        store.dismissWarPlan()
        #expect(fixture.warPlanPresentations == [true, false, true, false, true, false])
    }

    @Test func thePopupReadsCoordObservationsKeepsItsBoardLiveAndStopsWhenItCloses() async throws {
        let fixture = try WarPlanStoreFixture()
        let store = fixture.store
        defer { fixture.close() }
        // What the core answers a fast read with: the board, and none of
        // the coordination only the full read gathers.
        await fixture.replies.set(try WarPlanFixtures.json(.firstBuilderClaimed, edit: { payload in
            payload["peers"] = [[String: Any]]()
            payload["attention"] = [String: Int]()
            payload["coord"] = [String: Any]()
        }))

        store.toggleWarPlan(context: context)
        try await fixture.loaded()
        #expect(store.isLive && store.isCoordinationLoaded)
        // The popup lists items and reads no coordination: alone on screen,
        // every read it asks for is the fast one.
        let readsBefore = fixture.readCount
        store.requestStateRefresh(force: true)
        try await fixture.reads(atLeast: readsBefore + 1)
        #expect(fixture.readModes.count >= 2 && fixture.readModes.allSatisfy { $0 == .full })
        store.dismissWarPlan()
        #expect(!store.isLive)

        // The Board opened afterwards still gets its coordination: the
        // popup's fast reads do not stand in for the Board's full one.
        store.present(context: context)
        try await fixture.loaded()
        #expect(store.isCoordinationLoaded && fixture.readModes.contains(.full))
        #expect(store.isLive)

        // The popup over the Board, then the Board gone from under it: the
        // board is still being kept current until the popup closes too.
        store.presentWarPlan(context: context)
        store.dismiss()
        #expect(store.isWarPlanPresented && store.isLive)
        store.dismissWarPlan()
        #expect(!store.isLive)
        // And the other way round: the popup closing leaves the Board live.
        store.present(context: context)
        store.presentWarPlan(context: context)
        store.dismissWarPlan()
        #expect(store.isPresented && store.isLive)
    }

    @Test func withNoBoardInFocusThePopupOffersTheBoardsAndOpensTheChosenOnesPlan() async throws {
        let fixture = try WarPlanStoreFixture(estate: WarPlanFixtures.estateJSON)
        let store = fixture.store
        defer { fixture.close() }
        let nowhere = HolyMannaBoardContext(boardRoot: nil, remoteHost: nil)

        // No board to layer: the popup still opens, on the list of boards.
        store.toggleWarPlan(context: nowhere)
        #expect(store.isWarPlanPresented && !store.isPresented)
        #expect(store.context.boardRoot == nil && store.state == nil && store.warPlan.isEmpty)
        #expect(store.warPlanArrival == nil)
        try await fixture.eventually { store.estate != nil }
        let board = try #require(store.sortedEstateBoards.first)
        #expect(board.root == WarPlanFixtures.root)

        // A board chosen there is the plan the popup shows. A track picked
        // on another board is not carried to this one.
        store.warPlanTrackFilter = "mn-elsewhere"
        store.selectWarPlanBoard(board)
        #expect(store.context.boardRoot == WarPlanFixtures.root && store.warPlanTrackFilter == nil)
        #expect(store.isWarPlanPresented && !store.isPresented)
        try await fixture.loaded()
        #expect(store.warPlan.total == 8 && store.warPlanArrival != nil)
        store.toggleWarPlan(context: nowhere)
        #expect(!store.isWarPlanPresented)

        // Over the Board's estate table, the Board follows to the same board.
        let estate = try WarPlanStoreFixture(estate: WarPlanFixtures.estateJSON)
        defer { estate.close() }
        estate.store.present(context: nowhere)
        #expect(estate.store.surface == .estate)
        estate.store.toggleWarPlan(context: nowhere)
        #expect(estate.store.isWarPlanPresented && estate.store.surface == .estate)
        try await estate.eventually { estate.store.estate != nil }
        estate.store.selectWarPlanBoard(try #require(estate.store.sortedEstateBoards.first))
        #expect(estate.store.surface == .board && estate.store.isPresented && estate.store.isWarPlanPresented)
        try await estate.loaded()
        #expect(estate.store.warPlan.total == 8)

        // A board that cannot be read: the popup is up, says so, and has
        // the boards to offer instead.
        let unreadable = try WarPlanStoreFixture(estate: WarPlanFixtures.estateJSON)
        defer { unreadable.close() }
        await unreadable.replies.set(#"{"success":false,"error":"Storage not initialized"}"#)
        unreadable.store.toggleWarPlan(context: context)
        try await unreadable.eventually { unreadable.store.boardFailure != nil }
        #expect(unreadable.store.isWarPlanPresented && unreadable.store.state == nil)
        #expect(!unreadable.store.isPresented)
        try await unreadable.eventually { unreadable.store.estate != nil }
    }

    @Test func slashTakesTheSearchAndEscapeClearsItBeforeItClosesAnything() throws {
        let fixture = try WarPlanStoreFixture()
        let store = fixture.store
        defer { fixture.close() }
        store.toggleWarPlan(context: context)

        #expect(store.warPlanSearchFocusRequest == 0)
        store.requestWarPlanSearchFocus()
        #expect(store.warPlanSearchFocusRequest == 1)
        // The Board's own search field was not asked.
        #expect(store.grepFocusRequest == 0)

        // Escape with the search focused clears it and keeps the popup.
        store.warPlanSearch = "plumbing"
        store.isWarPlanSearchFocused = true
        #expect(store.consumeWarPlanEscape())
        #expect(store.warPlanSearch.isEmpty && !store.isWarPlanSearchFocused && store.isWarPlanPresented)
        // With nothing focused the key is not the search's to take.
        #expect(!store.consumeWarPlanEscape())
        // Closing the popup lets go of the search field.
        store.isWarPlanSearchFocused = true
        store.dismissWarPlan()
        #expect(!store.isWarPlanSearchFocused)
    }

    // MARK: Pickers

    @Test func aStaffedTicketSetsThePickersAndNothingItSetsIsSaved() async throws {
        let fixture = try WarPlanStoreFixture()
        let store = fixture.store
        let defaults = fixture.defaults
        defer { fixture.close() }
        // The user's own habit: Codex at low with a model of their choosing.
        store.workerRuntime = .codex
        store.workerLevel = .low
        store.workerModel = "habit-model"
        let saved = fixture.savedPickers()

        store.present(context: context)
        try await fixture.loaded()

        // A ticket nobody staffed leaves the pickers alone.
        store.selectItem(IDs.unstaffed)
        #expect(store.snappedStaffing == nil)
        #expect(store.workerRuntime == .codex && store.workerLevel == .low && store.workerModel == "habit-model")

        // A staffed ticket sets all three, and the saved habit is untouched.
        store.selectItem(IDs.interface)
        #expect(store.workerRuntime == .claude)
        #expect(store.workerModel == "fixture-claude-flagship")
        #expect(store.workerLevel == .high)
        #expect(store.snappedStaffing?.label == "claude · flagship · high")
        #expect(fixture.savedPickers() == saved)

        // An audible over the ticket's staffing is for this launch only.
        store.workerLevel = .max
        store.workerModel = "audible-model"
        #expect(fixture.savedPickers() == saved)
        #expect(defaults.string(forKey: "holy.board.worker.claude.level") == nil)
        #expect(defaults.string(forKey: "holy.board.worker.claude.model") == nil)
        // A refresh that changes nothing about the staffing keeps the audible.
        let readsBeforeRefresh = fixture.readCount
        store.requestStateRefresh(force: true)
        try await fixture.reads(atLeast: readsBeforeRefresh + 1)
        #expect(store.workerLevel == .max && store.workerModel == "audible-model")

        // Another staffed ticket: its own staffing, Antigravity held to xhigh.
        store.selectItem(IDs.followUp)
        #expect(store.workerRuntime == .antigravity && store.workerLevel == .xhigh)
        #expect(store.workerModel == "fixture-agy-flagship")
        // Back to the first: the ticket's staffing again, not the audible.
        store.selectItem(IDs.interface)
        #expect(store.workerLevel == .high && store.workerModel == "fixture-claude-flagship")

        // An owner's check names no lab, and an unstaffed ticket none at
        // all: both hand the pickers back to the saved habit.
        store.selectItem(IDs.fieldCheck)
        #expect(store.snappedStaffing == nil)
        #expect(store.workerRuntime == .codex && store.workerLevel == .low && store.workerModel == "habit-model")
        store.selectItem(IDs.explicit)
        #expect(store.workerModel == "fixture-explicit-model" && store.workerLevel == .xhigh)
        store.selectItem(IDs.unstaffed)
        #expect(store.workerRuntime == .codex && store.workerLevel == .low && store.workerModel == "habit-model")
        #expect(fixture.savedPickers() == saved)

        // With the pickers back on the habit, a change is saved as before.
        store.workerLevel = .med
        #expect(defaults.string(forKey: "holy.board.worker.codex.level") == "med")
    }

    @Test func aRowsOwnButtonLaunchesThatRowsStaffing() async throws {
        let fixture = try WarPlanStoreFixture()
        let store = fixture.store
        defer { fixture.close() }
        store.workerRuntime = .codex
        store.workerLevel = .low
        store.present(context: context)
        try await fixture.loaded()

        // Another row is selected when a staffed row's button is pressed.
        store.selectItem(IDs.unstaffed)
        let interface = try #require(store.state?.item(id: IDs.interface))
        store.requestWorker(interface)
        #expect(store.selectedItemID == IDs.interface)
        #expect(store.pendingDispatch?.profile
            == .init(runtime: .claude, model: "fixture-claude-flagship", level: .high))
        store.pendingDispatch = nil

        // And the unstaffed row's button launches the saved habit.
        let unstaffed = try #require(store.state?.item(id: IDs.unstaffed))
        store.requestWorker(unstaffed)
        #expect(store.selectedItemID == IDs.unstaffed)
        #expect(store.pendingDispatch?.profile == .init(runtime: .codex, model: "", level: .low))
    }

    // MARK: Launch Wave

    @Test func preflightListsTheWavesUnlockedBuildersWithTheirStaffing() async throws {
        let fixture = try WarPlanStoreFixture()
        let store = fixture.store
        defer { fixture.close() }
        store.workerRuntime = .codex
        store.workerLevel = .low
        store.workerModel = "habit-model"
        store.toggleWarPlan(context: context)
        try await fixture.loaded()
        // The pickers show a staffed ticket; the unstaffed row must still
        // start from the saved habit, not from what the pickers show.
        store.selectItem(IDs.interface)
        let plan = store.warPlan

        store.requestWaveLaunch(plan.waves[0])
        let first = try #require(store.warPlanPreflight)
        #expect(first.scope == .wave(1) && first.context == context && first.phase == .editing)
        // The claimed row is not offered.
        #expect(first.rows.map(\.id) == [IDs.interface, IDs.unstaffed])
        #expect(first.rows[0].source == .ticket)
        #expect(first.rows[0].profile == .init(runtime: .claude, model: "fixture-claude-flagship", level: .high))
        #expect(first.rows[0].isolation == "checkout")
        #expect(first.rows[1].source == .pickers)
        #expect(first.rows[1].profile == .init(runtime: .codex, model: "habit-model", level: .low))
        #expect(first.skipped.isEmpty && first.openBefore == 0)
        store.cancelWaveLaunch()
        #expect(store.warPlanPreflight == nil)

        // Wave 2: the review is named and left out; the blocked rows are absent.
        store.requestWaveLaunch(plan.waves[1])
        let second = try #require(store.warPlanPreflight)
        #expect(second.rows.map(\.id) == [IDs.followUp])
        #expect(second.rows[0].profile == .init(runtime: .antigravity, model: "fixture-agy-flagship", level: .xhigh))
        #expect(second.skipped == ["1 lead review"])
        #expect(second.openBefore == 3)
        store.cancelWaveLaunch()

        // Wave 3 holds only the owner's check: no sheet, and a reason.
        store.requestWaveLaunch(plan.waves[2])
        #expect(store.warPlanPreflight == nil)
        #expect(store.dispatchNotice == "Wave 3 has no unlocked builder rows to launch.")
        #expect(fixture.launched.isEmpty)
        #expect(await fixture.worktreeCalls.actions.isEmpty)
    }

    @Test func aRowsClaimAndBuildOpensTheSameSheetOneRowLong() async throws {
        let fixture = try WarPlanStoreFixture()
        let store = fixture.store
        defer { fixture.close() }
        store.workerRuntime = .codex
        store.workerLevel = .low
        store.workerModel = "habit-model"
        store.toggleWarPlan(context: context)
        try await fixture.loaded()
        let plan = store.warPlan
        func row(_ id: String) throws -> HolyWarPlanRow {
            let found = plan.row(id: id)
            return try #require(found)
        }
        // The popup has no inspector and no selection: a row's staffing is
        // read from the row, whatever the Board's pickers show.
        store.selectItem(IDs.followUp)

        // A staffed row: its ticket's lab, model and level, on the sheet.
        store.requestRowLaunch(try row(IDs.interface))
        let staffed = try #require(store.warPlanPreflight)
        #expect(staffed.scope == .item(IDs.interface) && staffed.wave == nil && staffed.context == context)
        #expect(staffed.title == "Claim & build \(IDs.interface)" && staffed.subtitle == "Interface craft")
        #expect(staffed.rows.map(\.id) == [IDs.interface])
        #expect(staffed.rows[0].source == .ticket)
        #expect(staffed.rows[0].profile == .init(runtime: .claude, model: "fixture-claude-flagship", level: .high))
        #expect(staffed.skipped.isEmpty && staffed.openBefore == 0 && staffed.earlierWavesCaution == nil)
        // The row can be moved to another lab there, as on a wave's sheet.
        store.setPreflightRuntime(IDs.interface, .codex)
        #expect(store.warPlanPreflight?.rows[0].profile
            == .init(runtime: .codex, model: "fixture-codex-flagship", level: .high))
        store.cancelWaveLaunch()
        #expect(fixture.launched.isEmpty)
        #expect(await fixture.worktreeCalls.actions.isEmpty)

        // A row in a later wave says what is still open ahead of it.
        store.requestRowLaunch(try row(IDs.followUp))
        #expect(store.warPlanPreflight?.openBefore == 3)
        #expect(store.warPlanPreflight?.earlierWavesCaution == "3 rows are still open in earlier waves.")
        store.cancelWaveLaunch()

        // An unstaffed row starts from the saved habit, and Return starts it.
        store.requestRowLaunch(try row(IDs.unstaffed))
        #expect(store.warPlanPreflight?.rows[0].source == .pickers)
        #expect(store.warPlanPreflight?.rows[0].profile == .init(runtime: .codex, model: "habit-model", level: .low))
        store.confirmWaveLaunch()
        try await fixture.eventually { store.warPlanPreflight == nil }
        #expect(fixture.launched.map(\.note) == [IDs.unstaffed])
        #expect(store.toast == "Worker opened for \(IDs.unstaffed) · waiting for claim.")
        #expect(store.dispatchFeedback(for: IDs.unstaffed)?.isWaiting == true)
        // The row is not offered a second worker while the first boots.
        store.requestRowLaunch(try row(IDs.unstaffed))
        #expect(store.warPlanPreflight == nil)
        #expect(store.dispatchNotice == "Dispatched; waiting for the worker's claim.")

        // A review and an owner's check open no worker from the plan; a
        // claimed row and a blocked row are refused in the board's words.
        store.requestRowLaunch(try row(IDs.review))
        #expect(store.warPlanPreflight == nil)
        #expect(store.dispatchNotice == "\(IDs.review) is lead review: no worker is opened for it from the plan.")
        store.requestRowLaunch(try row(IDs.fieldCheck))
        #expect(store.dispatchNotice == "\(IDs.fieldCheck) is your check: no worker is opened for it from the plan.")
        store.requestRowLaunch(try row(IDs.systems))
        #expect(store.warPlanPreflight == nil && store.dispatchNotice?.contains("active") == true)
        store.requestRowLaunch(try row(IDs.explicit))
        #expect(store.warPlanPreflight == nil)
        // In words, never the core's snake_case reason.
        #expect(store.dispatchNotice?.hasPrefix("\(IDs.explicit) cannot be launched yet: Waiting on unfinished blockers: ") == true)
        #expect(store.dispatchNotice?.contains("_") == false)
        #expect(fixture.launched.count == 1)
    }

    // MARK: Suspected blockers and live runs (mn-4467a8)

    @Test func aLiveRunLaunchesFromItsOwnClaimAndBuildAndNeverFromTheWave() async throws {
        typealias Live = WarPlanFixtures.Live
        let fixture = try WarPlanStoreFixture()
        let store = fixture.store
        defer { fixture.close() }
        await fixture.replies.set(try WarPlanFixtures.liveRunJSON())
        store.toggleWarPlan(context: context)
        try await fixture.loaded()
        let wave = try #require(store.warPlan.waves.first { $0.number == 1 })

        // The wave's sheet holds only the builder and names the live run it leaves.
        store.requestWaveLaunch(wave)
        let waveSheet = try #require(store.warPlanPreflight)
        #expect(waveSheet.rows.map(\.id) == [Live.export])
        #expect(waveSheet.skipped == ["1 live run · launch individually"])
        store.cancelWaveLaunch()

        // The live run's own Claim & build: a one-row sheet, and Return starts it.
        let live = try #require(store.warPlan.row(id: Live.live))
        let surface = HolyWarPlanView(store: store, onDismiss: {}, onFocusPeer: { _ in false })
        let entry = HolyWarPlanTableEntry(id: live.id, kind: .row(live), wave: HolyWarPlanWaveFacts(wave))
        #expect(surface.rowStatus(of: live, entry: entry, plan: store.warPlan).refusal == nil)
        surface.rowActions(for: live).claim()
        let single = try #require(store.warPlanPreflight)
        #expect(single.scope == .item(Live.live) && single.wave == nil && single.rows.map(\.id) == [Live.live])
        store.confirmWaveLaunch()
        try await fixture.eventually { store.warPlanPreflight == nil }
        #expect(fixture.launched.map(\.note) == [Live.live])
        #expect(fixture.launched.first?.workingDirectory == WarPlanFixtures.root + "/.dev/worktrees/manna-" + live.id)

        // An unblocked maintenance builder launches the same way.
        store.requestRowLaunch(try #require(store.warPlan.row(id: Live.maintenance)))
        #expect(store.warPlanPreflight?.rows.map(\.id) == [Live.maintenance])
        store.confirmWaveLaunch()
        try await fixture.eventually { store.warPlanPreflight == nil }
        #expect(fixture.launched.map(\.note) == [Live.live, Live.maintenance])

        // Held rows are refused before any sheet, in words.
        let refusals: [(String, String)] = [
            (Live.suspected, "\(Live.suspected) cannot be launched yet: Steward suspects a missing blocker (\(Live.export)). Block it first."),
            (Live.blockedLive, "\(Live.blockedLive) cannot be launched yet: Steward suspects a missing blocker (\(Live.export)). Block it first."),
            (Live.blockedMaintenance, "\(Live.blockedMaintenance) cannot be launched yet: Waiting on unfinished blockers: \(Live.export)."),
            (Live.staleLive, "\(Live.staleLive) cannot be launched yet: Steward has not catalogued this item yet."),
        ]
        for (id, words) in refusals {
            let held = try #require(store.warPlan.row(id: id))
            let heldEntry = HolyWarPlanTableEntry(id: held.id, kind: .row(held), wave: HolyWarPlanWaveFacts(wave))
            #expect(surface.rowStatus(of: held, entry: heldEntry, plan: store.warPlan).refusal == words)
            store.requestRowLaunch(held)
            #expect(store.warPlanPreflight == nil)
            #expect(store.dispatchNotice == words)
        }
        #expect(fixture.launched.count == 2)
    }

    @Test func aRowsBlockRecordsStewardsSuspicionOnItsOwnBoardThroughTheConfirmation() async throws {
        typealias Live = WarPlanFixtures.Live
        let fixture = try WarPlanStoreFixture()
        let store = fixture.store
        defer { fixture.close() }
        await fixture.replies.set(try WarPlanFixtures.liveRunJSON())
        store.toggleWarPlan(context: context)
        try await fixture.loaded()
        let surface = HolyWarPlanView(store: store, onDismiss: {}, onFocusPeer: { _ in false })

        // One suggestion: one `manna block`, after the standard confirmation.
        surface.rowActions(for: try #require(store.warPlan.row(id: Live.blockedLive))).blockSuspected()
        #expect(store.pendingMutation == .block(issueID: Live.blockedLive, blockerID: Live.export))
        #expect(await fixture.replies.mutations.isEmpty)
        await fixture.replies.set(try WarPlanFixtures.liveRunJSON(stage: .recorded))
        store.confirmPendingMutation()
        try await fixture.eventually { !store.isMutating && store.warPlan.row(id: Live.blockedLive)?.blockerRefs.isEmpty == false }
        let block = await fixture.replies.mutations
        #expect(block.map(\.arguments) == [["manna", "block", Live.blockedLive, Live.export]])
        #expect(block.map(\.currentDirectoryPath) == [WarPlanFixtures.root])
        let recorded = try #require(store.warPlan.row(id: Live.blockedLive))
        #expect(recorded.suspectedMissingBlockers.isEmpty && recorded.section == .waiting)
        #expect(HolyWarPlanPresentation.blockControlTitle(for: recorded) == nil)

        // Several suggestions on one row: one batch, still confirmed first.
        surface.rowActions(for: try #require(store.warPlan.row(id: Live.doubleSuspect))).blockSuspected()
        #expect(store.pendingMutation == .applyBlockers([
            .init(issueID: Live.doubleSuspect, blockerID: Live.export),
            .init(issueID: Live.doubleSuspect, blockerID: Live.live),
        ]))
        store.pendingMutation = nil
        #expect(await fixture.replies.mutations.count == 1)
        #expect(fixture.launched.isEmpty)
        #expect(await fixture.worktreeCalls.actions.isEmpty)
    }

    @Test func aLinkedBoardsRowBlocksOnThatBoardNotTheOneInFocus() async throws {
        let campaign = try WarPlanFixtures.federatedCampaign(miGateStatus: "open")
        var agentDo = try #require(
            try JSONSerialization.jsonObject(with: Data(campaign.agentDoJSON.utf8)) as? [String: Any]
        )
        let rationale = "The wake contract reads the review gate's approval record."
        agentDo["steward"] = ["present": true, "fresh": true, "missing_blockers": [
            ["id": "mn-88d1ac", "blocked_by": "mn-5e2dcf", "rationale": rationale],
        ]]
        let agentDoJSON = try #require(String(bytes: try JSONSerialization.data(withJSONObject: agentDo), encoding: .utf8))
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        await fixture.replies.set(campaign.holyJSON, forRoot: WarPlanFixtures.holyRoot)
        await fixture.replies.set(agentDoJSON, forRoot: WarPlanFixtures.agentDoRoot)
        store.warPlanSelectedTracks = ["mn-dff267"]
        store.toggleWarPlan(context: .init(boardRoot: WarPlanFixtures.holyRoot, remoteHost: nil))
        try await fixture.eventually { store.warPlan.isMultiBoard && !store.isWarPlanRefreshing }

        let row = try #require(store.warPlan.row(id: "mn-88d1ac"))
        #expect(row.boardName == "agent-do")
        #expect(row.suspectedMissingBlockers.map(\.rationale) == [rationale])
        #expect(HolyWarPlanPresentation.blockControlTitle(for: row) == "[Block mn-5e2dcf]")
        // The holy-ghostty rows know nothing of agent-do's suggestions.
        #expect(store.warPlan.waves.flatMap(\.rows).filter { $0.boardName != "agent-do" }
            .allSatisfy { $0.suspectedMissingBlockers.isEmpty })

        let surface = HolyWarPlanView(store: store, onDismiss: {}, onFocusPeer: { _ in false })
        surface.rowActions(for: row).blockSuspected()
        #expect(store.pendingMutation == .block(issueID: "mn-88d1ac", blockerID: "mn-5e2dcf"))
        store.confirmPendingMutation()
        try await fixture.eventually { !store.isMutating }
        let mutations = await fixture.replies.mutations
        #expect(mutations.map(\.arguments) == [["manna", "block", "mn-88d1ac", "mn-5e2dcf"]])
        #expect(mutations.map(\.currentDirectoryPath) == [WarPlanFixtures.agentDoRoot])
        #expect(fixture.launched.isEmpty)
        #expect(await fixture.worktreeCalls.actions.isEmpty)
    }

    @Test func sheetEditsMoveLabsAndClearAStaleCheck() async throws {
        let fixture = try WarPlanStoreFixture()
        let store = fixture.store
        defer { fixture.close() }
        store.workerRuntime = .codex
        store.workerLevel = .low
        store.workerModel = "habit-codex"
        store.workerRuntime = .claude
        store.workerLevel = .med
        store.workerModel = "habit-claude"
        store.workerRuntime = .codex
        store.toggleWarPlan(context: context)
        try await fixture.loaded()
        store.requestWaveLaunch(store.warPlan.waves[0])

        // A staffed row moved to another lab takes the policy's model.
        store.setPreflightRuntime(IDs.interface, .codex)
        var row = try #require(store.warPlanPreflight?.rows.first { $0.id == IDs.interface })
        #expect(row.profile == .init(runtime: .codex, model: "fixture-codex-flagship", level: .high))
        #expect(row.isOverridden)
        store.setPreflightRuntime(IDs.interface, .claude)
        row = try #require(store.warPlanPreflight?.rows.first { $0.id == IDs.interface })
        #expect(!row.isOverridden)

        // An unstaffed row moved to another lab takes the saved habit there.
        store.setPreflightRuntime(IDs.unstaffed, .claude)
        row = try #require(store.warPlanPreflight?.rows.first { $0.id == IDs.unstaffed })
        #expect(row.profile == .init(runtime: .claude, model: "habit-claude", level: .med))

        // A level is held to the row's lab, and a typed model is kept.
        store.setPreflightRuntime(IDs.unstaffed, .antigravity)
        store.setPreflightLevel(IDs.unstaffed, .max)
        store.setPreflightModel(IDs.unstaffed, "typed-model")
        row = try #require(store.warPlanPreflight?.rows.first { $0.id == IDs.unstaffed })
        #expect(row.runtime == .antigravity && row.level == .xhigh && row.model == "typed-model")

        store.setPreflightIncluded(IDs.interface, false)
        #expect(store.warPlanPreflight?.pendingCount == 1)
        #expect(store.warPlanPreflight?.confirmTitle == "Check & launch 1 worker")
        // A long wave is trimmed from none; Return has nothing to start.
        store.setPreflightAllIncluded(false)
        #expect(store.warPlanPreflight?.pendingCount == 0)
        #expect(store.warPlanPreflight?.canConfirm == false)
        store.confirmWaveLaunch()
        #expect(store.warPlanPreflight?.phase == .editing)
        store.setPreflightAllIncluded(true)
        #expect(store.warPlanPreflight?.rows.map(\.included) == [true, true])
        // Nothing here launches anything.
        #expect(fixture.launched.isEmpty)
        #expect(await fixture.worktreeCalls.actions.isEmpty)
    }

    @Test func returnChecksEveryRowThenLaunchesTheWholeWave() async throws {
        let fixture = try WarPlanStoreFixture(parentLeadResolver: { _, board in board == context ? "lead-a" : nil })
        let store = fixture.store
        defer { fixture.close() }
        store.workerRuntime = .codex
        store.workerLevel = .xhigh
        store.toggleWarPlan(context: context)
        try await fixture.loaded()
        let readsBefore = fixture.readCount

        store.requestWaveLaunch(store.warPlan.waves[0])
        store.confirmWaveLaunch()
        #expect(store.warPlanPreflight?.phase == .checking)
        #expect(store.warPlanPreflight?.rows.map(\.readiness) == [.checking, .checking])
        // A second Return while the check runs starts nothing more.
        store.confirmWaveLaunch()
        try await fixture.eventually { store.warPlanPreflight == nil }

        // One canonical read served both rows: exactly one landed between
        // Return and the first worker.
        #expect(fixture.readsAtFirstLaunch == readsBefore + 1)
        #expect(fixture.launched.count == 2)
        #expect(fixture.launched.allSatisfy { $0.parentLead == "lead-a" && $0.parentLeadUpdatedAtMilliseconds != nil })
        let interface = try #require(fixture.launched.first { $0.note == IDs.interface })
        #expect(interface.runtime == .claude)
        #expect(interface.workingDirectory == WarPlanFixtures.root)
        let interfaceCommand = try #require(interface.command)
        #expect(interfaceCommand.contains("exec '/synthetic/claude' '--model' 'fixture-claude-flagship' '--effort' 'high' '--' '"))
        #expect(interfaceCommand.contains("First run: agent-do manna claim \(IDs.interface)"))
        #expect(interfaceCommand.contains("Canonical fixture brief"))
        let unstaffed = try #require(fixture.launched.first { $0.note == IDs.unstaffed })
        #expect(unstaffed.runtime == .codex)
        let unstaffedCommand = try #require(unstaffed.command)
        #expect(unstaffedCommand.contains("'-c' 'model_reasoning_effort=\"xhigh\"'"))
        #expect(unstaffedCommand.contains("First run: agent-do manna claim \(IDs.unstaffed)"))
        // Each launched row is tracked like a single Claim & build.
        #expect(store.dispatchFeedback(for: IDs.interface)?.isWaiting == true)
        #expect(store.dispatchFeedback(for: IDs.unstaffed)?.runtime == .codex)
        #expect(store.toast == "Wave 1: 2 workers opened · waiting for claims.")
        // A second wave launch does not offer rows already dispatched.
        store.requestWaveLaunch(store.warPlan.waves[0])
        #expect(store.warPlanPreflight == nil)
        #expect(store.dispatchNotice == "Dispatched; waiting for the worker's claim.")
    }

    @Test func oneRefusedRowHoldsTheWholeWaveUntilItIsFixedOrUnchecked() async throws {
        let fixture = try WarPlanStoreFixture()
        let store = fixture.store
        defer { fixture.close() }
        store.toggleWarPlan(context: context)
        try await fixture.loaded()
        store.requestWaveLaunch(store.warPlan.waves[0])

        // Another worker claims one row between the sheet and Return.
        await fixture.replies.set(try WarPlanFixtures.json(.firstBuilderClaimed, editRow: { row in
            guard row["id"] as? String == IDs.interface else { return }
            row["status"] = "in_progress"
            row["effective"] = "active"
            row["claimed_by"] = "codex-other-worker"
        }))
        store.confirmWaveLaunch()
        try await fixture.eventually { store.warPlanPreflight?.phase == .editing }

        let held = try #require(store.warPlanPreflight)
        #expect(fixture.launched.isEmpty)
        #expect(await fixture.worktreeCalls.actions.isEmpty)
        #expect(held.rows.map(\.readiness) == [.refused("Claimed by codex-other-worker."), .ready])
        #expect(held.notice == "Nothing was launched: 1 row is not ready. Fix or uncheck it, then check again.")
        #expect(held.canConfirm)

        // Unchecked, the refused row no longer holds the row beside it.
        store.setPreflightIncluded(IDs.interface, false)
        #expect(store.warPlanPreflight?.notice == nil)
        store.confirmWaveLaunch()
        try await fixture.eventually { store.warPlanPreflight == nil }
        #expect(fixture.launched.map(\.note) == [IDs.unstaffed])
        #expect(store.toast == "Wave 1: 1 worker opened · waiting for claims.")
    }

    @Test func aChangedHandoffAMissingRuntimeAndAnUnreadableBoardAllRefuseBeforeAnySpawn() async throws {
        // A handoff resealed after the sheet opened.
        let resealed = try WarPlanStoreFixture()
        defer { resealed.close() }
        resealed.store.toggleWarPlan(context: context)
        try await resealed.loaded()
        resealed.store.requestWaveLaunch(resealed.store.warPlan.waves[0])
        await resealed.replies.set(try WarPlanFixtures.json(.firstBuilderClaimed, editRow: { row in
            guard row["id"] as? String == IDs.unstaffed else { return }
            row["handoff_digest"] = "sha256:resealed"
        }))
        resealed.store.confirmWaveLaunch()
        try await resealed.eventually { resealed.store.warPlanPreflight?.phase == .editing }
        #expect(resealed.store.warPlanPreflight?.rows.map(\.readiness)
            == [.ready, .refused("The handoff changed. Refresh and confirm the new work order.")])
        #expect(resealed.launched.isEmpty)

        // A lab that is not installed on the execution host.
        let missing = try WarPlanStoreFixture(resolver: .init { runtime, _ in
            runtime == .claude ? nil : "/synthetic/\(runtime.rawValue)"
        })
        defer { missing.close() }
        missing.store.toggleWarPlan(context: context)
        try await missing.loaded()
        missing.store.requestWaveLaunch(missing.store.warPlan.waves[0])
        missing.store.confirmWaveLaunch()
        try await missing.eventually { missing.store.warPlanPreflight?.phase == .editing }
        let rows = try #require(missing.store.warPlanPreflight?.rows)
        guard case let .refused(reason) = rows[0].readiness else {
            Issue.record("the row whose lab is missing was not refused: \(rows[0].readiness)")
            return
        }
        #expect(reason.contains("The claude executable was not found"))
        #expect(rows[1].readiness == .ready)
        #expect(missing.launched.isEmpty)

        // The board cannot be read: no row was checked, none is launched.
        let unreadable = try WarPlanStoreFixture()
        defer { unreadable.close() }
        unreadable.store.toggleWarPlan(context: context)
        try await unreadable.loaded()
        unreadable.store.requestWaveLaunch(unreadable.store.warPlan.waves[0])
        await unreadable.replies.set(#"{"success":false,"error":"board is locked"}"#)
        unreadable.store.confirmWaveLaunch()
        try await unreadable.eventually { unreadable.store.warPlanPreflight?.phase == .editing }
        let refusals = try #require(unreadable.store.warPlanPreflight?.rows.map(\.readiness))
        #expect(refusals.count == 2 && refusals.allSatisfy(\.isProblem))
        #expect(unreadable.store.warPlanPreflight?.notice?.hasPrefix("Nothing was launched: 2 rows are not ready.") == true)
        #expect(unreadable.launched.isEmpty)
    }

    @Test func closingTheSheetWhileTheCheckRunsCallsTheLaunchOff() async throws {
        let fixture = try WarPlanStoreFixture()
        let store = fixture.store
        defer { fixture.close() }
        store.toggleWarPlan(context: context)
        try await fixture.loaded()
        store.requestWaveLaunch(store.warPlan.waves[0])

        await fixture.replies.hold()
        store.confirmWaveLaunch()
        #expect(store.warPlanPreflight?.phase == .checking)
        // Escape while the board is being read.
        store.cancelWaveLaunch()
        await fixture.replies.release()
        try await Task.sleep(for: .milliseconds(150))
        #expect(store.warPlanPreflight == nil)
        #expect(fixture.launched.isEmpty)
        #expect(await fixture.worktreeCalls.actions.isEmpty)
        #expect(store.dispatchFeedback(for: IDs.interface) == nil)

        // Closing the popup closes an open sheet. The Board leaving from
        // under the popup does not: the sheet is the popup's.
        #expect(store.isWarPlanPresented)
        store.requestWaveLaunch(store.warPlan.waves[0])
        #expect(store.warPlanPreflight != nil)
        store.dismiss()
        #expect(store.warPlanPreflight != nil)
        store.dismissWarPlan()
        #expect(store.warPlanPreflight == nil)
    }

    @Test func aWorkerThatCannotBeOpenedIsNamedAndTheRestStillStart() async throws {
        let fixture = try WarPlanStoreFixture(failingLaunchNote: IDs.interface)
        let store = fixture.store
        defer { fixture.close() }
        store.toggleWarPlan(context: context)
        try await fixture.loaded()
        store.requestWaveLaunch(store.warPlan.waves[0])
        store.confirmWaveLaunch()
        try await fixture.eventually { store.warPlanPreflight?.phase == .editing }

        let sheet = try #require(store.warPlanPreflight)
        #expect(sheet.rows.map(\.readiness)
            == [.failed("The terminal surface could not be created."), .launched])
        #expect(sheet.notice == "1 of 2 workers opened. The rows that did not start say why.")
        #expect(fixture.launched.map(\.note) == [IDs.unstaffed])
        // The opened row cannot be launched twice from this sheet.
        #expect(sheet.pendingCount == 1)
        store.setPreflightIncluded(IDs.unstaffed, false)
        #expect(store.warPlanPreflight?.rows[1].readiness == .launched)
    }

    // MARK: Federation, Multi-Track & Per-Row Repo Routing (mn-9bc232)

    @Test func linkedBoardsDefaultOnForFederatedTracksToggleCleanlyAndRefreshLive() async throws {
        let campaign = try WarPlanFixtures.federatedCampaign(miGateStatus: "open")
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let holyContext = HolyMannaBoardContext(boardRoot: WarPlanFixtures.holyRoot, remoteHost: nil)

        await fixture.replies.set(campaign.holyJSON, forRoot: WarPlanFixtures.holyRoot)
        await fixture.replies.set(campaign.agentDoJSON, forRoot: WarPlanFixtures.agentDoRoot)

        store.toggleWarPlan(context: holyContext)
        try await fixture.loaded()

        // Dream counterpart edges (substack-writings) are ignored; only agent-do is offered.
        #expect(store.warPlanLinkedBoards.map(\.name) == ["agent-do"])
        #expect(store.warPlanLinkedBoards.map(\.root) == [WarPlanFixtures.agentDoRoot])
        #expect(HolyWarPlanPresentation.linkedBoardsTitle(store.warPlanLinkedBoards.map(\.name)) == "[+ linked: agent-do]")

        // Unfiltered whole-board view keeps linked mode off by default, and toggles on anytime.
        #expect(store.warPlanSelectedTracks.isEmpty)
        #expect(!store.isWarPlanLinkedBoardsEnabled)
        #expect(!store.warPlan.isMultiBoard)

        store.toggleWarPlanLinkedBoards()
        #expect(store.isWarPlanLinkedBoardsEnabled)
        try await fixture.eventually { store.warPlan.isMultiBoard && !store.isWarPlanRefreshing }
        #expect(fixture.readDirectories.contains(WarPlanFixtures.agentDoRoot))
        #expect(fixture.readModes.allSatisfy { $0 == .full })

        // Reset manual override, then filter to federated track(s): linked mode defaults ON.
        store.warPlanLinkedBoardsOverride = nil
        store.selectWarPlanActiveCampaignTracks()
        #expect(store.warPlanSelectedTracks == ["mn-dff267", "mn-d27add", "mn-388dbd"])
        #expect(store.isWarPlanLinkedBoardsEnabled)
        #expect(store.warPlan.isMultiBoard)
        #expect(store.warPlan.row(id: "mn-5e2dcf")?.boardName == "agent-do")
        #expect(store.warPlan.row(id: "mn-9bc232")?.boardName == "holy-ghostty")

        // Still toggleable off and back on while filtering to federated tracks.
        store.toggleWarPlanLinkedBoards()
        #expect(!store.isWarPlanLinkedBoardsEnabled && !store.warPlan.isMultiBoard)
        store.toggleWarPlanLinkedBoards()
        #expect(store.isWarPlanLinkedBoardsEnabled && store.warPlan.isMultiBoard)

        // Multi-track toggle and clear helpers update selection cleanly.
        store.toggleWarPlanTrack("mn-388dbd")
        #expect(!store.warPlanSelectedTracks.contains("mn-388dbd"))
        store.clearWarPlanTracks()
        #expect(store.warPlanSelectedTracks.isEmpty)

        // Live refresh updates both the focused board and active linked boards.
        try await fixture.eventually { !store.isWarPlanRefreshing && !store.isRefreshing }
        let beforeRefresh = fixture.readDirectories.count
        store.requestRefresh(force: true)
        try await fixture.eventually {
            fixture.readDirectories.count >= beforeRefresh + 2 && !store.isWarPlanRefreshing && !store.isRefreshing
        }
        let refreshed = Set(fixture.readDirectories.dropFirst(beforeRefresh))
        #expect(refreshed == [WarPlanFixtures.holyRoot, WarPlanFixtures.agentDoRoot])
    }

    @Test func worktreeClonesNeverHijackOrDuplicateCanonicalPrimaryLinkedBoard() async throws {
        let fm = FileManager.default
        let tempBase = fm.temporaryDirectory.appendingPathComponent("holy-fed-wt-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempBase, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempBase) }

        let holyDir = tempBase.appendingPathComponent("holy-ghostty", isDirectory: true)
        let primaryAgentDo = tempBase.appendingPathComponent("agent-do", isDirectory: true)
        let worktreeAgentDo = tempBase.appendingPathComponent("agent-do-worktree", isDirectory: true)

        // Primary checkout: `.git` is a directory, `.manna/federation.yaml` declares board_id.
        let primaryGitDir = primaryAgentDo.appendingPathComponent(".git/worktrees/agent-do-worktree", isDirectory: true)
        try fm.createDirectory(at: primaryGitDir, withIntermediateDirectories: true)
        try "../../\n".write(to: primaryGitDir.appendingPathComponent("commondir"), atomically: true, encoding: .utf8)
        let primaryManna = primaryAgentDo.appendingPathComponent(".manna", isDirectory: true)
        try fm.createDirectory(at: primaryManna, withIntermediateDirectories: true)
        try "version: 1\nboard_id: \(WarPlanFixtures.agentDoBoardID)\n".write(
            to: primaryManna.appendingPathComponent("federation.yaml"), atomically: true, encoding: .utf8
        )

        // Linked worktree checkout: `.git` is a regular file (`gitdir: ...`) with identical board_id.
        try fm.createDirectory(at: worktreeAgentDo.appendingPathComponent(".manna", isDirectory: true), withIntermediateDirectories: true)
        try "gitdir: \(primaryGitDir.path)\n".write(
            to: worktreeAgentDo.appendingPathComponent(".git"), atomically: true, encoding: .utf8
        )
        try "version: 1\nboard_id: \(WarPlanFixtures.agentDoBoardID)\n".write(
            to: worktreeAgentDo.appendingPathComponent(".manna/federation.yaml"), atomically: true, encoding: .utf8
        )

        // Estate lists the worktree with higher active working count and newer timestamp
        // so `estateRows` sorts the worktree ahead of the primary checkout.
        let estateJSON = """
        {"generated_at":"now","count":2,"registry":"/synthetic/registry.json","building":1,
         "totals":{"needs_you":0,"working":1,"here":1},
         "boards":[
           {"name":"agent-do-wt","root":"\(worktreeAgentDo.path)","exists":true,"total":10,
            "status_counts":{"active":1},"dreams":0,"decisions":0,"drift_count":0,
            "drift_generated_at":null,"latest_update":"2026-11-29T19:00:00Z","slug":"agent-do-wt","url":"/wt",
            "coord":{"attention":{},"needs_you":0,"working":1,"here":1,"gone":0}},
           {"name":"agent-do","root":"\(primaryAgentDo.path)","exists":true,"total":10,
            "status_counts":{"ready":2},"dreams":0,"decisions":0,"drift_count":0,
            "drift_generated_at":null,"latest_update":"2026-11-28T00:00:00Z","slug":"agent-do","url":"/agent-do",
            "coord":{"attention":{},"needs_you":0,"working":0,"here":0,"gone":0}}
         ]}
        """

        let unresolvedCounterpart: [String: Any] = [
            "from": "mn-dff267",
            "kind": "counterpart",
            "to": "manna://\(WarPlanFixtures.agentDoBoardID)/mn-a2b986",
            "resolution": ["state": "unavailable", "replicas": 0],
        ]
        var track = WarPlanFixtures.row("mn-dff267", title: "Holy Ghost", kind: "track")
        track["relations"] = [unresolvedCounterpart]
        let item = WarPlanFixtures.row("mn-9bc232", track: "mn-dff267")
        let holyStateJSON = try WarPlanFixtures.syntheticJSON(
            name: "holy-ghostty", root: holyDir.path, boardID: WarPlanFixtures.holyBoardID,
            rows: [track, item],
            tracks: [["id": "mn-dff267", "title": "Holy Ghost", "status": "open", "items": [item]]],
            federationRelations: [unresolvedCounterpart]
        )

        let fixture = try WarPlanStoreFixture(estate: estateJSON)
        defer { fixture.close() }
        await fixture.replies.set(holyStateJSON, forRoot: holyDir.path)

        fixture.store.toggleWarPlan(context: .init(boardRoot: holyDir.path, remoteHost: nil))
        try await fixture.loaded()
        try await fixture.eventually { fixture.store.estate != nil }

        // Deduplicated to the single primary `.git`-directory checkout; worktree never hijacks it.
        #expect(fixture.store.warPlanLinkedBoards.count == 1)
        #expect(fixture.store.warPlanLinkedBoards.first?.root == primaryAgentDo.path)
        #expect(fixture.store.warPlanLinkedBoards.first?.name == "agent-do")
    }

    @Test func claimAndBuildAndMixedWaveLaunchRouteEachWorkerIntoItsOwnRepositoryRoot() async throws {
        let campaign = try WarPlanFixtures.federatedCampaign(miGateStatus: "open")
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let holyContext = HolyMannaBoardContext(boardRoot: WarPlanFixtures.holyRoot, remoteHost: nil)
        let agentDoContext = HolyMannaBoardContext(boardRoot: WarPlanFixtures.agentDoRoot, remoteHost: nil)

        await fixture.replies.set(campaign.holyJSON, forRoot: WarPlanFixtures.holyRoot)
        await fixture.replies.set(campaign.agentDoJSON, forRoot: WarPlanFixtures.agentDoRoot)

        store.warPlanSelectedTracks = ["mn-dff267"]
        store.toggleWarPlan(context: holyContext)
        try await fixture.eventually { store.warPlan.isMultiBoard && !store.isWarPlanRefreshing }

        // 1. Single-row [Claim & build] on an agent-do row opens preflight in /synthetic/agent-do.
        let miGateRow = try #require(store.warPlan.row(id: "mn-5e2dcf"))
        #expect(miGateRow.context == agentDoContext && miGateRow.boardName == "agent-do")
        store.requestRowLaunch(miGateRow)
        let singleSheet = try #require(store.warPlanPreflight)
        #expect(singleSheet.context == agentDoContext)
        #expect(singleSheet.destinationLabel == "in \(WarPlanFixtures.agentDoRoot)")
        #expect(singleSheet.showsRepoBadges(focusedRoot: WarPlanFixtures.holyRoot))
        #expect(singleSheet.rows.map(\.boardName) == ["agent-do"])

        store.confirmWaveLaunch()
        try await fixture.eventually { store.warPlanPreflight == nil }
        let miLaunched = try #require(fixture.launched.first { $0.note == "mn-5e2dcf" })
        #expect(miLaunched.workingDirectory == WarPlanFixtures.agentDoRoot + "/.dev/worktrees/manna-mn-5e2dcf")
        #expect(miLaunched.title == "agent-do")
        #expect(miLaunched.runtime == .codex)
        #expect(miLaunched.command?.contains("Claim and build mn-5e2dcf in \(WarPlanFixtures.agentDoRoot).") == true)
        #expect(store.dispatchFeedback(for: "mn-5e2dcf", in: agentDoContext)?.isWaiting == true)

        // 2. Mixed-repo [Launch Wave 1] checks both boards, holds whole wave on refusal,
        // and launches each worker into its own canonical boardRoot.
        let wave1 = try #require(store.warPlan.waves.first { $0.number == 1 })
        store.requestWaveLaunch(wave1)
        let mixedSheet = try #require(store.warPlanPreflight)
        // mn-5e2dcf is already booting, leaving holy-ghostty/mn-9bc232 and agent-do/mn-88d1ac.
        #expect(mixedSheet.rows.map(\.id) == ["mn-9bc232", "mn-88d1ac"])
        #expect(mixedSheet.rows.map(\.boardRoot) == [WarPlanFixtures.holyRoot, WarPlanFixtures.agentDoRoot])
        #expect(mixedSheet.isMultiBoard)
        #expect(mixedSheet.destinationLabel == "across holy-ghostty + agent-do")

        // Simulate concurrent foreign claim on agent-do/mn-88d1ac before Return: holds whole wave.
        var claimedAgentDo = try #require(
            try JSONSerialization.jsonObject(with: Data(campaign.agentDoJSON.utf8)) as? [String: Any]
        )
        claimedAgentDo["all"] = ((claimedAgentDo["all"] as? [[String: Any]]) ?? []).map { row in
            var copy = row
            if copy["id"] as? String == "mn-88d1ac" {
                copy["status"] = "in_progress"
                copy["effective"] = "active"
                copy["claimed_by"] = "codex-peer"
            }
            return copy
        }
        let claimedAgentDoData = try JSONSerialization.data(withJSONObject: claimedAgentDo)
        let claimedAgentDoJSON = try #require(String(bytes: claimedAgentDoData, encoding: .utf8))
        await fixture.replies.set(claimedAgentDoJSON, forRoot: WarPlanFixtures.agentDoRoot)

        store.confirmWaveLaunch()
        try await fixture.eventually { store.warPlanPreflight?.phase == .editing }
        #expect(fixture.launched.count == 1)
        let heldSheet = try #require(store.warPlanPreflight)
        #expect(heldSheet.rows[0].readiness == .ready)
        #expect(heldSheet.rows[1].readiness == .refused("Claimed by codex-peer."))

        // Restore agent-do/mn-88d1ac to open and launch the mixed wave.
        await fixture.replies.set(campaign.agentDoJSON, forRoot: WarPlanFixtures.agentDoRoot)
        let readsBeforeMixedLaunch = fixture.readCount
        store.confirmWaveLaunch()
        try await fixture.eventually { store.warPlanPreflight == nil }
        #expect(fixture.readCount >= readsBeforeMixedLaunch + 2)
        #expect(fixture.launched.count == 3)

        let holyLaunched = try #require(fixture.launched.first { $0.note == "mn-9bc232" })
        let agentDoLaunched = try #require(fixture.launched.first { $0.note == "mn-88d1ac" })
        #expect(holyLaunched.workingDirectory == WarPlanFixtures.holyRoot + "/.dev/worktrees/manna-mn-9bc232" && holyLaunched.title == "holy-ghostty")
        #expect(holyLaunched.runtime == .claude)
        #expect(agentDoLaunched.workingDirectory == WarPlanFixtures.agentDoRoot + "/.dev/worktrees/manna-mn-88d1ac" && agentDoLaunched.title == "agent-do")
        #expect(agentDoLaunched.runtime == .codex)
    }

    // MARK: Terminal links (mn-8b31bf)

    @Test func aTerminalClickOnAReadyItemOpensClaimAndBuildOverTheTerminalOnItsOwnBoard() async throws {
        let campaign = try WarPlanFixtures.federatedCampaign(miGateStatus: "open")
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let holyContext = HolyMannaBoardContext(boardRoot: WarPlanFixtures.holyRoot, remoteHost: nil)
        let agentDoContext = HolyMannaBoardContext(boardRoot: WarPlanFixtures.agentDoRoot, remoteHost: nil)
        await fixture.replies.set(campaign.holyJSON, forRoot: WarPlanFixtures.holyRoot)
        await fixture.replies.set(campaign.agentDoJSON, forRoot: WarPlanFixtures.agentDoRoot)
        await fixture.replies.setLocate(WarPlanFixtures.locateJSON(
            "mn-5e2dcf", boards: [("agent-do", WarPlanFixtures.agentDoRoot, "open")]
        ), for: "mn-5e2dcf")

        // A click in a holy-ghostty session on an agent-do id.
        store.inspectItemLink("mn-5e2dcf", from: holyContext)
        // The sheet is up at once, searching, over the terminal.
        let searching = try #require(store.warPlanPreflight)
        #expect(searching.title == "Claim & build mn-5e2dcf")
        #expect(searching.lookup?.stage == .finding && searching.rows.isEmpty && !searching.canConfirm)
        #expect(searching.lookup?.progress == "Finding mn-5e2dcf on this Mac…")
        #expect(!store.isPresented && !store.isWarPlanPresented)

        try await fixture.eventually { store.warPlanPreflight?.lookup?.stage == .found }
        let sheet = try #require(store.warPlanPreflight)
        #expect(sheet.id == searching.id)
        #expect(sheet.context == agentDoContext && sheet.scope == .item("mn-5e2dcf"))
        #expect(sheet.rows.map(\.id) == ["mn-5e2dcf"] && sheet.rows[0].context == agentDoContext)
        #expect(sheet.rows[0].profile == .init(runtime: .codex, model: "", level: .max))
        #expect(sheet.lookup?.refusal == nil && sheet.canConfirm)
        #expect(sheet.confirmTitle == "Check & launch 1 worker")
        #expect(sheet.destinationLabel == "in \(WarPlanFixtures.agentDoRoot)")
        #expect(sheet.boardTarget?.itemID == "mn-5e2dcf" && sheet.boardTarget?.context == agentDoContext)
        // The item's board was read in full, the read War Plan launches on,
        // and nothing was presented: no Board, no popup, no focus moved.
        #expect(fixture.readDirectories == [WarPlanFixtures.agentDoRoot] && fixture.readModes == [.full])
        #expect(!store.isPresented && !store.isWarPlanPresented)
        #expect(fixture.boardPresentations.isEmpty && fixture.warPlanPresentations.isEmpty)
        #expect(store.context == .init(boardRoot: nil, remoteHost: nil))
        #expect(fixture.launched.isEmpty)
        #expect(await fixture.worktreeCalls.actions.isEmpty)
    }

    @Test func confirmingTheTerminalSheetStartsTheSameWorkerWarPlansClaimAndBuildStarts() async throws {
        let campaign = try WarPlanFixtures.federatedCampaign(miGateStatus: "open")
        let holyContext = HolyMannaBoardContext(boardRoot: WarPlanFixtures.holyRoot, remoteHost: nil)
        let agentDoContext = HolyMannaBoardContext(boardRoot: WarPlanFixtures.agentDoRoot, remoteHost: nil)

        // War Plan's own row button, on the agent-do board's plan.
        let planned = try WarPlanStoreFixture()
        defer { planned.close() }
        await planned.replies.set(campaign.agentDoJSON, forRoot: WarPlanFixtures.agentDoRoot)
        planned.store.toggleWarPlan(context: agentDoContext)
        try await planned.loaded()
        planned.store.requestRowLaunch(try #require(planned.store.warPlan.row(id: "mn-5e2dcf")))
        planned.store.confirmWaveLaunch()
        try await planned.eventually { planned.store.warPlanPreflight == nil }
        let fromPlan = try #require(planned.launched.first)

        // The terminal's sheet, opened from holy-ghostty.
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        await fixture.replies.set(campaign.holyJSON, forRoot: WarPlanFixtures.holyRoot)
        await fixture.replies.set(campaign.agentDoJSON, forRoot: WarPlanFixtures.agentDoRoot)
        await fixture.replies.setLocate(WarPlanFixtures.locateJSON(
            "mn-5e2dcf", boards: [("agent-do", WarPlanFixtures.agentDoRoot, "open")]
        ), for: "mn-5e2dcf")
        store.inspectItemLink("mn-5e2dcf", from: holyContext)
        try await fixture.eventually { store.warPlanPreflight?.canConfirm == true }
        let readsBefore = fixture.readCount
        store.confirmWaveLaunch()
        try await fixture.eventually { store.warPlanPreflight == nil }

        // One fresh read of the item's own board, alone, then the worker.
        #expect(fixture.readsAtFirstLaunch == readsBefore + 1)
        #expect(fixture.readDirectories.last == WarPlanFixtures.agentDoRoot)
        #expect(fixture.launched.count == 1)
        let fromTerminal = try #require(fixture.launched.first)
        #expect(fromTerminal.runtime == fromPlan.runtime && fromTerminal.runtime == .codex)
        #expect(fromTerminal.workingDirectory == fromPlan.workingDirectory)
        #expect(fromTerminal.workingDirectory == WarPlanFixtures.agentDoRoot + "/.dev/worktrees/manna-mn-5e2dcf")
        #expect(fromTerminal.title == fromPlan.title && fromTerminal.note == fromPlan.note)
        #expect(fromTerminal.command == fromPlan.command)
        #expect(fromTerminal.command?.contains("Claim and build mn-5e2dcf in \(WarPlanFixtures.agentDoRoot).") == true)
        // Tracked like any Claim & build, and the terminal is where it was.
        #expect(store.dispatchFeedback(for: "mn-5e2dcf", in: agentDoContext)?.isWaiting == true)
        #expect(store.toast == "Worker opened for mn-5e2dcf · waiting for claim.")
        #expect(!store.isPresented && !store.isWarPlanPresented && fixture.boardPresentations.isEmpty)
    }

    @Test func aTerminalClickOnAnItemThatCannotLaunchShowsTheSheetWithTheBoardsReason() async throws {
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let origin = HolyMannaBoardContext(boardRoot: "/synthetic/elsewhere", remoteHost: nil)
        let cases: [(id: String, reason: String)] = [
            (IDs.systems, "Claimed by claude-1111111122223333."),
            (IDs.explicit, "This item is not ready to claim (waiting)."),
            (IDs.review, "\(IDs.review) is lead review: no worker is opened for it from the plan."),
            (IDs.fieldCheck, "\(IDs.fieldCheck) is your check: no worker is opened for it from the plan."),
            (IDs.track, "War Plan launches items; \(IDs.track) is a track. Open it in Board to claim and build it."),
        ]
        for (id, reason) in cases {
            await fixture.replies.setLocate(WarPlanFixtures.locateJSON(
                id, boards: [("war-plan", WarPlanFixtures.root, "open")]
            ), for: id)
            store.inspectItemLink(id, from: origin)
            try await fixture.eventually { store.warPlanPreflight?.lookup?.stage == .found }
            let sheet = try #require(store.warPlanPreflight)
            #expect(sheet.lookup?.refusal == reason, "\(id)")
            #expect(sheet.rows.isEmpty && !sheet.canConfirm && sheet.confirmTitle == "Claim & build")
            #expect(sheet.lookup?.item?.id == id && sheet.context == WarPlanFixtures.context)
            #expect(sheet.boardTarget?.context == WarPlanFixtures.context)
            // Return starts nothing, and nothing leaves the terminal.
            store.confirmWaveLaunch()
            #expect(store.warPlanPreflight?.id == sheet.id)
            #expect(!store.isPresented && !store.isWarPlanPresented)
            store.cancelWaveLaunch()
        }
        #expect(fixture.launched.isEmpty && fixture.boardPresentations.isEmpty)
        #expect(await fixture.replies.mutations.isEmpty)
    }

    @Test func aTerminalClickThatFindsNoBoardOrSeveralSaysSoInTheSheet() async throws {
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let origin = HolyMannaBoardContext(boardRoot: "/synthetic/elsewhere", remoteHost: nil)

        // On no board: the sheet says where it looked and stays over the terminal.
        store.inspectItemLink("mn-0f0f0f", from: origin)
        try await fixture.eventually { store.warPlanPreflight?.lookup?.failure != nil }
        #expect(store.warPlanPreflight?.lookup?.failure
            == "No item mn-0f0f0f was found among the readable boards on this Mac (3 checked).")
        #expect(store.warPlanPreflight?.boardTarget == nil && store.warPlanPreflight?.canConfirm == false)
        #expect(store.warPlanPreflight?.destinationLabel == "on this Mac")
        #expect(!store.isPresented && fixture.readCount == 0)
        store.cancelWaveLaunch()

        // On two boards, one of them the click's own: that one, unasked.
        let clone = "/synthetic/war-plan-clone"
        await fixture.replies.setLocate(WarPlanFixtures.locateJSON(IDs.interface, boards: [
            ("war-plan-clone", clone, "open"), ("war-plan", WarPlanFixtures.root, "open"),
        ]), for: IDs.interface)
        store.inspectItemLink(IDs.interface, from: WarPlanFixtures.context)
        try await fixture.eventually { store.warPlanPreflight?.lookup?.stage == .found }
        #expect(store.warPlanPreflight?.lookup?.board?.root == WarPlanFixtures.root)
        #expect(store.warPlanPreflight?.rows.map(\.id) == [IDs.interface])
        store.cancelWaveLaunch()

        // On two boards, neither the click's own: the sheet asks which.
        store.inspectItemLink(IDs.interface, from: origin)
        try await fixture.eventually { store.warPlanPreflight?.lookup?.choices.count == 2 }
        #expect(store.warPlanPreflight?.lookup?.progress == "\(IDs.interface) exists on several boards. Choose its board:")
        let owner = try #require(store.warPlanPreflight?.lookup?.choices.first { $0.root == WarPlanFixtures.root })
        store.chooseLookupBoard(owner)
        try await fixture.eventually { store.warPlanPreflight?.lookup?.stage == .found }
        #expect(store.warPlanPreflight?.rows.map(\.id) == [IDs.interface])
        #expect(store.warPlanPreflight?.context == WarPlanFixtures.context)
        #expect(!store.isPresented && !store.isWarPlanPresented && fixture.launched.isEmpty)
    }

    @Test func openInBoardLeavesTheSheetForTheBoardFilteredToTheItem() async throws {
        let campaign = try WarPlanFixtures.federatedCampaign(miGateStatus: "in_progress")
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        var doorOpenings = 0
        store.boardDoorOpening = { doorOpenings += 1 }
        let holyContext = HolyMannaBoardContext(boardRoot: WarPlanFixtures.holyRoot, remoteHost: nil)
        let agentDoContext = HolyMannaBoardContext(boardRoot: WarPlanFixtures.agentDoRoot, remoteHost: nil)
        await fixture.replies.set(campaign.holyJSON, forRoot: WarPlanFixtures.holyRoot)
        await fixture.replies.set(campaign.agentDoJSON, forRoot: WarPlanFixtures.agentDoRoot)
        await fixture.replies.setLocate(WarPlanFixtures.locateJSON(
            "mn-5e2dcf", boards: [("agent-do", WarPlanFixtures.agentDoRoot, "in_progress")]
        ), for: "mn-5e2dcf")

        // A claimed item: the sheet, its reason, and the way to the Board.
        store.inspectItemLink("mn-5e2dcf", from: holyContext)
        try await fixture.eventually { store.warPlanPreflight?.lookup?.stage == .found }
        #expect(store.warPlanPreflight?.lookup?.refusal == "Claimed by codex-agentdo.")
        #expect(store.warPlanPreflight?.lookup?.statusLine == "in_progress · active · agent-do · claimed by codex-agentdo")
        #expect(!store.isPresented)

        store.openPreflightItemInBoard()
        #expect(store.warPlanPreflight == nil && !store.isWarPlanPresented)
        #expect(store.isPresented && store.surface == .board && store.selectedSheet == .board)
        #expect(store.context == agentDoContext)
        #expect(store.grep == "mn-5e2dcf" && store.boardFilter == .all && store.trackFilter == nil)
        #expect(store.selectedItemID == "mn-5e2dcf")
        // The read the sheet made shows at once.
        #expect(store.state?.root == WarPlanFixtures.agentDoRoot)
        #expect(doorOpenings == 1 && fixture.boardPresentations == [true])
        try await fixture.loaded()
        #expect(store.selectedItemID == "mn-5e2dcf")
        store.dismiss()

        // From War Plan's own row sheet, the popup closes too.
        store.toggleWarPlan(context: WarPlanFixtures.context)
        try await fixture.loaded()
        store.requestRowLaunch(try #require(store.warPlan.row(id: IDs.interface)))
        #expect(store.warPlanPreflight?.boardTarget?.itemID == IDs.interface)
        store.openPreflightItemInBoard()
        #expect(store.warPlanPreflight == nil && !store.isWarPlanPresented && store.isPresented)
        #expect(store.context == WarPlanFixtures.context && store.selectedItemID == IDs.interface)
        #expect(store.grep == IDs.interface && doorOpenings == 2)
        #expect(fixture.launched.isEmpty)
        #expect(await fixture.worktreeCalls.actions.isEmpty)
    }

    @Test func aLinkWithTheBoardOrWarPlanUpNavigatesThatFaceAndASheetOpensNothingUnderIt() async throws {
        let fixture = try WarPlanStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        await fixture.replies.setLocate(WarPlanFixtures.locateJSON(
            IDs.interface, boards: [("war-plan", WarPlanFixtures.root, "open")]
        ), for: IDs.interface)

        // The Board is up: the link moves the Board, as it always has.
        store.present(context: WarPlanFixtures.context)
        try await fixture.loaded()
        store.inspectItemLink(IDs.interface, from: WarPlanFixtures.context)
        #expect(store.warPlanPreflight == nil && store.isPresented && store.grep == IDs.interface)
        try await fixture.eventually { store.selectedItemID == IDs.interface && !store.isResolvingItemLink }
        store.dismiss()

        // A terminal sheet is put away when War Plan opens, never carried into it.
        store.inspectItemLink(IDs.interface, from: WarPlanFixtures.context)
        try await fixture.eventually { store.warPlanPreflight?.lookup?.stage == .found }
        store.toggleWarPlan(context: WarPlanFixtures.context)
        #expect(store.warPlanPreflight == nil && store.isWarPlanPresented)
        #expect(fixture.launched.isEmpty)
        #expect(await fixture.worktreeCalls.actions.isEmpty)
    }
}

// MARK: - Fixture

/// What the fixture board answers next.
actor WarPlanReplies {
    private var state: String
    private var byRoot: [String: String] = [:]
    private var held = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var mutations: [HolyMannaProcessInvocation] = []
    private var mutationFailure: String?
    private var locateByID: [String: String] = [:]
    private(set) var locateCount = 0

    init(state: String) { self.state = state }

    /// What `manna locate <id> --json` answers on this host. An id without
    /// a reply is on no board.
    func setLocate(_ json: String, for id: String) { locateByID[id] = json }

    func locate(_ id: String) -> String {
        locateCount += 1
        return locateByID[id] ?? WarPlanFixtures.locateJSON(id, boards: [])
    }

    func set(_ next: String, forRoot root: String? = nil) {
        if let root {
            byRoot[root] = next
        } else {
            state = next
        }
    }

    func refuseMutation(_ reason: String) { mutationFailure = reason }

    func mutate(_ invocation: HolyMannaProcessInvocation) -> HolyMannaProcessOutput {
        mutations.append(invocation)
        if let mutationFailure {
            return .init(stdout: "success: false\nerror: \(mutationFailure)\n", stderr: "", exitCode: 1)
        }
        return .init(stdout: #"{"success":true}"#, stderr: "", exitCode: 0)
    }

    /// Make the next board read wait until `release()`.
    func hold() { held = true }

    func release() {
        held = false
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }

    func read(directory: String? = nil) async -> String {
        if held { await withCheckedContinuation { waiters.append($0) } }
        if let directory, let specific = byRoot[directory] {
            return specific
        }
        return state
    }
}

/// The board reads that have started, readable from synchronous code.
final class WarPlanReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var started: [HolyMannaStateReadMode] = []
    private var startedDirectories: [String] = []

    var value: Int { modes.count }

    /// Each read's mode, in the order the reads started.
    var modes: [HolyMannaStateReadMode] {
        lock.lock()
        defer { lock.unlock() }
        return started
    }

    var directories: [String] {
        lock.lock()
        defer { lock.unlock() }
        return startedDirectories
    }

    func record(_ mode: HolyMannaStateReadMode, directory: String?) {
        lock.lock()
        started.append(mode)
        if let directory { startedDirectories.append(directory) }
        lock.unlock()
    }
}

@MainActor
final class WarPlanStoreFixture {
    let store: HolyMannaBoardModeStore
    let replies: WarPlanReplies
    let defaults: UserDefaults
    private let defaultsDomain: String
    private let box: LaunchBox

    private let counter: WarPlanReadCounter

    /// Every worker the store asked the window to open.
    var launched: [HolySessionLaunchSpec] { box.launched }
    let worktreeCalls = WarPlanWorktreeCalls()
    /// Board reads started so far.
    var readCount: Int { counter.value }
    /// Whether each of those reads was the fast one or the full one.
    var readModes: [HolyMannaStateReadMode] { counter.modes }
    /// Directory of each board state read started so far.
    var readDirectories: [String] { counter.directories }
    /// Every change of the popup's presentation the store told the window.
    var warPlanPresentations: [Bool] { box.warPlanPresentations }
    /// Every change of the Board face's presentation.
    var boardPresentations: [Bool] { box.boardPresentations }
    /// Board reads started by the time the first worker was opened.
    var readsAtFirstLaunch: Int? { box.readsAtFirstLaunch }

    @MainActor
    private final class LaunchBox {
        var launched: [HolySessionLaunchSpec] = []
        var readsAtFirstLaunch: Int?
        var warPlanPresentations: [Bool] = []
        var boardPresentations: [Bool] = []
    }

    /// `estate` is what `manna estate` answers; without one the fixture
    /// has no boards registered and says so.
    init(
        capture: WarPlanFixtures.Capture = .firstBuilderClaimed,
        resolver: HolyMannaWorkerExecutableResolver = .init { runtime, _ in "/synthetic/\(runtime.rawValue)" },
        failingLaunchNote: String? = nil,
        estate: String? = nil,
        parentLeadResolver: @escaping @MainActor (String?, HolyMannaBoardContext) -> String? = { _, _ in nil }
    ) throws {
        let replies = WarPlanReplies(state: try WarPlanFixtures.json(capture))
        self.replies = replies
        // Each fixture owns its preferences domain: no test reads or writes
        // the operator's saved worker pickers.
        defaultsDomain = "HolyWarPlanStoreTests.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: defaultsDomain))
        let worktreeCalls = self.worktreeCalls
        let box = LaunchBox()
        self.box = box
        let counter = WarPlanReadCounter()
        self.counter = counter
        let identity = HolyMannaActorIdentityStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-war-plan-\(UUID()).json"))
        let client = HolyMannaBoardClient(identityStore: identity) { invocation, _ in
            if invocation.displayCommand.contains("estate") {
                if let estate { return .init(stdout: estate, stderr: "", exitCode: 0) }
                return .init(stdout: #"{"success":false,"error":"No estate in this fixture."}"#, stderr: "", exitCode: 1)
            }
            if invocation.arguments.contains("locate"),
               let id = invocation.arguments.first(where: HolyMannaLink.isIdentifier) {
                return .init(stdout: await replies.locate(id), stderr: "", exitCode: 0)
            }
            if HolyMannaBoardClient.stateLinkedRoots(invocation.arguments) == nil {
                return await replies.mutate(invocation)
            }
            // The fast read is the one that asks the core to skip agent-do.
            counter.record(
                invocation.environment["MANNA_STATE_AGENT_DO"] == "none" ? .fast : .full,
                directory: invocation.currentDirectoryPath
            )
            let primary = await replies.read(directory: invocation.currentDirectoryPath)
            var linked: [String] = []
            for root in HolyMannaBoardClient.stateLinkedRoots(invocation.arguments) ?? [] {
                linked.append(await replies.read(directory: root))
            }
            return .init(stdout: try WarPlanFixtures.joinedPlans(primary: primary, linked: linked), stderr: "", exitCode: 0)
        }
        store = HolyMannaBoardModeStore(workerPlanner: .fixture,
            client: client,
            asker: HolyMannaBoardAskService { _ in "answer" },
            workerLauncher: { spec in
                if let failingLaunchNote, spec.note == failingLaunchNote {
                    throw HolyMannaAskError.unavailable("The terminal surface could not be created.")
                }
                if box.readsAtFirstLaunch == nil { box.readsAtFirstLaunch = counter.value }
                box.launched.append(spec)
                return UUID()
            },
            parentLeadResolver: parentLeadResolver,
            workerExecutableResolver: resolver,
            workerDirectoryProbe: .init { _, _ in true },
            workerWorktrees: .init { action, root, item, _, _ in
                await worktreeCalls.record(action)
                return ["path": root + "/.dev/worktrees/manna-" + item, "created": "true", "zpc_store": root + "/.zpc"]
            },
            workerDefaults: defaults,
            prewarmer: WarPlanPrewarmer(),
            presentationChanged: { box.boardPresentations.append($0) },
            warPlanPresentationChanged: { box.warPlanPresentations.append($0) }
        )
    }

    /// Close whatever the test left up, the popup first.
    func close() {
        store.dismissWarPlan()
        store.dismiss()
    }

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: defaultsDomain)
    }

    /// The three saved picker values per lab, as the pickers save them.
    func savedPickers() -> [String: String] {
        var values: [String: String] = [:]
        for key in ["holy.board.worker.runtime"] + HolyMannaWorkerProfile.runtimes.flatMap({ runtime in
            ["holy.board.worker.\(runtime.rawValue).model", "holy.board.worker.\(runtime.rawValue).level"]
        }) {
            values[key] = defaults.string(forKey: key)
        }
        return values
    }

    func eventually(_ predicate: () -> Bool) async throws {
        for _ in 0 ..< 400 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(predicate(), "The fixture operation did not settle")
    }

    /// The board is on screen and quiet. A presented Board follows its
    /// first read with one more for coordination; waiting for that read
    /// too keeps it out of the counts the tests take afterwards. The popup
    /// alone reads no coordination.
    func loaded() async throws {
        try await eventually { store.state != nil || store.boardFailure != nil }
        try #require(store.boardFailure == nil, Comment(rawValue: store.boardFailure ?? ""))
        if store.isPresented {
            try await eventually { store.isCoordinationLoaded && !store.isRefreshing }
        } else {
            try await eventually { !store.isRefreshing }
        }
    }

    func reads(atLeast count: Int) async throws {
        try await eventually { readCount >= count && !store.isRefreshing }
    }
}

extension WarPlanFixtures {
    /// `manna locate <id> --json` as the core prints it: the boards holding
    /// the id, by name, root and the row's status there.
    static func locateJSON(_ id: String, boards: [(name: String, root: String, status: String)]) -> String {
        let matches: [[String: Any]] = boards.map { board in
            ["name": board.name, "slug": board.name, "root": board.root, "type": "item",
             "status": board.status, "title": "Row \(id)"]
        }
        let payload: [String: Any] = [
            "success": true, "id": id, "matches": matches, "unreadable": [], "absent": [],
            "examined": max(boards.count, 3),
        ]
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        return String(bytes: data, encoding: .utf8) ?? ""
    }
}

private struct WarPlanPrewarmer: HolyMannaBoardPrewarming {
    func enqueueFocused(_ payload: HolyMannaStatePayload, context: HolyMannaBoardContext,
                        allowGeneration: Bool, usageGuardReason: String?, sink: @escaping HolyMannaWarmSink) async {}
    func enqueueEstate(_ payload: HolyMannaEstatePayload, baseContext: HolyMannaBoardContext,
                       focusedRoot: String?, allowGeneration: Bool, usageGuardReason: String?, sink: @escaping HolyMannaWarmSink) async {}
    func waitUntilIdle() async {}
}

actor WarPlanWorktreeCalls {
    var actions: [String] = []
    func record(_ action: String) { actions.append(action) }
}
