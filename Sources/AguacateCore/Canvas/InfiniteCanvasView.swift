import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import UniformTypeIdentifiers
import WebKit

private let aguacateItemsPasteboardType = NSPasteboard.PasteboardType("com.infinition.aguacate.items")
public let aguacateBackpackPasteboardType = NSPasteboard.PasteboardType("com.infinition.aguacate.backpack")

/// Borderless transparent inline text editor mounted directly inside shapes and closed QuickShape polygons.
private final class InShapeTextView: NSTextView {
    var onCommit: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 || ((event.keyCode == 36 || event.keyCode == 76) && mods.contains(.command)) {
            onCommit?()
            return
        }
        super.keyDown(with: event)
    }
}

/// Native 120 Hz AppKit infinite canvas supporting pan/pinch-zoom, LOD images, hover GIF/Video/LivePhoto,
/// interactive WKWebView embeds with native pageZoom, world-space vector text rendering,
/// 8-point resize + rotation handles, Blender-style modal R/S/G transforms with numeric input,
/// PureRef right-click arrange/align/normalize menu, pressure-sensitive stylus strokes, drag & drop, and clipboard paste.
@MainActor
public final class InfiniteCanvasView: NSView, NSTextViewDelegate {
    public let controller: BoardController

    private var trackingArea: NSTrackingArea?
    private var isSpaceHeld = false

    // MARK: - Interaction State

    private enum HandleKind: Equatable {
        case topLeft, topRight, bottomLeft, bottomRight
        case top, bottom, left, right
        case rotate
    }

    private struct SelectionSnapshot {
        let projectBefore: BoardProject
        let itemFrames: [String: CGRect]
        let itemRotations: [String: Double]
        let connPoints: [String: (start: CGPoint, end: CGPoint)]
        let strokePoints: [String: [InkPoint]]
    }

    private enum ModalTransformKind {
        case rotate
        case scale
        case grab
    }

    private enum AxisConstraint {
        case none, x, y
    }

    private struct ModalTransformState {
        let kind: ModalTransformKind
        var axis: AxisConstraint
        let pivotWorld: CGPoint
        let startMouseWorld: CGPoint
        let startAngleRad: Double
        let startDistance: Double
        var numericBuffer: String
        var liveSummary: String
        let snapshot: SelectionSnapshot
    }

    private struct SnapCandidate {
        let itemID: String?
        let strokeID: String?
        let strokeVertexIndex: Int?
        let anchor: ConnectionAnchor
        let point: CGPoint
        let normal: CGPoint
    }

    private enum StrokeHandleKind: Equatable {
        case vertex(Int)
        case edgeMidpoint(Int)
        case resize(HandleKind)
        case rotate
    }

    private enum DragMode {
        case none
        case panning(startView: CGPoint, startViewport: CanvasViewport)
        case movingSelection(startWorld: CGPoint, snapshot: SelectionSnapshot, didRecordUndo: Bool)
        case resizingItem(id: String, handle: HandleKind, startWorld: CGPoint, initialItem: BoardItem, didRecordUndo: Bool)
        case rotatingItem(id: String, startAngleRad: Double, initialRotation: Double, didRecordUndo: Bool)
        case draggingStrokeVertex(strokeID: String, vertexIndex: Int, isSharedClosing: Bool, didRecordUndo: Bool)
        case resizingStroke(strokeID: String, handle: HandleKind, startWorld: CGPoint, initialPoints: [InkPoint], initialBounds: CGRect, didRecordUndo: Bool)
        case rotatingStroke(strokeID: String, pivotWorld: CGPoint, startAngleRad: Double, initialPoints: [InkPoint], didRecordUndo: Bool)
        case marquee(startWorld: CGPoint, currentWorld: CGPoint)
        case drawingArrow(fromItemID: String?, fromStrokeID: String?, fromStrokeVertexIndex: Int?, fromAnchor: ConnectionAnchor, startWorld: CGPoint, currentWorld: CGPoint)
        case reconnectingArrow(connID: String, isStartEnd: Bool, didRecordUndo: Bool)
        case drawingInk(points: [InkPoint], cursorWorld: CGPoint, quickSnapped: Bool, isClosedShape: Bool)
        case erasing(didRecordUndo: Bool)
        case creatingBox(kind: BoardItemKind, startWorld: CGPoint, currentWorld: CGPoint)
    }

    private struct CropSession {
        let itemID: String
        let fullWorldRect: CGRect
        var cropNorm: CGRect // normalized 0..1 inside fullWorldRect
        var activeHandle: HandleKind?
        var dragStartWorld: CGPoint
        var initialCropNorm: CGRect
    }

    private var dragMode: DragMode = .none
    private var modalTransform: ModalTransformState?
    private var cropSession: CropSession?
    private var activeArrowSnap: SnapCandidate?
    private var hoveredSnapItemID: String?
    private var hoveredSnapStrokeID: String?
    private var liveRotationBadge: (text: String, viewPoint: CGPoint)?
    private var lastMouseViewPoint: CGPoint = .zero
    private var contextMenuWorldPoint: CGPoint = .zero

    // Procreate-style trackpad 2-finger tap (Undo) / 3-finger tap (Redo) state
    private struct TrackpadTapTracker {
        var startTime: TimeInterval = 0
        var maxTouchCount: Int = 0
        var startPositions: [ObjectIdentifier: NSPoint] = [:]
        var invalidated: Bool = false
    }
    private var tapTracker: TrackpadTapTracker?
    private var pendingTapGestureWork: DispatchWorkItem?
    private var quickShapeHoldWork: DispatchWorkItem?
    private var lastInkMoveViewPoint: CGPoint = .zero

    // Hover media playback (strictly one active player at a time, zero idle CPU)
    private var hoveredItemID: String?
    private var hoverPlayerLayer: AVPlayerLayer?
    private var hoverPlayer: AVQueuePlayer?
    private var hoverLooper: AVPlayerLooper?
    private var hoverGIFTimer: DispatchSourceTimer?
    private var hoverGIFFrame: CGImage?
    private var hoverGIFFrameIndex: Int = 0
    private var hoverGIFSequence: GIFFrameSequence?

    // Embedded WKWebView overlays (created only for items with isWebEmbedActive == true)
    private var webViews: [String: WKWebView] = [:]

    // Inline editor overlay (direct in-shape typing for shapes, free text, and closed QuickShape polygons)
    private var editingItemID: String?
    private var editingStrokeID: String?
    private var inlineEditorContainer: NSView?
    private var inlineTitleField: NSTextField?
    private var inlineTextView: NSTextView?

    // Cached wallpaper background image
    private var cachedWallpaperFilename: String?
    private var cachedWallpaperImage: NSImage?

    // Cached attributed strings to avoid re-running regex/markdown parsing at 120 Hz
    private var codeHighlightCache: [String: NSAttributedString] = [:]
    private var markdownCache: [String: NSAttributedString] = [:]

    private static let codeRegexes: [(NSRegularExpression, NSColor)] = {
        let specs: [(String, NSColor)] = [
            ("\\b(func|let|var|struct|class|enum|import|return|if|else|for|while|guard|await|async|try|public|private|const|function|export|def|from)\\b", NSColor(calibratedRed: 0.96, green: 0.56, blue: 0.70, alpha: 1.0)),
            ("\"[^\"\\n]*\"", NSColor(calibratedRed: 0.58, green: 0.88, blue: 0.65, alpha: 1.0)),
            ("//[^\\n]*", NSColor(calibratedRed: 0.50, green: 0.56, blue: 0.66, alpha: 1.0)),
            ("\\b[0-9]+(\\.[0-9]+)?\\b", NSColor(calibratedRed: 0.99, green: 0.79, blue: 0.34, alpha: 1.0))
        ]
        return specs.compactMap { pattern, color in
            guard let rx = try? NSRegularExpression(pattern: pattern) else { return nil }
            return (rx, color)
        }
    }()

