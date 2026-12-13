import XCTest
@testable import XrayClient

/// Guards against the failure mode where a screen ends up half-translated:
/// `Loc` falls back to the English key when a string is missing, so an
/// untranslated entry is invisible in development and only shows up as mixed
/// language to a user running the app in their own locale.
///
/// These tests read the sources rather than the built product, so they cover
/// the iOS targets too even though the test bundle itself is macOS.
/// `Loc` is main-actor isolated, and so is its table.
@MainActor
final class LocalizationTests: XCTestCase {

    /// Every non-English language with a `.lproj` table.
    private static let languages: Set<String> = [
        "ru", "zh", "es", "hi", "ar", "fr", "pt", "de", "ja", "id", "tr"
    ]

    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // XrayClientTests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // repo root

    private static var localizationsRoot: URL {
        repoRoot.appendingPathComponent("Sources/XrayClient/Resources/Localizations")
    }

    /// Directories whose `loc("…")` calls must all resolve.
    private static let uiDirectories = [
        "Sources/XrayClient/Views",
    ]

    func testEveryKeyHasEveryLanguage() throws {
        let tables = try Self.loadStringsTables()
        let allKeys = Set(tables.values.flatMap(\.keys))
        XCTAssertFalse(allKeys.isEmpty)

        for language in Self.languages {
            let table = try XCTUnwrap(tables[language], "Missing \(language).lproj/Localizable.strings")
            let missing = allKeys.subtracting(table.keys)
            XCTAssertTrue(missing.isEmpty,
                          "\(language).lproj is missing: \(missing.sorted().joined(separator: ", "))")
            for (key, text) in table {
                XCTAssertFalse(text.trimmingCharacters(in: .whitespaces).isEmpty,
                               "\"\(key)\" has an empty \(language) translation")
            }
        }
    }

    func testNoUnsupportedLanguageCodesSlippedIn() throws {
        let entries = try FileManager.default.contentsOfDirectory(
            at: Self.localizationsRoot,
            includingPropertiesForKeys: nil
        )
        let codes = Set(entries.filter { $0.pathExtension == "lproj" }
            .map { $0.deletingPathExtension().lastPathComponent })
        let expected = Self.languages.union(["en"])
        XCTAssertEqual(codes, expected)
    }

    /// Any string the UI passes through `loc(…)` must exist in every translation table,
    /// otherwise it silently renders in English.
    func testEveryStringUsedByTheUIIsTranslated() throws {
        let tables = try Self.loadStringsTables()
        let keys = Set(tables["ru"]?.keys ?? Dictionary<String, String>().keys)
        var used: Set<String> = []

        for directory in Self.uiDirectories {
            let url = Self.repoRoot.appendingPathComponent(directory)
            guard FileManager.default.fileExists(atPath: url.path) else {
                XCTFail("UI directory not found: \(directory)")
                continue
            }
            used.formUnion(try Self.locCalls(in: url))
        }

        XCTAssertFalse(used.isEmpty, "found no loc(…) calls — did the scan break?")

        let untranslated = used.subtracting(keys).sorted()
        XCTAssertTrue(untranslated.isEmpty,
                      "not in Localizable.strings: \(untranslated.joined(separator: " | "))")
    }

    func testRuntimeLookupAndLiveLanguageSwitching() {
        let loc = Loc(language: .en)
        XCTAssertEqual(loc("Settings"), "Settings")

        loc.language = .ru
        let ru = loc("Settings")
        XCTAssertNotEqual(ru, "Settings")
        XCTAssertFalse(ru.isEmpty)

        loc.language = .de
        let de = loc("Settings")
        XCTAssertNotEqual(de, "Settings")
        XCTAssertNotEqual(de, ru)
    }

    private static func loadStringsTables() throws -> [String: [String: String]] {
        var tables: [String: [String: String]] = [:]
        for language in languages {
            let url = localizationsRoot
                .appendingPathComponent("\(language).lproj")
                .appendingPathComponent("Localizable.strings")
            let data = try Data(contentsOf: url)
            let plist = try PropertyListSerialization.propertyList(
                from: data, options: [], format: nil
            )
            tables[language] = try XCTUnwrap(plist as? [String: String])
        }
        return tables
    }

    /// Extracts the literal arguments of every `loc("…")` call under `url`.
    private static func locCalls(in url: URL) throws -> Set<String> {
        let regex = try NSRegularExpression(pattern: #"loc\("((?:[^"\\]|\\.)*)"\)"#)
        var found: Set<String> = []

        let enumerator = FileManager.default.enumerator(at: url,
                                                        includingPropertiesForKeys: nil)
        while let file = enumerator?.nextObject() as? URL {
            guard file.pathExtension == "swift" else { continue }
            let source = try String(contentsOf: file, encoding: .utf8)
            let range = NSRange(source.startIndex..., in: source)
            for match in regex.matches(in: source, range: range) {
                guard let literal = Range(match.range(at: 1), in: source) else { continue }
                // Undo the Swift escaping so the key matches the table's.
                found.insert(String(source[literal])
                    .replacingOccurrences(of: "\\\"", with: "\"")
                    .replacingOccurrences(of: "\\\\", with: "\\"))
            }
        }
        return found
    }
}
