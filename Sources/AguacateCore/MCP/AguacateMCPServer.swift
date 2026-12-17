import Foundation

/// Built-in zero-dependency Model Context Protocol (MCP) server speaking JSON-RPC 2.0 over stdio.
/// Allows AI agents and LLMs to inspect, populate, connect, and organize Aguacate boards live.
public final class AguacateMCPServer: @unchecked Sendable {
    private let store: ProjectStore
    private let pluginManager: PluginManager
    private let backpackStore: BackpackStore

    public init(
        store: ProjectStore = ProjectStore(),
        pluginManager: PluginManager = PluginManager(),
        backpackStore: BackpackStore = BackpackStore()
    ) {
        self.store = store
        self.pluginManager = pluginManager
        self.backpackStore = backpackStore
    }

    /// Runs the blocking newline-delimited JSON-RPC 2.0 loop on stdin/stdout.
    public func runStdioLoop() {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let response = handleRawJSON(trimmed) {
                FileHandle.standardOutput.write(Data((response + "\n").utf8))
            }
        }
    }

    public func handleRawJSON(_ jsonLine: String) -> String? {
        guard let data = jsonLine.data(using: .utf8),
              let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return encodeJSON(errorResponse(id: NSNull(), code: -32700, message: "Parse error"))
        }

        let id = req["id"]
        let method = (req["method"] as? String) ?? ""
        let params = (req["params"] as? [String: Any]) ?? [:]

        // Notifications have no `id` and expect no reply.
        if id == nil {
            return nil
        }

        let reply: [String: Any]
        switch method {
        case "initialize":
            reply = successResponse(id: id!, result: [
                "protocolVersion": "2024-11-05",
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "aguacate", "version": "1.0.0"]
            ])

        case "ping":
            reply = successResponse(id: id!, result: [:])

        case "tools/list":
            reply = successResponse(id: id!, result: ["tools": Self.toolSchemas()])

        case "tools/call":
            let toolName = (params["name"] as? String) ?? ""
            let args = (params["arguments"] as? [String: Any]) ?? [:]
            let toolOutcome = executeTool(name: toolName, args: args)
            reply = successResponse(id: id!, result: [
                "content": [["type": "text", "text": toolOutcome.text]],
                "isError": toolOutcome.isError
            ])

        default:
            reply = errorResponse(id: id!, code: -32601, message: "Method not found: \(method)")
        }

        return encodeJSON(reply)
    }

    // MARK: - Tool Dispatch

    private func executeTool(name: String, args: [String: Any]) -> (text: String, isError: Bool) {
        switch name {
        case "list_projects":
            let list = store.listProjects().map { p in
                ["id": p.id, "name": p.name, "itemCount": p.itemCount] as [String: Any]
            }
            return (encodeJSON(["projects": list]), false)

        case "create_project":
            let title = (args["name"] as? String) ?? "Untitled Board"
            let bgHex = (args["backgroundColorHex"] as? String) ?? "#141720"
            let opacity = (args["backgroundOpacity"] as? Double) ?? 0.96
            let gridRaw = (args["gridStyle"] as? String) ?? "dots"
            let grid = CanvasGridStyle(rawValue: gridRaw) ?? .dots
            let created = store.createProject(
                name: title,
                backgroundColorHex: bgHex,
                backgroundOpacity: opacity,
                gridStyle: grid,
                notifyExternal: true
            )
            return (encodeJSON(["id": created.id, "name": created.name]), false)

        case "get_board":
            guard let project = resolveProject(args: args) else {
                return ("Project not found.", true)
            }
            let items = project.items.map { item -> [String: Any] in
                let grid = item.gridMetadata(cellSize: project.gridCellSize)
                return [
                    "id": item.id,
                    "kind": item.kind.rawValue,
                    "x": item.x,
                    "y": item.y,
                    "width": item.width,
                    "height": item.height,
                    "rotationDegrees": item.rotationDegrees,
                    "zIndex": item.zIndex,
                    "isHidden": item.isHidden,
                    "isLocked": item.isLocked,
                    "groupID": item.groupID ?? "",
                    "groupName": item.groupName ?? "",
                    "grid": [
                        "cell": grid.cell,
                        "col": grid.col,
                        "row": grid.row,
                        "colSpan": grid.colSpan,
                        "rowSpan": grid.rowSpan,
                        "span": grid.spanLabel,
                        "cellSize": grid.cellSize
                    ],
                    "title": item.title,
                    "textContent": item.textContent,
                    "urlString": item.urlString ?? "",
                    "colorHex": item.strokeColorHex
                ]
            }
            let conns = project.connections.map { c -> [String: Any] in
                [
                    "id": c.id,
                    "fromItemID": c.fromItemID ?? "",
                    "toItemID": c.toItemID ?? "",
                    "label": c.label,
                    "colorHex": c.colorHex
                ]
            }
            return (encodeJSON([
                "id": project.id,
                "name": project.name,
                "gridCellSize": project.gridCellSize,
                "items": items,
                "connections": conns
            ]), false)

        case "add_item":
            guard var project = resolveProject(args: args) else {
                return ("Project not found.", true)
            }
            let kindRaw = (args["kind"] as? String) ?? "markdown"
            guard let kind = BoardItemKind(rawValue: kindRaw) else {
                return ("Unsupported item kind: \(kindRaw)", true)
            }
            var x = (args["x"] as? Double) ?? 100
            var y = (args["y"] as? Double) ?? 100
            if let cellStr = args["gridCell"] as? String,
               let cellPt = GridCoordinateMetadata.parseCell(cellStr, cellSize: project.gridCellSize) {
                x = Double(cellPt.x)
                y = Double(cellPt.y)
            }
            let width = (args["width"] as? Double) ?? (kind == .frame ? 420 : 280)
            let height = (args["height"] as? Double) ?? (kind == .frame ? 300 : 150)
            let rotation = (args["rotationDegrees"] as? Double) ?? 0
            let title = (args["title"] as? String) ?? ""
            let text = (args["textContent"] as? String) ?? ""
            let color = (args["colorHex"] as? String) ?? "#F48FB1"
            let codeLang = (args["codeLanguage"] as? String) ?? "swift"
            let urlStr = args["urlString"] as? String
            let embed = (args["isWebEmbedActive"] as? Bool) ?? false
            let shapeRaw = (args["shapeKind"] as? String) ?? "roundedRect"
            let shape = ShapeKind(rawValue: shapeRaw) ?? .roundedRect
            let groupID = args["groupID"] as? String
            let groupName = args["groupName"] as? String

            var mediaFile: String?
            if let filePath = args["filePath"] as? String, FileManager.default.fileExists(atPath: filePath) {
                mediaFile = try? store.importAsset(from: URL(fileURLWithPath: filePath), intoProjectID: project.id)
            }

            let z = (args["zIndex"] as? Int) ?? (kind == .frame
                ? (project.items.map(\.zIndex).min() ?? 0) - 1
                : (project.items.map(\.zIndex).max() ?? 0) + 1)

            let item = BoardItem(
                kind: kind,
                x: x,
                y: y,
                width: width,
                height: height,
                rotationDegrees: rotation,
                zIndex: z,
                colorHex: kind == .frame ? color : (kind == .code ? "#171B26" : "#1C212E"),
                strokeColorHex: color,
                title: title,
                textContent: text,
                codeLanguage: codeLang,
                shapeKind: shape,
                mediaAssetFilename: mediaFile,
                urlString: urlStr,
                isWebEmbedActive: embed,
                groupID: groupID,
                groupName: groupName
            )
            project.items.append(item)
            store.saveProject(project, notifyExternal: true)
            let grid = item.gridMetadata(cellSize: project.gridCellSize)
            return (encodeJSON(["itemID": item.id, "projectID": project.id, "gridCell": grid.cell]), false)

        case "update_item":
            guard var project = resolveProject(args: args),
                  let itemID = args["itemID"] as? String,
                  let idx = project.items.firstIndex(where: { $0.id == itemID }) else {
                return ("Project or item not found.", true)
            }
            if let cellStr = args["gridCell"] as? String,
               let cellPt = GridCoordinateMetadata.parseCell(cellStr, cellSize: project.gridCellSize) {
                project.items[idx].x = Double(cellPt.x)
                project.items[idx].y = Double(cellPt.y)
            }
            if let x = args["x"] as? Double { project.items[idx].x = x }
            if let y = args["y"] as? Double { project.items[idx].y = y }
            if let w = args["width"] as? Double { project.items[idx].width = max(40, w) }
            if let h = args["height"] as? Double { project.items[idx].height = max(32, h) }
            if let rot = args["rotationDegrees"] as? Double { project.items[idx].rotationDegrees = BoardLayoutEngine.normalizeAngle(rot) }
            if let z = args["zIndex"] as? Int { project.items[idx].zIndex = z }
            if let hidden = args["isHidden"] as? Bool { project.items[idx].isHidden = hidden }
            if let gid = args["groupID"] as? String { project.items[idx].groupID = gid.isEmpty ? nil : gid }
            if let gname = args["groupName"] as? String { project.items[idx].groupName = gname.isEmpty ? nil : gname }
            if let t = args["title"] as? String { project.items[idx].title = t }
            if let body = args["textContent"] as? String { project.items[idx].textContent = body }
            if let hex = args["colorHex"] as? String { project.items[idx].strokeColorHex = hex }
            if let embed = args["isWebEmbedActive"] as? Bool { project.items[idx].isWebEmbedActive = embed }
            store.saveProject(project, notifyExternal: true)
            let grid = project.items[idx].gridMetadata(cellSize: project.gridCellSize)
            return (encodeJSON(["updated": itemID, "gridCell": grid.cell]), false)

        case "delete_item":
            guard var project = resolveProject(args: args),
                  let itemID = args["itemID"] as? String else {
                return ("Project or itemID missing.", true)
            }
            project.items.removeAll { $0.id == itemID }
            project.connections.removeAll { $0.fromItemID == itemID || $0.toItemID == itemID }
            store.saveProject(project, notifyExternal: true)
            return (encodeJSON(["deleted": itemID]), false)

        case "connect_items":
            guard var project = resolveProject(args: args),
                  let fromID = args["fromItemID"] as? String,
                  let toID = args["toItemID"] as? String else {
                return ("Project, fromItemID, or toItemID missing.", true)
            }
            let conn = BoardConnection(
                fromItemID: fromID,
                toItemID: toID,
                colorHex: (args["colorHex"] as? String) ?? "#F48FB1",
                lineWidth: (args["lineWidth"] as? Double) ?? 2.5,
                style: ConnectionLineStyle(rawValue: (args["style"] as? String) ?? "solid") ?? .solid,
                label: (args["label"] as? String) ?? ""
            )
            project.connections.append(conn)
            store.saveProject(project, notifyExternal: true)
            return (encodeJSON(["connectionID": conn.id]), false)

        case "clear_board":
            guard var project = resolveProject(args: args) else {
                return ("Project not found.", true)
            }
            project.items.removeAll()
            project.connections.removeAll()
            project.strokes.removeAll()
            store.saveProject(project, notifyExternal: true)
            return (encodeJSON(["cleared": project.id]), false)

        case "arrange_items":
            guard var project = resolveProject(args: args) else {
                return ("Project not found.", true)
            }
            let modeRaw = (args["mode"] as? String) ?? "packOptimal"
            guard let mode = BoardArrangement(rawValue: modeRaw) else {
                return ("Invalid arrange mode: \(modeRaw)", true)
            }
            let targetIDs = (args["itemIDs"] as? [String]).map { Set($0) }
            let targets = project.items.filter { item in
                guard !item.isLocked && !item.isHidden else { return false }
                return targetIDs?.contains(item.id) ?? true
            }
            let updates = BoardLayoutEngine.arrange(targets, mode: mode)
            for idx in project.items.indices {
                if let rect = updates[project.items[idx].id] {
                    project.items[idx].frame = rect
                }
            }
            store.saveProject(project, notifyExternal: true)
            return (encodeJSON(["arranged": updates.count, "mode": modeRaw]), false)

        case "list_plugins":
            let list = pluginManager.discoverPlugins().map { p -> [String: Any] in
                [
                    "id": p.id,
                    "name": p.manifest.name,
                    "version": p.manifest.version,
                    "description": p.manifest.description,
                    "commands": p.manifest.commands.map { ["id": $0.id, "title": $0.title, "kind": $0.kind.rawValue] }
                ]
            }
            return (encodeJSON(["plugins": list, "directory": pluginManager.pluginsDirectory.path]), false)

        case "run_plugin":
            guard var project = resolveProject(args: args),
                  let pluginID = args["pluginID"] as? String,
                  let commandID = args["commandID"] as? String else {
                return ("Project, pluginID, or commandID missing.", true)
            }
            guard let plugin = pluginManager.discoverPlugins().first(where: { $0.id == pluginID }),
                  let cmd = plugin.manifest.commands.first(where: { $0.id == commandID }) else {
                return ("Plugin or command not found.", true)
            }
            let selIDs = Set((args["selectedItemIDs"] as? [String]) ?? [])
            let outcome = pluginManager.execute(plugin: plugin, command: cmd, project: project, selectedItemIDs: selIDs)
            if let patch = outcome.patch {
                for spec in patch.addItems ?? [] {
                    let kind = spec.kind ?? .markdown
                    var x = spec.x ?? 120
                    var y = spec.y ?? 120
                    if let cell = spec.gridCell, let pt = GridCoordinateMetadata.parseCell(cell, cellSize: project.gridCellSize) {
                        x = Double(pt.x)
                        y = Double(pt.y)
                    }
                    let color = spec.colorHex ?? "#F48FB1"
                    let z = (project.items.map(\.zIndex).max() ?? 0) + 1
                    project.items.append(BoardItem(
                        kind: kind,
                        x: x,
                        y: y,
                        width: spec.width ?? 280,
                        height: spec.height ?? 160,
                        zIndex: z,
                        colorHex: kind == .frame ? color : "#1C212E",
                        strokeColorHex: color,
                        title: spec.title ?? "",
                        textContent: spec.textContent ?? "",
                        codeLanguage: spec.codeLanguage ?? "swift",
                        urlString: spec.urlString
                    ))
                }
                for spec in patch.addConnections ?? [] {
                    project.connections.append(BoardConnection(
                        fromItemID: spec.fromItemID,
                        toItemID: spec.toItemID,
                        colorHex: spec.colorHex ?? "#F48FB1",
                        label: spec.label ?? ""
                    ))
                }
                store.saveProject(project, notifyExternal: true)
            }
            return (encodeJSON(["success": outcome.success, "message": outcome.message]), !outcome.success)

        case "list_backpack":
            let assets = backpackStore.loadAssets().map { a -> [String: Any] in
                [
                    "id": a.id,
                    "kind": a.kind.rawValue,
                    "title": a.title,
                    "urlString": a.urlString ?? "",
                    "filename": a.filename ?? ""
                ]
            }
            return (encodeJSON(["assets": assets]), false)

        case "add_to_backpack":
            if let filePath = args["filePath"] as? String, FileManager.default.fileExists(atPath: filePath) {
                let url = URL(fileURLWithPath: filePath)
                let kind = MediaClassifier.classify(url: url) ?? .image
                if let asset = try? backpackStore.addFile(url, kind: kind) {
                    return (encodeJSON(["assetID": asset.id, "title": asset.title]), false)
                }
                return ("Failed to add file to backpack.", true)
            }
            if let urlStr = args["urlString"] as? String, !urlStr.isEmpty {
                let asset = backpackStore.addURL(urlStr, title: args["title"] as? String)
                return (encodeJSON(["assetID": asset.id, "title": asset.title]), false)
            }
            if let text = args["textContent"] as? String, !text.isEmpty {
                let asset = backpackStore.addTextNote(text, title: (args["title"] as? String) ?? "Note")
                return (encodeJSON(["assetID": asset.id, "title": asset.title]), false)
            }
            return ("Provide filePath, urlString, or textContent.", true)

        default:
            return ("Unknown tool: \(name)", true)
        }
    }

    private func resolveProject(args: [String: Any]) -> BoardProject? {
        if let id = args["projectID"] as? String, let p = store.loadProject(id: id) {
            return p
        }
        if let name = args["projectName"] as? String,
           let match = store.listProjects().first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }),
           let p = store.loadProject(id: match.id) {
            return p
        }
        if let activeID = store.loadPreferences().activeProjectID,
           let p = store.loadProject(id: activeID) {
            return p
        }
        if let first = store.listProjects().first {
            return store.loadProject(id: first.id)
        }
        return nil
    }

    private static func toolSchemas() -> [[String: Any]] {
        [
            [
                "name": "list_projects",
                "description": "List all Aguacate infinite canvas projects.",
                "inputSchema": ["type": "object", "properties": [:]]
            ],
            [
                "name": "create_project",
                "description": "Create a new Aguacate board project with optional background color, opacity, and grid.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "name": ["type": "string"],
                        "backgroundColorHex": ["type": "string"],
                        "backgroundOpacity": ["type": "number"],
                        "gridStyle": ["type": "string", "enum": ["dots", "lines", "none"]]
                    ],
                    "required": ["name"]
                ]
            ],
            [
                "name": "get_board",
                "description": "Read all items and diagram connections on an Aguacate project board.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "projectID": ["type": "string"],
                        "projectName": ["type": "string"]
                    ]
                ]
            ],
            [
                "name": "add_item",
                "description": "Add a markdown note, code block, web link (or iframe embed), shape, frame, or local media file to an Aguacate board.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "projectID": ["type": "string"],
                        "projectName": ["type": "string"],
                        "kind": ["type": "string", "enum": ["plainText", "markdown", "code", "webLink", "shape", "frame", "image", "gif", "video", "model3D"]],
                        "x": ["type": "number"],
                        "y": ["type": "number"],
                        "gridCell": ["type": "string", "description": "Optional spreadsheet-style cell coordinate such as A1, C4, or D2"],
                        "width": ["type": "number"],
                        "height": ["type": "number"],
                        "rotationDegrees": ["type": "number"],
                        "zIndex": ["type": "integer"],
                        "groupID": ["type": "string"],
                        "groupName": ["type": "string"],
                        "title": ["type": "string"],
                        "textContent": ["type": "string"],
                        "codeLanguage": ["type": "string"],
                        "colorHex": ["type": "string"],
                        "shapeKind": ["type": "string"],
                        "urlString": ["type": "string"],
                        "isWebEmbedActive": ["type": "boolean"],
                        "filePath": ["type": "string"]
                    ],
                    "required": ["kind"]
                ]
            ],
            [
                "name": "update_item",
                "description": "Update an existing board item's coordinates, size, text, color, or web embed mode.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "projectID": ["type": "string"],
                        "itemID": ["type": "string"],
                        "x": ["type": "number"],
                        "y": ["type": "number"],
                        "gridCell": ["type": "string", "description": "Optional spreadsheet-style cell coordinate such as A1, C4, or D2"],
                        "width": ["type": "number"],
                        "height": ["type": "number"],
                        "rotationDegrees": ["type": "number"],
                        "zIndex": ["type": "integer"],
                        "groupID": ["type": "string"],
                        "groupName": ["type": "string"],
                        "title": ["type": "string"],
                        "textContent": ["type": "string"],
                        "colorHex": ["type": "string"],
                        "isWebEmbedActive": ["type": "boolean"]
                    ],
                    "required": ["itemID"]
                ]
            ],
            [
                "name": "delete_item",
                "description": "Delete an item and any arrows connected to it from an Aguacate board.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "projectID": ["type": "string"],
                        "itemID": ["type": "string"]
                    ],
                    "required": ["itemID"]
                ]
            ],
            [
                "name": "connect_items",
                "description": "Draw a diagram arrow connecting two items on an Aguacate board.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "projectID": ["type": "string"],
                        "fromItemID": ["type": "string"],
                        "toItemID": ["type": "string"],
                        "label": ["type": "string"],
                        "colorHex": ["type": "string"],
                        "style": ["type": "string", "enum": ["solid", "dashed"]]
                    ],
                    "required": ["fromItemID", "toItemID"]
                ]
            ],
            [
                "name": "clear_board",
                "description": "Remove all items, connections, and strokes from an Aguacate board.",
                "inputSchema": [
                    "type": "object",
                    "properties": ["projectID": ["type": "string"]]
                ]
            ],
            [
                "name": "arrange_items",
                "description": "Arrange items on an Aguacate board using PureRef-style layouts (packOptimal, grid, horizontal, vertical, byName, byOrder).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "projectID": ["type": "string"],
                        "mode": ["type": "string", "enum": ["packOptimal", "grid", "horizontal", "vertical", "byName", "byOrder"]],
                        "itemIDs": ["type": "array", "items": ["type": "string"]]
                    ],
                    "required": ["mode"]
                ]
            ],
            [
                "name": "list_plugins",
                "description": "List installed Aguacate plugins and their executable commands.",
                "inputSchema": ["type": "object", "properties": [:]]
            ],
            [
                "name": "run_plugin",
                "description": "Execute a command from an installed Aguacate plugin on a board.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "projectID": ["type": "string"],
                        "pluginID": ["type": "string"],
                        "commandID": ["type": "string"],
                        "selectedItemIDs": ["type": "array", "items": ["type": "string"]]
                    ],
                    "required": ["pluginID", "commandID"]
                ]
            ],
            [
                "name": "list_backpack",
                "description": "List staged media, links, and notes currently stored in the Aguacate Asset Backpack.",
                "inputSchema": ["type": "object", "properties": [:]]
            ],
            [
                "name": "add_to_backpack",
                "description": "Stage a local image/video file, web URL, or note into the Aguacate Asset Backpack pool for later placement.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "filePath": ["type": "string"],
                        "urlString": ["type": "string"],
                        "textContent": ["type": "string"],
                        "title": ["type": "string"]
                    ]
                ]
            ]
        ]
    }

    private func successResponse(id: Any, result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private func errorResponse(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private func encodeJSON(_ obj: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }
}
