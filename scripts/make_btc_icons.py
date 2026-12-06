#!/usr/bin/env python3
"""The BITCOIN mode's own symbols (5 Dec 2026), as asset-catalog SVGs.

Each symbol is drawn as strokes (the way the mock-up drew them) and written
out as one filled outline, the same form as the mode icons, so the asset
compiler has nothing to interpret and the app tints it as a template.

The key (alone, and inside the shield), the shield and the history clock are
from Lucide (https://lucide.dev, ISC licence, App/lucide-LICENSE.txt):
key-round, shield, rotate-ccw-clock.

Run:  pip install shapely svgelements numpy;  python3 scripts/make_btc_icons.py
"""
import json, os, re
import numpy as np
from shapely.geometry import LineString, Point, Polygon
from shapely.ops import unary_union
from svgelements import Path, Circle, Ellipse

KEY = "M2.586 17.414A2 2 0 0 0 2 18.828V21a1 1 0 0 0 1 1h3a1 1 0 0 0 1-1v-1a1 1 0 0 1 1-1h1a1 1 0 0 0 1-1v-1a1 1 0 0 1 1-1h.172a2 2 0 0 0 1.414-.586l.814-.814a6.5 6.5 0 1 0-4-4z"
SHIELD = "M20 13c0 5-3.5 7.5-7.66 8.95a1 1 0 0 1-.67-.01C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.24-2.72a1.17 1.17 0 0 1 1.52 0C14.51 3.81 17 5 19 5a1 1 0 0 1 1 1z"

def transform(spec):
    """An SVG transform list ("translate(a b) rotate(d) scale(s)") as a function on points."""
    m = np.identity(3)
    for op, args in re.findall(r"(\w+)\(([^)]*)\)", spec or ""):
        a = [float(x) for x in args.replace(",", " ").split()]
        if op == "translate": k = np.array([[1, 0, a[0]], [0, 1, a[1] if len(a) > 1 else 0], [0, 0, 1]])
        elif op == "scale": k = np.diag([a[0], a[-1], 1])
        elif op == "rotate":
            c, s = np.cos(np.radians(a[0])), np.sin(np.radians(a[0]))
            k = np.array([[c, -s, 0], [s, c, 0], [0, 0, 1]])
        else: raise ValueError(op)
        m = m @ k
    return lambda x, y: tuple((m @ np.array([x, y, 1]))[:2])

def lines(path, matrix=None):
    """A path's subpaths as point lists (curves and arcs sampled), after the transform."""
    p = Path(path)
    tf = transform(matrix)
    out = []
    for sub in p.as_subpaths():
        sp = Path(sub)
        n = max(2, int(sp.length() * 12))
        out.append([tf(q.x, q.y) for q in (sp.point(t) for t in np.linspace(0, 1, n + 1))])
    return out

def stroke(path, width, matrix=None):
    return unary_union([LineString(pts).buffer(width / 2, cap_style="round", join_style="round", resolution=12) for pts in lines(path, matrix)])

def ring(cx, cy, r, width, matrix=None):
    return stroke(Circle(cx, cy, r), width, matrix)

def dot(cx, cy, r, matrix=None):
    pts = lines(Circle(cx, cy, r), matrix)[0]
    return Polygon(pts)

def stick_key(matrix, L, f):
    """A plain key hanging from (0,0): round head, shaft, two teeth."""
    return [ring(0, 2.8, 2.8, 2, matrix), stroke(f"M0 5.6v{L}M0 {L+1}h{2.5*f}M0 {L+4.2}h{2.5*f}", 2, matrix)]

def bitcoin(cx, cy, height):
    """The Bitcoin symbol itself (the app's own copy, App/Assets.xcassets/ModeBitcoin, from the KEY's brand
    files), centred at (cx, cy) and `height` tall. Its subpaths are combined even-odd, as the file says."""
    here = os.path.dirname(os.path.abspath(__file__))
    svg = open(os.path.join(here, "..", "App", "Assets.xcassets", "ModeBitcoin.imageset", "mode-bitcoin.svg")).read()
    box = [float(x) for x in re.search(r'viewBox="([^"]+)"', svg).group(1).split()]
    k = height / box[3]
    place = "translate(%s %s) scale(%s) translate(%s %s)" % (cx, cy, k, -box[2] / 2, -box[3] / 2)
    tf = transform(place)
    shape = None
    for sub in Path(re.search(r' d="([^"]+)"', svg).group(1)).as_subpaths():
        sp = Path(sub)
        n = max(8, int(sp.length() * k * 14))
        ring = Polygon([tf(q.x, q.y) for q in (sp.point(u) for u in np.linspace(0, 1, n + 1))]).buffer(0)
        shape = ring if shape is None else shape.symmetric_difference(ring)
    return shape


