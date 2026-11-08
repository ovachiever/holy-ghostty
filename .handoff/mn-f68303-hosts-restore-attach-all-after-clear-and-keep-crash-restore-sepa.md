---
workflow: 2
manna: mn-f68303
track: null
source: null
base_commit: 49c624dd6dfec9822a4884b5018ec6122835787a
scope: 'Hosts: restore Attach All after Clear and keep crash Restore separate'
inputs: []
binding: sha256:3bfc31cb18ebb4dbfacce7ebad051999e969f904220f754f50185d4ee8860bb3
---

# Handoff: Hosts: restore Attach All after Clear and keep crash Restore separate

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-f68303
```

## Scope

Hosts: restore Attach All after Clear and keep crash Restore separate

## Inputs

- None declared.

## Work order

Fix the installed acceptance regression: Attach All and Attach Selected reconnect to existing tmux sessions after Clear, without creating tmux sessions or resuming agents. Preserve the separate crash/reboot Session Restore workflow. Bulk attach must enqueue all verified targets promptly through the existing bounded pane queue rather than await each final viewer confirmation. Keep exact identity and viewer proof, per-row outcomes, duplicate joining, partial failures and selection. Verify in isolated fixtures only; no live attach/restore, wake, or tmux server changes. No push or PR.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-f68303`.
4. Commit with `Manna: mn-f68303` and run `agent-do manna done mn-f68303` only after the work is verified.

## Implementation return, 2026-11-08

Source correction committed at `7b87ab731b3e908f701812204a9e42d80be325b9`. Attach All and Attach Selected are restored; crash recovery remains separate behind Restore Sessions. One batch census, all verified viewers queued, independent final proof. No tmux creation or agent resume in attachment.

Executed: 92/92 focused Swift tests (zero skipped), 9/9 source ownership checks, both new regression tests fail with old source. See `.dev/hosts-bulk-reattach-20261108/implementation.md` for exact run accounting, including the initial unchanged baseline and corrected test ordering assertion. All nine Debug app-data files unchanged.

Build/install and MacBook normal-use acceptance are recorded separately. No live attachment/restoration test, no tmux server changes, no push or PR.

## Installed result, 2026-11-08

The canonical ReleaseLocal build and installer succeeded at 16:40:56 UTC (10:40:56 Central), and Holy was immediately launched. Old PID 8947 exited; installed PID 27557 is running. Signature verification passed, and both executable architecture UUIDs match the freshly built candidate.

All seven pre-existing responsive tmux servers and their fifty session identity records are unchanged. No live Attach All, Restore, worker launch, or wake test was performed.

Installed executable SHA-256: `dfc6822b21f4a7814d34995cd083bcadc9b575667a46a1eb7d8b47faa47b1962`.

MacBook distribution: `Transfer/Holy-Attach-All-20261108/Holy-Ghostty-Attach-All-7b87ab731.zip` (signed universal app, 55,773,010 bytes). Archive SHA-256: `7d228249bb3f7ce483191cdef2df2f53bbc8204e3c2270b0daa45103b73a836c`. This turn did not install or restart Holy on the MacBook. Unzip the archive, replace Holy Ghostty in Applications, and launch the replacement there. After Clear, use Hosts > Attach All for the selected connection. Use Restore Sessions only for missing sessions/crash recovery.

Implementation and local installation are complete. MacBook normal-use acceptance remains pending, so mn-f68303 remains in progress. Source commit `7b87ab731` is local, not pushed.
