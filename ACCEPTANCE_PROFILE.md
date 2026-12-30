# Acceptance Profile

**State: draft. Not approved.** [SPEC.md](SPEC.md#acceptance) requires approval by a
person before the operation that it judges is implemented. After approval it is not
changed to make a result pass.

## Decisions that approval needs

| # | Decision | Proposal | Why |
|---|---|---|---|
| 1 | Second process | IHP SG13G2 with `sg13g2_stdcell` | Other names, other cell library and seven routing layers. Its platform description and the LEF of its cells state Apache 2.0. The reference flow has a platform and the same designs for it |
| 2 | Reference tool | OpenROAD, built from one pinned revision and executed by EDAInteroperability | Independent implementation of every compared operation. It is not installed on the development host |
| 3 | Design set | The table below | The same source on both processes |
| 4 | Limits and machine | The table below | They decide what counts as refused by a limit |
| 5 | Work bound for the scaling set | Counted work per object at the largest size is at most 1.5 times that at the smallest | A pairwise method fails by orders of magnitude |

## Reference sources

| Source | Identity | State |
|---|---|---|
| sky130A with `sky130_fd_sc_hd` | To be fixed by digest at approval | Installed. Read by the process compiler without an unsupported statement that governs an object |
| IHP SG13G2 | OpenROAD-flow-scripts `a0a81e028a051e8df9f52c947c507ae03c3646b9`, `flow/platforms/ihp-sg13g2` | Refused today: the LEF codec does not know `PREFERENCLOSURE` in `sg13g2_tech.lef`. The codec has to represent it before this process can be used |
| OpenROAD | To be fixed at approval | Not installed |

## Design set

All sources are in the same OpenROAD-flow-scripts revision, which has both platforms
for each design.

| Design | Expected role, to be measured | License file in the source |
|---|---|---|
| `gcd` | Smallest complete run | No license file. Its terms must be confirmed |
| `aes` | Logic-dominated | Present |
| `riscv32i` | Register-dominated | Present |
| `ibex` | Processor | Present |
| `jpeg` | Largest | Present |

| Open point | Consequence |
|---|---|
| No listed design is known to contain a macro on both processes | A macro-containing design has to be named. A candidate must use a memory view that both processes have |
| Cell counts after mapping are not measured | The largest design must have at least tens of thousands of cells |
| The mapped netlists do not exist | One synthesis run with recorded tool, version and settings fixes them. Both implementations receive the same netlist |

## Limits

| Value | Proposal |
|---|---|
| Machine | The development host, with its model, memory and system version recorded in each result |
| Time for one operation on the largest design | 3,600 seconds |
| Memory | 24 GB, on a host with 36 GB |
| Reference seeds | 1, 2, 3, 4, 5 |
| Scaling set | 1,000 to 128,000 cells, doubling |

## Constraints

Utilization, aspect ratio, port edges, clock period and corners of each design are
taken from the reference flow's configuration of that revision and copied into the
profile at approval, so that both implementations use equal inputs.
