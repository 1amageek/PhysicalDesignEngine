import PhysicalDesignModel

/// Constructs the frame of a design.
public struct Floorplanner: Sendable {
    private let rules: ProcessRules
    private let design: MappedDesign
    private let budget: ExecutionBudget

    public init(rules: ProcessRules, design: MappedDesign, budget: ExecutionBudget) {
        self.rules = rules
        self.design = design
        self.budget = budget
    }

    /// Returns a state with rows, tracks, ports, macros and physical-only cells.
    ///
    /// - Throws: `Refusal` when a decision contradicts the process or cannot be met.
    public func floorplan(_ parameters: FloorplanParameters) throws -> Candidate {
        try AdmittedRange.require(in: parameters, field: "parameters")
        guard let site = rules.sites[parameters.site] else {
            throw Refusal.input("unknown_site", field: "parameters.site", "The process has no site \(parameters.site).",
                                correction: "Name a site of the process.")
        }
        guard !parameters.firstRowOrientation.isRotated else {
            throw Refusal.input("row_orientation", field: "parameters.firstRowOrientation", "Rows cannot be rotated.",
                                correction: "Use N, S, FN or FS.")
        }
        let (die, core) = try outline(parameters.outline, site: site)
        var origins: [ValueOrigin] = []
        let tracks: [PhysicalState.Tracks]
        if let explicit = parameters.tracks {
            tracks = explicit
        } else {
            tracks = try technologyTracks(die)
            origins.append(ValueOrigin(field: "parameters.tracks", source: "LAYER PITCH, OFFSET of the technology view"))
        }
        let macros = try macroInstances(parameters.macros)
        let rows = try rows(core: core, site: site, first: parameters.firstRowOrientation, macros: macros,
                            halos: Dictionary(uniqueKeysWithValues: parameters.macros.map { ($0.instance, $0.halo) }))
        guard !rows.isEmpty else {
            throw Refusal(.infeasible, code: "no_row", subject: "core", "No row of site \(site.name) fits into the core.")
        }
        var instances = try design.instances.map { instance in
            try budget.spend()
            guard let master = rules.masters[instance.master] else {
                throw Refusal.input("unknown_master", field: "inputs.design",
                                    "Instance \(instance.name) uses \(instance.master), which no cell view defines.",
                                    correction: "Supply the cell view that defines the master.")
            }
            let pins = Set(master.pins.map(\.name))
            if let unknown = instance.connections.keys.sorted().first(where: { !pins.contains($0) }) {
                throw Refusal.input("unknown_pin", field: "inputs.design",
                                    "\(instance.name) connects \(unknown), which \(instance.master) does not have.",
                                    correction: "Supply the netlist and the cell view of one library.")
            }
            return PhysicalState.Instance(name: instance.name, master: instance.master, pose: macros[instance.name],
                                          isFixed: macros[instance.name] != nil)
        }
        let reserved = Set(instances.map(\.name))
        let (added, regions) = try physicalOnly(parameters, rows: rows, site: site)
        for cell in added where reserved.contains(cell.name) {
            throw Refusal(.inputContract, code: "reserved_instance_name", subject: cell.name,
                          "The mapped design already uses the name of an inserted cell.")
        }
        instances += added
        let nets = try design.terminals().map { name, terminals in
            try budget.spend(terminals.count + 1)
            return PhysicalState.Net(name: name, terminals: terminals.sorted(), state: terminals.count < 2 ? .connected : .unrouted)
        }
        let state = PhysicalState(
            designName: design.name, databaseUnitsPerMicron: rules.databaseUnitsPerMicron, die: die, core: core,
            rows: rows, tracks: tracks, regions: regions, blockages: parameters.blockages,
            tapRule: parameters.taps.map { .init(master: $0.master, distance: $0.distance) }, instances: instances,
            ports: try ports(parameters, die: die, tracks: tracks), nets: nets)
        let cellArea = try mappedArea()
        return Candidate(state: state, origins: origins, measurements: [
            .init(name: "coreArea", unit: "dbu2", value: core.area),
            .init(name: "mappedCellArea", unit: "dbu2", value: cellArea),
            .init(name: "utilization", unit: "ppm", value: try Measurement.partsPerMillion(Double(cellArea), of: core.area)),
            .init(name: "rows", unit: "count", value: Int64(rows.count)),
            .init(name: "physicalOnlyCells", unit: "count", value: Int64(added.count)),
        ])
    }

