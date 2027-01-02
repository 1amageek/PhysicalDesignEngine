/// The rules that the package evaluates.
public enum CheckName: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    case structure, designCorrespondence, containment, cellLegality, placementDensity, routingLimits, tapDistance
    case manufacturingGrid, wireWidth, wireRules, metalSpacing, metalArea, enclosedArea
    case cutSize, cutSpacing, cutEnclosure, cutCount
    case shorts, netState, supplyConnection, preservation
    case wellSupply, antennaRatio

    public static func < (left: CheckName, right: CheckName) -> Bool { left.rawValue < right.rawValue }
}
