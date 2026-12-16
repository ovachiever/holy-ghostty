import AppKit
import Foundation
import SwiftUI
import Testing
import Vision
@testable import Ghostty

@MainActor
// swiftlint:disable:next type_name
struct HolySessionMenuAndOverflowRetirementTests {
    private func makeRemoteFixtureProfile(host: HolyRemoteHostRecord, socketName: String) -> HolyLaunchProfile {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Studio Shell")
        spec.transport = .init(kind: .ssh, sshDestination: host.sshDestination)
        spec.tmux = .init(socketName: socketName, sessionName: "fixture-remote", createIfMissing: false)
        return HolyLaunchProfile(
            name: "Studio SSH",
            sourceKind: .remoteHost,
            sourceRemoteHostID: host.id,
            launchSpec: spec
        )
    }

    private func makeIsolatedLocalProfile(socketName: String) -> HolyLaunchProfile {
        var spec = HolySessionLaunchSpec.interactiveTmuxShell(title: "Local Fixture Shell")
        spec.transport = .local
        spec.tmux = .init(socketName: socketName, sessionName: "fixture-local-default", createIfMissing: false)
        return HolyLaunchProfile(
            name: "Local Mac",
            sourceKind: .localDefault,
            launchSpec: spec
        )
    }

    private func subviews(of root: NSView) -> [NSView] {
        var result: [NSView] = []
        var queue: [NSView] = [root]
        while !queue.isEmpty {
            let current = queue.removeFirst()
            result.append(current)
            queue.append(contentsOf: current.subviews)
        }
        return result
    }

    private func renderAndReadText<V: View>(
        _ view: V,
        size: NSSize,
        snapshotName: String? = nil
    ) async throws -> (lines: [String], popupButtons: [NSPopUpButton], pullDownButtons: [HolyNewPullDownNSButton]) {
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

        let allViews = subviews(of: hosting)
        let popupButtons = allViews.compactMap { $0 as? NSPopUpButton }
        let pullDownButtons = allViews.compactMap { $0 as? HolyNewPullDownNSButton }

        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)

        if let snapshotName {
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            let snapshotDir = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent(".dev/mn-413611", isDirectory: true)
            try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
            try png.write(to: snapshotDir.appendingPathComponent("\(snapshotName).png"))
        }

