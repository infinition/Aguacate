import Foundation
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

public enum AguacatePluginCommandKind: String, Codable, Sendable {
    case shell
    case url
    case webhook
}

public enum AguacatePluginTrigger: String, Codable, Sendable {
    case contextMenu
    case toolbar
    case mcp
}

public struct AguacatePluginCommand: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let kind: AguacatePluginCommandKind
    public let executable: String?
    public let urlTemplate: String?
    public let triggers: [AguacatePluginTrigger]

    public init(
        id: String,
        title: String,
        kind: AguacatePluginCommandKind,
        executable: String? = nil,
        urlTemplate: String? = nil,
        triggers: [AguacatePluginTrigger] = [.contextMenu, .toolbar, .mcp]
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.executable = executable
        self.urlTemplate = urlTemplate
        self.triggers = triggers
    }
}

public struct AguacatePluginManifest: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let version: String
    public let description: String
    public let author: String?
    public let commands: [AguacatePluginCommand]

    public init(
        id: String,
        name: String,
        version: String = "1.0.0",
        description: String = "",
        author: String? = nil,
        commands: [AguacatePluginCommand] = []
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.author = author
        self.commands = commands
    }
}

public struct LoadedAguacatePlugin: Identifiable, Equatable, Sendable {
    public var id: String { manifest.id }
    public let manifest: AguacatePluginManifest
    public let directoryURL: URL
}

public struct PluginExecutionPatch: Codable, Sendable {
    public struct NewItemSpec: Codable, Sendable {
        public let kind: BoardItemKind?
        public let x: Double?
        public let y: Double?
        public let gridCell: String?
        public let width: Double?
        public let height: Double?
        public let title: String?
        public let textContent: String?
        public let colorHex: String?
        public let urlString: String?
        public let codeLanguage: String?
    }

    public struct NewConnectionSpec: Codable, Sendable {
        public let fromItemID: String?
        public let toItemID: String?
        public let label: String?
        public let colorHex: String?
    }

    public let statusMessage: String?
    public let addItems: [NewItemSpec]?
    public let addConnections: [NewConnectionSpec]?
}

public struct PluginExecutionResult: Sendable {
    public let success: Bool
    public let message: String
    public let patch: PluginExecutionPatch?
}

/// Lightweight Excalidraw-inspired plugin manager loading declarative `manifest.json` plugins
/// from `~/Library/Application Support/Aguacate/plugins/` with zero background polling.
public final class PluginManager: @unchecked Sendable {
    public let pluginsDirectory: URL

    public init(baseDirectory: URL? = nil) {
        let base: URL
        if let baseDirectory {
            base = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            base = appSupport.appendingPathComponent("Aguacate", isDirectory: true)
        }
        self.pluginsDirectory = base.appendingPathComponent("plugins", isDirectory: true)
        try? FileManager.default.createDirectory(at: pluginsDirectory, withIntermediateDirectories: true)
    }

