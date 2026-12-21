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

        var showsExtendedDetails: Bool { self != .warmBoot }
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
    /// Welcome & Setup on first launch or starting deferred background warmup).
    func advance(for owner: AnyObject? = nil) {
        if let owner, presentedOwner != ObjectIdentifier(owner) { return }
        guard presentedOwner != nil else { return }
        let callback = completionHandler
        presentedOwner = nil
        completionHandler = nil
        callback?()
    }

    /// Cancels a replay without invoking chained follow-ups; on first launch or
    /// warm boot, Escape still runs the completion callback so setup or deferred
    /// startup warmup is never dropped.
    func cancel(for owner: AnyObject? = nil) {
        if let owner, presentedOwner != ObjectIdentifier(owner) { return }
        guard presentedOwner != nil else { return }
        let shouldChain = (mode == .firstRunThenSetup || mode == .warmBoot)
        let callback = completionHandler
        presentedOwner = nil
        completionHandler = nil
        if shouldChain {
            callback?()
        }
    }
}

enum HolyTerminalIntroContent {
    static let durationSeconds: Double = 6.0
    static let autoAdvanceSeconds: Double = 7.4
    static let warmBootAutoAdvanceSeconds: Double = 3.6
    static let headline = "Every AI lab. Every repo.\nOne command deck."
    static let warmBootHeadline = "Every AI lab. Every repo.\nOne command deck."
    static let subheadline = "Native Metal terminal speed, persistent tmux fleets,\ncross-lab Lead & Worker teams."
    static let firstRunFooterHint = "Enter or Space to continue to Setup   ·   Esc to skip"
    static let warmBootFooterHint = "Any key or click to jump straight in"
    static let replayFooterHint = "Enter, Space, or Esc to return to workspace"

    static let headlineStartSeconds: Double = 0.18
    static let headlineCharsPerSecond: Double = 32.0
    static let subheadlineStartSeconds: Double = 1.72
    static let subheadlineCharsPerSecond: Double = 45.0
    static let orbRevealStartSeconds: Double = 3.60
    static let orbStaggerSeconds: Double = 0.11
    static let summaryRevealStartSeconds: Double = 4.80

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

    /// Builds a fixed-geometry `AttributedString` whose unrevealed trailing glyphs
    /// stay present at zero opacity (eliminating line-wrap jumps and vertical layout
    /// shifts) while a 3.4-character soft phosphor frontier glides across each glyph
    /// at native 60Hz/120Hz display refresh rates.
    static func styledRevealText(
        _ text: String,
        elapsed: Double,
        start: Double,
        charsPerSecond: Double,
        red: Double,
        green: Double,
        blue: Double,
        opacity: Double = 1.0,
        reduceMotion: Bool = false
    ) -> AttributedString {
        let baseColor = Color(.sRGB, red: red, green: green, blue: blue, opacity: opacity)
        if reduceMotion {
            var full = AttributedString(text)
            full.foregroundColor = baseColor
            return full
        }

        let progress = (elapsed - start) * charsPerSecond
        if progress <= 0.0 {
            var hidden = AttributedString(text)
            hidden.foregroundColor = .clear
            return hidden
        }

        let characters = Array(text)
        let total = characters.count
        let smoothSpan = 3.4
        if progress >= Double(total) + smoothSpan {
            var full = AttributedString(text)
            full.foregroundColor = baseColor
            return full
        }

        let settledEnd = min(total, max(0, Int(floor(progress - smoothSpan))))
        let frontierEnd = min(total, max(settledEnd, Int(ceil(progress))))

        var output = AttributedString()
        if settledEnd > 0 {
            var settled = AttributedString(String(characters[0..<settledEnd]))
            settled.foregroundColor = baseColor
            output.append(settled)
        }

        if frontierEnd > settledEnd {
            for idx in settledEnd..<frontierEnd {
                let ch = characters[idx]
                var glyph = AttributedString(String(ch))
                if ch == "\n" || ch == " " {
                    glyph.foregroundColor = .clear
                } else {
                    let raw = min(1.0, max(0.0, (progress - Double(idx)) / smoothSpan))
                    let eased = raw * raw * (3.0 - 2.0 * raw)
                    let glow = (1.0 - eased) * 0.45
                    let gr = min(1.0, red * (1.0 - glow) + 0.99 * glow)
                    let gg = min(1.0, green * (1.0 - glow) + 0.88 * glow)
                    let gb = min(1.0, blue * (1.0 - glow) + 0.56 * glow)
                    glyph.foregroundColor = Color(.sRGB, red: gr, green: gg, blue: gb, opacity: opacity * eased)
                }
                output.append(glyph)
            }
        }

        if frontierEnd < total {
            var trailing = AttributedString(String(characters[frontierEnd..<total]))
            trailing.foregroundColor = .clear
            output.append(trailing)
        }
        return output
    }

