# PhysicalDesignEngine Goal Status

Assessed on 2026-12-30 with Swift 6.4.3 on macOS 27.

`floorplan`, `powerGrid`, `check`, `import` and `export` are implemented. Every other
operation is refused. The package cannot complete a design. No requirement is accepted,
because the [acceptance profile](ACCEPTANCE_PROFILE.md) is a draft.

| State | Meaning |
|---|---|
| Met here | Implemented for the implemented operations and shown by the named evidence |
| Partial | Part is implemented or shown |
| Absent | Not implemented |

| Requirement | State | Evidence or gap |
|---|---|---|
| PD-01, 02 sources and identity | Met here | `OperationTests.refusalsStateTheirReasonAndPublishNothing`. Not repeated for every input of every operation |
| PD-03 design join | Met here | `RevisionCheckerTests` |
| PD-04, 06 request fields | Partial | Unknown and unused fields are refused. The effect of each single field is not tested |
| PD-05 value origins | Partial | Tracks from the technology are recorded. Other operations have no such value yet |
| PD-07, 08, 11 checks | Met here | The checker target depends on the model only. 28 defects are each found by their check |
| PD-09 rule coverage | Partial | Every statement of sky130A with `sky130_fd_sc_hd` is classified. `wellSupply` and `antennaRatio` are not evaluated. One process only |
| PD-10, 12 insertions | Partial | Contraction is checked. No source proves a buffer master yet |
| PD-20 floorplan | Met here | `FloorplannerTests`; sky130 gcd |
| PD-21 power grid | Met here | `PowerGridBuilderTests`; sky130 gcd |
| PD-22 to 30 | Absent | Refused with `unsupportedOperation` |
| PD-31 check | Met here | `OperationTests` |
| PD-32 import | Met here | `DEFTests`; sky130 gcd |
| PD-33 export | Partial | DEF, GDSII and OASIS are read back. No routed design exists to export |
| PD-40 infeasible or exhausted | Met here | `OperationTests` |
| PD-41, 42, 43 publication | Met here | A fault at every storage step, 16 concurrent attempts and process termination |
| PD-44, 45 determinism | Partial | Repeated runs and sorted declarations. Thread counts and renaming are not tested |
| PD-46, 47 limits and scaling | Partial | Work limits are tested. No scaling set was run |
| PD-50, 51, 52, 53 interfaces | Met here | `OperationTests`. API and command equality is tested for `floorplan` |
| PD-60 clean host | Absent | Dependencies are public pinned revisions. No clean host was used |
| PD-61 documented run | Partial | [Fixtures](Fixtures/README.md) ends at DEF |

## Observations on a real process

The design is gcd, mapped to `sky130_fd_sc_hd`: 252 instances and 54 ports.

| Observation | Result |
|---|---|
| Floorplan and power grid | 27 rows, 81 taps, 1,110 cuts, every required check satisfied |
| Independent Magic DRC with the full rule style on the exported GDSII | 0 errors. A control shape that violates metal spacing was reported |
| Termination of the command at 60 moments of a run | 53 while it was running. Each repeated request returned one and the same revision |

The cells of the exported stream were placed by a packer of the test, not by an
operation. Netgen LVS was not run, because no signal is routed.
