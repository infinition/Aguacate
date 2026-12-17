import CoreGraphics
import Foundation
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

public enum CanvasMath {
    public static let minZoom: Double = 0.08
    public static let maxZoom: Double = 8.0

    public static func clampZoom(_ z: Double) -> Double {
        min(max(z, minZoom), maxZoom)
    }

    public static func worldToView(_ point: CGPoint, viewport: CanvasViewport) -> CGPoint {
        CGPoint(
            x: point.x * viewport.zoom + viewport.offsetX,
            y: point.y * viewport.zoom + viewport.offsetY
        )
    }

    public static func viewToWorld(_ point: CGPoint, viewport: CanvasViewport) -> CGPoint {
        let z = max(viewport.zoom, minZoom)
        return CGPoint(
            x: (point.x - viewport.offsetX) / z,
            y: (point.y - viewport.offsetY) / z
        )
    }

    public static func worldRectToView(_ rect: CGRect, viewport: CanvasViewport) -> CGRect {
        let origin = worldToView(rect.origin, viewport: viewport)
        return CGRect(
            x: origin.x,
            y: origin.y,
            width: rect.width * viewport.zoom,
            height: rect.height * viewport.zoom
        )
    }

    /// Zooms the viewport around `anchorInView` so the world point under the cursor stays fixed.
    public static func zoomedViewport(
        from current: CanvasViewport,
        factor: Double,
        anchorInView: CGPoint
    ) -> CanvasViewport {
        let worldAnchor = viewToWorld(anchorInView, viewport: current)
        let nextZoom = clampZoom(current.zoom * factor)
        let nextOffsetX = anchorInView.x - worldAnchor.x * nextZoom
        let nextOffsetY = anchorInView.y - worldAnchor.y * nextZoom
        return CanvasViewport(offsetX: nextOffsetX, offsetY: nextOffsetY, zoom: nextZoom)
    }

    /// Fits a bounding box in world coordinates cleanly inside `viewSize` with margin.
    public static func fitViewport(
        contentBounds: CGRect,
        viewSize: CGSize,
        padding: CGFloat = 80
    ) -> CanvasViewport {
        guard contentBounds.width > 1, contentBounds.height > 1,
              viewSize.width > padding * 2, viewSize.height > padding * 2 else {
            return CanvasViewport(
                offsetX: Double(viewSize.width / 2.0),
                offsetY: Double(viewSize.height / 2.0),
                zoom: 1.0
            )
        }
        let availW = Double(viewSize.width - padding * 2)
        let availH = Double(viewSize.height - padding * 2)
        let zoom = clampZoom(min(availW / Double(contentBounds.width), availH / Double(contentBounds.height), 1.5))
        let midX = Double(contentBounds.midX)
        let midY = Double(contentBounds.midY)
        return CanvasViewport(
            offsetX: Double(viewSize.width) / 2.0 - midX * zoom,
            offsetY: Double(viewSize.height) / 2.0 - midY * zoom,
            zoom: zoom
        )
    }

    /// Computes clean edge anchor points between two rectangles so diagram arrows connect at borders.
    public static func edgeEndpoints(from rectA: CGRect, to rectB: CGRect) -> (start: CGPoint, end: CGPoint) {
        let centerA = CGPoint(x: rectA.midX, y: rectA.midY)
        let centerB = CGPoint(x: rectB.midX, y: rectB.midY)
        let start = rayBoxIntersection(from: centerA, toward: centerB, box: rectA)
        let end = rayBoxIntersection(from: centerB, toward: centerA, box: rectB)
        return (start, end)
    }

    private static func rayBoxIntersection(from center: CGPoint, toward target: CGPoint, box: CGRect) -> CGPoint {
        let dx = target.x - center.x
        let dy = target.y - center.y
        guard abs(dx) > 0.001 || abs(dy) > 0.001 else { return center }
        let halfW = max(box.width / 2.0, 1.0)
        let halfH = max(box.height / 2.0, 1.0)
        let tx = abs(dx) > 0.001 ? halfW / abs(dx) : .greatestFiniteMagnitude
        let ty = abs(dy) > 0.001 ? halfH / abs(dy) : .greatestFiniteMagnitude
        let t = min(tx, ty)
        return CGPoint(x: center.x + dx * t, y: center.y + dy * t)
    }
}

public enum AguacatePalette {
    public static let swatches: [String] = [
        "#F48FB1", // Aguacate coral pink
        "#FF7A90", // Warm rose
        "#FF9F43", // Amber
        "#FECA57", // Soft gold
        "#48DBFB", // Cyan
        "#5B8DEF", // Cobalt
        "#A29BFE", // Lavender
        "#1DD1A1", // Mint
        "#2ED573", // Emerald
        "#E5E9F0", // Chalk white
        "#2B3140", // Slate card
        "#141720"  // Deep studio dark
    ]

    public static func rgbaComponents(fromHex hex: String) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return (0.12, 0.14, 0.19)
        }
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return (r, g, b)
    }

    public static func cgColor(fromHex hex: String, alpha: CGFloat = 1.0) -> CGColor {
        let c = rgbaComponents(fromHex: hex)
        return CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: alpha)
    }

    #if canImport(AppKit)
    public static func nsColor(fromHex hex: String, alpha: CGFloat = 1.0) -> NSColor {
        let c = rgbaComponents(fromHex: hex)
        return NSColor(calibratedRed: c.r, green: c.g, blue: c.b, alpha: alpha)
    }

    public static func hexString(from color: NSColor) -> String {
        guard let rgb = color.usingColorSpace(.deviceRGB) else { return "#5B8DEF" }
        let r = Int(round(rgb.redComponent * 255.0))
        let g = Int(round(rgb.greenComponent * 255.0))
        let b = Int(round(rgb.blueComponent * 255.0))
        return String(format: "#%02X%02X%02X", min(max(r, 0), 255), min(max(g, 0), 255), min(max(b, 0), 255))
    }
    #elseif canImport(UIKit)
    public static func uiColor(fromHex hex: String, alpha: CGFloat = 1.0) -> UIColor {
        let c = rgbaComponents(fromHex: hex)
        return UIColor(red: c.r, green: c.g, blue: c.b, alpha: alpha)
    }
    #endif
}