def vault(orbits=((90, 200), (30, 15), (-30, 165)), rx=14.6, ry=5.6, line=1.55, scale=0.74):
    """A B in a shield, an atom's orbits around it (viewBox 32). Each orbit: its turn, and where its electron sits."""
    place = "translate(16 16.4) scale(%s) translate(-12 -12)" % scale
    outline = Polygon(lines(SHIELD, place)[0])
    shield = stroke(SHIELD, 1.9 * scale / 0.74, place)
    b = [bitcoin(16, 16.3, 9.4 * scale / 0.74)]
    clear = outline.buffer(1.5)                      # the orbits stop short of the shield, so they read as behind it
    parts = [shield] + b
    for turn, at in orbits:
        spin = "translate(16 16) rotate(%d) translate(-16 -16)" % turn
        parts.append(stroke(Ellipse(16, 16, rx, ry), line, spin).difference(clear))
        ex, ey = 16 + rx * np.cos(np.radians(at)), 16 + ry * np.sin(np.radians(at))
        parts.append(dot(ex, ey, 1.55, spin))
    return parts


def icons():
    w = 1.8
    yield "BtcKey", 24, [stroke(KEY, w), ring(16.5, 7.5, 1.9, w)]
    big = "translate(12 12) scale(1.08) translate(-12 -12)"
    small = "translate(12 11.8) scale(.58) translate(-12 -12)"
    yield "BtcKeyShield", 24, [stroke(SHIELD, 1.5 * 1.08, big), stroke(KEY, 1.9 * .58, small), dot(16.5, 7.5, 1.4, small)]
    yield "BtcKeyRing", 32, ([ring(16, 6, 4.6, 1.4)]
        + stick_key("translate(11.9 8.2) rotate(36)", 12.5, 1)
        + stick_key("translate(20.1 8.2) rotate(-36)", 12.5, -1)
        + stick_key("translate(16 10.6)", 14.5, 1))
    yield "BtcHistory", 24, [stroke("M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8", w), stroke("M3 3v5h5", w), stroke("M12 7v5l4 2", w)]
    # The quantum vault (7 Dec 2026, the owner's design): a B in a shield, with an atom's orbits around it.
    # Drawn here in the set's own line; the orbits pass behind the shield. Not traced from any picture.
    yield "BtcVault", 32, vault()
    yield "BtcCoins", 24, [stroke(Ellipse(12, 7, 7, 3), w), stroke("M5 7v5c0 1.7 3.1 3 7 3s7-1.3 7-3V7M5 12v5c0 1.7 3.1 3 7 3s7-1.3 7-3v-5", w)]

def d_of(shape):
    polys = [shape] if shape.geom_type == "Polygon" else list(shape.geoms)
    parts = []
    for p in polys:
        for r in [p.exterior] + list(p.interiors):
            c = list(r.simplify(0.01).coords)
            parts.append("M" + " L".join(f"{x:.2f} {y:.2f}" for x, y in c[:-1]) + " Z")
    return " ".join(parts)

root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "App", "Assets.xcassets")
for name, box, shapes in icons():
    folder = os.path.join(root, name + ".imageset")
    os.makedirs(folder, exist_ok=True)
    svg = name.lower() + ".svg"
    with open(os.path.join(folder, svg), "w") as f:
        f.write(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {box} {box}">\n<title>{name}</title>\n<path fill="#000" fill-rule="evenodd" d="{d_of(unary_union(shapes))}"/>\n</svg>\n')
    with open(os.path.join(folder, "Contents.json"), "w") as f:
        f.write(json.dumps({"images": [{"filename": svg, "idiom": "universal"}], "info": {"author": "xcode", "version": 1},
                            "properties": {"preserves-vector-representation": True, "template-rendering-intent": "template"}}, indent=2) + "\n")
    print(name, os.path.getsize(os.path.join(folder, svg)), "bytes")
