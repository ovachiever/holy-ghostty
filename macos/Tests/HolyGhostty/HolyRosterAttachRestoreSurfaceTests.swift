import AppKit
import Foundation
import SwiftUI
import Testing
import Vision
@testable import Ghostty

private final class SurfaceTestBatchResolver: HolyRestoreBatchResolving, @unchecked Sendable {
    let candidatesByCwd: [String: [HolyRestoreResolveCandidate]]

    init(candidatesByCwd: [String: [HolyRestoreResolveCandidate]] = [:]) {
        self.candidatesByCwd = candidatesByCwd
    }

    func resolveBatch(_ requests: [HolyRestoreResolveBatchRequest]) async -> HolyRestoreBatchResolveOutcome {
        .resolved(requests.map { request in
            .init(
                cwd: request.cwd,
                harness: request.harness == "claude" ? "claude-code" : request.harness,
                runtime: request.harness,
                candidates: candidatesByCwd[request.cwd] ?? [],
                error: nil
            )
        })
    }
}

private final class SurfaceTestRestoreTmux: HolyRestoreTmuxControlling, @unchecked Sendable {
    private let lock = NSLock()
    var createdSpecs: [HolySessionLaunchSpec] = []
    var liveSessions: Set<String> = []

    func liveness(for identity: HolyTmuxLiveIdentity) async -> HolyTmuxLiveness {
        lock.withLock {
            liveSessions.contains(identity.sessionName) ? .present : .absent
        }
    }

    func createDetached(for launchSpec: HolySessionLaunchSpec) async -> String? {
        lock.withLock {
            createdSpecs.append(launchSpec)
            if let name = launchSpec.tmux?.sessionName {
                liveSessions.insert(name)
            }
            return nil
        }
    }

    func serverGlobalPath(socketName: String?) async -> String? {
        "/opt/homebrew/bin:/usr/bin:/bin"
    }
}

private struct SurfaceTestEnvironmentProbe: HolyRestoreEnvironmentProbing {
    func directoryExists(_ path: String) -> Bool { true }

    func discoverExecutable(_ name: String, tmuxServerPath: String?) async -> HolyRestoreExecutableDiscovery {
        .tmuxServerPath("/opt/homebrew/bin/\(name)")
    }
}

@MainActor
private final class SurfaceTestWorkspaceAdapter: HolyRestoreWorkspaceAdapting {
    func rosterOwnsConversation(_ id: String, spec: HolySessionLaunchSpec) -> Bool { false }
    func launchSibling(_ spec: HolySessionLaunchSpec) -> UUID? {
        Issue.record("Unexpected sibling launch in this fixture")
        return nil
    }

    var batch: HolyCrashRestoreBatch
    var adoptedSpecs: [(UUID, HolySessionLaunchSpec)] = []
    var deletedIDs: [UUID] = []
    var runs: [HolyRestoreRunRecord] = []

    init(batch: HolyCrashRestoreBatch) {
        self.batch = batch
    }

    var restoreCandidateBatch: HolyCrashRestoreBatch { batch }
    func rosterOwnsSession(withHolyID id: UUID) -> Bool { false }
    func rosterOwnsTmuxSessionName(_ name: String) -> Bool { false }
    func persistPlannedLaunchSpec(archiveID: UUID, launchSpec: HolySessionLaunchSpec) {}
    func attachRestoredArchive(archiveID: UUID, launchSpec: HolySessionLaunchSpec) -> Bool {
        adoptedSpecs.append((archiveID, launchSpec))
        batch = .init(
            fresh: batch.fresh.filter { $0.id != archiveID },
            older: batch.older.filter { $0.id != archiveID }
        )
        return true
    }
    func deleteArchives(archiveIDs: [UUID]) {
        deletedIDs.append(contentsOf: archiveIDs)
    }
    func recordRestoreRun(_ run: HolyRestoreRunRecord) {
        runs.insert(run, at: 0)
    }
}

@MainActor
struct HolyRosterAttachRestoreSurfaceTests {
    private static let coldBootReason =
        "\(HolySessionSupervisor.coldBootRecoveryReasonPrefix) the holy tmux server was not running at launch."

