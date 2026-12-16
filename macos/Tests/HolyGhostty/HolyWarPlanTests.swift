import AppKit
import Foundation
import Testing
@testable import Ghostty

/// War Plan's wave plan (mn-4e80f3; renamed and rebuilt as a popup in
/// mn-64d75e), read from `manna state` as manna-core emitted it. The two
/// captures under Fixtures/war-plan are one scratch campaign, before and
/// after its first builder closed; the board root, the staffing file's path
/// and the campaign's own name were replaced with synthetic ones.
struct HolyWarPlanTests {
    typealias IDs = WarPlanFixtures.IDs

    @Test func canonicalPlanOwnsWaveNumbersOrderSectionsAndLaunchSet() throws {
        let state = try canonicalState()
        let plan = HolyWarPlan.build(state: state, track: nil, grep: "")
        #expect(plan.waves.compactMap(\.number) == [7, 11])
        #expect(plan.waves[0].rows.map(\.id) == ["mn-000002", "mn-000001", "mn-000003", "mn-000004", "mn-000005", "mn-000006"])
        #expect(plan.waves[0].rows.map(\.section) == [.builders, .builders, .maintenance, .verifyAndSpecs, .checks, .waiting])
        #expect(HolyWarPlan.launchableRows(in: plan.waves[0], context: WarPlanFixtures.context).map(\.id)
            == ["mn-000002", "mn-000001"])
        #expect(HolyWarPlan.launchableRows(in: plan.waves[1], context: WarPlanFixtures.context).map(\.id) == ["mn-000007"])
        #expect(plan.waves.allSatisfy { $0.waitsOnWave == nil && !$0.isFinalGate })
        #expect(plan.row(id: "mn-000006")?.dispatchReason == "dependencies_not_done")
        // All rows deliberately share a legacy touch path and wave_hint=99.
        // Neither can alter a supplied canonical pack.
        #expect(plan.row(id: "mn-000001")?.pacedAfterRefs.isEmpty == true)
        let filtered = HolyWarPlan.build(state: state, track: nil, grep: "mn-000007")
        #expect(filtered.row(id: "mn-000007")?.wave == 11)
    }

    @Test func absentUnknownMalformedAndDuplicatePlansCannotLaunch() throws {
        for damage in 0..<5 {
            let state = try canonicalState { payload in
                if damage == 0 { payload["dispatch_plan"] = nil; return }
                if damage == 1 { payload["dispatch_plan"] = "broken"; return }
                var plan = payload["dispatch_plan"] as? [String: Any] ?? [:]
                if damage == 2 { plan["schema"] = "manna-dispatch-plan/99" }
                if damage == 3 { plan["boards"] = [["root": "/other"]] }
                if damage == 4 {
                    var waves = plan["waves"] as? [[String: Any]] ?? []
                    waves.append(waves[0]); plan["waves"] = waves
                }
                payload["dispatch_plan"] = plan
            }
            let plan = HolyWarPlan.build(state: state, track: nil, grep: "")
            #expect(plan.total == 7)
            #expect(plan.waves.allSatisfy { HolyWarPlan.launchableRows(in: $0, context: WarPlanFixtures.context).isEmpty })
            #expect(plan.waves.flatMap(\.rows).allSatisfy { $0.section == .unavailable })
        }
    }

    @Test func canonicalCatalogTextIsVerbatimAndExcludedDrawersStayFolded() throws {
        let state = try canonicalState()
        let plan = HolyWarPlan.build(state: state, track: nil, grep: "")
        let row = try #require(plan.row(id: "mn-000001"))
        #expect(HolyWarPlan.matches(row.item, grep: "Canonical title"))
        #expect(HolyWarPlan.matches(row.item, grep: "Keep the second sentence"))
        #expect(row.item.steward?.workKind == "build")
        #expect(row.item.steward?.readiness == "ready")
        #expect(row.item.steward?.footprint?.sharedSurfaces == ["shared.swift"])
        #expect(HolyWarPlanPresentation.cleanItemTokens(row).plain == "mn-000001 [P1] [Keep these brackets] Canonical title")
        #expect(HolyWarPlanPresentation.scopeText(row) == "Canonical summary. Keep the second sentence.")
        let entries = HolyWarPlanPresentation.entries(for: plan, foldsFinished: true, search: "", scoped: false)
        let visible = entries.compactMap { entry -> String? in
            if case let .row(row) = entry.kind { return row.id }; return nil
        }
        #expect(!visible.contains("mn-000003") && !visible.contains("mn-000004") && !visible.contains("mn-000005"))
        let searched = HolyWarPlanPresentation.entries(for: plan, foldsFinished: true, search: "mn-", scoped: false)
        #expect(searched.compactMap { entry -> String? in
            if case let .row(row) = entry.kind { return row.id }; return nil
        }.count == 7)
    }

    private func canonicalState(edit: ((inout [String: Any]) -> Void)? = nil) throws -> HolyMannaStatePayload {
        let rows = (1...7).map { number -> [String: Any] in
            var row = WarPlanFixtures.row(String(format: "mn-%06d", number), title: "[TESTS] Authored title")
            row["dispatch"] = ["wave_hint": 99]
            row["steward"] = ["fresh": true, "work_kind": "build", "readiness": "ready", "priority": "p1",
                              "display_title": "[Keep these brackets] Canonical title",
                              "summary": "Canonical summary. Keep the second sentence.",
                              "touch_paths": ["same.swift"],
                              "footprint": ["paths": ["same.swift"], "shared_surfaces": ["shared.swift"]]]
            return row
        }
        let raw = try WarPlanFixtures.syntheticJSON(name: "test", root: WarPlanFixtures.root, boardID: nil, rows: rows)
        var payload = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        payload["dispatch_plan"] = WarPlanFixtures.dispatchPlan(root: WarPlanFixtures.root, boardID: nil, rows: rows, sections: [
            (7, ["launchable_builders": ["mn-000002", "mn-000001"], "folded_maintenance": ["mn-000003"],
                 "folded_verify_and_specs": ["mn-000004"], "folded_checks": ["mn-000005"], "waiting": ["mn-000006"]]),
            (11, ["launchable_builders": ["mn-000007"]]),
        ])
        edit?(&payload)
        return try JSONDecoder().decode(HolyMannaStatePayload.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    // MARK: Suspected blockers and live runs (mn-4467a8)

    @Test func stewardsSuspectedBlockerHoldsTheRowSaysWhyAndOffersOneClickBlock() throws {
        typealias Plan = HolyWarPlanPresentation
        typealias Live = WarPlanFixtures.Live
        let context = WarPlanFixtures.context
        let state = try WarPlanFixtures.liveRunState()
        #expect(state.steward?.missingBlockers.first == HolyMannaStewardMissingBlocker(
            issueID: Live.suspected, blockedBy: Live.export, rationale: Live.suspectedRationale))
        let plan = HolyWarPlan.build(state: state, track: nil, grep: "")
        let wave = try #require(plan.waves.first { $0.number == 1 })
        let facts = HolyWarPlanWaveFacts(wave)

        let row = try #require(plan.row(id: Live.suspected))
        #expect(row.section == .waiting && row.dispatchReason == "suspected_missing_blocker")
        // Not yet on the board: no standing blocker until [Block] writes it.
        #expect(row.blockerRefs.isEmpty && row.hasSuspectedBlocker)
        #expect(row.suspectedMissingBlockers
            == [.init(issueID: Live.suspected, blockedBy: Live.export, rationale: Live.suspectedRationale)])
        #expect(Plan.badge(for: row) == .init(label: "SUSPECTED BLOCKER", tone: .check))
        #expect(Plan.secondaryBadge(for: row) == nil)
        let waits = Plan.waitsAndPacingTokens(row, wave: facts)
        #expect(waits.plain == "Suspected: \(Live.export)\n\(Live.suspectedRationale)")
        #expect(waits.texts(.id) == [Live.export])
        #expect(!waits.plain.contains("_") && !waits.plain.lowercased().contains("suspected missing blocker"))
        #expect(Plan.blockControlTitle(for: row) == "[Block \(Live.export)]")
        let cells = HolyWarPlanRowCells(row: row, wave: facts, pickerDefault: .init())
        #expect(cells.blockTitle == "[Block \(Live.export)]" && cells.badge.label == "SUSPECTED BLOCKER")

        // Neither launch takes it, and both say why in words.
        #expect(!HolyWarPlan.launchableRows(in: wave, context: context).map(\.id).contains(Live.suspected))
        #expect(HolyWarPlan.waveLaunchRefusal(for: row, context: context) == "Manna has not authorized this row "
            + "for wave launch: Steward suspects a missing blocker (\(Live.export)). Block it first.")
        #expect(HolyWarPlan.individualLaunchRefusal(for: row, context: context) == "\(Live.suspected) cannot be "
            + "launched yet: Steward suspects a missing blocker (\(Live.export)). Block it first.")

        // Several suggestions on one row are one batch: [Block 2].
        let double = try #require(plan.row(id: Live.doubleSuspect))
        #expect(double.suspectedMissingBlockers.map(\.blockedBy) == [Live.export, Live.live])
        #expect(Plan.blockControlTitle(for: double) == "[Block 2]")
        // A suggestion the board already records is no longer a suspicion,
        // and a held row's reason reads in words, never in snake_case.
        let recorded = try #require(plan.row(id: Live.blockedMaintenance))
        #expect(recorded.suspectedMissingBlockers.isEmpty && Plan.blockControlTitle(for: recorded) == nil)
        #expect(Plan.waitsAndPacingTokens(recorded, wave: facts).plain == "Test & maintenance\nWaits on \(Live.export)")
        #expect(HolyWarPlan.reasonText("dependencies_not_done") == "Waiting on unfinished blockers")
        #expect(HolyWarPlan.reasonText("live_coord_overlap") == "A live worker is editing the same files")
        #expect(HolyWarPlan.reasonText("some_new_reason") == "Some new reason")
    }

    @Test func anUnblockedLiveRunStandsInItsOwnAreaOutsideTheWaveAndLaunchesAlone() throws {
        typealias Plan = HolyWarPlanPresentation
        typealias Live = WarPlanFixtures.Live
        let context = WarPlanFixtures.context
        let state = try WarPlanFixtures.liveRunState()
        // Both wire spellings are read, each surface once, the steward's own first.
        let steward = try #require(state.item(id: Live.live)?.steward)
        #expect(steward.liveSurfaces == ["staging_db", "cloud_storage"] && steward.isLiveRun)
        #expect(steward.footprint?.liveSurfaces == ["cloud_storage", "staging_db"])
        #expect(state.item(id: Live.export)?.steward?.liveSurfaces == [])

        let plan = HolyWarPlan.build(state: state, track: nil, grep: "")
        let wave = try #require(plan.waves.first { $0.number == 1 })
        let facts = HolyWarPlanWaveFacts(wave)
        #expect(wave.rows.map(\.id) == [Live.export, Live.live, Live.maintenance, Live.blockedMaintenance,
                                        Live.staleLive, Live.suspected, Live.doubleSuspect, Live.blockedLive])
        let row = try #require(plan.row(id: Live.live))
        #expect(row.section == .liveRuns && row.isLiveRun && row.effectiveWorkflowState == "ready")
        #expect(wave.ready == 1 && wave.liveRuns == 1)

        // Launch Wave never takes it; its own Claim & build does.
        #expect(HolyWarPlan.launchableRows(in: wave, context: context).map(\.id) == [Live.export])
        #expect(HolyWarPlan.skippedRows(in: wave, context: context) == ["1 live run · launch individually"])
        #expect(HolyWarPlan.waveLaunchRefusal(for: row, context: context)
            == "Manna has not authorized this row for wave launch: Live staging / batch run; launch it on its own.")
        #expect(HolyWarPlan.individualLaunchRefusal(for: row, context: context) == nil)
        #expect(Plan.badge(for: row) == Plan.liveRunBadge && Plan.secondaryBadge(for: row) == nil)
        #expect(Plan.liveRunBadge == .init(label: "LIVE RUN", tone: .check))
        #expect(Plan.waitsAndPacingTokens(row, wave: facts).plain
            == "Live staging / batch · launch individually · staging_db, cloud_storage")
        #expect(Plan.waveHeaderSubtitle(for: wave) == "1 ready now · 1 live run · 3 blocked")

        // Shown under its own header, never folded away with the verify drawer.
        let entries = Plan.entries(for: plan, foldsFinished: true, search: "", scoped: false)
        let lines = entries.map { entry -> String in
            switch entry.kind {
            case let .areaHeader(label): "area:\(label)"
            case let .row(row): row.id
            default: entry.id
            }
        }
        let header = try #require(lines.firstIndex(of: "area:\(Plan.liveRunsAreaLabel)"))
        #expect(Plan.liveRunsAreaLabel == "Live Staging & Batch · Launch Individually")
        #expect(lines[header + 1] == Live.live)
        #expect(lines.contains("area:Waiting") && !lines.contains(Live.staleLive))

        // An unblocked maintenance builder launches alone too; a blocked one waits.
        let maintenance = try #require(plan.row(id: Live.maintenance))
        #expect(HolyWarPlan.individualLaunchRefusal(for: maintenance, context: context) == nil)
        #expect(HolyWarPlan.waveLaunchRefusal(for: maintenance, context: context) != nil)
        let blockedMaintenance = try #require(plan.row(id: Live.blockedMaintenance))
        #expect(HolyWarPlan.individualLaunchRefusal(for: blockedMaintenance, context: context)
            == "\(Live.blockedMaintenance) cannot be launched yet: Waiting on unfinished blockers: \(Live.export).")
        // A live run the core held as stale stays in the drawer, unlaunchable.
        let stale = try #require(plan.row(id: Live.staleLive))
        #expect(stale.section == .verifyAndSpecs && stale.isLiveRun)
        #expect(HolyWarPlan.individualLaunchRefusal(for: stale, context: context)
            == "\(Live.staleLive) cannot be launched yet: Steward has not catalogued this item yet.")

        // Return re-reads the plan: a single-row sheet accepts the live run
        // and the unblocked maintenance row; a wave sheet takes builders only.
        let canonical = try #require(state.dispatchPlan)
        func authorizes(_ id: String, wave: Int?) -> Bool {
            HolyMannaBoardModeStore.freshPlanAuthorizes(
                canonical, fresh: state, itemID: id, boardRoot: WarPlanFixtures.root, wave: wave
            )
        }
        #expect(authorizes(Live.export, wave: 1) && authorizes(Live.export, wave: nil))
        #expect(authorizes(Live.live, wave: nil) && !authorizes(Live.live, wave: 1))
        #expect(authorizes(Live.maintenance, wave: nil) && !authorizes(Live.maintenance, wave: 1))
        for held in [Live.blockedMaintenance, Live.staleLive, Live.suspected, Live.blockedLive] {
            #expect(!authorizes(held, wave: nil), "\(held) must not pass the fresh check")
        }
    }

    @Test func supplysBlockedLiveRunWaitsWithBothFactsUntilItsBlockerIsDone() throws {
        typealias Plan = HolyWarPlanPresentation
        typealias Live = WarPlanFixtures.Live
        let context = WarPlanFixtures.context
        func plan(_ stage: WarPlanFixtures.LiveStage) throws -> (HolyWarPlanRow, HolyWarPlanWave) {
            let built = HolyWarPlan.build(state: try WarPlanFixtures.liveRunState(stage: stage), track: nil, grep: "")
            let wave = try #require(built.waves.first { $0.number == 1 })
            return (try #require(built.row(id: Live.blockedLive)), wave)
        }

        // Held on Steward's suspicion: both facts at a glance, and [Block].
        let (suspected, wave) = try plan(.suspected)
        #expect(suspected.section == .waiting && suspected.isLiveRun)
        #expect(Plan.badge(for: suspected) == Plan.suspectedBlockerBadge)
        #expect(Plan.secondaryBadge(for: suspected) == Plan.liveRunBadge)
        #expect(Plan.blockControlTitle(for: suspected) == "[Block \(Live.export)]")
        #expect(Plan.waitsAndPacingTokens(suspected, wave: HolyWarPlanWaveFacts(wave)).plain
            == "Suspected: \(Live.export)\n\(Live.blockedLiveRationale)\nLive staging / batch · paid_llm_batch")
        #expect(!HolyWarPlan.launchableRows(in: wave, context: context).map(\.id).contains(Live.blockedLive))
        #expect(HolyWarPlan.waveLaunchRefusal(for: suspected, context: context) != nil)
        #expect(HolyWarPlan.individualLaunchRefusal(for: suspected, context: context) != nil)

        // Once [Block] has recorded it, the row waits on that blocker.
        let (recorded, recordedWave) = try plan(.recorded)
        #expect(recorded.section == .waiting && recorded.suspectedMissingBlockers.isEmpty)
        #expect(recorded.blockerRefs.map(\.issueID) == [Live.export])
        #expect(Plan.badge(for: recorded) == .init(label: "BLOCKED", tone: .blocked))
        #expect(Plan.secondaryBadge(for: recorded) == Plan.liveRunBadge)
        #expect(Plan.blockControlTitle(for: recorded) == nil)
        #expect(Plan.waitsAndPacingTokens(recorded, wave: HolyWarPlanWaveFacts(recordedWave)).plain
            == "Waiting on unfinished blockers\nWaits on \(Live.export)\nLive staging / batch · paid_llm_batch")
        #expect(HolyWarPlan.individualLaunchRefusal(for: recorded, context: context)
            == "\(Live.blockedLive) cannot be launched yet: Waiting on unfinished blockers: \(Live.export).")

        // When the blocker is done, it is a live run like any other.
        let (free, freeWave) = try plan(.unblocked)
        #expect(free.section == .liveRuns && Plan.badge(for: free) == Plan.liveRunBadge)
        #expect(HolyWarPlan.individualLaunchRefusal(for: free, context: context) == nil)
        #expect(HolyWarPlan.launchableRows(in: freeWave, context: context).isEmpty)
    }

    // MARK: Decoding

    @Test func realCoreRowsDecodeTheirDispatchAndTheStaffingPolicy() throws {
        let state = try WarPlanFixtures.state(.firstBuilderClaimed)

        let interface = try #require(state.item(id: IDs.interface))
        let authored = try #require(interface.dispatch)
        #expect(authored.runtime == "claude")
        #expect(authored.tier == "flagship")
        #expect(authored.level == "high")
        #expect(authored.isolation == "checkout")
        #expect(authored.waveHint == 1)
        #expect(authored.rationale == "SwiftUI layout fits Claude")
        // The authored block names a tier; only the resolution names a model.
        #expect(authored.model == nil)
        let resolved = try #require(interface.dispatchResolved)
        #expect(resolved.actor == "builder")
        #expect(resolved.model == "fixture-claude-flagship")
        #expect(resolved.modelSource == "staffing_yaml")
        #expect(interface.staffedDispatch == resolved)

        let explicit = try #require(state.item(id: IDs.explicit)?.dispatchResolved)
        #expect(explicit.model == "fixture-explicit-model")
        #expect(explicit.modelSource == "explicit")
        #expect(explicit.tier == nil)
        #expect(explicit.waveHint == nil)

        // An owner's check resolves to an actor and a wave, and no worker.
        let fieldCheck = try #require(state.item(id: IDs.fieldCheck)?.dispatchResolved)
        #expect(fieldCheck.actor == "operator")
        #expect(fieldCheck.runtime == nil && fieldCheck.level == nil && fieldCheck.isolation == nil)
        #expect(fieldCheck.waveHint == 3)

        let unstaffed = try #require(state.item(id: IDs.unstaffed))
        #expect(unstaffed.dispatch == nil && unstaffed.dispatchResolved == nil && unstaffed.staffedDispatch == nil)

        let policy = try #require(state.staffing)
        #expect(policy.present && policy.valid && policy.error == nil)
        #expect(policy.defaults?.runtime == "codex")
        #expect(policy.defaults?.level == "max")
        #expect(policy.model(runtime: "codex", tier: "flagship") == "fixture-codex-flagship")
        #expect(policy.model(runtime: "codex", tier: "fast") == "fixture-codex-fast")
        #expect(policy.model(runtime: "claude", tier: "fast") == nil)
        // No tier asked for: the lab's own default tier answers.
        #expect(policy.model(runtime: "antigravity", tier: nil) == "fixture-agy-flagship")
        #expect(policy.runtimes["antigravity"]?.level == "high")
        #expect(policy.model(runtime: "opencode", tier: "flagship") == nil)
    }

    @Test func malformedStaffingNeverCostsTheBoardItsRows() throws {
        // A dispatch block that is not an object, a hint the core would
        // refuse, and a staffing snapshot of the wrong shape.
        let state = try WarPlanFixtures.state(.firstBuilderClaimed, edit: { payload in
            payload["staffing"] = "unreadable"
        }, editRow: { row in
            switch row["id"] as? String {
            case IDs.interface:
                row["dispatch"] = "claude"
                row["dispatch_resolved"] = ["runtime": 7, "wave_hint": "two", "level": ["max"]]
            case IDs.followUp:
                row["dispatch"] = ["wave_hint": 0]
                row["dispatch_resolved"] = ["wave_hint": 0]
            default:
                break
            }
        })
        #expect(state.staffing == nil)
        let interface = try #require(state.item(id: IDs.interface))
        #expect(interface.title == "Interface craft")
        #expect(interface.dispatch?.isEmpty == true)
        #expect(interface.staffedDispatch == nil)
        #expect(HolyWarPlanStaffing(dispatch: interface.staffedDispatch) == nil)
        let followUp = try #require(state.item(id: IDs.followUp))
        #expect(HolyWarPlan.waveHint(followUp) == nil)
        // The plan still places every item.
        #expect(HolyWarPlan.build(state: state, track: nil, grep: "").total == 8)

        // A core that predates staffing sends neither key.
        let older = try WarPlanFixtures.state(.firstBuilderClaimed, edit: { payload in
            payload["staffing"] = nil
        }, editRow: { row in
            row["dispatch"] = nil
            row["dispatch_resolved"] = nil
        })
        #expect(older.staffing == nil)
        let plan = HolyWarPlan.build(state: older, track: nil, grep: "")
        #expect(plan.waves.map(\.title) == ["Wave 1", "Wave 2", "Wave 3"])
        #expect(plan.waves.flatMap(\.rows).allSatisfy { $0.staffing == nil && $0.actor == .builder })
    }

    // MARK: Waves

    /// Closing a row removes it from its dependents' `blocked_by`
    /// (agent-manna `finish_issue_unlocked`); the second capture is that
    /// write. The hint is what keeps the finished row in its wave.

    @Test func aFinishedRowWithNoHintHasNoWaveOnRecord() throws {
        // The same finished row, had its ticket carried no dispatch block.
        let state = try WarPlanFixtures.state(.firstBuilderDone, editRow: { row in
            guard row["id"] as? String == IDs.systems else { return }
            row["dispatch"] = nil
            row["dispatch_resolved"] = nil
        })
        let plan = HolyWarPlan.build(state: state, track: nil, grep: "")
        #expect(plan.waves.map(\.title) == ["Done earlier", "Wave 1", "Wave 2", "Wave 3"])
        let earlier = plan.waves[0]
        #expect(earlier.kind == .earlier && earlier.number == nil)
        #expect(earlier.rows.map(\.id) == [IDs.systems])
        #expect(earlier.rows[0].wave == nil)
        #expect(earlier.isFinished && earlier.progress == "1/1 done" && earlier.cadence == "no wave on record")
        #expect(plan.waves[1].rows.map(\.id) == [IDs.interface, IDs.unstaffed, IDs.explicit])
        // Nothing can be launched from a list of finished work.
        #expect(HolyWarPlan.launchableRows(in: earlier, context: WarPlanFixtures.context).isEmpty)

        // Every row of a wave finished: the wave is finished, and the next
        // wave with work in it is the frontier.
        let wholeWave = try WarPlanFixtures.state(.firstBuilderDone, editRow: { row in
            let id = row["id"] as? String ?? ""
            if [IDs.interface, IDs.explicit, IDs.unstaffed].contains(id) {
                row["status"] = "done"
                row["effective"] = "done"
                row["dispatch"] = ["wave_hint": 1]
                row["dispatch_resolved"] = ["actor": "builder", "wave_hint": 1]
            } else if id == IDs.blockedUnstaffed {
                // Its blocker is finished now; the author holds it in wave 2.
                row["dispatch"] = ["wave_hint": 2]
                row["dispatch_resolved"] = ["actor": "builder", "wave_hint": 2]
            }
        })
        let finishedPlan = HolyWarPlan.build(state: wholeWave, track: nil, grep: "")
        #expect(finishedPlan.waves[0].isFinished && finishedPlan.waves[0].progress == "4/4 done")
        #expect(finishedPlan.waves[0].cadence == "no wave on record")
        #expect(finishedPlan.frontier == 2)
        // Nothing open stands ahead of the second wave any more: it says
        // what in it can start, and what the board still holds back.
        #expect(finishedPlan.waves[1].waitsOnWave == nil)
        #expect(finishedPlan.waves[1].cadence == "1 ready now · 2 blocked")
    }

    @Test func trackScopeAndSearchChooseRowsWithoutChangingDepth() throws {
        let rows: [[String: Any]] = [
            WarPlanFixtures.row("mn-aaaaa1", track: "mn-track1"),
            WarPlanFixtures.row("mn-aaaaa2", track: "mn-track1", blockers: [("mn-aaaaa1", "open")]),
            // In another track, two rows behind the first.
            WarPlanFixtures.row("mn-bbbbb1", title: "Portable widget", track: "mn-track2",
                                   blockers: [("mn-aaaaa2", "blocked")]),
            WarPlanFixtures.row("mn-bbbbb2", title: "Second widget", track: "mn-track2"),
            WarPlanFixtures.row("mn-ccccc1"),
            WarPlanFixtures.row("mn-track1", kind: "track"),
            WarPlanFixtures.row("mn-track2", kind: "track"),
        ]
        let state = try WarPlanFixtures.synthetic(rows, sections: [
            (1, ["launchable_builders": ["mn-aaaaa1", "mn-bbbbb2", "mn-ccccc1"]]),
            (2, ["waiting": ["mn-aaaaa2"]]), (3, ["waiting": ["mn-bbbbb1"]]),
        ])

        let whole = HolyWarPlan.build(state: state, track: nil, grep: "")
        #expect(whole.total == 5)
        #expect(whole.row(id: "mn-bbbbb1")?.wave == 3)

        // Scoped to the second track, the row that waits on the first track
        // is still three waves out: the wave is a distance, not a rank
        // among the rows on screen.
        let scoped = HolyWarPlan.build(state: state, track: "mn-track2", grep: "")
        #expect(scoped.total == 2)
        #expect(scoped.waves.compactMap(\.number) == [1, 3])
        #expect(scoped.waves[1].rows.map(\.id) == ["mn-bbbbb1"])
        #expect(scoped.row(id: "mn-bbbbb1")?.peerIDs == [])
        // The scope names its own parent and no other.
        #expect(scoped.tracks.map(\.id) == ["mn-track2"])
        #expect(whole.tracks.map(\.id) == ["mn-track1", "mn-track2"])
        #expect(whole.tracks.map(\.open) == [2, 2])
        #expect(whole.tracks.map(\.title) == ["Row mn-track1", "Row mn-track2"])

        let untracked = HolyWarPlan.build(
            state: state, track: HolyMannaBoardPresentation.untrackedFilter, grep: ""
        )
        #expect(untracked.waves.flatMap(\.rows).map(\.id) == ["mn-ccccc1"])

        // A search hides rows and leaves every count as it was.
        let searched = HolyWarPlan.build(state: state, track: nil, grep: "portable")
        #expect(searched.total == 5)
        #expect(searched.waves.map(\.total) == [3, 1, 1])
        #expect(searched.waves.map { $0.rows.map(\.id) } == [[], [], ["mn-bbbbb1"]])

        // The search also reads what the plan's author wrote.
        let campaign = try WarPlanFixtures.state(.firstBuilderClaimed)
        let byRationale = HolyWarPlan.build(state: campaign, track: nil, grep: "tools/coord")
        #expect(byRationale.waves.flatMap(\.rows).map(\.id) == [IDs.followUp])
        let byActor = HolyWarPlan.build(state: campaign, track: nil, grep: "reviewer")
        #expect(byActor.waves.flatMap(\.rows).map(\.id) == [IDs.review])
    }

    // MARK: Staffing

    @Test func staffingBecomesTheWorkerProfileThatWillRun() throws {
        let state = try WarPlanFixtures.state(.firstBuilderClaimed)
        let plan = HolyWarPlan.build(state: state, track: nil, grep: "")

        let interface = try #require(plan.row(id: IDs.interface)?.staffing)
        #expect(interface.profile == .init(runtime: .claude, model: "fixture-claude-flagship", level: .high))
        #expect(interface.label == "claude · flagship · high")
        #expect(interface.isolation == "checkout")

        // The ticket asks Antigravity for max; Antigravity clamps max to xhigh.
        let followUp = try #require(plan.row(id: IDs.followUp)?.staffing)
        #expect(followUp.plannedLevel == .max)
        #expect(followUp.level == .xhigh)
        #expect(followUp.profile == .init(runtime: .antigravity, model: "fixture-agy-flagship", level: .xhigh))
        #expect(followUp.label == "antigravity · flagship · xhigh")

        // An explicit model is the middle word, in place of a tier.
        let explicit = try #require(plan.row(id: IDs.explicit)?.staffing)
        #expect(explicit.label == "codex · fixture-explicit-model · xhigh")
        #expect(explicit.profile.resolvedModel == "fixture-explicit-model")

        // Actors: an unset actor is a builder; the others launch nothing.
        #expect(plan.row(id: IDs.systems)?.actor == .builder)
        #expect(plan.row(id: IDs.unstaffed)?.actor == .builder)
        #expect(plan.row(id: IDs.review)?.actor == .reviewer)
        #expect(plan.row(id: IDs.fieldCheck)?.actor == .owner)
        #expect(plan.row(id: IDs.fieldCheck)?.staffing == nil)
        #expect(plan.row(id: IDs.unstaffed)?.staffing == nil)
        #expect(HolyWarPlanActor(dispatch: "Reviewer") == .reviewer)
        #expect(HolyWarPlanActor(dispatch: "auditor") == .unrecognized("auditor"))
        #expect(!HolyWarPlanActor.unrecognized("auditor").launchesWorker)
        #expect(HolyWarPlanActor.unrecognized("auditor").gateLabel == "auditor")

        // A lab Holy cannot launch, and a level it does not know.
        let unknownLab = try WarPlanFixtures.dispatch(["runtime": "opencode", "level": "max"])
        #expect(HolyWarPlanStaffing(dispatch: unknownLab) == nil)
        let unknownLevel = try WarPlanFixtures.dispatch(["runtime": "codex", "level": "ludicrous"])
        #expect(HolyWarPlanStaffing(dispatch: unknownLevel)?.level == .max)
        // No model in staffing.yaml: the launch uses the runtime's default.
        let unconfigured = try WarPlanFixtures.dispatch(
            ["runtime": "claude", "tier": "flagship", "model_source": "unconfigured", "level": "high"]
        )
        let staffing = try #require(HolyWarPlanStaffing(dispatch: unconfigured))
        #expect(staffing.model.isEmpty)
        #expect(staffing.profile.resolvedModel == HolyMannaWorkerProfile(runtime: .claude).resolvedModel)
        #expect(staffing.label == "claude · flagship · high")
    }

    // MARK: Launch Wave

    @Test func launchWaveTakesUnlockedBuildersAndNamesWhatItLeavesAlone() throws {
        let context = WarPlanFixtures.context
        let state = try WarPlanFixtures.state(.firstBuilderClaimed)
        let plan = HolyWarPlan.build(state: state, track: nil, grep: "")

        // Wave 1: the claimed row is not launchable; both ready builders are.
        #expect(HolyWarPlan.launchableRows(in: plan.waves[0], context: context).map(\.id)
            == [IDs.interface, IDs.unstaffed])
        #expect(HolyWarPlan.skippedRows(in: plan.waves[0], context: context).isEmpty)

        // Wave 2: one ready builder; the review is claimable and left
        // alone; the two blocked rows are neither launched nor "skipped".
        #expect(HolyWarPlan.launchableRows(in: plan.waves[1], context: context).map(\.id) == [IDs.followUp])
        #expect(HolyWarPlan.skippedRows(in: plan.waves[1], context: context) == ["1 lead review"])

        // Wave 3: only the owner's check.
        #expect(HolyWarPlan.launchableRows(in: plan.waves[2], context: context).isEmpty)
        #expect(HolyWarPlan.skippedRows(in: plan.waves[2], context: context) == ["1 your check"])

        // A row with no sealed handoff is not unlocked, whatever its state.
        let unsealed = try WarPlanFixtures.state(.firstBuilderClaimed, editRow: { row in
            guard row["id"] as? String == IDs.interface else { return }
            row["handoff_digest"] = nil
        })
        let unsealedPlan = HolyWarPlan.build(state: unsealed, track: nil, grep: "")
        #expect(HolyWarPlan.launchableRows(in: unsealedPlan.waves[0], context: context).map(\.id)
            == [IDs.unstaffed])

        // A board with no absolute root cannot place a worker anywhere.
        let rootless = HolyMannaBoardContext(boardRoot: nil, remoteHost: nil)
        #expect(HolyWarPlan.launchableRows(in: plan.waves[0], context: rootless).isEmpty)

        // An actor this build does not know is never launched by elimination.
        let unknownActor = try WarPlanFixtures.state(.firstBuilderClaimed, editRow: { row in
            guard row["id"] as? String == IDs.unstaffed else { return }
            row["dispatch"] = ["actor": "auditor"]
            row["dispatch_resolved"] = ["actor": "auditor"]
        })
        let unknownPlan = HolyWarPlan.build(state: unknownActor, track: nil, grep: "")
        #expect(HolyWarPlan.launchableRows(in: unknownPlan.waves[0], context: context).map(\.id)
            == [IDs.interface])
        #expect(HolyWarPlan.skippedRows(in: unknownPlan.waves[0], context: context) == ["1 auditor"])
    }

    @Test func preflightRowsStartFromThePlanAndFollowTheLabTheyAreMovedTo() throws {
        let state = try WarPlanFixtures.state(.firstBuilderClaimed)
        let policy = try #require(state.staffing)
        let plan = HolyWarPlan.build(state: state, track: nil, grep: "")
        let saved = HolyMannaWorkerProfile(runtime: .codex, model: "saved-codex", level: .low)
        let savedClaude = HolyMannaWorkerProfile(runtime: .claude, model: "saved-claude", level: .med)

        // A staffed ticket: the plan's lab, model and level.
        let interfaceRow = try #require(plan.row(id: IDs.interface))
        let followUpRow = try #require(plan.row(id: IDs.followUp))
        let unstaffedRow = try #require(plan.row(id: IDs.unstaffed))
        var staffed = HolyWarPlanPreflightRow(row: interfaceRow, saved: saved)
        #expect(staffed.source == .ticket && staffed.included && staffed.readiness == .unchecked)
        #expect(staffed.profile == .init(runtime: .claude, model: "fixture-claude-flagship", level: .high))
        #expect(staffed.isolation == "checkout" && !staffed.isOverridden)
        // Moved to Codex: the policy's model for the same tier, the same level.
        staffed.setRuntime(.codex, policy: policy, saved: saved)
        #expect(staffed.profile == .init(runtime: .codex, model: "fixture-codex-flagship", level: .high))
        #expect(staffed.isOverridden)
        // Moved back: the plan's own model again.
        staffed.setRuntime(.claude, policy: policy, saved: savedClaude)
        #expect(staffed.profile == staffed.planned && !staffed.isOverridden)
        // No policy to ask: the field is empty and the runtime's default runs.
        staffed.setRuntime(.codex, policy: nil, saved: saved)
        #expect(staffed.model.isEmpty)

        // Antigravity held the planned max to xhigh; Codex gets max back.
        var followUp = HolyWarPlanPreflightRow(row: followUpRow, saved: saved)
        #expect(followUp.level == .xhigh && followUp.plannedLevel == .max)
        followUp.setRuntime(.codex, policy: policy, saved: saved)
        #expect(followUp.level == .max)
        // A level chosen on the sheet is kept across labs, under each ceiling.
        followUp.level = .xhigh
        followUp.levelEdited = true
        followUp.setRuntime(.antigravity, policy: policy, saved: saved)
        #expect(followUp.level == .xhigh)

        // An unstaffed ticket: the pickers' saved choice, lab by lab.
        var unstaffed = HolyWarPlanPreflightRow(row: unstaffedRow, saved: saved)
        #expect(unstaffed.source == .pickers && unstaffed.tier == nil && unstaffed.isolation == nil)
        #expect(unstaffed.profile == saved)
        unstaffed.setRuntime(.claude, policy: policy, saved: savedClaude)
        #expect(unstaffed.profile == savedClaude)
        unstaffed.setRuntime(.codex, policy: policy, saved: savedClaude)
        #expect(unstaffed.profile == saved)

        // The sheet's own words.
        var sheet = HolyWarPlanPreflight(
            scope: .wave(2), context: WarPlanFixtures.context, rows: [staffed, unstaffed],
            skipped: ["1 lead review"], openBefore: 3
        )
        #expect(sheet.title == "Launch Wave 2" && sheet.wave == 2)
        #expect(sheet.subtitle == "2 unlocked builder rows · left alone: 1 lead review")
        #expect(sheet.earlierWavesCaution == "3 rows are still open in earlier waves.")
        #expect(sheet.confirmTitle == "Check & launch 2 workers" && sheet.canConfirm)
        sheet.rows[0].included = false
        #expect(sheet.confirmTitle == "Check & launch 1 worker")
        sheet.rows[1].readiness = .launched
        #expect(sheet.pendingCount == 0 && !sheet.canConfirm)
        sheet.rows[1].readiness = .unchecked
        sheet.phase = .checking
        #expect(sheet.confirmTitle == "Checking…" && !sheet.canConfirm)
        let alone = HolyWarPlanPreflight(scope: .wave(1), context: WarPlanFixtures.context, rows: [unstaffed])
        #expect(alone.subtitle == "1 unlocked builder row" && alone.earlierWavesCaution == nil)
        #expect(alone.launchedToast(count: 1) == "Wave 1: 1 worker opened · waiting for claims.")
        #expect(sheet.launchedToast(count: 2) == "Wave 2: 2 workers opened · waiting for claims.")

        // A row's own Claim & build is the same sheet, one row long.
        let single = HolyWarPlanPreflight(scope: .item(IDs.unstaffed), context: WarPlanFixtures.context, rows: [unstaffed])
        #expect(single.title == "Claim & build \(IDs.unstaffed)" && single.wave == nil)
        #expect(single.subtitle == "Unstaffed row")
        #expect(single.confirmTitle == "Check & launch 1 worker")
        #expect(single.launchedToast(count: 1) == "Worker opened for \(IDs.unstaffed) · waiting for claim.")
    }

    // MARK: Presentation

    @Test func sevenColumnsFillThePopupAtEverySizeItIsReadIn() {
        typealias Plan = HolyWarPlanPresentation
        typealias Measure = HolyWarPlanMetrics
        #expect(HolyWarPlanColumn.allCases.map(\.title) == [
            "Item", "Summary", "Agent", "Waits On", "Action",
        ])
        #expect(HolyWarPlanColumn.allCases.allSatisfy { !$0.help.isEmpty })
        #expect(Plan.headerTokens(.item) == [.init("Item", .bright, bold: true)])
        #expect(Plan.headerTokens(.blocked) == [.init("Waits On", .bright, bold: true)])

        for window: CGFloat in [1_600, 1_440, 1_180] {
            let table = window - 2 * Measure.sideMargin - 2 * Measure.cardPadding - Measure.scrollerGutter
            let widths = Plan.columnWidths(tableWidth: table)
            #expect(widths.widths.count == HolyWarPlanColumn.allCases.count)
            #expect(widths.total == table, "four columns are \(widths.total) pt wide in a \(table) pt table")
            for fixed in Measure.fixedColumns {
                #expect(widths.width(fixed.column) >= fixed.floor)
            }
            #expect(widths.width(.item) >= Measure.itemFloor)
            #expect(widths.width(.item) == widths.widths.max())
            #expect(widths.dividers.count == HolyWarPlanColumn.allCases.count - 1)
            #expect(widths.dividers == widths.dividers.sorted())
            #expect((widths.dividers.last ?? 0) < widths.total)
            #expect(widths.dividers.allSatisfy { $0 == $0.rounded() })
        }
        #expect(Measure.scrollerGutter > 0 && Measure.scrollerGutter < Measure.cardPadding * 2)
        let narrow = Plan.columnWidths(tableWidth: 700)
        #expect(narrow.total >= Measure.minimumTableWidth)
        #expect(narrow.width(.item) >= Measure.itemFloor)

        let size = CGSize(width: 1_600, height: 960)
        let card = Measure.cardRect(in: size)
        #expect(card == CGRect(x: 28, y: 38, width: 1_544, height: 894))
        #expect(Measure.closesOnClick(at: CGPoint(x: 10, y: 400), in: size))
        #expect(Measure.closesOnClick(at: CGPoint(x: 800, y: 20), in: size))
        #expect(Measure.closesOnClick(at: CGPoint(x: 1_590, y: 950), in: size))
        #expect(!Measure.closesOnClick(at: CGPoint(x: 800, y: 480), in: size))
        #expect(!Measure.closesOnClick(at: CGPoint(x: 30, y: 40), in: size))
    }

    @Test func everyCellSaysItsRowInFullAndColorsWhatItNames() throws {
        typealias Plan = HolyWarPlanPresentation
        let state = try WarPlanFixtures.state(.firstBuilderClaimed)
        let plan = HolyWarPlan.build(state: state, track: nil, grep: "")
        func row(_ id: String) throws -> HolyWarPlanRow {
            let found = plan.row(id: id)
            return try #require(found)
        }
        try #require(plan.waves.count == 3)
        let facts = plan.waves.map(HolyWarPlanWaveFacts.init)
        let systems = try row(IDs.systems)
        let interface = try row(IDs.interface)
        let followUp = try row(IDs.followUp)
        let review = try row(IDs.review)
        let fieldCheck = try row(IDs.fieldCheck)
        let explicit = try row(IDs.explicit)
        let unstaffed = try row(IDs.unstaffed)

        // Wave: the title bold, the cadence an aside, never a shell prompt.
        #expect(Plan.waveTokens(facts[0]).plain == "Wave 1 (2 ready now · 1 in progress)")
        #expect(Plan.waveTokens(facts[1]).plain == "Wave 2 (1 ready now · 3 blocked)")
        #expect(Plan.waveTokens(facts[2]).plain == "Wave 3 (1 blocked)")
        #expect(Plan.waveTokens(facts[0])[0] == .init("Wave 1", .bright, bold: true))
        #expect(Plan.waveTokens(facts[0])[1].role == .note && Plan.waveTokens(facts[0])[1].italic)

        // Manna Item: the id in gold and bold, then the whole title.
        let item = Plan.itemTokens(interface)
        #expect(item.first == .init(IDs.interface, .id, bold: true))
        #expect(item.last == .init("Interface craft", .bright, bold: true))
        #expect(item.plain == "\(IDs.interface) Interface craft")

        // The badge: a claimable review or owner's check names whose it is.
        #expect(Plan.badge(for: systems) == .init(label: "IN PROGRESS", tone: .active))
        #expect(Plan.badge(for: interface) == .init(label: "READY", tone: .ready))
        #expect(Plan.badge(for: review) == .init(label: "LEAD REVIEW", tone: .review))
        #expect(Plan.badge(for: fieldCheck) == .init(label: "YOUR CHECK", tone: .check))
        // Blocker ids have a column of their own here.
        #expect(Plan.badge(for: explicit) == .init(label: "BLOCKED", tone: .blocked))
        #expect(Plan.stateCell(for: explicit) == .init(word: "blocked", keepCase: nil, cls: "waiting"))

        // Lab: who performs the row, and with what.
        let saved = HolyMannaWorkerProfile(runtime: .codex, model: "", level: .low)
        func lab(_ row: HolyWarPlanRow) -> [String] {
            let lab = Plan.lab(for: row, pickerDefault: saved)
            return [lab.name, lab.detail]
        }
        #expect(lab(systems) == ["Codex", "flagship · max"])
        #expect(lab(interface) == ["Claude", "flagship · high"])
        // The ticket asks Antigravity for max; Antigravity clamps max to xhigh.
        #expect(lab(followUp) == ["Antigravity", "flagship · xhigh"])
        #expect(lab(explicit) == ["Codex", "fixture-explicit-model · xhigh"])
        #expect(lab(review) == ["Lead", "review · antigravity · flagship · high"])
        #expect(lab(fieldCheck) == ["Human", "your check"])
        // Nobody staffed it: the worker pickers' saved choice, said as such.
        #expect(lab(unstaffed) == ["Codex", "default · low"])
        #expect(Plan.lab(for: systems, pickerDefault: saved).tone == .codex)
        #expect(Plan.lab(for: interface, pickerDefault: saved).tone == .claude)
        #expect(Plan.lab(for: followUp, pickerDefault: saved).tone == .antigravity)
        #expect(Plan.lab(for: fieldCheck, pickerDefault: saved).tone == .human)
        #expect(Plan.lab(for: review, pickerDefault: saved).tone == .human)
        #expect(Plan.lab(for: unstaffed, pickerDefault: saved).tone == .pickerDefault)
        let unknownLab = try #require(HolyWarPlan.build(
            state: try WarPlanFixtures.state(.firstBuilderClaimed, editRow: { row in
                guard row["id"] as? String == IDs.unstaffed else { return }
                row["dispatch"] = ["runtime": "opencode"]
                row["dispatch_resolved"] = ["actor": "builder", "runtime": "opencode"]
            }), track: nil, grep: ""
        ).row(id: IDs.unstaffed))
        #expect(Plan.lab(for: unknownLab, pickerDefault: saved).name == "opencode")
        #expect(Plan.lab(for: unknownLab, pickerDefault: saved).detail == "not launchable here")
        // A block that names no lab at all starts like an unstaffed ticket.
        let hintOnly = try #require(HolyWarPlan.build(
            state: try WarPlanFixtures.state(.firstBuilderClaimed, editRow: { row in
                guard row["id"] as? String == IDs.unstaffed else { return }
                row["dispatch"] = ["wave_hint": 1]
                row["dispatch_resolved"] = ["actor": "builder", "wave_hint": 1]
            }), track: nil, grep: ""
        ).row(id: IDs.unstaffed))
        #expect(lab(hintOnly) == ["Codex", "default · low"])

        // Parallelism & Isolation: the wave-mates by id, then the checkout.
        let parallel = Plan.parallelTokens(systems, wave: facts[0])
        #expect(parallel.plain == "Single lane (Worktree)")
        #expect(parallel.texts(.id).isEmpty)
        #expect(parallel.texts(.path) == ["(Worktree)"])
        #expect(Plan.parallelTokens(interface, wave: facts[0]).plain
            == "Parallel w/ \(IDs.unstaffed) (Checkout)")
        #expect(Plan.parallelTokens(unstaffed, wave: facts[0]).plain == "Parallel w/ \(IDs.interface)")
        #expect(Plan.parallelTokens(followUp, wave: facts[1]).plain
            == "Single lane (Worktree)")
        #expect(Plan.parallelTokens(fieldCheck, wave: facts[2]).plain == "Single lane")
        #expect(Plan.isolationNote("worktree") == "(Worktree)" && Plan.isolationNote("  ") == nil)

        // Blocked By and Unlocks: whole ids, or a plain word.
        #expect(Plan.blockedTokens(interface) == [.init("None", .bright, bold: true)])
        #expect(Plan.blockedTokens(explicit) == [.init(IDs.systems, .id)])
        #expect(Plan.unlocksTokens(systems, wave: facts[0]) == [.init(IDs.explicit, .id)])
        #expect(Plan.unlocksTokens(interface, wave: facts[0]) == [.init("None", .bright, bold: true)])
        #expect(Plan.unlocksTokens(fieldCheck, wave: facts[2]) == [.init("None", .bright, bold: true)])

        // Scope: the author's reason; a ticket nobody staffed still says
        // what it is, from its own description.
        #expect(Plan.scopeText(interface) == "SwiftUI layout fits Claude")
        #expect(Plan.scopeText(followUp) == "Waits for A: both write tools/coord")
        #expect(Plan.scopeText(unstaffed) == "no dispatch")
        #expect(Plan.scopeTokens(unstaffed) == [.init("no dispatch")])

        // A finished row is crossed off and gives up its colors.
        let donePlan = HolyWarPlan.build(state: try WarPlanFixtures.state(.firstBuilderDone), track: nil, grep: "")
        let finished = try #require(donePlan.row(id: IDs.systems))
        let doneFacts = HolyWarPlanWaveFacts(donePlan.waves[0])
        #expect(Plan.badge(for: finished) == .init(label: "DONE", tone: .done))
        #expect(Plan.itemTokens(finished).last == .init("Systems plumbing", .note, struck: true))
        #expect(Plan.itemTokens(finished).first == .init(IDs.systems, .id, bold: true))
        #expect(Plan.parallelTokens(finished, wave: doneFacts) == [.init("—", .faint)])
        #expect(Plan.blockedTokens(finished) == [.init("—", .faint)])
        #expect(Plan.unlocksTokens(finished, wave: doneFacts) == [.init("—", .faint)])
        #expect(Plan.scopeTokens(finished) == [.init("DDL and lock work fits Codex", .note)])
        #expect(lab(finished) == ["Codex", "flagship · max"])
        // Nothing on a finished ticket that named no lab says who did it.
        let unstaffedDone = try #require(HolyWarPlan.build(
            state: try WarPlanFixtures.state(.firstBuilderDone, editRow: { row in
                guard row["id"] as? String == IDs.unstaffed else { return }
                row["status"] = "done"
                row["effective"] = "done"
            }), track: nil, grep: ""
        ).row(id: IDs.unstaffed))
        #expect(lab(unstaffedDone) == ["—", ""])
        #expect(Plan.waveTokens(doneFacts, done: true)[0] == .init("Done earlier", .note, bold: true))

        // The Board's inspector still reads a dispatch block on one line.
        let interfaceDispatch = try #require(state.item(id: IDs.interface)?.staffedDispatch)
        let fieldCheckDispatch = try #require(state.item(id: IDs.fieldCheck)?.staffedDispatch)
        let explicitDispatch = try #require(state.item(id: IDs.explicit)?.staffedDispatch)
        #expect(Plan.dispatchSummary(interfaceDispatch)
            == "builder · claude · flagship · high · model fixture-claude-flagship · checkout · wave 1 or later")
        #expect(Plan.dispatchSummary(fieldCheckDispatch) == "your check · wave 3 or later")
        #expect(Plan.dispatchSummary(explicitDispatch)
            == "builder · codex · fixture-explicit-model · xhigh · worktree")
    }

    @Test func aLongWaveNamesItsNearestMatesAndCountsTheRest() throws {
        typealias Plan = HolyWarPlanPresentation
        let rows: [[String: Any]] = (1...5).map { WarPlanFixtures.row("mn-bbbbb\($0)") }
            + (1...3).map { WarPlanFixtures.row("mn-ccccc\($0)", track: "mn-track1") }
            + [
                WarPlanFixtures.row("mn-track1", kind: "track"),
                WarPlanFixtures.row("mn-ddddd1", blockers: [("mn-gone00", "missing"), ("mn-bbbbb1", "open")]),
            ]
        let state = try WarPlanFixtures.synthetic(rows, sections: [
            (1, ["launchable_builders": (1...5).map { "mn-bbbbb\($0)" } + (1...3).map { "mn-ccccc\($0)" }]),
            (2, ["waiting": ["mn-ddddd1"]]),
        ])
        let plan = HolyWarPlan.build(state: state, track: nil, grep: "")
        let facts = HolyWarPlanWaveFacts(plan.waves[0])
        #expect(plan.waves[0].total == 8 && plan.waves[0].cadence == "Launch all 8 now")

        // Seven wave-mates are more than a cell names whole: the row's own
        // track is named and the others are counted. Nothing is cut mid-id.
        let tracked = try #require(plan.row(id: "mn-ccccc1"))
        #expect(tracked.peerIDs.count == 7 && Plan.namedPeerLimit == 5)
        let tokens = Plan.parallelTokens(tracked, wave: facts) { state.item(id: $0)?.track }
        #expect(tokens.texts(.id) == ["mn-ccccc2", "mn-ccccc3"])
        #expect(tokens.plain == "Parallel w/ mn-ccccc2, mn-ccccc3 + 5 more in Wave 1")
        // A row with no track of its own says how many it runs beside.
        let untracked = try #require(plan.row(id: "mn-bbbbb5"))
        let alone = Plan.parallelTokens(untracked, wave: facts) { state.item(id: $0)?.track }
        #expect(alone.plain == "Parallel w/ 7 others in Wave 1" && alone.texts(.id).isEmpty)
        // A wave short enough to name whole names every mate, its own
        // track first.
        let short = try WarPlanFixtures.synthetic([
            WarPlanFixtures.row("mn-bbbbb1"), WarPlanFixtures.row("mn-bbbbb2"),
            WarPlanFixtures.row("mn-ccccc1", track: "mn-track1"), WarPlanFixtures.row("mn-ccccc2", track: "mn-track1"),
        ])
        let shortPlan = HolyWarPlan.build(state: short, track: nil, grep: "")
        let shortRow = try #require(shortPlan.row(id: "mn-ccccc1"))
        #expect(Plan.parallelTokens(shortRow, wave: .init(shortPlan.waves[0])) { short.item(id: $0)?.track }.plain
            == "Parallel w/ mn-ccccc2, mn-bbbbb1, mn-bbbbb2")
        // A track with more mates than a cell names says how many, and
        // names none: no list stops at an arbitrary mate.
        let crowded = try WarPlanFixtures.synthetic(
            (1...7).map { WarPlanFixtures.row("mn-ccccc\($0)", track: "mn-track1") }
                + [WarPlanFixtures.row("mn-bbbbb1"), WarPlanFixtures.row("mn-bbbbb2")]
        )
        let crowdedPlan = HolyWarPlan.build(state: crowded, track: nil, grep: "")
        let crowdedRow = try #require(crowdedPlan.row(id: "mn-ccccc4"))
        let crowdedTokens = Plan.parallelTokens(crowdedRow, wave: .init(crowdedPlan.waves[0])) {
            crowded.item(id: $0)?.track
        }
        #expect(crowdedTokens.plain == "Parallel w/ 8 others in Wave 1 (6 in its track)")
        #expect(crowdedTokens.texts(.id).isEmpty)

        // A blocker the board does not hold is named and said to be missing.
        let waiting = try #require(plan.row(id: "mn-ddddd1"))
        #expect(Plan.blockedTokens(waiting).plain == "mn-gone00 (missing), mn-bbbbb1")
        #expect(Plan.blockedTokens(waiting).texts(.id) == ["mn-gone00", "mn-bbbbb1"])
        #expect(Plan.blockedTokens(waiting).texts(.blocked) == [" (missing)"])
        // One row behind the first wave with nothing waiting on it: the
        // plan's final gate.
        #expect(plan.waves[1].cadence == "1 blocked")
        #expect(Plan.parallelTokens(waiting, wave: .init(plan.waves[1])).plain == "Single lane")
    }

    @Test func scopeFallsBackFromTheReasonToTheSummaryToTheDescriptionsLead() throws {
        typealias Plan = HolyWarPlanPresentation
        func scope(_ edit: (inout [String: Any]) -> Void) throws -> String {
            var row = WarPlanFixtures.row("mn-aaaaa1")
            edit(&row)
            let plan = HolyWarPlan.build(state: try WarPlanFixtures.synthetic([row]), track: nil, grep: "")
            return Plan.scopeText(try #require(plan.row(id: "mn-aaaaa1")))
        }
        let opener = "Revised per review."
        let body = "The roster keeps a session's row when its pane moves to another directory, and the board follows the pane it is read from, so the two never disagree about which repository a row belongs to."
        let description = "\(opener) \(body) A third sentence nobody needs in a table.\n\nA second paragraph."

        // The author's reason wins; then the ticket's summary; then the
        // lead of its description; then its digest; then nothing.
        #expect(try scope { row in
            row["description"] = description
            row["summary"] = "The summary."
            row["dispatch"] = ["rationale": "  Fits\n Codex. "]
            row["dispatch_resolved"] = ["actor": "builder", "rationale": "  Fits\n Codex. "]
        } == "Fits Codex.")
        #expect(try scope { row in
            row["description"] = description
            row["summary"] = "The summary.\n\nIts second paragraph."
        } == "The summary.")
        #expect(try scope { $0["description"] = description } == "\(opener) \(body)")
        #expect(try scope { $0["digest"] = "A digest" } == "A digest")
        #expect(try scope { _ in } == "")

        // A one-clause opener is never the whole lead, and a lead stops at
        // the end of the sentence that carries it past the floor.
        #expect(opener.count < Plan.scopeLeadFloor)
        #expect(Plan.lead(description) == "\(opener) \(body)")
        // A paragraph that never gets there is the lead, all of it.
        #expect(Plan.lead("Short. Still short.\n\nNext paragraph.") == "Short. Still short.")
        #expect(Plan.lead("  spaced\n   out  ") == "spaced out")
        // An abbreviation's stop is not a sentence's.
        #expect(Plan.lead("Use the fast read, e.g. for the popup alone.") == "Use the fast read, e.g. for the popup alone.")
        // One sentence that never ends is cut at a word, and says so.
        let endless = Array(repeating: "clause", count: 120).joined(separator: " ")
        let cut = Plan.lead(endless)
        #expect(cut.hasSuffix("clause…") && cut.count <= Plan.scopeLeadCeiling + 1)
        #expect(!cut.dropLast().hasSuffix(" "))
    }

    @Test func proseMarksIdsCodePathsAndFlagsAndLeavesWordsAlone() {
        typealias Plan = HolyWarPlanPresentation
        let text = "Current `HolyMannaWorkerDispatch.refusal` in macos/Sources/HolyGhostty/Board/HolyMannaBoardWorker.swift:222 "
            + "refuses a track (see mn-72a933, mn-9b4359); run with --json and set daemon_auto_start=false."
        let tokens = Plan.prose(text)
        // Every word is still there; only the backticks are spent.
        #expect(tokens.plain == text.replacingOccurrences(of: "`", with: ""))
        #expect(tokens.texts(.code) == ["HolyMannaWorkerDispatch.refusal", "daemon_auto_start=false"])
        #expect(tokens.texts(.path) == ["macos/Sources/HolyGhostty/Board/HolyMannaBoardWorker.swift:222"])
        #expect(tokens.texts(.id) == ["mn-72a933", "mn-9b4359"])
        #expect(tokens.texts(.flag) == ["--json"])

        // Words that only look technical stay words: one run, no marks.
        let words = "On the MacBook, GitHub and SwiftUI on iOS read/write at 12:41, e.g. 9-10 times and/or v2.11.0."
        #expect(Plan.prose(words) == [.init(words)])

        #expect(Plan.prose("sendText passes raw bytes via insertDraft() to HOLY_TEST_RUN_ID").texts(.code)
            == ["sendText", "insertDraft()", "HOLY_TEST_RUN_ID"])
        #expect(Plan.prose("see .dev/watch.png, packages/domain/, ~/Library/x and staffing.yaml").texts(.path)
            == [".dev/watch.png", "packages/domain/", "~/Library/x", "staffing.yaml"])
        #expect(Plan.prose("pass -only-testing or `--strict`, not - or -1").texts(.flag) == ["-only-testing", "--strict"])
        // Ids glued to punctuation or to each other are still ids.
        let glued = Plan.prose("(mn-f044d0/mn-ac0b36) and mn-26e29e's claim, not mn-zzzzzz or amn-123456")
        #expect(glued.texts(.id) == ["mn-f044d0", "mn-ac0b36", "mn-26e29e"])
        #expect(glued.plain == "(mn-f044d0/mn-ac0b36) and mn-26e29e's claim, not mn-zzzzzz or amn-123456")
        // A backticked span keeps its kind: an id is gold, a path is a path.
        #expect(Plan.prose("`mn-72a933` under `scripts/` with `EXPLAIN`").map(\.role)
            == [.id, .plain, .path, .plain, .code])
        // An unpaired backtick is punctuation.
        #expect(Plan.prose("a `b c") == [.init("a `b c")])
        #expect(Plan.prose("") == [])

        // A Manna id never breaks at its hyphen; other tokens are as written.
        #expect(HolyWarPlanToken("mn-72a933", .id).displayText == "mn-\u{2060}72a933")
        #expect(HolyWarPlanToken("a-b", .plain).displayText == "a-b")
        let styled = AttributedString(warPlan: [.init("mn-72a933", .id), .init(" done", .note, struck: true)])
        #expect(String(styled.characters) == "mn-\u{2060}72a933 done")
    }

    @Test func theHeaderBlockNamesTheParentTracksAndTalliesThePlan() throws {
        typealias Plan = HolyWarPlanPresentation
        let plan = HolyWarPlan.build(state: try WarPlanFixtures.state(.firstBuilderClaimed), track: nil, grep: "")
        #expect(Plan.title == "War Plan")
        let legend = Plan.legend(plan.tracks)
        #expect(legend.plain == "(Parent track: \(IDs.track) War Plan campaign — launch the items below, "
            + "not the parent track, when fanning out in parallel.)")
        #expect(legend.texts(.id) == [IDs.track])
        #expect(legend.texts(.bright) == ["items"])
        let pair: [HolyWarPlanTrack] = [
            .init(id: "mn-aaaaa1", title: "[TRACK] Phase 1", open: 3), .init(id: "mn-aaaaa2", title: "TRACK: Phase 2", open: 1),
        ]
        let two = Plan.legend(pair)
        #expect(two.plain == "(Parent tracks: mn-aaaaa1 Phase 1 · mn-aaaaa2 Phase 2 — launch the items below, "
            + "not the parent tracks, when fanning out in parallel.)")
        #expect(Plan.legend([]).plain == "(These rows belong to no parent track — each one is its own lane.)")
        // A track is named by its title, without the subtitle a colon or a
        // dash sets off; the tooltip keeps the whole title.
        #expect(Plan.trackName("[TRACK][SECONDCHAIR] The Second Chair: co-coder companion (pivoted 2026-07-16)")
            == "The Second Chair")
        #expect(Plan.trackName("TRACK: One Ledger, Two Faces — Holy as the AIO agentic surface") == "One Ledger, Two Faces")
        #expect(Plan.trackName("Holy 1.0 release gates") == "Holy 1.0 release gates")
        #expect(Plan.trackName(": odd") == ": odd")
        #expect(Plan.legendHelp(pair) == "mn-aaaaa1  Phase 1  ·  3 open\nmn-aaaaa2  Phase 2  ·  1 open")

        let tally = Plan.tally(plan)
        #expect(tally.plain == "8 items · 0 done · 1 in progress · 3 ready · 2 blocked · Wave 1 is current")
        #expect(tally.texts(.good) == ["0 done"] && tally.texts(.active) == ["1 in progress"])
        #expect(tally.texts(.ready) == ["3 ready"] && tally.texts(.blocked) == ["2 blocked"])
        #expect(Plan.tally(.empty).plain == "0 items · 0 done")

        // The staffing file's own refusal is printed; a usable file prints nothing.
        let broken = try WarPlanFixtures.state(.firstBuilderClaimed, edit: { payload in
            payload["staffing"] = ["present": true, "valid": false, "error": "invalid staffing.yaml: unknown field"]
        })
        #expect(Plan.staffingNotice(broken.staffing)
            == "staffing.yaml is not usable: invalid staffing.yaml: unknown field"
            + " · tickets resolve against built-in defaults until it is fixed")
        #expect(Plan.staffingNotice(nil) == nil)

        // The words people read.
        #expect(Plan.name == "War Plan")
        #expect(Plan.launchControlTitle == "[war plan · ⌘W]")
        #expect(Plan.closeControlTitle == "[× Esc / ⌘W]")
        #expect(Plan.chooseBoardPrompt == "Choose a board to open its War Plan.")
        #expect(Plan.footerHint(foldsFinished: false) == "⌘W war plan · c fold finished waves · Esc close")
        #expect(Plan.footerHint(foldsFinished: true) == "⌘W war plan · c show finished waves · Esc close")
        #expect(Plan.launchTitle(wave: 2) == "[Launch Wave 2]")
        #expect(Plan.launchHelp(wave: 2, count: 3)
            == "Review wave 2's 3 unlocked builder rows, then check and launch them")
        #expect(Plan.launchHelp(wave: 1, count: 1) == "Review wave 1's 1 unlocked builder row, then check and launch it")
    }

    @Test func theTableFoldsFinishedWavesAndASearchUnfoldsThem() throws {
        typealias Plan = HolyWarPlanPresentation
        let state = try WarPlanFixtures.state(.firstBuilderDone, editRow: { row in
            guard row["id"] as? String == IDs.systems else { return }
            row["dispatch"] = nil
            row["dispatch_resolved"] = nil
        })
        let plan = HolyWarPlan.build(state: state, track: nil, grep: "")
        let finished = plan.waves[0]
        let open = plan.waves[1]
        #expect(Plan.isCollapsed(finished, foldsFinished: true, searching: false))
        #expect(!Plan.isCollapsed(finished, foldsFinished: false, searching: false))
        #expect(!Plan.isCollapsed(finished, foldsFinished: true, searching: true))
        #expect(!Plan.isCollapsed(open, foldsFinished: true, searching: false))

        // Folded: the finished wave is one line, then wave headers + open rows.
        let folded = Plan.entries(for: plan, foldsFinished: true, search: "", scoped: false)
        #expect(folded.map(\.id) == [
            "folded-earlier",
            "header-wave-1", IDs.interface, IDs.unstaffed, IDs.explicit,
            "header-wave-2", IDs.followUp, IDs.blockedUnstaffed, "checks-wave-2",
            "header-wave-3", "checks-wave-3",
        ])
        #expect(folded[0].kind == .folded && folded[0].wave?.title == "Done earlier" && folded[0].progress == "1/1 done")
        let rowEntries = folded.filter { if case .row = $0.kind { return true }; return false }
        #expect(rowEntries.map(\.leadsWave) == [true, false, false, true, false])
        #expect(rowEntries.map(\.closesWave) == [false, false, true, false, false])
        #expect(rowEntries.map(\.stripe) == Array(0..<5))
        #expect(folded.compactMap(\.anchor) == ["war-plan-wave-1", "war-plan-wave-2", "war-plan-wave-3"])
        #expect(folded[1].progress == "0/3 done" && folded[1].wave?.cadence == "Launch all 3 now")

        // Unfolded: the finished wave header and row are back, crossed off.
        let unfolded = Plan.entries(for: plan, foldsFinished: false, search: "", scoped: false)
        #expect(unfolded[0].kind == .waveHeader)
        #expect(unfolded[1].kind == .row(try #require(plan.row(id: IDs.systems))))

        // A search unfolds everything and lists only matching wave headers + rows.
        let searched = HolyWarPlan.build(state: state, track: nil, grep: "plumbing")
        #expect(Plan.entries(for: searched, foldsFinished: true, search: "plumbing", scoped: false).map(\.id)
            == ["header-earlier", IDs.systems])
        let nothing = HolyWarPlan.build(state: state, track: nil, grep: "zzz")
        #expect(Plan.entries(for: nothing, foldsFinished: true, search: " zzz ", scoped: false)
            == [.init(id: "no-match", kind: .message("No row matches “zzz”."))])
        // A finished numbered wave folds to a line an arrival can land on.
        let wholeWave = try WarPlanFixtures.state(.firstBuilderDone, editRow: { row in
            let id = row["id"] as? String ?? ""
            if [IDs.interface, IDs.explicit, IDs.unstaffed].contains(id) {
                row["status"] = "done"
                row["effective"] = "done"
                row["dispatch"] = ["wave_hint": 1]
                row["dispatch_resolved"] = ["actor": "builder", "wave_hint": 1]
            } else if id == IDs.blockedUnstaffed {
                row["dispatch"] = ["wave_hint": 2]
                row["dispatch_resolved"] = ["actor": "builder", "wave_hint": 2]
            }
        })
        let wholePlan = HolyWarPlan.build(state: wholeWave, track: nil, grep: "")
        let wholeEntries = Plan.entries(for: wholePlan, foldsFinished: true, search: "", scoped: false)
        #expect(wholeEntries.first == .init(
            id: "folded-earlier", kind: .folded, wave: .init(wholePlan.waves[0]), progress: "4/4 done",
            doneCount: 4, totalCount: 4
        ))
        #expect(wholeEntries.first?.anchor == nil)

        // A table with nothing in it says why.
        let empty = HolyWarPlan.build(state: try WarPlanFixtures.synthetic([]), track: nil, grep: "")
        #expect(Plan.entries(for: empty, foldsFinished: true, search: "", scoped: false)
            == [.init(id: "empty", kind: .message("No items on this board."))])
        #expect(Plan.entries(for: empty, foldsFinished: true, search: "", scoped: true)
            == [.init(id: "empty", kind: .message("No items in this filter."))])
    }

    @Test func styledCellsAreBuiltOncePerRowAndAgainOnlyWhenTheRowChanges() async throws {
        try await MainActor.run {
            let state = try WarPlanFixtures.state(.firstBuilderClaimed)
            let plan = HolyWarPlan.build(state: state, track: nil, grep: "")
            let wave = HolyWarPlanWaveFacts(plan.waves[0])
            let saved = HolyMannaWorkerProfile(runtime: .codex, model: "", level: .low)
            let cache = HolyWarPlanCellCache()
            let row = try #require(plan.row(id: IDs.interface))

            let first = cache.cells(for: row, wave: wave, pickerDefault: saved) { _ in nil }
            #expect(cache.builds == 1)
            #expect(String(first.item.characters) == "mn-\u{2060}59c73b Interface craft")
            #expect(String(first.scope.characters) == "SwiftUI layout fits Claude")
            #expect(first.badge.label == "READY" && first.lab.name == "Claude")
            // A refresh that changed nothing about the row costs nothing.
            let again = HolyWarPlan.build(state: state, track: nil, grep: "")
            _ = cache.cells(for: try #require(again.row(id: IDs.interface)), wave: wave, pickerDefault: saved) { _ in nil }
            #expect(cache.builds == 1)
            // The row moved on: its cells are styled again.
            let claimed = try WarPlanFixtures.state(.firstBuilderClaimed, editRow: { row in
                guard row["id"] as? String == IDs.interface else { return }
                row["status"] = "in_progress"
                row["effective"] = "active"
                row["claimed_by"] = "codex-other-worker"
            })
            let moved = HolyWarPlan.build(state: claimed, track: nil, grep: "")
            let next = cache.cells(for: try #require(moved.row(id: IDs.interface)), wave: .init(moved.waves[0]),
                                   pickerDefault: saved) { _ in nil }
            #expect(cache.builds == 2 && next.badge.label == "IN PROGRESS")
            cache.reset()
            _ = cache.cells(for: row, wave: wave, pickerDefault: saved) { _ in nil }
            #expect(cache.builds == 3)
        }
    }

    @Test func foldKeyIsBareCOnThePopupAndNowhereElse() {
        typealias Plan = HolyWarPlanPresentation
        #expect(Plan.togglesFold(key: "c", flags: [], editing: false, warPlanPresented: true, sheetAttached: false))
        #expect(Plan.togglesFold(key: "C", flags: [], editing: false, warPlanPresented: true, sheetAttached: false))
        // ⌘C copies; a search field types; a closed popup ignores the key;
        // the pre-flight sheet owns the keyboard while it is up.
        #expect(!Plan.togglesFold(key: "c", flags: .command, editing: false, warPlanPresented: true, sheetAttached: false))
        #expect(!Plan.togglesFold(key: "c", flags: [], editing: true, warPlanPresented: true, sheetAttached: false))
        #expect(!Plan.togglesFold(key: "c", flags: [], editing: false, warPlanPresented: false, sheetAttached: false))
        #expect(!Plan.togglesFold(key: "c", flags: [], editing: false, warPlanPresented: true, sheetAttached: true))
        #expect(!Plan.togglesFold(key: "x", flags: [], editing: false, warPlanPresented: true, sheetAttached: false))
    }

    @Test func warPlanIsNotOneOfTheBoardsTabs() {
        // The popup has its own door. The Board is back to the web's three
        // tabs, and no sheet of the Board's is the plan.
        #expect(HolyMannaBoardSheet.tabs == [.asks, .board, .coordination])
        #expect(HolyMannaBoardSheet.allCases.map(\.title) == ["inbox", "board", "coordination", "debug"])
        #expect(HolyMannaBoardSheet.tabs.map { $0.tabTitle(compact: false) } == ["inbox", "board", "coordination"])
        // A narrow pane still shortens the longest title, which leaves the
        // War Plan control beside the tabs its room.
        #expect(HolyMannaBoardSheet.tabs.map { $0.tabTitle(compact: true) } == ["inbox", "board", "coord"])
    }

    // MARK: Federation & Multi-Track (mn-9bc232)

    @Test func federationManifestAndItemRelationsDecodeResiliently() throws {
        let relationJSON: [String: Any] = [
            "from": "mn-08c810",
            "kind": "depends_on",
            "to": "manna://\(WarPlanFixtures.agentDoBoardID)/mn-5e2dcf",
            "hint": "Accepted review-before-landing gate",
            "resolution": [
                "state": "resolved",
                "replicas": 1,
                "board_root": WarPlanFixtures.agentDoRoot,
                "board_name": "agent-do",
                "issue": [
                    "id": "mn-5e2dcf",
                    "title": "MI: enforce exact-submission lead approval",
                    "status": "open",
                    "row_sha256": "sha256:abc",
                ],
            ],
        ]
        var item = WarPlanFixtures.row("mn-08c810", track: "mn-dff267")
        item["relations"] = [relationJSON, ["malformed": true]]
        let state = try WarPlanFixtures.syntheticBoard(
            name: "holy-ghostty",
            root: WarPlanFixtures.holyRoot,
            boardID: WarPlanFixtures.holyBoardID,
            rows: [item],
            federationRelations: [relationJSON]
        )
        #expect(state.boardID == WarPlanFixtures.holyBoardID)
        #expect(state.federation?.enabled == true)
        #expect(state.federationRelations.count == 1)
        let decodedRel = try #require(state.federationRelations.first)
        #expect(decodedRel.from == "mn-08c810" && decodedRel.kind == "depends_on")
        #expect(decodedRel.target?.boardID == WarPlanFixtures.agentDoBoardID)
        #expect(decodedRel.target?.issueID == "mn-5e2dcf")
        #expect(decodedRel.resolution?.boardRoot == WarPlanFixtures.agentDoRoot)
        #expect(decodedRel.resolution?.boardName == "agent-do")
        #expect(decodedRel.resolution?.issue?.status == "open")
        let rowRel = try #require(state.item(id: "mn-08c810")?.relations)
        #expect(rowRel.count == 1 && rowRel[0] == decodedRel)

        #expect(HolyMannaFederationURI("manna://\(WarPlanFixtures.agentDoBoardID)/mn-5e2dcf") != nil)
        #expect(HolyMannaFederationURI("https://example.com/mn-5e2dcf") == nil)
        #expect(HolyMannaFederationURI("manna://bad/mn-5e2dcf") == nil)
        #expect(HolyMannaFederationURI("manna://\(WarPlanFixtures.agentDoBoardID)/bad") == nil)
    }

    @Test func crossBoardDependsOnOrdersWavesBlocksPrematureLaunchAndUnlocksWhenDone() throws {
        typealias Plan = HolyWarPlanPresentation
        let holyContext = HolyMannaBoardContext(boardRoot: WarPlanFixtures.holyRoot, remoteHost: nil)
        let agentDoContext = HolyMannaBoardContext(boardRoot: WarPlanFixtures.agentDoRoot, remoteHost: nil)

        // While agent-do/mn-5e2dcf is open (and mn-2a1305 is already done),
        // holy-ghostty/mn-08c810 has NO remaining intra-board blockers, so its
        // single-board status is open/ready — yet federation depends_on holds it
        // in Wave 2 as BLOCKED and refuses premature launch.
        let openCampaign = try WarPlanFixtures.federatedCampaign(miGateStatus: "in_progress")
        let plan = HolyWarPlan.build(
            primary: .init(context: holyContext, state: openCampaign.holy),
            linked: [.init(context: agentDoContext, state: openCampaign.agentDo)],
            selectedTracks: ["mn-dff267"]
        )

        #expect(plan.isMultiBoard)
        let miGate = try #require(plan.row(id: "mn-5e2dcf"))
        let teamDone = try #require(plan.row(id: "mn-2a1305"))
        let holyConsumer = try #require(plan.row(id: "mn-08c810"))

        #expect(teamDone.isDone && teamDone.wave == nil)
        #expect(miGate.wave == 1 && miGate.boardName == "agent-do" && miGate.context == agentDoContext)
        #expect(holyConsumer.wave == 2 && holyConsumer.boardName == "holy-ghostty" && holyConsumer.context == holyContext)
        #expect(holyConsumer.isBlockedByCrossBoard)
        #expect(holyConsumer.effectiveWorkflowState == "waiting")
        #expect(Plan.badge(for: holyConsumer) == .init(label: "BLOCKED", tone: .blocked))
        #expect(Plan.blockedTokens(holyConsumer).plain == "agent-do:mn-5e2dcf")
        let miWaveFacts = HolyWarPlanWaveFacts(try #require(plan.waves.first { $0.number == 1 }))
        #expect(Plan.unlocksTokens(miGate, wave: miWaveFacts).plain == "holy-ghostty:mn-08c810")

        // Wave 2 cannot launch mn-08c810 prematurely while mn-5e2dcf is unfinished.
        let wave2 = try #require(plan.waves.first { $0.number == 2 })
        #expect(HolyWarPlan.launchableRows(in: wave2, context: holyContext).map(\.id).contains("mn-08c810") == false)
        #expect(HolyWarPlan.waveLaunchRefusal(for: holyConsumer, context: holyContext)
            == "This item is waiting on agent-do:mn-5e2dcf.")

        // Even with linked boards toggled OFF, canonical resolution on
        // holy-ghostty's own state keeps mn-08c810 BLOCKED in Wave 2.
        let unlinkedPlan = HolyWarPlan.build(
            primary: .init(context: holyContext, state: openCampaign.holy),
            linked: [],
            selectedTracks: ["mn-dff267"]
        )
        let unlinkedConsumer = try #require(unlinkedPlan.row(id: "mn-08c810"))
        #expect(!unlinkedPlan.isMultiBoard)
        #expect(unlinkedConsumer.wave == nil && unlinkedConsumer.isBlockedByCrossBoard)
        #expect(Plan.blockedTokens(unlinkedConsumer).plain == "agent-do:mn-5e2dcf")
        #expect(HolyWarPlan.waveLaunchRefusal(for: unlinkedConsumer, context: holyContext) != nil)

        // Once agent-do/mn-5e2dcf finishes, holy-ghostty/mn-08c810 unlocks to READY.
        let unlockedCampaign = try WarPlanFixtures.federatedCampaign(miGateStatus: "done")
        let unlockedPlan = HolyWarPlan.build(
            primary: .init(context: holyContext, state: unlockedCampaign.holy),
            linked: [.init(context: agentDoContext, state: unlockedCampaign.agentDo)],
            selectedTracks: ["mn-dff267"]
        )
        let unlockedConsumer = try #require(unlockedPlan.row(id: "mn-08c810"))
        #expect(!unlockedConsumer.isBlockedByCrossBoard)
        #expect(unlockedConsumer.effectiveWorkflowState == "ready")
        #expect(Plan.badge(for: unlockedConsumer) == .init(label: "READY", tone: .ready))
        #expect(Plan.blockedTokens(unlockedConsumer).plain == "None")
        #expect(HolyWarPlan.waveLaunchRefusal(for: unlockedConsumer, context: holyContext) == nil)
    }

    @Test func canonicalCombinedObservationOutranksAnOlderLinkedRead() throws {
        let fresh = try WarPlanFixtures.federatedCampaign(miGateStatus: "done")
        let older = try WarPlanFixtures.federatedCampaign(miGateStatus: "open")
        let context = HolyMannaBoardContext(boardRoot: WarPlanFixtures.holyRoot, remoteHost: nil)
        let plan = HolyWarPlan.build(primary: .init(context: context, state: fresh.holy), linked: [
            .init(context: .init(boardRoot: WarPlanFixtures.agentDoRoot, remoteHost: nil), state: older.agentDo),
        ])
        let row = try #require(plan.row(id: "mn-08c810"))
        #expect(row.section == .builders && row.effectiveWorkflowState == "ready")
        #expect(row.blockerRefs.isEmpty && row.crossBoardBlockers.isEmpty)
        #expect(HolyWarPlan.waveLaunchRefusal(for: row, context: context) == nil)
    }

    @Test func counterpartTracksCrossBoardPrerequisitesRepoBadgesAndLegendWorkTogether() throws {
        typealias Plan = HolyWarPlanPresentation
        let holyContext = HolyMannaBoardContext(boardRoot: WarPlanFixtures.holyRoot, remoteHost: nil)
        let agentDoContext = HolyMannaBoardContext(boardRoot: WarPlanFixtures.agentDoRoot, remoteHost: nil)
        let campaign = try WarPlanFixtures.federatedCampaign(miGateStatus: "open")

        let plan = HolyWarPlan.build(
            primary: .init(context: holyContext, state: campaign.holy),
            linked: [.init(context: agentDoContext, state: campaign.agentDo)],
            selectedTracks: ["mn-dff267"]
        )

        // Selecting Holy Ghost (mn-dff267) includes:
        // 1. holy-ghostty/mn-dff267 items (mn-9bc232, mn-08c810, mn-702ea1)
        // 2. counterpart track agent-do/mn-a2b986 items (mn-2a1305, mn-5e2dcf)
        // 3. untracked cross-board depends_on prerequisite agent-do/mn-88d1ac (referenced by mn-702ea1)
        // While excluding unrelated backlog items on both boards (mn-bac001, mn-bac002).
        let rowIDs = Set(plan.waves.flatMap(\.rows).map(\.id))
        #expect(rowIDs == ["mn-9bc232", "mn-08c810", "mn-702ea1", "mn-2a1305", "mn-5e2dcf", "mn-88d1ac"])
        #expect(!rowIDs.contains("mn-bac001") && !rowIDs.contains("mn-bac002"))

        // Compact repo badges appear beside mn-xxxxxx whenever >1 board is present.
        let holyRow = try #require(plan.row(id: "mn-9bc232"))
        let agentDoRow = try #require(plan.row(id: "mn-5e2dcf"))
        let holyTokens = Plan.itemTokens(holyRow)
        let agentDoTokens = Plan.itemTokens(agentDoRow)
        #expect(holyTokens.texts(.repoIndigo) == ["[holy-ghostty]"])
        #expect(agentDoTokens.texts(.repoEmerald) == ["[agent-do]"])
        #expect(holyTokens.plain.hasPrefix("mn-9bc232 [holy-ghostty] "))
        #expect(agentDoTokens.plain.hasPrefix("mn-5e2dcf [agent-do] "))

        // Single-board plans omit repo badges and board prefixes in the legend.
        let singleBoardPlan = HolyWarPlan.build(state: campaign.holy, selectedTracks: ["mn-dff267"], grep: "")
        let singleRow = try #require(singleBoardPlan.row(id: "mn-9bc232"))
        #expect(Plan.itemTokens(singleRow).texts(.repoIndigo).isEmpty)
        #expect(!Plan.legend(singleBoardPlan.tracks).plain.contains("holy-ghostty:"))

        // Multi-board legend prefixes parent tracks with their board names.
        let legendText = Plan.legend(plan.tracks).plain
        #expect(legendText.contains("holy-ghostty:mn-dff267 Holy Ghost"))
        #expect(legendText.contains("agent-do:mn-a2b986 Holy Ghost core"))
    }

    @Test func multiTrackFilterAndActiveCampaignPresetSelectCampaignTracksAndHideBacklog() throws {
        let campaign = try WarPlanFixtures.federatedCampaign(miGateStatus: "open")
        let activeTracks = HolyWarPlan.activeCampaignTrackIDs(in: campaign.holy)
        // Selects Holy Ghost (federated + staffed), First-class CLI sessions (staffed),
        // and Attach/Restore (staffed), while excluding the old backlog track (mn-eb7a80).
        #expect(activeTracks == ["mn-dff267", "mn-d27add", "mn-388dbd"])

        let filtered = HolyWarPlan.build(state: campaign.holy, selectedTracks: activeTracks, grep: "")
        let visibleIDs = Set(filtered.waves.flatMap(\.rows).map(\.id))
        #expect(visibleIDs == ["mn-9bc232", "mn-08c810", "mn-702ea1", "mn-630798", "mn-96dfbf"])
        #expect(!visibleIDs.contains("mn-bac001"))
    }

    // MARK: Board Steward Circuits, Touch-Path Wave Packing & Blocker Actions

}

