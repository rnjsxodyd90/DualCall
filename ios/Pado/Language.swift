import Foundation

enum PadoLanguage: String, CaseIterable, Decodable {
    case en, nl, ko

    var name: String {
        switch self {
        case .en: "English"
        case .nl: "Nederlands"
        case .ko: "한국어"
        }
    }

    var locale: Locale { Locale(identifier: rawValue) }

    func name(of language: Self) -> String {
        locale.localizedString(forLanguageCode: language.rawValue) ?? language.name
    }

    static let preference = "appLanguage"
    static var saved: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: preference) ?? "") ?? .en
    }

    // Use the in-app choice even when the device prefers a different language.
    private static let bundles = Dictionary(uniqueKeysWithValues: allCases.map { language in
        let bundle = Bundle.main.url(forResource: language.rawValue, withExtension: "lproj").flatMap(Bundle.init(url:))
        return (language, bundle ?? Bundle.main)
    })

    func text(_ key: String, _ arguments: CVarArg...) -> String {
        let format = Self.bundles[self]!.localizedString(forKey: key, value: nil, table: nil)
        return arguments.isEmpty ? format : String(format: format, locale: locale, arguments: arguments)
    }
}
