import AppKit
import SwiftUI

// MARK: - Theme

enum HolyGhosttyTheme {

    // MARK: Backgrounds (neutral darks, tight range)
    static let bg = Color(red: 0.04, green: 0.04, blue: 0.05)
    static let bgElevated = Color(red: 0.07, green: 0.07, blue: 0.09)
    static let bgSurface = Color(red: 0.10, green: 0.10, blue: 0.12)

    // MARK: Halo — primary brand accent (logo's golden halo)
    static let halo = Color(red: 0.88, green: 0.75, blue: 0.35)

    // MARK: Accent — informational blue (calmer than old cyan)
    static let accent = Color(red: 0.45, green: 0.65, blue: 0.82)
    static let accentSoft = Color(red: 0.40, green: 0.48, blue: 0.58)
    static let noteAccent = Color(red: 0.95, green: 0.57, blue: 0.22)
    static let leadAccent = Color(red: 0.24, green: 0.86, blue: 0.78)

    // MARK: Semantic
    static let success = Color(red: 0.35, green: 0.75, blue: 0.52)
    static let warning = Color(red: 0.92, green: 0.68, blue: 0.28)
    static let danger = Color(red: 0.92, green: 0.38, blue: 0.38)

    // MARK: Text hierarchy
    static let textPrimary = Color.white.opacity(0.88)
    static let textSecondary = Color.white.opacity(0.48)
    static let textTertiary = Color.white.opacity(0.28)

    // MARK: Borders
    static let border = Color.white.opacity(0.05)
    static let borderActive = Color.white.opacity(0.10)

    // MARK: Crash-batch recency ramp (restore sheet)
    //
    // Ranked by recency, never by health: rank 0 is always the newest crash
    // and the ramp descends by SATURATION, not by hue parade — the newest
    // batch is a cool blue mist, the previous one the palette's warm
    // counterweight (a dusty rose far below danger's saturation, so a wash
    // can never read as an alarm), the third a muted mauve between them, and
    // everything older converges to the neutral scale's cool grey. Hue
    // carries identity only while recency makes identity useful. None of
    // these are status colors — health stays with success/warning/danger —
    // and none sit near the amber banner or the gold primary buttons.
    static let crashBatchNewest = Color(red: 0.48, green: 0.66, blue: 0.86)
    static let crashBatchPrevious = Color(red: 0.84, green: 0.55, blue: 0.58)
    static let crashBatchThird = Color(red: 0.62, green: 0.58, blue: 0.70)
    static let crashBatchStale = Color(red: 0.55, green: 0.56, blue: 0.60)

    /// The hue for a crash's recency rank (0 = newest). Everything at rank 3
    /// or older shares the stale grey — age past three crashes stops being
    /// worth a color of its own.
    static func crashBatchHue(rank: Int) -> Color {
        switch rank {
        case 0: return crashBatchNewest
        case 1: return crashBatchPrevious
        case 2: return crashBatchThird
        default: return crashBatchStale
        }
    }

    /// Row wash: a mist, not a paint bucket. The batch hue at this opacity
    /// over the dark chrome groups rows without competing with text.
    static let crashBatchWashOpacity: Double = 0.08
    /// The 2.5pt leading edge that names the batch even where the wash is
    /// too soft to call.
    static let crashBatchEdgeOpacity: Double = 0.55
    static let crashBatchEdgeWidth: CGFloat = 2.5
    /// The 6pt lineage tick and the group header's swatch read as objects,
    /// not washes, so they carry the hue near full strength.
    static let crashBatchTickOpacity: Double = 0.85

    // MARK: Legacy aliases
    static let backgroundTop = bg
    static let backgroundBottom = bg
    static let panel = bgElevated
    static let panelElevated = bgSurface
    static let mutedBorder = Color.white.opacity(0.03)
    static let mutedText = textSecondary
}

// MARK: - Backdrop

struct HolyGhosttyBackdrop: View {
    var body: some View {
        HolyGhosttyTheme.bg
            .ignoresSafeArea()
    }
}

// MARK: - Panel (minimal container — just padding, no chrome)

struct HolyGhosttyPanel<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(10)
    }
}

// MARK: - Empty State

struct HolyGhosttyEmptyStateView: View {
    let title: String
    let subtitle: String
    var symbol: String = "rectangle.stack.badge.minus"

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(HolyGhosttyTheme.textTertiary)

            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(HolyGhosttyTheme.textSecondary)

            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(HolyGhosttyTheme.textTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
    }
}

