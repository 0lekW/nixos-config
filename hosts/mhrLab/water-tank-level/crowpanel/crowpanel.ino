// mhrLab Water Tank Display — Elecrow CrowPanel 3.5" HMI (DIS05035H)
//
// Polls mhrLab's tank-hub (/api/state) over WiFi and renders the 1888
// Keulemans Tūī + Hetley Pōhutukawa plate with Bahnschrift typography,
// Flat-Ink Cutaway tank gauge, Day/Golden/Night themes, calm weather FX,
// auto PWM night dimming, and WiFi OTA updates.

#include <WiFi.h>
#include <HTTPClient.h>
#include <ArduinoJson.h>
#include <ArduinoOTA.h>
#include <math.h>

#include "display_cfg.h"
#include "plates.h"
#include "fonts.h"
#include "secrets.h"

// 1 = landscape (USB-C on right), 3 = landscape flipped 180° (USB-C on left)
#define SCREEN_ROTATION 1

static const char* HOSTNAME       = "tank-display";
static const unsigned long POLL_MS = 30000;          // poll tank-hub every 30s
static const unsigned long WAKE_MS = 30000;          // tap-to-brighten at night

LGFX_CrowPanel35 tft;
LGFX_Sprite staticScene(&tft);  // 480x320 full scene (plate + tank + text) in PSRAM
LGFX_Sprite fxPatch(&tft);      // 184x190 sky-only patch for silky 30+ FPS FX

static const int FX_X = 216;
static const int FX_Y = 0;
static const int FX_W = 184;
static const int FX_H = 190;

// ---------------------------------------------------------------------------
// Live state from tank-hub (/api/state)
// ---------------------------------------------------------------------------

enum TimeOfDay : uint8_t { TOD_DAY = 0, TOD_GOLDEN = 1, TOD_NIGHT = 2 };
enum WeatherKind : uint8_t { W_FINE = 0, W_CLOUDY = 1, W_RAIN = 2, W_WIND = 3 };

struct AppState {
  bool        haveData   = false;
  bool        online     = false;
  bool        sensorOk   = false;
  float       percent    = 0.0f;
  int         litres     = 0;
  bool        weatherOk  = false;
  int         tempC      = 0;
  float       rain24hMm  = 0.0f;
  WeatherKind weather    = W_FINE;
  TimeOfDay   tod        = TOD_DAY;
};

AppState app;
int8_t loadedPlateTod = -1;
unsigned long lastPollMs   = 0;
unsigned long lastWifiOkMs = 0;
unsigned long wakeUntilMs  = 0;

struct Theme {
  uint32_t bg, ink, inkMuted, water, waterLow, frame, men;
  uint8_t  brightness;
  bool     dark;
};

static const Theme THEMES[3] = {
  // TOD_DAY
  { 0xF0E7CF, 0x1E2623, 0x4C554F, 0x2A6B7D, 0xB8322C, 0x2A312C, 0x1E2623, 245, false },
  // TOD_GOLDEN
  { 0xE8CFA4, 0x211D18, 0x594B3D, 0x265C6E, 0xB52E27, 0x2A312C, 0x1E2623, 195, false },
  // TOD_NIGHT
  { 0x14181C, 0xE8E0CF, 0x99968B, 0x377D91, 0xCF4842, 0xC7BFAE, 0xF0E8D8,  55, true  },
};

// ---------------------------------------------------------------------------
// Calm Weather FX Particles
// ---------------------------------------------------------------------------

struct RainDrop { float x, y, len, speed; };
struct Stamen   { float x, y, vx, vy, rot, vrot, len, wobble; };
struct Cloud    { float x, y, speed; int r; };

static RainDrop rainDrops[22];
static Stamen   stamens[11];
static Cloud    clouds[3] = {
  { 315.0f, 46.0f, 0.14f, 20 },
  { 405.0f, 86.0f, 0.09f, 15 },
  { 255.0f, 72.0f, 0.07f, 13 },
};

