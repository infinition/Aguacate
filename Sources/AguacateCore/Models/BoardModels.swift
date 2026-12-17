import CoreGraphics
import Foundation

public enum CanvasTool: String, CaseIterable, Sendable {
    case select
    case hand
    case pen
    case eraser
    case fillBucket
    case arrow
    case frame
    case shape
    case plainText
    case markdown
    case code
    case webLink
}

public enum InkBrushKind: String, Codable, CaseIterable, Sendable {
    case monoline
    case pencil
    case marker
    case ink
    case airbrush
}

public enum TextAlignmentMode: String, Codable, CaseIterable, Sendable {
    case left
    case center
    case right
}

public enum ArrowLabelPlacement: String, Codable, CaseIterable, Sendable {
    case pill
    case alongPath
    case abovePath
}

public enum CanvasGridStyle: String, Codable, CaseIterable, Sendable {
    case dots
    case lines
    case none
}

public enum BackgroundMode: String, Codable, CaseIterable, Sendable {
    case color
    case image
    case transparent
}

public enum ShapeKind: String, Codable, CaseIterable, Sendable {
    case roundedRect
    case rectangle
    case ellipse
    case diamond
    case pill
}

public enum SketchStyle: String, Codable, CaseIterable, Sendable {
    case clean
    case sketchy
    case rough
}

public enum BoardItemKind: String, Codable, CaseIterable, Sendable {
    case image
    case gif
    case video
    case livePhoto
    case plainText
    case markdown
    case code
    case webLink
    case shape
    case frame
    /// Extensible hook reserved for future SceneKit / USDZ / Sketchfab 3D model integration.
    case model3D
}

public struct CanvasViewport: Codable, Equatable, Sendable {
    public var offsetX: Double
    public var offsetY: Double
    public var zoom: Double

    public init(offsetX: Double = 0, offsetY: Double = 0, zoom: Double = 1.0) {
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.zoom = zoom
    }

    public static let identity = CanvasViewport(offsetX: 0, offsetY: 0, zoom: 1.0)
}

