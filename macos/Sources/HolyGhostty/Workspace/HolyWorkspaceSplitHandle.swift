import AppKit
import SwiftUI

/// A native mouse target keeps resizing independent of the moving SwiftUI layout.
struct HolyWorkspaceSplitHandle: NSViewRepresentable {
    let help: String
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void
    var onDoubleClick: (() -> Void)?

    func makeNSView(context: Context) -> HolyWorkspaceSplitHandleView {
        HolyWorkspaceSplitHandleView()
    }

    func updateNSView(_ view: HolyWorkspaceSplitHandleView, context: Context) {
        view.toolTip = help
        view.setAccessibilityLabel(help)
        view.onDrag = onDrag
        view.onEnd = onEnd
        view.onDoubleClick = onDoubleClick
    }
}

final class HolyWorkspaceSplitHandleView: NSView {
    var onDrag: (CGFloat) -> Void = { _ in }
    var onEnd: () -> Void = {}
    var onDoubleClick: (() -> Void)?
    private var startX: CGFloat?
    private var isHovering = false
    private var hoverTrackingArea: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2, let onDoubleClick {
            startX = nil
            onDoubleClick()
            return
        }
        startX = event.locationInWindow.x
        onDrag(0)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startX else { return }
        onDrag(event.locationInWindow.x - startX)
    }

    override func mouseUp(with event: NSEvent) {
        guard let startX else { return }
        onDrag(event.locationInWindow.x - startX)
        finishDrag()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { finishDrag() }
    }

    private func finishDrag() {
        guard startX != nil else { return }
        startX = nil
        onEnd()
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(HolyGhosttyTheme.border.opacity(isHovering ? 0.9 : 0.65)).setFill()
        bounds.fill()
        NSColor(HolyGhosttyTheme.textTertiary.opacity(isHovering ? 0.48 : 0.16)).setFill()
        let grip = NSRect(x: bounds.midX - 1.5, y: bounds.midY - 20, width: 3, height: 40)
        NSBezierPath(roundedRect: grip, xRadius: 1.5, yRadius: 1.5).fill()
    }
}
