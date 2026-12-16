import Foundation

enum HolyMannaBoardSheet: String, CaseIterable, Identifiable, Sendable {
    /// The web's "inbox" tab: asks only — who/what · the ask · the verb.
    case asks
    case board
    case coordination
    /// Toggled from the strip, never a tab.
    case debug

    var id: String { rawValue }

    /// The tabs beside the crumb: the web's three in the web's order. War
    /// Plan is not one of them: it is a popup over the whole window with a
    /// door of its own.
    static let tabs: [HolyMannaBoardSheet] = [.asks, .board, .coordination]

    var title: String {
        switch self {
        case .asks: "inbox"
        case .board: "board"
        case .coordination: "coordination"
        case .debug: "debug"
        }
    }

    /// The word on the tab. In a narrow pane the longest title gives up its
    /// tail, so the War Plan control beside the tabs has its room and
    /// nothing on that line leaves it.
    func tabTitle(compact: Bool) -> String {
        compact && self == .coordination ? "coord" : title
    }
}

struct HolyMannaBoardContext: Equatable, Sendable {
    var boardRoot: String?
    var remoteHost: String?

    @MainActor
    static func focused(session: HolySession?) -> Self {
        guard let session else { return .init(boardRoot: nil, remoteHost: nil) }
        let transport = session.record.launchSpec.transport.normalized
        let remoteHost = transport.isRemote ? transport.sshDestination : nil
        return .init(
            boardRoot: boardRoot(
                repositoryRoot: session.ownership.repositoryRoot,
                workingDirectory: session.workingDirectory,
                isRemote: remoteHost != nil
            ),
            remoteHost: remoteHost
        )
    }

    /// The directory `agent-do manna state` reads. manna opens `.manna` in
    /// its working directory only: a subdirectory of a board is refused with
    /// "Storage not initialized" (measured 2026-10-28 in holy-ghostty/macos).
    /// A local session therefore resolves to the repository root when that
    /// holds a board, else to the nearest ancestor of its directory that does;
    /// with no board anywhere the old root stands, so the refusal and the
    /// estate fallback keep their meaning. A remote session's paths live on
    /// its host, so they pass through unprobed.
    static func boardRoot(
        repositoryRoot: String?,
        workingDirectory: String?,
        isRemote: Bool,
        boardExists: (String) -> Bool = localBoardExists
    ) -> String? {
        let fallback = repositoryRoot ?? workingDirectory
        guard !isRemote else { return fallback }
        if let repositoryRoot, boardExists(repositoryRoot) {
            return repositoryRoot
        }
        if let workingDirectory,
           let board = nearestBoard(from: workingDirectory, boardExists: boardExists) {
            return board
        }
        return fallback
    }

    /// The directory itself, then each ancestor up to the file system root.
    static func nearestBoard(from directory: String, boardExists: (String) -> Bool) -> String? {
        var url = URL(fileURLWithPath: directory).standardizedFileURL
        while true {
            if boardExists(url.path) { return url.path }
            let parent = url.deletingLastPathComponent()
            guard parent.path != url.path else { return nil }
            url = parent
        }
    }

    static func localBoardExists(_ directory: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(
            atPath: URL(fileURLWithPath: directory).appendingPathComponent(".manna").path,
            isDirectory: &isDirectory
        ) && isDirectory.boolValue
    }

    func selecting(boardRoot: String) -> Self {
        .init(boardRoot: boardRoot, remoteHost: remoteHost)
    }
}

struct HolyMannaStatePayload: Decodable, Equatable, Sendable {
    let success: Bool
    let generatedAt: String
    let name: String
    let root: String
    let total: Int
    let counts: [String: Int]
    let statusCounts: [String: Int]
    let now: [HolyMannaBoardItem]
    let next: [HolyMannaBoardItem]
    let waves: [HolyMannaWave]
    let dreams: [HolyMannaBoardItem]
    let decisions: [HolyMannaBoardItem]
    let tracks: [HolyMannaTrack]
    let peers: [HolyMannaPeer]
    let attention: [String: Int]
    let coord: HolyMannaCoordination
    let drift: HolyMannaDrift
    let git: HolyMannaGitSummary
    let board: HolyMannaBoardMetadata
    /// Every row on the board, done and tracks included: the done and recent
    /// filters read it. Older cores omit it.
    let all: [HolyMannaBoardItem]
    /// Blocked rows the wave layering could not place.
    let unlayered: [HolyMannaBoardItem]
    /// The machine's staffing policy as the core resolved it from
    /// staffing.yaml. Nil from a core that predates it.
    let staffing: HolyMannaStaffingPolicy?
    /// Portable cross-board relations from `.manna/federation.yaml`. Nil from a core that predates federation.
    let federation: HolyMannaFederationSummary?
    /// Content-hashed Board Steward snapshot (`steward.rs`):
    /// cross-track circuits, cycle-checked missing blockers, and hygiene findings.
    let steward: HolyMannaStewardSnapshot?
    let dispatchPlan: HolyMannaDispatchPlan?
    let allVisibleItems: [HolyMannaBoardItem]
    private let itemsByID: [String: HolyMannaBoardItem]
    private let peersByID: [String: HolyMannaPeer]
    /// app.js inboxRows: every row is who/what · the ask · the verb you
    /// perform, ranked by verb. Title carries the who/what, detail the ask.
    let asks: [HolyMannaAsk]
    let humanAttentionAskCount: Int

    enum CodingKeys: String, CodingKey {
        case success
        case generatedAt = "generated_at"
        case name
        case root
        case total
        case counts
        case statusCounts = "status_counts"
        case now
        case next
        case waves
        case dreams
        case decisions
        case tracks
        case peers
        case attention
        case coord
        case drift
        case git
        case board
        case all
        case unlayered
        case staffing
        case federation
        case steward
        case dispatchPlan = "dispatch_plan"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let success = try container.decode(Bool.self, forKey: .success)
        let generatedAt = try container.decode(String.self, forKey: .generatedAt)
        let name = try container.decode(String.self, forKey: .name)
        let root = try container.decode(String.self, forKey: .root)
        let total = try container.decode(Int.self, forKey: .total)
        let counts = try container.decode([String: Int].self, forKey: .counts)
        let statusCounts = try container.decode([String: Int].self, forKey: .statusCounts)
        let now = try container.decode([HolyMannaBoardItem].self, forKey: .now)
        let next = try container.decode([HolyMannaBoardItem].self, forKey: .next)
        let waves = try container.decode([HolyMannaWave].self, forKey: .waves)
        let dreams = try container.decode([HolyMannaBoardItem].self, forKey: .dreams)
        let decisions = try container.decode([HolyMannaBoardItem].self, forKey: .decisions)
        let tracks = try container.decode([HolyMannaTrack].self, forKey: .tracks)
        let peers = try container.decode([HolyMannaPeer].self, forKey: .peers)
        let attention = try container.decode([String: Int].self, forKey: .attention)
        let coord = try container.decode(HolyMannaCoordination.self, forKey: .coord)
        let drift = try container.decode(HolyMannaDrift.self, forKey: .drift)
        let git = try container.decode(HolyMannaGitSummary.self, forKey: .git)
        let board = try container.decode(HolyMannaBoardMetadata.self, forKey: .board)
        let all = try container.decodeIfPresent([HolyMannaBoardItem].self, forKey: .all) ?? []
        let unlayered = try container.decodeIfPresent([HolyMannaBoardItem].self, forKey: .unlayered) ?? []
        // Presentation data riding the whole board: a policy block this build
        // cannot read is an unknown policy, never an unreadable board.
        let staffing = try? container.decodeIfPresent(HolyMannaStaffingPolicy.self, forKey: .staffing)
        let federation = try? container.decodeIfPresent(HolyMannaFederationSummary.self, forKey: .federation)
        let steward = try? container.decodeIfPresent(HolyMannaStewardSnapshot.self, forKey: .steward)

