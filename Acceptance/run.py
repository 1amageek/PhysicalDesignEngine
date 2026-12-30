"""Runs floorplan, powerGrid and DEF export for designs of the acceptance profile.

Usage: run.py <command> <sources> <netlists> <new directory> <platform-design>...

`sources` holds the files that sources.sha256 lists. `netlists` holds one directory for
each design, written by synthesize.sh.
"""
import hashlib, json, pathlib, re, shutil, subprocess, sys, time

command, sources, netlists, work = (pathlib.Path(argument).resolve() for argument in sys.argv[1:5])
for line in (pathlib.Path(__file__).parent / "sources.sha256").read_text().splitlines():
    digest, name = line.split()
    if hashlib.sha256((sources / name).read_bytes()).hexdigest() != digest: sys.exit(f"{name} is not the file of the profile")

P = {
 "sky130hd": dict(tech="sky130_fd_sc_hd.tlef", cells=["sky130_fd_sc_hd_merged.lef", "sky130_sram_1kbyte_1rw1r_32x256_8.lef"], site="unithd", grid=(460, 2720),
   margins=[2300, 2720, 2300, 2720], h=("met3", 300, 800), v=("met2", 140, 800), taps={"master": "sky130_fd_sc_hd__tapvpwrvgnd_1", "distance": 14000},
   pins={"VPWR": "VDD", "VPB": "VDD", "VGND": "VSS", "VNB": "VSS", "vccd1": "VDD", "vssd1": "VSS"}, rail=("met1", 480),
   straps=[("met4", 1600, 27140, 13570), ("met5", 1600, 27200, 13600)],
   conn=[("met1", "met4", ["M1M2_PR", "M2M3_PR", "M3M4_PR"]), ("met4", "met5", ["M4M5_PR"])], source="met5"),
 "ihp-sg13g2": dict(tech="sg13g2_tech.lef", cells=["sg13g2_stdcell.lef", "RM_IHPSG13_1P_64x64_c2_bm_bist.lef"], site="CoreSite", grid=(480, 3780),
   margins=[17760, 18900, 17760, 18900], h=("Metal3", 200, 800), v=("Metal2", 200, 800), taps=None,
   pins={"VDD": "VDD", "VSS": "VSS", "VDD!": "VDD", "VDDARRAY!": "VDD", "VSS!": "VSS"}, rail=("Metal1", 440),
   straps=[("TopMetal1", 2200, 75600, 13600), ("TopMetal2", 2200, 75600, 13600)],
   conn=[("Metal4", "TopMetal1", ["via4Array", "viaTop1Array"]), ("Metal1", "TopMetal1", ["via1Array", "via2Array", "via3Array", "via4Array", "viaTop1Array"]), ("TopMetal1", "TopMetal2", ["viaTop2Array"])], source="TopMetal2")}
LAYOUTS = {"ihp-sg13g2": ["sg13g2_stdcell.gds", "RM_IHPSG13_1P_64x64_c2_bm_bist.gds"], "sky130hd": ["sky130_fd_sc_hd.gds", "sky130_sram_1kbyte_1rw1r_32x256_8.gds"]}
LIBRARIES = {"ihp-sg13g2": ["sg13g2_stdcell_typ_1p20V_25C.lib", "RM_IHPSG13_1P_64x64_c2_bm_bist_typ_1p20V_25C.lib"],
             "sky130hd": ["sky130_fd_sc_hd__tt_025C_1v80.lib", "sky130_sram_1kbyte_1rw1r_32x256_8_TT_1p8V_25C.lib"]}
UTIL = {"sky130hd": dict(gcd=38, aes=35, riscv32i=45, ibex=50, jpeg=50, tinyRocket=45), "ihp-sg13g2": dict(gcd=20, aes=60, riscv32i=60, ibex=70, jpeg=50, tinyRocket=45)}

def ref(root, path):
    d = (root / path).read_bytes()
    return {"path": path, "sha256": hashlib.sha256(d).hexdigest(), "byteCount": len(d)}

