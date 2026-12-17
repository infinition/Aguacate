import CoreGraphics
import Foundation

public enum BoardAlignment: String, Sendable {
    case left
    case centerH
    case right
    case top
    case centerV
    case bottom
}

public enum BoardDistribution: String, Sendable {
    case horizontal
    case vertical
}

public enum BoardArrangement: String, Sendable {
    case packOptimal
    case horizontal
    case vertical
    case grid
    case byName
    case byOrder
}

public enum BoardNormalization: String, Sendable {
    case sameWidth
    case sameHeight
    case sameArea
}

/// PureRef-inspired alignment, distribution, shelf/optimal packing, normalization,
/// and oriented bounding geometry for rotated board items.
public enum BoardLayoutEngine {
    public static func normalizeAngle(_ degrees: Double) -> Double {
        var a = degrees.truncatingRemainder(dividingBy: 360.0)
        if a > 180.0 { a -= 360.0 }
        if a <= -180.0 { a += 360.0 }
        if abs(a) < 0.0001 { return 0 }
        return a
    }

    public static func rotatePoint(_ point: CGPoint, around center: CGPoint, degrees: Double) -> CGPoint {
        guard abs(degrees) > 0.0001 else { return point }
        let rad = degrees * .pi / 180.0
        let c = cos(rad)
        let s = sin(rad)
        let dx = Double(point.x - center.x)
        let dy = Double(point.y - center.y)
        return CGPoint(
            x: Double(center.x) + dx * c - dy * s,
            y: Double(center.y) + dx * s + dy * c
        )
    }

    /// Transforms a world point into an item's local centered coordinate space (`[-w/2..w/2, -h/2..h/2]`).
    public static func worldToItemLocal(_ worldPoint: CGPoint, item: BoardItem) -> CGPoint {
        let center = CGPoint(x: item.x + item.width / 2.0, y: item.y + item.height / 2.0)
        let unrotated = rotatePoint(worldPoint, around: center, degrees: -item.rotationDegrees)
        return CGPoint(x: unrotated.x - center.x, y: unrotated.y - center.y)
    }

    /// Transforms a point in an item's local centered space back into world coordinates.
    public static func itemLocalToWorld(_ localPoint: CGPoint, item: BoardItem) -> CGPoint {
        let center = CGPoint(x: item.x + item.width / 2.0, y: item.y + item.height / 2.0)
        let shifted = CGPoint(x: center.x + localPoint.x, y: center.y + localPoint.y)
        return rotatePoint(shifted, around: center, degrees: item.rotationDegrees)
    }

    public static func contains(worldPoint: CGPoint, in item: BoardItem) -> Bool {
        let local = worldToItemLocal(worldPoint, item: item)
        return abs(Double(local.x)) <= item.width / 2.0 && abs(Double(local.y)) <= item.height / 2.0
    }

    /// Axis-aligned bounding box in world coordinates accounting for item rotation.
    public static func worldAABB(of item: BoardItem) -> CGRect {
        guard abs(item.rotationDegrees) > 0.0001 else { return item.frame }
        let hw = item.width / 2.0
        let hh = item.height / 2.0
        let corners = [
            itemLocalToWorld(CGPoint(x: -hw, y: -hh), item: item),
            itemLocalToWorld(CGPoint(x: hw, y: -hh), item: item),
            itemLocalToWorld(CGPoint(x: hw, y: hh), item: item),
            itemLocalToWorld(CGPoint(x: -hw, y: hh), item: item)
        ]
        let minX = corners.map(\.x).min() ?? CGFloat(item.x)
        let maxX = corners.map(\.x).max() ?? CGFloat(item.x + item.width)
        let minY = corners.map(\.y).min() ?? CGFloat(item.y)
        let maxY = corners.map(\.y).max() ?? CGFloat(item.y + item.height)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    public static func strokeBounds(_ stroke: InkStroke) -> CGRect? {
        guard let first = stroke.points.first else { return nil }
        var minX = first.x
        var maxX = first.x
        var minY = first.y
        var maxY = first.y
        for p in stroke.points {
            minX = min(minX, p.x)
            maxX = max(maxX, p.x)
            minY = min(minY, p.y)
            maxY = max(maxY, p.y)
        }
        let pad = max(4.0, stroke.baseWidth)
        return CGRect(x: minX - pad, y: minY - pad, width: max(1, maxX - minX) + pad * 2, height: max(1, maxY - minY) + pad * 2)
    }

    public static func segmentIntersectsRect(_ a: CGPoint, _ b: CGPoint, rect: CGRect) -> Bool {
        if rect.contains(a) || rect.contains(b) { return true }
        let segBounds = CGRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: max(0.5, abs(b.x - a.x)),
            height: max(0.5, abs(b.y - a.y))
        )
        guard segBounds.intersects(rect) else { return false }

        let tl = CGPoint(x: rect.minX, y: rect.minY)
        let tr = CGPoint(x: rect.maxX, y: rect.minY)
        let br = CGPoint(x: rect.maxX, y: rect.maxY)
        let bl = CGPoint(x: rect.minX, y: rect.maxY)
        return segmentsIntersect(a, b, tl, tr)
            || segmentsIntersect(a, b, tr, br)
            || segmentsIntersect(a, b, br, bl)
            || segmentsIntersect(a, b, bl, tl)
    }

