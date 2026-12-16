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

// The iPhone and server use the same fixed-line and mobile numbering rules.
struct DialRegion: Decodable {
    let prefix, trunk, pattern, zone: String
    static let all: [String: DialRegion] = {
        guard let url = Bundle.main.url(forResource: "Dialing", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let regions = try? JSONDecoder().decode([String: DialRegion].self, from: data) else { return [:] }
        return regions
    }()

    static func name(_ code: String, _ ui: PadoLanguage) -> String {
        ui.locale.localizedString(forRegionCode: code) ?? code
    }

    static func choices(_ query: String, ui: PadoLanguage, online: Bool) -> [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return all.keys.filter { code in
            guard online || code == "NL" || code == "KR" else { return false }
            if term.isEmpty || all[code]?.prefix.dropFirst().hasPrefix(term.hasPrefix("+") ? String(term.dropFirst()) : term) == true { return true }
            if code == term.uppercased() || (code == "GB" && term.uppercased() == "UK") { return true }
            return PadoLanguage.allCases.contains { name(code, $0).range(of: term, options: [.diacriticInsensitive, .caseInsensitive]) != nil }
        }.sorted { a, b in
            if a == "NL" || b == "NL" { return a == "NL" && a != b }
            if a == "KR" || b == "KR" { return b == "KR" && a != b }
            return name(a, ui).compare(name(b, ui), options: .caseInsensitive, locale: ui.locale) == .orderedAscending
        }
    }

    func international(_ input: String) -> String? {
        var digits = input.filter { !$0.isWhitespace && !"-().".contains($0) }
        if digits.hasPrefix("00") { digits = "+" + digits.dropFirst(2) }
        if digits.hasPrefix("+") {
            guard digits.hasPrefix(prefix) else { return nil }
            digits.removeFirst(prefix.count)
        } else if !trunk.isEmpty && digits.hasPrefix(trunk) {
            digits.removeFirst(trunk.count)
        }
        guard (6...15).contains(prefix.count - 1 + digits.count),
              digits.utf8.allSatisfy({ (48...57).contains($0) }),
              digits.range(of: "^(?:" + pattern + ")$", options: .regularExpression) != nil else { return nil }
        return prefix + digits
    }
}
