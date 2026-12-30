import LEF
import PhysicalDesignModel
import TechIR

/// Converts LEF documents to integer process rules and classifies their statements.
public struct ProcessCompiler: Sendable {
    public init() {}

    /// Compiles one technology view with the cell views that belong to it.
    ///
    /// - Throws: `Refusal` when a value is not on the database grid or a required rule is absent.
    public func compile(technology: LEFDocument, cells: [LEFDocument]) throws -> ProcessRules {
        guard technology.hasDatabaseUnitsDeclaration else {
            throw missing("UNITS DATABASE MICRONS", "The technology source declares no database unit.")
        }
        guard let units = Int64(exactly: technology.dbuPerMicron), units > 0 else {
            throw Refusal(.unsupportedStatement, code: "database_units", subject: "UNITS DATABASE MICRONS",
                          "The database unit is not a positive integer.")
        }
        guard let gridValue = technology.manufacturingGrid else {
            throw missing("MANUFACTURINGGRID", "The technology source declares no manufacturing grid.")
        }
        let scale = Scale(units: units)
        let grid = try scale.length(gridValue, "MANUFACTURINGGRID")
        guard grid > 0 else { throw missing("MANUFACTURINGGRID", "The manufacturing grid is zero.") }
        var statements = Statements()
        statements.library(technology)

        var layers: [ProcessRules.Layer] = []
        for source in technology.layers {
            switch source.type {
            case .routing: layers.append(try routing(source, scale, &statements))
            case .cut: layers.append(try cut(source, scale, &statements))
            case .masterslice, .implant, .overlap:
                statements.add("LAYER \(source.type.rawValue)", .irrelevant,
                               "The layer carries no metal between cells.")
            }
            for property in source.properties {
                // LEF58_TYPE names the kind of a well layer. Other properties can hold rules.
                if property.name == "LEF58_TYPE", source.type == .masterslice {
                    statements.add("LAYER PROPERTY LEF58_TYPE", .irrelevant, "It names the kind of a well layer.")
                } else {
                    statements.add("LAYER PROPERTY \(property.name)", subject: source.name, .unsupported,
                                   "The property can hold a rule that this package does not evaluate.")
                }
            }
        }
        // Only layers that take part in the metal stack are constructed on.
        let known = Set(layers.map(\.name))
        var vias: [String: ViaDefinition] = [:]
        for source in technology.vias {
            if let via = try fixedVia(source, known, layers, scale, &statements) { vias[via.name] = via }
        }
        var rules: [String: ProcessRules.ViaRule] = [:]
        for source in technology.viaGenerationRules {
            guard source.routingLayers.count == 2 else {
                statements.add("VIARULE", subject: source.name, .unsupported, "The rule does not name two routing layers.")
                continue
            }
            let order = source.routingLayers.sorted { index($0.layerName, layers) < index($1.layerName, layers) }
            rules[source.name] = ProcessRules.ViaRule(
                name: source.name, lower: order[0].layerName, cut: source.cutLayerName, upper: order[1].layerName,
                lowerEnclosure: Point(try scale.length(order[0].enclosure.overhang1, "VIARULE ENCLOSURE"),
                                      try scale.length(order[0].enclosure.overhang2, "VIARULE ENCLOSURE")),
                upperEnclosure: Point(try scale.length(order[1].enclosure.overhang1, "VIARULE ENCLOSURE"),
                                      try scale.length(order[1].enclosure.overhang2, "VIARULE ENCLOSURE")),
                cutRect: Rect(try scale.length(source.cutRectangle.x1, "VIARULE RECT"),
                              try scale.length(source.cutRectangle.y1, "VIARULE RECT"),
                              try scale.length(source.cutRectangle.x2, "VIARULE RECT"),
                              try scale.length(source.cutRectangle.y2, "VIARULE RECT")),
                cutPitch: Point(try scale.length(source.cutCenterSpacing.x, "VIARULE SPACING"),
                                try scale.length(source.cutCenterSpacing.y, "VIARULE SPACING")))
            statements.add("VIARULE GENERATE", .evaluated, "Arrays are built from it and checked as cuts and metal.")
        }
        var sites: [String: ProcessRules.Site] = [:]
        for site in technology.sites + cells.flatMap(\.sites) {
            guard let width = site.width, let height = site.height else { throw missing("SITE SIZE", "Site \(site.name) has no size.") }
            sites[site.name] = ProcessRules.Site(name: site.name, width: try scale.length(width, "SITE SIZE"),
                                                 height: try scale.length(height, "SITE SIZE"))
            statements.add("SITE", .evaluated, "Rows and cell legality use its size.")
        }
        var masters: [String: ProcessRules.Master] = [:]
        for document in cells {
            statements.library(document)
            for source in document.macros {
                guard masters[source.name] == nil else {
                    throw Refusal(.unsupportedStatement, code: "repeated_master", subject: source.name,
                                  "Two cell views define the master.")
                }
                masters[source.name] = try master(source, known, scale, &statements)
            }
        }
        return ProcessRules(databaseUnitsPerMicron: units, manufacturingGrid: grid, layers: layers, sites: sites,
                            vias: vias, viaRules: rules, masters: masters, statements: statements.sorted)
    }

