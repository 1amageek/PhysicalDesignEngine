# PhysicalDesignEngine Specification

## Purpose and authority

PhysicalDesignEngine turns a mapped gate-level design and exact process sources
into a legal, connected, measured physical implementation in standard formats. A
developer can run the whole path from netlist to layout stream with this package
alone, without a host application or an agent.

This file owns the requirements of physical construction, checking, interchange and
publication. The `PhysicalDesignLogicHandoff` product keeps its own requirements in
[its design](Sources/PhysicalDesignLogicHandoff/DESIGN.md); this specification does not
redefine them. Component `DESIGN.md`
files refine it and stay in force where they agree with it. If another document
disagrees, this file governs. [GOAL_STATUS.md](GOAL_STATUS.md) records which
requirements the implementation meets, and [IMPLEMENTATION_PLAN.md](IMPLEMENTATION_PLAN.md)
the order of the remaining work. A requirement is not a claim of implementation.

```mermaid
flowchart LR
  Sources["Exact process sources"] --> Admit["Admit and join inputs"]
  Design["Mapped design + constraints"] --> Admit
  Base["Base revision"] --> Admit
  Admit --> Build["Construct candidate"]
  Build --> Check["Independent check of encoded bytes"]
  Check -->|"all required checks satisfied"| Commit["Single commit point"]
  Check -->|"otherwise"| Refuse["No revision, measured facts"]
  Commit --> Out["Revision, diff, manifest, DEF"]
```

## Tool and agent responsibility

PhysicalDesignEngine executes the one operation that a request names. Its caller,
an agent or a person, chooses operations and their order, targets, constraints,
objectives, changes, retries and acceptance.

| Subject | Caller decides | PhysicalDesignEngine returns |
|---|---|---|
| Operation | Which operation to run, on which base revision and process sources | A new revision with its checks and measurements, or a typed refusal |
| Constraint | Every limit that the result must meet | Measured value and applied limit |
| Objective | Terms to optimize and their weights | The measured value of each term |
| Change and repair | Edits, targets, strategy, masters | The requested change, its checks before and after, and the check that refused it |
| Failure | Hypothesis, next change and whether to run again | Observed facts and the limits that applied |

An operation searches only inside the stated constraints. It never adds a target,
region, master, layer or strategy that the request omits.

### Failure facts

No result, manifest, revision, metadata value or message names another operation,
tool, reviewer or design change. State is reported as state: a net is `unrouted`,
not in need of routing. Diagnostics report the rule, entity, measured value,
applied limit and location. Values that were not measured are omitted.

`suggestedActions` is limited to correcting input that violates its contract: a
malformed record, a missing or undefined field, a missing or mismatched input, an
unsupported schema or format, or the name of the control that set a refused limit.
It never selects a value. It is empty for geometry conflicts, routing, placement
and numerical failures, failed checks and cancellation. When a message lists
several input violations, no single action is added.

## Scope

| In scope | Owner outside this package |
|---|---|
| Gate-level floorplan with macro poses that the caller states, power grid, placement of cells, clock tree, routing, ECO and fill | Device-level and custom cell layout: semiconductor-layout |
| Construction checks against the rules in the process sources | Signoff DRC and LVS verdicts: DRCEngine, LVSEngine |
| Measurements needed to drive construction | Timing and extraction algorithms: TimingEngine, PEXEngine. IR, EM, ESD and latch-up: ElectricalSignoffEngine |
| Projection of physical state to DEF, OASIS and GDSII | Byte codecs: swift-mask-data. Release stream packaging, validation and authorization: ReleaseEngine, which can take the exported stream as its source |
| Physical connectivity equal to the mapped design | Every logical change and its functional proof: the caller with LogicEngine. Scan order: DFTEngine |
| Raw evidence | Tool and process qualification: ToolQualification. Approval: the human |

The package makes no production, signoff or qualification claim and has no request
field that asks for one. Those decisions use this package's evidence elsewhere.

## Requirements

### Inputs

