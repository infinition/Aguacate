import CoreGraphics
import Foundation

public enum CanvasTool: String, CaseIterable, Sendable {
    case select
    case hand
    case pen
    case arrow
    case frame
    case shape
    case markdown
    case code
    case webLink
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

public enum BoardItemKind: String, Codable, CaseIterable, Sendable {
    case image
    case gif
    case video
    case livePhoto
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
    public var zIndex: Int

    public var colorHex: String
    public var strokeColorHex: String
    public var textColorHex: String
    public var opacity: Double

    public var title: String
    public var textContent: String
    public var codeLanguage: String
    public var shapeKind: ShapeKind

    /// Relative filename inside `<projectDir>/assets/`.
    public var mediaAssetFilename: String?
    /// Paired `.mov` filename for Live Photos.
    public var pairedVideoFilename: String?
    public var mediaFormat: String?

    public var urlString: String?
    public var isWebEmbedActive: Bool

    public var isLocked: Bool

    public var frame: CGRect {
        get { CGRect(x: x, y: y, width: width, height: height) }
        set {
            x = newValue.origin.x
            y = newValue.origin.y
            width = max(40, newValue.size.width)
            height = max(32, newValue.size.height)
        }
    }

    public init(
        id: String = UUID().uuidString,
        kind: BoardItemKind,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        zIndex: Int = 0,
        colorHex: String = "#1F2430",
        strokeColorHex: String = "#5B8DEF",
        textColorHex: String = "#F3F5F9",
        opacity: Double = 1.0,
        title: String = "",
        textContent: String = "",
        codeLanguage: String = "swift",
        shapeKind: ShapeKind = .roundedRect,
        mediaAssetFilename: String? = nil,
        pairedVideoFilename: String? = nil,
        mediaFormat: String? = nil,
        urlString: String? = nil,
        isWebEmbedActive: Bool = false,
        isLocked: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.x = x
        self.y = y
        self.width = max(40, width)
        self.height = max(32, height)
        self.zIndex = zIndex
        self.colorHex = colorHex
        self.strokeColorHex = strokeColorHex
        self.textColorHex = textColorHex
        self.opacity = min(max(opacity, 0.05), 1.0)
        self.title = title
        self.textContent = textContent
        self.codeLanguage = codeLanguage
        self.shapeKind = shapeKind
        self.mediaAssetFilename = mediaAssetFilename
        self.pairedVideoFilename = pairedVideoFilename
        self.mediaFormat = mediaFormat
        self.urlString = urlString
        self.isWebEmbedActive = isWebEmbedActive
        self.isLocked = isLocked
    }
}

public enum ConnectionLineStyle: String, Codable, CaseIterable, Sendable {
    case solid
    case dashed
}

public struct BoardConnection: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var fromItemID: String?
    public var toItemID: String?
    public var startX: Double
    public var startY: Double
    public var endX: Double
    public var endY: Double
    public var colorHex: String
    public var lineWidth: Double
    public var style: ConnectionLineStyle
    public var label: String
    public var hasEndArrow: Bool
    public var hasStartArrow: Bool

    public init(
        id: String = UUID().uuidString,
        fromItemID: String? = nil,
        toItemID: String? = nil,
        startX: Double = 0,
        startY: Double = 0,
        endX: Double = 120,
        endY: Double = 0,
        colorHex: String = "#F48FB1",
        lineWidth: Double = 2.5,
        style: ConnectionLineStyle = .solid,
        label: String = "",
        hasEndArrow: Bool = true,
        hasStartArrow: Bool = false
    ) {
        self.id = id
        self.fromItemID = fromItemID
        self.toItemID = toItemID
        self.startX = startX
        self.startY = startY
        self.endX = endX
        self.endY = endY
        self.colorHex = colorHex
        self.lineWidth = lineWidth
        self.style = style
        self.label = label
        self.hasEndArrow = hasEndArrow
        self.hasStartArrow = hasStartArrow
    }
}

public struct InkPoint: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let pressure: Double

    public init(x: Double, y: Double, pressure: Double = 0.5) {
        self.x = x
        self.y = y
        self.pressure = min(max(pressure, 0.05), 1.0)
    }
}

public struct InkStroke: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var points: [InkPoint]
    public var colorHex: String
    public var baseWidth: Double

    public init(
        id: String = UUID().uuidString,
        points: [InkPoint],
        colorHex: String = "#F48FB1",
        baseWidth: Double = 3.5
    ) {
        self.id = id
        self.points = points
        self.colorHex = colorHex
        self.baseWidth = max(1.0, min(baseWidth, 24.0))
    }
}

public struct BoardProject: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var createdAt: Date
    public var updatedAt: Date
    public var backgroundMode: BackgroundMode
    public var backgroundColorHex: String
    public var backgroundImageFilename: String?
    /// Overall canvas backdrop opacity (`0.0` = fully transparent PureRef style, `1.0` = opaque).
    public var backgroundOpacity: Double
    public var gridStyle: CanvasGridStyle
    public var viewport: CanvasViewport
    public var items: [BoardItem]
    public var connections: [BoardConnection]
    public var strokes: [InkStroke]

    public init(
        id: String = UUID().uuidString,
        name: String = "Untitled Board",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        backgroundMode: BackgroundMode = .color,
        backgroundColorHex: String = "#141720",
        backgroundImageFilename: String? = nil,
        backgroundOpacity: Double = 0.96,
        gridStyle: CanvasGridStyle = .dots,
        viewport: CanvasViewport = .identity,
        items: [BoardItem] = [],
        connections: [BoardConnection] = [],
        strokes: [InkStroke] = []
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.backgroundMode = backgroundMode
        self.backgroundColorHex = backgroundColorHex
        self.backgroundImageFilename = backgroundImageFilename
        self.backgroundOpacity = min(max(backgroundOpacity, 0.0), 1.0)
        self.gridStyle = gridStyle
        self.viewport = viewport
        self.items = items
        self.connections = connections
        self.strokes = strokes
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

public struct AxolotlPreferences: Codable, Equatable, Sendable {
    public var activeProjectID: String?
    public var language: AppLanguage
    public var launchAtLogin: Bool
    public var isFloatingPureRefMode: Bool
    public var activeColorHex: String
    public var activeStrokeWidth: Double

    public init(
        activeProjectID: String? = nil,
        language: AppLanguage = .system,
        launchAtLogin: Bool = false,
        isFloatingPureRefMode: Bool = false,
        activeColorHex: String = "#F48FB1",
        activeStrokeWidth: Double = 3.5
    ) {
        self.activeProjectID = activeProjectID
        self.language = language
        self.launchAtLogin = launchAtLogin
        self.isFloatingPureRefMode = isFloatingPureRefMode
        self.activeColorHex = activeColorHex
        self.activeStrokeWidth = activeStrokeWidth
    }
}