    // MARK: Layers

    private func routing(_ source: LEFLayerDef, _ scale: Scale, _ statements: inout Statements) throws -> ProcessRules.Layer {
        guard let width = source.width else { throw missing("LAYER WIDTH", "Routing layer \(source.name) has no width.") }
        var rows: [ProcessRules.Layer.SpacingRow] = [], runs: [Int64] = [0]
        if let table = source.spacingTable {
            runs = try table.parallelRunLengths.map { try scale.length($0, "SPACINGTABLE") }
            rows = try table.widthEntries.map { entry in
                ProcessRules.Layer.SpacingRow(width: try scale.length(entry.width, "SPACINGTABLE"),
                                              spacings: try entry.spacings.map { try scale.length($0, "SPACINGTABLE") })
            }
        } else if let spacing = source.spacing {
            rows = [.init(width: 0, spacings: [try scale.length(spacing, "SPACING")])]
        }
        var density: ProcessRules.Layer.Density?
        if source.minimumDensity != nil || source.maximumDensity != nil {
            guard let window = source.densityCheckWindow, let step = source.densityCheckStep else {
                throw missing("DENSITYCHECKWINDOW", "Layer \(source.name) limits density without a window and step.")
            }
            density = .init(minimum: source.minimumDensity.map { Int64(($0 * 10_000).rounded()) },
                            maximum: source.maximumDensity.map { Int64(($0 * 10_000).rounded()) },
                            windowWidth: try scale.length(window.length, "DENSITYCHECKWINDOW"),
                            windowHeight: try scale.length(window.width, "DENSITYCHECKWINDOW"),
                            step: try scale.length(step, "DENSITYCHECKSTEP"))
            statements.add("LAYER DENSITY", .evaluated, "Fill uses the window, step and limits.")
        }
        if !source.enclosures.isEmpty {
            statements.add("LAYER ENCLOSURE", subject: source.name, .unsupported, "An enclosure on a routing layer is not evaluated.")
        }
        statements.add("LAYER WIDTH, MINWIDTH, MAXWIDTH", .evaluated, "Merged metal width.")
        statements.add("LAYER SPACING, SPACINGTABLE", .evaluated, "Distance between merged metal.")
        statements.add("LAYER AREA, MINENCLOSEDAREA", .evaluated, "Area of merged metal and of its holes.")
        statements.add("LAYER DIRECTION, PITCH, OFFSET", .evaluated,
                       "They define tracks and the preferred direction. They forbid no shape.")
        statements.electrical(source)
        return ProcessRules.Layer(
            name: source.name, kind: .routing,
            direction: source.direction.map { $0 == .horizontal ? .horizontal : .vertical },
            pitch: try source.pitch.map { Point(try scale.length($0.x, "PITCH"), try scale.length($0.y, "PITCH")) },
            offset: try source.offset.map { Point(try scale.length($0.x, "OFFSET"), try scale.length($0.y, "OFFSET")) },
            width: try scale.length(width, "WIDTH"), minimumWidth: try source.minwidth.map { try scale.length($0, "MINWIDTH") },
            maximumWidth: try source.maxwidth.map { try scale.length($0, "MAXWIDTH") }, parallelRunLengths: runs,
            spacingRows: rows, minimumArea: try source.area.map { try scale.area($0, "AREA") },
            minimumEnclosedArea: try source.minimumEnclosedAreas.max().map { try scale.area($0, "MINENCLOSEDAREA") },
            density: density)
    }

    private func cut(_ source: LEFLayerDef, _ scale: Scale, _ statements: inout Statements) throws -> ProcessRules.Layer {
        if source.spacingTable != nil {
            statements.add("LAYER SPACINGTABLE", subject: source.name, .unsupported, "A cut spacing table is not evaluated.")
        }
        var enclosures: [ProcessRules.Layer.Enclosure] = []
        for rule in source.enclosures {
            let first = try scale.length(rule.overhang1, "ENCLOSURE"), second = try scale.length(rule.overhang2, "ENCLOSURE")
            guard first >= 0, second >= 0 else {
                statements.add("LAYER ENCLOSURE", subject: source.name, .unsupported, "A negative overhang is not evaluated.")
                continue
            }
            // An unqualified enclosure applies to both neighboring layers.
            if rule.side != .above { enclosures.append(.init(side: .below, first: first, second: second)) }
            if rule.side != .below { enclosures.append(.init(side: .above, first: first, second: second)) }
        }
        statements.add("LAYER WIDTH of cut layers", .evaluated, "Cut size.")
        statements.add("LAYER SPACING of cut layers", .evaluated, "Distance between cuts.")
        statements.add("LAYER ENCLOSURE of cut layers", .evaluated, "Merged metal around cuts.")
        statements.electrical(source)
        let spacing = try source.spacing.map { try scale.length($0, "SPACING") }
        return ProcessRules.Layer(name: source.name, kind: .cut, width: try scale.length(source.width ?? 0, "WIDTH"),
                                  spacingRows: spacing.map { [.init(width: 0, spacings: [$0])] } ?? [], enclosures: enclosures)
    }