// MARK: - Fixtures

enum WarPlanFixtures {
    /// The scratch campaign's ids, as manna-core minted them.
    enum IDs {
        static let track = "mn-b89041"
        /// Codex · flagship · max · worktree · wave 1. Claimed, then done.
        static let systems = "mn-acb09d"
        /// Claude · flagship · high · checkout · wave 1.
        static let interface = "mn-59c73b"
        /// Antigravity · max · wave 2: a soft bump, no blocker.
        static let followUp = "mn-c9f54f"
        /// Reviewer · Antigravity · wave 2.
        static let review = "mn-8d86e2"
        /// Operator · wave 3.
        static let fieldCheck = "mn-834ce7"
        /// Codex · explicit model · xhigh, blocked by `systems`.
        static let explicit = "mn-e98884"
        /// No dispatch block.
        static let unstaffed = "mn-146665"
        /// No dispatch block, blocked by `unstaffed`.
        static let blockedUnstaffed = "mn-e1d7ad"
    }

    enum Capture: String {
        case firstBuilderClaimed = "campaign-first-builder-claimed"
        case firstBuilderDone = "campaign-first-builder-done"
    }

    static let root = "/synthetic/war-plan"
    static let context = HolyMannaBoardContext(boardRoot: root, remoteHost: nil)

