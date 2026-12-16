import Foundation

/// Which Lead each Manna worker belongs to. The one owner of that
/// answer: the Crown layout, the row's Assign to Lead menu and Board launches
/// all read it here.
///
/// A worker that names its parent Lead stays with that Lead. When the Lead is
/// gone the worker is unassigned; a sibling Lead in the same repository never
/// inherits it. Only an untagged worker falls back to its repository, and the
/// fallback reads what each Lead's agent did last, so a click moves nobody.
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
        for worker in sessions where Self.isWorker(worker) {
            let owner: HolySession?
            if let token = worker.parentLead {
                owner = lead(matching: token, host: Self.host(of: worker))
            } else {
                owner = Repository(worker).flatMap { fallbackOwner[$0] }
            }
            if let owner {
                workersByLead[owner.id, default: []].append(worker)
                leadByWorker[worker.id] = owner.id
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

    /// The name a worker carries for this Lead. A conversation identity means
    /// the same Lead on every Mac; a row UUID names it only on this one.
    static func token(for lead: HolySession) -> String {
        if let identity = lead.harnessSessionID, HolyTmuxSessionMetadataCodec.isValidParentLead(identity) {
            return identity
        }
        return lead.id.uuidString.lowercased()
    }

    static func matches(_ token: String, lead: HolySession) -> Bool {
        lead.id.uuidString.caseInsensitiveCompare(token) == .orderedSame
            || HolyHarnessSessionIdentity.matches(lead.harnessSessionID, token)
    }

    /// One Lead or nil: the worker's own host first, then every host. Two
    /// matches are ambiguity, never permission to pick the first.
    private func lead(matching token: String, host: String) -> HolySession? {
        guard token.lowercased() != Self.unassignedToken else { return nil }
        let matching = leads.filter { Self.matches(token, lead: $0) }
        let sameHost = matching.filter { Self.host(of: $0) == host }
        let candidates = sameHost.isEmpty ? matching : sameHost
        return candidates.count == 1 ? candidates[0] : nil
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
        if let appointedLead, let lead = lead(matching: appointedLead, host: host) {
            return Self.token(for: lead)
        }
        guard let repository = Repository(host: host, directory: boardRoot) else { return nil }
        let candidates = leads.filter { Repository($0) == repository }
        guard candidates.count > 1 else { return candidates.first.map(Self.token) }
        let inUse = candidates.filter { !isDormant($0, at: now) }
        return inUse.count == 1 ? Self.token(for: inUse[0]) : Self.unassignedToken
    }

    private func isDormant(_ lead: HolySession, at now: Date) -> Bool {
        if workersByLead[lead.id] != nil { return false }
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
