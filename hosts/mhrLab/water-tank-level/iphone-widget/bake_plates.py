#!/usr/bin/env python3
"""
Pre-bake Day, Golden Hour, and Night background plates for the Scriptable
iOS widgets (Medium 640x300 and Small 300x300) using the 1888 Keulemans Tūī
and Hetley Pōhutukawa assets.

Saves optimized JPEGs directly into ../tank-hub/assets/.
"""

from __future__ import annotations

import math
from pathlib import Path
from PIL import Image, ImageChops, ImageDraw, ImageEnhance, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "tank-hub" / "assets"

TUI_SRC = Image.open(ASSETS / "tui_keulemans_1888.jpg").convert("RGB")
POH_SRC = Image.open(ASSETS / "pohutukawa_hetley_1888.png").convert("RGBA")


def hex_rgb(h: str) -> tuple[int, int, int]:
    h = h.lstrip("#")
    return int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)


def invert_preserve_hue(img: Image.Image, amount: float = 0.86, sat: float = 1.25) -> Image.Image:
    """Approximate CSS filter: invert(amount) hue-rotate(180deg) saturate(sat)."""
    has_alpha = img.mode == "RGBA"
    alpha = img.getchannel("A") if has_alpha else None
    rgb = img.convert("RGB")

    # Invert luminance while keeping hue: in HSV, V -> 1 - V (blended by amount)
    hsv = rgb.convert("HSV")
    h, s, v = hsv.split()
    v_inv = ImageChops.invert(v)
    v_out = Image.blend(v, v_inv, amount)
    out = Image.merge("HSV", (h, s, v_out)).convert("RGB")
    out = ImageEnhance.Color(out).enhance(sat)
    out = ImageEnhance.Contrast(out).enhance(1.12)
    if has_alpha and alpha is not None:
        out.putalpha(alpha)
    return out


def apply_radial_wash(canvas: Image.Image, cx: float, cy: float, radius: float, color: tuple[int, int, int], max_alpha: float) -> Image.Image:
    w, h = canvas.size
    overlay = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    px = overlay.load()
    r2 = radius * radius
    for y in range(h):
        dy = y - cy
        dy2 = dy * dy
        for x in range(w):
            dx = x - cx
            d2 = dx * dx + dy2
            if d2 < r2:
                t = 1.0 - math.sqrt(d2) / radius
                a = int(255 * max_alpha * (t * t))
                px[x, y] = (color[0], color[1], color[2], a)
    return Image.alpha_composite(canvas.convert("RGBA"), overlay).convert("RGB")


def draw_southern_cross(canvas: Image.Image, scale_x: float, scale_y: float) -> Image.Image:
    w, h = canvas.size
    glow_layer = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    draw = ImageDraw.Draw(glow_layer)

    # Subtle background starfield
    for i in range(30):
        s1 = math.sin(i * 127.1 + 311.7) * 43758.5453
        s2 = math.sin(i * 269.5 + 183.3) * 43758.5453
        sx = (220 + (s1 - math.floor(s1)) * 250) * scale_x
        sy = (8 + (s2 - math.floor(s2)) * 165) * scale_y
        a = int(255 * (0.18 + (i % 5) * 0.07))
        r = 0.7 + (i % 3) * 0.35
        draw.ellipse((sx - r, sy - r, sx + r, sy + r), fill=(232, 228, 218, a))

    # Crux stars (accurate magnitudes + spectral colours)
    crux = [
        (356, 26, 2.2, 10, (255, 214, 174)),  # Gacrux
        (344, 92, 2.6, 13, (220, 238, 255)),  # Acrux
        (325, 51, 2.3, 11, (214, 234, 255)),  # Mimosa
        (376, 60, 1.7, 7,  (236, 240, 246)),  # Imai
        (363, 72, 1.2, 4,  (252, 224, 196)),  # Epsilon Crucis
    ]
    halo = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    hdraw = ImageDraw.Draw(halo)
    for x, y, r, hr, col in crux:
        sx, sy = x * scale_x, y * scale_y
        hdraw.ellipse((sx - hr, sy - hr, sx + hr, sy + hr), fill=(col[0], col[1], col[2], 150))
    halo = halo.filter(ImageFilter.GaussianBlur(radius=4.5))
    out = Image.alpha_composite(canvas.convert("RGBA"), halo)
    out = Image.alpha_composite(out, glow_layer)

    core = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    cdraw = ImageDraw.Draw(core)
    for x, y, r, _, _ in crux:
        sx, sy = x * scale_x, y * scale_y
        cdraw.ellipse((sx - r, sy - r, sx + r, sy + r), fill=(255, 253, 248, 245))
    return Image.alpha_composite(out, core).convert("RGB")


