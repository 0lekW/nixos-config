# webwall

A tiny purpose-built **live web wallpaper** for Hyprland / wlroots.

It puts a `WebKitWebView` on a `wlr-layer-shell` **background** surface pinned to a
single output. Because it only ever attaches to the output you name, it coexists
with `hyprpaper` (or anything else) on your other monitors — there is nothing to
break there.

Built for the "PlayStation 3 Theme" Wallpaper Engine wallpaper (a `type: web`
three.js ribbon) exported from Steam, but it will host any local HTML file or URL.

## Files

- `webwall.py`   — the program (~90 lines: GTK4 + gtk4-layer-shell + WebKit 6).
- `shell.nix`    — pinned Nix environment (pygobject, gtk4, gtk4-layer-shell, webkitgtk_6_0).
- `run.sh`       — launcher: resolves `libgtk4-layer-shell.so` and starts it in the nix-shell.
- `wallpaper/`   — a self-contained copy of the exported wallpaper, with `three.js`
                   vendored locally (`js/three.min.js`) so it works offline.
                   The original `../tempWallpaperThing/` is left untouched.

## Run it

    ./run.sh                              # bundled wallpaper on DP-2 (default)
    ./run.sh wallpaper/index.html -o DP-3 # any HTML file / URL, any output

## Autostart (Lua config)

Add this inside the `hl.on("hyprland.start", ...)` block in `../hyprland.lua`:

    hl.exec_cmd("/home/alex/.config/hypr/webwall/run.sh")

Optionally, stop `hyprpaper` from also painting DP-2 so it doesn't draw underneath —
in `../hyprpaper.conf`, keep only the DP-3 lines. (Trade-off: if webwall ever fails
to start, DP-2 would be blank instead of showing the fallback image.)

## Performance: the `GSK_RENDERER=ngl` fix (important)

On GTK 4.22 the default GSK renderer is **Vulkan**, which hits a slow path when
compositing WebKit's accelerated **WebGL** content onto a **layer-shell** surface —
pinned at ~12 fps *regardless of resolution* (measured the same at 5K and at 720p),
and especially bad on **NVIDIA**. The OpenGL renderer (`ngl`) composites it at a
full vsync-locked 60 fps.

Measured on an RTX 3070, this wallpaper on DP-2:

| Renderer / surface        | FPS |
|---------------------------|-----|
| Vulkan (default), layer   | ~12 |
| Vulkan, *normal window*   | ~62 |
| **ngl, layer**            | ~62 (even at 5K) |

`webwall.py` sets `GSK_RENDERER=ngl` via `os.environ.setdefault` before importing
GTK, so this is handled automatically. Export `GSK_RENDERER` yourself to override.

`--max-dpr` therefore isn't needed for performance here (the 3070 does 5K@60), but
it's still useful to avoid *wasting* GPU: your panel is 4K but GTK rounds the 1.5x
monitor scale to a 2x buffer, so it renders 5120x2880 and downscales. `--max-dpr 1.5`
renders exactly at native 4K (3840x2160) with no visible difference.

## Notes / gotchas

- **`LD_PRELOAD` is required.** gtk4-layer-shell must load before `libwayland-client`
  or the window silently falls back to a normal toplevel. `run.sh` handles this.
- `run.sh` shells out to `nix-instantiate`/`nix-shell` on each launch (a few seconds
  at login). It relies on `NIX_PATH` being set in the session (it is, by default).
- It's a *live* page: the animation runs continuously and uses a little GPU. Fine for
  this lightweight shader; heavier web wallpapers will cost more.
