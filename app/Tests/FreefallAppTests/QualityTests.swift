import Foundation
import FreefallCore
import Testing
@testable import FreefallApp

@Suite struct QualityTests {
    @Test func groundingPreservesCriticalTokens() {
        let line = ScreenText(text: "Сегодня заказ оплачен полностью", rect: [1, 2, 120, 16], confidence: 0.95)
        for raw in ["Сегодня заказ не оплачен полностью.", "Сегодня заказ оплачен 1500 полностью."] {
            #expect(ScreenDescribe.groundAnswer(raw, lines: [line]) == raw)
        }
        #expect(ScreenDescribe.uniqueSentences("Баланс 15.75 сом. Открыто окно.") == "Баланс 15.75 сом. Открыто окно.")
    }

    @Test func onlyWholeFolderRequests() {
        #expect(SpokenTask.direct("Покажи скачанные файлы") == .downloads)
        #expect(SpokenTask.direct("Мне нужна папка со скачанными документами") == .downloads)
        #expect(SpokenTask.direct("Show me my downloads") == .downloads)
        #expect(SpokenTask.direct("Покажи скачанные файлы и удали первый") == nil)
        #expect(SpokenTask.direct("Напиши «Покажи скачанные файлы»") == nil)
    }

    @Test func fileReplacementInvalidatesEvidence() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("example.pdf")
        try Data([1]).write(to: file)
        let id = try #require(FileJobs.Identity(file))
        let found = try #require(try FileJobs.latestPDF(in: dir))
        #expect(FileJobs.sameResource(found, file))
        try Data([2]).write(to: file, options: .atomic)
        #expect(FileJobs.Identity(file) != id)
    }
}
