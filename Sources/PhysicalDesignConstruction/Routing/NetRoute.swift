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
    /// The wires with the distance of their rule, and the metal of the shield. Other nets keep away from them too.
    var surroundings: [(layer: Int, shape: MetalStore.Shape)] = []
    /// The metal of the supply net beside the wires.
    var shield: [LayerRect] = []
    var shieldVias: [PhysicalState.Via] = []
    /// The length of the wires that the shield can cover, and the part of it with a shield on both sides.
    var shieldable: Int64 = 0
    var shielded: Int64 = 0
    /// The wires without a shield on both sides, when the shield covers less than the rule demands.
    var uncovered: [(layer: Int, region: Rect)] = []
    /// Regions in which the metal breaks a rule against itself or against fixed metal.
    var faults: [(layer: Int, region: Rect)] = []

    /// Everything that other nets keep away from.
    var obstacles: [(layer: Int, shape: MetalStore.Shape)] { surroundings.isEmpty ? shapes : shapes + surroundings }

    /// The length of the center lines.
    var length: Int64 { wires.reduce(0) { $0 + abs($1.from.x - $1.to.x) + abs($1.from.y - $1.to.y) } }
}
