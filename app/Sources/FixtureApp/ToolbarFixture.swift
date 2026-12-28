import AppKit

final class ToolbarFixture: NSObject, NSToolbarDelegate {
    private let status = NSTextField(labelWithString: "No toolbar click")
    private let tools = (1...10).map { NSToolbarItem.Identifier("Tool \($0)") }
    private weak var window: NSWindow?
    private var clicks = 0

    func install(in window: NSWindow) {
        self.window = window
        window.title = "Monsee toolbar fixture"
        window.setContentSize(NSSize(width: 870, height: 250))
        if let frame = NSScreen.main?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: frame.minX + 20, y: frame.minY + 32))
        }
        let content = NSView()
        let reorder = NSButton(title: "Reorder toolbar", target: self, action: #selector(reorderTools))
        let resize = NSButton(title: "Resize toolbar window", target: self, action: #selector(resizeWindow))
        for (view, frame) in [(status, NSRect(x: 24, y: 140, width: 330, height: 33)),
                              (reorder, NSRect(x: 24, y: 80, width: 200, height: 34)),
                              (resize, NSRect(x: 230, y: 80, width: 200, height: 34))] {
            view.frame = frame
            content.addSubview(view)
        }
        window.contentView = content
        let bar = NSToolbar(identifier: "MonseeFixtureToolbar")
        bar.delegate = self
        bar.displayMode = .iconOnly
        window.toolbar = bar
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { tools }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { tools }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = identifier.rawValue
        let button = NSButton(title: identifier.rawValue, target: self, action: #selector(pick(_:)))
        button.setAccessibilityIdentifier(identifier.rawValue)
        button.frame = NSRect(x: 0, y: 0, width: 58, height: 29)
        item.view = button
        return item
    }

    @objc private func pick(_ button: NSButton) {
        clicks += 1
        status.stringValue = "Selected \(button.title), click \(clicks)"
    }

    @objc private func reorderTools() {
        guard let toolbar = window?.toolbar else { return }
        toolbar.removeItem(at: 0)
        toolbar.insertItem(withItemIdentifier: tools[0], at: 2)
        status.stringValue = "Toolbar reordered"
    }

    @objc private func resizeWindow() {
        window?.setContentSize(NSSize(width: 890, height: 320))
        status.stringValue = "Toolbar window resized"
    }
}
