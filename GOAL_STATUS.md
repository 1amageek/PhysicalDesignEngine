# PhysicalDesignEngine Goal Status

Assessed on 2026-12-31 with Swift 6.4.3 on macOS 27. The results of KLayout, Magic, Netgen and
OpenROAD below were obtained with streams of revision `cefee52`. The present code gives the same
bytes for the grids of all twelve designs and for the routed and filled gcd and the filled
tinyRocket on both processes.

`floorplan`, `powerGrid`, `check`, `import` and `export` are implemented. `placement` is
implemented. Every other operation is refused. The package cannot complete a design. No requirement is accepted.
The owner approved the [acceptance profile](ACCEPTANCE_PROFILE.md) on 2026-12-30, and its
criteria have not been evaluated on the complete sequence.

| State | Meaning |
|---|---|
| Met here | Implemented for the implemented operations and shown by the named evidence |
| Partial | Part is implemented or shown |
| Absent | Not implemented |

| Requirement | State | Evidence or gap |
|---|---|---|
| PD-01, 02 sources and identity | Met here | `OperationTests`, also for a wrong role or format. Not repeated for every input of every operation |
| PD-03 design join | Met here | `RevisionCheckerTests` |
| PD-04, 06 request fields | Partial | Unknown, unused and repeated fields are refused. The effect of each single field is not tested |
| PD-05 value origins | Partial | Tracks from the technology are recorded. Other operations have no such value yet |
| PD-07, 08, 11 checks | Met here | The checker target depends on the model only. `RevisionCheckerTests` and `ConditionalRuleTests` place defects that their check must find. `MergedMetalTests` compares 12,000 random unions with a full grid. `StateEnumerationTests` compares the enumeration of a state with its stored properties |
| PD-09 rule coverage | Partial | Every statement of the sky130 and IHP SG13G2 technology, cell and memory views used here is classified, none as unsupported. A test fails for a property of the codec without a treatment. `AntennaTests`, `WellTests` and the comparisons below |
| PD-10, 12 insertions | Partial | Contraction is checked. Moved cells lose the wires of their nets and all recorded fill (`PlacementTests`). No source proves a buffer master yet, and the checker refuses the signal pin of a protection cell |
| PD-13 number range | Met here | `StateEnumerationTests`, `ProcessCompilerTests`, `OperationTests` |
| PD-20 floorplan | Met here | `ConstructionTests`, `TapArrangementTests`; twelve designs below |
| PD-21 power grid | Met here | `ConstructionTests`, also for straps that no connection reaches; twelve designs below |
| PD-22 placement | Met here | `PlacementTests`, `TimingTests`; twelve designs below. The quality is compared for the wirelength only, and slack with wires has the accuracy of a setup analysis that is itself Partial |
| PD-25 routing | Partial | `RoutingTests`, `RoutingRuleTests`, the check `routingLimits` with its defects, and the designs below. Two dense designs have no result. The length, the vias and the rule violations are not compared with the reference tool yet |
| PD-23, 26, 29 | Absent | Refused with `unsupportedOperation` |
| PD-31 check | Met here | `OperationTests` compares all checks of two revisions with their stored outcomes |
| PD-32 import | Partial | `DEFTests`; placed and routed DEF of OpenROAD for gcd on each process, placed DEF for tinyRocket on IHP |
| PD-33 export | Partial | DEF, GDSII and OASIS are read back. The streams of imported routed designs passed the independent rule checks below |
| PD-40 infeasible or exhausted | Met here | `OperationTests` ends every implemented operation at more than 100 work limits. Each one is reported as exhausted. `TapArrangementTests` covers infeasible rows |
| PD-41, 42, 43 publication | Met here | A fault at every storage step, an interrupted run whose object is refused as a base, 16 concurrent attempts and process termination |
| PD-44, 45 determinism | Partial | Repeated runs, equal GDSII bytes from two exports 61 seconds apart, and sorted declarations. Shuffled instances of a chain of 4,000 cells gave the same state. Thread counts and renaming are not tested |
| PD-46 limits | Partial | Work limits and cancellation are observed in every phase, see below. The JSON library reads and writes its text without interruption, so this part grows with the state. Time and memory limits are tested only with a value that is exceeded from the start |
| PD-47 scaling | Partial | Measured to 128,000 cells for the implemented operations, see below. The work bound of the profile is judged with the complete sequence |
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
| jpeg, IHP | 79,238 | 2.0 s, 471 MB | 3.0 s, 648 MB |
| jpeg, sky130 | 32,635 | 1.3 s, 288 MB | 2.1 s, 407 MB |

