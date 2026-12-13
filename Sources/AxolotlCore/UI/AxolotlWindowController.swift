import AppKit
import SwiftUI

/// Custom transparent-capable window supporting both native macOS Full-Screen Spaces
/// and borderless always-on-top PureRef floating mode.
/// Mounts each floating HUD pill in its own compact NSHostingView so 100% of both the
/// canvas and the HUD buttons receive native clicks with zero hitTest interference.
@MainActor
public final class AxolotlWindowController: NSWindowController, NSWindowDelegate {
    public let boardController: BoardController
    public let canvasView: InfiniteCanvasView

    private let topLeftHUD: NSHostingView<TopLeftProjectHUD>
    private let topRightHUD: NSHostingView<TopRightModeHUD>
    private let bottomDockHUD: NSHostingView<BottomToolDockHUD>
    private let bottomZoomHUD: NSHostingView<BottomZoomHUD>

    public init(boardController: BoardController) {
        self.boardController = boardController
        self.canvasView = InfiniteCanvasView(controller: boardController)

        self.topLeftHUD = NSHostingView(rootView: TopLeftProjectHUD(controller: boardController))
        self.topRightHUD = NSHostingView(rootView: TopRightModeHUD(controller: boardController))
        self.bottomDockHUD = NSHostingView(rootView: BottomToolDockHUD(controller: boardController))

        let canvas = self.canvasView
        self.bottomZoomHUD = NSHostingView(
            rootView: BottomZoomHUD(
                controller: boardController,
                onZoomIn: { [weak canvas] in canvas?.zoomBy(factor: 1.2) },
                onZoomOut: { [weak canvas] in canvas?.zoomBy(factor: 1.0 / 1.2) },
                onResetZoom: { [weak canvas] in canvas?.resetZoomTo100() },
                onFitAll: { [weak canvas] in canvas?.fitAllContent() }
            )
        )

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

        for hudView in [topLeftHUD, topRightHUD, bottomDockHUD, bottomZoomHUD] as [NSView] {
            hudView.translatesAutoresizingMaskIntoConstraints = false
            hudView.wantsLayer = true
            hudView.layer?.backgroundColor = NSColor.clear.cgColor
            container.addSubview(hudView)
        }

        // Pin top HUD pills below the transparent titlebar (and below the notch in full-screen)
        // so NSTitlebarContainerView never intercepts clicks on top HUD controls.
        NSLayoutConstraint.activate([
            topLeftHUD.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            topLeftHUD.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: 8),

            topRightHUD.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            topRightHUD.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: 8),

            bottomDockHUD.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            bottomDockHUD.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14),

            bottomZoomHUD.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            bottomZoomHUD.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14)
        ])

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
