import Foundation

public struct BackpackAsset: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var kind: BoardItemKind
    public var title: String
    public var createdAt: Date
    public var filename: String?
    public var pairedVideoFilename: String?
    public var urlString: String?
    public var textContent: String
    public var mediaFormat: String?

    public init(
        id: String = UUID().uuidString,
        kind: BoardItemKind,
        title: String,
        createdAt: Date = Date(),
        filename: String? = nil,
        pairedVideoFilename: String? = nil,
        urlString: String? = nil,
        textContent: String = "",
        mediaFormat: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.createdAt = createdAt
        self.filename = filename
        self.pairedVideoFilename = pairedVideoFilename
        self.urlString = urlString
        self.textContent = textContent
        self.mediaFormat = mediaFormat
    }
}

/// Persistent cross-project Asset Backpack ("pool" / staging inbox) that receives shared media
/// from Safari, macOS Services, Finder "Open With", URL schemes (`aguacate://inbox?...`), or MCP,
/// keeping items ready to drag or drop onto any board without cluttering the canvas immediately.
public final class BackpackStore: @unchecked Sendable {
    public let inboxDirectory: URL
    private let manifestURL: URL

    public init(baseDirectory: URL? = nil) {
        let base: URL
        if let baseDirectory {
            base = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            base = appSupport.appendingPathComponent("Aguacate", isDirectory: true)
        }
        self.inboxDirectory = base.appendingPathComponent("inbox", isDirectory: true)
        self.manifestURL = inboxDirectory.appendingPathComponent("inbox.json")
        try? FileManager.default.createDirectory(at: inboxDirectory, withIntermediateDirectories: true)
    }

    public func fileURL(for filename: String) -> URL {
        inboxDirectory.appendingPathComponent(filename)
    }

    public func loadAssets() -> [BackpackAsset] {
        guard let data = try? Data(contentsOf: manifestURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([BackpackAsset].self, from: data)) ?? []
    }

    public func saveAssets(_ assets: [BackpackAsset]) {
        try? FileManager.default.createDirectory(at: inboxDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(assets) {
            try? data.write(to: manifestURL, options: .atomic)
        }
    }

    @discardableResult
    public func addFile(_ sourceURL: URL, pairedVideo: URL? = nil, kind: BoardItemKind) throws -> BackpackAsset {
        try FileManager.default.createDirectory(at: inboxDirectory, withIntermediateDirectories: true)
        let ext = sourceURL.pathExtension.lowercased()
        let stem = sourceURL.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: " ", with: "_")
            .prefix(28)
        let storedName = "\(stem)_\(UUID().uuidString.prefix(8))\(ext.isEmpty ? "" : ".\(ext)")"
        try FileManager.default.copyItem(at: sourceURL, to: fileURL(for: storedName))

        var pairedName: String?
        if let mov = pairedVideo {
            let movExt = mov.pathExtension.lowercased()
            let name = "\(stem)_live_\(UUID().uuidString.prefix(8)).\(movExt.isEmpty ? "mov" : movExt)"
            try? FileManager.default.copyItem(at: mov, to: fileURL(for: name))
            pairedName = name
        }

        let asset = BackpackAsset(
            kind: kind,
            title: sourceURL.deletingPathExtension().lastPathComponent,
            filename: storedName,
            pairedVideoFilename: pairedName,
            mediaFormat: ext.uppercased()
        )
        var list = loadAssets()
        list.insert(asset, at: 0)
        saveAssets(list)
        return asset
    }

    @discardableResult
    public func addImageData(_ data: Data, fileExtension: String = "png", title: String = "Shared Image") throws -> BackpackAsset {
        try FileManager.default.createDirectory(at: inboxDirectory, withIntermediateDirectories: true)
        let storedName = "shared_\(UUID().uuidString.prefix(8)).\(fileExtension)"
        try data.write(to: fileURL(for: storedName), options: .atomic)
        let asset = BackpackAsset(
            kind: .image,
            title: title,
            filename: storedName,
            mediaFormat: fileExtension.uppercased()
        )
        var list = loadAssets()
        list.insert(asset, at: 0)
        saveAssets(list)
        return asset
    }

    @discardableResult
    public func addURL(_ urlString: String, title: String? = nil) -> BackpackAsset {
        var cleaned = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.lowercased().hasPrefix("http://") && !cleaned.lowercased().hasPrefix("https://") {
            cleaned = "https://\(cleaned)"
        }
        let host = URL(string: cleaned)?.host ?? cleaned
        let asset = BackpackAsset(
            kind: .webLink,
            title: (title?.isEmpty == false ? title! : host),
            urlString: cleaned,
            textContent: cleaned
        )
        var list = loadAssets()
        list.insert(asset, at: 0)
        saveAssets(list)
        return asset
    }

    @discardableResult
    public func addTextNote(_ text: String, title: String = "Shared Note") -> BackpackAsset {
        let asset = BackpackAsset(
            kind: .markdown,
            title: title,
            textContent: text
        )
        var list = loadAssets()
        list.insert(asset, at: 0)
        saveAssets(list)
        return asset
    }

    public func removeAsset(id: String) {
        var list = loadAssets()
        if let idx = list.firstIndex(where: { $0.id == id }) {
            let item = list.remove(at: idx)
            if let f = item.filename { try? FileManager.default.removeItem(at: fileURL(for: f)) }
            if let p = item.pairedVideoFilename { try? FileManager.default.removeItem(at: fileURL(for: p)) }
            saveAssets(list)
        }
    }

    public func clearAll() {
        let list = loadAssets()
        for item in list {
            if let f = item.filename { try? FileManager.default.removeItem(at: fileURL(for: f)) }
            if let p = item.pairedVideoFilename { try? FileManager.default.removeItem(at: fileURL(for: p)) }
        }
        saveAssets([])
    }
}
