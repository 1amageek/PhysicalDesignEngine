import PhysicalDesignModel


// The parts of a route that remain when some of its elements are taken away.
extension NetRoute {
    /// Removes the elements that lead to no pin, and the exits without elements.
    ///
    /// What remains between two pins or branches is a whole connection, so a new one can take any way.
    mutating func removeOpenEnds(in graph: TrackGraph) {
        var elementsOfNode: [Int: [Int]] = [:]
        for element in elements {
            let ends = graph.ends(of: element)
            elementsOfNode[ends.0, default: []].append(element)
            elementsOfNode[ends.1, default: []].append(element)
        }
        let landings = Set(exits.map { $0.node(in: graph) })
        var open = elementsOfNode.filter { $0.value.count == 1 && !landings.contains($0.key) }.map(\.key)
        while let node = open.popLast() {
            guard let element = elementsOfNode[node]?.first else { continue }
            elements.remove(element)
            elementsOfNode[node] = nil
            let ends = graph.ends(of: element), other = ends.0 == node ? ends.1 : ends.0
            elementsOfNode[other]?.removeAll { $0 == element }
            if elementsOfNode[other]?.count == 1, !landings.contains(other) { open.append(other) }
        }
        exits.removeAll { elementsOfNode[$0.node(in: graph), default: []].isEmpty }
    }

    /// Returns the nodes of each connected part in ascending order, and the part that each pin belongs to.
    func parts(in graph: TrackGraph) -> (nodes: [[Int]], partOfPin: [Int: Int]) {
        var numbers: [Int: Int] = [:], nodes: [Int] = []
        let ends = elements.sorted().map(graph.ends)
        for end in ends {
            for node in [end.0, end.1] where numbers[node] == nil {
                numbers[node] = nodes.count
                nodes.append(node)
            }
        }
        var sets = DisjointSet(count: nodes.count)
        for end in ends { if let first = numbers[end.0], let second = numbers[end.1] { sets.join(first, second) } }
        var parts: [[Int]] = [], partOfRoot: [Int: Int] = [:]
        for (number, node) in nodes.enumerated() {
            let root = sets.find(number)
            if let part = partOfRoot[root] { parts[part].append(node) } else {
                partOfRoot[root] = parts.count
                parts.append([node])
            }
        }
        var partOfPin: [Int: Int] = [:]
        for exit in exits { if let number = numbers[exit.node(in: graph)] { partOfPin[exit.access.terminal] = partOfRoot[sets.find(number)] } }
        return (parts.map { $0.sorted() }, partOfPin)
    }
}
