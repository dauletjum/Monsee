import Foundation
import FreefallClient
import FreefallCore

/// Owns work initiated by the foreground user. A cancelled task can still
/// return from a system API, so only the current ticket may publish a result.
final class MonseeSession {
    private(set) var ticket = UUID()
    private var operation: Task<Void, Never>?

    func cancel() {
        ticket = UUID()
        operation?.cancel()
        operation = nil
    }

    func start(_ work: @escaping @MainActor () async -> Void) {
        cancel()
        let id = ticket
        operation = Task { @MainActor [weak self] in
            guard self?.ticket == id, !Task.isCancelled else { return }
            await work()
            if self?.ticket == id { self?.operation = nil }
        }
    }
}

enum AdviceTopic: String {
    case navigation, scroll, files

    static func classify(_ text: String) -> Self {
        let value = text.lowercased()
        if value.contains("прокрут") || value.contains("scroll") { return .scroll }
        if value.contains("загрузк") || value.contains("download") { return .files }
        return .navigation
    }

    var russianQuestion: String {
        switch self {
        case .navigation: return "Как с VoiceOver найти скрытую боковую панель или элемент управления в приложении на Mac?"
        case .scroll: return "Как с VoiceOver перейти к списку и прокрутить его в macOS?"
        case .files: return "Как с VoiceOver найти папку Загрузки в Finder на Mac?"
        }
    }

    var question: String {
        switch self {
        case .navigation: return "How can a VoiceOver user locate a hidden sidebar or control in a Mac app?"
        case .scroll: return "How can a VoiceOver user focus and scroll a list on macOS?"
        case .files: return "How can a VoiceOver user locate Downloads in Finder on macOS?"
        }
    }
}

final class PremiumAdvice {
    private var worker: Process?

    func cancel() {
        if let worker, worker.isRunning { worker.terminate() }
        worker = nil
    }

