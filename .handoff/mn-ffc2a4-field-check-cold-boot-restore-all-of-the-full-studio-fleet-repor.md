---
workflow: 2
manna: mn-ffc2a4
track: mn-5db142
source: Erik authorized release work-order refresh on 2026-11-05; .handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md; reviewed source f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
base_commit: f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
scope: '[FIELD CHECK][RESTORE] Account for the full expected fleet on the current installed build'
inputs:
- Erik authorized release work-order refresh on 2026-11-05; .handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md; reviewed source f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
binding: sha256:04d9aeaf66fc2ed4983ad8262c1d76b81bc0717fc77f06155578f9e760ae980f
---

# Handoff: [FIELD CHECK][RESTORE] Account for the full expected fleet on the current installed build

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-ffc2a4
```

## Scope

[FIELD CHECK][RESTORE] Account for the full expected fleet on the current installed build

## Inputs

- Erik authorized release work-order refresh on 2026-11-05; .handoff/HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.md; reviewed source f28d0bbefb8ca501efeb404e811e9f6f2fa252e4
- Earlier instructions and receipts remain in Git history; this work order supersedes their stale execution wording.

## Work order

Erik-owned installed acceptance of the current full-fleet restore path. Declare the scenario and expected row/identity set, reconcile every expected row with a successful result, and require no unexplained omission, failed row, Retry, or replacement of a surviving session. Distinguish an app restart with surviving tmux servers from recovery after a host restart. Reuse the receipt in Host Link P7; no agent may create this condition by disturbing live tmux/SSH sessions.

### Outcome and ownership

Every row selected for the full-fleet recovery completes through the current production path, with its identity and metadata preserved. Erik owns the live action. Agents may inspect receipts and the expected membership read-only; they must not detach, kill, reboot, restart tmux, or interrupt SSH to manufacture a restore scenario. No install or app restart follows from this planning update.

### Scenario and expected membership

1. Use the current installed candidate and record its source/build/helper identity. The old `mn-252fae` commit, approximately 96 rows, and October failure counts are historical context, not prerequisites or today's denominator.
2. Name the scenario before running: reopening Holy while tmux servers/sessions survive, or restoring after an actual host restart/loss. These prove different things. A surviving session must be reattached, not recreated. Recovery after host loss does not promise that an interrupted process continues where it left off.
3. Record the expected eligible row IDs and tmux source/incarnation identities where available, selection, saved launch information, and relevant metadata before the action. Reconcile legitimate concurrent changes explicitly. Use the actual current fleet; never silently shrink the selection to make it pass.
4. When a genuine recovery batch is available and Erik elects to test, use the normal Restore All flow. Capture the corresponding `restoreSelected` receipt from `restore-runs.json` and relevant production logs/UI outcomes. Do not use a scripted alternate restore path or edit the database/queue. If no appropriate batch is available, keep the observation pending.

### Acceptance

- Expected eligible rows equal successfully completed rows, with every row accounted for by identity. `failed == 0` alone is insufficient if rows were never attempted, silently dropped, or remain queued indefinitely.
- No manual Retry/Attach intervention is needed to complete the selected batch. Any explicit user exclusion is recorded before the run and cannot be hidden in a green full-fleet claim.
- Surviving tmux sessions keep their incarnation and running work; no duplicate/replacement is created. Intended recovery preserves saved titles, notes, pins, paths and other applicable metadata. Record the first failing row and exact reason if any condition fails.
- Keep normal startup and the full one-sweep Sync action loop visible in P7. A Restore All receipt may satisfy a matching P7 scenario, but a cold-host recovery receipt does not by itself prove normal startup with surviving sessions.

### Evidence reuse

Supply this receipt to `mn-5eb745` (P7), including build identity, expected/attempted/succeeded/failed counts, membership differences, duration, interventions, and preserved logs. Retention item `mn-285186` may reuse the same restore timing observation. Do not repeat a disruptive action merely because multiple items consume the evidence. Existing receipts can carry forward only with an explicit applicability check against changed code/build inputs; missing installed coverage remains pending.

This item can proceed independently when Erik chooses an appropriate window. It does not require the scrolling repair merely to begin observing restore behavior. Final release acceptance still covers the integrated candidate.

## Completion

1. Produce the scoped deliverables and verification receipts. Missing required acceptance keeps the item open or blocked.
2. Update this handoff only when continuation context changes; preserve historical evidence.
3. Seal changes with `agent-do manna handoff seal mn-ffc2a4`.
4. Commit exact owned paths with `Manna: mn-ffc2a4`. Run `agent-do manna done mn-ffc2a4` only after the scoped work and required checks are verified.
