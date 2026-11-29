#!/usr/bin/env python3
"""Renders λambda's app icon: the intro's handwritten λ in liquid glass, on a dark rounded
tile with a neon-red rim and a red glow underneath.

    python3 nvim/scripts/logo/render.py      # writes nvim/assets/logo/lambda-<size>.png and lambda.icns

Needs only Python 3 and Pillow. The λ is the same pen path as the intro's first letter
(scripts/lambda_intro/render.py) and is shaded the same way: a distance field to the pen
path, then each pixel inside the stroke lit as a glass tube (clear body, bright rims, a
crisp highlight top left, a soft one on the lower rim). Here the lower rim also picks up
the red glow from the tile, so the glass looks like it's sitting in that light.
"""
import math
import os
from array import array

from PIL import Image, ImageChops, ImageDraw, ImageFilter

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.normpath(os.path.join(HERE, "..", "..", "assets", "logo"))
N = 1024                      # master size; the smaller icons are downscaled from it
SIZES = [16, 22, 24, 32, 48, 64, 128, 256, 512, 1024]
RED = (255, 26, 58)           # the config's neon red, #ff1a3a

# ------------------------------------------------------------------ the tile
MARGIN = int(N * 0.055)
SQ = 5.0                      # superellipse exponent: a soft "squircle"


def squircle_mask(size, margin, n=SQ, ss=4):
    big = size * ss
    m = Image.new("L", (big, big), 0)
    px = m.load()
    c = big / 2
    a = big / 2 - margin * ss
    for j in range(big):
        y = abs(j + 0.5 - c) / a
        if y > 1:
            continue
        x = (1 - y ** n) ** (1 / n) * a
        x0, x1 = int(c - x), int(c + x)
        for i in range(max(0, x0), min(big, x1)):
            px[i, j] = 255
    return m.resize((size, size), Image.LANCZOS)


def vgradient(size, top, bottom):
    g = Image.linear_gradient("L").resize((size, size))
    return Image.composite(Image.new("RGB", (size, size), bottom), Image.new("RGB", (size, size), top), g)


def radial(size, cx, cy, r, power=2.0):
    """0..255 falloff from (cx, cy) out to radius r."""
    small = 256
    im = Image.new("L", (small, small))
    px = im.load()
    for j in range(small):
        for i in range(small):
            d = math.hypot((i + 0.5) / small * size - cx, (j + 0.5) / small * size - cy) / r
            px[i, j] = int(255 * max(0.0, 1 - d) ** power)
    return im.resize((size, size), Image.BICUBIC)


