#!/usr/bin/env bash
# webwall launcher — resolves the gtk4-layer-shell lib (must be LD_PRELOADed so
# it loads before libwayland-client) and starts the web wallpaper inside the
# pinned nix-shell environment.
#
#   ./run.sh                      # bundled PS3 wallpaper on DP-2
#   ./run.sh path/to/index.html -o DP-2
set -euo pipefail

HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"

# Default args: the bundled wallpaper on DP-2, rendered at native 4K (1.5x on a
# 1.5x-scaled panel) instead of the wasteful 2x/5K buffer GTK would pick.
if [ "$#" -eq 0 ]; then
  set -- "$HERE/wallpaper/index.html" -o DP-2 --max-dpr 1.5
fi

# Resolve libgtk4-layer-shell.so from the current nixpkgs (survives updates).
# nix-build realises the path; a bare eval only computes it and leaves it unbuilt.
STORE="$(nix-build '<nixpkgs>' -A gtk4-layer-shell --no-out-link)"
LS_LIB="$(find $STORE -name 'libgtk4-layer-shell.so*' -print -quit)"

exec nix-shell "$HERE/shell.nix" --run \
  "LD_PRELOAD='$LS_LIB' exec python '$HERE/webwall.py' $(printf '%q ' "$@")"
