import AppKit
import SwiftUI
import Testing
#if canImport(HolyWorkspaceChromeFixture)
@testable import HolyWorkspaceChromeFixture
#else
@testable import Ghostty
#endif

/// Only owned, invisible fixture windows. No terminal surfaces or session store.
@MainActor
@Suite(.serialized)
struct HolyWorkspaceSplitHandleTests {
    @Test func dragUsesWindowCoordinatesWhenHandleMoves() throws {
        let (window, handle) = fixture()
        defer { window.close() }
        var translations: [CGFloat] = []
        var ends = 0
        handle.onDrag = { translation in
            translations.append(translation)
            handle.frame.origin.x = 272 + translation
        }
        handle.onEnd = { ends += 1 }
        handle.mouseDown(with: try event(.leftMouseDown, x: 276, window: window))
        handle.mouseDragged(with: try event(.leftMouseDragged, x: 300, window: window))
        handle.mouseDragged(with: try event(.leftMouseDragged, x: 340, window: window))
        handle.mouseUp(with: try event(.leftMouseUp, x: 320, window: window))
        #expect(translations == [0, 24, 64, 44])
        #expect(handle.frame.origin.x == 316)
        #expect(ends == 1)
    }

    @Test func nextDragStartsFromItsOwnPointerPosition() throws {
        let (window, handle) = fixture()
        defer { window.close() }
        var translations: [CGFloat] = []
        handle.onDrag = { translations.append($0) }
        handle.mouseDown(with: try event(.leftMouseDown, x: 276, window: window))
        handle.mouseUp(with: try event(.leftMouseUp, x: 320, window: window))
        handle.mouseDown(with: try event(.leftMouseDown, x: 320, window: window))
        handle.mouseUp(with: try event(.leftMouseUp, x: 290, window: window))
        #expect(translations == [0, 44, 0, -30])
    }

    @Test func unmountCancelsDragAndIgnoresLaterEvents() throws {
        let (window, handle) = fixture()
        defer { window.close() }
        var translations: [CGFloat] = []
        var ends = 0
        handle.onDrag = { translations.append($0) }
        handle.onEnd = { ends += 1 }
        handle.mouseDown(with: try event(.leftMouseDown, x: 276, window: window))
        handle.removeFromSuperview()
        handle.mouseDragged(with: try event(.leftMouseDragged, x: 320, window: window))
        handle.mouseUp(with: try event(.leftMouseUp, x: 320, window: window))
        #expect(translations == [0])
        #expect(ends == 1)
    }

    @Test func callbacksCanUpdateWithoutResettingTheDrag() throws {
        let (window, handle) = fixture()
        defer { window.close() }
        handle.mouseDown(with: try event(.leftMouseDown, x: 276, window: window))
        var translation: CGFloat?
        handle.onDrag = { translation = $0 }
        handle.mouseDragged(with: try event(.leftMouseDragged, x: 340, window: window))
        #expect(translation == 64)
    }

    @Test func hitAreaCoversFullHeightAndAcceptsBackgroundClick() throws {
        let (window, handle) = fixture()
        defer { window.close() }
        let content = try #require(window.contentView)
        for y in [1.0, 250, 499] {
            for x in [272.5, 276, 279.5] {
                #expect(content.hitTest(NSPoint(x: x, y: y)) === handle)
            }
        }
        #expect(content.hitTest(NSPoint(x: 271, y: 250)) !== handle)
        #expect(!handle.mouseDownCanMoveWindow)
        #expect(handle.acceptsFirstMouse(for: nil))
    }

    @Test func swiftUIEmbeddingKeepsTheDividerAsMouseTarget() throws {
        let (window, _) = fixture()
        defer { window.close() }
        let hosting = NSHostingView(rootView: HStack(spacing: 0) {
            Color.clear.frame(width: 272)
            HolyWorkspaceSplitHandle(help: "Resize", onDrag: { _ in }, onEnd: {})
                .frame(width: 8)
                .frame(maxHeight: .infinity)
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.frame(width: 1_000, height: 500))
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        var candidates: [NSView] = [hosting]
        var handle: HolyWorkspaceSplitHandleView?
        while let view = candidates.popLast() {
            if let divider = view as? HolyWorkspaceSplitHandleView { handle = divider }
            candidates.append(contentsOf: view.subviews)
        }
        let divider = try #require(handle)
        #expect(divider.bounds.size == NSSize(width: 8, height: 500))
        for y in [1.0, 250, 499] {
            let point = hosting.convert(NSPoint(x: 4, y: y), from: divider)
            #expect(hosting.hitTest(point) === divider)
        }
    }

    private func fixture() -> (NSWindow, HolyWorkspaceSplitHandleView) {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1_000, height: 500),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let handle = HolyWorkspaceSplitHandleView(frame: NSRect(x: 272, y: 0, width: 8, height: 500))
        window.contentView?.addSubview(handle)
        return (window, handle)
    }

    private func event(_ type: NSEvent.EventType, x: CGFloat, window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: 250), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
    }
}
