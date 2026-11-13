---
workflow: 2
manna: mn-4bce42
track: null
source: Erik, 2026-11-12 16:45 screenshot from the MacBook; diagnosis in agent-do session c3f1ed43
base_commit: c2f5843d91adb2b2e700959de7502a20587919ec
scope: '[P1][HOST LINK] One unconfirmed helper cleanup must not lock a whole host until reboot: provable, scoped, self-clearing block with a real unlock'
inputs:
- Erik, 2026-11-12 16:45 screenshot from the MacBook; diagnosis in agent-do session c3f1ed43
binding: sha256:b9bb4ff97872fb54fb86b09fbf7c54f498d0a50d1ddda1405c996ff629a254e8
---

# Handoff: [P1][HOST LINK] One unconfirmed helper cleanup must not lock a whole host until reboot: provable, scoped, self-clearing block with a real unlock

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-4bce42
```

## Scope

[P1][HOST LINK] One unconfirmed helper cleanup must not lock a whole host until reboot: provable, scoped, self-clearing block with a real unlock

## Inputs

- Erik, 2026-11-12 16:45 screenshot from the MacBook; diagnosis in agent-do session c3f1ed43

## Work order

Observed 2026-11-12: every worker launch from the MacBook onto the Studio failed with 'Remote session preparation: Host Link admission: mutation_cleanup_unresolved. Reattach to reconcile.' Cause: ~/.holy-host-link/cleanup-blocked-<boot> on the Studio, written 2026-11-11 10:13 naming unresolved_child_pid 22002. holy_host_agent.py require_mutation refuses every mutation and journal restore on the host while that file exists for the current boot (added in f88b90e9e, 2026-10-30; POLICY.md: 'No automatic deletion or signaling of that historical PID; ownership needs explicit resolution, or a new boot'). No explicit resolution exists in the product, so the only exit is a reboot. On 2026-11-12 pid 22002 no longer existed; the block stood for about 30 hours and also failed three test_journal.py tests that read the real directory. The operator cleared it by hand (file renamed to set-aside-20261112-cleanup-blocked-<boot> with Erik's approval). The block is written when killpg hits PermissionError or the reap wait times out; the code's own comment says Darwin returns EPERM for a group holding only an unreaped zombie, a harmless case. Which case fired on 2026-11-11 is not known. Required: (1) the marker records the child's pid AND process start time (and group), so 'is that exact process still alive' is provable without trusting a reused pid; (2) every admission rechecks and removes the marker once the recorded process is proven gone, journaling the clearance; (3) the block covers the session or socket the helper was touching, not every mutation on the host, unless the scope is genuinely unknown; (4) an explicit operator unlock exists (CLI and a Hosts-sheet control) that shows the evidence and records who cleared it; (5) the refusal text names the host, the marker, the recorded process and the unlock, and never says 'Reattach to reconcile' for a block reattaching cannot clear; (6) the EPERM zombie-only path is reviewed so a proven-empty group never writes a marker. Verification: a fixture marker for a dead process clears on the next admission and the mutation proceeds; a marker for a live process with matching start time still blocks only its scope; a reused pid with a different start time clears; the unlock is journaled; the message test asserts the new text; POLICY.md row updated. Related: mn-0addae (tests must not read the operator's marker).

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-4bce42`.
4. Commit with `Manna: mn-4bce42` and run `agent-do manna done mn-4bce42` only after the work is verified.

## Builder return, 2026-11-12

Implementation and focused automated verification are complete. Installed/live visual acceptance is pending. Keep the canonical item `in_progress`; this is not a production acceptance or closure record.

- Claim succeeded for `codex-01a1d1fdf2b67611`. Before editing, the handoff body was hashed using Manna's `binding_material` normalization and matched both its frontmatter and canonical `.manna/issues.jsonl`: `sha256:ecc544d947732d1e78fd238b03b38630b6a908fe3bb7d4c09ac5675290d6c032`.
- Implementation commit: `76bbf1d2136305a61f3f5a2f5825a9853928a71a`, `fix(host-link): scope cleanup blocks and add audited unlock`, with exact trailer `Manna: mn-4bce42`.
- Coordination focus and exact path claims were established before edits. Other workers' changes were preserved. Tests used private DerivedData and product directories. No installed app launch, installation, screenshot, live worker-session spawn, push, or pull request was performed. App-hosted tests executed their test host as authorized. Python tests created and removed only their own fixture processes and tmux servers.

### Delivered behavior

