#!/usr/bin/env python3
"""The KEY's menu icons as asset-catalog SVGs (firmware issue #164, section 3).

The sources are the firmware repo's docs/brand/menu/*.svg (branch bitcoin-menus):
one stroked path each, 24 px box, stroke 1.8, round caps and joins. Each is
written out as one filled outline, the same form as the BITCOIN symbols
(scripts/make_btc_icons.py), so the asset compiler has nothing to interpret
and the app tints it as a template. Most are Lucide's (ISC, App/lucide-LICENSE.txt).

bitcoin, receive, key, keyshield, keyring and info are symbols the app already
has; they are not made here.

Run:  pip install shapely svgelements
      python3 scripts/make_menu_icons.py <the firmware repo's docs/brand/menu>
"""
import json, os, re, sys
from shapely.geometry import LineString, Point
from shapely.ops import unary_union
from svgelements import Path, Move, Close

NAMES = ["sign", "wallets", "verify", "scan", "setup", "eye", "qr", "cosigners", "forget", "usb", "book", "trash"]
# 27 Dec 2026 (firmware issue #168): the VAULT menus and Phones, in place of the stand-ins of #165.
NAMES += ["phone", "passkey", "password", "code", "backup", "gear", "bluetooth", "browser", "user", "limit", "lock"]
STROKE = 1.8
OUT = os.path.join(os.path.dirname(__file__), "..", "App", "Assets.xcassets")

def subpaths(d):
    """The path's subpaths as point lists, curves and arcs sampled finely."""
    out, cur = [], []
    for seg in Path(d):
        if isinstance(seg, Move):
            if len(cur) > 0: out.append(cur)
            cur = [(seg.end.x, seg.end.y)]
            continue
        if isinstance(seg, Close):
            if cur: cur.append(cur[0])
            continue
        n = max(2, int(seg.length(error=1e-3) * 12) + 2)
        for i in range(1, n + 1):
            p = seg.point(i / n)
            cur.append((p.x, p.y))
    if cur: out.append(cur)
    return out

def outline(d):
    shapes = []
    for pts in subpaths(d):
        span = max(max(abs(a - pts[0][0]), abs(b - pts[0][1])) for a, b in pts)
        if len(pts) < 2 or span < 0.05:
            shapes.append(Point(pts[0]).buffer(STROKE / 2, 24))       # a dot ("v.01")
        else:
            shapes.append(LineString(pts).buffer(STROKE / 2, 24, cap_style=1, join_style=1))
    g = unary_union(shapes).simplify(0.01)
    polys = [g] if g.geom_type == "Polygon" else list(g.geoms)
    def ring(r): return "M" + "L".join(f"{x:.2f} {y:.2f}" for x, y in list(r.coords)[:-1]) + "Z"
    return "".join(ring(p.exterior) + "".join(ring(i) for i in p.interiors) for p in polys)

def one_path(file):
    """The icon as one path. The first icons are one <path>; the VAULT ones are Lucide's own files, several
    paths, rects, circles and lines in a group: each becomes a subpath."""
    svg = open(file).read()
    if svg.count("<path") == 1 and not re.search(r"<(rect|circle|line|ellipse|polyline|polygon)\b", svg):
        return re.search(r'<path d="([^"]+)"', svg).group(1)
    from svgelements import SVG, Shape
    return " ".join(Path(e).d(relative=False) for e in SVG.parse(file).elements() if isinstance(e, Shape))

def main(src):
    for n in NAMES:
        d = one_path(os.path.join(src, n + ".svg"))
        asset = "Menu" + n.capitalize()
        folder = os.path.join(OUT, asset + ".imageset")
        os.makedirs(folder, exist_ok=True)
        file = "menu" + n + ".svg"
        with open(os.path.join(folder, file), "w") as f:
            f.write(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24"><path fill="#000" fill-rule="evenodd" d="{outline(d)}"/></svg>\n')
        with open(os.path.join(folder, "Contents.json"), "w") as f:
            json.dump({"images": [{"filename": file, "idiom": "universal"}], "info": {"author": "xcode", "version": 1},
                       "properties": {"preserves-vector-representation": True, "template-rendering-intent": "template"}}, f, indent=2)
            f.write("\n")
        print(asset)

if __name__ == "__main__":
    main(sys.argv[1])
