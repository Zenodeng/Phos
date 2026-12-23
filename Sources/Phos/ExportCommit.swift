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
