import Foundation

public struct PhysicalDesignConfiguration: Sendable, Hashable, Codable {
    public var dieWidth: Int64
    public var dieHeight: Int64
    public var coreMargin: Int64
    public var rowHeight: Int64
    public var siteWidth: Int64
    public var placementSpacing: Int64
    public var maximumPlacementCandidateChecks: Int?
    public var maximumRoutingCandidateChecks: Int?
    public var preferredRoutingLayers: [Int]
    public var maximumRoutingLayer: Int
    public var targetUtilization: Double
    public var powerNetNames: [String]
    public var maximumAntennaRatio: Double
    public var fillWindowSize: Int64
    public var fillSpacing: Int64
    public var ecoAction: PhysicalECOAction
    public var ecoTargetCellID: String?
    public var ecoReplacementMaster: String?
    public var ecoBufferMaster: String?
    public var ecoTargetNetID: String?
    public var ecoDeltaX: Int64
    public var ecoDeltaY: Int64
    /// The caller-selected region that an `add_blockage` ECO inserts, in database units.
    public var ecoBlockage: PhysicalDesignSnapshot.Rect?
    public var deterministicSeed: UInt64
    public var implementationConstraints: PhysicalDesignImplementationConstraints?
    public var repairConstraints: PhysicalDesignRepairConstraints?

    private enum CodingKeys: String, CodingKey {
        case dieWidth
        case dieHeight
        case coreMargin
        case rowHeight
        case siteWidth
        case placementSpacing
        case maximumPlacementCandidateChecks
        case maximumRoutingCandidateChecks
        case preferredRoutingLayers
        case maximumRoutingLayer
        case targetUtilization
        case powerNetNames
        case maximumAntennaRatio
        case fillWindowSize
        case fillSpacing
        case ecoAction
        case ecoTargetCellID
        case ecoReplacementMaster
        case ecoBufferMaster
        case ecoTargetNetID
        case ecoDeltaX
        case ecoDeltaY
        case ecoBlockage
        case deterministicSeed
        case implementationConstraints
        case repairConstraints
    }

    public init(
        dieWidth: Int64 = 1_000_000,
        dieHeight: Int64 = 1_000_000,
        coreMargin: Int64 = 100_000,
        rowHeight: Int64 = 10_000,
        siteWidth: Int64 = 1_000,
        placementSpacing: Int64 = 200,
        maximumPlacementCandidateChecks: Int? = nil,
        maximumRoutingCandidateChecks: Int? = nil,
        preferredRoutingLayers: [Int] = [2, 3, 4, 5],
        maximumRoutingLayer: Int = 6,
        targetUtilization: Double = 0.70,
        powerNetNames: [String] = ["VDD", "VSS"],
        maximumAntennaRatio: Double = 300.0,
        fillWindowSize: Int64 = 20_000,
        fillSpacing: Int64 = 2_000,
        ecoAction: PhysicalECOAction = .resizeCell,
        ecoTargetCellID: String? = nil,
        ecoReplacementMaster: String? = nil,
        ecoBufferMaster: String? = nil,
        ecoTargetNetID: String? = nil,
        ecoDeltaX: Int64 = 0,
        ecoDeltaY: Int64 = 0,
        ecoBlockage: PhysicalDesignSnapshot.Rect? = nil,
        deterministicSeed: UInt64 = 0,
        implementationConstraints: PhysicalDesignImplementationConstraints? = .default,
        repairConstraints: PhysicalDesignRepairConstraints? = .default
    ) {
        self.dieWidth = dieWidth
        self.dieHeight = dieHeight
        self.coreMargin = coreMargin
        self.rowHeight = rowHeight
        self.siteWidth = siteWidth
        self.placementSpacing = placementSpacing
        self.maximumPlacementCandidateChecks = maximumPlacementCandidateChecks
        self.maximumRoutingCandidateChecks = maximumRoutingCandidateChecks
        self.preferredRoutingLayers = preferredRoutingLayers
        self.maximumRoutingLayer = maximumRoutingLayer
        self.targetUtilization = targetUtilization
        self.powerNetNames = powerNetNames
        self.maximumAntennaRatio = maximumAntennaRatio
        self.fillWindowSize = fillWindowSize
        self.fillSpacing = fillSpacing
        self.ecoAction = ecoAction
        self.ecoTargetCellID = ecoTargetCellID
        self.ecoReplacementMaster = ecoReplacementMaster
        self.ecoBufferMaster = ecoBufferMaster
        self.ecoTargetNetID = ecoTargetNetID
        self.ecoDeltaX = ecoDeltaX
        self.ecoDeltaY = ecoDeltaY
        self.ecoBlockage = ecoBlockage
        self.deterministicSeed = deterministicSeed
        self.implementationConstraints = implementationConstraints
        self.repairConstraints = repairConstraints
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        dieWidth = try container.decode(Int64.self, forKey: .dieWidth)
        dieHeight = try container.decode(Int64.self, forKey: .dieHeight)
        coreMargin = try container.decode(Int64.self, forKey: .coreMargin)
        rowHeight = try container.decode(Int64.self, forKey: .rowHeight)
        siteWidth = try container.decode(Int64.self, forKey: .siteWidth)
        placementSpacing = try container.decode(Int64.self, forKey: .placementSpacing)
        maximumPlacementCandidateChecks = try container.decodeIfPresent(Int.self, forKey: .maximumPlacementCandidateChecks)
        maximumRoutingCandidateChecks = try container.decodeIfPresent(Int.self, forKey: .maximumRoutingCandidateChecks)
        preferredRoutingLayers = try container.decode([Int].self, forKey: .preferredRoutingLayers)
        maximumRoutingLayer = try container.decode(Int.self, forKey: .maximumRoutingLayer)
        targetUtilization = try container.decode(Double.self, forKey: .targetUtilization)
        powerNetNames = try container.decode([String].self, forKey: .powerNetNames)
        maximumAntennaRatio = try container.decode(Double.self, forKey: .maximumAntennaRatio)
        fillWindowSize = try container.decode(Int64.self, forKey: .fillWindowSize)
        fillSpacing = try container.decode(Int64.self, forKey: .fillSpacing)
        ecoAction = try container.decode(PhysicalECOAction.self, forKey: .ecoAction)
        ecoTargetCellID = try container.decodeIfPresent(String.self, forKey: .ecoTargetCellID)
        ecoReplacementMaster = try container.decodeIfPresent(String.self, forKey: .ecoReplacementMaster)
        ecoBufferMaster = try container.decodeIfPresent(String.self, forKey: .ecoBufferMaster)
        ecoTargetNetID = try container.decodeIfPresent(String.self, forKey: .ecoTargetNetID)
        ecoDeltaX = try container.decode(Int64.self, forKey: .ecoDeltaX)
        ecoDeltaY = try container.decode(Int64.self, forKey: .ecoDeltaY)
        ecoBlockage = try container.decodeIfPresent(PhysicalDesignSnapshot.Rect.self, forKey: .ecoBlockage)
        deterministicSeed = try container.decode(UInt64.self, forKey: .deterministicSeed)
        implementationConstraints = try container.decodeIfPresent(PhysicalDesignImplementationConstraints.self, forKey: .implementationConstraints)
        repairConstraints = try container.decodeIfPresent(PhysicalDesignRepairConstraints.self, forKey: .repairConstraints)
    }