    // MARK: Outline

    private func mappedArea() throws -> Int64 {
        var area: Int64 = 0
        for instance in design.instances {
            try budget.spend()
            guard let master = rules.masters[instance.master] else { continue }
            let (sum, isOutside) = area.addingReportingOverflow(master.width * master.height)
            guard !isOutside else {
                throw Refusal(.unsupportedStatement, code: "area_range", subject: "inputs.design", "The area of the mapped cells exceeds the integer range.")
            }
            area = sum
        }
        return area
    }

    private func outline(_ outline: FloorplanParameters.Outline, site: ProcessRules.Site) throws -> (Rect, Rect) {
        switch outline {
        case .explicit(let die, let core):
            guard die.contains(core), core.width > 0, core.height > 0 else {
                throw Refusal.input("core_outside_die", field: "parameters.outline", "The core is empty or outside the die.",
                                    correction: "Supply a core with positive extent inside the die.")
            }
            return (die, core)
        case .utilization(let utilization, let aspect, let margins):
            guard (1...1_000_000).contains(utilization), aspect > 0, margins.count == 4, margins.allSatisfy({ $0 >= 0 }) else {
                throw Refusal.input("outline_value", field: "parameters.outline",
                                    "Utilization, aspect ratio or margins are out of range.",
                                    correction: "Supply a utilization from 1 to 1000000, a positive ratio and four margins.")
            }
            let area = Double(try mappedArea()) * 1_000_000 / Double(utilization)
            guard area > 0 else {
                throw Refusal.input("outline_value", field: "parameters.outline", "The mapped cells have no area that could define the core.",
                                    correction: "Supply an explicit die and core.")
            }
            let width = (area * 1_000_000 / Double(aspect)).squareRoot()
            let sites = Int64((width / Double(site.width)).rounded(.up))
            let rows = Int64((area / Double(sites * site.width) / Double(site.height)).rounded(.up))
            let core = Rect(margins[0], margins[1], margins[0] + sites * site.width, margins[1] + rows * site.height)
            let die = Rect(0, 0, core.x1 + margins[2], core.y1 + margins[3])
            guard AdmittedRange.contains(die) else {
                throw Refusal(.infeasible, code: "coordinate_range", subject: "parameters.outline",
                              "The die would measure \(die.width) by \(die.height) database units; \(AdmittedRange.limit) is the largest coordinate.")
            }
            return (die, core)
        }
    }

    private func technologyTracks(_ die: Rect) throws -> [PhysicalState.Tracks] {
        var tracks: [PhysicalState.Tracks] = []
        for layer in rules.layers where layer.kind == .routing {
            guard let pitch = layer.pitch, let offset = layer.offset, pitch.x > 0, pitch.y > 0 else {
                throw Refusal.input("tracks_undefined", field: "parameters.tracks",
                                    "The technology defines no pitch and offset for \(layer.name).",
                                    correction: "Supply the tracks of every routing layer.")
            }
            for (axis, low, high, step, start) in [
                (PhysicalState.Tracks.Axis.x, die.x0, die.x1, pitch.x, offset.x), (.y, die.y0, die.y1, pitch.y, offset.y)] {
                // A negative offset has the same tracks as the first one that is not negative.
                let start = start < 0 ? (start % step + step) % step : start
                guard high - low > start else { continue }
                tracks.append(.init(layer: layer.name, axis: axis, start: low + start, step: step,
                                    count: (high - low - start) / step + 1))
            }
        }
        return tracks
    }

    // MARK: Rows and macros

    private func macroInstances(_ macros: [FloorplanParameters.MacroPose]) throws -> [String: PhysicalState.Instance.Pose] {
        var poses: [String: PhysicalState.Instance.Pose] = [:]
        for macro in macros {
            guard macro.halo >= 0 else {
                throw Refusal.input("macro_halo", field: "parameters.macros", "The halo of \(macro.instance) is negative.",
                                    correction: "Supply a distance of zero or more.")
            }
            guard poses.updateValue(.init(at: macro.at, orientation: macro.orientation), forKey: macro.instance) == nil else {
                throw Refusal.input("repeated_macro", field: "parameters.macros", "\(macro.instance) has two poses.",
                                    correction: "Supply one pose for each macro.")
            }
        }
        var found: Set<String> = []
        for instance in design.instances {
            let isMacro = rules.masters[instance.master]?.kind == .block
            if isMacro { found.insert(instance.name) }
            if isMacro != (poses[instance.name] != nil) {
                throw Refusal.input(isMacro ? "macro_without_pose" : "not_a_macro", field: "parameters.macros",
                                    isMacro ? "Macro \(instance.name) has no pose." : "\(instance.name) is not a macro.",
                                    correction: "Supply a pose for every macro and for no other instance.")
            }
        }
        if let unknown = poses.keys.sorted().first(where: { !found.contains($0) }) {
            throw Refusal.input("unknown_macro", field: "parameters.macros", "The design has no instance \(unknown).",
                                correction: "Name instances of the mapped design.")
        }
        return poses
    }

