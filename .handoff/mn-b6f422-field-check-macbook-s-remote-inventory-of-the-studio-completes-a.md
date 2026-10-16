---
workflow: 2
manna: mn-b6f422
track: mn-5db142
source: null
base_commit: 57fceab91f7ff6a8919d5a45682da9142028548e
scope: 'field check: MacBook''s remote inventory of the Studio completes and stamps remote_hosts.last_discovered_at (mn-252fae)'
inputs: []
binding: sha256:741d133b45096d5b29d601335a74afe05be06028593036e45fa3942b679d6100
---

# Handoff: field check: MacBook's remote inventory of the Studio completes and stamps remote_hosts.last_discovered_at (mn-252fae)

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-b6f422
```

## Scope

field check: MacBook's remote inventory of the Studio completes and stamps remote_hosts.last_discovered_at (mn-252fae)

## Inputs

- None declared.

## Work order

Only Erik's MacBook can run this: after the MacBook agent pulls the mn-252fae commit from the Studio and rebuilds/installs, open Hosts, refresh the Studio, and wait for the detail pass to finish (one bounded process per session, ~0.9 s each, up to 6 at a time). Pass: sqlite3 'file:~/Library/Application Support/org.holyghostty.app/HolyGhostty/holy-ghostty.sqlite3?mode=ro' "select label, last_discovered_at from remote_hosts" shows a fresh timestamp (it has read 2026-10-09T01:20:38Z since the fleet outgrew the old whole-fleet cap), and the MacBook log no longer prints 'Tmux discovery for eriks-mac-studio timed out after 5/30 seconds' every five minutes. Fail: file the exact log line as a new item.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-b6f422`.
4. Commit with `Manna: mn-b6f422` and run `agent-do manna done mn-b6f422` only after the work is verified.
