import Foundation
import Testing
@testable import Ghostty

/// The readiness policy decides only from hook registers, process evidence and
/// coord's harness facts. There is no terminal text anywhere in its inputs, so
/// a draft in the composer can neither be read nor disturbed.
struct HolyCoordWakeReadinessTests {
    @Test func unverifiedComposerRuntimesRemainUndeliverableEvenWhenPinnedIdle() {
        for runtime in [HolySessionRuntime.droid, .cursor, .amp] {
            #expect(HolyRuntimeRegistry.spec(for: runtime).wakeChannel == .none)
            for id in [runtime.rawValue + "-fb3764c333084e1c", "session-fb3764c33308"] {
                #expect(HolyHarnessSessionIdentity.matches("fb3764c3-3308-4e1c-ae86-b69bb5d41cc6", id))
                #expect(evaluate(evidence(lifecycle: .idle, age: 120, runtime: runtime), harness(session: id))
                    == .undeliverable(reason: "\(runtime.displayName) has no supported wake delivery channel"))
            }
            for recipient in [harness(pane: nil), harness(pid: nil), harness(start: nil), harness(session: "different-session"), harness(pane: "%99")] {
                guard case .undeliverable = evaluate(evidence(lifecycle: .idle, runtime: runtime), recipient) else {
                    Issue.record("unverified recipient must never become ready"); continue
                }
            }
        }
    }
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let hosts = ["Alpha-Mac-Studio.local", "Alpha-Mac-Studio"]

    private func harness(pane: String? = "%5", pid: Int? = 4242, start: String? = "Tue Nov  3 11:05:03 2026",
                         session: String? = "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6", host: String? = "Alpha-Mac-Studio.local",
                         process: String? = "alive") -> HolyCoordWakeHarness {
        .init(runtime: "claude", identitySource: "CLAUDE_SESSION_ID", session: session, pid: pid, pidStart: start,
              host: host, pane: pane, process: process)
    }

    private func evidence(lifecycle: HolyAgentLifecycleState? = .finished, age: TimeInterval = 120, reason: String? = "turn-finished",
                          runtime: HolySessionRuntime = .claude, exited: Bool = false, producerAlive: Bool? = true,
                          harnessID: String? = "fb3764c3-3308-4e1c-ae86-b69bb5d41cc6", panes: [String] = ["%5"],
                          transportIssue: String? = nil) -> HolyCoordWakeSessionEvidence {
        .init(runtime: runtime, lifecycle: lifecycle, lifecycleOccurredAt: now.addingTimeInterval(-age), lifecycleReasonCode: reason,
              lifecycleSource: "claude", processExited: exited, producerProcessAlive: producerAlive, harnessSessionID: harnessID,
              paneIDs: panes, transportIssue: transportIssue)
    }

    private func evaluate(_ evidence: HolyCoordWakeSessionEvidence, _ harness: HolyCoordWakeHarness?) -> HolyCoordWakeReadiness {
        HolyCoordWakeReadinessPolicy.evaluate(evidence, recipient: harness, deliveryHostNames: hosts, now: now)
    }

    @Test func idleWorkerIsReadyAndTheEvidenceNamesEveryFactTheDispatchMarkRecords() {
        guard case let .ready(text) = evaluate(evidence(), harness()) else { Issue.record("expected ready"); return }
        #expect(text.contains("lifecycle finished/turn-finished 120 s ago"))
        #expect(text.contains("worker pid 4242 alive"))
        #expect(text.contains("pane %5"))
        #expect(text.contains("harness fb3764c3-3308-4e1c-ae86-b69bb5d41cc6"))
        #expect(text.contains("inbox socket delivery"))
        #expect(evaluate(evidence(lifecycle: .idle, age: 1, reason: "session-start"), harness()) == .ready(evidence: "lifecycle idle/session-start 1 s ago; worker pid 4242 alive; pane %5; harness fb3764c3-3308-4e1c-ae86-b69bb5d41cc6; inbox socket delivery"))
    }

    @Test func busyWorkerWaitsAndAnExpiredWorkingClaimReadsAsStalled() {
        #expect(evaluate(evidence(lifecycle: .working, age: 30, reason: "tool-complete"), harness()) == .waiting(reason: "busy: working for 30 s"))
        let stalled = evaluate(evidence(lifecycle: .working, age: HolySessionIndicatorPolicy.workingLease + 1, reason: "tool-complete"), harness())
        #expect(stalled == .waiting(reason: "agent may be stalled: working claim expired without a newer hook"))
    }

    @Test func stopFollowedByContinuationIsCoveredByTheRuntimeIdleWindow() {
        // Stop published finished 5 s ago: a sibling Stop hook may still turn it into a continuation.
        let fresh = evaluate(evidence(age: 5), harness())
        #expect(fresh == .waiting(reason: "settling: finished 5 s ago; a Stop hook may still continue the turn (55 s)"))
        // The runtime's own idle notification settles it immediately.
        if case .ready = evaluate(evidence(age: 5, reason: HolyCoordWakeReadinessPolicy.runtimeIdleReasonCode), harness()) {} else {
            Issue.record("idle-finished must be ready at once")
        }
        // Past the documented idle interval, finished is settled on its own.
        if case .ready = evaluate(evidence(age: HolyCoordWakeReadinessPolicy.runtimeIdleInterval), harness()) {} else {
            Issue.record("finished past the idle interval must be ready")
        }
        #expect(HolyCoordWakeReadinessPolicy.runtimeIdleInterval == 60)
        #expect(HolyCoordWakeReadinessPolicy.runtimeIdleReasonSource.contains("code.claude.com/docs/en/hooks"))
        // A failed turn leaves the prompt free; it settles like a finish.
        if case .ready = evaluate(evidence(lifecycle: .failed, age: 90, reason: "turn-failed"), harness()) {} else {
            Issue.record("failed past the idle interval must be ready")
        }
    }

    @Test func reloadRuntimesSettleAndPreserveErrors() {
        #expect(HolyCoordWakeReadinessPolicy.reloadIdleInterval == 5)
        #expect(HolyCoordWakeReadinessPolicy.reloadRuntimes == [.antigravity, .codex, .opencode])
        for runtime in [HolySessionRuntime.antigravity, .codex, .opencode] {
            for age: TimeInterval in [0, 4.9] {
                guard case .waiting(let reason) = evaluate(evidence(age: age, runtime: runtime), harness()) else {
                    Issue.record("reload must settle for five seconds"); continue
                }
                #expect(reason.hasPrefix("settling:"))
            }
            for state in [HolyAgentLifecycleState.finished, .idle] {
                guard case .ready(let text) = evaluate(evidence(lifecycle: state, age: 5, runtime: runtime), harness()) else {
                    Issue.record("settled reload should be ready"); continue
                }
                #expect(text.contains("conversation reload delivery"))
            }
            guard case .ready = evaluate(evidence(lifecycle: .idle, age: 0, runtime: runtime), harness()) else {
                Issue.record("explicit idle is ready"); continue
            }
            #expect(evaluate(evidence(lifecycle: .failed, age: 120, runtime: runtime), harness())
                == .waiting(reason: "session failed; conversation reload waits for you rather than respawning over an error"))
            guard case .waiting = evaluate(evidence(age: 1, reason: "idle-finished", runtime: runtime), harness()) else {
                Issue.record("Claude idle reason cannot bypass reload settle"); continue
            }
        }
    }

    @Test func failedReloadNeedsCapacityOrExplicitContinueAndStillSettles() {
        for runtime in [HolySessionRuntime.codex, .antigravity, .opencode] {
            for (reason, explicitContinue) in [("turn-failed-capacity", false), ("turn-failed", true)] {
                for age: TimeInterval in [0, 4.9, 5, 120] {
                    let result = HolyCoordWakeReadinessPolicy.evaluate(
                        evidence(lifecycle: .failed, age: age, reason: reason, runtime: runtime),
                        recipient: harness(), deliveryHostNames: hosts, now: now, isExplicitContinue: explicitContinue)
                    if age < 5 {
                        guard case .waiting(let detail) = result else { Issue.record("failure must settle"); continue }
                        #expect(detail.hasPrefix("settling:"))
                    } else {
                        guard case .ready = result else { Issue.record("authorized failure reload must be ready"); continue }
                    }
                }
            }
            for reason: String? in ["turn-failed", nil] {
                #expect(evaluate(evidence(lifecycle: .failed, age: 120, reason: reason, runtime: runtime), harness())
                    == .waiting(reason: "session failed; conversation reload waits for you rather than respawning over an error"))
            }
            let busy = HolyCoordWakeReadinessPolicy.evaluate(evidence(lifecycle: .working, runtime: runtime),
                recipient: harness(), deliveryHostNames: hosts, now: now, isExplicitContinue: true)
            guard case .waiting = busy else { Issue.record("continue must not interrupt a working turn"); continue }
        }
    }

    @Test func continueDropDecodesAndDeliveryCarriesOnlyExplicitReloadPermission() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let drop = try decoder.decode(HolyCoordWakeDrop.self, from: Data(#"{"id":"drp-fixture","for_work_action":"continue"}"#.utf8))
        #expect(drop.forWorkAction == "continue")
        var target = HolyCoordWakeDeliveryTarget(sessionID: UUID(), launchSpec: .localTmuxClientShell(title: "t", workingDirectory: "/"),
            pane: "%5", runtime: .codex, expectedPID: 4242, expectedPIDStart: "x", expectedSession: "s",
            instruction: "continue", requestID: "wrq-1")
        #expect(HolyCoordWakeHostTransport.deliveryFields(target)["allow_failed_reload"] == nil)
        target.allowFailedReload = true
        #expect(HolyCoordWakeHostTransport.deliveryFields(target)["allow_failed_reload"] == "1")
    }

    @Test func needsUserIsNeverPermissionToAnswer() {
        let readiness = evaluate(evidence(lifecycle: .needsUser, age: 3, reason: "permission"), harness())
        #expect(readiness == .waiting(reason: "waiting on you (permission); a wake is not an answer to its question"))
    }

    @Test func nonemptyDraftCannotEnterThePolicyBecauseNoScreenTextDoes() {
        // The evidence type has no terminal-text field: Mirror shows only typed facts.
        let labels = Set(Mirror(reflecting: evidence()).children.compactMap(\.label))
        #expect(labels == ["runtime", "lifecycle", "lifecycleOccurredAt", "lifecycleReasonCode", "lifecycleSource", "processExited",
                           "producerProcessAlive", "harnessSessionID", "paneIDs", "transportIssue"])
        // And delivery goes through the runtime's inbox, which the runtime reads
        // between tool calls or as a new turn; the composer is never written.
        let target = HolyCoordWakeDeliveryTarget(sessionID: UUID(), launchSpec: .localTmuxClientShell(title: "t", workingDirectory: "/"),
                                                 pane: "%5", runtime: .claude, expectedPID: 4242, expectedPIDStart: "x", expectedSession: "s",
                                                 instruction: "i", requestID: "wrq-1")
        let fields = HolyCoordWakeHostTransport.deliveryFields(target)
        #expect(fields["mode"] == "deliver" && fields["pane"] == "%5" && fields["expected_pid"] == "4242")
        #expect(!fields.keys.contains { $0.contains("key") || $0.contains("text") || $0.contains("screen") })
    }

    @Test func exitedAgentOrShellIsUndeliverable() {
        #expect(evaluate(evidence(exited: true), harness()) == .undeliverable(reason: "the session's process exited"))
        #expect(evaluate(evidence(producerAlive: false), harness()) == .undeliverable(reason: "the agent process that published lifecycle is no longer running"))
        #expect(evaluate(evidence(lifecycle: .ended, age: 2, reason: "session-ended"), harness()) == .undeliverable(reason: "the agent session ended"))
        #expect(evaluate(evidence(), harness(process: "gone")) == .undeliverable(reason: "coord verified the worker process is gone"))
    }

    @Test func recycledPaneOrServerNeverMatchesTheRecipient() {
        // The pane coord recorded is not a pane of this tmux session any more.
        #expect(evaluate(evidence(panes: ["%9"]), harness(pane: "%5")) == .undeliverable(reason: "worker pane %5 is not a pane of this session"))
        // A replacement session under the old name publishes a different harness identity.
        #expect(evaluate(evidence(harnessID: "0123456789abcdef0123456789abcdef"), harness()) == .undeliverable(reason: "coord names a different harness session than this row"))
        // No process anchor at all: nothing to re-check against, so nothing to send to.
        #expect(evaluate(evidence(), harness(pid: nil)) == .undeliverable(reason: "coord recorded no process anchor (pid and start time) for the worker"))
        #expect(evaluate(evidence(), nil) == .undeliverable(reason: "coord recorded no harness facts for the worker"))
        // Coord pins pane and session in its dispatch receipt; a record without one can never be bound, even on a one-pane session.
        #expect(evaluate(evidence(panes: ["%1", "%2"]), harness(pane: nil)) == .undeliverable(reason: "coord recorded no pane for the worker; a delivery cannot be bound to it"))
        #expect(evaluate(evidence(panes: ["%5"]), harness(pane: nil)) == .undeliverable(reason: "coord recorded no pane for the worker; a delivery cannot be bound to it"))
        #expect(evaluate(evidence(), harness(session: nil)) == .undeliverable(reason: "coord recorded no harness session for the worker; a delivery cannot be bound to it"))
        #expect(evaluate(evidence(harnessID: nil), harness()) == .undeliverable(reason: "this session has published no harness identity to check coord's against"))
    }

    @Test func otherHostsRuntimesAndDisconnectedLinksAreExplicit() {
        #expect(evaluate(evidence(), harness(host: "alpha-macbook-pro-1.local")) == .undeliverable(reason: "worker runs on alpha-macbook-pro-1.local, not on Alpha-Mac-Studio.local/Alpha-Mac-Studio"))
        #expect(evaluate(evidence(runtime: .shoggoth), harness()) == .undeliverable(reason: "Holy Shoggoth has no supported wake delivery channel"))
        #expect(evaluate(evidence(transportIssue: "Host Link transport: peer_silent"), harness()) == .waiting(reason: "host link: Host Link transport: peer_silent"))
        #expect(evaluate(evidence(), harness(process: "unverifiable")) == .waiting(reason: "coord cannot verify the worker process on its host yet"))
        #expect(evaluate(evidence(lifecycle: nil), harness()) == .waiting(reason: "no lifecycle evidence from the session's hooks yet"))
        // Host names compare case-insensitively and accept the short form coord may record.
        if case .ready = HolyCoordWakeReadinessPolicy.evaluate(evidence(), recipient: harness(host: "alpha-mac-studio"), deliveryHostNames: hosts, now: now) {} else {
            Issue.record("short host form must match")
        }
    }
}
