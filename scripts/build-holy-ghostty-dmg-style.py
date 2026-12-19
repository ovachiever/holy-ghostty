#!/usr/bin/env python3
"""Headless macOS DMG visual styling, .VolumeIcon.icns, and Bud1 .DS_Store builder.

Produces a Retina drag-and-drop installer layout without opening Finder or using
AppleScript, so packaging stays deterministic across local builds, SSH, and CI.
"""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import plistlib
import struct
import subprocess
import sys
import tempfile
import zlib

MAC_EPOCH_OFFSET = 2082844800  # Seconds between 1904-01-01 and 1970-01-01.
BACKGROUND_DIR_NAME = ".background"
BACKGROUND_FILE_NAME = "dmg-background-144dpi.png"
VOLUME_ICON_NAME = ".VolumeIcon.icns"

# Logical content geometry (660 x 400 content viewport inside a 660 x 428 chrome-free window).
WINDOW_X = 200
WINDOW_Y = 140
CONTENT_WIDTH = 660
CONTENT_HEIGHT = 400
TITLEBAR_HEIGHT = 28
WINDOW_HEIGHT = CONTENT_HEIGHT + TITLEBAR_HEIGHT
ICON_SIZE = 120.0
APP_ICON_X = 185
APPS_LINK_X = 475
ICON_FINDER_Y = 184  # Measured from top of content view; CG center Y = 400 - 184 = 216.

