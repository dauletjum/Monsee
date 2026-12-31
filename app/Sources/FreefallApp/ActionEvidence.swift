import ApplicationServices
import Foundation
import FreefallClient
import FreefallCore

/// Evidence is scoped to one command. It is never stored with task history.
struct ActionEvidence: @unchecked Sendable {
    let process: ProcessIdentity
    let window: AXUIElement
    let address: URL?
    let scrollBar: AXUIElement?
    let offset: Double?

    enum PageEntry { case entered, unavailable, unverified }

    /// Only a unique visible search field inside the active web document.
    /// No clicks, pasted keys, address bar, or form submission.
    static func enterPageSearch(_ text: String, in process: ProcessIdentity, frontmost: pid_t) -> PageEntry {
        let pid = process.pid
        func targetInScope() -> Bool {
            (frontmost == pid || frontmost == getpid()) && ProcessIdentity.of(pid) == process
                && [frontmost, pid].contains(Apps.frontmostPID ?? 0)
        }
        guard targetInScope(),
              let window = focused(pid), let bounds = window.frame,
              let page = window.first(maxNodes: 350, where: { $0.role == "AXWebArea" && $0.frame?.intersects(bounds) == true }),
              let address = ScreenDescribe.pageURL(window: window), let pageFrame = page.frame else { return .unavailable }
        let visible = pageFrame.intersection(bounds)
        var fields: [AXNode] = []
        AXUIElementSetMessagingTimeout(page.element, 0.12)
        var pending: [AXNode]
        let walk: Bool
        switch SecureFieldMask.searchTextFields(page.element, visibleOnly: true) {
        case .value(let results) where !results.isEmpty:
            pending = results.map(AXNode.init)
            walk = false
        case .failed:
            return .unavailable
        default:
            pending = [page]
            walk = true
        }
        var visited = 0
        let deadline = ProcessInfo.processInfo.systemUptime + 0.6
        while let node = pending.popLast() {
            guard visited < 400, ProcessInfo.processInfo.systemUptime < deadline, !Task.isCancelled else { return .unavailable }
            visited += 1
            AXUIElementSetMessagingTimeout(node.element, 0.10)
            let role = node.role
            if node.isSecure { continue }
            if AXNode.textRoles.contains(role), node.enabled, let frame = node.frame,
               frame.width > 0, frame.height > 0, visible.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                let names = [node.title, node.label, node.string(kAXPlaceholderValueAttribute) ?? ""]
                    .map(SpokenTask.labelKey)
                if role == "AXSearchField" || node.subrole == "AXSearchField"
                    || names.contains(where: { $0 == "search" || $0.hasPrefix("search ") || $0 == "поиск" || $0.hasPrefix("поиск ") }) {
                    fields.append(node)
                    if fields.count > 1 { return .unavailable }
                }
            }
            if walk { pending.append(contentsOf: node.children.reversed()) }
        }
        func samePage() -> Bool {
            guard !Task.isCancelled, targetInScope(),
                  let current = focused(pid), CFEqual(window.element, current.element),
                  let currentPage = current.first(maxNodes: 350, where: { $0.role == "AXWebArea" && $0.frame?.intersects(bounds) == true }),
                  CFEqual(page.element, currentPage.element) else { return false }
            return ScreenDescribe.pageURL(window: current) == address
        }
        guard let field = fields.first, !field.isSecure, field.enabled,
              field.isSettable(kAXValueAttribute), samePage() else { return .unavailable }
        if field.value == text { return .entered }
        guard field.set(kAXFocusedAttribute, kCFBooleanTrue), samePage(), !field.isSecure else { return .unavailable }
        guard field.set(kAXValueAttribute, text as CFString) else { return .unverified }
        for _ in 0..<8 {
            guard samePage() else { return .unverified }
            if field.value == text { return .entered }
            Thread.sleep(forTimeInterval: 0.025)
        }
        return .unverified
    }

    static func capture(pid: pid_t, job: SpokenTask.Direct) -> Self? {
        guard let process = ProcessIdentity.of(pid), let window = focused(pid), !window.isSecure else { return nil }
        var bar: AXNode?
        if job == .scrollDown || job == .scrollUp, let bounds = window.frame {
            var hit = AXNode.application(pid: pid).element(at: CGPoint(x: bounds.midX, y: bounds.midY))
            for _ in 0..<16 {
                guard let node = hit, !node.isSecure else { break }
                if let value = node.attr(kAXVerticalScrollBarAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() {
                    bar = AXNode(value as! AXUIElement)
                    break
                }
                hit = node.parent
            }
        }
        return Self(process: process, window: window.element,
                    address: job == .back ? ScreenDescribe.pageURL(window: window) : nil,
                    scrollBar: bar?.element, offset: bar?.numberValue)
    }

    static func focused(_ pid: pid_t) -> AXNode? {
        let app = AXNode.application(pid: pid)
        AXUIElementSetMessagingTimeout(app.element, 0.12)
        guard let raw = app.attr(kAXFocusedWindowAttribute) ?? app.attr(kAXMainWindowAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return AXNode(raw as! AXUIElement)
    }

    func current() -> Bool {
        guard ProcessIdentity.of(process.pid) == process, let focused = Self.focused(process.pid) else { return false }
        return CFEqual(window, focused.element)
    }

    func confirmed(_ job: SpokenTask.Direct) -> Bool {
        let pid = process.pid
        if job == .closeWindow {
            guard ProcessIdentity.of(pid) == process else { return false }
            let app = AXNode.application(pid: pid)
            AXUIElementSetMessagingTimeout(app.element, 0.12)
            guard let windows = app.attr(kAXWindowsAttribute) as? [AXUIElement] else { return false }
            return !windows.contains { CFEqual($0, window) }
        }
        guard current() else { return false }
        if job == .back {
            guard let address, let next = ScreenDescribe.pageURL(window: AXNode(window)) else { return false }
            return address != next
        }
        guard let scrollBar, let offset, let now = AXNode(scrollBar).numberValue else { return false }
        return job == .scrollDown ? now > offset : now < offset
    }
}

private extension AXNode {
    var numberValue: Double? { (attr(kAXValueAttribute) as? NSNumber)?.doubleValue }
}
