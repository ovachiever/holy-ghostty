# Holy Ghostty Engineering Spec

Holy Ghostty embeds Ghostty terminal surfaces in a native macOS workspace.
The Swift layer owns session lifecycle, Board, Library, remote transport,
persistence, and attention state. Ghostty owns terminal emulation and rendering.

## Workspace Composition

`App/HolyWorkspaceWindowController.swift` owns the window and workspace store.
`Workspace/HolyWorkspaceView.swift` composes the roster, terminal area, and
GitHub dock. Paths in this spec are relative to `macos/Sources/HolyGhostty/`
unless stated otherwise.

The terminal area displays live panes, Board, or Library. Switching to Board or
Library preserves the roster and session attachments. Single, Split Right,
Split Down, and Quad arrange complete Holy sessions. Pane layout and roster
width persist. Restored frames are constrained to visible screens.

`Workspace/HolySessionRosterView.swift` exposes Classic, Triage, Focus, and Lead sorts.
Classic groups by runtime; Triage groups by attention; Focus leads with Today
pins. The actions row contains New, Clear, Attach, and Restore. Library, Board, and
Inbox occupy the next row. Pane controls remain in the footer.

Lead mode uses `Workspace/HolyLeadParentage.swift` as the shared owner of
roster grouping, parent choices, and Board launch assignment. Explicit
`parentLead` identity takes precedence, including across repositories; a missing
explicit parent leaves the worker unassigned. Untagged workers use the most
recently active Lead in the same host/repository. Unmatched workers appear in
Unassigned Workers. `HolyLeadWorkerDrawerState` keeps a new worker visible for
213 seconds (3m33s), unless manually collapsed, and always exposes the selected
worker and workers needing attention.

Library uses `Command-L`, Board `Command-B`, War Plan `Command-W`, Inbox
`Command-I`, and Restore `Command-R`. `Help > Welcome & Setup…` reopens the guided
tour. `HolyCLIRuntimeReadiness` reports host-specific executable, authentication,
and lifecycle facts for Claude Code, Codex, Antigravity, and OpenCode v2.

`Board/HolyLedgerColumns.swift` provides shared ledger geometry. Column drags
modify the adjacent pair and preserve the drop result. Width constraints fold
optional columns and use compact detail navigation when space is limited.

## Sessions and Launch

`Domain/HolyModels.swift` defines runtime, transport, tmux identity, ownership,
launch specifications, templates, archives, and telemetry. `Session/HolySession.swift`
owns the live surface and record. A persisted non-shell runtime controls roster
grouping; inference supplements shell sessions that enter a provider runtime.

`Supervisor/HolySessionSupervisor.swift` owns creation, restoration, archival,
and persistence. `Workspace/HolyWorkspaceStore.swift` coordinates selection,
profiles, hosts, templates, tasks, and derived presentation.

`Tmux/HolyTmuxCommandBuilder.swift` realizes the launch specification before
persistence. Local sessions attach to a local tmux server. SSH sessions attach
to the selected host and socket. Session options retain Holy launch metadata
for later discovery. Closing a viewer attachment leaves tmux running.

`HolyManagedTmuxServer` in the command builder starts the default local
`tmux -L holy` server through the user launchd job `org.holyghostty.tmux`.
The job gives the server its own macOS process coalition, so an app
force-quit does not kill a server started through that job. An already running
server is left in place. A host reboot still ends its processes; recovery uses
the recorded session and provider identities.

The four coding harnesses are Claude Code, Codex, Antigravity, and OpenCode v2.
Optional Holy Shoggoth (experimental) continuation workspaces use the `holy-shoggoth` runtime
with local or remote profiles, for example `Local continuation` and
`Remote continuation`.

`Profiles/HolyLaunchProfileRepository.swift` stores generated local and SSH
profiles and the default New target. `Templates/HolySessionTemplateCatalog.swift`
provides reusable runtime and worktree launch settings.

`Worktree/HolyWorktreeManager.swift` supports direct directories, existing
worktrees, and managed worktrees. Git snapshots include repository root, common
git directory, branch, upstream counts, status counts, and changed paths.
Coordination distinguishes a shared checkout from changed-file overlap across
separate worktrees. The same-checkout display reports shared uncommitted files.

Session creation also accepts the `holy-ghostty://spawn` URL scheme, AppleScript
`spawn`, and `scripts/holy-spawn-session.sh`. External task records attach local
launch context and canonical URLs to sessions.

Clear detaches roster sessions through the supervisor. Surface callbacks resolve
live ownership before touching the terminal surface. Freed surfaces and stale
callbacks cannot drive workspace-close behavior.

## Harness Identity and Attention

`AgentState/HolyAgentStateBridge.swift` generates provider hooks and metadata
helpers. `HolyAgentStateBridgeInstaller.swift` merges exact-owned handlers.
Claude Code, Codex, and Antigravity publish lifecycle hooks; Codex also uses a
committed-turn notifier; OpenCode uses a plugin. Installation requires the app
menu action. Codex handler trust is approved through `/hooks`. OpenCode v2
launch and resume default to `--standalone`. The generation-19 plugin at
`~/.config/opencode/plugins/holy-agent-state.ts` also handles shared-service
callbacks, including foreground `opencode attach` clients.
`Remote/HostLink/holy_host_hook.py` owns `hook_opencode_route` and
`hook_opencode_clients`: routing uses a live socket census, foreground process
evidence, conversation identity, and a unique directory match when unbound.
Ambiguity, foreign live identity, or changed census blocks publication.