1. Each unresolved cleanup record carries the boot, child PID, kernel process start time (Darwin microseconds, Linux start ticks), process group and socket. Process IDs from old records are never signaled.
2. Every mutation admission and journal restore rechecks evidence. Proven stale records are removed from the active marker set by archival, with an fsynced journal entry. A live matching child, surviving descendant group, or unknown evidence retains the block. A proven zombie-only EPERM case creates no block. A failed evidence write is retried on later admission instead of permanently latching memory state.
3. A known socket blocks only that socket. Other sockets and non-socket operations continue. Unknown cleanup scope remains host-wide. Legacy PID-only markers clear only when absence is proven.
4. The Hosts sheet exposes **Cleanup Blocks**, with process/marker/scope evidence, **Review Unlock**, a required reason, and **Unlock**. The action compares the reviewed marker digest, uses the existing mutation/reconciliation path, and records the authenticated host UID/account, client operator, evidence and reason. Lost replies reconcile against the archived exact record.
5. File-backed helpers offer the existing CLI: their refusal prints the shell-quoted absolute interpreter and helper file followed by `cleanup status`, then the operator can use the same prefix with `cleanup unlock <marker> --evidence <digest> --reason '<reason>'`. CLI and Hosts use the same store; unlock never kills a process. Streamed remote helpers run from memory and have no host-side helper file, so their refusal directs the operator to **Hosts > Cleanup Blocks > Unlock** and explicitly states there is no host-side command. The original unconditional placeholder instruction was corrected by the review return below.
6. Operation error frames retain evidence through Swift presentation. Cleanup refusals name the host, marker, PID/start/group, affected scope and actual unlock; they do not append `Reattach to reconcile`. `POLICY.md` documents the new ownership and recovery contract.

### Executed verification

From `/Users/erik/Custom-Coding/holy-ghostty`:

```sh
PYTHONPATH=macos/Tests/HostLink python3 -B -m unittest \
  test_cleanup test_creation test_journal test_agent.CodecAndChildrenTests \
  test_notify.SessionNotifyOperationTests -v

/usr/bin/python3 -B -m unittest discover \
  -s macos/Tests/HostLink -p test_cleanup.py -v

xcodebuild test -project macos/Ghostty.xcodeproj -scheme Ghostty \
  -configuration Debug -destination 'platform=macOS' \
  -parallel-testing-enabled NO \
  -only-testing:GhosttyTests/HolyHostLinkCleanupTests \
  -only-testing:GhosttyTests/HolyHostLinkMutationTests \
  -derivedDataPath .dev/mn-4bce42/DerivedData \
  -resultBundlePath .dev/mn-4bce42/focused-final.xcresult \
  SYMROOT=/Users/erik/Custom-Coding/holy-ghostty/.dev/mn-4bce42/Products

xcrun xcresulttool get test-results summary \
  --path .dev/mn-4bce42/focused-final.xcresult
```

- Focused Python: **52 tests passed**, 26.708 seconds. Receipt: `.dev/mn-4bce42/python-focused-final.log`.
- System Python cleanup compatibility: **14 tests passed**, 2.515 seconds. Receipt: `.dev/mn-4bce42/system-python-cleanup-final.log`.
- Xcode: **TEST SUCCEEDED**, **11 tests executed, 11 passed, 0 failed, 0 skipped**. `HolyHostLinkCleanupTests` (3) and `HolyHostLinkMutationTests` (8). These are executed tests, not merely compiled tests or `build-for-testing`. Receipt: `.dev/mn-4bce42/focused-final.xcresult`, `.dev/mn-4bce42/focused-final-summary.json`, and `.dev/mn-4bce42/xcode-focused-final.log`.
- Xcode built the app and test targets, including the Hosts sheet. Its canonical SwiftLint build phase executed. Existing unrelated compiler/framework warnings remain in the retained log. No ReleaseLocal build or release certification is claimed.
- Owned-path `git diff --check` passed. Exact owned source/test paths were staged and committed. `.dev` evidence and foreign changes were excluded from the implementation commit.

The cleanup suite proves dead-marker admission proceeds, live matching identity blocks only its socket across helper replacement, a reused PID clears without signaling the new process, surviving descendant groups remain blocked, malformed/unknown evidence fails closed, multiple scopes stay independent, journal-write failure retains the marker, persistence failures recover, CLI and wire unlocks are audited, and a full wire creation request on another socket succeeds while the affected socket is blocked. After the blocked helper exits, the next creation on its socket succeeds. Fixtures use private HOME directories.

### Required acceptance at close

Coordinate with Erik and the active integration owner before installation or live use. Verify the installed candidate on the intended MacBook-to-Studio route: the **Cleanup Blocks** control is visible and fits the Hosts sheet; the evidence can be read; a deliberately approved disposable fixture can be reviewed and unlocked with an audit receipt; the affected action proceeds while unrelated sockets remain usable; the refusal offers the real unlock. Preserve all existing sessions. Do not reintroduce the operator's historical marker, signal historical PIDs, or use a manual file rename as acceptance of the product unlock.

Record the installed revision, route, operator, observed UI behavior, host audit receipt and result here, then reseal. Only after this acceptance is verified should the owner run `agent-do manna done mn-4bce42`. Current state: implementation verified, installed/live acceptance pending.

Lessons logged: 3 (new), `les-f74681`, `les-8d856b`, `les-26c920`. Decisions logged: 1 (new), `dec-d20fd4`.

