---
workflow: 2
manna: mn-72a933
track: mn-9a97cc
source: Counterpart to agent-do mn-9b4359; Erik optional track claim workflow
base_commit: 003c39871e3dc7a70d48557aebd8ad4b191a38e1
scope: 'Board: allow sealed ready tracks through existing Claim & build dispatch'
inputs:
- Counterpart to agent-do mn-9b4359; Erik optional track claim workflow
binding: sha256:46180b45f092e42c949f861cd3dcd6a309c58be3b00ce29dcf7c0d6e8d808065
---

# Handoff: Board: allow sealed ready tracks through existing Claim & build dispatch

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-72a933
```

## Scope

Board: allow sealed ready tracks through existing Claim & build dispatch

## Inputs

- Counterpart to agent-do mn-9b4359; Erik optional track claim workflow

## Work order

Complete the user-facing optional whole-track build workflow introduced by agent-do mn-9b4359, commit 8e78689. Current HolyMannaWorkerDispatch.refusal in macos/Sources/HolyGhostty/Board/HolyMannaBoardWorker.swift:222 requires kind == item, so a ready sealed track is refused despite the board providing a valid dispatch work order.

Permit supported ready tracks through the existing Claim & build flow with all existing protections intact: open/unclaimed state, ready effective status, canonical board/host, existing sealed handoff, confirmation, target identity and normal worker launch. Keep dreams, blocked/waiting tracks, unpaired/unsealed tracks, claimed rows and malformed input refused. Do not merely remove the kind guard; explicitly allow item and track. Inspect other item-only UI/selection/payload assumptions. Track dispatch must pass the track ID and its work order, not auto-launch every child. Individual item dispatch stays unchanged. Command-click remains navigation only.

Add regression tests proving the current guard rejects a valid ready track and the fix accepts it; test negative states and normal item dispatch through the actual dispatch construction/confirmation path. Verify interoperability with agent-do state/show output and track instructions. Coordinate with current Holy rewrite and mn-8993cd link-context repair; do not fold in those changes. No new runner, dashboard, mode selector or automatic child spawning.

Return SUBMITTED for independent review. No push/PR, app launch/install, or live worker injection in this assignment; report installed/live acceptance separately. agent-do-side review must be accepted before claiming end-to-end completion. User intent: claim a track on the existing board and one agent executes its children in dependency order, or claim children individually as before.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-72a933`.
4. Commit with `Manna: mn-72a933` and run `agent-do manna done mn-72a933` only after the work is verified.

## Report (2026-11-04, claude-971a7150aabc475f, Claude Fable 5.1 at max)

Outcome: SUBMITTED for independent review. `HolyMannaWorkerDispatch.refusal` now names its two dispatchable kinds, item and track, and a ready sealed track passes through the existing Claim & build path: the same confirmation dialog, canonical re-read, directory probe, and one worker launch briefed with the track id and its sealed work order. No child is named or launched.

### Changes

- `macos/Sources/HolyGhostty/Board/HolyMannaBoardWorker.swift`: `dispatchableKinds = ["item", "track"]`, an explicit allow-list; an empty or unknown kind is refused by name. An unpaired track (core `effective: track`) is refused with the remedy `agent-do manna handoff attach <id>`; an attached-but-unsealed one with `agent-do manna handoff seal <id>`. Waiting, blocked, decision, done, claimed, dream, non-absolute root, missing document, and missing digest stay refused with their own reason. The confirmation for a track reads "for track <id>" and says items are claimed one at a time with no automatic item workers. The brief for a track adds pointers to the track protocol (`agent-do manna show <id> --json`, `children.next`, one worker, one item at a time, item trailers `Manna: <item-id>`, `done` only when every item is done, `abandon` to release) and defers to the sealed work order, which governs. The item confirmation and brief are byte-identical to before, pinned by `itemDispatchTextIsUnchangedByTrackSupport`.
- `macos/Sources/HolyGhostty/Board/HolyMannaBoardStore.swift`: the confirmation re-read's "no longer on this board" message names the row's kind.
- `macos/Tests/HolyGhostty/HolyMannaBoardActionsTests.swift`: seven new tests (ten cases): ready track passes the guard and briefs one track worker (codex, claude); every non-ready track state and every non-item/non-track kind is refused with its reason; store-level track dispatch through `requestWorker` → `pendingDispatch` → `confirmWorker` launches exactly one worker, names no child, claims nothing, and leaves children individually dispatchable; a track claimed elsewhere or resealed between confirmation and launch prevents the spawn; Command-click on a track id selects without dispatching; item text pinned; manna-core rows embedded verbatim decode, list in `next`, and gate as the core derives them. Fixtures: `trackJSON`, `track(overriding:)`, `trackStateJSON`, four real rows, `realTrackStateJSON`; `itemJSON` gained optional `track`/`trackTitle` (defaults keep every existing caller identical).

### Item-only assumptions inspected, no change needed

