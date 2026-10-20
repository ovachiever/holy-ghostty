---
workflow: 2
manna: mn-eb80f7
track: mn-eb7a80
source: null
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[P0][META] Cross-host title publish stamps default titles; Studio rows revert to ''Shell N'' and render ''Custom Coding'' with discovery locked out'
inputs: []
binding: sha256:f172ab2bfc3c5c9722e2efff6de2ea85733491c110b1d7150172368e0f4f646b
---

# Handoff: [P0][META] Cross-host title publish stamps default titles; Studio rows revert to 'Shell N' and render 'Custom Coding' with discovery locked out

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-eb80f7
```

## Scope

[P0][META] Cross-host title publish stamps default titles; Studio rows revert to 'Shell N' and render 'Custom Coding' with discovery locked out

## Inputs

- None declared.

## Work order

MacBook's Holy publishes 'Shell 84'/'Shell 85' with stamps onto Studio tmux registers (.publishLocal on empty register); Studio restore merges the stamped default over its discovered 'Holy Ghostty'/'Versova Research'; shouldApplyDiscoveredTitle then refuses forever. Identical stamps in both DBs. Receipts and merge rules in the work order.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-eb80f7`.
4. Commit with `Manna: mn-eb80f7` and run `agent-do manna done mn-eb80f7` only after the work is verified.

## Investigation receipts (2026-10-19, read-only session)


Filed 2026-10-19 from a read-only investigation (no code changed). Track: mn-eb7a80. Lineage: mn-56f896 (versioned notes/pins/titles, 542a1367f on 2026-10-06), 1a04ce38c (2026-09-26, discovery never overwrites the creation directory).

## Symptom
Rows Erik started in a project show "Custom Coding" in the left menu for a long time, or revert to it after a Holy restart, and never recover without a hand rename. Today's examples: `holy-shell-84-shell-9AF3A056` (claude, pane cwd `~/Custom-Coding/holy-ghostty`) and `holy-shell-85-shell-6CA42836` (codex, pane cwd `~/Custom-Coding/versova-research`).

## Measured cause
- Row name chain (`HolySessionRosterView.primaryTitle`): `rosterTitleOverride` (launch-spec title unless default/live-status/internal) → git repository name → folder of `workingDirectory` = `surfaceView.pwd ?? launchSpec.workingDirectory`. Since 1a04ce38c discovery never rewrites a recorded directory and nothing in a Holy pane emits OSC 7 (Claude Code 2.1.303 and Codex 0.163.0 binaries contain no `ESC ]7;`; Ghostty's zsh integration is not loaded inside the managed tmux), so the fallback stays "Custom Coding" and only the discovered title can rename a row.
- `shouldApplyDiscoveredTitle` returns false whenever `titleUpdatedAtMilliseconds != nil`. The stamp is written for any published title (`HolySession` publish path sets `HolyTmuxSessionMetadataClock.next` when nil), and `HolyTmuxSessionMetadataMerge.action` returns `.publishLocal` when the tmux register is empty and the local title is merely present — a default "Shell N" qualifies.
- Both 84 and 85 carried "Holy Ghostty" / "Versova Research" in `session_events` from Oct 16. Their launch specs now hold title "Shell 84" / "Shell 85" with `titleUpdatedAtMilliseconds` 1792245543863 / 1792245544021 (2026-10-17 13:59:03Z). The MacBook's Holy database (`ssh 100.102.213.43`, same path) has rows for the same tmux sessions, transport `eriks-mac-studio`, titles "Shell 84" / "Shell 85", **identical stamps**. The Studio's own roster never held "Shell 84" between creation and the first revert (first local event with that title: 2026-10-18T18:54:05Z, right after the 18:50 restore), so the MacBook published the stamp; the Studio's readopt merge (`HolySessionSupervisor.readoptedRecord` → stamped remote beats unstamped local) applied it.
- Fleet-wide: 34 of 35 live typed Studio sessions share a title stamp with a MacBook row; so far only 84 and 85 lost a good name, because the others were already named when the MacBook synced.
- Secondary (fixed 2026-10-16 by c05087dbc): before per-session inspection, the 15 s local refresh ran the whole fleet in one process under a 30 s cap and timed out at this fleet size, so only the 300 s converge renamed rows (Oct 9–15 Claude rows: 196–258 s; one >59 min). That error is visible only in the Hosts sheet.

## Work
1. Never publish a generated title as an edit: `isDefaultTitle`, `isInternalHolyTmuxTitle`, a folder-derived name, and the discovery-applied title must not receive a stamp; `.publishLocal` must require a user-authored title.
2. On merge, a stamped remote title that is a default/generated value must not beat a local non-default name; treat it as unstamped. Same rule for restore (`readoptedRecord`).
3. `shouldApplyDiscoveredTitle` must treat a stamped default title as renamable.
4. Repair: a one-time converge that clears stamps on default-valued registers so 84 and 85 regain their names without a hand rename (or a documented hand rename if Erik prefers).
5. Surface `localTmuxDiscoveryError` somewhere Erik sees it (roster footer or Sync line), since a silent discovery failure is what hid the earlier 300 s behaviour.

## Acceptance
- Tests for the merge table: (local "Shell 84" unstamped, remote "Shell 84" stamped) keeps discovery renames possible; (local "Holy Ghostty" unstamped, remote "Shell 84" stamped) keeps "Holy Ghostty".
- Live: `holy-shell-84-shell-9AF3A056` renders "Holy Ghostty" and `holy-shell-85-shell-6CA42836` renders "Versova Research" after one converge, with the MacBook's Holy running; the MacBook's tmux registers for Studio sessions no longer carry stamped "Shell N" values.
- A fresh typed session (cd into a project, start claude or codex) renames within two local refresh ticks on both machines, measured from `session_events`.
