import PhysicalDesignModel

/// Routes nets one after another and routes those that conflict again until none does.
///
/// A net can cross the metal of another one at a price. The price rises from round to round and with
/// every earlier conflict at the same place, so a net that has another way takes it.
final class RoutingNegotiation {
    struct Pin: Sendable {
        var accesses: [PinAccess]
        /// How often each access took part in a conflict with each of its via masters.
        var history: [[Int64]]
        /// How often each way from an access to a node did.
        var leaveHistory: [[Int64]]
        var center: Point
        let twiceCenter: Point
        /// The shapes of the pin with their process layers.
        let metal: [(layer: Int, rect: Rect)]
        /// The area that the metal of any access can touch.
        var reach: Rect
    }

    /// A pin with an earlier pin nearby.
    struct Join {
        let pin: Int
        let near: Int
    }

    struct Job {
        /// The index of the net in the state.
        let net: Int
        /// The number of its nondefault rule.
        let rule: Int?
        /// The pins by their positions, so that names have no effect, and the terminal of each.
        var pins: [Pin]
        var ends: [Terminal]
        /// The pins in the order in which they join, each with an earlier pin nearby.
        var order: [Join] = []
        var extent: Int64 = 0
        var route = NetRoute()
        var metal = NetMetal()
        var numbers: [(layer: Int, number: Int32)] = []
        /// The antenna values and shapes of the pins, or `nil` for ports.
        var terminals: [NetAntenna.Terminal?]
        /// The number of protection cells for each pin.
        var protections: [Int: Int] = [:]
        /// The highest process layer on which wires should not leave the surroundings of a pin, and the elements that do.
        var guards: [Int: Int] = [:]
        var guarded: Set<Int> = []
        /// Whether long wires should not use the highest layer.
        var avoidsTop = false
        /// The largest length of the net.
        var longest: Int64 = 0
        /// Whether the pins have an access at every place where one fits.
        var hasEveryAccess = false
        /// How often the net was routed again because of a conflict.
        var tries = 0
        var length: Int64 { metal.length }
    }

    /// The base with the protection cells inserted so far.
    var state: PhysicalState
    /// The free sites for protection cells, when the request names their master.
    var protection: ProtectionSites?
    var instanceNames: Set<String>
    /// The antenna values of the pins used so far, by master and pin.
    var pinAntennas: [String: LayeredPinAntenna] = [:]
    let rules: ProcessRules
    let budget: ExecutionBudget
    let graph: TrackGraph
    let vias: [ViaDefinition]
    let leaveMetal: LeaveMetal
    /// The metal and the prices that the searches read.
    var field: RoutingField
    private let workspaces = WorkspacePool()
    let maximumDetour: Int64
    /// Whether the largest lengths of the nets count.
    private var limitsLength = false
    private let firstConflictPrice: Int64
    var jobs: [Job] = []
    var jobOfNet: [Int32: Int] = [:]
    /// The nondefault rules of the request, and the number of the rule of each net that has one.
    let profiles: [RuleProfile]
    let ruleOfNet: [Int: Int]
    /// The number of rounds without fewer conflicts after which the search ends.
    static let patience = 40
    /// The price of a conflict after one more round or one more conflict at the same place, in percent of the last one.
    static let growthPercent: Int64 = 110
    /// Earlier conflicts keep this part of their price in a round after which fewer than `progressPercent` of the nets are open.
    static let fadePercent: Int64 = 85
    private static let progressPercent = 95
    /// The weight of the nets that are routed against the same metal, and of a long one among them.
    ///
    /// All of them see the same free tiles. Many long nets would fill the same ones.
    private static let groupWeight = 64
    private static let longWeight = 8
    private let searchCount: Int
    /// A net searches farther after every second try and passes others at a higher price only after every eighth.
    private static let triesPerRange = 2, triesPerEmphasis = 8, largestStep = 6
    let unit: Int64

