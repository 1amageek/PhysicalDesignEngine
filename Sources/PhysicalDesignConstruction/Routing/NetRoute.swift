import PhysicalDesignModel

/// The part of the track graph that a net uses.
struct NetRoute {
    /// An access with the node through which the net leaves it, or `nil` where its via touches the metal of the net.
    struct Exit {
        var access: PinAccess
        var leave: PinAccess.Leave
        /// The place of the used master in the list of the access.
        var choice = 0
    }

    /// Edges and vias as `TrackOccupancy` numbers them.
    var elements: Set<Int> = []
    var exits: [Exit] = []
    /// The masters that replace those of the search.
    var masters: [ViaPlace: Int] = [:]

    struct ViaPlace: Hashable {
        let cutLayer: String
        let at: Point
    }
    var isEmpty: Bool { exits.isEmpty }
}

/// The metal of a routed net.
struct NetMetal {
    var wires: [PhysicalState.Wire] = []
    var vias: [PhysicalState.Via] = []
    var patches: [LayerRect] = []
    /// Everything that conducts, with the process layer, as spacing rules see it.
    var shapes: [(layer: Int, shape: MetalStore.Shape)] = []
    /// Regions in which the metal breaks a rule against itself or against fixed metal.
    var faults: [(layer: Int, region: Rect)] = []

    /// The length of the center lines.
    var length: Int64 { wires.reduce(0) { $0 + abs($1.from.x - $1.to.x) + abs($1.from.y - $1.to.y) } }
}
