---
workflow: 2
manna: mn-0c02d9
track: mn-eb7a80
source: Erik screenshot 2026-10-07 15:02 + this session's process/log/DB receipts
base_commit: 3baeafb584e0a373c46cda4d485003d95a6230eb
scope: '[P1][CODEX] Unattended Codex launches run with --no-daemon: restore resumes and board workers stay in-process'
inputs:
- Erik screenshot 2026-10-07 15:02 + this session's process/log/DB receipts
binding: sha256:86fadf1d10fd173b98a2c31ddf7f63750b327cd0c540e5273fb8edf5fee652ed
---

# Handoff: [P1][CODEX] Unattended Codex launches run with --no-daemon: restore resumes and board workers stay in-process

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-0c02d9
```

## Scope

[P1][CODEX] Unattended Codex launches run with --no-daemon: restore resumes and board workers stay in-process

## Inputs

- Erik screenshot 2026-10-07 15:02 + this session's process/log/DB receipts

## Work order

Since 2026-09-26 Codex attaches sessions to a shared, hourly-auto-updating app-server daemon. Verified 2026-10-07: (1) the 0.161.0 daemon turned api_key_model_discovery on while every CLI here (0.157.1 homebrew = Holy restore/dispatch binary, 0.160.1 nvm) defaults it off, so a resume sat on the 3-option 'Background server has incompatible feature settings' menu with Cancel preselected (sibling of the 2026-09-26 update-prompt stall); (2) the daemon runs hooks and notify itself with ONE inherited TMUX_PANE (the pane that spawned it), so a daemon-hosted pane's state lands on another pane or nowhere (pane %89 holy-shell-49 ran a full turn 10:59-11:00 and Holy recorded nothing: empty registers, NULL harness_session_id). Fix: add --no-daemon to HolyRestoreCommandBuilder.codexUnattendedLaunchOverrides (shared by restore resumes and HolyMannaWorkerProfile.launchArguments). Receipts: 0.157.1 and 0.160.1 parse the flag; 0.154.0 rejects it. Acceptance: focused suites pass (HolyRestoreCommandBuilderTests, HolyRestoreExecutableDiscoveryTests, HolyArchiveFederationTests, HolyMannaBoardActionsTests, HolyRestoreEngineTests); install + relaunch; a new Holy-launched codex worker shows its own codex-code-mode-host child and no daemon socket.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-0c02d9`.
4. Commit with `Manna: mn-0c02d9` and run `agent-do manna done mn-0c02d9` only after the work is verified.

## Implementation receipt, 2026-10-07

Change: `HolyRestoreCommandBuilder.codexUnattendedLaunchOverrides` is now `["--config", "check_for_update_on_startup=false", "--no-daemon"]`. Restore resumes (`HolyRestoreCommandBuilder.resumeArguments`) and board workers (`HolyMannaWorkerProfile.launchArguments`) share the constant, so both paths carry the flag. Doc comments in the builder and `HolyMannaBoardWorker.swift` record the daemon receipts.

Flag receipts (live binaries, `codex --config check_for_update_on_startup=false --no-daemon resume --help`): /opt/homebrew/bin/codex 0.157.1 parses; nvm v22.23.2 codex 0.160.1 parses; nvm v22.16.0 codex 0.154.0 rejects ("unexpected argument '--no-daemon'"). MacBook /opt/homebrew/bin/codex is 0.160.1.

Executed tests (not build-for-testing): `xcodebuild test -project macos/Ghostty.xcodeproj -scheme Ghostty -destination 'platform=macOS' -parallel-testing-enabled NO -skip-testing:GhosttyUITests -only-testing:GhosttyTests/{HolyRestoreCommandBuilderTests,HolyRestoreExecutableDiscoveryTests,HolyArchiveFederationTests,HolyMannaBoardActionsTests,HolyRestoreEngineTests}` → "Test run with 113 tests in 5 suites passed after 6.906 seconds", `** TEST SUCCEEDED **`. Bundle: .dev/mn-0c02d9/test.xcresult. Log: .dev/mn-0c02d9/test.log.

Install: `scripts/install-holy-ghostty.sh` → `** BUILD SUCCEEDED **`, `Installed /Applications/Holy Ghostty.app` (log .dev/mn-0c02d9/install.log); the installed binary contains the `--no-daemon` string; relaunched by path with `open "/Applications/Holy Ghostty.app"` at 15:58.

Live acceptance (a Holy-launched codex session shows its own codex-code-mode-host child and no daemon socket) needs a real launch and is filed as field check mn-7ec08d.

Not changed: user-started sessions (templates, New Session sheet, hand-typed `codex resume`) keep Codex's defaults and still attach to the shared daemon, so their hook attribution remains subject to the daemon's inherited TMUX_PANE.
