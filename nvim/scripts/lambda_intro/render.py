#!/usr/bin/env python3
"""Renders the frames of v3 Lambda's intro: "λambda" handwritten in liquid glass.

The frames are transparent PNGs; Neovim plays them through the kitty graphics protocol
(Ghostty, kitty) over the terminal's own blurred background (lua/dreamcore/intro.lua).

    python3 nvim/scripts/lambda_intro/render.py        # writes nvim/assets/lambda/*.png

Needs only Python 3 and Pillow. Takes a minute or so.

How the glass is made: the pen path is a Catmull-Rom spline through hand-placed points
(the same letters as the terminal fallback in intro.lua). As the word is written, every
new pen position is pressed into a distance field (each pixel keeps its distance to the
nearest pen point and the direction to it). From that, each pixel inside the stroke is
shaded as a glass tube: mostly clear, bright rims (light caught at grazing angles), a
specular highlight from a light at the top left, a softer one on the lower rim, and a
darker band along the bottom edge where the glass bends light away. Edges are
anti-aliased from the exact distance, and a soft shadow is laid underneath.
"""
import math
import os
import sys
from array import array

from PIL import Image, ImageChops, ImageFilter

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.normpath(os.path.join(HERE, "..", "..", "assets", "lambda"))

W, H = 1600, 600          # frame size (px)
FPS = 24
PAD_X = 70

# ------------------------------------------------------------------ the handwriting
# letter units: baseline y = 0, x-height 1, ascenders 2; repeated points are cusps


def bowl(x):
    # the entry rises up the left and over the top to the top right, turns back, and goes
    # round counter-clockwise (retracing the top, as a pen does) to close the bowl
    return [(x + 0.02, 0.48), (x + 0.13, 0.86), (x + 0.33, 0.99), (x + 0.52, 0.9), (x + 0.52, 0.9),
            (x + 0.32, 0.98), (x + 0.12, 0.86), (x + 0.01, 0.52), (x + 0.06, 0.12),
            (x + 0.25, 0.0), (x + 0.43, 0.12), (x + 0.54, 0.5)]


def a_at(x):
    return bowl(x) + [(x + 0.58, 0.97), (x + 0.58, 0.97),
                      (x + 0.56, 0.45), (x + 0.58, 0.1), (x + 0.68, 0.0), (x + 0.82, 0.12)]


def d_at(x):  # after b's exit tick: no climb from the baseline, straight over the top
    return bowl(x)[1:] + [(x + 0.6, 1.4), (x + 0.62, 2.0), (x + 0.62, 2.0), (x + 0.6, 1.0),
                      (x + 0.58, 0.3), (x + 0.66, 0.02), (x + 0.8, 0.15)]


SHIFT = 0.3


def stroke_main():
    p = [(-0.06, 1.84), (0.04, 2.0), (0.22, 1.97), (0.42, 1.58), (0.62, 1.05), (0.82, 0.5),
         (1.0, 0.12), (1.14, 0.0), (1.28, 0.1), (1.4, 0.28)]
    rest = a_at(1.45)
    rest += [(2.38, 0.6), (2.42, 0.95), (2.42, 0.95), (2.42, 0.0), (2.42, 0.0),
             (2.47, 0.6), (2.6, 0.95), (2.73, 0.8), (2.76, 0.0), (2.76, 0.0),
             (2.81, 0.6), (2.94, 0.95), (3.07, 0.8), (3.09, 0.25), (3.15, 0.02), (3.28, 0.12)]
    rest += [(3.42, 0.62), (3.55, 1.4), (3.58, 1.88), (3.5, 2.05), (3.4, 1.85), (3.38, 1.2),
             (3.38, 0.45), (3.42, 0.05), (3.62, 0.0), (3.82, 0.25), (3.82, 0.65), (3.66, 0.86),
             (3.48, 0.72), (3.66, 0.66), (3.9, 0.74)]
    rest += d_at(3.92)
    tail = a_at(4.78)
    tail[-1] = (5.58, 0.1)
    tail.append((5.76, 0.28))
    rest += tail
    return p + [(x + SHIFT, y) for x, y in rest]


LEG = [(0.62, 1.05), (0.42, 0.62), (0.2, 0.22), (-0.02, 0.0)]
UNITS_W, UNITS_H, SLANT = 6.21, 2.15, 0.22


