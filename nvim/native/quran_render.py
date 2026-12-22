#!/usr/bin/env python3
"""Linux version of quran_render.swift, for the Neovim :Quran reader (alif/quran_img.lua).

Same protocol: font files as arguments, a JSON array of jobs on stdin, one PNG per job, and
"<rows>\\t<out>" printed for each. quran_render.swift documents the job fields. Text is laid
out by Pango (HarfBuzz shaping, right-to-left) and drawn with Cairo.
Needs python-gobject, python-cairo and python-pillow.
"""
import ctypes
import ctypes.util
import json
import math
import os
import re
import subprocess
import sys

import cairo
import gi

gi.require_version("Pango", "1.0")
gi.require_version("PangoCairo", "1.0")
from gi.repository import GLib, Pango, PangoCairo  # noqa: E402
from PIL import Image, ImageFilter  # noqa: E402

# Apple fonts the reader asks for, and what stands in for them here.
PAGELLA = "/usr/share/texmf-dist/fonts/opentype/public/tex-gyre/texgyrepagella-%s.otf"
SUBSTITUTES = {
    "Palatino-Roman": ("TeX Gyre Pagella, Palatino, serif", Pango.Weight.NORMAL),
    "Palatino-Bold": ("TeX Gyre Pagella, Palatino, serif", Pango.Weight.BOLD),
    "Damascus": ("Noto Naskh Arabic", Pango.Weight.NORMAL),
    "system": ("sans-serif", Pango.Weight.NORMAL),
    "system-bold": ("sans-serif", Pango.Weight.SEMIBOLD),
}
families = {}  # PostScript name -> family, for the font files loaded here


def load_fonts(paths):
    """Make font files usable by this process only. Call before any text is laid out."""
    fc = ctypes.CDLL(ctypes.util.find_library("fontconfig") or "libfontconfig.so.1")
    fc.FcConfigAppFontAddFile.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
    paths = [p for p in dict.fromkeys(paths) if os.path.exists(p)]
    for p in paths:
        fc.FcConfigAppFontAddFile(None, os.fsencode(p))
    if paths:
        scan = subprocess.run(["fc-scan", "--format", "%{postscriptname}|%{family[0]}\\n", *paths],
                              capture_output=True, text=True, check=False).stdout
        for line in scan.splitlines():
            name, _, family = line.partition("|")
            families[name] = family


def rgb(hex_colour, alpha=1.0):
    v = int(hex_colour.lstrip("#"), 16)
    return ((v >> 16) & 255) / 255, ((v >> 8) & 255) / 255, (v & 255) / 255, alpha


def description(name, size, italic=False):
    d = Pango.FontDescription()
    family, weight = SUBSTITUTES.get(name, (families.get(name, name), Pango.Weight.NORMAL))
    d.set_family(family)
    d.set_weight(weight)
    if italic:
        d.set_style(Pango.Style.ITALIC)
    d.set_absolute_size(size * Pango.SCALE)
    return d


measure = cairo.Context(cairo.ImageSurface(cairo.FORMAT_ARGB32, 1, 1))


def new_layout(width, rtl=False, align="left"):
    context = PangoCairo.FontMap.get_default().create_context()
    PangoCairo.context_set_resolution(context, 72)  # one point is one pixel
    context.set_base_dir(Pango.Direction.RTL if rtl else Pango.Direction.LTR)
    layout = Pango.Layout.new(context)
    layout.set_auto_dir(False)
    layout.set_width(int(width * Pango.SCALE))
    layout.set_wrap(Pango.WrapMode.WORD_CHAR)
    layout.set_alignment({"right": Pango.Alignment.RIGHT, "center": Pango.Alignment.CENTER}
                         .get(align, Pango.Alignment.LEFT))
    return layout


