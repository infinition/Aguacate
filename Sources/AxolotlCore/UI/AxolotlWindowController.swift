import AppKit
import SwiftUI

/// Custom transparent-capable window supporting both native macOS Full-Screen Spaces
/// and borderless always-on-top PureRef floating mode.
@MainActor
public final class AxolotlWindowController: NSWindowController, NSWindowDelegate {
    public let boardController: BoardController
    public let canvasView: InfiniteCanvasView
    private let hudHostingView: NSHostingView<BoardHUDView>

    public init(boardController: BoardController) {
        self.boardController = boardController
        self.canvasView = InfiniteCanvasView(controller: boardController)

        weak var weakCanvas = canvasView
        let hud = BoardHUDView(
            controller: boardController,
            onZoomIn: { weakCanvas?.zoomBy(factor: 1.2) },
            onZoomOut: { weakCanvas?.zoomBy(factor: 1.0 / 1.2) },
            onResetZoom: { weakCanvas?.resetZoomTo100() },
            onFitAll: { weakCanvas?.fitAllContent() }
        )
        self.hudHostingView = PassThroughHostingView(rootView: hud)

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1280, height: 820)
        let initialRect = NSRect(
            x: screenFrame.minX + 60,
            y: screenFrame.minY + 40,
            width: min(1360, screenFrame.width - 120),
            height: min(860, screenFrame.height - 80)
        )

        let win = NSWindow(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Axolotl"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isOpaque = false
        win.backgroundColor = .clear
        win.collectionBehavior = [.fullScreenPrimary, .managed]
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 560, height: 400)

        super.init(window: win)
        win.delegate = self

        let container = NSView(frame: win.contentLayoutRect)
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true

        canvasView.frame = container.bounds
        canvasView.autoresizingMask = [.width, .height]
        container.addSubview(canvasView)

        hudHostingView.frame = container.bounds
        hudHostingView.autoresizingMask = [.width, .height]
        container.addSubview(hudHostingView)

        win.contentView = container

        boardController.onWindowStyleChanged = { [weak self] in
            self?.applyWindowAppearance()
        }
        boardController.onToggleFullScreenRequested = { [weak self] in
            self?.window?.toggleFullScreen(nil)
        }
        boardController.onRequestFocusWindow = { [weak self] in
            self?.showAndFocus()
        }

        applyWindowAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not implemented")
    }

    public func showAndFocus() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeFirstResponder(canvasView)
    }

    public func applyWindowAppearance() {
        guard let win = window else { return }
        let isPureRef = boardController.preferences.isFloatingPureRefMode
        let isTransparent = boardController.project.backgroundOpacity < 0.99 || boardController.project.backgroundMode == .transparent

        win.isOpaque = !isTransparent
        win.backgroundColor = .clear
        win.hasShadow = !isTransparent || !isPureRef
        win.level = isPureRef ? .floating : .normal
    }

    public func windowDidEnterFullScreen(_ notification: Notification) {
        boardController.isFullScreenSpace = true
    }

    public func windowDidExitFullScreen(_ notification: Notification) {
        boardController.isFullScreenSpace = false
        applyWindowAppearance()
    }

    public func windowDidResignKey(_ notification: Notification) {
        canvasView.stopAllHoverPlayback()
    }

    public func windowWillClose(_ notification: Notification) {
        canvasView.stopAllHoverPlayback()
        boardController.flushPendingSave()
    }
}

/// Hosting view that lets clicks on empty HUD areas pass straight through to the underlying canvas.
private final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === self {
            return nil
        }
        // Only intercept hits inside the top 58pt or bottom 68pt HUD strips where controls live.
        let topStrip = point.y >= bounds.height - 58
        let bottomStrip = point.y <= 68
        return (topStrip || bottomStrip) ? hit : nil
    }
}
