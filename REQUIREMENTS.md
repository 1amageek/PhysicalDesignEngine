# PhysicalDesignEngine Requirements

## Goal

Transform a mapped design into a traceable physical implementation and close repairable physical constraints.

## Required functions

| Function | Required behavior | Priority |
|---|---|---:|
| Floorplan and IO planning | Create die/core geometry, hierarchy placement, pins, pads and blockages. | P0 |
| Power planning | Create rails, straps, rings, vias and domain-aware power connectivity. | P0 |
| Placement | Perform global and detailed legal placement with timing and congestion objectives. | P0 |
| Clock-tree synthesis | Construct physical clock trees with skew, latency, transition and routing constraints. | P0 |
| Routing | Perform global and detailed routing with layer, via and antenna awareness. | P0 |
| Physical ECO | Apply the ECO action, target and constraints that the request states. | P0 |
| Antenna repair | Apply the requested reroute, jumper or protection-device strategy without owning the DRC verdict. | P1 |
| Physical DFM | Insert window-aware fill, redundant vias and hotspot repairs. | P1 |
| Immutable revisions | Emit layout revisions, DEF/GDS/OASIS artifacts and machine-readable design diffs. | P0 |

## Required outcomes

- Every mutation produces a new physical-design digest.
- DRC, LVS, PEX and Timing remain independent verification or analysis oracles.
- A host flow can iterate repairs and resume after human approval.

## Common platform requirements

- Public execution surfaces are protocol-first, Sendable and dependency-injected.
- Requests and payloads are Codable, Hashable and schema-versioned.
- Inputs and outputs use immutable ArtifactReference artifacts.
- Diagnostics contain a stable code, severity, affected entity and observed facts; [SPEC.md](SPEC.md#tool-and-agent-responsibility) limits suggested actions to input corrections.
- Unsupported semantics and missing prerequisites produce blocked results.
- Native stages use the common physical request and payload schemas; external compatibility and oracle execution belongs to EDAInteroperability.
- Execution capability, corpus validation, oracle correlation, process qualification and release approval remain distinct.
- Xcircuite owns concrete artifact persistence and composition; DesignFlowKernel owns flow construction, qualification gates, approval and resume.
- The package never imports Xcircuite or circuit-studio.

## Required developer surfaces

- Typed API
- Deterministic JSON CLI
- Positive and negative fixtures
- Contract and parser round-trip tests
- Reference corpus
- Capability and limitation report
- protocol/API regression tests
