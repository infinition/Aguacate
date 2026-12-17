import AppKit
import SwiftUI
import Foundation
import AguacateCore

// Headless MCP mode (`Aguacate --mcp`): speaks JSON-RPC 2.0 on stdio without touching AppKit GUI.
if CommandLine.arguments.contains("--mcp") {
    let server = AguacateMCPServer()
    server.runStdioLoop()
    exit(0)
}

@MainActor
final class AguacateAppDelegate: NSObject, NSApplicationDelegate {
    private var windowController: AguacateWindowController?
    private var menuBarController: AguacateMenuBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let idx = CommandLine.arguments.firstIndex(of: "--render-screenshots"),
           idx + 1 < CommandLine.arguments.count {
            let outDir = URL(fileURLWithPath: CommandLine.arguments[idx + 1], isDirectory: true)
            renderScreenshots(to: outDir)
            NSApp.terminate(nil)
            return
        }

        if let bundleID = Bundle.main.bundleIdentifier {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            if running.count > 1 {
                running.first(where: { $0.processIdentifier != getpid() })?.activate(options: [.activateAllWindows])
                NSApp.terminate(nil)
                return
            }
        }

        installMainMenu()

        let controller = BoardController.shared
        let wc = AguacateWindowController(boardController: controller)
        self.windowController = wc

        let mb = AguacateMenuBarController(controller: controller)
        mb.install()
        self.menuBarController = mb

        NSApp.servicesProvider = self
        NSUpdateDynamicServices()

        wc.showAndFocus()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        BoardController.shared.disableClickThroughIfNeeded()
        BoardController.shared.handleIncomingURLs(urls)
        windowController?.showAndFocus()
    }

    /// macOS Services receiver (Safari, Finder, Preview, Mail, Notes -> Services -> Send to Aguacate Backpack).
    @objc func sendToAguacateBackpack(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        let controller = BoardController.shared
        if let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            controller.addFilesToBackpack(urls)
        } else if let img = NSImage(pasteboard: pboard), img.size.width > 1 {
            controller.addImageToBackpack(img, title: "Shared Media")
        } else if let urls = pboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], let first = urls.first {
            controller.addURLToBackpack(first.absoluteString)
        } else if let str = pboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
            if str.lowercased().hasPrefix("http://") || str.lowercased().hasPrefix("https://") {
                controller.addURLToBackpack(str)
            } else {
                controller.addTextToBackpack(str)
            }
        }
        controller.isBackpackOpen = true
        controller.onHUDVisibilityChanged?()
    }

    func applicationWillTerminate(_ notification: Notification) {
        windowController?.persistCurrentWindowState(immediate: true)
        BoardController.shared.flushPendingSave()
        menuBarController?.uninstall()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        BoardController.shared.disableClickThroughIfNeeded()
        windowController?.showAndFocus()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Aguacate")
        appMenu.addItem(withTitle: L10n.shared.t("app.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: L10n.shared.t("action.undo"), action: #selector(InfiniteCanvasView.undo(_:)), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: L10n.shared.t("action.redo"), action: #selector(InfiniteCanvasView.redo(_:)), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        let fsItem = NSMenuItem(title: L10n.shared.t("hud.fullscreen_space"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fsItem.keyEquivalentModifierMask = [.command, .control]
        viewMenu.addItem(fsItem)
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        NSApp.mainMenu = mainMenu
    }

    private func renderScreenshots(to outDir: URL) {
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        L10n.shared.setLanguage(.en)

        let demo = BoardController.makeDemoController()
        let width: CGFloat = 1120
        let height: CGFloat = 680

        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        container.wantsLayer = true

        let canvas = InfiniteCanvasView(controller: demo)
        canvas.frame = container.bounds
        container.addSubview(canvas)

        let hud = BoardHUDView(
            controller: demo,
            onZoomIn: {},
            onZoomOut: {},
            onResetZoom: {},
            onFitAll: {}
        )
        .frame(width: width, height: height)
        .environment(\.colorScheme, .dark)

        let hosting = NSHostingView(rootView: hud)
        hosting.frame = container.bounds
        container.addSubview(hosting)

        let win = NSWindow(
            contentRect: NSRect(x: -2400, y: -2400, width: width, height: height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.appearance = NSAppearance(named: .darkAqua)
        win.backgroundColor = NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.13, alpha: 1.0)
        win.contentView = container
        win.orderFront(nil)

        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        container.layoutSubtreeIfNeeded()
        canvas.needsDisplay = true
        container.displayIfNeeded()

        let scale: CGFloat = 2.0
        let pw = Int(width * scale)
        let ph = Int(height * scale)
        if let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pw,
            pixelsHigh: ph,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) {
            rep.size = NSSize(width: width, height: height)
            container.cacheDisplay(in: container.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: outDir.appendingPathComponent("aguacate_board.png"))
            }
        }
        win.orderOut(nil)
        win.close()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AguacateAppDelegate()
app.delegate = delegate
app.run()
