import Foundation

/// Evidence returned by the host that owns the cleanup marker. Unlock compares
/// the reviewed marker digest on that host and preserves its audit receipt.
struct HolyHostLinkCleanupBlock: Decodable, Identifiable, Sendable, Equatable {
    let marker: String
    let digest: String
    let host: String
    let pid: String
    let start: String
    let pgid: String
    let socket: String
    let state: String
    let observed: String

    var id: String { marker }
    var scopeDescription: String { socket.isEmpty ? "Whole host (scope unknown)" : "Socket: \(socket)" }
    var evidenceDescription: String {
        "Host: \(host)\n\(scopeDescription)\nMarker: ~/.holy-host-link/\(marker)\nPID: \(pid)\nStart: \(start)\nGroup: \(pgid)\nState: \(state)\nObserved: \(observed)"
    }

    func unlockOperation(actor: String, reason: String) -> HolyHostLinkOperation {
        .init(kind: .cleanupUnlock,
              arguments: ["marker": marker, "digest": digest, "actor": actor, "reason": reason],
              budgetMilliseconds: 10_000)
    }

    static func decode(_ result: HolyHostLinkOperationResult) throws -> [Self] {
        try JSONDecoder().decode([Self].self, from: Data(result.require("blocks").utf8))
    }

    static func preparationMessage(_ error: any Error) -> String {
        let message = "Remote session preparation: \(error.localizedDescription)"
        if let failure = error as? HolyHostLinkFailure,
           ["mutation_cleanup_unresolved", "cleanup_persistence_failed"].contains(failure.code) {
            return message
        }
        return message + ". Reattach to reconcile."
    }
}

extension HolyHostLinkFailure {
    static func operationFrame(_ frame: [String: Any]) -> Self {
        .init(code: frame["code"] as? String ?? "remote_error",
              stage: frame["stage"] as? String ?? "operation",
              evidence: frame["evidence"] as? String ?? "")
    }
}
