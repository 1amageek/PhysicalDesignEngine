import Darwin
import Foundation

/// Stores immutable objects and one outcome for each run.
///
/// The steps follow `Formal/Publication.tla`. The exclusive link in `decide` is the
/// only commit point.
public struct RevisionStore: Sendable {
    /// Observes each storage step before it runs. Tests inject faults here.
    public typealias StepObserver = @Sendable (StorageStep, String) throws -> Void

    public let root: URL
    private let observe: StepObserver

    public init(root: URL, observe: @escaping StepObserver = { _, _ in }) {
        self.root = root
        self.observe = observe
    }

    // MARK: Objects

    /// Stores `data`, reads it back and returns its identity.
    ///
    /// The bytes are durable when the method returns.
    @discardableResult
    public func stage(_ data: Data) throws -> ObjectID {
        let identity = ObjectID(of: data)
        let file = objectURL(identity)
        try createDirectory(file.deletingLastPathComponent())
        try publish(data, at: file)
        _ = try object(identity)
        return identity
    }

    /// Returns the bytes of an object after their digest was verified.
    ///
    /// - Throws: `PublicationError.oversizedObject` before reading more than `maximumByteCount` bytes.
    public func object(_ identity: ObjectID, maximumByteCount: Int64 = .max) throws -> Data {
        guard let data = try contents(of: objectURL(identity), maximumByteCount: maximumByteCount) else { throw PublicationError.missingObject(identity.hexadecimal) }
        guard ObjectID(of: data) == identity else { throw PublicationError.corruptObject(identity.hexadecimal) }
        return data
    }

    // MARK: Runs

    /// Returns the recorded outcome of a run, or `nil` when none is recorded.
    ///
    /// The slot is synchronized first, so a returned outcome is durable.
    public func outcome(ofRun run: String) throws -> Data? {
        let file = try runURL(run)
        guard let data = try contents(of: file) else { return nil }
        try synchronizeDirectory(file.deletingLastPathComponent())
        return data
    }

    /// Returns whether a recorded outcome satisfies `predicate`.
    ///
    /// - Complexity: O(n) in the number of runs.
    public func containsOutcome(where predicate: (_ outcome: Data) throws -> Bool) throws -> Bool {
        let directory = root.appending(path: "runs")
        guard access(directory.path, F_OK) == 0 else { return false }
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() where !name.hasPrefix(".") {
            guard let data = try contents(of: directory.appending(path: name)) else { continue }
            if try predicate(data) { return true }
        }
        return false
    }

    /// Records `data` as the outcome of a run unless one is already recorded.
    ///
    /// - Returns: The recorded outcome, which can come from another attempt.
    public func decide(run: String, _ data: Data) throws -> Data {
        let file = try runURL(run)
        try createDirectory(file.deletingLastPathComponent())
        try publish(data, at: file)
        guard let recorded = try contents(of: file) else { throw PublicationError.missingObject(run) }
        return recorded
    }

    // MARK: Steps

    private func objectURL(_ identity: ObjectID) -> URL {
        root.appending(path: "objects/\(identity.hexadecimal.prefix(2))/\(identity.hexadecimal)")
    }

    private func runURL(_ run: String) throws -> URL {
        let allowed = run.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || [45, 46, 95].contains(byte)
        }
        guard allowed, !run.isEmpty, run.utf8.count <= 128, !run.hasPrefix(".") else {
            throw PublicationError.invalidRunName(run)
        }
        return root.appending(path: "runs/\(run).json")
    }

    /// Writes a temporary file, makes it durable and links it to its final name.
    private func publish(_ data: Data, at file: URL) throws {
        let temporary = file.deletingLastPathComponent().appending(path: ".\(UUID().uuidString)")
        do {
            try write(data, to: temporary)
            try observe(.link, file.path)
            if Darwin.link(temporary.path, file.path) != 0, errno != EEXIST { throw failure(.link, file) }
            try synchronizeDirectory(file.deletingLastPathComponent())
        } catch {
            // The original failure is the outcome. A remaining temporary name is never read.
            _ = unlink(temporary.path)
            throw error
        }
        try observe(.removeTemporary, temporary.path)
        guard unlink(temporary.path) == 0 else { throw failure(.removeTemporary, temporary) }
    }

    private func write(_ data: Data, to file: URL) throws {
        try observe(.writeTemporary, file.path)
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { throw failure(.writeTemporary, file) }
        do {
            try data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let written = Darwin.write(descriptor, buffer.baseAddress! + offset, min(buffer.count - offset, 1 << 20))
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw failure(.writeTemporary, file)
                    }
                    offset += written
                }
            }
            try observe(.synchronizeFile, file.path)
            guard fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0 else { throw failure(.synchronizeFile, file) }
        } catch {
            _ = close(descriptor)
            throw error
        }
        guard close(descriptor) == 0 else { throw failure(.writeTemporary, file) }
    }

    private func createDirectory(_ directory: URL) throws {
        try observe(.createDirectory, directory.path)
        var missing: [URL] = []
        var current = directory
        while access(current.path, F_OK) != 0 {
            missing.append(current)
            current = current.deletingLastPathComponent()
        }
        for item in missing.reversed() {
            guard mkdir(item.path, 0o755) == 0 || errno == EEXIST else { throw failure(.createDirectory, item) }
            try synchronizeDirectory(item.deletingLastPathComponent())
        }
    }

    private func synchronizeDirectory(_ directory: URL) throws {
        try observe(.synchronizeDirectory, directory.path)
        let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw failure(.synchronizeDirectory, directory) }
        let status = fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0
        let error = errno
        _ = close(descriptor)
        guard status else { throw PublicationError.storage(step: .synchronizeDirectory, path: directory.path, code: error) }
    }

    private func contents(of file: URL, maximumByteCount: Int64 = .max) throws -> Data? {
        try observe(.read, file.path)
        let descriptor = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw failure(.read, file)
        }
        defer { _ = close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw failure(.read, file) }
        guard status.st_size <= maximumByteCount else { throw PublicationError.oversizedObject(file.lastPathComponent, Int64(status.st_size)) }
        var data = Data(count: Int(status.st_size))
        let count = try data.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let read = Darwin.read(descriptor, buffer.baseAddress! + offset, min(buffer.count - offset, 1 << 20))
                if read < 0 {
                    if errno == EINTR { continue }
                    throw failure(.read, file)
                }
                if read == 0 { break }
                offset += read
            }
            return offset
        }
        return data.prefix(count)
    }

    private func failure(_ step: StorageStep, _ file: URL) -> PublicationError {
        .storage(step: step, path: file.path, code: errno)
    }
}
