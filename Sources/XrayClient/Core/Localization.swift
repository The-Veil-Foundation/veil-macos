import Foundation
import Observation

/// Supported UI languages. `.system` follows the macOS preferred language.
enum AppLanguage: String, Codable, CaseIterable, Identifiable {
    case system
    case en, ru, zh, es, hi, ar, fr, pt, de, ja, id, tr

    var id: String { rawValue }

    /// Native display name shown in the selector.
    var displayName: String {
        switch self {
        case .system: return "System"
        case .en: return "English"
        case .ru: return "Русский"
        case .zh: return "中文"
        case .es: return "Español"
        case .hi: return "हिन्दी"
        case .ar: return "العربية"
        case .fr: return "Français"
        case .pt: return "Português"
        case .de: return "Deutsch"
        case .ja: return "日本語"
        case .id: return "Bahasa Indonesia"
        case .tr: return "Türkçe"
        }
    }

    var isRTL: Bool { self == .ar }
}

/// Bundle-backed localization manager using `.lproj/Localizable.strings`
/// resources with English fallback, supporting instant in-app language
/// switching without restarting.
@MainActor
@Observable
final class Loc {
    var language: AppLanguage = .system {
        didSet { refresh() }
    }
    private var resolved: String = "en"
    @ObservationIgnored private var strings: [String: String] = [:]
    @ObservationIgnored private static var tableCache: [String: [String: String]] = [:]

    init(language: AppLanguage = .system) {
        self.language = language
        refresh()
    }

    var isRTL: Bool {
        (AppLanguage(rawValue: resolved)?.isRTL ?? false) || resolved == "ar"
    }

    /// Look up a translation by its English key. Falls back to the key itself.
    func callAsFunction(_ key: String) -> String {
        if resolved == "en" { return key }
        return strings[key] ?? key
    }

    private func refresh() {
        let code = Loc.resolve(language)
        resolved = code
        if code == "en" {
            strings = [:]
        } else if let cached = Self.tableCache[code] {
            strings = cached
        } else {
            let loaded = Loc.loadStringsTable(for: code)
            Self.tableCache[code] = loaded
            strings = loaded
        }
    }

    private static func loadStringsTable(for lang: String) -> [String: String] {
        #if os(macOS)
        let bases = [ResourceBundle.module, Bundle.main].compactMap { $0 }
        #else
        let bases = [Bundle.main]
        #endif
        for base in bases {
            if let lprojPath = base.path(forResource: lang, ofType: "lproj"),
               let localized = Bundle(path: lprojPath),
               let stringsPath = localized.path(forResource: "Localizable", ofType: "strings"),
               let dict = NSDictionary(contentsOfFile: stringsPath) as? [String: String] {
                return dict
            }
        }
        return [:]
    }

    /// Map `.system` to the best matching supported language code.
    private static func resolve(_ lang: AppLanguage) -> String {
        if lang != .system { return lang.rawValue }
        for pref in Locale.preferredLanguages {
            let code = String(pref.prefix(2)).lowercased()
            if AppLanguage(rawValue: code) != nil { return code }
        }
        return "en"
    }
}
