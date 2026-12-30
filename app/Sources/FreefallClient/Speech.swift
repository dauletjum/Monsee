import AVFoundation
import Darwin
import Foundation
import FreefallCore

/// Spoken replies: every `say` line is spoken as it arrives.
///
/// The default engine is the on-device voice (AVSpeechSynthesizer): no key,
/// no network. Monsee uses the local Piper voices when they are installed:
/// Irina for Russian, Amy for English. The optional cloud voice uses the
/// OpenAI key the app already keeps for the brain, streams PCM and starts
/// playing on the first chunk. It is off by default and falls back to the
/// on-device voice without a key. `stop()` silences either engine at once
/// (talk shortcut, Esc).
public protocol SpeechEngine: AnyObject {
    var name: String { get }
    var isSpeaking: Bool { get }
    /// Queue one line; lines play in order.
    func speak(_ text: String)
    /// Stop now and drop everything queued.
    func stop()
}

/// What the user picked in Settings > Voice.
public struct SpeechSettings: Equatable, Sendable {
    public enum Engine: String, CaseIterable, Sendable {
        case system  // on-device, default
        case piper   // local neural voices, Monsee default when installed
        case openai  // cloud, optional
    }

    /// Spoken replies are opt-in: off unless the user turned them on.
    public var enabled = false
    public var engine: Engine = .system
    /// On-device: an AVSpeechSynthesisVoice identifier (nil = the system
    /// voice for the user's language). Cloud: an OpenAI voice name.
    public var voice: String?
    /// 0...1, 0.5 is normal speed.
    public var rate: Double = 0.5
    /// 0...1. Applied to the spoken reply.
    public var volume: Double = 1

    public init(enabled: Bool = false, engine: Engine = .system, voice: String? = nil, rate: Double = 0.5, volume: Double = 1) {
        self.enabled = enabled
        self.engine = engine
        self.voice = voice
        self.rate = rate
        self.volume = volume
    }

    public static let cloudVoices = ["alloy", "ash", "coral", "echo", "fable", "nova", "onyx", "sage", "shimmer"]
}

public enum Speech {
    /// The engine for these settings, or nil when voice is off. The cloud
    /// voice needs an OpenAI key; without one the on-device voice speaks.
    public static func make(_ s: SpeechSettings, openAIKey: () -> String?) -> SpeechEngine? {
        guard s.enabled else { return nil }
        let fallback = SystemSpeech(voice: s.engine == .system ? s.voice : nil, rate: s.rate, volume: s.volume)
        let local: SpeechEngine
        if (s.engine == .piper || (MonseeApp.active && s.engine == .system)) && PiperSpeech.available {
            local = PiperSpeech(rate: s.rate, volume: s.volume, fallback: fallback)
        } else {
            local = fallback
        }
        if s.engine == .openai, let key = openAIKey()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            let voice = s.voice.flatMap { SpeechSettings.cloudVoices.contains($0) ? $0 : nil } ?? "alloy"
            return OpenAISpeech(key: key, voice: voice, rate: s.rate, fallback: local)
        }
        return local
    }
}

// MARK: - On-device

public final class SystemSpeech: SpeechEngine {
    public let name = "system"
    let synth = AVSpeechSynthesizer()
    public var isSpeaking: Bool { synth.isSpeaking }
    let voice: AVSpeechSynthesisVoice?
    let rate: Float
    let volume: Float

    public init(voice: String? = nil, rate: Double = 0.5, volume: Double = 1) {
        self.voice = voice.flatMap { AVSpeechSynthesisVoice(identifier: $0) }
        // AVSpeechUtterance's own scale: 0...1, default 0.5.
        let lo = Double(AVSpeechUtteranceMinimumSpeechRate), hi = Double(AVSpeechUtteranceMaximumSpeechRate)
        self.rate = Float(lo + (hi - lo) * min(1, max(0, rate)))
        self.volume = Float(min(1, max(0, volume)))
    }

    /// The utterance `speak` plays for a line; nil for a blank one.
    public func utterance(_ text: String) -> AVSpeechUtterance? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let u = AVSpeechUtterance(string: t)
        u.voice = voice ?? Self.voice(for: t)
        u.rate = rate
        u.volume = volume
        return u
    }

    /// Russian letters need a Russian voice. The Mac's default English voice
    /// spells them as noise.
    public static func hasCyrillic(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
    }

    public static func voice(for text: String) -> AVSpeechSynthesisVoice? {
        if hasCyrillic(text) {
            return AVSpeechSynthesisVoice(language: "ru-RU")
                ?? AVSpeechSynthesisVoice.speechVoices().first { $0.language.hasPrefix("ru") }
        }
        return AVSpeechSynthesisVoice(language: "en-US")
            ?? AVSpeechSynthesisVoice(language: Locale.current.identifier)
    }

    public func speak(_ text: String) {
        guard let u = utterance(text) else { return }
        synth.speak(u)  // queued after anything still speaking
    }

    public func stop() { synth.stopSpeaking(at: .immediate) }

    /// Installed voices for the Settings picker: (identifier, "Name (language)").
    public static var voices: [(id: String, name: String)] {
        AVSpeechSynthesisVoice.speechVoices()
            .sorted { ($0.language, $0.name) < ($1.language, $1.name) }
            .map { ($0.identifier, "\($0.name) (\($0.language))") }
    }
}