        let (visibleItems, indexedItems) = Self.indexItems(
            [now, next] + waves.map(\.items) + [unlayered, dreams, decisions] + tracks.map(\.items) + [all],
            capacity: max(all.count, now.count + next.count + dreams.count + decisions.count)
        )
        let indexedPeers = Dictionary(peers.map { ($0.agentID, $0) }, uniquingKeysWith: { first, _ in first })
        let asks = Self.buildAsks(
            peers: peers,
            decisions: decisions,
            coord: coord,
            drift: drift,
            next: next,
            itemsByID: indexedItems
        )

        self.success = success
        self.generatedAt = generatedAt
        self.name = name
        self.root = root
        self.total = total
        self.counts = counts
        self.statusCounts = statusCounts
        self.now = now
        self.next = next
        self.waves = waves
        self.dreams = dreams
        self.decisions = decisions
        self.tracks = tracks
        self.peers = peers
        self.attention = attention
        self.coord = coord
        self.drift = drift
        self.git = git
        self.board = board
        self.all = all
        self.unlayered = unlayered
        self.staffing = staffing
        self.federation = federation
        self.steward = steward
        self.dispatchPlan = try? container.decodeIfPresent(HolyMannaDispatchPlan.self, forKey: .dispatchPlan)
        self.allVisibleItems = visibleItems
        self.itemsByID = indexedItems
        self.peersByID = indexedPeers
        self.asks = asks
        self.humanAttentionAskCount = Self.countHumanAttentionAsks(asks)
    }

    private init(
        copying base: HolyMannaStatePayload,
        peers: [HolyMannaPeer],
        attention: [String: Int],
        coord: HolyMannaCoordination
    ) {
        self.success = base.success
        self.generatedAt = base.generatedAt
        self.name = base.name
        self.root = base.root
        self.total = base.total
        self.counts = base.counts
        self.statusCounts = base.statusCounts
        self.now = base.now
        self.next = base.next
        self.waves = base.waves
        self.dreams = base.dreams
        self.decisions = base.decisions
        self.tracks = base.tracks
        self.peers = peers
        self.attention = attention
        self.coord = coord
        self.drift = base.drift
        self.git = base.git
        self.board = base.board
        self.all = base.all
        self.unlayered = base.unlayered
        self.staffing = base.staffing
        self.federation = base.federation
        self.steward = base.steward
        self.dispatchPlan = base.dispatchPlan
        self.allVisibleItems = base.allVisibleItems
        self.itemsByID = base.itemsByID
        self.peersByID = Dictionary(peers.map { ($0.agentID, $0) }, uniquingKeysWith: { first, _ in first })
        let asks = Self.buildAsks(
            peers: peers,
            decisions: base.decisions,
            coord: coord,
            drift: base.drift,
            next: base.next,
            itemsByID: base.itemsByID
        )
        self.asks = asks
        self.humanAttentionAskCount = Self.countHumanAttentionAsks(asks)
    }

    var boardID: String? {
        let candidates = [federation?.boardID, board.boardID]
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }

    /// Outbound cross-board relations declared on this board, deduplicated
    /// across top-level `federation.relations` and per-item `relations`.
    var federationRelations: [HolyMannaFederationRelation] {
        var seen: Set<String> = []
        var result: [HolyMannaFederationRelation] = []
        let items = all.isEmpty ? allVisibleItems : all
        for relation in (federation?.relations ?? []) + items.flatMap(\.relations) {
            let key = "\(relation.from)|\(relation.kind)|\(relation.to)"
            if seen.insert(key).inserted {
                result.append(relation)
            }
        }
        return result
    }

    func mergingCoordination(from prior: HolyMannaStatePayload) -> HolyMannaStatePayload {
        guard prior.root == root else { return self }
        return .init(copying: self, peers: prior.peers, attention: prior.attention, coord: prior.coord)
    }

    var hasNonEmptyCoordination: Bool {
        !peers.isEmpty
            || !attention.isEmpty
            || !coord.claims.isEmpty
            || !coord.drops.isEmpty
            || !coord.needs.isEmpty
            || !coord.contention.isEmpty
    }

    func item(id: String?) -> HolyMannaBoardItem? {
        guard let id else { return nil }
        return itemsByID[id]
    }

    func peer(id: String?) -> HolyMannaPeer? {
        guard let id else { return nil }
        return peersByID[id]
    }

    /// The coordination tab's badge: sessions waiting on a person or failed.
    var attentionCount: Int {
        attention["needs-user", default: 0] + attention["failed", default: 0]
    }

    private static func countHumanAttentionAsks(_ asks: [HolyMannaAsk]) -> Int {
        asks.reduce(into: 0) { count, ask in
            if ask.verb != "launch" && ask.kind != "document" && ask.kind != "drop" {
                count += 1
            }
        }
    }

    /// Every row once, the first copy seen winning, in the order the
    /// sections are given: now, next, each wave, unlayered, dreams,
    /// decisions, each track, then the whole board.
    private static func indexItems(
        _ sections: [[HolyMannaBoardItem]],
        capacity: Int
    ) -> ([HolyMannaBoardItem], [String: HolyMannaBoardItem]) {
        var visible: [HolyMannaBoardItem] = []
        visible.reserveCapacity(capacity)
        var byID: [String: HolyMannaBoardItem] = [:]
        byID.reserveCapacity(capacity)
        for items in sections {
            for item in items where byID[item.id] == nil {
                byID[item.id] = item
                visible.append(item)
            }
        }
        return (visible, byID)
    }

