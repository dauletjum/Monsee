import Darwin
import Foundation

/// Background observation: finished downloads, error dialogs and new messages.
/// Pixel motion, the pointer and animation are ignored.
enum ScreenWatch {
    static let incompleteSuffixes = [".download", ".crdownload", ".part", ".tmp"]
    static let filePanelButtons: Set<String> = [
        "save", "open", "print", "export", "choose", "replace",
        "сохранить", "открыть", "печать", "экспорт", "выбрать", "заменить",
    ]
    static let errorHints = [
        "ошибк", "сбой", "не удалось", "невозможно", "отказ", "предупрежд",
        "error", "fail", "cannot", "can't", "couldn't", "unable", "warning", "denied",
    ]
    static let alertButtons: Set<String> = [
        "ok", "cancel", "close", "yes", "no", "allow", "don't allow", "dont allow",
        "continue", "retry", "delete", "don't save", "dont save", "done",
        "ок", "отмена", "закрыть", "да", "нет", "разрешить", "запретить",
        "продолжить", "повторить", "удалить", "не сохранять", "готово",
    ]

    struct DialogSighting: Equatable {
        var pid: pid_t
        var title: String
        var message: String
        var buttons: [String]
        var hasTextField: Bool
        var hasFileBrowser: Bool
        var role: String
        var subrole: String

        var spokenText: String {
            let text = message.isEmpty ? title : message
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    static func isIncompleteDownload(_ name: String) -> Bool {
        let lower = name.lowercased()
        return incompleteSuffixes.contains { lower.hasSuffix($0) }
    }

    static func completedDownloads(in names: [String]) -> [String] {
        names.filter { name in
            !name.hasPrefix(".") && !isIncompleteDownload(name)
        }.sorted()
    }

    static func incompleteDownloads(in names: [String]) -> [String] {
        names.filter { !$0.hasPrefix(".") && isIncompleteDownload($0) }.sorted()
    }

    static func finishedName(fromIncomplete name: String) -> String? {
        let lower = name.lowercased()
        for suffix in incompleteSuffixes where lower.hasSuffix(suffix) {
            let finished = String(name.dropLast(suffix.count))
            return finished.isEmpty ? nil : finished
        }
        return nil
    }

    static func newlyCompleted(previous: Set<String>, current: [String]) -> [String] {
        current.filter { !previous.contains($0) }
    }

    /// A finished download is a new file that followed an incomplete download,
    /// or a new file that just arrived from the network. A copied local file
    /// stays silent.
    static func newlyFinishedDownloads(
        previousCompleted: Set<String>,
        previousIncomplete: Set<String>,
        currentNames: [String],
        looksDownloaded: (String) -> Bool
    ) -> [String] {
        let currentCompleted = completedDownloads(in: currentNames)
        let currentIncomplete = Set(incompleteDownloads(in: currentNames))
        let appeared = newlyCompleted(previous: previousCompleted, current: currentCompleted)
        let vanishedIncomplete = previousIncomplete.subtracting(currentIncomplete)
        let finishedFromIncomplete = Set(vanishedIncomplete.compactMap(finishedName(fromIncomplete:)))
        return appeared.filter { name in
            finishedFromIncomplete.contains(name)
                || previousIncomplete.contains(where: { finishedName(fromIncomplete: $0) == name })
                || (looksDownloaded(name) && !vanishedIncomplete.isEmpty)
        }
    }

    static func looksDownloaded(_ url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) >= 0
        }
    }

    static func isFilePanel(_ dialog: DialogSighting) -> Bool {
        let buttons = Set(dialog.buttons.map { $0.lowercased() })
        if !buttons.isDisjoint(with: filePanelButtons) { return true }
        let title = dialog.title.lowercased()
        if ["save", "open", "print", "export", "сохранить", "открыть", "печать"].contains(where: { title.contains($0) }) {
            return true
        }
        return dialog.hasTextField && dialog.hasFileBrowser
    }

    static func isImportantDialog(_ dialog: DialogSighting) -> Bool {
        let dialogRole = dialog.role == "AXDialog" || dialog.subrole == "AXDialog"
            || dialog.role == "AXSheet" || dialog.subrole == "AXSystemDialog"
            || dialog.role == "AXSystemDialog"
        guard dialogRole, !dialog.spokenText.isEmpty, !isFilePanel(dialog) else { return false }
        let buttons = Set(dialog.buttons.map { $0.lowercased() })
        return !buttons.isDisjoint(with: alertButtons)
    }

    static func looksLikeError(_ text: String) -> Bool {
        let lower = text.lowercased()
        return errorHints.contains { lower.contains($0) }
    }

    static func dialogAnnouncement(_ dialog: DialogSighting, russian: Bool) -> String? {
        guard isImportantDialog(dialog) else { return nil }
        let text = dialog.spokenText
        if looksLikeError(text) || looksLikeError(dialog.title) {
            return russian ? "Ошибка: \(text)" : "Error: \(text)"
        }
        return russian ? "Важное окно: \(text)" : "Important window: \(text)"
    }

    static func downloadKey(_ name: String) -> String { "download|\(name)" }
    static func dialogKey(pid: pid_t, title: String) -> String { "dialog|\(pid)|\(title)" }
    static func messageKey(pid: pid_t, text: String) -> String { "message|\(pid)|\(text)" }

    static func wantsObservation(_ text: String) -> Bool {
        let phrase = SpokenTask.bare(text)
        return [
            "скажи когда закончится загрузка", "скажи когда скачается файл",
            "уведоми меня когда файл скачается", "уведоми когда закончится загрузка",
            "tell me when the download finishes", "notify me when the file downloads",
        ].contains(phrase)
    }
}
