---
workflow: 2
manna: mn-49c29a
track: null
source: Erik 2026-11-12 19:15 via drp-f5cc02ebc096; mn-705d1f source receipts; agent-do counterpart mn-67ea8d
base_commit: 8ff28eb27ffacaef8ac41e916658b37cb0362f0f
scope: 'field check: locate-first Board links locally and over SSH in under 2 seconds (owner: Erik; mn-705d1f)'
inputs:
- Erik 2026-11-12 19:15 via drp-f5cc02ebc096; mn-705d1f source receipts; agent-do counterpart mn-67ea8d
binding: sha256:f31bac6bf46c09647227be3acc71feb7c6eea11772936ab4f4a653ba91a4342f
---

# Handoff: field check: locate-first Board links locally and over SSH in under 2 seconds (owner: Erik; mn-705d1f)

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-49c29a
```

## Scope

field check: locate-first Board links locally and over SSH in under 2 seconds (owner: Erik; mn-705d1f)

## Inputs

- Erik 2026-11-12 19:15 via drp-f5cc02ebc096; mn-705d1f source receipts; agent-do counterpart mn-67ea8d

## Work order

Owner: Erik. Hands-on acceptance follow-up for mn-705d1f, filed under Erik's 2026-11-12 19:15 instruction in drp-f5cc02ebc096. The builder closes mn-705d1f on executed receipts. This field check remains open until Erik records the installed-app results; an automated pass does not count as this check.

Preconditions: use Holy source at or after ac5d3abd6, including the follow-up Actions fixture correction recorded in mn-705d1f's final return. On each execution host, verify `agent-do manna locate mn-705d1f --json` is available from agent-do b9e9ce6 or later. The remote producer version has not been inspected or deployed by the builder. Erik builds and installs through `scripts/build-holy-ghostty-core.sh verify`, the documented ReleaseLocal build, and `scripts/install-holy-ghostty.sh ReleaseLocal`, then opens the installed /Applications/Holy Ghostty.app. Do not infer that this item authorizes a worker to install, relaunch, push or open a PR.

1. Local single holder: from an existing session in agent-do, print and Command-click mn-705d1f after confirming locate reports exactly one holder, holy-ghostty. Measure physical click to the first visible canonical item id/title/type/status. Pass: holy-ghostty and mn-705d1f appear in under 2 seconds, the agent-do board never flashes or remains as the destination, no item is claimed and no worker starts. Full derived details may fill in afterward; record their separate latency. If registry membership changes, choose another confirmed single-holder id and record it.
2. No origin board: repeat the same link from an existing pane whose directory has no .manna board. Pass: same correct destination and under-2-second first item, no board is created at the origin.
3. Actual SSH host: in an existing remote session whose current board is not the holder, use that host's `manna locate` result to choose a single-holder id, then Command-click it. Pass: Host Link locates on that same remote host, shows the remote holder/item in under 2 seconds and never opens the viewing Mac's similarly named board. Record the host and producer version. If the producer is missing, record the visible failure and leave this check open; do not substitute a local lookup.
4. No holder: verify `agent-do manna locate mn-ffffffffffffffff --json` reports zero matches on the chosen host, then print and click that id (choose another valid absent id if necessary). Pass: a no-match answer appears in under 2 seconds, any unreadable-board coverage is stated, and no unrelated origin item is shown. Repeat on the SSH host.
5. Multiple holders: use an id that locate confirms is present on at least two registered boards. Pass: a chooser names every holder and its root; it does not silently pick the origin. Selecting a choice opens that board and item without claiming or dispatching. Record the locate result and chosen root.
6. Unreadable board: use an isolated test registry with 35 registered boards, one deliberately unreadable fixture ledger and one readable holder, or an existing naturally unreadable board. Do not damage a live board to create the condition. Pass: the readable item's canonical fields appear under 2 seconds and the unreadable board/reason remain visible beside the result. Record the fixture setup or actual failed root. If this setup is unavailable in the installed app, record this subcheck as pending; the existing automated fixture is supporting evidence only.

Record for each step: build commit, host, id, registered-board count, holder roots, physical-click-to-first-item or no-match duration, full-detail duration, observed board name/root, warning/chooser text, and unchanged claimant/no new worker. Builder evidence: `.dev/verification/mn-705d1f/`, with 0.665109-second real-estate handler-to-item and 0.703787-second 35-board unreadable fixture timings; these are not physical-click measurements.

This work uses the new locate-first expectations, superseding the old full-estate waiting behavior described by mn-bb14d8 (mn-8993cd's earlier field check). Do not use that older 35-100-second wait as a pass condition. A failed field check becomes a new defect with receipts; do not silently treat mn-705d1f's source closure as installed acceptance.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-49c29a`.
4. Commit with `Manna: mn-49c29a` and run `agent-do manna done mn-49c29a` only after the work is verified.
