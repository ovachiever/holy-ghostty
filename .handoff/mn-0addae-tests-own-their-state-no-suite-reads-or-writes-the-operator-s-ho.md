---
workflow: 2
manna: mn-0addae
track: mn-94da98
source: 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
base_commit: c2f5843d91adb2b2e700959de7502a20587919ec
scope: 'Tests own their state: no suite reads or writes the operator''s home, crash folder or live host-link markers'
inputs:
- 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
binding: sha256:e0cd112c0ce872a8967979e9ddeb6e22f6eba3997bedb07ae3115f7410a0dcaa
---

# Handoff: Tests own their state: no suite reads or writes the operator's home, crash folder or live host-link markers

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-0addae
```

## Scope

Tests own their state: no suite reads or writes the operator's home, crash folder or live host-link markers

## Inputs

- agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation

## Work order

Found 2026-11-12: three test_journal.py tests failed because the real ~/.holy-host-link held cleanup-blocked-<boot> (dated 2026-11-11 10:13, unresolved child pid 22002), and app-hosted crashes wrote reports into the operator's ~/.local/state/ghostty/crash. The journal fixture now uses a private HOME; audit the remaining HostLink Python suites and the app-hosted fixtures for the same reach and give each a private root. Separately decide what the operator should do about the real marker, which by holy_host_agent.py blocks host-link mutations on this machine until reboot. Verification: the full Python and app suites pass with a planted cleanup-blocked marker in the real directory, and leave no new file under the operator's home.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-0addae`.
4. Commit with `Manna: mn-0addae` and run `agent-do manna done mn-0addae` only after the work is verified.


## Continuation: 2026-11-12 Python isolation committed; app half blocked

Coordinator drop `drp-e164c3bcac5c` at
`.dev/coord-replies/2026-11-12-mn-0addae-prefs-boundary.md` directs: commit the
verified Python half, do not build a process-level preferences workaround,
block this item on mn-26f18f, seal and release without closing. The dedicated
account decision remains with Erik. No account or VM was created.

### Delivered Python portion

Commit `2cbf04459` (`Manna: mn-0addae`) gives the Python test process a private
HOME, Foundation-home environment, XDG roots, shell startup directory and
agent-do state root under `.dev/host-link-test-homes/`. It removes inherited
operator database and model-tool home overrides before production helpers
are imported. Default helper and tmux fixtures receive separate private homes;
explicit fixture homes remain supported. Standalone bootstrap tests import the
same boundary. The SSH lab uses its own home/state roots for its local tmux,
sshd and remote command environment, and disables user SSH rc execution.
The static source-ownership suite reads repository source only. Existing
fixture-specific journal, bridge, creation, cleanup, notify and database roots
remain intact. No production Host Link cleanup implementation was changed.

Executed validation, never build-only:

- `/usr/bin/python3 -B -m unittest discover -s macos/Tests/HostLink -p test_agent.py -v`:
  20 passed, zero failed. `.dev/mn-94da98/mn-0addae-python-focused/`.
- `/usr/bin/python3 -B -m unittest discover -s macos/Tests/HostLink -p 'test_*.py' -v`:
  Python 3.9.6, 148 passed in 101.372 s, zero failures/skips.
- `python3 -B -m unittest discover -s macos/Tests/HostLink -p 'test_*.py' -v`:
  Python 3.15.2, 148 passed in 95.856 s, zero failures/skips. Existing resource
  warnings are preserved in the log. These two runs precede the final SSH
  startup-environment refinement, which received the focused checks below.
- `PYTHONPATH=macos/Tests/HostLink /usr/bin/python3 -B -m unittest test_pane_pool.PanePoolTests -v`:
  nine existing tests passed; the added environment probe failed because macOS
  printenv returned only its first requested variable. This test-probe defect
  was corrected to query the named variables through Python, without changing
  the SSH behavior or weakening the expected values. Failed receipt retained
  in `.dev/mn-94da98/mn-0addae/ssh-focused/`.
- The corrected `test_pane_pool.PanePoolTests.test_ssh_lab_owns_remote_home_and_startup_environment`
  passed on both `/usr/bin/python3` and `python3`, with the same PYTHONPATH,
  `-B -m unittest` and `-v`. Final guarded receipt:
  `.dev/mn-94da98/mn-0addae/ssh-fixed-guarded/`, 10 focus samples, zero changes,
  matching pasteboard hashes. A prior standalone system-Python corrected
  probe also passed in `ssh-fixed/`.

