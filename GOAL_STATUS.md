# PhysicalDesignEngine Goal Status

Assessed on 2026-12-30 with Swift 6.4.3 on macOS 27.

`floorplan`, `powerGrid`, `check`, `import` and `export` are implemented. Every other
operation is refused. The package cannot complete a design. No requirement is accepted,
because the [acceptance profile](ACCEPTANCE_PROFILE.md) awaits confirmation.

| State | Meaning |
|---|---|
| Met here | Implemented for the implemented operations and shown by the named evidence |
| Partial | Part is implemented or shown |
| Absent | Not implemented |

| Requirement | State | Evidence or gap |
|---|---|---|
| PD-01, 02 sources and identity | Met here | `OperationTests`, also for a wrong role or format. Not repeated for every input of every operation |
| PD-03 design join | Met here | `RevisionCheckerTests` |
| PD-04, 06 request fields | Partial | Unknown and unused fields are refused. The effect of each single field is not tested |
| PD-05 value origins | Partial | Tracks from the technology are recorded. Other operations have no such value yet |
| PD-07, 08, 11 checks | Met here | The checker target depends on the model only. `RevisionCheckerTests` and `ConditionalRuleTests` place defects that their check must find |
| PD-09 rule coverage | Partial | Every statement of the sky130 and IHP SG13G2 technology, cell and memory views used here is classified, none as unsupported. `wellSupply` and `antennaRatio` are not evaluated |
| PD-10, 12 insertions | Partial | Contraction is checked. No source proves a buffer master yet |
| PD-20 floorplan | Met here | `ConstructionTests`; twelve designs below |
| PD-21 power grid | Met here | `ConstructionTests`; twelve designs below |
| PD-22 to 30 | Absent | Refused with `unsupportedOperation` |
| PD-31 check | Met here | `OperationTests` compares all checks of two revisions with their stored outcomes |
| PD-32 import | Partial | `DEFTests`; a DEF that OpenROAD wrote after placing gcd on each process. No routed DEF of another tool was tried |
| PD-33 export | Partial | DEF, GDSII and OASIS are read back. No routed design exists to export |
| PD-40 infeasible or exhausted | Met here | `OperationTests` |
| PD-41, 42, 43 publication | Met here | A fault at every storage step, an interrupted run whose object is refused as a base, 16 concurrent attempts and process termination |
| PD-44, 45 determinism | Partial | Repeated runs, equal GDSII bytes from two exports 61 seconds apart, and sorted declarations. Thread counts and renaming are not tested |
| PD-46, 47 limits and scaling | Partial | Work limits are tested. No scaling set was run |
| PD-50, 51, 52, 53 interfaces | Met here | `OperationTests`. API and command equality is tested for `floorplan` |
| PD-60 clean host | Absent | Dependencies are public pinned revisions. No clean host was used |
| PD-61 documented run | Partial | [Fixtures](Fixtures/README.md) ends at DEF |

## Observations on two processes

Six netlists were mapped by Yosys 0.68 to each of `sky130_fd_sc_hd` and
`sg13g2_stdcell`: gcd, aes, riscv32i, ibex, jpeg and tinyRocket. The last one contains
memories. `floorplan`, `powerGrid` and `export` completed for all twelve, and each of the
20 checks was satisfied or not applicable.

| Largest design | Cells | `floorplan` | `powerGrid` |
|---|---|---|---|
| jpeg, IHP | 79,238 | 2.5 s, 446 MB | 4.9 s, 613 MB |
| jpeg, sky130 | 32,635 | 2.0 s, 255 MB | 3.2 s, 376 MB |

Several runs shared the host, so the times are indicative. A second tool has checked
design rules only on the gcd designs described below.
The inputs are not in this repository. [Acceptance](Acceptance/README.md) reproduces them.

## Exchange with OpenROAD

OpenROAD `26Q4-4490-g51b519df38` read the exported power grid of gcd on both processes.

| Step | sky130 | IHP |
|---|---|---|
| `check_power_grid` of both supply nets, before and after placement | All shapes connected | All shapes connected |
| `import` of the DEF that OpenROAD wrote after its placement | Completed. `wellSupply` is not evaluated, no other check is open | Completed. No check is open |

This confirms connectivity and the exchange format. It is not a design rule check.

The placed IHP state was exported as GDSII and checked with the IHP minimal rule deck
(`sg13g2_minimal_drc.py`, SHA-256 `069ca9e0e0e3776ba3ab106dcc6d97bb4d39c4c1d3dc55350d01120b29a6db43`,
KLayout 0.30.14).

| Rules of the deck | Result |
|---|---|
| Width and spacing of every metal and via layer | 0 violations. A narrow and a crowded shape inserted as controls were reported |
| Density | 15 violations. The state has no signal routing and no fill |
| Via enclosure, metal area, distance in large via arrays | Not in this deck, so not independently checked |

## Independent check on sky130

The design is gcd, mapped to `sky130_fd_sc_hd`: 252 instances and 54 ports.

| Observation | Result |
|---|---|
| Floorplan and power grid | 27 rows, 81 taps, 1,110 cuts, every required check satisfied |
| Independent Magic DRC with the full rule style on the exported GDSII | 0 errors. A control shape that violates metal spacing was reported |
| Netlist | Derived from `examples/gcd_sky130hd.v` of OpenSTA (GPL), SHA-256 of the used file `b92e4324107e287614f967b6f2e0e0ae5035a3215f12384438059c4597dc2965`. Neither the netlist nor the PDK views are in this repository |
| Exported GDSII | SHA-256 `f3d7b8578ee2dec29200c1d6d239247a7a604c03fbfb11c3d595fd96b29d8049` |
| Termination of the command at 60 moments of a run | 44 while it was running, 2 of them after the commit. Each repeated request returned one and the same revision |

The cells of the exported stream were placed by a packer of the test, not by an
operation. Netgen LVS was not run, because no signal is routed.
