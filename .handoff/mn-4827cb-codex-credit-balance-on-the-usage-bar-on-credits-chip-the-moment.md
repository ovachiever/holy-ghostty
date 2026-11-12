---
workflow: 2
manna: mn-4827cb
track: mn-9a97cc
source: null
base_commit: 10bad91267eb0a3c6d8e124b523825c4f87e74db
scope: 'Codex credit balance on the usage bar: ''on credits'' chip the moment the plan window stops paying, balance and banked resets in the sheet and the capped alert'
inputs: []
binding: sha256:5b5b5978feb45f4ae7938b02f4c53de6d00d2cca9e647023af0e7ca6979f68f5
---

# Handoff: Codex credit balance on the usage bar: 'on credits' chip the moment the plan window stops paying, balance and banked resets in the sheet and the capped alert

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-4827cb
```

## Scope

Codex credit balance on the usage bar: 'on credits' chip the moment the plan window stops paying, balance and banked resets in the sheet and the capped alert

## Inputs

- None declared.

## Work order

Erik 2026-11-02 14:41 after the 100% investigation: 'let's add credit balance too so we know when that occurs'. The green bar is the tmux @holy_usage_v1 segment the usage probe publishes. The probe now reads credits (balance, hasCredits, unlimited) and ordinaryUsageAllowed from account/rateLimits/read (the rollout fallback infers 'on credits' from the balance plus a spent primary window), writes them to latest.json under codex.credits, and the segment shows a dim 'credits 58,242' while the plan pays and a yellow 'on credits 58,242' chip once it does not, before the ↻N resets counter. Swift: HolyClaudeUsageSnapshot.codex (plan, resetCredits, credits), a Codex credits line in the usage detail sheet, and the capped alert names the balance and resets. Tests: HolyCodexCreditsTests (Python mirror + parser). Receipts .dev/codex-credits.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-4827cb`.
4. Commit with `Manna: mn-4827cb` and run `agent-do manna done mn-4827cb` only after the work is verified.
