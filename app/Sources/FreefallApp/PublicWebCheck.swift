#if DEBUG
import AppKit
import ApplicationServices
import FreefallClient
import FreefallCore

/// Uses public Safari pages and the real Monsee session. Keeps browser data on
/// the Mac and records only pass/fail, timings and redacted diagnostic facts.
@MainActor
enum PublicWebCheck {
    private static let safariID = "com.apple.Safari"

    static func run() async -> [String: Any] {
        guard MonseeApp.active, ScreenCapturer.hasPermission, AXPermission.trusted else {
            return ["passed": false, "blocked": "screen_recording_or_accessibility"]
        }
        let started = Date()
        let profile = "Monsee.PublicWebCheck.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: profile) else {
            return ["passed": false, "blocked": "test_profile"]
        }
        defer { defaults.removePersistentDomain(forName: profile) }
        HistoryStore.enabled = false
        let state = AppState(store: defaults)
        state.captureMode = .app
        state.privateApp = "Safari"
        state.voiceOn = false
        state.premiumEnabled = false
        state.acceptDisclosure()
        defer { state.session?.close(); state.brain.stop() }

        guard let safariURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: safariID),
              let safari = await open(URL(string: "https://www.google.com/")!, with: safariURL) else {
            return ["passed": false, "blocked": "safari"]
        }
        state.pickFirstModel { state.connect() }
        let connected = await until(35) { state.status == .connected }
        guard connected else { return ["passed": false, "blocked": "local_session"] }

        let ax = AXNode.application(pid: safari.processIdentifier)
        AXUIElementSetMessagingTimeout(ax.element, 0.15)
        var rows: [[String: Any]] = []
        var pageReadiness: [String: [String: Bool]] = [:]
        var microphone: String?
        let selected = Set((ProcessInfo.processInfo.environment["MONSEE_PUBLIC_WEB_CASES"] ?? "")
            .split(separator: ",").map(String.init))
        guard selected.isSubset(of: ["01", "03", "04", "26"]) else {
            return ["passed": false, "blocked": "unknown_case_id"]
        }
        func shouldRun(_ id: String) -> Bool { selected.isEmpty || selected.contains(id) }

        func focusedWindow() -> AXNode? {
            guard safari.isActive else { return nil }
            if let raw = ax.attr(kAXFocusedWindowAttribute) ?? ax.attr(kAXMainWindowAttribute),
               CFGetTypeID(raw) == AXUIElementGetTypeID() {
                return AXNode(raw as! AXUIElement)
            }
            return ax.windows.first
        }

        func webArea() -> AXNode? {
            focusedWindow()?.first(maxNodes: 500) { $0.role == "AXWebArea" && $0.frame?.isEmpty == false }
        }

        func currentURL() -> URL? {
            let candidates = [webArea()?.attr(kAXURLAttribute), focusedWindow()?.attr(kAXDocumentAttribute)]
            for candidate in candidates {
                if let url = candidate as? URL { return url }
                if let text = candidate as? String, let url = URL(string: text), url.host != nil { return url }
            }
            guard let toolbar = focusedWindow()?.first(maxNodes: 70, where: { $0.role == "AXToolbar" }) else { return nil }
            return toolbar.first(maxNodes: 90) { node in
                guard node.role == "AXTextField", let value = node.value, let url = URL(string: value) else { return false }
                return ["https", "http"].contains(url.scheme ?? "") && url.host != nil
            }?.value.flatMap(URL.init(string:))
        }

        func select(_ url: URL) async -> Bool {
            state.stop()
            guard await open(url, with: safariURL) != nil else { return false }
            if !safari.isActive { safari.activate() }
            state.resumeFromStop()
            func matches(_ actual: URL?) -> Bool {
                actual?.host?.replacingOccurrences(of: "www.", with: "", options: .anchored)
                    == url.host?.replacingOccurrences(of: "www.", with: "", options: .anchored)
                    && actual?.path == url.path
            }
            let visible = await until(12) { matches(currentURL()) }
            // Wait for a protected frame captured after Safari has committed
            // the expected address. A frame from the last tab cannot pass.
            let visibleAt = Date()
            let ready = visible ? await until(6) {
                matches(currentURL()) && (state.session?.lastScreenFrameAt ?? .distantPast) >= visibleAt
            } : false
            let actual = currentURL()
            pageReadiness[url.host ?? "unknown"] = [
                "safari_active": safari.isActive,
                "focused_window": focusedWindow() != nil,
                "web_area": webArea() != nil,
                "known_url": actual != nil,
                "expected_url": matches(actual),
                "fresh_frame": (state.session?.lastScreenFrameAt ?? .distantPast) >= visibleAt,
            ]
            return ready
        }

        func ask(_ command: String, untilDone: @escaping @MainActor () -> Bool) async -> (Bool, Int) {
            let start = ProcessInfo.processInfo.systemUptime
            state.ask(command)
            _ = await until(25) { untilDone() || (state.answerIsProblem && !state.describing) }
            return (untilDone(), Int((ProcessInfo.processInfo.systemUptime - start) * 1000))
        }

        func record(_ id: String, site: String, status: String, detail: String, time: Int? = nil) {
            var row: [String: Any] = ["id": id, "site": site, "status": status, "detail": detail]
            if let time { row["elapsed_ms"] = time }
            rows.append(row)
        }

        if shouldRun("01"), await select(URL(string: "https://www.google.com/")!) {
            state.voiceLanguage = "ru"
            func officialDomain(_ url: URL?) -> Bool {
                ["nmrk.kz", "www.nmrk.kz"].contains(url?.host ?? "")
            }
            func googleResults(_ url: URL?) -> Bool {
                ["google.com", "www.google.com"].contains(url?.host ?? "") && url?.path == "/search"
            }
            let commandDone = state.session?.events.commandDone
            let onError = state.session?.events.error
            var openDiagnostic = "open_not_dispatched"
            state.session?.events.commandDone = { command, result in
                if command.line.hasPrefix("open ") {
                    openDiagnostic = result.ok ? "open_acknowledged" :
                        result.error?.split(separator: ":").first.map(String.init) ?? "open_refused"
                }
                commandDone?(command, result)
            }
            state.session?.events.error = { event in
                if openDiagnostic == "open_not_dispatched" {
                    let message = event.message.lowercased()
                    let reasons = [("safety gate", "safety_gate"),
                                   ("screen", "screen_unavailable"), ("frame", "screen_unavailable"),
                                   ("target app", "off_target_app"), ("address", "invalid_address"),
                                   ("already acting", "another_session_acting"),
                                   ("confirmation", "confirmation_required"), ("open_failed", "open_failed"),
                                   ("open_timeout", "open_timeout"), ("stopped", "stopped")]
                    openDiagnostic = reasons.first(where: { message.contains($0.0) })?.1 ?? event.code
                }
                onError?(event)
            }
            let (_, timing) = await ask("Найди официальный сайт Национального музея Республики Казахстан") {
                let url = currentURL()
                return officialDomain(url) || googleResults(url)
            }
            let found = officialDomain(currentURL())
            let searched = googleResults(currentURL())
            if let commandDone { state.session?.events.commandDone = commandDone }
            if let onError { state.session?.events.error = onError }
            let candidate = searched && (webArea()?.first(maxNodes: 1200) { node in
                node.role == "AXLink" && officialDomain(node.attr(kAXURLAttribute) as? URL)
            } != nil)
            record("01", site: "google.com", status: found ? "passed" : searched ? "partial" : "failed",
                   detail: found ? "official_domain_verified" :
                       candidate ? "official_result_visible_not_opened" :
                       searched ? "search_results_open_official_link_unverified" : "search_results_not_reached; \(openDiagnostic)",
                   time: timing)
        } else if shouldRun("01") {
            record("01", site: "google.com", status: "blocked", detail: "page_or_capture_unavailable")
        }

        if shouldRun("03"), await select(URL(string: "https://www.bbc.com/news")!) {
            state.voiceLanguage = "en"
            var headings: [String] = []
            _ = await until(10) {
                headings = webArea().map { visibleHeadlines(in: $0) } ?? []
                return headings.count >= 3
            }
            if headings.count >= 3 {
                let (complete, timing) = await ask("Read the first three news headlines on this page") {
                    !state.describing && state.answer != nil
                }
                let answer = normalized(state.answer ?? "")
                let hits = headings.prefix(3).filter { answer.contains($0) }.count
                record("03", site: "bbc.com/news", status: complete && hits == 3 && !state.answerIsProblem ? "partial" : "failed",
                       detail: "headlines_verified_\(hits)_of_3; publication_date_unchecked", time: timing)
            } else {
                record("03", site: "bbc.com/news", status: "blocked", detail: "fewer_than_three_visible_headlines")
            }
        } else if shouldRun("03") {
            record("03", site: "bbc.com/news", status: "blocked", detail: "page_or_capture_unavailable")
        }

        let wiki = URL(string: "https://ru.wikipedia.org/wiki/Алма-Ата")!
        if shouldRun("04"), await select(wiki) {
            state.voiceLanguage = "ru"
            let (section, navMs) = await ask("Перейди к разделу «Транспорт»") {
                currentURL()?.fragment?.removingPercentEncoding == "Транспорт"
            }
            if section {
                let (complete, answerMs) = await ask("Прочитай первый абзац раздела «Транспорт» на этой странице") {
                    !state.describing && state.answer != nil
                }
                let answer = normalized(state.answer ?? "")
                let verified = ["автобус", "троллейбус", "такси"].allSatisfy { answer.contains($0) }
                record("04", site: "ru.wikipedia.org", status: complete && verified && !state.answerIsProblem ? "partial" : "failed",
                       detail: verified ? "section_and_paragraph_checked_separately" : "first_paragraph_not_verified",
                       time: navMs + answerMs)
            } else {
                let answer = state.answer ?? ""
                let reason = answer.contains("Не нашёл ссылку") ? "no_same_document_transport_link" :
                    answer.contains("Перехожу к разделу") ? "open_acknowledged_section_not_verified" :
                    state.answerIsProblem ? "app_reported_error" : "transport_section_not_reached"
                record("04", site: "ru.wikipedia.org", status: "failed", detail: reason, time: navMs)
            }
        } else if shouldRun("04") {
            record("04", site: "ru.wikipedia.org", status: "blocked", detail: "page_or_capture_unavailable")
        }

        let photo = URL(string: "https://upload.wikimedia.org/wikipedia/commons/d/d7/Tour_Eiffel_illumin%C3%A9e.jpg")!
        if shouldRun("26"), await select(photo) {
            state.voiceLanguage = "ru"
            let (complete, timing) = await ask("Что изображено на этой фотографии?") {
                !state.describing && state.answer != nil
            }
            let answer = normalized(state.answer ?? "")
            let tower = answer.contains("эйфел") || answer.contains("eiffel")
            let light = ["подсвеч", "освещ", "огн", "сия", "свет"].contains { answer.contains($0) }
            let dusk = ["ноч", "темн", "тёмн", "вечер", "сумерк"].contains { answer.contains($0) }
            let verified = complete && tower && light && dusk && !state.answerIsProblem
            record("26", site: "upload.wikimedia.org", status: verified ? "partial" : "failed",
                   detail: "tower_\(tower); illumination_\(light); dusk_\(dusk); relative_position_unchecked",
                   time: timing)
            if ProcessInfo.processInfo.environment["MONSEE_PUBLIC_WEB_MIC"] == "1" {
                microphone = await checkMicrophone(state, command: "Что изображено на этой фотографии?")
            }
        } else if shouldRun("26") {
            record("26", site: "upload.wikimedia.org", status: "blocked", detail: "photo_or_capture_unavailable")
        }

        var report: [String: Any] = [
            "passed": rows.allSatisfy { ["passed", "partial"].contains($0["status"] as? String ?? "") },
            "started": ISO8601DateFormatter().string(from: started),
            "input": "text",
            "model": MonseeApp.model,
            "macos": ProcessInfo.processInfo.operatingSystemVersionString,
            "scenarios": rows,
            "page_readiness": pageReadiness,
        ]
        if let microphone { report["microphone_photo"] = microphone }
        return report
    }

    private static func checkMicrophone(_ state: AppState, command: String) async -> String {
        guard MicStreamer.permission == .authorized, let session = state.session else { return "permission_or_session" }
        let route = session.events.transcribed
        var matched = false
        session.events.transcribed = { text, stop in
            let request = normalized(text)
            guard !stop, request.contains("фото"), request.contains("изображ") else { return }
            matched = true
            route?(text, stop)
        }
        defer { session.events.transcribed = route }
        state.startListening()
        guard state.listening else { return "recording_not_started" }
        let speech = Process()
        speech.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        speech.arguments = ["-v", "Milena", command]
        do {
            try speech.run()
        } catch {
            state.stop()
            return "speaker_fixture_unavailable"
        }
        guard await until(8, { !speech.isRunning }), speech.terminationStatus == 0 else {
            if speech.isRunning { speech.terminate() }
            state.stop()
            return "speaker_fixture_failed"
        }
        state.stopListening()
        guard await until(12, { matched }) else { return "target_phrase_not_recognized" }
        let complete = await until(20) { !state.describing && state.answer != nil }
        let answer = normalized(state.answer ?? "")
        return complete && answer.contains("эйфел") && !state.answerIsProblem
            ? "recognized_and_answer_verified" : "recognized_answer_not_verified"
    }

    private static func visibleHeadlines(in page: AXNode) -> [String] {
        var pending = [page]
        var examined = 0
        var seen = Set<String>()
        var headings: [String] = []
        while let node = pending.popLast(), examined < 1200, headings.count < 8 {
            examined += 1
            if node.role == "AXHeading" {
                let heading = normalized(node.title.isEmpty ? node.value ?? node.label : node.title)
                if heading.count >= 25, seen.insert(heading).inserted { headings.append(heading) }
            }
            pending.append(contentsOf: node.children.reversed())
        }
        return headings
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    private static func open(_ url: URL, with app: URL) async -> NSRunningApplication? {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        return try? await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: configuration)
    }

    private static func until(_ seconds: TimeInterval, _ condition: @MainActor () -> Bool) async -> Bool {
        let stop = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < stop {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return condition()
    }
}
#endif
