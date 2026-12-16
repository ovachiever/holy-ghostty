import AppKit
import Foundation
import SwiftUI
import Testing
import Vision
@testable import Ghostty

private final class ManageHostsAuditBox: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var unlockedMarkers: [(marker: String, reason: String)] = []

    func recordUnlock(marker: String, reason: String) {
        lock.withLock { unlockedMarkers.append((marker, reason)) }
    }
}

@MainActor
struct HolyHostsMenuAndManageHostsTests {
    private func renderAndReadText<V: View>(
        _ view: V,
        size: NSSize = NSSize(width: 960, height: 640),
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
        try await Task.sleep(for: .milliseconds(80))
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
                .appendingPathComponent(".dev/mn-401c45-snapshots", isDirectory: true)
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

    @Test func mainMenuCarriesHostsBetweenViewAndWindowAndWiresEverySelector() async throws {
        let mainMenu = try #require(NSApp.mainMenu)
        let topTitles = mainMenu.items.map(\.title)
        let viewIndex = try #require(topTitles.firstIndex(of: "View"))
        let hostsIndex = try #require(topTitles.firstIndex(of: "Hosts"))
        let windowIndex = try #require(topTitles.firstIndex(of: "Window"))
        #expect(viewIndex < hostsIndex)
        #expect(hostsIndex < windowIndex)

        let hostsMenu = try #require(mainMenu.items[hostsIndex].submenu)
        let itemDescriptions = hostsMenu.items.map { $0.isSeparatorItem ? "---" : $0.title }
        #expect(itemDescriptions == [
            "New SSH Host…",
            "Import from SSH Config",
            "Import Tailscale Macs",
            "---",
            "Manage Hosts…",
            "---",
            "Attach…",
        ])

        // Attach is reached from the roster toolbar and this menu; it holds no
        // shortcut, so no Hosts item does.
        let attachItem = try #require(hostsMenu.item(withTitle: "Attach…"))
        #expect(attachItem.keyEquivalent.isEmpty)
        let hostsShortcuts = hostsMenu.items.map(\.keyEquivalent).filter { !$0.isEmpty }
        #expect(hostsShortcuts.isEmpty)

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

        let appDelegate = try #require(NSApp.delegate as? AppDelegate)
        for item in hostsMenu.items where !item.isSeparatorItem {
            let action = try #require(item.action)
            #expect(controller.responds(to: action), "Workspace controller missing \(action)")
            #expect(appDelegate.responds(to: action), "AppDelegate fallback missing \(action)")
            #expect(controller.validateMenuItem(item))
        }

