#!/usr/bin/env swift
// make-icon.swift — regenerate artwork/AppIcon.icns for ADP Master.
//
// Run from the `native-app/` directory:
//   swift scripts/make-icon.swift
//
// The icon is the "clock" motif: a macOS-style rounded-rect tile (squircle-like
// continuous corners, ~22.5% radius) filled with the system blue, plus a white
// clock glyph centred at ~62% of the tile. The glyph comes from the Phosphor
// "clock-fill" SVG committed in `artwork/clock-fill.svg` (rendered through
// CoreSVG via NSImage, then white-tinted). If that render yields nothing (no SVG
// support, unreadable file, empty alpha), the script falls back to the SF Symbol
// `clock.fill` — the same motif the menu bar label uses.
//
// Output: artwork/AppIcon.icns (committed; this script is for regeneration, not
// a build-time dependency). No third-party dependencies: SwiftUI for the
// composition, Process for `iconutil` / `sips`, which ship with macOS.

import AppKit
import Foundation
import SwiftUI

// MARK: - Paths

/// Resolve `native-app/` from the script location so the script works from the
/// package root as documented, and from anywhere else too.
let scriptURL = URL(fileURLWithPath: #filePath)
let scriptDir = scriptURL.deletingLastPathComponent()
let packageDir: URL = {
    let candidate = scriptDir.deletingLastPathComponent()
    if FileManager.default.fileExists(atPath: candidate.appendingPathComponent("artwork").path) {
        return candidate
    }
    return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
}()

let artworkDir = packageDir.appendingPathComponent("artwork", isDirectory: true)
let svgURL = artworkDir.appendingPathComponent("clock-fill.svg")
let iconsetURL = artworkDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
let icnsURL = artworkDir.appendingPathComponent("AppIcon.icns")

let fileManager = FileManager.default

// MARK: - Glyph loading

/// Render an `NSImage` into a bitmap and report whether it has any non-zero
/// alpha. Some SVG paths (`fill="currentColor"`) can decode to a fully
/// transparent image instead of failing outright, so "did it work?" has to be
/// answered on the pixels, not on the non-nil `NSImage`.
func hasVisiblePixels(_ image: NSImage) -> Bool {
    let side = 64
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: side,
        pixelsHigh: side,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: side * 4,
        bitsPerPixel: 32
    ) else { return false }

    NSGraphicsContext.saveGraphicsState()
    guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
        NSGraphicsContext.restoreGraphicsState()
        return false
    }
    NSGraphicsContext.current = context
    image.draw(
        in: NSRect(x: 0, y: 0, width: side, height: side),
        from: .zero,
        operation: .copy,
        fraction: 1
    )
    NSGraphicsContext.restoreGraphicsState()

    guard let data = rep.bitmapData else { return false }
    let pixels = UnsafeBufferPointer(
        start: UnsafeRawPointer(data).assumingMemoryBound(to: UInt8.self),
        count: side * side * 4
    )
    for index in stride(from: 3, to: pixels.count, by: 4) where pixels[index] > 8 {
        return true
    }
    return false
}

/// Load the Phosphor SVG and turn it into a pure white glyph (white fill, source
/// alpha preserved) so it stays legible on the blue tile regardless of which
/// colour CoreSVG assigns to `currentColor`.
func loadPhosphorGlyph() -> NSImage? {
    guard fileManager.fileExists(atPath: svgURL.path) else {
        print("glyph: phosphor SVG missing at \(svgURL.path)")
        return nil
    }
    guard let image = NSImage(contentsOf: svgURL), image.size.width > 0, image.size.height > 0 else {
        return nil
    }
    guard hasVisiblePixels(image) else { return nil }

    let side = 1024
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: side,
        pixelsHigh: side,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: side * 4,
        bitsPerPixel: 32
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        NSGraphicsContext.restoreGraphicsState()
        return nil
    }
    NSGraphicsContext.current = context

    // The SVG is 256×256 with its own padding baked in: draw it to fill the
    // square canvas, the caller scales it down to 62% of the tile.
    let canvas = NSRect(x: 0, y: 0, width: side, height: side)
    image.draw(in: canvas, from: .zero, operation: .sourceOver, fraction: 1)

    // destinationIn: keep the glyph's alpha, replace its colour with white.
    context.compositingOperation = .destinationIn
    NSColor.white.setFill()
    canvas.fill()
    NSGraphicsContext.restoreGraphicsState()

    let tinted = NSImage(size: NSSize(width: side, height: side))
    tinted.addRepresentation(bitmap)
    return tinted
}

