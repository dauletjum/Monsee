import Foundation
import Testing
import FreefallClient
import FreefallCore
@testable import FreefallApp

@MainActor struct MonseeMVPTests {
    @Test func routesWholeIntent() {
        #expect(MonseeRoute.resolve("Выбери третий контакт", replay: false) == .listClick)
        #expect(MonseeRoute.resolve("Открой Discord и прочитай сообщение", replay: false) == .planner)
        #expect(MonseeRoute.resolve("Опиши экран", replay: true) == .planner)
        #expect(MonseeRoute.resolve("Прокрути вниз", replay: false) == .action)
        #expect(MonseeRoute.resolve("Что на картинке?", replay: false) == .describe)
        #expect(ScreenDescribe.prompt(for: "Опиши фото").contains("фотографию"))
        #expect(!ScreenDescribe.wantsExactRead("Что на фото слева?"))
    }

    @Test func routesOnlyWholeCommandsForOpenApplications() {
        #expect(SpokenTask.direct("Монси, какие приложения открыты?") == .runningApps)
        #expect(SpokenTask.direct("Перечисли открытые приложения") == .runningApps)
        #expect(SpokenTask.direct("What apps are open?") == .runningApps)
        #expect(SpokenTask.direct("Какие приложения открыты на другом компьютере?") == nil)
        #expect(MonseeRoute.resolve("Какие приложения открыты?", replay: false) == .action)
    }