Several runs shared the host, so the times are indicative. Other tools have checked
design rules only on the gcd designs and on tinyRocket for IHP, as described below.
The [memory wrappers](Acceptance/tinyRocket) of tinyRocket were verified with the models of the
macros: 5,136 random reads without a difference on each process, and a program on the core whose
results equal those of a host build. Deliberately broken wrappers were found by both tests.
The inputs are not in this repository. [Acceptance](Acceptance/README.md) reproduces them.

### Scaling

A chain of inverters on sky130, measured alone on an Apple M4 Max. Times are user time.

| Cells | `floorplan` | `powerGrid` | `export` of DEF | `import` |
|---|---|---|---|---|
| 1,000 | 0.14 s, 31 MB | 0.15 s, 33 MB | 0.14 s, 29 MB | 0.17 s, 33 MB |
| 16,000 | 0.43 s, 116 MB | 0.60 s, 138 MB | 0.38 s, 121 MB | 0.94 s, 121 MB |
| 128,000 | 2.66 s, 829 MB | 4.12 s, 1,062 MB | 2.26 s, 861 MB | 6.90 s, 947 MB |

The counted work per cell at 128,000 cells is at most 0.9 times that at 1,000 cells. The filled
tinyRocket on IHP is the densest case. Its import takes 6.7 s and 588 MB.

### Interruption

`SIGTERM` was sent at times spread over whole runs with tinyRocket.

| Run | Interrupted | Median time to the reply | Largest |
|---|---|---|---|
| `floorplan`, `powerGrid`, `export` on sky130 | 71 of 72 | 27 to 35 ms | 119 ms |
| `import` of the filled design on IHP | 13 of 14 | 29 ms | 128 ms |

Every interrupted run ended as `cancelled` without a publication. The others had completed.

## Placement

The reference values are those of `Acceptance/reference_place.sh` with the five seeds of the
profile. `Acceptance/measure.py` measured all placements from their DEF. Each design used the
density of the reference run as limit, in tiles of 50 um, and no weight for congestion.

| Design | Wirelength / mean of the reference, sky130 | IHP |
|---|---|---|
| gcd | 0.933 | 0.942 |
| riscv32i | 0.931 | 0.930 |
| aes | 0.889 | 0.901 |
| ibex | 0.918 | 0.908 |
| tinyRocket | 0.950 | 0.943 |
| jpeg | 0.931 | 0.856 |

Every result is shorter than the best seed of the reference. The reference also weighted routability
and timing, so this is no comparison for one objective. Its overflow is zero for the two gcd
designs, and there it is zero here too. Without a weight for congestion the overflow of most other
designs is larger than that of the reference. With weight 1 for congestion it is below every seed of the reference for
all other designs except riscv32i, tinyRocket and jpeg on IHP. There, riscv32i lies between the seeds, and the overflow of
tinyRocket (91.4 mm) and jpeg (883 mm) is larger than that of the worst seed (89.7 mm and 853 mm). `check_placement` of OpenROAD
accepted all twelve placements, and also the twelve with weight 1 for all three terms. It found an
overlap and a cell beside its site that were put into a copy.

| Chains of inverters with known least wirelength | Wirelength / least |
|---|---|
| 10 of 10 cells | 1.45 |
| 30 of 30 cells | 2.46 |
| 50 of 40 cells | 2.61 |

The least value needs every chain in a row of its own. In the largest case 22% of the connections
lead to another row, and each of them costs five times its least length.

### Weights

All twelve designs were placed with weight 1 for wirelength and with weight 0 or 1 for the other
terms. A value below 1 is an improvement of the term that gains weight. No design got worse in it.

| Weight added | To | Geometric mean of the term, after / before | Designs with a value above zero on both sides |
|---|---|---|---|
| Timing | Wirelength | 0.546 of the total negative slack | 10, and tinyRocket for sky130 reached zero |
| Timing | Wirelength and congestion | 0.697 of the total negative slack | 10, and both tinyRocket reached zero |
| Congestion | Wirelength | 0.485 of the overflow | 10. The two gcd designs have none |
| Congestion | Wirelength and timing | 0.522 of the overflow | 10. The two gcd designs have none |

The first weight for timing lengthens the wires by 5.9% and the first one for congestion by 6.2% in
the geometric mean. Weight 1000 instead of 1 gave 0.972 of the total negative
slack and 0.965 of the overflow, and again no design got worse in the term with more weight. These two values
were measured before the free tracks beside macros were corrected.
On jpeg for IHP, no solution with weight for congestion was better than the first one. The gain of
gcd for sky130 was too small for equal weights, because its gates cause most of the violation.

### Slack

| Comparison on all twelve designs, through the command | Largest difference |
|---|---|
| Worst slack without wires, against OpenSTA | 0.0011 ps |
| Total negative slack without wires, against the sum of the endpoints of OpenSTA | 0.22 ps |

