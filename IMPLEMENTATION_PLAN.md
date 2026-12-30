# PhysicalDesignEngine Implementation Plan

[SPEC.md](SPEC.md) owns the requirements and [GOAL_STATUS.md](GOAL_STATUS.md) the
current state. This file owns only the order of the work.

```mermaid
flowchart LR
  W1["W1 Design and formal models"] --> W2["W2 Contract and checker"]
  W2 --> W3["W3 Floorplan, power, import, export"]
  W3 --> W4["W4 Placement"]
  W4 --> W5["W5 Clock tree"]
  W4 --> W6["W6 Routing"]
  W5 --> W7["W7 ECO, repair, fill, vias"]
  W6 --> W7
  W7 --> W8["W8 Full acceptance"]
```

| Step | Result | Requirements | Entry condition |
|---|---|---|---|
| W1 | Module design for checker, publication, operations and geometry index. TLA+ and Lean models. Acceptance profile | Formal contracts | SPEC accepted by the owner |
| W2 | Per-operation requests, verified inputs, design join, rule classification, independent checker with the defect set, atomic publication, `check`. Every removed surface is deleted here | PD-01 to 12, 31, 40 to 47, 50 to 53 | W1 models hold |
| W3 | Legal floorplan with tap cells, connected power grid, lossless import and layout stream export | PD-20, 21, 32, 33 | W2 rejects the whole defect set |
| W4 | Global placement, legalization, detailed improvement, congestion and timing objectives | PD-22 | Approved profile |
| W5 | Balanced trees at every corner, measurement of existing trees | PD-23 | W4 |
| W6 | Separate global and detailed routing with rerouting | PD-24, 25 | W4 |
| W7 | Atomic edit lists, repairs, window-based fill, redundant vias | PD-26 to 30 | W5 and W6 |
| W8 | Every acceptance criterion on the complete design set, reproducible distribution | All, including PD-60 and 61 | W3 to W7 |

After W2 an operation that has no conforming implementation is refused with an
unsupported-operation reason. It is not kept on the old path.

## Affected consumers

The contract change in W2 needs matching changes before these packages adopt it.
Their pinned revisions keep working until then.

| Consumer | Dependency on a removed surface |
|---|---|
| Xcircuite physical stage executor and signoff evidence assembler | Execution intent, aggregate geometry claim, stage-completion evidence, stage and engine identifiers |
| Xcircuite package catalog | Stage wrapper module names |
| PhysicalDesignDatabaseIntegration, ElectricalSignoffEngine, ReleaseEngine | Revision encoding |
| ReleaseEngine | Can receive its OASIS or GDSII source from PD-33 |

External OpenROAD execution belongs to EDAInteroperability and supplies the
reference results for acceptance. The [system production plan](../PRODUCTION_READY_IMPLEMENTATION_PLAN.md)
owns cross-package order and the platform gate.
