import AppKit
import Combine
import SwiftUI

/// NSHostingView subclass that strictly refuses hit-testing whenever hidden, faded out,
/// or logically closed, preventing invisible SwiftUI frames from intercepting canvas clicks.
private final class HUDHostingView<Content: View>: NSHostingView<Content> {
    var isHitTestingEnabled: Bool = true

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isHitTestingEnabled, !isHidden, alphaValue > 0.05 else {
            return nil
        }
        guard frame.width > 1, frame.height > 1 else {
            return nil
        }
        return super.hitTest(point)
    }
}

/// Container view that routes hits only to actively visible, hit-test-enabled HUD pills/panels
/// and guarantees every other pixel on the window reaches `canvasView`.
private final class CanvasContainerView: NSView {
    weak var canvasView: InfiniteCanvasView?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPt = convert(point, from: superview)
        guard bounds.contains(localPt) else { return nil }

        // Walk HUD overlays top-to-bottom; skip canvasView here and fall back to it last.
        for subview in subviews.reversed() where subview !== canvasView {
            guard !subview.isHidden, subview.alphaValue > 0.05, subview.frame.width > 1, subview.frame.height > 1 else {
                continue
            }
            if subview.frame.contains(localPt), let hit = subview.hitTest(localPt) {
                return hit
            }
        }
        if let canvas = canvasView {
            return canvas.hitTest(localPt) ?? canvas
        }
        return super.hitTest(point)
    }
}

/// Custom transparent-capable window supporting both native macOS Full-Screen Spaces
/// and borderless always-on-top PureRef floating mode.
/// Mounts each floating HUD pill in its own compact HUDHostingView so 100% of both the
/// canvas and the HUD buttons receive native clicks with zero hitTest interference.
@MainActor
public final class AguacateWindowController: NSWindowController, NSWindowDelegate {
    public let boardController: BoardController
    public let canvasView: InfiniteCanvasView

    private let topLeftHUD: HUDHostingView<TopLeftProjectHUD>
    private let topRightHUD: HUDHostingView<TopRightModeHUD>
    private let bottomDockHUD: HUDHostingView<BottomToolDockHUD>
    private let selectionInspectorHUD: HUDHostingView<SelectionInspectorHUD>
    private let bottomZoomHUD: HUDHostingView<BottomZoomHUD>
    private let layersPanelHUD: HUDHostingView<LayersPanelHUD>
    private let backpackPanelHUD: HUDHostingView<BackpackPanelHUD>
    private let commandPaletteHUD: HUDHostingView<CommandPaletteHUD>
    private let quickEditorHUD: HUDHostingView<QuickEditorHUD>
    private var cancellables: Set<AnyCancellable> = []
    private var ghostSweepWorkItem: DispatchWorkItem?
    private var isTransitioningFullScreen: Bool = false
    private var hasRestoredInitialPresentation: Bool = false
    private var lastNonFullScreenFrame: NSRect = .zero

    public init(boardController: BoardController) {
        self.boardController = boardController
        self.canvasView = InfiniteCanvasView(controller: boardController)

        self.topLeftHUD = HUDHostingView(rootView: TopLeftProjectHUD(controller: boardController))
        self.topRightHUD = HUDHostingView(rootView: TopRightModeHUD(controller: boardController))
        self.bottomDockHUD = HUDHostingView(rootView: BottomToolDockHUD(controller: boardController))
        self.selectionInspectorHUD = HUDHostingView(rootView: SelectionInspectorHUD(controller: boardController))
        self.layersPanelHUD = HUDHostingView(rootView: LayersPanelHUD(controller: boardController))
        self.backpackPanelHUD = HUDHostingView(rootView: BackpackPanelHUD(controller: boardController))
        self.commandPaletteHUD = HUDHostingView(rootView: CommandPaletteHUD(controller: boardController))
        self.quickEditorHUD = HUDHostingView(rootView: QuickEditorHUD(controller: boardController))

        let canvas = self.canvasView
        self.bottomZoomHUD = HUDHostingView(
            rootView: BottomZoomHUD(
                controller: boardController,
                onZoomIn: { [weak canvas] in canvas?.zoomBy(factor: 1.2) },
                onZoomOut: { [weak canvas] in canvas?.zoomBy(factor: 1.0 / 1.2) },
                onResetZoom: { [weak canvas] in canvas?.resetZoomTo100() },
                onFitAll: { [weak canvas] in canvas?.fitAllContent() }
            )
        )

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1280, height: 820)
        let defaultRect = NSRect(
            x: screenFrame.minX + 60,
            y: screenFrame.minY + 40,
            width: min(1360, screenFrame.width - 120),
            height: min(860, screenFrame.height - 80)
        )
        let initialRect: NSRect
        if let saved = boardController.preferences.lastWindowState {
            let visibleScreens = NSScreen.screens.map(\.visibleFrame)
            initialRect = saved.resolvedRect(forVisibleScreens: visibleScreens, primaryVisibleFrame: screenFrame)
        } else {
            initialRect = defaultRect
        }

