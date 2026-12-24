#!/usr/bin/env python3
"""
Generate embedded C headers for the CrowPanel 3.5" (DIS05035H, 480x320):
  - plates.h : 3 pre-baked 480x320 JPEG plates (Day, Golden Hour, Night)
  - fonts.h  : 3 anti-aliased Bahnschrift VLW bitmap fonts (54px, 22px, 16px)

Run whenever artwork or fonts change:
  python generate_assets.py
"""

from __future__ import annotations

import io
import math
import struct
from pathlib import Path
from PIL import Image, ImageChops, ImageDraw, ImageEnhance, ImageFilter, ImageFont

HERE = Path(__file__).resolve().parent
ASSETS = HERE.parent / "tank-hub" / "assets"

TUI_SRC = Image.open(ASSETS / "tui_keulemans_1888.jpg").convert("RGB")
POH_SRC = Image.open(ASSETS / "pohutukawa_hetley_1888.png").convert("RGBA")

FONT_CANDIDATES = [
    Path(r"C:\Windows\Fonts\bahnschrift.ttf"),
    Path("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"),
]


def hex_rgb(h: str) -> tuple[int, int, int]:
    h = h.lstrip("#")
    return int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)


def invert_preserve_hue(img: Image.Image, amount: float = 0.86, sat: float = 1.25) -> Image.Image:
    has_alpha = img.mode == "RGBA"
    alpha = img.getchannel("A") if has_alpha else None
    rgb = img.convert("RGB")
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


def draw_southern_cross(canvas: Image.Image) -> Image.Image:
    w, h = canvas.size
    field = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    draw = ImageDraw.Draw(field)

    for i in range(34):
        s1 = math.sin(i * 127.1 + 311.7) * 43758.5453
        s2 = math.sin(i * 269.5 + 183.3) * 43758.5453
        sx = 220 + (s1 - math.floor(s1)) * 250
        sy = 8 + (s2 - math.floor(s2)) * 165
        a = int(255 * (0.18 + (i % 5) * 0.07))
        r = 0.55 + (i % 3) * 0.25
        draw.ellipse((sx - r, sy - r, sx + r, sy + r), fill=(232, 228, 218, a))

    crux = [
        (356, 26, 1.7, 8,  (255, 214, 174)),  # Gacrux
        (344, 92, 2.0, 10, (220, 238, 255)),  # Acrux
        (325, 51, 1.8, 9,  (214, 234, 255)),  # Mimosa
        (376, 60, 1.3, 6,  (236, 240, 246)),  # Imai
        (363, 72, 0.9, 3,  (252, 224, 196)),  # Epsilon Crucis
    ]
    halo = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    hdraw = ImageDraw.Draw(halo)
    for x, y, _, hr, col in crux:
        hdraw.ellipse((x - hr, y - hr, x + hr, y + hr), fill=(col[0], col[1], col[2], 145))
    halo = halo.filter(ImageFilter.GaussianBlur(radius=3.8))
    out = Image.alpha_composite(canvas.convert("RGBA"), halo)
    out = Image.alpha_composite(out, field)

    core = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    cdraw = ImageDraw.Draw(core)
    for x, y, r, _, _ in crux:
        cdraw.ellipse((x - r, y - r, x + r, y + r), fill=(255, 253, 248, 245))
    return Image.alpha_composite(out, core).convert("RGB")


def _place_rgba(w: int, h: int, img: Image.Image, x: int, y: int) -> Image.Image:
    layer = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    layer.paste(img, (x, y), img)
    return layer


def bake_plate_jpg(bg_hex: str, wash: tuple | None, dark: bool) -> bytes:
    w, h = 480, 320
    canvas = Image.new("RGB", (w, h), hex_rgb(bg_hex))
    if wash:
        cx, cy, rad, col, alpha = wash
        canvas = apply_radial_wash(canvas, cx * w, cy * h, rad * w, col, alpha)
    if dark:
        canvas = draw_southern_cross(canvas)

    # 1. Tūī on left
    tui_h = h
    tui_w = int(round(TUI_SRC.width * (tui_h / TUI_SRC.height)))
    tui = TUI_SRC.resize((tui_w, tui_h), Image.Resampling.LANCZOS)

    mask = Image.new("L", (tui_w, tui_h), 255)
    mpx = mask.load()
    fade_start = int(tui_w * (0.64 if dark else 0.74))
    for x in range(fade_start, tui_w):
        frac = 1.0 - (x - fade_start) / max(1, (tui_w - fade_start))
        val = int(255 * max(0.0, min(1.0, frac)))
        for y in range(tui_h):
            mpx[x, y] = val

    x_off = -8
    if dark:
        tui_dark = invert_preserve_hue(tui, amount=0.88, sat=1.1)
        mask_d = mask.point(lambda p: int(p * 0.34))
        canvas.paste(tui_dark, (x_off, 0), mask_d)
    else:
        bg_crop = canvas.crop((max(0, x_off), 0, min(w, x_off + tui_w), h))
        tui_crop = tui.crop((max(0, -x_off), 0, min(tui_w, w - x_off), h))
        mask_crop = mask.crop((max(0, -x_off), 0, min(tui_w, w - x_off), h))
        mult = ImageChops.multiply(bg_crop, tui_crop)
        canvas.paste(mult, (max(0, x_off), 0), mask_crop)

    # 2. Pōhutukawa overhanging from upper-center
    poh_h = 158
    poh_w = int(round(POH_SRC.width * (poh_h / POH_SRC.height)))
    poh = POH_SRC.resize((poh_w, poh_h), Image.Resampling.LANCZOS)
    poh = poh.rotate(-102, expand=True, resample=Image.Resampling.BICUBIC)
    px_off, py_off = 178, -28

    if dark:
        poh_d = invert_preserve_hue(poh, amount=0.86, sat=1.35)
        r, g, b, a = poh_d.split()
        a = a.point(lambda p: int(p * 0.78))
        poh_d = Image.merge("RGBA", (r, g, b, a))
        canvas = Image.alpha_composite(canvas.convert("RGBA"), _place_rgba(w, h, poh_d, px_off, py_off)).convert("RGB")
    else:
        placed = _place_rgba(w, h, poh, px_off, py_off)
        alpha = placed.getchannel("A").point(lambda p: int(p * 0.94))
        mult = ImageChops.multiply(canvas, placed.convert("RGB"))
        canvas.paste(mult, (0, 0), alpha)

    buf = io.BytesIO()
    canvas.save(buf, format="JPEG", quality=88, optimize=True, subsampling=0)
    return buf.getvalue()


