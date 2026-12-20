#!/usr/bin/env python3
"""
tank-tui — Terminal monitor for the mhrLab rainwater tank system.

Talks to tank-hub (default http://127.0.0.1:8085) for unified tank, weather,
and WiFi diagnostics. Uses pure Python 3 stdlib + 24-bit ANSI colors and
strict column-width padding so every box border lines up cleanly.

Usage:
  tank-tui [--url http://192.168.0.200:8085] [--once]
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import time
import urllib.request
from typing import Any

# ---------------------------------------------------------------------------
# 24-bit ANSI helpers (strictly single-width glyphs, exact padding)
# ---------------------------------------------------------------------------

RST = "\x1b[0m"
BOLD = "\x1b[1m"


def fg(hex_col: str, bold: bool = False) -> str:
    h = hex_col.lstrip("#")
    r, g, b = int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)
    prefix = BOLD if bold else ""
    return f"{prefix}\x1b[38;2;{r};{g};{b}m"


C_BORDER = fg("#5B6770")
C_TITLE = fg("#EFE8DC", bold=True)
C_SAND = fg("#B59B78")
C_SAND_DK = fg("#8F785A")
C_MUTED = fg("#9BA6AC")
C_DIM = fg("#4E5A62")
C_TEXT = fg("#EFE8DC")
C_TEXT_B = fg("#EFE8DC", bold=True)
C_SUB = fg("#D2DADF")
C_WATER = fg("#5EA3B5")
C_WATER_DK = fg("#457C8F")
C_EMPTY = fg("#2D383F")
C_RED = fg("#E54B50")
C_RED_B = fg("#E54B50", bold=True)
C_GREEN = fg("#65B891")
C_LEAF = fg("#394D40")
C_LEAF_LT = fg("#526A59")
C_BARK = fg("#705845")
C_RANGI_1 = fg("#6A7882")
C_RANGI_2 = fg("#54626C")
C_RANGI_3 = fg("#435059")

LEFT_W = 42
RIGHT_W = 27
INNER_W = LEFT_W + 1 + RIGHT_W  # 70 chars between outer borders (72 total)

Seg = tuple[str, str]  # (ansi_prefix, plain_text)


def render_cell(segs: list[Seg], width: int) -> str:
    """Render colored segments padded/clipped to an exact visible column width."""
    out: list[str] = []
    used = 0
    for col, txt in segs:
        if used >= width:
            break
        remain = width - used
        piece = txt[:remain]
        if col:
            out.append(f"{col}{piece}{RST}")
        else:
            out.append(piece)
        used += len(piece)
    if used < width:
        out.append(" " * (width - used))
    return "".join(out)


def border_row(segs: list[Seg]) -> str:
    return f"{C_BORDER}│{RST}{render_cell(segs, INNER_W)}{C_BORDER}│{RST}"


def split_row(left: list[Seg], right: list[Seg]) -> str:
    return (
        f"{C_BORDER}│{RST}"
        f"{render_cell(left, LEFT_W)}"
        f"{C_BORDER}│{RST}"
        f"{render_cell(right, RIGHT_W)}"
        f"{C_BORDER}│{RST}"
    )


def split_right_rule(left: list[Seg]) -> str:
    return (
        f"{C_BORDER}│{RST}"
        f"{render_cell(left, LEFT_W)}"
        f"{C_BORDER}├{'─' * RIGHT_W}┤{RST}"
    )


def fmt_uptime(seconds: int | None) -> str:
    if seconds is None or seconds < 0:
        return "--"
    days, rem = divmod(int(seconds), 86400)
    hours, rem = divmod(rem, 3600)
    mins, _ = divmod(rem, 60)
    if days > 0:
        return f"{days}d {hours:02d}h"
    if hours > 0:
        return f"{hours}h {mins:02d}m"
    return f"{mins}m"


def signal_bars(rssi: int) -> list[Seg]:
    if rssi == 0:
        return [(C_DIM, "----")]
    bars = 4 if rssi >= -60 else (3 if rssi >= -67 else (2 if rssi >= -75 else 1))
    glyphs = "▂▄▆█"
    lit = glyphs[:bars]
    unlit = glyphs[bars:]
    col = C_GREEN if bars >= 3 else (C_SAND if bars == 2 else C_RED)
    out: list[Seg] = [(col, lit)]
    if unlit:
        out.append((C_DIM, unlit))
    return out


# ---------------------------------------------------------------------------
# HTTP client
# ---------------------------------------------------------------------------

def fetch_json(url: str, timeout: float = 4.0) -> dict[str, Any] | None:
    try:
        req = urllib.request.Request(url, headers={"Accept": "application/json", "User-Agent": "tank-tui/1.0"})
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except Exception:
        return None


# ---------------------------------------------------------------------------
# View renderers
# ---------------------------------------------------------------------------

def build_header() -> list[str]:
    title_left = " RAINWATER MONITOR "
    title_right = " mhrLab · tank-sensor "
    dashes = INNER_W - 1 - len(title_left) - len(title_right) - 1
    top = (
        f"{C_BORDER}┌─{RST}"
        f"{C_TITLE}{title_left}{RST}"
        f"{C_BORDER}{'─' * max(1, dashes)}{RST}"
        f"{C_SAND}{title_right}{RST}"
        f"{C_BORDER}─┐{RST}"
    )

    # Rangitoto + Pōhutukawa cliff banner (all strictly single-width glyphs)
    banner = [
        border_row([
            ("", " " * 56),
            (C_LEAF, "__"), (C_RED, "*"), (C_LEAF, "_"), (C_RED, "+"), (C_LEAF, "__"),
            (C_SAND, "▓▓▓▓▓▓▓"),
        ]),
        border_row([
            ("", " " * 14), (C_RANGI_1, "_.-^-."),
            ("", " " * 31),
            (C_LEAF_LT, "_"), (C_RED, "*"), (C_LEAF_LT, "_"), (C_BARK, "/----"), (C_LEAF, "~~"),
            (C_SAND, "▓▓▓▓▓▓▓▓▓"),
        ]),
        border_row([
            ("", " " * 9), (C_RANGI_2, "_.-''      ''-._"),
            ("", " " * 29),
            (C_RED, "*"), ("", "  "), (C_BARK, "\\"), ("", "  "), (C_RED, "*"), ("", "  "),
            (C_SAND, "▓▓▓▓▓▓▓▓"),
        ]),
        border_row([
            ("", " " * 3), (C_RANGI_3, "___.-'   RANGITOTO    '-.___"),
            ("", " " * 30),
            (C_SAND, "▓▓▓▓▓▓▓▓▓"),
        ]),
        border_row([
            (C_WATER_DK, "~" * 61),
            (C_SAND_DK, "▓▓▓▓▓▓▓▓▓"),
        ]),
    ]
    return [top, *banner]


def build_main_view(state: dict[str, Any] | None, wifi: dict[str, Any] | None, status_msg: str) -> str:
    lines = build_header()
    lines.append(f"{C_BORDER}├{'─' * LEFT_W}┬{'─' * RIGHT_W}┤{RST}")

    if state is None:
        lines.append(split_row([(C_RED_B, "  Unable to reach tank-hub")], [(C_MUTED, "  retrying...")]))
        lines.append(f"{C_BORDER}├{'─' * LEFT_W}┴{'─' * RIGHT_W}┤{RST}")
        lines.append(border_row([
            ("", " "), (C_RED, "[r]"), (C_MUTED, " refresh   "),
            (C_RED, "[q]"), (C_MUTED, " quit"),
        ]))
        lines.append(f"{C_BORDER}└{'─' * INNER_W}┘{RST}")
        return "\n".join(lines)

    t = state.get("tank", {})
    w = state.get("weather", {})
    sc = state.get("scene", {})

    online = bool(t.get("online", False))
    ok = bool(t.get("sensor_ok", False))
    pct = float(t.get("percent", 0.0)) if ok else 0.0
    litres = int(t.get("litres", 0)) if ok else 0
    cap = int(t.get("capacity_l", 11984))
    per_tank = int(t.get("litres_per_tank", 0)) if ok else 0
    depth = float(t.get("depth_m", 0.0)) if ok else 0.0
    volts = float(t.get("volts", 0.0))
    raw = float(t.get("raw", 0.0))
    rssi = int(t.get("rssi_dbm", 0))
    uptime_s = int(t.get("uptime_s", 0))

    is_low = ok and pct <= 20.0
    water_col = C_RED if is_low else C_WATER

    # Progress bar (34 chars)
    bar_w = 34
    filled = max(0, min(bar_w, round((pct / 100.0) * bar_w)))
    bar_segs: list[Seg] = [("", "  "), (water_col, "█" * filled), (C_EMPTY, "░" * (bar_w - filled))]

    pct_str = f"{pct:5.1f}%" if ok else " FAULT"
    lit_str = f"{litres:,} / {cap:,} L" if ok else "OUT OF RANGE"

    # Weather strings
    temp_str = f"{w['temp_c']:>2}°C" if w.get("ok") and w.get("temp_c") is not None else "--°C"
    w_label = str(w.get("label", "--")) if w.get("ok") else "Unavailable"
    wind_str = f"{w.get('wind_dir', '')} {w.get('wind_kt', '--')} kt".strip() if w.get("ok") else "--"
    rain_val = float(w.get("rain_24h_mm", 0.0)) if w.get("ok") else 0.0
    rain_str = f"{rain_val:.1f} mm" if w.get("ok") else "--"

    # Tank cutaway (6 rows tall, 11 chars wide inside each tank)
    tank_rows = 6
    filled_rows = round((pct / 100.0) * tank_rows)

    def tank_fill_seg(row_idx: int) -> Seg:
        from_bottom = tank_rows - row_idx
        if from_bottom <= filled_rows and filled_rows > 0:
            glyph = "▀" * 11 if from_bottom == filled_rows else "▓" * 11
            return (water_col, glyph)
        return (C_EMPTY, "·" * 11)

    # Row 1: Total level | WEATHER header
    lines.append(split_row(
        [
            (C_MUTED, "  TOTAL LEVEL  "),
            (C_TEXT_B if ok else C_RED_B, pct_str),
            ("", "  "),
            (C_SAND, lit_str),
        ],
        [(C_MUTED, "  WEATHER  "), (C_DIM, sc.get("local_time", ""))],
    ))

    # Row 2: Progress bar | Temp & condition
    lines.append(split_row(
        bar_segs,
        [("", "  "), (C_TEXT_B, temp_str), ("", "  "), (C_SUB, w_label)],
    ))

    # Row 3: Blank | Wind
    lines.append(split_row(
        [],
        [(C_MUTED, "  Wind: "), (C_SUB, wind_str)],
    ))

    # Row 4: Tank labels | Rain
    lines.append(split_row(
        [(C_MUTED, "   TANK 1          TANK 2      DEPTH")],
        [(C_MUTED, "  Rain: "), (C_WATER, rain_str)],
    ))

    # Row 5: Tank tops + depth | Right divider
    lines.append(split_right_rule([
        (C_BORDER, "  ┌───────────┐   ┌───────────┐ "),
        (C_TEXT, f"{depth:.3f} m"),
    ]))

    # Sensor/WiFi diagnostics for right pane
    if not online:
        status_seg = [(C_RED_B, "  ! OFFLINE")]
    elif not ok:
        status_seg = [(C_RED_B, f"  ! FAULT ({volts:.2f}V)")]
    else:
        status_seg = [(C_GREEN, "  * SENSOR OK")]

    drops = wifi.get("disconnects", 0) if wifi and wifi.get("online", True) else None
    drops_str = f" · {drops} drops" if drops is not None else ""
    ip_str = str(wifi.get("ip", "--")) if wifi else "--"
    qual = str(wifi.get("quality", "")) if wifi else ""

    # Tank cutaway rows 0..5
    lines.append(split_row(
        [
            (C_BORDER, "  │"), tank_fill_seg(0), (C_BORDER, "│   │"), tank_fill_seg(0), (C_BORDER, "│ "),
            (C_DIM, "max 2.64"),
        ],
        [(C_MUTED, "  SENSOR & WIFI")],
    ))
    lines.append(split_row(
        [(C_BORDER, "  │"), tank_fill_seg(1), (C_BORDER, "│   │"), tank_fill_seg(1), (C_BORDER, "│")],
        status_seg,
    ))
    lines.append(split_row(
        [
            (C_BORDER, "  │"), tank_fill_seg(2), (C_BORDER, "│   │"), tank_fill_seg(2), (C_BORDER, "│ "),
            (C_MUTED, "PER TANK"),
        ],
        [(C_MUTED, "  ADC:  "), (C_SUB, f"{volts:.3f}V ({raw:.0f})")],
    ))
    lines.append(split_row(
        [
            (C_BORDER, "  │"), tank_fill_seg(3), (C_BORDER, "│═╦═│"), tank_fill_seg(3), (C_BORDER, "│ "),
            (C_TEXT, f"{per_tank:,} L"),
        ],
        [(C_MUTED, "  RSSI: "), (C_SUB, f"{rssi} dBm "), *signal_bars(rssi), (C_MUTED, f" {qual}")],
    ))
    lines.append(split_row(
        [(C_BORDER, "  │"), tank_fill_seg(4), (C_BORDER, "│ ║ │"), tank_fill_seg(4), (C_BORDER, "│")],
        [(C_MUTED, "  Up:   "), (C_SUB, f"{fmt_uptime(uptime_s)}{drops_str}")],
    ))
    lines.append(split_row(
        [(C_BORDER, "  │"), tank_fill_seg(5), (C_BORDER, "│ ║ │"), tank_fill_seg(5), (C_BORDER, "│")],
        [(C_MUTED, "  IP:   "), (C_SUB, ip_str)],
    ))
    lines.append(split_row(
        [(C_BORDER, "  └───────────┘   └───────────┘")],
        [(C_DIM, f"  {status_msg}") if status_msg else ("", "")],
    ))

    # Footer
    lines.append(f"{C_BORDER}├{'─' * LEFT_W}┴{'─' * RIGHT_W}┤{RST}")
    lines.append(border_row([
        ("", " "), (C_RED, "[r]"), (C_MUTED, " refresh   "),
        (C_RED, "[w]"), (C_MUTED, " wifi detail   "),
        (C_RED, "[q]"), (C_MUTED, " quit"),
    ]))
    lines.append(f"{C_BORDER}└{'─' * INNER_W}┘{RST}")
    return "\n".join(lines)


def build_wifi_view(wifi: dict[str, Any] | None) -> str:
    lines = build_header()
    lines.append(f"{C_BORDER}├{'─' * INNER_W}┤{RST}")
    lines.append(border_row([(C_TITLE, "  WIFI DIAGNOSTICS  "), (C_MUTED, "(/api/wifi)")]))
    lines.append(border_row([]))

    if not wifi or not wifi.get("online", False):
        lines.append(border_row([(C_RED_B, "  No WiFi diagnostics available from tank-hub")]))
    else:
        rssi = int(wifi.get("rssi_dbm", 0))
        rows: list[list[Seg]] = [
            [(C_MUTED, "  Signal:     "), (C_TEXT_B, f"{rssi} dBm  "), *signal_bars(rssi), (C_SUB, f"  ({wifi.get('quality', '--')})")],
            [(C_MUTED, "  Range:      "), (C_SUB, f"avg {wifi.get('rssi_avg_dbm', '--')}  |  best {wifi.get('rssi_best_dbm', '--')}  |  worst {wifi.get('rssi_worst_dbm', '--')} dBm")],
            [(C_MUTED, "  Network:    "), (C_SUB, f"{wifi.get('ssid', '--')}  (ch {wifi.get('channel', '--')})")],
            [(C_MUTED, "  Addresses:  "), (C_SUB, f"IP {wifi.get('ip', '--')}  |  MAC {wifi.get('mac', '--')}")],
            [(C_MUTED, "  Stability:  "), (C_SUB, f"connected {fmt_uptime(wifi.get('connected_for_s'))}  |  disconnects {wifi.get('disconnects', 0)} (last code {wifi.get('last_disconnect_reason', 0)})")],
            [(C_MUTED, "  Board:      "), (C_SUB, f"uptime {fmt_uptime(wifi.get('uptime_s'))}  |  free heap {wifi.get('free_heap', '--')} B")],
            [(C_MUTED, "  Last reset: "), (C_SUB, str(wifi.get("reset_reason", "--")))],
        ]
        for r in rows:
            lines.append(border_row(r))

    lines.append(border_row([]))
    lines.append(f"{C_BORDER}├{'─' * INNER_W}┤{RST}")
    lines.append(border_row([
        ("", " "), (C_RED, "[w]"), (C_MUTED, " back to tank   "),
        (C_RED, "[r]"), (C_MUTED, " refresh   "),
        (C_RED, "[q]"), (C_MUTED, " quit"),
    ]))
    lines.append(f"{C_BORDER}└{'─' * INNER_W}┘{RST}")
    return "\n".join(lines)


# ---------------------------------------------------------------------------
# Interactive terminal loop (POSIX termios / fallback --once)
# ---------------------------------------------------------------------------

def run_interactive(base_url: str, refresh_s: float) -> None:
    import select
    import termios
    import tty

    fd = sys.stdin.fileno()
    old_settings = termios.tcgetattr(fd)
    view = "main"
    state = fetch_json(f"{base_url}/api/state")
    wifi = fetch_json(f"{base_url}/api/wifi")
    last_fetch = time.monotonic()
    status_msg = ""

    def draw() -> None:
        frame = build_main_view(state, wifi, status_msg) if view == "main" else build_wifi_view(wifi)
        sys.stdout.write("\x1b[H\x1b[2J" + frame + "\n")
        sys.stdout.flush()

    try:
        tty.setcbreak(fd)
        sys.stdout.write("\x1b[?1049h\x1b[?25l")  # alternate screen + hide cursor
        draw()

        while True:
            now = time.monotonic()
            if now - last_fetch >= refresh_s:
                state = fetch_json(f"{base_url}/api/state")
                wifi = fetch_json(f"{base_url}/api/wifi")
                last_fetch = now
                status_msg = ""
                draw()

            ready, _, _ = select.select([sys.stdin], [], [], 0.25)
            if ready:
                ch = sys.stdin.read(1).lower()
                if ch in ("q", "\x03"):  # q or Ctrl-C
                    break
                if ch == "r":
                    status_msg = "refreshing..."
                    draw()
                    state = fetch_json(f"{base_url}/api/state")
                    wifi = fetch_json(f"{base_url}/api/wifi")
                    last_fetch = time.monotonic()
                    status_msg = "updated"
                    draw()
                elif ch == "w":
                    view = "wifi" if view == "main" else "main"
                    draw()
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, old_settings)
        sys.stdout.write("\x1b[?25h\x1b[?1049l")  # show cursor + restore screen
        sys.stdout.flush()


def main() -> None:
    parser = argparse.ArgumentParser(description="mhrLab rainwater tank TUI")
    parser.add_argument(
        "--url",
        default=os.environ.get("TANK_HUB_URL", "http://127.0.0.1:8085"),
        help="tank-hub base URL (default: http://127.0.0.1:8085)",
    )
    parser.add_argument("--refresh", type=float, default=10.0, help="Auto-refresh interval in seconds")
    parser.add_argument("--once", action="store_true", help="Render one frame to stdout and exit")
    parser.add_argument("--wifi", action="store_true", help="With --once, show the WiFi diagnostics view")
    args = parser.parse_args()

    base = args.url.rstrip("/")

    if args.once or not sys.stdin.isatty() or os.name == "nt":
        state = fetch_json(f"{base}/api/state")
        wifi = fetch_json(f"{base}/api/wifi")
        print(build_wifi_view(wifi) if args.wifi else build_main_view(state, wifi, ""))
        return

    run_interactive(base, args.refresh)


if __name__ == "__main__":
    main()
