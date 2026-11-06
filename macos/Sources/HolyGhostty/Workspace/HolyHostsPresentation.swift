import Combine
import Foundation

/// Which connection a Hosts list belongs to.
enum HolyHostsScope: Hashable, Sendable {
    case local
    case remote(UUID)
}

/// One row of the Hosts list, with everything the view draws derived once.
/// A display title runs several regular expressions and a path parse, so the
/// view never asks a session for one while it scrolls.
struct HolyHostsRow: Identifiable, Equatable {
    let session: HolyDiscoveredTmuxSession
    let title: String
    let detail: String
    let activity: String
    let location: String
    /// Lowercased text the search field matches: project, agent, task and
    /// session labels, plus where the session lives.
    let searchText: String

    var id: String { session.id }
    var runtime: HolySessionRuntime? { session.runtime }

    init(_ session: HolyDiscoveredTmuxSession) {
        self.session = session
        title = session.hostsDisplayTitle
        detail = Self.detailText(for: session)
        activity = session.connectionRosterSummary
        location = session.gitSummary.map { "\($0.branchDisplayName) · \($0.syncStatusText)" }
            ?? session.tmuxServerSummary
        searchText = [
            title,
            session.displayTitle,
            session.sessionName,
            session.runtime?.displayName,
            session.taskTitle,
            session.taskSource,
            session.objective,
            session.workingDirectory,
            session.gitSummary?.repositoryName,
            session.gitSummary?.branchDisplayName,
            session.hostLabel,
            session.tmuxServerSummary,
        ]
        .compactMap { $0 }
        .joined(separator: "\n")
        .lowercased()
    }

    private static func detailText(for session: HolyDiscoveredTmuxSession) -> String {
        if let detail = session.unclassifiedHostsDetail { return detail }
        for candidate in [session.taskTitle, session.objective] {
            if let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text
            }
        }
        return session.subtitle
    }

    func matches(_ needle: String) -> Bool {
        needle.isEmpty || searchText.contains(needle)
    }

    /// Runtime, then title, then identity. Applied only when a list is first
    /// filled or the user asks for it; a row never moves on its own.
    static func listOrder(_ lhs: HolyHostsRow, _ rhs: HolyHostsRow) -> Bool {
        let lhsRank = runtimeRank(lhs.runtime), rhsRank = runtimeRank(rhs.runtime)
        if lhsRank != rhsRank { return lhsRank < rhsRank }
        let comparison = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
        if comparison != .orderedSame { return comparison == .orderedAscending }
        return lhs.id < rhs.id
    }

    private static func runtimeRank(_ runtime: HolySessionRuntime?) -> Int {
        switch runtime {
        case .claude: return 0
        case .codex: return 1
        case .opencode: return 2
        case .shell: return 3
        case nil: return 4
        }
    }
}

/// What a refresh of one connection is doing, and how the last one ended.
struct HolyHostsActivity: Equatable {
    var isBusy = false
    var progress: HolyHostsDiscoveryProgress?
    var error: String?
    /// When a refresh last finished with at least one tmux server answering.
    var lastCompletedAt: Date?
}

/// What the Hosts sheet shows.
///
/// Kept apart from `HolyWorkspaceStore` so a discovery publication repaints
/// the sheet and nothing else. The roster and every other workspace view
/// observe the store; when discovery state lived there, each inspected session
/// invalidated all of them.
///
/// Rows hold their place. A refresh updates a row where it stands, drops a row
/// whose session is gone, and adds a new session at the end. Only filling an
/// empty list or an explicit sort orders them.
@MainActor
final class HolyHostsPresentation: ObservableObject {
    @Published private(set) var rows: [HolyHostsScope: [HolyHostsRow]] = [:]
    @Published private(set) var statuses: [String: HolyHostsRowStatus] = [:]
    @Published private(set) var activity: [HolyHostsScope: HolyHostsActivity] = [:]
    @Published private(set) var bulkRestore: HolyHostsBulkRestore?
    @Published private(set) var remoteHosts: [HolyRemoteHostRecord] = []
    @Published private(set) var importMessage: String?
    @Published var selection: Set<String> = []

    /// Row publications since launch, for measuring refresh pressure.
    private(set) var rowPublicationCount = 0

