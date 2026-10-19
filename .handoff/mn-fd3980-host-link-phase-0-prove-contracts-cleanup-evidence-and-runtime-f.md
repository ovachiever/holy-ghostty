---
workflow: 2
manna: mn-fd3980
track: mn-c9746b
source: .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
base_commit: 5199df90c4b0b92474807b7dd277e283b8fde3c5
scope: '[HOST LINK][PHASE 0] Prove contracts, cleanup evidence, and runtime feasibility'
inputs:
- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19
binding: sha256:68df31729dace223a29fb22083401e0539e46ecca686850169bf3aa6c99d75e2
---

# Handoff: [HOST LINK][PHASE 0] Prove contracts, cleanup evidence, and runtime feasibility

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-fd3980
```

## Scope

[HOST LINK][PHASE 0] Prove contracts, cleanup evidence, and runtime feasibility

## Inputs

- .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md at b053427da; Erik requested tracking only, 2026-10-19

## Work order

### Authority

Do not implement or execute tests until the approval item mn-cdfbf4 is closed with Erik's explicit ratification and implementation-go receipt and all blockers below are satisfied. Filing this item is not implementation authorization. Live app-hosted tests, installs, route changes and large-surface runs require the coordinated window specified in the design.

### Inputs and dependencies

Canonical spec: `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`, normative sections 9-15, 16.1-16.2, 17.1-17.4, committed at `b053427da`. Prior design audit: `mn-8bb8f7`. Parent: `mn-c9746b`.

Prerequisites: `mn-cdfbf4`. Verify current canonical state and the ratified spec pin before claiming; do not steal a claim.

### Deliverables

1. After G0 closes, pin both hosts' actual OS/OpenSSH/tmux/Python executable paths, versions, helper inputs, and effective isolated-test policies. Inventory all current and indirect operation callers; classify authority, identity, retry, cancellation, and persistence responsibilities for each. Reconcile the audited 17-call-site baseline against the current source.

2. Build an isolated SSH/tmux fixture with owned account/service, keys, known-hosts, sockets, journal, app databases, and PID manifest under .dev/. Reproduce the old cancellation boundaries with client channel evidence, server DEBUG3 allocation/release logs, process trees, and FD baselines. Preserve an unproven result if the original defect cannot be reproduced.

3. Prove the lossless tmux field codec with real tmux bytes, bootstrap/source-boundary buffering, Python 3.9 compatibility, and the installed-client pane launch-status seam. Distinguish process spawn, channel acceptance, attach preparation, exact attached client identity, and termination without changing renderer behavior.

4. Freeze executable T1/T6/T9 fixtures and the ownership/cleanup contract. Prove control cleanup cannot reach any user terminal or hosted process. A failed feasibility prerequisite returns to the spec for review; no custom mux client, daemon, dependency installation, or hidden legacy fallback is allowed.

### Acceptance

1. Version and namespace ownership manifests, operation inventory, codec/bootstrap receipts, minimum-runtime results, and pane-status seam evidence are linked from this handoff.

2. T1/T6/T9 fixtures execute on isolated resources and distinguish measured cleanup behavior from incident hypotheses. Zero user tmux objects or live pane masters are changed.

3. Review the feasibility report before P1 starts. If a required seam or safety invariant fails, leave the phase open; do not waive it by lowering denominators or changing architecture without reviewed specification changes.

### Verification and return

Acceptance scenarios: T1, T6, T9. The full scenario definitions and budgets remain authoritative in spec section 17. Save receipts under `.dev/`, record source/build/helper digests, exact commands, actual executed test counts, denominators, failures and remaining unknowns. Update and seal this canonical handoff with the return; commit owned paths with the full Manna trailer. Do not mark done with missing or failed required acceptance. Preserve other workers' changes. No push, PR, sshd/Tailscale policy change, kill of live user SSH/tmux sessions, or automatic legacy fallback is implied by this item.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-fd3980`.
4. Commit with `Manna: mn-fd3980` and run `agent-do manna done mn-fd3980` only after the work is verified.
