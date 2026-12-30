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
same request can be repeated.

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

| Part | Content |
|---|---|
| Frame | Die, core, rows, tracks, global routing cells, placement regions, blockages, tap rule |
| Instances | Master, pose, fixed state, and origin: `mapped`, `buffer` or `physicalOnly` |
| Ports | Direction, signal net and shapes |
| Signal nets | Terminals, parent net for a buffer output, state, guides, wires, metal patches beside wires, vias |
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

A statement that the LEF codec does not know refuses the source.

Each statement has a scope: the library, one layer, one via or one master. An unsupported
statement refuses an operation when the state uses an object in its scope. The engine
tests this before a revision is published and at the start of `check`.

## Netlist and DEF

The netlist reader accepts flat structural Verilog: port and wire declarations with
ranges, and instances with named connections to nets, part selects, whole vectors and
concatenations. It names bits `name[index]`. The bit order of a vector pin comes only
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

## Checks

The checker builds a conductor set from the state and the cell abstracts. It joins
touching shapes of one net on one layer into components and derives the maximal
rectangles of each component. Width, spacing, area, holes and enclosure are
evaluated on those, so a rule sees the merged metal and not the drawn pieces.

| Subject | Rule |
|---|---|
| Spacing between shapes of cell abstracts only | Not evaluated. The scope of the check says so |
| Corner to corner spacing | Euclidean distance |
| Width | Distance between opposite edges of merged metal. Edges that do not face each other are measured between their corners |
| Same-net gaps | Violation unless metal of that net fills the gap |
| Shorts | Any touch between two nets, or between constructed metal and an obstruction |
| Connectivity | Components joined by via cuts and by the shapes of one pin |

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
loop over design objects reports to it. A limit ends the operation with its name,
value and the amount used.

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