    private static func buildAsks(
        peers: [HolyMannaPeer],
        decisions: [HolyMannaBoardItem],
        coord: HolyMannaCoordination,
        drift: HolyMannaDrift,
        next: [HolyMannaBoardItem],
        itemsByID: [String: HolyMannaBoardItem]
    ) -> [HolyMannaAsk] {
        var result: [HolyMannaAsk] = []
        result.reserveCapacity(peers.count + decisions.count + coord.contention.count + drift.findings.count + coord.drops.count + 3)

        for peer in peers where peer.attention == "needs-user" || peer.attention == "failed" {
            let prompt = peer.pulse?.latestPrompt?.trimmingCharacters(in: .whitespacesAndNewlines)
            let failed = peer.attention == "failed"
            let detail: String? = if failed {
                peer.goal ?? "failed"
            } else if let prompt, !prompt.isEmpty {
                "“\(HolyMannaBoardPresentation.clip(prompt, HolyMannaBoardMetrics.promptQuoteCharacters))”"
            } else {
                peer.goal ?? "waiting on you"
            }
            result.append(.init(
                id: "peer:\(peer.agentID)",
                kind: failed ? "failed" : "peer",
                title: peer.displayName,
                detail: detail,
                verb: failed ? "fix" : "grant",
                target: .peer(peer.agentID),
                action: nil
            ))
        }

        for item in decisions {
            result.append(.init(
                id: "decision:\(item.id)",
                kind: "decision",
                title: HolyMannaBoardPresentation.rowText(item),
                detail: nil,
                verb: "rule",
                target: .item(item.id),
                action: nil
            ))
        }

        for contention in coord.contention {
            result.append(.init(
                id: "contention:\(contention.paths.joined(separator: "|")):\(contention.owners.joined(separator: "|"))",
                kind: "contention",
                title: contention.paths.isEmpty ? "overlapping work" : contention.paths.joined(separator: ", "),
                detail: contention.owners.isEmpty ? nil : contention.owners.joined(separator: " and "),
                verb: "split",
                target: .sheet(.coordination),
                action: nil
            ))
        }

        var handoffsBehind = 0
        var safeRepairs = 0
        for finding in drift.findings {
            switch finding.kind {
            case "landed_open":
                guard let issueID = finding.issueID else { continue }
                result.append(.init(
                    id: "landed:\(issueID)",
                    kind: "landed",
                    title: itemsByID[issueID].map(HolyMannaBoardPresentation.rowText) ?? issueID,
                    detail: "landed in \(finding.evidence ?? "a commit"), still open",
                    verb: "close",
                    target: .item(issueID),
                    action: .close(issueID)
                ))
            case "stale_dream":
                guard let issueID = finding.issueID else { continue }
                let since = finding.evidence.map { $0.replacingOccurrences(of: "created_at ", with: "") }
                result.append(.init(
                    id: "dream:\(issueID)",
                    kind: "dream",
                    title: itemsByID[issueID].map(HolyMannaBoardPresentation.rowText) ?? issueID,
                    detail: "parked since \(since ?? "a while")",
                    verb: "rule",
                    target: .item(issueID),
                    action: nil
                ))
            case "doc_reference", "prompt_pairing":
                result.append(.init(
                    id: "drift:\(finding.kind):\(finding.issueID ?? finding.evidence ?? finding.detail ?? "unidentified")",
                    kind: "document",
                    title: finding.detail ?? "a document names a missing item",
                    detail: finding.evidence,
                    verb: "fix doc",
                    target: .sheet(.debug),
                    action: nil
                ))
            case "handoff_presentation":
                handoffsBehind += 1
            case "stale_claim", "blocker_desync":
                safeRepairs += 1
            default:
                continue
            }
        }

        if handoffsBehind > 0 {
            result.append(.init(
                id: "board:sync",
                kind: "handoffs",
                title: "\(handoffsBehind) work-order filename\(handoffsBehind == 1 ? "" : "s") behind their priority",
                detail: nil,
                verb: "sync",
                target: .sheet(.debug),
                action: .sync
            ))
        }
        if safeRepairs > 0 {
            result.append(.init(
                id: "board:repair",
                kind: "repair",
                title: "\(safeRepairs) safe repair\(safeRepairs == 1 ? "" : "s") (dead claims, resolved blockers)",
                detail: nil,
                verb: "apply",
                target: .sheet(.debug),
                action: .fix
            ))
        }

        for drop in coord.drops {
            result.append(.init(
                id: "drop:\(drop.id)",
                kind: "drop",
                title: drop.paths.isEmpty ? "note" : drop.paths.joined(separator: ", "),
                detail: "\(HolyMannaBoardPresentation.clip(drop.note, HolyMannaBoardMetrics.dropNoteCharacters)) · from \(drop.owner ?? "unknown")",
                verb: "read",
                target: .sheet(.coordination),
                action: nil
            ))
        }

        if let first = next.first {
            result.append(.init(
                id: "ready:\(first.id)",
                kind: "ready",
                title: HolyMannaBoardPresentation.rowText(first),
                detail: "priority #\((first.order ?? 0) + 1)",
                verb: "launch",
                target: .item(first.id),
                action: nil
            ))
        }

        let rankIndex = Dictionary(uniqueKeysWithValues: HolyMannaAsk.verbRank.enumerated().map { ($0.element, $0.offset) })
        let fallbackRank = HolyMannaAsk.verbRank.count
        return result.sorted { lhs, rhs in
            rankIndex[lhs.verb, default: fallbackRank] < rankIndex[rhs.verb, default: fallbackRank]
        }
    }
}

struct HolyMannaBoardItem: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let titlePlain: String
    let description: String?
    let status: String
    let effective: String
    let kind: String
    let order: Int?
    let decision: Bool
    let blockedBy: [String]
    let blockers: [HolyMannaBlocker]
    let dependents: [String]
    let claimant: HolyMannaClaimant?
    let commits: [HolyMannaCommit]
    let claimedBy: String?
    let claimedAt: String?
    let createdAt: String?
    let updatedAt: String?
    let track: String?
    let trackTitle: String?
    let prompt: String?
    let handoffDigest: String?
    let handoffExists: Bool?
    let source: String?
    /// Hash-current presentation fields attached by canonical `manna state`.
    /// Both remain optional because state derivation is attach-only.
    let digest: String?
    let summary: String?
    /// The core's derived summary of a track's items (state.rs attaches it
    /// to every `kind == "track"` row and to nothing else). Nil on an item,
    /// a dream, and any row from a core that predates the summary.
    let children: HolyMannaTrackChildren?
    /// The dispatch block as authored on the ticket. Nil when no staffing was specified.
    let dispatch: HolyMannaDispatch?
    /// The same block resolved by the core against the machine's
    /// staffing.yaml. Present exactly when `dispatch` is.
    let dispatchResolved: HolyMannaDispatch?
    /// Per-item Board Steward classification (`circuit`, `circuit_label`,
    /// `touch_paths`) attached by `steward.rs`.
    let steward: HolyMannaItemSteward?
    /// Who the board holds responsible for this row. Nil from a core that
    /// predates appointments.
    let responsibility: HolyMannaItemResponsibility?
    private let relationList: HolyMannaFederationRelationList?

    var relations: [HolyMannaFederationRelation] {
        relationList?.relations ?? []
    }

    /// The staffing this ticket launches with: the core's resolution, else
    /// the authored block from a core that did not resolve it. Nil for a
    /// ticket with no dispatch block, and for a block that says nothing.
    var staffedDispatch: HolyMannaDispatch? {
        [dispatchResolved, dispatch].compactMap { $0 }.first { !$0.isEmpty }
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case titlePlain = "title_plain"
        case description
        case status
        case effective
        case kind
        case order
        case decision
        case blockedBy = "blocked_by"
        case blockers
        case dependents
        case claimant
        case commits
        case claimedBy = "claimed_by"
        case claimedAt = "claimed_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case track
        case trackTitle = "track_title"
        case prompt
        case handoffDigest = "handoff_digest"
        case handoffExists = "handoff_exists"
        case source
        case digest
        case summary
        case children
        case dispatch
        case dispatchResolved = "dispatch_resolved"
        case steward
        case responsibility
        case relationList = "relations"
    }
}

/// The session appointed to lead a row, from `manna-responsibility/1`. The
/// block rides the whole board, so one this build cannot read names no Lead
/// and never makes the board unreadable.
struct HolyMannaItemResponsibility: Decodable, Equatable, Sendable {
    private struct Appointment: Decodable {
        struct Principal: Decodable { let session: String }
        let mode: String
        let principal: Principal?
    }

    let leadSession: String?

    private enum CodingKeys: String, CodingKey { case appointment }

    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        let appointment = try? container?.decodeIfPresent(Appointment.self, forKey: .appointment)
        leadSession = appointment?.mode == "lead" ? appointment?.principal?.session : nil
    }
}

/// Versioned canonical dispatch observations. Unknown or malformed plans decode
/// as absent on the board and cannot authorize a launch.
struct HolyMannaDispatchPlan: Decodable, Equatable, Sendable {
    struct Board: Decodable, Equatable, Sendable {
        let root: String
        let boardID: String?
        enum CodingKeys: String, CodingKey { case root; case boardID = "board_id" }
    }
    let schema: String
    let boards: [Board]
    let waves: [HolyMannaDispatchWave]

    var isSupported: Bool {
        guard schema == "manna-dispatch-plan/1", !boards.isEmpty,
              Set(boards.map(\.root)).count == boards.count,
              Set(waves.map(\.number)).count == waves.count else { return false }
        var seen: Set<String> = []
        for wave in waves {
            guard wave.number > 0 else { return false }
            let grouped = wave.circuitGroups.flatMap(\.items)
            guard grouped.count == wave.launchableBuilders.count,
                  Set(grouped.map(\.key)) == Set(wave.launchableBuilders.map(\.key)),
                  grouped.allSatisfy({ wave.launchableBuilders.contains($0) }) else { return false }
            for rows in [wave.active, wave.launchableBuilders, wave.foldedMaintenance,
                         wave.foldedVerifyAndSpecs, wave.foldedChecks, wave.waiting] {
                for row in rows {
                    guard seen.insert(row.key).inserted,
                          boards.contains(where: { $0.root == row.boardRoot && $0.boardID == row.boardID }) else { return false }
                }
            }
        }
        return true
    }
}

