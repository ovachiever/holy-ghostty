---
workflow: 2
manna: mn-08c810
track: mn-dff267
source: Erik approved transferable lead/team plan, 2026-11-06; full contract in agent-do lead track handoff
base_commit: aebc3e1c71cebf6638c00fbb196d1efc707914ed
scope: 'Holy team track launch: all sessions, quiet waiting and readiness-driven wake-up'
inputs:
- Erik approved transferable lead/team plan, 2026-11-06; full contract in agent-do lead track handoff
binding: sha256:10e79d4ba507b6a18f20375fd5ae27673a4e2bf267510e4b4c545cf4702b23d4
---

# Handoff: Holy team track launch: all sessions, quiet waiting and readiness-driven wake-up

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-08c810
```

## Scope

Holy team track launch: all sessions, quiet waiting and readiness-driven wake-up

## Inputs

- Erik approved transferable lead/team plan, 2026-11-06; full contract in agent-do lead track handoff

## Work order

Add Build track with a team beside preserved Build item and Build track with one worker. Show exact launch plan/counts, one session per selected ticket (including blocked children), and lead association. Use accepted agent-do team assignments and authority; persist host-side launch receipts without becoming the board. For eight tickets create eight sessions, allow the three eligible to claim/build and leave five quietly waiting. Existing manually launched owners are respected. A ready notification rechecks assignment/claim/prerequisites; never send a blocked worker directly into implementation.

Reuse Holy mn-702ea1 background inbox/readiness integration and agent-do coord-wake/1 dispatch-started/unknown rules. No GUI input/focus movement or raw tmux injection fallback. Preserve drafts, permission prompts, busy sessions and host targeting. Session labels/status name ticket, track and Working/Waiting with concrete blocker/Awaiting review/Needs replacement/Done. No model polling, automatic extra workers for newly added tickets, or unlimited replacement.

Acceptance: real request/confirmation/launch construction with fake transport boundaries, replay and concurrent-host deduplication, partial launch with uncertain result, host restart, worker closure, dependency change, transfer mid-run, manually won claim, no duplicate worker, and preserved item/single-worker dispatch. Require accepted core lead, team and MI gate contracts, accepted Holy lead controls and wake implementation. Installed/live acceptance is separate and requires mn-aefa29 plus the combined field-check authorization.

Delivery: read the parent track's full locked plan and existing repository rules. Implement only this item's scope using existing Manna/Coord/MI/Holy mechanisms. No new top-level tool, parallel backlog or duplicate identity/approval store. Preserve concurrent work. Execute focused canonical tests, commit owned paths with this Manna trailer, seal receipts and return SUBMITTED for independent review; no self-acceptance. Separate installed/live field checks from source acceptance. No app installation/launch, live worker notification or spawning, board cleanup, push, PR, deployment or MI activation in this build assignment. An app-hosted test must follow the repository's test coordination rules. Cross-board relations are lineage only: verify the accepted prerequisite contract/revision explicitly and report a blocker if missing; never bypass it.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-08c810`.
4. Commit with `Manna: mn-08c810` and run `agent-do manna done mn-08c810` only after the work is verified.

## Filed execution gates and references

Local prerequisites: mn-6b97d6, mn-702ea1.
Read the full locked design in parent track mn-dff267 before implementation.
- depends_on: manna://mb-615bf342bcb87e41e7d54a7c6c0b84ae/mn-2a1305 (Accepted team assignment lifecycle).
- depends_on: manna://mb-615bf342bcb87e41e7d54a7c6c0b84ae/mn-5e2dcf (Accepted review-before-landing gate).

Cross-board relations are references, not automatic claim blockers. Read accepted source/contract receipts on the named board before dependent implementation; if unavailable or unaccepted, report the prerequisite and do not substitute a guessed interface.
