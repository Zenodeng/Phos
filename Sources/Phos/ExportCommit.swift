import Foundation
import Darwin

enum ExportCommit {
    /// Never use a check followed by plain rename: the target can appear during export.
    static func create(_ staging: URL, at destination: URL) throws {
        if renamex_np(staging.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return }
        let failure = errno
        guard failure == ENOTSUP || failure == EOPNOTSUPP || failure == EINVAL || failure == ENOSYS else {
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        // exFAT lacks RENAME_EXCL. Reserve the name exclusively and copy encoded bytes only.
        let src = open(staging.path, O_RDONLY)
        guard src >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(src) }
        let dst = open(destination.path, O_WRONLY | O_CREAT | O_EXCL, 0o666)
        guard dst >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let copied = fcopyfile(src, dst, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 && fsync(dst) == 0
        let copyError = errno
        var created = stat()
        let captured = fstat(dst, &created) == 0
        let closed = close(dst)
        guard copied && closed == 0 else {
            let code = copied ? errno : copyError
            var current = stat()
            if captured, lstat(destination.path, &current) == 0,
               current.st_dev == created.st_dev, current.st_ino == created.st_ino {
                unlink(destination.path)
            }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}

/// ImageIO can leave an extra ".name-random" companion on a full disk.
/// Keep all encoder scratch files in an exclusively created, private directory
/// on the output volume so the final rename is still atomic where supported.
struct ExportStaging {
    let directory: URL
    let file: URL

    init(parent: URL, revision: UUID = UUID(), id: UUID = UUID(), fileExtension: String) {
        directory = parent.appendingPathComponent(".phos-batch-\(revision.uuidString)-\(id.uuidString)", isDirectory: true)
        file = directory.appendingPathComponent("output").appendingPathExtension(fileExtension)
    }

    func create() throws {
        guard mkdir(directory.path, 0o700) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func clean() {
        // Never follow a substituted symlink or recursively delete unrelated files.
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return }
        defer { close(fd) }
        let output = file.lastPathComponent
        let prefix = "." + output + "-"
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] {
            guard name == output || (name.hasPrefix(prefix) && name.count == prefix.count + 6) else { continue }
            var info = stat()
            if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 && info.st_mode & S_IFMT == S_IFREG {
                unlinkat(fd, name, 0)
            }
        }
        rmdir(directory.path)
    }
}
