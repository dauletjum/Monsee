import AppKit
import Foundation

/// Local Finder jobs that should not wait for the planner.
enum FileJobs {
    static func latestPDF(in folder: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]) -> URL? {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        return files
            .filter { url in
                url.pathExtension.lowercased() == "pdf"
                    && (try? url.resourceValues(forKeys: Set(keys)))?.isRegularFile == true
                    && (try? url.resourceValues(forKeys: Set(keys)))?.isSymbolicLink != true
            }
            .max { left, right in
                let a = (try? left.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? right.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a < b
            }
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
