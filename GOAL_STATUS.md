# PhysicalDesignEngine Goal Status

Assessed revision: `71e56e8`. Date: 2026-12-30.

The implementation predates [SPEC.md](SPEC.md) and does not conform to it. It must
not be used for a production, signoff or completeness statement. In particular,
`geometry: verified` in its results only accompanies every completed run. It does
not show that a design is free of shorts or violations.

| State | Meaning |
|---|---|
| Unmet | The requirement is absent or a counterexample exists |
| Partial | Part of the behavior exists on the source-bound path |
| Unassessed | Not examined for this assessment |

| Requirement | State | Observation |
|---|---|---|
| PD-01 sources required | Unmet | A source-free path synthesizes tracks, layers and power pins |
| PD-02 inputs verified | Unmet | Floorplan, placement, global routing and clock tree completed with absent design, constraint and process files. Process assets that are supplied are verified |
| PD-03 design join | Partial | Only the logic handoff and characterized placement read the mapped design |
| PD-04, 05, 06 request | Unmet | One shared configuration has defaults and unread values. A requested clock layer was replaced and a maximum clock length was not enforced |
| PD-07, 08, 11 checks | Unmet | Verification can be turned off, checks run on constructor state, and one aggregate claim is published |
| PD-09 rule coverage | Partial | Source-bound geometry refuses many unsupported statements. Coverage of a complete cell library is unassessed |
| PD-10, 12 insertions and invalidation | Partial | Cell changes invalidate dependent routes and evidence. ECO can replace a master without a new mapped design |
| PD-20 floorplan | Partial | No tap or end-cap cells and no regions |
| PD-21 power grid | Unmet | Source-free grids overlap both supplies on one layer. The source-bound path routes existing special nets only |
| PD-22 placement | Unmet | First-fit by cell name, then optional single-pass swaps for setup slack. Renaming 997 cells changed wirelength from 879,600 to 36,612,700 database units |
| PD-23 clock tree | Partial | Direct wires or one buffer for each sink, measured by transient analysis. No balanced tree and no second measurement of an existing tree |
| PD-24 global routing | Unmet | Returns the same wires as detailed routing |
| PD-25 detailed routing | Partial | Source-bound search avoids obstacles. Each net is routed once in a fixed order, and one net without a path refuses the operation |
| PD-26 ECO | Partial | One edit for each request |
| PD-27, 28 repairs | Partial | Measured before and after with the native DRC engine |
| PD-29 fill | Unmet | One layer, no minimum density, density over the whole core instead of windows |
| PD-30 redundant vias | Partial | Source-bound fixed vias only |
| PD-31 check | Unmet | No separate operation |
| PD-32 import | Partial | Bounded DEF subset. Routed source-bound import is refused |
| PD-33 export | Partial | Bounded DEF. No OASIS or GDSII |
| PD-40 infeasible or exhausted | Partial | Distinguished in the router. Other operations are unassessed |
| PD-41, 42 publication | Unmet | Cancellation after the write returned `cancelled` with four files stored |
| PD-43 identity | Partial | Content identities exist. The manifest omits a list of checks |
| PD-44, 45 determinism and names | Unmet | Names decide placement. Thread independence is unassessed |
| PD-46, 47 limits and scaling | Partial | Some searches are budgeted. Placement checks compare all pairs |
| PD-50, 53 interfaces | Partial | The command and API share one executor. Equality is unassessed for every stage |
| PD-51 one schema | Unmet | Request schemas 7, 8 and 9 are accepted |
| PD-52 command options | Partial | Existing process tests cover it. They were not run for this assessment |
| PD-60, 61 distribution | Unassessed | Dependencies are public pinned revisions and a license exists. The complete run cannot exist yet |
| Failure facts | Partial | Suggested actions are limited by the tests below. Metadata still contains values such as `requires_routing` |

The observations for PD-02, 06, 07, 21, 22, 24 and 41 were executed on the
source-free path. The remaining observations come from reading the source. No full
test run belongs to this assessment.

## Existing evidence for the caller boundary

| Contract | Verification |
|---|---|
| Refusals of placement, routing, ECO, fill and repair return facts and no action | `ToolAgentBoundaryTests.violationsReportFactsOnly` |
| Encoded results contain no key for a follow-up | `ToolAgentBoundaryTests.completedResultHasNoFollowUp` |
| Input-contract refusals name one correction | `ToolAgentBoundaryTests.inputErrorsNameTheirCorrection`, `malformedDEFNamesItsCorrection` |
| A refused caller limit names its control and value | `ECOGeometryAdmissionTests.boundedRefusal`, `LegalPlacementTests.placementRejections` |
| An omitted ECO region or antenna strategy is refused | `ToolAgentBoundaryTests.requestedBlockageRegion`, `NativeRepairMeasurementTests.strategyIsRequired` |
| Unknown options and unusable requests run no stage | `PhysicalDesignCLIProcessTests` |