void initParticles() {
  for (int i = 0; i < 20; i++) {
    rainDrops[i] = {
      (float)random(0, FX_W),
      (float)random(0, FX_H),
      10.0f + (i % 3) * 4.0f,
      1.1f + (i % 4) * 0.35f
    };
  }
  for (int i = 0; i < 11; i++) {
    stamens[i] = {
      (float)random(30, FX_W - 10),
      (float)random(10, 100),
      -(0.35f + random(0, 38) * 0.01f),
      0.08f + random(0, 14) * 0.01f,
      random(0, 628) * 0.01f,
      (random(-16, 17)) * 0.001f,
      4.5f + random(0, 45) * 0.1f,
      random(0, 628) * 0.01f
    };
  }
  clouds[0] = { 100.0f, 46.0f, 0.18f, 20 };
  clouds[1] = { 155.0f, 86.0f, 0.11f, 15 };
  clouds[2] = {  45.0f, 72.0f, 0.09f, 13 };
}

void updateAndDrawFxPatch(const Theme& t, float timeS) {
  // Fast PSRAM copy of just the 184x190 sky region from staticScene
  staticScene.pushSprite(&fxPatch, -FX_X, -FX_Y);

  if (app.weather == W_RAIN) {
    uint32_t col = t.dark ? 0x6F94A2 : 0x6D8992;
    for (int i = 0; i < 20; i++) {
      auto& d = rainDrops[i];
      d.x -= d.speed * 0.28f;
      d.y += d.speed;
      if (d.y > FX_H + 10.0f || d.x < -10.0f) {
        d.x = (float)random(10, FX_W + 24);
        d.y = -14.0f - random(0, 28);
      }
      fxPatch.drawLine((int)d.x, (int)d.y,
                       (int)(d.x - d.len * 0.28f), (int)(d.y + d.len), col);
    }
  } else if (app.weather == W_WIND) {
    uint32_t redCol    = t.dark ? 0xE25E58 : 0xB8292F;
    uint32_t pollenCol = t.dark ? 0xF5D482 : 0xCC9A30;
    for (int i = 0; i < 11; i++) {
      auto& p = stamens[i];
      p.wobble += 0.025f;
      p.x += p.vx + sinf(p.wobble) * 0.14f;
      p.y += p.vy + cosf(p.wobble * 1.3f) * 0.10f;
      p.rot += p.vrot;
      if (p.x < -6.0f || p.y > FX_H - 10.0f) {
        p.x = (float)random(35, FX_W - 12);
        p.y = (float)random(8, 76);
      }
      float dx = cosf(p.rot) * (p.len * 0.5f);
      float dy = sinf(p.rot) * (p.len * 0.5f);
      int x1 = (int)(p.x - dx), y1 = (int)(p.y - dy);
      int x2 = (int)(p.x + dx), y2 = (int)(p.y + dy);
      fxPatch.drawLine(x1, y1, x2, y2, redCol);
      fxPatch.fillCircle(x2, y2, 1, pollenCol);
    }
  } else if (app.weather == W_CLOUDY) {
    uint32_t col = t.dark ? 0x26313A : 0xD9D4C4;
    for (int i = 0; i < 3; i++) {
      auto& c = clouds[i];
      c.x -= c.speed;
      if (c.x < -30.0f) c.x = FX_W + 30.0f;
      int cx = (int)c.x, cy = (int)c.y, r = c.r;
      fxPatch.fillCircle(cx - r, cy + 4, (int)(r * 0.7f), col);
      fxPatch.fillCircle(cx, cy - 2, r, col);
      fxPatch.fillCircle(cx + r, cy + 2, (int)(r * 0.8f), col);
    }
  } else if (t.dark) {
    static const int sx[5] = { 356 - FX_X, 344 - FX_X, 325 - FX_X, 376 - FX_X, 363 - FX_X };
    static const int sy[5] = {  26 - FX_Y,  92 - FX_Y,  51 - FX_Y,  60 - FX_Y,  72 - FX_Y };
    for (int i = 0; i < 5; i++) {
      float pulse = 0.5f + 0.5f * sinf(timeS * (0.7f + i * 0.15f) + i * 1.1f);
      if (pulse > 0.65f) {
        fxPatch.fillCircle(sx[i], sy[i], (i == 1) ? 2 : 1, 0xFFFDF8);
      }
    }
  }

  // Push ONLY the 184x190 sky patch over SPI (~22% of pixels -> 5x faster FPS!)
  fxPatch.pushSprite(FX_X, FX_Y);
}

