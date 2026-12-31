import Foundation
import FreefallCore
import Testing
@testable import FreefallApp

@Suite struct ScreenDescribeRequestTests {
    @Test func spokenOpeningCorrectionKeepsOnlyTheFinalTarget() {
        #expect(SpokenTask.correctedOpening("Открой Safari… нет, Finder!") == "открой Finder!")
        #expect(SpokenTask.correctedOpening("Открой Сафари. Нет, открой файдер.").flatMap(SpokenTask.appToOpen) == "файдер")
        #expect(SpokenTask.correctedOpening("Open Safari, actually open Firefox") == "open Firefox")
        #expect(SpokenTask.correctedOpening("Открой Safari нет открой Загрузки") == "открой Загрузки")
        #expect(SpokenTask.correctedOpening("Открой Safari и прочитай страницу") == nil)
        #expect(SpokenTask.correctedOpening("Напиши «Открой Safari, нет, Finder»") == nil)
        #expect(SpokenTask.correctedOpening("Открой Safari, нет, отправь сообщение") == nil)
    }

    @Test func namingTheFeedIsAReadRequest() {
        #expect(ScreenDescribe.isReadRequest("Лесен, назови, какие видео есть в рекомендательной ленте."))
        #expect(ScreenDescribe.wantsList("назови, какие видео есть в рекомендательной ленте"))
        #expect(ScreenDescribe.wantsRussian("назови какие видео"))
    }

    @Test func aClickStaysAnAction() {
        #expect(!ScreenDescribe.isReadRequest("нажми на первое рекомендованное видео"))
        #expect(!ScreenDescribe.isReadRequest("click the first recommended video"))
        #expect(ScreenDescribe.isActionRequest("нажми на первое рекомендованное видео"))
        #expect(ScreenDescribe.isActionRequest("ты можешь нажать на третий контакт"))
        #expect(!ScreenDescribe.isReadRequest("Слушай, ты можешь нажать на третий контакт, который мне написал в дискорде."))
        #expect(ScreenDescribe.listClickIndex("нажать на третий контакт") == 3)
    }

    @Test func describeStillReadsTheScreen() {
        #expect(ScreenDescribe.isReadRequest("опиши, что происходит на экране"))
        #expect(!ScreenDescribe.wantsList("опиши, что происходит на экране"))
    }

    @Test func aFailedCommandUsesTheSameDescribePromptAndNamesTheObstacle() {
        let normal = ScreenDescribe.prompt(for: "Опиши экран")
        let failed = ScreenDescribe.prompt(for: ScreenDescribe.afterFailedCommand(russian: true))
        #expect(normal.contains("Коротко скажи, что сейчас на экране"))
        #expect(failed.contains("Коротко скажи, что сейчас на экране"))
        #expect(!normal.contains("Назови видимое препятствие"))
        #expect(failed.contains("Назови видимое препятствие"))
        #expect(!ScreenDescribe.wantsList(ScreenDescribe.afterFailedCommand(russian: true)))
        #expect(!ScreenDescribe.wantsExactRead(ScreenDescribe.afterFailedCommand(russian: true)))
    }

    @Test func failureDiagnosisDistinguishesPendingPermissionFromDenial() {
        let russian = ScreenDescribe.prompt(for: ScreenDescribe.afterFailedCommand(russian: true))
        let english = ScreenDescribe.prompt(for: ScreenDescribe.afterFailedCommand(russian: false))
        #expect(russian.contains("Ожидающий запрос ещё не означает отказ"))
        #expect(russian.contains("точно назови приложение и вид доступа"))
        #expect(english.contains("A pending prompt does not mean access was denied"))
        #expect(english.contains("only if they are legible"))
        #expect(!ScreenDescribe.prompt(for: "Describe this screen").contains("permission prompt"))
    }