The two full Python runs used an approved temporary valid host-wide cleanup
marker in `/Users/erik/.holy-host-link/`, naming the live acceptance wrapper
PID so automatic reconciliation could not clear it as dead. Receipt:
`.dev/mn-94da98/mn-0addae/python-acceptance/`. Both runs exited zero with the
marker present. There were 962 frontmost samples at 0.2 seconds, zero changes,
no abort, loginwindow frontmost (locked console), and identical SHA-256 hashes
before/after. Only hashes were stored, in mode-0600 receipts. The planted
marker was moved to that evidence directory as `planted-marker.json` immediately
after execution; its real-directory path is absent and its path claim released.
The existing `set-aside-20261112-cleanup-blocked-C0FCC3C1-2898-43E4-9323-628C2DD2EB69`
was unchanged, including its recorded metadata and hash.

The targeted before/after manifest covers 116 paths under Host Link state,
Ghostty crash/config roots, debug app database storage and app preferences.
No path was added or removed. Host Link directory metadata changed from our
explicit marker creation/removal. The live debug database and its directory
changed during both Python and app observation windows; concurrent operator
app activity prevents attribution. Do not describe this as an exhaustive
whole-home trace or proof that all operator state was unchanged.

### App candidate rejected and archived

One guarded focused `xcodebuild test` executed from primary main via:

```sh
python3 scripts/test-holy-quiet-host.py --output .dev/mn-94da98/mn-0addae-app-focused --derived-data .dev/mn-94da98/DerivedData-mn-0addae -- -testPlan HolyQuiet -only-testing:GhosttyTests/HolyTestEnvironmentTests -only-testing:GhosttyTests/HolyHostsRestoreTests -only-testing:GhosttyTests/ConfigTests
```

80 tests executed: 79 passed, one failed, zero skipped, Xcode exit 65.
`HolyTestEnvironmentTests.homeDatabaseDefaultsAndCrashRootsBelongToTheTestRun`
failed at line 28 because the native UserDefaults.standard write did not
produce its plist in the private home. HOME, Foundation home, database paths
and the configured crash-state root assertions passed, but the change was not
a complete storage boundary. Strict SwiftLint on the three candidate Swift
files had passed; compilation is not acceptance.

The guarded receipt records 305 focus samples, zero changes, no abort,
loginwindow/locked console, 56 pasteboard samples, zero transitions and zero
test-host mutation API calls. Before/after SHA-256 hashes match. The debug
preferences plist's content hash was unchanged, but inode/mtime changed during
the run. A daemon/account-based preferences resolver is a leading hypothesis,
not a verified mechanism on this machine. Two standalone private-seed native
preferences probes failed their read prerequisite and attempted no preference
write. Their evidence is in `preferences-probe/`; no unsupported flag or
alternate preferences backend was retained.

Only this worker's app candidate was archived in
`.dev/mn-94da98/mn-0addae/app-candidate/` and reversed from main.swift and the
runner, returning those shared files to their committed versions. New Swift
candidate files are archived there too. No second Xcode launch occurred and
no full app acceptance was run for this item. The optional extra focused run
in the coordinator reply was not needed or used.

### Remaining boundary and marker decision

The committed app test path still has no proven private account boundary.
`UserDefaults.standard` can address
`~/Library/Preferences/org.holyghostty.app.debug.plist`; default
HolyDatabasePaths can address
`~/Library/Application Support/org.holyghostty.app.debug/HolyGhostty/`;
core crash storage can address `~/.local/state/ghostty/crash`; app/helper
fixtures without an explicit private root can still resolve operator config
and Host Link state. These are source-backed reachable paths, not a claim
that every path was written during this run. The observed database changes
remain unattributed. Full application state isolation and planted-marker
app acceptance remain required after mn-26f18f's isolation decision.

Leave the pre-existing set-aside marker as evidence. The original work-order
statement that only reboot can recover is superseded by the current production
cleanup policy: absent/reused processes and empty groups reconcile with an
archived record; uncertain/live evidence stays blocked until explicit reviewed
Unlock through Hosts > Cleanup Blocks or the concrete file-backed helper's
supported cleanup command. Do not restore, delete or manually rewrite the
set-aside marker. No existing active blocker was present before our fixture.

This item remains OPEN, blocked by mn-26f18f, and is released for continuation.
Do not mark it done from the Python pass. No installs, push, PR, installed-app
launch, screenshots or HolyInteractive run occurred. New lessons this lane:
2 total (`les-ab0c28`, `les-c9d690`); new decisions: 1 (`dec-1beb3d`).
