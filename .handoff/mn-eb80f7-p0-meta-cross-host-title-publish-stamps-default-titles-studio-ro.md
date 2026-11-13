---
workflow: 2
manna: mn-eb80f7
track: mn-eb7a80
source: null
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[P0][META] Cross-host title publish stamps default titles; Studio rows revert to ''Shell N'' and render ''Custom Coding'' with discovery locked out'
inputs: []
binding: sha256:e2cf5a7f23a13fa97b8bf52d745d499c6b631a26ec1cdec2240e1753e7eb0e18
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
- Both 84 and 85 carried "Holy Ghostty" / "Versova Research" in `session_events` from Oct 16. Their launch specs now hold title "Shell 84" / "Shell 85" with `titleUpdatedAtMilliseconds` 1792245543863 / 1792245544021 (2026-10-17 13:59:03Z). The MacBook's Holy database (`ssh <macbook>`, same path) has rows for the same tmux sessions, transport `eriks-mac-studio`, titles "Shell 84" / "Shell 85", **identical stamps**. The Studio's own roster never held "Shell 84" between creation and the first revert (first local event with that title: 2026-10-18T18:54:05Z, right after the 18:50 restore), so the MacBook published the stamp; the Studio's readopt merge (`HolySessionSupervisor.readoptedRecord` → stamped remote beats unstamped local) applied it.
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

## Builder return: 2026-11-12 (America/Chicago)

Implementation and focused validation are complete. **Live acceptance remains
pending; mn-eb80f7 stays in_progress.** Claim owner:
`codex-01a1d2b331bc7f20`. The initial claim succeeded, and canonical Manna state
matched the dispatch binding
`sha256:a4d000e653f28b68007b0b2921ca7ea3d919c236bab2bc86584c3381ba6c6281`.
Manna lint reported only the pre-existing held filename-order finding for this
item, with no missing, unsealed or changed-content finding. The nearest
repository guidance was `../AGENTS.md`, together with the supplied global
AGENTS instructions and this work order.

Source commit on primary main:
`7a92710c7` (`fix(metadata): keep generated titles out of cross-host edits`),
with exact trailer `Manna: mn-eb80f7`. The isolated build lane is
`/Users/erik/Custom-Coding/holy-ghostty-mn-eb80f7`, branch
`fix/mn-eb80f7-title-authorship`, source commit `bd43d5a78`.
It started from `8ff28eb27` and fast-forwarded to `15e02daf5` to include the
committed quiet-run attribution tooling before final validation. Only
documentation and board commits separated that base from primary main at
integration. SHA-256 verification confirmed all nine delivered source/test
files match the executed lane. Other workers' edits and board records were
preserved. No push or pull request was made.

### Delivered behavior

- Title merge and payload creation require an existing edit stamp on a
  non-generated title. An empty host register no longer causes a default,
  folder-derived or discovery-applied local name to acquire a stamp.
- Shared live/restore merge ignores stamped generated remote names as edit
  authority and clears corresponding local stamps. Discovery can replace a
  stamped default immediately. Workspace attachment cannot replace its
  discovered project name with the contaminated register. Readoption also
  adopts a current discovery name when the archived name is a default.
- Convergence queues repair through the existing local metadata command and
  remote Host Link `metadata.compareAndSet` operation. The exact observed
  generated title/stamp pair must still match inside tmux's command queue
  before the versioned pair is unset. Retries accept an already empty pair;
  a concurrent rename is preserved. Host Link reconciliation distinguishes
  unapplied, applied and superseded repair intents. Notes, pins, legacy title
  fallback and seen state are preserved. There are no manual database or
  register edits and no separate repair script.
- A small roster status view observes `HolyHostsPresentation` directly and
  shows the local discovery error under Sync. Selecting it opens Hosts.
  Discovery publications do not invalidate the whole roster.
- Existing meaningful non-default stamps retain their prior authority.
  Historical records do not identify whether such old names were manually
  authored; this repair does not guess and discard them. Newly discovered
  names never receive a stamp. The deterministic migration targets generated
  defaults and internal Holy tmux names, including the two reported rows.

### Executed verification

Compact evidence is retained in primary
`.dev/verification/mn-eb80f7/`. Full xcresult bundles and build products remain
under the isolated lane's identically named `.dev/verification/mn-eb80f7/`.
These are repository evidence, not Transfer deliveries.

The supported importer accepted the existing CI ReleaseFast core archive;
`scripts/build-holy-ghostty-core.sh verify` exited 0. Core input fingerprint:
`df28bebb6ebfe4a473978513324c78da1f5148e4952f7f59d53e3806f7781141`.

From the isolated lane:

