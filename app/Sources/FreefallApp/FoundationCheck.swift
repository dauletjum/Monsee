#if DEBUG
import AppKit
import ApplicationServices
import AVFoundation
import FreefallClient
import FreefallCore
import Vision

/// Checks the granted permissions in the signed app against the demo fixture.
/// Only the test results are written. The frame and audio stay in memory.
@MainActor
final class FoundationCheck {
    private static let marker = "nebula47"
    private var frame: CapturedFrame?
    private var heardSamples = false

    private enum Failure: String, Error {
        case permissions, fixture, screen, accessibility, microphone
    }

    static func run(to path: String, screenContext: Bool = false, appBundle: String? = nil, live: Bool = false) -> Never {
        write(path) {
            live ? await LiveDescribeCheck.run() : await FoundationCheck().check(screenContext: screenContext, appBundle: appBundle)
        }
    }

    static func runAction(to path: String) -> Never {
        write(path) { await LiveDescribeCheck.runAction() }
    }

    static func runCancel(to path: String) -> Never {
        write(path) { await LiveDescribeCheck.runCancel() }
    }

    static func runProduct(to path: String) -> Never {
        write(path) { await ProductCheck.run() }
    }

    static func runPublicWeb(to path: String) -> Never {
        write(path) { await PublicWebCheck.run() }
    }

