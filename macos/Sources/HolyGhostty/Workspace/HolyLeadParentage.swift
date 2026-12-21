import Foundation

/// Which Lead each Manna worker belongs to. The one owner of that
/// answer: the Crown layout, the row's Assign to Lead menu and Board launches
/// all read it here.
///
/// Station tokens survive conversation changes; legacy identities still match.
/// A retired token (no live Lead matches anywhere) hands off only to the same
/// host/repository's sole Lead, or its sole non-dormant Lead. Ambiguous matches
/// and explicit `none` stay unassigned. Untagged workers retain the repository's
/// most recently active Lead, based on agent activity, never pane selection.
@MainActor
struct HolyLeadParentage {
    /// The stored choice of no Lead. It never falls back to a repository.
    nonisolated static let unassignedToken = "none"
    /// A Lead this quiet, with no workers, does not compete for a launch.
    static let dormancyThreshold: TimeInterval = 2 * 60 * 60

    struct Choice: Equatable {
        let title: String
        let token: String
        let isCurrent: Bool
    }

    @MainActor
    private struct Repository: Hashable {
        let host: String
        let root: String

        init?(host: String, directory: String?) {
            guard let root = HolyRosterSections.canonicalRepoRoot(directory) else { return nil }
            self.host = host
            self.root = root
        }

        init?(_ session: HolySession) {
            self.init(host: HolyLeadParentage.host(of: session),
                      directory: session.gitSnapshot?.repositoryRoot ?? session.workingDirectory)
        }
    }

    let leads: [HolySession]
    private(set) var workersByLead: [UUID: [HolySession]] = [:]
    private(set) var unassignedWorkers: [HolySession] = []
    private var leadByWorker: [UUID: UUID] = [:]

    /// Keeps the order of `sessions` in every list it produces.
    init(_ sessions: [HolySession]) {
        leads = sessions.filter(\.isLeadSession)
        var fallbackOwner: [Repository: HolySession] = [:]
        for lead in leads {
            guard let repository = Repository(lead) else { continue }
            if let held = fallbackOwner[repository], Self.lastActivity(of: held) >= Self.lastActivity(of: lead) { continue }
            fallbackOwner[repository] = lead
        }
        var retiredWorkers: [HolySession] = []
        for worker in sessions where Self.isWorker(worker) {
            let repository = Repository(worker)
            let owner: HolySession?
            if let token = worker.parentLead {
                guard token.lowercased() != Self.unassignedToken else { continue }
                owner = lead(matching: token, host: Self.host(of: worker), repository: repository)
                if owner == nil && !leads.contains(where: { Self.matches(token, lead: $0) }) {
                    retiredWorkers.append(worker)
                }
            } else {
                owner = repository.flatMap { fallbackOwner[$0] }
            }
            if let owner {
                leadByWorker[worker.id] = owner.id
            }
        }

        // Resolve existing partnerships before dormancy. A quiet Lead with
        // workers is still in use, regardless of the input session order.
        let now = Date.now
        var retiredOwner: [Repository: HolySession] = [:]
        for repository in fallbackOwner.keys {
            let candidates = leads.filter { Repository($0) == repository }
            let eligible = candidates.count == 1 ? candidates : candidates.filter { !isDormant($0, at: now) }
            if eligible.count == 1 { retiredOwner[repository] = eligible[0] }
        }
        for worker in retiredWorkers {
            if let owner = Repository(worker).flatMap({ retiredOwner[$0] }) {
                leadByWorker[worker.id] = owner.id
            }
        }
        for worker in sessions where Self.isWorker(worker) {
            if let ownerID = leadByWorker[worker.id] {
                workersByLead[ownerID, default: []].append(worker)
            } else {
                unassignedWorkers.append(worker)
            }
        }
    }

    static func isWorker(_ session: HolySession) -> Bool {
        !session.isLeadSession && session.assignedMannaItemID != nil
    }

    /// When this Lead's agent last reported a lifecycle event. Showing a pane
    /// and every git change also advance `activityAt`, so it stands in only for
    /// a Lead whose agent has reported nothing.
    static func lastActivity(of lead: HolySession) -> Date {
        lead.agentStateEnvelope?.occurredAt ?? lead.activityAt
    }

