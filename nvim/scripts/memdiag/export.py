#!/usr/bin/env python3
"""Renders the memory diagram to an image, in λambda's glass style: the panel's text and
colors on a dark rounded tile with a neon-red rim and a red glow, like the app icon.
One frame makes a PNG; several (the replay) make an animated GIF.

    python3 export.py frames.json out.png|out.gif

frames.json (written by memdiag.lua):
    {"title": "...", "subtitle": "...", "fg": "#c9d1d9", "delay": 700,
     "frames": [{"lines": [...], "marks": [[row, byte_start, byte_end, fg, bg, bold, italic], ...]}]}

Needs Pillow (Linux: usually there; macOS: pip3 install --user pillow).
"""
import json
import os
import sys

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

RED = (255, 26, 58)
SIZE = 26          # font size (px)
PAD = 44           # inside the tile
MARGIN = 28        # around the tile
HEADER = 0         # the diagram draws its own "λ memory" header
FOOTER = 40        # file · date, small, under the diagram

MONO = [  # regular, bold, italic
    ("/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf",
     "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Oblique.ttf"),
    ("/System/Library/Fonts/Menlo.ttc", "/System/Library/Fonts/Menlo.ttc", "/System/Library/Fonts/Menlo.ttc"),
    ("/System/Library/Fonts/SFNSMono.ttf", "/System/Library/Fonts/SFNSMono.ttf", "/System/Library/Fonts/SFNSMono.ttf"),
    ("/usr/share/fonts/truetype/noto/NotoSansMono-Regular.ttf", "/usr/share/fonts/truetype/noto/NotoSansMono-Bold.ttf",
     "/usr/share/fonts/truetype/noto/NotoSansMono-Regular.ttf"),
    ("/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf", "/usr/share/fonts/truetype/liberation/LiberationMono-Bold.ttf",
     "/usr/share/fonts/truetype/liberation/LiberationMono-Italic.ttf"),
]
FALLBACK = ["/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", "/System/Library/Fonts/Apple Symbols.ttf",
            "/Library/Fonts/Arial Unicode.ttf", "/System/Library/Fonts/Supplemental/Arial Unicode.ttf",
            "/usr/share/fonts/truetype/noto/NotoSansSymbols2-Regular.ttf"]


def load(path, size, index=0):
    try:
        return ImageFont.truetype(path, size, index=index)
    except Exception:
        return None


def fonts():
    for reg, bold, ital in MONO:
        if os.path.exists(reg):
            r = load(reg, SIZE)
            b = load(bold, SIZE, 1 if bold.endswith(".ttc") else 0) or r
            i = load(ital, SIZE, 2 if ital.endswith(".ttc") else 0) or r
            if r:
                return r, b, i
    f = ImageFont.load_default()
    return f, f, f


REG, BOLD, ITAL = fonts()
FALLS = [f for f in (load(p, SIZE) for p in FALLBACK if os.path.exists(p)) if f]


def glyph_image(font, ch):
    im = Image.new("L", (SIZE * 2, SIZE * 2))
    ImageDraw.Draw(im).text((4, 4), ch, font=font, fill=255)
    return im.tobytes()


_missing_ref = {}
_font_for = {}


def font_for(base, ch):
    """The base font if it has this character, else the first fallback that does."""
    key = (id(base), ch)
    if key in _font_for:
        return _font_for[key]
    if ord(ch) < 128:
        _font_for[key] = base
        return base
    pick = base
    for f in [base] + FALLS:
        ref = _missing_ref.get(id(f))
        if ref is None:
            ref = _missing_ref[id(f)] = glyph_image(f, "\U000F0000")
        if glyph_image(f, ch) != ref:
            pick = f
            break
    _font_for[key] = pick
    return pick


def hex_rgb(h, default=(201, 209, 217)):
    if not h:
        return default
    h = h.lstrip("#")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def cells(line, marks):
    """[(char, fg, bg, bold, italic)] for one line, from byte-offset marks."""
    chars = list(line)
    starts, b = [], 0
    for c in chars:
        starts.append(b)
        b += len(c.encode("utf-8"))
    style = [[None, None, False, False] for _ in chars]
    for _, bs, be, fg, bg, bold, ital in marks:
        for i, s in enumerate(starts):
            if bs <= s < be:
                st = style[i]
                if fg:
                    st[0] = fg
                if bg:
                    st[1] = bg
                st[2] = st[2] or bool(bold)
                st[3] = st[3] or bool(ital)
    return [(c, *style[i]) for i, c in enumerate(chars)]