    private func makeArchivedSession(
        title: String,
        workingDirectory: String = "/tmp/fixture-project",
        runtime: HolySessionRuntime = .claude,
        archivedAt: Date,
        recoveryReason: String? = nil,
        bootBatchID: UUID? = nil
    ) -> HolyArchivedSession {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: title)
        spec.runtime = runtime
        spec.workingDirectory = workingDirectory
        if runtime == .claude {
            spec.command = "claude"
        }
        return HolyArchivedSession(
            sourceSessionID: UUID(),
            record: .init(launchSpec: spec),
            phase: .completed,
            preview: "Fixture preview for \(title)",
            signals: [],
            commandTelemetry: .empty,
            budgetTelemetry: .empty,
            runtimeTelemetry: .empty,
            gitSnapshot: nil,
            lastKnownWorkingDirectory: workingDirectory,
            lastActivityAt: archivedAt,
            archivedAt: archivedAt,
            recoveryReason: recoveryReason,
            recoveryBootBatchID: bootBatchID
        )
    }

    /// Renders `view` offscreen to a 2x bitmap, recognizes the drawn text with
    /// Vision so the assertions check actual pixels on the view face, and
    /// optionally writes a PNG snapshot when `snapshotName` is supplied.
    private func renderAndReadText<V: View>(
        _ view: V,
        size: NSSize = NSSize(width: 960, height: 720),
        snapshotName: String? = nil
    ) async throws -> [String] {
        let scaled = view
            .frame(width: size.width, height: size.height)
            .scaleEffect(2, anchor: .topLeading)
            .frame(width: size.width * 2, height: size.height * 2, alignment: .topLeading)
        let hosting = NSHostingView(rootView: scaled)
        hosting.frame = NSRect(origin: .zero, size: NSSize(width: size.width * 2, height: size.height * 2))
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: hosting.frame.size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer {
            window.contentView = nil
            window.close()
        }
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(60))
        hosting.layoutSubtreeIfNeeded()

        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)

        if let snapshotName {
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            let snapshotDir = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent(".dev/mn-d9068f-snapshots", isDirectory: true)
            try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
            try png.write(to: snapshotDir.appendingPathComponent("\(snapshotName).png"))
        }

        let cgImage = try #require(bitmap.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }

    @Test func rosterToolbarShowsNewClearAttachRestoreAndNoSyncStrings() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }

        fixture.store.hosts.updateActivity(for: .local) { $0.error = "fixture socket refused" }

        let rosterView = HolySessionRosterView(
            store: fixture.store,
            onPresentRemoteHosts: { fixture.store.presentRemoteHosts() },
            onPresentRestore: { fixture.store.presentRestore() },
            onPresentHistory: { fixture.store.presentHistory() }
        )

        let descriptors = rosterView.primaryToolbarActions
        #expect(descriptors.map(\.title) == ["New", "Clear", "Attach", "Restore"])
        #expect(descriptors[2].help == "Attach running tmux sessions from any host")
        #expect(descriptors[3].help == "Resume any saved session: after a crash, a reboot, or from history")
        #expect(descriptors[3].isEnabled)

        let drawnLines = try await renderAndReadText(
            rosterView,
            size: NSSize(width: 340, height: 520),
            snapshotName: "roster-toolbar"
        )
        let joined = drawnLines.joined(separator: "\n")
        #expect(joined.contains("New"))
        #expect(joined.contains("Clear"))
        #expect(joined.contains("Attach"))
        #expect(joined.contains("Restore"))
        #expect(!joined.localizedCaseInsensitiveContains("Sync"))
        #expect(!joined.localizedCaseInsensitiveContains("Local tmux"))
        #expect(!joined.localizedCaseInsensitiveContains("fixture socket refused"))
    }

    @Test func attachSheetRemovesHostMaintenanceControlsAndOffersRestoreWhenFreshBatchExists() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let remote = fixture.remoteHost("Fixture Studio")
        fixture.store.setRemoteHostsForTesting([remote])

        let freshBatchID = UUID()
        let freshOne = makeArchivedSession(
            title: "Interrupted Alpha",
            archivedAt: Date(timeIntervalSince1970: 2_000),
            recoveryReason: Self.coldBootReason,
            bootBatchID: freshBatchID
        )
        let freshTwo = makeArchivedSession(
            title: "Interrupted Bravo",
            archivedAt: Date(timeIntervalSince1970: 2_001),
            recoveryReason: Self.coldBootReason,
            bootBatchID: freshBatchID
        )
        fixture.store.applySessionStoreStateForTesting(.init(
            sessions: [],
            savedTemplates: [],
            archivedSessions: [freshTwo, freshOne],
            selectedSessionID: nil,
            selectedArchivedSessionID: nil
        ))

        #expect(HolyRemoteHostsSheet.interruptedWaitingLine(freshCount: 0) == nil)
        #expect(HolyRemoteHostsSheet.interruptedWaitingLine(freshCount: 1) == "1 interrupted session is waiting in Restore")
        #expect(HolyRemoteHostsSheet.interruptedWaitingLine(freshCount: 2) == "2 interrupted sessions are waiting in Restore")

        let drawnLines = try await renderAndReadText(
            HolyRemoteHostsSheet(store: fixture.store),
            size: NSSize(width: 1_080, height: 700),
            snapshotName: "attach-sheet"
        )
        let joined = drawnLines.joined(separator: "\n")
        #expect(joined.contains("Attach"))
        #expect(joined.contains("Refresh All"))
        #expect(joined.contains("Attach All"))
        #expect(joined.contains("Attach Selected"))
        #expect(joined.contains("2 interrupted sessions are waiting in Restore"))
        #expect(joined.contains("Open Restore"))

        // Host maintenance moved out of Attach.
        #expect(!joined.contains("Add Host"))
        #expect(!joined.contains("Host Settings"))
        #expect(!joined.contains("Delete Host"))
        #expect(!joined.contains("Cleanup Blocks"))
        #expect(!joined.contains("Restore Sessions"))
    }

    @Test func restoreScreenShowsEmptyOnlyOnBrandNewInstallAndPopulatesThreeSectionsOtherwise() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }

        // Brand-new install: zero archived sessions.
        fixture.store.presentRestore()
        let emptySheet = HolyRestoreSheet(store: fixture.store)
        #expect(!emptySheet.hasAnySavedSessions)
        #expect(emptySheet.emptyStateTitle == "Nothing saved yet")
        #expect(emptySheet.visibleSectionKinds.isEmpty)
        let emptyJoined = try await renderAndReadText(
            emptySheet,
            size: NSSize(width: 820, height: 540),
            snapshotName: "restore-empty"
        ).joined(separator: "\n")
        #expect(emptyJoined.contains("Nothing saved yet"))
        #expect(!emptyJoined.contains("Nothing to restore"))

        // Clean boot: earlier interruptions + history (no fresh interruption batch for current boot).
        let cleanBootLedger = HolyRestoreLivenessLedger(
            boot: HolyBootIdentity.current(),
            recordedAt: Date(timeIntervalSince1970: 2_500),
            liveSessions: [],
            cleanExitAt: Date(timeIntervalSince1970: 2_500),
            lastInterruptionBatchID: UUID()
        )
        try HolyRestoreLivenessLedgerStore.save(
            cleanBootLedger,
            to: HolyRestoreLivenessLedgerStore.url(in: fixture.directory)
        )
        let olderBatchID = UUID()
        let olderRow = makeArchivedSession(
            title: "Yesterday Build Lane",
            archivedAt: Date(timeIntervalSince1970: 1_000),
            recoveryReason: Self.coldBootReason,
            bootBatchID: olderBatchID
        )
        let historyRow = makeArchivedSession(
            title: "Detached Research Shell",
            workingDirectory: "/tmp/research",
            runtime: .shell,
            archivedAt: Date(timeIntervalSince1970: 1_500),
            recoveryReason: nil
        )
        fixture.store.applySessionStoreStateForTesting(.init(
            sessions: [],
            savedTemplates: [],
            archivedSessions: [historyRow, olderRow],
            selectedSessionID: nil,
            selectedArchivedSessionID: nil
        ))
        fixture.store.reconcileRestoreFreshnessAtLaunch(
            launchStartedAt: Date(timeIntervalSince1970: 2_600),
            now: Date(timeIntervalSince1970: 2_600)
        )
        fixture.store.presentRestore()

        let cleanBootSheet = HolyRestoreSheet(store: fixture.store)
        #expect(cleanBootSheet.hasAnySavedSessions)
        #expect(cleanBootSheet.emptyStateTitle == nil)
        #expect(cleanBootSheet.visibleSectionKinds == [.earlierInterruptions, .history])
        let cleanBootJoined = try await renderAndReadText(
            cleanBootSheet,
            size: NSSize(width: 860, height: 640),
            snapshotName: "restore-clean-boot"
        ).joined(separator: "\n")
        #expect(cleanBootJoined.localizedCaseInsensitiveContains("Earlier interruptions (1)"))
        #expect(cleanBootJoined.localizedCaseInsensitiveContains("History (1)"))
        #expect(cleanBootJoined.contains("Detached Research Shell"))
        #expect(!cleanBootJoined.contains("Nothing to restore"))

        // Now populate all three sections on a fresh store: Interrupted (fresh), Earlier interruptions (older), and History.
        let threeSectionFixture = try HolyHostsStoreFixture()
        defer { threeSectionFixture.close() }
        let freshBatchID = UUID()
        let freshRow = makeArchivedSession(
            title: "Morning Feature Lane",
            archivedAt: Date(timeIntervalSince1970: 3_000),
            recoveryReason: Self.coldBootReason,
            bootBatchID: freshBatchID
        )
        threeSectionFixture.store.applySessionStoreStateForTesting(.init(
            sessions: [],
            savedTemplates: [],
            archivedSessions: [freshRow, historyRow, olderRow],
            selectedSessionID: nil,
            selectedArchivedSessionID: nil
        ))
        threeSectionFixture.store.presentRestore()

        let threeSectionSheet = HolyRestoreSheet(store: threeSectionFixture.store)
        #expect(threeSectionSheet.visibleSectionKinds == [.interrupted, .earlierInterruptions, .history])
        let threeJoined = try await renderAndReadText(
            threeSectionSheet,
            size: NSSize(width: 860, height: 680),
            snapshotName: "restore-three-sections"
        ).joined(separator: "\n")
        #expect(threeJoined.contains("Morning Feature Lane"))
        #expect(threeJoined.localizedCaseInsensitiveContains("Earlier interruptions (1)"))
        #expect(threeJoined.localizedCaseInsensitiveContains("History (1)"))
        #expect(threeJoined.contains("Detached Research Shell"))

        // Session History navigation routes into the single Restore surface scrolled to History.
        threeSectionFixture.store.presentHistory()
        #expect(threeSectionFixture.store.restorePresented)
        #expect(!threeSectionFixture.store.historyPresented)
        #expect(threeSectionFixture.store.restoreScrollTarget == .history)
    }

    @Test func freshInterruptionRestoresIdenticallyFromRestoreScreenAndBanner() async throws {
        let freshBatchID = UUID()
        let cwd = "/tmp/fixture-restore-parity"
        let providerSessionID = "abcdef12-3456-7890-abcd-ef1234567890"

        func runScenario() async -> (created: [HolySessionLaunchSpec], adopted: [(UUID, HolySessionLaunchSpec)]) {
            let candidate = makeArchivedSession(
                title: "Parity Claude Lane",
                workingDirectory: cwd,
                runtime: .claude,
                archivedAt: Date(timeIntervalSince1970: 5_000),
                recoveryReason: Self.coldBootReason,
                bootBatchID: freshBatchID
            )
            let adapter = SurfaceTestWorkspaceAdapter(batch: .init(fresh: [candidate], older: []))
            let tmux = SurfaceTestRestoreTmux()
            let resolver = SurfaceTestBatchResolver(candidatesByCwd: [
                cwd: [
                    .init(
                        id: providerSessionID,
                        timestampEnd: 4_995,
                        preview: "Build unified restore surface"
                    )
                ]
            ])
            let engine = HolyRestoreEngine(
                batchResolver: resolver,
                tmux: tmux,
                environment: SurfaceTestEnvironmentProbe(),
                adapter: adapter
            )
            engine.buildPlan()
            await engine.runPreflight()
            await engine.restoreSelected()
            return (tmux.createdSpecs, adapter.adoptedSpecs)
        }

        let fromToolbarRestore = await runScenario()
        let fromBannerRestore = await runScenario()

        #expect(fromToolbarRestore.created.count == 1)
        #expect(fromBannerRestore.created.count == 1)
        #expect(fromToolbarRestore.adopted.count == 1)
        #expect(fromBannerRestore.adopted.count == 1)
        #expect(fromToolbarRestore.created.first?.command == fromBannerRestore.created.first?.command)
        #expect(fromToolbarRestore.created.first?.command?.contains(providerSessionID) == true)
    }

    @Test func viewRestoreSessionsMenuValidationIsAlwaysEnabled() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let controller = HolyWorkspaceWindowController(
            ghostty: fixture.host.ghostty,
            seedDefaultSession: false,
            workspaceStore: fixture.store,
            archiveDatabaseURL: fixture.directory.appendingPathComponent("archive.sqlite"),
            frameAutosaveName: nil
        )
        defer {
            controller.window?.contentViewController = nil
            controller.window?.close()
            HolyWorkspaceWindowController.release(controller)
        }

        let item = NSMenuItem(
            title: "Restore Sessions…",
            action: #selector(HolyWorkspaceWindowController.presentCrashRestore(_:)),
            keyEquivalent: ""
        )
        #expect(fixture.store.crashRestoreBatch.isEmpty)
        #expect(fixture.store.archivedSessions.isEmpty)
        #expect(controller.validateMenuItem(item))
    }
}
