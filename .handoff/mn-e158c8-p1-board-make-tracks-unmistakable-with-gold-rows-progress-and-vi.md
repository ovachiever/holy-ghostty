---
workflow: 2
manna: mn-e158c8
track: mn-9a97cc
source: 'Erik conversation 2026-11-05: gold track rows, permanent TRACK label, completion progress, visibility in unfiltered Board and parent context when filtering'
base_commit: 5da47b3b240be5ea246a693a5c793a54b98d1f9d
scope: '[P1][BOARD] Make tracks unmistakable with gold rows, progress, and visible parent context'
inputs:
- 'Erik conversation 2026-11-05: gold track rows, permanent TRACK label, completion progress, visibility in unfiltered Board and parent context when filtering'
binding: sha256:0beec3c957e59436ecb7dc856af4acaeac67c700b4d97b7453d7461d7cd244a4
---

# Handoff: unmistakable tracks in Holy Board

Board state is canonical in `.manna/`. This work order belongs to mn-e158c8 under the existing Board track mn-9a97cc.

## Claim

```bash
agent-do manna claim mn-e158c8
```

## Scope

[P1][BOARD] Make tracks unmistakable with gold rows, progress, and visible parent context

First run `agent-do manna claim mn-e158c8`, verify this seal against the canonical row, and establish Coord focus and narrow path claims. Stop on a refused claim; preserve foreign work. Implement the existing Board presentation change below. Do not implement team execution, lead designation, or new dispatch authority.

Erik wants a track to stand out immediately among ordinary tickets, especially with no Board filtering. A permanent gold identity treatment, clear TRACK label, and child progress should make the difference visible before a row is selected. Holy 1.0, mn-5db142, is the motivating example; its current 8/15 completion count is illustrative, never hardcoded.

## Inputs

- `macos/Sources/HolyGhostty/Board/HolyMannaBoardView.swift`: itemRow, itemInspector, trackPicker, workerButton. The selected inspector currently prints kind, but the list has no permanent kind badge.
- `macos/Sources/HolyGhostty/Board/HolyMannaBoardPresentation.swift`: sections, trackMatches, stateCell, and row metrics. Unpaired tracks can disappear from live/all sections, and trackMatches matches children rather than the parent row.
- `macos/Sources/HolyGhostty/Board/HolyMannaBoardModels.swift`: HolyMannaBoardItem currently does not decode the canonical track children summary. Current `agent-do manna state --json` includes children.total and children.done on track rows in all.
- `HolyMannaBoardWorker.swift` and `HolyMannaBoardStore.swift` own existing dispatch checks and confirmation. Preserve the reviewed mn-72a933 behavior.
- Reuse the existing palette, ledger components, and focused Board model/presentation/action tests. Verify current source before editing; these locations are navigation aids.

## Work order

1. Give each real track row a clearly visible static gold-tinted background, a gold leading edge, and a permanent gold TRACK badge. Determine kind from canonical `kind == "track"`, never from title prefixes or parent membership. Ordinary tickets, including tickets belonging to a track, retain their normal treatment. Keep title/body contrast readable.
2. Show accurate child progress beside the track identity, for example `8/15 complete`. Decode the optional canonical children summary and use full-track counts, not the currently filtered rows. Missing progress is visibly unavailable, never fabricated as zero. Empty tracks, completed tracks, and live child updates render truthfully. No extra polling, AI calls, or per-row network requests for this presentation.
3. Keep kind separate from workflow status. Gold always identifies a track; Ready, Working, Blocked, and Done keep their existing status semantics. Hover and selection may strengthen the border, but the track remains recognizable when neither is active. Use text/accessibility labels so color is not the only cue. Keep the treatment static and scrolling inexpensive.
4. With no search or track filter, the default live board includes unfinished tracks even when blocked or unpaired; the All view includes all tracks. Preserve explicit status-filter semantics, stable row identity, and existing priority ordering. Render each track once across the resulting sections, with an honest disabled-action explanation when it cannot be claimed.
5. When filtering to a track, retain its gold parent row or equivalent selectable parent context above the matching children. Child search/status filters continue to apply to child results, while parent progress continues to describe the whole track. Keep parent context separate from result counts and avoid duplicating the parent in normal sections. Clearly label any retained context when a search does not match the parent.
6. Preserve interaction: selecting or command-clicking navigates only; Claim & build still goes through the existing readiness checks, model selection, canonical reread, and confirmation. A track dispatch opens one worker, never child workers. Child launch actions remain available through their own rows and safeguards.

## Verification and acceptance

