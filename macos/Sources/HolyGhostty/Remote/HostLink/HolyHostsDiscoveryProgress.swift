import Foundation

/// Inventory progress is independent of runtime classification. Every known
/// session already has a row, including while its details are still loading.
struct HolyHostsDiscoveryProgress: Equatable {
    var inspectedSocketCount = 0
    var checkedSocketCount = 0
    var isFinished = false
    let socketCount: Int
    var coreInventoryOnly = false
    var lastSuccessAt: Date?
    var isStale = false
    var linkStatus: String?
    var failure: String?
    var journalIssue: String?
    var scopeIssues: [String: String] = [:]
    var observedSocketNames: Set<String> = []
    /// Sessions the census listed on the servers it reached, and how many of
    /// them this refresh has inspected. Progress alone: the rows are already
    /// on screen, so counting never has to move one.
    var detailCount = 0
    var inspectedDetailCount = 0

    var inventoryComplete: Bool { inspectedSocketCount == socketCount }
}

/// What a refresh of one connection is doing, and how the last one ended.
struct HolyHostsActivity: Equatable {
    var isBusy = false
    var progress: HolyHostsDiscoveryProgress?
    var error: String?
    /// When a refresh last completed, including a verified empty source list.
    var lastCompletedAt: Date?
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
    var needsRetry: Bool {
        error != nil || progress?.failure != nil || progress?.isStale == true || progress?.scopeIssues.isEmpty == false
    }

    func statusLine(sessionCount: Int) -> HolyHostsStatusLine {
        let sessions = sessionCount == 1 ? "1 session" : "\(sessionCount) sessions"
        let updated = lastCompletedAt.map { " · updated \($0.formatted(date: .omitted, time: .standard))" } ?? ""

        if isBusy && progress?.isFinished != true {
            guard let progress else {
                return .init(text: "Looking for sessions…", tone: .normal, isBusy: true)
            }
            if progress.coreInventoryOnly {
                return .init(
                    text: "\(sessions) · \(progress.linkStatus ?? "Reading the remote inventory.")",
                    tone: progress.failure == nil ? .normal : .danger, isBusy: true
                )
            }
            if progress.detailCount > 0, progress.checkedSocketCount == progress.socketCount || progress.inspectedDetailCount > 0 {
                return .init(
                    text: "\(sessions) · reading details, \(progress.inspectedDetailCount) of \(progress.detailCount)",
                    tone: .normal, isBusy: true
                )
            }
            if sessionCount == 0, lastCompletedAt == nil {
                return .init(text: "Looking for sessions…", tone: .normal, isBusy: true)
            }
            return .init(
                text: "\(sessions) · checking sources, \(progress.checkedSocketCount) of \(progress.socketCount)",
                tone: .normal, isBusy: true
            )
        }

        if error != nil || progress?.failure != nil {
            let retained = sessionCount == 1 ? "1 retained session" : "\(sessionCount) retained sessions"
            let last = lastCompletedAt.map { " · last updated \($0.formatted(date: .omitted, time: .standard))" } ?? ""
            return .init(text: "Refresh failed · showing \(retained) · retry\(last)", tone: .danger, isBusy: false)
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
                return .init(text: "\(sessions) · partial results, retry unavailable sources", tone: .warning, isBusy: false)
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
            details.append(("Sources", "\(progress.checkedSocketCount) of \(progress.socketCount) checked; \(progress.inspectedSocketCount) answered"))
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