public struct BoardItem: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var kind: BoardItemKind
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var rotationDegrees: Double
    public var zIndex: Int

    public var colorHex: String
    public var strokeColorHex: String
    public var textColorHex: String
    public var opacity: Double
    /// Independent fill opacity for shapes & frames (`0.0` = outline only, `1.0` = solid fill).
    public var fillOpacity: Double
    /// Excalidraw-style stroke rendering mode (`clean`, `sketchy`, `rough`).
    public var sketchStyle: SketchStyle
    /// Multiplier for sketch wobble intensity (`0.2` subtle .. `3.0` exaggerated, default `1.0`).
    public var sketchIntensity: Double
    /// Optional image asset displayed clipped inside a shape or frame background.
    public var backgroundImageFilename: String?

    /// Non-destructive normalized crop rectangle in [0...1] image coordinates.
    public var cropX: Double
    public var cropY: Double
    public var cropWidth: Double
    public var cropHeight: Double
    public var flipHorizontal: Bool
    public var flipVertical: Bool
    public var isGrayscale: Bool

    public var title: String
    public var textContent: String
    public var codeLanguage: String
    public var shapeKind: ShapeKind
    public var fontSize: Double?
    public var strokeWidth: Double?
    public var titleAlignment: TextAlignmentMode
    public var borderStyle: ConnectionLineStyle
    public var dashSpacing: Double

    /// Relative filename inside `<projectDir>/assets/`.
    public var mediaAssetFilename: String?
    /// Paired `.mov` filename for Live Photos.
    public var pairedVideoFilename: String?
    public var mediaFormat: String?

    public var urlString: String?
    public var isWebEmbedActive: Bool

    public var isLocked: Bool
    public var isHidden: Bool
    public var groupID: String?
    public var groupName: String?

    public var frame: CGRect {
        get { CGRect(x: x, y: y, width: width, height: height) }
        set {
            x = newValue.origin.x
            y = newValue.origin.y
            width = max(40, newValue.size.width)
            height = max(32, newValue.size.height)
        }
    }

    public var normalizedCropRect: CGRect {
        get { CGRect(x: cropX, y: cropY, width: cropWidth, height: cropHeight) }
        set {
            let x = min(max(newValue.origin.x, 0.0), 0.95)
            let y = min(max(newValue.origin.y, 0.0), 0.95)
            let w = min(max(newValue.size.width, 0.05), 1.0 - x)
            let h = min(max(newValue.size.height, 0.05), 1.0 - y)
            cropX = x
            cropY = y
            cropWidth = w
            cropHeight = h
        }
    }

    public var isCropped: Bool {
        cropX > 0.001 || cropY > 0.001 || cropWidth < 0.999 || cropHeight < 0.999
    }

    public func gridMetadata(cellSize: Double = 160.0) -> GridCoordinateMetadata {
        GridCoordinateMetadata.from(rect: frame, cellSize: cellSize)
    }

    public init(
        id: String = UUID().uuidString,
        kind: BoardItemKind,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        rotationDegrees: Double = 0,
        zIndex: Int = 0,
        colorHex: String = "#1F2430",
        strokeColorHex: String = "#5B8DEF",
        textColorHex: String = "#F3F5F9",
        opacity: Double = 1.0,
        fillOpacity: Double? = nil,
        sketchStyle: SketchStyle = .clean,
        sketchIntensity: Double = 1.0,
        backgroundImageFilename: String? = nil,
        cropX: Double = 0.0,
        cropY: Double = 0.0,
        cropWidth: Double = 1.0,
        cropHeight: Double = 1.0,
        flipHorizontal: Bool = false,
        flipVertical: Bool = false,
        isGrayscale: Bool = false,
        title: String = "",
        textContent: String = "",
        codeLanguage: String = "swift",
        shapeKind: ShapeKind = .roundedRect,
        fontSize: Double? = nil,
        strokeWidth: Double? = nil,
        titleAlignment: TextAlignmentMode? = nil,
        borderStyle: ConnectionLineStyle = .solid,
        dashSpacing: Double = 8.0,
        mediaAssetFilename: String? = nil,
        pairedVideoFilename: String? = nil,
        mediaFormat: String? = nil,
        urlString: String? = nil,
        isWebEmbedActive: Bool = false,
        isLocked: Bool = false,
        isHidden: Bool = false,
        groupID: String? = nil,
        groupName: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.x = x
        self.y = y
        self.width = max(40, width)
        self.height = max(32, height)
        self.rotationDegrees = rotationDegrees
        self.zIndex = zIndex
        self.colorHex = colorHex
        self.strokeColorHex = strokeColorHex
        self.textColorHex = textColorHex
        self.opacity = min(max(opacity, 0.05), 1.0)
        let defaultFill: Double = (kind == .frame) ? 0.14 : 0.92
        self.fillOpacity = min(max(fillOpacity ?? defaultFill, 0.0), 1.0)
        self.sketchStyle = sketchStyle
        self.sketchIntensity = min(max(sketchIntensity, 0.2), 3.0)
        self.backgroundImageFilename = backgroundImageFilename
        self.cropX = min(max(cropX, 0.0), 0.95)
        self.cropY = min(max(cropY, 0.0), 0.95)
        self.cropWidth = min(max(cropWidth, 0.05), 1.0 - self.cropX)
        self.cropHeight = min(max(cropHeight, 0.05), 1.0 - self.cropY)
        self.flipHorizontal = flipHorizontal
        self.flipVertical = flipVertical
        self.isGrayscale = isGrayscale
        self.title = title
        self.textContent = textContent
        self.codeLanguage = codeLanguage
        self.shapeKind = shapeKind
        self.fontSize = fontSize.map { min(max($0, 8.0), 120.0) }
        self.strokeWidth = strokeWidth.map { min(max($0, 0.5), 24.0) }
        self.titleAlignment = titleAlignment ?? (kind == .shape ? .center : .left)
        self.borderStyle = borderStyle
        self.dashSpacing = min(max(dashSpacing, 3.0), 36.0)
        self.mediaAssetFilename = mediaAssetFilename
        self.pairedVideoFilename = pairedVideoFilename
        self.mediaFormat = mediaFormat
        self.urlString = urlString
        self.isWebEmbedActive = isWebEmbedActive
        self.isLocked = isLocked
        self.isHidden = isHidden
        self.groupID = groupID
        self.groupName = groupName
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, x, y, width, height, rotationDegrees, zIndex
        case colorHex, strokeColorHex, textColorHex, opacity, fillOpacity, sketchStyle, sketchIntensity, backgroundImageFilename
        case cropX, cropY, cropWidth, cropHeight, flipHorizontal, flipVertical, isGrayscale
        case title, textContent, codeLanguage, shapeKind, fontSize, strokeWidth
        case titleAlignment, borderStyle, dashSpacing
        case mediaAssetFilename, pairedVideoFilename, mediaFormat
        case urlString, isWebEmbedActive, isLocked, isHidden, groupID, groupName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(BoardItemKind.self, forKey: .kind)
        x = try c.decode(Double.self, forKey: .x)
        y = try c.decode(Double.self, forKey: .y)
        width = max(40, try c.decode(Double.self, forKey: .width))
        height = max(32, try c.decode(Double.self, forKey: .height))
        rotationDegrees = try c.decodeIfPresent(Double.self, forKey: .rotationDegrees) ?? 0
        zIndex = try c.decodeIfPresent(Int.self, forKey: .zIndex) ?? 0
        colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex) ?? "#1F2430"
        strokeColorHex = try c.decodeIfPresent(String.self, forKey: .strokeColorHex) ?? "#5B8DEF"
        textColorHex = try c.decodeIfPresent(String.self, forKey: .textColorHex) ?? "#F3F5F9"
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 1.0
        fillOpacity = try c.decodeIfPresent(Double.self, forKey: .fillOpacity) ?? (kind == .frame ? 0.14 : 0.92)
        sketchStyle = try c.decodeIfPresent(SketchStyle.self, forKey: .sketchStyle) ?? .clean
        sketchIntensity = min(max(try c.decodeIfPresent(Double.self, forKey: .sketchIntensity) ?? 1.0, 0.2), 3.0)
        backgroundImageFilename = try c.decodeIfPresent(String.self, forKey: .backgroundImageFilename)
        cropX = try c.decodeIfPresent(Double.self, forKey: .cropX) ?? 0.0
        cropY = try c.decodeIfPresent(Double.self, forKey: .cropY) ?? 0.0
        cropWidth = try c.decodeIfPresent(Double.self, forKey: .cropWidth) ?? 1.0
        cropHeight = try c.decodeIfPresent(Double.self, forKey: .cropHeight) ?? 1.0
        flipHorizontal = try c.decodeIfPresent(Bool.self, forKey: .flipHorizontal) ?? false
        flipVertical = try c.decodeIfPresent(Bool.self, forKey: .flipVertical) ?? false
        isGrayscale = try c.decodeIfPresent(Bool.self, forKey: .isGrayscale) ?? false
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        textContent = try c.decodeIfPresent(String.self, forKey: .textContent) ?? ""
        codeLanguage = try c.decodeIfPresent(String.self, forKey: .codeLanguage) ?? "swift"
        shapeKind = try c.decodeIfPresent(ShapeKind.self, forKey: .shapeKind) ?? .roundedRect
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize)
        strokeWidth = try c.decodeIfPresent(Double.self, forKey: .strokeWidth)
        titleAlignment = try c.decodeIfPresent(TextAlignmentMode.self, forKey: .titleAlignment) ?? (kind == .shape ? .center : .left)
        borderStyle = try c.decodeIfPresent(ConnectionLineStyle.self, forKey: .borderStyle) ?? .solid
        dashSpacing = min(max(try c.decodeIfPresent(Double.self, forKey: .dashSpacing) ?? 8.0, 3.0), 36.0)
        mediaAssetFilename = try c.decodeIfPresent(String.self, forKey: .mediaAssetFilename)
        pairedVideoFilename = try c.decodeIfPresent(String.self, forKey: .pairedVideoFilename)
        mediaFormat = try c.decodeIfPresent(String.self, forKey: .mediaFormat)
        urlString = try c.decodeIfPresent(String.self, forKey: .urlString)
        isWebEmbedActive = try c.decodeIfPresent(Bool.self, forKey: .isWebEmbedActive) ?? false
        isLocked = try c.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false
        isHidden = try c.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
        groupID = try c.decodeIfPresent(String.self, forKey: .groupID)
        groupName = try c.decodeIfPresent(String.self, forKey: .groupName)
    }
}