    private static func segmentsIntersect(_ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, _ p4: CGPoint) -> Bool {
        func ccw(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Double {
            Double((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x))
        }
        let d1 = ccw(p3, p4, p1)
        let d2 = ccw(p3, p4, p2)
        let d3 = ccw(p1, p2, p3)
        let d4 = ccw(p1, p2, p4)
        return ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0))
            && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))
    }

    // MARK: - Align

    public static func align(_ items: [BoardItem], alignment: BoardAlignment) -> [String: CGRect] {
        guard items.count >= 2 else { return [:] }
        let boxes = Dictionary(uniqueKeysWithValues: items.map { ($0.id, worldAABB(of: $0)) })
        guard let minX = boxes.values.map(\.minX).min(),
              let maxX = boxes.values.map(\.maxX).max(),
              let minY = boxes.values.map(\.minY).min(),
              let maxY = boxes.values.map(\.maxY).max() else {
            return [:]
        }
        let centerX = (minX + maxX) / 2.0
        let centerY = (minY + maxY) / 2.0

        var result: [String: CGRect] = [:]
        for item in items {
            guard let box = boxes[item.id] else { continue }
            var dx: CGFloat = 0
            var dy: CGFloat = 0
            switch alignment {
            case .left: dx = minX - box.minX
            case .centerH: dx = centerX - box.midX
            case .right: dx = maxX - box.maxX
            case .top: dy = minY - box.minY
            case .centerV: dy = centerY - box.midY
            case .bottom: dy = maxY - box.maxY
            }
            result[item.id] = item.frame.offsetBy(dx: dx, dy: dy)
        }
        return result
    }

    // MARK: - Distribute

    public static func distribute(_ items: [BoardItem], axis: BoardDistribution) -> [String: CGRect] {
        guard items.count >= 3 else { return [:] }
        let boxes = Dictionary(uniqueKeysWithValues: items.map { ($0.id, worldAABB(of: $0)) })

        switch axis {
        case .horizontal:
            let sorted = items.sorted { (boxes[$0.id]?.midX ?? 0) < (boxes[$1.id]?.midX ?? 0) }
            guard let firstBox = boxes[sorted.first!.id], let lastBox = boxes[sorted.last!.id] else { return [:] }
            let totalWidth = sorted.reduce(CGFloat(0)) { $0 + (boxes[$1.id]?.width ?? 0) }
            let span = lastBox.maxX - firstBox.minX
            let gap = (span - totalWidth) / CGFloat(sorted.count - 1)
            var cursor = firstBox.minX
            var result: [String: CGRect] = [:]
            for item in sorted {
                let box = boxes[item.id] ?? item.frame
                let dx = cursor - box.minX
                result[item.id] = item.frame.offsetBy(dx: dx, dy: 0)
                cursor += box.width + gap
            }
            return result

        case .vertical:
            let sorted = items.sorted { (boxes[$0.id]?.midY ?? 0) < (boxes[$1.id]?.midY ?? 0) }
            guard let firstBox = boxes[sorted.first!.id], let lastBox = boxes[sorted.last!.id] else { return [:] }
            let totalHeight = sorted.reduce(CGFloat(0)) { $0 + (boxes[$1.id]?.height ?? 0) }
            let span = lastBox.maxY - firstBox.minY
            let gap = (span - totalHeight) / CGFloat(sorted.count - 1)
            var cursor = firstBox.minY
            var result: [String: CGRect] = [:]
            for item in sorted {
                let box = boxes[item.id] ?? item.frame
                let dy = cursor - box.minY
                result[item.id] = item.frame.offsetBy(dx: 0, dy: dy)
                cursor += box.height + gap
            }
            return result
        }
    }

    // MARK: - Arrange (PureRef-Style Pack Optimal, Row, Column, Grid, By Name, By Order)

    public static func arrange(_ items: [BoardItem], mode: BoardArrangement, spacing: CGFloat = 18) -> [String: CGRect] {
        guard items.count >= 2 else { return [:] }
        let boxes = Dictionary(uniqueKeysWithValues: items.map { ($0.id, worldAABB(of: $0)) })
        let anchorX = boxes.values.map(\.minX).min() ?? 0
        let anchorY = boxes.values.map(\.minY).min() ?? 0

        switch mode {
        case .horizontal:
            let sorted = items.sorted { (boxes[$0.id]?.minX ?? 0) < (boxes[$1.id]?.minX ?? 0) }
            let avgMidY = boxes.values.map(\.midY).reduce(0, +) / CGFloat(boxes.count)
            var cursorX = anchorX
            var result: [String: CGRect] = [:]
            for item in sorted {
                let box = boxes[item.id] ?? item.frame
                let dx = cursorX - box.minX
                let dy = avgMidY - box.midY
                result[item.id] = item.frame.offsetBy(dx: dx, dy: dy)
                cursorX += box.width + spacing
            }
            return result

        case .vertical:
            let sorted = items.sorted { (boxes[$0.id]?.minY ?? 0) < (boxes[$1.id]?.minY ?? 0) }
            let avgMidX = boxes.values.map(\.midX).reduce(0, +) / CGFloat(boxes.count)
            var cursorY = anchorY
            var result: [String: CGRect] = [:]
            for item in sorted {
                let box = boxes[item.id] ?? item.frame
                let dx = avgMidX - box.midX
                let dy = cursorY - box.minY
                result[item.id] = item.frame.offsetBy(dx: dx, dy: dy)
                cursorY += box.height + spacing
            }
            return result

        case .grid:
            let sorted = items.sorted {
                let a = boxes[$0.id] ?? $0.frame
                let b = boxes[$1.id] ?? $1.frame
                if abs(a.minY - b.minY) > 60 { return a.minY < b.minY }
                return a.minX < b.minX
            }
            return layoutGrid(sorted, boxes: boxes, anchor: CGPoint(x: anchorX, y: anchorY), spacing: spacing)

        case .byName:
            let sorted = items.sorted {
                let lhs = $0.title.isEmpty ? ($0.mediaAssetFilename ?? $0.id) : $0.title
                let rhs = $1.title.isEmpty ? ($1.mediaAssetFilename ?? $1.id) : $1.title
                return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
            }
            return layoutGrid(sorted, boxes: boxes, anchor: CGPoint(x: anchorX, y: anchorY), spacing: spacing)

        case .byOrder:
            let sorted = items.sorted { $0.zIndex < $1.zIndex }
            return layoutGrid(sorted, boxes: boxes, anchor: CGPoint(x: anchorX, y: anchorY), spacing: spacing)

        case .packOptimal:
            return packOptimalShelf(items, boxes: boxes, anchor: CGPoint(x: anchorX, y: anchorY), spacing: spacing)
        }
    }

    private static func layoutGrid(
        _ sorted: [BoardItem],
        boxes: [String: CGRect],
        anchor: CGPoint,
        spacing: CGFloat
    ) -> [String: CGRect] {
        let cols = max(1, Int(ceil(sqrt(Double(sorted.count)))))
        let rows = Int(ceil(Double(sorted.count) / Double(cols)))

        var colWidths = Array(repeating: CGFloat(0), count: cols)
        var rowHeights = Array(repeating: CGFloat(0), count: rows)

        for (index, item) in sorted.enumerated() {
            let r = index / cols
            let c = index % cols
            let box = boxes[item.id] ?? item.frame
            colWidths[c] = max(colWidths[c], box.width)
            rowHeights[r] = max(rowHeights[r], box.height)
        }

        var result: [String: CGRect] = [:]
        var y = anchor.y
        for r in 0..<rows {
            var x = anchor.x
            for c in 0..<cols {
                let idx = r * cols + c
                guard idx < sorted.count else { break }
                let item = sorted[idx]
                let box = boxes[item.id] ?? item.frame
                let targetX = x + (colWidths[c] - box.width) / 2.0
                let targetY = y + (rowHeights[r] - box.height) / 2.0
                result[item.id] = item.frame.offsetBy(dx: targetX - box.minX, dy: targetY - box.minY)
                x += colWidths[c] + spacing
            }
            y += rowHeights[r] + spacing
        }
        return result
    }

    /// PureRef-style optimal shelf packing: sorts by descending height and packs into tight rows
    /// targeting a balanced ~4:3 overall bounding ratio.
    private static func packOptimalShelf(
        _ items: [BoardItem],
        boxes: [String: CGRect],
        anchor: CGPoint,
        spacing: CGFloat
    ) -> [String: CGRect] {
        let sorted = items.sorted {
            let a = boxes[$0.id] ?? $0.frame
            let b = boxes[$1.id] ?? $1.frame
            if abs(a.height - b.height) > 2 { return a.height > b.height }
            return a.width > b.width
        }

        let totalArea = sorted.reduce(CGFloat(0)) { acc, item in
            let b = boxes[item.id] ?? item.frame
            return acc + (b.width + spacing) * (b.height + spacing)
        }
        let maxSingleWidth = sorted.map { (boxes[$0.id] ?? $0.frame).width }.max() ?? 200
        let targetRowWidth = max(maxSingleWidth, sqrt(totalArea * 1.35))

        var result: [String: CGRect] = [:]
        var cursorX = anchor.x
        var cursorY = anchor.y
        var rowHeight: CGFloat = 0

        for item in sorted {
            let box = boxes[item.id] ?? item.frame
            if cursorX > anchor.x && (cursorX - anchor.x + box.width) > targetRowWidth {
                cursorX = anchor.x
                cursorY += rowHeight + spacing
                rowHeight = 0
            }
            let dx = cursorX - box.minX
            let dy = cursorY - box.minY
            result[item.id] = item.frame.offsetBy(dx: dx, dy: dy)
            cursorX += box.width + spacing
            rowHeight = max(rowHeight, box.height)
        }
        return result
    }

    // MARK: - Normalize (PureRef-Style Same Width / Same Height / Same Area)

    public static func normalize(_ items: [BoardItem], mode: BoardNormalization) -> [String: CGRect] {
        guard items.count >= 2 else { return [:] }
        var result: [String: CGRect] = [:]

        switch mode {
        case .sameWidth:
            let avgW = items.map(\.width).reduce(0, +) / Double(items.count)
            for item in items {
                let ratio = item.height / max(item.width, 1)
                let newW = max(60, avgW)
                let newH = max(40, newW * ratio)
                result[item.id] = centeredResize(item.frame, newWidth: newW, newHeight: newH)
            }

        case .sameHeight:
            let avgH = items.map(\.height).reduce(0, +) / Double(items.count)
            for item in items {
                let ratio = item.width / max(item.height, 1)
                let newH = max(48, avgH)
                let newW = max(60, newH * ratio)
                result[item.id] = centeredResize(item.frame, newWidth: newW, newHeight: newH)
            }

        case .sameArea:
            let avgArea = items.map { $0.width * $0.height }.reduce(0, +) / Double(items.count)
            for item in items {
                let ratio = item.width / max(item.height, 1)
                let newH = max(48, sqrt(avgArea / max(ratio, 0.1)))
                let newW = max(60, newH * ratio)
                result[item.id] = centeredResize(item.frame, newWidth: newW, newHeight: newH)
            }
        }
        return result
    }

    private static func centeredResize(_ rect: CGRect, newWidth: Double, newHeight: Double) -> CGRect {
        CGRect(
            x: Double(rect.midX) - newWidth / 2.0,
            y: Double(rect.midY) - newHeight / 2.0,
            width: newWidth,
            height: newHeight
        )
    }

    // MARK: - Smart Multi-Drop Grid Placement & Dynamic Overlap Resolution

    /// Arranges a batch of dropped sizes into a balanced non-overlapping grid centered on `dropCenter`.
    public static func gridFramesForBatch(
        sizes: [CGSize],
        centeredAt dropCenter: CGPoint,
        spacing: CGFloat = 18
    ) -> [CGRect] {
        guard !sizes.isEmpty else { return [] }
        if sizes.count == 1 {
            let s = sizes[0]
            return [CGRect(x: dropCenter.x - s.width / 2.0, y: dropCenter.y - s.height / 2.0, width: s.width, height: s.height)]
        }

        let cols = max(1, Int(ceil(sqrt(Double(sizes.count)))))
        let rows = Int(ceil(Double(sizes.count) / Double(cols)))
        var colWidths = Array(repeating: CGFloat(0), count: cols)
        var rowHeights = Array(repeating: CGFloat(0), count: rows)

        for (i, s) in sizes.enumerated() {
            let r = i / cols
            let c = i % cols
            colWidths[c] = max(colWidths[c], s.width)
            rowHeights[r] = max(rowHeights[r], s.height)
        }

        let totalW = colWidths.reduce(0, +) + spacing * CGFloat(max(0, cols - 1))
        let totalH = rowHeights.reduce(0, +) + spacing * CGFloat(max(0, rows - 1))
        let startX = dropCenter.x - totalW / 2.0
        let startY = dropCenter.y - totalH / 2.0

        var rects: [CGRect] = []
        rects.reserveCapacity(sizes.count)
        var y = startY
        for r in 0..<rows {
            var x = startX
            for c in 0..<cols {
                let idx = r * cols + c
                guard idx < sizes.count else { break }
                let s = sizes[idx]
                let rx = x + (colWidths[c] - s.width) / 2.0
                let ry = y + (rowHeights[r] - s.height) / 2.0
                rects.append(CGRect(x: rx, y: ry, width: s.width, height: s.height))
                x += colWidths[c] + spacing
            }
            y += rowHeights[r] + spacing
        }
        return rects
    }

    /// Dynamically pushes unlocked existing items out of the way of newly dropped items (`fixedIDs`)
    /// so nothing overlaps around the drop zone, while leaving background `.frame` containers intact.
    public static func resolveOverlaps(
        fixedIDs: Set<String>,
        items: [BoardItem],
        spacing: CGFloat = 18,
        maxIterations: Int = 24
    ) -> [String: CGRect] {
        let active = items.filter { !$0.isHidden && $0.kind != .frame }
        guard active.count >= 2, !fixedIDs.isEmpty else { return [:] }

        var frames: [String: CGRect] = Dictionary(uniqueKeysWithValues: active.map { ($0.id, $0.frame) })
        let lockedSet = Set(active.filter { $0.isLocked || fixedIDs.contains($0.id) }.map(\.id))
        let ids = active.map(\.id)
        var movedIDs = Set<String>()

        for _ in 0..<maxIterations {
            var anyOverlap = false
            for i in 0..<ids.count {
                let idA = ids[i]
                guard let rectA = frames[idA] else { continue }
                let padA = rectA.insetBy(dx: -spacing / 2.0, dy: -spacing / 2.0)

                for j in (i + 1)..<ids.count {
                    let idB = ids[j]
                    guard let rectB = frames[idB] else { continue }
                    let padB = rectB.insetBy(dx: -spacing / 2.0, dy: -spacing / 2.0)

                    guard padA.intersects(padB) else { continue }
                    let overlapX = min(padA.maxX, padB.maxX) - max(padA.minX, padB.minX)
                    let overlapY = min(padA.maxY, padB.maxY) - max(padA.minY, padB.minY)
                    guard overlapX > 0.5 && overlapY > 0.5 else { continue }

                    let aPinned = lockedSet.contains(idA)
                    let bPinned = lockedSet.contains(idB)
                    if aPinned && bPinned { continue }

                    anyOverlap = true
                    var pushX: CGFloat = 0
                    var pushY: CGFloat = 0
                    if overlapX <= overlapY {
                        let dir: CGFloat = (rectB.midX >= rectA.midX) ? 1.0 : -1.0
                        pushX = dir * (overlapX + 1.0)
                    } else {
                        let dir: CGFloat = (rectB.midY >= rectA.midY) ? 1.0 : -1.0
                        pushY = dir * (overlapY + 1.0)
                    }

                    if aPinned && !bPinned {
                        frames[idB] = rectB.offsetBy(dx: pushX, dy: pushY)
                        movedIDs.insert(idB)
                    } else if bPinned && !aPinned {
                        frames[idA] = rectA.offsetBy(dx: -pushX, dy: -pushY)
                        movedIDs.insert(idA)
                    } else {
                        frames[idA] = rectA.offsetBy(dx: -pushX * 0.5, dy: -pushY * 0.5)
                        frames[idB] = rectB.offsetBy(dx: pushX * 0.5, dy: pushY * 0.5)
                        movedIDs.insert(idA)
                        movedIDs.insert(idB)
                    }
                }
            }
            if !anyOverlap { break }
        }

        var updates: [String: CGRect] = [:]
        for id in movedIDs {
            if let f = frames[id] {
                updates[id] = f
            }
        }
        return updates
    }

    // MARK: - Smart Side-Edge Snapping & Geometry for Diagram Arrows

    /// Returns 8 snap anchors on an item (4 side midpoints + 4 corners/diagonal contour points, respecting rotation).
    /// Adapts diagonal points to shape geometry: exact corners for rectangles/frames/cards, exact ellipse perimeter
    /// for ellipses/pills, and exact diamond edge midpoints for diamonds.
    public static func edgeAnchors(for item: BoardItem, outwardPadding: Double = 2.0) -> [(anchor: ConnectionAnchor, point: CGPoint, normal: CGPoint)] {
        let hw = item.width / 2.0 + outwardPadding
        let hh = item.height / 2.0 + outwardPadding
        let rad = item.rotationDegrees * .pi / 180.0
        let c = cos(rad)
        let s = sin(rad)
        func rotVec(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: x * c - y * s, y: x * s + y * c)
        }

        let diagScale: Double = {
            guard item.kind == .shape else { return 1.0 }
            switch item.shapeKind {
            case .ellipse: return 0.7071
            case .diamond: return 0.5
            case .pill: return 0.85
            case .rectangle, .roundedRect: return 1.0
            }
        }()
        let dhw = hw * diagScale
        let dhh = hh * diagScale
        let dNorm = 0.70710678

        let defs: [(ConnectionAnchor, CGPoint, CGPoint)] = [
            (.top, CGPoint(x: 0, y: -hh), rotVec(0, -1)),
            (.topRight, CGPoint(x: dhw, y: -dhh), rotVec(dNorm, -dNorm)),
            (.right, CGPoint(x: hw, y: 0), rotVec(1, 0)),
            (.bottomRight, CGPoint(x: dhw, y: dhh), rotVec(dNorm, dNorm)),
            (.bottom, CGPoint(x: 0, y: hh), rotVec(0, 1)),
            (.bottomLeft, CGPoint(x: -dhw, y: dhh), rotVec(-dNorm, dNorm)),
            (.left, CGPoint(x: -hw, y: 0), rotVec(-1, 0)),
            (.topLeft, CGPoint(x: -dhw, y: -dhh), rotVec(-dNorm, -dNorm))
        ]
        return defs.map { anchor, localPt, norm in
            (anchor, itemLocalToWorld(localPt, item: item), norm)
        }
    }

    /// Resolves a specific anchor (or `.auto` closest side facing `towardPoint`) on an item so arrows
    /// always attach cleanly to outer edges and never cut across the center of cards or shapes.
    public static func resolvedAnchor(
        for item: BoardItem,
        anchor: ConnectionAnchor,
        towardPoint: CGPoint
    ) -> (point: CGPoint, normal: CGPoint) {
        let candidates = edgeAnchors(for: item)
        if anchor != .auto, let exact = candidates.first(where: { $0.anchor == anchor }) {
            return (exact.point, exact.normal)
        }
        let best = candidates.min { a, b in
            hypot(a.point.x - towardPoint.x, a.point.y - towardPoint.y)
            < hypot(b.point.x - towardPoint.x, b.point.y - towardPoint.y)
        } ?? candidates[0]
        return (best.point, best.normal)
    }

    /// Finds the nearest cardinal edge anchor on `item` to `worldPoint`.
    public static func nearestAnchor(for item: BoardItem, to worldPoint: CGPoint) -> (anchor: ConnectionAnchor, point: CGPoint, normal: CGPoint) {
        let candidates = edgeAnchors(for: item)
        return candidates.min { a, b in
            hypot(a.point.x - worldPoint.x, a.point.y - worldPoint.y)
            < hypot(b.point.x - worldPoint.x, b.point.y - worldPoint.y)
        } ?? candidates[0]
    }
}

