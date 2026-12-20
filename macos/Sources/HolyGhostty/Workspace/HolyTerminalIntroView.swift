import AppKit
import SwiftUI

// MARK: - Intro Presenter & Choreography

/// Terminal pixel-shader intro scene inspired by 24-bit half-block demoscene
/// terminal graphics and powered by Holy's own `HolyGhosttyLogoASCII` artwork.
/// Plays once in the main terminal viewport on first launch before sliding into
/// Welcome & Setup, and can be replayed anytime from Help > Replay Intro.
@MainActor
final class HolyTerminalIntroPresenter: ObservableObject {
    static let shared = HolyTerminalIntroPresenter()

    enum Mode: Equatable, Sendable {
        case firstRunThenSetup
        case warmBoot
        case standaloneReplay

        var isFastBoot: Bool { self == .warmBoot }
    }

    @Published private(set) var presentedOwner: ObjectIdentifier?
    @Published private(set) var mode: Mode = .standaloneReplay
    private var completionHandler: (@MainActor () -> Void)?

    func present(
        for owner: AnyObject,
        mode: Mode = .standaloneReplay,
        onComplete: (@MainActor () -> Void)? = nil
    ) {
        presentedOwner = ObjectIdentifier(owner)
        self.mode = mode
        completionHandler = onComplete
    }

    func isPresented(for owner: AnyObject) -> Bool {
        presentedOwner == ObjectIdentifier(owner)
    }

    /// Completes the intro and invokes any chained follow-up (such as presenting
    /// Welcome & Setup on first launch).
    func advance(for owner: AnyObject? = nil) {
        if let owner, presentedOwner != ObjectIdentifier(owner) { return }
        guard presentedOwner != nil else { return }
        let callback = completionHandler
        presentedOwner = nil
        completionHandler = nil
        callback?()
    }

    /// Cancels a replay without invoking chained follow-ups; on first launch,
    /// Escape still hands off cleanly to Welcome & Setup so setup is not lost.
    func cancel(for owner: AnyObject? = nil) {
        if let owner, presentedOwner != ObjectIdentifier(owner) { return }
        guard presentedOwner != nil else { return }
        let shouldChain = (mode == .firstRunThenSetup)
        let callback = completionHandler
        presentedOwner = nil
        completionHandler = nil
        if shouldChain {
            callback?()
        }
    }
}

enum HolyTerminalIntroContent {
    static let durationSeconds: Double = 6.2
    static let autoAdvanceSeconds: Double = 7.4
    static let warmBootAutoAdvanceSeconds: Double = 1.65
    static let headline = "Every AI lab. Every repo. One command deck."
    static let warmBootHeadline = "Command deck ready."
    static let subheadline = "Native Metal terminal speed, persistent tmux fleets, cross-lab Lead & Worker teams."
    static let firstRunFooterHint = "Enter or Space to continue to Setup   ·   Esc to skip"
    static let warmBootFooterHint = "Any key or click to jump straight in"
    static let replayFooterHint = "Enter, Space, or Esc to return to workspace"

    struct HarnessOrb: Equatable, Identifiable, Sendable {
        let id: String
        let label: String
        let red: Double
        let green: Double
        let blue: Double
    }

    static let harnessOrbs: [HarnessOrb] = [
        .init(id: "claude", label: "Claude", red: 0.90, green: 0.56, blue: 0.34),
        .init(id: "codex", label: "Codex", red: 0.36, green: 0.78, blue: 0.62),
        .init(id: "antigravity", label: "Antigravity", red: 0.45, green: 0.66, blue: 0.98),
        .init(id: "droid", label: "Droid", red: 0.88, green: 0.75, blue: 0.35),
        .init(id: "cursor", label: "Cursor", red: 0.68, green: 0.56, blue: 0.96),
        .init(id: "amp", label: "Amp", red: 0.94, green: 0.47, blue: 0.52),
        .init(id: "opencode", label: "OpenCode", red: 0.46, green: 0.82, blue: 0.88),
    ]

    static func typedPrefix(_ text: String, elapsed: Double, start: Double, charsPerSecond: Double) -> String {
        guard elapsed > start else { return "" }
        let count = Int(((elapsed - start) * charsPerSecond).rounded(.down))
        guard count > 0 else { return "" }
        if count >= text.count { return text }
        return String(text.prefix(count))
    }

