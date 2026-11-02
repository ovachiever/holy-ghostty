import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import HolyHostLinkCore
#else
@testable import Ghostty
#endif

struct HolyHostLinkEvidenceTests {
    private let epoch = String(repeating: "a", count: 64)
    private var identity: HolyHostLinkSessionIdentity {
        .init(socket: "holy", serverEpoch: epoch, sessionID: "$0", created: "1")
    }

    private func row(scope: String = "holy", name: String = "same", id: String = "$0", epoch: String? = nil) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "socket_id": scope, "server_epoch": epoch ?? self.epoch, "session_id": id,
            "session_created": "1", "pane_id": "%0", "window_id": "@0", "session_name": name,
            "session_windows": "1", "session_attached": "0", "socket_owner": "501", "socket_path": "/fixture/\(scope)",
        ])
    }

    private func observation(_ rows: [Data], coverage: [String: HolyHostLinkSnapshot.Coverage]? = nil,
                             generation: String = "1", state: HolyHostLinkState = .ready) throws -> HolyHostLinkObservation {
        .init(state: state, snapshot: .init(snapshotID: "1", identity: try .init(connectionID: "test", generation: generation),
            startedAtNanoseconds: "1", finishedAtNanoseconds: "2", rows: rows,
            coverage: coverage ?? ["holy": .init(serverEpoch: epoch, status: "complete", reason: nil)]),
              observedAt: .now, isFresh: state == .ready)
    }

    private func evidence(_ observation: HolyHostLinkObservation) throws -> HolyHostLinkEvidence {
        try .init(route: "fixture", observation: observation)
    }

    @Test func onlyCompleteSameIncarnationCanProveAbsence() throws {
        let empty = try evidence(observation([]))
        #expect(empty.presence(scope: "holy", name: "same", expected: identity) == .absent)
        #expect(empty.presence(scope: "holy", name: "same", expected: nil) == .unknown("identity_not_bound"))
        for status in ["partial", "unavailable", "identity_changed"] {
            let failed = try evidence(observation([], coverage: ["holy": .init(serverEpoch: nil, status: status, reason: "tmux_exit_1")]))
            #expect(failed.presence(scope: "holy", name: "same", expected: identity) == .unknown("tmux_exit_1"))
        }
        let restarted = try evidence(observation([], coverage: ["holy": .init(serverEpoch: String(repeating: "b", count: 64), status: "complete", reason: nil)]))
        #expect(restarted.presence(scope: "holy", name: "same", expected: identity) == .unknown("server_identity_changed"))
    }

    @Test func duplicateNamesStayInTheirOwnSocketAndRenameKeepsIdentity() throws {
        let data = try observation([row(), row(scope: "default", id: "$1")], coverage: [
            "holy": .init(serverEpoch: epoch, status: "complete", reason: nil),
            "default": .init(serverEpoch: epoch, status: "complete", reason: nil),
        ])
        let before = try evidence(data)
        #expect(before.presence(scope: "holy", name: "same", expected: nil) == .present(identity))
        #expect(before.presence(scope: "default", name: "same", expected: identity) == .unknown("server_identity_changed"))
        let renamed = try evidence(observation([row(name: "renamed\n雪")]))
        #expect(renamed.presence(scope: "holy", name: "same", expected: identity) == .present(identity))
        #expect(!before.agrees(with: renamed, scope: "holy"))
        let replacement = try evidence(observation([row(id: "$2")]))
        #expect(replacement.presence(scope: "holy", name: "same", expected: identity) == .unknown("session_name_reused"))
    }

    @Test func lossLateGenerationAndChangedMembershipRevokeDecisions() throws {
        let first = try evidence(observation([row()]))
        #expect(first.remainsCurrent(in: try observation([row()]), scope: "holy"))
        for state: HolyHostLinkState in [.stopped, .connecting, .synchronizing, .backoff(.init(code: "lost", stage: "test"))] {
            let stale = try observation([row()], state: state)
            #expect(!first.remainsCurrent(in: stale, scope: "holy"))
            #expect(throws: HolyHostLinkFailure.self) { _ = try evidence(stale) }
        }
        #expect(!first.remainsCurrent(in: try observation([row()], generation: "2"), scope: "holy"))
        #expect(!first.remainsCurrent(in: try observation([]), scope: "holy"))
        let other = try HolyHostLinkEvidence(route: "different-account", observation: observation([row()]))
        #expect(!first.agrees(with: other, scope: "holy"))
    }

    @Test(arguments: ["session_attached", "pane_current_path", "@holy_title", "@holy_runtime", "@holy_objective"])
    func activityDoesNotRevokeMembershipEvidence(field: String) throws {
        let before = try evidence(observation([row()]))
        var fields = try #require(JSONSerialization.jsonObject(with: row()) as? [String: String])
        fields[field] = field == "session_attached" ? "1" : "changed"
        let after = try observation([JSONSerialization.data(withJSONObject: fields)])
        #expect(before.remainsCurrent(in: after, scope: "holy"))
        fields["pane_id"] = "%7"
        #expect(!before.remainsCurrent(in: try observation([JSONSerialization.data(withJSONObject: fields)]), scope: "holy"))
    }

    @Test func legacyMissingSocketNeedsAllCandidateScopesBeforeBinding() throws {
        let legacy = HolySessionTmuxSpec(socketName: nil, sessionName: "same", createIfMissing: false)
        let partial = try evidence(observation([row()]))
        #expect(partial.presence(tmux: legacy, resolvedIdentity: identity) == .unknown("socket_not_observed"))
        let full = try evidence(observation([row()], coverage: [
            "holy": .init(serverEpoch: epoch, status: "complete", reason: nil),
            "default": .init(serverEpoch: epoch, status: "complete", reason: nil),
        ]))
        #expect(full.presence(tmux: legacy, resolvedIdentity: identity) == .present(identity))
        let wrongSocket = HolySessionTmuxSpec(socketName: "default", sessionName: "same", createIfMissing: false, observedIdentity: identity)
        #expect(full.presence(tmux: wrongSocket) == .unknown("socket_identity_changed"))
    }

    @Test func conflictingNamesAndIdentitiesCannotAuthorizeReconciliation() throws {
        #expect(throws: HolyHostLinkWireError.self) { _ = try evidence(observation([row(), row(name: "other")])) }
        #expect(throws: HolyHostLinkWireError.self) { _ = try evidence(observation([row(), row(id: "$2")])) }
    }

    @Test func partialSyncProtectsUnknownRowsWhileHealthyScopeCanReconcile() throws {
        let value = try evidence(observation([], coverage: [
            "holy": .init(serverEpoch: epoch, status: "complete", reason: nil),
            "default": .init(serverEpoch: nil, status: "unavailable", reason: "connection_refused"),
        ]))
        let healthy = UUID(), unknown = UUID()
        let actions = HolyConvergePlanner.plan(roster: [
            .init(sessionID: healthy, matchKey: "holy|same", hostKey: "holy", localProcessExited: false),
            .init(sessionID: unknown, matchKey: "default|same", hostKey: "default", localProcessExited: false),
        ], discovered: [], reachableHostKeys: value.completeScopes, protectedSessionIDs: [unknown])
        #expect(actions == [.archive(sessionID: healthy)])
        // Even a same-name discovered row must not repair a protected record.
        #expect(HolyConvergePlanner.plan(roster: [
            .init(sessionID: unknown, matchKey: "holy|same", hostKey: "holy", localProcessExited: true),
        ], discovered: [.init(matchKey: "holy|same", hostKey: "holy", attachedClientCount: 0)],
            reachableHostKeys: ["holy"], protectedSessionIDs: [unknown]).isEmpty)
    }

    @Test func observedIdentitySurvivesLaunchSpecJSONAndLegacyDecodesUnbound() throws {
        let old = try JSONDecoder().decode(HolySessionTmuxSpec.self, from: Data(#"{"socketName":"holy","sessionName":"same","createIfMissing":false}"#.utf8))
        #expect(old.observedIdentity == nil && old.pendingCreateID == nil)
        var bound = old
        bound.observedIdentity = identity
        #expect(try JSONDecoder().decode(HolySessionTmuxSpec.self, from: JSONEncoder().encode(bound)).normalized == bound)
        var pending = old
        pending.createIfMissing = true
        pending.pendingCreateID = UUID()
        #expect(try JSONDecoder().decode(HolySessionTmuxSpec.self, from: JSONEncoder().encode(pending)).normalized == pending)
    }
}
