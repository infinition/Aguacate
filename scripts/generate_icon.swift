#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output_png_path>\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments[1]
let size = 1024
let rect = CGRect(x: 0, y: 0, width: size, height: size)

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
) else {
    fputs("Failed to allocate bitmap\n", stderr)
    exit(1)
}

NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = ctx
let cg = ctx.cgContext
cg.setAllowsAntialiasing(true)
cg.setShouldAntialias(true)

let inset: CGFloat = 64
let squircleRect = rect.insetBy(dx: inset, dy: inset)
let squirclePath = NSBezierPath(roundedRect: squircleRect, xRadius: 215, yRadius: 215)
let space = CGColorSpaceCreateDeviceRGB()

// Deep studio midnight backdrop
let bgColors = [
    NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.20, alpha: 1.0).cgColor,
    NSColor(calibratedRed: 0.06, green: 0.07, blue: 0.12, alpha: 1.0).cgColor
] as CFArray
let bgGradient = CGGradient(colorsSpace: space, colors: bgColors, locations: [0.0, 1.0])!

cg.saveGState()
squirclePath.addClip()
cg.drawLinearGradient(
    bgGradient,
    start: CGPoint(x: 512, y: squircleRect.maxY),
    end: CGPoint(x: 512, y: squircleRect.minY),
    options: []
)

// Subtle infinite-board dot grid in background
cg.setFillColor(NSColor.white.withAlphaComponent(0.08).cgColor)
for gx in stride(from: 130, through: 900, by: 64) {
    for gy in stride(from: 130, through: 900, by: 64) {
        cg.fillEllipse(in: CGRect(x: CGFloat(gx) - 3, y: CGFloat(gy) - 3, width: 6, height: 6))
    }
}

// Soft pink aura behind the axolotl
let glowColors = [
    NSColor(calibratedRed: 0.98, green: 0.45, blue: 0.65, alpha: 0.30).cgColor,
    NSColor(calibratedRed: 0.98, green: 0.45, blue: 0.65, alpha: 0.0).cgColor
] as CFArray
let glowGradient = CGGradient(colorsSpace: space, colors: glowColors, locations: [0.0, 1.0])!
cg.drawRadialGradient(
    glowGradient,
    startCenter: CGPoint(x: 512, y: 500),
    startRadius: 30,
    endCenter: CGPoint(x: 512, y: 500),
    endRadius: 410,
    options: []
)

// Helper to draw stylized axolotl feathery gill fronds (3 on each side)
func drawGillFrond(origin: CGPoint, angle: CGFloat, length: CGFloat) {
    cg.saveGState()
    cg.translateBy(x: origin.x, y: origin.y)
    cg.rotate(by: angle)

    let frondColor = NSColor(calibratedRed: 0.96, green: 0.36, blue: 0.58, alpha: 1.0)
    let tipColor = NSColor(calibratedRed: 1.0, green: 0.56, blue: 0.72, alpha: 1.0)

    // Main frond capsule
    let stem = NSBezierPath(roundedRect: CGRect(x: 0, y: -22, width: length, height: 44), xRadius: 22, yRadius: 22)
    frondColor.setFill()
    stem.fill()

    // Soft feathered tufts along the frond
    for offset in [0.35, 0.62, 0.86] {
        let px = length * CGFloat(offset)
        let tuftTop = NSBezierPath(ovalIn: CGRect(x: px - 22, y: 8, width: 44, height: 46))
        let tuftBot = NSBezierPath(ovalIn: CGRect(x: px - 22, y: -54, width: 44, height: 46))
        tipColor.setFill()
        tuftTop.fill()
        tuftBot.fill()
    }
    cg.restoreGState()
}

// Left 3 gills
drawGillFrond(origin: CGPoint(x: 315, y: 590), angle: 2.68, length: 165)
drawGillFrond(origin: CGPoint(x: 290, y: 500), angle: 3.12, length: 185)
drawGillFrond(origin: CGPoint(x: 318, y: 410), angle: 3.56, length: 160)

// Right 3 gills
drawGillFrond(origin: CGPoint(x: 709, y: 590), angle: 0.46, length: 165)
drawGillFrond(origin: CGPoint(x: 734, y: 500), angle: 0.02, length: 185)
drawGillFrond(origin: CGPoint(x: 706, y: 410), angle: -0.42, length: 160)

// Cute rounded Axolotl head
let headRect = CGRect(x: 272, y: 295, width: 480, height: 400)
let headPath = NSBezierPath(roundedRect: headRect, xRadius: 200, yRadius: 195)
let headColors = [
    NSColor(calibratedRed: 1.0, green: 0.84, blue: 0.89, alpha: 1.0).cgColor,
    NSColor(calibratedRed: 0.98, green: 0.67, blue: 0.78, alpha: 1.0).cgColor
] as CFArray
let headGradient = CGGradient(colorsSpace: space, colors: headColors, locations: [0.0, 1.0])!

cg.saveGState()
headPath.addClip()
cg.drawLinearGradient(
    headGradient,
    start: CGPoint(x: 512, y: headRect.maxY),
    end: CGPoint(x: 512, y: headRect.minY),
    options: []
)
cg.restoreGState()

// Soft coral cheek blushes
NSColor(calibratedRed: 0.98, green: 0.48, blue: 0.65, alpha: 0.42).setFill()
NSBezierPath(ovalIn: CGRect(x: 325, y: 405, width: 82, height: 48)).fill()
NSBezierPath(ovalIn: CGRect(x: 617, y: 405, width: 82, height: 48)).fill()

// Glossy dark eyes
let eyeDark = NSColor(calibratedRed: 0.10, green: 0.11, blue: 0.18, alpha: 1.0)
eyeDark.setFill()
NSBezierPath(ovalIn: CGRect(x: 372, y: 472, width: 66, height: 66)).fill()
NSBezierPath(ovalIn: CGRect(x: 586, y: 472, width: 66, height: 66)).fill()

// Eye sparkles
NSColor.white.setFill()
NSBezierPath(ovalIn: CGRect(x: 392, y: 506, width: 22, height: 22)).fill()
NSBezierPath(ovalIn: CGRect(x: 606, y: 506, width: 22, height: 22)).fill()
NSColor.white.withAlphaComponent(0.7).setFill()
NSBezierPath(ovalIn: CGRect(x: 414, y: 488, width: 10, height: 10)).fill()
NSBezierPath(ovalIn: CGRect(x: 628, y: 488, width: 10, height: 10)).fill()

// Gentle Axolotl smile curve
let smile = NSBezierPath()
smile.move(to: CGPoint(x: 454, y: 432))
smile.curve(
    to: CGPoint(x: 570, y: 432),
    controlPoint1: CGPoint(x: 482, y: 394),
    controlPoint2: CGPoint(x: 542, y: 394)
)
eyeDark.withAlphaComponent(0.88).setStroke()
smile.lineWidth = 18
smile.lineCapStyle = .round
smile.stroke()

cg.restoreGState()

// Crisp inner squircle rim
NSColor.white.withAlphaComponent(0.18).setStroke()
squirclePath.lineWidth = 6
squirclePath.stroke()

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try png.write(to: URL(fileURLWithPath: outputPath))
print("Generated Axolotl icon: \(outputPath)")
