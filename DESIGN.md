# PhysicalDesignEngine Design

[SPEC.md](SPEC.md) owns the requirements. This file explains how the package meets
them. [GOAL_STATUS.md](GOAL_STATUS.md) states what is implemented.

## Modules

The build system enforces the separation. The checker cannot use a constructor,
because its target does not depend on one.

```mermaid
flowchart TB
  Model["PhysicalDesignModel: state, process rules, geometry, limits"]
  Checks["PhysicalDesignChecks"] --> Model
  Construction["PhysicalDesignConstruction"] --> Model
  Interchange["PhysicalDesignInterchange: LEF, netlist, DEF, OASIS, GDSII"] --> Model
  Publication["PhysicalDesignPublication: content store, run slot"]
  Engine["PhysicalDesignEngine: request, execution, result"] --> Checks
  Engine --> Construction
  Engine --> Interchange
  Engine --> Publication
  CLI["PhysicalDesignCLI"] --> Engine
```

| Module | Owns | Must not know |
|---|---|---|
| `PhysicalDesignModel` | Integer geometry, spatial index, compiled process rules, mapped design, physical state, check outcomes, execution limits | Files, formats, algorithms |
| `PhysicalDesignChecks` | Every rule evaluation on a state | Constructors and requests |
| `PhysicalDesignConstruction` | One constructor for each operation | Checks, files, publication |
| `PhysicalDesignInterchange` | Conversion between the model and standard formats, classification of process statements | Requests, publication |
| `PhysicalDesignPublication` | Immutable objects and the single commit point | The meaning of the bytes |
| `PhysicalDesignEngine` | Typed requests, input verification, the execution sequence, results | Geometry algorithms |

## Execution

```mermaid
flowchart LR
  Decode["Decode request"] --> Slot{"Run already decided?"}
  Slot -->|yes| Recorded["Return the recorded result"]
  Slot -->|no| Inputs["Read and verify every input"]
  Inputs --> Construct["Construct candidate"]
  Construct --> Encode["Encode and stage bytes"]
  Encode --> Check["Decode staged bytes and check"]
  Check --> Commit["Create run slot"]
```

1. The request is decoded strictly. A key that the request type does not define is
   refused, so a value cannot be ignored silently.
2. Every referenced file is read once. Its size and SHA-256 must equal the request.
3. The constructor returns a candidate or a typed refusal.
4. The candidate is encoded canonically: sorted keys, objects sorted by identity.
5. The checker receives the state decoded from the stored bytes, the compiled rules
   and the mapped design. It never receives constructor data.
6. The run slot is created once. Its content is the result.

## Publication

The protocol follows [Publication.tla](Formal/Publication.tla).

| Object | Path below the store root | Rule |
|---|---|---|
| Content | `objects/<first two digits>/<sha256>` | Written to a temporary name, synchronized, then linked. An existing object must have equal bytes |
| Run outcome | `runs/<run>.json` | Created by an exclusive link after its bytes are synchronized. The directory is synchronized before the reply |

The slot is the only commit point. It records `completed`, `blocked` or
`cancelled`. A reply is always read from the slot. If two processes execute the
same run, both return the first recorded outcome. A slot that belongs to another
request refuses the run. If storage fails, nothing definite is reported and the
same request can be repeated. A storage fault before the slot is written is reported as
`failed` without a publication.

A file is read only when it is a regular file, so a pipe or a device cannot block a run. Two
run names that differ only in case have one slot on some file systems; the second one is refused.

A revision is a content object. It names the base revision, the state object, the
check report, the inputs, the request digest and the package version. Its digest is
its identity. The run identity is not part of a revision, so equal work under two
run names gives one revision.

A run can end after its revision object was stored and before its slot exists. Such an
object is not a revision. An operation accepts a base only when a recorded outcome
names it, which reads the outcomes of the store and is linear in their number. A limit
or a cancellation has no effect after the revision object is stored.

## State

One database unit is the integer unit of all coordinates. Layers are named as in the
technology source.

