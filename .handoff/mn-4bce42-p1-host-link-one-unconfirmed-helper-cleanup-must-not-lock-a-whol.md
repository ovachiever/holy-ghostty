---
workflow: 2
manna: mn-4bce42
track: null
source: Erik, 2026-11-12 16:45 screenshot from the MacBook; diagnosis in agent-do session c3f1ed43
base_commit: c2f5843d91adb2b2e700959de7502a20587919ec
scope: '[P1][HOST LINK] One unconfirmed helper cleanup must not lock a whole host until reboot: provable, scoped, self-clearing block with a real unlock'
inputs:
- Erik, 2026-11-12 16:45 screenshot from the MacBook; diagnosis in agent-do session c3f1ed43
binding: sha256:ecc544d947732d1e78fd238b03b38630b6a908fe3bb7d4c09ac5675290d6c032
---

# Handoff: [P1][HOST LINK] One unconfirmed helper cleanup must not lock a whole host until reboot: provable, scoped, self-clearing block with a real unlock

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-4bce42
```

## Scope

[P1][HOST LINK] One unconfirmed helper cleanup must not lock a whole host until reboot: provable, scoped, self-clearing block with a real unlock

## Inputs

- Erik, 2026-11-12 16:45 screenshot from the MacBook; diagnosis in agent-do session c3f1ed43

## Work order

Observed 2026-11-12: every worker launch from the MacBook onto the Studio failed with 'Remote session preparation: Host Link admission: mutation_cleanup_unresolved. Reattach to reconcile.' Cause: ~/.holy-host-link/cleanup-blocked-<boot> on the Studio, written 2026-11-11 10:13 naming unresolved_child_pid 22002. holy_host_agent.py require_mutation refuses every mutation and journal restore on the host while that file exists for the current boot (added in f88b90e9e, 2026-10-30; POLICY.md: 'No automatic deletion or signaling of that historical PID; ownership needs explicit resolution, or a new boot'). No explicit resolution exists in the product, so the only exit is a reboot. On 2026-11-12 pid 22002 no longer existed; the block stood for about 30 hours and also failed three test_journal.py tests that read the real directory. The operator cleared it by hand (file renamed to set-aside-20261112-cleanup-blocked-<boot> with Erik's approval). The block is written when killpg hits PermissionError or the reap wait times out; the code's own comment says Darwin returns EPERM for a group holding only an unreaped zombie, a harmless case. Which case fired on 2026-11-11 is not known. Required: (1) the marker records the child's pid AND process start time (and group), so 'is that exact process still alive' is provable without trusting a reused pid; (2) every admission rechecks and removes the marker once the recorded process is proven gone, journaling the clearance; (3) the block covers the session or socket the helper was touching, not every mutation on the host, unless the scope is genuinely unknown; (4) an explicit operator unlock exists (CLI and a Hosts-sheet control) that shows the evidence and records who cleared it; (5) the refusal text names the host, the marker, the recorded process and the unlock, and never says 'Reattach to reconcile' for a block reattaching cannot clear; (6) the EPERM zombie-only path is reviewed so a proven-empty group never writes a marker. Verification: a fixture marker for a dead process clears on the next admission and the mutation proceeds; a marker for a live process with matching start time still blocks only its scope; a reused pid with a different start time clears; the unlock is journaled; the message test asserts the new text; POLICY.md row updated. Related: mn-0addae (tests must not read the operator's marker).

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-4bce42`.
4. Commit with `Manna: mn-4bce42` and run `agent-do manna done mn-4bce42` only after the work is verified.
