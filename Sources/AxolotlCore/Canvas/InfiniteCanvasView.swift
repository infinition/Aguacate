import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import UniformTypeIdentifiers
import WebKit

private let axolotlItemsPasteboardType = NSPasteboard.PasteboardType("com.infinition.axolotl.items")

/// Native 120 Hz AppKit infinite canvas supporting pan/pinch-zoom, LOD images, hover GIF/Video/LivePhoto,
/// interactive WKWebView embeds, Markdown, syntax-tinted Code blocks, connected diagram arrows,
/// pressure-sensitive stylus strokes, drag & drop, and clipboard paste.
@MainActor
public final class InfiniteCanvasView: NSView {
    public let controller: BoardController

    private var trackingArea: NSTrackingArea?
    private var isSpaceHeld = false

    // Interaction state
    private enum DragMode {
        case none
        case panning(startView: CGPoint, startViewport: CanvasViewport)
        case movingItems(startWorld: CGPoint, initialFrames: [String: CGRect], didRecordUndo: Bool)
        case resizingItem(id: String, corner: ResizeCorner, startWorld: CGPoint, initialFrame: CGRect, didRecordUndo: Bool)
        case marquee(startWorld: CGPoint, currentWorld: CGPoint)
        case drawingArrow(fromItemID: String?, startWorld: CGPoint, currentWorld: CGPoint)
        case drawingInk(points: [InkPoint])
        case creatingBox(kind: BoardItemKind, startWorld: CGPoint, currentWorld: CGPoint)
    }

    private enum ResizeCorner {
        case topLeft, topRight, bottomLeft, bottomRight
    }

    private var dragMode: DragMode = .none
    private var lastMouseViewPoint: CGPoint = .zero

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

    // Inline editor overlay
    private var editingItemID: String?
    private var inlineEditorContainer: NSVisualEffectView?
    private var inlineTitleField: NSTextField?
    private var inlineTextView: NSTextView?

