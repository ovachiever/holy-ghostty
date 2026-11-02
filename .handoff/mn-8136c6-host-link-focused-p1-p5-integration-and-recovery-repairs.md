---
workflow: 2
manna: mn-8136c6
track: mn-c9746b
source: 'Erik 2026-11-02: focused repair; cleanup only after repair re-audit'
base_commit: 10bad91267eb0a3c6d8e124b523825c4f87e74db
scope: '[HOST LINK] Focused P1-P5 integration and recovery repairs'
inputs:
- 'Erik 2026-11-02: focused repair; cleanup only after repair re-audit'
binding: sha256:2574006f5ac311da3b4b64df900b8b151d26c6b199522f03c6da8530488ae460
---

# Handoff: [HOST LINK] Focused P1-P5 integration and recovery repairs

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-8136c6
```

## Scope

[HOST LINK] Focused P1-P5 integration and recovery repairs

## Inputs

- Erik 2026-11-02: focused repair; cleanup only after repair re-audit

## Work order

Erik authorized the focused repair on 2026-11-02 after independent audit of Fable's P1-P5 review at bad9e75ce/current 10bad9126. Repair volatile evidence invalidation; scope-isolated Hosts/rich discovery and preservation of explicit socket configuration; queued Sync adoption and successful rich-discovery timestamp; observer lifetime; retained/retryable mutation repair admission; metadata reconciliation of absent/older fields with exact identity and canonical ordering; recoverable pane-owner generations and supervised scheduling. Execute production adapter tests through injectable dependencies plus focused regression and isolated SSH/tmux tests. Keep incarnation, absence authority, durable intent, owned process/channel accounting and existing confirmation semantics. No driver rewrite, concurrency tuning, protocol redesign or old-path deletion in this item. No installs, app-hosted launches, production sshd/Tailscale changes, user SSH/tmux interruption, push or PR. Isolated source tests and local build/build-for-testing are authorized. Capture exact source/test counts and remaining application-hosted acceptance for the re-audit. Cleanup may only begin after the separately tracked repair re-audit; do not close that review yourself as part of implementation.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-8136c6`.
4. Commit with `Manna: mn-8136c6` and run `agent-do manna done mn-8136c6` only after the work is verified.

## Implementation return, 2026-11-02

Implementation commit: `8cd8d6dc4cf95754d530eed54d4f74018e816745`. Detailed return and re-audit inputs: [HOLY-HOST-LINK-FOCUSED-REPAIR-2026-11-02.md](HOLY-HOST-LINK-FOCUSED-REPAIR-2026-11-02.md). Machine-readable receipts and exact source hashes: `.dev/host-link-repair/verification.json`.

Focused implementation covers evidence membership, independently healthy scopes, finite refresh observation, real adapter persistence/dispatch, retained and cancelable mutation admission, unapplied metadata reconciliation, recoverable pane-owner generations, supervised scheduling, and the queued-adoption/retry/timestamp app call sites. No legacy cleanup or architecture expansion is included.

Executed validation: 63 Swift functions / 91 invocations, six suites; 91 Python tests on 3.9.6 and 91 on 3.15.2; strict lint on 20 changed Swift files; build-contract checks. ReleaseLocal and Debug build-for-testing receipts are recorded separately. App-hosted tests executed: zero. The app call-site acceptance remains explicitly pending for the coordinated window and re-audit; no installed acceptance is claimed.

The separate review `mn-1e3562` remains open. P6 `mn-21f123` is blocked on it, and its authority text now states Erik's later review gate. This item can close as implemented and isolated-tested without accepting that review or authorizing cleanup.
