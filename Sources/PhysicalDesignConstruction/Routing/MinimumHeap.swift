/// The open nodes of a search. The order is total, so equal searches visit equal nodes.
struct MinimumHeap {
    struct Entry {
        var total: Int64
        var cost: Int64
        var node: Int32

        /// Among equal totals the entry that is further along comes first.
        static func < (left: Entry, right: Entry) -> Bool {
            if left.total != right.total { return left.total < right.total }
            if left.cost != right.cost { return left.cost > right.cost }
            return left.node < right.node
        }
    }

    private var entries: [Entry] = []

    mutating func removeAll() { entries.removeAll(keepingCapacity: true) }

    mutating func push(_ entry: Entry) {
        var place = entries.count
        entries.append(entry)
        while place > 0 {
            let parent = (place - 1) / 2
            guard entry < entries[parent] else { break }
            entries[place] = entries[parent]
            place = parent
        }
        entries[place] = entry
    }

    mutating func pop() -> Entry? {
        guard let first = entries.first, let last = entries.popLast() else { return nil }
        guard !entries.isEmpty else { return first }
        var place = 0
        while true {
            var child = 2 * place + 1
            guard child < entries.count else { break }
            if child + 1 < entries.count, entries[child + 1] < entries[child] { child += 1 }
            guard entries[child] < last else { break }
            entries[place] = entries[child]
            place = child
        }
        entries[place] = last
        return first
    }
}
