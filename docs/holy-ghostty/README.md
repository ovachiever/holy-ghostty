# Holy Ghostty Guide

Holy Ghostty manages live terminals, project boards, and a conversation library
in a native macOS workspace. Sessions run locally or through SSH and tmux.

## Start a Session

Install tmux and the runtime you want to use on the session host. Holy supports
Shell, Claude Code, Codex, Antigravity, Factory Droid, Cursor CLI, Sourcegraph
Amp, and OpenCode v2 launches.
Holy Shoggoth (experimental) adds optional local and remote continuation workspaces; use
profiles such as `Local continuation` and `Remote continuation`.

1. Use `Hosts ▸ Manage Hosts…` to add an SSH host, or `Hosts ▸ Import` for SSH
   config or Tailscale hosts.
2. Select a launch profile from the roster's `…` menu and set the default.
3. Click `New` to start a tmux session from that profile.
4. Click `Attach` to discover and reconnect existing tmux sessions on any host.

Holy generates a Local Mac profile and profiles for configured SSH hosts.
On first profile creation, a single configured SSH host becomes the default.
With zero or multiple SSH hosts, Local Mac is the default.

Launch settings include runtime, command, directory, repository, environment,
initial input, transport, and tmux socket and session name. Templates preserve
reusable launch settings. Worktree strategies use a direct directory, attach
an existing worktree, or create a managed worktree.

The default local `tmux -L holy` server starts through the separate launchd job
`org.holyghostty.tmux`. That process isolation protects its sessions from an app
force-quit. It does not keep processes alive through a host reboot; use Restore
to recreate interrupted sessions.

`Help > Welcome & Setup…` opens the guided tour and CLI Readiness checks for
Claude Code, Codex, Antigravity, Factory Droid, Cursor CLI, Sourcegraph Amp,
and OpenCode v2. Readiness reports executable,
authentication, and lifecycle integration facts on the selected host.

## Navigate the Workspace

The roster stays visible beside Terminal, Board, and Library. `Library` and
`Board` occupy the terminal area. Their `‹ terminal` link returns to live panes.

| Control | Action |
|---|---|
| New | Starts a session from the default launch profile. |
| Clear | Detaches all roster sessions and leaves tmux running. |
| Attach | Opens the hosts sheet to discover and reconnect existing tmux sessions. |
| Restore | Opens crash, reboot, and history recovery to recreate sessions. |
| Library | Opens indexed conversation history. |
| Board | Opens the focused Manna board or estate. |
| Inbox | Opens GitHub attention. |

Unknown discovered sessions remain in the hosts sheet for explicit attachment.
In the hosts sheet, **Attach All** reconnects every discovered session on the
selected connection, including rows hidden by search; **Attach Selected**
reconnects only the selected visible rows. Neither starts a tmux session or
resumes an agent.

The `Hosts` menu manages SSH host records, imports from SSH config or Tailscale,
and sets the default host. `Session` offers per-harness launches, host-scoped
shell creation, reattach, detach, kill, and `Sweep Done Workers…` to close
finished worker sessions in one confirmed pass. `Help ▸ Welcome & Setup…`
reopens the guided first-run sheet.

The footer selects Single, Split Right, Split Down, or Quad. These layouts
arrange whole Holy sessions. Each visible session receives a pane-position
label in the roster. Drag the roster divider to change its width.

The Sort selector offers four arrangements:

- Classic groups sessions by runtime, including the seven coding harnesses,
  Holy Shoggoth (experimental), and Shell.
- Triage groups sessions by attention state.
- Focus puts sessions pinned to Today first.
- Lead groups workers under their Leads in collapsible drawers, followed by
  Unassigned Workers and standalone sessions.

A new worker appears under its Lead for 3m33s. Manual collapse ends that launch
peek; the selected worker and workers needing attention remain visible. Use
**Assign to Lead** on a worker to choose a parent. An explicit parent can belong
to another repository and remains authoritative if that Lead disappears.
Untagged workers use the most recently active Lead in the same host/repository;
workers with no matching parent stay under **Unassigned Workers**.

Session menus include notes, Today pinning, Mark Unread, duplicate, detach,
and kill. Detach preserves tmux. Kill verifies the target and waits for absence;
an uncertain identity or failed kill remains an error.

