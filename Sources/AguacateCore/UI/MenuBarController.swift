import AppKit

/// Subtle native macOS menu bar shortcut to jump straight to your Aguacate Space,
/// switch projects, toggle PureRef floating mode, or copy the MCP config.
@MainActor
public final class AguacateMenuBarController: NSObject, NSMenuDelegate {
    private unowned let controller: BoardController
    private var statusItem: NSStatusItem?

    public init(controller: BoardController) {
        self.controller = controller
        super.init()
    }

    public func install() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "com.infinition.Aguacate.statusItem"
        if let button = item.button {
            let img = makeStatusIcon()
            img?.isTemplate = true
            button.image = img
            button.target = self
            button.action = #selector(handleClick)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = L10n.shared.t("app.tooltip")
        }
        self.statusItem = item
    }

    private func makeStatusIcon() -> NSImage? {
        if let url = locateMenuBarIcon(), let svg = NSImage(contentsOf: url) {
            svg.size = NSSize(width: 18, height: 18)
            return svg
        }
        let cfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        return NSImage(systemSymbolName: "square.on.square.dashed", accessibilityDescription: "Aguacate")?
            .withSymbolConfiguration(cfg)
    }

    private func locateMenuBarIcon() -> URL? {
        var candidates: [URL] = []
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("aguacate-menubar.svg"))
            candidates.append(resURL.appendingPathComponent("Resources/aguacate-menubar.svg"))
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("Resources/aguacate-menubar.svg"))
        let sourceFallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/aguacate-menubar.svg")
        candidates.append(sourceFallback)
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    public func uninstall() {
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
        }
        statusItem = nil
    }

    @objc private func handleClick() {
        let event = NSApp.currentEvent
        let isSecondary = event?.type == .rightMouseUp
            || event?.modifierFlags.contains(.control) == true
            || event?.modifierFlags.contains(.option) == true

        if isSecondary {
            showMenu()
        } else {
            controller.disableClickThroughIfNeeded()
            controller.onRequestFocusWindow?()
        }
    }

    private func showMenu() {
        guard let item = statusItem, let button = item.button else { return }
        let l10n = L10n.shared
        let menu = NSMenu()
        menu.delegate = self

        if controller.isClickThrough {
            let ctDisable = NSMenuItem(title: l10n.t("pureref.disable_clickthrough"), action: #selector(menuDisableClickThrough), keyEquivalent: "")
            ctDisable.target = self
            menu.addItem(ctDisable)
            menu.addItem(.separator())
        }

        let openItem = NSMenuItem(title: l10n.t("menu.open_space"), action: #selector(menuOpen), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let backpackItem = NSMenuItem(
            title: "\(l10n.t("backpack.title")) (\(controller.backpackAssets.count))",
            action: #selector(menuOpenBackpack),
            keyEquivalent: ""
        )
        backpackItem.target = self
        menu.addItem(backpackItem)

        let fsItem = NSMenuItem(title: l10n.t("hud.fullscreen_space"), action: #selector(menuFullScreen), keyEquivalent: "")
        fsItem.target = self
        menu.addItem(fsItem)

        let pureRefItem = NSMenuItem(title: l10n.t("hud.pureref_mode"), action: #selector(menuPureRef), keyEquivalent: "")
        pureRefItem.target = self
        pureRefItem.state = controller.preferences.isFloatingPureRefMode ? .on : .off
        menu.addItem(pureRefItem)

        let clickThroughItem = NSMenuItem(title: l10n.t("pureref.clickthrough"), action: #selector(menuToggleClickThrough), keyEquivalent: "")
        clickThroughItem.target = self
        clickThroughItem.state = controller.isClickThrough ? .on : .off
        menu.addItem(clickThroughItem)

        menu.addItem(.separator())

        let projectsMenu = NSMenu()
        for p in controller.projects {
            let pi = NSMenuItem(title: p.name, action: #selector(menuSwitchProject(_:)), keyEquivalent: "")
            pi.target = self
            pi.representedObject = p.id
            pi.state = (p.id == controller.project.id) ? .on : .off
            projectsMenu.addItem(pi)
        }
        let projectsRoot = NSMenuItem(title: l10n.t("project.title"), action: nil, keyEquivalent: "")
        projectsRoot.submenu = projectsMenu
        menu.addItem(projectsRoot)

        let mcpItem = NSMenuItem(title: l10n.t("mcp.copy_button"), action: #selector(menuCopyMCP), keyEquivalent: "")
        mcpItem.target = self
        menu.addItem(mcpItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: l10n.t("app.quit"), action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        button.performClick(nil)
        item.menu = nil
    }

    public func menuDidClose(_ menu: NSMenu) {
        statusItem?.menu = nil
    }

    @objc private func menuOpen() {
        controller.disableClickThroughIfNeeded()
        controller.onRequestFocusWindow?()
    }
    @objc private func menuOpenBackpack() {
        controller.disableClickThroughIfNeeded()
        controller.isBackpackOpen = true
        controller.onHUDVisibilityChanged?()
        controller.onRequestFocusWindow?()
    }
    @objc private func menuDisableClickThrough() {
        controller.disableClickThroughIfNeeded()
        controller.onRequestFocusWindow?()
    }
    @objc private func menuToggleClickThrough() { controller.toggleClickThrough() }
    @objc private func menuFullScreen() {
        controller.onRequestFocusWindow?()
        controller.onToggleFullScreenRequested?()
    }
    @objc private func menuPureRef() { controller.toggleFloatingPureRefMode() }
    @objc private func menuSwitchProject(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String {
            controller.switchProject(id: id)
            controller.onRequestFocusWindow?()
        }
    }
    @objc private func menuCopyMCP() { controller.copyMCPConfigToClipboard() }
    @objc private func menuQuit() { NSApp.terminate(nil) }
}
