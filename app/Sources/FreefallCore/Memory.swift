import Foundation

/// A small local memory of the user's recent tasks and stated preferences.
///
/// Stored only in `~/.freefall/memory.json` (folder 0700, file 0600). It
/// leaves the Mac only inside the planner prompt sent to the model the user
/// chose (`memory.set`, PROTOCOL.md). Viewable and clearable in Settings.
public final class MemoryStore {
    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public var text: String
        public var at: Date
        public var browser: String?
        public var id: String { "\(at.timeIntervalSince1970)|\(text)" }
        public init(text: String, at: Date, browser: String? = nil) {
            self.text = text
            self.at = at
            self.browser = browser
        }
    }

    public struct InterfaceRoute: Codable, Equatable, Sendable {
        public struct Step: Codable, Equatable, Sendable {
            public let index: Int
            public let signature: String

            public init(index: Int, signature: String) {
                self.index = index
                self.signature = signature
            }
        }

        public let application: String
        public let version: String
        public let control: String
        public let steps: [Step]

        public init(application: String, version: String, control: String, steps: [Step]) {
            self.application = application
            self.version = version
            self.control = control
            self.steps = steps
        }
    }

    public struct Scenario: Codable, Equatable, Sendable {
        public enum Step: Codable, Equatable, Sendable {
            case openApp(bundleID: String)
            case openDownloads
            case closeWindow(bundleID: String)
        }

        public static let maxSteps = 12
        public let name: String
        public let steps: [Step]

        public init(name: String, steps: [Step]) {
            self.name = name
            self.steps = steps
        }

        public var key: String { Self.key(name) }

        public static func key(_ name: String) -> String {
            name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
        }
    }

    public struct Contents: Codable, Equatable, Sendable {
        public var version = 1
        public var tasks: [Entry] = []
        public var preferences: [Entry] = []
        public var interfaceRoutes: [InterfaceRoute]?
        public var scenarios: [Scenario]?
        public init() {}
        public var isEmpty: Bool {
            tasks.isEmpty && preferences.isEmpty && interfaceRoutes?.isEmpty != false && scenarios?.isEmpty != false
        }
    }

    public static let maxTasks = 12
    public static let maxPreferences = 12
    public static let maxEntryChars = 200
    public static let maxContextChars = 1_500

    public let directory: URL
    public var url: URL { directory.appendingPathComponent("memory.json") }
    public private(set) var contents = Contents()

    public static var defaultDirectory: URL {
        MonseeApp.active ? MonseeApp.support : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".freefall")
    }

    public init(directory: URL = MemoryStore.defaultDirectory) {
        self.directory = directory
        contents = load()
    }

    public func load() -> Contents {
        guard let d = try? Data(contentsOf: url) else { return Contents() }
        return (try? JSONDecoder.memory.decode(Contents.self, from: d)) ?? Contents()
    }

    /// Record a task the user asked for, plus the preference it states, if any.
    public func record(task: String, at now: Date = Date()) {
        guard let t = Self.clean(task) else { return }
        contents.tasks.removeAll { $0.text.caseInsensitiveCompare(t) == .orderedSame }
        contents.tasks.insert(Entry(text: t, at: now), at: 0)
        contents.tasks = Array(contents.tasks.prefix(Self.maxTasks))
        _ = appendPreference(from: task, at: now)
        try? save()
    }

    public func recordPreference(from task: String, at now: Date = Date()) {
        if appendPreference(from: task, at: now) { try? save() }
    }

    private func appendPreference(from task: String, at now: Date) -> Bool {
        guard let preference = Self.statedPreference(in: task).flatMap(Self.clean) else { return false }
        contents.preferences.removeAll { $0.text.caseInsensitiveCompare(preference) == .orderedSame }
        contents.preferences.insert(Entry(text: preference, at: now), at: 0)
        contents.preferences = Array(contents.preferences.prefix(Self.maxPreferences))
        return true
    }

    public func rememberBrowserPreference(_ bundleID: String, label: String, at now: Date = Date()) throws {
        var next = contents
        next.preferences.removeAll { $0.browser != nil || $0.text == label }
        next.preferences.insert(Entry(text: label, at: now, browser: bundleID), at: 0)
        next.preferences = Array(next.preferences.prefix(Self.maxPreferences))
        try save(next)
        contents = next
    }

    /// Replace or remove one exact entry. Keep its position and report write failures.
    public func updatePreference(_ entry: Entry, replacement: String?) throws {
        guard let index = contents.preferences.firstIndex(of: entry) else { throw MemoryError.preferenceChanged }
        var next = contents
        if let replacement {
            guard Self.validPreferenceText(replacement), let clean = Self.clean(replacement) else {
                throw MemoryError.invalidPreference
            }
            guard !next.preferences.enumerated().contains(where: {
                $0.offset != index && $0.element.text.caseInsensitiveCompare(clean) == .orderedSame
            }) else { throw MemoryError.duplicatePreference }
            next.preferences[index] = Entry(text: clean, at: entry.at)
        } else {
            next.preferences.remove(at: index)
        }
        try save(next)
        contents = next
    }

    public func rememberInterfaceRoute(_ route: InterfaceRoute) throws {
        var next = contents
        var routes = next.interfaceRoutes ?? []
        routes.removeAll { $0.application == route.application && $0.control == route.control }
        routes.insert(route, at: 0)
        next.interfaceRoutes = Array(routes.prefix(64))
        guard next != contents else { return }
        try save(next)
        contents = next
    }

    /// Compare the existing record before replacing or removing it.
    public func changeScenario(_ scenario: Scenario?, replacing previous: Scenario?) throws {
        guard let key = scenario?.key ?? previous?.key else { return }
        var next = contents
        var scenarios = next.scenarios ?? []
        let index = scenarios.firstIndex { $0.key == key }
        if let previous {
            guard let index, scenarios[index] == previous else { throw MemoryError.scenarioChanged }
        } else if index != nil {
            throw MemoryError.duplicateScenario
        }
        if let scenario {
            guard (1...60).contains(scenario.name.count), Self.validPreferenceText(scenario.name),
                  (1...Scenario.maxSteps).contains(scenario.steps.count) else { throw MemoryError.invalidScenario }
            if let index { scenarios[index] = scenario }
            else {
                guard scenarios.count < 32 else { throw MemoryError.invalidScenario }
                scenarios.append(scenario)
            }
        } else if let index {
            scenarios.remove(at: index)
        }
        next.scenarios = scenarios
        try save(next)
        contents = next
    }

    public func clear() throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        contents = Contents()
    }

    public func save() throws { try save(contents) }

    /// Write with 0600 in a 0700 folder; refuses a folder another user owns or can write.
    private func save(_ next: Contents) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let attrs = try fm.attributesOfItem(atPath: directory.path)
        let owner = (attrs[.ownerAccountID] as? NSNumber)?.uint32Value
        let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        guard owner == getuid(), mode & 0o022 == 0 else { throw MemoryError.folderNotPrivate }
        let data = try JSONEncoder.memory.encode(next)
        let tmp = directory.appendingPathComponent(".memory.json.tmp")
        try? fm.removeItem(at: tmp)
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw MemoryError.writeFailed
        }
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: url)
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// The short context the planner gets ("" when empty).
    public func context() -> String { Self.context(contents) }

    public func preferencesContext() -> String {
        var preferences = Contents()
        preferences.preferences = contents.preferences
        return Self.context(preferences)
    }

    public static func context(_ c: Contents) -> String {
        guard !c.isEmpty else { return "" }
        var lines: [String] = []
        if !c.preferences.isEmpty { lines.append("Stated preferences: " + c.preferences.map(\.text).joined(separator: " | ")) }
        if !c.tasks.isEmpty { lines.append("Recent tasks (newest first): " + c.tasks.map(\.text).joined(separator: " | ")) }
        return lines.joined(separator: "\n").prefixScalars(maxContextChars)  // well under WireLimits.memoryChars
    }

    /// "Remember that I use Arc", "I prefer dark mode", "always reply in French".
    public static func statedPreference(in text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = t.lowercased()
        for p in ["remember that ", "remember: ", "remember ", "запомни, что ", "запомни что ", "запомни: ", "запомни "]
        where lower.hasPrefix(p) {
            return String(t.dropFirst(p.count))
        }
        for p in ["i prefer ", "i always ", "i never ", "i like ", "i use ", "call me ", "always ", "never ", "my name is ",
                  "я предпочитаю ", "я всегда ", "я никогда ", "мне нравится ", "меня зовут "]
        where lower.hasPrefix(p) {
            return t
        }
        return nil
    }

    /// One line, capped, with anything that looks like a key or password dropped.
    static func clean(_ text: String) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init).filter { !looksSecret($0) }
        let lower = text.lowercased()
        if ["password", "passcode", "api key", "secret", "token", "парол", "секрет", "токен", "ключ api"].contains(where: lower.contains) { return nil }
        let t = words.joined(separator: " ")
        guard !t.isEmpty else { return nil }
        return String(t.prefix(maxEntryChars))
    }

    public static func validPreferenceText(_ text: String) -> Bool {
        guard let clean = clean(text) else { return false }
        return clean == text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func looksSecret(_ w: String) -> Bool {
        let core = w.trimmingCharacters(in: .punctuationCharacters)
        guard core.count >= 20 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./+="))
        guard core.unicodeScalars.allSatisfy(allowed.contains) else { return false }
        return core.contains(where: \.isNumber) && core.contains(where: \.isLetter)
    }
}

public enum MemoryError: Error, Equatable {
    case folderNotPrivate, writeFailed, preferenceChanged, invalidPreference, duplicatePreference
    case scenarioChanged, duplicateScenario, invalidScenario
}

/// Which task updates go into memory: only tasks the user started (typed,
/// spoken or re-activated), when they become active, with memory on and
/// outside the first-run dry run. A task the model added (`task add
/// "Always ..."`) never becomes a stored task or preference.
public enum MemoryPolicy {
    public static func remembers(_ t: TaskUpdated, memoryOn: Bool, firstRun: Bool) -> Bool {
        memoryOn && !firstRun && t.startedByUser && t.state == "active"
    }
}

extension JSONEncoder {
    static var memory: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }
}

extension JSONDecoder {
    static var memory: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