    public func discoverPlugins() -> [LoadedAguacatePlugin] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: pluginsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = JSONDecoder()
        var loaded: [LoadedAguacatePlugin] = []
        for dir in entries {
            let manifestURL = dir.appendingPathComponent("manifest.json")
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? decoder.decode(AguacatePluginManifest.self, from: data) else {
                continue
            }
            loaded.append(LoadedAguacatePlugin(manifest: manifest, directoryURL: dir))
        }
        return loaded.sorted { $0.manifest.name.localizedCaseInsensitiveCompare($1.manifest.name) == .orderedAscending }
    }

    /// Creates a working starter plugin example (`board-summary`) in the plugins folder
    /// so users can inspect or customize it immediately.
    @discardableResult
    public func installStarterPlugin() -> URL? {
        let dir = pluginsDirectory.appendingPathComponent("board-summary", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let manifest = AguacatePluginManifest(
            id: "board-summary",
            name: "Board Summary Note",
            version: "1.0.0",
            description: "Adds a Markdown summary card of the current board and grid occupancy.",
            author: "Aguacate",
            commands: [
                AguacatePluginCommand(
                    id: "insert_summary",
                    title: "Insert Board Summary Card",
                    kind: .shell,
                    executable: "./run.py",
                    triggers: [.contextMenu, .toolbar, .mcp]
                )
            ]
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let manifestData = try? encoder.encode(manifest) else { return nil }
        try? manifestData.write(to: dir.appendingPathComponent("manifest.json"), options: .atomic)

        let script = """
        #!/usr/bin/env python3
        import json, sys

        payload = json.load(sys.stdin)
        proj = payload.get("project", {})
        items = payload.get("items", [])
        lines = [f"# {proj.get('name', 'Board')} Summary", f"- Items: {len(items)}"]
        for it in items[:12]:
            cell = it.get("grid", {}).get("cell", "?")
            title = it.get("title") or it.get("kind", "item")
            lines.append(f"- [{cell}] {title} ({it.get('kind')})")

        out = {
            "statusMessage": f"Summary added ({len(items)} items)",
            "addItems": [{
                "kind": "markdown",
                "gridCell": "A1",
                "width": 300,
                "height": 210,
                "title": "Board Summary",
                "textContent": "\\n".join(lines),
                "colorHex": "#1DD1A1"
            }]
        }
        print(json.dumps(out))
        """
        let scriptURL = dir.appendingPathComponent("run.py")
        try? script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        return dir
    }

    public func execute(
        plugin: LoadedAguacatePlugin,
        command: AguacatePluginCommand,
        project: BoardProject,
        selectedItemIDs: Set<String>
    ) -> PluginExecutionResult {
        let selectedItems = project.items.filter { selectedItemIDs.contains($0.id) }
        let payloadDict = buildPayload(project: project, selectedItems: selectedItems)
        let payloadData = (try? JSONSerialization.data(withJSONObject: payloadDict, options: [.sortedKeys])) ?? Data("{}".utf8)

        switch command.kind {
        case .url:
            guard var template = command.urlTemplate, !template.isEmpty else {
                return PluginExecutionResult(success: false, message: "Missing urlTemplate in plugin command.", patch: nil)
            }
            let first = selectedItems.first
            let gridCell = first?.gridMetadata(cellSize: project.gridCellSize).cell ?? "A1"
            let replacements: [String: String] = [
                "{{project}}": project.name,
                "{{title}}": first?.title ?? "",
                "{{text}}": first?.textContent ?? "",
                "{{url}}": first?.urlString ?? "",
                "{{gridCell}}": gridCell
            ]
            for (token, value) in replacements {
                let encoded = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
                template = template.replacingOccurrences(of: token, with: encoded)
            }
            guard let url = URL(string: template) else {
                return PluginExecutionResult(success: false, message: "Invalid plugin URL template.", patch: nil)
            }
            #if canImport(AppKit)
            DispatchQueue.main.async {
                NSWorkspace.shared.open(url)
            }
            #elseif canImport(UIKit)
            DispatchQueue.main.async {
                UIApplication.shared.open(url)
            }
            #endif
            return PluginExecutionResult(success: true, message: command.title, patch: nil)

        case .webhook:
            guard let urlStr = command.urlTemplate, let url = URL(string: urlStr) else {
                return PluginExecutionResult(success: false, message: "Invalid webhook URL.", patch: nil)
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = payloadData
            req.timeoutInterval = 8.0
            URLSession.shared.dataTask(with: req).resume()
            return PluginExecutionResult(success: true, message: "Sent to \(url.host ?? urlStr)", patch: nil)

        case .shell:
            #if os(macOS)
            guard let relExec = command.executable, !relExec.isEmpty else {
                return PluginExecutionResult(success: false, message: "Missing executable in plugin command.", patch: nil)
            }
            let execURL = URL(fileURLWithPath: relExec, relativeTo: plugin.directoryURL).standardizedFileURL
            guard execURL.path.hasPrefix(plugin.directoryURL.standardizedFileURL.path),
                  FileManager.default.fileExists(atPath: execURL.path) else {
                return PluginExecutionResult(success: false, message: "Plugin executable not found inside plugin folder.", patch: nil)
            }

            let proc = Process()
            proc.executableURL = execURL
            proc.currentDirectoryURL = plugin.directoryURL

            let stdinPipe = Pipe()
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            proc.standardInput = stdinPipe
            proc.standardOutput = stdoutPipe
            proc.standardError = stderrPipe

            do {
                try proc.run()
            } catch {
                return PluginExecutionResult(success: false, message: "Plugin launch failed: \(error.localizedDescription)", patch: nil)
            }

            stdinPipe.fileHandleForWriting.write(payloadData)
            try? stdinPipe.fileHandleForWriting.close()

            let deadline = Date().addingTimeInterval(10.0)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
            if proc.isRunning {
                proc.terminate()
                return PluginExecutionResult(success: false, message: "Plugin timed out (10s).", patch: nil)
            }

            let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            guard proc.terminationStatus == 0 else {
                let errText = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                return PluginExecutionResult(success: false, message: errText.isEmpty ? "Plugin exited with code \(proc.terminationStatus)." : errText, patch: nil)
            }

            if !outData.isEmpty, let patch = try? JSONDecoder().decode(PluginExecutionPatch.self, from: outData) {
                return PluginExecutionResult(success: true, message: patch.statusMessage ?? command.title, patch: patch)
            }
            return PluginExecutionResult(success: true, message: command.title, patch: nil)
            #else
            return PluginExecutionResult(success: false, message: "Shell plugins are only supported on macOS.", patch: nil)
            #endif
        }
    }

    private func buildPayload(project: BoardProject, selectedItems: [BoardItem]) -> [String: Any] {
        func serializeItem(_ item: BoardItem) -> [String: Any] {
            let g = item.gridMetadata(cellSize: project.gridCellSize)
            return [
                "id": item.id,
                "kind": item.kind.rawValue,
                "x": item.x,
                "y": item.y,
                "width": item.width,
                "height": item.height,
                "rotationDegrees": item.rotationDegrees,
                "zIndex": item.zIndex,
                "title": item.title,
                "textContent": item.textContent,
                "urlString": item.urlString ?? "",
                "groupID": item.groupID ?? "",
                "groupName": item.groupName ?? "",
                "grid": [
                    "cell": g.cell,
                    "col": g.col,
                    "row": g.row,
                    "colSpan": g.colSpan,
                    "rowSpan": g.rowSpan,
                    "span": g.spanLabel
                ]
            ]
        }

        return [
            "project": [
                "id": project.id,
                "name": project.name,
                "gridCellSize": project.gridCellSize
            ],
            "items": project.items.map(serializeItem),
            "selectedItems": selectedItems.map(serializeItem)
        ]
    }
}