The wire format is bounded metadata:

```text
v1|source|lifecycle|epoch-ms|event-token|session-id|reason-code
```

`HolyAgentStateEnvelope.swift` validates identity, source, lifecycle, and ordering.
A malformed or conflicting register does not become an inferred event.
New valid events can recover a previous conflict.

| Host register | Stored fact |
|---|---|
| @holy_agent_state_v1 | Latest lifecycle event. |
| @holy_agent_last_finished_v1 | Latest independent finish event. |
| @holy_agent_last_used_v1 | Latest committed user prompt. |
| @holy_harness_identity_v1 | Provider conversation identity independent of lifecycle writes. |
| @holy_seen_v1 | Shared acknowledgement or Mark Unread tombstone. |
| @holy_watcher_v1 | Scheduled wakeup metadata. |

Harness identity also persists on the session record and launch specification.
Templates and duplicate launches do not inherit a conversation resume identity.
Later lifecycle events without an ID do not erase the captured identity.

`HolyTmuxAgentStateMonitor` reads grouped pane metadata and process evidence for
each tmux endpoint. The policy uses committed working events, leases, process
liveness, and output activity. Process evidence can invalidate or extend a
working claim; it cannot create a working event. The independent finish register
recovers a finish overwritten by another lifecycle event.

`HolySessionIndicatorPolicy` derives working, needs-user, unread, used-today,
inactive, and sleeping states. User-prompt recency is 24 hours. The inactive
boundary uses the latest activity axis within 48 hours. Questions and permissions
remain until resolved. Terminal-text heuristics do not determine these states.

A focused visible surface acknowledges the newest producer timestamp it has
seen. Background selection does not acknowledge. Mark Unread writes an explicit
shared tombstone. The local SQLite attention row is a cache of host truth.
Notifications use persisted event watermarks and deterministic request identities.

### Host Journal

`AgentState/HolyHostStateMirror.swift` runs the same Python program for hooks,
acknowledgements, launch, and discovery, including over SSH. It stores lifecycle,
finish, prompt, harness identity, and seen registers in `host_indicator_state`
on the producer host. Watcher scheduling is not included in this journal.

The key contains socket path, session name, pane position, and option name.
Seen state uses a session-wide key. Journal updates compare producer timestamps
under a SQLite writer transaction. Restore fills missing tmux registers through
an atomic test-and-set command queue. Existing live values retain authority.

The journal survives roster Clear and tmux server death. Remote state is
journaled on the remote host; a viewer database does not become its authority.
Python 3 with SQLite support is required on the producer host.

## Board

`Board/HolyMannaBoardClient.swift` invokes the canonical host-local commands:

```text
agent-do manna state --json
agent-do manna estate --json
```

Local commands execute in the board root. Remote commands use the managed SSH
control transport. State reads have a 90-second timeout; estate reads have a
60-second timeout. Executable discovery is shared across concurrent callers.
Refusals and invalid JSON remain visible failures.

`HolyMannaBoardStore.swift` owns context, cached snapshots, refreshes, selection,
questions, and pending mutations. `HolyMannaBoardPresentation` derives ledger
rows, asks, peer sections, and estate summaries from the payload.
`HolyMannaBoardView` renders the estate strip, project ledger, asks, coordination,
health, and detail controls.

### Actions

`HolyMannaBoardMutation` maps confirmed UI actions to CLI argument arrays:

| Action | CLI operation |
|---|---|
| Claim | manna claim |
| Done | manna done |
| Release | manna abandon |
| Close landed item | manna claim, then manna done |
| Promote dream | manna update --type item |
| Delete dream | manna delete |
| Remove blocker | manna unblock |
| Sync handoffs | manna sync |
| Safe repair | manna reconcile --fix --json |

Arguments include the selected item or blocker identity. Confirmation precedes
execution. Actor identity is supplied through `HolyMannaActorIdentity`.
Holy does not mutate board files directly.

### Questions and Presentation Cache

`HolyMannaBoardAsk.swift` serializes visible item records, including completed
items, into the question context. Track records are excluded. JSON preserves
row boundaries. Answers expose the model and clickable known item IDs; unknown
cited IDs are replaced with an omission marker.

Question caches bind host, board root, model, normalized question, and content
hash. Input above 200,000 UTF-8 bytes is refused without omitting rows. The store
bounds answer time and discards answers whose board context changes.

`HolyMannaBoardDigest.swift` prewarms digests and summaries by content hash.
Cached text appears while refresh runs. Source titles and descriptions remain
available. The fast route uses a headless Claude CLI; configured GPT/OpenAI
models use the OpenAI Responses client. Deep model selection persists in
`holy.intelligence.deep.model`. The Board default is `opus`.
Claude routes require CLI authentication; OpenAI routes require `OPENAI_API_KEY`
in the app environment. Presentation warm-up observes the Claude usage guard.

### Worker Dispatch

