#!/usr/bin/env python3
"""
webwall — a tiny live web wallpaper for Hyprland / wlroots.

Hosts a WebKitWebView on a wlr-layer-shell *background* surface pinned to one
output. Because it only ever attaches to the output you name, it coexists with
hyprpaper (or anything else) on your other monitors — nothing to break.

Usage:
    webwall.py /path/to/index.html --output DP-2
    webwall.py https://example.com  -o DP-3
"""
import argparse
import os
import sys

# GTK 4.22's default GSK renderer (Vulkan) hits a slow path compositing WebKit's
# accelerated WebGL onto a layer-shell surface — ~12 fps regardless of resolution,
# especially on NVIDIA. The OpenGL renderer ("ngl") composites it at full 60 fps.
# Must be set before GTK is imported. Override by exporting GSK_RENDERER yourself.
os.environ.setdefault("GSK_RENDERER", "ngl")

import gi

gi.require_version("Gtk", "4.0")
gi.require_version("Gtk4LayerShell", "1.0")
gi.require_version("WebKit", "6.0")
from gi.repository import Gtk, Gdk, Gio, Gtk4LayerShell as LS, WebKit  # noqa: E402


def dpr_cap_script(max_dpr):
    # Clamp window.devicePixelRatio so pages that multiply their render buffer by
    # it (e.g. three.js setPixelRatio) don't render far above the native panel.
    return (
        "(function(){var real=window.devicePixelRatio;var cap=%f;"
        "Object.defineProperty(window,'devicePixelRatio',{configurable:true,"
        "get:function(){return Math.min(real,cap);}});"
        "window.addEventListener('resize',function(){},true);})();" % max_dpr
    )


FPS_SCRIPT = """
(function(){
  function start(){
    var d=document.createElement('div');
    d.style.cssText='position:fixed;top:8px;left:8px;z-index:2147483647;'+
      'font:24px monospace;color:#0f0;background:rgba(0,0,0,.6);padding:4px 8px';
    document.body.appendChild(d);
    var f=0,last=performance.now();
    (function loop(now){f++;if(now-last>=1000){
      var fps=Math.round(f*1000/(now-last));
      d.textContent='FPS '+fps+'  DPR '+window.devicePixelRatio;
      try{window.webkit.messageHandlers.fps.postMessage(
        'FPS '+fps+'  DPR '+window.devicePixelRatio);}catch(e){}
      f=0;last=now;}
      requestAnimationFrame(loop);})(performance.now());
  }
  if(document.body)start();else addEventListener('DOMContentLoaded',start);
})();
"""


def list_connectors():
    mons = Gdk.Display.get_default().get_monitors()
    return [mons.get_item(i).get_connector() for i in range(mons.get_n_items())]


def find_monitor(connector):
    mons = Gdk.Display.get_default().get_monitors()
    for i in range(mons.get_n_items()):
        m = mons.get_item(i)
        if m.get_connector() == connector:
            return m
    return None


def build_window(app, uri, connector, max_dpr, show_fps, run_seconds, windowed):
    win = Gtk.ApplicationWindow(application=app)

    if windowed:
        win.set_default_size(1280, 720)
    else:
        # Make it a background-layer wallpaper surface.
        LS.init_for_window(win)
        LS.set_layer(win, LS.Layer.BACKGROUND)
        LS.set_namespace(win, "webwall")
        for edge in (LS.Edge.TOP, LS.Edge.BOTTOM, LS.Edge.LEFT, LS.Edge.RIGHT):
            LS.set_anchor(win, edge, True)   # stretch to fill the whole output
        LS.set_exclusive_zone(win, -1)       # ignore panels' exclusive zones

        if connector:
            mon = find_monitor(connector)
            if mon is None:
                sys.exit(
                    f"webwall: output '{connector}' not found. "
                    f"Available: {', '.join(list_connectors()) or '(none)'}"
                )
            LS.set_monitor(win, mon)

    ucm = WebKit.UserContentManager()
    if max_dpr:
        ucm.add_script(WebKit.UserScript.new(
            dpr_cap_script(max_dpr),
            WebKit.UserContentInjectedFrames.ALL_FRAMES,
            WebKit.UserScriptInjectionTime.START, None, None))
    if show_fps:
        ucm.register_script_message_handler("fps", None)
        ucm.connect("script-message-received::fps",
                    lambda mgr, val: print(val.to_string(), flush=True))
        ucm.add_script(WebKit.UserScript.new(
            FPS_SCRIPT,
            WebKit.UserContentInjectedFrames.TOP_FRAME,
            WebKit.UserScriptInjectionTime.START, None, None))

    web = WebKit.WebView(user_content_manager=ucm)
    # Transparent page background so anything the page doesn't paint stays clear.
    rgba = Gdk.RGBA()
    if rgba.parse("rgba(0,0,0,0)"):
        web.set_background_color(rgba)
    web.load_uri(uri)

    win.set_child(web)
    win.present()

    if run_seconds:
        from gi.repository import GLib
        GLib.timeout_add_seconds(run_seconds, lambda: (app.quit(), False)[1])


def main():
    ap = argparse.ArgumentParser(description="Live web wallpaper on a wlr-layer-shell background surface.")
    ap.add_argument("path", help="Path to an HTML file, or a URL.")
    ap.add_argument("-o", "--output", default=None,
                    help="Connector name to attach to, e.g. DP-2 (default: compositor's choice).")
    ap.add_argument("--max-dpr", type=float, default=None, metavar="R",
                    help="Cap window.devicePixelRatio (e.g. 1.5 = native 4K on a 1.5x-scaled panel; "
                         "1.0 = logical resolution). Lower = faster.")
    ap.add_argument("--fps", action="store_true", help="Overlay an FPS/DPR counter (debug).")
    ap.add_argument("--run-seconds", type=int, default=None, metavar="N",
                    help="Auto-quit after N seconds (for benchmarking).")
    ap.add_argument("--windowed", action="store_true",
                    help="Show as a normal window instead of a wallpaper (debug).")
    args = ap.parse_args()

    if "://" in args.path:
        uri = args.path
    else:
        p = os.path.abspath(args.path)
        if not os.path.exists(p):
            sys.exit(f"webwall: no such file: {p}")
        uri = "file://" + p

    app = Gtk.Application(application_id="dev.webwall.WebWall",
                          flags=Gio.ApplicationFlags.NON_UNIQUE)
    app.connect("activate",
                lambda a: build_window(a, uri, args.output, args.max_dpr, args.fps,
                                       args.run_seconds, args.windowed))
    app.run([])


if __name__ == "__main__":
    main()