def tile():
    mask = squircle_mask(N, MARGIN)
    base = vgradient(N, (30, 33, 42), (9, 10, 13)).convert("RGBA")
    # red light pooled at the bottom, behind the λ
    glow = radial(N, N * 0.5, N * 0.86, N * 0.62, 2.2).point(lambda v: int(v * 0.55))
    base = Image.alpha_composite(base, Image.merge("RGBA", [Image.new("L", (N, N), c) for c in RED] + [glow]))
    # liquid-glass sheen: a soft bright band across the top
    sheen = Image.linear_gradient("L").resize((N, N)).point(lambda v: int(max(0, 150 - v) * 0.3))
    base = Image.alpha_composite(base, Image.merge("RGBA", [Image.new("L", (N, N), 255)] * 3 + [sheen]))
    # neon rim: a thin red line just inside the edge, brighter at the bottom, plus its bloom
    inner = squircle_mask(N, MARGIN + int(N * 0.006))
    ring = ImageChops.subtract(mask, inner)
    fade = Image.linear_gradient("L").resize((N, N)).point(lambda v: int(90 + v * 0.65))
    ring = ImageChops.multiply(ring, fade)
    bloom = ring.filter(ImageFilter.GaussianBlur(N * 0.012)).point(lambda v: min(255, int(v * 1.6)))
    for layer in (bloom, ring):
        base = Image.alpha_composite(base, Image.merge("RGBA", [Image.new("L", (N, N), c) for c in RED] + [layer]))
    # a faint white top rim catching light
    top_rim = ImageChops.multiply(ImageChops.subtract(mask, squircle_mask(N, MARGIN + int(N * 0.004))),
                                  Image.linear_gradient("L").resize((N, N)).point(lambda v: int(max(0, 255 - v * 2.2))))
    base = Image.alpha_composite(base, Image.merge("RGBA", [Image.new("L", (N, N), 255)] * 3 + [top_rim.point(lambda v: v // 2)]))
    base.putalpha(mask)
    # drop shadow under the whole tile
    shadow = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    shadow.paste((0, 0, 0, 255), (0, int(N * 0.012)), mask.filter(ImageFilter.GaussianBlur(N * 0.014)).point(lambda v: int(v * 0.45)))
    return Image.alpha_composite(shadow, base), mask


# ------------------------------------------------------------------ the λ (pen path from the intro)
LAMBDA = [(-0.06, 1.84), (0.04, 2.0), (0.22, 1.97), (0.42, 1.58), (0.62, 1.05), (0.82, 0.5),
          (1.0, 0.12), (1.14, 0.0), (1.28, 0.1), (1.4, 0.28)]
LEG = [(0.62, 1.05), (0.42, 0.62), (0.2, 0.22), (-0.02, 0.0)]
SLANT = 0.22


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


# fit the glyph (x from -0.06 to 1.4 plus slant, y 0..2) into the middle of the tile
GW = 1.46 + SLANT * 2.0
SCALE = N * 0.6 / max(GW, 2.0)
R = SCALE * 0.13              # tube radius: thicker than the intro's so it holds up at 32 px
X0 = N / 2 - (GW / 2) * SCALE + 0.06 * SCALE - SLANT * 0.1 * SCALE
Y0 = N / 2 + 1.0 * SCALE + N * 0.01


def to_px(u, v):
    return X0 + (u + v * SLANT) * SCALE, Y0 - v * SCALE


BIG = 1e12
d2 = array("f", [BIG]) * (N * N)
ox = array("f", [0.0]) * (N * N)
oy = array("f", [0.0]) * (N * N)
REACH = R + 1.5


def stamp(px, py, touched):
    i0, i1 = max(0, int(px - REACH)), min(N - 1, int(px + REACH) + 1)
    j0, j1 = max(0, int(py - REACH)), min(N - 1, int(py + REACH) + 1)
    r2 = REACH * REACH
    for j in range(j0, j1 + 1):
        dy = j + 0.5 - py
        dy2 = dy * dy
        if dy2 > r2:
            continue
        row = j * N
        for i in range(i0, i1 + 1):
            dx = i + 0.5 - px
            dd = dx * dx + dy2
            k = row + i
            if dd < r2 and dd < d2[k]:
                d2[k] = dd
                ox[k] = dx
                oy[k] = dy
                touched.add(k)


def norm(x, y, z):
    l = math.sqrt(x * x + y * y + z * z)
    return x / l, y / l, z / l


H1 = norm(-0.45, -0.85, 1.6)  # key light, top left
H2 = norm(0.5, 0.8, 1.4)      # fill, bottom right


def smooth(a, b, x):
    t = min(1.0, max(0.0, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)


def glass():
    touched = set()
    for stroke in (LAMBDA, LEG):
        for u, v in catmull(stroke, 0.5 / SCALE):
            stamp(*to_px(u, v), touched)
    rgba = bytearray(N * N * 4)
    cover = bytearray(N * N)
    for k in touched:
        d = math.sqrt(d2[k])
        cov = R - d + 0.5
        if cov <= 0:
            continue
        cov = min(1.0, cov)
        t = min(1.0, d / R)
        ux, uy = (ox[k] / d * t, oy[k] / d * t) if d > 1e-6 else (0.0, 0.0)
        uz = math.sqrt(max(0.0, 1 - t * t))
        rim = smooth(0.76, 0.985, t)
        white = 0.34 + 0.16 * t * t + 0.62 * rim
        s1 = ux * H1[0] + uy * H1[1] + uz * H1[2]
        if s1 > 0:
            white += 1.0 * s1 ** 14
        s2 = ux * H2[0] + uy * H2[1] + uz * H2[2]
        if s2 > 0:
            white += 0.25 * s2 ** 9
        white += 0.18 * max(0.0, uy) * smooth(0.25, 0.72, t) * (1 - rim)
        white = min(1.0, white)
        # red light from below caught in the lower half of the tube
        red = 0.45 * max(0.0, uy) * smooth(0.45, 0.95, t)
        bevel = smooth(0.5, 0.82, t) * (1 - smooth(0.84, 0.97, t))
        dark = 0.10 * bevel * (0.5 + 0.5 * max(0.0, uy))
        a = min(1.0, white + dark * (1 - white) + red * 0.35)
        cr = (238 * white + RED[0] * red) / max(1e-6, white + red)
        cg = (243 * white + RED[1] * red) / max(1e-6, white + red)
        cb = (255 * white + RED[2] * red) / max(1e-6, white + red)
        light = min(1.0, white + red * 0.6) / a if a > 0 else 0.0
        p = 4 * k
        rgba[p] = int(min(255, cr * light) + 0.5)
        rgba[p + 1] = int(min(255, cg * light) + 0.5)
        rgba[p + 2] = int(min(255, cb * light) + 0.5)
        rgba[p + 3] = int(255 * a * cov + 0.5)
        cover[k] = int(255 * cov + 0.5)
    tube = Image.frombytes("RGBA", (N, N), bytes(rgba))
    mask = Image.frombytes("L", (N, N), bytes(cover))
    # what's behind the glass shows through slightly darker (it's thick), plus a shadow and glow
    shadow = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    shadow.paste((4, 4, 8, 255), (0, int(R * 0.45)), mask.filter(ImageFilter.GaussianBlur(R * 0.55)).point(lambda v: int(v * 0.55)))
    glow = Image.merge("RGBA", [Image.new("L", (N, N), c) for c in (235, 240, 255)] +
                       [mask.filter(ImageFilter.GaussianBlur(R * 1.6)).point(lambda v: int(v * 0.16))])
    return Image.alpha_composite(Image.alpha_composite(shadow, glow), tube)


def main():
    os.makedirs(OUT, exist_ok=True)
    bg, mask = tile()
    icon = Image.alpha_composite(bg, glass())
    for s in SIZES:
        im = icon if s == N else icon.resize((s, s), Image.LANCZOS)
        if s <= 48:  # small sizes: a touch of sharpening so the λ stays crisp
            im = im.filter(ImageFilter.UnsharpMask(radius=1, percent=60, threshold=0))
        im.save(os.path.join(OUT, f"lambda-{s}.png"), optimize=True)
    # macOS app icon (λambda.app, made by install.sh)
    icon.save(os.path.join(OUT, "lambda.icns"), sizes=[(16, 16), (32, 32), (64, 64), (128, 128), (256, 256), (512, 512), (1024, 1024)])
    print("wrote", OUT)


if __name__ == "__main__":
    main()
