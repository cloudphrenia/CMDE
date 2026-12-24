#!/usr/bin/env swift
import Foundation
import AppKit
import CoreGraphics

// Compiles a 1024x1024 master PNG (Resources/AppIcon.png) into a multi-resolution Apple AppIcon.icns.

guard CommandLine.arguments.count >= 3 else {
    fputs("Usage: generate-icon.swift <input-AppIcon.png> <output-AppIcon.icns>\n", stderr)
    exit(1)
}

let inputPath = URL(fileURLWithPath: CommandLine.arguments[1])
let outputPath = URL(fileURLWithPath: CommandLine.arguments[2])

guard let nsImage = NSImage(contentsOf: inputPath),
      let sourceCG = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Error: Could not load source icon PNG at \(inputPath.path)\n", stderr)
    exit(1)
}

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

let colorSpace = CGColorSpaceCreateDeviceRGB()

func resizeToPNG(_ image: CGImage, px: Int) -> Data? {
    guard let ctx = CGContext(
        data: nil,
        width: px,
        height: px,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: px, height: px))
    guard let resized = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: resized)
    return rep.representation(using: .png, properties: [:])
}

func appendUInt32BE(_ value: UInt32, to data: inout Data) {
    data.append(UInt8((value >> 24) & 0xFF))
    data.append(UInt8((value >> 16) & 0xFF))
    data.append(UInt8((value >> 8) & 0xFF))
    data.append(UInt8(value & 0xFF))
}

var cache: [Int: Data] = [:]
var body = Data()

for entry in icnsEntries {
    let png: Data
    if let cached = cache[entry.px] {
        png = cached
    } else {
        guard let fresh = resizeToPNG(sourceCG, px: entry.px) else {
            fputs("Error: Failed to render \(entry.px)x\(entry.px) icon\n", stderr)
            exit(1)
        }
        cache[entry.px] = fresh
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
print("Generated AppIcon.icns (\(icns.count) bytes) from \(inputPath.lastPathComponent) -> \(outputPath.path)")