    // MARK: Vias

    private func index(_ name: String, _ layers: [ProcessRules.Layer]) -> Int {
        layers.firstIndex { $0.name == name } ?? -1
    }

    private func fixedVia(_ source: LEFViaDef, _ known: Set<String>, _ layers: [ProcessRules.Layer], _ scale: Scale,
                          _ statements: inout Statements) throws -> ViaDefinition? {
        guard source.viaRule == nil, source.layers.count == 3, source.layers.allSatisfy({ known.contains($0.layerName) && $0.polygons.isEmpty }) else {
            statements.add("VIA", subject: source.name, .unsupported,
                           "Only fixed vias with rectangles on two routing layers and one cut layer are used.")
            return nil
        }
        let order = source.layers.sorted { index($0.layerName, layers) < index($1.layerName, layers) }
        func rects(_ layer: LEFViaDef.LEFViaLayer) throws -> [Rect] {
            try layer.rects.map { try scale.rect($0, "VIA RECT") }
        }
        let lower = try rects(order[0]), cuts = try rects(order[1]), upper = try rects(order[2])
        guard lower.count == 1, upper.count == 1, !cuts.isEmpty else {
            statements.add("VIA", subject: source.name, .unsupported, "A via needs one rectangle on each routing layer.")
            return nil
        }
        statements.add("VIA", .evaluated, "Its cuts and metal are checked where it is placed.")
        return ViaDefinition(name: source.name, lower: LayerRect(order[0].layerName, lower[0]),
                             cutLayer: order[1].layerName, cuts: cuts, upper: LayerRect(order[2].layerName, upper[0]))
    }

    // MARK: Masters

    private func master(_ source: LEFMacroDef, _ known: Set<String>, _ scale: Scale,
                        _ statements: inout Statements) throws -> ProcessRules.Master {
        guard let width = source.width, let height = source.height else {
            throw missing("MACRO SIZE", "Master \(source.name) has no size.")
        }
        let origin = Point(try scale.length(source.origin?.x ?? 0, "ORIGIN"), try scale.length(source.origin?.y ?? 0, "ORIGIN"))
        func shapes(_ ports: [LEFPort]) throws -> (metal: [LayerRect], other: Bool) {
            var metal: [LayerRect] = [], other = false
            for port in ports {
                guard port.polygons.isEmpty, port.paths.isEmpty, port.vias.isEmpty else {
                    statements.add("MACRO POLYGON, PATH, VIA", subject: source.name, .unsupported,
                                   "Only rectangles are used from cell abstracts.")
                    continue
                }
                guard known.contains(port.layerName) else {
                    other = true
                    continue
                }
                metal += try port.rects.map { LayerRect(port.layerName, try scale.rect($0, "RECT").offset(by: origin)) }
            }
            return (metal, other)
        }
        var pins: [ProcessRules.Master.Pin] = []
        for pin in source.pins {
            let found = try shapes(pin.ports)
            let use: ProcessRules.Master.Use = switch pin.use {
            case .power: .power
            case .ground: .ground
            case .clock: .clock
            case .analog: .analog
            case .signal, nil: .signal
            }
            let direction: PortDirection = switch pin.direction {
            case .input: .input
            case .output: .output
            case .feedthru: .feedthrough
            case .inout_, nil: .bidirectional
            }
            if pin.taperrule != nil {
                statements.add("PIN TAPERRULE", subject: source.name, .unsupported, "Taper rules are not applied.")
            }
            pins.append(.init(name: pin.name, direction: direction, use: use, shapes: found.metal.sorted(),
                              isWellOnly: found.metal.isEmpty && found.other,
                              gateArea: pin.antennaGateArea, diffusionArea: pin.antennaDiffArea))
        }
        let kind: ProcessRules.Master.Class = switch (source.macroClass, source.subClass) {
        case (.core, "WELLTAP"): .wellTap
        case (.core, "SPACER"): .spacer
        case (.endcap, _): .endCap
        case (.core, _), (nil, _): .core
        case (.pad, _): .pad
        case (.block, _), (.ring, _), (.cover, _): .block
        }
        statements.add("MACRO SIZE, ORIGIN, SITE, SYMMETRY, CLASS", .evaluated, "Cell legality.")
        statements.add("MACRO PIN, OBS", .evaluated, "Shorts, spacing and connectivity.")
        statements.add("MACRO FOREIGN", .evaluated, "It names the layout cell of the stream export.")
        for property in source.properties {
            statements.add("MACRO PROPERTY \(property.key)", subject: source.name, .unsupported,
                           "The property can hold a rule that this package does not evaluate.")
        }
        let foreign = source.foreign?.point
        return ProcessRules.Master(
            name: source.name, kind: kind, width: try scale.length(width, "SIZE"), height: try scale.length(height, "SIZE"),
            site: source.site, isSymmetricAboutX: source.symmetry.contains(.x), isSymmetricAboutY: source.symmetry.contains(.y),
            isSymmetricUnderRotation: source.symmetry.contains(.r90), pins: pins.sorted { $0.name < $1.name },
            obstructions: try shapes(source.obs).metal.sorted(), layoutCell: source.foreign?.cellName ?? source.name,
            layoutOrigin: Point(try scale.length(foreign?.x ?? 0, "FOREIGN") + origin.x,
                                try scale.length(foreign?.y ?? 0, "FOREIGN") + origin.y))
    }