| ID | Requirement |
|---|---|
| PD-01 | Every operation requires the process manifest and the exact technology and cell views that it selects. There is no source-free execution, and no layer, direction, size, master or rule is synthesized. |
| PD-02 | Before construction, every artifact that the request references is read once and its digest, size, format and role are verified. An unreadable or different input refuses the operation. |
| PD-03 | Every revision names one exact mapped design, and every operation joins the revision to it. After contracting the recorded insertions of PD-10, instances, masters, ports, signal pins and net membership agree exactly. Supply connectivity comes from the domains of PD-21, which the revision retains. |
| PD-04 | Each operation has its own request type. A field that the operation does not consume cannot be expressed, and an unknown encoded field is refused. Each accepted field can change the result, a check or a limit. |
| PD-05 | The package has no default that affects a result. A missing value is taken from a process source when that source defines it, and is otherwise refused by name. The result records the origin of every such value. |
| PD-06 | A value that cannot be honored is refused. It is never replaced, clamped, reordered or downgraded to a warning. |
| PD-13 | Every coordinate, length and count of a request, a process source, a design source and a revision lies between -10^9 and 10^9 database units, also after placement. A number outside is refused where it enters. The bound keeps every squared distance and every area inside the integer type, so no value can end the process or wrap around. |

### Rules and checks

A **check** is a named rule applied to a named scope. The result lists every check
of the operation with its scope, rule source, checked object count and one outcome.

| Outcome | Meaning |
|---|---|
| `satisfied` | Evaluated over the whole scope with no violation |
| `violated` | Evaluated, with every violation reported up to a stated report limit and the exact total count |
| `notApplicable` | The revision contains no object in the scope; the premise is stated |
| `notEvaluated` | Not computed; the reason is stated |

| ID | Requirement |
|---|---|
| PD-07 | A **required** check must be `satisfied` or `notApplicable`, or no revision is published. A **measured** check is reported with any outcome. The caller can promote a measured check to required and cannot demote or disable a required one. |
| PD-08 | Checks are computed from the encoded candidate bytes and the process sources by a module that does not depend on any constructor. It reuses no occupancy, count or success flag of construction. It may use DRCEngine kernels, which are then not independent evidence. |
| PD-09 | Every statement in the selected process sources is classified as evaluated, irrelevant to physical construction, or unsupported. An unsupported statement that governs an object in the candidate refuses the operation. Statements are never dropped silently. |
| PD-10 | The package never changes logic. It can insert only non-inverting buffers and physical-only cells, and records each with its reason and the net or row it belongs to. A physical-only cell has no signal pin, except a protection cell: its master is an antenna cell in the cell source, and its single signal pin joins one net and drives nothing. Contracting those buffers and removing those cells with their pins reproduces the mapped design exactly. Every other change of instance, master or connection arrives as a new mapped design that the caller supplies, as in PD-26. |
| PD-11 | There is no aggregate geometry, timing or production claim. `completed` means only that a revision was committed and its required checks hold. |
| PD-12 | A result never outlives what it was built on. When a signal pin moves, disappears or changes net, the wires, patches and vias of its net are removed, unless the request routes that net; the net is then `unrouted`. The shield of a net goes with its wires. When an operation other than `fill` changes a cell or metal, all recorded fill is removed. The diff lists both. Supply shapes are kept; the common checks decide whether they are still legal and connected. Checks and measurements belong to one revision and are never carried to another. |

Checks common to every published revision, all required:

| Check | Scope |
|---|---|
| Structure | Identities, references, units, coordinate range, manufacturing grid |
| Design correspondence | PD-03 and PD-10 |
| Containment | Every object of the state inside its declared outline: rows and cells in the core; every other object, including the metal and cuts of vias, supply sources, tracks, regions and blockages, in the die. A cell that a region names lies inside it, and no other cell overlaps the region |
| Cell legality | Placed cells: site, row, orientation, symmetry, overlap, blockage, fixed state. A `placement` leaves no movable object without a place |
| Conductor rules | Present wires, vias, power shapes and fill: width, spacing, area, enclosure, cut, step and direction rules of the process sources, against all other metal, pins, obstructions and the cuts that cell abstracts state. Shapes conduct into each other only through a common edge or area |
| Shorts | No two nets share or touch metal, including supply nets, pins, obstructions and fill |
| Net state | The recorded state of every signal net equals the state computed from its shapes: `unrouted`, `partial` or `connected`. Any state can be published unless the operation requires a specific one |
| Supply connection | Where a domain has a grid, every grid shape and every supply pin of a placed cell is connected through metal to the declared source of its net |
| Preservation | Objects outside the operation's stated scope are identical to the base revision |

