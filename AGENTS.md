# PhysicalDesignEngine Implementation Instructions

## Goal

Implement the operations of SPEC.md.

## Required boundaries

- Keep public interfaces protocol-first.
- Use one primary type per Swift file.
- Keep code, comments and documentation comments in English.
- Use typed errors and never use `try?`.
- Do not add `@unchecked Sendable`, `DispatchQueue` or `EventLoopFuture`.
- Use actor only for ordered or suspending state; use Mutex for short in-memory critical sections.
- Do not import Xcircuite or circuit-studio.
- Keep PhysicalDesignChecks independent of every constructor.
- Publish only through PhysicalDesignPublication.
- Treat unavailable semantics as blocked, not passed.
- Do not invoke external placers or routers; EDAInteroperability owns them.
- Keep tool qualification and production eligibility in ToolQualification and host flow policy.
- Keep geometry DBU values separate from characterized timing PS values.

## Before implementation

Read SPEC.md first, then GOAL_STATUS.md, IMPLEMENTATION_PLAN.md, DESIGN.md and INTERFACES.md completely. SPEC.md governs when they differ.

## Definition of done

Build, timeout-bounded tests, fixtures, structured diagnostics, CLI reproducibility, immutable artifact verification, and honest qualification scope are all required.
