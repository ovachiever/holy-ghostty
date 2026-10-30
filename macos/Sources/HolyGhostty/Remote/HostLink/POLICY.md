# Host Link policies and wire contract (P1/P2)

Remote Hosts and remote register monitoring share one owned foreground SSH
process per route and application instance. The helper executes verified bundled
source in memory, under the authenticated SSH user, with Python 3.9+ and the
existing tmux installation. No install or shell RPC is required. P0-P4 now cover remote inventory, monitoring, journal, Sync and the typed
operations listed below. Local execution stays local. Interactive panes retain
the existing transport until P5, with P4 making their command attach-only.

## Policies and reasons

These values bound work and parsing, not how many sessions Holy may know about.
The measured P1 fixture and its limits are recorded in the P1 handoff. Full fleet
certification remains P7. Swift policies live in `HolyHostLinkPolicy`; Python
policies are named constants in `holy_host_agent.py` and negotiated in hello.

| Policy | Reason and owner | Evidence / behavior |
|---|---|---|
| 65,536 bytes per frame, excluding LF | Bounds an untrusted JSON allocation; four 16 KiB I/O quanta allow control messages to progress between inventory parts | Both decoders reject before growing past the bound. Large rows use ordered base64 parts; no total row or snapshot cap. The generated 1,000-session test retains over 64 MiB completely. |
| JSON depth 3; minimum negotiated frame 4,096 bytes | The deepest current schema is envelope, rows/coverage array, flat object. The minimum frame accommodates control envelopes and a row part without a second protocol for tiny frames | Duplicate keys, invalid Unicode, non-finite numbers and deeper structures fail closed. Adding a schema requires reviewing this bound. |
| Bootstrap source length equals bundled bytes | App already knows the exact source size and digest; no speculative source-size constant | Loader checks length before allocation and SHA-256 before execution. Header bound derives from its grammar: `HL1 `, 20 digits, space, 64 hex characters, LF. |
| 16,384-byte I/O quantum; 4,096-byte diagnostic prefix | Keep per-turn copying and diagnostic retention independent of fleet size and noisy stderr | Both child pipes continue draining after diagnostic retention fills. Saturated output does not block input/cancellation. Diagnostics never include request bodies. |
| One active inventory, no waiting RPC queue; one producer per requested socket | Hosts and monitoring coalesce route demand; a consumer joining an in-flight read waits and adds missing scope/journal capability on the same connection. Socket isolation prevents a hung namespace from hiding a healthy one | Busy RPC gets `overloaded`. Existing automatic scope is default plus holy; explicit configuration selects one socket. The shared registry unions current consumers' explicit scopes. Worker count follows those configured sockets, not session count; scope arguments remain frame-bounded. |
| One queued part per socket, at most half a frame of raw row bytes per part | Bounds queued output; retains at most one currently encoded row per producer | Slow-reader, overload and cancellation test runs the production scheduler. Eight control-frame slots cover welcome, three accepted requests, snapshot begin, terminal cancellation, cancellation acknowledgement and heartbeat; overflow retires the link. |
| App output bound: source bytes plus four frames | Source must precede hello; thereafter control work is small and bounded | Send rejects overflow. The helper reads at most one frame per loop; bootstrap-buffered bytes stay on the same nonblocking stream. No daemon reader survives shutdown. |
| 5 s SSH connect; 30 s default collection idle budget | Retain the existing control connect and Hosts per-read budget. Neither is a whole-fleet completion deadline | Output progress resets the local read budget; queue backpressure does not consume it. Cancellation and the connection lease still apply. |
| 1 s heartbeat, 10 s peer/output silence | Detect a dead owner independently of any slow RPC while tolerating multiple delayed heartbeat turns | Live fixtures complete ordinary reads well below one heartbeat. Slow-reader cancellation, client death and fresh-generation recovery execute. These are adjustable liveness policies, not claims of measured production latency. |
| 0.25 s TERM grace, 1 s reap wait; bounded worker join adds 0.25 s scheduling allowance | Only owned transient CLI children are eligible for escalation; preserve ownership through reap | TERM-ignoring inherited-pipe descendant test proves group cleanup. Graceful helper shutdown must exit 0. The client force-retires an unresponsive owned foreground process; no pane-master API is reachable. |
| Reconnect base 1 s, maximum 30 s, jitter 0.8–1.2; reset after 10 s stable | One retry per route, paced to avoid synchronized authentication bursts; sustained health resets the backoff | Deterministic recovery tests shorten retry timing explicitly. Authentication, host-key, dependency and protocol incompatibility block automatic retries. Explicit refresh may retry a blocked route. |
| Decimal generation/request counters, at most 20 digits | Matches the unsigned 64-bit wire identity domain and rejects unbounded numeric parsing | Monotonic request IDs replace an ever-growing tombstone set. Connection UUID plus generation fences old responses. |
| SSH destination grammar, 512-byte existing bound | Preserve the existing remote destination contract; prohibit option injection | Direct argv, fixed remote loader, no request-derived shell code. User SSH routing, key selection and host-key verification remain active. Multiplexing and agent/X11/port forwarding are disabled for this owner. |