`AdmittedRange` is the only definition of the numbers of PD-13. The constructors and the
import examine the parameters of the request, and the process compiler examines the sources.
The checker examines the state again before it computes with it: when a
number or a placed shape is outside, `structure` is violated and every other check is
`notEvaluated`. With coordinates up to 10^9 a squared distance is at most 8 * 10^18.

`PhysicalState.forEachNumber` and `forEachElement` are the only enumerations of what a state
contains. Range, layer, grid and containment checks take their objects from them, so an
object kind cannot be forgotten by one check. A test compares the first one with the stored
properties of the state.

| Part | Content |
|---|---|
| Frame | Die, core, rows, tracks, global routing cells, placement regions, blockages, tap rule |
| Instances | Master, pose, fixed state, and origin: `mapped`, `buffer`, `physicalOnly` or `fill` |
| Ports | Direction, signal net and shapes |
| Signal nets | Terminals, parent net for a buffer output, state, wires, metal patches beside wires, vias |
| Supply | Domains, supply nets, pin rules, sources, shapes, vias |
| Via definitions | Fixed technology vias and arrays built from generate rules |
| Fill | Metal shapes without a net |

A buffer output net names its parent net. Contraction follows parents, which is the
relation proved in [Contraction.lean](Formal/Contraction.lean).

## Process rules

Interchange converts each LEF statement to an integer rule. A value that is not on
the database grid is refused. Every statement kind gets one class.

| Class | Consequence |
|---|---|
| `evaluated` | A check applies it |
| `irrelevant` | It has no effect on physical construction; the reason is recorded |
| `unsupported` | An operation that uses the layer or master it governs is refused |

A statement that the LEF codec does not know refuses the source. Every stored property of the
codec's LEF types has a declared treatment for the technology view and for a cell view, and a
test fails when the codec gains a property without one.

| Statement | Treatment |
|---|---|
| Shape in a cell on a layer that the technology does not declare | Unsupported for the master. A declared layer without metal, such as an implant, is irrelevant |
| `LAYER`, `VIA`, `VIARULE`, `UNITS` or `MANUFACTURINGGRID` in a cell view | It has to repeat the technology view, otherwise it is unsupported or contradictory |
| `MACRO` in the technology view | A master like one of a cell view |
| `SITE` with two sizes | Refused |
| Pin without `DIRECTION` | Input, which is the default of the standard |
| `FOREIGN` with a point | The point is the lower left corner of the cell in layout coordinates, so the layout origin lies at its negative. Without `FOREIGN`, the layout has the coordinates of the macro |
| Via that does not join a cut layer with the routing layers directly below and above it | Unsupported |

Each statement has a scope: the library, one layer, one via or one master. An unsupported
statement refuses an operation when the state uses an object in its scope. The engine
tests this before a revision is published and at the start of `check`.

## Netlist and DEF

The netlist reader accepts flat structural Verilog: port and wire declarations with
ranges, and instances with named connections to nets, part selects, whole vectors and
concatenations. It names bits `name[index]`. A module is read completely before a name is
resolved, so a name has the same meaning before and after its declaration. The bit order of a vector pin comes only
from a module in the same source that declares the ports of the cell; it is never
guessed. Every other construct is refused with its line.

The sources of a supply net are the rectangles of one DEF pin with the name of the net,
`SPECIAL` and `USE POWER` or `GROUND`. The special net names that pin and the supply pins
of the cells, so another tool finds the complete supply connectivity in the file.

The DEF codec skips words that it does not know. The reader therefore writes the
decoded document again and compares how often each token occurs. A token that was lost
refuses the import. A value that the codec holds and the state does not would pass this
count. The reader therefore also writes the state as a DEF document and compares every
attribute of nets, pins and components with the source. Before the count, it replaces each
`*` in a route by the coordinate that the standard gives it. The writer reads its own bytes back and compares every section.
Both the DEF and the stream writer sort the state first, so the declaration order has
no effect on the bytes. A GDSII cell whose source states no time has the time
1970-01-01, because the codec would otherwise write the current time.

## Inserted buffers

