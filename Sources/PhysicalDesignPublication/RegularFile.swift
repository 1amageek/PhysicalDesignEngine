import Darwin
import Foundation

/// An open regular file that is read in blocks of a bounded size.
public struct RegularFile: ~Copyable {
    /// Receives each completed amount of work in units of 4096 bytes, and can stop the operation by throwing.
    public typealias Progress = (_ work: Int) throws -> Void

    private static let blockByteCount = 1 << 20

    private let descriptor: Int32
    private let path: String
    /// The size when the file was opened.
    public let byteCount: Int64

    /// Opens a file without waiting for a writer of a pipe.
    ///
    /// - Throws: `PublicationError.storage` with the code of the operating system, or `EFTYPE` when the
    ///   path names something other than a regular file.
    public init(path: String, followsLink: Bool) throws {
        descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | (followsLink ? 0 : O_NOFOLLOW))
        self.path = path
        guard descriptor >= 0 else { throw PublicationError.storage(step: .read, path: path, code: errno) }
        var status = stat()
        let isKnown = fstat(descriptor, &status) == 0
        let code = isKnown ? EFTYPE : errno
        guard isKnown, status.st_mode & S_IFMT == S_IFREG else {
            _ = close(descriptor)
            throw PublicationError.storage(step: .read, path: path, code: code)
        }
        byteCount = Int64(status.st_size)
    }

    deinit { _ = close(descriptor) }

    /// Returns the first `byteCount` bytes, or fewer when the file became shorter.
    public func contents(_ progress: Progress = { _ in }) throws -> Data {
        guard let size = Int(exactly: byteCount) else { throw PublicationError.oversizedObject(path, byteCount) }
        try progress(1)
        var data = Data(count: size)
        let count = try data.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let read = Darwin.read(descriptor, buffer.baseAddress! + offset, min(buffer.count - offset, Self.blockByteCount))
                if read < 0 {
                    if errno == EINTR { continue }
                    throw PublicationError.storage(step: .read, path: path, code: errno)
                }
                if read == 0 { break }
                offset += read
                try progress(read / 4096 + 1)
            }
            return offset
        }
        return count == size ? data : data.prefix(count)
    }
}
