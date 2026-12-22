// Water Tank — Scriptable Widget for iOS (Home Screen & Lock Screen)
//
// Talks to mhrLab's tank-hub (/api/state) and caches the 1888 Tūī + Pōhutukawa
// background plates locally on the iPhone so refreshes are fast and tiny.
//
// Supports:
//   - Home Screen Medium (4x2)
//   - Home Screen Small  (2x2)
//   - Lock Screen Circular & Rectangular
//
// Optional Widget Parameter: pass an alternate URL (e.g. http://192.168.0.200:8085)
// to override BASE_URL without editing the script.

const BASE_URL = (args.widgetParameter && args.widgetParameter.trim())
  ? args.widgetParameter.trim().replace(/\/+$/, "")
  : "https://mhrlab.tail9844e6.ts.net";

const fm = FileManager.local();
const CACHE_DIR = fm.joinPath(fm.cacheDirectory(), "mhrlab-tank-widget");
if (!fm.fileExists(CACHE_DIR)) fm.createDirectory(CACHE_DIR, true);

const THEMES = {
  day:    { bg: "#f0e7cf", ink: "#1e2623", muted: "#4c554f", water: "#2a6b7d", low: "#b8322c", frame: "#2a312c", hatch: "#2a312c", men: "#1e2623", dark: false },
  golden: { bg: "#e8cfa4", ink: "#211d18", muted: "#594b3d", water: "#265c6e", low: "#b52e27", frame: "#2a312c", hatch: "#2a312c", men: "#1e2623", dark: false },
  night:  { bg: "#14181c", ink: "#e8e0cf", muted: "#99968b", water: "#377d91", low: "#cf4842", frame: "#c7bfae", hatch: "#e8e0cf", men: "#f0e8d8", dark: true  },
};

function dinFont(size) {
  try {
    return new Font("DINAlternate-Bold", size);
  } catch (_) {
    return Font.boldSystemFont(size);
  }
}

function fmtLitres(n) {
  return Math.round(n).toString().replace(/\B(?=(\d{3})+(?!\d))/g, ",") + " L";
}

async function loadState() {
  const cacheFile = fm.joinPath(CACHE_DIR, "state.json");
  try {
    const req = new Request(`${BASE_URL}/api/state`);
    req.timeoutInterval = 8;
    const data = await req.loadJSON();
    fm.writeString(cacheFile, JSON.stringify(data));
    return { data, cached: false };
  } catch (_) {
    if (fm.fileExists(cacheFile)) {
      return { data: JSON.parse(fm.readString(cacheFile)), cached: true };
    }
    return { data: null, cached: true };
  }
}

async function loadPlate(filename) {
  const localPath = fm.joinPath(CACHE_DIR, filename);
  if (fm.fileExists(localPath)) {
    const img = fm.readImage(localPath);
    if (img) return img;
  }
  try {
    const req = new Request(`${BASE_URL}/assets/${filename}`);
    req.timeoutInterval = 10;
    const img = await req.loadImage();
    fm.writeImage(localPath, img);
    return img;
  } catch (_) {
    return null;
  }
}

