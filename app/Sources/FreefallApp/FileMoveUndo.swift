import Darwin
import Foundation

/// In-memory receipt for returning one file moved by Monsee.
struct FileMoveUndo {
    struct Folder: Equatable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }

        init?(_ url: URL) {
            let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { return nil }
            defer { close(descriptor) }
            var info = stat()
            guard fstat(descriptor, &info) == 0 else { return nil }
            self.init(info)
        }
    }

    private struct Stamp: Equatable {
        let folderEntry: Folder
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init?(_ directory: Int32, _ name: String) {
            var info = stat()
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG else { return nil }
            folderEntry = Folder(info)
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    enum Result: Equatable {
        case restored, changed, occupied, unavailable
    }

    private let source: URL
    private let destination: URL
    private let sourceFolder: Folder
    private let destinationFolder: Folder
    private let movedFile: Stamp

    init?(source: URL, destination: URL, sourceFolder: Folder) {
        let descriptor = open(destination.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_dev == sourceFolder.device,
              let stamp = Stamp(descriptor, destination.lastPathComponent) else { return nil }
        self.source = source
        self.destination = destination
        self.sourceFolder = sourceFolder
        self.destinationFolder = Folder(info)
        movedFile = stamp
    }

    func restore() -> Result {
        let original = open(source.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard original >= 0 else { return .unavailable }
        defer { close(original) }
        let current = open(destination.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard current >= 0 else { return .unavailable }
        defer { close(current) }
        var from = stat(), to = stat()
        guard fstat(current, &from) == 0, fstat(original, &to) == 0,
              Folder(from) == destinationFolder, Folder(to) == sourceFolder,
              Stamp(current, destination.lastPathComponent) == movedFile else { return .changed }

        // Exclusive rename checks the old name and moves the file as a single filesystem operation.
        if renameatx_np(current, destination.lastPathComponent, original, source.lastPathComponent, UInt32(RENAME_EXCL)) == 0 {
            return .restored
        }
        return errno == EEXIST ? .occupied : .unavailable
    }
}
