import ApplicationServices
import Foundation
import FreefallClient

/// Read one focused document in AX order. Never join unrelated controls or
/// choose a long sidebar label simply because it is the largest text node.
enum DocumentReader {
    static func paragraphs(in window: AXNode, count: Int) -> String? {
        guard count > 0, let bounds = window.frame, !bounds.isEmpty else { return nil }
        let end = ContinuousClock.now + .milliseconds(800)
        var seen = Set<AXUIElement>()
        var pending = [window]
        var body: [String] = []
        var editor: String?
        while let node = pending.popLast(), seen.count < 400, ContinuousClock.now < end, !Task.isCancelled {
            guard seen.insert(node.element).inserted, !node.isSecure else { continue }
            let role = node.role
            if ["AXToolbar", "AXMenu", "AXButton", "AXTabGroup", "AXOutline", "AXTextField"].contains(role) { continue }
            if role == "AXTextArea" || role == "AXStaticText" {
                guard let rect = node.frame, bounds.intersects(rect), !rect.isEmpty,
                      let value = node.value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { continue }
                if role == "AXTextArea" {
                    if node.attr(kAXFocusedAttribute) as? Bool == true { editor = value; break }
                    if editor == nil || value.count > (editor?.count ?? 0) { editor = value }
                } else if value.count >= 40 && body.count < count { body.append(value) }
                continue
            }
            pending.append(contentsOf: node.children.reversed())
        }
        let paragraphs = (editor ?? body.joined(separator: "\n")).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(count)
        return paragraphs.isEmpty ? nil : paragraphs.joined(separator: " ")
    }
}