function drawWeatherIcon(ctx, kind, isNight, x, y, size, colorHex) {
  const c = new Color(colorHex);
  ctx.setStrokeColor(c);
  ctx.setFillColor(new Color(colorHex, 0.18));
  ctx.setLineWidth(1.5);

  if (kind === "fine" && isNight) {
    // True crescent moon (outer arc + inner concave arc meeting at two horns)
    const p = new Path();
    const x0 = x + size * 0.56;
    const y0 = y + size * 0.10;
    const x1 = x + size * 0.86;
    const y1 = y + size * 0.68;
    p.move(new Point(x0, y0));
    // Outer left-bottom curve of crescent
    p.addCurve(
      new Point(x1, y1),
      new Point(x - size * 0.04, y + size * 0.24),
      new Point(x + size * 0.16, y + size * 1.02)
    );
    // Inner concave bite returning to top horn
    p.addCurve(
      new Point(x0, y0),
      new Point(x + size * 0.42, y + size * 0.72),
      new Point(x + size * 0.34, y + size * 0.32)
    );
    p.closeSubpath();
    ctx.addPath(p);
    ctx.fillPath();
    ctx.addPath(p);
    ctx.strokePath();
    return;
  }
  if (kind === "fine") {
    const cx = x + size / 2;
    const cy = y + size / 2;
    const r = size * 0.22;
    const circle = new Path();
    circle.addEllipse(new Rect(cx - r, cy - r, r * 2, r * 2));
    ctx.addPath(circle);
    ctx.fillPath();
    ctx.addPath(circle);
    ctx.strokePath();
    for (let i = 0; i < 8; i++) {
      const a = (i * Math.PI) / 4;
      const ray = new Path();
      ray.move(new Point(cx + Math.cos(a) * (r + 2), cy + Math.sin(a) * (r + 2)));
      ray.addLine(new Point(cx + Math.cos(a) * (r + 4), cy + Math.sin(a) * (r + 4)));
      ctx.addPath(ray);
      ctx.strokePath();
    }
    return;
  }
  if (kind === "wind") {
    // 3 clean staggered wind lines
    for (const [x1, x2, yf] of [[0.08, 0.72, 0.28], [0.08, 0.94, 0.54], [0.22, 0.76, 0.80]]) {
      const l = new Path();
      l.move(new Point(x + size * x1, y + size * yf));
      l.addLine(new Point(x + size * x2, y + size * yf));
      ctx.addPath(l);
      ctx.strokePath();
    }
    return;
  }

  // Real cloud silhouette (for cloudy & rain)
  const cyBase = kind === "rain" ? y + size * 0.66 : y + size * 0.74;
  const cloud = new Path();
  cloud.move(new Point(x + size * 0.22, cyBase));
  cloud.addLine(new Point(x + size * 0.78, cyBase));
  cloud.addCurve(
    new Point(x + size * 0.74, cyBase - size * 0.30),
    new Point(x + size * 0.96, cyBase),
    new Point(x + size * 0.94, cyBase - size * 0.30)
  );
  cloud.addCurve(
    new Point(x + size * 0.34, cyBase - size * 0.34),
    new Point(x + size * 0.70, cyBase - size * 0.56),
    new Point(x + size * 0.38, cyBase - size * 0.54)
  );
  cloud.addCurve(
    new Point(x + size * 0.22, cyBase),
    new Point(x + size * 0.06, cyBase - size * 0.32),
    new Point(x + size * 0.04, cyBase)
  );
  cloud.closeSubpath();
  ctx.addPath(cloud);
  ctx.fillPath();
  ctx.addPath(cloud);
  ctx.strokePath();

  if (kind === "rain") {
    for (const dx of [0.30, 0.52, 0.74]) {
      const drop = new Path();
      drop.move(new Point(x + size * dx, cyBase + size * 0.10));
      drop.addLine(new Point(x + size * dx - 1.5, cyBase + size * 0.28));
      ctx.addPath(drop);
      ctx.strokePath();
    }
  }
}