    private var sessionsByScope: [HolyHostsScope: [HolyDiscoveredTmuxSession]] = [:]

    // MARK: Inventory

    func sessions(for scope: HolyHostsScope) -> [HolyDiscoveredTmuxSession] {
        sessionsByScope[scope] ?? []
    }

    func rows(for scope: HolyHostsScope) -> [HolyHostsRow] {
        rows[scope] ?? []
    }

    func status(for rowID: String) -> HolyHostsRowStatus {
        statuses[rowID] ?? .needsViewer
    }

    func activity(for scope: HolyHostsScope) -> HolyHostsActivity {
        activity[scope] ?? .init()
    }

    func containsRow(_ rowID: String) -> Bool {
        rows.values.contains { $0.contains { $0.id == rowID } }
    }

    /// Replaces one connection's inventory. Publishes only what a list would
    /// draw differently: an observation time is not a change. Returns the rows
    /// that left the list, so their owner can drop what it kept about them.
    @discardableResult
    func setSessions(_ sessions: [HolyDiscoveredTmuxSession], for scope: HolyHostsScope) -> [String] {
        sessionsByScope[scope] = sessions
        let existing = rows[scope] ?? []
        var incoming = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var next: [HolyHostsRow] = []
        next.reserveCapacity(incoming.count)
        var removed: [String] = []
        var changed = false

        for row in existing {
            guard let session = incoming.removeValue(forKey: row.id) else {
                removed.append(row.id)
                changed = true
                continue
            }
            if session.hasSameDisplay(as: row.session) {
                next.append(row)
            } else {
                next.append(HolyHostsRow(session))
                changed = true
            }
        }
        if !incoming.isEmpty {
            next.append(contentsOf: incoming.values.map(HolyHostsRow.init).sorted(by: HolyHostsRow.listOrder))
            changed = true
        }

        guard changed else { return [] }
        rows[scope] = next
        rowPublicationCount += 1
        forgetRows(removed)
        return removed
    }

    @discardableResult
    func removeScope(_ scope: HolyHostsScope) -> [String] {
        let removed = rows(for: scope).map(\.id)
        sessionsByScope[scope] = nil
        if rows[scope] != nil { rows[scope] = nil }
        if activity[scope] != nil { activity[scope] = nil }
        forgetRows(removed)
        return removed
    }

    /// A row that left the list is no longer selected and offers no action.
    private func forgetRows(_ removed: [String]) {
        guard !removed.isEmpty else { return }
        if !selection.isDisjoint(with: removed) { selection.subtract(removed) }
        if removed.contains(where: { statuses[$0] != nil }) {
            let gone = Set(removed)
            statuses = statuses.filter { !gone.contains($0.key) }
        }
    }

    /// The one moment rows may move: the user opened the list or asked for a
    /// refresh, and gets it in order.
    func sortRows(for scope: HolyHostsScope) {
        guard let current = rows[scope] else { return }
        let sorted = current.sorted(by: HolyHostsRow.listOrder)
        guard sorted.map(\.id) != current.map(\.id) else { return }
        rows[scope] = sorted
        rowPublicationCount += 1
    }

    func sortAllRows() {
        for scope in rows.keys { sortRows(for: scope) }
    }

    // MARK: Activity

    func updateActivity(for scope: HolyHostsScope, _ update: (inout HolyHostsActivity) -> Void) {
        let current = activity(for: scope)
        var next = current
        update(&next)
        // Compared with what a reader would see, so a scope nobody refreshed
        // gains no empty entry from an update that changed nothing.
        guard next != current else { return }
        activity[scope] = next
    }

    // MARK: Row state

    func setStatuses(_ next: [String: HolyHostsRowStatus]) {
        guard next != statuses else { return }
        statuses = next
    }

    func setStatus(_ status: HolyHostsRowStatus, for rowID: String) {
        guard statuses[rowID] != status else { return }
        statuses[rowID] = status
    }

    func setBulkRestore(_ next: HolyHostsBulkRestore?) {
        guard next != bulkRestore else { return }
        bulkRestore = next
    }

    // MARK: Hosts

    func setRemoteHosts(_ hosts: [HolyRemoteHostRecord]) {
        guard hosts != remoteHosts else { return }
        remoteHosts = hosts
    }

