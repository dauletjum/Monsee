import Foundation
import Testing
@testable import FreefallApp

@Suite struct ScreenWatchTests {
    @Test func finishedDownloadsIgnorePartialAndHiddenFiles() {
        let names = [".DS_Store", "movie.mp4", "movie.mp4.download", "page.crdownload", "notes.txt"]
        #expect(ScreenWatch.completedDownloads(in: names) == ["movie.mp4", "notes.txt"])
        #expect(ScreenWatch.newlyCompleted(previous: ["notes.txt"], current: ["movie.mp4", "notes.txt"]) == ["movie.mp4"])
        #expect(ScreenWatch.wantsObservation("Скажи, когда закончится загрузка"))
        #expect(ScreenWatch.wantsObservation("Уведоми меня, когда файл скачается"))
        #expect(!ScreenWatch.wantsObservation("открой загрузки"))
    }

    @Test func copiedFilesAreNotAnnouncedAsDownloads() {
        let finished = ScreenWatch.newlyFinishedDownloads(
            previousCompleted: ["notes.txt"],
            previousIncomplete: [],
            currentNames: ["notes.txt", "copied.txt"],
            looksDownloaded: { _ in false }
        )
        #expect(finished.isEmpty)
        let afterDownload = ScreenWatch.newlyFinishedDownloads(
            previousCompleted: ["notes.txt"],
            previousIncomplete: ["report.pdf.download"],
            currentNames: ["notes.txt", "report.pdf"],
            looksDownloaded: { _ in false }
        )
        #expect(afterDownload == ["report.pdf"])
    }

    @Test func savePanelsStaySilentAndErrorsAreNamed() {
        let save = ScreenWatch.DialogSighting(
            pid: 1, title: "Save", message: "Save as", buttons: ["Cancel", "Save"],
            hasTextField: true, hasFileBrowser: true, role: "AXDialog", subrole: "AXDialog"
        )
        #expect(!ScreenWatch.isImportantDialog(save))
        #expect(ScreenWatch.dialogAnnouncement(save, russian: true) == nil)

        let error = ScreenWatch.DialogSighting(
            pid: 2, title: "", message: "Тестовая ошибка наблюдения", buttons: ["OK"],
            hasTextField: false, hasFileBrowser: false, role: "AXDialog", subrole: ""
        )
        #expect(ScreenWatch.isImportantDialog(error))
        #expect(ScreenWatch.dialogAnnouncement(error, russian: true) == "Ошибка: Тестовая ошибка наблюдения")

        let overlay = ScreenWatch.DialogSighting(
            pid: 3, title: "Pointer", message: "Grok Build is using Monsee", buttons: ["Stop"],
            hasTextField: false, hasFileBrowser: false, role: "AXWindow", subrole: "AXSystemDialog"
        )
        #expect(!ScreenWatch.isImportantDialog(overlay))
        #expect(ScreenWatch.dialogAnnouncement(overlay, russian: true) == nil)
    }
}
