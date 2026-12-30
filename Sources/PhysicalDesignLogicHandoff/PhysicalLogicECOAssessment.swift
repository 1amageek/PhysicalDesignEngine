import LogicEngineRuntime
import LogicIR
import LogicKernelCore
import LogicProof

public struct PhysicalLogicECOAssessment: Sendable {
    public let baseline: LogicVerifiedSynthesis
    public let candidate: PhysicalConnectivity
    public let correspondence: PhysicalLogicECOCorrespondence
    public let mapped: MappedGateDesign
    public let problem: LogicEquivalenceProblem
    public let verdict: LogicEquivalenceVerdict

    internal init(baseline: LogicVerifiedSynthesis, candidate: PhysicalConnectivity, correspondence: PhysicalLogicECOCorrespondence,
                  mapped: MappedGateDesign, problem: LogicEquivalenceProblem, verdict: LogicEquivalenceVerdict) {
        self.baseline = baseline; self.candidate = candidate; self.correspondence = correspondence
        self.mapped = mapped; self.problem = problem; self.verdict = verdict
    }

    public func requireBinding(to candidate: PhysicalConnectivity) throws(PhysicalLogicHandoffError) {
        guard self.candidate == candidate else { throw .logicalMismatch("ECO assessment belongs to a different candidate snapshot") }
    }
}