Contraction needs proof that a master is a non-inverting buffer. The checker receives
the set of proven masters. No cell library source supplies that proof yet, so the set is
empty and every inserted buffer is refused with the rule `bufferFunction`. The clock
tree step has to supply it.

## Placement

```mermaid
flowchart LR
  Problem["Cells, pins, free row sites"] --> Global["Global: smooth wirelength + density field"]
  Global --> Legal["Legalize in rows"]
  Legal --> Detail["Detailed improvement"]
  Detail --> State["State"]
  Estimate["Congestion and slack"] --> Global
  Estimate --> Detail
  State --> Measure["Measure the state"]
```

| Part | Method |
|---|---|
| Global placement | Weighted-average wirelength and an electrostatic density potential, solved with a cosine transform and minimized with Nesterov's method. Each placement region has its own field |
| Legalization | Cells in ascending position enter the row with the least displacement. The cells of a row then take the positions with the least squared displacement |
| Detailed improvement | Exact integer wirelength. Moves and swaps between rows, reordering in windows, optimal positions for a fixed order, assignment of independent cells of one width, mirroring |
| Congestion | Demand of each net from its spanning tree, spread over the two shortest bends, against the tracks that supply metal, blockages and macros leave free. Cells of crowded tiles are widened and the global placement continues from a saved point, which gives a sequence of legal solutions |
| Timing | Setup slack from `SetupAnalysis` of TimingEngine for the spanning trees of a solution. Construction receives it through `SlackEstimator`, which the engine implements. Nets with negative slack gain weight, and the global placement continues from the saved point |

Which weights are positive decides the sequence of solutions. Their values do not. They select the
solution with the least weighted sum of measured terms, each relative to the first solution. So a
larger positive weight never worsens its term. Congestion and timing are optional terms: without a
weight for either only the first solution is built. A solution that is worse than the first in an
optional term with weight is no choice, so the first weight for one of them never worsens that term.
When the other optional term already has weight, the new weight changes the sequence, and only the
measurement over the design set shows its effect. A later solution can be shorter than the first by
chance, so a request without these weights does not always have the least wirelength.

The sequence ends when four solutions in succession improve no weighted optional term by one percent,
or when all of these terms are zero.

No step uses a random number. Sums run in the order of the state, so equal inputs give equal
bits. The operation ends when the density target is reached and a pass of the detailed
improvement gains less than one part in a thousand. A limit ends it as `exhaustedLimit`.

A revision names its request by digest, and the request is a content object. `check` reads what a placement
or a routing allows from there, so it judges what the publication judged.

## Routing

The router works on one graph for the whole design. The wires of the nets are the only record of the use of
tracks. A long connection first looks for a corridor of tiles in this record. The corridor bounds the path
search and is then discarded, so no estimate becomes a second owner of a decision.

```mermaid
flowchart LR
  Graph["Track graph with fixed metal"] --> Access["Accesses of every pin"]
  Access --> Search["Route each net by least cost"]
  Search --> Metal["Metal of the net: wires, vias, patches"]
  Metal --> Conflict{"Conflicts?"}
  Conflict -->|"yes: raise their price"| Search
  Conflict -->|no| Ratio{"Antenna ratio too large?"}
  Ratio -->|"yes: guard the gate, then a protection cell"| Search
  Ratio -->|no| Vias["First listed via master that fits each place"]
  Vias --> Result
```

