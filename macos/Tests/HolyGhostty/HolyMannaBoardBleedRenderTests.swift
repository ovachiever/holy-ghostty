import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Ghostty

/// 2026-11-02: Erik's board showed a digest drawn through the TRACK column
/// and the "‹ terminal" crumb pushed off the left edge. The row was grep
/// filtered to one item, under the `all` filter, with `[claim & build]`
/// showing. This draws exactly that state offscreen from a captured
/// `manna state --json` so the defect can be seen, then fixed, then proven.
struct HolyMannaBoardBleedRenderTests {
    @Test @MainActor func grepFilteredRowWithWorkerButtonRendersOffscreen() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let statePath = environment["HOLY_BOARD_RENDER_STATE_JSON"],
              let outputPath = environment["HOLY_BOARD_RENDER_DIR"] else {
            return
        }
        let stateJSON = try String(contentsOfFile: statePath, encoding: .utf8)
        let itemID = environment["HOLY_BOARD_RENDER_ITEM"] ?? "mn-ed3cc3"
        let outputDirectory = URL(fileURLWithPath: outputPath)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let defaults = UserDefaults.standard
        let columnsKey = "holy.board.columns.v1"
        let previousColumns = defaults.object(forKey: columnsKey)
        defer {
            if let previousColumns {
                defaults.set(previousColumns, forKey: columnsKey)
            } else {
                defaults.removeObject(forKey: columnsKey)
            }
        }
        defaults.set("", forKey: columnsKey)

        let client = HolyMannaBoardClient { _, _ in
            .init(stdout: stateJSON, stderr: "", exitCode: 0)
        }
        let store = HolyMannaBoardModeStore(client: client, digestService: BleedDigestStub())
        store.present(context: .init(boardRoot: "/Users/erik/Custom-Coding/aldebaran-group", remoteHost: nil))
        for _ in 0 ..< 400 where store.state == nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        _ = try #require(store.state)
        store.selectFilter(.all)
        store.grep = itemID
        store.selectItem(itemID)
        for _ in 0 ..< 100 where store.isDigestLoading {
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        for width: CGFloat in [1_512, 2_000, 2_600] {
            let view = HolyMannaBoardView(store: store, onDismiss: {}, onFocusPeer: { _ in false })
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: 700)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 150_000_000)
            hosting.layoutSubtreeIfNeeded()
            let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            let url = outputDirectory.appendingPathComponent("grep-all-width-\(Int(width)).png")
            try png.write(to: url)
            print("HOLY_BOARD_RENDER wrote: \(url.path)")
            window.contentView = nil
        }
        store.dismiss()
    }
}

private actor BleedDigestStub: HolyMannaBoardDigesting {
    func presentations(
        for items: [HolyMannaBoardItem],
        context: HolyMannaBoardContext,
        allowGeneration: Bool,
        retryAttempt: Int
    ) async throws -> [HolyMannaPresentationResult] {
        items.map { item in
            .init(
                itemID: item.id,
                digest: item.digest ?? item.titlePlain,
                summary: item.summary ?? item.titlePlain,
                contentHash: HolyMannaBoardDigestService.contentHash(for: item),
                model: "bleed-stub",
                wasCached: true
            )
        }
    }
}
