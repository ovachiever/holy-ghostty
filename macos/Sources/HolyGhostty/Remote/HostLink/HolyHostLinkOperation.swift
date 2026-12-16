import Foundation

/// Closed vocabulary. Arguments are data; there is no remote shell operation.
struct HolyHostLinkOperation: Sendable, Equatable {
    enum Kind: String, Sendable, Codable {
        case sourcesDiscover = "sources.discover"
        case gitSnapshot = "git.snapshot"
        case repositoryOrigin = "repo.origin"
        case workerPreflight = "worker.preflight"
        case workerWorktree = "worker.worktree"
        case sessionCreateContext = "session.createContext"
        case sessionCreate = "session.create"
        case sessionInspect = "session.inspect"
        case sessionsInspect = "sessions.inspect"
        case sessionProbe = "session.probe"
        case sessionRestoreObserve = "session.restoreObserve"
        case sessionRestoreTarget = "session.restoreTarget"
        case sessionRestoreRekey = "session.restoreRekey"
        case sessionKill = "session.killVerified"
        case viewerDetach = "viewer.detach"
        case viewerInspect = "viewer.inspect"
        case viewersInspect = "viewers.inspect"
        case rosterReplace = "roster.replace"
        /// Read-only worker reap facts (`holy-roster/1`) from the shared
        /// `holy_host_reap.py` over the helper's own census. Never closes anything.
        case rosterReap = "roster.reap"
        case metadata = "metadata.compareAndSet"
        case modelLabel = "modelLabel.update"
        case boardState = "board.state"
        case boardEstate = "board.estate"
        case boardLocate = "board.locate"
        case boardAction = "board.action"
        case archiveQuery = "archive.query"
        case bridgeHome = "bridge.home"
        case bridgeProbe = "bridge.probe"
        case bridgeInstall = "bridge.install"
        case bridgeRemove = "bridge.remove"
        case reconcile = "mutation.reconcile"
        case cleanupStatus = "cleanup.status"
        case cleanupUnlock = "cleanup.unlock"
        /// coord-wake/1 verbs run in a pinned board root as Holy's consumer identity.
        case coordWake = "coord.wake"
        /// Coord's fixed instruction delivered through the harness runtime's own inbox socket.
        case sessionNotify = "session.notify"
        /// What the host's own send record says about one notify request, or that
        /// record store's identity. Reads the host's files; never touches a session.
        case sessionNotifyReceipt = "session.notifyReceipt"
        /// Incremental compaction and context-token readings from bound local
        /// transcripts on the execution host; never touches a tmux session.
        case sessionFreshness = "session.freshness"
        /// Verified idle/draft-free Antigravity Option 1 Always-Terminal Reload
        /// on the execution host over Host Link (zero controller daemon).
        case sessionAntigravityReload = "session.antigravityReload"
    }

    let kind: Kind
    var arguments: [String: String]
    var budgetMilliseconds: Int
    var operationID: UUID?
    var operationOrder: UInt64?
    var body: Data?

    var isMutation: Bool { [.workerWorktree, .rosterReplace, .metadata, .modelLabel, .boardAction, .bridgeInstall, .bridgeRemove, .sessionKill, .viewerDetach, .sessionCreate, .sessionRestoreRekey, .sessionNotify, .cleanupUnlock].contains(kind) }

    var isViewerRead: Bool { kind == .viewerInspect || kind == .viewersInspect }

    var isInteractiveRead: Bool {
        [.boardLocate, .sessionCreateContext, .sessionProbe, .sessionRestoreObserve, .sessionRestoreTarget, .reconcile, .cleanupStatus, .sessionNotifyReceipt, .sessionAntigravityReload].contains(kind)
    }

    var maximumResultBytes: Int? {
        switch kind {
        case .archiveQuery, .boardState, .boardEstate, .boardLocate, .boardAction, .coordWake, .sessionsInspect, .rosterReap:
            // Existing 16 MiB Archive page / two 8 MiB Board streams, at
            // worst six JSON bytes per input byte plus one envelope frame.
            6 * 16 * 1_024 * 1_024 + 65_536
        case .bridgeHome, .bridgeProbe, .bridgeInstall, .bridgeRemove:
            6 * 65_536 + 65_536
        default: nil
        }
    }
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
    let isMutation: Bool
    let maximumBytes: Int?
    var bytes = Data()
    var nextPart = 0
    var started = false

    init(_ continuation: CheckedContinuation<HolyHostLinkOperationResult, any Error>, token: UUID, isMutation: Bool, maximumBytes: Int? = nil) {
        self.continuation = continuation
        self.token = token
        self.isMutation = isMutation
        self.maximumBytes = maximumBytes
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
            if let maximumBytes, bytes.count > maximumBytes - part.count {
                throw HolyHostLinkFailure(code: "response_too_large", stage: "operation")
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
