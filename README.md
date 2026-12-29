# PhysicalDesignEngine

PhysicalDesignEngine defines and executes floorplanning, placement, CTS, routing,
physical ECO, and DFM operations over database-independent physical-design state.

## Responsibility

| PhysicalDesignEngine owns | PhysicalDesignEngine does not own |
|---|---|
| Physical-design IR, transformations, validation, and diagnostics | Canonical DesignDatabase persistence |
| Floorplan, placement, CTS, routing, ECO, antenna, density, and fill semantics | Layout format codecs or signoff DRC/LVS policy |
| Deterministic native subset and typed unsupported production boundary | External OpenROAD process execution, owned by EDAInteroperability |
| Raw execution evidence and review packets | Workspace orchestration or human approval |

The native subset is behaviorally verified but is not a full production closure flow.
Unsupported production capability remains typed and cannot become
`productionQualified` without external evidence.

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
- [Requirements](REQUIREMENTS.md)
- [Current work](REMAINING_TASKS.md)
