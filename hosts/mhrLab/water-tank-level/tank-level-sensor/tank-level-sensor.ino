// Tank level sensor - NodeMCU (ESP8266)
//
// Reads the pressure sensor on A0 and answers HTTP requests with JSON.
// No web pages here: a dashboard/app lives elsewhere and calls this API.
//
//   GET  /api/level      current water level
//   GET  /api/settings   tank dimensions in use
//   POST /api/settings   change them (saved on the board)
//   GET  /api/wifi       WiFi signal and connection diagnostics

#include <ESP8266WiFi.h>
#include <ESP8266WebServer.h>
#include <ESP8266mDNS.h>
#include <EEPROM.h>
#include "secrets.h"

// ============================== SETTINGS ==============================

// WiFi (2.4 GHz): name and password live in secrets.h
const char* HOSTNAME = "tank-sensor";

// Tank starting values, can be changed later with POST /api/settings
const float DEFAULT_DIAMETER_M   = 1.70;   // metres
const float DEFAULT_FULL_DEPTH_M = 2.64;   // deepest the water gets when full, metres
// Identical tanks joined so they always sit at the same level. The sensor is in
// one of them; litres and capacity are for all of them together.
const int   DEFAULT_TANK_COUNT   = 2;

// Blue LED shows WiFi signal bars for this long after power-on
// (helps when installing; after that it stays off unless WiFi is lost)
const unsigned long LED_BARS_FOR_MS = 10UL * 60 * 1000;   // 10 minutes

const float SENSOR_RANGE_M   = 5.0;           // sensor's rated depth range
const float ADC_FULL_SCALE_V = 3.3;           // NodeMCU A0: 3.3 V reads as 1023
const int   LED              = LED_BUILTIN;   // blue LED on the ESP module, on when LOW

ESP8266WebServer server(80);

const float PI_F = 3.14159265f;

// Settings saved in the board's flash (survive power cuts and reflashing)
struct Settings { uint32_t magic; float diameterM; float fullDepthM; int32_t tankCount; };
const uint32_t SETTINGS_MAGIC = 0x544E4B32;   // "TNK2": marks saved settings as valid (v2 layout)
Settings cfg;

void loadSettings() {
  EEPROM.begin(sizeof(Settings));
  EEPROM.get(0, cfg);
  if (cfg.magic != SETTINGS_MAGIC) {          // nothing saved yet: use defaults
    cfg = { SETTINGS_MAGIC, DEFAULT_DIAMETER_M, DEFAULT_FULL_DEPTH_M, DEFAULT_TANK_COUNT };
  }
}

void saveSettings() {
  EEPROM.put(0, cfg);
  EEPROM.commit();
}

// ---------------------------------------------------------------------
// Water level
// ---------------------------------------------------------------------
float smoothRaw = -1;          // smoothed A0 reading (0-1023)

float rawToVolts(float raw)  { return raw * ADC_FULL_SCALE_V / 1023.0f; }
float voltsToDepth(float v)  { return v / ADC_FULL_SCALE_V * SENSOR_RANGE_M; }
float tankAreaM2()           { return PI_F * (cfg.diameterM / 2) * (cfg.diameterM / 2); }
float tankCapacityL()        { return tankAreaM2() * cfg.fullDepthM * 1000.0f; }    // one tank
float capacityL()            { return tankCapacityL() * cfg.tankCount; }            // all tanks

// Average 32 quick reads to cut noise
float readA0() {
  long sum = 0;
  for (int i = 0; i < 32; i++) { sum += analogRead(A0); delay(2); }
  return sum / 32.0f;
}

struct Reading {
  float raw, volts, depth, percent, litres, litresPerTank;
  bool ok;
};
void current(Reading &r);   // declared here so Arduino doesn't put it above the struct

void current(Reading &r) {
  r.raw   = smoothRaw;
  r.volts = rawToVolts(smoothRaw);
  float d = voltsToDepth(r.volts);
  // Sanity check: A0 maxed out or well above full means a wiring/sensor problem
  r.ok = (r.volts < ADC_FULL_SCALE_V - 0.02f) && d < cfg.fullDepthM + 0.30f;
  if (d > cfg.fullDepthM) d = cfg.fullDepthM;   // a few % over: still just "full"
  r.depth   = d;
  r.percent = d / cfg.fullDepthM * 100.0f;
  r.litresPerTank = tankAreaM2() * d * 1000.0f;
  r.litres  = r.litresPerTank * cfg.tankCount;
}

// ---------------------------------------------------------------------
// WiFi diagnostics
// ---------------------------------------------------------------------
int   rssiBest = -200, rssiWorst = 0;
float rssiAvg = 0;                     // ~1 minute running average
bool  haveRssi = false;
int   disconnects = 0;
int   lastDisconnectReason = 0;        // ESP8266 WiFi reason code, 0 = none yet
unsigned long lastDisconnectAt = 0;    // millis()
unsigned long connectedAt = 0;         // millis() of the latest connect
unsigned long lastWifiOk = 0;
WiFiEventHandler onDisconnect;

