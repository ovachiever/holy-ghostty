---
workflow: 2
manna: mn-81584f
track: mn-5db142
source: Erik 2026-11-06 screenshots 08:58:39 and 09:00:02; independent indicator investigation
base_commit: 0baaf16febbd3d021b06625ccd39ace8c35d049d
scope: '[P1][STATE] Keep working indicators current and reserve question badges for real input requests'
inputs:
- Erik 2026-11-06 screenshots 08:58:39 and 09:00:02; independent indicator investigation
binding: sha256:88366bbb207f3f5a2e14106f2c99439b9b4e917a745ca364f47347770fbe723f
---

# Handoff: [P1][STATE] Keep working indicators current and reserve question badges for real input requests

Board state is canonical in `.manna/`. This file is the work order for one item only.

## Claim

```bash
agent-do manna claim mn-81584f
```

## Scope

[P1][STATE] Keep working indicators current and reserve question badges for real input requests

If the claim is refused, stop; never steal ownership. Read canonical state and verify this seal before editing. Establish Coord focus and narrow path ownership. Other workers currently modify HolyWorkspaceStore.swift and the Coord wake implementation; preserve their changes and coordinate any overlapping edit through the shared ownership records.

## Inputs

- Erik 2026-11-06 screenshots 08:58:39 and 09:00:02; independent indicator investigation

## Work order

Erik's 2026-11-06 screenshots show active Claude mn-702ea1 and Codex mn-28e302 incorrectly changing from a working spinner to an exclamation bubble, then to a blue dot after focused viewing. Independent investigation reproduced the shared cause: the generated lifecycle helper deduplicates consecutive PostToolUse working/tool-complete events by source, lifecycle, session and reason. It refreshes the harness identity but leaves the working timestamp frozen. After 30 minutes, Holy derives needsUser from expiry; focused acknowledgment suppresses the warning and exposes usedToday. There was no actual question in either reported case.

Fix the producer's event semantics and the roster's human-attention semantics together. Genuine new work progress must renew working evidence; true replayed completion events must remain idempotent. A stale or missing progress report must not impersonate a question or permission request. Viewing a working session must not itself imply that work stopped. Preserve honest uncertainty for long operations without fresh authoritative evidence, genuine human requests, finished/unread state, host-owned seen/recency, and lost-Stop protection. Deliver generated-helper upgrades through the supported local and remote installation path, not live metadata patches.

Evidence: .dev/indicator-investigation-20261106/investigation.md, probe.py, probe.log, tmux-registers.json and attention-contradictions.log. The unchanged installed hook and exact Swift policy reproduced the failure for both runtimes and the three screenshot rows. Related historical items mn-cf5fb6 and mn-81331d stay closed. Return SUBMITTED for independent review; installed acceptance remains a separate, coordinated gate. Never kill or alter live tmux servers or sessions. No implementation is started by this filing.

## Required behavior

1. Distinct tool-completion events from Claude and Codex must advance authoritative progress even when lifecycle, reason and session are unchanged. Preserve idempotence for genuine event replay, duplicate finish delivery and partial durable-write repair. Do not turn a heartbeat into a new human prompt or finished reply.
2. New work evidence keeps the spinner truthful across the 30-minute boundary and focused/unfocused viewing. Focus acknowledgment belongs to seen/notification state, not proof that a producer stopped working. No arbitrary terminal text, redraw, or mere process existence may become authoritative progress.
3. Reserve the question/permission bubble for an actual unresolved human-input demand. Stale or unverifiable progress gets a distinct, plainly labeled diagnostic state, not the human-request graphic or an asserted normal idle state. Keep genuine failures distinguishable from questions. Retain meaningful lost-Stop/stall detection; do not fix this by extending/removing the timeout or displaying a spinner forever.
4. A long-running tool or thinking interval without fresh authoritative evidence must remain honestly represented. Where supported runtime facts establish continuing work, consume them through the existing producer contract; otherwise show uncertainty. Do not invent a model polling loop, dependency, new service or broad state rewrite.
5. Upgrade the generated helper through the existing ownership/version installer on local and remote hosts. Check whether a generation bump is required so an already installed current-generation helper can be replaced safely. Preserve unrelated user hooks, standalone terminals, harness identity, host journal durability, finished/unread semantics, recency and cross-host seen state.

Primary source: `macos/Sources/HolyGhostty/AgentState/HolyAgentStateBridge.swift` (deduplication around lines 497-530 and PostToolUse mappings); `HolyAgentStateBridgeInstaller.swift`; `macos/Sources/HolyGhostty/Domain/HolyModels.swift` (indicator/notification policy); `macos/Sources/HolyGhostty/Workspace/HolyWorkspaceStore.swift` (attention presentation and seen acknowledgment); `HolySessionRosterView.swift` (glyph and spinner). Follow existing adapters rather than creating a parallel status channel. Touch remote bridge/monitor code only if the traced correction requires it. The current Coord wake worker uses lifecycle evidence: preserve its contract and report any required coordination without folding wake implementation into this lane.

## Verification and acceptance

- First reproduce the defect against the reviewed baseline, using the saved probe and the captured screenshot-state records. Add focused regressions that fail on that baseline and pass on the correction. Test the real generated helper and actual Swift policy together, not just independently fabricated fresh envelopes.
- Cover consecutive distinct PostToolUse events across expiry in both runtimes; true duplicate completion/replay; partial durable-write retry; ordering/late events; focus before and after expiry; a real human request remaining unresolved after viewing; finished/unread behavior; long operations without completion events; and preserved stale/lost-Stop handling.
- Verify generated-helper upgrades from the currently installed generation and preservation of unrelated hooks and local/remote behavior. Use isolated fixture state and repository-root `.dev/` artifacts. Never run helpers against a live pane for verification and never kill a tmux server.
- Discover the canonical commands in this checkout. Execute the applicable tmux-free cases in HolyAgentStateBridgeTests, HolyAgentStateBridgeInstallerTests and HolySessionIndicatorPolicyTests, plus directly affected presentation/seen-state tests. Use serial `xcodebuild test -scheme Ghostty -destination 'platform=macOS' -parallel-testing-enabled NO -skip-testing:GhosttyUITests` with focused `-only-testing` selectors, repository-root `.dev/` DerivedData and result bundles, and the established isolated app-test environment. Do not run real-tmux mutation tests. Report actual counts from xcresulttool, and identify unrun cases explicitly. Build-for-testing alone is not executed testing.
- Independent review must check the producer-to-policy sequence and the visual meanings. Installed acceptance remains pending until a separately coordinated build is installed: observe an already authorized working Claude and Codex session through progress and focus changes, verify the spinner remains appropriate, and verify a real question and a stale-state diagnostic are visibly different. Do not launch a worker or manufacture a permission prompt for this lane's acceptance.

## Boundaries

This lane authorizes the scoped implementation when claimed, not installs, installed-app launches/restarts, live worker input, worker launches, restore tests, live database/register edits, push, or PR creation. Do not enlarge the connectivity or wake-up rewrites, alter board completion to make acceptance appear passed, reopen historical items, or repair only this machine's metadata. Preserve concurrent work and stage exact owned paths.

## Completion

Commit coherent verified code and regression changes with `Manna: mn-81584f`. Append exact receipts and remaining acceptance to this canonical handoff, then reseal with `agent-do manna handoff seal mn-81584f`. Return SUBMITTED for independent review; do not self-close. An unmanaged item's inability to record a formal submission is not permission to close it. Separate source acceptance from installed acceptance, and name the exact pending gate in the return.