        let win = NSWindow(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // setFrame ensures exact screen coordinates (origin + frame size including titlebar) match last close
        win.setFrame(initialRect, display: false)
        win.title = "Aguacate"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.titlebarSeparatorStyle = .none
        win.isOpaque = false
        win.backgroundColor = NSColor(calibratedWhite: 0, alpha: 0.004)
        win.collectionBehavior = [.fullScreenPrimary, .managed]
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 560, height: 400)

        super.init(window: win)
        self.lastNonFullScreenFrame = initialRect
        win.delegate = self

        let container = CanvasContainerView(frame: win.contentLayoutRect)
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        container.canvasView = canvasView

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
        layersPanelHUD.isHitTestingEnabled = false
        backpackPanelHUD.isHidden = true
        backpackPanelHUD.isHitTestingEnabled = false
        commandPaletteHUD.isHidden = true
        commandPaletteHUD.isHitTestingEnabled = false
        selectionInspectorHUD.isHidden = true
        selectionInspectorHUD.isHitTestingEnabled = false
        quickEditorHUD.isHidden = true
        quickEditorHUD.isHitTestingEnabled = false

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

        Publishers.CombineLatest4(
            boardController.$selectedItemIDs,
            boardController.$selectedConnectionIDs,
            boardController.$selectedStrokeIDs,
            boardController.$activeTool
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _, _ in
            self?.applyHUDVisibility()
        }
        .store(in: &cancellables)

        Publishers.CombineLatest4(
            boardController.$editingTargetItemID,
            boardController.$editingTargetConnectionID,
            boardController.$isLayersPanelOpen,
            boardController.$isBackpackOpen
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _, _ in
            self?.applyHUDVisibility()
        }
        .store(in: &cancellables)

        Publishers.CombineLatest3(
            boardController.$isCommandPaletteOpen,
            boardController.$isReadingMode,
            boardController.$editingTargetStrokeID
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _ in
            self?.applyHUDVisibility()
        }
        .store(in: &cancellables)

        boardController.onWindowStyleChanged = { [weak self] in
            self?.applyWindowAppearance()
        }
        boardController.onHUDVisibilityChanged = { [weak self] in
            self?.applyHUDVisibility()
        }
        boardController.onCanvasClicked = { [weak self] in
            self?.sweepGhostChildWindows()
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
        restoreInitialPresentationIfNeeded()
    }

    private func restoreInitialPresentationIfNeeded() {
        guard !hasRestoredInitialPresentation else { return }
        hasRestoredInitialPresentation = true
        guard let saved = boardController.preferences.lastWindowState, let win = window else { return }
        if saved.isFullScreen && !win.styleMask.contains(.fullScreen) {
            DispatchQueue.main.async { [weak win] in
                guard let win, !win.styleMask.contains(.fullScreen) else { return }
                win.toggleFullScreen(nil)
            }
        }
    }

