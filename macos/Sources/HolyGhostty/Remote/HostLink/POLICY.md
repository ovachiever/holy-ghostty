# Host Link boundary policies (P0)

These are production primitives for P1's transport, not an enabled app feature.
They add no third-party dependency. `macos/Package.swift` runs the same Swift
source used by Xcode without starting Holy or accessing SSH/tmux.

| Policy | Owner and reason | Enforcement / verification |
|---|---|---|
| Frame bytes | Required `HolyHostLinkWireLimits.frameBytes`; bounds one untrusted frame and its parser allocations | Checked before appending; boundary and fragmented-overflow tests. P1 supplies the negotiated production value. No fleet-byte ceiling. |
| JSON nesting | Required `jsonDepth`; bounds parser recursion before Foundation decoding | Checked for each container; deep/duplicate-key/invalid UTF-8 tests. P1 selects the supported schema depth. |
| Bootstrap source bytes | Required `source_limit`; the app knows its bundled source size and supplies its bound | Length checked before reading source; oversize, short-read, digest and truncation tests. No hardcoded production-size default. |
| Bootstrap header | `HEADER_BYTES`: 4 prefix bytes + 20 decimal digits + 1 space + 64 digest characters + 1 LF | Derived from header grammar; bounded `readline` rejects overflow. |

Test frame/depth values are boundary fixtures, not shipping policies or promises
of capacity. P1 cannot enable a consumer without supplying and validating its
policies. Future timeout/concurrency policies belong with their owners then.

## Initial inventory wire contract

All frames are JSON objects terminated by LF. Their common fields are `v: 1`,
`kind`, `connection_id` and decimal-string `generation`. The frame byte limit
excludes LF. Invalid input poisons that decoder; a new generation needs a new
decoder. Non-finite numbers, duplicate decoded keys, malformed Unicode and
non-object top-level values are invalid.

- `snapshot_begin`: nonempty `snapshot_id`, `component: "inventory"`,
  `schema: "inventory.v1"`, decimal-string `started_at_ns`, unique
  nonempty `scopes` (opaque socket identifiers).
- `snapshot_chunk`: same snapshot ID, consecutive decimal-string `index` from
  zero, nonempty `rows`. Every row carries `socket_id`, `server_epoch`,
  `session_id`, `pane_id`. This tuple is unique; epochs cannot mix within a
  socket. Consumer metadata fields remain JSON data until typed decoding.
- `snapshot_end`: same ID; decimal-string `finished_at_ns` at or after the start
  on the collector's monotonic clock (never a cross-host deadline); `chunks` and `rows` counts;
  lowercase `sha256` of the exact chunk-frame bytes **including their LF** in
  order; one `coverage` entry per requested socket. Each entry includes
  `socket_id`, `status`, and `server_epoch` for complete coverage. Incomplete
  entries require a nonempty `reason` and cannot authorize absence.

Completion validates the entire transaction before publishing it. A partial
observation is exposed separately; it never replaces the last complete
inventory. Interrupted/invalid streams retain that inventory as stale. Fresh
complete empty coverage is distinguishable from failure. P1 must preserve this
distinction through the collector and consumer UI. Rich schema/identity
validation still belongs to P1; this boundary does not authenticate tmux facts.
The consumer queries `permitsAbsence(socket:serverEpoch:)`, which also checks
freshness; a stored coverage entry's `isComplete` is not deletion authority.

Rows span many bounded chunk frames without a total snapshot cap. A single
oversized frame fails as `frameTooLarge`, never as an empty fleet or fabricated
resource exhaustion. P1's producer must split inventory into valid frames and
define supported individual-row encoding before enabling Hosts.

## Run the focused tests

From repository root:

```sh
swift test --package-path macos --scratch-path .dev/host-link-swift
PYTHONDONTWRITEBYTECODE=1 /usr/bin/python3 -m unittest discover -s macos/Tests/HostLink -p 'test_*.py' -v
```

Neither command launches the app or contacts the user's SSH/tmux sessions.
