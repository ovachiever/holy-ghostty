# agent-do handoffs

This directory is generated workflow state. `.manna/` owns status, tracks,
claims, and blockers. Each actionable Manna item owns exactly one Markdown
work order here, and the two are content-bound.

Rules:

- Create work through `agent-do manna create`; do not hand-build parallel
  prompt roots such as `.handoffs/`, `.dev/session-prompts/`, or
  `<campaign>/handoff-prompts/`.
- The Manna item `prompt` field points to a board-wide fixed-width name,
  `.handoff/<NN...>[b<MM...>]-mn-xxxxxx-<slug>.md`, after synchronization.
  Width is at least two digits and expands when the active plan exceeds 99.
- Frontmatter identifies the item, track, source, base commit, scope, inputs,
  and SHA-256 binding for the complete document.
- Edit a work order, then run `agent-do manna handoff seal mn-xxxxxx` before
  claiming it. A claim fails closed on any unsealed change.
- Board state stays in Manna. The handoff contains scope, authority,
  deliverables, and verification, never a second backlog.
- Priority lives in `.manna/handoff-order.yaml`. Run `agent-do manna sync`
  after board changes; never hand-maintain numbered filenames or this index.
- A bare numbered filename is safe to launch. `bMM...` means the item is held
  until that numbered priority closes. The full dependency truth remains
  `blocked_by`.
- Completed pairs return to unnumbered sealed history on sync, so no numbered
  filename advertises work that is already done.
- Commit `.manna/workflow.yaml`, `.manna/handoff-order.yaml`,
  `.manna/federation.yaml`, `.manna/issues.jsonl`, and `.handoff/`.

## Generated index