// MARK: - Surface Frame (with halo glow — the signature move)

struct HolyGhosttySurfaceFrame<Content: View>: View {
    let title: String?
    let halo: Bool
    let content: Content

    init(title: String? = nil, halo: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.halo = halo
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return content
            .clipShape(shape)
            .overlay(
                shape.stroke(
                    halo ? HolyGhosttyTheme.halo.opacity(0.28) : HolyGhosttyTheme.border,
                    lineWidth: halo ? 1 : 0.5
                )
                // Decoration must not obscure the terminal's tracking area
                // or become the target of its selection and link clicks.
                .allowsHitTesting(false)
            )
            .background(
                // Cast the halo from a static shape so Core Animation rasterizes
                // the shadow once, instead of re-deriving it from the live
                // terminal layer on every rendered frame.
                shape
                    .fill(Color.black)
                    .shadow(color: halo ? HolyGhosttyTheme.halo.opacity(0.15) : .clear, radius: 16, x: 0, y: 0)
                    .shadow(color: halo ? HolyGhosttyTheme.halo.opacity(0.08) : .clear, radius: 36, x: 0, y: 2)
            )
    }
}

// MARK: - Section Header (single quiet label)

struct HolyGhosttySectionHeader: View {
    let eyebrow: String
    let title: String
    let subtitle: String?

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(HolyGhosttyTheme.textTertiary)
            .textCase(.uppercase)
            .tracking(0.6)
    }
}

// MARK: - Stat Pill (reduced to inline text — no container)

struct HolyGhosttyStatPill: View {
    let label: String
    let value: String
    var tint: Color = HolyGhosttyTheme.textSecondary

    var body: some View {
        Text(value)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(tint)
            .lineLimit(1)
    }
}

// MARK: - Status Dot (smaller, no glow)

struct HolyGhosttyStatusDot: View {
    let color: Color

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
    }
}

// MARK: - Close Button (the one icon-only affordance)

/// The dismiss affordance: a quiet circular X. Icon-only is earned exactly
/// here, because the glyph is the one convention every user already reads
/// without a label — and a word invented for the occasion ("Keep for Later")
/// costs more thought than the X it replaced. It still carries a tooltip and
/// an accessibility label, so nothing is lost to a screen reader.
///
/// Every dismissible Holy surface uses this, so "close" looks identical
/// wherever it appears.
struct HolyGhosttyCloseButton: View {
    /// Two sizes, both on the scale: `standard` for surface headers,
    /// `compact` for inline bars where the row height is the constraint.
    enum Size {
        case standard
        case compact

        var diameter: CGFloat { self == .standard ? 22 : 18 }
        var glyphSize: CGFloat { self == .standard ? 10 : 9 }
    }

    let action: () -> Void
    var size: Size = .standard
    /// Spoken by VoiceOver and shown on hover. Says what closing does when
    /// "Close" alone would be vague.
    var label: String = "Close"
    /// Binds the button to Escape. True for the primary dismiss of a modal
    /// surface, false for an inline bar that Escape should not touch.
    var isCancelAction: Bool = false

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: size.glyphSize, weight: .semibold))
                .foregroundStyle(
                    isHovering ? HolyGhosttyTheme.textPrimary : HolyGhosttyTheme.textSecondary
                )
                .frame(width: size.diameter, height: size.diameter)
                .background(
                    Circle().fill(
                        HolyGhosttyTheme.bgSurface.opacity(isHovering ? 1 : 0.55)
                    )
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(isCancelAction ? .cancelAction : nil)
        .onHover { isHovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

// MARK: - Action Button (tighter, more native)

struct HolyGhosttyActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(configuration.isPressed ? HolyGhosttyTheme.bgSurface : HolyGhosttyTheme.bgElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(HolyGhosttyTheme.border, lineWidth: 0.5)
            )
            .foregroundStyle(HolyGhosttyTheme.textPrimary)
    }
}

// MARK: - Prominent Button (the one primary action on a surface)

/// Filled halo-gold button for the single primary action of a surface.
/// Everything else on the same surface stays in the quiet action style, so
/// under stress the eye lands here first.
struct HolyGhosttyProminentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(HolyGhosttyTheme.halo.opacity(configuration.isPressed ? 0.72 : 0.92))
            )
            .foregroundStyle(Color.black.opacity(0.85))
    }
}