let phosphorGlyph = loadPhosphorGlyph()
let glyphSource = phosphorGlyph == nil ? "sf-symbol" : "phosphor-svg"
print("glyph: \(glyphSource)")

// MARK: - Icon composition

/// macOS-style icon: one rounded-rect tile + one centred glyph (~62%).
struct AppIconView: View {
    let size: CGFloat
    let glyph: NSImage?

    private var tileColor: Color { Color(red: 0, green: 0.478, blue: 1) }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .fill(tileColor)

            glyphContent
                .frame(width: size * 0.62, height: size * 0.62)
                // Template rendering + white: the glyph is a silhouette, so the
                // icon keeps a single flat white mark whatever the source's own
                // colour is (an SVG `currentColor` may decode as black).
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .clipped()
    }

    @ViewBuilder
    private var glyphContent: some View {
        if let glyph {
            Image(nsImage: glyph)
                .resizable()
                .renderingMode(.template)
                .interpolation(.high)
                .scaledToFit()
        } else {
            Image(systemName: "clock.fill")
                .resizable()
                .renderingMode(.template)
                .interpolation(.high)
                .scaledToFit()
        }
    }
}

/// Render the icon at exactly `size` pixels (scale 1: the frame *is* the pixel
/// grid, so a 1024 canvas yields a 1024×1024 PNG).
@MainActor
func renderIcon(size: CGFloat) -> Data? {
    let renderer = ImageRenderer(content: AppIconView(size: size, glyph: phosphorGlyph))
    renderer.scale = 1
    guard let nsImage = renderer.nsImage,
          let tiff = nsImage.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff) else { return nil }
    return rep.representation(using: .png, properties: [:])
}

// MARK: - .iconset

/// Standard macOS iconset entries: `(file name, pixel size)`.
let iconsetEntries: [(String, CGFloat)] = [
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

@MainActor
func writeIconset() throws {
    try? fileManager.removeItem(at: iconsetURL)
    try fileManager.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

    for (name, size) in iconsetEntries {
        guard let png = renderIcon(size: size) else {
            throw NSError(
                domain: "make-icon",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "render failed at \(Int(size)) px"]
            )
        }
        try png.write(to: iconsetURL.appendingPathComponent(name))
    }
}

/// Run a system tool, inheriting stdout/stderr so `iconutil` warnings are visible.
func run(_ tool: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/\(tool)")
    process.arguments = arguments
    // Keep our own lines ahead of the child's (stdout is block-buffered when
    // redirected, the child writes straight to the same descriptor).
    fflush(stdout)
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw NSError(
            domain: "make-icon",
            code: Int(process.terminationStatus),
            userInfo: [NSLocalizedDescriptionKey: "\(tool) exited \(process.terminationStatus)"]
        )
    }
}

// MARK: - Main

// Top-level script code is not guaranteed to be main-actor isolated; every
// render touches AppKit/SwiftUI, so pin the work to the main thread explicitly.
try MainActor.assumeIsolated {
    assert(Thread.isMainThread, "icon rendering must run on the main thread")

    try writeIconset()

    if fileManager.fileExists(atPath: icnsURL.path) {
        try fileManager.removeItem(at: icnsURL)
    }
    try run("iconutil", ["-c", "icns", iconsetURL.path, "-o", icnsURL.path])

    // Evidence: the 1024 render is the retina iOS-style "hero" size of the set.
    let hero = iconsetURL.appendingPathComponent("icon_512x512@2x.png")
    try run("sips", ["-g", "pixelWidth", hero.path])

    let size = (try? fileManager.attributesOfItem(atPath: icnsURL.path)[.size] as? Int) ?? 0
    print("iconset: \(iconsetURL.path)")
    print("icns: \(icnsURL.path) (\(size) bytes)")

    // The .iconset is a pure intermediate of this script (and ten PNGs in the
    // repo); only the .icns is committed.
    try? fileManager.removeItem(at: iconsetURL)
    print("cleaned: removed the intermediate .iconset")
}
