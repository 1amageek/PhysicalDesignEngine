/// The numbers that the package accepts as coordinates, lengths and counts.
///
/// The bound keeps every squared distance and every area of accepted shapes inside `Int64`.
public enum AdmittedRange {
    /// The largest accepted magnitude.
    public static let limit: Int64 = 1_000_000_000

    /// Returns whether a number is accepted.
    public static func contains(_ value: Int64) -> Bool { -limit <= value && value <= limit }

    /// Returns whether all corners of a rectangle are accepted.
    public static func contains(_ rect: Rect) -> Bool {
        contains(rect.x0) && contains(rect.y0) && contains(rect.x1) && contains(rect.y1)
    }

    /// Refuses decisions that contain another number.
    ///
    /// - Complexity: O(n) in the number of stored values.
    public static func require(in parameters: some Any, field: String) throws {
        for child in Mirror(reflecting: parameters).children {
            guard let value = firstOutside(child.value) else { continue }
            throw Refusal.input("coordinate_range", field: "\(field).\(child.label ?? "")",
                                "The number \(value) is not between -\(limit) and \(limit).",
                                correction: "Supply numbers of the accepted range.")
        }
    }

    private static func firstOutside(_ value: Any) -> Int64? {
        if let number = value as? Int64 { return contains(number) ? nil : number }
        if value is String { return nil }
        for child in Mirror(reflecting: value).children {
            if let found = firstOutside(child.value) { return found }
        }
        return nil
    }
}
