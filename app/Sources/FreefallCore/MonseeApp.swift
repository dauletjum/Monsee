import Foundation

/// Identity and endpoint of the Monsee macOS bundle. The upstream CLI and
/// unbundled Swift targets keep their existing defaults.
public enum MonseeApp {
    public static let identifier = "io.github.dauletjum.monsee.mvp"
    public static let active = Bundle.main.bundleIdentifier == identifier
    public static var name: String { active ? "Monsee" : "Freefall" }
    public static let model = "qwen3-vl:4b-instruct"
    public static let modelContext = 8192
    public static let ollamaURL = "http://127.0.0.1:11434/v1"
    public static let brainURL = "ws://127.0.0.1:8782/v1/session"
    public static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(active ? "Monsee2" : name, isDirectory: true)
    }
    public static var configFile: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/monsee.toml") }
    public static var brainEnvironment: [String: String] {
        var environment = ProcessInfo.processInfo.environment.filter { ["HOME", "PATH", "TMPDIR", "LANG"].contains($0.key) }
        if active { environment["MONSEE_LOCAL_APP"] = "1" }
        environment["FREEFALL_DATA_DIR"] = support.appendingPathComponent("brain", isDirectory: true).path
        return environment
    }
}
