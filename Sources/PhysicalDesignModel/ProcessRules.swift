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
        public var density: Density?

        public init(name: String, kind: Kind, direction: Direction? = nil, pitch: Point? = nil, offset: Point? = nil,
                    width: Int64, minimumWidth: Int64? = nil, maximumWidth: Int64? = nil,
                    parallelRunLengths: [Int64] = [0], spacingRows: [SpacingRow] = [], minimumArea: Int64? = nil,
                    minimumEnclosedArea: Int64? = nil, enclosures: [Enclosure] = [], density: Density? = nil) {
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
        public enum Class: String, Sendable, Hashable { case core, wellTap, endCap, spacer, block, pad }
        public enum Use: String, Sendable, Hashable { case signal, clock, power, ground, analog }

        public struct Pin: Sendable, Hashable {
            public var name: String
            public var direction: PortDirection
            public var use: Use
            /// Conductor shapes in master coordinates.
            public var shapes: [LayerRect]
            /// Whether the source gives shapes only on layers that do not conduct between cells.
            public var isWellOnly: Bool
            public var gateArea: Double?
            public var diffusionArea: Double?

            public init(name: String, direction: PortDirection, use: Use, shapes: [LayerRect], isWellOnly: Bool = false,
                        gateArea: Double? = nil, diffusionArea: Double? = nil) {
                self.name = name
                self.direction = direction
                self.use = use
                self.shapes = shapes
                self.isWellOnly = isWellOnly
                self.gateArea = gateArea
                self.diffusionArea = diffusionArea
            }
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
        public var obstructions: [LayerRect]
        /// The layout cell and the position of its origin in master coordinates.
        public var layoutCell: String
        public var layoutOrigin: Point

        public init(name: String, kind: Class, width: Int64, height: Int64, site: String?,
                    isSymmetricAboutX: Bool, isSymmetricAboutY: Bool, isSymmetricUnderRotation: Bool,
                    pins: [Pin], obstructions: [LayerRect], layoutCell: String, layoutOrigin: Point) {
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
    public var layers: [Layer]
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
        layerIndices = Dictionary(uniqueKeysWithValues: layers.enumerated().map { ($1.name, $0) })
    }

    private let layerIndices: [String: Int]

    public func layerIndex(_ name: String) -> Int? { layerIndices[name] }
    public func layer(_ name: String) -> Layer? { layerIndices[name].map { layers[$0] } }

    /// Returns the routing layers directly below and above a cut layer.
    public func neighbors(ofCut index: Int) -> (below: Int, above: Int)? {
        guard let below = layers[..<index].lastIndex(where: { $0.kind == .routing }),
              let above = layers[(index + 1)...].firstIndex(where: { $0.kind == .routing }) else { return nil }
        return (below, above)
    }
}