`HolyMannaBoardWorker.swift` accepts ready, open items with an available sealed
handoff. It rejects dreams, existing claims, absent roots, and missing handoff
bindings. Confirmation names the runtime, model, repository, and item.

The launch specification creates a Claude Code, Codex, or Antigravity tmux worker
on the board's host. The startup brief is one quoted argument. It instructs the worker to claim
first, verify the handoff binding, establish coordination, and obey repository
instructions. Dispatch does not claim on the worker's behalf. CLI claim refusal
must stop the worker.

`HolyMannaBoardItem` decodes each row's `dispatch` and `dispatch_resolved`
blocks and the payload's top-level `staffing` snapshot. Decoding is tolerant: an
unreadable block is an unknown staffing, never an unreadable board. Selecting an
item whose resolved block names a launchable lab sets `workerRuntime`,
`workerModel`, and `workerLevel` from it. While they show a ticket's staffing,
nothing chosen in the pickers is written to `holy.board.worker.*`; selecting an
unstaffed item restores the saved values. A row's own `[claim & build]` selects
the row first, so the confirmed profile is always that row's.

Headless dispatch uses `agent-do manna dispatch` with the board's staffing
configuration. `Coord/HolyCoordWakeConsumer.swift` owns host-pushed
`coord-wake/1` delivery, with readiness checks and a durable send journal.
`Session > Sweep Done Workers…` uses `HolyWorkerSweep` and the execution host's
reap policy. It rechecks completion and session identity before closing workers;
Leads, Today pins, and uncertain rows remain open. CLI cleanup uses
`agent-do manna reap`.

### War Plan

`HolyWarPlan.build` derives the wave plan from one `manna state` payload.
Nothing is stored between reads. Depth is measured across the whole board:

```text
wave(item) = max(1 + max(wave(standing blocker)), dispatch.wave_hint, 1)
```

`blockers` is the core's list of blockers that still stand. A blocker the board
does not hold counts as one wave. A finished row takes its `wave_hint`. Manna's
`finish_issue_unlocked` removes a finished row from every dependent's
`blocked_by`, so a finished row without a hint has no wave on record and is
listed under `Done earlier`. Rows in or behind a dependency cycle are listed
under `Unplaced`. Items are rows; tracks and dreams stand in the graph only.
The track filter and search choose rows after depth is known.

Each row carries `peerIDs`: the other unfinished rows of its wave. Each wave
carries `ready`, `active`, `waitsOnWave` (the nearest earlier wave with open
rows), and `isFinalGate` (the last numbered wave, one row, no dependents), from
which `cadence` is worded. `HolyWarPlan.tracks` lists the parent tracks of the
scope's unfinished rows.

War Plan is not a `HolyMannaBoardSheet`. It is a popup: `HolyWarPlanOverlay` is
mounted in the root `ZStack` of `HolyWorkspaceRootView`, above the roster, the
panes, the Board, the Library, and the right panel. `HolyWarPlanMetrics` holds
its margins (28 pt sides and bottom, 38 pt top) and `closesOnClick` decides
whether a click on the backdrop is outside the card.

`HolyMannaBoardModeStore` serves both faces from one focused board. The popup
has its own published state: `isWarPlanPresented`, `warPlanSearch`,
`warPlanTrackFilter`, and `warPlanPreflight`. `presentWarPlan` keeps the store's
board when the Board is presented and otherwise prepares the focused session's;
it never sets `isPresented`, `surface`, or `selectedSheet`. `selectWarPlanBoard`
switches boards through `selectEstateBoard`, so a Board underneath follows. The
live refresh runs while either face is presented. With the popup alone on
screen every read is `.fast`; `presentFace` then schedules the Board's
coordination read for a board that was only read fast.

`HolyWorkspaceWindowController.toggleWarPlan` is the action of bare Command-W
while `window.attachedSheet == nil`, and of `View ▸ War Plan`. While the popup
is up, `warPlanKey` classifies each key equivalent before any other branch:
Command-W toggles, Escape closes, Command-F and Command-K focus the popup's
search, Command-B and Command-L close the popup and continue to their face,
session keys (Command-Delete, Control-Tab, Command-1…9, Option-Q, Command-I)
are consumed, and the rest pass to the menu. `closeSelectedSessionIfAvailable`
closes the popup first, so File ▸ Close never detaches a session behind it.

The store reports the popup to `HolyWorkspaceWindow.setMode(.warPlan, …)`. On
present the window remembers the first responder (a field editor as its field)
and resigns it; `makeFirstResponder` refuses terminal surfaces while any mode is
up. On dismiss it restores that responder when the Board or Library is still
presented, and otherwise returns focus to the selected pane.

File ▸ Close carries Command-W from Ghostty's `close_surface` binding and remains
the key's route for sheets and other windows. `HolyWarPlanMenuKey` moves the
displayed equivalent to View ▸ War Plan only while the menu bar is tracking
over a workspace window with no sheet, and returns it when tracking ends. The
two items never carry the equivalent at once.

`HolyWarPlanPresentation` holds the table's rules as pure functions. Each cell
is a list of `HolyWarPlanToken` (text, role, bold, italic, struck); a role maps
to one color in `HolyWarPlanPalette`. `prose` marks Manna ids, backticked spans,
paths, flags, and code-shaped identifiers. `scopeText` falls back from the
dispatch rationale to the summary to `lead(description)`, which takes whole
sentences until one ends past `scopeLeadFloor`. `columnWidths` gives six columns
a share and a floor and `scope` the remainder; a table narrower than
`minimumTableWidth` scrolls horizontally. `entries` flattens the plan into
rows, folded-wave lines, and messages.

