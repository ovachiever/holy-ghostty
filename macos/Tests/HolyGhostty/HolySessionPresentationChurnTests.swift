import Combine
import Foundation
import Testing
@testable import Ghostty

@MainActor
@Suite(.serialized)
struct HolySessionPresentationChurnTests {
    @Test func animatedTerminalTitlesDoNotPublishSessionMutationsOrChangeRosterIdentity() async throws {
        let host = try HolyHostsTestHost.shared.get()
        let viewers = HolyHostsViewerScript()
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Project")
        spec.workingDirectory = nil
        let session = HolySession(record: .init(launchSpec: spec),
                                  app: try #require(host.ghostty.app), environment: viewers.environment)
        try await Task.sleep(for: .milliseconds(150))
        let cache = HolyRosterOrderingCache()
        let first = cache.key(for: session)
        #expect(cache.orderedSessions([session]).map(\.id) == [session.id])
        let saved = session.record
        var changes = 0
        let observer = session.objectWillChange.sink { changes += 1 }
        defer { observer.cancel() }
        for title in ["✻ Working", "✽ Working", "✶ Working", "✻ Working"] {
            session.surfaceView.setTitle(title)
            #expect(await holyHostsWait(until: { session.surfaceView.title == title }))
            #expect(cache.key(for: session) == first)
            #expect(cache.orderedSessions([session]).map(\.id) == [session.id])
        }
        #expect(changes == 0)
        #expect(session.record == saved)
        #expect(cache.computationCount == 1)
        #expect(cache.orderComputationCount == 1)
        // A human rename remains immediate and invalidates exactly once.
        session.rename(to: "New Project")
        #expect(changes > 0)
        #expect(cache.key(for: session).primary == "New Project")
        #expect(cache.computationCount == 2)
        _ = cache.orderedSessions([session])
        #expect(cache.orderComputationCount == 2)
    }

    @Test func cacheDoesNotHoldAReplacementSessionToTheOldIdentity() throws {
        let host = try HolyHostsTestHost.shared.get()
        let viewers = HolyHostsViewerScript()
        let cache = HolyRosterOrderingCache()
        var record = HolySessionRecord(launchSpec: .interactiveTmuxShell(title: "Before"))
        let old = HolySession(record: record, app: try #require(host.ghostty.app), environment: viewers.environment)
        #expect(cache.key(for: old).primary == "Before")
        record.launchSpec.title = "After"
        let replacement = HolySession(record: record, app: try #require(host.ghostty.app), environment: viewers.environment)
        #expect(cache.key(for: replacement).primary == "After")
        #expect(cache.computationCount == 2)
        #expect(HolySessionRosterOrdering.orderedSessions([replacement, old]).map(\.displayTitle) == ["After", "Before"])
    }
}