public enum ConnectionLineStyle: String, Codable, CaseIterable, Sendable {
    case solid
    case dashed
}

public enum ConnectionAnchor: String, Codable, CaseIterable, Sendable {
    case auto
    case top
    case topRight
    case right
    case bottomRight
    case bottom
    case bottomLeft
    case left
    case topLeft
}

public enum ConnectionCurveStyle: String, Codable, CaseIterable, Sendable {
    case curved
    case straight
    case elbow
}

public enum ArrowHeadStyle: String, Codable, CaseIterable, Sendable {
    case arrow
    case dot
    case diamond
    case none
}

public struct BoardConnection: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var fromItemID: String?
    public var toItemID: String?
    public var fromStrokeID: String?
    public var toStrokeID: String?
    public var fromStrokeVertexIndex: Int?
    public var toStrokeVertexIndex: Int?
    public var fromAnchor: ConnectionAnchor
    public var toAnchor: ConnectionAnchor
    public var zIndex: Int
    public var startX: Double
    public var startY: Double
    public var endX: Double
    public var endY: Double
    public var colorHex: String
    public var lineWidth: Double
    public var style: ConnectionLineStyle
    public var dashSpacing: Double
    public var curveStyle: ConnectionCurveStyle
    public var sketchStyle: SketchStyle
    public var sketchIntensity: Double
    public var label: String
    public var labelFontSize: Double
    public var labelColorHex: String?
    public var labelPlacement: ArrowLabelPlacement
    public var hasEndArrow: Bool
    public var hasStartArrow: Bool
    public var startHead: ArrowHeadStyle
    public var endHead: ArrowHeadStyle

    public init(
        id: String = UUID().uuidString,
        fromItemID: String? = nil,
        toItemID: String? = nil,
        fromStrokeID: String? = nil,
        toStrokeID: String? = nil,
        fromStrokeVertexIndex: Int? = nil,
        toStrokeVertexIndex: Int? = nil,
        fromAnchor: ConnectionAnchor = .auto,
        toAnchor: ConnectionAnchor = .auto,
        zIndex: Int = 0,
        startX: Double = 0,
        startY: Double = 0,
        endX: Double = 120,
        endY: Double = 0,
        colorHex: String = "#F48FB1",
        lineWidth: Double = 2.5,
        style: ConnectionLineStyle = .solid,
        dashSpacing: Double = 8.0,
        curveStyle: ConnectionCurveStyle = .curved,
        sketchStyle: SketchStyle = .clean,
        sketchIntensity: Double = 1.0,
        label: String = "",
        labelFontSize: Double = 12.0,
        labelColorHex: String? = nil,
        labelPlacement: ArrowLabelPlacement = .alongPath,
        hasEndArrow: Bool = true,
        hasStartArrow: Bool = false,
        startHead: ArrowHeadStyle? = nil,
        endHead: ArrowHeadStyle? = nil
    ) {
        self.id = id
        self.fromItemID = fromItemID
        self.toItemID = toItemID
        self.fromStrokeID = fromStrokeID
        self.toStrokeID = toStrokeID
        self.fromStrokeVertexIndex = fromStrokeVertexIndex
        self.toStrokeVertexIndex = toStrokeVertexIndex
        self.fromAnchor = fromAnchor
        self.toAnchor = toAnchor
        self.zIndex = zIndex
        self.startX = startX
        self.startY = startY
        self.endX = endX
        self.endY = endY
        self.colorHex = colorHex
        self.lineWidth = lineWidth
        self.style = style
        self.dashSpacing = min(max(dashSpacing, 3.0), 36.0)
        self.curveStyle = curveStyle
        self.sketchStyle = sketchStyle
        self.sketchIntensity = min(max(sketchIntensity, 0.2), 3.0)
        self.label = label
        self.labelFontSize = min(max(labelFontSize, 8.0), 64.0)
        self.labelColorHex = labelColorHex
        self.labelPlacement = labelPlacement
        let resolvedStart = startHead ?? (hasStartArrow ? .arrow : .none)
        let resolvedEnd = endHead ?? (hasEndArrow ? .arrow : .none)
        self.startHead = resolvedStart
        self.endHead = resolvedEnd
        self.hasStartArrow = (resolvedStart != .none)
        self.hasEndArrow = (resolvedEnd != .none)
    }

    private enum CodingKeys: String, CodingKey {
        case id, fromItemID, toItemID, fromStrokeID, toStrokeID, fromStrokeVertexIndex, toStrokeVertexIndex, fromAnchor, toAnchor, zIndex
        case startX, startY, endX, endY, colorHex, lineWidth
        case style, dashSpacing, curveStyle, sketchStyle, sketchIntensity, label, labelFontSize, labelColorHex, labelPlacement
        case hasEndArrow, hasStartArrow, startHead, endHead
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        fromItemID = try c.decodeIfPresent(String.self, forKey: .fromItemID)
        toItemID = try c.decodeIfPresent(String.self, forKey: .toItemID)
        fromStrokeID = try c.decodeIfPresent(String.self, forKey: .fromStrokeID)
        toStrokeID = try c.decodeIfPresent(String.self, forKey: .toStrokeID)
        fromStrokeVertexIndex = try c.decodeIfPresent(Int.self, forKey: .fromStrokeVertexIndex)
        toStrokeVertexIndex = try c.decodeIfPresent(Int.self, forKey: .toStrokeVertexIndex)
        fromAnchor = try c.decodeIfPresent(ConnectionAnchor.self, forKey: .fromAnchor) ?? .auto
        toAnchor = try c.decodeIfPresent(ConnectionAnchor.self, forKey: .toAnchor) ?? .auto
        zIndex = try c.decodeIfPresent(Int.self, forKey: .zIndex) ?? 0
        startX = try c.decodeIfPresent(Double.self, forKey: .startX) ?? 0
        startY = try c.decodeIfPresent(Double.self, forKey: .startY) ?? 0
        endX = try c.decodeIfPresent(Double.self, forKey: .endX) ?? 120
        endY = try c.decodeIfPresent(Double.self, forKey: .endY) ?? 0
        colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex) ?? "#F48FB1"
        lineWidth = try c.decodeIfPresent(Double.self, forKey: .lineWidth) ?? 2.5
        style = try c.decodeIfPresent(ConnectionLineStyle.self, forKey: .style) ?? .solid
        dashSpacing = min(max(try c.decodeIfPresent(Double.self, forKey: .dashSpacing) ?? 8.0, 3.0), 36.0)
        curveStyle = try c.decodeIfPresent(ConnectionCurveStyle.self, forKey: .curveStyle) ?? .curved
        sketchStyle = try c.decodeIfPresent(SketchStyle.self, forKey: .sketchStyle) ?? .clean
        sketchIntensity = min(max(try c.decodeIfPresent(Double.self, forKey: .sketchIntensity) ?? 1.0, 0.2), 3.0)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        labelFontSize = min(max(try c.decodeIfPresent(Double.self, forKey: .labelFontSize) ?? 12.0, 8.0), 64.0)
        labelColorHex = try c.decodeIfPresent(String.self, forKey: .labelColorHex)
        labelPlacement = try c.decodeIfPresent(ArrowLabelPlacement.self, forKey: .labelPlacement) ?? .alongPath
        let legacyEnd = try c.decodeIfPresent(Bool.self, forKey: .hasEndArrow) ?? true
        let legacyStart = try c.decodeIfPresent(Bool.self, forKey: .hasStartArrow) ?? false
        endHead = try c.decodeIfPresent(ArrowHeadStyle.self, forKey: .endHead) ?? (legacyEnd ? .arrow : .none)
        startHead = try c.decodeIfPresent(ArrowHeadStyle.self, forKey: .startHead) ?? (legacyStart ? .arrow : .none)
        hasEndArrow = (endHead != .none)
        hasStartArrow = (startHead != .none)
    }
}

