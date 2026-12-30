# PhysicalDesignEngine Interface Contract

> This document describes the implementation at its current revision. The
> requirements are in [SPEC.md](SPEC.md), which governs wherever they differ.
> [GOAL_STATUS.md](GOAL_STATUS.md) lists the differences.

## Engine Boundary

`PhysicalDesignStageExecuting` refines CircuiteFoundation `Engine` with
`PhysicalDesignRequest` and `PhysicalDesignResult`. Floorplan, placement, CTS,
routing, ECO and DFM protocols refine the same engine contract. Their native
implementations and `PhysicalDesignEngine` use `NativePhysicalDesignExecutor`.
Canonical ownership, invariants and failure behavior are defined in [DESIGN.md](DESIGN.md).

## Request Schema 9

| Field | Meaning |
|---|---|
| `inputs` / `inputBindings` | Content identities and separate artifact availability |
| `design` | Mapped logical design identity and top cell |
| `constraints` / `requestedModeIDs` | Retained SDC and explicit timing modes |
| `pdk` | Checked immutable PDKReference schema 2, exact process manifest identity |
| `initialSnapshot` / `inputLayout` | Initial physical state or retained JSON/DEF |
| `configuration` | Deterministic geometry and repair controls. `ecoBlockage` is the region an `add_blockage` ECO inserts; `repairConstraints.antennaStrategy` selects the antenna repair. Neither has a default |
| `executionIntent` | Geometry smoke, characterized pre-route placement/CTS, or explicitly unsupported native production |
| `placementTimingProfile` | Immutable selected Liberty/LEF/corner cost profile and caller cumulative resource ceilings; [LegalPlacement](Sources/PhysicalDesignCore/LegalPlacement/DESIGN.md) owns scope and failure semantics |
| `clockTimingModel` | Retained PDK/RC/Liberty/corner characterization |
| `productionConfiguration` | Retained configuration data; not a callable external backend selector |

The request decoder accepts current schema 9. Schema 8 is accepted only without
`configuration.ecoBlockage`. Legacy schema 7 is also accepted only when
`configuration.implementationConstraints?.sourceRoutingWidthPolicy` is absent or
nil. Other request schema versions and schema-7 requests with an explicit policy
are rejected. Native execution separately validates the request and its retained
inputs; successful decoding alone does not admit execution. The canonical
request compatibility contract is owned by
[PhysicalDesignCore](Sources/PhysicalDesignCore/DESIGN.md#contracts-and-invariants).
Native results and run manifests are at schema 8; the run-manifest decoder
still accepts only its current schema. `PhysicalDesignArtifactBinding` separates a
logical ID, content reference and availability. Inputs contain the referenced
content identities rather than obsolete path-bearing artifact references.

## Results and Persistence

`PhysicalDesignResult` exposes status, diagnostics, execution provenance,
artifact bindings and a domain payload. It names no follow-up stage; see
[SPEC.md](SPEC.md#tool-and-agent-responsibility). A completed native stage writes
`revision.json`, `revision.def`, `design-diff.json` and `run-manifest.json`.
`PhysicalDesignRunManifest` is schema 8. JSON contains the complete execution
state; DEF carries the supported interchange subset described by the design.
The retained manifest field `technologyLEFs` retains exact input bindings
and availability used by native technology preparation. Current-schema non-technology manifests may omit this field and decode it as an
empty list; technology runs persist it. Legacy envelope schemas are rejected.

Input-role bindings with kind `technology` and format `lef` activate native scalar
technology preparation without adding a schema field. Their source/constraint
contract and unsupported cases are owned by
[TechnologyConstraints](Sources/PhysicalDesignCore/TechnologyConstraints/DESIGN.md).
Prepared snapshots retain technology provenance and require those inputs in later
stages; dropping them does not restore synthetic geometry defaults.

Geometry, timing and production claims are distinct observations. Their authority
boundary is defined in [DESIGN.md](DESIGN.md#contracts-and-invariants).
`PhysicalDesignClockTimingModelReference` identifies its model and source bytes;
`LocalPhysicalDesignClockTimingModelLoader` verifies those bytes before decoding.

## External Compatibility

There is no `OpenROADPhysicalDesignExecutor` in this package. Its old implementation
was removed in commit `a3befb7`. Host-only OpenROAD execution now belongs to
[EDAInteroperability](../EDAInteroperability/DESIGN.md), which produces compatibility
and oracle observations. It does not satisfy the native production implementation gate.

## Developer Entry Points

The [retained fixtures](Fixtures/README.md) execute through `physical-design`.
[CLI process tests](Tests/PhysicalDesignEngineTests/PhysicalDesignCLIProcessTests.swift)
verify exact input bytes, successful immutable output bytes, missing-state rejection,
and unsupported-native-production rejection through the actual executable.
