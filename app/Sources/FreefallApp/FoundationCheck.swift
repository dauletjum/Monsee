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

    static func run(to path: String, screenContext: Bool = false) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            let result = await FoundationCheck().check(screenContext: screenContext)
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

    private func check(screenContext: Bool) async -> [String: Any] {
        var result: [String: Any] = ["passed": false]
        do {
            guard MonseeApp.active, ScreenCapturer.hasPermission, AXPermission.trusted,
                  screenContext || MicStreamer.permission == .authorized else { throw Failure.permissions }
            let fixtures = NSRunningApplication.runningApplications(withBundleIdentifier: "ai.freefall.fixture")
            guard fixtures.count == 1, let fixture = fixtures.first else { throw Failure.fixture }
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
            let text = try ScreenTextRecognizer.read(frame)
            guard text.contains(where: { $0.text.uppercased().contains("OPTICAL ONLY 5937") }) else { return false }
            let (entries, truncated) = ElementReader.table(of: fixture, mapping: frame.mapping)
            guard entries.contains(where: { $0.info.id == "search-button" }),
                  !entries.contains(where: { [$0.info.title, $0.info.value, $0.info.label].compactMap { $0 }
                      .contains(where: { $0.contains("OPTICAL ONLY 5937") }) }) else { return false }
            var meta = frame.meta
            meta.ocr = text
            let table = AXElements(table: "fixture", frameSeq: frame.seq, frame: [frame.width, frame.height],
                                   elements: entries.map(\.info), truncated: truncated)
            evidence = ["passed": true, "meta": try Self.json(meta), "table": try Self.json(table)]
            return true
        }) else { throw Failure.screen }
        return evidence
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
#endif
