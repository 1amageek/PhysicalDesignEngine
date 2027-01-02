/// The physical implementation of one mapped design.
public struct PhysicalState: Sendable, Hashable, Codable {
    /// A row of placement sites.
    public struct Row: Sendable, Hashable, Codable, Comparable {
        public var name: String
        public var site: String
        public var origin: Point
        public var orientation: Orientation
        public var count: Int64
        public init(name: String, site: String, origin: Point, orientation: Orientation, count: Int64) {
            self.name = name
            self.site = site
            self.origin = origin
            self.orientation = orientation
            self.count = count
        }
        public static func < (left: Self, right: Self) -> Bool {
            (left.origin.y, left.origin.x, left.name) < (right.origin.y, right.origin.x, right.name)
        }
    }

    /// Equally spaced routing tracks of one layer.
    public struct Tracks: Sendable, Hashable, Codable, Comparable {
        public enum Axis: String, Sendable, Hashable, Codable { case x, y }
        public var layer: String
        /// The axis on which the track positions lie.
        public var axis: Axis
        public var start: Int64
        public var step: Int64
        public var count: Int64
        public init(layer: String, axis: Axis, start: Int64, step: Int64, count: Int64) {
            self.layer = layer
            self.axis = axis
            self.start = start
            self.step = step
            self.count = count
        }
        public static func < (left: Self, right: Self) -> Bool {
            (left.layer, left.axis.rawValue, left.start, left.step, left.count)
                < (right.layer, right.axis.rawValue, right.start, right.step, right.count)
        }
    }

    /// Equally spaced boundaries of global routing cells along one axis.
    public struct RoutingCells: Sendable, Hashable, Codable, Comparable {
        public var axis: Tracks.Axis
        public var start: Int64
        public var step: Int64
        /// The number of boundaries.
        public var count: Int64
        public init(axis: Tracks.Axis, start: Int64, step: Int64, count: Int64) {
            self.axis = axis
            self.start = start
            self.step = step
            self.count = count
        }
        public static func < (left: Self, right: Self) -> Bool {
            (left.axis.rawValue, left.start, left.step, left.count) < (right.axis.rawValue, right.start, right.step, right.count)
        }
    }

    /// A region that contains its instances and excludes every other cell.
    public struct Region: Sendable, Hashable, Codable, Comparable {
        public var name: String
        public var rects: [Rect]
        public var instances: [String]
        public init(name: String, rects: [Rect], instances: [String]) {
            self.name = name
            self.rects = rects
            self.instances = instances
        }
        public static func < (left: Self, right: Self) -> Bool { left.name < right.name }
    }

    /// An area without placement, or without metal on one layer.
    public struct Blockage: Sendable, Hashable, Codable, Comparable {
        /// The routing or cut layer, or `nil` for placement.
        public var layer: String?
        public var rect: Rect
        public init(layer: String?, rect: Rect) {
            self.layer = layer
            self.rect = rect
        }
        public static func < (left: Self, right: Self) -> Bool {
            (left.layer ?? "", left.rect) < (right.layer ?? "", right.rect)
        }
    }

    /// The largest distance from a point in a row to a well tap.
    public struct TapRule: Sendable, Hashable, Codable {
        public var master: String
        public var distance: Int64
        public init(master: String, distance: Int64) {
            self.master = master
            self.distance = distance
        }
    }

    /// A cell in the implementation.
    public struct Instance: Sendable, Hashable, Codable, Comparable {
        /// Where an instance comes from.
        ///
        /// Fill is recorded apart from other physical-only cells, because it goes when a cell or metal changes.
        public enum Origin: String, Sendable, Hashable, Codable { case mapped, buffer, physicalOnly, fill }
        /// The lower left corner of the oriented outline.
        public struct Pose: Sendable, Hashable, Codable {
            public var at: Point
            public var orientation: Orientation
            public init(at: Point, orientation: Orientation) {
                self.at = at
                self.orientation = orientation
            }
        }
        public var name: String
        public var master: String
        public var pose: Pose?
        public var isFixed: Bool
        public var origin: Origin
        /// Why the package inserted the instance; empty for mapped instances.
        public var reason: String
        public init(name: String, master: String, pose: Pose? = nil, isFixed: Bool = false,
                    origin: Origin = .mapped, reason: String = "") {
            self.name = name
            self.master = master
            self.pose = pose
            self.isFixed = isFixed
            self.origin = origin
            self.reason = reason
        }
        public static func < (left: Self, right: Self) -> Bool { left.name < right.name }
    }

    /// A signal port of the design.
    public struct Port: Sendable, Hashable, Codable, Comparable {
        public var name: String
        public var direction: PortDirection
        public var shapes: [LayerRect]
        /// Whether a source or caller fixed the position.
        public var isFixed: Bool
        public init(name: String, direction: PortDirection, shapes: [LayerRect], isFixed: Bool = true) {
            self.name = name
            self.direction = direction
            self.shapes = shapes
            self.isFixed = isFixed
        }
        public static func < (left: Self, right: Self) -> Bool { left.name < right.name }
    }

