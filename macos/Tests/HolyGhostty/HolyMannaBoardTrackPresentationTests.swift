import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Ghostty

/// Tracks in the Board ledger (mn-e158c8): a track is unmistakable among
/// ordinary tickets, shows the whole track's progress, keeps its workflow
/// status apart from its kind, is listed once whether or not it can be
/// claimed, and stays on screen as the parent when the ledger is filtered
/// to it. Every row here is the manna core's own output; see `TrackBoard`.
struct HolyMannaBoardTrackPresentationTests {
    typealias Present = HolyMannaBoardPresentation
    typealias Palette = HolyMannaBoardPalette
    typealias Metrics = HolyMannaBoardMetrics
    private typealias ID = TrackBoard.ID

    // MARK: Decoding

    @Test func trackRowsCarryTheCoresChildrenSummaryAndOtherRowsCarryNone() throws {
        let state = try TrackBoard.state()
        let expected: [(String, Int, Int)] = [
            (ID.alpha, 1, 3), (ID.beta, 0, 1), (ID.gamma, 0, 1), (ID.delta, 1, 1), (ID.empty, 0, 0),
            (ID.container, 1, 2), (ID.blockedContainer, 0, 1), (ID.finishedContainer, 1, 1),
            (ID.emptyContainer, 0, 0),
        ]
        for (id, done, total) in expected {
            let row = try #require(state.item(id: id))
            #expect(row.kind == "track", "\(id)")
            #expect(row.children?.done == done, "\(id)")
            #expect(row.children?.total == total, "\(id)")
        }
        let tickets = state.all.filter { $0.kind != "track" }
        #expect(tickets.count == 12)
        #expect(tickets.allSatisfy { $0.children == nil })
        // A row decodes the same in whichever bucket the core lists it.
        let held = try #require(state.now.first)
        #expect(held.id == ID.beta)
        #expect(held.children == state.all.first { $0.id == ID.beta }?.children)
    }

    /// The summary is optional on the wire and presentation-only here. A
    /// core that omits it, or sends a shape this build does not know, costs
    /// the row its progress and nothing else: the board still decodes, and
    /// the unknown is printed as unknown.
    @Test(arguments: [
        "absent", "null", "an empty object", "counts as text", "an array", "a string",
        "total alone", "done above total", "a negative total",
    ])
    func aMissingOrMalformedSummaryReadsAsUnknownAndNeverFailsTheBoard(shape: String) throws {
        let rewritten = try TrackBoard.rewriting(ID.alpha) { row in
            switch shape {
            case "absent": row["children"] = nil
            case "null": row["children"] = NSNull()
            case "an empty object": row["children"] = [String: Any]()
            case "counts as text": row["children"] = ["total": "three", "done": "one"]
            case "an array": row["children"] = [1, 3]
            case "a string": row["children"] = "1/3"
            case "total alone": row["children"] = ["total": 3]
            case "done above total": row["children"] = ["total": 1, "done": 3]
            default: row["children"] = ["total": -1, "done": 0]
            }
        }
        let state = try TrackBoard.state(rewritten: [ID.alpha: rewritten])
        #expect(state.all.count == 21)
        let track = try #require(state.item(id: ID.alpha))
        #expect(Present.isTrack(track))
        #expect(Present.trackProgress(track) == nil)
        #expect(Present.trackProgressText(track) == "progress unavailable")
        #expect(Present.trackProgressText(track, compact: true) == "no count")
        #expect(Present.trackProgressDescription(track).hasPrefix("progress unavailable"))
        for text in [Present.trackProgressText(track), Present.trackProgressText(track, compact: true)] {
            let printsANumber = text.contains { $0.isNumber }
            #expect(!printsANumber, "\(shape): \(text)")
        }
        // The row is still listed where the core put it, and still gold.
        let next = Present.sections(state: state, filter: .live, track: nil, grep: "").first { $0.id == "next" }
        #expect(next?.items.contains { $0.id == ID.alpha } == true)
        // Every other track keeps the counts it was sent.
        let container = try #require(state.item(id: ID.container))
        #expect(Present.trackProgress(container) == .init(done: 1, total: 2))
    }

    // MARK: Kind

    @Test func kindIsTheCanonicalFieldNeverATitleOrAMembership() throws {
        let state = try TrackBoard.state()
        // A ticket titled like a track is a ticket.
        let decoy = try #require(state.item(id: ID.decoy))
        #expect(decoy.title.hasPrefix("TRACK:"))
        #expect(decoy.kind == "item")
        #expect(!Present.isTrack(decoy))
        // A ticket inside a track is a ticket.
        let child = try #require(state.item(id: ID.alphaTwo))
        #expect(child.track == ID.alpha)
        #expect(!Present.isTrack(child))
        // A track whose title carries no marker is a track.
        let alpha = try #require(state.item(id: ID.alpha))
        #expect(alpha.title == "Alpha program")
        #expect(Present.isTrack(alpha))
        #expect(state.all.filter(Present.isTrack).map(\.id).sorted() == ID.tracks.sorted())
        // The gold row and the dispatch flow hold one definition of a track.
        #expect(state.all.allSatisfy { Present.isTrack($0) == HolyMannaWorkerDispatch.isTrack($0) })
        // The field is read exactly: a near miss is no track.
        for kind in ["Track", "TRACK", "tracks", ""] {
            let row = try TrackBoard.item(rewriting: ID.alpha) { $0["kind"] = kind }
            #expect(!Present.isTrack(row), "\(kind)")
        }
        // The badge names the kind in a word, so gold is never the only cue.
        #expect(Present.trackBadgeLabel == "TRACK")
    }

    // MARK: Progress

    @Test func progressIsTheWholeTracksCountInEveryStateTheCoreDerives() throws {
        let state = try TrackBoard.state()
        let expected: [(String, String, String)] = [
            (ID.alpha, "1/3 complete", "1 of 3 items complete"),
            (ID.beta, "0/1 complete", "0 of 1 item complete"),
            (ID.gamma, "0/1 complete", "0 of 1 item complete"),
            (ID.delta, "1/1 complete", "1 of 1 item complete"),
            (ID.empty, "no items", "no items in this track"),
            (ID.container, "1/2 complete", "1 of 2 items complete"),
            (ID.blockedContainer, "0/1 complete", "0 of 1 item complete"),
            (ID.finishedContainer, "1/1 complete", "1 of 1 item complete"),
            (ID.emptyContainer, "no items", "no items in this track"),
        ]
        for (id, text, description) in expected {
            let row = try #require(state.item(id: id))
            #expect(Present.trackProgressText(row) == text, "\(id)")
            #expect(Present.trackProgressDescription(row) == description, "\(id)")
        }
        let alpha = try #require(state.item(id: ID.alpha))
        #expect(Present.trackProgressText(alpha, compact: true) == "1/3")
        let empty = try #require(state.item(id: ID.empty))
        #expect(Present.trackProgressText(empty, compact: true) == "no items")
        // A ticket has no progress, whatever track it belongs to.
        let child = try #require(state.item(id: ID.alphaOne))
        #expect(Present.trackProgress(child) == nil)
    }

    /// Progress is read from each refresh's row and cached nowhere, and a
    /// changed count is a changed row, so the ledger redraws on its own.
    @Test func aChildClosingMovesTheCountOnTheNextRead() throws {
        let later = try TrackBoard.rewriting(ID.alpha) { row in
            var children = row["children"] as? [String: Any] ?? [:]
            children["done"] = 2
            children["open"] = 1
            row["children"] = children
        }
        let firstRead = try TrackBoard.state()
        let secondRead = try TrackBoard.state(rewritten: [ID.alpha: later])
        let before = try #require(firstRead.item(id: ID.alpha))
        let after = try #require(secondRead.item(id: ID.alpha))
        #expect(Present.trackProgressText(before) == "1/3 complete")
        #expect(Present.trackProgressText(after) == "2/3 complete")
        #expect(before != after)
        #expect(firstRead != secondRead)
    }