def tile(w, h):
    """λambda's glass tile: dark gradient, red glow at the bottom, neon rim, soft shadow."""
    W, H = w + 2 * MARGIN, h + 2 * MARGIN
    base = Image.new("RGBA", (W, H), (11, 12, 15, 255))
    mask = Image.new("L", (W, H), 0)
    ImageDraw.Draw(mask).rounded_rectangle((MARGIN, MARGIN, W - MARGIN, H - MARGIN), radius=34, fill=255)
    grad = Image.linear_gradient("L").resize((W, H))
    body = Image.composite(Image.new("RGBA", (W, H), (9, 10, 13, 255)), Image.new("RGBA", (W, H), (30, 33, 42, 255)), grad)
    glow = Image.new("L", (W, H), 0)
    ImageDraw.Draw(glow).ellipse((W * 0.15, H * 0.72, W * 0.85, H * 1.25), fill=90)
    glow = glow.filter(ImageFilter.GaussianBlur(min(W, H) * 0.12))
    body = Image.alpha_composite(body, Image.merge("RGBA", [Image.new("L", (W, H), c) for c in RED] + [glow]))
    sheen = Image.linear_gradient("L").resize((W, H)).point(lambda v: int(max(0, 120 - v) * 0.25))
    body = Image.alpha_composite(body, Image.merge("RGBA", [Image.new("L", (W, H), 255)] * 3 + [sheen]))
    shadow = mask.filter(ImageFilter.GaussianBlur(14)).point(lambda v: int(v * 0.6))
    base.paste((0, 0, 0, 255), (0, 6), shadow)
    base.paste(body, (0, 0), mask)
    inner = Image.new("L", (W, H), 0)
    ImageDraw.Draw(inner).rounded_rectangle((MARGIN + 2, MARGIN + 2, W - MARGIN - 2, H - MARGIN - 2), radius=32, fill=255)
    ring = ImageChops.subtract(mask, inner)
    bloom = ring.filter(ImageFilter.GaussianBlur(6)).point(lambda v: min(255, int(v * 1.4)))
    for layer in (bloom, ring):
        base = Image.alpha_composite(base, Image.merge("RGBA", [Image.new("L", (W, H), c) for c in RED] + [layer]))
    return base


# Box-drawing characters are drawn as lines, so borders join up with no gaps between rows
# (a font's │ rarely fills the whole line height). (left, right, up, down, heavy, dashed, round)
BOX = {
    "─": (1, 1, 0, 0, 0, 0, 0), "━": (1, 1, 0, 0, 1, 0, 0), "│": (0, 0, 1, 1, 0, 0, 0),
    "┄": (1, 1, 0, 0, 0, 1, 0), "┆": (0, 0, 1, 1, 0, 1, 0),
    "├": (0, 1, 1, 1, 0, 0, 0), "┤": (1, 0, 1, 1, 0, 0, 0), "┬": (1, 1, 0, 1, 0, 0, 0),
    "┴": (1, 1, 1, 0, 0, 0, 0), "┼": (1, 1, 1, 1, 0, 0, 0),
    "╭": (0, 1, 0, 1, 0, 0, 1), "╮": (1, 0, 0, 1, 0, 0, 1), "╯": (1, 0, 1, 0, 0, 0, 1), "╰": (0, 1, 1, 0, 0, 0, 1),
}