// MARK: - Local neural voices (Piper)

/// Irina speaks Russian. Amy speaks English. Both stay on this Mac.
public final class PiperSpeech: NSObject, SpeechEngine, AVAudioPlayerDelegate {
    public let name = "piper"
    public var isSpeaking: Bool {
        lock.lock(); defer { lock.unlock() }
        return worker != nil || playback != nil || player?.isPlaying == true || fallback.isSpeaking
    }
    let rate: Double
    let volume: Float
    let fallback: SpeechEngine
    private let lock = NSLock()
    private let workerIO = NSLock()
    private var playback: Task<Void, Never>?
    private var queue: [String] = []
    private var worker: Task<Void, Never>?
    private var generation = 0
    private var process: Process?
    private var stdin: FileHandle?
    private var stdout: FileHandle?
    private var player: AVAudioPlayer?
    private var playDone: CheckedContinuation<Void, Never>?
    #if DEBUG
    private var playbackStarts = 0

    /// Local player state, separate from queued or synthesizing speech.
    public var playbackProbe: (starts: Int, playing: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (playbackStarts, player?.isPlaying == true)
    }
    #endif


    public static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Monsee/tts", isDirectory: true)
    }

    public static var available: Bool {
        let root = support
        let names = ["ru_RU-irina-medium.onnx", "en_US-amy-medium.onnx"]
        return names.allSatisfy {
            FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path)
                && FileManager.default.fileExists(atPath: root.appendingPathComponent($0 + ".json").path)
        }
    }

    public init(rate: Double = 0.5, volume: Double = 1, fallback: SpeechEngine = SystemSpeech()) {
        self.rate = rate
        self.volume = Float(min(1, max(0, volume)))
        self.fallback = fallback
        super.init()
    }

    deinit { stopWorker() }

    public func speak(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        lock.lock()
        queue.append(contentsOf: Self.phrases(t))
        let start = worker == nil
        let gen = generation
        if start { worker = Task { [weak self] in await self?.drain(gen) } }
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        generation += 1
        queue.removeAll()
        worker?.cancel()
        worker = nil
        playback?.cancel()
        playback = nil
        let playing = player
        player = nil
        let done = playDone
        playDone = nil
        lock.unlock()
        playing?.stop()
        if let done { done.resume() }
        fallback.stop()
    }

    public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        finishPlay(player)
    }

    public func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        finishPlay(player)
    }

    /// Write one line to a WAV. Used by the debug voice check.
    public func synthesize(_ text: String, to url: URL) throws {
        // Stop can replace the playback task while a synthesis request is
        // still running. Only one caller can own the worker's stdin/stdout.
        workerIO.lock()
        defer { workerIO.unlock() }
        try Task.checkCancellation()
        do {
            try ensureWorker()
            try request(text: text, out: url)
        } catch {
            stopWorker()
            throw error
        }
    }

    static func phrases(_ text: String) -> [String] {
        var result = [String]()
        var phrase = ""
        for word in text.split(whereSeparator: \.isWhitespace) {
            if !phrase.isEmpty && (phrase.count + word.count > 220 ||
                (phrase.count >= 40 && phrase.last.map { ".!?…".contains($0) } == true)) {
                result.append(phrase)
                phrase = ""
            }
            phrase += (phrase.isEmpty ? "" : " ") + word
        }
        if !phrase.isEmpty { result.append(phrase) }
        return result
    }

    private func render(_ text: String, generation gen: Int) throws -> Data {
        workerIO.lock()
        defer { workerIO.unlock() }
        guard current(gen) else { throw CancellationError() }
        do {
            try ensureWorker()
            guard let input = stdin, let output = stdout else { throw PiperError.missing }
            let request: [String: Any] = ["text": text, "rate": rate, "audio": true]
            var line = try JSONSerialization.data(withJSONObject: request)
            line.append(0x0A)
            try input.write(contentsOf: line)
            guard let header = Self.readLine(output, timeout: 8), header.hasPrefix("WAV "),
                  let size = Int(header.dropFirst(4)), (44...16_777_216).contains(size) else {
                throw PiperError.worker("invalid audio header")
            }
            var data = Data(capacity: size)
            while data.count < size {
                var fd = pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0)
                guard poll(&fd, 1, 2000) > 0,
                      let chunk = try output.read(upToCount: min(65536, size - data.count)), !chunk.isEmpty
                else { throw PiperError.worker("incomplete audio") }
                data.append(chunk)
            }
            return data
        } catch {
            stopWorker()
            throw error
        }
    }

    /// A single producer may synthesize one sentence ahead. Even when the
    /// queue runs dry between streamed sentences, playback stays ordered.
    private func drain(_ gen: Int) async {
        while let text = next(gen) {
            let data = try? render(text, generation: gen)
            guard current(gen) else { return }
            let previous = lock.withLock { playback }
            await previous?.value
            guard current(gen) else { return }
            lock.withLock {
                guard generation == gen else { return }
                playback = Task { @MainActor [weak self] in
                    guard let self, self.current(gen) else { return }
                    if let data {
                        await self.play(data, gen: gen)
                    } else {
                        self.fallback.speak(text)
                        while self.current(gen) && self.fallback.isSpeaking {
                            try? await Task.sleep(for: .milliseconds(30))
                        }
                    }
                    self.lock.withLock {
                        if self.generation == gen { self.playback = nil }
                    }
                }
            }
        }
    }

    private func next(_ gen: Int) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard gen == generation, !queue.isEmpty else {
            if gen == generation { worker = nil }
            return nil
        }
        return queue.removeFirst()
    }

    private func current(_ gen: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return gen == generation && !Task.isCancelled
    }

    @MainActor private func play(_ data: Data, gen: Int) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            do {
                let audio = try AVAudioPlayer(data: data)
                audio.delegate = self
                lock.lock()
                guard gen == generation else {
                    lock.unlock()
                    done.resume()
                    return
                }
                audio.volume = volume
                player = audio
                playDone = done
                // Start while the generation is still pinned. Stop can
                // then silence this player, or prevent it from starting at all.
                let started = audio.play()
                #if DEBUG
                if started { playbackStarts += 1 }
                #endif
                lock.unlock()
                if !started { finishPlay(audio) }
            } catch {
                done.resume()
            }
        }
    }

    private func finishPlay(_ finished: AVAudioPlayer) {
        lock.lock()
        guard player === finished else { lock.unlock(); return }
        player = nil
        let done = playDone
        playDone = nil
        lock.unlock()
        if let done { done.resume() }
    }

    private func ensureWorker() throws {
        lock.lock()
        let running = process?.isRunning == true
        lock.unlock()
        if running { return }
        guard Self.available else { throw PiperError.missing }
        let cmd = try BrainLaunch.pythonCommand(
            ["-m", "monsee.audio.piper_tts", "--serve"],
            install: BrainProcess.readInstall(),
            bundlePath: Bundle.main.bundlePath,
            uvCandidates: BrainProcess.uvCandidates,
            exists: { FileManager.default.fileExists(atPath: $0) })
        let task = Process()
        task.executableURL = URL(fileURLWithPath: cmd.executable)
        task.arguments = cmd.arguments
        let inPipe = Pipe(), outPipe = Pipe()
        // A disappearing child is a recoverable bad pipe, not SIGPIPE in Monsee.
        _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        task.standardInput = inPipe
        task.standardOutput = outPipe
        task.standardError = FileHandle.nullDevice
        try task.run()
        let ready = Self.readLine(outPipe.fileHandleForReading, timeout: 5)
        guard ready == "READY" else {
            task.terminate()
            throw PiperError.worker(ready ?? "no ready")
        }
        lock.lock()
        process = task
        stdin = inPipe.fileHandleForWriting
        stdout = outPipe.fileHandleForReading
        lock.unlock()
    }

    private func request(text: String, out: URL) throws {
        lock.lock()
        let input = stdin
        let output = stdout
        lock.unlock()
        guard let input, let output else { throw PiperError.worker("stopped") }
        let body: [String: Any] = ["text": text, "out": out.path, "rate": rate]
        var data = try JSONSerialization.data(withJSONObject: body)
        data.append(0x0A)
        try input.write(contentsOf: data)
        let reply = Self.readLine(output, timeout: 8) ?? ""
        guard reply == "OK" else { throw PiperError.worker(reply) }
    }

    private func stopWorker() {
        lock.lock()
        let task = process
        process = nil
        stdin = nil
        stdout = nil
        lock.unlock()
        if task?.isRunning == true { task?.terminate() }
    }

    private static func readLine(_ handle: FileHandle, timeout: TimeInterval) -> String? {
        var data = Data()
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while data.count < 4096 {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return nil }
            var fd = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&fd, 1, Int32((remaining * 1000).rounded(.up))) > 0,
                  let chunk = try? handle.read(upToCount: 1), !chunk.isEmpty else { return nil }
            if chunk[0] == 0x0A { return String(data: data, encoding: .utf8) }
            data.append(chunk)
        }
        return nil
    }

    enum PiperError: Error { case missing, worker(String) }
}

