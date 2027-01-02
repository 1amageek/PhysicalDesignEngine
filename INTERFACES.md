# PhysicalDesignEngine Interface Reference

[SPEC.md](SPEC.md) governs. This file describes the encoded documents and the typed
interface, which have the same fields. The [retained run](Fixtures/README.md) uses
every implemented operation.

## Command and typed interface

```text
physical-design --request <file> --project-root <directory>
physical-design --help
```

| Typed interface | Use |
|---|---|
| `PhysicalDesignEngine(projectRoot:store:)` | Creates an engine for the input files below one directory and one store |
| `PhysicalDesignEngine.request(from:)` | Decodes a request document strictly |
| `execute(_:)` | Executes a request or returns the recorded outcome of its run |
| `PhysicalDesignEngine.data(of:)` | Encodes a result as the command prints it |

The command stores revisions in `.physical-design` below the project root.

| Exit status | Meaning |
|---|---|
| 0 | `completed` |
| 1 | `blocked`, also for an unusable option or document |
| 2 | `failed` |
| 3 | `cancelled` |

## Request

All lengths are integers in database units. Every number in `parameters`, except
the `byteCount` of a file, lies between -10^9 and 10^9. A rectangle is `[x0, y0, x1, y1]` and a
point is `[x, y]`. Orientations are `N`, `S`, `E`, `W`, `FN`, `FS`, `FE` and `FW`.
Unknown and repeated fields are refused.

| Field | Meaning | Present for |
|---|---|---|
| `schemaVersion` | `1` | All |
| `run` | Name of the attempt: 1 to 128 letters, digits, dots, hyphens and underscores. It is not part of a revision. Two names of one store cannot differ only in case | All |
| `design.netlist`, `design.top` | File reference of the mapped Verilog netlist and its top module | All |
| `process.manifest` | File reference of the PDKKit manifest | All |
| `process.technology`, `process.cells` | Asset identifiers of the technology LEF and of the cell LEF views | All |
| `limits.seconds`, `limits.work`, `limits.memoryBytes` | Positive limits. One unit of work is one visited object, 16 characters of LEF or DEF text, or 4096 bytes of a file | All |
| `reportLimit` | Largest number of violations that a check lists. The count is always exact | All except `export` |
| `requiredChecks` | Measured checks that must also hold | Operations that publish a revision |
| `operation` | The operation name | All |
| `base` | Identity of a revision that a recorded run published | `powerGrid`, `check`, `export` |
| `parameters` | The values of the operation | See below |

A file reference has `path`, `sha256` and `byteCount`. The path is relative to the
project root and cannot leave it. It names a regular file. A manifest asset needs `sha256` and `byteCount`, and
its role and format must both name the view that is read: `lef`, `gdsii` or `oasis`.

The netlist file can contain, besides the top module, modules that only declare the
ports of a cell. They are required when several nets connect to one vector pin of that
cell, because the cell LEF does not state the bit order. Without one the input is
refused with `undeclared_bit_order`.

### `floorplan`

| Field | Meaning |
|---|---|
| `outline` | `die` and `core`, or `utilizationPPM`, `heightPerWidthPPM` and `margins` (left, bottom, right, top) |
| `site`, `firstRowOrientation` | Row site and the orientation of the lowest row. The next rows alternate |
| `tracks` | Optional `layer`, `axis`, `start`, `step`, `count`. When absent, the technology pitch and offset define them |
| `portEdges` | `edge`, `layer`, `from`, `to`, `width`, `depth`, `ports`: the ports are spread over the range in the given order |
| `portShapes` | `port`, `layer`, `rect`: exact metal of a port |
| `macros` | `instance`, `at`, `orientation` and `halo`, the distance around the macro that rows leave free |
| `regions` | `name`, `rects`, `instances`. The instances lie inside the rectangles and no other cell does. The operation adds the taps and end caps that it places inside to `instances` |
| `blockages` | `rect` and optional `layer`. Without a layer it blocks placement |
| `taps` | Optional `master` and largest `distance` from a point of a row to a tap. Points under a placement blockage need none. Each tap is as far right as the distance and the following taps permit |
| `endCaps` | Optional `left` and `right` masters. A blocked row end refuses the operation |

### `powerGrid`

