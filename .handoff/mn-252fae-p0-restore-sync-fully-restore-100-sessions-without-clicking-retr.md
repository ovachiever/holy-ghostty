---
workflow: 2
manna: mn-252fae
track: mn-5db142
source: null
base_commit: 57fceab91f7ff6a8919d5a45682da9142028548e
scope: '[P0][RESTORE][SYNC] Fully restore 100 sessions without clicking Retry/Attach; derive the 30 s discovery and ssh bounds from the fleet'
inputs: []
binding: sha256:399322eaf4bf8ef8ffbcfb7d90d0ab52615101ac4ad0f19cc52a767c82c5ff78
---

# Handoff: [P0][RESTORE][SYNC] Fully restore 100 sessions without clicking Retry/Attach; derive the 30 s discovery and ssh bounds from the fleet

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-252fae
```

## Scope

[P0][RESTORE][SYNC] Fully restore 100 sessions without clicking Retry/Attach; derive the 30 s discovery and ssh bounds from the fleet

## Inputs

- None declared.

## Work order

Erik 2026-10-16: 'increase the timeouts to 60s for whatever is 30s and ssh increase too, whatever it takes to fully restore 100 sessions without having to click 20 of them retry and attach in restore.' Receipts from the Studio restore log (restore-runs.json, 2026-10-15 16:56 and 17:02 runs of 96 and 95 rows): 40 failed rows, 35 of them 'Holy host state mirror failed: OperationalError' (the launch-time SQLite mirror helper waits 1 s for the write lock while 4 concurrent restores, per-row persist(), and the retention worker hold it; app's own busy timeout is 5 s), 4 'can't find session' races, 1 'tmux did not report'. Studio log 2026-10-16 15:59:06: 'Retention deferred: database is locked'. MacBook has no restore-runs.json (restore is local-only); its remote discovery of the Studio times out at the 5 s converge cap and the 30 s fleet deadline every 5 minutes because the rich discovery script costs ~0.6 s/session at 81-101 sessions (last_discovered_at frozen 2026-10-09T01:20Z). Done when: a cold-boot Restore All of the full Studio fleet reports 0 failed rows in restore-runs.json; no bounding literal is introduced (bounds derive from measured per-session cost x fleet size or from an existing authority such as HolyDatabaseSchema.busyTimeoutMilliseconds); the MacBook's remote inventory of the Studio completes and stamps last_discovered_at.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-252fae`.
4. Commit with `Manna: mn-252fae` and run `agent-do manna done mn-252fae` only after the work is verified.

## Report: 2026-10-16, claude-f009a4b8feca4e74 in the primary checkout

Root cause, from the Studio's own `restore-runs.json` (runs of 2026-10-15 16:56 and 17:02, 96 and 95 rows): 40 failed rows, 35 of them `Holy host state mirror failed: OperationalError`, 4 `can't find session`, 1 `tmux did not report`. The launch-time journal helper (`HolyHostStateMirror`) waited 1 s for the SQLite writer lock (`sqlite3.connect(timeout=1)`; Python docs: OperationalError when the wait expires) while four concurrent restores, a `persist()` per restored row, and the retention worker held it; `|| exit 1` then killed the session, and the in-pane bootstrap's own mirror killed the pane (the `can't find session` rows). The app's own writers wait `HolyDatabaseSchema.busyTimeoutMilliseconds` (5 s) and still logged `Retention deferred: database is locked` at 15:59 on 2026-10-16. Nothing in the restore path failed on ssh or a discovery deadline.

Changes:

- `HolyHostStateMirror` carries `busyTimeoutSecondsArgument` (the app's writer authority, no literal in the python) as a positional argument; `HolyAgentStateBridge`'s hand-built snapshot call passes the same.
- `HolyTmuxCommandBuilder`: both mirror sites are best effort (`|| true`); the ownership stamp stays fatal. The one-second agent-state monitor repeats the same sync, so a skipped journal self-heals.
- `HolyRemoteTmuxDiscoveryService`: converge-over-SSH and the Hosts detail pass (local and remote) inspect one session per bounded process, up to `HolySSHAdmissionLimits.discoveryInspectionWidthPerHost` (control slots minus the lifecycle reserve) at a time; the Hosts deadline bounds SSH admission and each inspection, never the fleet. The whole-fleet remote runner is gone.
- `HolySSHTransportManager`: named lane constants; the master's keepalive tolerance equals the interactive lanes' (15 s x 4) instead of 15 s x 2, so a keepalive miss on the master no longer tears down every multiplexed surface first. The agent-state monitor's remote connect bound references the control lane constant instead of 1 s.

Suites (from `macos/`, serial, `-skip-testing:GhosttyUITests`): HolyHostStateMirrorTests, HolyHostStateMirrorLockTests, HolyTmuxCommandBuilderTests, HolyRestoreDetachedCreateTests, HolyHostsDiscoveryTests, HolyRemoteTmuxDiscoveryTimeoutTests, HolyConvergeKeyTests, HolyConvergePlannerTests, HolySSHTransportManagerTests, HolySSHTransportKeepaliveTests, HolyTmuxCommandFlagTests, HolyTmuxSessionMetadataSyncTests, HolyTmuxModelStatusTests, HolyMannaBoardActionsTests, HolyRemoteAgentStateBridgeServiceTests. `xcresulttool get test-results summary`: 142 total, 141 passed, 1 failed (the new builder test's own separator; fixed) then 5 total, 5 passed on the rerun. New discriminating tests: a 2 s held writer lock is outwaited; the mirror is best effort in the launch script and in the bootstrap; 43 inventoried sessions produce 43 detail processes; remote parity with the 55-session local sweep; inspections overlap within the admission width; master and lanes share one keepalive authority.

Installed via `scripts/install-holy-ghostty.sh` and launched by path at 16:25:20. The Studio console was locked (`CGSSessionScreenIsLocked` true, 4035 s since local input), so the app has no window and ran no sweep; live sweep and restore receipts are the field checks mn-ffc2a4 (Studio cold-boot Restore All, 0 failed rows) and mn-b6f422 (MacBook inventory stamps `last_discovered_at`). Residue to re-measure there: the `tmux did not report the restored session after creation` row.