    /// The terminal station persists through `/new`, `/clear`, and account
    /// reloads. Unrepresentable socket paths/names use the legacy identity.
    static func stationToken(for lead: HolySession) -> String? {
        guard let tmux = lead.record.launchSpec.tmux?.normalized,
              let sessionName = tmux.sessionName else { return nil }
        let socket = tmux.socketName ?? HolySessionTmuxSpec.defaultSocketName
        let token = "tmux:\(socket):\(sessionName)"
        return HolyTmuxSessionMetadataCodec.isValidParentLead(token) ? token : nil
    }

    /// Prefer durable station identity, then a valid conversation identity,
    /// then the local row UUID. Every emitted token satisfies the wire codec.
    static func token(for lead: HolySession) -> String {
        if let station = stationToken(for: lead) { return station }
        if let identity = lead.harnessSessionID, HolyTmuxSessionMetadataCodec.isValidParentLead(identity) {
            return identity
        }
        return lead.id.uuidString.lowercased()
    }

    static func matches(_ token: String, lead: HolySession) -> Bool {
        // Station names are case-sensitive and must not enter the legacy
        // identity matcher's truncated-hex conversation matching.
        if token.lowercased().hasPrefix("tmux:") { return stationToken(for: lead) == token }
        return lead.id.uuidString.caseInsensitiveCompare(token) == .orderedSame
            || HolyHarnessSessionIdentity.matches(lead.harnessSessionID, token)
    }

    /// One Lead or nil: repository on this host, then this host, then all
    /// hosts. Multiple matches at the closest scope never pick a sibling.
    private func lead(matching token: String, host: String, repository: Repository?) -> HolySession? {
        guard token.lowercased() != Self.unassignedToken else { return nil }
        let matching = leads.filter { Self.matches(token, lead: $0) }
        let sameHost = matching.filter { Self.host(of: $0) == host }
        if let repository {
            let sameRepository = sameHost.filter { Repository($0) == repository }
            if sameRepository.count == 1 { return sameRepository[0] }
        }
        if sameHost.count == 1 { return sameHost[0] }
        return matching.count == 1 ? matching[0] : nil
    }

    private static func host(of session: HolySession) -> String {
        host(session.record.launchSpec.transport.normalized.sshDestination)
    }

    private static func host(_ sshDestination: String?) -> String { sshDestination ?? "local" }

    // MARK: Board launches

    /// The parent a Board launch stamps on its worker: the live Lead appointed
    /// to the item, else the repository's only Lead that is in use. Several in
    /// use is a question for the operator, so the worker starts unassigned.
    /// Nil when the repository has no Lead: the worker stays untagged.
    func launchToken(appointedLead: String?, boardRoot: String?, remoteHost: String?, now: Date = .now) -> String? {
        let host = Self.host(remoteHost)
        let repository = Repository(host: host, directory: boardRoot)
        if let appointedLead, let lead = lead(matching: appointedLead, host: host, repository: repository) {
            return Self.token(for: lead)
        }
        guard let repository else { return nil }
        let candidates = leads.filter { Repository($0) == repository }
        guard candidates.count > 1 else { return candidates.first.map(Self.token) }
        let inUse = candidates.filter { !isDormant($0, at: now) }
        return inUse.count == 1 ? Self.token(for: inUse[0]) : Self.unassignedToken
    }

    private func isDormant(_ lead: HolySession, at now: Date) -> Bool {
        if leadByWorker.values.contains(lead.id) { return false }
        if let state = lead.agentStateEnvelope?.lifecycle, [.working, .needsUser].contains(state) { return false }
        return now.timeIntervalSince(Self.lastActivity(of: lead)) > Self.dormancyThreshold
    }

    // MARK: Assign to Lead

    /// The Leads a worker's menu offers, its own repository's first. Empty for
    /// any row that is not a worker.
    func choices(for worker: HolySession) -> [Choice] {
        guard Self.isWorker(worker) else { return [] }
        let repository = Repository(worker)
        let near = leads.filter { repository != nil && Repository($0) == repository }
        let nearIDs = Set(near.map(\.id))
        let current = leadByWorker[worker.id]
        return (near + leads.filter { !nearIDs.contains($0.id) }).map { lead in
            Choice(title: Self.title(of: lead), token: Self.token(for: lead), isCurrent: lead.id == current)
        }
    }

    /// Two Leads in one repository share its name; the note tells them apart.
    private static func title(of lead: HolySession) -> String {
        let name = HolySessionRosterOrdering.primaryTitle(for: lead)
        let note = (lead.note ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return note.isEmpty ? name : "\(name) · \(note)"
    }
}