def block_layout(b):
    size = b["size"]
    layout = new_layout(b["width"], b.get("rtl", False), b.get("align", "left"))
    layout.set_font_description(description(b["font"], size))
    if b["text"] == "\ufdfd":  # the one-glyph basmala is much wider here than in Damascus
        layout.set_width(-1)
        layout.set_text(b["text"], -1)
        natural = layout.get_pixel_extents()[0].width  # the ink, not the advance
        if natural > b["width"] * 0.6:
            size *= b["width"] * 0.6 / natural
            layout.set_font_description(description(b["font"], size))
        layout.set_width(int(b["width"] * Pango.SCALE))
    if b.get("lineHeight", 1) != 1:
        layout.set_line_spacing(b["lineHeight"])
    # "[[^1]]" -> a small raised 1, like quran.com's footnote markers
    parts = re.split(r"\[\[\^(\d+)\]\]", b["text"])
    if len(parts) == 1:
        layout.set_text(b["text"], -1)
    else:
        sup = '<span size="%d" rise="%d" foreground="%s">%%s</span>' % (
            size * 0.62 * Pango.SCALE, size * 0.42 * Pango.SCALE, b.get("supColor") or b["color"])
        layout.set_markup("".join(sup % p if i % 2 else GLib.markup_escape_text(p)
                                  for i, p in enumerate(parts)), -1)
    if b.get("kern"):
        attrs = layout.get_attributes() or Pango.AttrList()
        attrs.insert(Pango.attr_letter_spacing_new(int(b["kern"] * Pango.SCALE)))
        layout.set_attributes(attrs)
    return layout


def height_of(layout):
    return layout.get_pixel_size()[1]


def show(ctx, layout, x, y, hex_colour):
    ctx.set_source_rgba(*rgb(hex_colour))
    ctx.move_to(x, y)
    PangoCairo.update_layout(ctx, layout)
    PangoCairo.show_layout(ctx, layout)


def glow(ctx, W, H, layout, x, y, radius, hex_colour, alpha):
    """A blurred copy of the glyphs behind them."""
    mask = cairo.ImageSurface(cairo.FORMAT_A8, W, H)
    m = cairo.Context(mask)
    m.move_to(x, y)
    PangoCairo.show_layout(m, layout)
    mask.flush()
    stride = mask.get_stride()
    image = Image.frombuffer("L", (W, H), bytes(mask.get_data()), "raw", "L", stride, 1)
    data = bytearray(stride * H)
    blurred = image.filter(ImageFilter.GaussianBlur(radius / 2)).tobytes()
    for row in range(H):
        data[row * stride:row * stride + W] = blurred[row * W:(row + 1) * W]
    soft = cairo.ImageSurface.create_for_data(data, cairo.FORMAT_A8, W, H, stride)
    ctx.set_source_rgba(*rgb(hex_colour, alpha))
    ctx.mask_surface(soft, 0, 0)


def word_grid(w, width):
    """Word by word: columns of Arabic, transliteration and meaning, right to left, wrapping."""
    cells = []
    for item in w["items"]:
        item = (list(item) + ["", ""])[:3]
        specs = [(w["arFont"], w["arSize"], w["color"], False),
                 (w["enFont"], w["enSize"] * 0.85, w["dim"], True),
                 (w["enFont"], w["enSize"], w["color"], False)]
        layouts = []
        for text, (font, size, colour, italic) in zip(item, specs):
            layout = new_layout(100000)
            layout.set_font_description(description(font, size, italic))
            layout.set_text(text, -1)
            layouts.append((layout, colour))
        col = min(w.get("maxColW", 360), max(lay.get_pixel_size()[0] for lay, _ in layouts) + 1)
        for lay, _ in layouts:
            lay.set_width(int(col * Pango.SCALE))
            lay.set_alignment(Pango.Alignment.CENTER)
        cells.append((col, layouts, [height_of(lay) for lay, _ in layouts]))
    gap_x, gap_y = w.get("gapX", 40), w.get("gapY", 30)
    rows, used = [[]], 0
    for cell in cells:
        if rows[-1] and used + gap_x + cell[0] > width:
            rows.append([])
            used = 0
        used += cell[0] + (gap_x if rows[-1] else 0)
        rows[-1].append(cell)
    heights = [max((sum(c[2]) + 6 for c in row), default=0) for row in rows]
    total = sum(heights) + (len(rows) - 1) * gap_y

    def draw(ctx, y):
        for row, height in zip(rows, heights):
            x = width
            for col, layouts, hs in row:
                x -= col
                cy = y
                for (layout, colour), h, extra in zip(layouts, hs, (0, 2, 0)):
                    show(ctx, layout, x, cy, colour)
                    cy += h + extra
                x -= gap_x
            y += height + gap_y

    return total, draw


