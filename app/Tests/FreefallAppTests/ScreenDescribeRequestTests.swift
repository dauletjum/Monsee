import FreefallCore
import Testing
@testable import FreefallApp

@Suite struct ScreenDescribeRequestTests {
    @Test func namingTheFeedIsAReadRequest() {
        #expect(ScreenDescribe.isReadRequest("Лесен, назови, какие видео есть в рекомендательной ленте."))
        #expect(ScreenDescribe.wantsList("назови, какие видео есть в рекомендательной ленте"))
        #expect(ScreenDescribe.wantsRussian("назови какие видео"))
    }

    @Test func aClickStaysAnAction() {
        #expect(!ScreenDescribe.isReadRequest("нажми на первое рекомендованное видео"))
        #expect(!ScreenDescribe.isReadRequest("click the first recommended video"))
        #expect(ScreenDescribe.isActionRequest("нажми на первое рекомендованное видео"))
    }

    @Test func describeStillReadsTheScreen() {
        #expect(ScreenDescribe.isReadRequest("опиши, что происходит на экране"))
        #expect(!ScreenDescribe.wantsList("опиши, что происходит на экране"))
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
        #expect(!ScreenDescribe.wantsExactRead("назови какие видео в рекомендательной ленте"))
        let lines = [
            ScreenText(text: "Первый комментарий", rect: [1, 1, 80, 12], confidence: 0.9),
            ScreenText(text: "Второй комментарий", rect: [1, 20, 80, 12], confidence: 0.9),
            ScreenText(text: "Третий комментарий", rect: [1, 40, 80, 12], confidence: 0.9),
        ]
        let answer = ScreenDescribe.ocrReadingAnswer(lines: lines, russian: true) ?? ""
        #expect(answer.contains("Первый комментарий"))
        #expect(answer.contains("Третий комментарий"))
    }
}