    // Cached wallpaper background image
    private var cachedWallpaperFilename: String?
    private var cachedWallpaperImage: NSImage?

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
            axolotlItemsPasteboardType
        ])

        controller.onCanvasNeedsRedraw = { [weak self] in
            self?.syncWebViews()
            self?.needsDisplay = true
        }
        controller.onRequestFitAll = { [weak self] in
            self?.fitAllContent()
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
            offsetX: Double(center.x) - Double(worldCenter.x),
            offsetY: Double(center.y) - Double(worldCenter.y),
            zoom: 1.0
        )
        controller.scheduleSave()
        syncWebViews()
        updateHoverPlayerFrame()
        needsDisplay = true
    }

    public func fitAllContent() {
        let items = controller.project.items
        guard !items.isEmpty else {
            controller.project.viewport = CanvasViewport(offsetX: Double(bounds.midX), offsetY: Double(bounds.midY), zoom: 1.0)
            needsDisplay = true
            return
        }
        var unionRect = items[0].frame
        for item in items.dropFirst() {
            unionRect = unionRect.union(item.frame)
        }
        controller.project.viewport = CanvasMath.fitViewport(contentBounds: unionRect, viewSize: bounds.size, padding: 90)
        controller.scheduleSave()
        syncWebViews()
        updateHoverPlayerFrame()
        needsDisplay = true
    }

    // MARK: - Trackpad Pinch & Scroll Gestures

    public override func magnify(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        let factor = max(0.5, min(2.0, 1.0 + Double(event.magnification)))
        zoomBy(factor: factor, aroundViewPoint: loc)
    }

    public override func scrollWheel(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        // If hovering over an active WKWebView, let the web page scroll naturally unless Option/Cmd zoom is held.
        if !event.modifierFlags.contains(.option), !event.modifierFlags.contains(.command) {
            for wv in webViews.values where wv.frame.contains(loc) {
                super.scrollWheel(with: event)
                return
            }
        }

        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            let delta = Double(event.scrollingDeltaY)
            let scale = event.hasPreciseScrollingDeltas ? 0.008 : 0.05
            let factor = exp(delta * scale)
            zoomBy(factor: factor, aroundViewPoint: loc)
        } else {
            let mult: Double = event.hasPreciseScrollingDeltas ? 1.0 : 12.0
            controller.project.viewport.offsetX += Double(event.scrollingDeltaX) * mult
            controller.project.viewport.offsetY += Double(event.scrollingDeltaY) * mult
            controller.scheduleSave()
            syncWebViews()
            updateHoverPlayerFrame()
            needsDisplay = true
        }
    }

    // MARK: - Keyboard Shortcuts & Copy/Paste

    public override func keyDown(with event: NSEvent) {
        if inlineEditorContainer != nil {
            if event.keyCode == 53 { // Escape
                commitInlineEditor()
                return
            }
            super.keyDown(with: event)
            return
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if event.keyCode == 49 { // Space -> temporary hand pan
            isSpaceHeld = true
            NSCursor.openHand.set()
            return
        }

        if event.keyCode == 51 || event.keyCode == 117 { // Backspace / Delete
            controller.deleteSelection()
            return
        }

        if flags == .command {
            switch chars {
            case "c": copySelectionToPasteboard(); return
            case "v": pasteFromPasteboard(); return
            case "d": controller.duplicateSelection(); return
            case "z": controller.undo(); return
            case "0": fitAllContent(); return
            case "1": resetZoomTo100(); return
            case "=", "+": zoomBy(factor: 1.2); return
            case "-": zoomBy(factor: 1.0 / 1.2); return
            case "a":
                controller.selectedItemIDs = Set(controller.project.items.map(\.id))
                needsDisplay = true
                return
            default: break
            }
        } else if flags == [.command, .shift], chars == "z" {
            controller.redo()
            return
        } else if flags.isEmpty {
            switch chars {
            case "v": controller.activeTool = .select; return
            case "h": controller.activeTool = .hand; return
            case "p": controller.activeTool = .pen; return
            case "a": controller.activeTool = .arrow; return
            case "f": controller.activeTool = .frame; return
            case "r": controller.activeTool = .shape; return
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
    @objc public override func selectAll(_ sender: Any?) {
        controller.selectedItemIDs = Set(controller.project.items.map(\.id))
        needsDisplay = true
    }

    public func copySelectionToPasteboard() {
        let selected = controller.project.items.filter { controller.selectedItemIDs.contains($0.id) }
        guard !selected.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        if let data = try? JSONEncoder().encode(selected) {
            pb.setData(data, forType: axolotlItemsPasteboardType)
        }
        if selected.count == 1, let first = selected.first {
            if !first.textContent.isEmpty {
                pb.setString(first.textContent, forType: .string)
            } else if let urlStr = first.urlString {
                pb.setString(urlStr, forType: .string)
            }
        }
    }

    public func pasteFromPasteboard() {
        let pb = NSPasteboard.general
        let anchorView = bounds.contains(lastMouseViewPoint) ? lastMouseViewPoint : CGPoint(x: bounds.midX, y: bounds.midY)
        let worldPt = CanvasMath.viewToWorld(anchorView, viewport: controller.project.viewport)

        // 1. Internal Axolotl items
        if let data = pb.data(forType: axolotlItemsPasteboardType),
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
            controller.scheduleSave()
            needsDisplay = true
            return
        }

        // 2. File URLs (images, GIFs, videos, Live Photos)
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            controller.importFiles(urls, atWorldPoint: worldPt)
            return
        }

        // 3. Direct clipboard image (e.g. macOS screenshot Ctrl+Cmd+Shift+4)
        if let img = NSImage(pasteboard: pb), img.size.width > 1 {
            controller.importClipboardImage(img, atWorldPoint: worldPt)
            return
        }

        // 4. URL or plain text / Markdown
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

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        .copy
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let dropView = convert(sender.draggingLocation, from: nil)
        let worldPt = CanvasMath.viewToWorld(dropView, viewport: controller.project.viewport)
        let pb = sender.draggingPasteboard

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

    // MARK: - Mouse & Stylus Input

    public override func mouseMoved(with event: NSEvent) {
        let viewPt = convert(event.locationInWindow, from: nil)
        lastMouseViewPoint = viewPt
        let worldPt = CanvasMath.viewToWorld(viewPt, viewport: controller.project.viewport)
        updateHoverMediaTarget(atWorldPoint: worldPt)
    }

    public override func mouseExited(with event: NSEvent) {
        stopAllHoverPlayback()
    }

    public override func otherMouseDown(with event: NSEvent) {
        // Middle mouse button always pans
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
        window?.makeFirstResponder(self)
        if inlineEditorContainer != nil {
            commitInlineEditor()
        }

        let viewPt = convert(event.locationInWindow, from: nil)
        lastMouseViewPoint = viewPt
        let worldPt = CanvasMath.viewToWorld(viewPt, viewport: controller.project.viewport)

        // Pan tool or Space held
        if isSpaceHeld || controller.activeTool == .hand {
            dragMode = .panning(startView: viewPt, startViewport: controller.project.viewport)
            NSCursor.closedHand.set()
            return
        }

        // Stylus / Pen freehand drawing with real pressure
        if controller.activeTool == .pen {
            let p = Double(event.pressure > 0.01 ? event.pressure : 0.5)
            dragMode = .drawingInk(points: [InkPoint(x: Double(worldPt.x), y: Double(worldPt.y), pressure: p)])
            needsDisplay = true
            return
        }

        // Diagram Arrow connector tool
        if controller.activeTool == .arrow {
            let hitItem = topItem(at: worldPt)
            dragMode = .drawingArrow(fromItemID: hitItem?.id, startWorld: worldPt, currentWorld: worldPt)
            needsDisplay = true
            return
        }

        // Quick-create tools (Frame, Shape, Markdown, Code, Web Link)
        switch controller.activeTool {
        case .frame:
            dragMode = .creatingBox(kind: .frame, startWorld: worldPt, currentWorld: worldPt)
            return
        case .shape:
            dragMode = .creatingBox(kind: .shape, startWorld: worldPt, currentWorld: worldPt)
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
                textContent: "func hello() {\n    print(\"Axolotl\")\n}",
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
        case .select, .hand, .pen, .arrow:
            break
        }

        // Select tool: check inline action buttons on cards (Web Embed toggle / Open URL / Copy Code)
        if let hit = topItem(at: worldPt) {
            if handleInlineCardButtonClick(item: hit, viewPoint: viewPt) {
                return
            }

            // Double-click opens inline editor for editable items or opens URL
            if event.clickCount == 2 {
                if hit.kind == .markdown || hit.kind == .code || hit.kind == .shape || hit.kind == .frame || hit.kind == .webLink {
                    beginInlineEditing(item: hit)
                    return
                }
            }

            // Check resize handle on selected item
            if controller.selectedItemIDs.contains(hit.id),
               let corner = resizeCorner(for: hit, atViewPoint: viewPt) {
                dragMode = .resizingItem(id: hit.id, corner: corner, startWorld: worldPt, initialFrame: hit.frame, didRecordUndo: false)
                return
            }

            // Update selection
            if event.modifierFlags.contains(.shift) {
                if controller.selectedItemIDs.contains(hit.id) {
                    controller.selectedItemIDs.remove(hit.id)
                } else {
                    controller.selectedItemIDs.insert(hit.id)
                }
            } else if !controller.selectedItemIDs.contains(hit.id) {
                controller.selectedItemIDs = [hit.id]
            }
            controller.selectedConnectionID = nil

            var initialFrames: [String: CGRect] = [:]
            for item in controller.project.items where controller.selectedItemIDs.contains(item.id) {
                initialFrames[item.id] = item.frame
            }
            dragMode = .movingItems(startWorld: worldPt, initialFrames: initialFrames, didRecordUndo: false)
            needsDisplay = true
            return
        }

        // Check connection hit
        if let conn = connectionHit(atWorldPoint: worldPt) {
            controller.selectedConnectionID = conn.id
            controller.selectedItemIDs.removeAll()
            needsDisplay = true
            return
        }

        // Empty canvas click -> clear selection & start marquee box
        controller.selectedItemIDs.removeAll()
        controller.selectedConnectionID = nil
        dragMode = .marquee(startWorld: worldPt, currentWorld: worldPt)
        needsDisplay = true
    }

    public override func mouseDragged(with event: NSEvent) {
        let viewPt = convert(event.locationInWindow, from: nil)
        lastMouseViewPoint = viewPt
        let worldPt = CanvasMath.viewToWorld(viewPt, viewport: controller.project.viewport)

        switch dragMode {
        case .none:
            break

        case .panning(let startView, let startVP):
            controller.project.viewport.offsetX = startVP.offsetX + Double(viewPt.x - startView.x)
            controller.project.viewport.offsetY = startVP.offsetY + Double(viewPt.y - startView.y)
            syncWebViews()
            updateHoverPlayerFrame()
            needsDisplay = true

        case .movingItems(let startWorld, let initialFrames, let didRecordUndo):
            if !didRecordUndo {
                controller.pushUndoSnapshot()
                dragMode = .movingItems(startWorld: startWorld, initialFrames: initialFrames, didRecordUndo: true)
            }
            let dx = worldPt.x - startWorld.x
            let dy = worldPt.y - startWorld.y
            for idx in controller.project.items.indices {
                let id = controller.project.items[idx].id
                guard let orig = initialFrames[id], !controller.project.items[idx].isLocked else { continue }
                controller.project.items[idx].x = Double(orig.origin.x + dx)
                controller.project.items[idx].y = Double(orig.origin.y + dy)
            }
            syncWebViews()
            updateHoverPlayerFrame()
            needsDisplay = true

        case .resizingItem(let id, let corner, let startWorld, let initialFrame, let didRecordUndo):
            if !didRecordUndo {
                controller.pushUndoSnapshot()
                dragMode = .resizingItem(id: id, corner: corner, startWorld: startWorld, initialFrame: initialFrame, didRecordUndo: true)
            }
            let dx = worldPt.x - startWorld.x
            let dy = worldPt.y - startWorld.y
            if let idx = controller.project.items.firstIndex(where: { $0.id == id }) {
                var f = initialFrame
                switch corner {
                case .bottomRight:
                    f.size.width = max(80, initialFrame.width + dx)
                    f.size.height = max(48, initialFrame.height + dy)
                case .bottomLeft:
                    let newW = max(80, initialFrame.width - dx)
                    f.origin.x = initialFrame.maxX - newW
                    f.size.width = newW
                    f.size.height = max(48, initialFrame.height + dy)
                case .topRight:
                    let newH = max(48, initialFrame.height - dy)
                    f.origin.y = initialFrame.maxY - newH
                    f.size.width = max(80, initialFrame.width + dx)
                    f.size.height = newH
                case .topLeft:
                    let newW = max(80, initialFrame.width - dx)
                    let newH = max(48, initialFrame.height - dy)
                    f.origin.x = initialFrame.maxX - newW
                    f.origin.y = initialFrame.maxY - newH
                    f.size.width = newW
                    f.size.height = newH
                }
                controller.project.items[idx].frame = f
            }
            syncWebViews()
            updateHoverPlayerFrame()
            needsDisplay = true

        case .marquee(let startWorld, _):
            dragMode = .marquee(startWorld: startWorld, currentWorld: worldPt)
            let rect = normalizedRect(from: startWorld, to: worldPt)
            controller.selectedItemIDs = Set(
                controller.project.items.filter { $0.frame.intersects(rect) }.map(\.id)
            )
            needsDisplay = true

        case .drawingArrow(let fromID, let startWorld, _):
            dragMode = .drawingArrow(fromItemID: fromID, startWorld: startWorld, currentWorld: worldPt)
            needsDisplay = true

        case .drawingInk(var points):
            let p = Double(event.pressure > 0.01 ? event.pressure : 0.5)
            if let last = points.last {
                let dist = hypot(Double(worldPt.x) - last.x, Double(worldPt.y) - last.y)
                if dist >= 1.5 / max(controller.project.viewport.zoom, 0.25) {
                    points.append(InkPoint(x: Double(worldPt.x), y: Double(worldPt.y), pressure: p))
                    dragMode = .drawingInk(points: points)
                    needsDisplay = true
                }
            }

        case .creatingBox(let kind, let startWorld, _):
            dragMode = .creatingBox(kind: kind, startWorld: startWorld, currentWorld: worldPt)
            needsDisplay = true
        }
    }

    public override func mouseUp(with event: NSEvent) {
        let viewPt = convert(event.locationInWindow, from: nil)
        let worldPt = CanvasMath.viewToWorld(viewPt, viewport: controller.project.viewport)

        switch dragMode {
        case .panning:
            NSCursor.arrow.set()
            controller.scheduleSave()

        case .movingItems(_, _, let didRecordUndo), .resizingItem(_, _, _, _, let didRecordUndo):
            if didRecordUndo {
                controller.scheduleSave()
            }

        case .drawingArrow(let fromID, let startWorld, _):
            let toItem = topItem(at: worldPt)
            let toID = (toItem?.id != fromID) ? toItem?.id : nil
            let dist = hypot(worldPt.x - startWorld.x, worldPt.y - startWorld.y)
            if dist >= 12 || (fromID != nil && toID != nil) {
                let conn = BoardConnection(
                    fromItemID: fromID,
                    toItemID: toID,
                    startX: Double(startWorld.x),
                    startY: Double(startWorld.y),
                    endX: Double(worldPt.x),
                    endY: Double(worldPt.y),
                    colorHex: controller.activeColorHex,
                    lineWidth: max(2.0, min(controller.activeStrokeWidth, 6.0))
                )
                controller.addConnection(conn)
            }
            controller.activeTool = .select

        case .drawingInk(let points):
            if points.count >= 2 {
                let stroke = InkStroke(
                    points: points,
                    colorHex: controller.activeColorHex,
                    baseWidth: controller.activeStrokeWidth
                )
                controller.addStroke(stroke)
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
                title: kind == .frame ? L10n.shared.t("item.frame_default_title") : L10n.shared.t("item.shape_default_title"),
                shapeKind: controller.activeShapeKind
            )
            _ = controller.addItem(item)
            controller.activeTool = .select

        case .marquee, .none:
            break
        }

        dragMode = .none
        needsDisplay = true
    }

    // MARK: - Inline Card Action Buttons

    private func cardActionRects(for item: BoardItem) -> (primary: CGRect?, secondary: CGRect?) {
        let vr = CanvasMath.worldRectToView(item.frame, viewport: controller.project.viewport)
        guard vr.width >= 110 && vr.height >= 44 else { return (nil, nil) }

        switch item.kind {
        case .webLink:
            let btnH: CGFloat = 22
            let embedRect = CGRect(x: vr.maxX - 78, y: vr.minY + 8, width: 70, height: btnH)
            let openRect = CGRect(x: vr.maxX - 108, y: vr.minY + 8, width: 24, height: btnH)
            return (embedRect, openRect)
        case .code:
            let copyRect = CGRect(x: vr.maxX - 58, y: vr.minY + 6, width: 50, height: 20)
            return (copyRect, nil)
        default:
            return (nil, nil)
        }
    }

    private func handleInlineCardButtonClick(item: BoardItem, viewPoint: CGPoint) -> Bool {
        let rects = cardActionRects(for: item)
        if item.kind == .webLink {
            if let embedRect = rects.primary, embedRect.contains(viewPoint) {
                controller.toggleWebEmbed(itemID: item.id)
                return true
            }
            if let openRect = rects.secondary, openRect.contains(viewPoint),
               let urlStr = item.urlString, let url = URL(string: urlStr) {
                NSWorkspace.shared.open(url)
                return true
            }
        } else if item.kind == .code {
            if let copyRect = rects.primary, copyRect.contains(viewPoint) {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(item.textContent, forType: .string)
                controller.statusMessage = L10n.shared.t("code.copied")
                return true
            }
        }
        return false
    }

    // MARK: - Inline Editor Overlay (Markdown / Code / Shape / Frame / Web Link)

    private func beginInlineEditing(item: BoardItem) {
        commitInlineEditor()
        editingItemID = item.id

        let vr = CanvasMath.worldRectToView(item.frame, viewport: controller.project.viewport)
        let editorW = max(260, min(vr.width, 480))
        let editorH = max(140, min(vr.height, 340))
        let editorRect = CGRect(
            x: max(16, min(vr.minX, bounds.width - editorW - 16)),
            y: max(56, min(vr.minY, bounds.height - editorH - 72)),
            width: editorW,
            height: editorH
        )

        let container = NSVisualEffectView(frame: editorRect)
        container.material = .popover
        container.blendingMode = .withinWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 10
        container.layer?.borderWidth = 1.2
        container.layer?.borderColor = AxolotlPalette.nsColor(fromHex: item.strokeColorHex, alpha: 0.85).cgColor

        let titleField = NSTextField(frame: NSRect(x: 10, y: 10, width: editorW - 84, height: 24))
        titleField.stringValue = (item.kind == .webLink) ? (item.urlString ?? item.title) : item.title
        titleField.placeholderString = item.kind == .webLink
            ? L10n.shared.t("editor.url_placeholder")
            : L10n.shared.t("editor.title_placeholder")
        titleField.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        titleField.isBordered = true
        titleField.bezelStyle = .roundedBezel
        container.addSubview(titleField)

        let doneBtn = NSButton(title: L10n.shared.t("editor.done"), target: self, action: #selector(handleDoneEditing))
        doneBtn.frame = NSRect(x: editorW - 68, y: 9, width: 58, height: 25)
        doneBtn.bezelStyle = .rounded
        container.addSubview(doneBtn)

        if item.kind == .markdown || item.kind == .code {
            let scroll = NSScrollView(frame: NSRect(x: 10, y: 42, width: editorW - 20, height: editorH - 52))
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false
            scroll.borderType = .bezelBorder

            let tv = NSTextView(frame: scroll.bounds)
            tv.isEditable = true
            tv.isRichText = false
            tv.drawsBackground = true
            tv.backgroundColor = NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.16, alpha: 0.92)
            tv.textColor = .white
            tv.insertionPointColor = .white
            tv.font = item.kind == .code
                ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
                : NSFont.systemFont(ofSize: 12.5)
            tv.string = item.textContent
            scroll.documentView = tv
            container.addSubview(scroll)
            self.inlineTextView = tv
        } else {
            // Compact height for title-only items (Shape / Frame / Web Link)
            container.frame.size.height = 46
            self.inlineTextView = nil
        }

        addSubview(container)
        self.inlineEditorContainer = container
        self.inlineTitleField = titleField
        window?.makeFirstResponder(inlineTextView ?? titleField)
    }

    @objc private func handleDoneEditing() {
        commitInlineEditor()
    }

    private func commitInlineEditor() {
        guard let id = editingItemID else { return }
        let newTitle = inlineTitleField?.stringValue ?? ""
        let newBody = inlineTextView?.string

        controller.updateItem(id: id, recordUndo: true) { item in
            if item.kind == .webLink {
                var urlStr = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !urlStr.isEmpty && !urlStr.lowercased().hasPrefix("http://") && !urlStr.lowercased().hasPrefix("https://") {
                    urlStr = "https://\(urlStr)"
                }
                item.urlString = urlStr
                item.textContent = urlStr
                item.title = URL(string: urlStr)?.host ?? urlStr
            } else {
                item.title = newTitle
                if let newBody {
                    item.textContent = newBody
                }
            }
        }

        inlineEditorContainer?.removeFromSuperview()
        inlineEditorContainer = nil
        inlineTitleField = nil
        inlineTextView = nil
        editingItemID = nil
        window?.makeFirstResponder(self)
        syncWebViews()
        needsDisplay = true
    }

    // MARK: - Live Hover Media Playback (Inspired by LiveFrame)

    private func updateHoverMediaTarget(atWorldPoint worldPt: CGPoint) {
        let hit = topItem(at: worldPt)
        let playableHit: BoardItem? = {
            guard let hit else { return nil }
            switch hit.kind {
            case .video, .livePhoto, .gif: return hit
            default: return nil
            }
        }()

        if playableHit?.id == hoveredItemID {
            return
        }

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
            pLayer.frame = CanvasMath.worldRectToView(item.frame, viewport: controller.project.viewport)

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
        pLayer.frame = CanvasMath.worldRectToView(item.frame, viewport: controller.project.viewport)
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

    // MARK: - Embedded WKWebView Management (Web Iframe Mode)

    private func syncWebViews() {
        let activeEmbeds = controller.project.items.filter { $0.kind == .webLink && $0.isWebEmbedActive }
        let activeIDs = Set(activeEmbeds.map(\.id))

        // Remove stale WKWebViews immediately to release WebKit memory
        for (id, wv) in webViews where !activeIDs.contains(id) {
            wv.stopLoading()
            wv.removeFromSuperview()
            webViews.removeValue(forKey: id)
        }

        let headerH: CGFloat = 34
        for item in activeEmbeds {
            let vr = CanvasMath.worldRectToView(item.frame, viewport: controller.project.viewport)
            let wvFrame = CGRect(
                x: vr.minX + 2,
                y: vr.minY + headerH,
                width: max(80, vr.width - 4),
                height: max(60, vr.height - headerH - 2)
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
            wv.isHidden = !bounds.intersects(vr)
        }
    }

    // MARK: - Hit Testing

    private func topItem(at worldPoint: CGPoint) -> BoardItem? {
        let sorted = controller.project.items.sorted { $0.zIndex > $1.zIndex }
        return sorted.first { $0.frame.contains(worldPoint) }
    }

    private func resizeCorner(for item: BoardItem, atViewPoint viewPt: CGPoint) -> ResizeCorner? {
        let vr = CanvasMath.worldRectToView(item.frame, viewport: controller.project.viewport)
        let r: CGFloat = 9
        let corners: [(ResizeCorner, CGPoint)] = [
            (.topLeft, CGPoint(x: vr.minX, y: vr.minY)),
            (.topRight, CGPoint(x: vr.maxX, y: vr.minY)),
            (.bottomLeft, CGPoint(x: vr.minX, y: vr.maxY)),
            (.bottomRight, CGPoint(x: vr.maxX, y: vr.maxY))
        ]
        for (corner, pt) in corners {
            if hypot(viewPt.x - pt.x, viewPt.y - pt.y) <= r {
                return corner
            }
        }
        return nil
    }

    private func connectionHit(atWorldPoint pt: CGPoint) -> BoardConnection? {
        let itemsByID = Dictionary(uniqueKeysWithValues: controller.project.items.map { ($0.id, $0) })
        let threshold: CGFloat = 10.0 / max(CGFloat(controller.project.viewport.zoom), 0.25)

        for conn in controller.project.connections {
            let (a, b) = resolvedEndpoints(for: conn, itemsByID: itemsByID)
            if distanceFromPoint(pt, toSegment: (a, b)) <= threshold {
                return conn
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

    private func resolvedEndpoints(for conn: BoardConnection, itemsByID: [String: BoardItem]) -> (CGPoint, CGPoint) {
        let fromItem = conn.fromItemID.flatMap { itemsByID[$0] }
        let toItem = conn.toItemID.flatMap { itemsByID[$0] }

        if let a = fromItem, let b = toItem {
            return CanvasMath.edgeEndpoints(from: a.frame, to: b.frame)
        }
        let start = fromItem.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) } ?? CGPoint(x: conn.startX, y: conn.startY)
        let end = toItem.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) } ?? CGPoint(x: conn.endX, y: conn.endY)
        return (start, end)
    }

    private func normalizedRect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    // MARK: - CoreGraphics Drawing (120 Hz Crisp Rendering)

    public override func draw(_ dirtyRect: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        let project = controller.project
        let vp = project.viewport

        // 1. Project Backdrop (Solid color, Wallpaper image, or PureRef Transparent)
        drawBackdrop(in: bounds, project: project, cg: cg)

        // 2. Adaptive Infinite Grid
        if project.gridStyle != .none && project.backgroundOpacity > 0.04 {
            drawGrid(in: bounds, viewport: vp, style: project.gridStyle, cg: cg)
        }

        // 3. Board Items (sorted back-to-front by zIndex)
        let sortedItems = project.items.sorted { $0.zIndex < $1.zIndex }
        let itemsByID = Dictionary(uniqueKeysWithValues: sortedItems.map { ($0.id, $0) })

        for item in sortedItems {
            let vr = CanvasMath.worldRectToView(item.frame, viewport: vp)
            guard vr.intersects(bounds.insetBy(dx: -40, dy: -40)) else { continue }
            drawItem(item, inViewRect: vr, zoom: CGFloat(vp.zoom), cg: cg)
        }

        // 4. Diagram Arrows / Connections
        for conn in project.connections {
            let (wa, wb) = resolvedEndpoints(for: conn, itemsByID: itemsByID)
            let va = CanvasMath.worldToView(wa, viewport: vp)
            let vb = CanvasMath.worldToView(wb, viewport: vp)
            let isSelected = (controller.selectedConnectionID == conn.id)
            drawArrow(from: va, to: vb, conn: conn, isSelected: isSelected, zoom: CGFloat(vp.zoom), cg: cg)
        }

        // 5. Pressure-Sensitive Ink Strokes
        for stroke in project.strokes {
            drawInkStroke(stroke, viewport: vp, cg: cg)
        }

        // 6. Active Drag Previews (Ink, Arrow, Box, Marquee)
        switch dragMode {
        case .drawingInk(let points):
            let preview = InkStroke(points: points, colorHex: controller.activeColorHex, baseWidth: controller.activeStrokeWidth)
            drawInkStroke(preview, viewport: vp, cg: cg)
        case .drawingArrow(_, let startW, let curW):
            let va = CanvasMath.worldToView(startW, viewport: vp)
            let vb = CanvasMath.worldToView(curW, viewport: vp)
            let temp = BoardConnection(colorHex: controller.activeColorHex, lineWidth: max(2.0, controller.activeStrokeWidth))
            drawArrow(from: va, to: vb, conn: temp, isSelected: false, zoom: CGFloat(vp.zoom), cg: cg)
        case .creatingBox(_, let startW, let curW):
            let vr = CanvasMath.worldRectToView(normalizedRect(from: startW, to: curW), viewport: vp)
            let c = AxolotlPalette.nsColor(fromHex: controller.activeColorHex)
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
    }

    private func drawBackdrop(in rect: NSRect, project: BoardProject, cg: CGContext) {
        cg.clear(rect)
        let alpha = CGFloat(project.backgroundOpacity)
        if project.backgroundMode == .transparent || alpha <= 0.005 {
            // Keep 1/255 alpha so macOS WindowServer still delivers clicks and drops on transparent boards
            NSColor.black.withAlphaComponent(0.01).setFill()
            NSBezierPath(rect: rect).fill()
            return
        }

        let bgColor = AxolotlPalette.nsColor(fromHex: project.backgroundColorHex, alpha: alpha)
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

    private func drawItem(_ item: BoardItem, inViewRect vr: CGRect, zoom: CGFloat, cg: CGContext) {
        let isSelected = controller.selectedItemIDs.contains(item.id)
        let accent = AxolotlPalette.nsColor(fromHex: item.strokeColorHex)
        let radius: CGFloat = min(10, max(4, 9 * zoom))

        switch item.kind {
        case .frame:
            let path = NSBezierPath(roundedRect: vr, xRadius: radius, yRadius: radius)
            accent.withAlphaComponent(0.10).setFill()
            path.fill()
            accent.withAlphaComponent(isSelected ? 0.95 : 0.45).setStroke()
            path.lineWidth = isSelected ? 2.0 : 1.2
            path.stroke()

            if !item.title.isEmpty {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: max(10, min(14, 12.5 * zoom)), weight: .semibold),
                    .foregroundColor: accent.withAlphaComponent(0.95)
                ]
                (item.title as NSString).draw(at: NSPoint(x: vr.minX + 10, y: vr.minY + 8), withAttributes: attrs)
            }

        case .shape:
            let path = shapePath(kind: item.shapeKind, rect: vr, zoom: zoom)
            AxolotlPalette.nsColor(fromHex: item.colorHex, alpha: 0.92).setFill()
            path.fill()
            accent.withAlphaComponent(isSelected ? 1.0 : 0.78).setStroke()
            path.lineWidth = isSelected ? 2.2 : 1.5
            path.stroke()

            if !item.title.isEmpty {
                let para = NSMutableParagraphStyle()
                para.alignment = .center
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: max(10, min(16, 13 * zoom)), weight: .semibold),
                    .foregroundColor: AxolotlPalette.nsColor(fromHex: item.textColorHex),
                    .paragraphStyle: para
                ]
                let textSize = (item.title as NSString).size(withAttributes: attrs)
                let textRect = CGRect(x: vr.minX + 8, y: vr.midY - textSize.height / 2.0, width: vr.width - 16, height: textSize.height + 2)
                (item.title as NSString).draw(in: textRect, withAttributes: attrs)
            }

        case .image, .gif, .video, .livePhoto:
            let cardPath = NSBezierPath(roundedRect: vr, xRadius: radius, yRadius: radius)
            NSColor(calibratedRed: 0.09, green: 0.11, blue: 0.15, alpha: 0.95).setFill()
            cardPath.fill()

            NSGraphicsContext.saveGraphicsState()
            cardPath.addClip()
            if item.id == hoveredItemID, item.kind == .gif, let gifFrame = hoverGIFFrame {
                let nsImg = NSImage(cgImage: gifFrame, size: vr.size)
                nsImg.draw(in: vr, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            } else if let filename = item.mediaAssetFilename {
                let url = controller.store.assetURL(projectID: controller.project.id, filename: filename)
                let maxPx = Int(max(vr.width, vr.height) * 2.0)
                if let img = MediaLoader.shared.loadPreviewImage(url: url, kind: item.kind, maxPixelSize: maxPx) {
                    let drawRect = aspectFillRect(imageSize: img.size, in: vr)
                    img.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                }
            }
            NSGraphicsContext.restoreGraphicsState()

            // Subtle media badge (LIVE / GIF / VID)
            if item.kind != .image && vr.width > 70 {
                let badgeText = item.kind == .livePhoto ? "LIVE" : (item.kind == .gif ? "GIF" : "VIDEO")
                drawSmallPill(text: badgeText, at: CGPoint(x: vr.minX + 8, y: vr.minY + 8), bg: NSColor.black.withAlphaComponent(0.58), fg: .white)
            }

            let borderCol = isSelected ? accent : NSColor.white.withAlphaComponent(0.14)
            borderCol.setStroke()
            cardPath.lineWidth = isSelected ? 2.2 : 1.0
            cardPath.stroke()

        case .markdown:
            drawCardChrome(vr: vr, radius: radius, bgHex: item.colorHex, accent: accent, isSelected: isSelected)
            drawMarkdownCard(item: item, vr: vr, zoom: zoom, accent: accent)

        case .code:
            drawCardChrome(vr: vr, radius: radius, bgHex: item.colorHex, accent: accent, isSelected: isSelected)
            drawCodeCard(item: item, vr: vr, zoom: zoom, accent: accent)

        case .webLink:
            drawCardChrome(vr: vr, radius: radius, bgHex: item.colorHex, accent: accent, isSelected: isSelected)
            drawWebLinkCard(item: item, vr: vr, zoom: zoom, accent: accent)

        case .model3D:
            drawCardChrome(vr: vr, radius: radius, bgHex: item.colorHex, accent: accent, isSelected: isSelected)
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: max(10, 12 * zoom), weight: .semibold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.92),
                .paragraphStyle: para
            ]
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: max(9, 10 * zoom)),
                .foregroundColor: accent.withAlphaComponent(0.85),
                .paragraphStyle: para
            ]
            (item.title as NSString).draw(in: CGRect(x: vr.minX + 8, y: vr.midY - 16, width: vr.width - 16, height: 18), withAttributes: titleAttrs)
            ("USDZ / SceneKit Ready" as NSString).draw(in: CGRect(x: vr.minX + 8, y: vr.midY + 4, width: vr.width - 16, height: 16), withAttributes: subAttrs)
        }

        if isSelected {
            drawSelectionHandles(for: vr, accent: accent)
        }
    }

    private func drawCardChrome(vr: CGRect, radius: CGFloat, bgHex: String, accent: NSColor, isSelected: Bool) {
        let path = NSBezierPath(roundedRect: vr, xRadius: radius, yRadius: radius)
        AxolotlPalette.nsColor(fromHex: bgHex, alpha: 0.94).setFill()
        path.fill()
        (isSelected ? accent : accent.withAlphaComponent(0.42)).setStroke()
        path.lineWidth = isSelected ? 2.2 : 1.1
        path.stroke()
    }

    private func drawMarkdownCard(item: BoardItem, vr: CGRect, zoom: CGFloat, accent: NSColor) {
        let pad: CGFloat = 10
        let titleFont = NSFont.systemFont(ofSize: max(10, min(15, 12.5 * zoom)), weight: .semibold)
        var y = vr.minY + pad

        if !item.title.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: accent]
            (item.title as NSString).draw(in: CGRect(x: vr.minX + pad, y: y, width: vr.width - pad * 2, height: 20), withAttributes: attrs)
            y += 22
        }

        let bodyFontSize = max(9.5, min(14, 11.5 * zoom))
        let rendered = NSMutableAttributedString()
        for rawLine in item.textContent.components(separatedBy: .newlines) {
            let line: String
            let font: NSFont
            let color: NSColor
            if rawLine.hasPrefix("# ") {
                line = String(rawLine.dropFirst(2))
                font = NSFont.systemFont(ofSize: bodyFontSize + 2.5, weight: .bold)
                color = .white
            } else if rawLine.hasPrefix("## ") {
                line = String(rawLine.dropFirst(3))
                font = NSFont.systemFont(ofSize: bodyFontSize + 1.0, weight: .semibold)
                color = .white.withAlphaComponent(0.95)
            } else if rawLine.hasPrefix("- ") || rawLine.hasPrefix("* ") {
                line = "• " + String(rawLine.dropFirst(2))
                font = NSFont.systemFont(ofSize: bodyFontSize)
                color = .white.withAlphaComponent(0.86)
            } else {
                line = rawLine
                font = NSFont.systemFont(ofSize: bodyFontSize)
                color = .white.withAlphaComponent(0.84)
            }
            rendered.append(NSAttributedString(string: line + "\n", attributes: [.font: font, .foregroundColor: color]))
        }

        let bodyRect = CGRect(x: vr.minX + pad, y: y, width: vr.width - pad * 2, height: max(12, vr.maxY - y - pad))
        rendered.draw(in: bodyRect)
    }

    private func drawCodeCard(item: BoardItem, vr: CGRect, zoom: CGFloat, accent: NSColor) {
        let headerH: CGFloat = 28
        let headerRect = CGRect(x: vr.minX + 1, y: vr.minY + 1, width: vr.width - 2, height: headerH)
        NSColor.white.withAlphaComponent(0.05).setFill()
        NSBezierPath(rect: headerRect).fill()

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: max(9.5, min(13, 11 * zoom)), weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.9)
        ]
        let headerLabel = item.codeLanguage.isEmpty ? item.title : "\(item.title) · \(item.codeLanguage)"
        (headerLabel as NSString).draw(in: CGRect(x: vr.minX + 10, y: vr.minY + 7, width: max(20, vr.width - 74), height: 16), withAttributes: titleAttrs)

        if let copyRect = cardActionRects(for: item).primary {
            drawButtonPill(text: L10n.shared.t("code.copy"), rect: copyRect, tint: accent)
        }

        let codeFont = NSFont.monospacedSystemFont(ofSize: max(9, min(13, 11 * zoom)), weight: .regular)
        let highlighted = highlightCode(item.textContent, font: codeFont)
        let bodyRect = CGRect(x: vr.minX + 10, y: vr.minY + headerH + 6, width: vr.width - 20, height: max(10, vr.height - headerH - 14))
        highlighted.draw(in: bodyRect)
    }

    private func drawWebLinkCard(item: BoardItem, vr: CGRect, zoom: CGFloat, accent: NSColor) {
        let headerH: CGFloat = 34
        let headerRect = CGRect(x: vr.minX + 1, y: vr.minY + 1, width: vr.width - 2, height: headerH)
        NSColor.white.withAlphaComponent(0.05).setFill()
        NSBezierPath(rect: headerRect).fill()

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: max(10, min(13.5, 11.5 * zoom)), weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        (item.title as NSString).draw(in: CGRect(x: vr.minX + 10, y: vr.minY + 9, width: max(20, vr.width - 122), height: 18), withAttributes: titleAttrs)

        let rects = cardActionRects(for: item)
        if let embedRect = rects.primary {
            let label = item.isWebEmbedActive ? L10n.shared.t("web.card_mode") : L10n.shared.t("web.embed_mode")
            drawButtonPill(text: label, rect: embedRect, tint: accent)
        }
        if let openRect = rects.secondary {
            drawButtonPill(text: "↗", rect: openRect, tint: NSColor.white.withAlphaComponent(0.35))
        }

        if !item.isWebEmbedActive {
            let urlAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: max(9, min(12, 10.5 * zoom))),
                .foregroundColor: accent.withAlphaComponent(0.9)
            ]
            let displayURL = item.urlString ?? item.textContent
            (displayURL as NSString).draw(in: CGRect(x: vr.minX + 10, y: vr.minY + headerH + 10, width: vr.width - 20, height: 32), withAttributes: urlAttrs)
        }
    }

    private func highlightCode(_ code: String, font: NSFont) -> NSAttributedString {
        let base = NSMutableAttributedString(string: code, attributes: [
            .font: font,
            .foregroundColor: NSColor(calibratedRed: 0.88, green: 0.91, blue: 0.96, alpha: 1.0)
        ])
        let fullRange = NSRange(location: 0, length: (code as NSString).length)

        let patterns: [(String, NSColor)] = [
            ("\\b(func|let|var|struct|class|enum|import|return|if|else|for|while|guard|await|async|try|public|private|const|function|export|def|from)\\b", NSColor(calibratedRed: 0.96, green: 0.56, blue: 0.70, alpha: 1.0)),
            ("\"[^\"\\n]*\"", NSColor(calibratedRed: 0.58, green: 0.88, blue: 0.65, alpha: 1.0)),
            ("//[^\\n]*", NSColor(calibratedRed: 0.50, green: 0.56, blue: 0.66, alpha: 1.0)),
            ("\\b[0-9]+(\\.[0-9]+)?\\b", NSColor(calibratedRed: 0.99, green: 0.79, blue: 0.34, alpha: 1.0))
        ]

        for (pattern, color) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                for match in regex.matches(in: code, range: fullRange) {
                    base.addAttribute(.foregroundColor, value: color, range: match.range)
                }
            }
        }
        return base
    }

    private func drawArrow(from a: CGPoint, to b: CGPoint, conn: BoardConnection, isSelected: Bool, zoom: CGFloat, cg: CGContext) {
        let color = AxolotlPalette.nsColor(fromHex: conn.colorHex)
        let width = max(1.2, CGFloat(conn.lineWidth) * zoom)

        cg.saveGState()
        cg.setStrokeColor((isSelected ? NSColor.white : color).cgColor)
        cg.setLineWidth(isSelected ? width + 1.2 : width)
        cg.setLineCap(.round)
        if conn.style == .dashed {
            cg.setLineDash(phase: 0, lengths: [7 * zoom, 5 * zoom])
        }
        cg.move(to: a)
        cg.addLine(to: b)
        cg.strokePath()

        if conn.hasEndArrow {
            drawArrowHead(tip: b, from: a, color: isSelected ? .white : color, size: max(8, 11 * zoom), cg: cg)
        }
        if conn.hasStartArrow {
            drawArrowHead(tip: a, from: b, color: isSelected ? .white : color, size: max(8, 11 * zoom), cg: cg)
        }
        cg.restoreGState()

        if !conn.label.isEmpty {
            let mid = CGPoint(x: (a.x + b.x) / 2.0, y: (a.y + b.y) / 2.0)
            drawSmallPill(text: conn.label, at: CGPoint(x: mid.x - 24, y: mid.y - 10), bg: NSColor(calibratedRed: 0.11, green: 0.13, blue: 0.18, alpha: 0.92), fg: color)
        }
    }

    private func drawArrowHead(tip: CGPoint, from tail: CGPoint, color: NSColor, size: CGFloat, cg: CGContext) {
        let angle = atan2(tip.y - tail.y, tip.x - tail.x)
        let wing: CGFloat = 0.45
        let p1 = CGPoint(x: tip.x - size * cos(angle - wing), y: tip.y - size * sin(angle - wing))
        let p2 = CGPoint(x: tip.x - size * cos(angle + wing), y: tip.y - size * sin(angle + wing))
        cg.setFillColor(color.cgColor)
        cg.move(to: tip)
        cg.addLine(to: p1)
        cg.addLine(to: p2)
        cg.closePath()
        cg.fillPath()
    }

    private func drawInkStroke(_ stroke: InkStroke, viewport: CanvasViewport, cg: CGContext) {
        guard stroke.points.count >= 2 else { return }
        let color = AxolotlPalette.nsColor(fromHex: stroke.colorHex)
        let zoom = CGFloat(viewport.zoom)

        cg.saveGState()
        cg.setStrokeColor(color.cgColor)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)

        for i in 1..<stroke.points.count {
            let p0 = stroke.points[i - 1]
            let p1 = stroke.points[i]
            let v0 = CanvasMath.worldToView(CGPoint(x: p0.x, y: p0.y), viewport: viewport)
            let v1 = CanvasMath.worldToView(CGPoint(x: p1.x, y: p1.y), viewport: viewport)
            let avgPressure = (p0.pressure + p1.pressure) / 2.0
            let w = max(1.0, CGFloat(stroke.baseWidth) * zoom * CGFloat(0.35 + avgPressure * 1.15))
            cg.setLineWidth(w)
            cg.move(to: v0)
            cg.addLine(to: v1)
            cg.strokePath()
        }
        cg.restoreGState()
    }

    private func drawSelectionHandles(for vr: CGRect, accent: NSColor) {
        let size: CGFloat = 8
        let pts = [
            CGPoint(x: vr.minX, y: vr.minY),
            CGPoint(x: vr.maxX, y: vr.minY),
            CGPoint(x: vr.minX, y: vr.maxY),
            CGPoint(x: vr.maxX, y: vr.maxY)
        ]
        for pt in pts {
            let r = CGRect(x: pt.x - size / 2, y: pt.y - size / 2, width: size, height: size)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: r).fill()
            accent.setStroke()
            let p = NSBezierPath(ovalIn: r)
            p.lineWidth = 1.5
            p.stroke()
        }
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

    private func shapePath(kind: ShapeKind, rect: CGRect, zoom: CGFloat) -> NSBezierPath {
        switch kind {
        case .rectangle:
            return NSBezierPath(rect: rect)
        case .roundedRect:
            return NSBezierPath(roundedRect: rect, xRadius: min(14, 12 * zoom), yRadius: min(14, 12 * zoom))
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

    private func aspectFillRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0 && imageSize.height > 0 else { return bounds }
        let scale = max(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(x: bounds.midX - w / 2.0, y: bounds.midY - h / 2.0, width: w, height: h)
    }
}