    init(state: PhysicalState, nets: [Int], parameters: RoutingParameters, rules: ProcessRules, budget: ExecutionBudget, searchCount: Int) throws {
        self.searchCount = searchCount
        self.state = state
        self.rules = rules
        self.budget = budget
        instanceNames = Set(state.instances.map(\.name))
        protection = try parameters.protection.map { name in
            guard let master = rules.masters[name] else {
                throw Refusal.input("unknown_master", field: "parameters.protection", "The technology defines no cell \(name).",
                                    correction: "Name an antenna cell of the technology or omit the field.")
            }
            return try ProtectionSites(master, state: state, rules: rules, budget: budget)
        }
        graph = try TrackGraph(state: state, layers: parameters.layers.map(\.layer), rules: rules)
        let graph = graph, profiles = (parameters.rules ?? []).map { RuleProfile($0, graph: graph, rules: rules) }
        self.profiles = profiles
        var numbers: [String: Int] = [:]
        for (number, profile) in profiles.enumerated() { for net in profile.rule.nets { numbers[net] = number } }
        ruleOfNet = Dictionary(uniqueKeysWithValues: nets.compactMap { net in numbers[state.nets[net].name].map { (net, $0) } })
        let vias = try parameters.vias.enumerated().map { index, name in
            guard let via = rules.vias[name] else {
                throw Refusal.input("unknown_via", field: "parameters.vias[\(index)]", "The technology defines no via \(name).",
                                    correction: "Name via masters of the technology.")
            }
            return via
        }
        self.vias = vias
        let assumed = try Self.assumedVias(graph, vias, rules)
        leaveMetal = LeaveMetal(graph: graph, rules: rules, vias: assumed.map { vias[$0] })
        let first = graph.layers[0].process, last = graph.layers[graph.layers.count - 1].process
        let pitch = graph.layers.map { $0.tracks.count > 1 ? $0.tracks[1] - $0.tracks[0] : $0.width }.min() ?? 1
        unit = pitch
        maximumDetour = parameters.maximumDetour
        firstConflictPrice = 4 * pitch
        field = RoutingField(
            die: state.die, rules: rules, graph: graph, vias: vias, builder: NetBuilder(die: state.die, graph: graph, rules: rules, vias: vias, assumed: assumed),
            leaveMetal: leaveMetal, unit: pitch, margin: 20 * pitch,
            store: MetalStore(area: state.die, rules: rules, layers: Set(max(0, first - 2)...min(rules.layers.count - 1, last + 2))),
            occupancy: TrackOccupancy(graph: graph, vias: leaveMetal.vias, rules: rules),
            ruledOccupancies: profiles.map { [vias = leaveMetal.vias] in TrackOccupancy(graph: graph, vias: vias, rules: rules, profile: $0) },
            tiles: try TileUse(state: state, graph: graph, parameters: parameters, rules: rules, budget: budget),
            history: Array(repeating: 0, count: graph.elementCount), prices: .init(via: 4 * pitch, conflict: firstConflictPrice, jog: 2))
        try addFixedMetal(routed: Set(nets))
        try addJobs(nets)
        jobOfNet = Dictionary(uniqueKeysWithValues: jobs.enumerated().map { (Int32($1.net), $0) })
    }

    /// Returns the master of each cut layer between selected layers that needs the least room beside its tracks.
    private static func assumedVias(_ graph: TrackGraph, _ vias: [ViaDefinition], _ rules: ProcessRules) throws -> [Int] {
        try graph.layers.indices.dropLast().map { index in
            let lower = graph.layers[index], upper = graph.layers[index + 1]
            func room(_ index: Int) -> (Int64, Int64, Int) {
                let via = vias[index]
                let low = via.lower.rect, high = via.upper.rect
                let across = (lower.isHorizontal ? max(-low.y0, low.y1) : max(-low.x0, low.x1))
                    + (upper.isHorizontal ? max(-high.y0, high.y1) : max(-high.x0, high.x1))
                return (across, low.area + high.area, index)
            }
            let names = (rules.layers[lower.process].name, rules.layers[upper.process].name)
            let usable = vias.indices.filter { (vias[$0].lower.layer, vias[$0].upper.layer) == names }
            guard let best = usable.min(by: { room($0) < room($1) }) else {
                throw Refusal.input("missing_via", field: "parameters.vias", "No listed via joins \(names.0) and \(names.1).",
                                    correction: "List a via for every pair of neighboring layers.")
            }
            return best
        }
    }

