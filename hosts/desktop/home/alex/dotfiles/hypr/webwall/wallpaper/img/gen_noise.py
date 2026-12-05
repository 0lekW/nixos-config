#!/usr/bin/env python3
"""Generate a seamlessly-tileable blue-noise PNG for gradient dithering.

Blue noise = white noise with its low frequencies removed. Doing the high-pass
in the FFT domain makes the result wrap seamlessly, so it tiles with no visible
seams. Used at low opacity it dithers 8-bit gradient banding with far less
perceptible grain than fractal/value noise.
"""
import numpy as np
from PIL import Image

N = 128
rng = np.random.default_rng(7)
white = rng.standard_normal((N, N))

# Radial high-pass mask in frequency space.
fy = np.fft.fftfreq(N)[:, None]
fx = np.fft.fftfreq(N)[None, :]
r = np.sqrt(fx ** 2 + fy ** 2)
mask = r / r.max()          # 0 at DC, ->1 at high freq
mask = mask ** 1.5          # push energy further toward highs

blue = np.fft.ifft2(np.fft.fft2(white) * mask).real

# Normalise to full 0..255, mean ~128 so it dithers symmetrically.
blue -= blue.mean()
blue /= blue.std()
blue = np.clip(blue * 48 + 128, 0, 255).astype(np.uint8)

Image.fromarray(blue, "L").save("/home/alex/.config/hypr/webwall/wallpaper/img/noise.png")
print("wrote noise.png", blue.shape, "mean", int(blue.mean()))
