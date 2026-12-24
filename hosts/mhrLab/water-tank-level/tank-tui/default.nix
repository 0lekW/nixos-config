# Installs the `tank-tui` terminal monitor on mhrLab.
{ pkgs, ... }:

let
  tank-tui = pkgs.writeScriptBin "tank-tui" ''
    #!${pkgs.python3}/bin/python3
    ${builtins.readFile ./tank_tui.py}
  '';
in
{
  environment.systemPackages = [ tank-tui ];
}
