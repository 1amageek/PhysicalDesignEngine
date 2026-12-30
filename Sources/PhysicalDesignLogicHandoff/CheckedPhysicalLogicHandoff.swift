import LogicEngineRuntime

public struct CheckedPhysicalLogicHandoff: Sendable {
    public let synthesis: LogicVerifiedSynthesis
    public let snapshot: PhysicalConnectivity
    public let correspondence: PhysicalLogicCorrespondence
    internal init(synthesis: LogicVerifiedSynthesis, snapshot: PhysicalConnectivity,
                  correspondence: PhysicalLogicCorrespondence) {
        self.synthesis = synthesis; self.snapshot = snapshot; self.correspondence = correspondence
    }
}
