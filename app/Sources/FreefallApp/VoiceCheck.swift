#if DEBUG
import AVFoundation
import AppKit
import CoreAudio
import Foundation
import FreefallClient
import FreefallCore
import Speech

/// Debug check for local speech: synthesize a phrase, transcribe it on this
/// Mac, and stop the system voice. Audio stays in memory.
@MainActor
enum VoiceCheck {
    static func run(to path: String) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            let result = await check()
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

    private static func check() async -> [String: Any] {
        var result: [String: Any] = ["passed": false]
        let speech: SpeechEngine = PiperSpeech.available ? PiperSpeech() : SystemSpeech()
        speech.speak("Monsee voice check is speaking a long sentence so stop can interrupt it immediately.")
        try? await Task.sleep(for: .milliseconds(PiperSpeech.available ? 1_500 : 250))
        let speaking = speech.isSpeaking
        speech.stop()
        try? await Task.sleep(for: .milliseconds(150))
        result["tts_started"] = speaking
        result["tts_engine"] = speech.name
        result["tts_stopped"] = !speech.isSpeaking
        let apple = AppleOnDeviceSpeech()
        result["apple_en_supported"] = apple.supportsOnDevice(Locale(identifier: "en-US"))
        result["apple_ru_supported"] = apple.supportsOnDevice(Locale(identifier: "ru-RU"))
        let authorized = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await apple.authorize() }
            group.addTask {
                try? await Task.sleep(for: .seconds(8))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        result["apple_authorized"] = authorized
        do {
            let english = try await roundTrip(text: "What is on the screen?", locale: Locale(identifier: "en-US"), apple: apple, authorized: authorized)
            let russian = try await roundTrip(text: "Что сейчас на экране?", locale: Locale(identifier: "ru-RU"), apple: apple, authorized: authorized)
            result["english"] = english
            result["russian"] = russian
            let enOK = heard(english, needles: ["screen", "what"])
            let ruOK = heard(russian, needles: ["экран", "сейчас", "что"])
            let mic = await hearSpoken("What is on the screen?", apple: apple, authorized: authorized)
            result["microphone"] = mic
            let micOK = heard(mic, needles: ["screen", "what"])
            result["passed"] = speaking && !speech.isSpeaking && enOK && ruOK && micOK
        } catch {
            result["failure"] = String(describing: error)
        }
        return result
    }

    private static func roundTrip(text: String, locale: Locale, apple: AppleOnDeviceSpeech, authorized: Bool) async throws -> [String: Any] {
        let pcm = try await synthesize(text, locale: locale)
        var row: [String: Any] = ["prompt": text, "bytes": pcm.count]
        if authorized, apple.supportsOnDevice(locale) {
            row["apple"] = try await apple.transcribe(pcm, locale: locale)
        }
        return row
    }

    private static func heard(_ row: [String: Any], needles: [String]) -> Bool {
        let text = ((row["apple"] as? String) ?? "").lowercased()
        return needles.contains { text.contains($0) }
    }

    /// Play a phrase and transcribe what the microphone hears.
    private static func hearSpoken(_ text: String, apple: AppleOnDeviceSpeech, authorized: Bool) async -> [String: Any] {
        var row: [String: Any] = ["prompt": text]
        guard authorized else { return row }
        let mic = MicStreamer()
        var pcm = Data()
        mic.onChunk = { chunk in pcm.append(chunk) }
        let restore = AudioRoute.routeThroughBlackHole()
        row["route"] = restore == nil ? "default" : "blackhole"
        if let id = restore?.blackHole { mic.deviceID = id }
        do {
            try mic.start()
            let speech: SpeechEngine = PiperSpeech.available ? PiperSpeech() : SystemSpeech()
            speech.speak(text)
            try? await Task.sleep(for: .seconds(4))
            speech.stop()
            mic.stop()
            restore?.restore()
            row["bytes"] = pcm.count
            if !pcm.isEmpty {
                row["apple"] = try await apple.transcribe(pcm, locale: Locale(identifier: "en-US"))
            }
        } catch {
            mic.stop()
            restore?.restore()
            row["failure"] = String(describing: error)
        }
        return row
    }

