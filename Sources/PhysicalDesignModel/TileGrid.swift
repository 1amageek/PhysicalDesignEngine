/// Square tiles over an area. The last tile of each axis contains the remainder.
public struct TileGrid: Sendable, Hashable {
    public let area: Rect
    public let side: Int64
    public let columns: Int
    public let lines: Int

    /// - Parameter side: The positive side of a tile.
    public init(area: Rect, side: Int64) {
        self.area = area
        self.side = side
        columns = Int(max(1, area.width / side))
        lines = Int(max(1, area.height / side))
    }

    public var count: Int { columns * lines }

    public func column(at x: Int64) -> Int { min(columns - 1, max(0, Int((x - area.x0) / side))) }
    public func line(at y: Int64) -> Int { min(lines - 1, max(0, Int((y - area.y0) / side))) }

    public func rect(column: Int, line: Int) -> Rect {
        let x = area.x0 + Int64(column) * side, y = area.y0 + Int64(line) * side
        return Rect(x, y, column == columns - 1 ? area.x1 : x + side, line == lines - 1 ? area.y1 : y + side)
    }

    /// Calls `body` with the index of each tile that shares an area with a rectangle, and that area.
    public func forEachTile(overlapping rect: Rect, _ body: (_ tile: Int, _ area: Int64) throws -> Void) rethrows {
        guard rect.overlaps(area) else { return }
        for line in self.line(at: rect.y0)...self.line(at: rect.y1) {
            for column in self.column(at: rect.x0)...self.column(at: rect.x1) {
                guard let shared = self.rect(column: column, line: line).intersection(rect), shared.area > 0 else { continue }
                try body(line * columns + column, shared.area)
            }
        }
    }
}