public struct InkPoint: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let pressure: Double
    /// Optional stylus tilt altitude in radians (Apple Pencil on iPadOS / tilt tablets on macOS).
    public let altitude: Double?

    public init(x: Double, y: Double, pressure: Double = 0.5, altitude: Double? = nil) {
        self.x = x
        self.y = y
        self.pressure = min(max(pressure, 0.05), 1.0)
        self.altitude = altitude
    }
}

public struct InkStroke: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var points: [InkPoint]
    public var zIndex: Int
    public var colorHex: String
    public var baseWidth: Double
    public var brushKind: InkBrushKind
    public var strokeOpacity: Double
    public var isClosed: Bool
    public var fillColorHex: String?
    public var fillOpacity: Double
    public var sketchStyle: SketchStyle
    public var sketchIntensity: Double
    public var borderStyle: ConnectionLineStyle
    public var dashSpacing: Double
    public var label: String
    public var labelFontSize: Double
    public var labelColorHex: String?

    public init(
        id: String = UUID().uuidString,
        points: [InkPoint],
        zIndex: Int = 0,
        colorHex: String = "#F48FB1",
        baseWidth: Double = 3.5,
        brushKind: InkBrushKind = .monoline,
        strokeOpacity: Double = 1.0,
        isClosed: Bool = false,
        fillColorHex: String? = nil,
        fillOpacity: Double = 0.0,
        sketchStyle: SketchStyle = .clean,
        sketchIntensity: Double = 1.0,
        borderStyle: ConnectionLineStyle = .solid,
        dashSpacing: Double = 8.0,
        label: String = "",
        labelFontSize: Double = 14.0,
        labelColorHex: String? = nil
    ) {
        self.id = id
        self.points = points
        self.zIndex = zIndex
        self.colorHex = colorHex
        self.baseWidth = max(1.0, min(baseWidth, 40.0))
        self.brushKind = brushKind
        self.strokeOpacity = min(max(strokeOpacity, 0.08), 1.0)
        self.isClosed = isClosed
        self.fillColorHex = fillColorHex
        self.fillOpacity = min(max(fillOpacity, 0.0), 1.0)
        self.sketchStyle = sketchStyle
        self.sketchIntensity = min(max(sketchIntensity, 0.2), 3.0)
        self.borderStyle = borderStyle
        self.dashSpacing = min(max(dashSpacing, 3.0), 36.0)
        self.label = label
        self.labelFontSize = min(max(labelFontSize, 8.0), 96.0)
        self.labelColorHex = labelColorHex
    }

    private enum CodingKeys: String, CodingKey {
        case id, points, zIndex, colorHex, baseWidth, brushKind, strokeOpacity, isClosed, fillColorHex, fillOpacity
        case sketchStyle, sketchIntensity, borderStyle, dashSpacing, label, labelFontSize, labelColorHex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        points = try c.decode([InkPoint].self, forKey: .points)
        zIndex = try c.decodeIfPresent(Int.self, forKey: .zIndex) ?? 0
        colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex) ?? "#F48FB1"
        baseWidth = max(1.0, min(try c.decodeIfPresent(Double.self, forKey: .baseWidth) ?? 3.5, 40.0))
        brushKind = try c.decodeIfPresent(InkBrushKind.self, forKey: .brushKind) ?? .monoline
        strokeOpacity = min(max(try c.decodeIfPresent(Double.self, forKey: .strokeOpacity) ?? 1.0, 0.08), 1.0)
        isClosed = try c.decodeIfPresent(Bool.self, forKey: .isClosed) ?? false
        fillColorHex = try c.decodeIfPresent(String.self, forKey: .fillColorHex)
        fillOpacity = min(max(try c.decodeIfPresent(Double.self, forKey: .fillOpacity) ?? 0.0, 0.0), 1.0)
        sketchStyle = try c.decodeIfPresent(SketchStyle.self, forKey: .sketchStyle) ?? .clean
        sketchIntensity = min(max(try c.decodeIfPresent(Double.self, forKey: .sketchIntensity) ?? 1.0, 0.2), 3.0)
        borderStyle = try c.decodeIfPresent(ConnectionLineStyle.self, forKey: .borderStyle) ?? .solid
        dashSpacing = min(max(try c.decodeIfPresent(Double.self, forKey: .dashSpacing) ?? 8.0, 3.0), 36.0)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        labelFontSize = min(max(try c.decodeIfPresent(Double.self, forKey: .labelFontSize) ?? 14.0, 8.0), 96.0)
        labelColorHex = try c.decodeIfPresent(String.self, forKey: .labelColorHex)
    }

    /// True when the closing point duplicates the opening point (closed polygon loop).
    public var hasSharedClosingPoint: Bool {
        guard isClosed, points.count >= 4, let first = points.first, let last = points.last else { return false }
        return hypot(last.x - first.x, last.y - first.y) <= 3.0
    }

    /// Number of unique editable vertices (excluding duplicate closing point on closed polygons).
    public var uniqueVertexCount: Int {
        hasSharedClosingPoint ? (points.count - 1) : points.count
    }

    /// True for geometric lines and polygons (2..12 corners) whose vertices can be individually grabbed and deformed.
    public var isEditablePolygon: Bool {
        let n = uniqueVertexCount
        return n >= 2 && n <= 12
    }
}

