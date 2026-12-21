import Foundation

/// The `coord-wake/1` wire, as agent-do emits it (`docs/COORD-WAKE.md`, agent-do
/// 882291a). Holy decodes only what it consumes; every record here is data
/// read from the ledger, never authority. A request, a dispatch mark or a
/// submission is never the recipient's acknowledgment.
enum HolyCoordWakeContract {
    static let version = "coord-wake/1"

    /// Coord keeps the first twelve alphanumerics of a pinned consumer name as
    /// its agent id (`derive_identity`: `compact(explicit)[:12]`, agent-do
    /// `tools/agent-coord` at 882291a). Whatever tells two Holy installs apart
    /// has to sit inside those characters: `holy:alpha-mac-studio.local` and
    /// `holy:alpha-macbook-pro-1.local` both fold to `session-holyalphamac`,
    /// one consumer that would hold, dispatch and settle the other's requests.
    static let coordConsumerKeyLength = 12
    static let consumerIdentityMarker = "holy"
    /// Coord's compaction keeps `[a-z0-9]`; the random part uses that alphabet.
    static let consumerIdentityAlphabet = Array("0123456789abcdefghijklmnopqrstuvwxyz")

    /// A new install identity: the marker, then random characters up to the
    /// length Coord keeps, so Coord's own mapping is one to one on it. It is
    /// minted once per Holy database and stored beside the send journal: a
    /// restarted Holy is the same consumer (it settles its own requests
    /// first), and another machine, or another database on this machine, is a
    /// different one. A host name is neither stable nor distinct enough.
    static func mintConsumerIdentity<Generator: RandomNumberGenerator>(using generator: inout Generator) -> String {
        let random = (consumerIdentityMarker.count..<coordConsumerKeyLength).map { _ in
            consumerIdentityAlphabet[Int.random(in: consumerIdentityAlphabet.indices, using: &generator)]
        }
        return consumerIdentityMarker + String(random)
    }

    static func isConsumerIdentity(_ value: String) -> Bool {
        value.count == coordConsumerKeyLength && value.hasPrefix(consumerIdentityMarker)
            && value.allSatisfy { consumerIdentityAlphabet.contains($0) }
    }

    /// What a submitted wake does and does not prove. Claude Code gives a
    /// sender no delivery receipt, and the receiving session's inbound-message
    /// settings can hold or refuse a frame
    /// (code.claude.com/docs/en/cross-session-messaging, "Control inbound
    /// messages", read 2026-11-06). A socket write is never shown as read.
    static let runtimeReceiptLimit = "No runtime receipt exists: Claude Code returns none, and the worker's inbound-message settings can hold or refuse the message. The worker's own ack is the next proof."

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
    var forWorkAction: String?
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

/// One recipient incarnation: the facts Coord pins in
/// `request.dispatch.recipient` when dispatch starts. A delivery is bound to
/// exactly these and every part is required. A missing or changed part is
/// refused; it is never filled in from the listing or from whatever the
/// terminal holds now (coord-wake/1, host obligation 2).
struct HolyCoordWakeIncarnation: Codable, Equatable, Sendable {
    let agentID: String?
    /// The harness session id the worker's own process recorded.
    let session: String
    let pid: Int
    let pidStart: String
    let pane: String

    init?(agentID: String?, session: String?, pid: Int?, pidStart: String?, pane: String?) {
        guard let session = session?.wakeNonBlank, let pid, let pidStart = pidStart?.wakeNonBlank,
              let pane = pane?.wakeNonBlank else { return nil }
        self.agentID = agentID?.wakeNonBlank
        self.session = session
        self.pid = pid
        self.pidStart = pidStart
        self.pane = pane
    }

    /// The incarnation a dispatch receipt pinned.
    init?(pinned recipient: HolyCoordWakeDispatchRecipient?) {
        self.init(agentID: recipient?.agentId, session: recipient?.session, pid: recipient?.pid,
                  pidStart: recipient?.pidStart, pane: recipient?.pane)
    }

    /// The incarnation a listing shows; readiness is evaluated against it.
    init?(listed demand: HolyCoordWakeDemand) {
        let harness = demand.recipientHarness
        self.init(agentID: demand.recipient.agentId, session: harness?.session, pid: harness?.pid,
                  pidStart: harness?.pidStart, pane: harness?.pane)
    }

    static func missingParts(of recipient: HolyCoordWakeDispatchRecipient?) -> [String] {
        var missing: [String] = []
        if recipient?.session?.wakeNonBlank == nil { missing.append("session") }
        if recipient?.pid == nil { missing.append("pid") }
        if recipient?.pidStart?.wakeNonBlank == nil { missing.append("process start") }
        if recipient?.pane?.wakeNonBlank == nil { missing.append("pane") }
        return missing
    }

    /// Every part that differs from the incarnation readiness was evaluated on.
    func differences(from listed: HolyCoordWakeIncarnation) -> [String] {
        var changed: [String] = []
        if let mine = agentID, let theirs = listed.agentID, mine != theirs { changed.append("agent \(theirs) → \(mine)") }
        if session != listed.session { changed.append("session \(listed.session) → \(session)") }
        if pid != listed.pid { changed.append("pid \(listed.pid) → \(pid)") }
        if pidStart != listed.pidStart { changed.append("process start \(listed.pidStart) → \(pidStart)") }
        if pane != listed.pane { changed.append("pane \(listed.pane) → \(pane)") }
        return changed
    }

    var summary: String { "pid \(pid) started \(pidStart); session \(session); pane \(pane)" }
}

private extension String {
    var wakeNonBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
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