| Part | Contract |
|---|---|
| Graph | A layer has nodes where its tracks meet the tracks of the neighboring selected layers. Wires follow the preferred direction. A jog joins two neighboring tracks of a layer and costs twice its length. Vias join two layers at a common point |
| Access | A pin is reached by a via or by a track that meets its metal, at any position of the manufacturing grid. From there a short wire leads to a node. A pin with few ways out also leaves between the tracks. The pad of a via and the pin have the least area together, because no wire extends metal on the pin layer. A pin without an access refuses the request by name |
| Occupancy | An edge, via or jog is marked when metal of another net is too close to it. Marks are counted, so removing a net restores the state exactly. Marks of cells, supply and blockages are permanent and carry the net that may ignore them |
| Search | Best-first search from the present tree of a net to its nearest open pin. The cost is length, vias and jogs, and for every conflict a present and an accumulated price. The estimate of the rest is weighted by 1.05 and a node is visited once, so the work is bounded by the nodes of the search area. A path can cost slightly more than the cheapest one |
| Free tracks | `FreeTracks` of the model holds the free intervals of every track. Placement, routing and the check `routingLimits` read the same ones, so a capacity has one meaning. Use never exceeds the free length of a tile on its tracks |
| Corridor | The tiles of the cheapest way through the tile grid. Tiles with more than 60% of their limit in use cost more. It applies only when it leaves out most of the search window. Without a path inside it, the whole window is searched |
| Metal | Each piece of metal gets the minimum area by extension along its track. A notch in the metal of one net is closed by a patch. These shapes mark elements like wires |
| Negotiation | Only nets with a conflict are removed and routed again as a whole. The present price grows with each round up to a cap. The accumulated price of a place grows once for each conflict there, on both sides, and fades in a round after the number of open nets fell clearly. A net searches a larger area after every second try, and passes others at a higher price after every eighth |
| Groups | Nets without a common tile are routed at the same time against one snapshot of the metal. Their metal is added in order, and a net that meets an earlier one of the group searches again. The result does not depend on the number of searches |
| Length limit | The nets are first routed without regard to their largest length. When no conflict is left, the few nets that are too long negotiate again with the limit, with fresh prices. Then a route beyond the largest length of its net is searched again with every price other than length divided by four, until it is short enough. In the last search only length counts, the estimate is exact and the search area holds every way within the limit. So a net takes no more conflicts than its length requires, and its neighbors move. A net that is too long after the last search gets an access at every place of its pins where one fits. When it is still too long, the request is refused at once, because no other net has an influence on that search |
| Rules | A rule of a net is in the state with the net, because later operations must keep its spacing. A wire in the default width on a layer of the rule has the role `taper`. Each different rule has its own marks of occupancy, made with its width, spacing and shield, so a search for a net with a rule reads exact marks and the others stay as fast as before. Near a pin the search reads the default marks |
| Shields | The metal of a shield is made together with the wires of its net and keeps its room in the negotiation like a wire. It belongs to the supply net in the state, in an entry for the shielded net, so it goes with the wires of that net. It ends where metal of the net itself or fixed metal is too close. Around a turn it is long enough to meet the shield of the next wire, and the pad of a via can stand out from it on the side away from the wire. A wire without a shield costs four times its length, so the net prefers the layers that have one. A shield that covers too little counts as a conflict of its net |
| Proof | `infeasible` needs a search without other nets from every node around one pin to every node around another. No way, or only ways beyond the limit, prove the refusal on the track graph. Everything else is `unresolved` |
| Antenna | A gate with a ratio beyond a limit gets a guard: metal that joins it below the highest layer becomes expensive, so the net changes layers near the gate. When a protection master is given and the ratio remains, a cell at the nearest free sites within ten rows joins the net |
| Via masters | The search assumes the masters that need the least room. After the last conflict each via becomes the first listed master that suits the pin, creates no conflict and worsens no antenna ratio |
| End | No conflict remains, or 40 rounds bring no improvement, or a limit is reached. In the last two cases the request is refused with the unconnected nets, and the layers and tiles in which they break a rule. It is no proof of infeasibility |

Nets are routed in an order that depends on their extent and then on the positions of their pins. Names have no effect on wires. Limits end the work and
never change a result.

The weights and the growth of the prices are constants of the implementation. They were chosen by experiments
on designs of the acceptance set, which GOAL_STATUS.md states with the results.

## Checks

The checker builds a conductor set from the state and the cell abstracts. It joins shapes of
one net on one layer that share an edge or an area into components and derives the maximal
rectangles of each component, also when all shapes belong to cell pins. Width, spacing, area,
holes and enclosure are evaluated on those, so a rule sees the merged metal and not the drawn
pieces. Obstructions keep their drawn shapes, because the standard gives each one its own
spacing width.

