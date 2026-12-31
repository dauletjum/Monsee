import Foundation

/// Spoken jobs the small model kept failing: open the browser, open a link,
/// search the web. The words come from the user's request, not from the screen.
enum SpokenTask {
    enum BrowserApp: String {
        case safari = "com.apple.Safari"
        case firefox = "org.mozilla.firefox"
        case chrome = "com.google.Chrome"
        case edge = "com.microsoft.edgemac"
        case brave = "com.brave.Browser"

        var name: String {
            switch self {
            case .safari: return "Safari"
            case .firefox: return "Firefox"
            case .chrome: return "Google Chrome"
            case .edge: return "Microsoft Edge"
            case .brave: return "Brave Browser"
            }
        }

        static func explicitlyOpened(_ request: String) -> Self? {
            let phrase = SpokenTask.bare(request)
            let aliases: [(Self, [String])] = [
                (.safari, ["safari", "сафари"]),
                (.firefox, ["firefox", "фаерфокс", "файрфокс"]),
                (.chrome, ["chrome", "google chrome", "хром", "гугл хром"]),
                (.edge, ["edge", "microsoft edge", "эдж"]),
                (.brave, ["brave", "brave browser", "брейв"])
            ]
            return aliases.first { _, names in
                names.contains {
                    phrase == "open " + $0 || phrase == "open app " + $0
                        || phrase == "открой " + $0 || phrase == "открой приложение " + $0
                }
            }?.0
        }
    }

    enum Browser: Equatable {
        case openBrowser
        case openNamedBrowser(BrowserApp)
        case openURL(String)
        case search(String)
        case searchPrevious
    }

    enum Direct: Equatable {
        case scrollDown
        case scrollUp
        case back
        case downloads
        case folder(String)
        case closeWindow
        case repeatAnswer
        case translate
        case readSelectedMessage
        case readLatestMessage
        case moveToDocuments
        case undoFileMove
        case undoNavigation
        case undoMessageSend
        case undoTextEditInsertion
        case whatChanged
        case runningApps
        case latestPDF
        case renameSelected(String)
        case makeFolder(String)
        case readParagraphs(Int)
        case readScreenshot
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
        if let job = commands[t] { return job }
        if single(text), !text.contains(where: { "«»\"".contains($0) }) {
            let leads = ["покажи ", "зайди в ", "перейди в ", "открой ", "мне нужна ", "show me ", "go to ", "open "]
            if let prefix = leads.first(where: t.hasPrefix) {
                let target = String(t.dropFirst(prefix.count))
                switch target {
                case "загрузки", "папка загрузок", "папку загрузок", "папку загрузки", "скачанные файлы",
                     "папка со скачанными документами", "папку со скачанными файлами", "папку со скачанными документами",
                     "downloads", "downloads folder", "my downloads", "my downloads folder", "downloaded files":
                    return .downloads
                default:
                    if let folder = commands["открой " + target] ?? commands["open " + target],
                       case .folder = folder { return folder }
                }
            }
            if ["зайди туда куда сохраняются загрузки", "покажи куда скачиваются файлы"].contains(t) { return .downloads }
        }
        if let name = renameName(text) { return .renameSelected(name) }
        if let name = folderName(text) { return .makeFolder(name) }
        return nil
    }