### Operations

One implementation is built in layers. Each operation writes one of them:

```mermaid
flowchart LR
  floorplan --> powerGrid --> placement --> clockTree --> routing --> fill
```

| Operation | Writes | Depends on |
|---|---|---|
| `floorplan` | Die, rows, tracks, ports, macros, regions, blockages, tap and end-cap cells. It has no base | Mapped design |
| `powerGrid` | Supply shapes, in place of an earlier grid | Frame, macros |
| `placement` | Poses of movable cells | Frame, macros, supply |
| `clockTree` | Clock buffers and clock wires, in place of an earlier tree | Poses, supply |
| `routing` | Wires of the selected nets in place of earlier ones, and protection cells | Poses, supply, other wires |
| `fill` | Fill cells and fill metal of a region | Everything before it |
| `eco` | Exactly the listed edits | The edited objects |

Every operation keeps what it does not write, with two exceptions that the diff lists: `clockTree` and `eco`
displace cells within the stated distance, and PD-12 removes wires and fill that lost their premise.
An operation can be repeated on a later revision. What depends on its layer is then removed by PD-12 or
judged by the common checks, so nothing outdated is published.

| Object | Rule |
|---|---|
| Macro | The caller states its pose in `floorplan`, because rows, taps and supply depend on it. Every other operation treats it as an obstacle, also when an imported one is not fixed. Naming one as movable or in an edit is refused |
| Tap, end-cap, protection and fill cells | No `placement` moves them. A protection cell whose net loses its wires is removed with them |
| Clock buffer | A `placement` can move it like any cell. The measured skew then belongs to the earlier revision |
| Clock net | `routing` changes it only when the request names it |

The caller compares macro poses by running `floorplan`, `powerGrid` and `placement` for each and reading the
measurements.

An operation exists only when it has a required result of its own. A change that the caller already
knows is an edit of `eco`. A property that every wire needs is a rule of `routing`.

Each operation adds these checks. "Measured" values are always reported.

