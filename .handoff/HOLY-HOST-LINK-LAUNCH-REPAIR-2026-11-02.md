> Historical November 2 receipt. The branch-only plan and current-status statements below were superseded by Erik's November 3 authorization to finish forward on main. Current source and evidence: [November 3 forward repair return](HOLY-HOST-LINK-FORWARD-REPAIR-2026-11-03.md). The original incident measurements remain evidence; they have not been rewritten as a successful installed acceptance.

# MacBook launch saturation: evidence and partial repair

Status: **not accepted for installation**. Manna `mn-207523` remains in progress. Independent re-audit `mn-1e3562` is blocked on it; P6 `mn-21f123` remains blocked on re-audit. No cleanup occurred.

## Source and branch ownership

The MacBook operator installed Studio `main` at `559a330183117f9a8e625b8c5dcf562e54c99697`. The unfinished P1-P5 implementation and focused repairs were committed to Studio `main`. An isolated validation checkout did not isolate those commits. This was a delivery mistake.

Further repair is isolated at `.dev/hll`, branch `codex/host-link-launch-repair`. Code commit: `dddaaff0f7bf8e15b007d7fb3b1f5af974c7ec39`. Studio `main` remains at `559a33018`: this turn did not remove the prior Host Link work from it. Do not treat that branch as a certified installation source. Removing the existing work while preserving unrelated Board, Archive and usage commits remains separate work; no reset, revert or history rewrite was performed.

The MacBook operator rolled its source back to `7d149dbcb` and rebuilt. Read-only inspection found the replacement process PID `92295` and an executable modified at 18:14 on November 2. This repair did not install, launch, restart or stop either app.

## Measured failure

Recovered the original five-second sample of PID `72171`, captured 2026-11-02 at 18:10:14 CST, before rollback. Local evidence: `.dev/host-link-launch-hang/macbook-72171-sample.txt`.

Of 2,912 main-thread samples:

- 2,091 (71.8%) are in `bindSessions -> handleSessionMutation -> recomputeCoordination`.
- Of those, 1,366 are in `coordinationInputSignature`, mostly debug-formatting arrays of changed-file paths. Another 711 are in coordination computation itself.
- 717 (24.6%) are in automatic `repairAttachment -> persist -> HolyWorkspaceDatabasePersistence.save`, mostly reading/decoding stored git snapshots for the whole roster.

The coordination path exists in the October 19 source too. The sample proves main-thread saturation in these consumers; it does not, by itself, establish which new event sequence triggered the installed regression or prove that an SSH connection loop caused the CPU usage.

The failed generation's retained pool status is also preserved: `.dev/host-link-launch-hang/macbook-pool-status.json`. It records 26 requests, 25 passengers spawned, 25 channels accepted, **zero confirmed attachments**, 25 passengers reaped/released, and 25 masters started/reaped. The retained passenger exits have status 1. There is one later `passenger_feedback_lost` circuit event, but no retained remote error text explaining the earlier exits. Do not equate the successful SSH-channel opens with working terminals. Do not call this failure fixed based on the CPU patch alone.

## Changes in dddaaff0f

1. `HolySessionMutationBatch` collects changed session IDs until the next main-queue delivery. A burst produces one whole-roster coordination pass, with per-session notifications and persistence bookkeeping retained. Rebinding invalidates stale deliveries; changes caused during delivery wait for another turn. No timer, row cap or dropped overflow is introduced. `HolySession` is main-actor isolated, so its publisher is collected synchronously and read after the setters finish.
2. Coordination compares typed values instead of rendering every file list as a debug string. Its inputs now also include host namespace, ownership drift/status and runtime activity, which affect the computed output but were missing from the old signature.
3. Remote repair first verifies the actual persisted launch specification. An unchanged durable target proceeds without a whole-workspace save. A missing or changed target still requires a save and a second database verification. Database/decoding errors and ineffective saves fail closed.

## Executed validation

- Full standalone production-code suite: **70 test functions, 98 invocations, 7 suites passed**. Includes the existing real isolated SSH/tmux/SQLite boundaries.
- Seven new launch-saturation tests passed. The final formatting-only test revision was rerun: seven passed.
- A real main-queue test enqueues 12,000 notifications across 1,000 IDs and observes one delivery with every final value.
- A real SQLite test verifies 168 already-durable targets cause zero save calls; other tests cover changed/missing intents, failed/ineffective saves and corrupt values.
- Typed comparison covers 10,000 paths containing quotes, newlines and Unicode, plus changes to each newly included behavioral input.
- Strict SwiftLint on five changed Swift source/test files, `git diff --check`, and staged secret scan passed.
- ReleaseLocal arm64 application build and strict deep code-signature verification passed. The reused core payload passed the repository's source/payload verification first.

Receipts: `.dev/host-link-launch-hang/verification.json`, `swift-full.log`, `swift-focused-final.log`, `build.log`, `lint-final.log`, `core-verify.log`, `codesign.log`.

**App-hosted tests executed: 0. Installed acceptance of this patch: 0. App launches/installs by this work: 0. User tmux/SSH sessions terminated: 0.** The standalone tests execute the batching, typed comparison and persistence-admission code. Workspace wiring is compiled, not an executed replacement for app-level startup/restore validation.

## Required before acceptance

1. Explain and repair the recorded status-1 attachment failures using an isolated reproduction with the relevant real route/runtime/terminal environment. Existing saved status does not contain the missing error text. Preserve live sessions and do not infer a cause from the exit code alone.
2. Exercise actual workspace startup, notification/seen behavior, restore and repeated repair through the app-level harness in a coordinated test window, then measure an explicitly approved candidate on the MacBook. The older installed build stays in place until then.
3. Re-audit the combined repair. Keep P6 closed until review is accepted; keep P7 installed/two-host certification distinct.
4. Restore a stable installation branch without losing unrelated commits or concurrent changes. The new feature branch only isolates subsequent work; it does not retroactively clean Studio `main`.

No claims of production readiness, successful MacBook launch or resolved attachment failure are made by this return.
