#!/usr/bin/env python3
"""Checks the themes in Sleeve/Theme.swift: white text on the accent and badges, and whether colors that sit
together stay apart, also with deuteranopia and protanopia (Machado 2009). Keep the values in step with
AppTheme. Exits 1 if a check fails."""
import math, sys

THEMES = {  # accent, jp, tw
    "classic":  ((0.77, 0.32, 0.23), (0.82, 0.22, 0.5), (0.19, 0.44, 0.87)),
    "midnight": ((0.53, 0.34, 0.91), (0.81, 0.25, 0.41), (0.04, 0.49, 0.71)),
    "lagoon":   ((0.04, 0.51, 0.47), (0.81, 0.27, 0.26), (0.27, 0.42, 0.91)),
    "ember":    ((0.69, 0.37, 0.04), (0.8, 0.2, 0.36), (0.16, 0.45, 0.82)),
    "forest":   ((0.16, 0.52, 0.3), (0.78, 0.22, 0.6), (0.12, 0.45, 0.85)),
    "sakura":   ((0.78, 0.27, 0.48), (0.81, 0.28, 0.17), (0.12, 0.48, 0.75)),
    "cobalt":   ((0.18, 0.4, 0.86), (0.77, 0.32, 0.05), (0.02, 0.51, 0.55)),
    "graphite": ((0.44, 0.46, 0.52), (0.81, 0.28, 0.19), (0.15, 0.46, 0.84)),
}
MIN_TEXT = 4.5  # white text on a filled button or badge
MIN_DE = 20     # CIE76 distance between colors shown together

def lin(c): return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4
def luminance(rgb): r, g, b = map(lin, rgb); return 0.2126 * r + 0.7152 * g + 0.0722 * b
def contrast(a, b): la, lb = luminance(a), luminance(b); return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
def lab(rgb):
    r, g, b = map(lin, rgb)
    x = (0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.95047
    y = 0.2126 * r + 0.7152 * g + 0.0722 * b
    z = (0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.08883
    f = lambda t: t ** (1 / 3) if t > 0.008856 else 7.787 * t + 16 / 116
    return 116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z))
SIM = {"deut": ((0.367, 0.861, -0.228), (0.280, 0.673, 0.047), (-0.012, 0.043, 0.969)),
       "prot": ((0.152, 1.053, -0.205), (0.115, 0.786, 0.099), (-0.004, -0.048, 1.052))}
def sim(rgb, kind):
    l = list(map(lin, rgb))
    out = [max(0, min(1, sum(m * c for m, c in zip(row, l)))) for row in SIM[kind]]
    return tuple(12.92 * c if c <= 0.0031308 else 1.055 * c ** (1 / 2.4) - 0.055 for c in out)
def distances(a, b):
    return [math.dist(lab(a), lab(b))] + [math.dist(lab(sim(a, k)), lab(sim(b, k))) for k in SIM]

failed = False
for name, (accent, jp, tw) in THEMES.items():
    print(name)
    for label, color in (("accent", accent), ("jp", jp), ("tw", tw)):
        c = contrast((1, 1, 1), color); ok = c >= MIN_TEXT; failed |= not ok
        print(f"  white on {label:6} {c:4.2f}  {'ok' if ok else 'FAIL'}")
    for label, a, b in (("jp/tw", jp, tw), ("accent/jp", accent, jp), ("accent/tw", accent, tw)):
        d = distances(a, b); ok = min(d) >= MIN_DE; failed |= not ok
        print(f"  {label:10} normal {d[0]:5.1f}  deut {d[1]:5.1f}  prot {d[2]:5.1f}  {'ok' if ok else 'FAIL'}")
sys.exit(1 if failed else 0)
