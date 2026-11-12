---
workflow: 2
manna: mn-705d1f
track: null
source: Erik, 2026-11-12 16:31, two screenshots of the failed mn-94da98 click; measurements from agent-do session c3f1ed43
base_commit: c2f5843d91adb2b2e700959de7502a20587919ec
scope: '[P1][BOARD][LINKS] A clicked mn- id opens its own board at once: locate first, never read the whole estate to prove it'
inputs:
- Erik, 2026-11-12 16:31, two screenshots of the failed mn-94da98 click; measurements from agent-do session c3f1ed43
binding: sha256:1681d63678b935170f0685cc9ebeafd0b3f22cafc17be5bc4430219179bd96a2
---

# Handoff: [P1][BOARD][LINKS] A clicked mn- id opens its own board at once: locate first, never read the whole estate to prove it

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-705d1f
```

## Scope

[P1][BOARD][LINKS] A clicked mn- id opens its own board at once: locate first, never read the whole estate to prove it

## Inputs

- Erik, 2026-11-12 16:31, two screenshots of the failed mn-94da98 click; measurements from agent-do session c3f1ed43

## Work order

Observed 2026-11-12 on the Studio: command-clicking mn-94da98 (a holy-ghostty item) from a session in agent-do opened the agent-do board, searched for about 100 seconds (29 of 34 other boards read at 86 s), then failed: 'Could not resolve mn-94da98: /Users/erik/Custom-Coding/aldebaran-group could not be read, so a unique match is not proven. Host Link child: read_timed_out'. The item was never shown. Cause: HolyMannaBoardLinkResolver.resolve reads the origin board, then the full derived state of every other registered board (35 registered here) to prove uniqueness, and one unreadable board vetoes a match already found. Measured the same afternoon: 'agent-do manna state --json' on aldebaran-group takes 25.31 s; 'agent-do manna show mn-94da98' run from the wrong board answers in 0.37 s naming the board that holds it ('it lives on holy-ghostty'); a plain text scan of every .manna/issues.jsonl under Custom-Coding finds the one holder in 0.054 s. Required behavior: resolve by locating the id, not by reading boards. Ask the host for which registered boards hold the id (the lookup manna already performs for its wrong-board pointer), open the holder directly, and never open the origin board first when it does not hold the id. One holder opens at once. Several holders show a chooser naming each board. A board that cannot be read is reported beside the result and never blocks a match found elsewhere. Whether agent-do needs a new machine-readable locate verb or an existing surface suffices is a taxonomy decision for Erik before any agent-do code; record the counterpart if one is filed. Supersedes the prove-by-full-read rule from mn-5a26f9 and the absent-board amendment mn-8993cd. Verification: (1) with 35 registered boards including one made unreadable, clicking an id held by exactly one other board shows that item in under 2 seconds, measured; (2) the origin board is never displayed for an id it does not hold; (3) an id on two boards shows a chooser; (4) an id on no board says so within the same bound; (5) remote hosts take the same path through Host Link; (6) tests cover each case with a slow and a failing board fixture.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-705d1f`.
4. Commit with `Manna: mn-705d1f` and run `agent-do manna done mn-705d1f` only after the work is verified.
