import LogicEngineRuntime
import LogicKernelCore

public protocol PhysicalLogicECOChecking: Sendable {
    func check(_ synthesis: LogicVerifiedSynthesis, candidate: PhysicalConnectivity,
               correspondence: PhysicalLogicECOCorrespondence, limits: PhysicalLogicHandoffLimits,
               context: inout LogicKernelContext) throws(PhysicalLogicHandoffError) -> PhysicalLogicECOAssessment
}
