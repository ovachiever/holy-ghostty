import Foundation

/// The `coord-wake/1` wire, as agent-do emits it (`docs/COORD-WAKE.md`, agent-do
/// 882291a). Holy decodes only what it consumes; every record here is data
/// read from the ledger, never authority. A request, a dispatch mark or a
/// submission is never the recipient's acknowledgment.
enum HolyCoordWakeContract {
    static let version = "coord-wake/1"

    /// Holy's consumer identity on one host. Stable across relaunches so a
    /// restarted Holy settles its own open requests first (contract: a
    /// consumer that restarts under the same id is the same consumer).
    static func consumerIdentity(hostName: String) -> String {
        let compact = hostName.lowercased().unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "." || scalar == "-"
        }
        return "holy:" + String(String.UnicodeScalarView(compact))
    }

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()
}

/// The coord record the worker's own process wrote (`recipient.session.harness`).
struct HolyCoordWakeHarness: Codable, Equatable, Sendable {
    var runtime: String?
    var identitySource: String?
    var session: String?
    var pid: Int?
    var pidStart: String?
    var host: String?
    var pane: String?
    var process: String?
}

struct HolyCoordWakeBinding: Codable, Equatable, Sendable {
    var mannaSession: String?
    var proof: String?
    var boundAt: String?
}

struct HolyCoordWakeRecipientSession: Codable, Equatable, Sendable {
    var agentId: String?
    var alias: String?
    var presence: String?
    var lastSeen: String?
    var harness: HolyCoordWakeHarness?
    var bound: HolyCoordWakeBinding?
}

struct HolyCoordWakeRecipient: Codable, Equatable, Sendable {
    var state: String
    var agentId: String?
    var presence: String?
    var reason: String?
    var session: HolyCoordWakeRecipientSession?
}

struct HolyCoordWakeWorkOrder: Codable, Equatable, Sendable {
    var prompt: String?
    var digest: String?
}

struct HolyCoordWakeAssignment: Codable, Equatable, Sendable {
    var id: String
    var title: String?
    var status: String?
    var board: String?
    var boardRoot: String?
    var claimant: String?
    var claimProof: String?
    var claimedAt: String?
    var managed: Bool?
    var workOrder: HolyCoordWakeWorkOrder?
}

struct HolyCoordWakeDrop: Codable, Equatable, Sendable {
    var id: String
    var revision: Int?
    var kind: String?
    var status: String?
    var path: String?
    var note: String?
    var owner: String?
    var ownerLabel: String?
    var createdAt: String?
    var updatedAt: String?
}

struct HolyCoordWakeWaiting: Codable, Equatable, Sendable {
    var reason: String?
    var at: String?
    var by: String?
}

struct HolyCoordWakeDispatchRecipient: Codable, Equatable, Sendable {
    var agentId: String?
    var presence: String?
    var session: String?
    var pid: Int?
    var pidStart: String?
    var pane: String?
    var process: String?
}

struct HolyCoordWakeDispatch: Codable, Equatable, Sendable {
    var at: String?
    var by: String?
    var evidence: String?
    var instruction: String?
    var recipient: HolyCoordWakeDispatchRecipient?
}

struct HolyCoordWakeOutcomeRecord: Codable, Equatable, Sendable {
    var state: String
    var evidence: String?
    var at: String?
    var by: String?
}

/// The ledger's compact view of the current request (`notification.request`).
struct HolyCoordWakeRequestView: Codable, Equatable, Sendable {
    var id: String
    var consumer: String?
    var consumerLabel: String?
    var consumerPresence: String?
    var requestedAt: String?
    var age: String?
    var phase: String?
    var waiting: HolyCoordWakeWaiting?
    var dispatch: HolyCoordWakeDispatch?
    var outcome: HolyCoordWakeOutcomeRecord?
    var after: String?
}

struct HolyCoordWakeLapsed: Codable, Equatable, Sendable {
    var request: String?
    var consumer: String?
    var consumerPresence: String?
    var reclaimable: Bool?
    var dispatchStartedAt: String?
    var detail: String?
}

struct HolyCoordWakeUnknown: Codable, Equatable, Sendable {
    var how: String?
    var request: String?
    var dispatchStartedAt: String?
    var detail: String?
}

struct HolyCoordWakeNotification: Codable, Equatable, Sendable {
    var state: String
    var demandId: String?
    var request: HolyCoordWakeRequestView?
    var lapsed: HolyCoordWakeLapsed?
    var unknown: HolyCoordWakeUnknown?
    var attempts: Int?
    var requests: Int?
}

struct HolyCoordWakeAcknowledged: Codable, Equatable, Sendable {
    var by: String?
    var at: String?
    var revision: Int?
}

struct HolyCoordWakeStale: Codable, Equatable, Sendable {
    var reason: String?
    var detail: String?
}

