# Host Link policies and wire contract (P1)

Remote Hosts uses one owned foreground SSH process per configured route. The
helper executes verified bundled source in memory, under the authenticated SSH
user, with Python 3.9+ and the existing tmux installation. There is no install,
shell RPC, write capability, or legacy fallback. Local Hosts, remote monitoring,
Sync, rich metadata, and interactive panes keep their existing execution paths.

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
| One active inventory, no waiting RPC queue; one producer per requested socket | Hosts needs one census, and coalesces identical concurrent demand. Socket isolation prevents a hung namespace from hiding a healthy one | Busy RPC gets `overloaded`. Existing automatic scope is default plus holy; explicit configuration selects one socket. Two workers comes from those two existing scopes, not a fleet cap. |
| One queued part per socket, at most half a frame of raw row bytes per part | Bounds queued output; retains at most one currently encoded row per producer | Slow-reader, overload and cancellation test runs the production scheduler. Four control-frame slots cover welcome/accepted, terminal result, cancellation acknowledgement and heartbeat; overflow retires the link. |
| App output bound: source bytes plus four frames | Source must precede hello; thereafter control work is small and bounded | Send rejects overflow. The helper reads at most one frame per loop; bootstrap-buffered bytes stay on the same nonblocking stream. No daemon reader survives shutdown. |
| 5 s SSH connect; 30 s default collection idle budget | Retain the existing control connect and Hosts per-read budget. Neither is a whole-fleet completion deadline | Output progress resets the local read budget; queue backpressure does not consume it. Cancellation and the connection lease still apply. |
| 1 s heartbeat, 10 s peer/output silence | Detect a dead owner independently of any slow RPC while tolerating multiple delayed heartbeat turns | Live fixtures complete ordinary reads well below one heartbeat. Slow-reader cancellation, client death and fresh-generation recovery execute. These are adjustable liveness policies, not claims of measured production latency. |
| 0.25 s TERM grace, 1 s reap wait; bounded worker join adds 0.25 s scheduling allowance | Only read-only transient CLI children are eligible for escalation; preserve ownership through reap | TERM-ignoring inherited-pipe descendant test proves group cleanup. Graceful helper shutdown must exit 0. The client force-retires an unresponsive owned foreground process; no pane-master API is reachable. |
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
runtime paths, authenticated UID and boot identity. Only `inventory.read`,
`cancel`, `heartbeat` and `shutdown` are implemented. Control stdout contains no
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

## Tests and primary contracts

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

The source gate currently owns the remote Hosts entry point and the central
transport's separation from pane masters. Extend it as later consumers migrate.

Primary contracts checked: [tmux 3.8 q: codec](https://raw.githubusercontent.com/tmux/tmux/3.8/format.c),
[tmux flags and formats](https://raw.githubusercontent.com/tmux/tmux/3.8/tmux.1),
[OpenSSH options](https://man.openbsd.org/ssh_config),
[CPython buffered shutdown lock](https://raw.githubusercontent.com/python/cpython/v3.9.6/Modules/_io/bufferedio.c),
[XNU process-group signaling](https://raw.githubusercontent.com/apple-oss-distributions/xnu/main/bsd/kern/kern_sig.c).
