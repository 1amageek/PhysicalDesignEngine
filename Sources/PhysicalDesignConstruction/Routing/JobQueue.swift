/// Nets that wait for their route. It hands out groups whose members do not compete for the same tiles.
///
/// The groups follow from the order of the nets alone, so they are equal in every run.
struct JobQueue {
    /// How many nets are considered for one group.
    private static let depth = 512

    private var waiting: [Int]
    private var next = 0
    /// Nets before `next` that no group took yet, in order, with their places at the time they were considered.
    private var held: [(job: Int, places: [Int])] = []

    init(_ jobs: [Int]) { waiting = jobs }

    var isEmpty: Bool { held.isEmpty && next == waiting.count }

    mutating func append(_ job: Int) { waiting.append(job) }

    /// Returns the next nets that share no tile among `places`.
    ///
    /// - Parameter present: The tiles of nets that already belong to the group. Without any, at least one net is returned.
    mutating func next(_ room: Int, weight: (Int) -> Int, besides present: Set<Int> = [], places: (Int) -> [Int]) -> [(job: Int, places: [Int])] {
        var room = room, taken: [(job: Int, places: [Int])] = [], used = present, rest: [(job: Int, places: [Int])] = []
        for (job, places) in held { take(job, places) }
        while room > 0, rest.count < Self.depth, next < waiting.count {
            take(waiting[next], places(waiting[next]))
            next += 1
        }
        held = rest
        return taken

        func take(_ job: Int, _ places: [Int]) {
            guard room > 0, used.isDisjoint(with: places) else { return rest.append((job, places)) }
            used.formUnion(places)
            taken.append((job, places))
            room -= weight(job)
        }
    }
}