    func setImportMessage(_ message: String?) {
        guard message != importMessage else { return }
        importMessage = message
    }
}

// MARK: - Status line

/// The one line that says how fresh a list is. It always occupies the same
/// place and height, so a refresh starting or ending never moves a row.
struct HolyHostsStatusLine: Equatable {
    enum Tone: Equatable {
        case normal
        case warning
        case danger
    }

    let text: String
    let tone: Tone
    let isBusy: Bool
}

extension HolyHostsActivity {
    func statusLine(sessionCount: Int) -> HolyHostsStatusLine {
        let sessions = sessionCount == 1 ? "1 session" : "\(sessionCount) sessions"
        let updated = lastCompletedAt.map { " · updated \($0.formatted(date: .omitted, time: .standard))" } ?? ""

        if isBusy {
            guard let progress else {
                return .init(text: "Looking for sessions…", tone: .normal, isBusy: true)
            }
            if progress.coreInventoryOnly {
                return .init(
                    text: "\(sessions) · \(progress.linkStatus ?? "Reading the remote inventory.")",
                    tone: progress.failure == nil ? .normal : .danger, isBusy: true
                )
            }
            if progress.detailCount > 0, progress.inventoryComplete || progress.inspectedDetailCount > 0 {
                return .init(
                    text: "\(sessions) · reading details, \(progress.inspectedDetailCount) of \(progress.detailCount)",
                    tone: .normal, isBusy: true
                )
            }
            if sessionCount == 0, lastCompletedAt == nil {
                return .init(text: "Looking for sessions…", tone: .normal, isBusy: true)
            }
            return .init(
                text: "\(sessions) · checking tmux servers, \(progress.inspectedSocketCount) of \(progress.socketCount)",
                tone: .normal, isBusy: true
            )
        }

        if error != nil {
            let retained = sessionCount == 1 ? "1 retained session" : "\(sessionCount) retained sessions"
            let last = lastCompletedAt.map { " · last updated \($0.formatted(date: .omitted, time: .standard))" } ?? ""
            return .init(text: "Refresh failed · showing \(retained)\(last)", tone: .danger, isBusy: false)
        }
        if let progress {
            if progress.isStale {
                let retained = sessionCount == 1 ? "1 retained session" : "\(sessionCount) retained sessions"
                return .init(
                    text: "Showing \(retained) · \(progress.linkStatus ?? "the inventory is stale")\(updated)",
                    tone: .warning, isBusy: false
                )
            }
            if !progress.scopeIssues.isEmpty {
                let unavailable = progress.scopeIssues.count == 1
                    ? "1 tmux server unavailable" : "\(progress.scopeIssues.count) tmux servers unavailable"
                return .init(text: "\(sessions) · \(unavailable)\(updated)", tone: .warning, isBusy: false)
            }
            if progress.journalIssue != nil {
                return .init(text: "\(sessions) · host journal needs attention\(updated)", tone: .warning, isBusy: false)
            }
        }
        return .init(text: "\(sessions)\(updated)", tone: .normal, isBusy: false)
    }

    /// Everything behind the status line, for the details popover.
    func technicalDetails() -> [(label: String, value: String)] {
        var details: [(String, String)] = []
        details.append(("Last completed", lastCompletedAt.map {
            $0.formatted(date: .abbreviated, time: .standard)
        } ?? "Not yet in this launch"))
        if let progress {
            details.append(("tmux servers", "\(progress.inspectedSocketCount) of \(progress.socketCount) answered"))
            if progress.detailCount > 0 {
                details.append(("Details", "\(progress.inspectedDetailCount) of \(progress.detailCount) sessions inspected"))
            }
            if !progress.scopeIssues.isEmpty {
                details.append(("Unavailable", HolyHostLinkHostsAdapter.describe(progress.scopeIssues)))
            }
            if let linkStatus = progress.linkStatus { details.append(("Link", linkStatus)) }
            if let failure = progress.failure { details.append(("Link failure", failure)) }
            if let journalIssue = progress.journalIssue { details.append(("Host journal", journalIssue)) }
            if progress.isStale { details.append(("Freshness", "The remote inventory is not current.")) }
        }
        if let error { details.append(("Last error", error)) }
        return details
    }
}