public struct BoardProject: Codable, Identifiable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let id: String
    public var schemaVersion: Int
    public var name: String
    public var createdAt: Date
    public var updatedAt: Date
    public var backgroundMode: BackgroundMode
    public var backgroundColorHex: String
    public var backgroundImageFilename: String?
    /// Overall canvas backdrop opacity (`0.0` = fully transparent PureRef style, `1.0` = opaque).
    public var backgroundOpacity: Double
    public var gridStyle: CanvasGridStyle
    public var gridCellSize: Double
    public var isGrayscaleCanvas: Bool
    public var viewport: CanvasViewport
    public var items: [BoardItem]
    public var connections: [BoardConnection]
    public var strokes: [InkStroke]

    public init(
        id: String = UUID().uuidString,
        schemaVersion: Int = BoardProject.currentSchemaVersion,
        name: String = "Untitled Board",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        backgroundMode: BackgroundMode = .color,
        backgroundColorHex: String = "#141720",
        backgroundImageFilename: String? = nil,
        backgroundOpacity: Double = 0.96,
        gridStyle: CanvasGridStyle = .dots,
        gridCellSize: Double = 160.0,
        isGrayscaleCanvas: Bool = false,
        viewport: CanvasViewport = .identity,
        items: [BoardItem] = [],
        connections: [BoardConnection] = [],
        strokes: [InkStroke] = []
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.backgroundMode = backgroundMode
        self.backgroundColorHex = backgroundColorHex
        self.backgroundImageFilename = backgroundImageFilename
        self.backgroundOpacity = min(max(backgroundOpacity, 0.0), 1.0)
        self.gridStyle = gridStyle
        self.gridCellSize = max(32.0, gridCellSize)
        self.isGrayscaleCanvas = isGrayscaleCanvas
        self.viewport = viewport
        self.items = items
        self.connections = connections
        self.strokes = strokes
    }

    private enum CodingKeys: String, CodingKey {
        case id, schemaVersion, name, createdAt, updatedAt, backgroundMode, backgroundColorHex
        case backgroundImageFilename, backgroundOpacity, gridStyle, gridCellSize, isGrayscaleCanvas
        case viewport, items, connections, strokes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Untitled Board"
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        backgroundMode = try c.decodeIfPresent(BackgroundMode.self, forKey: .backgroundMode) ?? .color
        backgroundColorHex = try c.decodeIfPresent(String.self, forKey: .backgroundColorHex) ?? "#141720"
        backgroundImageFilename = try c.decodeIfPresent(String.self, forKey: .backgroundImageFilename)
        backgroundOpacity = try c.decodeIfPresent(Double.self, forKey: .backgroundOpacity) ?? 0.96
        gridStyle = try c.decodeIfPresent(CanvasGridStyle.self, forKey: .gridStyle) ?? .dots
        gridCellSize = max(32.0, try c.decodeIfPresent(Double.self, forKey: .gridCellSize) ?? 160.0)
        isGrayscaleCanvas = try c.decodeIfPresent(Bool.self, forKey: .isGrayscaleCanvas) ?? false
        viewport = try c.decodeIfPresent(CanvasViewport.self, forKey: .viewport) ?? .identity
        items = try c.decodeIfPresent([BoardItem].self, forKey: .items) ?? []
        connections = try c.decodeIfPresent([BoardConnection].self, forKey: .connections) ?? []
        strokes = try c.decodeIfPresent([InkStroke].self, forKey: .strokes) ?? []
    }
}