| ID | Operation | Caller supplies | Required result | Measured |
|---|---|---|---|---|
| PD-20 | `floorplan` | Die and core shape or utilization with aspect ratio, sites, tracks when the technology does not define them, macro poses, regions for macros and hierarchy, port positions or edge regions, blockages, tap and end-cap masters with their distance rule | All mapped instances exist; rows, tracks, ports, macros and physical-only cells are legal, also next to blockages and regions; tap distance holds for every point of a row that a cell can cover | Core area, utilization |
| PD-21 | `powerGrid` | Domains, supply nets and their sources, and for each grid part its layers, width, pitch, offset and via arrays | Every requested grid part exists and is connected to its declared source; domains are isolated | Shape and via counts, metal use per layer |
| PD-22 | `placement` | Movable cells, density limit with its tile, objective weights for wirelength, congestion and timing, routing capacity of each layer, timing corners when timing is weighted | Global optimization followed by legalization and detailed improvement; every movable cell is placed legally; cells cover at most the density limit of the free row area of each tile; no other object changes | Half-perimeter wirelength, overflow by layer and tile, setup slack by corner with the named wire model. The values are computed from the stored state, so the same request without movable objects measures any other placement |
| PD-23 | `clockTree` | Clock roots, buffer masters, routing rules, corners, limits for skew, latency, transition and load, and the largest distance by which an existing cell can be displaced | Every sink is reached by exactly one path from its root; every limit holds at every corner on the constructed wires. Any tree topology is allowed. An existing tree can be measured again or rebuilt | Arrival, transition and load at each sink and corner; buffers; wire length; displaced cells |
| PD-25 | `routing` | Nets, layers with the part of the tracks that the nets can use, largest detour, permitted via masters in order of preference, and optionally a protection master. Optionally nondefault rules: for stated nets, the width and the spacing of each layer, the distance from a pin within which a wire can have the default width, and a shield with its supply net, its width and its distance on each layer and the part of the wires that it must cover | Every selected net is `connected`; obstacles are avoided and conflicts between selected nets are resolved by rerouting them. Every wire of a net with a rule has the width and keeps the spacing of the rule, except within the stated distance of its pins. Every shield is connected to its supply net and covers at least the stated part. Antenna ratios beyond a limit are removed by layer changes, and by protection cells when their master is given. A protection cell takes free sites and displaces nothing | Length by layer, single-cut and multi-cut vias, track use by layer and tile, protection cells, covered part of each shielded net. The check `antennaRatio` reports every ratio that remains, and the caller can require it. A refusal names the unconnected nets and the layers and tiles in which they still break a rule |
| PD-26 | `eco` | An ordered list of physical edits: move, insert buffer, remove an inserted buffer, change blockage, reroute net. The largest distance by which an existing cell can be displaced. For a logical change, also the new mapped design; a new instance gets a stated pose or has no place until a `placement` moves it | The revision agrees with the named mapped design, every edit is applied exactly, and all edits are published together or not at all. A rerouted net meets the requirements of `routing` | Difference between the two mapped designs, displaced cells, net states, rule values of the edited objects before and after, timing change when corners are given |
| PD-29 | `fill` | A region and the fill that it contains afterwards: filler and decoupling masters; for each layer the fill shapes, windows, step, minimum and maximum density, and nets that keep a distance. Without masters and layers the region is left without fill | Recorded fill of the region is replaced. Stated masters close every row gap, and every density window of a stated layer is inside both limits, including windows at the boundary | Density of each window before and after |
| PD-31 | `check` | A revision and the checks to run | No revision is created. All requested outcomes are returned | Every requested check |
| PD-32 | `import` | DEF, mapped design, process sources | The state represents every DEF statement, or the operation is refused | Record counts |
| PD-33 | `export` | A revision, format, cell layouts for a layout stream | DEF, OASIS or GDSII that represents every shape, net, pin and label of the revision, with cell geometry from the exact sources. Reading it back gives the same geometry and connectivity | Shape counts by layer |

PD-24, 27, 28 and 30 are retired and their numbers are not used again.

Pre-route values name the estimate that produced them. Extracted values name the
extraction. Neither can be presented as the other.

### Execution and publication

| Status | Meaning |
|---|---|
| `completed` | One immutable revision was committed, or a `check` or `export` finished |
| `blocked` | No revision. When a check is the reason, the result contains the outcome of every check. The reason is one of: input contract, unsupported statement, unsupported operation, violated required check, proven infeasible, or exhausted limit |
| `failed` | Storage, dependency or internal fault. It states whether publication is known not to have happened or is unknown |
| `cancelled` | Cancelled before the commit point. No revision |

| ID | Requirement |
|---|---|
| PD-40 | Proven infeasibility and an exhausted search are different reasons. Neither is reported as the other. |
| PD-41 | Publication has one commit point. Before it, nothing is discoverable as a revision, also after process termination. After it, the outcome is `completed` whatever happens to cancellation. Candidate bytes are encoded, stored, read back and checked before it. |
| PD-42 | If storage cannot confirm the commit, the result is `failed` with unknown publication. A query by run identity and request digest gives the final outcome. Repeating the same request returns the committed revision and never creates a second one. |
| PD-43 | A revision identifies its base revision, inputs, request, package version and checks by content. A revision is never changed or overwritten. |
| PD-44 | The same request, inputs, package build and platform give identical artifact bytes at any thread count. Times and machine facts are kept outside those bytes. A seed exists only in an operation that uses it, and is then required. |
| PD-45 | The declaration order of objects has no effect. Names can only break a tie between candidates of equal objective value. |
| PD-46 | The caller sets limits for time, work and memory. A refusal states the limit, its value and the amount used. A limit never yields a less optimized result under the name of a completed one. Cancellation and limits are observed within a bounded amount of work in every phase, including checks and encoding. |
| PD-47 | Work and memory grow with object count and local density. No phase compares all pairs of cells, shapes or nets. |