struct HolyMannaDispatchRow: Decodable, Equatable, Sendable {
    let item: HolyMannaBoardItem
    let boardRoot: String
    let boardID: String?
    let dispatchReason: String?

    enum CodingKeys: String, CodingKey {
        case boardRoot = "board_root"
        case boardID = "board_id"
        case dispatchReason = "dispatch_reason"
    }
    init(from decoder: Decoder) throws {
        item = try HolyMannaBoardItem(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        boardRoot = try container.decode(String.self, forKey: .boardRoot)
        boardID = try container.decodeIfPresent(String.self, forKey: .boardID)
        dispatchReason = try container.decodeIfPresent(String.self, forKey: .dispatchReason)
    }
    var key: String { "\(boardRoot):\(item.id)" }
}

struct HolyMannaDispatchWave: Decodable, Equatable, Sendable {
    struct CircuitGroup: Decodable, Equatable, Sendable {
        let boardRoot: String
        let circuit: String?
        let items: [HolyMannaDispatchRow]
        enum CodingKeys: String, CodingKey { case boardRoot = "board_root"; case circuit, items }
    }
    let number: Int
    let active: [HolyMannaDispatchRow]
    let launchableBuilders: [HolyMannaDispatchRow]
    let circuitGroups: [CircuitGroup]
    let foldedMaintenance: [HolyMannaDispatchRow]
    let foldedVerifyAndSpecs: [HolyMannaDispatchRow]
    let foldedChecks: [HolyMannaDispatchRow]
    let waiting: [HolyMannaDispatchRow]
    enum CodingKeys: String, CodingKey {
        case number, active, waiting
        case launchableBuilders = "launchable_builders"
        case circuitGroups = "circuit_groups"
        case foldedMaintenance = "folded_maintenance"
        case foldedVerifyAndSpecs = "folded_verify_and_specs"
        case foldedChecks = "folded_checks"
    }
}

enum HolyWarPlanSection: String, Equatable, Sendable {
    case active, builders, maintenance, verifyAndSpecs, checks, waiting, unavailable, done
    /// Unblocked `live_run` rows the core parks in `folded_verify_and_specs`
    /// with `live_surface_serial` (agent-do `plan.rs`): never in a wave
    /// launch, launched one at a time from the row's own Claim & build.
    case liveRuns
}

/// Catalog fields are authored by Manna. Missing metadata stays unknown.
struct HolyMannaItemSteward: Decodable, Equatable, Sendable {
    struct Footprint: Decodable, Equatable, Sendable {
        let paths: [String]
        let sharedSurfaces: [String]
        /// External targets (`staging_db`, `paid_llm_batch`): never file
        /// paths, never in wave packing. Absent on older catalogs.
        let liveSurfaces: [String]
        enum CodingKeys: String, CodingKey {
            case paths
            case sharedSurfaces = "shared_surfaces"
            case liveSurfaces = "live_surfaces"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            paths = try container.decode([String].self, forKey: .paths)
            sharedSurfaces = try container.decode([String].self, forKey: .sharedSurfaces)
            liveSurfaces = (try? container.decodeIfPresent([String].self, forKey: .liveSurfaces)) ?? []
        }
    }
    let circuit: String?
    let circuitLabel: String?
    let touchPaths: [String]
    let workKind: String?
    let displayTitle: String?
    let summary: String?
    let priority: String?
    let footprint: Footprint?
    let readiness: String?
    let fresh: Bool
    /// `live_surfaces` on the steward object and under `footprint`, each
    /// once, in that order (agent-do `steward.rs` writes both).
    let liveSurfaces: [String]

    enum CodingKeys: String, CodingKey {
        case circuit, summary, priority, footprint, readiness, fresh
        case circuitLabel = "circuit_label"
        case touchPaths = "touch_paths"
        case workKind = "work_kind"
        case displayTitle = "display_title"
        case liveSurfaces = "live_surfaces"
    }

    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String? {
            container.flatMap { try? $0.decodeIfPresent(String.self, forKey: key) }
        }
        circuit = text(.circuit)
        circuitLabel = text(.circuitLabel)
        workKind = text(.workKind)
        displayTitle = text(.displayTitle)
        summary = text(.summary)
        priority = text(.priority)
        readiness = text(.readiness)
        footprint = container.flatMap { try? $0.decodeIfPresent(Footprint.self, forKey: .footprint) }
        fresh = (container.flatMap { try? $0.decodeIfPresent(Bool.self, forKey: .fresh) }) ?? false
        touchPaths = (container.flatMap { try? $0.decodeIfPresent([String].self, forKey: .touchPaths) }) ?? []
        let ownSurfaces = (container.flatMap { try? $0.decodeIfPresent([String].self, forKey: .liveSurfaces) }) ?? []
        var seenSurfaces: Set<String> = []
        liveSurfaces = (ownSurfaces + (footprint?.liveSurfaces ?? []))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seenSurfaces.insert($0).inserted }
    }

    var isEmpty: Bool {
        circuit == nil && circuitLabel == nil && touchPaths.isEmpty && workKind == nil
    }

    /// Work that runs against live staging or a paid batch, not a build.
    var isLiveRun: Bool { workKind == "live_run" }
}

struct HolyMannaStewardCircuit: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let label: String
    let summary: String
    let open: Int

    init(id: String, label: String, summary: String = "", open: Int = 0) {
        self.id = id
        self.label = label
        self.summary = summary
        self.open = open
    }

    enum CodingKeys: String, CodingKey {
        case id
        case label
        case summary
        case open
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try container.decode(String.self, forKey: .id).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawID.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: container, debugDescription: "empty circuit id")
        }
        id = rawID
        let rawLabel = (try? container.decodeIfPresent(String.self, forKey: .label))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        label = (rawLabel?.isEmpty == false) ? rawLabel! : rawID
        summary = (try? container.decodeIfPresent(String.self, forKey: .summary))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        open = (try? container.decodeIfPresent(Int.self, forKey: .open)) ?? 0
    }
}

struct HolyMannaStewardMissingBlocker: Decodable, Equatable, Identifiable, Sendable {
    let issueID: String
    let blockedBy: String
    let rationale: String

    var id: String { "\(issueID)->\(blockedBy)" }

    enum CodingKeys: String, CodingKey {
        case issueID = "id"
        case blockedBy = "blocked_by"
        case rationale
    }

    init(issueID: String, blockedBy: String, rationale: String) {
        self.issueID = issueID
        self.blockedBy = blockedBy
        self.rationale = rationale
    }
}

struct HolyMannaStewardFinding: Decodable, Equatable, Identifiable, Sendable {
    let kind: String
    let severity: String
    let ids: [String]
    let summary: String

    var id: String { "\(kind):\(ids.joined(separator: ",")):\(summary)" }
}

struct HolyMannaStewardSnapshot: Decodable, Equatable, Sendable {
    let present: Bool
    let fresh: Bool
    let updatedAt: String?
    let model: String?
    let circuits: [HolyMannaStewardCircuit]
    let missingBlockers: [HolyMannaStewardMissingBlocker]
    let findings: [HolyMannaStewardFinding]

    enum CodingKeys: String, CodingKey {
        case present
        case fresh
        case updatedAt = "updated_at"
        case model
        case circuits
        case missingBlockers = "missing_blockers"
        case findings
    }

