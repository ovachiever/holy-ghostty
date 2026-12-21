import Foundation

/// Sweep Done Workers: one confirmed pass that closes finished
/// Manna worker sessions in the left menu.
///
/// Facts come from the shared `holy_host_reap.py` (`holy-roster/1`, the same
/// implementation as the Lead CLI `scripts/holy-roster.py`) on each execution
/// host, and every row is re-read here through `HolyWorkerReapPolicy`. A row
/// is ready only when the host and Holy both call it safe and Holy's own
/// roster agrees it is not a Lead or Today pin. Facts describe an
/// observation, never an authorization: closing re-reads them first.
enum HolyWorkerSweep {
    /// One execution host and tmux socket. An empty route is this Mac.
    struct Target: Hashable, Sendable {
        let route: String
        let socket: String
    }

    struct Item: Hashable, Sendable {
        let id: String
        let board: String
        let status: String

        var boardName: String { URL(fileURLWithPath: board).lastPathComponent }
    }

    /// One `holy-roster/1` session row. A fact that is null on the wire is
    /// absent here, and the policy reads absence as unknown.
    struct ReportRow: Equatable, Sendable {
        let sessionName: String
        let sessionID: String?
        let items: [Item]
        let facts: [String: Bool]
        let hostVerdict: String
    }

    struct Report: Sendable {
        let rows: [ReportRow]
        let errors: [String]
    }

    /// A left-menu session that can be judged: it names a tmux session.
    struct RosterEntry: Sendable {
        let sessionID: UUID
        let title: String
        let runtime: String
        let hostLabel: String
        let target: Target
        let tmuxSessionName: String
        let boundTmuxSessionID: String?
        let isLead: Bool
        let isTodayPinned: Bool
    }

    struct Row: Identifiable, Equatable, Sendable {
        let id: UUID
        let title: String
        let runtime: String
        let hostLabel: String
        let target: Target
        let tmuxSessionName: String
        let tmuxSessionID: String?
        let items: [Item]
        let verdict: String
        let reasons: [String]
    }

    struct HostIssue: Hashable, Sendable {
        let hostLabel: String
        let socket: String
        let detail: String
        let sessionCount: Int
    }

    struct Evaluation: Sendable {
        var ready: [Row] = []
        var held: [Row] = []
        /// Left-menu sessions with no linked Manna item: manual sessions, never listed.
        var unlinkedCount = 0
        var hostIssues: [HostIssue] = []
    }

    enum ParseError: Error, Equatable {
        case notRoster
    }

    static let schema = "holy-roster/1"
    /// Reason shown when the execution host and Holy reach different verdicts.
    static let disagreementReason = "Holy and the execution host disagree about this row, so it stays open."

