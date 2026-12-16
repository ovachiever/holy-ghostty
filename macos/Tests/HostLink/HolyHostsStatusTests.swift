import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import HolyHostLinkCore
#else
@testable import Ghostty
#endif

struct HolyHostsStatusTests {
    @Test(arguments: [0, 1, 53]) func healthyAndEmptyAreConcise(_ count: Int) {
        var progress = HolyHostsDiscoveryProgress(socketCount: count == 0 ? 0 : 1)
        progress.isFinished = true
        let line = HolyHostsActivity(progress: progress).statusLine(sessionCount: count)
        #expect(line.text == (count == 1 ? "1 session" : "\(count) sessions"))
        #expect(line.tone == .normal && !line.isBusy)
    }

    @Test func partialCompletionStopsTheSpinnerAndKeepsDiagnosticsBehindDetails() {
        var progress = HolyHostsDiscoveryProgress(socketCount: 3)
        progress.checkedSocketCount = 3
        progress.inspectedSocketCount = 1
        progress.scopeIssues = ["/private/socket": "Permission denied", "research": "timed out"]
        progress.isFinished = true
        let activity = HolyHostsActivity(isBusy: true, progress: progress)
        let line = activity.statusLine(sessionCount: 53)
        #expect(!line.isBusy && line.tone == .warning && activity.needsRetry)
        #expect(line.text == "53 sessions · partial results, retry unavailable sources")
        #expect(!line.text.contains("/private") && !line.text.contains("Permission"))
        let details = Dictionary(uniqueKeysWithValues: activity.technicalDetails())
        #expect(details["Sources"] == "3 of 3 checked; 1 answered")
        #expect(details["Unavailable"]?.contains("Permission denied") == true)
    }

    @Test func busyCountsAttemptsRatherThanSuccessfulReads() {
        var progress = HolyHostsDiscoveryProgress(socketCount: 3)
        progress.checkedSocketCount = 2
        progress.inspectedSocketCount = 1
        let line = HolyHostsActivity(isBusy: true, progress: progress).statusLine(sessionCount: 4)
        #expect(line.isBusy && line.text == "4 sessions · checking sources, 2 of 3")
    }

    @Test func failureAndStaleAreNeverHealthyEmpty() {
        let failure = HolyHostsActivity(error: "host unreachable")
        #expect(failure.statusLine(sessionCount: 0).tone == .danger)
        #expect(failure.needsRetry && !failure.statusLine(sessionCount: 0).isBusy)
        var progress = HolyHostsDiscoveryProgress(socketCount: 1)
        progress.isStale = true
        let stale = HolyHostsActivity(progress: progress)
        #expect(stale.statusLine(sessionCount: 5).tone == .warning)
        #expect(stale.statusLine(sessionCount: 5).text.contains("retained"))
    }
}