    @Test func aListPromptAsksForEveryVisibleItem() {
        let prompt = ScreenDescribe.prompt(for: "назови какие видео в ленте")
        #expect(prompt.contains("назови все пункты") || prompt.contains("Назови все пункты") || prompt.contains("по одному в строке"))
        #expect(prompt.contains("по-русски"))
        #expect(ScreenDescribe.tokenLimit(for: "назови какие видео") == ScreenDescribe.listTokens)
    }

    @Test func aRepeatedListIsCutAfterTheFirstPass() {
        let once = """
        - Among Us 3D
        - Minecraft Speedrunner
        - Dream Finale
        - DeepSeek
        """
        let repeated = once + "\n" + once + "\n" + once
        #expect(ScreenDescribe.repeatsLines(repeated))
        #expect(ScreenDescribe.uniqueLines(repeated) == once)
    }

    @Test func aRepeatedSpokenSentenceIsCutBeforeItIsSaidAgain() {
        let once = "На экране открыт Discord, слева список людей."
        let repeated = once + " " + once + " " + once
        #expect(ScreenDescribe.repeatsPhrase(repeated))
        #expect(ScreenDescribe.uniqueSentences(repeated) == once)
        #expect(ScreenDescribe.alreadySaid(once, spoken: once))
        #expect(!ScreenDescribe.repeatsPhrase(once))
    }

    @Test func recommendationCardsKeepTitleAndAuthor() {
        func line(_ text: String, y: Int, h: Int = 16) -> ScreenText {
            ScreenText(text: text, rect: [1100, y, 160, h], confidence: 0.9)
        }
        let lines = [
            line("Все видео", y: 10),
            line("Автор: No Text To Speech", y: 32),
            line("Minecraft Speedrunner", y: 70, h: 18),
            line("VS 6 Hunters FINALE", y: 90, h: 18),
            line("REMATCH", y: 110, h: 18),
            line("HIMOTCH •", y: 132, h: 14),
            line("1,4 млн просмотров", y: 150, h: 12),
            line("18:00", y: 80, h: 12),
            line("Самая быстрорастущая", y: 190, h: 18),
            line("страна региона", y: 210, h: 18),
            line("Поиск •", y: 232, h: 14),
            line("4 млн просмотров", y: 250, h: 12),
        ]
        let items = ScreenDescribe.feedItems(lines)
        #expect(items.count == 2)
        #expect(items[0].title.contains("Minecraft Speedrunner"))
        #expect(items[0].title.contains("REMATCH"))
        #expect(items[0].author == "HIMOTCH")
        #expect(items[1].title.contains("быстрорастущая"))
        #expect(items[1].author == "Поиск")
        let answer = ScreenDescribe.feedAnswer(lines: lines, imageWidth: 1280, russian: true) ?? ""
        #expect(answer.contains("HIMOTCH"))
        #expect(!answer.contains("No Text To Speech"))
        #expect(answer.contains("Поиск"))
    }

    @Test func aMisreadLineIsReplacedWithTheScreenText() {
        let lines = [ScreenText(text: "Самая быстрорастущая страна региона", rect: [10, 10, 200, 16], confidence: 0.9)]
        let fixed = ScreenDescribe.groundAnswer("Самая быстрая реакция страна региона.", lines: lines)
        #expect(fixed.contains("быстрорастущая"))
        #expect(!fixed.contains("быстрая реакция"))
    }

    @Test func readingAnyScreenUsesTheRecognizedText() {
        #expect(ScreenDescribe.wantsExactRead("прочитай комментарии"))
        #expect(ScreenDescribe.wantsExactRead("назови какие видео в рекомендательной ленте"))
        #expect(ScreenDescribe.isReadRequest("какие контакты"))
        let lines = [
            ScreenText(text: "Первый комментарий", rect: [40, 80, 80, 12], confidence: 0.9),
            ScreenText(text: "Второй комментарий", rect: [40, 110, 80, 12], confidence: 0.9),
            ScreenText(text: "Третий комментарий", rect: [40, 140, 80, 12], confidence: 0.9),
        ]
        let answer = ScreenDescribe.ocrReadingAnswer(lines: lines, request: "прочитай комментарии", imageWidth: 1200, imageHeight: 800, russian: true) ?? ""
        #expect(answer.contains("Первый комментарий"))
        #expect(answer.contains("Третий комментарий"))
    }

