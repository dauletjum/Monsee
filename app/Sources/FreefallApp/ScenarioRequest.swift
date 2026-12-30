import AppKit
import FreefallClient
import FreefallCore

enum ScenarioRequest: Equatable {
    case review(String), record(String), edit(String), run(String), remove(String), list, finish

    static func parse(_ input: String) -> Self? {
        switch SpokenTask.bare(input) {
        case "покажи сценарии", "list routines": return .list
        case "сохрани сценарий", "сохрани команду", "save routine": return .finish
        default: break
        }
        let request = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = request.wholeMatch(of: #/(?i)(прочитай сценарий|read routine|запомни команду|remember command|измени сценарий|edit routine|запусти сценарий|run routine|удали сценарий|delete routine)\s+(?:«([^»\r\n]+)»|"([^"\r\n]+)"|([^«»"\r\n]+?))[.!]?/#),
              let name = (match.2 ?? match.3 ?? match.4)?.trimmingCharacters(in: .whitespaces),
              !name.isEmpty else { return nil }
        switch match.1.lowercased() {
        case "прочитай сценарий", "read routine": return .review(name)
        case "запомни команду", "remember command": return .record(name)
        case "измени сценарий", "edit routine": return .edit(name)
        case "удали сценарий", "delete routine": return .remove(name)
        default: return .run(name)
        }
    }

    static func step(_ input: String) -> MemoryStore.Scenario.Step? {
        if SpokenTask.direct(input) == .downloads { return .openDownloads }
        // Only an explicit application name can be saved as a launch or close step.
        let request = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = request.wholeMatch(of: #/(?i)(открой(?: приложение)?|open(?: app)?|закрой окно приложения|close window of)\s+(?:«([^»\r\n]+)»|"([^"\r\n]+)"|([\p{L}\p{N} .-]+?))[.!]?/#),
              let name = (match.2 ?? match.3 ?? match.4)?.trimmingCharacters(in: .whitespaces),
              SpokenTask.single(name),
              case .app(let path)? = ApplicationNames.spoken(name),
              let identifier = Bundle(url: URL(fileURLWithPath: path))?.bundleIdentifier,
              identifier != Bundle.main.bundleIdentifier else { return nil }
        return ["закрой окно приложения", "close window of"].contains(match.1.lowercased())
            ? .closeWindow(bundleID: identifier)
            : .openApp(bundleID: identifier)
    }
}
