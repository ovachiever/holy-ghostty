# Host Link forward repair: return for re-audit

Implementation complete: `mn-207523`. Independent review open: `mn-1e3562`. Cleanup: `mn-21f123`. Installed certification: `mn-5eb745`. Parent: `mn-c9746b`.

Erik authorized finishing forward on `main` on November 3. This supersedes the earlier branch-isolation proposal. His instruction that repair re-audit precedes cleanup still applies. This return is implementation evidence, not independent acceptance or production certification.

## What the repair changes

1. **A missing local tmux namespace no longer hides a healthy one.** Local census and detail collection continue independently by socket. A successful scope replaces its cached rows, including a proven empty scope. An unavailable scope retains its cached rows and its named error. All scopes failing still reports failure. Sync uses the same scope boundary. This repairs the Studio screenshot's path, where the missing `default` server prevented discovery of `holy`.
2. **A burst of row changes causes one roster computation.** Main-queue batching preserves every changed row and its final values. Coordination compares typed inputs instead of debug-formatting file arrays. Reattachment verifies already-persisted intent without saving and decoding the entire workspace again. These changes address the actual hot paths in the saved MacBook sample.
3. **The application boundary now executes in tests.** A real Workspace store consumes 2,016 state events across 168 deferred rows and publishes once. The production local discovery parser feeds a real Store through healthy, partly unavailable and fully unavailable refreshes. Actual Ghostty terminals use the production command builder, `HolySession` queue, SSH pool, helper and tmux. Direct attachment and three queued rows all attach; keyboard detach is observed, and the underlying tmux session remains alive until the fixture's cleanup.
4. **Failures keep their useful cause.** The attachment helper preserves bounded stderr from a failed tmux identity check. The journal CLI names the failed tmux command, target and exit code without logging register values or command bodies.

The prior focused repair at `8cd8d6dc4` remains in place: membership-only evidence agreement, independent remote scopes, durable mutation reconciliation, retained mutation admission, finite refresh observation, and recoverable pane-pool ownership. See [the November 2 repair return](HOLY-HOST-LINK-FOCUSED-REPAIR-2026-11-02.md) for the finding-by-finding mapping. Its statement that app-hosted tests were unexecuted is historical and is superseded by this return.

## Source and validation receipts

Production changes are `e571e0e48` and `ee8ae9ed8`. Test isolation is `4d187e66f` and `1c0251f4d`. Final source pin: **`1c0251f4d30cbe6bdf38530a8826f469056c0eb2`**. Exact source and receipt hashes are in `.dev/host-link-forward/verification.json`, also committed as `HOLY-HOST-LINK-FORWARD-REPAIR-2026-11-03.verification.json`.

Validation uses isolated build checkouts, private loopback SSH servers, unique tmux namespaces, generated fixture keys, and isolated databases. Studio: `.dev/hlf`. MacBook: `.dev/f`. Neither installed app was replaced or restarted. No user tmux/SSH session was a destructive fixture. No production SSH/Tailscale configuration, Git remote, or MacBook primary branch was changed.

| Executed check | Result | Receipt under `.dev/host-link-forward/` |
|---|---|---|
| Studio app-hosted, frozen final source | **313 functions, 394 invocations, 28 suites passed** | `studio-app-final.log` |
| MacBook app-hosted, frozen `4d187e66f` | **313 functions, 394 invocations, 28 suites passed** | `macbook-app-final.log` |
| Final renderer fixture revision on MacBook | **2 functions, 3 invocations passed**; only change after its full suite shortens the fixture directory | `macbook-renderer-r2.log` |
| Standalone Swift production-code package | **70 functions, 98 invocations, 7 suites passed** | `swift-package.log` |
| Python 3.9 helper/pool suite | **91 tests passed**; affected journal suite rerun after diagnostic-only correction: **9 passed** | `python-3.9.log`, `journal-final.log` |
| ReleaseLocal arm64 build | **Passed**, from `ee8ae9ed8`; production source is byte-identical to the final pin | `frozen-release.log` |
| Signature, linked core provenance, build contract | **Passed** | `frozen-codesign.log`, `frozen-verify-app.log`, `build-contract.log` |
| New fixture lint and staged secret checks | **Passed**; full touched-file lint has the pre-existing finding below | `fixture-swiftlint.log`, `renderer-swiftlint.log`, `*-gitleaks.log` |

