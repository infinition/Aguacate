import Foundation
import Combine

public enum AppLanguage: String, Codable, CaseIterable, Sendable {
    case system
    case en
    case fr
}

@MainActor
public final class L10n: ObservableObject {
    public static let shared = L10n()

    @Published public private(set) var activeCode: String = "en"

    private var tables: [String: [String: String]] = [:]
    private let customLocalesDirectory: URL?

    public init(customLocalesDirectory: URL? = nil) {
        self.customLocalesDirectory = customLocalesDirectory
        loadTables()
        setLanguage(.system)
    }

    public func setLanguage(_ language: AppLanguage) {
        let resolved: String
        switch language {
        case .en: resolved = "en"
        case .fr: resolved = "fr"
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            resolved = preferred.hasPrefix("fr") ? "fr" : "en"
        }
        if activeCode != resolved {
            activeCode = resolved
        } else {
            objectWillChange.send()
        }
    }

    public func t(_ key: String, _ params: [String: String] = [:]) -> String {
        let template = tables[activeCode]?[key] ?? tables["en"]?[key] ?? key
        guard !params.isEmpty else { return template }
        var out = template
        for (k, v) in params {
            out = out.replacingOccurrences(of: "{\(k)}", with: v)
        }
        return out
    }

    public func allKeys(for code: String) -> Set<String> {
        Set(tables[code]?.keys ?? Dictionary<String, String>().keys)
    }

    public func rawValue(for key: String, code: String) -> String? {
        tables[code]?[key]
    }

    private func loadTables() {
        for code in ["en", "fr"] {
            if let data = locateLocaleData(code: code),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
                tables[code] = parsed
            }
        }
    }

    private func locateLocaleData(code: String) -> Data? {
        var candidates: [URL] = []
        if let customLocalesDirectory {
            candidates.append(customLocalesDirectory.appendingPathComponent("\(code).json"))
        }
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("locales/\(code).json"))
            candidates.append(resURL.appendingPathComponent("\(code).json"))
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("locales/\(code).json"))

        let sourceFallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("locales/\(code).json")
        candidates.append(sourceFallback)

        for url in candidates {
            if let data = try? Data(contentsOf: url) {
                return data
            }
        }
        return nil
    }
}