        // Render a clean visual card of the live MainMenu Hosts submenu structure for .dev/mn-401c45/.
        let menuPreview = VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 18) {
                ForEach(topTitles, id: \.self) { title in
                    Text(title)
                        .font(.system(size: 13, weight: title == "Hosts" ? .bold : .regular))
                        .foregroundStyle(title == "Hosts" ? HolyGhosttyTheme.halo : HolyGhosttyTheme.textPrimary)
                        .padding(.horizontal, title == "Hosts" ? 8 : 0)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(title == "Hosts" ? HolyGhosttyTheme.bgSurface : Color.clear)
                        )
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(HolyGhosttyTheme.bgElevated)

            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(hostsMenu.items.enumerated()), id: \.offset) { _, item in
                    if item.isSeparatorItem {
                        Divider().padding(.vertical, 4)
                    } else {
                        HStack {
                            Text(item.title)
                                .font(.system(size: 13))
                                .foregroundStyle(HolyGhosttyTheme.textPrimary)
                            Spacer()
                            if !item.keyEquivalent.isEmpty {
                                Text("⇧⌘\(item.keyEquivalent.uppercased())")
                                    .font(.system(size: 12))
                                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                    }
                }
            }
            .frame(width: 260)
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(HolyGhosttyTheme.bgElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(HolyGhosttyTheme.border, lineWidth: 1)
            )
            .padding(.leading, 210)
            .padding(.top, 2)

            Spacer()
        }
        .background(HolyGhosttyTheme.bg)

        let menuOCR = try await renderAndReadText(
            menuPreview,
            size: NSSize(width: 640, height: 280),
            snapshotName: "hosts-menu"
        ).joined(separator: "\n")
        #expect(menuOCR.contains("New SSH Host"))
        #expect(menuOCR.contains("Manage Hosts"))
        #expect(menuOCR.contains("Attach"))

        // Action routing on the controller.
        controller.createRemoteSSHHost(nil)
        #expect(fixture.store.manageHostsPresented)
        #expect(fixture.store.remoteHosts.count == 1)

        controller.presentAttachSessions(nil)
        #expect(fixture.store.remoteHostsPresented)
        #expect(!fixture.store.manageHostsPresented)
    }

    @Test func manageHostsPerformsEditDeleteReadinessAndCleanupBlocksWithFixtures() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }

        // Add + edit + delete through store CRUD used by Manage Hosts.
        fixture.store.createAndPresentManageHosts()
        let created = try #require(fixture.store.remoteHosts.first)
        var edited = created
        edited.label = "Studio Fixture"
        edited.sshDestination = "fixture studio"
        edited.tmuxSocketName = "holy"
        fixture.store.upsertRemoteHost(edited)
        #expect(fixture.store.remoteHosts.first?.displayTitle == "Studio Fixture")
        #expect(fixture.store.remoteHosts.first?.sshDestination == "fixture studio")
        #expect(fixture.store.remoteHosts.first?.tmuxSocketName == "holy")
        #expect(fixture.saves.recorded.contains("remote-hosts"))

        let audit = ManageHostsAuditBox()
        let block = HolyHostLinkCleanupBlock(
            marker: "cleanup-blocked-fixture",
            digest: "digest-123",
            host: "studio-fixture",
            pid: "22002",
            start: "darwin:123:000001",
            pgid: "22002",
            socket: "holy",
            state: "live",
            observed: "matching helper process"
        )
        let dependencies = HolyManageHostsDependencies(
            loadCleanupBlocks: { _ in [block] },
            unlockCleanupBlock: { unlocked, _, reason in
                audit.recordUnlock(marker: unlocked.marker, reason: reason)
            }
        )

        let manageText = try await renderAndReadText(
            HolyManageHostsSheet(store: fixture.store, dependencies: dependencies),
            size: NSSize(width: 980, height: 640),
            snapshotName: "manage-hosts-sheet"
        ).joined(separator: "\n")

        #expect(manageText.contains("Manage Hosts"))
        #expect(manageText.contains("Studio Fixture"))
        #expect(manageText.contains("Save"))
        #expect(manageText.contains("Delete Host"))
        #expect(manageText.contains("CLI Readiness"))
        #expect(manageText.contains("Cleanup Blocks"))
        #expect(manageText.contains("Not checked."))

        let cleanupText = try await renderAndReadText(
            HolyHostLinkCleanupSheet(host: edited, dependencies: dependencies),
            size: NSSize(width: 680, height: 520),
            snapshotName: "manage-hosts-cleanup-sheet"
        ).joined(separator: "\n")

        #expect(cleanupText.contains("Cleanup Blocks: Studio Fixture"))
        #expect(cleanupText.contains("cleanup-blocked-fixture"))
        #expect(cleanupText.contains("Review Unlock"))

        try await dependencies.unlockCleanupBlock(block, edited, "verified helper exited")
        #expect(audit.unlockedMarkers.first?.marker == "cleanup-blocked-fixture")
        #expect(audit.unlockedMarkers.first?.reason == "verified helper exited")

        fixture.store.deleteRemoteHost(edited)
        #expect(fixture.store.remoteHosts.isEmpty)
    }

    @Test func attachShowsNoHostsYetAndRoutesHostConfigErrorsToManageHosts() async throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }

        let emptyHostsText = try await renderAndReadText(
            HolyRemoteHostsSheet(store: fixture.store),
            size: NSSize(width: 1_040, height: 700),
            snapshotName: "attach-no-hosts-yet"
        ).joined(separator: "\n")

        #expect(emptyHostsText.contains("No hosts yet"))
        #expect(emptyHostsText.contains("Manage Hosts"))

        #expect(HolyWorkspaceStore.isHostConfigurationError(
            "The SSH destination is not safe to use. Save a normal host alias or user@host value first."
        ))
        #expect(HolyWorkspaceStore.isHostConfigurationError(
            "Host studio; marker cleanup-blocked-1; Open Hosts > Cleanup Blocks > Unlock."
        ))
        #expect(!HolyWorkspaceStore.isHostConfigurationError("tmux server is not running"))
    }
}
