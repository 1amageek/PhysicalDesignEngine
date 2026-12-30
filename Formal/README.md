# Formal Models

| File | Contract | Command |
|---|---|---|
| `Publication.tla` | SPEC PD-41, PD-42 | `java -cp tla2tools.jar tlc2.TLC Publication.tla` |
| `Contraction.lean` | SPEC PD-10 | `lean Contraction.lean` |

Checked with TLC 2.19 and Lean 4.37.0-rc2.

The publication model was also run with four defects: a reply taken from the
attempt instead of the slot, a commit before the bytes are durable, a slot that can
be overwritten, and a reply before the slot is durable. TLC rejected each one.
