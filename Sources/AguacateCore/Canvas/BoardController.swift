import AppKit
import Combine
import Darwin
import Foundation
import ServiceManagement

@MainActor
public final class BoardController: ObservableObject {
    public static let shared = BoardController()

    @Published public var project: BoardProject
    @Published public private(set) var projects: [ProjectSummary] = []
    @Published public var preferences: AguacatePreferences
    @Published public var activeTool: CanvasTool = .select
    @Published public var activeShapeKind: ShapeKind = .roundedRect
    @Published public var activeBrushKind: InkBrushKind = .monoline
    @Published public var activeBrushOpacity: Double = 1.0
    @Published public var activeSketchStyle: SketchStyle = .clean
    @Published public var activeSketchIntensity: Double = 1.0
    @Published public var activeConnectionStyle: ConnectionLineStyle = .solid
    @Published public var activeDashSpacing: Double = 8.0
    @Published public var activeConnectionCurve: ConnectionCurveStyle = .curved
    @Published public var activeConnectionBidirectional: Bool = false
    @Published public var activeStartHead: ArrowHeadStyle = .none
    @Published public var activeEndHead: ArrowHeadStyle = .arrow
    @Published public var activeArrowLabelPlacement: ArrowLabelPlacement = .alongPath
    @Published public var activeArrowLabelFontSize: Double = 12.0
    @Published public var activeArrowLabelColorHex: String = "#F3F5F9"
    @Published public var activeTitleAlignment: TextAlignmentMode = .left
    @Published public var activeBorderStyle: ConnectionLineStyle = .solid

    public var shouldShowContextualBar: Bool {
        hasSelection || (activeTool != .select && activeTool != .hand)
    }
    @Published public var selectedItemIDs: Set<String> = []
    @Published public var selectedConnectionIDs: Set<String> = []
    @Published public var selectedStrokeIDs: Set<String> = []
    @Published public var isFullScreenSpace: Bool = false
    @Published public var isReadingMode: Bool = false
    @Published public var isLayersPanelOpen: Bool = false
    @Published public var isBackpackOpen: Bool = false
    @Published public var isCommandPaletteOpen: Bool = false
    @Published public var editingTargetItemID: String?
    @Published public var editingTargetConnectionID: String?
    @Published public var editingTargetStrokeID: String?
    @Published public var dismissPopoversToken: Int = 0
    @Published public var isClickThrough: Bool = false
    @Published public var isNavigatingCanvas: Bool = false
    @Published public private(set) var plugins: [LoadedAguacatePlugin] = []
    @Published public private(set) var backpackAssets: [BackpackAsset] = []
    @Published public private(set) var storageLocationLabel: String = "Local"
    @Published public var statusMessage: String?

    public var hasSelection: Bool {
        !selectedItemIDs.isEmpty || !selectedConnectionIDs.isEmpty || !selectedStrokeIDs.isEmpty
    }

    public private(set) var store: ProjectStore
    public let pluginManager: PluginManager
    public let backpackStore: BackpackStore
    public var onCanvasNeedsRedraw: (() -> Void)?
    public var onWindowStyleChanged: (() -> Void)?
    public var onHUDVisibilityChanged: (() -> Void)?
    public var onCanvasClicked: (() -> Void)?
    public var onToggleFullScreenRequested: (() -> Void)?
    public var onRequestFitAll: (() -> Void)?
    public var onRequestFitSelection: (() -> Void)?
    public var onRequestBeginCrop: (() -> Void)?
    public var onRequestBeginInlineTextEdit: (() -> Void)?
    public var onRequestFocusWindow: (() -> Void)?
    public var onRequestCenterWorldPoint: (() -> CGPoint)?

    private let isDemoMode: Bool
    private var undoStack: [BoardProject] = []
    private var redoStack: [BoardProject] = []
    private var saveWorkItem: DispatchWorkItem?
    private var navFadeWorkItem: DispatchWorkItem?
    private var statusClearWorkItem: DispatchWorkItem?
    private var mcpObserver: NSObjectProtocol?

    public init(
        store: ProjectStore = ProjectStore(),
        pluginManager: PluginManager = PluginManager(),
        backpackStore: BackpackStore = BackpackStore(),
        isDemoMode: Bool = false
    ) {
        self.store = store
        self.pluginManager = pluginManager
        self.backpackStore = backpackStore
        self.isDemoMode = isDemoMode

        let prefs = isDemoMode ? AguacatePreferences() : store.loadPreferences()
        self.preferences = prefs
        if !isDemoMode {
            L10n.shared.setLanguage(prefs.language)
        }

        if isDemoMode {
            self.project = BoardProject(name: "Moodboard")
            self.projects = [ProjectSummary(id: self.project.id, name: self.project.name, updatedAt: Date(), itemCount: 0)]
        } else {
            let existing = store.listProjects()
            if let activeID = prefs.activeProjectID, let loaded = store.loadProject(id: activeID) {
                self.project = loaded
                self.projects = existing
            } else if let first = existing.first, let loaded = store.loadProject(id: first.id) {
                self.project = loaded
                self.projects = existing
            } else {
                let starter = store.createProject(name: L10n.shared.t("project.default_name"))
                self.project = starter
                self.projects = store.listProjects()
            }
            self.preferences.activeProjectID = self.project.id
            store.savePreferences(self.preferences)
            installMCPSyncObserver()
            syncLaunchAtLoginFromSystem()
            self.plugins = pluginManager.discoverPlugins()
            self.backpackAssets = backpackStore.loadAssets()
            self.storageLocationLabel = Self.describeStorageLocation(store.rootDirectory)
        }
    }

    public static func describeStorageLocation(_ url: URL) -> String {
        let std = url.standardizedFileURL.path
        if std == ProjectStore.defaultRootDirectory().standardizedFileURL.path {
            return L10n.shared.t("storage.local")
        }
        if std.contains("com~apple~CloudDocs") {
            return "iCloud Drive"
        }
        if std.localizedCaseInsensitiveContains("GoogleDrive") || std.localizedCaseInsensitiveContains("Google Drive") {
            return "Google Drive"
        }
        if std.localizedCaseInsensitiveContains("Dropbox") {
            return "Dropbox"
        }
        return url.lastPathComponent
    }

    /// Switches the project storage directory (Local, iCloud Drive, Google Drive, or custom folder),
    /// optionally migrating existing projects so nothing is lost.
    public func switchStorageDirectory(to url: URL?, migrateExisting: Bool = true) {
        guard !isDemoMode else { return }
        flushPendingSave()
        let targetRoot = url ?? ProjectStore.defaultRootDirectory()
        if targetRoot.standardizedFileURL.path == store.rootDirectory.standardizedFileURL.path {
            return
        }
        if migrateExisting {
            store.migrateProjects(to: targetRoot)
        }
        ProjectStore.setConfiguredRootDirectory(url)
        let newStore = ProjectStore(rootDirectory: targetRoot)
        self.store = newStore
        self.storageLocationLabel = Self.describeStorageLocation(targetRoot)

        undoStack.removeAll()
        redoStack.removeAll()
        selectedItemIDs.removeAll()
        selectedConnectionIDs.removeAll()
        selectedStrokeIDs.removeAll()

        let existing = newStore.listProjects()
        if let activeID = preferences.activeProjectID, let loaded = newStore.loadProject(id: activeID) {
            self.project = loaded
            self.projects = existing
        } else if let first = existing.first, let loaded = newStore.loadProject(id: first.id) {
            self.project = loaded
            self.projects = existing
        } else {
            let starter = newStore.createProject(name: L10n.shared.t("project.default_name"))
            self.project = starter
            self.projects = newStore.listProjects()
        }
        preferences.activeProjectID = self.project.id
        newStore.savePreferences(preferences)
        onWindowStyleChanged?()
        onCanvasNeedsRedraw?()
        showTemporaryStatus(L10n.shared.t("storage.switched", ["location": storageLocationLabel]))
    }

    public func openCurrentStorageFolder() {
        NSWorkspace.shared.open(store.rootDirectory)
    }

    // MARK: - Selection Inspector Controls (Text Size, Stroke Width, Animated Z-Order Slider, Shape Kind)

    public var selectionSupportsTextSize: Bool {
        project.items.contains { item in
            selectedItemIDs.contains(item.id)
            && (item.kind == .plainText || item.kind == .markdown || item.kind == .code || item.kind == .shape || item.kind == .frame)
        }
    }

    public var selectionCurrentFontSize: Double {
        for item in project.items where selectedItemIDs.contains(item.id) {
            if let fs = item.fontSize { return fs }
            switch item.kind {
            case .plainText: return 16.0
            case .code: return 11.0
            case .markdown: return 11.5
            case .shape, .frame: return 13.0
            default: continue
            }
        }
        return 14.0
    }

