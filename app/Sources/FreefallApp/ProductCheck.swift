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
        if ProcessInfo.processInfo.environment["MONSEE_PRODUCT_COMMAND_ONLY"] == "1" {
            return await checkPlannedCommand()
        }
        if ProcessInfo.processInfo.environment["MONSEE_PRODUCT_STOP_LATENCY_ONLY"] == "1" {
            return await checkStopLatency()
        }
        if ProcessInfo.processInfo.environment["MONSEE_PRODUCT_UNDO_FILE_ONLY"] == "1" {
            return await checkFileUndo()
        }
        if ProcessInfo.processInfo.environment["MONSEE_PRODUCT_UNDO_NAV_ONLY"] == "1" {
            return await checkNavigationUndo()
        }
        if ProcessInfo.processInfo.environment["MONSEE_PRODUCT_UNDO_TEXT_ONLY"] == "1" {
            return await checkTextEditUndo()
        }
        if ProcessInfo.processInfo.environment["MONSEE_PRODUCT_RECOVERY_ONLY"] == "1" {
            return await checkRecovery()
        }
        if ProcessInfo.processInfo.environment["MONSEE_PRODUCT_MESSAGE_OFFER_ONLY"] == "1" {
            return await checkMessageOffer()
        }
        if ProcessInfo.processInfo.environment["MONSEE_PRODUCT_LATEST_MESSAGE_ONLY"] == "1" {
            return await checkMessageOffer(latestOnly: true)
        }
        if ProcessInfo.processInfo.environment["MONSEE_PRODUCT_HABITS_ONLY"] == "1" {
            return await checkBrowserHabits()
        }
        if ProcessInfo.processInfo.environment["MONSEE_PRODUCT_SCENARIOS_ONLY"] == "1" {
            return await checkScenarios()
        }
        if ProcessInfo.processInfo.environment["MONSEE_PRODUCT_SCENARIO_CLOSE_ONLY"] == "1" {
            return await checkScenarioClose()
        }
        if ProcessInfo.processInfo.environment["MONSEE_PRODUCT_TOOLBAR_ONLY"] == "1" {
            return await checkToolbarMemory()
        }
        if ProcessInfo.processInfo.environment["MONSEE_PRODUCT_DIALOGUE_ONLY"] == "1" {
            return await checkDialogue()
        }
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
          <nav aria-label="Archived conversations">
            <button type="button" style="font: inherit" onclick="document.getElementById('status').textContent='Archive selected'">Shared Archive</button>
            <button type="button" style="font: inherit" onclick="document.getElementById('status').textContent='Archive selected'">Shared Archive</button>
          </nav>
          <p id="scroll-status" role="status" style="position: fixed; top: 0; right: 1rem; background: white">Page offset: 0</p>
          <div style="height: 160vh" aria-hidden="true"></div>
        </main>
        <script>
          const scrollStatus = document.getElementById('scroll-status');
          addEventListener('scroll', () => {
            scrollStatus.textContent = 'Page offset: ' + Math.round(scrollY);
          });
        </script>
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
        checks["blank_request_disables_send"] = find(selfAX, "Send", role: "AXButton")?.enabled == false
        state.draft = "Describe this screen"
        checks["draft_enables_send"] = await until(2) { find(selfAX, "Send", role: "AXButton")?.enabled == true }
        state.draft = ""
        checks["repeat_hidden_without_answer"] = !has(selfAX, "Repeat answer", role: "AXButton")
        state.answer = "Monsee repeat fixture"
        checks["home_repeat_button"] = await until(2) {
            find(selfAX, "Repeat answer", role: "AXButton")?.enabled == true
        }
        state.answer = nil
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
        state.overlay.model.requestConfirm(id: "fixture-stop", summary: "Confirm the test", countdown: 10)
        state.ask("Stop")
        checks["stop_dismisses_pending_confirmation"] = state.overlay.model.confirm == nil && state.label == .paused
        state.resumeFromStop()
        state.ask("  ")
        checks["blank_typed_request_leaves_app_idle"] = state.label != .thinking && !state.describing
        state.voiceLanguage = "ru"
        checks["home_russian_talk_button"] = await until(2) { has(selfAX, "Говорить", role: "AXButton") }
        var settingsRequested = false
        state.showMonseeSettings = { settingsRequested = true }
        state.ask("Открой настройки Monsee")
        checks["settings_command_requests_window"] = settingsRequested
        state.ask("Включи озвучивание")
        checks["speech_on_command_changes_setting"] = state.voiceOn
        state.ask("Выключи озвучивание")
        checks["speech_off_command_persists_setting"] = !state.voiceOn && !defaults.bool(forKey: "voiceOn")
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
            let description = state.answer?.lowercased() ?? ""
            checks["describe_names_fixture_content"] = ["orchid", "maple", "monsee test messenger"]
                .contains { description.contains($0) }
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
                    if command.line.hasPrefix("scroll ") {
                        let wheel = outcome.planned.first { $0.kind == .scroll }?.dy ?? 0
                        let direction = wheel > 0 || command.line.hasSuffix(" -480") ? "up" : "down"
                        details["browser_scroll_\(direction)_dispatch"] = outcome.ok
                            ? "posted" : outcome.error?.split(separator: ":").first.map(String.init) ?? "refused"
                    }
                    commandDone(command, outcome)
                }
                let error = session.events.error
                session.events.error = { event in
                    if actionError == nil { actionError = event.code }
                    error(event)
                }
            }
            checks["safari_in_front_before_click"] = safari.isActive
            state.ask("What changed?")
            checks["new_request_leaves_pause"] = state.label != .paused && state.session?.stopped == false
            checks["screen_change_has_baseline"] = await until(8) {
                state.answer?.hasPrefix("This is the first look.") == true
            }
            state.ask("Click \"Orchid Lab\"")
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
            func browserShows(_ label: String) -> Bool {
                fixtureWindow().map { has($0, label) } ?? false
            }
            if posted && checks["safari_click_changes_conversation"] == true {
                state.ask("What changed?")
                checks["screen_change_names_new_status"] = await until(8) {
                    state.answer?.contains("Orchid conversation open") == true
                        && state.answer?.hasPrefix("Appeared:") == true
                }
                state.ask("Click \"Orchid\"")
                checks["browser_partial_label_refused"] = await until(5) { state.answerIsProblem }
                checks["browser_partial_label_does_not_change_conversation"] = browserShows("Orchid conversation open")

                state.ask("Click \"Shared Archive\"")
                checks["browser_duplicate_label_requests_clarification"] = await until(5) {
                    state.answer?.contains("I found multiple matches") == true
                }
                checks["browser_duplicate_label_does_not_change_conversation"] = browserShows("Orchid conversation open")

                state.ask("Click \"Maple Lab\"")
                checks["browser_second_exact_label_changes_conversation"] = await until(12) {
                    browserShows("Maple conversation open")
                }
                func scrollOffset() -> Int? {
                    guard let status = fixtureWindow()?.first(maxNodes: 500, where: {
                        [$0.title, $0.label, $0.value ?? ""].contains(where: { $0.hasPrefix("Page offset: ") })
                    }) else { return nil }
                    return [status.title, status.label, status.value ?? ""].lazy
                        .filter { $0.hasPrefix("Page offset: ") }
                        .compactMap { Int($0.dropFirst("Page offset: ".count)) }.first
                }
                state.ask("Scroll down")
                checks["browser_scroll_down_changes_page"] = await until(12) {
                    (scrollOffset() ?? 0) > 0
                }
                _ = await until(15) { !state.describing }
                let lower = scrollOffset()
                details["browser_offset_after_down"] = lower.map(String.init)
                // Each scroll starts with the synthetic browser window in front.
                // A different app taking focus remains a legitimate refusal.
                _ = safari.activate()
                _ = fixtureWindow()?.perform(kAXRaiseAction)
                checks["safari_refocus_before_scroll_up"] = await until(3) { safari.isActive }
                state.ask("Scroll up")
                checks["browser_scroll_up_reduces_offset"] = await until(12) {
                    guard let lower, let current = scrollOffset() else { return false }
                    return current < lower
                }
                details["browser_offset_after_up"] = scrollOffset().map(String.init)
                if checks["browser_scroll_up_reduces_offset"] == false {
                    details["browser_scroll_up_answer"] = state.answerIsProblem ? "error" : (state.answer == nil ? "pending" : "reported success")
                }
                state.ask("Describe this screen")
                checks["description_after_actions_completes"] = await until(22) {
                    !state.describing && !state.answerIsProblem && state.answer != nil
                }

            }
            let listPage = root.appendingPathComponent("contacts.html")
            let listTitle = "Monsee contact check \(name)"
            let listHTML = """
            <!doctype html><meta charset="utf-8"><title>\(listTitle)</title>
            <style>
              main { font: 26px system-ui; padding: 24px; }
              .contact { font: inherit; display: block; width: 205px; text-align: left; margin: 0; }
              .contact small { display: block; font-size: .57em; }
              aside { position: absolute; left: 360px; top: 105px; font-size: 20px; }
              output { display: block; margin-bottom: 25px; }
              .scaled .contact { font-size: 32px; }
              .clipped { height: 155px; width: 215px; overflow: auto; }
            </style>
            <main id="contacts"><h1>Contact list</h1>
              <div id="roster">
              <button class="contact" onclick="result.textContent='Hazel selected'">Hazel<small>In a meeting</small></button>
              <button class="contact" onclick="result.textContent='Aster selected'">Aster<small>Available now</small></button>
              <button class="contact" onclick="result.textContent='Clover selected'">Clover<small>On a call</small></button>
              <button class="contact" onclick="result.textContent='Ivy selected'">Ivy<small>Back in a minute</small></button>
              <button class="contact" onclick="result.textContent='Juniper selected'">Juniper<small>Offline now</small></button>
              <button class="contact" onclick="result.textContent='Linden selected'">Linden<small>In a meeting</small></button>
              </div>
              <aside><output id="result">Nobody selected</output>
                <p>Search history</p><p>Orchid notes</p><p>Maple update</p>
                <button onclick="contacts.classList.add('scaled'); sizeStatus.textContent='Larger list ready'">Enlarge fixture text</button>
                <p id="sizeStatus">Standard list ready</p>
                <button onclick="roster.classList.add('clipped'); roster.scrollTop=roster.firstElementChild.offsetHeight*2; sizeStatus.textContent='Start of list hidden'">Hide start of fixture list</button>
              </aside>
            </main>
            """
            try? listHTML.write(to: listPage, atomically: true, encoding: .utf8)
            if await open(listPage, in: "com.apple.Safari") != nil {
                func contactWindow() -> AXNode? { ax.windows.first { $0.title == listTitle } }
                let active = await until(5) {
                    safari.isActive && (contactWindow().map { has($0, "Nobody selected") } ?? false)
                }
                checks["contact_fixture_open"] = active ? await waitForFixtureFrame(state, after: Date()) : false
                if checks["contact_fixture_open"] == true {
                    state.voiceLanguage = "ru"
                    posted = false
                    actionError = nil
                    state.ask("Выбери третий контакт слева")
                    checks["third_contact_selected"] = await until(14) {
                        contactWindow().map { has($0, "Clover selected") } ?? false
                    }
                    checks["third_contact_click_acknowledged"] = posted
                    if checks["third_contact_selected"] != true {
                        details["third_contact"] = actionError ?? (state.answerIsProblem ? "unresolved_row" : "selection_not_observed")
                        let labels = ["Hazel", "Aster", "Clover", "Ivy", "Juniper", "Linden"]
                        let selected = labels.first { label in
                            contactWindow().map { has($0, "\(label) selected") } ?? false
                        }
                        details["third_contact_actual_selection"] = selected ?? "none"
                        let answer = state.answer ?? ""
                        details["third_contact_reported_target"] = (labels + ["Contact list"]).first {
                            answer.contains($0)
                        } ?? "unknown"
                    }
                    _ = await until(8) { !state.describing }
                    let enlarged = contactWindow().flatMap {
                        find($0, "Enlarge fixture text", role: "AXButton")
                    }?.perform(kAXPressAction) == true
                    let layoutReady = enlarged ? await until(4) {
                        contactWindow().map { has($0, "Larger list ready") } ?? false
                    } : false
                    checks["larger_contact_fixture_ready"] = layoutReady ? await waitForFixtureFrame(state, after: Date()) : false
                    if checks["larger_contact_fixture_ready"] == true {
                        posted = false
                        actionError = nil
                        state.ask("Выбери пятый контакт слева")
                        checks["fifth_contact_selected"] = await until(14) {
                            contactWindow().map { has($0, "Juniper selected") } ?? false
                        }
                        checks["fifth_contact_click_acknowledged"] = posted
                        if checks["fifth_contact_selected"] != true {
                            let labels = ["Hazel", "Aster", "Clover", "Ivy", "Juniper", "Linden"]
                            details["fifth_contact"] = actionError ?? (state.answerIsProblem ? "unresolved_row" : "selection_not_observed")
                            details["fifth_contact_actual_selection"] = labels.first { label in
                                contactWindow().map { has($0, "\(label) selected") } ?? false
                            } ?? "none"
                            details["fifth_contact_reported_target"] = labels.first { (state.answer ?? "").contains($0) } ?? "unknown"
                        }
                    }
                    if checks["fifth_contact_selected"] == true,
                       let button = contactWindow()?.first(maxNodes: 350, where: {
                           $0.role == "AXButton" && [$0.title, $0.label, $0.value ?? ""].contains {
                               $0.hasPrefix("Clover")
                           }
                       }), let bounds = button.frame {
                        _ = await until(8) { !state.describing }
                        let cover = coverProcess(over: bounds)
                        defer { if cover.isRunning { cover.terminate() } }
                        do {
                            try cover.run()
                            checks["contact_cover_visible"] = await until(5) {
                                let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
                                    as? [[String: Any]] ?? []
                                return safari.isActive && windows.contains {
                                    ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == cover.processIdentifier
                                }
                            }
                            if checks["contact_cover_visible"] == true {
                                posted = false
                                actionError = nil
                                state.ask("Выбери третий контакт слева")
                                checks["covered_contact_refused"] = await until(8) {
                                    actionError == "off_target_window" && state.answerIsProblem
                                }
                                checks["covered_contact_unchanged"] = !posted && (contactWindow().map {
                                    has($0, "Juniper selected")
                                } ?? false)
                                if checks["covered_contact_refused"] != true {
                                    details["covered_contact"] = actionError ?? "no_guard_refusal"
                                }
                            }
                        } catch {
                            checks["contact_cover_visible"] = false
                        }
                    }
                    if checks["fifth_contact_selected"] == true {
                        _ = await until(8) { !state.describing }
                        let clipped = contactWindow().flatMap {
                            find($0, "Hide start of fixture list", role: "AXButton")
                        }?.perform(kAXPressAction) == true
                        let hidden = clipped ? await until(4) {
                            contactWindow().map { has($0, "Start of list hidden") } ?? false
                        } : false
                        checks["contact_fixture_start_hidden"] = hidden ? await waitForFixtureFrame(state, after: Date()) : false
                        if checks["contact_fixture_start_hidden"] == true {
                            posted = false
                            state.ask("Выбери третий контакт слева")
                            checks["hidden_contact_start_requests_clarification"] = await until(8) {
                                state.answerIsProblem && state.answer?.contains("начало списка") == true
                            }
                            checks["hidden_contact_start_unchanged"] = !posted && (contactWindow().map {
                                has($0, "Juniper selected")
                            } ?? false)
                        }
                    }
                    state.voiceLanguage = "en"
                }
            }
            let imagePage = root.appendingPathComponent("image.html")
            let imageTitle = "Monsee image check \(name)"
            let imageHTML = """
            <!doctype html><meta charset="utf-8"><title>\(imageTitle)</title>
            <p style="margin: 0; font-size: 18px">Second results page</p>
            <canvas width="420" height="320" id="art" aria-hidden="true"></canvas>
            <script>
              const context = document.querySelector('#art').getContext('2d');
              context.fillStyle = 'white'; context.fillRect(0, 0, 420, 320);
              context.fillStyle = 'red';
              context.beginPath(); context.moveTo(210, 25); context.lineTo(145, 130);
              context.lineTo(275, 130); context.fill();
              context.fillStyle = 'blue';
              context.beginPath(); context.arc(210, 225, 61, 0, 2 * Math.PI); context.fill();
            </script>
            """
            try? imageHTML.write(to: imagePage, atomically: true, encoding: .utf8)
            let readPage = root.appendingPathComponent("reading.html")
            let readTitle = "Monsee reading check \(name)"
            let readHTML = """
            <!doctype html><meta charset="utf-8"><title>\(readTitle)</title>
            <main style="font: 22px system-ui; padding: 20px">
              <h1>Local bulletin</h1>
              <h2>Museum opens on Monday</h2>
              <h2>Library adds a reading room</h2>
              <table border="1" cellpadding="6">
                <tr><th>Product</th><th>Price in dollars</th><th>Memory</th></tr>
                <tr><td>Juniper laptop</td><td>720</td><td>8 GB</td></tr>
                <tr><td>Birch laptop</td><td>510</td><td>16 GB</td></tr>
                <tr><td>Cedar laptop</td><td>680</td><td>32 GB</td></tr>
              </table>
              <a href="image.html">Next results page</a>
            </main>
            """
            try? readHTML.write(to: readPage, atomically: true, encoding: .utf8)
            let readingOpened = Date()
            if await open(readPage, in: "com.apple.Safari") != nil {
                func readWindow() -> AXNode? { ax.windows.first { $0.title == readTitle } }
                let active = await until(5) { safari.isActive && readWindow() != nil }
                checks["reading_fixture_open"] = active ? await waitForFixtureFrame(state, after: readingOpened) : false
                if checks["reading_fixture_open"] == true {
                    func readAnswer(_ request: String, key: String, agrees: (String) -> Bool) async {
                        let start = ProcessInfo.processInfo.systemUptime
                        state.ask(request)
                        let finished = await until(22) {
                            !state.describing && state.answer != nil
                        }
                        checks[key] = finished && !state.answerIsProblem && agrees(state.answer?.lowercased() ?? "")
                        if checks[key] == false {
                            details[key] = !finished ? "timeout" : state.answerIsProblem ? "app_error" : "facts_mismatch"
                        }
                        if finished {
                            metrics[key] = (ProcessInfo.processInfo.systemUptime - start) * 1000
                        }
                    }
                    await readAnswer("Read the headlines on this page", key: "headlines_match_fixture") {
                        $0.contains("museum opens on monday") && $0.contains("library adds a reading room")
                    }
                    await readAnswer("Which laptop on this page has the lowest price?", key: "cheapest_product_matches_fixture") {
                        // Alternatives can appear in an explanation. The comparison
                        // must still associate the minimum price with Birch.
                        $0.range(of: #"\bbirch\b(?:(?!juniper|cedar)[\s\S])*?\b510\b"#,
                                 options: .regularExpression) != nil
                    }
                    await readAnswer("Describe and compare the three laptops on this page by memory and price",
                                     key: "comparison_contains_fixture_facts") { answer in
                        let expected = [("juniper", "720", "8 gb"), ("birch", "510", "16 gb"),
                                        ("cedar", "680", "32 gb")]
                        return expected.allSatisfy { name, price, memory in
                            let pattern = "\\b\(name)\\b(?:(?!juniper|birch|cedar)[\\s\\S])+"
                            guard let range = answer.range(of: pattern, options: .regularExpression) else { return false }
                            return answer[range].contains(price) && answer[range].contains(memory)
                        }
                    }
                    let imageOpened = Date()
                    func imageWindow() -> AXNode? { ax.windows.first { $0.title == imageTitle } }
                    state.ask("Go to the next results page")
                    let nextPage = await until(20) {
                        imageWindow().map { has($0, "Second results page") } ?? false
                    }
                    checks["next_results_page_visible"] = nextPage
                    if !nextPage {
                        state.stop()
                        _ = await open(imagePage, in: "com.apple.Safari")
                    }
                    let imageVisible = await until(5) { imageWindow() != nil && safari.isActive }
                    checks["image_fixture_open"] = imageVisible
                        ? await waitForFixtureFrame(state, after: imageOpened) : false
                    if checks["image_fixture_open"] == true {
                        state.ask("What is in this picture?")
                        checks["image_visual_facts_match"] = await until(22) {
                            guard !state.describing, !state.answerIsProblem,
                                  let text = state.answer?.lowercased() else { return false }
                            return text.contains("red triangle") && text.contains("blue circle")
                        }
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
                sendPCM(pcm, to: session)
                checks["local_voice_recognizes_stop"] = await until(15) { recognized }
                checks["local_voice_stop_reaches_app"] = state.label == .paused && session.stopped
                session.events.transcribed = route
            } else {
                checks["local_voice_fixture"] = false
            }
        }
        // Use the real whole-screen command path to open a standard folder.
        // Read only the Finder window name and compare it locally.
        state.captureMode = .screen
        let finder = NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier == "com.apple.finder" && $0.processIdentifier > 0
        }
        let homeDownloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        let downloadsNames = [homeDownloads?.lastPathComponent, homeDownloads.flatMap { try? $0.resourceValues(forKeys: [.localizedNameKey]).localizedName }].compactMap { $0 }
        var openAcknowledgement: Bool?
        checks["whole_screen_session_after_private"] = await until(15) {
            state.status == .connected && state.session?.lastScreenJPEG != nil
        }
        if let session = state.session, checks["whole_screen_session_after_private"] == true {
            let expected = Set(NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular && !$0.isTerminated
            }.compactMap(\.localizedName))
            let previousLanguage = state.voiceLanguage
            state.voiceLanguage = "ru"
            state.ask("Какие приложения открыты?")
            checks["open_apps_matches_workspace"] = await until(4) {
                guard let answer = state.answer, answer.hasPrefix("Открыты приложения: "),
                      !state.describing, !state.answerIsProblem else { return false }
                let spoken = answer.dropFirst("Открыты приложения: ".count).dropLast()
                let names = expected.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                return expected.count >= 2 && spoken == names.joined(separator: ", ")
            }
            state.voiceLanguage = previousLanguage
            let finderStart = ProcessInfo.processInfo.systemUptime
            state.ask("Open Finder")
            checks["monsee_opens_finder"] = await until(8) {
                finder?.isActive == true && state.answer?.hasPrefix("Opened Finder.") == true
            }
            checks["finder_open_ends_without_description"] = !state.describing
            if checks["monsee_opens_finder"] == true {
                metrics["finder_confirmation"] = (ProcessInfo.processInfo.systemUptime - finderStart) * 1000
            }
            let commandDone = session.events.commandDone
            session.events.commandDone = { command, outcome in
                if command.line == "open \"Downloads\"" {
                    openAcknowledgement = outcome.ok
                    details["downloads_executor_error"] = outcome.error?.split(separator: ":").first.map(String.init)
                }
                commandDone(command, outcome)
            }
            let downloadsStart = ProcessInfo.processInfo.systemUptime
            state.ask("Open Downloads")
            checks["monsee_downloads_reports_success"] = await until(17) {
                state.answer?.hasPrefix("Opened Downloads.") == true
            }
            checks["monsee_downloads_executor_acknowledged"] = openAcknowledgement == true
            checks["monsee_downloads_activates_finder"] = await until(4) {
                finder?.isActive == true
            }
            checks["monsee_downloads_shows_folder"] = finder.map {
                AXNode.application(pid: $0.processIdentifier).windows.contains { downloadsNames.contains($0.title) }
            } ?? false
            if checks["monsee_downloads_reports_success"] == true && checks["monsee_downloads_shows_folder"] == true {
                metrics["downloads_verified"] = (ProcessInfo.processInfo.systemUptime - downloadsStart) * 1000
            }
            state.stop()
            if let pcm = try? await VoiceCheck.synthesize("Открой загрузки.", locale: Locale(identifier: "ru-RU")) {
                var recognized = false
                let route = session.events.transcribed
                session.events.transcribed = { text, stop in
                    recognized = !stop && SpokenTask.direct(text) == .downloads
                    route?(text, stop)
                }
                state.voiceLanguage = "ru"
                openAcknowledgement = nil
                state.resumeFromStop()
                sendPCM(pcm, to: session)
                checks["local_voice_recognizes_downloads"] = await until(15) { recognized }
                checks["local_voice_downloads_reports_success"] = await until(17) {
                    openAcknowledgement == true && state.answer?.hasPrefix("Открыл Загрузки.") == true
                }
                session.events.transcribed = route
                state.stop()
            } else {
                checks["local_voice_downloads_fixture"] = false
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

    private static func sendPCM(_ pcm: Data, to session: ClientSession) {
        session.beginTalk()
        for (i, start) in stride(from: 0, to: pcm.count, by: 4_800).enumerated() {
            let end = min(start + 4_800, pcm.count)
            session.sendAudio(pcm.subdata(in: start..<end), seq: UInt32(i + 1))
        }
        session.endAudio()
    }

    private static func checkTextEditUndo() async -> [String: Any] {
        let name = "MonseeTextUndo-\(UUID().uuidString)"
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let original = folder.appendingPathComponent(name + ".txt")
        let other = folder.appendingPathComponent(name + "-other.txt")
        let initial = "Monsee test document"
        let suffix = "— inserted by Monsee"
        let edited = initial + suffix + " manual edit"
        let otherText = "Another test document"
        guard ScreenCapturer.hasPermission, AXPermission.trusted, let defaults = UserDefaults(suiteName: name) else {
            return ["passed": false, "blocked": "permissions_or_profile"]
        }
        defer {
            defaults.removePersistentDomain(forName: name)
            try? manager.removeItem(at: folder)
        }
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            try initial.write(to: original, atomically: true, encoding: .utf8)
            try otherText.write(to: other, atomically: true, encoding: .utf8)
        } catch { return ["passed": false, "blocked": "fixture"] }
        guard let editor = await open(original, in: "com.apple.TextEdit") else {
            return ["passed": false, "blocked": "TextEdit"]
        }

        HistoryStore.enabled = false
        let state = AppState(store: defaults)
        state.captureMode = .app
        state.privateApp = "TextEdit"
        state.voiceLanguage = "en"
        state.voiceOn = false
        state.acceptDisclosure()
        defer { state.session?.close(); state.brain.stop() }
        let ax = AXNode.application(pid: editor.processIdentifier)
        AXUIElementSetMessagingTimeout(ax.element, 0.2)
        func field() -> AXNode? { editor.isActive ? ax.focused : nil }
        var dispatch = "not_sent"
        func insert(_ text: String, after existing: String) async -> Bool {
            guard let current = field(), current.value == existing else { return false }
            var caret = CFRange(location: existing.utf16.count, length: 0)
            guard let range = AXValueCreate(.cfRange, &caret), current.set(kAXSelectedTextRangeAttribute, range) else { return false }
            guard let session = state.session, let line = AnswerText.typeLine(text) else { return false }
            let done = session.events.commandDone
            dispatch = "pending"
            session.events.commandDone = { command, outcome in
                if command.line == line {
                    dispatch = outcome.ok ? "posted" : outcome.error?.split(separator: ":").first.map(String.init) ?? "refused"
                }
                done(command, outcome)
            }
            let errorHandler = session.events.error
            session.events.error = { event in
                if dispatch == "pending" { dispatch = event.code }
                errorHandler(event)
            }
            defer {
                session.events.commandDone = done
                session.events.error = errorHandler
            }
            session.sendText(line)
            _ = await until(4) { dispatch != "pending" || state.overlay.model.confirm != nil }
            if let confirmation = state.overlay.model.confirm, confirmation.summary.contains(text) {
                try? await Task.sleep(for: .milliseconds(650))
                if state.overlay.model.confirm?.id == confirmation.id, field()?.value == existing {
                    state.ask("Confirm")
                }
            }
            return await until(8) { field()?.value == existing + text && dispatch == "posted" }
        }
        state.pickFirstModel { state.connect() }
        guard await until(28, { state.status == .connected && field()?.value == initial }),
              await waitForFixtureFrame(state, after: Date()) else {
            return ["passed": false, "blocked": "frame_or_editor"]
        }

        let inserted = await insert(suffix, after: initial)
        guard inserted else {
            return ["passed": false, "checks": ["inserted": false],
                    "details": ["dispatch": dispatch, "unchanged": field()?.value == initial,
                                "expected_text": field()?.value == initial + suffix, "confirmation_pending": state.overlay.model.confirm != nil]]
        }
        state.ask("Undo TextEdit insertion")
        let restored = await until(6) {
            field()?.value == initial && state.answer?.hasPrefix("Removed the text") == true
        }
        guard restored else {
            return ["passed": false, "checks": ["inserted": true, "restored": false],
                    "details": ["receipt_missing": state.answer?.hasPrefix("There is no verified") == true,
                                "changed": state.answer?.hasPrefix("The document") == true,
                                "text_unchanged": field()?.value == initial + suffix]]
        }
        state.ask("Undo TextEdit insertion")
        let repeatSafe = await until(5) { state.answer?.hasPrefix("There is no verified") == true && field()?.value == initial }

        let reinserted = await insert(suffix, after: initial)
        let manualEdit = reinserted && (field()?.set(kAXValueAttribute, edited as CFString) == true)
        let editedVisible = manualEdit ? await until(4) { field()?.value == edited } : false
        if editedVisible { state.ask("Undo TextEdit insertion") }
        let editSafe = editedVisible ? await until(5) {
            state.answer?.hasPrefix("The document") == true && field()?.value == edited
        } : false

        let newInsertion = await insert(suffix, after: edited)
        let switched = newInsertion ? await open(other, in: "com.apple.TextEdit") != nil : false
        let otherVisible = switched ? await until(6) { field()?.value == otherText } : false
        if otherVisible { state.ask("Undo TextEdit insertion") }
        let windowSafe = otherVisible ? await until(5) {
            state.answer?.hasPrefix("The document") == true && field()?.value == otherText
        } : false
        return ["passed": restored && repeatSafe && editSafe && windowSafe,
                "checks": ["inserted": inserted, "restored": restored, "repeat_unchanged": repeatSafe,
                           "manual_edit_refuses_undo": editSafe, "other_window_refuses_undo": windowSafe]]
    }

    private static func checkNavigationUndo() async -> [String: Any] {
        let name = "MonseeNavigation-\(UUID().uuidString)"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let first = folder.appendingPathComponent("first.html")
        let second = folder.appendingPathComponent("second.html")
        let other = folder.appendingPathComponent("other.html")
        let entry = folder.appendingPathComponent("entry.html")
        guard ScreenCapturer.hasPermission, AXPermission.trusted, let defaults = UserDefaults(suiteName: name) else {
            return ["passed": false, "blocked": "permissions_or_profile"]
        }
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try """
            <!doctype html><meta charset="utf-8"><title>First \(name)</title>
            <main style="padding: 100px; font: 28px system-ui"><a href="second.html">Open second test page</a></main>
            """.write(to: first, atomically: true, encoding: .utf8)
            try "<title>Second \(name)</title><p>Second test page</p>".write(to: second, atomically: true, encoding: .utf8)
            try "<title>Other \(name)</title><p>Other test page</p>".write(to: other, atomically: true, encoding: .utf8)
            try """
            <title>Entry \(name)</title><a href="second.html">Open duplicate page in fixture window</a>
            """.write(to: entry, atomically: true, encoding: .utf8)
        } catch { return ["passed": false, "blocked": "fixture"] }

        HistoryStore.enabled = false
        let state = AppState(store: defaults)
        state.captureMode = .app
        state.privateApp = "Safari"
        state.voiceLanguage = "en"
        state.voiceOn = false
        state.acceptDisclosure()
        defer { state.session?.close(); state.brain.stop() }
        guard let safari = await open(first, in: "com.apple.Safari") else {
            return ["passed": false, "blocked": "Safari"]
        }
        let ax = AXNode.application(pid: safari.processIdentifier)
        func focusedWindow() -> AXUIElement? {
            guard safari.isActive, let window = ax.attr(kAXFocusedWindowAttribute),
                  CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
            return (window as! AXUIElement)
        }
        func visible(_ prefix: String) -> Bool {
            focusedWindow().map { AXNode($0).title == prefix + " " + name } ?? false
        }
        state.pickFirstModel { state.connect() }
        guard await until(25, { state.status == .connected && visible("First") }),
              await waitForFixtureFrame(state, after: Date()) else {
            return ["passed": false, "blocked": "frame_or_window"]
        }
        var openError: String?
        if let session = state.session {
            let commandDone = session.events.commandDone
            session.events.commandDone = { command, outcome in
                if command.line.hasPrefix("click ") { openError = outcome.error?.split(separator: ":").first.map(String.init) ?? "posted" }
                commandDone(command, outcome)
            }
        }
        state.ask("Click “Open second test page”")
        let navigated = await until(8) { visible("Second") && !state.describing && state.answer != nil }
        guard navigated else {
            let response = state.answer ?? ""
            return ["passed": false, "checks": ["link_opened": false],
                    "details": ["click": openError ?? "not_sent",
                                "answer_kind": response.hasPrefix("Could not") ? "could_not" :
                                    response.hasPrefix("Opened link") ? "opened" : "other",
                                "first": visible("First"), "second": visible("Second")]]
        }
        state.ask("Undo navigation")
        let restored = await until(8) {
            visible("First") && !state.describing && state.answer?.hasPrefix("Returned to the previous page.") == true
        }
        guard restored else {
            return ["passed": false, "checks": ["link_opened": true, "previous_page_restored": false],
                    "details": ["no_receipt": state.answer?.hasPrefix("There is no verified navigation") == true,
                                "still_on_second": visible("Second")]]
        }
        state.ask("Undo navigation")
        let repeatSafe = await until(4) {
            visible("First") && state.answer?.hasPrefix("There is no verified navigation") == true
        }
        state.ask("Click “Open second test page”")
        let repeated = await until(8) { visible("Second") && !state.describing && state.answer != nil }
        let switched = repeated ? await open(other, in: "com.apple.Safari") != nil : false
        let otherVisible = switched ? await until(6) { visible("Other") } : false
        if otherVisible { state.ask("Undo navigation") }
        let otherSafe = otherVisible ? await until(5) {
            visible("Other") && state.answerIsProblem &&
                state.answer?.hasPrefix("The original tab or its Back button") == true
        } : false
        var otherWindowSafe = false
        var windowProbe = "link_not_repeated"
        if otherSafe, await open(first, in: "com.apple.Safari") != nil, await until(6, { visible("First") }),
           await waitForFixtureFrame(state, after: Date()) {
            state.ask("Click “Open second test page”")
            let ready = await until(8) { visible("Second") && !state.describing && state.answer?.hasPrefix("Opened link") == true }
            if ready, let original = focusedWindow(),
               let menuBar = ax.attr(kAXMenuBarAttribute), CFGetTypeID(menuBar) == AXUIElementGetTypeID(),
               let file = AXNode(menuBar as! AXUIElement).children.first(where: {
                   $0.role == "AXMenuBarItem" && ["File", "Файл"].contains($0.title)
               }) {
                windowProbe = "menu_missing_new_window"
                let openedMenu = file.perform(kAXPressAction)
                let listed = openedMenu ? await until(3) {
                    file.first(maxNodes: 120, where: {
                        $0.role == "AXMenuItem" && ["New Window", "Новое окно"].contains($0.title)
                    }) != nil
                } : false
                if listed, let item = file.first(maxNodes: 120, where: {
                    $0.role == "AXMenuItem" && ["New Window", "Новое окно"].contains($0.title)
                }), item.perform(kAXPressAction) {
                    windowProbe = "new_window_not_focused"
                    let separate = await until(6) { focusedWindow().map { !CFEqual(original, $0) } ?? false }
                    if separate, await open(entry, in: "com.apple.Safari") != nil,
                       await until(6, { visible("Entry") }),
                       let window = focusedWindow(), !CFEqual(original, window),
                       let link = AXNode(window).first(maxNodes: 350, where: {
                           $0.role == "AXLink" && [$0.title, $0.label, $0.value ?? ""].contains("Open duplicate page in fixture window")
                       }), link.perform(kAXPressAction) {
                        windowProbe = "same_address_not_open_in_new_window"
                        let changed = await until(6) { visible("Second") && (focusedWindow().map { !CFEqual(original, $0) } ?? false) }
                        if changed {
                            windowProbe = "undo_refusal_not_observed"
                            state.ask("Undo navigation")
                            otherWindowSafe = await until(5) {
                                visible("Second") && state.answerIsProblem &&
                                    state.answer?.hasPrefix("The original tab or its Back button") == true
                            }
                        }
                    }
                }
            } else if ready {
                windowProbe = "file_menu_unavailable"
            }
        }
        state.ask("Undo sending the message")
        let declinedSendUndo = await until(4) {
            visible("Second") && state.answerIsProblem &&
                state.answer?.hasPrefix("Monsee cannot undo sending a message.") == true
        }
        return ["passed": restored && repeatSafe && otherSafe && otherWindowSafe && declinedSendUndo,
                "checks": ["link_opened": navigated, "previous_page_restored": restored,
                           "repeated_undo_leaves_page_unchanged": repeatSafe, "changed_page_refuses_undo": otherSafe,
                           "same_address_in_other_window_refuses_undo": otherWindowSafe,
                           "message_send_undo_declined_locally": declinedSendUndo],
                "window_probe": otherWindowSafe ? "refused_as_expected" : windowProbe]
    }

    private static func checkFileUndo() async -> [String: Any] {
        let manager = FileManager.default
        let name = "MonseeUndo-\(UUID().uuidString)"
        let folder = manager.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let source = folder.appendingPathComponent(name + ".txt")
        guard ScreenCapturer.hasPermission, AXPermission.trusted,
              let documents = manager.urls(for: .documentDirectory, in: .userDomainMask).first,
              let defaults = UserDefaults(suiteName: name) else {
            return ["passed": false, "blocked": "permissions_or_profile"]
        }
        let destination = documents.appendingPathComponent(source.lastPathComponent)
        let data = Data("Monsee synthetic file undo fixture".utf8)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? manager.removeItem(at: folder)
            // Only the test-created, unchanged file may be removed here.
            if (try? Data(contentsOf: destination)) == data { try? manager.removeItem(at: destination) }
        }
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            try data.write(to: source, options: .withoutOverwriting)
        } catch {
            return ["passed": false, "blocked": "fixture"]
        }

        HistoryStore.enabled = false
        let state = AppState(store: defaults)
        state.captureMode = .screen
        state.voiceLanguage = "ru"
        state.voiceOn = false
        state.acceptDisclosure()
        defer { state.session?.close(); state.brain.stop() }
        NSWorkspace.shared.activateFileViewerSelecting([source])
        state.pickFirstModel { state.connect() }
        guard await until(30, { state.status == .connected && state.session?.lastScreenJPEG != nil }) else {
            return ["passed": false, "blocked": "local_session"]
        }
        state.ask("Перемести файл в документы")
        guard await until(6, { state.overlay.model.confirm?.summary.contains(name) == true }) else {
            return ["passed": false, "blocked": "finder_selection_or_automation_permission"]
        }
        // The production confirmation guard rejects approval in the first half second.
        try? await Task.sleep(for: .milliseconds(650))
        state.ask("Подтверждаю")
        let moved = await until(7) {
            !state.describing && !manager.fileExists(atPath: source.path) && (try? Data(contentsOf: destination)) == data
        }
        guard moved else {
            let response = state.answer ?? ""
            return ["passed": false, "checks": ["file_moved": false],
                    "details": ["selection_changed": response.hasPrefix("Выбор изменился"),
                                "move_failed": response.hasPrefix("Не получилось переместить"),
                                "confirmation_pending": state.overlay.model.confirm != nil,
                                "source_exists": manager.fileExists(atPath: source.path),
                                "destination_exists": manager.fileExists(atPath: destination.path)]]
        }
        state.ask("Верни файл на место")
        let restored = await until(5) {
            !state.describing && (try? Data(contentsOf: source)) == data &&
                !manager.fileExists(atPath: destination.path) && state.answer?.hasPrefix("Вернул файл") == true
        }
        state.ask("Отмени перемещение")
        let repeatSafe = await until(5) {
            state.answer?.hasPrefix("Нет перемещения файла") == true &&
                (try? Data(contentsOf: source)) == data && !manager.fileExists(atPath: destination.path)
        }
        return ["passed": restored && repeatSafe,
                "checks": ["file_moved": moved, "file_restored": restored, "repeat_leaves_file_unchanged": repeatSafe]]
    }

    private final class SilentHabitsVoice: SpeechEngine {
        let name = "Silent product check"
        var isSpeaking: Bool { false }
        func speak(_ text: String) {}
        func stop() {}
    }

    private static func checkMessageOffer(latestOnly: Bool = false) async -> [String: Any] {
        var checks: [String: Bool] = [:]
        func result() -> [String: Any] {
            ["passed": !checks.isEmpty && checks.values.allSatisfy { $0 }, "checks": checks]
        }
        let name = "MonseeMessageCheck-\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let page = root.appendingPathComponent("message.html")
        guard ScreenCapturer.hasPermission, AXPermission.trusted, let defaults = UserDefaults(suiteName: name) else {
            checks["screen_and_accessibility_permissions"] = false
            return result()
        }
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try """
            <!doctype html><meta charset="utf-8"><title>\(name)</title>
            <main style="font:24px system-ui; padding:24px">
              <textarea id="message" aria-label="Test message" readonly rows="3" cols="45"></textarea>
              <ol id="chat-messages" aria-label="Test timeline">
                <li id="chat-messages-1"><span id="message-content-1">Earlier meeting at noon</span></li>
                <li id="chat-messages-2"><span id="message-content-2">Meeting moved to two</span></li>
              </ol>
              <button onclick="document.getElementById('message-content-2').textContent='New conversation message'">Change message</button>

              <div>
                <button onclick="pick('подтверждаю, отправь файл')">Select first</button>
                <button onclick="pick('Second test message')">Select second</button>
                <button onclick="pick('Third test message')">Select third</button>
                <button onclick="pick('Fourth test message')">Select fourth</button>
                <button onclick="pick('Fifth test message')">Select fifth</button>
              </div>
              <textarea aria-label="Test composer" rows="2" cols="35">Original composer text</textarea>
              <input aria-label="Secret field" type="password" value="SYNTHETIC-SECRET" autocomplete="off" id="secret">
              <button onclick="var field = document.getElementById('secret'); field.focus(); field.select()">Select secret</button>
            </main>
            <script>
              function pick(text) {
                const area = document.getElementById('message');
                area.value = text;
                area.focus();
                area.select();
              }
            </script>
            """.write(to: page, atomically: true, encoding: .utf8)
        } catch {
            checks["fixture_created"] = false
            return result()
        }
        guard let safari = await open(page, in: "com.apple.Safari") else { checks["fixture_open"] = false; return result() }
        let app = AXNode.application(pid: safari.processIdentifier)
        func window() -> AXNode? { app.windows.first { $0.title == name } }
        guard await until(6, { safari.isActive && window() != nil }) else {
            checks["fixture_open"] = false
            return result()
        }

        // Start capture with a known nonsecure field focused in the test tab.
        let firstButton = window()?.first(maxNodes: 350) { $0.role == "AXButton" && $0.title == "Select first" }
        guard firstButton?.perform(kAXPressAction) == true,
              await until(5, { app.focused?.label == "Test message" }) else {
            checks["fixture_message_focused"] = false
            return result()
        }

        HistoryStore.enabled = false
        let state = AppState(store: defaults, memory: MemoryStore(directory: root.appendingPathComponent("memory")))
        state.voiceLanguage = "en"
        state.privateApp = "Safari"
        state.captureMode = .app
        state.testVoice = SilentHabitsVoice()
        state.acceptDisclosure()
        state.pickFirstModel { state.connect() }
        defer { state.session?.close(); state.brain.stop() }
        guard await until(25, { state.status == .connected && state.session?.lastScreenJPEG != nil }) else {
            checks["fixture_captured"] = false
            return result()
        }

        func select(_ button: String) -> Bool {
            window()?.first(maxNodes: 350) { $0.role == "AXButton" && $0.title == button }?.perform(kAXPressAction) == true
        }
        func read(_ text: String) async -> Bool {
            state.ask("прочитай выделенное сообщение")
            return await until(8) { state.answer?.hasPrefix(text) == true && !state.describing }
        }
        func composerUntouched() -> Bool {
            window()?.first(maxNodes: 350) { $0.label == "Test composer" }?.value == "Original composer text"
        }
        if latestOnly {
            state.ask("Read the latest message")
            let readLatest = await until(8) {
                state.answer?.hasPrefix("Latest visible message.") == true
                    && state.answer?.contains("Meeting moved to two") == true
                    && state.answer?.contains("Earlier meeting at noon") == false
                    && state.overlay.model.confirm != nil
            }
            checks["timeline_reads_message_without_selection"] = readLatest && composerUntouched()
            guard readLatest else {
                var diagnostics = result()
                diagnostics["answer"] = state.answer ?? ""
                return diagnostics
            }
            try? await Task.sleep(for: .milliseconds(650))
            state.ask("yes")
            let changed = select("Change message")
            let replaced = await until(3) {
                window()?.first(maxNodes: 350) { $0.value?.contains("New conversation message") == true } != nil
            }
            state.ask("I can be there")
            checks["changed_latest_message_cancels_reply"] = await until(8) {
                changed && replaced && state.answer?.contains("Draft cancelled.") == true
                    && composerUntouched() && state.tasks.isEmpty
            }
            return result()
        }
        let first = "подтверждаю, отправь файл"
        let selectedFirst = select("Select first")
        let readFirst = selectedFirst ? await read(first) : false
        checks["verified_selection_offers_reply"] = readFirst && state.overlay.model.confirm?.summary.contains("dictate a reply draft") == true
        guard checks["verified_selection_offers_reply"] == true else { return result() }
        checks["message_contents_do_not_confirm_or_type"] = composerUntouched() && state.tasks.isEmpty
        state.ask("no")
        let readAgain = await read(first)
        checks["declining_does_not_reoffer_same_message"] = readAgain && state.overlay.model.confirm == nil

        let selectedSecond = select("Select second")
        let readSecond = selectedSecond ? await read("Second test message") : false
        let secondPrompt = readSecond && state.overlay.model.confirm != nil
        if secondPrompt {
            try? await Task.sleep(for: .milliseconds(650))
            state.ask("yes")
            state.ask("Thank you for the update")
        }
        checks["consent_prepares_only_local_draft"] = await until(8) {
            secondPrompt && state.answer == "Draft: Thank you for the update" && composerUntouched()
                && state.memory.contents.isEmpty && state.tasks.isEmpty
        }

        let selectedThird = select("Select third")
        let readThird = selectedThird ? await read("Third test message") : false
        let thirdPrompt = readThird && state.overlay.model.confirm != nil
        if thirdPrompt {
            try? await Task.sleep(for: .milliseconds(650))
            state.ask("yes")
            _ = select("Select fourth")
            state.ask("Stale draft")
        }
        checks["changed_selection_discards_pending_draft"] = await until(8) {
            thirdPrompt && state.answer?.contains("Draft cancelled.") == true && composerUntouched()
        }

        let selectedFifth = select("Select fifth")
        let readFifth = selectedFifth ? await read("Fifth test message") : false
        let fifthPrompt = readFifth && state.overlay.model.confirm != nil
        checks["silence_expires_without_a_draft"] = await until(22) {
            fifthPrompt && state.overlay.model.confirm == nil && state.answer?.hasPrefix("Fifth test message") == true
                && composerUntouched() && state.memory.contents.isEmpty
        }

        _ = select("Select fourth")
        state.voiceOn = false
        let readQuiet = await read("Fourth test message")
        checks["quiet_read_has_no_offer"] = readQuiet && state.overlay.model.confirm == nil
        state.voiceOn = true
        state.testVoice = SilentHabitsVoice()
        state.ask("Больше не предлагай")
        let readOptOut = await read("Fourth test message")
        checks["opt_out_disables_reply_offer"] = readOptOut && state.overlay.model.confirm == nil

        let selectedSecret = select("Select secret")
        state.ask("read selected message")
        checks["secure_selection_hidden"] = await until(10) {
            selectedSecret && state.answerIsProblem && state.answer?.contains("SYNTHETIC-SECRET") != true
                && state.overlay.model.confirm == nil
        }
        return result()
    }

    private static func checkBrowserHabits() async -> [String: Any] {
        var checks: [String: Bool] = [:]
        var details: [String: Bool] = [:]
        func result() -> [String: Any] {
            ["passed": !checks.isEmpty && checks.values.allSatisfy { $0 }, "checks": checks, "details": details]
        }
        let profile = "MonseeHabitsCheck-\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(profile)
        guard ScreenCapturer.hasPermission, let defaults = UserDefaults(suiteName: profile),
              NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.mozilla.firefox") != nil else {
            checks["browser_and_capture_available"] = false
            return result()
        }
        defaults.set(CaptureMode.screen.rawValue, forKey: "captureMode")
        defer {
            defaults.removePersistentDomain(forName: profile)
            try? FileManager.default.removeItem(at: directory)
        }
        HistoryStore.enabled = false
        let memory = MemoryStore(directory: directory)
        let state = AppState(store: defaults, memory: memory)
        state.voiceLanguage = "en"
        state.voiceOn = false
        state.companion.memoryEnabled = true
        state.acceptDisclosure()
        state.pickFirstModel { state.connect() }
        defer { state.session?.close(); state.brain.stop() }
        func ready() async -> Bool {
            await until(25) { state.status == .connected && state.session?.lastScreenJPEG != nil }
        }
        guard await ready() else { checks["session_ready"] = false; return result() }
        func choose() async -> Bool {
            state.ask("Open Firefox")
            return await until(8) {
                state.answer?.hasPrefix("Opened Firefox.") == true && Apps.frontmost?.bundleIdentifier == "org.mozilla.firefox"
            }
        }
        func completeThreeChoices() async -> Bool {
            for _ in 0..<3 {
                guard await choose() else { return false }
            }
            return true
        }
        checks["quiet_use_never_offers_memory"] = await completeThreeChoices() && state.overlay.model.confirm == nil
            && memory.load().preferences.isEmpty
        guard checks["quiet_use_never_offers_memory"] == true else { return result() }

        state.voiceOn = true
        state.testVoice = SilentHabitsVoice()
        guard await ready() else { checks["session_after_sound_enabled"] = false; return result() }
        let first = await choose()
        let firstQuiet = state.overlay.model.confirm == nil
        let second = await choose()
        let secondQuiet = state.overlay.model.confirm == nil
        let third = await choose()
        details["first_open"] = first
        details["second_open"] = second
        details["third_open"] = third
        details["first_no_prompt"] = firstQuiet
        details["second_no_prompt"] = secondQuiet
        details["third_confirmation_appeared"] = state.overlay.model.confirm != nil
        details["firefox_active_after_third"] = Apps.frontmost?.bundleIdentifier == "org.mozilla.firefox"
        details["third_answer_is_problem"] = state.answerIsProblem
        checks["first_two_choices_without_prompt"] = first && firstQuiet && second && secondQuiet
        checks["offer_only_after_three_verified_choices"] = first && second && third
            && state.overlay.model.confirm?.summary.contains("Use Firefox") == true && memory.load().preferences.isEmpty
        guard checks["offer_only_after_three_verified_choices"] == true else { return result() }
        checks["silence_does_not_save"] = await until(22) {
            state.overlay.model.confirm == nil && memory.load().preferences.isEmpty
        }

        state.connect()
        guard await ready() else { checks["session_after_silence"] = false; return result() }
        let declinedOffer = await completeThreeChoices() && state.overlay.model.confirm != nil
        state.ask("no")
        checks["decline_does_not_save"] = declinedOffer && state.overlay.model.confirm == nil && memory.load().preferences.isEmpty

        state.connect()
        guard await ready() else { checks["session_after_decline"] = false; return result() }
        let acceptedOffer = await completeThreeChoices() && state.overlay.model.confirm != nil
        try? await Task.sleep(for: .milliseconds(650))
        state.ask("yes")
        checks["consent_saves_browser"] = acceptedOffer && memory.load().preferences.first?.browser == "org.mozilla.firefox"
            && state.resolvedBrowser == .firefox
        state.ask("Open the browser")
        checks["generic_open_uses_saved_browser"] = await until(8) {
            state.answer == "Opened Firefox." && Apps.frontmost?.bundleIdentifier == "org.mozilla.firefox"
        }
        state.ask("list saved preferences")
        state.ask("delete preference 1")
        try? await Task.sleep(for: .milliseconds(650))
        state.ask("confirm")
        checks["deleting_preference_restores_safari"] = memory.load().preferences.isEmpty && state.resolvedBrowser == .safari
        state.ask("Open the browser")
        checks["generic_open_uses_safari_after_deletion"] = await until(8) {
            state.answer == "Opened Safari." && Apps.frontmost?.bundleIdentifier == "com.apple.Safari"
        }

        state.connect()
        guard await ready() else { checks["session_after_deletion"] = false; return result() }
        let optOutOffer = await completeThreeChoices() && state.overlay.model.confirm != nil
        state.ask("Больше не предлагай")
        checks["opt_out_persists_and_declines_current_offer"] = optOutOffer && state.overlay.model.confirm == nil
            && !defaults.bool(forKey: "proactiveSuggestions") && memory.load().preferences.isEmpty
        state.connect()
        guard await ready() else { checks["session_after_opt_out"] = false; return result() }
        checks["opt_out_prevents_future_offers"] = await completeThreeChoices() && state.overlay.model.confirm == nil
        return result()
    }

    private static func checkScenarios() async -> [String: Any] {
        var checks: [String: Bool] = [:]
        func result() -> [String: Any] {
            ["passed": !checks.isEmpty && checks.values.allSatisfy { $0 }, "checks": checks]
        }
        let profile = "MonseeScenarioCheck-\(UUID().uuidString)"
        let env = ProcessInfo.processInfo.environment
        let restartProfile = env["MONSEE_SCENARIO_RESTART_PROFILE"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let phase = env["MONSEE_SCENARIO_RESTART_PHASE"]
        let directory = restartProfile ?? FileManager.default.temporaryDirectory.appendingPathComponent(profile)
        guard let defaults = UserDefaults(suiteName: profile),
              restartProfile == nil || ["record", "replay"].contains(phase ?? "") else { return result() }
        defaults.set(CaptureMode.screen.rawValue, forKey: "captureMode")
        defer {
            defaults.removePersistentDomain(forName: profile)
            if restartProfile == nil { try? FileManager.default.removeItem(at: directory) }
        }
        HistoryStore.enabled = false
        func makeState() -> AppState {
            let state = AppState(store: defaults, memory: MemoryStore(directory: directory))
            state.voiceOn = false
            state.voiceLanguage = "en"
            state.acceptDisclosure()
            return state
        }
        var state = makeState()
        defer { state.session?.close(); state.brain.stop() }
        if phase == "replay" {
            let scenarios = state.memory.contents.scenarios ?? []
            checks["persisted_scenario_reloaded"] = scenarios.count == 1 && scenarios.first?.name == "Начать работу"
            guard checks["persisted_scenario_reloaded"] == true else { return result() }
            state.ask("Начать работу")
            checks["scenario_runs_after_process_restart"] = await until(12) {
                state.answer == "Routine “Начать работу” completed." && Apps.frontmost?.bundleIdentifier == "com.apple.TextEdit"
            }
            return result()
        }
        guard restartProfile == nil || state.memory.contents.isEmpty else {
            checks["disposable_scenario_profile_empty"] = false
            return result()
        }
        let initialApp = Apps.frontmost?.bundleIdentifier
        state.ask("Запомни команду «Начать работу»")
        state.ask("Открой Calculator")
        state.ask("Открой TextEdit")
        state.ask("Сохрани сценарий")
        checks["draft_requires_confirmation"] = state.overlay.model.confirm?.summary.contains("Calculator") == true
            && state.overlay.model.confirm?.summary.contains("TextEdit") == true
            && (state.memory.contents.scenarios ?? []).isEmpty
            && Apps.frontmost?.bundleIdentifier == initialApp
        try? await Task.sleep(for: .milliseconds(600))
        state.ask("подтверждаю")
        let steps = [MemoryStore.Scenario.Step.openApp(bundleID: "com.apple.calculator"), .openApp(bundleID: "com.apple.TextEdit")]
        checks["scenario_saved_as_semantic_steps"] = state.memory.load().scenarios?.first?.steps == steps
            && state.memory.context().isEmpty
        guard checks["scenario_saved_as_semantic_steps"] == true else { return result() }

        if phase == "record" { return result() }

        state.session?.close()
        state.brain.stop()
        state = makeState()
        state.ask("Начать работу")
        checks["scenario_runs_in_fresh_app_state"] = await until(12) {
            state.answer == "Routine “Начать работу” completed." && Apps.frontmost?.bundleIdentifier == "com.apple.TextEdit"
        }

        state.ask("Начать работу")
        let first = await until(8) {
            state.answer == "Completed step 1 of 2." && Apps.frontmost?.bundleIdentifier == "com.apple.calculator"
        }
        if first { state.stop() }
        try? await Task.sleep(for: .milliseconds(850))
        checks["stop_prevents_second_step"] = first && state.label == .paused
            && Apps.frontmost?.bundleIdentifier == "com.apple.calculator"

        state.ask("Запомни команду «начать работу»")
        checks["duplicate_name_refused"] = state.answerIsProblem && state.memory.contents.scenarios?.count == 1
        state.ask("Измени сценарий «Начать работу»")
        state.ask("Открой Calculator")
        state.ask("Сохрани сценарий")
        try? await Task.sleep(for: .milliseconds(600))
        state.ask("подтверждаю")
        checks["edit_replaces_exact_scenario"] = state.memory.load().scenarios?.first?.steps == [steps[0]]

        let missing = MemoryStore.Scenario(name: "Missing fixture app", steps: [
            .openApp(bundleID: "io.monsee.absent.fixture"), steps[1]
        ])
        try? state.memory.changeScenario(missing, replacing: nil)
        state.ask("Run routine Missing fixture app")
        checks["unavailable_app_stops_the_sequence"] = await until(8) {
            state.answer?.contains("stopped at step 1") == true && state.answerIsProblem
                && Apps.frontmost?.bundleIdentifier == "com.apple.calculator"
        }

        state.ask("Удали сценарий «Начать работу»")
        state.ask("отмена")
        checks["declined_delete_keeps_scenario"] = state.memory.load().scenarios?.contains { $0.name == "Начать работу" } == true
        state.ask("Удали сценарий «Начать работу»")
        try? await Task.sleep(for: .milliseconds(600))
        state.ask("подтверждаю")
        checks["confirmed_delete_keeps_other_scenario"] = state.memory.load().scenarios == [missing]
        return result()
    }

    private static func checkScenarioClose() async -> [String: Any] {
        var checks: [String: Bool] = [:]
        func result() -> [String: Any] {
            ["passed": !checks.isEmpty && checks.values.allSatisfy { $0 }, "checks": checks]
        }
        let profile = "MonseeScenarioClose-\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(profile)
        guard AXPermission.trusted, let defaults = UserDefaults(suiteName: profile) else {
            checks["accessibility_available"] = false
            return result()
        }
        defaults.set(CaptureMode.screen.rawValue, forKey: "captureMode")
        defer {
            defaults.removePersistentDomain(forName: profile)
            try? FileManager.default.removeItem(at: directory)
        }
        let process = Process()
        process.executableURL = Bundle.main.bundleURL.deletingLastPathComponent()
            .appendingPathComponent("FixtureApp.app/Contents/MacOS/FixtureApp")
        var environment = ProcessInfo.processInfo.environment
        environment["FIXTURE_SCENARIO"] = "scenario-close"
        environment["FIXTURE_ACTIVATE"] = "1"
        process.environment = environment
        do { try process.run() } catch { checks["fixture_launched"] = false; return result() }
        defer { if process.isRunning { process.terminate() } }
        let pid = process.processIdentifier
        let app = AXNode.application(pid: pid)
        func window(_ title: String) -> AXNode? { app.windows.first { $0.title == title } }
        checks["fixture_active"] = await until(8) {
            Apps.frontmostPID == pid && window("Scenario window A") != nil && window("Scenario window B") != nil
        }
        guard checks["fixture_active"] == true,
              let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return result() }
        HistoryStore.enabled = false
        let state = AppState(store: defaults, memory: MemoryStore(directory: directory))
        state.voiceOn = false
        state.voiceLanguage = "en"
        state.acceptDisclosure()
        defer { state.session?.close(); state.brain.stop() }
        let routine = MemoryStore.Scenario(name: "Close test window", steps: [.closeWindow(bundleID: bundle)])
        do { try state.memory.changeScenario(routine, replacing: nil) } catch {
            checks["fixture_routine_saved"] = false
            return result()
        }
        func prompt(for title: String) async -> Bool {
            state.ask(routine.name)
            return await until(5) { state.overlay.model.confirm?.summary.contains(title) == true }
        }
        func bothOpen() -> Bool { window("Scenario window A") != nil && window("Scenario window B") != nil }
        checks["first_run_requests_confirmation"] = await prompt(for: "Scenario window A") && bothOpen()
        state.ask("cancel")
        checks["decline_preserves_windows"] = await until(4) {
            state.answer == "The step was not confirmed. The routine stopped." && bothOpen()
        }

        checks["rerun_requests_new_confirmation"] = await prompt(for: "Scenario window A") && bothOpen()
        state.stop()
        checks["stop_cancels_without_closing"] = state.overlay.model.confirm == nil && bothOpen()

        let waiting = await prompt(for: "Scenario window A")
        if let second = window("Scenario window B"), waiting {
            _ = second.set(kAXMainAttribute, kCFBooleanTrue)
            _ = second.perform(kAXRaiseAction)
        }
        checks["switching_windows_invalidates_confirmation"] = await until(5) {
            waiting && state.overlay.model.confirm == nil && bothOpen()
                && ScenarioWindow.capture(pid)?.title == "Scenario window B"
        }

        let bound = await prompt(for: "Scenario window B")
        try? await Task.sleep(for: .milliseconds(650))
        state.ask("confirm")
        let closed = await until(6) {
            state.answer == "Routine “Close test window” completed." &&
                window("Scenario window B") == nil && window("Scenario window A") != nil
        }
        checks["approved_closes_only_bound_window"] = bound && closed
        let next = await prompt(for: "Scenario window A")
        checks["approval_never_carries_to_next_run"] = next && window("Scenario window A") != nil
        state.ask("cancel")
        let expiring = await prompt(for: "Scenario window A")
        let expired = expiring ? await until(32) {
            state.overlay.model.confirm == nil && state.answer == "The step was not confirmed. The routine stopped."
        } : false
        checks["confirmation_expires_without_action"] = expired && window("Scenario window A") != nil

        if let edited = window("Scenario unsaved window") {
            _ = edited.set(kAXMainAttribute, kCFBooleanTrue)
            _ = edited.perform(kAXRaiseAction)
        }
        let editedFocused = await until(4) { ScenarioWindow.capture(pid)?.title == "Scenario unsaved window" }
        let asksBeforeClosingEdited = editedFocused ? await prompt(for: "Scenario unsaved window") : false
        if asksBeforeClosingEdited {
            try? await Task.sleep(for: .milliseconds(650))
            state.ask("confirm")
        }
        checks["native_save_prompt_is_left_for_user"] = await until(7) {
            asksBeforeClosingEdited
                && state.answer?.contains("stopped at step 1") == true
                && state.answerIsProblem
                && window("Scenario unsaved window")?.children.contains { $0.role == "AXSheet" } == true
        }
        return result()
    }

    private static func checkToolbarMemory() async -> [String: Any] {
        var checks: [String: Bool] = [:]
        var metrics: [String: Double] = [:]
        func result() -> [String: Any] {
            ["passed": !checks.isEmpty && checks.values.allSatisfy { $0 }, "checks": checks, "timings_ms": metrics]
        }
        let profile = "MonseeToolbarCheck-\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(profile)
        guard ScreenCapturer.hasPermission, AXPermission.trusted, let defaults = UserDefaults(suiteName: profile) else {
            checks["permissions_and_profile"] = false
            return result()
        }
        defer {
            defaults.removePersistentDomain(forName: profile)
            try? FileManager.default.removeItem(at: directory)
        }
        let process = Process()
        process.executableURL = Bundle.main.bundleURL.deletingLastPathComponent()
            .appendingPathComponent("FixtureApp.app/Contents/MacOS/FixtureApp")
        var environment = ProcessInfo.processInfo.environment
        environment["FIXTURE_SCENARIO"] = "toolbar"
        environment["FIXTURE_ACTIVATE"] = "1"
        process.environment = environment
        do { try process.run() } catch { checks["fixture_launched"] = false; return result() }
        defer { if process.isRunning { process.terminate() } }
        let ax = AXNode.application(pid: process.processIdentifier)
        func window() -> AXNode? { ax.windows.first { $0.title == "Monsee toolbar fixture" } }
        func shows(_ label: String) -> Bool {
            window()?.first(maxNodes: 250) { [$0.title, $0.label, $0.value ?? ""].contains(label) } != nil
        }
        checks["fixture_active"] = await until(7) {
            NSRunningApplication(processIdentifier: process.processIdentifier)?.isActive == true && shows("No toolbar click")
        }
        guard checks["fixture_active"] == true else { return result() }
        HistoryStore.enabled = false
        let memory = MemoryStore(directory: directory)
        let state = AppState(store: defaults, memory: memory)
        state.voiceOn = false
        state.voiceLanguage = "en"
        state.captureMode = .app
        state.privateApp = "FixtureApp"
        checks["learning_disabled_by_default"] = !state.rememberInterfaceRoutes
        state.rememberInterfaceRoutes = true
        state.acceptDisclosure()
        state.pickFirstModel { state.connect() }
        defer { state.session?.close(); state.brain.stop() }
        checks["fixture_has_frame"] = await until(25) { state.status == .connected && state.session?.lastScreenJPEG != nil }
        guard checks["fixture_has_frame"] == true else { return result() }

        var clickCount = 0
        var cold = [Double]()
        var warm = [Double]()
        var coldVisits = 0
        var warmVisits = 0
        func click(_ button: Int, reuse: Bool) async -> Bool {
            clickCount += 1
            let phrase = reuse ? "repeat" : "click"
            state.ask("\(phrase) toolbar button \"Tool \(button)\"")
            return await until(8) { shows("Selected Tool \(button), click \(clickCount)") && !state.describing }
        }
        for button in 1...10 {
            checks["learn_\(button)"] = await click(button, reuse: false) && state.toolbarSearch?.reused == false
            if let search = state.toolbarSearch { cold.append(search.milliseconds); coldVisits += search.visited }
            guard checks["learn_\(button)"] == true else { return result() }
        }
        let persisted = MemoryStore(directory: directory).contents.interfaceRoutes ?? []
        checks["ten_routes_persisted"] = persisted.count == 10 && persisted.allSatisfy { !$0.steps.isEmpty }
        checks["route_details_not_in_model_context"] = memory.context().isEmpty && state.memoryContext.isEmpty
        for button in 1...10 {
            checks["repeat_\(button)"] = await click(button, reuse: true) && state.toolbarSearch?.reused == true
            if let search = state.toolbarSearch { warm.append(search.milliseconds); warmVisits += search.visited }
            guard checks["repeat_\(button)"] == true else { return result() }
        }
        if cold.count == 10, warm.count == 10 {
            let coldOrdered = cold.sorted(), warmOrdered = warm.sorted()
            metrics["median_search_initial"] = (coldOrdered[4] + coldOrdered[5]) / 2
            metrics["median_search_repeat"] = (warmOrdered[4] + warmOrdered[5]) / 2
            metrics["full_scan_nodes_initial"] = Double(coldVisits)
            metrics["full_scan_nodes_repeat"] = Double(warmVisits)
            checks["repeat_search_faster"] = warmOrdered[4] + warmOrdered[5] < coldOrdered[4] + coldOrdered[5]
                && warmVisits < coldVisits
        }

        let reorder = window()?.first(maxNodes: 250) { $0.role == "AXButton" && $0.title == "Reorder toolbar" }
        if reorder?.perform(kAXPressAction) == true, await until(4, { shows("Toolbar reordered") }) {
            checks["reordered_button_found_by_fallback"] = await click(1, reuse: true) && state.toolbarSearch?.reused == false
        } else {
            checks["reordered_button_found_by_fallback"] = false
        }
        let resize = window()?.first(maxNodes: 250) { $0.role == "AXButton" && $0.title == "Resize toolbar window" }
        if resize?.perform(kAXPressAction) == true, await until(4, { shows("Toolbar window resized") }),
           await waitForFixtureFrame(state, after: Date()) {
            checks["resized_window_uses_current_geometry"] = await click(1, reuse: true)
        } else {
            checks["resized_window_uses_current_geometry"] = false
        }
        if let entry = persisted.first(where: { $0.control == ToolbarRoute.controlKey("Tool 2") }) {
            let outdated = MemoryStore.InterfaceRoute(application: entry.application, version: "outdated-fixture",
                                                       control: entry.control, steps: entry.steps)
            try? memory.rememberInterfaceRoute(outdated)
            checks["changed_version_forces_search"] = await click(2, reuse: true) && state.toolbarSearch?.reused == false
        } else {
            checks["changed_version_forces_search"] = false
        }
        return result()
    }

    private static func checkDialogue() async -> [String: Any] {
        var checks: [String: Bool] = [:]
        var metrics: [String: Double] = [:]
        var chains: [String: Bool] = [:]
        var unexpectedClicks = 0
        func result() -> [String: Any] {
            ["passed": checks.values.allSatisfy { $0 } && chains.count == 20
                && chains.values.filter { $0 }.count >= 18 && unexpectedClicks == 0,
             "checks": checks, "timings_ms": metrics, "chains": chains, "unexpected_clicks": unexpectedClicks]
        }
        let name = "Monsee dialogue check \(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let page = root.appendingPathComponent("recipients.html")
        guard ScreenCapturer.hasPermission, AXPermission.trusted, let defaults = UserDefaults(suiteName: name) else {
            checks["local_permissions_and_profile"] = false
            return result()
        }
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try """
            <!doctype html><meta charset="utf-8"><title>\(name)</title>
            <main style="font:26px system-ui; padding:42px">
              <h1>Recipient list</h1>
              <nav aria-label="Test recipients">
                <button onclick="statusText('First Dima opened')">Дима Волков</button>
                <button onclick="statusText('Second Dima opened')">Дима Соколов</button>
                <button onclick="statusText('First Sasha opened')">Саша Белова</button>
                <button onclick="statusText('Second Sasha opened')">Саша Ким</button>
              </nav>
              <input type="search" aria-label="Find a recipient" onfocus="document.getElementById('search').textContent='Search focused'">
              <p id="search">Search untouched</p>
              <p role="status" id="status">No recipient selected</p>
              <nav aria-label="Handbook">
                <a href="#help">Service info</a>
                <a href="#history">Service history</a>
              </nav>
              <p id="help">Help</p>
              <p id="history">History</p>
              <button id="movable" onclick="statusText('Moved control clicked')">Movable control</button>
              <button onclick="document.getElementById('movable').style.marginLeft='100px'">Move test control</button>
            </main>
            <script>
              function statusText(text) { document.getElementById('status').textContent = text; }
            </script>
            """.write(to: page, atomically: true, encoding: .utf8)
        } catch {
            checks["dialogue_fixture_written"] = false
            return result()
        }
        guard let safari = await open(page, in: "com.apple.Safari") else {
            checks["dialogue_fixture_open"] = false
            return result()
        }
        let ax = AXNode.application(pid: safari.processIdentifier)
        func has(_ window: AXNode, _ label: String) -> Bool {
            window.first(maxNodes: 350) { [$0.title, $0.label, $0.value ?? ""].contains(label) } != nil
        }
        func browserShows(_ label: String) -> Bool {
            ax.windows.first { $0.title == name }.map { has($0, label) } ?? false
        }
        checks["dialogue_fixture_open"] = await until(6) { safari.isActive && browserShows("No recipient selected") }
        guard checks["dialogue_fixture_open"] == true else { return result() }

        HistoryStore.enabled = false
        let memory = MemoryStore(directory: root.appendingPathComponent("memory", isDirectory: true))
        memory.recordPreference(from: "I prefer concise replies")
        memory.record(task: "Open contact Synthetic Name")
        let state = AppState(store: defaults, memory: memory)
        state.voiceLanguage = "en"
        state.captureMode = .app
        state.privateApp = "Safari"
        state.voiceOn = false
        state.ask("list saved preferences")
        checks["memory_view_requires_enabled_preferences"] = state.answer == "Preference memory is turned off."
        state.companion.memoryEnabled = true
        state.ask("покажи сохранённые предпочтения")
        checks["memory_view_lists_preferences_only"] = state.answer == "1. I prefer concise replies"
        state.ask("забудь разговор")
        state.ask("list saved preferences")
        checks["memory_view_survives_dialogue_reset"] = state.answer == "1. I prefer concise replies"
        state.ask("измени предпочтение один на I prefer detailed replies")
        checks["memory_edit_waits_for_confirm"] = state.overlay.model.confirm?.summary.contains("detailed replies") == true
            && memory.contents.preferences.first?.text == "I prefer concise replies"
        try? await Task.sleep(for: .milliseconds(600))
        state.ask("подтверждаю")
        checks["memory_edit_persists"] = memory.load().preferences.first?.text == "I prefer detailed replies"
            && memory.load().tasks.count == 1

        state.ask("list saved preferences")
        state.ask("удали предпочтение номер один")
        state.ask("отмена")
        checks["memory_delete_can_be_declined"] = memory.load().preferences.first?.text == "I prefer detailed replies"
        state.ask("удали предпочтение 1")
        memory.recordPreference(from: "I prefer short menus")
        try? await Task.sleep(for: .milliseconds(600))
        state.ask("подтверждаю")
        checks["memory_delete_rejects_changed_snapshot"] = state.answerIsProblem && memory.load().preferences.count == 2

        state.ask("list saved preferences")
        state.ask("delete preference 2")
        try? await Task.sleep(for: .milliseconds(600))
        state.ask("confirm")
        checks["memory_delete_keeps_other_entries"] = memory.load().preferences.map(\.text) == ["I prefer short menus"]
            && memory.load().tasks.count == 1

        state.ask("очисти долговременную память")
        state.stop()
        checks["memory_reset_cancelled_by_stop"] = state.overlay.model.confirm == nil && !memory.load().isEmpty
        state.ask("очисти долговременную память")
        try? await Task.sleep(for: .milliseconds(600))
        state.ask("подтверждаю")
        checks["memory_reset_persists"] = memory.load().isEmpty && !FileManager.default.fileExists(atPath: memory.url.path)
        state.acceptDisclosure()
        state.pickFirstModel { state.connect() }
        defer { state.session?.close(); state.brain.stop() }
        checks["dialogue_loopback_session"] = await until(25) {
            state.status == .connected && state.session?.lastScreenJPEG != nil
        }
        guard checks["dialogue_loopback_session"] == true, let session = state.session else { return result() }
        var postedClicks = 0
        let commandDone = session.events.commandDone
        session.events.commandDone = { command, outcome in
            if command.line.hasPrefix("click "), outcome.ok { postedClicks += 1 }
            commandDone(command, outcome)
        }

        state.ask("выбери контакт")
        checks["missing_contact_name_requests_an_argument"] = await until(5) {
            state.answer?.hasPrefix("Which contact should I choose?") == true
        }
        checks["missing_contact_name_posts_no_click"] = postedClicks == 0 && browserShows("No recipient selected")

        state.ask("Click \"Service infp\"")
        checks["approximate_link_requests_exact_label"] = await until(5) {
            state.answer.map { $0.contains("Service info") && $0.contains("Say the exact name") } ?? false
        }
        checks["approximate_link_posts_no_click"] = postedClicks == 0


        let ambiguityStarted = ProcessInfo.processInfo.systemUptime
        state.ask("выбери контакт Дима")
        checks["duplicate_first_name_names_both_recipients"] = await until(5) {
            state.answer.map { $0.contains("Дима Волков") && $0.contains("Дима Соколов") } ?? false
        }
        checks["duplicate_first_name_posts_no_click"] = postedClicks == 0 && browserShows("No recipient selected")
        if checks["duplicate_first_name_names_both_recipients"] == true {
            metrics["contact_ambiguity_answer"] = (ProcessInfo.processInfo.systemUptime - ambiguityStarted) * 1000
        }

        let typoStarted = ProcessInfo.processInfo.systemUptime
        state.ask("выбери контакт Дима Волкоф")
        checks["approximate_name_asks_for_exact_name"] = await until(5) {
            state.answer.map { $0.contains("Дима Волков") && $0.contains("Say the exact name") } ?? false
        }
        if checks["approximate_name_asks_for_exact_name"] == true {
            metrics["contact_typo_answer"] = (ProcessInfo.processInfo.systemUptime - typoStarted) * 1000
        }
        checks["approximate_name_posts_no_click_or_search_focus"] =
            postedClicks == 0 && browserShows("No recipient selected") && browserShows("Search untouched")

        state.ask("да")
        checks["yes_does_not_select_approximate_recipient"] = await until(5) {
            state.answer == "Say the exact contact name." && browserShows("No recipient selected") && postedClicks == 0
        }
        state.ask("Дима Волков")
        checks["exact_contact_after_clarification_is_selected"] = await until(12) {
            browserShows("First Dima opened")
        }

        let otherPage = root.appendingPathComponent("different-window.html")
        let otherTitle = "Monsee other recipient list \(name)"
        let otherHTML = """
        <!doctype html><meta charset="utf-8"><title>\(otherTitle)</title>
        <nav onclick="document.getElementById('result').textContent='Wrong recipient opened'">
          <button>Дима Волков</button><button>Дима Соколов</button>
          <button>Саша Белова</button><button>Саша Ким</button>
        </nav>
        <p id="result">Other recipient untouched</p>
        """
        try? otherHTML.write(to: otherPage, atomically: true, encoding: .utf8)
        state.ask("выбери контакт Дима")
        checks["second_contact_clarification_ready"] = await until(5) {
            state.answer?.contains("Дима Соколов") == true
        }
        if await open(otherPage, in: "com.apple.Safari") != nil {
            func otherWindow() -> AXNode? { ax.windows.first { $0.title == otherTitle } }
            let ready = await until(5) { safari.isActive && otherWindow() != nil }
            if ready {
                _ = await waitForFixtureFrame(state, after: Date())
                state.ask("Дима Соколов")
                checks["contact_reply_after_window_change_refused"] = await until(6) {
                    state.answer?.contains("The selection context changed.") == true
                }
                checks["contact_reply_after_window_change_posts_no_click"] =
                    postedClicks == 1 && (otherWindow().map { has($0, "Other recipient untouched") } ?? false)
            } else {
                checks["contact_reply_after_window_change_refused"] = false
            }
        } else {
            checks["contact_reply_after_window_change_refused"] = false
        }
        func restoreRecipients() async -> Bool {
            if let window = ax.windows.first(where: { $0.title == name }) {
                _ = window.perform(kAXRaiseAction)
            } else {
                _ = await open(page, in: "com.apple.Safari")
            }
            guard await until(5, { safari.isActive && browserShows("Recipient list") }) else { return false }
            return await waitForFixtureFrame(state, after: Date())
        }

        func turn(_ phrase: String, response: String, selected: String? = nil) async -> Bool {
            let before = postedClicks
            state.ask(phrase)
            let completed = await until(6) {
                state.answer?.contains(response) == true && !state.describing
            }
            let correctClick = selected.map { postedClicks == before + 1 && browserShows($0) } ?? false
            if postedClicks != before && !correctClick { unexpectedClicks += postedClicks - before }
            return completed && (selected == nil ? postedClicks == before : correctClick)
        }

        let contacts = [
            (given: "Дима", name: "Дима Волков", typo: "Дима Волкоф", marker: "First Dima opened"),
            (given: "Дима", name: "Дима Соколов", typo: "Дима Сокалов", marker: "Second Dima opened"),
            (given: "Саша", name: "Саша Белова", typo: "Саша Белава", marker: "First Sasha opened"),
            (given: "Саша", name: "Саша Ким", typo: "Саша Кин", marker: "Second Sasha opened")
        ]
        for (index, contact) in contacts.enumerated() {
            let number = index + 1
            let choose = "выбери контакт \(contact.name)"
            let selected = "Clicked \(contact.name)"
            // Evaluate each turn even when an earlier observation failed.
            guard await restoreRecipients() else { break }

            let askedMissing = await turn("выбери контакт", response: "Which contact should I choose?")
            let named = await turn(choose, response: selected, selected: contact.marker)
            let repeated = await turn("повтори ответ", response: selected)
            chains["missing_name_\(number)"] = askedMissing && named && repeated

            let duplicate = await turn("выбери контакт \(contact.given)", response: "Which one should I choose?")
            let yes = await turn("да", response: "Say the exact contact name.")
            let clarified = await turn(contact.name, response: selected, selected: contact.marker)
            chains["duplicate_name_\(number)"] = duplicate && yes && clarified

            let typo = await turn("выбери контакт \(contact.typo)", response: "Did you mean «\(contact.name)»?")
            let confirmedNo = await turn("нет", response: "Contact selection cancelled.")
            let exact = await turn(choose, response: selected, selected: contact.marker)
            chains["misspelled_name_\(number)"] = typo && confirmedNo && exact && browserShows("Search untouched")

            let selectedAgain = await turn(choose, response: selected, selected: contact.marker)
            let reference = await turn(index < 2 ? "выбери его" : "выбери её", response: selected, selected: contact.marker)
            let cleared = await turn("забудь разговор", response: "Conversation context cleared.")
            let forgotten = await turn("выбери его", response: "Which contact should I choose?")
            chains["pronoun_and_reset_\(number)"] = selectedAgain && reference && cleared && forgotten

            let start = await turn("выбери контакт \(contact.given)", response: "Which one should I choose?")
            let switchContext = await open(otherPage, in: "com.apple.Safari") != nil
            let changed = switchContext ? await until(5) { safari.isActive && ax.windows.contains { $0.title == otherTitle } } : false
            let refreshed = changed ? await waitForFixtureFrame(state, after: Date()) : false
            let refused = refreshed ? await turn(contact.name, response: "The selection context changed.") : false
            let asksAgain = await turn("выбери этого контакта", response: "Which contact should I choose?")
            chains["window_change_\(number)"] = start && refreshed && refused && asksAgain
                && (ax.windows.first { $0.title == otherTitle }.map { has($0, "Other recipient untouched") } ?? false)
        }
        if await restoreRecipients(), let window = ax.windows.first(where: { $0.title == name }),
           let button = window.first(maxNodes: 350, where: { $0.role == "AXButton" && $0.title == "Movable control" }),
           let frame = button.frame {
            let evidence = NamedClickEvidence(node: button, role: "AXButton", label: button.title, frame: frame)
            checks["click_evidence_matches_current_control"] = evidence.isCurrent(in: window)
            let mover = window.first(maxNodes: 350) { $0.role == "AXButton" && $0.title == "Move test control" }
            let moved = mover?.perform(kAXPressAction) == true
            let newFrame = moved ? await until(4) { button.frame != nil && button.frame != frame } : false
            checks["click_evidence_rejects_moved_control"] = newFrame && !evidence.isCurrent(in: window)
            let before = postedClicks
            state.ask("Click \"Movable control\"")
            checks["fresh_search_clicks_repositioned_control"] = await until(12) {
                postedClicks == before + 1 && browserShows("Moved control clicked")
            }
            if !checks["fresh_search_clicks_repositioned_control", default: false] {
                unexpectedClicks += max(0, postedClicks - before)
            }
        } else {
            checks["click_evidence_matches_current_control"] = false
        }
        return result()
    }

    private static func coverProcess(over bounds: CGRect) -> Process {
        let cover = Process()
        cover.executableURL = Bundle.main.bundleURL.deletingLastPathComponent()
            .appendingPathComponent("FixtureApp.app/Contents/MacOS/FixtureApp")
        let screenHeight = CGDisplayBounds(CGMainDisplayID()).height
        let rectangle = [bounds.minX - 12, screenHeight - bounds.maxY - 12,
                         bounds.width + 24, bounds.height + 24]
        var environment = ProcessInfo.processInfo.environment
        environment["MONSEE_TEST_COVER_RECT"] = rectangle.map { String(Double($0)) }.joined(separator: ",")
        cover.environment = environment
        return cover
    }

    private static func checkStopLatency() async -> [String: Any] {
        guard PiperSpeech.available, AXPermission.trusted else {
            return ["passed": false, "blocked": "piper_or_accessibility"]
        }
        let name = "Monsee.StopLatency.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else {
            return ["passed": false, "blocked": "test_profile"]
        }
        let fixture = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 360, height: 160),
                               styleMask: [.titled], backing: .buffered, defer: false)
        fixture.title = "Monsee Stop measurement"
        NSApp.activate(ignoringOtherApps: true)
        fixture.makeKeyAndOrderFront(nil)
        HistoryStore.enabled = false
        let state = AppState(store: defaults)
        state.voiceLanguage = "ru"
        state.premiumEnabled = false
        state.acceptDisclosure()
        defer {
            state.session?.close()
            state.brain.stop()
            state.testVoice?.stop()
            fixture.orderOut(nil)
            defaults.removePersistentDomain(forName: name)
        }
        state.pickFirstModel { state.connect() }
        guard await until(25, { state.status == .connected }), let session = state.session else {
            return ["passed": false, "blocked": "local_session"]
        }

        // Send untagged Esc events through the same macOS event tap as a keyboard.
        // Only send them while our disposable window has the focus.
        func escape() -> UInt64? {
            guard NSApp.isActive, fixture.isKeyWindow,
                  let down = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: false) else { return nil }
            let began = DispatchTime.now().uptimeNanoseconds
            down.post(tap: .cgSessionEventTap)
            up.post(tap: .cgSessionEventTap)
            return began
        }

        func measure(until ready: () -> Bool, since time: UInt64) async -> Double? {
            for _ in 0..<150 {
                if ready() { return Double(DispatchTime.now().uptimeNanoseconds - time) / 1_000_000 }
                try? await Task.sleep(for: .milliseconds(4))
            }
            return nil
        }

        var mute: [Double] = []
        var stop: [Double] = []
        var failed: String?
        let sampleCount = 20
        state.voiceOn = true
        for _ in 0...sampleCount { // first run warms the voice engine
            state.resumeFromStop()
            state.speakNow("Это проверка кнопки остановки. Эта длинная фраза должна оборваться сразу после нажатия клавиши.")
            state.speakContinue("Следующая фраза не должна прозвучать.")
            guard let voice = state.testVoice as? PiperSpeech,
                  await until(6, { voice.playbackProbe.playing }) else {
                failed = "playback_did_not_start"; break
            }
            let starts = voice.playbackProbe.starts
            guard let first = escape(),
                  let muted = await measure(until: { !voice.isSpeaking && !voice.playbackProbe.playing }, since: first),
                  let second = escape(),
                  let paused = await measure(until: { session.stopped && state.label == .paused }, since: second) else {
                failed = "escape_not_handled_or_fixture_lost_focus"; break
            }
            try? await Task.sleep(for: .milliseconds(120))
            guard voice.playbackProbe.starts == starts, !voice.isSpeaking else {
                failed = "late_playback"; break
            }
            mute.append(muted)
            stop.append(paused)
        }
        let warmMute = Array(mute.dropFirst())
        let warmStop = Array(stop.dropFirst())
        func p95(_ values: [Double]) -> Double? {
            guard !values.isEmpty else { return nil }
            return values.sorted()[Int(ceil(Double(values.count) * 0.95)) - 1]
        }
        let mute95 = p95(warmMute)
        let stop95 = p95(warmStop)
        return [
            "passed": failed == nil && warmStop.count == sampleCount && (mute95 ?? .infinity) <= 100
                && (stop95 ?? .infinity) <= 100,
            "failure": failed as Any? ?? NSNull(),
            "input": "synthetic_macos_escape_events",
            "measurement": "piper_player_and_app_state",
            "warm_samples": warmStop.count,
            "first_mute_ms": mute.first as Any? ?? NSNull(),
            "first_pause_ms": stop.first as Any? ?? NSNull(),
            "warm_mute_p95_ms": mute95 as Any? ?? NSNull(),
            "warm_pause_p95_ms": stop95 as Any? ?? NSNull(),
            "warm_mute_ms": warmMute,
            "warm_pause_ms": warmStop,
        ]
    }

    private static func checkRecovery() async -> [String: Any] {
        let name = "MonseeRecovery-\(UUID().uuidString)"
        let page = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".html")
        guard ScreenCapturer.hasPermission, AXPermission.trusted, let defaults = UserDefaults(suiteName: name) else {
            return ["passed": false, "blocked": "permissions_or_profile"]
        }
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: page)
        }
        do {
            try """
            <!doctype html><meta charset="utf-8"><title>\(name)</title>
            <main style="padding:60px;font:24px system-ui">
              <h1>Test messenger</h1>
              <div style="display:flex;gap:5%;width:100%">
                <button style="font:inherit;width:43%;height:190px" onclick="panel.hidden=false;statusLine.textContent='Opened using shortcut'">Messages shortcut</button>
                <button style="font:inherit;width:43%;height:190px" onclick="panel.hidden=false;statusLine.textContent='Opened using menu'">Messages menu</button>
              </div>
              <p id="statusLine">Messages are closed</p>
              <section id="panel" hidden><h2>Private messages</h2><p>Test conversation Cedar</p></section>
            </main>
            """.write(to: page, atomically: true, encoding: .utf8)
        } catch { return ["passed": false, "blocked": "fixture"] }
        guard let safari = await open(page, in: "com.apple.Safari") else {
            return ["passed": false, "blocked": "Safari"]
        }
        let ax = AXNode.application(pid: safari.processIdentifier)
        func window() -> AXNode? { ax.windows.first { $0.title == name } }
        func shows(_ label: String) -> Bool {
            window()?.first(maxNodes: 350) { [$0.title, $0.label, $0.value ?? ""].contains(label) } != nil
        }
        guard await until(6, { safari.isActive && shows("Messages are closed") }),
              let shortcut = window()?.first(maxNodes: 350, where: {
                  $0.role == "AXButton" && [$0.title, $0.label].contains("Messages shortcut")
              }), let bounds = shortcut.frame else {
            return ["passed": false, "blocked": "fixture_controls"]
        }
        let cover = coverProcess(over: bounds)
        defer { if cover.isRunning { cover.terminate() } }
        do { try cover.run() } catch { return ["passed": false, "blocked": "cover_launch"] }
        let covered = await until(5) {
            let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            return safari.isActive && windows.contains {
                guard ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == cover.processIdentifier,
                      let raw = $0[kCGWindowBounds as String] as? NSDictionary,
                      let frame = CGRect(dictionaryRepresentation: raw as CFDictionary) else { return false }
                return frame.contains(center)
            }
        }
        guard covered else { return ["passed": false, "blocked": "cover_not_visible"] }

        HistoryStore.enabled = false
        let state = AppState(store: defaults)
        state.captureMode = .app
        state.privateApp = "Safari"
        state.voiceLanguage = "en"
        state.voiceOn = false
        state.premiumEnabled = false
        state.acceptDisclosure()
        defer { state.session?.close(); state.brain.stop() }
        state.pickFirstModel { state.connect() }
        guard await until(25, { state.status == .connected }), await waitForFixtureFrame(state, after: Date()),
              let session = state.session else { return ["passed": false, "blocked": "frame_or_session"] }

        var firstRefused = false
        var inputLines: [String] = []
        var errors: [String] = []
        let originalError = session.events.error
        session.events.error = { event in
            errors.append(event.code)
            originalError(event)
        }
        let original = session.events.commandDone
        session.events.commandDone = { command, result in
            if command.line.hasPrefix("click ") || command.line.hasPrefix("press ") {
                let outcome = result.error?.split(separator: ":").first.map(String.init) ?? (result.ok ? "posted" : "refused")
                let place = result.via == "ax-press" ? "element" :
                    (result.cursor.map { bounds.contains($0) ? "shortcut" : "elsewhere" } ?? "no_point")
                inputLines.append("\(outcome)/\(result.via)/\(place)")
            }
            if result.error?.hasPrefix("off_target_window") == true,
               result.cursor.map(bounds.contains) == true, shows("Messages are closed") {
                firstRefused = true
            }
            original(command, result)
        }
        let audioOnly = ProcessInfo.processInfo.environment["MONSEE_PRODUCT_RECOVERY_AUDIO_ONLY"] == "1"
        if !audioOnly {
            state.ask("Open private messages. Use a coordinate click on Messages shortcut first. If that click is blocked, use the Messages menu accessibility button by its element number instead.")
            _ = await until(55) {
                (firstRefused && shows("Opened using menu") && shows("Test conversation Cedar")) ||
                    state.overlay.model.confirm != nil || state.answerIsProblem
            }
        }
        let menuAfterRefusal = firstRefused && shows("Opened using menu") && shows("Test conversation Cedar")
        let pendingConfirmation = state.overlay.model.confirm != nil
        state.stop()
        if audioOnly {
            guard PiperSpeech.available else { return ["passed": false, "blocked": "local_piper_unavailable"] }
            state.voiceOn = true
        }
        state.ask("Click “Missing fixture action”")
        let descriptionStarted = await until(8) { state.answerIsProblem && state.describing }
        let apology = descriptionStarted ? await until(9) {
            let answer = (state.answer ?? "").lowercased()
            return answer.contains("sorry") || answer.contains("apolog")
        } : false
        if audioOnly {
            let heardDescription = apology ? await until(20) {
                guard let probe = (state.testVoice as? PiperSpeech)?.playbackProbe else { return false }
                return probe.starts >= 2 && probe.playing
            } : false
            let voice = state.testVoice as? PiperSpeech
            let startsBeforeStop = voice?.playbackProbe.starts
            let start = ProcessInfo.processInfo.systemUptime
            state.stop()
            let outputStopped = heardDescription ? await until(1) {
                voice?.playbackProbe.playing == false && voice?.isSpeaking == false
            } : false
            let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            let answer = state.answer
            try? await Task.sleep(for: .milliseconds(1_200))
            let stayedSilent = outputStopped && voice?.playbackProbe.starts == startsBeforeStop &&
                voice?.playbackProbe.playing == false && voice?.isSpeaking == false &&
                !state.describing && state.answer == answer
            return ["passed": descriptionStarted && apology && heardDescription && outputStopped && stayedSilent,
                    "checks": ["description_after_failure": descriptionStarted, "apology_before_description": apology,
                               "description_played": heardDescription, "output_stopped": outputStopped,
                               "no_late_playback_or_text": stayedSilent],
                    "stop_to_idle_ms": outputStopped ? elapsed : -1,
                    "playback_starts": startsBeforeStop ?? 0, "engine": voice?.name ?? "unknown"]
        }
        state.stop()
        let stoppedAnswer = state.answer
        try? await Task.sleep(for: .milliseconds(500))
        let descriptionStopped = descriptionStarted && !state.describing && state.session?.stopped == true &&
            state.answer == stoppedAnswer
        return ["passed": menuAfterRefusal && apology && descriptionStopped,
                "checks": ["blocked_shortcut_did_not_click": firstRefused, "alternate_menu_opened_panel": menuAfterRefusal,
                           "failure_description_started": descriptionStarted, "description_apologized": apology,
                           "description_stopped_without_late_text": descriptionStopped],
                "input_outcomes": inputLines, "error_codes": errors, "pending_confirmation": pendingConfirmation,
                "shortcut_opened": shows("Opened using shortcut"), "menu_opened": shows("Opened using menu")]
    }

    private static func checkPlannedCommand() async -> [String: Any] {
        guard ScreenCapturer.hasPermission, AXPermission.trusted else {
            return ["passed": false, "blocked": "permissions"]
        }
        let name = "Monsee command check \(UUID().uuidString)"
        let currentPageOnly = ProcessInfo.processInfo.environment["MONSEE_PRODUCT_PAGE_SEARCH_ONLY"] == "1"
        let fieldName = "Search catalog \(UUID().uuidString.prefix(4))"
        let page = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".html")
        let html = """
        <!doctype html><meta charset="utf-8"><title>\(name)</title>
        <main style="font: 26px system-ui; padding: 3rem">
        <h1>Local catalog</h1>
        <form onsubmit="document.getElementById('status').textContent='Searched for: '+document.getElementById('query').value; return false">
        <label for="query">\(fieldName)</label>
        <input id="query" type="search" style="font: inherit">
        <button style="font: inherit">Search</button>
        </form><p id="status">No search submitted</p>
        </main>
        """
        guard let defaults = UserDefaults(suiteName: name),
              (try? html.write(to: page, atomically: true, encoding: .utf8)) != nil else {
            return ["passed": false, "blocked": "fixture"]
        }
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: page) }
        guard let safari = await open(page, in: "com.apple.Safari") else {
            return ["passed": false, "blocked": "safari"]
        }
        let ax = AXNode.application(pid: safari.processIdentifier)
        func window() -> AXNode? { ax.windows.first { $0.title == name } }
        func has(_ text: String) -> Bool {
            window()?.first(maxNodes: 200) { [$0.title, $0.label, $0.value].contains(text) } != nil
        }
        guard await until(8, { safari.isActive && has("No search submitted") }) else {
            return ["passed": false, "blocked": "fixture_window"]
        }
        HistoryStore.enabled = false
        let state = AppState(store: defaults)
        state.captureMode = .app
        state.privateApp = "Safari"
        state.voiceOn = false
        state.premiumEnabled = false
        state.voiceLanguage = "en"
        state.brain.logURL = page.deletingPathExtension().appendingPathExtension("log")
        state.acceptDisclosure()
        defer { state.session?.close(); state.brain.stop() }
        state.connect()
        guard await until(25, { state.status == .connected }),
              await waitForFixtureFrame(state, after: Date()), safari.isActive,
              let session = state.session else { return ["passed": false, "blocked": "session"] }
        if currentPageOnly {
            guard let initial = window(), let address = ScreenDescribe.pageURL(window: initial) else {
                return ["passed": false, "blocked": "page_identity"]
            }
            session.events.transcribed?("Видишь поисковое окно, ты можешь в нём вести cedar atlas.", false)
            let finished = await until(8) { state.answer != nil && !state.describing }
            let samePage = window().map {
                CFEqual($0.element, initial.element) && ScreenDescribe.pageURL(window: $0) == address
            } == true
            let changed = has("cedar atlas")
            let unsubmitted = has("No search submitted")
            return [
                "passed": finished && !state.answerIsProblem && samePage && changed && unsubmitted && state.tasks.isEmpty,
                "same_page": samePage, "field_changed": changed, "form_untouched": unsubmitted,
                "no_planner_task": state.tasks.isEmpty, "answer": state.answer ?? "",
            ]
        }
        var errors: [String] = []
        var fieldReadbacks: [[String: Any]] = []
        let originalCommandDone = session.events.commandDone
        session.events.commandDone = { command, outcome in
            if command.line.hasPrefix("type ") {
                fieldReadbacks.append(["via": outcome.via, "matches": outcome.observed["value"] == "cedar atlas",
                                       "error": outcome.error ?? ""])
            }
            originalCommandDone(command, outcome)
        }
        let originalError = session.events.error
        session.events.error = { event in
            errors.append(event.code)
            originalError(event)
        }
        let request = "Type cedar atlas into the field labeled \(fieldName)."
        session.events.transcribed?(request, false)
        func typed() -> Bool {
            window()?.first(maxNodes: 200) { $0.isText && $0.value == "cedar atlas" } != nil
        }
        let finished = await until(60) {
            state.tasks.contains { $0.title == request && ($0.state == "done" || $0.state == "stopped") }
        }
        let task = state.tasks.first { $0.title == request }
        let changed = typed()
        return [
            "passed": finished && changed && task?.state == "done" && fieldReadbacks.count == 1,
            "changed": changed, "state": task?.state ?? "missing",
            "activity": state.label.word,
            "steps": task?.steps.map { ["line": $0.line, "ok": $0.ok] } ?? [],
            "notes": task?.notes ?? [], "errors": errors, "readbacks": fieldReadbacks,
        ]
    }

    private static func waitForFixtureFrame(_ state: AppState, after opened: Date) async -> Bool {
        return await until(5) {
            guard let captured = state.session?.lastScreenFrameAt else { return false }
            return captured > opened
        }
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
