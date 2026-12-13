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
    @Published public var preferences: AxolotlPreferences
    @Published public var activeTool: CanvasTool = .select
    @Published public var activeShapeKind: ShapeKind = .roundedRect
    @Published public var selectedItemIDs: Set<String> = []
    @Published public var selectedConnectionID: String?
    @Published public var isFullScreenSpace: Bool = false
    @Published public var statusMessage: String?

    public let store: ProjectStore
    public var onCanvasNeedsRedraw: (() -> Void)?
    public var onWindowStyleChanged: (() -> Void)?
    public var onToggleFullScreenRequested: (() -> Void)?
    public var onRequestFitAll: (() -> Void)?
    public var onRequestFocusWindow: (() -> Void)?

    private let isDemoMode: Bool
    private var undoStack: [BoardProject] = []
    private var redoStack: [BoardProject] = []
    private var saveWorkItem: DispatchWorkItem?
    private var mcpObserver: NSObjectProtocol?

    public init(store: ProjectStore = ProjectStore(), isDemoMode: Bool = false) {
        self.store = store
        self.isDemoMode = isDemoMode

        let prefs = isDemoMode ? AxolotlPreferences() : store.loadPreferences()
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
        }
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
            preferences.activeStrokeWidth = min(max(newValue, 1.0), 18.0)
            if !isDemoMode { store.savePreferences(preferences) }
        }
    }

    // MARK: - Project Switching & Appearance

    public func switchProject(id: String) {
        guard id != project.id, let loaded = store.loadProject(id: id) else { return }
        flushPendingSave()
        undoStack.removeAll()
        redoStack.removeAll()
        selectedItemIDs.removeAll()
        selectedConnectionID = nil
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
        selectedConnectionID = nil
        project = created
        preferences.activeProjectID = created.id
        if !isDemoMode { store.savePreferences(preferences) }
        projects = store.listProjects()
        onWindowStyleChanged?()
        onCanvasNeedsRedraw?()
    }

    public func renameCurrentProject(_ newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        project.name = trimmed
        scheduleSave()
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
        preferences.isFloatingPureRefMode.toggle()
        if !isDemoMode { store.savePreferences(preferences) }
        onWindowStyleChanged?()
    }

    public func updateLanguage(_ lang: AppLanguage) {
        preferences.language = lang
        L10n.shared.setLanguage(lang)
        if !isDemoMode { store.savePreferences(preferences) }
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

    public func nextZIndex(for kind: BoardItemKind) -> Int {
        if kind == .frame {
            let minZ = project.items.map(\.zIndex).min() ?? 0
            return minZ - 1
        }
        return (project.items.map(\.zIndex).max() ?? 0) + 1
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
            selectedConnectionID = nil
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
        project.connections.append(conn)
        selectedConnectionID = conn.id
        selectedItemIDs.removeAll()
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func addStroke(_ stroke: InkStroke) {
        guard stroke.points.count >= 2 else { return }
        pushUndoSnapshot()
        project.strokes.append(stroke)
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func deleteSelection() {
        guard !selectedItemIDs.isEmpty || selectedConnectionID != nil else { return }
        pushUndoSnapshot()
        if !selectedItemIDs.isEmpty {
            let removed = selectedItemIDs
            project.items.removeAll { removed.contains($0.id) }
            project.connections.removeAll {
                ( $0.fromItemID.map { removed.contains($0) } ?? false )
                || ( $0.toItemID.map { removed.contains($0) } ?? false )
            }
            selectedItemIDs.removeAll()
        }
        if let connID = selectedConnectionID {
            project.connections.removeAll { $0.id == connID }
            selectedConnectionID = nil
        }
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func duplicateSelection() {
        guard !selectedItemIDs.isEmpty else { return }
        pushUndoSnapshot()
        var newSelection = Set<String>()
        let targets = project.items.filter { selectedItemIDs.contains($0.id) }
        for item in targets {
            var dup = item
            let copy = BoardItem(
                id: UUID().uuidString,
                kind: dup.kind,
                x: dup.x + 28,
                y: dup.y + 28,
                width: dup.width,
                height: dup.height,
                zIndex: nextZIndex(for: dup.kind),
                colorHex: dup.colorHex,
                strokeColorHex: dup.strokeColorHex,
                textColorHex: dup.textColorHex,
                opacity: dup.opacity,
                title: dup.title,
                textContent: dup.textContent,
                codeLanguage: dup.codeLanguage,
                shapeKind: dup.shapeKind,
                mediaAssetFilename: dup.mediaAssetFilename,
                pairedVideoFilename: dup.pairedVideoFilename,
                mediaFormat: dup.mediaFormat,
                urlString: dup.urlString,
                isWebEmbedActive: false,
                isLocked: false
            )
            dup = copy
            project.items.append(dup)
            newSelection.insert(dup.id)
        }
        selectedItemIDs = newSelection
        scheduleSave()
        onCanvasNeedsRedraw?()
    }

    public func applyColorToSelection(_ hex: String) {
        if !selectedItemIDs.isEmpty {
            pushUndoSnapshot()
            for idx in project.items.indices where selectedItemIDs.contains(project.items[idx].id) {
                switch project.items[idx].kind {
                case .frame, .shape:
                    project.items[idx].strokeColorHex = hex
                    project.items[idx].colorHex = hex
                case .markdown, .code, .webLink:
                    project.items[idx].strokeColorHex = hex
                default:
                    project.items[idx].strokeColorHex = hex
                }
            }
            scheduleSave()
            onCanvasNeedsRedraw?()
        } else if let connID = selectedConnectionID,
                  let idx = project.connections.firstIndex(where: { $0.id == connID }) {
            pushUndoSnapshot()
            project.connections[idx].colorHex = hex
            scheduleSave()
            onCanvasNeedsRedraw?()
        }
    }

    // MARK: - Media, File & Clipboard Import

    public func importFiles(_ urls: [URL], atWorldPoint origin: CGPoint) {
        let paired = MediaClassifier.pairLivePhotos(urls: urls)
        var offset: CGFloat = 0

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

            let item = BoardItem(
                kind: entry.kind,
                x: Double(origin.x + offset - w / 2.0),
                y: Double(origin.y + offset - h / 2.0),
                width: Double(w),
                height: Double(h),
                colorHex: "#1B202C",
                strokeColorHex: activeColorHex,
                title: entry.primary.deletingPathExtension().lastPathComponent,
                mediaAssetFilename: storedName,
                pairedVideoFilename: pairedName,
                mediaFormat: entry.primary.pathExtension.uppercased()
            )
            _ = addItem(item)
            offset += 26
        }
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

        let item = BoardItem(
            kind: .image,
            x: Double(origin.x - w / 2.0),
            y: Double(origin.y - h / 2.0),
            width: Double(w),
            height: Double(h),
            colorHex: "#1B202C",
            strokeColorHex: activeColorHex,
            title: "Clipboard Image",
            mediaAssetFilename: filename,
            mediaFormat: "PNG"
        )
        _ = addItem(item)
    }

    public func addWebLink(urlString: String, atWorldPoint origin: CGPoint, embedImmediately: Bool = false) {
        var cleaned = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.lowercased().hasPrefix("http://") && !cleaned.lowercased().hasPrefix("https://") {
            cleaned = "https://\(cleaned)"
        }
        let host = URL(string: cleaned)?.host ?? cleaned
        let item = BoardItem(
            kind: .webLink,
            x: Double(origin.x - 160),
            y: Double(origin.y - 60),
            width: embedImmediately ? 480 : 310,
            height: embedImmediately ? 340 : 108,
            colorHex: "#1C212D",
            strokeColorHex: activeColorHex,
            title: host,
            textContent: cleaned,
            urlString: cleaned,
            isWebEmbedActive: embedImmediately
        )
        _ = addItem(item)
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
        let binPath = Bundle.main.executablePath ?? "/Applications/Axolotl.app/Contents/MacOS/Axolotl"
        return """
        {
          "mcpServers": {
            "axolotl": {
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
            BoardItem(id: noteID, kind: .markdown, x: 70, y: 95, width: 220, height: 150, zIndex: 1, colorHex: "#1C212E", strokeColorHex: "#F48FB1", title: "Design Notes", textContent: "# Axolotl Space\n- 120 Hz infinite pan & zoom\n- Hover GIF / Video / Live Photo\n- Transparent PureRef mode\n- Built-in MCP server"),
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
