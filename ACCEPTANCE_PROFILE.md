# Acceptance Profile

**State: approved by the owner on 2026-12-30.** [SPEC.md](SPEC.md#acceptance) requires
approval by a person before the operation that it judges is implemented. This file is not
changed to make a result pass.

One correction was made on 2026-12-31. The owner was asked which value is right and delegated the decision: the clock of tinyRocket on IHP
is 8.0 ns. The table said 10.0 ns, but the approved netlist was synthesized with the
[constraints](Acceptance/tinyRocket/constraint_ihp-sg13g2.sdc) of 8.0 ns, which are stricter.

## Processes

Both implementations read the same files. [sources.sha256](Acceptance/sources.sha256)
lists the SHA-256 of each layout and abstract view.

| Process | Origin | License |
|---|---|---|
| sky130A, `sky130_fd_sc_hd` | Abstracts of OpenROAD-flow-scripts `a0a81e028a051e8df9f52c947c507ae03c3646b9`; layouts and the memory `sky130_sram_1kbyte_1rw1r_32x256_8` of open_pdks `c6d73a35f524070e85faff4a6a9eef49553ebc2b` | Apache 2.0 |
| IHP SG13G2, `sg13g2_stdcell` | OpenROAD-flow-scripts, same revision, with the memory `RM_IHPSG13_1P_64x64_c2_bm_bist` | Apache 2.0 |

| Timing view, typical corner | SHA-256 |
|---|---|
| `sky130_fd_sc_hd__tt_025C_1v80.lib` | `ec0e1067a35c8bf20b11e58d1e8ac53326067e4dac84a125cc1b917a3518d0d9` |
| `sky130_sram_1kbyte_1rw1r_32x256_8_TT_1p8V_25C.lib` | `f36f91f35700d936c1c82aeaffed0084b938aceed60551588ae9a02cbd706f56` |
| `sg13g2_stdcell_typ_1p20V_25C.lib` | `7677a8918689f452e80405ad16a83e744709342574f2aedcc507c2758986b396` |
| `RM_IHPSG13_1P_64x64_c2_bm_bist_typ_1p20V_25C.lib` | `6064c5909605d9d4242df1ab3043598e558951122d210c18f12f1ab15badd044` |

## Reference tool

| Value | Setting |
|---|---|
| Identity | OpenROAD `26Q4-4490-g51b519df38` in the image `openroad/orfs@sha256:fe96a696dbe2b4f707610bdfa254957a77b013623e938da682bd0cc0134b86b1` |
| Host | linux/amd64, emulated on the machine below. Its run time is recorded and never compared |
| Seeds | 1, 2, 3, 4, 5 for `global_placement -random_seed` and `detailed_route -or_seed`. Clock tree and global routing have no seed |
| Input | The DEF that this package exports after `powerGrid`, so floorplan, port positions, macros and grid are equal |
| Other settings | Those of the flow scripts of the same revision for each design and process. Cell sizes and logic stay unchanged |

One run on gcd showed that the seeds change the placement, and that equal seeds give
equal bytes.

## Design set

| Process | Design | Cells | Nets | Sequential | Macros | Utilization | Clock, ns | SHA-256 of the netlist |
|---|---|---|---|---|---|---|---|---|
| sky130 | gcd | 277 | 313 | 35 | 0 | 38% | 1.1 | `764cbba7826aad3a5ca510f275efd90c2e33ea5a0f5fb39dfe6dc1011078387a` |
| sky130 | riscv32i | 4,852 | 5,025 | 1,056 | 0 | 45% | 6.0 | `29a31f7dc00299e813ed87e3f0a1d9dbd50f9f9ced1e3dc46d664ca68018fef0` |
| sky130 | aes | 11,952 | 12,213 | 562 | 0 | 35% | 3.6 | `6a07a9baf611a0f9a0d95948bb909c45907655322aa8ce44e17a808a822169a4` |
| sky130 | ibex | 14,913 | 15,071 | 1,938 | 0 | 50% | 8.0 | `367d7c0377d46c5d45e016d4acdaff4630bf891df8774ff3941827ada272cd1e` |
| sky130 | jpeg | 32,635 | 40,533 | 4,384 | 0 | 50% | 5.0 | `5ac53530be7cae37be0dd41a293ac4cb8f58f1e5c5e227f31a6cfd4dc422e395` |
| sky130 | tinyRocket | 21,625 | 23,642 | 3,725 | 3 | 45% | 10.0 | `d85d2c665619c3e4f1f1d033ff86f988c7fc63e90fd7a184063b2453dfd2555e` |
| IHP | gcd | 457 | 493 | 35 | 0 | 20% | 1.5 | `ef90adb992dcdfedb76f0d1d299be471921250357416d0e103b4a33f9269a895` |
| IHP | riscv32i | 9,673 | 9,739 | 1,055 | 0 | 60% | 2.0 | `7735c7bf7e9314c1ad372285896e5fd830f0af43fcfa05521a7379ed62246779` |
| IHP | aes | 15,876 | 16,135 | 562 | 0 | 60% | 2.0 | `e216661860f24306170c85d78959e8a5e4ccfe3adf44213ab9515bf8ee95b99f` |
| IHP | ibex | 18,917 | 19,075 | 1,938 | 0 | 70% | 8.0 | `e6ffd65904b99c9f96fa4091eae200e66cf7c5f30dd8686c2f3787b2ddeeb3fe` |
| IHP | jpeg | 79,238 | 79,258 | 4,384 | 0 | 50% | 4.0 | `74d74563dc530904426a9225817fee4902386d431735afd51ad5463271d70690` |
| IHP | tinyRocket | 34,551 | 34,877 | 3,725 | 3 | 45% | 8.0 | `5728190828f4c5b447bb78451e694da54700d5bcb218717024b48b2a5a3a04ea` |

Cells include the macros.

| Value of every design | Setting |
|---|---|
| Synthesis | [synthesize.sh](Acceptance/synthesize.sh) with Yosys 0.68 of the image. The digest above is that of its netlist |
| Buffers | Those of the mapper are removed. Buffers are added only where a net exceeds a library limit, as [prepare.tcl](Acceptance/prepare.tcl) states. Neither placer may change the netlist |
| Input and output delay | 20% of the clock period |
| Floorplan, macros, ports and power grid | [run.py](Acceptance/run.py) |

| Design | License of the source |
|---|---|
| aes, riscv32i, ibex, jpeg, tinyRocket | License file beside the source |
| gcd | None in the source. It was generated with PyMTL, which is BSD-3-Clause. The source is not redistributed |

tinyRocket covers macros. The flow scripts have no configuration of it for these
processes, so its [configuration and memory wrappers](Acceptance/tinyRocket) were
written for this profile. [verify.sh](Acceptance/tinyRocket/verify.sh) verifies the
wrappers with the models of the macros, alone and with a program that runs on the core.

## Machine and limits

| Value | Setting |
|---|---|
| Machine | Apple M4 Max with 36 GB. Each result records the system version |
| Time for one operation on the largest design | 3,600 seconds |
| Memory | 24 GB |
| Scaling set | 1,000 to 128,000 cells, doubling. It exceeds the largest design |
| Work for each object at the largest size | At most 1.5 times that at the smallest size |

No other work runs on the machine while time is measured.

## Independent checks of the exported stream

| Process | Rules | Connectivity |
|---|---|---|
| sky130 | Magic with the full rule style | Netgen |
| IHP | The minimal KLayout deck of the flow scripts covers width, spacing and density. Via enclosure, metal area and large arrays need the complete deck of IHP-Open-PDK, whose revision is fixed when it has run once on a correct and on a defective layout | The KLayout deck of the flow scripts |

The missing IHP deck does not judge placement. It is needed before the acceptance of
the complete sequence.