    public func persistCurrentWindowState(immediate: Bool = false) {
        guard let win = window else { return }
        let inFullScreen = win.styleMask.contains(.fullScreen) || boardController.isFullScreenSpace
        if !inFullScreen && !isTransitioningFullScreen && win.frame.width >= 560 && win.frame.height >= 400 {
            lastNonFullScreenFrame = win.frame
        }
        let frameToSave = lastNonFullScreenFrame.width >= 560 ? lastNonFullScreenFrame : win.frame
        let state = WindowGeometryState(
            x: Double(frameToSave.origin.x),
            y: Double(frameToSave.origin.y),
            width: Double(frameToSave.size.width),
            height: Double(frameToSave.size.height),
            isFullScreen: inFullScreen,
            isZoomed: !inFullScreen && win.isZoomed
        )
        boardController.updateWindowState(state, immediate: immediate)
    }

    /// Removes any invisible or lingering SwiftUI `_NSPopoverWindow` child windows that macOS
    /// can occasionally leave behind after dismissing popovers over transparent/full-screen windows.
    public func sweepGhostChildWindows(scheduleFollowUp: Bool = true) {
        guard let win = window else { return }
        if let children = win.childWindows {
            for child in children {
                if !child.isVisible || child.alphaValue < 0.05 {
                    win.removeChildWindow(child)
                    child.orderOut(nil)
                }
            }
        }
        if !win.isOpaque {
            win.invalidateShadow()
        }
        if scheduleFollowUp {
            ghostSweepWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    self?.sweepGhostChildWindows(scheduleFollowUp: false)
                }
            }
            ghostSweepWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        }
    }

    public func applyWindowAppearance() {
        guard let win = window else { return }
        let pinMode = boardController.preferences.windowPinMode
        let isPureRef = (pinMode == .alwaysOnTop) || boardController.preferences.isFloatingPureRefMode
        let wantsTransparent = boardController.project.backgroundOpacity < 0.99 || boardController.project.backgroundMode == .transparent

        // In native Full-Screen Spaces there is nothing behind the window anyway, so keep the
        // window fully opaque to prevent WindowServer alpha hit-test masking dead zones.
        let useTransparentWindow = wantsTransparent && !boardController.isFullScreenSpace

        win.isOpaque = !useTransparentWindow
        if useTransparentWindow {
            // Avoid exact `.clear` when interactive so AppKit/SkyLight does not punch per-pixel
            // click-through holes across transparent canvas areas and dismissed popovers.
            win.backgroundColor = boardController.isClickThrough
                ? .clear
                : NSColor(calibratedWhite: 0, alpha: 0.004)
        } else {
            let solidColor = (boardController.project.backgroundMode == .transparent)
                ? NSColor.black
                : AguacatePalette.nsColor(fromHex: boardController.project.backgroundColorHex)
            win.backgroundColor = solidColor
        }

        win.hasShadow = !useTransparentWindow || !isPureRef
        win.alphaValue = CGFloat(boardController.preferences.masterWindowOpacity)
        win.isMovable = !boardController.preferences.isWindowLocked && !boardController.isFullScreenSpace
        win.ignoresMouseEvents = boardController.isClickThrough

        switch pinMode {
        case .alwaysOnTop:
            win.level = .floating
        case .alwaysOnBottom:
            win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        case .normal:
            win.level = isPureRef ? .floating : .normal
        }

        win.invalidateShadow()
        canvasView.needsDisplay = true
    }

    public func applyHUDVisibility() {
        let reading = boardController.isReadingMode
        let navFading = boardController.isNavigatingCanvas
        let showLayers = !reading && boardController.isLayersPanelOpen
        let showQuickEditor = !reading && boardController.isQuickEditorOpen
        let showBackpack = !reading && boardController.isBackpackOpen && !showQuickEditor
        let showPalette = !reading && boardController.isCommandPaletteOpen
        let showInspector = !reading && boardController.shouldShowContextualBar && !showQuickEditor
        let targetAlpha: CGFloat = reading ? 0.0 : (navFading ? 0.14 : 1.0)

        // Synchronously disable hit-testing and hide closed modal/drawer panels immediately
        // so no invisible or fading NSHostingView frame can ever block clicks on the canvas.
        let primaryHUDs: [(NSView, (Bool) -> Void)] = [
            (topLeftHUD, { [weak self] in self?.topLeftHUD.isHitTestingEnabled = $0 }),
            (topRightHUD, { [weak self] in self?.topRightHUD.isHitTestingEnabled = $0 }),
            (bottomDockHUD, { [weak self] in self?.bottomDockHUD.isHitTestingEnabled = $0 }),
            (bottomZoomHUD, { [weak self] in self?.bottomZoomHUD.isHitTestingEnabled = $0 })
        ]

        for (v, setHit) in primaryHUDs {
            setHit(!reading)
            v.isHidden = reading
        }

        layersPanelHUD.isHitTestingEnabled = showLayers
        layersPanelHUD.isHidden = !showLayers
        layersPanelHUD.alphaValue = showLayers ? targetAlpha : 0.0

        backpackPanelHUD.isHitTestingEnabled = showBackpack
        backpackPanelHUD.isHidden = !showBackpack
        backpackPanelHUD.alphaValue = showBackpack ? targetAlpha : 0.0

        commandPaletteHUD.isHitTestingEnabled = showPalette
        commandPaletteHUD.isHidden = !showPalette
        commandPaletteHUD.alphaValue = showPalette ? 1.0 : 0.0

        quickEditorHUD.isHitTestingEnabled = showQuickEditor
        quickEditorHUD.isHidden = !showQuickEditor
        quickEditorHUD.alphaValue = showQuickEditor ? 1.0 : 0.0

        selectionInspectorHUD.isHitTestingEnabled = showInspector
        selectionInspectorHUD.isHidden = !showInspector
        selectionInspectorHUD.alphaValue = showInspector ? targetAlpha : 0.0

        if !reading {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = navFading ? 0.14 : 0.20
                topLeftHUD.animator().alphaValue = targetAlpha
                topRightHUD.animator().alphaValue = targetAlpha
                bottomDockHUD.animator().alphaValue = targetAlpha
                bottomZoomHUD.animator().alphaValue = targetAlpha
            }
        }

        sweepGhostChildWindows()
    }

    public func window(
        _ window: NSWindow,
        willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions
    ) -> NSApplication.PresentationOptions {
        [.fullScreen, .autoHideMenuBar, .autoHideToolbar]
    }

    public func windowWillEnterFullScreen(_ notification: Notification) {
        if let win = window, !win.styleMask.contains(.fullScreen) {
            lastNonFullScreenFrame = win.frame
        }
        isTransitioningFullScreen = true
    }

    public func windowDidEnterFullScreen(_ notification: Notification) {
        isTransitioningFullScreen = false
        boardController.isFullScreenSpace = true
        window?.standardWindowButton(.closeButton)?.isHidden = true
        window?.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window?.standardWindowButton(.zoomButton)?.isHidden = true
        applyWindowAppearance()
        sweepGhostChildWindows()
        window?.contentView?.needsLayout = true
        window?.contentView?.layoutSubtreeIfNeeded()
        canvasView.updateTrackingAreas()
        canvasView.needsDisplay = true
        persistCurrentWindowState(immediate: true)
    }

    public func windowWillExitFullScreen(_ notification: Notification) {
        isTransitioningFullScreen = true
    }

    public func windowDidExitFullScreen(_ notification: Notification) {
        isTransitioningFullScreen = false
        boardController.isFullScreenSpace = false
        window?.standardWindowButton(.closeButton)?.isHidden = false
        window?.standardWindowButton(.miniaturizeButton)?.isHidden = false
        window?.standardWindowButton(.zoomButton)?.isHidden = false
        applyWindowAppearance()
        sweepGhostChildWindows()
        window?.contentView?.needsLayout = true
        window?.contentView?.layoutSubtreeIfNeeded()
        canvasView.updateTrackingAreas()
        canvasView.needsDisplay = true
        persistCurrentWindowState(immediate: true)
    }

    public func windowDidMove(_ notification: Notification) {
        persistCurrentWindowState(immediate: false)
    }

    public func windowDidResize(_ notification: Notification) {
        canvasView.updateTrackingAreas()
        sweepGhostChildWindows()
        persistCurrentWindowState(immediate: false)
    }

    public func windowDidResignKey(_ notification: Notification) {
        canvasView.stopAllHoverPlayback()
    }

    public func windowWillClose(_ notification: Notification) {
        persistCurrentWindowState(immediate: true)
        canvasView.stopAllHoverPlayback()
        boardController.flushPendingSave()
    }
}