Slack with wires has the accuracy that
[TimingEngine](https://github.com/1amageek/TimingEngine/blob/main/GOAL_STATUS.md) records for its setup
analysis, whose state is Partial. Its limits for transistors were chosen after the errors were known, and the
owner has not judged them. PD-23 needs that decision before a clock tree can be accepted. The designs have no buffers for large nets yet, so their slacks say
nothing about a finished design.

### Work

`PlacementScalingTests` places generated designs with local nets, a region and a blockage, with
weight for wirelength only. The profile allows 1.5 times the work of the smallest size.

| Cells | Time | Counted work for each cell, relative to 1,000 cells |
|---|---|---|
| 1,000 | 0.30 s | 1.00 |
| 4,000 | 1.46 s | 1.10 |
| 16,000 | 7.09 s | 1.23 |
| 32,000 | 13.7 s | 1.21 |
| 64,000 | 29.0 s | 1.16 |
| 128,000 | 46.2 s | 1.02 |

This run found a crash with a region at the edge of a large core and an endless loop for a design
without wires. Both are corrected and have a test. Repeated runs of two designs with weight for all
terms gave equal revisions in separate processes.

## Routing

The placements with weight 1 for wirelength and congestion were routed on all layers of the placement with
the whole capacity, without a limit for detours and with the antenna cell of the process.

| Design | Process | Length, mm | Vias | Antenna cells | Antenna ratios too large |
|---|---|---|---|---|---|
| gcd | sky130 | 5.97 | 1,833 | 0 | 0 |
| gcd | IHP | 14.07 | 2,671 | 0 | 0 |
| riscv32i | sky130 | 274.07 | 44,562 | 5 | 0 |
| riscv32i | IHP | 476.05 | 63,893 | 1 | 0 |
| aes | sky130 | 580.36 | 111,152 | 6 | 0 |
| aes | IHP | 772.80 | 124,257 | 2 | 0 |
| ibex | sky130 | 750.16 | 124,239 | 21 | 0 |
| ibex | IHP | 1,094.04 | 135,212 | 5 | 0 |
| tinyRocket | sky130 | no result in 1,500 s | | | |
| tinyRocket | IHP | 2,003.67 | 213,895 | 24 | 0 |
| jpeg | sky130 | 1,259.02 | 239,767 | 18 | 3 |
| jpeg | IHP | no result in 1,500 s | | | |

Ten of the twelve designs are completed, and each state passed all required checks. The request did not require
`antennaRatio`, which three nets of jpeg on sky130 violate. The open `wellSupply` on sky130 is a property of the placed cells
without routing. tinyRocket on sky130 and jpeg on IHP were stopped from outside after 1,500 s without a result. Their limit was 3,600 s.

With a largest detour of 1 um, gcd on IHP is refused as `infeasible`, and with 2 um it is completed. riscv32i on
sky130 with 10 um is completed in 62 s. These three runs used earlier placements.

### Nondefault rules and shields

The clock of gcd with 36 pins got wires of twice the width and a shield of VSS. Its pins lie within rows, so
short wires near them have no room for a shield.

| | sky130 | IHP |
|---|---|---|
| Demanded part with a shield on both sides | 60% | 60% |
| Covered part | 64.5% | 73.5% |
| Shapes and vias of the shield | 60, 78 | 93, 97 |
| `import` of the exported DEF | The same state, except that the 128 tap cells have `DEF SOURCE DIST` as their reason | The same state |
| OpenROAD `read_def` | The rule, 100 tapers and all 138 objects of the shield of the clock | The rule, 114 tapers and all 190 objects |

No independent rule check examined wide wires and shields yet.

### Work for larger designs

`RoutingScalingTests` routes generated designs with local nets in release configuration. The largest had 128,000 cells
and took 41.6 s. The counted work of a net stayed between 0.94 and 1.0 times that at 1,000 cells.
The bound of the profile is 1.5.

## Exchange with OpenROAD

OpenROAD `26Q4-4490-g51b519df38` read the exported power grid of gcd on both processes.
[Acceptance/route.sh](Acceptance/route.sh) repeats its part. Two runs gave equal routed DEF bytes.

| Step | sky130 | IHP |
|---|---|---|
| `check_power_grid` of both supply nets, before and after placement | All shapes connected | All shapes connected |
| `import` of the DEF that OpenROAD wrote after its placement | Completed. 47 wells have no contact, see below | Completed. No check is open |
| `import` of the DEF that OpenROAD wrote after detailed routing | Completed. 3 antenna ratios are too large, which OpenROAD also reports, and the same 47 wells | Completed. No check is open |

### Antenna ratios

`ReferenceAntennaTests` compares every ratio and limit at every gate, layer and kind with
the report of `check_antennas`.

| | sky130 | IHP |
|---|---|---|
| Compared values | 11,010 | 15,850 |
| Differences beyond the two printed decimals | 0 | 0 |
| Gates above a limit in both tools | 3 | 0 |

The test removes the metal of the ports first, because OpenROAD does not count it. With that
metal, 590 ratios are larger in this package, by 52 percent at most, and no limit differs. The standard counts all connected metal.
No other difference is known.

## Independent rule checks of routed designs

The routed state was exported as GDSII with the cell layouts of each process.

| Checker | Result |
|---|---|
| IHP: complete KLayout deck of IHP-Open-PDK `e73adb4045731ddec21634146d536380057f6a26` with its antenna rules, KLayout 0.30.5, 877 rule categories | No violation of width, spacing, area, enclosure, grid or antenna rules. 9 density results, because there is no fill, and 33 n well distances (`NW.b`) |
| The same deck without density on tinyRocket for IHP, placed by OpenROAD, with macros and power grid | 2,739 n well distances (`NW.b`) and 74 implant distances (`pSD.b`), all without filler cells. No other violation |
| sky130: Magic 8.3.652, style `drc(full)` | No violation on a metal or via layer. N well spacing, width, contact and tap distance results |

The well, implant and tap results come from missing filler cells, which no implemented operation
inserts yet. OpenROAD inserted them with [Acceptance/fill.tcl](Acceptance/fill.tcl), and this
package imported and exported the designs again:

| Design with filler cells | Result |
|---|---|
| gcd on sky130, Magic `drc(full)` | No violation. `wellSupply` is satisfied |
| gcd on IHP, complete deck without density | No violation |
| tinyRocket on IHP, placed and filled, complete deck without density, 830 rule categories | No violation |
| tinyRocket on sky130, Magic `drc(full)`, all layers | No result crosses or lies outside the outlines of the three memory macros. The design is placed and filled, not routed. A narrow and a close wire, inserted into a copy with only metal, vias and wells of the macros, were reported |

The devices inside the sky130 memory macros were not judged. The macro alone, as its supplier
delivers it, gives 1,134,496 results in this Magic style.

Magic reports 47 wells without a contact (`nwell.4`). `wellSupply` reports 47 wells with the same
coordinates. The routed gcd designs with filler cells were extracted from GDSII and compared with the
synthesized netlist, which [Acceptance/spice.py](Acceptance/spice.py) converts:

| Comparison | Result | Same netlist with two exchanged inputs |
|---|---|---|
| sky130, Magic 8.3.652 and Netgen | Circuits match uniquely, 277 cells and 315 nets | Reported |
| IHP, KLayout deck of the same IHP-Open-PDK commit, hierarchical, without tap devices | Netlists match, 457 cells | Reported |

The flat mode of the IHP deck finds equal circuits but refuses the port names, because it joins
the pin names inside the cells with them.

For each deck, a copy of the stream with a narrow wire, a close pair, a small area and a cut
without metal, and for IHP a gate with a large plate, was reported by the matching rules.

The comparison with sky130 found an error in this package. `wireWidth` reported steps in the pins of
flip-flops whose corners are 170.3 nm apart, with a limit of 170 nm. The rule now measures the distance
between edges.

## Minimal rule deck

The placed IHP state was exported as GDSII and checked with the IHP minimal rule deck
(`sg13g2_minimal_drc.py`, SHA-256 `069ca9e0e0e3776ba3ab106dcc6d97bb4d39c4c1d3dc55350d01120b29a6db43`,
KLayout 0.30.14).

| Rules of the deck | Result |
|---|---|
| Width and spacing of every metal and via layer | 0 violations. A narrow and a crowded shape inserted as controls were reported |
| Density | 15 violations. The state has no signal routing and no fill |
| Via enclosure, metal area, distance in large via arrays | Not in this deck. The complete deck above has them |

## Independent check on sky130

This earlier check used another netlist of gcd than the acceptance profile: 252 instances and 54 ports.

| Observation | Result |
|---|---|
| Floorplan and power grid | 27 rows, 81 taps, 1,110 cuts, every required check satisfied |
| Independent Magic DRC with the full rule style on the exported GDSII | 0 errors. A control shape that violates metal spacing was reported |
| Netlist | Derived from `examples/gcd_sky130hd.v` of OpenSTA (GPL), SHA-256 of the used file `b92e4324107e287614f967b6f2e0e0ae5035a3215f12384438059c4597dc2965`. Neither the netlist nor the PDK views are in this repository |
| Exported GDSII | SHA-256 `f3d7b8578ee2dec29200c1d6d239247a7a604c03fbfb11c3d595fd96b29d8049` |
| Termination of the command at 60 moments of a run | 44 while it was running, 2 of them after the commit. Each repeated request returned one and the same revision |

The cells of the exported stream were placed by a packer of the test, not by an
operation. Netgen LVS was not run on this layout, because no signal is routed.