    /// A wire with a center line.
    public struct Wire: Sendable, Hashable, Codable, Comparable {
        /// Why a wire of a net with a rule does not follow the rule.
        public enum Role: String, Sendable, Hashable, Codable {
            /// The wire reaches a pin in the width of the process.
            case taper
        }
        public var layer: String
        public var from: Point
        public var to: Point
        public var width: Int64
        /// Metal beyond each end of the center line.
        public var fromExtension: Int64
        public var toExtension: Int64
        public var role: Role?
        public init(layer: String, from: Point, to: Point, width: Int64, fromExtension: Int64, toExtension: Int64, role: Role? = nil) {
            self.layer = layer
            self.from = from
            self.to = to
            self.width = width
            self.fromExtension = fromExtension
            self.toExtension = toExtension
            self.role = role
        }
        /// The metal of the wire.
        public var rect: Rect {
            let half = width / 2
            if from.y == to.y {
                let forward = from.x <= to.x
                return Rect(min(from.x, to.x) - (forward ? fromExtension : toExtension), from.y - half,
                            max(from.x, to.x) + (forward ? toExtension : fromExtension), from.y + width - half)
            }
            let forward = from.y <= to.y
            return Rect(from.x - half, min(from.y, to.y) - (forward ? fromExtension : toExtension),
                        from.x + width - half, max(from.y, to.y) + (forward ? toExtension : fromExtension))
        }
        public static func < (left: Self, right: Self) -> Bool {
            let first = (left.layer, left.from, left.to, left.width, left.fromExtension, left.toExtension)
            let second = (right.layer, right.from, right.to, right.width, right.fromExtension, right.toExtension)
            return first == second ? (left.role?.rawValue ?? "") < (right.role?.rawValue ?? "") : first < second
        }
    }

    /// A placed via.
    public struct Via: Sendable, Hashable, Codable, Comparable {
        public var definition: String
        public var at: Point
        /// The purpose of a supply via, when a source states one.
        public var role: SupplyNet.Shape.Role?
        public init(definition: String, at: Point, role: SupplyNet.Shape.Role? = nil) {
            self.definition = definition
            self.at = at
            self.role = role
        }
        public static func < (left: Self, right: Self) -> Bool {
            (left.at, left.definition, left.role?.rawValue ?? "") < (right.at, right.definition, right.role?.rawValue ?? "")
        }
    }

    /// A signal net.
    public struct Net: Sendable, Hashable, Codable, Comparable {
        public enum State: String, Sendable, Hashable, Codable { case unrouted, partial, connected }
        public var name: String
        public var terminals: [Terminal]
        /// The net that drives the inserted buffer of this net.
        public var parent: String?
        public var state: State
        /// The name of the rule that the wires follow, or `nil` for the process.
        public var rule: String?
        public var wires: [Wire]
        /// Metal beside the wires, such as the metal that brings a wire to the minimum area.
        public var patches: [LayerRect]
        public var vias: [Via]
        /// Whether the net has constructed metal.
        public var isRouted: Bool { !wires.isEmpty || !patches.isEmpty || !vias.isEmpty }

        /// Returns the net without metal and without the rule of its wires.
        ///
        /// A net with fewer than two terminals needs no metal, so its state is `connected`.
        public func unrouted() -> Net { Net(name: name, terminals: terminals, parent: parent, state: terminals.count < 2 ? .connected : .unrouted) }
        public init(name: String, terminals: [Terminal], parent: String? = nil, state: State, rule: String? = nil,
                    wires: [Wire] = [], patches: [LayerRect] = [], vias: [Via] = []) {
            self.name = name
            self.terminals = terminals
            self.parent = parent
            self.state = state
            self.rule = rule
            self.wires = wires
            self.patches = patches
            self.vias = vias
        }
        public static func < (left: Self, right: Self) -> Bool { left.name < right.name }
    }

    /// A region with one supply net for each supply pin name.
    public struct Domain: Sendable, Hashable, Codable, Comparable {
        public var name: String
        public var region: Rect
        /// Supply net for each supply pin name of the cells in the region.
        public var pinNets: [String: String]
        public init(name: String, region: Rect, pinNets: [String: String]) {
            self.name = name
            self.region = region
            self.pinNets = pinNets
        }
        public static func < (left: Self, right: Self) -> Bool { left.name < right.name }
    }