    static func summaryLine(readyLabCount: Int?, librarySessionCount: Int?, isIndexedCount: Bool = true) -> String {
        let sessionTail = isIndexedCount ? "indexed in Library." : "found, indexing into Library."
        switch (readyLabCount, librarySessionCount) {
        case let (labs?, sessions?) where labs > 0 && sessions > 0:
            let labWord = labs == 1 ? "AI lab" : "AI labs"
            let sessionWord = sessions == 1 ? "past session" : "past sessions"
            return "\(labs) \(labWord) ready on this Mac · \(sessions.formatted()) \(sessionWord) \(sessionTail)"
        case let (labs?, _) where labs > 0:
            let labWord = labs == 1 ? "AI lab" : "AI labs"
            return "\(labs) \(labWord) detected on this Mac. Ready for multi-lab orchestration."
        case let (_, sessions?) where sessions > 0:
            let sessionWord = sessions == 1 ? "past session" : "past sessions"
            return "\(sessions.formatted()) \(sessionWord) \(sessionTail)"
        default:
            return "Ready to connect your AI harnesses and persistent tmux workspace."
        }
    }

    static func installedRuntimeIDs(from snapshot: HolyCLIReadinessSnapshot) -> Set<String> {
        let supported = Set(harnessOrbs.map(\.id))
        var installed: Set<String> = []
        for row in snapshot.runtimes where supported.contains(row.runtime) && row.binary.code != "executable_missing" {
            installed.insert(row.runtime)
        }
        return installed
    }

    /// Fast day-one session census: compares the indexed Library database count
    /// against `HolyArchiveProviderRegistry`'s fast local transcript discovery so
    /// brand-new or actively indexing installs report all discovered sessions and
    /// flip cleanly to "indexed in Library" once indexing catches up.
    static func fastLocalSessionCount(
        databaseURL: URL,
        registry: HolyArchiveProviderRegistry
    ) -> (count: Int, isIndexed: Bool)? {
        let indexedCount: Int = {
            guard FileManager.default.fileExists(atPath: databaseURL.path),
                  let count = try? HolyArchiveRepository(databaseURL: databaseURL).parentSessionCount()
            else { return 0 }
            return count
        }()

        var rawTotal = 0
        for provider in registry.availableProviders where provider.harness != .shoggoth && provider.harness.supportsFastDiscovery {
            if let files = try? provider.discoverSessionFiles() {
                rawTotal += files.count
            }
        }

        if indexedCount > 0, indexedCount >= rawTotal {
            return (indexedCount, true)
        }
        if rawTotal > 0 {
            return (rawTotal, false)
        }
        if indexedCount > 0 {
            return (indexedCount, true)
        }
        return nil
    }
}

// MARK: - Sampled ASCII Crest Grid

/// Pre-samples `HolyGhosttyLogoASCII` (1600x880 black-backed ANSI/ASCII crest)
/// once into a normalized sparse cell list so the 60fps canvas animates every
/// ASCII halo, wing, ghost, sword, and serpent cell with zero per-frame image I/O.
struct HolyASCIICrestField: Sendable {
    struct Sample: Sendable {
        let nx: Double   // 0...1 across cropped crest width
        let ny: Double   // 0...1 top-to-bottom across cropped crest height
        let r: Double
        let g: Double
        let b: Double
        let energy: Double
        let isHalo: Bool
        let isWing: Bool
    }

    let columns: Int
    let rows: Int
    let aspectRatio: Double
    let samples: [Sample]

    static let shared: HolyASCIICrestField = loadFromBundle()

    static func loadFromBundle() -> HolyASCIICrestField {
        if let asset = NSDataAsset(name: "HolyGhosttyLogoASCII"),
           let image = NSImage(data: asset.data),
           let parsed = parse(image: image) {
            return parsed
        }
        return fallbackField()
    }

    static func parse(image: NSImage, columns: Int = 92, rows: Int = 84) -> HolyASCIICrestField? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        let w = rep.pixelsWide
        let h = rep.pixelsHigh
        guard w > 32, h > 32 else { return nil }