    static func parse(_ data: Data) throws -> Report {
        guard let document = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              document["schema"] as? String == schema,
              let sessions = document["sessions"] as? [[String: Any]] else {
            throw ParseError.notRoster
        }
        let errors = (document["errors"] as? [String]) ?? []
        let rows = try sessions.map { session -> ReportRow in
            guard let name = session["tmux_session_name"] as? String,
                  let verdict = session["reap_verdict"] as? String,
                  let rawFacts = session["facts"] as? [String: Any],
                  let rawItems = session["manna_item"] as? [[String: Any]] else {
                throw ParseError.notRoster
            }
            var facts: [String: Bool] = [:]
            for (key, value) in rawFacts {
                // JSON true/false only; null and anything else stay unknown.
                if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
                    facts[key] = number.boolValue
                }
            }
            let items = try rawItems.map { raw -> Item in
                guard let id = raw["id"] as? String, let board = raw["board"] as? String,
                      let status = raw["status"] as? String else { throw ParseError.notRoster }
                return Item(id: id, board: board, status: status)
            }
            return ReportRow(sessionName: name, sessionID: session["tmux_session_id"] as? String,
                             items: items, facts: facts, hostVerdict: verdict)
        }
        return Report(rows: rows, errors: errors)
    }

    static func evaluate(
        entries: [RosterEntry],
        reports: [Target: Result<Report, any Error>],
        policy: HolyWorkerReapPolicy.Policy
    ) -> Evaluation {
        var evaluation = Evaluation()
        var unreachable: [Target: (label: String, detail: String, count: Int)] = [:]
        for entry in entries {
            guard let result = reports[entry.target] else { continue }
            let report: Report
            switch result {
            case let .success(value):
                report = value
            case let .failure(error):
                let previous = unreachable[entry.target]
                unreachable[entry.target] = (entry.hostLabel, error.localizedDescription, (previous?.count ?? 0) + 1)
                continue
            }
            let matches = report.rows.filter { $0.sessionName == entry.tmuxSessionName }
            // No live session on the host: nothing to close. Two rows with one name is not one session.
            guard matches.count == 1, let match = matches.first else { continue }
            guard !match.items.isEmpty || match.facts["linked"] == true else {
                evaluation.unlinkedCount += 1
                continue
            }
            let verdict = HolyWorkerReapPolicy.evaluate(match.facts, policy: policy)
            var reasons = verdict.reasons
            var outcome = verdict.reapVerdict
            if outcome != match.hostVerdict {
                reasons.insert(disagreementReason, at: 0)
                if outcome == policy.safe_verdict { outcome = match.hostVerdict }
            }
            if entry.isLead {
                reasons.insert("This row is a Lead in Holy's roster.", at: 0)
                outcome = "keep_lead"
            } else if entry.isTodayPinned {
                reasons.insert("This row is pinned to Today in Holy's roster.", at: 0)
                outcome = "keep_today_pinned"
            }
            if let bound = entry.boundTmuxSessionID, let observed = match.sessionID, bound != observed {
                reasons.insert("The tmux session under this name is not the one this row was bound to.", at: 0)
                outcome = "keep_identity_changed"
            }
            let row = Row(id: entry.sessionID, title: entry.title, runtime: entry.runtime, hostLabel: entry.hostLabel,
                          target: entry.target, tmuxSessionName: entry.tmuxSessionName, tmuxSessionID: match.sessionID,
                          items: match.items, verdict: outcome, reasons: reasons)
            if outcome == policy.safe_verdict {
                evaluation.ready.append(row)
            } else {
                evaluation.held.append(row)
            }
        }
        evaluation.hostIssues = unreachable
            .map { HostIssue(hostLabel: $0.value.label, socket: $0.key.socket, detail: $0.value.detail, sessionCount: $0.value.count) }
            .sorted { ($0.hostLabel, $0.socket) < ($1.hostLabel, $1.socket) }
        return evaluation
    }

    /// The rows a confirmed close may act on: still ready in a fresh
    /// evaluation, on the same tmux session the operator saw.
    static func confirm(selected: [Row], fresh: Evaluation) -> (close: [Row], spared: [Row]) {
        let ready = Dictionary(fresh.ready.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var close: [Row] = []
        var spared: [Row] = []
        for row in selected {
            if let current = ready[row.id], current.tmuxSessionName == row.tmuxSessionName,
               current.tmuxSessionID == row.tmuxSessionID {
                close.append(current)
            } else {
                spared.append(fresh.held.first { $0.id == row.id } ?? row)
            }
        }
        return (close, spared)
    }

    /// Plain-language label for a policy verdict.
    static func verdictLabel(_ verdict: String) -> String {
        switch verdict {
        case "keep_lead": "Lead"
        case "keep_today_pinned": "Pinned to Today"
        case "keep_unlinked_manual_session": "No Manna item"
        case "keep_ticket_active": "Ticket not done"
        case "keep_working": "Working"
        case "keep_needs_user": "Needs you"
        case "keep_uncommitted_changes": "Uncommitted changes"
        case "keep_unmerged_commits": "Unmerged commits"
        case "keep_unresolved_drops": "Open action drop"
        case "keep_identity_changed": "tmux session changed"
        case "keep_unknown": "Evidence unavailable"
        default: verdict
        }
    }
}

// MARK: - Fact source

extension HolyWorkerSweep {
    typealias Fetch = @Sendable (Target) async throws -> Data

    /// A ceiling on a hung reader, not an expected duration: the reap reads
    /// the Manna estate, Git and Coord with 15 s per child command, one board
    /// at a time. Cancel ends the wait sooner.
    static let factsBudgetSeconds: TimeInterval = 300

    enum FetchError: LocalizedError {
        case scriptMissing
        case emptyOutput(String)

        var errorDescription: String? {
            switch self {
            case .scriptMissing: "The bundled roster reader is missing from Holy Ghostty."
            case let .emptyOutput(detail): detail.isEmpty ? "The roster reader returned nothing." : detail
            }
        }
    }

    static let productionFetch: Fetch = { target in
        if target.route.isEmpty {
            return try await localFacts(socket: target.socket)
        }
        let reply = try await HolyHostLinkHostsAdapter.routes.perform(route: target.route, operation: .init(
            kind: .rosterReap, arguments: ["socket": target.socket],
            budgetMilliseconds: Int(factsBudgetSeconds * 1000)))
        let roster = try reply.require("roster")
        guard !roster.isEmpty else { throw FetchError.emptyOutput("") }
        return Data(roster.utf8)
    }