def build_vlw(ttf_path: Path, size_px: int, chars: str, weight: int = 600, width_pct: int = 87) -> bytes:
    """Build a Processing/LovyanGFX/TFT_eSPI v11 .vlw anti-aliased font binary."""
    font = ImageFont.truetype(str(ttf_path), size_px)
    try:
        # Bahnschrift variable font axes: [wght, wdth]
        font.set_variation_by_axes([weight, width_pct])
    except Exception:
        pass

    ascent, descent = font.getmetrics()
    unique_chars = sorted(set(chars), key=ord)

    metrics_entries: list[bytes] = []
    bitmaps: list[bytes] = []

    for ch in unique_chars:
        code = ord(ch)
        adv = int(round(font.getlength(ch)))
        bbox = font.getbbox(ch, anchor="ls")  # baseline-relative (left, top, right, bottom)
        if bbox is None or bbox[2] <= bbox[0] or bbox[3] <= bbox[1]:
            # Whitespace / empty glyph
            metrics_entries.append(struct.pack(">7i", code, 0, 0, adv, 0, 0, 0))
            continue

        left, top, right, bottom = bbox
        gw = right - left
        gh = bottom - top
        img = Image.new("L", (gw, gh), 0)
        d = ImageDraw.Draw(img)
        d.text((-left, -top), ch, fill=255, font=font, anchor="ls")

        # VLW dY = distance from baseline UP to top of bitmap = -top
        # VLW dX = horizontal bearing = left
        metrics_entries.append(struct.pack(">7i", code, gh, gw, adv, -top, left, 0))
        bitmaps.append(img.tobytes())

    header = struct.pack(">6i", len(unique_chars), 11, size_px, 0, ascent, descent)
    return header + b"".join(metrics_entries) + b"".join(bitmaps)


def format_c_array(name: str, data: bytes) -> str:
    hex_bytes = [f"0x{b:02X}" for b in data]
    lines = [f"const uint8_t {name}[] PROGMEM = {{"]
    for i in range(0, len(hex_bytes), 16):
        lines.append("  " + ", ".join(hex_bytes[i:i + 16]) + ",")
    lines.append("};")
    lines.append(f"const uint32_t {name}_LEN = {len(data)};\n")
    return "\n".join(lines)


def main() -> None:
    # 1. Generate plates.h
    day_jpg = bake_plate_jpg("#f0e7cf", None, dark=False)
    golden_jpg = bake_plate_jpg("#e8cfa4", (0.86, 0.18, 0.62, (212, 116, 56), 0.36), dark=False)
    night_jpg = bake_plate_jpg("#14181c", (0.75, 0.22, 0.60, (44, 74, 94), 0.22), dark=True)

    plates_h = (
        "// Auto-generated by generate_assets.py — do not edit by hand.\n"
        "#pragma once\n"
        "#include <Arduino.h>\n\n"
        + format_c_array("PLATE_DAY_JPG", day_jpg)
        + format_c_array("PLATE_GOLDEN_JPG", golden_jpg)
        + format_c_array("PLATE_NIGHT_JPG", night_jpg)
    )
    (HERE / "plates.h").write_text(plates_h, encoding="utf-8")
    print(f"Wrote plates.h: day={len(day_jpg)//1024}KB golden={len(golden_jpg)//1024}KB night={len(night_jpg)//1024}KB")

    # 2. Generate fonts.h (Bahnschrift SemiCondensed)
    ttf = next((p for p in FONT_CANDIDATES if p.is_file()), None)
    if ttf is None:
        raise FileNotFoundError("Could not find bahnschrift.ttf")

    f54 = build_vlw(ttf, 54, "0123456789%- ", weight=600, width_pct=87)
    f22 = build_vlw(ttf, 22, "0123456789°-. ", weight=600, width_pct=87)
    f16 = build_vlw(ttf, 16, "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz ,.%-°:/", weight=500, width_pct=87)

    fonts_h = (
        "// Auto-generated by generate_assets.py — Bahnschrift SemiCondensed VLW fonts.\n"
        "#pragma once\n"
        "#include <Arduino.h>\n\n"
        + format_c_array("FONT_DIN_54", f54)
        + format_c_array("FONT_DIN_22", f22)
        + format_c_array("FONT_DIN_16", f16)
    )
    (HERE / "fonts.h").write_text(fonts_h, encoding="utf-8")
    print(f"Wrote fonts.h: 54px={len(f54)//1024}KB 22px={len(f22)//1024}KB 16px={len(f16)//1024}KB")


if __name__ == "__main__":
    main()