    @Test func dialogueResetKeepsOnlyOptedInPreferencesAsLongTermContext() throws {
        let profile = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: profile))
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(profile)
        defer {
            defaults.removePersistentDomain(forName: profile)
            try? FileManager.default.removeItem(at: path)
        }
        let memory = MemoryStore(directory: path)
        memory.record(task: "Open contact Synthetic Name")
        memory.recordPreference(from: "I prefer concise replies")
        let state = AppState(store: defaults, memory: memory, localOnly: true)
        state.voiceLanguage = "en"
        state.voiceOn = false
        #expect(!state.companion.memoryEnabled)
        state.ask("list saved preferences")
        #expect(state.answer == "Preference memory is turned off.")
        state.companion.memoryEnabled = true
        #expect(state.memoryContext.contains("concise replies"))
        #expect(!state.memoryContext.contains("Synthetic Name"))
        state.ask("Покажи сохранённые предпочтения")
        #expect(state.answer == "1. I prefer concise replies")
        state.ask("Забудь разговор")
        state.ask("list saved preferences")
        #expect(state.answer == "1. I prefer concise replies")
        state.clearMemory()
        state.ask("list saved preferences")
        #expect(state.answer == "There are no saved preferences yet.")
        #expect(MonseeControl.resolve("измени предпочтение один на «Короткие ответы».")
                == .changePreference(1, "Короткие ответы"))
        #expect(MonseeControl.resolve("удали предпочтение номер два") == .changePreference(2, nil))
        #expect(MonseeControl.resolve("удали предпочтение 2 и перезагрузи Mac") == nil)
        #expect(MonseeControl.resolve("очисти долговременную память") == .resetMemory)
        #expect(!MemoryStore.validPreferenceText("Пароль к учётной записи"))
        #expect(MonseeControl.resolve("Забудь разговор") == .forgetConversation)
        #expect(MonseeControl.resolve("Забудь разговор и открой Safari") == nil)
    }

    @Test func selectedMessageCommandIsExactAndLocal() {
        #expect(MonseeRoute.resolve("Монси, прочитай выделенное сообщение", replay: false) == .action)
        #expect(MonseeRoute.resolve("Read the selected message", replay: false) == .action)
        #expect(SpokenTask.direct("прочитай выделенное сообщение и отправь ответ") == nil)
    }

    @Test func scenarioCommandsKeepStepsStructuredAndNamesExact() {
        #expect(ScenarioRequest.parse("Запомни команду «Начать работу»") == .record("Начать работу"))
        #expect(ScenarioRequest.parse("Run routine Start work") == .run("Start work"))
        #expect(ScenarioRequest.step("Открой загрузки") == .openDownloads)
        #expect(ScenarioRequest.step("Close window of Calculator") == .closeWindow(bundleID: "com.apple.calculator"))
        #expect(ScenarioRequest.step("Закрой окно") == nil)
        #expect(ScenarioRequest.step("Открой Калькулятор и отправь сообщение") == nil)
        #expect(ScenarioRequest.step("Open https://example.com") == nil)
        #expect(ScenarioRequest.step("Type a private draft") == nil)
    }

    @Test func toolbarSearchAndRepeatAreExplicitLocalCommands() {
        #expect(SpokenTask.toolbarButton("Монси, нажми кнопку панели Загрузки")?.label == "Загрузки")
        #expect(SpokenTask.toolbarButton("Repeat toolbar button \"Downloads\"")?.repeatRoute == true)
        #expect(SpokenTask.toolbarButton("нажми кнопку панели Загрузки и открой Safari") == nil)
        #expect(MonseeRoute.resolve("Repeat toolbar button Downloads", replay: false) == .action)
    }

    @Test func undoTextEditInsertionIsLocalAndExact() {
        #expect(MonseeRoute.resolve("Отмени ввод в TextEdit", replay: false) == .action)
        #expect(SpokenTask.direct("Undo typing in TextEdit") == .undoTextEditInsertion)
        #expect(SpokenTask.direct("Отмени ввод текста и отправь сообщение") == nil)
    }

    @Test func undoNavigationIsAnExplicitLocalCommand() {
        #expect(MonseeRoute.resolve("Отмени переход", replay: false) == .action)
        #expect(SpokenTask.direct("Undo navigation") == .undoNavigation)
        #expect(SpokenTask.direct("Отмени отправку сообщения") == .undoMessageSend)
        #expect(SpokenTask.direct("Отмени переход и закрой окно") == nil)
    }

    @Test func routesVisibleComparisonsWithoutTurningThemIntoTranscription() {
        for query in ["Which laptop on this page has the lowest price?",
                      "Describe and compare the three laptops on this page by memory and price",
                      "Сравни эти три ноутбука", "Найди самый дешёвый товар из списка"] {
            #expect(MonseeRoute.resolve(query, replay: false) == .describe)
            #expect(!ScreenDescribe.wantsExactRead(query))
            #expect(ScreenDescribe.prompt(for: query).contains(query))
        }
        #expect(MonseeRoute.resolve("Найди в интернете самый дешёвый ноутбук", replay: false) != .describe)
        #expect(MonseeRoute.resolve("Найди самый дешёвый товар в списке и купи его", replay: false) == .planner)
    }

    @Test func routesNextResultsPageToAnExplicitVisibleControl() {
        #expect(MonseeRoute.resolve("Go to the next results page", replay: false) == .action)
        #expect(SpokenTask.nextPageLabels("Открой следующую страницу результатов").contains("Next page"))
        #expect(SpokenTask.nextPageLabels("Next").isEmpty)
        #expect(SpokenTask.nextPageLabels("Next page and submit").isEmpty)
    }

    @Test func pictureQuestionsUsePixelsAndFollowTheQuestionLanguage() {
        let query = "What is in this picture?"
        #expect(MonseeRoute.resolve(query, replay: false) == .describe)
        #expect(!ScreenDescribe.wantsExactRead(query))
        #expect(!ScreenDescribe.wantsRussian(query))
        #expect(ScreenDescribe.prompt(for: query).contains("colors and positions"))
    }

    @Test func searchResultReadingPreservesTheCount() {
        let request = "Прочитай названия первых трёх результатов поиска на текущей странице Wikipedia"
        #expect(MonseeRoute.resolve(request, replay: false) == .describe)
        #expect(ScreenDescribe.searchResultCount(request) == 3)
        #expect(ScreenDescribe.searchResultCount("Read the first two search results on this page") == 2)
        #expect(ScreenDescribe.searchResultCount(request + " и открой второй") == nil)
    }

    @Test func headlineRequestsPreserveTheCount() {
        let request = "Read the first three news headlines on this page"
        #expect(MonseeRoute.resolve(request, replay: false) == .describe)
        #expect(ScreenDescribe.headlineCount(request) == 3)
        #expect(!ScreenDescribe.wantsExactRead(request))
        #expect(ScreenDescribe.headlineCount("Прочитай первые два заголовка") == 2)
        #expect(ScreenDescribe.headlineCount("Прочитай заголовки и открой вторую ссылку") == nil)
    }

    @Test func askingForAnOfficialSiteStartsAWebSearch() {
        #expect(SpokenTask.browser("Найди официальный сайт Национального музея")
                == .search("официальный сайт Национального музея"))
        #expect(SpokenTask.browser("Найди официальный сайт музея и отправь ссылку") == nil)
    }

    @Test func russianChannelAndSearchRequestsHaveDirectRoutes() {
        #expect(SpokenTask.browser("Открой канал мистера биста") == .channel(name: "MrBeast", handle: "MrBeast"))
        #expect(SpokenTask.browser("Открой канал @NASA") == .channel(name: "NASA", handle: "NASA"))
        #expect(SpokenTask.browser("Открой канал Про космос") == .channel(name: "Про космос", handle: nil))
        #expect(SpokenTask.browser("Введи его в поисковик") == .searchPrevious)
        #expect(SpokenTask.browser("Введи в поисковик мистер бист") == .search("мистер бист"))
        #expect(SpokenTask.browser("Введи мистер бист в поисковик") == .search("мистер бист"))
        #expect(SpokenTask.browser("Открой канал мистера биста и подпишись") == nil)
        #expect(SpokenTask.youtubeURL(name: "MrBeast", handle: "MrBeast")?.path == "/@MrBeast/videos")
    }

    @Test func openingAnArticleSectionRequiresALinkInTheSameDocument() {
        let request = "Перейди к разделу «Транспорт»"
        #expect(MonseeRoute.resolve(request, replay: false) == .action)
        #expect(SpokenTask.sectionOnPage(request) == "Транспорт")
        #expect(SpokenTask.sectionOnPage(request + " и закрой окно") == nil)
        let page = URL(string: "https://example.org/article?edition=local#top")!
        #expect(ScreenDescribe.sameDocument(URL(string: "https://example.org/article?edition=local#transport")!, page))
        #expect(!ScreenDescribe.sameDocument(URL(string: "https://example.org/other#transport")!, page))
        #expect(!ScreenDescribe.sameDocument(URL(string: "https://another.example/article?edition=local#transport")!, page))
        #expect(!ScreenDescribe.sameDocument(URL(string: "https://example.org/article?edition=other#transport")!, page))
    }

    @Test func numberedTableOfContentsLabelsStillNeedAnExactTitle() {
        #expect(ScreenDescribe.sectionLabel("10 Транспорт", matches: "Транспорт"))
        #expect(ScreenDescribe.sectionLabel("10.1. Метрополитен", matches: "Метрополитен"))
        #expect(!ScreenDescribe.sectionLabel("10 Транспорт Алма-Аты", matches: "Транспорт"))
        #expect(!ScreenDescribe.sectionLabel("2026", matches: "2025"))
    }

    @Test func readingASpecificSectionParagraphKeepsTheRequestedScope() {
        let request = "Прочитай первый абзац раздела «Транспорт» на этой странице"
        #expect(ScreenDescribe.paragraphSection(request) == "Транспорт")
        #expect(!ScreenDescribe.wantsExactRead(request))
        #expect(ScreenDescribe.prompt(for: request).contains("Прочитай только этот абзац"))
    }

    @Test func resultPaginationKeepsTheQueryAndMovesForward() {
        let current = URL(string: "https://en.wikipedia.org/w/index.php?title=Special:Search&search=solar%20energy")!
        let next = URL(string: "https://en.wikipedia.org/w/index.php?title=Special:Search&search=solar+energy&offset=20")!
        #expect(MonseeRoute.resolve("Следующая страница результатов", replay: false) == .action)
        #expect(SpokenTask.nextPageLabels("Следующая страница результатов и открой сайт").isEmpty)
        #expect(ScreenDescribe.isNextSearchPage(next, after: current))
        #expect(!ScreenDescribe.isNextSearchPage(current, after: next))
        #expect(!ScreenDescribe.isNextSearchPage(URL(string: "https://en.wikipedia.org/w/index.php?search=wind&offset=20")!,
                                               after: current))
        #expect(!ScreenDescribe.isNextSearchPage(URL(string: "https://example.org/w/index.php?search=solar+energy&offset=20")!,
                                               after: current))
        #expect(!ScreenDescribe.isNextSearchPage(URL(string: "https://en.wikipedia.org/wiki/Results?search=solar+energy&offset=20")!,
                                               after: current))
    }

    @Test func wikipediaPaginationRequiresTheDisplayedRangeAndMoreResults() throws {
        let page = URL(string: "https://en.wikipedia.org/w/index.php?title=Special%3ASearch&search=solar+energy")!
        let result = try #require(ScreenDescribe.nextWikipediaResults(after: page, range: "Results 1 – 20 of 26,227"))
        #expect(ScreenDescribe.isNextSearchPage(result, after: page))
        #expect(result.absoluteString.contains("offset=20"))
        #expect(result.absoluteString.contains("search=solar+energy"))
        #expect(ScreenDescribe.nextWikipediaResults(after: page, range: "Results 1 – 20 of 20") == nil)
        #expect(ScreenDescribe.nextWikipediaResults(after: page, range: "Results 21 – 40 of 200") == nil)
        #expect(ScreenDescribe.nextWikipediaResults(after: result, range: "Results 1 – 20 of 200") == nil)
    }

    @Test func navigationVerificationAcceptsBrowserQueryNormalization() {
        let expected = URL(string: "https://en.wikipedia.org/w/index.php?search=solar%20energy&offset=20")!
        let actual = URL(string: "https://en.wikipedia.org/w/index.php?offset=20&search=solar+energy")!
        #expect(ScreenDescribe.pageMatches(actual, expected))
        #expect(!ScreenDescribe.pageMatches(URL(string: "https://en.wikipedia.org/w/index.php?offset=40&search=solar+energy")!,
                                           expected))
    }

    @Test func remoteSectionLookupIsLimitedToPublicWikipediaArticles() throws {
        let article = try #require(URL(string: "https://ru.wikipedia.org/wiki/Алма-Ата#География"))
        #expect(ScreenDescribe.publicWikipediaArticle(article)?.fragment == nil)
        #expect(ScreenDescribe.publicWikipediaArticle(article)?.path == article.path)
        #expect(ScreenDescribe.publicWikipediaArticle(URL(string: "https://ru.wikipedia.org/wiki/Служебная:Вход")!) == nil)
        #expect(ScreenDescribe.publicWikipediaArticle(URL(string: "https://ru.wikipedia.org/wiki/Алма-Ата?token=private")!) == nil)
        #expect(ScreenDescribe.publicWikipediaArticle(URL(string: "https://example.org/wiki/Алма-Ата")!) == nil)
    }

    @Test func wikipediaParagraphBelongsToTheSelectedHeading() {
        let html = """
        <h2 id="География">География</h2><p>Этот абзац находится в другом разделе.</p>
        <div class="heading"><h2 id="Транспорт">Транспорт</h2></div>
        <div role="note">Ссылка на основную статью</div>
        <h3>Автобусы</h3><p>В городе действует <a href="/wiki/Bus">автобусная сеть</a>.<sup>[1]</sup></p>
        <h2><span class="mw-headline" id="Промышленность">Промышленность</span></h2>
        <h2 id="Культура">Культура</h2><p>Этот абзац не относится к промышленности.</p>
        """
        #expect(ScreenDescribe.wikipediaFirstParagraph(in: html, title: "Транспорт") == "В городе действует автобусная сеть.")
        #expect(ScreenDescribe.wikipediaFirstParagraph(in: html, title: "Промышленность") == nil)
        #expect(ScreenDescribe.wikipediaFirstParagraph(in: html, title: "Транспорт Алма-Аты") == nil)
    }

    @Test func ownSettingsCommandsUseTheLocalEntryPoint() {
        let id = UUID().uuidString
        let store = UserDefaults(suiteName: id)!
        defer { store.removePersistentDomain(forName: id) }
        let state = AppState(store: store, localOnly: true)
        state.voiceOn = false
        var opened = 0
        var closed = 0
        state.showMonseeSettings = { opened += 1 }
        state.closeMonseeSettings = { closed += 1 }
        state.ask("Открой настройки Monsee.", fromSpeech: true)
        state.ask("Close settings.")
        state.ask("Open Settings", replay: true)
        #expect(opened == 1)
        #expect(closed == 1)
        #expect(MonseeControl.resolve("Open Monsee") == .openPanel)
        #expect(MonseeControl.resolve("Открой настройки macOS") == nil)
        #expect(MonseeControl.resolve("Разреши доступ Monsee") == nil)
    }

    @Test func ownCommandsRequireTheWholeUserRequest() {
        #expect(MonseeControl.resolve("Выключи озвучивание.") == .speechOff)
        #expect(MonseeControl.resolve("Turn speech on.") == .speechOn)
        #expect(MonseeControl.resolve("Открой настройки и найди параметры микрофона") == nil)
        #expect(MonseeControl.resolve("Explain what close settings means") == nil)
        #expect(MonseeControl.resolve("Open Safari and turn speech off") == nil)
    }

    @Test func defaultsAndConsent() {
        let id = UUID().uuidString
        let preferences = UserDefaults(suiteName: id)!
        defer { preferences.removePersistentDomain(forName: id) }
        let state = AppState(store: preferences, localOnly: true)
        #expect(state.premiumEnabled)
        state.offerAdvice()
        #expect(!state.requestingAdvice)
        state.premiumEnabled = false
        let reopened = AppState(store: preferences, localOnly: true)
        #expect(!reopened.premiumEnabled)
        #expect(reopened.providerSpec == state.providerSpec)
        reopened.offerAdvice()
        #expect(!reopened.requestingAdvice)
    }

    @Test func disabledPremiumWithdrawsQuestion() {
        let id = UUID().uuidString
        let store = UserDefaults(suiteName: id)!
        defer { store.removePersistentDomain(forName: id) }
        let state = AppState(store: store, localOnly: true)
        state.voiceOn = false
        state.acceptDisclosure()
        state.offerAdvice()
        #expect(state.overlay.model.confirm != nil)
        state.premiumEnabled = false
        #expect(state.overlay.model.confirm == nil)
        #expect(!state.requestingAdvice)
    }

    @Test func ignoresOldConnection() {
        let id = UUID().uuidString
        let store = UserDefaults(suiteName: id)!
        defer { store.removePersistentDomain(forName: id) }
        let state = AppState(store: store, localOnly: true)
        state.voiceOn = false
        let old = ClientSession(config: SessionConfig())
        state.wire(old)
        state.session = ClientSession(config: SessionConfig())
        state.answer = "current"
        old.events.say("expired")
        #expect(state.answer == "current")
    }

    @Test func hybridConsentIsSeparateAndRevocable() {
        let storeID = UUID().uuidString
        let store = UserDefaults(suiteName: storeID)!
        defer { store.removePersistentDomain(forName: storeID) }
        let state = AppState(store: store, localOnly: true)
        #expect(state.premiumEnabled && !state.automaticPlanning)
        state.setAutomaticPlanning(true)
        let next = AppState(store: store, localOnly: true)
        #expect(next.automaticPlanning)
        next.premiumEnabled = false
        next.premiumEnabled = true
        #expect(!next.automaticPlanning)
        #expect(!AppState(store: store, localOnly: true).automaticPlanning)
    }

    @Test func requestWireAndDelayedFinal() throws {
        for _ in 0..<100 {
            let previous = UUID()
            let id = UUID()
            var current = MonseeRequest(id: id, session: "current", hybrid: true)
            func accept(_ event: TaskUpdated, session: String) -> Bool { current.accept(event, session: session) }
            var event = TaskUpdated(taskID: "7", state: "done", title: "same")
            event.request_id = previous.uuidString.lowercased()
            #expect(!accept(event, session: "current"))
            event.request_id = id.uuidString.lowercased()
            #expect(!accept(event, session: "old"))
            event.state = "active"
            #expect(accept(event, session: "current"))
            event.task_id = "8"
            #expect(!accept(event, session: "current"))
            event.task_id = "7"
            event.state = "stopped"
            let wire = try JSONEncoder().encode(event)
            let final = try JSONDecoder().decode(TaskUpdated.self, from: wire)
            #expect(accept(final, session: "current"))
            #expect(current.finished)
            #expect(!accept(final, session: "current"))
        }
        #expect(InputTextAppend(text: "test", replay: true, requestID: UUID(), hybrid: true).hybrid == nil)
        #expect(InputTextAppend(text: "test", hybrid: true).hybrid == nil)
        #expect(InputTextAppend(text: "test", spoken: true, requestID: UUID(), hybrid: true).hybrid == true)
    }

    @Test func publicQuestionOnly() {
        #expect(AdviceTopic.classify("прокрути секрет") == .scroll)
        #expect(AdviceTopic.classify("Открой загрузки") == .files)
        #expect(!AdviceTopic.classify("секрет").question.contains("секрет"))
        #expect(!MonseeNotice.message("Freefall cannot find its brain", russian: true).contains("Freefall"))
        #expect(MonseeNotice.message("Нужен доступ", russian: true) == "Нужен доступ")
    }

    @Test func cancelledWorkCannotStart() async {
        let session = MonseeSession()
        var writes = 0
        for _ in 0..<100 {
            session.start { writes += 1 }
            session.cancel()
        }
        await Task.yield()
        #expect(writes == 0)
    }
}
