#if DEBUG
import AppKit
import ApplicationServices
import FreefallClient
import FreefallCore
import SwiftUI

/// Tests the signed app on this Mac with disposable content only. Results
/// contain pass/fail and timing, not frames, browser contents or audio.
@MainActor
enum ProductCheck {
    static func run() async -> [String: Any] {
        var checks: [String: Bool] = [:]
        var metrics: [String: Double] = [:]
        var details: [String: String] = [:]
        func result() -> [String: Any] {
            ["passed": !checks.isEmpty && checks.values.allSatisfy { $0 }, "checks": checks, "timings_ms": metrics, "details": details]
        }
        checks["screen_capture_permission"] = ScreenCapturer.hasPermission
        checks["accessibility_permission"] = AXPermission.trusted
        guard checks.values.allSatisfy({ $0 }) else { return result() }

        let name = "MonseeCheck-\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let page = root.appendingPathComponent("monsee-browser.html")
        let text = root.appendingPathComponent("\(name).txt")
        let browserTitle = "Monsee browser check \(name)"
        let html = """
        <!doctype html><meta charset="utf-8"><title>\(browserTitle)</title>
        <main style="font: 28px system-ui; padding: 2rem">
          <h1>Monsee test messenger</h1>
          <p>Accessibility fixture. All contacts and messages are synthetic.</p>
          <nav aria-label="Conversations">
            <button type="button" style="font: inherit" onclick="document.getElementById('status').textContent='Orchid conversation open'">Orchid Lab</button>
            <button type="button" style="font: inherit" onclick="document.getElementById('status').textContent='Maple conversation open'">Maple Lab</button>
          </nav>
          <p role="status" id="status">No conversation selected</p>
          <label for="draft">Message draft</label><textarea id="draft"></textarea>
          <p>No send control. This local file does not use a network.</p>
        </main>
        """
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try html.write(to: page, atomically: true, encoding: .utf8)
            try "Monsee check: synthetic local report\n".write(to: text, atomically: true, encoding: .utf8)
        } catch {
            checks["fixture_files"] = false
            return result()
        }
        defer { try? FileManager.default.removeItem(at: root) }
        checks["fixture_files"] = true

        guard let defaults = UserDefaults(suiteName: name) else { return result() }
        defer { defaults.removePersistentDomain(forName: name) }
        HistoryStore.enabled = false
        let state = AppState(store: defaults)
        state.voiceLanguage = "en"
        state.captureMode = .app
        state.privateApp = "Safari"
        state.voiceOn = false  // voice/microphone are verified by the separate signed voice and foundation checks
        state.acceptDisclosure()  // isolated preferences; the capture target is the test browser only
        defer { state.session?.close(); state.brain.stop() }

