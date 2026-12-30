import AppKit
import Foundation

/// Local Finder jobs that should not wait for the planner.
enum FileJobs {
    struct Identity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let birth: Int
        let nanos: Int

        init?(_ url: URL, directory: Bool = false) {
            var info = stat()
            guard lstat(url.path, &info) == 0,
                  info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG) else { return nil }
            device = info.st_dev
            inode = info.st_ino
            birth = info.st_birthtimespec.tv_sec
            nanos = info.st_birthtimespec.tv_nsec
        }
    }

    static func latestPDF(in folder: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]) throws -> URL? {
        let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        var latest: (URL, Date)?
        for url in files where url.pathExtension.lowercased() == "pdf" {
            try Task.checkCancellation()
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let date = values.addedToDirectoryDate ?? values.contentModificationDate else { continue }
            if date > (latest?.1 ?? .distantPast) { latest = (url, date) }
        }
        return latest?.0
    }

    static func visibleDocument(_ url: URL, pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &raw) == .success,
              let window = raw, CFGetTypeID(window) == AXUIElementGetTypeID(),
              AXUIElementCopyAttributeValue(window as! AXUIElement, kAXDocumentAttribute as CFString, &raw) == .success,
              let path = raw as? String, let document = URL(string: path), document.isFileURL else { return false }
        return sameResource(document, url)
    }

    static func sameResource(_ first: URL, _ second: URL) -> Bool {
        for directory in [false, true] {
            if let expected = Identity(second, directory: directory) {
                return Identity(first, directory: directory) == expected
            }
        }
        return false
    }

    static func rename(_ source: URL, to name: String) throws -> URL {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), trimmed != ".", trimmed != ".." else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let destinationName = source.pathExtension.isEmpty || trimmed.contains(".")
            ? trimmed
            : trimmed + "." + source.pathExtension
        let destination = source.deletingLastPathComponent().appendingPathComponent(destinationName)
        try FileManager.default.moveItem(at: source, to: destination)
        return destination
    }

    static func createFolder(_ name: String, in parent: URL, moving file: URL?) throws -> URL {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), trimmed != ".", trimmed != ".." else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let folder = parent.appendingPathComponent(trimmed, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        if let file {
            try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
        }
        return folder
    }
}
