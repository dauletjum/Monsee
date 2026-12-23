import Foundation
import FreefallCore
import Vision

/// Reads only JPEGs already cropped and redacted by the capture path. State is
/// owned by the session queue (main); Vision runs on a separate serial queue.
public enum ScreenTextRecognizer {
    public static func read(_ frame: CapturedFrame) throws -> [ScreenText] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US", "ru-RU"]
        try VNImageRequestHandler(data: frame.jpeg).perform([request])
        let width = CGFloat(frame.width), height = CGFloat(frame.height)
        let imageBounds = CGRect(x: 0, y: 0, width: width, height: height)
        let rows = (request.results ?? []).compactMap { observation -> ScreenText? in
            guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.4 else { return nil }
            let text = String(candidate.string.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(160))
            let vision = observation.boundingBox
            let box = CGRect(x: vision.minX * width, y: (1 - vision.maxY) * height,
                             width: vision.width * width, height: vision.height * height).integral.intersection(imageBounds)
            guard !text.isEmpty, !box.isNull, !box.isEmpty else { return nil }
            return ScreenText(text: text, rect: [Int(box.minX), Int(box.minY), Int(box.width), Int(box.height)],
                              confidence: Double(candidate.confidence))
        }
        return Array(rows.sorted { ($0.rect[1], $0.rect[0]) < ($1.rect[1], $1.rect[0]) }.prefix(80))
    }
}

final class ScreenOCR {
    private let queue = DispatchQueue(label: "monsee.screen-ocr", qos: .userInitiated)
    private var last: (image: Data, text: [ScreenText])?
    private var pending: CapturedFrame?
    private var running = false
    private var generation = 0
    private let deliver: (FrameMeta) -> Void

    init(deliver: @escaping (FrameMeta) -> Void) { self.deliver = deliver }

    func metadata(for frame: CapturedFrame) -> FrameMeta {
        var meta = frame.meta
        if let last, last.image == frame.jpeg {
            meta.ocr = last.text
        } else {
            meta.ocr_pending = true
            pending = frame
            startNext()
        }
        return meta
    }

    func reset() {
        generation += 1
        last = nil
        pending = nil
    }

    private func startNext() {
        guard !running, let frame = pending else { return }
        pending = nil
        if let last, last.image == frame.jpeg {
            send(last.text, for: frame)
            return
        }
        running = true
        let requestGeneration = generation
        queue.async { [weak self] in
            let text = try? ScreenTextRecognizer.read(frame)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.running = false
                if self.generation == requestGeneration {
                    if let text { self.last = (frame.jpeg, text) }
                    self.send(text ?? [], for: frame)
                }
                self.startNext()
            }
        }
    }

    private func send(_ text: [ScreenText], for frame: CapturedFrame) {
        var meta = frame.meta
        meta.ocr = text
        deliver(meta)
    }
}
