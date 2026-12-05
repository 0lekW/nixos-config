# Ad-hoc dev environment for webwall.
#   nix-shell --run 'python webwall.py wallpaper/index.html -o DP-2'
{ pkgs ? import <nixpkgs> { } }:
let
  py = pkgs.python3.withPackages (ps: [ ps.pygobject3 ]);
in
pkgs.mkShell {
  # gobject-introspection's setup hook populates GI_TYPELIB_PATH from these inputs.
  nativeBuildInputs = [ pkgs.gobject-introspection pkgs.wrapGAppsHook4 ];
  buildInputs = [
    py
    pkgs.gtk4
    pkgs.gtk4-layer-shell
    pkgs.webkitgtk_6_0
    pkgs.glib
    pkgs.graphene
    pkgs.pango
    pkgs.gdk-pixbuf
    pkgs.librsvg
    pkgs.libsoup_3
    pkgs.harfbuzz
  ];
}
