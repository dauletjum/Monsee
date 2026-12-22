import AppKit
import Darwin
import FreefallClient
import FreefallCore
import SwiftUI

/// `--self-test DIR`: proves this copy of the app works on this Mac,
/// the way a first launch would, without touching the user's setup.
///
/// It walks the onboarding to the model page, picks the Demo model the way
/// the "Use the Demo model" button does, then shows the disclosure page and
/// asks for the dry run before accepting it: the gate must hold (no brain, no
/// session, so no frame). It then accepts the way "I understand" does, and the
/// waiting first-run dry run starts: the app starts its own brain (the bundled
/// one in a DMG build) on a free loopback port and waits for the scripted plan
/// to finish. Settings live in a
/// throwaway defaults suite, history is off, no Keychain item is read, and the
/// session runs without screen capture or the input tap (it sends plain gray
/// frames, which the scripted Demo model never looks at), so no permission is
/// asked, nothing on screen is recorded, and nothing is clicked or typed
/// (Demo is always a dry run).
///
/// Writes DIR/result.json, DIR/brain.log and three PNGs of the onboarding
/// window (rendered from the app's own views, not a screen capture). Exits 0
/// when the dry run finished. `--self-test-ollama DIR` uses the normal Monsee
/// brain and expects Qwen to identify the gray frames via local Ollama.
enum SelfTest {
    static let suite = "ai.freefall.app.selftest"
    static var keep: [AnyObject] = []
    static var started = Date()
    static var result: [String: Any] = [:]

    static func run(outDir: String, checkOllama: Bool = false, timeout: TimeInterval = 90) {
        guard !checkOllama || MonseeApp.active else { exit(2) }
        let out = URL(fileURLWithPath: outDir, isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let testSuite = "\(Bundle.main.bundleIdentifier ?? suite).selftest.\(UUID().uuidString)"
        guard let store = UserDefaults(suiteName: testSuite) else { exit(2) }
        let port = freePort()
        store.set("Demo", forKey: "provider")  // never the first-model pick: no key lookup, no Codex, no Ollama
        HistoryStore.enabled = false

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let state = AppState(store: store, memory: MemoryStore(directory: out.appendingPathComponent("memory")), localOnly: checkOllama)
        state.brainURL = "ws://127.0.0.1:\(port)/v1/session"
        state.brainKeys = { _ in [:] }
        state.savedKeyAccounts = { [] }
        state.recordReadiness = { _ in }
        state.quietSessions = true
        state.brain.baseEnvironment["FREEFALL_DATA_DIR"] = out.appendingPathComponent("brain-data").path
        state.brain.logURL = out.appendingPathComponent("brain.log")
        result = ["bundle": Bundle.main.bundlePath, "bundle_id": Bundle.main.bundleIdentifier ?? "", "port": port, "ok": false]

        // Onboarding, model page: pick the Demo model as the button does.
        let w = window(OnboardingView(state: state, flow: .walked(to: .agent)))
        if !checkOllama { state.useDemoModel() }
        result["provider"] = state.provider
        result["provider_spec"] = state.providerSpec
        var disclosureRequests = 0
        state.showDisclosure = { disclosureRequests += 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            png(w, to: out.appendingPathComponent("onboarding-model.png"))
            // Onboarding, share page: the disclosure. Ask for the dry run
            // before accepting it: the gate must hold (no brain, no session,
            // so no frame) and ask for the disclosure instead.
            w.contentViewController = NSHostingController(rootView: OnboardingView(state: state, flow: .walked(to: .share)))
            result["disclosure_accepted_at_start"] = state.disclosureAccepted
            if checkOllama {
                state.runDemo(text: """
                    Look at the image and identify the color covering it. Use a single English color word.
                    Respond with two command lines: say "the color" then done "the color". Use the actual color in both lines.
                    """)
            } else {
                state.runDemo()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                png(w, to: out.appendingPathComponent("onboarding-disclosure.png"))
                let held = !state.disclosureAccepted && state.session == nil && !state.brain.running
                    && state.brain.lastCommand == nil && state.needsDisclosure && disclosureRequests > 0
                result["disclosure_gate_held"] = held
                // "I understand" (ShareConsent) calls acceptDisclosure(); the
                // waiting dry run then connects. Onboarding, dry-run page.
                started = Date()
                state.acceptDisclosure()
                w.contentViewController = NSHostingController(rootView: OnboardingView(state: state, flow: .walked(to: .practice)))
                poll(state, window: w, out: out, testSuite: testSuite, checkOllama: checkOllama,
                     deadline: Date().addingTimeInterval(timeout))
            }
        }
        app.run()
    }

    static func poll(_ state: AppState, window w: NSWindow, out: URL, testSuite: String, checkOllama: Bool, deadline: Date) {
        if state.demo == .running && Date() < deadline {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                poll(state, window: w, out: out, testSuite: testSuite, checkOllama: checkOllama, deadline: deadline)
            }
            return
        }
        result["seconds"] = (Date().timeIntervalSince(started) * 10).rounded() / 10
        switch state.demo {
        case .done(let planned, let said):
            let words = said.lowercased().split(whereSeparator: { !$0.isLetter })
            let gray = words.contains("gray") || words.contains("grey")
            result["ok"] = result["disclosure_gate_held"] as? Bool == true
                && (!checkOllama || (gray && state.brain.lastCommand?.arguments.contains("ollama:\(MonseeApp.model)") == true))
            result["demo"] = "done"
            result["planned_steps"] = planned
            result["said"] = said
        case .failed(let why): result["demo"] = "failed: " + why
        case .running: result["demo"] = "timed out"
        case .idle: result["demo"] = "never started"
        }
        if let cmd = state.brain.lastCommand {
            result["brain_executable"] = cmd.executable
            result["brain_arguments"] = cmd.arguments
            result["brain_bundled"] = cmd.bundled
        }
        let log = (try? String(contentsOf: state.brain.logURL, encoding: .utf8)) ?? ""
        result["brain_python_line"] = log.split(separator: "\n").first { $0.hasPrefix("brain python:") }.map(String.init) ?? ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            png(w, to: out.appendingPathComponent("onboarding-dry-run.png"))
            state.session?.close()
            state.brain.stop()
            UserDefaults.standard.removePersistentDomain(forName: testSuite)
            if let d = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                try? d.write(to: out.appendingPathComponent("result.json"))
                FileHandle.standardOutput.write(d + Data("\n".utf8))
            }
            exit(result["ok"] as? Bool == true ? 0 : 1)
        }
    }

    /// The onboarding window, off screen: rendered for the PNGs, never in the user's way.
    static func window<V: View>(_ view: V) -> NSWindow {
        let w = NSWindow(contentViewController: NSHostingController(rootView: view))
        w.styleMask = [.titled, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        w.orderFrontRegardless()
        keep.append(w)
        return w
    }

    static func png(_ w: NSWindow, to url: URL) {
        guard let v = w.contentView else { return }
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    /// A loopback port nobody listens on, so the test starts its own brain
    /// even when another brain already runs on 8765.
    static func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return Int(UInt16(bigEndian: addr.sin_port))
    }
}
