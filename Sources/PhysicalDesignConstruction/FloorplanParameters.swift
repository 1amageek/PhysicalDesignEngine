import PhysicalDesignModel

/// The caller's decisions for a floorplan. Lengths are database units.
public struct FloorplanParameters: Sendable, Hashable, Codable {
    /// The outline of the design.
    public enum Outline: Sendable, Hashable, Codable {
        case explicit(die: Rect, core: Rect)
        /// The core is sized from the area of the mapped cells; margins are left, bottom, right, top.
        case utilization(partsPerMillion: Int64, heightPerWidthPartsPerMillion: Int64, margins: [Int64])

        private enum CodingKeys: String, CodingKey {
            case die, core, utilizationPPM, heightPerWidthPPM, margins
        }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            if values.contains(.die) || values.contains(.core) {
                self = .explicit(die: try values.decode(Rect.self, forKey: .die), core: try values.decode(Rect.self, forKey: .core))
            } else {
                self = .utilization(partsPerMillion: try values.decode(Int64.self, forKey: .utilizationPPM),
                                    heightPerWidthPartsPerMillion: try values.decode(Int64.self, forKey: .heightPerWidthPPM),
                                    margins: try values.decode([Int64].self, forKey: .margins))
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .explicit(let die, let core):
                try values.encode(die, forKey: .die)
                try values.encode(core, forKey: .core)
            case .utilization(let utilization, let aspect, let margins):
                try values.encode(utilization, forKey: .utilizationPPM)
                try values.encode(aspect, forKey: .heightPerWidthPPM)
                try values.encode(margins, forKey: .margins)
            }
        }
    }

    /// Ports in the given order, evenly spaced on the tracks of one die edge.
    public struct PortEdge: Sendable, Hashable, Codable {
        public enum Edge: String, Sendable, Hashable, Codable { case west, east, south, north }
        public var edge: Edge
        public var layer: String
        /// The first and last coordinate that a port center can have.
        public var from: Int64
        public var to: Int64
        /// The extent of a port along and into the die edge.
        public var width: Int64
        public var depth: Int64
        public var ports: [String]

        public init(edge: Edge, layer: String, from: Int64, to: Int64, width: Int64, depth: Int64, ports: [String]) {
            self.edge = edge
            self.layer = layer
            self.from = from
            self.to = to
            self.width = width
            self.depth = depth
            self.ports = ports
        }
    }

    /// A port with exact metal.
    public struct PortShape: Sendable, Hashable, Codable {
        public var port: String
        public var layer: String
        public var rect: Rect

        public init(port: String, layer: String, rect: Rect) {
            self.port = port
            self.layer = layer
            self.rect = rect
        }
    }

    /// A fixed macro.
    public struct MacroPose: Sendable, Hashable, Codable {
        public var instance: String
        public var at: Point
        public var orientation: Orientation
        /// The distance around the macro that rows leave free.
        public var halo: Int64

        public init(instance: String, at: Point, orientation: Orientation, halo: Int64) {
            self.instance = instance
            self.at = at
            self.orientation = orientation
            self.halo = halo
        }
    }

    /// Well taps in every row.
    public struct Taps: Sendable, Hashable, Codable {
        public var master: String
        /// The largest permitted distance from a point of a row to a tap.
        public var distance: Int64

        public init(master: String, distance: Int64) {
            self.master = master
            self.distance = distance
        }
    }

    /// Cells at both ends of every row.
    public struct EndCaps: Sendable, Hashable, Codable {
        public var left: String
        public var right: String

        public init(left: String, right: String) {
            self.left = left
            self.right = right
        }
    }

    public var outline: Outline
    public var site: String
    /// The orientation of the lowest row; the next rows alternate with its reflection about the horizontal axis.
    public var firstRowOrientation: Orientation
    /// Explicit tracks. When absent, the technology pitch and offset define them.
    public var tracks: [PhysicalState.Tracks]?
    public var portEdges: [PortEdge]
    public var portShapes: [PortShape]
    public var macros: [MacroPose]
    public var regions: [PhysicalState.Region]
    public var blockages: [PhysicalState.Blockage]
    public var taps: Taps?
    public var endCaps: EndCaps?

    public init(outline: Outline, site: String, firstRowOrientation: Orientation, tracks: [PhysicalState.Tracks]? = nil,
                portEdges: [PortEdge], portShapes: [PortShape] = [], macros: [MacroPose] = [],
                regions: [PhysicalState.Region] = [], blockages: [PhysicalState.Blockage] = [], taps: Taps? = nil,
                endCaps: EndCaps? = nil) {
        self.outline = outline
        self.site = site
        self.firstRowOrientation = firstRowOrientation
        self.tracks = tracks
        self.portEdges = portEdges
        self.portShapes = portShapes
        self.macros = macros
        self.regions = regions
        self.blockages = blockages
        self.taps = taps
        self.endCaps = endCaps
    }
}