Timeouts are reported as policies (`read_timed_out`, `peer_silent`), never as
physical exhaustion. Missing/inaccessible tmux sockets are unavailable, never
successful empty inventories. Actual OS allocation failures retain their named
exception/errno. No fleet becomes partial merely because it crosses a chosen
snapshot-byte threshold.

## Owned lifecycle and identity

The route registry and each connection actor hold their slots through retirement.
Refreshes coalesce; deleting/editing a route, explicit wake invalidation, and
transport loss revoke freshness. A replacement cannot publish authority before a
new handshake and full valid observation. Last rows stay visible with their last
observation time and a failure/stale label. Route revisions apply on the next
refresh; SSH configuration is re-read on connection creation, not watched live.

Each socket collection makes three fixed `tmux -N -L <scope> list-panes` calls:
identity census, core rows, identity census. `-N` prohibits starting a server.
The helper decodes tmux's `q:` bytes without a shell. A session identity includes
socket, server epoch, tmux session ID and creation time. The epoch includes boot
UUID, server PID/start time and socket inode/device/ctime/owner. Socket ownership
must match the SSH user. Renames or membership/epoch changes during observation
make coverage partial. Runtime hints do not manufacture Holy provenance.

Transient workers inherit `/dev/null` stdin and own separate process groups.
TERM/KILL never targets a tmux server or terminal pane. On Darwin, signaling a
zombie-only group can return EPERM. Cleanup reaps its own child, then uses only
signal 0 to verify the group disappeared; any remaining group fails closed. No
destructive signal is sent after reap, when PID reuse becomes possible.

## Initial inventory wire contract

All frames are JSON objects plus LF, with `v: 1`, `kind`, `connection_id` and
decimal-string `generation`. Hello verifies source digest, limits, capabilities,
runtime paths, authenticated UID and boot identity. The initial operations are `inventory.read`,
`cancel`, `heartbeat` and `shutdown`; P4 typed operations are listed below. Monitoring enables the
journal with `args.journal_timeout_ms` taken from the app database policy.
Welcome additionally requires `registers.v1` and `journal.v1`; heartbeat and
snapshot end carry independent journal status. Control stdout contains no
login noise. Unexpected protocol data blocks the owner.

- `snapshot_begin`: request/snapshot ID, `component: inventory`,
  `schema: inventory.v1`, monotonic start time and unique requested scopes.
- `snapshot_chunk`: same IDs, consecutive index from zero, nonempty flat rows.
- `snapshot_row_part`: same consecutive index, consecutive part index from zero,
  base64 bytes and Boolean `final`. Parts form one strict JSON row. Other rows
  cannot interleave into an unfinished row; heartbeats can.
- `snapshot_end`: finish time, exact chunk/row counts, SHA-256 of all chunk/part
  frames including LF, and one coverage record for every requested scope.
  Complete coverage requires an epoch; incomplete coverage requires a reason.

The assembler validates the whole transaction before publication. Duplicate
identities, mixed epochs, malformed parts/counts/digests or old generations
cannot commit. A presentation cache replaces complete scopes and merges partial
ones, retaining unknown rows. That cache is never absence authority.
`permitsAbsence` additionally requires current complete coverage. P1 does not
feed the new snapshots into reconciliation or rich-metadata completion stamps.

## P2 register and journal contract