Both machines use Xcode 26.4.1, tmux 3.8, OpenSSH 10.3p1 and system Python 3.9.6. Studio: macOS 26.6.1, 256 GiB. MacBook: macOS 26.6.2, 36 GiB. The full test commands, exit codes and receipt hashes are in `verification.json`; initial red runs are preserved. The final source checkouts contain no foreign source edits. The tested loopback fixture and in-process fleet are not an inter-machine installed acceptance run.

The app-hosted test entry point deliberately skips the installed roster restore, login-shell environment capture, and hook installation. The tests create actual production Store, Supervisor, Session and renderer objects with owned fixtures. This is executable application integration coverage; it is **not** a measurement of normal installed startup.

## What the failing runs taught us

- **MacBook fixture lifetime:** its personal tmux configuration sets `destroy-unattached on` and `exit-unattached on`. A disposable detached session was created successfully and immediately disappeared; the same command with a clean configuration retained the session. Old tests inherited that configuration. The fixtures now own their server configuration, hold an explicit live process, and require presence before asserting a kill. The Board test still runs the unmodified production create command on its private server. Personal configuration was not changed.
- **Renderer fixture terminfo:** its private HOME initially lacked `xterm-ghostty`. The new diagnostic exposed that exact failure. The fixture now copies the tested app's bundled terminfo database. A read-only check with the real Studio HOME already succeeded. This was a lab prerequisite, not proof of the November 2 installed failure's cause. The terminal type was not forced to a different value.
- **Isolated checkout path:** the longer Studio worktree path exceeded the pool's Unix socket pathname budget. Shortening the owned fixture directory fixes the test setup; production path validation remains intact.
- **Existing test contract:** the Board remote-operation fixture still expected a shell argument after the production API had become typed. It now asserts the directory in the actual typed operation.

## Remaining boundaries

1. **The historical attachment failure is not reconstructed.** The November 2 ledger records 25 accepted SSH channels, zero confirmed tmux attachments, and status-1 exits. It did not retain the remote error text. Current real-renderer tests succeed on both Macs, and new failures preserve their cause, but those facts do not identify the historical cause. Do not label that incident explained.
2. **Installed acceptance remains P7.** Normal startup with the real persisted roster, the complete Sync restore loop across multiple remote rows, actual inter-machine route interruption, sleep/wake, and the full capacity/soak workload are not established by the loopback tests. The 168-row burst and synthetic large-fleet cases are not 1,000 installed terminal surfaces. Existing field checks remain open until their own evidence exists.
3. **Independent repair review comes before deletion.** Re-audit the complete repair, including the new AppDelegate test boundary, local per-scope cache merge, batching integration, actual queued attachment, and the earlier recovery changes. The implementer has not accepted `mn-1e3562`, started P6, or certified the parent.
4. **One pre-existing lint finding remains.** Strict lint over the touched `HolySession.swift` file reports the unchanged nine-parameter `inferredRuntime` function. New test fixtures pass strict lint. The full-file lint result is recorded as a failure with this cause, not reported green.

## Review order

Read this return and the November 2 finding matrix, then inspect the final source pin and receipts. Check production behavior and test authority independently. In particular, verify that no unavailable namespace authorizes deletion, activity does not revoke identity evidence, durable intent remains required, and queue recovery never detaches another viewer. After an accepted re-audit, P6 can remove the superseded paths. P7 then owns installed behavior, scale and sustained operation.

**TL;DR (12th grade):** The forward repair fixes the missing local inventory and the measured CPU hot paths, and now tests real application objects and terminal attachments on both Macs. The original failed attachment lacks enough evidence to name its cause. Review the repair before cleanup; normal installed startup and the large-scale acceptance run are still separate work.