def execute(key):
    platform, design = key.rsplit("-", 1); p = P[platform]; root = work / key
    (root / "process").mkdir(parents=True)
    text = (netlists / key / "mapped.v").read_text()
    (root / "design.v").write_text(text)
    top = re.search(r"^module\s+(\S+)", text, re.M)[1]
    names = {}
    for i, f in enumerate([p["tech"]] + p["cells"]):
        n = "technology" if i == 0 else f"cells{i}"
        shutil.copy(sources / f, root / "process" / f"{n}.lef"); names[n] = f"{n}.lef"
    assets = []
    for n, f in names.items():
        r = ref(root, f"process/{f}")
        assets.append({"assetID": n, "role": "lef", "kind": "technology", "format": "lef", "path": f, "required": True, "sha256": r["sha256"], "byteCount": r["byteCount"], "cornerIDs": [], "metadata": {}})
    # Cell layouts are assets only for the export of a stream.
    for i, f in enumerate(LAYOUTS[platform]):
        shutil.copy(sources / f, root / "process" / f"layout{i}.gds"); r = ref(root, f"process/layout{i}.gds")
        assets.append({"assetID": f"layout{i}", "role": "gdsii", "kind": "layout", "format": "gdsii", "path": f"layout{i}.gds", "required": True, "sha256": r["sha256"], "byteCount": r["byteCount"], "cornerIDs": [], "metadata": {}})
    for i, f in enumerate(LIBRARIES[platform]):
        shutil.copy(sources / f, root / "process" / f"timing{i}.lib"); r = ref(root, f"process/timing{i}.lib")
        assets.append({"assetID": f"timing{i}", "role": "liberty", "kind": "timing-library", "format": "liberty", "path": f"timing{i}.lib", "required": True, "sha256": r["sha256"], "byteCount": r["byteCount"], "cornerIDs": [], "metadata": {}})
    shutil.copy(netlists / key / "mapped.sdc", root / "design.sdc")
    (root / "process/manifest.json").write_text(json.dumps({"schemaVersion": 1, "processID": platform, "version": "1", "assets": assets, "layers": [], "devices": [], "corners": [], "crossViewMappings": [], "metadata": {}}))
    ports = []
    body = text.split("endmodule")[0]
    for m in re.finditer(r"^\s*(input|output|inout)\s*(\[(\d+):(\d+)\])?\s*([^;]+);", body, re.M):
        for n in m[5].split(","):
            n = n.strip()
            ports += [f"{n}[{b}]" for b in range(int(m[3]), int(m[4]) - 1, -1)] if m[2] else [n.lstrip("\\")]
    base = {"schemaVersion": 1, "design": {"netlist": ref(root, "design.v"), "top": top}, "process": {"manifest": ref(root, "process/manifest.json"), "technology": "technology", "cells": [n for n in names if n != "technology"]},
            "limits": {"seconds": 3600, "work": 10**11, "memoryBytes": 24 * 10**9}}
    pub = {"reportLimit": 5, "requiredChecks": []}
    def run(name, op, **f):
        file = root / f"{name}.json"; file.write_text(json.dumps(base | {"run": name, "operation": op} | f))
        t = time.time()
        r = subprocess.run(["/usr/bin/time", "-l", command, "--request", file, "--project-root", root], capture_output=True, text=True)
        mem = int(re.search(r"(\d+)\s+peak memory footprint", r.stderr)[1]) / 1e6
        o = json.loads(r.stdout)
        note = "" if o["status"] == "completed" else json.dumps(o.get("refusal") or o.get("failure"))
        print(f"{key:24}{name:11}{o['status']:10}{time.time()-t:7.1f} s {mem:8.0f} MB {note}", flush=True)
        return o
    n = len(ports); q = [ports[i * n // 4:(i + 1) * n // 4] for i in range(4)]
    # A probe of the outline comes from the mapped area; port ranges have to lie inside the die.
    area = 0; sizes = {}
    for f in p["cells"]:
        for m in re.finditer(r"^\s*MACRO\s+(\S+)(.*?)^\s*END\s+\1", (sources / f).read_text(), re.M | re.S):
            s = re.search(r"SIZE\s+([\d.]+)\s+BY\s+([\d.]+)", m[2]); sizes[m[1]] = float(s[1]) * float(s[2])
    for m in re.finditer(r"^\s*([A-Za-z]\w*)\s+(\\\S+ |\w+)\s*\(", body, re.M):
        area += sizes.get(m[1], 0)
    side = (area / UTIL[platform][design] * 100) ** 0.5 * 1000 * 0.97
    edges = [{"edge": e, "layer": l[0], "from": 10000, "to": int(side), "width": l[1], "depth": l[2], "ports": x} for e, l, x in zip(["west", "north", "east", "south"], [p["h"], p["v"]] * 2, q) if x]
    poses, cx, cy, shelf = [], 0, 0, 0
    for m in re.finditer(r"^\s*(sky130_sram_\w+|RM_IHP\w+)\s+\\?(\S+)\s", body, re.M):
        s = re.search(r"MACRO " + m[1] + r"\b.*?SIZE\s+([\d.]+)\s+BY\s+([\d.]+)", (sources / p["cells"][1]).read_text(), re.S)
        w, h = round(float(s[1]) * 1000), round(float(s[2]) * 1000); gx, gy = p["grid"]
        if cx + w > side - 60000: cx, cy, shelf = 0, cy + shelf, 0
        X, Y = p["margins"][0] + cx // gx * gx, p["margins"][1] + (cy + 40000) // gy * gy
        poses.append({"instance": m[2], "at": [X, Y], "orientation": "N", "halo": 5000}); cx += w + 40000; shelf = max(shelf, h + 40000)
    fp = {"outline": {"utilizationPPM": UTIL[platform][design] * 10000, "heightPerWidthPPM": 10**6, "margins": p["margins"]}, "site": p["site"], "firstRowOrientation": "N",
          "portShapes": [], "macros": poses, "regions": [], "blockages": [], "portEdges": edges}
    if p["taps"]: fp["taps"] = p["taps"]
    o = run("floorplan", "floorplan", parameters=fp, **pub)
    if not o.get("revision"): return
    grid = {"supplies": [{"name": "VDD", "use": "power"}, {"name": "VSS", "use": "ground"}], "domains": [{"name": "CORE", "pinNets": p["pins"], "rails": {"layer": p["rail"][0], "width": p["rail"][1]},
        "straps": [{"layer": l, "nets": ["VDD", "VSS"], "width": w, "spacing": pi // 2 - w, "pitch": pi, "offset": of} for l, w, pi, of in p["straps"]],
        "connections": [{"from": a, "to": b, "rules": r} for a, b, r in p["conn"]], "sources": [{"net": x, "layer": p["source"]} for x in ("VDD", "VSS")]} | ({"macroHalo": 2000} if poses else {})]}
    o = run("powerGrid", "powerGrid", base=o["revision"], parameters=grid, **pub)
    if not o.get("revision"): return
    bad = [(c["name"], c["outcome"]) for c in o["checks"] if c["outcome"] not in ("satisfied", "notApplicable")]
    print(f"{key:24}checks     {len(o['checks'])} outcomes, other than satisfied: {bad}", flush=True)
    o = run("export", "export", base=o["revision"], parameters={"format": "def"})
    i = o["output"]["object"]; shutil.copy(root / ".physical-design/objects" / i[:2] / i, root / "grid.def")
for key in sys.argv[5:]: execute(key)