### Interfaces

| ID | Requirement |
|---|---|
| PD-50 | The typed API and the `physical-design` command execute the same operations through the same path and return the same encoded result. |
| PD-51 | Exactly one version of each request, result, revision and manifest schema is accepted. |
| PD-52 | The command accepts only `--request`, `--project-root` and `--help`. An unrecognized option fails with `unknown_option`. No operation catalog is published. |
| PD-53 | The package never imports Xcircuite or circuit-studio and does not invoke an external router or placer. External tools are independent references owned by EDAInteroperability. |

### Distribution

| ID | Requirement |
|---|---|
| PD-60 | A released revision builds from public pinned dependencies on a clean supported host. Its license and the licenses of retained fixtures are recorded. The supported platform is macOS; no WebAssembly or embedded result is claimed. |
| PD-61 | A developer can reproduce one complete run from netlist to layout stream, and one refusal for each reason, with the documented commands and retained fixtures. Every operation, field, check and status is documented in the interface reference. |

## Removed surfaces

These have no replacement alias. Code, fixtures and documents for them are deleted.

| Removed | Reason |
|---|---|
| Source-free execution and `geometrySmoke` | PD-01 |
| `executionIntent`, `productionConfiguration`, executable, process and stage-completion evidence types | Qualification is owned elsewhere |
| `claims.geometry`, `claims.timing`, `claims.production` | PD-11 |
| `requireRepairVerification` | PD-07 |
| The shared configuration type with defaults, `wirelengthWeight` and `congestionWeight` as unread values, `hotspotRepairMargin`, `deterministicSeed` | PD-04, PD-05, PD-44 |
| `timing_eco` and `drc_repair` as separate stages | They execute the same edits; `eco` replaces them |
| Stage identifiers `power_planning`, `clock_tree_synthesis`, `global_routing`, `detailed_routing`, `antenna_repair`, `hotspot_repair`, `fill_insertion` and `redundant_via_insertion` | The operations above replace them, also in engine identifiers |
| ECO master replacement without a new mapped design | PD-10 |
| Request schemas 7, 8 and 9 and other legacy decoding | PD-51 |
| Metadata values such as `requires_routing` | Net state replaces them |
| Stage wrapper modules that only forward | They own no contract |

## Acceptance

Evidence counts only for the revision, process and design that it executed. Tests
use real process sources. Synthetic sources are allowed for a single rule and never
support a statement about a real process.

### Reference sets

| Set | Content |
|---|---|
| Rule set | For each evaluated process statement: a case at the limit, one grid step inside and one step outside |
| Defect set | For each required check: a valid revision with one inserted defect that only this check should find |
| Known-optimum set | Generated placements and nets whose optimal value is known by construction |
| Design set | At least four public mapped designs on each of two processes. Together they cover logic-dominated, register-dominated and macro-containing designs. The largest is one that the reference tool completes and that has at least tens of thousands of cells. The two processes differ in layer stack, names and cell library; one is sky130A with `sky130_fd_sc_hd` |
| Scaling set | One generated family at increasing sizes with constant local density, up to at least the largest design of the design set |

The **reference tool** is an independent placement and routing implementation that
EDAInteroperability executes. The profile records its identity, version and settings.

An acceptance profile names the designs and the second process, and fixes the exact sources, constraints, seeds, machine and resource limits
of each set. Availability and license of each source are confirmed first. It is approved by a person before the operation it
judges is implemented. It is not changed to make a result pass.

### Criteria

