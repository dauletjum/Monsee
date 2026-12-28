import AppKit
import ApplicationServices
import CryptoKit
import FreefallCore

public enum TextEditUndoResult: Equatable, Sendable {
    case restored, unavailable, changed, unverified
}

/// One receipt, confined to the session's input queue. Document text is read
/// locally for verification and is never included in events or the receipt.
final class TextEditUndo {
    struct Position {
        let process: ProcessIdentity
        let window: AXUIElement
        let field: AXNode
        let text: String
        let selection: NSRange

        func sameField(as other: Self) -> Bool {
            process == other.process && CFEqual(window, other.window) && CFEqual(field.element, other.field.element)
        }
    }

    private struct Receipt {
        let process: ProcessIdentity
        let window: AXUIElement
        let field: AXUIElement
        let originalDigest: SHA256.Digest
        let insertedDigest: SHA256.Digest
        let insertion: NSRange
    }

    private var receipt: Receipt?

    func capture(for command: Command, mode: InputMode, allowedPID: pid_t?) -> (Position, String)? {
        let text: String
        switch command {
        case .type(let value), .typeElement(_, let value): text = value
        default: return nil
        }
        guard mode == .drive else { return nil }
        receipt = nil
        guard !text.isEmpty, let position = position(allowedPID: allowedPID),
              position.selection.length == 0,
              Range(position.selection, in: position.text) != nil else { return nil }
        return (position, text)
    }

    func record(_ capture: (Position, String)?, stillCurrent: () -> Bool) {
        guard let (before, text) = capture, let range = Range(before.selection, in: before.text) else { return }
        let expected = hash(before.text.replacingCharacters(in: range, with: text))
        let length = text.utf16.count
        let deadline = ProcessInfo.processInfo.systemUptime + 0.30
        while stillCurrent(), ProcessInfo.processInfo.systemUptime < deadline {
            guard let after = position(allowedPID: before.process.pid), before.sameField(as: after) else { return }
            if after.selection == NSRange(location: before.selection.location + length, length: 0),
               hash(after.text) == expected {
                receipt = Receipt(process: before.process, window: before.window, field: before.field.element,
                                  originalDigest: hash(before.text), insertedDigest: expected,
                                  insertion: NSRange(location: before.selection.location, length: length))
                return
            }
            Thread.sleep(forTimeInterval: 0.025)
        }
    }

    func restore(using executor: Executor, allowedPID: pid_t?, stillCurrent: @escaping () -> Bool) -> TextEditUndoResult {
        guard let saved = receipt else { return .unavailable }
        receipt = nil
        guard stillCurrent(), let now = position(allowedPID: allowedPID),
              now.process == saved.process, CFEqual(now.window, saved.window), CFEqual(now.field.element, saved.field),
              hash(now.text) == saved.insertedDigest,
              now.selection == NSRange(location: NSMaxRange(saved.insertion), length: 0) else { return .changed }
        guard executor.held.isEmpty, stillCurrent(),
              let insertedRange = Range(saved.insertion, in: now.text) else { return .unverified }
        let field = Executor.AXTextField(now.field)
        var held = HeldState()
        guard let events = try? EventPlanner.plan(.press(keys: ["delete"]), mapping: nil, held: &held) else {
            return .unverified
        }
        executor.injected.begin()
        defer { executor.injected.end() }
        do {
            if !field.setRange(saved.insertion) {
                guard let selectLeft = try? EventPlanner.plan(.press(keys: ["shift", "left"]), mapping: nil, held: &held) else {
                    return .unverified
                }
                for _ in now.text[insertedRange] {
                    try executor.postAll(selectLeft, to: .process(saved.process.pid), beforeKey: {
                        guard stillCurrent(), let position = self.position(allowedPID: allowedPID) else { return false }
                        return now.sameField(as: position) && self.hash(position.text) == saved.insertedDigest &&
                            position.selection.location >= saved.insertion.location &&
                            NSMaxRange(position.selection) == NSMaxRange(saved.insertion)
                    })
                }
            }
            try executor.postAll(events, to: .process(saved.process.pid), beforeKey: {
                guard stillCurrent(), let selected = self.position(allowedPID: allowedPID) else { return false }
                return now.sameField(as: selected) && self.hash(selected.text) == saved.insertedDigest &&
                    selected.selection == saved.insertion
            })
        } catch { return .unverified }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.30
        while stillCurrent(), ProcessInfo.processInfo.systemUptime < deadline {
            guard let result = position(allowedPID: allowedPID), now.sameField(as: result) else { return .unverified }
            if hash(result.text) == saved.originalDigest { return .restored }
            Thread.sleep(forTimeInterval: 0.025)
        }
        return .unverified
    }

    private func hash(_ text: String) -> SHA256.Digest { SHA256.hash(data: Data(text.utf8)) }

    private func position(allowedPID: pid_t?) -> Position? {
        guard let pid = Apps.frontmostPID, allowedPID == nil || allowedPID == pid,
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.TextEdit",
              let process = ProcessIdentity.of(pid) else { return nil }
        let app = AXNode.application(pid: pid)
        AXUIElementSetMessagingTimeout(app.element, 0.15)
        guard let field = app.focused, field.pid == pid, field.role == "AXTextArea", !field.isSecure,
              let window = app.attr(kAXFocusedWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID(),
              let fieldWindow = field.attr(kAXWindowAttribute), CFEqual(window, fieldWindow),
              let count = field.attr(kAXNumberOfCharactersAttribute) as? NSNumber, count.intValue <= 100_000,
              let text = field.value, let selection = Executor.AXTextField(field).readRange() else { return nil }
        return Position(process: process, window: window as! AXUIElement, field: field, text: text, selection: selection)
    }
}