    // MARK: Rounds

    /// Connects all nets.
    ///
    /// - Throws: `Refusal` with the nets without a legal connection, also when a limit ends the work.
    func run() async throws {
        do {
            try await connect()
        } catch let limit as ExecutionBudget.Exhausted {
            throw failure(jobs.indices.filter { jobs[$0].numbers.isEmpty || isOpen($0) }, .exhaustedLimit, code: "exhausted_limit", subject: "limits.\(limit.limit)",
                          "The limit \(limit.limit) of \(limit.value) ended the work after \(limit.used).")
        }
    }

    private func connect() async throws {
        try await reroute(Array(jobs.indices))
        try await settle()
        // Without regard to length most nets are short enough. The few others then find neighbors that can move.
        limitsLength = true
        if jobs.indices.contains(where: isTooLong) {
            field.prices.conflict = firstConflictPrice
            for index in field.history.indices { field.history[index] = 0 }
            for job in jobs.indices { jobs[job].tries = 0 }
            try await settle()
        }
        try preferVias()
    }

    /// Negotiates until no net breaks a rule or has a gate without protection.
    private func settle() async throws {
        var changed = Array(jobs.indices)
        while !changed.isEmpty {
            let open = changed.filter(isOpen)
            changed = try raiseGuards(try await negotiate(open, changed: Set(changed)).sorted())
            try await reroute(changed)
        }
    }

    /// Routes nets in conflict again until none is left.
    ///
    /// - Returns: `changed` with every net that was routed again.
    private func negotiate(_ first: [Int], changed: Set<Int>) async throws -> Set<Int> {
        var changed = changed
        var open = Array(Set(first)).sorted(), best = open.count, idle = 0, round = 0, before = Int.max / 200
        while !open.isEmpty {
            try widenAccess(of: open.filter(isTooLong))
            round += 1
            if open.count < best { (best, idle) = (open.count, 0) } else { idle += 1 }
            guard idle < Self.patience else {
                let short = open.filter { !jobs[$0].metal.uncovered.isEmpty }
                if short.count == open.count, let first = short.first {
                    let metal = jobs[first].metal, part = Int64(Double(metal.shielded) * 1e6 / Double(metal.shieldable)), names = short.map { state.nets[jobs[$0].net].name }.sorted()
                    throw Refusal(.unresolved, code: "shield_coverage", subject: state.nets[jobs[first].net].name,
                                  "The shield of \(short.count) nets covers too little. That of \(state.nets[jobs[first].net].name) covers \(part) parts per million. "
                                      + "No round of the last \(Self.patience) improved the result.", nets: names)
                }
                throw failure(open, .unresolved, code: "unresolved_conflicts", subject: "routing", "No round of the last \(Self.patience) improved the result.")
            }
            if open.count * 100 < before * Self.progressPercent { fadeHistory() }
            before = open.count
            field.prices.conflict = min(field.prices.conflict * Self.growthPercent / 100, 64 * unit)
            // A net without another way can only move its neighbors, so these take their turn in the same round.
            var queue = JobQueue(open), queued = Set(open), touched = queued, waiting: [Attempt] = []
            while !queue.isEmpty || !waiting.isEmpty {
                for (job, places) in queue.next(Self.groupWeight - waiting.reduce(0) { $0 + weight(of: $1.job) }, weight: weight, besides: Set(waiting.flatMap(\.places)), places: places) where isOpen(job) {
                    raiseHistory(of: job, conflicts(of: job))
                    waiting.append(Attempt(job: job, places: places))
                    jobs[job].tries += 1
                }
                let connected = try await connect(&waiting)
                changed.formUnion(connected)
                for job in connected {
                    for conflict in conflicts(of: job) {
                        guard let other = conflict.net else { continue }
                        touched.insert(other)
                        if queued.insert(other).inserted { queue.append(other) }
                    }
                }
            }
            open = touched.sorted().filter(isOpen)
        }
        return changed
    }

