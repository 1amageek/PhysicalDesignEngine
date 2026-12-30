/// A storage failure or an identity violation of the store.
public enum PublicationError: Error, Sendable, Hashable {
    /// The operating system refused an operation.
    case storage(step: StorageStep, path: String, code: Int32)
    /// Stored bytes do not have the digest that names them.
    case corruptObject(String)
    case missingObject(String)
    /// The object has more bytes than the caller accepts.
    case oversizedObject(String, Int64)
    /// The run name cannot be used as a file name.
    case invalidRunName(String)
}