    @Test func aNarrowCellKeepsTheNumbersAndGivesUpTheWord() throws {
        let alpha = try TrackBoard.item(ID.alpha)
        let roomy = Metrics.trackBadgeWidth + 2 * Metrics.s2
            + CGFloat("1/3 complete".count + Metrics.trackTitleFloorCharacters) * Metrics.charAdvance
        #expect(!Present.trackRowUsesCompactProgress(alpha, cellWidth: roomy))
        #expect(Present.trackRowUsesCompactProgress(alpha, cellWidth: roomy - 1))
        // The ledger's own digest floor is narrower than that: the narrowest
        // ledger shows the numbers, and the badge with them still fits.
        let digestFloor = Metrics.columnWidth(
            contentCharacters: Metrics.digestFloorCharacters,
            headerCharacters: "digest".count
        )
        #expect(Present.trackRowUsesCompactProgress(alpha, cellWidth: digestFloor))
        let badgeAndNumbers = Metrics.trackBadgeWidth + Metrics.s2 + CGFloat("113/113".count) * Metrics.charAdvance
        #expect(badgeAndNumbers < digestFloor)
    }

    @Test func aTrackRowsTitleDropsTheMarkersItsBadgeAlreadyCarries() throws {
        let marked = try TrackBoard.item(rewriting: ID.alpha) {
            $0["title"] = "[TRACK][ACCOUNTS] Four account slots (ratified)"
        }
        #expect(Present.trackTitle(marked) == "Four account slots")
        let prefixed = try TrackBoard.item(rewriting: ID.alpha) { $0["title"] = "TRACK: Release gates" }
        #expect(Present.trackTitle(prefixed) == "Release gates")
        let plain = try TrackBoard.item(ID.alpha)
        #expect(Present.trackTitle(plain) == "Alpha program")
        // A title that is nothing but markers stays whole.
        let bare = try TrackBoard.item(rewriting: ID.alpha) { $0["title"] = "[TRACK]" }
        #expect(Present.trackTitle(bare) == "[TRACK]")
    }

    // MARK: Workflow status, apart from kind

    @Test func theStateColumnCarriesWorkflowStatusAndNeverTheKind() throws {
        let state = try TrackBoard.state()
        let expected: [(String, HolyMannaStateCell)] = [
            (ID.alpha, .init(word: "ready", keepCase: nil, cls: "ready")),
            (ID.beta, .init(word: "in progress", keepCase: nil, cls: "active")),
            (ID.gamma, .init(word: "blocked", keepCase: "947e1a", cls: "waiting")),
            (ID.delta, .init(word: "done", keepCase: nil, cls: "done")),
            // Paired and item-less: the core derives waiting, with no blocker to name.
            (ID.empty, .init(word: "blocked", keepCase: nil, cls: "waiting")),
            // Container tracks: the core's `effective` is `track` for all four.
            (ID.container, .init(word: "open", keepCase: nil, cls: "open")),
            (ID.blockedContainer, .init(word: "blocked", keepCase: "947e1a", cls: "waiting")),
            (ID.finishedContainer, .init(word: "done", keepCase: nil, cls: "done")),
            (ID.emptyContainer, .init(word: "open", keepCase: nil, cls: "open")),
        ]
        for (id, cell) in expected {
            let row = try #require(state.item(id: id))
            #expect(Present.stateCell(for: row) == cell, "\(id): \(Present.stateCell(for: row).plain)")
            #expect(Present.stripeClass(for: row) == cell.cls, "\(id)")
        }
        for id in ID.containers {
            let row = try #require(state.item(id: id))
            #expect(row.effective == "track")
            #expect(Present.stateCell(for: row).word != "track")
        }
        // A ticket's state is the core's `effective`, as it always was.
        for row in state.all where !Present.isTrack(row) {
            #expect(Present.workflowState(for: row) == row.effective, "\(row.id)")
        }
        // Status words keep the colors they have on any row; gold is none of them.
        #expect(Palette.wordColor(forClass: "ready") == Palette.green)
        #expect(Palette.wordColor(forClass: "active") == Palette.blue)
        #expect(Palette.wordColor(forClass: "waiting") == Palette.red)
        #expect(Palette.wordColor(forClass: "done") == Palette.green)
        #expect(Palette.wordColor(forClass: "open") == Palette.muted)
        for cls in ["ready", "active", "waiting", "done", "open", "decision", "needs-user", "dream"] {
            #expect(Palette.wordColor(forClass: cls) != Palette.gold, "\(cls)")
            #expect(Palette.stripeColor(forClass: cls) != Palette.gold, "\(cls)")
        }
    }

    /// A container claimed by a core older than the unpaired-claim refusal
    /// is in progress, and its worker asking for a person still says so.
    @Test func aHeldContainerReadsInProgressAndItsWorkerCanNeedYou() throws {
        let held = try TrackBoard.item(rewriting: ID.container) { $0["status"] = "in_progress" }
        #expect(Present.stateCell(for: held) == .init(word: "in progress", keepCase: nil, cls: "active"))
        let asking = try TrackBoard.item(rewriting: ID.container) { row in
            row["status"] = "in_progress"
            row["claimant"] = [
                "label": "codex-owner", "liveness": "active", "attention": "needs-user",
                "runtime": "codex", "age": "1m ago", "goal": NSNull(), "pulse": NSNull(),
            ]
        }
        #expect(Present.needsYou(asking))
        #expect(Present.stateCell(for: asking) == .init(word: "needs you", keepCase: nil, cls: "needs-user"))
    }

    // MARK: Every track, once

    @Test func theUnfilteredLiveBoardListsEveryUnfinishedTrackOnce() throws {
        let state = try TrackBoard.state()
        let live = Present.sections(state: state, filter: .live, track: nil, grep: "")
        #expect(live.map(\.id) == ["tracks", "now", "next", "waiting"])
        // What the core queued stays where the core put it, in the core's order.
        #expect(live[1].items.map(\.id) == TrackBoard.now)
        #expect(live[2].items.map(\.id) == TrackBoard.next)
        #expect(live[3].items.map(\.id) == TrackBoard.waveOne)
        // The container tracks, which no queue lists, lead in the order of `all`.
        #expect(live[0].prompt == "manna tracks")
        #expect(live[0].items.map(\.id) == [ID.blockedContainer, ID.container, ID.emptyContainer])
        #expect(live[0].note == "4 more in the sections below")
        let listed = live.flatMap(\.items)
        #expect(listed.filter(Present.isTrack).map(\.id).sorted() == ID.unfinishedTracks.sorted())
        #expect(Set(listed.map(\.id)).count == listed.count)
        // A finished track is not live work.
        #expect(!listed.contains { $0.id == ID.delta || $0.id == ID.finishedContainer })
    }