        // Crop strictly around the non-black ASCII crest bounds (measured ~370..1220, 12..800).
        let cropX0 = Int(Double(w) * 0.228)
        let cropX1 = Int(Double(w) * 0.772)
        let cropY0 = Int(Double(h) * 0.014)
        let cropY1 = Int(Double(h) * 0.908)
        let cropW = max(1, cropX1 - cropX0)
        let cropH = max(1, cropY1 - cropY0)

        var collected: [Sample] = []
        collected.reserveCapacity(columns * rows / 2)

        for row in 0..<rows {
            let y0 = cropY0 + (row * cropH) / rows
            let y1 = max(y0 + 1, cropY0 + ((row + 1) * cropH) / rows)
            let ny = (Double(row) + 0.5) / Double(rows)

            for col in 0..<columns {
                let x0 = cropX0 + (col * cropW) / columns
                let x1 = max(x0 + 1, cropX0 + ((col + 1) * cropW) / columns)
                let nx = (Double(col) + 0.5) / Double(columns)

                var peakR = 0.0, peakG = 0.0, peakB = 0.0, peakE = 0.0
                var sumE = 0.0
                var count = 0
                let stepY = max(1, (y1 - y0) / 3)
                let stepX = max(1, (x1 - x0) / 3)

                var py = y0
                while py < y1 {
                    var px = x0
                    while px < x1 {
                        if let color = rep.colorAt(x: px, y: py)?.usingColorSpace(.genericRGB) {
                            let r = Double(color.redComponent)
                            let g = Double(color.greenComponent)
                            let b = Double(color.blueComponent)
                            let e = max(r, max(g, b))
                            sumE += e
                            count += 1
                            if e > peakE {
                                peakE = e
                                peakR = r
                                peakG = g
                                peakB = b
                            }
                        }
                        px += stepX
                    }
                    py += stepY
                }

                guard count > 0 else { continue }
                let meanE = sumE / Double(count)
                let blendedE = peakE * 0.68 + meanE * 0.32
                guard blendedE > 0.065 else { continue }

                let scale = min(1.35, blendedE / max(0.001, peakE))
                let r = min(1.0, peakR * scale * 1.12)
                let g = min(1.0, peakG * scale * 1.12)
                let b = min(1.0, peakB * scale * 1.15)
                let isHalo = ny < 0.28 && r > 0.45 && g > 0.35 && b < 0.32
                let isWing = b > r * 1.30 && ny < 0.68

                collected.append(
                    Sample(
                        nx: nx,
                        ny: ny,
                        r: r,
                        g: g,
                        b: b,
                        energy: min(1.0, blendedE * 1.18),
                        isHalo: isHalo,
                        isWing: isWing
                    )
                )
            }
        }

        guard !collected.isEmpty else { return nil }
        return HolyASCIICrestField(
            columns: columns,
            rows: rows,
            aspectRatio: Double(cropW) / Double(cropH),
            samples: collected
        )
    }

    private static func fallbackField() -> HolyASCIICrestField {
        var samples: [Sample] = []
        let cols = 48, rows = 48
        for r in 0..<rows {
            for c in 0..<cols {
                let nx = (Double(c) + 0.5) / Double(cols)
                let ny = (Double(r) + 0.5) / Double(rows)
                let dx = nx - 0.5, dy = ny - 0.5
                let d = sqrt(dx * dx + dy * dy)
                if d < 0.34 {
                    let halo = ny < 0.24
                    samples.append(
                        Sample(
                            nx: nx, ny: ny,
                            r: halo ? 0.90 : 0.72,
                            g: halo ? 0.76 : 0.80,
                            b: halo ? 0.34 : 0.98,
                            energy: max(0.2, 1.0 - d * 2.2),
                            isHalo: halo,
                            isWing: !halo
                        )
                    )
                }
            }
        }
        return HolyASCIICrestField(columns: cols, rows: rows, aspectRatio: 1.08, samples: samples)
    }
}

// MARK: - Deterministic Scene Renderer

/// Pure CoreGraphics terminal-cell shader so both the live SwiftUI `Canvas` and
/// offline snapshot tests render the exact same pixel-grid light rays, ember
/// particles, and animated `HolyGhosttyLogoASCII` crest.
enum HolyTerminalIntroRenderer {
    struct Particle: Sendable {
        let seedX: Double
        let seedY: Double
        let speed: Double
        let warm: Bool
        let intensity: Double
    }

