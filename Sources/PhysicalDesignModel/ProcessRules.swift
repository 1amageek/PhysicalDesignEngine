/// The integer rules and cell abstracts of one selected process.
public struct ProcessRules: Sendable {
    /// A routing or cut layer with the rules that the technology source declares.
    public struct Layer: Sendable, Hashable {
        public enum Kind: String, Sendable, Hashable { case routing, cut }
        public enum Direction: String, Sendable, Hashable { case horizontal, vertical }

        /// One row of a spacing table; it applies to shapes wider than `width`.
        public struct SpacingRow: Sendable, Hashable {
            public var width: Int64
            /// Spacings for each parallel run length of the table.
            public var spacings: [Int64]
            public init(width: Int64, spacings: [Int64]) {
                self.width = width
                self.spacings = spacings
            }
        }

        /// The metal that must surround a cut in one arrangement or its rotation.
        public struct Enclosure: Sendable, Hashable {
            public enum Side: String, Sendable, Hashable { case below, above }
            public var side: Side
            public var first: Int64
            public var second: Int64
            public init(side: Side, first: Int64, second: Int64) {
                self.side = side
                self.first = first
                self.second = second
            }
        }

        /// A distance between cuts that applies to a cut with several other cuts nearby.
        public struct AdjacentCutSpacing: Sendable, Hashable {
            public var spacing: Int64
            /// The number of other cuts closer than `within` that activates the rule.
            public var count: Int
            public var within: Int64
            public init(spacing: Int64, count: Int, within: Int64) {
                self.spacing = spacing
                self.count = count
                self.within = within
            }
        }

        /// The number of cuts that a via needs where it touches metal wider than `width`.
        public struct WideMetalCuts: Sendable, Hashable {
            /// The side of the metal from which the via connects, or `nil` for both sides.
            public var side: Enclosure.Side?
            public var count: Int
            public var width: Int64
            /// The distance below which cuts count together, or `nil` when all cuts of a via do.
            public var within: Int64?
            public init(side: Enclosure.Side? = nil, count: Int, width: Int64, within: Int64? = nil) {
                self.side = side
                self.count = count
                self.width = width
                self.within = within
            }
        }

        /// The metal density window rule.
        public struct Density: Sendable, Hashable {
            /// Fractions of the window area in parts per million.
            public var minimum: Int64?
            public var maximum: Int64?
            public var windowWidth: Int64
            public var windowHeight: Int64
            public var step: Int64
            public init(minimum: Int64?, maximum: Int64?, windowWidth: Int64, windowHeight: Int64, step: Int64) {
                self.minimum = minimum
                self.maximum = maximum
                self.windowWidth = windowWidth
                self.windowHeight = windowHeight
                self.step = step
            }
        }

        public var name: String
        public var kind: Kind
        public var direction: Direction?
        public var pitch: Point?
        public var offset: Point?
        /// The default wire width, or the cut size of a cut layer.
        public var width: Int64
        public var minimumWidth: Int64
        public var maximumWidth: Int64?
        public var parallelRunLengths: [Int64]
        public var spacingRows: [SpacingRow]
        public var minimumArea: Int64?
        public var minimumEnclosedArea: Int64?
        public var enclosures: [Enclosure]
        public var adjacentCutSpacing: AdjacentCutSpacing?
        public var wideMetalCuts: [WideMetalCuts]
        public var density: Density?
        /// The metal thickness in microns.
        public var thickness: Double?
        public var antenna: [AntennaRules.Oxide: AntennaRules]

        public init(name: String, kind: Kind, direction: Direction? = nil, pitch: Point? = nil, offset: Point? = nil,
                    width: Int64, minimumWidth: Int64? = nil, maximumWidth: Int64? = nil,
                    parallelRunLengths: [Int64] = [0], spacingRows: [SpacingRow] = [], minimumArea: Int64? = nil,
                    minimumEnclosedArea: Int64? = nil, enclosures: [Enclosure] = [],
                    adjacentCutSpacing: AdjacentCutSpacing? = nil, wideMetalCuts: [WideMetalCuts] = [], density: Density? = nil,
                    thickness: Double? = nil, antenna: [AntennaRules.Oxide: AntennaRules] = [:]) {
            self.thickness = thickness
            self.antenna = antenna
            self.adjacentCutSpacing = adjacentCutSpacing
            self.wideMetalCuts = wideMetalCuts
            self.name = name
            self.kind = kind
            self.direction = direction
            self.pitch = pitch
            self.offset = offset
            self.width = width
            self.minimumWidth = minimumWidth ?? width
            self.maximumWidth = maximumWidth
            self.parallelRunLengths = parallelRunLengths
            self.spacingRows = spacingRows
            self.minimumArea = minimumArea
            self.minimumEnclosedArea = minimumEnclosedArea
            self.enclosures = enclosures
            self.density = density
        }

