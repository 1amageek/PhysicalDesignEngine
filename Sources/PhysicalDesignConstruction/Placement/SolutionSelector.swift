/// Selects the solution with the least weighted sum of its terms.
struct SolutionSelector {
    /// The terms of the objective. Less is better, and zero is the least value.
    struct Terms: Hashable {
        var wirelength: Int64
        var overflow: Int64 = 0
        var negativeSlack: Int64 = 0
    }

    private let objective: PlacementParameters.Objective
    private var first: Terms?
    private var leastCost = Double.infinity
    private var least = (overflow: Int64.max, negativeSlack: Int64.max)
    private var idle = 0
    /// The solutions without progress that end the sequence. Slack can worsen for a few of them before it improves.
    private static let patience = 4

    init(_ objective: PlacementParameters.Objective) { self.objective = objective }

    /// Whether another solution can improve an optional term that has weight.
    private(set) var isOpen = true

    /// Adds the next solution of the sequence and returns whether it is the best one so far.
    mutating func add(_ terms: Terms) -> Bool {
        let first = first ?? terms
        self.first = first
        let measuresOverflow = objective.congestion > 0, measuresSlack = objective.timing > 0
        /// Whether a term is at least one percent better than ever before.
        func improves(_ value: Int64, _ least: Int64) -> Bool { value < least && Double(value) < Double(least) * 0.99 }
        let isProgress = (measuresOverflow && improves(terms.overflow, least.overflow)) || (measuresSlack && improves(terms.negativeSlack, least.negativeSlack))
        least = (min(least.overflow, terms.overflow), min(least.negativeSlack, terms.negativeSlack))
        idle = isProgress ? 0 : idle + 1
        let isDone = (!measuresOverflow || terms.overflow == 0) && (!measuresSlack || terms.negativeSlack == 0)
        isOpen = !isDone && idle < Self.patience

        guard !measuresOverflow || terms.overflow <= first.overflow, !measuresSlack || terms.negativeSlack <= first.negativeSlack else { return false }
        func share(_ weight: Int64, _ value: Int64, _ reference: Int64) -> Double {
            weight == 0 ? 0 : Double(weight) * Double(value) / Double(max(1, reference))
        }
        let cost = share(objective.wirelength, terms.wirelength, first.wirelength) + share(objective.congestion, terms.overflow, first.overflow)
            + share(objective.timing, terms.negativeSlack, first.negativeSlack)
        guard cost < leastCost else { return false }
        leastCost = cost
        return true
    }
}