function drawFlatInkTank(ctx, x, y, w, h, pct, theme, waterHex) {
  const pad = Math.max(2, Math.round(w * 0.08));
  const ix = x + pad;
  const iy = y + pad;
  const iw = w - pad * 2;
  const ih = h - pad * 2;

  // Outer archival frame
  ctx.setStrokeColor(new Color(theme.frame));
  ctx.setLineWidth(1.3);
  const outer = new Path();
  outer.addRect(new Rect(x, y, w, h));
  ctx.addPath(outer);
  ctx.strokePath();

  // Inner box + diagonal hatching in empty air space
  const waterH = Math.max(0, Math.min(ih, (pct / 100) * ih));
  const waterY = iy + (ih - waterH);

  ctx.setStrokeColor(new Color(theme.hatch, 0.14));
  ctx.setLineWidth(0.8);
  const step = 5;
  for (let d = -ih; d < iw + ih; d += step) {
    const x1 = Math.max(ix, ix + d);
    const y1 = iy + Math.max(0, -d);
    const x2 = Math.min(ix + iw, ix + d + ih);
    const y2 = iy + Math.min(ih, iw - d);
    if (x2 > x1 && y2 > y1) {
      const line = new Path();
      line.move(new Point(x1, y1));
      line.addLine(new Point(x2, y2));
      ctx.addPath(line);
      ctx.strokePath();
    }
  }

  // Flat matte ink water fill
  if (waterH > 0.5) {
    ctx.setFillColor(new Color(waterHex));
    ctx.fillRect(new Rect(ix, waterY, iw, waterH));
  }

  // Inner frame stroke
  ctx.setStrokeColor(new Color(theme.frame));
  ctx.setLineWidth(0.9);
  const inner = new Path();
  inner.addRect(new Rect(ix, iy, iw, ih));
  ctx.addPath(inner);
  ctx.strokePath();

  // Meniscus line
  ctx.setStrokeColor(new Color(theme.men));
  ctx.setLineWidth(1.6);
  const men = new Path();
  men.move(new Point(ix, waterY));
  men.addLine(new Point(ix + iw, waterY));
  ctx.addPath(men);
  ctx.strokePath();

  // Quarter ticks on right edge
  for (const frac of [0.25, 0.5, 0.75]) {
    const ty = iy + ih * frac;
    const tickLen = frac === 0.5 ? 6 : 4;
    ctx.setStrokeColor(new Color(theme.men, frac === 0.5 ? 0.7 : 0.5));
    ctx.setLineWidth(frac === 0.5 ? 1.2 : 0.9);
    const tk = new Path();
    tk.move(new Point(ix + iw - tickLen, ty));
    tk.addLine(new Point(ix + iw, ty));
    ctx.addPath(tk);
    ctx.strokePath();
  }
}

