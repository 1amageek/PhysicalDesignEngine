/// The open nodes of a search. The order is total, so equal searches visit equal nodes.
///
/// Among equal totals the entry with the shortest rest comes first, then the one with the lowest node. The path
/// search relies on this choice: equal nets take equal sides, so later pins find a wire that they can share.
/// Every entry has four children. They lie side by side in memory.
struct MinimumHeap {
    struct Entry {
        /// The total in the upper bits and the rest in the lower ones, so one comparison orders both.
        fileprivate let key: UInt64
        let node: Int32

        private static let restBits: UInt64 = 28
        private static let largestRest: Int64 = 1 << 28 - 1
        private static let largestTotal: Int64 = 1 << 36 - 1

        /// - Parameters:
        ///   - total: The cost through the node, not negative. Totals of 2³⁶ − 1 and more are equal.
        ///   - rest: The part of the total that is only estimated.
        init(total: Int64, rest: Int64, node: Int32) {
            key = UInt64(min(total, Self.largestTotal)) << Self.restBits | UInt64(min(rest, Self.largestRest))
            self.node = node
        }

        var total: Int64 { Int64(key >> Self.restBits) }

        static func < (left: Entry, right: Entry) -> Bool { left.key != right.key ? left.key < right.key : left.node < right.node }
    }

    private var entries: [Entry] = []

    mutating func removeAll() { entries.removeAll(keepingCapacity: true) }

    mutating func push(_ entry: Entry) {
        var place = entries.count
        entries.append(entry)
        entries.withUnsafeMutableBufferPointer { entries in
            while place > 0 {
                let parent = (place - 1) / 4
                guard entry < entries[parent] else { break }
                entries[place] = entries[parent]
                place = parent
            }
            entries[place] = entry
        }
    }

    mutating func pop() -> Entry? {
        guard let first = entries.first, let last = entries.popLast() else { return nil }
        guard !entries.isEmpty else { return first }
        entries.withUnsafeMutableBufferPointer { entries in
            var place = 0
            while true {
                let start = 4 * place + 1
                guard start < entries.count else { break }
                var child = start, other = start + 1
                let end = min(start + 4, entries.count)
                while other < end {
                    if entries[other] < entries[child] { child = other }
                    other += 1
                }
                guard entries[child] < last else { break }
                entries[place] = entries[child]
                place = child
            }
            entries[place] = last
        }
        return first
    }
}
