import Foundation

nonisolated enum SetupLocalization {
    static var isArabic: Bool {
        guard let language = Bundle.main.preferredLocalizations.first else { return false }
        return Locale.Language(identifier: language).languageCode?.identifier == "ar"
    }

    static var isSpanish: Bool {
        guard let language = Bundle.main.preferredLocalizations.first else { return false }
        return Locale.Language(identifier: language).languageCode?.identifier == "es"
    }

    static var isRightToLeft: Bool {
        guard let language = Bundle.main.preferredLocalizations.first else { return false }
        return Locale.Language(identifier: language).characterDirection == .rightToLeft
    }

    static func text(_ source: String, bundle: Bundle = .main) -> String {
        bundle.localizedString(forKey: source, value: source, table: "Setup")
    }

    static func format(_ source: String, _ values: CVarArg...) -> String {
        String(format: text(source), locale: locale(), arguments: values)
    }

    static func locale(bundle: Bundle = .main) -> Locale {
        // The app language can differ from the system's formatting language.
        guard let language = bundle.preferredLocalizations.first else { return .current }
        let code = Locale.Language(identifier: language).languageCode?.identifier
        if code == "ar" {
            var components = Locale.Components(identifier: language)
            components.numberingSystem = .init("arab")
            return Locale(components: components)
        }
        if code == "es", Locale.current.language.languageCode?.identifier != "es" {
            return Locale(identifier: language)
        }
        return .current
    }

    static func format(_ source: String, bundle: Bundle, _ values: CVarArg...) -> String {
        String(format: text(source, bundle: bundle), locale: locale(bundle: bundle), arguments: values)
    }
}
