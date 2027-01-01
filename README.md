# NixOS Flake Configuration

My personal NixOS flake-based system configurations.

## Machines

### homelab
**Hardware:** RYZEN 5500, 16GB DDR4 RAM, GTX 1060, 1TB NVMe SSD, 4TB HDD.

**Purpose:** Dashboard and main services.

**Network** (`network.nix`)
- **Pi-hole** — DNS ad blocker at `http://pihole.olek.co.nz` or `http://<homelab-ip>:8082/admin`
- **Nginx Proxy Manager** — Reverse proxy, admin UI at `http://<homelab-ip>:81`
- **Tailscale** — Remote access, advertises the LAN as a subnet route
- **RustDesk Server** — Self-hosted remote desktop (LAN only for now)

**Monitoring** (`monitoring/`)
- **Grafana** — Dashboards at `http://graphs.olek.co.nz` or `http://<homelab-ip>:3000`
- **Prometheus** — Metrics store at `http://prometheus.olek.co.nz` or `http://<homelab-ip>:9090`
- **node-exporter / cAdvisor** — Host and container metrics
- **Dozzle** — Live container logs from both machines at `https://dozzle.olek.co.nz` or `http://<homelab-ip>:8087`

**Media** (`media.nix`)
- **qBittorrent** — Torrents at `http://torrent.olek.co.nz` or `http://<homelab-ip>:8081`
- **Jellyfin** — Media server at `http://jellyfin.olek.co.nz` or `http://<homelab-ip>:8096`