    @Test func namingLeftContactsIgnoresTheMenuBar() {
        let lines = [
            ScreenText(text: "Discord", rect: [20, 8, 60, 16], confidence: 0.9),
            ScreenText(text: "Edit View", rect: [90, 8, 70, 16], confidence: 0.9),
            ScreenText(text: "Aidar", rect: [140, 220, 50, 16], confidence: 0.9),
            ScreenText(text: "mima v komnate", rect: [140, 240, 90, 12], confidence: 0.9),
            ScreenText(text: "Tostan", rect: [140, 280, 50, 16], confidence: 0.9),
            ScreenText(text: "Gyarados", rect: [140, 320, 70, 16], confidence: 0.9),
            ScreenText(text: "Сообщение справа", rect: [700, 220, 120, 16], confidence: 0.9),
        ]
        let answer = ScreenDescribe.ocrReadingAnswer(
            lines: lines,
            request: "назови контакты слева",
            imageWidth: 1200,
            imageHeight: 800,
            russian: true
        ) ?? ""
        #expect(answer.contains("Aidar"))
        #expect(answer.contains("Tostan"))
        #expect(answer.contains("Gyarados"))
        #expect(!answer.contains("Discord"))
        #expect(!answer.contains("Edit View"))
        #expect(!answer.contains("mima v komnate"))
        #expect(!answer.contains("Сообщение справа"))
    }

    @Test func contactsAreFoundEvenWhenTheQuestionDoesNotNameASide() {
        let lines = [
            ScreenText(text: "Discord", rect: [20, 8, 60, 16], confidence: 0.9),
            ScreenText(text: "Aidar", rect: [140, 220, 50, 16], confidence: 0.9),
            ScreenText(text: "Tostan", rect: [140, 280, 50, 16], confidence: 0.9),
            ScreenText(text: "Gyarados", rect: [140, 320, 70, 16], confidence: 0.9),
            ScreenText(text: "Сообщение в чате про встречу", rect: [620, 220, 220, 16], confidence: 0.9),
            ScreenText(text: "Второй длинный текст сообщения", rect: [620, 260, 220, 16], confidence: 0.9),
        ]
        let answer = ScreenDescribe.answerFromScreen(
            lines: lines,
            request: "назови контакты",
            imageWidth: 1200,
            imageHeight: 800,
            russian: true
        ) ?? ""
        #expect(answer.contains("Aidar"))
        #expect(answer.contains("Gyarados"))
        #expect(!answer.contains("Сообщение в чате"))
        #expect(!answer.contains("Discord"))
    }

    @Test func videosAreFoundEvenWhenTheQuestionDoesNotSayRight() {
        let lines = [
            ScreenText(text: "Текущий ролик на странице", rect: [280, 120, 240, 20], confidence: 0.9),
            ScreenText(text: "Minecraft Speedrunner", rect: [1040, 70, 160, 18], confidence: 0.9),
            ScreenText(text: "HIMOTCH •", rect: [1040, 96, 80, 14], confidence: 0.9),
            ScreenText(text: "1,4 млн просмотров", rect: [1040, 114, 120, 12], confidence: 0.9),
            ScreenText(text: "Самая быстрорастущая страна", rect: [1040, 170, 180, 18], confidence: 0.9),
            ScreenText(text: "Поиск •", rect: [1040, 196, 70, 14], confidence: 0.9),
            ScreenText(text: "4 млн просмотров", rect: [1040, 214, 110, 12], confidence: 0.9),
        ]
        let answer = ScreenDescribe.answerFromScreen(
            lines: lines,
            request: "назови видео",
            imageWidth: 1280,
            imageHeight: 800,
            russian: true
        ) ?? ""
        #expect(answer.contains("Minecraft Speedrunner"))
        #expect(answer.contains("HIMOTCH"))
        #expect(answer.contains("быстрорастущая"))
        #expect(!answer.contains("Текущий ролик"))
    }

