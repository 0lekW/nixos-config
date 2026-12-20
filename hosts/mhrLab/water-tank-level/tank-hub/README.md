# tank-hub

Read-only backend service on `mhrLab` (port `8085`) that sits between the
ESP8266 tank sensor (`http://tank-sensor.local`) and any frontend (CrowPanel, Glance, `tank-tui`, Prometheus..)

## Why it exists

- Polls the ESP8266 from a single place (`15s` for `/api/level`, `60s` for
  `/api/wifi`) and caches the result in memory.
- Never exposes `POST /api/settings`
  Manager (`https://tanks.mhr.olek.co.nz` → `http://192.168.0.200:8085`).
- Polls Open-Meteo every 10 minutes for local Auckland temperature, weather
  state (`fine` / `cloudy` / `rain` / `wind`), 24h rain, and sunrise/sunset
  times (for `day` / `golden` / `night`).
- Exposes `/metrics` for `mhrLab`'s Prometheus + Grafana stack.
- Serves the 1888 public-domain artwork and live mobile PWA / Glance embed view.

## Endpoints

| Path | Description |
|---|---|
| `GET /api/state` | Unified JSON (`tank`, `weather`, `scene`) for all frontends |
| `GET /api/wifi` | Cached ESP8266 WiFi diagnostics (used by `tank-tui`) |
| `GET /metrics` | Prometheus metrics (`tank_level_percent`, `tank_litres`, `tank_wifi_rssi_dbm`, …) |
| `GET /healthz` | `{"ok":true}` |
| `GET /` | Mobile-friendly PWA (Safari → *Add to Home Screen*) |
| `GET /widget/glance` | Frameless embed view for Glance |
| `GET /assets/<file>` | Static 1888 Tūī & Pōhutukawa artwork |
