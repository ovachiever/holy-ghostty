---
workflow: 2
manna: mn-b0a08f
track: mn-0819fa
source: .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
base_commit: 5f233da653599d260c695ca2971c0f0c64b840a6
scope: '[ACCOUNTS][L7][ARCHIVE] One entry per shared transcript; resume under the recorded slot'
inputs:
- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
binding: sha256:75a7d52e713288345c14078d19542442c9f3543437abf86b3be5afbc06a0e128
---

# Handoff: [ACCOUNTS][L7][ARCHIVE] One entry per shared transcript; resume under the recorded slot

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-b0a08f
```

## Scope

[ACCOUNTS][L7][ARCHIVE] One entry per shared transcript; resume under the recorded slot

## Inputs

- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md

## Work order

### Authority

Erik ratified the program on 2026-10-27 (plan section 1). Plan of record: `.handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md`, committed at `5f233da653599d260c695ca2971c0f0c64b840a6`, sha256 `4e1426e99bcd25eaea0de2179c110a2b5bd61d45789d083171f217dddded2719`. Claim through the board, set coord focus with the owned paths before editing, and never edit a path under a live foreign claim. Every quantity comes from the plan's section 5 or names its authority; a bare bounding literal is a defect.

### Owned paths

`macos/Sources/HolyGhostty/Archive/HolyArchiveProviders.swift` and the resume launch spec in `Archive/HolyArchiveFederation.swift`, plus tests. On 2026-10-27 `codex-01a17ee803957282` holds archive provider work in these files: claim only after it lands, through coord, and rebase on its result.

### Deliverables

1. `allSessionDirectories` resolves each candidate `projects` directory to its real path and keeps one root per real path, so a slot folder whose `projects` is a symlink to `~/.claude/projects` adds no duplicate.
2. The display-only resume command for `.claude-<suffix>` roots uses the session's recorded slot when Holy knows the session, else the router's pick; it no longer invents a `claude-<suffix>` launcher name.
3. Archive resume launches carry `claudeConfigDirectory` from the recorded slot, else the router.

### Acceptance

1. With slots 2-4 present and their `projects` symlinked, the archive count equals the count with slot 1 alone, and `~/.claude-1m/projects` (a real directory) still contributes its own transcripts.
2. Resuming an archived slot 2 session from the archive launches it on slot 2.

### Verification and return

Focused archive tests, install, launch by path, Erik reviews the archive list. Receipts in `.dev/`. Seal, commit with `Manna: mn-b0a08f`, `done`.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-b0a08f`.
4. Commit with `Manna: mn-b0a08f` and run `agent-do manna done mn-b0a08f` only after the work is verified.