The complete core rows include the existing latest, finish, prompt, harness
identity, seen, and watcher registers, plus pane liveness/output evidence. The
same `HolyAgentStateParser` consumes local legacy rows and lossless remote
fields. No remote whole-output, line-count, or fleet-size ceiling is inherited
from the legacy delimiter parser. Each register retains its existing v1 field
validation and 512-byte envelope / 96-byte seen-state contract. Missing required
remote fields fail closed. No delta/event-replay machinery is introduced.

| P2 policy | Reason and owner | Behavior |
|---|---|---|
| 750 ms remote cadence, 1.2 s collector idle budget, 2 s freshness objective | Existing `HolyTmuxAgentStateEndpoint` contract | Reads never overlap per endpoint. Shared route demand coalesces and reuses a recent snapshot; SQLite work cannot delay collection. P7 still owns fleet latency certification. |
| 5,000 ms SQLite busy timeout | `HolyDatabaseSchema.busyTimeoutMilliseconds`, passed to the helper, not copied as an independent production default | One journal thread owns its connections, uses `BEGIN IMMEDIATE`, and closes every connection. Existing tables avoid a redundant DDL lock before the real transaction. |
| One journal worker; one pending **or failed retained** snapshot per socket, plus one active batch | Bound history by current fleet rather than poll count | Merge each of the five independent registers by producer timestamp. Failed values survive into the next attempt. Departing unsaved identities increment a visible `unsaved_departed` count rather than silently becoming healthy. |
| Shutdown grace adds the active journal's SQLite busy timeout | Python's SQLite lock wait is the only uncancelable region of journal shutdown | Stop prevents additional DB/child work, joins the worker, and closes connections. The parent allows this named wait before retiring its owned helper. Real locked-DB shutdown must exit 0, with no Python abort. |
| Journal issue after 2 s pending, or immediately on error | Reuses the existing observation freshness objective as the UI lag threshold | Journal lag/error is separate from core success. Hosts shows both; a journal failure never authorizes absence or kills a session. |

`holy_host_journal.py` is the single implementation used by the helper and
`HolyHostStateMirror`'s independent producer/launch/local-monitor entry point.
Its existing CLI arguments, five-register table schema, default host database,
`HOLY_HOST_STATE_DATABASE` override, per-pane database option, and durable key
(socket path, session name, pane position, option) are preserved. Hook generation
7 embeds this shared source; the register wire version remains v1. Producer
hooks still persist while every viewer is disconnected.

The journal never overwrites a newer saved event. Equal-stamp envelope
disagreements remain explicit errors. Seen-state ties follow the existing
canonical-wire comparison, including unread tombstones. Malformed/unsupported
registers remain live diagnostic evidence and cannot poison saved values. A
missing-register restore validates the captured server incarnation and member,
then uses one tmux conditional command queue to test identity and absence before
writing. A racing nonempty live register wins. Saved journal keys deliberately
survive a server restart; only freshly observed replacement identities can be
restore targets.

Journal accounting is `staged = completed + failed + coalesced + pending_scopes
+ active_workers`. Failed retained snapshots are already counted as failed;
their retained-scope count is reported separately. Core freshness is never
inferred from journal success or a transport heartbeat.

## P3 Sync and supervisor evidence

Remote Sync and startup recovery use `HolyHostLinkEvidence` from the same route
registry as Hosts and monitoring. Authority is per socket, never a merged
presentation cache. Exact bindings persist as an optional field in the existing
launch-spec JSON: socket, server epoch, tmux session ID and creation time. No SQL
migration is introduced. Older records can acquire a binding from unique positive
evidence; an unbound name cannot prove absence. A legacy missing socket requires
complete default and `holy` coverage before resolving a candidate.

A rename preserves an exact binding. Reusing a name, changing server incarnation,
failed/missing socket coverage, malformed identity or a lost link cannot authorize
removal or replacement. A local publication UUID identifies an already validated
observation; it is never taken from the wire. Identity lookup is indexed, and
the registry retains at most one comparison per demanded socket, keyed by the
old/current publication UUIDs. Changed state or publication invalidates that
comparison. Sync checks the current generation, socket membership and
relevant identity metadata again before applying a decision and after awaited
work. Conflicting names/identities fail validation. Proven absence requires a
complete census of the previously bound incarnation. Healthy sockets continue
independently while unavailable scopes retain their rows and named error.

