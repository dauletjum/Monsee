import Darwin
import Foundation
import IOKit
import IOKit.serial

/// Reads newline-delimited commands from an Arduino Uno over USB.
final class HardwareController {
    enum Command: String {
        case describe = "S4"
        case talk = "S8"
        case repeatAnswer = "S12"
        case stop = "S16"
    }

    enum Status: Equatable {
        case disconnected
        case connected
        case unavailable
        case multipleDevices
    }

    private let queue = DispatchQueue(label: "monsee.hardware.serial")
    private var timer: DispatchSourceTimer?
    private var reader: DispatchSourceRead?
    private var descriptor: Int32 = -1
    private var path: String?
    private var buffer = [UInt8]()
    private var discarding = false
    private let onStatus: (Status) -> Void
    private let onCommand: (Command) -> Void
    private let discover: () -> [String]

    init(discover: @escaping () -> [String] = HardwareController.arduinoPorts,
         onStatus: @escaping (Status) -> Void, onCommand: @escaping (Command) -> Void) {
        self.discover = discover
        self.onStatus = onStatus
        self.onCommand = onCommand
    }

    func start() {
        queue.async {
            guard self.timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: .seconds(2))
            timer.setEventHandler { [weak self] in self?.reconcile() }
            self.timer = timer
            timer.resume()
        }
    }

    func shutdown() {
        queue.sync {
            timer?.cancel()
            timer = nil
            disconnect()
        }
    }

    private func publish(_ status: Status) {
        DispatchQueue.main.async { self.onStatus(status) }
    }

    private func reconcile() {
        let ports = discover()
        if ports.count != 1 {
            disconnect()
            publish(ports.isEmpty ? .disconnected : .multipleDevices)
            return
        }
        let selected = ports[0]
        if selected == path, descriptor >= 0 { return }
        disconnect()
        let fd = open(selected, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { publish(.unavailable); return }
        var options = termios()
        guard tcgetattr(fd, &options) == 0 else { close(fd); publish(.unavailable); return }
        cfmakeraw(&options)
        cfsetspeed(&options, speed_t(B9600))
        options.c_cflag |= tcflag_t(CLOCAL | CREAD)
        guard tcsetattr(fd, TCSANOW, &options) == 0 else { close(fd); publish(.unavailable); return }
        descriptor = fd
        path = selected
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.readAvailable() }
        reader = source
        source.resume()
        publish(.connected)
    }

    private func disconnect() {
        reader?.cancel()
        reader = nil
        if descriptor >= 0 { close(descriptor) }
        descriptor = -1
        path = nil
        buffer.removeAll()
        discarding = false
    }

    private func readAvailable() {
        var bytes = [UInt8](repeating: 0, count: 256)
        while descriptor >= 0 {
            let count = read(descriptor, &bytes, bytes.count)
            if count > 0 {
                for byte in bytes.prefix(count) {
                    if byte == 10 || byte == 13 {
                        if !discarding, let line = String(bytes: buffer, encoding: .utf8),
                           let command = Command(rawValue: line) {
                            DispatchQueue.main.async { self.onCommand(command) }
                        }
                        buffer.removeAll()
                        discarding = false
                    } else if !discarding {
                        if buffer.count >= 32 { buffer.removeAll(); discarding = true }
                        else { buffer.append(byte) }
                    }
                }
            } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                disconnect()
                publish(.disconnected)
                return
            } else if errno == EINTR {
                continue
            } else {
                return
            }
        }
    }

    static func arduinoPorts() -> [String] {
        guard let matching = IOServiceMatching(kIOSerialBSDServiceValue) else { return [] }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var ports: [String] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let path = IORegistryEntryCreateCFProperty(service, kIOCalloutDeviceKey as CFString,
                                                              kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
                  let vendor = IORegistryEntrySearchCFProperty(service, kIOServicePlane, "idVendor" as CFString,
                                                               kCFAllocatorDefault,
                                                               IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? NSNumber,
                  let product = IORegistryEntrySearchCFProperty(service, kIOServicePlane, "idProduct" as CFString,
                                                                kCFAllocatorDefault,
                                                                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? NSNumber,
                  [0x2341, 0x2a03].contains(vendor.intValue),
                  [0x0043, 0x0001].contains(product.intValue) else { continue }
            ports.append(path)
        }
        return ports.sorted()
    }
}
