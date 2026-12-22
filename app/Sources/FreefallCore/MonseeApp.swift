import Foundation

/// Identity and endpoint of the Monsee macOS bundle. The upstream CLI and
/// unbundled Swift targets keep their existing defaults.
public enum MonseeApp {
    public static let identifier = "io.github.dauletjum.monsee"
    public static let active = Bundle.main.bundleIdentifier == identifier
    public static var name: String { active ? "Monsee" : "Freefall" }
    public static let model = "qwen3-vl:4b-instruct"
    public static let ollamaURL = "http://127.0.0.1:11434/v1"
    public static let brainURL = "ws://127.0.0.1:8780/v1/session"
    public static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name, isDirectory: true)
    }
    public static var configFile: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/monsee.toml") }
    public static var brainEnvironment: [String: String] {
        var environment = ProcessInfo.processInfo.environment.filter { ["HOME", "PATH", "TMPDIR", "LANG"].contains($0.key) }
        environment["FREEFALL_DATA_DIR"] = support.appendingPathComponent("brain", isDirectory: true).path
        return environment
    }
}
