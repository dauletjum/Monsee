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
        let microphoneTest = ProcessInfo.processInfo.environment["MONSEE_PUBLIC_WEB_MIC"] == "1"
        let digitalTest = ProcessInfo.processInfo.environment["MONSEE_PUBLIC_WEB_PCM"] == "1"
        let audioProbe = AudioProbe()
        let state = AppState(store: defaults, mic: microphoneTest ? MeasuredMicrophone(audioProbe) : MicStreamer())
        let correctionOnly = ProcessInfo.processInfo.environment["MONSEE_PUBLIC_WEB_CASES"] == "voice-correction"
        state.captureMode = correctionOnly ? .screen : .app
        state.privateApp = correctionOnly ? "" : "Safari"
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
        var microphone: [String: Any]?
        var digitalSpeech: String?
        var sectionProbe: [String: Int]?
        let selected = Set((ProcessInfo.processInfo.environment["MONSEE_PUBLIC_WEB_CASES"] ?? "")
            .split(separator: ",").map(String.init))
        guard selected.isSubset(of: ["01", "02", "03", "04", "25", "26", "wiki-overview", "voice-correction", "landscape", "bbc-date", "bbc-open-headlines", "wiki-section-paragraph", "wiki-screen-change"]) else {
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

        let searchPage = URL(string: "https://en.wikipedia.org/w/index.php?title=Special:Search&search=solar%20energy&fulltext=Search")!
        if shouldRun("02"), await select(searchPage) {
            state.voiceLanguage = "ru"
            func searchState() -> (term: String, offset: Int)? {
                guard let url = currentURL(), url.host == "en.wikipedia.org", url.path == "/w/index.php",
                      let items = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems,
                      let term = items.first(where: { $0.name == "search" })?.value else { return nil }
                return (term.replacingOccurrences(of: "+", with: " "),
                        Int(items.first(where: { $0.name == "offset" })?.value ?? "") ?? 0)
            }
            if let initial = searchState(), initial.term == "solar energy", initial.offset == 0 {
                var before = Set<String>()
                _ = await until(8) {
                    before = Set(webArea().map { articleLinks(in: $0).map { $0.path } } ?? [])
                    return before.count >= 3
                }
                let (advanced, timing) = await ask("Следующая страница результатов") {
                    searchState().map { $0.term == initial.term && $0.offset > initial.offset } == true
                }
                var after: [(path: String, title: String)] = []
                if advanced {
                    _ = await until(6) {
                        after = webArea().map { articleLinks(in: $0) } ?? []
                        return after.filter { !before.contains($0.path) && !$0.title.isEmpty }.count >= 3
                    }
                    _ = await until(8) { state.answer != nil && !state.describing }
                }
                let expected = after.prefix(3)
                let changed = !before.isEmpty && after.filter { !before.contains($0.path) }.count >= 3
                let answer = state.answer ?? ""
                let outcome = answer.contains("Не нашёл единственную") ? "next_control_ambiguous_or_missing" :
                    answer.contains("Не получилось открыть") ? "open_failed" :
                    answer.contains("Не получилось нажать") ? "click_failed" :
                    answer.contains("Открыта следующая страница") ? "open_confirmed" :
                    state.answerIsProblem ? "app_reported_error" : "no_action_confirmation"
                let navigated = advanced && changed && outcome == "open_confirmed"
                var hits = 0
                var readingTime: Int?
                let resultsReadyAt = Date()
                let freshResultsFrame = navigated ? await until(8) {
                    (state.session?.lastScreenFrameAt ?? .distantPast) >= resultsReadyAt
                } : false
                if freshResultsFrame {
                    let (complete, elapsed) = await ask("Прочитай названия первых трёх результатов поиска на текущей странице Wikipedia") {
                        !state.describing && state.answer != nil && state.answer != answer
                    }
                    readingTime = elapsed
                    if complete && !state.answerIsProblem {

                        var remaining = " " + normalized(state.answer ?? "") + " "
                        for result in expected {
                            let articleTitle = normalized(String(result.path.dropFirst("/wiki/".count)))
                            guard let match = remaining.range(of: " " + result.title + " ")
                                ?? remaining.range(of: " " + articleTitle + " ") else { break }
                            hits += 1
                            remaining = " " + remaining[match.upperBound...]
                        }
                    }
                }
                record("02", site: "en.wikipedia.org",
                       status: navigated && hits == 3 ? "passed" : navigated ? "partial" : "failed",
                       detail: "query_and_offset_verified_\(advanced); new_result_links_verified_\(changed); start_links_\(before.count); \(outcome); fresh_results_frame_\(freshResultsFrame); titles_verified_\(hits)_of_3; reading_ms_\(readingTime ?? -1)",
                       time: timing)
            } else {
                record("02", site: "en.wikipedia.org", status: "blocked", detail: "initial_search_results_unverified")
            }
        } else if shouldRun("02") {
            record("02", site: "en.wikipedia.org", status: "blocked", detail: "search_page_or_capture_unavailable")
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

        if selected.contains("bbc-open-headlines") {
            let start = URL(string: "https://www.google.com/")!
            let bbc = URL(string: "https://www.bbc.com/news")!
            if await select(start) {
                state.voiceLanguage = "ru"
                let (complete, elapsed) = await ask("Открой BBC и прочитай главные новости") {
                    currentURL().map { ScreenDescribe.pageMatches($0, bbc) } == true
                        && state.answer?.hasPrefix("Открыл страницу.") == true && !state.describing
                }
                let headings = webArea().map { visibleHeadlines(in: $0) } ?? []
                var remaining = " " + normalized(state.answer ?? "") + " "
                var confirmed = 0
                for heading in headings.prefix(3) {
                    guard let match = remaining.range(of: " " + heading + " ") else { break }
                    remaining = " " + remaining[match.upperBound...]
                    confirmed += 1
                }
                let reached = currentURL().map { ScreenDescribe.pageMatches($0, bbc) } == true
                let passed = complete && reached && confirmed == 3 && !state.answerIsProblem
                record("bbc-open-headlines", site: "bbc.com/news", status: passed ? "passed" : "failed",
                       detail: "navigation_\(reached); headlines_in_order_\(confirmed)_of_3", time: elapsed)
                if !passed { rows[rows.count - 1]["answer"] = state.answer ?? "" }
            } else {
                record("bbc-open-headlines", site: "bbc.com/news", status: "blocked", detail: "start_page_unavailable")
            }
        }

        if selected.contains("bbc-date") {
            let article = URL(string: "https://www.bbc.com/news/articles/cm4gg0p7ljnyo")!
            if await select(article), let source = await ScreenDescribe.publicPageHTML(article) {
                func siteDay(_ name: String) -> String? {
                    let key = NSRegularExpression.escapedPattern(for: name)
                    let pattern = #"<meta[^>]+(?:name|property)=""# + key
                        + #""[^>]+content="(\d{4}-\d{2}-\d{2})T"#
                    guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                          let match = regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
                          let day = Range(match.range(at: 1), in: source) else { return nil }
                    return String(source[day])
                }
                if let published = siteDay("cXenseParse:publishtime"),
                   let updated = siteDay("article:modified_time"), published != updated,
                   let expected = ScreenDescribe.spokenPublicationDate(published, russian: false),
                   let wrong = ScreenDescribe.spokenPublicationDate(updated, russian: false) {
                    state.voiceLanguage = "en"
                    let (complete, elapsed) = await ask("When was this article published?") {
                        !state.describing && state.answer != nil
                    }
                    let answer = state.answer ?? ""
                    let passed = complete && !state.answerIsProblem && answer.contains(expected) && !answer.contains(wrong)
                    record("bbc-date", site: "bbc.com/news", status: passed ? "passed" : "failed",
                           detail: answer, time: elapsed)
                    rows[rows.count - 1]["published_day_reference"] = published
                    rows[rows.count - 1]["updated_day_reference"] = updated
                } else {
                    record("bbc-date", site: "bbc.com/news", status: "blocked", detail: "distinct_reference_dates_unavailable")
                }
            } else {
                record("bbc-date", site: "bbc.com/news", status: "blocked", detail: "article_or_capture_unavailable")
            }
        }

        let wiki = URL(string: "https://ru.wikipedia.org/wiki/Алма-Ата")!
        if selected.contains("wiki-screen-change") {
            if await select(wiki) {
                state.voiceLanguage = "ru"
                let (baseline, _) = await ask("Что изменилось на экране?") {
                    state.answer?.contains("Запомнил текущий экран") == true
                }
                let (navigated, _) = await ask("Перейди к разделу Транспорт и прочитай первый абзац") {
                    currentURL()?.fragment?.removingPercentEncoding == "Транспорт"
                        && state.answer?.contains("Открыт раздел") == true
                }
                let (reported, elapsed) = await ask("Что изменилось на экране?") {
                    state.answer?.contains("Открыт раздел «Транспорт»") == true
                }
                let detail = state.answer ?? ""
                let (noRepeat, _) = await ask("Что изменилось на экране?") {
                    state.answer?.contains("изменений не заметил") == true
                }
                let passed = baseline && navigated && reported && noRepeat && !state.answerIsProblem
                record("wiki-screen-change", site: "ru.wikipedia.org", status: passed ? "passed" : "failed",
                       detail: "baseline_\(baseline); navigation_\(navigated); section_announced_\(reported); not_repeated_\(noRepeat)",
                       time: elapsed)
                rows[rows.count - 1]["answer"] = detail
            } else {
                record("wiki-screen-change", site: "ru.wikipedia.org", status: "blocked", detail: "article_or_capture_unavailable")
            }
        }
        if selected.contains("wiki-section-paragraph") {
            if await select(wiki) {
                state.voiceLanguage = "ru"
                let (complete, elapsed) = await ask("Перейди к разделу Транспорт и прочитай первый абзац") {
                    !state.describing && state.answer != nil
                }
                let answer = normalized(state.answer ?? "")
                let fragment = currentURL()?.fragment?.removingPercentEncoding
                let anchored = currentURL()?.host == wiki.host && currentURL()?.path == wiki.path && fragment == "Транспорт"
                let facts = ["автобус", "троллейбус", "такси"].filter { answer.contains($0) }.count
                let passed = complete && anchored && facts == 3 && !state.answerIsProblem
                record("wiki-section-paragraph", site: "ru.wikipedia.org", status: passed ? "passed" : "failed",
                       detail: "section_confirmed_\(anchored); paragraph_facts_\(facts)_of_3", time: elapsed)
                if !passed { rows[rows.count - 1]["answer"] = state.answer ?? "" }
            } else {
                record("wiki-section-paragraph", site: "ru.wikipedia.org", status: "blocked", detail: "article_or_capture_unavailable")
            }
        }
        if shouldRun("wiki-overview") {
            if await select(wiki) {
                state.voiceLanguage = "ru"
                let (complete, elapsed) = await ask("Опиши экран") { !state.describing && state.answer != nil }
                let overview = state.answer ?? ""
                let words = normalized(overview)
                let passed = complete && !state.answerIsProblem
                    && words.contains("википед") && words.contains("алма")
                    && !words.contains("пожертвовать") && !words.contains("учётную запись")
                    && overview.count <= 500
                record("wiki-overview", site: "ru.wikipedia.org", status: passed ? "passed" : "failed",
                       detail: overview, time: elapsed)
            } else {
                record("wiki-overview", site: "ru.wikipedia.org", status: "blocked", detail: "page_or_capture_unavailable")
            }
        }
        if shouldRun("04"), await select(wiki) {
            state.voiceLanguage = "ru"
            let (section, navMs) = await ask("Перейди к разделу «Транспорт»") {
                currentURL()?.fragment?.removingPercentEncoding == "Транспорт"
            }
            if section {
                let anchorReached = Date()
                _ = await until(3) {
                    currentURL()?.fragment?.removingPercentEncoding == "Транспорт"
                        && (state.session?.lastScreenFrameAt ?? .distantPast) >= anchorReached
                }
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
                if let page = webArea() { sectionProbe = probeSection(in: page) }
                let reason = answer.contains("Не нашёл ссылку") ? "no_same_document_transport_link" :
                    answer.contains("Не удалось подтвердить переход") ? "open_acknowledged_section_not_verified" :
                    state.answerIsProblem ? "app_reported_error" : "transport_section_not_reached"
                record("04", site: "ru.wikipedia.org", status: "failed", detail: reason, time: navMs)
            }
        } else if shouldRun("04") {
            record("04", site: "ru.wikipedia.org", status: "blocked", detail: "page_or_capture_unavailable")
        }

        let photo = URL(string: "https://upload.wikimedia.org/wikipedia/commons/thumb/d/d7/Tour_Eiffel_illumin%C3%A9e.jpg/500px-Tour_Eiffel_illumin%C3%A9e.jpg")!
        if shouldRun("25"), await select(URL(string: "https://www.google.com/")!) {
            state.voiceLanguage = "ru"
            let command = "Открой канал мистера биста"
            func channelVisible() -> Bool {
                guard let page = currentURL() else { return false }
                return page.host == "www.youtube.com" && page.path.lowercased() == "/@mrbeast/videos"
            }
            let channel: Bool
            let channelMs: Int
            var voice = "text"
            if digitalTest {
                let started = ProcessInfo.processInfo.systemUptime
                voice = await routeDigitalSpeech(state, phrase: command)
                channel = voice == "recognized" ? await until(22) { channelVisible() } : false
                channelMs = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
            } else {
                (channel, channelMs) = await ask(command, untilDone: channelVisible)
            }
            _ = await until(5) { state.answer != nil && !state.describing }
            let channelConfirmed = channel && !state.answerIsProblem
            let (search, searchMs) = await ask("Введи его в поисковик") {
                guard let page = currentURL(), page.host == "www.google.com", page.path == "/search" else { return false }
                return URLComponents(url: page, resolvingAgainstBaseURL: true)?.queryItems?.contains {
                    $0.name == "q" && $0.value == "MrBeast"
                } == true
            }
            _ = await until(5) { state.answer != nil && !state.describing }
            let searchConfirmed = search && !state.answerIsProblem
            let beforeReset = currentURL()
            state.ask("Забудь разговор")
            let reset = state.answer == "Контекст разговора очищен."
            let (clarified, _) = await ask("Введи его в поисковик") {
                state.answer?.hasPrefix("Что именно найти") == true
            }
            let contextCleared = reset && clarified && beforeReset != nil && currentURL() == beforeReset
            record("25", site: "youtube.com, google.com", status: channelConfirmed && searchConfirmed && contextCleared ? "passed" : "failed",
                   detail: "channel_input_\(voice); channel_listing_verified_\(channel); channel_confirmed_\(channelConfirmed); follow_up_search_verified_\(search); search_confirmed_\(searchConfirmed); follow_up_after_reset_clarified_\(contextCleared); video_not_played",
                   time: channelMs + searchMs)
        } else if shouldRun("25") {
            record("25", site: "youtube.com, google.com", status: "blocked", detail: "initial_browser_unavailable")
        }

        func selectPhoto(_ url: URL) async -> Bool {
            guard await select(url) else { return false }
            let loaded = await until(18) {
                currentURL() == url && webArea()?.first(maxNodes: 50) {
                    guard $0.role == "AXImage", let frame = $0.frame else { return false }
                    return frame.width >= 100 && frame.height >= 100
                } != nil
            }
            guard loaded else { return false }
            let imageReadyAt = Date()
            return await until(6) {
                currentURL() == url && (state.session?.lastScreenFrameAt ?? .distantPast) >= imageReadyAt
            }
        }

        if shouldRun("26"), await selectPhoto(photo) {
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
            if microphoneTest {
                microphone = await checkMicrophone(state, command: "Что изображено на этой фотографии?", audio: audioProbe)
            }
            if digitalTest {
                digitalSpeech = await checkDigitalSpeech(state)
            }
        } else if shouldRun("26") {
            record("26", site: "upload.wikimedia.org", status: "blocked", detail: "photo_or_capture_unavailable")
        }

        if shouldRun("26") || selected.contains("landscape") {
            let subjects: [(name: String, path: String, terms: [[String]])] = [
                ("cat", "3/3a/Cat03.jpg", [["кош", "кот", "cat"], ["глаз", "eye"]]),
                ("alpine_landscape", "thumb/3/3f/Fronalpstock_big.jpg/500px-Fronalpstock_big.jpg",
                 [["гор", "mountain"], ["склон", "slope"], ["облак", "cloud"]]),
            ]
            for subject in subjects where !selected.contains("landscape") || subject.name == "alpine_landscape" {
                let url = URL(string: "https://upload.wikimedia.org/wikipedia/commons/" + subject.path)!
                guard await selectPhoto(url) else {
                    record("26", site: "upload.wikimedia.org", status: "blocked",
                           detail: "\(subject.name); photo_or_capture_unavailable")
                    continue
                }
                let question = subject.name == "alpine_landscape"
                    ? "Что изображено на этой фотографии? Опиши передний план и то, что находится за ним."
                    : "Что изображено на этой фотографии?"
                let (complete, elapsed) = await ask(question) {
                    !state.describing && state.answer != nil
                }
                let caption = normalized(state.answer ?? "")
                let facts = subject.terms.filter { alternatives in
                    alternatives.contains { caption.contains($0) }
                }.count
                let correct = complete && !state.answerIsProblem && facts == subject.terms.count
                let relation = caption.contains("передн") && (caption.contains("за ним") || caption.contains("за передн") || caption.contains("задн") || caption.contains("вдали"))
                record("26", site: "upload.wikimedia.org", status: correct ? "partial" : "failed",
                       detail: "\(subject.name); selected_facts_\(facts)_of_\(subject.terms.count); positions_mentioned_\(relation)",
                       time: elapsed)
                if subject.name == "alpine_landscape" { rows[rows.count - 1]["public_photo_answer"] = state.answer ?? "" }
            }
        }

        if correctionOnly {
            let (passed, detail) = await checkVoiceCorrection(state)
            record("voice-correction", site: "macOS", status: passed ? "passed" : "failed", detail: detail)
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
        if let digitalSpeech { report["digital_parakeet_photo"] = digitalSpeech }
        if let sectionProbe { report["wikipedia_transport_probe"] = sectionProbe }
        return report
    }

    private static func checkVoiceCorrection(_ state: AppState) async -> (Bool, String) {
        let locale = Locale(identifier: "ru-RU")
        guard let session = state.session,
              let prefix = try? await VoiceCheck.synthesize("Открой Сафари", locale: locale),
              let correction = try? await VoiceCheck.synthesize("Нет, открой Файндер", locale: locale),
              !prefix.isEmpty, !correction.isEmpty else { return (false, "fixture_unavailable") }

        let route = session.events.transcribed
        var transcripts: [String] = []
        session.events.transcribed = { text, stop in
            transcripts.append(text)
            route?(text, stop)
        }
        defer { session.events.transcribed = route }
        var sequence: UInt32 = 0
        func send(_ pcm: Data) {
            for offset in stride(from: 0, to: pcm.count, by: 1920) {
                sequence += 1
                session.sendAudio(pcm.subdata(in: offset..<min(offset + 1920, pcm.count)), seq: sequence)
            }
        }
        state.resumeFromStop()
        session.beginTalk()
        send(prefix)
        send(Data(repeating: 0, count: 24_000))
        try? await Task.sleep(for: .milliseconds(500))
        guard transcripts.isEmpty else { return (false, "partial_transcript_before_release") }
        send(correction)
        session.endAudio()
        let completed = await until(15) {
            !transcripts.isEmpty && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
        }
        let recognizedCorrection = transcripts.first.flatMap(SpokenTask.correctedOpening)
            .flatMap(SpokenTask.appToOpen) == "Finder"
        guard completed, recognizedCorrection, transcripts.count == 1 else {
            return (false, transcripts.joined(separator: " | "))
        }

        guard let repeatPCM = try? await VoiceCheck.synthesize("Открой Файндер", locale: locale),
              !repeatPCM.isEmpty else { return (false, "repeat_fixture_unavailable") }

        for expectedCount in 2...3 {
            session.beginTalk()
            send(repeatPCM)
            session.endAudio()
            guard await until(10, { transcripts.count == expectedCount }) else {
                return (false, "missing_transcript_\(expectedCount)")
            }
        }
        guard normalized(transcripts[1]) == normalized(transcripts[2]) else {
            return (false, "repeat_transcripts_differ")
        }
        session.beginTalk()
        send(repeatPCM)
        session.endAudio()
        state.stop()
        try? await Task.sleep(for: .seconds(1))
        guard transcripts.count == 3, session.stopped else { return (false, "late_transcript_after_stop") }
        return (true, "correction_opened_finder; two_repeated_transcripts; stop_suppressed_transcript")
    }

    /// A separate test when sound is routed to headphones. Audio is injected
    /// after the hardware capture point, through the production speech path.
    private static func routeDigitalSpeech(_ state: AppState, phrase: String) async -> String {
        guard let session = state.session,
              let pcm = try? await VoiceCheck.synthesize(phrase, locale: Locale(identifier: "ru-RU")),
              !pcm.isEmpty else { return "fixture_unavailable" }
        var recognized = false
        var usedFallback = false
        let route = session.events.transcribed
        let handleError = session.events.error
        session.events.transcribed = { text, stop in
            guard !stop, normalized(text) == normalized(phrase) else { return }
            recognized = true
            route?(text, stop)
        }
        session.events.error = { event in
            if event.speech_fallback == true { usedFallback = true }
            handleError(event)
        }
        defer {
            session.events.transcribed = route
            session.events.error = handleError
        }
        state.resumeFromStop()
        session.beginTalk()
        for (index, offset) in stride(from: 0, to: pcm.count, by: 1920).enumerated() {
            session.sendAudio(pcm.subdata(in: offset..<min(offset + 1920, pcm.count)), seq: UInt32(index + 1))
        }
        session.endAudio()
        guard await until(12, { recognized }) else { return "not_recognized" }
        if usedFallback { return "recognized_using_on_device_fallback" }
        return "recognized"
    }

    private static func checkDigitalSpeech(_ state: AppState) async -> String {
        let status = await routeDigitalSpeech(state, phrase: "Опиши фото")
        guard status == "recognized" else { return status }
        let complete = await until(20) { !state.describing && state.answer != nil }
        return complete && !state.answerIsProblem && normalized(state.answer ?? "").contains("эйфел")
            ? "recognized_and_answer_verified" : "recognized"
    }

    private final class AudioProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var frames = 0
        private var samples = 0
        private var peak = 0
        private var energy = 0.0

        func add(_ bytes: Data) {
            lock.withLock {
                frames += 1
                bytes.withUnsafeBytes { raw in
                    for i in stride(from: 0, to: raw.count - raw.count % 2, by: 2) {
                        let value = Int(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: Int16.self)))
                        samples += 1
                        peak = max(peak, abs(value))
                        energy += Double(value * value)
                    }
                }
            }
        }

        func snapshot() -> [String: Any] {
            lock.withLock {
                ["chunks": frames, "duration_ms": samples / 24, "peak_pcm16": peak,
                 "rms_pcm16": samples > 0 ? Int((energy / Double(samples)).squareRoot()) : 0]
            }
        }
    }

    private final class MeasuredMicrophone: MicrophoneStreaming {
        let input = MicStreamer()
        let probe: AudioProbe
        var onChunk: ((Data) -> Void)?
        var onLevel: ((Double) -> Void)?
        var deviceID: UInt32? {
            get { input.deviceID }
            set { input.deviceID = newValue }
        }

        init(_ probe: AudioProbe) { self.probe = probe }

        func start() throws {
            let downstream = onChunk
            input.onChunk = { [probe] pcm in
                probe.add(pcm)
                downstream?(pcm)
            }
            input.onLevel = onLevel
            try input.start()
        }

        func stop() { input.stop() }
    }

    private static func checkMicrophone(_ state: AppState, command: String, audio: AudioProbe) async -> [String: Any] {
        guard MicStreamer.permission == .authorized, let session = state.session else {
            return ["status": "permission_or_session"]
        }
        let route = session.events.transcribed
        let originalError = session.events.error
        var matched = false
        var transcriptQuality = "none"
        var audioError = "none"
        func result(_ status: String) -> [String: Any] {
            var row = audio.snapshot()
            row["status"] = status
            row["transcript"] = transcriptQuality
            row["error"] = audioError
            return row
        }
        session.events.transcribed = { text, stop in
            let request = normalized(text)
            transcriptQuality = request.contains("фото") ? "photo_word" : request.isEmpty ? "none" : "other_words"
            guard !stop, request.contains("фото"), request.contains("изображ") else { return }
            matched = true
            route?(text, stop)
        }
        session.events.error = { event in
            if event.code.hasPrefix("audio") {
                audioError = event.message == "No speech heard" ? "no_speech_heard" : event.code
            }
            originalError(event)
        }
        defer {
            session.events.transcribed = route
            session.events.error = originalError
        }
        state.startListening()
        guard state.listening else { return result("recording_not_started") }
        guard await until(2, { (audio.snapshot()["chunks"] as? Int ?? 0) > 1 }) else {
            state.stop()
            return result("no_microphone_chunks")
        }
        let speech = Process()
        speech.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        speech.arguments = ["-v", "Milena", command]
        do {
            try speech.run()
        } catch {
            state.stop()
            return result("speaker_fixture_unavailable")
        }
        guard await until(8, { !speech.isRunning }), speech.terminationStatus == 0 else {
            if speech.isRunning { speech.terminate() }
            state.stop()
            return result("speaker_fixture_failed")
        }
        try? await Task.sleep(for: .milliseconds(250))
        state.stopListening()
        guard await until(12, { matched }) else { return result("target_phrase_not_recognized") }
        let complete = await until(20) { !state.describing && state.answer != nil }
        let answer = normalized(state.answer ?? "")
        return result(complete && answer.contains("эйфел") && !state.answerIsProblem
                      ? "recognized_and_answer_verified" : "recognized_answer_not_verified")
    }

    private static func probeSection(in page: AXNode) -> [String: Int] {
        var pending = [page]
        var counts = ["matching_links": 0, "matching_headings": 0, "anchor_urls": 0, "headings_with_id": 0]
        var visited = Set<AXUIElement>()
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while let current = pending.popLast(), visited.count < 2_000,
              ProcessInfo.processInfo.systemUptime < deadline {
            guard visited.insert(current.element).inserted else { continue }
            let role = current.role
            if role == "AXLink" || role == "AXHeading" {
                let names = [current.title, current.label, current.value ?? ""]
                if names.contains(where: { normalized($0).contains("транспорт") }) {
                    counts[role == "AXLink" ? "matching_links" : "matching_headings", default: 0] += 1
                }
                if role == "AXLink", let link = current.attr(kAXURLAttribute) as? URL,
                   link.fragment?.removingPercentEncoding == "Транспорт" {
                    counts["anchor_urls", default: 0] += 1
                }
                if role == "AXHeading", current.string("AXDOMIdentifier") == "Транспорт" {
                    counts["headings_with_id", default: 0] += 1
                }
            }
            pending.append(contentsOf: current.children.reversed())
        }
        counts["nodes_examined"] = visited.count
        return counts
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

    private static func articleLinks(in page: AXNode) -> [(path: String, title: String)] {
        var pending = [page]
        var visited = Set<AXUIElement>()
        var paths = Set<String>()
        var links: [(path: String, title: String)] = []
        let deadline = ProcessInfo.processInfo.systemUptime + 1.2
        while let node = pending.popLast(), visited.count < 2_000, ProcessInfo.processInfo.systemUptime < deadline {
            guard visited.insert(node.element).inserted else { continue }
            if node.role == "AXLink", let url = node.attr(kAXURLAttribute) as? URL,
               url.host == "en.wikipedia.org", url.path.hasPrefix("/wiki/"), !url.path.contains(":") {
                let title = normalized(node.title.isEmpty ? node.label : node.title)
                let containers = [node.parent, node.parent?.parent]
                let isResultHeading = containers.compactMap { $0 }.contains {
                    ($0.attr("AXDOMClassList") as? [String])?.contains("mw-search-result-heading") == true
                }
                if isResultHeading, !title.isEmpty, paths.insert(url.path).inserted {
                    links.append((url.path, title))
                }
            }
            pending.append(contentsOf: node.children.reversed())
        }
        return links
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