**TL;DR (12th grade):** The code now keeps cleanup blocks tied to the affected socket, clears stale blocks using process evidence, and gives an operator an audited unlock. All focused tests pass. The installed Hosts-sheet check is still required, so the Manna item remains in progress.


## Review correction return, 2026-11-12

The conditional recovery hint and its focused verification are complete. The item remains `in_progress` for Erik's installed MacBook-to-Studio acceptance after reinstalling Holy on the MacBook.

### Review and coordination authority

- `drp-17f199dfbe52` identified the non-runnable placeholder in the refusal and POLICY.md and authorized the correction, focused Python execution, one Conventional Commit with `Manna: mn-4bce42`, and resealing.
- The production bootstrap compiles the streamed source as `<holy-host-helper>` and uses that as `__file__`. The diagnostic `.dev/mn-4bce42/review-command-path-diagnostic.json` proves neither the old printed placeholder nor the streamed source name resolves to a file.
- `drp-f777d48b9df1`, backed by `.dev/coord-replies/2026-11-12-mn-4bce42-conditional-hint.md`, confirms the conditional CLI hint and matching policy correction. Persisting a recovery CLI is explicitly not approved.
- `drp-b4ab86e1576d`, backed by `.dev/coord-replies/2026-11-12-mn-4bce42-agent-py-go.md`, permits the confined refusal edit despite the idle mn-705d1f advisory path claim. The file was independently confirmed clean immediately before editing. The neighboring worker's committed board.locate change was preserved. Release request `drp-d24c05bddb1e` remains open so that worker sees the file movement on resumption. No Manna claim or peer path claim was taken over.
- The prior handoff seal `sha256:413208a737116ae9efc524e0204bc98f50fab1d81835f29b16e50c69ca6c48c2` was reverified against frontmatter, computed binding and canonical Manna before this correction.

### Changes and executed receipts

Only cleanup refusal formatting in `holy_host_agent.py`, its policy row, and focused cleanup tests changed. The file-backed refusal prints an absolute, shell-quoted interpreter and existing script. Missing files produce no invalid command. The real streamed-helper refusal names **Hosts > Cleanup Blocks > Unlock**, explains that it runs from memory, and states that there is no host-side command.

The regression execution before the source edit failed in all three selected cases, confirming the old message did not satisfy the corrected contract. Receipt: `.dev/mn-4bce42/review-command-regression-before.log`.

Executed from `/Users/erik/Custom-Coding/holy-ghostty` after the fix:

```sh
PYTHONPATH=macos/Tests/HostLink python3 -B -m unittest \
  test_cleanup test_creation test_journal test_agent.CodecAndChildrenTests \
  test_notify.SessionNotifyOperationTests -v

/usr/bin/python3 -B -m unittest discover \
  -s macos/Tests/HostLink -p test_cleanup.py -v

git diff --check -- \
  macos/Sources/HolyGhostty/Remote/HostLink/holy_host_agent.py \
  macos/Sources/HolyGhostty/Remote/HostLink/POLICY.md \
  macos/Tests/HostLink/test_cleanup.py
```

- Focused Python: **54 executed, 54 passed**, 27.565 seconds. Receipt: `.dev/mn-4bce42/python-focused-review.log`.
- System Python cleanup compatibility: **16 executed, 16 passed**, 2.793 seconds. Receipt: `.dev/mn-4bce42/system-python-cleanup-review.log`.
- The message test checks that both printed interpreter and script are absolute existing files, then executes the printed shell command from another directory with spaces and an apostrophe in the helper path. A real bootstrap/wire creation refusal covers the streamed mode. Fixtures use private HOME directories and owned test processes/servers.
- Owned-path whitespace validation passed. Source and receipt hashes are recorded in `.dev/mn-4bce42/review-verification.json`.
- No new app-hosted test run or app build was performed for this Python-only correction, as required by the review scope. The prior **11 executed Xcode tests** remain the original implementation receipt, not a claim that the revised source was revalidated by Xcode. No install, installed-app launch, screenshot, live worker-session spawn, push, or pull request was performed.

### Remaining acceptance and recovery limitation

Erik reinstalls Holy on the MacBook after the correction commit, then performs the coordinated MacBook-to-Studio acceptance described above. Record that live receipt and reseal before marking the item done.

On a host running only the streamed helper, an operator without a working Holy client has no supported standalone cleanup CLI file. A separate persisted recovery CLI was explicitly excluded from this correction. The product recovery route for that deployment is the audited Hosts-sheet unlock; any independent no-client recovery surface requires a separate decision.

Lessons logged this review: **1 (new)**, `les-d1a616`. Decisions logged this review: **1 (new)**, `dec-624ddf`. Task totals: 4 lessons and 2 decisions.

**TL;DR (12th grade):** Cleanup refusals now offer a command only when the helper file actually exists. Remote helpers running from memory direct the operator to the Hosts unlock control. All 54 focused tests and 16 system-Python cleanup tests pass. Installed acceptance is still pending, so the item stays open.