async function buildHomeWidget(family, state, isCached) {
  const isSmall = family === "small";
  const W = isSmall ? 150 : 320;
  const H = 150;

  const tod = (state && state.scene && state.scene.time_of_day) || "day";
  const theme = THEMES[tod] || THEMES.day;

  const tank = (state && state.tank) || {};
  const weather = (state && state.weather) || {};
  const ok = Boolean(tank.online && tank.sensor_ok);
  const pct = ok ? Math.max(0, Math.min(100, Math.round(tank.percent || 0))) : 0;
  const litres = ok ? Math.round(tank.litres || 0) : 0;
  const isLow = ok && pct <= 20;
  const waterHex = isLow ? theme.low : theme.water;

  const plateName = `${isSmall ? "widget_sm" : "widget_med"}_${tod}.jpg`;
  const plate = await loadPlate(plateName);

  const ctx = new DrawContext();
  ctx.size = new Size(W, H);
  ctx.opaque = true;
  ctx.respectScreenScale = true;

  ctx.setFillColor(new Color(theme.bg));
  ctx.fillRect(new Rect(0, 0, W, H));
  if (plate) {
    ctx.drawImageInRect(plate, new Rect(0, 0, W, H));
  }

  // Weather top-right (icon hugs temp cleanly regardless of 1- or 2-digit temp)
  if (weather.ok && weather.temp_c !== null && weather.temp_c !== undefined) {
    const tempStr = `${weather.temp_c}°`;
    const iconSize = isSmall ? 13 : 15;
    const fontSize = isSmall ? 14 : 16;
    const rightMargin = 12;
    const estTextW = Math.round(tempStr.length * fontSize * 0.52);

    ctx.setFont(dinFont(fontSize));
    ctx.setTextColor(new Color(theme.ink));
    ctx.setTextAlignedRight();
    ctx.drawTextInRect(tempStr, new Rect(W - rightMargin - 44, 10, 44, 20));
    drawWeatherIcon(
      ctx,
      weather.condition || "fine",
      theme.dark,
      W - rightMargin - estTextW - 5 - iconSize,
      10,
      iconSize,
      theme.ink
    );

    if ((weather.rain_24h_mm || 0) >= 0.5) {
      ctx.setFont(dinFont(isSmall ? 10 : 11));
      ctx.setTextColor(new Color(waterHex));
      ctx.setTextAlignedRight();
      ctx.drawTextInRect(`${Math.round(weather.rain_24h_mm)} mm`, new Rect(W - rightMargin - 54, 28, 54, 14));
    }
  }

  const pctStr = ok ? `${pct}%` : "--%";
  const litStr = ok ? (isSmall ? `${(litres / 1000).toFixed(1)}k L` : fmtLitres(litres)) : "Check";

  if (isSmall) {
    // Small 2x2: slim tank on bottom-right, big % + litres bottom-left
    drawFlatInkTank(ctx, W - 38, H - 86, 26, 74, pct, theme, waterHex);

    if (!ok || isCached) {
      const badge = !ok ? "CHECK" : "OFFLINE";
      ctx.setFillColor(new Color("#b8292f"));
      const pill = new Path();
      pill.addRoundedRect(new Rect(12, H - 74, 48, 14), 3, 3);
      ctx.addPath(pill);
      ctx.fillPath();
      ctx.setFont(dinFont(9));
      ctx.setTextColor(new Color("#ffffff"));
      ctx.setTextAlignedCenter();
      ctx.drawTextInRect(badge, new Rect(12, H - 73, 48, 12));
    }

    ctx.setTextAlignedLeft();
    ctx.setFont(dinFont(30));
    ctx.setTextColor(new Color(theme.ink));
    ctx.drawTextInRect(pctStr, new Rect(12, H - 55, 92, 34));

    ctx.setFont(dinFont(12));
    ctx.setTextColor(new Color(theme.muted));
    ctx.drawTextInRect(litStr, new Rect(12, H - 24, 92, 16));
  } else {
    // Medium 4x2: Flat-Ink tank on bottom-right, big % + litres aligned to W - 58
    const rightEdge = W - 58;
    drawFlatInkTank(ctx, W - 48, H - 104, 36, 92, pct, theme, waterHex);

    if (!ok || isCached) {
      const badgeText = !ok ? "CHECK SENSOR" : "OFFLINE";
      const pillW = !ok ? 80 : 52;
      ctx.setFillColor(new Color("#b8292f"));
      const pill = new Path();
      pill.addRoundedRect(new Rect(rightEdge - pillW, H - 82, pillW, 15), 3, 3);
      ctx.addPath(pill);
      ctx.fillPath();
      ctx.setFont(dinFont(9));
      ctx.setTextColor(new Color("#ffffff"));
      ctx.setTextAlignedCenter();
      ctx.drawTextInRect(badgeText, new Rect(rightEdge - pillW, H - 80, pillW, 13));
    }

    ctx.setTextAlignedRight();
    ctx.setFont(dinFont(40));
    ctx.setTextColor(new Color(theme.ink));
    ctx.drawTextInRect(pctStr, new Rect(rightEdge - 124, H - 64, 124, 42));

    ctx.setFont(dinFont(13));
    ctx.setTextColor(new Color(theme.muted));
    ctx.drawTextInRect(litStr, new Rect(rightEdge - 124, H - 26, 124, 18));
  }

  const w = new ListWidget();
  w.setPadding(0, 0, 0, 0);
  w.backgroundImage = ctx.getImage();
  w.url = BASE_URL;
  w.refreshAfterDate = new Date(Date.now() + 15 * 60 * 1000);
  return w;
}

