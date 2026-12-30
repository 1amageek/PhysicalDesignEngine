"""Writes a DEF file with the cell places of a reference placement and everything else of the unplaced file.

Usage: python3 -I adopt.py <grid.def> <placed.def> <output.def>

The reference tool lists supply pins among the signal nets, which `import` refuses. Both files must
have the same cells with the same masters.
"""
import re, sys

SECTION = re.compile(r"^\s*COMPONENTS \d+ ;\n(.*?)^\s*END COMPONENTS", re.M | re.S)
PLACE = re.compile(r"\+ (PLACED|FIXED) (\( -?\d+ -?\d+ \) \w+)")

def components(text):
    result = {}
    for statement in SECTION.search(text)[1].split(";"):
        fields = statement.split()
        if fields: result[fields[1]] = (fields[2], PLACE.search(statement))
    return result

grid, placed = open(sys.argv[1]).read(), open(sys.argv[2]).read()
old, new = components(grid), components(placed)
assert {k: v[0] for k, v in old.items()} == {k: v[0] for k, v in new.items()}, "The cells differ."
for name, (_, place) in old.items():
    if place and place[1] == "FIXED": assert new[name][1][2] == place[2], f"{name} was fixed."
# The attributes other than the place stay with the statements of the first file.
statements = {s.split()[1]: s for s in SECTION.search(grid)[1].split(";") if s.split()}
body = "".join((s if PLACE.search(s) else re.sub(r"\+ UNPLACED", "", s).rstrip() + " + PLACED " + new[n][1][2]) + " ;" for n, s in statements.items())
start, end = SECTION.search(grid).span(1)
open(sys.argv[3], "w").write(grid[:start] + body + "\n" + grid[end:])