    /// What `manna estate` answers on a host with the campaign's board
    /// registered and nothing else.
    static let estateJSON = """
    {"generated_at":"now","count":1,"registry":"/synthetic/registry.json","building":0,
     "totals":{"needs_you":0,"working":0,"here":0},
     "boards":[{"name":"war-plan","root":"\(root)","exists":true,"total":9,
       "status_counts":{"ready":5,"active":1,"blocked":2},"dreams":0,"decisions":0,"drift_count":0,
       "drift_generated_at":null,"latest_update":null,"slug":"war-plan","url":"/war-plan",
       "coord":{"attention":{},"needs_you":0,"working":0,"here":0,"gone":0}}]}
    """

    private static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/war-plan", isDirectory: true)

    /// A capture as JSON text, optionally edited: `edit` sees the whole
    /// payload, `editRow` every copy of every row in every section.
    static func json(
        _ capture: Capture,
        edit: ((inout [String: Any]) -> Void)? = nil,
        editRow: ((inout [String: Any]) -> Void)? = nil
    ) throws -> String {
        let data = try Data(contentsOf: directory.appendingPathComponent(capture.rawValue + ".json"))
        let object = try JSONSerialization.jsonObject(with: data)
        var payload = try #require(object as? [String: Any])
        if let editRow {
            func edited(_ rows: Any?) -> [[String: Any]] {
                ((rows as? [[String: Any]]) ?? []).map { row in
                    var copy = row
                    editRow(&copy)
                    return copy
                }
            }
            for section in ["now", "next", "decisions", "dreams", "unlayered", "all"] where payload[section] != nil {
                payload[section] = edited(payload[section])
            }
            for section in ["waves", "tracks"] {
                payload[section] = ((payload[section] as? [[String: Any]]) ?? []).map { group in
                    var copy = group
                    copy["items"] = edited(group["items"])
                    return copy
                }
            }
        }
        attachCampaignPlan(&payload)
        edit?(&payload)
        return try text(try JSONSerialization.data(withJSONObject: payload))
    }

