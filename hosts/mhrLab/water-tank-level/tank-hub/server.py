#!/usr/bin/env python3
"""
tank-hub — Read-only backend for the mhrLab rainwater tank sensor.

Polls the ESP8266 sensor (GET /api/level and /api/wifi) plus Open-Meteo for
local weather and sunrise/sunset, caches everything in memory, and serves:

  GET /api/state            Unified JSON for CrowPanel, iPhone, Glance, TUI or any other frontend
  GET /api/wifi             Cached ESP8266 WiFi diagnostics
  GET /metrics              Prometheus exposition format
  GET /healthz              Simple health check
  GET /                     Mobile PWA view
  GET /widget/glance        Embeddable Glance widget view
  GET /manifest.webmanifest PWA manifest
  GET /assets/<name>        Static 1888 botanical/bird artwork

Intentionally read-only: POST /api/settings on the ESP8266 is never proxied.
"""

from __future__ import annotations

import json
import logging
import os
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timedelta
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

logging.basicConfig(
    level=os.environ.get("LOG_LEVEL", "INFO").upper(),
    format="%(asctime)s [%(levelname)s] %(message)s",
)
log = logging.getLogger("tank-hub")

# ---------------------------------------------------------------------------
# Configuration (via environment variables)
# ---------------------------------------------------------------------------

BIND_HOST = os.environ.get("TANK_BIND_HOST", "0.0.0.0")
BIND_PORT = int(os.environ.get("TANK_BIND_PORT", "8085"))

SENSOR_URL = os.environ.get("TANK_SENSOR_URL", "http://tank-sensor.local").rstrip("/")
SENSOR_POLL_S = int(os.environ.get("TANK_SENSOR_POLL_S", "15"))
WIFI_POLL_S = int(os.environ.get("TANK_WIFI_POLL_S", "60"))
STALE_AFTER_S = int(os.environ.get("TANK_STALE_AFTER_S", "90"))

# Default coordinates: Auckland North Shore / Rangitoto coast
WEATHER_LAT = float(os.environ.get("WEATHER_LAT", "-36.77"))
WEATHER_LON = float(os.environ.get("WEATHER_LON", "174.77"))
WEATHER_POLL_S = int(os.environ.get("WEATHER_POLL_S", "600"))
WINDY_THRESHOLD_KT = float(os.environ.get("WINDY_THRESHOLD_KT", "15.0"))

TZ_NAME = os.environ.get("TZ", "Pacific/Auckland")
TZ = ZoneInfo(TZ_NAME)

# Optional demo mode for local UI testing without the ESP8266 on the network
DEMO_MODE = os.environ.get("TANK_DEMO", "0").lower() in ("1", "true", "yes")

BASE_DIR = Path(__file__).resolve().parent
ASSETS_DIR = BASE_DIR / "assets"
STATIC_DIR = BASE_DIR / "static"
WIDGET_JS_PATH = Path(os.environ.get("TANK_WIDGET_JS", str(BASE_DIR.parent / "iphone-widget" / "water-tank.js")))

USER_AGENT = "mhrLab-tank-hub/1.0"

COMPASS_8 = ("N", "NE", "E", "SE", "S", "SW", "W", "NW")

# WMO weather interpretation codes -> (condition, label)
# condition is one of the four UI states: "fine", "cloudy", "rain", "wind"
def classify_weather(wmo_code: int, wind_kt: float, precip_mm: float) -> tuple[str, str]:
    rain_codes = {
        51, 53, 55, 56, 57,  # drizzle
        61, 63, 65, 66, 67,  # rain
        71, 73, 75, 77,      # snow/sleet
        80, 81, 82, 85, 86,  # showers
        95, 96, 99,          # thunderstorm
    }
    if wmo_code in rain_codes or precip_mm >= 0.2:
        if wmo_code in (95, 96, 99):
            return "rain", "Storm"
        if wmo_code in (80, 81, 82):
            return "rain", "Showers"
        return "rain", "Rain"

    if wind_kt >= WINDY_THRESHOLD_KT:
        return "wind", "Windy"

    if wmo_code in (3, 45, 48):
        return "cloudy", "Overcast"
    if wmo_code == 2:
        return "cloudy", "Cloudy"
    return "fine", "Fine"


