/// The importance of each net in the wirelength.
struct NetWeights {
    /// Weights in sixteenths. A net without influence on negative slack has 16.
    private(set) var sixteenths: [Int64]

    init(count: Int) { sixteenths = [Int64](repeating: Self.one, count: count) }

    var values: [Double] { sixteenths.map { Double($0) / Double(Self.one) } }

    /// Raises the weight of the nets with negative slack.
    ///
    /// The factor grows with the violation relative to the average one. So a single path that no placement can
    /// repair does not hide the others.
    mutating func raise(for corners: [CornerSlack]) {
        var growth = [Double](repeating: 0, count: sixteenths.count)
        for corner in corners {
            var sum = 0.0, count = 0.0
            for case let slack? in corner.nets where slack < 0 { (sum, count) = (sum - Double(slack), count + 1) }
            guard count > 0 else { continue }
            let average = sum / count
            for (net, slack) in corner.nets.enumerated() {
                guard let slack, slack < 0 else { continue }
                growth[net] = max(growth[net], -Double(slack) / (average - Double(slack)))
            }
        }
        for net in sixteenths.indices where growth[net] > 0 {
            sixteenths[net] = min(Self.maximum, Int64((Double(sixteenths[net]) * (1 + growth[net])).rounded()))
        }
    }

    private static let one: Int64 = 16
    private static let maximum: Int64 = 16 * 16
}
