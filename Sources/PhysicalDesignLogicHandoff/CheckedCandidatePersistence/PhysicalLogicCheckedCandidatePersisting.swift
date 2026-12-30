import LogicEngineRuntime
import LogicKernelCore
import PhysicalDesignPublication

/// Stores an assessed candidate and reconstructs its assessment from the stored bytes.
public protocol PhysicalLogicCheckedCandidatePersisting: Sendable {
    /// Stores the candidate, its netlist and its proof, and returns the identity of their manifest.
    ///
    /// The manifest is stored last. An interrupted export returns no identity.
    func persist(_ assessment: PhysicalLogicECOAssessment, store: RevisionStore, limits: PhysicalLogicHandoffLimits,
                 maximumArtifactBytes: UInt64, context: inout LogicKernelContext)
        throws(PhysicalLogicCandidateArtifactError) -> ObjectID

    /// Checks every stored object again and returns the assessment that they prove.
    func reload(_ manifest: ObjectID, baseline: LogicVerifiedSynthesis, store: RevisionStore,
                limits: PhysicalLogicHandoffLimits, maximumArtifactBytes: UInt64, context: inout LogicKernelContext)
        throws(PhysicalLogicCandidateArtifactError) -> PhysicalLogicECOAssessment
}
