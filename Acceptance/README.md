# Acceptance inputs

These files produce the inputs of [ACCEPTANCE_PROFILE.md](../ACCEPTANCE_PROFILE.md).

| File | Purpose |
|---|---|
| `synthesize.sh` | Maps one design with the pinned image. Needs Docker and network access for the first run |
| `prepare.tcl` | Replaces the buffers of the mapper before the netlist is written |
| `tinyRocket/` | Configuration, constraints, memory wrappers and port declarations of the design with macros |
| `tinyRocket/verify.sh` | Verifies the memory wrappers by simulation. Icarus Verilog 12.0 and clang 21 of Swift 6.4.3 were used |
| `sources.sha256` | Names and digests of the process views. They are not in this repository |
| `route.sh`, `place.tcl`, `route.tcl` | Place and route a power grid with the reference tool. `ReferenceAntennaTests` compares its antenna report |
| `reference_place.sh`, `reference_place.tcl` | Place one exported power grid with the reference tool and one seed. The density of each design is the one of its configuration. The cells stay unchanged |
| `adopt.py` | Gives an unplaced DEF the cell places of a reference placement, so that `import` accepts it |
| `measure.py` | Measures the wirelength of placed DEF files without the package or the reference tool |
| `place.py` | Places the power grids of `run.py` with given weights, measures the slack without and with wires, and exports each placement |
| `check_place.tcl` | Checks an exported placement with the reference tool |
| `fill.tcl` | Inserts filler cells into a placed or routed DEF with the reference tool |
| `spice.py` | Writes the synthesized netlist as SPICE for the comparison with an extracted layout |
| `run.py` | Executes `floorplan`, `powerGrid` and DEF export for each design |

```bash
Acceptance/synthesize.sh ihp-sg13g2 gcd <netlists>/ihp-sg13g2-gcd
python3 Acceptance/run.py <physical-design> <sources> <netlists> <new directory> ihp-sg13g2-gcd
```

`synthesize.sh` prints the digest of the netlist, which must equal the profile. Compare
it before use: all twelve netlists were mapped once with this recipe, and four of them a
second time with equal bytes.