SWIFT_RENDER_SOURCE = r"""
import AppKit
import CoreGraphics
import Foundation
import ImageIO

let mode = CommandLine.arguments[1]

func roundedFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
    let base = NSFont.systemFont(ofSize: size, weight: weight)
    if let desc = base.fontDescriptor.withDesign(.rounded),
       let rounded = NSFont(descriptor: desc, size: size) {
        return rounded
    }
    return base
}

func drawRadialGlow(ctx: CGContext, center: CGPoint, radius: CGFloat, color: NSColor) {
    let space = CGColorSpaceCreateDeviceRGB()
    let c0 = color.cgColor
    let c1 = color.withAlphaComponent(0.0).cgColor
    guard let grad = CGGradient(colorsSpace: space, colors: [c0, c1] as CFArray, locations: [0.0, 1.0]) else { return }
    ctx.saveGState()
    ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [.drawsAfterEndLocation])
    ctx.restoreGState()
}

func drawTrackedWordmark(centerX: CGFloat, y: CGFloat, size: CGFloat, tracking: CGFloat) {
    let font = roundedFont(size: size, weight: .bold)
    let halo = NSColor(calibratedRed: 0.88, green: 0.75, blue: 0.35, alpha: 1.0)
    let white = NSColor(calibratedWhite: 0.95, alpha: 1.0)
    let str = NSMutableAttributedString()
    str.append(NSAttributedString(string: "HOLY ", attributes: [
        .font: font, .foregroundColor: white, .kern: tracking,
    ]))
    str.append(NSAttributedString(string: "GHOSTTY", attributes: [
        .font: font, .foregroundColor: halo, .kern: tracking,
    ]))
    let sz = str.size()
    str.draw(at: NSPoint(x: centerX - sz.width / 2.0, y: y))
}

func drawFooterRequirement(centerX: CGFloat, y: CGFloat) {
    let font = roundedFont(size: 10.5, weight: .semibold)
    let muted = NSColor(calibratedWhite: 1.0, alpha: 0.46)
    let sep = NSColor(calibratedWhite: 1.0, alpha: 0.26)
    let halo = NSColor(calibratedRed: 0.88, green: 0.75, blue: 0.35, alpha: 0.90)
    let tracking: CGFloat = 1.8

    let str = NSMutableAttributedString()
    str.append(NSAttributedString(string: "DRAG TO APPLICATIONS", attributes: [
        .font: font, .foregroundColor: muted, .kern: tracking,
    ]))
    str.append(NSAttributedString(string: "   ·   ", attributes: [
        .font: font, .foregroundColor: sep, .kern: tracking,
    ]))
    str.append(NSAttributedString(string: "REQUIRES AGENT-DO V2+", attributes: [
        .font: font, .foregroundColor: halo, .kern: tracking,
    ]))
    let sz = str.size()
    str.draw(at: NSPoint(x: centerX - sz.width / 2.0, y: y))
}

func drawGoldArrow(ctx: CGContext, fromX: CGFloat, toX: CGFloat, y: CGFloat) {
    let halo = NSColor(calibratedRed: 0.88, green: 0.75, blue: 0.35, alpha: 1.0)
    drawRadialGlow(ctx: ctx, center: CGPoint(x: (fromX + toX) / 2.0, y: y), radius: 64,
                   color: halo.withAlphaComponent(0.16))

    let dotRect = CGRect(x: fromX - 3.5, y: y - 3.5, width: 7.0, height: 7.0)
    halo.withAlphaComponent(0.75).setFill()
    NSBezierPath(ovalIn: dotRect).fill()

    let shaftStart = fromX + 12.0
    let shaftEnd = toX - 10.0
    ctx.saveGState()
    ctx.setLineWidth(2.2)
    ctx.setLineCap(.round)
    ctx.setLineDash(phase: 0, lengths: [5.0, 5.0])
    ctx.setStrokeColor(halo.withAlphaComponent(0.62).cgColor)
    ctx.move(to: CGPoint(x: shaftStart, y: y))
    ctx.addLine(to: CGPoint(x: shaftEnd - 6.0, y: y))
    ctx.strokePath()
    ctx.restoreGState()

    let head = NSBezierPath()
    head.move(to: CGPoint(x: toX - 13.0, y: y + 8.5))
    head.line(to: CGPoint(x: toX - 2.0, y: y))
    head.line(to: CGPoint(x: toX - 13.0, y: y - 8.5))
    head.lineWidth = 2.6
    head.lineCapStyle = .round
    head.lineJoinStyle = .round
    halo.setStroke()
    head.stroke()
}

// Brushed pewter-gold label capsule (~0.19 relative luminance) keeps Finder's native
// black Light-Mode text and white Dark-Mode text legible on the same backdrop.
func drawLabelCapsule(centerX: CGFloat, centerY: CGFloat, width: CGFloat, height: CGFloat = 24.0) {
    let rect = CGRect(x: centerX - width / 2.0, y: centerY - height / 2.0, width: width, height: height)
    let path = NSBezierPath(roundedRect: rect, xRadius: height / 2.0, yRadius: height / 2.0)
    NSColor(calibratedRed: 0.48, green: 0.47, blue: 0.45, alpha: 0.94).setFill()
    path.fill()
    NSColor(calibratedRed: 0.88, green: 0.75, blue: 0.35, alpha: 0.34).setStroke()
    path.lineWidth = 1.0
    path.stroke()
}

func makeSquircleIcon(_ src: NSImage, pixels: Int) -> Data? {
    let size = CGFloat(pixels)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }
    rep.size = NSSize(width: size, height: size)

    NSGraphicsContext.saveGraphicsState()
    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        NSGraphicsContext.restoreGraphicsState()
        return nil
    }
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext

    let inset = size * 0.095
    let rect = CGRect(x: inset, y: inset, width: size - inset * 2.0, height: size - inset * 2.0)
    let radius = rect.width * 0.225
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.025), blur: size * 0.055,
                  color: NSColor(calibratedWhite: 0, alpha: 0.42).cgColor)
    NSColor(calibratedRed: 0.06, green: 0.06, blue: 0.08, alpha: 1.0).setFill()
    path.fill()
    ctx.restoreGState()

    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    src.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
    NSGraphicsContext.restoreGraphicsState()

    NSColor(calibratedRed: 0.88, green: 0.75, blue: 0.35, alpha: 0.28).setStroke()
    path.lineWidth = max(1.0, size * 0.008)
    path.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

if mode == "assets" {
    let crestURL = URL(fileURLWithPath: CommandLine.arguments[2])
    let appIconURL = URL(fileURLWithPath: CommandLine.arguments[3])
    let bgOutURL = URL(fileURLWithPath: CommandLine.arguments[4])
    let iconsetDir = URL(fileURLWithPath: CommandLine.arguments[5], isDirectory: true)

    guard let crest = NSImage(contentsOf: crestURL),
          let appIcon = NSImage(contentsOf: appIconURL) else {
        fputs("Unable to load crest or app icon image\n", stderr)
        exit(1)
    }

    let widthPt: CGFloat = 660.0
    let heightPt: CGFloat = 400.0
    let scale: CGFloat = 2.0

    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(widthPt * scale),
        pixelsHigh: Int(heightPt * scale),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fputs("Unable to allocate Retina bitmap\n", stderr)
        exit(1)
    }
    // Setting logical size to 660x400 on a 1320x800 bitmap encodes 144.0 DPI automatically.
    rep.size = NSSize(width: widthPt, height: heightPt)

    NSGraphicsContext.saveGraphicsState()
    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        fputs("Unable to create graphics context\n", stderr)
        exit(1)
    }
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    let rect = CGRect(x: 0, y: 0, width: widthPt, height: heightPt)

    let space = CGColorSpaceCreateDeviceRGB()
    let bgTop = NSColor(calibratedRed: 0.075, green: 0.08, blue: 0.11, alpha: 1.0).cgColor
    let bgBot = NSColor(calibratedRed: 0.04, green: 0.042, blue: 0.055, alpha: 1.0).cgColor
    if let grad = CGGradient(colorsSpace: space, colors: [bgTop, bgBot] as CFArray, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: rect.midX, y: rect.maxY),
                               end: CGPoint(x: rect.midX, y: rect.minY), options: [])
    }

    let leftX: CGFloat = 185.0
    let rightX: CGFloat = 475.0
    let iconCenterY: CGFloat = 216.0  // 400 - 184 Finder Iloc.y

    drawRadialGlow(ctx: ctx, center: CGPoint(x: leftX, y: iconCenterY + 4.0), radius: 135.0,
                   color: NSColor(calibratedRed: 0.88, green: 0.75, blue: 0.35, alpha: 0.19))
    drawRadialGlow(ctx: ctx, center: CGPoint(x: rightX, y: iconCenterY + 4.0), radius: 125.0,
                   color: NSColor(calibratedRed: 0.35, green: 0.55, blue: 0.88, alpha: 0.14))

    let crestH: CGFloat = 176.0
    let crestW = crestH * (crest.size.width / max(1.0, crest.size.height))
    let crestRect = CGRect(x: rect.midX - crestW / 2.0, y: iconCenterY - crestH / 2.0 + 2.0, width: crestW, height: crestH)
    crest.draw(in: crestRect, from: .zero, operation: .sourceOver, fraction: 0.065)

    for (cx, stroke) in [
        (leftX, NSColor(calibratedRed: 0.88, green: 0.75, blue: 0.35, alpha: 0.24)),
        (rightX, NSColor(calibratedWhite: 1.0, alpha: 0.13)),
    ] {
        let ringRect = CGRect(x: cx - 58.0, y: iconCenterY - 58.0, width: 116.0, height: 116.0)
        let ring = NSBezierPath(roundedRect: ringRect, xRadius: 28.0, yRadius: 28.0)
        NSColor(calibratedWhite: 1.0, alpha: 0.025).setFill()
        ring.fill()
        stroke.setStroke()
        ring.lineWidth = 1.0
        ring.stroke()
    }

    drawTrackedWordmark(centerX: rect.midX, y: rect.maxY - 48.0, size: 13.5, tracking: 2.6)
    drawGoldArrow(ctx: ctx, fromX: leftX + 76.0, toX: rightX - 72.0, y: iconCenterY)

    // Measured directly against live @2x macOS Finder icon-view rendering (iconSize=120, textSize=13):
    // Finder places the text optical center (cap-top + baseline midpoint, weighted 25% for y/g/p descenders)
    // 78.75pt below Iloc.y (216 - 78.75 = 137.25), leaving 8.5pt of clean obsidian space below the 116x116 ring.
    let labelCenterY = iconCenterY - 78.75
    drawLabelCapsule(centerX: leftX, centerY: labelCenterY, width: 126.0, height: 24.5)
    drawLabelCapsule(centerX: rightX, centerY: labelCenterY, width: 120.0, height: 24.5)

    drawFooterRequirement(centerX: rect.midX, y: 27.0)
    NSGraphicsContext.restoreGraphicsState()

    guard let cgImage = rep.cgImage else {
        fputs("Missing CGImage for DMG background\n", stderr)
        exit(1)
    }
    guard let dest = CGImageDestinationCreateWithURL(bgOutURL as CFURL, "public.png" as CFString, 1, nil) else {
        fputs("Unable to create PNG destination\n", stderr)
        exit(1)
    }
    let props: [CFString: Any] = [
        kCGImagePropertyDPIWidth: 144.0,
        kCGImagePropertyDPIHeight: 144.0,
    ]
    CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
    if !CGImageDestinationFinalize(dest) {
        fputs("Failed writing 144-DPI background PNG\n", stderr)
        exit(1)
    }

    try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
    let specs: [(String, Int)] = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024),
    ]
    for (name, px) in specs {
        guard let data = makeSquircleIcon(appIcon, pixels: px) else {
            fputs("Failed rendering iconset size \(px)\n", stderr)
            exit(1)
        }
        try data.write(to: iconsetDir.appendingPathComponent(name))
    }
} else if mode == "bookmark" {
    let targetURL = URL(fileURLWithPath: CommandLine.arguments[2])
    let outURL = URL(fileURLWithPath: CommandLine.arguments[3])
    let data = try targetURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    try data.write(to: outURL)
} else {
    fputs("Unknown mode: \(mode)\n", stderr)
    exit(2)
}
"""