    init(
        present: Bool = false,
        fresh: Bool = false,
        updatedAt: String? = nil,
        model: String? = nil,
        circuits: [HolyMannaStewardCircuit] = [],
        missingBlockers: [HolyMannaStewardMissingBlocker] = [],
        findings: [HolyMannaStewardFinding] = []
    ) {
        self.present = present
        self.fresh = fresh
        self.updatedAt = updatedAt
        self.model = model
        self.circuits = circuits
        self.missingBlockers = missingBlockers
        self.findings = findings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        present = (try? container.decodeIfPresent(Bool.self, forKey: .present)) ?? false
        fresh = (try? container.decodeIfPresent(Bool.self, forKey: .fresh)) ?? false
        updatedAt = try? container.decodeIfPresent(String.self, forKey: .updatedAt)
        model = try? container.decodeIfPresent(String.self, forKey: .model)
        circuits = (try? container.decodeIfPresent([HolyMannaStewardCircuit].self, forKey: .circuits)) ?? []
        missingBlockers = (try? container.decodeIfPresent([HolyMannaStewardMissingBlocker].self, forKey: .missingBlockers)) ?? []
        findings = (try? container.decodeIfPresent([HolyMannaStewardFinding].self, forKey: .findings)) ?? []
    }

    var signature: String {
        "\(present):\(fresh):\(updatedAt ?? ""):\(circuits.count):\(missingBlockers.count):\(findings.count)"
    }
}

/// A ticket's dispatch staffing (agent-do, `staffing.rs`): who
/// performs it, on which lab, at what level, how its checkout is isolated,
/// and where the plan's author placed it. The same shape carries the
/// authored block (`dispatch`), the core's resolution (`dispatch_resolved`,
/// which adds `model_source`), and the policy defaults under `staffing`.
/// Values stay the core's own words: Holy maps them where it launches and
/// prints the rest as written.
///
/// Decoding never throws, for the reason `HolyMannaTrackChildren` gives: a
/// field that is absent or is not the type the core documents reads as
/// unknown, and the row and the board still decode.
struct HolyMannaDispatch: Decodable, Equatable, Sendable {
    /// `builder`, `reviewer` or `operator`. The core resolves an unset actor
    /// to `builder`.
    let actor: String?
    /// `audit`, `design`, `data_arch`, `feature`, `systems_math`, or `operator`.
    let intent: String?
    /// `codex`, `claude` or `antigravity`.
    let runtime: String?
    /// `flagship` or `fast`.
    let tier: String?
    let model: String?
    /// `explicit`, `staffing_yaml` or `unconfigured`.
    let modelSource: String?
    /// `low`, `med`, `high`, `xhigh` or `max`.
    let level: String?
    /// `worktree` or `checkout`.
    let isolation: String?
    /// The earliest wave the plan's author allows this ticket to launch in.
    let waveHint: Int?
    let rationale: String?

    enum CodingKeys: String, CodingKey {
        case actor
        case intent
        case runtime
        case tier
        case model
        case modelSource = "model_source"
        case level
        case isolation
        case waveHint = "wave_hint"
        case rationale
    }

    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String? {
            let value = container.flatMap { try? $0.decodeIfPresent(String.self, forKey: key) }
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }
        actor = text(.actor)
        intent = text(.intent)
        runtime = text(.runtime)
        tier = text(.tier)
        model = text(.model)
        modelSource = text(.modelSource)
        level = text(.level)
        isolation = text(.isolation)
        // The core refuses a hint below one; a value it would refuse is not a wave.
        waveHint = container.flatMap { try? $0.decodeIfPresent(Int.self, forKey: .waveHint) }
            .flatMap { $0 >= 1 ? $0 : nil }
        rationale = text(.rationale)
    }

    /// True for a block that states nothing this build can read.
    var isEmpty: Bool {
        actor == nil && intent == nil && runtime == nil && tier == nil && model == nil && modelSource == nil
            && level == nil && isolation == nil && waveHint == nil && rationale == nil
    }
}

/// One lab's entry in the core's staffing snapshot: the model each tier
/// resolves to and the lab's default tier, level and isolation.
struct HolyMannaStaffingRuntime: Decodable, Equatable, Sendable {
    let model: String?
    let flagship: String?
    let fast: String?
    let tier: String?
    let level: String?
    let isolation: String?

    enum CodingKeys: String, CodingKey {
        case model
        case flagship
        case fast
        case tier
        case level
        case isolation
    }

    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String? {
            let value = container.flatMap { try? $0.decodeIfPresent(String.self, forKey: key) }
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }
        model = text(.model)
        flagship = text(.flagship)
        fast = text(.fast)
        tier = text(.tier)
        level = text(.level)
        isolation = text(.isolation)
    }

    /// The model staffing.yaml names for a tier on this lab; nil when the
    /// file names none, or the tier is not one the core defines.
    func model(forTier tier: String?) -> String? {
        switch tier ?? self.tier {
        case "flagship": flagship ?? model
        case "fast": fast ?? model
        case nil: model
        default: nil
        }
    }
}

/// `manna state`'s top-level `staffing`: the machine-local policy read from
/// `$AGENT_DO_HOME/manna/staffing.yaml`. A missing file is a valid, empty
/// policy; an unreadable one is `valid == false` with the core's reason.
struct HolyMannaStaffingPolicy: Decodable, Equatable, Sendable {
    let path: String?
    let present: Bool
    let valid: Bool
    let error: String?
    let defaults: HolyMannaDispatch?
    let runtimes: [String: HolyMannaStaffingRuntime]

    enum CodingKeys: String, CodingKey {
        case path
        case present
        case valid
        case error
        case defaults
        case runtimes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try? container.decodeIfPresent(String.self, forKey: .path)
        present = (try? container.decodeIfPresent(Bool.self, forKey: .present)) ?? false
        // Unknown is not invalid: only the core's own `false` raises the notice.
        valid = (try? container.decodeIfPresent(Bool.self, forKey: .valid)) ?? true
        error = try? container.decodeIfPresent(String.self, forKey: .error)
        defaults = try? container.decodeIfPresent(HolyMannaDispatch.self, forKey: .defaults)
        runtimes = (try? container.decodeIfPresent([String: HolyMannaStaffingRuntime].self, forKey: .runtimes)) ?? [:]
    }

    /// The model the policy names for a lab and tier; nil when unconfigured.
    func model(runtime: String, tier: String?) -> String? {
        runtimes[runtime]?.model(forTier: tier)
    }
}

/// The two counts the Board prints from the core's `children` summary
/// (agent-manna `TrackChildren`): `total` is the items, never dreams, whose
/// track edge names the track, and `done` is how many of them are done. The
/// summary's other fields (eligible, next, held, waiting, stall) steer a
/// dispatched worker and are not read here.
///
/// Decoding never throws. The summary is presentation data riding a row the
/// whole board depends on, so a count that is absent or is not a number
/// reads as unknown, and the row and the board still decode.
struct HolyMannaTrackChildren: Decodable, Equatable, Sendable {
    let total: Int?
    let done: Int?

    enum CodingKeys: String, CodingKey {
        case total
        case done
    }

    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        total = container.flatMap { try? $0.decodeIfPresent(Int.self, forKey: .total) }
        done = container.flatMap { try? $0.decodeIfPresent(Int.self, forKey: .done) }
    }
}

struct HolyMannaBlocker: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let status: String
    let title: String
}

struct HolyMannaCommit: Decodable, Equatable, Identifiable, Sendable {
    let sha: String
    let at: String
    let subject: String

    var id: String { "\(sha):\(at)" }
}

struct HolyMannaClaimant: Decodable, Equatable, Sendable {
    let label: String
    let liveness: String
    let attention: String
    let runtime: String?
    let age: String?
    let goal: String?
    let pulse: HolyMannaPulse?
}

struct HolyMannaPulse: Decodable, Equatable, Sendable {
    let status: String?
    let activity: String?
    let latestPrompt: String?
    let updatedAt: String?
    let turns: Int?

    enum CodingKeys: String, CodingKey {
        case status
        case activity
        case latestPrompt = "latest_prompt"
        case updatedAt = "updated_at"
        case turns
    }
}

struct HolyMannaWave: Decodable, Equatable, Identifiable, Sendable {
    let wave: Int
    let items: [HolyMannaBoardItem]

    var id: Int { wave }
}