int bars(int rssi) {
  if (rssi >= -60) return 4;   // excellent
  if (rssi >= -67) return 3;   // good
  if (rssi >= -75) return 2;   // OK, should be reliable
  return 1;                    // weak, may drop out
}

const char* quality(int rssi) {
  switch (bars(rssi)) {
    case 4: return "excellent";
    case 3: return "good";
    case 2: return "ok";
    default: return "weak";
  }
}

void sampleWifi() {
  int r = WiFi.RSSI();
  if (r >= 0) return;          // not a real reading
  if (!haveRssi) { rssiAvg = r; haveRssi = true; }
  rssiAvg = rssiAvg * 0.95f + r * 0.05f;
  if (r > rssiBest)  rssiBest = r;
  if (r < rssiWorst) rssiWorst = r;
}

// Blue LED: fast flicker = no WiFi; 1-4 blinks then pause = signal bars
void updateLed(bool connected) {
  if (!connected) { digitalWrite(LED, (millis() / 80) % 2 ? LOW : HIGH); return; }
  if (millis() > LED_BARS_FOR_MS) { digitalWrite(LED, HIGH); return; }
  unsigned long t = millis() % 3000;           // one pattern every 3 s
  bool on = (int)(t / 300) < bars(WiFi.RSSI()) && (t % 300) < 150;
  digitalWrite(LED, on ? LOW : HIGH);
}

// ---------------------------------------------------------------------
// HTTP API
// ---------------------------------------------------------------------
void sendJson(int code, const String& body) {
  server.sendHeader("Access-Control-Allow-Origin", "*");
  server.send(code, "application/json", body);
}

void handleLevel() {
  Reading r; current(r);
  String j = "{";
  j += "\"percent\":"     + String(r.percent, 1);
  j += ",\"litres\":"     + String(r.litres, 0);
  j += ",\"depth_m\":"    + String(r.depth, 3);
  j += ",\"capacity_l\":" + String(capacityL(), 0);
  j += ",\"tank_count\":" + String(cfg.tankCount);
  j += ",\"litres_per_tank\":" + String(r.litresPerTank, 0);
  j += ",\"volts\":"      + String(r.volts, 3);
  j += ",\"raw\":"        + String(r.raw, 1);
  j += ",\"sensor_ok\":"  + String(r.ok ? "true" : "false");
  j += ",\"rssi_dbm\":"   + String(WiFi.RSSI());
  j += ",\"uptime_s\":"   + String(millis() / 1000);
  j += "}";
  sendJson(200, j);
}

String settingsJson() {
  return "{\"diameter_m\":" + String(cfg.diameterM, 3) +
         ",\"full_depth_m\":" + String(cfg.fullDepthM, 3) +
         ",\"tank_count\":" + String(cfg.tankCount) +
         ",\"capacity_per_tank_l\":" + String(tankCapacityL(), 0) +
         ",\"capacity_l\":" + String(capacityL(), 0) + "}";
}

void handleGetSettings() { sendJson(200, settingsJson()); }

// Change any of diameter_m, full_depth_m, tank_count (form fields or ?query values)
void handlePostSettings() {
  Settings next = cfg;
  if (server.hasArg("diameter_m"))   next.diameterM  = server.arg("diameter_m").toFloat();
  if (server.hasArg("full_depth_m")) next.fullDepthM = server.arg("full_depth_m").toFloat();
  if (server.hasArg("tank_count"))   next.tankCount  = server.arg("tank_count").toInt();
  if (next.diameterM < 0.3f || next.diameterM > 10.0f ||
      next.fullDepthM < 0.3f || next.fullDepthM > 5.0f ||
      next.tankCount < 1 || next.tankCount > 10) {
    sendJson(400, "{\"error\":\"diameter_m must be 0.3-10, full_depth_m 0.3-5 (metres), tank_count 1-10\"}");
    return;
  }
  cfg = next;
  saveSettings();
  Serial.printf("Settings saved: diameter %.3f m, full depth %.3f m, %d tanks\n",
                cfg.diameterM, cfg.fullDepthM, (int)cfg.tankCount);
  sendJson(200, settingsJson());
}