    /// Whether a net breaks a rule, uses a tile beyond its limit or is too long.
    func isOpen(_ job: Int) -> Bool { isTooLong(job) || !conflicts(of: job).isEmpty }

    private func isTooLong(_ job: Int) -> Bool { limitsLength && jobs[job].length > jobs[job].longest }

    /// Returns the refusal that names the open nets and the tiles in which they found no free track.
    private func failure(_ open: [Int], _ reason: Refusal.Reason, code: String, subject: String, _ message: String) -> Refusal {
        let names = open.map { state.nets[jobs[$0].net].name }.sorted()
        var tiles: Set<LayerRect> = []
        for job in open {
            for conflict in conflicts(of: job) {
                field.tiles.tiles.forEachTile(overlapping: conflict.region) { tile, _ in tiles.insert(LayerRect(rules.layers[conflict.layer].name, field.tiles.tiles.rect(column: tile % field.tiles.tiles.columns, line: tile / field.tiles.tiles.columns))) }
            }
        }
        let state = names.isEmpty ? "Every net is connected, but not every via has its preferred master." : "\(names.count) nets are not connected."
        return Refusal(reason, code: code, subject: subject, "\(state) \(message)", nets: names, tiles: tiles.sorted())
    }

    func results() -> [(net: Int, metal: NetMetal)] { jobs.map { ($0.net, $0.metal) } }

    func remove(_ job: Int) {
        let obstacles = jobs[job].metal.obstacles
        for (index, entry) in jobs[job].numbers.enumerated() {
            field.mark(obstacles[index].shape, on: entry.layer, by: -1)
            field.store.remove(entry.number, from: entry.layer)
        }
        if !jobs[job].numbers.isEmpty { field.tiles.add(jobs[job].metal, wireRule(of: job), by: -1) }
        jobs[job].numbers = []
    }

    /// Routes nets again.
    private func reroute(_ nets: [Int]) async throws {
        var queue = JobQueue(nets), waiting: [Attempt] = []
        while !queue.isEmpty || !waiting.isEmpty {
            waiting += queue.next(Self.groupWeight - waiting.reduce(0) { $0 + weight(of: $1.job) }, weight: weight, besides: Set(waiting.flatMap(\.places)), places: places)
                .map { Attempt(job: $0.job, places: $0.places) }
            _ = try await connect(&waiting)
        }
    }

    /// A net that waits for its route.
    private struct Attempt {
        let job: Int
        /// The tiles in which it competes with others.
        let places: [Int]
    }

    /// Returns the tiles of the pins of a net, or all between them when they lie close together, and those of its conflicts.
    private func places(of job: Int) -> [Int] {
        let grid = field.tiles.tiles
        var found: [Int] = []
        func add(_ rect: Rect) { grid.forEachTile(overlapping: rect) { tile, _ in found.append(tile) } }
        if isWide(job) { for pin in jobs[job].pins { add(pin.reach) } } else { add(area(of: job)) }
        if !jobs[job].numbers.isEmpty { for conflict in conflicts(of: job) { add(conflict.region) } }
        return found
    }

