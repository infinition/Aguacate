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
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
) else {
    fputs("Failed to allocate bitmap\n", stderr)
    exit(1)
}

NSGraphicsContext.saveGraphicsState()
let context = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = context
let cg = context.cgContext
cg.setAllowsAntialiasing(true)
cg.setShouldAntialias(true)
let space = CGColorSpaceCreateDeviceRGB()
let squircle = NSBezierPath(roundedRect: rect.insetBy(dx: 64, dy: 64), xRadius: 215, yRadius: 215)

let background = CGGradient(colorsSpace: space, colors: [
    NSColor(calibratedRed: 0.08, green: 0.20, blue: 0.17, alpha: 1).cgColor,
    NSColor(calibratedRed: 0.025, green: 0.08, blue: 0.075, alpha: 1).cgColor
] as CFArray, locations: [0, 1])!
cg.saveGState()
squircle.addClip()
cg.drawLinearGradient(background, start: CGPoint(x: 512, y: 960), end: CGPoint(x: 512, y: 64), options: [])

// Soft green glow
let glow = CGGradient(colorsSpace: space, colors: [
    NSColor(calibratedRed: 0.55, green: 0.90, blue: 0.31, alpha: 0.26).cgColor,
    NSColor(calibratedRed: 0.55, green: 0.90, blue: 0.31, alpha: 0).cgColor
] as CFArray, locations: [0, 1])!
cg.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 515), startRadius: 20,
                      endCenter: CGPoint(x: 512, y: 515), endRadius: 410, options: [])

// A quiet dotted canvas motif
cg.setFillColor(NSColor.white.withAlphaComponent(0.07).cgColor)
for x in stride(from: 150, through: 874, by: 72) {
    for y in stride(from: 150, through: 874, by: 72) {
        cg.fillEllipse(in: CGRect(x: x - 3, y: y - 3, width: 6, height: 6))
    }
}

// Avocado silhouette with a tapered top and rounded base
let fruit = NSBezierPath()
fruit.move(to: CGPoint(x: 512, y: 810))
fruit.curve(to: CGPoint(x: 790, y: 483), controlPoint1: CGPoint(x: 672, y: 802), controlPoint2: CGPoint(x: 790, y: 650))
fruit.curve(to: CGPoint(x: 512, y: 207), controlPoint1: CGPoint(x: 790, y: 316), controlPoint2: CGPoint(x: 675, y: 207))
fruit.curve(to: CGPoint(x: 234, y: 483), controlPoint1: CGPoint(x: 349, y: 207), controlPoint2: CGPoint(x: 234, y: 316))
fruit.curve(to: CGPoint(x: 512, y: 810), controlPoint1: CGPoint(x: 234, y: 650), controlPoint2: CGPoint(x: 352, y: 802))
fruit.close()
NSColor(calibratedRed: 0.13, green: 0.43, blue: 0.25, alpha: 1).setFill()
fruit.fill()

let flesh = NSBezierPath()
flesh.move(to: CGPoint(x: 512, y: 753))
flesh.curve(to: CGPoint(x: 735, y: 483), controlPoint1: CGPoint(x: 641, y: 746), controlPoint2: CGPoint(x: 735, y: 623))
flesh.curve(to: CGPoint(x: 512, y: 264), controlPoint1: CGPoint(x: 735, y: 348), controlPoint2: CGPoint(x: 642, y: 264))
flesh.curve(to: CGPoint(x: 289, y: 483), controlPoint1: CGPoint(x: 382, y: 264), controlPoint2: CGPoint(x: 289, y: 348))
flesh.curve(to: CGPoint(x: 512, y: 753), controlPoint1: CGPoint(x: 289, y: 623), controlPoint2: CGPoint(x: 383, y: 746))
flesh.close()
let fleshGradient = CGGradient(colorsSpace: space, colors: [
    NSColor(calibratedRed: 0.82, green: 0.91, blue: 0.40, alpha: 1).cgColor,
    NSColor(calibratedRed: 0.53, green: 0.77, blue: 0.27, alpha: 1).cgColor
] as CFArray, locations: [0, 1])!
cg.saveGState()
flesh.addClip()
cg.drawLinearGradient(fleshGradient, start: CGPoint(x: 512, y: 760), end: CGPoint(x: 512, y: 250), options: [])
cg.restoreGState()

// Seed
let seed = NSBezierPath(ovalIn: CGRect(x: 412, y: 355, width: 200, height: 220))
let seedGradient = CGGradient(colorsSpace: space, colors: [
    NSColor(calibratedRed: 0.57, green: 0.31, blue: 0.16, alpha: 1).cgColor,
    NSColor(calibratedRed: 0.31, green: 0.16, blue: 0.10, alpha: 1).cgColor
] as CFArray, locations: [0, 1])!
cg.saveGState()
seed.addClip()
cg.drawLinearGradient(seedGradient, start: CGPoint(x: 512, y: 575), end: CGPoint(x: 512, y: 355), options: [])
cg.restoreGState()
NSColor(calibratedRed: 0.90, green: 0.68, blue: 0.35, alpha: 0.75).setFill()
NSBezierPath(ovalIn: CGRect(x: 447, y: 510, width: 42, height: 24)).fill()

// Small leaf emerging from the top
let leaf = NSBezierPath()
leaf.move(to: CGPoint(x: 512, y: 796))
leaf.curve(to: CGPoint(x: 647, y: 879), controlPoint1: CGPoint(x: 516, y: 874), controlPoint2: CGPoint(x: 594, y: 910))
leaf.curve(to: CGPoint(x: 512, y: 796), controlPoint1: CGPoint(x: 627, y: 824), controlPoint2: CGPoint(x: 556, y: 795))
leaf.close()
NSColor(calibratedRed: 0.47, green: 0.78, blue: 0.31, alpha: 1).setFill()
leaf.fill()
let vein = NSBezierPath()
vein.move(to: CGPoint(x: 521, y: 808))
vein.curve(to: CGPoint(x: 617, y: 858), controlPoint1: CGPoint(x: 550, y: 824), controlPoint2: CGPoint(x: 582, y: 846))
NSColor(calibratedRed: 0.76, green: 0.91, blue: 0.48, alpha: 0.8).setStroke()
vein.lineWidth = 8
vein.lineCapStyle = .round
vein.stroke()

cg.restoreGState()
NSColor.white.withAlphaComponent(0.18).setStroke()
squircle.lineWidth = 6
squircle.stroke()
NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try png.write(to: URL(fileURLWithPath: outputPath))
print("Generated Aguacate icon: \(outputPath)")
