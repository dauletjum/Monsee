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
}