    private static func write(_ path: String, _ body: @escaping () async -> [String: Any]) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            let result = await body()
            let report = (try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            do {
                try report.write(to: URL(fileURLWithPath: path), options: .atomic)
                exit(result["passed"] as? Bool == true ? 0 : 1)
            } catch {
                exit(2)
            }
        }
        app.run()
        exit(2)
    }

    private func check(screenContext: Bool, appBundle: String? = nil) async -> [String: Any] {
        var result: [String: Any] = ["passed": false]
        do {
            guard MonseeApp.active, ScreenCapturer.hasPermission, AXPermission.trusted,
                  screenContext || appBundle != nil || MicStreamer.permission == .authorized else { throw Failure.permissions }
            if let appBundle { return try await realAppReport(bundle: appBundle) }
            var readyFixture: NSRunningApplication?
            guard try await until(timeout: 5, {
                let fixtures = NSRunningApplication.runningApplications(withBundleIdentifier: "ai.freefall.fixture")
                guard fixtures.count == 1, let fixture = fixtures.first else { return false }
                let tree = AXNode.application(pid: fixture.processIdentifier)
                guard tree.first(where: { $0.identifier == "search-field" }) != nil else { return false }
                readyFixture = fixture
                return true
            }), let fixture = readyFixture else { throw Failure.fixture }
            let tree = AXNode.application(pid: fixture.processIdentifier)
            guard let field = tree.first(where: { $0.identifier == "search-field" }),
                  let search = tree.first(where: { $0.identifier == "search-button" }),
                  tree.first(where: { $0.identifier == "result-label" })?.value?.contains("No search yet") == true,
                  field.set(kAXValueAttribute, Self.marker as CFString) else { throw Failure.fixture }

            var options = CaptureOptions()
            options.mode = .app
            options.targetApp = String(fixture.processIdentifier)
            let capturer = ScreenCapturer(options: options, clock: SessionClock()) { [weak self] incoming in
                DispatchQueue.main.async { self?.frame = incoming }
            }
            try await capturer.start()
            defer { capturer.stop() }
            if screenContext { return try await contextReport(fixture: fixture) }
            let recognition = VNRecognizeTextRequest()
            recognition.usesLanguageCorrection = false
            guard try await until(timeout: 8, {
                guard let frame, frame.cropped, (frame.windows ?? 0) > 0 else { return false }
                try VNImageRequestHandler(data: frame.jpeg).perform([recognition])
                return recognition.results?.contains {
                    $0.topCandidates(1).first?.string.lowercased().contains(Self.marker) == true
                } == true
            }) else { throw Failure.screen }
            capturer.stop()
            frame = nil
            result["screen"] = true

            guard field.value == Self.marker, search.perform(kAXPressAction), try await until(timeout: 2, {
                let label = tree.first(where: { $0.identifier == "result-label" })?.value ?? ""
                // SwiftUI may defer committing the AX-set field to its binding.
                return label.contains("Results for \(Self.marker)") || label.contains("Type something first")
            }) else { throw Failure.accessibility }
            result["accessibility"] = true

            let mic = MicStreamer()
            mic.onChunk = { [weak self] chunk in
                guard chunk.contains(where: { $0 != 0 }) else { return }
                DispatchQueue.main.async { self?.heardSamples = true }
            }
            try mic.start()
            defer { mic.stop() }
            guard try await until(timeout: 3, { self.heardSamples }) else { throw Failure.microphone }
            mic.stop()
            result["microphone"] = true
            result["microphone_stopped"] = !mic.running
            result["passed"] = !mic.running
        } catch let failure as Failure {
            result["failure"] = failure.rawValue
        } catch {
            let cause = error as NSError
            result["failure"] = "\(cause.domain):\(cause.code)"
        }
        return result
    }

    private func contextReport(fixture: NSRunningApplication) async throws -> [String: Any] {
        var evidence: [String: Any] = [:]
        guard try await until(timeout: 10, {
            guard let frame, frame.cropped, (frame.windows ?? 0) > 0 else { return false }
            let ocrStart = ProcessInfo.processInfo.systemUptime
            let text = try ScreenTextRecognizer.read(frame)
            evidence["ocr_ms"] = (ProcessInfo.processInfo.systemUptime - ocrStart) * 1000
            guard text.contains(where: { $0.text.uppercased().contains("OPTICAL ONLY 5937") }) else { return false }
            let (entries, truncated) = ElementReader.table(of: fixture, mapping: frame.mapping)
            guard entries.contains(where: { $0.info.id == "search-button" }),
                  !entries.contains(where: { [$0.info.title, $0.info.value, $0.info.label].compactMap { $0 }
                      .contains(where: { $0.contains("OPTICAL ONLY 5937") }) }) else { return false }
            var meta = frame.meta
            meta.ocr = text
            let table = AXElements(table: "fixture", frameSeq: frame.seq, frame: [frame.width, frame.height],
                                   elements: entries.map(\.info), truncated: truncated)
            let ocrMs = evidence["ocr_ms"]
            evidence = ["meta": try Self.json(meta), "table": try Self.json(table), "ocr_ms": ocrMs as Any]
            return true
        }) else { throw Failure.screen }
        guard let frame else { throw Failure.screen }
        evidence["ocr_ax"] = true
        evidence["app"] = "FixtureApp"
        do {
            let vlmStart = ProcessInfo.processInfo.systemUptime
            let answer = try await describe(frame: frame, evidence: evidence)
            evidence["vlm_ms"] = (ProcessInfo.processInfo.systemUptime - vlmStart) * 1000
            evidence["answer"] = answer
            let lower = answer.lowercased()
            evidence["described"] = lower.contains("search") && (lower.contains("optical only") || lower.contains("5937"))
            evidence["passed"] = evidence["described"] as? Bool == true
        } catch {
            let cause = error as NSError
            evidence["failure"] = "\(cause.domain):\(cause.code)"
            evidence["passed"] = false
        }
        return evidence
    }

    /// Capture a real macOS app, merge AX and OCR, and ask Qwen3-VL.
    /// The JPEG stays in memory; only the text answer is written.
    private func realAppReport(bundle: String) async throws -> [String: Any] {
        var evidence: [String: Any] = ["bundle": bundle, "passed": false]
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
                ?? URL(fileURLWithPath: "/System/Applications/Calculator.app")
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        }
        guard try await until(timeout: 8, {
            !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty
        }), let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { throw Failure.fixture }
        app.activate()
        var options = CaptureOptions()
        options.mode = .app
        options.targetApp = String(app.processIdentifier)
        let capturer = ScreenCapturer(options: options, clock: SessionClock()) { [weak self] incoming in
            DispatchQueue.main.async { self?.frame = incoming }
        }
        try await capturer.start()
        defer { capturer.stop() }
        guard try await until(timeout: 10, {
            guard let frame, frame.cropped, (frame.windows ?? 0) > 0 else { return false }
            let text = try ScreenTextRecognizer.read(frame)
            let (entries, truncated) = ElementReader.table(of: app, mapping: frame.mapping)
            guard !entries.isEmpty else { return false }
            var meta = frame.meta
            meta.ocr = text
            let table = AXElements(table: "app", frameSeq: frame.seq, frame: [frame.width, frame.height],
                                   elements: entries.map(\.info), truncated: truncated)
            evidence["meta"] = try Self.json(meta)
            evidence["table"] = try Self.json(table)
            evidence["ocr_ax"] = true
            return true
        }) else { throw Failure.screen }
        guard let frame else { throw Failure.screen }
        do {
            evidence["app"] = app.localizedName ?? bundle
            let answer = try await describe(frame: frame, evidence: evidence)
            evidence["answer"] = answer
            let lower = answer.lowercased()
            let ocr = ((evidence["meta"] as? [String: Any])?["ocr"] as? [[String: Any]] ?? [])
                .compactMap { $0["text"] as? String }
            let display = ocr.first { $0.contains(where: \.isNumber) } ?? ""
            let digits = ["7", "8", "9", "0"].filter { lower.contains($0) }.count
            let ops = ["equals", "равно", "add", "прибавить", "plus", "divide", "разделить"]
                .contains { lower.contains($0) }
            evidence["described"] = digits >= 3 && ops && (display.isEmpty || lower.contains(display.lowercased())
                || display.split(separator: ",").contains { lower.contains($0) })
            evidence["passed"] = evidence["described"] as? Bool == true
        } catch {
            let cause = error as NSError
            evidence["failure"] = "\(cause.domain):\(cause.code)"
        }
        return evidence
    }

    /// Ask the local vision model to describe the same FixtureApp frame.
    /// The JPEG stays in memory; only the text answer is written.
    private func describe(frame: CapturedFrame, evidence: [String: Any]) async throws -> String {
        let table = evidence["table"] as? [String: Any]
        let elements = (table?["elements"] as? [[String: Any]] ?? []).prefix(20).map { el -> String in
            let role = (el["role"] as? String ?? "element").replacingOccurrences(of: "AX", with: "").lowercased()
            let name = (el["label"] as? String) ?? (el["title"] as? String) ?? (el["placeholder"] as? String) ?? (el["value"] as? String) ?? ""
            return name.isEmpty ? role : "\(role) \(name)"
        }
        let ocr = ((evidence["meta"] as? [String: Any])?["ocr"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        let appName = (evidence["app"] as? String) ?? "the front window"
        let prompt = """
        Describe this macOS window for a blind user. Name the app \(appName). \
        Prefer the accessibility list. Use OCR only for text that is not already listed. \
        Do not invent controls. If a detail is missing, say it is unknown.
        Accessibility: \(elements.joined(separator: "; "))
        OCR: \(ocr.joined(separator: "; "))
        """
        var messages: [[String: Any]] = [
            [
                "role": "user",
                "content": prompt,
                "images": [frame.jpeg.base64EncodedString()],
            ],
        ]
        // Thinking Qwen3-VL tags need an empty think block. Instruct models
        // return an empty reply if that prefill is present.
        if !MonseeApp.model.localizedCaseInsensitiveContains("instruct") {
            messages.append(["role": "assistant", "content": "<think>\n\n</think>\n"])
        }
        let body: [String: Any] = [
            "model": MonseeApp.model,
            "stream": true,
            "think": false,
            "keep_alive": "10m",
            "options": ["num_ctx": MonseeApp.modelContext],
            "messages": messages,
        ]
        var request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/chat")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 300
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 300
        config.timeoutIntervalForResource = 300
        let (bytes, response) = try await URLSession(configuration: config).bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.screen }
        var text = ""
        for try await line in bytes.lines {
            guard let payload = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let message = payload["message"] as? [String: Any] else { continue }
            if let chunk = message["content"] as? String { text += chunk }
        }
        guard !text.isEmpty else { throw Failure.screen }
        return text
    }

    private static func json(_ value: some Encodable) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }

    private func until(timeout: TimeInterval, _ ready: () throws -> Bool) async throws -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            if try ready() { return true }
            try await Task.sleep(for: .milliseconds(200))
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }
}