Saved remote rows start without terminal I/O, implicit creation or metadata writes.
They remain visible while shared evidence resolves them. Manual reconnect of a
waiting row requests Sync; it cannot bypass the evidence boundary. A verified
positive match uses the existing attach-only pane path. This phase introduces no
new mutation protocol: the atomic remote write/kill/create boundary, remaining
legacy metadata transport, and pane pooling remain P4/P5 work.

Sync demand is keyed by route and socket scopes rather than ephemeral inferred
host UUIDs. Each sweep releases demand no longer represented by its saved, active
or archived hosts. Removing a saved host releases its route's Sync demand while
other registry consumers retain their ownership.

Core inventory does not stamp `remote_hosts.last_discovered_at` or become rich
metadata completion. The remaining rich reader fences its details with complete
shared observations before and after collection, attaching exact identities only
when those observations agree. Local execution stays local; its existing
census/detail results are accounted per socket in Sync. Legacy census scripts
preserve nonzero tmux failures instead of converting them into successful empty
results. The wider lifecycle predicate repair remains `mn-92f3fc`.

## Tests and primary contracts

## P4 typed read operations (first increment)

`git.snapshot`, `repo.origin`, and `worker.preflight` use the route registry's
owned connection. Identical concurrent reads coalesce; different enrichment
requests serialize while inventory and journal keep their reserved workers.
The helper admits one enrichment worker and retains one queued result part.
Control frames take priority; inventory and enrichment alternate output parts.
Each part retains the existing half-frame raw-byte bound. Results publish only
after ordered parts, byte count, SHA-256 and strict JSON validation succeed.
Directory/executable arguments are data and never become shell syntax.

Origin keeps its existing 10 s operation budget; worker preflight retains 15 s.
Git snapshot now uses the existing Hosts enrichment budget of 30 s rather than
an unbounded wait. Queue/connection time counts before dispatch, and each child
uses the remaining total budget. Read cancellation reaps only owned transient
groups; lookup never launches the resolved provider. The runtime search retains
login PATH, all nvm versions, volta, bun, opencode, pyenv, local, Homebrew and npm
locations. The returned absolute executable remains pinned by the worker launcher.

This increment is not mutation support or P4 completion. Mutation recovery,
remaining consumers and create/attach separation are still required.

From repository root:

```sh
swift test --package-path macos --scratch-path .dev/host-link-swift
/usr/bin/python3 -B -m unittest discover -s macos/Tests/HostLink -p 'test_*.py' -v
python3 -B -m unittest discover -s macos/Tests/HostLink -p 'test_*.py' -v
```

These require tmux, Python and macOS sshd. They create only UUID test sockets and
an isolated loopback sshd with generated keys, private configuration/home and
`MaxSessions 1`. `.dev/host-link-p1/ssh-lab-*/ownership.json` records ownership.
They launch no Holy app and never use production SSH keys or tmux namespaces.
Private fixture keys stay ignored in `.dev` and are excluded from exports.

The source gate owns remote Hosts, removal of monitor/Sync/supervisor SSH probes,
continued independent producer persistence, deferred restore I/O, and separation
from pane masters.

