import XCTest
@testable import AguacateCore

@MainActor
final class LocalizationTests: XCTestCase {
    private func projectLocalesURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("locales")
    }

    func testEnglishAndFrenchKeyParity() {
        let l10n = L10n(customLocalesDirectory: projectLocalesURL())
        let enKeys = l10n.allKeys(for: "en")
        let frKeys = l10n.allKeys(for: "fr")

        XCTAssertFalse(enKeys.isEmpty)
        XCTAssertEqual(enKeys, frKeys, "EN and FR locale keys must match exactly")

        for key in enKeys {
            let enVal = l10n.rawValue(for: key, code: "en") ?? ""
            let frVal = l10n.rawValue(for: key, code: "fr") ?? ""
            XCTAssertFalse(enVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty EN value for \(key)")
            XCTAssertFalse(frVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty FR value for \(key)")
            XCTAssertFalse(enVal.contains("\u{2014}"), "Em dash found in EN key \(key)")
            XCTAssertFalse(frVal.contains("\u{2014}"), "Em dash found in FR key \(key)")
            XCTAssertEqual(
                extractPlaceholders(enVal),
                extractPlaceholders(frVal),
                "Placeholder mismatch for key \(key)"
            )
        }
    }

    private func extractPlaceholders(_ text: String) -> Set<String> {
        guard let regex = try? NSRegularExpression(pattern: "\\{[a-zA-Z0-9_]+\\}") else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return Set(regex.matches(in: text, range: range).compactMap { Range($0.range, in: text).map { String(text[$0]) } })
    }
}
