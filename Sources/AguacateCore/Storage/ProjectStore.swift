import Foundation

/// Local file-backed storage for Aguacate projects (`board.json` + `assets/` per project).
/// Shared between the GUI app and the built-in `--mcp` server with live DistributedNotification sync.
public final class ProjectStore: @unchecked Sendable {
    public static let boardDidChangeNotification = Notification.Name("com.infinition.Aguacate.boardDidChange")
    public static let customStorageDefaultsKey = "com.infinition.Aguacate.customStoragePath"

    public let rootDirectory: URL
    private let preferencesURL: URL
    private let projectsDirectory: URL

    public static func defaultRootDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let current = appSupport.appendingPathComponent("Aguacate", isDirectory: true)
        let previous = appSupport.appendingPathComponent("Axolotl", isDirectory: true)
        if !FileManager.default.fileExists(atPath: current.path),
           FileManager.default.fileExists(atPath: previous.path) {
            try? FileManager.default.moveItem(at: previous, to: current)
        }
        return current
    }

    public static func iCloudDriveDirectory() -> URL {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let cloudDocs = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        let current = cloudDocs.appendingPathComponent("Aguacate", isDirectory: true)
        let previous = cloudDocs.appendingPathComponent("Axolotl", isDirectory: true)
        if !FileManager.default.fileExists(atPath: current.path),
           FileManager.default.fileExists(atPath: previous.path) {
            try? FileManager.default.moveItem(at: previous, to: current)
        }
        return current
    }

    public static func configuredRootDirectory() -> URL {
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: customStorageDefaultsKey), !saved.isEmpty {
            let normalized = normalizedStoragePath(saved)
            if normalized != saved {
                defaults.set(normalized, forKey: customStorageDefaultsKey)
            }
            return URL(fileURLWithPath: normalized, isDirectory: true)
        }
        let previousDefaults = UserDefaults(suiteName: "com.infinition.Axolotl")
        if let saved = previousDefaults?.string(forKey: "com.infinition.Axolotl.customStoragePath"), !saved.isEmpty {
            let normalized = normalizedStoragePath(saved)
            defaults.set(normalized, forKey: customStorageDefaultsKey)
            previousDefaults?.removeObject(forKey: "com.infinition.Axolotl.customStoragePath")
            return URL(fileURLWithPath: normalized, isDirectory: true)
        }
        return defaultRootDirectory()
    }

    private static func normalizedStoragePath(_ path: String) -> String {
        let savedURL = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        let previousCloudURL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Axolotl", isDirectory: true)
            .standardizedFileURL
        guard savedURL == previousCloudURL else { return path }
        return iCloudDriveDirectory().path
    }

    public static func setConfiguredRootDirectory(_ url: URL?) {
        if let url {
            UserDefaults.standard.set(url.path, forKey: customStorageDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: customStorageDefaultsKey)
        }
    }

    public init(rootDirectory: URL? = nil) {
        self.rootDirectory = rootDirectory ?? Self.configuredRootDirectory()
        self.preferencesURL = self.rootDirectory.appendingPathComponent("preferences.json")
        self.projectsDirectory = self.rootDirectory.appendingPathComponent("projects", isDirectory: true)
        try? FileManager.default.createDirectory(at: projectsDirectory, withIntermediateDirectories: true)
    }

    /// Copies existing projects into a newly selected folder (e.g. iCloud Drive / Google Drive)
    /// without overwriting projects that already exist at the destination.
    public func migrateProjects(to destinationRoot: URL) {
        let destProjects = destinationRoot.appendingPathComponent("projects", isDirectory: true)
        try? FileManager.default.createDirectory(at: destProjects, withIntermediateDirectories: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: projectsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }
        for entry in entries {
            let target = destProjects.appendingPathComponent(entry.lastPathComponent)
            if !FileManager.default.fileExists(atPath: target.path) {
                try? FileManager.default.copyItem(at: entry, to: target)
            }
        }
    }

    public func projectDirectory(for id: String) -> URL {
        projectsDirectory.appendingPathComponent(id, isDirectory: true)
    }

    public func assetsDirectory(for id: String) -> URL {
        projectDirectory(for: id).appendingPathComponent("assets", isDirectory: true)
    }

    public func assetURL(projectID: String, filename: String) -> URL {
        assetsDirectory(for: projectID).appendingPathComponent(filename)
    }

    // MARK: - Preferences

    public func loadPreferences() -> AguacatePreferences {
        guard let data = try? Data(contentsOf: preferencesURL),
              let prefs = try? JSONDecoder().decode(AguacatePreferences.self, from: data) else {
            return AguacatePreferences()
        }
        return prefs
    }

    public func savePreferences(_ prefs: AguacatePreferences) {
        do {
            try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(prefs)
            try data.write(to: preferencesURL, options: .atomic)
        } catch {}
    }

    // MARK: - Projects CRUD

    public func listProjects() -> [ProjectSummary] {
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: projectsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var summaries: [ProjectSummary] = []
        for dir in dirs {
            let boardURL = dir.appendingPathComponent("board.json")
            if let project = decodeProject(at: boardURL) {
                summaries.append(
                    ProjectSummary(
                        id: project.id,
                        name: project.name,
                        updatedAt: project.updatedAt,
                        itemCount: project.items.count
                    )
                )
            }
        }
        return summaries.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func loadProject(id: String) -> BoardProject? {
        let boardURL = projectDirectory(for: id).appendingPathComponent("board.json")
        return decodeProject(at: boardURL)
    }

    public func saveProject(_ project: BoardProject, notifyExternal: Bool = false) {
        var stamped = project
        stamped.updatedAt = Date()
        let dir = projectDirectory(for: stamped.id)
        let assetsDir = assetsDirectory(for: stamped.id)
        let boardURL = dir.appendingPathComponent("board.json")

        do {
            try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(stamped)
            try data.write(to: boardURL, options: .atomic)
            if notifyExternal {
                #if os(macOS)
                DistributedNotificationCenter.default().postNotificationName(
                    Self.boardDidChangeNotification,
                    object: stamped.id,
                    userInfo: nil,
                    deliverImmediately: true
                )
                #else
                NotificationCenter.default.post(name: Self.boardDidChangeNotification, object: stamped.id)
                #endif
            }
        } catch {}
    }

    public func createProject(
        name: String,
        backgroundColorHex: String = "#141720",
        backgroundOpacity: Double = 0.96,
        gridStyle: CanvasGridStyle = .dots,
        notifyExternal: Bool = false
    ) -> BoardProject {
        let project = BoardProject(
            name: name,
            backgroundMode: backgroundOpacity <= 0.02 ? .transparent : .color,
            backgroundColorHex: backgroundColorHex,
            backgroundOpacity: backgroundOpacity,
            gridStyle: gridStyle
        )
        saveProject(project, notifyExternal: notifyExternal)
        return project
    }

    public func deleteProject(id: String) {
        let dir = projectDirectory(for: id)
        try? FileManager.default.removeItem(at: dir)
    }

    /// Imports an external file into the project's `assets/` folder with a unique filename.
    public func importAsset(from sourceURL: URL, intoProjectID projectID: String) throws -> String {
        let assetsDir = assetsDirectory(for: projectID)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        let ext = sourceURL.pathExtension.lowercased()
        let stem = sourceURL.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: " ", with: "_")
            .prefix(32)
        let uniqueName = "\(stem)_\(UUID().uuidString.prefix(8))\(ext.isEmpty ? "" : ".\(ext)")"
        let destURL = assetsDir.appendingPathComponent(uniqueName)
        try FileManager.default.copyItem(at: sourceURL, to: destURL)
        return uniqueName
    }

    /// Saves raw PNG/JPEG data (e.g. clipboard screenshot) into the project's `assets/` folder.
    public func saveAssetData(_ data: Data, fileExtension: String, intoProjectID projectID: String) throws -> String {
        let assetsDir = assetsDirectory(for: projectID)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        let uniqueName = "clip_\(UUID().uuidString.prefix(8)).\(fileExtension)"
        let destURL = assetsDir.appendingPathComponent(uniqueName)
        try data.write(to: destURL, options: .atomic)
        return uniqueName
    }

    private func decodeProject(at url: URL) -> BoardProject? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(BoardProject.self, from: data)
    }
}