    /// Explicit dispatch-plan fixture layered over historical row captures.
    /// Placement is intentionally supplied, never derived from touch paths or hints.
    static func attachCampaignPlan(_ payload: inout [String: Any]) {
        let rows = payload["all"] as? [[String: Any]] ?? []
        let done = rows.first { $0["id"] as? String == IDs.systems }?["status"] as? String == "done"
        let openRows = rows.filter { $0["status"] as? String != "done" }
        let sections: [(Int, [String: [String]])] = [
            (1, ["active": done ? [] : [IDs.systems],
                 "launchable_builders": [IDs.interface, IDs.unstaffed] + (done ? [IDs.explicit] : [])]),
            (2, ["launchable_builders": [IDs.followUp], "folded_checks": [IDs.review],
                 "waiting": (done ? [] : [IDs.explicit]) + [IDs.blockedUnstaffed]]),
            (3, ["folded_checks": [IDs.fieldCheck]]),
        ]
        payload["dispatch_plan"] = dispatchPlan(root: root, boardID: (payload["board"] as? [String: Any])?["board_id"] as? String, rows: openRows, sections: sections)
    }

    /// `reasons` names a row's `dispatch_reason` as the core would; a
    /// waiting row without one waits on its dependencies.
    static func dispatchPlan(root: String, boardID: String?, rows: [[String: Any]],
                             sections: [(Int, [String: [String]])],
                             reasons: [String: String] = [:]) -> [String: Any] {
        let waves: [[String: Any]] = sections.map { number, membership in
            var wave: [String: Any] = ["number": number]
            for section in ["active", "launchable_builders", "folded_maintenance", "folded_verify_and_specs",
                            "folded_checks", "waiting"] {
                wave[section] = (membership[section] ?? []).compactMap { id -> [String: Any]? in
                    guard var row = rows.first(where: { $0["id"] as? String == id }) else { return nil }
                    row["board_root"] = root
                    row["board_id"] = boardID ?? (NSNull() as Any)
                    if let reason = reasons[id] {
                        row["dispatch_reason"] = reason
                    } else if section == "waiting" {
                        row["dispatch_reason"] = "dependencies_not_done"
                    }
                    return row
                }
            }
            let builders = wave["launchable_builders"] as? [[String: Any]] ?? []
            wave["circuit_groups"] = builders.isEmpty ? [] : [["board_root": root, "items": builders]]
            return wave
        }
        return ["schema": "manna-dispatch-plan/1", "boards": [["root": root, "board_id": boardID ?? (NSNull() as Any)]],
                "waves": waves]
    }