struct HolyMannaTrack: Decodable, Equatable, Identifiable, Sendable {
    // The core emits a synthetic "(no track)" bucket for untracked items with
    // id: null and status: null; both must stay optional or the whole state
    // payload fails to decode on any board that has untracked items.
    let trackID: String?
    let title: String
    let status: String?
    let items: [HolyMannaBoardItem]

    var id: String { trackID ?? "(no track)" }

    enum CodingKeys: String, CodingKey {
        case trackID = "id"
        case title
        case status
        case items
    }
}

struct HolyMannaPeer: Decodable, Equatable, Identifiable, Sendable {
    let agentID: String
    let alias: String?
    let runtime: String?
    let status: String
    let attention: String
    let age: String?
    let ageSeconds: Int?
    let goal: String?
    let mode: String?
    let phase: String?
    let role: String?
    let paths: [String]
    let holding: [HolyMannaHeldIssue]
    let pulse: HolyMannaPulse?

    enum CodingKeys: String, CodingKey {
        case agentID = "agent_id"
        case alias
        case runtime
        case status
        case attention
        case age
        case ageSeconds = "age_seconds"
        case goal
        case mode
        case phase
        case role
        case paths
        case holding
        case pulse
    }

    var id: String { agentID }
    var displayName: String { alias ?? agentID }
}

struct HolyMannaHeldIssue: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
}

struct HolyMannaCoordination: Decodable, Equatable, Sendable {
    let claims: [HolyMannaCoordClaim]
    let contention: [HolyMannaCoordContention]
    let needs: [HolyMannaCoordNeed]
    let drops: [HolyMannaCoordDrop]

    enum CodingKeys: String, CodingKey {
        case claims
        case contention
        case needs
        case drops
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        claims = try container.decodeIfPresent([HolyMannaCoordClaim].self, forKey: .claims) ?? []
        contention = try container.decodeIfPresent([HolyMannaCoordContention].self, forKey: .contention) ?? []
        needs = try container.decodeIfPresent([HolyMannaCoordNeed].self, forKey: .needs) ?? []
        drops = try container.decodeIfPresent([HolyMannaCoordDrop].self, forKey: .drops) ?? []
    }
}

struct HolyMannaCoordClaim: Decodable, Equatable, Identifiable, Sendable {
    let path: String
    let owner: String
    let ownerAlias: String?
    let ownerStatus: String?
    let reason: String?
    let strength: String?
    let updatedAt: String?
    let stale: Bool
    let contended: Bool

    enum CodingKeys: String, CodingKey {
        case path
        case owner
        case ownerAlias = "owner_alias"
        case ownerStatus = "owner_status"
        case reason
        case strength
        case updatedAt = "updated_at"
        case stale
        case contended
    }

    var id: String { "\(path):\(owner)" }
}

struct HolyMannaCoordContention: Decodable, Equatable, Identifiable, Sendable {
    let paths: [String]
    let owners: [String]

    enum CodingKeys: String, CodingKey {
        case paths
        case path
        case owners
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        paths = try container.decodeIfPresent([String].self, forKey: .paths)
            ?? container.decodeIfPresent(String.self, forKey: .path).map { [$0] }
            ?? []
        owners = try container.decodeIfPresent([String].self, forKey: .owners) ?? []
    }

    var id: String { "\(paths.joined(separator: "|")):\(owners.joined(separator: "|"))" }
}

struct HolyMannaCoordNeed: Decodable, Equatable, Identifiable, Sendable {
    let key: String
    let why: String?
    let owner: String?
    let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case key
        case why
        case owner
        case updatedAt = "updated_at"
    }

    var id: String { key }
}

struct HolyMannaCoordDrop: Decodable, Equatable, Identifiable, Sendable {
    let paths: [String]
    let note: String?
    let owner: String?
    let recipient: String?
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case path
        case note
        case owner
        case recipient = "for"
        case createdAt = "created_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let values = try? container.decode([String].self, forKey: .path) {
            paths = values
        } else if let value = try? container.decode(String.self, forKey: .path) {
            paths = [value]
        } else {
            paths = []
        }
        note = try container.decodeIfPresent(String.self, forKey: .note)
        owner = try container.decodeIfPresent(String.self, forKey: .owner)
        recipient = try container.decodeIfPresent(String.self, forKey: .recipient)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
    }

    var id: String { "\(owner ?? "unknown"):\(paths.joined(separator: "|")):\(note ?? "")" }
}

struct HolyMannaDrift: Decodable, Equatable, Sendable {
    let present: Bool
    let source: String?
    let count: Int
    let generatedAt: String?
    let kinds: [String: Int]
    let findings: [HolyMannaDriftFinding]

    enum CodingKeys: String, CodingKey {
        case present
        case source
        case count
        case generatedAt = "generated_at"
        case kinds
        case findings
    }
}

struct HolyMannaDriftFinding: Decodable, Equatable, Sendable {
    let kind: String
    let issueID: String?
    let detail: String?
    let evidence: String?
    let proposedFix: String?

    enum CodingKeys: String, CodingKey {
        case kind
        case issueID = "issue_id"
        case detail
        case evidence
        case proposedFix = "proposed_fix"
    }
}

struct HolyMannaGitSummary: Decodable, Equatable, Sendable {
    let branch: String?
    let head: String?
    let dirtyPaths: Int
    let isRepo: Bool

    enum CodingKeys: String, CodingKey {
        case branch
        case head
        case dirtyPaths = "dirty_paths"
        case isRepo = "is_repo"
    }
}

struct HolyMannaBoardMetadata: Decodable, Equatable, Sendable {
    let boardID: String?
    let workflow: String?
    let path: String?
    let handoffDir: String?
    let orderCount: Int?
    let issuesModifiedAt: String?

    enum CodingKeys: String, CodingKey {
        case boardID = "board_id"
        case workflow
        case path
        case handoffDir = "handoff_dir"
        case orderCount = "order_count"
        case issuesModifiedAt = "issues_modified_at"
    }
}

struct HolyMannaEstatePayload: Decodable, Equatable, Sendable {
    let generatedAt: String
    let boards: [HolyMannaEstateBoard]
    let count: Int
    let registry: String
    let totals: HolyMannaEstateTotals
    let building: Int

    enum CodingKeys: String, CodingKey {
        case generatedAt = "generated_at"
        case boards
        case count
        case registry
        case totals
        case building
    }
}

struct HolyMannaEstateBoard: Decodable, Equatable, Identifiable, Sendable {
    let name: String
    let root: String
    let exists: Bool
    let total: Int
    let statusCounts: [String: Int]
    let dreams: Int
    let decisions: Int
    let driftCount: Int
    let driftGeneratedAt: String?
    let latestUpdate: String?
    let coord: HolyMannaEstateCoord
    let slug: String
    let url: String
    private let explicitBoardID: String?
    private let reports: HolyMannaEstateBoardReports?

    enum CodingKeys: String, CodingKey {
        case name
        case root
        case exists
        case total
        case statusCounts = "status_counts"
        case dreams
        case decisions
        case driftCount = "drift_count"
        case driftGeneratedAt = "drift_generated_at"
        case latestUpdate = "latest_update"
        case coord
        case slug
        case url
        case explicitBoardID = "board_id"
        case reports
    }

    var id: String { root }
    var needsYou: Int { coord.needsYou }
    var activeCount: Int { statusCounts["active", default: 0] }
    var boardID: String? {
        [explicitBoardID, reports?.boardID]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    static func synthesized(boardID: String?, name: String, root: String) -> Self {
        .init(
            name: name,
            root: root,
            exists: true,
            total: 0,
            statusCounts: [:],
            dreams: 0,
            decisions: 0,
            driftCount: 0,
            driftGeneratedAt: nil,
            latestUpdate: nil,
            coord: .init(attention: [:], needsYou: 0, working: 0, here: 0, gone: 0),
            slug: name,
            url: "/\(name)",
            explicitBoardID: boardID,
            reports: nil
        )
    }
}

private struct HolyMannaEstateBoardReports: Decodable, Equatable, Sendable {
    let boardID: String?

