#!/usr/bin/env swift
// Generates an original macOS Retina AppIcon.icns for BoltClip (DouwanTech).
import AppKit
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: generate-icon.swift <output.icns>\n", stderr)
    exit(2)
}

let outputICNS = URL(fileURLWithPath: CommandLine.arguments[1])
let tempRoot = FileManager.default.temporaryDirectory
    .appendingPathComponent("boltclip-icon-\(UUID().uuidString)", isDirectory: true)
let iconsetDir = tempRoot.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tempRoot) }

func renderIcon(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    let s = CGFloat(pixels)
    let colorSpace = CGColorSpaceCreateDeviceRGB()

    // Rounded squircle tile with deep slate-indigo gradient matching Bolt family aesthetic.
    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let corner = rect.width * 0.225
    let tilePath = NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner)

    cg.saveGState()
    tilePath.addClip()
    let bgColors = [
        CGColor(colorSpace: colorSpace, components: [0.09, 0.13, 0.25, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.05, 0.07, 0.14, 1.0])!,
    ] as CFArray
    let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0])!
    cg.drawLinearGradient(bgGrad, start: CGPoint(x: s / 2, y: s), end: CGPoint(x: s / 2, y: 0), options: [])
    cg.restoreGState()

    // Subtle crisp inner highlight border.
    cg.saveGState()
    NSColor(calibratedWhite: 1.0, alpha: 0.14).setStroke()
    tilePath.lineWidth = max(1.0, s * 0.012)
    tilePath.stroke()
    cg.restoreGState()

    // Clipboard card silhouette.
    let cardW = s * 0.48
    let cardH = s * 0.56
    let cardRect = CGRect(x: (s - cardW) / 2, y: s * 0.19, width: cardW, height: cardH)
    let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: s * 0.055, yRadius: s * 0.055)
    NSColor(calibratedRed: 0.16, green: 0.22, blue: 0.36, alpha: 0.92).setFill()
    cardPath.fill()
    NSColor(calibratedWhite: 1.0, alpha: 0.22).setStroke()
    cardPath.lineWidth = max(1.0, s * 0.012)
    cardPath.stroke()

    // Top clipboard clasp bar.
    let claspW = s * 0.22
    let claspH = s * 0.085
    let claspRect = CGRect(x: (s - claspW) / 2, y: cardRect.maxY - claspH * 0.45, width: claspW, height: claspH)
    let claspPath = NSBezierPath(roundedRect: claspRect, xRadius: claspH * 0.42, yRadius: claspH * 0.42)
    NSColor(calibratedRed: 0.78, green: 0.86, blue: 0.98, alpha: 0.95).setFill()
    claspPath.fill()

    // Electric amber-cyan Bolt lightning glyph centered on the card.
    let bolt = NSBezierPath()
    bolt.move(to: CGPoint(x: s * 0.555, y: s * 0.675))
    bolt.line(to: CGPoint(x: s * 0.390, y: s * 0.455))
    bolt.line(to: CGPoint(x: s * 0.495, y: s * 0.455))
    bolt.line(to: CGPoint(x: s * 0.445, y: s * 0.265))
    bolt.line(to: CGPoint(x: s * 0.615, y: s * 0.495))
    bolt.line(to: CGPoint(x: s * 0.505, y: s * 0.495))
    bolt.close()

    cg.saveGState()
    bolt.addClip()
    let boltColors = [
        CGColor(colorSpace: colorSpace, components: [0.35, 0.85, 1.00, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.18, 0.52, 1.00, 1.0])!,
    ] as CFArray
    let boltGrad = CGGradient(colorsSpace: colorSpace, colors: boltColors, locations: [0.0, 1.0])!
    cg.drawLinearGradient(
        boltGrad,
        start: CGPoint(x: s * 0.5, y: s * 0.7),
        end: CGPoint(x: s * 0.5, y: s * 0.25),
        options: []
    )
    cg.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let sizes: [(String, Int)] = [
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

for (name, px) in sizes {
    let data = renderIcon(pixels: px)
    try data.write(to: iconsetDir.appendingPathComponent(name))
}

try FileManager.default.createDirectory(
    at: outputICNS.deletingLastPathComponent(),
    withIntermediateDirectories: true
)

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", outputICNS.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}
print("Generated \(outputICNS.path)")
