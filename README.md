# PhysicalDesignEngine

PhysicalDesignEngine constructs the physical implementation of a mapped gate-level
design. The caller supplies every design decision. The package computes, checks the
stored result with a module that does not share code with the constructors, and
publishes an immutable revision or states why there is none.

## State

| Operation | State |
|---|---|
| `floorplan`, `powerGrid`, `check`, `import`, `export` | Implemented |
| `placement` | Partial: standard cells for wirelength, congestion and setup timing. Movable macros are refused |
| `routing` | Partial: signal nets with optional nondefault rules and shields. Dense designs can end as `unresolved`, and the result is not compared with the reference tool yet |
| `clockTree`, `fill`, `eco` | Refused with `unsupportedOperation` |

The package cannot complete a design yet. [GOAL_STATUS.md](GOAL_STATUS.md) lists each
requirement.

## Products

| Product | Role |
|---|---|
| `PhysicalDesignEngine` | Typed operations and their result |
| `physical-design`, `PhysicalDesignCLISupport` | The same operations as a command |
| `PhysicalDesignLogicHandoff` | Functional, timing and extraction binding of an exact candidate |

## Start

```bash
swift build --product physical-design
python3 Fixtures/run.py "$(swift build --show-bin-path)/physical-design" <new directory>
```

## Documents

| Document | Content |
|---|---|
| [SPEC.md](SPEC.md) | Requirements |
| [DESIGN.md](DESIGN.md) | How the package meets them |
| [INTERFACES.md](INTERFACES.md) | Every operation, field, check and status |
| [GOAL_STATUS.md](GOAL_STATUS.md) | State of each requirement |
| [IMPLEMENTATION_PLAN.md](IMPLEMENTATION_PLAN.md) | Order of the work |
| [ACCEPTANCE_PROFILE.md](ACCEPTANCE_PROFILE.md) | Draft of the designs and limits for acceptance |
