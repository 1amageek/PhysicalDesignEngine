/// Finds spanning trees of least rectilinear length.
struct SpanningTree {
    private var order: [Int32] = []
    private var tree: [(value: Int64, pin: Int32)] = []
    private var ranks: [Int32] = []
    private var edges: [(length: Int64, a: Int32, b: Int32)] = []
    private var parents: [Int32] = []

    /// Calls `body` with the indices of the two ends of each connection.
    ///
    /// - Complexity: O(*n* log *n*).
    mutating func connect(_ x: ArraySlice<Int64>, _ y: ArraySlice<Int64>, _ body: (Int, Int) -> Void) {
        let count = x.count, base = x.startIndex, low = y.startIndex
        guard count > 1 else { return }
        edges.removeAll(keepingCapacity: true)
        // Some tree of least length joins every pin only to the nearest pin of each octant around it.
        // Four turns of the plane cover four octants. The others follow by symmetry.
        for turn in 0..<4 {
            func u(_ pin: Int) -> Int64 {
                switch turn {
                case 0: x[base + pin]
                case 1: y[low + pin]
                case 2: -y[low + pin]
                default: x[base + pin]
                }
            }
            func v(_ pin: Int) -> Int64 {
                switch turn {
                case 0: y[low + pin]
                case 1: x[base + pin]
                case 2: x[base + pin]
                default: -y[low + pin]
                }
            }
            addOctant(count, u, v)
        }
        edges.sort { ($0.length, $0.a, $0.b) < ($1.length, $1.a, $1.b) }
        parents.removeAll(keepingCapacity: true)
        parents.append(contentsOf: (0..<count).map(Int32.init))
        for edge in edges {
            let a = root(edge.a), b = root(edge.b)
            guard a != b else { continue }
            parents[Int(max(a, b))] = min(a, b)
            body(Int(edge.a), Int(edge.b))
        }
    }

    /// Joins each pin to the nearest one with u' >= u and v' - u' >= v - u.
    private mutating func addOctant(_ count: Int, _ u: (Int) -> Int64, _ v: (Int) -> Int64) {
        order.removeAll(keepingCapacity: true)
        order.append(contentsOf: (0..<count).map(Int32.init))
        order.sort { (v(Int($0)) - u(Int($0)), $0) < (v(Int($1)) - u(Int($1)), $1) }
        ranks.removeAll(keepingCapacity: true)
        ranks.append(contentsOf: repeatElement(0, count: count))
        var rank: Int32 = 0
        for index in order.indices {
            if index > 0, v(Int(order[index])) - u(Int(order[index])) != v(Int(order[index - 1])) - u(Int(order[index - 1])) { rank += 1 }
            ranks[Int(order[index])] = rank
        }
        let size = Int(rank) + 1
        tree.removeAll(keepingCapacity: true)
        tree.append(contentsOf: repeatElement((.max, -1), count: size + 1))
        order.sort { (u(Int($0)), v(Int($0)), $0) > (u(Int($1)), v(Int($1)), $1) }
        for pin in order.map(Int.init) {
            var best: (value: Int64, pin: Int32) = (.max, -1)
            // The tree holds minima over the ranks from its position up.
            var position = size - Int(ranks[pin])
            while position > 0 {
                if tree[position].pin >= 0, best.pin < 0 || (tree[position].value, tree[position].pin) < best { best = tree[position] }
                position -= position & -position
            }
            let sum = u(pin) + v(pin)
            if best.pin >= 0 { edges.append((best.value - sum, min(Int32(pin), best.pin), max(Int32(pin), best.pin))) }
            position = size - Int(ranks[pin])
            while position <= size {
                if tree[position].pin < 0 || (sum, Int32(pin)) < tree[position] { tree[position] = (sum, Int32(pin)) }
                position += position & -position
            }
        }
    }

    private mutating func root(_ pin: Int32) -> Int32 {
        var pin = pin
        while parents[Int(pin)] != pin {
            parents[Int(pin)] = parents[Int(parents[Int(pin)])]
            pin = parents[Int(pin)]
        }
        return pin
    }
}