def _png_chunk(tag: bytes, payload: bytes) -> bytes:
    crc = zlib.crc32(tag + payload) & 0xFFFFFFFF
    return struct.pack(">I", len(payload)) + tag + payload + struct.pack(">I", crc)


def _synthetic_144dpi_png(width: int = 1320, height: int = 800) -> bytes:
    """Fast stdlib-only 144-DPI PNG fallback used strictly under HOLY_GHOSTTY_TESTING=1."""
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    phys = struct.pack(">IIB", 5669, 5669, 1)  # 5669 px/meter == 144.0 DPI
    row = b"\x00" + (b"\x0a\x0b\x0e" * width)
    idat = zlib.compress(row * height, level=1)
    return (
        b"\x89PNG\r\n\x1a\n"
        + _png_chunk(b"IHDR", ihdr)
        + _png_chunk(b"pHYs", phys)
        + _png_chunk(b"IDAT", idat)
        + _png_chunk(b"IEND", b"")
    )


def _synthetic_icns() -> bytes:
    png = _synthetic_144dpi_png(32, 32)
    body = b"icp5" + struct.pack(">I", 8 + len(png)) + png
    return b"icns" + struct.pack(">I", 8 + len(body)) + body


def mac_timestamp(unix_sec: float) -> int:
    return max(0, int(unix_sec) + MAC_EPOCH_OFFSET) & 0xFFFFFFFF