// ---------------------------------------------------------------------------
// Drawing helpers (Weather Icon, Flat-Ink Cutaway Tank, Readout)
// ---------------------------------------------------------------------------

void drawWeatherIcon(LGFX_Sprite& dst, int x, int y, int sz, WeatherKind kind, bool dark, uint32_t col) {
  if (kind == W_FINE && dark) {
    int cx = x + sz / 2;
    int cy = y + sz / 2;
    int r  = sz / 2 - 2;
    dst.fillCircle(cx, cy, r, col);
    dst.fillCircle(cx + 4, cy - 2, r - 1, THEMES[TOD_NIGHT].bg);
    return;
  }
  if (kind == W_FINE) {
    int cx = x + sz / 2;
    int cy = y + sz / 2;
    int r  = 4;
    dst.drawCircle(cx, cy, r, col);
    for (int i = 0; i < 8; i++) {
      float a = i * (PI / 4.0f);
      dst.drawLine(cx + (int)(cosf(a) * (r + 2)), cy + (int)(sinf(a) * (r + 2)),
                   cx + (int)(cosf(a) * (r + 4)), cy + (int)(sinf(a) * (r + 4)), col);
    }
    return;
  }
  if (kind == W_WIND) {
    dst.drawFastHLine(x + 2, y + 5,  sz - 6, col);
    dst.drawFastHLine(x + 2, y + 10, sz - 3, col);
    dst.drawFastHLine(x + 5, y + 15, sz - 7, col);
    return;
  }
  int cyBase = (kind == W_RAIN) ? (y + 12) : (y + 14);
  dst.drawCircle(x + 6,  cyBase - 2, 4, col);
  dst.drawCircle(x + 11, cyBase - 5, 5, col);
  dst.drawCircle(x + 16, cyBase - 2, 3, col);
  dst.drawFastHLine(x + 5, cyBase + 2, 12, col);
  if (kind == W_RAIN) {
    dst.drawLine(x + 6,  cyBase + 4, x + 5,  cyBase + 7, col);
    dst.drawLine(x + 11, cyBase + 4, x + 10, cyBase + 7, col);
    dst.drawLine(x + 16, cyBase + 4, x + 15, cyBase + 7, col);
  }
}

void drawFlatInkTank(LGFX_Sprite& dst, int x, int y, int w, int h, int pct, const Theme& t, uint32_t waterCol) {
  const int pad = 4;
  const int ix = x + pad, iy = y + pad;
  const int iw = w - pad * 2, ih = h - pad * 2;

  dst.drawRect(x, y, w, h, t.frame);

  uint32_t hatchCol = t.dark ? 0x262C30 : 0xDCD3BA;
  for (int d = -ih; d < iw + ih; d += 7) {
    int x1 = max(ix, ix + d);
    int y1 = iy + max(0, -d);
    int x2 = min(ix + iw - 1, ix + d + ih);
    int y2 = iy + min(ih - 1, iw - d);
    if (x2 > x1 && y2 > y1) {
      dst.drawLine(x1, y1, x2, y2, hatchCol);
    }
  }

  int waterH = (int)roundf((pct / 100.0f) * ih);
  waterH = constrain(waterH, 0, ih);
  int waterY = iy + (ih - waterH);
  if (waterH > 0) {
    dst.fillRect(ix, waterY, iw, waterH, waterCol);
  }

  dst.drawRect(ix, iy, iw, ih, t.frame);
  dst.drawFastHLine(ix, waterY, iw, t.men);
  if (waterY + 1 < iy + ih) dst.drawFastHLine(ix, waterY + 1, iw, t.men);

  dst.drawFastHLine(ix + iw - 7,  iy + ih / 4,       7,  t.men);
  dst.drawFastHLine(ix + iw - 10, iy + ih / 2,       10, t.men);
  dst.drawFastHLine(ix + iw - 7,  iy + (ih * 3) / 4, 7,  t.men);
}

String fmtLitres(int litres) {
  String s = String(litres);
  if (s.length() > 3) {
    s = s.substring(0, s.length() - 3) + "," + s.substring(s.length() - 3);
  }
  return s + " L";
}