    /// A power or ground net.
    public struct SupplyNet: Sendable, Hashable, Codable, Comparable {
        public enum Use: String, Sendable, Hashable, Codable { case power, ground }
        public struct Shape: Sendable, Hashable, Codable, Comparable {
            public enum Role: String, Sendable, Hashable, Codable { case rail, strap, patch }
            public var layer: String
            public var rect: Rect
            public var role: Role
            public init(layer: String, rect: Rect, role: Role) {
                self.layer = layer
                self.rect = rect
                self.role = role
            }
            public static func < (left: Self, right: Self) -> Bool {
                (left.layer, left.rect, left.role.rawValue) < (right.layer, right.rect, right.role.rawValue)
            }
        }
        public var name: String
        public var use: Use
        /// Shapes at which the net is supplied from outside the design.
        public var sources: [LayerRect]
        public var shapes: [Shape]
        public var vias: [Via]
        public var shields: [Shield]
        public init(name: String, use: Use, sources: [LayerRect], shapes: [Shape], vias: [Via], shields: [Shield] = []) {
            self.name = name
            self.use = use
            self.sources = sources
            self.shapes = shapes
            self.vias = vias
            self.shields = shields
        }
        public static func < (left: Self, right: Self) -> Bool { left.name < right.name }
    }

    /// Returns the domain that supplies a cell with its center at a point.
    ///
    /// - Complexity: O(n) in the number of domains.
    public func domain(at center: Point) -> Domain? {
        domains.first { $0.region.contains(Rect(center.x, center.y, center.x, center.y)) }
    }

    public var designName: String
    public var databaseUnitsPerMicron: Int64
    public var die: Rect
    public var core: Rect
    public var rows: [Row]
    public var tracks: [Tracks]
    public var routingCells: [RoutingCells]
    public var regions: [Region]
    public var blockages: [Blockage]
    public var tapRule: TapRule?
    public var instances: [Instance]
    public var ports: [Port]
    public var nets: [Net]
    /// The rules that nets name.
    public var wireRules: [WireRule]
    public var domains: [Domain]
    public var supplyNets: [SupplyNet]
    /// Via definitions that the technology source does not contain.
    public var viaDefinitions: [ViaDefinition]
    public var fill: [LayerRect]

    public init(designName: String, databaseUnitsPerMicron: Int64, die: Rect, core: Rect, rows: [Row] = [],
                tracks: [Tracks] = [], routingCells: [RoutingCells] = [], regions: [Region] = [], blockages: [Blockage] = [], tapRule: TapRule? = nil,
                instances: [Instance] = [], ports: [Port] = [], nets: [Net] = [], wireRules: [WireRule] = [], domains: [Domain] = [],
                supplyNets: [SupplyNet] = [], viaDefinitions: [ViaDefinition] = [], fill: [LayerRect] = []) {
        self.designName = designName
        self.databaseUnitsPerMicron = databaseUnitsPerMicron
        self.die = die
        self.core = core
        self.rows = rows
        self.tracks = tracks
        self.routingCells = routingCells
        self.regions = regions
        self.blockages = blockages
        self.tapRule = tapRule
        self.instances = instances
        self.ports = ports
        self.nets = nets
        self.wireRules = wireRules
        self.domains = domains
        self.supplyNets = supplyNets
        self.viaDefinitions = viaDefinitions
        self.fill = fill
    }

    /// Returns the state with every collection in identity order.
    public func canonical() -> PhysicalState { canonical { _ in } }

    /// Returns the state with every collection in identity order.
    ///
    /// - Parameter progress: Receives each comparison. Its errors end the operation.
    public func canonical(_ progress: (_ work: Int) throws -> Void) rethrows -> PhysicalState {
        func ordered<Element: Comparable>(_ elements: [Element]) throws -> [Element] {
            try elements.sorted {
                try progress(1)
                return $0 < $1
            }
        }
        func order<Element: Comparable>(_ elements: inout [Element]) throws { elements = try ordered(elements) }
        var state = self
        try order(&state.rows)
        try order(&state.tracks)
        try order(&state.routingCells)
        state.regions = try ordered(regions.map { Region(name: $0.name, rects: try ordered($0.rects), instances: try ordered($0.instances)) })
        try order(&state.blockages)
        try order(&state.instances)
        state.ports = try ordered(ports.map { port in
            var port = port
            try order(&port.shapes)
            return port
        })
        state.nets = try ordered(nets.map { net in
            var net = net
            try order(&net.terminals)
            try order(&net.wires)
            try order(&net.patches)
            try order(&net.vias)
            return net
        })
        state.wireRules = try ordered(wireRules.map { WireRule(name: $0.name, layers: try ordered($0.layers)) })
        try order(&state.domains)
        state.supplyNets = try ordered(supplyNets.map { net in
            var net = net
            try order(&net.sources)
            try order(&net.shapes)
            try order(&net.vias)
            net.shields = try ordered(net.shields.map { Shield(net: $0.net, shapes: try ordered($0.shapes), vias: try ordered($0.vias)) })
            return net
        })
        try order(&state.viaDefinitions)
        try order(&state.fill)
        return state
    }
}
