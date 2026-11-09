---
workflow: 2
manna: mn-f68303
track: null
source: null
base_commit: 49c624dd6dfec9822a4884b5018ec6122835787a
scope: 'Hosts: restore Attach All after Clear and keep crash Restore separate'
inputs: []
binding: sha256:0a98d118116730b967304a58b043c53cdfb3e10d6d1b015a661e85cdf9804bde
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

## Performance correction return, 2026-11-09

The preceding installed result did not satisfy the user's bulk-attachment performance requirement. Read-only MacBook evidence found repeated full-workspace persistence and one-at-a-time same-host attachment, plus false queued failures. The follow-up correction is committed at `57ad55f8badd45ceb9e92a0ce99b3af82884b980` on `build/holy-hosts-indicators-20261106`, not integrated into main or installed.

Implemented: one roster mutation/save for a verified batch; one save for each host-register snapshot; same-route overlap within the existing four-opening global window; serialized channel admission/capacity expansion; batched exact viewer proofs; queue wait is pending and a replacement viewer owns a fresh proof budget. Attach does not create tmux sessions or resume agents. A 50-row, 32 MiB-history fixture preserves returning IDs and notes, all 50 completion events, and saves once per operation (0.235 s roster, 0.179 s register snapshot). These are persistence timings, not remote throughput claims.

Executed: 101/101 app tests; 2/2 standalone queue tests; 5/5 batched-proof boundary tests; 4/4 queue/feedback/diagnostic Python checks; 9/9 source-ownership checks; final SwiftLint and diff checks passed. Two store regressions fail on the old store and the same-route queue regression fails on the old queue. Universal ReleaseLocal build, signature and ReleaseFast core verification passed. Exact receipts and command logs are in the candidate's `.dev/attach-performance/`; consolidated primary receipt: `.dev/attach-all-latency-20261109/correction-review.md`.

Not executed: the newly prepared real 50-session production-path SSH/tmux benchmark, existing real transport/capacity/failure suites on this correction, installation and normal-use acceptance. The private lab's fixture cleanup stops only its own UUID-named servers. A pending question asks Erik to authorize that exception to his standing “never kill tmux server” instruction; no answer is assumed. No live Clear, attach, detach, restore, bulk restore, wake, tmux changes, app installation, push or PR occurred. The item remains in progress, not accepted or self-closed. Foreign primary edits were preserved.
