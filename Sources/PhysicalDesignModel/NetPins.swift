/// The positions of the signal pins of a state, net by net.
///
/// A pin lies at the center of the box around its shapes. Positions are twice the database units,
/// so that every center is an integer.
public struct NetPins: Sendable {
    /// The pins of net `n` are `starts[n]..<starts[n + 1]`.
    public private(set) var starts: [Int] = [0]
    public private(set) var x: [Int64] = []
    public private(set) var y: [Int64] = []

    /// Pins of instances without a place are left out.
    public init(_ state: PhysicalState, rules: ProcessRules, budget: ExecutionBudget) throws {
        var centers: [String: [String: Point]] = [:]
        var instances: [String: PhysicalState.Instance] = [:]
        instances.reserveCapacity(state.instances.count)
        for instance in state.instances {
            try budget.spend()
            instances[instance.name] = instance
            guard centers[instance.master] == nil, let master = rules.masters[instance.master] else { continue }
            var pins: [String: Point] = [:]
            for pin in master.pins { pins[pin.name] = Self.center(of: pin.shapes) }
            centers[instance.master] = pins
        }
        let ports = Dictionary(state.ports.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for net in state.nets {
            try budget.spend(net.terminals.count + 1)
            for terminal in net.terminals {
                switch terminal {
                case .port(let name):
                    if let center = Self.center(of: ports[name]?.shapes ?? []) { add(center) }
                case .pin(let name, let pin):
                    guard let instance = instances[name], let pose = instance.pose, let master = rules.masters[instance.master],
                          let center = centers[instance.master]?[pin] else { continue }
                    let turned = pose.orientation.apply(center, width: 2 * master.width, height: 2 * master.height)
                    add(Point(turned.x + 2 * pose.at.x, turned.y + 2 * pose.at.y))
                }
            }
            starts.append(x.count)
        }
    }

    private mutating func add(_ point: Point) {
        x.append(point.x)
        y.append(point.y)
    }

    /// Returns twice the center of the box around shapes, or `nil` without a shape.
    public static func center(of shapes: [LayerRect]) -> Point? {
        guard let first = shapes.first else { return nil }
        let box = shapes.dropFirst().reduce(first.rect) { $0.union($1.rect) }
        return Point(box.x0 + box.x1, box.y0 + box.y1)
    }

    /// The sum over the nets of the half perimeter of the box around the pins, in database units.
    public var halfPerimeterWirelength: Int64 {
        var sum: Int64 = 0
        for net in 0..<(starts.count - 1) where starts[net + 1] > starts[net] {
            var box = (x0: Int64.max, x1: Int64.min, y0: Int64.max, y1: Int64.min)
            for pin in starts[net]..<starts[net + 1] {
                box = (min(box.x0, x[pin]), max(box.x1, x[pin]), min(box.y0, y[pin]), max(box.y1, y[pin]))
            }
            sum += box.x1 - box.x0 + box.y1 - box.y0
        }
        return sum / 2
    }
}
