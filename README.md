# PhysicalDesignEngine

PhysicalDesignEngine defines and executes floorplanning, placement, CTS, routing,
physical ECO, and DFM operations over database-independent physical-design state.

## Responsibility

| PhysicalDesignEngine owns | PhysicalDesignEngine does not own |
|---|---|
| Physical-design IR, transformations, validation, and diagnostics | Canonical DesignDatabase persistence |
| Floorplan, placement, CTS, routing, ECO, antenna, density, and fill semantics | Layout format codecs or signoff DRC/LVS policy |
| Native construction and its checks | External OpenROAD process execution, owned by EDAInteroperability |
| Raw execution evidence and review packets | Workspace orchestration or human approval |

The current implementation does not meet the [specification](SPEC.md). A completed
result does not show that a design is free of shorts or rule violations. See the
[status](GOAL_STATUS.md) before using a result.

## Public products

| Product group | Role |
|---|---|
| `PhysicalDesignCore` | Portable physical state and contracts |
| Floorplan/placement/CTS/routing products | Domain transformations |
| `PhysicalECO`, `PhysicalDFM` | ECO and manufacturability operations |
| `PhysicalDesignLogicHandoff` | Logic, timing, and extraction handoff for exact candidates |
| `PhysicalDesignEngine` | High-level composition |
| `PhysicalDesignCLISupport`, `physical-design` | CLI surfaces |

## Start here

```bash
swift build
swift run physical-design --help
```

## Documentation

- [Detailed physical-design reference](docs/reference.md)
- [Design](DESIGN.md)
- [Specification](SPEC.md)
- [Status against the specification](GOAL_STATUS.md)
- [Implementation plan](IMPLEMENTATION_PLAN.md)
