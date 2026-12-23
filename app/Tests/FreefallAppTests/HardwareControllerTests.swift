import Darwin
import Foundation
import Testing
@testable import FreefallApp

@Suite(.serialized)
struct HardwareControllerTests {
    @MainActor
    @Test func readsCommandsAndReconnectsWithoutReplayingPartialInput() async throws {
        var master: Int32 = -1
        var slave: Int32 = -1
        var name = [CChar](repeating: 0, count: 1024)
        #expect(openpty(&master, &slave, &name, nil, nil) == 0)
        defer { close(master); close(slave) }
        let path = String(cString: name)
        let lock = NSLock()
        var present = true
        var commands: [HardwareController.Command] = []
        var statuses: [HardwareController.Status] = []
        let controller = HardwareController(discover: {
            lock.lock()
            defer { lock.unlock() }
            return present ? [path] : []
        }, onStatus: { statuses.append($0) }, onCommand: { commands.append($0) })
        controller.start()
        defer { controller.shutdown() }

        func wait(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<80 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return condition()
        }
        #expect(await wait { statuses.contains(.connected) })
        func send(_ text: String) {
            let bytes = Array(text.utf8)
            _ = bytes.withUnsafeBytes { write(master, $0.baseAddress, bytes.count) }
        }
        send("S4\r\nS8\nS12\nS16\nS160\n")
        #expect(await wait { commands.count == 4 })
        #expect(commands == [.describe, .talk, .repeatAnswer, .stop])
        send("S1")
        try? await Task.sleep(for: .milliseconds(150))
        lock.lock()
        present = false
        lock.unlock()
        #expect(await wait { statuses.last == .disconnected })
        lock.lock()
        present = true
        lock.unlock()
        #expect(await wait { statuses.last == .connected })
        send("6\nS4\n")
        #expect(await wait { commands.count == 5 })
        #expect(commands.last == .describe)
        #expect(commands.filter { $0 == .stop }.count == 1)
    }
}