    private func rows(core: Rect, site: ProcessRules.Site, first: Orientation,
                      macros: [String: PhysicalState.Instance.Pose], halos: [String: Int64]) throws -> [PhysicalState.Row] {
        let masters = Dictionary(uniqueKeysWithValues: design.instances.map { ($0.name, $0.master) })
        let holes = macros.compactMap { name, pose -> Rect? in
            guard let master = masters[name].flatMap({ rules.masters[$0] }) else { return nil }
            let halo = halos[name] ?? 0
            return master.outline(at: pose).expanded(x: halo, y: halo)
        }.sorted()
        let second = first.mirroredAboutX
        let columns = core.width / site.width
        var rows: [PhysicalState.Row] = []
        for line in 0..<(core.height / site.height) {
            try budget.spend(holes.count + 1)
            let y = core.y0 + line * site.height
            var start: Int64 = 0
            func close(_ end: Int64) {
                guard end > start else { return }
                rows.append(.init(name: "ROW_\(line)_\(start)", site: site.name, origin: Point(core.x0 + start * site.width, y),
                                  orientation: line % 2 == 0 ? first : second, count: end - start))
            }
            for hole in holes where hole.y0 < y + site.height && y < hole.y1 {
                close(min(columns, max(0, (hole.x0 - core.x0) / site.width)))
                start = max(start, (hole.x1 - core.x0 + site.width - 1) / site.width)
            }
            close(columns)
        }
        return rows
    }

    /// Returns the end caps and taps of all rows, and the regions with the inserted cells that lie in them.
    private func physicalOnly(_ parameters: FloorplanParameters, rows: [PhysicalState.Row],
                              site: ProcessRules.Site) throws -> ([PhysicalState.Instance], [PhysicalState.Region]) {
        func sites(_ name: String, field: String) throws -> Int64 {
            guard let master = rules.masters[name], master.site == site.name, master.height == site.height,
                  master.width > 0, master.width % site.width == 0 else {
                throw Refusal.input("row_cell_master", field: field, "\(name) is not a cell of site \(site.name).",
                                    correction: "Name a cell with the size of the row site.")
            }
            return master.width / site.width
        }
        let left = try parameters.endCaps.map { try sites($0.left, field: "parameters.endCaps.left") } ?? 0
        let right = try parameters.endCaps.map { try sites($0.right, field: "parameters.endCaps.right") } ?? 0
        let tapSites = try parameters.taps.map { try sites($0.master, field: "parameters.taps.master") } ?? 0
        if let taps = parameters.taps, taps.distance < 0 {
            throw Refusal.input("tap_distance_value", field: "parameters.taps.distance", "The distance is negative.",
                                correction: "Supply a distance of zero or more.")
        }
        let blockages = SpatialIndex(parameters.blockages.filter { $0.layer == nil }.map(\.rect))
        var cells: [PhysicalState.Instance] = [], regions = parameters.regions
        for row in rows {
            guard let extent = row.extent(rules) else { continue }
            let blocking = blockages.indices(touching: extent).map { blockages.rects[$0] }
            let near = regions.indices.filter { regions[$0].rects.contains { $0.overlaps(extent) } }
            try budget.spend(blocking.count + parameters.regions.reduce(1) { $0 + $1.rects.count })
            let columns = RowColumns(extent: extent, siteWidth: site.width, blockages: blocking,
                                     regions: near.map { number in (number, regions[number].rects.filter { $0.overlaps(extent) }) })
            func place(_ kind: String, _ master: String, _ column: Int64, _ region: Int?, _ reason: String) {
                let name = "\(kind)_\(row.name)_\(column)"
                cells.append(.init(name: name, master: master,
                                   pose: .init(at: Point(row.origin.x + column * site.width, row.origin.y), orientation: row.orientation),
                                   isFixed: true, origin: .physicalOnly, reason: reason))
                if let region { regions[region].instances.append(name) }
            }
            if let caps = parameters.endCaps {
                guard row.count >= left + right else {
                    throw Refusal(.infeasible, code: "row_too_short", subject: row.name,
                                  "The row has \(row.count) sites; its end caps need \(left + right).")
                }
                for (kind, master, column, width) in [("ENDCAP_L", caps.left, 0, left), ("ENDCAP_R", caps.right, row.count - right, right)] {
                    guard case .free(let region) = columns.placement(at: column, width: width) else {
                        throw Refusal(.infeasible, code: "end_cap_blocked", subject: row.name,
                                      "A placement blockage or the boundary of a region lies on the sites of \(master).")
                    }
                    place(kind, master, column, region, "row end")
                }
            }
            guard let taps = parameters.taps else { continue }
            let arrangement = TapArrangement(columns: columns, siteWidth: site.width, tapSites: tapSites, distance: taps.distance,
                                             first: left, last: row.count - right - tapSites)
            guard let chosen = try arrangement.columns(budget) else {
                throw Refusal(.infeasible, code: "tap_distance", subject: row.name,
                              "No arrangement of \(taps.master) keeps every point of the row within \(taps.distance) of a tap.")
            }
            for (column, region) in chosen { place("TAP", taps.master, column, region, "well tap distance") }
        }
        return (cells, regions)
    }