| Field | Meaning |
|---|---|
| `supplies` | `name` and `use` (`power` or `ground`) |
| `domains[].name`, `region` | The region, or the core when absent |
| `domains[].pinNets` | Supply net for each supply pin name |
| `domains[].rails` | `layer`, `width` |
| `domains[].straps` | `layer`, `nets`, `width`, `spacing`, `pitch`, `offset`. A strap that no connection joins to the grid of its net refuses the operation |
| `domains[].macroHalo` | Distance between straps and a macro with metal on their layer. Required when the domain contains one |
| `domains[].connections` | `from`, `to` and one generate rule for each cut layer. Supply pins of macros on `from` are connected too |
| `domains[].sources` | `net`, `layer`: the straps at which the net is supplied from outside |

A new grid keeps the shields of routed nets. It is refused with `shielding_supply` when it no longer declares the
supply net of a shield.

### `placement`

| Field | Meaning |
|---|---|
| `movable` | Optional names of the cells to move. When absent, all that are not fixed. An empty list moves nothing and measures the base. Naming a macro, a physical-only cell or a fixed cell is refused |
| `density` | `tile` and `maximumPPM`: in each square tile, cells that the request can move cover at most this part of the row area that blockages and all other placed instances leave free |
| `objective` | `wirelength`, `congestion` and `timing`: weights from 0 to 1000, at least one of them positive. Only the ratio of positive weights matters |
| `congestion` | `tile` and `layers` with `layer` and `capacityPPM`, the part of the free tracks that signal nets can use |
| `timing` | `constraints` (file reference of an SDC source) and `corners`: `name`, `libraries` (manifest assets), `resistance` in milliohm and `capacitance` in attofarad for each micron of wire. At least one corner. The libraries of a corner have the same units of time and capacitance, and the constraints use them. Required when timing is weighted |

A placement that moves a cell removes the wires of its nets and all recorded fill. A new power grid removes
all recorded fill.

The first tile begins at the lower left corner of the core. The last tile of each axis contains the
remainder, so no tile is smaller than the stated size.

| Measurement | Meaning |
|---|---|
| `halfPerimeterWirelength` | Sum over the signal nets of the half perimeter of the box around the pins. A pin lies at the center of the box around its shapes |
| `overflow` | For each layer, the estimated demand beyond the capacity, summed over the tiles, as track length. `overflowTiles` is the number of these tiles and `maximumUse` the largest use of a tile |
| `worstSetupSlack`, `totalNegativeSetupSlack` | For each corner, in femtoseconds, with the wire model `spanningTree`. Present when the request has `timing`, also when its weight is zero |
| `unconstrainedEndpoints` | For each corner, the number of data pins and output ports that no constrained path reaches |