def composite_tui(canvas: Image.Image, dark: bool) -> Image.Image:
    w, h = canvas.size
    tui_h = int(h * 1.04)
    tui_w = int(round(TUI_SRC.width * (tui_h / TUI_SRC.height)))
    tui = TUI_SRC.resize((tui_w, tui_h), Image.Resampling.LANCZOS)

    # Build horizontal fade mask (fade right 26%)
    mask = Image.new("L", (tui_w, tui_h), 255)
    mpx = mask.load()
    fade_start = int(tui_w * (0.64 if dark else 0.72))
    for x in range(fade_start, tui_w):
        frac = 1.0 - (x - fade_start) / max(1, (tui_w - fade_start))
        val = int(255 * max(0.0, min(1.0, frac)))
        for y in range(tui_h):
            mpx[x, y] = val

    x_off = -int(w * 0.025)
    if dark:
        tui_dark = invert_preserve_hue(tui, amount=0.88, sat=1.1)
        # Scale mask by 0.34 opacity
        mask = mask.point(lambda p: int(p * 0.34))
        out = canvas.copy()
        out.paste(tui_dark, (x_off, 0), mask)
        return out

    # Multiply blend into parchment
    layer = canvas.copy()
    bg_crop = canvas.crop((max(0, x_off), 0, min(w, x_off + tui_w), min(h, tui_h)))
    tui_crop = tui.crop((max(0, -x_off), 0, min(tui_w, w - x_off), min(tui_h, h)))
    mask_crop = mask.crop((max(0, -x_off), 0, min(tui_w, w - x_off), min(tui_h, h)))
    mult = ImageChops.multiply(bg_crop, tui_crop)
    layer.paste(mult, (max(0, x_off), 0), mask_crop)
    return layer


def composite_pohutukawa(canvas: Image.Image, dark: bool, small: bool) -> Image.Image:
    w, h = canvas.size
    if small:
        poh_h = int(h * 0.78)
        poh_w = int(round(POH_SRC.width * (poh_h / POH_SRC.height)))
        poh = POH_SRC.resize((poh_w, poh_h), Image.Resampling.LANCZOS)
        x_off, y_off = -int(w * 0.12), -int(h * 0.06)
    else:
        poh_h = int(h * 0.56)
        poh_w = int(round(POH_SRC.width * (poh_h / POH_SRC.height)))
        poh = POH_SRC.resize((poh_w, poh_h), Image.Resampling.LANCZOS)
        poh = poh.rotate(-102, expand=True, resample=Image.Resampling.BICUBIC)
        x_off, y_off = int(w * 0.31), -int(h * 0.14)

    if dark:
        poh_d = invert_preserve_hue(poh, amount=0.86, sat=1.35)
        r, g, b, a = poh_d.split()
        a = a.point(lambda p: int(p * 0.80))
        poh_d = Image.merge("RGBA", (r, g, b, a))
        return Image.alpha_composite(canvas.convert("RGBA"), _place_rgba(w, h, poh_d, x_off, y_off)).convert("RGB")

    # Multiply blend for archival paper
    placed = _place_rgba(w, h, poh, x_off, y_off)
    alpha = placed.getchannel("A").point(lambda p: int(p * 0.94))
    mult = ImageChops.multiply(canvas, placed.convert("RGB"))
    out = canvas.copy()
    out.paste(mult, (0, 0), alpha)
    return out


def _place_rgba(w: int, h: int, img: Image.Image, x: int, y: int) -> Image.Image:
    layer = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    layer.paste(img, (x, y), img)
    return layer


def bake_one(name: str, size: tuple[int, int], bg_hex: str, wash: tuple | None, dark: bool, small: bool) -> None:
    w, h = size
    canvas = Image.new("RGB", (w, h), hex_rgb(bg_hex))
    if wash:
        cx, cy, rad, col, alpha = wash
        canvas = apply_radial_wash(canvas, cx * w, cy * h, rad * w, col, alpha)
    if dark and not small:
        canvas = draw_southern_cross(canvas, w / 480.0, h / 320.0)
    if not small:
        canvas = composite_tui(canvas, dark=dark)
    canvas = composite_pohutukawa(canvas, dark=dark, small=small)

    out_path = ASSETS / name
    canvas.save(out_path, format="JPEG", quality=88, optimize=True)
    print(f"Baked {out_path.name} ({out_path.stat().st_size // 1024} KB)")


def main() -> None:
    med = (640, 300)
    sm = (300, 300)
    themes = [
        ("day",    "#f0e7cf", None, False),
        ("golden", "#e8cfa4", (0.86, 0.18, 0.65, (212, 116, 56), 0.34), False),
        ("night",  "#14181c", (0.75, 0.22, 0.60, (44, 74, 94), 0.22), True),
    ]
    for key, bg, wash, dark in themes:
        bake_one(f"widget_med_{key}.jpg", med, bg, wash, dark, small=False)
        bake_one(f"widget_sm_{key}.jpg", sm, bg, wash, dark, small=True)


if __name__ == "__main__":
    main()
