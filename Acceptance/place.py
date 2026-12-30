"""Places power grids of run.py with given weights and measures the slack of the result.

Usage: place.py <command> <directory of run.py> <new directory> <wirelength>,<congestion>,<timing> <platform-design>...

A second request without movable cells measures each placement at two corners: `zero` has no wires,
and `wire` has the values that the flow scripts set for estimated wires. `placed.def` is its export.
"""
import hashlib, json, pathlib, shutil, subprocess, sys, time

command, grids, work = (pathlib.Path(argument).resolve() for argument in sys.argv[1:4])
weights = dict(zip(("wirelength", "congestion", "timing"), map(int, sys.argv[4].split(","))))
# The density of the reference run of each design, in parts per million.
DENSITY = {"sky130hd-gcd": 600000, "sky130hd-aes": 546000, "sky130hd-riscv32i": 610000, "sky130hd-ibex": 680000, "sky130hd-tinyRocket": 386000,
           "sky130hd-jpeg": 619000, "ihp-sg13g2-gcd": 880000, "ihp-sg13g2-aes": 710000, "ihp-sg13g2-riscv32i": 738000, "ihp-sg13g2-ibex": 834000,
           "ihp-sg13g2-tinyRocket": 562000, "ihp-sg13g2-jpeg": 644500}
LAYERS = {"sky130hd": ["met1", "met2", "met3", "met4", "met5"], "ihp-sg13g2": ["Metal2", "Metal3", "Metal4", "Metal5"]}
# Milliohm and attofarad for each micrometer.
WIRE = {"sky130hd": (1206, 172), "ihp-sg13g2": (2073, 173)}

def execute(key):
    platform, root = key.rsplit("-", 1)[0], work / key
    shutil.copytree(grids / key, root)
    grid, export = (json.loads((root / f"{name}.json").read_text()) for name in ("powerGrid", "export"))
    constraints = (root / "design.sdc").read_bytes()
    def corner(name, resistance, capacitance):
        return {"name": name, "libraries": ["timing0", "timing1"], "resistance": resistance, "capacitance": capacitance}
    timing = {"constraints": {"path": "design.sdc", "sha256": hashlib.sha256(constraints).hexdigest(), "byteCount": len(constraints)},
              "corners": [corner("wire", *WIRE[platform])]}
    parameters = {"density": {"tile": 50000, "maximumPPM": DENSITY[key]}, "objective": weights,
                  "congestion": {"tile": 14000, "layers": [{"layer": layer, "capacityPPM": 500000} for layer in LAYERS[platform]]}}
    def run(name, operation, base, parameters):
        document = (grid if operation == "placement" else export) | {"run": name, "operation": operation, "base": base, "parameters": parameters}
        (root / f"{name}.json").write_text(json.dumps(document))
        start = time.time()
        process = subprocess.run([command, "--request", root / f"{name}.json", "--project-root", root], capture_output=True, text=True)
        result = json.loads(process.stdout)
        if result["status"] != "completed": raise SystemExit(f"{key} {name}: {process.stdout}")
        return result, time.time() - start
    placed, seconds = run("placement", "placement", export["base"], parameters | ({"timing": timing} if weights["timing"] else {}))
    timing["corners"].insert(0, corner("zero", 0, 0))
    slack, _ = run("slack", "placement", placed["revision"], parameters | {
        "movable": [], "objective": {"wirelength": 1, "congestion": 0, "timing": 0}, "timing": timing})
    values = {}
    for item in slack["measurements"]:
        name = item["name"] if item["name"].startswith(("half", "overflow", "maximum")) else f"{item['name']}.{item['subject']}"
        values[name] = max(values.get(name, 0), item["value"]) if name == "maximumUse" else values.get(name, 0) + item["value"]
    output = run("def", "export", placed["revision"], {"format": "def"})[0]["output"]["object"]
    shutil.copy(root / ".physical-design/objects" / output[:2] / output, root / "placed.def")
    print(json.dumps({"design": key, "seconds": round(seconds, 1)} | values), flush=True)

for key in sys.argv[5:]: execute(key)
