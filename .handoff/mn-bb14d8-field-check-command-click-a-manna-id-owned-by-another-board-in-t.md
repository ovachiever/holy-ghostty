---
workflow: 2
manna: mn-bb14d8
track: mn-9a97cc
source: mn-8993cd installed/live acceptance; builder return 2026-11-11, commit 2f624db29
base_commit: 2f624db29e1f9cfc9ba25cb20efcbd2eec6b4022
scope: 'field check: Command-click a Manna id owned by another board in the installed Holy — lands on the owner with the item selected (mn-8993cd acceptance)'
inputs:
- mn-8993cd installed/live acceptance; builder return 2026-11-11, commit 2f624db29
binding: sha256:b8945fba3bb347fb5cf3928b9e8524bde2a4da23af29ad9b40d6c1672ba741eb
---

# Handoff: field check: Command-click a Manna id owned by another board in the installed Holy — lands on the owner with the item selected (mn-8993cd acceptance)

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-bb14d8
```

## Scope

field check: Command-click a Manna id owned by another board in the installed Holy — lands on the owner with the item selected (mn-8993cd acceptance)

## Inputs

- mn-8993cd installed/live acceptance; builder return 2026-11-11, commit 2f624db29

## Work order

Installed/live acceptance for mn-8993cd (code 2f624db29). The builder lane was barred from install, launch, screenshots and live session work, so this check needs the installed app and real panes.

Preconditions: Holy built and installed from a commit at or after 2f624db29 with scripts/install-holy-ghostty.sh and launched by path: open /Applications/Holy\ Ghostty.app. The remote case needs the same build on the MacBook (push, then pull and build there): the Board client and the Host Link census both changed on the viewing side.

Expect, local, origin board that is not the owner (the 2026-11-11 click): in a holy-ghostty session on the Studio, Command-click an id that lives only on agent-do (mn-f568d0 when this was written; confirm with agent-do manna show <id> --json from agent-do). The Board opens on holy-ghostty filtered to the id and shows one waiting line under the lens chips: a spinner, the text 'Finding <id>: N of M other boards on this Mac read…', and a seconds counter. Measured through the same client and CLI on 2026-11-11: 38.7 s on the Studio's 35-root estate, where aldebaran-group alone takes about 29 s to read. The Board then switches to agent-do with the item selected, the inspector showing its state and [claim & build], and no line left over. Nothing is claimed and no worker opens.

Expect, local, origin without a board: from a shell whose pane sits in ~/Custom-Coding, Command-click the same id. Same waiting line, then agent-do with the item selected (35.6 s measured). No board is created at the umbrella: ls -d ~/Custom-Coding/.manna still fails.

Expect, remote (the 2026-11-03 click): on the MacBook, in a Studio session whose tmux option @holy_working_directory is the umbrella while its pane lives in agent-do (compare tmux -L holy show-options -t <session> @holy_working_directory with tmux -L holy display-message -p -t <session> '#{pane_current_path}'), Command-click an agent-do id cited in that pane. Once that host's sessions have been refreshed after the new build started (Hosts refresh, Sync, or the periodic metadata refresh), the crumb reads 'agent-do via <host>' at once, the item is selected, and no search line appears. If the click comes before that refresh it starts at 'Custom-Coding via <host>', shows the waiting line, and still lands on agent-do; a remote search reads that host's boards one at a time, so it can run well past a minute. Record which of the two happened and how long it took.

Expect, negative: Command-click an id that is on no board: 'No item <id> was found on the N boards read on this Mac. Search this board or choose another from estate.' stays on screen through at least one live refresh of the origin, above the origin's own failure line when it has one. Command-click, from a holy-ghostty session, an older agent-do id that agent-do's registered worktrees also carry (125 of its 224 ids on 2026-11-11): '<id> exists on agent-do, agent-do-…. Choose its board from estate.'; choosing agent-do from estate selects the item.

Receipts: the crumb, the line's text and the seconds it reached, the selected row, agent-do manna show <id> --json before and after (claimed_by unchanged), and a note of any wording or behaviour that differs from the above. Source receipts for the build are under .dev/verification/mn-8993cd/. A failed check is a new item; nothing reopens mn-8993cd.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-bb14d8`.
4. Commit with `Manna: mn-bb14d8` and run `agent-do manna done mn-bb14d8` only after the work is verified.