A sweep over the component derives the rectangles, area, edges and holes. It visits only the
part of the cross-section that a shape changes. Where metal ends, it visits each run of
adjacent metal once, however many pieces of it end. Its work therefore follows the shapes that
lie next to each other and not the extent of the component. A test compares it with a full grid.

| Subject | Rule |
|---|---|
| Spacing between shapes of cell abstracts only | Not evaluated. The scope of the check says so |
| Corner to corner spacing | Euclidean distance |
| Width | Distance between opposite edges of merged metal. Edges that do not face each other are measured between their corners |
| Same-net gaps | Violation where two edges of the metal face each other or two convex corners are too close. Edges that meet in a concave corner are no gap |
| Shorts | Any touch between two nets, also in one point, or between constructed metal and an obstruction |
| Contact in one point | Two shapes of one net that share only a corner are not connected. Their distance is zero, so spacing is violated |
| Connectivity | Components joined by via cuts and by the shapes of one pin |
| Cuts in cell abstracts | A cut of a pin belongs to its net. A cut of an obstruction belongs to another net than every pin. Constructed cuts keep the distance of the layer, or the one that the obstruction states |
| Manufacturing grid | Constructed objects and the used vias of the technology. Shapes inside cells belong to the library |

### Wells

N well shapes of placed cells that share an edge or an area are one well. The abstracts
mark only a point of the p well, so all p shapes are one substrate, and the scope of the
check says so. A supply pin that has a well shape and metal is a contact. It counts only
when its metal reaches a source of the net. The distance to a contact is the separate
check `tapDistance`.

### Antenna ratios

The rules follow the LEF 5.7 reference, appendix C.

| Subject | Rule |
|---|---|
| Conductor of a layer | Metal of the net on that layer that is joined by the layers built so far. Later vias and layers do not join it |
| Area | Merged metal, cuts, and the inner areas that the pins state. Metal of ports counts |
| Side area | Edge length of the merged metal times `THICKNESS` |
| Gate area | Sum of the gates that reach the conductor at that time, for each oxide |
| Cumulative ratio | Sum over the layers that the gate has seen, for metal and cuts separately. A stated inner ratio already contains the inner area |
| Limit | The plain limit without diffusion. With diffusion, or without a plain limit, the diffusion limit, interpolated and constant beyond its ends |
| Pin of a driver without a diffusion area | Diffusion of zero area, as the standard defines |
| Unknown gate | An input pin with neither a gate nor a diffusion area makes the ratios of its net unknown |

Metal and gates outside the design are unknown to the package. The scope says so.

Spatial queries use a hierarchical grid. Work grows with local density and not with
the square of the object count.

## Limits

One `ExecutionBudget` counts work and observes time, memory and cancellation. Every
loop over design objects reports to it: reading and verifying files, the codecs of
swift-mask-data, compilation, construction, checks, encoding, decoding and storage. A limit
ends the operation with its name, value and the amount used.

| Unit of work | Counted by |
|---|---|
| One visited object, shape pair or elementary step | Constructors, checks, conversions |
| 4096 bytes | File access, digests, compressed stream data |
| 16 characters | Tokenizers of LEF and DEF |
| One token, record or element | Codecs |
| One encoded or decoded point, rectangle or object | JSON |

The JSON library makes one pass over the text itself that cannot be interrupted. The size of
the text is counted before it, and the budget is observed on both sides.

`SIGINT` and `SIGTERM` cancel the running operation. It then ends as `cancelled` when it has
not committed.

## Formal models

| Model | Result |
|---|---|
| `Publication.tla` with two attempts, two requests and two faults | 34,804 distinct states, all properties hold. Four deliberately broken variants are rejected |
| `Contraction.lean` | Proved without `sorry` |

The commands are in [Formal/README.md](Formal/README.md). The models do not cover
the implementation. The fault-injection tests of the publication module connect
them.

## Logic handoff

[PhysicalDesignLogicHandoff](Sources/PhysicalDesignLogicHandoff/DESIGN.md) keeps its
own contract. It receives the signal connections of a state and stores its proofs in the
same content store.