def deg_to_compass(deg: float | None) -> str:
    if deg is None:
        return ""
    idx = int(((deg % 360) + 22.5) // 45) % 8
    return COMPASS_8[idx]


def compute_time_of_day(now: datetime, sunrise_iso: str | None, sunset_iso: str | None) -> tuple[str, bool]:
    """Return (time_of_day, is_day) where time_of_day is 'day' | 'golden' | 'night'."""
    if sunrise_iso and sunset_iso:
        try:
            sr = datetime.fromisoformat(sunrise_iso).replace(tzinfo=TZ)
            ss = datetime.fromisoformat(sunset_iso).replace(tzinfo=TZ)
            golden_am_start = sr - timedelta(minutes=20)
            golden_am_end = sr + timedelta(minutes=45)
            golden_pm_start = ss - timedelta(minutes=60)
            golden_pm_end = ss + timedelta(minutes=25)

            if golden_am_start <= now <= golden_am_end or golden_pm_start <= now <= golden_pm_end:
                return "golden", sr <= now <= ss
            if sr <= now <= ss:
                return "day", True
            return "night", False
        except ValueError:
            pass

    # Fallback if sunrise/sunset hasn't loaded yet
    h = now.hour
    if 6 <= h < 7 or 18 <= h < 20:
        return "golden", True
    if 7 <= h < 18:
        return "day", True
    return "night", False


# ---------------------------------------------------------------------------
# Shared in-memory cache
# ---------------------------------------------------------------------------

class HubState:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self.tank_raw: dict[str, Any] | None = None
        self.tank_updated_mono: float | None = None
        self.tank_error: str | None = None

        self.wifi_raw: dict[str, Any] | None = None
        self.wifi_updated_mono: float | None = None

        self.weather: dict[str, Any] = {
            "ok": False,
            "temp_c": None,
            "condition": "fine",
            "label": "Fine",
            "wind_kt": None,
            "wind_dir": "",
            "rain_24h_mm": 0.0,
            "wmo_code": None,
        }
        self.sunrise: str | None = None
        self.sunset: str | None = None
        self.weather_updated_mono: float | None = None

    def set_tank(self, data: dict[str, Any]) -> None:
        with self._lock:
            self.tank_raw = data
            self.tank_updated_mono = time.monotonic()
            self.tank_error = None

    def set_tank_error(self, err: str) -> None:
        with self._lock:
            self.tank_error = err

    def set_wifi(self, data: dict[str, Any]) -> None:
        with self._lock:
            self.wifi_raw = data
            self.wifi_updated_mono = time.monotonic()

    def set_weather(self, weather: dict[str, Any], sunrise: str | None, sunset: str | None) -> None:
        with self._lock:
            self.weather = weather
            self.sunrise = sunrise
            self.sunset = sunset
            self.weather_updated_mono = time.monotonic()

    def snapshot(self) -> dict[str, Any]:
        now_dt = datetime.now(TZ)
        now_mono = time.monotonic()

        with self._lock:
            if DEMO_MODE:
                tank = {
                    "online": True,
                    "sensor_ok": True,
                    "percent": 62.0,
                    "litres": 7430,
                    "capacity_l": 11984,
                    "depth_m": 1.637,
                    "tank_count": 2,
                    "litres_per_tank": 3715,
                    "volts": 1.080,
                    "raw": 334.8,
                    "rssi_dbm": -68,
                    "uptime_s": int(now_mono),
                    "age_s": 0,
                }
            elif self.tank_raw is not None and self.tank_updated_mono is not None:
                age_s = max(0, int(now_mono - self.tank_updated_mono))
                online = age_s <= STALE_AFTER_S
                tank = {
                    "online": online,
                    "sensor_ok": bool(self.tank_raw.get("sensor_ok", False)) and online,
                    "percent": round(float(self.tank_raw.get("percent", 0.0)), 1),
                    "litres": int(round(float(self.tank_raw.get("litres", 0)))),
                    "capacity_l": int(round(float(self.tank_raw.get("capacity_l", 11984)))),
                    "depth_m": round(float(self.tank_raw.get("depth_m", 0.0)), 3),
                    "tank_count": int(self.tank_raw.get("tank_count", 2)),
                    "litres_per_tank": int(round(float(self.tank_raw.get("litres_per_tank", 0)))),
                    "volts": round(float(self.tank_raw.get("volts", 0.0)), 3),
                    "raw": round(float(self.tank_raw.get("raw", 0.0)), 1),
                    "rssi_dbm": int(self.tank_raw.get("rssi_dbm", 0)),
                    "uptime_s": int(self.tank_raw.get("uptime_s", 0)),
                    "age_s": age_s,
                }
            else:
                tank = {
                    "online": False,
                    "sensor_ok": False,
                    "percent": 0.0,
                    "litres": 0,
                    "capacity_l": 11984,
                    "depth_m": 0.0,
                    "tank_count": 2,
                    "litres_per_tank": 0,
                    "volts": 0.0,
                    "raw": 0.0,
                    "rssi_dbm": 0,
                    "uptime_s": 0,
                    "age_s": None,
                    "error": self.tank_error or "waiting for first reading",
                }

            weather = dict(self.weather)
            sunrise = self.sunrise
            sunset = self.sunset

        tod, is_day = compute_time_of_day(now_dt, sunrise, sunset)
        return {
            "tank": tank,
            "weather": weather,
            "scene": {
                "time_of_day": tod,
                "is_day": is_day,
                "sunrise": sunrise,
                "sunset": sunset,
                "local_time": now_dt.strftime("%H:%M"),
            },
            "demo": DEMO_MODE,
        }

    def wifi_snapshot(self) -> dict[str, Any]:
        with self._lock:
            if DEMO_MODE:
                return {
                    "online": True,
                    "rssi_dbm": -68,
                    "quality": "good",
                    "bars": 3,
                    "rssi_avg_dbm": -69.1,
                    "rssi_best_dbm": -63,
                    "rssi_worst_dbm": -75,
                    "disconnects": 0,
                    "last_disconnect_reason": 0,
                    "last_disconnect_ago_s": None,
                    "connected_for_s": int(time.monotonic()),
                    "ssid": "mhr-wifi",
                    "channel": 6,
                    "ip": "192.168.0.42",
                    "uptime_s": int(time.monotonic()),
                    "reset_reason": "Power On",
                    "free_heap": 41200,
                    "demo": True,
                }
            if self.wifi_raw is None:
                return {"online": False, "error": self.tank_error or "no wifi data yet"}
            age_s = max(0, int(time.monotonic() - (self.wifi_updated_mono or 0)))
            out = dict(self.wifi_raw)
            out["online"] = age_s <= (WIFI_POLL_S * 3)
            out["age_s"] = age_s
            return out

    def prometheus_metrics(self) -> str:
        snap = self.snapshot()
        t = snap["tank"]
        w = snap["weather"]
        wifi = self.wifi_snapshot()

        lines = [
            "# HELP tank_sensor_online 1 if the ESP8266 responded within the staleness window.",
            "# TYPE tank_sensor_online gauge",
            f"tank_sensor_online {1 if t['online'] else 0}",
            "# HELP tank_sensor_ok 1 if the pressure sensor reading is in valid range.",
            "# TYPE tank_sensor_ok gauge",
            f"tank_sensor_ok {1 if t['sensor_ok'] else 0}",
            "# HELP tank_level_percent Current fill percentage (0-100).",
            "# TYPE tank_level_percent gauge",
            f"tank_level_percent {t['percent']}",
            "# HELP tank_litres Current total water volume across all tanks in litres.",
            "# TYPE tank_litres gauge",
            f"tank_litres {t['litres']}",
            "# HELP tank_capacity_litres Total tank capacity in litres.",
            "# TYPE tank_capacity_litres gauge",
            f"tank_capacity_litres {t['capacity_l']}",
            "# HELP tank_depth_metres Water depth above sensor in metres.",
            "# TYPE tank_depth_metres gauge",
            f"tank_depth_metres {t['depth_m']}",
            "# HELP tank_sensor_volts Raw A0 voltage reading.",
            "# TYPE tank_sensor_volts gauge",
            f"tank_sensor_volts {t['volts']}",
            "# HELP tank_wifi_rssi_dbm ESP8266 WiFi signal strength in dBm.",
            "# TYPE tank_wifi_rssi_dbm gauge",
            f"tank_wifi_rssi_dbm {t['rssi_dbm']}",
            "# HELP tank_uptime_seconds ESP8266 uptime in seconds.",
            "# TYPE tank_uptime_seconds counter",
            f"tank_uptime_seconds {t['uptime_s']}",
        ]
        if "disconnects" in wifi:
            lines += [
                "# HELP tank_wifi_disconnects Total WiFi disconnects since boot.",
                "# TYPE tank_wifi_disconnects counter",
                f"tank_wifi_disconnects {int(wifi['disconnects'])}",
            ]
        if "free_heap" in wifi:
            lines += [
                "# HELP tank_free_heap_bytes ESP8266 free heap memory in bytes.",
                "# TYPE tank_free_heap_bytes gauge",
                f"tank_free_heap_bytes {int(wifi['free_heap'])}",
            ]
        if w.get("ok") and w.get("temp_c") is not None:
            lines += [
                "# HELP tank_weather_temp_celsius Local air temperature from Open-Meteo.",
                "# TYPE tank_weather_temp_celsius gauge",
                f"tank_weather_temp_celsius {w['temp_c']}",
                "# HELP tank_weather_rain_24h_mm Daily precipitation sum in mm.",
                "# TYPE tank_weather_rain_24h_mm gauge",
                f"tank_weather_rain_24h_mm {w['rain_24h_mm']}",
            ]
        return "\n".join(lines) + "\n"


STATE = HubState()


# ---------------------------------------------------------------------------
# Background pollers
# ---------------------------------------------------------------------------

def fetch_json(url: str, timeout: float = 6.0) -> dict[str, Any]:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def poll_sensor_loop() -> None:
    if DEMO_MODE:
        log.info("TANK_DEMO=1: skipping ESP8266 polling (serving simulated tank level)")
        return

    last_wifi = 0.0
    fallback_base: str | None = None

    def fetch_with_fallback(path: str) -> dict[str, Any]:
        nonlocal fallback_base
        try:
            return fetch_json(f"{SENSOR_URL}{path}", timeout=5.0)
        except Exception as primary_exc:
            if fallback_base and fallback_base != SENSOR_URL:
                try:
                    return fetch_json(f"{fallback_base}{path}", timeout=5.0)
                except Exception:
                    pass
            raise primary_exc

    while True:
        try:
            level = fetch_with_fallback("/api/level")
            STATE.set_tank(level)
        except Exception as exc:
            STATE.set_tank_error(str(exc))
            log.warning("Failed to poll %s/api/level: %s", SENSOR_URL, exc)

        now = time.monotonic()
        if now - last_wifi >= WIFI_POLL_S:
            try:
                wifi = fetch_with_fallback("/api/wifi")
                STATE.set_wifi(wifi)
                ip = wifi.get("ip")
                if ip and ip != "0.0.0.0":
                    fallback_base = f"http://{ip}"
                last_wifi = now
            except Exception as exc:
                log.debug("Failed to poll %s/api/wifi: %s", SENSOR_URL, exc)

        time.sleep(SENSOR_POLL_S)


def poll_weather_loop() -> None:
    params = urllib.parse.urlencode({
        "latitude": WEATHER_LAT,
        "longitude": WEATHER_LON,
        "current": "temperature_2m,precipitation,weather_code,wind_speed_10m,wind_direction_10m",
        "daily": "sunrise,sunset,precipitation_sum",
        "wind_speed_unit": "kn",
        "timezone": TZ_NAME,
        "forecast_days": "1",
    })
    url = f"https://api.open-meteo.com/v1/forecast?{params}"

    while True:
        try:
            data = fetch_json(url, timeout=10.0)
            cur = data.get("current", {})
            daily = data.get("daily", {})

            temp_c = round(float(cur.get("temperature_2m", 0.0)))
            wmo = int(cur.get("weather_code", 0))
            wind_kt = round(float(cur.get("wind_speed_10m", 0.0)))
            wind_dir = deg_to_compass(cur.get("wind_direction_10m"))
            precip_now = float(cur.get("precipitation", 0.0))

            rain_list = daily.get("precipitation_sum") or [0.0]
            rain_24h = round(float(rain_list[0] or 0.0), 1)
            sunrise = (daily.get("sunrise") or [None])[0]
            sunset = (daily.get("sunset") or [None])[0]

            cond, label = classify_weather(wmo, wind_kt, precip_now)
            STATE.set_weather(
                {
                    "ok": True,
                    "temp_c": temp_c,
                    "condition": cond,
                    "label": label,
                    "wind_kt": wind_kt,
                    "wind_dir": wind_dir,
                    "rain_24h_mm": rain_24h,
                    "wmo_code": wmo,
                },
                sunrise=sunrise,
                sunset=sunset,
            )
            log.info("Weather updated: %s°C %s (%s %s kt, 24h rain %.1f mm)", temp_c, label, wind_dir, wind_kt, rain_24h)
        except Exception as exc:
            log.warning("Failed to poll Open-Meteo: %s", exc)

        time.sleep(WEATHER_POLL_S)


# ---------------------------------------------------------------------------
# HTTP handler
# ---------------------------------------------------------------------------

MIME_TYPES = {
    ".html": "text/html; charset=utf-8",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".png": "image/png",
    ".svg": "image/svg+xml",
    ".webmanifest": "application/manifest+json; charset=utf-8",
    ".js": "application/javascript; charset=utf-8",
}

MANIFEST_JSON = json.dumps({
    "name": "Water Tank",
    "short_name": "Tank",
    "start_url": "/",
    "display": "standalone",
    "background_color": "#14181c",
    "theme_color": "#f0e7cf",
    "icons": [
        {"src": "/assets/pohutukawa_hetley_1888.png", "sizes": "480x480", "type": "image/png"}
    ],
}).encode("utf-8")


class TankHubHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt: str, *args: Any) -> None:
        log.debug("%s - %s", self.address_string(), fmt % args)

    def _send(self, code: int, content_type: str, body: bytes, cache_control: str = "no-cache") -> None:
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", cache_control)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def _send_json(self, code: int, payload: Any) -> None:
        body = json.dumps(payload, separators=(",", ":")).encode("utf-8")
        self._send(code, "application/json; charset=utf-8", body)

    def _serve_file(self, path: Path, cache_control: str = "no-cache") -> None:
        if not path.is_file():
            self._send_json(HTTPStatus.NOT_FOUND, {"error": "not found"})
            return
        ctype = MIME_TYPES.get(path.suffix.lower(), "application/octet-stream")
        self._send(HTTPStatus.OK, ctype, path.read_bytes(), cache_control=cache_control)

    def _is_public_funnel(self) -> bool:
        # Tailscale Funnel always sets Tailscale-Funnel-Request on proxied public traffic.
        return bool(self.headers.get("Tailscale-Funnel-Request"))

    def do_GET(self) -> None:
        parsed = urllib.parse.urlsplit(self.path)
        path = parsed.path

        if path == "/api/state":
            self._send_json(HTTPStatus.OK, STATE.snapshot())
            return

        if path == "/api/wifi":
            if self._is_public_funnel():
                self._send_json(HTTPStatus.NOT_FOUND, {"error": "not found"})
                return
            self._send_json(HTTPStatus.OK, STATE.wifi_snapshot())
            return

        if path == "/metrics":
            if self._is_public_funnel():
                self._send_json(HTTPStatus.NOT_FOUND, {"error": "not found"})
                return
            body = STATE.prometheus_metrics().encode("utf-8")
            self._send(HTTPStatus.OK, "text/plain; version=0.0.4; charset=utf-8", body)
            return

        if path == "/healthz":
            self._send_json(HTTPStatus.OK, {"ok": True})
            return

        if path == "/manifest.webmanifest":
            self._send(HTTPStatus.OK, "application/manifest+json; charset=utf-8", MANIFEST_JSON, "public, max-age=3600")
            return

        if path in ("/", "/widget/glance"):
            self._serve_file(STATIC_DIR / "index.html", cache_control="no-cache")
            return

        if path == "/iphone/water-tank.js":
            self._serve_file(WIDGET_JS_PATH, cache_control="no-cache")
            return

        if path.startswith("/assets/"):
            name = Path(path[len("/assets/"):]).name  # prevent path traversal
            self._serve_file(ASSETS_DIR / name, cache_control="public, max-age=604800, immutable")
            return

        self._send_json(HTTPStatus.NOT_FOUND, {"error": "not found"})

    def do_HEAD(self) -> None:
        self.send_response(HTTPStatus.OK)
        self.end_headers()


def main() -> None:
    threading.Thread(target=poll_sensor_loop, name="sensor-poller", daemon=True).start()
    threading.Thread(target=poll_weather_loop, name="weather-poller", daemon=True).start()

    httpd = ThreadingHTTPServer((BIND_HOST, BIND_PORT), TankHubHandler)
    log.info("tank-hub listening on http://%s:%d (sensor=%s, demo=%s)", BIND_HOST, BIND_PORT, SENSOR_URL, DEMO_MODE)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        log.info("Shutting down tank-hub")
        httpd.server_close()


if __name__ == "__main__":
    main()
