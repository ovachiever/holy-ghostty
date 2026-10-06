---
workflow: 2
manna: mn-742b41
track: mn-9a97cc
source: Erik 2026-10-05 side quest; Erik 2026-10-06 build next after discussion
base_commit: 3b7541c5f78b593f7cf3a4b9a84eaefcbfcaddc9
scope: '[P1][PANES][EDITOR] Terminal-native editor and files pane beside the focused session (design first, then build)'
inputs:
- Erik 2026-10-05 side quest; Erik 2026-10-06 build next after discussion
binding: sha256:8d1f8064cc2f356705fc27922b80c018d7e014c958b168e0c80d6a05877282f5
---

# Handoff: [P1][PANES][EDITOR] Terminal-native editor and files pane beside the focused session (design first, then build)

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-742b41
```

## Scope

[P1][PANES][EDITOR] Terminal-native editor and files pane beside the focused session (design first, then build)

## Inputs

- Erik 2026-10-05 side quest; Erik 2026-10-06 build next after discussion

## Work order

Erik 2026-10-06: build next, after a full discussion of the look and of where and how it launches. This item holds the facts gathered for that discussion and becomes the work order once the design is settled; do not build from this text. Ask: a file editor and explorer inside Holy without embedding VS Code. Facts, Studio, 2026-10-06: nvim, helix, yazi, lf, ranger, broot are not installed; vim 9.1 (/usr/bin/vim), fzf 0.74.4, ripgrep 14.1.1, bat 0.26.1, tmux are; the code command is Cursor's. Facts, Holy: a pane slot holds a roster session (HolyPaneLayout assigns session ids to slots; splitPaneRight with a clone config creates a new session), so anything shown in a pane is a roster row today; runtimes are shell, claude, codex, opencode (HolySessionRuntime); a launch spec carries runtime, title, workingDirectory, command, transport, tmux spec, environment (HolySessionLaunchSpec); the footer Panes control offers Single, Split Right, Split Down, Triple, Quad; the only global shortcut is Command-N; Holy has no WKWebView. To settle before the work order: (1) identity: a roster session running the editor in the focused session's working directory, or a pane slot that is not a row; (2) look: what the pane shows (editor plus a file tree, or a file manager that opens files into the editor), width and placement relative to the focused session, title; (3) launch: footer Panes entry, roster row action, keyboard shortcut, or automatic when a session is focused; (4) tools: which editor and file manager, and their installation on the Studio and on remote hosts (new dependencies need Erik's yes); (5) remote hosts: the editor runs on the session's host inside its tmux, over the existing SSH transport; (6) restore: does the editor pane survive crash restore like other sessions. Replace this description with the work order after the discussion.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-742b41`.
4. Commit with `Manna: mn-742b41` and run `agent-do manna done mn-742b41` only after the work is verified.
