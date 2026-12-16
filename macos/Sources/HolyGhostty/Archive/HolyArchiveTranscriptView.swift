import AppKit
import SwiftUI

/// UTF-16 offsets are the common coordinate system for TextKit, find and
/// visible-message copy. The document owns text, never a view per message.
struct HolyArchiveTranscriptDocument {
    struct Entry {
        let id: String
        let role: HolyArchiveMessageRole
        let heading: NSRange
        let body: NSRange

        var range: NSRange {
            NSRange(location: heading.location, length: NSMaxRange(body) - heading.location)
        }
    }

    let text: String
    let entries: [Entry]

    init(sessionID: String, projectPath: String, messages: [HolyArchiveMessage], isLoading: Bool) {
        var text = "session  \(sessionID)\npath     \(projectPath)\nmessages \(messages.count)\n\n"
        var offset = text.utf16.count
        var entries: [Entry] = []
        for (index, message) in messages.enumerated() {
            let heading = "[\(index + 1)] \(message.role.rawValue.uppercased())\n"
            let headingRange = NSRange(location: offset, length: heading.utf16.count)
            let bodyRange = NSRange(location: NSMaxRange(headingRange), length: message.content.utf16.count)
            text += heading + message.content + "\n\n"
            offset = NSMaxRange(bodyRange) + 2
            entries.append(Entry(id: message.id, role: message.role, heading: headingRange, body: bodyRange))
        }
        text += messages.isEmpty
            ? (isLoading ? "loading…" : "(no messages found)")
            : "━ end of transcript ━  \(HolyArchivePresentation.transcriptLegend)"
        self.text = text
        self.entries = entries
    }

    func matches(for query: String) -> [NSRange] {
        guard !query.isEmpty else { return [] }
        let source = text as NSString
        return entries.flatMap { entry in
            let body = source.substring(with: entry.body)
            return HolyArchiveTranscriptFind.ranges(of: query, in: body).map {
                let local = NSRange($0, in: body)
                return NSRange(location: entry.body.location + local.location, length: local.length)
            }
        }
    }

    /// First message intersecting the viewport, in logarithmic time. Metadata,
    /// separators and the footer cannot masquerade as a visible message.
    func messageID(intersecting characters: NSRange) -> String? {
        guard characters.location != NSNotFound, characters.length > 0 else { return nil }
        var lower = 0
        var upper = entries.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if NSMaxRange(entries[middle].range) <= characters.location {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        guard lower < entries.count, entries[lower].range.location < NSMaxRange(characters) else { return nil }
        return entries[lower].id
    }
}

struct HolyArchiveTranscriptView: NSViewRepresentable {
    let sessionID: String
    let projectPath: String
    let messages: [HolyArchiveMessage]
    let isLoading: Bool
    let find: String
    let matchIndex: Int
    let onVisibleMessage: (String?) -> Void

    func makeNSView(context: Context) -> HolyArchiveTranscriptScrollView {
        HolyArchiveTranscriptScrollView()
    }

    func updateNSView(_ view: HolyArchiveTranscriptScrollView, context: Context) {
        view.update(self)
    }

    static func dismantleNSView(_ view: HolyArchiveTranscriptScrollView, coordinator: ()) {
        view.onVisibleMessage = nil
    }
}

/// TextKit windows glyph layout inside one native document. In particular,
/// never ask for the full document's usedRect or ensureLayout: either would
/// turn initial display into work proportional to the entire transcript.
final class HolyArchiveTranscriptScrollView: NSScrollView {
    let textView: NSTextView
    private(set) var transcript: HolyArchiveTranscriptDocument?
    private var input: HolyArchiveTranscriptView?
    private var matches: [NSRange] = []
    var onVisibleMessage: ((String?) -> Void)?
    private var visibilityPending = false
    private var visibilityNeedsPublish = false
    private var lastVisibleID: String?

