"""Writes a synthesized netlist as SPICE with supplies, for the comparison with an extracted layout.

Usage: spice.py <mapped.v> <SPICE of the cells> <output> [swap]

`swap` exchanges one input of the first two NAND gates, which a comparison must find.
"""
import re, sys

SUPPLIES = {"VPWR": "VDD", "VPB": "VDD", "VGND": "VSS", "VNB": "VSS", "VDD": "VDD", "VSS": "VSS"}
library = open(sys.argv[2]).read()
order = {}
for line in re.sub(r"\n\+", " ", library).splitlines():
    words = line.split()
    if words and words[0].lower() == ".subckt": order[words[1]] = [w for w in words[2:] if "=" not in w]

text = re.sub(r"\(\*.*?\*\)|//[^\n]*", "", open(sys.argv[1]).read(), flags=re.S)
if re.search(r"^\s*assign\b", text, re.M): sys.exit("Assignments are not supported")
top = re.search(r"^module\s+(\S+)", text, re.M)[1]
ports = []
for _, high, low, names in re.findall(r"\b(input|output|inout)\s+(?:\[(\d+):(\d+)\])?\s*([^;]+);", text):
    for name in names.split(","):
        ports += [f"{name.strip()}[{i}]" for i in range(int(low), int(high) + 1)] if high else [name.strip()]

instances = []
for cell, name, pins in re.findall(r"^\s*((?:sky130|sg13g2)_\w+)\s+(\\\S+\s|\w+)\s*\((.*?)\)\s*;", text, re.S | re.M):
    nets = {pin: net.strip().lstrip("\\").strip() for pin, net in re.findall(r"\.(\w+)\s*\(([^()]*)\)", pins)}
    if not set(nets) <= set(order[cell]): sys.exit(f"{name} has unknown pins")
    if any("'" in n or "{" in n for n in nets.values()): sys.exit(f"{name} has a constant or a concatenation")
    instances.append([name.strip().lstrip("\\"), [SUPPLIES.get(p) or nets.get(p) or f"open_{len(instances)}_{p}" for p in order[cell]], cell])
if len(instances) != len(re.findall(r"^\s*(?:sky130|sg13g2)_\w+\s", text, re.M)): sys.exit("Not every instance was read")

if sys.argv[4:] == ["swap"]:
    a, b = [i for i in instances if re.search(r"_nand2_\d+$", i[2])][:2]
    i, j = order[a[2]].index("A"), order[b[2]].index("A")
    if a[1][i] == b[1][j]: sys.exit("The gates share the net")
    a[1][i], b[1][j] = b[1][j], a[1][i]
with open(sys.argv[3], "w") as output:
    output.write(library + f"\n.subckt {top} VDD VSS {' '.join(ports)}\n")
    for name, nets, cell in instances: output.write(f"X{name} {' '.join(nets)} {cell}\n")
    output.write(".ends\n")
print(len(instances), "instances", len(ports), "ports")
