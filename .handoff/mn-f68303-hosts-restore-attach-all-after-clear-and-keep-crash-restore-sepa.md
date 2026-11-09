---
workflow: 2
manna: mn-f68303
track: null
source: null
base_commit: 49c624dd6dfec9822a4884b5018ec6122835787a
scope: 'Hosts: restore Attach All after Clear and keep crash Restore separate'
inputs: []
binding: sha256:201a51609089829ca3df58c387c6ca230fc8d3f8c90ff0fd4777ec872d4effac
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

## Authorized private transport verification and installation, 2026-11-09

This supersedes the preceding pending-test/install gate. Erik explicitly allowed the private SSH/tmux lab and teardown of only its own servers, preserving every pre-existing server/session.

The real 50-session/32-MiB-history benchmark exercised the production workspace, persistence, renderer, SSH pool, Host Link and exact viewer proofs. Four openings took 8.142/9.665 s; eight took 5.141 s; sixteen took 3.118/3.932 s. Each used five shared masters, one workspace save and zero uncertain attachments. The final bound of sixteen is committed at `ef3018fd20c677d41e08726d428bfaded4083e30`, with channel admission/authentication still single-flight. These are loopback Debug measurements, not a promise for every network. All fixture session and pane-process identities survived attachment.

Final checks: 104/104 app tests (zero skipped), 11/11 real Python pool tests, 15/15 Host Link operation/boundary tests, 9/9 ownership checks, and three standalone Swift tests including both real-owner cases. SwiftLint and diff checks passed. The first real run's adjacent fleet-publication fixture expected immediate working-renewal updates contrary to the existing ingestion policy; it now sends genuine transitions and checks all are accepted with one final publication. No runtime indicator rule was changed. Full root/all-app suite not run.

Main fast-forwarded to the tested source; fifteen unrelated dirty/untracked files were hash-identical. The canonical ReleaseLocal install completed 2026-11-09T23:29:52.970432+00:00, immediately followed by launch. Installed PID 88723 and both binary UUIDs match the verified build. Existing seven tmux servers, 51 sessions and 51 pane processes remained exactly unchanged across tests and installation. Only new fixture-owned servers were stopped. No live Clear/attach/restore/wake test, push or PR.

Signed MacBook artifact: `Transfer/Holy-Attach-All-Performance-20261109/Holy-Ghostty-Attach-All-ef3018fd2.zip`; SHA-256 `2ea910484ae0bd3a0e682217b73d7a8d7f1eb00a4e0e8c50b90ded3a26a14422`. It was not installed remotely. Full receipts: `.dev/attach-all-latency-20261109/correction-review.md` and the candidate's `.dev/attach-performance/transport-verification.json`, install and preservation receipts. Copies in Transfer and Obsidian `+/Holy Artifacts/Manna`.

Implementation and Studio installation complete. Normal MacBook use after installing the new artifact is the remaining acceptance. Item remains in progress, not self-closed; shared board changes remain for the operator's scoped commit.
