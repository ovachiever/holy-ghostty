import AppKit
import Foundation
import Testing
@testable import Ghostty

@MainActor
@Suite(.serialized)
struct HolyRemoteWarmCacheTests {
    @Test func hibernatedRemoteSessionKeepsAgentStateAndWakesOnSelection() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let app = try #require(fixture.host.ghostty.app)
        let host = fixture.remoteHost()
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Hibernated Studio Worker")
        spec.transport = .init(kind: .ssh, hostLabel: host.label, sshDestination: host.sshDestination)
        spec.tmux = .init(
            socketName: "holy",
            sessionName: "studio-cold-1",
            createIfMissing: false,
            observedIdentity: fixture.identity("$10")
        )

        let session = HolySession(
            record: .init(launchSpec: spec),
            app: app,
            hibernateRemoteViewer: true,
            environment: fixture.viewers.environment
        )
        #expect(session.isRemoteViewerHibernated)
        #expect(!session.paneAttachmentQueued)
        #expect(session.surfaceView.surface == nil)
        #expect(fixture.viewers.launches.isEmpty)

        // Live HostLink envelopes continue updating sidebar status while hibernated.
        let envelope = try HolyAgentStateEnvelope(
            source: "codex",
            lifecycle: .working,
            occurredAtMilliseconds: 1_795_000_000_000,
            eventToken: "cold-working-1"
        )
        #expect(session.applyAgentStateEnvelope(envelope))
        #expect(session.agentStateEnvelope?.eventToken == "cold-working-1")

        // Presenting the session wakes the viewer in-place on the foreground lane.
        session.setPresentedInWorkspace(true)
        #expect(!session.isRemoteViewerHibernated)
        #expect(await holyHostsWait { session.surfaceView.surface != nil })
        #expect(fixture.viewers.launches.count == 1)

        await fixture.viewers.panePool.launches.complete(session.viewerID)
    }

    @Test func bulkOverflowKeepsLiveMetadataAndWakesOnSelection() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        let host = fixture.remoteHost()
        let rows = (0..<10).map { fixture.remote("bulk-cold-\($0)", on: host, identity: fixture.identity("$\($0 + 1)")) }
        for row in rows { fixture.server.script(row.id, .present(attachedClientCount: 0)) }
        fixture.server.scriptViewer(route: host.sshDestination, "attached")
        #expect((await store.restoreDiscoveredSessions(rows, on: host)).failed.isEmpty)
        #expect(fixture.viewers.launches.count == 9)
        let cold = try #require(store.sessions.first { $0.isRemoteViewerHibernated })
        let viewerID = cold.viewerID
        let envelope = try HolyAgentStateEnvelope(source: "codex", lifecycle: .working,
            occurredAtMilliseconds: 1_795_000_000_000, eventToken: "bulk-cold-working")
        #expect(cold.applyAgentStateEnvelope(envelope))
        #expect(cold.agentStateEnvelope?.eventToken == "bulk-cold-working")
        store.handleRosterSelect(cold.id)
        #expect(await holyHostsWait { !cold.isRemoteViewerHibernated && cold.viewerState == .running })
        #expect(cold.viewerID == viewerID)
        #expect(fixture.viewers.launches.count == 10)
        for session in store.sessions { await fixture.viewers.panePool.launches.complete(session.viewerID) }
    }

    @Test func warmCacheEvictsOnlyColdRemoteViewersBeyondVisibleAndEightWarmRecent() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let store = fixture.store
        store.setBulkAttachWarmViewerCapForTesting(nil)
        let host = fixture.remoteHost()
        let route = host.normalized().sshDestination

        // Attach 11 remote sessions through the production batch path:
        // 1 currently visible + 8 warm recent = 9 stay live; 2 cold sessions hibernate.
        var rows: [HolyDiscoveredTmuxSession] = []
        for index in 0..<11 {
            let row = fixture.remote(
                "studio-worker-\(index)",
                on: host,
                identity: fixture.identity("$\(index + 1)"),
                attached: 1
            )
            rows.append(row)
            fixture.server.script(row.id, .present(attachedClientCount: 0))
            fixture.server.scriptViewer(route: route, "attached")
        }

        let report = await store.restoreDiscoveredSessions(rows, on: host)
        #expect(report.isFinished)
        #expect(store.sessions.count == 11)
        #expect(store.sessions.allSatisfy { $0.viewerState == .running })

        // Select session 10 so it becomes the active foreground pane, and visit
        // sessions 2..<10 so sessions 0 and 1 fall outside visible + 8 warm MRU.
        for index in 2..<11 {
            store.handleRosterSelect(store.sessions[index].id)
        }
        let coldIDs = Set([store.sessions[0].id, store.sessions[1].id])

        var detachedViewers: [UUID] = []
        await store.evictColdRemoteViewersIfNeeded(
            now: Date().addingTimeInterval(60),
            graceInterval: 20,
            detachRemoteViewer: { _, viewerID in
                await MainActor.run { detachedViewers.append(viewerID) }
            }
        )

        #expect(detachedViewers.count == 2)
        let hibernatedIDs = Set(store.sessions.filter(\.isRemoteViewerHibernated).map(\.id))
        #expect(hibernatedIDs == coldIDs)
        #expect(store.sessions.filter { !coldIDs.contains($0.id) }.allSatisfy { $0.viewerState == .running })

        // Selecting a hibernated tab immediately wakes it back into a running viewer.
        let coldID = store.sessions[0].id
        store.handleRosterSelect(coldID)
        #expect(await holyHostsWait {
            store.session(withID: coldID)?.viewerState == .running
        })

        for session in store.sessions {
            await fixture.viewers.panePool.launches.complete(session.viewerID)
        }
        store.applySessionStoreStateForTesting(.empty)
    }
}