function buildLockScreenWidget(family, state) {
  const tank = (state && state.tank) || {};
  const weather = (state && state.weather) || {};
  const ok = Boolean(tank.online && tank.sensor_ok);
  const pct = ok ? Math.max(0, Math.min(100, Math.round(tank.percent || 0))) : 0;
  const litres = ok ? Math.round(tank.litres || 0) : 0;

  const w = new ListWidget();
  w.url = BASE_URL;
  w.refreshAfterDate = new Date(Date.now() + 15 * 60 * 1000);

  if (family === "accessoryInline") {
    const t = w.addText(ok ? `Tank ${pct}% · ${fmtLitres(litres)}` : "Tank: Check sensor");
    t.font = Font.systemFont(13);
    return w;
  }

  if (family === "accessoryCircular") {
    const ctx = new DrawContext();
    ctx.size = new Size(64, 64);
    ctx.opaque = false;
    ctx.respectScreenScale = true;

    // Background ring
    ctx.setStrokeColor(new Color("#ffffff", 0.25));
    ctx.setLineWidth(5);
    const bg = new Path();
    bg.addEllipse(new Rect(6, 6, 52, 52));
    ctx.addPath(bg);
    ctx.strokePath();

    // Progress arc (only when healthy and > 0%)
    if (ok && pct > 0) {
      const steps = Math.max(1, Math.round((pct / 100) * 40));
      ctx.setStrokeColor(new Color("#ffffff", 0.95));
      ctx.setLineWidth(5);
      const arc = new Path();
      for (let i = 0; i <= steps; i++) {
        const a = -Math.PI / 2 + (i / 40) * Math.PI * 2;
        const px = 32 + Math.cos(a) * 26;
        const py = 32 + Math.sin(a) * 26;
        if (i === 0) arc.move(new Point(px, py)); else arc.addLine(new Point(px, py));
      }
      ctx.addPath(arc);
      ctx.strokePath();
    }

    ctx.setFont(dinFont(16));
    ctx.setTextColor(Color.white());
    ctx.setTextAlignedCenter();
    ctx.drawTextInRect(ok ? `${pct}%` : "ERR", new Rect(4, 23, 56, 20));

    w.addImage(ctx.getImage());
    return w;
  }

  // accessoryRectangular (or accessoryInline fallback)
  w.setPadding(2, 4, 2, 4);
  const line1 = w.addText(ok ? `${pct}% · ${fmtLitres(litres)}` : "Check sensor");
  line1.font = dinFont(15);
  line1.textColor = Color.white();

  if (weather.ok && weather.temp_c !== null) {
    const rainBit = (weather.rain_24h_mm || 0) >= 0.5 ? ` · ${Math.round(weather.rain_24h_mm)} mm` : ` · ${weather.label || "Fine"}`;
    const line2 = w.addText(`${weather.temp_c}°${rainBit}`);
    line2.font = Font.systemFont(11);
    line2.textOpacity = 0.8;
  }

  w.addSpacer(4);
  const barCtx = new DrawContext();
  barCtx.size = new Size(148, 6);
  barCtx.opaque = false;
  barCtx.respectScreenScale = true;
  barCtx.setFillColor(new Color("#ffffff", 0.25));
  const bgBar = new Path();
  bgBar.addRoundedRect(new Rect(0, 0, 148, 6), 2, 2);
  barCtx.addPath(bgBar);
  barCtx.fillPath();

  const fillW = Math.max(0, Math.round((pct / 100) * 148));
  if (fillW > 0) {
    barCtx.setFillColor(Color.white());
    const fgBar = new Path();
    fgBar.addRoundedRect(new Rect(0, 0, fillW, 6), 2, 2);
    barCtx.addPath(fgBar);
    barCtx.fillPath();
  }
  w.addImage(barCtx.getImage());
  return w;
}

// ---------------------------------------------------------------------------
// Entrypoint
// ---------------------------------------------------------------------------

const { data, cached } = await loadState();
const family = config.widgetFamily || "medium";

const widget = (family === "accessoryCircular" || family === "accessoryRectangular" || family === "accessoryInline")
  ? buildLockScreenWidget(family, data)
  : await buildHomeWidget(family, data, cached);

if (config.runsInWidget) {
  Script.setWidget(widget);
} else {
  await widget.presentMedium();
}
Script.complete();
