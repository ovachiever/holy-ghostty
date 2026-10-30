import Foundation

/// Closed vocabulary. Arguments are data; there is no remote shell operation.
struct HolyHostLinkOperation: Sendable, Equatable {
    enum Kind: String, Sendable, Codable {
        case gitSnapshot = "git.snapshot"
        case repositoryOrigin = "repo.origin"
        case workerPreflight = "worker.preflight"
    }

    let kind: Kind
    var arguments: [String: String]
    var budgetMilliseconds: Int
}

/// One bounded wire part at a time, published only after count and digest agree.
/// Result size belongs to the consumer contract, not the transport's frame cap.
struct HolyHostLinkOperationResult: Sendable {
    let values: [String: String]

    func require(_ field: String) throws -> String {
        guard let value = values[field] else { throw HolyHostLinkWireError.invalidEnvelope }
        return value
    }
}

final class HolyHostLinkOperationReply {
    let continuation: CheckedContinuation<HolyHostLinkOperationResult, any Error>
    let token: UUID
    var bytes = Data()
    var nextPart = 0
    var started = false

    init(_ continuation: CheckedContinuation<HolyHostLinkOperationResult, any Error>, token: UUID) {
        self.continuation = continuation
        self.token = token
    }

    func consume(_ frame: [String: Any]) throws -> HolyHostLinkOperationResult? {
        switch frame["kind"] as? String {
        case "accepted": return nil
        case "result_begin":
            guard !started else { throw HolyHostLinkWireError.invalidEnvelope }
            started = true
        case "result_part":
            guard started, frame["index"] as? String == String(nextPart),
                  let encoded = frame["data"] as? String,
                  let part = Data(base64Encoded: encoded), !part.isEmpty else {
                throw HolyHostLinkWireError.invalidEnvelope
            }
            bytes.append(part)
            nextPart += 1
        case "result_end":
            guard started, frame["parts"] as? String == String(nextPart),
                  frame["bytes"] as? String == String(bytes.count),
                  frame["sha256"] as? String == HolyHostLinkLaunch.hash(bytes) else {
                throw HolyHostLinkWireError.invalidEnvelope
            }
            let object = try HolyHostLinkFrameDecoder.object(bytes, limits: .init(frameBytes: max(1, bytes.count), jsonDepth: 1))
            guard let values = object as? [String: String] else { throw HolyHostLinkWireError.invalidEnvelope }
            return .init(values: values)
        default: throw HolyHostLinkWireError.invalidEnvelope
        }
        return nil
    }
}