    public init(controller: BoardController) {
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        allowedTouchTypes = [.indirect]

        registerForDraggedTypes([
            .fileURL,
            .URL,
            .png,
            .tiff,
            .string,
            aguacateItemsPasteboardType,
            aguacateBackpackPasteboardType
        ])

        controller.onCanvasNeedsRedraw = { [weak self] in
            self?.syncWebViews()
            self?.updateHoverPlayerFrame()
            self?.needsDisplay = true
        }
        controller.onRequestFitAll = { [weak self] in
            self?.fitAllContent()
        }
        controller.onRequestFitSelection = { [weak self] in
            self?.fitSelection()
        }
        controller.onRequestBeginCrop = { [weak self] in
            self?.beginCropForSelection()
        }
        controller.onRequestBeginInlineTextEdit = { [weak self] in
            self?.beginInlineTextEditForSelection()
        }
        controller.onRequestCenterWorldPoint = { [weak self] in
            guard let self else { return CGPoint(x: 240, y: 200) }
            return CanvasMath.viewToWorld(CGPoint(x: self.bounds.midX, y: self.bounds.midY), viewport: self.controller.project.viewport)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not implemented")
    }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    public override var isOpaque: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInActiveApp, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    public override func layout() {
        super.layout()
        syncWebViews()
        updateHoverPlayerFrame()
    }

    public func stopAllHoverPlayback() {
        hoveredItemID = nil
        teardownHoverPlayback()
    }

    // MARK: - Viewport Helpers

    public func zoomBy(factor: Double, aroundViewPoint anchor: CGPoint? = nil) {
        let pt = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        controller.project.viewport = CanvasMath.zoomedViewport(
            from: controller.project.viewport,
            factor: factor,
            anchorInView: pt
        )
        controller.scheduleSave()
        syncWebViews()
        updateHoverPlayerFrame()
        needsDisplay = true
    }

    public func resetZoomTo100() {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let worldCenter = CanvasMath.viewToWorld(center, viewport: controller.project.viewport)
        controller.project.viewport = CanvasViewport(
            offsetX: Double(center.x - worldCenter.x),
            offsetY: Double(center.y - worldCenter.y),
            zoom: 1.0
        )
        controller.scheduleSave()
        syncWebViews()
        updateHoverPlayerFrame()
        needsDisplay = true
    }

    public func fitAllContent() {
        var unionRect: CGRect?
        for item in controller.project.items {
            let box = BoardLayoutEngine.worldAABB(of: item)
            unionRect = unionRect?.union(box) ?? box
        }
        for conn in controller.project.connections {
            let box = CGRect(
                x: min(conn.startX, conn.endX),
                y: min(conn.startY, conn.endY),
                width: max(2, abs(conn.endX - conn.startX)),
                height: max(2, abs(conn.endY - conn.startY))
            )
            unionRect = unionRect?.union(box) ?? box
        }
        for stroke in controller.project.strokes {
            if let box = BoardLayoutEngine.strokeBounds(stroke) {
                unionRect = unionRect?.union(box) ?? box
            }
        }
        guard let box = unionRect else {
            resetZoomTo100()
            return
        }
        controller.project.viewport = CanvasMath.fitViewport(contentBounds: box, viewSize: bounds.size)
        controller.scheduleSave()
        syncWebViews()
        updateHoverPlayerFrame()
        needsDisplay = true
    }

    public func fitSelection() {
        guard let box = selectionWorldBounds() else {
            fitAllContent()
            return
        }
        controller.project.viewport = CanvasMath.fitViewport(contentBounds: box, viewSize: bounds.size, padding: 64)
        controller.scheduleSave()
        syncWebViews()
        updateHoverPlayerFrame()
        needsDisplay = true
    }

    public func focusNextImage(step: Int) {
        let media = controller.project.items
            .filter { !$0.isHidden && ($0.kind == .image || $0.kind == .gif || $0.kind == .video || $0.kind == .livePhoto) }
            .sorted { $0.zIndex < $1.zIndex }
        guard !media.isEmpty else { return }
        let currentIdx = controller.selectedItemIDs.first.flatMap { id in media.firstIndex(where: { $0.id == id }) } ?? -1
        let nextIdx = (currentIdx + step + media.count) % media.count
        controller.selectedItemIDs = [media[nextIdx].id]
        controller.selectedConnectionIDs.removeAll()
        controller.selectedStrokeIDs.removeAll()
        fitSelection()
    }

    public func beginCropForSelection() {
        guard let item = controller.project.items.first(where: {
            controller.selectedItemIDs.contains($0.id) && !$0.isLocked && !$0.isHidden
            && ($0.kind == .image || $0.kind == .gif || $0.kind == .video || $0.kind == .livePhoto)
        }) else { return }
        stopAllHoverPlayback()
        let fullW = item.width / max(item.cropWidth, 0.05)
        let fullH = item.height / max(item.cropHeight, 0.05)
        let fullX = item.x - item.cropX * fullW
        let fullY = item.y - item.cropY * fullH
        cropSession = CropSession(
            itemID: item.id,
            fullWorldRect: CGRect(x: fullX, y: fullY, width: fullW, height: fullH),
            cropNorm: item.normalizedCropRect,
            activeHandle: nil,
            dragStartWorld: .zero,
            initialCropNorm: item.normalizedCropRect
        )
        needsDisplay = true
    }

    private func commitCropSession() {
        guard let session = cropSession,
              let idx = controller.project.items.firstIndex(where: { $0.id == session.itemID }) else {
            cropSession = nil
            return
        }
        controller.pushUndoSnapshot()
        let preservedZ = controller.project.items[idx].zIndex
        let norm = session.cropNorm
        let f = session.fullWorldRect
        controller.project.items[idx].normalizedCropRect = norm
        controller.project.items[idx].x = Double(f.minX + norm.minX * f.width)
        controller.project.items[idx].y = Double(f.minY + norm.minY * f.height)
        controller.project.items[idx].width = max(40.0, Double(norm.width * f.width))
        controller.project.items[idx].height = max(32.0, Double(norm.height * f.height))
        controller.project.items[idx].zIndex = preservedZ
        cropSession = nil
        controller.scheduleSave()
        needsDisplay = true
    }

    private func cancelCropSession() {
        cropSession = nil
        needsDisplay = true
    }

    // MARK: - Trackpad Pinch, Two-Finger Pan & Procreate 2/3-Finger Tap (Undo/Redo)

    public override func touchesBegan(with event: NSEvent) {
        let touches = event.touches(matching: .touching, in: self)
        guard !touches.isEmpty else { return }

        if tapTracker == nil {
            var starts: [ObjectIdentifier: NSPoint] = [:]
            for t in touches {
                starts[ObjectIdentifier(t.identity as AnyObject)] = t.normalizedPosition
            }
            tapTracker = TrackpadTapTracker(
                startTime: event.timestamp,
                maxTouchCount: touches.count,
                startPositions: starts,
                invalidated: false
            )
        } else if var tracker = tapTracker {
            tracker.maxTouchCount = max(tracker.maxTouchCount, touches.count)
            for t in touches {
                let key = ObjectIdentifier(t.identity as AnyObject)
                if tracker.startPositions[key] == nil {
                    tracker.startPositions[key] = t.normalizedPosition
                }
            }
            if tracker.maxTouchCount > 3 {
                tracker.invalidated = true
            }
            tapTracker = tracker
        }
    }

    public override func touchesMoved(with event: NSEvent) {
        guard var tracker = tapTracker, !tracker.invalidated else { return }
        let touches = event.touches(matching: .touching, in: self)
        for t in touches {
            let key = ObjectIdentifier(t.identity as AnyObject)
            if let origin = tracker.startPositions[key] {
                let dist = hypot(t.normalizedPosition.x - origin.x, t.normalizedPosition.y - origin.y)
                if dist > 0.042 {
                    tracker.invalidated = true
                    break
                }
            }
        }
        tapTracker = tracker
    }

    public override func touchesEnded(with event: NSEvent) {
        guard let tracker = tapTracker else { return }
        let remaining = event.touches(matching: .touching, in: self)
        guard remaining.isEmpty else { return }
        tapTracker = nil

        guard controller.preferences.procreateTapGesturesEnabled else { return }
        let duration = event.timestamp - tracker.startTime
        guard !tracker.invalidated, duration >= 0.015, duration <= 0.25, inlineEditorContainer == nil, !controller.isQuickEditorOpen else {
            return
        }

        // Delay briefly (75ms) so macOS 2-finger secondary click (`rightMouseDown` / `menu(for:)`)
        // cancels the tap gesture cleanly with zero conflict.
        let fingerCount = tracker.maxTouchCount
        pendingTapGestureWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if fingerCount == 2 {
                    if self.controller.canUndo {
                        self.controller.undo()
                        self.controller.showTemporaryStatus(L10n.shared.t("gesture.undo_tap"))
                    }
                } else if fingerCount == 3 {
                    if self.controller.canRedo {
                        self.controller.redo()
                        self.controller.showTemporaryStatus(L10n.shared.t("gesture.redo_tap"))
                    }
                }
            }
        }
        pendingTapGestureWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.075, execute: work)
    }

    private func cancelPendingTapGesture() {
        tapTracker?.invalidated = true
        pendingTapGestureWork?.cancel()
        pendingTapGestureWork = nil
    }

    public override func touchesCancelled(with event: NSEvent) {
        tapTracker = nil
        pendingTapGestureWork?.cancel()
        pendingTapGestureWork = nil
    }

    public override func magnify(with event: NSEvent) {
        tapTracker?.invalidated = true
        let anchor = convert(event.locationInWindow, from: nil)
        let factor = max(0.5, 1.0 + Double(event.magnification))
        controller.signalCanvasNavigation()
        zoomBy(factor: factor, aroundViewPoint: anchor)
    }

    public override func scrollWheel(with event: NSEvent) {
        tapTracker?.invalidated = true
        let anchor = convert(event.locationInWindow, from: nil)
        controller.signalCanvasNavigation()
        let isZoomGesture = event.modifierFlags.contains(.command)
            || event.modifierFlags.contains(.option)
            || (!event.hasPreciseScrollingDeltas && abs(event.scrollingDeltaY) > 0.01)

        if isZoomGesture {
            let delta = event.hasPreciseScrollingDeltas ? Double(event.scrollingDeltaY) * 0.008 : Double(event.scrollingDeltaY) * 0.08
            let factor = exp(delta)
            zoomBy(factor: factor, aroundViewPoint: anchor)
            return
        }

        controller.project.viewport.offsetX += Double(event.scrollingDeltaX)
        controller.project.viewport.offsetY += Double(event.scrollingDeltaY)
        syncWebViews()
        updateHoverPlayerFrame()
        needsDisplay = true
        if event.phase == .ended || event.momentumPhase == .ended {
            controller.scheduleSave()
        }
    }

    // MARK: - Keyboard Shortcuts & Blender Modal Transform (R / S / G + Numeric Input)

    public override func keyDown(with event: NSEvent) {
        if inlineEditorContainer != nil {
            if event.keyCode == 53 {
                commitInlineEditor()
                return
            }
            super.keyDown(with: event)
            return
        }

        // Handle active Interactive Crop Session first
        if cropSession != nil {
            if event.keyCode == 53 { // Esc cancels crop
                cancelCropSession()
                return
            }
            if event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 49 { // Enter/Space commits crop
                commitCropSession()
                return
            }
            return
        }

        // Handle active Blender-style modal transform first
        if modalTransform != nil {
            if handleModalTransformKeyDown(event) {
                return
            }
        }

        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Tab toggles Reading / Zen mode (hides all floating UI)
        if event.keyCode == 48 && mods.isEmpty {
            controller.toggleReadingMode()
            return
        }

        if event.keyCode == 49 && mods.isEmpty {
            isSpaceHeld = true
            NSCursor.openHand.set()
            return
        }

        if event.keyCode == 51 || event.keyCode == 117 {
            controller.deleteSelection()
            return
        }

        if event.keyCode == 53 {
            if controller.isQuickEditorOpen {
                controller.closeQuickEditor()
                return
            }
            if controller.isReadingMode {
                controller.setReadingMode(false)
                return
            }
            controller.clearSelection()
            controller.activeTool = .select
            return
        }

        if mods.contains(.command) {
            switch chars {
            case "k":
                controller.isCommandPaletteOpen.toggle()
                controller.onHUDVisibilityChanged?()
                return
            case "p":
                if mods.contains(.shift) {
                    controller.isCommandPaletteOpen.toggle()
                    controller.onHUDVisibilityChanged?()
                } else {
                    controller.arrangeSelection(.packOptimal)
                }
                return
            case "t":
                controller.toggleClickThrough()
                return
            case "z":
                if mods.contains(.shift) { controller.redo() } else { controller.undo() }
                return
            case "c":
                if mods.contains(.shift) {
                    controller.resetSelectionCrop()
                } else {
                    copySelectionToPasteboard()
                }
                return
            case "v":
                pasteFromPasteboard()
                return
            case "d":
                controller.duplicateSelection()
                return
            case "g":
                if mods.contains(.option) {
                    controller.toggleCanvasGrayscale()
                } else if mods.contains(.shift) {
                    controller.ungroupSelection()
                } else {
                    controller.groupSelection()
                }
                return
            case "]":
                if mods.contains(.shift) { controller.bringSelectionToFront() } else { controller.bringSelectionForward() }
                return
            case "[":
                if mods.contains(.shift) { controller.sendSelectionToBack() } else { controller.sendSelectionBackward() }
                return
            case "l":
                if mods.contains(.shift) {
                    controller.isLayersPanelOpen.toggle()
                    controller.onHUDVisibilityChanged?()
                    return
                }
            case "b":
                if mods.contains(.shift) {
                    controller.isBackpackOpen.toggle()
                    controller.onHUDVisibilityChanged?()
                    return
                }
            case "a":
                controller.selectAll()
                return
            case "0":
                fitAllContent()
                return
            case "1":
                resetZoomTo100()
                return
            case "=", "+":
                if mods.contains(.option) {
                    controller.adjustMasterWindowOpacity(delta: 0.1)
                } else {
                    zoomBy(factor: 1.2)
                }
                return
            case "-":
                if mods.contains(.option) {
                    controller.adjustMasterWindowOpacity(delta: -0.1)
                } else {
                    zoomBy(factor: 1.0 / 1.2)
                }
                return
            default:
                break
            }
        }

        // Shift+H / Shift+V: PureRef horizontal & vertical flip on selected items
        if mods == .shift && controller.hasSelection {
            if chars == "h" { controller.flipSelectionHorizontal(); return }
            if chars == "v" { controller.flipSelectionVertical(); return }
        }

        // Left / Right arrow keys: PureRef focus slideshow navigation across images
        if mods.isEmpty && (event.keyCode == 123 || event.keyCode == 124) && !controller.selectedItemIDs.isEmpty {
            focusNextImage(step: event.keyCode == 124 ? 1 : -1)
            return
        }

        // Enter / Return on a selected shape, free text, frame, or closed QuickShape starts typing right inside it
        if mods.isEmpty && (event.keyCode == 36 || event.keyCode == 76) && controller.hasSelection {
            if beginInlineTextEditForSelection() {
                return
            }
        }

        if mods.isEmpty {
            if chars == "i" {
                controller.pickColorWithEyedropper()
                return
            }

            // Blender-style modal transforms & PureRef quick crop/focus when something is selected
            if controller.hasSelection {
                switch chars {
                case "r":
                    beginModalTransform(.rotate)
                    return
                case "s":
                    beginModalTransform(.scale)
                    return
                case "g":
                    beginModalTransform(.grab)
                    return
                case "k":
                    beginCropForSelection()
                    return
                default:
                    break
                }
            }

            switch chars {
            case "v": controller.activeTool = .select; return
            case "h": controller.activeTool = .hand; return
            case "p": controller.activeTool = .pen; return
            case "e": controller.activeTool = .eraser; return
            case "b": controller.activeTool = .fillBucket; return
            case "a": controller.activeTool = .arrow; return
            case "f": controller.activeTool = .frame; return
            case "o": controller.activeTool = .shape; return
            case "x": controller.activeTool = .plainText; return
            case "t": controller.activeTool = .markdown; return
            case "c": controller.activeTool = .code; return
            case "l": controller.activeTool = .webLink; return
            default: break
            }
        }

        super.keyDown(with: event)
    }

    public override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            isSpaceHeld = false
            NSCursor.arrow.set()
            return
        }
        super.keyUp(with: event)
    }

    @objc public func copy(_ sender: Any?) { copySelectionToPasteboard() }
    @objc public func paste(_ sender: Any?) { pasteFromPasteboard() }
    @objc public func undo(_ sender: Any?) { controller.undo() }
    @objc public func redo(_ sender: Any?) { controller.redo() }
    @objc public override func selectAll(_ sender: Any?) { controller.selectAll() }

    // MARK: - Blender Modal Transform Engine

    private func captureSelectionSnapshot() -> SelectionSnapshot {
        var itemFrames: [String: CGRect] = [:]
        var itemRotations: [String: Double] = [:]
        for item in controller.project.items where controller.selectedItemIDs.contains(item.id) {
            itemFrames[item.id] = item.frame
            itemRotations[item.id] = item.rotationDegrees
        }
        var connPoints: [String: (start: CGPoint, end: CGPoint)] = [:]
        for conn in controller.project.connections where controller.selectedConnectionIDs.contains(conn.id) {
            connPoints[conn.id] = (CGPoint(x: conn.startX, y: conn.startY), CGPoint(x: conn.endX, y: conn.endY))
        }
        var strokePoints: [String: [InkPoint]] = [:]
        for stroke in controller.project.strokes where controller.selectedStrokeIDs.contains(stroke.id) {
            strokePoints[stroke.id] = stroke.points
        }
        return SelectionSnapshot(
            projectBefore: controller.project,
            itemFrames: itemFrames,
            itemRotations: itemRotations,
            connPoints: connPoints,
            strokePoints: strokePoints
        )
    }

    private func selectionWorldBounds() -> CGRect? {
        var unionRect: CGRect?
        for item in controller.project.items where controller.selectedItemIDs.contains(item.id) {
            let b = BoardLayoutEngine.worldAABB(of: item)
            unionRect = unionRect?.union(b) ?? b
        }
        let itemsByID = Dictionary(uniqueKeysWithValues: controller.project.items.map { ($0.id, $0) })
        for conn in controller.project.connections where controller.selectedConnectionIDs.contains(conn.id) {
            let (a, b) = resolvedEndpoints(for: conn, itemsByID: itemsByID)
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: max(1, abs(b.x - a.x)), height: max(1, abs(b.y - a.y)))
            unionRect = unionRect?.union(r) ?? r
        }
        for stroke in controller.project.strokes where controller.selectedStrokeIDs.contains(stroke.id) {
            if let b = BoardLayoutEngine.strokeBounds(stroke) {
                unionRect = unionRect?.union(b) ?? b
            }
        }
        return unionRect
    }

    private func beginModalTransform(_ kind: ModalTransformKind) {
        guard let boundsRect = selectionWorldBounds() else { return }
        let pivot = CGPoint(x: boundsRect.midX, y: boundsRect.midY)
        let mouseView = bounds.contains(lastMouseViewPoint) ? lastMouseViewPoint : CGPoint(x: bounds.midX, y: bounds.midY)
        let mouseWorld = CanvasMath.viewToWorld(mouseView, viewport: controller.project.viewport)
        let angle = atan2(Double(mouseWorld.y - pivot.y), Double(mouseWorld.x - pivot.x))
        let dist = max(20.0, hypot(Double(mouseWorld.x - pivot.x), Double(mouseWorld.y - pivot.y)))

        let snap = captureSelectionSnapshot()
        let initialSummary: String = switch kind {
        case .rotate: "\(L10n.shared.t("modal.rotate")): 0°"
        case .scale: "\(L10n.shared.t("modal.scale")): 1.00×"
        case .grab: "\(L10n.shared.t("modal.grab")): 0, 0"
        }

        modalTransform = ModalTransformState(
            kind: kind,
            axis: .none,
            pivotWorld: pivot,
            startMouseWorld: mouseWorld,
            startAngleRad: angle,
            startDistance: dist,
            numericBuffer: "",
            liveSummary: initialSummary,
            snapshot: snap
        )
        needsDisplay = true
    }

    private func handleModalTransformKeyDown(_ event: NSEvent) -> Bool {
        guard var state = modalTransform else { return false }

        // Escape cancels
        if event.keyCode == 53 {
            cancelModalTransform()
            return true
        }
        // Return / Enter / Space confirms
        if event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 49 {
            confirmModalTransform()
            return true
        }
        // Backspace edits numeric input
        if event.keyCode == 51 {
            if !state.numericBuffer.isEmpty {
                state.numericBuffer.removeLast()
                modalTransform = state
                applyModalTransformFromState(mouseWorld: CanvasMath.viewToWorld(lastMouseViewPoint, viewport: controller.project.viewport), shiftHeld: event.modifierFlags.contains(.shift))
            }
            return true
        }

        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if chars == "x" && (state.kind == .scale || state.kind == .grab) {
            state.axis = (state.axis == .x) ? .none : .x
            modalTransform = state
            applyModalTransformFromState(mouseWorld: CanvasMath.viewToWorld(lastMouseViewPoint, viewport: controller.project.viewport), shiftHeld: event.modifierFlags.contains(.shift))
            return true
        }
        if chars == "y" && (state.kind == .scale || state.kind == .grab) {
            state.axis = (state.axis == .y) ? .none : .y
            modalTransform = state
            applyModalTransformFromState(mouseWorld: CanvasMath.viewToWorld(lastMouseViewPoint, viewport: controller.project.viewport), shiftHeld: event.modifierFlags.contains(.shift))
            return true
        }

        // Numeric characters for direct entry (e.g. R 90, R -45, S 1.5, G X 100)
        if let ch = chars.first, ("0"..."9").contains(ch) || ch == "." || ch == "," || ch == "-" {
            let normalized = (ch == ",") ? "." : String(ch)
            if normalized == "-" {
                if state.numericBuffer.hasPrefix("-") {
                    state.numericBuffer.removeFirst()
                } else {
                    state.numericBuffer = "-" + state.numericBuffer
                }
            } else if normalized == "." {
                if !state.numericBuffer.contains(".") {
                    state.numericBuffer.append(".")
                }
            } else {
                state.numericBuffer.append(normalized)
            }
            modalTransform = state
            applyModalTransformFromState(mouseWorld: CanvasMath.viewToWorld(lastMouseViewPoint, viewport: controller.project.viewport), shiftHeld: event.modifierFlags.contains(.shift))
            return true
        }

        return true
    }

    private func applyModalTransformFromState(mouseWorld: CGPoint, shiftHeld: Bool) {
        guard var state = modalTransform else { return }
        let snap = state.snapshot
        let pivot = state.pivotWorld
        let parsedNumber = Double(state.numericBuffer)

        switch state.kind {
        case .rotate:
            var deltaDeg: Double
            if let num = parsedNumber {
                deltaDeg = num
            } else {
                let curAngle = atan2(Double(mouseWorld.y - pivot.y), Double(mouseWorld.x - pivot.x))
                deltaDeg = (curAngle - state.startAngleRad) * 180.0 / .pi
                if shiftHeld {
                    deltaDeg = (deltaDeg / 15.0).rounded() * 15.0
                }
            }
            let singleItemOnly = snap.itemFrames.count == 1 && snap.connPoints.isEmpty && snap.strokePoints.isEmpty
            for idx in controller.project.items.indices {
                let id = controller.project.items[idx].id
                guard let origFrame = snap.itemFrames[id], let origRot = snap.itemRotations[id], !controller.project.items[idx].isLocked else { continue }
                if singleItemOnly {
                    controller.project.items[idx].frame = origFrame
                    controller.project.items[idx].rotationDegrees = BoardLayoutEngine.normalizeAngle(origRot + deltaDeg)
                } else {
                    let origCenter = CGPoint(x: origFrame.midX, y: origFrame.midY)
                    let newCenter = BoardLayoutEngine.rotatePoint(origCenter, around: pivot, degrees: deltaDeg)
                    controller.project.items[idx].x = Double(newCenter.x) - Double(origFrame.width) / 2.0
                    controller.project.items[idx].y = Double(newCenter.y) - Double(origFrame.height) / 2.0
                    controller.project.items[idx].width = Double(origFrame.width)
                    controller.project.items[idx].height = Double(origFrame.height)
                    controller.project.items[idx].rotationDegrees = BoardLayoutEngine.normalizeAngle(origRot + deltaDeg)
                }
            }
            for idx in controller.project.connections.indices {
                let id = controller.project.connections[idx].id
                guard let orig = snap.connPoints[id] else { continue }
                if controller.project.connections[idx].fromItemID == nil && controller.project.connections[idx].fromStrokeID == nil {
                    let p = BoardLayoutEngine.rotatePoint(orig.start, around: pivot, degrees: deltaDeg)
                    controller.project.connections[idx].startX = Double(p.x)
                    controller.project.connections[idx].startY = Double(p.y)
                }
                if controller.project.connections[idx].toItemID == nil && controller.project.connections[idx].toStrokeID == nil {
                    let p = BoardLayoutEngine.rotatePoint(orig.end, around: pivot, degrees: deltaDeg)
                    controller.project.connections[idx].endX = Double(p.x)
                    controller.project.connections[idx].endY = Double(p.y)
                }
            }
            for idx in controller.project.strokes.indices {
                let id = controller.project.strokes[idx].id
                guard let origPts = snap.strokePoints[id] else { continue }
                controller.project.strokes[idx].points = origPts.map { pt in
                    let r = BoardLayoutEngine.rotatePoint(CGPoint(x: pt.x, y: pt.y), around: pivot, degrees: deltaDeg)
                    return InkPoint(x: Double(r.x), y: Double(r.y), pressure: pt.pressure)
                }
            }
            let display = state.numericBuffer.isEmpty ? String(format: "%.1f°", deltaDeg) : "\(state.numericBuffer)°"
            state.liveSummary = "\(L10n.shared.t("modal.rotate")): \(display)"

        case .scale:
            var factor: Double
            if let num = parsedNumber, num > 0.05 {
                factor = min(max(num, 0.05), 20.0)
            } else {
                let curDist = hypot(Double(mouseWorld.x - pivot.x), Double(mouseWorld.y - pivot.y))
                factor = min(max(curDist / state.startDistance, 0.1), 15.0)
                if shiftHeld {
                    factor = (factor * 20.0).rounded() / 20.0
                }
            }
            let sx = (state.axis == .y) ? 1.0 : factor
            let sy = (state.axis == .x) ? 1.0 : factor

            for idx in controller.project.items.indices {
                let id = controller.project.items[idx].id
                guard let orig = snap.itemFrames[id], !controller.project.items[idx].isLocked else { continue }
                let origCenter = CGPoint(x: orig.midX, y: orig.midY)
                let newCenterX = Double(pivot.x) + (Double(origCenter.x) - Double(pivot.x)) * sx
                let newCenterY = Double(pivot.y) + (Double(origCenter.y) - Double(pivot.y)) * sy
                let newW = max(40.0, Double(orig.width) * sx)
                let newH = max(32.0, Double(orig.height) * sy)
                controller.project.items[idx].x = newCenterX - newW / 2.0
                controller.project.items[idx].y = newCenterY - newH / 2.0
                controller.project.items[idx].width = newW
                controller.project.items[idx].height = newH
            }
            for idx in controller.project.connections.indices {
                let id = controller.project.connections[idx].id
                guard let orig = snap.connPoints[id] else { continue }
                if controller.project.connections[idx].fromItemID == nil && controller.project.connections[idx].fromStrokeID == nil {
                    controller.project.connections[idx].startX = Double(pivot.x) + (Double(orig.start.x) - Double(pivot.x)) * sx
                    controller.project.connections[idx].startY = Double(pivot.y) + (Double(orig.start.y) - Double(pivot.y)) * sy
                }
                if controller.project.connections[idx].toItemID == nil && controller.project.connections[idx].toStrokeID == nil {
                    controller.project.connections[idx].endX = Double(pivot.x) + (Double(orig.end.x) - Double(pivot.x)) * sx
                    controller.project.connections[idx].endY = Double(pivot.y) + (Double(orig.end.y) - Double(pivot.y)) * sy
                }
            }
            for idx in controller.project.strokes.indices {
                let id = controller.project.strokes[idx].id
                guard let origPts = snap.strokePoints[id] else { continue }
                controller.project.strokes[idx].points = origPts.map { pt in
                    InkPoint(
                        x: Double(pivot.x) + (pt.x - Double(pivot.x)) * sx,
                        y: Double(pivot.y) + (pt.y - Double(pivot.y)) * sy,
                        pressure: pt.pressure
                    )
                }
            }
            let axisSuffix = state.axis == .x ? " (X)" : (state.axis == .y ? " (Y)" : "")
            let valStr = state.numericBuffer.isEmpty ? String(format: "%.2f×", factor) : "\(state.numericBuffer)×"
            state.liveSummary = "\(L10n.shared.t("modal.scale"))\(axisSuffix): \(valStr)"

        case .grab:
            var dx = Double(mouseWorld.x - state.startMouseWorld.x)
            var dy = Double(mouseWorld.y - state.startMouseWorld.y)
            if let num = parsedNumber {
                switch state.axis {
                case .x: dx = num; dy = 0
                case .y: dx = 0; dy = num
                case .none: dx = num; dy = 0
                }
            } else {
                if state.axis == .x { dy = 0 }
                if state.axis == .y { dx = 0 }
            }
            applyTranslation(dx: dx, dy: dy, snapshot: snap)
            let axisSuffix = state.axis == .x ? " (X)" : (state.axis == .y ? " (Y)" : "")
            state.liveSummary = "\(L10n.shared.t("modal.grab"))\(axisSuffix): \(Int(round(dx))), \(Int(round(dy)))"
        }

        modalTransform = state
        syncWebViews()
        updateHoverPlayerFrame()
        needsDisplay = true
    }

    private func confirmModalTransform() {
        guard let state = modalTransform else { return }
        let finalProject = controller.project
        controller.project = state.snapshot.projectBefore
        controller.pushUndoSnapshot()
        controller.project = finalProject
        modalTransform = nil
        controller.scheduleSave()
        syncWebViews()
        updateHoverPlayerFrame()
        needsDisplay = true
    }

    private func cancelModalTransform() {
        guard let state = modalTransform else { return }
        controller.project = state.snapshot.projectBefore
        modalTransform = nil
        syncWebViews()
        updateHoverPlayerFrame()
        needsDisplay = true
    }

    private func applyTranslation(dx: Double, dy: Double, snapshot: SelectionSnapshot) {
        for idx in controller.project.items.indices {
            let id = controller.project.items[idx].id
            guard let orig = snapshot.itemFrames[id], !controller.project.items[idx].isLocked else { continue }
            controller.project.items[idx].x = Double(orig.origin.x) + dx
            controller.project.items[idx].y = Double(orig.origin.y) + dy
        }
        for idx in controller.project.connections.indices {
            let id = controller.project.connections[idx].id
            guard let orig = snapshot.connPoints[id] else { continue }
            if controller.project.connections[idx].fromItemID == nil && controller.project.connections[idx].fromStrokeID == nil {
                controller.project.connections[idx].startX = Double(orig.start.x) + dx
                controller.project.connections[idx].startY = Double(orig.start.y) + dy
            }
            if controller.project.connections[idx].toItemID == nil && controller.project.connections[idx].toStrokeID == nil {
                controller.project.connections[idx].endX = Double(orig.end.x) + dx
                controller.project.connections[idx].endY = Double(orig.end.y) + dy
            }
        }
        for idx in controller.project.strokes.indices {
            let id = controller.project.strokes[idx].id
            guard let origPts = snapshot.strokePoints[id] else { continue }
            controller.project.strokes[idx].points = origPts.map { pt in
                InkPoint(x: pt.x + dx, y: pt.y + dy, pressure: pt.pressure)
            }
        }
    }

    // MARK: - Copy / Paste

    public func copySelectionToPasteboard() {
        let selected = controller.project.items.filter { controller.selectedItemIDs.contains($0.id) }
        guard !selected.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        if let data = try? JSONEncoder().encode(selected) {
            pb.setData(data, forType: aguacateItemsPasteboardType)
        }
        if selected.count == 1, let first = selected.first {
            if !first.textContent.isEmpty {
                pb.setString(first.textContent, forType: .string)
            } else if let urlStr = first.urlString {
                pb.setString(urlStr, forType: .string)
            }
        }
    }

    public func pasteFromPasteboard(atWorldPoint explicitWorld: CGPoint? = nil) {
        let pb = NSPasteboard.general
        let anchorView = bounds.contains(lastMouseViewPoint) ? lastMouseViewPoint : CGPoint(x: bounds.midX, y: bounds.midY)
        let worldPt = explicitWorld ?? CanvasMath.viewToWorld(anchorView, viewport: controller.project.viewport)

        if let data = pb.data(forType: aguacateItemsPasteboardType),
           let decoded = try? JSONDecoder().decode([BoardItem].self, from: data),
           !decoded.isEmpty {
            controller.pushUndoSnapshot()
            var newSelection = Set<String>()
            for item in decoded {
                let copy = BoardItem(
                    id: UUID().uuidString,
                    kind: item.kind,
                    x: item.x + 32,
                    y: item.y + 32,
                    width: item.width,
                    height: item.height,
                    rotationDegrees: item.rotationDegrees,
                    zIndex: controller.nextZIndex(for: item.kind),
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
                    isWebEmbedActive: false
                )
                controller.project.items.append(copy)
                newSelection.insert(copy.id)
            }
            controller.selectedItemIDs = newSelection
            controller.selectedConnectionIDs.removeAll()
            controller.selectedStrokeIDs.removeAll()
            controller.scheduleSave()
            needsDisplay = true
            return
        }

        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            controller.importFiles(urls, atWorldPoint: worldPt)
            return
        }

        if let img = NSImage(pasteboard: pb), img.size.width > 1 {
            controller.importClipboardImage(img, atWorldPoint: worldPt)
            return
        }

        if let str = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
            if let url = URL(string: str), let scheme = url.scheme?.lowercased(), (scheme == "http" || scheme == "https") {
                controller.addWebLink(urlString: str, atWorldPoint: worldPt, embedImmediately: false)
            } else {
                let looksLikeCode = str.contains("{") && str.contains("}") && str.contains("\n")
                let item = BoardItem(
                    kind: looksLikeCode ? .code : .markdown,
                    x: Double(worldPt.x - 140),
                    y: Double(worldPt.y - 80),
                    width: 280,
                    height: max(120, min(320, Double(str.components(separatedBy: .newlines).count * 18 + 64))),
                    colorHex: looksLikeCode ? "#171B26" : "#1C212E",
                    strokeColorHex: controller.activeColorHex,
                    title: looksLikeCode ? "Snippet" : "Note",
                    textContent: str,
                    codeLanguage: looksLikeCode ? "swift" : ""
                )
                _ = controller.addItem(item)
            }
        }
    }

    // MARK: - Drag & Drop

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let dropView = convert(sender.draggingLocation, from: nil)
        let worldPt = CanvasMath.viewToWorld(dropView, viewport: controller.project.viewport)
        let pb = sender.draggingPasteboard

        // Dragged straight out of Aguacate's Asset Backpack pool onto exact cursor world point
        if let assetID = pb.string(forType: aguacateBackpackPasteboardType), !assetID.isEmpty {
            controller.placeBackpackAsset(id: assetID, atWorldPoint: worldPt, removeAfterPlace: true)
            return true
        }

        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            controller.importFiles(urls, atWorldPoint: worldPt)
            return true
        }

        if let img = NSImage(pasteboard: pb), img.size.width > 1 {
            controller.importClipboardImage(img, atWorldPoint: worldPt)
            return true
        }

        if let str = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
            if str.lowercased().hasPrefix("http://") || str.lowercased().hasPrefix("https://") {
                controller.addWebLink(urlString: str, atWorldPoint: worldPt)
            } else {
                let item = BoardItem(
                    kind: .markdown,
                    x: Double(worldPt.x - 130),
                    y: Double(worldPt.y - 70),
                    width: 260,
                    height: 150,
                    colorHex: "#1C212E",
                    strokeColorHex: controller.activeColorHex,
                    title: "Note",
                    textContent: str
                )
                _ = controller.addItem(item)
            }
            return true
        }

        return false
    }

    // MARK: - PureRef-Style Right-Click Context Menu

    public override func menu(for event: NSEvent) -> NSMenu? {
        cancelPendingTapGesture()
        if modalTransform != nil {
            cancelModalTransform()
            return nil
        }

        let viewPt = convert(event.locationInWindow, from: nil)
        let worldPt = CanvasMath.viewToWorld(viewPt, viewport: controller.project.viewport)
        contextMenuWorldPoint = worldPt

        // If right-clicking an unselected item, select it immediately (standard PureRef / macOS behavior)
        if let hit = topItem(at: worldPt) {
            if !controller.selectedItemIDs.contains(hit.id) {
                controller.selectedItemIDs = [hit.id]
                controller.selectedConnectionIDs.removeAll()
                controller.selectedStrokeIDs.removeAll()
                needsDisplay = true
            }
        } else if let conn = connectionHit(atWorldPoint: worldPt) {
            if !controller.selectedConnectionIDs.contains(conn.id) {
                controller.selectedConnectionIDs = [conn.id]
                controller.selectedItemIDs.removeAll()
                controller.selectedStrokeIDs.removeAll()
                needsDisplay = true
            }
        } else if let stroke = strokeHit(atWorldPoint: worldPt) {
            if !controller.selectedStrokeIDs.contains(stroke.id) {
                controller.selectedStrokeIDs = [stroke.id]
                controller.selectedItemIDs.removeAll()
                controller.selectedConnectionIDs.removeAll()
                needsDisplay = true
            }
        }

        let l10n = L10n.shared
        let menu = NSMenu()
        let itemCount = controller.selectedItemIDs.count

        if itemCount >= 2 {
            // Align submenu
            let alignItem = NSMenuItem(title: l10n.t("ctx.align"), action: nil, keyEquivalent: "")
            let alignSub = NSMenu()
            alignSub.addItem(makeMenuItem(l10n.t("ctx.align_left"), action: #selector(ctxAlignLeft)))
            alignSub.addItem(makeMenuItem(l10n.t("ctx.align_center_h"), action: #selector(ctxAlignCenterH)))
            alignSub.addItem(makeMenuItem(l10n.t("ctx.align_right"), action: #selector(ctxAlignRight)))
            alignSub.addItem(.separator())
            alignSub.addItem(makeMenuItem(l10n.t("ctx.align_top"), action: #selector(ctxAlignTop)))
            alignSub.addItem(makeMenuItem(l10n.t("ctx.align_center_v"), action: #selector(ctxAlignCenterV)))
            alignSub.addItem(makeMenuItem(l10n.t("ctx.align_bottom"), action: #selector(ctxAlignBottom)))
            if itemCount >= 3 {
                alignSub.addItem(.separator())
                alignSub.addItem(makeMenuItem(l10n.t("ctx.distribute_h"), action: #selector(ctxDistributeH)))
                alignSub.addItem(makeMenuItem(l10n.t("ctx.distribute_v"), action: #selector(ctxDistributeV)))
            }
            alignItem.submenu = alignSub
            menu.addItem(alignItem)

            // Arrange submenu (PureRef style)
            let arrangeItem = NSMenuItem(title: l10n.t("ctx.arrange"), action: nil, keyEquivalent: "")
            let arrangeSub = NSMenu()
            arrangeSub.addItem(makeMenuItem(l10n.t("ctx.arrange_pack"), action: #selector(ctxArrangePack)))
            arrangeSub.addItem(.separator())
            arrangeSub.addItem(makeMenuItem(l10n.t("ctx.arrange_horizontal"), action: #selector(ctxArrangeHorizontal)))
            arrangeSub.addItem(makeMenuItem(l10n.t("ctx.arrange_vertical"), action: #selector(ctxArrangeVertical)))
            arrangeSub.addItem(makeMenuItem(l10n.t("ctx.arrange_grid"), action: #selector(ctxArrangeGrid)))
            arrangeSub.addItem(.separator())
            arrangeSub.addItem(makeMenuItem(l10n.t("ctx.arrange_name"), action: #selector(ctxArrangeByName)))
            arrangeSub.addItem(makeMenuItem(l10n.t("ctx.arrange_order"), action: #selector(ctxArrangeByOrder)))
            arrangeItem.submenu = arrangeSub
            menu.addItem(arrangeItem)

            // Normalize submenu (PureRef style)
            let normItem = NSMenuItem(title: l10n.t("ctx.normalize"), action: nil, keyEquivalent: "")
            let normSub = NSMenu()
            normSub.addItem(makeMenuItem(l10n.t("ctx.normalize_width"), action: #selector(ctxNormalizeWidth)))
            normSub.addItem(makeMenuItem(l10n.t("ctx.normalize_height"), action: #selector(ctxNormalizeHeight)))
            normSub.addItem(makeMenuItem(l10n.t("ctx.normalize_area"), action: #selector(ctxNormalizeArea)))
            normItem.submenu = normSub
            menu.addItem(normItem)

            menu.addItem(.separator())
        }

        if controller.hasSelection {
            // Transform submenu (Blender shortcuts + quick 90° rotations)
            let tfItem = NSMenuItem(title: l10n.t("ctx.transform"), action: nil, keyEquivalent: "")
            let tfSub = NSMenu()
            tfSub.addItem(makeMenuItem(l10n.t("ctx.rotate_cw"), action: #selector(ctxRotateCW)))
            tfSub.addItem(makeMenuItem(l10n.t("ctx.rotate_ccw"), action: #selector(ctxRotateCCW)))
            tfSub.addItem(makeMenuItem(l10n.t("ctx.rotate_180"), action: #selector(ctxRotate180)))
            tfSub.addItem(makeMenuItem(l10n.t("ctx.rotate_reset"), action: #selector(ctxRotateReset)))
            tfSub.addItem(.separator())
            tfSub.addItem(makeMenuItem(l10n.t("ctx.modal_rotate"), action: #selector(ctxStartRotate)))
            tfSub.addItem(makeMenuItem(l10n.t("ctx.modal_scale"), action: #selector(ctxStartScale)))
            tfSub.addItem(makeMenuItem(l10n.t("ctx.modal_grab"), action: #selector(ctxStartGrab)))
            tfItem.submenu = tfSub
            menu.addItem(tfItem)

            if itemCount >= 1 {
                let hasMediaSelected = controller.project.items.contains {
                    controller.selectedItemIDs.contains($0.id)
                    && ($0.kind == .image || $0.kind == .gif || $0.kind == .video || $0.kind == .livePhoto)
                }
                if hasMediaSelected {
                    let imgItem = NSMenuItem(title: l10n.t("ctx.image"), action: nil, keyEquivalent: "")
                    let imgSub = NSMenu()
                    imgSub.addItem(makeMenuItem(l10n.t("ctx.crop"), action: #selector(ctxBeginCrop)))
                    imgSub.addItem(makeMenuItem(l10n.t("ctx.reset_crop"), action: #selector(ctxResetCrop)))
                    imgSub.addItem(.separator())
                    imgSub.addItem(makeMenuItem(l10n.t("ctx.flip_h"), action: #selector(ctxFlipH)))
                    imgSub.addItem(makeMenuItem(l10n.t("ctx.flip_v"), action: #selector(ctxFlipV)))
                    imgSub.addItem(.separator())
                    imgSub.addItem(makeMenuItem(l10n.t("ctx.grayscale_item"), action: #selector(ctxGrayscaleItem)))
                    imgSub.addItem(makeMenuItem(l10n.t("ctx.grayscale_canvas"), action: #selector(ctxGrayscaleCanvas)))
                    imgSub.addItem(.separator())
                    imgSub.addItem(makeMenuItem(l10n.t("ctx.focus_selection"), action: #selector(ctxFocusSelection)))
                    imgSub.addItem(makeMenuItem(l10n.t("ctx.eyedropper"), action: #selector(ctxEyedropper)))
                    imgSub.addItem(.separator())
                    imgSub.addItem(makeMenuItem("\(l10n.t("ctx.opacity")) 100%", action: #selector(ctxOpacity100)))
                    imgSub.addItem(makeMenuItem("\(l10n.t("ctx.opacity")) 75%", action: #selector(ctxOpacity75)))
                    imgSub.addItem(makeMenuItem("\(l10n.t("ctx.opacity")) 50%", action: #selector(ctxOpacity50)))
                    imgSub.addItem(makeMenuItem("\(l10n.t("ctx.opacity")) 25%", action: #selector(ctxOpacity25)))
                    imgItem.submenu = imgSub
                    menu.addItem(imgItem)
                }

                let orderItem = NSMenuItem(title: l10n.t("ctx.order"), action: nil, keyEquivalent: "")
                let orderSub = NSMenu()
                orderSub.addItem(makeMenuItem(l10n.t("ctx.bring_front"), action: #selector(ctxBringFront)))
                orderSub.addItem(makeMenuItem(l10n.t("ctx.bring_forward"), action: #selector(ctxBringForward)))
                orderSub.addItem(makeMenuItem(l10n.t("ctx.send_backward"), action: #selector(ctxSendBackward)))
                orderSub.addItem(makeMenuItem(l10n.t("ctx.send_back"), action: #selector(ctxSendBack)))
                if itemCount >= 1 {
                    orderSub.addItem(.separator())
                    if itemCount >= 2 {
                        orderSub.addItem(makeMenuItem(l10n.t("ctx.group"), action: #selector(ctxGroup)))
                    }
                    let hasGrouped = controller.project.items.contains { controller.selectedItemIDs.contains($0.id) && $0.groupID != nil }
                    if hasGrouped {
                        orderSub.addItem(makeMenuItem(l10n.t("ctx.ungroup"), action: #selector(ctxUngroup)))
                    }
                    orderSub.addItem(.separator())
                    let hasUnlocked = controller.project.items.contains { controller.selectedItemIDs.contains($0.id) && !$0.isLocked }
                    orderSub.addItem(makeMenuItem(hasUnlocked ? l10n.t("ctx.lock") : l10n.t("ctx.unlock"), action: #selector(ctxToggleLock)))
                    orderSub.addItem(makeMenuItem(l10n.t("ctx.hide"), action: #selector(ctxHide)))
                }
                orderItem.submenu = orderSub
                menu.addItem(orderItem)
            } else {
                // Allow layer Z-ordering for drawn shapes/polygons (InkStroke) and arrows too
                let orderItem = NSMenuItem(title: l10n.t("ctx.order"), action: nil, keyEquivalent: "")
                let orderSub = NSMenu()
                orderSub.addItem(makeMenuItem(l10n.t("ctx.bring_front"), action: #selector(ctxBringFront)))
                orderSub.addItem(makeMenuItem(l10n.t("ctx.bring_forward"), action: #selector(ctxBringForward)))
                orderSub.addItem(makeMenuItem(l10n.t("ctx.send_backward"), action: #selector(ctxSendBackward)))
                orderSub.addItem(makeMenuItem(l10n.t("ctx.send_back"), action: #selector(ctxSendBack)))
                orderItem.submenu = orderSub
                menu.addItem(orderItem)
            }

            addPluginsSubmenu(to: menu, l10n: l10n)

            menu.addItem(.separator())
            menu.addItem(makeMenuItem(l10n.t("ctx.duplicate"), action: #selector(ctxDuplicate)))
            menu.addItem(makeMenuItem(l10n.t("ctx.copy"), action: #selector(copy(_:))))
            menu.addItem(makeMenuItem(l10n.t("ctx.delete"), action: #selector(ctxDelete)))
        } else {
            menu.addItem(makeMenuItem(l10n.t("ctx.paste_here"), action: #selector(ctxPasteHere)))
            menu.addItem(.separator())
            menu.addItem(makeMenuItem(l10n.t("ctx.select_all"), action: #selector(selectAll(_:))))
            menu.addItem(makeMenuItem(l10n.t("zoom.fit"), action: #selector(ctxFitAll)))
            menu.addItem(makeMenuItem(l10n.t("ctx.grayscale_canvas"), action: #selector(ctxGrayscaleCanvas)))
            menu.addItem(makeMenuItem(l10n.t("ctx.eyedropper"), action: #selector(ctxEyedropper)))
            let dynItem = makeMenuItem(l10n.t("pureref.dynamic_relayout"), action: #selector(ctxToggleDynamicRelayout))
            dynItem.state = controller.preferences.dynamicRelayoutOnDrop ? .on : .off
            menu.addItem(dynItem)
            menu.addItem(makeMenuItem(l10n.t("ctx.optimize_pack"), action: #selector(ctxOptimizePack)))
            if controller.project.items.contains(where: \.isHidden) {
                menu.addItem(makeMenuItem(l10n.t("ctx.show_all_hidden"), action: #selector(ctxShowAllHidden)))
            }
            addPluginsSubmenu(to: menu, l10n: l10n)
        }

        return menu
    }

    private func addPluginsSubmenu(to menu: NSMenu, l10n: L10n) {
        let pluginItem = NSMenuItem(title: l10n.t("plugins.title"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        var addedCommands = 0
        for plugin in controller.plugins {
            for cmd in plugin.manifest.commands where cmd.triggers.contains(.contextMenu) {
                let item = NSMenuItem(title: "\(plugin.manifest.name): \(cmd.title)", action: #selector(ctxRunPlugin(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = [plugin.id, cmd.id]
                sub.addItem(item)
                addedCommands += 1
            }
        }
        if addedCommands > 0 {
            sub.addItem(.separator())
        }
        sub.addItem(makeMenuItem(l10n.t("plugins.open_folder"), action: #selector(ctxOpenPluginsFolder)))
        pluginItem.submenu = sub
        menu.addItem(pluginItem)
    }

    private func makeMenuItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func ctxAlignLeft() { controller.alignSelection(.left) }
    @objc private func ctxAlignCenterH() { controller.alignSelection(.centerH) }
    @objc private func ctxAlignRight() { controller.alignSelection(.right) }
    @objc private func ctxAlignTop() { controller.alignSelection(.top) }
    @objc private func ctxAlignCenterV() { controller.alignSelection(.centerV) }
    @objc private func ctxAlignBottom() { controller.alignSelection(.bottom) }
    @objc private func ctxDistributeH() { controller.distributeSelection(.horizontal) }
    @objc private func ctxDistributeV() { controller.distributeSelection(.vertical) }
    @objc private func ctxArrangePack() { controller.arrangeSelection(.packOptimal) }
    @objc private func ctxArrangeHorizontal() { controller.arrangeSelection(.horizontal) }
    @objc private func ctxArrangeVertical() { controller.arrangeSelection(.vertical) }
    @objc private func ctxArrangeGrid() { controller.arrangeSelection(.grid) }
    @objc private func ctxArrangeByName() { controller.arrangeSelection(.byName) }
    @objc private func ctxArrangeByOrder() { controller.arrangeSelection(.byOrder) }
    @objc private func ctxNormalizeWidth() { controller.normalizeSelection(.sameWidth) }
    @objc private func ctxNormalizeHeight() { controller.normalizeSelection(.sameHeight) }
    @objc private func ctxNormalizeArea() { controller.normalizeSelection(.sameArea) }
    @objc private func ctxRotateCW() { controller.rotateSelection(byDegrees: 90) }
    @objc private func ctxRotateCCW() { controller.rotateSelection(byDegrees: -90) }
    @objc private func ctxRotate180() { controller.rotateSelection(byDegrees: 180) }
    @objc private func ctxRotateReset() { controller.resetSelectionRotation() }
    @objc private func ctxStartRotate() { beginModalTransform(.rotate) }
    @objc private func ctxStartScale() { beginModalTransform(.scale) }
    @objc private func ctxStartGrab() { beginModalTransform(.grab) }
    @objc private func ctxBringFront() { controller.bringSelectionToFront() }
    @objc private func ctxBringForward() { controller.bringSelectionForward() }
    @objc private func ctxSendBackward() { controller.sendSelectionBackward() }
    @objc private func ctxSendBack() { controller.sendSelectionToBack() }
    @objc private func ctxGroup() { controller.groupSelection() }
    @objc private func ctxUngroup() { controller.ungroupSelection() }
    @objc private func ctxHide() { controller.hideSelection() }
    @objc private func ctxShowAllHidden() { controller.showAllHiddenItems() }
    @objc private func ctxToggleLock() { controller.toggleLockSelection() }
    @objc private func ctxBeginCrop() { beginCropForSelection() }
    @objc private func ctxResetCrop() { controller.resetSelectionCrop() }
    @objc private func ctxFlipH() { controller.flipSelectionHorizontal() }
    @objc private func ctxFlipV() { controller.flipSelectionVertical() }
    @objc private func ctxGrayscaleItem() { controller.toggleSelectionGrayscale() }
    @objc private func ctxGrayscaleCanvas() { controller.toggleCanvasGrayscale() }
    @objc private func ctxFocusSelection() { fitSelection() }
    @objc private func ctxEyedropper() { controller.pickColorWithEyedropper() }
    @objc private func ctxOpacity100() { controller.setSelectionOpacity(1.0) }
    @objc private func ctxOpacity75() { controller.setSelectionOpacity(0.75) }
    @objc private func ctxOpacity50() { controller.setSelectionOpacity(0.50) }
    @objc private func ctxOpacity25() { controller.setSelectionOpacity(0.25) }
    @objc private func ctxToggleDynamicRelayout() { controller.toggleDynamicRelayoutOnDrop() }
    @objc private func ctxOptimizePack() { controller.optimizeBoardStorageAndPack() }
    @objc private func ctxOpenPluginsFolder() { controller.openPluginsFolder() }
    @objc private func ctxRunPlugin(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        controller.runPluginCommand(pluginID: pair[0], commandID: pair[1])
    }
    @objc private func ctxDuplicate() { controller.duplicateSelection() }
    @objc private func ctxDelete() { controller.deleteSelection() }
    @objc private func ctxPasteHere() { pasteFromPasteboard(atWorldPoint: contextMenuWorldPoint) }
    @objc private func ctxFitAll() { fitAllContent() }

    // MARK: - Mouse & Stylus Input

    public override func mouseMoved(with event: NSEvent) {
        let viewPt = convert(event.locationInWindow, from: nil)
        lastMouseViewPoint = viewPt
        let worldPt = CanvasMath.viewToWorld(viewPt, viewport: controller.project.viewport)

        if modalTransform != nil {
            applyModalTransformFromState(mouseWorld: worldPt, shiftHeld: event.modifierFlags.contains(.shift))
            return
        }

        // Highlight magnetic side/vertex anchors while Arrow tool is active (items AND drawn polygons/shapes)
        if controller.activeTool == .arrow {
            let snap = findMagneticSnap(atWorldPoint: worldPt, excludingItemID: nil, excludingStrokeID: nil)
            activeArrowSnap = snap
            hoveredSnapItemID = snap?.itemID ?? topItem(at: worldPt)?.id
            hoveredSnapStrokeID = snap?.strokeID ?? strokeHit(atWorldPoint: worldPt)?.id
            needsDisplay = true
        } else if activeArrowSnap != nil || hoveredSnapItemID != nil || hoveredSnapStrokeID != nil {
            activeArrowSnap = nil
            hoveredSnapItemID = nil
            hoveredSnapStrokeID = nil
            needsDisplay = true
        }

        // Repaint cursor ring when Eraser or Lazy Mouse Pen is active
        if controller.activeTool == .eraser || (controller.activeTool == .pen && controller.preferences.lazyMouseEnabled) {
            needsDisplay = true
        }

        updateCursor(atViewPoint: viewPt)
        updateHoverMediaTarget(atWorldPoint: worldPt)
    }

    public override func mouseExited(with event: NSEvent) {
        stopAllHoverPlayback()
    }

    public override func rightMouseDown(with event: NSEvent) {
        cancelPendingTapGesture()
        controller.dismissTransientPopovers()
        if modalTransform != nil {
            cancelModalTransform()
            return
        }
        super.rightMouseDown(with: event)
    }

    public override func rightMouseUp(with event: NSEvent) {
        cancelPendingTapGesture()
        super.rightMouseUp(with: event)
    }

    public override func otherMouseDown(with event: NSEvent) {
        let viewPt = convert(event.locationInWindow, from: nil)
        dragMode = .panning(startView: viewPt, startViewport: controller.project.viewport)
        NSCursor.closedHand.set()
    }

    public override func otherMouseDragged(with event: NSEvent) {
        guard case .panning(let startView, let startVP) = dragMode else { return }
        let viewPt = convert(event.locationInWindow, from: nil)
        controller.project.viewport.offsetX = startVP.offsetX + Double(viewPt.x - startView.x)
        controller.project.viewport.offsetY = startVP.offsetY + Double(viewPt.y - startView.y)
        syncWebViews()
        updateHoverPlayerFrame()
        needsDisplay = true
    }

    public override func otherMouseUp(with event: NSEvent) {
        if case .panning = dragMode {
            dragMode = .none
            NSCursor.arrow.set()
            controller.scheduleSave()
        }
    }

    public override func mouseDown(with event: NSEvent) {
        cancelPendingTapGesture()
        window?.makeFirstResponder(self)

        // Interactive Crop Mode click handling
        if var session = cropSession {
            let viewPt = convert(event.locationInWindow, from: nil)
            let worldPt = CanvasMath.viewToWorld(viewPt, viewport: controller.project.viewport)
            if event.clickCount == 2 {
                commitCropSession()
                return
            }
            if let handle = hitTestCropHandle(session: session, atViewPoint: viewPt) {
                session.activeHandle = handle
                session.dragStartWorld = worldPt
                session.initialCropNorm = session.cropNorm
                cropSession = session
                return
            }
            let cropWorld = cropWorldRect(for: session)
            if cropWorld.contains(worldPt) {
                // Dragging inside crop rect moves the crop window
                session.activeHandle = .rotate // sentinel for moving crop window
                session.dragStartWorld = worldPt
                session.initialCropNorm = session.cropNorm
                cropSession = session
                return
            }
            // Clicking outside full image commits crop cleanly (intuitive Mac + iPad UX)
            if !session.fullWorldRect.contains(worldPt) {
                commitCropSession()
                return
            }
            return
        }

        // Left-click confirms active Blender modal transform
        if modalTransform != nil {
            confirmModalTransform()
            return
        }

        if controller.isQuickEditorOpen {
            controller.closeQuickEditor()
        }
        controller.dismissTransientPopovers()
        if inlineEditorContainer != nil {
            commitInlineEditor()
        }

        let viewPt = convert(event.locationInWindow, from: nil)
        lastMouseViewPoint = viewPt
        let worldPt = CanvasMath.viewToWorld(viewPt, viewport: controller.project.viewport)

        if isSpaceHeld || controller.activeTool == .hand {
            dragMode = .panning(startView: viewPt, startViewport: controller.project.viewport)
            NSCursor.closedHand.set()
            return
        }

        if controller.activeTool == .pen {
            let p = Double(event.pressure > 0.01 ? event.pressure : 0.5)
            lastInkMoveViewPoint = viewPt
            dragMode = .drawingInk(
                points: [InkPoint(x: Double(worldPt.x), y: Double(worldPt.y), pressure: p)],
                cursorWorld: worldPt,
                quickSnapped: false,
                isClosedShape: false
            )
            scheduleQuickShapeHoldTimer()
            needsDisplay = true
            return
        }

        if controller.activeTool == .eraser {
            let worldR = CGFloat(controller.preferences.eraserRadius) / max(CGFloat(controller.project.viewport.zoom), 0.25)
            let hit = controller.eraseStrokes(atWorldPoint: worldPt, worldRadius: worldR, recordUndo: true)
            dragMode = .erasing(didRecordUndo: hit)
            needsDisplay = true
            return
        }

        if controller.activeTool == .fillBucket {
            handleFillBucketClick(atWorldPoint: worldPt)
            return
        }

        if controller.activeTool == .arrow {
            if let snap = findMagneticSnap(atWorldPoint: worldPt, excludingItemID: nil, excludingStrokeID: nil) {
                dragMode = .drawingArrow(
                    fromItemID: snap.itemID,
                    fromStrokeID: snap.strokeID,
                    fromStrokeVertexIndex: snap.strokeVertexIndex,
                    fromAnchor: snap.anchor,
                    startWorld: snap.point,
                    currentWorld: snap.point
                )
                activeArrowSnap = snap
                hoveredSnapItemID = snap.itemID
                hoveredSnapStrokeID = snap.strokeID
            } else if let hitStroke = strokeHit(atWorldPoint: worldPt) {
                let nearest = nearestStrokeAnchor(for: hitStroke, to: worldPt)
                dragMode = .drawingArrow(
                    fromItemID: nil,
                    fromStrokeID: hitStroke.id,
                    fromStrokeVertexIndex: nearest.vertexIndex,
                    fromAnchor: nearest.anchor,
                    startWorld: nearest.point,
                    currentWorld: nearest.point
                )
                hoveredSnapStrokeID = hitStroke.id
            } else if let hitItem = topItem(at: worldPt) {
                let nearest = BoardLayoutEngine.nearestAnchor(for: hitItem, to: worldPt)
                dragMode = .drawingArrow(
                    fromItemID: hitItem.id,
                    fromStrokeID: nil,
                    fromStrokeVertexIndex: nil,
                    fromAnchor: nearest.anchor,
                    startWorld: nearest.point,
                    currentWorld: nearest.point
                )
                hoveredSnapItemID = hitItem.id
            } else {
                dragMode = .drawingArrow(
                    fromItemID: nil,
                    fromStrokeID: nil,
                    fromStrokeVertexIndex: nil,
                    fromAnchor: .auto,
                    startWorld: worldPt,
                    currentWorld: worldPt
                )
            }
            needsDisplay = true
            return
        }

        switch controller.activeTool {
        case .frame:
            dragMode = .creatingBox(kind: .frame, startWorld: worldPt, currentWorld: worldPt)
            return
        case .shape:
            dragMode = .creatingBox(kind: .shape, startWorld: worldPt, currentWorld: worldPt)
            return
        case .plainText:
            let item = BoardItem(
                kind: .plainText,
                x: Double(worldPt.x - 110),
                y: Double(worldPt.y - 24),
                width: 240,
                height: 64,
                colorHex: "#000000",
                strokeColorHex: "#F3F5F9",
                textColorHex: controller.activeColorHex,
                title: "",
                textContent: L10n.shared.t("item.plaintext_default_body")
            )
            let created = controller.addItem(item)
            controller.activeTool = .select
            beginInlineEditing(item: created)
            return
        case .markdown:
            let item = BoardItem(
                kind: .markdown,
                x: Double(worldPt.x - 135),
                y: Double(worldPt.y - 80),
                width: 270,
                height: 165,
                colorHex: "#1C212E",
                strokeColorHex: controller.activeColorHex,
                title: L10n.shared.t("item.markdown_default_title"),
                textContent: L10n.shared.t("item.markdown_default_body")
            )
            let created = controller.addItem(item)
            controller.activeTool = .select
            beginInlineEditing(item: created)
            return
        case .code:
            let item = BoardItem(
                kind: .code,
                x: Double(worldPt.x - 160),
                y: Double(worldPt.y - 90),
                width: 320,
                height: 180,
                colorHex: "#171B26",
                strokeColorHex: controller.activeColorHex,
                title: L10n.shared.t("item.code_default_title"),
                textContent: "func hello() {\n    print(\"Aguacate\")\n}",
                codeLanguage: "swift"
            )
            let created = controller.addItem(item)
            controller.activeTool = .select
            beginInlineEditing(item: created)
            return
        case .webLink:
            let item = BoardItem(
                kind: .webLink,
                x: Double(worldPt.x - 160),
                y: Double(worldPt.y - 55),
                width: 320,
                height: 108,
                colorHex: "#1C212E",
                strokeColorHex: controller.activeColorHex,
                title: "apple.com",
                textContent: "https://developer.apple.com",
                urlString: "https://developer.apple.com",
                isWebEmbedActive: false
            )
            let created = controller.addItem(item)
            controller.activeTool = .select
            beginInlineEditing(item: created)
            return
        case .select, .hand, .pen, .eraser, .fillBucket, .arrow:
            break
        }

        // PRIORITY 0: Hit-test start/end handles on selected diagram arrows so users can re-snap them anytime
        if let (connID, isStartEnd) = hitTestSelectedArrowEndpoint(atViewPoint: viewPt) {
            dragMode = .reconnectingArrow(connID: connID, isStartEnd: isStartEnd, didRecordUndo: false)
            needsDisplay = true
            return
        }

        // PRIORITY 1: Hit-test resize & rotation handles on selected items FIRST
        // (handles extend outside item bounds so they must run before topItem(at:))
        if let (handleItem, handle) = hitTestSelectionHandle(atViewPoint: viewPt) {
            guard !handleItem.isLocked else { return }
            if handle == .rotate {
                let centerWorld = CGPoint(x: handleItem.frame.midX, y: handleItem.frame.midY)
                let startAngle = atan2(Double(worldPt.y - centerWorld.y), Double(worldPt.x - centerWorld.x))
                dragMode = .rotatingItem(
                    id: handleItem.id,
                    startAngleRad: startAngle,
                    initialRotation: handleItem.rotationDegrees,
                    didRecordUndo: false
                )
                return
            } else {
                dragMode = .resizingItem(
                    id: handleItem.id,
                    handle: handle,
                    startWorld: worldPt,
                    initialItem: handleItem,
                    didRecordUndo: false
                )
                return
            }
        }

        // PRIORITY 1B: Hit-test polygon vertex handles, edge-midpoint insertion handles, and resize/rotation handles on selected InkStrokes
        if let (handleStroke, strokeHandle) = hitTestSelectedStrokeHandle(atViewPoint: viewPt) {
            switch strokeHandle {
            case .vertex(let vIdx):
                let isShared = (vIdx == 0 && handleStroke.hasSharedClosingPoint)
                dragMode = .draggingStrokeVertex(strokeID: handleStroke.id, vertexIndex: vIdx, isSharedClosing: isShared, didRecordUndo: false)
                needsDisplay = true
                return

            case .edgeMidpoint(let edgeIdx):
                // Insert a new vertex at the edge midpoint and immediately drag it to deform the polygon
                if let sIdx = controller.project.strokes.firstIndex(where: { $0.id == handleStroke.id }),
                   edgeIdx + 1 < controller.project.strokes[sIdx].points.count {
                    controller.pushUndoSnapshot()
                    let a = controller.project.strokes[sIdx].points[edgeIdx]
                    let b = controller.project.strokes[sIdx].points[edgeIdx + 1]
                    let inserted = InkPoint(x: (a.x + b.x) / 2.0, y: (a.y + b.y) / 2.0, pressure: (a.pressure + b.pressure) / 2.0)
                    let insertIndex = edgeIdx + 1
                    controller.project.strokes[sIdx].points.insert(inserted, at: insertIndex)
                    // Shift any arrow vertex indices after insertion point so existing connections stay glued
                    for cIdx in controller.project.connections.indices {
                        if controller.project.connections[cIdx].fromStrokeID == handleStroke.id,
                           let fv = controller.project.connections[cIdx].fromStrokeVertexIndex, fv >= insertIndex {
                            controller.project.connections[cIdx].fromStrokeVertexIndex = fv + 1
                        }
                        if controller.project.connections[cIdx].toStrokeID == handleStroke.id,
                           let tv = controller.project.connections[cIdx].toStrokeVertexIndex, tv >= insertIndex {
                            controller.project.connections[cIdx].toStrokeVertexIndex = tv + 1
                        }
                    }
                    dragMode = .draggingStrokeVertex(strokeID: handleStroke.id, vertexIndex: insertIndex, isSharedClosing: false, didRecordUndo: true)
                    needsDisplay = true
                    return
                }

            case .rotate:
                if let box = strokeTightBounds(handleStroke) {
                    let pivot = CGPoint(x: box.midX, y: box.midY)
                    let startAngle = atan2(Double(worldPt.y - pivot.y), Double(worldPt.x - pivot.x))
                    dragMode = .rotatingStroke(
                        strokeID: handleStroke.id,
                        pivotWorld: pivot,
                        startAngleRad: startAngle,
                        initialPoints: handleStroke.points,
                        didRecordUndo: false
                    )
                    needsDisplay = true
                    return
                }

            case .resize(let kind):
                if let box = strokeTightBounds(handleStroke) {
                    dragMode = .resizingStroke(
                        strokeID: handleStroke.id,
                        handle: kind,
                        startWorld: worldPt,
                        initialPoints: handleStroke.points,
                        initialBounds: box,
                        didRecordUndo: false
                    )
                    needsDisplay = true
                    return
                }
            }
        }

        // PRIORITY 2: Unified Z-order hit-testing between foreground items, arrows, and drawn shapes/strokes
        // (background `.frame` items remain clickable at PRIORITY 5 so elements inside/over them stay effortless to grab)
        let hitCandidate = topItem(at: worldPt)
        let fgItem: BoardItem? = (hitCandidate?.kind != .frame) ? hitCandidate : nil
        let hitStroke = strokeHit(atWorldPoint: worldPt)
        let hitConn = connectionHit(atWorldPoint: worldPt)

        // Pick the frontmost hit among foreground item, stroke, and connection using unified Z-order
        let maxItemZ = controller.project.items.map(\.zIndex).max() ?? 0
        let itemZ = fgItem.map { $0.zIndex } ?? Int.min
        let strokeZ = hitStroke.map { s in s.zIndex != 0 ? s.zIndex : (maxItemZ + controller.project.connections.count + 1) } ?? Int.min
        let connZ = hitConn.map { c in c.zIndex != 0 ? c.zIndex : (maxItemZ + 1) } ?? Int.min

        // Prefer diagram arrow when it is at or above the item/stroke (or when nothing else is hit)
        if let conn = hitConn, connZ >= itemZ && connZ >= strokeZ {
            if event.clickCount == 2 {
                controller.openQuickEditor(connectionID: conn.id)
                return
            }
            if event.modifierFlags.contains(.shift) {
                if controller.selectedConnectionIDs.contains(conn.id) {
                    controller.selectedConnectionIDs.remove(conn.id)
                } else {
                    controller.selectedConnectionIDs.insert(conn.id)
                }
            } else if !controller.selectedConnectionIDs.contains(conn.id) {
                controller.selectedConnectionIDs = [conn.id]
                controller.selectedItemIDs.removeAll()
                controller.selectedStrokeIDs.removeAll()
            }
            let snap = captureSelectionSnapshot()
            dragMode = .movingSelection(startWorld: worldPt, snapshot: snap, didRecordUndo: false)
            needsDisplay = true
            return
        }

        // Prefer drawn shape/stroke when it sits in front of any foreground item underneath it
        if let stroke = hitStroke, strokeZ >= itemZ {
            if event.clickCount == 2 {
                controller.openQuickEditor(strokeID: stroke.id)
                if stroke.isClosed || stroke.points.count >= 3 {
                    beginInShapeTextEditing(stroke: stroke)
                }
                return
            }
            if event.modifierFlags.contains(.shift) {
                if controller.selectedStrokeIDs.contains(stroke.id) {
                    controller.selectedStrokeIDs.remove(stroke.id)
                } else {
                    controller.selectedStrokeIDs.insert(stroke.id)
                }
            } else if !controller.selectedStrokeIDs.contains(stroke.id) {
                controller.selectedStrokeIDs = [stroke.id]
                controller.selectedItemIDs.removeAll()
                controller.selectedConnectionIDs.removeAll()
            }
            let snap = captureSelectionSnapshot()
            dragMode = .movingSelection(startWorld: worldPt, snapshot: snap, didRecordUndo: false)
            needsDisplay = true
            return
        }

        if let hit = fgItem {
            if handleInlineCardButtonClick(item: hit, worldPoint: worldPt) {
                return
            }

            if event.clickCount == 2 {
                controller.openQuickEditor(itemID: hit.id)
                if hit.kind == .shape || hit.kind == .plainText {
                    beginInShapeTextEditing(item: hit)
                }
                return
            }

            let groupSet = event.modifierFlags.contains(.option) ? Set([hit.id]) : controller.expandedGroupIDs(for: hit.id)
            if event.modifierFlags.contains(.shift) {
                if controller.selectedItemIDs.contains(hit.id) {
                    controller.selectedItemIDs.subtract(groupSet)
                } else {
                    controller.selectedItemIDs.formUnion(groupSet)
                }
            } else if !controller.selectedItemIDs.contains(hit.id) {
                controller.selectedItemIDs = groupSet
                controller.selectedConnectionIDs.removeAll()
                controller.selectedStrokeIDs.removeAll()
            }

            let snap = captureSelectionSnapshot()
            dragMode = .movingSelection(startWorld: worldPt, snapshot: snap, didRecordUndo: false)
            needsDisplay = true
            return
        }

        if let conn = hitConn {
            if event.clickCount == 2 {
                controller.openQuickEditor(connectionID: conn.id)
                return
            }
            if event.modifierFlags.contains(.shift) {
                if controller.selectedConnectionIDs.contains(conn.id) {
                    controller.selectedConnectionIDs.remove(conn.id)
                } else {
                    controller.selectedConnectionIDs.insert(conn.id)
                }
            } else if !controller.selectedConnectionIDs.contains(conn.id) {
                controller.selectedConnectionIDs = [conn.id]
                controller.selectedItemIDs.removeAll()
                controller.selectedStrokeIDs.removeAll()
            }
            let snap = captureSelectionSnapshot()
            dragMode = .movingSelection(startWorld: worldPt, snapshot: snap, didRecordUndo: false)
            needsDisplay = true
            return
        }

        if let stroke = hitStroke {
            if event.clickCount == 2 {
                controller.openQuickEditor(strokeID: stroke.id)
                if stroke.isClosed || stroke.points.count >= 3 {
                    beginInShapeTextEditing(stroke: stroke)
                }
                return
            }
            if event.modifierFlags.contains(.shift) {
                if controller.selectedStrokeIDs.contains(stroke.id) {
                    controller.selectedStrokeIDs.remove(stroke.id)
                } else {
                    controller.selectedStrokeIDs.insert(stroke.id)
                }
            } else if !controller.selectedStrokeIDs.contains(stroke.id) {
                controller.selectedStrokeIDs = [stroke.id]
                controller.selectedItemIDs.removeAll()
                controller.selectedConnectionIDs.removeAll()
            }
            let snap = captureSelectionSnapshot()
            dragMode = .movingSelection(startWorld: worldPt, snapshot: snap, didRecordUndo: false)
            needsDisplay = true
            return
        }

        // PRIORITY 5: Hit-test background `.frame` containers
        if let frameHit = hitCandidate, frameHit.kind == .frame {
            if event.clickCount == 2 {
                controller.openQuickEditor(itemID: frameHit.id)
                return
            }
            let groupSet = event.modifierFlags.contains(.option) ? Set([frameHit.id]) : controller.expandedGroupIDs(for: frameHit.id)
            if event.modifierFlags.contains(.shift) {
                if controller.selectedItemIDs.contains(frameHit.id) {
                    controller.selectedItemIDs.subtract(groupSet)
                } else {
                    controller.selectedItemIDs.formUnion(groupSet)
                }
            } else if !controller.selectedItemIDs.contains(frameHit.id) {
                controller.selectedItemIDs = groupSet
                controller.selectedConnectionIDs.removeAll()
                controller.selectedStrokeIDs.removeAll()
            }
            let snap = captureSelectionSnapshot()
            dragMode = .movingSelection(startWorld: worldPt, snapshot: snap, didRecordUndo: false)
            needsDisplay = true
            return
        }

        // Empty canvas click -> clear selection & start marquee box
        controller.selectedItemIDs.removeAll()
        controller.selectedConnectionIDs.removeAll()
        controller.selectedStrokeIDs.removeAll()
        dragMode = .marquee(startWorld: worldPt, currentWorld: worldPt)
        needsDisplay = true
    }

    public override func mouseDragged(with event: NSEvent) {
        let viewPt = convert(event.locationInWindow, from: nil)
        lastMouseViewPoint = viewPt
        let worldPt = CanvasMath.viewToWorld(viewPt, viewport: controller.project.viewport)

        if var session = cropSession, let handle = session.activeHandle {
            let f = session.fullWorldRect
            let dxNorm = (worldPt.x - session.dragStartWorld.x) / max(f.width, 1)
            let dyNorm = (worldPt.y - session.dragStartWorld.y) / max(f.height, 1)
            let initR = session.initialCropNorm
            var next = initR
            let minSpan: CGFloat = 0.06

            switch handle {
            case .rotate: // Move crop box inside [0..1]
                let nx = min(max(initR.minX + dxNorm, 0), 1.0 - initR.width)
                let ny = min(max(initR.minY + dyNorm, 0), 1.0 - initR.height)
                next = CGRect(x: nx, y: ny, width: initR.width, height: initR.height)
            case .left:
                let newMinX = min(max(initR.minX + dxNorm, 0), initR.maxX - minSpan)
                next = CGRect(x: newMinX, y: initR.minY, width: initR.maxX - newMinX, height: initR.height)
            case .right:
                let newMaxX = max(min(initR.maxX + dxNorm, 1.0), initR.minX + minSpan)
                next = CGRect(x: initR.minX, y: initR.minY, width: newMaxX - initR.minX, height: initR.height)
            case .top:
                let newMinY = min(max(initR.minY + dyNorm, 0), initR.maxY - minSpan)
                next = CGRect(x: initR.minX, y: newMinY, width: initR.width, height: initR.maxY - newMinY)
            case .bottom:
                let newMaxY = max(min(initR.maxY + dyNorm, 1.0), initR.minY + minSpan)
                next = CGRect(x: initR.minX, y: initR.minY, width: initR.width, height: newMaxY - initR.minY)
            case .topLeft:
                let newMinX = min(max(initR.minX + dxNorm, 0), initR.maxX - minSpan)
                let newMinY = min(max(initR.minY + dyNorm, 0), initR.maxY - minSpan)
                next = CGRect(x: newMinX, y: newMinY, width: initR.maxX - newMinX, height: initR.maxY - newMinY)
            case .topRight:
                let newMaxX = max(min(initR.maxX + dxNorm, 1.0), initR.minX + minSpan)
                let newMinY = min(max(initR.minY + dyNorm, 0), initR.maxY - minSpan)
                next = CGRect(x: initR.minX, y: newMinY, width: newMaxX - initR.minX, height: initR.maxY - newMinY)
            case .bottomLeft:
                let newMinX = min(max(initR.minX + dxNorm, 0), initR.maxX - minSpan)
                let newMaxY = max(min(initR.maxY + dyNorm, 1.0), initR.minY + minSpan)
                next = CGRect(x: newMinX, y: initR.minY, width: initR.maxX - newMinX, height: newMaxY - initR.minY)
            case .bottomRight:
                let newMaxX = max(min(initR.maxX + dxNorm, 1.0), initR.minX + minSpan)
                let newMaxY = max(min(initR.maxY + dyNorm, 1.0), initR.minY + minSpan)
                next = CGRect(x: initR.minX, y: initR.minY, width: newMaxX - initR.minX, height: newMaxY - initR.minY)
            }
            session.cropNorm = next
            cropSession = session
            needsDisplay = true
            return
        }

        switch dragMode {
        case .none:
            break

        case .panning(let startView, let startVP):
            controller.signalCanvasNavigation()
            controller.project.viewport.offsetX = startVP.offsetX + Double(viewPt.x - startView.x)
            controller.project.viewport.offsetY = startVP.offsetY + Double(viewPt.y - startView.y)
            syncWebViews()
            updateHoverPlayerFrame()
            needsDisplay = true

        case .movingSelection(let startWorld, let snapshot, let didRecordUndo):
            if !didRecordUndo {
                controller.pushUndoSnapshot()
                dragMode = .movingSelection(startWorld: startWorld, snapshot: snapshot, didRecordUndo: true)
            }
            let dx = Double(worldPt.x - startWorld.x)
            let dy = Double(worldPt.y - startWorld.y)
            applyTranslation(dx: dx, dy: dy, snapshot: snapshot)
            syncWebViews()
            updateHoverPlayerFrame()
            needsDisplay = true

        case .resizingItem(let id, let handle, let startWorld, let initialItem, let didRecordUndo):
            if !didRecordUndo {
                controller.pushUndoSnapshot()
                dragMode = .resizingItem(id: id, handle: handle, startWorld: startWorld, initialItem: initialItem, didRecordUndo: true)
            }
            let freeAspect = event.modifierFlags.contains(.shift)
            let fromCenter = event.modifierFlags.contains(.option)
            if let idx = controller.project.items.firstIndex(where: { $0.id == id }) {
                let updatedFrame = computeResizedFrame(
                    initial: initialItem,
                    handle: handle,
                    startWorld: startWorld,
                    currentWorld: worldPt,
                    freeAspect: freeAspect,
                    fromCenter: fromCenter
                )
                controller.project.items[idx].frame = updatedFrame
            }
            syncWebViews()
            updateHoverPlayerFrame()
            needsDisplay = true

        case .rotatingItem(let id, let startAngleRad, let initialRotation, let didRecordUndo):
            if !didRecordUndo {
                controller.pushUndoSnapshot()
                dragMode = .rotatingItem(id: id, startAngleRad: startAngleRad, initialRotation: initialRotation, didRecordUndo: true)
            }
            if let idx = controller.project.items.firstIndex(where: { $0.id == id }) {
                let item = controller.project.items[idx]
                let centerWorld = CGPoint(x: item.frame.midX, y: item.frame.midY)
                let curAngle = atan2(Double(worldPt.y - centerWorld.y), Double(worldPt.x - centerWorld.x))
                var newDeg = initialRotation + (curAngle - startAngleRad) * 180.0 / .pi
                if event.modifierFlags.contains(.shift) {
                    newDeg = (newDeg / 15.0).rounded() * 15.0
                }
                newDeg = BoardLayoutEngine.normalizeAngle(newDeg)
                controller.project.items[idx].rotationDegrees = newDeg
                liveRotationBadge = (String(format: "%.0f°", newDeg), CGPoint(x: viewPt.x + 14, y: viewPt.y - 24))
            }
            syncWebViews()
            updateHoverPlayerFrame()
            needsDisplay = true

        case .marquee(let startWorld, _):
            dragMode = .marquee(startWorld: startWorld, currentWorld: worldPt)
            let rect = normalizedRect(from: startWorld, to: worldPt)
            controller.selectedItemIDs = Set(
                controller.project.items.filter { !$0.isHidden && BoardLayoutEngine.worldAABB(of: $0).intersects(rect) }.map(\.id)
            )
            let itemsByID = Dictionary(uniqueKeysWithValues: controller.project.items.map { ($0.id, $0) })
            controller.selectedConnectionIDs = Set(
                controller.project.connections.filter { conn in
                    let (a, b) = resolvedEndpoints(for: conn, itemsByID: itemsByID)
                    return BoardLayoutEngine.segmentIntersectsRect(a, b, rect: rect)
                }.map(\.id)
            )
            controller.selectedStrokeIDs = Set(
                controller.project.strokes.filter { stroke in
                    stroke.points.contains { rect.contains(CGPoint(x: $0.x, y: $0.y)) }
                }.map(\.id)
            )
            needsDisplay = true

        case .draggingStrokeVertex(let strokeID, let vIdx, let isSharedClosing, let didRecordUndo):
            if !didRecordUndo {
                controller.pushUndoSnapshot()
                dragMode = .draggingStrokeVertex(strokeID: strokeID, vertexIndex: vIdx, isSharedClosing: isSharedClosing, didRecordUndo: true)
            }
            if let sIdx = controller.project.strokes.firstIndex(where: { $0.id == strokeID }),
               vIdx >= 0 && vIdx < controller.project.strokes[sIdx].points.count {
                let p = controller.project.strokes[sIdx].points[vIdx].pressure
                let updated = InkPoint(x: Double(worldPt.x), y: Double(worldPt.y), pressure: p)
                controller.project.strokes[sIdx].points[vIdx] = updated
                if isSharedClosing, let lastIdx = controller.project.strokes[sIdx].points.indices.last, lastIdx != vIdx {
                    controller.project.strokes[sIdx].points[lastIdx] = updated
                }
            }
            needsDisplay = true

        case .resizingStroke(let strokeID, let handle, let startWorld, let initialPoints, let initialBounds, let didRecordUndo):
            if !didRecordUndo {
                controller.pushUndoSnapshot()
                dragMode = .resizingStroke(strokeID: strokeID, handle: handle, startWorld: startWorld, initialPoints: initialPoints, initialBounds: initialBounds, didRecordUndo: true)
            }
            if let sIdx = controller.project.strokes.firstIndex(where: { $0.id == strokeID }) {
                let dummy = BoardItem(
                    kind: .shape,
                    x: Double(initialBounds.origin.x),
                    y: Double(initialBounds.origin.y),
                    width: max(20.0, Double(initialBounds.width)),
                    height: max(20.0, Double(initialBounds.height))
                )
                let newRect = computeResizedFrame(
                    initial: dummy,
                    handle: handle,
                    startWorld: startWorld,
                    currentWorld: worldPt,
                    freeAspect: event.modifierFlags.contains(.shift),
                    fromCenter: event.modifierFlags.contains(.option)
                )
                let sx = newRect.width / max(initialBounds.width, 1.0)
                let sy = newRect.height / max(initialBounds.height, 1.0)
                controller.project.strokes[sIdx].points = initialPoints.map { pt in
                    let nx = Double(newRect.minX) + (pt.x - Double(initialBounds.minX)) * Double(sx)
                    let ny = Double(newRect.minY) + (pt.y - Double(initialBounds.minY)) * Double(sy)
                    return InkPoint(x: nx, y: ny, pressure: pt.pressure, altitude: pt.altitude)
                }
            }
            needsDisplay = true

        case .rotatingStroke(let strokeID, let pivotWorld, let startAngleRad, let initialPoints, let didRecordUndo):
            if !didRecordUndo {
                controller.pushUndoSnapshot()
                dragMode = .rotatingStroke(strokeID: strokeID, pivotWorld: pivotWorld, startAngleRad: startAngleRad, initialPoints: initialPoints, didRecordUndo: true)
            }
            if let sIdx = controller.project.strokes.firstIndex(where: { $0.id == strokeID }) {
                let curAngle = atan2(Double(worldPt.y - pivotWorld.y), Double(worldPt.x - pivotWorld.x))
                var deg = (curAngle - startAngleRad) * 180.0 / .pi
                if event.modifierFlags.contains(.shift) {
                    deg = (deg / 15.0).rounded() * 15.0
                }
                deg = BoardLayoutEngine.normalizeAngle(deg)
                controller.project.strokes[sIdx].points = initialPoints.map { pt in
                    let r = BoardLayoutEngine.rotatePoint(CGPoint(x: pt.x, y: pt.y), around: pivotWorld, degrees: deg)
                    return InkPoint(x: Double(r.x), y: Double(r.y), pressure: pt.pressure, altitude: pt.altitude)
                }
                liveRotationBadge = (String(format: "%.0f°", deg), CGPoint(x: viewPt.x + 14, y: viewPt.y - 24))
            }
            needsDisplay = true

        case .drawingArrow(let fromID, let fromStrokeID, let fromStrokeVertexIndex, let fromAnchor, let startWorld, _):
            let snap = findMagneticSnap(atWorldPoint: worldPt, excludingItemID: fromID, excludingStrokeID: fromStrokeID)
            activeArrowSnap = snap
            hoveredSnapItemID = snap?.itemID ?? topItem(at: worldPt)?.id
            hoveredSnapStrokeID = snap?.strokeID ?? strokeHit(atWorldPoint: worldPt)?.id
            let targetPt = snap?.point ?? worldPt
            dragMode = .drawingArrow(
                fromItemID: fromID,
                fromStrokeID: fromStrokeID,
                fromStrokeVertexIndex: fromStrokeVertexIndex,
                fromAnchor: fromAnchor,
                startWorld: startWorld,
                currentWorld: targetPt
            )
            needsDisplay = true

        case .reconnectingArrow(let connID, let isStartEnd, let didRecordUndo):
            if !didRecordUndo {
                controller.pushUndoSnapshot()
                dragMode = .reconnectingArrow(connID: connID, isStartEnd: isStartEnd, didRecordUndo: true)
            }
            if let idx = controller.project.connections.firstIndex(where: { $0.id == connID }) {
                let otherItemID = isStartEnd ? controller.project.connections[idx].toItemID : controller.project.connections[idx].fromItemID
                let otherStrokeID = isStartEnd ? controller.project.connections[idx].toStrokeID : controller.project.connections[idx].fromStrokeID
                let snap = findMagneticSnap(atWorldPoint: worldPt, excludingItemID: otherItemID, excludingStrokeID: otherStrokeID)
                activeArrowSnap = snap
                hoveredSnapItemID = snap?.itemID ?? topItem(at: worldPt)?.id
                hoveredSnapStrokeID = snap?.strokeID ?? strokeHit(atWorldPoint: worldPt)?.id

                if isStartEnd {
                    if let snap {
                        controller.project.connections[idx].fromItemID = snap.itemID
                        controller.project.connections[idx].fromStrokeID = snap.strokeID
                        controller.project.connections[idx].fromStrokeVertexIndex = snap.strokeVertexIndex
                        controller.project.connections[idx].fromAnchor = snap.anchor
                        controller.project.connections[idx].startX = Double(snap.point.x)
                        controller.project.connections[idx].startY = Double(snap.point.y)
                    } else {
                        controller.project.connections[idx].fromItemID = nil
                        controller.project.connections[idx].fromStrokeID = nil
                        controller.project.connections[idx].fromStrokeVertexIndex = nil
                        controller.project.connections[idx].fromAnchor = .auto
                        controller.project.connections[idx].startX = Double(worldPt.x)
                        controller.project.connections[idx].startY = Double(worldPt.y)
                    }
                } else {
                    if let snap {
                        controller.project.connections[idx].toItemID = snap.itemID
                        controller.project.connections[idx].toStrokeID = snap.strokeID
                        controller.project.connections[idx].toStrokeVertexIndex = snap.strokeVertexIndex
                        controller.project.connections[idx].toAnchor = snap.anchor
                        controller.project.connections[idx].endX = Double(snap.point.x)
                        controller.project.connections[idx].endY = Double(snap.point.y)
                    } else {
                        controller.project.connections[idx].toItemID = nil
                        controller.project.connections[idx].toStrokeID = nil
                        controller.project.connections[idx].toStrokeVertexIndex = nil
                        controller.project.connections[idx].toAnchor = .auto
                        controller.project.connections[idx].endX = Double(worldPt.x)
                        controller.project.connections[idx].endY = Double(worldPt.y)
                    }
                }
            }
            needsDisplay = true

        case .drawingInk(var points, _, let quickSnapped, let isClosedShape):
            if quickSnapped {
                // Once snapped by QuickShape hold, keep clean shape intact until release
                dragMode = .drawingInk(points: points, cursorWorld: worldPt, quickSnapped: true, isClosedShape: isClosedShape)
                needsDisplay = true
                return
            }
            let viewMove = hypot(viewPt.x - lastInkMoveViewPoint.x, viewPt.y - lastInkMoveViewPoint.y)
            if viewMove > 5.0 {
                lastInkMoveViewPoint = viewPt
                scheduleQuickShapeHoldTimer()
            }
            let p = Double(event.pressure > 0.01 ? event.pressure : 0.5)
            if let last = points.last {
                if controller.preferences.lazyMouseEnabled {
                    let lazyWorldR = controller.preferences.lazyMouseRadius / max(controller.project.viewport.zoom, 0.25)
                    let dx = Double(worldPt.x) - last.x
                    let dy = Double(worldPt.y) - last.y
                    let dist = hypot(dx, dy)
                    if dist > lazyWorldR {
                        let step = dist - lazyWorldR
                        let nx = last.x + (dx / dist) * step
                        let ny = last.y + (dy / dist) * step
                        points.append(InkPoint(x: nx, y: ny, pressure: p))
                    }
                    dragMode = .drawingInk(points: points, cursorWorld: worldPt, quickSnapped: false, isClosedShape: false)
                    needsDisplay = true
                } else {
                    let dist = hypot(Double(worldPt.x) - last.x, Double(worldPt.y) - last.y)
                    if dist >= 1.5 / max(controller.project.viewport.zoom, 0.25) {
                        points.append(InkPoint(x: Double(worldPt.x), y: Double(worldPt.y), pressure: p))
                        dragMode = .drawingInk(points: points, cursorWorld: worldPt, quickSnapped: false, isClosedShape: false)
                        needsDisplay = true
                    }
                }
            }

        case .erasing(let didRecordUndo):
            let worldR = CGFloat(controller.preferences.eraserRadius) / max(CGFloat(controller.project.viewport.zoom), 0.25)
            let hit = controller.eraseStrokes(atWorldPoint: worldPt, worldRadius: worldR, recordUndo: !didRecordUndo)
            if hit && !didRecordUndo {
                dragMode = .erasing(didRecordUndo: true)
            }
            needsDisplay = true

        case .creatingBox(let kind, let startWorld, _):
            dragMode = .creatingBox(kind: kind, startWorld: startWorld, currentWorld: worldPt)
            needsDisplay = true
        }
    }

    public override func mouseUp(with event: NSEvent) {
        if var session = cropSession {
            session.activeHandle = nil
            cropSession = session
            needsDisplay = true
            return
        }
        let viewPt = convert(event.locationInWindow, from: nil)
        let worldPt = CanvasMath.viewToWorld(viewPt, viewport: controller.project.viewport)
        liveRotationBadge = nil

        switch dragMode {
        case .panning:
            NSCursor.arrow.set()
            controller.scheduleSave()

        case .movingSelection(_, _, let didRecordUndo),
             .resizingItem(_, _, _, _, let didRecordUndo),
             .rotatingItem(_, _, _, let didRecordUndo),
             .draggingStrokeVertex(_, _, _, let didRecordUndo),
             .resizingStroke(_, _, _, _, _, let didRecordUndo),
             .rotatingStroke(_, _, _, _, let didRecordUndo),
             .reconnectingArrow(_, _, let didRecordUndo):
            activeArrowSnap = nil
            hoveredSnapItemID = nil
            hoveredSnapStrokeID = nil
            if didRecordUndo {
                controller.scheduleSave()
            }

        case .drawingArrow(let fromID, let fromStrokeID, let fromStrokeVertexIndex, let fromAnchor, let startWorld, let curWorld):
            let snap = findMagneticSnap(atWorldPoint: worldPt, excludingItemID: fromID, excludingStrokeID: fromStrokeID)
            let toStrokeHit = snap == nil ? strokeHit(atWorldPoint: worldPt) : nil
            let toItem = (snap == nil && toStrokeHit == nil) ? topItem(at: worldPt) : nil
            let toID: String?
            let toStrokeID: String?
            let toStrokeVertexIndex: Int?
            let toAnchor: ConnectionAnchor
            let finalEnd: CGPoint
            if let snap {
                toID = snap.itemID
                toStrokeID = snap.strokeID
                toStrokeVertexIndex = snap.strokeVertexIndex
                toAnchor = snap.anchor
                finalEnd = snap.point
            } else if let hitStroke = toStrokeHit, hitStroke.id != fromStrokeID {
                let nearest = nearestStrokeAnchor(for: hitStroke, to: worldPt)
                toID = nil
                toStrokeID = hitStroke.id
                toStrokeVertexIndex = nearest.vertexIndex
                toAnchor = nearest.anchor
                finalEnd = nearest.point
            } else if let hit = toItem, hit.id != fromID {
                let nearest = BoardLayoutEngine.nearestAnchor(for: hit, to: worldPt)
                toID = hit.id
                toStrokeID = nil
                toStrokeVertexIndex = nil
                toAnchor = nearest.anchor
                finalEnd = nearest.point
            } else {
                toID = nil
                toStrokeID = nil
                toStrokeVertexIndex = nil
                toAnchor = .auto
                finalEnd = curWorld
            }
            activeArrowSnap = nil
            hoveredSnapItemID = nil
            hoveredSnapStrokeID = nil

            let dist = hypot(finalEnd.x - startWorld.x, finalEnd.y - startWorld.y)
            let hasConnectedEndpoints = (fromID != nil || fromStrokeID != nil) && (toID != nil || toStrokeID != nil)
            if dist >= 12 || hasConnectedEndpoints {
                let conn = BoardConnection(
                    fromItemID: fromID,
                    toItemID: toID,
                    fromStrokeID: fromStrokeID,
                    toStrokeID: toStrokeID,
                    fromStrokeVertexIndex: fromStrokeVertexIndex,
                    toStrokeVertexIndex: toStrokeVertexIndex,
                    fromAnchor: fromAnchor,
                    toAnchor: toAnchor,
                    startX: Double(startWorld.x),
                    startY: Double(startWorld.y),
                    endX: Double(finalEnd.x),
                    endY: Double(finalEnd.y),
                    colorHex: controller.activeColorHex,
                    lineWidth: max(1.5, min(controller.activeStrokeWidth, 12.0)),
                    style: controller.activeConnectionStyle,
                    dashSpacing: controller.activeDashSpacing,
                    curveStyle: controller.activeConnectionCurve,
                    sketchStyle: controller.activeSketchStyle,
                    sketchIntensity: controller.activeSketchIntensity,
                    labelFontSize: controller.activeArrowLabelFontSize,
                    labelColorHex: controller.activeArrowLabelColorHex,
                    labelPlacement: controller.activeArrowLabelPlacement,
                    hasEndArrow: controller.activeEndHead != .none,
                    hasStartArrow: controller.activeStartHead != .none,
                    startHead: controller.activeStartHead,
                    endHead: controller.activeEndHead
                )
                controller.addConnection(conn)
            }
            controller.activeTool = .select

        case .drawingInk(let points, _, let quickSnapped, let isClosedShape):
            quickShapeHoldWork?.cancel()
            quickShapeHoldWork = nil
            if points.count >= 2 {
                var isClosed = isClosedShape
                if !isClosed && points.count >= 6, let first = points.first, let last = points.last {
                    let closeThreshold = 28.0 / max(controller.project.viewport.zoom, 0.25)
                    if hypot(last.x - first.x, last.y - first.y) <= closeThreshold {
                        isClosed = true
                    }
                }
                let stroke = InkStroke(
                    points: points,
                    colorHex: controller.activeColorHex,
                    baseWidth: controller.activeStrokeWidth,
                    brushKind: controller.activeBrushKind,
                    strokeOpacity: controller.activeBrushOpacity,
                    isClosed: isClosed,
                    sketchStyle: controller.activeSketchStyle,
                    sketchIntensity: controller.activeSketchIntensity,
                    borderStyle: controller.activeBorderStyle,
                    dashSpacing: controller.activeDashSpacing
                )
                controller.addStroke(stroke)
                if quickSnapped || isClosed {
                    controller.selectedStrokeIDs = [stroke.id]
                    controller.selectedItemIDs.removeAll()
                    controller.selectedConnectionIDs.removeAll()
                }
            }

        case .erasing(let didRecordUndo):
            if didRecordUndo {
                controller.scheduleSave()
            }

        case .creatingBox(let kind, let startWorld, _):
            var rect = normalizedRect(from: startWorld, to: worldPt)
            if rect.width < 30 || rect.height < 24 {
                rect = CGRect(
                    x: startWorld.x - (kind == .frame ? 200 : 95),
                    y: startWorld.y - (kind == .frame ? 140 : 40),
                    width: kind == .frame ? 400 : 190,
                    height: kind == .frame ? 280 : 80
                )
            }
            let item = BoardItem(
                kind: kind,
                x: Double(rect.origin.x),
                y: Double(rect.origin.y),
                width: Double(rect.width),
                height: Double(rect.height),
                colorHex: kind == .frame ? controller.activeColorHex : "#242B3D",
                strokeColorHex: controller.activeColorHex,
                textColorHex: kind == .frame ? controller.activeColorHex : "#F3F5F9",
                sketchStyle: controller.activeSketchStyle,
                sketchIntensity: controller.activeSketchIntensity,
                title: kind == .frame ? L10n.shared.t("item.frame_default_title") : L10n.shared.t("item.shape_default_title"),
                shapeKind: controller.activeShapeKind,
                strokeWidth: controller.activeStrokeWidth,
                titleAlignment: kind == .shape ? .center : controller.activeTitleAlignment,
                borderStyle: controller.activeBorderStyle,
                dashSpacing: controller.activeDashSpacing
            )
            _ = controller.addItem(item)
            controller.activeTool = .select

        case .marquee, .none:
            break
        }

        dragMode = .none
        needsDisplay = true
    }

    // MARK: - Procreate QuickShape Hold & Fill Bucket Tool

    private func scheduleQuickShapeHoldTimer() {
        quickShapeHoldWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.triggerQuickShapeOnActiveStroke()
            }
        }
        quickShapeHoldWork = work
        // Hold still ~0.85s at the end of a stroke to snap into a clean geometric shape
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85, execute: work)
    }

    private func triggerQuickShapeOnActiveStroke() {
        guard case .drawingInk(let points, let cursorWorld, let alreadySnapped, _) = dragMode,
              !alreadySnapped, points.count >= 4 else {
            return
        }
        guard let recognized = QuickShapeRecognizer.recognize(points: points) else { return }
        dragMode = .drawingInk(
            points: recognized.points,
            cursorWorld: cursorWorld,
            quickSnapped: true,
            isClosedShape: recognized.isClosed
        )
        let label = L10n.shared.t("quickshape.\(recognized.kind.rawValue)")
        controller.showTemporaryStatus("QuickShape: \(label)")
        needsDisplay = true
    }

    private func handleFillBucketClick(atWorldPoint worldPt: CGPoint) {
        // 1. Check any closed (or nearly closed) hand-drawn InkStroke whose interior or border contains the click
        for stroke in controller.project.strokes.reversed() {
            guard stroke.points.count >= 3 else { continue }
            let path = CGMutablePath()
            path.move(to: CGPoint(x: stroke.points[0].x, y: stroke.points[0].y))
            for p in stroke.points.dropFirst() {
                path.addLine(to: CGPoint(x: p.x, y: p.y))
            }
            path.closeSubpath()
            if path.contains(worldPt, using: .evenOdd) {
                controller.fillStrokeWithBucket(id: stroke.id)
                return
            }
        }
        if let stroke = strokeHit(atWorldPoint: worldPt) {
            controller.fillStrokeWithBucket(id: stroke.id)
            return
        }

        // 2. Check shapes / items / frames
        if let hit = topItem(at: worldPt) {
            controller.fillItemWithBucket(id: hit.id)
            return
        }

        // 3. Check diagram arrows
        if let conn = connectionHit(atWorldPoint: worldPt) {
            controller.fillConnectionWithBucket(id: conn.id)
            return
        }
    }

    // MARK: - Rotation-Aware Proportional / Free Resize Math

    private func computeResizedFrame(
        initial: BoardItem,
        handle: HandleKind,
        startWorld: CGPoint,
        currentWorld: CGPoint,
        freeAspect: Bool,
        fromCenter: Bool
    ) -> CGRect {
        let rad = -initial.rotationDegrees * .pi / 180.0
        let c = cos(rad)
        let s = sin(rad)
        let rawDx = Double(currentWorld.x - startWorld.x)
        let rawDy = Double(currentWorld.y - startWorld.y)
        // Project drag delta into item's local unrotated axes
        let ldx = rawDx * c - rawDy * s
        let ldy = rawDx * s + rawDy * c

        let minW = 60.0
        let minH = 44.0
        let aspect = initial.width / max(initial.height, 1.0)

        var newW = initial.width
        var newH = initial.height
        var anchorLocalX = 0.0
        var anchorLocalY = 0.0
        let mult = fromCenter ? 2.0 : 1.0

        switch handle {
        case .right:
            newW = max(minW, initial.width + ldx * mult)
            anchorLocalX = -initial.width / 2.0
        case .left:
            newW = max(minW, initial.width - ldx * mult)
            anchorLocalX = initial.width / 2.0
        case .bottom:
            newH = max(minH, initial.height + ldy * mult)
            anchorLocalY = -initial.height / 2.0
        case .top:
            newH = max(minH, initial.height - ldy * mult)
            anchorLocalY = initial.height / 2.0
        case .bottomRight:
            newW = max(minW, initial.width + ldx * mult)
            newH = max(minH, initial.height + ldy * mult)
            if !freeAspect {
                let scale = max(newW / initial.width, newH / initial.height)
                newW = max(minW, initial.width * scale)
                newH = max(minH, newW / aspect)
            }
            anchorLocalX = -initial.width / 2.0
            anchorLocalY = -initial.height / 2.0
        case .bottomLeft:
            newW = max(minW, initial.width - ldx * mult)
            newH = max(minH, initial.height + ldy * mult)
            if !freeAspect {
                let scale = max(newW / initial.width, newH / initial.height)
                newW = max(minW, initial.width * scale)
                newH = max(minH, newW / aspect)
            }
            anchorLocalX = initial.width / 2.0
            anchorLocalY = -initial.height / 2.0
        case .topRight:
            newW = max(minW, initial.width + ldx * mult)
            newH = max(minH, initial.height - ldy * mult)
            if !freeAspect {
                let scale = max(newW / initial.width, newH / initial.height)
                newW = max(minW, initial.width * scale)
                newH = max(minH, newW / aspect)
            }
            anchorLocalX = -initial.width / 2.0
            anchorLocalY = initial.height / 2.0
        case .topLeft:
            newW = max(minW, initial.width - ldx * mult)
            newH = max(minH, initial.height - ldy * mult)
            if !freeAspect {
                let scale = max(newW / initial.width, newH / initial.height)
                newW = max(minW, initial.width * scale)
                newH = max(minH, newW / aspect)
            }
            anchorLocalX = initial.width / 2.0
            anchorLocalY = initial.height / 2.0
        case .rotate:
            return initial.frame
        }

        if fromCenter {
            let cx = initial.x + initial.width / 2.0
            let cy = initial.y + initial.height / 2.0
            return CGRect(x: cx - newW / 2.0, y: cy - newH / 2.0, width: newW, height: newH)
        }

        // Keep opposite corner/edge pinned in world space even when rotated
        let anchorWorld = BoardLayoutEngine.itemLocalToWorld(CGPoint(x: anchorLocalX, y: anchorLocalY), item: initial)
        let newAnchorLocalX: Double = switch handle {
        case .right, .topRight, .bottomRight: -newW / 2.0
        case .left, .topLeft, .bottomLeft: newW / 2.0
        default: 0.0
        }
        let newAnchorLocalY: Double = switch handle {
        case .bottom, .bottomLeft, .bottomRight: -newH / 2.0
        case .top, .topLeft, .topRight: newH / 2.0
        default: 0.0
        }
        let rotRad = initial.rotationDegrees * .pi / 180.0
        let rc = cos(rotRad)
        let rs = sin(rotRad)
        let rotAnchorX = newAnchorLocalX * rc - newAnchorLocalY * rs
        let rotAnchorY = newAnchorLocalX * rs + newAnchorLocalY * rc
        let newCenterX = Double(anchorWorld.x) - rotAnchorX
        let newCenterY = Double(anchorWorld.y) - rotAnchorY

        return CGRect(x: newCenterX - newW / 2.0, y: newCenterY - newH / 2.0, width: newW, height: newH)
    }

    // MARK: - Inline Card Action Buttons (in Local Item World Space)

    private func localCardActionRects(for item: BoardItem) -> (primary: CGRect?, secondary: CGRect?) {
        guard item.width >= 110 && item.height >= 44 else { return (nil, nil) }
        let local = CGRect(x: -item.width / 2.0, y: -item.height / 2.0, width: item.width, height: item.height)

        switch item.kind {
        case .webLink:
            let embedRect = CGRect(x: local.maxX - 78, y: local.minY + 6, width: 70, height: 22)
            let openRect = CGRect(x: local.maxX - 108, y: local.minY + 6, width: 24, height: 22)
            return (embedRect, openRect)
        case .code:
            let copyRect = CGRect(x: local.maxX - 58, y: local.minY + 4, width: 50, height: 20)
            return (copyRect, nil)
        default:
            return (nil, nil)
        }
    }

    private func handleInlineCardButtonClick(item: BoardItem, worldPoint: CGPoint) -> Bool {
        let localPt = BoardLayoutEngine.worldToItemLocal(worldPoint, item: item)
        let rects = localCardActionRects(for: item)
        if item.kind == .webLink {
            if let embedRect = rects.primary, embedRect.contains(localPt) {
                controller.toggleWebEmbed(itemID: item.id)
                return true
            }
            if let openRect = rects.secondary, openRect.contains(localPt),
               let urlStr = item.urlString, let url = URL(string: urlStr) {
                NSWorkspace.shared.open(url)
                return true
            }
        } else if item.kind == .code {
            if let copyRect = rects.primary, copyRect.contains(localPt) {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(item.textContent, forType: .string)
                controller.statusMessage = L10n.shared.t("code.copied")
                return true
            }
        }
        return false
    }

    // MARK: - Direct In-Shape Inline Text Editor

    private func beginInlineEditing(item: BoardItem) {
        if item.kind == .shape || item.kind == .plainText {
            beginInShapeTextEditing(item: item)
        } else {
            controller.openQuickEditor(itemID: item.id)
        }
    }

    @discardableResult
    public func beginInlineTextEditForSelection() -> Bool {
        if let item = controller.project.items.first(where: { controller.selectedItemIDs.contains($0.id) && !$0.isLocked }) {
            if item.kind == .shape || item.kind == .plainText || item.kind == .frame {
                beginInShapeTextEditing(item: item)
                return true
            }
            controller.openQuickEditor(itemID: item.id)
            return true
        }
        if let stroke = controller.primarySelectedStroke {
            beginInShapeTextEditing(stroke: stroke)
            return true
        }
        if let conn = controller.primarySelectedConnection {
            controller.openQuickEditor(connectionID: conn.id)
            return true
        }
        return false
    }

    private func beginInShapeTextEditing(item: BoardItem) {
        commitInlineEditor()
        editingItemID = item.id
        editingStrokeID = nil

        let vp = controller.project.viewport
        let vr = CanvasMath.worldRectToView(BoardLayoutEngine.worldAABB(of: item), viewport: vp)
        let insetX = min(14.0, vr.width * 0.14)
        let insetY = min(10.0, vr.height * 0.14)
        let editorRect = CGRect(
            x: vr.minX + insetX,
            y: item.kind == .frame ? vr.minY + 6 : vr.minY + insetY,
            width: max(84, vr.width - insetX * 2),
            height: item.kind == .frame ? max(30, 32 * CGFloat(vp.zoom)) : max(36, vr.height - insetY * 2)
        )

        let fontSize = max(11.0, CGFloat((item.fontSize ?? (item.kind == .plainText ? 16.0 : 13.0)) * vp.zoom))
        let textCol = AguacatePalette.nsColor(fromHex: item.textColorHex)
        let initialText = (item.kind == .plainText) ? (item.textContent.isEmpty ? item.title : item.textContent) : item.title
        let alignment: NSTextAlignment = switch item.titleAlignment {
        case .left: .left
        case .center: .center
        case .right: .right
        }
        let selectAll = (initialText == L10n.shared.t("item.shape_default_title") || initialText == L10n.shared.t("item.plaintext_default_body"))

        mountInShapeTextView(
            in: editorRect,
            initialText: initialText,
            fontSize: fontSize,
            textColor: textCol,
            alignment: alignment,
            selectAll: selectAll
        )
    }

    private func beginInShapeTextEditing(stroke: InkStroke) {
        guard let box = BoardLayoutEngine.strokeBounds(stroke) else { return }
        commitInlineEditor()
        editingItemID = nil
        editingStrokeID = stroke.id

        let vp = controller.project.viewport
        let vr = CanvasMath.worldRectToView(box, viewport: vp)
        let innerW = max(90, vr.width * 0.72)
        let innerH = max(38, vr.height * 0.62)
        let editorRect = CGRect(
            x: vr.midX - innerW / 2.0,
            y: vr.midY - innerH / 2.0,
            width: innerW,
            height: innerH
        )

        let fontSize = max(11.0, CGFloat(stroke.labelFontSize * vp.zoom))
        let textCol = AguacatePalette.nsColor(fromHex: stroke.labelColorHex ?? "#F3F5F9")
        mountInShapeTextView(
            in: editorRect,
            initialText: stroke.label,
            fontSize: fontSize,
            textColor: textCol,
            alignment: .center,
            selectAll: false
        )
    }

    private func mountInShapeTextView(
        in rect: CGRect,
        initialText: String,
        fontSize: CGFloat,
        textColor: NSColor,
        alignment: NSTextAlignment,
        selectAll: Bool
    ) {
        let holder = NSView(frame: rect)
        holder.wantsLayer = true
        holder.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.18).cgColor
        holder.layer?.cornerRadius = 6
        holder.layer?.borderWidth = 1.0
        holder.layer?.borderColor = AguacatePalette.nsColor(fromHex: "#F48FB1", alpha: 0.75).cgColor

        let scroll = NSScrollView(frame: holder.bounds)
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autoresizingMask = [.width, .height]

        let tv = InShapeTextView(frame: scroll.bounds)
        tv.isEditable = true
        tv.isSelectable = true
        tv.isRichText = false
        tv.drawsBackground = false
        tv.backgroundColor = .clear
        tv.textColor = textColor
        tv.insertionPointColor = textColor
        tv.font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        tv.alignment = alignment
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.isHorizontallyResizable = false
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.string = initialText
        tv.delegate = self
        tv.onCommit = { [weak self] in
            self?.commitInlineEditor()
        }
        scroll.documentView = tv
        holder.addSubview(scroll)

        addSubview(holder)
        self.inlineEditorContainer = holder
        self.inlineTitleField = nil
        self.inlineTextView = tv
        window?.makeFirstResponder(tv)
        if selectAll && !initialText.isEmpty {
            tv.selectAll(nil)
        } else {
            tv.setSelectedRange(NSRange(location: (initialText as NSString).length, length: 0))
        }
        needsDisplay = true
    }

    public func textDidChange(_ notification: Notification) {
        guard let tv = inlineTextView else { return }
        let text = tv.string
        if let id = editingItemID {
            controller.updateItem(id: id, recordUndo: false) { item in
                if item.kind == .plainText {
                    item.textContent = text
                } else {
                    item.title = text
                }
            }
        } else if let sid = editingStrokeID {
            controller.updateStroke(id: sid, recordUndo: false) { stroke in
                stroke.label = text
            }
        }
    }

    @objc private func handleDoneEditing() { commitInlineEditor() }

    private func commitInlineEditor() {
        guard editingItemID != nil || editingStrokeID != nil else { return }
        if let tv = inlineTextView {
            let text = tv.string
            if let id = editingItemID {
                controller.updateItem(id: id, recordUndo: true) { item in
                    if item.kind == .plainText {
                        item.textContent = text
                    } else {
                        item.title = text
                    }
                }
                codeHighlightCache.removeValue(forKey: id)
                markdownCache.removeValue(forKey: id)
            } else if let sid = editingStrokeID {
                controller.updateStroke(id: sid, recordUndo: true) { stroke in
                    stroke.label = text
                }
            }
        }

        inlineEditorContainer?.removeFromSuperview()
        inlineEditorContainer = nil
        inlineTitleField = nil
        inlineTextView = nil
        editingItemID = nil
        editingStrokeID = nil
        window?.makeFirstResponder(self)
        syncWebViews()
        needsDisplay = true
    }

    // MARK: - Live Hover Media Playback

    private func updateHoverMediaTarget(atWorldPoint worldPt: CGPoint) {
        let hit = topItem(at: worldPt)
        let playableHit: BoardItem? = {
            guard let hit else { return nil }
            switch hit.kind {
            case .video, .livePhoto, .gif: return hit
            default: return nil
            }
        }()

        if playableHit?.id == hoveredItemID { return }

        teardownHoverPlayback()
        hoveredItemID = playableHit?.id
        guard let item = playableHit else { return }

        if item.kind == .video || item.kind == .livePhoto {
            let videoFilename = item.kind == .livePhoto ? item.pairedVideoFilename : item.mediaAssetFilename
            guard let filename = videoFilename else { return }
            let url = controller.store.assetURL(projectID: controller.project.id, filename: filename)
            guard FileManager.default.fileExists(atPath: url.path) else { return }

            let playerItem = AVPlayerItem(url: url)
            let queue = AVQueuePlayer(playerItem: playerItem)
            queue.isMuted = true
            let looper = AVPlayerLooper(player: queue, templateItem: playerItem)

            let pLayer = AVPlayerLayer(player: queue)
            pLayer.videoGravity = .resizeAspectFill
            pLayer.cornerRadius = 8
            pLayer.masksToBounds = true
            positionHoverPlayerLayer(pLayer, for: item)

            self.layer?.addSublayer(pLayer)
            self.hoverPlayer = queue
            self.hoverLooper = looper
            self.hoverPlayerLayer = pLayer
            queue.play()
        } else if item.kind == .gif, let filename = item.mediaAssetFilename {
            let url = controller.store.assetURL(projectID: controller.project.id, filename: filename)
            guard let seq = MediaLoader.shared.loadGIFSequence(url: url) else { return }
            self.hoverGIFSequence = seq
            self.hoverGIFFrameIndex = 0
            self.hoverGIFFrame = seq.frames.first
            scheduleNextGIFFrame()
        }
    }

    private func positionHoverPlayerLayer(_ pLayer: AVPlayerLayer, for item: BoardItem) {
        let vp = controller.project.viewport
        let centerView = CanvasMath.worldToView(CGPoint(x: item.frame.midX, y: item.frame.midY), viewport: vp)
        let w = CGFloat(item.width * vp.zoom)
        let h = CGFloat(item.height * vp.zoom)
        pLayer.transform = CATransform3DIdentity
        pLayer.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        pLayer.position = centerView
        if abs(item.rotationDegrees) > 0.0001 {
            pLayer.transform = CATransform3DMakeRotation(CGFloat(item.rotationDegrees * .pi / 180.0), 0, 0, 1)
        }
    }

    private func scheduleNextGIFFrame() {
        hoverGIFTimer?.cancel()
        guard let seq = hoverGIFSequence, !seq.frames.isEmpty else { return }
        let delay = seq.durations[hoverGIFFrameIndex % seq.durations.count]
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + delay)
        timer.setEventHandler { [weak self] in
            Task { @MainActor in
                guard let self, let seq = self.hoverGIFSequence, !seq.frames.isEmpty else { return }
                self.hoverGIFFrameIndex = (self.hoverGIFFrameIndex + 1) % seq.frames.count
                self.hoverGIFFrame = seq.frames[self.hoverGIFFrameIndex]
                self.needsDisplay = true
                self.scheduleNextGIFFrame()
            }
        }
        timer.resume()
        hoverGIFTimer = timer
    }

    private func updateHoverPlayerFrame() {
        guard let id = hoveredItemID,
              let pLayer = hoverPlayerLayer,
              let item = controller.project.items.first(where: { $0.id == id }) else {
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        positionHoverPlayerLayer(pLayer, for: item)
        CATransaction.commit()
    }

    private func teardownHoverPlayback() {
        hoverPlayer?.pause()
        hoverPlayerLayer?.removeFromSuperlayer()
        hoverPlayerLayer = nil
        hoverLooper = nil
        hoverPlayer = nil

        hoverGIFTimer?.cancel()
        hoverGIFTimer = nil
        hoverGIFSequence = nil
        hoverGIFFrame = nil
    }

    // MARK: - Embedded WKWebView Management (Native pageZoom Locked to Canvas Zoom)

    private func syncWebViews() {
        let activeEmbeds = controller.project.items.filter { !$0.isHidden && $0.kind == .webLink && $0.isWebEmbedActive }
        let activeIDs = Set(activeEmbeds.map(\.id))

        for (id, wv) in webViews where !activeIDs.contains(id) {
            wv.stopLoading()
            wv.removeFromSuperview()
            webViews.removeValue(forKey: id)
        }

        let vp = controller.project.viewport
        let zoom = CGFloat(vp.zoom)
        let headerH: CGFloat = 34.0 * zoom

        for item in activeEmbeds {
            let vr = CanvasMath.worldRectToView(item.frame, viewport: vp)
            let wvFrame = CGRect(
                x: vr.minX + 2 * zoom,
                y: vr.minY + headerH,
                width: max(40, vr.width - 4 * zoom),
                height: max(30, vr.height - headerH - 2 * zoom)
            )

            let wv: WKWebView
            if let existing = webViews[item.id] {
                wv = existing
            } else {
                let cfg = WKWebViewConfiguration()
                cfg.websiteDataStore = .default()
                let created = WKWebView(frame: wvFrame, configuration: cfg)
                created.wantsLayer = true
                created.layer?.cornerRadius = 7
                created.layer?.masksToBounds = true
                if let urlStr = item.urlString, let url = URL(string: urlStr) {
                    created.load(URLRequest(url: url))
                }
                addSubview(created)
                webViews[item.id] = created
                wv = created
            }
            wv.frame = wvFrame
            // Scale page content smoothly with canvas zoom instead of reflowing CSS layout
            if abs(wv.pageZoom - zoom) > 0.005 {
                wv.pageZoom = max(0.2, min(zoom, 5.0))
            }
            wv.isHidden = !bounds.intersects(vr) || abs(item.rotationDegrees) > 1.0
        }
    }

    // MARK: - Handle Geometry, Cursor Feedback & Hit Testing

    private func handleViewPositions(for item: BoardItem) -> [(HandleKind, CGPoint)] {
        let vp = controller.project.viewport
        let hw = item.width / 2.0
        let hh = item.height / 2.0
        let localPoints: [(HandleKind, CGPoint)] = [
            (.topLeft, CGPoint(x: -hw, y: -hh)),
            (.topRight, CGPoint(x: hw, y: -hh)),
            (.bottomLeft, CGPoint(x: -hw, y: hh)),
            (.bottomRight, CGPoint(x: hw, y: hh)),
            (.top, CGPoint(x: 0, y: -hh)),
            (.bottom, CGPoint(x: 0, y: hh)),
            (.left, CGPoint(x: -hw, y: 0)),
            (.right, CGPoint(x: hw, y: 0))
        ]
        var result = localPoints.map { kind, localPt in
            let wPt = BoardLayoutEngine.itemLocalToWorld(localPt, item: item)
            return (kind, CanvasMath.worldToView(wPt, viewport: vp))
        }

        // Dedicated rotation handle 26 pt above the item's top center in screen space
        let topMidView = CanvasMath.worldToView(BoardLayoutEngine.itemLocalToWorld(CGPoint(x: 0, y: -hh), item: item), viewport: vp)
        let centerView = CanvasMath.worldToView(CGPoint(x: item.frame.midX, y: item.frame.midY), viewport: vp)
        let vx = topMidView.x - centerView.x
        let vy = topMidView.y - centerView.y
        let len = max(hypot(vx, vy), 1.0)
        let rotHandleView = CGPoint(x: topMidView.x + (vx / len) * 26.0, y: topMidView.y + (vy / len) * 26.0)
        result.append((.rotate, rotHandleView))
        return result
    }

    private func hitTestSelectionHandle(atViewPoint viewPt: CGPoint) -> (BoardItem, HandleKind)? {
        // Show and hit-test handles on selected unlocked items (highest zIndex first)
        let selectedItems = controller.project.items
            .filter { controller.selectedItemIDs.contains($0.id) && !$0.isLocked && !$0.isHidden }
            .sorted { $0.zIndex > $1.zIndex }

        let hitRadius: CGFloat = 14.0
        for item in selectedItems {
            let handles = handleViewPositions(for: item)
            // Test rotation handle & corners first, then edge midpoints
            for (kind, pt) in handles where kind == .rotate {
                if hypot(viewPt.x - pt.x, viewPt.y - pt.y) <= hitRadius {
                    return (item, .rotate)
                }
            }
            for (kind, pt) in handles where kind == .topLeft || kind == .topRight || kind == .bottomLeft || kind == .bottomRight {
                if hypot(viewPt.x - pt.x, viewPt.y - pt.y) <= hitRadius {
                    return (item, kind)
                }
            }
            for (kind, pt) in handles where kind == .top || kind == .bottom || kind == .left || kind == .right {
                if hypot(viewPt.x - pt.x, viewPt.y - pt.y) <= hitRadius - 2.0 {
                    return (item, kind)
                }
            }

            // PureRef/Figma outer-corner rotation zone (14..28 pt outside corners)
            let centerView = CanvasMath.worldToView(CGPoint(x: item.frame.midX, y: item.frame.midY), viewport: controller.project.viewport)
            for (kind, pt) in handles where kind == .topLeft || kind == .topRight || kind == .bottomLeft || kind == .bottomRight {
                let d = hypot(viewPt.x - pt.x, viewPt.y - pt.y)
                if d > hitRadius && d <= 26.0 {
                    let outerDot = (viewPt.x - pt.x) * (pt.x - centerView.x) + (viewPt.y - pt.y) * (pt.y - centerView.y)
                    if outerDot > 0 {
                        return (item, .rotate)
                    }
                }
            }
        }
        return nil
    }

    private func updateCursor(atViewPoint viewPt: CGPoint) {
        if isSpaceHeld || controller.activeTool == .hand {
            NSCursor.openHand.set()
            return
        }
        if controller.activeTool == .pen || controller.activeTool == .arrow || controller.activeTool == .shape || controller.activeTool == .frame {
            NSCursor.crosshair.set()
            return
        }
        if let (_, handle) = hitTestSelectionHandle(atViewPoint: viewPt) {
            switch handle {
            case .left, .right: NSCursor.resizeLeftRight.set()
            case .top, .bottom: NSCursor.resizeUpDown.set()
            case .rotate: NSCursor.pointingHand.set()
            case .topLeft, .topRight, .bottomLeft, .bottomRight: NSCursor.crosshair.set()
            }
            return
        }
        if let (_, strokeHandle) = hitTestSelectedStrokeHandle(atViewPoint: viewPt) {
            switch strokeHandle {
            case .vertex, .edgeMidpoint: NSCursor.crosshair.set()
            case .rotate: NSCursor.pointingHand.set()
            case .resize(let h):
                switch h {
                case .left, .right: NSCursor.resizeLeftRight.set()
                case .top, .bottom: NSCursor.resizeUpDown.set()
                default: NSCursor.crosshair.set()
                }
            }
            return
        }
        NSCursor.arrow.set()
    }

    // MARK: - Drawn Polygon / Shape Handles & Magnetic Arrow Anchors

    private func strokeTightBounds(_ stroke: InkStroke) -> CGRect? {
        guard let first = stroke.points.first else { return nil }
        var minX = first.x, maxX = first.x
        var minY = first.y, maxY = first.y
        for p in stroke.points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, maxY - minY))
    }

    private func strokeCentroid(_ stroke: InkStroke) -> CGPoint {
        let count = stroke.uniqueVertexCount
        guard count > 0 else { return .zero }
        var sx = 0.0, sy = 0.0
        for i in 0..<count {
            sx += stroke.points[i].x
            sy += stroke.points[i].y
        }
        return CGPoint(x: sx / Double(count), y: sy / Double(count))
    }

    private func strokeAnchors(for stroke: InkStroke) -> [(vertexIndex: Int?, anchor: ConnectionAnchor, point: CGPoint, normal: CGPoint)] {
        guard stroke.points.count >= 2 else { return [] }
        let center = strokeCentroid(stroke)
        var result: [(vertexIndex: Int?, anchor: ConnectionAnchor, point: CGPoint, normal: CGPoint)] = []

        if stroke.isEditablePolygon {
            let uniqueCount = stroke.uniqueVertexCount
            for i in 0..<uniqueCount {
                let pt = CGPoint(x: stroke.points[i].x, y: stroke.points[i].y)
                let dx = pt.x - center.x
                let dy = pt.y - center.y
                let len = max(hypot(dx, dy), 1.0)
                result.append((vertexIndex: i, anchor: .auto, point: pt, normal: CGPoint(x: dx / len, y: dy / len)))
            }
            // Also provide magnetic midpoint anchors along each polygon edge
            let edgeCount = stroke.hasSharedClosingPoint ? uniqueCount : max(0, uniqueCount - 1)
            for i in 0..<edgeCount {
                let a = stroke.points[i]
                let b = stroke.points[(i + 1) % uniqueCount]
                let mid = CGPoint(x: (a.x + b.x) / 2.0, y: (a.y + b.y) / 2.0)
                let dx = mid.x - center.x
                let dy = mid.y - center.y
                let len = max(hypot(dx, dy), 1.0)
                let anchor = nearestCardinalAnchor(dx: dx, dy: dy)
                result.append((vertexIndex: nil, anchor: anchor, point: mid, normal: CGPoint(x: dx / len, y: dy / len)))
            }
            return result
        }

        // Smooth closed/freehand shapes (circles, ellipses, doodles): 8 cardinal/corner perimeter points
        guard let box = strokeTightBounds(stroke) else { return [] }
        let cardinals: [(ConnectionAnchor, CGPoint, CGPoint)] = [
            (.top, CGPoint(x: box.midX, y: box.minY), CGPoint(x: 0, y: -1)),
            (.right, CGPoint(x: box.maxX, y: box.midY), CGPoint(x: 1, y: 0)),
            (.bottom, CGPoint(x: box.midX, y: box.maxY), CGPoint(x: 0, y: 1)),
            (.left, CGPoint(x: box.minX, y: box.midY), CGPoint(x: -1, y: 0)),
            (.topLeft, CGPoint(x: box.minX, y: box.minY), CGPoint(x: -0.707, y: -0.707)),
            (.topRight, CGPoint(x: box.maxX, y: box.minY), CGPoint(x: 0.707, y: -0.707)),
            (.bottomRight, CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: 0.707, y: 0.707)),
            (.bottomLeft, CGPoint(x: box.minX, y: box.maxY), CGPoint(x: -0.707, y: 0.707))
        ]
        for (anchor, boxPt, normal) in cardinals {
            // Snap to the closest actual point on the stroke loop so circles/ellipses connect right on the curve
            var bestPt = boxPt
            var bestDist = CGFloat.greatestFiniteMagnitude
            for pt in stroke.points {
                let p = CGPoint(x: pt.x, y: pt.y)
                let d = hypot(p.x - boxPt.x, p.y - boxPt.y)
                if d < bestDist {
                    bestDist = d
                    bestPt = p
                }
            }
            result.append((vertexIndex: nil, anchor: anchor, point: bestPt, normal: normal))
        }
        return result
    }

    private func nearestCardinalAnchor(dx: CGFloat, dy: CGFloat) -> ConnectionAnchor {
        let angle = atan2(dy, dx) * 180.0 / .pi
        switch angle {
        case -22.5..<22.5: return .right
        case 22.5..<67.5: return .bottomRight
        case 67.5..<112.5: return .bottom
        case 112.5..<157.5: return .bottomLeft
        case -67.5..<(-22.5): return .topRight
        case -112.5..<(-67.5): return .top
        case -157.5..<(-112.5): return .topLeft
        default: return .left
        }
    }

    private func nearestStrokeAnchor(
        for stroke: InkStroke,
        to worldPt: CGPoint
    ) -> (vertexIndex: Int?, anchor: ConnectionAnchor, point: CGPoint, normal: CGPoint) {
        let anchors = strokeAnchors(for: stroke)
        if let best = anchors.min(by: { hypot($0.point.x - worldPt.x, $0.point.y - worldPt.y) < hypot($1.point.x - worldPt.x, $1.point.y - worldPt.y) }) {
            return best
        }
        let c = strokeCentroid(stroke)
        return (nil, .auto, c, CGPoint(x: 1, y: 0))
    }

    private func resolveStrokeConnectionAnchor(
        for stroke: InkStroke,
        vertexIndex: Int?,
        anchor: ConnectionAnchor,
        toward target: CGPoint
    ) -> (point: CGPoint, normal: CGPoint) {
        let center = strokeCentroid(stroke)
        if let vIdx = vertexIndex, vIdx >= 0 && vIdx < stroke.points.count {
            let pt = CGPoint(x: stroke.points[vIdx].x, y: stroke.points[vIdx].y)
            let dx = pt.x - center.x
            let dy = pt.y - center.y
            let len = max(hypot(dx, dy), 1.0)
            return (pt, CGPoint(x: dx / len, y: dy / len))
        }
        let anchors = strokeAnchors(for: stroke)
        if anchor != .auto, let exact = anchors.first(where: { $0.anchor == anchor && $0.vertexIndex == nil }) {
            return (exact.point, exact.normal)
        }
        let nearest = nearestStrokeAnchor(for: stroke, to: target)
        return (nearest.point, nearest.normal)
    }

    private func strokeHandleViewPositions(for stroke: InkStroke) -> [(StrokeHandleKind, CGPoint)] {
        guard let box = strokeTightBounds(stroke) else { return [] }
        let vp = controller.project.viewport
        var result: [(StrokeHandleKind, CGPoint)] = []

        if stroke.isEditablePolygon {
            let uniqueCount = stroke.uniqueVertexCount
            for i in 0..<uniqueCount {
                let pt = CanvasMath.worldToView(CGPoint(x: stroke.points[i].x, y: stroke.points[i].y), viewport: vp)
                result.append((.vertex(i), pt))
            }
            let edgeCount = stroke.hasSharedClosingPoint ? uniqueCount : max(0, uniqueCount - 1)
            for i in 0..<edgeCount {
                let a = stroke.points[i]
                let b = stroke.points[(i + 1) % uniqueCount]
                let mid = CanvasMath.worldToView(CGPoint(x: (a.x + b.x) / 2.0, y: (a.y + b.y) / 2.0), viewport: vp)
                result.append((.edgeMidpoint(i), mid))
            }
        } else {
            let boxPts: [(HandleKind, CGPoint)] = [
                (.topLeft, CGPoint(x: box.minX, y: box.minY)),
                (.topRight, CGPoint(x: box.maxX, y: box.minY)),
                (.bottomLeft, CGPoint(x: box.minX, y: box.maxY)),
                (.bottomRight, CGPoint(x: box.maxX, y: box.maxY)),
                (.top, CGPoint(x: box.midX, y: box.minY)),
                (.bottom, CGPoint(x: box.midX, y: box.maxY)),
                (.left, CGPoint(x: box.minX, y: box.midY)),
                (.right, CGPoint(x: box.maxX, y: box.midY))
            ]
            for (kind, pt) in boxPts {
                result.append((.resize(kind), CanvasMath.worldToView(pt, viewport: vp)))
            }
        }

        let topMidView = CanvasMath.worldToView(CGPoint(x: box.midX, y: box.minY), viewport: vp)
        result.append((.rotate, CGPoint(x: topMidView.x, y: topMidView.y - 26.0)))
        return result
    }

    private func hitTestSelectedStrokeHandle(atViewPoint viewPt: CGPoint) -> (InkStroke, StrokeHandleKind)? {
        let selectedStrokes = controller.project.strokes
            .filter { controller.selectedStrokeIDs.contains($0.id) }
            .sorted { $0.zIndex > $1.zIndex }

        let hitRadius: CGFloat = 14.0
        for stroke in selectedStrokes {
            let handles = strokeHandleViewPositions(for: stroke)
            // Prioritize vertex corners and rotation knob first, then edge midpoints / resize handles
            for (kind, pt) in handles {
                if case .vertex = kind, hypot(viewPt.x - pt.x, viewPt.y - pt.y) <= hitRadius {
                    return (stroke, kind)
                }
                if case .rotate = kind, hypot(viewPt.x - pt.x, viewPt.y - pt.y) <= hitRadius {
                    return (stroke, kind)
                }
            }
            for (kind, pt) in handles {
                if case .resize = kind, hypot(viewPt.x - pt.x, viewPt.y - pt.y) <= hitRadius {
                    return (stroke, kind)
                }
                if case .edgeMidpoint = kind, hypot(viewPt.x - pt.x, viewPt.y - pt.y) <= 11.0 {
                    return (stroke, kind)
                }
            }
        }
        return nil
    }

    /// Click-through aware item hit-testing:
    /// Always lets users click through a `.frame` interior to reach photos, text, or shapes behind it,
    /// while still allowing grabbing a `.frame` via its title header, its border, or empty interior space.
    private func topItem(at worldPoint: CGPoint) -> BoardItem? {
        let visible = controller.project.items.filter { !$0.isHidden }
        let nonFrames = visible.filter { $0.kind != .frame }.sorted { $0.zIndex > $1.zIndex }
        let frames = visible.filter { $0.kind == .frame }.sorted { $0.zIndex > $1.zIndex }

        // If user explicitly clicked the title strip or outer border of a frame above everything, select the frame
        let borderHitWorld = 10.0 / max(controller.project.viewport.zoom, 0.25)
        let titleBarWorld = 28.0 / max(controller.project.viewport.zoom, 0.25)
        let topNonFrame = nonFrames.first { BoardLayoutEngine.contains(worldPoint: worldPoint, in: $0) }
        let topFrame = frames.first { BoardLayoutEngine.contains(worldPoint: worldPoint, in: $0) }

        if let f = topFrame {
            let local = BoardLayoutEngine.worldToItemLocal(worldPoint, item: f)
            let onBorder = abs(abs(Double(local.x)) - f.width / 2.0) <= borderHitWorld
                || abs(abs(Double(local.y)) - f.height / 2.0) <= borderHitWorld
            let onHeader = !f.title.isEmpty && (Double(local.y) <= -f.height / 2.0 + titleBarWorld)
            if (onBorder || onHeader) && (topNonFrame == nil || f.zIndex >= topNonFrame!.zIndex) {
                return f
            }
        }

        // Otherwise always click through frame interiors to hit photos, text, shapes, or notes underneath
        if let hit = topNonFrame {
            return hit
        }
        return topFrame
    }

    private func findMagneticSnap(atWorldPoint worldPt: CGPoint, excludingItemID: String?, excludingStrokeID: String?) -> SnapCandidate? {
        let snapDistWorld: CGFloat = 24.0 / max(CGFloat(controller.project.viewport.zoom), 0.25)
        let visibleItems = controller.project.items
            .filter { !$0.isHidden && $0.id != excludingItemID }
            .sorted { $0.zIndex > $1.zIndex }
        let eligibleStrokes = controller.project.strokes
            .filter { $0.id != excludingStrokeID && $0.points.count >= 2 }
            .sorted { $0.zIndex > $1.zIndex }

        // First check explicit proximity to any vertex/edge anchor across items AND drawn polygons/shapes
        var best: (candidate: SnapCandidate, dist: CGFloat)?
        for item in visibleItems {
            for entry in BoardLayoutEngine.edgeAnchors(for: item) {
                let d = hypot(entry.point.x - worldPt.x, entry.point.y - worldPt.y)
                if d <= snapDistWorld && (best == nil || d < best!.dist) {
                    best = (SnapCandidate(itemID: item.id, strokeID: nil, strokeVertexIndex: nil, anchor: entry.anchor, point: entry.point, normal: entry.normal), d)
                }
            }
        }
        for stroke in eligibleStrokes {
            for entry in strokeAnchors(for: stroke) {
                let d = hypot(entry.point.x - worldPt.x, entry.point.y - worldPt.y)
                if d <= snapDistWorld && (best == nil || d < best!.dist) {
                    best = (SnapCandidate(itemID: nil, strokeID: stroke.id, strokeVertexIndex: entry.vertexIndex, anchor: entry.anchor, point: entry.point, normal: entry.normal), d)
                }
            }
        }
        if let best { return best.candidate }

        // If cursor is inside a drawn closed polygon/shape, snap to its nearest vertex/edge anchor
        if let hitStroke = eligibleStrokes.first(where: { stroke in
            guard stroke.points.count >= 3 else { return false }
            let path = CGMutablePath()
            path.move(to: CGPoint(x: stroke.points[0].x, y: stroke.points[0].y))
            for p in stroke.points.dropFirst() {
                path.addLine(to: CGPoint(x: p.x, y: p.y))
            }
            path.closeSubpath()
            return path.contains(worldPt, using: .evenOdd)
        }) {
            let nearest = nearestStrokeAnchor(for: hitStroke, to: worldPt)
            return SnapCandidate(itemID: nil, strokeID: hitStroke.id, strokeVertexIndex: nearest.vertexIndex, anchor: nearest.anchor, point: nearest.point, normal: nearest.normal)
        }

        // If cursor is inside an item, snap to its nearest outer side anchor
        if let hit = visibleItems.first(where: { BoardLayoutEngine.contains(worldPoint: worldPt, in: $0) }) {
            let nearest = BoardLayoutEngine.nearestAnchor(for: hit, to: worldPt)
            return SnapCandidate(itemID: hit.id, strokeID: nil, strokeVertexIndex: nil, anchor: nearest.anchor, point: nearest.point, normal: nearest.normal)
        }
        return nil
    }

    private func hitTestSelectedArrowEndpoint(atViewPoint viewPt: CGPoint) -> (String, Bool)? {
        let vp = controller.project.viewport
        let itemsByID = Dictionary(uniqueKeysWithValues: controller.project.items.map { ($0.id, $0) })
        for conn in controller.project.connections where controller.selectedConnectionIDs.contains(conn.id) {
            let geom = resolvedConnectionGeometry(for: conn, itemsByID: itemsByID)
            let va = CanvasMath.worldToView(geom.start, viewport: vp)
            let vb = CanvasMath.worldToView(geom.end, viewport: vp)
            if hypot(viewPt.x - vb.x, viewPt.y - vb.y) <= 13.0 {
                return (conn.id, false)
            }
            if hypot(viewPt.x - va.x, viewPt.y - va.y) <= 13.0 {
                return (conn.id, true)
            }
        }
        return nil
    }

    private func connectionHit(atWorldPoint pt: CGPoint) -> BoardConnection? {
        let itemsByID = Dictionary(uniqueKeysWithValues: controller.project.items.map { ($0.id, $0) })
        let zoom = max(CGFloat(controller.project.viewport.zoom), 0.25)

        for conn in controller.project.connections.reversed() {
            let threshold = max(18.0 / zoom, CGFloat(conn.lineWidth) + 8.0 / zoom)
            let geom = resolvedConnectionGeometry(for: conn, itemsByID: itemsByID)
            let polyline = sampledConnectionPolyline(geom: geom, curveStyle: conn.curveStyle)
            for i in 1..<polyline.count {
                if distanceFromPoint(pt, toSegment: (polyline[i - 1], polyline[i])) <= threshold {
                    return conn
                }
            }
            // Also allow clicking directly on the arrow's label area
            if !conn.label.isEmpty {
                let mid = polyline[polyline.count / 2]
                let labelHalfW = max(28.0, CGFloat(conn.label.count) * CGFloat(conn.labelFontSize) * 0.4)
                let labelHalfH = max(16.0, CGFloat(conn.labelFontSize) * 1.1)
                let labelBox = CGRect(x: mid.x - labelHalfW, y: mid.y - labelHalfH, width: labelHalfW * 2, height: labelHalfH * 2)
                if labelBox.contains(pt) {
                    return conn
                }
            }
        }
        return nil
    }

    private func strokeHit(atWorldPoint pt: CGPoint) -> InkStroke? {
        let threshold: CGFloat = 14.0 / max(CGFloat(controller.project.viewport.zoom), 0.25)
        let orderedStrokes = controller.project.strokes.sorted { $0.zIndex > $1.zIndex }
        for stroke in orderedStrokes {
            guard stroke.points.count >= 2 else { continue }
            for i in 1..<stroke.points.count {
                let a = CGPoint(x: stroke.points[i - 1].x, y: stroke.points[i - 1].y)
                let b = CGPoint(x: stroke.points[i].x, y: stroke.points[i].y)
                if distanceFromPoint(pt, toSegment: (a, b)) <= threshold + CGFloat(stroke.baseWidth) {
                    return stroke
                }
            }
            // Allow clicking anywhere inside a filled or labeled closed hand-drawn shape/polygon
            if (stroke.fillColorHex != nil && stroke.fillOpacity > 0.05 || (stroke.isClosed && !stroke.label.isEmpty)) && stroke.points.count >= 3 {
                let path = CGMutablePath()
                path.move(to: CGPoint(x: stroke.points[0].x, y: stroke.points[0].y))
                for p in stroke.points.dropFirst() {
                    path.addLine(to: CGPoint(x: p.x, y: p.y))
                }
                path.closeSubpath()
                if path.contains(pt, using: .evenOdd) {
                    return stroke
                }
            }
        }
        return nil
    }

    private func distanceFromPoint(_ p: CGPoint, toSegment seg: (CGPoint, CGPoint)) -> CGFloat {
        let dx = seg.1.x - seg.0.x
        let dy = seg.1.y - seg.0.y
        let lenSq = dx * dx + dy * dy
        guard lenSq > 0.001 else { return hypot(p.x - seg.0.x, p.y - seg.0.y) }
        let t = max(0, min(1, ((p.x - seg.0.x) * dx + (p.y - seg.0.y) * dy) / lenSq))
        let proj = CGPoint(x: seg.0.x + t * dx, y: seg.0.y + t * dy)
        return hypot(p.x - proj.x, p.y - proj.y)
    }

    private struct ConnectionGeometry {
        let start: CGPoint
        let end: CGPoint
        let startNormal: CGPoint
        let endNormal: CGPoint
    }

    private func resolvedConnectionGeometry(
        for conn: BoardConnection,
        itemsByID: [String: BoardItem],
        strokesByID: [String: InkStroke]? = nil
    ) -> ConnectionGeometry {
        let fromItem = conn.fromItemID.flatMap { itemsByID[$0] }
        let toItem = conn.toItemID.flatMap { itemsByID[$0] }
        let sMap = strokesByID ?? Dictionary(uniqueKeysWithValues: controller.project.strokes.map { ($0.id, $0) })
        let fromStroke = conn.fromStrokeID.flatMap { sMap[$0] }
        let toStroke = conn.toStrokeID.flatMap { sMap[$0] }

        let targetForFrom: CGPoint = {
            if let b = toItem {
                if conn.toAnchor != .auto {
                    return BoardLayoutEngine.resolvedAnchor(for: b, anchor: conn.toAnchor, towardPoint: .zero).point
                }
                return CGPoint(x: b.frame.midX, y: b.frame.midY)
            }
            if let bs = toStroke {
                return resolveStrokeConnectionAnchor(
                    for: bs,
                    vertexIndex: conn.toStrokeVertexIndex,
                    anchor: conn.toAnchor,
                    toward: strokeCentroid(bs)
                ).point
            }
            return CGPoint(x: conn.endX, y: conn.endY)
        }()

        let startAnchor: (point: CGPoint, normal: CGPoint) = {
            if let a = fromItem {
                return BoardLayoutEngine.resolvedAnchor(for: a, anchor: conn.fromAnchor, towardPoint: targetForFrom)
            }
            if let aStroke = fromStroke {
                return resolveStrokeConnectionAnchor(
                    for: aStroke,
                    vertexIndex: conn.fromStrokeVertexIndex,
                    anchor: conn.fromAnchor,
                    toward: targetForFrom
                )
            }
            let p = CGPoint(x: conn.startX, y: conn.startY)
            let dx = targetForFrom.x - p.x
            let dy = targetForFrom.y - p.y
            let len = max(hypot(dx, dy), 1.0)
            return (p, CGPoint(x: dx / len, y: dy / len))
        }()

        let endAnchor: (point: CGPoint, normal: CGPoint) = {
            if let b = toItem {
                return BoardLayoutEngine.resolvedAnchor(for: b, anchor: conn.toAnchor, towardPoint: startAnchor.point)
            }
            if let bStroke = toStroke {
                return resolveStrokeConnectionAnchor(
                    for: bStroke,
                    vertexIndex: conn.toStrokeVertexIndex,
                    anchor: conn.toAnchor,
                    toward: startAnchor.point
                )
            }
            let p = CGPoint(x: conn.endX, y: conn.endY)
            let dx = startAnchor.point.x - p.x
            let dy = startAnchor.point.y - p.y
            let len = max(hypot(dx, dy), 1.0)
            return (p, CGPoint(x: dx / len, y: dy / len))
        }()

        return ConnectionGeometry(
            start: startAnchor.point,
            end: endAnchor.point,
            startNormal: startAnchor.normal,
            endNormal: endAnchor.normal
        )
    }

    private func resolvedEndpoints(for conn: BoardConnection, itemsByID: [String: BoardItem]) -> (CGPoint, CGPoint) {
        let g = resolvedConnectionGeometry(for: conn, itemsByID: itemsByID)
        return (g.start, g.end)
    }

    private func bezierControlPoints(for geom: ConnectionGeometry) -> (c1: CGPoint, c2: CGPoint) {
        let dist = hypot(geom.end.x - geom.start.x, geom.end.y - geom.start.y)
        let handleLen = min(max(dist * 0.36, 32.0), 180.0)
        let c1 = CGPoint(x: geom.start.x + geom.startNormal.x * handleLen, y: geom.start.y + geom.startNormal.y * handleLen)
        let c2 = CGPoint(x: geom.end.x + geom.endNormal.x * handleLen, y: geom.end.y + geom.endNormal.y * handleLen)
        return (c1, c2)
    }

    private func elbowWaypoints(for geom: ConnectionGeometry) -> [CGPoint] {
        let a = geom.start
        let b = geom.end
        let horizontalStart = abs(geom.startNormal.x) >= abs(geom.startNormal.y)
        if horizontalStart {
            let midX = (a.x + b.x) / 2.0
            return [a, CGPoint(x: midX, y: a.y), CGPoint(x: midX, y: b.y), b]
        } else {
            let midY = (a.y + b.y) / 2.0
            return [a, CGPoint(x: a.x, y: midY), CGPoint(x: b.x, y: midY), b]
        }
    }

    private func sampledConnectionPolyline(geom: ConnectionGeometry, curveStyle: ConnectionCurveStyle) -> [CGPoint] {
        switch curveStyle {
        case .straight:
            return [geom.start, geom.end]
        case .elbow:
            return elbowWaypoints(for: geom)
        case .curved:
            let (c1, c2) = bezierControlPoints(for: geom)
            let steps = 16
            var pts: [CGPoint] = []
            pts.reserveCapacity(steps + 1)
            for i in 0...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let mt = 1.0 - t
                let x = mt * mt * mt * geom.start.x + 3 * mt * mt * t * c1.x + 3 * mt * t * t * c2.x + t * t * t * geom.end.x
                let y = mt * mt * mt * geom.start.y + 3 * mt * mt * t * c1.y + 3 * mt * t * t * c2.y + t * t * t * geom.end.y
                pts.append(CGPoint(x: x, y: y))
            }
            return pts
        }
    }

    private func normalizedRect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    // MARK: - CoreGraphics Drawing (120 Hz Crisp Vector + Rotated Rendering)

    public override func draw(_ dirtyRect: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        let project = controller.project
        let vp = project.viewport

        // 1. Project Backdrop
        drawBackdrop(in: bounds, project: project, cg: cg)

        // 2. Adaptive Infinite Grid
        if project.gridStyle != .none && project.backgroundOpacity > 0.04 {
            drawGrid(in: bounds, viewport: vp, style: project.gridStyle, cg: cg)
        }

        // 3. Unified Z-Order Pass: Board Items, Diagram Arrows, and Drawn Shapes/Strokes interleaved cleanly by zIndex
        let visibleItems = project.items.filter { !$0.isHidden }
        let itemsByID = Dictionary(uniqueKeysWithValues: visibleItems.map { ($0.id, $0) })
        let connsByID = Dictionary(uniqueKeysWithValues: project.connections.map { ($0.id, $0) })
        let strokesByID = Dictionary(uniqueKeysWithValues: project.strokes.map { ($0.id, $0) })

        for entry in controller.orderedLayerEntries {
            switch entry.ref {
            case .item(let id):
                guard let item = itemsByID[id] else { continue }
                let aabbView = CanvasMath.worldRectToView(BoardLayoutEngine.worldAABB(of: item), viewport: vp)
                guard aabbView.intersects(bounds.insetBy(dx: -50, dy: -50)) else { continue }
                drawItem(item, viewport: vp, cg: cg)

            case .connection(let id):
                guard let conn = connsByID[id] else { continue }
                let geom = resolvedConnectionGeometry(for: conn, itemsByID: itemsByID, strokesByID: strokesByID)
                let isSelected = controller.selectedConnectionIDs.contains(conn.id)
                drawArrow(geom: geom, conn: conn, viewport: vp, isSelected: isSelected, cg: cg)

            case .stroke(let id):
                guard let stroke = strokesByID[id] else { continue }
                let isSelected = controller.selectedStrokeIDs.contains(stroke.id)
                drawInkStroke(stroke, viewport: vp, isSelected: isSelected, cg: cg)
            }
        }

        // 4. Screen-Space Selection Handles (Items + Polygon Vertices/Resize/Rotate for Strokes) & Magnetic Anchors
        for item in visibleItems where controller.selectedItemIDs.contains(item.id) {
            drawSelectionHandles(for: item, cg: cg)
        }
        for stroke in project.strokes where controller.selectedStrokeIDs.contains(stroke.id) {
            drawStrokeSelectionHandles(for: stroke, cg: cg)
        }
        if let snapItemID = hoveredSnapItemID, let item = itemsByID[snapItemID] {
            drawMagneticAnchors(for: item, activeSnap: activeArrowSnap, viewport: vp, cg: cg)
        }
        if let snapStrokeID = hoveredSnapStrokeID, let stroke = strokesByID[snapStrokeID] {
            drawMagneticStrokeAnchors(for: stroke, activeSnap: activeArrowSnap, viewport: vp, cg: cg)
        }

        // 5. Active Drag Previews + Lazy Mouse Guide + Eraser Ring
        switch dragMode {
        case .drawingInk(let points, let cursorWorld, _, let isClosedShape):
            let preview = InkStroke(
                points: points,
                colorHex: controller.activeColorHex,
                baseWidth: controller.activeStrokeWidth,
                brushKind: controller.activeBrushKind,
                strokeOpacity: controller.activeBrushOpacity,
                isClosed: isClosedShape,
                sketchStyle: controller.activeSketchStyle,
                sketchIntensity: controller.activeSketchIntensity,
                borderStyle: controller.activeBorderStyle,
                dashSpacing: controller.activeDashSpacing
            )
            drawInkStroke(preview, viewport: vp, isSelected: false, cg: cg)
            if controller.preferences.lazyMouseEnabled, let nib = points.last {
                let nibView = CanvasMath.worldToView(CGPoint(x: nib.x, y: nib.y), viewport: vp)
                let curView = CanvasMath.worldToView(cursorWorld, viewport: vp)
                let lazyR = CGFloat(controller.preferences.lazyMouseRadius)
                cg.saveGState()
                cg.setStrokeColor(AguacatePalette.nsColor(fromHex: "#F48FB1", alpha: 0.78).cgColor)
                cg.setLineWidth(1.2)
                cg.setLineDash(phase: 0, lengths: [4, 3])
                cg.move(to: nibView)
                cg.addLine(to: curView)
                cg.strokePath()
                cg.setLineDash(phase: 0, lengths: [])
                cg.setStrokeColor(NSColor.white.withAlphaComponent(0.35).cgColor)
                cg.strokeEllipse(in: CGRect(x: curView.x - lazyR, y: curView.y - lazyR, width: lazyR * 2, height: lazyR * 2))
                cg.restoreGState()
            }
        case .drawingArrow(let fromID, let fromStrokeID, let fromStrokeVertexIndex, let fromAnchor, let startW, let curW):
            let temp = BoardConnection(
                fromItemID: fromID,
                toItemID: activeArrowSnap?.itemID,
                fromStrokeID: fromStrokeID,
                toStrokeID: activeArrowSnap?.strokeID,
                fromStrokeVertexIndex: fromStrokeVertexIndex,
                toStrokeVertexIndex: activeArrowSnap?.strokeVertexIndex,
                fromAnchor: fromAnchor,
                toAnchor: activeArrowSnap?.anchor ?? .auto,
                startX: Double(startW.x),
                startY: Double(startW.y),
                endX: Double(curW.x),
                endY: Double(curW.y),
                colorHex: controller.activeColorHex,
                lineWidth: max(1.5, min(controller.activeStrokeWidth, 12.0)),
                style: controller.activeConnectionStyle,
                curveStyle: controller.activeConnectionCurve,
                sketchStyle: controller.activeSketchStyle,
                sketchIntensity: controller.activeSketchIntensity,
                startHead: controller.activeStartHead,
                endHead: controller.activeEndHead
            )
            let geom = resolvedConnectionGeometry(for: temp, itemsByID: itemsByID, strokesByID: strokesByID)
            drawArrow(geom: geom, conn: temp, viewport: vp, isSelected: false, cg: cg)
        case .creatingBox(_, let startW, let curW):
            let vr = CanvasMath.worldRectToView(normalizedRect(from: startW, to: curW), viewport: vp)
            let c = AguacatePalette.nsColor(fromHex: controller.activeColorHex)
            c.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: vr, xRadius: 8, yRadius: 8).fill()
            c.withAlphaComponent(0.85).setStroke()
            let p = NSBezierPath(roundedRect: vr, xRadius: 8, yRadius: 8)
            p.lineWidth = 1.5
            p.stroke()
        case .marquee(let startW, let curW):
            let vr = CanvasMath.worldRectToView(normalizedRect(from: startW, to: curW), viewport: vp)
            NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
            NSBezierPath(rect: vr).fill()
            NSColor.controlAccentColor.withAlphaComponent(0.85).setStroke()
            let p = NSBezierPath(rect: vr)
            p.lineWidth = 1.0
            p.stroke()
        default:
            break
        }

        // 8. Eraser Cursor Ring / Lazy Mouse Idle Ring / Interactive Crop / Badges
        if controller.activeTool == .eraser && bounds.contains(lastMouseViewPoint) {
            let r = CGFloat(controller.preferences.eraserRadius)
            let ringRect = CGRect(x: lastMouseViewPoint.x - r, y: lastMouseViewPoint.y - r, width: r * 2, height: r * 2)
            NSColor.white.withAlphaComponent(0.10).setFill()
            NSBezierPath(ovalIn: ringRect).fill()
            NSColor.white.withAlphaComponent(0.75).setStroke()
            let p = NSBezierPath(ovalIn: ringRect)
            p.lineWidth = 1.4
            p.stroke()
        } else if controller.activeTool == .pen && controller.preferences.lazyMouseEnabled,
                  case .none = dragMode, bounds.contains(lastMouseViewPoint) {
            let r = CGFloat(controller.preferences.lazyMouseRadius)
            let ringRect = CGRect(x: lastMouseViewPoint.x - r, y: lastMouseViewPoint.y - r, width: r * 2, height: r * 2)
            AguacatePalette.nsColor(fromHex: "#F48FB1", alpha: 0.45).setStroke()
            let p = NSBezierPath(ovalIn: ringRect)
            p.lineWidth = 1.1
            p.stroke()
        }

        if let session = cropSession {
            drawCropSessionOverlay(session, viewport: vp, cg: cg)
        }
        if let badge = liveRotationBadge {
            drawSmallPill(text: badge.text, at: badge.viewPoint, bg: NSColor.black.withAlphaComponent(0.78), fg: .white)
        }
        if let modal = modalTransform {
            drawModalTransformBanner(modal, cg: cg)
        }
    }

    private func cropWorldRect(for session: CropSession) -> CGRect {
        let f = session.fullWorldRect
        let n = session.cropNorm
        return CGRect(x: f.minX + n.minX * f.width, y: f.minY + n.minY * f.height, width: n.width * f.width, height: n.height * f.height)
    }

    private func hitTestCropHandle(session: CropSession, atViewPoint viewPt: CGPoint) -> HandleKind? {
        let cr = CanvasMath.worldRectToView(cropWorldRect(for: session), viewport: controller.project.viewport)
        let pts: [(HandleKind, CGPoint)] = [
            (.topLeft, CGPoint(x: cr.minX, y: cr.minY)),
            (.topRight, CGPoint(x: cr.maxX, y: cr.minY)),
            (.bottomLeft, CGPoint(x: cr.minX, y: cr.maxY)),
            (.bottomRight, CGPoint(x: cr.maxX, y: cr.maxY)),
            (.top, CGPoint(x: cr.midX, y: cr.minY)),
            (.bottom, CGPoint(x: cr.midX, y: cr.maxY)),
            (.left, CGPoint(x: cr.minX, y: cr.midY)),
            (.right, CGPoint(x: cr.maxX, y: cr.midY))
        ]
        for (kind, pt) in pts {
            if hypot(viewPt.x - pt.x, viewPt.y - pt.y) <= 15.0 {
                return kind
            }
        }
        return nil
    }

    private func drawCropSessionOverlay(_ session: CropSession, viewport: CanvasViewport, cg: CGContext) {
        guard let item = controller.project.items.first(where: { $0.id == session.itemID }),
              let filename = item.mediaAssetFilename else { return }
        let fullView = CanvasMath.worldRectToView(session.fullWorldRect, viewport: viewport)
        let cropView = CanvasMath.worldRectToView(cropWorldRect(for: session), viewport: viewport)
        let url = controller.store.assetURL(projectID: controller.project.id, filename: filename)
        let maxPx = Int(max(fullView.width, fullView.height) * 2.0)

        // Draw full uncropped image underneath with dimmed outside scrim
        if let img = MediaLoader.shared.loadPreviewImage(url: url, kind: item.kind, maxPixelSize: maxPx, grayscale: item.isGrayscale || controller.project.isGrayscaleCanvas) {
            NSGraphicsContext.saveGraphicsState()
            if item.flipHorizontal || item.flipVertical {
                cg.translateBy(x: fullView.midX, y: fullView.midY)
                cg.scaleBy(x: item.flipHorizontal ? -1 : 1, y: item.flipVertical ? -1 : 1)
                cg.translateBy(x: -fullView.midX, y: -fullView.midY)
            }
            img.draw(in: fullView, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }

        // Dim area outside crop box using even-odd fill
        let dimPath = NSBezierPath(rect: fullView)
        dimPath.appendRect(cropView)
        dimPath.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.62).setFill()
        dimPath.fill()

        // Rule of thirds grid inside crop rect
        cg.saveGState()
        cg.setStrokeColor(NSColor.white.withAlphaComponent(0.32).cgColor)
        cg.setLineWidth(0.9)
        for i in 1...2 {
            let frac = CGFloat(i) / 3.0
            let gx = cropView.minX + cropView.width * frac
            let gy = cropView.minY + cropView.height * frac
            cg.move(to: CGPoint(x: gx, y: cropView.minY))
            cg.addLine(to: CGPoint(x: gx, y: cropView.maxY))
            cg.move(to: CGPoint(x: cropView.minX, y: gy))
            cg.addLine(to: CGPoint(x: cropView.maxX, y: gy))
        }
        cg.strokePath()
        cg.restoreGState()

        // Crisp crop border + 8 easy-to-grab handles
        NSColor.white.setStroke()
        let border = NSBezierPath(rect: cropView)
        border.lineWidth = 2.0
        border.stroke()

        let handlePts = [
            CGPoint(x: cropView.minX, y: cropView.minY),
            CGPoint(x: cropView.maxX, y: cropView.minY),
            CGPoint(x: cropView.minX, y: cropView.maxY),
            CGPoint(x: cropView.maxX, y: cropView.maxY),
            CGPoint(x: cropView.midX, y: cropView.minY),
            CGPoint(x: cropView.midX, y: cropView.maxY),
            CGPoint(x: cropView.minX, y: cropView.midY),
            CGPoint(x: cropView.maxX, y: cropView.midY)
        ]
        for pt in handlePts {
            let r = CGRect(x: pt.x - 5.5, y: pt.y - 5.5, width: 11, height: 11)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: r).fill()
            AguacatePalette.nsColor(fromHex: "#F48FB1").setStroke()
            let p = NSBezierPath(ovalIn: r)
            p.lineWidth = 1.8
            p.stroke()
        }

        // Crop hint pill at top center
        let pctW = Int(round(session.cropNorm.width * 100))
        let pctH = Int(round(session.cropNorm.height * 100))
        let hintText = "\(L10n.shared.t("crop.banner")) (\(pctW)% × \(pctH)%)"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let sz = (hintText as NSString).size(withAttributes: attrs)
        let bannerRect = CGRect(x: (bounds.width - sz.width - 28) / 2.0, y: 54, width: sz.width + 28, height: sz.height + 14)
        NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.18, alpha: 0.92).setFill()
        NSBezierPath(roundedRect: bannerRect, xRadius: bannerRect.height / 2, yRadius: bannerRect.height / 2).fill()
        AguacatePalette.nsColor(fromHex: "#F48FB1", alpha: 0.9).setStroke()
        let bPath = NSBezierPath(roundedRect: bannerRect, xRadius: bannerRect.height / 2, yRadius: bannerRect.height / 2)
        bPath.lineWidth = 1.2
        bPath.stroke()
        (hintText as NSString).draw(at: NSPoint(x: bannerRect.minX + 14, y: bannerRect.minY + 7), withAttributes: attrs)
    }

    private func drawBackdrop(in rect: NSRect, project: BoardProject, cg: CGContext) {
        cg.clear(rect)
        let alpha = CGFloat(project.backgroundOpacity)
        if project.backgroundMode == .transparent || alpha <= 0.005 {
            if controller.isFullScreenSpace {
                // Full-screen Spaces always sit on a solid backdrop; drawing opaque black avoids
                // WindowServer alpha hit-test masking dead zones with zero visual difference.
                NSColor.black.setFill()
                NSBezierPath(rect: rect).fill()
            } else if !controller.isClickThrough {
                // Keep alpha strictly above macOS WindowServer's 0.05 hit-test threshold
                // so clicks and drags on transparent boards are never swallowed or dropped.
                NSColor.black.withAlphaComponent(0.055).setFill()
                NSBezierPath(rect: rect).fill()
            }
            return
        }

        let effectiveAlpha: CGFloat = controller.isFullScreenSpace ? 1.0 : (controller.isClickThrough ? alpha : max(alpha, 0.055))
        let bgColor = AguacatePalette.nsColor(fromHex: project.backgroundColorHex, alpha: effectiveAlpha)
        bgColor.setFill()
        NSBezierPath(rect: rect).fill()

        if project.backgroundMode == .image, let filename = project.backgroundImageFilename {
            if cachedWallpaperFilename != filename {
                let url = controller.store.assetURL(projectID: project.id, filename: filename)
                cachedWallpaperImage = MediaLoader.shared.loadPreviewImage(url: url, kind: .image, maxPixelSize: 2200)
                cachedWallpaperFilename = filename
            }
            if let img = cachedWallpaperImage {
                let aspectFill = aspectFillRect(imageSize: img.size, in: rect)
                img.draw(in: aspectFill, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
            }
        }
    }

    private func drawGrid(in rect: NSRect, viewport: CanvasViewport, style: CanvasGridStyle, cg: CGContext) {
        var step: CGFloat = 32.0 * CGFloat(viewport.zoom)
        while step < 18 { step *= 2 }
        while step > 84 { step /= 2 }

        let startX = CGFloat(viewport.offsetX).truncatingRemainder(dividingBy: step)
        let startY = CGFloat(viewport.offsetY).truncatingRemainder(dividingBy: step)

        cg.saveGState()
        if style == .dots {
            cg.setFillColor(NSColor.white.withAlphaComponent(0.13).cgColor)
            var x = startX < 0 ? startX + step : startX
            while x < rect.width {
                var y = startY < 0 ? startY + step : startY
                while y < rect.height {
                    cg.fillEllipse(in: CGRect(x: x - 1.0, y: y - 1.0, width: 2.0, height: 2.0))
                    y += step
                }
                x += step
            }
        } else if style == .lines {
            cg.setStrokeColor(NSColor.white.withAlphaComponent(0.06).cgColor)
            cg.setLineWidth(1.0)
            var x = startX < 0 ? startX + step : startX
            while x < rect.width {
                cg.move(to: CGPoint(x: x, y: 0))
                cg.addLine(to: CGPoint(x: x, y: rect.height))
                x += step
            }
            var y = startY < 0 ? startY + step : startY
            while y < rect.height {
                cg.move(to: CGPoint(x: 0, y: y))
                cg.addLine(to: CGPoint(x: rect.width, y: y))
                y += step
            }
            cg.strokePath()
        }
        cg.restoreGState()
    }

    /// Renders an item in its own rotated world-space transform so text, padding, borders,
    /// and media scale cleanly as one unified vector surface at any zoom level.
    private func drawItem(_ item: BoardItem, viewport: CanvasViewport, cg: CGContext) {
        let isSelected = controller.selectedItemIDs.contains(item.id)
        let accent = AguacatePalette.nsColor(fromHex: item.strokeColorHex)
        let zoom = CGFloat(viewport.zoom)
        let centerView = CanvasMath.worldToView(CGPoint(x: item.frame.midX, y: item.frame.midY), viewport: viewport)
        let lr = CGRect(x: -item.width / 2.0, y: -item.height / 2.0, width: item.width, height: item.height)
        let radius: CGFloat = 9.0

        NSGraphicsContext.saveGraphicsState()
        cg.setAlpha(CGFloat(item.opacity))
        cg.translateBy(x: centerView.x, y: centerView.y)
        if abs(item.rotationDegrees) > 0.0001 {
            cg.rotate(by: CGFloat(item.rotationDegrees * .pi / 180.0))
        }
        cg.scaleBy(x: zoom, y: zoom)

        switch item.kind {
        case .frame:
            let path = NSBezierPath(roundedRect: lr, xRadius: radius, yRadius: radius)
            drawShapeFillAndBackgroundImage(item: item, path: path, rect: lr, zoom: zoom)
            let baseStroke = CGFloat(item.strokeWidth ?? 1.5)
            let strokeW = max(baseStroke, isSelected ? baseStroke + 0.8 : baseStroke) / max(zoom, 0.35)
            strokeStyledPath(
                path,
                color: accent.withAlphaComponent(isSelected ? 0.95 : 0.65),
                lineWidth: strokeW,
                style: item.sketchStyle,
                intensity: CGFloat(item.sketchIntensity),
                zoom: zoom,
                borderStyle: item.borderStyle,
                dashSpacing: CGFloat(item.dashSpacing),
                seedKey: item.id,
                rect: lr,
                shapeKind: .roundedRect,
                cg: cg
            )

            if !item.title.isEmpty && editingItemID != item.id {
                let titleSize = CGFloat(item.fontSize ?? 13.0)
                let para = paragraphStyle(for: item.titleAlignment)
                let titleColor = AguacatePalette.nsColor(fromHex: item.textColorHex)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: titleSize, weight: .semibold),
                    .foregroundColor: titleColor.withAlphaComponent(0.95),
                    .paragraphStyle: para
                ]
                let titleRect = CGRect(x: lr.minX + 12, y: lr.minY + 8, width: max(20, lr.width - 24), height: titleSize + 8)
                (item.title as NSString).draw(in: titleRect, withAttributes: attrs)
            }

        case .shape:
            let path = shapePath(kind: item.shapeKind, rect: lr)
            drawShapeFillAndBackgroundImage(item: item, path: path, rect: lr, zoom: zoom)
            let baseStroke = CGFloat(item.strokeWidth ?? 1.8)
            let strokeW = (isSelected ? baseStroke + 0.8 : baseStroke) / max(zoom, 0.35)
            strokeStyledPath(
                path,
                color: accent.withAlphaComponent(isSelected ? 1.0 : 0.85),
                lineWidth: strokeW,
                style: item.sketchStyle,
                intensity: CGFloat(item.sketchIntensity),
                zoom: zoom,
                borderStyle: item.borderStyle,
                dashSpacing: CGFloat(item.dashSpacing),
                seedKey: item.id,
                rect: lr,
                shapeKind: item.shapeKind,
                cg: cg
            )

            let displayLabel = item.title.isEmpty ? item.textContent : item.title
            if !displayLabel.isEmpty && editingItemID != item.id {
                let para = paragraphStyle(for: item.titleAlignment)
                let titleSize = CGFloat(item.fontSize ?? 13.0)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: titleSize, weight: .semibold),
                    .foregroundColor: AguacatePalette.nsColor(fromHex: item.textColorHex),
                    .paragraphStyle: para
                ]
                let padX: CGFloat = (item.shapeKind == .diamond) ? lr.width * 0.18 : 12.0
                let maxW = max(24, lr.width - padX * 2)
                let boundsRect = (displayLabel as NSString).boundingRect(
                    with: NSSize(width: maxW, height: max(24, lr.height - 16)),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: attrs
                )
                let drawH = min(max(boundsRect.height + 4, titleSize + 4), max(24, lr.height - 12))
                let textRect = CGRect(x: lr.minX + padX, y: lr.midY - drawH / 2.0, width: maxW, height: drawH)
                (displayLabel as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)
            }

        case .image, .gif, .video, .livePhoto:
            let cardPath = NSBezierPath(roundedRect: lr, xRadius: radius, yRadius: radius)
            NSColor(calibratedRed: 0.09, green: 0.11, blue: 0.15, alpha: 0.95).setFill()
            cardPath.fill()

            let useGrayscale = item.isGrayscale || controller.project.isGrayscaleCanvas
            NSGraphicsContext.saveGraphicsState()
            cardPath.addClip()
            if item.flipHorizontal || item.flipVertical {
                cg.scaleBy(x: item.flipHorizontal ? -1 : 1, y: item.flipVertical ? -1 : 1)
            }
            if item.id == hoveredItemID, item.kind == .gif, let gifFrame = hoverGIFFrame {
                let nsImg = NSImage(cgImage: gifFrame, size: NSSize(width: gifFrame.width, height: gifFrame.height))
                let srcRect = sourceCropRect(for: nsImg.size, normCrop: item.normalizedCropRect)
                nsImg.draw(in: lr, from: srcRect, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            } else if let filename = item.mediaAssetFilename {
                let url = controller.store.assetURL(projectID: controller.project.id, filename: filename)
                let maxPx = Int(max(lr.width, lr.height) * max(zoom, 0.5) * 2.0)
                if let img = MediaLoader.shared.loadPreviewImage(url: url, kind: item.kind, maxPixelSize: maxPx, grayscale: useGrayscale) {
                    if item.isCropped {
                        let srcRect = sourceCropRect(for: img.size, normCrop: item.normalizedCropRect)
                        img.draw(in: lr, from: srcRect, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                    } else {
                        let drawRect = aspectFillRect(imageSize: img.size, in: lr)
                        img.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                    }
                }
            }
            NSGraphicsContext.restoreGraphicsState()

            if item.kind != .image && lr.width > 70 {
                let badgeText = item.kind == .livePhoto ? "LIVE" : (item.kind == .gif ? "GIF" : "VIDEO")
                drawSmallPill(text: badgeText, at: CGPoint(x: lr.minX + 8, y: lr.minY + 8), bg: NSColor.black.withAlphaComponent(0.58), fg: .white)
            }

            let borderCol = isSelected ? accent : NSColor.white.withAlphaComponent(0.14)
            borderCol.setStroke()
            cardPath.lineWidth = (isSelected ? 2.2 : 1.0) / max(zoom, 0.35)
            cardPath.stroke()

        case .plainText:
            if isSelected {
                let dashed = NSBezierPath(roundedRect: lr, xRadius: 5, yRadius: 5)
                let pattern: [CGFloat] = [4, 3]
                dashed.setLineDash(pattern, count: 2, phase: 0)
                accent.withAlphaComponent(0.75).setStroke()
                dashed.lineWidth = 1.2 / max(zoom, 0.35)
                dashed.stroke()
            }
            if editingItemID != item.id {
                let textCol = AguacatePalette.nsColor(fromHex: item.textColorHex)
                let content = item.textContent.isEmpty ? item.title : item.textContent
                let ptSize = CGFloat(item.fontSize ?? 16.0)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: ptSize, weight: .medium),
                    .foregroundColor: textCol,
                    .paragraphStyle: paragraphStyle(for: item.titleAlignment)
                ]
                let textRect = lr.insetBy(dx: 4, dy: 4)
                (content as NSString).draw(in: textRect, withAttributes: attrs)
            }

        case .markdown:
            drawCardChrome(item: item, lr: lr, radius: radius, accent: accent, isSelected: isSelected, zoom: zoom, cg: cg)
            drawMarkdownCard(item: item, lr: lr, accent: accent)

        case .code:
            drawCardChrome(item: item, lr: lr, radius: radius, accent: accent, isSelected: isSelected, zoom: zoom, cg: cg)
            drawCodeCard(item: item, lr: lr, accent: accent)

        case .webLink:
            drawCardChrome(item: item, lr: lr, radius: radius, accent: accent, isSelected: isSelected, zoom: zoom, cg: cg)
            drawWebLinkCard(item: item, lr: lr, accent: accent)

        case .model3D:
            drawCardChrome(item: item, lr: lr, radius: radius, accent: accent, isSelected: isSelected, zoom: zoom, cg: cg)
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.92),
                .paragraphStyle: para
            ]
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10.5),
                .foregroundColor: accent.withAlphaComponent(0.85),
                .paragraphStyle: para
            ]
            (item.title as NSString).draw(in: CGRect(x: lr.minX + 8, y: lr.midY - 16, width: lr.width - 16, height: 18), withAttributes: titleAttrs)
            ("USDZ / SceneKit Ready" as NSString).draw(in: CGRect(x: lr.minX + 8, y: lr.midY + 4, width: lr.width - 16, height: 16), withAttributes: subAttrs)
        }

        if item.isLocked {
            drawSmallPill(text: "🔒", at: CGPoint(x: lr.maxX - 28, y: lr.minY + 6), bg: NSColor.black.withAlphaComponent(0.55), fg: .white)
        }

        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawCardChrome(item: BoardItem, lr: CGRect, radius: CGFloat, accent: NSColor, isSelected: Bool, zoom: CGFloat, cg: CGContext) {
        let path = NSBezierPath(roundedRect: lr, xRadius: radius, yRadius: radius)
        drawShapeFillAndBackgroundImage(item: item, path: path, rect: lr, zoom: zoom)
        let baseStroke = CGFloat(item.strokeWidth ?? 1.4)
        let strokeW = (isSelected ? baseStroke + 0.8 : baseStroke) / max(zoom, 0.35)
        strokeStyledPath(
            path,
            color: isSelected ? accent : accent.withAlphaComponent(0.65),
            lineWidth: strokeW,
            style: item.sketchStyle,
            intensity: CGFloat(item.sketchIntensity),
            zoom: zoom,
            borderStyle: item.borderStyle,
            dashSpacing: CGFloat(item.dashSpacing),
            seedKey: item.id,
            rect: lr,
            shapeKind: .roundedRect,
            cg: cg
        )
    }

    private func drawMarkdownCard(item: BoardItem, lr: CGRect, accent: NSColor) {
        let pad: CGFloat = 10
        let bodyFontSize = CGFloat(item.fontSize ?? 11.5)
        let para = paragraphStyle(for: item.titleAlignment)
        let baseTextCol = AguacatePalette.nsColor(fromHex: item.textColorHex)
        var y = lr.minY + pad

        if !item.title.isEmpty {
            let titleFontSize = bodyFontSize + 1.5
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: titleFontSize, weight: .semibold),
                .foregroundColor: accent,
                .paragraphStyle: para
            ]
            (item.title as NSString).draw(in: CGRect(x: lr.minX + pad, y: y, width: lr.width - pad * 2, height: titleFontSize + 7), withAttributes: attrs)
            y += titleFontSize + 9
        }

        let cacheKey = "\(item.id)#\(item.textContent.hashValue)#\(Int(bodyFontSize * 10))#\(item.textColorHex)#\(item.titleAlignment.rawValue)"
        let rendered: NSAttributedString
        if let cached = markdownCache[cacheKey] {
            rendered = cached
        } else {
            let built = NSMutableAttributedString()
            for rawLine in item.textContent.components(separatedBy: .newlines) {
                let line: String
                let font: NSFont
                let color: NSColor
                if rawLine.hasPrefix("# ") {
                    line = String(rawLine.dropFirst(2))
                    font = NSFont.systemFont(ofSize: bodyFontSize + 2.5, weight: .bold)
                    color = baseTextCol
                } else if rawLine.hasPrefix("## ") {
                    line = String(rawLine.dropFirst(3))
                    font = NSFont.systemFont(ofSize: bodyFontSize + 1.0, weight: .semibold)
                    color = baseTextCol.withAlphaComponent(0.95)
                } else if rawLine.hasPrefix("- ") || rawLine.hasPrefix("* ") {
                    line = "• " + String(rawLine.dropFirst(2))
                    font = NSFont.systemFont(ofSize: bodyFontSize)
                    color = baseTextCol.withAlphaComponent(0.88)
                } else {
                    line = rawLine
                    font = NSFont.systemFont(ofSize: bodyFontSize)
                    color = baseTextCol.withAlphaComponent(0.86)
                }
                built.append(NSAttributedString(string: line + "\n", attributes: [
                    .font: font,
                    .foregroundColor: color,
                    .paragraphStyle: para
                ]))
            }
            markdownCache[cacheKey] = built
            rendered = built
        }

        let bodyRect = CGRect(x: lr.minX + pad, y: y, width: lr.width - pad * 2, height: max(12, lr.maxY - y - pad))
        rendered.draw(in: bodyRect)
    }

    private func drawCodeCard(item: BoardItem, lr: CGRect, accent: NSColor) {
        let headerH: CGFloat = 28
        let headerRect = CGRect(x: lr.minX + 1, y: lr.minY + 1, width: lr.width - 2, height: headerH)
        NSColor.white.withAlphaComponent(0.05).setFill()
        NSBezierPath(rect: headerRect).fill()

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.9)
        ]
        let headerLabel = item.codeLanguage.isEmpty ? item.title : "\(item.title) · \(item.codeLanguage)"
        (headerLabel as NSString).draw(in: CGRect(x: lr.minX + 10, y: lr.minY + 7, width: max(20, lr.width - 74), height: 16), withAttributes: titleAttrs)

        if let copyRect = localCardActionRects(for: item).primary {
            drawButtonPill(text: L10n.shared.t("code.copy"), rect: copyRect, tint: accent)
        }

        let codeFontSize = CGFloat(item.fontSize ?? 11.0)
        let cacheKey = "\(item.id)#\(item.textContent.hashValue)#\(Int(codeFontSize * 10))"
        let highlighted: NSAttributedString
        if let cached = codeHighlightCache[cacheKey] {
            highlighted = cached
        } else {
            let font = NSFont.monospacedSystemFont(ofSize: codeFontSize, weight: .regular)
            let built = highlightCode(item.textContent, font: font)
            codeHighlightCache[cacheKey] = built
            highlighted = built
        }

        let bodyRect = CGRect(x: lr.minX + 10, y: lr.minY + headerH + 6, width: lr.width - 20, height: max(10, lr.height - headerH - 14))
        highlighted.draw(in: bodyRect)
    }

    private func drawWebLinkCard(item: BoardItem, lr: CGRect, accent: NSColor) {
        let headerH: CGFloat = 34
        let headerRect = CGRect(x: lr.minX + 1, y: lr.minY + 1, width: lr.width - 2, height: headerH)
        NSColor.white.withAlphaComponent(0.05).setFill()
        NSBezierPath(rect: headerRect).fill()

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.0, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        (item.title as NSString).draw(in: CGRect(x: lr.minX + 10, y: lr.minY + 9, width: max(20, lr.width - 122), height: 18), withAttributes: titleAttrs)

        let rects = localCardActionRects(for: item)
        if let embedRect = rects.primary {
            let label = item.isWebEmbedActive ? L10n.shared.t("web.card_mode") : L10n.shared.t("web.embed_mode")
            drawButtonPill(text: label, rect: embedRect, tint: accent)
        }
        if let openRect = rects.secondary {
            drawButtonPill(text: "↗", rect: openRect, tint: NSColor.white.withAlphaComponent(0.35))
        }

        if !item.isWebEmbedActive {
            let urlAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10.5),
                .foregroundColor: accent.withAlphaComponent(0.9)
            ]
            let displayURL = item.urlString ?? item.textContent
            (displayURL as NSString).draw(in: CGRect(x: lr.minX + 10, y: lr.minY + headerH + 10, width: lr.width - 20, height: 32), withAttributes: urlAttrs)
        }
    }

    private func highlightCode(_ code: String, font: NSFont) -> NSAttributedString {
        let base = NSMutableAttributedString(string: code, attributes: [
            .font: font,
            .foregroundColor: NSColor(calibratedRed: 0.88, green: 0.91, blue: 0.96, alpha: 1.0)
        ])
        let fullRange = NSRange(location: 0, length: (code as NSString).length)
        for (regex, color) in Self.codeRegexes {
            for match in regex.matches(in: code, range: fullRange) {
                base.addAttribute(.foregroundColor, value: color, range: match.range)
            }
        }
        return base
    }

    private func drawMagneticAnchors(for item: BoardItem, activeSnap: SnapCandidate?, viewport: CanvasViewport, cg: CGContext) {
        let anchors = BoardLayoutEngine.edgeAnchors(for: item)
        let accent = AguacatePalette.nsColor(fromHex: "#F48FB1")
        for entry in anchors {
            let vPt = CanvasMath.worldToView(entry.point, viewport: viewport)
            let isHot = (activeSnap?.itemID == item.id && activeSnap?.anchor == entry.anchor)
            let r: CGFloat = isHot ? 13.0 : 8.5
            let rect = CGRect(x: vPt.x - r / 2, y: vPt.y - r / 2, width: r, height: r)
            (isHot ? accent : NSColor.white.withAlphaComponent(0.9)).setFill()
            NSBezierPath(ovalIn: rect).fill()
            (isHot ? NSColor.white : accent).setStroke()
            let p = NSBezierPath(ovalIn: rect)
            p.lineWidth = isHot ? 2.2 : 1.4
            p.stroke()
        }
    }

    private func drawMagneticStrokeAnchors(for stroke: InkStroke, activeSnap: SnapCandidate?, viewport: CanvasViewport, cg: CGContext) {
        let anchors = strokeAnchors(for: stroke)
        let accent = AguacatePalette.nsColor(fromHex: "#F48FB1")
        for entry in anchors {
            let vPt = CanvasMath.worldToView(entry.point, viewport: viewport)
            let isHot: Bool = {
                guard activeSnap?.strokeID == stroke.id else { return false }
                if let sv = entry.vertexIndex { return activeSnap?.strokeVertexIndex == sv }
                return activeSnap?.strokeVertexIndex == nil && activeSnap?.anchor == entry.anchor
            }()
            let isVertex = (entry.vertexIndex != nil)
            let r: CGFloat = isHot ? 13.0 : (isVertex ? 9.5 : 7.5)
            let rect = CGRect(x: vPt.x - r / 2, y: vPt.y - r / 2, width: r, height: r)
            (isHot ? accent : NSColor.white.withAlphaComponent(isVertex ? 0.95 : 0.78)).setFill()
            NSBezierPath(ovalIn: rect).fill()
            (isHot ? NSColor.white : accent).setStroke()
            let p = NSBezierPath(ovalIn: rect)
            p.lineWidth = isHot ? 2.2 : 1.4
            p.stroke()
        }
    }

    private func drawStrokeSelectionHandles(for stroke: InkStroke, cg: CGContext) {
        guard let box = strokeTightBounds(stroke) else { return }
        let vp = controller.project.viewport
        let accent = AguacatePalette.nsColor(fromHex: stroke.colorHex)
        let handles = strokeHandleViewPositions(for: stroke)

        // Subtle dashed bounding frame for non-polygon strokes (circles/ellipses/freehand)
        if !stroke.isEditablePolygon {
            let vr = CanvasMath.worldRectToView(box, viewport: vp)
            cg.saveGState()
            cg.setStrokeColor(accent.withAlphaComponent(0.55).cgColor)
            cg.setLineWidth(1.0)
            cg.setLineDash(phase: 0, lengths: [4, 3])
            cg.stroke(vr)
            cg.restoreGState()
        }

        // Rotation stem from top center to rotation knob
        let topMidView = CanvasMath.worldToView(CGPoint(x: box.midX, y: box.minY), viewport: vp)
        if let rotPt = handles.first(where: { $0.0 == .rotate })?.1 {
            cg.saveGState()
            cg.setStrokeColor(accent.withAlphaComponent(0.85).cgColor)
            cg.setLineWidth(1.4)
            cg.move(to: topMidView)
            cg.addLine(to: rotPt)
            cg.strokePath()
            cg.restoreGState()
        }

        for (kind, pt) in handles {
            switch kind {
            case .vertex:
                let sz: CGFloat = 10.5
                let r = CGRect(x: pt.x - sz / 2, y: pt.y - sz / 2, width: sz, height: sz)
                NSColor.white.setFill()
                NSBezierPath(ovalIn: r).fill()
                accent.setStroke()
                let p = NSBezierPath(ovalIn: r)
                p.lineWidth = 1.9
                p.stroke()

            case .edgeMidpoint:
                let sz: CGFloat = 7.0
                let r = CGRect(x: pt.x - sz / 2, y: pt.y - sz / 2, width: sz, height: sz)
                NSColor.white.withAlphaComponent(0.82).setFill()
                NSBezierPath(roundedRect: r, xRadius: 2.0, yRadius: 2.0).fill()
                accent.withAlphaComponent(0.9).setStroke()
                let p = NSBezierPath(roundedRect: r, xRadius: 2.0, yRadius: 2.0)
                p.lineWidth = 1.2
                p.stroke()

            case .resize(let h):
                let isCorner = (h == .topLeft || h == .topRight || h == .bottomLeft || h == .bottomRight)
                let sz: CGFloat = isCorner ? 10.0 : 7.5
                let r = CGRect(x: pt.x - sz / 2, y: pt.y - sz / 2, width: sz, height: sz)
                NSColor.white.withAlphaComponent(0.94).setFill()
                let path = isCorner ? NSBezierPath(ovalIn: r) : NSBezierPath(roundedRect: r, xRadius: 2.5, yRadius: 2.5)
                path.fill()
                accent.setStroke()
                path.lineWidth = isCorner ? 1.8 : 1.4
                path.stroke()

            case .rotate:
                let sz: CGFloat = 13.0
                let r = CGRect(x: pt.x - sz / 2, y: pt.y - sz / 2, width: sz, height: sz)
                accent.setFill()
                NSBezierPath(ovalIn: r).fill()
                NSColor.white.setStroke()
                let p = NSBezierPath(ovalIn: r)
                p.lineWidth = 1.6
                p.stroke()
            }
        }
    }

    private func drawArrow(geom: ConnectionGeometry, conn: BoardConnection, viewport: CanvasViewport, isSelected: Bool, cg: CGContext) {
        let zoom = CGFloat(viewport.zoom)
        let color = AguacatePalette.nsColor(fromHex: conn.colorHex)
        // Always render in the arrow's true color even when selected so live Hue picking is immediately visible
        let strokeCol = color
        let width = max(1.2, CGFloat(conn.lineWidth) * zoom)

        let va = CanvasMath.worldToView(geom.start, viewport: viewport)
        let vb = CanvasMath.worldToView(geom.end, viewport: viewport)
        let (wc1, wc2) = bezierControlPoints(for: geom)
        let vc1 = CanvasMath.worldToView(wc1, viewport: viewport)
        let vc2 = CanvasMath.worldToView(wc2, viewport: viewport)
        let elbowView = elbowWaypoints(for: geom).map { CanvasMath.worldToView($0, viewport: viewport) }

        func tracePath() {
            switch conn.curveStyle {
            case .straight:
                cg.move(to: va)
                cg.addLine(to: vb)
            case .curved:
                cg.move(to: va)
                cg.addCurve(to: vb, control1: vc1, control2: vc2)
            case .elbow:
                guard let first = elbowView.first else { return }
                cg.move(to: first)
                for pt in elbowView.dropFirst() {
                    cg.addLine(to: pt)
                }
            }
        }

        cg.saveGState()
        cg.setLineCap(.round)
        cg.setLineJoin(.round)

        if isSelected {
            // Subtle outer selection aura behind the true-color stroke
            cg.setStrokeColor(NSColor.white.withAlphaComponent(0.28).cgColor)
            cg.setLineWidth(width + 7.0)
            tracePath()
            cg.strokePath()
        }

        cg.setStrokeColor(strokeCol.cgColor)
        cg.setLineWidth(width)
        let dashGap = max(3.0, CGFloat(conn.dashSpacing)) * zoom
        let dashOn = max(4.0, dashGap * 1.15)
        if conn.style == .dashed {
            cg.setLineDash(phase: 0, lengths: [dashOn, dashGap])
        }
        if conn.sketchStyle == .clean {
            tracePath()
            cg.strokePath()
        } else {
            let sampledWorld = sampledConnectionPolyline(geom: geom, curveStyle: conn.curveStyle)
            let sampledView = sampledWorld.map { CanvasMath.worldToView($0, viewport: viewport) }
            let amp: CGFloat = (conn.sketchStyle == .rough ? 6.2 : 2.8) * CGFloat(conn.sketchIntensity)
            drawStylizedOrganicPolyline(
                sampledView,
                seedKey: conn.id,
                baseWidth: isSelected ? width + 1.1 : width,
                amplitude: amp,
                rough: conn.sketchStyle == .rough,
                intensity: CGFloat(conn.sketchIntensity),
                cg: cg
            )
        }
        cg.setLineDash(phase: 0, lengths: [])

        // Compute exact arrival tangents for arrowheads
        let endFrom: CGPoint
        let startFrom: CGPoint
        switch conn.curveStyle {
        case .straight:
            endFrom = va
            startFrom = vb
        case .curved:
            endFrom = vc2
            startFrom = vc1
        case .elbow:
            endFrom = elbowView.count >= 2 ? elbowView[elbowView.count - 2] : va
            startFrom = elbowView.count >= 2 ? elbowView[1] : vb
        }

        let headSize = max(8.0, (9.0 + CGFloat(conn.lineWidth) * 1.1) * zoom)
        if conn.endHead != .none {
            drawArrowHead(style: conn.endHead, tip: vb, from: endFrom, color: strokeCol, size: headSize, cg: cg)
        }
        if conn.startHead != .none {
            drawArrowHead(style: conn.startHead, tip: va, from: startFrom, color: strokeCol, size: headSize, cg: cg)
        }
        cg.restoreGState()

        // Draw re-snappable endpoint handles when arrow is selected
        if isSelected {
            for pt in [va, vb] {
                let r = CGRect(x: pt.x - 5.5, y: pt.y - 5.5, width: 11, height: 11)
                NSColor.white.setFill()
                NSBezierPath(ovalIn: r).fill()
                color.setStroke()
                let p = NSBezierPath(ovalIn: r)
                p.lineWidth = 2.0
                p.stroke()
            }
        }

        if !conn.label.isEmpty {
            let (mid, tangentAngle) = arrowLabelMidpointAndAngle(
                curveStyle: conn.curveStyle,
                va: va,
                vb: vb,
                vc1: vc1,
                vc2: vc2,
                elbowView: elbowView
            )
            let labelCol = AguacatePalette.nsColor(fromHex: conn.labelColorHex ?? conn.colorHex)
            drawArrowLabel(
                conn.label,
                at: mid,
                tangentAngle: tangentAngle,
                placement: conn.labelPlacement,
                labelFontSize: CGFloat(conn.labelFontSize),
                color: labelCol,
                zoom: zoom,
                cg: cg
            )
        }
    }

    private func arrowLabelMidpointAndAngle(
        curveStyle: ConnectionCurveStyle,
        va: CGPoint,
        vb: CGPoint,
        vc1: CGPoint,
        vc2: CGPoint,
        elbowView: [CGPoint]
    ) -> (point: CGPoint, angle: CGFloat) {
        switch curveStyle {
        case .curved:
            // Cubic Bezier position and exact derivative tangent at t = 0.5
            let mid = CGPoint(
                x: 0.125 * va.x + 0.375 * vc1.x + 0.375 * vc2.x + 0.125 * vb.x,
                y: 0.125 * va.y + 0.375 * vc1.y + 0.375 * vc2.y + 0.125 * vb.y
            )
            let dx = 0.75 * (vc1.x - va.x) + 1.5 * (vc2.x - vc1.x) + 0.75 * (vb.x - vc2.x)
            let dy = 0.75 * (vc1.y - va.y) + 1.5 * (vc2.y - vc1.y) + 0.75 * (vb.y - vc2.y)
            return (mid, atan2(dy, dx))
        case .elbow:
            if elbowView.count >= 4 {
                let p1 = elbowView[1]
                let p2 = elbowView[2]
                return (CGPoint(x: (p1.x + p2.x) / 2.0, y: (p1.y + p2.y) / 2.0), atan2(p2.y - p1.y, p2.x - p1.x))
            }
            return (CGPoint(x: (va.x + vb.x) / 2.0, y: (va.y + vb.y) / 2.0), atan2(vb.y - va.y, vb.x - va.x))
        case .straight:
            return (CGPoint(x: (va.x + vb.x) / 2.0, y: (va.y + vb.y) / 2.0), atan2(vb.y - va.y, vb.x - va.x))
        }
    }

    private func drawArrowLabel(
        _ text: String,
        at mid: CGPoint,
        tangentAngle: CGFloat,
        placement: ArrowLabelPlacement,
        labelFontSize: CGFloat,
        color: NSColor,
        zoom: CGFloat,
        cg: CGContext
    ) {
        let fontSize = max(7.0, labelFontSize * zoom)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: color
        ]
        let sz = (text as NSString).size(withAttributes: attrs)

        if placement == .pill {
            let rect = CGRect(x: mid.x - sz.width / 2 - 6, y: mid.y - sz.height / 2 - 3, width: sz.width + 12, height: sz.height + 6)
            NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.17, alpha: 0.92).setFill()
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            (text as NSString).draw(at: NSPoint(x: rect.minX + 6, y: rect.minY + 3), withAttributes: attrs)
            return
        }

        // Keep rotated label upright in [-90°...+90°] so text is never upside down
        var angle = tangentAngle
        if angle > .pi / 2 { angle -= .pi }
        if angle < -.pi / 2 { angle += .pi }

        NSGraphicsContext.saveGraphicsState()
        cg.translateBy(x: mid.x, y: mid.y)
        cg.rotate(by: angle)
        let yOffset: CGFloat = (placement == .abovePath) ? -(sz.height + 5.0) : -(sz.height / 2.0)
        if placement == .alongPath {
            let bgRect = CGRect(x: -sz.width / 2 - 5, y: yOffset - 2, width: sz.width + 10, height: sz.height + 4)
            NSColor(calibratedRed: 0.08, green: 0.10, blue: 0.14, alpha: 0.86).setFill()
            NSBezierPath(roundedRect: bgRect, xRadius: 4, yRadius: 4).fill()
        }
        (text as NSString).draw(at: NSPoint(x: -sz.width / 2.0, y: yOffset), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func paragraphStyle(for align: TextAlignmentMode) -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        switch align {
        case .left: p.alignment = .left
        case .center: p.alignment = .center
        case .right: p.alignment = .right
        }
        return p
    }

    private func drawArrowHead(style: ArrowHeadStyle, tip: CGPoint, from tail: CGPoint, color: NSColor, size: CGFloat, cg: CGContext) {
        let angle = atan2(tip.y - tail.y, tip.x - tail.x)
        cg.setFillColor(color.cgColor)

        switch style {
        case .none:
            return
        case .arrow:
            let wing: CGFloat = 0.44
            let p1 = CGPoint(x: tip.x - size * cos(angle - wing), y: tip.y - size * sin(angle - wing))
            let p2 = CGPoint(x: tip.x - size * cos(angle + wing), y: tip.y - size * sin(angle + wing))
            cg.move(to: tip)
            cg.addLine(to: p1)
            cg.addLine(to: p2)
            cg.closePath()
            cg.fillPath()
        case .dot:
            let r = size * 0.42
            cg.fillEllipse(in: CGRect(x: tip.x - r, y: tip.y - r, width: r * 2, height: r * 2))
        case .diamond:
            let half = size * 0.65
            let back = CGPoint(x: tip.x - half * 2 * cos(angle), y: tip.y - half * 2 * sin(angle))
            let mid = CGPoint(x: (tip.x + back.x) / 2, y: (tip.y + back.y) / 2)
            let perpX = -sin(angle) * (half * 0.6)
            let perpY = cos(angle) * (half * 0.6)
            cg.move(to: tip)
            cg.addLine(to: CGPoint(x: mid.x + perpX, y: mid.y + perpY))
            cg.addLine(to: back)
            cg.addLine(to: CGPoint(x: mid.x - perpX, y: mid.y - perpY))
            cg.closePath()
            cg.fillPath()
        }
    }

    private func drawInkStroke(_ stroke: InkStroke, viewport: CanvasViewport, isSelected: Bool, cg: CGContext) {
        guard stroke.points.count >= 2 else { return }
        let baseColor = AguacatePalette.nsColor(fromHex: stroke.colorHex)
        let zoom = CGFloat(viewport.zoom)
        let alpha = CGFloat(stroke.strokeOpacity)

        cg.saveGState()
        cg.setLineCap(.round)
        cg.setLineJoin(.round)

        // Optional closed-shape fill color
        if let fillHex = stroke.fillColorHex, stroke.fillOpacity > 0.005, stroke.points.count >= 3 {
            let fillCol = AguacatePalette.nsColor(fromHex: fillHex, alpha: CGFloat(stroke.fillOpacity))
            cg.setFillColor(fillCol.cgColor)
            let v0 = CanvasMath.worldToView(CGPoint(x: stroke.points[0].x, y: stroke.points[0].y), viewport: viewport)
            cg.move(to: v0)
            for p in stroke.points.dropFirst() {
                cg.addLine(to: CanvasMath.worldToView(CGPoint(x: p.x, y: p.y), viewport: viewport))
            }
            cg.closePath()
            cg.fillPath(using: .evenOdd)
        }

        let viewPoints = stroke.points.map { CanvasMath.worldToView(CGPoint(x: $0.x, y: $0.y), viewport: viewport) }

        if isSelected {
            // Subtle outer halo that never obscures the stroke's live color
            cg.setStrokeColor(NSColor.white.withAlphaComponent(0.24).cgColor)
            let haloW = max(1.0, CGFloat(stroke.baseWidth) * zoom) + 6.0
            cg.setLineWidth(haloW)
            cg.move(to: viewPoints[0])
            for pt in viewPoints.dropFirst() {
                cg.addLine(to: pt)
            }
            cg.strokePath()
        }

        if stroke.borderStyle == .dashed {
            let gap = max(3.0, CGFloat(stroke.dashSpacing) * zoom)
            cg.setLineDash(phase: 0, lengths: [max(4.0, gap * 1.15), gap])
        }

        if stroke.sketchStyle != .clean {
            cg.setStrokeColor(baseColor.withAlphaComponent(alpha).cgColor)
            let w = max(1.2, CGFloat(stroke.baseWidth) * zoom)
            let amp: CGFloat = (stroke.sketchStyle == .rough ? 6.5 : 3.0) * CGFloat(stroke.sketchIntensity)
            drawStylizedOrganicPolyline(
                viewPoints,
                seedKey: stroke.id,
                baseWidth: w,
                amplitude: amp,
                rough: stroke.sketchStyle == .rough,
                intensity: CGFloat(stroke.sketchIntensity),
                cg: cg
            )
            cg.setLineDash(phase: 0, lengths: [])
        } else {
            switch stroke.brushKind {
            case .monoline:
                cg.setStrokeColor(baseColor.withAlphaComponent(alpha).cgColor)
                for i in 1..<stroke.points.count {
                    let p0 = stroke.points[i - 1]
                    let p1 = stroke.points[i]
                    let v0 = viewPoints[i - 1]
                    let v1 = viewPoints[i]
                    let avgP = (p0.pressure + p1.pressure) / 2.0
                    let w = max(1.0, CGFloat(stroke.baseWidth) * zoom * CGFloat(0.65 + avgP * 0.65))
                    cg.setLineWidth(w)
                    cg.move(to: v0)
                    cg.addLine(to: v1)
                    cg.strokePath()
                }

            case .pencil:
                // Textured graphite sketching brush: fine deterministic multi-strand grain
                let seed = seedHash(stroke.id)
                for strand in 0..<3 {
                    let strandAlpha = alpha * (strand == 0 ? 0.65 : 0.28)
                    cg.setStrokeColor(baseColor.withAlphaComponent(strandAlpha).cgColor)
                    let spread = CGFloat(strand) * max(0.7, CGFloat(stroke.baseWidth) * zoom * 0.22)
                    for i in 1..<stroke.points.count {
                        let p0 = stroke.points[i - 1]
                        let p1 = stroke.points[i]
                        let jx0 = deterministicJitter(seed &+ UInt64(strand * 31), index: i * 2, amplitude: spread)
                        let jy0 = deterministicJitter(seed &+ UInt64(strand * 31), index: i * 2 + 1, amplitude: spread)
                        let v0 = viewPoints[i - 1]
                        let v1 = viewPoints[i]
                        let avgP = (p0.pressure + p1.pressure) / 2.0
                        let w = max(0.8, CGFloat(stroke.baseWidth) * zoom * CGFloat(0.35 + avgP * 0.55) * (strand == 0 ? 0.8 : 0.45))
                        cg.setLineWidth(w)
                        cg.move(to: CGPoint(x: v0.x + jx0, y: v0.y + jy0))
                        cg.addLine(to: CGPoint(x: v1.x + jx0, y: v1.y + jy0))
                        cg.strokePath()
                    }
                }

            case .marker:
                // Smooth translucent Copic-style coloring marker rendered in a single transparency layer
                cg.setAlpha(alpha * 0.65)
                cg.beginTransparencyLayer(auxiliaryInfo: nil)
                cg.setStrokeColor(baseColor.cgColor)
                cg.setLineCap(.square)
                cg.setLineJoin(.round)
                cg.setLineWidth(max(3.0, CGFloat(stroke.baseWidth) * zoom * 1.45))
                cg.move(to: viewPoints[0])
                for pt in viewPoints.dropFirst() {
                    cg.addLine(to: pt)
                }
                cg.strokePath()
                cg.endTransparencyLayer()

            case .ink:
                // Expressive calligraphy ink brush with strong pressure and natural start/end taper
                cg.setStrokeColor(baseColor.withAlphaComponent(alpha).cgColor)
                let total = stroke.points.count - 1
                for i in 1..<stroke.points.count {
                    let p0 = stroke.points[i - 1]
                    let p1 = stroke.points[i]
                    let v0 = viewPoints[i - 1]
                    let v1 = viewPoints[i]
                    let avgP = (p0.pressure + p1.pressure) / 2.0
                    let t = Double(i) / Double(max(total, 1))
                    let taper = min(1.0, min(t * 6.0, (1.0 - t) * 6.0) + 0.25)
                    let w = max(1.0, CGFloat(stroke.baseWidth) * zoom * CGFloat((0.25 + avgP * 1.35) * taper))
                    cg.setLineWidth(w)
                    cg.move(to: v0)
                    cg.addLine(to: v1)
                    cg.strokePath()
                }

            case .airbrush:
                // Soft layered airbrush halo for smooth shading and coloring
                let passes: [(scale: CGFloat, a: CGFloat)] = [
                    (2.2, alpha * 0.10),
                    (1.5, alpha * 0.16),
                    (0.9, alpha * 0.26)
                ]
                for pass in passes {
                    cg.beginTransparencyLayer(auxiliaryInfo: nil)
                    cg.setStrokeColor(baseColor.withAlphaComponent(pass.a).cgColor)
                    cg.setLineWidth(max(3.0, CGFloat(stroke.baseWidth) * zoom * pass.scale))
                    cg.move(to: viewPoints[0])
                    for pt in viewPoints.dropFirst() {
                        cg.addLine(to: pt)
                    }
                    cg.strokePath()
                    cg.endTransparencyLayer()
                }
            }
            cg.setLineDash(phase: 0, lengths: [])
        }
        cg.restoreGState()

        // Centered multi-line label inside closed QuickShape / hand-drawn polygons
        if !stroke.label.isEmpty && editingStrokeID != stroke.id, let box = BoardLayoutEngine.strokeBounds(stroke) {
            let vr = CanvasMath.worldRectToView(box, viewport: viewport)
            let fontSize = max(9.0, CGFloat(stroke.labelFontSize) * zoom)
            let textCol = AguacatePalette.nsColor(fromHex: stroke.labelColorHex ?? "#F3F5F9")
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: textCol,
                .paragraphStyle: para
            ]
            let maxW = max(36.0, vr.width * 0.72)
            let boundsRect = (stroke.label as NSString).boundingRect(
                with: NSSize(width: maxW, height: max(24.0, vr.height * 0.72)),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs
            )
            let drawH = min(max(boundsRect.height + 4, fontSize + 4), max(24.0, vr.height * 0.8))
            let textRect = CGRect(x: vr.midX - maxW / 2.0, y: vr.midY - drawH / 2.0, width: maxW, height: drawH)
            (stroke.label as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)
        }
    }

    private func drawSelectionHandles(for item: BoardItem, cg: CGContext) {
        guard !item.isLocked else { return }
        let accent = AguacatePalette.nsColor(fromHex: item.strokeColorHex)
        let handles = handleViewPositions(for: item)
        let byKind = Dictionary(uniqueKeysWithValues: handles.map { ($0.0, $0.1) })

        // Draw rotation stem from top midpoint to rotation knob
        if let topPt = byKind[.top], let rotPt = byKind[.rotate] {
            cg.saveGState()
            cg.setStrokeColor(accent.withAlphaComponent(0.85).cgColor)
            cg.setLineWidth(1.4)
            cg.move(to: topPt)
            cg.addLine(to: rotPt)
            cg.strokePath()
            cg.restoreGState()
        }

        for (kind, pt) in handles {
            switch kind {
            case .topLeft, .topRight, .bottomLeft, .bottomRight:
                let sz: CGFloat = 10.0
                let r = CGRect(x: pt.x - sz / 2, y: pt.y - sz / 2, width: sz, height: sz)
                NSColor.white.setFill()
                NSBezierPath(ovalIn: r).fill()
                accent.setStroke()
                let p = NSBezierPath(ovalIn: r)
                p.lineWidth = 1.8
                p.stroke()

            case .top, .bottom, .left, .right:
                let sz: CGFloat = 7.5
                let r = CGRect(x: pt.x - sz / 2, y: pt.y - sz / 2, width: sz, height: sz)
                NSColor.white.withAlphaComponent(0.92).setFill()
                NSBezierPath(roundedRect: r, xRadius: 2.5, yRadius: 2.5).fill()
                accent.setStroke()
                let p = NSBezierPath(roundedRect: r, xRadius: 2.5, yRadius: 2.5)
                p.lineWidth = 1.4
                p.stroke()

            case .rotate:
                let sz: CGFloat = 13.0
                let r = CGRect(x: pt.x - sz / 2, y: pt.y - sz / 2, width: sz, height: sz)
                accent.setFill()
                NSBezierPath(ovalIn: r).fill()
                NSColor.white.setStroke()
                let p = NSBezierPath(ovalIn: r)
                p.lineWidth = 1.6
                p.stroke()
            }
        }
    }

    private func drawModalTransformBanner(_ modal: ModalTransformState, cg: CGContext) {
        let hint = L10n.shared.t("modal.hint")
        let fullText = "\(modal.liveSummary)   ·   \(hint)"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let sz = (fullText as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 14
        let padY: CGFloat = 7
        let rect = CGRect(
            x: (bounds.width - sz.width - padX * 2) / 2.0,
            y: 54,
            width: sz.width + padX * 2,
            height: sz.height + padY * 2
        )
        NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.18, alpha: 0.92).setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        AguacatePalette.nsColor(fromHex: "#F48FB1", alpha: 0.85).setStroke()
        let border = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        border.lineWidth = 1.2
        border.stroke()
        (fullText as NSString).draw(at: NSPoint(x: rect.minX + padX, y: rect.minY + padY), withAttributes: attrs)
    }

    private func drawSmallPill(text: String, at origin: CGPoint, bg: NSColor, fg: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .bold),
            .foregroundColor: fg
        ]
        let sz = (text as NSString).size(withAttributes: attrs)
        let rect = CGRect(x: origin.x, y: origin.y, width: sz.width + 10, height: sz.height + 4)
        bg.setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        (text as NSString).draw(at: NSPoint(x: rect.minX + 5, y: rect.minY + 2), withAttributes: attrs)
    }

    private func drawButtonPill(text: String, rect: CGRect, tint: NSColor) {
        tint.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
        tint.withAlphaComponent(0.55).setStroke()
        let border = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
        border.lineWidth = 0.8
        border.stroke()

        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: para
        ]
        let sz = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(in: CGRect(x: rect.minX, y: rect.midY - sz.height / 2, width: rect.width, height: sz.height), withAttributes: attrs)
    }

    // MARK: - Shape Fill / Background Image & Excalidraw-Style Deterministic Sketch Rendering

    private func drawShapeFillAndBackgroundImage(item: BoardItem, path: NSBezierPath, rect lr: CGRect, zoom: CGFloat) {
        if item.fillOpacity > 0.005 {
            AguacatePalette.nsColor(fromHex: item.colorHex, alpha: CGFloat(item.fillOpacity)).setFill()
            path.fill()
        }
        if let bgFilename = item.backgroundImageFilename {
            let url = controller.store.assetURL(projectID: controller.project.id, filename: bgFilename)
            let maxPx = Int(max(lr.width, lr.height) * max(zoom, 0.5) * 2.0)
            let useGray = item.isGrayscale || controller.project.isGrayscaleCanvas
            if let img = MediaLoader.shared.loadPreviewImage(url: url, kind: .image, maxPixelSize: maxPx, grayscale: useGray) {
                NSGraphicsContext.saveGraphicsState()
                path.addClip()
                let drawRect = aspectFillRect(imageSize: img.size, in: lr)
                let imgAlpha = CGFloat(max(item.fillOpacity, 0.15))
                img.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: imgAlpha, respectFlipped: true, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
    }

    private func deterministicJitter(_ seed: UInt64, index: Int, amplitude: CGFloat) -> CGFloat {
        var x = seed &+ UInt64(bitPattern: Int64(index)) &* 0x9E3779B97F4A7C15
        x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9
        x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
        x = x ^ (x >> 31)
        let norm = Double(x % 10_000) / 5_000.0 - 1.0
        return CGFloat(norm) * amplitude
    }

    private func seedHash(_ key: String) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        for byte in key.utf8 {
            h ^= UInt64(byte)
            h = h &* 1099511628211
        }
        return h
    }

    /// Draws a stylized organic hand-inked stroke with clearly visible continuous wave wobble,
    /// natural calligraphic thickness variation, and scalable intensity (`0.2 ... 3.0`).
    /// In `.rough` mode, adds a crisp secondary sketch pass with slight phase offset and corner energy.
    private func drawStylizedOrganicPolyline(
        _ pts: [CGPoint],
        seedKey: String,
        baseWidth: CGFloat,
        amplitude: CGFloat,
        rough: Bool,
        intensity: CGFloat = 1.0,
        cg: CGContext
    ) {
        guard pts.count >= 2 else { return }
        let seed = seedHash(seedKey)
        let isClosedLoop = hypot(pts.last!.x - pts.first!.x, pts.last!.y - pts.first!.y) < 4.0

        // Compute total perimeter so wave frequency adapts nicely to both small and large shapes
        var perimeter: CGFloat = 0
        for i in 1..<pts.count {
            perimeter += hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)
        }
        guard perimeter > 2.0 else { return }

        let targetStep = max(6.0, min(22.0, perimeter / 72.0))
        let passCount = rough ? 2 : 1

        for pass in 0..<passCount {
            let passSeed = seed &+ UInt64(pass * 7919)
            let phase = Double(passSeed % 628) / 100.0
            let cycles = rough ? (5.5 + Double(intensity) * 2.5) : (3.2 + Double(intensity) * 1.1)
            let freq = (cycles * .pi * 2.0) / max(Double(perimeter), 60.0)
            let passAmp = amplitude * (pass == 0 ? 1.0 : 0.72)

            var dense: [CGPoint] = []
            dense.reserveCapacity(80)
            var distSoFar: CGFloat = 0
            var sampleIdx = 0

            for i in 1..<pts.count {
                let a = pts[i - 1]
                let b = pts[i]
                let segLen = hypot(b.x - a.x, b.y - a.y)
                guard segLen > 0.3 else { continue }
                let subSteps = max(1, Int(ceil(segLen / targetStep)))
                let nx = -(b.y - a.y) / segLen
                let ny = (b.x - a.x) / segLen

                let startStep = (i == 1) ? 0 : 1
                for s in startStep...subSteps {
                    let t = CGFloat(s) / CGFloat(subSteps)
                    let dist = distSoFar + segLen * t
                    // Keep open endpoints anchored while letting closed shapes/polygons flow organically
                    let openFrac = dist / max(perimeter, 1.0)
                    let env: Double = isClosedLoop ? 1.0 : sin(Double(openFrac) * .pi)
                    let primaryWave = sin(Double(dist) * freq + phase) * 0.62
                        + sin(Double(dist) * freq * 2.15 + phase * 1.7) * 0.38
                    let roughMicro = rough
                        ? Double(deterministicJitter(passSeed, index: sampleIdx, amplitude: 0.42))
                        : 0.0
                    let offset = CGFloat((primaryWave + roughMicro) * env) * passAmp
                    let px = a.x + (b.x - a.x) * t + nx * offset
                    let py = a.y + (b.y - a.y) * t + ny * offset
                    dense.append(CGPoint(x: px, y: py))
                    sampleIdx += 1
                }
                distSoFar += segLen
            }

            guard dense.count >= 2 else { continue }
            cg.saveGState()
            if pass == 1 {
                cg.setAlpha(0.52)
            }
            let n = dense.count - 1
            for i in 1..<dense.count {
                let frac = Double(i) / Double(max(n, 1))
                let widthMod = 0.76 + (0.36 + 0.14 * Double(intensity)) * sin(frac * .pi * 4.0 + phase)
                let passScale: CGFloat = (pass == 0) ? 1.0 : 0.68
                let w = max(1.0, baseWidth * passScale * CGFloat(max(0.45, widthMod)))
                cg.setLineWidth(w)
                cg.move(to: dense[i - 1])
                cg.addLine(to: dense[i])
                cg.strokePath()
            }
            cg.restoreGState()
        }
    }

    private func strokeStyledPath(
        _ path: NSBezierPath,
        color: NSColor,
        lineWidth: CGFloat,
        style: SketchStyle,
        intensity: CGFloat,
        zoom: CGFloat,
        borderStyle: ConnectionLineStyle,
        dashSpacing: CGFloat,
        seedKey: String,
        rect: CGRect,
        shapeKind: ShapeKind,
        cg: CGContext
    ) {
        if style == .clean {
            color.setStroke()
            path.lineWidth = lineWidth
            if borderStyle == .dashed {
                let gap = max(3.0, dashSpacing)
                let pattern: [CGFloat] = [max(4.0, gap * 1.15), gap]
                path.setLineDash(pattern, count: 2, phase: 0)
            }
            path.stroke()
            return
        }

        // Compensate for world-space zoom so sketchy/rough wobble is clearly visible at every zoom level
        let screenAmp: CGFloat = (style == .rough ? 6.5 : 3.0) * intensity
        let amp: CGFloat = screenAmp / max(zoom, 0.30)
        cg.saveGState()
        cg.setStrokeColor(color.cgColor)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        if borderStyle == .dashed {
            let gap = max(3.0, dashSpacing)
            cg.setLineDash(phase: 0, lengths: [max(4.0, gap * 1.15), gap])
        }

        let outline: [CGPoint]
        switch shapeKind {
        case .rectangle, .roundedRect:
            outline = [
                CGPoint(x: rect.minX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.maxY),
                CGPoint(x: rect.minX, y: rect.maxY),
                CGPoint(x: rect.minX, y: rect.minY)
            ]
        case .diamond:
            outline = [
                CGPoint(x: rect.midX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.midY),
                CGPoint(x: rect.midX, y: rect.maxY),
                CGPoint(x: rect.minX, y: rect.midY),
                CGPoint(x: rect.midX, y: rect.minY)
            ]
        case .ellipse, .pill:
            let steps = 32
            var ring: [CGPoint] = []
            ring.reserveCapacity(steps + 1)
            let rx = rect.width / 2.0
            let ry = rect.height / 2.0
            for i in 0...steps {
                let a = CGFloat(i) / CGFloat(steps) * .pi * 2.0
                ring.append(CGPoint(x: rect.midX + cos(a) * rx, y: rect.midY + sin(a) * ry))
            }
            outline = ring
        }
        drawStylizedOrganicPolyline(
            outline,
            seedKey: seedKey,
            baseWidth: lineWidth,
            amplitude: amp,
            rough: style == .rough,
            intensity: intensity,
            cg: cg
        )
        cg.restoreGState()
    }

    private func shapePath(kind: ShapeKind, rect: CGRect) -> NSBezierPath {
        switch kind {
        case .rectangle:
            return NSBezierPath(rect: rect)
        case .roundedRect:
            return NSBezierPath(roundedRect: rect, xRadius: 12.0, yRadius: 12.0)
        case .ellipse:
            return NSBezierPath(ovalIn: rect)
        case .pill:
            let r = min(rect.width, rect.height) / 2.0
            return NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r)
        case .diamond:
            let p = NSBezierPath()
            p.move(to: CGPoint(x: rect.midX, y: rect.minY))
            p.line(to: CGPoint(x: rect.maxX, y: rect.midY))
            p.line(to: CGPoint(x: rect.midX, y: rect.maxY))
            p.line(to: CGPoint(x: rect.minX, y: rect.midY))
            p.close()
            return p
        }
    }

    private func sourceCropRect(for imageSize: CGSize, normCrop: CGRect) -> CGRect {
        // NSImage `from:` uses bottom-left origin while our normalized crop uses top-left origin
        let sx = normCrop.minX * imageSize.width
        let sw = normCrop.width * imageSize.width
        let sh = normCrop.height * imageSize.height
        let sy = (1.0 - normCrop.minY - normCrop.height) * imageSize.height
        return CGRect(x: sx, y: sy, width: sw, height: sh)
    }

    private func aspectFillRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0 && imageSize.height > 0 else { return bounds }
        let scale = max(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(x: bounds.midX - w / 2.0, y: bounds.midY - h / 2.0, width: w, height: h)
    }
}
