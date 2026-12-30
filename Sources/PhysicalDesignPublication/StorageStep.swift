/// The storage operations of a publication, in execution order.
public enum StorageStep: String, Sendable, Hashable, CaseIterable {
    case createDirectory, writeTemporary, synchronizeFile, link, synchronizeDirectory, removeTemporary, read
}