// MARK: - Cloud (OpenAI), streamed

/// Where streamed PCM16 24 kHz mono audio goes. `VoicePlayer` plays it.
public protocol PCMSink: AnyObject {
    func play(_ pcm: Data)
    func flush()
}

extension VoicePlayer: PCMSink {}

public final class OpenAISpeech: SpeechEngine {
    public let name = "openai"
    public var isSpeaking: Bool {
        lock.lock(); defer { lock.unlock() }
        return worker != nil
    }
    public static let endpoint = URL(string: "https://api.openai.com/v1/audio/speech")!
    public static let model = "gpt-4o-mini-tts"
    /// 100 ms of PCM16 at 24 kHz: the first chunk played, and each after it.
    static let chunkBytes = 4_800

    /// Bytes of the response body as they arrive; throws on a non-2xx status.
    public typealias Fetch = (URLRequest) -> AsyncThrowingStream<Data, Error>

    let key: String
    let voice: String
    let speed: Double
    let sink: PCMSink
    let fetch: Fetch
    let fallback: SpeechEngine?
    /// Plain-words errors (never the key), for the client log.
    public var onError: ((String) -> Void)?

    private let lock = NSLock()
    private var queue: [String] = []
    private var worker: Task<Void, Never>?
    private var generation = 0

    public init(key: String, voice: String = "alloy", rate: Double = 0.5, sink: PCMSink = VoicePlayer(),
                fallback: SpeechEngine? = nil, fetch: @escaping Fetch = OpenAISpeech.urlSessionFetch) {
        self.key = key
        self.voice = voice
        // 0.5 -> 1x; 0 -> 0.5x; 1 -> 2x (the API takes 0.25...4).
        self.speed = pow(2, (min(1, max(0, rate)) - 0.5) * 2)
        self.sink = sink
        self.fallback = fallback
        self.fetch = fetch
    }