    @Test func theAllViewListsEveryTrackOnce() throws {
        let state = try TrackBoard.state()
        let all = Present.sections(state: state, filter: .all, track: nil, grep: "")
        #expect(all.map(\.id) == ["tracks", "now", "next", "waiting", "dreams", "done"])
        #expect(all[0].items.map(\.id) == [
            ID.blockedContainer, ID.container, ID.finishedContainer, ID.emptyContainer,
        ])
        #expect(all[0].note == "5 more in the sections below")
        // The closed paired track is a done row, where the core's `effective` puts it.
        #expect(all[5].items.contains { $0.id == ID.delta })
        let listed = all.flatMap(\.items)
        #expect(listed.filter(Present.isTrack).map(\.id).sorted() == ID.tracks.sorted())
        #expect(Set(listed.map(\.id)).count == listed.count)
        // The All view is the whole board: every row, once.
        #expect(listed.count == state.all.count)
    }

    @Test func explicitStatusFiltersKeepTheirMeaning() throws {
        let state = try TrackBoard.state()
        let done = Present.sections(state: state, filter: .done, track: nil, grep: "")
        #expect(done.map(\.id) == ["done"])
        #expect(done[0].items.allSatisfy { $0.effective == "done" })
        #expect(done[0].items.map(\.id).sorted() == [
            ID.alphaOne, ID.deltaOne, ID.delta, ID.containerOne, ID.finishedContainerChild,
        ].sorted())
        let dreams = Present.sections(state: state, filter: .dreams, track: nil, grep: "")
        #expect(dreams.map(\.id) == ["dreams"])
        #expect(dreams[0].items.isEmpty)
        let recent = Present.sections(state: state, filter: .recent, track: nil, grep: "")
        #expect(recent.map(\.id) == ["recent"])
        #expect(recent[0].items.count == state.all.count)
        #expect(Set(recent[0].items.map(\.id)).count == state.all.count)
        // A board whose every track sits in a queue gains no section: the
        // live ledger is the three sections it always was.
        let queued = try TrackBoard.state(without: Set(ID.containers))
        #expect(Present.sections(state: queued, filter: .live, track: nil, grep: "").map(\.id)
            == ["now", "next", "waiting"])
    }

    @Test func searchFiltersATrackLikeAnyOtherRow() throws {
        let state = try TrackBoard.state()
        // "container" names the three unfinished containers and their open children.
        let containers = Present.sections(state: state, filter: .live, track: nil, grep: "container")
        #expect(containers.map(\.id) == ["tracks", "now", "next", "waiting"])
        #expect(containers[0].items.map(\.id) == [ID.blockedContainer, ID.container, ID.emptyContainer])
        #expect(containers[0].note == nil)
        #expect(containers[2].items.map(\.id) == [ID.containerTwo, ID.blockedContainerChild])
        // A search no container matches drops the section with its rows.
        let alpha = Present.sections(state: state, filter: .live, track: nil, grep: "alpha program")
        #expect(alpha.map(\.id) == ["now", "next", "waiting"])
        #expect(alpha[1].items.map(\.id) == [ID.alpha, ID.alphaTwo])
        #expect(alpha[2].items.map(\.id) == [ID.alphaThree])
        // An id finds its one row.
        let byID = Present.sections(state: state, filter: .live, track: nil, grep: ID.container)
        #expect(byID.flatMap(\.items).map(\.id) == [ID.container])
    }

    @Test func theUntrackedBucketHoldsTicketsAndNoTrack() throws {
        let state = try TrackBoard.state()
        let listed = Present.sections(state: state, filter: .all, track: Present.untrackedFilter, grep: "")
            .flatMap(\.items)
        // The core's own `(no track)` bucket, row for row.
        let orphans = try #require(TrackBoard.trackBuckets.last)
        #expect(orphans.id == nil)
        #expect(listed.map(\.id).sorted() == orphans.items.sorted())
        #expect(!listed.contains(where: Present.isTrack))
        #expect(Present.trackContext(state: state, track: Present.untrackedFilter, grep: "") == nil)
    }

    // MARK: The parent of a track-filtered ledger

    @Test func aTrackFilterKeepsItsParentAboveTheChildrenAndOutOfTheSections() throws {
        let state = try TrackBoard.state()
        for trackID in ID.tracks {
            let context = try #require(Present.trackContext(state: state, track: trackID, grep: ""))
            #expect(context.track.id == trackID)
            #expect(Present.isTrack(context.track))
            #expect(context.matchesSearch)
            #expect(context.note == "parent of the rows below")
            for filter in HolyMannaBoardFilter.allCases {
                let sections = Present.sections(state: state, filter: filter, track: trackID, grep: "")
                let listed = sections.flatMap(\.items)
                // Children only. The parent is the context row: no section
                // repeats it, and no section lists another track.
                #expect(listed.allSatisfy { $0.track == trackID }, "\(trackID) \(filter)")
                #expect(!listed.contains(where: Present.isTrack), "\(trackID) \(filter)")
                #expect(!sections.contains { $0.id == "tracks" }, "\(trackID) \(filter)")
            }
        }
        // The rows under Alpha are the children the core lists for it.
        let bucket = try #require(TrackBoard.trackBuckets.first { $0.id == ID.alpha })
        let rows = Present.sections(state: state, filter: .all, track: ID.alpha, grep: "").flatMap(\.items)
        #expect(rows.map(\.id).sorted() == bucket.items.sorted())
        // No filter, the untracked bucket, a ticket's id, an unknown id: no parent to keep.
        for track in [nil, "", Present.untrackedFilter, ID.ordinary, "mn-000000"] as [String?] {
            #expect(Present.trackContext(state: state, track: track, grep: "") == nil, "\(track ?? "nil")")
        }
    }

    /// Alpha has three items and one is done. Each view below leaves a
    /// different slice of them on screen; the parent's count never moves.
    @Test func parentProgressDescribesTheWholeTrackWhateverTheChildrenAreFilteredTo() throws {
        let state = try TrackBoard.state()
        let views: [(HolyMannaBoardFilter, String, [String])] = [
            (.live, "", [ID.alphaTwo, ID.alphaThree]),
            (.done, "", [ID.alphaOne]),
            (.all, "child three", [ID.alphaThree]),
            (.live, "no such row", []),
            (.dreams, "", []),
        ]
        for (filter, grep, rows) in views {
            let listed = Present.sections(state: state, filter: filter, track: ID.alpha, grep: grep)
                .flatMap(\.items)
            #expect(listed.map(\.id).sorted() == rows.sorted(), "\(filter) \(grep)")
            let context = try #require(Present.trackContext(state: state, track: ID.alpha, grep: grep))
            #expect(Present.trackProgress(context.track) == .init(done: 1, total: 3), "\(filter) \(grep)")
            #expect(Present.trackProgressText(context.track) == "1/3 complete", "\(filter) \(grep)")
        }
    }

    @Test func aSearchThatMissesTheParentSaysTheRowIsKeptForContext() throws {
        let state = try TrackBoard.state()
        let missed = try #require(Present.trackContext(state: state, track: ID.alpha, grep: "child three"))
        #expect(!missed.matchesSearch)
        #expect(missed.note == "parent of the rows below · kept for context, not a search match")
        let matched = try #require(Present.trackContext(state: state, track: ID.alpha, grep: "alpha program"))
        #expect(matched.matchesSearch)
        #expect(matched.note == "parent of the rows below")
    }

    // MARK: Selection and dispatch are unchanged

    /// Selecting a track is navigation. A container track is listed with
    /// the reason it cannot be claimed, and asking anyway opens nothing. The
    /// ready track still stops at the confirmation the dispatch flow owns
    /// (HolyMannaBoardActionsTests carries that flow to its one worker).
    @Test @MainActor func selectingATrackNavigatesAndAnUnclaimableTrackSaysWhy() async throws {
        var launches = 0
        let store = try await TrackBoard.store(launcher: { _ in
            launches += 1
            return UUID()
        })
        #expect(store.boardSections.map(\.id) == ["tracks", "now", "next", "waiting"])
        #expect(store.boardSections[0].items.map(\.id) == [ID.blockedContainer, ID.container, ID.emptyContainer])

        store.selectItem(ID.container)
        let container = try #require(store.selectedItem)
        #expect(container.id == ID.container)
        #expect(store.pendingDispatch == nil)
        #expect(launches == 0)

        let unpaired = "This track has no dispatch work order. "
            + "Attach one with agent-do manna handoff attach \(ID.container) before building it."
        #expect(store.workerRefusal(for: container) == unpaired)
        store.requestWorker(container)
        #expect(store.pendingDispatch == nil)
        #expect(store.dispatchNotice == unpaired)
        store.confirmWorker()
        #expect(launches == 0)

        let reasons: [(String, String)] = [
            (ID.blockedContainer, "This track has no dispatch work order. "
                + "Attach one with agent-do manna handoff attach \(ID.blockedContainer) before building it."),
            (ID.emptyContainer, "This track has no dispatch work order. "
                + "Attach one with agent-do manna handoff attach \(ID.emptyContainer) before building it."),
            (ID.gamma, "This track is not ready to claim (waiting)."),
            (ID.empty, "This track is not ready to claim (waiting)."),
            (ID.beta, "Claimed by claude-dc81fa18986d4ffa."),
        ]
        for (id, reason) in reasons {
            let row = try #require(store.state?.item(id: id))
            #expect(store.workerRefusal(for: row) == reason, "\(id)")
        }

        // The one ready track passes the same guard, and asking is only asking.
        let alpha = try #require(store.state?.item(id: ID.alpha))
        #expect(store.workerRefusal(for: alpha) == nil)
        store.requestWorker(alpha)
        let pending = try #require(store.pendingDispatch)
        #expect(pending.item.id == ID.alpha)
        #expect(pending.confirmation.contains("for track \(ID.alpha)?"))
        #expect(launches == 0)
        store.pendingDispatch = nil

        // A child keeps its own door, whatever its parent can do.
        let child = try #require(store.state?.item(id: ID.containerTwo))
        #expect(store.workerRefusal(for: child) == nil)
        store.dismiss()
    }

    @Test @MainActor func theStoresLedgerFollowsTheTrackFilterSearchAndStatusChips() async throws {
        let store = try await TrackBoard.store()
        store.trackFilter = ID.alpha
        #expect(store.boardSections.map(\.id) == ["now", "next", "waiting"])
        #expect(store.boardSections.flatMap(\.items).map(\.id) == [ID.alphaTwo, ID.alphaThree])
        store.selectFilter(.done)
        #expect(store.boardSections.flatMap(\.items).map(\.id) == [ID.alphaOne])
        store.selectFilter(.all)
        store.grep = "child three"
        #expect(store.boardSections.flatMap(\.items).map(\.id) == [ID.alphaThree])
        // The parent is found from the same state the sections read, selectable like any row.
        let state = try #require(store.state)
        let context = try #require(Present.trackContext(state: state, track: store.trackFilter, grep: store.grep))
        #expect(!context.matchesSearch)
        store.selectItem(context.track.id)
        #expect(store.selectedItem?.id == ID.alpha)
        #expect(store.pendingDispatch == nil)
        // Clearing the filters returns the whole live ledger, tracks leading.
        store.grep = ""
        store.trackFilter = nil
        store.selectFilter(.live)
        #expect(store.boardSections.map(\.id) == ["tracks", "now", "next", "waiting"])
        store.dismiss()
    }

    // MARK: Contrast, measured

    /// WCAG contrast of everything a track row prints, on the gold wash at
    /// rest and under hover or selection. The floor is the board's 4.5:1.
    @Test func everythingATrackRowPrintsClearsTheContrastFloorOnTheGoldWash() throws {
        let floor = 4.5
        let background = try RGB(Palette.bg)
        let gold = try RGB(Palette.gold)
        for opacity in [Metrics.trackWashOpacity, Metrics.trackWashActiveOpacity] {
            let wash = gold.over(background, opacity: opacity)
            let inks: [(String, Color)] = [
                ("title", Palette.text), ("id and quiet cells", Palette.muted), ("progress", Palette.gold),
                ("ready and done", Palette.green), ("in progress", Palette.blue), ("blocked", Palette.red),
                ("needs you", Palette.amber),
            ]
            for (name, ink) in inks {
                let ratio = try RGB(ink).contrast(with: wash)
                #expect(ratio >= floor, "\(name) on a \(opacity) wash: \(ratio)")
            }
            // The faint gray is under the floor here, which is why a track row never uses it.
            let faint = try RGB(Palette.faint).contrast(with: wash)
            #expect(faint < floor, "faint on a \(opacity) wash: \(faint)")
        }
        // The badge is the board's dark on solid gold.
        #expect(background.contrast(with: gold) >= floor)
        // The wash is a visible step away from every neutral row background.
        let rest = gold.over(background, opacity: Metrics.trackWashOpacity)
        for neutral in [Palette.bg, Palette.zebra, Palette.raised] {
            let step = try rest.warmth - RGB(neutral).warmth
            #expect(step > 0.03, "\(step)")
        }
        #expect(Metrics.trackWashActiveOpacity > Metrics.trackWashOpacity)
    }

    // MARK: The live view, drawn offscreen

    /// Draws the mixed, unfiltered board in a window that is never ordered
    /// on screen, with nothing selected and nothing under the pointer, at a
    /// narrow and a wide width. Every unfinished track must show its gold
    /// edge and its gold wash at rest; the same board with its tracks taken
    /// out must show neither. The PNGs land in HOLY_BOARD_RENDER_DIR (or
    /// the temporary directory) for the eye.
    @Test @MainActor func tracksAreGoldAtRestAtNarrowAndWideWidths() async throws {
        let environment = ProcessInfo.processInfo.environment
        let outputDirectory = URL(fileURLWithPath: environment["HOLY_BOARD_RENDER_DIR"]
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("holy-board-track-render").path)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let defaults = UserDefaults.standard
        let keys = ["holy.board.inspectorWidth.v1", "holy.board.columns.v1"]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) {
                if let value {
                    defaults.set(value, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
        }
        defaults.set(Double(Metrics.inspectorDefaultWidth), forKey: keys[0])
        defaults.set("", forKey: keys[1])

        let board = try await TrackBoard.store()
        board.selectItem(nil)
        let plain = try await TrackBoard.store(json: TrackBoard.stateJSON(without: Set(ID.tracks)))
        plain.selectItem(nil)

        for (name, width) in [("narrow", CGFloat(900)), ("wide", CGFloat(1_728))] {
            let withTracks = try await TrackRender.draw(board, width: width)
            try withTracks.write(to: outputDirectory.appendingPathComponent("tracks-live-\(name).png"))
            let rows = CGFloat(ID.unfinishedTracks.count) * Metrics.rowHeight
            // Seven unfinished tracks, each a full row tall, less a little for antialiasing.
            #expect(withTracks.goldEdgePoints >= rows * 0.9, "\(name): \(withTracks.goldEdgePoints)")
            #expect(withTracks.goldWashPoints >= rows * 0.9, "\(name): \(withTracks.goldWashPoints)")

            let withoutTracks = try await TrackRender.draw(plain, width: width)
            try withoutTracks.write(to: outputDirectory.appendingPathComponent("tickets-only-\(name).png"))
            #expect(withoutTracks.goldEdgePoints == 0, "\(name): \(withoutTracks.goldEdgePoints)")
            #expect(withoutTracks.goldWashPoints == 0, "\(name): \(withoutTracks.goldWashPoints)")
        }

        // The same faces for the eye: the whole board, then a track-filtered
        // ledger under a search that its parent does not match.
        board.selectFilter(.all)
        try await TrackRender.draw(board, width: 1_280)
            .write(to: outputDirectory.appendingPathComponent("tracks-all-1280.png"))
        board.trackFilter = ID.alpha
        board.grep = "child"
        try await TrackRender.draw(board, width: 1_280)
            .write(to: outputDirectory.appendingPathComponent("track-filtered-1280.png"))
        try await TrackRender.draw(board, width: 900)
            .write(to: outputDirectory.appendingPathComponent("track-filtered-900.png"))
        board.selectItem(ID.alpha)
        try await TrackRender.draw(board, width: 1_280)
            .write(to: outputDirectory.appendingPathComponent("track-selected-1280.png"))
        print("HOLY_BOARD_TRACK_RENDER wrote: \(outputDirectory.path)")
        board.dismiss()
        plain.dismiss()
    }
}

