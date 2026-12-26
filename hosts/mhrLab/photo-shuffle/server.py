#!/usr/bin/env python3
"""mhrLab Immich photo shuffle web app + on-demand 1080p HLS AirPlay streamer.

Reads photos directly from the Immich library on disk (default /tank/photos),
skipping Immich's internal thumbnail/video/profile/backup directories. Serves:
  - Interactive full-screen web slideshow (/)
  - On-demand 1080p H.264/AAC HLS stream (/hls/stream.m3u8) for native Safari
    AirPlay casting to Apple TV / AirPlay 2 TVs (spins down ffmpeg when idle).
"""

from __future__ import annotations

import hashlib
import io
import json
import logging
import mimetypes
import os
import queue
import random
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from collections import OrderedDict
from datetime import datetime
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlparse

from PIL import ExifTags, Image, ImageDraw, ImageFilter, ImageFont, ImageOps

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(message)s",
    datefmt="%Y-%m-%d %H:%M:%S",
)
log = logging.getLogger("photo-shuffle")

# Configuration from environment
BIND_HOST = os.environ.get("SHUFFLE_BIND_HOST", "0.0.0.0")
BIND_PORT = int(os.environ.get("SHUFFLE_BIND_PORT", "8086"))
PHOTOS_ROOT = Path(os.environ.get("SHUFFLE_PHOTOS_ROOT", "/tank/photos"))
STATIC_DIR = Path(__file__).resolve().parent / "static"
RESCAN_INTERVAL_SEC = int(os.environ.get("SHUFFLE_RESCAN_INTERVAL", "600"))
HLS_IDLE_TIMEOUT_SEC = int(os.environ.get("SHUFFLE_HLS_IDLE_TIMEOUT", "300"))
DEFAULT_SLIDE_SEC = int(os.environ.get("SHUFFLE_SLIDE_SECONDS", "8"))
HLS_WIDTH = int(os.environ.get("SHUFFLE_HLS_WIDTH", "1920"))
HLS_HEIGHT = int(os.environ.get("SHUFFLE_HLS_HEIGHT", "1080"))
HLS_FPS = int(os.environ.get("SHUFFLE_HLS_FPS", "24"))
HLS_SEG_TIME = int(os.environ.get("SHUFFLE_HLS_SEG_TIME", "4"))
HLS_DISPLAY_DELAY_SEC = float(os.environ.get("SHUFFLE_HLS_DISPLAY_DELAY", "10.0"))

IMAGE_EXTS = {
    ".jpg",
    ".jpeg",
    ".png",
    ".webp",
    ".heic",
    ".heif",
    ".avif",
    ".bmp",
    ".tif",
    ".tiff",
    ".gif",
}

# Immich internal directories under /tank/photos that are not original photos.
SKIP_TOP_DIRS = {
    "thumbs",
    "encoded-video",
    "profile",
    "backups",
    "trash",
}

EXIF_DATETIME_ORIGINAL = 36867
EXIF_DATETIME = 306

HEIF_CONVERT_BIN = shutil.which("heif-convert")
FFMPEG_BIN = shutil.which("ffmpeg") or "ffmpeg"


def _find_font(size: int) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    candidates = [
        os.environ.get("SHUFFLE_FONT_PATH", ""),
        "/run/current-system/sw/share/X11/fonts/DejaVuSans.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/System/Library/Fonts/Helvetica.ttc",
        "/System/Library/Fonts/SFNS.ttf",
    ]
    for path in candidates:
        if path and os.path.isfile(path):
            try:
                return ImageFont.truetype(path, size)
            except OSError:
                continue
    return ImageFont.load_default()


_RE_PATH_DATE = re.compile(r"(?:^|[/_-])((?:19|20)\d{2})-(\d{2})-(\d{2})(?:[/_.-]|$)")
_RE_COMPACT_DATE = re.compile(r"(?:^|[/_-])((?:19|20)\d{2})(\d{2})(\d{2})(?:[/_.-]|$)")


def _date_from_path(path: Path) -> datetime | None:
    """Extract a real photo date from Immich's YYYY-MM-DD folder or filename."""
    s = str(path)
    for rx in (_RE_PATH_DATE, _RE_COMPACT_DATE):
        m = rx.search(s)
        if m:
            try:
                y, mo, d = int(m.group(1)), int(m.group(2)), int(m.group(3))
                if 1990 <= y <= 2035:
                    return datetime(y, mo, d)
            except ValueError:
                continue
    return None