The ledger lists `state.next`, where the core places a ready paired track (T1, verified on a scratch board); `HolyMannaStatePayload.item(id:)` searches `all`, which carries track rows; the inspector shows the kind pill and the same Claim & build button for any selected row; `reconcileWorkers` clears feedback on `in_progress` + `claimed_by`, true for a claimed track; `handoffCopy` reads the track's work order; `openItemLink` is selection only (tested). `HolyMannaBoardLinkTests.linkState` still encodes "tracks never in next" in its own fixture; that is mn-8993cd's area and was left alone.

### Interoperability with agent-do (8e78689)

Scratch board under an isolated `AGENT_DO_HOME`: `create --type track` paired a sealed dispatch work order; `state --json` put the ready track in `next` beside its eligible child (`effective: ready`, `kind: track`, `type: track`, `children.next` = the child), and an item-less paired track in wave 1 with `effective: waiting` and `children.stall: "no items in this track"`; `show <track> --json` carries the same `children`. Those rows are embedded verbatim in `realMannaCoreTrackRowsDecodeListAndGateAsTheCoreDerivesThem`. The generated track work order's protocol (claim items individually, item trailers, `done` only when every item is done, `abandon` to release) is what the brief points at; the brief never restates child ids.

### Verification (executed runs; counts from `xcrun xcresulttool get test-results summary`)

All runs: `xcodebuild test -scheme Ghostty -destination 'platform=macOS' -parallel-testing-enabled NO -skip-testing:GhosttyUITests <-only-testing flags as a zsh array> -derivedDataPath ../.dev/DerivedData-mn-72a933 -resultBundlePath ../.dev/verification/mn-72a933/<run>.xcresult`, from `macos/`.

- `red-1` (tests added, guard unfixed): `HolyMannaBoardActionsTests` 39 total, 33 passed, 6 failed; the six are the new track tests, each on "This item is not ready to claim (ready)"; `itemDispatchTextIsUnchangedByTrackSupport` passed on the old code.
- `green-1` (fix applied): `HolyMannaBoardActionsTests` 39/39, `HolyMannaBoardPresentationTests` 14/14, `HolyMannaBoardTests` 24/24, `HolyMannaBoardContextTests` 6/6, `HolyMannaBoardLinkTests` 17 passed / 2 failed; 102 executed, 100 passed, 2 failed.
- `baseline-link` (this lane's three files at HEAD, link suite only): 19 total, 17 passed, 2 failed, the same two: `missingFocusedBoardStillSearchesTheEstate(host: builder@example.com)` and `uniqueCrossBoardMatchStaysOnTheOriginatingHost(host: builder@example.com)`, both failing on the remote-host `manna state` fixture (`linkClient` finds the root in `invocation.arguments`, which Host Link remote invocations no longer carry). Pre-existing and outside this lane; belongs with mn-8993cd.
- SwiftLint 0.65.1: no findings on the three touched files.
- Compiled only, not claimed as executed: nothing. `warm-build.log` is a build-for-testing pass that only pre-populated DerivedData.

### Commit and closure

Staged by exact path: the two sources, the test file, this handoff. Trailer `Manna: mn-72a933`; the commit is the one `git log --grep 'Manna: mn-72a933'` names. `.manna/` paperwork is left for the orchestrator's chore(manna) commit because the board files also carry another lane's uncommitted edits. Code commit: 553e20f8c `fix(board): let a sealed ready track through Claim & build`. Closure: `agent-do manna submit --report … --revision 553e20f8c mn-72a933` was refused, `not a managed item (coordinator runs manna managed require mn-72a933 --check <name>)`, so the board cannot record SUBMITTED for this item as it stands. `done` was not run: this work order requires independent review and accepted agent-do-side review before completion is claimed. The item stays `in_progress` under claim `claude-971a7150aabc475f` with these receipts sealed; the reviewer closes it with `agent-do manna done mn-72a933` over the landed trailer commits, or a coordinator makes it managed and takes a submission.

### Remaining acceptance (not this lane's to claim)

1. Independent review of this submission, and agent-do-side review (mn-9b4359) accepted before end-to-end completion is claimed.
2. Installed/live acceptance: build and install Holy, open the Board on a board holding a paired ready track (after `agent-do manna handoff attach <track>` on a track with a claimable item), select the track row, Claim & build, confirm the dialog names the track, one worker opens whose first command is `agent-do manna claim <track>`, the track reads active while its items stay open until that worker claims them one at a time. No install, launch, screenshot, or live spawn was performed in this lane.
3. mn-8993cd: the two pre-existing link-suite failures above.

### Acceptance and close (2026-11-04 12:50 CST)

Erik accepted the submission ("accepted, close"). The claim-holder closes the item with `agent-do manna done mn-72a933` directly after this seal, pinned to the `manna assess` digest taken at that moment, over the landed trailer commits 553e20f8c (source) and 12f579714 (receipts). The installed/live acceptance pass is its own item, mn-d8daed `field check: Claim & build on a ready sealed track in the installed Holy — one track worker opens, no child workers (mn-72a933 acceptance)`, on track mn-9a97cc, because this lane was barred from install, launch, screenshots, and live worker spawns. agent-do-side review of mn-9b4359 is tracked on the agent-do board, not here. `.manna/` paperwork stays uncommitted for the orchestrator's chore(manna) commit: the board files also carry another lane's rows.

Lessons logged: 4 (new) | Decisions logged: 3 (new).