    private func missing(_ statement: String, _ message: String) -> Refusal {
        Refusal(.unsupportedStatement, code: "missing_process_rule", subject: statement, message)
    }

    // MARK: Conversion

    /// Converts microns to exact database units.
    private struct Scale {
        let units: Int64

        func length(_ value: Double, _ statement: String) throws -> Int64 {
            let scaled = value * Double(units), rounded = scaled.rounded()
            guard abs(scaled - rounded) < 1e-4, abs(rounded) < 1e15 else {
                throw Refusal(.unsupportedStatement, code: "value_off_database_grid", subject: statement,
                              "The value \(value) micrometers is not a whole number of database units.")
            }
            return Int64(rounded)
        }

        /// Rounds a minimum area up, so that a passing shape also meets the exact value.
        func area(_ value: Double, _ statement: String) throws -> Int64 {
            let scaled = value * Double(units) * Double(units)
            guard scaled >= 0, scaled < 1e18 else {
                throw Refusal(.unsupportedStatement, code: "value_out_of_range", subject: statement, "The area \(value) is out of range.")
            }
            let rounded = scaled.rounded()
            return Int64(abs(scaled - rounded) < 1e-3 ? rounded : scaled.rounded(.up))
        }

        func rect(_ rect: LEFRect, _ statement: String) throws -> Rect {
            Rect(try length(rect.x1, statement), try length(rect.y1, statement),
                 try length(rect.x2, statement), try length(rect.y2, statement))
        }
    }

    /// Collects one treatment for each statement kind and governed object.
    private struct Statements {
        private var values: Set<ProcessStatement> = []

        var sorted: [ProcessStatement] { values.sorted() }

        mutating func add(_ statement: String, subject: String = "", _ treatment: ProcessStatement.Class, _ reason: String) {
            values.insert(ProcessStatement(statement, subject: subject, treatment, reason))
        }

        mutating func library(_ document: LEFDocument) {
            add("VERSION, BUSBITCHARS, DIVIDERCHAR, UNITS", .evaluated, "The reader applies them.")
            add("MANUFACTURINGGRID", .evaluated, "Positions and shapes.")
            if document.obstructionSpacingUsesMinimumWidth == true {
                add("USEMINSPACING OBS ON", .unsupported, "Obstruction spacing from the minimum width is not evaluated.")
            } else if document.obstructionSpacingUsesMinimumWidth == false {
                add("USEMINSPACING OBS OFF", .evaluated, "Obstruction spacing uses the width of the obstruction.")
            }
            if document.wireExtensionAtPinIsDisabled != nil {
                add("NOWIREEXTENSIONATPIN", .evaluated, "Every wire states its own end extension.")
            }
            for property in document.properties {
                add("PROPERTY \(property.key)", .unsupported, "The library property can hold a rule that this package does not evaluate.")
            }
        }

        mutating func electrical(_ layer: LEFLayerDef) {
            if !layer.antennaStatements.isEmpty {
                add("LAYER ANTENNA", .evaluated, "The antennaRatio check reports it for signal wires.")
            }
            if !layer.currentDensityLimits.isEmpty {
                add("LAYER CURRENTDENSITY", .irrelevant, "Current limits belong to electrical signoff.")
            }
            if layer.resistance != nil || layer.cutResistanceOhms != nil || layer.capacitance != nil || layer.edgeCapacitance != nil {
                add("LAYER RESISTANCE, CAPACITANCE", .irrelevant, "Electrical values; they forbid no shape.")
            }
            if layer.thickness != nil { add("LAYER THICKNESS", .irrelevant, "Vertical size; it forbids no shape.") }
        }
    }
}