def _extract_photo_date(img: Image.Image, path: Path) -> str:
    """Return a friendly date string like '14 Dec 2024' from EXIF or Immich path.
    Never falls back to file mtime (which is often the bulk-import date)."""
    try:
        exif = img.getexif()
        raw = exif.get(EXIF_DATETIME_ORIGINAL) or exif.get(EXIF_DATETIME)
        if not raw and hasattr(exif, "get_ifd"):
            exif_ifd = exif.get_ifd(ExifTags.IFD.Exif)
            raw = exif_ifd.get(EXIF_DATETIME_ORIGINAL)
        if isinstance(raw, str) and len(raw) >= 10:
            dt = datetime.strptime(raw[:10], "%Y:%m:%d")
            if 1990 <= dt.year <= 2035:
                return dt.strftime("%-d %b %Y")
    except Exception:
        pass
    dt = _date_from_path(path)
    if dt is not None:
        return dt.strftime("%-d %b %Y")
    return ""


def load_image(path: Path) -> tuple[Image.Image, str]:
    """Open an image file (including HEIC/AVIF via heif-convert or ffmpeg fallback),
    apply EXIF orientation, and return (RGB Image, formatted date)."""
    ext = path.suffix.lower()
    img: Image.Image | None = None
    date_str = ""

    if ext not in {".heic", ".heif", ".avif"}:
        try:
            with Image.open(path) as raw:
                date_str = _extract_photo_date(raw, path)
                img = ImageOps.exif_transpose(raw).convert("RGB")
        except Exception:
            img = None

    if img is None and ext in {".heic", ".heif"} and HEIF_CONVERT_BIN:
        with tempfile.TemporaryDirectory(prefix="heif_") as td:
            out_jpg = Path(td) / "out.jpg"
            proc = subprocess.run(
                [HEIF_CONVERT_BIN, "-q", "92", str(path), str(out_jpg)],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=20,
            )
            if proc.returncode == 0 and out_jpg.exists():
                with Image.open(out_jpg) as raw:
                    date_str = _extract_photo_date(raw, path)
                    img = ImageOps.exif_transpose(raw).convert("RGB")

    if img is None:
        # Universal fallback via ffmpeg (handles HEIC, AVIF, exotic TIFF/WebP, etc.)
        proc = subprocess.run(
            [
                FFMPEG_BIN,
                "-hide_banner",
                "-loglevel",
                "error",
                "-i",
                str(path),
                "-frames:v",
                "1",
                "-f",
                "image2pipe",
                "-vcodec",
                "mjpeg",
                "-q:v",
                "3",
                "pipe:1",
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=25,
        )
        if proc.returncode == 0 and proc.stdout:
            with Image.open(io.BytesIO(proc.stdout)) as raw:
                date_str = _extract_photo_date(raw, path)
                img = ImageOps.exif_transpose(raw).convert("RGB")

    if img is None:
        raise ValueError(f"Unable to decode image: {path}")

    return img, date_str


def render_web_jpeg(path: Path, max_dim: int = 1920) -> tuple[bytes, str]:
    """Return (jpeg_bytes, date_str) scaled cleanly for browser display."""
    img, date_str = load_image(path)
    if max(img.size) > max_dim:
        img.thumbnail((max_dim, max_dim), Image.Resampling.LANCZOS)
    buf = io.BytesIO()
    img.save(buf, format="JPEG", quality=88, optimize=True)
    return buf.getvalue(), date_str


def render_tv_frame(
    path: Path,
    width: int = HLS_WIDTH,
    height: int = HLS_HEIGHT,
    show_date: bool = True,
) -> tuple[bytes, str]:
    """Composite a photo onto a 16:9 TV frame with a blurred ambient backdrop."""
    img, date_str = load_image(path)
    iw, ih = img.size

    # Blurred darkened background filling the full 16:9 canvas.
    # Blur at 1/4 resolution then upscale: visually identical, ~16x faster on CPU.
    bw, bh = max(1, width // 4), max(1, height // 4)
    bg_scale = max(bw / iw, bh / ih)
    bg_w = max(bw, int(iw * bg_scale))
    bg_h = max(bh, int(ih * bg_scale))
    bg_small = img.resize((bg_w, bg_h), Image.Resampling.BILINEAR)
    left = (bg_w - bw) // 2
    top = (bg_h - bh) // 2
    bg_small = bg_small.crop((left, top, left + bw, top + bh))
    bg_small = bg_small.filter(ImageFilter.GaussianBlur(radius=9))
    bg = bg_small.resize((width, height), Image.Resampling.BILINEAR)
    # Darken backdrop so the foreground photo pops
    bg = Image.blend(bg, Image.new("RGB", (width, height), (0, 0, 0)), 0.52)

    # Sharp foreground photo fitted inside the frame
    fg_scale = min(width / iw, height / ih)
    fg_w = max(1, int(iw * fg_scale))
    fg_h = max(1, int(ih * fg_scale))
    fg = img.resize((fg_w, fg_h), Image.Resampling.LANCZOS)
    fx = (width - fg_w) // 2
    fy = (height - fg_h) // 2
    bg.paste(fg, (fx, fy))

    if show_date and date_str:
        draw = ImageDraw.Draw(bg, "RGBA")
        font = _find_font(max(24, height // 36))
        bbox = draw.textbbox((0, 0), date_str, font=font)
        tw = bbox[2] - bbox[0]
        th = bbox[3] - bbox[1]
        pad_x, pad_y = 20, 12
        margin_x, margin_y = 44, 36
        x1 = width - margin_x - tw - pad_x * 2
        y1 = height - margin_y - th - pad_y * 2
        x2 = width - margin_x
        y2 = height - margin_y
        draw.rounded_rectangle(
            [x1, y1, x2, y2],
            radius=12,
            fill=(0, 0, 0, 140),
        )
        draw.text(
            (x1 + pad_x, y1 + pad_y - bbox[1]),
            date_str,
            font=font,
            fill=(255, 255, 255, 235),
        )

    buf = io.BytesIO()
    bg.save(buf, format="JPEG", quality=86)
    return buf.getvalue(), date_str


def render_placeholder_frame(
    message: str, width: int = HLS_WIDTH, height: int = HLS_HEIGHT
) -> bytes:
    img = Image.new("RGB", (width, height), (14, 15, 18))
    draw = ImageDraw.Draw(img)
    font = _find_font(max(28, height // 24))
    bbox = draw.textbbox((0, 0), message, font=font)
    tw = bbox[2] - bbox[0]
    th = bbox[3] - bbox[1]
    draw.text(
        ((width - tw) // 2, (height - th) // 2),
        message,
        font=font,
        fill=(210, 214, 222),
    )
    buf = io.BytesIO()
    img.save(buf, format="JPEG", quality=85)
    return buf.getvalue()


class PhotoLibrary:
    """Scans PHOTOS_ROOT for images and provides a non-repeating shuffled deck."""

    def __init__(self, root: Path) -> None:
        self.root = root
        self._lock = threading.RLock()
        self._by_id: dict[str, Path] = {}
        self._ordered: list[str] = []
        self._ordered_index: dict[str, int] = {}
        self._deck: list[str] = []
        self._cursor = 0
        self._scanning = False
        self._last_scan: float = 0.0
        self._cache: OrderedDict[tuple[str, int], tuple[bytes, str]] = OrderedDict()
        self._cache_max = 24

    def scan(self) -> int:
        with self._lock:
            if self._scanning:
                return len(self._by_id)
            self._scanning = True

        t0 = time.monotonic()
        found: dict[str, Path] = {}
        sortable: list[tuple[str, str, str]] = []
        try:
            if self.root.exists():
                for dirpath, dirnames, filenames in os.walk(self.root):
                    rel_dir = Path(dirpath).relative_to(self.root)
                    # Skip hidden directories and Immich internal directories at top level
                    if len(rel_dir.parts) == 0:
                        dirnames[:] = [
                            d
                            for d in dirnames
                            if not d.startswith(".") and d not in SKIP_TOP_DIRS
                        ]
                    else:
                        dirnames[:] = [d for d in dirnames if not d.startswith(".")]

                    for fname in filenames:
                        if fname.startswith("."):
                            continue
                        ext = os.path.splitext(fname)[1].lower()
                        if ext not in IMAGE_EXTS:
                            continue
                        full = Path(dirpath) / fname
                        rel_str = str(full.relative_to(self.root))
                        pid = hashlib.sha1(rel_str.encode("utf-8")).hexdigest()[:16]
                        dt = _date_from_path(full)
                        date_key = dt.strftime("%Y-%m-%d") if dt else "9999-99-99"
                        found[pid] = full
                        sortable.append((date_key, rel_str, pid))
        except Exception as exc:
            log.error("Error scanning %s: %s", self.root, exc)
        finally:
            sortable.sort(key=lambda item: (item[0], item[1]))
            ordered = [pid for _, _, pid in sortable]
            ordered_index = {pid: i for i, pid in enumerate(ordered)}
            elapsed = time.monotonic() - t0
            with self._lock:
                self._by_id = found
                self._ordered = ordered
                self._ordered_index = ordered_index
                ids = list(ordered)
                random.shuffle(ids)
                self._deck = ids
                self._cursor = 0
                self._last_scan = time.time()
                self._scanning = False
            log.info("Scanned %s: %d photos in %.2fs", self.root, len(found), elapsed)
        return len(found)

    def count(self) -> int:
        with self._lock:
            return len(self._by_id)

    def status(self) -> dict[str, Any]:
        with self._lock:
            return {
                "count": len(self._by_id),
                "scanning": self._scanning,
                "last_scan": int(self._last_scan),
                "root": str(self.root),
            }

    def reshuffle(self) -> None:
        with self._lock:
            random.shuffle(self._deck)
            self._cursor = 0

    def next_ids(
        self, n: int = 30, mode: str = "shuffle", after: str | None = None
    ) -> list[str]:
        with self._lock:
            if mode == "ordered":
                total = len(self._ordered)
                if total == 0:
                    return []
                start = 0
                if after and after in self._ordered_index:
                    start = (self._ordered_index[after] + 1) % total
                count = min(n, total)
                return [self._ordered[(start + i) % total] for i in range(count)]

            if not self._deck:
                return []
            out: list[str] = []
            for _ in range(min(n, len(self._deck))):
                if self._cursor >= len(self._deck):
                    random.shuffle(self._deck)
                    self._cursor = 0
                out.append(self._deck[self._cursor])
                self._cursor += 1
            return out

    def prev_ordered_id(self, before: str) -> str | None:
        with self._lock:
            total = len(self._ordered)
            if total == 0 or before not in self._ordered_index:
                return None
            idx = (self._ordered_index[before] - 1) % total
            return self._ordered[idx]

    def next_ordered_path(self, after: str | None) -> tuple[str, Path] | None:
        ids = self.next_ids(1, mode="ordered", after=after)
        if not ids:
            return None
        pid = ids[0]
        with self._lock:
            path = self._by_id.get(pid)
        return (pid, path) if path else None

    def next_random_path(self) -> tuple[str, Path] | None:
        ids = self.next_ids(1, mode="shuffle")
        if not ids:
            return None
        pid = ids[0]
        with self._lock:
            path = self._by_id.get(pid)
        return (pid, path) if path else None

    def get_path(self, pid: str) -> Path | None:
        with self._lock:
            return self._by_id.get(pid)

    def get_web_jpeg(self, pid: str, max_dim: int = 1920) -> tuple[bytes, str] | None:
        path = self.get_path(pid)
        if not path or not path.exists():
            return None
        key = (pid, max_dim)
        with self._lock:
            cached = self._cache.get(key)
            if cached is not None:
                self._cache.move_to_end(key)
                return cached
        data = render_web_jpeg(path, max_dim=max_dim)
        with self._lock:
            self._cache[key] = data
            self._cache.move_to_end(key)
            while len(self._cache) > self._cache_max:
                self._cache.popitem(last=False)
        return data


class HLSStreamer:
    """On-demand 1080p H.264/AAC HLS slideshow generator for native AirPlay."""

    def __init__(self, library: PhotoLibrary) -> None:
        self.library = library
        self._lock = threading.RLock()
        self._proc: subprocess.Popen[bytes] | None = None
        self._feeder: threading.Thread | None = None
        self._prefetcher: threading.Thread | None = None
        self._frame_q: queue.Queue[tuple[bytes, str, str]] = queue.Queue(maxsize=2)
        self._stop_event = threading.Event()
        self._skip_event = threading.Event()
        self._hls_dir: Path | None = None
        self._last_access: float = 0.0
        self._slide_seconds: int = max(3, DEFAULT_SLIDE_SEC)
        self._show_date: bool = True
        self._mode: str = "shuffle"
        self._current_date: str = ""
        self._current_id: str = ""
        self._start_id: str = ""
        self._prefetch_after_id: str = ""
        # Timeline of (monotonic_ts, pid) fed to ffmpeg so we can report which
        # photo is actually visible on the TV after its HLS playback buffer.
        self._timeline: list[tuple[float, str]] = []

    def touch(self) -> None:
        with self._lock:
            self._last_access = time.monotonic()

    def configure(
        self,
        slide_seconds: int | None = None,
        show_date: bool | None = None,
        mode: str | None = None,
        anchor_id: str | None = None,
    ) -> dict[str, Any]:
        with self._lock:
            if slide_seconds is not None:
                self._slide_seconds = max(3, min(120, int(slide_seconds)))
            if show_date is not None:
                self._show_date = bool(show_date)
            if mode in ("shuffle", "ordered") and mode != self._mode:
                self._mode = mode
                self._prefetch_after_id = self._current_id
                # Drain prefetched frames so the new mode takes effect immediately
                while True:
                    try:
                        self._frame_q.get_nowait()
                    except queue.Empty:
                        break
            if anchor_id and self.library.get_path(anchor_id) is not None:
                self._current_id = anchor_id
                self._prefetch_after_id = anchor_id
                if self._proc is None or self._proc.poll() is not None:
                    self._start_id = anchor_id
            return self.status()

    def skip_next(self) -> None:
        self._skip_event.set()

    def _tv_id_locked(self) -> str:
        if not self._timeline:
            return self._current_id
        target_ts = time.monotonic() - HLS_DISPLAY_DELAY_SEC
        chosen = self._timeline[0][1]
        for ts, pid in self._timeline:
            if ts <= target_ts:
                chosen = pid
            else:
                break
        return chosen

    def status(self) -> dict[str, Any]:
        with self._lock:
            active = self._proc is not None and self._proc.poll() is None
            return {
                "active": active,
                "slide_seconds": self._slide_seconds,
                "show_date": self._show_date,
                "mode": self._mode,
                "current_date": self._current_date,
                "current_id": self._current_id,
                "tv_id": self._tv_id_locked(),
            }

    def ensure_started(self, wait_ready_sec: float = 12.0) -> Path | None:
        self.touch()
        with self._lock:
            if self._proc is None or self._proc.poll() is not None:
                self._start_locked()
            hls_dir = self._hls_dir

        if hls_dir is None or wait_ready_sec <= 0:
            return hls_dir

        # Wait briefly until stream.m3u8 exists and lists at least one segment
        playlist = hls_dir / "stream.m3u8"
        deadline = time.monotonic() + wait_ready_sec
        while time.monotonic() < deadline:
            if playlist.exists():
                try:
                    text = playlist.read_text(encoding="utf-8")
                    if ".ts" in text:
                        return hls_dir
                except OSError:
                    pass
            time.sleep(0.15)
        return hls_dir

    def _start_locked(self) -> None:
        self._stop_locked()
        self._hls_dir = Path(tempfile.mkdtemp(prefix="photo_shuffle_hls_"))
        self._stop_event.clear()
        self._skip_event.clear()

        seg_pattern = str(self._hls_dir / "seg_%06d.ts")
        playlist_path = str(self._hls_dir / "stream.m3u8")

        cmd = [
            FFMPEG_BIN,
            "-hide_banner",
            "-loglevel",
            "warning",
            "-f",
            "image2pipe",
            "-vcodec",
            "mjpeg",
            "-framerate",
            "1",
            "-i",
            "pipe:0",
            "-f",
            "lavfi",
            "-i",
            "anullsrc=channel_layout=stereo:sample_rate=48000",
            "-vf",
            f"fps={HLS_FPS},scale=in_range=full:out_range=tv:out_color_matrix=bt709,format=yuv420p",
            "-c:v",
            "libx264",
            "-preset",
            "superfast",
            "-tune",
            "stillimage",
            "-profile:v",
            "main",
            "-level",
            "4.0",
            "-crf",
            "24",
            "-maxrate",
            "4000k",
            "-bufsize",
            "8000k",
            "-pix_fmt",
            "yuv420p",
            "-color_range",
            "tv",
            "-colorspace",
            "bt709",
            "-color_primaries",
            "bt709",
            "-color_trc",
            "bt709",
            "-g",
            str(HLS_FPS * 2),
            "-keyint_min",
            str(HLS_FPS * 2),
            "-sc_threshold",
            "0",
            "-c:a",
            "aac",
            "-b:a",
            "64k",
            "-ac",
            "2",
            "-shortest",
            "-f",
            "hls",
            "-hls_time",
            str(HLS_SEG_TIME),
            "-hls_list_size",
            "8",
            "-hls_flags",
            "delete_segments+independent_segments+temp_file",
            "-hls_segment_filename",
            seg_pattern,
            playlist_path,
        ]
        log.info("Starting on-demand HLS stream in %s", self._hls_dir)
        self._proc = subprocess.Popen(
            cmd,
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
        )
        self._frame_q = queue.Queue(maxsize=2)
        self._prefetcher = threading.Thread(
            target=self._prefetch_loop,
            daemon=True,
            name="hls-prefetch",
        )
        self._prefetcher.start()
        self._feeder = threading.Thread(
            target=self._feed_loop,
            args=(self._proc,),
            daemon=True,
            name="hls-feeder",
        )
        self._feeder.start()

    def _next_frame(self) -> tuple[bytes, str, str]:
        with self._lock:
            show_date = self._show_date
            mode = self._mode
            after_id = self._prefetch_after_id or self._current_id or None
            start_id = self._start_id
            self._start_id = ""

        # If starting fresh from a specific photo on the user's screen, show it first
        if start_id:
            path = self.library.get_path(start_id)
            if path and path.exists():
                try:
                    frame, date_str = render_tv_frame(
                        path, width=HLS_WIDTH, height=HLS_HEIGHT, show_date=show_date
                    )
                    with self._lock:
                        self._prefetch_after_id = start_id
                    return frame, start_id, date_str
                except Exception as exc:
                    log.warning("Skipping unreadable start photo %s: %s", path, exc)

        # Try up to 10 photos in case a file is corrupt/unreadable
        for _ in range(10):
            if mode == "ordered":
                picked = self.library.next_ordered_path(after_id)
            else:
                picked = self.library.next_random_path()
            if picked is None:
                break
            pid, path = picked
            after_id = pid
            try:
                frame, date_str = render_tv_frame(
                    path, width=HLS_WIDTH, height=HLS_HEIGHT, show_date=show_date
                )
                with self._lock:
                    self._prefetch_after_id = pid
                return frame, pid, date_str
            except Exception as exc:
                log.warning("Skipping unreadable photo %s: %s", path, exc)

        return render_placeholder_frame("No photos found in library"), "", ""

    def _prefetch_loop(self) -> None:
        """Continuously pre-render upcoming TV frames off the ffmpeg feed thread
        so slow HEIC/large JPEG decodes never stall the HLS segment clock."""
        while not self._stop_event.is_set():
            if self._frame_q.full():
                self._stop_event.wait(0.2)
                continue
            item = self._next_frame()
            while not self._stop_event.is_set():
                try:
                    self._frame_q.put(item, timeout=0.3)
                    break
                except queue.Full:
                    continue

    def _pull_frame(self) -> tuple[bytes, str, str]:
        try:
            return self._frame_q.get(timeout=0.5)
        except queue.Empty:
            return self._next_frame()

    def _feed_loop(self, proc: subprocess.Popen[bytes]) -> None:
        assert proc.stdin is not None
        frame_bytes, pid, date_str = self._pull_frame()
        now = time.monotonic()
        with self._lock:
            self._current_id = pid
            self._current_date = date_str
            self._timeline = [(now, pid)] if pid else []

        # Burst the first 2 segments immediately so AirPlay starts quickly
        burst_frames = HLS_SEG_TIME * 2
        ticks_on_slide = 0
        next_tick = time.monotonic()

        try:
            while not self._stop_event.is_set() and proc.poll() is None:
                # Idle shutdown check
                with self._lock:
                    idle = time.monotonic() - self._last_access
                    slide_sec = self._slide_seconds
                if idle > HLS_IDLE_TIMEOUT_SEC:
                    log.info("HLS stream idle for %.0fs, stopping ffmpeg", idle)
                    break

                if self._skip_event.is_set() or ticks_on_slide >= slide_sec:
                    self._skip_event.clear()
                    # Non-blocking grab if prefetched; keep current frame if still decoding
                    try:
                        frame_bytes, pid, date_str = self._frame_q.get_nowait()
                        now = time.monotonic()
                        with self._lock:
                            self._current_id = pid
                            self._current_date = date_str
                            if pid:
                                self._timeline.append((now, pid))
                                if len(self._timeline) > 30:
                                    self._timeline = self._timeline[-30:]
                        ticks_on_slide = 0
                    except queue.Empty:
                        pass

                proc.stdin.write(frame_bytes)
                proc.stdin.flush()
                ticks_on_slide += 1

                if burst_frames > 0:
                    burst_frames -= 1
                    next_tick = time.monotonic()
                else:
                    next_tick += 1.0
                    wait = next_tick - time.monotonic()
                    if wait < -2.0:
                        next_tick = time.monotonic()
                        wait = 0.0
                    if wait > 0 and self._stop_event.wait(wait):
                        break
        except (BrokenPipeError, OSError):
            pass
        finally:
            try:
                proc.stdin.close()
            except OSError:
                pass
            with self._lock:
                if self._proc is proc:
                    self._stop_locked()

    def stop(self) -> None:
        with self._lock:
            self._stop_locked()

    def _stop_locked(self) -> None:
        self._stop_event.set()
        proc = self._proc
        self._proc = None
        if proc is not None:
            try:
                if proc.stdin and not proc.stdin.closed:
                    proc.stdin.close()
            except OSError:
                pass
            try:
                proc.terminate()
                proc.wait(timeout=4)
            except Exception:
                try:
                    proc.kill()
                except OSError:
                    pass
            if proc.stderr:
                try:
                    err = proc.stderr.read().decode("utf-8", errors="replace").strip()
                    if err:
                        log.debug("ffmpeg stderr: %s", err[-500:])
                except OSError:
                    pass
        if self._hls_dir and self._hls_dir.exists():
            shutil.rmtree(self._hls_dir, ignore_errors=True)
        self._hls_dir = None

    def get_file(self, filename: str) -> tuple[bytes, str] | None:
        if "/" in filename or "\\" in filename or ".." in filename:
            return None
        if filename == "master.m3u8":
            # Kick off ffmpeg asynchronously and return master playlist immediately
            # so Safari's AirPlay picker never lags waiting for first-frame encode.
            self.ensure_started(wait_ready_sec=0)
            master = (
                "#EXTM3U\n"
                "#EXT-X-VERSION:6\n"
                "#EXT-X-INDEPENDENT-SEGMENTS\n"
                f'#EXT-X-STREAM-INF:BANDWIDTH=4000000,AVERAGE-BANDWIDTH=1500000,RESOLUTION={HLS_WIDTH}x{HLS_HEIGHT},FRAME-RATE={HLS_FPS}.000,CODECS="avc1.4d4028,mp4a.40.2"\n'
                "stream.m3u8\n"
            )
            return master.encode("utf-8"), "application/vnd.apple.mpegurl"
        if filename == "stream.m3u8":
            hls_dir = self.ensure_started()
            if not hls_dir:
                return None
            target = hls_dir / "stream.m3u8"
            ctype = "application/vnd.apple.mpegurl"
        elif filename.endswith(".ts"):
            self.touch()
            with self._lock:
                hls_dir = self._hls_dir
            if not hls_dir:
                return None
            target = hls_dir / filename
            ctype = "video/mp2t"
        else:
            return None

        if not target.exists():
            return None
        try:
            return target.read_bytes(), ctype
        except OSError:
            return None


def make_handler(library: PhotoLibrary, streamer: HLSStreamer):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt: str, *args: Any) -> None:
            ua = self.headers.get("User-Agent", "")
            rng = self.headers.get("Range", "")
            extra = f" [Range={rng}]" if rng else ""
            if args and isinstance(args[0], str) and "/hls/" in args[0]:
                log.info("%s - %s%s (%s)", self.address_string(), fmt % args, extra, ua[:60])
                return
            log.info("%s - %s%s", self.address_string(), fmt % args, extra)

        def _send_bytes(
            self,
            data: bytes,
            content_type: str,
            status: int = 200,
            cache_control: str = "no-cache",
            extra_headers: dict[str, str] | None = None,
            head_only: bool = False,
        ) -> None:
            total = len(data)
            range_hdr = self.headers.get("Range")
            if status == 200 and range_hdr and range_hdr.startswith("bytes="):
                spec = range_hdr[len("bytes=") :].split(",")[0].strip()
                start_s, _, end_s = spec.partition("-")
                try:
                    if start_s == "":
                        suffix = int(end_s)
                        start = max(0, total - suffix)
                        end = total - 1
                    else:
                        start = int(start_s)
                        end = int(end_s) if end_s else total - 1
                    end = min(end, total - 1)
                    if start > end or start >= total:
                        self.send_response(416)
                        self.send_header("Content-Range", f"bytes */{total}")
                        self.send_header("Content-Length", "0")
                        self.end_headers()
                        return
                    chunk = data[start : end + 1]
                    self.send_response(206)
                    self.send_header("Content-Type", content_type)
                    self.send_header("Accept-Ranges", "bytes")
                    self.send_header("Content-Range", f"bytes {start}-{end}/{total}")
                    self.send_header("Content-Length", str(len(chunk)))
                    self.send_header("Cache-Control", cache_control)
                    self.send_header("Access-Control-Allow-Origin", "*")
                    if extra_headers:
                        for k, v in extra_headers.items():
                            self.send_header(k, v)
                    self.end_headers()
                    if not head_only:
                        self.wfile.write(chunk)
                    return
                except ValueError:
                    pass

            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(total))
            self.send_header("Cache-Control", cache_control)
            self.send_header("Access-Control-Allow-Origin", "*")
            if extra_headers:
                for k, v in extra_headers.items():
                    self.send_header(k, v)
            self.end_headers()
            if not head_only:
                self.wfile.write(data)

        def _send_json(self, payload: Any, status: int = 200) -> None:
            body = json.dumps(payload).encode("utf-8")
            self._send_bytes(body, "application/json; charset=utf-8", status=status)

        def _read_json(self) -> dict[str, Any]:
            length = int(self.headers.get("Content-Length", "0") or "0")
            if length <= 0 or length > 65536:
                return {}
            raw = self.rfile.read(length)
            try:
                return json.loads(raw.decode("utf-8"))
            except Exception:
                return {}

        def do_OPTIONS(self) -> None:
            self.send_response(HTTPStatus.NO_CONTENT)
            self.send_header("Access-Control-Allow-Origin", "*")
            self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
            self.send_header("Access-Control-Allow-Headers", "Content-Type")
            self.send_header("Content-Length", "0")
            self.end_headers()

        def do_HEAD(self) -> None:
            self._handle_get(head_only=True)

        def do_GET(self) -> None:
            self._handle_get(head_only=False)

        def _handle_get(self, head_only: bool = False) -> None:
            parsed = urlparse(self.path)
            path = parsed.path
            qs = parse_qs(parsed.query)

            if path in ("/", "/index.html"):
                index_file = STATIC_DIR / "index.html"
                if not index_file.exists():
                    self._send_bytes(
                        b"Missing index.html", "text/plain", status=500, head_only=head_only
                    )
                    return
                self._send_bytes(
                    index_file.read_bytes(),
                    "text/html; charset=utf-8",
                    cache_control="no-cache",
                    head_only=head_only,
                )
                return

            if path == "/api/status":
                self._send_json(
                    {
                        "library": library.status(),
                        "hls": streamer.status(),
                    }
                )
                return

            if path == "/api/batch":
                count = int(qs.get("count", ["30"])[0])
                count = max(1, min(100, count))
                mode = qs.get("mode", ["shuffle"])[0]
                if mode not in ("shuffle", "ordered"):
                    mode = "shuffle"
                after = qs.get("after", [""])[0] or None
                ids = library.next_ids(count, mode=mode, after=after)
                self._send_json(
                    {
                        "ids": ids,
                        "mode": mode,
                        "total": library.count(),
                    }
                )
                return

            if path == "/api/prev":
                before = qs.get("before", [""])[0]
                prev_id = library.prev_ordered_id(before) if before else None
                self._send_json({"id": prev_id})
                return

            if path.startswith("/api/photo/"):
                pid = path[len("/api/photo/") :].strip("/")
                max_dim = int(qs.get("w", ["1920"])[0])
                max_dim = max(320, min(3840, max_dim))
                try:
                    result = library.get_web_jpeg(pid, max_dim=max_dim)
                except Exception as exc:
                    log.warning("Failed to render photo %s: %s", pid, exc)
                    self._send_bytes(
                        b"Unreadable image", "text/plain", status=415, head_only=head_only
                    )
                    return
                if result is None:
                    self._send_bytes(
                        b"Not found", "text/plain", status=404, head_only=head_only
                    )
                    return
                jpeg, date_str = result
                self._send_bytes(
                    jpeg,
                    "image/jpeg",
                    cache_control="public, max-age=86400",
                    extra_headers={"X-Photo-Date": date_str},
                    head_only=head_only,
                )
                return

            if path.startswith("/hls/"):
                fname = path[len("/hls/") :]
                res = streamer.get_file(fname)
                if res is None:
                    self._send_bytes(
                        b"Not ready", "text/plain", status=404, head_only=head_only
                    )
                    return
                data, ctype = res
                cc = (
                    "no-cache, no-store, must-revalidate"
                    if fname.endswith(".m3u8")
                    else "public, max-age=3600"
                )
                self._send_bytes(data, ctype, cache_control=cc, head_only=head_only)
                return

            # Static files under static/
            if path.startswith("/static/"):
                rel = path[len("/static/") :]
                target = (STATIC_DIR / rel).resolve()
                if STATIC_DIR.resolve() in target.parents and target.is_file():
                    ctype, _ = mimetypes.guess_type(str(target))
                    self._send_bytes(
                        target.read_bytes(),
                        ctype or "application/octet-stream",
                        cache_control="public, max-age=3600",
                        head_only=head_only,
                    )
                    return

            self._send_bytes(b"Not found", "text/plain", status=404, head_only=head_only)

        def do_POST(self) -> None:
            path = urlparse(self.path).path

            if path == "/api/reshuffle":
                library.reshuffle()
                streamer.skip_next()
                self._send_json({"ok": True})
                return

            if path == "/api/rescan":
                threading.Thread(target=library.scan, daemon=True).start()
                self._send_json({"ok": True, "scanning": True})
                return

            if path == "/api/hls/start":
                streamer.ensure_started()
                self._send_json(streamer.status())
                return

            if path == "/api/hls/stop":
                streamer.stop()
                self._send_json(streamer.status())
                return

            if path == "/api/hls/next":
                streamer.skip_next()
                self._send_json({"ok": True})
                return

            if path == "/api/hls/config":
                body = self._read_json()
                st = streamer.configure(
                    slide_seconds=body.get("slide_seconds"),
                    show_date=body.get("show_date"),
                    mode=body.get("mode"),
                    anchor_id=body.get("anchor_id"),
                )
                self._send_json(st)
                return

            self._send_bytes(b"Not found", "text/plain", status=404)

    return Handler


def main() -> None:
    library = PhotoLibrary(PHOTOS_ROOT)
    streamer = HLSStreamer(library)

    # Background initial scan + periodic rescan
    def rescan_loop() -> None:
        while True:
            library.scan()
            time.sleep(RESCAN_INTERVAL_SEC)

    threading.Thread(target=rescan_loop, daemon=True, name="photo-scanner").start()

    server = ThreadingHTTPServer(
        (BIND_HOST, BIND_PORT), make_handler(library, streamer)
    )
    server.daemon_threads = True

    def shutdown_handler(signum: int, _frame: Any) -> None:
        log.info("Received signal %d, shutting down...", signum)
        streamer.stop()
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, shutdown_handler)
    signal.signal(signal.SIGINT, shutdown_handler)

    log.info(
        "photo-shuffle listening on http://%s:%d (photos: %s)",
        BIND_HOST,
        BIND_PORT,
        PHOTOS_ROOT,
    )
    try:
        server.serve_forever()
    finally:
        streamer.stop()
        server.server_close()


if __name__ == "__main__":
    main()