/// Human- and LLM-friendly spreadsheet-style spatial coordinates for items on the infinite canvas
/// (e.g. cell "C4", col 2, row 3, span "2x1").
public struct GridCoordinateMetadata: Codable, Equatable, Sendable {
    public let cell: String
    public let col: Int
    public let row: Int
    public let colSpan: Int
    public let rowSpan: Int
    public let cellSize: Double

    public var spanLabel: String { "\(colSpan)x\(rowSpan)" }

    public static func from(rect: CGRect, cellSize: Double = 160.0) -> GridCoordinateMetadata {
        let size = max(32.0, cellSize)
        let col = Int(floor(Double(rect.minX) / size))
        let row = Int(floor(Double(rect.minY) / size))
        let colSpan = max(1, Int(ceil(Double(rect.width) / size)))
        let rowSpan = max(1, Int(ceil(Double(rect.height) / size)))
        let cell = "\(columnLabel(for: col))\(row + 1)"
        return GridCoordinateMetadata(cell: cell, col: col, row: row, colSpan: colSpan, rowSpan: rowSpan, cellSize: size)
    }

    public static func columnLabel(for index: Int) -> String {
        if index < 0 {
            return "-\(columnLabel(for: -index - 1))"
        }
        var n = index
        var letters = ""
        repeat {
            let rem = n % 26
            letters = String(UnicodeScalar(65 + rem)!) + letters
            n = (n / 26) - 1
        } while n >= 0
        return letters
    }