    @Test func commentsAreReadFromTheLongerTextBlock() {
        let lines = [
            ScreenText(text: "Aidar", rect: [80, 180, 50, 16], confidence: 0.9),
            ScreenText(text: "Tostan", rect: [80, 220, 50, 16], confidence: 0.9),
            ScreenText(text: "Gyarados", rect: [80, 260, 70, 16], confidence: 0.9),
            ScreenText(text: "Первый комментарий про ролик", rect: [420, 180, 220, 16], confidence: 0.9),
            ScreenText(text: "Второй комментарий длиннее первого", rect: [420, 220, 240, 16], confidence: 0.9),
            ScreenText(text: "Третий комментарий тоже на экране", rect: [420, 260, 230, 16], confidence: 0.9),
        ]
        let answer = ScreenDescribe.answerFromScreen(
            lines: lines,
            request: "прочитай комментарии",
            imageWidth: 1200,
            imageHeight: 800,
            russian: true
        ) ?? ""
        #expect(answer.contains("Первый комментарий"))
        #expect(answer.contains("Третий комментарий"))
        #expect(!answer.contains("Aidar"))
    }

    @Test func theThirdListRowIsTheClickTarget() {
        let lines = [
            ScreenText(text: "Найти или начать беседу", rect: [70, 40, 140, 16], confidence: 0.9),
            ScreenText(text: "Друзья", rect: [40, 80, 60, 16], confidence: 0.9),
            ScreenText(text: "Магазин", rect: [40, 110, 60, 16], confidence: 0.9),
            ScreenText(text: "Задания", rect: [28, 140, 60, 16], confidence: 0.9),
            ScreenText(text: "Aidar", rect: [62, 180, 50, 16], confidence: 0.9),
            ScreenText(text: "скелетон", rect: [62, 220, 70, 16], confidence: 0.9),
            ScreenText(text: "Tostan", rect: [62, 260, 50, 16], confidence: 0.9),
            ScreenText(text: "Gyarados", rect: [62, 300, 70, 16], confidence: 0.9),
            ScreenText(text: "VikvL", rect: [62, 340, 50, 16], confidence: 0.9),
            ScreenText(text: "Сообщение в чате", rect: [520, 200, 140, 16], confidence: 0.9),
        ]
        let target = ScreenLayout.listTarget(
            lines: lines,
            request: "нажать на третий контакт",
            width: 1200,
            height: 800,
            index: 3
        )
        #expect(target?.text == "Tostan")
        let fifth = ScreenLayout.listTarget(
            lines: lines,
            request: "нажми на пятый контакт",
            width: 1200,
            height: 800,
            index: 5
        )
        #expect(fifth?.text == "VikvL")
        #expect(fifth?.text != "Задания")
    }

    @Test func tightlySpacedNamesRemainSeparateRows() {
        let names = ["Hazel", "Aster", "Clover", "Ivy"]
        let heading = ScreenText(text: "Contact list", rect: [70, 49, 160, 30], confidence: 0.9)
        let lines = [heading] + names.enumerated().map { index, name in
            ScreenText(text: name, rect: [72, 100 + index * 24, 65, 18], confidence: 0.9)
        }
        let target = ScreenLayout.listTarget(lines: lines, request: "Выбери третий контакт слева",
                                             width: 1280, height: 800, index: 3)
        #expect(target?.text == "Clover")
        #expect(target?.y == 157)
    }

