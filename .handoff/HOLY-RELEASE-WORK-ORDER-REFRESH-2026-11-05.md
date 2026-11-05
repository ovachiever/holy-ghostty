# Holy 1.0: refreshed remaining work orders

Date: 2026-11-05. Authority: Erik's "fix them all up" after the seven-item audit. Reviewed source: `f28d0bbefb8ca501efeb404e811e9f6f2fa252e4`.

The seven unfinished release items now describe the current product and its remaining acceptance. This is a planning-record update. No implementation, field check, P7 scenario, or release gate is marked complete by it.

## Current work

| Item | Purpose | Prerequisites |
| --- | --- | --- |
| [mn-78b91f](mn-78b91f-p1-connections-discover-available-tmux-sources-and-show-clear-se.md) | Discover available tmux sources and show clear session status. | None. Independent implementation lane. |
| [mn-bad108](mn-bad108-p1-hosts-fix-slow-scrolling-and-excessive-refresh-work-in-connec.md) | Profile and repair slow Connections scrolling/update work. | None. Independent implementation lane; coordinate shared files. |
| [mn-ac80c9](71-mn-ac80c9-board-hygiene-reconcile-the-46-drift-findings-and-retire-superse.md) | Repair current work-order integrity, canonical presentation and release dependencies. | None. Historical backlog cleanup is outside the shipping criteria. |
| [mn-285186](mn-285186-field-check-db-session-events-stays-bounded-on-the-installed-dat.md) | Observe installed retention, preserved recovery records and attributable storage growth. | None. Read-only evidence can accumulate alongside other work. |
| [mn-ffc2a4](mn-ffc2a4-field-check-cold-boot-restore-all-of-the-full-studio-fleet-repor.md) | User-owned full-fleet restore acceptance with every expected row accounted for. | No code blocker. Erik controls the live action and appropriate scenario. |
| [mn-b6f422](mn-b6f422-field-check-macbook-s-remote-inventory-of-the-studio-completes-a.md) | Installed MacBook-to-Studio discovery, status and responsiveness. | Both Connections implementation lanes. |
| [mn-3bb820](mn-3bb820-p0-release-1-0-ceremony-gate-certified-serial-green-run-on-the-r.md) | Final integrated-release test matrix and acceptance report. | Scoped board integrity, retention acceptance, and Host Link P7. |

Host Link [P7, mn-5eb745](mn-5eb745-host-link-phase-7-certify-the-installed-two-host-build-scale-rec.md) remains in its own track `mn-c9746b`. It waits for the current restore and MacBook field checks and now explicitly blocks final release certification. The release track `mn-5db142` still has seven unfinished direct items: five open and two blocked. P7 is an additional blocked acceptance item in the connected Host Link track.

```mermaid
flowchart TD
    Sources["mn-78b91f: sources and status"] --> MacBook["mn-b6f422: installed Connections"]
    Scroll["mn-bad108: scrolling performance"] --> MacBook
    MacBook --> P7["mn-5eb745: Host Link P7"]
    Restore["mn-ffc2a4: user-owned restore"] --> P7
    P7 --> Release["mn-3bb820: final release certification"]
    Retention["mn-285186: retention acceptance"] --> Release
    Board["mn-ac80c9: scoped board integrity"] --> Release
```

## What changed

1. **The two implementation lanes stay independent.** Their existing product and safety contracts remain. Shared source edits need coordination; neither lane requires a new architecture round. Their installed integration receipt belongs to `mn-b6f422`.
2. **Board hygiene now targets current operational defects.** The September list of 46 findings and already-retired panel items no longer defines completion. Repair bindings and presentation problems that impede supported dispatch/sync, and keep release status truthful. Unrelated historical reference cleanup is optional backlog. Review content before sealing; preserve concurrent work and evidence.
3. **Retention acceptance follows the policy.** Measure per-session retention after bounded draining, protected recovery fields and maintenance/save behavior. Attribute storage growth rather than require a flat entire SQLite file. Preserve seven daily observations and reuse comparable evidence; no forced pruning, checkpoint or compaction is authorized.
4. **Restore acceptance accounts for membership.** Replace the old approximately 96-row denominator with the actual expected set. Zero reported failures cannot hide omitted or indefinitely queued rows. Distinguish reopening Holy with surviving tmux sessions from recovery after host loss. Erik owns the live action; no agent manufactures a restore incident.
5. **MacBook acceptance follows Host Link.** Replace old per-session process timing and timestamp-only success with source/session identity, complete or explicitly unavailable coverage, useful metadata, refresh completion and usable scrolling. A discovery timestamp is supporting evidence only.
6. **Final certification covers the current stack.** Keep the full serial app-hosted test run on the actual release commit, add explicit Python helper suite accounting, and account for the standalone package contract. Preserve the documented `GhosttyUITests` exclusion without calling that target repaired. Real results and nonzero executed counts remain required.
7. **P7 is part of release readiness.** Its scale workloads, recovery/cancellation obligations and seven-day soak remain unchanged. One receipt may satisfy matching checks across items; no source-only or fixture-only result becomes installed acceptance by being copied.

## Evidence reuse and boundaries

Use one coordinated installed acceptance plan. Record source/app/helper identity, expected workload, observed result and scenario with each receipt. Reuse matching evidence in the consuming items, and assess changed paths before carrying it to a newer build. The final full serial test run still targets the actual release commit. Retention observations can share P7's calendar window and the user's restore timing without creating another dependency or repeated restore action.

Existing implementation and repair receipts remain useful context, including [P6 completion](HOLY-HOST-LINK-P6-COMPLETION-2026-11-03.md) and [forward-repair evidence](HOLY-HOST-LINK-FORWARD-REPAIR-2026-11-03.md). Their execution/startup boundaries remain in force. No historical leak reproduction, extra architecture approval, or additional benchmark campaign is introduced here.

No app code, installation, launch, live database, tmux server/session, SSH connection, Tailscale or sshd configuration is changed by this refresh. No push, tag or publication is authorized. Live restore remains user-controlled. Existing workload requirements are not waived by updating a work order.

## Verification of this planning update

- Eight paired work orders were resealed through `agent-do manna handoff seal`: the seven release items plus P7. Both track descriptions were refreshed through Manna's metadata API.
- Five dependency edges were added with `agent-do manna block`; P7's two existing field-check prerequisites were preserved. Canonical state exposes the intended readiness, with no new cycles or missing dependency IDs.
- Before/after board rows, normalized content bindings, unchanged P7 workload clauses and the UI-runner exclusion are checked in [the verification receipt](HOLY-RELEASE-WORK-ORDER-REFRESH-2026-11-05.verification.json).
- Global `manna lint` reports the same 106 existing findings by category before and after: five untracked items, one handoff-order finding, 99 handoff-filename findings and one handoff-index finding. These are not application test failures. No global-clean claim is made. Remaining canonical sync/binding/presentation repair belongs to the narrowed `mn-ac80c9`; this refresh does not silently reseal `mn-330752` or sweep all handoff files into a rename.
- No application tests were run for these documentation/board changes. No product acceptance is claimed. Scoped backups and command output are retained under `.dev/holy-release-work-orders-2026-11-05/`.

Planning refresh complete. The implementation and acceptance items remain open or blocked according to the graph above.

**TL;DR (12th grade):** The board now points at today's product: two independent Connections fixes, current field checks, P7, and final release testing. Old counts and misleading success criteria are removed. Valid evidence can be shared, live sessions stay protected, and unfinished testing stays visibly unfinished.
