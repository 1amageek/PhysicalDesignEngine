import PhysicalDesignModel

/// The caller's decisions for a power grid. Lengths are database units.
public struct PowerGridParameters: Sendable, Hashable, Codable {
    public struct Supply: Sendable, Hashable, Codable {
        public var name: String
        public var use: PhysicalState.SupplyNet.Use

        public init(name: String, use: PhysicalState.SupplyNet.Use) {
            self.name = name
            self.use = use
        }
    }

    /// Metal over the supply pins at the row boundaries.
    public struct Rails: Sendable, Hashable, Codable {
        public var layer: String
        public var width: Int64

        public init(layer: String, width: Int64) {
            self.layer = layer
            self.width = width
        }
    }

    /// Groups of parallel wires, one wire for each net of `nets` in order.
    public struct Straps: Sendable, Hashable, Codable {
        public var layer: String
        public var nets: [String]
        public var width: Int64
        /// The distance between neighboring wires of a group.
        public var spacing: Int64
        /// The distance between groups.
        public var pitch: Int64
        /// The center of the first wire from the domain edge.
        public var offset: Int64

        public init(layer: String, nets: [String], width: Int64, spacing: Int64, pitch: Int64, offset: Int64) {
            self.layer = layer
            self.nets = nets
            self.width = width
            self.spacing = spacing
            self.pitch = pitch
            self.offset = offset
        }
    }

    /// Vias at every crossing of two grid layers of one net.
    ///
    /// Supply pins of macros on the lower layer are connected like grid metal.
    public struct Connection: Sendable, Hashable, Codable {
        public var from: String
        public var to: String
        /// One generate rule for each cut layer from bottom to top.
        public var rules: [String]

        public init(from: String, to: String, rules: [String]) {
            self.from = from
            self.to = to
            self.rules = rules
        }
    }

    /// The straps of a layer at which a net is supplied from outside.
    public struct Source: Sendable, Hashable, Codable {
        public var net: String
        public var layer: String

        public init(net: String, layer: String) {
            self.net = net
            self.layer = layer
        }
    }

    /// One supply domain with its grid.
    public struct Domain: Sendable, Hashable, Codable {
        public var name: String
        /// The region, or the core when absent.
        public var region: Rect?
        /// Supply net for each supply pin name.
        public var pinNets: [String: String]
        public var rails: Rails
        public var straps: [Straps]
        public var connections: [Connection]
        public var sources: [Source]
        /// The distance between a strap and a macro that has metal on the layer of the strap.
        /// It is required when such a macro lies in the domain.
        public var macroHalo: Int64?

        public init(name: String, region: Rect? = nil, pinNets: [String: String], rails: Rails, straps: [Straps],
                    connections: [Connection], sources: [Source], macroHalo: Int64? = nil) {
            self.macroHalo = macroHalo
            self.name = name
            self.region = region
            self.pinNets = pinNets
            self.rails = rails
            self.straps = straps
            self.connections = connections
            self.sources = sources
        }
    }

    public var supplies: [Supply]
    public var domains: [Domain]

    public init(supplies: [Supply], domains: [Domain]) {
        self.supplies = supplies
        self.domains = domains
    }
}