- Add focused regressions using representative canonical payloads: ordinary item; ready, active, blocked, done, and unpaired track; empty track; missing optional children summary; progress unaffected by child filtering; parent retained in track view; no duplicate rows; selection/search/status-filter behavior; and truthful disabled dispatch for an unpaired track.
- Execute relevant Board decoding/presentation tests and dispatch regression checks in the isolated test environment under the repository's coordination rules. Report actual executed counts. Build-for-testing alone is not executed testing. Reuse established tests rather than duplicating implementation details.
- In a coordinated visual acceptance window, verify a mixed unfiltered board and a track-filtered board at narrow and wide widths. Track identity must be obvious before hover, progress/status must remain readable, and rows must not bleed across ledger columns. Verify hover/selection and unchanged scrolling behavior. Visual inspection needs no worker launch.
- Report implementation/test evidence separately from installed visual acceptance. Preserve any unexecuted acceptance as pending; no screenshot-only claim of correct dispatch or data semantics.

## Completion

No live tmux server or session changes, restore experiments, database edits, worker launches, installs, pushes, or PRs are authorized by this work order. Any installed visual window follows explicit session authorization. Do not change Manna lifecycle state, track membership, dependencies, or completion to make a view look correct. No new dashboard, mandatory grouping mode, backend state machine, or global board cleanup.

Commit only owned code/test changes with `Manna: mn-e158c8`. Update this handoff with exact receipts when needed and reseal using `agent-do manna handoff seal mn-e158c8`. Return SUBMITTED for independent review; do not self-close. This is one presentation lane and introduces no new release prerequisite.

## Report (2026-11-05, claude-dc81fa18986d4ffa, Claude Fable 5.1 at max)

Outcome: SUBMITTED for independent review. Implementation and executed tests are complete; the installed visual pass is pending and was not this lane's to run. Code commit: 1e7008ae7 `feat(board): make tracks unmistakable with gold rows, progress, and a kept parent`.

### The defect behind the request

The core derives `effective: track` for any track with no dispatch work order, whatever its status (agent-manna `state.rs`), and lists such a row in `all` and in no queue. The Board renders the queues. On this board at 8f0849bab that left six of seven tracks out of the live and All views; only Holy 1.0 (mn-5db142, paired, `ready`) was listed, as the last of 58 `next` rows. The same rule put `track` in the state column and listed five tracks under the "no track" filter on the scratch board.

### Changes

