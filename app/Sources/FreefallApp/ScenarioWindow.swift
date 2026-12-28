import AppKit
import ApplicationServices
import FreefallClient
import FreefallCore

/// Runtime-only evidence. A saved routine names an app, while each run
/// asks permission to close one freshly identified and still-focused window.
struct ScenarioWindow {
    private let process: ProcessIdentity
    private let window: AXUIElement
    private let button: AXUIElement
    private let document: String?
    private let edited: Bool?
    let title: String

    static func capture(_ pid: pid_t) -> Self? {
        guard AXPermission.trusted, let process = ProcessIdentity.of(pid),
              let window = focusedWindow(pid), window.subrole == "AXStandardWindow",
              !window.title.isEmpty,
              let button = closeButton(window), button.enabled else { return nil }
        return Self(process: process, window: window.element, button: button.element,
                    document: window.string(kAXDocumentAttribute), edited: window.attr("AXEdited") as? Bool,
                    title: window.title)
    }

    func isCurrent(activePID: pid_t?) -> Bool {
        guard activePID == process.pid, ProcessIdentity.of(process.pid) == process,
              let focused = Self.focusedWindow(process.pid), CFEqual(focused.element, window),
              focused.title == title, focused.string(kAXDocumentAttribute) == document,
              (focused.attr("AXEdited") as? Bool) == edited, let currentButton = Self.closeButton(focused),
              currentButton.enabled, CFEqual(currentButton.element, button) else { return false }
        return true
    }

    func closeIfCurrent(activePID: pid_t?) -> Bool {
        isCurrent(activePID: activePID) && AXNode(button).perform(kAXPressAction)
    }

    func isClosed() -> Bool {
        guard ProcessIdentity.of(process.pid) == process else { return true }
        let app = AXNode.application(pid: process.pid)
        guard let windows = app.attr(kAXWindowsAttribute) as? [AXUIElement] else { return false }
        return !windows.contains { CFEqual($0, window) }
    }

    private static func focusedWindow(_ pid: pid_t) -> AXNode? {
        let app = AXNode.application(pid: pid)
        AXUIElementSetMessagingTimeout(app.element, 0.15)
        return node(from: app.attr(kAXFocusedWindowAttribute))
    }

    private static func closeButton(_ window: AXNode) -> AXNode? {
        node(from: window.attr(kAXCloseButtonAttribute))
    }

    private static func node(from value: CFTypeRef?) -> AXNode? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return AXNode(value as! AXUIElement)
    }
}