Primary contracts checked: [tmux 3.8 q: codec](https://raw.githubusercontent.com/tmux/tmux/3.8/format.c),
[tmux flags and formats](https://raw.githubusercontent.com/tmux/tmux/3.8/tmux.1),
[OpenSSH options](https://man.openbsd.org/ssh_config),
[CPython buffered shutdown lock](https://raw.githubusercontent.com/python/cpython/v3.9.6/Modules/_io/bufferedio.c),
[XNU process-group signaling](https://raw.githubusercontent.com/apple-oss-distributions/xnu/main/bsd/kern/kern_sig.c).

## P4 metadata mutation increment

Title/note/pin/seen and model-label writers now use typed operations on the same
route. Local execution stays local. An operation holds a demand lease through
its terminal response. Inventory, enrichment and mutation output take turns one
frame at a time after control frames, so a large reply cannot starve core rows.

Original intent and UUID/order are saved in the existing `app_state` table using
its durable writer before dispatch. Credentials are excluded. Only the current
intent per target/kind is retained. Unknown dispatched outcomes must reconcile
against the exact remote target; they never get a new identity and blind replay.
A completed receipt describes that operation, not the present state of a target
which an external writer may have changed later.

One mutation worker per helper and the existing eight-operation control admission
budget bound concurrent work, not session count. The app serializes route order;
queue/connection/reconciliation time consumes the caller's existing budget. The
helper keeps one receipt plus a high-water mark; an evicted old operation cannot
execute again. A new helper requires app-side reconciliation.

A private mode-0700 `~/.holy-host-link` directory holds one mode-0600 lock file.
Cooperating helpers lock a byte range derived from the exact target. The fixed
file avoids accumulating a lock file per departed session. Every tmux write also
checks account, socket/server incarnation and immutable session coordinates,
then compares register versions inside tmux's synchronous conditional command
queue. External writers therefore participate through the actual compare/write
boundary, not a cooperating-process lock. Seen persistence uses the existing host
journal. Failure after dispatch reports unknown, including a failed journal save.

Metadata/model-label child groups contain transient tmux CLIs only. Fixtures
exercise two helpers, an external writer, replay conflicts, lost replies, helper
restart, same-ID server replacement and provider-owned model-label preservation.
Real SSH exercises the durable intent path and verifies the hosted session after
helper retirement. The full suite exposed and now guards two races: a suspended
registry read overwriting an operation lane, and SSH stdin closing before its
host-key/authentication diagnostic could be collected.

## P4 Board and Archive increment

Board state/estate use canonical `agent-do manna state --json` and `estate --json`.
Actions admit only the existing UI vocabulary (claim, done, abandon, promote,
delete, unblock, sync, safe reconcile). A fresh explicit confirmation receives
an action nonce. Durable intent blocks replay of an earlier ambiguous action;
canonical Board state can prove claim/done/release/promote/delete/unblock results.
Sync and safe-reconcile lost replies remain unknown because there is no unique
observable completion predicate. No arbitrary CLI/shell capability is exposed.

Before mutation, the helper reports authenticated UID, host boot identity and
repository device/inode. An opened directory descriptor pins the child cwd through
rename, and each mutation verifies the recorded coordinates. Per-child environment
copies remove inherited Manna/Claude/Codex identities; only a mutation's own child
receives its claimant ID/token. Tokens do not enter persisted intent, argv,
diagnostics or cached receipts. Board's existing 8 MiB stdout/stderr contract and
90 s state / 60 s estate/action budgets remain.

Archive's existing query implementation is now the fixed bundled
`holy_host_archive.py`, executed with an explicit request file on stdin. Its bound
SQL, schema check, mode=ro/query_only, page size (1-500 rows), offsets and 16 MiB
response cap remain. The helper rejects excess stdout before retaining it; error
responses preserve a bounded diagnostic and the CLI exit status. The client also
checks its consumer limit. The wire's JSON string representation is bounded by
six times the consumer bytes plus one frame for fields/diagnostics, accounting
for the maximum JSON escape expansion rather than inventing a fleet limit.

Archive is the first consumer of chunked input. `request_start` declares exact
bytes and SHA-256, `request_part` carries consecutive base64 parts no larger than
half a frame of raw bytes, and `request_commit` proves count and digest before any
worker starts. The helper owns one disk spool per admitted operation lane; actual
storage/allocation errors fail that request. Size follows the caller's declared
request, not a total-fleet cap. Upload and queue time consume the existing request
budget. Cancellation, truncation and bad digest close the spool without executing
it. The client queues one part at a time, allowing control/inventory work between
parts. Result parts similarly publish only after their terminal digest validates.

Fixtures execute the real Manna CLI in private repositories/HOME, instrument only
the child environment (including recursive CLI invocations), and verify replay,
restart reconciliation, directory replacement and no token in returned data.
SQLite fixtures check immutable database hashes, literal query values, paging,
schema/refusal and oversized-page recovery. Real isolated SSH transfers both a
multi-frame query and reply concurrently with census on one server session.

## P4 bridge transaction increment

Bridge home/probe/install/remove now use the shared typed link. The existing
1 MiB manifest, 4 MiB config, 1 MiB owned-file and 16-target-per-kind bounds
remain. The fixed bundled program preserves ownership detection, modes, guarded
Codex config merge and manual trust. No caller-supplied program is executed.
Original request bodies are persisted in existing app_state before dispatch.

The actual transaction child holds a private account lock, so a retiring helper
cannot release ownership while a child is still writing. A mode-0600 atomic
recovery record stores exact before/after bytes before the first file change.
A matching explicit reconciliation either proves completion or restores only
unchanged transaction-owned values. A later foreign edit blocks recovery and
preserves both that edit and the backups. Completed/rolled-back receipts discard
backup contents. No SQLite schema is added. Recovery record size derives from
existing manifest/file bounds and base64 expansion, not fleet size.

Owned-child death tests cover partial writes, all writes before receipt, fresh
helper recovery, foreign edits, cancellation waiting for the account lock and
same-ID changed-payload rejection. A real isolated SSH test uses the production
manifest and preserves its hosted tmux session. Uploads rotate between admitted
lanes; control frames keep priority over body parts.

## P4 rich inspection, lifecycle and exact viewer detach

Remote rich discovery uses typed `session.inspect` requests on the shared link.
The existing classifier is a fixed bundled zsh resource, also used locally;
arguments are data and per-session reads use immutable IDs. Core inventory
publishes first, and only a complete identity-checked enrichment pass publishes
full detail/timestamps. The existing Hosts 30-second request budget applies per
inspection; no whole-fleet deadline was introduced.

Remote probe/kill retain observed server incarnation and immutable session ID.
A complete same-incarnation census can prove absence; socket errors cannot.
Kill's synchronous tmux queue guard verifies identity before destruction and
prints its completion marker after destruction, including the last-session case.
Lost replies reconcile, never replay against a reused name. Local lifecycle
execution remains local. Remote shell lifecycle rendering fails closed.

Every terminal instance has a fresh viewer UUID, separate from persisted session
identity. `viewer.detach` checks that UUID in the actual client's environment,
plus name/PID/creation time and current session, inside tmux's command queue.
It never uses session-wide detach. The existing 12-second lifecycle budget also
bounds detach. Failed/ambiguous repair is visible on the session row.
This ownership proof uses tmux 3.8's I/e format; older servers report
`viewer_identity_unsupported` without detaching anyone. No remote upgrade occurs.
The [official format table](https://github.com/tmux/tmux/wiki/Formats) identifies
that capability's version. The L: loop retains the outer session context, so the
guard uses client_session to catch a viewer moving between inspect and detach.

Fixtures cover two helpers, external replacement/move, exact client preservation,
kill reply loss, helper restart, dead/new server refusal, last-session positive
receipt, and real SSH inspection/kill on one control channel. No live user session
is part of these tests.


## P4 detached creation and attach-only terminals

`session.createContext` returns the authenticated UID and boot identity.
`session.create` accepts a typed launch payload, stable Holy record/creation IDs,
and the durable operation UUID. The workspace first commits its pending creation
in the existing launch-spec JSON. The adapter verifies that exact active row from
the database, then persists the original request body in existing `app_state`
before dispatch. A save failure prevents the remote side effect. No SQL migration.

The helper locks both the creation ID and operation ID across helpers, checks any
existing creation marker, then uses `new-session -d` without `-A`. Environment
markers belong to that atomic new session, not a later best-effort write. A fixed
in-pane bootstrap establishes ownership/metadata, restores the producer journal,
delivers initial input once, and starts the requested hosted program. Literal
initial input uses `send-keys -l`, not shell evaluation. A journal error is a
visible receipt and cannot stop the hosted program. The managed config is the
same bundled resource for local and remote creation; it is applied on the actual
remote host only when a new managed server starts.

A reply includes exact socket/server/session coordinates after the ready marker.
The workspace persists that binding before asking for a fresh shared observation
and creating an attachment. Restored pending rows reconcile the original operation;
they cannot bind a same-named stranger. A completed operation cannot become a
second create when its launch payload changes. Missing or ambiguous recovery
markers remain unknown. First creation can start a server when its UNIX socket
is absent or refuses connection, including tmux's stale socket after clean exit;
that permission never applies to reconciliation of an uncertain creation.

The foreground terminal runs only the bundled identity-check/attach shim. It
checks UID, boot/socket incarnation and session creation coordinates, then uses
an atomic tmux queue guard before `attach-session`. It cannot create, stamp,
restore, send initial input or execute the original hosted program. Reconnect and
startup recovery clear prior initial input. Explicit remote archive Relaunch
creates a fresh named execution; Hosts/Sync performs exact re-adoption of a still
running archived session. Remote templates clear old identity and authorize a
new creation. Local creation and crash restore keep their existing path.

| Additional policy | Reason and behavior |
|---|---|
| Create context/create: 30 s | Existing Hosts/control request budget. Includes body upload, lock and readiness; deadline after dispatch means unknown, never a second create. |
| Attach identity probes: 5 s each | Existing SSH connect/probe budget. Read-only probes never start a server; foreground attach lifetime is unlimited. |
| Creation lock/readiness wait: 20 ms | Reuses the private operation-lock cancellation polling quantum. This is not a provider startup or fleet deadline; ready is stamped before the hosted command runs. |
| Payload depth 3, no independent total body cap | Existing strict JSON decoder, exact flat creation schema plus environment dictionary; duplicates, nested/unexpected values and malformed Unicode fail before dispatch. Allocation/argv failures retain explicit failure and original intent. |
| Unresolved cleanup marker, one per host boot | A failed owned-worker cleanup blocks mutations and journal restore across helper replacement. Private mode-0600 marker records boot and PID only. Reads keep working. No automatic deletion or signaling of that historical PID; ownership needs explicit resolution, or a new boot proves the old workers cannot remain. |

Metadata reconciliation may report `superseded` only when every requested field
matches or has a provably later producer revision (seen ties follow its canonical
merge rule). This does not claim the old write executed. It permits a new explicit
intent without replaying the old one. Equal-stamp conflicting values remain
unknown. Bridge reconciliation can roll back files, so it also honors the cleanup
block; purely observational reconciliation can continue.

## P4 complete operation inventory and cleanup proof

The section 16.1 inventory's 16 control call sites are migrated. The one pane SSH
site remains the P5 owner. A whole-source gate rejects new SSH construction
outside the Host Link owner, retained pane manager/builder and destination-only
URL validator. Unused legacy transport machinery remains P6 deletion work.

| Consumer / adapter | Authority and cancellation/cleanup receipt |
|---|---|
| Hosts rich discovery, monitor, Sync, supervisor | Shared complete evidence and immutable identity; read-only local CLI groups, no server start. P1-P3 and `test_session_operations.py`. |
| Metadata/title/note/pin/seen and model label | Existing merge policy, tmux synchronous conditional writes, original durable intent; cleanup only the transient tmux CLI. `test_operations.py`, Swift durable-intent and real SSH tests. |
| Detached create/restore | Persisted explicit intent; atomic markers; detached server/pane is outside the transient CLI cleanup group, proved with a freshly started UUID server. `test_creation.py`, real SSH create/reconcile test. |
| Verified probe/kill and exact viewer detach | Existing user confirmations; exact incarnation/client guard inside tmux. Cleanup only the CLI; hosted action may already have executed, so lost replies reconcile. `test_session_operations.py`, real SSH lifecycle test. |
| Git snapshot, repository origin, worker preflight | Fixed read vocabulary, host paths; owned transient read workers. `test_operations.py`, real SSH coalescing/concurrent census. |
| Board state/estate/approved actions | Canonical CLI, pinned root descriptor, isolated child credentials. CLI has no long-lived hosted worker; ambiguous actions reconcile canonical state or stay unknown. `test_board_archive.py`. |
| Read-only Archive | Existing schema/page/readonly/query_only and 16 MiB contract; owned read process and request spool. `test_board_archive.py`, real SSH multi-frame test. |
| Bridge probe/approved install/remove | Fixed transaction program, private child-held lock, durable before/after proof and guarded rollback. Owned worker can stop only with unresolved state preserved. `test_bridge.py`, production manifest over real SSH. |
| Foreground pane attachment | Exact read/attach only, fresh viewer UUID; no create, bootstrap or metadata. Real PTY plus external replacement between preflight and attach in `test_creation.py`. Transport pooling/launch-status certification remain P5/P7. |
| Local consumers and producer hooks | Retained local semantics and the shared classifier/journal/Archive/bridge programs where applicable. Existing app tests compile; local tmux, journal, canonical Board and database fixtures execute in the standalone suite. P6 owns removal/local regression completion. |

Focused T7-T11/T16 cases execute through production primitives on owned fixtures.
Application test compilation is not app-hosted execution. Installed two-host,
1,000-pane and sustained certification remain P7; P4 does not claim them.