- `macos/Sources/HolyGhostty/Board/HolyMannaBoardModels.swift`: `HolyMannaBoardItem.children`, the core's optional summary, as `HolyMannaTrackChildren` (`total`, `done`). Its decode never throws: a count that is absent or is not a number is unknown, and the row and the board still decode.
- `macos/Sources/HolyGhostty/Board/HolyMannaBoardPresentation.swift`: `isTrack` (the dispatch flow's own `kind == "track"`), `workflowState`, `trackProgress` and its texts, `trackRowUsesCompactProgress`, `trackTitle`, `trackContext`, the `tracks` section inside `sections`, the untracked bucket, the gold token and the track metrics.
- `macos/Sources/HolyGhostty/Board/HolyMannaBoardView.swift`: `itemRow` (wash, edge, outline), `trackIdentity`, `trackBadge`, the parent row above a track-filtered ledger, the inspector header and its progress line, `sheetHead` notes.
- `macos/Tests/HolyGhostty/HolyMannaBoardTrackPresentationTests.swift`: new suite, 21 tests.
- No diff in `HolyMannaBoardWorker.swift` or `HolyMannaBoardStore.swift`. No new polling, model call, or per-row request: the summary rides the state read the Board already makes.

### Work order, step by step

1. Gold identity. Wash (halo gold at 0.14, 0.18 under hover or selection), a 3 pt gold leading edge, and a solid gold TRACK badge, all at rest. Kind is `kind == "track"`; a ticket titled "TRACK: ..." and a ticket inside a track stay ordinary (tested). Contrast on the wash is measured in a test against the board's 4.5:1 floor: title, muted gray, gold progress, and every state color pass; faint gray does not, so a track row sets those cells in muted.
2. Progress. "8/15 complete" form from `children.done`/`children.total`. Empty track: "no items". Missing or malformed summary: "progress unavailable", never zero. A changed count is a changed row, so the ledger redraws on the next read.
3. Status apart from kind. State words and stripe keep their colors on a gold row. A container track's state column reads its canonical status ranked as the core ranks an item (done, in progress, blocked with ids, open) and never the word "track". The badge and an accessibility label carry the kind in words.
4. Every track once. Tracks the core queued stay where its order put them. Tracks no section lists get one leading `tracks` section: unfinished ones on the live board, all of them in the All view. Its head says how many more tracks sit in the sections below. done, dreams, and recent are unchanged. The existing refusal reasons are the disabled action's explanation (tested for unpaired, blocked, empty, and claimed tracks).
5. Parent context. A track filter keeps that track's row above the sections, outside their counts, selectable. Sections list children only. Under a search the parent does not match, the head reads "parent of the rows below · kept for context, not a search match". Parent progress is the whole track in every filtered view (tested across five views).
6. Interaction. Selecting navigates; an unclaimable track opens nothing; a ready track stops at the existing confirmation. `HolyMannaBoardActionsTests` is unchanged and passes 39/39.

### Decisions the reviewer should see

- Placement (dec-520423). Queued tracks are not gathered to the top: the work order says preserve existing priority ordering and forbids a mandatory grouping mode, and the reviewed mn-72a933 tests pin a ready track in `next`. Consequence on this board: Holy 1.0 stays the last `next` row because it has no handoff priority. `agent-do manna order mn-5db142 <n>` moves it; that is a board change and not this lane's to make.
- Container state word (dec-d66ebb). Display only. Dispatch still gates on `effective`.
- Untracked bucket (dec-da20ca). One behavior change outside the six steps: the "no track" filter no longer lists track rows, matching the core's `(no track)` bucket. Revert is one line in `trackMatches` if unwanted.
- Gold (dec-1fefee). `HolyGhosttyTheme.halo`, so amber stays the color of a decision.
- Left alone: a closed container track that kept its claimant is refused with "Claimed by ...", as every closed row is. True, and the dispatch law was not this lane's to reword.

### Verification (executed runs; counts from `xcrun xcresulttool get test-results`)

All runs, from `macos/`: `xcodebuild test -scheme Ghostty -destination 'platform=macOS' -parallel-testing-enabled NO -skip-testing:GhosttyUITests <-only-testing:GhosttyTests/<Suite> as a zsh array> -derivedDataPath ../.dev/DerivedData-mn-e158c8 -resultBundlePath ../.dev/verification/mn-e158c8/<run>.xcresult`.

- `baseline-head` (8f0849bab, Board sources and tests untouched): 104 executed, 102 passed, 2 failed. Both in `HolyMannaBoardLinkTests`: `missingFocusedBoardStillSearchesTheEstate(host:)` and `uniqueCrossBoardMatchStaysOnTheOriginatingHost(host:)`, the remote-host cases recorded under mn-72a933 and owned by mn-8993cd.
- `red-probe-head` (a temporary probe using only HEAD's API, HEAD's Board sources, the scratch state JSON): 4 executed, 0 passed, 4 failed. Container tracks listed 0 times on the live board and in the All view; a container's state word was "track"; the untracked bucket listed five tracks. The probe was deleted and is not in the commit.
- `green-probe-and-suite` (changed sources): 25 executed, 25 passed. The same probe 4/4, the new suite 21/21.
- `green-final` (changed sources, nine suites): 126 executed, 124 passed, 2 failed, the same two link cases with the same messages as the baseline. Per suite: TrackPresentation 21/21, Presentation 14/14, Board 24/24, TrackDecodeRegression 1/1, Actions 39/39, Context 6/6, Link 17/19, RenderSmoke 1/1, BleedRender 1/1.
- SwiftLint 0.65.1 `--strict`: no findings on the four files. No compiler warnings in them.
- Compiled only, not claimed as executed: nothing.

Fixtures: 21 rows of `agent-do manna state --json` from a scratch board under an isolated `AGENT_DO_HOME` (agent-do dcbb6cf, manna-core 0.1.0), embedded verbatim. Paired tracks came from `create --type track`. The four container tracks were appended to the scratch ledger in the stored shape a core older than 8e78689 wrote, because no current CLI path creates one; the core then refused to claim one with its container message (exit 2). Every derived field is the core's.

### Offscreen drawing, not installed acceptance

The suite draws `HolyMannaBoardView` in a window that is never ordered on screen, nothing selected, nothing hovered, at 900 and 1728 pt. It asserts that all seven unfinished tracks show the gold edge and the gold wash at rest and that the same board without its tracks shows neither. PNGs: `.dev/verification/mn-e158c8/render/` (live narrow and wide, All at 1280, track-filtered at 1280 and 900, a selected track). They show the view's drawing from a test host. They are not the installed app, and they prove nothing about dispatch.

### Remaining acceptance (not this lane's to claim)

1. Independent review of this submission.
2. Installed visual pass, in a window Erik authorizes: a mixed unfiltered board and a track-filtered board at narrow and wide widths; track identity obvious before hover; progress and state readable; no bleed across ledger columns; hover and selection; scrolling unchanged on a long ledger. No worker launch is needed.
3. mn-8993cd: the two pre-existing link-suite failures.

### Closure

The item is unmanaged (`manna assess`: `managed: false`), so SUBMITTED is recorded here and in the trailer commits, and no board verb was run. It stays `in_progress` under claim `claude-dc81fa18986d4ffa`: this work order says do not self-close. The reviewer closes it with `agent-do manna done mn-e158c8` over the trailer commits, or files the installed pass as its own field-check item. `.manna/` paperwork stays uncommitted for the orchestrator's chore(manna) commit, because the board files carry other lanes' rows. No install, launch, screenshot, live session, push, or PR.

Lessons logged: 5 (new) | Decisions logged: 5 (new).
