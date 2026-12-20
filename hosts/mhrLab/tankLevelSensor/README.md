# Tank level sensor

Firmware for an ESP8266 NodeMCU that reads a submersible pressure sensor sitting on
the floor of a water tank and serves the water level over WiFi as JSON.

It is set up for **two identical tanks joined so they always sit at the same level**.
The sensor is in one of them. Depth and percent are the same for both, while litres and
capacity are the total across all tanks (`tank_count`, default 2).
A home server polls it with plain HTTP GET requests.

The firmware has no user interface of its own. It only serves the JSON API below.

## HTTP API

All endpoints are on port 80 and return JSON.

### `GET /api/level`

Returns the current reading.

```bash
curl http://tank-sensor.local/api/level
```

```json
{
  "percent": 62.0,
  "litres": 7430,
  "depth_m": 1.637,
  "capacity_l": 11984,
  "tank_count": 2,
  "litres_per_tank": 3715,
  "volts": 1.080,
  "raw": 334.8,
  "sensor_ok": true,
  "rssi_dbm": -68,
  "uptime_s": 3600
}
```

| Field | Meaning |
|---|---|
| `percent` | Fill level, 0–100 |
| `litres` | Water in all tanks together now |
| `depth_m` | Water depth above the sensor, in metres (capped at full depth). The same in every tank |
| `capacity_l` | Litres in all tanks together when full, from the current settings |
| `tank_count` | Number of joined tanks |
| `litres_per_tank` | Water in one tank now |
| `volts` | Sensor voltage as read by A0 |
| `raw` | Smoothed A0 reading, 0–1023 |
| `sensor_ok` | `false` if the reading is out of range (A0 at its maximum, or well above full), which usually means a wiring fault |
| `rssi_dbm` | WiFi signal strength. Above −75 is reliable |
| `uptime_s` | Seconds since the board started. A sudden drop means it restarted |

A dead or disconnected sensor usually reads 0 V, which looks the same as an empty tank.
If the level suddenly falls to 0, check the wiring before you assume the tank is empty.

### `GET /api/settings`

Returns the tank settings in use.

```json
{ "diameter_m": 1.700, "full_depth_m": 2.640, "tank_count": 2, "capacity_per_tank_l": 5992, "capacity_l": 11984 }
```

### `POST /api/settings`

Changes any of the settings. Send them as form fields or as query parameters.
The values are saved in flash and survive power cuts and reflashing. The one exception is a firmware update that changes the settings layout: then the board goes back to the defaults in the code once.

| Parameter | Range | Meaning |
|---|---|---|
| `diameter_m` | 0.3–10 | Tank inside diameter, metres |
| `full_depth_m` | 0.3–5 | Water depth when the tank is full, metres |
| `tank_count` | 1–10 | Number of identical joined tanks |

```bash
curl -X POST http://tank-sensor.local/api/settings -d full_depth_m=2.4
```

On success it returns `200` with the same JSON as `GET /api/settings`.
An out-of-range value returns `400`:

```json
{ "error": "diameter_m must be 0.3-10, full_depth_m 0.3-5 (metres), tank_count 1-10" }
```

There is no authentication: anyone on the local network can change the settings.

### `GET /api/wifi`

WiFi diagnostics, for checking range and reliability at the tank.

```json
{
  "rssi_dbm": -68,
  "quality": "good",
  "bars": 3,
  "rssi_avg_dbm": -69.4,
  "rssi_best_dbm": -63,
  "rssi_worst_dbm": -77,
  "disconnects": 1,
  "last_disconnect_reason": 200,
  "last_disconnect_ago_s": 5400,
  "connected_for_s": 5395,
  "ssid": "my-network",
  "bssid": "AA:BB:CC:DD:EE:FF",
  "channel": 7,
  "ip": "192.168.1.42",
  "mac": "11:22:33:44:55:66",
  "uptime_s": 9000,
  "reset_reason": "Power On",
  "free_heap": 41000
}
```

| Field | Meaning |
|---|---|
| `rssi_dbm` | Signal strength now. −50 to −67 is great, −67 to −75 is fine, below −80 is unreliable |
| `quality`, `bars` | The same reading as a word and as 1–4 bars: `excellent` (≥ −60), `good` (≥ −67), `ok` (≥ −75), `weak` |
| `rssi_avg_dbm` | Running average over about the last minute |
| `rssi_best_dbm`, `rssi_worst_dbm` | Best and worst readings since the board started |
| `disconnects` | WiFi drop-outs since the board started |
| `last_disconnect_reason` | ESP8266 WiFi reason code for the latest drop or failed connection attempt (a code is often recorded while it first connects at boot), `0` if none yet. Common ones: `15`/`202`/`204` authentication or handshake failed (often a wrong password), `8` left the network, `200` beacon timeout (signal lost), `201` network not found |
| `last_disconnect_ago_s` | Seconds since the latest drop, or `null` if there hasn't been one |
| `connected_for_s` | Seconds since the current connection started |
| `ssid`, `bssid`, `channel` | The network and access point it's connected to. Useful with mesh or several access points |
| `ip`, `mac` | The board's addresses |
| `uptime_s` | Seconds since the board started |
| `reset_reason` | Why it last started, e.g. `Power On`, `Software/System restart` (the 5-minute no-WiFi restart), `Hardware Watchdog`, `Exception` |
| `free_heap` | Free memory in bytes. If this keeps falling over days, there's a leak |

To log range over time, have the server poll `/api/wifi` every minute or so and store
`rssi_dbm` and `disconnects`.

### `GET /`

Lists the endpoints. Anything else returns `404` with `{"error":"not found"}`.

## Blue LED

The small blue LED on the ESP module shows the WiFi state. That's handy when you're
mounting the box and have no phone or laptop with you.

- **Fast flicker:** not connected to WiFi.
- **1–4 blinks, then a pause:** connected. The number of blinks is the signal bars
  (same thresholds as `bars` above).

The bars only show for the first 10 minutes after power-on, so the LED isn't blinking
forever (see `LED_BARS_FOR_MS`). Turn the power off and on to see them again.
The fast flicker for "no WiFi" always shows.
