import Foundation

/// Spoken jobs the small model kept failing: open the browser, open a link,
/// search the web. The words come from the user's request, not from the screen.
enum SpokenTask {
    enum Browser: Equatable {
        case openBrowser
        case openURL(String)
        case search(String)
    }

    enum Direct: Equatable {
        case scrollDown
        case scrollUp
        case back
        case downloads
        case closeWindow
        case repeatAnswer
        case translate
        case moveToDocuments
        case whatChanged
    }

    /// Drop the wake word and politeness. A short command must be the whole request.
    static func bare(_ text: String) -> String {
        let drop: Set<String> = ["слушай", "пожалуйста", "монси", "монсик", "monsee", "please", "hey"]
        return text.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { !drop.contains($0) }
            .joined(separator: " ")
    }

    /// Short commands that should not wait for the model.
    /// A longer sentence that only contains one of these words is left alone.
    static func direct(_ text: String) -> Direct? {
        let t = bare(text)
        let exact: [(String, Direct)] = [
            ("повтори", .repeatAnswer), ("повтори ответ", .repeatAnswer), ("repeat", .repeatAnswer),
            ("repeat that", .repeatAnswer), ("еще раз", .repeatAnswer), ("ещё раз", .repeatAnswer),
            ("прокрути вниз", .scrollDown), ("прокрутить вниз", .scrollDown), ("scroll down", .scrollDown),
            ("прокрути вверх", .scrollUp), ("прокрутить вверх", .scrollUp), ("scroll up", .scrollUp),
            ("назад", .back), ("вернись назад", .back), ("go back", .back),
            ("открой загрузки", .downloads), ("открой папку загрузок", .downloads),
            ("открой папку загрузки", .downloads), ("open downloads", .downloads),
            ("закрой окно", .closeWindow), ("close window", .closeWindow), ("close the window", .closeWindow),
            ("переведи", .translate), ("переведи выделенный текст", .translate),
            ("переведи текст", .translate), ("translate", .translate), ("translate the selected text", .translate),
            ("перемести файл в документы", .moveToDocuments), ("перемести в документы", .moveToDocuments),
            ("move the file to documents", .moveToDocuments),
            ("что изменилось", .whatChanged), ("что изменилось на экране", .whatChanged),
            ("what changed", .whatChanged),
        ]
        return exact.first { $0.0 == t }?.1
    }

    static func confirms(_ text: String) -> Bool {
        ["да", "yes", "подтверждаю", "перемести"].contains(bare(text))
    }

    static func refuses(_ text: String) -> Bool {
        ["нет", "no", "отмена", "не надо"].contains(bare(text))
    }

    /// An app the request asks to open or use. A passing mention is not enough.
    static func appToOpen(_ text: String) -> String? {
        let t = text.lowercased()
        guard t.contains("дискорд") || t.contains("discord") else { return nil }
        let asks = ["открой", "открыть", "найди", "нажми", "open", "find", "click", "личн", "direct message"]
        return asks.contains { t.contains($0) } ? "Discord" : nil
    }

    /// True when the request only asks to open the app, with no label to click.
    static func opensAppOnly(_ text: String) -> Bool {
        guard appToOpen(text) != nil else { return false }
        let stop: Set<String> = [
            "слушай", "открой", "открыть", "дискорд", "дискорде", "discord", "пожалуйста",
            "open", "please", "the",
        ]
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { $0.count >= 4 && !stop.contains($0) }
        return words.isEmpty
    }

    static func browser(_ text: String) -> Browser? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = raw.lowercased()
        if let url = firstURL(in: raw) { return .openURL(url) }
        if let query = searchQuery(in: t) { return .search(query) }
        let wantsBrowser = ["браузер", "safari", "сафари", "browser"].contains { t.contains($0) }
        let wantsOpen = ["открой", "открыть", "open"].contains { t.contains($0) }
        let secondStep = ["найди", "нажми", "загугли", "ссылк", "search", "click", "find", " и "]
        if wantsBrowser && wantsOpen && !secondStep.contains(where: { t.contains($0) }) { return .openBrowser }
        return nil
    }

    static func firstURL(in text: String) -> String? {
        let pattern = #"https?://[^\s]+"#
        guard let match = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let url = String(text[match]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:)"))
        if url.lowercased().hasPrefix("http://") || url.lowercased().hasPrefix("https://") { return url }
        return nil
    }

    static func searchQuery(in text: String) -> String? {
        let markers = ["загугли", "загуглить", "google", "найди в интернете", "найди информацию", "find information", "search for"]
        guard let marker = markers.first(where: { text.contains($0) }) else { return nil }
        guard let range = text.range(of: marker) else { return nil }
        var query = String(text[range.upperBound...])
        for junk in ["что-нибудь", "что нибудь", "про ", "about ", "пожалуйста"] {
            query = query.replacingOccurrences(of: junk, with: " ")
        }
        query = query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return query.count >= 2 ? query : nil
    }

    static func searchURL(_ query: String) -> String? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=")
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return "https://www.google.com/search?q=\(encoded)"
    }

    /// What to say when a task stops. The English brain note is not enough for a blind user.
    static func failure(note: String, steps: [String], russian: Bool) -> String {
        let did = steps.filter { !$0.isEmpty }.suffix(4).joined(separator: ", ")
        if russian {
            let why: String
            if note.localizedCaseInsensitiveContains("denied") || note.localizedCaseInsensitiveContains("failed") {
                why = "команда не выполнилась"
            } else if note.localizedCaseInsensitiveContains("repeat") {
                why = "одни и те же действия повторялись без результата"
            } else if note.isEmpty {
                why = "задача остановилась до конца"
            } else {
                why = note
            }
            if did.isEmpty { return "Не получилось. \(why)." }
            return "Не получилось: \(why). Я успел: \(did)."
        }
        if did.isEmpty { return "I could not finish. \(note)" }
        return "I could not finish: \(note). I already did: \(did)."
    }

    static func success(steps: [String], summary: String, russian: Bool) -> String {
        let did = steps.filter { !$0.isEmpty }.suffix(4).joined(separator: ", ")
        if russian {
            if !summary.isEmpty, !summary.hasPrefix("Task "), summary != "done" { return "Готово. \(summary)" }
            if did.isEmpty { return "Готово." }
            return "Готово. \(did)."
        }
        if !summary.isEmpty, summary != "done" { return "Done. \(summary)" }
        return did.isEmpty ? "Done." : "Done. \(did)."
    }
}
