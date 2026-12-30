import LogicEngineRuntime

public protocol PhysicalLogicConnectivityChecking: Sendable {
    func check(_ synthesis: LogicVerifiedSynthesis, snapshot: PhysicalConnectivity,
               correspondence: PhysicalLogicCorrespondence,
               limits: PhysicalLogicHandoffLimits) throws(PhysicalLogicHandoffError) -> CheckedPhysicalLogicHandoff
}