    @Test func aStatusLineAndAnIconDoNotShiftTheFifthName() {
        let lines = [
            ScreenText(text: "Друзья", rect: [145, 178, 74, 22], confidence: 0.9),
            ScreenText(text: "Магазин", rect: [148, 275, 85, 22], confidence: 0.9),
            ScreenText(text: "Задания", rect: [141, 327, 89, 18], confidence: 0.9),
            ScreenText(text: "Aidar", rect: [163, 430, 80, 18], confidence: 0.9),
            ScreenText(text: "Сообщение справа", rect: [625, 420, 140, 18], confidence: 0.9),
            ScreenText(text: "Участвует в звонке", rect: [163, 453, 145, 12], confidence: 0.9),
            ScreenText(text: "RR", rect: [18, 472, 52, 26], confidence: 0.9),
            ScreenText(text: "скелетон", rect: [163, 501, 85, 16], confidence: 0.9),
            ScreenText(text: "Tostan", rect: [163, 550, 66, 18], confidence: 0.9),
            ScreenText(text: "Gyarados", rect: [163, 601, 85, 23], confidence: 0.9),
            ScreenText(text: "VikvL", rect: [163, 657, 48, 18], confidence: 0.9),
            ScreenText(text: "Someone of the Cosmos", rect: [163, 713, 215, 18], confidence: 0.9),
        ]
        let fifth = ScreenLayout.listTarget(
            lines: lines,
            request: "нажми на пятый контакт",
            width: 2560,
            height: 1654,
            index: 5
        )
        #expect(fifth?.text == "VikvL")
        let scaled = ScreenLayout.scale(fifth!, fromWidth: 2560, fromHeight: 1654, toWidth: 1280, toHeight: 827)
        #expect(scaled.x == fifth!.x / 2)
        #expect(scaled.y == fifth!.y / 2)
    }

    @Test func shortCommandsStayOffTheModel() {
        #expect(SpokenTask.direct("прокрути вниз") == .scrollDown)
        #expect(SpokenTask.direct("вернись назад") == .back)
        #expect(SpokenTask.direct("открой загрузки") == .downloads)
        #expect(SpokenTask.direct("открой документы") == .folder("Documents"))
        #expect(SpokenTask.appToOpen("открой историю этой статьи") == "историю этой статьи")
        #expect(ScreenDescribe.isPageRead("прочитай эту страницу"))
        #expect(ScreenDescribe.wantsRecentEdits("Открой историю этой статьи, найди два последних изменения и скажи, что изменилось"))
        #expect(SpokenTask.direct("закрой окно") == .closeWindow)
        #expect(SpokenTask.direct("повтори ответ") == .repeatAnswer)
        #expect(SpokenTask.direct("переведи выделенный текст") == .translate)
        #expect(SpokenTask.direct("что изменилось на экране") == .whatChanged)
        #expect(SpokenTask.direct("повтори что написано в загрузках") == nil)
        #expect(SpokenTask.direct("открой загрузки и покажи последний файл") == nil)
        #expect(SpokenTask.appToOpen("вчера в дискорде писали про встречу") == nil)
        #expect(SpokenTask.browser("открой браузер и найди рецепт борща") != .openBrowser)
    }

    @Test func explicitNamedContactAndNearLabels() {
        #expect(MonseeRoute.resolve("Монси, выбери её", replay: false) == .action)
        #expect(SpokenTask.refersToContact("select him"))
        #expect(!SpokenTask.refersToContact("выбери его и напиши"))
        #expect(SpokenTask.namedContact("выбери контакт Дима Волков") == "Дима Волков")
        #expect(SpokenTask.namedContact("выбери контакт «Дима Соколов»") == "Дима Соколов")
        #expect(SpokenTask.namedContact("Click \"Дима Волков\"") == nil)
        #expect(MonseeRoute.resolve("выбери контакт Дима", replay: false) == .action)
        #expect(MonseeRoute.resolve("Монси, выбери контакт", replay: false) == .action)
        #expect(!SpokenTask.needsContactName("выбери следующий контакт"))
        #expect(SpokenTask.nearbyLabel("дима волков", to: "дима волкоф"))
        #expect(SpokenTask.nearbyLabel("дима волков", to: "дима воклов"))
        #expect(SpokenTask.nearbyLabel("дима волков", to: "дма волков"))
        #expect(!SpokenTask.nearbyLabel("дима волков", to: "дима соколов"))
        #expect(!SpokenTask.nearbyLabel("дим", to: "тим"))
    }