// MARK: - Procreate-Style QuickShape Geometry Recognizer

public enum QuickShapeKind: String, Sendable {
    case line
    case circle
    case ellipse
    case triangle
    case square
    case rectangle
    case polygon
}

public struct QuickShapeResult: Sendable {
    public let kind: QuickShapeKind
    public let points: [InkPoint]
    public let isClosed: Bool
}

/// Converts a hand-drawn ink stroke into a crisp geometric Line, Circle, Ellipse, Triangle,
/// Square, Rectangle, or Polygon when the user holds still at the end of a stroke (Procreate QuickShape).
public enum QuickShapeRecognizer {
    public static func recognize(points: [InkPoint]) -> QuickShapeResult? {
        guard points.count >= 4 else { return nil }
        let avgPressure = points.map(\.pressure).reduce(0, +) / Double(points.count)
        let cgPts = points.map { CGPoint(x: $0.x, y: $0.y) }

        var minX = cgPts[0].x, maxX = cgPts[0].x, minY = cgPts[0].y, maxY = cgPts[0].y
        var totalPathLen: CGFloat = 0
        for i in 0..<cgPts.count {
            minX = min(minX, cgPts[i].x)
            maxX = max(maxX, cgPts[i].x)
            minY = min(minY, cgPts[i].y)
            maxY = max(maxY, cgPts[i].y)
            if i > 0 {
                totalPathLen += hypot(cgPts[i].x - cgPts[i - 1].x, cgPts[i].y - cgPts[i - 1].y)
            }
        }
        let bboxW = maxX - minX
        let bboxH = maxY - minY
        let diag = hypot(bboxW, bboxH)
        guard diag >= 16, totalPathLen >= 20 else { return nil }

        let first = cgPts.first!
        let last = cgPts.last!
        let endToEnd = hypot(last.x - first.x, last.y - first.y)

        // 1. Open Straight Line check
        if endToEnd > diag * 0.72 {
            let maxDev = cgPts.map { pointToSegmentDistance($0, first, last) }.max() ?? 0
            if maxDev <= max(10.0, endToEnd * 0.12) {
                let clean = [
                    InkPoint(x: Double(first.x), y: Double(first.y), pressure: avgPressure),
                    InkPoint(x: Double(last.x), y: Double(last.y), pressure: avgPressure)
                ]
                return QuickShapeResult(kind: .line, points: clean, isClosed: false)
            }
        }

        // 2. Closed Shape Recognition (Circle, Ellipse, Triangle, Square, Rectangle, Polygon)
        let isNearlyClosed = endToEnd <= max(diag * 0.42, totalPathLen * 0.28)
        guard isNearlyClosed, bboxW >= 12, bboxH >= 12 else { return nil }

        let center = CGPoint(x: (minX + maxX) / 2.0, y: (minY + maxY) / 2.0)
        let rx = max(bboxW / 2.0, 6.0)
        let ry = max(bboxH / 2.0, 6.0)

        // Measure ellipse fit error in normalized coordinates: (dx/rx)^2 + (dy/ry)^2 ≈ 1
        var ellipseErrors: [Double] = []
        ellipseErrors.reserveCapacity(cgPts.count)
        for p in cgPts {
            let nx = Double((p.x - center.x) / rx)
            let ny = Double((p.y - center.y) / ry)
            let radNorm = sqrt(nx * nx + ny * ny)
            ellipseErrors.append(abs(radNorm - 1.0))
        }
        let meanEllipseErr = ellipseErrors.reduce(0, +) / Double(ellipseErrors.count)

        // Simplify contour via Ramer-Douglas-Peucker to count clean corners
        var closedLoop = cgPts
        closedLoop.append(first)
        let simplified = rdpSimplify(closedLoop, epsilon: max(8.0, diag * 0.065))
        var vertices = Array(simplified.dropLast())
        vertices = mergeCloseVertices(vertices, minDist: max(12.0, diag * 0.14))

        // Circle / Ellipse wins when contour fits an ellipse very closely and isn't a sharp 3-4 corner polygon
        let aspectRatio = min(rx, ry) / max(rx, ry)
        if meanEllipseErr < 0.135 && (vertices.count >= 5 || meanEllipseErr < 0.095) {
            let isCircle = aspectRatio >= 0.82
            let finalRx = isCircle ? (rx + ry) / 2.0 : rx
            let finalRy = isCircle ? (rx + ry) / 2.0 : ry
            let steps = 56
            var ring: [InkPoint] = []
            ring.reserveCapacity(steps + 1)
            for i in 0...steps {
                let a = Double(i) / Double(steps) * .pi * 2.0
                ring.append(InkPoint(
                    x: Double(center.x) + cos(a) * Double(finalRx),
                    y: Double(center.y) + sin(a) * Double(finalRy),
                    pressure: avgPressure
                ))
            }
            return QuickShapeResult(kind: isCircle ? .circle : .ellipse, points: ring, isClosed: true)
        }

        // Triangle (3 vertices)
        if vertices.count == 3 {
            var poly = vertices.map { InkPoint(x: Double($0.x), y: Double($0.y), pressure: avgPressure) }
            poly.append(poly[0])
            return QuickShapeResult(kind: .triangle, points: poly, isClosed: true)
        }

        // Square / Rectangle / Quad (4 vertices)
        if vertices.count == 4 {
            let isSquareLike = aspectRatio >= 0.84
            let halfW = isSquareLike ? (bboxW + bboxH) / 4.0 : bboxW / 2.0
            let halfH = isSquareLike ? (bboxW + bboxH) / 4.0 : bboxH / 2.0
            // Check whether vertices align cleanly with an axis-aligned box
            let boxCorners = [
                CGPoint(x: center.x - halfW, y: center.y - halfH),
                CGPoint(x: center.x + halfW, y: center.y - halfH),
                CGPoint(x: center.x + halfW, y: center.y + halfH),
                CGPoint(x: center.x - halfW, y: center.y + halfH)
            ]
            let avgCornerOffset = vertices.map { v in
                boxCorners.map { hypot(v.x - $0.x, v.y - $0.y) }.min() ?? diag
            }.reduce(0, +) / 4.0

            let finalCorners: [CGPoint] = (avgCornerOffset <= diag * 0.18) ? boxCorners : vertices
            var poly = finalCorners.map { InkPoint(x: Double($0.x), y: Double($0.y), pressure: avgPressure) }
            poly.append(poly[0])
            return QuickShapeResult(kind: isSquareLike ? .square : .rectangle, points: poly, isClosed: true)
        }

        // 5-8 sided clean Polygon
        if vertices.count >= 5 && vertices.count <= 8 {
            var poly = vertices.map { InkPoint(x: Double($0.x), y: Double($0.y), pressure: avgPressure) }
            poly.append(poly[0])
            return QuickShapeResult(kind: .polygon, points: poly, isClosed: true)
        }

        // Fallback: snap to smooth ellipse if closed but complex
        let steps = 56
        var ring: [InkPoint] = []
        ring.reserveCapacity(steps + 1)
        for i in 0...steps {
            let a = Double(i) / Double(steps) * .pi * 2.0
            ring.append(InkPoint(
                x: Double(center.x) + cos(a) * Double(rx),
                y: Double(center.y) + sin(a) * Double(ry),
                pressure: avgPressure
            ))
        }
        return QuickShapeResult(kind: aspectRatio >= 0.82 ? .circle : .ellipse, points: ring, isClosed: true)
    }