        let cgImage = try #require(bitmap.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return (lines, popupButtons, pullDownButtons)
    }

    @Test func sessionMenuContainsHarnessesHostsRowActionsHistoryAndUsageWithNoShortcutCollisions() async throws {
        let mainMenu = try #require(NSApp.mainMenu)
        let topTitles = mainMenu.items.map(\.title)
        let viewIndex = try #require(topTitles.firstIndex(of: "View"))
        let sessionIndex = try #require(topTitles.firstIndex(of: "Session"))
        let hostsIndex = try #require(topTitles.firstIndex(of: "Hosts"))
        #expect(viewIndex < sessionIndex)
        #expect(sessionIndex < hostsIndex)

        let sessionMenu = try #require(mainMenu.items[sessionIndex].submenu)
        let topSessionItems = sessionMenu.items.map { $0.isSeparatorItem ? "---" : $0.title }
        #expect(topSessionItems == [
            "New Session",
            "New Shell in Folder…",
            "New Harness Session",
            "New Shell On",
            "---",
            "Duplicate Session",
            "Reattach",
            "Detach From Roster",
            "Kill from Roster",
            "Sweep Done Workers…",
            "---",
            "Session History…",
            "Claude Usage…",
        ])

        for title in topSessionItems {
            #expect(!title.localizedCaseInsensitiveContains("Profile"))
            #expect(!title.localizedCaseInsensitiveContains("Template"))
        }

        // Detach, History and Usage carry no shortcut: bare ⌘W is War Plan's,
        // and History lives inside Restore (⌘R, View menu).
        let sessionShortcuts = Dictionary(
            uniqueKeysWithValues: sessionMenu.items.filter { !$0.isSeparatorItem }.map {
                ($0.title, $0.keyEquivalent.isEmpty ? "" : shortcutGlyphs(for: $0))
            }
        )
        #expect(sessionShortcuts == [
            "New Session": "⌘N",
            "New Shell in Folder…": "",
            "New Harness Session": "",
            "New Shell On": "",
            "Duplicate Session": "⌥⌘D",
            "Reattach": "⌥⌘R",
            "Detach From Roster": "",
            "Kill from Roster": "⌥⌘K",
            "Sweep Done Workers…": "",
            "Session History…": "",
            "Claude Usage…": "",
        ])

        let harnessSubmenu = try #require(sessionMenu.item(withTitle: "New Harness Session")?.submenu)
        HolySessionMenuBuilder.populateHarnessesMenu(harnessSubmenu, from: nil)
        #expect(harnessSubmenu.items.map(\.title) == [
            "Claude Code…",
            "Codex…",
            "Antigravity…",
            "Holy Shoggoth…",
            "OpenCode…",
        ])

        // Walk the entire main menu and prove zero shortcut collisions.
        var seenShortcuts: [String: String] = [:]
        func walkShortcuts(in menu: NSMenu, path: String) {
            for item in menu.items {
                let itemPath = "\(path) > \(item.title)"
                if !item.keyEquivalent.isEmpty {
                    let mods = item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control])
                    let signature = "\(mods.rawValue):\(item.keyEquivalent.lowercased())"
                    #expect(seenShortcuts[signature] == nil, "Shortcut collision between \(seenShortcuts[signature] ?? "") and \(itemPath)")
                    seenShortcuts[signature] = itemPath
                }
                if let sub = item.submenu, item.title != "Services" {
                    walkShortcuts(in: sub, path: itemPath)
                }
            }
        }
        walkShortcuts(in: mainMenu, path: "MainMenu")

        // Verify responder wiring and selection-based validation.
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let localProfile = makeIsolatedLocalProfile(socketName: fixture.socket)
        let remoteHost = fixture.remoteHost("Studio")
        let remoteProfile = makeRemoteFixtureProfile(host: remoteHost, socketName: fixture.socket)
        fixture.store.setLaunchProfilesForTesting([localProfile, remoteProfile], defaultProfileID: remoteProfile.id)

        let hostsSubmenu = try #require(sessionMenu.item(withTitle: "New Shell On")?.submenu)
        HolySessionMenuBuilder.populateHostsMenu(hostsSubmenu, from: fixture.store)
        #expect(hostsSubmenu.item(withTitle: "Local Mac")?.state == .off)
        #expect(hostsSubmenu.item(withTitle: "Studio SSH")?.state == .on)
        let defaultHostSubmenu = try #require(hostsSubmenu.item(withTitle: "Default Host")?.submenu)
        #expect(defaultHostSubmenu.item(withTitle: "Studio SSH")?.state == .on)
        #expect(defaultHostSubmenu.item(withTitle: "Local Mac")?.state == .off)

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
        for item in sessionMenu.items where !item.isSeparatorItem && item.submenu == nil {
            let action = try #require(item.action)
            #expect(controller.responds(to: action), "Controller missing \(action)")
            #expect(appDelegate.responds(to: action), "AppDelegate missing \(action)")
        }

        // With no selected session, all four row actions are disabled.
        let duplicateItem = try #require(sessionMenu.item(withTitle: "Duplicate Session"))
        let reattachItem = try #require(sessionMenu.item(withTitle: "Reattach"))
        let detachItem = try #require(sessionMenu.item(withTitle: "Detach From Roster"))
        let killItem = try #require(sessionMenu.item(withTitle: "Kill from Roster"))
        let historyItem = try #require(sessionMenu.item(withTitle: "Session History…"))
        let sweepItem = try #require(sessionMenu.item(withTitle: "Sweep Done Workers…"))
        let usageItem = try #require(sessionMenu.item(withTitle: "Claude Usage…"))

        #expect(!controller.validateMenuItem(duplicateItem))
        #expect(!controller.validateMenuItem(reattachItem))
        #expect(!controller.validateMenuItem(detachItem))
        #expect(!controller.validateMenuItem(killItem))
        #expect(controller.validateMenuItem(historyItem))
        #expect(controller.validateMenuItem(sweepItem))
        #expect(!controller.validateMenuItem(usageItem))

        // Select a fixture tmux-backed session: row actions enable.
        fixture.store.setLaunchProfilesForTesting([localProfile], defaultProfileID: localProfile.id)
        controller.createNewDefaultSession(nil)
        #expect(fixture.store.sessions.count == 1)
        #expect(controller.validateMenuItem(duplicateItem))
        #expect(controller.validateMenuItem(reattachItem))
        #expect(controller.validateMenuItem(detachItem))
        #expect(controller.validateMenuItem(killItem))

        // Enable Claude Usage guard flag -> Claude Usage… enables and presents.
        fixture.store.claudeUsageGuardInstalled = true
        #expect(controller.validateMenuItem(usageItem))
        controller.presentClaudeUsage(nil)
        #expect(fixture.store.claudeUsagePresented)

        // Sweep Done Workers… only presents its sheet; reading and closing wait for the sheet.
        // A presented sheet must never read this machine's estate from a test.
        fixture.store.workerSweepFetch = { _ in throw CancellationError() }
        controller.presentWorkerSweep(nil)
        #expect(fixture.store.workerSweepPresented)
        fixture.store.workerSweepPresented = false

        // Session History… routes to unified Restore scrolled to History.
        controller.presentSessionHistory(nil)
        #expect(fixture.store.restorePresented)
        #expect(fixture.store.restoreScrollTarget == .history)

        // Render visual snapshot of the Session menu + harness submenu.
        let sessionMenuPreview = VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                ForEach(topTitles, id: \.self) { title in
                    Text(title)
                        .font(.system(size: 13, weight: title == "Session" ? .bold : .regular))
                        .foregroundStyle(title == "Session" ? HolyGhosttyTheme.halo : HolyGhosttyTheme.textPrimary)
                        .padding(.horizontal, title == "Session" ? 8 : 0)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(title == "Session" ? HolyGhosttyTheme.bgSurface : Color.clear)
                        )
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(HolyGhosttyTheme.bgElevated)

            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(sessionMenu.items.enumerated()), id: \.offset) { _, item in
                        if item.isSeparatorItem {
                            Divider().padding(.vertical, 4)
                        } else {
                            HStack {
                                Text(item.title)
                                    .font(.system(size: 13))
                                    .foregroundStyle(HolyGhosttyTheme.textPrimary)
                                Spacer()
                                if item.submenu != nil {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(HolyGhosttyTheme.textTertiary)
                                } else if !item.keyEquivalent.isEmpty {
                                    Text(shortcutGlyphs(for: item))
                                        .font(.system(size: 12))
                                        .foregroundStyle(HolyGhosttyTheme.textTertiary)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                        }
                    }
                }
                .frame(width: 240)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(HolyGhosttyTheme.bgElevated))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(HolyGhosttyTheme.border, lineWidth: 1))

                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(harnessSubmenu.items.enumerated()), id: \.offset) { _, item in
                        Text(item.title)
                            .font(.system(size: 13))
                            .foregroundStyle(HolyGhosttyTheme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(width: 200)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(HolyGhosttyTheme.bgElevated))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(HolyGhosttyTheme.border, lineWidth: 1))
                .padding(.top, 56)
            }
            .padding(.leading, 180)
            .padding(.top, 2)

            Spacer()
        }
        .background(HolyGhosttyTheme.bg)

        let (ocrLines, _, _) = try await renderAndReadText(
            sessionMenuPreview,
            size: NSSize(width: 680, height: 380),
            snapshotName: "session-menu"
        )
        let joined = ocrLines.joined(separator: "\n")
        #expect(joined.contains("New Session"))
        #expect(joined.contains("Antigravity"))
    }

    @Test func rosterNewPullDownUsesNativeMenuItemCheckmarksAndRetiresProfileTemplateWording() async throws {
        #expect(!HolySessionRosterView.hasLegacyOverflowMenu)

        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }

        let localProfile = makeIsolatedLocalProfile(socketName: fixture.socket)
        let studioHost = fixture.remoteHost("Studio")
        let studioProfile = makeRemoteFixtureProfile(host: studioHost, socketName: fixture.socket)
        fixture.store.setLaunchProfilesForTesting([localProfile, studioProfile], defaultProfileID: studioProfile.id)

        let rosterView = HolySessionRosterView(
            store: fixture.store,
            onPresentRemoteHosts: { fixture.store.presentRemoteHosts() },
            onPresentRestore: { fixture.store.presentRestore() },
            onPresentHistory: { fixture.store.presentHistory() },
            onToggleCollapse: {}
        )

        let summary = rosterView.newPullDownSummary
        #expect(summary.harnessTitles == [
            "Claude Code…",
            "Codex…",
            "Antigravity…",
            "Holy Shoggoth…",
            "OpenCode…",
        ])
        #expect(summary.hostNames == ["Local Mac", "Studio SSH"])
        #expect(summary.defaultHostID == studioProfile.id)

        let (_, popupButtons, pullDownButtons) = try await renderAndReadText(
            rosterView,
            size: NSSize(width: 340, height: 420),
            snapshotName: nil
        )
        #expect(popupButtons.isEmpty, "The header overflow menu is retired and no NSPopUpButton pull-down strips checkmarks")
        #expect(pullDownButtons.count == 1, "Exactly one New split pull-down chevron button exists")

        // Verify the actual AppKit NSMenu built by the New chevron uses real
        // NSMenuItem.state == .on checkmarks and carries zero Profile/Template wording.
        let pullDownButton = try #require(pullDownButtons.first)
        let menu = try #require(pullDownButton.buildPullDownMenu())

        let allItems = flattenedItems(in: menu)
        let allTitles = allItems.map(\.title)
        for title in allTitles {
            #expect(!title.localizedCaseInsensitiveContains("Profile"), "Legacy Profile wording leaked: \(title)")
            #expect(!title.localizedCaseInsensitiveContains("Template"), "Legacy Template wording leaked: \(title)")
        }
        let checkedItems = allItems.filter { $0.state == .on }
        #expect(checkedItems.map(\.title) == ["Studio SSH"])

        // Invoking the Local Mac item under Default Host flips the persisted default checkmark.
        let defaultHostItems = allItems.suffix(2)
        let localDefaultItem = try #require(defaultHostItems.first(where: { $0.title == "Local Mac" }) as? HolyBlockMenuItem)
        localDefaultItem.invokeHandler(nil)
        let updatedMenu = try #require(pullDownButton.buildPullDownMenu())
        #expect(flattenedItems(in: updatedMenu).filter { $0.state == .on }.map(\.title) == ["Local Mac"])
        fixture.store.setDefaultLaunchProfile(studioProfile)

        // Render a faithful visual preview of the New pull-down with its native ✓ column.
        let pullDownPreview = VStack(alignment: .leading, spacing: 8) {
            rosterView
                .frame(width: 340, height: 110)

            VStack(alignment: .leading, spacing: 3) {
                Text("Harnesses")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
                ForEach(summary.harnessTitles, id: \.self) { title in
                    Text("    \(title)")
                        .font(.system(size: 12))
                        .foregroundStyle(HolyGhosttyTheme.textPrimary)
                }
                Divider().padding(.vertical, 3)
                Text("    New Shell in Folder…")
                    .font(.system(size: 12))
                    .foregroundStyle(HolyGhosttyTheme.textPrimary)
                Divider().padding(.vertical, 3)
                Text("New Shell On")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
                ForEach(fixture.store.launchProfiles) { profile in
                    Text("    \(profile.name)")
                        .font(.system(size: 12))
                        .foregroundStyle(HolyGhosttyTheme.textPrimary)
                }
                Divider().padding(.vertical, 3)
                Text("Default Host")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
                ForEach(fixture.store.launchProfiles) { profile in
                    HStack(spacing: 4) {
                        Text(profile.id == summary.defaultHostID ? "✓" : " ")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(HolyGhosttyTheme.textPrimary)
                            .frame(width: 14, alignment: .leading)
                        Text(profile.name)
                            .font(.system(size: 12))
                            .foregroundStyle(HolyGhosttyTheme.textPrimary)
                    }
                }
            }
            .padding(10)
            .frame(width: 230, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(HolyGhosttyTheme.bgElevated))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(HolyGhosttyTheme.border, lineWidth: 1))
            .padding(.leading, 12)

            Spacer()
        }
        .background(HolyGhosttyTheme.bg)

        let (pullDownOCR, _, _) = try await renderAndReadText(
            pullDownPreview,
            size: NSSize(width: 360, height: 440),
            snapshotName: "new-pulldown"
        )
        #expect(pullDownOCR.joined(separator: "\n").contains("Studio SSH"))
        #expect(pullDownOCR.joined(separator: "\n").contains("Default Host"))

        // Verify Keep Mac Awake lives in the Holy Ghostty app menu and survives relaunch.
        let mainMenu = try #require(NSApp.mainMenu)
        let appMenu = try #require(mainMenu.items.first?.submenu)
        let keepAwakeItem = try #require(appMenu.item(withTitle: "Keep Mac Awake While Remote Sessions Attached"))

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

        #expect(fixture.store.keepAwakeWhileRemoteAttached == true)
        #expect(controller.validateMenuItem(keepAwakeItem))
        #expect(keepAwakeItem.state == .on)

        controller.toggleKeepAwakeWhileRemoteAttached(keepAwakeItem)
        #expect(fixture.store.keepAwakeWhileRemoteAttached == false)
        #expect(controller.validateMenuItem(keepAwakeItem))
        #expect(keepAwakeItem.state == .off)
        #expect(HolyWorkspaceStore.readKeepAwakePreference(from: fixture.keepAwakeDefaults) == false)

        controller.toggleKeepAwakeWhileRemoteAttached(keepAwakeItem)
        #expect(HolyWorkspaceStore.readKeepAwakePreference(from: fixture.keepAwakeDefaults) == true)
    }

    private func flattenedItems(in menu: NSMenu) -> [NSMenuItem] {
        var result: [NSMenuItem] = []
        for item in menu.items {
            if !item.isSeparatorItem {
                result.append(item)
            }
            if let sub = item.submenu {
                sub.update()
                sub.delegate?.menuNeedsUpdate?(sub)
                result.append(contentsOf: flattenedItems(in: sub))
            }
        }
        return result
    }

    private func shortcutGlyphs(for item: NSMenuItem) -> String {
        let mods = item.keyEquivalentModifierMask
        var result = ""
        if mods.contains(.control) { result += "⌃" }
        if mods.contains(.option) { result += "⌥" }
        if mods.contains(.shift) { result += "⇧" }
        if mods.contains(.command) { result += "⌘" }
        result += item.keyEquivalent.uppercased()
        return result
    }
}