    init() {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        layout.backgroundLayoutEnabled = false
        storage.addLayoutManager(layout)
        let container = NSTextContainer(containerSize: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        textView = NSTextView(frame: .zero, textContainer: container)
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = false
        borderType = .noBorder
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: HolyMannaBoardMetrics.s4, height: HolyMannaBoardMetrics.s2)
        textView.setAccessibilityLabel("Archive transcript")
        documentView = textView
        contentView.postsBoundsChangedNotifications = true
        contentView.postsFrameChangedNotifications = true
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged), name: name, object: contentView)
        }
    }

    required init?(coder: NSCoder) { nil }

    deinit { NotificationCenter.default.removeObserver(self) }

    func update(_ value: HolyArchiveTranscriptView) {
        onVisibleMessage = value.onVisibleMessage
        let replaced = input?.sessionID != value.sessionID || input?.projectPath != value.projectPath
            || input?.messages != value.messages || input?.isLoading != value.isLoading
        let queryChanged = replaced || input?.find != value.find
        let matchChanged = queryChanged || input?.matchIndex != value.matchIndex
        if replaced {
            let sameSession = input?.sessionID == value.sessionID
            let anchor = sameSession ? lastVisibleID : nil
            let document = HolyArchiveTranscriptDocument(
                sessionID: value.sessionID, projectPath: value.projectPath,
                messages: value.messages, isLoading: value.isLoading
            )
            transcript = document
            textView.textStorage?.setAttributedString(attributed(document))
            if let anchor, let entry = document.entries.first(where: { $0.id == anchor }) {
                textView.scrollRangeToVisible(entry.heading)
            } else {
                textView.scrollToBeginningOfDocument(nil)
            }
            visibilityNeedsPublish = true
        }
        if queryChanged, let transcript, let layout = textView.layoutManager {
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: textView.textStorage?.length ?? 0))
            matches = transcript.matches(for: value.find)
            for match in matches {
                layout.addTemporaryAttribute(
                    .backgroundColor, value: NSColor(HolyMannaBoardPalette.select).withAlphaComponent(0.35),
                    forCharacterRange: match
                )
            }
        }
        if matchChanged, matches.indices.contains(value.matchIndex) {
            // Navigate to the actual occurrence, including multiple hits in
            // one long message. Do not replace the user's native selection.
            textView.scrollRangeToVisible(matches[value.matchIndex])
        }
        input = value
        viewportChanged()
    }

    private func attributed(_ document: HolyArchiveTranscriptDocument) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = HolyMannaBoardMetrics.bodySize * (HolyMannaBoardMetrics.bodyLineHeight - 1)
        let result = NSMutableAttributedString(string: document.text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: HolyMannaBoardMetrics.bodySize, weight: .regular),
            .foregroundColor: NSColor(HolyMannaBoardPalette.faint),
            .paragraphStyle: paragraph
        ])
        for entry in document.entries {
            let color: Color
            switch entry.role {
            case .user: color = HolyMannaBoardPalette.green
            case .assistant: color = HolyMannaBoardPalette.violet
            case .tool: color = HolyMannaBoardPalette.blue
            default: color = HolyMannaBoardPalette.muted
            }
            result.addAttribute(.foregroundColor, value: NSColor(color), range: entry.heading)
            result.addAttribute(.foregroundColor, value: NSColor(HolyMannaBoardPalette.text), range: entry.body)
        }
        return result
    }

    func visibleMessageID() -> String? {
        guard let transcript, let layout = textView.layoutManager, let container = textView.textContainer,
              !textView.visibleRect.isEmpty else { return nil }
        let origin = textView.textContainerOrigin
        let viewport = textView.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: viewport, in: container)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        return transcript.messageID(intersecting: characters)
    }

    @objc private func viewportChanged() {
        // AppKit may report several bounds changes while laying out a viewport.
        // Coalesce them and publish outside SwiftUI's update pass. The callback
        // reads the current document, so replaced sessions cannot publish stale IDs.
        guard !visibilityPending else { return }
        visibilityPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.visibilityPending = false
            let id = self.visibleMessageID()
            guard self.visibilityNeedsPublish || id != self.lastVisibleID else { return }
            self.visibilityNeedsPublish = false
            self.lastVisibleID = id
            self.onVisibleMessage?(id)
        }
    }
}