    public static let `default` = Self()

    public func validationDiagnostics() -> [String] {
        var diagnostics: [String] = []
        if let ecoReplacementMaster, ecoReplacementMaster.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            diagnostics.append("ECO replacement master must be non-empty when selected")
        }
        if let ecoBufferMaster, ecoBufferMaster.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            diagnostics.append("ECO buffer master must be non-empty when selected")
        }
        if let ecoBlockage, ecoBlockage.width <= 0 || ecoBlockage.height <= 0
            || ecoBlockage.x.addingReportingOverflow(ecoBlockage.width).overflow
            || ecoBlockage.y.addingReportingOverflow(ecoBlockage.height).overflow {
            diagnostics.append("ECO blockage must have positive dimensions and representable extents")
        }
        if dieWidth <= 0 || dieHeight <= 0 {
            diagnostics.append("die dimensions must be positive")
        }
        let minimumDieDimension = min(dieWidth, dieHeight)
        let (doubleCoreMargin, coreMarginOverflow) = coreMargin.multipliedReportingOverflow(by: 2)
        if coreMargin < 0 || coreMarginOverflow || doubleCoreMargin >= minimumDieDimension {
            diagnostics.append("core margin must leave a positive core area")
        }
        if rowHeight <= 0 || siteWidth <= 0 || placementSpacing < 0 {
            diagnostics.append("placement grid dimensions are invalid")
        }
        if let maximumPlacementCandidateChecks, maximumPlacementCandidateChecks <= 0 {
            diagnostics.append("placement candidate ceiling must be positive")
        }
        if let maximumRoutingCandidateChecks, maximumRoutingCandidateChecks <= 0 {
            diagnostics.append("routing candidate ceiling must be positive")
        }
        if maximumRoutingLayer <= 0 {
            diagnostics.append("maximum routing layer must be positive")
        }
        if preferredRoutingLayers.isEmpty || preferredRoutingLayers.contains(where: { $0 <= 0 || $0 > maximumRoutingLayer }) {
            diagnostics.append("routing layers must be non-empty and within the maximum layer")
        }
        if Set(preferredRoutingLayers).count != preferredRoutingLayers.count {
            diagnostics.append("routing layers must be unique")
        }
        if targetUtilization <= 0 || targetUtilization > 1 {
            diagnostics.append("target utilization must be in the interval (0, 1]")
        }
        if powerNetNames.isEmpty || powerNetNames.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            diagnostics.append("at least one non-empty power net is required")
        }
        if Set(powerNetNames).count != powerNetNames.count {
            diagnostics.append("power net names must be unique")
        }
        if maximumAntennaRatio <= 0 || fillWindowSize <= 0 || fillSpacing < 0 {
            diagnostics.append("antenna and fill configuration values are invalid")
        }
        if siteWidth > Int64.max / 10 {
            diagnostics.append("site width is too large for native power-structure pitch calculations")
        }
        let minimumFillSpacing = repairConstraints?.minimumFillSpacing ?? PhysicalDesignRepairConstraints.default.minimumFillSpacing
        let (_, fillStepOverflow) = fillWindowSize.addingReportingOverflow(max(fillSpacing, minimumFillSpacing))
        if fillStepOverflow {
            diagnostics.append("fill grid step overflows the coordinate range")
        }
        if let implementationConstraints {
            diagnostics.append(contentsOf: implementationConstraints.validationDiagnostics())
        }
        if let repairConstraints {
            diagnostics.append(contentsOf: repairConstraints.validationDiagnostics())
        }
        return diagnostics
    }
}
