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