    /// Routes nets at the same time against the metal of all others and then adds their metal in order.
    ///
    /// These nets do not see each other, so several can take the same free way. The first one gets it. The others stay
    /// in `waiting` and look again.
    ///
    /// - Returns: The nets that got their metal, at least the first one.
    private func connect(_ waiting: inout [Attempt]) async throws -> [Int] {
        guard !waiting.isEmpty else { return [] }
        for attempt in waiting { remove(attempt.job) }
        let found = try await routes(waiting.map(request))
        var connected: [Int] = [], rest: [Attempt] = [], owners: Set<Int32> = []
        for (attempt, result) in zip(waiting, found) {
            let job = attempt.job
            try budget.spend(Int(result.work))
            do {
                let (route, metal) = try result.found.get()
                guard !meets(owners, metal) else {
                    rest.append(attempt)
                    continue
                }
                jobs[job].route = route
                add(metal, to: job)
                owners.insert(Int32(jobs[job].net))
                connected.append(job)
            } catch let error as RoutingField.Unreachable {
                throw try unreachable(error.pin, of: job)
            }
        }
        waiting = rest
        return connected
    }

    /// Returns whether metal is too close to that of some nets.
    private func meets(_ owners: Set<Int32>, _ metal: NetMetal) -> Bool {
        guard !owners.isEmpty else { return false }
        return metal.obstacles.contains { layer, shape in
            var isFound = false
            field.store.forEachConflict(of: shape, on: layer) { other in
                isFound = owners.contains(other.net)
                return !isFound
            }
            return isFound
        }
    }

    private struct Outcome: Sendable {
        let found: Result<(route: NetRoute, metal: NetMetal), any Error>
        let work: Int64
    }

    /// Returns one outcome for each request. They do not depend on the number of searches at a time.
    private func routes(_ requests: [RoutingField.Request]) async throws -> [Outcome] {
        let field = field, workspaces = workspaces, budget = budget
        @Sendable func outcome(_ request: RoutingField.Request) -> Outcome {
            var meter = budget.meter()
            let found = Result { try workspaces.withWorkspace(for: field) { try field.connect(request, in: &$0, meter: &meter) } }
            return Outcome(found: found, work: meter.used)
        }
        if requests.count == 1 { return [outcome(requests[0])] }
        var outcomes: [Outcome?] = Array(repeating: nil, count: requests.count)
        await withTaskGroup(of: (Int, Outcome).self) { group in
            var next = 0
            func start() {
                guard next < requests.count else { return }
                let index = next, request = requests[next]
                next += 1
                group.addTask { (index, outcome(request)) }
            }
            for _ in 0..<searchCount { start() }
            while let (index, outcome) = await group.next() {
                outcomes[index] = outcome
                start()
            }
        }
        return outcomes.compactMap { $0 }
    }

    private func area(of job: Int) -> Rect { jobs[job].pins.dropFirst().reduce(jobs[job].pins[0].reach) { $0.union($1.reach) } }

    /// Whether the pins of a net lie in more than a few neighboring tiles.
    func isWide(_ job: Int) -> Bool {
        let all = area(of: job)
        return max(all.width, all.height) > 4 * field.tiles.tiles.side
    }

    private func weight(of job: Int) -> Int { isWide(job) ? Self.longWeight : 1 }

    func urgency(of job: Int) -> Int { min(Self.largestStep, jobs[job].tries / Self.triesPerRange) }

    private func request(_ attempt: Attempt) -> RoutingField.Request {
        let urgency = urgency(of: attempt.job), job = jobs[attempt.job]
        return .init(net: Int32(job.net), pins: job.pins, order: job.order, urgency: urgency, longest: limitsLength ? job.longest : .max, emphasis: min(Self.largestStep, job.tries / Self.triesPerEmphasis), guarded: job.guarded, avoidsTop: job.avoidsTop, rule: rule(of: attempt.job))
    }

    func wireRule(of job: Int) -> WireRule? { jobs[job].rule.map { profiles[$0].rule.wireRule } }

    /// Adds the metal of a route to a net, which has none.
    func add(_ metal: NetMetal, to job: Int) {
        jobs[job].metal = metal
        for (layer, shape) in metal.obstacles {
            field.mark(shape, on: layer, by: 1)
            jobs[job].numbers.append((layer, field.store.insert(shape, on: layer)))
        }
        field.tiles.add(metal, wireRule(of: job), by: 1)
    }
}
