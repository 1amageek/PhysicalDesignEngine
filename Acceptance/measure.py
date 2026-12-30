"""Measures the wirelength of placed DEF files, independent of PhysicalDesignEngine and the reference tool.

Usage: python3 -I measure.py <directory with the LEF files of the process> <DEF>...

The length of a signal net is the half perimeter of the box around its pins. A pin lies at
the center of the box around its shapes. The result is in database units.
"""
import pathlib, re, sys

TURN = {"N": lambda x, y, w, h: (x, y), "S": lambda x, y, w, h: (w - x, h - y), "FN": lambda x, y, w, h: (w - x, y), "FS": lambda x, y, w, h: (x, h - y),
        "W": lambda x, y, w, h: (h - y, x), "E": lambda x, y, w, h: (y, w - x), "FW": lambda x, y, w, h: (y, x), "FE": lambda x, y, w, h: (h - y, w - x)}

def masters(files):
    result = {}
    for file in files:
        macro = pin = None; layered = False
        for line in file.read_text().splitlines():
            t = line.replace(";", " ").split()
            if not t: continue
            if t[0] == "MACRO": macro = t[1]; result[macro] = [0, 0, {}]
            elif not macro: continue
            elif t[0] == "END" and len(t) > 1 and t[1] == macro and pin is None: macro = None
            elif t[0] == "SIZE" and pin is None: result[macro][0], result[macro][1] = round(float(t[1]) * 1000), round(float(t[3]) * 1000)
            elif t[0] == "PIN": pin = t[1]; result[macro][2][pin] = []
            elif t[0] == "END" and len(t) > 1 and t[1] == pin: pin = None
            elif t[0] == "LAYER": layered = t[1].lower() not in ("nwell", "pwell")
            elif pin and layered and t[0] in ("RECT", "POLYGON"):
                v = [round(float(x) * 1000) for x in t[1:] if re.fullmatch(r"-?[\d.]+", x)]
                result[macro][2][pin] += list(zip(v[::2], v[1::2]))
    for width, height, pins in result.values():
        for name, points in pins.items():
            xs, ys = [p[0] for p in points], [p[1] for p in points]
            pins[name] = ((min(xs) + max(xs)) / 2, (min(ys) + max(ys)) / 2) if points else None
    return result

def wirelength(path, cells):
    text = path.read_text(); section = lambda name: re.search(rf"^\s*{name} \d+ ;(.*?)^\s*END {name}", text, re.M | re.S)[1].split(";")
    where, port = {}, {}
    for s in section("COMPONENTS"):
        t = s.split()
        if not t: continue
        p = re.search(r"\+ (?:PLACED|FIXED) \( (-?\d+) (-?\d+) \) (\w+)", s)
        if p: where[t[1]] = (t[2], int(p[1]), int(p[2]), p[3])
    for s in section("PINS"):
        t = s.split()
        if not t: continue
        p = re.search(r"\+ (?:PLACED|FIXED) \( (-?\d+) (-?\d+) \) (\w+)", s); l = re.findall(r"LAYER \S+(?: \+? ?\w+ \d+)? \( (-?\d+) (-?\d+) \) \( (-?\d+) (-?\d+) \)", s)
        if not p or not l: continue
        points = [TURN[p[3]](x, y, 0, 0) for a in l for x, y in ((int(a[0]), int(a[1])), (int(a[2]), int(a[3])))]
        xs, ys = [q[0] for q in points], [q[1] for q in points]
        port[t[1]] = (int(p[1]) + (min(xs) + max(xs)) / 2, int(p[2]) + (min(ys) + max(ys)) / 2)
    total = missing = 0
    for s in section("NETS"):
        # The reference tool lists the supply pins of some cells here.
        if re.search(r"\+ USE (POWER|GROUND)", s): continue
        points = []
        for a, b in re.findall(r"\( (\S+) (\S+) \)", s.split("+", 1)[0]):
            if a == "PIN": q = port.get(b)
            else:
                master, x, y, o = where.get(a, (None,) * 4); q = None
                if master and cells[master][2][b]:
                    w, h, pins = cells[master]; dx, dy = TURN[o](*pins[b], w, h); q = (x + dx, y + dy)
            if q: points.append(q)
            else: missing += 1
        if len(points) > 1: total += max(p[0] for p in points) - min(p[0] for p in points) + max(p[1] for p in points) - min(p[1] for p in points)
    return total, missing

if __name__ == "__main__":
    cells = masters(sorted(pathlib.Path(sys.argv[1]).glob("*.lef")))
    for name in sys.argv[2:]:
        total, missing = wirelength(pathlib.Path(name), cells)
        print(f"{name} {total:.0f}" + (f" ({missing} pins without a position)" if missing else ""))
