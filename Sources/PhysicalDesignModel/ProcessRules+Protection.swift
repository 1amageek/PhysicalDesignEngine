extension ProcessRules.Master {
    /// The pin of a cell that protects gates against charge, or `nil` for every other cell.
    ///
    /// Such a cell is an antenna cell in its source. Its only signal pin drives nothing.
    public var protectionPin: Pin? {
        guard kind == .antenna else { return nil }
        let signals = pins.filter { $0.use == .signal || $0.use == .clock }
        guard signals.count == 1, signals[0].direction == .input else { return nil }
        return signals[0]
    }
}