    // MARK: Ports

    private func ports(_ parameters: FloorplanParameters, die: Rect,
                       tracks: [PhysicalState.Tracks]) throws -> [PhysicalState.Port] {
        var shapes: [String: [LayerRect]] = [:]
        for port in parameters.portShapes { shapes[port.port, default: []].append(LayerRect(port.layer, port.rect)) }
        for (position, group) in parameters.portEdges.enumerated() where !group.ports.isEmpty {
            let field = "parameters.portEdges[\(position)]"
            let isVertical = group.edge == .west || group.edge == .east
            guard group.width > 0, group.width % 2 == 0, group.depth > 0, group.from <= group.to else {
                throw Refusal.input("port_edge_value", field: field, "The port size or range is invalid.",
                                    correction: "Supply a positive even width, a positive depth and an ascending range.")
            }
            var centers: Set<Int64> = []
            for track in tracks where track.layer == group.layer && track.axis == (isVertical ? .y : .x) && track.step > 0 {
                let first = max(0, (group.from - track.start + track.step - 1) / track.step)
                let end = min(track.count, group.to < track.start ? 0 : (group.to - track.start) / track.step + 1)
                guard first < end else { continue }
                for index in first..<end {
                    try budget.spend()
                    centers.insert(track.start + index * track.step)
                }
            }
            let available = centers.sorted()
            guard available.count >= group.ports.count else {
                throw Refusal(.infeasible, code: "port_tracks", subject: field,
                              "\(group.ports.count) ports need \(group.ports.count) tracks of \(group.layer); the range has \(available.count).")
            }
            for (index, port) in group.ports.enumerated() {
                try budget.spend()
                // The slot in the middle of the port's share of the tracks.
                let center = available[(2 * index + 1) * available.count / (2 * group.ports.count)]
                let half = group.width / 2
                let rect = switch group.edge {
                case .west: Rect(die.x0, center - half, die.x0 + group.depth, center + half)
                case .east: Rect(die.x1 - group.depth, center - half, die.x1, center + half)
                case .south: Rect(center - half, die.y0, center + half, die.y0 + group.depth)
                case .north: Rect(center - half, die.y1 - group.depth, center + half, die.y1)
                }
                guard shapes.updateValue([LayerRect(group.layer, rect)], forKey: port) == nil else {
                    throw Refusal.input("repeated_port", field: field, "Port \(port) is placed twice.",
                                        correction: "Place each port once.")
                }
            }
        }
        let ports = try design.ports.map { port in
            guard let metal = shapes.removeValue(forKey: port.name) else {
                throw Refusal.input("port_without_position", field: "parameters.portEdges", "Port \(port.name) has no position.",
                                    correction: "Place every port of the mapped design.")
            }
            return PhysicalState.Port(name: port.name, direction: port.direction, shapes: metal)
        }
        if let unknown = shapes.keys.min() {
            throw Refusal.input("unknown_port", field: "parameters.portEdges", "The design has no port \(unknown).",
                                correction: "Name ports of the mapped design.")
        }
        return ports
    }
}
