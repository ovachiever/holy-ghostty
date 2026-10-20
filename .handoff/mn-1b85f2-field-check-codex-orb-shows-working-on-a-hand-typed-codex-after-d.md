---
workflow: 2
manna: mn-1b85f2
track: mn-eb7a80
source: null
base_commit: b7142e80ac41eec0688f4c8de4a9abe1323234b8
scope: 'field check: Codex orb shows working on a hand-typed codex after daemon off (Studio + MacBook, 2026-10-20)'
inputs: []
binding: sha256:16185694d8b7eca121bee2811143f99335ee75952d2e2a60131bb6ab93f24618
---

# Handoff: field check: Codex orb shows working on a hand-typed codex after daemon off (Studio + MacBook, 2026-10-20)

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-1b85f2
```

## Scope

field check: Codex orb shows working on a hand-typed codex after daemon off (Studio + MacBook, 2026-10-20)

## Inputs

- None declared.

## Work order

Erik confirms in the installed Holy that the roster row for a hand-typed codex (holy-shell-81, pane %105, resumed in-process on 2026-10-20 08:56) shows the working throbber while Codex works and the usedToday orb afterwards, instead of the sleeping z. Depends on daemon_auto_start=false in ~/.codex/config.toml on both machines.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-1b85f2`.
4. Commit with `Manna: mn-1b85f2` and run `agent-do manna done mn-1b85f2` only after the work is verified.

## Receipts (agent, 2026-10-20 08:49–08:58 CDT)

- Erik's ruling: "turn off the background daemon and go no daemon permanently for codex so holy works again".
- Config: `codex features disable daemon_auto_start` (codex-cli 0.163.0) added exactly one line, `daemon_auto_start = false`, under `[features]` in `~/.codex/config.toml` on the Studio (backup: scratchpad `config.toml.before-daemon-off`, sha256 c7d41d1a…) and on the MacBook (`~/.codex/config.toml.before-daemon-off-2026-10-20`, sha256 221e716a…). Holy's guarded marker line (`com.holyghostty.codex-notify-config.v3`) and the `notify` line are untouched; Holy's writer (`HolyCodexNotifyConfiguration`) only recognises its own block and preserves the remainder byte-for-byte.
- Effective state: `codex features list` reports `daemon_auto_start stable false` for 0.163.0 (nvm) and 0.157.1 (/opt/homebrew) on the Studio and 0.163.0 on the MacBook; the MacBook has never had an `app-server-daemon/` directory.
- Probe 1 (feature disabled by flag, daemon still running): TUI core 65990 spawned its own node_repl/unified-computer-use children and no new app-server process appeared, i.e. in-process; daemon-hosted TUIs (77095, 82701) had no children.
- Daemon stop: `codex app-server daemon stop` at 08:54:15 removed `daemon.pid` and pid 72154; `daemon version` now fails to connect. The `pid-update-loop` updater (pid 37293, since Oct 15 21:33) survived the stop and was SIGTERMed; no `app-server --listen`, `pid-update-loop`, or `managed-daemon` process remains.
- Probe 2 (plain `codex`, no flags, after the stop): core 14417 in-process with its own MCP children; no daemon or updater spawned; `daemon version` still fails to connect.
- Both hand-typed TUIs were already showing `Reconnecting to server…` before the stop (%105 for 17m50s, %99 for 95h57m). They were SIGTERMed at 08:55:55 and resumed in their own panes at 08:56:40: `codex resume 01a15511-27cc-74a2-8dca-e6b50ea9d8e2` (%105, holy-ghostty) and `codex resume 01a14500-d440-79d1-b205-30b30363b92b` (%99, versova-research). Both cores (85170, 85203) carry `TMUX_PANE=%105` / `%99` and `rpc.transport="in-process"` in codex `logs_2.sqlite`.
- Registers on %105/%99 are still empty: Codex logged no `hook/started` for a resume (Holy's worker panes launched with `codex resume --no-daemon` on Oct 15 also hold only `user-prompt`/`turn-finished` reasons), so the first register lands at Erik's first prompt. That is this field check.

## Acceptance

1. Type a prompt into the holy-ghostty Codex row (holy-shell-81, pane %105). While Codex works the roster orb shows the working throbber, not the sleeping z.
2. After the turn ends the row shows the used-today orb; `tmux -L holy display-message -p -t %105 '#{@holy_agent_last_used_v1}'` carries `|user-prompt`.
3. `ps -ax | grep 'app-server --listen'` stays empty afterwards (no daemon came back).