def utc_datetime_bytes(unix_sec: float) -> bytes:
    total = max(0, int(unix_sec) + MAC_EPOCH_OFFSET)
    frac = int((unix_sec - int(unix_sec)) * 65536) & 0xFFFF
    return struct.pack(">HIH", (total >> 32) & 0xFFFF, total & 0xFFFFFFFF, frac)


def utf16be_tagged(value: str) -> bytes:
    encoded = value.encode("utf-16-be")
    return struct.pack(">H", len(value)) + encoded


def build_carbon_alias_v2(
    vol_name: str,
    vol_created_unix: float,
    parent_cnid: int,
    parent_name: str,
    file_cnid: int,
    file_name: str,
    file_created_unix: float,
    mount_point: str,
) -> bytes:
    vol_bytes = vol_name.encode("utf-8")[:27]
    vol_pascal = bytes([len(vol_bytes)]) + vol_bytes.ljust(27, b"\x00")
    file_bytes = file_name.encode("utf-8")[:63]
    file_pascal = bytes([len(file_bytes)]) + file_bytes.ljust(63, b"\x00")

    tags = bytearray()

    def add_tag(tag_id: int, payload: bytes) -> None:
        tags.extend(struct.pack(">hH", tag_id, len(payload)))
        tags.extend(payload)
        if len(payload) % 2 == 1:
            tags.append(0)

    add_tag(0, parent_name.encode("utf-8"))
    add_tag(1, struct.pack(">I", parent_cnid & 0xFFFFFFFF))
    add_tag(2, f"{vol_name}:{parent_name}:{file_name}".encode("utf-8"))
    add_tag(14, utf16be_tagged(file_name))
    add_tag(15, utf16be_tagged(vol_name))
    add_tag(16, utc_datetime_bytes(vol_created_unix))
    add_tag(17, utc_datetime_bytes(file_created_unix))
    add_tag(18, f"/{parent_name}/{file_name}".encode("utf-8"))
    add_tag(19, mount_point.rstrip("/").encode("utf-8"))
    tags.extend(struct.pack(">hH", -1, 0))

    total_len = 150 + len(tags)
    header = struct.pack(
        ">4sHHH28sI2sHI64sII4s4shhIH10s",
        b"\x00\x00\x00\x00",
        total_len,
        2,
        0,
        vol_pascal,
        mac_timestamp(vol_created_unix),
        b"H+",
        5,
        parent_cnid & 0xFFFFFFFF,
        file_pascal,
        file_cnid & 0xFFFFFFFF,
        mac_timestamp(file_created_unix),
        b"\x00\x00\x00\x00",
        b"\x00\x00\x00\x00",
        -1,
        -1,
        0x00000D02,
        0,
        b"\x00" * 10,
    )
    if len(header) != 150:
        raise AssertionError(f"Expected 150-byte Alias v2 header, got {len(header)}")
    return header + bytes(tags)