        /// The largest spacing that any width and run length requires.
        public var maximumSpacing: Int64 { spacingRows.flatMap(\.spacings).max() ?? 0 }

        /// Returns the spacing for the wider of two shapes and their common run length.
        public func spacing(width: Int64, parallelRunLength: Int64) -> Int64 {
            guard let row = spacingRows.last(where: { $0.width < width }) ?? spacingRows.first else { return 0 }
            let column = parallelRunLengths.lastIndex { $0 < parallelRunLength } ?? 0
            return row.spacings[min(column, row.spacings.count - 1)]
        }
    }

    /// A placement site.
    public struct Site: Sendable, Hashable {
        public var name: String
        public var width: Int64
        public var height: Int64
        public init(name: String, width: Int64, height: Int64) {
            self.name = name
            self.width = width
            self.height = height
        }
    }

    /// A rule that builds arrays of cuts between two routing layers.
    public struct ViaRule: Sendable, Hashable {
        public var name: String
        public var lower: String
        public var cut: String
        public var upper: String
        public var lowerEnclosure: Point
        public var upperEnclosure: Point
        /// One cut around the origin.
        public var cutRect: Rect
        /// The distance between cut centers.
        public var cutPitch: Point

        public init(name: String, lower: String, cut: String, upper: String, lowerEnclosure: Point,
                    upperEnclosure: Point, cutRect: Rect, cutPitch: Point) {
            self.name = name
            self.lower = lower
            self.cut = cut
            self.upper = upper
            self.lowerEnclosure = lowerEnclosure
            self.upperEnclosure = upperEnclosure
            self.cutRect = cutRect
            self.cutPitch = cutPitch
        }
    }

    /// The physical abstract of a cell.
    public struct Master: Sendable, Hashable {
        public enum Class: String, Sendable, Hashable { case core, wellTap, endCap, spacer, antenna, block, pad }
        public enum Use: String, Sendable, Hashable { case signal, clock, power, ground, analog }

        public struct Pin: Sendable, Hashable {
            public var name: String
            public var direction: PortDirection
            public var use: Use
            /// Conductor shapes in master coordinates.
            public var shapes: [LayerRect]
            /// Whether the source gives shapes only on layers that do not conduct between cells.
            public var isWellOnly: Bool
            /// The areas behind the pin, or `nil` when the source declares none.
            public var antenna: PinAntenna?

            public init(name: String, direction: PortDirection, use: Use, shapes: [LayerRect], isWellOnly: Bool = false,
                        antenna: PinAntenna? = nil) {
                self.antenna = antenna
                self.name = name
                self.direction = direction
                self.use = use
                self.shapes = shapes
                self.isWellOnly = isWellOnly
            }
        }

        /// A part of a well in master coordinates.
        public struct Well: Sendable, Hashable, Comparable {
            public enum Kind: String, Sendable, Hashable { case n, p }
            public var kind: Kind
            public var rect: Rect
            /// The pin that the source gives the shape to.
            public var pin: String?
            public init(kind: Kind, rect: Rect, pin: String? = nil) {
                self.kind = kind
                self.rect = rect
                self.pin = pin
            }
            public static func < (left: Self, right: Self) -> Bool {
                (left.kind.rawValue, left.rect, left.pin ?? "") < (right.kind.rawValue, right.rect, right.pin ?? "")
            }
        }

        /// Metal that blocks other nets.
        public struct Obstruction: Sendable, Hashable, Comparable {
            public var shape: LayerRect
            /// The spacing condition that replaces the layer rules around the shape.
            public var condition: SpacingCondition?
            public init(_ shape: LayerRect, condition: SpacingCondition? = nil) {
                self.shape = shape
                self.condition = condition
            }
            public static func < (left: Self, right: Self) -> Bool { left.shape < right.shape }
        }