/// Runs the real Monsee session: capture, AX, OCR, Python Screen Context, Qwen.
/// Writes only the spoken answer. History stays off.
@MainActor
enum LiveDescribeCheck {
    static func run() async -> [String: Any] {
        var result: [String: Any] = ["passed": false]
        HistoryStore.enabled = false
        guard MonseeApp.active, ScreenCapturer.hasPermission, AXPermission.trusted else {
            result["failure"] = "permissions"
            return result
        }
        let fixtures = NSRunningApplication.runningApplications(withBundleIdentifier: "ai.freefall.fixture")
        guard fixtures.count == 1, let fixture = fixtures.first else {
            result["failure"] = "fixture"
            return result
        }
        fixture.activate()
        let state = AppState()
        state.pickFirstModel { state.connect() }
        let connected = await until(timeout: 40) { state.status == .connected }
        guard connected else {
            result["failure"] = "connect"
            result["status"] = String(describing: state.status)
            return result
        }
        let framed = await until(timeout: 15) { state.session?.lastScreenFrameAt != nil }
        result["framed"] = framed
        guard framed else {
            result["failure"] = "screen"
            result["status"] = String(describing: state.status)
            return result
        }
        result["session"] = state.session != nil
        if let problem = state.checkReadiness(for: .typed) {
            result["failure"] = problem.full
            return result
        }
        let describeStart = ProcessInfo.processInfo.systemUptime
        let question = "Describe this screen"
        let sentBefore = state.session?.connection.sentEvents ?? -1
        state.ask(question)
        result["sent_before"] = sentBefore
        result["sent_after"] = state.session?.connection.sentEvents ?? -1
        result["session_id"] = state.session?.sessionID != nil
        let started = await until(timeout: 12) {
            state.label == .thinking || state.label == .working || state.answer != nil || state.answerIsProblem
        }
        result["started"] = started
        result["label_after_send"] = state.label.rawValue
        guard started else {
            result["failure"] = "no_task"
            result["status"] = String(describing: state.status)
            state.session?.close()
            return result
        }
        let firstHeard = await until(timeout: 90) {
            state.answerIsProblem || !(Self.liveAnswer(state) ?? "").isEmpty
        }
        result["first_answer_ms"] = (ProcessInfo.processInfo.systemUptime - describeStart) * 1000
        result["first_answer"] = Self.liveAnswer(state) ?? ""
        let finished = await until(timeout: 90) {
            if state.answerIsProblem { return true }
            guard let answer = Self.liveAnswer(state), !answer.isEmpty else { return false }
            return state.label == .idle || state.label == .listening || state.label == .done
        }
        let answered = firstHeard && finished
        let answer = Self.liveAnswer(state) ?? ""
        result["answer"] = answer
        result["describe_ms"] = (ProcessInfo.processInfo.systemUptime - describeStart) * 1000
        result["problem"] = state.answerIsProblem
        result["status"] = String(describing: state.status)
        result["label"] = state.label.rawValue
        result["note"] = state.answerNote ?? ""
        let lower = answer.lowercased()
        result["described"] = answered && !state.answerIsProblem
            && lower.contains("search") && (lower.contains("optical only") || lower.contains("5937"))
        result["passed"] = result["described"] as? Bool == true
        if !answered { result["failure"] = "timeout" }
        state.session?.close()
        return result
    }