    static func summaryLine(readyLabCount: Int?, librarySessionCount: Int?, isIndexedCount: Bool = true) -> String {
        let sessionTail = isIndexedCount ? "indexed in Library." : "found, indexing into Library."
        switch (readyLabCount, librarySessionCount) {
        case let (labs?, sessions?) where labs > 0 && sessions > 0:
            let labWord = labs == 1 ? "AI lab" : "AI labs"
            let sessionWord = sessions == 1 ? "past session" : "past sessions"
            return "\(labs) \(labWord) ready on this Mac.\n\(sessions.formatted()) \(sessionWord) \(sessionTail)"
        case let (labs?, _) where labs > 0:
            let labWord = labs == 1 ? "AI lab" : "AI labs"
            return "\(labs) \(labWord) detected on this Mac.\nReady for multi-lab orchestration."
        case let (_, sessions?) where sessions > 0:
            let sessionWord = sessions == 1 ? "past session" : "past sessions"
            return "\(sessions.formatted()) \(sessionWord) \(sessionTail)"
        default:
            return "Ready to connect your AI harnesses\nand persistent tmux workspace."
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
/// once via direct RGBA8 buffer reads (<1ms, zero per-pixel Objective-C color
/// objects) so the GPU-backed canvas animates every halo, wing, ghost, sword,
/// and serpent cell with zero per-frame image I/O.
struct HolyASCIICrestField: Sendable {
    struct Sample: Sendable {
        let col: Int
        let row: Int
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
        var proposedRect = CGRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil) else {
            return nil
        }
        let w = cgImage.width
        let h = cgImage.height
        let colorSpace = NSColorSpace.genericRGB.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)
        guard w > 32, h > 32, let decodeSpace = colorSpace else { return nil }

        let bytesPerRow = w * 4
        var pixels = [UInt8](repeating: 0, count: h * bytesPerRow)
        let drew = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let bmp = CGContext(
                      data: base,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: decodeSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            bmp.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drew else { return nil }

        // Crop strictly around the non-black ASCII crest bounds (measured ~370..1220, 12..800).
        let cropX0 = Int(Double(w) * 0.228)
        let cropX1 = Int(Double(w) * 0.772)
        let cropY0 = Int(Double(h) * 0.014)
        let cropY1 = Int(Double(h) * 0.908)
        let cropW = max(1, cropX1 - cropX0)
        let cropH = max(1, cropY1 - cropY0)

        var collected: [Sample] = []
        collected.reserveCapacity(columns * rows / 2)
        let inv255 = 1.0 / 255.0

        for row in 0..<rows {
            let y0 = cropY0 + (row * cropH) / rows
            let y1 = max(y0 + 1, cropY0 + ((row + 1) * cropH) / rows)
            let ny = (Double(row) + 0.5) / Double(rows)
            let stepY = max(1, (y1 - y0) / 3)

            for col in 0..<columns {
                let x0 = cropX0 + (col * cropW) / columns
                let x1 = max(x0 + 1, cropX0 + ((col + 1) * cropW) / columns)
                let nx = (Double(col) + 0.5) / Double(columns)
                let stepX = max(1, (x1 - x0) / 3)

                var peakR = 0.0, peakG = 0.0, peakB = 0.0, peakE = 0.0
                var sumE = 0.0
                var count = 0

                var py = y0
                while py < y1 {
                    let rowBase = py * bytesPerRow
                    var px = x0
                    while px < x1 {
                        let offset = rowBase + px * 4
                        let r = Double(pixels[offset]) * inv255
                        let g = Double(pixels[offset + 1]) * inv255
                        let b = Double(pixels[offset + 2]) * inv255
                        let e = max(r, max(g, b))
                        sumE += e
                        count += 1
                        if e > peakE {
                            peakE = e
                            peakR = r
                            peakG = g
                            peakB = b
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
                        col: col,
                        row: row,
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
                            col: c, row: r,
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

// MARK: - Deterministic Two-Blit Pixel-Buffer Scene Renderer

/// High-throughput terminal-cell shader that composites the coarse volumetric
/// light-ray grid and dot-matrix `HolyGhosttyLogoASCII` crest into compact L1/L2
/// RGBA8 pixel buffers and blits each with a single nearest-neighbor `CGImage`
/// draw call (3 CoreGraphics draw calls per frame instead of 9,000+ `ctx.fill`s).
enum HolyTerminalIntroRenderer {
    struct Particle: Sendable {
        let seedX: Double
        let seedY: Double
        let speed: Double
        let warm: Bool
        let intensity: Double
    }

    private struct GridCell: Sendable {
        let bufferIndex: Int
        let rowSlot: Int
        let angle: Float
        let radialAtten: Float
        let horizWeight: Float
        let vertGridEnergy: Float
        let auraTotal: Float
        let auraR: Float
        let auraG: Float
        let auraB: Float
    }

    private struct CachedGrid: Sendable {
        let cols: Int
        let rows: Int
        let texW: Int
        let texH: Int
        let rowDepths: [Float]
        let cells: [GridCell]
    }

    private static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cachedGrid: CachedGrid?

    static let particles: [Particle] = {
        var result: [Particle] = []
        result.reserveCapacity(46)
        for idx in 0..<46 {
            let s1 = Double((idx * 73 + 19) % 97) / 97.0
            let s2 = Double((idx * 41 + 53) % 89) / 89.0
            let speed = 0.024 + Double((idx * 29) % 37) / 950.0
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

    @inline(__always)
    private static func packPremultipliedRGBA(_ r: Float, _ g: Float, _ b: Float, _ a: Float) -> UInt32 {
        let ca = min(Float(1.0), max(Float(0.0), a))
        let pr = UInt32(min(Float(255.0), max(Float(0.0), r * ca * 255.0 + 0.5)))
        let pg = UInt32(min(Float(255.0), max(Float(0.0), g * ca * 255.0 + 0.5)))
        let pb = UInt32(min(Float(255.0), max(Float(0.0), b * ca * 255.0 + 0.5)))
        let pa = UInt32(min(Float(255.0), max(Float(0.0), ca * 255.0 + 0.5)))
        return pr | (pg << 8) | (pb << 16) | (pa << 24)
    }

    @inline(__always)
    private static func packOpaqueOverVoid(_ r: Float, _ g: Float, _ b: Float, _ a: Float) -> UInt32 {
        let ca = min(Float(1.0), max(Float(0.0), a))
        let invA = Float(1.0) - ca
        let outR = Float(0.028) * invA + min(Float(1.0), r) * ca
        let outG = Float(0.034) * invA + min(Float(1.0), g) * ca
        let outB = Float(0.048) * invA + min(Float(1.0), b) * ca
        let pr = UInt32(min(Float(255.0), max(Float(0.0), outR * 255.0 + 0.5)))
        let pg = UInt32(min(Float(255.0), max(Float(0.0), outG * 255.0 + 0.5)))
        let pb = UInt32(min(Float(255.0), max(Float(0.0), outB * 255.0 + 0.5)))
        return pr | (pg << 8) | (pb << 16) | 0xFF00_0000
    }

    private static func blitTopDownRGBA(
        _ pixels: [UInt32],
        width: Int,
        height: Int,
        in rect: CGRect,
        ctx: CGContext
    ) {
        guard width > 0, height > 0 else { return }
        let byteCount = width * height * 4
        let data = pixels.withUnsafeBytes { raw in
            CFDataCreate(nil, raw.baseAddress?.assumingMemoryBound(to: UInt8.self), byteCount)
        }
        guard let cfData = data,
              let provider = CGDataProvider(data: cfData),
              let cgImage = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
                  space: srgbSpace,
                  bitmapInfo: bitmapInfo,
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else { return }

        ctx.saveGState()
        ctx.interpolationQuality = .none
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1.0, y: -1.0)
        ctx.draw(cgImage, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    @inline(__always)
    private static func setSRGBFill(
        _ ctx: CGContext,
        _ r: CGFloat,
        _ g: CGFloat,
        _ b: CGFloat,
        _ a: CGFloat
    ) {
        var rgba = (r, g, b, a)
        withUnsafePointer(to: &rgba) { ptr in
            ptr.withMemoryRebound(to: CGFloat.self, capacity: 4) { comps in
                ctx.setFillColor(comps)
            }
        }
    }

    private static func grid(cols: Int, rows: Int) -> CachedGrid {
        cacheLock.lock()
        if let existing = cachedGrid, existing.cols == cols, existing.rows == rows {
            cacheLock.unlock()
            return existing
        }
        cacheLock.unlock()

        let bgStep = 2
        let texW = (cols + bgStep - 1) / bgStep
        let texH = (rows + bgStep - 1) / bgStep
        let apexX = 0.67
        let apexY = -0.10

        var rowDepths: [Float] = []
        var cells: [GridCell] = []
        rowDepths.reserveCapacity(texH)
        cells.reserveCapacity(texW * texH)

        var gy = 0
        var ty = 0
        while gy < rows {
            let ny = (Double(gy) + 0.5) / Double(rows)
            let invY = max(0.045, ny + 0.06)
            rowDepths.append(Float(1.65 / invY))
            let ceilingFade = max(0.0, 1.0 - ny * 1.38)

            var gx = 0
            var tx = 0
            while gx < cols {
                let nx = (Double(gx) + 0.5) / Double(cols)
                let dx = nx - apexX
                let dy = ny - apexY
                let dist = sqrt(dx * dx + dy * dy)
                let angle = atan2(dx, max(0.04, dy))
                let radialAtten = exp(-dist * 1.05) * (1.0 - 0.25 * ny)

                let dxFade = ceilingFade * exp(-abs(dx) * 1.08)
                let horizWeight = 0.54 * dxFade
                let projX = dx / invY
                let vertBand = abs(sin(projX * 3.9))
                let vertGridEnergy = (vertBand > 0.925 ? (vertBand - 0.925) / 0.075 : 0.0) * 0.60 * dxFade

                let crestDx = nx - 0.71
                let crestDy = ny - 0.48
                let crestAura = exp(-(crestDx * crestDx * 8.5 + crestDy * crestDy * 6.0))
                let haloDx = nx - 0.71
                let haloDy = ny - 0.23
                let haloAura = exp(-(haloDx * haloDx * 24.0 + haloDy * haloDy * 30.0))

                let auraTotal = crestAura * 0.18 + haloAura * 0.20
                let upperBoundTotal = radialAtten * 0.44 + max(horizWeight, vertGridEnergy) * 0.56 + auraTotal
                if upperBoundTotal > 0.010 {
                    cells.append(
                        GridCell(
                            bufferIndex: ty * texW + tx,
                            rowSlot: ty,
                            angle: Float(angle),
                            radialAtten: Float(radialAtten),
                            horizWeight: Float(horizWeight),
                            vertGridEnergy: Float(vertGridEnergy),
                            auraTotal: Float(auraTotal),
                            auraR: Float(0.03 + crestAura * 0.09 + haloAura * 0.46),
                            auraG: Float(0.04 + crestAura * 0.21 + haloAura * 0.36),
                            auraB: Float(0.06 + crestAura * 0.42 + haloAura * 0.16)
                        )
                    )
                }
                gx += bgStep
                tx += 1
            }
            gy += bgStep
            ty += 1
        }

        let built = CachedGrid(cols: cols, rows: rows, texW: texW, texH: texH, rowDepths: rowDepths, cells: cells)
        cacheLock.lock()
        cachedGrid = built
        cacheLock.unlock()
        return built
    }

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
        let tf = Float(t)

        ctx.setFillColorSpace(srgbSpace)

        // Coarse terminal pixel grid (~6x6 logical points, evoking ▀/▄ half-block cells).
        let cell: CGFloat = max(4.5, min(7.0, floor(min(width, height) / 118.0)))
        let gridCols = max(24, Int(ceil(width / cell)))
        let gridRows = max(18, Int(ceil(height / cell)))
        let envFade = Float(min(1.0, t / 0.85))

        // 1. Volumetric perspective ceiling grid & cathedral light shafts -> 1 compact pixel-buffer blit.
        let cached = grid(cols: gridCols, rows: gridRows)
        let baseVoid = packOpaqueOverVoid(0, 0, 0, 0)
        var bgPixels = [UInt32](repeating: baseVoid, count: cached.texW * cached.texH)

        var rowHoriz = [Float](repeating: 0, count: cached.rowDepths.count)
        let depthShift = tf * 0.32
        for i in 0..<cached.rowDepths.count {
            let band = abs(sin(cached.rowDepths[i] - depthShift))
            rowHoriz[i] = band > 0.90 ? (band - 0.90) * 10.0 : 0.0
        }

        let rayPhase1 = tf * 0.18 + 0.55
        let rayPhase2 = tf * 0.12 + 1.15
        for c in cached.cells {
            let c1 = max(Float(0), cos(c.angle * 5.8 - rayPhase1))
            let c1Sq = c1 * c1
            let ray1 = c1Sq * c1Sq * c1

            let c2 = max(Float(0), cos(c.angle * 11.5 + rayPhase2))
            let c2Sq = c2 * c2
            let c2Qu = c2Sq * c2Sq
            let ray2 = c2Qu * c2Qu

            let rayEnergy = (ray1 * 0.60 + ray2 * 0.40) * c.radialAtten
            let gridEnergy = max(rowHoriz[c.rowSlot] * c.horizWeight, c.vertGridEnergy)
            let total = (rayEnergy * 0.44 + gridEnergy * 0.56 + c.auraTotal) * envFade
            if total > 0.010 {
                let r = min(Float(1.0), c.auraR + rayEnergy * 0.11 + gridEnergy * 0.18)
                let g = min(Float(1.0), c.auraG + rayEnergy * 0.32 + gridEnergy * 0.44)
                let b = min(Float(1.0), c.auraB + rayEnergy * 0.42 + gridEnergy * 0.52)
                let a = min(Float(0.92), total * 1.65)
                bgPixels[c.bufferIndex] = packOpaqueOverVoid(r, g, b, a)
            }
        }

        let bgRect = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(cached.texW * 2) * cell,
            height: CGFloat(cached.texH * 2) * cell
        )
        blitTopDownRGBA(bgPixels, width: cached.texW, height: cached.texH, in: bgRect, ctx: ctx)

        // 2. Rising terminal pixel motes (warm gold embers + celestial blue sparks).
        let moteFade = min(1.0, max(0.0, (t - 0.15) / 0.85))
        if moteFade > 0.01 {
            let moteW = cell * 0.92
            let moteH = cell * 1.45
            for p in particles {
                let rawY = (p.seedY - t * p.speed).truncatingRemainder(dividingBy: 1.0)
                let ny = rawY < 0 ? rawY + 1.0 : rawY
                let nx = p.seedX + 0.016 * sin(t * 0.65 + p.seedY * 12.0)
                guard nx > 0.03, nx < 0.97, ny > 0.05, ny < 0.93 else { continue }
                let gx = Int(nx * Double(gridCols))
                let gy = Int(ny * Double(gridRows))
                let twinkle = 0.58 + 0.42 * sin(t * 1.65 + p.seedX * 29.0)
                let alpha = CGFloat(p.intensity * twinkle * moteFade)
                if p.warm {
                    setSRGBFill(ctx, 0.93, 0.78, 0.38, alpha)
                } else {
                    setSRGBFill(ctx, 0.38, 0.76, 0.94, alpha * 0.85)
                }
                ctx.fill(CGRect(x: CGFloat(gx) * cell, y: CGFloat(gy) * cell, width: moteW, height: moteH))
            }
        }

        // 3. Animated HolyGhosttyLogoASCII Crest -> 1 dot-matrix pixel-buffer blit (4x4 subcells with 1px gutter).
        let crestMaxH = min(height * 0.74, width * 0.46)
        let crestW = crestMaxH * CGFloat(crest.aspectRatio)
        let hoverY = reduceMotion ? 0.0 : CGFloat(sin(t * 0.85)) * 2.8
        let crestCenterX = width * 0.715
        let crestCenterY = height * 0.485 + hoverY
        let crestRect = CGRect(
            x: crestCenterX - crestW / 2.0,
            y: crestCenterY - crestMaxH / 2.0,
            width: crestW,
            height: crestMaxH
        )

        let revealFront = reduceMotion ? 1.5 : ((t - 0.08) / 1.55)
        if revealFront > -0.05 {
            let sub = 4
            let texW = max(1, crest.columns * sub)
            let texH = max(1, crest.rows * sub)
            var crestPixels = [UInt32](repeating: 0, count: texW * texH)

            for s in crest.samples {
                let delta = revealFront - s.ny
                guard delta > -0.08 else { continue }

                let settled = min(1.0, max(0.0, (delta + 0.08) / 0.20))
                let scanFlash = (!reduceMotion && abs(delta) < 0.075)
                    ? (1.0 - abs(delta) / 0.075)
                    : 0.0

                var r = s.r
                var g = s.g
                var b = s.b
                let baseWeight = s.isHalo ? 0.48 : 0.28
                var alpha = min(1.0, (baseWeight + s.energy * 0.82) * settled)

                if s.isHalo && !reduceMotion {
                    let pulse = 0.86 + 0.18 * sin(t * 1.45 - (s.nx - 0.5) * 5.0)
                    r = min(1.0, r * pulse + 0.08)
                    g = min(1.0, g * pulse + 0.05)
                } else if s.isWing && !reduceMotion {
                    let wave = 0.89 + 0.16 * sin(t * 1.25 + abs(s.nx - 0.5) * 10.0 - s.ny * 3.5)
                    b = min(1.0, b * wave + 0.06)
                    g = min(1.0, g * wave)
                }

                if scanFlash > 0.01 {
                    r = min(1.0, r * (1.0 - scanFlash * 0.55) + 0.96 * scanFlash)
                    g = min(1.0, g * (1.0 - scanFlash * 0.55) + 0.84 * scanFlash)
                    b = min(1.0, b * (1.0 - scanFlash * 0.40) + 0.48 * scanFlash)
                    alpha = min(1.0, alpha + scanFlash * 0.45)
                }

                let packed = packPremultipliedRGBA(Float(r), Float(g), Float(b), Float(alpha))
                let x0 = s.col * sub
                let y0 = s.row * sub
                if x0 + 2 < texW, y0 + 2 < texH {
                    let r0 = y0 * texW + x0
                    let r1 = r0 + texW
                    let r2 = r1 + texW
                    crestPixels[r0] = packed; crestPixels[r0 + 1] = packed; crestPixels[r0 + 2] = packed
                    crestPixels[r1] = packed; crestPixels[r1 + 1] = packed; crestPixels[r1 + 2] = packed
                    crestPixels[r2] = packed; crestPixels[r2 + 1] = packed; crestPixels[r2 + 2] = packed
                }
            }

            blitTopDownRGBA(crestPixels, width: texW, height: texH, in: crestRect, ctx: ctx)
        }
    }
}

// MARK: - Live SwiftUI Viewport Overlay

/// Equatable host wrapper so `HolyWorkspaceStore`'s session/tmux updates during
/// startup never invalidate or stall the active intro `TimelineView`.
struct HolyWorkspaceIntroHost: View, Equatable {
    let owner: AnyObject
    let ownerID: ObjectIdentifier
    let archiveStore: HolyArchiveModeStore?

    init(owner: AnyObject, archiveStore: HolyArchiveModeStore?) {
        self.owner = owner
        self.ownerID = ObjectIdentifier(owner)
        self.archiveStore = archiveStore
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.ownerID == rhs.ownerID
    }

    var body: some View {
        HolyTerminalIntroView(
            presenter: .shared,
            owner: owner,
            archiveStore: archiveStore
        )
    }
}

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
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                TimelineView(.animation(paused: reduceMotion)) { timeline in
                    let elapsed = reduceMotion
                        ? HolyTerminalIntroContent.durationSeconds
                        : max(0.0, timeline.date.timeIntervalSince(startedAt))
                    ZStack {
                        Canvas(opaque: true, colorMode: .nonLinear, rendersAsynchronously: true) { context, size in
                            context.withCGContext { cgContext in
                                HolyTerminalIntroRenderer.drawFrame(
                                    in: cgContext,
                                    size: size,
                                    elapsed: elapsed,
                                    reduceMotion: reduceMotion
                                )
                            }
                        }
                        .allowsHitTesting(false)

                        HStack(spacing: 0) {
                            leftTerminalStage(elapsed: elapsed, viewportWidth: geo.size.width)
                            Spacer(minLength: max(180, geo.size.width * 0.42))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .padding(.leading, max(36, geo.size.width * 0.065))
                        .padding(.bottom, 34)
                    }
                }

                footerStatusStrip
            }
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
                let hold = reduceMotion ? 0.35 : HolyTerminalIntroContent.warmBootAutoAdvanceSeconds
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
    private func leftTerminalStage(elapsed: Double, viewportWidth: CGFloat) -> some View {
        let showExtended = presenter.mode.showsExtendedDetails
        let targetHeadline = showExtended ? HolyTerminalIntroContent.headline : HolyTerminalIntroContent.warmBootHeadline
        let styledHeadline = HolyTerminalIntroContent.styledRevealText(
            targetHeadline,
            elapsed: elapsed,
            start: HolyTerminalIntroContent.headlineStartSeconds,
            charsPerSecond: HolyTerminalIntroContent.headlineCharsPerSecond,
            red: 0.94,
            green: 0.78,
            blue: 0.42,
            reduceMotion: reduceMotion
        )

        VStack(alignment: .leading, spacing: 18) {
            Text("HOLY GHOSTTY")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .kerning(2.6)
                .foregroundStyle(
                    Color(red: 0.88, green: 0.75, blue: 0.35)
                        .opacity(reduceMotion ? 1.0 : min(1.0, elapsed / 0.45))
                )

            Text(styledHeadline)
                .font(.system(size: min(19, max(15, viewportWidth * 0.017)), weight: .semibold, design: .monospaced))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)

            if showExtended {
                let styledSubheadline = HolyTerminalIntroContent.styledRevealText(
                    HolyTerminalIntroContent.subheadline,
                    elapsed: elapsed,
                    start: HolyTerminalIntroContent.subheadlineStartSeconds,
                    charsPerSecond: HolyTerminalIntroContent.subheadlineCharsPerSecond,
                    red: 1.0,
                    green: 1.0,
                    blue: 1.0,
                    opacity: 0.88,
                    reduceMotion: reduceMotion
                )

                Text(styledSubheadline)
                    .font(.system(size: 13.5, weight: .regular, design: .monospaced))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

                orbRail(elapsed: elapsed)

                let summaryOpacity = reduceMotion
                    ? 0.92
                    : min(0.92, max(0.0, (elapsed - HolyTerminalIntroContent.summaryRevealStartSeconds) / 0.65))
                Text(HolyTerminalIntroContent.summaryLine(
                    readyLabCount: installedRuntimeIDs?.count,
                    librarySessionCount: librarySessionCount,
                    isIndexedCount: libraryCountIsIndexed
                ))
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(Color(red: 0.56, green: 0.80, blue: 0.96).opacity(summaryOpacity))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: min(500, viewportWidth * 0.48), alignment: .leading)
    }

    @ViewBuilder
    private func orbRail(elapsed: Double) -> some View {
        FlowingHarnessOrbsView(
            orbs: HolyTerminalIntroContent.harnessOrbs,
            installedRuntimeIDs: installedRuntimeIDs,
            elapsed: elapsed,
            reduceMotion: reduceMotion
        )
    }

    private var footerStatusStrip: some View {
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
        // Warm boot never displays extended lab/library telemetry, so avoid spawning
        // CLI readiness subprocesses or SQLite transcript crawls during the boot sweep.
        guard presenter.mode.showsExtendedDetails else { return }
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
            for delay in [2.2, 2.2] {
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
        let revealStart = HolyTerminalIntroContent.orbRevealStartSeconds
            + Double(index) * HolyTerminalIntroContent.orbStaggerSeconds
        let reveal = reduceMotion ? 1.0 : min(1.0, max(0.0, (elapsed - revealStart) / 0.34))
        let isInstalled = installedRuntimeIDs?.contains(orb.id) ?? true
        let pulse = (!reduceMotion && isInstalled)
            ? (0.91 + 0.09 * sin(elapsed * 1.45 + Double(index) * 0.8))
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
