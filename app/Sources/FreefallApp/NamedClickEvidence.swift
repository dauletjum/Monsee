import AppKit
import ApplicationServices
import FreefallClient

/// Live Accessibility evidence for a resolved click. Never stored in the profile.
struct NamedClickEvidence: @unchecked Sendable {
    private let element: AXUIElement
    private let role: String
    private let label: String
    private let frame: CGRect
    let address: URL?

    init(node: AXNode, role: String, label: String, frame: CGRect) {
        element = node.element
        self.role = role
        self.label = SpokenTask.labelKey(label)
        self.frame = frame
        address = Self.link(of: node, role: role)
    }

    func press() -> Bool {
        AXNode(element).perform(kAXPressAction)
    }

    func isCurrent(in window: AXNode?) -> Bool {
        guard let window else { return false }
        let node = AXNode(element)
        guard node.role == role, node.enabled, node.frame == frame,
              Self.names(of: node, role: role).contains(where: { SpokenTask.labelKey($0) == label }),
              Self.link(of: node, role: role) == address else { return false }

        // The app's hit test checks the element at this exact point even inside a
        // window whose native identifier stayed the same during a layout change.
        let center = CGPoint(x: frame.midX, y: frame.midY)
        var hit = AXNode.application(pid: window.pid).element(at: center)
        for _ in 0..<10 {
            guard let candidate = hit else { return false }
            if CFEqual(candidate.element, element) { return true }
            hit = candidate.parent
        }
        return false
    }

    static func names(of node: AXNode, role: String) -> [String] {
        // The first visible text can omit a link's Accessibility status suffix.
        let visibleTitle = role == "AXLink" ? node.first(maxNodes: 12, where: {
            $0.role == "AXStaticText" && $0.frame.map { !$0.isEmpty } == true
        }) : nil
        let visibleName = visibleTitle.flatMap { $0.value ?? ($0.title.isEmpty ? nil : $0.title) }
        return [node.title, node.label, node.value ?? "", visibleName ?? ""].filter { !$0.isEmpty }
    }

    private static func link(of node: AXNode, role: String) -> URL? {
        guard role == "AXLink" else { return nil }
        let link = node.attr(kAXURLAttribute)
        return (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
    }
}
