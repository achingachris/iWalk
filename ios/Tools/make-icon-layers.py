# Generates the layered SVG artwork in ios/Shared/AppIcon.icon/Assets (1024x1024 canvas).
# Usage: python3 ios/Tools/make-icon-layers.py ios/Shared/AppIcon.icon/Assets
# Glass, shadows, translucency, the background gradient and the dark variant live in
# AppIcon.icon/icon.json: open the .icon in Icon Composer to change them.
import math, os, sys
out = sys.argv[1]
os.makedirs(out, exist_ok=True)
HEAD = '<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n'
def write(name, body):
    open(os.path.join(out, name), "w").write(HEAD + body + "</svg>\n")

K, C = 1.1, (512.0, 512.0)   # glyph scale about the canvas centre
def p(x, y):
    return (C[0] + (x - C[0]) * K, C[1] + (y - C[1]) * K)
def f(pt):
    return f"{pt[0]:.1f} {pt[1]:.1f}"

# 1. Topographic contours around a hill in the upper right: background texture, no glass.
paths = []
cx, cy = 720.0, 330.0
for i in range(5):
    r = 110 + i * 118
    pts = []
    for s in range(181):
        t = s / 180 * 2 * math.pi
        w = 1 + 0.07 * math.sin(3 * t + i) + 0.04 * math.cos(5 * t)
        pts.append((cx + r * 1.15 * w * math.cos(t), cy + r * 0.85 * w * math.sin(t)))
    paths.append('  <path d="M' + " L".join(f(q) for q in pts) + ' Z"/>')
write("01_contours.svg", '<g fill="none" stroke="#FFFFFF" stroke-width="12" stroke-linejoin="round">\n'
      + "\n".join(paths) + "\n</g>\n")

# Route: an S-curve from the start (bottom left) to the destination (top right).
start, mid, end = p(300, 770), p(512, 590), p(690, 360)
walked = f"M{f(start)} C{f(p(480, 804))} {f(p(340, 622))} {f(mid)}"
rest = f"C{f(p(684, 558))} {f(p(560, 396))} {f(end)}"
W = 84 * K  # route width

# 2. The whole route as a bold white band, with the start marker's ring.
write("02_route.svg",
      f'<path d="{walked} {rest}" fill="none" stroke="#FFFFFF" stroke-width="{W:.0f}" '
      f'stroke-linecap="round" stroke-linejoin="round"/>\n'
      f'<circle cx="{start[0]:.1f}" cy="{start[1]:.1f}" r="{70 * K:.0f}" fill="#FFFFFF"/>\n')

# 3. The walked part of the route in orange, and the start dot in green.
write("03_walked.svg",
      f'<path d="{walked}" fill="none" stroke="#FF8A3D" stroke-width="{W * 0.5:.0f}" stroke-linecap="round"/>\n'
      f'<circle cx="{start[0]:.1f}" cy="{start[1]:.1f}" r="{38 * K:.0f}" fill="#2FA866"/>\n')

# 4. Destination pin: a teardrop whose tip covers the route's rounded end.
r, d = 96.0 * K, 150.0 * K           # head radius, head centre to tip
hx, hy = end[0], end[1] + W / 2 - d  # tip sits just past the route's round cap
a = math.acos(r / d)
tx, ty = r * math.sin(a), r * math.cos(a)
write("04_pin.svg", f'<path d="M{hx:.1f} {hy + d:.1f} L{hx + tx:.1f} {hy + ty:.1f} '
      f'A{r:.1f} {r:.1f} 0 1 0 {hx - tx:.1f} {hy + ty:.1f} Z" fill="#FF8A3D"/>\n')

# 5. The white dot in the pin's head.
write("05_pin_dot.svg", f'<circle cx="{hx:.1f}" cy="{hy:.1f}" r="{40 * K:.0f}" fill="#FFFFFF"/>\n')
print(f"glyph bounds x {start[0] - 77:.0f}..{hx + r:.0f}  y {hy - r:.0f}..{start[1] + 77:.0f}")