def box(d, ch_, x, y, cw, chh, color):
    left, right, up, down, heavy, dashed, rnd = BOX[ch_]
    lw = max(2, round(SIZE / 12)) * (2 if heavy else 1)
    cx, cy = x + cw // 2, y + chh // 2

    def seg(x1, y1, x2, y2):
        if not dashed:
            d.line((x1, y1, x2, y2), fill=color, width=lw)
            return
        # dashes on a fixed 10 px grid, so neighbouring cells (and both halves of one) line up
        if y1 == y2:
            for p in range(int(min(x1, x2)), int(max(x1, x2))):
                if (p // 5) % 2 == 0:
                    d.line((p, y1, p + 1, y1), fill=color, width=lw)
        else:
            for p in range(int(min(y1, y2)), int(max(y1, y2))):
                if (p // 5) % 2 == 0:
                    d.line((x1, p, x1, p + 1), fill=color, width=lw)

    if rnd:
        r = min(cw, chh) // 2
        if right and down:
            d.arc((cx, cy, cx + 2 * r, cy + 2 * r), 180, 270, fill=color, width=lw)
            seg(cx + r, cy, x + cw, cy); seg(cx, cy + r, cx, y + chh)
        elif left and down:
            d.arc((cx - 2 * r, cy, cx, cy + 2 * r), 270, 360, fill=color, width=lw)
            seg(x, cy, cx - r, cy); seg(cx, cy + r, cx, y + chh)
        elif left and up:
            d.arc((cx - 2 * r, cy - 2 * r, cx, cy), 0, 90, fill=color, width=lw)
            seg(x, cy, cx - r, cy); seg(cx, y, cx, cy - r)
        else:  # right and up
            d.arc((cx, cy - 2 * r, cx + 2 * r, cy), 90, 180, fill=color, width=lw)
            seg(cx + r, cy, x + cw, cy); seg(cx, y, cx, cy - r)
        return
    h = lw // 2
    if left:
        seg(x, cy, cx + h, cy)
    if right:
        seg(cx - h, cy, x + cw, cy)
    if up:
        seg(cx, y, cx, cy + h)
    if down:
        seg(cx, cy - h, cx, y + chh)


def render(spec, frame, rows, cols, cw, ch, background):
    img = background.copy()
    d = ImageDraw.Draw(img)
    x0, y0 = MARGIN + PAD, MARGIN + PAD + HEADER
    default_fg = hex_rgb(spec.get("fg"))
    marks_by_row = {}
    for m in frame["marks"]:
        marks_by_row.setdefault(m[0], []).append(m)
    for r in range(rows):
        line = frame["lines"][r] if r < len(frame["lines"]) else ""
        y = y0 + r * ch
        for c, (char, fg, bg, bold, ital) in enumerate(cells(line, marks_by_row.get(r, []))[:cols]):
            x = x0 + c * cw
            if bg:
                d.rectangle((x, y, x + cw, y + ch), fill=hex_rgb(bg))
            if char in BOX:
                box(d, char, x, y, cw, ch, hex_rgb(fg, default_fg))
            elif char.strip():
                base = BOLD if bold else ITAL if ital else REG
                d.text((x, y), char, font=font_for(base, char), fill=hex_rgb(fg, default_fg))
    return img


def main():
    spec = json.load(open(sys.argv[1]))
    out = sys.argv[2]
    frames = spec["frames"]
    # the size every frame fits in (trailing blank lines trimmed)
    rows = 0
    cols = 0
    for f in frames:
        used = [i for i, l in enumerate(f["lines"]) if l.strip()]
        rows = max(rows, (used[-1] + 1) if used else 0)
        cols = max([cols] + [len(l.rstrip()) for l in f["lines"]])
    cw = max(1, round(REG.getlength("M")))
    asc, desc = REG.getmetrics()
    ch = asc + desc
    w, h = cols * cw + 2 * PAD, rows * ch + 2 * PAD + HEADER + FOOTER
    background = tile(w, h)
    sub = spec.get("subtitle", "")
    if sub:
        small = load(REG.path, int(SIZE * 0.8)) if hasattr(REG, "path") else REG
        ImageDraw.Draw(background).text((MARGIN + PAD, MARGIN + h - PAD - int(SIZE * 0.6)), sub, font=small, fill=(110, 118, 128))
    imgs = [render(spec, f, rows, cols, cw, ch, background).convert("RGB") for f in frames]
    if out.endswith(".gif") and len(imgs) > 1:
        delay = int(spec.get("delay", 700))
        durations = [delay] * len(imgs)
        durations[-1] = max(delay, 2200)  # hold the end before looping
        pal = [im.convert("P", palette=Image.Palette.ADAPTIVE, colors=255) for im in imgs]
        pal[0].save(out, save_all=True, append_images=pal[1:], duration=durations, loop=0, optimize=False, disposal=1)
    else:
        imgs[0].save(out, optimize=True)
    print(out)


if __name__ == "__main__":
    main()