        let home = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 465),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        home.isReleasedWhenClosed = false
        home.title = "Monsee product check"
        home.contentView = NSHostingView(rootView: MonseeHomeView(state: state, maximumHeight: 465))
        home.center()
        home.makeKeyAndOrderFront(nil)
        let selfAX = AXNode.application(pid: ProcessInfo.processInfo.processIdentifier)
        func find(_ root: AXNode, _ name: String, role: String? = nil) -> AXNode? {
            root.first(maxNodes: 500) {
                (role == nil || role == $0.role) && [$0.title, $0.label, $0.value].contains(name)
            }
        }
        func has(_ root: AXNode, _ name: String, role: String? = nil) -> Bool {
            find(root, name, role: role) != nil
        }
        _ = await until(2) { has(selfAX, "Describe screen", role: "AXButton") }
        checks["home_describe_button"] = has(selfAX, "Describe screen", role: "AXButton")
        checks["home_talk_button"] = has(selfAX, "Talk", role: "AXButton")
        checks["home_stop_button"] = has(selfAX, "Stop", role: "AXButton")
        checks["home_typed_input"] = has(selfAX, "Ask a question or give a command", role: "AXTextField")
        checks["home_send_button"] = has(selfAX, "Send", role: "AXButton")
        checks["home_repeat_button"] = has(selfAX, "Repeat answer", role: "AXButton")
        checks["blank_request_disables_send"] = find(selfAX, "Send", role: "AXButton")?.enabled == false
        state.draft = "Describe this screen"
        checks["draft_enables_send"] = await until(2) { find(selfAX, "Send", role: "AXButton")?.enabled == true }
        state.draft = ""
        checks["repeat_disabled_without_answer"] = find(selfAX, "Repeat answer", role: "AXButton")?.enabled == false
        checks["stop_accessibility_action"] = find(selfAX, "Stop", role: "AXButton")?.perform(kAXPressAction) == true
        checks["stop_pauses_app"] = await until(2) { state.label == .paused }
        checks["home_continue_button"] = await until(2) { has(selfAX, "Continue", role: "AXButton") }
        checks["continue_accessibility_action"] = find(selfAX, "Continue", role: "AXButton")?.perform(kAXPressAction) == true
        checks["continue_unpauses_app"] = await until(2) { state.label != .paused }
        state.overlay.model.requestConfirm(id: "fixture-check", summary: "Confirm the test", countdown: 10)
        checks["confirmation_exposes_approve"] = await until(2) { has(selfAX, "Confirm", role: "AXButton") }
        checks["confirmation_exposes_cancel"] = has(selfAX, "Cancel", role: "AXButton")
        state.ask("Cancel")
        checks["explicit_cancel_dismisses_confirmation"] = state.overlay.model.confirm == nil
        state.voiceLanguage = "ru"
        checks["home_russian_talk_button"] = await until(2) { has(selfAX, "Говорить", role: "AXButton") }
        state.voiceLanguage = "en"
        home.close()

        guard let safari = await open(page, in: "com.apple.Safari") else {
            checks["safari_fixture_open"] = false
            return result()
        }
        let ax = AXNode.application(pid: safari.processIdentifier)
        func fixtureWindow() -> AXNode? { ax.windows.first { $0.title == browserTitle } }
        checks["safari_fixture_open"] = await until(5) { fixtureWindow() != nil && safari.isActive }
        guard checks["safari_fixture_open"] == true else { return result() }
        checks["browser_conversation_control"] = fixtureWindow().map { has($0, "Orchid Lab", role: "AXButton") } ?? false
        checks["browser_initial_status"] = fixtureWindow().map { has($0, "No conversation selected") } ?? false
        state.pickFirstModel { state.connect() }
        checks["loopback_session"] = await until(30) {
            state.status == .connected && state.session?.lastScreenJPEG != nil
        }
        if checks["loopback_session"] == true, safari.isActive, fixtureWindow() != nil {
            let t = ProcessInfo.processInfo.systemUptime
            state.ask("Describe this screen")
            checks["describe_begins"] = await until(22) { state.answer != nil && !state.answerIsProblem }
            if checks["describe_begins"] == true {
                metrics["describe_first_text"] = (ProcessInfo.processInfo.systemUptime - t) * 1000
            }
            checks["describe_completes"] = await until(22) { !state.describing && !state.answerIsProblem && state.answer != nil }
            if checks["describe_completes"] == true {
                metrics["describe_total"] = (ProcessInfo.processInfo.systemUptime - t) * 1000
            }
            state.ask("Describe this screen")
            state.stop()
            checks["stop_cancels_describe"] = state.label == .paused && !state.describing && state.session?.stopped == true
            var posted = false
            var actionError: String?
            if let session = state.session {
                let commandDone = session.events.commandDone
                session.events.commandDone = { command, outcome in
                    if command.line.hasPrefix("click ") {
                        posted = outcome.ok
                        actionError = outcome.error?.split(separator: ":").first.map(String.init)
                        if let point = outcome.cursor, let frame = fixtureWindow()?.frame {
                            details["click_point_in_fixture"] = frame.contains(point) ? "yes" : "no"
                        }
                        if let note = outcome.localNote { details["click_blocker"] = note }
                    }
                    commandDone(command, outcome)
                }
                let error = session.events.error
                session.events.error = { event in
                    if actionError == nil { actionError = event.code }
                    error(event)
                }
            }
            state.ask("Click \"Orchid Lab\"")
            checks["new_request_leaves_pause"] = state.label != .paused && state.session?.stopped == false
            let ended = await until(16) {
                state.answerIsProblem || state.overlay.model.confirm != nil ||
                    (fixtureWindow().map { has($0, "Orchid conversation open") } ?? false)
            }
            checks["safari_click_changes_conversation"] = ended && (fixtureWindow().map { has($0, "Orchid conversation open") } ?? false)
            checks["safari_click_acknowledged"] = posted
            if !posted {
                let answer = state.answer ?? ""
                details["click"] = actionError ?? (
                    state.overlay.model.confirm != nil ? "needs_confirmation" :
                    answer.hasPrefix("I could not find") ? "unresolved_label" :
                    answer.hasPrefix("The screen is not available") ? "no_frame" :
                    answer.hasPrefix("Could not click") ? "command_not_done" :
                    state.answerIsProblem ? "readiness_error" : "no_action_result"
                )
                details["click_task"] = state.tasks.last(where: { $0.title.hasPrefix("click ") })?.state ?? "not_started"
                if let blocker = details["click_blocker"] {
                    checks["blocked_click_leaves_fixture_unchanged"] = fixtureWindow().map { has($0, "No conversation selected") } ?? false
                    checks["blocked_click_names_blocker"] = await until(3) {
                        (state.answer ?? "").contains(blocker.replacingOccurrences(of: "Blocked by ", with: ""))
                    }
                }
            }
            state.stop()
            if let session = state.session,
               let pcm = try? await VoiceCheck.synthesize("Stop.", locale: Locale(identifier: "en-US")) {
                var recognized = false
                let route = session.events.transcribed
                session.events.transcribed = { text, stop in
                    recognized = stop && SpokenTask.isStop(text)
                    route?(text, stop)
                }
                state.resumeFromStop()
                session.beginTalk()
                for (i, start) in stride(from: 0, to: pcm.count, by: 4_800).enumerated() {
                    let end = min(start + 4_800, pcm.count)
                    session.sendAudio(pcm.subdata(in: start..<end), seq: UInt32(i + 1))
                }
                session.endAudio()
                checks["local_voice_recognizes_stop"] = await until(15) { recognized }
                checks["local_voice_stop_reaches_app"] = state.label == .paused && session.stopped
                session.events.transcribed = route
            } else {
                checks["local_voice_fixture"] = false
            }
        }
        state.session?.close()

        // Inspect only the temporary test window/document, never other windows.
        if let finder = await open(root, in: "com.apple.finder") {
            let ax = AXNode.application(pid: finder.processIdentifier)
            checks["finder_opens_fixture_folder"] = await until(5) { ax.windows.contains { $0.title == name } }
            checks["finder_exposes_test_document"] = await until(3) {
                ax.windows.first { $0.title == name }.map { has($0, text.lastPathComponent) } ?? false
            }
        } else {
            checks["finder_opens_fixture_folder"] = false
        }
        if let editor = await open(text, in: "com.apple.TextEdit") {
            let ax = AXNode.application(pid: editor.processIdentifier)
            checks["textedit_opens_test_document"] = await until(5) { ax.windows.contains { $0.title.contains(text.lastPathComponent) } }
            checks["textedit_exposes_document_text"] = await until(3) {
                ax.windows.first { $0.title.contains(text.lastPathComponent) }
                    .map { has($0, "Monsee check: synthetic local report\n") } ?? false
            }
            if let window = ax.windows.first(where: { $0.title.contains(text.lastPathComponent) }),
               let button = window.attr(kAXCloseButtonAttribute), CFGetTypeID(button) == AXUIElementGetTypeID() {
                _ = AXNode(button as! AXUIElement).perform(kAXPressAction)
            }
        } else {
            checks["textedit_opens_test_document"] = false
        }
        return result()
    }

    private static func open(_ item: URL, in bundle: String) async -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return nil }
        return try? await NSWorkspace.shared.open([item], withApplicationAt: app, configuration: .init())
    }

    private static func until(_ seconds: TimeInterval, _ predicate: () -> Bool) async -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < end {
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return predicate()
    }
}
#endif