// MARK: - Measuring

/// sRGB components in 0...1, for WCAG arithmetic.
private struct RGB {
    let red: Double
    let green: Double
    let blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init(_ color: Color) throws {
        try self.init(NSColor(color))
    }

    init(_ color: NSColor) throws {
        let converted = try #require(color.usingColorSpace(.sRGB))
        self.init(
            red: Double(converted.redComponent),
            green: Double(converted.greenComponent),
            blue: Double(converted.blueComponent)
        )
    }

    /// This color at `opacity` over an opaque backdrop.
    func over(_ backdrop: RGB, opacity: Double) -> RGB {
        .init(
            red: red * opacity + backdrop.red * (1 - opacity),
            green: green * opacity + backdrop.green * (1 - opacity),
            blue: blue * opacity + backdrop.blue * (1 - opacity)
        )
    }

    /// WCAG 2 relative luminance.
    var luminance: Double {
        func linear(_ value: Double) -> Double {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    func contrast(with other: RGB) -> Double {
        let lighter = max(luminance, other.luminance)
        let darker = min(luminance, other.luminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// Red over blue: positive for the gold wash, negative for the board's cool neutrals.
    var warmth: Double { red - blue }

    /// The solid gold of a track's leading edge, and nothing else the
    /// ledger draws in that column: the state stripes are blue, green, red
    /// (far less green than gold), or gray.
    var isGoldEdge: Bool { red > 0.7 && green > 0.6 && blue < 0.5 && warmth > 0.35 }

    /// The gold wash under a track row: dark and warm, where every neutral
    /// row background is dark and cool.
    var isGoldWash: Bool { red < 0.3 && warmth > 0.03 }
}

/// One offscreen drawing of the Board, sampled down two columns of the
/// ledger: the leading edge of every row, and the gap after the stripe
/// column, where a row draws nothing but its background.
private struct TrackRender {
    let png: Data
    /// Points of ledger height whose leading edge is gold.
    let goldEdgePoints: CGFloat
    /// Points of ledger height whose row background is the gold wash.
    let goldWashPoints: CGFloat

    func write(to url: URL) throws {
        try png.write(to: url)
    }

    @MainActor static func draw(_ store: HolyMannaBoardModeStore, width: CGFloat) async throws -> TrackRender {
        let height: CGFloat = 900
        let view = HolyMannaBoardView(store: store, onDismiss: {}, onFocusPeer: { _ in false })
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        defer { window.contentView = nil }
        hosting.layoutSubtreeIfNeeded()
        // Two turns of the main loop let SwiftUI settle its layout.
        try await Task.sleep(nanoseconds: 150_000_000)
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))

        // The ledger starts at the page padding. The edge is the first
        // points of a row; the gap after the stripe column holds no glyph.
        let scale = CGFloat(bitmap.pixelsHigh) / height
        let edgeX = Int((Metrics.s4 + Metrics.trackEdgeWidth / 2) * scale)
        let gapX = Int((Metrics.s4 + Metrics.stripeColumnWidth + Metrics.columnGap / 2) * scale)
        var edge = 0
        var wash = 0
        for y in 0 ..< bitmap.pixelsHigh {
            if let color = bitmap.colorAt(x: edgeX, y: y), try RGB(color).isGoldEdge { edge += 1 }
            if let color = bitmap.colorAt(x: gapX, y: y), try RGB(color).isGoldWash { wash += 1 }
        }
        return .init(png: png, goldEdgePoints: CGFloat(edge) / scale, goldWashPoints: CGFloat(wash) / scale)
    }

    private typealias Metrics = HolyMannaBoardMetrics
}

private struct QuietPrewarmer: HolyMannaBoardPrewarming {
    func enqueueFocused(_ payload: HolyMannaStatePayload, context: HolyMannaBoardContext,
                        allowGeneration: Bool, usageGuardReason: String?, sink: @escaping HolyMannaWarmSink) async {}
    func enqueueEstate(_ payload: HolyMannaEstatePayload, baseContext: HolyMannaBoardContext,
                       focusedRoot: String?, allowGeneration: Bool, usageGuardReason: String?,
                       sink: @escaping HolyMannaWarmSink) async {}
    func waitUntilIdle() async {}
}

// MARK: - The board

/// Rows of `agent-do manna state --json` from a scratch board built for
/// this suite on 2026-11-05 (agent-do dcbb6cf, manna-core 0.1.0) under an
/// isolated AGENT_DO_HOME, in the buckets that run produced.
///
/// The five paired tracks were made with `create --type track` and driven
/// by the CLI into every state the core derives: ready (Alpha, one of three
/// items done), claimed (Beta), blocked by a ticket (Gamma), closed (Delta),
/// and item-less (Empty). The four container tracks were appended to the
/// scratch ledger in the stored shape a core older than 8e78689 wrote, with
/// no prompt and no handoff_digest, which is how this repository's own
/// container tracks are stored; their children and the block on one of them
/// went through the CLI. Every derived field is the core's: `effective`,
/// `children`, `blockers`, `track_title`, `handoff_exists`, and the buckets.
///
/// The only synthetic rows in the suite come from `rewriting`, which takes
/// one of these rows and changes the fields a test names.
private enum TrackBoard {
    static let root = "/synthetic/track-board"

    enum ID {
        static let ordinary = "mn-947e1a"
        /// A ticket whose title begins "TRACK:".
        static let decoy = "mn-40db2e"
        /// Paired, ready: one item done, one ready, one blocked.
        static let alpha = "mn-8c2891"
        static let alphaOne = "mn-2089f0"
        static let alphaTwo = "mn-f781f1"
        static let alphaThree = "mn-074be3"
        /// Paired and claimed.
        static let beta = "mn-34c53d"
        static let betaOne = "mn-88f62b"
        /// Paired, blocked by the ordinary ticket.
        static let gamma = "mn-7ac435"
        static let gammaOne = "mn-2a31a4"
        /// Paired and closed.
        static let delta = "mn-d6b9d8"
        static let deltaOne = "mn-e0acd9"
        /// Paired, with no items.
        static let empty = "mn-bcd3e2"
        /// A container: no work order, open, one of two items done.
        static let container = "mn-c0ffe1"
        static let containerOne = "mn-6b5731"
        static let containerTwo = "mn-38395d"
        /// A container blocked by the ordinary ticket.
        static let blockedContainer = "mn-c0ffe2"
        static let blockedContainerChild = "mn-00d020"
        /// A container closed before tracks carried work orders.
        static let finishedContainer = "mn-c0ffe3"
        static let finishedContainerChild = "mn-3c9533"
        /// A container with no items.
        static let emptyContainer = "mn-c0ffe4"

        static let containers = [container, blockedContainer, finishedContainer, emptyContainer]
        static let tracks = [alpha, beta, gamma, delta, empty] + containers
        static let unfinishedTracks = [alpha, beta, gamma, empty, container, blockedContainer, emptyContainer]
    }

    /// `all`, in the core's order. Each element is the core's JSON for one row, compacted, its values untouched.
    static let all: [String] = [
        // ordinary: item, status open, effective ready
        #"{"blocked_by":[],"blockers":[],"claimant":null,"commits":[],"created_at":"2026-11-05T21:12:49.740886Z","decision":false,"dependents":["mn-7ac435","mn-c0ffe2"],"description":"an ordinary untracked item","effective":"ready","handoff_digest":"sha256:6dada55df93186650d117529e148f9b7df62cdf6bd6d99f9766f25ae1ea4c1ff","handoff_exists":true,"id":"mn-947e1a","kind":"item","managed":null,"order":null,"prompt":".handoff/mn-947e1a-ordinary-ticket.md","relations":[],"status":"open","title":"Ordinary ticket","title_plain":"Ordinary ticket","track_title":null,"updated_at":"2026-11-05T21:12:49.756860Z"}"#,
        // decoy: item, status open, effective ready
        #"{"blocked_by":[],"blockers":[],"claimant":null,"commits":[],"created_at":"2026-11-05T21:12:50.151229Z","decision":false,"dependents":[],"description":"an ordinary item whose title carries a track prefix","effective":"ready","handoff_digest":"sha256:8d8b43f39585adb2eed5d9ee5f05b467177ea2ed332615ece941012acdeb29e5","handoff_exists":true,"id":"mn-40db2e","kind":"item","managed":null,"order":null,"prompt":".handoff/mn-40db2e-track-decoy-ticket-that-only-looks-like-a-track.md","relations":[],"status":"open","title":"TRACK: decoy ticket that only looks like a track","title_plain":"TRACK: decoy ticket that only looks like a track","track_title":null,"updated_at":"2026-11-05T21:12:50.165647Z"}"#,
        // alpha: track, status open, effective ready
        #"{"blocked_by":[],"blockers":[],"children":{"added_since_claim":[],"decisions":[],"done":1,"dreams":0,"eligible":["mn-f781f1"],"held":[],"next":"mn-f781f1","open":2,"stall":null,"total":3,"waiting":[{"blocked_by":["mn-f781f1"],"cycle":false,"id":"mn-074be3","missing":[]}]},"claimant":null,"commits":[],"created_at":"2026-11-05T21:12:50.555301Z","decision":false,"dependents":[],"description":"a paired track with one done, one ready, and one blocked item","effective":"ready","handoff_digest":"sha256:3302dde426fb6077a30574935b8ea5b976447706da552baacb0b9913fda3314e","handoff_exists":true,"id":"mn-8c2891","kind":"track","managed":null,"order":null,"prompt":".handoff/mn-8c2891-alpha-program.md","relations":[],"status":"open","title":"Alpha program","title_plain":"Alpha program","track_title":null,"type":"track","updated_at":"2026-11-05T21:12:50.569838Z"}"#,
        // alphaTwo: item, status open, effective ready
        #"{"blocked_by":[],"blockers":[],"claimant":null,"commits":[],"created_at":"2026-11-05T21:12:51.386702Z","decision":false,"dependents":["mn-074be3"],"description":"the ready child","effective":"ready","handoff_digest":"sha256:b813c481a21c86734ba17cdaf8d5d2c29d807116e5205f046c53aeea3cd2131a","handoff_exists":true,"id":"mn-f781f1","kind":"item","managed":null,"order":null,"prompt":".handoff/mn-f781f1-alpha-child-two.md","relations":[],"status":"open","title":"Alpha child two","title_plain":"Alpha child two","track":"mn-8c2891","track_title":"Alpha program","updated_at":"2026-11-05T21:12:51.401970Z"}"#,
        // alphaThree: item, status blocked, effective waiting
        #"{"blocked_by":["mn-f781f1"],"blockers":[{"id":"mn-f781f1","status":"open","title":"Alpha child two"}],"claimant":null,"commits":[],"created_at":"2026-11-05T21:12:51.794046Z","decision":false,"dependents":[],"description":"the blocked child","effective":"waiting","handoff_digest":"sha256:c86ad18037e4d3dc1a6c5b81c33a36c65c87610f0246a618c786a3f5d9f90944","handoff_exists":true,"id":"mn-074be3","kind":"item","managed":null,"order":null,"prompt":".handoff/mn-074be3-alpha-child-three.md","relations":[],"status":"blocked","title":"Alpha child three","title_plain":"Alpha child three","track":"mn-8c2891","track_title":"Alpha program","updated_at":"2026-11-05T21:12:52.212690Z"}"#,
        // alphaOne: item, status done, effective done
        #"{"blocked_by":[],"blockers":[],"claimant":{"age":"0s ago","attention":"present","goal":null,"label":"claude-dc81fa18986d4ffa","liveness":"active","pulse":null,"runtime":"claude"},"claimed_at":"2026-11-05T21:12:52.644563Z","claimed_by":"claude-dc81fa18986d4ffa","commits":[],"created_at":"2026-11-05T21:12:50.967349Z","decision":false,"dependents":[],"description":"the done child","effective":"done","handoff_digest":"sha256:20eb4f7bc0bd4734c8cd31a5dec28ae12d806a5c9304d4639c6d70b64c6a58c5","handoff_exists":true,"id":"mn-2089f0","kind":"item","managed":null,"order":null,"prompt":".handoff/mn-2089f0-alpha-child-one.md","relations":[],"status":"done","title":"Alpha child one","title_plain":"Alpha child one","track":"mn-8c2891","track_title":"Alpha program","updated_at":"2026-11-05T21:12:53.030560Z"}"#,
        // betaOne: item, status open, effective ready
        #"{"blocked_by":[],"blockers":[],"claimant":null,"commits":[],"created_at":"2026-11-05T21:12:53.920400Z","decision":false,"dependents":[],"description":"the held track's open child","effective":"ready","handoff_digest":"sha256:f44b648d6a8178db178847fe4eeabc7df107355d3c763c93b745099a0d3ecbf4","handoff_exists":true,"id":"mn-88f62b","kind":"item","managed":null,"order":null,"prompt":".handoff/mn-88f62b-beta-child-one.md","relations":[],"status":"open","title":"Beta child one","title_plain":"Beta child one","track":"mn-34c53d","track_title":"Beta program","updated_at":"2026-11-05T21:12:53.935680Z"}"#,
        // beta: track, status in_progress, effective active
        #"{"blocked_by":[],"blockers":[],"children":{"added_since_claim":[],"decisions":[],"done":0,"dreams":0,"eligible":["mn-88f62b"],"held":[],"next":"mn-88f62b","open":1,"stall":null,"total":1,"waiting":[]},"claimant":{"age":"0s ago","attention":"present","goal":null,"label":"claude-dc81fa18986d4ffa","liveness":"active","pulse":null,"runtime":"claude"},"claimed_at":"2026-11-05T21:12:54.408519Z","claimed_by":"claude-dc81fa18986d4ffa","commits":[],"created_at":"2026-11-05T21:12:53.494491Z","decision":false,"dependents":[],"description":"a paired track a worker holds","effective":"active","handoff_digest":"sha256:5db4cf9ad7ed7c329f55999d654e088aec2c324a2224d423dca9f0de2daf65c9","handoff_exists":true,"id":"mn-34c53d","kind":"track","managed":null,"order":null,"prompt":".handoff/mn-34c53d-beta-program.md","relations":[],"status":"in_progress","title":"Beta program","title_plain":"Beta program","track_title":null,"type":"track","updated_at":"2026-11-05T21:12:54.408519Z"}"#,
        // gammaOne: item, status open, effective ready
        #"{"blocked_by":[],"blockers":[],"claimant":null,"commits":[],"created_at":"2026-11-05T21:12:55.191996Z","decision":false,"dependents":[],"description":"the blocked track's open child","effective":"ready","handoff_digest":"sha256:e3f92759b3aa6eb556465c635a088d140dd4b09bb2ce77998f221ba6483ec62f","handoff_exists":true,"id":"mn-2a31a4","kind":"item","managed":null,"order":null,"prompt":".handoff/mn-2a31a4-gamma-child-one.md","relations":[],"status":"open","title":"Gamma child one","title_plain":"Gamma child one","track":"mn-7ac435","track_title":"Gamma program","updated_at":"2026-11-05T21:12:55.206591Z"}"#,
        // gamma: track, status blocked, effective waiting
        #"{"blocked_by":["mn-947e1a"],"blockers":[{"id":"mn-947e1a","status":"open","title":"Ordinary ticket"}],"children":{"added_since_claim":[],"decisions":[],"done":0,"dreams":0,"eligible":["mn-2a31a4"],"held":[],"next":"mn-2a31a4","open":1,"stall":null,"total":1,"waiting":[]},"claimant":null,"commits":[],"created_at":"2026-11-05T21:12:54.776628Z","decision":false,"dependents":[],"description":"a paired track blocked by an ordinary item","effective":"waiting","handoff_digest":"sha256:93d8d47b90128bd6f4822862d7e377580739c05602e7ed076416dfcc98439442","handoff_exists":true,"id":"mn-7ac435","kind":"track","managed":null,"order":null,"prompt":".handoff/mn-7ac435-gamma-program.md","relations":[],"status":"blocked","title":"Gamma program","title_plain":"Gamma program","track_title":null,"type":"track","updated_at":"2026-11-05T21:12:55.600350Z"}"#,
        // deltaOne: item, status done, effective done
        #"{"blocked_by":[],"blockers":[],"claimant":{"age":"0s ago","attention":"present","goal":null,"label":"claude-dc81fa18986d4ffa","liveness":"active","pulse":null,"runtime":"claude"},"claimed_at":"2026-11-05T21:12:56.842919Z","claimed_by":"claude-dc81fa18986d4ffa","commits":[],"created_at":"2026-11-05T21:12:56.376254Z","decision":false,"dependents":[],"description":"the closed track's done child","effective":"done","handoff_digest":"sha256:5574667470e4ddfe30b63c5b65cfdbe074022cd10e4536d6ba8b133fe5c2601c","handoff_exists":true,"id":"mn-e0acd9","kind":"item","managed":null,"order":null,"prompt":".handoff/mn-e0acd9-delta-child-one.md","relations":[],"status":"done","title":"Delta child one","title_plain":"Delta child one","track":"mn-d6b9d8","track_title":"Delta program","updated_at":"2026-11-05T21:12:57.210544Z"}"#,
        // delta: track, status done, effective done
        #"{"blocked_by":[],"blockers":[],"children":{"added_since_claim":[],"decisions":[],"done":1,"dreams":0,"eligible":[],"held":[],"next":null,"open":0,"stall":"every item is done; the track can close","total":1,"waiting":[]},"claimant":{"age":"0s ago","attention":"present","goal":null,"label":"claude-dc81fa18986d4ffa","liveness":"active","pulse":null,"runtime":"claude"},"claimed_at":"2026-11-05T21:12:57.725240Z","claimed_by":"claude-dc81fa18986d4ffa","commits":[],"created_at":"2026-11-05T21:12:55.959495Z","decision":false,"dependents":[],"description":"a paired track closed after its only item","effective":"done","handoff_digest":"sha256:5bc9ea9a02d1bc8eefb1b6c525ba8053282437de4e1d5f725e6d428b1a913e48","handoff_exists":true,"id":"mn-d6b9d8","kind":"track","managed":null,"order":null,"prompt":".handoff/mn-d6b9d8-delta-program.md","relations":[],"status":"done","title":"Delta program","title_plain":"Delta program","track_title":null,"type":"track","updated_at":"2026-11-05T21:12:58.092561Z"}"#,
        // empty: track, status open, effective waiting
        #"{"blocked_by":[],"blockers":[],"children":{"added_since_claim":[],"decisions":[],"done":0,"dreams":0,"eligible":[],"held":[],"next":null,"open":0,"stall":"no items in this track","total":0,"waiting":[]},"claimant":null,"commits":[],"created_at":"2026-11-05T21:12:58.526959Z","decision":false,"dependents":[],"description":"a paired track with no items","effective":"waiting","handoff_digest":"sha256:327af87af5c30116c5fb9a3a10198fd4970eaea0655d4894c9273509b4daf0a6","handoff_exists":true,"id":"mn-bcd3e2","kind":"track","managed":null,"order":null,"prompt":".handoff/mn-bcd3e2-empty-program.md","relations":[],"status":"open","title":"Empty program","title_plain":"Empty program","track_title":null,"type":"track","updated_at":"2026-11-05T21:12:58.543938Z"}"#,
        // containerTwo: item, status open, effective ready
        #"{"blocked_by":[],"blockers":[],"claimant":null,"commits":[],"created_at":"2026-11-05T21:13:27.817329Z","decision":false,"dependents":[],"description":"the container's open child","effective":"ready","handoff_digest":"sha256:8788eef6f3a6684589a130fcb257c2313f04ca669ba00957d5a64b6c5f9b0a96","handoff_exists":true,"id":"mn-38395d","kind":"item","managed":null,"order":null,"prompt":".handoff/mn-38395d-container-child-two.md","relations":[],"status":"open","title":"Container child two","title_plain":"Container child two","track":"mn-c0ffe1","track_title":"Container program","updated_at":"2026-11-05T21:13:27.835231Z"}"#,
        // containerOne: item, status done, effective done
        #"{"blocked_by":[],"blockers":[],"claimant":{"age":"0s ago","attention":"present","goal":null,"label":"claude-dc81fa18986d4ffa","liveness":"active","pulse":null,"runtime":"claude"},"claimed_at":"2026-11-05T21:13:28.281084Z","claimed_by":"claude-dc81fa18986d4ffa","commits":[],"created_at":"2026-11-05T21:13:27.401164Z","decision":false,"dependents":[],"description":"the container's done child","effective":"done","handoff_digest":"sha256:f9b39619772ae1b2b4b0cf3a097721863370a1e53db84cf189db5623508171ed","handoff_exists":true,"id":"mn-6b5731","kind":"item","managed":null,"order":null,"prompt":".handoff/mn-6b5731-container-child-one.md","relations":[],"status":"done","title":"Container child one","title_plain":"Container child one","track":"mn-c0ffe1","track_title":"Container program","updated_at":"2026-11-05T21:13:28.676932Z"}"#,
        // blockedContainerChild: item, status open, effective ready
        #"{"blocked_by":[],"blockers":[],"claimant":null,"commits":[],"created_at":"2026-11-05T21:13:29.111797Z","decision":false,"dependents":[],"description":"the blocked container's open child","effective":"ready","handoff_digest":"sha256:2b72f0c4c33c8ea94958f57f1bd9a3bb62d8e6b4e1c598b153fff170273b799b","handoff_exists":true,"id":"mn-00d020","kind":"item","managed":null,"order":null,"prompt":".handoff/mn-00d020-blocked-container-child.md","relations":[],"status":"open","title":"Blocked container child","title_plain":"Blocked container child","track":"mn-c0ffe2","track_title":"Blocked container","updated_at":"2026-11-05T21:13:29.125415Z"}"#,
        // blockedContainer: track, status blocked, effective track
        #"{"blocked_by":["mn-947e1a"],"blockers":[{"id":"mn-947e1a","status":"open","title":"Ordinary ticket"}],"children":{"added_since_claim":[],"decisions":[],"done":0,"dreams":0,"eligible":["mn-00d020"],"held":[],"next":"mn-00d020","open":1,"stall":null,"total":1,"waiting":[]},"claimant":null,"commits":[],"created_at":"2026-11-05T21:14:01Z","decision":false,"dependents":[],"description":"an older container track that waits on an ordinary item","effective":"track","handoff_exists":null,"id":"mn-c0ffe2","kind":"track","managed":null,"order":null,"relations":[],"status":"blocked","title":"Blocked container","title_plain":"Blocked container","track_title":null,"type":"track","updated_at":"2026-11-05T21:13:29.519630Z"}"#,
        // finishedContainerChild: item, status done, effective done
        #"{"blocked_by":[],"blockers":[],"claimant":{"age":"0s ago","attention":"present","goal":null,"label":"claude-dc81fa18986d4ffa","liveness":"active","pulse":null,"runtime":"claude"},"claimed_at":"2026-11-05T21:13:30.350574Z","claimed_by":"claude-dc81fa18986d4ffa","commits":[],"created_at":"2026-11-05T21:13:29.879763Z","decision":false,"dependents":[],"description":"the finished container's done child","effective":"done","handoff_digest":"sha256:2f91e7854ebc91e8efd29e12721d62bc8cbb106f91b0f1ed83c1dbb0ff8ed6bb","handoff_exists":true,"id":"mn-3c9533","kind":"item","managed":null,"order":null,"prompt":".handoff/mn-3c9533-finished-container-child.md","relations":[],"status":"done","title":"Finished container child","title_plain":"Finished container child","track":"mn-c0ffe3","track_title":"Finished container","updated_at":"2026-11-05T21:13:30.720584Z"}"#,
        // container: track, status open, effective track
        #"{"blocked_by":[],"blockers":[],"children":{"added_since_claim":[],"decisions":[],"done":1,"dreams":0,"eligible":["mn-38395d"],"held":[],"next":"mn-38395d","open":1,"stall":null,"total":2,"waiting":[]},"claimant":null,"commits":[],"created_at":"2026-11-05T21:14:00Z","decision":false,"dependents":[],"description":"an older container track with no dispatch work order","effective":"track","handoff_exists":null,"id":"mn-c0ffe1","kind":"track","managed":null,"order":null,"relations":[],"source":"track presentation fixture","status":"open","title":"Container program","title_plain":"Container program","track_title":null,"type":"track","updated_at":"2026-11-05T21:14:00Z"}"#,
        // finishedContainer: track, status done, effective track
        #"{"blocked_by":[],"blockers":[],"children":{"added_since_claim":[],"decisions":[],"done":1,"dreams":0,"eligible":[],"held":[],"next":null,"open":0,"stall":"every item is done; the track can close","total":1,"waiting":[]},"claimant":{"age":null,"attention":"unseen","goal":null,"label":"claude-fixture00000000","liveness":"unseen","pulse":null,"runtime":null},"claimed_at":"2026-11-05T21:14:02.400Z","claimed_by":"claude-fixture00000000","commits":[],"created_at":"2026-11-05T21:14:02Z","decision":false,"dependents":[],"description":"an older container track closed before tracks carried work orders","effective":"track","handoff_exists":null,"id":"mn-c0ffe3","kind":"track","managed":null,"order":null,"relations":[],"status":"done","title":"Finished container","title_plain":"Finished container","track_title":null,"type":"track","updated_at":"2026-11-05T21:14:02.500Z"}"#,
        // emptyContainer: track, status open, effective track
        #"{"blocked_by":[],"blockers":[],"children":{"added_since_claim":[],"decisions":[],"done":0,"dreams":0,"eligible":[],"held":[],"next":null,"open":0,"stall":"no items in this track","total":0,"waiting":[]},"claimant":null,"commits":[],"created_at":"2026-11-05T21:14:03Z","decision":false,"dependents":[],"description":"an older container track with no items","effective":"track","handoff_exists":null,"id":"mn-c0ffe4","kind":"track","managed":null,"order":null,"relations":[],"status":"open","title":"Empty container","title_plain":"Empty container","track_title":null,"type":"track","updated_at":"2026-11-05T21:14:03Z"}"#,
    ]
    static let now = ["mn-34c53d"]
    static let next = ["mn-947e1a", "mn-40db2e", "mn-8c2891", "mn-f781f1", "mn-88f62b", "mn-2a31a4", "mn-38395d", "mn-00d020"]
    static let waveOne = ["mn-074be3", "mn-7ac435", "mn-bcd3e2"]

    struct Bucket {
        let id: String?
        let title: String
        let status: String?
        let items: [String]
    }

    /// The `tracks` bucket: a track's children, never its own row, then the `(no track)` orphans.
    static let trackBuckets: [Bucket] = [
        .init(id: "mn-8c2891", title: "Alpha program", status: "open", items: ["mn-f781f1", "mn-074be3", "mn-2089f0"]),
        .init(id: "mn-34c53d", title: "Beta program", status: "in_progress", items: ["mn-88f62b"]),
        .init(id: "mn-7ac435", title: "Gamma program", status: "blocked", items: ["mn-2a31a4"]),
        .init(id: "mn-d6b9d8", title: "Delta program", status: "done", items: ["mn-e0acd9"]),
        .init(id: "mn-bcd3e2", title: "Empty program", status: "open", items: []),
        .init(id: "mn-c0ffe1", title: "Container program", status: "open", items: ["mn-38395d", "mn-6b5731"]),
        .init(id: "mn-c0ffe2", title: "Blocked container", status: "blocked", items: ["mn-00d020"]),
        .init(id: "mn-c0ffe3", title: "Finished container", status: "done", items: ["mn-3c9533"]),
        .init(id: "mn-c0ffe4", title: "Empty container", status: "open", items: []),
        .init(id: nil, title: "(no track)", status: nil, items: ["mn-947e1a", "mn-40db2e"]),
    ]

    static let allIDs: [String] = all.map { raw in
        let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
        return object?["id"] as? String ?? ""
    }
    static let rowByID: [String: String] = Dictionary(uniqueKeysWithValues: zip(allIDs, all))

    static func row(_ id: String) -> String {
        rowByID[id] ?? "null"
    }

    static func item(_ id: String) throws -> HolyMannaBoardItem {
        try JSONDecoder().decode(HolyMannaBoardItem.self, from: Data(row(id).utf8))
    }

    /// One of the rows above with the named fields changed.
    static func rewriting(_ id: String, _ change: (inout [String: Any]) -> Void) throws -> String {
        let parsed = try JSONSerialization.jsonObject(with: Data(row(id).utf8))
        var object = try #require(parsed as? [String: Any])
        change(&object)
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return try #require(String(data: data, encoding: .utf8))
    }

    static func item(rewriting id: String, _ change: (inout [String: Any]) -> Void) throws -> HolyMannaBoardItem {
        let json = try rewriting(id, change)
        return try JSONDecoder().decode(HolyMannaBoardItem.self, from: Data(json.utf8))
    }

    /// The state envelope around the rows, in the buckets the core produced.
    /// `rewritten` swaps a row everywhere it is listed; `dropped` removes rows.
    static func stateJSON(rewritten: [String: String] = [:], without dropped: Set<String> = []) -> String {
        func rows(_ ids: [String]) -> String {
            ids.filter { !dropped.contains($0) }.map { rewritten[$0] ?? row($0) }.joined(separator: ",")
        }
        func quoted(_ value: String?) -> String {
            value.map { "\"\($0)\"" } ?? "null"
        }
        let buckets = trackBuckets
            .filter { bucket in bucket.id.map { !dropped.contains($0) } ?? true }
            .map { bucket in
                "{\"id\":\(quoted(bucket.id)),\"title\":\(quoted(bucket.title)),"
                    + "\"status\":\(quoted(bucket.status)),\"items\":[\(rows(bucket.items))]}"
            }
            .joined(separator: ",")
        return """
        {"success":true,"generated_at":"2026-11-05T21:13:42.291638Z","name":"track-fixture","root":"\(root)",
         "total":\(allIDs.filter { !dropped.contains($0) }.count),
         "counts":{"active":1,"done":5,"ready":8,"track":4,"waiting":3},
         "status_counts":{"blocked":3,"done":6,"in_progress":1,"open":11},
         "now":[\(rows(now))],"next":[\(rows(next))],"waves":[{"wave":1,"items":[\(rows(waveOne))]}],"unlayered":[],
         "dreams":[],"decisions":[],"peers":[],"attention":{},"coord":{},
         "tracks":[\(buckets)],
         "drift":{"present":false,"count":0,"kinds":{},"findings":[]},"git":{"dirty_paths":0,"is_repo":true},"board":{},
         "all":[\(rows(allIDs))]}
        """
    }

    static func state(
        rewritten: [String: String] = [:],
        without dropped: Set<String> = []
    ) throws -> HolyMannaStatePayload {
        try JSONDecoder().decode(
            HolyMannaStatePayload.self,
            from: Data(stateJSON(rewritten: rewritten, without: dropped).utf8)
        )
    }

    /// A store that has read the board through a stub client: no CLI, no
    /// model, and no worker unless a test hands it a launcher to count.
    @MainActor static func store(
        json: String = stateJSON(),
        launcher: (@MainActor (HolySessionLaunchSpec) throws -> UUID)? = nil
    ) async throws -> HolyMannaBoardModeStore {
        let client = HolyMannaBoardClient { _, _ in .init(stdout: json, stderr: "", exitCode: 0) }
        let store = HolyMannaBoardModeStore(workerPlanner: .fixture, client: client, workerLauncher: launcher, prewarmer: QuietPrewarmer())
        store.prepare(context: .init(boardRoot: root, remoteHost: nil))
        for _ in 0 ..< 400 where store.state == nil && store.boardFailure == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(store.boardFailure == nil, Comment(rawValue: store.boardFailure ?? "the board read failed"))
        _ = try #require(store.state)
        return store
    }
}