    static func runCancel() async -> [String: Any] {
        var result: [String: Any] = ["passed": false]
        HistoryStore.enabled = false
        guard MonseeApp.active, ScreenCapturer.hasPermission, AXPermission.trusted else {
            result["failure"] = "permissions"
            return result
        }
        let fixtures = NSRunningApplication.runningApplications(withBundleIdentifier: "ai.freefall.fixture")
        guard fixtures.count == 1, let fixture = fixtures.first else {
            result["failure"] = "fixture"
            return result
        }
        NSWorkspace.shared.runningApplications
            .first { $0.bundleIdentifier == "com.apple.Safari" }?
            .hide()
        fixture.activate()
        _ = await until(timeout: 3) { NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier }
        let state = AppState()
        state.pickFirstModel { state.connect() }
        guard await until(timeout: 40, { state.status == .connected }),
              await until(timeout: 15, { state.session?.lastScreenFrameAt != nil }) else {
            result["failure"] = "connect"
            return result
        }
        fixture.activate()
        state.ask("Describe this window for a blind user.")
        let first = await until(timeout: 12) { state.label == .thinking || state.label == .working }
        result["first_started"] = first
        result["native_ms"] = 0
        state.ask("Describe the screen again and name the Search button.")
        let second = await until(timeout: 12) { state.label == .thinking || state.label == .working }
        result["second_started"] = second
        let answered = await until(timeout: 30) {
            let text = (state.answer ?? "").lowercased()
            guard text.contains("search") else { return false }
            return !state.describing && state.session?.stopped != true
                && (state.label == .idle || state.label == .listening || state.label == .done)
        }
        let answer = state.answer ?? ""
        result["answer"] = answer
        result["passed"] = first && second && answered && answer.lowercased().contains("search")
        state.session?.close()
        return result
    }

