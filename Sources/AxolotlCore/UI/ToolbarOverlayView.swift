import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Top-Left Project & Appearance Pill

public struct TopLeftProjectHUD: View {
    @ObservedObject var controller: BoardController
    @ObservedObject var l10n: L10n = .shared

    @State private var showProjectSheet = false
    @State private var showAppearanceSheet = false
    @State private var newProjectName = ""
    @State private var renamingProjectID: String?
    @State private var renameDraft = ""
    @State private var pendingDeleteProjectID: String?

    public init(controller: BoardController) {
        self.controller = controller
    }

    public var body: some View {
        HStack(spacing: 6) {
            Button {
                showProjectSheet.toggle()
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color(nsColor: AxolotlPalette.nsColor(fromHex: "#F48FB1")))
                        .frame(width: 8, height: 8)
                    Text(controller.project.name)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showProjectSheet, arrowEdge: .bottom) {
                projectPickerPopover
            }

            Divider().frame(height: 16).opacity(0.35)

            Button {
                showAppearanceSheet.toggle()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("hud.appearance"))
            .popover(isPresented: $showAppearanceSheet, arrowEdge: .bottom) {
                appearancePopover
            }

            Button {
                controller.isLayersPanelOpen.toggle()
                controller.onHUDVisibilityChanged?()
            } label: {
                Image(systemName: "square.3.layers.3d")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(controller.isLayersPanelOpen ? Color.pink : Color.primary)
                    .frame(width: 26, height: 24)
                    .background(
                        controller.isLayersPanelOpen ? Color.pink.opacity(0.16) : Color.clear,
                        in: Capsule()
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("layers.tooltip"))

            Button {
                controller.reloadBackpack()
                controller.isBackpackOpen.toggle()
                controller.onHUDVisibilityChanged?()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: controller.backpackAssets.isEmpty ? "bag" : "bag.fill")
                        .font(.system(size: 11.5, weight: .medium))
                    if !controller.backpackAssets.isEmpty {
                        Text("\(controller.backpackAssets.count)")
                            .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                    }
                }
                .foregroundStyle(controller.isBackpackOpen || !controller.backpackAssets.isEmpty ? Color.pink : Color.primary)
                .padding(.horizontal, controller.backpackAssets.isEmpty ? 6 : 8)
                .frame(height: 24)
                .background(
                    controller.isBackpackOpen ? Color.pink.opacity(0.16) : Color.clear,
                    in: Capsule()
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(l10n.t("backpack.tooltip"))
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
    }

    private var projectPickerPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(l10n.t("project.title"))
                .font(.system(size: 12.5, weight: .semibold))

            HStack(spacing: 6) {
                TextField(l10n.t("project.new_placeholder"), text: $newProjectName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5))
                    .onSubmit { createProjectFromField() }
                Button(l10n.t("project.create")) {
                    createProjectFromField()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            Divider().opacity(0.3)

            ScrollView {
                VStack(spacing: 4) {
                    ForEach(controller.projects) { p in
                        let isActive = (p.id == controller.project.id)
                        if renamingProjectID == p.id {
                            HStack(spacing: 5) {
                                TextField(l10n.t("project.rename_placeholder"), text: $renameDraft)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11.5))
                                    .onSubmit { commitRename(projectID: p.id) }
                                Button {
                                    commitRename(projectID: p.id)
                                } label: {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(Color.green)
                                        .frame(width: 20, height: 20)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Button {
                                    renamingProjectID = nil
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 20, height: 20)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        } else if pendingDeleteProjectID == p.id {
                            HStack(spacing: 6) {
                                Text(l10n.t("project.confirm_delete"))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.red)
                                    .lineLimit(1)
                                Spacer()
                                Button(l10n.t("project.cancel")) {
                                    pendingDeleteProjectID = nil
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                Button(l10n.t("project.delete")) {
                                    controller.deleteProject(id: p.id)
                                    pendingDeleteProjectID = nil
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.red)
                                .controlSize(.mini)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                        } else {
                            HStack(spacing: 5) {
                                Button {
                                    controller.switchProject(id: p.id)
                                    renamingProjectID = nil
                                    pendingDeleteProjectID = nil
                                    showProjectSheet = false
                                } label: {
                                    HStack {
                                        Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 11))
                                            .foregroundStyle(isActive ? Color.pink : Color.secondary)
                                        Text(p.name)
                                            .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                                            .lineLimit(1)
                                        Spacer()
                                        Text("\(p.itemCount)")
                                            .font(.system(size: 10).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    pendingDeleteProjectID = nil
                                    renameDraft = p.name
                                    renamingProjectID = p.id
                                } label: {
                                    Image(systemName: "pencil")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 20, height: 20)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(l10n.t("project.rename"))

                                if controller.projects.count > 1 {
                                    Button {
                                        renamingProjectID = nil
                                        pendingDeleteProjectID = p.id
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 20, height: 20)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help(l10n.t("project.delete"))
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(isActive ? Color.primary.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            }
            .frame(maxHeight: 220)
        }
        .padding(12)
        .frame(width: 296)
    }

    private func commitRename(projectID: String) {
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            controller.renameProject(id: projectID, newName: trimmed)
        }
        renamingProjectID = nil
    }

    private func createProjectFromField() {
        let name = newProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        controller.createNewProject(name: name)
        newProjectName = ""
        showProjectSheet = false
    }

    private var appearancePopover: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(l10n.t("appearance.title"))
                .font(.system(size: 12.5, weight: .semibold))

            Picker("", selection: Binding(
                get: { controller.project.backgroundMode },
                set: { mode in
                    controller.updateProjectAppearance { p in
                        p.backgroundMode = mode
                        if mode == .transparent {
                            p.backgroundOpacity = 0.0
                        } else if p.backgroundOpacity < 0.1 {
                            p.backgroundOpacity = 0.92
                        }
                    }
                }
            )) {
                Text(l10n.t("appearance.mode_color")).tag(BackgroundMode.color)
                Text(l10n.t("appearance.mode_image")).tag(BackgroundMode.image)
                Text(l10n.t("appearance.mode_transparent")).tag(BackgroundMode.transparent)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if controller.project.backgroundMode == .color {
                HStack(spacing: 6) {
                    ForEach(["#141720", "#1E1F29", "#0E1A1F", "#1B1622", "#F4F5F7", "#EFECE6"], id: \.self) { hex in
                        Button {
                            controller.updateProjectAppearance { $0.backgroundColorHex = hex }
                        } label: {
                            Circle()
                                .fill(Color(nsColor: AxolotlPalette.nsColor(fromHex: hex)))
                                .frame(width: 20, height: 20)
                                .overlay(
                                    Circle().strokeBorder(
                                        controller.project.backgroundColorHex == hex ? Color.pink : Color.white.opacity(0.25),
                                        lineWidth: controller.project.backgroundColorHex == hex ? 2 : 1
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else if controller.project.backgroundMode == .image {
                Button(l10n.t("appearance.choose_wallpaper")) {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.image]
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url {
                        controller.setBackgroundWallpaper(from: url)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(l10n.t("appearance.opacity"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(round(controller.project.backgroundOpacity * 100)))%")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                }
                Slider(
                    value: Binding(
                        get: { controller.project.backgroundOpacity },
                        set: { val in
                            controller.updateProjectAppearance { p in
                                p.backgroundOpacity = val
                                if val > 0.02 && p.backgroundMode == .transparent {
                                    p.backgroundMode = .color
                                }
                            }
                        }
                    ),
                    in: 0.0...1.0
                )
            }

            HStack {
                Text(l10n.t("appearance.grid"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: Binding(
                    get: { controller.project.gridStyle },
                    set: { style in
                        controller.updateProjectAppearance { $0.gridStyle = style }
                    }
                )) {
                    Text(l10n.t("appearance.grid_dots")).tag(CanvasGridStyle.dots)
                    Text(l10n.t("appearance.grid_lines")).tag(CanvasGridStyle.lines)
                    Text(l10n.t("appearance.grid_none")).tag(CanvasGridStyle.none)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 170)
            }

            Divider().opacity(0.3)

            // PureRef Window & Smart Drop Controls
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(l10n.t("pureref.window_opacity"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(round(controller.preferences.masterWindowOpacity * 100)))%")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                }
                Slider(
                    value: Binding(
                        get: { controller.preferences.masterWindowOpacity },
                        set: { controller.setMasterWindowOpacity($0) }
                    ),
                    in: 0.2...1.0
                )

                HStack {
                    Text(l10n.t("pureref.pin_mode"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { controller.preferences.windowPinMode },
                        set: { controller.setWindowPinMode($0) }
                    )) {
                        Text(l10n.t("pureref.pin_normal")).tag(WindowPinMode.normal)
                        Text(l10n.t("pureref.pin_top")).tag(WindowPinMode.alwaysOnTop)
                        Text(l10n.t("pureref.pin_bottom")).tag(WindowPinMode.alwaysOnBottom)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 175)
                }

                Toggle(l10n.t("pureref.dynamic_relayout"), isOn: Binding(
                    get: { controller.preferences.dynamicRelayoutOnDrop },
                    set: { _ in controller.toggleDynamicRelayoutOnDrop() }
                ))
                .font(.system(size: 11))
                .toggleStyle(.switch)
                .controlSize(.mini)

                Toggle(l10n.t("ctx.grayscale_canvas"), isOn: Binding(
                    get: { controller.project.isGrayscaleCanvas },
                    set: { _ in controller.toggleCanvasGrayscale() }
                ))
                .font(.system(size: 11))
                .toggleStyle(.switch)
                .controlSize(.mini)

                Toggle(l10n.t("pureref.lock_window"), isOn: Binding(
                    get: { controller.preferences.isWindowLocked },
                    set: { _ in controller.toggleWindowLocked() }
                ))
                .font(.system(size: 11))
                .toggleStyle(.switch)
                .controlSize(.mini)

                Toggle(l10n.t("pureref.clickthrough"), isOn: Binding(
                    get: { controller.isClickThrough },
                    set: { _ in controller.toggleClickThrough() }
                ))
                .font(.system(size: 11))
                .toggleStyle(.switch)
                .controlSize(.mini)
            }

            Divider().opacity(0.3)

            HStack {
                Text(l10n.t("settings.language"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: Binding(
                    get: { controller.preferences.language },
                    set: { controller.updateLanguage($0) }
                )) {
                    Text(l10n.t("settings.language.system")).tag(AppLanguage.system)
                    Text(l10n.t("settings.language.en")).tag(AppLanguage.en)
                    Text(l10n.t("settings.language.fr")).tag(AppLanguage.fr)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 105)
            }
        }
        .padding(12)
        .frame(width: 296)
    }
}

// MARK: - Top-Right Mode, Fullscreen & MCP Pill

public struct TopRightModeHUD: View {
    @ObservedObject var controller: BoardController
    @ObservedObject var l10n: L10n = .shared

    @State private var showMCPPopover = false
    @State private var showPluginsPopover = false

    public init(controller: BoardController) {
        self.controller = controller
    }

    public var body: some View {
        HStack(spacing: 8) {
            if let msg = controller.statusMessage {
                Text(msg)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
            }

            HStack(spacing: 4) {
                Button {
                    controller.toggleFloatingPureRefMode()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: controller.preferences.isFloatingPureRefMode ? "pin.fill" : "pin")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(l10n.t("hud.pureref_mode"))
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(controller.preferences.isFloatingPureRefMode ? Color.pink : Color.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(
                        controller.preferences.isFloatingPureRefMode ? Color.pink.opacity(0.16) : Color.clear,
                        in: Capsule()
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(l10n.t("hud.pureref_tooltip"))

                Button {
                    controller.toggleReadingMode()
                } label: {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(l10n.t("hud.reading_mode"))

                Button {
                    controller.onToggleFullScreenRequested?()
                } label: {
                    Image(systemName: controller.isFullScreenSpace ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(l10n.t("hud.fullscreen_space"))

                Divider().frame(height: 16).opacity(0.35)

                Button {
                    controller.reloadPlugins()
                    showPluginsPopover.toggle()
                } label: {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(l10n.t("plugins.tooltip"))
                .popover(isPresented: $showPluginsPopover, arrowEdge: .bottom) {
                    pluginsPopover
                }

                Button {
                    showMCPPopover.toggle()
                } label: {
                    Text("MCP")
                        .font(.system(size: 10, weight: .bold).monospaced())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(l10n.t("hud.mcp_tooltip"))
                .popover(isPresented: $showMCPPopover, arrowEdge: .bottom) {
                    mcpPopover
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
        }
    }

    private var mcpPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(l10n.t("mcp.title"))
                .font(.system(size: 12.5, weight: .semibold))
            Text(l10n.t("mcp.subtitle"))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(controller.mcpConfigSnippet())
                .font(.system(size: 10, design: .monospaced))
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 7))

            Button(l10n.t("mcp.copy_button")) {
                controller.copyMCPConfigToClipboard()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .frame(maxWidth: .infinity)
        }
        .padding(12)
        .frame(width: 320)
    }

    private var pluginsPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(l10n.t("plugins.title"))
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Button {
                    controller.reloadPlugins()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
            }

            Text(l10n.t("plugins.subtitle"))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if controller.plugins.isEmpty {
                Text(l10n.t("plugins.empty"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(controller.plugins) { plugin in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(plugin.manifest.name)
                                        .font(.system(size: 11.5, weight: .semibold))
                                    Spacer()
                                    Text("v\(plugin.manifest.version)")
                                        .font(.system(size: 9.5).monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                if !plugin.manifest.description.isEmpty {
                                    Text(plugin.manifest.description)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                                ForEach(plugin.manifest.commands) { cmd in
                                    Button {
                                        controller.runPluginCommand(pluginID: plugin.id, commandID: cmd.id)
                                        showPluginsPopover = false
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: "play.fill")
                                                .font(.system(size: 8.5))
                                                .foregroundStyle(Color.pink)
                                            Text(cmd.title)
                                                .font(.system(size: 11))
                                            Spacer()
                                        }
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 4)
                                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                .frame(maxHeight: 200)
            }

            Divider().opacity(0.3)

            HStack(spacing: 8) {
                Button(l10n.t("plugins.create_sample")) {
                    controller.installStarterPlugin()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(l10n.t("plugins.open_folder")) {
                    controller.openPluginsFolder()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 310)
    }
}

// MARK: - Floating Layers & Dynamic Groups Panel (Collapsed by Default)

public struct LayersPanelHUD: View {
    @ObservedObject var controller: BoardController
    @ObservedObject var l10n: L10n = .shared

    public init(controller: BoardController) {
        self.controller = controller
    }

    public var body: some View {
        let sortedItems = controller.project.items.sorted { $0.zIndex > $1.zIndex }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(l10n.t("layers.title"))
                    .font(.system(size: 12, weight: .semibold))
                Text("\(sortedItems.count)")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if controller.selectedItemIDs.count >= 2 {
                    Button {
                        controller.groupSelection()
                    } label: {
                        Image(systemName: "rectangle.3.group")
                            .font(.system(size: 11))
                            .frame(width: 22, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(l10n.t("ctx.group"))
                }
                if controller.project.items.contains(where: { controller.selectedItemIDs.contains($0.id) && $0.groupID != nil }) {
                    Button {
                        controller.ungroupSelection()
                    } label: {
                        Image(systemName: "rectangle.3.group.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.pink)
                            .frame(width: 22, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(l10n.t("ctx.ungroup"))
                }
                Button {
                    controller.isLayersPanelOpen = false
                    controller.onHUDVisibilityChanged?()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Divider().opacity(0.25)

            if sortedItems.isEmpty {
                Text(l10n.t("layers.empty"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(spacing: 3) {
                        ForEach(sortedItems) { item in
                            layerRow(item)
                        }
                    }
                }
                .frame(maxHeight: 340)
            }
        }
        .padding(10)
        .frame(width: 248)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.85))
        .shadow(color: Color.black.opacity(0.28), radius: 12, y: 4)
    }

    private func layerRow(_ item: BoardItem) -> some View {
        let isSelected = controller.selectedItemIDs.contains(item.id)
        let grid = item.gridMetadata(cellSize: controller.project.gridCellSize)
        return HStack(spacing: 5) {
            Button {
                controller.selectedItemIDs = controller.expandedGroupIDs(for: item.id)
                controller.selectedConnectionIDs.removeAll()
                controller.selectedStrokeIDs.removeAll()
                controller.onCanvasNeedsRedraw?()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: iconName(for: item.kind))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(nsColor: AxolotlPalette.nsColor(fromHex: item.strokeColorHex)))
                        .frame(width: 14)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title.isEmpty ? item.kind.rawValue.capitalized : item.title)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1)
                            .opacity(item.isHidden ? 0.45 : 1.0)
                        HStack(spacing: 4) {
                            Text(grid.cell)
                                .font(.system(size: 9).monospaced())
                                .foregroundStyle(.secondary)
                            if let gName = item.groupName, !gName.isEmpty {
                                Text(gName)
                                    .font(.system(size: 8.5, weight: .medium))
                                    .foregroundStyle(Color.pink)
                                    .lineLimit(1)
                            }
                        }
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                controller.moveItemLayer(id: item.id, up: true)
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                controller.moveItemLayer(id: item.id, up: false)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                controller.toggleItemHidden(id: item.id)
            } label: {
                Image(systemName: item.isHidden ? "eye.slash" : "eye")
                    .font(.system(size: 10))
                    .foregroundStyle(item.isHidden ? Color.secondary : Color.primary.opacity(0.75))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                controller.toggleItemLocked(id: item.id)
            } label: {
                Image(systemName: item.isLocked ? "lock.fill" : "lock.open")
                    .font(.system(size: 9.5))
                    .foregroundStyle(item.isLocked ? Color.pink : Color.secondary.opacity(0.65))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            isSelected ? Color.pink.opacity(0.18) : Color.clear,
            in: RoundedRectangle(cornerRadius: 6)
        )
    }

    private func iconName(for kind: BoardItemKind) -> String {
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
}

// MARK: - Asset Backpack / Shared Media Pool (Safari, Finder, Clipboard, MCP)

public struct BackpackPanelHUD: View {
    @ObservedObject var controller: BoardController
    @ObservedObject var l10n: L10n = .shared

    public init(controller: BoardController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "bag.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.pink)
                Text(l10n.t("backpack.title"))
                    .font(.system(size: 12, weight: .semibold))
                Text("\(controller.backpackAssets.count)")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()

                Button {
                    controller.addFromClipboardToBackpack()
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 11))
                        .frame(width: 22, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(l10n.t("backpack.paste_in"))

                Button {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = true
                    panel.canChooseFiles = true
                    if panel.runModal() == .OK, !panel.urls.isEmpty {
                        controller.addFilesToBackpack(panel.urls)
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(l10n.t("backpack.import_files"))

                Button {
                    controller.isBackpackOpen = false
                    controller.onHUDVisibilityChanged?()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Text(l10n.t("backpack.subtitle"))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider().opacity(0.25)

            if controller.backpackAssets.isEmpty {
                Text(l10n.t("backpack.empty"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(controller.backpackAssets) { asset in
                            backpackRow(asset)
                        }
                    }
                }
                .frame(maxHeight: 330)

                Divider().opacity(0.25)

                HStack(spacing: 8) {
                    Button(l10n.t("backpack.place_all")) {
                        controller.placeAllBackpackAssets(removeAfterPlace: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Spacer()

                    Button(l10n.t("backpack.clear")) {
                        controller.clearBackpack()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(10)
        .frame(width: 274)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.85))
        .shadow(color: Color.black.opacity(0.28), radius: 12, y: 4)
    }

    private func backpackRow(_ asset: BackpackAsset) -> some View {
        HStack(spacing: 8) {
            thumbnailView(for: asset)
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 2) {
                Text(asset.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                Text(asset.mediaFormat ?? asset.kind.rawValue.uppercased())
                    .font(.system(size: 9.5).monospaced())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                controller.placeBackpackAsset(id: asset.id, removeAfterPlace: true)
            } label: {
                Image(systemName: "arrow.down.left.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.pink)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("backpack.place_one"))

            Button {
                controller.removeBackpackAsset(id: asset.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(6)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .onDrag {
            let provider = NSItemProvider()
            provider.registerDataRepresentation(forTypeIdentifier: axolotlBackpackPasteboardType.rawValue, visibility: .ownProcess) { completion in
                completion(Data(asset.id.utf8), nil)
                return nil
            }
            return provider
        }
    }

    @ViewBuilder
    private func thumbnailView(for asset: BackpackAsset) -> some View {
        if let filename = asset.filename {
            let url = controller.backpackStore.fileURL(for: filename)
            if let img = MediaLoader.shared.loadPreviewImage(url: url, kind: asset.kind, maxPixelSize: 128) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                fallbackThumb(asset.kind)
            }
        } else {
            fallbackThumb(asset.kind)
        }
    }

    private func fallbackThumb(_ kind: BoardItemKind) -> some View {
        ZStack {
            Color.black.opacity(0.25)
            Image(systemName: kind == .webLink ? "globe" : (kind == .markdown ? "doc.text" : "photo"))
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - PureRef-Style Quick Command Palette (Cmd+K / Cmd+Shift+P)

public struct CommandPaletteHUD: View {
    @ObservedObject var controller: BoardController
    @ObservedObject var l10n: L10n = .shared
    @State private var query = ""

    public init(controller: BoardController) {
        self.controller = controller
    }

    private struct PaletteAction: Identifiable {
        let id: String
        let title: String
        let shortcut: String
        let icon: String
        let run: () -> Void
    }

    private var allActions: [PaletteAction] {
        var actions: [PaletteAction] = [
            PaletteAction(id: "pack", title: l10n.t("ctx.arrange_pack"), shortcut: "Cmd+P", icon: "square.grid.2x2") {
                controller.arrangeSelection(.packOptimal)
            },
            PaletteAction(id: "opt", title: l10n.t("ctx.optimize_pack"), shortcut: "", icon: "sparkles") {
                controller.optimizeBoardStorageAndPack()
            },
            PaletteAction(id: "crop", title: l10n.t("ctx.crop"), shortcut: "K", icon: "crop") {
                controller.onRequestBeginCrop?()
            },
            PaletteAction(id: "reset_crop", title: l10n.t("ctx.reset_crop"), shortcut: "Cmd+Shift+C", icon: "crop.rotate") {
                controller.resetSelectionCrop()
            },
            PaletteAction(id: "flip_h", title: l10n.t("ctx.flip_h"), shortcut: "Shift+H", icon: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                controller.flipSelectionHorizontal()
            },
            PaletteAction(id: "flip_v", title: l10n.t("ctx.flip_v"), shortcut: "Shift+V", icon: "arrow.up.and.down.righttriangle.up.righttriangle.down") {
                controller.flipSelectionVertical()
            },
            PaletteAction(id: "gray_canvas", title: l10n.t("ctx.grayscale_canvas"), shortcut: "Opt+Cmd+G", icon: "circle.lefthalf.filled") {
                controller.toggleCanvasGrayscale()
            },
            PaletteAction(id: "eyedrop", title: l10n.t("ctx.eyedropper"), shortcut: "I", icon: "eyedropper") {
                controller.pickColorWithEyedropper()
            },
            PaletteAction(id: "clickthrough", title: l10n.t("pureref.clickthrough"), shortcut: "Cmd+T", icon: "cursorarrow.click.badge.clock") {
                controller.toggleClickThrough()
            },
            PaletteAction(id: "dyn_relayout", title: l10n.t("pureref.dynamic_relayout"), shortcut: "", icon: "rectangle.compress.vertical") {
                controller.toggleDynamicRelayoutOnDrop()
            },
            PaletteAction(id: "backpack", title: l10n.t("backpack.title"), shortcut: "Cmd+Shift+B", icon: "bag") {
                controller.isBackpackOpen.toggle()
                controller.onHUDVisibilityChanged?()
            },
            PaletteAction(id: "layers", title: l10n.t("layers.title"), shortcut: "Cmd+Shift+L", icon: "square.3.layers.3d") {
                controller.isLayersPanelOpen.toggle()
                controller.onHUDVisibilityChanged?()
            },
            PaletteAction(id: "reading", title: l10n.t("hud.reading_mode"), shortcut: "Tab", icon: "eye.slash") {
                controller.toggleReadingMode()
            },
            PaletteAction(id: "focus", title: l10n.t("ctx.focus_selection"), shortcut: "", icon: "viewfinder") {
                controller.onRequestFitSelection?()
            },
            PaletteAction(id: "fit_all", title: l10n.t("zoom.fit"), shortcut: "Cmd+0", icon: "arrow.up.left.and.arrow.down.right") {
                controller.onRequestFitAll?()
            }
        ]
        for plugin in controller.plugins {
            for cmd in plugin.manifest.commands {
                actions.append(PaletteAction(
                    id: "plg.\(plugin.id).\(cmd.id)",
                    title: "\(plugin.manifest.name): \(cmd.title)",
                    shortcut: "Plugin",
                    icon: "puzzlepiece.extension",
                    run: { controller.runPluginCommand(pluginID: plugin.id, commandID: cmd.id) }
                ))
            }
        }
        return actions
    }

    private var filtered: [PaletteAction] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return allActions }
        return allActions.filter { $0.title.lowercased().contains(q) || $0.shortcut.lowercased().contains(q) }
    }

    public var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField(l10n.t("palette.command_placeholder"), text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .onSubmit {
                        if let first = filtered.first {
                            execute(first)
                        }
                    }
                Button {
                    close()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))

            ScrollView {
                VStack(spacing: 3) {
                    ForEach(filtered) { action in
                        Button {
                            execute(action)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: action.icon)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.pink)
                                    .frame(width: 16)
                                Text(action.title)
                                    .font(.system(size: 11.5))
                                Spacer()
                                if !action.shortcut.isEmpty {
                                    Text(action.shortcut)
                                        .font(.system(size: 9.5).monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .padding(10)
        .frame(width: 380)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.9))
        .shadow(color: Color.black.opacity(0.35), radius: 18, y: 6)
    }

    private func execute(_ action: PaletteAction) {
        close()
        action.run()
    }

    private func close() {
        query = ""
        controller.isCommandPaletteOpen = false
        controller.onHUDVisibilityChanged?()
    }
}

// MARK: - Bottom Center Tool Dock + Discreet Color Palette

public struct BottomToolDockHUD: View {
    @ObservedObject var controller: BoardController
    @ObservedObject var l10n: L10n = .shared

    @State private var showPalettePopover = false

    public init(controller: BoardController) {
        self.controller = controller
    }

    public var body: some View {
        HStack(spacing: 3) {
            toolButton(.select, icon: "cursorarrow", tip: l10n.t("tool.select"))
            toolButton(.hand, icon: "hand.raised", tip: l10n.t("tool.hand"))
            Divider().frame(height: 18).opacity(0.3).padding(.horizontal, 2)
            toolButton(.pen, icon: "pencil.tip", tip: l10n.t("tool.pen"))
            toolButton(.arrow, icon: "arrow.up.right", tip: l10n.t("tool.arrow"))
            toolButton(.frame, icon: "rectangle.dashed", tip: l10n.t("tool.frame"))
            toolButton(.shape, icon: "square.on.circle", tip: l10n.t("tool.shape"))
            toolButton(.plainText, icon: "textformat", tip: l10n.t("tool.plaintext"))
            toolButton(.markdown, icon: "doc.text", tip: l10n.t("tool.markdown"))
            toolButton(.code, icon: "chevron.left.forwardslash.chevron.right", tip: l10n.t("tool.code"))
            toolButton(.webLink, icon: "globe", tip: l10n.t("tool.weblink"))

            Divider().frame(height: 18).opacity(0.3).padding(.horizontal, 2)

            Button {
                showPalettePopover.toggle()
            } label: {
                Circle()
                    .fill(Color(nsColor: AxolotlPalette.nsColor(fromHex: controller.activeColorHex)))
                    .frame(width: 16, height: 16)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.75), lineWidth: 1.5))
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("palette.tooltip"))
            .popover(isPresented: $showPalettePopover, arrowEdge: .top) {
                colorPalettePopover
            }

            Divider().frame(height: 18).opacity(0.3).padding(.horizontal, 2)

            Button { controller.undo() } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!controller.canUndo)
            .opacity(controller.canUndo ? 1.0 : 0.4)
            .help(l10n.t("action.undo"))

            Button { controller.redo() } label: {
                Image(systemName: "arrow.uturn.forward")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!controller.canRedo)
            .opacity(controller.canRedo ? 1.0 : 0.4)
            .help(l10n.t("action.redo"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.85))
        .shadow(color: Color.black.opacity(0.28), radius: 12, y: 4)
    }

    private func toolButton(_ tool: CanvasTool, icon: String, tip: String) -> some View {
        let selected = controller.activeTool == tool
        return Button {
            controller.activeTool = tool
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.82))
                .frame(width: 28, height: 26)
                .background(
                    selected ? Color(nsColor: AxolotlPalette.nsColor(fromHex: "#F48FB1")).opacity(0.32) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 7)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tip)
    }

    private var colorPalettePopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(l10n.t("palette.title"))
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Button {
                    showPalettePopover = false
                    controller.pickColorWithEyedropper()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "eyedropper")
                            .font(.system(size: 10.5))
                        Text(l10n.t("palette.eyedropper"))
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 7), count: 6), spacing: 7) {
                ForEach(AxolotlPalette.swatches, id: \.self) { hex in
                    let selected = controller.activeColorHex.lowercased() == hex.lowercased()
                    Button {
                        controller.activeColorHex = hex
                    } label: {
                        Circle()
                            .fill(Color(nsColor: AxolotlPalette.nsColor(fromHex: hex)))
                            .frame(width: 22, height: 22)
                            .overlay(
                                Circle().strokeBorder(
                                    selected ? Color.white : Color.white.opacity(0.2),
                                    lineWidth: selected ? 2.2 : 0.8
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(l10n.t("palette.stroke_width"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(round(controller.activeStrokeWidth))) pt")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                }
                Slider(
                    value: Binding(
                        get: { controller.activeStrokeWidth },
                        set: { controller.activeStrokeWidth = $0 }
                    ),
                    in: 1.5...14.0
                )
            }

            HStack {
                Text(l10n.t("palette.shape_kind"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $controller.activeShapeKind) {
                    Text("▢").tag(ShapeKind.roundedRect)
                    Text("▭").tag(ShapeKind.rectangle)
                    Text("○").tag(ShapeKind.ellipse)
                    Text("◇").tag(ShapeKind.diamond)
                    Text("⬭").tag(ShapeKind.pill)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 145)
            }
        }
        .padding(12)
        .frame(width: 230)
    }
}

// MARK: - Bottom-Right Zoom Pill

public struct BottomZoomHUD: View {
    @ObservedObject var controller: BoardController
    @ObservedObject var l10n: L10n = .shared
    let onZoomIn: () -> Void
    let onZoomOut: () -> Void
    let onResetZoom: () -> Void
    let onFitAll: () -> Void

    public init(
        controller: BoardController,
        onZoomIn: @escaping () -> Void,
        onZoomOut: @escaping () -> Void,
        onResetZoom: @escaping () -> Void,
        onFitAll: @escaping () -> Void
    ) {
        self.controller = controller
        self.onZoomIn = onZoomIn
        self.onZoomOut = onZoomOut
        self.onResetZoom = onResetZoom
        self.onFitAll = onFitAll
    }

    public var body: some View {
        let pct = Int(round(controller.project.viewport.zoom * 100.0))
        HStack(spacing: 2) {
            Button(action: onZoomOut) {
                Image(systemName: "minus")
                    .font(.system(size: 10.5, weight: .semibold))
                    .frame(width: 22, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onResetZoom) {
                Text("\(pct)%")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .frame(minWidth: 38, minHeight: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("zoom.reset"))

            Button(action: onZoomIn) {
                Image(systemName: "plus")
                    .font(.system(size: 10.5, weight: .semibold))
                    .frame(width: 22, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Divider().frame(height: 14).opacity(0.3).padding(.horizontal, 2)

            Button(action: onFitAll) {
                Image(systemName: "viewfinder")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("zoom.fit"))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
    }
}

// MARK: - Composite HUD (Used for Demo Screenshot Rendering)

public struct BoardHUDView: View {
    @ObservedObject var controller: BoardController
    let onZoomIn: () -> Void
    let onZoomOut: () -> Void
    let onResetZoom: () -> Void
    let onFitAll: () -> Void

    public init(
        controller: BoardController,
        onZoomIn: @escaping () -> Void,
        onZoomOut: @escaping () -> Void,
        onResetZoom: @escaping () -> Void,
        onFitAll: @escaping () -> Void
    ) {
        self.controller = controller
        self.onZoomIn = onZoomIn
        self.onZoomOut = onZoomOut
        self.onResetZoom = onResetZoom
        self.onFitAll = onFitAll
    }

    public var body: some View {
        VStack {
            HStack {
                TopLeftProjectHUD(controller: controller)
                Spacer()
                TopRightModeHUD(controller: controller)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)

            Spacer()

            HStack {
                Spacer()
                BottomToolDockHUD(controller: controller)
                Spacer()
            }
            .overlay(alignment: .trailing) {
                BottomZoomHUD(
                    controller: controller,
                    onZoomIn: onZoomIn,
                    onZoomOut: onZoomOut,
                    onResetZoom: onResetZoom,
                    onFitAll: onFitAll
                )
                .padding(.trailing, 14)
            }
            .padding(.bottom, 14)
        }
    }
}