    @MainActor func request(_ topic: AdviceTopic, russian: Bool) async -> String? {
        cancel()
        guard let python = BrainProcess.readInstall()?.python else { return nil }
        let job = Process()
        let pipe = Pipe()
        job.executableURL = URL(fileURLWithPath: python)
        job.arguments = ["-I", "-m", "freefall.monsee_advice", topic.rawValue, russian ? "ru" : "en"]
        job.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        job.environment = MonseeApp.brainEnvironment
        job.standardInput = FileHandle.nullDevice
        job.standardError = FileHandle.nullDevice
        job.standardOutput = pipe
        do { try job.run() } catch { return nil }
        worker = job
        defer { if worker === job { cancel() } }
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        while job.isRunning {
            guard !Task.isCancelled, worker === job, ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            try? await Task.sleep(for: .milliseconds(80))
        }
        guard worker === job, !Task.isCancelled, job.terminationStatus == 0 else { return nil }
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

enum MonseeRoute: Equatable {
    case action, describe, listClick, planner

    static func resolve(_ text: String, replay: Bool) -> Self {
        if replay { return .planner }
        if SpokenTask.direct(text) != nil || !SpokenTask.nextPageLabels(text).isEmpty
            || SpokenTask.sectionOnPage(text) != nil || SpokenTask.sectionWithParagraph(text) != nil || SpokenTask.needsContactName(text)
            || SpokenTask.refersToContact(text) || SpokenTask.toolbarButton(text) != nil
            || ScreenDescribe.wantsRecentEdits(text) { return .action }
        if ScreenDescribe.listClickIndex(text) != nil { return .listClick }
        if ScreenDescribe.isReadRequest(text) { return .describe }
        if SpokenTask.browser(text) != nil || SpokenTask.namedClick(text) != nil || SpokenTask.appToOpen(text) != nil {
            return .action
        }
        return .planner
    }
}

/// Exact local commands from typed input or the user's recorded speech.
enum MonseeControl: Equatable {
    case openPanel, openSettings, closeSettings, speechOn, speechOff, resume, help, forgetConversation, listPreferences
    case observationOn, observationOff

    case changePreference(Int, String?), resetMemory

    private static func preferenceNumber(_ text: Substring) -> Int? {
        let word = text.lowercased()
        let english = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
        let russian = ["один", "два", "три", "четыре", "пять", "шесть", "семь", "восемь", "девять", "десять", "одиннадцать", "двенадцать"]
        return Int(word) ?? english.firstIndex(of: word).map { $0 + 1 } ?? russian.firstIndex(of: word).map { $0 + 1 }
    }

    static func resolve(_ text: String) -> Self? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = trimmed.wholeMatch(of: #/(?i)(?:измени предпочтение|edit preference) (?:номер |number )?([\p{L}0-9]+) (?:на|to) (?:"([^"\r\n]+)"|«([^»\r\n]+)»|([^«»"\r\n]+?))[.!]?/#),
           let number = preferenceNumber(match.1), let replacement = match.2 ?? match.3 ?? match.4 {
            return .changePreference(number, String(replacement))
        }
        if let match = trimmed.wholeMatch(of: #/(?i)(?:удали предпочтение|delete preference) (?:номер |number )?([\p{L}0-9]+)[.!]?/#),
           let number = preferenceNumber(match.1) {
            return .changePreference(number, nil)
        }
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        if ["открой монси", "открой monsee", "open monsee"].contains(words) { return .openPanel }
        switch SpokenTask.bare(text) {
        case "покажи окно", "открой окно", "show window", "open window": return .openPanel
        case "открой настройки", "покажи настройки", "open settings", "show settings": return .openSettings
        case "закрой настройки", "close settings": return .closeSettings
        case "включи озвучивание", "включи голос", "turn speech on", "enable speech": return .speechOn
        case "выключи озвучивание", "выключи голос", "turn speech off", "disable speech": return .speechOff
        case "продолжи", "продолжить", "resume": return .resume
        case "включи наблюдение", "start watching", "enable observation": return .observationOn
        case "выключи наблюдение", "stop watching", "disable observation": return .observationOff
        case "забудь разговор", "забудь этот разговор", "forget this conversation", "forget the conversation":
            return .forgetConversation
        case "покажи сохранённые предпочтения", "покажи сохраненные предпочтения", "прочитай мои предпочтения",
             "list saved preferences", "read my preferences":
            return .listPreferences
        case "очисти долговременную память", "clear long term memory":
            return .resetMemory
        case "какие команды ты знаешь", "покажи команды", "команды", "show commands", "what can i say": return .help
        default: return nil
        }
    }
}

enum MonseeNotice {
    static func message(_ text: String, russian: Bool) -> String {
        let s = text.lowercased()
        guard s.contains("freefall") || s.contains("brain") else { return text }
        if s == "starting the brain" { return russian ? "Запуск Monsee…" : "Starting Monsee…" }
        if s.contains("accessibility") {
            return russian ? "Разрешите Monsee универсальный доступ в системных настройках." : "Allow Monsee in System Settings → Accessibility."
        }
        if s.contains("password") {
            return russian ? "Не могу проверить защиту поля пароля. Перейдите в другое окно." : "Cannot verify password protection. Switch windows."
        }
        if s.contains("port") || s.contains("connect") || s.contains("brain") {
            return russian ? "Нет безопасного соединения с локальным помощником. Перезапустите Monsee." : "No secure connection to the local assistant. Restart Monsee."
        }
        return text.replacingOccurrences(of: "Freefall", with: "Monsee", options: .caseInsensitive)
    }
}

/// Correlate the first event by client UUID, then pin it to one server task.
struct MonseeRequest {
    let id: UUID
    let session: String?
    let hybrid: Bool
    private(set) var run: String?
    private(set) var finished = false

    mutating func accept(_ event: TaskUpdated, session current: String?) -> Bool {
        guard !finished, current == session, event.request_id == id.uuidString.lowercased() else { return false }
        let key = TaskBook.run(session: current, task: event.task_id)
        if let run, run != key { return false }
        run = key
        finished = event.state == "done" || event.state == "stopped"
        return true
    }
}