`HolyWarPlanRowView` is `Equatable` on what it shows, and
`HolyWarPlanCellCache` keeps each row's styled `AttributedString` cells until
the row changes, so a refresh, a keystroke in the search, or a hover does not
tokenize descriptions again. Rows are an eager `VStack` (mn-15fcc3). The column
rules are one `HolyWarPlanGridRules` shape behind the rows.

`requestWaveLaunch` and `requestRowLaunch` both open `HolyWarPlanPreflight`,
scoped `.wave(n)` or `.item(id)`. A wave's sheet lists its rows that are
builders and pass `HolyMannaWorkerDispatch.refusal`; reviewer and operator rows
are excluded and counted. A row is staffed from its ticket, or from the saved
picker values when the ticket has no dispatch block. `confirmWaveLaunch` reads
canonical state once, then runs `verifiedLaunch` for each included row: the same
function a single confirmed dispatch runs. Any refusal stops the launch before
the first spawn. Closing the sheet or the popup during the check cancels it.

`holy.warPlan.foldFinished.v1` stores the fold preference; it defaults to on.

## Library

The interface names this subsystem Library: `View ▸ Library Mode`, `Command-L`,
the roster button, and the face's own text. Types, source paths, defaults keys,
and `holy-archive.sqlite3` keep the Archive name.

`Archive/HolyArchiveProviders.swift` implements Claude Code, Codex, Antigravity,
Droid, Cursor, OpenCode, and Shoggoth (experimental) readers. `HolyArchiveProviderRegistry` discovers available
sources. Parsers retain provider identity, directory metadata, role, message
order, timestamps, and parent-child relationships. Provider history is read as
source data.

`HolyArchiveModeStore` loads indexed results immediately. Incremental indexing
starts by default when Library prepares. `holy.archive.autoIndex` controls this
default; interrupted stored progress can resume. The UI also exposes incremental
update, full reindex, and embedding generation.

### Database and Writer

`HolyArchiveDatabase.swift` owns `holy-archive.sqlite3`, schema version 2.
The archive stores sessions, messages, chunks, full-text search, embeddings,
annotations, research chats, and ingest progress. The workspace database remains
`holy-ghostty.sqlite3`, schema version 13.

Archive migration copies prior archive tables into the separate database in
bounded batches. It records progress and verifies foreign-key consistency before
reporting completion. The archive rejects newer unsupported schema versions.

`HolyArchiveIndexing.swift` stages messages and chunks before publishing a session
replacement. Production writer batches contain up to 250 rows. Pacing targets
600 rows per second in the foreground and 6,000 in the background. Archive
connections use a two-second busy timeout, a 4,096-page automatic WAL checkpoint,
and a 64 MiB journal-size limit. These are writer settings, not a cap on the
overall archive size.

Archive writes use the archive database. Workspace saves do not queue behind
archive ingestion on the workspace writer. Cancellation and partial ingest leave
published session data readable.

