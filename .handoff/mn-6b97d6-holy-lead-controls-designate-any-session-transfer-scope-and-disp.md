---
workflow: 2
manna: mn-6b97d6
track: mn-dff267
source: Erik approved transferable lead/team plan, 2026-11-06; full contract in agent-do lead track handoff
base_commit: aebc3e1c71cebf6638c00fbb196d1efc707914ed
scope: 'Holy lead controls: designate any session, transfer scope and display authority'
inputs:
- Erik approved transferable lead/team plan, 2026-11-06; full contract in agent-do lead track handoff
binding: sha256:c2fc1481deedeedc91e485cd77e01a1341f57aaf83eff929a3a6ea1bf15d953d
---

# Handoff: Holy lead controls: designate any session, transfer scope and display authority

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-6b97d6
```

## Scope

Holy lead controls: designate any session, transfer scope and display authority

## Inputs

- Erik approved transferable lead/team plan, 2026-11-06; full contract in agent-do lead track handoff

## Work order

Implement Make lead, Transfer lead and Give this track its own lead on existing Holy session/board surfaces using agent-do's accepted lead contract. Any existing supported session can lead a project or track without being restarted; one lead per scope, track precedence, multiple scopes and sessions. Display Lead badge, resolved project/track lead, current authority and brief. Appointment starts no work and grants no implicit publishing rights. Confirm transfers against fresh canonical scope/generation and surface unavailable host/board without substituting local state. Old lead need not be alive; workers and branches remain unchanged.

Acceptance: native unit/integration tests through real UI action construction and canonical read path; stale confirmation, concurrent transfer, wrong host, exact session targeting, authority denial, multiple scopes, restoration after Holy restart, no launch side effect, and accessible labels. Consume shared contract fixtures; no second Holy-only authority store or inferred mapping from titles. Source review independent, installed acceptance belongs to the combined field check.

Delivery: read the parent track's full locked plan and existing repository rules. Implement only this item's scope using existing Manna/Coord/MI/Holy mechanisms. No new top-level tool, parallel backlog or duplicate identity/approval store. Preserve concurrent work. Execute focused canonical tests, commit owned paths with this Manna trailer, seal receipts and return SUBMITTED for independent review; no self-acceptance. Separate installed/live field checks from source acceptance. No app installation/launch, live worker notification or spawning, board cleanup, push, PR, deployment or MI activation in this build assignment. An app-hosted test must follow the repository's test coordination rules. Cross-board relations are lineage only: verify the accepted prerequisite contract/revision explicitly and report a blocker if missing; never bypass it.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-6b97d6`.
4. Commit with `Manna: mn-6b97d6` and run `agent-do manna done mn-6b97d6` only after the work is verified.

## Filed execution gates and references

Local prerequisites: none.
Read the full locked design in parent track mn-dff267 before implementation.
- depends_on: manna://mb-615bf342bcb87e41e7d54a7c6c0b84ae/mn-8af047 (Accepted lead contract and fixtures).

Cross-board relations are references, not automatic claim blockers. Read accepted source/contract receipts on the named board before dependent implementation; if unavailable or unaccepted, report the prerequisite and do not substitute a guessed interface.
