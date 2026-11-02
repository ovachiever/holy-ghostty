# Host Link focused repair: return for re-audit

Implementation item: `mn-8136c6`. Review gate: `mn-1e3562`. Cleanup: `mn-21f123`.

Erik's instruction is the scope boundary: "continue wiht focused repair, cleanup will only occur after we reaudit the repair work." This return describes the repairs and their validation. It does not accept the repair on the reviewer's behalf, start P6, or certify the installed application.

The initial source was `10bad91267eb0a3c6d8e124b523825c4f87e74db`, following P5 baseline `bad9e75cee7d6515bc52f9fbee770762e597069e`. The isolated build checkout also incorporates the later unrelated usage commits through `42354c896437c6f1e802448f664191a17a1541f2`. Implementation commit **`8cd8d6dc4cf95754d530eed54d4f74018e816745`** carries `Manna: mn-8136c6`; `.dev/host-link-repair/verification.json` records exact source hashes. Foreign uncommitted Claude usage changes are excluded from the validation checkout and this repair commit.

## What changed and what proves it

| Finding | Repair | Executed evidence and remaining boundary |
|---|---|---|
| Sync revokes its own evidence when a terminal attaches or changes directory | Agreement compares incarnation, session names and window/pane membership. Activity and presentation fields do not revoke a membership decision. An inventory already in flight settles before the registry checks current evidence. A planned zombie repair rechecks its exact viewer before detaching. | Five parameterized evidence cases accept activity changes and reject membership changes. Existing real SSH rename/reuse/reconnect and absence tests pass. The Workspace action loop and exact-viewer short circuit compile; app-hosted execution is still required. |
| An unavailable default socket hides a healthy holy socket | Hosts and rich inspection succeed independently per complete scope. Unavailable scopes retain cached presentation rows and named issues. All requested scopes unavailable still fails. Identity discovery filters to the requested scopes. Explicit holy configuration is preserved on load. | The production Hosts adapter executes through real loopback SSH and tmux with one healthy and one missing namespace, then with all requested namespaces unavailable. Unknown scopes retain no absence authority. App model conversion and the configuration-load call site compile. |
| Adapter logic was outside executed tests | Hosts refresh ownership/enrichment and mutation persistence/dispatch now live in the production standalone target, with injected registry and database URL. App extensions retain model conversion and app bindings. The real HolyDatabase explicit-URL implementation is used; there is no test-only persistence substitute or schema change. | Real SQLite, SSH, tmux, rich inspection, durable unknown-intent recovery, restart receipt reuse and persisted-session filtering execute. The pool tests use the production Swift owner and registry. App initialization, renderer and Workspace orchestration remain build-only. |
| Reconnect repairs collide with an eight-request mutation cap | Route mutations retain FIFO callers instead of rejecting the ninth. Canceled/expired waiters leave before dispatch. Queue time remains inside each mutation caller's budget. Target lookup reuses observations within the existing 750 ms cadence. Retryable attachment failures re-arm the existing 4/10/25-second schedule with one pending task per row. Invalid identity, invalid requests and blocked authentication do not auto-retry. | Sixteen retained mutations serialize and complete. Expiry/cancellation returns while the first mutation is still held, without persisting or dispatching the canceled work. Retry classification and the existing finite backoff execute. Workspace's scheduling integration compiles. |
| A lost, unapplied metadata reply permanently blocks the next write | Reconciliation returns not_applied only when every requested versioned register is absent or strictly older. Mixed or equal-stamp conflicting state remains unknown. Seen compares its canonical order, including unread winning timestamp ties. | Real helper/tmux tests cover absent, older, mixed, applied, equal-conflicting and superseded fields, canonical seen ties, and rejection of a delayed older write. A real database-backed adapter recovers a saved unknown intent and applies a newer request. |
| A finished Hosts refresh keeps decoding and replacing rows | The refresh observer ends after census; the request demand ends after enrichment. Snapshot decoding is cached by publication revision. Other standing monitor demands keep their connection. | The production adapter finishes rich inspection, then a later real monitor poll produces no further refresh callback and uses the same SSH session. |
| Owner/diagnostic/scheduler faults permanently break pane opening | IPC or owner loss retires that admission generation and permits a new private generation. Existing owners retain their leases. Lost opening feedback uses exact viewer proof or the native exit callback. Scheduler/janitor failure rejects waiting requests with a named error. Diagnostic-file write failure leaves accounting and scheduling active. | Real Swift owner/PTY test replaces the owner, opens a second terminal, verifies the first terminal retains the same tmux client PID, then drains both with balanced counts. Python fault tests exercise an actual unwritable diagnostic path and canceled scheduler. Existing real MaxSessions 1/10, refusal, unknown-lease and input/resize/signal tests pass. |