    static func synthesize(_ text: String, locale: Locale) async throws -> Data {
        if PiperSpeech.available {
            return try await Task.detached {
                let wav = FileManager.default.temporaryDirectory.appendingPathComponent("monsee-voice-check-\(UUID().uuidString).wav")
                defer { try? FileManager.default.removeItem(at: wav) }
                try PiperSpeech().synthesize(text, to: wav)
                let file = try AVAudioFile(forReading: wav)
                let format = file.processingFormat
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
                    throw NSError(domain: "VoiceCheck", code: 1)
                }
                try file.read(into: buffer)
                return pcm16_24k(buffer)
            }.value
        }
        let utter = AVSpeechUtterance(string: text)
        utter.voice = AVSpeechSynthesisVoice(language: locale.identifier)
            ?? AVSpeechSynthesisVoice(language: String(locale.identifier.prefix(2)))
        let synth = AVSpeechSynthesizer()
        return try await withCheckedThrowingContinuation { continuation in
            var pcm = Data()
            var finished = false
            synth.write(utter) { buffer in
                guard let pcmBuffer = buffer as? AVAudioPCMBuffer else { return }
                if pcmBuffer.frameLength == 0 {
                    if !finished {
                        finished = true
                        continuation.resume(returning: pcm)
                    }
                    return
                }
                pcm.append(Self.pcm16_24k(pcmBuffer))
            }
        }
    }

    /// AppleOnDeviceSpeech expects 24 kHz mono PCM16, same as push to talk.
    nonisolated private static func pcm16_24k(_ buffer: AVAudioPCMBuffer) -> Data {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return Data() }
        let srcRate = buffer.format.sampleRate
        let ratio = 24_000 / srcRate
        let outFrames = max(1, Int(Double(frames) * ratio))
        var samples = [Int16](repeating: 0, count: outFrames)
        if let f = buffer.floatChannelData?[0] {
            for i in 0..<outFrames {
                let src = min(frames - 1, Int(Double(i) / ratio))
                samples[i] = Int16(max(-1, min(1, f[src])) * 32767)
            }
        } else if let i16 = buffer.int16ChannelData?[0] {
            for i in 0..<outFrames {
                let src = min(frames - 1, Int(Double(i) / ratio))
                samples[i] = i16[src]
            }
        }
        return samples.withUnsafeBytes { Data($0) }
    }
}

/// Temporary loopback for the debug check. Restores the user's devices after.
private struct AudioRoute {
    var blackHole: UInt32
    var previousOut: UInt32
    var previousIn: UInt32

    static func routeThroughBlackHole() -> AudioRoute? {
        guard let blackHole = device(named: "BlackHole 2ch") else { return nil }
        let previousOut = defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        let previousIn = defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
        setDefault(kAudioHardwarePropertyDefaultOutputDevice, blackHole)
        setDefault(kAudioHardwarePropertyDefaultInputDevice, blackHole)
        return AudioRoute(blackHole: blackHole, previousOut: previousOut, previousIn: previousIn)
    }

    func restore() {
        Self.setDefault(kAudioHardwarePropertyDefaultOutputDevice, previousOut)
        Self.setDefault(kAudioHardwarePropertyDefaultInputDevice, previousIn)
    }

    private static func device(named want: String) -> UInt32? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
        return ids.first { name($0) == want }
    }

    private static func name(_ id: AudioDeviceID) -> String {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var cf: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &cf)
        return cf?.takeUnretainedValue() as String? ?? ""
    }

    private static func defaultDevice(_ selector: AudioObjectPropertySelector) -> UInt32 {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    private static func setDefault(_ selector: AudioObjectPropertySelector, _ id: UInt32) {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value = id
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &value)
    }
}
#endif