    public func request(for text: String) -> URLRequest {
        var r = URLRequest(url: Self.endpoint)
        r.httpMethod = "POST"
        r.timeoutInterval = 20
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["model": Self.model, "input": text, "voice": voice, "response_format": "pcm",
                                   "speed": (speed * 100).rounded() / 100]
        r.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return r
    }

    public func speak(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        lock.lock()
        queue.append(String(t.prefix(4_000)))
        let start = worker == nil
        let gen = generation
        if start { worker = Task { [weak self] in await self?.drain(gen) } }
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        generation += 1
        queue.removeAll()
        worker?.cancel()
        worker = nil
        lock.unlock()
        sink.flush()
        fallback?.stop()
    }

    func next(_ gen: Int) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard gen == generation, !queue.isEmpty else {
            if gen == generation { worker = nil }
            return nil
        }
        return queue.removeFirst()
    }

    func current(_ gen: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return gen == generation && !Task.isCancelled
    }

    /// One line at a time; each line's audio is scheduled while it streams,
    /// so the player starts on the first chunk and lines stay in order.
    func drain(_ gen: Int) async {
        while let text = next(gen) {
            var pending = Data()
            var played = false
            do {
                for try await bytes in fetch(request(for: text)) {
                    guard current(gen) else { return }
                    pending.append(bytes)
                    while pending.count >= Self.chunkBytes {
                        sink.play(pending.prefix(Self.chunkBytes))
                        pending.removeFirst(Self.chunkBytes)
                        played = true
                    }
                }
                guard current(gen) else { return }
                let even = pending.count - pending.count % 2
                if even > 0 { sink.play(pending.prefix(even)); played = true }
            } catch {
                guard current(gen) else { return }
                onError?("cloud voice failed: \(Self.describe(error)); using the on-device voice")
                if !played { fallback?.speak(text) }
            }
        }
    }

    public enum FetchError: Error, Equatable { case status(Int) }

    static func describe(_ error: Error) -> String {
        if case FetchError.status(let code) = error { return "HTTP \(code)" }
        return (error as? URLError).map { "network error \($0.code.rawValue)" } ?? "error"
    }

    /// URLSession streaming: yields the body in pieces as they arrive.
    public static func urlSessionFetch(_ request: URLRequest) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        throw FetchError.status(http.statusCode)
                    }
                    var buf = Data()
                    buf.reserveCapacity(chunkBytes)
                    for try await b in bytes {
                        buf.append(b)
                        if buf.count >= chunkBytes {
                            continuation.yield(buf)
                            buf = Data()
                            buf.reserveCapacity(chunkBytes)
                        }
                    }
                    if !buf.isEmpty { continuation.yield(buf) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
