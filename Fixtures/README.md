# Retained run

`pair/` contains a netlist of two inverters and an invented process with two metal
layers. The files were written for this package and have its license. They show the
interface and say nothing about a real process.

```bash
swift build --product physical-design
python3 Fixtures/run.py "$(swift build --show-bin-path)/physical-design" <new directory>
```

`run.py` copies `pair/` into the new directory, writes each request document there and
executes it. It prints one line for each run and stops when an outcome differs from
the expected one.

| Runs | Expected outcome |
|---|---|
| `floorplan`, `powerGrid`, `check`, `export`, `import` | `completed` |
| `refused-*` | `blocked`, one run for each refusal reason |

The run ends at DEF. A layout stream needs placed cells, and `placement` has no
conforming implementation yet.
