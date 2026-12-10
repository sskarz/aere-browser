#!/usr/bin/env python3
"""Draws the README banner (docs/media/banner-light.svg / banner-dark.svg) in Aere's Scribble style:
dot-grid paper, the logo mark, an italic title with the red cursor underline, and a checker-shadowed card."""
import math, pathlib, random, re

ROOT = pathlib.Path(__file__).resolve().parent.parent
MARK = (ROOT / "brand/logo-mark.svg").read_text()

def rough_box(x, y, w, h, r, seed):
    rnd = random.Random(seed)
    pts = []
    def corner(cx, cy, a0):
        for i in range(13):
            a = math.radians(a0 + 90 * i / 12)
            pts.append((cx + r * math.cos(a), cy + r * math.sin(a)))
    corner(x + w - r, y + r, -90); corner(x + w - r, y + h - r, 0)
    corner(x + r, y + h - r, 90); corner(x + r, y + r, 180)
    pts.append(pts[0]); pts.append(pts[1])
    jit = [(px + rnd.uniform(-0.7, 0.7), py + rnd.uniform(-0.7, 0.7)) for px, py in pts]
    return "M" + " L".join(f"{px:.1f} {py:.1f}" for px, py in jit)

def wobble_line(x0, x1, y, seed, amp=2.2):
    rnd = random.Random(seed)
    n = 14
    pts = [(x0 + (x1 - x0) * i / n, y + amp * math.sin(i * 0.9 + rnd.uniform(0, 0.6))) for i in range(n + 1)]
    return "M" + " L".join(f"{px:.1f} {py:.1f}" for px, py in pts)

def banner(dark):
    paper, ink, faint, accent, card = (
        ("#141413", "#F2F0E8", "#4D4B46", "#FF6B6B", "#1E1E1C") if dark else
        ("#F7F5EF", "#151515", "#BDB9AF", "#C92A2A", "#FFFEFA"))
    W, H = 1280, 400
    mark = MARK
    body = mark[mark.index(">", mark.index("<svg")) + 1: mark.rindex("</svg>")]
    body = re.sub(r"<title>.*?</title>", "", body)
    body = body.replace("#111111", ink).replace("#C92A2A", accent)
    body = body.replace('id="checker8"', 'id="mchk"').replace("url(#checker8)", "url(#mchk)")
    vb = re.search(r'viewBox="([^"]+)"', mark).group(1)
    cx, cy, cw, ch = 150, 82, 980, 236
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" role="img" aria-label="Aere Browser">
<title>Aere Browser</title>
<defs>
<pattern id="dots" width="22" height="22" patternUnits="userSpaceOnUse"><circle cx="11" cy="11" r="1.4" fill="{ink}" fill-opacity="0.13"/></pattern>
<pattern id="chk" width="8" height="8" patternUnits="userSpaceOnUse"><rect width="4" height="4" fill="{ink}"/><rect x="4" y="4" width="4" height="4" fill="{ink}"/></pattern>
</defs>
<rect width="{W}" height="{H}" fill="{paper}"/>
<rect width="{W}" height="{H}" fill="url(#dots)"/>
<path d="{rough_box(cx + 12, cy + 12, cw, ch, 26, 7)}" fill="url(#chk)" stroke="none"/>
<path d="{rough_box(cx, cy, cw, ch, 26, 3)}" fill="{card}" stroke="{ink}" stroke-width="3.2" stroke-linejoin="round" stroke-linecap="round"/>
<svg x="{cx + 40}" y="{cy + 38}" width="160" height="160" viewBox="{vb}">{body}</svg>
<text x="{cx + 240}" y="{cy + 128}" font-family="'New York', 'Iowan Old Style', Georgia, 'Times New Roman', serif" font-style="italic" font-weight="600" font-size="84" fill="{ink}">Aere Browser</text>
<path d="{wobble_line(cx + 244, cx + 760, cy + 150, 11)}" fill="none" stroke="{accent}" stroke-width="5" stroke-linecap="round"/>
<text x="{cx + 244}" y="{cy + 196}" font-family="ui-rounded, 'SF Pro Rounded', -apple-system, 'Segoe UI', Helvetica, sans-serif" font-size="27" fill="{ink}" fill-opacity="0.78">A calm, hand-drawn browser for the Mac.</text>
<text x="{cx + cw - 30}" y="{cy + 44}" text-anchor="end" font-family="'Noteworthy', 'Marker Felt', 'Comic Sans MS', cursive" font-size="22" fill="{accent}">beta</text>
</svg>
'''

out = ROOT / "docs/media"
out.mkdir(parents=True, exist_ok=True)
for dark in (False, True):
    (out / f"banner-{'dark' if dark else 'light'}.svg").write_text(banner(dark))
print("wrote", out / "banner-light.svg", out / "banner-dark.svg")
