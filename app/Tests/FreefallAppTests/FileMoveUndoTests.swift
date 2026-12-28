import Foundation
import Testing
@testable import FreefallApp

struct FileMoveUndoTests {
    private func withMovedFile(_ test: (URL, URL, FileMoveUndo) throws -> Void) throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let original = directory.appendingPathComponent("Original")
        let documents = directory.appendingPathComponent("Documents")
        defer { try? manager.removeItem(at: directory) }
        try manager.createDirectory(at: original, withIntermediateDirectories: true)
        try manager.createDirectory(at: documents, withIntermediateDirectories: true)
        let source = original.appendingPathComponent("test.txt")
        let destination = documents.appendingPathComponent("test.txt")
        try Data("original".utf8).write(to: source)
        let folder = try #require(FileMoveUndo.Folder(original))
        try manager.moveItem(at: source, to: destination)
        let receipt = try #require(FileMoveUndo(source: source, destination: destination, sourceFolder: folder))
        try test(source, destination, receipt)
    }

    @Test func undoReturnsOnlyTheMovedFile() throws {
        try withMovedFile { source, destination, receipt in
            #expect(receipt.restore() == .restored)
            let returned = try Data(contentsOf: source)
            #expect(returned == Data("original".utf8))
            #expect(!FileManager.default.fileExists(atPath: destination.path))
            #expect(receipt.restore() == .changed)
        }
    }

    @Test func doesNotOverwriteAnOccupiedName() throws {
        try withMovedFile { source, destination, receipt in
            try Data("replacement".utf8).write(to: source)
            #expect(receipt.restore() == .occupied)
            let existing = try Data(contentsOf: source)
            #expect(existing == Data("replacement".utf8))
            let moved = try Data(contentsOf: destination)
            #expect(moved == Data("original".utf8))
            try FileManager.default.removeItem(at: source)
            #expect(receipt.restore() == .restored)
        }
    }

    @Test func refusesAnEditedFileOrChangedOriginalFolder() throws {
        try withMovedFile { source, destination, receipt in
            try Data("changed and longer".utf8).write(to: destination)
            #expect(receipt.restore() == .changed)
            #expect(!FileManager.default.fileExists(atPath: source.path))
        }
        try withMovedFile { source, destination, receipt in
            let folder = source.deletingLastPathComponent()
            try FileManager.default.moveItem(at: folder, to: folder.appendingPathExtension("previous"))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            #expect(receipt.restore() == .changed)
            #expect(FileManager.default.fileExists(atPath: destination.path))
        }
    }

    @Test func routesTheExplicitFileUndoLocally() {
        #expect(MonseeRoute.resolve("Верни файл на место", replay: false) == .action)
        #expect(SpokenTask.direct("Undo the file move") == .undoFileMove)
        #expect(SpokenTask.direct("Отмени отправку сообщения") != .undoFileMove)
    }
}