    private static func pointToSegmentDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        guard lenSq > 0.001 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    private static func rdpSimplify(_ pts: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard pts.count > 2 else { return pts }
        var maxDist: CGFloat = 0
        var maxIndex = 0
        let first = pts.first!
        let last = pts.last!
        for i in 1..<(pts.count - 1) {
            let d = pointToSegmentDistance(pts[i], first, last)
            if d > maxDist {
                maxDist = d
                maxIndex = i
            }
        }
        if maxDist > epsilon {
            let left = rdpSimplify(Array(pts[0...maxIndex]), epsilon: epsilon)
            let right = rdpSimplify(Array(pts[maxIndex..<pts.count]), epsilon: epsilon)
            return Array(left.dropLast()) + right
        } else {
            return [first, last]
        }
    }

    private static func mergeCloseVertices(_ verts: [CGPoint], minDist: CGFloat) -> [CGPoint] {
        guard verts.count >= 3 else { return verts }
        var out: [CGPoint] = []
        for v in verts {
            if let prev = out.last, hypot(v.x - prev.x, v.y - prev.y) < minDist {
                continue
            }
            out.append(v)
        }
        if out.count >= 3, let first = out.first, let last = out.last,
           hypot(first.x - last.x, first.y - last.y) < minDist {
            out.removeLast()
        }
        return out
    }
}
