---
workflow: 2
manna: mn-e158c8
track: mn-9a97cc
source: 'Erik conversation 2026-11-05: gold track rows, permanent TRACK label, completion progress, visibility in unfiltered Board and parent context when filtering'
base_commit: 5da47b3b240be5ea246a693a5c793a54b98d1f9d
scope: '[P1][BOARD] Make tracks unmistakable with gold rows, progress, and visible parent context'
inputs:
- 'Erik conversation 2026-11-05: gold track rows, permanent TRACK label, completion progress, visibility in unfiltered Board and parent context when filtering'
binding: sha256:936df7dd4aa384f3e62c38dfb0552bdfd8f675e98d398a16a6de1f8d4c149209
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
