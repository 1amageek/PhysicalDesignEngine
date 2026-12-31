import LEF
import PhysicalDesignModel
import TechIR

/// Converts LEF documents to integer process rules and classifies their statements.
public struct ProcessCompiler: Sendable {
    public init() {}

    /// Compiles one technology view with the cell views that belong to it.
    ///
    /// - Throws: `Refusal` when a value is not on the database grid or a required rule is absent.
    public func compile(technology: LEFDocument, cells: [LEFDocument], budget: ExecutionBudget) throws -> ProcessRules {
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
        for cell in cells { try repeated(cell, technology, &statements) }
        try requireUnique(technology)

        var layers: [ProcessRules.Layer] = []
        for source in technology.layers {
            try budget.spend()
            let cutSize = source.type == .cut && source.width == nil ? try viaCutSize(on: source.name, technology, scale) : nil
            switch source.type {
            case .routing: layers.append(try routing(source, scale, &statements))
            case .cut: layers.append(try cut(source, size: cutSize, scale, &statements))
            case .masterslice, .implant, .overlap:
                statements.add("LAYER \(source.type.rawValue)", scope: .layer, .irrelevant,
                               "The layer carries no metal between cells.")
            }
            for property in source.properties {
                // LEF58_TYPE names the kind of a well layer. Other properties can hold rules.
                if property.name == "LEF58_TYPE", source.type == .masterslice {
                    statements.add("LAYER PROPERTY LEF58_TYPE", scope: .layer, .evaluated, "It names the kind of a well layer.")
                } else {
                    statements.add("LAYER PROPERTY \(property.name)", scope: .layer, subject: source.name, .unsupported,
                                   "The property can hold a rule that this package does not evaluate.")
                }
            }
        }
        // Only layers that take part in the metal stack are constructed on.
        let known = Set(layers.map(\.name)), declared = Set(technology.layers.map(\.name))
        let wells = Dictionary(uniqueKeysWithValues: technology.layers.compactMap { source -> (String, ProcessRules.Master.Well.Kind)? in
            switch source.subtype {
            case .nwell: (source.name, .n)
            case .pwell: (source.name, .p)
            default: nil
            }
        })
        var vias: [String: ViaDefinition] = [:]
        for source in technology.vias {
            try budget.spend(source.layers.reduce(1) { $0 + $1.rects.count })
            if let via = try fixedVia(source, known, layers, scale, &statements) { vias[via.name] = via }
        }
        var rules: [String: ProcessRules.ViaRule] = [:]
        for source in technology.viaGenerationRules {
            guard source.routingLayers.count == 2 else {
                statements.add("VIARULE", scope: .via, subject: source.name, .unsupported, "The rule does not name two routing layers.")
                continue
            }
            let order = source.routingLayers.sorted { index($0.layerName, layers) < index($1.layerName, layers) }
            guard isStack([order[0].layerName, source.cutLayerName, order[1].layerName], layers) else {
                statements.add("VIARULE", scope: .via, subject: source.name, .unsupported, Self.stackReason)
                continue
            }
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
            statements.add("VIARULE GENERATE", scope: .library, .evaluated, "Arrays are built from it and checked as cuts and metal.")
        }
        var sites: [String: ProcessRules.Site] = [:]
        for site in technology.sites + cells.flatMap(\.sites) {
            guard let width = site.width, let height = site.height, width > 0, height > 0 else {
                throw missing("SITE SIZE", "Site \(site.name) has no size.")
            }
            let size = ProcessRules.Site(name: site.name, width: try scale.length(width, "SITE SIZE"), height: try scale.length(height, "SITE SIZE"))
            guard sites[site.name].map({ $0 == size }) ?? true else {
                throw conflicting("SITE \(site.name)", "The process views give the site two sizes.")
            }
            sites[site.name] = size
            statements.add("SITE", scope: .library, .evaluated, "Rows and cell legality use its size.")
        }
        let obstructionCondition = try obstructionCondition([technology] + cells, &statements)
        var masters: [String: ProcessRules.Master] = [:]
        for document in [technology] + cells {
            statements.library(document)
            for source in document.macros {
                try budget.spend((source.pins.flatMap(\.ports) + source.obs).reduce(source.pins.count + 1) { $0 + $1.rects.count + 1 })
                guard masters[source.name] == nil else {
                    throw Refusal(.unsupportedStatement, code: "repeated_master", subject: source.name,
                                  "Two statements define the master.")
                }
                masters[source.name] = try master(source, known, declared, wells, obstructionCondition, scale, &statements)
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
            statements.add("LAYER DENSITY", scope: .layer, .evaluated, "Fill uses the window, step and limits.")
        }
        if !source.enclosures.isEmpty {
            statements.add("LAYER ENCLOSURE", scope: .layer, subject: source.name, .unsupported, "An enclosure on a routing layer is not evaluated.")
        }
        if !source.adjacentCutSpacings.isEmpty || !source.preferredEnclosures.isEmpty {
            statements.add("LAYER ADJACENTCUTS, PREFERENCLOSURE", scope: .layer, subject: source.name, .unsupported, "A cut rule on a routing layer is not evaluated.")
        }
        let wideMetalCuts = try source.minimumCuts.map { rule in
            ProcessRules.Layer.WideMetalCuts(side: rule.connection.map { $0 == .above ? .above : .below }, count: rule.minimumCount,
                                             width: try scale.length(rule.width, "MINIMUMCUT"),
                                             within: try rule.within.map { try scale.length($0, "MINIMUMCUT") })
        }
        if !wideMetalCuts.isEmpty { statements.add("LAYER MINIMUMCUT", scope: .layer, .evaluated, "Cut count of each via on wide metal.") }
        statements.add("LAYER WIDTH, MINWIDTH, MAXWIDTH", scope: .layer, .evaluated, "Merged metal width.")
        statements.add("LAYER SPACING, SPACINGTABLE", scope: .layer, .evaluated, "Distance between merged metal.")
        statements.add("LAYER AREA, MINENCLOSEDAREA", scope: .layer, .evaluated, "Area of merged metal and of its holes.")
        statements.add("LAYER DIRECTION, PITCH, OFFSET", scope: .layer, .evaluated,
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
            wideMetalCuts: wideMetalCuts, density: density, thickness: source.thickness,
            antenna: AntennaCompiler.rules(source.antennaStatements))
    }

    private func cut(_ source: LEFLayerDef, size: Int64?, _ scale: Scale, _ statements: inout Statements) throws -> ProcessRules.Layer {
        if source.spacingTable != nil {
            statements.add("LAYER SPACINGTABLE", scope: .layer, subject: source.name, .unsupported, "A cut spacing table is not evaluated.")
        }
        var enclosures: [ProcessRules.Layer.Enclosure] = []
        for rule in source.enclosures {
            let first = try scale.length(rule.overhang1, "ENCLOSURE"), second = try scale.length(rule.overhang2, "ENCLOSURE")
            guard first >= 0, second >= 0 else {
                statements.add("LAYER ENCLOSURE", scope: .layer, subject: source.name, .unsupported, "A negative overhang is not evaluated.")
                continue
            }
            // An unqualified enclosure applies to both neighboring layers.
            if rule.side != .above { enclosures.append(.init(side: .below, first: first, second: second)) }
            if rule.side != .below { enclosures.append(.init(side: .above, first: first, second: second)) }
        }
        if !source.preferredEnclosures.isEmpty {
            statements.add("LAYER PREFERENCLOSURE", scope: .layer, .irrelevant, "A recommendation for yield; it forbids no shape.")
        }
        var adjacent: ProcessRules.Layer.AdjacentCutSpacing?
        for rule in source.adjacentCutSpacings {
            guard !rule.exemptsSameSupplyNet else {
                statements.add("LAYER SPACING ADJACENTCUTS EXCEPTSAMEPGNET", scope: .layer, subject: source.name, .unsupported,
                               "The exemption of supply nets is not evaluated.")
                continue
            }
            adjacent = .init(spacing: try scale.length(rule.spacing, "SPACING ADJACENTCUTS"), count: rule.adjacentCutCount,
                             within: try scale.length(rule.within, "SPACING ADJACENTCUTS"))
            statements.add("LAYER SPACING ADJACENTCUTS", scope: .layer, .evaluated, "Distance of a cut with several cuts nearby.")
        }
        if source.adjacentCutSpacings.count > 1 {
            statements.add("LAYER SPACING ADJACENTCUTS, repeated", scope: .layer, subject: source.name, .unsupported, "Only one rule of a layer is evaluated.")
        }
        for (name, isPresent) in [
            ("AREA", source.area != nil), ("MINENCLOSEDAREA", !source.minimumEnclosedAreas.isEmpty), ("MINWIDTH", source.minwidth != nil),
            ("MAXWIDTH", source.maxwidth != nil), ("MINIMUMCUT", !source.minimumCuts.isEmpty),
            ("DENSITY", source.minimumDensity != nil || source.maximumDensity != nil),
        ] where isPresent {
            statements.add("LAYER \(name)", scope: .layer, subject: source.name, .unsupported, "The rule is not evaluated on a cut layer.")
        }
        let width: Int64
        if let declared = source.width {
            width = try scale.length(declared, "WIDTH")
            statements.add("LAYER WIDTH of cut layers", scope: .layer, .evaluated, "Cut size.")
        } else if let size {
            width = size
            statements.add("LAYER WIDTH of cut layers, absent", scope: .layer, subject: source.name, .evaluated,
                           "The vias of the technology agree on the cut size.")
        } else {
            width = 0
            statements.add("LAYER WIDTH of cut layers, absent", scope: .layer, subject: source.name, .unsupported,
                           "No statement of the technology gives one cut size.")
        }
        statements.add("LAYER SPACING of cut layers", scope: .layer, .evaluated, "Distance between cuts.")
        statements.add("LAYER ENCLOSURE of cut layers", scope: .layer, .evaluated, "Merged metal around cuts.")
        statements.electrical(source)
        let spacing = try source.spacing.map { try scale.length($0, "SPACING") }
        return ProcessRules.Layer(name: source.name, kind: .cut, width: width,
                                  spacingRows: spacing.map { [.init(width: 0, spacings: [$0])] } ?? [], enclosures: enclosures,
                                  adjacentCutSpacing: adjacent, antenna: AntennaCompiler.rules(source.antennaStatements))
    }

    /// Returns the size of the square cuts that all vias of the technology have on a layer.
    private func viaCutSize(on layer: String, _ technology: LEFDocument, _ scale: Scale) throws -> Int64? {
        let fixed = technology.vias.flatMap(\.layers).filter { $0.layerName == layer }.flatMap(\.rects).map { ($0.x2 - $0.x1, $0.y2 - $0.y1) }
        let generated = technology.viaGenerationRules.filter { $0.cutLayerName == layer }.map(\.cutRectangle).map { ($0.x2 - $0.x1, $0.y2 - $0.y1) }
        let sizes = try Set((fixed + generated).flatMap { [try scale.length($0.0, "VIA RECT"), try scale.length($0.1, "VIA RECT")] })
        return sizes.count == 1 ? sizes.first : nil
    }

    // MARK: Vias

    private func index(_ name: String, _ layers: [ProcessRules.Layer]) -> Int {
        layers.firstIndex { $0.name == name } ?? -1
    }

    private static let stackReason = "The via does not join a cut layer with the routing layers directly below and above it."

    /// Returns whether three layers in ascending order are a cut layer between its two routing layers.
    private func isStack(_ names: [String], _ layers: [ProcessRules.Layer]) -> Bool {
        let first = index(names[0], layers)
        guard first >= 0, index(names[1], layers) == first + 1, index(names[2], layers) == first + 2 else { return false }
        return layers[first].kind == .routing && layers[first + 1].kind == .cut && layers[first + 2].kind == .routing
    }

    private func fixedVia(_ source: LEFViaDef, _ known: Set<String>, _ layers: [ProcessRules.Layer], _ scale: Scale,
                          _ statements: inout Statements) throws -> ViaDefinition? {
        // A via can name one layer several times, for example once for each cut.
        let names = Set(source.layers.map(\.layerName))
        guard source.viaRule == nil, names.count == 3, names.isSubset(of: known), source.layers.allSatisfy(\.polygons.isEmpty) else {
            statements.add("VIA", scope: .via, subject: source.name, .unsupported,
                           "Only fixed vias with rectangles on two routing layers and one cut layer are used.")
            return nil
        }
        let order = names.sorted { index($0, layers) < index($1, layers) }
        func rects(_ layer: String) throws -> [Rect] {
            try source.layers.filter { $0.layerName == layer }.flatMap(\.rects).map { try scale.rect($0, "VIA RECT") }
        }
        guard isStack(order, layers) else {
            statements.add("VIA", scope: .via, subject: source.name, .unsupported, Self.stackReason)
            return nil
        }
        let lower = try rects(order[0]), cuts = try rects(order[1]), upper = try rects(order[2])
        guard lower.count == 1, upper.count == 1, !cuts.isEmpty else {
            statements.add("VIA", scope: .via, subject: source.name, .unsupported, "A via needs one rectangle on each routing layer.")
            return nil
        }
        if source.resistance != nil { statements.add("VIA RESISTANCE", scope: .via, .irrelevant, "Electrical value; it forbids no shape.") }
        if source.layers.contains(where: { $0.rects.contains { $0.mask != nil } }) {
            statements.add("VIA MASK", scope: .via, subject: source.name, .unsupported, "Mask colors are not evaluated.")
        }
        statements.add("VIA", scope: .via, .evaluated, "Its cuts and metal are checked where it is placed.")
        return ViaDefinition(name: source.name, lower: LayerRect(order[0], lower[0]),
                             cutLayer: order[1], cuts: cuts, upper: LayerRect(order[2], upper[0]))
    }

    // MARK: Masters

    private func master(_ source: LEFMacroDef, _ known: Set<String>, _ declared: Set<String>, _ wellLayers: [String: ProcessRules.Master.Well.Kind],
                        _ obstructionCondition: ProcessRules.Master.SpacingCondition?, _ scale: Scale,
                        _ statements: inout Statements) throws -> ProcessRules.Master {
        guard let width = source.width, let height = source.height else {
            throw missing("MACRO SIZE", "Master \(source.name) has no size.")
        }
        let origin = Point(try scale.length(source.origin?.x ?? 0, "ORIGIN"), try scale.length(source.origin?.y ?? 0, "ORIGIN"))
        var wells: [ProcessRules.Master.Well] = []
        func shapes(_ ports: [LEFPort], pin: String? = nil) throws -> (metal: [ProcessRules.Master.Obstruction], other: Bool) {
            var metal: [ProcessRules.Master.Obstruction] = [], other = false
            for port in ports {
                guard port.polygons.isEmpty, port.paths.isEmpty, port.vias.isEmpty else {
                    statements.add("MACRO POLYGON, PATH, VIA", scope: .master, subject: source.name, .unsupported,
                                   "Only rectangles are used from cell abstracts.")
                    continue
                }
                guard declared.contains(port.layerName) else {
                    statements.add("MACRO LAYER \(port.layerName)", scope: .master, subject: source.name, .unsupported,
                                   "The technology view does not declare the layer of the shape.")
                    continue
                }
                guard known.contains(port.layerName) else {
                    other = true
                    if let kind = wellLayers[port.layerName] {
                        wells += try port.rects.map { .init(kind: kind, rect: try scale.rect($0, "RECT", offset: origin), pin: pin) }
                    }
                    continue
                }
                if port.admitsSupplyRouting {
                    statements.add("OBS LAYER EXCEPTPGNET", scope: .master, subject: source.name, .unsupported,
                                   "The exemption of supply routing is not evaluated.")
                }
                let condition: ProcessRules.Master.SpacingCondition? = switch port.spacingCondition {
                case .minimumSpacing(let value): .minimumSpacing(try scale.length(value, "LAYER SPACING"))
                case .effectiveWidth(let value): .effectiveWidth(try scale.length(value, "LAYER DESIGNRULEWIDTH"))
                case nil: nil
                }
                metal += try port.rects.map {
                    .init(LayerRect(port.layerName, try scale.rect($0, "RECT", offset: origin)), condition: condition)
                }
            }
            return (metal, other)
        }
        var pins: [ProcessRules.Master.Pin] = []
        for pin in source.pins {
            let found = try shapes(pin.ports, pin: pin.name)
            let use: ProcessRules.Master.Use = switch pin.use {
            case .power: .power
            case .ground: .ground
            case .clock: .clock
            case .analog: .analog
            case .signal, nil: .signal
            }
            // The standard gives a pin without a direction the direction of an input.
            let direction: PortDirection = switch pin.direction {
            case .input, nil: .input
            case .output: .output
            case .feedthru: .feedthrough
            case .inout_: .bidirectional
            }
            if found.metal.contains(where: { $0.condition != nil }) {
                statements.add("PIN LAYER SPACING, DESIGNRULEWIDTH", scope: .master, subject: source.name, .unsupported,
                               "A spacing condition of a pin shape is not evaluated.")
            }
            if !pin.antennaStatements.isEmpty {
                statements.add("PIN ANTENNA", scope: .master, .evaluated, "Antenna ratios of signal nets.")
            }
            if pin.netExpression != nil {
                statements.add("PIN NETEXPR", scope: .master, .irrelevant, "The supply domains of the request name the net of each supply pin.")
            }
            if pin.taperrule != nil {
                statements.add("PIN TAPERRULE", scope: .master, subject: source.name, .unsupported, "Taper rules are not applied.")
            }
            pins.append(.init(name: pin.name, direction: direction, use: use, shapes: found.metal.map(\.shape).sorted(),
                              isWellOnly: found.metal.isEmpty && found.other,
                              antenna: AntennaCompiler.pin(pin.antennaStatements)))
        }
        let kind: ProcessRules.Master.Class = switch (source.macroClass, source.subClass) {
        case (.core, "WELLTAP"): .wellTap
        case (.core, "SPACER"): .spacer
        case (.core, "ANTENNACELL"): .antenna
        case (.endcap, _): .endCap
        case (.core, _), (nil, _): .core
        case (.pad, _): .pad
        case (.block, _), (.ring, _), (.cover, _): .block
        }
        statements.add("MACRO SIZE, ORIGIN, SITE, SYMMETRY, CLASS", scope: .master, .evaluated, "Cell legality.")
        statements.add("MACRO PIN, OBS", scope: .master, .evaluated, "Shorts, spacing and connectivity.")
        statements.add("MACRO FOREIGN", scope: .master, .evaluated, "It names the layout cell of the stream export.")
        // The standard reserves this prefix for properties that hold rules. Other names belong to the tool that wrote them.
        for property in source.properties where !property.key.uppercased().hasPrefix("LEF5") {
            statements.add("MACRO PROPERTY \(property.key)", scope: .master, .irrelevant, "A note of the source tool; the standard gives it no meaning.")
        }
        for property in source.properties where property.key.uppercased().hasPrefix("LEF5") {
            statements.add("MACRO PROPERTY \(property.key)", scope: .master, subject: source.name, .unsupported,
                           "The property can hold a rule that this package does not evaluate.")
        }
        if source.eeq != nil || source.source != nil {
            statements.add("MACRO EEQ, SOURCE", scope: .master, .irrelevant, "They describe the origin of the cell.")
        }
        let ports = source.pins.flatMap(\.ports) + source.obs
        if source.fixedMask || ports.contains(where: { $0.rects.contains { $0.mask != nil } }) {
            statements.add("MACRO FIXEDMASK, MASK", scope: .master, subject: source.name, .unsupported, "Mask colors are not evaluated.")
        }
        if source.pins.contains(where: { $0.shape != nil }) || ports.contains(where: { $0.portClass != nil }) {
            statements.add("PIN SHAPE, PORT CLASS", scope: .master, .irrelevant, "They describe a use of the pin; every shape of it is checked.")
        }
        for property in Set(source.pins.flatMap(\.properties).map(\.key)).sorted() {
            let holdsRule = property.uppercased().hasPrefix("LEF5")
            statements.add("PIN PROPERTY \(property)", scope: .master, subject: holdsRule ? source.name : "", holdsRule ? .unsupported : .irrelevant,
                           holdsRule ? "The property can hold a rule that this package does not evaluate."
                               : "A note of the source tool; the standard gives it no meaning.")
        }
        // A point of FOREIGN is the lower left corner of the cell in the coordinates of its layout.
        let foreign = try source.foreign?.point.map { Point(try scale.length($0.x, "FOREIGN"), try scale.length($0.y, "FOREIGN")) }
        if let foreign, foreign != Point(0, 0), origin != Point(0, 0) {
            statements.add("MACRO FOREIGN with ORIGIN", scope: .master, subject: source.name, .unsupported,
                           "Both statements move the layout, and the standard does not define their combination.")
        }
        let obstructions = try shapes(source.obs).metal
        return ProcessRules.Master(
            name: source.name, kind: kind, width: try scale.length(width, "SIZE"), height: try scale.length(height, "SIZE"),
            site: source.site, isSymmetricAboutX: source.symmetry.contains(.x), isSymmetricAboutY: source.symmetry.contains(.y),
            isSymmetricUnderRotation: source.symmetry.contains(.r90), pins: pins.sorted { $0.name < $1.name },
            obstructions: obstructions.map { .init($0.shape, condition: $0.condition ?? obstructionCondition) }.sorted(),
            wells: wells.sorted(), layoutCell: source.foreign?.cellName ?? source.name,
            layoutOrigin: foreign.map { Point(origin.x - $0.x, origin.y - $0.y) } ?? origin)
    }

    /// Returns the spacing condition of obstructions that state none themselves.
    ///
    /// The standard computes their spacing as for wires of minimum width unless a source turns this off.
    private func obstructionCondition(_ documents: [LEFDocument],
                                      _ statements: inout Statements) throws -> ProcessRules.Master.SpacingCondition? {
        let declared = Set(documents.compactMap(\.obstructionSpacingUsesMinimumWidth))
        guard declared.count < 2 else {
            throw Refusal(.unsupportedStatement, code: "conflicting_statements", subject: "USEMINSPACING OBS",
                          "The process views turn the statement on and off.")
        }
        if declared.first == false {
            statements.add("USEMINSPACING OBS OFF", scope: .library, .evaluated, "Obstruction spacing uses the width of the obstruction.")
            return nil
        }
        statements.add(declared.isEmpty ? "USEMINSPACING OBS, absent" : "USEMINSPACING OBS ON", scope: .library, .evaluated,
                       "Obstruction spacing uses the minimum width" + (declared.isEmpty ? ", which is the default of the standard." : "."))
        return .effectiveWidth(0)
    }

    private func missing(_ statement: String, _ message: String) -> Refusal {
        Refusal(.unsupportedStatement, code: "missing_process_rule", subject: statement, message)
    }

    private func conflicting(_ statement: String, _ message: String) -> Refusal {
        Refusal(.unsupportedStatement, code: "conflicting_statements", subject: statement, message)
    }

    // MARK: Views

    /// Refuses a technology view that defines one object twice.
    private func requireUnique(_ technology: LEFDocument) throws {
        for (kind, names) in [("LAYER", technology.layers.map(\.name)), ("VIA", technology.vias.map(\.name)),
                              ("VIARULE", technology.viaGenerationRules.map(\.name))] {
            var seen: Set<String> = []
            for name in names where !seen.insert(name).inserted { throw conflicting("\(kind) \(name)", "The technology view defines it twice.") }
        }
    }

    /// Compares the technology statements of a cell view with the technology view, which alone defines the process.
    private func repeated(_ cell: LEFDocument, _ technology: LEFDocument, _ statements: inout Statements) throws {
        if cell.hasDatabaseUnitsDeclaration, cell.dbuPerMicron != technology.dbuPerMicron {
            throw conflicting("UNITS DATABASE MICRONS", "A cell view states \(cell.dbuPerMicron), the technology view \(technology.dbuPerMicron).")
        }
        if let grid = cell.manufacturingGrid, grid != technology.manufacturingGrid {
            throw conflicting("MANUFACTURINGGRID", "A cell view and the technology view state different grids.")
        }
        func compare<Value: Equatable>(_ kind: String, _ scope: ProcessStatement.Scope, _ values: [Value], _ defined: [Value],
                                       _ name: (Value) -> String) throws {
            for value in values {
                guard let known = defined.first(where: { name($0) == name(value) }) else {
                    statements.add("\(kind) in a cell view", scope: scope, subject: name(value), .unsupported, "The technology view does not define it.")
                    continue
                }
                guard value == known else { throw conflicting("\(kind) \(name(value))", "A cell view and the technology view define it differently.") }
            }
        }
        try compare("LAYER", .layer, cell.layers, technology.layers, \.name)
        try compare("VIA", .via, cell.vias, technology.vias, \.name)
        try compare("VIARULE", .via, cell.viaGenerationRules, technology.viaGenerationRules, \.name)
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
            let result = Int64(rounded)
            guard AdmittedRange.contains(result) else { throw outOfRange(statement, value) }
            return result
        }

        private func outOfRange(_ statement: String, _ value: Double) -> Refusal {
            Refusal(.unsupportedStatement, code: "coordinate_range", subject: statement,
                    "The value \(value) micrometers lies outside \(AdmittedRange.limit) database units.")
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

        func rect(_ rect: LEFRect, _ statement: String, offset: Point = Point(0, 0)) throws -> Rect {
            let result = Rect(try length(rect.x1, statement), try length(rect.y1, statement),
                              try length(rect.x2, statement), try length(rect.y2, statement)).offset(by: offset)
            guard AdmittedRange.contains(result) else { throw outOfRange(statement, rect.x1) }
            return result
        }
    }

    /// Collects one treatment for each statement kind and governed object.
    private struct Statements {
        private var values: Set<ProcessStatement> = []

        var sorted: [ProcessStatement] { values.sorted() }

        mutating func add(_ statement: String, scope: ProcessStatement.Scope, subject: String = "",
                          _ treatment: ProcessStatement.Class, _ reason: String) {
            values.insert(ProcessStatement(statement, scope: scope, subject: subject, treatment, reason))
        }

        mutating func library(_ document: LEFDocument) {
            add("VERSION, BUSBITCHARS, DIVIDERCHAR, UNITS, PROPERTYDEFINITIONS", scope: .library, .evaluated, "The reader applies them.")
            add("MANUFACTURINGGRID", scope: .library, .evaluated, "Positions and shapes.")
            if document.declaresCaseSensitiveNames {
                add("NAMESCASESENSITIVE ON", scope: .library, .evaluated, "Names are compared exactly.")
            }
            if document.wireExtensionAtPinIsDisabled != nil {
                add("NOWIREEXTENSIONATPIN", scope: .library, .evaluated, "Every wire states its own end extension.")
            }
            for property in document.properties {
                add("PROPERTY \(property.key)", scope: .library, .unsupported, "The library property can hold a rule that this package does not evaluate.")
            }
        }

        mutating func electrical(_ layer: LEFLayerDef) {
            if !layer.antennaStatements.isEmpty {
                add("LAYER ANTENNA", scope: .layer, .evaluated, "Antenna ratios of signal nets.")
                let limitsSides = layer.antennaStatements.contains { if case .ratio(let kind, _) = $0 { kind.isSideArea } else { false } }
                if limitsSides, layer.type != .routing || layer.thickness == nil {
                    add("LAYER ANTENNASIDEAREARATIO without THICKNESS", scope: .layer, subject: layer.name, .unsupported,
                        "The sidewall area of the layer is unknown.")
                }
            }
            if !layer.currentDensityLimits.isEmpty {
                add("LAYER CURRENTDENSITY", scope: .layer, .irrelevant, "Current limits belong to electrical signoff.")
            }
            if layer.resistance != nil || layer.cutResistanceOhms != nil || layer.capacitance != nil || layer.edgeCapacitance != nil {
                add("LAYER RESISTANCE, CAPACITANCE", scope: .layer, .irrelevant, "Electrical values; they forbid no shape.")
            }
            if layer.thickness != nil || layer.height != nil {
                add("LAYER THICKNESS, HEIGHT", scope: .layer, .evaluated, "The thickness gives the sidewall area for antenna ratios.")
            }
        }
    }
}