    static let particles: [Particle] = {
        var result: [Particle] = []
        result.reserveCapacity(46)
        for idx in 0..<46 {
            let s1 = Double((idx * 73 + 19) % 97) / 97.0
            let s2 = Double((idx * 41 + 53) % 89) / 89.0
            let speed = 0.045 + Double((idx * 29) % 37) / 520.0
            let intensity = 0.28 + Double((idx * 17) % 31) / 60.0
            result.append(Particle(
                seedX: s1,
                seedY: s2,
                speed: speed,
                warm: idx.isMultiple(of: 3),
                intensity: intensity
            ))
        }
        return result
    }()

    static func drawFrame(
        in ctx: CGContext,
        size: CGSize,
        elapsed: Double,
        reduceMotion: Bool,
        crest: HolyASCIICrestField = .shared
    ) {
        let width = max(1.0, size.width)
        let height = max(1.0, size.height)
        let t = reduceMotion ? HolyTerminalIntroContent.durationSeconds : max(0.0, elapsed)

        // Base deep obsidian terminal void.
        ctx.setFillColor(CGColor(srgbRed: 0.028, green: 0.034, blue: 0.048, alpha: 1.0))
        ctx.fill(CGRect(origin: .zero, size: size))

        // Coarse terminal pixel grid (~6x6 logical points, evoking ▀/▄ half-block cells).
        let cell: CGFloat = max(4.5, min(7.0, floor(min(width, height) / 118.0)))
        let gridCols = max(24, Int(ceil(width / cell)))
        let gridRows = max(18, Int(ceil(height / cell)))

        // Volumetric ceiling source positioned above the right-hand crest cathedral bay.
        let apexX = 0.67 + 0.025 * sin(t * 0.55)
        let apexY = -0.10
        let envFade = min(1.0, t / 0.85)

        // 1. Volumetric perspective ceiling grid & cathedral light shafts (quantized to terminal cells).
        let bgStep = 2 // 2x2 cell macro-blocks for authentic chunky Codex-style light rays
        let blockW = cell * CGFloat(bgStep)
        var gy = 0
        while gy < gridRows {
            let ny = (Double(gy) + 0.5) / Double(gridRows)
            let invY = max(0.045, ny + 0.06)
            // Perspective horizontal ceiling lines foreshortened toward the top.
            let depth = 1.0 / invY
            let horizBand = abs(sin(depth * 1.65 - t * 0.60))
            let horizGrid = horizBand > 0.90 ? (horizBand - 0.90) / 0.10 : 0.0

            var gx = 0
            while gx < gridCols {
                let nx = (Double(gx) + 0.5) / Double(gridCols)
                let dx = nx - apexX
                let dy = ny - apexY
                let dist = sqrt(dx * dx + dy * dy)
                let angle = atan2(dx, max(0.04, dy))

                // Radial volumetric light shafts fanning down from apex across the deck.
                let ray1 = pow(max(0.0, cos(angle * 5.8 - t * 0.34)), 5.0)
                let ray2 = pow(max(0.0, cos(angle * 11.5 + t * 0.22 + 0.8)), 8.0)
                let radialAtten = exp(-dist * 1.05) * (1.0 - 0.25 * ny)
                let rayEnergy = (ray1 * 0.60 + ray2 * 0.40) * radialAtten

                // Perspective converging ceiling rafters.
                let projX = dx / invY
                let vertBand = abs(sin(projX * 3.9))
                let ceilingFade = max(0.0, 1.0 - ny * 1.38)
                let gridEnergy = max(
                    horizGrid * 0.54,
                    (vertBand > 0.925 ? (vertBand - 0.925) / 0.075 : 0.0) * 0.60
                ) * ceilingFade * exp(-abs(dx) * 1.08)

                // Soft warm-gold halo aura + cool cyan-cobalt sanctuary glow behind crest.
                let crestDx = nx - 0.71
                let crestDy = ny - 0.48
                let crestAura = exp(-(crestDx * crestDx * 8.5 + crestDy * crestDy * 6.0))
                let haloDx = nx - 0.71
                let haloDy = ny - 0.23
                let haloAura = exp(-(haloDx * haloDx * 24.0 + haloDy * haloDy * 30.0))

                let total = (rayEnergy * 0.44 + gridEnergy * 0.56 + crestAura * 0.18 + haloAura * 0.20) * envFade
                if total > 0.010 {
                    let r = min(1.0, 0.03 + rayEnergy * 0.11 + gridEnergy * 0.18 + crestAura * 0.09 + haloAura * 0.46)
                    let g = min(1.0, 0.04 + rayEnergy * 0.32 + gridEnergy * 0.44 + crestAura * 0.21 + haloAura * 0.36)
                    let b = min(1.0, 0.06 + rayEnergy * 0.42 + gridEnergy * 0.52 + crestAura * 0.42 + haloAura * 0.16)
                    ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: min(0.92, total * 1.65)))
                    ctx.fill(
                        CGRect(
                            x: CGFloat(gx) * cell,
                            y: CGFloat(gy) * cell,
                            width: blockW - 0.5,
                            height: blockW - 0.5
                        )
                    )
                }
                gx += bgStep
            }
            gy += bgStep
        }

        // 2. Rising terminal pixel motes (warm gold embers + celestial blue sparks).
        let moteFade = min(1.0, max(0.0, (t - 0.25) / 0.9))
        if moteFade > 0.01 {
            for p in particles {
                let rawY = (p.seedY - t * p.speed).truncatingRemainder(dividingBy: 1.0)
                let ny = rawY < 0 ? rawY + 1.0 : rawY
                let nx = p.seedX + 0.018 * sin(t * 1.1 + p.seedY * 12.0)
                guard nx > 0.03, nx < 0.97, ny > 0.05, ny < 0.93 else { continue }
                let gx = Int(nx * Double(gridCols))
                let gy = Int(ny * Double(gridRows))
                let twinkle = 0.55 + 0.45 * sin(t * 3.1 + p.seedX * 29.0)
                let alpha = p.intensity * twinkle * moteFade
                if p.warm {
                    ctx.setFillColor(CGColor(srgbRed: 0.93, green: 0.78, blue: 0.38, alpha: alpha))
                } else {
                    ctx.setFillColor(CGColor(srgbRed: 0.38, green: 0.76, blue: 0.94, alpha: alpha * 0.85))
                }
                ctx.fill(
                    CGRect(
                        x: CGFloat(gx) * cell,
                        y: CGFloat(gy) * cell,
                        width: cell * 0.92,
                        height: cell * 1.45
                    )
                )
            }
        }

        // 3. Animated HolyGhosttyLogoASCII Crest on the right-hand stage.
        // Materializes via a top-to-bottom golden scanwave between t = 0.35s and t = 2.05s,
        // then breathes with a golden halo pulse, cobalt wing shimmer, and subtle hover.
        let crestMaxH = min(height * 0.74, width * 0.46)
        let crestW = crestMaxH * CGFloat(crest.aspectRatio)
        let hoverY = reduceMotion ? 0.0 : CGFloat(sin(t * 1.35)) * 3.5
        let crestCenterX = width * 0.715
        let crestCenterY = height * 0.485 + hoverY
        let crestOriginX = crestCenterX - crestW / 2.0
        let crestOriginY = crestCenterY - crestMaxH / 2.0

        let cellW = max(2.2, crestW / CGFloat(crest.columns))
        let cellH = max(2.2, crestMaxH / CGFloat(crest.rows))
        let revealFront = reduceMotion ? 1.5 : ((t - 0.30) / 1.55) // sweeps ny 0 -> 1.15

        if revealFront > -0.05 {
            for s in crest.samples {
                let delta = revealFront - s.ny
                guard delta > -0.07 else { continue }

                // Crisp scanline ignition front: cells flash warm gold right as the beam crosses them!
                let settled = min(1.0, max(0.0, (delta + 0.07) / 0.16))
                let scanFlash = (!reduceMotion && abs(delta) < 0.065)
                    ? (1.0 - abs(delta) / 0.065)
                    : 0.0

                var r = s.r
                var g = s.g
                var b = s.b
                var alpha = min(1.0, (0.28 + s.energy * 0.82) * settled)

                if s.isHalo && !reduceMotion {
                    let pulse = 0.84 + 0.22 * sin(t * 2.6 - (s.nx - 0.5) * 6.0)
                    r = min(1.0, r * pulse + 0.08)
                    g = min(1.0, g * pulse + 0.05)
                } else if s.isWing && !reduceMotion {
                    let wave = 0.88 + 0.18 * sin(t * 2.2 + abs(s.nx - 0.5) * 11.0 - s.ny * 4.0)
                    b = min(1.0, b * wave + 0.06)
                    g = min(1.0, g * wave)
                }

                if scanFlash > 0.01 {
                    r = min(1.0, r * (1.0 - scanFlash * 0.55) + 0.96 * scanFlash)
                    g = min(1.0, g * (1.0 - scanFlash * 0.55) + 0.84 * scanFlash)
                    b = min(1.0, b * (1.0 - scanFlash * 0.40) + 0.48 * scanFlash)
                    alpha = min(1.0, alpha + scanFlash * 0.45)
                }

                let px = crestOriginX + CGFloat(s.nx) * crestW - cellW * 0.46
                let py = crestOriginY + CGFloat(s.ny) * crestMaxH - cellH * 0.46
                ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: alpha))
                ctx.fill(
                    CGRect(
                        x: px,
                        y: py,
                        width: cellW * 0.86,
                        height: cellH * 0.86
                    )
                )
            }
        }
    }
}

