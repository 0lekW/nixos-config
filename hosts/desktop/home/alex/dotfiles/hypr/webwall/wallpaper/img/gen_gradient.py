#!/usr/bin/env python3
"""Bake the #container gradient (rgb(44,44,44) -> black, top to bottom) as an
8-bit PNG with *triangular* dithering applied before quantisation.

Doing the dither at generation time, from a high-precision source, is the correct
fix for 8-bit banding: each pixel is rounded up or down probabilistically by its
fractional value, so the ~1-level steps become an invisible stipple instead of
hard rows. No post-hoc overlay can match this.
"""
import numpy as np
from PIL import Image

W = H = 2560                      # matches #container (100vmax) in CSS px
rng = np.random.default_rng(1)

t = np.arange(H, dtype=np.float64) / (H - 1)   # 0 at top -> 1 at bottom
base = (44.0 * (1.0 - t))[:, None]             # vertical gradient 44 -> 0
base = np.broadcast_to(base, (H, W))

# Triangular Probability Density Function dither, +/- ~1.2 LSB peak.
tri = (rng.random((H, W)) + rng.random((H, W)) - 1.0) * 1.2

out = np.clip(np.round(base + tri), 0, 255).astype(np.uint8)
Image.fromarray(out, "L").save("/home/alex/.config/hypr/webwall/wallpaper/img/gradient.png")
print("wrote gradient.png", out.shape, "top", int(out[0].mean()), "bottom", int(out[-1].mean()))