    private static let commands = Dictionary(uniqueKeysWithValues: [
            ("повтори", .repeatAnswer), ("повтори ответ", .repeatAnswer), ("repeat", .repeatAnswer),
            ("repeat that", .repeatAnswer), ("еще раз", .repeatAnswer), ("ещё раз", .repeatAnswer),
            ("прокрути вниз", .scrollDown), ("прокрутить вниз", .scrollDown), ("scroll down", .scrollDown),
            ("прокрути вверх", .scrollUp), ("прокрутить вверх", .scrollUp), ("scroll up", .scrollUp),
            ("назад", .back), ("вернись назад", .back), ("go back", .back),
            ("открой загрузки", .downloads), ("открой папку загрузок", .downloads),
            ("открой папку загрузки", .downloads), ("open downloads", .downloads),
            ("открой документы", .folder("Documents")), ("открой папку документы", .folder("Documents")),
            ("открой папку документов", .folder("Documents")), ("open documents", .folder("Documents")),
            ("открой рабочий стол", .folder("Desktop")), ("открой стол", .folder("Desktop")),
            ("open desktop", .folder("Desktop")),
            ("открой домашнюю папку", .folder("home")), ("открой дом", .folder("home")),
            ("open home", .folder("home")), ("open home folder", .folder("home")),
            ("открой изображения", .folder("Pictures")), ("открой картинки", .folder("Pictures")),
            ("open pictures", .folder("Pictures")),
            ("открой музыку", .folder("Music")), ("open music", .folder("Music")),
            ("открой фильмы", .folder("Movies")), ("открой видео", .folder("Movies")),
            ("open movies", .folder("Movies")),
            ("открой программы", .folder("Applications")), ("открой приложения", .folder("Applications")),
            ("open applications", .folder("Applications")),
            ("закрой окно", .closeWindow), ("close window", .closeWindow), ("close the window", .closeWindow),
            ("переведи", .translate), ("переведи выделенный текст", .translate),
            ("переведи текст", .translate), ("translate", .translate), ("translate the selected text", .translate),
            ("прочитай выделенное сообщение", .readSelectedMessage), ("прочти выделенное сообщение", .readSelectedMessage),
            ("read the selected message", .readSelectedMessage), ("read selected message", .readSelectedMessage),
            ("прочитай последнее сообщение", .readLatestMessage), ("прочти последнее сообщение", .readLatestMessage),
            ("прочитай последнее видимое сообщение", .readLatestMessage),
            ("read the latest message", .readLatestMessage), ("read the last message", .readLatestMessage),
            ("перемести файл в документы", .moveToDocuments), ("перемести в документы", .moveToDocuments),
            ("move the file to documents", .moveToDocuments),
            ("отмени перемещение", .undoFileMove), ("верни файл на место", .undoFileMove),
            ("undo the file move", .undoFileMove), ("put the file back", .undoFileMove),
            ("отмени переход", .undoNavigation), ("верни предыдущую страницу", .undoNavigation),
            ("undo navigation", .undoNavigation), ("undo the navigation", .undoNavigation),
            ("отмени отправку сообщения", .undoMessageSend), ("отмени отправку последнего сообщения", .undoMessageSend),
            ("undo sending the message", .undoMessageSend), ("undo the message send", .undoMessageSend),
            ("отмени ввод в textedit", .undoTextEditInsertion), ("отмени ввод текста", .undoTextEditInsertion),
            ("undo textedit insertion", .undoTextEditInsertion), ("undo typing in textedit", .undoTextEditInsertion),
            ("что изменилось", .whatChanged), ("что изменилось на экране", .whatChanged),
            ("what changed", .whatChanged),
            ("какие приложения открыты", .runningApps), ("перечисли открытые приложения", .runningApps),
            ("what apps are open", .runningApps), ("list open apps", .runningApps),
            ("найди последний скачанный pdf", .latestPDF), ("найди самый новый pdf в загрузках", .latestPDF),
            ("find the latest downloaded pdf", .latestPDF), ("find the newest pdf in downloads", .latestPDF),
            ("прочитай первые два абзаца документа", .readParagraphs(2)),
            ("зачитай начало документа два абзаца", .readParagraphs(2)),
            ("read the first two paragraphs", .readParagraphs(2)),
            ("прочитай текст с этого скриншота", .readScreenshot), ("прочитай текст на скриншоте", .readScreenshot),
            ("read the text on this screenshot", .readScreenshot), ("read the screenshot", .readScreenshot),
    ] as [(String, Direct)])

