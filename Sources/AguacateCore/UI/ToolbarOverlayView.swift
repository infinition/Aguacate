import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Non-isolated helper so Swift 6.0 does not infer `@MainActor` onto NSItemProvider's data completion handler.
private func makeBackpackItemProvider(assetID: String, typeIdentifier: String) -> NSItemProvider {
    let provider = NSItemProvider()
    let payload = Data(assetID.utf8)
    provider.registerDataRepresentation(forTypeIdentifier: typeIdentifier, visibility: .ownProcess) { completion in
        Task { @MainActor in
            completion(payload, nil)
        }
        return nil
    }
    return provider
}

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
                        .fill(Color(nsColor: AguacatePalette.nsColor(fromHex: "#F48FB1")))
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
        .onChange(of: controller.dismissPopoversToken) { _, _ in
            showProjectSheet = false
            showAppearanceSheet = false
        }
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

            Divider().opacity(0.3)

            // Configurable project storage location (Local, iCloud Drive, Google Drive, custom folder)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "externaldrive")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Text(l10n.t("storage.title"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(controller.storageLocationLabel)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.pink)
                        .lineLimit(1)
                    Button {
                        controller.openCurrentStorageFolder()
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(l10n.t("storage.reveal"))
                }

                HStack(spacing: 5) {
                    Button(l10n.t("storage.local")) {
                        controller.switchStorageDirectory(to: nil, migrateExisting: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button("iCloud") {
                        controller.switchStorageDirectory(to: ProjectStore.iCloudDriveDirectory(), migrateExisting: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Spacer()

                    Button(l10n.t("storage.choose_folder")) {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.canCreateDirectories = true
                        panel.allowsMultipleSelection = false
                        panel.prompt = l10n.t("storage.select_prompt")
                        if panel.runModal() == .OK, let dir = panel.url {
                            controller.switchStorageDirectory(to: dir, migrateExisting: true)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                }
            }
        }
        .padding(12)
        .frame(width: 304)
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
                                .fill(Color(nsColor: AguacatePalette.nsColor(fromHex: hex)))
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

                Toggle(l10n.t("gesture.toggle_label"), isOn: Binding(
                    get: { controller.preferences.procreateTapGesturesEnabled },
                    set: { _ in controller.toggleProcreateTapGestures() }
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
        .onChange(of: controller.dismissPopoversToken) { _, _ in
            showMCPPopover = false
            showPluginsPopover = false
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
        let sortedEntries = controller.orderedLayerEntries.reversed()
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(l10n.t("layers.title"))
                    .font(.system(size: 12, weight: .semibold))
                Text("\(sortedEntries.count)")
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

            if sortedEntries.isEmpty {
                Text(l10n.t("layers.empty"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(spacing: 3) {
                        ForEach(Array(sortedEntries)) { entry in
                            layerEntryRow(entry)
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

    private func layerEntryRow(_ entry: BoardController.CanvasLayerEntry) -> some View {
        let isSelected: Bool = switch entry.ref {
        case .item(let id): controller.selectedItemIDs.contains(id)
        case .connection(let id): controller.selectedConnectionIDs.contains(id)
        case .stroke(let id): controller.selectedStrokeIDs.contains(id)
        }
        return HStack(spacing: 5) {
            Button {
                controller.selectLayerEntry(ref: entry.ref)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: entry.iconName)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(nsColor: AguacatePalette.nsColor(fromHex: entry.accentHex)))
                        .frame(width: 14)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.title)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1)
                            .opacity(entry.isHidden ? 0.45 : 1.0)
                        HStack(spacing: 4) {
                            Text(entry.subtitle)
                                .font(.system(size: 9).monospaced())
                                .foregroundStyle(.secondary)
                            if let gName = entry.groupName, !gName.isEmpty {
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
                controller.moveLayerEntry(ref: entry.ref, up: true)
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                controller.moveLayerEntry(ref: entry.ref, up: false)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if case .item(let itemID) = entry.ref {
                Button {
                    controller.toggleItemHidden(id: itemID)
                } label: {
                    Image(systemName: entry.isHidden ? "eye.slash" : "eye")
                        .font(.system(size: 10))
                        .foregroundStyle(entry.isHidden ? Color.secondary : Color.primary.opacity(0.75))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    controller.toggleItemLocked(id: itemID)
                } label: {
                    Image(systemName: entry.isLocked ? "lock.fill" : "lock.open")
                        .font(.system(size: 9.5))
                        .foregroundStyle(entry.isLocked ? Color.pink : Color.secondary.opacity(0.65))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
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
            makeBackpackItemProvider(assetID: asset.id, typeIdentifier: aguacateBackpackPasteboardType.rawValue)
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

// MARK: - Permanent Contextual Tool Options & Selection Inspector Bar

public struct SelectionInspectorHUD: View {
    @ObservedObject var controller: BoardController
    @ObservedObject var l10n: L10n = .shared
    @State private var showFillPopover = false
    @State private var showStrokePopover = false
    @State private var showTextColorPopover = false
    @State private var showQuickColorPopover = false
    @State private var showStrokeFillPopover = false

    public init(controller: BoardController) {
        self.controller = controller
    }

    public var body: some View {
        if controller.shouldShowContextualBar {
            HStack(spacing: 9) {
                // MODE A: Drawing / Coloring Mode (Brush, Eraser, or Fill Bucket)
                if controller.activeTool == .pen || controller.activeTool == .eraser || controller.activeTool == .fillBucket {
                    drawingToolBarContent
                }
                // MODE B: Arrow Mode (when drawing arrows with no item selected, or when an arrow is selected)
                else if controller.activeTool == .arrow || controller.primarySelectedConnection != nil {
                    arrowToolBarContent
                }
                // MODE C: Shape / Frame Creation Mode or Selected Items
                else {
                    generalInspectorContent
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.85))
            .shadow(color: Color.black.opacity(0.24), radius: 10, y: 3)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
            .onChange(of: controller.dismissPopoversToken) { _, _ in
                showFillPopover = false
                showStrokePopover = false
                showTextColorPopover = false
                showQuickColorPopover = false
                showStrokeFillPopover = false
            }
        }
    }

    @ViewBuilder
    private var drawingToolBarContent: some View {
        // Brush vs Eraser vs Fill Bucket toggle
        HStack(spacing: 3) {
            Button { controller.activeTool = .pen } label: {
                Image(systemName: "paintbrush.pointed")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(controller.activeTool == .pen ? Color.white : Color.primary)
                    .frame(width: 24, height: 22)
                    .background(controller.activeTool == .pen ? Color.pink.opacity(0.35) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("tool.pen"))

            Button { controller.activeTool = .eraser } label: {
                Image(systemName: "eraser")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(controller.activeTool == .eraser ? Color.white : Color.primary)
                    .frame(width: 24, height: 22)
                    .background(controller.activeTool == .eraser ? Color.pink.opacity(0.35) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("tool.eraser"))

            Button { controller.activeTool = .fillBucket } label: {
                Image(systemName: "drop.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(controller.activeTool == .fillBucket ? Color.white : Color.primary)
                    .frame(width: 24, height: 22)
                    .background(controller.activeTool == .fillBucket ? Color.pink.opacity(0.35) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("tool.fill_bucket"))
        }

        Divider().frame(height: 16).opacity(0.3)

        if controller.activeTool == .pen {
            // 5 Artistic Brush Presets (Doodle / Pencil / Marker / Ink / Airbrush)
            HStack(spacing: 2) {
                brushBtn(.monoline, icon: "pencil.tip", tip: l10n.t("brush.monoline"))
                brushBtn(.pencil, icon: "pencil", tip: l10n.t("brush.pencil"))
                brushBtn(.marker, icon: "highlighter", tip: l10n.t("brush.marker"))
                brushBtn(.ink, icon: "paintbrush.pointed.fill", tip: l10n.t("brush.ink"))
                brushBtn(.airbrush, icon: "aqi.medium", tip: l10n.t("brush.airbrush"))
            }

            Divider().frame(height: 16).opacity(0.3)

            // Color swatch opening Modern Hue Picker
            Button { showQuickColorPopover.toggle() } label: {
                Circle()
                    .fill(Color(nsColor: AguacatePalette.nsColor(fromHex: controller.activeColorHex)))
                    .frame(width: 16, height: 16)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.75), lineWidth: 1.4))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showQuickColorPopover, arrowEdge: .top) {
                ModernHueColorPicker(hex: Binding(
                    get: { controller.activeColorHex },
                    set: { controller.activeColorHex = $0 }
                ))
                .padding(12)
                .frame(width: 236)
            }

            // Brush size slider
            HStack(spacing: 4) {
                Image(systemName: "lineweight")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { controller.activeStrokeWidth },
                        set: { controller.activeStrokeWidth = $0 }
                    ),
                    in: 1...40
                )
                .frame(width: 64)
                Text("\(Int(round(controller.activeStrokeWidth)))pt")
                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                    .frame(minWidth: 26)
            }

            // Brush opacity slider
            HStack(spacing: 3) {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { controller.activeBrushOpacity },
                        set: { controller.activeBrushOpacity = $0 }
                    ),
                    in: 0.1...1.0
                )
                .frame(width: 48)
                Text("\(Int(round(controller.activeBrushOpacity * 100)))%")
                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                    .frame(minWidth: 28)
            }
            .help(l10n.t("brush.opacity"))

            Divider().frame(height: 16).opacity(0.3)

            // Stylized organic stroke toggle + live intensity slider (works live on selected QuickShapes too)
            sketchCycleButton

            Divider().frame(height: 16).opacity(0.3)

            // Lazy Mouse toggle + live radius slider
            Button {
                controller.setLazyMouseEnabled(!controller.preferences.lazyMouseEnabled)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "scope")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("Lazy")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(controller.preferences.lazyMouseEnabled ? Color.pink : Color.primary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(controller.preferences.lazyMouseEnabled ? Color.pink.opacity(0.2) : Color.primary.opacity(0.06), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(l10n.t("pen.lazy_tooltip"))

            if controller.preferences.lazyMouseEnabled {
                HStack(spacing: 4) {
                    Slider(
                        value: Binding(
                            get: { controller.preferences.lazyMouseRadius },
                            set: { controller.setLazyMouseRadius($0) }
                        ),
                        in: 8...90
                    )
                    .frame(width: 58)
                    Text("\(Int(round(controller.preferences.lazyMouseRadius)))")
                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 18)
                }
            }
        } else if controller.activeTool == .fillBucket {
            // Fill Bucket color + opacity controls
            Button { showQuickColorPopover.toggle() } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(Color(nsColor: AguacatePalette.nsColor(fromHex: controller.activeColorHex)))
                        .frame(width: 15, height: 15)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.75), lineWidth: 1.3))
                    Text(l10n.t("tool.fill_bucket_short"))
                        .font(.system(size: 10.5, weight: .medium))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.07), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showQuickColorPopover, arrowEdge: .top) {
                ModernHueColorPicker(hex: Binding(
                    get: { controller.activeColorHex },
                    set: { controller.activeColorHex = $0 }
                ))
                .padding(12)
                .frame(width: 236)
            }

            HStack(spacing: 4) {
                Text(l10n.t("ctx.opacity"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { controller.activeBrushOpacity },
                        set: { controller.activeBrushOpacity = $0 }
                    ),
                    in: 0.15...1.0
                )
                .frame(width: 72)
                Text("\(Int(round(controller.activeBrushOpacity * 100)))%")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .frame(minWidth: 30)
            }
        } else {
            // Eraser radius slider
            HStack(spacing: 5) {
                Text(l10n.t("pen.eraser_size"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { controller.preferences.eraserRadius },
                        set: { controller.setEraserRadius($0) }
                    ),
                    in: 6...64
                )
                .frame(width: 90)
                Text("\(Int(round(controller.preferences.eraserRadius)))px")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .frame(minWidth: 30)
            }
        }
    }

    private func brushBtn(_ brush: InkBrushKind, icon: String, tip: String) -> some View {
        let active = controller.activeBrushKind == brush
        return Button {
            controller.selectBrushPreset(brush)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Color.pink : Color.primary)
                .frame(width: 22, height: 21)
                .background(active ? Color.pink.opacity(0.2) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tip)
    }

    @ViewBuilder
    private var arrowToolBarContent: some View {
        let conn = controller.primarySelectedConnection
        let curCurve = conn?.curveStyle ?? controller.activeConnectionCurve
        let curStyle = conn?.style ?? controller.activeConnectionStyle
        let curStart = conn?.startHead ?? controller.activeStartHead
        let curEnd = conn?.endHead ?? controller.activeEndHead
        let curLabelPlace = conn?.labelPlacement ?? controller.activeArrowLabelPlacement
        let curColor = conn?.colorHex ?? controller.activeColorHex

        // Line color swatch + independent label text color swatch
        Button { showQuickColorPopover.toggle() } label: {
            Circle()
                .fill(Color(nsColor: AguacatePalette.nsColor(fromHex: curColor)))
                .frame(width: 15, height: 15)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.7), lineWidth: 1.3))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(l10n.t("inspector.stroke_color"))
        .popover(isPresented: $showQuickColorPopover, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text(l10n.t("inspector.stroke_color"))
                    .font(.system(size: 11, weight: .semibold))
                ModernHueColorPicker(hex: Binding(
                    get: { curColor },
                    set: { newHex in
                        controller.activeColorHex = newHex
                        if conn != nil { controller.setSelectionStrokeColor(newHex) }
                    }
                ))
            }
            .padding(12)
            .frame(width: 236)
        }

        let curLabelColor = conn?.labelColorHex ?? conn?.colorHex ?? controller.activeArrowLabelColorHex
        Button { showTextColorPopover.toggle() } label: {
            Text("A")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color(nsColor: AguacatePalette.nsColor(fromHex: curLabelColor)))
                .frame(width: 21, height: 21)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(l10n.t("inspector.text_color"))
        .popover(isPresented: $showTextColorPopover, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text(l10n.t("inspector.text_color"))
                    .font(.system(size: 11, weight: .semibold))
                ModernHueColorPicker(hex: Binding(
                    get: { curLabelColor },
                    set: { controller.setSelectionArrowLabelColor($0) }
                ))
            }
            .padding(12)
            .frame(width: 236)
        }

        // Thickness
        HStack(spacing: 4) {
            Image(systemName: "lineweight")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Slider(
                value: Binding(
                    get: { conn?.lineWidth ?? controller.activeStrokeWidth },
                    set: { val in
                        controller.activeStrokeWidth = val
                        if conn != nil { controller.setSelectionStrokeWidth(val, recordUndo: false) }
                    }
                ),
                in: 1...16
            )
            .frame(width: 60)
            Text("\(Int(round(conn?.lineWidth ?? controller.activeStrokeWidth)))pt")
                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                .frame(minWidth: 24)
        }

        Divider().frame(height: 16).opacity(0.3)

        // Curve style
        HStack(spacing: 2) {
            arrowCurveBtn(.curved, icon: "scribble.variable", active: curCurve == .curved, tip: l10n.t("arrow.curved"))
            arrowCurveBtn(.straight, icon: "line.diagonal", active: curCurve == .straight, tip: l10n.t("arrow.straight"))
            arrowCurveBtn(.elbow, icon: "arrow.turn.down.right", active: curCurve == .elbow, tip: l10n.t("arrow.elbow"))
        }

        Divider().frame(height: 16).opacity(0.3)

        // Solid / Dashed + live dash spacing slider
        Button {
            let next: ConnectionLineStyle = (curStyle == .solid) ? .dashed : .solid
            controller.setSelectionConnectionStyle(next)
        } label: {
            Image(systemName: curStyle == .dashed ? "line.3.horizontal.decrease" : "minus")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(curStyle == .dashed ? Color.pink : Color.primary)
                .frame(width: 22, height: 22)
                .background(curStyle == .dashed ? Color.pink.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(l10n.t("arrow.dashed"))

        if curStyle == .dashed {
            HStack(spacing: 3) {
                Slider(
                    value: Binding(
                        get: { controller.selectionCurrentDashSpacing },
                        set: { controller.setSelectionDashSpacing($0, recordUndo: false) }
                    ),
                    in: 3...36
                )
                .frame(width: 56)
                Text("\(Int(round(controller.selectionCurrentDashSpacing)))")
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 16)
            }
            .help(l10n.t("dash.spacing"))
        }

        // Stylized organic stroke cycle
        sketchCycleButton

        Divider().frame(height: 16).opacity(0.3)

        // Independent Arrow Label Font Size (A- / pt / A+)
        let curLabelFont = conn?.labelFontSize ?? controller.activeArrowLabelFontSize
        HStack(spacing: 3) {
            Button {
                controller.setSelectionArrowLabelFontSize(curLabelFont - 2, recordUndo: true)
            } label: {
                Text("A-")
                    .font(.system(size: 9.5, weight: .semibold))
                    .frame(width: 19, height: 19)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Text("\(Int(round(curLabelFont)))")
                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                .frame(minWidth: 18)

            Button {
                controller.setSelectionArrowLabelFontSize(curLabelFont + 2, recordUndo: true)
            } label: {
                Text("A+")
                    .font(.system(size: 9.5, weight: .semibold))
                    .frame(width: 19, height: 19)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .help(l10n.t("arrow.label_size"))

        Divider().frame(height: 16).opacity(0.3)

        // Start head / Reverse / End head
        Button {
            controller.setSelectionConnectionHeads(start: nextHead(after: curStart))
        } label: {
            Text(headLabel(curStart, isStart: true))
                .font(.system(size: 10.5, weight: .semibold).monospaced())
                .frame(minWidth: 20, minHeight: 20)
                .background(curStart != .none ? Color.pink.opacity(0.18) : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(l10n.t("arrow.start_head"))

        if conn != nil {
            Button { controller.reverseSelectionConnections() } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("arrow.reverse"))
        }

        Button {
            controller.setSelectionConnectionHeads(end: nextHead(after: curEnd))
        } label: {
            Text(headLabel(curEnd, isStart: false))
                .font(.system(size: 10.5, weight: .semibold).monospaced())
                .frame(minWidth: 20, minHeight: 20)
                .background(curEnd != .none ? Color.pink.opacity(0.18) : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(l10n.t("arrow.end_head"))

        // Arrow label placement cycle (Along path / Above path / Pill)
        Button {
            let next: ArrowLabelPlacement = switch curLabelPlace {
            case .alongPath: .abovePath
            case .abovePath: .pill
            case .pill: .alongPath
            }
            controller.setSelectionArrowLabelPlacement(next)
        } label: {
            Text(l10n.t("arrow.label_\(curLabelPlace.rawValue)"))
                .font(.system(size: 9.5, weight: .medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.07), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(l10n.t("arrow.label_placement"))
    }

    @ViewBuilder
    private var generalInspectorContent: some View {
        let isShapeTool = (controller.activeTool == .shape || controller.activeTool == .frame)
        let isTextTool = (controller.activeTool == .plainText || controller.activeTool == .markdown || controller.activeTool == .code)
        let shapeItem = controller.primarySelectedShapeOrFrame

        // 0. Quick Shape selector when Shape tool is active
        if controller.activeTool == .shape {
            HStack(spacing: 3) {
                ForEach(ShapeKind.allCases, id: \.self) { kind in
                    let active = controller.activeShapeKind == kind
                    Button { controller.setSelectionShapeKind(kind) } label: {
                        Image(systemName: shapeSymbolMini(kind))
                            .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? Color.pink : Color.primary)
                            .frame(width: 22, height: 22)
                            .background(active ? Color.pink.opacity(0.2) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            Divider().frame(height: 16).opacity(0.3)
        }

        // 1. Text Size + Alignment (Free Text, Markdown, Code, Shape, Frame)
        if controller.selectionSupportsTextSize || isTextTool || isShapeTool {
            HStack(spacing: 4) {
                Button {
                    controller.setSelectionFontSize(controller.selectionCurrentFontSize - 2)
                } label: {
                    Text("A-")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 21, height: 21)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Slider(
                    value: Binding(
                        get: { controller.selectionCurrentFontSize },
                        set: { controller.setSelectionFontSize($0, recordUndo: false) }
                    ),
                    in: 9...72
                )
                .frame(width: 62)

                Text("\(Int(round(controller.selectionCurrentFontSize)))")
                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                    .frame(minWidth: 20)

                Button {
                    controller.setSelectionFontSize(controller.selectionCurrentFontSize + 2)
                } label: {
                    Text("A+")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 21, height: 21)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .help(l10n.t("inspector.text_size"))

            // Text / Frame Title Alignment (Left / Center / Right)
            HStack(spacing: 2) {
                alignBtn(.left, icon: "text.alignleft")
                alignBtn(.center, icon: "text.aligncenter")
                alignBtn(.right, icon: "text.alignright")
            }
            .help(l10n.t("inspector.title_align"))

            // Direct Text Color button for Free Text items (which don't have a box fill/border)
            if shapeItem == nil,
               let plainItem = controller.project.items.first(where: { controller.selectedItemIDs.contains($0.id) && $0.kind == .plainText }) {
                Button { showTextColorPopover.toggle() } label: {
                    Text("A")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color(nsColor: AguacatePalette.nsColor(fromHex: plainItem.textColorHex)))
                        .frame(width: 21, height: 21)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(l10n.t("inspector.text_color"))
                .popover(isPresented: $showTextColorPopover, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(l10n.t("inspector.text_color"))
                            .font(.system(size: 11, weight: .semibold))
                        ModernHueColorPicker(hex: Binding(
                            get: { plainItem.textColorHex },
                            set: { controller.setSelectionTextColor($0) }
                        ))
                    }
                    .padding(12)
                    .frame(width: 230)
                }
            }
        }

        // 2. Stroke / Border thickness + Dashed + Dash spacing + Stylized stroke
        if controller.selectionSupportsStrokeWidth || isShapeTool {
            Divider().frame(height: 16).opacity(0.3)
            HStack(spacing: 4) {
                Image(systemName: "lineweight")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { controller.selectionCurrentStrokeWidth },
                        set: { val in
                            controller.activeStrokeWidth = val
                            controller.setSelectionStrokeWidth(val, recordUndo: false)
                        }
                    ),
                    in: 1...20
                )
                .frame(width: 62)
                Text("\(Int(round(controller.selectionCurrentStrokeWidth)))pt")
                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                    .frame(minWidth: 24)
            }
            .help(l10n.t("inspector.stroke_width"))

            let borderStyle = shapeItem?.borderStyle ?? controller.primarySelectedStroke?.borderStyle ?? controller.activeBorderStyle
            Button {
                let next: ConnectionLineStyle = (borderStyle == .solid) ? .dashed : .solid
                controller.setSelectionConnectionStyle(next)
            } label: {
                Image(systemName: borderStyle == .dashed ? "line.3.horizontal.decrease" : "minus")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(borderStyle == .dashed ? Color.pink : Color.primary)
                    .frame(width: 21, height: 21)
                    .background(borderStyle == .dashed ? Color.pink.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("arrow.dashed"))

            if borderStyle == .dashed {
                HStack(spacing: 3) {
                    Slider(
                        value: Binding(
                            get: { controller.selectionCurrentDashSpacing },
                            set: { controller.setSelectionDashSpacing($0, recordUndo: false) }
                        ),
                        in: 3...36
                    )
                    .frame(width: 54)
                    Text("\(Int(round(controller.selectionCurrentDashSpacing)))")
                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 16)
                }
                .help(l10n.t("dash.spacing"))
            }

            sketchCycleButton
        }

        // 2.5 Selected Freehand / QuickShape Ink Stroke Controls (Edit Text, Colors, Fill)
        if let stroke = controller.primarySelectedStroke {
            Divider().frame(height: 16).opacity(0.3)

            Button {
                controller.onRequestBeginInlineTextEdit?()
            } label: {
                Image(systemName: "character.cursor.ibeam")
                    .font(.system(size: 10.5, weight: .semibold))
                    .frame(width: 22, height: 21)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("inspector.edit_text"))

            Button { showStrokePopover.toggle() } label: {
                Circle()
                    .strokeBorder(Color(nsColor: AguacatePalette.nsColor(fromHex: stroke.colorHex)), lineWidth: 2.3)
                    .frame(width: 14, height: 14)
                    .frame(width: 21, height: 21)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("inspector.stroke_color"))
            .popover(isPresented: $showStrokePopover, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(l10n.t("inspector.stroke_color"))
                        .font(.system(size: 11, weight: .semibold))
                    ModernHueColorPicker(hex: Binding(
                        get: { stroke.colorHex },
                        set: { controller.setSelectionStrokeColor($0) }
                    ))
                }
                .padding(12)
                .frame(width: 230)
            }

            Button { showTextColorPopover.toggle() } label: {
                Text("A")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color(nsColor: AguacatePalette.nsColor(fromHex: stroke.labelColorHex ?? "#F3F5F9")))
                    .frame(width: 21, height: 21)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("inspector.text_color"))
            .popover(isPresented: $showTextColorPopover, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(l10n.t("inspector.text_color"))
                        .font(.system(size: 11, weight: .semibold))
                    ModernHueColorPicker(hex: Binding(
                        get: { stroke.labelColorHex ?? "#F3F5F9" },
                        set: { controller.setSelectionTextColor($0) }
                    ))
                }
                .padding(12)
                .frame(width: 230)
            }

            Button { showStrokeFillPopover.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: stroke.fillOpacity > 0.05 ? "drop.fill" : "drop")
                        .font(.system(size: 10.5))
                        .foregroundStyle(stroke.fillOpacity > 0.05 ? Color(nsColor: AguacatePalette.nsColor(fromHex: stroke.fillColorHex ?? stroke.colorHex)) : Color.primary)
                    Text(l10n.t("inspector.fill"))
                        .font(.system(size: 10, weight: .medium))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(stroke.fillOpacity > 0.05 ? Color.pink.opacity(0.18) : Color.primary.opacity(0.06), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(l10n.t("stroke.fill_tooltip"))
            .popover(isPresented: $showStrokeFillPopover, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(l10n.t("stroke.fill_title"))
                        .font(.system(size: 11.5, weight: .semibold))
                    ModernHueColorPicker(hex: Binding(
                        get: { stroke.fillColorHex ?? stroke.colorHex },
                        set: { controller.setSelectedStrokeFill(colorHex: $0, recordUndo: false) }
                    ))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(l10n.t("inspector.fill_opacity"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(Int(round(stroke.fillOpacity * 100)))%")
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        }
                        Slider(
                            value: Binding(
                                get: { stroke.fillOpacity },
                                set: { controller.setSelectedStrokeFillOpacity($0, recordUndo: false) }
                            ),
                            in: 0.0...1.0
                        )
                    }
                    HStack {
                        Button(l10n.t("stroke.fill_apply")) {
                            controller.setSelectedStrokeFill(colorHex: stroke.fillColorHex ?? stroke.colorHex, opacity: max(stroke.fillOpacity, 0.5))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        if stroke.fillOpacity > 0.01 {
                            Button(l10n.t("inspector.bg_image_clear")) {
                                controller.setSelectedStrokeFill(colorHex: nil)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
                .padding(12)
                .frame(width: 244)
            }
        }

        // 3. Shape / Frame Fill & Stroke Color swatches + Direct In-Shape Text Edit
        if let shapeItem {
            Divider().frame(height: 16).opacity(0.3)
            if shapeItem.kind == .shape || shapeItem.kind == .frame {
                Button {
                    controller.onRequestBeginInlineTextEdit?()
                } label: {
                    Image(systemName: "character.cursor.ibeam")
                        .font(.system(size: 10.5, weight: .semibold))
                        .frame(width: 22, height: 21)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(l10n.t("inspector.edit_text"))
            }
            Button { showFillPopover.toggle() } label: {
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color(nsColor: AguacatePalette.nsColor(fromHex: shapeItem.colorHex, alpha: CGFloat(max(shapeItem.fillOpacity, 0.15)))))
                        .frame(width: 13, height: 13)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.5), lineWidth: 0.9))
                    Text(l10n.t("inspector.fill"))
                        .font(.system(size: 10, weight: .medium))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.06), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showFillPopover, arrowEdge: .top) {
                shapeFillPopover(shapeItem)
            }

            Button { showStrokePopover.toggle() } label: {
                Circle()
                    .strokeBorder(Color(nsColor: AguacatePalette.nsColor(fromHex: shapeItem.strokeColorHex)), lineWidth: 2.3)
                    .frame(width: 14, height: 14)
                    .frame(width: 21, height: 21)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("inspector.stroke_color"))
            .popover(isPresented: $showStrokePopover, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(l10n.t("inspector.stroke_color"))
                        .font(.system(size: 11, weight: .semibold))
                    ModernHueColorPicker(hex: Binding(
                        get: { shapeItem.strokeColorHex },
                        set: { controller.setSelectionStrokeColor($0) }
                    ))
                }
                .padding(12)
                .frame(width: 230)
            }

            Button { showTextColorPopover.toggle() } label: {
                Text("A")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color(nsColor: AguacatePalette.nsColor(fromHex: shapeItem.textColorHex)))
                    .frame(width: 21, height: 21)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("inspector.text_color"))
            .popover(isPresented: $showTextColorPopover, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(l10n.t("inspector.text_color"))
                        .font(.system(size: 11, weight: .semibold))
                    ModernHueColorPicker(hex: Binding(
                        get: { shapeItem.textColorHex },
                        set: { controller.setSelectionTextColor($0) }
                    ))
                }
                .padding(12)
                .frame(width: 230)
            }
        }

        // 4. Modern Animated Z-Order Depth Slider (Back <-> Front for ALL elements: items, drawn shapes & arrows)
        if controller.hasSelection && controller.visibleLayerCount >= 2 {
            Divider().frame(height: 16).opacity(0.3)
            let maxRank = max(1, controller.visibleLayerCount - 1)
            let currentRank = min(max(controller.selectionLayerRank, 0), maxRank)
            HStack(spacing: 4) {
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.78)) {
                        controller.sendSelectionToBack()
                    }
                } label: {
                    Image(systemName: "square.2.layers.3d.bottom.filled")
                        .font(.system(size: 10.5))
                        .foregroundStyle(currentRank == 0 ? Color.pink : Color.secondary)
                        .frame(width: 19, height: 19)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(l10n.t("ctx.send_back"))

                Slider(
                    value: Binding(
                        get: { Double(currentRank) },
                        set: { val in
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                                controller.setSelectionLayerRank(Int(round(val)), recordUndo: false)
                            }
                        }
                    ),
                    in: 0...Double(maxRank),
                    step: 1
                )
                .frame(width: 72)
                .tint(Color.pink)

                Text("\(currentRank + 1)/\(maxRank + 1)")
                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 24)
                    .contentTransition(.numericText())

                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.78)) {
                        controller.bringSelectionToFront()
                    }
                } label: {
                    Image(systemName: "square.2.layers.3d.top.filled")
                        .font(.system(size: 10.5))
                        .foregroundStyle(currentRank == maxRank ? Color.pink : Color.secondary)
                        .frame(width: 19, height: 19)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(l10n.t("ctx.bring_front"))
            }
            .help(l10n.t("inspector.depth_slider"))
        }

        // 5. Quick Media Actions (Crop, Flip)
        let hasMedia = controller.project.items.contains {
            controller.selectedItemIDs.contains($0.id)
            && ($0.kind == .image || $0.kind == .gif || $0.kind == .video || $0.kind == .livePhoto)
        }
        if hasMedia {
            Divider().frame(height: 16).opacity(0.3)
            Button { controller.onRequestBeginCrop?() } label: {
                Image(systemName: "crop")
                    .font(.system(size: 11))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("ctx.crop"))

            Button { controller.flipSelectionHorizontal() } label: {
                Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    .font(.system(size: 11))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("ctx.flip_h"))
        }
    }

    @ViewBuilder
    private var sketchCycleButton: some View {
        let curSketch = controller.selectionCurrentSketchStyle
        Button {
            let next: SketchStyle = switch curSketch {
            case .clean: .sketchy
            case .sketchy: .rough
            case .rough: .clean
            }
            controller.setSelectionSketchStyle(next)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: curSketch == .clean ? "square" : "scribble")
                    .font(.system(size: 10, weight: .semibold))
                Text(l10n.t("sketch.\(curSketch.rawValue)"))
                    .font(.system(size: 9.5, weight: .medium))
            }
            .foregroundStyle(curSketch == .clean ? Color.primary : Color.pink)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(curSketch == .clean ? Color.primary.opacity(0.06) : Color.pink.opacity(0.18), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(l10n.t("sketch.tooltip"))

        if curSketch != .clean {
            HStack(spacing: 3) {
                Slider(
                    value: Binding(
                        get: { controller.selectionCurrentSketchIntensity },
                        set: { controller.setSelectionSketchIntensity($0, recordUndo: false) }
                    ),
                    in: 0.2...3.0
                )
                .frame(width: 54)
                Text("\(Int(round(controller.selectionCurrentSketchIntensity * 100)))%")
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 28)
            }
            .help(l10n.t("sketch.intensity"))
        }
    }

    private func alignBtn(_ align: TextAlignmentMode, icon: String) -> some View {
        let active = controller.selectionCurrentTitleAlignment == align
        return Button {
            controller.setSelectionTitleAlignment(align)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 10, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Color.pink : Color.primary)
                .frame(width: 20, height: 20)
                .background(active ? Color.pink.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func shapeSymbolMini(_ kind: ShapeKind) -> String {
        switch kind {
        case .roundedRect: return "app"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .diamond: return "diamond"
        case .pill: return "capsule"
        }
    }

    private func shapeFillPopover(_ item: BoardItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(l10n.t("inspector.fill_title"))
                .font(.system(size: 11.5, weight: .semibold))

            ModernHueColorPicker(hex: Binding(
                get: { item.colorHex },
                set: { controller.setSelectionFillColor($0) }
            ))

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(l10n.t("inspector.fill_opacity"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(round(item.fillOpacity * 100)))%")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                }
                Slider(
                    value: Binding(
                        get: { item.fillOpacity },
                        set: { controller.setSelectionFillOpacity($0, recordUndo: false) }
                    ),
                    in: 0.0...1.0
                )
            }

            Divider().opacity(0.3)

            HStack(spacing: 6) {
                Button(l10n.t("inspector.bg_image")) {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.image]
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url {
                        controller.setSelectionBackgroundImage(from: url)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if item.backgroundImageFilename != nil {
                    Button(l10n.t("inspector.bg_image_clear")) {
                        controller.clearSelectionBackgroundImage()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .frame(width: 244)
    }

    private func arrowCurveBtn(_ curve: ConnectionCurveStyle, icon: String, active: Bool, tip: String) -> some View {
        Button {
            controller.setSelectionConnectionCurve(curve)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 11, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Color.pink : Color.primary)
                .frame(width: 22, height: 22)
                .background(active ? Color.pink.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tip)
    }

    private func nextHead(after current: ArrowHeadStyle) -> ArrowHeadStyle {
        switch current {
        case .none: return .arrow
        case .arrow: return .dot
        case .dot: return .diamond
        case .diamond: return .none
        }
    }

    private func headLabel(_ head: ArrowHeadStyle, isStart: Bool) -> String {
        switch head {
        case .none: return "·"
        case .arrow: return isStart ? "◀" : "▶"
        case .dot: return "●"
        case .diamond: return "◆"
        }
    }
}

// MARK: - Unified Double-Click Inspector & Editor (Content, Typography, Hue Colors, Sketch, Fill/Image, Arrows, Depth)

public struct QuickEditorHUD: View {
    @ObservedObject var controller: BoardController
    @ObservedObject var l10n: L10n = .shared

    private enum EditorTab: String {
        case content
        case style
    }

    private enum ColorTarget: String {
        case fill
        case stroke
        case text
    }

    @State private var tab: EditorTab = .content
    @State private var colorTarget: ColorTarget = .fill
    @State private var arrowColorTarget: ColorTarget = .stroke

    public init(controller: BoardController) {
        self.controller = controller
    }

    public var body: some View {
        if let itemID = controller.editingTargetItemID,
           let item = controller.project.items.first(where: { $0.id == itemID }) {
            itemEditorCard(item)
        } else if let connID = controller.editingTargetConnectionID,
                  let conn = controller.project.connections.first(where: { $0.id == connID }) {
            connectionEditorCard(conn)
        } else if let strokeID = controller.editingTargetStrokeID,
                  let stroke = controller.project.strokes.first(where: { $0.id == strokeID }) {
            strokeEditorCard(stroke)
        }
    }

    private func itemEditorCard(_ item: BoardItem) -> some View {
        let isMedia = (item.kind == .image || item.kind == .gif || item.kind == .video || item.kind == .livePhoto)
        let isShapeOrFrame = BoardController.supportsBorderAndFill(item.kind)
        let hasText = (item.kind == .plainText || item.kind == .markdown || item.kind == .code || item.kind == .shape || item.kind == .frame)
        let grid = item.gridMetadata(cellSize: controller.project.gridCellSize)

        return VStack(alignment: .leading, spacing: 10) {
            // Header
            HStack(spacing: 6) {
                Circle()
                    .fill(Color(nsColor: AguacatePalette.nsColor(fromHex: item.strokeColorHex)))
                    .frame(width: 9, height: 9)
                Text(item.title.isEmpty ? item.kind.rawValue.capitalized : item.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Text(grid.cell)
                    .font(.system(size: 9.5, weight: .medium).monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                Spacer()
                Button(l10n.t("editor.done")) {
                    controller.closeQuickEditor()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            }

            Picker("", selection: $tab) {
                Text(l10n.t("qedit.tab_content")).tag(EditorTab.content)
                Text(l10n.t("qedit.tab_style")).tag(EditorTab.style)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if tab == .content {
                        // Title / URL field
                        if item.kind == .webLink {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("URL")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                TextField(l10n.t("editor.url_placeholder"), text: Binding(
                                    get: { item.urlString ?? item.textContent },
                                    set: { val in
                                        var cleaned = val.trimmingCharacters(in: .whitespacesAndNewlines)
                                        if !cleaned.isEmpty && !cleaned.lowercased().hasPrefix("http://") && !cleaned.lowercased().hasPrefix("https://") {
                                            cleaned = "https://\(cleaned)"
                                        }
                                        controller.updateItem(id: item.id, recordUndo: false) {
                                            $0.urlString = cleaned
                                            $0.textContent = cleaned
                                            $0.title = URL(string: cleaned)?.host ?? cleaned
                                        }
                                    }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5))

                                HStack(spacing: 6) {
                                    Button(item.isWebEmbedActive ? l10n.t("web.card_mode") : l10n.t("web.embed_mode")) {
                                        controller.toggleWebEmbed(itemID: item.id)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)

                                    if let u = item.urlString, let url = URL(string: u) {
                                        Button("Safari ↗") {
                                            NSWorkspace.shared.open(url)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }
                                }
                            }
                        } else if item.kind == .shape {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(l10n.t("editor.title_placeholder"))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                TextEditor(text: Binding(
                                    get: { item.title },
                                    set: { val in
                                        controller.updateItem(id: item.id, recordUndo: false) { $0.title = val }
                                    }
                                ))
                                .font(.system(size: 12))
                                .frame(height: 68)
                                .scrollContentBackground(.hidden)
                                .padding(6)
                                .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
                            }
                        } else if item.kind != .plainText {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(l10n.t("editor.title_placeholder"))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                TextField(l10n.t("editor.title_placeholder"), text: Binding(
                                    get: { item.title },
                                    set: { val in
                                        controller.updateItem(id: item.id, recordUndo: false) { $0.title = val }
                                    }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5))
                            }
                        }

                        // Multi-line content for Free Text / Markdown / Code
                        if item.kind == .plainText || item.kind == .markdown || item.kind == .code {
                            VStack(alignment: .leading, spacing: 4) {
                                if item.kind == .code {
                                    TextField("Language (swift, python, ts...)", text: Binding(
                                        get: { item.codeLanguage },
                                        set: { val in
                                            controller.updateItem(id: item.id, recordUndo: false) { $0.codeLanguage = val }
                                        }
                                    ))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 10.5, design: .monospaced))
                                }

                                TextEditor(text: Binding(
                                    get: { item.textContent },
                                    set: { val in
                                        controller.updateItem(id: item.id, recordUndo: false) { $0.textContent = val }
                                    }
                                ))
                                .font(item.kind == .code ? .system(size: 11.5, design: .monospaced) : .system(size: 12))
                                .frame(height: 110)
                                .scrollContentBackground(.hidden)
                                .padding(6)
                                .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
                            }
                        }

                        // Quick Typography Controls
                        if hasText {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(l10n.t("inspector.text_size"))
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("\(Int(round(controller.selectionCurrentFontSize))) pt")
                                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                }
                                HStack(spacing: 6) {
                                    Button("A-") { controller.setSelectionFontSize(controller.selectionCurrentFontSize - 2) }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                    Slider(
                                        value: Binding(
                                            get: { controller.selectionCurrentFontSize },
                                            set: { controller.setSelectionFontSize($0, recordUndo: false) }
                                        ),
                                        in: 9...72
                                    )
                                    Button("A+") { controller.setSelectionFontSize(controller.selectionCurrentFontSize + 2) }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                }

                                Picker("", selection: Binding(
                                    get: { item.titleAlignment },
                                    set: { controller.setSelectionTitleAlignment($0) }
                                )) {
                                    Image(systemName: "text.alignleft").tag(TextAlignmentMode.left)
                                    Image(systemName: "text.aligncenter").tag(TextAlignmentMode.center)
                                    Image(systemName: "text.alignright").tag(TextAlignmentMode.right)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                            }
                        }

                        // Media quick actions
                        if isMedia {
                            HStack(spacing: 6) {
                                Button {
                                    controller.closeQuickEditor()
                                    controller.onRequestBeginCrop?()
                                } label: {
                                    Label(l10n.t("ctx.crop"), systemImage: "crop")
                                        .font(.system(size: 10.5))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button { controller.flipSelectionHorizontal() } label: {
                                    Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button { controller.flipSelectionVertical() } label: {
                                    Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button { controller.toggleSelectionGrayscale() } label: {
                                    Image(systemName: "circle.lefthalf.filled")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        // Quick Depth & Rotation
                        depthAndRotationSection(item)
                    } else {
                        // STYLE TAB: Shape geometry, Excalidraw sketch style, Stroke width, Hue picker (Fill/Stroke/Text), Fill opacity & Background image
                        if item.kind == .shape {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(l10n.t("palette.shape_kind"))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 4) {
                                    ForEach(ShapeKind.allCases, id: \.self) { kind in
                                        let active = item.shapeKind == kind
                                        Button {
                                            controller.setSelectionShapeKind(kind)
                                        } label: {
                                            Image(systemName: shapeIcon(kind))
                                                .font(.system(size: 13))
                                                .frame(maxWidth: .infinity, minHeight: 28)
                                                .foregroundStyle(active ? Color.pink : Color.primary)
                                                .background(active ? Color.pink.opacity(0.2) : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }

                        if isShapeOrFrame {
                            HStack(spacing: 6) {
                                Picker("", selection: Binding(
                                    get: { item.borderStyle },
                                    set: { controller.setSelectionConnectionStyle($0) }
                                )) {
                                    Text(l10n.t("arrow.solid")).tag(ConnectionLineStyle.solid)
                                    Text(l10n.t("arrow.dashed")).tag(ConnectionLineStyle.dashed)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()

                                Picker("", selection: Binding(
                                    get: { item.sketchStyle },
                                    set: { controller.setSelectionSketchStyle($0) }
                                )) {
                                    Text(l10n.t("sketch.clean")).tag(SketchStyle.clean)
                                    Text(l10n.t("sketch.sketchy")).tag(SketchStyle.sketchy)
                                    Text(l10n.t("sketch.rough")).tag(SketchStyle.rough)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                            }

                            if item.sketchStyle != .clean {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(l10n.t("sketch.intensity"))
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text("\(Int(round(item.sketchIntensity * 100)))%")
                                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                    }
                                    Slider(
                                        value: Binding(
                                            get: { item.sketchIntensity },
                                            set: { controller.setSelectionSketchIntensity($0, recordUndo: false) }
                                        ),
                                        in: 0.2...3.0
                                    )
                                }
                            }

                            if item.borderStyle == .dashed {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(l10n.t("dash.spacing"))
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text("\(Int(round(item.dashSpacing))) pt")
                                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                    }
                                    Slider(
                                        value: Binding(
                                            get: { item.dashSpacing },
                                            set: { controller.setSelectionDashSpacing($0, recordUndo: false) }
                                        ),
                                        in: 3...36
                                    )
                                }
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(l10n.t("inspector.stroke_width"))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("\(Int(round(controller.selectionCurrentStrokeWidth))) pt")
                                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                }
                                Slider(
                                    value: Binding(
                                        get: { controller.selectionCurrentStrokeWidth },
                                        set: { controller.setSelectionStrokeWidth($0, recordUndo: false) }
                                    ),
                                    in: 0.5...20.0
                                )
                            }
                        }

                        // Color target selector (Fill / Stroke / Text) + Modern Hue Color Picker
                        Picker("", selection: $colorTarget) {
                            if isShapeOrFrame {
                                Text(l10n.t("inspector.fill")).tag(ColorTarget.fill)
                            }
                            Text(l10n.t("qedit.stroke_short")).tag(ColorTarget.stroke)
                            if hasText {
                                Text(l10n.t("qedit.text_short")).tag(ColorTarget.text)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        ModernHueColorPicker(hex: Binding(
                            get: {
                                switch colorTarget {
                                case .fill: return item.colorHex
                                case .stroke: return item.strokeColorHex
                                case .text: return item.textColorHex
                                }
                            },
                            set: { newHex in
                                controller.updateItem(id: item.id, recordUndo: false) {
                                    switch colorTarget {
                                    case .fill: $0.colorHex = newHex
                                    case .stroke: $0.strokeColorHex = newHex
                                    case .text: $0.textColorHex = newHex
                                    }
                                }
                            }
                        ))

                        // Opacity (Fill opacity for shapes/frames + overall item opacity)
                        if isShapeOrFrame {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(l10n.t("inspector.fill_opacity"))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("\(Int(round(item.fillOpacity * 100)))%")
                                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                }
                                Slider(
                                    value: Binding(
                                        get: { item.fillOpacity },
                                        set: { controller.setSelectionFillOpacity($0, recordUndo: false) }
                                    ),
                                    in: 0.0...1.0
                                )
                            }

                            HStack(spacing: 6) {
                                Button(l10n.t("inspector.bg_image")) {
                                    let panel = NSOpenPanel()
                                    panel.allowedContentTypes = [.image]
                                    panel.allowsMultipleSelection = false
                                    if panel.runModal() == .OK, let url = panel.url {
                                        controller.setSelectionBackgroundImage(from: url)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                if item.backgroundImageFilename != nil {
                                    Button(l10n.t("inspector.bg_image_clear")) {
                                        controller.clearSelectionBackgroundImage()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(l10n.t("ctx.opacity"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(Int(round(item.opacity * 100)))%")
                                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            }
                            Slider(
                                value: Binding(
                                    get: { item.opacity },
                                    set: { val in controller.updateItem(id: item.id, recordUndo: false) { $0.opacity = val } }
                                ),
                                in: 0.1...1.0
                            )
                        }
                    }
                }
            }
            .frame(maxHeight: 410)

            Divider().opacity(0.25)

            // Footer quick actions
            HStack(spacing: 6) {
                Button { controller.toggleItemLocked(id: item.id) } label: {
                    Image(systemName: item.isLocked ? "lock.fill" : "lock.open")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button { controller.duplicateSelection() } label: {
                    Image(systemName: "plus.square.on.square")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Spacer()

                Button(role: .destructive) {
                    controller.closeQuickEditor()
                    controller.deleteSelection()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(12)
        .frame(width: 304)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.9))
        .shadow(color: Color.black.opacity(0.32), radius: 16, y: 6)
        .onAppear {
            tab = .content
            if item.kind == .plainText {
                colorTarget = .text
            } else if isShapeOrFrame {
                colorTarget = .fill
            } else {
                colorTarget = .stroke
            }
        }
    }

    private func depthAndRotationSection(_ item: BoardItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if controller.visibleLayerCount >= 2 {
                let maxRank = max(1, controller.visibleLayerCount - 1)
                let curRank = min(max(controller.selectionLayerRank, 0), maxRank)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(l10n.t("inspector.depth_slider"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(curRank + 1) / \(maxRank + 1)")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .contentTransition(.numericText())
                    }
                    Slider(
                        value: Binding(
                            get: { Double(curRank) },
                            set: { val in
                                withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                                    controller.setSelectionLayerRank(Int(round(val)), recordUndo: false)
                                }
                            }
                        ),
                        in: 0...Double(maxRank),
                        step: 1
                    )
                    .tint(Color.pink)
                }
            }

            HStack(spacing: 6) {
                Text("\(Int(round(item.rotationDegrees)))°")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("-90°") { controller.rotateSelection(byDegrees: -90) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Button("+90°") { controller.rotateSelection(byDegrees: 90) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                if abs(item.rotationDegrees) > 0.1 {
                    Button("0°") { controller.resetSelectionRotation() }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
            }
        }
    }

    private func connectionEditorCard(_ conn: BoardConnection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.pink)
                Text(l10n.t("qedit.arrow_title"))
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Button(l10n.t("editor.done")) {
                    controller.closeQuickEditor()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            }

            TextField(l10n.t("qedit.arrow_label_placeholder"), text: Binding(
                get: { conn.label },
                set: { val in controller.updateConnection(id: conn.id, recordUndo: false) { $0.label = val } }
            ))
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 11.5))

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(l10n.t("arrow.label_size"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(round(conn.labelFontSize))) pt")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                }
                Slider(
                    value: Binding(
                        get: { conn.labelFontSize },
                        set: { controller.setSelectionArrowLabelFontSize($0, recordUndo: false) }
                    ),
                    in: 8...48
                )
            }

            Picker("", selection: Binding(
                get: { conn.labelPlacement },
                set: { controller.setSelectionArrowLabelPlacement($0) }
            )) {
                Text(l10n.t("arrow.label_alongPath")).tag(ArrowLabelPlacement.alongPath)
                Text(l10n.t("arrow.label_abovePath")).tag(ArrowLabelPlacement.abovePath)
                Text(l10n.t("arrow.label_pill")).tag(ArrowLabelPlacement.pill)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Picker("", selection: Binding(
                get: { conn.curveStyle },
                set: { controller.setSelectionConnectionCurve($0) }
            )) {
                Text(l10n.t("arrow.curved")).tag(ConnectionCurveStyle.curved)
                Text(l10n.t("arrow.straight")).tag(ConnectionCurveStyle.straight)
                Text(l10n.t("arrow.elbow")).tag(ConnectionCurveStyle.elbow)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 6) {
                Picker("", selection: Binding(
                    get: { conn.style },
                    set: { controller.setSelectionConnectionStyle($0) }
                )) {
                    Text(l10n.t("arrow.solid")).tag(ConnectionLineStyle.solid)
                    Text(l10n.t("arrow.dashed")).tag(ConnectionLineStyle.dashed)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Picker("", selection: Binding(
                    get: { conn.sketchStyle },
                    set: { controller.setSelectionSketchStyle($0) }
                )) {
                    Text(l10n.t("sketch.clean")).tag(SketchStyle.clean)
                    Text(l10n.t("sketch.sketchy")).tag(SketchStyle.sketchy)
                    Text(l10n.t("sketch.rough")).tag(SketchStyle.rough)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            if conn.sketchStyle != .clean {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(l10n.t("sketch.intensity"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(round(conn.sketchIntensity * 100)))%")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    }
                    Slider(
                        value: Binding(
                            get: { conn.sketchIntensity },
                            set: { controller.setSelectionSketchIntensity($0, recordUndo: false) }
                        ),
                        in: 0.2...3.0
                    )
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(l10n.t("inspector.stroke_width"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(round(conn.lineWidth))) pt")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                }
                Slider(
                    value: Binding(
                        get: { conn.lineWidth },
                        set: { controller.setSelectionStrokeWidth($0, recordUndo: false) }
                    ),
                    in: 1...16
                )
            }

            if conn.style == .dashed {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(l10n.t("dash.spacing"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(round(conn.dashSpacing))) pt")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    }
                    Slider(
                        value: Binding(
                            get: { conn.dashSpacing },
                            set: { controller.setSelectionDashSpacing($0, recordUndo: false) }
                        ),
                        in: 3...32
                    )
                }
            }

            HStack(spacing: 6) {
                Picker("", selection: Binding(
                    get: { conn.startHead },
                    set: { controller.setSelectionConnectionHeads(start: $0) }
                )) {
                    Text("·").tag(ArrowHeadStyle.none)
                    Text("◀").tag(ArrowHeadStyle.arrow)
                    Text("●").tag(ArrowHeadStyle.dot)
                    Text("◆").tag(ArrowHeadStyle.diamond)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 68)

                Button {
                    controller.reverseSelectionConnections()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Picker("", selection: Binding(
                    get: { conn.endHead },
                    set: { controller.setSelectionConnectionHeads(end: $0) }
                )) {
                    Text("·").tag(ArrowHeadStyle.none)
                    Text("▶").tag(ArrowHeadStyle.arrow)
                    Text("●").tag(ArrowHeadStyle.dot)
                    Text("◆").tag(ArrowHeadStyle.diamond)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 68)
            }

            Picker("", selection: $arrowColorTarget) {
                Text(l10n.t("qedit.stroke_short")).tag(ColorTarget.stroke)
                Text(l10n.t("qedit.text_short")).tag(ColorTarget.text)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            ModernHueColorPicker(hex: Binding(
                get: {
                    arrowColorTarget == .text
                        ? (conn.labelColorHex ?? conn.colorHex)
                        : conn.colorHex
                },
                set: { newHex in
                    if arrowColorTarget == .text {
                        controller.setSelectionArrowLabelColor(newHex)
                    } else {
                        controller.setSelectionStrokeColor(newHex)
                    }
                }
            ))

            HStack {
                Button { controller.sendSelectionToBack() } label: {
                    Image(systemName: "square.2.layers.3d.bottom.filled")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help(l10n.t("ctx.send_back"))

                Button { controller.sendSelectionBackward() } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help(l10n.t("ctx.send_backward"))

                Button { controller.bringSelectionForward() } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help(l10n.t("ctx.bring_forward"))

                Button { controller.bringSelectionToFront() } label: {
                    Image(systemName: "square.2.layers.3d.top.filled")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help(l10n.t("ctx.bring_front"))

                Spacer()
                Button(role: .destructive) {
                    controller.closeQuickEditor()
                    controller.deleteSelection()
                } label: {
                    Label(l10n.t("ctx.delete"), systemImage: "trash")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(12)
        .frame(width: 304)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.9))
        .shadow(color: Color.black.opacity(0.32), radius: 16, y: 6)
    }

    private func strokeEditorCard(_ stroke: InkStroke) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color(nsColor: AguacatePalette.nsColor(fromHex: stroke.colorHex)))
                    .frame(width: 9, height: 9)
                Text(l10n.t("qedit.stroke_title"))
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Button(l10n.t("editor.done")) {
                    controller.closeQuickEditor()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(l10n.t("qedit.stroke_text_placeholder"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                TextEditor(text: Binding(
                    get: { stroke.label },
                    set: { val in
                        controller.updateStroke(id: stroke.id, recordUndo: false) { $0.label = val }
                    }
                ))
                .font(.system(size: 12))
                .frame(height: 58)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
            }

            HStack(spacing: 6) {
                Text(l10n.t("inspector.text_size"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { stroke.labelFontSize },
                        set: { controller.setSelectionFontSize($0, recordUndo: false) }
                    ),
                    in: 9...64
                )
                Text("\(Int(round(stroke.labelFontSize)))pt")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .frame(minWidth: 28)
            }

            HStack(spacing: 6) {
                Picker("", selection: Binding(
                    get: { stroke.borderStyle },
                    set: { controller.setSelectionConnectionStyle($0) }
                )) {
                    Text(l10n.t("arrow.solid")).tag(ConnectionLineStyle.solid)
                    Text(l10n.t("arrow.dashed")).tag(ConnectionLineStyle.dashed)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Picker("", selection: Binding(
                    get: { stroke.sketchStyle },
                    set: { controller.setSelectionSketchStyle($0) }
                )) {
                    Text(l10n.t("sketch.clean")).tag(SketchStyle.clean)
                    Text(l10n.t("sketch.sketchy")).tag(SketchStyle.sketchy)
                    Text(l10n.t("sketch.rough")).tag(SketchStyle.rough)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            if stroke.sketchStyle != .clean {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(l10n.t("sketch.intensity"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(round(stroke.sketchIntensity * 100)))%")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    }
                    Slider(
                        value: Binding(
                            get: { stroke.sketchIntensity },
                            set: { controller.setSelectionSketchIntensity($0, recordUndo: false) }
                        ),
                        in: 0.2...3.0
                    )
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(l10n.t("inspector.stroke_width"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(round(stroke.baseWidth))) pt")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                }
                Slider(
                    value: Binding(
                        get: { stroke.baseWidth },
                        set: { controller.setSelectionStrokeWidth($0, recordUndo: false) }
                    ),
                    in: 1...24
                )
            }

            Picker("", selection: $colorTarget) {
                Text(l10n.t("inspector.fill")).tag(ColorTarget.fill)
                Text(l10n.t("qedit.stroke_short")).tag(ColorTarget.stroke)
                Text(l10n.t("qedit.text_short")).tag(ColorTarget.text)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            ModernHueColorPicker(hex: Binding(
                get: {
                    switch colorTarget {
                    case .fill: return stroke.fillColorHex ?? stroke.colorHex
                    case .stroke: return stroke.colorHex
                    case .text: return stroke.labelColorHex ?? "#F3F5F9"
                    }
                },
                set: { newHex in
                    switch colorTarget {
                    case .fill:
                        controller.setSelectedStrokeFill(colorHex: newHex, recordUndo: false)
                    case .stroke:
                        controller.setSelectionStrokeColor(newHex)
                    case .text:
                        controller.setSelectionTextColor(newHex)
                    }
                }
            ))

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(l10n.t("inspector.fill_opacity"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(round(stroke.fillOpacity * 100)))%")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                }
                Slider(
                    value: Binding(
                        get: { stroke.fillOpacity },
                        set: { controller.setSelectedStrokeFillOpacity($0, recordUndo: false) }
                    ),
                    in: 0.0...1.0
                )
            }

            HStack {
                Button { controller.sendSelectionToBack() } label: {
                    Image(systemName: "square.2.layers.3d.bottom.filled")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help(l10n.t("ctx.send_back"))

                Button { controller.sendSelectionBackward() } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help(l10n.t("ctx.send_backward"))

                Button { controller.bringSelectionForward() } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help(l10n.t("ctx.bring_forward"))

                Button { controller.bringSelectionToFront() } label: {
                    Image(systemName: "square.2.layers.3d.top.filled")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help(l10n.t("ctx.bring_front"))

                Spacer()
                Button(role: .destructive) {
                    controller.closeQuickEditor()
                    controller.deleteSelection()
                } label: {
                    Label(l10n.t("ctx.delete"), systemImage: "trash")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(12)
        .frame(width: 304)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.9))
        .shadow(color: Color.black.opacity(0.32), radius: 16, y: 6)
    }

    private func shapeIcon(_ kind: ShapeKind) -> String {
        switch kind {
        case .roundedRect: return "app"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .diamond: return "diamond"
        case .pill: return "capsule"
        }
    }
}

// MARK: - Bottom Center Tool Dock + Discreet Color Palette

public struct BottomToolDockHUD: View {
    @ObservedObject var controller: BoardController
    @ObservedObject var l10n: L10n = .shared

    @State private var showPalettePopover = false
    @State private var showShapePicker = false
    @State private var showArrowPicker = false
    @State private var showPenPicker = false

    public init(controller: BoardController) {
        self.controller = controller
    }

    public var body: some View {
        HStack(spacing: 3) {
            toolButton(.select, icon: "cursorarrow", tip: l10n.t("tool.select"))
            toolButton(.hand, icon: "hand.raised", tip: l10n.t("tool.hand"))
            Divider().frame(height: 18).opacity(0.3).padding(.horizontal, 2)

            // Pen, Eraser & Fill Bucket tools (options remain permanently visible in the bar above the dock)
            toolButton(.pen, icon: "paintbrush.pointed", tip: l10n.t("tool.pen"))
            toolButton(.eraser, icon: "eraser", tip: l10n.t("tool.eraser"))
            toolButton(.fillBucket, icon: "drop.fill", tip: l10n.t("tool.fill_bucket"))

            // Arrow tool with line style & bidirectional dropdown
            Button {
                if controller.activeTool == .arrow {
                    showArrowPicker.toggle()
                } else {
                    controller.activeTool = .arrow
                }
            } label: {
                toolLabel(icon: "arrow.up.right", selected: controller.activeTool == .arrow, hasDropdown: true)
            }
            .buttonStyle(.plain)
            .help(l10n.t("tool.arrow"))
            .popover(isPresented: $showArrowPicker, arrowEdge: .top) {
                arrowQuickPopover
            }

            toolButton(.frame, icon: "rectangle.dashed", tip: l10n.t("tool.frame"))

            // Smart Shape tool: clicking opens visual shape selector dropdown directly
            Button {
                controller.activeTool = .shape
                showShapePicker.toggle()
            } label: {
                toolLabel(icon: shapeSymbol(for: controller.activeShapeKind), selected: controller.activeTool == .shape, hasDropdown: true)
            }
            .buttonStyle(.plain)
            .help(l10n.t("tool.shape"))
            .popover(isPresented: $showShapePicker, arrowEdge: .top) {
                shapePickerPopover
            }

            toolButton(.plainText, icon: "textformat", tip: l10n.t("tool.plaintext"))
            toolButton(.markdown, icon: "doc.text", tip: l10n.t("tool.markdown"))
            toolButton(.code, icon: "chevron.left.forwardslash.chevron.right", tip: l10n.t("tool.code"))
            toolButton(.webLink, icon: "globe", tip: l10n.t("tool.weblink"))

            Divider().frame(height: 18).opacity(0.3).padding(.horizontal, 2)

            Button {
                showPalettePopover.toggle()
            } label: {
                Circle()
                    .fill(Color(nsColor: AguacatePalette.nsColor(fromHex: controller.activeColorHex)))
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
        .onChange(of: controller.dismissPopoversToken) { _, _ in
            showPalettePopover = false
            showShapePicker = false
            showArrowPicker = false
            showPenPicker = false
        }
    }

    private func toolButton(_ tool: CanvasTool, icon: String, tip: String) -> some View {
        let selected = controller.activeTool == tool
        return Button {
            controller.activeTool = tool
        } label: {
            toolLabel(icon: icon, selected: selected, hasDropdown: false)
        }
        .buttonStyle(.plain)
        .help(tip)
    }

    private func toolLabel(icon: String, selected: Bool, hasDropdown: Bool) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.82))
                .frame(width: 28, height: 26)
            if hasDropdown {
                Image(systemName: "chevron.up")
                    .font(.system(size: 6, weight: .bold))
                    .foregroundStyle(selected ? Color.pink : Color.secondary.opacity(0.7))
                    .padding(.trailing, 2)
                    .padding(.bottom, 2)
            }
        }
        .background(
            selected ? Color(nsColor: AguacatePalette.nsColor(fromHex: "#F48FB1")).opacity(0.32) : Color.clear,
            in: RoundedRectangle(cornerRadius: 7)
        )
        .contentShape(Rectangle())
    }

    private func shapeSymbol(for kind: ShapeKind) -> String {
        switch kind {
        case .roundedRect: return "app"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .diamond: return "diamond"
        case .pill: return "capsule"
        }
    }

    private var shapePickerPopover: some View {
        let options: [(ShapeKind, String, String)] = [
            (.roundedRect, "app", l10n.t("shape.rounded")),
            (.rectangle, "rectangle", l10n.t("shape.rectangle")),
            (.ellipse, "circle", l10n.t("shape.ellipse")),
            (.diamond, "diamond", l10n.t("shape.diamond")),
            (.pill, "capsule", l10n.t("shape.pill"))
        ]
        return VStack(alignment: .leading, spacing: 6) {
            Text(l10n.t("palette.shape_kind"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 5) {
                ForEach(options, id: \.0) { kind, icon, label in
                    let active = controller.activeShapeKind == kind
                    Button {
                        controller.setSelectionShapeKind(kind)
                        controller.activeTool = .shape
                        showShapePicker = false
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: icon)
                                .font(.system(size: 15, weight: active ? .semibold : .regular))
                            Text(label)
                                .font(.system(size: 9))
                                .lineLimit(1)
                        }
                        .frame(width: 48, height: 42)
                        .foregroundStyle(active ? Color.pink : Color.primary)
                        .background(active ? Color.pink.opacity(0.18) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(10)
    }

    private var arrowQuickPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(l10n.t("arrow.curve"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 5) {
                curvePill(.curved, icon: "scribble.variable", title: l10n.t("arrow.curved"))
                curvePill(.straight, icon: "line.diagonal", title: l10n.t("arrow.straight"))
                curvePill(.elbow, icon: "arrow.turn.down.right", title: l10n.t("arrow.elbow"))
            }

            Text(l10n.t("arrow.style"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 5) {
                Button {
                    controller.setSelectionConnectionStyle(.solid, bidirectional: false)
                    showArrowPicker = false
                } label: {
                    Label(l10n.t("arrow.solid"), systemImage: "arrow.right")
                        .font(.system(size: 10.5))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(controller.activeConnectionStyle == .solid && !controller.activeConnectionBidirectional ? Color.pink.opacity(0.2) : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)

                Button {
                    controller.setSelectionConnectionStyle(.dashed, bidirectional: false)
                    showArrowPicker = false
                } label: {
                    Label(l10n.t("arrow.dashed"), systemImage: "arrow.right.to.line")
                        .font(.system(size: 10.5))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(controller.activeConnectionStyle == .dashed ? Color.pink.opacity(0.2) : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)

                Button {
                    controller.setSelectionConnectionStyle(controller.activeConnectionStyle, bidirectional: !controller.activeConnectionBidirectional)
                    showArrowPicker = false
                } label: {
                    Label(l10n.t("arrow.both"), systemImage: "arrow.left.and.right")
                        .font(.system(size: 10.5))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(controller.activeConnectionBidirectional ? Color.pink.opacity(0.2) : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
    }

    private func curvePill(_ curve: ConnectionCurveStyle, icon: String, title: String) -> some View {
        let active = controller.activeConnectionCurve == curve
        return Button {
            controller.setSelectionConnectionCurve(curve)
            showArrowPicker = false
        } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 10.5))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(active ? Color.pink.opacity(0.2) : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                .foregroundStyle(active ? Color.pink : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private var penQuickPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(l10n.t("palette.stroke_width"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach([2.0, 4.0, 7.0, 12.0], id: \.self) { w in
                    let active = abs(controller.activeStrokeWidth - w) < 0.8
                    Button {
                        controller.activeStrokeWidth = w
                        showPenPicker = false
                    } label: {
                        VStack(spacing: 4) {
                            Circle()
                                .fill(Color(nsColor: AguacatePalette.nsColor(fromHex: controller.activeColorHex)))
                                .frame(width: min(16, max(4, w * 1.2)), height: min(16, max(4, w * 1.2)))
                            Text("\(Int(w))pt")
                                .font(.system(size: 9).monospacedDigit())
                        }
                        .frame(width: 38, height: 36)
                        .background(active ? Color.pink.opacity(0.2) : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(10)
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

            ModernHueColorPicker(
                hex: Binding(
                    get: { controller.activeColorHex },
                    set: { controller.activeColorHex = $0 }
                )
            )

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 7), count: 6), spacing: 7) {
                ForEach(AguacatePalette.swatches, id: \.self) { hex in
                    let selected = controller.activeColorHex.lowercased() == hex.lowercased()
                    Button {
                        controller.activeColorHex = hex
                    } label: {
                        Circle()
                            .fill(Color(nsColor: AguacatePalette.nsColor(fromHex: hex)))
                            .frame(width: 20, height: 20)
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
                    in: 1.5...18.0
                )
            }

            HStack {
                Text(l10n.t("sketch.title"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: Binding(
                    get: { controller.activeSketchStyle },
                    set: { controller.setSelectionSketchStyle($0) }
                )) {
                    Text(l10n.t("sketch.clean")).tag(SketchStyle.clean)
                    Text(l10n.t("sketch.sketchy")).tag(SketchStyle.sketchy)
                    Text(l10n.t("sketch.rough")).tag(SketchStyle.rough)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 155)
            }

            if controller.activeSketchStyle != .clean {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(l10n.t("sketch.intensity"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(round(controller.activeSketchIntensity * 100)))%")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    }
                    Slider(
                        value: Binding(
                            get: { controller.activeSketchIntensity },
                            set: { controller.setSelectionSketchIntensity($0, recordUndo: false) }
                        ),
                        in: 0.2...3.0
                    )
                }
            }
        }
        .padding(12)
        .frame(width: 244)
    }
}

// MARK: - Modern 2D Saturation/Brightness + Rainbow Hue Color Picker

public struct ModernHueColorPicker: View {
    @Binding var hex: String

    @State private var hue: Double = 0.94
    @State private var saturation: Double = 0.42
    @State private var brightness: Double = 0.96
    @State private var hexDraft: String = "#F48FB1"

    public init(hex: Binding<String>) {
        self._hex = hex
    }

    public var body: some View {
        VStack(spacing: 8) {
            // 2D Saturation (X) x Brightness (Y) field
            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                let h = max(geo.size.height, 1)
                ZStack {
                    Color(hue: hue, saturation: 1, brightness: 1)
                    LinearGradient(colors: [.white, .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)

                    Circle()
                        .strokeBorder(Color.white, lineWidth: 2)
                        .background(Circle().fill(Color(hue: hue, saturation: saturation, brightness: brightness)))
                        .frame(width: 13, height: 13)
                        .shadow(color: .black.opacity(0.45), radius: 2)
                        .position(x: saturation * w, y: (1.0 - brightness) * h)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            saturation = min(max(value.location.x / w, 0), 1)
                            brightness = min(max(1.0 - (value.location.y / h), 0), 1)
                            pushHSBToHex()
                        }
                )
            }
            .frame(height: 112)

            // Rainbow Hue Slider Bar
            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                let rainbow = LinearGradient(
                    colors: stride(from: 0.0, through: 1.0, by: 0.1).map { Color(hue: $0, saturation: 1, brightness: 1) },
                    startPoint: .leading,
                    endPoint: .trailing
                )
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(rainbow)
                        .frame(height: 11)
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.7))
                    Circle()
                        .fill(Color(hue: hue, saturation: 1, brightness: 1))
                        .frame(width: 15, height: 15)
                        .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
                        .shadow(color: .black.opacity(0.4), radius: 2)
                        .offset(x: min(max(hue * (w - 15), 0), w - 15))
                }
                .frame(height: 16)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            hue = min(max(value.location.x / w, 0), 1)
                            pushHSBToHex()
                        }
                )
            }
            .frame(height: 16)

            // Live swatch + editable #HEX field
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(nsColor: AguacatePalette.nsColor(fromHex: hex)))
                    .frame(width: 24, height: 22)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.white.opacity(0.25), lineWidth: 0.8))
                TextField("#HEX", text: $hexDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .onSubmit { applyHexDraft() }
            }
        }
        .onAppear { syncFromHex(hex) }
        .onChange(of: hex) { _, newVal in
            if newVal.uppercased() != hexDraft.uppercased() {
                syncFromHex(newVal)
            }
        }
    }

    private func syncFromHex(_ value: String) {
        let ns = AguacatePalette.nsColor(fromHex: value).usingColorSpace(.deviceRGB) ?? .systemPink
        var h: CGFloat = 0
        var s: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 1
        ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        hue = Double(h)
        saturation = Double(s)
        brightness = Double(b)
        hexDraft = value.uppercased()
    }

    private func pushHSBToHex() {
        let ns = NSColor(calibratedHue: CGFloat(hue), saturation: CGFloat(saturation), brightness: CGFloat(brightness), alpha: 1.0)
        let newHex = AguacatePalette.hexString(from: ns)
        hexDraft = newHex
        hex = newHex
    }

    private func applyHexDraft() {
        var cleaned = hexDraft.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !cleaned.hasPrefix("#") { cleaned = "#" + cleaned }
        guard cleaned.count == 7 else { return }
        hex = cleaned
        syncFromHex(cleaned)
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