def catmull(pts, step):
    out = []
    n = len(pts)
    for i in range(n - 1):
        p0, p1, p2, p3 = pts[max(0, i - 1)], pts[i], pts[i + 1], pts[min(n - 1, i + 2)]
        k = max(1, math.ceil(math.dist(p1, p2) / step))
        for j in range(k):
            t = j / k
            t2, t3 = t * t, t * t * t

            def f(a, b, c, d):
                return 0.5 * (2 * b + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (-a + 3 * b - 3 * c + d) * t3)
            out.append((f(p0[0], p1[0], p2[0], p3[0]), f(p0[1], p1[1], p2[1], p3[1])))
    out.append(pts[-1])
    return out


SCALE = (W - 2 * PAD_X) / (UNITS_W + SLANT * UNITS_H)
R = SCALE * 0.082                       # tube radius (px)
OY = (H - UNITS_H * SCALE) / 2


def to_px(u, v):
    return PAD_X + (u + 0.1 + v * SLANT) * SCALE, OY + (UNITS_H - v - 0.05) * SCALE


def samples(pts):
    return [to_px(u, v) for u, v in catmull(pts, 0.7 / SCALE)]


# ------------------------------------------------------------------ distance field
BIG = 1e12
d2 = array("f", [BIG]) * (W * H)
ox = array("f", [0.0]) * (W * H)
oy = array("f", [0.0]) * (W * H)
REACH = R + 1.5


def stamp(px, py, touched):
    i0, i1 = max(0, int(px - REACH)), min(W - 1, int(px + REACH) + 1)
    j0, j1 = max(0, int(py - REACH)), min(H - 1, int(py + REACH) + 1)
    r2 = REACH * REACH
    for j in range(j0, j1 + 1):
        dy = j + 0.5 - py
        dy2 = dy * dy
        if dy2 > r2:
            continue
        row = j * W
        for i in range(i0, i1 + 1):
            dx = i + 0.5 - px
            dd = dx * dx + dy2
            k = row + i
            if dd < r2 and dd < d2[k]:
                d2[k] = dd
                ox[k] = dx
                oy[k] = dy
                touched.add(k)


# ------------------------------------------------------------------ glass shading
def norm(x, y, z):
    l = math.sqrt(x * x + y * y + z * z)
    return x / l, y / l, z / l


H1 = norm(-0.45, -0.85, 1.6)   # key light, top left (y grows downward)
H2 = norm(0.5, 0.8, 1.4)       # fill light, bottom right


