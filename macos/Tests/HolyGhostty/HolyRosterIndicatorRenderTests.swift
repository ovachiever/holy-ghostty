import AppKit
import Foundation
import GhosttyKit
import SwiftUI
import Testing
@testable import Ghostty

/// Draws every roster indicator offscreen and reads the pixels back, so
/// "visibly different" is measured instead of asserted (mn-81584f). The
/// hosting window is never ordered on screen. With
/// TEST_RUNNER_HOLY_INDICATOR_RENDER_DIR set, the PNGs are kept there for a
/// human look.
struct HolyRosterIndicatorRenderTests {
    @Test @MainActor func issueStripStaysOneLineAndDismissalsFollowExactSessionAndIssue() {
        let id = UUID(), other = UUID()
        let issue = "Metadata could not be sent.\n" + String(repeating: "Long detail. ", count: 40)
        let view = HolySessionIssueStrip(issue: issue, onDismiss: {})
        let size = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 300, height: 1000))
        #expect(size.height == 22)
        #expect(size.width <= 300)
        var state = HolySessionIssueDismissals()
        #expect(state.visibleIssue(sessionID: id, issues: [nil, " ", issue]) == issue)
        state.dismiss(issue, sessionID: id)
        #expect(state.visibleIssue(sessionID: id, issues: [issue]) == nil)
        #expect(state.visibleIssue(sessionID: other, issues: [issue]) == issue)
        #expect(state.visibleIssue(sessionID: id, issues: [issue, "Attachment changed"]) == "Attachment changed")
        #expect(state.visibleIssue(sessionID: id, issues: [nil, nil, nil]) == nil)
    }

    @Test @MainActor func sidebarRowNeverGrowsAnInlineIssueParagraph() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let app = try #require(fixture.host.ghostty.app)
        let session = HolySession(record: .init(launchSpec: .interactiveShell(title: "Worker")),
            app: app, environment: fixture.viewers.environment)
        let row = HolyRosterRow(session: session, primaryTitle: "Worker", paneLabel: nil, paneSlot: nil,
            coordination: .empty, attention: face(.inactive, "circle.fill"), isSelected: true,
            onSelect: {}, onAssignToPane: { _ in }, isPaneZoomed: false, onTogglePaneZoom: {},
            onRemoveFromSplit: {}, onBreakSplit: {}, onDuplicate: {}, canReattach: false, onReattach: {},
            onArchive: {}, canKillTmux: false, onKillTmux: {}, commandHeld: false, pointerInRoster: false,
            killPending: false, onInstantKill: { _ in }, onRename: { _ in }, onSetNote: { _ in }, onSetFocus: { _ in })
        let healthy = NSHostingController(rootView: row).sizeThatFits(in: CGSize(width: 240, height: 1000))
        session.remoteAttachmentIssue = String(repeating: "Attachment failed with a long explanation.\n", count: 20)
        let unhealthy = NSHostingController(rootView: row).sizeThatFits(in: CGSize(width: 240, height: 1000))
        #expect(healthy == unhealthy, "issues belong only in the focused terminal strip")
    }

    /// The orb is drawn this many times its roster size so its strokes are
    /// many pixels wide and a shape is unambiguous in the bitmap.
    private static let magnification: CGFloat = 8
    private static let rosterSlot: CGFloat = 18

    @Test @MainActor func theUnverifiedOrbIsEightStillDashesAndNothingElseLooksLikeIt() async throws {
        let environment = ProcessInfo.processInfo.environment
        let outputDirectory = URL(fileURLWithPath: environment["HOLY_INDICATOR_RENDER_DIR"]
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("holy-indicator-render").path)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let unverified = try await render(
            .unverifiedWork(envelope: nil), name: "unverified-work", into: outputDirectory
        )
        // A ring of eight separate dashes with nothing in the middle.
        #expect(unverified.inkComponents == 8)
        #expect(unverified.centerIsBackground)

        let others: [(String, HolySessionAttentionPresentation)] = [
            ("working", face(.working, "circle.dotted")),
            ("needs-user-question", face(.needsUser, "questionmark.bubble.fill")),
            ("needs-user-failed", face(.needsUser, "exclamationmark.bubble.fill")),
            ("conflict", face(.conflict, "exclamationmark.triangle.fill")),
            ("unread", face(.unread, "circle.fill")),
            ("used-today", face(.usedToday, "circle.fill")),
            ("inactive", face(.inactive, "circle.fill")),
            ("sleeping", face(.sleeping, "zzz")),
        ]
        for (name, presentation) in others {
            let other = try await render(presentation, name: name, into: outputDirectory)
            #expect(other.pixels != unverified.pixels, "\(name) rendered the same pixels")
            // Every other state is one or two solid marks, never a dashed ring.
            #expect(other.inkComponents < unverified.inkComponents, "\(name) has \(other.inkComponents) separate marks")
            #expect(other.inkComponents > 0, "\(name) rendered nothing")
        }
        // The three states it must never be mistaken for all fill their centre:
        // the spinner's hub and both request bubbles.
        for name in ["working", "needs-user-question", "needs-user-failed"] {
            let presentation = try #require(others.first { $0.0 == name }?.1)
            let other = try await render(presentation, name: name, into: outputDirectory)
            #expect(!other.centerIsBackground, "\(name) is hollow at its centre")
        }
    }

    private func face(_ kind: HolySessionAttentionKind, _ symbol: String) -> HolySessionAttentionPresentation {
        .init(kind: kind, symbolName: symbol, title: kind.rawValue, detail: nil, isProminent: false, becameAvailableAt: nil)
    }

    private struct Rendering {
        let pixels: [UInt8]
        let inkComponents: Int
        let centerIsBackground: Bool
    }

    @MainActor
    private func render(
        _ attention: HolySessionAttentionPresentation,
        name: String,
        into directory: URL
    ) async throws -> Rendering {
        let side = Self.rosterSlot * Self.magnification
        let view = ZStack {
            Color.black
            HolyRosterIndicator(
                attention: attention, commandHeld: false, pointerInRoster: false,
                killPending: false, sessionTitle: name, onKill: { _ in }
            )
            .scaleEffect(Self.magnification)
        }
        .frame(width: side, height: side)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: side, height: side)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        // Two turns of the main loop let SwiftUI settle its layout.
        try await Task.sleep(nanoseconds: 150_000_000)
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        window.contentView = nil
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: directory.appendingPathComponent("\(name).png"))

        let width = bitmap.pixelsWide
        let height = bitmap.pixelsHigh
        var pixels: [UInt8] = []
        pixels.reserveCapacity(width * height * 3)
        var ink = [Bool](repeating: false, count: width * height)
        let background = try #require(bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
        func channels(_ color: NSColor) -> [UInt8] {
            [color.redComponent, color.greenComponent, color.blueComponent].map { UInt8(($0 * 255).rounded()) }
        }
        let backgroundChannels = channels(background)
        for y in 0 ..< height {
            for x in 0 ..< width {
                let color = try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let value = channels(color)
                pixels.append(contentsOf: value)
                ink[y * width + x] = value != backgroundChannels
            }
        }

        // Count the separate marks: flood-fill the ink, eight-connected.
        var components = 0
        var visited = [Bool](repeating: false, count: width * height)
        for start in 0 ..< width * height where ink[start] && !visited[start] {
            components += 1
            var stack = [start]
            visited[start] = true
            while let index = stack.popLast() {
                let x = index % width
                let y = index / width
                for dy in -1 ... 1 {
                    for dx in -1 ... 1 where dx != 0 || dy != 0 {
                        let nx = x + dx
                        let ny = y + dy
                        guard nx >= 0, ny >= 0, nx < width, ny < height else { continue }
                        let next = ny * width + nx
                        if ink[next], !visited[next] {
                            visited[next] = true
                            stack.append(next)
                        }
                    }
                }
            }
        }
        return Rendering(
            pixels: pixels,
            inkComponents: components,
            centerIsBackground: !ink[(height / 2) * width + width / 2]
        )
    }
}