        public enum SpacingCondition: Sendable, Hashable {
            /// The least distance to any other metal.
            case minimumSpacing(Int64)
            /// The width that the spacing rules assume for the shape.
            case effectiveWidth(Int64)
        }

        public var name: String
        public var kind: Class
        public var width: Int64
        public var height: Int64
        public var site: String?
        public var isSymmetricAboutX: Bool
        public var isSymmetricAboutY: Bool
        public var isSymmetricUnderRotation: Bool
        public var pins: [Pin]
        public var obstructions: [Obstruction]
        public var wells: [Well]
        /// The layout cell and the position of its origin in master coordinates.
        public var layoutCell: String
        public var layoutOrigin: Point

        public init(name: String, kind: Class, width: Int64, height: Int64, site: String?,
                    isSymmetricAboutX: Bool, isSymmetricAboutY: Bool, isSymmetricUnderRotation: Bool,
                    pins: [Pin], obstructions: [Obstruction], wells: [Well] = [], layoutCell: String, layoutOrigin: Point) {
            self.name = name
            self.kind = kind
            self.width = width
            self.height = height
            self.site = site
            self.isSymmetricAboutX = isSymmetricAboutX
            self.isSymmetricAboutY = isSymmetricAboutY
            self.isSymmetricUnderRotation = isSymmetricUnderRotation
            self.pins = pins
            self.obstructions = obstructions
            self.wells = wells
            self.layoutCell = layoutCell
            self.layoutOrigin = layoutOrigin
        }

        /// Returns whether the source permits the orientation.
        public func permits(_ orientation: Orientation) -> Bool {
            switch orientation {
            case .n: true
            case .fn: isSymmetricAboutY
            case .fs: isSymmetricAboutX
            case .s: isSymmetricAboutX && isSymmetricAboutY
            case .e, .w, .fe, .fw: isSymmetricUnderRotation
            }
        }
    }

    public var databaseUnitsPerMicron: Int64
    public var manufacturingGrid: Int64
    /// Routing and cut layers from bottom to top.
    public var layers: [Layer] {
        didSet { layerIndices = Self.indices(of: layers) }
    }
    public var sites: [String: Site]
    public var vias: [String: ViaDefinition]
    public var viaRules: [String: ViaRule]
    public var masters: [String: Master]
    public var statements: [ProcessStatement]

    public init(databaseUnitsPerMicron: Int64, manufacturingGrid: Int64, layers: [Layer], sites: [String: Site],
                vias: [String: ViaDefinition], viaRules: [String: ViaRule], masters: [String: Master],
                statements: [ProcessStatement]) {
        self.databaseUnitsPerMicron = databaseUnitsPerMicron
        self.manufacturingGrid = manufacturingGrid
        self.layers = layers
        self.sites = sites
        self.vias = vias
        self.viaRules = viaRules
        self.masters = masters
        self.statements = statements
        layerIndices = Self.indices(of: layers)
    }

    private var layerIndices: [String: Int]

    private static func indices(of layers: [Layer]) -> [String: Int] {
        Dictionary(layers.enumerated().map { ($0.element.name, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }

    public func layerIndex(_ name: String) -> Int? { layerIndices[name] }
    public func layer(_ name: String) -> Layer? { layerIndices[name].map { layers[$0] } }

    /// Returns the routing layers directly below and above a cut layer.
    public func neighbors(ofCut index: Int) -> (below: Int, above: Int)? {
        guard let below = layers[..<index].lastIndex(where: { $0.kind == .routing }),
              let above = layers[(index + 1)...].firstIndex(where: { $0.kind == .routing }) else { return nil }
        return (below, above)
    }

    /// Returns whether a via joins the routing layers directly below and above its cut layer.
    public func joinsNeighbors(_ via: ViaDefinition) -> Bool {
        guard let cut = layerIndex(via.cutLayer), layers[cut].kind == .cut, let neighbors = neighbors(ofCut: cut) else { return false }
        return layers[neighbors.below].name == via.lower.layer && layers[neighbors.above].name == via.upper.layer
    }
}