def encode_ds_record(filename: str, code: bytes, kind: bytes, value: object) -> bytes:
    if len(code) != 4 or len(kind) != 4:
        raise ValueError("DS_Store record code and type must be 4 bytes")
    name_u16 = filename.encode("utf-16-be")
    out = bytearray(struct.pack(">I", len(filename)) + name_u16 + code + kind)
    if kind == b"bool":
        out.append(1 if value else 0)
    elif kind in (b"long", b"shor"):
        out.extend(struct.pack(">I", int(value)))
    elif kind == b"blob":
        if not isinstance(value, (bytes, bytearray)):
            raise TypeError("blob record requires bytes")
        out.extend(struct.pack(">I", len(value)) + bytes(value))
    elif kind == b"ustr":
        text = str(value)
        out.extend(struct.pack(">I", len(text)) + text.encode("utf-16-be"))
    else:
        raise ValueError(f"Unsupported DS_Store type: {kind!r}")
    return bytes(out)


def build_bud1_ds_store(records: list[tuple[str, bytes, bytes, object]]) -> bytes:
    """Serialize a canonical 10,244-byte Apple Bud1 .DS_Store single-leaf B-tree."""
    sorted_recs = sorted(
        records, key=lambda r: (r[0].lower().encode("utf-16-be"), r[1])
    )
    leaf = bytearray(struct.pack(">II", 0, len(sorted_recs)))
    for filename, code, kind, val in sorted_recs:
        leaf.extend(encode_ds_record(filename, code, kind, val))
    if len(leaf) > 4096:
        raise ValueError(f"DS_Store leaf exceeded 4096-byte page: {len(leaf)}")
    leaf_page = bytes(leaf).ljust(4096, b"\x00")

    # Block 1 at arena offset 0x0040 (file offset 0x0044, size 32 = 2^5): DSDB superblock.
    dsdb = struct.pack(">IIIII", 2, 0, len(sorted_recs), 1, 4096).ljust(32, b"\x00")

    # Block 0 at arena offset 0x2000 (file offset 0x2004, size 2048 = 2^11): allocator metadata.
    alloc = bytearray(struct.pack(">II", 3, 0))
    addrs = [0x200B, 0x0045, 0x100C] + [0] * 253
    for addr in addrs:
        alloc.extend(struct.pack(">I", addr))
    # Directory entry: 1 root table named "DSDB" -> block 1.
    alloc.extend(struct.pack(">IB4sI", 1, 4, b"DSDB", 1))

    # Exact buddy freelist partitioning the remaining space of the arena.
    freelist: dict[int, list[int]] = {
        5: [0x20, 0x60],
        7: [0x80],
        8: [0x100],
        9: [0x200],
        10: [0x400],
        11: [0x800, 0x2800],
        12: [0x3000],
        **{b: [1 << b] for b in range(14, 31)},
    }
    for bucket in range(32):
        offsets = freelist.get(bucket, [])
        alloc.extend(struct.pack(">I", len(offsets)))
        for off in offsets:
            alloc.extend(struct.pack(">I", off))
    if len(alloc) > 2048:
        raise AssertionError(f"Allocator block overflow: {len(alloc)}")
    alloc_page = bytes(alloc).ljust(2048, b"\x00")

    # Assemble 4-byte prefix + 0x2800-byte arena = 10,244 bytes total.
    arena = bytearray(0x2800)
    # 32-byte Bud1 header inside arena[0:32] (file bytes 4..36).
    arena[0:32] = struct.pack(
        ">4sIII16s",
        b"Bud1",
        0x2000,
        2048,
        0x2000,
        b"\x00\x00\x10\x0c" + b"\x00" * 12,
    )
    arena[0x0040 : 0x0040 + 32] = dsdb
    arena[0x1000 : 0x1000 + 4096] = leaf_page
    arena[0x2000 : 0x2000 + 2048] = alloc_page
    return b"\x00\x00\x00\x01" + bytes(arena)