    private static func localFacts(socket: String) async throws -> Data {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let script = bundle.url(forResource: "holy_host_reap", withExtension: "py") else {
            throw FetchError.scriptMissing
        }
        var environment: [String: String] = [:]
        if let agentDo = await HolyBoardExecutableResolver.agentDo.binaryPath() {
            environment["HOLY_REAP_AGENT_DO"] = agentDo
        }
        // A login shell supplies tmux, git and python3 to a Dock-launched app.
        let invocation = HolyMannaProcessInvocation(
            executablePath: "/bin/zsh",
            arguments: ["-lc", "exec python3 -B \"$0\" --json --socket \"$1\"", script.path, socket],
            currentDirectoryPath: nil, environment: environment, stdin: nil,
            displayCommand: "holy roster reap")
        let output = try await HolyMannaProcessRunner.run(invocation, factsBudgetSeconds)
        guard !output.stdout.isEmpty else {
            throw FetchError.emptyOutput(output.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return Data(output.stdout.utf8)
    }
}

// MARK: - Sheet model

@MainActor
final class HolyWorkerSweepModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case ready
        case verifying
        case closing
        case failed(String)
    }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var evaluation = HolyWorkerSweep.Evaluation()
    @Published var selection: Set<UUID> = []
    /// Rows this sheet asked the store to close, in order.
    @Published private(set) var closing: [HolyWorkerSweep.Row] = []
    /// Selected rows that a fresh re-read no longer allowed to close.
    @Published private(set) var spared: [HolyWorkerSweep.Row] = []

    private weak var store: HolyWorkspaceStore?
    private let fetch: HolyWorkerSweep.Fetch
    private let policy: () throws -> HolyWorkerReapPolicy.Policy

    init(store: HolyWorkspaceStore, fetch: @escaping HolyWorkerSweep.Fetch,
         policy: @escaping () throws -> HolyWorkerReapPolicy.Policy = HolyWorkerReapPolicy.bundledPolicy) {
        self.store = store
        self.fetch = fetch
        self.policy = policy
    }

    var selectedRows: [HolyWorkerSweep.Row] { evaluation.ready.filter { selection.contains($0.id) } }

    func selectAllReady() { selection = Set(evaluation.ready.map(\.id)) }

    func deselectAll() { selection = [] }

    func toggle(_ id: UUID) {
        guard evaluation.ready.contains(where: { $0.id == id }) else { return }
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    func load() async {
        phase = .loading
        do {
            evaluation = try await read()
            selection = Set(evaluation.ready.map(\.id))
            phase = .ready
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// Re-reads every selected row's host immediately before acting and
    /// closes only rows that are still ready on the same tmux session.
    func closeSelected() async {
        let selected = selectedRows
        guard !selected.isEmpty, phase == .ready, let store else { return }
        phase = .verifying
        let fresh: HolyWorkerSweep.Evaluation
        do {
            fresh = try await read(only: Set(selected.map(\.target)))
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }
        let decision = HolyWorkerSweep.confirm(selected: selected, fresh: fresh)
        spared = decision.spared
        closing = decision.close
        selection = []
        phase = .closing
        for row in decision.close {
            guard let session = store.sessions.first(where: { $0.id == row.id }) else { continue }
            store.killTmuxSession(session, inline: true, verifiedReapEligible: true)
        }
    }

    private func read(only targets: Set<HolyWorkerSweep.Target>? = nil) async throws -> HolyWorkerSweep.Evaluation {
        guard let store else { return .init() }
        let policy = try policy()
        let entries = Self.entries(from: store).filter { targets?.contains($0.target) ?? true }
        let fetch = fetch
        var reports: [HolyWorkerSweep.Target: Result<HolyWorkerSweep.Report, any Error>] = [:]
        await withTaskGroup(of: (HolyWorkerSweep.Target, Result<HolyWorkerSweep.Report, any Error>).self) { group in
            for target in Set(entries.map(\.target)) {
                group.addTask {
                    do {
                        return (target, .success(try HolyWorkerSweep.parse(try await fetch(target))))
                    } catch {
                        return (target, .failure(error))
                    }
                }
            }
            for await (target, result) in group { reports[target] = result }
        }
        return HolyWorkerSweep.evaluate(entries: entries, reports: reports, policy: policy)
    }

    static func entries(from store: HolyWorkspaceStore) -> [HolyWorkerSweep.RosterEntry] {
        let localLabel = store.localMachineDisplayName
        return store.sessions.compactMap { session -> HolyWorkerSweep.RosterEntry? in
            let spec = session.record.launchSpec
            guard !store.pendingRosterKills.contains(session.id), let tmux = spec.tmux?.normalized,
                  let name = tmux.sessionName else { return nil }
            let transport = spec.transport.normalized
            let route = transport.sshDestination ?? ""
            return .init(sessionID: session.id, title: session.displayTitle, runtime: spec.runtime.rawValue,
                         hostLabel: route.isEmpty ? localLabel : (transport.hostLabel ?? route),
                         target: .init(route: route, socket: tmux.socketName ?? "default"),
                         tmuxSessionName: name, boundTmuxSessionID: tmux.observedIdentity?.sessionID,
                         isLead: session.isLeadSession, isTodayPinned: spec.isFocused ?? false)
        }
    }
}
