import AppKit
import ApplicationServices
import Foundation
import FreefallClient

/// A short Accessibility summary that can be spoken before the vision model answers.
enum NativeScreenSummary {
    static func isDescribeRequest(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["screen", "describe", "what is on", "what's on", "экран", "опиши", "что сейчас", "прочитай"].contains { t.contains($0) }
    }

    static func line(for app: NSRunningApplication) -> (text: String, ms: Double) {
        let t0 = ProcessInfo.processInfo.systemUptime
        let tree = AXNode.application(pid: app.processIdentifier)
        let name = app.localizedName ?? "the app"
        var buttons: [String] = []
        var fields: [String] = []
        var seen = 0
        func walk(_ node: AXNode, depth: Int) {
            guard seen < 80, depth < 8 else { return }
            seen += 1
            let label = [node.title, node.label, node.value ?? ""].first { !$0.isEmpty } ?? ""
            if node.role == (kAXButtonRole as String), !label.isEmpty, buttons.count < 6, !buttons.contains(label) {
                buttons.append(label)
            }
            if [kAXTextFieldRole as String, kAXTextAreaRole as String].contains(node.role) {
                let field = node.title.isEmpty ? (node.label.isEmpty ? "text field" : node.label) : node.title
                if fields.count < 4, !fields.contains(field) { fields.append(field) }
            }
            for child in node.children { walk(child, depth: depth + 1) }
        }
        walk(tree, depth: 0)
        var parts = ["\(name) is open."]
        if !fields.isEmpty { parts.append("Fields: \(fields.joined(separator: ", ")).") }
        if !buttons.isEmpty { parts.append("Buttons: \(buttons.joined(separator: ", ")).") }
        let ms = (ProcessInfo.processInfo.systemUptime - t0) * 1000
        return (parts.joined(separator: " "), ms)
    }

    static func frontApp() -> NSRunningApplication? {
        let own = Bundle.main.bundleIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier != own { return front }
        return NSWorkspace.shared.runningApplications.first {
            $0.activationPolicy == .regular && $0.bundleIdentifier != own && !$0.isTerminated
        }
    }
}

#if DEBUG
@MainActor
enum DescribeLatencyCheck {
    static func run(to path: String) -> Never {
        let fixtures = NSRunningApplication.runningApplications(withBundleIdentifier: "ai.freefall.fixture")
        var result: [String: Any] = ["passed": false]
        if fixtures.count == 1, let fixture = fixtures.first {
            fixture.activate()
            let summary = NativeScreenSummary.line(for: fixture)
            result["summary"] = summary.text
            result["ax_ms"] = summary.ms
            result["passed"] = summary.ms <= 300 && summary.text.lowercased().contains("search")
        } else {
            result["failure"] = "fixture"
        }
        let data = (try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        exit(result["passed"] as? Bool == true ? 0 : 1)
    }
}
#endif