| Requirements | Accepted when |
|---|---|
| PD-01, 02, 05, 06 | Removing, altering or replacing each input, and omitting each required value, refuses the operation by name and creates no revision, for every operation |
| PD-03, 10, 12 | Every single connection, master or instance change to the netlist or revision is detected. Contraction of the final design set equals its mapped netlist. The supply grid survives placement and connects every placed cell |
| PD-04 | For each request field, two accepted requests that differ only in that field give a different result, check or limit |
| PD-07, 08 | Every defect is reported by its check, and publication is refused. The checker has no dependency on constructor modules |
| PD-09 | A source with one added unsupported statement is refused when the statement governs an object. The two process libraries contain no unsupported statement that governs a constructed object |
| PD-31 | `check` returns the same outcomes as the publishing operation for the same revision, finds the whole defect set in stored revisions and creates none |
| PD-40 | Small cases with a known proof of infeasibility and feasible cases with an insufficient limit return their own reason |
| PD-43 | Changing any retained byte or reference of a revision is detected when it is read, and an existing revision is never overwritten |
| PD-11, 51 | Encoded results contain no removed key, and removed schemas are refused |
| PD-20 to 29 | Each design completes the full operation sequence through the API and the command. Required checks hold after every operation, and no operation in the sequence is refused. Each refusal reason in this file has a real case |
| PD-22, 23, 25 quality | For wirelength, clock skew, routed length and via count, the geometric mean over the design set is no worse than the reference tool with the same inputs. Overflow is zero wherever the reference tool reaches zero. No design is worse than the worst result of the reference tool over the profile's fixed seeds. One evaluator measures both |
| PD-22, 25 | Known-optimum results report their distance from the optimum. Raising an objective weight never worsens that term's geometric mean over the design set |
| PD-32, 33 | Export followed by import or stream reading reproduces geometry and connectivity for the design set |
| PD-08, 09, 33 | A DRC and LVS implementation that shares no rule evaluation with the checker runs on the exported stream. It finds no violation of a rule that the result reports as `satisfied` and matches the mapped netlist |
| PD-41, 42 | The formal model below holds, and the implementation passes termination, cancellation and storage faults injected at every step |
| PD-44, 45 | Repeated runs, different thread counts and reordered declarations give identical bytes. Consistent renaming of all objects, masters and layers keeps every quality criterion |
| PD-46, 47 | Every limit is refused at its boundary. Counted work per object on the scaling set stays within the profile's bound, and total time and peak memory are recorded for the design set |
| PD-50, 52, 53 | API and command results are equal for every operation; unknown options and unusable documents run nothing |
| PD-60, 61 | A clean host without workspace checkouts builds the package and repeats the documented runs |
| Failure facts | Encoded completed and refused results of every operation, including revisions and manifests, contain no operation name other than their own and no action outside input corrections |

### Regression counterexamples

These results of revision `71e56e8` must be impossible:

| Counterexample | Requirement |
|---|---|
| A power grid whose two supplies overlap on one layer is published | Shorts, PD-07 |
| A revision with a known remaining violation is published because verification was turned off | PD-07 |
| A run is reported as cancelled while its files remain as a complete revision | PD-41 |
| An operation completes although its design, constraint and process files do not exist | PD-02 |
| A clock wire longer than the stated maximum, or on another layer than requested, is published | PD-06 |
| Renaming cells multiplies the placed wirelength | PD-45 |
| Global and detailed routing return the same wires | PD-25: only wires exist, and an estimate is a measurement of `placement` |

### Formal verification before implementation

| Contract | Method |
|---|---|
| PD-41 and PD-42: staging, commit, cancellation, termination, unknown outcome, repeated request | TLA+ model checking. No visible partial revision, no cancelled or blocked run with a revision, at most one revision for a request, and every run eventually resolvable |
| PD-10: insertion and contraction | Lean proof that, for one mapped design, any sequence of inserting buffers and removing inserted buffers contracts to the original connectivity. Protection cells are outside the model: removing one removes a pin that the mapped design does not have, and changes no other pin and no parent net |

Other requirements are established by execution. A model result does not cover the
implementation until the fault tests above connect them.