void handleWifi() {
  int r = WiFi.RSSI();
  unsigned long now = millis();
  String j = "{";
  j += "\"rssi_dbm\":"            + String(r);
  j += ",\"quality\":\""          + String(quality(r)) + "\"";
  j += ",\"bars\":"               + String(bars(r));
  j += ",\"rssi_avg_dbm\":"       + String(rssiAvg, 1);
  j += ",\"rssi_best_dbm\":"      + String(rssiBest);
  j += ",\"rssi_worst_dbm\":"     + String(rssiWorst);
  j += ",\"disconnects\":"        + String(disconnects);
  j += ",\"last_disconnect_reason\":" + String(lastDisconnectReason);
  j += ",\"last_disconnect_ago_s\":"  + (disconnects ? String((now - lastDisconnectAt) / 1000) : String("null"));
  j += ",\"connected_for_s\":"    + String((now - connectedAt) / 1000);
  j += ",\"ssid\":\""             + WiFi.SSID() + "\"";
  j += ",\"bssid\":\""            + WiFi.BSSIDstr() + "\"";
  j += ",\"channel\":"            + String(WiFi.channel());
  j += ",\"ip\":\""               + WiFi.localIP().toString() + "\"";
  j += ",\"mac\":\""              + WiFi.macAddress() + "\"";
  j += ",\"uptime_s\":"           + String(now / 1000);
  j += ",\"reset_reason\":\""     + ESP.getResetReason() + "\"";
  j += ",\"free_heap\":"          + String(ESP.getFreeHeap());
  j += "}";
  sendJson(200, j);
}

void handleIndex() {
  sendJson(200, "{\"device\":\"tank-sensor\",\"endpoints\":["
                "\"GET /api/level\",\"GET /api/settings\",\"POST /api/settings\",\"GET /api/wifi\"]}");
}

// Unknown paths, plus CORS "preflight" checks browsers send before some POSTs
void handleNotFound() {
  if (server.method() == HTTP_OPTIONS) {
    server.sendHeader("Access-Control-Allow-Origin", "*");
    server.sendHeader("Access-Control-Allow-Methods", "GET, POST, OPTIONS");
    server.sendHeader("Access-Control-Allow-Headers", "Content-Type");
    server.send(204);
    return;
  }
  sendJson(404, "{\"error\":\"not found\"}");
}

// ---------------------------------------------------------------------

void setup() {
  pinMode(LED, OUTPUT);
  digitalWrite(LED, HIGH);   // off
  Serial.begin(115200);
  delay(200);
  Serial.println("\n\nTank level sensor");

  loadSettings();
  Serial.printf("Tanks: %d x diameter %.3f m, full depth %.3f m\n",
                (int)cfg.tankCount, cfg.diameterM, cfg.fullDepthM);
  smoothRaw = readA0();

  onDisconnect = WiFi.onStationModeDisconnected([](const WiFiEventStationModeDisconnected& e) {
    lastDisconnectReason = e.reason;
  });

  WiFi.mode(WIFI_STA);
  WiFi.hostname(HOSTNAME);
  WiFi.setAutoReconnect(true);
  WiFi.begin(WIFI_NAME, WIFI_PASSWORD);

  server.on("/",             HTTP_GET,  handleIndex);
  server.on("/api/level",    HTTP_GET,  handleLevel);
  server.on("/api/settings", HTTP_GET,  handleGetSettings);
  server.on("/api/settings", HTTP_POST, handlePostSettings);
  server.on("/api/wifi",     HTTP_GET,  handleWifi);
  server.onNotFound(handleNotFound);
  server.begin();
  lastWifiOk = millis();
}

void loop() {
  unsigned long now = millis();

  // Once a second: new sensor sample (smoothed so ripples don't jump the number) and WiFi sample
  static unsigned long lastSample = 0;
  if (now - lastSample >= 1000) {
    lastSample = now;
    smoothRaw = smoothRaw * 0.9f + readA0() * 0.1f;   // ~10 s smoothing
    if (WiFi.status() == WL_CONNECTED) sampleWifi();
  }

  static bool wasConnected = false;
  bool connected = WiFi.status() == WL_CONNECTED;
  if (connected && !wasConnected) {
    connectedAt = now;
    Serial.print("WiFi connected, IP: ");
    Serial.println(WiFi.localIP());
    MDNS.begin(HOSTNAME);
    MDNS.addService("http", "tcp", 80);
  }
  if (!connected && wasConnected) {
    disconnects++;
    lastDisconnectAt = now;
    Serial.println("WiFi lost, reconnecting...");
  }
  wasConnected = connected;

  if (connected) {
    lastWifiOk = now;
    MDNS.update();
  }

  // If WiFi has been gone 5 minutes, restart the board (fixes most stuck states)
  if (now - lastWifiOk > 5UL * 60 * 1000) {
    Serial.println("No WiFi for 5 min, restarting");
    ESP.restart();
  }

  server.handleClient();
  updateLed(connected);

  static unsigned long lastPrint = 0;
  if (now - lastPrint > 5000) {
    lastPrint = now;
    Reading r; current(r);
    Serial.printf("%.1f%%  %.0f L  depth %.3f m  sensor %.3f V  raw %.1f%s  |  WiFi %d dBm\n",
                  r.percent, r.litres, r.depth, r.volts, r.raw, r.ok ? "" : "  (OUT OF RANGE)",
                  connected ? WiFi.RSSI() : 0);
  }
}
