import Foundation
import FreefallCore
import Vision

/// Reads only JPEGs already cropped and redacted by the capture path. State is
/// owned by the session queue (main); Vision runs on a separate serial queue.
public enum ScreenTextRecognizer {
    public static func read(_ frame: CapturedFrame) throws -> [ScreenText] {
        let rows = try lines(frame.jpeg, width: frame.width, height: frame.height, minimumTextHeight: 0)
        return rows.lazy.filter { $0.confidence >= 0.4 }.prefix(80).map {
            ScreenText(text: String($0.text.prefix(160)), rect: $0.rect, confidence: $0.confidence)
        }
    }

    private struct Key: Hashable {
        let image: Data
        let width: Int
        let height: Int
        let floor: Float
    }

    private static let condition = NSCondition()
    private static var generation = 0
    private static var running = Set<Key>()
    private static var cache: [Float: (Key, [ScreenText])] = [:]

    static func clear() {
        condition.lock()
        generation += 1
        cache.removeAll()
        condition.unlock()
    }

    /// Coalesce identical live and foreground reads. Keep one frame per
    /// recognition profile. Filtering and wire truncation happen afterwards.
    public static func lines(_ jpeg: Data, width: Int, height: Int, minimumTextHeight: Float) throws -> [ScreenText] {
        guard width > 0, height > 0 else { return [] }
        let key = Key(image: jpeg, width: width, height: height, floor: minimumTextHeight)
        condition.lock()
        let epoch = generation
        while running.contains(key), epoch == generation { condition.wait() }
        guard epoch == generation else { condition.unlock(); throw CancellationError() }
        if let (last, rows) = cache[minimumTextHeight], last == key {
            condition.unlock()
            return rows
        }
        running.insert(key)
        condition.unlock()
        var result: [ScreenText]?
        defer {
            condition.lock()
            running.remove(key)
            if epoch == generation, let result {
                if cache.count >= 2, cache[minimumTextHeight] == nil { cache.removeAll() }
                cache[minimumTextHeight] = (key, result)
            }
            condition.broadcast()
            condition.unlock()
        }
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["ru-RU", "en-US"]
        if minimumTextHeight > 0 { request.minimumTextHeight = minimumTextHeight }
        try VNImageRequestHandler(data: jpeg).perform([request])
        let width = CGFloat(width), height = CGFloat(height)
        let imageBounds = CGRect(x: 0, y: 0, width: width, height: height)
        let rows = (request.results ?? []).compactMap { observation -> ScreenText? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = String(candidate.string.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(180))
            let vision = observation.boundingBox
            let box = CGRect(x: vision.minX * width, y: (1 - vision.maxY) * height,
                             width: vision.width * width, height: vision.height * height).integral.intersection(imageBounds)
            guard !text.isEmpty, !box.isNull, !box.isEmpty else { return nil }
            return ScreenText(text: text, rect: [Int(box.minX), Int(box.minY), Int(box.width), Int(box.height)],
                              confidence: Double(candidate.confidence))
        }
        let sorted = rows.sorted { ($0.rect[1], $0.rect[0]) < ($1.rect[1], $1.rect[0]) }
        result = sorted
        return sorted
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
        ScreenTextRecognizer.clear()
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
