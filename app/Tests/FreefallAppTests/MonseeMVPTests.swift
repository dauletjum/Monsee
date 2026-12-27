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