`HolyArchiveAgentSessionsImport.swift` imports the history the standalone
`agent-sessions` index retained, including conversations whose provider files
are gone. It reads a pinned consistent copy through a read-only connection
(`HolyArchivePredecessorDatabase.swift`), publishes each session through the
indexer's staged path, keeps a resumable cursor in `archive_index_meta`, and
records completion only after a read-only reconciliation of every predecessor
row. `HolyArchivePredecessorAlignment.swift` proves which predecessor messages
a session Holy indexed itself already holds, by exact bytes, role, order, and
time; every other message is stored in a retained-text session beside the
conversation. Retained sessions carry their origin in `extra` and are never
offered for resume. Table dispositions,
outcomes, rehearsal, and rollback are in
[agent-sessions interoperability](agent-sessions-interoperability.md#retained-history-import).

### Search and Research

`HolyArchiveSearch.swift` combines full-text and semantic matches. Filters accept
harness, project, after, before, and tags. Child matches propagate to parent rows.
Semantic unavailability leaves keyword results with a visible explanation.

`HolyArchiveEmbeddings.swift` supports OpenAI, Voyage, and Cohere. The selected
provider requires its API key in the app environment. Vectors are stored with
model identity. OpenAI inputs are bounded before request batching.

`HolyArchiveResearch.swift` runs saved research conversations through the OpenAI
Responses API. Library tools search and retrieve supporting history. Model,
reasoning effort, chat messages, and tool calls persist. Research requires
`OPENAI_API_KEY`. Retrieved history is sent to the selected research model.

`HolyArchiveModeView.swift` presents parent and child ledgers, transcript find,
annotations, generated titles, resume actions, and research chat. Droid and
Cursor support browsing but have no Holy launch runtime.

### Federation

`HolyArchiveRemoteQuery.swift` sends bounded JSON requests through the managed
SSH control lane to Python 3. The host opens its existing archive with SQLite
`mode=ro` and `query_only`. It rejects unsupported newer schemas. Remote reads
do not crawl provider histories, migrate storage, or create an archive database.

`HolyArchiveFederation.swift` merges host-qualified results. Cache entries include
fetch time, source host, stale state, and error details. The freshness interval
is five minutes. Remote keyword and compatible-vector results participate in
search. Remote transcript and annotation reads retain source identity.

Remote tags, notes, and titles are read-only from the viewer.
`HolyArchiveResumeLaunchSpec` constructs provider-specific commands from the
runtime and provider ID, retaining the source SSH destination and tmux socket.
It does not execute a remote row's supplied resume-command string.

## Crash Restore

`Workspace/HolyWorkspaceStore.swift` injects `HolyArchiveRestoreResolver` into
`Restore/HolyRestoreEngine.swift`. Production restore resolves in process through
the same native archive used for browsing.

Captured identity takes precedence. Fallback batch queries group provider and
project scopes and refresh stale source files. Single resolution is lookup-only.
Reindex claims limit repeated refreshes. `HolyRestoreAssignment` allocates
candidates uniquely across rows and detects close competing matches.

`HolyRestorePreflight` checks host support, identity conflicts, tmux liveness,
directory and executable prerequisites, and resolver outcomes. Unknown liveness
is not absence. A live identity can be adopted. Ambiguous matches require a
picker. Missing history offers labeled shell recreation. Resolver failures
remain retryable.

`HolyRestoreCommandBuilder` creates provider-specific resume arguments.
`HolyRestoreExecutableSearch` checks the runtime environment and supported
fallback locations. The restore sheet groups sessions by shutdown, shows notes,
and supports exact row and group restores.

`Restore/HolyRestoreLivenessLedger.swift` retains liveness observations for
both visible and Clear-detached sessions. Routine workspace saves coalesce
through `Persistence/HolyWorkspaceSaveQueue.swift`; explicit mutation and quit
boundaries wait for earlier saves. `Database/HolyDatabaseBackupScheduler.swift`
creates a daily recovery copy and retains seven automatic backups. These are
separate persistence mechanisms, not a timed provider-conversation snapshot.

## SSH Transport and Convergence

`Remote/HolySSHTransportManager.swift` owns two interactive masters and one
control master per destination. Interactive sessions distribute by session hash.
Control commands share the reserved lane. Connections use `ControlPersist=600`.
A private short control directory and bounded socket paths avoid Unix path-size
failures. Host keys retain the full SHA-256 digest.

`HolySSHAdmissionController.swift` queues channel work. Defaults are 100 surface
channels per host, eight control operations per host, two reserved lifecycle
slots, four concurrent discoveries globally, and one discovery per host.
`holy.ssh.surfaceChannelsPerHost` configures the surface budget. Server SSH
limits still apply independently of the client budget.

`HolySSHFailureDiagnosis.swift` distinguishes authentication, connection,
channel-capacity, and process-launch failures. Discovery and lifecycle execution
have bounded deadlines, including output pipes inherited by child processes.
Failure details preserve the stage and underlying error.

`Workspace/HolyConvergePlanner.swift` compares the roster with complete discovery.
It adopts matching archived sessions, repairs dead attachments, and archives
vanished sessions only where discovery proves namespace coverage. Unknown
sessions remain available in Hosts for explicit attachment. Incomplete inventory
removes archive authority for that scope.

Manual Sync, wake, and pane-death recovery use the same convergence path.
Automatic repair uses bounded backoff. A device-local keep-awake preference holds
an idle-system-sleep assertion while remote sessions are attached.

`Tmux/HolyTmuxLifecycleService.swift` verifies exact socket and session identity,
kills the proven target, and polls for absence. Ambiguous identity and unknown
liveness stop the action. Failures report the stage, target, and stderr.

## GitHub Dock and Notifications

`Inbox/HolyInboxEngine.swift` registers the GitHub source. The dock has All and
project tabs, with All selected by default. Project identity and local action
directory derive from the selected session's ownership repository root.

`HolyGitHubInboxSource.swift` reads `agent-do gh inbox --json`. The engine polls
every 75 seconds while visible and five minutes while hidden, plus open,
foreground, and manual refresh. Refreshes serialize and coalesce. Source
conditions determine row removal. Bot rows group into repository digests.
Loaded commands open as visible, unsubmitted shell input.

Native notifications are delivered by the alert coordinator and authoritative
agent-state gate. `HolyInboxAlertStore` retains delivery history in SQLite.
The GitHub dock displays GitHub attention only.

## Persistence and Telemetry

`Database/HolyDatabase.swift` wraps system SQLite with WAL, foreign keys,
transactions, and a busy timeout. `HolyDatabaseMigrator.swift` advances workspace
schema versions. `HolyDatabasePaths.swift` defines the bundle-specific container:

```text
~/Library/Application Support/<bundle-id>/HolyGhostty/
```

Production uses `org.holyghostty.app`; Debug uses `org.holyghostty.app.debug`.
The directory contains workspace and archive databases and the JSON workspace
snapshot. Workspace repositories read SQLite first and retain JSON migration
and dual-write support.

`Persistence/HolyWorkspaceDatabasePersistence.swift` writes session state,
profiles, templates, events, and latest telemetry. Retention hides removed rows
before bounded cleanup. Unchanged git snapshots reuse their existing row.
`Events/HolySessionEventRepository.swift` assigns monotonic per-session event
sequences. Notification watermarks persist separately from presentation state.

`Telemetry/HolySessionRuntimeTelemetryParser.swift` derives phase, activity,
commands, files, and stall signals from terminal previews and structured surface
signals. `Budget/HolySessionBudgetParser.swift` extracts displayed usage figures.
These are heuristic observations; provider usage snapshots and lifecycle hooks
have separate authority.

## Usage Guard

`Claude/HolyClaudeUsage.swift` defines the evaluator. `HolyClaudeUsageBridge.swift`
generates the probe and hooks. `HolyClaudeUsageMonitor.swift` supervises polling.
`Workspace/HolyWorkspaceStore+ClaudeUsage.swift` publishes reports and notifications.

The probe reads Claude credentials through a captured keychain pipe and sends
them as a request header to the usage endpoint. It stores account-scoped
snapshots and history under `~/Library/Application Support/Holy Ghostty/usage/`.
Per-session five-hour and weekly readings override their machine-wide equivalents.
Account changes invalidate foreign snapshots. HTTP 429 causes backoff; forced
Refresh bypasses it. Failed probes retain stale-marked readings.

Default thresholds are notice at 75%, restraint at 90%, wrap-up at 95%, and
capped at 100%. Projected cap within 20 minutes triggers wrap-up. A qualifying
40-minute projection or provider severity triggers notice. At restraint,
PreToolUse denies Agent, Task, and Workflow while existing work continues.
Wrap-up adds checkpoint-and-pause instructions. UserPromptSubmit receives context
only. Python and Swift evaluators share fixture tests.

Codex data comes from `codex app-server` account rate-limit and usage methods.
Rollout files supply last-known fallback data. Codex buckets never enter Claude's
hook enforcement. Holy installs no Codex usage-guard hook.

The probe publishes the machine-wide tmux segment as `@holy_usage_v1` beside
the clock. API-derived labels are sanitized before format expansion, and literal
percent signs are escaped. The roster menu opens the usage details sheet.
Manual wrap-up expires after one lead window or an account change.

`HolyGeminiUsageStatus` carries Antigravity's native quota buckets and credits
outside Claude's enforceable usage buckets. `HolyGeminiUsagePresentation`
requires a fresh supported observation and labels unavailable or stale data.
OpenCode v2 has lifecycle integration without a quota headroom reading.

## Build and Validation

The 1.0 release baseline is Ghostty 1.4.0 and Zig 0.17. The macOS app requires
Xcode 26 or newer and the Metal Toolchain component. Install Zig with
`brew install zig` and check its version against the checkout's requirement.
Build and install through the canonical scripts, stopping if either fails:

```bash
./scripts/build-holy-ghostty-core.sh build
./scripts/install-holy-ghostty.sh
```

The core builder produces a universal ReleaseFast `GhosttyKit.xcframework`,
generated resources, and cryptographic source/payload receipts. The installer
verifies those receipts, builds the Swift app with ReleaseLocal, and retains
the prior app until signing, registration, and final verification succeed.
It does not launch the app.

The **Build Holy macOS core** workflow (`.github/workflows/build-holy-macos.yml`)
uses the same core script. A matching artifact can be imported instead of
building the core locally. Run each command only after the prior succeeds:

```bash
./scripts/build-holy-ghostty-core.sh import /path/to/HolyGhostty-Core-ReleaseFast.zip
./scripts/build-holy-ghostty-core.sh verify
xcodebuild -project macos/Ghostty.xcodeproj -scheme Ghostty -configuration ReleaseLocal SYMROOT=build build
```

Source or payload mismatch blocks the build/install path.
`scripts/test-holy-ghostty-build-contract.sh` is the focused shell contract suite
used by `.github/workflows/holy-build-contract.yml`; its installer checks use
isolated fixtures.

`macos/Ghostty.xcodeproj` contains the Ghostty scheme, GhosttyTests, and
GhosttyUITests. Tests are app-hosted. Xcode test execution launches a test app;
build-for-testing only compiles it. Test builds require a separate output root
from the installer's `macos/build`. SwiftLint rules are in `macos/.swiftlint.yml`.

### Quiet and interactive test plans

The Ghostty scheme defaults to `HolyQuiet`. It runs GhosttyTests serially,
with the debug host using accessory activation policy before AppKit startup.
Board and Library copy tests use a private named pasteboard. Their windows stay
unordered, and synthetic key equivalents go directly to the window or store.
The production copy destinations still default to the general pasteboard.

`HolyInteractive` is an explicit, separate plan for assertions that need the
WindowServer or application-level input routing:

| Suite | Desktop dependency |
| --- | --- |
| `HolyModeClipboardInteractiveTests` | Active app, key/main window, native copy/cut/paste, terminal typing and undo |
| `HolyAutomationURLInteractiveTests` | The real Board URL route activates its workspace |
| `HolyHostsSheetTests` | An ordered window for actual sheet mouse delivery and rendered pixel assertions |
| `HolyHostsProfileTests` | An ordered window for refresh, scrolling and frame timing measurements |

These suites are excluded by `HolyQuiet`, selected by `HolyInteractive`, and
use a suite-level `.enabled(if:)` trait to skip before fixture setup unless
the interactive plan supplies `HOLY_INTERACTIVE_TESTS=1`. The quiet plan
explicitly sets it to `0`. Both plans encode Swift Testing suite selections
as `{"suites": [{"name": "SuiteName"}]}`; a legacy array of strings selects
XCTest identifiers and does not exclude these Swift Testing suites. Verify
selection with Xcode's `-enumerate-tests` output after changing a plan. Native
keyboard assertions remain unchanged; moving them does not count as passing
interactive acceptance. GhosttyUITests is absent from both plans because its
runner bootstrap remains broken (`mn-3a4538`), not because it passed.

`HolyArchiveLegacyImportRehearsalTests` is in both plans and reports one
skipped test unless `HOLY_ARCHIVE_IMPORT_REHEARSAL` names a configuration of
database copies. That skip is the rehearsal not having been asked for; it is
not a result.

The quiet runner isolates HOME and configuration/state directories. Before
isolation, it resolves `agent-do` from the invoking process's PATH and prepends
that executable's directory to the test host's baseline PATH
(`/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin`). The same PATH
is written to the isolated `.zprofile` and `.profile`, so login-shell lookup in
`HolyBoardExecutableResolver` can find the real CLI without loading the user's
startup files. Other caller PATH entries are not inherited. Real CLI tests,
including `HolyMannaBoardLinkDestinationTests/realCLIThirtyFiveBoardClickToItem`,
require an executable `agent-do` on the invoking PATH; if absent, the baseline
PATH remains and the runner does not silently skip those tests. Headless harness
regressions run with `python3 -B -m unittest discover -s scripts -p 'test_holy_quiet_host.py' -v`.

From the repository root, a worker executes only the affected quiet suites:

```bash
python3 scripts/test-holy-quiet-host.py \
  --output .dev/tests/quiet-unique-attempt \
  --derived-data .dev/tests/DerivedData \
  -- -testPlan HolyQuiet -only-testing:GhosttyTests/HolyModeClipboardTests \
     -only-testing:GhosttyTests/HolyAutomationURLEntryPointTests
```

The output directory must not exist. The runner invokes `xcodebuild test`,
samples the frontmost application every 0.2 seconds and aborts on its first
change. It records only SHA-256 hashes of `/usr/bin/pbpaste` before and after
in mode-0600 files. `--preflight-only` validates that receipt path without
starting Xcode. During execution a read-only observer also records timestamped
pasteboard change counts and hashes approximately once per second. The debug
test host logs calls to public NSPasteboard mutation APIs, including call stacks
and change counts, without recording arguments or contents. The audit's private
pasteboard regression test checks that native writes still work and that
unregistered boards and contents are absent from its log. A general-pasteboard
write from the test host fails the receipt even if it restores the original hash.
Changes without a matching host API call remain outside the observed host APIs;
they do not identify a particular external process or prove Universal Clipboard
was responsible. The receipt records whether `loginwindow` was frontmost: a
locked-console pass does not establish quiet startup at an unlocked desk.
Keep DerivedData under repository-root `.dev/`, outside
`macos/`, so SwiftLint does not traverse generated dependency sources.

Run the full quiet plan at coordinated acceptance. Run `HolyInteractive`
serially only in a dedicated, unlocked macOS test login session, never on the
operator's desktop. Its command is `xcodebuild test -scheme Ghostty -testPlan
HolyInteractive -destination 'platform=macOS' -parallel-testing-enabled NO`,
with explicit `.dev/` DerivedData and result-bundle paths. The isolated-session
handover and execution receipt belong to `mn-26f18f`; until that is delivered,
interactive execution remains pending. Do not use the quiet runner to launch
interactive tests: their expected activation would violate its focus guard.
Release certification requires executed receipts from both plans on the same
commit, with all skips stated. Compilation alone is not acceptance.

### Release procedure

`CHANGELOG.md` records the `1.0.0 (2026-12-15)` release entry. The dated entry
does not certify a binary. The certified test run, installed visual acceptance,
screenshots, and tag belong to the release maintainer's coordinated release
ceremony, after the other release gates are accepted.
No preparation lane launches, installs, captures screenshots, or runs app-hosted
tests. Compile-only test builds are not executed-test receipts.

1. Agree on a live acceptance window after all workers have stopped editing.
   Build the ReleaseFast core or import and verify a matching CI artifact as
   above. A failed build, import, or verification stops the procedure.
2. From the repository root, install and launch the verified app by path:

   ```bash
   scripts/install-holy-ghostty.sh && \
   open /Applications/Holy\ Ghostty.app
   ```

   Run the launch command only after installation succeeds. The installer
   reuses the verified core, builds the Swift app with ReleaseLocal, and checks
   optimization settings, executable provenance, signing, and registration.
   It keeps the prior bundle for rollback through final verification and ends
   without launching. The explicit bundle path prevents LaunchServices from
   selecting another registered copy.
3. Complete the installed visual acceptance and capture the agreed Board,
   fleet, Library, and Hosts screenshots under `docs/holy-ghostty/assets/`.
   Verify the `1.0.0` changelog against the integrated release candidate and
   confirm the app marketing version in `macos/Ghostty.xcodeproj/project.pbxproj`.
   Commit any release corrections and reinstall if app inputs changed.
4. On that clean, final release commit, run `HolyQuiet` serially and
   `HolyInteractive` in the isolated test login session. Start at the repository root. The following command retains each
   attempt in a new directory under `.dev/release/`, separate from the installer
   output, and reads counts from the result bundle even when the test run fails:

   ```bash
   (
     set -eu
     test -z "$(git status --porcelain --untracked-files=normal)"
     cd macos
     release_commit=$(git rev-parse HEAD)
     mkdir -p ../.dev/release
     acceptance_dir=$(mktemp -d "../.dev/release/${release_commit}.XXXXXX")
     printf '%s\n' "$release_commit" > "$acceptance_dir/commit.txt"
     xcode_status=0
     xcodebuild test -scheme Ghostty -testPlan HolyQuiet -destination 'platform=macOS' \
       -parallel-testing-enabled NO \
       -derivedDataPath "$acceptance_dir/DerivedData" \
       -resultBundlePath "$acceptance_dir/serial.xcresult" \
       > "$acceptance_dir/serial.log" 2>&1 || xcode_status=$?
     xcrun xcresulttool get test-results summary \
       --path "$acceptance_dir/serial.xcresult" > "$acceptance_dir/summary.json"
     python3 - "$acceptance_dir/summary.json" <<'PY'
   import json
   import sys

   with open(sys.argv[1]) as receipt:
       summary = json.load(receipt)
   for field in ("result", "totalTestCount", "passedTests", "failedTests", "skippedTests"):
       print(f"{field}: {summary[field]}")
   if summary["result"] != "Passed" or summary["failedTests"] != 0 or summary["totalTestCount"] == 0:
       raise SystemExit("Release certification failed; inspect the retained result bundle.")
   PY
     test "$xcode_status" -eq 0
     test "$(git rev-parse HEAD)" = "$release_commit"
     test -z "$(git status --porcelain --untracked-files=normal)"
   )
   ```

   GhosttyUITests exits before connecting to the test runner (early unexpected
   exit, signal kill), tracked by `mn-3a4538`; cite that bootstrap failure and
   skip in the ceremony receipt. The preserved September 23 failure receipt
   identifies `.dev/release-readiness/full.xcresult`, the exact failure log line,
   and the log's SHA-256. This exclusion does not claim the UI target is repaired
   or that its tests passed. Record every other skip and its accepted reason. A
   missing result bundle, a failed command, any failed test, an empty test run,
   or a changed release commit blocks certification. Never infer failure counts
   by searching the log. Attach the recorded commit, command, summary counts,
   log, and `.xcresult` bundle to the ceremony item `mn-3bb820`, and copy the
   Manna receipt documents to Obsidian under `+/Holy Artifacts/Manna`; keep
   bulky evidence in the repository. Focused runs and build-for-testing do not
   replace the complete serial receipts from both plans.

   The interactive run requires its own unlocked test login session. Its
   native keyboard assertions must see an active host with a key/main window;
   a locked-console failure blocks certification. Preserve that receipt and
   coordinate the missing session prerequisite. Do not rerun on the operator's
   desktop or silently drop interactive cases to obtain a green quiet result.
5. Build the notarized DMG for distribution:

   ```bash
   HOLY_DEVELOPER_ID_APPLICATION='Developer ID Application: ...' \
     HOLY_NOTARY_PROFILE=profile \
     HOLY_AGENT_DO_MIN_REF=<commit-or-tag> \
     scripts/package-holy-ghostty-dmg.sh 1.0.0
   ```

   The script builds the app, signs it with the Developer ID identity,
   notarizes with the named profile, and produces
   `.dev/dist/Holy-Ghostty-<version>.dmg`. It requires the same verified core
   import and ReleaseLocal configuration the installer uses. The
   `HOLY_AGENT_DO_MIN_REF` names the minimum compatible agent-do commit. Append
   `--skip-notarize --local-unsigned` for a local-only unsigned layout kept
   under a temporary `.dev/` work directory. The script never installs,
   registers, stops, or opens a desktop app.
   Set `HOLY_SOURCE_PACKAGES_CACHE` to an existing non-symlink directory of
   pre-verified Swift packages to copy them into the build's SourcePackages
   directory and disable automatic package resolution.
   `scripts/test-package-holy-ghostty-dmg.sh` validates the packaging script
   with fixtures.
6. Once the recorded commit has its certified green run, visual acceptance, and
   notarized DMG, create the annotated `v1.0.0` tag at that exact commit only
   with explicit maintainer sign-off. Any later release change requires a new
   commit and certified run. Pushing the commit or tag and publishing the
   release require separate explicit instructions; preparation ends
   ready-to-install.

## Host Administration

`scripts/install-holy-studio-guards.sh` is an explicit host administration tool.
It installs `MaxSessions 110` through an SSH configuration include and verifies
the effective value. It preserves hashes of the primary configuration and sealed
SSH launch definition. It does not restart active SSH connections.

`scripts/holy-kernel-zone-watch.sh` samples kernel allocation zones, boot identity,
process counts, and SSH launch counters. Its report isolates the latest boot
and withholds an hourly growth rate until samples span 30 minutes.
`scripts/test-holy-studio-guards.sh` validates the scripts with fixtures.
These tools are separate from application installation.
