"""Executes the retained run and one refusal for each reason."""
import hashlib
import json
import pathlib
import shutil
import subprocess
import sys

if len(sys.argv) != 3:
    raise SystemExit("usage: run.py <physical-design command> <new directory>")
command, root = pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2]).resolve()
shutil.copytree(pathlib.Path(__file__).parent / "pair", root)


def reference(path):
    data = (root / path).read_bytes()
    return {"path": path, "sha256": hashlib.sha256(data).hexdigest(), "byteCount": len(data)}


def stored(identity):
    return (root / ".physical-design/objects" / identity[:2] / identity).read_bytes()


def asset(name, path, role="lef", kind="technology"):
    file = reference(f"process/{path}")
    return {"assetID": name, "role": role, "kind": kind, "format": role, "path": path, "required": True,
            "sha256": file["sha256"], "byteCount": file["byteCount"], "cornerIDs": [], "metadata": {}}


(root / "process/manifest.json").write_text(json.dumps({
    "schemaVersion": 1, "processID": "invented", "version": "1", 
    "assets": [asset("technology", "technology.lef"), asset("cells", "cells.lef"), asset("timing", "cells.lib", "liberty", "timing-library")],
    "layers": [], "devices": [], "corners": [], "crossViewMappings": [], "metadata": {}}))

INPUTS = {"schemaVersion": 1, "design": {"netlist": reference("pair.v"), "top": "pair"},
          "process": {"manifest": reference("process/manifest.json"), "technology": "technology", "cells": ["cells"]},
          "limits": {"seconds": 30, "work": 10_000_000, "memoryBytes": 4_000_000_000}}
PUBLISHES = {"reportLimit": 5, "requiredChecks": []}


def run(name, expected, operation, **fields):
    document = INPUTS | {"run": name, "operation": operation} | fields
    file = root / f"{name}.json"
    file.write_text(json.dumps(document))
    process = subprocess.run([command, "--request", file, "--project-root", root], capture_output=True, timeout=60)
    result = json.loads(process.stdout)
    outcome = result.get("refusal", {}).get("reason", result["status"])
    print(f"{name:28} {outcome:22} {result.get('refusal', {}).get('code', result.get('revision', ''))}")
    if outcome != expected:
        raise SystemExit(f"{name}: expected {expected}, received {process.stdout.decode()}")
    return result


FLOORPLAN = {
    "outline": {"die": [0, 0, 6000, 5000], "core": [500, 500, 5500, 4500]},
    "site": "unit", "firstRowOrientation": "N", "portShapes": [], "macros": [], "regions": [], "blockages": [],
    "portEdges": [{"edge": "west", "layer": "m1", "from": 1000, "to": 4000, "width": 100, "depth": 200, "ports": ["in"]},
                  {"edge": "north", "layer": "m2", "from": 1000, "to": 4000, "width": 100, "depth": 200, "ports": ["out"]}],
    "taps": {"master": "TAP", "distance": 1200}, "endCaps": {"left": "CAP", "right": "CAP"}}


def grid(rail_width):
    return {"supplies": [{"name": "VPWR", "use": "power"}, {"name": "VGND", "use": "ground"}],
            "domains": [{"name": "core", "pinNets": {"VP": "VPWR", "VB": "VPWR", "VN": "VGND"},
                         "rails": {"layer": "m1", "width": rail_width},
                         "straps": [{"layer": "m2", "nets": ["VPWR", "VGND"], "width": 200, "spacing": 200, "pitch": 2000, "offset": 300}],
                         "connections": [{"from": "m1", "to": "m2", "rules": ["VR"]}],
                         "sources": [{"net": "VPWR", "layer": "m2"}, {"net": "VGND", "layer": "m2"}]}]}


PLACEMENT = {"density": {"tile": 2000, "maximumPPM": 800_000}, "objective": {"wirelength": 1, "congestion": 1, "timing": 0},
             "congestion": {"tile": 1000, "layers": [{"layer": "m1", "capacityPPM": 500_000}, {"layer": "m2", "capacityPPM": 500_000}]}}

floorplan = run("floorplan", "completed", "floorplan", parameters=FLOORPLAN, **PUBLISHES)["revision"]
revision = run("powerGrid", "completed", "powerGrid", base=floorplan, parameters=grid(200), **PUBLISHES)["revision"]
run("check", "completed", "check", base=revision, reportLimit=5, parameters={"checks": ["shorts", "supplyConnection"]})
output = run("export", "completed", "export", base=revision, parameters={"format": "def"})["output"]["object"]
(root / "pair.def").write_bytes(stored(output))
state = json.loads(stored(json.loads(stored(revision))["state"]))
placed = run("placement", "completed", "placement", base=revision, parameters=PLACEMENT, **PUBLISHES)["revision"]
run("check-placement", "completed", "check", base=placed, reportLimit=5, parameters={"checks": ["cellLegality", "placementDensity", "preservation"]})
ROUTING = {"layers": [{"layer": "m1", "capacityPPM": 800_000}, {"layer": "m2", "capacityPPM": 800_000}], "tile": 2000, "maximumDetour": 3000, "vias": ["V"]}
routed = run("routing", "completed", "routing", base=placed, parameters=ROUTING, **PUBLISHES)["revision"]
run("check-routing", "completed", "check", base=routed, reportLimit=5, parameters={"checks": ["netState", "routingLimits", "preservation"]})
TIMING = {"constraints": reference("pair.sdc"), "corners": [{"name": "typical", "libraries": ["timing"], "resistance": 1000, "capacitance": 200}]}
run("placement-timing", "completed", "placement", base=revision, **PUBLISHES,
    parameters=PLACEMENT | {"objective": {"wirelength": 1, "congestion": 0, "timing": 1}, "timing": TIMING})
run("import", "completed", "import", **PUBLISHES, parameters={
    "source": reference("pair.def"), "core": state["core"], "tapRule": state["tapRule"], "domains": state["domains"]})

run("refused-input", "inputContract", "floorplan", parameters=FLOORPLAN | {"effort": 3}, **PUBLISHES)
(root / "guide.def").write_bytes(stored(output).replace(b"END DESIGN", b"SCANCHAINS 0 ;\nEND SCANCHAINS\nEND DESIGN"))
run("refused-statement", "unsupportedStatement", "import", **PUBLISHES, parameters={
    "source": reference("guide.def"), "core": state["core"], "domains": state["domains"]})
run("refused-operation", "unsupportedOperation", "clockTree", **PUBLISHES)
run("refused-check", "violatedCheck", "powerGrid", base=floorplan, parameters=grid(1100), **PUBLISHES)
run("refused-infeasible", "infeasible", "floorplan", parameters=FLOORPLAN | {"taps": {"master": "TAP", "distance": 40}}, **PUBLISHES)
closed = [{"layer": layer, "capacityPPM": 0} for layer in ("m1", "m2")]
run("refused-unresolved", "unresolved", "routing", base=placed, parameters=ROUTING | {"layers": closed}, **PUBLISHES)
run("refused-limit", "exhaustedLimit", "floorplan", parameters=FLOORPLAN, **PUBLISHES,
    limits={"seconds": 30, "work": 3, "memoryBytes": 4_000_000_000})
