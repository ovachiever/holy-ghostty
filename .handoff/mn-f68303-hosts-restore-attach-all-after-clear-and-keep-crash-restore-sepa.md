---
workflow: 2
manna: mn-f68303
track: null
source: null
base_commit: 49c624dd6dfec9822a4884b5018ec6122835787a
scope: 'Hosts: restore Attach All after Clear and keep crash Restore separate'
inputs: []
binding: sha256:cb473082fb8a8cb709235db815876d9c8078faefa4520700cc34642cf1637cae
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

## Local Attach All and creation-boundary correction, 2026-11-10

The earlier performance return omitted the local path. Source `565115561f4b1360aa3f89e0716b23d628ae5cbb` fixes that omission and the separate worker-recreation defect. Hosts retains Attach, Attach Selected and Attach All for each selected host. Restore Sessions stays separate. Local attachment now reads one identity census per socket, starts the whole verified batch, saves the roster once and confirms each viewer independently. Socket failure cannot borrow another socket's same-named session.

Studio's three supposedly closed workers were recreated at 08:12:23 Central by workspace startup, not by the later 08:32 Attach All. Saved local creation specs still allowed `new-session` and replayed the old launch command. Loading a local workspace, reconnecting and readopting an archived live session now remove creation authority and initial input. Explicit crash Restore still creates deliberately, then adopts using an attach-only spec. New/unknown remote creation requests are not replayed or silently converted into attachments.

Executed: all three regressions fail on the old source; 121/121 corrected Swift tests pass (zero skipped) across seven focused attachment, lifecycle, presentation, cold-boot, crash-Restore and persistence suites; 9/9 source ownership checks pass; diff checks pass. The isolated 24-viewer local test starts all viewers in 0.415 s with one save while confirmation is held, versus the old path stalling at 16 viewers and 16 saves. This is not a live fleet measurement. Strict lint reports the same two existing violations on the correction and baseline, with no new violations. An intermediate compile failure from a renamed benchmark injection was corrected before the green run. The real SSH/tmux workload benchmark was compiled but not run this turn.

Built universal ReleaseLocal from the clean source commit, verified the ReleaseFast core and stable signature, then used the canonical installer and immediately launched the replacement on Studio at approximately 09:19:23 Central. Old PID 42323 exited; PID 27492 runs the verified app. All seven responsive tmux servers and all fifty session/pane identities stayed unchanged. Previous app retained in `.dev/attach-all-regression-20261110/previous-installed/`. No real Clear/Attach All/Restore/wake test or worker cleanup was performed. The three already-recreated workers and the MacBook's unresolved Holy 1.0 launch placeholder were left as found.

Signed MacBook ZIP: `Transfer/Holy-Attach-565115561/Holy-Ghostty-Attach-565115561.zip`, SHA-256 `dea4c9d1b0534fe70653b35b668073d721a918cd3defbec3cd101cfac0370fbd`. No MacBook install/restart occurred. Receipt: `.dev/attach-all-regression-20261110/correction.md`; detailed test/build/install/identity evidence beside it and in `.dev/mn-81584f/attach-boundary-*.xcresult`. Copies in Transfer and Obsidian `+/Holy Artifacts/Manna`.

Implementation and Studio installation complete; normal-use performance acceptance remains pending. Item remains in progress. No push, PR, tmux kill or foreign source staging.