```bash
python3 scripts/test-holy-quiet-host.py \
  --output .dev/verification/mn-eb80f7/focused-02-attributed \
  --derived-data .dev/verification/mn-eb80f7/DerivedData \
  -- -testPlan HolyQuiet \
     -only-testing:GhosttyTests/HolyTmuxSessionMetadataSyncTests \
     -only-testing:GhosttyTests/HolySessionMetadataLifecycleTests \
     -only-testing:GhosttyTests/HolyDiscoveredWorkingDirectoryTests \
     -only-testing:GhosttyTests/HolySessionPresentationChurnTests \
     -only-testing:GhosttyTests/HolyHostsRestoreTests
```

The runner executed **xcodebuild test**, not build-for-testing. Xcode and
runner both exited 0. Xcode summary: **81 tests passed, 0 failed, 0 skipped**.
The final receipt records 218 focus samples with 0 changes, 40 pasteboard
samples with 0 transitions, equal before/after hashes, audit ready, and
0 test-host pasteboard mutation-API calls. The console was locked
(`com.apple.loginwindow`); this is not an unlocked visual acceptance receipt.

The earlier `focused-01` run is retained: 79 tests passed with 0 skips and
Xcode exit 0, but wrapper exit 1 because the clipboard hash changed. Focus
did not change. That runner could not attribute the clipboard change, and
its cause remains unproven. The worker preserved the red receipt, coordinated
the test window with mn-6a7ad2, adopted committed attribution tooling, added
the final restore coverage, and then executed the final run above. The final
green receipt does not erase the first failure or claim to identify its cause.

```bash
python3 -B -m unittest discover -s macos/Tests/HostLink -p 'test_operations.py' -v
/usr/bin/python3 -B -m unittest discover -s macos/Tests/HostLink -p 'test_operations.py' -v
```

Both executed **17 tests, all passed**, exit 0. Coverage includes actual
private tmux fixtures, idempotent cleanup, lost-reply reconciliation, rejection
of non-generated reset requests, and a real external rename inserted between
the helper's precondition read and its tmux compare/unset.

```bash
xcodebuild -project macos/Ghostty.xcodeproj -scheme Ghostty \
  -configuration ReleaseLocal \
  -derivedDataPath .dev/verification/mn-eb80f7/DerivedData \
  SYMROOT=/Users/erik/Custom-Coding/holy-ghostty-mn-eb80f7/.dev/verification/mn-eb80f7/ReleaseBuild \
  build
```

Exit 0, **BUILD SUCCEEDED**. This compiles the production configuration; it is
not test execution or installed acceptance. The executed test receipt is the
separate run above. No installed-app launch, install, screenshot or live
coding-session spawn was performed. Only the focused suites' isolated test
hosts, viewers and scratch tmux servers ran.

`git diff --check` passed. SwiftLint with `macos/.swiftlint.yml` on the seven
touched Swift files exited 0 with two pre-existing warnings, no new warnings:
`HolySession.swift` function parameter count and `HolySessionSupervisor.swift`
large tuple. Strict mode exits 2 for those same warnings. Linting unchanged
HEAD copies under the identical rules reproduced both; baseline and changed
receipts are retained. No rule suppression or unrelated refactor was added.

### Required coordinated acceptance

Do not mark done until the original live criteria are recorded on the final
installed candidate. Coordinate the installation/test window with Erik and
the active coordinator; this builder did not install or launch either app.

1. Both Macs must run a candidate containing `7a92710c7`. Keep the MacBook's
   Holy running while the Studio converges. An older client still has the
   original default-publishing bug and is not a valid fixed-client test.
2. Through the normal Sync path, verify
   `holy-shell-84-shell-9AF3A056` renders **Holy Ghostty** and
   `holy-shell-85-shell-6CA42836` renders **Versova Research** after one
   converge. Inspect the owning Studio registers as seen from both hosts;
   they must no longer carry stamped Shell N values. If these historical
   sessions are absent, record that fact and agree the replacement live
   reproduction with Erik rather than inventing a pass.
3. In the coordinated window, create the fresh typed project session through
   the normal product path, start Claude or Codex, and measure both machines'
   `session_events`: project name within two local refresh ticks. Preserve
   timestamps, session identity and host for the receipt.
4. Check the local-discovery failure line in the roster and its Hosts action
   in the coordinated visual pass. Record the final candidate revision and
   the verified behavior. No manual register cleanup substitutes for Sync.

Lessons logged: **4 (new)** (`les-d8e2ad`, `les-529196`, `les-094778`,
`les-70ac8c`) | Decisions logged: **1 (new)** (`dec-5606a0`).
