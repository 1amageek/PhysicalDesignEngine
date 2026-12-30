/// A union-find structure over consecutive integers.
public struct DisjointSet: Sendable {
    private var parent: [Int32]

    public init(count: Int) { parent = (0..<Int32(count)).map { $0 } }

    public mutating func find(_ element: Int) -> Int {
        var root = Int32(element)
        while parent[Int(root)] != root { root = parent[Int(root)] }
        var next = Int32(element)
        while parent[Int(next)] != root {
            let following = parent[Int(next)]
            parent[Int(next)] = root
            next = following
        }
        return Int(root)
    }

    /// Joins two sets. The smaller root represents the result.
    public mutating func join(_ first: Int, _ second: Int) {
        let a = find(first), b = find(second)
        if a < b { parent[b] = Int32(a) } else if b < a { parent[a] = Int32(b) }
    }
}
