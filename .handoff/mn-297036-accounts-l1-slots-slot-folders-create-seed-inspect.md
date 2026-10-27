---
workflow: 2
manna: mn-297036
track: mn-0819fa
source: .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
base_commit: 5f233da653599d260c695ca2971c0f0c64b840a6
scope: '[ACCOUNTS][L1][SLOTS] Slot folders: create, seed, inspect'
inputs:
- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md
binding: sha256:0bafb4d5029b95c6dc6cce2c124733da2e2195186a239fef198e642b3f2e94f5
---

# Handoff: [ACCOUNTS][L1][SLOTS] Slot folders: create, seed, inspect

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-297036
```

## Scope

[ACCOUNTS][L1][SLOTS] Slot folders: create, seed, inspect

## Inputs

- .handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md

## Work order

### Authority

Erik ratified the program on 2026-10-27 (plan section 1). Plan of record: `.handoff/HOLY-CLAUDE-ACCOUNT-SLOTS-PLAN-2026-10-27.md`, committed at `5f233da653599d260c695ca2971c0f0c64b840a6`, sha256 `4e1426e99bcd25eaea0de2179c110a2b5bd61d45789d083171f217dddded2719`. Claim through the board, set coord focus with the owned paths before editing, and never edit a path under a live foreign claim. Every quantity comes from the plan's section 5 or names its authority; a bare bounding literal is a defect.

### Owned paths

`scripts/holy-claude-account-slot.sh`, `scripts/test-holy-claude-account-slot.sh`, and a short page next to where the kernel-zone scripts document themselves. No Swift.

### Deliverables

1. `scripts/holy-claude-account-slot.sh` with four verbs. `create <index>`: refuses index 1 (that is `~/.claude`) and any folder that already exists; builds `~/.claude-<index>` to plan section 3: symlinks back to `~/.claude` for `settings.json`, `CLAUDE.md`, `commands`, `hooks`, `skills`, `plugins`, `projects`, and every other top-level entry the script header classifies as shared; seeds `.claude.json` from `~/.claude.json` with `oauthAccount` removed and everything else kept, mode 0600; never copies `.credentials.json`, `.api-key`, or anything from `~/.claude-1m`. `status [index]`: per slot prints path, the keychain service name per plan section 3 (NFC path, first 8 hex of SHA-256; the older `Claude Code-<h>` name as fallback), the `claude auth status --json` result, and whether a `.credentials.json` exists in the slot. `login <index>`: prints the exact `CLAUDE_CONFIG_DIR=<path> claude auth login` command and the paste-a-code steps for a remote terminal; it never runs the login. `registry`: writes `~/Library/Application Support/Holy Ghostty/claude-accounts/slots.json` atomically, mode 0600, as a list of `{index, path, created_at}` with slot 1 always present.
2. The script header classifies every top-level entry of `~/.claude` as shared, own, or never, with the rule that decided each; that list is the contract L3 and L4 read.
3. `scripts/test-holy-claude-account-slot.sh` runs against a temporary HOME and proves: `create` builds the contract; a second `create` of the same index refuses with a non-zero exit and writes nothing; the seed drops `oauthAccount` and keeps every other key; `.credentials.json` and `.api-key` are absent from the slot; the registry parses and lists slot 1; `status` handles a signed-out slot and a missing keychain item without printing a secret.

### Acceptance

1. The test script passes and is wired into the project's shell test entry point the way `scripts/test-holy-kernel-zone-usersample.sh` is.
2. On the Studio, `create 2` yields a folder whose `claude auth status --json` reports signed out and whose `.claude.json` has no `oauthAccount`; a listing of `~/.claude` and `~/.claude-1m` before and after is identical.
3. No verb writes to any keychain item, to `~/.claude.json`, or to any slot's `.claude.json` after seeding.

### Verification and return

Record the command transcript and the before/after listings in `.dev/`. Seal this handoff, commit the owned paths with the `Manna: mn-297036` trailer, then `done`. L2, L3, L4 and L7 are released by this item.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-297036`.
4. Commit with `Manna: mn-297036` and run `agent-do manna done mn-297036` only after the work is verified.