Additional app integration repairs: Sync accepts a retained queued terminal as a successful adoption, preserves rows belonging to unavailable scopes, and publishes healthy scopes independently. A completed rich refresh advances last_discovered_at only for the still-matching host configuration. That timestamp is presentation history, not authority to remove rows from an unobserved scope. These call sites compile but require the coordinated app-level acceptance below.

## Deliberate differences from suggested fixes

- The pool's retained queue has no connect deadline. Trying that suggestion made the existing 1,001-request fairness test fail on both Python runtimes by expiring healthy waiting work. The attempted change was removed. Task supervision and cancellation handle failed scheduling; connect/proof deadlines start after admission. The initial red logs remain in the receipt directory.
- Mutation deadlines still include queue wait. Removing that contract would allow an expired user operation to start later. The repair retains callers within their budget and re-arms eligible attachment repair through durable reconciliation.
- This repair preserves exact viewer detach and does not infer permission from a cached fleet-wide attachment count. Target census reuse and retained admission remove unnecessary connection/census churn without broadening detach authority.
- No per-pane Python replacement, opening-window tuning, OpenSSH version-support expansion, deltas, old-owner lease adoption or legacy deletion is included. Those require their own measurements or certification decisions.

## Verification

The isolated validation checkout is `.dev/hlr`; it uses private loopback sshd fixtures, UUID tmux sockets, owned child processes and isolated databases. No user's tmux namespace or SSH master is a fixture.

- Swift: **63 test functions, 91 invocations, six suites**, all pass.
- Python 3.9.6: **91 tests**, all pass.
- Python 3.15.2: **91 tests**, all pass.
- Strict SwiftLint on all **20 changed Swift source/test files** passes.
- Build-contract script, ReleaseLocal arm64 build and strict signature verification pass. Exact receipts are recorded in `verification.json`.
- Debug build-for-testing compiles the application and test bundle. Twenty relevant suites are selected for the later coordinated run. **Zero app-hosted tests executed.** Compiler/linker warnings in existing unrelated tests and framework objects remain in the build log.
- No install, installed app launch, MacBook rebuild, production SSH/Tailscale change, user-session interruption, push or PR was performed by this repair.

Commands, runtime versions, exact source hashes and receipt hashes are in `.dev/host-link-repair/verification.json`. The source package executes production code; the synthetic 1,000-session fixture and 1,001-row queue are not 1,000 live renderer surfaces or installed two-host certification.

## Required re-audit and acceptance

Review `mn-1e3562` against the implementation commit and receipts. Inspect the adapter extraction, per-scope publication, membership comparison, mutation cancellation races, reconciliation classifications, pool generation ownership, and Workspace queued-adoption/retry/timestamp wiring. Verify the unchanged absence, incarnation, durable-intent and exact-client guards. The implementer must not self-close this review.

The remaining coordinated app acceptance must execute the actual Hosts/Workspace/renderer path: refresh a host with no default server, observe rich rows and a successful timestamp, restore multiple deferred rows in one sweep, interrupt and recover the control link, and confirm pending repairs and metadata writes recover without archiving unavailable rows. Run the app-hosted suites on the exact candidate, with all existing live-session protections. The standalone fixtures do not claim this proof.

P6 stays blocked on acceptance of this re-audit. P7 retains installed two-host, 1,000-surface, throughput/RSS and sustained testing. The per-pane Python cost, serial opening window, client-version support and other lower-priority review observations remain visible P7 considerations. The separate false-empty item `mn-92f3fc` and existing field checks are not closed by this return.

**TL;DR (12th grade):** The confirmed integration and recovery defects have focused repairs and passing isolated tests. The app and its test bundle compile, but the real app workflow still needs its coordinated test window. Review this repair first; cleanup remains blocked until that review is accepted.