// MARK: - Live SwiftUI Viewport Overlay

struct HolyTerminalIntroView: View {
    @ObservedObject var presenter: HolyTerminalIntroPresenter
    let owner: AnyObject
    var archiveStore: HolyArchiveModeStore?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt = Date()
    @State private var installedRuntimeIDs: Set<String>?
    @State private var librarySessionCount: Int?
    @State private var libraryCountIsIndexed = true
    @State private var keyMonitor: Any?
    @FocusState private var isFocused: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { timeline in
            let elapsed = reduceMotion
                ? HolyTerminalIntroContent.durationSeconds
                : max(0.0, timeline.date.timeIntervalSince(startedAt))
            sceneBody(elapsed: elapsed)
        }
        .background(Color(red: 0.028, green: 0.034, blue: 0.048))
        .focusable()
        .focused($isFocused)
        .contentShape(Rectangle())
        .onTapGesture {
            presenter.advance(for: owner)
        }
        .onAppear {
            startedAt = Date()
            isFocused = true
            installKeyMonitor()
            probeLocalTelemetry()
        }
        .onDisappear {
            removeKeyMonitor()
        }
        .task {
            switch presenter.mode {
            case .firstRunThenSetup:
                guard !reduceMotion else { return }
                try? await Task.sleep(for: .seconds(HolyTerminalIntroContent.autoAdvanceSeconds))
                guard !Task.isCancelled else { return }
                presenter.advance(for: owner)
            case .warmBoot:
                let hold = reduceMotion ? 0.45 : HolyTerminalIntroContent.warmBootAutoAdvanceSeconds
                try? await Task.sleep(for: .seconds(hold))
                guard !Task.isCancelled else { return }
                presenter.advance(for: owner)
            case .standaloneReplay:
                break
            }
        }
        .accessibilityIdentifier("holy-terminal-intro-view")
    }

    @ViewBuilder
    private func sceneBody(elapsed: Double) -> some View {
        let shaderElapsed = presenter.mode.isFastBoot ? (elapsed * 2.55 + 0.25) : elapsed
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                Canvas { context, size in
                    context.withCGContext { cgContext in
                        // Flip CoreGraphics Y so ny=0 renders at the top edge matching SwiftUI.
                        cgContext.saveGState()
                        cgContext.translateBy(x: 0, y: size.height)
                        cgContext.scaleBy(x: 1, y: -1)
                        HolyTerminalIntroRenderer.drawFrame(
                            in: cgContext,
                            size: size,
                            elapsed: shaderElapsed,
                            reduceMotion: reduceMotion
                        )
                        cgContext.restoreGState()
                    }
                }
                .allowsHitTesting(false)

                // Left-hand monospace terminal copy stage (mirrors Codex's clean left column).
                HStack(spacing: 0) {
                    leftTerminalStage(elapsed: elapsed, viewportWidth: geo.size.width)
                    Spacer(minLength: max(180, geo.size.width * 0.42))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(.leading, max(36, geo.size.width * 0.065))
                .padding(.bottom, 34)

                footerStatusStrip(elapsed: elapsed)
            }
        }
    }

    @ViewBuilder
    private func leftTerminalStage(elapsed: Double, viewportWidth: CGFloat) -> some View {
        let fast = presenter.mode.isFastBoot
        let targetHeadline = fast ? HolyTerminalIntroContent.warmBootHeadline : HolyTerminalIntroContent.headline
        let line1 = reduceMotion
            ? targetHeadline
            : HolyTerminalIntroContent.typedPrefix(
                targetHeadline,
                elapsed: elapsed,
                start: fast ? 0.08 : 0.75,
                charsPerSecond: fast ? 72.0 : 34.0
            )
        let line2: String = {
            if fast { return "" }
            return reduceMotion
                ? HolyTerminalIntroContent.subheadline
                : HolyTerminalIntroContent.typedPrefix(
                    HolyTerminalIntroContent.subheadline,
                    elapsed: elapsed,
                    start: 2.25,
                    charsPerSecond: 46.0
                )
        }()
        let c1End = fast ? 0.48 : 2.25
        let showCursor1 = !reduceMotion && elapsed >= (fast ? 0.08 : 0.75) && elapsed < c1End
        let showCursor2 = !fast && !reduceMotion && elapsed >= 2.25 && elapsed < 4.25
        let blinkOn = Int(elapsed * 2.6).isMultiple(of: 2)
        let orbTrigger = fast ? 0.32 : 3.35
        let summaryTrigger = fast ? 0.62 : 4.35

        VStack(alignment: .leading, spacing: fast ? 15 : 18) {
            Text("HOLY GHOSTTY")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .kerning(2.6)
                .foregroundStyle(Color(red: 0.88, green: 0.75, blue: 0.35).opacity(min(1.0, elapsed / (fast ? 0.25 : 0.6))))

            Text(line1 + (showCursor1 && blinkOn ? "▋" : ""))
                .font(.system(size: min(19, max(15, viewportWidth * 0.017)), weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(red: 0.94, green: 0.78, blue: 0.42))
                .fixedSize(horizontal: false, vertical: true)

            if !line2.isEmpty {
                Text(line2 + (showCursor2 && blinkOn ? "▋" : ""))
                    .font(.system(size: 13.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if reduceMotion || elapsed >= orbTrigger {
                orbRail(elapsed: elapsed, fast: fast)
                    .transition(.opacity)
            }

            if reduceMotion || elapsed >= summaryTrigger {
                Text(HolyTerminalIntroContent.summaryLine(
                    readyLabCount: installedRuntimeIDs?.count,
                    librarySessionCount: librarySessionCount,
                    isIndexedCount: libraryCountIsIndexed
                ))
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(Color(red: 0.56, green: 0.80, blue: 0.96).opacity(
                    reduceMotion ? 0.92 : min(0.92, (elapsed - summaryTrigger) / (fast ? 0.35 : 0.65))
                ))
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: min(500, viewportWidth * 0.48), alignment: .leading)
    }

    @ViewBuilder
    private func orbRail(elapsed: Double, fast: Bool) -> some View {
        let orbs = HolyTerminalIntroContent.harnessOrbs
        FlowingHarnessOrbsView(
            orbs: orbs,
            installedRuntimeIDs: installedRuntimeIDs,
            elapsed: elapsed,
            fast: fast,
            reduceMotion: reduceMotion
        )
    }

    private func footerStatusStrip(elapsed: Double) -> some View {
        let hint: String
        switch presenter.mode {
        case .firstRunThenSetup: hint = HolyTerminalIntroContent.firstRunFooterHint
        case .warmBoot: hint = HolyTerminalIntroContent.warmBootFooterHint
        case .standaloneReplay: hint = HolyTerminalIntroContent.replayFooterHint
        }
        return HStack(spacing: 12) {
            Circle()
                .fill(Color(red: 0.88, green: 0.75, blue: 0.35))
                .frame(width: 6, height: 6)
            Text("holy://command-deck")
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.50))
            Spacer()
            Text(hint)
                .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.72))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(Color(red: 0.045, green: 0.055, blue: 0.078).opacity(0.94))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)
        }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard presenter.isPresented(for: owner) else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if mods.contains(.command) || mods.contains(.control) || mods.contains(.option) {
                // During warm boot, even a shortcut like ⌘B / ⌘L dismisses the boot screen and passes through!
                if presenter.mode == .warmBoot {
                    presenter.advance(for: owner)
                }
                return event
            }
            if presenter.mode == .warmBoot {
                presenter.advance(for: owner)
                return nil
            }
            switch event.keyCode {
            case 53: // Escape
                presenter.cancel(for: owner)
                return nil
            case 36, 76, 49: // Return, Keypad Enter, Space
                presenter.advance(for: owner)
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func probeLocalTelemetry() {
        archiveStore?.warmInBackgroundIfNeeded()
        let dbURL = HolyDatabasePaths.archiveDatabaseURL
        Task {
            let discovered = await Task.detached(priority: .utility) {
                HolyTerminalIntroContent.fastLocalSessionCount(
                    databaseURL: dbURL,
                    registry: HolyArchiveProviderRegistry()
                )
            }.value
            if let discovered {
                librarySessionCount = discovered.count
                libraryCountIsIndexed = discovered.isIndexed && (archiveStore?.isIndexing != true)
            }
            // Re-check right before t = 4.35s (and once more at t = 5.6s) so if
            // background Library indexing finishes during the intro, the copy
            // switches live from "found, indexing into Library." to "indexed in Library.".
            for delay in [3.9, 1.7] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                let stillIndexing = archiveStore?.isIndexing == true
                let refreshed = await Task.detached(priority: .utility) {
                    HolyTerminalIntroContent.fastLocalSessionCount(
                        databaseURL: dbURL,
                        registry: HolyArchiveProviderRegistry()
                    )
                }.value
                if let refreshed {
                    librarySessionCount = refreshed.count
                    libraryCountIsIndexed = refreshed.isIndexed && !stillIndexing
                }
            }
        }
        Task {
            if let snapshot = try? await HolyCLIReadinessService.shared.check(host: nil, directory: nil) {
                installedRuntimeIDs = HolyTerminalIntroContent.installedRuntimeIDs(from: snapshot)
            }
        }
    }
}

