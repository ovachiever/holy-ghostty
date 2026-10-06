---
workflow: 2
manna: mn-ede22a
track: mn-eb7a80
source: session_events rows 584641-584642; app log 2026-09-24 17:25:29.833
base_commit: 54fb6b58d3bcd289aef8411084d393826437a172
scope: '[P1][AUTOMATION][ROSTER] Spawn route records a session whose surface never initialized (engine OutOfMemory), preview says shell ready'
inputs:
- session_events rows 584641-584642; app log 2026-09-24 17:25:29.833
binding: sha256:42033e98d095278e8a9a0b0465b701cab05ded9291a665a04749855fa12b47c3
---

# Handoff: [P1][AUTOMATION][ROSTER] Spawn route records a session whose surface never initialized (engine OutOfMemory), preview says shell ready

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-ede22a
```

## Scope

[P1][AUTOMATION][ROSTER] Spawn route records a session whose surface never initialized (engine OutOfMemory), preview says shell ready

## Inputs

- session_events rows 584641-584642; app log 2026-09-24 17:25:29.833

## Work order

2026-09-24 17:25:29 local, receipts: scripts/holy-spawn-session.sh --runtime shell --initial-input ... created session row 42FCA2D4-09AF-4C33-A1D1-75220C10D6EF (origin automation, title worker mn-e9f9a9 spawn URL gate) with preview Interactive shell ready and phase completed; at 17:25:29.833 the engine logged embedded_window: error initializing surface err=error.OutOfMemory (fatal level, process holy-ghostty pid 1611, /usr/bin/log show --predicate process == holy-ghostty AND eventMessage CONTAINS OutOfMemory); no tmux session was created on socket holy; the roster row then carried attention conflict at session_selected and nothing else, so the record described a shell that never existed. Machine had 97 percent memory free and the app was at 1.11 GB RSS, so this is an allocation failure inside surface init, not system pressure; single occurrence in 10 hours of log. The initialInput was never delivered. Fix: (1) when surface init fails, the session row must say so (phase failed, attention needsUser, preview carrying the engine error) and never claim a ready shell; (2) automation spawn returns the failure to the caller (the URL route today returns nothing); (3) find why surface init can return OutOfMemory with free memory (Ghostty embedded_window path). Recovery used 09-24: tmux -L holy new-session -d -s <recorded name> -c <cwd> then send-keys the initial input; the app row became true once the tmux session existed.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-ede22a`.
4. Commit with `Manna: mn-ede22a` and run `agent-do manna done mn-ede22a` only after the work is verified.

## Report: 2026-10-06, Gate 3 response-contract scope boundary

Outcome: blocked before implementation. Canonical Manna claim succeeded for `codex-01a1122f1b6d7ab1`; incoming normalized seal matched `sha256:4770ca3aa165308d8c7b04d64692042a827166891616ee9095e6d03a7a544d85`. The live Manna description additionally requires surface-unavailable recovery on unlock and detached tmux creation before surface initialization. Those requirements remain open. No source change, product commit, test execution or installed acceptance is claimed for this child.

The parent gate states: "if a child needs a file outside them, stop and report instead of editing." Returning automation failure to the caller cannot be completed inside the listed Session/Supervisor/Workspace paths:

1. `macos/Sources/App/macOS/AppDelegate.swift:1676` handles the URL asynchronously through its confirmation sheet. At lines 1720-1723 it explicitly discards both the injected launch result and the production `createAutomatedHolySession` result. A corrected Workspace return value would still be lost here.
2. `macos/Sources/HolyGhostty/Automation/HolyAutomationURLGate.swift:330` has only refused/unsupported/prompted/confirmed/cancelled audit verdicts; the hook at line 365 has no caller completion contract. `scripts/holy-spawn-session.sh:164` ends with `open` of the URL. Its exit status confirms delivery to Launch Services, not session creation or initial-input delivery. Both the producer and caller need the same explicit completion contract while retaining the existing opt-in and confirmation gate. Merely logging a failure or adding a second script path would not fulfill this requirement.
3. Exact engine failure information is erased at `src/apprt/embedded.zig:1557`: the C surface constructor logs the Zig error and returns null. `macos/Sources/Ghostty/Surface View/SurfaceView_AppKit.swift:463` then stores only `Ghostty.Error.apiFailed`. The allowed Session code can detect a missing surface but cannot truthfully recover the original engine error text from that value.

Source diagnosis of the misleading memory label: `pkg/macos/video/display_link.zig:11-18` maps every non-success `CVDisplayLinkCreateWithActiveCGDisplays` status to `error.OutOfMemory`. `src/renderer/generic.zig:697-700` propagates that result when vsync is enabled, and the embedded surface ABI above logs it. This is a concrete non-allocation path to that message, consistent with the sealed locked-console receipt. No new runtime reproduction was performed, so the precise CoreVideo status for the historical occurrence remains unmeasured. Do not present the wording as proof of RAM exhaustion, or disable vsync merely to make the receipt green.

Within-scope continuation after the boundary is authorized: use the existing canonical detached-create builder before constructing the surface, preserve the real tmux identity and initial-input delivery state, mark an unavailable surface as failed/needs-user with truthful preview, and retry attachment on unlock without repeating session creation or input. `Tmux/HolyTmuxCommandBuilder.swift:60` currently exposes detached creation for local transport only; extending detached creation to SSH would require its own explicit scope authorization. It remains untouched, as do Restore, Archive, Board, Persistence and Database.

Needed next: authorize the production caller/response boundary in AppDelegate, Automation URL contracts and the spawn script; include the engine-to-AppKit diagnostic bridge if exact engine errors must reach the row. Then implement and execute focused detached-create, surface-failure/unlock and automation-result suites on throwaway sockets, followed by the coordinated installed locked-console pass. No substitute manual tmux creation, initial-input replay or alternate automation path was used.

Coord need: `mn-ede22a-spawn-result-scope`. Full live/visual acceptance is coordinated under `mn-04ad9c-executed-live-acceptance`. This child and the parent remain in progress, with Coord blocked. Lessons logged in the gate: 8 (new) | Decisions logged: 0 (new). New lesson: `les-7ba062`.