def smooth(a, b, x):
    t = min(1.0, max(0.0, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)


rgba = bytearray(W * H * 4)    # the tube, straight alpha
cover = bytearray(W * H)       # its coverage, for the shadow


def shade(k, glint=0.0):
    dd = d2[k]
    d = math.sqrt(dd)
    cov = R - d + 0.5
    if cov <= 0:
        rgba[4 * k:4 * k + 4] = b"\0\0\0\0"
        cover[k] = 0
        return
    cov = min(1.0, cov)
    t = min(1.0, d / R)
    if d > 1e-6:
        ux, uy = ox[k] / d * t, oy[k] / d * t
    else:
        ux = uy = 0.0
    uz = math.sqrt(max(0.0, 1 - t * t))
    rim = smooth(0.78, 0.985, t)                     # thin bright outline: light caught at the edge
    white = 0.06 + 0.06 * t * t + 0.8 * rim
    s1 = ux * H1[0] + uy * H1[1] + uz * H1[2]
    if s1 > 0:
        white += 0.95 * s1 ** 26                     # crisp highlight, top left
    s2 = ux * H2[0] + uy * H2[1] + uz * H2[2]
    if s2 > 0:
        white += 0.28 * s2 ** 9                      # softer one on the lower rim
    white += 0.2 * max(0.0, uy) * smooth(0.25, 0.72, t) * (1 - rim)   # light pooled along the bottom
    white += glint
    white = min(1.0, white)
    # a darker bevel just inside the rim, heavier underneath: the glass bending light away
    bevel = smooth(0.5, 0.82, t) * (1 - smooth(0.84, 0.97, t))
    dark = 0.13 * bevel * (0.5 + 0.5 * max(0.0, uy))
    a = white + dark * (1 - white)
    g = white / a if a > 0 else 0.0
    a *= cov
    p = 4 * k
    rgba[p] = int(238 * g + 0.5)
    rgba[p + 1] = int(243 * g + 0.5)
    rgba[p + 2] = int(255 * g + 0.5)
    rgba[p + 3] = int(255 * min(1.0, a) + 0.5)
    cover[k] = int(255 * cov + 0.5)


def frame_image(alpha_scale=1.0, glint_x=None):
    tube = Image.frombytes("RGBA", (W, H), bytes(rgba))
    mask = Image.frombytes("L", (W, H), bytes(cover))
    if glint_x is not None:
        # a glint sweeping across: a soft diagonal band of light, only on the glass
        band = Image.new("L", (W, H), 0)
        bw = int(R * 5)
        strip = Image.linear_gradient("L").rotate(90, expand=True).resize((bw, 1))
        strip = ImageChops.multiply(strip, strip.transpose(Image.FLIP_LEFT_RIGHT))
        strip = strip.resize((bw, H))
        band.paste(strip, (int(glint_x - bw / 2), 0))
        band = band.transform((W, H), Image.AFFINE, (1, 0.35, -0.35 * H / 2, 0, 1, 0), Image.BILINEAR)
        light = ImageChops.multiply(band, mask).point(lambda v: int(v * 0.75))
        tube = Image.alpha_composite(tube, Image.merge("RGBA", (Image.new("L", (W, H), 245),
                                                                Image.new("L", (W, H), 248),
                                                                Image.new("L", (W, H), 255), light)))
    # soft shadow under the glass, and a faint glow around it
    shadow_a = mask.filter(ImageFilter.GaussianBlur(R * 0.6)).point(lambda v: int(v * 0.42))
    shadow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    shadow.paste((8, 8, 12, 255), (0, int(R * 0.5)), shadow_a)
    glow_a = mask.filter(ImageFilter.GaussianBlur(R * 1.4)).point(lambda v: int(v * 0.1))
    glow = Image.merge("RGBA", (Image.new("L", (W, H), 230), Image.new("L", (W, H), 236),
                                Image.new("L", (W, H), 255), glow_a))
    out = Image.alpha_composite(Image.alpha_composite(shadow, glow), tube)
    if alpha_scale < 1:
        r, g, b, a = out.split()
        out = Image.merge("RGBA", (r, g, b, a.point(lambda v: int(v * alpha_scale))))
    return out


def save(img, n):
    img = img.quantize(colors=256, method=Image.Quantize.FASTOCTREE, dither=Image.Dither.NONE)
    img.save(os.path.join(OUT, "frame-%03d.png" % n), optimize=True)


# ------------------------------------------------------------------ timeline (24 fps)
def ease_sine(t):
    return 0.5 - 0.5 * math.cos(math.pi * t)


def ease_out(t):
    return 1 - (1 - t) ** 3


def main():
    os.makedirs(OUT, exist_ok=True)
    for f in os.listdir(OUT):
        if f.startswith("frame-") and f.endswith(".png"):
            os.remove(os.path.join(OUT, f))
    main_pts, leg_pts = samples(stroke_main()), samples(LEG)
    WRITE, LEGF, HOLD1, GLINT, HOLD2, FADE = 72, 8, 6, 16, 4, 10
    n = 0
    drawn_main = drawn_leg = 0

    def advance(target_main, target_leg):
        nonlocal drawn_main, drawn_leg
        touched = set()
        for i in range(drawn_main, target_main):
            stamp(*main_pts[i], touched)
        for i in range(drawn_leg, target_leg):
            stamp(*leg_pts[i], touched)
        drawn_main, drawn_leg = max(drawn_main, target_main), max(drawn_leg, target_leg)
        for k in touched:
            shade(k)

    for f in range(WRITE):
        advance(int(len(main_pts) * ease_sine((f + 1) / WRITE)), 0)
        save(frame_image(), n); n += 1
        print("\rframe %d" % n, end="", file=sys.stderr)
    for f in range(LEGF):
        advance(len(main_pts), int(len(leg_pts) * ease_out((f + 1) / LEGF)))
        save(frame_image(), n); n += 1
    still = frame_image()
    for _ in range(HOLD1):
        save(still, n); n += 1
    x0, x1 = PAD_X - R * 4, W - PAD_X + R * 4
    for f in range(GLINT):
        t = ease_sine((f + 1) / GLINT)
        save(frame_image(glint_x=x0 + (x1 - x0) * t), n); n += 1
    for _ in range(HOLD2):
        save(still, n); n += 1
    for f in range(FADE):
        save(frame_image(alpha_scale=1 - ease_sine((f + 1) / FADE)), n); n += 1
    with open(os.path.join(OUT, "meta.lua"), "w") as fh:
        fh.write("-- written by scripts/lambda_intro/render.py\n")
        fh.write("return { frames = %d, fps = %d, width = %d, height = %d }\n" % (n, FPS, W, H))
    print("\n%d frames -> %s" % (n, OUT), file=sys.stderr)


if __name__ == "__main__":
    main()