    /// Parses a grid cell label such as "A1", "C4", "AA2", or "-B3" into world coordinates.
    public static func parseCell(_ raw: String, cellSize: Double = 160.0) -> CGPoint? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !trimmed.isEmpty else { return nil }
        let size = max(32.0, cellSize)

        var negativeCol = false
        var s = trimmed
        if s.hasPrefix("-") {
            negativeCol = true
            s.removeFirst()
        }

        var letters = ""
        var digits = ""
        for ch in s {
            if ("A"..."Z").contains(ch) && digits.isEmpty {
                letters.append(ch)
            } else if ("0"..."9").contains(ch) || (ch == "-" && digits.isEmpty) {
                digits.append(ch)
            } else {
                return nil
            }
        }
        guard !letters.isEmpty, let row1Based = Int(digits) else { return nil }

        var colValue = 0
        for scalar in letters.unicodeScalars {
            colValue = colValue * 26 + Int(scalar.value - 64)
        }
        let col = negativeCol ? -colValue : (colValue - 1)
        let row = row1Based - 1
        return CGPoint(x: Double(col) * size, y: Double(row) * size)
    }
}

public struct ProjectSummary: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var updatedAt: Date
    public var itemCount: Int

    public init(id: String, name: String, updatedAt: Date, itemCount: Int) {
        self.id = id
        self.name = name
        self.updatedAt = updatedAt
        self.itemCount = itemCount
    }
}

public enum WindowPinMode: String, Codable, CaseIterable, Sendable {
    case normal
    case alwaysOnTop
    case alwaysOnBottom
}

/// Saved window geometry and presentation mode (normal frame, zoomed/maximized, or native full-screen)
/// persisted across app launches.
public struct WindowGeometryState: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var isFullScreen: Bool
    public var isZoomed: Bool

    public init(
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        isFullScreen: Bool = false,
        isZoomed: Bool = false
    ) {
        self.x = x
        self.y = y
        self.width = max(560, width)
        self.height = max(400, height)
        self.isFullScreen = isFullScreen
        self.isZoomed = isZoomed
    }

    public var rect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    /// Validates a saved frame against currently connected screen frames, falling back safely
    /// if an external display was disconnected since last launch.
    public func resolvedRect(forVisibleScreens screens: [CGRect], primaryVisibleFrame: CGRect) -> CGRect {
        let clampedW = min(max(CGFloat(width), 560), max(560, primaryVisibleFrame.width))
        let clampedH = min(max(CGFloat(height), 400), max(400, primaryVisibleFrame.height))
        let candidate = CGRect(x: x, y: y, width: Double(clampedW), height: Double(clampedH))

        for screen in screens {
            let intersection = candidate.intersection(screen)
            if !intersection.isNull && intersection.width >= 120 && intersection.height >= 100 {
                // Keep window titlebar reachable inside the matched display
                let fittedW = min(candidate.width, screen.width)
                let fittedH = min(candidate.height, screen.height)
                let fittedX = min(max(candidate.minX, screen.minX), screen.maxX - fittedW)
                let fittedY = min(max(candidate.minY, screen.minY), screen.maxY - fittedH)
                return CGRect(x: fittedX, y: fittedY, width: fittedW, height: fittedH)
            }
        }

        // Saved monitor is no longer connected: center cleanly on primary display keeping saved size
        let centeredX = primaryVisibleFrame.minX + (primaryVisibleFrame.width - clampedW) / 2.0
        let centeredY = primaryVisibleFrame.minY + (primaryVisibleFrame.height - clampedH) / 2.0
        return CGRect(x: centeredX, y: centeredY, width: clampedW, height: clampedH)
    }
}