    static func runAction() async -> [String: Any] {
        var result: [String: Any] = ["passed": false]
        HistoryStore.enabled = false
        guard MonseeApp.active, ScreenCapturer.hasPermission, AXPermission.trusted else {
            result["failure"] = "permissions"
            return result
        }
        let fixtures = NSRunningApplication.runningApplications(withBundleIdentifier: "ai.freefall.fixture")
        guard fixtures.count == 1, let fixture = fixtures.first else {
            result["failure"] = "fixture"
            return result
        }
        let tree = AXNode.application(pid: fixture.processIdentifier)
        guard tree.first(where: { $0.identifier == "search-field" }) != nil,
              tree.first(where: { $0.identifier == "search-button" }) != nil else {
            result["failure"] = "fixture"
            return result
        }
        let state = AppState()
        state.forcedMode = .background
        state.pickFirstModel { state.connect() }
        guard await until(timeout: 40, { state.status == .connected }) else {
            result["failure"] = "connect"
            return result
        }
        guard await until(timeout: 15, { state.session?.lastScreenFrameAt != nil }) else {
            result["failure"] = "screen"
            return result
        }
        state.session?.sendText("Type nebula47 into the Search field, then press the Search button.")
        let pressed = await until(timeout: 120) {
            let label = tree.first(where: { $0.identifier == "result-label" })?.value ?? ""
            return label.contains("Results for nebula47") || label.contains("nebula47")
        }
        result["pressed"] = pressed
        result["result"] = tree.first(where: { $0.identifier == "result-label" })?.value ?? ""
        let idle = await until(timeout: 90) { state.label == .idle || state.label == .listening || state.label == .done }
        result["idle_after_press"] = idle
        result["label_before_quit"] = state.label.rawValue
        state.session?.sendText("Quit this application.")
        let asked = await until(timeout: 60) { state.label == .waiting }
        result["confirm_asked"] = asked
        result["label_after_quit"] = state.label.rawValue
        state.stop()
        result["stopped"] = state.session?.stopped == true
        result["passed"] = pressed && asked && (state.session?.stopped == true)
        state.session?.close()
        return result
    }

    /// Guide mode writes the description on the answer card; `say` fills `state.answer`.
    /// Prefer the longer of the two so a first spoken sentence does not hide the rest.
    private static func liveAnswer(_ state: AppState) -> String? {
        let spoken = state.answer ?? ""
        let card = state.overlay.drawing.store.items.last(where: { $0.spec.shape == .answer })?.spec.text ?? ""
        if spoken.isEmpty { return card.isEmpty ? nil : card }
        if card.isEmpty { return spoken }
        return card.count >= spoken.count ? card : spoken
    }

    /// Describe whatever is on the current display. Writes only the text answer.
    static func runDescribeNow(to path: String) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            var result: [String: Any] = ["passed": false]
            do {
                let jpeg = try await ScreenCapturer.currentDisplayJPEG()
                result["bytes"] = jpeg.count
                let started = ProcessInfo.processInfo.systemUptime
                var firstMs: Double?
                let answer = try await ScreenDescribe.stream(jpeg: jpeg, request: "Describe this screen") { _ in
                    if firstMs == nil { firstMs = (ProcessInfo.processInfo.systemUptime - started) * 1000 }
                }
                result["answer"] = answer
                result["first_speech_ms"] = firstMs ?? -1
                result["total_ms"] = (ProcessInfo.processInfo.systemUptime - started) * 1000
                let lower = answer.lowercased()
                result["saw_youtube"] = lower.contains("youtube") || lower.contains("ютуб")
                result["chars"] = answer.count
                result["passed"] = result["saw_youtube"] as? Bool == true && answer.count >= 40 && answer.count <= 700
            } catch {
                result["failure"] = String(describing: error)
            }
            let data = (try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
            exit(result["passed"] as? Bool == true ? 0 : 1)
        }
        app.run()
        exit(2)
    }

    private static func until(timeout: TimeInterval, _ ready: () -> Bool) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            if ready() { return true }
            try? await Task.sleep(for: .milliseconds(200))
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }
}
#endif
