import Foundation
import FreefallCore

/// Exact names published by the application, including those for locales
/// other than the current user's. No substring or frontmost-app fallback.
public enum ApplicationNames {
    /// How a name matched a bundle. `identity`: its filename, bundle
    /// identifier, or a name in its own Info.plist. `localized`: only a
    /// translated name from one of its InfoPlist.strings.
    enum Match: Equatable { case identity, localized }

    static func match(_ query: String, url: URL) -> Match? {
        func equal(_ candidate: String?) -> Bool {
            candidate?.caseInsensitiveCompare(query) == .orderedSame
        }
        if equal(url.lastPathComponent) || equal(url.deletingPathExtension().lastPathComponent) { return .identity }
        guard let bundle = Bundle(url: url) else { return nil }
        if equal(bundle.bundleIdentifier) { return .identity }
        let keys = ["CFBundleDisplayName", "CFBundleName"]
        if keys.contains(where: { equal(bundle.infoDictionary?[$0] as? String) }) { return .identity }
        for key in keys {
            for tag in bundle.localizations {
                let value: String?
                if #available(macOS 15.4, *), tag != "Base" {
                    value = bundle.localizedString(forKey: key, value: nil, table: "InfoPlist",
                                                   localizations: [Locale.Language(identifier: tag)])
                } else {
                    value = bundle.url(forResource: tag, withExtension: "lproj")
                        .flatMap { Bundle(url: $0) }?.localizedString(forKey: key, value: nil, table: "InfoPlist")
                }
                if value != key, equal(value) { return .localized }
            }
        }
        return nil
    }

    static func matches(_ query: String, url: URL) -> Bool { match(query, url: url) != nil }

    public static func spokenDirectories(home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> [String] {
        OpenTarget.appDirectories(home: home) + ["/System/Library/CoreServices"]
    }

    private static let aliases = ["дискорд": "Discord", "телеграм": "Telegram", "телеграмм": "Telegram",
                       "сафари": "Safari", "файндер": "Finder", "чат джипити": "ChatGPT", "чат gpt": "ChatGPT"]

    /// Multiword goals must match a complete application name. Never use a
    /// fuzzy prefix of a content request to launch a different application.
    public static func openingTarget(_ name: String, directories: [String] = spokenDirectories()) -> OpenTarget? {
        if name.split(whereSeparator: \.isWhitespace).count > 1 {
            if let exact = installed(name, directories: directories) { return exact }
            guard let alias = aliases[name.lowercased()] else { return nil }
            return installed(alias, directories: directories)
        }
        return spoken(name, directories: directories)
    }

    /// Spoken names: exact installed match, then one unique similar app.
    /// Ambiguous names open nothing.
    public static func spoken(_ name: String, directories: [String] = spokenDirectories()) -> OpenTarget? {
        if let exact = installed(name, directories: directories) { return exact }
        let query = name.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, !query.contains("/"), !query.hasPrefix("~") else { return nil }
        // Transcription aliases apply only to a complete application name.
        // An exact installed name still wins over every alias.
        if let alias = aliases[query.lowercased()] { return installed(alias, directories: directories) }
        let forms = spokenForms(query)
        let fm = FileManager.default
        var hits: [URL] = []
        for dir in directories {
            let urls = (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? []
            for url in urls where url.pathExtension.lowercased() == "app" {
                if names(of: url).contains(where: { label in forms.contains { similar($0, to: label) } }) {
                    hits.append(url)
                }
            }
        }
        let unique = Array(Set(hits.map(\.path)))
        guard unique.count == 1, let path = unique.first else { return nil }
        return .app(path: path)
    }

    static func spokenForms(_ name: String) -> [String] {
        let raw = name.trimmingCharacters(in: .whitespaces)
        var forms = [raw, latinized(raw)]
        if raw.count >= 5, let last = raw.last, "аеёиоуыэюяaeiouy".contains(last) {
            let stem = String(raw.dropLast())
            forms.append(stem)
            forms.append(latinized(stem))
        }
        return Array(Set(forms.map { $0.lowercased() }.filter { !$0.isEmpty }))
    }

    static func latinized(_ text: String) -> String {
        var value = text.lowercased()
        let clusters = [
            ("щ", "sch"), ("ш", "sh"), ("ч", "ch"), ("ж", "zh"), ("кс", "x"),
            ("ай", "i"), ("ей", "ey"), ("ий", "y"), ("ой", "oy"),
            ("ю", "yu"), ("я", "ya"), ("ё", "yo"), ("х", "h"), ("ц", "c"),
        ]
        for (from, to) in clusters { value = value.replacingOccurrences(of: from, with: to) }
        let letters: [Character: String] = [
            "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "з": "z",
            "и": "i", "й": "y", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o",
            "п": "p", "р": "r", "с": "s", "т": "t", "у": "u", "ф": "f", "ы": "y",
            "э": "e", "ь": "", "ъ": "",
        ]
        return String(value.map { letters[$0] ?? String($0) }.joined())
    }

    static func similar(_ query: String, to label: String) -> Bool {
        let asked = query.lowercased()
        let name = label.lowercased()
        if asked == name { return true }
        if asked.count >= 4, name.hasPrefix(asked) || name.split(separator: " ").contains(where: { $0 == asked || $0.hasPrefix(asked) }) {
            return true
        }
        return editClose(asked, name)
    }

    private static func editClose(_ source: String, _ target: String) -> Bool {
        let a = Array(source), b = Array(target)
        guard (4...80).contains(a.count), abs(a.count - b.count) <= 1 else { return false }
        if a.count == b.count {
            let differences = a.indices.filter { a[$0] != b[$0] }
            if differences.count == 1 { return true }
            guard differences.count == 2 else { return false }
            return differences[0] + 1 == differences[1] && a[differences[0]] == b[differences[1]] && a[differences[1]] == b[differences[0]]
        }
        let (short, long) = a.count < b.count ? (a, b) : (b, a)
        let mismatch = short.indices.first { short[$0] != long[$0] } ?? short.count
        return short[mismatch...].elementsEqual(long[(mismatch + 1)...])
    }

    private static func names(of url: URL) -> [String] {
        var found = [url.lastPathComponent, url.deletingPathExtension().lastPathComponent]
        guard let bundle = Bundle(url: url) else { return found }
        if let id = bundle.bundleIdentifier { found.append(id) }
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let value = bundle.infoDictionary?[key] as? String { found.append(value) }
            for tag in bundle.localizations {
                let value: String?
                if #available(macOS 15.4, *), tag != "Base" {
                    value = bundle.localizedString(forKey: key, value: nil, table: "InfoPlist",
                                                   localizations: [Locale.Language(identifier: tag)])
                } else {
                    value = bundle.url(forResource: tag, withExtension: "lproj")
                        .flatMap { Bundle(url: $0) }?.localizedString(forKey: key, value: nil, table: "InfoPlist")
                }
                if let value, value != key { found.append(value) }
            }
        }
        return found
    }

    /// Fallback when the ordinary filename and running-app lookups miss.
    /// A localized name never wins over another app's identity: when any
    /// bundle matches by filename, bundle identifier or Info.plist name, only
    /// those count. Two matches at the deciding level resolve to nothing.
    public static func installed(_ name: String, directories: [String] = OpenTarget.appDirectories(
        home: FileManager.default.homeDirectoryForCurrentUser.path
    )) -> OpenTarget? {
        let fm = FileManager.default
        let query = name.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, !query.contains("/"), !query.hasPrefix("~") else { return nil }
        var identity: [URL] = [], localized: [URL] = []
        for dir in directories {
            let urls = (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? []
            for url in urls where url.pathExtension.lowercased() == "app" {
                switch match(query, url: url) {
                case .identity?: identity.append(url)
                case .localized?: localized.append(url)
                case nil: break
                }
            }
        }
        let hits = identity.isEmpty ? localized : identity
        guard hits.count == 1, let url = hits.first else { return nil }
        return .app(path: url.path)
    }
}
