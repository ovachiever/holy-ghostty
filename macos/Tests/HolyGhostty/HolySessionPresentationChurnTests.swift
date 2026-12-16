import Combine
import Foundation
import Testing
@testable import Ghostty

@MainActor
@Suite(.serialized)
struct HolySessionPresentationChurnTests {
    @Test(arguments: ["✢✳✶✻✽", "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏", "◐◓◑◒"])
    func animatedTerminalTitlesDoNotPublishSessionMutationsOrChangeRosterIdentity(frames: String) async throws {
        let host = try HolyHostsTestHost.shared.get()
        let viewers = HolyHostsViewerScript()
        var environment = viewers.environment
        environment.surfaceConfiguration = { _, _, _ in
            var config = Ghostty.SurfaceConfiguration()
            config.command = "/bin/sh -c 'printf \"presentation fixture ready\\n\"; exec /bin/sleep 600'"
            config.waitAfterCommand = false
            return config
        }
        var spec = HolySessionLaunchSpec.interactiveShell(title: "Project")
        spec.workingDirectory = nil
        let session = HolySession(record: .init(launchSpec: spec),
                                  app: try #require(host.ghostty.app), environment: environment)
        // The login banner is real output. Wait for the owned command before
        // taking a baseline that should change only when the title changes.
        try #require(await holyHostsWait(until: {
            session.refreshDerivedState(forceGitRefresh: false)
            return session.preview.contains("presentation fixture ready")
        }))
        // The first task title is semantic. Establish it before measuring
        // frame-only changes, including the coordinator's polling path.
        session.surfaceView.setTitle("\(frames.first!) Task summary")
        try await Task.sleep(for: .milliseconds(150))
        let cache = HolyRosterOrderingCache()
        let first = cache.key(for: session)
        #expect(cache.orderedSessions([session]).map(\.id) == [session.id])
        let saved = session.record
        var changes = 0
        let observer = session.objectWillChange.sink { changes += 1 }
        defer { observer.cancel() }
        for frame in frames.dropFirst() {
            let title = "\(frame) Task summary"
            session.surfaceView.setTitle(title)
            #expect(await holyHostsWait(until: { session.surfaceView.title == title }))
            session.refreshDerivedState(forceGitRefresh: false)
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

    @Test func titleFramesHaveOneActivitySignatureButSemanticTextStillChangesIt() {
        for frames in ["✢✳✶✻✽", "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏", "◐◓◑◒"] {
            let signatures = frames.map { frame in
                HolySession.visibleActivitySignatureForTesting(preview: "stable screen", surfaceTitle: "\(frame) Task summary")
            }
            #expect(Set(signatures).count == 1)
            #expect(signatures.first! == HolySession.visibleActivitySignatureForTesting(
                preview: "stable screen", surfaceTitle: "Task summary"))
            #expect(signatures.first! != HolySession.visibleActivitySignatureForTesting(
                preview: "stable screen", surfaceTitle: "Different task"))
        }
        #expect(HolySession.visibleActivitySignatureForTesting(preview: "", surfaceTitle: "⠋") == nil)
        #expect(HolySession.visibleActivitySignatureForTesting(preview: "", surfaceTitle: "✽") == nil)
        #expect(HolySession.visibleActivitySignatureForTesting(preview: "", surfaceTitle: "FutureHarness: build #42")
                == "title: FutureHarness: build #42")
    }

    @Test func semanticTerminalTitlePublishesWithoutWaitingForTheRefreshCoordinator() async throws {
        let host = try HolyHostsTestHost.shared.get()
        let viewers = HolyHostsViewerScript()
        var spec = HolySessionLaunchSpec.interactiveShell(title: "Shell")
        spec.workingDirectory = nil
        let session = HolySession(record: .init(launchSpec: spec),
                                  app: try #require(host.ghostty.app), environment: viewers.environment)
        try await Task.sleep(for: .milliseconds(150))
        var publishedTitles: [String] = []
        let observer = session.objectWillChange.sink { publishedTitles.append(session.title) }
        defer { observer.cancel() }
        for title in ["Claude: task one", "Codex: task two", "OpenCode: task three", "FutureHarness: task four"] {
            session.surfaceView.setTitle("✻ \(title)")
            #expect(await holyHostsWait(for: .seconds(1), until: { publishedTitles.contains(title) }))
            #expect(session.title == title)
            #expect(session.record.launchSpec.title == "Shell")
        }
        session.surfaceView.setTitle("")
        #expect(await holyHostsWait(for: .seconds(1), until: { publishedTitles.contains("Shell") }))
    }

    @Test func directoryChangeRefreshesTheAssignedPathWithoutWaitingForPolling() async throws {
        let host = try HolyHostsTestHost.shared.get()
        let viewers = HolyHostsViewerScript()
        var spec = HolySessionLaunchSpec.interactiveShell(title: "Shell")
        spec.workingDirectory = nil
        let session = HolySession(record: .init(launchSpec: spec),
                                  app: try #require(host.ghostty.app), environment: viewers.environment)
        try await Task.sleep(for: .milliseconds(150))
        var publishedDirectories: [String] = []
        let observer = session.$record.dropFirst().sink { _ in
            if let directory = session.workingDirectory { publishedDirectories.append(directory) }
        }
        defer { observer.cancel() }
        for directory in ["/holy-title-churn/one", "/holy-title-churn/two"] {
            session.surfaceView.pwd = directory
            #expect(await holyHostsWait(for: .seconds(1), until: { publishedDirectories.contains(directory) }))
            #expect(session.workingDirectory == directory)
        }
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
