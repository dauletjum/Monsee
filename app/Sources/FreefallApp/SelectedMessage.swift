import ApplicationServices
import CryptoKit
import Foundation
import FreefallClient
import FreefallCore

struct SelectedMessage: Sendable {
    let text: String
    let receipt: Receipt

    struct Receipt: @unchecked Sendable {
        let process: ProcessIdentity
        let window: AXUIElement
        let fingerprint: String

        func matches(_ other: Self) -> Bool {
            process == other.process
                && CFEqual(window, other.window)
                && fingerprint == other.fingerprint
        }
    }

    static func read(pid: pid_t) -> Self? {
        let app = AXNode.application(pid: pid)
        AXUIElementSetMessagingTimeout(app.element, 0.15)
        guard let process = ProcessIdentity.of(pid), let focus = app.focused,
              focus.pid == pid,
              let window = app.attr(kAXFocusedWindowAttribute) ?? app.attr(kAXMainWindowAttribute),
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }

        var ancestor: AXNode? = focus
        for _ in 0..<16 {
            guard let node = ancestor else { break }
            guard !node.isSecure else { return nil }
            ancestor = node.parent
        }
        guard ancestor == nil,
              let selected = focus.string(kAXSelectedTextAttribute),
              selected.utf8.count <= 8_000 else { return nil }
        let text = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let windowElement = window as! AXUIElement
        let range = focus.attr(kAXSelectedTextRangeAttribute)
        var selection = CFRange()
        if let range, CFGetTypeID(range) == AXValueGetTypeID() {
            AXValueGetValue(range as! AXValue, .cfRange, &selection)
        }
        let key = "\(pid)|\(CFHash(windowElement))|\(CFHash(focus.element))|\(selection.location)|\(selection.length)|\(text)"
        let fingerprint = SHA256.hash(data: Data(key.utf8)).description
        return Self(text: text, receipt: Receipt(process: process, window: windowElement, fingerprint: fingerprint))
    }
}
