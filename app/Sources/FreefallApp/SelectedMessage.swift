import ApplicationServices
import CryptoKit
import Foundation
import FreefallClient
import FreefallCore

struct SelectedMessage: Sendable {
    let text: String
    let receipt: Receipt

    enum Source: Sendable { case selection, latestVisible }

    static func read(pid: pid_t, source: Source) -> Self? {
        switch source {
        case .selection: return read(pid: pid)
        case .latestVisible: return latestVisible(pid: pid)
        }
    }

    /// Read only an identified message body in the conversation timeline.
    /// The last loaded row can be offscreen. Leave it alone in that case.
    private static func latestVisible(pid: pid_t) -> Self? {
        let app = AXNode.application(pid: pid)
        AXUIElementSetMessagingTimeout(app.element, 0.15)
        guard let process = ProcessIdentity.of(pid),
              let raw = app.attr(kAXFocusedWindowAttribute) ?? app.attr(kAXMainWindowAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let window = AXNode(raw as! AXUIElement)
        func domID(_ node: AXNode) -> String {
            node.string("AXDOMIdentifier") ?? node.identifier
        }
        guard let frame = window.frame, !frame.isEmpty else { return nil }
        if let timeline = window.first(maxNodes: 550, where: { domID($0) == "chat-messages" }),
           !timeline.isSecure,
           let identified = identifiedLatest(pid: pid, process: process, window: window, frame: frame,
                                             timeline: timeline, domID: domID) {
            return identified
        }
        return genericLatest(pid: pid, process: process, window: window, frame: frame)
    }

    private static func identifiedLatest(
        pid: pid_t, process: ProcessIdentity, window: AXNode, frame: CGRect,
        timeline: AXNode, domID: (AXNode) -> String
    ) -> Self? {
        guard let viewport = clippedViewport(timeline: timeline, frame: frame) else { return nil }
        let rows = timeline.children
        guard rows.count <= 350,
              let row = rows.reversed().first(where: { domID($0).hasPrefix("chat-messages-") }),
              !row.isSecure else { return nil }
        let rowID = domID(row)
        let body: AXNode
        if let content = row.first(maxNodes: 80, where: { domID($0).hasPrefix("message-content-") }) {
            body = content
        } else {
            // WebKit may expose a plain message as one text leaf without its span.
            let children = row.children
            guard children.count == 1, let text = children.first, text.role == "AXStaticText" else { return nil }
            body = text
        }
        return receipt(pid: pid, process: process, window: window, body: body, viewport: viewport, rowID: rowID, author: author(in: row))
    }

    /// Last visible message in a chat that has a composer and a message list,
    /// without depending on one site's markup.
    private static func genericLatest(
        pid: pid_t, process: ProcessIdentity, window: AXNode, frame: CGRect
    ) -> Self? {
        guard window.first(maxNodes: 400, where: { $0.role == "AXTextArea" && !$0.isSecure }) != nil else { return nil }
        let timeline = window.first(maxNodes: 550, where: {
            ["AXList", "AXOutline"].contains($0.role) && $0.children.count >= 1 && !$0.isSecure
        }) ?? window.first(maxNodes: 550, where: { $0.role == "AXScrollArea" && !$0.isSecure })?
            .first(maxNodes: 400, where: { ["AXList", "AXOutline"].contains($0.role) && $0.children.count >= 1 && !$0.isSecure })
        guard let timeline, let viewport = clippedViewport(timeline: timeline, frame: frame) else { return nil }
        let rows = timeline.children
        guard rows.count <= 350 else { return nil }
        for row in rows.reversed() where !row.isSecure {
            let body = ["AXList", "AXOutline"].contains(row.role) ? (row.children.last ?? row) : row
            guard let bodyFrame = body.frame, !bodyFrame.isEmpty,
                  viewport.contains(CGPoint(x: bodyFrame.midX, y: bodyFrame.midY)) else { continue }
            if let found = receipt(pid: pid, process: process, window: window, body: body, viewport: viewport,
                                   rowID: body.identifier.isEmpty ? body.role : body.identifier, author: author(in: row)) {
                return found
            }
        }
        return nil
    }

    // Only explicitly attributed names count. A link or the first line
    // of the message may be unrelated to the sender.
    private static func author(in row: AXNode) -> String? {
        var pending = [row]
        for _ in 0..<48 {
            guard let node = pending.popLast() else { break }
            guard !node.isSecure, !node.isText else { continue }
            let key = (node.string("AXDOMIdentifier") ?? node.identifier).lowercased()
            if ["message-username", "message-author", "sender-name", "author-name"].contains(where: {
                key == $0 || key.hasPrefix($0 + "-")
            }) {
                if let name = [node.value, node.title, node.label].compactMap({ $0 })
                    .first(where: { !$0.isEmpty && $0.count <= 100 && !$0.contains("\n") }) { return name }
            }
            pending.append(contentsOf: node.children.reversed())
        }
        return nil
    }

    private static func clippedViewport(timeline: AXNode, frame: CGRect) -> CGRect? {
        var viewport = frame
        var parent = timeline.parent
        for _ in 0..<24 {
            guard let node = parent else { break }
            guard !node.isSecure else { return nil }
            if ["AXWebArea", "AXScrollArea"].contains(node.role), let clip = node.frame {
                viewport = viewport.intersection(clip)
            }
            parent = node.parent
        }
        guard parent == nil, !viewport.isEmpty, !viewport.isNull else { return nil }
        return viewport
    }

    private static func receipt(
        pid: pid_t, process: ProcessIdentity, window: AXNode, body: AXNode, viewport: CGRect, rowID: String, author: String?
    ) -> Self? {
        guard !body.isSecure, let bodyFrame = body.frame, !bodyFrame.isEmpty,
              viewport.contains(CGPoint(x: bodyFrame.midX, y: bodyFrame.midY)) else { return nil }
        var pending = [body]
        var visits = 0
        var parts: [String] = []
        while let node = pending.popLast() {
            visits += 1
            guard visits <= 80 else { return nil }
            if node.isSecure || node.isText { continue }
            if node.role == "AXStaticText" {
                if let text = [node.value, node.title, node.label].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
                    parts.append(text)
                }
            } else {
                pending.append(contentsOf: node.children.reversed())
            }
        }
        let bodyText = parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bodyText.isEmpty, bodyText.utf8.count <= 8_000 else { return nil }
        let text = author.flatMap { bodyText.hasPrefix($0) ? nil : $0 + ". " + bodyText } ?? bodyText
        let key = "latest|\(pid)|\(CFHash(window.element))|\(rowID)|\(text)"
        let fingerprint = SHA256.hash(data: Data(key.utf8)).description
        return Self(text: text, receipt: Receipt(process: process, window: window.element, fingerprint: fingerprint))
    }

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
