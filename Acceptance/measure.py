"""Measures placed and routed DEF files, independent of PhysicalDesignEngine and the reference tool.

Usage: python3 -I measure.py <directory with the LEF files of the process> <DEF>...

The length of a signal net is the half perimeter of the box around its pins. A pin lies at
the center of the box around its shapes. The result is in database units. For a routed file the length of
the center lines of all signal wires and the number of vias follow. Wires on top of each other count once.
"""
import collections, pathlib, re, sys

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

def routing(path):
    """Returns the wire length of each layer and the number of each via master in the signal nets."""
    text = path.read_text(); body = re.search(r"^\s*NETS \d+ ;(.*?)^\s*END NETS", text, re.M | re.S)[1]
    lengths, vias = collections.Counter(), collections.Counter()
    for net in body.split(";"):
        if "+ ROUTED" not in net or re.search(r"\+ USE (POWER|GROUND)", net): continue
        lines, placed = collections.defaultdict(list), set()
        for part in re.split(r"\bNEW\b", net.split("+ ROUTED", 1)[1].split("+", 1)[0]):
            # A rectangle is a patch and has no center line.
            t = re.sub(r"RECT \([^)]*\)|TAPER\b|STYLE \d+", "", part).replace("(", " ( ").replace(")", " ) ").split()
            layer, at, i = t[0], None, 1
            while i < len(t):
                if t[i] == "(":
                    x, y = t[i + 1], t[i + 2]; new = (at[0] if x == "*" else int(x), at[1] if y == "*" else int(y))
                    if at and at != new:
                        axis = 0 if at[1] == new[1] else 1
                        lines[(layer, axis, at[1 - axis])].append(tuple(sorted((at[axis], new[axis]))))
                    at = new; i = t.index(")", i) + 1
                else:
                    placed.add((t[i], at)); i += 1
        for (layer, _, _), spans in lines.items():
            end = None
            for a, b in sorted(spans):
                start = a if end is None or a > end else end
                if b > start: lengths[layer] += b - start
                end = b if end is None else max(end, b)
        for name, _ in placed: vias[name] += 1
    return lengths, vias

if __name__ == "__main__":
    cells = masters(sorted(pathlib.Path(sys.argv[1]).glob("*.lef")))
    for name in sys.argv[2:]:
        total, missing = wirelength(pathlib.Path(name), cells)
        print(f"{name} {total:.0f}" + (f" ({missing} pins without a position)" if missing else ""))
        lengths, vias = routing(pathlib.Path(name))
        if vias: print(f"  wires {sum(lengths.values())} {dict(sorted(lengths.items()))}\n  vias {sum(vias.values())} {dict(sorted(vias.items()))}")