**AI** (`ai.nix`)
- **Open WebUI** — Web UI for LLMs at `https://ai.olek.co.nz` or `http://<homelab-ip>:3001`, talks to Ollama on the zfs host
- **[lupin](https://github.com/0lekW/lupin)** — Ollama task scheduler and notifications at `https://lupin.olek.co.nz` or `http://<homelab-ip>:9500`

**Apps** (`apps.nix`)
- **Glance** — Dashboard at `http://home.olek.co.nz` or `http://<homelab-ip>:8080`
- **FileBrowser Quantum** — Web file browser at `https://files.olek.co.nz` or `http://<homelab-ip>:8090`
- **Crafty Controller** — Minecraft hosting panel at `https://mc.olek.co.nz` or `http://<homelab-ip>:8000`
- **[cjsonfmt-ui](https://github.com/0lekW/cjsonfmt-ui)** — Web UI for [cjsonfmt](https://github.com/0lekW/cjsonfmt) at `https://json.olek.co.nz` or `http://<homelab-ip>:8761`
- **[oleks-closet](https://github.com/0lekW/oleks-closet)** — Wardrobe viewer and outfit designer at `https://closet.olek.co.nz` or `http://<homelab-ip>:8762`
- **Vikunja** — Task manager at `https://tasks.olek.co.nz` or `http://<homelab-ip>:8763`
- **Wealthfolio** — Personal finance and investment tracker at `https://wealth.olek.co.nz` or `http://<homelab-ip>:8764`
- **openGym** — Workout and body-weight tracker at `https://gym.olek.co.nz` or `http://<homelab-ip>:8765`
- **Habits** — Daily routine, water/food log, and habit tracker (built locally from `~/Git/habits`) at `https://habits.olek.co.nz` or `http://<homelab-ip>:8766`

**Gaming** (`gaming.nix`)
- **[Wolf](https://github.com/games-on-whales/wolf)** — Headless Moonlight game streaming (Steam Big Picture / RetroArch) over the LAN

**To-do (homelab):**
- [x] Add HDDs to machine
- [ ] Consider GPU for local LLM inference
- [x] Consider [wolf](https://github.com/games-on-whales/wolf) for game streaming

### homelab_zfs
**Hardware:** Intel(R) Xeon(R) E E-2414, 32GB DDR5 RAM, 4x460GB SSD.

**Purpose:** NAS file storage. RAIDZ1 pool across three SSDs, mounted at `/tank`.

- **Samba** — SMB share of `/tank/shared`
- **FileBrowser Quantum** — Web file browser at `nfs.olek.co.nz` or `http://192.168.1.201:8080`
- **Immich** — Photo manager and backups at `photos.olek.co.nz` or `http://192.168.1.201:2283`
- **Ollama** — CPU inference host at `http://192.168.1.201:11434`, serves the homelab's Open WebUI and Lupin
- **Dozzle agent** — Exposes this host's containers to the homelab's Dozzle

**To-do (homelab_zfs):**
- [ ] 

### mhrLab
**Hardware:** Intel i5-2400 (Sandy Bridge iGPU), 16GB DDR3 RAM, 1TB SATA SSD, 2x 4TB HDD (striped ZFS pool `tank`, ~7TB).

**Purpose:** Home server at seperate location, at `192.168.0.200`. Mostly used as a media server and for security camera footage.

- **Pi-hole** — DNS ad blocker for the house at `https://pihole.mhr.olek.co.nz/admin` or `http://192.168.0.200:8082/admin`
- **Tailscale** — Joins existing tailnet as `mhrlab`
- **Nginx Proxy Manager** — Reverse proxy for `*.mhr.olek.co.nz`, admin UI at `https://proxy.mhr.olek.co.nz` or `http://192.168.0.200:81`
- **Glance** — Dashboard at `https://home.mhr.olek.co.nz` or `http://192.168.0.200:8080`
- **Grafana** — Dashboards at `https://graphs.mhr.olek.co.nz` or `http://192.168.0.200:3000`
- **Prometheus** — Metrics store at `https://prometheus.mhr.olek.co.nz` or `http://192.168.0.200:9090`
- **Dozzle** — Container logs at `https://dozzle.mhr.olek.co.nz` or `http://192.168.0.200:8087`
- **Immich** — Photos at `https://photos.mhr.olek.co.nz` or `http://192.168.0.200:2283`
- **Frigate** — Cameras at `https://cameras.mhr.olek.co.nz` or `http://192.168.0.200:8971`
- **camera-wall** — go2rtc + ffmpeg service on `192.168.0.200:8556` that stitches the four Frigate substreams into a single 2x2 RTSP stream (`cam_wall`) on demand for mhrCameraDisplay
- **qBittorrent** — Torrents at `https://torrent.mhr.olek.co.nz` or `http://192.168.0.200:8081`
- **Prowlarr** — Indexer manager at `https://prowlarr.mhr.olek.co.nz` or `http://192.168.0.200:9696`
- **FlareSolverr** — Cloudflare proxy for Prowlarr (internal on `mhrlab:8191`)
- **Radarr** — Movie manager at `https://radarr.mhr.olek.co.nz` or `http://192.168.0.200:7878`
- **Sonarr** — TV show manager at `https://sonarr.mhr.olek.co.nz` or `http://192.168.0.200:8989`
- **Seerr** — Media requests at `https://requests.mhr.olek.co.nz` or `http://192.168.0.200:5055`
- **Jellyfin** — Media server at `https://jellyfin.mhr.olek.co.nz` or `http://192.168.0.200:8096`
- **FileBrowser Quantum** — Web file browser for `tank` at `https://files.mhr.olek.co.nz` or `http://192.168.0.200:8083`
- **Samba** — `shared` and `media` shares

**To-do (mhrLab):**
- [ ] 

### mhrCameraDisplay
**Hardware:** Raspberry Pi 4 Model B (1GB), 32GB microSD, 14" NT140FHM-N47 eDP panel on an HDMI->eDP controller board.
**Purpose:** Wall display at the same location as mhrLab, showing the four cameras live.

- **camera-wall** (`kiosk.nix`) — mpv decodes the pre-tiled 2x2 stream from mhrLab and draws it straight to KMS/DRM on tty1 (GPU-stretched to 16:9 fullscreen). No X server or compositor, and no web UI
- **Stream** — Pulled from mhrLab's go2rtc (`camera-wall.nix`) as `cam_wall` over the LAN at `192.168.0.200:8556` rather than the tailnet; mhrLab handles stitching the four Frigate substreams on demand
- **Tailscale** — Joins the tailnet as `mhrcameradisplay`

**To-do (mhrCameraDisplay):**
- [ ] 

### Desktop Machine
**Hardware:** AMD 5600X, 64GB DDR4 RAM, 1TB SSD (Some other drives shared between OS..), RTX 3070.

**Purpose:** Home desktop Linux machine. General purpose.

---

## Repository layout

```
flake.nix              every machine, plus the sops-nix input
modules/common.nix     settings shared by every host
modules/olek-lan.nix   gateway, DNS and admin user for the two hosts on Olek's LAN
secrets/               encrypted credentials, one file per host
hosts/<host>/          hardware, networking, anything host-specific
  monitoring/          module plus the Prometheus and Grafana config it mounts
  media.nix
  ai.nix               services grouped by theme
  network.nix
  apps.nix
  gaming.nix
```

Each service module declares its own containers, directories, firewall ports and
secrets, so a service is described in one place rather than four. Container
images are pinned by digest, so a rebuild from scratch gets the same versions
that are running now.

## Secrets

Credentials are committed encrypted with [sops-nix](https://github.com/Mic92/sops-nix),
so nothing sensitive appears in plaintext here. `.sops.yaml` says which keys may
decrypt which file.

Each machine decrypts its own file at boot using its SSH host key, so a rebuild
from scratch needs nothing typed in by hand.

---

## Usage

### Rebuilding a machine
```bash
sudo nixos-rebuild switch --flake .#<hostname>
```

### Editing secrets
```bash
sops secrets/<hostname>.yaml
```

---

## Repository To-do
- [ ] Create profiles for future machines
- [ ] Include photos of hardware and dashboard