    public func setSelectionFontSize(_ size: Double, recordUndo: Bool = true) {
        let clamped = min(max(size, 8.0), 120.0)
        guard selectionSupportsTextSize || !selectedStrokeIDs.isEmpty else { return }
        if recordUndo { pushUndoSnapshot() }
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            let k = project.items[idx].kind
            if k == .plainText || k == .markdown || k == .code || k == .shape || k == .frame {
                project.items[idx].fontSize = clamped
            }
        }
        for idx in project.strokes.indices where selectedStrokeIDs.contains(project.strokes[idx].id) {
            project.strokes[idx].labelFontSize = clamped
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public static func supportsBorderAndFill(_ kind: BoardItemKind) -> Bool {
        switch kind {
        case .shape, .frame, .markdown, .code, .webLink, .model3D:
            return true
        case .image, .gif, .video, .livePhoto, .plainText:
            return false
        }
    }

    public var selectionSupportsStrokeWidth: Bool {
        if !selectedConnectionIDs.isEmpty || !selectedStrokeIDs.isEmpty { return true }
        return project.items.contains { item in
            selectedItemIDs.contains(item.id) && Self.supportsBorderAndFill(item.kind)
        }
    }

    public var selectionCurrentStrokeWidth: Double {
        if let cid = selectedConnectionIDs.first,
           let c = project.connections.first(where: { $0.id == cid }) {
            return c.lineWidth
        }
        if let sid = selectedStrokeIDs.first,
           let s = project.strokes.first(where: { $0.id == sid }) {
            return s.baseWidth
        }
        for item in project.items where selectedItemIDs.contains(item.id) {
            if let sw = item.strokeWidth { return sw }
            if Self.supportsBorderAndFill(item.kind) { return 1.8 }
        }
        return activeStrokeWidth
    }

    public func setSelectionStrokeWidth(_ width: Double, recordUndo: Bool = true) {
        let clamped = min(max(width, 0.5), 24.0)
        guard selectionSupportsStrokeWidth else { return }
        if recordUndo { pushUndoSnapshot() }
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            if Self.supportsBorderAndFill(project.items[idx].kind) {
                project.items[idx].strokeWidth = clamped
            }
        }
        for idx in project.connections.indices where selectedConnectionIDs.contains(project.connections[idx].id) {
            project.connections[idx].lineWidth = clamped
        }
        for idx in project.strokes.indices where selectedStrokeIDs.contains(project.strokes[idx].id) {
            project.strokes[idx].baseWidth = clamped
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func setSelectionShapeKind(_ kind: ShapeKind) {
        activeShapeKind = kind
        let hasShape = project.items.contains { selectedItemIDs.contains($0.id) && $0.kind == .shape && !$0.isLocked }
        guard hasShape else { return }
        pushUndoSnapshot()
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && project.items[idx].kind == .shape && !project.items[idx].isLocked {
            project.items[idx].shapeKind = kind
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func setSelectionConnectionStyle(_ style: ConnectionLineStyle, bidirectional: Bool? = nil) {
        activeConnectionStyle = style
        activeBorderStyle = style
        if let bidirectional {
            activeConnectionBidirectional = bidirectional
            activeStartHead = bidirectional ? .arrow : .none
        }
        guard !selectedConnectionIDs.isEmpty || !selectedItemIDs.isEmpty || !selectedStrokeIDs.isEmpty else { return }
        pushUndoSnapshot()
        for idx in project.connections.indices where selectedConnectionIDs.contains(project.connections[idx].id) {
            project.connections[idx].style = style
            if let bidirectional {
                project.connections[idx].startHead = bidirectional ? .arrow : .none
                project.connections[idx].hasStartArrow = bidirectional
            }
        }
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            if Self.supportsBorderAndFill(project.items[idx].kind) {
                project.items[idx].borderStyle = style
            }
        }
        for idx in project.strokes.indices where selectedStrokeIDs.contains(project.strokes[idx].id) {
            project.strokes[idx].borderStyle = style
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func setSelectionDashSpacing(_ spacing: Double, recordUndo: Bool = false) {
        let clamped = min(max(spacing, 3.0), 36.0)
        activeDashSpacing = clamped
        guard !selectedConnectionIDs.isEmpty || !selectedItemIDs.isEmpty || !selectedStrokeIDs.isEmpty else { return }
        if recordUndo { pushUndoSnapshot() }
        for idx in project.connections.indices where selectedConnectionIDs.contains(project.connections[idx].id) {
            project.connections[idx].dashSpacing = clamped
        }
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            if Self.supportsBorderAndFill(project.items[idx].kind) {
                project.items[idx].dashSpacing = clamped
            }
        }
        for idx in project.strokes.indices where selectedStrokeIDs.contains(project.strokes[idx].id) {
            project.strokes[idx].dashSpacing = clamped
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public var selectionCurrentDashSpacing: Double {
        if let conn = primarySelectedConnection { return conn.dashSpacing }
        if let stroke = primarySelectedStroke { return stroke.dashSpacing }
        if let item = primarySelectedShapeOrFrame { return item.dashSpacing }
        return activeDashSpacing
    }

    public func setSelectionArrowLabelPlacement(_ placement: ArrowLabelPlacement) {
        activeArrowLabelPlacement = placement
        guard !selectedConnectionIDs.isEmpty else { return }
        pushUndoSnapshot()
        for idx in project.connections.indices where selectedConnectionIDs.contains(project.connections[idx].id) {
            project.connections[idx].labelPlacement = placement
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func setSelectionArrowLabelFontSize(_ size: Double, recordUndo: Bool = false) {
        let clamped = min(max(size, 8.0), 64.0)
        activeArrowLabelFontSize = clamped
        guard !selectedConnectionIDs.isEmpty else { return }
        if recordUndo { pushUndoSnapshot() }
        for idx in project.connections.indices where selectedConnectionIDs.contains(project.connections[idx].id) {
            project.connections[idx].labelFontSize = clamped
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func setSelectionArrowLabelColor(_ hex: String) {
        activeArrowLabelColorHex = hex
        guard !selectedConnectionIDs.isEmpty else { return }
        pushUndoSnapshot()
        for idx in project.connections.indices where selectedConnectionIDs.contains(project.connections[idx].id) {
            project.connections[idx].labelColorHex = hex
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func setSelectionTextColor(_ hex: String) {
        guard !selectedItemIDs.isEmpty || !selectedStrokeIDs.isEmpty else { return }
        pushUndoSnapshot()
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            project.items[idx].textColorHex = hex
        }
        for idx in project.strokes.indices where selectedStrokeIDs.contains(project.strokes[idx].id) {
            project.strokes[idx].labelColorHex = hex
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public var primarySelectedStroke: InkStroke? {
        guard let sid = selectedStrokeIDs.first else { return nil }
        return project.strokes.first(where: { $0.id == sid })
    }

    public func setSelectedStrokeFill(colorHex: String?, opacity: Double? = nil, recordUndo: Bool = true) {
        guard !selectedStrokeIDs.isEmpty else { return }
        if recordUndo { pushUndoSnapshot() }
        for idx in project.strokes.indices where selectedStrokeIDs.contains(project.strokes[idx].id) {
            if let colorHex {
                project.strokes[idx].isClosed = true
                project.strokes[idx].fillColorHex = colorHex
                if let opacity {
                    project.strokes[idx].fillOpacity = min(max(opacity, 0.0), 1.0)
                } else if project.strokes[idx].fillOpacity < 0.05 {
                    project.strokes[idx].fillOpacity = 0.45
                }
            } else {
                project.strokes[idx].fillColorHex = nil
                project.strokes[idx].fillOpacity = 0.0
            }
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func setSelectedStrokeFillOpacity(_ opacity: Double, recordUndo: Bool = false) {
        let clamped = min(max(opacity, 0.0), 1.0)
        guard !selectedStrokeIDs.isEmpty else { return }
        if recordUndo { pushUndoSnapshot() }
        for idx in project.strokes.indices where selectedStrokeIDs.contains(project.strokes[idx].id) {
            project.strokes[idx].isClosed = true
            if project.strokes[idx].fillColorHex == nil {
                project.strokes[idx].fillColorHex = project.strokes[idx].colorHex
            }
            project.strokes[idx].fillOpacity = clamped
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func setSelectionTitleAlignment(_ align: TextAlignmentMode) {
        activeTitleAlignment = align
        guard !selectedItemIDs.isEmpty else { return }
        pushUndoSnapshot()
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            project.items[idx].titleAlignment = align
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public var selectionCurrentTitleAlignment: TextAlignmentMode {
        if let item = project.items.first(where: { selectedItemIDs.contains($0.id) }) {
            return item.titleAlignment
        }
        return activeTitleAlignment
    }

    // MARK: - Pen / Eraser / Lazy Mouse / Procreate Gesture Preferences

    public func setLazyMouseEnabled(_ enabled: Bool) {
        preferences.lazyMouseEnabled = enabled
        if !isDemoMode { store.savePreferences(preferences) }
    }

    public func setLazyMouseRadius(_ radius: Double) {
        preferences.lazyMouseRadius = min(max(radius, 8.0), 90.0)
        if !isDemoMode { store.savePreferences(preferences) }
    }

    public func setEraserRadius(_ radius: Double) {
        preferences.eraserRadius = min(max(radius, 6.0), 64.0)
        if !isDemoMode { store.savePreferences(preferences) }
    }

    public func toggleProcreateTapGestures() {
        preferences.procreateTapGesturesEnabled.toggle()
        if !isDemoMode { store.savePreferences(preferences) }
    }

    public func selectBrushPreset(_ brush: InkBrushKind) {
        activeBrushKind = brush
        switch brush {
        case .monoline:
            activeBrushOpacity = 1.0
            activeStrokeWidth = max(2.0, min(activeStrokeWidth, 8.0))
        case .pencil:
            activeBrushOpacity = 0.78
            activeStrokeWidth = 2.5
        case .marker:
            activeBrushOpacity = 0.52
            activeStrokeWidth = 14.0
        case .ink:
            activeBrushOpacity = 1.0
            activeStrokeWidth = 5.5
        case .airbrush:
            activeBrushOpacity = 0.35
            activeStrokeWidth = 22.0
        }
        if activeTool != .pen {
            activeTool = .pen
        }
    }

    public func fillStrokeWithBucket(id: String) {
        guard let idx = project.strokes.firstIndex(where: { $0.id == id }) else { return }
        pushUndoSnapshot()
        project.strokes[idx].isClosed = true
        project.strokes[idx].fillColorHex = activeColorHex
        project.strokes[idx].fillOpacity = max(0.15, activeBrushOpacity)
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func fillItemWithBucket(id: String) {
        guard let idx = project.items.firstIndex(where: { $0.id == id }), !project.items[idx].isLocked else { return }
        pushUndoSnapshot()
        switch project.items[idx].kind {
        case .shape, .frame:
            project.items[idx].colorHex = activeColorHex
            project.items[idx].fillOpacity = max(0.15, activeBrushOpacity)
        case .plainText:
            project.items[idx].textColorHex = activeColorHex
        default:
            project.items[idx].strokeColorHex = activeColorHex
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func fillConnectionWithBucket(id: String) {
        guard let idx = project.connections.firstIndex(where: { $0.id == id }) else { return }
        pushUndoSnapshot()
        project.connections[idx].colorHex = activeColorHex
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    /// Erases any ink stroke points within `worldRadius` of `worldPoint`, cleanly splitting
    /// remaining segments into separate strokes so partial erasing feels like Procreate.
    @discardableResult
    public func eraseStrokes(atWorldPoint worldPoint: CGPoint, worldRadius: CGFloat, recordUndo: Bool) -> Bool {
        var didModify = false
        var nextStrokes: [InkStroke] = []
        nextStrokes.reserveCapacity(project.strokes.count)

        for stroke in project.strokes {
            let hitR = worldRadius + CGFloat(stroke.baseWidth) * 0.5
            var currentRun: [InkPoint] = []
            var touchedThisStroke = false

            for pt in stroke.points {
                let d = hypot(CGFloat(pt.x) - worldPoint.x, CGFloat(pt.y) - worldPoint.y)
                if d <= hitR {
                    touchedThisStroke = true
                    if currentRun.count >= 2 {
                        nextStrokes.append(InkStroke(
                            points: currentRun,
                            colorHex: stroke.colorHex,
                            baseWidth: stroke.baseWidth,
                            brushKind: stroke.brushKind,
                            strokeOpacity: stroke.strokeOpacity
                        ))
                    }
                    currentRun.removeAll(keepingCapacity: true)
                } else {
                    currentRun.append(pt)
                }
            }
            if !touchedThisStroke {
                nextStrokes.append(stroke)
            } else {
                didModify = true
                if currentRun.count >= 2 {
                    nextStrokes.append(InkStroke(
                        points: currentRun,
                        colorHex: stroke.colorHex,
                        baseWidth: stroke.baseWidth,
                        brushKind: stroke.brushKind,
                        strokeOpacity: stroke.strokeOpacity
                    ))
                }
            }
        }

        if didModify {
            if recordUndo { pushUndoSnapshot() }
            project.strokes = nextStrokes
            selectedStrokeIDs = selectedStrokeIDs.filter { id in project.strokes.contains(where: { $0.id == id }) }
            onCanvasNeedsRedraw?()
        }
        return didModify
    }

    public func setSelectionConnectionCurve(_ curve: ConnectionCurveStyle) {
        activeConnectionCurve = curve
        guard !selectedConnectionIDs.isEmpty else { return }
        pushUndoSnapshot()
        for idx in project.connections.indices where selectedConnectionIDs.contains(project.connections[idx].id) {
            project.connections[idx].curveStyle = curve
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func setSelectionConnectionHeads(start: ArrowHeadStyle? = nil, end: ArrowHeadStyle? = nil) {
        if let start { activeStartHead = start; activeConnectionBidirectional = (start != .none) }
        if let end { activeEndHead = end }
        guard !selectedConnectionIDs.isEmpty else { return }
        pushUndoSnapshot()
        for idx in project.connections.indices where selectedConnectionIDs.contains(project.connections[idx].id) {
            if let start {
                project.connections[idx].startHead = start
                project.connections[idx].hasStartArrow = (start != .none)
            }
            if let end {
                project.connections[idx].endHead = end
                project.connections[idx].hasEndArrow = (end != .none)
            }
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func reverseSelectionConnections() {
        guard !selectedConnectionIDs.isEmpty else { return }
        pushUndoSnapshot()
        for idx in project.connections.indices where selectedConnectionIDs.contains(project.connections[idx].id) {
            let c = project.connections[idx]
            project.connections[idx].fromItemID = c.toItemID
            project.connections[idx].toItemID = c.fromItemID
            project.connections[idx].fromStrokeID = c.toStrokeID
            project.connections[idx].toStrokeID = c.fromStrokeID
            project.connections[idx].fromStrokeVertexIndex = c.toStrokeVertexIndex
            project.connections[idx].toStrokeVertexIndex = c.fromStrokeVertexIndex
            project.connections[idx].fromAnchor = c.toAnchor
            project.connections[idx].toAnchor = c.fromAnchor
            project.connections[idx].startX = c.endX
            project.connections[idx].startY = c.endY
            project.connections[idx].endX = c.startX
            project.connections[idx].endY = c.startY
            project.connections[idx].startHead = c.endHead
            project.connections[idx].endHead = c.startHead
            project.connections[idx].hasStartArrow = (c.endHead != .none)
            project.connections[idx].hasEndArrow = (c.startHead != .none)
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public var primarySelectedConnection: BoardConnection? {
        guard let cid = selectedConnectionIDs.first else { return nil }
        return project.connections.first(where: { $0.id == cid })
    }

    public var primarySelectedShapeOrFrame: BoardItem? {
        project.items.first { selectedItemIDs.contains($0.id) && Self.supportsBorderAndFill($0.kind) }
    }

    public var selectionCurrentSketchStyle: SketchStyle {
        if let conn = primarySelectedConnection { return conn.sketchStyle }
        if let stroke = primarySelectedStroke { return stroke.sketchStyle }
        if let item = project.items.first(where: { selectedItemIDs.contains($0.id) }) {
            return item.sketchStyle
        }
        return activeSketchStyle
    }

    public var selectionCurrentSketchIntensity: Double {
        if let conn = primarySelectedConnection { return conn.sketchIntensity }
        if let stroke = primarySelectedStroke { return stroke.sketchIntensity }
        if let item = project.items.first(where: { selectedItemIDs.contains($0.id) }) {
            return item.sketchIntensity
        }
        return activeSketchIntensity
    }

    public func setSelectionSketchStyle(_ style: SketchStyle) {
        activeSketchStyle = style
        guard hasSelection else { return }
        pushUndoSnapshot()
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            project.items[idx].sketchStyle = style
        }
        for idx in project.connections.indices where selectedConnectionIDs.contains(project.connections[idx].id) {
            project.connections[idx].sketchStyle = style
        }
        for idx in project.strokes.indices where selectedStrokeIDs.contains(project.strokes[idx].id) {
            project.strokes[idx].sketchStyle = style
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func setSelectionSketchIntensity(_ intensity: Double, recordUndo: Bool = false) {
        let clamped = min(max(intensity, 0.2), 3.0)
        activeSketchIntensity = clamped
        guard hasSelection else { return }
        if recordUndo { pushUndoSnapshot() }
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            project.items[idx].sketchIntensity = clamped
        }
        for idx in project.connections.indices where selectedConnectionIDs.contains(project.connections[idx].id) {
            project.connections[idx].sketchIntensity = clamped
        }
        for idx in project.strokes.indices where selectedStrokeIDs.contains(project.strokes[idx].id) {
            project.strokes[idx].sketchIntensity = clamped
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func setSelectionFillColor(_ hex: String) {
        guard !selectedItemIDs.isEmpty else { return }
        pushUndoSnapshot()
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            project.items[idx].colorHex = hex
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func setSelectionStrokeColor(_ hex: String) {
        guard hasSelection else { return }
        pushUndoSnapshot()
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            project.items[idx].strokeColorHex = hex
        }
        for idx in project.connections.indices where selectedConnectionIDs.contains(project.connections[idx].id) {
            project.connections[idx].colorHex = hex
        }
        for idx in project.strokes.indices where selectedStrokeIDs.contains(project.strokes[idx].id) {
            project.strokes[idx].colorHex = hex
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func setSelectionFillOpacity(_ opacity: Double, recordUndo: Bool = false) {
        let clamped = min(max(opacity, 0.0), 1.0)
        guard !selectedItemIDs.isEmpty else { return }
        if recordUndo { pushUndoSnapshot() }
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            project.items[idx].fillOpacity = clamped
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func setSelectionBackgroundImage(from url: URL) {
        guard !selectedItemIDs.isEmpty, !isDemoMode,
              let filename = try? store.importAsset(from: url, intoProjectID: project.id) else {
            return
        }
        pushUndoSnapshot()
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            if Self.supportsBorderAndFill(project.items[idx].kind) {
                project.items[idx].backgroundImageFilename = filename
            }
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func clearSelectionBackgroundImage() {
        guard !selectedItemIDs.isEmpty else { return }
        pushUndoSnapshot()
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            project.items[idx].backgroundImageFilename = nil
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public enum CanvasLayerRef: Hashable, Sendable {
        case item(String)
        case connection(String)
        case stroke(String)
    }

    public struct CanvasLayerEntry: Identifiable, Equatable {
        public let ref: CanvasLayerRef
        public let zIndex: Int
        public let tieOrder: Int
        public let title: String
        public let subtitle: String
        public let iconName: String
        public let accentHex: String
        public let isHidden: Bool
        public let isLocked: Bool
        public let groupName: String?

        public var id: String {
            switch ref {
            case .item(let id): return "item:\(id)"
            case .connection(let id): return "conn:\(id)"
            case .stroke(let id): return "stroke:\(id)"
            }
        }
    }

    private func isLayerRefSelected(_ ref: CanvasLayerRef) -> Bool {
        switch ref {
        case .item(let id): return selectedItemIDs.contains(id)
        case .connection(let id): return selectedConnectionIDs.contains(id)
        case .stroke(let id): return selectedStrokeIDs.contains(id)
        }
    }

    private func effectiveZIndex(forConnection conn: BoardConnection, fallbackBase: Int, index: Int) -> Int {
        conn.zIndex != 0 ? conn.zIndex : (fallbackBase + index + 1)
    }

    private func effectiveZIndex(forStroke stroke: InkStroke, fallbackBase: Int, index: Int) -> Int {
        stroke.zIndex != 0 ? stroke.zIndex : (fallbackBase + project.connections.count + index + 1)
    }

    /// Unified Z-ordered list of ALL canvas elements (items, arrows, and drawn shapes/strokes) from back to front.
    public var orderedLayerEntries: [CanvasLayerEntry] {
        let maxItemZ = project.items.map(\.zIndex).max() ?? 0
        var entries: [CanvasLayerEntry] = []
        entries.reserveCapacity(project.items.count + project.connections.count + project.strokes.count)

        for item in project.items {
            let grid = item.gridMetadata(cellSize: project.gridCellSize)
            entries.append(CanvasLayerEntry(
                ref: .item(item.id),
                zIndex: item.zIndex,
                tieOrder: 0,
                title: item.title.isEmpty ? item.kind.rawValue.capitalized : item.title,
                subtitle: grid.cell,
                iconName: Self.iconName(for: item.kind),
                accentHex: item.strokeColorHex,
                isHidden: item.isHidden,
                isLocked: item.isLocked,
                groupName: item.groupName
            ))
        }
        for (idx, conn) in project.connections.enumerated() {
            let z = effectiveZIndex(forConnection: conn, fallbackBase: maxItemZ, index: idx)
            entries.append(CanvasLayerEntry(
                ref: .connection(conn.id),
                zIndex: z,
                tieOrder: 1,
                title: conn.label.isEmpty ? L10n.shared.t("qedit.arrow_title") : conn.label,
                subtitle: "Arrow",
                iconName: "arrow.up.right",
                accentHex: conn.colorHex,
                isHidden: false,
                isLocked: false,
                groupName: nil
            ))
        }
        for (idx, stroke) in project.strokes.enumerated() {
            let z = effectiveZIndex(forStroke: stroke, fallbackBase: maxItemZ, index: idx)
            let fallbackTitle = stroke.isClosed ? L10n.shared.t("qedit.stroke_title") : L10n.shared.t("tool.pen")
            entries.append(CanvasLayerEntry(
                ref: .stroke(stroke.id),
                zIndex: z,
                tieOrder: 2,
                title: stroke.label.isEmpty ? fallbackTitle : stroke.label,
                subtitle: stroke.isEditablePolygon ? "\(stroke.uniqueVertexCount) pts" : stroke.brushKind.rawValue.capitalized,
                iconName: stroke.isClosed ? "pentagon" : "scribble",
                accentHex: stroke.colorHex,
                isHidden: false,
                isLocked: false,
                groupName: nil
            ))
        }

        return entries.sorted { lhs, rhs in
            if lhs.zIndex != rhs.zIndex { return lhs.zIndex < rhs.zIndex }
            return lhs.tieOrder < rhs.tieOrder
        }
    }

    private static func iconName(for kind: BoardItemKind) -> String {
        switch kind {
        case .image: return "photo"
        case .gif: return "sparkles.rectangle.stack"
        case .video: return "film"
        case .livePhoto: return "livephoto"
        case .plainText: return "textformat"
        case .markdown: return "doc.text"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .webLink: return "globe"
        case .shape: return "square.on.circle"
        case .frame: return "rectangle.dashed"
        case .model3D: return "cube"
        }
    }

    /// Returns the 0-based unified Z-order rank (0 = furthest back, count-1 = frontmost) of the primary selected element.
    public var selectionLayerRank: Int {
        let ordered = orderedLayerEntries.filter { !$0.isHidden }
        let targetRef: CanvasLayerRef? = {
            if let id = selectedItemIDs.first { return .item(id) }
            if let id = selectedStrokeIDs.first { return .stroke(id) }
            if let id = selectedConnectionIDs.first { return .connection(id) }
            return nil
        }()
        guard let targetRef, let idx = ordered.firstIndex(where: { $0.ref == targetRef }) else {
            return 0
        }
        return idx
    }

    public var visibleLayerCount: Int {
        orderedLayerEntries.filter { !$0.isHidden }.count
    }

    /// Smoothly moves ANY selected element(s) (items, drawn shapes/strokes, or arrows) to an exact target Z-order rank.
    public func setSelectionLayerRank(_ targetRank: Int, recordUndo: Bool = false) {
        guard hasSelection else { return }
        let visible = orderedLayerEntries.filter { !$0.isHidden }
        guard visible.count >= 2 else { return }

        let selectedOrdered = visible.filter { isLayerRefSelected($0.ref) }
        let unselectedOrdered = visible.filter { !isLayerRefSelected($0.ref) }
        guard !selectedOrdered.isEmpty else { return }

        let clampedRank = min(max(targetRank, 0), unselectedOrdered.count)
        var rebuilt: [CanvasLayerRef] = []
        rebuilt.reserveCapacity(visible.count)
        rebuilt.append(contentsOf: unselectedOrdered.prefix(clampedRank).map(\.ref))
        rebuilt.append(contentsOf: selectedOrdered.map(\.ref))
        rebuilt.append(contentsOf: unselectedOrdered.dropFirst(clampedRank).map(\.ref))

        let oldOrder = visible.map(\.ref)
        guard oldOrder != rebuilt else { return }

        if recordUndo { pushUndoSnapshot() }
        reassignSequentialLayerZIndices(rebuilt)
    }

    public func showTemporaryStatus(_ message: String) {
        statusClearWorkItem?.cancel()
        statusMessage = message
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.statusMessage = nil
            }
        }
        statusClearWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: work)
    }

    public func toggleReadingMode() {
        setReadingMode(!isReadingMode)
    }

    public func setReadingMode(_ enabled: Bool) {
        guard isReadingMode != enabled else { return }
        isReadingMode = enabled
        if enabled {
            isLayersPanelOpen = false
            isBackpackOpen = false
            isCommandPaletteOpen = false
            editingTargetItemID = nil
            editingTargetConnectionID = nil
        }
        onHUDVisibilityChanged?()
    }

    public var isQuickEditorOpen: Bool {
        editingTargetItemID != nil || editingTargetConnectionID != nil || editingTargetStrokeID != nil
    }

    public func openQuickEditor(itemID: String) {
        editingTargetConnectionID = nil
        editingTargetStrokeID = nil
        editingTargetItemID = itemID
        selectedItemIDs = [itemID]
        selectedConnectionIDs.removeAll()
        selectedStrokeIDs.removeAll()
        onHUDVisibilityChanged?()
        onCanvasNeedsRedraw?()
    }

    public func openQuickEditor(connectionID: String) {
        editingTargetItemID = nil
        editingTargetStrokeID = nil
        editingTargetConnectionID = connectionID
        selectedConnectionIDs = [connectionID]
        selectedItemIDs.removeAll()
        selectedStrokeIDs.removeAll()
        onHUDVisibilityChanged?()
        onCanvasNeedsRedraw?()
    }

    public func openQuickEditor(strokeID: String) {
        editingTargetItemID = nil
        editingTargetConnectionID = nil
        editingTargetStrokeID = strokeID
        selectedStrokeIDs = [strokeID]
        selectedItemIDs.removeAll()
        selectedConnectionIDs.removeAll()
        onHUDVisibilityChanged?()
        onCanvasNeedsRedraw?()
    }

    public func closeQuickEditor() {
        guard isQuickEditorOpen else { return }
        editingTargetItemID = nil
        editingTargetConnectionID = nil
        editingTargetStrokeID = nil
        onHUDVisibilityChanged?()
    }

    public func updateStroke(id: String, recordUndo: Bool = false, _ mutate: (inout InkStroke) -> Void) {
        guard let idx = project.strokes.firstIndex(where: { $0.id == id }) else { return }
        if recordUndo { pushUndoSnapshot() }
        mutate(&project.strokes[idx])
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func dismissTransientPopovers() {
        dismissPopoversToken &+= 1
        onCanvasClicked?()
    }

    public func updateConnection(id: String, recordUndo: Bool = false, _ mutate: (inout BoardConnection) -> Void) {
        guard let idx = project.connections.firstIndex(where: { $0.id == id }) else { return }
        if recordUndo { pushUndoSnapshot() }
        mutate(&project.connections[idx])
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func signalCanvasNavigation() {
        if !isNavigatingCanvas {
            isNavigatingCanvas = true
            onHUDVisibilityChanged?()
        }
        navFadeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isNavigatingCanvas = false
                self.onHUDVisibilityChanged?()
            }
        }
        navFadeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public var activeColorHex: String {
        get { preferences.activeColorHex }
        set {
            preferences.activeColorHex = newValue
            if !isDemoMode { store.savePreferences(preferences) }
            applyColorToSelection(newValue)
        }
    }

    public var activeStrokeWidth: Double {
        get { preferences.activeStrokeWidth }
        set {
            let clamped = min(max(newValue, 1.0), 40.0)
            preferences.activeStrokeWidth = clamped
            if !isDemoMode { store.savePreferences(preferences) }
            if selectionSupportsStrokeWidth {
                setSelectionStrokeWidth(clamped, recordUndo: false)
            }
        }
    }

    // MARK: - Project Switching & Appearance

    public func switchProject(id: String) {
        guard id != project.id, let loaded = store.loadProject(id: id) else { return }
        flushPendingSave()
        undoStack.removeAll()
        redoStack.removeAll()
        selectedItemIDs.removeAll()
        selectedConnectionIDs.removeAll()
        selectedStrokeIDs.removeAll()
        project = loaded
        preferences.activeProjectID = loaded.id
        if !isDemoMode { store.savePreferences(preferences) }
        projects = store.listProjects()
        onWindowStyleChanged?()
        onCanvasNeedsRedraw?()
    }

    public func createNewProject(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? L10n.shared.t("project.default_name") : trimmed
        flushPendingSave()
        let created = store.createProject(name: finalName)
        undoStack.removeAll()
        redoStack.removeAll()
        selectedItemIDs.removeAll()
        selectedConnectionIDs.removeAll()
        selectedStrokeIDs.removeAll()
        project = created
        preferences.activeProjectID = created.id
        if !isDemoMode { store.savePreferences(preferences) }
        projects = store.listProjects()
        onWindowStyleChanged?()
        onCanvasNeedsRedraw?()
    }

    public func renameCurrentProject(_ newName: String) {
        renameProject(id: project.id, newName: newName)
    }

    public func renameProject(id: String, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if id == project.id {
            project.name = trimmed
            flushPendingSave()
        } else if var other = store.loadProject(id: id) {
            other.name = trimmed
            store.saveProject(other, notifyExternal: false)
        }
        projects = store.listProjects()
    }

    public func deleteProject(id: String) {
        guard projects.count > 1 else { return }
        store.deleteProject(id: id)
        projects = store.listProjects()
        if project.id == id, let next = projects.first, let loaded = store.loadProject(id: next.id) {
            project = loaded
            preferences.activeProjectID = loaded.id
            store.savePreferences(preferences)
            onWindowStyleChanged?()
            onCanvasNeedsRedraw?()
        }
    }

    public func updateProjectAppearance(_ mutate: (inout BoardProject) -> Void) {
        mutate(&project)
        scheduleSave()
        onWindowStyleChanged?()
        onCanvasNeedsRedraw?()
    }

    public func setBackgroundWallpaper(from url: URL) {
        guard !isDemoMode else { return }
        if let filename = try? store.importAsset(from: url, intoProjectID: project.id) {
            updateProjectAppearance { p in
                p.backgroundMode = .image
                p.backgroundImageFilename = filename
            }
        }
    }

    public func toggleFloatingPureRefMode() {
        let next = (preferences.windowPinMode == .alwaysOnTop) ? WindowPinMode.normal : WindowPinMode.alwaysOnTop
        setWindowPinMode(next)
    }

    public func setWindowPinMode(_ mode: WindowPinMode) {
        preferences.windowPinMode = mode
        preferences.isFloatingPureRefMode = (mode == .alwaysOnTop)
        if !isDemoMode { store.savePreferences(preferences) }
        onWindowStyleChanged?()
    }

    public func toggleClickThrough() {
        isClickThrough.toggle()
        onWindowStyleChanged?()
        showTemporaryStatus(isClickThrough ? L10n.shared.t("pureref.clickthrough_on") : L10n.shared.t("pureref.clickthrough_off"))
    }

    public func disableClickThroughIfNeeded() {
        if isClickThrough {
            isClickThrough = false
            onWindowStyleChanged?()
            showTemporaryStatus(L10n.shared.t("pureref.clickthrough_off"))
        }
    }

    public func setMasterWindowOpacity(_ opacity: Double) {
        preferences.masterWindowOpacity = min(max(opacity, 0.2), 1.0)
        if !isDemoMode { store.savePreferences(preferences) }
        onWindowStyleChanged?()
    }

    public func adjustMasterWindowOpacity(delta: Double) {
        setMasterWindowOpacity(preferences.masterWindowOpacity + delta)
        showTemporaryStatus("\(L10n.shared.t("pureref.window_opacity")): \(Int(round(preferences.masterWindowOpacity * 100)))%")
    }

    public func toggleWindowLocked() {
        preferences.isWindowLocked.toggle()
        if !isDemoMode { store.savePreferences(preferences) }
        onWindowStyleChanged?()
    }

    public func toggleDynamicRelayoutOnDrop() {
        preferences.dynamicRelayoutOnDrop.toggle()
        if !isDemoMode { store.savePreferences(preferences) }
        showTemporaryStatus(
            preferences.dynamicRelayoutOnDrop
                ? L10n.shared.t("pureref.dynamic_relayout_on")
                : L10n.shared.t("pureref.dynamic_relayout_off")
        )
    }

    // MARK: - PureRef Image Editing (Flip, Grayscale, Opacity, Crop Reset, Eyedropper, Optimize)

    public func flipSelectionHorizontal() {
        let items = unlockedSelectedItems()
        guard !items.isEmpty else { return }
        pushUndoSnapshot()
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            project.items[idx].flipHorizontal.toggle()
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func flipSelectionVertical() {
        let items = unlockedSelectedItems()
        guard !items.isEmpty else { return }
        pushUndoSnapshot()
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            project.items[idx].flipVertical.toggle()
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func toggleSelectionGrayscale() {
        let items = unlockedSelectedItems()
        guard !items.isEmpty else { return }
        pushUndoSnapshot()
        let enable = items.contains { !$0.isGrayscale }
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            project.items[idx].isGrayscale = enable
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func toggleCanvasGrayscale() {
        project.isGrayscaleCanvas.toggle()
        scheduleSave()
        onCanvasNeedsRedraw?()
        showTemporaryStatus(
            project.isGrayscaleCanvas
                ? L10n.shared.t("pureref.grayscale_on")
                : L10n.shared.t("pureref.grayscale_off")
        )
    }

    public func setSelectionOpacity(_ opacity: Double) {
        let clamped = min(max(opacity, 0.1), 1.0)
        let items = unlockedSelectedItems()
        guard !items.isEmpty else { return }
        pushUndoSnapshot()
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            project.items[idx].opacity = clamped
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func resetSelectionCrop() {
        let items = unlockedSelectedItems().filter(\.isCropped)
        guard !items.isEmpty else { return }
        pushUndoSnapshot()
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            let item = project.items[idx]
            guard item.isCropped else { continue }
            let origW = item.width / max(item.cropWidth, 0.05)
            let origH = item.height / max(item.cropHeight, 0.05)
            let cx = item.x + item.width / 2.0
            let cy = item.y + item.height / 2.0
            project.items[idx].cropX = 0
            project.items[idx].cropY = 0
            project.items[idx].cropWidth = 1
            project.items[idx].cropHeight = 1
            project.items[idx].x = cx - origW / 2.0
            project.items[idx].y = cy - origH / 2.0
            project.items[idx].width = origW
            project.items[idx].height = origH
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func pickColorWithEyedropper() {
        let sampler = NSColorSampler()
        sampler.show { [weak self] picked in
            guard let self, let picked else { return }
            let hex = AguacatePalette.hexString(from: picked)
            Task { @MainActor in
                self.activeColorHex = hex
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(hex, forType: .string)
                self.showTemporaryStatus("\(L10n.shared.t("pureref.eyedropper_copied")): \(hex)")
            }
        }
    }

    public func optimizeBoardStorageAndPack() {
        // 1. Prune orphaned files in project assets/ directory
        let assetsDir = store.assetsDirectory(for: project.id)
        var referenced = Set<String>()
        if let wp = project.backgroundImageFilename { referenced.insert(wp) }
        for item in project.items {
            if let f = item.mediaAssetFilename { referenced.insert(f) }
            if let p = item.pairedVideoFilename { referenced.insert(p) }
            if let bg = item.backgroundImageFilename { referenced.insert(bg) }
        }
        var removedCount = 0
        if let files = try? FileManager.default.contentsOfDirectory(at: assetsDir, includingPropertiesForKeys: nil) {
            for file in files where !referenced.contains(file.lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
                removedCount += 1
            }
        }
        // 2. Pack all unlocked visible non-frame items optimally
        let targets = project.items.filter { !$0.isHidden && !$0.isLocked && $0.kind != .frame }
        if targets.count >= 2 {
            applyItemFrameMap(BoardLayoutEngine.arrange(targets, mode: .packOptimal))
        }
        showTemporaryStatus(L10n.shared.t("pureref.optimized", ["count": "\(removedCount)"]))
    }

    public func updateLanguage(_ lang: AppLanguage) {
        preferences.language = lang
        L10n.shared.setLanguage(lang)
        if !isDemoMode { store.savePreferences(preferences) }
    }

    public func updateWindowState(_ state: WindowGeometryState, immediate: Bool = false) {
        guard preferences.lastWindowState != state else { return }
        preferences.lastWindowState = state
        guard !isDemoMode else { return }
        if immediate {
            store.savePreferences(preferences)
        } else {
            scheduleSave()
        }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        preferences.launchAtLogin = enabled
        if !isDemoMode { store.savePreferences(preferences) }
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            preferences.launchAtLogin = SMAppService.mainApp.status == .enabled
            store.savePreferences(preferences)
        }
    }

    // MARK: - Mutations with Undo / Redo

    public func pushUndoSnapshot() {
        undoStack.append(project)
        if undoStack.count > 40 {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
    }

    public func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(project)
        project = prev
        selectedItemIDs = selectedItemIDs.filter { id in project.items.contains(where: { $0.id == id }) }
        selectedConnectionIDs = selectedConnectionIDs.filter { id in project.connections.contains(where: { $0.id == id }) }
        selectedStrokeIDs = selectedStrokeIDs.filter { id in project.strokes.contains(where: { $0.id == id }) }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(project)
        project = next
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func nextTopZIndex() -> Int {
        let maxItem = project.items.map(\.zIndex).max() ?? 0
        let maxConn = project.connections.map(\.zIndex).max() ?? 0
        let maxStroke = project.strokes.map(\.zIndex).max() ?? 0
        return max(maxItem, max(maxConn, maxStroke)) + 1
    }

    public func nextZIndex(for kind: BoardItemKind) -> Int {
        if kind == .frame {
            let minItem = project.items.map(\.zIndex).min() ?? 0
            let minConn = project.connections.map(\.zIndex).min() ?? 0
            let minStroke = project.strokes.map(\.zIndex).min() ?? 0
            return min(minItem, min(minConn, minStroke)) - 1
        }
        return nextTopZIndex()
    }

    @discardableResult
    public func addItem(_ item: BoardItem, select: Bool = true) -> BoardItem {
        pushUndoSnapshot()
        var copy = item
        if copy.zIndex == 0 {
            copy.zIndex = nextZIndex(for: copy.kind)
        }
        project.items.append(copy)
        if select {
            selectedItemIDs = [copy.id]
            selectedConnectionIDs.removeAll()
            selectedStrokeIDs.removeAll()
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
        return copy
    }

    public func updateItem(id: String, recordUndo: Bool = false, _ mutate: (inout BoardItem) -> Void) {
        guard let idx = project.items.firstIndex(where: { $0.id == id }) else { return }
        if recordUndo { pushUndoSnapshot() }
        mutate(&project.items[idx])
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func addConnection(_ conn: BoardConnection) {
        pushUndoSnapshot()
        var copy = conn
        if copy.zIndex == 0 {
            copy.zIndex = nextTopZIndex()
        }
        project.connections.append(copy)
        selectedConnectionIDs = [copy.id]
        selectedItemIDs.removeAll()
        selectedStrokeIDs.removeAll()
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func addStroke(_ stroke: InkStroke) {
        guard stroke.points.count >= 2 else { return }
        pushUndoSnapshot()
        var copy = stroke
        if copy.zIndex == 0 {
            copy.zIndex = nextTopZIndex()
        }
        project.strokes.append(copy)
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func selectAll() {
        selectedItemIDs = Set(project.items.map(\.id))
        selectedConnectionIDs = Set(project.connections.map(\.id))
        selectedStrokeIDs = Set(project.strokes.map(\.id))
        onCanvasNeedsRedraw?()
    }

    public func clearSelection() {
        selectedItemIDs.removeAll()
        selectedConnectionIDs.removeAll()
        selectedStrokeIDs.removeAll()
        onCanvasNeedsRedraw?()
    }

    public func deleteSelection() {
        guard hasSelection else { return }
        pushUndoSnapshot()
        if !selectedItemIDs.isEmpty {
            let removed = selectedItemIDs
            project.items.removeAll { removed.contains($0.id) }
            project.connections.removeAll {
                ($0.fromItemID.map { removed.contains($0) } ?? false)
                || ($0.toItemID.map { removed.contains($0) } ?? false)
            }
            selectedItemIDs.removeAll()
        }
        if !selectedConnectionIDs.isEmpty {
            let removedConns = selectedConnectionIDs
            project.connections.removeAll { removedConns.contains($0.id) }
            selectedConnectionIDs.removeAll()
        }
        if !selectedStrokeIDs.isEmpty {
            let removedStrokes = selectedStrokeIDs
            project.strokes.removeAll { removedStrokes.contains($0.id) }
            for idx in project.connections.indices {
                if let fs = project.connections[idx].fromStrokeID, removedStrokes.contains(fs) {
                    project.connections[idx].fromStrokeID = nil
                    project.connections[idx].fromStrokeVertexIndex = nil
                }
                if let ts = project.connections[idx].toStrokeID, removedStrokes.contains(ts) {
                    project.connections[idx].toStrokeID = nil
                    project.connections[idx].toStrokeVertexIndex = nil
                }
            }
            selectedStrokeIDs.removeAll()
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func duplicateSelection() {
        guard hasSelection else { return }
        pushUndoSnapshot()
        var itemIDMap: [String: String] = [:]
        var newItemSelection = Set<String>()
        var newConnSelection = Set<String>()
        var newStrokeSelection = Set<String>()

        let targets = project.items.filter { selectedItemIDs.contains($0.id) }
        for item in targets {
            let newID = UUID().uuidString
            itemIDMap[item.id] = newID
            let copy = BoardItem(
                id: newID,
                kind: item.kind,
                x: item.x + 28,
                y: item.y + 28,
                width: item.width,
                height: item.height,
                rotationDegrees: item.rotationDegrees,
                zIndex: nextZIndex(for: item.kind),
                colorHex: item.colorHex,
                strokeColorHex: item.strokeColorHex,
                textColorHex: item.textColorHex,
                opacity: item.opacity,
                title: item.title,
                textContent: item.textContent,
                codeLanguage: item.codeLanguage,
                shapeKind: item.shapeKind,
                mediaAssetFilename: item.mediaAssetFilename,
                pairedVideoFilename: item.pairedVideoFilename,
                mediaFormat: item.mediaFormat,
                urlString: item.urlString,
                isWebEmbedActive: false,
                isLocked: false
            )
            project.items.append(copy)
            newItemSelection.insert(newID)
        }

        let targetConns = project.connections.filter { selectedConnectionIDs.contains($0.id) }
        for conn in targetConns {
            let mappedFrom = conn.fromItemID.flatMap { itemIDMap[$0] }
            let mappedTo = conn.toItemID.flatMap { itemIDMap[$0] }
            let copy = BoardConnection(
                id: UUID().uuidString,
                fromItemID: mappedFrom,
                toItemID: mappedTo,
                startX: conn.startX + 28,
                startY: conn.startY + 28,
                endX: conn.endX + 28,
                endY: conn.endY + 28,
                colorHex: conn.colorHex,
                lineWidth: conn.lineWidth,
                style: conn.style,
                label: conn.label,
                hasEndArrow: conn.hasEndArrow,
                hasStartArrow: conn.hasStartArrow
            )
            project.connections.append(copy)
            newConnSelection.insert(copy.id)
        }

        let targetStrokes = project.strokes.filter { selectedStrokeIDs.contains($0.id) }
        for stroke in targetStrokes {
            let shifted = stroke.points.map { InkPoint(x: $0.x + 28, y: $0.y + 28, pressure: $0.pressure) }
            let copy = InkStroke(id: UUID().uuidString, points: shifted, colorHex: stroke.colorHex, baseWidth: stroke.baseWidth)
            project.strokes.append(copy)
            newStrokeSelection.insert(copy.id)
        }

        selectedItemIDs = newItemSelection
        selectedConnectionIDs = newConnSelection
        selectedStrokeIDs = newStrokeSelection
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func applyColorToSelection(_ hex: String) {
        guard hasSelection else { return }
        pushUndoSnapshot()
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) {
            switch project.items[idx].kind {
            case .frame, .shape:
                project.items[idx].strokeColorHex = hex
                project.items[idx].colorHex = hex
            case .plainText:
                project.items[idx].textColorHex = hex
                project.items[idx].strokeColorHex = hex
            default:
                project.items[idx].strokeColorHex = hex
            }
        }
        for idx in project.connections.indices where selectedConnectionIDs.contains(project.connections[idx].id) {
            project.connections[idx].colorHex = hex
        }
        for idx in project.strokes.indices where selectedStrokeIDs.contains(project.strokes[idx].id) {
            project.strokes[idx].colorHex = hex
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    // MARK: - PureRef-Style Layout, Alignment, Normalization & Transform

    private func unlockedSelectedItems() -> [BoardItem] {
        project.items.filter { selectedItemIDs.contains($0.id) && !$0.isLocked }
    }

    private func applyItemFrameMap(_ updates: [String: CGRect]) {
        guard !updates.isEmpty else { return }
        pushUndoSnapshot()
        for idx in project.items.indices {
            if let rect = updates[project.items[idx].id] {
                project.items[idx].frame = rect
            }
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func alignSelection(_ alignment: BoardAlignment) {
        let items = unlockedSelectedItems()
        applyItemFrameMap(BoardLayoutEngine.align(items, alignment: alignment))
    }

    public func distributeSelection(_ axis: BoardDistribution) {
        let items = unlockedSelectedItems()
        applyItemFrameMap(BoardLayoutEngine.distribute(items, axis: axis))
    }

    public func arrangeSelection(_ mode: BoardArrangement) {
        let items = unlockedSelectedItems()
        applyItemFrameMap(BoardLayoutEngine.arrange(items, mode: mode))
    }

    public func normalizeSelection(_ mode: BoardNormalization) {
        let items = unlockedSelectedItems()
        applyItemFrameMap(BoardLayoutEngine.normalize(items, mode: mode))
    }

    public func rotateSelection(byDegrees delta: Double) {
        guard hasSelection, abs(delta) > 0.0001 else { return }
        let items = unlockedSelectedItems()
        let freeConnIDs = selectedConnectionIDs
        let strokeIDs = selectedStrokeIDs
        guard !items.isEmpty || !freeConnIDs.isEmpty || !strokeIDs.isEmpty else { return }

        pushUndoSnapshot()
        if items.count == 1 && freeConnIDs.isEmpty && strokeIDs.isEmpty,
           let idx = project.items.firstIndex(where: { $0.id == items[0].id }) {
            project.items[idx].rotationDegrees = BoardLayoutEngine.normalizeAngle(project.items[idx].rotationDegrees + delta)
        } else {
            // Rotate entire selection around combined center
            var boxes: [CGRect] = items.map { BoardLayoutEngine.worldAABB(of: $0) }
            for conn in project.connections where freeConnIDs.contains(conn.id) {
                boxes.append(CGRect(x: min(conn.startX, conn.endX), y: min(conn.startY, conn.endY), width: max(1, abs(conn.endX - conn.startX)), height: max(1, abs(conn.endY - conn.startY))))
            }
            for stroke in project.strokes where strokeIDs.contains(stroke.id) {
                if let b = BoardLayoutEngine.strokeBounds(stroke) { boxes.append(b) }
            }
            guard let first = boxes.first else { return }
            let union = boxes.dropFirst().reduce(first) { $0.union($1) }
            let pivot = CGPoint(x: union.midX, y: union.midY)

            for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
                let center = CGPoint(x: project.items[idx].frame.midX, y: project.items[idx].frame.midY)
                let newCenter = BoardLayoutEngine.rotatePoint(center, around: pivot, degrees: delta)
                project.items[idx].x = Double(newCenter.x) - project.items[idx].width / 2.0
                project.items[idx].y = Double(newCenter.y) - project.items[idx].height / 2.0
                project.items[idx].rotationDegrees = BoardLayoutEngine.normalizeAngle(project.items[idx].rotationDegrees + delta)
            }
            for idx in project.connections.indices where freeConnIDs.contains(project.connections[idx].id) {
                if project.connections[idx].fromItemID == nil {
                    let p = BoardLayoutEngine.rotatePoint(CGPoint(x: project.connections[idx].startX, y: project.connections[idx].startY), around: pivot, degrees: delta)
                    project.connections[idx].startX = Double(p.x)
                    project.connections[idx].startY = Double(p.y)
                }
                if project.connections[idx].toItemID == nil {
                    let p = BoardLayoutEngine.rotatePoint(CGPoint(x: project.connections[idx].endX, y: project.connections[idx].endY), around: pivot, degrees: delta)
                    project.connections[idx].endX = Double(p.x)
                    project.connections[idx].endY = Double(p.y)
                }
            }
            for idx in project.strokes.indices where strokeIDs.contains(project.strokes[idx].id) {
                project.strokes[idx].points = project.strokes[idx].points.map { pt in
                    let r = BoardLayoutEngine.rotatePoint(CGPoint(x: pt.x, y: pt.y), around: pivot, degrees: delta)
                    return InkPoint(x: Double(r.x), y: Double(r.y), pressure: pt.pressure)
                }
            }
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func resetSelectionRotation() {
        let items = unlockedSelectedItems()
        guard !items.isEmpty else { return }
        pushUndoSnapshot()
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) && !project.items[idx].isLocked {
            project.items[idx].rotationDegrees = 0
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func bringSelectionToFront() {
        guard hasSelection else { return }
        let ordered = orderedLayerEntries.map(\.ref)
        let unselected = ordered.filter { !isLayerRefSelected($0) }
        let selected = ordered.filter { isLayerRefSelected($0) }
        guard !selected.isEmpty else { return }
        pushUndoSnapshot()
        reassignSequentialLayerZIndices(unselected + selected)
    }

    public func bringSelectionForward() {
        guard hasSelection else { return }
        var ordered = orderedLayerEntries.map(\.ref)
        guard ordered.count >= 2 else { return }
        pushUndoSnapshot()
        for i in stride(from: ordered.count - 2, through: 0, by: -1) {
            if isLayerRefSelected(ordered[i]) && !isLayerRefSelected(ordered[i + 1]) {
                ordered.swapAt(i, i + 1)
            }
        }
        reassignSequentialLayerZIndices(ordered)
    }

    public func sendSelectionBackward() {
        guard hasSelection else { return }
        var ordered = orderedLayerEntries.map(\.ref)
        guard ordered.count >= 2 else { return }
        pushUndoSnapshot()
        for i in 1..<ordered.count {
            if isLayerRefSelected(ordered[i]) && !isLayerRefSelected(ordered[i - 1]) {
                ordered.swapAt(i, i - 1)
            }
        }
        reassignSequentialLayerZIndices(ordered)
    }

    public func sendSelectionToBack() {
        guard hasSelection else { return }
        let ordered = orderedLayerEntries.map(\.ref)
        let selected = ordered.filter { isLayerRefSelected($0) }
        let unselected = ordered.filter { !isLayerRefSelected($0) }
        guard !selected.isEmpty else { return }
        pushUndoSnapshot()
        reassignSequentialLayerZIndices(selected + unselected)
    }

    public func moveItemLayer(id: String, up: Bool) {
        moveLayerEntry(ref: .item(id), up: up)
    }

    public func moveLayerEntry(ref: CanvasLayerRef, up: Bool) {
        var ordered = orderedLayerEntries.map(\.ref)
        guard let idx = ordered.firstIndex(of: ref) else { return }
        let target = up ? idx + 1 : idx - 1
        guard target >= 0 && target < ordered.count else { return }
        pushUndoSnapshot()
        ordered.swapAt(idx, target)
        reassignSequentialLayerZIndices(ordered)
    }

    public func selectLayerEntry(ref: CanvasLayerRef) {
        switch ref {
        case .item(let id):
            selectedItemIDs = expandedGroupIDs(for: id)
            selectedConnectionIDs.removeAll()
            selectedStrokeIDs.removeAll()
        case .connection(let id):
            selectedConnectionIDs = [id]
            selectedItemIDs.removeAll()
            selectedStrokeIDs.removeAll()
        case .stroke(let id):
            selectedStrokeIDs = [id]
            selectedItemIDs.removeAll()
            selectedConnectionIDs.removeAll()
        }
        onCanvasNeedsRedraw?()
    }

    private func reassignSequentialLayerZIndices(_ ordered: [CanvasLayerRef]) {
        var itemZ: [String: Int] = [:]
        var connZ: [String: Int] = [:]
        var strokeZ: [String: Int] = [:]
        for (idx, ref) in ordered.enumerated() {
            let z = idx + 1
            switch ref {
            case .item(let id): itemZ[id] = z
            case .connection(let id): connZ[id] = z
            case .stroke(let id): strokeZ[id] = z
            }
        }
        for idx in project.items.indices {
            if let z = itemZ[project.items[idx].id] {
                project.items[idx].zIndex = z
            }
        }
        for idx in project.connections.indices {
            if let z = connZ[project.connections[idx].id] {
                project.connections[idx].zIndex = z
            }
        }
        for idx in project.strokes.indices {
            if let z = strokeZ[project.strokes[idx].id] {
                project.strokes[idx].zIndex = z
            }
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func toggleLockSelection() {
        guard !selectedItemIDs.isEmpty else { return }
        pushUndoSnapshot()
        let selected = project.items.filter { selectedItemIDs.contains($0.id) }
        let shouldLock = selected.contains { !$0.isLocked }
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) {
            project.items[idx].isLocked = shouldLock
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func toggleItemLocked(id: String) {
        updateItem(id: id, recordUndo: true) { $0.isLocked.toggle() }
    }

    public func toggleItemHidden(id: String) {
        updateItem(id: id, recordUndo: true) { item in
            item.isHidden.toggle()
            if item.isHidden {
                selectedItemIDs.remove(item.id)
            }
        }
    }

    public func hideSelection() {
        guard !selectedItemIDs.isEmpty else { return }
        pushUndoSnapshot()
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) {
            project.items[idx].isHidden = true
        }
        selectedItemIDs.removeAll()
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func showAllHiddenItems() {
        guard project.items.contains(where: \.isHidden) else { return }
        pushUndoSnapshot()
        for idx in project.items.indices {
            project.items[idx].isHidden = false
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    // MARK: - Dynamic Grouping

    public func groupSelection(name: String? = nil) {
        guard selectedItemIDs.count >= 2 else { return }
        pushUndoSnapshot()
        let newGroupID = UUID().uuidString
        let existingCount = Set(project.items.compactMap(\.groupID)).count
        let label = name ?? "\(L10n.shared.t("layers.group_prefix")) \(existingCount + 1)"
        for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) {
            project.items[idx].groupID = newGroupID
            project.items[idx].groupName = label
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func ungroupSelection() {
        let grouped = project.items.filter { selectedItemIDs.contains($0.id) && $0.groupID != nil }
        guard !grouped.isEmpty else { return }
        pushUndoSnapshot()
        let groupIDs = Set(grouped.compactMap(\.groupID))
        for idx in project.items.indices {
            if let gid = project.items[idx].groupID, groupIDs.contains(gid) {
                project.items[idx].groupID = nil
                project.items[idx].groupName = nil
            }
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func expandedGroupIDs(for itemID: String) -> Set<String> {
        guard let item = project.items.first(where: { $0.id == itemID }),
              let gid = item.groupID else {
            return [itemID]
        }
        return Set(project.items.filter { $0.groupID == gid && !$0.isHidden }.map(\.id))
    }

    // MARK: - Plugins (Excalidraw-Style Lightweight Extensions)

    public func reloadPlugins() {
        plugins = pluginManager.discoverPlugins()
    }

    public func openPluginsFolder() {
        NSWorkspace.shared.open(pluginManager.pluginsDirectory)
    }

    public func installStarterPlugin() {
        _ = pluginManager.installStarterPlugin()
        reloadPlugins()
        showTemporaryStatus(L10n.shared.t("plugins.sample_created"))
    }

    public func runPluginCommand(pluginID: String, commandID: String) {
        guard let plugin = plugins.first(where: { $0.id == pluginID }),
              let command = plugin.manifest.commands.first(where: { $0.id == commandID }) else {
            return
        }
        let currentProject = project
        let currentSel = selectedItemIDs
        let manager = pluginManager

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = manager.execute(plugin: plugin, command: command, project: currentProject, selectedItemIDs: currentSel)
            Task { @MainActor in
                guard let self else { return }
                if let patch = result.patch {
                    self.applyPluginPatch(patch)
                }
                self.showTemporaryStatus(result.message)
            }
        }
    }

    public func applyPluginPatch(_ patch: PluginExecutionPatch) {
        let hasItems = !(patch.addItems ?? []).isEmpty
        let hasConns = !(patch.addConnections ?? []).isEmpty
        guard hasItems || hasConns else { return }

        pushUndoSnapshot()
        var newSelection = Set<String>()
        for spec in patch.addItems ?? [] {
            let kind = spec.kind ?? .markdown
            var x = spec.x ?? 120
            var y = spec.y ?? 120
            if let cell = spec.gridCell, let pt = GridCoordinateMetadata.parseCell(cell, cellSize: project.gridCellSize) {
                x = Double(pt.x)
                y = Double(pt.y)
            }
            let color = spec.colorHex ?? activeColorHex
            let item = BoardItem(
                kind: kind,
                x: x,
                y: y,
                width: spec.width ?? 280,
                height: spec.height ?? 160,
                zIndex: nextZIndex(for: kind),
                colorHex: kind == .frame ? color : (kind == .code ? "#171B26" : "#1C212E"),
                strokeColorHex: color,
                title: spec.title ?? "",
                textContent: spec.textContent ?? "",
                codeLanguage: spec.codeLanguage ?? "swift",
                urlString: spec.urlString
            )
            project.items.append(item)
            newSelection.insert(item.id)
        }
        for spec in patch.addConnections ?? [] {
            let conn = BoardConnection(
                fromItemID: spec.fromItemID,
                toItemID: spec.toItemID,
                colorHex: spec.colorHex ?? activeColorHex,
                label: spec.label ?? ""
            )
            project.connections.append(conn)
        }
        if !newSelection.isEmpty {
            selectedItemIDs = newSelection
            selectedConnectionIDs.removeAll()
            selectedStrokeIDs.removeAll()
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    // MARK: - Smart Multi-Drop Media Import & Dynamic Overlap Resolution

    private func applyDynamicRelayoutIfEnabled(fixedIDs: Set<String>) {
        guard preferences.dynamicRelayoutOnDrop, !fixedIDs.isEmpty else { return }
        let updates = BoardLayoutEngine.resolveOverlaps(fixedIDs: fixedIDs, items: project.items, spacing: 18)
        for idx in project.items.indices {
            if let rect = updates[project.items[idx].id] {
                project.items[idx].frame = rect
            }
        }
    }

    public func importFiles(_ urls: [URL], atWorldPoint origin: CGPoint) {
        let paired = MediaClassifier.pairLivePhotos(urls: urls)
        guard !paired.isEmpty else { return }

        struct StagedMedia {
            let entry: (primary: URL, pairedVideo: URL?, kind: BoardItemKind)
            let storedName: String
            let pairedName: String?
            let size: CGSize
        }

        var staged: [StagedMedia] = []
        for entry in paired {
            guard let storedName = try? store.importAsset(from: entry.primary, intoProjectID: project.id) else {
                continue
            }
            var pairedName: String?
            if let mov = entry.pairedVideo {
                pairedName = try? store.importAsset(from: mov, intoProjectID: project.id)
            }
            let storedURL = store.assetURL(projectID: project.id, filename: storedName)
            let natural = MediaLoader.shared.naturalSize(for: storedURL, kind: entry.kind)
            let maxEdge: CGFloat = 360
            let scale = min(1.0, maxEdge / max(natural.width, natural.height, 1))
            let w = max(120, natural.width * scale)
            let h = max(90, natural.height * scale)
            staged.append(StagedMedia(entry: entry, storedName: storedName, pairedName: pairedName, size: CGSize(width: w, height: h)))
        }

        guard !staged.isEmpty else { return }
        pushUndoSnapshot()

        let frames = BoardLayoutEngine.gridFramesForBatch(
            sizes: staged.map(\.size),
            centeredAt: origin,
            spacing: 18
        )

        var newIDs = Set<String>()
        for (idx, media) in staged.enumerated() {
            let f = frames[idx]
            let item = BoardItem(
                kind: media.entry.kind,
                x: Double(f.origin.x),
                y: Double(f.origin.y),
                width: Double(f.width),
                height: Double(f.height),
                zIndex: nextZIndex(for: media.entry.kind),
                colorHex: "#1B202C",
                strokeColorHex: activeColorHex,
                title: media.entry.primary.deletingPathExtension().lastPathComponent,
                mediaAssetFilename: media.storedName,
                pairedVideoFilename: media.pairedName,
                mediaFormat: media.entry.primary.pathExtension.uppercased()
            )
            project.items.append(item)
            newIDs.insert(item.id)
        }

        applyDynamicRelayoutIfEnabled(fixedIDs: newIDs)
        selectedItemIDs = newIDs
        selectedConnectionIDs.removeAll()
        selectedStrokeIDs.removeAll()
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func importClipboardImage(_ image: NSImage, atWorldPoint origin: CGPoint) {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]),
              let filename = try? store.saveAssetData(png, fileExtension: "png", intoProjectID: project.id) else {
            return
        }
        let maxEdge: CGFloat = 380
        let scale = min(1.0, maxEdge / max(image.size.width, image.size.height, 1))
        let w = max(120, image.size.width * scale)
        let h = max(90, image.size.height * scale)

        pushUndoSnapshot()
        let item = BoardItem(
            kind: .image,
            x: Double(origin.x - w / 2.0),
            y: Double(origin.y - h / 2.0),
            width: Double(w),
            height: Double(h),
            zIndex: nextZIndex(for: .image),
            colorHex: "#1B202C",
            strokeColorHex: activeColorHex,
            title: "Clipboard Image",
            mediaAssetFilename: filename,
            mediaFormat: "PNG"
        )
        project.items.append(item)
        applyDynamicRelayoutIfEnabled(fixedIDs: [item.id])
        selectedItemIDs = [item.id]
        selectedConnectionIDs.removeAll()
        selectedStrokeIDs.removeAll()
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func addWebLink(urlString: String, atWorldPoint origin: CGPoint, embedImmediately: Bool = false) {
        var cleaned = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.lowercased().hasPrefix("http://") && !cleaned.lowercased().hasPrefix("https://") {
            cleaned = "https://\(cleaned)"
        }
        let host = URL(string: cleaned)?.host ?? cleaned
        pushUndoSnapshot()
        let w = embedImmediately ? 480.0 : 310.0
        let h = embedImmediately ? 340.0 : 108.0
        let item = BoardItem(
            kind: .webLink,
            x: Double(origin.x) - w / 2.0,
            y: Double(origin.y) - h / 2.0,
            width: w,
            height: h,
            zIndex: nextZIndex(for: .webLink),
            colorHex: "#1C212D",
            strokeColorHex: activeColorHex,
            title: host,
            textContent: cleaned,
            urlString: cleaned,
            isWebEmbedActive: embedImmediately
        )
        project.items.append(item)
        applyDynamicRelayoutIfEnabled(fixedIDs: [item.id])
        selectedItemIDs = [item.id]
        selectedConnectionIDs.removeAll()
        selectedStrokeIDs.removeAll()
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    // MARK: - Asset Backpack (Staging Pool for Shared Media from Safari / macOS / Finder)

    public func reloadBackpack() {
        backpackAssets = backpackStore.loadAssets()
    }

    public func addFilesToBackpack(_ urls: [URL]) {
        let paired = MediaClassifier.pairLivePhotos(urls: urls)
        var added = 0
        for entry in paired {
            if (try? backpackStore.addFile(entry.primary, pairedVideo: entry.pairedVideo, kind: entry.kind)) != nil {
                added += 1
            }
        }
        if added > 0 {
            reloadBackpack()
            showTemporaryStatus(L10n.shared.t("backpack.added_count", ["count": "\(added)"]))
        }
    }

    public func addImageToBackpack(_ image: NSImage, title: String = "Shared Image") {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            return
        }
        if (try? backpackStore.addImageData(png, fileExtension: "png", title: title)) != nil {
            reloadBackpack()
            showTemporaryStatus(L10n.shared.t("backpack.added_one"))
        }
    }

    public func addURLToBackpack(_ urlString: String, title: String? = nil) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // If the shared URL points directly to an image (e.g. from Safari "Share Image URL"), download it into the backpack
        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(), (scheme == "http" || scheme == "https"),
           MediaClassifier.staticImageExtensions.contains(url.pathExtension.lowercased()) || url.pathExtension.lowercased() == "gif" {
            let ext = url.pathExtension.lowercased()
            let fallbackTitle = title ?? url.deletingPathExtension().lastPathComponent
            let storeRef = backpackStore
            URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
                Task { @MainActor in
                    guard let self else { return }
                    if let data, data.count > 64,
                       (try? storeRef.addImageData(data, fileExtension: ext.isEmpty ? "png" : ext, title: fallbackTitle)) != nil {
                        self.reloadBackpack()
                        self.showTemporaryStatus(L10n.shared.t("backpack.added_one"))
                    } else {
                        _ = storeRef.addURL(trimmed, title: title)
                        self.reloadBackpack()
                        self.showTemporaryStatus(L10n.shared.t("backpack.added_one"))
                    }
                }
            }.resume()
            return
        }

        _ = backpackStore.addURL(trimmed, title: title)
        reloadBackpack()
        showTemporaryStatus(L10n.shared.t("backpack.added_one"))
    }

    public func addTextToBackpack(_ text: String, title: String = "Shared Note") {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        _ = backpackStore.addTextNote(trimmed, title: title)
        reloadBackpack()
        showTemporaryStatus(L10n.shared.t("backpack.added_one"))
    }

    public func addFromClipboardToBackpack() {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            addFilesToBackpack(urls)
            return
        }
        if let img = NSImage(pasteboard: pb), img.size.width > 1 {
            addImageToBackpack(img, title: "Clipboard")
            return
        }
        if let str = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
            if str.lowercased().hasPrefix("http://") || str.lowercased().hasPrefix("https://") {
                addURLToBackpack(str)
            } else {
                addTextToBackpack(str)
            }
        }
    }

    /// Handles incoming macOS `aguacate://inbox?url=...&title=...` deep links or local files shared via "Open With".
    public func handleIncomingURLs(_ urls: [URL]) {
        var fileURLs: [URL] = []
        for url in urls {
            if url.isFileURL {
                fileURLs.append(url)
            } else if url.scheme?.lowercased() == "aguacate" {
                let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                let title = comps?.queryItems?.first(where: { $0.name == "title" })?.value
                if let targetURL = comps?.queryItems?.first(where: { $0.name == "url" })?.value {
                    addURLToBackpack(targetURL, title: title)
                } else if let text = comps?.queryItems?.first(where: { $0.name == "text" })?.value {
                    addTextToBackpack(text, title: title ?? "Shared")
                }
                isBackpackOpen = true
                onHUDVisibilityChanged?()
            } else if url.scheme?.lowercased() == "http" || url.scheme?.lowercased() == "https" {
                addURLToBackpack(url.absoluteString)
                isBackpackOpen = true
                onHUDVisibilityChanged?()
            }
        }
        if !fileURLs.isEmpty {
            addFilesToBackpack(fileURLs)
            isBackpackOpen = true
            onHUDVisibilityChanged?()
        }
    }

    public func removeBackpackAsset(id: String) {
        backpackStore.removeAsset(id: id)
        reloadBackpack()
    }

    public func clearBackpack() {
        backpackStore.clearAll()
        reloadBackpack()
    }

    public func placeBackpackAsset(id: String, atWorldPoint worldPoint: CGPoint? = nil, removeAfterPlace: Bool = true) {
        guard let asset = backpackAssets.first(where: { $0.id == id }) else { return }
        let target = worldPoint ?? onRequestCenterWorldPoint?() ?? CGPoint(x: 240, y: 200)

        if let filename = asset.filename {
            let srcURL = backpackStore.fileURL(for: filename)
            var pairedURL: URL?
            if let paired = asset.pairedVideoFilename {
                pairedURL = backpackStore.fileURL(for: paired)
            }
            var urls = [srcURL]
            if let pairedURL { urls.append(pairedURL) }
            importFiles(urls, atWorldPoint: target)
        } else if asset.kind == .webLink, let urlStr = asset.urlString {
            addWebLink(urlString: urlStr, atWorldPoint: target, embedImmediately: false)
        } else {
            pushUndoSnapshot()
            let item = BoardItem(
                kind: .markdown,
                x: Double(target.x - 140),
                y: Double(target.y - 80),
                width: 280,
                height: 160,
                zIndex: nextZIndex(for: .markdown),
                colorHex: "#1C212E",
                strokeColorHex: activeColorHex,
                title: asset.title,
                textContent: asset.textContent
            )
            project.items.append(item)
            applyDynamicRelayoutIfEnabled(fixedIDs: [item.id])
            selectedItemIDs = [item.id]
            scheduleSave()
            onCanvasNeedsRedraw?()
        }

        if removeAfterPlace {
            removeBackpackAsset(id: id)
        }
    }

    public func placeAllBackpackAssets(atWorldPoint worldPoint: CGPoint? = nil, removeAfterPlace: Bool = true) {
        guard !backpackAssets.isEmpty else { return }
        let target = worldPoint ?? onRequestCenterWorldPoint?() ?? CGPoint(x: 240, y: 200)
        let current = backpackAssets

        var fileURLs: [URL] = []
        var nonFileAssets: [BackpackAsset] = []
        for asset in current {
            if let filename = asset.filename {
                fileURLs.append(backpackStore.fileURL(for: filename))
                if let paired = asset.pairedVideoFilename {
                    fileURLs.append(backpackStore.fileURL(for: paired))
                }
            } else {
                nonFileAssets.append(asset)
            }
        }
        if !fileURLs.isEmpty {
            importFiles(fileURLs, atWorldPoint: target)
        }
        for (i, asset) in nonFileAssets.enumerated() {
            let offsetPt = CGPoint(x: target.x + CGFloat(i) * 40, y: target.y + CGFloat(i) * 40)
            placeBackpackAsset(id: asset.id, atWorldPoint: offsetPt, removeAfterPlace: false)
        }
        if removeAfterPlace {
            clearBackpack()
        }
    }

    public func toggleWebEmbed(itemID: String) {
        updateItem(id: itemID, recordUndo: true) { item in
            guard item.kind == .webLink else { return }
            item.isWebEmbedActive.toggle()
            if item.isWebEmbedActive {
                item.width = max(item.width, 460)
                item.height = max(item.height, 340)
            } else {
                item.width = min(item.width, 320)
                item.height = 108
            }
        }
    }

    // MARK: - MCP Config Helper & Live Sync

    public func mcpConfigSnippet() -> String {
        let binPath = Bundle.main.executablePath ?? "/Applications/Aguacate.app/Contents/MacOS/Aguacate"
        return """
        {
          "mcpServers": {
            "aguacate": {
              "command": "\(binPath)",
              "args": ["--mcp"]
            }
          }
        }
        """
    }

    public func copyMCPConfigToClipboard() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(mcpConfigSnippet(), forType: .string)
        statusMessage = L10n.shared.t("mcp.copied")
    }

    public func selfPhysicalFootprintBytes() -> UInt64 {
        var rusage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &rusage) { ptr -> Int32 in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rusagePtr in
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, rusagePtr)
            }
        }
        return result == 0 ? rusage.ri_phys_footprint : 0
    }

    public func scheduleSave() {
        guard !isDemoMode else { return }
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.store.saveProject(self.project, notifyExternal: false)
                self.projects = self.store.listProjects()
            }
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    public func flushPendingSave() {
        guard !isDemoMode else { return }
        saveWorkItem?.cancel()
        saveWorkItem = nil
        store.saveProject(project, notifyExternal: false)
    }

    private func installMCPSyncObserver() {
        mcpObserver = DistributedNotificationCenter.default().addObserver(
            forName: ProjectStore.boardDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let changedID = note.object as? String
            Task { @MainActor in
                guard let self else { return }
                self.projects = self.store.listProjects()
                if let changedID, changedID == self.project.id,
                   let reloaded = self.store.loadProject(id: changedID) {
                    self.project = reloaded
                    self.onWindowStyleChanged?()
                    self.onCanvasNeedsRedraw?()
                }
            }
        }
    }

    private func syncLaunchAtLoginFromSystem() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let enabled = SMAppService.mainApp.status == .enabled
        if preferences.launchAtLogin != enabled {
            preferences.launchAtLogin = enabled
            store.savePreferences(preferences)
        }
    }

    // MARK: - Synthetic Demo Board (for clean README screenshots)

    public static func makeDemoController() -> BoardController {
        let coord = BoardController(isDemoMode: true)
        var board = BoardProject(
            name: "Product Architecture",
            backgroundMode: .color,
            backgroundColorHex: "#141720",
            backgroundOpacity: 1.0,
            gridStyle: .dots,
            viewport: CanvasViewport(offsetX: 60, offsetY: 50, zoom: 0.92)
        )

        let frameID = "frame-core"
        let noteID = "note-vision"
        let codeID = "code-mcp"
        let webID = "web-spec"
        let shapeA = "shape-canvas"
        let shapeB = "shape-media"
        let shape3D = "model-3d"

        board.items = [
            BoardItem(id: frameID, kind: .frame, x: 40, y: 40, width: 520, height: 340, zIndex: -2, colorHex: "#5B8DEF", strokeColorHex: "#5B8DEF", title: "Core Engine"),
            BoardItem(id: noteID, kind: .markdown, x: 70, y: 95, width: 220, height: 150, zIndex: 1, colorHex: "#1C212E", strokeColorHex: "#F48FB1", title: "Design Notes", textContent: "# Aguacate Space\n- 120 Hz infinite pan & zoom\n- Hover GIF / Video / Live Photo\n- Transparent PureRef mode\n- Built-in MCP server"),
            BoardItem(id: shapeA, kind: .shape, x: 330, y: 110, width: 195, height: 68, zIndex: 2, colorHex: "#242B3D", strokeColorHex: "#48DBFB", title: "Infinite Canvas", shapeKind: .roundedRect),
            BoardItem(id: shapeB, kind: .shape, x: 330, y: 230, width: 195, height: 68, zIndex: 3, colorHex: "#242B3D", strokeColorHex: "#1DD1A1", title: "Hover Media LOD", shapeKind: .pill),
            BoardItem(id: codeID, kind: .code, x: 615, y: 65, width: 325, height: 185, zIndex: 4, colorHex: "#171B26", strokeColorHex: "#A29BFE", title: "MCP Tool Call", textContent: "await mcp.call(\"add_item\", {\n  project: \"Product Architecture\",\n  kind: \"markdown\",\n  x: 620, y: 280,\n  title: \"Sprint Checklist\"\n})", codeLanguage: "typescript"),
            BoardItem(id: webID, kind: .webLink, x: 615, y: 280, width: 325, height: 105, zIndex: 5, colorHex: "#1C212E", strokeColorHex: "#FF9F43", title: "developer.apple.com", textContent: "https://developer.apple.com/documentation/appkit", urlString: "https://developer.apple.com/documentation/appkit", isWebEmbedActive: false),
            BoardItem(id: shape3D, kind: .model3D, x: 70, y: 270, width: 220, height: 85, zIndex: 6, colorHex: "#1D2230", strokeColorHex: "#FECA57", title: "3D Viewer Slot (USDZ)")
        ]

        board.connections = [
            BoardConnection(fromItemID: noteID, toItemID: shapeA, colorHex: "#F48FB1", lineWidth: 2.5, label: "gestures"),
            BoardConnection(fromItemID: shapeA, toItemID: shapeB, colorHex: "#48DBFB", lineWidth: 2.5, label: "on hover"),
            BoardConnection(fromItemID: shapeA, toItemID: codeID, colorHex: "#A29BFE", lineWidth: 2.2, style: .dashed, label: "MCP sync")
        ]

        board.strokes = [
            InkStroke(
                points: [
                    InkPoint(x: 610, y: 425, pressure: 0.35),
                    InkPoint(x: 660, y: 412, pressure: 0.65),
                    InkPoint(x: 720, y: 428, pressure: 0.85),
                    InkPoint(x: 785, y: 410, pressure: 0.70),
                    InkPoint(x: 845, y: 422, pressure: 0.40)
                ],
                colorHex: "#F48FB1",
                baseWidth: 5.0
            )
        ]

        coord.project = board
        coord.projects = [
            ProjectSummary(id: board.id, name: board.name, updatedAt: Date(), itemCount: board.items.count),
            ProjectSummary(id: "p2", name: "Reference Moodboard", updatedAt: Date().addingTimeInterval(-3600), itemCount: 18)
        ]
        return coord
    }
}
