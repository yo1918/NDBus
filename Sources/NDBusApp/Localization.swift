import Foundation

/// Supported UI languages shipped with NDBus.
struct AppLanguage: Identifiable, Equatable, Hashable, Sendable {
    let code: String
    /// Native display name shown in the Language picker so users can always recognize their own language.
    let nativeName: String
    var id: String { code }

    static let supported: [AppLanguage] = [
        AppLanguage(code: "en", nativeName: "English"),
        AppLanguage(code: "ko", nativeName: "한국어"),
        AppLanguage(code: "ja", nativeName: "日本語"),
        AppLanguage(code: "zh-Hans", nativeName: "简体中文"),
        AppLanguage(code: "zh-Hant", nativeName: "繁體中文"),
        AppLanguage(code: "es", nativeName: "Español"),
        AppLanguage(code: "de", nativeName: "Deutsch"),
        AppLanguage(code: "fr", nativeName: "Français"),
        AppLanguage(code: "pt-BR", nativeName: "Português (Brasil)"),
        AppLanguage(code: "ru", nativeName: "Русский"),
    ]

    static let supportedCodes: [String] = supported.map(\.code)
}

/// Safe localization resolver that works in both signed `.app` bundles (`Bundle.main`) and SwiftPM tests (`Bundle.module`).
struct L10n: Equatable, Sendable {
    /// Resolved BCP-47 language code from `AppLanguage.supportedCodes`.
    let languageCode: String

    init(languageOverride: String? = nil, preferredLanguages: [String] = Locale.preferredLanguages) {
        self.languageCode = Self.resolveLanguageCode(override: languageOverride, preferredLanguages: preferredLanguages)
    }

    static func resolveLanguageCode(override: String?, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        if let override, AppLanguage.supportedCodes.contains(override) {
            return override
        }
        let matched = Bundle.preferredLocalizations(from: AppLanguage.supportedCodes, forPreferences: preferredLanguages)
        return matched.first ?? "en"
    }

    /// Root bundle containing `<lang>.lproj`. Checks `Bundle.main` first so relocated `.app` bundles never invoke `Bundle.module`.
    private static var resourceRootBundle: Bundle {
        if Bundle.main.path(forResource: "en", ofType: "lproj") != nil {
            return Bundle.main
        }
        return Bundle.module
    }

    static func bundle(for languageCode: String) -> Bundle {
        let root = resourceRootBundle
        if let path = root.path(forResource: languageCode, ofType: "lproj"),
           let localized = Bundle(path: path) {
            return localized
        }
        if let fallbackPath = root.path(forResource: "en", ofType: "lproj"),
           let fallback = Bundle(path: fallbackPath) {
            return fallback
        }
        return root
    }

    func string(_ key: String) -> String {
        let bundle = Self.bundle(for: languageCode)
        let missing = "__NDBUS_MISSING__"
        let value = bundle.localizedString(forKey: key, value: missing, table: "Localizable")
        if value != missing { return value }
        if languageCode != "en" {
            let enValue = Self.bundle(for: "en").localizedString(forKey: key, value: missing, table: "Localizable")
            if enValue != missing { return enValue }
        }
        return key
    }

    func format(_ key: String, _ arguments: CVarArg...) -> String {
        let template = string(key)
        return String(format: template, locale: Locale(identifier: languageCode), arguments: arguments)
    }
}
