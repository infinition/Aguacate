import AppKit
import Combine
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
    private let selectionInspectorHUD: NSHostingView<SelectionInspectorHUD>
    private let bottomZoomHUD: NSHostingView<BottomZoomHUD>
    private let layersPanelHUD: NSHostingView<LayersPanelHUD>
    private let backpackPanelHUD: NSHostingView<BackpackPanelHUD>
    private let commandPaletteHUD: NSHostingView<CommandPaletteHUD>
    private let quickEditorHUD: NSHostingView<QuickEditorHUD>
    private var selectionCancellable: AnyCancellable?

    public init(boardController: BoardController) {
        self.boardController = boardController
        self.canvasView = InfiniteCanvasView(controller: boardController)

        self.topLeftHUD = NSHostingView(rootView: TopLeftProjectHUD(controller: boardController))
        self.topRightHUD = NSHostingView(rootView: TopRightModeHUD(controller: boardController))
        self.bottomDockHUD = NSHostingView(rootView: BottomToolDockHUD(controller: boardController))
        self.selectionInspectorHUD = NSHostingView(rootView: SelectionInspectorHUD(controller: boardController))
        self.layersPanelHUD = NSHostingView(rootView: LayersPanelHUD(controller: boardController))
        self.backpackPanelHUD = NSHostingView(rootView: BackpackPanelHUD(controller: boardController))
        self.commandPaletteHUD = NSHostingView(rootView: CommandPaletteHUD(controller: boardController))
        self.quickEditorHUD = NSHostingView(rootView: QuickEditorHUD(controller: boardController))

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
        win.titlebarSeparatorStyle = .none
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

        canvasView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(canvasView)

        let allHUDs: [NSView] = [
            topLeftHUD, topRightHUD, bottomDockHUD, selectionInspectorHUD,
            bottomZoomHUD, layersPanelHUD, backpackPanelHUD, commandPaletteHUD, quickEditorHUD
        ]
        for hudView in allHUDs {
            hudView.translatesAutoresizingMaskIntoConstraints = false
            hudView.wantsLayer = true
            hudView.layer?.backgroundColor = NSColor.clear.cgColor
            hudView.setContentHuggingPriority(.required, for: .horizontal)
            hudView.setContentHuggingPriority(.required, for: .vertical)
            container.addSubview(hudView)
        }
        topLeftHUD.sizingOptions = [.intrinsicContentSize]
        topRightHUD.sizingOptions = [.intrinsicContentSize]
        bottomDockHUD.sizingOptions = [.intrinsicContentSize]
        selectionInspectorHUD.sizingOptions = [.intrinsicContentSize]
        bottomZoomHUD.sizingOptions = [.intrinsicContentSize]
        layersPanelHUD.sizingOptions = [.intrinsicContentSize]
        backpackPanelHUD.sizingOptions = [.intrinsicContentSize]
        commandPaletteHUD.sizingOptions = [.intrinsicContentSize]
        quickEditorHUD.sizingOptions = [.intrinsicContentSize]

        layersPanelHUD.isHidden = true
        backpackPanelHUD.isHidden = true
        commandPaletteHUD.isHidden = true
        selectionInspectorHUD.isHidden = true
        quickEditorHUD.isHidden = true

        win.contentView = container

        // Pin canvasView via Auto Layout to all 4 edges of container so full-screen transitions
        // never leave an unclickable dead zone at the top of the screen.
        NSLayoutConstraint.activate([
            canvasView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            canvasView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            canvasView.topAnchor.constraint(equalTo: container.topAnchor),
            canvasView.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            topLeftHUD.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            topLeftHUD.topAnchor.constraint(equalTo: container.topAnchor, constant: 40),

            layersPanelHUD.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            layersPanelHUD.topAnchor.constraint(equalTo: topLeftHUD.bottomAnchor, constant: 10),

            topRightHUD.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            topRightHUD.topAnchor.constraint(equalTo: container.topAnchor, constant: 40),

            backpackPanelHUD.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            backpackPanelHUD.topAnchor.constraint(equalTo: topRightHUD.bottomAnchor, constant: 10),

            commandPaletteHUD.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            commandPaletteHUD.topAnchor.constraint(equalTo: container.topAnchor, constant: 88),

            quickEditorHUD.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            quickEditorHUD.topAnchor.constraint(equalTo: topRightHUD.bottomAnchor, constant: 10),

            bottomDockHUD.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            bottomDockHUD.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14),

            selectionInspectorHUD.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            selectionInspectorHUD.bottomAnchor.constraint(equalTo: bottomDockHUD.topAnchor, constant: -10),

            bottomZoomHUD.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            bottomZoomHUD.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14)
        ])

        selectionCancellable = Publishers.CombineLatest4(
            boardController.$selectedItemIDs,
            boardController.$selectedConnectionIDs,
            boardController.$selectedStrokeIDs,
            boardController.$activeTool
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _, _ in
            self?.applyHUDVisibility()
        }

        boardController.onWindowStyleChanged = { [weak self] in
            self?.applyWindowAppearance()
        }
        boardController.onHUDVisibilityChanged = { [weak self] in
            self?.applyHUDVisibility()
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
        let pinMode = boardController.preferences.windowPinMode
        let isPureRef = (pinMode == .alwaysOnTop) || boardController.preferences.isFloatingPureRefMode
        let isTransparent = boardController.project.backgroundOpacity < 0.99 || boardController.project.backgroundMode == .transparent

        win.isOpaque = !isTransparent
        win.backgroundColor = isTransparent
            ? .clear
            : AxolotlPalette.nsColor(fromHex: boardController.project.backgroundColorHex)
        win.hasShadow = !isTransparent || !isPureRef
        win.alphaValue = CGFloat(boardController.preferences.masterWindowOpacity)
        win.isMovable = !boardController.preferences.isWindowLocked
        win.ignoresMouseEvents = boardController.isClickThrough

        switch pinMode {
        case .alwaysOnTop:
            win.level = .floating
        case .alwaysOnBottom:
            win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        case .normal:
            win.level = isPureRef ? .floating : .normal
        }
    }

    public func applyHUDVisibility() {
        let reading = boardController.isReadingMode
        let navFading = boardController.isNavigatingCanvas
        let showInspector = !reading && boardController.shouldShowContextualBar && !boardController.isQuickEditorOpen
        let showQuickEditor = !reading && boardController.isQuickEditorOpen
        let targetAlpha: CGFloat = reading ? 0.0 : (navFading ? 0.14 : 1.0)
        let primaryHUDs: [NSView] = [topLeftHUD, topRightHUD, bottomDockHUD, bottomZoomHUD]

        if !reading {
            for v in primaryHUDs { v.isHidden = false }
            layersPanelHUD.isHidden = !boardController.isLayersPanelOpen
            backpackPanelHUD.isHidden = !boardController.isBackpackOpen || showQuickEditor
            commandPaletteHUD.isHidden = !boardController.isCommandPaletteOpen
            if showInspector { selectionInspectorHUD.isHidden = false }
            if showQuickEditor { quickEditorHUD.isHidden = false }
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = navFading ? 0.14 : 0.22
            for v in primaryHUDs {
                v.animator().alphaValue = targetAlpha
            }
            layersPanelHUD.animator().alphaValue = (reading || !boardController.isLayersPanelOpen) ? 0.0 : targetAlpha
            backpackPanelHUD.animator().alphaValue = (reading || !boardController.isBackpackOpen || showQuickEditor) ? 0.0 : targetAlpha
            commandPaletteHUD.animator().alphaValue = (reading || !boardController.isCommandPaletteOpen) ? 0.0 : 1.0
            selectionInspectorHUD.animator().alphaValue = showInspector ? targetAlpha : 0.0
            quickEditorHUD.animator().alphaValue = showQuickEditor ? 1.0 : 0.0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.boardController.isReadingMode {
                    for v in primaryHUDs { v.isHidden = true }
                    self.layersPanelHUD.isHidden = true
                    self.backpackPanelHUD.isHidden = true
                    self.commandPaletteHUD.isHidden = true
                    self.selectionInspectorHUD.isHidden = true
                    self.quickEditorHUD.isHidden = true
                } else {
                    self.layersPanelHUD.isHidden = !self.boardController.isLayersPanelOpen
                    self.backpackPanelHUD.isHidden = !self.boardController.isBackpackOpen || self.boardController.isQuickEditorOpen
                    self.commandPaletteHUD.isHidden = !self.boardController.isCommandPaletteOpen
                    self.selectionInspectorHUD.isHidden = !self.boardController.shouldShowContextualBar || self.boardController.isQuickEditorOpen
                    self.quickEditorHUD.isHidden = !self.boardController.isQuickEditorOpen
                }
            }
        })
    }

    public func window(
        _ window: NSWindow,
        willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions
    ) -> NSApplication.PresentationOptions {
        [.fullScreen, .autoHideMenuBar, .autoHideToolbar]
    }

    public func windowDidEnterFullScreen(_ notification: Notification) {
        boardController.isFullScreenSpace = true
        window?.standardWindowButton(.closeButton)?.isHidden = true
        window?.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window?.standardWindowButton(.zoomButton)?.isHidden = true
        window?.contentView?.needsLayout = true
        window?.contentView?.layoutSubtreeIfNeeded()
        canvasView.updateTrackingAreas()
        canvasView.needsDisplay = true
    }

    public func windowDidExitFullScreen(_ notification: Notification) {
        boardController.isFullScreenSpace = false
        window?.standardWindowButton(.closeButton)?.isHidden = false
        window?.standardWindowButton(.miniaturizeButton)?.isHidden = false
        window?.standardWindowButton(.zoomButton)?.isHidden = false
        applyWindowAppearance()
        window?.contentView?.needsLayout = true
        window?.contentView?.layoutSubtreeIfNeeded()
        canvasView.updateTrackingAreas()
        canvasView.needsDisplay = true
    }

    public func windowDidResize(_ notification: Notification) {
        canvasView.updateTrackingAreas()
    }

    public func windowDidResignKey(_ notification: Notification) {
        canvasView.stopAllHoverPlayback()
    }

    public func windowWillClose(_ notification: Notification) {
        canvasView.stopAllHoverPlayback()
        boardController.flushPendingSave()
    }
}