def render(job):
    blocks = job["blocks"]
    layouts = [block_layout(b) for b in blocks]
    heights, tops, tallest = [], [], 0
    for i, (b, layout) in enumerate(zip(blocks, layouts)):
        top = b.get("dy", 0)
        after = b.get("after")
        if after is not None and after < i:
            top += tops[after] + heights[after] + b.get("gap", 0)
        heights.append(height_of(layout))
        tops.append(top)
        tallest = max(tallest, top + heights[i])
    grid = None
    if job.get("words"):
        h, grid = word_grid(job["words"], job["width"])
        tallest = max(tallest, h)
    pad_top = job.get("padTop", 0)
    rows = max(job.get("minRows", 1), math.ceil((tallest + pad_top + job.get("padBottom", 0)) / job["cellH"]))
    W, H = int(job["width"]), int(rows * job["cellH"])
    vshift = max(0, (H - tallest) / 2 - pad_top) if job.get("vcenter") else 0

    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, W, H)
    ctx = cairo.Context(surface)
    rule_colour = job.get("ruleColor") or "#ff4d4d"

    if job.get("frame") is not None or job.get("fill"):
        r, x0, y0, x1, y1 = job.get("radius", 18), 1.5, 1.5, W - 1.5, H - 1.5
        ctx.new_sub_path()
        for cx, cy, a in ((x1 - r, y0 + r, -90), (x1 - r, y1 - r, 0), (x0 + r, y1 - r, 90), (x0 + r, y0 + r, 180)):
            ctx.arc(cx, cy, r, math.radians(a), math.radians(a + 90))
        ctx.close_path()
        if job.get("fill"):
            ctx.set_source_rgba(*rgb(job["fill"]))
            ctx.fill_preserve()
        if job.get("frame") is not None:
            ctx.set_source_rgba(*rgb(rule_colour, job["frame"]))
            ctx.set_line_width(2)
            ctx.stroke_preserve()
        ctx.new_path()

    for b, layout, top in zip(blocks, layouts, tops):
        x, y = b["x"], pad_top + vshift + top
        if b.get("glow"):
            strength = b.get("glowAlpha", 0.6)
            for radius, alpha in ((b["glow"], strength), (b["glow"] * 0.4, strength * 0.6)):
                glow(ctx, W, H, layout, x, y, radius, b.get("glowColor") or b["color"], alpha)
        show(ctx, layout, x, y, b["color"])
    if grid:
        grid(ctx, pad_top)

    for rule in job.get("rules") or []:
        ctx.set_source_rgba(*rgb(rule_colour, rule[1] if len(rule) > 1 else 0.25))
        ctx.rectangle(rule[0], pad_top * 0.5, 1, H - pad_top)
        ctx.fill()
    if job.get("hrule") is not None:
        ctx.set_source_rgba(*rgb(rule_colour, job["hrule"]))
        ctx.rectangle(0, H - 2, W, 1)
        ctx.fill()

    reveal = job.get("reveal")
    if reveal is not None and reveal < 1:  # erase left of the pen, over a soft edge
        edge = job.get("revealEdge", 80)
        cut = W * (1 - reveal) + edge * (1 - reveal)
        ramp = cairo.LinearGradient(cut - edge, 0, cut, 0)
        ramp.add_color_stop_rgba(0, 0, 0, 0, 1)
        ramp.add_color_stop_rgba(1, 0, 0, 0, 0)
        ctx.set_operator(cairo.OPERATOR_DEST_OUT)
        ctx.set_source(ramp)  # pads with its end colours on both sides
        ctx.paint()

    surface.write_to_png(job["out"])
    print(f"{rows}\t{job['out']}", flush=True)


def main():
    jobs = json.load(sys.stdin)
    fonts = sys.argv[1:] + [PAGELLA % s for s in ("regular", "bold", "italic", "bolditalic")]
    fonts += [b["fontFile"] for job in jobs for b in job["blocks"] if b.get("fontFile")]
    load_fonts(fonts)
    for job in jobs:
        render(job)


if __name__ == "__main__":
    main()