    static func renameName(_ text: String) -> String? {
        let patterns = [
            #"(?i)^(?:переименуй|назови)\s+(?:этот\s+|выбранный\s+)?файл\s+(?:в|как)\s+(.+)$"#,
            #"(?i)^rename\s+(?:this\s+|the\s+selected\s+)?file\s+to\s+(.+)$"#,
        ]
        for pattern in patterns {
            if let name = parts(text, pattern)?.first?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return name.trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
            }
        }
        return nil
    }

    static func folderName(_ text: String) -> String? {
        let patterns = [
            #"(?i)^(?:создай|сделай)\s+папку\s+(.+)$"#,
            #"(?i)^create\s+(?:a\s+)?folder\s+(?:named\s+)?(.+)$"#,
        ]
        for pattern in patterns {
            if let name = parts(text, pattern)?.first?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return name.trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
            }
        }
        return nil
    }

    static func confirms(_ text: String) -> Bool {
        ["да", "yes", "подтверждаю", "confirm"].contains(bare(text))
    }

    static func refuses(_ text: String) -> Bool {
        ["нет", "no", "отмена", "не надо", "cancel"].contains(bare(text))
    }

    static func finalUtterance(_ text: String) -> String {
        switch bare(text) {
        case "подожди прочитай только последнее", "прочитай только последнее":
            return "прочитай последнее сообщение"
        case "wait read only the last one", "read only the last one":
            return "read the last message"
        default: return correctedOpening(text) ?? text
        }
    }

    static func isStop(_ text: String) -> Bool {
        ["stop", "стоп", "подожди", "wait", "остановись", "отмени задачу", "cancel task"].contains(bare(text))
    }

    /// Only dispatch a single literal action. A URL or an app name quoted in
    /// a question is evidence for the planner, not authorization to open it.
    static func single(_ text: String) -> Bool {
        text.range(of: #"[;\r\n]|\b(and|then|then also|after that|и|затем|потом|после этого|а также)\b"#,
                   options: [.regularExpression, .caseInsensitive]) == nil
    }

    private static func parts(_ text: String, _ pattern: String) -> [String]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) else { return nil }
        return (1..<match.numberOfRanges).map {
            Range(match.range(at: $0), in: trimmed).map { String(trimmed[$0]) } ?? ""
        }
    }

    private static let lead = #"^(?:(?:monsee|монси|hey|слушай|please|пожалуйста)[,\s]+)*"#
    private static let quoted = #"[«“"]([^«»“”"\r\n\\]+)[»”"]"#

    static func nextPageLabels(_ text: String) -> [String] {
        let requests = ["go to the next results page", "open the next results page", "next page",
                        "next search page", "show next results", "next page of results",
                        "перейди к следующей странице результатов", "перейди на следующую страницу",
                        "открой следующую страницу результатов", "следующая страница", "следующая страница результатов",
                        "следующие результаты"]
        guard requests.contains(bare(text)) else { return [] }
        return ["Next results page", "Next page", "Следующая страница результатов", "Следующая страница"]
    }

    static func sectionOnPage(_ text: String) -> String? {
        parts(text, lead + #"(?:перейди к разделу|go to section|jump to section)\s+"# + quoted + #"[.!]?$"#)?.first
    }

    static func sectionWithParagraph(_ text: String) -> String? {
        let prefix = lead + #"(?i:(?:перейди к разделу|go to section|jump to section))\s+"#
        let suffix = #"\s+(?i:(?:и прочитай (?:его )?первый абзац|and read (?:its |the )?first paragraph))[.!?]?$"#
        if let title = parts(text, prefix + quoted + suffix)?.first { return title }
        return parts(text, prefix + #"([\p{L}\p{M}\d][\p{L}\p{M}\d '’–-]{0,79}?)"# + suffix)?.first
    }

    static func needsContactName(_ text: String) -> Bool {
        ["выбери контакт", "select contact", "select a contact"].contains(bare(text))
    }

    static func refersToContact(_ text: String) -> Bool {
        ["выбери его", "выбери её", "выбери ее", "выбери этого контакта", "выбери этот контакт",
         "select him", "select her", "select them", "select that contact"].contains(bare(text))
    }

    static func namedContact(_ text: String) -> String? {
        let command = lead + #"(?:выбери\s+контакт|select\s+contact)\s+"#
        if let name = parts(text, command + quoted + #"[.!]?$"#)?.first { return name }
        guard single(text) else { return nil }
        return parts(text, command + #"([\p{L}\p{M}][\p{L}\p{M} '’-]{0,79}?)[.!]?$"#)?.first?
            .trimmingCharacters(in: .whitespaces)
    }

    static func labelKey(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }

    // Approximate labels are for questions only.
    static func nearbyLabel(_ label: String, to requested: String) -> Bool {
        let source = Array(requested)
        let target = Array(label)
        guard (4...80).contains(source.count), abs(source.count - target.count) <= 1 else { return false }
        if source.count == target.count {
            let differences = source.indices.filter { source[$0] != target[$0] }
            if differences.count == 1 { return true }
            guard differences.count == 2 else { return false }
            let (first, second) = (differences[0], differences[1])
            return first + 1 == second && source[first] == target[second] && source[second] == target[first]
        }
        let (short, long) = source.count < target.count ? (source, target) : (target, source)
        let mismatch = short.indices.first { short[$0] != long[$0] } ?? short.count
        return short[mismatch...].elementsEqual(long[(mismatch + 1)...])
    }

    /// A short spoken name may match a longer visible tab or section.
    static func similarLabel(_ label: String, to requested: String) -> Bool {
        let name = labelKey(label)
        let asked = labelKey(requested)
        guard !name.isEmpty, !asked.isEmpty else { return false }
        if name == asked || nearbyLabel(name, to: asked) { return true }
        guard asked.count >= 4 else { return false }
        if name.hasPrefix(asked) { return true }
        return name.split(separator: " ").contains { $0 == asked || $0.hasPrefix(asked) }
    }

    static func toolbarButton(_ text: String) -> (label: String, repeatRoute: Bool)? {
        let action = #"(click|repeat|нажми|повтори)\s+(?:toolbar button|кнопку панели)\s+"#
        let literal = parts(text, lead + action + quoted + #"[.!]?$"#)
        let spoken = single(text) ? parts(text, lead + action + #"([^.!?«»"“”\r\n]+?)[.!]?$"#) : nil
        guard let match = literal ?? spoken else { return nil }
        let label = match[1].trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty else { return nil }
        return (label, ["repeat", "повтори"].contains(match[0].lowercased()))
    }

    /// Exact labels only, optionally scoped to a named application.
    static func namedClick(_ text: String) -> String? {
        if let contact = namedContact(text) { return contact }
        if let match = parts(text, lead + #"(?:click|tap|нажми|нажать)\s+(?:the\s+|кнопку\s+|ссылку\s+)?"# + quoted + #"[.!]?$"#) {
            return match[0]
        }
        if let match = appAndLabel(text) { return match.label }
        if let section = namedSection(text) { return section.label }
        if let contact = parts(text, lead + #"(?:выбери|select)\s+(?:контакт\s+|contact\s+)?"# + quoted + #"[.!]?$"#)?.first {
            return contact
        }
        guard single(text), let match = parts(text, lead + #"(?:click|tap|нажми|нажать)\s+(?:the\s+|кнопку\s+|ссылку\s+)?([^.!?«»"“”]+)[.!]?$"#) else {
            return nil
        }
        let label = match[0].trimmingCharacters(in: .whitespaces)
        if label.range(of: #"^\d+\s+\d+$"#, options: .regularExpression) != nil { return nil }
        return label.isEmpty || ["here", "there", "сюда", "здесь", "туда"].contains(label.lowercased()) ? nil : label
    }

    private static func appAndLabel(_ text: String) -> (app: String, label: String)? {
        guard let match = parts(text, lead + #"(?:open|открой)\s+"# + quoted + #"\s+(?:and|и)\s+(?:click|select|нажми|выбери)\s+"# + quoted + #"[.!]?$"#),
              !match[0].contains("/") else { return nil }
        return (match[0], match[1])
    }

    static func namedSection(_ text: String) -> (app: String, label: String)? {
        if let match = parts(text, lead + #"(?:open section|открой раздел)\s+"# + quoted
                                + #"\s+(?:in|в)\s+"# + quoted + #"[.!]?$"#),
           !match[1].contains("/") {
            return (match[1], match[0])
        }
        guard single(text),
              let match = parts(text, lead + #"(?:open|открой)\s+(.+?)\s+(?:in|в)\s+([\p{L}\p{M}\d][\p{L}\p{M}\d .'+-]{0,59})[.!]?$"#),
              !match[0].contains("/"), !match[1].contains("/"),
              !["браузер", "browser", "the browser"].contains(bare(match[1])) else { return nil }
        let label = spokenName(match[0])
        let app = spokenName(match[1])
        guard !label.isEmpty, !app.isEmpty, label.count <= 80 else { return nil }
        return (app, label)
    }

    static func openSpokenName(_ text: String) -> String? {
        guard single(text) else { return nil }
        if let quoted = parts(text, lead + #"(?:open(?: app)?|launch(?: app)?|запусти(?: приложение)?|открой(?: приложение)?)\s+"# + quoted + #"[.!]?$"#)?.first,
           !quoted.contains("/") {
            return quoted
        }
        guard let name = parts(text, lead + #"(?:open(?: app)?|launch(?: app)?|запусти(?: приложение)?|открой(?: приложение)?)\s+([\p{L}\p{M}\d][\p{L}\p{M}\d .'+-]{0,59})[.!]?$"#)?.first
        else { return nil }
        let trimmed = spokenName(name)
        let blocked = ["браузер", "browser", "the browser", "ссылку", "link", "url"]
        let verbs = ["отправь", "напиши", "нажми", "прочитай", "найди", "send", "type", "click", "read", "find"]
        guard !trimmed.isEmpty, !blocked.contains(bare(trimmed)),
              !verbs.contains(where: { bare(trimmed).split(separator: " ").contains(Substring($0)) }),
              trimmed.range(of: #"^https?://"#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        return trimmed
    }

    private static func spokenName(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
    }

    /// Resolve an explicit correction of a recognized app-opening request.
    static func correctedOpening(_ text: String) -> String? {
        guard !text.contains(where: { "\"«»“”".contains($0) }),
              let separator = text.range(of: #"(?i)[\s,.!?…]+(?:нет|no|actually)(?=[\s,.!?…])[,\s.!?…]+"#,
                                             options: .regularExpression) else { return nil }
        let first = String(text[..<separator.lowerBound])
        let replacement = String(text[separator.upperBound...])
        let russian = bare(first).hasPrefix("открой ")
        let open = russian ? "открой " : "open "
        func isOpening(_ phrase: String) -> Bool {
            if appToOpen(phrase) != nil, single(phrase) { return true }
            switch browser(phrase) {
            case .openBrowser, .openNamedBrowser: return true
            default:
                switch direct(phrase) {
                case .downloads, .folder: return true
                default: return false
                }
            }
        }
        guard isOpening(first) else { return nil }
        if isOpening(replacement) { return replacement }
        let expanded = open + replacement
        return isOpening(expanded) ? expanded : nil
    }

    static func appToOpen(_ text: String) -> String? {
        if let match = appAndLabel(text) { return match.app }
        if let section = namedSection(text) { return section.app }
        if let app = parts(text, lead + #"(?:open app|открой приложение)\s+"# + quoted + #"[.!]?$"#)?.first,
           !app.contains("/") { return app }
        return openSpokenName(text)
    }

    static func browser(_ text: String) -> Browser? {
        let url = parts(text, lead + #"(?:(?:open|visit|открой|перейди по ссылке)\s+)?(https?://[^\s"'«»“”\\]+)$"#)?.first
        if let url, let components = URLComponents(string: url), components.host?.isEmpty == false,
           components.user == nil, components.password == nil {
            return .openURL(url)
        }
        if ["введи его в поисковик", "введи это в поисковик", "найди его в поисковике",
            "поискать его в гугле", "search for it", "search it"].contains(bare(text)) {
            return .searchPrevious
        }
        if single(text), let name = parts(text, lead + #"(?:открой|open)(?: the)?\s+(?:(?:ютуб|youtube)\s+)?(?:канал|channel)\s+([^"«»“”\r\n]+?)[.!?]?$"#)?.first {
            return .search(name.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let query = searchQuery(in: text) { return .search(query) }
        if let explicit = BrowserApp.explicitlyOpened(text) { return .openNamedBrowser(explicit) }
        if ["открой браузер", "открыть браузер", "open browser", "open the browser"].contains(bare(text)) {
            return .openBrowser
        }
        return nil
    }

    /// Entering text in a search field is distinct from searching the web.
    static func pageSearchEntry(_ text: String) -> String? {
        guard single(text) else { return nil }
        let field = #"(?:поисков(?:ое окно|ую строку|ое поле)|поле поиска)"#
        let enter = #"(?:введи|напечатай|впиши)"#
        let value = #"(?:[«“"]([^«»“”"\r\n]+)[»”"]|([^«»“”"\r\n,;]+?))"#
        let polite = #"(?:(?:ты\s+)?(?:можешь|мог бы|можете)\s+)?"#
        let end = #"[.!?]?$"#
        let patterns = [
            lead + polite + #"в\s+"# + field + #"\s+"# + enter + #"\s+"# + value + end,
            lead + enter + #"\s+"# + value + #"\s+в\s+"# + field + end,
            lead + enter + #"\s+в\s+"# + field + #"\s+"# + value + end,
            lead + #"(?:(?:could|can|would) you\s+)?(?:type|enter)\s+"# + value
                + #"\s+into (?:the )?(?:search field|search box)"# + end,
        ]
        return patterns.lazy.compactMap { parts(text, $0)?.first { !$0.isEmpty } }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && $0.count <= 300 && $0.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) } }
    }

    /// Route likely field-edit requests for local interpretation without a
    /// list of complete conversational phrases. Web searches go elsewhere.
    static func mayEditPageSearch(_ text: String) -> Bool {
        guard text.count <= 600 else { return false }
        let words = bare(text)
        let hasSearch = words.range(of: #"\b(?:поиск\w*|search)\b"#, options: .regularExpression) != nil
        let hasField = words.range(of: #"\b(?:окн\w*|строк\w*|пол[еяю]|полем|field|box|bar|input)\b"#,
                                   options: .regularExpression) != nil
        // The field reference and the edit can be in separate clauses.
        // Leave verb recognition to the model, including errors in speech.
        return hasSearch && hasField
    }

    static func validatedPageSearchText(_ value: String?, in request: String) -> String? {
        guard let value, !value.isEmpty, value.count <= 300, request.range(of: value, options: .literal) != nil,
              value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return value
    }

    static func searchQuery(in text: String) -> String? {
        if single(text), let subject = parts(text, lead + #"(?:найди|найти)\s+официальный сайт\s+([^"«»“”\r\n]+)$"#)?.first {
            return "официальный сайт " + subject.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if single(text), let query = parts(text, lead + #"(?:введи|напечатай)\s+([^;"«»“”\r\n]+?)\s+в (?:поисковик|поиск|гугл)[.!?]?$"#)?.first {
            return query
        }
        let verb = #"(?:загугли(?:ть)?|google|найди в интернете|найди информацию(?: о| про)?|поищи в интернете|введи в поисковик|введи в поиск|введи в гугл|напечатай в поисковике|найди в поисковике|find information(?: about)?|search for)\s+"#
        if let query = parts(text, lead + verb + quoted + #"[.!]?$"#)?.first { return query }
        guard single(text), let query = parts(text, lead + verb + #"([^;"«»“”\r\n]+)$"#)?.first else { return nil }
        return query.count >= 2 ? query : nil
    }

    static func searchURL(_ query: String) -> String? {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "www.google.com"
        url.path = "/search"
        url.queryItems = [URLQueryItem(name: "q", value: query)]
        return url.string?.replacingOccurrences(of: "+", with: "%2B")
    }

    /// What to say when a task stops. The English brain note is not enough for a blind user.
    static func failure(note: String, steps: [String], russian: Bool) -> String {
        let did = steps.filter { !$0.isEmpty }.suffix(4).joined(separator: ", ")
        if note.contains("action outcome is unknown") {
            return russian
                ? "Не удалось проверить результат действия. Я остановился. Проверьте результат перед новой попыткой."
                : "I could not verify what happened. I stopped. Check the result before trying again."
        }
        if note.contains("eight actions reached") {
            return russian
                ? "Я остановился после восьми действий. Скажите, что сделать дальше, чтобы продолжить."
                : "I stopped after eight actions. Tell me what to do next if you want to continue."
        }
        if russian {
            let why: String
            if note.localizedCaseInsensitiveContains("exceed_context_size")
                || note.localizedCaseInsensitiveContains("available context size") {
                why = "локальной модели не хватило места для данных этой задачи"
            } else if note == "Interrupted by mouse or keyboard input" {
                why = "выполнение прервалось из-за ввода с мыши или клавиатуры"
            } else if note.localizedCaseInsensitiveContains("Model call failed") {
                why = "локальная модель не смогла ответить"
            } else if note.localizedCaseInsensitiveContains("denied") || note.localizedCaseInsensitiveContains("failed") {
                why = "команда не выполнилась"
            } else if note.contains("no fresh frame after the refusal") {
                why = "после отказа экран не обновился"
            } else if note.contains("two alternate routes") {
                why = "два альтернативных способа не помогли"
            } else if note.localizedCaseInsensitiveContains("repeat") || note.contains("same action proposed") {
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