public struct AguacatePreferences: Codable, Equatable, Sendable {
    public var activeProjectID: String?
    public var language: AppLanguage
    public var launchAtLogin: Bool
    public var isFloatingPureRefMode: Bool
    public var windowPinMode: WindowPinMode
    public var masterWindowOpacity: Double
    public var isWindowLocked: Bool
    public var dynamicRelayoutOnDrop: Bool
    public var lazyMouseEnabled: Bool
    public var lazyMouseRadius: Double
    public var eraserRadius: Double
    public var procreateTapGesturesEnabled: Bool
    public var activeColorHex: String
    public var activeStrokeWidth: Double
    public var lastWindowState: WindowGeometryState?

    public init(
        activeProjectID: String? = nil,
        language: AppLanguage = .system,
        launchAtLogin: Bool = false,
        isFloatingPureRefMode: Bool = false,
        windowPinMode: WindowPinMode = .normal,
        masterWindowOpacity: Double = 1.0,
        isWindowLocked: Bool = false,
        dynamicRelayoutOnDrop: Bool = true,
        lazyMouseEnabled: Bool = false,
        lazyMouseRadius: Double = 28.0,
        eraserRadius: Double = 18.0,
        procreateTapGesturesEnabled: Bool = true,
        activeColorHex: String = "#F48FB1",
        activeStrokeWidth: Double = 3.5,
        lastWindowState: WindowGeometryState? = nil
    ) {
        self.activeProjectID = activeProjectID
        self.language = language
        self.launchAtLogin = launchAtLogin
        self.isFloatingPureRefMode = isFloatingPureRefMode
        self.windowPinMode = windowPinMode
        self.masterWindowOpacity = min(max(masterWindowOpacity, 0.2), 1.0)
        self.isWindowLocked = isWindowLocked
        self.dynamicRelayoutOnDrop = dynamicRelayoutOnDrop
        self.lazyMouseEnabled = lazyMouseEnabled
        self.lazyMouseRadius = min(max(lazyMouseRadius, 8.0), 90.0)
        self.eraserRadius = min(max(eraserRadius, 6.0), 64.0)
        self.procreateTapGesturesEnabled = procreateTapGesturesEnabled
        self.activeColorHex = activeColorHex
        self.activeStrokeWidth = activeStrokeWidth
        self.lastWindowState = lastWindowState
    }

    private enum CodingKeys: String, CodingKey {
        case activeProjectID, language, launchAtLogin, isFloatingPureRefMode
        case windowPinMode, masterWindowOpacity, isWindowLocked, dynamicRelayoutOnDrop
        case lazyMouseEnabled, lazyMouseRadius, eraserRadius, procreateTapGesturesEnabled
        case activeColorHex, activeStrokeWidth, lastWindowState
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        activeProjectID = try c.decodeIfPresent(String.self, forKey: .activeProjectID)
        language = try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        let floating = try c.decodeIfPresent(Bool.self, forKey: .isFloatingPureRefMode) ?? false
        isFloatingPureRefMode = floating
        windowPinMode = try c.decodeIfPresent(WindowPinMode.self, forKey: .windowPinMode) ?? (floating ? .alwaysOnTop : .normal)
        masterWindowOpacity = min(max(try c.decodeIfPresent(Double.self, forKey: .masterWindowOpacity) ?? 1.0, 0.2), 1.0)
        isWindowLocked = try c.decodeIfPresent(Bool.self, forKey: .isWindowLocked) ?? false
        dynamicRelayoutOnDrop = try c.decodeIfPresent(Bool.self, forKey: .dynamicRelayoutOnDrop) ?? true
        lazyMouseEnabled = try c.decodeIfPresent(Bool.self, forKey: .lazyMouseEnabled) ?? false
        lazyMouseRadius = min(max(try c.decodeIfPresent(Double.self, forKey: .lazyMouseRadius) ?? 28.0, 8.0), 90.0)
        eraserRadius = min(max(try c.decodeIfPresent(Double.self, forKey: .eraserRadius) ?? 18.0, 6.0), 64.0)
        procreateTapGesturesEnabled = try c.decodeIfPresent(Bool.self, forKey: .procreateTapGesturesEnabled) ?? true
        activeColorHex = try c.decodeIfPresent(String.self, forKey: .activeColorHex) ?? "#F48FB1"
        activeStrokeWidth = try c.decodeIfPresent(Double.self, forKey: .activeStrokeWidth) ?? 3.5
        lastWindowState = try c.decodeIfPresent(WindowGeometryState.self, forKey: .lastWindowState)
    }
}