    @Test func exactLabelIsUsedAcrossApps() {
        let lines = [
            ScreenText(text: "Найти или начать беседу", rect: [40, 40, 220, 18], confidence: 0.9),
            ScreenText(text: "Личные сообщения", rect: [40, 180, 160, 18], confidence: 0.9),
            ScreenText(text: "Someone of the Cosmos", rect: [80, 420, 180, 16], confidence: 0.9),
        ]
        let target = ScreenLayout.exactTarget(
            lines: lines,
            label: "личные сообщения",
            width: 1200,
            height: 800
        )
        #expect(target?.text == "Личные сообщения")
        #expect(SpokenTask.appToOpen("Слушай, открой дискорд.") == "дискорд")
        #expect(SpokenTask.appToOpen("Слушай, открой телеграм.") == "телеграм")
        #expect(SpokenTask.appToOpen("Слушай, открой личные сообщения в дискорде.") == "дискорде")
        #expect(SpokenTask.namedSection("Открой личные сообщения в дискорде")?.label == "личные сообщения")
        #expect(SpokenTask.similarLabel("Direct Messages", to: "direct"))
        #expect(SpokenTask.similarLabel("Личные сообщения", to: "личные"))
        #expect(SpokenTask.namedSection("Открой личные сообщения в Discord и напиши привет") == nil)
    }

    @Test func aPartialOrUnclearNameDoesNotClickASearchField() {
        let lines = [
            ScreenText(text: "Найти или начать беседу", rect: [40, 40, 220, 18], confidence: 0.9),
            ScreenText(text: "Someone of the Cosmos", rect: [80, 420, 180, 16], confidence: 0.9),
        ]
        let target = ScreenLayout.exactTarget(
            lines: lines,
            label: "Cosmos",
            width: 1200,
            height: 800
        )
        #expect(target == nil)
        #expect(SpokenTask.appToOpen("открой дискорд и найди контакт") == nil)
    }

    @Test func aNamedMemberBeatsTheAppName() {
        let lines = [
            ScreenText(text: "Discord", rect: [20, 8, 60, 16], confidence: 0.9),
            ScreenText(text: "Someone of the Cosmos", rect: [80, 420, 180, 16], confidence: 0.9),
        ]
        let target = ScreenLayout.exactTarget(
            lines: lines,
            label: "Someone of the Cosmos",
            width: 1200,
            height: 800
        )
        #expect(target?.text == "Someone of the Cosmos")
    }

    @Test func duplicateLinksAreAmbiguous() {
        let lines = [
            ScreenText(text: "Canva", rect: [40, 40, 50, 16], confidence: 0.9),
            ScreenText(text: "Canva", rect: [80, 700, 60, 16], confidence: 0.9),
            ScreenText(text: "Почта", rect: [200, 700, 50, 16], confidence: 0.9),
        ]
        let target = ScreenLayout.exactTarget(
            lines: lines,
            label: "Canva",
            width: 1200,
            height: 800
        )
        #expect(target == nil)
    }

