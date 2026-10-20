# Holy Host Link: engineering specification and design audit

**Status: R3 approved to build by Erik, 2026-10-19. Implementation authorization is recorded in section 18.2. This is not an installed acceptance receipt.**

Revision R3 narrows the build orders following the supplied reviews and Erik's explicit instruction to begin without investigating the historical leak. R2 history remains in section 18.1; current authority is section 18.2. Implementation track: `mn-c9746b`; authorization item: `mn-cdfbf4`; separate current-code false-empty repair: `mn-92f3fc`.

**Recommendation:** replace per-request control SSH with one owned, persistent foreground connection per application instance and configured host route. Keep terminal attachments separate. Build pane pooling as a separately gated part of this program. Preserve bounded work, exact identity, host-owned journals, and truthful partial state.

The normative specification starts at [section 9](#9-audit-verdict-and-evidence). Sections 1 through 8 below are the original proposal, retained as history. Where they disagree, sections 9 through 18 govern. In particular, the incident does not establish the exact leak mechanism, a channel refusal does not establish capacity, and a persistent connection does not eliminate deadlines or cancellation.

Review item: `mn-8bb8f7`, track `mn-5db142`. Source pin audited: `27014d0f5f99b51b28c237eb3db9e0a1fa180da1`. Original proposal is also recoverable from that commit. The current instruction authorizes work-order updates, implementation and isolated verification. Installs, production network changes and interruption of live sessions remain outside this authorization.

<details>
<summary>Original proposal, superseded by the audited specification below</summary>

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

</details>

## 9. Audit verdict and evidence

### 9.1 What is justified

A focused replacement of the control execution layer is justified by its measured shape: repeated SSH channels, independent process runners, wrapper-only cancellation, and shared failure impact. Replacing tmux or terminal rendering is not justified by this incident. The existing transport already centralizes destination validation, connection creation, socket privacy, and admission. Preserve those protections instead of treating all existing code as disposable.

The deliverable is a falsifiable design for removing this failure family. Nobody can guarantee that software will never need revision. Acceptance therefore requires resource accounting, fault injection, and sustained two-host evidence, not just a cleaner diagram or seven quiet log days.

### 9.2 Audit of every original evidence claim

`Verified` means inspected in this review. `Reported` means present in the supplied incident account or a prior checked-in receipt, without the underlying measurement reproduced here. Counts and source locations refer to the pinned commit above.

| Original claim | Verdict and corrected interpretation | Receipt |
|---|---|---|
| 16 calls across 13 files, each with independent SSH options | The literal search yields **16 calls across 12 files**. It misses the injected `transportManager.command` in Archive: the audited total is **17 call sites across 13 files**, including one interactive pane call. Not every call specifies timeout options. Connection-level keepalives are owned by the master, so passenger flags do not independently reconfigure it. | Source scan below; mapping in section 16. |
| Monitor opens every 750 ms per host, bounded at 1.2 s, about 4,800/hour | Verified configuration, corrected denominator: **per host/socket endpoint**, not necessarily per host. 4,800/hour is the nominal maximum at a 0.75 s cadence, not a measured rate. Slow reads and the minimum post-read delay lower it. The monitor also invokes the host journal helper, so it is not a pure read. | `AgentState/HolyTmuxAgentStateMonitor.swift:32`, `:207`, `:363`, `:398`, `:747`; `HolyHostStateMirror.swift:49`. |
| Friday's change opens one inspection per session | Verified. Census remains per configured socket; remote rich inspection fans out per inventoried session. Width defaults to six, derived from eight control operations minus two lifecycle reservations. Fan-out raises channel churn; it does not itself prove a leak. | `Remote/HolyRemoteTmuxDiscoveryService.swift:123`; `HolySSHAdmissionController.swift:38`; commit `c05087dbc7cb6449c25fce114fc0572b54dc4119`, 2026-10-16. |
| Jammed master, 110 orphaned client-error descriptors, fresh success, MaxSessions 110 | **Reported incident evidence.** Strongly supports a connection-specific failure. Descriptor count is not a server session census, wrapper exit is not proof all descendants exited, and a fresh connection working does not certify every host subsystem. The now-cleared connection cannot be remeasured. Local config text does contain the include before `MaxSessions 44`, and the drop-in contains 110. Effective historical configuration for that authenticated connection was not reverified. | Supplied 2026-10-19 account; current `/etc/ssh/sshd_config:19,43`, `/etc/ssh/sshd_config.d/99-holy-ghostty-maxsessions.conf:2`; `scripts/install-holy-studio-guards.sh:130`. |
| Rich discovery costs 0.6 s/session, 93 sessions took 56.6 s | Reported historical measurement; current code and the sealed `mn-252fae` handoff explain the same fleet timeout problem. Not a new benchmark or a constant that may be extrapolated to every host. | `.handoff/mn-252fae-p0-restore-sync-fully-restore-100-sessions-without-clicking-retr.md`; discovery comments. |
| `ssh -O check` succeeds while session requests hang; timeout kills only wrapper | First part is a reported event and consistent with what the check measures. Current discovery sends TERM to its direct `Process`. The monitor escalates TERM to KILL for that direct PID. Neither proves remote descendant cleanup or a leaked OpenSSH slot. | `HolySSHTransportManager.swift:258`; `HolyRemoteTmuxDiscoveryService.swift:534`; `HolyTmuxAgentStateMonitor.swift:809`. |
| SSH failure diagnosis matches stderr substrings | Verified. It also uses exit status and stage markers. Its current key-exchange-reset classification claims saturation more strongly than the evidence permits, and generic channel refusal has no capacity-specific case. Preserve evidence, reduce diagnostic certainty. | `Remote/HolySSHFailureDiagnosis.swift:73,120`. |
| 13 of 15 Remote commits are fixes | Verified with the stated date/path filter at the source pin. Commit prefixes are historical context, not proof of bad architecture or of this incident's cause. | `git log --since=2026-08-01 --format='%h %s' -- macos/Sources/HolyGhostty/Remote/`. |
| Python is present on both hosts, versions stated | Existing remote Python dependency verified. The version claims are historical: this review's shell resolves `/opt/homebrew/bin/python3` to **3.15.0**, while `/usr/bin/python3` reports **3.9.6**. No MacBook runtime was probed in this review. Resolve and report the actual executable used, not merely `python3` on a different PATH. | `HolyHostStateMirror.command`; `Archive/HolyArchiveRemoteQuery.swift:358`; read-only version commands. |

Reproduce the call-site scan from the pinned checkout:

```sh
rg -n 'HolySSHTransportManager\.shared\.command|transportManager\.command' macos/Sources/HolyGhostty
```

Local review tools reported OpenSSH 10.3p1, tmux 3.8, macOS 26.6.1. These are environment observations, not certification of the MacBook or the incident-era binary.

### 9.3 External contract corrections

- `MaxSessions` limits simultaneous shell/login/subsystem sessions **per SSH connection**; stock default is 10. `MaxStartups` concerns concurrent unauthenticated connections. Neither is a tmux session-count limit. Processes, descriptors, PTYs, memory, CPU, per-source admission, and service policies remain real constraints. The first applicable configuration value generally wins; verify effective configuration for the actual user/address before making an operational claim. [OpenSSH sshd_config](https://man.openbsd.org/sshd_config)
- OpenSSH's server tracks session allocation separately from child PID exit and channel cleanup. That makes retained channels plausible, not proven here. The client has explicit mux cleanup when a passenger disappears; “killing a client leaks a slot” is not the documented contract. Reproduction must distinguish a surviving SSH descendant, inherited pipe, wrapper defect, and OpenSSH defect. [OpenSSH 10.3p1 session.c](https://raw.githubusercontent.com/openssh/openssh-portable/V_10_3_P1/session.c), [mux.c](https://raw.githubusercontent.com/openssh/openssh-portable/V_10_3_P1/mux.c)
- The mux message “Session open refused by peer” loses the server's detailed reason. Treat it as `channelOpenRejected`, not `masterFull`. Server session allocation refusal is one possible origin. Fresh success isolates a connection problem but does not identify which resource or policy rejected it. [OpenSSH 10.3p1 serverloop.c](https://raw.githubusercontent.com/openssh/openssh-portable/V_10_3_P1/serverloop.c)
- `ssh -O check` tests the master, not successful command execution. Current OpenSSH additionally documents `-O channels` and `-O conninfo`; feature-detect these for diagnostics on each client version. Channel listings still need type interpretation and do not reveal the server's configured maximum. [OpenSSH ssh](https://man.openbsd.org/ssh)
- tmux control subscriptions can target explicit pane/window IDs; wildcard subscriptions cover the attached session. They are not an automatic fleet subscription. `%sessions-changed` is not a stream of every Holy register change. A hidden attached control client changes server/client state and requires special lifecycle handling. **Version 1 uses host-local census and snapshot differences, with no hidden session or control client.** [tmux 3.8 manual](https://raw.githubusercontent.com/tmux/tmux/3.8/tmux.1)

Upstream source is a contract reference, not proof of Apple's exact installed patches. Isolated replacement-path tests record the runtime identities they actually exercise. Reproducing the historical incident is not required or scheduled.

### 9.4 Findings that change the design

| Priority | Finding | Required disposition |
|---|---|---|
| P0 | Automatically closing a rejected master can terminate unrelated live attachments. | Separate control and pane ownership; only drain pane masters, never retire a busy one to repair observation. |
| P0 | Lost replies to create/kill/Board writes can cause duplicate or wrong-target work after reconnect. | No automatic replay of ambiguous mutations; exact identity, operation IDs, preconditions, and reconciliation. |
| P0 | A partial/stale inventory can become false absence and archive live work. | Coverage per socket and generation, atomic snapshot publication, explicit unknown state. |
| P0 | Deleting the monitor/mirror path deletes journal writes and missing-register restoration. | Preserve producer-host persistence and two-viewer merge semantics before removing callers. |
| P1 | A single helper can block heartbeats behind git, SQLite, or a huge Archive reply. | Independent protocol loop, bounded jobs, prioritized/chunked output, separate component freshness. |
| P1 | No framing, version negotiation, stream sequencing, or queue bounds are specified. | Define the wire contract and bounded resynchronization below. |
| P1 | Cancellation messages alone do not stop hung child processes or inherited pipes. | Give every transient child an owner, cancellation class, drain bound, and reap requirement. |
| P1 | Dropping all admission counts replaces starvation with uncontrolled load. | Remove fixed total pane ceilings; retain fair queues, concurrency budgets, and handshake pacing. |
| P1 | The migration omits Archive, bridge installation, Board preflight, detach/title/model writers, and supervisor probes. | Map all 17 call sites plus nested helpers; enforce the replacement boundary in source checks. |
| P1 | “Panes stay as they are” conflicts with adding a dynamic master pool. | Separate workstream and acceptance gate; no pane transport replacement during control cutover. |
| P1 | Transport heartbeat and observation freshness are conflated. | A responsive helper may still have a stale socket, journal, or Board component. |
| P2 | Log silence, lsof counts, and fix-count history are insufficient acceptance. | Use process/channel counters and independently observed server-side receipts. |

### 9.5 Answers to the six original review questions

1. **Runtime:** use the already-required Python runtime, standard library only, compatible with 3.9. Resolve its absolute path in the actual execution environment and negotiate capabilities. No package manager, auto-install, daemon, or compiled multi-platform distribution in this work. Missing Python makes control unavailable with a precise reason; it does not close an existing terminal. Replacing Python is a separate decision only if preflight or scale gates fail.
2. **tmux observation:** use bounded host-local snapshots first. Control mode is deferred optimization, not a dependency, and no hidden session is created.
3. **Two viewers:** each owns its own link/helper. A Swift actor is not a cross-viewer lock. Use existing host journal transactions and tmux conditional command-queue writes; additional cooperative mutation locks serialize Holy clients only. Preserve conflict detection against external tmux writers.
4. **Refusal:** never infer a full master from refusal alone. Use the pane-pool rules in section 15. A failed fresh master stops expansion instead of creating an unbounded sequence of connections.
5. **Smallest useful proof:** a read-only Hosts snapshot plus the real agent-state/journal path, isolated from pane transport, surviving loss, sleep/wake, stalled workers, and a complete snapshot after reconnect. A “hello and ping” demo alone is insufficient.
6. **Still load-bearing:** exact targets, coverage, provenance, journal restore, metadata CAS, process cleanup, output bounds, fair admission, route validation, trust checks, and all existing confirmation gates. The replacement must assume those responsibilities before any old path is deleted.

## 10. Required invariants and boundaries

`MUST` is an implementation requirement. Numeric policies must have the authority or derivation required by section 12.3. Test workload sizes in section 17 are deliberate validation workloads, not product capacity limits or achieved measurements.

| ID | Invariant | Primary acceptance |
|---|---|---|
| I1 | Control failure, cancellation, upgrade, or reconnect never kills/detaches a user's tmux session or pane attachment. | T1, T3, T14 |
| I2 | Every transport has one explicit owner, purpose, generation and accounting record; no accidental duplicate primary link or per-request SSH connection churn. Start with one persistent control link per app instance and route. An additional persistent purpose requires measured need and a recorded design change before enabling it, never an ad hoc fallback. | T2, T3, T15 |
| I3 | Unknown, incomplete, missing, stale, or malformed evidence never becomes an empty authoritative fleet. | T4, T5, T6 |
| I4 | A mutation is scoped to the intended account, socket, server incarnation, session/pane identity, and approved action. | T7, T8, T9 |
| I5 | Every accepted request, local child, buffer, and transport has one owner and a terminal accounting state. | T1, T2, T10 |
| I6 | New link generations cannot accept responses or deltas from old generations. | T3, T4, T5 |
| I7 | The host owns attention and journal truth; viewer caches cannot overwrite newer host state or clear unanswered questions. | T8, T11 |
| I8 | Slow work and bulk output cannot starve liveness, cancellation, core inventory, or user actions. | T10, T12 |
| I9 | Fleet size is not a product ceiling. Resource pressure queues or reports a concrete failure; it never silently truncates membership. | T12, T13 |
| I10 | Failed prerequisites block dependent work; no automatic alternate SSH path, legacy fallback, or changed trust policy. | T6, T9, T16 |
| I11 | Existing consumer semantics and safety gates survive transport replacement, including Archive read-only access and Board identity. | T8, T11, T16 |
| I12 | Observability reports what is known, with stage, generation, component freshness, and original bounded evidence. | T15, T17 |

Scope: control transport, host helper, consumer adapters, and separately gated pane pool. Rendering, tmux as the session authority, harness launch/resume policy, provider hooks' semantics, Manna ledger format, and existing production databases' schemas are not casually redesigned. Any required schema change needs its own reviewed migration before that phase proceeds. Do not change Tailscale or sshd policy as part of this design.

## 11. Ownership, transport, bootstrap, and health

### 11.1 Components

```mermaid
flowchart LR
    C[Hosts, monitor, Sync, lifecycle, metadata, Board, Archive] --> L[HolyHostLink actor]
    L --> T[One foreground SSH process]
    T --> H[Bundled Python host helper]
    H --> O[Local bounded collectors and typed operations]
    O --> X[Exact tmux sockets, host journal, git, agent-do]
    P[Terminal surfaces] --> M[Separate pane master pool]
    M --> A[Exact tmux attach]
```

Proposed responsibilities, not mandatory class boundaries. Implement only those needed by the current consumer; preserve the ownership boundaries when combining or splitting types:

- `HolyHostLinkRegistry`: de-duplicates consumers by configured route, reference-counts demand, and owns route generations.
- `HolyHostLink`: owns one transport task, handshake, request table, wire parser, snapshot cache, subscriptions, and state machine. Blocking I/O and subprocess waits never run on the UI actor.
- `HolyHostProcessTransport`: local/SSH byte-stream adapter with the same framing and cleanup contract.
- Bundled `holy_host_agent.py`: protocol dispatcher, collectors, component health, and typed host-local adapters. It does not become a new authority for sessions or Board data.
- `HolyHostWorkScheduler`: work classes, queue admission, coalescing, and reservations.
- `HolySSHPanePool`: separately owns pane masters and attachment leases. The link has no method to terminate one of these masters.

Route identity includes stable configured host ID, destination/user/port and relevant SSH configuration generation. An alias is not sufficient to merge two routes or reuse a socket. Preserve current destination grammar and short, private, collision-resistant socket paths for pane masters. Changing host/account/route fences old responses immediately. Each app instance has its own owner ID and socket namespace; it must not inherit another instance's master merely because a pathname exists.

The helper reports the authenticated UID, host boot identity, tool paths/versions, helper digest, and protocol version. These corroborate routing but do not replace SSH host-key authentication. A changed identity invalidates cached authority and requires a new full snapshot. Multiple aliases may cost additional connections until explicitly resolved; do not guess that two hosts are the same.

### 11.2 One foreground SSH connection for control

Use the system OpenSSH client, invoked directly by `Process`, with stdin/stdout/stderr pipes. No per-request zsh wrapper, `-f`, control socket, or reusable master is needed for this single long-lived channel. Explicitly disable connection sharing with `ControlMaster=no`, `ControlPath=none`, and `ControlPersist=no`, even if the user's SSH configuration enables it. [OpenSSH connection-sharing options](https://man.openbsd.org/ssh_config#ControlPath)

Use `-T`, batch authentication, one connection attempt, the named control connect budget, and no agent/X11/port forwarding. Preserve configured SSH destination resolution, ProxyJump/ProxyCommand routing, identities, and normal known-host verification. Do not disable host-key checks or read private keys into Holy. Remote host-key or authentication errors enter `blocked`, not a reconnect storm. Quiet/bootstrap shell behavior is verified; unexpected stdout is a protocol failure with bounded diagnostics.

Local execution retains its existing mechanism while sharing the relevant semantic contracts and tests. Moving local consumers into the helper is optional and requires evidence that it simplifies correctness or maintenance; symmetry alone is insufficient. Isolated local subprocess fixtures may exercise the remote helper without changing production local consumers.

### 11.3 Bootstrap and compatibility

The application bundles the complete helper source and its SHA-256. A small fixed bootstrap resolves approved tool paths in the same shell environment that will execute them. On the currently supported Macs, explicitly use the established login-shell dialect; do not silently switch to an interactive shell when a tool is missing. Allow explicit configured absolute paths. Scrub inherited `TMUX`, `TMUX_PANE`, and unintended `TMUX_TMPDIR`; resolve requested socket endpoints explicitly.

Pass no request values, paths, tokens, or full helper source through an interpolated shell program. The fixed bootstrap launches `python3 -u -c <fixed loader>`. The loader reads an exact bounded byte length and digest followed by the bundled source from stdin, verifies it, then hands the same byte stream to the protocol. Do not use `python3 -` or read stdin to EOF, which would consume the request channel. No remote file installation or launchd service is required.

The initial bootstrap header, source, and subsequent frames have explicit length limits. Both parsers must preserve bytes already buffered after the source boundary. A failed/partial bootstrap exits without executing requests. Python features used must work on 3.9; test the actual resolved runtime on both Macs. Optional git, agent-do, Board, and Archive capabilities can be unavailable without disabling core inventory. A missing required tmux capability blocks that component. No per-request fallback to the old transport.

Two app versions may connect simultaneously and run their own bundled helper. The hello exchange selects a common protocol major/minor and capabilities, verifies the expected helper digest, and negotiates limits by taking the smaller supported value. Unknown required capabilities or a major mismatch fail closed. Unknown optional fields are tolerated only where the schema explicitly allows them. Old and new helpers must remain compatible with existing host-owned registers and journals throughout rollout.

### 11.4 State machine and freshness

Transport states: `stopped -> connecting -> negotiating -> synchronizing -> ready`. Any state can enter `backoff(reason)` for recoverable transport loss or `blocked(reason)` for trust, authentication, dependency, or protocol incompatibility. Cancellation of the last consumer closes the owned link deliberately; it does not trigger reconnect. A newer route generation supersedes all earlier tasks.

Health is a product of transport state and per-component state: `fresh`, `stale(lastSuccess, reason)`, `unavailable(reason)`, or `resynchronizing`. A heartbeat proves that the protocol loop ran, not that tmux, SQLite, git, or Board is healthy. Hosts must show retained rows with their age and error when control is unavailable. A live terminal remains independently live. Destructive reconciliation requires fresh complete coverage, not a green heartbeat.

Use a local monotonic clock for elapsed deadlines and freshness. Remote wall-clock timestamps remain event data, not cross-machine timeout clocks. On wake, immediately mark cached authority stale, fence suspended work, and perform one coalesced reconnect/resync if needed. Network path changes schedule one retry; they do not change trust decisions. No overlapping connect attempts per route. Reset exponential backoff only after a stable ready interval, not merely after TCP connect.

## 12. Wire protocol, scheduling, and process lifetime

### 12.1 Framing and request contract

After bootstrap, use UTF-8 JSON with one object per LF-terminated frame. Strings must JSON-escape embedded newlines. Cap a frame before allocation; reject invalid UTF-8, non-object payloads, duplicate JSON keys, invalid IDs, non-finite numbers, and oversized/deeply nested values. The helper's stdout contains protocol only. Capture tool output separately; stderr carries bounded diagnostics and is always drained concurrently.

Every frame has `v`, `kind`, `connection_id`, and `generation`. Requests have a unique `request_id`, typed `op`, validated `args`, and `budget_ms`. Responses carry that ID and exactly one result or error. Mutations additionally carry a stable `operation_id` and preconditions. IDs are opaque strings; sequence counters are decimal strings to avoid numeric precision assumptions. A late response may settle an in-memory tombstone but cannot modify a new generation or complete an unrelated request.

The initial inventory path needs handshake/version and generation identity, typed requests/results/errors, cancellation and health, and a complete snapshot streamed through bounded frames. Implement and advertise only supported operations and frame kinds. The eventual vocabulary includes `hello`, `welcome`, `request`, `accepted`, `result`, `error`, `cancel`, `cancel_result`, `heartbeat`, `snapshot_begin`, `snapshot_chunk`, `snapshot_end`, and `shutdown`; generic `result_begin`/`result_chunk`/`result_end`, `delta`, and `resync_required` arrive only with a demonstrated consumer need. Small results use `result`; large inventories must already span bounded frames and validate completion. Archive's general bulk transfer may be added later. A partial transfer cannot complete a request successfully. There is no untyped remote-shell verb.

Illustrative request shape, with the opaque identity represented structurally:

```json
{"v":1,"kind":"request","connection_id":"c-uuid","generation":"7","request_id":"r-uuid","op":"session.inspect","budget_ms":5000,"args":{"socket_id":"s-opaque","server_epoch":"e-opaque","session_id":"$42"}}
```

`accepted` means validated and admitted, not completed or durably committed. Each request reaches exactly one client-visible terminal accounting state: completed, rejected-before-start, canceled-before-start, failed-with-known-outcome, or outcome-unknown. Disconnect after dispatch is not proof a mutation failed. The server limits request IDs and completed-result tombstones; IDs are never reused within a generation. Retrying a duplicate `operation_id` in the same helper lifetime returns the cached result only when the payload digest matches. Conflicting payloads are rejected. Cross-reconnect exactly-once execution is **not** claimed.

Errors include code, stage, retry class, optional component/target, and bounded redacted evidence. Required codes include `host_unavailable`, `auth_required`, `host_key_rejected`, `dependency_missing`, `unsupported_version`, `protocol_error`, `overloaded`, `deadline_before_start`, `canceled_before_start`, `read_timed_out`, `observation_incomplete`, `identity_changed`, `conflict`, `channel_open_rejected`, and `outcome_unknown`. Preserve OS error domain/code/errno when available. Do not infer CPU/RAM exhaustion or server saturation from a generic launch or reset error.

### 12.2 Work classes and backpressure

The protocol I/O loop is independent of worker execution. Heartbeats, cancellation, shutdown, and resync use reserved control queue capacity. Core inventory and register reads have a reserved worker per configured socket, so a stalled socket does not block another. Mutations are ordered per exact target and cannot be starved by enrichment. Git, process classification, Board, and Archive use bounded background lanes; identical reads coalesce by route, operation, and input digest. Distinct repositories share a git refresh rather than repeating it per pane.

Queue admission counts accepted work before execution. Deadline includes queue wait; a request that expires before dispatch must not later start. Once sent, the client cannot silently replace it. The helper uses its own monotonic deadline derived from `budget_ms`; client cancellation covers transit delay and the client-side absolute wait. Timers do not promise rollback of dispatched side effects.

Chunk bulk results and snapshots. Between chunks, schedule control and core work before more bulk data. A single TCP stream still has head-of-line blocking; bound bytes already queued to the pipe. When a consumer is slow, coalesce replaceable state changes by identity. Never silently drop mutation results or claim an event stream is complete after overflow. Emit `resync_required`, invalidate that component's delta authority, and send a fresh bounded snapshot when credit returns. If even the reserved control queue cannot drain by its deadline, close only the owned control link and report pending mutation outcomes as unknown.

### 12.3 Policy authority, bounds, and calibration

Centralize operational policy and expose effective values in diagnostics. Every policy affecting safety, resource use, responsiveness or recovery belongs to one of the following groups and has a named reason or measurement. Ordinary implementation constants do not need register entries. A round number is not its own justification. Bounds remain mandatory; unsupported literals do not become requirements merely because they appeared in an earlier draft.

| Group | Authority | Change rule |
|---|---|---|
| Existing contracts | A named current caller, wire/schema limit, or established product behavior | Preserve its meaning during transport migration; cite the current source. |
| Safety bounds | A stated failure being prevented and a derivation from the protocol, maximum live allocations, or owned-process model | State units, scope, enforcement point, overflow result, and a boundary test. Never use a parser/queue bound as a fleet-size ceiling. |
| Adjustable defaults | A named scheduling/recovery tradeoff and a measured baseline on declared hardware/runtime | Keep tuning separate from correctness. Validate before enabling the consumer; do not copy unrelated SSH timeouts or server settings. |
| Performance targets | A named user-visible requirement and an agreed test workload/hardware envelope | Record before certification, with the baseline and rationale. Do not loosen a target after a failed run without a reviewed change and a retained failure receipt. |

Record policy beside the implementation and its focused tests as each capability is built: owning symbol, value/unit/scope, source or derivation, named reason, boundary behavior and validation. P0 starts with wire/bootstrap bounds; P1 adds transport/collection policies before enabling remote Hosts; pane-specific policies are due at P5. Do not require unrelated future policies before coding. A missing safety bound blocks only the capability that needs it. Ordinary tuning within the approved design does not require another whole-design or human approval cycle.

| Policy family | Retained authority or required derivation | Named reason and evidence |
|---|---|---|
| Core observation cadence and freshness | Retain the existing remote monitor's 750 ms cadence and 2 s freshness objective (`HolyTmuxAgentStateMonitor.pollInterval` and its cadence comment); coalesce and never overlap | Preserve current observation responsiveness while removing per-poll SSH. A missed freshness objective marks stale; it is not proof of absence. |
| Connect and caller operation budgets | Use the current control-connect owner and existing Board, Archive, lifecycle and bridge interface budgets; journal wait remains `HolyDatabaseSchema.busyTimeoutMilliseconds` | Avoid changing caller semantics during a transport replacement. Do not turn a process/read budget into a whole-fleet completion cap. |
| Core read, hello, heartbeat, silence and reconnect | P1 measures healthy bootstrap/read latency and protocol-loop scheduling/write delay as the transport is built, then records separate deadlines and a jittered backoff policy against the recovery target | Detect a stalled peer without confusing slow enrichment with link loss. Silence must allow the chosen heartbeat and measured jitter; reset backoff only after a stable ready interval. No new duration from the superseded draft is binding. |
| Transient-child cleanup | Derive TERM grace and final reap/drain bounds from owned-job fault tests; retain class-specific cancellation and escalation | Bound orphan lifetime without signaling a hosted tmux/harness process. A cleanup failure remains visible and blocks further unaccounted work. |
| Frame size, JSON depth and chunk payload | Derive finite parser limits from the schema's supported field sizes and worst-case wire encoding; choose chunk size through fragmented-input and slow-reader tests | Prevent allocation/recursion abuse and long bulk writes ahead of control traffic. A valid large result is split across bounded frames, not truncated to fit one frame. |
| Request queue and output credit | Derive finite accepted-work/byte bounds from measured retained bytes per request/frame and the control/action reservation required by the scheduler | Bound in-flight memory and preserve cancellation/liveness under overload. Rejection names the policy and occurs before dispatch; it does not drop fleet members or mutation results. |
| Workers and concurrency | Retain one mutation at a time per exact target for ordering; isolate core work by socket and reserve control/action service. Choose other worker/opening counts from isolation and load tests | Prevent same-target races and background starvation while pacing processes and authentication. Worker counts limit concurrent work, never total retained sessions. |
| Snapshot assembly and retained state | Stream bounded chunks and separate core membership from optional enrichment. No fixed total snapshot-byte ceiling is authorized by this spec | A large healthy fleet must remain completely representable. Measure retained identity/state bytes as fleet size grows; an arbitrary cache threshold must not downgrade complete coverage. |
| Helper/viewer memory and response performance | Record measured baselines, allocation ownership and supported hardware workload; select any absolute release budgets with that evidence before P7 | Require balanced lifetimes and no retained per-cycle growth at a fixed fleet. The previous 64 MiB snapshot ceiling and 128/256 MiB RSS targets are withdrawn, not hidden defaults. |

There is no fixed maximum number of live panes or total inventory rows in this policy. A 1,000-item Restore/Open batch remains in its existing durable/batch model and submits bounded waves instead of spawning every process at once. Queue pressure waits or rejects the affected work with its exact policy reason and preserves every batch row. It must not turn a healthy complete inventory into partial coverage.

Distinguish evidence failure from resource exhaustion. `partial`, `unavailable`, or `identity_changed` must name the actual cause: interrupted transport, cancellation/deadline, invalid framing/output, failed scope, changed incarnation, or a specific resource failure. A parser-policy violation is a protocol error, not proof that the machine ran out of memory. If the machine genuinely cannot finish a collection, report the named resource and observed failure (for example allocation failure or FD exhaustion), retain the prior committed snapshot as stale, and withhold absence authority. An unexplained cache threshold or fleet size is not an acceptable reason to truncate coverage.

### 12.4 Child ownership and cancellation

Each spawned job has an owner record: request/collection ID, PID and creation identity, process group if applicable, stdin source, both output drains, deadline, and reap state. Set child stdin to explicit input or `/dev/null`; it must never inherit the protocol stream. Close unrelated descriptors. A bounded buffer must continue draining or close the producer deliberately; merely refusing to append does not resolve pipe backpressure.

Read-only workers may run in a newly owned process group. Their timeout cancels only that group, drains/closes pipes, and reaps the direct child. Never signal the helper's whole group, a tmux server, a PTY session, or a group discovered by name. Inspection must never start a tmux server. Do not infer ownership from a stale PID; cancel timers on child completion and prevent PID reuse races.

Mutations have a point of no return. Before dispatch they can be canceled. After dispatch, `cancel` means stop waiting or cancel only where the operation adapter can prove safety; otherwise return `outcome_unknown` and reconcile. The helper must not kill a newly created tmux server or a harness as collateral cleanup. Blocking mutation CLI calls belong in separately owned workers, not the protocol loop. Every mutation adapter must establish before admission how its transient CLI/worker can be stopped and reaped while preserving any hosted result; long-lived tmux/harness work cannot share its cleanup group. An adapter without that proof remains unsupported. If cleanup unexpectedly fails, mark that mutation lane unavailable and keep observation running while resolving ownership; repeated reconnects must not admit more unaccounted workers. A timeout must never say “session untouched” unless it proves the action did not begin.

On normal link shutdown or stdin EOF, refuse new jobs, cancel safe queued/read work, account for started writes, reap owned transient workers, and exit. On network black-hole, a client heartbeat/lease tells the remote helper to stop accepting mutations and retire its own safe workers. A new helper can overlap a dying helper temporarily; generation fencing, host-side locks, and no replay protect this interval. Graceful control cleanup may escalate to the owned foreground SSH PID after the cleanup budget. There is no shared master behind it to kill.

## 13. Inventory, events, identity, and durable state

### 13.1 Fast membership, separate enrichment

Probe only the configured socket scope: an explicit socket if configured, otherwise the repository's existing default/`holy` targets from `probeTargets`. Do not silently claim all tmux servers on the machine. Carry the exact resolved socket path and owner; scrub inherited tmux environment. A host may have one fresh socket and another unavailable socket.

The fast collector performs a bounded census of sessions and panes with fixed formats, including all required Holy registers and source provenance. One `list-panes -a` addresses one tmux server, not all sockets. Core work must be O(sockets + returned rows), with a fixed small number of tmux CLI calls per socket. No per-session SSH, no per-pane `ps`, no per-option `show-options`, and no git scan in the core loop. Rich process classification and git state are separate, cached, requested by demand and invalidation.

Use an explicit reversible field encoding inside local tmux output, not sanitization that loses data. The initial codec uses fixed `#{q:field}` formats, unescaped TAB between fields and unescaped LF between rows. Decode backslash escapes incrementally across read boundaries, including escaped TAB/LF/backslash, before splitting logical records. Do not run the output in a shell or pass it through a shell parser that discards escaped newlines. Preserve empty fields and test the codec against tmux-generated bytes. Invalid encoding makes that observation incomplete. [tmux 3.8 format quoting implementation](https://raw.githubusercontent.com/tmux/tmux/3.8/format.c)

Core rows contain socket/server identity, session/window/pane IDs, names, creation identity, runtime provenance, stable working-directory metadata, current foreground evidence, and the existing versioned registers. Presence of a pane title or inferred cwd is not Holy provenance. Remote output is data: strings containing `#(...)`, shell substitutions, control characters, quotes, or delimiters must never execute or alter framing.

### 13.2 Identity and generation

A live identity is the tuple `(route/account identity, resolved socket, server epoch, tmux session ID, session creation identity[, pane ID])`. Names are display/lookup attributes, never the sole destructive identifier. Derive a server epoch from verified host boot identity, server PID and start identity, and socket identity, then carry it unchanged through one observation generation. PID or session ID alone can be reused after a restart. If an epoch cannot be verified, observation may continue as partial, but destructive commands cannot use it.

At each collection boundary, verify the server incarnation and membership before/after any separately obtained details. If they differ, publish explicitly partial information and schedule a coalesced rescan. Never combine rows from two incarnations into one complete snapshot. A successful current census may establish membership even when optional enrichment fails, but legacy consumers that require rich metadata keep their existing completeness requirement until deliberately adapted.

For mutations, revalidate inside the target tmux server's conditional command queue, using immutable IDs and the expected incarnation/creation metadata. Cooperating helpers additionally serialize per target. A file lock alone cannot protect against arbitrary external tmux clients, and a separate probe followed by a name-based kill is not an atomic guarantee.

### 13.3 Atomic snapshots and ordered differences

Every snapshot includes `snapshot_id`, component, generation, schema, collection start/end times, covered socket set, and status for every requested socket: `complete`, `partial`, `unavailable`, or `identity_changed`. `snapshot_begin` announces the set, chunks carry numbered rows, and `snapshot_end` carries row count, content digest, and final coverage. A client may display provisional rows as loading, but cannot publish authoritative absence until the end validates. EOF, timeout, truncated output, bad count/digest, or missing chunks retains the prior committed snapshot as stale.

Complete snapshots are sufficient initially, including for monitoring if they meet responsiveness and load requirements. Implement deltas only when useful measurements justify them. If enabled, each component stream has a monotonic `seq`, scoped to the helper generation. A snapshot captures an immutable cache view and establishes a sequence watermark. Buffer differences after that watermark until snapshot commit; then apply them in order. Assign sequence numbers after coalescing, at publication, so coalescing does not silently create gaps. A delta names `base_seq`, `seq`, and explicit upserts/removals by exact identity. Reject duplicates with different content and any gap, unknown base, schema mismatch, or old epoch. Request one resync and suspend deletion authority until it completes. Reconnect always starts from a full snapshot; no unimplemented event replay is promised.

These are **state differences**, not an exhaustive event history. A session created and destroyed between polls may never be seen. Durable finish, prompt, seen, harness-identity, and watcher registers preserve their existing meanings. Do not present polling as a lossless stream of every lifecycle transition. The journal/hooks remain responsible for durable facts.

### 13.4 Absence is a proof obligation

Only current complete coverage of the same namespace/incarnation can authorize Sync to reconcile an absent row. Socket connection failure, exit code 1, a missing or stale socket, failed authentication, a timeout, or a helper restart does not prove an empty fleet. A tmux server stopping after its final session and a socket becoming unreachable are distinct from a successful empty census.

The existing source sometimes converts `no server running`, connection errors, or `connection refused` to success/empty (`HolyRemoteTmuxDiscoveryService` census scripts and `HolyTmuxLifecycleCommand.absenceCasePatterns`). This current-code defect is tracked separately as `mn-92f3fc` and must not wait for the Host Link migration. Do not carry those broad predicates into the new authority boundary. Preserve known rows and route server-incarnation loss through existing restore/recovery semantics. A requested verified kill can conclude `already_absent` only from fresh exact identity evidence, or a separately proven destruction of that incarnation. Uncertain absence remains uncertain.

Keep `remote_hosts.last_discovered_at` tied to the completeness contract its current readers expect. Show new core/enrichment freshness separately in memory until a reviewed persistence change is justified. A green partial census must not falsely complete `mn-b6f422`.

### 13.5 Host journal and metadata contracts

The helper must preserve the behavior now embedded in `HolyHostStateMirror`, including its five durable registers, host-local database path selection, same SQLite busy timeout, `BEGIN IMMEDIATE`, newer-event comparison, and “restore only if still missing” conditional tmux write. Do not move authority to the MacBook cache. Two viewers and the producer's own hooks may write concurrently; conflict handling and equal-stamp disagreement remain explicit. A transport migration does not authorize rewriting wire formats.

Separate the cheap register snapshot from journal persistence so SQLite contention does not block core freshness. Stage journal work by exact identity and latest register value, bounded/coalesced by the active fleet. Report journal lag and errors separately. Preserve the existing launch behavior where journal failure does not destroy a created session; failure remains visible. Do not silently drop unsaved state and call durability healthy.

The host journal is not replaced by the helper's lifetime. Preserve independent hook/launch journal writes until an equivalent durable producer path exists. A viewer connection can disappear while agents continue working. Do not delete `HolyHostStateMirror` merely because the monitor now streams; extract/reuse its responsibilities and keep detached-host recovery tests.

Title, note, Today pin, model ownership, seen acknowledgements, last finish, last committed user prompt, and harness identity retain their existing merge/clear rules. Resolve a session name once, verify it byte for byte, then write through the immutable ID and version checks. A temporary unknown value does not clear attention or renew a working lease. Journal restore and metadata writes must not overwrite a newer hook event that arrives during collection.

## 14. Typed operations and mutation safety

Adapters retain existing business logic. The link supplies transport and lifecycle accounting; it is not a new generic automation engine.

| Operation family | Required authority and behavior | Retry/cancel contract |
|---|---|---|
| `inventory.subscribe`, `inventory.refresh`, `session.inspect`, `session.probe` | Explicit socket scope; return identity, coverage, freshness, and partial errors. | Read retries can coalesce; cancel owned inspection only. |
| `journal.sync`, `metadata.compareAndSet`, `attention.acknowledge`, `modelLabel.update` | Existing versioned register validators and host-side conditional merge. No arbitrary `setOption` API. | Re-read/reconcile before a replay; stale/equal conflicting revisions cannot win. |
| `session.create` / restore | Existing typed launch spec, exact requested runtime/cwd, stable Holy session identity and creation operation marker. Create detached, verify identity, then attach separately. | If reply is lost, find the exact marker/identity. Never create a second session merely because acknowledgement timed out. If the outcome cannot be proved, show unknown and require reconciliation. |
| `session.killVerified` | Existing user confirmation, exact current identity and generation, atomic target check, kill, and absence verification. | No automatic replay after possible dispatch. Do not kill a replacement with the same name. |
| `viewer.detach` | Exact Holy-owned client/attachment identity and requested scope. Detach must not become kill or detach other viewers incidentally. | Reconcile client ownership; ambiguous ownership blocks the action. |
| `git.snapshot`, `repo.origin` | Host-local validated path, existing git semantics, distinct cwd/repository identities. | Bounded read, cache by repository, cancelable. Git failure cannot remove a session. |
| `board.state`, `board.estate`, approved `board.action` | Continue canonical `agent-do manna state --json` and `agent-do manna estate --json`, rooted on the owning host. Preserve current action confirmation and claimant identity. | Read retry allowed; arbitrary Board mutation replay forbidden unless the canonical CLI establishes idempotence. |
| `worker.preflight` | Directory existence and executable resolution on the execution host, including all supported version-manager locations. Pin the path passed to launch. | Read retry allowed; a failed preflight blocks creation. |
| `archive.query` | Existing request schema, bound parameters, read-only SQLite, `query_only`, provenance, paging, and existing 16 MiB page bound. | Read retry/cancel allowed; transfer pages in bounded chunks. No write capability is added. |
| `bridge.probe`, approved `bridge.install` / `bridge.remove` | Existing remote bridge transaction, manifest validation, backup/rollback, permissions, and confirmation. | Install/remove is never automatic on connect. Reconcile an uncertain transaction before retry. |

Actual enum names can follow repository conventions; the authority and semantics above are binding. Enumerate every current operation during phase P0. An unclassified command blocks deletion of its old path.

For operations such as create, capture the original intent and operation ID in the existing launch/restore result model before dispatch. The target marker is written as part of the guarded tmux creation sequence, not in a later best-effort request. App termination between dispatch and reply must produce an unresolved item that survives through the existing recovery path. If existing persistence cannot represent that, submit the smallest migration for review before implementing mutation support. Do not claim exactly-once behavior from an in-memory dictionary.

Per-target conditional mutation must be serialized by tmux itself without an asynchronous `if-shell` race. A host-local advisory lock may coordinate cooperating helpers across viewers, with a validated private path and bounded wait. It must not be held while waiting for the network or doing git/Board work. Keep different targets independent. Test two helpers and an external tmux client changing the same target.

Board credentials such as claimant tokens travel only inside the encrypted request and the single child operation's private environment/input. Never place them in SSH argv, global helper environment, logs, caches, metrics, or hello frames. One request's identity must not bleed into another. Treat Board returned text, repo names, paths, and session titles as data. Preserve the existing source of secret resolution rather than creating a second credential store.

## 15. Pane pooling and the 1,000-session requirement

### 15.1 Product promise

Support a request to open or retain 1,000 sessions without a fixed 100-pane gate. Distinguish detached tmux sessions, attached terminal surfaces, SSH channels, SSH connections, and concurrent handshakes in metrics and tests. “1,000 at once” means one user batch that progresses automatically, not 1,000 simultaneous unauthenticated handshakes. The certified test must name how many real surfaces are attached, not substitute 1,000 model rows.

There is no promise of infinite capacity or of ten connections. The approximate minimum pane-master count is `ceil(attached pane channels / usable channels per master)`, subject to distribution and draining; capacity is not advertised by SSH. At 110 usable slots, 1,000 panes need at least ten pane connections, plus the independent control connection. At a server limit of ten they need at least 100. Actual OS resources and failures must remain visible.

### 15.2 Ownership and allocation

Keep OpenSSH responsible for SSH, PTYs, and terminal I/O. Add a pool owner and a version-tested launch/diagnostic adapter, not a new SSH protocol implementation. Masters are created for panes only and keyed by route, owner instance, and generation. Pool states are `starting`, `accepting`, `suspect`, `draining`, and `closed`. Leases are `reserved`, `opening`, `attached`, `closing`, and `released`.

Count reservations before launch so simultaneous requests cannot race past a known budget. Release only after the owned passenger is reaped and its channel closure is established; elapsed time alone is not release evidence. Preserve FIFO fairness with explicit user-action priority and aging. Active panes keep their master assignment for their lifetime; do not rebalance live attachments.

Without a validated capacity hint, start a new master's opening window at one, grow it only after proven successful channel opens, and cap concurrent opening work by the handshake/attachment scheduler. Track successful occupancy and rejection evidence independently. This is a concurrency window, not a ceiling on lifetime panes. A configured per-master hint may guide allocation but never authorize overriding a server refusal. Do not copy 110 from one Studio into all hosts.

The launch adapter must distinguish OS process spawn, SSH channel acceptance, remote attach preparation, attached client identity, and termination. **A running local PID is not attachment success.** It must preserve terminal input, resize, signals, exit status, and all existing renderer behavior. Pin and test any OpenSSH diagnostic parser by version and locale. Unrecognized output is unknown, not success or capacity. Proving this seam on the installed clients is a P0 feasibility gate before pool implementation is admitted; no custom mux wire client is authorized by this specification.

Split create/restore from attach before enabling automatic pane retry. The retried command may only attach to an already-proven exact identity. The current interactive command builder can create/bootstrap sessions, so its entire command must never be blindly retried on a different master.

### 15.3 Rejection and drain algorithm

1. On an unambiguous pre-execution channel-open rejection, fence new allocations to that master as `suspect`. Keep all established attachments alive. Record occupancy, pending opens, exact version/stage, and bounded evidence; do not label the remote limit as known.
2. Permit one controlled new-master attempt per route. Requeue only the not-started attachment once its prior passenger is reaped. A failure after remote execution may have begun is an unknown outcome and requires identity reconciliation before retry.
3. If the new master accepts the attachment, keep the old master draining. This proves a usable alternative connection, not the cause of the old refusal. Future work uses accepting masters. Do not issue `-O exit`, unlink its live socket, or kill its PID while any live or uncertain lease remains.
4. If the new master also rejects or fails its prerequisite, stop expansion and enter a route-level circuit breaker with a concrete error. Existing attachments remain. No loop of one new master per failed pane.
5. Retire a drained master only after the owner proves zero active/pending/uncertain leases and zero attached channels. Use exact owned process/socket identity. Unknown masters inherited from earlier releases are left alone.

Use one simultaneous new-master authentication per host initially so a route can have only one unresolved expansion attempt. Derive the finite process-wide opening budget from the section 12.3 policy register and P5 feedback tests, with jittered backoff and admission slowdown on service rejection. These paced-start policies do not cap established sessions. Existing pane keepalive tolerance remains its own policy. Do not lower it to match control freshness.

On app restart, do not adopt or kill old unknown masters. Use a new owner generation and let existing legacy ownership/idle persistence settle. Migration and rollback never mass-reconnect a live fleet. T14 must prove that saturating and retiring one test master leaves another master's pane PIDs and tmux identities unchanged.

## 16. Migration and removal map

### 16.1 Audited call-site ownership

All paths below are under `macos/Sources/HolyGhostty/`. Locations are at the source pin; symbols are the durable anchors. The 17 calls below are a starting inventory, not a license to ignore indirect shell/bridge/hook activity.

| Existing site | Count | Replacement / invariant retained |
|---|---:|---|
| `Remote/HolyRemoteTmuxDiscoveryService.swift:410` | 1 | Link census, socket coverage, separate rich inspection, Hosts progress. |
| `AgentState/HolyTmuxAgentStateMonitor.swift:398` | 1 | Link state snapshots plus the host journal duties currently nested in `commandPlan`. |
| `Supervisor/HolySessionSupervisor.swift:1416` | 1 | Shared exact liveness evidence; unavailable stays unknown. |
| `Git/HolyGitClient.swift:83` | 1 | `git.snapshot`, preserve host-local path and repository identity. |
| `Tmux/HolyTmuxLifecycleService.swift:477` | 1 | Typed verified probe/kill with stronger incarnation check. |
| `Tmux/HolyTmuxCommandBuilder.swift:262,612` | 2 | Interactive attach remains in pane transport; model-label cleanup moves to typed metadata. Inspect embedded create/bootstrap/mirror behavior before separating attach. |
| `Tmux/HolyTmuxSessionMetadata.swift:443` | 1 | Exact ID resolution, versioned field CAS, conflict handling. |
| `Inbox/HolyGitHubInboxSource.swift:229` | 1 | Remote repository-origin resolution. The current call is not a generic remote inbox daemon. |
| `Board/HolyMannaBoardWorker.swift:83,198` | 2 | Remote cwd and runtime executable preflight. |
| `Board/HolyMannaBoardClient.swift:263,279` | 2 | Canonical state/estate and approved actions, with and without per-request claimant proof. |
| `Workspace/HolyWorkspaceStore.swift:5192,5262` | 2 | Explicit detach scope and title writer; no hidden broad detach during cleanup. |
| `Remote/HolyRemoteAgentStateBridgeService.swift:222` | 1 | Probe and explicit install/remove transaction; preserve rollback and foreign hooks. |
| `Archive/HolyArchiveRemoteQuery.swift:358` | 1 | Read-only remote Archive adapter, paging, payload bounds, provenance. |
| **Total** | **17** | **16 control call sites and 1 interactive call site, across 13 files.** |

Additional dependencies include `HolyHostStateMirror`, `HolyRestoreProcessRunner`, `HolyConvergePlanner`, launch/restore preflight, metadata lifecycle, and independent provider hooks. Search the entire production source for process execution, SSH strings, injected managers, and nested mirror calls at every migration gate. Add a test that new control consumers cannot construct SSH commands outside the central transport adapter.

### 16.2 Delivery phases

Each phase has one authoritative implementation for each migrated consumer. A testing comparison can observe fixtures or isolated hosts, but production must not run dual journal writers or auto-fallback to legacy SSH when the link fails. Reverting a phase is an explicit version/configuration rollback, not an alternate runtime path.

Early exits require focused executed proof of every safety invariant the phase introduces. Section 17 distinguishes short executable cases from final certification: `-E` is the focused early variant and `-S` is the sustained/full-scale variant. P1-P3 do not wait for marathon repetition or installed-fleet certification. They still cannot close with failed cleanup, cancellation, identity, journal, framing, coverage, or resource-accounting tests. The current false-empty repair `mn-92f3fc` is a separate item outside this phase chain.

| Phase | Work | Exit gate |
|---|---|---|
| P0: implement wire/bootstrap boundaries | Build bounded framing/bootstrap primitives and the atomic streamed-snapshot contract with executable fixtures. Record only their policies and actual fixture runtime. No historical leak investigation, pane seam or whole-program operation inventory. | Focused T4/T6/T9 boundary cases and cheap large-inventory assembly execute on production primitives; truncated/malformed/old-generation input cannot commit a snapshot. No user session is touched. This is the first code increment, not installed acceptance. |
| P1: owned link and read-only Hosts | Add owned SSH process lifecycle, helper collection, lossless tmux codec, handshake, state machine and UI freshness using P0 primitives. Only remote Hosts switches authority initially; local execution stays in place. | T1 replacement cleanup, T2-E, T3-E, T4-T6, relevant T9 and T10 pass. Validate bootstrap/codec and required transport policies before enabling the consumer. Zero per-RPC SSH opens and balanced accounting. No write/creation capability enabled; T2-S/T3-S remain P7 work. |
| P2: monitor and journal | Move remote register observation, retain producer journal hooks, separate journal worker, adapt attention without altering its semantics. | T8, T10, T11 pass with two viewers and journal lock contention. No extra SSH poll channels. |
| P3: Sync and supervisor | Use shared coverage and incarnation-aware liveness; preserve provenance and recovery policy, including the separately repaired false-empty invariant. | Focused T4/T5 and applicable T7 identity cases; complete and partial Sync receipts; `mn-b6f422` still requires field acceptance. |
| P4: typed writes and remaining consumers | Migrate metadata, create/restore, verified kill, Board/worker preflight, git/repo, bridge transactions and Archive in separate tested increments. Split create from attach. Build each operation's machinery when its consumer needs it. | Applicable T7 through T11 and T16 per increment; all migrated operations classified; lost-reply and token-isolation tests pass. Any necessary persistence migration separately approved. |
| P5: pane pool | First prove the pane launch-status seam on supported clients. Then build ledger, opening feedback, paced masters, safe retry and drain; remove the fixed total surface cap after safe admission replaces it. | Pane-seam feasibility gates this phase only. T13-E, T14 and relevant T15 accounting on supported OpenSSH versions and isolated channel limits. Existing pane renderer behavior unchanged. T13-S's 1,000 real attachments remain unaccepted until P7. |
| P6: deletion and local contract verification | After P4, remove only superseded control paths whose callers migrated and verify retained local behavior against shared semantic contracts. A local-helper migration is optional with recorded simplification evidence. This branch is independent of P5; pane-wrapper removal belongs to P5. | Relevant executed regression suites and source ownership scan. No wrapper, journal or identity behavior lost; no mandatory local runtime rewrite. |
| P7: installed two-host acceptance | Real control traffic, sleep/wake and route interruption; long stress, large fleet and sustained soak; report all denominators. | T2-S, T3-S, T12, T13-S and T14-T18 plus outstanding field checks; account for earlier deterministic receipts on the certified build. Only here can final installed acceptance be claimed. |

P1 through P4 may land without P5, and P5/P6 branch after P4. Do not claim the 1,000-attached-pane requirement complete until P7's T13-S real surface test passes. A phase may land after its focused gate without claiming final installed acceptance. Control-channel cleanup and pane scaling solve different problems and have separate rollback units.

P1 and P2 together form the first useful end-to-end milestone: remote Hosts plus real agent-state/journal behavior survive interruption and reconnect with preserved sessions and resource accounting. Keep the two work items and small commits; do not turn the milestone into one oversized atomic change. P0 is implementation of the boundaries this milestone uses, not another planning/review gate.

### 16.3 Removal rules

- Remove per-request control SSH and its wrapper lock/slot/diagnostic files only when their final consumer is migrated. Keep destination validation, safe argv construction, private filesystem ownership, and actionable diagnostics in their new owners.
- Replace fixed control/discovery admission with helper work scheduling. Do not delete concurrency protection or lifecycle reservations without the successor mechanism already tested.
- Remove per-session SSH inspections, not per-session identity checks or necessary rich metadata. No single whole-fleet timeout may turn partial work into empty success.
- Keep pane wrappers and admission until the pane pool is accepted. Preserve terminal cleanup and exact attach semantics even when their implementation changes.
- Do not remove producer-host journal writes solely because viewer helpers can sync. Detached producers must retain their durable state path.
- Rollback retains database readability and existing tmux registers. Old helpers may coexist while connections drain. Never clear caches by deleting live tmux objects, wiping journals, restarting sshd, or resetting the user's network.

## 17. Validation and release acceptance

### 17.1 Safe test environment

Implementation and isolated tests are authorized by section 18.2. Use owned subprocess/byte-stream fixtures for boundary tests; SSH/tmux integration uses an isolated test service or authorized lab host with its own sshd port, known-hosts file, keys, tmux sockets, home, journal and app databases. Fixtures and receipts go under repository `.dev/`, never into the production `holy` socket or the real user's journal. Do not change the Studio's sshd configuration, kill existing masters, reboot it, or create a thousand real agents as a test.

Live app-hosted tests, installs, route changes, sleep/wake, and large surface creation require the repository's coordinated execution window. Destructive fault injection is confined to test-owned PIDs, sockets, and databases. Capture the ownership manifest before injecting faults. The current design review authorizes none of those production actions.

### 17.2 Acceptance matrix

These remain 18 test families. T2, T3 and T13 have separate early (`-E`) and certification (`-S`) variants; listing the family at an early gate does not require its certification workload. Run focused safety cases as soon as the relevant production path exists. The early large-inventory fixture uses synthetic rows through the real parser, cache and scheduler and is explicitly not a claim of real SSH/tmux scale. Long repetition, full physical fleets and the installed soak belong to P7.

| ID | Test and stimulus | Required receipt / pass condition |
|---|---|---|
| T1 | Exercise replacement-path cancellation at pre-channel, post-channel, remote-running and child-exited/pipe-held boundaries, including escalation for owned transient jobs. Historical-leak reproduction is excluded by Erik's instruction. | Record process trees, client channel states, lab server allocation/release where exercised, and FD counts. New path leaves zero test-owned transient descendants or unreaped children after cleanup, and no retained channel count slope. No user tmux object changes. Do not claim the original cause was proved. |
| T2-E | P1: short repeated request/collection sequences on a small real isolated SSH/tmux fixture, plus a generated 1,000-session/4,000-pane inventory through production framing, snapshot assembly and scheduling. Vary encoded bytes independently of row count across the withdrawn cache threshold. Exercise each terminal request state and queue/credit boundary. | One control connection/session per helper lifetime, zero per-RPC SSH opens, exact request/child accounting and idle descriptors restored after cleanup. Generated inventory preserves every identity with complete valid coverage; operation counts and retained bytes are reported. Label synthetic rows separately; no 100,000-cycle or real large-fleet requirement at P1. |
| T2-S | P7: 100,000 core collection/request cycles with no link faults, separately at 1, 100, and 1,000 real sessions. | The same conservation and zero-per-RPC-open invariants hold for the sustained run, with no retained-resource trend at a fixed fleet. Counters agree with independent lab server logs; record actual cycles, wall time and any accelerated cadence. |
| T3-E | P1: deterministic cases for test-helper/control-client death, interrupted transport, wake/suspended-work handling, and route-generation change. Exercise each transition with owned processes and controllable clocks/network adapters. | One reconnect attempt at a time, old responses fenced, complete resnapshot before authority returns, no duplicate writes, unchanged surviving tmux/pane identities, and recovery within the validated policy register. These tests do not require live laptop sleep or a 100-cycle repetition run. |
| T3-S | P7: repeat the recovery scenarios over 100 cycles on the declared two-host route, including actual client sleep/wake and authorized route interruption. | T3-E invariants hold on the installed build. Record usable-path-to-fresh-state distributions against the recovery target selected before certification; no deadline is silently relaxed after a failure. |
| T4 | Truncate snapshots at every frame; reject wrong counts/digests/coverage and old generations; restart helper and tmux server with reused IDs. If deltas are enabled, also drop/duplicate/reorder them. | Resync or partial state, never mixed epochs or false removals. Counts/digests/coverage validated before commit. |
| T5 | Default and `holy` sockets, explicit socket, duplicate names, rename during census, inaccessible/missing socket, list exit 1, malformed output. | Healthy namespaces remain visible; unknown scopes cannot archive or kill. Exact identities do not cross sockets. |
| T6 | Missing Python/tmux, unsupported version, wrong helper digest, noisy shell stdout, changed host key, wrong user, failed auth. | Precise blocked/capability failure with no fallback, no installation, no speculative retry storm, existing terminals preserved. |
| T7 | Lose replies before/after create, metadata write, kill, and Board action; retry same ID with same/different payload; recreate same session name. | No duplicate harness/session; no replacement killed; deterministic conflict or outcome unknown; original intent remains recoverable. |
| T8 | Two helpers/viewers plus an independent hook writer; concurrent title/seen/register edits; delayed older values and equal-stamp conflicts. | Existing merge rules hold; no lost prompt/finish/identity; unanswered attention never clears; actor-local locking is not mistaken for cross-client ordering. |
| T9 | Shell metacharacters, tmux formats, quotes, TAB/LF/unit separator, long Unicode, malformed JSON, huge/deep frames, route/socket substitution. | No command execution from data, no wrong-host/socket action, bounded parsing, exact round-trip of supported text, fail-closed malformed evidence. |
| T10 | Hung git, blocked SQLite, child ignores TERM, descendant keeps stdout open, worker reads stdin, slow reader and saturated output. | Protocol loop responsive, correct cancellation class, helper-owned read cleanup/reap, bounded memory, core health independent, overflow forces resync. |
| T11 | Journal DB locked/read-only/unavailable, viewer disconnect, clear/re-attach, producer keeps running, journal restore after test server loss. | No session killed for journal failure; durable-state lag visible; host authority and missing-only restore preserved; real saved events survive. |
| T12 | P7: 1,000 real sessions with 4,000 panes total for inventory/attention; 100 distinct repositories; two simultaneous viewers; concurrent 16 MiB Archive pages and Board requests. | Complete core membership and zero core failures on a healthy fixture. Preserve the existing 2 s freshness objective, evaluated as state-to-UI p95 over >= 10,000 changes; report p99 and full-snapshot latency against the targets selected before certification. Record retained/peak bytes, CPU, wall time, row counts, coverage and both viewers' overhead. No unsupported absolute RSS or total snapshot ceiling; use the section 12.3 policy register and prove no retained per-cycle growth at fixed load. |
| T13-E | P5: real lightweight attachments sufficient to cross accepting/full/rejected/draining master boundaries under isolated MaxSessions 1 and 10, including concurrent reservations and repeated release. | Exact lease/channel accounting; no fixed total-pane admission ceiling, dropped batch row, blind create retry, or uncontrolled authentication burst. Preserve input/resize/signals/exit and existing attachments. This proves pool behavior, not 1,000 actual attachments. |
| T13-S | P7: one user batch opens **1,000 actual lightweight remote terminal attachments**, separately from T12 inventory; isolated server MaxSessions 1, 10, and 110. | 1,000/1,000 attached or a named resource failure means test fails, not partial pass. No manual Retry, fixed total-pane ceiling, dropped row, or uncontrolled handshake burst. Measure warm/cold first-attach and full-batch completion, renderer memory, FD/PTY usage and master distribution against the workload/hardware targets recorded before certification. |
| T14 | Reject new channels on one busy test pane master; force one fresh-master rejection; close some attachments and drain. | Established panes on all masters keep working; one trial master at a time; fresh rejection stops expansion; active masters never closed for recovery; all idle resources eventually released. |
| T15 | Compare app counters with sshd logs and supported `-O channels` output; intentionally hide a reply or leak a test FD. | Diagnostics show mismatch and unknown ownership. No claim that lsof alone counts server sessions. Counts distinguish attempts, accepted sessions, live channels, reaped processes, and failed cleanup. |
| T16 | Run each migrated remote consumer and retained local implementation against the applicable shared semantics, with existing failure/confirmation fixtures. Local execution need not use the helper. | Board uses canonical CLI and isolated identity; Archive remains read-only; bridge preserves foreign configuration; worker preflight matches execution; legacy control SSH construction is rejected for migrated remote callers by a source check. |
| T17 | Fail each stage independently while a terminal continues output. | UI retains last-known rows and age, reports component/stage, allows existing terminal use, blocks unsafe reconciliation, and does not fabricate an empty host. Logs contain no tokens or transcript bodies. |
| T18 | Seven-day two-host soak after deterministic tests, including idle, active fleet, disconnects and >= 10,000 cancellations. | Zero unexpected user-visible channel-open failures; injected failures counted separately and recovered as specified. No resource-growth trend after steady state, no stranded requests, no session loss. Preserve counts and distributions, not only “no errors in log.” |

Test workloads have named reasons: T2-S's 100,000 cycles amplify retained-resource accumulation that short lifecycle cases may miss; 1/100/1,000 sessions cover tiny, current-scale and requested-scale fleets. T3-S's 100 repetitions exercise recovery repeatedly rather than certify one lucky reconnect. T12's 4,000 panes exercise multiple panes per session, 100 repositories exercise independent enrichment keys, and two viewers exercise concurrency and duplicated load; these are certification fixtures, not product caps. At least 10,000 state changes provides repeated tail observations for p95/p99 reporting. The 16 MiB Archive page is the existing adapter's payload boundary. T13's 1/10/110 channel limits exercise tight allocation, the stock-policy case and the incident configuration without changing production sshd. The seven-day T18 soak covers a workweek's idle/active cycles; its cancellation count exercises repeated cleanup. None of these counts proves that future failure is impossible.

Before P7 runs, publish a certification target card with the source/build/helper pin, declared hardware, current-path baseline where comparable, rationale for every additional latency/RSS/CPU target, and the exact workload/measurement method. Derive it from P0 and focused implementation measurements, and review it before starting the final run. Retained-resource conservation, complete membership, no session loss and the requested 1,000 actual attachments remain binding without an invented absolute memory number. The previous 5 s snapshot/p99, 3/8 s first-attach and 180 s batch targets are withdrawn pending justified targets; the inherited freshness objective remains stated above.

If an actual resource limit prevents 1,000 real attachments, name the resource and preserve the failure receipt; leave that requirement unaccepted. A configured policy threshold is reported as such, not disguised as physical exhaustion. Do not substitute simulated rows for terminal surfaces, silently lower the workload, or treat unknown/incomplete evidence as empty. A healthy fleet crossing an arbitrary snapshot-byte threshold is an implementation defect, not a passing partial result.

### 17.3 Regression suites and canonical checks

Preserve/extend the existing suites that cover transport, admission, monitor, host mirror, Hosts discovery, discovery timeouts, convergence keys/planning/gates, metadata lifecycle, tmux lifecycle/identity, detached restore, Board actions, bridge transactions, and Archive federation. Relevant current files include:

- `macos/Tests/HolyGhostty/HolySSHTransportManagerTests.swift`, `HolySSHAdmissionControllerTests.swift`, `HolySSHFailureDiagnosisTests.swift`.
- `macos/Tests/HolyGhostty/AgentState/HolyTmuxAgentStateMonitorTests.swift`, `HolyHostStateMirrorTests.swift`.
- `macos/Tests/HolyGhostty/HolyHostsDiscoveryTests.swift`, `HolyRemoteTmuxDiscoveryTimeoutTests.swift`, `HolyConvergePlannerTests.swift`, `HolyConvergeKeyTests.swift`.
- `macos/Tests/HolyGhostty/HolyTmuxLifecycleServiceTests.swift`, `HolyTmuxLifecycleIdentityTests.swift`, `HolyTmuxSessionMetadataSyncTests.swift`, `HolySessionMetadataLifecycleTests.swift`, `HolyRestoreDetachedCreateTests.swift`, `HolyWorkspaceClearLifecycleTests.swift`.

New protocol/helper tests must exercise production parsers and adapters using arbitrary read fragmentation and real isolated subprocesses. Synthetic parser tests are necessary but do not prove SSH cleanup or PTY correctness. Execute the Python compatibility suite with the minimum supported runtime and each installed runtime; do not validate 3.9 compatibility using only a newer interpreter.

Repository build authorities are `build.zig`, `macos/Ghostty.xcodeproj`, `scripts/build-holy-ghostty-core.sh`, `.github/workflows/build-holy-macos.yml`, and `.github/workflows/holy-build-contract.yml`. The focused build-contract command is `scripts/test-holy-ghostty-build-contract.sh`; SwiftLint configuration is in `.swiftlint.yml` and `macos/.swiftlint.yml`. Use the repository's current coordinated macOS test scheme and explicit suite selection, with DerivedData/results under root `.dev/`. Record `xcrun xcresulttool get test-results summary --path <result-bundle>` counts. Build-for-testing with zero executed tests is not an executed pass. Do not launch GUI tests merely to complete a documentation review.

### 17.4 Instrumentation and evidence format

Expose per route/generation: transport connects/disconnects and reasons; accepted/rejected SSH session opens; requests queued, dispatched, completed, canceled-before-start, failed, unknown; child spawn/reap totals; active workers; cleanup failures; frame/byte counts; queue depth/high-water marks; component last-success/lag; snapshot coverage; deltas/resyncs; journal lag; pane reservations, active channels, draining masters, and handshake attempts. Metrics must satisfy conservation equations, for example accepted requests equal terminal outcomes plus currently outstanding requests.

Receipt bundles record source/build/helper digest, both machines' OS/OpenSSH/tmux/Python paths and versions, effective lab SSH policy, test namespace ownership, scenario, count of real sessions/panes/viewers, start/end timestamps, fault injections, expected/observed outcomes, process/channel/FD baselines and final values, timing distributions, memory/CPU, and raw bounded logs. Redact secrets and private transcript bodies. Root-cause claims must link to the distinguishing measurement.

`mn-b6f422` and `mn-ffc2a4` were still open when inspected in this review. Keep them open until their own installed inventory and Restore All acceptance occurs. Their measurements supplement this program's tests; they do not establish the new link is correct before it exists.

## 18. Review completion, approval boundary, and handoff

This review checked current source at the pinned commit, the original handoff and historical receipts, live local tool versions/config text, and primary OpenSSH/tmux contracts. It corrected the evidence claims, answered all six reviewer questions, identified load-bearing behavior in the proposed deletions, and supplied implementation phases and a falsifiable acceptance matrix.

This review did **not** reconnect to the MacBook, reproduce the cleared jam, inspect historical server session allocation, run fault injection, launch/install Holy, run application tests, alter sshd/Tailscale, or terminate any SSH/tmux session. The precise incident leak mechanism remains unproven. The link and pool remain unimplemented.

**Current direction:** section 18.2 supersedes the former pending-approval and old-leak reproduction gates. Update and seal the build orders to this revision, record the explicit go in `mn-cdfbf4`, and begin P0 implementation. Preserve replacement-path safety tests and isolated execution. The separate false-empty repair `mn-92f3fc` remains independent of this track.

### 18.1 Independent review and R2 disposition

Review provenance: Erik supplied an independent review of the expanded specification and the implementation plan in this conversation, followed by a review of the author's response. The external reviewer is not named in the supplied text; record that attribution honestly rather than inventing an identity or signature. The reviewed artifacts were specification commit `b053427da` and work-order commit `52eabfde5`. `mn-8bb8f7` remains the original-proposal audit and authorship record, not an independent review of the expanded document it produced.

| Finding from the supplied review | R2 disposition | Remaining proof |
|---|---|---|
| Unmeasured numbers became hard acceptance requirements | Section 12.3 separates four policy groups, requires a reason/derivation for every bound, withdraws unsupported memory ceilings and requires a measured policy register | P0/focused implementation receipts select and validate actual policy values; the reviewer checks this correction |
| Early gates carry final-certification weight | Sections 16.2/17 separate T2-E/T3-E/T13-E from sustained/full-scale variants; safety cases and a cheap large-inventory fixture remain early | Executed focused tests during each phase; final workloads only at P7 |
| The current false-empty risk waits behind redesign gates | Separate item `mn-92f3fc` is filed under the release track with no Host Link blocker | A separate implementation go, focused current-code fix and real executed regression receipts |
| Approval asks for review work already performed | G0 must record this supplied review and require a focused check of the corrections, followed by Erik's explicit ratification/go | Reviewer delta receipt and human authorization remain pending |
| Spec and work-order references can diverge | Refresh the parent plus all nine actionable records to the new specification commit/digest and re-seal the canonical handoffs | Verify pins, bindings, unchanged blockers and no early certification requirement |

One clarification to the review's wording is retained explicitly: incomplete evidence can follow transport loss, cancellation, invalid output or identity change as well as actual resource failure. Every case needs its own reason and must withhold absence authority. It is not correct to reserve incomplete state only for resource exhaustion.

R2 was a document correction, not implementation, ratification, a new independent approval, or an executed-test receipt. Its pending-approval status is historical and superseded by section 18.2.

### 18.2 R3 scope and explicit implementation authorization

Erik's instruction on 2026-10-19 (America/Chicago): "I do not need to investigate the leak; I'd like to wrap this up, can we update the build orders as needed and begin building".

This authorizes the pruning and implementation now. No historical-leak reproduction or additional review/sign-off cycle is a prerequisite. The supplied external review checked R2 (`e04fee411`) and recommended the pruning; the author's response retained bounded inventory streaming, proportional operational policy and small P1/P2 increments. This is an accurate record of those supplied reviews and Erik's decision, not a claim that an independent reviewer signed the new R3 bytes.

- Start with one owned persistent control link; ownership/accounting remain mandatory and additional persistent purposes need measured need and an explicit recorded design change.
- P0 now builds the wire/bootstrap boundaries. Replacement cleanup tests remain in P1; the historical leak mechanism remains unproven and out of scope.
- Pane launch-status feasibility belongs to P5. Local-helper execution is optional. P4 proceeds consumer by consumer.
- P1/P2 share one useful acceptance milestone while retaining small separately verified work items. Complete bounded inventories are required initially; deltas and general bulk-transfer machinery are incremental.
- Policy documentation applies to safety, resource use, responsiveness and recovery, not every constant. Implement and verify each policy with the capability that needs it.
- Record this authority in G0 and refresh all implementation records to the committed R3 specification before dispatch. No further human confirmation is needed for this authorized implementation. Live-session protection, coordinated app execution, no pushes/installs/network changes, and separate approval of uncertain schema changes remain in force.

**Optional backlog:** control-mode invalidations, a shared host daemon to deduplicate multiple viewers, compiled helper distribution, and advanced pool tuning. None is needed to start or accept the specified control-link design, and none is implied authorization for extra architecture.

**TL;DR (12th grade):** Erik has authorized the build without investigating the old leak. Start with owned control transport and complete inventory, then live agent status and its journal. Keep terminal sessions protected, test the replacement's cleanup, and add later features only when their consumers need them. Implementation may begin; installed acceptance still needs real evidence.