| Shortcut | Action |
|---|---|
| Command-N | New session. |
| Command-B | Board. |
| Command-W | War Plan, the focused board's dispatch table, as a popup. |
| Command-L | Library. |
| Command-I | GitHub dock. |
| Command-R | Restore (View ▸ Restore Sessions…). |
| Option-Q | Kill the selected tmux session. |
| Command-Delete | Kill the selected session immediately, no confirmation. |

Holding Command with the pointer over the roster turns each session indicator
into an immediate kill control. Kills report failures inline on the row.

## Board

Board requires [`agent-do`](https://github.com/ovachiever/agent-do) on the selected host and a Manna board in the project.
Its estate view lists available boards. Select a board to inspect its work,
asks, peers, claims, needs, drops, and health. The board context follows the
selected session's repository or working directory unless you choose a board
from the estate.

The ledger shows item state, claimant, track, priority, and age. Select an item
for its description, blockers, handoff, and available actions. Column grips
resize adjacent columns. Narrow windows switch between list and detail.

Claim, done, release, close, promote, delete, unblock, handoff sync, and safe
repair actions show confirmation before invoking the corresponding Manna CLI
command. The board displays command failures and refreshes after completion.

Type in `ask AI · grep · ⌘K` to filter rows. Press Enter to ask about the board.
The answer includes clickable item citations and the model used. The question
uses board data including completed items. A changed board invalidates its
cached answer. Requests that exceed the input bound stop with an explanation.

Choose a coding runtime and a worker model in the item detail,
then click `[claim & build]`. Confirm the repository, runtime, and handoff.
Holy opens a worker session with instructions to claim first and verify the
sealed handoff. Only ready, open items with an available sealed handoff can
dispatch. The worker's claim result determines ownership.

Headless dispatch is also available through `agent-do manna dispatch`, which
resolves runtime, model, and isolation from the board's staffing configuration.
`Session ▸ Sweep Done Workers…` and `agent-do manna reap` close finished worker
sessions after verification.

A ticket that carries a Manna `dispatch` block sets the worker pickers when it
is selected: the lab, model, and level Manna resolved for it against
`~/.agent-do/manna/staffing.yaml`. A line under the pickers says so. Change them
for one launch; the change is not saved. A ticket without a `dispatch` block
leaves the pickers on your last saved choice.

### War Plan

`Command-W` opens War Plan from the terminal, the Board, or the Library, and
closes it when it is up. So do `View ▸ War Plan` and the Board's
`[war plan · ⌘W]`. A presented sheet keeps `Command-W`.

War Plan is a popup over the whole window, including the session roster. The
workspace stays visible in the margin around it and does not change: the
terminal, Board, or Library that was showing is still there when the popup
closes, and the keyboard returns to it. `Command-W`, Escape, a click on the
dimmed margin, or `[× Esc / ⌘W]` closes it. Escape in the search field clears
the search first. `Command-B` and `Command-L` close the popup and open their
face. Session shortcuts do nothing while it is up.

The popup shows the plan of the board the Board is on, or the focused session's
board when the Board is closed. The board pill in its header lists every
registered board and switches to another one; with no board in focus the popup
opens on that list. Its track picker and search (`/` or `Command-F`) are its
own and do not change the Board's.

The header names the parent tracks of the rows listed and counts the plan:
items, done, in progress, ready, blocked, and the wave that is current.

The table lists the board's items in waves. A wave's rows can start once the
waves before it are finished: an item sits one wave after its furthest standing
blocker, and never earlier than its ticket's `dispatch.wave_hint`. Every cell
wraps to as many lines as its words need. Nothing is cut to one line.

| Column | Shows |
|---|---|
| Wave | The wave and when its rows can start, such as `Launch all 3 now`, `4 parallel after Wave 1`, or `Final Gate`. The wave's first row adds its done count and `[Launch Wave N · count]`. |
| Manna Item | The id, the title's tags, the whole title, and a badge: done, in progress, ready, blocked, lead review, or your check. A ready builder row has `[Claim & build]`; a claimed row has `[Open]`, which focuses the session holding the claim. |
| Lab | The assigned coding runtime (Claude, Codex, Antigravity, Droid, Cursor, Amp, or OpenCode) with the tier or explicit model and level from the ticket's dispatch block; Human for your own check; Lead for a review. A ticket with no dispatch block shows the worker pickers' saved lab as `picker default`. |
| Parallelism & Isolation | The unfinished rows sharing the wave, by id, and the ticket's checkout isolation. The row's own track is named first; past five ids the rest are counted. A lone row is `Single lane`; the plan's last row is `Final release gate`. |
| Blocked By (Waits On) | Blockers that still stand, or `None`. |
| Unlocks | Items waiting on this one, `None`, or `Final Gate`. |
| Scope & Why This Lab | The ticket's dispatch rationale. Without one, the ticket's summary, or the opening of its description. |

Manna ids are gold. In the last column, backticked spans and code identifiers
are blue, file and folder paths are cyan, and command flags are violet.

Finished waves fold to one line each; that is the default. Press `c`, or click
`fold finished` or a folded wave, to show finished rows crossed off in their
wave. The choice is remembered. Opening the plan scrolls to the first wave that
still has work.

Manna removes a finished item from the blockers of the items that waited on it.
A finished item therefore keeps its wave only if its ticket carries a
`wave_hint`. A finished item without one is listed above the plan under
`Done earlier`.

`[Launch Wave N · count]` opens a pre-flight sheet over the popup, listing the
wave's unlocked builder rows with the lab, model, and level each will start
with. Rows whose ticket names a reviewer or the operator are left out and
counted in the sheet's heading. A row's own `[Claim & build]` opens the same
sheet for that one row. Change any row, or clear its checkbox, then press
Return. Holy reads the board once and checks every included row exactly as the
Board's `[claim & build]` does. If any row is refused, nothing launches and the
sheet names the row and the reason. Otherwise each worker opens with
instructions to claim first. Escape closes the sheet.

Manna IDs printed in any terminal pane render in the configured highlight
color (`holy-manna-highlight-color`, default `#FFB86C`; disable with
`holy-manna-highlight = false`). Command-click an ID to open its item in Board
mode. Resolution prefers the session's own board, then a unique estate-wide
match; ambiguous or unknown IDs open board search. Dispatch keeps its
confirmation sheet.

Board digests use the configured fast model and cache by content. Board answers
use the deep model shown in the answer controls. Claude routes require an
available, authenticated Claude CLI. OpenAI routes require `OPENAI_API_KEY`
in the app process environment. Model requests send the supplied board text
to the selected provider.

## Library

Library indexes these provider histories:

| Provider | Browse and search | Resume in roster |
|---|---|---|
| Claude Code | Yes | Yes |
| Codex | Yes | Yes |
| Antigravity | Yes | Yes |
| Factory Droid | Yes | Yes |
| Cursor | Yes | Yes (CLI chats; IDE history is browse-only) |
| Sourcegraph Amp | Yes | Yes |
| OpenCode | Yes | Yes |
| Shoggoth (experimental) | Yes | No |

Opening Library loads indexed sessions and starts an incremental update by
default. The update menu offers `incremental update`, `full reindex`, and
`generate missing embeddings`. Progress and errors appear in the Library.

Select a parent session to inspect its children and conversation details.
Open a transcript to read, find text, and copy the conversation. Local rows
support tags, notes, and generated titles. Project labels use provider directory
metadata. The Library lists the displayed count and total count separately.

Library also imports, once, the conversations the standalone `agent-sessions`
index retained, including those whose provider files have since been deleted.
The status line reports the import and names anything it could not reconcile.
A retained conversation reads and searches like any other. Where a resume
command would be, it says why there is none: its provider transcript was not
on this Mac when Holy imported it. Where Holy had indexed a conversation
itself, any message the old index held that Holy's transcript does not hold
word for word is kept beside the conversation as retained text.

### Search

Type words or a natural-language description in the search field. Filters use
this syntax:

```text
harness:claude-code project:my-project after:7d cache invalidation
harness:codex before:2026-01-01 #tag:release
```

Provider filter names are `claude-code`, `codex`, `antigravity`, `droid`,
`cursor`, `amp`, `opencode`, and `shoggoth` (experimental). Date filters accept calendar dates and relative hours, days, weeks,
or months. Search combines full-text matches and available semantic vectors.
Matching child sessions lead back to their parent conversation.

Keyword search needs no model credentials. Semantic search needs an embedding
provider key in the app process environment and indexed embeddings. The provider
setting is `holy.archive.embedding.provider`:

| Setting | Required environment variable |
|---|---|
| openai (default) | OPENAI_API_KEY |
| voyage | VOYAGE_API_KEY |
| cohere | COHERE_API_KEY |
| off | None; keyword search only. |

For example, select a provider with:

```bash
defaults write org.holyghostty.app holy.archive.embedding.provider openai
```

Generate missing embeddings from the update menu after configuring credentials.
Embedding requests send indexed text to that provider. If semantic search is
unavailable, Library keeps keyword results and states the reason.

### Research Chat

The researcher searches the library and reads supporting sessions through
its tools. It requires `OPENAI_API_KEY` in the app process environment.
Choose the model and reasoning effort, enter a question, and submit it.
Research requests send retrieved conversation content to OpenAI.

Chats persist in the Library database. The chat controls open recent chats,
start a new chat, copy the transcript, and expand the research view. Research
chat failure appears in the conversation.

### Remote Libraries

Configured SSH hosts contribute existing `holy-archive.sqlite3` indexes.
Each remote host needs Python 3 with SQLite support and a populated Holy library.
The viewer reads the remote index over managed SSH; it does not crawl provider
history or create an index on that host.

Rows preserve host identity. Cached results display freshness and connection
errors. Search combines local and remote matches; remote semantic matches use
compatible stored vectors. Host-qualified identities keep conversations with
the same provider ID distinct across machines.

Remote transcripts and annotations are read-only. Edit tags, notes, and titles
on the owning host. `resume in roster` builds a provider-specific command and
uses the source host's SSH destination and tmux socket. The provider executable
and project directory must be available there.

## Session Restore

After a tmux server disappears, the workspace banner, `View ▸ Restore Sessions…`,
and Session History open the restore sheet. Sessions are grouped by shutdown.
Choose a row or a shutdown group to restore.

Captured provider identity selects the conversation directly. Otherwise the
Library resolves candidates by provider, project, and activity time.
Assignments are unique across the restore group. Ambiguous rows offer a picker.
Missing history offers an explicit shell-only recreate. Resolution failures
remain retryable.

Resume commands are `claude --resume`, `codex resume`, `agy --conversation`,
`droid --resume`, `cursor-agent --resume`, `amp threads continue`,
and `opencode --standalone --session` with the selected conversation ID. Executable discovery
checks the target environment and supported fallback directories. Session notes
remain visible in restore rows.

If a live pane reports a different native conversation from the saved row,
Restore offers **Re-key…**. Confirming stops that pane's running work and resumes
the saved conversation. Holy rechecks the pane before replacement and waits for
native confirmation before attaching it. Missing identity evidence blocks the
action. An uncertain result offers **Check Again**, which observes the saved
attempt and never repeats the replacement. Batch Restore never re-keys a pane.

Clear preserves attention metadata while the session remains in history, so
readopting the same session keeps its seen, unread, and last-used state.

## Agent Indicators

Enable **Authoritative Agent Indicators** in `Settings (Command-,) > Harnesses & Indicators`. Holy installs
owned lifecycle hooks for Claude Code, Codex, Antigravity, Factory Droid, and Cursor CLI, a Codex turn
notifier, and OpenCode and Sourcegraph Amp plugins. Other handlers remain intact. Codex requires
`/hooks` approval. Holy installs the OpenCode v2 state plugin at
`~/.config/opencode/plugins/holy-agent-state.ts` and the Amp state plugin at
`~/.config/amp/plugins/holy-agent-state.ts`. OpenCode's plugin reports standalone events
and routes shared-service events, including `opencode attach` clients, to one
foreground pane using conversation identity or a unique working-directory
match. Ambiguous or changed routing is refused. Running sessions need to load
the installed integration before they can publish state.

| Indicator | Meaning |
|---|---|
| Spinner | A committed working event remains valid and process evidence supports it. |
| Question mark | A question, permission request, or failure needs attention. |
| Green dot | A reply is unread. |
| Blue dot | A real user prompt occurred within 24 hours. |
| Grey dot | No prompt occurred within 24 hours, but another activity axis is within 48 hours. |
| Sleeping Z | No activity axis is within 48 hours. |

A static watcher eye identifies a scheduled wakeup. Its tooltip shows the fire
time. Git risk icons identify shared worktrees, branches, and changed-file
conflicts across separate worktrees.

Seen state belongs to the tmux host. Focusing a visible session acknowledges the
producer event across attached Macs. A background selection does not. Mark
Unread writes a shared tombstone. Questions and permissions remain until a
resolving provider event arrives.

The host journal preserves identity, lifecycle, finished, prompt, and seen
registers across reboot. Clear and reattachment reconstruct state from the host.
Local row creation never counts as a user prompt. Hook envelopes contain bounded
metadata without prompts, responses, or terminal text.

Phase labels such as Ready and Working also use terminal and shell-integration
telemetry. These heuristic labels do not determine the roster indicators.

## Usage Guard

Run `Enable Claude Usage Guard…` from the app menu. Holy installs its probe and
hook helpers under `~/Library/Application Support/Holy Ghostty/`. The probe reads
the signed-in Claude account from the keychain and refreshes usage every minute.
Enable the Claude Model Indicator to supply each session's own window readings.

| Level | Default trigger | Claude action |
|---|---|---|
| Normal | Below thresholds | Continue. |
| Notice | 75% or provider severity | Tell the user and continue working. |
| No new spawns | 90% | Deny Agent, Task, and Workflow spawns; continue current work. |
| Wrap up | 95% | Checkpoint, report PAUSED (usage cap), and end the turn. |
| Capped | 100% | Apply wrap-up handling. |

Percent is the only trigger. Holy never projects time to a cap: a usage
percentage says nothing about how long it will last, and a stale projection once
read as "cap in ~0 min" and paused a session at 2%. A machine-wide window whose
reset time has passed is ignored until the next probe. User prompts receive
context rather than a deny decision. The hook refreshes stale data while Holy
is closed. A pause instruction requires the agent to follow it.

```bash
defaults write org.holyghostty.app holy.claudeUsage.warnPercent 75
defaults write org.holyghostty.app holy.claudeUsage.restrainPercent 90
defaults write org.holyghostty.app holy.claudeUsage.criticalPercent 95
defaults write org.holyghostty.app holy.claudeUsage.leadMinutes 20
defaults write org.holyghostty.app holy.claudeUsage.pollSeconds 60
```

The tmux bar shows machine-wide Claude and Codex usage beside the clock.
`Claude Usage…` in the roster's `…` menu opens account readings, reset times,
Refresh, and Wrap up all sessions. Manual wrap-up expires after `leadMinutes`
or an account change. Cancel wrap-up withdraws it.

Only the signed-in Claude account is polled live. Per-session windows preserve
the session's own readings after a login elsewhere. HTTP 429 responses trigger
backoff; manual Refresh requests a forced probe. Failed probes retain marked
last-known readings. Account changes discard the previous account's snapshot.

Codex readings come from `codex app-server` rate-limit and usage calls, with
rollout snapshots as fallback. They include reported model windows and reset
credits. Codex readings do not deny tools or pause Claude sessions. Holy installs
no Codex usage-guard hook.

Antigravity exposes native quota buckets and credits when the execution host
has a fresh supported observation. Stale, signed-out, or unsupported readings
remain unavailable. OpenCode v2 lifecycle support does not imply a quota
headroom reading; Claude's usage guard does not enforce other providers' limits.

## GitHub Attention

`Command-I` opens the GitHub-only dock. All repositories is the default tab.
The project tab follows the selected session's owned repository. Review requests
lead the list, maintainer attention follows, and bot authors collapse into
repository digests.

The source is `agent-do gh inbox --json`. Authentication must be available to
that command. Visible polling runs every 75 seconds; the hidden badge refreshes
every five minutes. Open, foreground, and manual refresh also request a sweep.
Rows clear when the source condition clears. Loaded commands open as unsubmitted
shell input in the known local repository. Native alerts retain separate
delivery history.

## Storage and Build

Workspace state lives in `holy-ghostty.sqlite3`; conversation indexing and
research chats live in `holy-archive.sqlite3`. Both use the container
`~/Library/Application Support/org.holyghostty.app/HolyGhostty/`.
Debug builds use `org.holyghostty.app.debug`.

The workspace stores sessions, notes, profiles, templates, git snapshots, events,
and alert history. The Library uses its own writer and bounded ingest batches.
Provider source files stay in their provider directories.

See the [build instructions](../../README.md#build-from-source),
[engineering spec](engineering-spec.md), and
[interoperability boundary](agent-sessions-interoperability.md).

## Build from Source

The 1.0 release core is Ghostty 1.4.0 with Zig 0.17. Use Xcode 26 or newer and
its Metal Toolchain component. Install Zig with `brew install zig`, confirm its
version matches the checkout, then run each command after the prior succeeds:

```bash
./scripts/build-holy-ghostty-core.sh build
./scripts/install-holy-ghostty.sh
```

The core script produces a universal ReleaseFast framework and source/payload
receipts. The installer verifies those receipts and builds the ReleaseLocal app.
It does not launch the app. See the [engineering spec](engineering-spec.md#build-and-validation)
for CI artifact import, test plans, and release acceptance.