| Priority | Manna ID | Status | Full blocker list | Handoff |
| ---: | --- | --- | --- | --- |
| 01 | `mn-211310` | open | none | `.handoff/01-mn-211310-roster-drag-to-reorder-sessions-in-left-menu.md` |
| 02 | `mn-c3b48a` | open | none | `.handoff/02-mn-c3b48a-p0-pty-make-paste-and-injected-input-byte-exact.md` |
| 03 | `mn-e13961` | open | none | `.handoff/03-mn-e13961-p0-hooks-complete-the-open-harness-identity-lifecycle-and-model-p.md` |
| 04 | `mn-8179b6` | blocked | `mn-7e8e0d`, `mn-cf5fb6`, `mn-137c79`, `mn-596f61`, `mn-a0406e`, `mn-490160`, `mn-307da2` | `.handoff/04b33-mn-8179b6-accept-state-prove-six-state-indicators-and-reliable-notificatio.md` |
| 05 | `mn-679893` | open | none | `.handoff/05-mn-679893-accept-model-keep-the-displayed-model-truthful-after-model.md` |
| 06 | `mn-15ba3d` | open | none | `.handoff/06-mn-15ba3d-p1-sync-define-stable-bidirectional-cross-host-metadata-semantic.md` |
| 07 | `mn-9eb075` | blocked | `mn-15ba3d` | `.handoff/07b06-mn-9eb075-p1-sync-add-opt-in-sync-session-config-to-menu-and-attach-all.md` |
| 08 | `mn-3cdfa0` | open | none | `.handoff/08-mn-3cdfa0-p0-recovery-write-automatic-generational-recovery-manifests.md` |
| 09 | `mn-e59548` | open | none | `.handoff/09-mn-e59548-p1-holyctl-expose-versioned-read-only-sessions-list-and-observe.md` |
| 10 | `mn-c674c4` | blocked | `mn-e59548` | `.handoff/10b09-mn-c674c4-p1-watch-add-cross-session-watch-with-provenance.md` |
| 11 | `mn-e49b22` | open | none | `.handoff/11-mn-e49b22-p0-control-prove-a-pane-is-safe-for-autonomous-input.md` |
| 12 | `mn-573ec9` | blocked | `mn-c3b48a`, `mn-c674c4`, `mn-e49b22` | `.handoff/12b11-mn-573ec9-p2-control-add-brokered-leases-human-preemption-quotas-and-audit.md` |
| 13 | `mn-610814` | blocked | `mn-573ec9` | `.handoff/13b12-mn-610814-p2-control-add-byte-verified-messages-and-runtime-safe-control-a.md` |
| 14 | `mn-9febbc` | open | none | `.handoff/14-mn-9febbc-meta-manna-board-durability-git-tracked-as-of-5e6ab5fb3-verify-s.md` |
| 15 | `mn-137c79` | open | none | `.handoff/15-mn-137c79-p1-ux-state-prompt-to-enable-authoritative-agent-indicators-on-l.md` |
| 16 | `mn-510a47` | open | none | `.handoff/16-mn-510a47-p2-ux-sidebar-header-gear-menu-for-holy-feature-toggles.md` |
| 17 | `mn-a11942` | open | none | `.handoff/17-mn-a11942-p2-ux-mirror-workspace-commands-into-the-macos-menu-bar.md` |
| 18 | `mn-7e8e0d` | open | none | `.handoff/18-mn-7e8e0d-p1-state-verify-committed-finish-latency-vs-the-2-second-unread-c.md` |
| 19 | `mn-737aa0` | open | none | `.handoff/19-mn-737aa0-p2-state-restore-notification-click-ownership-guard-without-brea.md` |
| 20 | `mn-00761e` | open | none | `.handoff/20-mn-00761e-p3-cleanup-agent-state-review-cleanups-shared-posixquote-dead-si.md` |
| 21 | `mn-a320e4` | open | none | `.handoff/21-mn-a320e4-p3-ux-heat-gauge-session-usage-intensity-over-rolling-24h-window.md` |
| 22 | `mn-55a186` | open | none | `.handoff/22-mn-55a186-p2-ux-hooks-remote-bridge-installer-should-recognize-a-host-s-ow.md` |
| 23 | `mn-26259c` | blocked | `mn-c85876` | `.handoff/23b34-mn-26259c-p1-secondchair-c1-on-demand-focused-session-chat-panel-lifetime-c.md` |
| 24 | `mn-5016e9` | blocked | `mn-26259c` | `.handoff/24b23-mn-5016e9-p1-secondchair-c2-proposal-review-control-byte-safe-insertdraft-h.md` |
| 25 | `mn-c38172` | blocked | `mn-56f896`, `mn-26259c` | `.handoff/25b23-mn-c38172-p2-secondchair-c3-roster-aware-pull-q-a-ask-about-other-sessions.md` |
| 26 | `mn-70a8ac` | blocked | `mn-26259c`, `mn-e49b22`, `mn-610814` | `.handoff/26b23-mn-70a8ac-parked-secondchair-old-j4-autonomous-hands-superseded-by-human-e.md` |
| 27 | `mn-a40d06` | blocked | `mn-c38172` | `.handoff/27b25-mn-a40d06-p3-secondchair-optional-c4-ptt-tts-via-hardened-agent-do-voice-s.md` |
| 28 | `mn-fca1e5` | open | none | `.handoff/28-mn-fca1e5-p2-overseer-red-team-mitigations-attribution-redaction-alias-reg.md` |
| 29 | `mn-596e37` | blocked | `mn-5016e9`, `mn-c38172` | `.handoff/29b25-mn-596e37-parked-trust-program-human-directed-relay-machine-enter-separate.md` |
| 30 | `mn-d70c83` | open | none | `.handoff/30-mn-d70c83-p2-verify-selection-define-wheel-selection-semantics-under-tmux-m.md` |
| 31 | `mn-d35a9f` | open | none | `.handoff/31-mn-d35a9f-p2-core-port-and-benchmark-ghostty-renderer-state-fairness.md` |
| 32 | `mn-307da2` | open | none | `.handoff/32-mn-307da2-p1-notify-coalesce-notification-removal-and-make-cleanup-idempot.md` |
| 33 | `mn-490160` | open | none | `.handoff/33-mn-490160-p1-perf-state-decouple-animated-terminal-titles-from-session-ref.md` |
| 34 | `mn-c85876` | open | none | `.handoff/34-mn-c85876-p1-secondchair-c0-chair-protocol-fake-provider-vertical-slice.md` |
| 35 | `mn-2b3a11` | open | none | `.handoff/35-mn-2b3a11-p1-sync-always-on-cross-host-note-pin-sync-via-tmux-user-options.md` |
| 36 | `mn-c3a823` | open | none | `.handoff/36-mn-c3a823-p1-sync-remote-ward-sync-never-ran-automatically-dead-periodic-p.md` |
| 37 | `mn-f0b1cc` | open | none | `.handoff/37-mn-f0b1cc-p2-state-codex-surface-codex-hooks-not-approved-as-a-visible-deg.md` |
| 38 | `mn-54c1ae` | open | none | `.handoff/38-mn-54c1ae-pre-existing-test-failure-holyremoteagentstatebridgeservicetests.md` |
| 39 | `mn-0532e8` | open | none | `.handoff/39-mn-0532e8-load-flake-holyremotetmuxdiscoverytimeouttests-exitedparentwithi.md` |
| 40 | `mn-6f00cd` | blocked | `mn-3cdfa0` | `.handoff/40b08-mn-6f00cd-p2-recovery-recovery-backups-ui-sessions-recovery-backups-create.md` |
| 41 | `mn-f4d942` | open | none | `.handoff/41-mn-f4d942-p3-ux-inbox-collapsed-right-edge-rail-when-the-inbox-panel-is-cl.md` |
| 42 | `mn-61655a` | open | none | `.handoff/42-mn-61655a-p1-restore-ambiguous-picker-allow-restoring-both-matching-conver.md` |
| 43 | `mn-071d16` | open | none | `.handoff/43-mn-071d16-p2-notify-agent-state-notification-pipeline-re-removes-acknowled.md` |
| 44 | `mn-b864b4` | open | none | `.handoff/44-mn-b864b4-post-incident-gaps-clear-readopt-wipes-attention-metadata-no-re-k.md` |
| 45 | `mn-7a8cae` | open | none | `.handoff/45-mn-7a8cae-attention-one-record-roster-and-board-read-coord-holy-writes-its.md` |
| 46 | `mn-ac80c9` | open | none | `.handoff/46-mn-ac80c9-release-board-repair-current-work-order-integrity-and-release-de.md` |
| 47 | `mn-456903` | open | none | `.handoff/47-mn-456903-p2-agent-state-installer-reports-blocked-on-erik-s-machine-so-la.md` |
| 48 | `mn-b09383` | open | none | `.handoff/48-mn-b09383-p1-kernel-zone-watch-verdict-correlate-the-week-name-the-leaker-o.md` |
| 49 | `mn-137814` | open | none | `.handoff/49-mn-137814-p1-terminal-links-localhost-urls-in-remote-panes-cmd-click-open-o.md` |
| 50 | `mn-3bb820` | blocked | `mn-ac80c9`, `mn-285186`, `mn-5eb745` | `.handoff/50b63-mn-3bb820-p0-release-certify-the-integrated-release-revision-and-current-t.md` |
| 51 | `mn-8a90ee` | open | none | `.handoff/51-mn-8a90ee-p1-roster-done-done-indicator-a-distinct-mark-when-the-agent-has.md` |
| 52 | `mn-7cb9f1` | open | none | `.handoff/52-mn-7cb9f1-p2-roster-green-dot-semantics-born-seen-attention-earned-only-by.md` |
| 53 | `mn-5db142` | open | none | `.handoff/53-mn-5db142-track-holy-1-0-release-gates.md` |
| 54 | `mn-8b31bf` | open | none | `.handoff/54-mn-8b31bf-p2-board-terminal-command-click-on-an-mn-id-opens-a-popover-dige.md` |
| 55 | `mn-285186` | open | none | `.handoff/55-mn-285186-field-check-db-verify-installed-retention-recovery-records-and-a.md` |
| 56 | `mn-742b41` | open | none | `.handoff/56-mn-742b41-p1-panes-editor-terminal-native-editor-and-files-pane-beside-the.md` |
| 57 | `mn-7ec08d` | open | none | `.handoff/57-mn-7ec08d-field-check-next-holy-launched-codex-worker-runs-in-process-own-c.md` |
| 58 | `mn-ffc2a4` | open | none | `.handoff/58-mn-ffc2a4-field-check-restore-account-for-the-full-expected-fleet-on-the-c.md` |
| 59 | `mn-b6f422` | blocked | `mn-78b91f` | `.handoff/59b79-mn-b6f422-field-check-connections-accept-macbook-to-studio-discovery-statu.md` |
| 60 | `mn-c44326` | open | none | `.handoff/60-mn-c44326-field-check-archive-research-chat-answers-after-a-dock-launch-of.md` |
| 61 | `mn-0a8206` | open | none | `.handoff/61-mn-0a8206-p0-state-codex-sessions-hosted-by-the-app-server-daemon-never-re.md` |
| 62 | `mn-eb80f7` | open | none | `.handoff/62-mn-eb80f7-p0-meta-cross-host-title-publish-stamps-default-titles-studio-ro.md` |
| 63 | `mn-5eb745` | blocked | `mn-b6f422`, `mn-ffc2a4` | `.handoff/63b59-mn-5eb745-host-link-phase-7-certify-the-installed-two-host-build-scale-rec.md` |
| 64 | `mn-1b85f2` | open | none | `.handoff/64-mn-1b85f2-field-check-codex-orb-shows-working-on-a-hand-typed-codex-after-d.md` |
| 65 | `mn-297036` | open | none | `.handoff/65-mn-297036-accounts-l1-slots-slot-folders-create-seed-inspect.md` |
| 66 | `mn-3c29e6` | blocked | `mn-297036` | `.handoff/66b65-mn-3c29e6-accounts-l2-field-check-sign-slots-2-4-in-from-the-macbook-and-p.md` |
| 67 | `mn-e98cb8` | blocked | `mn-297036` | `.handoff/67b65-mn-e98cb8-accounts-l3-probe-probe-guard-and-meter-read-every-slot.md` |
| 68 | `mn-908308` | blocked | `mn-297036` | `.handoff/68b65-mn-908308-accounts-l4-launch-sessions-carry-a-slot-launch-spec-bootstrap-s.md` |
| 69 | `mn-771d20` | blocked | `mn-e98cb8`, `mn-908308`, `mn-3c29e6` | `.handoff/69b68-mn-771d20-accounts-l5-router-least-used-slot-for-every-new-session.md` |
| 70 | `mn-1e5ad7` | blocked | `mn-771d20` | `.handoff/70b69-mn-1e5ad7-accounts-l6-mover-idle-sessions-leave-a-tired-slot.md` |
| 71 | `mn-b0a08f` | blocked | `mn-297036` | `.handoff/71b65-mn-b0a08f-accounts-l7-archive-one-entry-per-shared-transcript-resume-under.md` |
| 72 | `mn-981fe7` | blocked | `mn-771d20`, `mn-1e5ad7` | `.handoff/72b70-mn-981fe7-accounts-l8-field-check-a-week-with-no-browser-prompt.md` |
| 73 | `mn-2d4c94` | open | none | `.handoff/73-mn-2d4c94-accounts-l0-driver-run-lanes-l1-l8-in-dependency-order-under-one.md` |
| 74 | `mn-480f8e` | open | none | `.handoff/74-mn-480f8e-field-check-ask-chat-in-the-installed-holy-one-real-turn-return-s.md` |
| 75 | `mn-66c8d5` | open | none | `.handoff/75-mn-66c8d5-p1-summary-right-pane-plain-english-summary-after-every-ai-reply.md` |
| 76 | `mn-702ea1` | open | none | `.handoff/76-mn-702ea1-holy-background-coord-worker-notification-and-human-readable-del.md` |
| 77 | `mn-8993cd` | in_progress | none | `.handoff/mn-8993cd-board-manna-id-link-stops-at-custom-coding-instead-of-resolving-t.md` (held under live claim; expected `.handoff/77-mn-8993cd-board-manna-id-link-stops-at-custom-coding-instead-of-resolving-t.md`) |
| 78 | `mn-d8daed` | open | none | `.handoff/78-mn-d8daed-field-check-claim-build-on-a-ready-sealed-track-in-the-installed.md` |
| 79 | `mn-78b91f` | open | none | `.handoff/79-mn-78b91f-p1-connections-discover-available-tmux-sources-and-show-clear-se.md` |
| 80 | `mn-aefa29` | open | none | `.handoff/80-mn-aefa29-field-check-one-coord-action-wakes-exactly-its-intended-idle-cla.md` |
| 81 | `mn-e158c8` | in_progress | none | `.handoff/mn-e158c8-p1-board-make-tracks-unmistakable-with-gold-rows-progress-and-vi.md` (held under live claim; expected `.handoff/81-mn-e158c8-p1-board-make-tracks-unmistakable-with-gold-rows-progress-and-vi.md`) |
| 82 | `mn-dff267` | open | none | `.handoff/82-mn-dff267-transferable-leads-and-coordinated-track-teams-in-holy.md` |
| 83 | `mn-6b97d6` | open | none | `.handoff/83-mn-6b97d6-holy-lead-controls-designate-any-session-transfer-scope-and-disp.md` |
| 84 | `mn-08c810` | blocked | `mn-6b97d6`, `mn-702ea1` | `.handoff/84b83-mn-08c810-holy-team-track-launch-all-sessions-quiet-waiting-and-readiness-d.md` |
| 85 | `mn-4b6b2c` | blocked | `mn-08c810`, `mn-aefa29` | `.handoff/85b84-mn-4b6b2c-field-check-transferable-lead-and-eight-worker-track-team-with-r.md` |
| 86 | `mn-f68303` | in_progress | none | `.handoff/mn-f68303-hosts-restore-attach-all-after-clear-and-keep-crash-restore-sepa.md` (held under live claim; expected `.handoff/86-mn-f68303-hosts-restore-attach-all-after-clear-and-keep-crash-restore-sepa.md`) |
| 87 | `mn-0a810a` | in_progress | none | `.handoff/mn-0a810a-terminal-responsiveness-incremental-background-saves-stable-rost.md` (held under live claim; expected `.handoff/87-mn-0a810a-terminal-responsiveness-incremental-background-saves-stable-rost.md`) |
| 88 | `mn-f0bc55` | in_progress | none | `.handoff/mn-f0bc55-p1-remote-board-launch-exceeds-tmux-command-limit-before-the-wor.md` (held under live claim; expected `.handoff/88-mn-f0bc55-p1-remote-board-launch-exceeds-tmux-command-limit-before-the-wor.md`) |
| 89 | `mn-bb14d8` | open | none | `.handoff/89-mn-bb14d8-field-check-command-click-a-manna-id-owned-by-another-board-in-t.md` |