    enum CodingKeys: String, CodingKey {
        case boardID = "board_id"
    }

    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        boardID = container.flatMap { try? $0.decodeIfPresent(String.self, forKey: .boardID) }
    }
}

// MARK: - Federation

/// Target address of a portable cross-board relation (`manna://<board-id>/<issue-id>`).
struct HolyMannaFederationURI: Equatable, Hashable, Sendable {
    let rawValue: String
    let boardID: String
    let issueID: String

    init?(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("manna://") else { return nil }
        let remainder = trimmed.dropFirst("manna://".count)
        let parts = remainder.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let boardID = String(parts[0])
        let issueID = String(parts[1])
        guard Self.isValidBoardID(boardID), HolyMannaLink.isIdentifier(issueID) else { return nil }
        self.rawValue = trimmed
        self.boardID = boardID
        self.issueID = issueID
    }

    static func isValidBoardID(_ value: String) -> Bool {
        guard value.hasPrefix("mb-") else { return false }
        let body = value.dropFirst(3)
        guard body.count >= 6 else { return false }
        return body.allSatisfy { ($0.isASCII && $0.isNumber) || ($0 >= "a" && $0 <= "f") }
    }
}

struct HolyMannaFederationResolvedIssue: Decodable, Equatable, Sendable {
    let id: String
    let title: String
    let status: String
    let rowSHA256: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case status
        case rowSHA256 = "row_sha256"
    }
}

struct HolyMannaFederationResolution: Decodable, Equatable, Sendable {
    let state: String
    let replicas: Int?
    let boardRoot: String?
    let boardName: String?
    let issue: HolyMannaFederationResolvedIssue?
    let detail: String?

    enum CodingKeys: String, CodingKey {
        case state
        case replicas
        case boardRoot = "board_root"
        case boardName = "board_name"
        case issue
        case detail
    }
}

struct HolyMannaFederationRelation: Decodable, Equatable, Sendable {
    let from: String
    let kind: String
    let to: String
    let target: HolyMannaFederationURI?
    let hint: String?
    let resolution: HolyMannaFederationResolution?
    let reciprocity: String?

    enum CodingKeys: String, CodingKey {
        case from
        case kind
        case to
        case hint
        case resolution
        case reciprocity
    }

    init(
        from: String,
        kind: String,
        to: String,
        hint: String? = nil,
        resolution: HolyMannaFederationResolution? = nil,
        reciprocity: String? = nil
    ) {
        self.from = from
        self.kind = kind
        self.to = to
        self.target = HolyMannaFederationURI(to)
        self.hint = hint
        self.resolution = resolution
        self.reciprocity = reciprocity
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        from = try container.decode(String.self, forKey: .from)
        kind = try container.decode(String.self, forKey: .kind)
        to = try container.decode(String.self, forKey: .to)
        target = HolyMannaFederationURI(to)
        hint = try? container.decodeIfPresent(String.self, forKey: .hint)
        resolution = try? container.decodeIfPresent(HolyMannaFederationResolution.self, forKey: .resolution)
        reciprocity = try? container.decodeIfPresent(String.self, forKey: .reciprocity)
    }
}

struct HolyMannaFederationRelationList: Decodable, Equatable, Sendable {
    let relations: [HolyMannaFederationRelation]

    init(from decoder: Decoder) throws {
        var unkeyed = try? decoder.unkeyedContainer()
        var parsed: [HolyMannaFederationRelation] = []
        while unkeyed?.isAtEnd == false {
            if let relation = try? unkeyed?.decode(HolyMannaFederationRelation.self) {
                parsed.append(relation)
            } else {
                _ = try? unkeyed?.decode(HolyMannaIgnoredJSON.self)
            }
        }
        relations = parsed
    }
}

private struct HolyMannaIgnoredJSON: Decodable {}

/// Top-level `federation` object on `manna state --json`.
struct HolyMannaFederationSummary: Decodable, Equatable, Sendable {
    let enabled: Bool
    let boardID: String?
    let relations: [HolyMannaFederationRelation]

    enum CodingKeys: String, CodingKey {
        case enabled
        case boardID = "board_id"
        case relations
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let explicitID = (try? container.decodeIfPresent(String.self, forKey: .boardID))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        boardID = explicitID?.isEmpty == false ? explicitID : nil
        enabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? (boardID != nil)
        relations = (try? container.decodeIfPresent(HolyMannaFederationRelationList.self, forKey: .relations))?.relations ?? []
    }
}

/// Distinguishes primary `.git`-directory repositories from `.git`-file
/// linked worktrees and reads `.manna/federation.yaml` board IDs when needed.
struct HolyMannaBoardCheckoutInspector: Sendable {
    enum CheckoutKind: Int, Comparable, Equatable, Sendable {
        /// Canonical primary repository checkout (`.git` is a directory).
        case primaryGitDirectory = 0
        /// Unverified / remote / non-git directory outside known worktree paths.
        case unknown = 1
        /// Linked Git worktree checkout (`.git` is a regular `gitdir:` file,
        /// or path sits under `.dev/worktrees/` or `.git/worktrees/`).
        case gitFileWorktree = 2

        static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    var checkoutKind: @Sendable (_ root: String, _ remoteHost: String?) -> CheckoutKind
    var federationBoardID: @Sendable (_ root: String, _ remoteHost: String?) -> String?
    var primaryCheckoutRoot: @Sendable (_ root: String, _ remoteHost: String?) -> String?

    static let live = Self(
        checkoutKind: liveCheckoutKind,
        federationBoardID: liveFederationBoardID,
        primaryCheckoutRoot: livePrimaryCheckoutRoot
    )

    static func looksLikeWorktreePath(_ root: String) -> Bool {
        root.contains("/.dev/worktrees/") || root.contains("/.git/worktrees/")
    }

    static func parseManifestBoardID(_ yaml: String) -> String? {
        for rawLine in yaml.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("board_id:") else { continue }
            var value = line.dropFirst("board_id:".count).trimmingCharacters(in: .whitespaces)
            if (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
                value = String(value.dropFirst().dropLast())
            }
            if HolyMannaFederationURI.isValidBoardID(value) {
                return value
            }
        }
        return nil
    }

    private static func liveCheckoutKind(root: String, remoteHost: String?) -> CheckoutKind {
        guard remoteHost == nil else {
            return looksLikeWorktreePath(root) ? .gitFileWorktree : .unknown
        }
        let gitPath = URL(fileURLWithPath: root).appendingPathComponent(".git", isDirectory: false).path
        if let attrs = try? FileManager.default.attributesOfItem(atPath: gitPath),
           let type = attrs[.type] as? FileAttributeType {
            if type == .typeDirectory { return .primaryGitDirectory }
            if type == .typeRegular { return .gitFileWorktree }
        }
        return looksLikeWorktreePath(root) ? .gitFileWorktree : .unknown
    }

    private static func liveFederationBoardID(root: String, remoteHost: String?) -> String? {
        guard remoteHost == nil else { return nil }
        let manifestURL = URL(fileURLWithPath: root)
            .appendingPathComponent(".manna", isDirectory: true)
            .appendingPathComponent("federation.yaml", isDirectory: false)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: manifestURL.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = (attrs[.size] as? NSNumber)?.intValue,
              size <= 512 * 1_024,
              let text = try? String(contentsOf: manifestURL, encoding: .utf8) else {
            return nil
        }
        return parseManifestBoardID(text)
    }

