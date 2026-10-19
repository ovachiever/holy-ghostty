---
workflow: 2
manna: mn-8bb8f7
track: mn-5db142
source: null
base_commit: 7d149dbcb897265a9d6d6650470ba263a9a3f547
scope: '[DESIGN REVIEW] Holy Host Link: one persistent connection per host'
inputs: []
binding: sha256:412e595c3c88d87296581d1d2dd2d26546b7835f4883aee75963e947571a50ef
---

# Handoff: [DESIGN REVIEW] Holy Host Link: one persistent connection per host

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-8bb8f7
```

## Scope

[DESIGN REVIEW] Holy Host Link: one persistent connection per host

## Inputs

- None declared.

## Work order

Review .handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md before any code. Answer its section 8 questions, check every section 2 fact against the source or a measurement, and flag anything in section 4.5 that is still load-bearing. Output: a review section appended to the design file; no code.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-8bb8f7`.
4. Commit with `Manna: mn-8bb8f7` and run `agent-do manna done mn-8bb8f7` only after the work is verified.

## Review delivery, 2026-10-19

- Reviewer: `codex-01a1551127cc74a2`. Source pin: `27014d0f5f99b51b28c237eb3db9e0a1fa180da1`.
- Erik's current request expands the output from comments to an audited engineering specification. The original proposal remains inside a collapsed historical section of `.handoff/HOLY-HOST-LINK-DESIGN-2026-10-19.md`; sections 9 through 18 are the normative design candidate.
- Audited all nine original evidence rows, answered all six original review questions, and recorded the load-bearing behavior that cannot simply be deleted. The source inventory is 17 transport call sites across 13 files, including the previously omitted Archive adapter.
- Delivered ownership and transport boundaries, versioned protocol/framing, snapshot/coverage/identity rules, cancellation and unknown mutation outcomes, journal preservation, a separate pane-pool contract, phased migration, and 18 acceptance scenarios mapped to 12 invariants.
- Documentation checks passed: `git diff --check`, explicit repository-path existence, call-site counts, balanced Markdown code/details blocks and table columns, all requirement/test IDs, and no unfinished markers in the new specification. These are document/source checks, not runtime acceptance.
- No application code, installs, app launches, SSH connections, tmux operations, sshd/Tailscale changes, or application tests were performed. The cleared incident was not reproduced and its precise leak mechanism remains unproven.
- Review delivery can close this review item. Independent review, Erik's design ratification, P0 feasibility/reproduction, implementation, and installed acceptance are separate and still pending. Existing field items `mn-b6f422` and `mn-ffc2a4` remain open.
- Required export destinations: iCloud Transfer copy of the specification; Obsidian `+/2026-10-19 Holy Host Link Engineering Spec and Audit.md` in Erkverse. The repository document remains canonical.
- Export verification: repository and Transfer specification SHA-256 `c4dcae27f058773d2e0a8e6dafb29e2e114d15518c19a73bc6f6e8c2f62e2670`; the complete body is also present in the vault note. `agent-do obsidian save` wrote the note before its index step failed. A canonical `refresh --json` diagnosed `PermissionError`, errno 1, while scanning the vault root. Note delivery is verified; vault search-index refresh remains blocked by OS permissions. No alternate save path or permission change was used.
- Lessons logged by this review: 6 new; decisions logged: 0 new. Proposed design choices are not recorded as ratified decisions.
