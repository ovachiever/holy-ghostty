---
workflow: 2
manna: mn-0a8206
track: mn-eb7a80
source: null
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[P0][STATE] Codex sessions hosted by the app-server daemon never reach the agent-state register (sleeping orb while working)'
inputs: []
binding: sha256:b5c3538cb352ccf867ae8c80094bbaf522f104798d048e22b7da05d5f281a3f9
---

# Handoff: [P0][STATE] Codex sessions hosted by the app-server daemon never reach the agent-state register (sleeping orb while working)

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-0a8206
```

## Scope

[P0][STATE] Codex sessions hosted by the app-server daemon never reach the agent-state register (sleeping orb while working)

## Inputs

- None declared.

## Work order

Hand-typed codex (0.163.0) attaches to the shared daemon whose inherited TMUX_PANE (%97) is dead; agent-state-hook.sh exits 0, pane %105 has no registers, the roster shows sleeping while the scraper says working. Resolve the pane without TMUX_PANE, or keep user launches in-process. Receipts in the work order.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-0a8206`.
4. Commit with `Manna: mn-0a8206` and run `agent-do manna done mn-0a8206` only after the work is verified.

## Investigation receipts (2026-10-19, read-only session)


Filed 2026-10-19 from a read-only investigation (no code changed). Track: mn-eb7a80. Related: mn-e13961 (harness protocol), mn-0c02d9 (added `--no-daemon` to Holy's unattended Codex launches on 2026-10-07).

## Symptom
Erik's Codex row "Holy Ghostty" (tmux `holy-shell-81-shell-61AC5847`, pane `%105`) renders the sleeping "z" orb while the pane prints `• Working (1m 59s • esc to interrupt)`. No working orb, no unread green on finish.

## Measured cause
- Pane `%105` runs `node …/bin/codex` (codex-cli 0.163.0) **without** `--no-daemon`; it is a client of `codex app-server` (pid 72154, parent `codex app-server daemon pid-update-loop` pid 37293, both started 2026-10-15 21:33–21:38).
- `ps -E` on both daemon pids: `TMUX=/private/tmp/tmux-501/holy,82183,97 TMUX_PANE=%97`. `tmux display-message -p -t %97` fails: the pane is gone. The durable mirror shows the last Codex claims landing on `holy-shell-97-shell-E530F3FD` (the daemon's birth pane) on Oct 15.
- `agent-state-hook.sh` (v6) runs inside the daemon for every daemon-hosted session, reads `$TMUX_PANE`, cannot find a Holy owner, and `exit 0`s before any register write. Pane `%105` has empty `@holy_agent_state_v1`, `@holy_agent_last_used_v1`, `@holy_agent_last_finished_v1`; `host_indicator_state` has no row for the session.
- `HolySessionIndicatorPolicy.kind(for:)` reads hook lifecycle only ("Screen redraws cannot renew an expired hook lease"); with no user-prompt register `lastUsedAt` is `.distantPast`, so the row falls to `.sleeping`. Meanwhile `session_events` records the screen scraper's phase `working` every ~18 s for the same row (`session_runtime_updated`, evidence `Working (10m 33s`).
- Holy's own worker and restore launches already pass `--no-daemon` (`HolyRestoreCommandBuilder.codexUnattendedLaunchOverrides`) and their panes do carry registers (48 `v1|codex|` registers in the fleet, all on holy-worker/no-daemon panes).

## Work
Pick one and land it with tests:
1. **Pane resolution that does not depend on `TMUX_PANE`.** The Codex hook payload carries `session_id` (thread id) and the daemon knows the cwd. Resolve the pane by matching `@holy_harness_identity_v1` (thread id, written by the notify adapter / SessionStart) or, before identity exists, by `pane_current_path` + `@holy_runtime`/foreground `codex` process. Refuse when ambiguous (two panes, same thread) and log once.
2. **Keep hand-typed Codex in-process.** Holy's New Session sheet, templates, and the Codex-oriented quick launch add `--no-daemon`; document for Erik an alias for sessions he types himself. This leaves the ChatGPT desktop app and any other daemon client unattributed.
3. **Consume the daemon protocol** (thread/status/changed, turn/started, turn/completed) and attribute by thread id. Largest change; the attach handshake was unverified on 2026-10-07.

## Acceptance
- A `codex` typed by hand into a Holy shell row (no flags) shows the working orb within one monitor tick of the first tool call and unread on turn end; `tmux show-options -p -t <pane>` shows `@holy_agent_state_v1` with source `codex` on **that** pane.
- A second daemon-hosted Codex in another pane does not steal or share the first pane's state.
- `ps -E` on the daemon may still say a dead `TMUX_PANE`; Holy must not care.