    /// When `root` is a local `.git`-file worktree, follow `gitdir` -> `commondir`
    /// back to the primary repository root if it carries `.manna`.
    private static func livePrimaryCheckoutRoot(root: String, remoteHost: String?) -> String? {
        guard remoteHost == nil else { return nil }
        let rootURL = URL(fileURLWithPath: root)
        let gitURL = rootURL.appendingPathComponent(".git", isDirectory: false)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: gitURL.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let gitText = try? String(contentsOf: gitURL, encoding: .utf8) else {
            return nil
        }
        let trimmed = gitText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("gitdir:") else { return nil }
        let rawGitDir = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        guard !rawGitDir.isEmpty else { return nil }
        let adminURL = (rawGitDir.hasPrefix("/")
            ? URL(fileURLWithPath: rawGitDir)
            : rootURL.appendingPathComponent(rawGitDir)).standardizedFileURL
        let commonDirFile = adminURL.appendingPathComponent("commondir", isDirectory: false)
        guard let rawCommon = try? String(contentsOf: commonDirFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawCommon.isEmpty else {
            return nil
        }
        let commonURL = (rawCommon.hasPrefix("/")
            ? URL(fileURLWithPath: rawCommon)
            : adminURL.appendingPathComponent(rawCommon)).standardizedFileURL
        guard commonURL.lastPathComponent == ".git" else { return nil }
        let primaryURL = commonURL.deletingLastPathComponent().standardizedFileURL
        guard HolyMannaBoardContext.localBoardExists(primaryURL.path) else { return nil }
        return primaryURL.path
    }
}

struct HolyMannaEstateCoord: Decodable, Equatable, Sendable {
    let attention: [String: Int]
    let needsYou: Int
    let working: Int
    let here: Int
    let gone: Int

    enum CodingKeys: String, CodingKey {
        case attention
        case needsYou = "needs_you"
        case working
        case here
        case gone
    }
}

struct HolyMannaEstateTotals: Decodable, Equatable, Sendable {
    let needsYou: Int
    let working: Int
    let here: Int

    enum CodingKeys: String, CodingKey {
        case needsYou = "needs_you"
        case working
        case here
    }
}

struct HolyMannaAsk: Equatable, Identifiable, Sendable {
    enum Target: Equatable, Sendable {
        case item(String)
        case peer(String)
        case sheet(HolyMannaBoardSheet)
    }

    let id: String
    let kind: String
    let title: String
    let detail: String?
    let verb: String
    let target: Target
    let action: HolyMannaMutation?

    /// app.js VERB_RANK: the inbox's order of urgency.
    static let verbRank = ["grant", "fix", "rule", "split", "close", "apply", "sync", "fix doc", "read", "launch"]

    /// The item a rule ask is about, when it is one.
    var itemID: String? {
        if case let .item(id) = target { return id }
        return nil
    }
}

struct HolyMannaBlockerEdge: Equatable, Hashable, Sendable {
    let issueID: String
    let blockerID: String
}

enum HolyMannaMutation: Equatable, Identifiable, Sendable {
    case claim(String)
    case done(String)
    case abandon(String)
    case close(String)
    case promote(String)
    case parkAsDream(String)
    case delete(String)
    case block(issueID: String, blockerID: String)
    case unblock(issueID: String, blockerID: String)
    case applyBlockers([HolyMannaBlockerEdge])
    case removeBlockers([HolyMannaBlockerEdge])
    case sync
    case fix

    var id: String {
        switch self {
        case let .claim(id): "claim:\(id)"
        case let .done(id): "done:\(id)"
        case let .abandon(id): "abandon:\(id)"
        case let .close(id): "close:\(id)"
        case let .promote(id): "promote:\(id)"
        case let .parkAsDream(id): "parkAsDream:\(id)"
        case let .delete(id): "delete:\(id)"
        case let .block(issueID, blockerID): "block:\(issueID):\(blockerID)"
        case let .unblock(issueID, blockerID): "unblock:\(issueID):\(blockerID)"
        case let .applyBlockers(edges):
            "applyBlockers:" + edges.map { "\($0.issueID)->\($0.blockerID)" }.joined(separator: ",")
        case let .removeBlockers(edges):
            "removeBlockers:" + edges.map { "\($0.issueID)->\($0.blockerID)" }.joined(separator: ",")
        case .sync: "sync"
        case .fix: "fix"
        }
    }

    /// The word the action row prints inside brackets.
    var verb: String {
        switch self {
        case .claim: "claim"
        case .done: "done"
        case .abandon: "abandon"
        case .close: "close"
        case .promote: "promote"
        case .parkAsDream: "park as dream"
        case .delete: "delete"
        case let .block(_, blockerID): "block \(HolyMannaBoardPresentation.shortID(blockerID))"
        case let .unblock(_, blockerID): "unblock \(HolyMannaBoardPresentation.shortID(blockerID))"
        case let .applyBlockers(edges):
            edges.count == 1 ? "apply 1 blocker" : "apply \(edges.count) blockers"
        case let .removeBlockers(edges):
            edges.count == 1 ? "unblock 1 edge" : "unblock \(edges.count) edges"
        case .sync: "sync"
        case .fix: "apply"
        }
    }

    var label: String {
        switch self {
        case .claim: "Claim"
        case .done: "Mark done"
        case .abandon: "Release claim"
        case .close: "Close landed item"
        case .promote: "Promote to item"
        case .parkAsDream: "Park as dream"
        case .delete: "Delete dream"
        case .block: "Add blocker"
        case .unblock: "Remove blocker"
        case let .applyBlockers(edges):
            edges.count == 1 ? "Apply suggested blocker" : "Apply \(edges.count) suggested blockers"
        case let .removeBlockers(edges):
            edges.count == 1 ? "Remove unneeded blocker" : "Remove \(edges.count) unneeded blockers"
        case .sync: "Sync handoffs"
        case .fix: "Apply safe repairs"
        }
    }

    var confirmationTitle: String {
        switch self {
        case .claim: "Claim this item?"
        case .done: "Mark this item done?"
        case .abandon: "Release this claim?"
        case .close: "Mark this landed item done?"
        case .promote: "Promote this dream to an item?"
        case .parkAsDream: "Park this item as a dream?"
        case .delete: "Delete this dream permanently?"
        case .block: "Add this blocker?"
        case .unblock: "Remove this blocker?"
        case let .applyBlockers(edges):
            edges.count == 1 ? "Apply Board Steward's blocker?" : "Apply \(edges.count) Board Steward blockers?"
        case let .removeBlockers(edges):
            edges.count == 1 ? "Remove this unneeded blocker?" : "Remove \(edges.count) unneeded blockers?"
        case .sync: "Regenerate handoff presentation?"
        case .fix: "Apply Manna's safe repairs?"
        }
    }

    var confirmationDetail: String {
        let command = commands.map { "agent-do \($0.joined(separator: " "))" }.joined(separator: "\nthen ")
        if completionItemID != nil {
            return "Holy will request completion through Manna:\n\(command)"
        }
        return "Holy will run the real Manna CLI under its own durable actor identity:\n\(command)"
    }

    var completionItemID: String? {
        switch self {
        case let .done(id), let .close(id): id
        default: nil
        }
    }

    var isDestructive: Bool {
        if case .delete = self { return true }
        return false
    }

    var commands: [[String]] {
        switch self {
        case let .claim(id): [["manna", "claim", id]]
        case let .done(id): [["manna", "done", id]]
        case let .abandon(id): [["manna", "abandon", id]]
        case let .close(id): [["manna", "done", id]]
        case let .promote(id): [["manna", "update", id, "--type", "item"]]
        case let .parkAsDream(id): [["manna", "update", id, "--type", "dream"]]
        case let .delete(id): [["manna", "delete", id]]
        case let .block(issueID, blockerID): [["manna", "block", issueID, blockerID]]
        case let .unblock(issueID, blockerID): [["manna", "unblock", issueID, blockerID]]
        case let .applyBlockers(edges):
            edges.map { ["manna", "block", $0.issueID, $0.blockerID] }
        case let .removeBlockers(edges):
            edges.map { ["manna", "unblock", $0.issueID, $0.blockerID] }
        case .sync: [["manna", "sync"]]
        case .fix: [["manna", "reconcile", "--fix", "--json"]]
        }
    }
}