def iloc_blob(x: int, y: int) -> bytes:
    return struct.pack(">IIII", x, y, 0xFFFFFFFF, 0)


def prepare_layout(layout_dir: Path, crest_path: Path, app_icon_path: Path) -> None:
    bg_dir = layout_dir / BACKGROUND_DIR_NAME
    bg_dir.mkdir(parents=True, exist_ok=True)
    bg_file = bg_dir / BACKGROUND_FILE_NAME
    vol_icon = layout_dir / VOLUME_ICON_NAME

    if os.environ.get("HOLY_GHOSTTY_TESTING") == "1" and not (
        crest_path.is_file() and app_icon_path.is_file()
    ):
        bg_file.write_bytes(_synthetic_144dpi_png())
        vol_icon.write_bytes(_synthetic_icns())
        return

    if not crest_path.is_file():
        raise FileNotFoundError(f"Missing DMG crest asset: {crest_path}")
    if not app_icon_path.is_file():
        raise FileNotFoundError(f"Missing DMG app icon asset: {app_icon_path}")

    with tempfile.TemporaryDirectory(prefix="holy-dmg-style-") as tmp:
        tmp_path = Path(tmp)
        swift_script = tmp_path / "render.swift"
        iconset_dir = tmp_path / "VolumeIcon.iconset"
        swift_script.write_text(SWIFT_RENDER_SOURCE, encoding="utf-8")
        subprocess.run(
            [
                "/usr/bin/xcrun",
                "swift",
                str(swift_script),
                "assets",
                str(crest_path),
                str(app_icon_path),
                str(bg_file),
                str(iconset_dir),
            ],
            check=True,
        )
        subprocess.run(
            [
                "/usr/bin/iconutil",
                "-c",
                "icns",
                "-o",
                str(vol_icon),
                str(iconset_dir),
            ],
            check=True,
        )

    if not bg_file.is_file() or bg_file.stat().st_size == 0:
        raise RuntimeError("Failed to generate Retina DMG background PNG")
    if not vol_icon.is_file() or vol_icon.stat().st_size == 0:
        raise RuntimeError("Failed to generate .VolumeIcon.icns")


def _birthtime(stat_result: os.stat_result) -> float:
    return float(getattr(stat_result, "st_birthtime", stat_result.st_ctime))


