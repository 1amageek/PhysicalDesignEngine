/// The operations of the package.
public enum OperationName: String, Sendable, Hashable, Codable, CaseIterable {
    case floorplan, powerGrid, placement, clockTree, globalRouting, detailedRouting, eco
    case antennaRepair, hotspotRepair, fill, redundantVia, check
    case importDEF = "import"
    case export
}