// Rebuild full 480x320 staticScene (only called on boot & every 30s data poll!)
void renderFullScene() {
  const Theme& t = THEMES[app.tod];
  staticScene.fillScreen(t.bg);
  if (app.tod == TOD_DAY) {
    staticScene.drawJpg(PLATE_DAY_JPG, PLATE_DAY_JPG_LEN, 0, 0);
  } else if (app.tod == TOD_GOLDEN) {
    staticScene.drawJpg(PLATE_GOLDEN_JPG, PLATE_GOLDEN_JPG_LEN, 0, 0);
  } else {
    staticScene.drawJpg(PLATE_NIGHT_JPG, PLATE_NIGHT_JPG_LEN, 0, 0);
  }

  bool ok = app.haveData && app.online && app.sensorOk;
  int pct = ok ? constrain((int)roundf(app.percent), 0, 100) : 0;
  bool isLow = ok && pct <= 20;
  uint32_t waterCol = isLow ? t.waterLow : t.water;

  if (app.weatherOk) {
    String tempStr = String(app.tempC) + "\xC2\xB0";
    staticScene.loadFont(FONT_DIN_22);
    staticScene.setTextDatum(top_right);
    staticScene.setTextColor(t.ink);
    int tw = staticScene.textWidth(tempStr);
    staticScene.drawString(tempStr, 464, 14);
    drawWeatherIcon(staticScene, 464 - tw - 24, 14, 19, app.weather, t.dark, t.ink);
    staticScene.unloadFont();

    if (app.rain24hMm >= 0.5f) {
      staticScene.loadFont(FONT_DIN_16);
      staticScene.setTextDatum(top_right);
      staticScene.setTextColor(waterCol);
      staticScene.drawString(String((int)roundf(app.rain24hMm)) + " mm", 464, 40);
      staticScene.unloadFont();
    }
  }

  drawFlatInkTank(staticScene, 402, 132, 62, 172, pct, t, waterCol);

  const int rightEdge = 388;
  if (!app.haveData) {
    staticScene.loadFont(FONT_DIN_16);
    staticScene.setTextDatum(bottom_right);
    staticScene.setTextColor(t.inkMuted);
    staticScene.drawString("Connecting...", rightEdge, 298);
    staticScene.unloadFont();
  } else {
    if (!ok) {
      const char* msg = !app.online ? "Sensor offline" : "Check sensor";
      staticScene.fillRoundRect(rightEdge - 104, 200, 104, 20, 4, 0xB8292F);
      staticScene.loadFont(FONT_DIN_16);
      staticScene.setTextDatum(middle_center);
      staticScene.setTextColor(0xFFFFFF);
      staticScene.drawString(msg, rightEdge - 52, 210);
      staticScene.unloadFont();
    }

    String pctStr = ok ? (String(pct) + "%") : "--%";
    staticScene.loadFont(FONT_DIN_54);
    staticScene.setTextDatum(bottom_right);
    staticScene.setTextColor(t.ink);
    staticScene.drawString(pctStr, rightEdge, 280);
    staticScene.unloadFont();

    String litStr = ok ? fmtLitres(app.litres) : "-";
    staticScene.loadFont(FONT_DIN_16);
    staticScene.setTextDatum(bottom_right);
    staticScene.setTextColor(t.inkMuted);
    staticScene.drawString(litStr, rightEdge, 302);
    staticScene.unloadFont();
  }

  staticScene.pushSprite(0, 0);
}

// ---------------------------------------------------------------------------
// Network polling (tank-hub /api/state)
// ---------------------------------------------------------------------------

