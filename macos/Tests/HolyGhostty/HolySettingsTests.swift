import AppKit
import Foundation
import Testing
@testable import Ghostty

@MainActor
struct HolySettingsTests {
    @Test func routesAllFiveTabsAndKeepsOwnerDismissalScoped() {
        let presenter = HolySettingsPresenter()
        let first = NSObject(), second = NSObject()
        #expect(HolySettingsTab.allCases.map(\.title) == [
            "General", "AI & Models", "Harnesses & Indicators", "Security & Automation", "Data & Recovery"
        ])
        for tab in HolySettingsTab.allCases {
            presenter.select(tab, for: first)
            #expect(presenter.selectedTab == tab)
            #expect(presenter.presentedOwner == ObjectIdentifier(first))
        }
        presenter.select(.aiAndModels, for: second)
        presenter.dismiss(for: first)
        #expect(presenter.presentedOwner == ObjectIdentifier(second))
        #expect(presenter.selectedTab == .aiAndModels)
        presenter.dismiss(for: second)
        #expect(presenter.presentedOwner == nil)
    }

    @Test func settingsShortcutIsReservedBeforeTerminalBindings() throws {
        func event(_ key: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 1, windowNumber: 0, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: 43))
        }
        #expect(AppDelegate.isSettingsShortcut(try event(",", .command)))
        #expect(AppDelegate.isSettingsShortcut(try event(",", [.command, .capsLock])))
        #expect(!AppDelegate.isSettingsShortcut(try event(",", [.command, .shift])))
        #expect(!AppDelegate.isSettingsShortcut(try event(",", [.command, .option])))
        #expect(!AppDelegate.isSettingsShortcut(try event(",", [.command, .control])))
        #expect(!AppDelegate.isSettingsShortcut(try event(",", [])))
        #expect(!AppDelegate.isSettingsShortcut(try event("r", .command)))
    }

    @Test func databaseSizeIncludesJournalsAndReportsAbsence() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("fixture.sqlite")
        #expect(HolySettingsDatabaseSize.description(at: database) == "Not created yet")
        try Data(repeating: 0, count: 1_000).write(to: database)
        try Data(repeating: 0, count: 2_000).write(to: URL(fileURLWithPath: database.path + "-wal"))
        try Data(repeating: 0, count: 3_000).write(to: URL(fileURLWithPath: database.path + "-shm"))
        #expect(HolySettingsDatabaseSize.description(at: database) ==
                ByteCountFormatter.string(fromByteCount: 6_000, countStyle: .file))
    }

    @Test func appMenuHasEightActionsAndServices() throws {
        let menu = try #require(try menuDocument().nodes(forXPath: "//menu[@systemMenu='apple']").first)
        let items = try menu.nodes(forXPath: "items/menuItem[not(@isSeparatorItem)]").compactMap { $0 as? XMLElement }
        #expect(items.map { $0.attribute(forName: "title")?.stringValue ?? "" } == [
            "About Holy Ghostty", "Check for Updates...", "Welcome & Setup…", "Preferences…", "Services",
            "Hide Holy Ghostty", "Hide Others", "Show All", "Quit Holy Ghostty"
        ])
        #expect(try items.filter { try !$0.nodes(forXPath: "connections/action").isEmpty }.count == 8)
        let preferences = try #require(items.first { $0.attribute(forName: "title")?.stringValue == "Preferences…" })
        #expect(preferences.attribute(forName: "keyEquivalent")?.stringValue == ",")
        #expect(try preferences.nodes(forXPath: "connections/action/@selector").first?.stringValue == "openConfig:")
    }

    @Test func menuShortcutsHaveNoCollisionsAndRestoreLivesInSession() throws {
        let document = try menuDocument()
        var seen: Set<String> = []
        for item in try document.nodes(forXPath: "//menuItem[@keyEquivalent]").compactMap({ $0 as? XMLElement }) {
            let key = item.attribute(forName: "keyEquivalent")?.stringValue ?? ""
            guard !key.isEmpty else { continue }
            let modifier = try item.nodes(forXPath: "modifierMask").first as? XMLElement
            let flags = modifier.map { element in
                ["command", "option", "shift", "control"].filter { element.attribute(forName: $0)?.stringValue == "YES" }
            } ?? ["command"]
            #expect(seen.insert(flags.joined(separator: "+") + ":" + key.lowercased()).inserted)
        }
        let restore = try #require(try document.nodes(forXPath: "//menuItem[@title='Restore Sessions…']").first)
        #expect((restore.parent?.parent as? XMLElement)?.attribute(forName: "title")?.stringValue == "Session")
        let session = try #require(restore.parent)
        let titles = try session.nodes(forXPath: "menuItem/@title").compactMap(\.stringValue)
        #expect(titles.firstIndex(of: "Session History…") == titles.firstIndex(of: "Restore Sessions…").map { $0 + 1 })
        #expect(try document.nodes(forXPath: "//menuItem[@title='War Plan']/@keyEquivalent").isEmpty)
        let reference = try #require(try document.nodes(forXPath: "//menuItem[@title='Ghostty Terminal Config Reference']").first)
        #expect(try reference.nodes(forXPath: "@keyEquivalent").isEmpty)
    }

    @Test func menuOutletsReferenceExistingObjects() throws {
        let document = try menuDocument()
        let ids = try document.nodes(forXPath: "//*[@id]/@id").compactMap(\.stringValue)
        #expect(Set(ids).count == ids.count)
        for destination in try document.nodes(forXPath: "//outlet/@destination").compactMap(\.stringValue) {
            #expect(ids.contains(destination))
        }
    }

    @Test func changedUserInterfaceSourcesContainNoEmDashesOrRetiredPresenter() throws {
        let paths = [
            "Sources/App/AppDelegate.swift", "Sources/App/MainMenu.xib",
            "Sources/HolyGhostty/Workspace/HolySettingsView.swift",
            "Sources/HolyGhostty/Workspace/HolyIntelligenceSettingsView.swift",
            "Sources/HolyGhostty/Workspace/HolyWelcomeSetupView.swift",
            "Sources/HolyGhostty/Workspace/HolyWorkspaceView.swift",
            "Sources/HolyGhostty/App/HolyWorkspaceWindowController.swift",
            "Sources/HolyGhostty/Board/HolyMannaBoardView.swift",
            "Tests/HolyGhostty/HolySettingsTests.swift", "Tests/HolyGhostty/HolyWorkspaceShortcutTests.swift",
            "Tests/HolyGhostty/HolyIntelligenceRouterTests.swift"
        ]
        for path in paths {
            let source = try String(contentsOf: Self.macosRoot.appendingPathComponent(path), encoding: .utf8)
            #expect(!source.contains("\u{2014}"), "Unexpected punctuation in \(path)")
            if path.hasPrefix("Sources/") {
                #expect(!source.contains("HolyIntelligenceSettings" + "Presenter"))
            }
        }
    }

    private func menuDocument() throws -> XMLDocument {
        try XMLDocument(contentsOf: Self.macosRoot.appendingPathComponent("Sources/App/MainMenu.xib"))
    }

    private static var macosRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
}