struct HolyCoordWakeDemand: Codable, Equatable, Sendable {
    var demandId: String?
    var actionable: Bool
    var reason: String?
    var wakeWanted: Bool?
    var drop: HolyCoordWakeDrop
    var addressing: String?
    var assignment: HolyCoordWakeAssignment?
    var recipient: HolyCoordWakeRecipient
    var stage: String?
    var acknowledged: HolyCoordWakeAcknowledged?
    var stale: HolyCoordWakeStale?
    var notification: HolyCoordWakeNotification
    var next: String?

    var recipientHarness: HolyCoordWakeHarness? { recipient.session?.harness }
}

struct HolyCoordWakeConsumerRecord: Codable, Equatable, Sendable {
    var agentId: String?
    var presence: String?
}

struct HolyCoordWakeCounts: Codable, Equatable, Sendable {
    var demands: Int?
    var wanted: Int?
    var held: Int?
}

/// `agent-do coord drops --wake --json`.
struct HolyCoordWakeDemandList: Codable, Equatable, Sendable {
    var success: Bool
    var contract: String?
    var instruction: String?
    var observedAt: String?
    var consumer: HolyCoordWakeConsumerRecord?
    var demands: [HolyCoordWakeDemand]
    var held: [HolyCoordWakeDemand]
    var counts: HolyCoordWakeCounts?
}

struct HolyCoordWakeHistoryEntry: Codable, Equatable, Sendable {
    var event: String?
    var at: String?
    var by: String?
    var reason: String?
    var evidence: String?
}

struct HolyCoordWakeSupersession: Codable, Equatable, Sendable {
    var request: String?
    var consumer: String?
    var consumerPresence: String?
}

/// The full request record a receipt carries (`request`).
struct HolyCoordWakeRequestRecord: Codable, Equatable, Sendable {
    var id: String
    var demandId: String?
    var dropId: String?
    var revision: Int?
    var consumer: String?
    var consumerLabel: String?
    var requestedAt: String?
    var recipient: String?
    var after: String?
    var evidence: String?
    var waiting: HolyCoordWakeWaiting?
    var dispatch: HolyCoordWakeDispatch?
    var outcome: HolyCoordWakeOutcomeRecord?
    var supersedes: HolyCoordWakeSupersession?
    var history: [HolyCoordWakeHistoryEntry]?
}

struct HolyCoordWakeDemandMove: Codable, Equatable, Sendable {
    var from: String?
    var to: String?
}

/// A successful `drop wake` call: request, dispatch-started or outcome receipt.
struct HolyCoordWakeReceipt: Codable, Equatable, Sendable {
    var success: Bool
    var contract: String?
    var change: String?
    var duplicate: Bool?
    var phase: String?
    var holderPresence: String?
    var request: HolyCoordWakeRequestRecord?
    var demand: HolyCoordWakeDemand?
    var instruction: String?
    var demandMoved: HolyCoordWakeDemandMove?
    var demandActionable: Bool?
    var deliveryStage: String?
    var supersedes: HolyCoordWakeSupersession?
}

/// An exit-2 refusal: nothing was written. `error` names the reason and one
/// structured field says who or what stands in the way.
struct HolyCoordWakeRefusal: Codable, Equatable, Sendable {
    var success: Bool
    var error: String
    var code: Int?
    var heldBy: HolyCoordWakeRequestView?
    var outstanding: HolyCoordWakeRequestView?
    var submitted: HolyCoordWakeRequestView?
    var supersededBy: HolyCoordWakeRequestRecord?
    var demand: HolyCoordWakeDemand?
    var demandMoved: HolyCoordWakeDemandMove?
    var dispatch: HolyCoordWakeDispatch?

    var isHeldByAnotherConsumer: Bool { heldBy != nil }
    var isOutstandingUnknown: Bool { outstanding != nil }
    var awaitsAcknowledgment: Bool { submitted != nil }
    var isDoNotSend: Bool { demandMoved != nil || error.contains("do not send") }
}

enum HolyCoordWakeReply: Equatable, Sendable {
    case receipt(HolyCoordWakeReceipt)
    case refusal(HolyCoordWakeRefusal)

    /// Every `drop wake` call exits 0 with `success: true` or exits 2 with
    /// `success: false`; the JSON itself says which, so decode by that field.
    static func decode(_ data: Data) throws -> HolyCoordWakeReply {
        struct Success: Decodable { let success: Bool }
        let success = try HolyCoordWakeContract.decoder.decode(Success.self, from: data).success
        if success {
            return .receipt(try HolyCoordWakeContract.decoder.decode(HolyCoordWakeReceipt.self, from: data))
        }
        return .refusal(try HolyCoordWakeContract.decoder.decode(HolyCoordWakeRefusal.self, from: data))
    }

    var receipt: HolyCoordWakeReceipt? {
        if case let .receipt(value) = self { return value }
        return nil
    }

    var refusal: HolyCoordWakeRefusal? {
        if case let .refusal(value) = self { return value }
        return nil
    }
}

extension HolyCoordWakeDemandList {
    static func decode(_ data: Data) throws -> HolyCoordWakeDemandList {
        try HolyCoordWakeContract.decoder.decode(HolyCoordWakeDemandList.self, from: data)
    }
}
