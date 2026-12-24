#!/usr/bin/env swift
import Foundation
import AppKit
import CoreGraphics

// Generates a crisp, retro-modern Classic Mac Disc Extractor AppIcon.icns directly in pure Swift.

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-icon.swift <output-AppIcon.icns>\n", stderr)
    exit(1)
}

let outputPath = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: outputPath.deletingLastPathComponent(), withIntermediateDirectories: true)

// Standard Apple ICNS PNG chunk types (macOS 10.7+ through macOS 26+)
let icnsEntries: [(fourCC: String, px: Int)] = [
    ("icp4", 16),   // 16x16
    ("ic11", 32),   // 16x16@2x
    ("icp5", 32),   // 32x32
    ("ic12", 64),   // 32x32@2x
    ("ic07", 128),  // 128x128
    ("ic13", 256),  // 128x128@2x
    ("ic08", 256),  // 256x256
    ("ic14", 512),  // 256x256@2x
    ("ic09", 512),  // 512x512
    ("ic10", 1024)  // 512x512@2x
]

func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let colorSpace = CGColorSpaceCreateDeviceRGB()

    // 1. macOS squircle background (deep Bondi / classic Mac indigo-slate gradient)
    let inset = s * 0.08
    let bgRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = bgRect.width * 0.225
    let bgPath = CGPath(roundedRect: bgRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.03, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
    ctx.addPath(bgPath)
    ctx.setFillColor(CGColor(red: 0.14, green: 0.20, blue: 0.34, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let bgColors = [
        CGColor(red: 0.20, green: 0.33, blue: 0.56, alpha: 1.0),
        CGColor(red: 0.11, green: 0.16, blue: 0.28, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: s * 0.5, y: bgRect.maxY), end: CGPoint(x: s * 0.5, y: bgRect.minY), options: [])
    }

    // Subtle classic Mac pinstripe texture across top half
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.035))
    let stripeStep = max(2.0, s * 0.025)
    var y = bgRect.minY
    while y < bgRect.maxY {
        ctx.fill(CGRect(x: bgRect.minX, y: y, width: bgRect.width, height: stripeStep * 0.45))
        y += stripeStep
    }
    ctx.restoreGState()

    // Inner bevel highlight on squircle
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokePath()
    ctx.restoreGState()

    // 2. Optical Disc centered slightly above middle
    let discCenter = CGPoint(x: s * 0.50, y: s * 0.52)
    let outerR = s * 0.31
    let midR = s * 0.115
    let holeR = s * 0.065

    // Disc drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.02), blur: s * 0.035, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.45))
    let discRing = CGMutablePath()
    discRing.addEllipse(in: CGRect(x: discCenter.x - outerR, y: discCenter.y - outerR, width: outerR * 2, height: outerR * 2))
    discRing.addEllipse(in: CGRect(x: discCenter.x - holeR, y: discCenter.y - holeR, width: holeR * 2, height: holeR * 2))
    ctx.addPath(discRing)
    ctx.setFillColor(CGColor(red: 0.86, green: 0.89, blue: 0.94, alpha: 1.0))
    ctx.fillPath(using: .evenOdd)
    ctx.restoreGState()

    // Metallic disc surface + rainbow CD sheen
    ctx.saveGState()
    ctx.addPath(discRing)
    ctx.clip(using: .evenOdd)

    let metalColors = [
        CGColor(red: 0.97, green: 0.98, blue: 1.00, alpha: 1.0),
        CGColor(red: 0.78, green: 0.83, blue: 0.90, alpha: 1.0),
        CGColor(red: 0.90, green: 0.93, blue: 0.97, alpha: 1.0)
    ] as CFArray
    if let metalGrad = CGGradient(colorsSpace: colorSpace, colors: metalColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            metalGrad,
            start: CGPoint(x: discCenter.x - outerR, y: discCenter.y + outerR),
            end: CGPoint(x: discCenter.x + outerR, y: discCenter.y - outerR),
            options: []
        )
    }

    // Iridescent specular wedges
    let wedgeAngles: [(CGFloat, CGFloat, CGColor)] = [
        (0.25, 0.75, CGColor(red: 0.35, green: 0.85, blue: 1.00, alpha: 0.42)),
        (0.55, 1.05, CGColor(red: 0.78, green: 0.42, blue: 1.00, alpha: 0.34)),
        (0.90, 1.35, CGColor(red: 1.00, green: 0.56, blue: 0.38, alpha: 0.28)),
        (.pi + 0.25, .pi + 0.80, CGColor(red: 0.32, green: 0.90, blue: 0.85, alpha: 0.38)),
        (.pi + 0.65, .pi + 1.20, CGColor(red: 0.88, green: 0.48, blue: 0.98, alpha: 0.30))
    ]
    for (a1, a2, color) in wedgeAngles {
        let p = CGMutablePath()
        p.move(to: discCenter)
        p.addArc(center: discCenter, radius: outerR * 1.1, startAngle: a1, endAngle: a2, clockwise: false)
        p.closeSubpath()
        ctx.addPath(p)
        ctx.setFillColor(color)
        ctx.fillPath()
    }

    // Inner polycarbonate clamping ring
    ctx.setFillColor(CGColor(red: 0.70, green: 0.76, blue: 0.84, alpha: 0.65))
    ctx.fillEllipse(in: CGRect(x: discCenter.x - midR, y: discCenter.y - midR, width: midR * 2, height: midR * 2))

    // Disc outer rim
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.7))
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokeEllipse(in: CGRect(x: discCenter.x - outerR, y: discCenter.y - outerR, width: outerR * 2, height: outerR * 2))
    ctx.restoreGState()

    // 3. Bright orange-amber Classic Mac extraction arrow badge in lower-right
    let badgeR = s * 0.155
    let badgeCenter = CGPoint(x: s * 0.70, y: s * 0.29)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.025, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.45))
    let badgeRect = CGRect(x: badgeCenter.x - badgeR, y: badgeCenter.y - badgeR, width: badgeR * 2, height: badgeR * 2)
    ctx.addEllipse(in: badgeRect)
    ctx.setFillColor(CGColor(red: 0.98, green: 0.52, blue: 0.14, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addEllipse(in: badgeRect)
    ctx.clip()
    let badgeGradColors = [
        CGColor(red: 1.00, green: 0.65, blue: 0.22, alpha: 1.0),
        CGColor(red: 0.90, green: 0.36, blue: 0.08, alpha: 1.0)
    ] as CFArray
    if let bGrad = CGGradient(colorsSpace: colorSpace, colors: badgeGradColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(bGrad, start: CGPoint(x: badgeCenter.x, y: badgeRect.maxY), end: CGPoint(x: badgeCenter.x, y: badgeRect.minY), options: [])
    }
    ctx.restoreGState()

    // White downward extraction arrow inside badge
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.setLineWidth(max(1.5, s * 0.032))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    let shaftTop = CGPoint(x: badgeCenter.x, y: badgeCenter.y + badgeR * 0.48)
    let shaftBottom = CGPoint(x: badgeCenter.x, y: badgeCenter.y - badgeR * 0.28)
    ctx.move(to: shaftTop)
    ctx.addLine(to: shaftBottom)
    ctx.strokePath()

    // Chevron head
    ctx.move(to: CGPoint(x: badgeCenter.x - badgeR * 0.34, y: badgeCenter.y - badgeR * 0.02))
    ctx.addLine(to: CGPoint(x: badgeCenter.x, y: badgeCenter.y - badgeR * 0.38))
    ctx.addLine(to: CGPoint(x: badgeCenter.x + badgeR * 0.34, y: badgeCenter.y - badgeR * 0.02))
    ctx.strokePath()

    // Tray bar underneath
    ctx.move(to: CGPoint(x: badgeCenter.x - badgeR * 0.38, y: badgeCenter.y - badgeR * 0.52))
    ctx.addLine(to: CGPoint(x: badgeCenter.x + badgeR * 0.38, y: badgeCenter.y - badgeR * 0.52))
    ctx.strokePath()
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

var renderedCache: [Int: Data] = [:]
var body = Data()

func appendUInt32BE(_ value: UInt32, to data: inout Data) {
    data.append(UInt8((value >> 24) & 0xFF))
    data.append(UInt8((value >> 16) & 0xFF))
    data.append(UInt8((value >> 8) & 0xFF))
    data.append(UInt8(value & 0xFF))
}

for entry in icnsEntries {
    let png: Data
    if let cached = renderedCache[entry.px] {
        png = cached
    } else {
        guard let fresh = renderIcon(size: entry.px) else {
            fputs("Failed to render \(entry.px)px icon\n", stderr)
            exit(1)
        }
        renderedCache[entry.px] = fresh
        png = fresh
    }
    body.append(contentsOf: entry.fourCC.utf8)
    appendUInt32BE(UInt32(8 + png.count), to: &body)
    body.append(png)
}

var icns = Data()
icns.append(contentsOf: "icns".utf8)
appendUInt32BE(UInt32(8 + body.count), to: &icns)
icns.append(body)

try icns.write(to: outputPath)
print("Generated AppIcon.icns (\(icns.count) bytes) at \(outputPath.path)")