private struct FlowingHarnessOrbsView: View {
    let orbs: [HolyTerminalIntroContent.HarnessOrb]
    let installedRuntimeIDs: Set<String>?
    let elapsed: Double
    let fast: Bool
    let reduceMotion: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                ForEach(Array(orbs.prefix(4).enumerated()), id: \.element.id) { index, orb in
                    orbChip(orb, index: index)
                }
            }
            HStack(spacing: 12) {
                ForEach(Array(orbs.dropFirst(4).enumerated()), id: \.element.id) { offset, orb in
                    orbChip(orb, index: offset + 4)
                }
            }
        }
    }

    @ViewBuilder
    private func orbChip(_ orb: HolyTerminalIntroContent.HarnessOrb, index: Int) -> some View {
        let revealStart = (fast ? 0.32 : 3.35) + Double(index) * (fast ? 0.04 : 0.11)
        let reveal = reduceMotion ? 1.0 : min(1.0, max(0.0, (elapsed - revealStart) / (fast ? 0.14 : 0.25)))
        // If readiness has resolved, light installed labs brightly with a soft pulse and
        // render uninstalled labs subtly dimmed so the user sees their own Mac's fleet light up.
        let isInstalled = installedRuntimeIDs?.contains(orb.id) ?? true
        let pulse = (!reduceMotion && isInstalled)
            ? (0.90 + 0.10 * sin(elapsed * 3.0 + Double(index) * 0.8))
            : 1.0
        let color = Color(red: orb.red, green: orb.green, blue: orb.blue)
        HStack(spacing: 5) {
            if isInstalled {
                Circle()
                    .fill(color.opacity(pulse))
                    .frame(width: 7, height: 7)
                    .shadow(color: color.opacity(0.75 * pulse), radius: 4.5)
            } else {
                Circle()
                    .strokeBorder(color.opacity(0.42), lineWidth: 1.1)
                    .frame(width: 7, height: 7)
            }
            Text(orb.label)
                .font(.system(size: 11.5, weight: isInstalled ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(Color.white.opacity(isInstalled ? 0.90 : 0.34))
        }
        .opacity(reveal)
    }
}