    @Test func conversationalSearchEntryKeepsTheUserOnThePage() {
        #expect(SpokenTask.mayEditPageSearch("Видишь поисковое окно, ты можешь в нём вести кедровый сад."))
        #expect(SpokenTask.mayEditPageSearch("Можешь написать кедровый сад там, где поисковая строка?"))
        #expect(SpokenTask.mayEditPageSearch("Could you put northern ridge in this page’s search input?"))
        #expect(SpokenTask.pageSearchEntry("Введи в поле поиска atlas.") == "atlas")
        #expect(SpokenTask.pageSearchEntry("Can you type atlas into the search box?") == "atlas")
        #expect(SpokenTask.mayEditPageSearch("В рабочем окне поиск наверху. Добавь туда кедровый сад."))
        #expect(!SpokenTask.mayEditPageSearch("Загугли кедровый сад."))
        #expect(SpokenTask.pageSearchEntry("Введи atlas в поле поиска и нажми Enter.") == nil)
        #expect(SpokenTask.validatedPageSearchText("Atlas", in: "Напиши Atlas в поле поиска.") == "Atlas")
        #expect(SpokenTask.validatedPageSearchText("atlas", in: "Напиши Atlas в поле поиска.") == nil)
    }

    @Test func browserSearchAndLinkAreRecognized() {
        #expect(SpokenTask.browser("Слушай, открой браузер.") == .openBrowser)
        #expect(SpokenTask.browser("загугли «Еноты и лес»") == .search("Еноты и лес"))
        #expect(SpokenTask.browser("открой окно браузера и загугли что-нибудь про енотов") == nil)
        #expect(SpokenTask.browser("https://e-course.auc.edu.kz") == .openURL("https://e-course.auc.edu.kz"))
        #expect(SpokenTask.failure(note: "Task stopped: command failed or denied", steps: ["Opened Safari"], russian: true).contains("Не получилось"))
    }

    @Test(arguments: [
        "Explain https://example.com", "Do not open https://example.com",
        "Open https://example.com then download the first file", "Summarize https://example.com and https://example.org",
        "Search for a browser and open the third link", "Open a browser file after reading it",
        "open browser with the saved profile", "Расскажи, как загуглить рецепт", "Открой https://a:b@example.com",
    ])
    func browserDoesNotStealLongRequests(_ request: String) {
        #expect(SpokenTask.browser(request) == nil)
    }

    @Test(arguments: [
        "open https://example.org/3", "Click the first row and then confirm", "Open the third file",
        "Do not choose the first contact", "Search for the fourth contact", "click \"first row\"",
        "нажми третий пункт списка и напиши сообщение", "сохрани файл № 2",
    ])
    func ordinalsOnlyClickAnExplicitRow(_ request: String) {
        #expect(ScreenDescribe.listClickIndex(request) == nil)
    }

    @Test(arguments: [
        ("click the first row", 1), ("choose last contact", -1), ("выбери 2 строку", 2),
        ("нажать на третий пункт списка", 3), ("выбери пятый чат справа", 5),
        ("select ninth entry on the left", 9),
    ])
    func numberedRowsAreDeterministic(_ request: String, _ index: Int) {
        #expect(ScreenDescribe.listClickIndex(request) == index)
    }

    @Test(arguments: [
        ("click \"A & B\"", "A & B"), ("нажми кнопку «Отмена»", "Отмена"),
        ("Click Search", "Search"), ("open \"Safari\" and click \"Help\"", "Help"),
        ("открой «Finder» и выбери «Список»", "Список"),
        ("Выбери контакт «Orchid»", "Orchid"),
        ("Открой раздел «Архив» в «Почта»", "Архив"),
    ])
    func literalLabelsKeepTheirText(_ request: String, _ expected: String) {
        #expect(SpokenTask.namedClick(request) == expected)
    }

    @Test(arguments: [
        "Describe the click target", "Don’t click Save", "Click here", "select first",
        "Click Save and close the window", "Нажми «Отмена», затем закрой окно",
        "Open \"Safari\" and click \"Help\", then click Continue",
    ])
    func noLocalClickForAmbiguousOrCompoundRequests(_ request: String) {
        #expect(SpokenTask.namedClick(request) == nil)
    }

    @Test func searchEscapesSeparators() {
        let result = SpokenTask.searchURL("C++ & A=B #tag")
        #expect(result?.contains("C%2B%2B") == true)
        #expect(result.flatMap { URLComponents(string: $0)?.queryItems?.first?.value } == "C++ & A=B #tag")
    }
}
