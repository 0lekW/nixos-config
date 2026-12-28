# Stitches the four Frigate substreams into one 2x2 RTSP stream on demand
# so mhrCameraDisplay only has to decode a single feed.
{ pkgs, ... }:

let
  fps = 15;
  cams = [
    "rtsp://127.0.0.1:8554/cam1_sub"
    "rtsp://127.0.0.1:8554/cam2_sub"
    "rtsp://127.0.0.1:8554/cam3_sub"
    "rtsp://127.0.0.1:8554/cam4_sub"
  ];
  inputs = pkgs.lib.concatMapStringsSep " " (
    url: "-probesize 200000 -analyzeduration 200000 -timeout 10000000 -rtsp_transport tcp -i ${url}"
  ) cams;
  tile = i: "[${toString i}:v]fps=${toString fps}[t${toString i}]";
  filter =
    pkgs.lib.concatStringsSep ";" (map tile [ 0 1 2 3 ])
    + ";[t0][t1][t2][t3]xstack=inputs=4:layout=0_0|w0_0|0_h0|w0_h0[out]";

  encodeWall = pkgs.writeShellScript "cam-wall-encode" ''
    exec ${pkgs.ffmpeg}/bin/ffmpeg -hide_banner -loglevel warning -nostdin \
      ${inputs} \
      -filter_complex "${filter}" \
      -map "[out]" -an \
      -c:v libx264 -preset ultrafast -tune zerolatency \
      -pix_fmt yuv420p -g ${toString (fps * 2)} -r ${toString fps} \
      -rtsp_transport tcp -f rtsp "$1"
  '';
in
{
  services.go2rtc = {
    enable = true;
    settings = {
      api.listen = "";
      webrtc.listen = "";
      rtsp.listen = ":8556";
      streams.cam_wall = "exec:${encodeWall} {output}";
    };
  };

  networking.firewall.allowedTCPPorts = [ 8556 ];
}
