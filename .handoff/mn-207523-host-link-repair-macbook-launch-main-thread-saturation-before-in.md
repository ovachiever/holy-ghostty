---
workflow: 2
manna: mn-207523
track: mn-c9746b
source: Erik 2026-11-02 MacBook accidental Host Link install and saved CPU sample
base_commit: 1c0251f4d30cbe6bdf38530a8826f469056c0eb2
scope: '[HOST LINK] Finish local discovery, launch responsiveness, and real terminal attachment repairs'
inputs:
- Erik 2026-11-02 MacBook accidental Host Link install and saved CPU sample
binding: sha256:81e0657c6e54af3c005b35ecc0700638790e9a3c801e03f2b3d4393e005c94a5
---

# Handoff: [HOST LINK] Finish local discovery, launch responsiveness, and real terminal attachment repairs

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-207523
```

## Scope

[HOST LINK] Finish local discovery, launch responsiveness, and real terminal attachment repairs

## Inputs

- Erik 2026-11-02 MacBook accidental Host Link install and saved CPU sample

## Work order

Installed 559a33018 on MacBook stalled at launch; recovered five-second sample of PID 72171 from 2026-11-02 18:10:14 CST. Of 2912 main-thread samples, 2091 are under bindSessions -> handleSessionMutation -> recomputeCoordination, including 1366 in coordinationInputSignature formatting git changed-file lists, and 717 are under automatic repair -> whole-workspace persist -> git snapshot decode. This is measured main-thread saturation, not proof of an SSH loop or a particular Host Link root cause. Evidence: .dev/host-link-launch-hang/macbook-72171-sample.txt.

Erik explicitly authorized finishing forward on main on November 3 and declined an installation-control project. This supersedes the earlier branch-only/no-main-change instructions below. Carry the CPU repair onto main, repair local discovery aborting before a healthy sibling socket, explain and repair failed actual terminal attachment, and execute the actual application adapters/renderer with owned SSH/tmux/database fixtures. Preserve concurrent changes and all user tmux/SSH sessions. No paid API/credential use, push, or production sshd/Tailscale change. Cleanup still waits for independent repair re-audit; do not self-accept that review. Source tests, app-hosted execution, and installed two-host acceptance remain distinct.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-207523`.
4. Commit with `Manna: mn-207523` and run `agent-do manna done mn-207523` only after the work is verified.

## Current implementation return (November 3)

Read `HOLY-HOST-LINK-FORWARD-REPAIR-2026-11-03.md` and `.dev/host-link-forward/verification.json`. The source is on main, through `1c0251f4d`. The CPU fixes, independent local scopes, application integration regressions, renderer/queue execution and bounded diagnostics are implemented. App-hosted tests execute on both Studio and MacBook using owned fixtures. No installed app was replaced or restarted.

The saved November 2 status-1 exits lack remote stderr and their historical cause remains unproven. Current renderer attachment succeeds on both machines; the report does not turn that into a historical root-cause claim. Normal installed startup, the full cross-host Sync restore flow and large-capacity/soak acceptance belong to the still-open P7 gate. Independent review `mn-1e3562` must assess this evidence before P6 starts. Completion of this implementation item does not accept that review or certify the parent.

Historical evidence and the superseded branch-only proposal remain in `HOLY-HOST-LINK-LAUNCH-REPAIR-2026-11-02.md` and `.dev/host-link-launch-hang/`.