    private static func text(_ data: Data) throws -> String {
        let decoded = String(bytes: data, encoding: .utf8)
        return try #require(decoded, "The fixture is not UTF-8")
    }

    static func state(
        _ capture: Capture,
        edit: ((inout [String: Any]) -> Void)? = nil,
        editRow: ((inout [String: Any]) -> Void)? = nil
    ) throws -> HolyMannaStatePayload {
        try JSONDecoder().decode(
            HolyMannaStatePayload.self, from: Data(try json(capture, edit: edit, editRow: editRow).utf8)
        )
    }

    /// The campaign's rows with a plan author's words on them, for the
    /// renders: tags on the titles, and reasons that name code, paths and
    /// other tickets. The captures' own one-word texts draw a table with
    /// nothing in it to look at. Shape and state are left as the core sent.
    static func dress(_ row: inout [String: Any]) {
        let words: [String: (title: String, why: String)] = [
            IDs.systems: (
                "[P1.1][SQL] Operational schema and publish RPC",
                "Heavy relational DDL, RLS grants and three-state transfer tables behind `plant_briefing_snapshots`, "
                    + "with the transactional `publish_run_plan_batch` RPC under supabase/migrations/."
            ),
            IDs.interface: (
                "[P2.1][UI] Plant cockpit shell, switchers and /peek",
                "Sets the visual hierarchy, the type and color tokens and the Company/Plant switcher, and pre-wires "
                    + "all four workspace nav links in apps/web/app/layout.tsx so the wave behind it does not collide."
            ),
            IDs.followUp: (
                "[P1.4] Shared-path follow-up after the schema lands",
                "Waits for \(IDs.systems): both write tools/coord/board.py, so it runs with --isolation worktree "
                    + "and rebases on the schema's last commit before it opens a pull request."
            ),
            IDs.review: (
                "[REVIEW] Lead review of the schema and its RPC",
                ""
            ),
            IDs.fieldCheck: (
                "[ACCEPT] Field check in the installed app",
                ""
            ),
            IDs.explicit: (
                "[P3.1] answer__* views and the four-layer Q&A runtime",
                ""
            ),
            IDs.unstaffed: (
                "[P2.3][UI] Sales and purchasing runway with the shipping worksheet",
                ""
            ),
            IDs.blockedUnstaffed: (
                "[P2.5] Multi-day run planning and atomic publish",
                ""
            ),
        ]
        let descriptions: [String: String] = [
            IDs.review: "Read the migration and the RPC against the handoff's acceptance list. Return findings as "
                + "a new item; a failed review never reopens the build.",
            IDs.fieldCheck: "the operator opens the installed build, runs the plant's morning briefing end to end and "
                + "confirms the numbers match the reconciliation receipt.",
            IDs.explicit: "Six answer__* Postgres views under run_answer_reader, a hand-rolled validator in "
                + "packages/ops-agent/answer-sql.ts and an EXPLAIN dry-run guard. Depends on the schema.",
            IDs.unstaffed: "High-craft data table: a viewport-fitted eight-day stock runway with zero horizontal "
                + "scroll, closed-short styling, and a dock-first daily shipping worksheet. Second paragraph "
                + "follows.\n\nThis paragraph is not part of the lead.",
            IDs.blockedUnstaffed: "Split multi-day planner with a seven-day carry-in runsheet and auto-saved drafts; "
                + "its publish calls publishRunPlanBatch() and waits on \(IDs.unstaffed).",
        ]
        guard let id = row["id"] as? String, let entry = words[id] else { return }
        row["title"] = entry.title
        row["title_plain"] = entry.title.replacing(#/^(?:\[[^\]]+\]\s*)+/#, with: "")
        if let description = descriptions[id] { row["description"] = description }
        guard !entry.why.isEmpty else { return }
        for key in ["dispatch", "dispatch_resolved"] {
            guard var block = row[key] as? [String: Any] else { continue }
            block["rationale"] = entry.why
            row[key] = block
        }
    }

    static func dispatch(_ fields: [String: Any]) throws -> HolyMannaDispatch {
        try JSONDecoder().decode(HolyMannaDispatch.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    /// A hand-built row for graphs no real campaign needs to be bent into.
    /// `blockers` is the core's derived list of blockers that still stand;
    /// `blockedBy` alone is a raw edge the core did not report as standing.
    static func row(
        _ id: String,
        title: String? = nil,
        plain: String? = nil,
        kind: String = "item",
        status: String = "open",
        track: String? = nil,
        blockedBy: [String] = [],
        blockers: [(id: String, status: String)] = []
    ) -> [String: Any] {
        let waits = !blockers.isEmpty
        var value: [String: Any] = [
            "id": id, "title": title ?? "Row \(id)", "title_plain": plain ?? title ?? "Row \(id)",
            "status": status == "open" && waits ? "blocked" : status,
            "effective": status == "done" ? "done" : (kind == "dream" ? "dream" : (waits ? "waiting" : "ready")),
            "kind": kind, "decision": false,
            "blocked_by": blockedBy + blockers.map(\.id),
            "blockers": blockers.map { ["id": $0.id, "status": $0.status, "title": "Blocker \($0.id)"] },
            "dependents": [], "commits": [],
            // The suffix orders the rows the way they were filed.
            "created_at": "2026-11-26T00:00:00Z", "updated_at": "2026-11-26T00:00:00Z",
            "prompt": ".handoff/\(id).md", "handoff_digest": "sha256:synthetic", "handoff_exists": true,
        ]
        value["track"] = track
        return value
    }

    static func synthetic(_ rows: [[String: Any]], sections: [(Int, [String: [String]])]? = nil) throws -> HolyMannaStatePayload {
        let raw = try syntheticJSON(name: "war-plan", root: root, boardID: nil, rows: rows)
        var payload = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        let ids = rows.filter { $0["kind"] as? String == "item" && $0["status"] as? String != "done" }
            .compactMap { $0["id"] as? String }
        payload["dispatch_plan"] = dispatchPlan(root: root, boardID: nil, rows: rows,
            sections: sections ?? [(1, ["launchable_builders": ids])])
        return try JSONDecoder().decode(HolyMannaStatePayload.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    static let holyRoot = "/synthetic/holy-ghostty"
    static let agentDoRoot = "/synthetic/agent-do"
    static let holyBoardID = "mb-87598702f834dad27f9bb5856a2072ea"
    static let agentDoBoardID = "mb-615bf342bcb87e41e7d54a7c6c0b84ae"
    static let dreamBoardID = "mb-51006bcb8a35fca3909e930acb88b450"

    static func syntheticJSON(
        name: String,
        root: String,
        boardID: String?,
        rows: [[String: Any]],
        tracks: [[String: Any]] = [],
        federationRelations: [[String: Any]] = [],
        generatedAt: String = "2026-11-29T18:00:00Z"
    ) throws -> String {
        var boardMeta: [String: Any] = [:]
        if let boardID { boardMeta["board_id"] = boardID }
        var value: [String: Any] = [
            "success": true, "generated_at": generatedAt, "name": name, "root": root,
            "total": rows.count, "counts": [:], "status_counts": [:],
            "now": [], "next": [], "waves": [], "dreams": [], "decisions": [], "tracks": tracks,
            "peers": [], "attention": [:], "coord": [:],
            "drift": ["present": false, "count": 0, "kinds": [:], "findings": []],
            "git": ["dirty_paths": 0, "is_repo": true], "board": boardMeta, "all": rows,
        ]
        if let boardID {
            value["federation"] = [
                "enabled": true,
                "board_id": boardID,
                "relations": federationRelations,
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: value)
        return try text(data)
    }

    static func syntheticBoard(
        name: String,
        root: String,
        boardID: String?,
        rows: [[String: Any]],
        tracks: [[String: Any]] = [],
        federationRelations: [[String: Any]] = []
    ) throws -> HolyMannaStatePayload {
        let raw = try syntheticJSON(
            name: name,
            root: root,
            boardID: boardID,
            rows: rows,
            tracks: tracks,
            federationRelations: federationRelations
        )
        return try JSONDecoder().decode(HolyMannaStatePayload.self, from: Data(raw.utf8))
    }

    static func joinedPlans(primary: String, linked: [String]) throws -> String {
        guard !linked.isEmpty else { return primary }
        var payload = try #require(JSONSerialization.jsonObject(with: Data(primary.utf8)) as? [String: Any])
        var boards: [[String: Any]] = []
        var waves: [Int: [String: Any]] = [:]
        for raw in [primary] + linked {
            let value = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
            let plan = try #require(value["dispatch_plan"] as? [String: Any])
            boards += plan["boards"] as? [[String: Any]] ?? []
            for wave in plan["waves"] as? [[String: Any]] ?? [] {
                let number = try #require(wave["number"] as? Int)
                var combined = waves[number] ?? ["number": number]
                for key in ["active", "launchable_builders", "circuit_groups", "folded_maintenance",
                            "folded_verify_and_specs", "folded_checks", "waiting"] {
                    combined[key] = (combined[key] as? [[String: Any]] ?? []) + (wave[key] as? [[String: Any]] ?? [])
                }
                waves[number] = combined
            }
        }
        payload["dispatch_plan"] = ["schema": "manna-dispatch-plan/1", "boards": boards,
                                    "waves": waves.keys.sorted().compactMap { waves[$0] }]
        return try text(JSONSerialization.data(withJSONObject: payload))
    }

    struct FederatedCampaignPayloads {
        let holyJSON: String
        let agentDoJSON: String
        let holy: HolyMannaStatePayload
        let agentDo: HolyMannaStatePayload
    }

    static func federatedCampaign(miGateStatus: String = "open") throws -> FederatedCampaignPayloads {
        let counterpartToAgentDo: [String: Any] = [
            "from": "mn-dff267",
            "kind": "counterpart",
            "to": "manna://\(agentDoBoardID)/mn-a2b986",
            "hint": "Canonical transferable lead and team plan",
            "resolution": [
                "state": "resolved", "replicas": 1,
                "board_root": agentDoRoot, "board_name": "agent-do",
                "issue": ["id": "mn-a2b986", "title": "Holy Ghost core", "status": "open", "row_sha256": "sha256:t1"],
            ],
        ]
        let dependsOnDoneTeam: [String: Any] = [
            "from": "mn-08c810",
            "kind": "depends_on",
            "to": "manna://\(agentDoBoardID)/mn-2a1305",
            "resolution": [
                "state": "resolved", "replicas": 1,
                "board_root": agentDoRoot, "board_name": "agent-do",
                "issue": ["id": "mn-2a1305", "title": "Teams lifecycle", "status": "done", "row_sha256": "sha256:i1"],
            ],
        ]
        let dependsOnMIGate: [String: Any] = [
            "from": "mn-08c810",
            "kind": "depends_on",
            "to": "manna://\(agentDoBoardID)/mn-5e2dcf",
            "resolution": [
                "state": "resolved", "replicas": 1,
                "board_root": agentDoRoot, "board_name": "agent-do",
                "issue": ["id": "mn-5e2dcf", "title": "MI review gate", "status": miGateStatus, "row_sha256": "sha256:i2"],
            ],
        ]
        let dependsOnWakeContract: [String: Any] = [
            "from": "mn-702ea1",
            "kind": "depends_on",
            "to": "manna://\(agentDoBoardID)/mn-88d1ac",
            "resolution": [
                "state": "resolved", "replicas": 1,
                "board_root": agentDoRoot, "board_name": "agent-do",
                "issue": ["id": "mn-88d1ac", "title": "Coord delivery contract", "status": "open", "row_sha256": "sha256:i3"],
            ],
        ]
        let dreamCounterpart: [String: Any] = [
            "from": "mn-ddd001",
            "kind": "counterpart",
            "to": "manna://\(dreamBoardID)/mn-401d0e",
            "resolution": [
                "state": "resolved", "replicas": 1,
                "board_root": "/synthetic/substack-writings", "board_name": "substack-writings",
                "issue": ["id": "mn-401d0e", "title": "Dream counterpart", "status": "open", "row_sha256": "sha256:d1"],
            ],
        ]

        var holyGhostTrack = row("mn-dff267", title: "Holy Ghost: optional native control", kind: "track")
        holyGhostTrack["relations"] = [counterpartToAgentDo]
        let cliTrack = row("mn-d27add", title: "First-class CLI sessions: Claude Code, Codex and Antigravity", kind: "track")
        let rosterTrack = row("mn-388dbd", title: "[P1][ROSTER] Attach, Restore, menu bar: one surface per job", kind: "track")
        let backlogTrack = row("mn-eb7a80", title: "[TRACK] Holy reliability backlog", kind: "track")
        var parkedDream = row("mn-ddd001", title: "Parked spark", kind: "dream")
        parkedDream["relations"] = [dreamCounterpart]

        var warPlanItem = row("mn-9bc232", title: "[P1][BOARD] Federated cross-repo War Plan",
                              plain: "Federated cross-repo War Plan", track: "mn-dff267")
        warPlanItem["track_title"] = "Holy Ghost: optional native control"
        warPlanItem["dispatch"] = ["runtime": "claude", "tier": "flagship", "level": "high", "isolation": "worktree",
                                   "wave_hint": 1, "rationale": "Unify holy-ghostty and agent-do War Plan dispatch."]
        warPlanItem["dispatch_resolved"] = warPlanItem["dispatch"]

        var teamSessions = row("mn-08c810", title: "[P1][TEAMS] Managed team panes and integration gate",
                               plain: "Managed team panes and integration gate", track: "mn-dff267")
        teamSessions["track_title"] = "Holy Ghost: optional native control"
        teamSessions["relations"] = [dependsOnDoneTeam, dependsOnMIGate]
        teamSessions["dispatch"] = ["runtime": "codex", "tier": "flagship", "level": "max", "isolation": "worktree",
                                    "rationale": "Requires accepted agent-do MI gate mn-5e2dcf before starting."]
        teamSessions["dispatch_resolved"] = teamSessions["dispatch"]

        var wakeAdapter = row("mn-702ea1", title: "[P2] Host wake adapter for waiting workers",
                              plain: "Host wake adapter for waiting workers", track: "mn-dff267")
        wakeAdapter["track_title"] = "Holy Ghost: optional native control"
        wakeAdapter["relations"] = [dependsOnWakeContract]
        wakeAdapter["dispatch"] = ["runtime": "codex", "tier": "flagship", "level": "high", "isolation": "worktree",
                                   "rationale": "Consumes agent-do/mn-88d1ac delivery contract."]
        wakeAdapter["dispatch_resolved"] = wakeAdapter["dispatch"]

        var cliFieldCheck = row("mn-630798", title: "[ACCEPT] Installed three-CLI field check",
                                plain: "Installed three-CLI field check", track: "mn-d27add")
        cliFieldCheck["track_title"] = "First-class CLI sessions: Claude Code, Codex and Antigravity"
        cliFieldCheck["dispatch"] = ["actor": "operator", "wave_hint": 3,
                                     "rationale": "the operator verifies installed app across local and Studio hosts."]
        cliFieldCheck["dispatch_resolved"] = cliFieldCheck["dispatch"]

        var rosterCleanup = row("mn-96dfbf", title: "[P1][ROSTER] Retire duplicate attach sheet",
                                plain: "Retire duplicate attach sheet", track: "mn-388dbd")
        rosterCleanup["track_title"] = "[P1][ROSTER] Attach, Restore, menu bar"
        rosterCleanup["dispatch"] = ["runtime": "antigravity", "tier": "flagship", "level": "high",
                                     "isolation": "worktree", "wave_hint": 1,
                                     "rationale": "Keep one canonical roster attach surface."]
        rosterCleanup["dispatch_resolved"] = rosterCleanup["dispatch"]

        var staleBacklog = row("mn-bac001", title: "Old backlog item", status: "in_progress", track: "mn-eb7a80")
        staleBacklog["claimed_by"] = "codex-old"
        staleBacklog["claimed_at"] = "2026-11-01T00:00:00Z"
        staleBacklog["claimant"] = ["label": "codex-old", "liveness": "unseen", "attention": "unseen"]

        let holyRows = [
            holyGhostTrack, cliTrack, rosterTrack, backlogTrack, parkedDream,
            warPlanItem, teamSessions, wakeAdapter, cliFieldCheck, rosterCleanup, staleBacklog,
        ]
        let holyTracks: [[String: Any]] = [
            ["id": "mn-dff267", "title": "Holy Ghost: optional native control", "status": "open",
             "items": [warPlanItem, teamSessions, wakeAdapter]],
            ["id": "mn-d27add", "title": "First-class CLI sessions: Claude Code, Codex and Antigravity", "status": "open",
             "items": [cliFieldCheck]],
            ["id": "mn-388dbd", "title": "[P1][ROSTER] Attach, Restore, menu bar: one surface per job", "status": "open",
             "items": [rosterCleanup]],
            ["id": "mn-eb7a80", "title": "[TRACK] Holy reliability backlog", "status": "blocked",
             "items": [staleBacklog]],
        ]
        let holyRels = [counterpartToAgentDo, dependsOnDoneTeam, dependsOnMIGate, dependsOnWakeContract, dreamCounterpart]
        var holyJSON = try syntheticJSON(
            name: "holy-ghostty", root: holyRoot, boardID: holyBoardID,
            rows: holyRows, tracks: holyTracks, federationRelations: holyRels
        )

        let counterpartToHoly: [String: Any] = [
            "from": "mn-a2b986",
            "kind": "counterpart",
            "to": "manna://\(holyBoardID)/mn-dff267",
            "resolution": [
                "state": "resolved", "replicas": 1,
                "board_root": holyRoot, "board_name": "holy-ghostty",
                "issue": ["id": "mn-dff267", "title": "Holy Ghost", "status": "open", "row_sha256": "sha256:t2"],
            ],
        ]
        var coreTrack = row("mn-a2b986", title: "Holy Ghost core: shared responsibility and reviewed integration", kind: "track")
        coreTrack["relations"] = [counterpartToHoly]

        var teamFoundation = row("mn-2a1305", title: "Teams: durable assignments and quiet waiting",
                                 status: "done", track: "mn-a2b986")
        teamFoundation["track_title"] = "Holy Ghost core: shared responsibility and reviewed integration"
        teamFoundation["dispatch"] = ["runtime": "codex", "tier": "flagship", "level": "max", "wave_hint": 1]
        teamFoundation["dispatch_resolved"] = teamFoundation["dispatch"]

        var miGate = row("mn-5e2dcf", title: "[P0][MI] Enforce exact-submission lead approval before landing",
                         plain: "Enforce exact-submission lead approval before landing",
                         status: miGateStatus, track: "mn-a2b986")
        miGate["track_title"] = "Holy Ghost core: shared responsibility and reviewed integration"
        if miGateStatus == "in_progress" {
            miGate["effective"] = "active"
            miGate["claimed_by"] = "codex-agentdo"
            miGate["claimant"] = ["label": "codex-agentdo", "liveness": "active", "attention": "working"]
        }
        miGate["dispatch"] = ["runtime": "codex", "tier": "flagship", "level": "max", "isolation": "worktree",
                              "wave_hint": 1, "rationale": "Rust manna-core integration gate in tools/agent-manna/src/."]
        miGate["dispatch_resolved"] = miGate["dispatch"]

        var wakeContract = row("mn-88d1ac", title: "[P1][COORD] Standalone delivery contract for host wakeups",
                               plain: "Standalone delivery contract for host wakeups", status: "open", track: nil)
        wakeContract["dispatch"] = ["runtime": "codex", "tier": "flagship", "level": "high", "isolation": "worktree",
                                    "wave_hint": 1, "rationale": "Defines coord-wake/1 reservation contract in agent-do."]
        wakeContract["dispatch_resolved"] = wakeContract["dispatch"]

        let agentDoUnrelatedTrack = row("mn-999999", title: "Harness backlog", kind: "track")
        let agentDoBacklog = row("mn-bac002", title: "Unrelated agent-do item", track: "mn-999999")

        let agentDoRows = [coreTrack, agentDoUnrelatedTrack, teamFoundation, miGate, wakeContract, agentDoBacklog]
        let agentDoTracks: [[String: Any]] = [
            ["id": "mn-a2b986", "title": "Holy Ghost core: shared responsibility and reviewed integration", "status": "open",
             "items": [teamFoundation, miGate]],
            ["id": "mn-999999", "title": "Harness backlog", "status": "open", "items": [agentDoBacklog]],
        ]
        var agentDoJSON = try syntheticJSON(
            name: "agent-do", root: agentDoRoot, boardID: agentDoBoardID,
            rows: agentDoRows, tracks: agentDoTracks, federationRelations: [counterpartToHoly]
        )

        var holyPayload = try #require(JSONSerialization.jsonObject(with: Data(holyJSON.utf8)) as? [String: Any])
        holyPayload["dispatch_plan"] = dispatchPlan(root: holyRoot, boardID: holyBoardID, rows: holyRows, sections: [
            (1, ["launchable_builders": ["mn-9bc232", "mn-96dfbf", "mn-bac001"]
                    + (miGateStatus == "done" ? ["mn-08c810"] : []), "folded_checks": ["mn-630798"]]),
            (2, ["waiting": ["mn-702ea1"] + (miGateStatus == "done" ? [] : ["mn-08c810"])]),
        ])
        holyJSON = try text(JSONSerialization.data(withJSONObject: holyPayload))
        var agentPayload = try #require(JSONSerialization.jsonObject(with: Data(agentDoJSON.utf8)) as? [String: Any])
        agentPayload["dispatch_plan"] = dispatchPlan(root: agentDoRoot, boardID: agentDoBoardID, rows: agentDoRows, sections: [
            (1, ["active": miGateStatus == "in_progress" ? ["mn-5e2dcf"] : [],
                 "launchable_builders": ["mn-88d1ac", "mn-bac002"] + (miGateStatus == "open" ? ["mn-5e2dcf"] : [])]),
        ])
        agentDoJSON = try text(JSONSerialization.data(withJSONObject: agentPayload))
        let combined = try joinedPlans(primary: holyJSON, linked: [agentDoJSON])
        return .init(
            holyJSON: holyJSON,
            agentDoJSON: agentDoJSON,
            holy: try JSONDecoder().decode(HolyMannaStatePayload.self, from: Data(combined.utf8)),
            agentDo: try JSONDecoder().decode(HolyMannaStatePayload.self, from: Data(agentDoJSON.utf8))
        )
    }
}

// MARK: - Suspected blockers and live runs (mn-4467a8)

/// A Supply-shaped board for mn-4467a8: one launchable builder whose export
/// two rows should wait on, Steward suggestions the board does not yet
/// record, live runs the core keeps out of the launch set, and maintenance
/// builders. Placement and reasons are written as agent-do `plan.rs` emits
/// them, never derived here.
extension WarPlanFixtures {
    enum Live {
        static let export = "mn-57b777"
        static let suspected = "mn-a00001"
        static let doubleSuspect = "mn-a00002"
        /// Supply's benchmark: a live run held by a suspected blocker.
        static let blockedLive = "mn-fbaf24"
        static let live = "mn-1e0001"
        static let staleLive = "mn-1e0002"
        static let maintenance = "mn-3a0001"
        static let blockedMaintenance = "mn-3a0002"
        static let suspectedRationale = "Both rewrite the shipping worksheet export; mn-57b777 must land first."
        static let blockedLiveRationale = "The staging batch reads the export mn-57b777 publishes."
        static let doubleRationale = "Needs the export and the staging run's numbers."
    }

    /// Where Supply's blocked live run stands: held on Steward's suspicion,
    /// held on the blocker [Block] recorded, or free once that blocker is done.
    enum LiveStage { case suspected, recorded, unblocked }

    static func liveRunJSON(
        stage: LiveStage = .suspected,
        root: String = WarPlanFixtures.root,
        boardID: String? = nil,
        name: String = "supply"
    ) throws -> String {
        func steward(_ kind: String, fresh: Bool = true, live: [String] = [], footprintLive: [String] = []) -> [String: Any] {
            var footprint: [String: Any] = ["paths": ["apps/\(kind).ts"], "shared_surfaces": [String]()]
            if !footprintLive.isEmpty { footprint["live_surfaces"] = footprintLive }
            var value: [String: Any] = ["fresh": fresh, "work_kind": kind, "readiness": "ready",
                                        "touch_paths": ["apps/\(kind).ts"], "footprint": footprint]
            if !live.isEmpty { value["live_surfaces"] = live }
            return value
        }
        func dressed(_ row: [String: Any], _ steward: [String: Any]) -> [String: Any] {
            var copy = row
            copy["steward"] = steward
            return copy
        }
        let exportDone = stage == .unblocked
        let blockedLive: [String: Any] = switch stage {
        case .suspected: row(Live.blockedLive, title: "Staging batch against the export")
        case .recorded: row(Live.blockedLive, title: "Staging batch against the export", blockers: [(Live.export, "open")])
        case .unblocked: row(Live.blockedLive, title: "Staging batch against the export", blockedBy: [Live.export])
        }
        let rows: [[String: Any]] = [
            dressed(row(Live.export, title: "Shipping worksheet export", status: exportDone ? "done" : "open"),
                    steward("build")),
            dressed(row(Live.suspected, title: "Worksheet snapshot"), steward("build")),
            dressed(row(Live.doubleSuspect, title: "Reconciliation report"), steward("build")),
            dressed(blockedLive, steward("live_run", live: ["paid_llm_batch"])),
            dressed(row(Live.live, title: "Staging DB backfill"),
                    steward("live_run", live: ["staging_db"], footprintLive: ["cloud_storage", "staging_db"])),
            dressed(row(Live.staleLive, title: "Uncatalogued live run"), steward("live_run", fresh: false)),
            dressed(row(Live.maintenance, title: "Refresh fixtures"), steward("maintenance")),
            dressed(row(Live.blockedMaintenance, title: "Prune snapshots", blockers: [(Live.export, "open")]),
                    steward("maintenance")),
        ]
        var suggestions: [[String: Any]] = [
            ["id": Live.suspected, "blocked_by": Live.export, "rationale": Live.suspectedRationale],
            ["id": Live.doubleSuspect, "blocked_by": Live.export, "rationale": Live.doubleRationale],
            ["id": Live.doubleSuspect, "blocked_by": Live.live, "rationale": Live.doubleRationale],
            // Already on the board: no longer a suspicion.
            ["id": Live.blockedMaintenance, "blocked_by": Live.export, "rationale": "Recorded already."],
        ]
        if stage == .suspected {
            suggestions.append(["id": Live.blockedLive, "blocked_by": Live.export, "rationale": Live.blockedLiveRationale])
        }
        let raw = try syntheticJSON(name: name, root: root, boardID: boardID, rows: rows)
        var payload = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        payload["steward"] = ["present": true, "fresh": true, "missing_blockers": suggestions]
        var verify = [Live.live, Live.staleLive]
        var waiting = [Live.suspected, Live.doubleSuspect]
        var reasons = [
            Live.suspected: "suspected_missing_blocker", Live.doubleSuspect: "suspected_missing_blocker",
            Live.live: "live_surface_serial", Live.staleLive: "uncataloged_or_stale",
            Live.maintenance: "maintenance", Live.blockedMaintenance: "maintenance",
        ]
        switch stage {
        case .suspected:
            waiting.append(Live.blockedLive)
            reasons[Live.blockedLive] = "suspected_missing_blocker"
        case .recorded:
            waiting.append(Live.blockedLive)
            reasons[Live.blockedLive] = "dependencies_not_done"
        case .unblocked:
            verify.insert(Live.blockedLive, at: 0)
            reasons[Live.blockedLive] = "live_surface_serial"
        }
        payload["dispatch_plan"] = dispatchPlan(root: root, boardID: boardID, rows: rows, sections: [
            (1, ["launchable_builders": exportDone ? [] : [Live.export],
                 "folded_maintenance": [Live.maintenance, Live.blockedMaintenance],
                 "folded_verify_and_specs": verify, "waiting": waiting]),
        ], reasons: reasons)
        return try text(JSONSerialization.data(withJSONObject: payload))
    }

    static func liveRunState(stage: LiveStage = .suspected) throws -> HolyMannaStatePayload {
        try JSONDecoder().decode(HolyMannaStatePayload.self, from: Data(try liveRunJSON(stage: stage).utf8))
    }
}
