import Foundation

/// One declarative policy is interpreted here and by the read-only Lead CLI.
/// Missing facts fail closed. UI consumers must obtain fresh facts before use.
enum HolyWorkerReapPolicy {
    struct Guard: Decodable, Sendable {
        let fact: String
        let verdict: String
        let reason: String
    }

    struct Policy: Decodable, Sendable {
        let schema: String
        let guards: [Guard]
        let safe_verdict: String
    }

    struct Verdict: Equatable, Sendable {
        let reapVerdict: String
        let reasons: [String]
    }

    static func bundledPolicy() throws -> Policy {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: "holy_worker_reap_policy", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let policy = try JSONDecoder().decode(Policy.self, from: Data(contentsOf: url))
        guard policy.schema == "holy-worker-reap-policy/1", !policy.guards.isEmpty else {
            throw CocoaError(.coderReadCorrupt)
        }
        return policy
    }

    static func evaluate(_ facts: [String: Bool], policy: Policy) -> Verdict {
        let failures = policy.guards.filter { facts[$0.fact] != true }
        return Verdict(reapVerdict: failures.first?.verdict ?? policy.safe_verdict,
                       reasons: failures.map { facts[$0.fact] == nil ? "Unknown: " + $0.reason : $0.reason })
    }
}
