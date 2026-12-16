import Foundation
import Testing
@testable import Ghostty

@Suite(.serialized)
struct HolyWorkerReapPolicyTests {
    @Test func bundledSharedPolicyRequiresEveryGuard() throws {
        let policy = try HolyWorkerReapPolicy.bundledPolicy()
        let safe = Dictionary(uniqueKeysWithValues: policy.guards.map { ($0.fact, true) })
        #expect(HolyWorkerReapPolicy.evaluate(safe, policy: policy).reapVerdict == "safe_to_close_done_worker")
        for guardRule in policy.guards {
            var facts = safe
            facts[guardRule.fact] = false
            #expect(HolyWorkerReapPolicy.evaluate(facts, policy: policy).reapVerdict == guardRule.verdict)
            facts.removeValue(forKey: guardRule.fact)
            #expect(HolyWorkerReapPolicy.evaluate(facts, policy: policy).reapVerdict != "safe_to_close_done_worker")
        }
    }

    @Test @MainActor func completeSnapshotsClearOnlyTheirOwnRouteAndRetainHibernatedRows() async throws {
        let suite = "holy-roster-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sent = RosterTestReceipts()
        let publisher = HolyRosterMembershipPublisher(viewerID: UUID(), label: "MacBook", defaults: defaults) { route, data in
            await sent.append(route, data)
        }
        let row: [String: Any] = ["session_uuid": UUID().uuidString, "tmux_socket": "holy",
            "tmux_session_name": "hibernated", "runtime": "codex", "title": "Worker", "note": "mn-123abc",
            "is_lead": false, "today_pinned": false]
        publisher.enqueue(["studio": [row], "": [row]])
        for _ in 0..<100 where await sent.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await sent.count == 2)
        publisher.enqueue(["": [row]])
        for _ in 0..<100 where await sent.count < 4 { try await Task.sleep(for: .milliseconds(10)) }
        let documents = await sent.documents
        #expect(documents.count == 4)
        let remote = try #require(documents.last { $0.0 == "studio" })
        let object = try #require(JSONSerialization.jsonObject(with: remote.1) as? [String: Any])
        #expect((object["rows"] as? [[String: Any]])?.isEmpty == true)
        #expect(publisher.issues.isEmpty)
    }

    @Test @MainActor func restartSendsPendingClearWithMonotonicRevision() async throws {
        let suite = "holy-roster-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["studio"], forKey: "HolyRosterMembershipRoutes")
        let prior: Int64 = 9_000_000_000_000_000
        defaults.set(NSNumber(value: prior), forKey: "HolyRosterMembershipRevision")
        let sent = RosterTestReceipts()
        let publisher = HolyRosterMembershipPublisher(viewerID: UUID(), label: "MacBook", defaults: defaults) { route, data in
            await sent.append(route, data)
        }
        publisher.enqueue([:])
        for _ in 0..<100 where await sent.count < 1 { try await Task.sleep(for: .milliseconds(10)) }
        let document = try #require(await sent.documents.first)
        let object = try #require(JSONSerialization.jsonObject(with: document.1) as? [String: Any])
        #expect(document.0 == "studio")
        #expect((object["rows"] as? [[String: Any]])?.isEmpty == true)
        #expect((object["revision"] as? NSNumber)?.int64Value == prior + 1)
        #expect(defaults.stringArray(forKey: "HolyRosterMembershipRoutes") == [])
    }

}

private actor RosterTestReceipts {
    var documents: [(String, Data)] = []
    var count: Int { documents.count }
    func append(_ route: String, _ data: Data) { documents.append((route, data)) }
}