The wire model `spanningTree` joins the pins of each net by a tree of least rectilinear length.
Resistance and capacitance of a connection are its length times the values of the corner. Clocks
are ideal. The term that `timing` weights is the sum over the corners of the total negative setup
slack. It is zero when every endpoint meets its constraint, and then the weight has no effect.
[SetupAnalysis](https://github.com/1amageek/TimingEngine/blob/main/Sources/SetupAnalysis/DESIGN.md)
owns the analysis and the commands of the constraints that it accepts. Any other command,
an unknown cell and a loop of gates are refused. Every pin of a net needs a position.

### `routing`

| Field | Meaning |
|---|---|
| `nets` | Optional names of the signal nets to route. When absent, every signal net. The present wires and protection cells of these nets are removed first |
| `layers` | `layer` and `capacityPPM`, the part of the free tracks of each tile that signal nets can use. Neighboring routing layers in ascending order. Wires use only these layers. A patch beside the pad of a via can also lie on the layer of a pin |
| `tile` | Side of the square tile in which the use of tracks is limited and measured |
| `maximumDetour` | Largest length in database units by which a net can exceed the spanning tree of its pins |
| `vias` | The via masters that can be used, in order of preference. Every pair of neighboring layers needs one |
| `rules` | Optional nondefault rules, as below. A net can have one rule |
| `protection` | Optional master of the protection cell: an antenna cell with one input that fills sites of one row |

| Field of a rule | Meaning |
|---|---|
| `name` | Name of the rule in the revision and in DEF |
| `nets` | The selected nets with this rule |
| `layers` | `layer`, `width` and `spacing` for each layer on which the rule differs from the process. The width is a multiple of twice the manufacturing grid. The spacing is at least the one that the process needs for the width |
| `taper` | The largest distance from the box around a pin, in each direction, at which a wire can have the default width and spacing |
| `shield` | Optional `supply`, the supply net; `layers` with `layer`, `width` and `spacing`, the distance between the wire and the shield; `coveragePPM`, the least covered part. Its layers are layers of the rule |

Wires on the layers of a rule have its width and keep its spacing to the metal of all other nets except their shield.
Pads of vias and patches keep the spacing of the process. A shield is supply metal on both sides of a wire along the
direction of the layer. Vias join it to the grid of its net or to another connected shield of the net. A piece without
such a via is left out. The covered part is the length of wire with a shield on both sides, relative to the length of
all wires of the net except tapers. So wires on layers without a shield lower it.

| Measurement | Meaning |
|---|---|
| `wireLength` | For each layer, the length of the center lines |
| `singleCutVias`, `multiCutVias` | For each cut layer |
| `trackUse`, `fullTiles` | For each layer, the largest used part of the free tracks of a tile, and the number of tiles at their capacity |
| `protectionCells` | Number of inserted cells |
| `shieldCoverage` | For each net with a shield, the covered part in parts per million |

A track is free where the center of a wire with the width of the layer keeps its distance to supply metal,
blockages and the metal of macros. Overlapping obstacles count once. A wire uses the free part of the track
nearest to it. Metal inside the distance of a macro pin, which only the net of that pin can have, uses nothing.
A wire with a rule uses every track closer than half the sum of its width and spacing, at least the nearest one. A shield uses tracks like
a wire. The same free tracks are the capacity in `placement`.

| Refusal | Reason | Condition |
|---|---|---|
| `unplaced_pin` | `inputContract` | A pin of a net has no position in the base. A `placement` with weight for timing refuses it too |
| `pin_access`, `unreachable_pin` | `infeasible` | Fixed metal leaves no way to a pin on the tracks |
| `detour` | `infeasible` | The shortest way between two pins of a net past the fixed metal alone is longer than the net can be |
| `detour` | `unresolved` | No such proof exists, but the shortest route that the search found without regard to other nets is too long |
| `unreachable_pin` | `unresolved` | The search found no way to a pin, without a proof |
| `unreachable_rule` | `unresolved` | The distance `taper` leaves no way from a pin to a wire with the rule |
| `rule_conflict` | `inputContract` | A net that keeps its wires has a rule of the same name with other values |
| `shield_coverage` | `unresolved` | The search ended, and only shields that cover less than the stated part are left |
| `unresolved_conflicts` | `unresolved` | The search ended with open nets. A way can exist |

### `check`

| Field | Meaning |
|---|---|
| `checks` | Names of the checks to report. Each outcome equals the one of the publication, except for the length of the violation list |

### `import`

DEF does not state the following values, so the caller supplies them.

| Field | Meaning |
|---|---|
| `source` | File reference of the DEF source |
| `core` | Core outline |
| `tapRule` | Optional `master`, `distance` |
| `domains` | `name`, `region`, `pinNets` |
| `supplySources` | Optional `net`, `layer`, `rect` for a supply net without a pin in the source |

A nondefault rule needs `HARDSPACING`, because the state holds required distances only. An entry of a rule with
nothing but the default width stands for a layer without a rule. An export writes such an entry for every other routing layer,
because other tools need it.

A statement or attribute that the state cannot hold refuses the import, for example a
signal net or pin with a `USE` other than `SIGNAL`, a pin whose net does not list it, or a group
that does not have the name of its region. Component `SOURCE` gives
the origin of an instance: `NETLIST` is mapped, `TIMING` an inserted buffer, `DIST`
physical-only. A `DIST` component that is `PLACED` and has no signal pin is recorded as fill.

### `export`

| Field | Meaning |
|---|---|
| `format` | `def`, `gdsii` or `oasis` |
| `layers` | For a stream: `layer` with its `drawing`, optional `pin` and `label`, each as `layer` and `datatype` |
| `layouts` | For a stream: manifest assets with the cell layouts |

A stream needs a position for every instance. OASIS cannot rotate a text, so labels
lose their orientation in that format only.

### Unavailable operations

`clockTree`, `fill` and `eco` end with `unsupportedOperation`.

## Result

| Field | Meaning |
|---|---|
| `schemaVersion`, `run`, `operation` | As in the request |
| `request` | Digest of the request without its run name |
| `status` | `completed`, `blocked`, `failed` or `cancelled` |
| `publication` | `committed`, `none` or `unknown` |
| `revision` | Identity of the committed revision |
| `output` | `format`, `object`, `byteCount` of an export |
| `checks` | Outcomes as below, also when one of them blocks the operation |
| `measurements` | `name`, optional `subject`, `unit`, `value` |
| `valueOrigins` | `field` and `source` of each value that a process source supplied |
| `refusal` | `reason`, `code`, `subject`, `message`. `suggestedActions` corrects one input field and is empty for every other reason. A routing also gives `nets`, the nets without a legal connection, and `tiles`, the layers and tiles in which these nets still break a rule |
| `failure` | `code`, `message` |

| Refusal reason | Meaning |
|---|---|
| `inputContract` | A field or input file is absent, different or contradictory |
| `unsupportedStatement` | A source contains a statement that cannot be represented or evaluated |
| `unsupportedOperation` | The operation has no conforming implementation |
| `violatedCheck` | A required check is violated or was not evaluated. A violation is named first, because it can be the cause of a missing evaluation |
| `infeasible` | No solution exists for the supplied values |
| `unresolved` | The search ended without a solution. It is no proof that none exists |
| `exhaustedLimit` | A limit ended the work |

`failed` can be repeated with the same request. With `unknown` publication the repetition
returns the recorded outcome when there is one. With `none` nothing was published. A run name
that belongs to another request, or that differs from a recorded one only in case, is refused
with `run_identity_conflict`.

`SIGINT` and `SIGTERM` cancel the command. A second signal ends the process.

## Checks

| Name | Rule |
|---|---|
| `structure` | Identities, references, coordinate range |
| `designCorrespondence` | Agreement with the mapped netlist after contraction of inserted buffers |
| `containment` | Every object inside the die or the core; the cells of a region inside it and no other cell |
| `cellLegality` | Site, row, orientation, overlap, blockage. For a placement also: no movable instance without a place |
| `placementDensity` | Cell area in each tile of a placement within its density limit |
| `routingLimits` | The selected nets of a routing use only its layers and via masters, keep its largest detour and fill no tile beyond its capacity. They have the rules of the request, tapers only near their pins, and shields at their place that cover the stated part |
| `wireRules` | Width of each wire of a net with a nondefault rule, and its distance to the metal of all other nets except its shield |
| `tapDistance` | Distance from every point of a row to a tap |
| `manufacturingGrid` | Constructed objects and used vias on the manufacturing grid |
| `wireWidth`, `metalSpacing`, `metalArea`, `enclosedArea` | Merged metal |
| `cutSize`, `cutSpacing`, `cutEnclosure` | Size, distance and surrounding metal of each constructed cut. The distance includes the cuts in cell abstracts |
| `cutCount` | Number of cuts of each via on wide metal |
| `shorts` | Metal shared by two nets |
| `netState` | Recorded state of each signal net, isolated metal. Shapes that share only a corner are not connected |
| `supplyConnection` | Connection of grid shapes and supply pins to their source |
| `preservation` | Objects outside the scope of the operation are unchanged. A routing adds only cells of its protection master |
| `wellSupply` | Measured. Each n well, and the p wells as one substrate, reach a supplied contact and have one net. Not evaluated when a placed cell describes no well |
| `antennaRatio` | Measured. Ratios at every gate pin of a cell on a routed net. Not evaluated when a cell states no gate area for a pin of the net |

Each outcome has `name`, `scope`, `source`, `isRequired`, `checkedObjects`, `outcome`
(`satisfied`, `violated`, `notApplicable`, `notEvaluated`), `violationCount`, `violations`
and `reason`. A violation has `rule`, `objects`, `layer`, `region`, `measured` and
`required`. Lengths and areas are in database units. `antennaRatio` gives thousandths of
a ratio, the measured value rounded up and the limit rounded down.

When a check stops a publication, `violationCount` and `violations` are in the `checks` of
the blocked result.

## Store

| Object | Content |
|---|---|
| Revision | `schemaVersion`, `package`, `operation`, `request`, `base`, `state`, `checks`, `statements`, `design`, `process` |
| `state` | The complete physical state |
| `checks` | The outcomes of the revision |
| `statements` | The class of every process statement: `evaluated`, `irrelevant` or `unsupported`, with its reason |

An object with identity `<sha256>` is the file `objects/<first two digits>/<sha256>`.