def finalize_mount(mount_dir: Path, vol_name: str) -> None:
    bg_dir = mount_dir / BACKGROUND_DIR_NAME
    bg_file = bg_dir / BACKGROUND_FILE_NAME
    if not bg_file.is_file():
        raise FileNotFoundError(f"Mounted DMG background missing: {bg_file}")

    vol_stat = mount_dir.stat()
    parent_stat = bg_dir.stat()
    file_stat = bg_file.stat()

    alias_bytes = build_carbon_alias_v2(
        vol_name=vol_name,
        vol_created_unix=_birthtime(vol_stat),
        parent_cnid=parent_stat.st_ino,
        parent_name=BACKGROUND_DIR_NAME,
        file_cnid=file_stat.st_ino,
        file_name=BACKGROUND_FILE_NAME,
        file_created_unix=_birthtime(file_stat),
        mount_point=str(mount_dir),
    )

    bookmark_bytes = b""
    if os.environ.get("HOLY_GHOSTTY_TESTING") != "1":
        with tempfile.TemporaryDirectory(prefix="holy-dmg-bmk-") as tmp:
            tmp_path = Path(tmp)
            swift_script = tmp_path / "bookmark.swift"
            bmk_out = tmp_path / "bookmark.bin"
            swift_script.write_text(SWIFT_RENDER_SOURCE, encoding="utf-8")
            subprocess.run(
                [
                    "/usr/bin/xcrun",
                    "swift",
                    str(swift_script),
                    "bookmark",
                    str(bg_file),
                    str(bmk_out),
                ],
                check=True,
            )
            bookmark_bytes = bmk_out.read_bytes()

    bwsp = plistlib.dumps(
        {
            "ContainerShowSidebar": False,
            "ShowPathbar": False,
            "ShowSidebar": False,
            "ShowStatusBar": False,
            "ShowTabView": False,
            "ShowToolbar": False,
            "WindowBounds": f"{{{{{WINDOW_X}, {WINDOW_Y}}}, {{{CONTENT_WIDTH}, {WINDOW_HEIGHT}}}}}",
        },
        fmt=plistlib.FMT_BINARY,
    )
    icvp = plistlib.dumps(
        {
            "arrangeBy": "none",
            "backgroundColorBlue": 0.055,
            "backgroundColorGreen": 0.042,
            "backgroundColorRed": 0.040,
            "backgroundImageAlias": alias_bytes,
            "backgroundType": 2,
            "gridOffsetX": 0.0,
            "gridOffsetY": 0.0,
            "gridSpacing": 100.0,
            "iconSize": ICON_SIZE,
            "labelOnBottom": True,
            "showIconPreview": True,
            "showItemInfo": False,
            "textSize": 13.0,
            "viewOptionsVersion": 1,
        },
        fmt=plistlib.FMT_BINARY,
    )

    records: list[tuple[str, bytes, bytes, object]] = [
        (".", b"bwsp", b"blob", bwsp),
        (".", b"icvp", b"blob", icvp),
        (".", b"vSrn", b"long", 1),
        ("Holy Ghostty.app", b"Iloc", b"blob", iloc_blob(APP_ICON_X, ICON_FINDER_Y)),
        ("Applications", b"Iloc", b"blob", iloc_blob(APPS_LINK_X, ICON_FINDER_Y)),
        (BACKGROUND_DIR_NAME, b"Iloc", b"blob", iloc_blob(APP_ICON_X, 900)),
        (VOLUME_ICON_NAME, b"Iloc", b"blob", iloc_blob(APPS_LINK_X, 900)),
        (".fseventsd", b"Iloc", b"blob", iloc_blob(330, 900)),
    ]
    if bookmark_bytes:
        records.append((".", b"pBBk", b"blob", bookmark_bytes))

    ds_store_bytes = build_bud1_ds_store(records)
    (mount_dir / ".DS_Store").write_bytes(ds_store_bytes)


def main() -> int:
    parser = argparse.ArgumentParser(description="Style Holy Ghostty DMG headlessly.")
    sub = parser.add_subparsers(dest="subcommand", required=True)

    prep = sub.add_parser("prepare-layout")
    prep.add_argument("layout_dir", type=Path)
    prep.add_argument("--crest", type=Path, required=True)
    prep.add_argument("--app-icon", type=Path, required=True)

    fin = sub.add_parser("finalize-mount")
    fin.add_argument("mount_dir", type=Path)
    fin.add_argument("--volname", default="Holy Ghostty")

    args = parser.parse_args()
    if args.subcommand == "prepare-layout":
        prepare_layout(args.layout_dir, args.crest, args.app_icon)
    elif args.subcommand == "finalize-mount":
        finalize_mount(args.mount_dir, args.volname)
    return 0


if __name__ == "__main__":
    sys.exit(main())
