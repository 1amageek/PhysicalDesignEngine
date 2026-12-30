/// The eight placement orientations of LEF and DEF.
public enum Orientation: String, Sendable, Hashable, Codable, CaseIterable {
    case n = "N", s = "S", e = "E", w = "W"
    case fn = "FN", fs = "FS", fe = "FE", fw = "FW"

    /// Whether the orientation exchanges width and height.
    public var isRotated: Bool {
        switch self {
        case .e, .w, .fe, .fw: true
        case .n, .s, .fn, .fs: false
        }
    }

    /// The orientation reflected about the vertical axis.
    public var mirroredAboutY: Orientation {
        switch self {
        case .n: .fn
        case .fn: .n
        case .s: .fs
        case .fs: .s
        case .e: .fe
        case .fe: .e
        case .w: .fw
        case .fw: .w
        }
    }

    /// The orientation reflected about the horizontal axis.
    public var mirroredAboutX: Orientation {
        switch self {
        case .n: .fs
        case .fs: .n
        case .s: .fn
        case .fn: .s
        case .e: .fw
        case .fw: .e
        case .w: .fe
        case .fe: .w
        }
    }

    /// Returns `point` of a master of the given size after orientation, with the
    /// lower left corner of the oriented outline at the origin.
    public func apply(_ point: Point, width: Int64, height: Int64) -> Point {
        switch self {
        case .n: point
        case .s: Point(width - point.x, height - point.y)
        case .fn: Point(width - point.x, point.y)
        case .fs: Point(point.x, height - point.y)
        case .w: Point(height - point.y, point.x)
        case .e: Point(point.y, width - point.x)
        case .fw: Point(point.y, point.x)
        case .fe: Point(height - point.y, width - point.x)
        }
    }

    public func apply(_ rect: Rect, width: Int64, height: Int64) -> Rect {
        let a = apply(Point(rect.x0, rect.y0), width: width, height: height)
        let b = apply(Point(rect.x1, rect.y1), width: width, height: height)
        return Rect(a.x, a.y, b.x, b.y)
    }
}
