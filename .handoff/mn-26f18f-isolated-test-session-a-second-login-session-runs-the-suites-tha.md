---
workflow: 2
manna: mn-26f18f
track: mn-94da98
source: 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
base_commit: c2f5843d91adb2b2e700959de7502a20587919ec
scope: 'Isolated test session: a second login session runs the suites that need a real desktop'
inputs:
- 'agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation'
binding: sha256:bf36571e8657bef02b300f372990ed633fd37dd98497165e5ffd06b66f48e155
---

# Handoff: Isolated test session: a second login session runs the suites that need a real desktop

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-26f18f
```

## Scope

Isolated test session: a second login session runs the suites that need a real desktop

## Inputs

- agent-do session c3f1ed43, 2026-11-12: app-hosted test runs stole focus and overwrote the clipboard during /push validation

## Work order

A dedicated macOS account kept logged in through fast user switching, with a launch agent in that session that runs handed-over test jobs and returns the result bundle, gives the tests their own window server, pasteboard, defaults, crash folder and ~/.holy-host-link. Evaluate against a macOS VM (stronger isolation, needs Xcode inside it) and record the choice. Verification: the interactive acceptance plan and the full serial suite run to completion from the operator's session with no frontmost-app change there; a cleanup-blocked marker in the operator's ~/.holy-host-link does not affect any result; results are readable from the operator's checkout.

## Completion

1. Produce the scoped deliverables and verification receipts.
2. Update this handoff only when continuation context changed.
3. Seal changes with `agent-do manna handoff seal mn-26f18f`.
4. Commit with `Manna: mn-26f18f` and run `agent-do manna done mn-26f18f` only after the work is verified.


## Evaluation and design: 2026-11-12, awaiting Erik's machine decision

Authority: fresh drop `drp-4b096203936e` permits evaluation/design and local
code, but reserves account creation, sudo/password use, fast-user-switching or
auto-login changes, another account's LaunchAgent, VM creation/download, and
HolyInteractive execution to Erik. No such action was taken. The current
local account inventory (`dscl . -list /Users UniqueID`, filtered UID >= 500)
contains only `erik` (501). `agent-do suggest` and `agent-do macos --help` expose
no isolated-login test-job service. No Tart or Parallels CLI was found on PATH;
that does not establish an exhaustive inventory of installed VM software.

### Recommended choice

Use a dedicated standard macOS test account and an Aqua LaunchAgent first,
subject to Erik's approval and a capability check. Keep its home, app defaults,
crash directory, host-link state, named sockets, and source checkout separate.
Do not sign it into Erik's Apple ID or enable clipboard sharing. Reuse the
installed Xcode toolchain; do not share the operator's DerivedData or keychain.

| Option | Benefit | Cost and unproved boundary |
| --- | --- | --- |
| Dedicated logged-in test account | Separate user/session state; existing host Xcode; smallest operational setup | Same kernel and hardware; background session native-input behavior must be proved; resources with global names still need unique names |
| macOS VM | Guest OS and desktop isolation; reproducible guest image | Guest macOS restore/install, Xcode and dependencies, disk/memory budget, separate artifact transport, and proof that these AppKit/renderer assertions behave correctly in the guest |

Apple documents that switched-out login sessions keep running and drawing but
receive no physical keyboard/mouse input and see the monitor as asleep. This
is evidence that jobs can continue, not proof that this app's active-app and
key-window assertions pass there. The first authorized spike must execute the
unchanged native-input assertions while Erik's login remains frontmost. If
they fail because the session is switched out, preserve that failure and return
the VM choice to Erik; do not weaken assertions or switch Erik away to manufacture
a pass. [Apple: Supporting Fast User Switching](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPMultipleUsers/Concepts/FastUserSwitching.html).

The job runner belongs to the test user's GUI login session. A system daemon
cannot launch GUI work in its own context. An SSH/sudo UID switch alone is not
proof of an Aqua session. [Apple: Designing Daemons and Services](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/DesigningDaemons.html).

A VM would require an explicit guest installation and configuration using a
compatible macOS restore image. No image has been downloaded and no VM has been
created. [Apple: Installing macOS on a Virtual Machine](https://developer.apple.com/documentation/virtualization/installing-macos-on-a-virtual-machine).

### Concrete handover contract for implementation after the decision

1. Erik chooses and provisions the standard test account, logs it into an Aqua
   session, then returns to his own session. No auto-login is required. Record
   the test UID, security-session identity, home and console ownership. Refuse
   root, UID 501, a missing GUI session, or a home shared with the operator.
2. Prepare a clean dedicated checkout at an exact commit. Use an explicit,
   permission-limited exchange directory for job manifests and results; do not
   grant the worker broad access to Erik's home. A request carries a UUID,
   exact commit, allowed test-plan name, deadline, and cancellation path. It
   contains no arbitrary shell text, environment overrides, keys or app paths.
   Reject symlinks, untrusted owners, dirty source and mismatched commits.
3. A test-user-owned Aqua LaunchAgent processes one job at a time and never
   retries automatically. Its executable and configuration are writable only
   by that test user. Recheck identity/session/source pins before launching.
   Each job gets a new `.dev/tests/<UUID>/` with its own DerivedData/result
   bundles under the test checkout. HOME, defaults, crash output and host-link
   paths resolve to that user's state, never to the operator's home.
4. Execute fixed serial Xcode commands for HolyQuiet and, only after explicit
   authorization, HolyInteractive at the same source pin. Preserve all native
   assertions. No installed app is launched. The test host's expected focus
   changes inside the test session are allowed; Erik's session must not change.
5. The operator-side observer samples HIS frontmost app every 0.2 seconds and
   hashes HIS general pasteboard before/after. Session-qualified observer
   receipts are essential; sampling inside the test session is not evidence
   about the operator. First operator focus change or lost observation cancels
   the job. The test agent terminates only its own process group and exact
   test-host executable, records the reason, and does not retry. A deadline or
   lost observer heartbeat also fails closed.
6. Return complete xcresults, command/source/session pins, test totals, sample
   counts, focus changes, before/after pasteboard hashes, failure details and
   checksums. Preserve failed artifacts. Verify the operator can read results
   in the primary checkout's `.dev/` without importing the test user's private
   home or credentials. Published receipts distinguish executed tests from
   compiled or merely enumerated tests.

### Acceptance still required

After Erik approves the machine setup and execution: prove the switched-out
session's native-input capability; then run the unchanged interactive plan and
full serial quiet suite with the operator observer active. Temporarily plant a
uniquely owned cleanup-blocked fixture in the operator's real host-link directory
only for that approved run, preserve every pre-existing marker, and remove only
the fixture afterward. Show the isolated test result does not depend on that
operator marker. Verify readable bundles and no operator focus/clipboard change.
If the native-input spike cannot work while switched out, this design is not
accepted; evaluate the guest VM with a separately authorized setup.

This is a reviewed design, not an implemented/installed job service. Tests
compiled: 0 for this item. Tests executed: 0. No machine or desktop settings
changed, no account/VM/LaunchAgent created, and no HolyInteractive run occurred.
The next decision is Erik's approval of the dedicated-account capability spike
(or his selection of a VM). mn-26f18f must remain open; release the claim with
this sealed continuation. The fresh drop explicitly directs taking eligible
mn-0addae next despite this item's pending machine prerequisite. Do not close
this item on design alone.
