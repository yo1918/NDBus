import Foundation
import XCTest
@testable import NDBusApp

final class LocalizationTests: XCTestCase {
    private let formatSpecifierRegex = try! NSRegularExpression(pattern: "%(?:\\d+\\$)?(?:\\.\\d+)?(?:ll|l)?[@dufx]")

    private func loadStrings(language: String, table: String) throws -> [String: String] {
        let bundle = L10n.bundle(for: language)
        let url = try XCTUnwrap(bundle.url(forResource: table, withExtension: "strings"),
                                "Missing \(table).strings for \(language)")
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try XCTUnwrap(plist as? [String: String], "Invalid strings table \(table) for \(language)")
    }

    private func specifiers(in text: String) -> [String] {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return formatSpecifierRegex.matches(in: text, range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }

    func testAllTenLanguagesHaveCompleteAndValidLocalizableStrings() throws {
        XCTAssertEqual(AppLanguage.supported.count, 10)
        let base = try loadStrings(language: "en", table: "Localizable")
        XCTAssertGreaterThanOrEqual(base.count, 60)

        for language in AppLanguage.supported {
            let table = try loadStrings(language: language.code, table: "Localizable")
            XCTAssertEqual(Set(table.keys), Set(base.keys), "Key mismatch in \(language.code)/Localizable.strings")
            for (key, baseValue) in base {
                let localized = try XCTUnwrap(table[key], "Missing \(key) in \(language.code)")
                XCTAssertFalse(localized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               "Empty translation for \(key) in \(language.code)")
                XCTAssertEqual(specifiers(in: localized), specifiers(in: baseValue),
                               "Format specifier mismatch for \(key) in \(language.code): '\(localized)' vs '\(baseValue)'")
            }
        }
    }

    func testAllTenLanguagesHaveCompleteInfoPlistStrings() throws {
        let requiredKeys: Set<String> = [
            "NSAudioCaptureUsageDescription",
            "NSMicrophoneUsageDescription",
            "NSLocalNetworkUsageDescription",
        ]
        for language in AppLanguage.supported {
            let table = try loadStrings(language: language.code, table: "InfoPlist")
            XCTAssertEqual(Set(table.keys), requiredKeys, "InfoPlist.strings keys mismatch for \(language.code)")
            for key in requiredKeys {
                let value = try XCTUnwrap(table[key])
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               "Empty InfoPlist value for \(key) in \(language.code)")
            }
        }
    }

    func testLanguageResolutionMatchesPreferencesAndFallback() {
        XCTAssertEqual(L10n.resolveLanguageCode(override: "ja", preferredLanguages: ["en-US"]), "ja")
        XCTAssertEqual(L10n.resolveLanguageCode(override: "invalid", preferredLanguages: ["ko-KR"]), "ko")
        XCTAssertEqual(L10n.resolveLanguageCode(override: nil, preferredLanguages: ["zh-Hans-CN"]), "zh-Hans")
        XCTAssertEqual(L10n.resolveLanguageCode(override: nil, preferredLanguages: ["zh-Hant-TW"]), "zh-Hant")
        XCTAssertEqual(L10n.resolveLanguageCode(override: nil, preferredLanguages: ["pt-BR"]), "pt-BR")
        XCTAssertEqual(L10n.resolveLanguageCode(override: nil, preferredLanguages: ["sv-SE"]), "en")
    }
}