void pollTankHub() {
  if (WiFi.status() != WL_CONNECTED) return;

  HTTPClient http;
  http.setTimeout(5000);
  if (!http.begin(TANK_HUB_URL)) return;

  int code = http.GET();
  if (code == HTTP_CODE_OK) {
    JsonDocument doc;
    DeserializationError err = deserializeJson(doc, http.getStream());
    if (!err) {
      app.haveData  = true;
      app.online    = doc["tank"]["online"]    | false;
      app.sensorOk  = doc["tank"]["sensor_ok"] | false;
      app.percent   = doc["tank"]["percent"]   | 0.0f;
      app.litres    = doc["tank"]["litres"]    | 0;

      app.weatherOk = doc["weather"]["ok"]     | false;
      app.tempC     = doc["weather"]["temp_c"] | 0;
      app.rain24hMm = doc["weather"]["rain_24h_mm"] | 0.0f;

      const char* cond = doc["weather"]["condition"] | "fine";
      if      (strcmp(cond, "rain")   == 0) app.weather = W_RAIN;
      else if (strcmp(cond, "wind")   == 0) app.weather = W_WIND;
      else if (strcmp(cond, "cloudy") == 0) app.weather = W_CLOUDY;
      else                                  app.weather = W_FINE;

      const char* tod = doc["scene"]["time_of_day"] | "day";
      if      (strcmp(tod, "night")  == 0) app.tod = TOD_NIGHT;
      else if (strcmp(tod, "golden") == 0) app.tod = TOD_GOLDEN;
      else                                 app.tod = TOD_DAY;

      Serial.printf("State: %.1f%% (%d L) | %dC %s | tod=%s\n",
                    app.percent, app.litres, app.tempC, cond, tod);
    }
  } else {
    Serial.printf("HTTP %d from %s\n", code, TANK_HUB_URL);
  }
  http.end();
}

void updateBacklight() {
  uint8_t target = THEMES[app.tod].brightness;
  if (millis() < wakeUntilMs && target < 220) {
    target = 220;
  }
  tft.setBrightness(target);
}

// ---------------------------------------------------------------------------
// Setup & Main Loop
// ---------------------------------------------------------------------------

void setup() {
  Serial.begin(115200);
  delay(200);
  Serial.println("\nCrowPanel 3.5\" Water Tank Display");
  Serial.printf("PSRAM found: %s (%u bytes free)\n",
                psramFound() ? "YES" : "NO", (unsigned)ESP.getFreePsram());

  Serial.println("1) tft.init()");
  tft.init();
  tft.setRotation(SCREEN_ROTATION);
  tft.setBrightness(240);
  tft.fillScreen(0xF0E7CFu);
  Serial.println("2) tft.fillScreen done");

  // Allocate static full-screen sprite in PSRAM + small fast FX patch
  staticScene.setPsram(true);
  staticScene.setColorDepth(16);
  staticScene.createSprite(480, 320);

  fxPatch.setPsram(true);
  fxPatch.setColorDepth(16);
  fxPatch.createSprite(FX_W, FX_H);

  initParticles();
  renderFullScene();

  WiFi.mode(WIFI_STA);
  WiFi.setHostname(HOSTNAME);
  WiFi.setAutoReconnect(true);
  WiFi.begin(WIFI_SSID, WIFI_PASSWORD);
  lastWifiOkMs = millis();

  ArduinoOTA.setHostname(HOSTNAME);
  ArduinoOTA.begin();
}

void loop() {
  unsigned long now = millis();

  if (WiFi.status() == WL_CONNECTED) {
    lastWifiOkMs = now;
    ArduinoOTA.handle();

    if (lastPollMs == 0 || (now - lastPollMs) >= POLL_MS) {
      lastPollMs = now;
      pollTankHub();
      updateBacklight();
      renderFullScene();
    }
  } else if (now - lastWifiOkMs > 10UL * 60 * 1000) {
    Serial.println("No WiFi for 10 min, restarting");
    ESP.restart();
  }

  // Tap screen to brighten at night & force refresh
  uint16_t tx, ty;
  if (tft.getTouch(&tx, &ty)) {
    wakeUntilMs = now + WAKE_MS;
    updateBacklight();
    if (now - lastPollMs > 3000) {
      lastPollMs = now;
      pollTankHub();
      renderFullScene();
    }
  }

  // Animate ONLY the small 184x190 sky patch (~30 FPS silky smooth!)
  static unsigned long lastFxMs = 0;
  bool hasFx = (app.weather != W_FINE) || THEMES[app.tod].dark;
  if (hasFx && (now - lastFxMs >= 33)) {
    lastFxMs = now;
    updateAndDrawFxPatch(THEMES[app.tod], now * 0.001f);
  }
}
