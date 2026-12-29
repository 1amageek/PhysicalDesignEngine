# PhysicalDesignEngine Specification

[REQUIREMENTS.md](REQUIREMENTS.md) lists the required functions and
[INTERFACES.md](INTERFACES.md) the request and result schemas. This file owns the
boundary between the caller and the tool.

## Tool and agent responsibility

PhysicalDesignEngine executes the one stage that a request names. Its caller, an
agent or a person, chooses stages and their order, targets, constraints, changes,
retries and acceptance. The package must remain fully useful to a developer when
no agent exists.

| Subject | Caller decides | PhysicalDesignEngine returns |
|---|---|---|
| Stage | Which stage to run, on which snapshot and process sources | The resulting revision, diff, metrics and claims, or a typed failure |
| ECO | Action, target cell or net, replacement or buffer master, displacement, blockage region | The requested change after its geometry checks, or the check that refused it |
| Antenna and hotspot repair | Repair strategy, target nets or shapes, rules and limits | Before and after rule measurements and the repair proof |
| Fill and redundant vias | Window, spacing, density and check limits | Inserted shapes and measured density or spacing |
| Failure | Hypothesis, next change and whether to run again | Observed facts and the limits that applied |

A requested stage may search for legal positions and routes inside its stated
constraints. It never adds a target, region or strategy the request omits:
`add_blockage` requires `ecoBlockage` and antenna repair requires `antennaStrategy`.

### Failure facts

A failed or completed stage never names another stage, tool, reviewer or design
change. Diagnostics report the rule, entity, measured value, applied limit and
location that the stage established. Values that were not measured are omitted.

`suggestedActions` is limited to correcting input that violates its contract: a
malformed DEF record, a missing or undefined field, a missing or mismatched input
artifact, an unsupported schema or format, or the name of the control that set a
refused limit. It never selects a value. It is empty for geometry conflicts,
routing, placement and numerical failures, failed verification and cancellation.
When a message already lists several input violations, no single action is added.

### Commands

`physical-design` accepts only `--request`, `--project-root` and `--help`. The
package publishes no operation catalog. An unrecognized option fails with
`unknown_option`.

### Encoded formats

Result schema 8 has no `payload.candidateActions`. Request schema 9 adds
`configuration.ecoBlockage`; schemas 7 and 8 are accepted only without it. Run
manifest schema 8 records that configuration.

### Acceptance

| Contract | Verification |
|---|---|
| Real placement, routing, ECO, fill and repair refusals return facts and no action | `ToolAgentBoundaryTests.violationsReportFactsOnly` |
| Encoded completed and refused results contain no removed key | `ToolAgentBoundaryTests.completedResultHasNoFollowUp`, `violationsReportFactsOnly` |
| Every input-contract refusal names its one correction | `ToolAgentBoundaryTests.inputErrorsNameTheirCorrection`, `malformedDEFNamesItsCorrection` |
| A refused caller limit names its control and the applied value | `ECOGeometryAdmissionTests.boundedRefusal`, `LegalPlacementTests.placementRejections` |
| Omitted ECO region and antenna strategy are refused, and the requested region is the one inserted | `ToolAgentBoundaryTests.requestedBlockageRegion`, `ECOGeometryAdmissionTests`, `NativeRepairMeasurementTests.strategyIsRequired` |
| Unknown options and unusable request documents fail without running a stage | `PhysicalDesignCLIProcessTests` |

## Passive SPEF contact acceptance

For generated whole_pex positive-zero resistors on distinct ordered terminals,
retain the original checked circuit, resistor identity, positive-zero bits and
single branch created by CoreSpice. Verify the same instance, terminals,
branch ownership and current coordinate on the actual Native preparation and
Flow record. A contact must never be an independent voltage source or a
prescribed input. Preserve the original source inventory and caller's full
domains. Refuse malformed contacts, missing or duplicate branches, changed
bindings and prescribed contact laws. Keep positive resistors unchanged.

Use the controlled preparation and Flow paths. Verify charge, endpoint
voltages, physical rates and signed contact current, cold candidate replay,
invalid proposals, cancellation and final-copy refunds. No physical or
production qualification follows from this finite test.

For the test proposals only, bound the passive current using KCL on the
whole terminal domain. In the RC case the drive voltage is 1 and the
passive current is (1-A)/2. With A in [0.35, 0.65], [0.14, 0.36] encloses
the physical current and both root proposals. In the full candidate the
magnitude is |A-Y|/2, bounded by 0.7 over [-0.2, 1.2] on both pins.
Use [-0.8, 0.8] in either orientation. All other domains are unchanged.
Native certification checks the entire proposed box. The physical join
must preserve the exact proposal, including an uncertifiable one.
