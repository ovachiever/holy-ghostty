# Holy Host Link: one persistent connection per host

Status: proposal for review, 2026-10-19. No code written. Author: claude-f009a4b8feca4e74, at Erik's request after the 2026-10-19 MacBook→Studio jam.

## 1. The problem in one paragraph

Holy learns everything about a remote host by spawning a short ssh command per question and killing it if it is slow. Panes are fine; the sensing layer is not. That design produced the month's incidents one after another, and each fix added another layer. This proposal replaces the sensing layer with one long-lived, request/response-plus-events link per host, and leaves panes as they are.

## 2. Evidence (every item measured or read, with date)

| Fact | Source |
|---|---|
| 16 calls to `HolySSHTransportManager.shared.command` across 13 files, each with its own `-o ConnectTimeout`/`ServerAlive*` literals | grep of `macos/Sources/HolyGhostty`, 2026-10-19 |
| Remote agent-state monitor starts a new ssh session at most every 750 ms per host, each read bounded at 1.2 s (≈4,800 sessions/hour/host) | doc comment on `HolyTmuxAgentStateMonitor` |
| Since c05087dbc, converge and Hosts open one ssh session per tmux session per sweep (≈80 per sweep on the Studio) | `HolyRemoteTmuxDiscoveryService.inspectInventory` |
| 2026-10-19 jam: the MacBook's control master (pid 23496, up since 2026-10-18 10:00, built from c05087dbc) held exactly 110 open `client-error.<pid>` descriptors for wrappers that had already exited; sshd's `MaxSessions` is 110 (Holy's drop-in `99-holy-ghostty-maxsessions.conf`); every new session was "Session open refused by peer" while a fresh connection worked | lsof on the MacBook; `/etc/ssh/sshd_config.d/` on the Studio |
| Rich discovery costs ≈0.6 s per session; 93 sessions took 56.6 s under one process and timed out at every cap from 2026-10-09 | measured 2026-10-13 |
| A control master can pass `-O check` while every mux session through it hangs; the timeout SIGTERMs only the zsh wrapper, whose trap waits for the ssh child | 2026-10-09 |
| SSH failures are classified by substring-matching ssh's stderr in generated zsh (`HolySSHFailureDiagnosis.shellReporterScript`) | source |
| 13 of the 15 commits touching `Remote/` since 2026-08-01 are fixes | `git log` |
| python3 is present on both hosts (Studio 3.11.11, MacBook `/usr/bin/python3` 3.9.6) and Holy already depends on it remotely (`HolyHostStateMirror`) | 2026-10-19 |

Root pattern: correctness is enforced by killing processes on a timer, over a channel (ssh mux) that leaks a server-side session slot when a client is killed mid-conversation. Higher fleet size or a network wobble finds a new crack each time.

## 3. What stays

- tmux on each host is the source of truth.
- Panes keep their current path: `ssh -tt` through a shared master, `tmux attach` to an exact target.
- The local machine and remote machines run the same code path (below), so "local" stops being a special case.

## 4. Design

### 4.1 Shape

One `HolyHostLink` actor per host. It owns exactly one ssh channel (remote) or one local process (this Mac) running the **Holy host agent**. Every consumer that today builds its own ssh command calls the link instead.

```
consumers (discovery, agent-state, metadata, lifecycle, git, board, inbox, repo slug)
        │ request(...) / events
        ▼
HolyHostLink (actor, one per host)  ── one ssh session, kept open ──►  holy host agent (python3, on the host)
                                                                          │ local tmux calls, git, ps
                                                                          ▼
                                                                        tmux server(s)
```

### 4.2 The host agent

- Shipped with each Holy build as a resource; started with `ssh … python3 -c <script>` (remote) or `python3 -c` (local). Nothing is installed on the host, so agent and app versions never drift. Must run on python 3.9.
- Speaks newline-delimited JSON on stdin/stdout. Two message kinds:
  - **Requests/responses**, tagged with an id: `inventory`, `inspect(session)`, `git(path)`, `create(spec)`, `kill(exact identity)`, `setOption(...)`, `board(...)`, and so on. The agent enforces each request's deadline itself and answers `{"id":…, "error":"timed_out"}`; the channel is never killed to cancel work. Cancellation is a message.
  - **Events**, untagged: session created/destroyed/renamed, pane state and `@holy_*` option changes, agent-state registers.
- Events come from local observation, which is cheap on the host (one `tmux list-panes -a -F …` is one call): the agent diffs successive snapshots and emits only changes. To react immediately instead of on an interval, it may hold a tmux control-mode client (`tmux -C`) for the global `%sessions-changed` notification. Control mode alone is not enough: per the tmux 3.8 manual, `refresh-client -B` subscriptions cover only the attached session, so fleet-wide pane state still comes from `list-panes -a`. If a control client is used it attaches to a dedicated hidden session with `-f no-output,ignore-size,read-only` so it never affects sizing or output.
- The agent replaces, on the host side: the rich discovery script, the agent-state monitor's per-poll ssh, `HolyHostStateMirror`'s per-launch journal writes for remote hosts, the metadata sync scripts, lifecycle probes, git status, and remote board/inbox commands.

### 4.3 The link

- States: `connecting`, `up`, `down(reason)`. The UI shows one host state derived from this, with the classified reason.
- Liveness: the agent emits a heartbeat; missing heartbeats mark the link down. The interval derives from the master's keepalive constants (`HolySSHTransportManager.serverAliveIntervalSeconds × serverAliveCountMax`), not a new literal.
- Reconnect: exponential backoff with jitter, reset on success. While down, consumers get an immediate typed `hostDown` error instead of each spawning its own attempt.
- On reconnect the agent sends a full snapshot first, then deltas. Consumers are idempotent over snapshots.
- SSH failure diagnosis happens once, at connect time, from ssh's exit status and evidence, not on every question.

### 4.4 Pane connections

- Panes still each use one session on a shared master. A master's capacity is sshd's `MaxSessions`, which is per connection.
- Masters become a pool per host instead of two fixed lanes (`i0`, `i1`). When a session open on a master is refused, that master is marked full and the next pane goes to a new master. A refusal is the signal, so Holy needs no count of the remote cap. A thousand panes is about ten masters at the current drop-in value; the pane admission ceiling (`surfaceChannelsPerHost`, default 100) is removed.
- The link's own channel lives on its own master, so pane load can never starve sensing and sensing can never starve panes.

### 4.5 What gets deleted

- The 16 per-call ssh command builders and their option literals, except the pane attach path.
- The per-call zsh wrapper's lock dance, slot directories, `client-error` files, and substring diagnosis, for everything except pane attach.
- The remote monitor's 750 ms ssh polling.
- Converge's and Hosts' per-session inspection processes and every fleet-level discovery deadline.
- `HolySSHAdmissionLimits` control and discovery counts (`controlOperationsPerHost`, `discoveryOperationsGlobally`, `discoveryOperationsPerHost`); the link serializes nothing it doesn't have to and the agent bounds its own work.

## 5. Migration, one consumer at a time

Each step ships behind the link interface with the old path deleted in the same change, and each is independently revertible.

1. **Link + agent skeleton:** connect, heartbeat, snapshot of sessions and panes. Hosts sheet reads the snapshot. Acceptance: MacBook Hosts shows all Studio sessions within one snapshot at the current fleet size, with zero per-session ssh processes.
2. **Agent-state monitor** moves to agent events. This removes the largest source of ssh churn.
3. **Converge** consumes the snapshot instead of running discovery.
4. **Metadata sync and lifecycle** (create, verified kill, options) become requests.
5. **Git, repo slug, board, inbox** become requests.
6. **Pane master pool** replaces fixed `i0`/`i1` lanes.
7. **Local host** runs the same agent without ssh; the local discovery and mirror paths are deleted.

## 6. Acceptance measures (for the whole program)

- SSH session opens per host per hour = panes opened + link reconnects. Measured from the MacBook with `ps`/`lsof` on the masters.
- Seven days of normal use with zero "Session open refused" lines in the MacBook Holy log.
- Host state on the MacBook reflects a Studio-side pane state change in under the transport target the monitor already promises (2 s), at the full Studio fleet.
- Restore All of the full fleet with zero failed rows (field check mn-ffc2a4 still applies).
- No bounding literal introduced; every interval derives from a named authority.

## 7. Out of scope

- Rendering panes through tmux control mode. Panes stay real terminals.
- The Studio running two Tailscale backends at once. That is an environment fix (pick one backend), tracked separately; the link makes its symptom one clear "down" state instead of scattered timeouts.

## 8. Questions for reviewers

1. Is python3 on every host an acceptable hard dependency, or should the agent be a zsh/POSIX script, or a small compiled binary pushed per build?
2. Should the agent use tmux control mode for `%sessions-changed` at all, or is a snapshot diff on a derived interval simpler and good enough?
3. Two Holys (MacBook and Studio) will each run an agent against the Studio's tmux. Any write path (options, kill) that needs cross-agent ordering beyond what tmux's own command queue gives?
4. Is "refusal marks a master full" safe against sshd refusing for other reasons, and what else in sshd can refuse a session open?
5. What is the smallest step 1 that proves the link survives a Tailscale identity flip and a laptop sleep/wake?
6. Is anything in section 4.5 still load-bearing in a way this document missed?
