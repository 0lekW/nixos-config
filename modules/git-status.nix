# Background git fetch timer, Prometheus textfile metrics, and SSH login status banner.
# Read-only with respect to the working tree: never pulls, switches branches, or rebuilds.
{ config, lib, pkgs, ... }:

let
  cfg = config.homelab.gitStatus;

  textfileDir = "/var/lib/node-exporter/textfile";
  promFile = "${textfileDir}/git_status.prom";

  # Escape a string for Prometheus label values.
  promEscapeHelper = ''
    prom_escape() {
      printf '%s' "$1" | ${pkgs.gnused}/bin/sed 's/\\/\\\\/g; s/"/\\"/g'
    }
  '';

  fetchScript = pkgs.writeShellScript "nixos-git-fetch" ''
    set -u
    export PATH="${lib.makeBinPath [ pkgs.git pkgs.openssh pkgs.coreutils pkgs.gnused ]}:/run/current-system/sw/bin"

    REPO="${cfg.repoPath}"
    HOST="${cfg.hostLabel}"
    TEXTFILE_DIR="${textfileDir}"
    PROM_FILE="${promFile}"

    ${promEscapeHelper}

    if [ ! -d "$REPO/.git" ]; then
      echo "host=$HOST status=missing_repo path=$REPO"
      exit 0
    fi

    FETCH_OK=1
    if ! git -C "$REPO" fetch --prune --quiet origin; then
      FETCH_OK=0
      echo "host=$HOST fetch=failed"
    fi

    BRANCH="$(git -C "$REPO" rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"
    HEAD_REV="$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo unknown)"
    HEAD_SHORT="$(git -C "$REPO" rev-parse --short=7 HEAD 2>/dev/null || echo unknown)"

    RUNNING_REV="$(nixos-version --configuration-revision 2>/dev/null || true)"
    if [ -z "$RUNNING_REV" ]; then
      RUNNING_REV="unknown"
      RUNNING_SHORT="unknown"
    elif [ "$RUNNING_REV" = "dirty" ]; then
      RUNNING_SHORT="dirty"
    else
      RUNNING_SHORT="$(printf '%s' "$RUNNING_REV" | cut -c1-7)"
    fi

    NEEDS_REBUILD=0
    if [ "$RUNNING_REV" != "$HEAD_REV" ]; then
      NEEDS_REBUILD=1
    fi

    DIRTY=0
    if [ -n "$(git -C "$REPO" status --porcelain 2>/dev/null)" ]; then
      DIRTY=1
    fi

    BEHIND_ORIGIN=0
    AHEAD_ORIGIN=0
    if UPSTREAM="$(git -C "$REPO" rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null)"; then
      read -r BEHIND_ORIGIN AHEAD_ORIGIN < <(git -C "$REPO" rev-list --left-right --count "$UPSTREAM...HEAD" 2>/dev/null || echo "0 0")
    fi

    BEHIND_MAIN=0
    AHEAD_MAIN=0
    if git -C "$REPO" rev-parse --verify --quiet origin/main >/dev/null 2>&1; then
      read -r BEHIND_MAIN AHEAD_MAIN < <(git -C "$REPO" rev-list --left-right --count "origin/main...HEAD" 2>/dev/null || echo "0 0")
    fi

    NOW="$(date +%s)"

    echo "host=$HOST fetch_ok=$FETCH_OK branch=$BRANCH head=$HEAD_SHORT running=$RUNNING_SHORT behind_origin=$BEHIND_ORIGIN ahead_origin=$AHEAD_ORIGIN behind_main=$BEHIND_MAIN dirty=$DIRTY needs_rebuild=$NEEDS_REBUILD"

    E_HOST="$(prom_escape "$HOST")"
    E_BRANCH="$(prom_escape "$BRANCH")"
    E_HEAD="$(prom_escape "$HEAD_SHORT")"
    E_RUNNING="$(prom_escape "$RUNNING_SHORT")"

    TMP_FILE="$TEXTFILE_DIR/.git_status.prom.$$"
    cat > "$TMP_FILE" <<EOF
# HELP nixos_git_info Git and NixOS revision status for the host config repo
# TYPE nixos_git_info gauge
nixos_git_info{host="$E_HOST",branch="$E_BRANCH",head="$E_HEAD",running="$E_RUNNING",behind_origin="$BEHIND_ORIGIN",ahead_origin="$AHEAD_ORIGIN",behind_main="$BEHIND_MAIN",dirty="$DIRTY",needs_rebuild="$NEEDS_REBUILD",fetch_ok="$FETCH_OK"} 1
# HELP nixos_git_behind_origin_commits Commits local branch is behind its upstream
# TYPE nixos_git_behind_origin_commits gauge
nixos_git_behind_origin_commits{host="$E_HOST",branch="$E_BRANCH"} $BEHIND_ORIGIN
# HELP nixos_git_ahead_origin_commits Commits local branch is ahead of its upstream
# TYPE nixos_git_ahead_origin_commits gauge
nixos_git_ahead_origin_commits{host="$E_HOST",branch="$E_BRANCH"} $AHEAD_ORIGIN
# HELP nixos_git_behind_main_commits Commits local HEAD is behind origin/main
# TYPE nixos_git_behind_main_commits gauge
nixos_git_behind_main_commits{host="$E_HOST",branch="$E_BRANCH"} $BEHIND_MAIN
# HELP nixos_git_dirty Whether the config repo has uncommitted changes
# TYPE nixos_git_dirty gauge
nixos_git_dirty{host="$E_HOST",branch="$E_BRANCH"} $DIRTY
# HELP nixos_git_needs_rebuild Whether the running NixOS revision differs from git HEAD
# TYPE nixos_git_needs_rebuild gauge
nixos_git_needs_rebuild{host="$E_HOST",branch="$E_BRANCH"} $NEEDS_REBUILD
# HELP nixos_git_last_fetch_timestamp_seconds Unix timestamp of last git fetch attempt
# TYPE nixos_git_last_fetch_timestamp_seconds gauge
nixos_git_last_fetch_timestamp_seconds{host="$E_HOST"} $NOW
# HELP nixos_git_fetch_success Whether the last git fetch succeeded (1=ok, 0=fail)
# TYPE nixos_git_fetch_success gauge
nixos_git_fetch_success{host="$E_HOST"} $FETCH_OK
EOF
    mv -f "$TMP_FILE" "$PROM_FILE"
  '';

  bannerScript = pkgs.writeShellScript "nixos-git-banner" ''
    REPO="${cfg.repoPath}"
    HOST="${cfg.hostLabel}"
    GIT="${pkgs.git}/bin/git -c safe.directory=$REPO -C $REPO"

    if [ ! -d "$REPO/.git" ]; then
      return 0 2>/dev/null || exit 0
    fi

    BOLD=$'\033[1m'
    DIM=$'\033[2m'
    GREEN=$'\033[32m'
    YELLOW=$'\033[33m'
    RED=$'\033[31m'
    CYAN=$'\033[36m'
    RESET=$'\033[0m'

    BRANCH="$($GIT rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"
    HEAD_REV="$($GIT rev-parse HEAD 2>/dev/null || echo unknown)"
    HEAD_SHORT="$($GIT rev-parse --short=7 HEAD 2>/dev/null || echo unknown)"

    # Upstream status
    SYNC_TEXT=""
    if UPSTREAM="$($GIT rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null)"; then
      read -r BEHIND AHEAD < <($GIT rev-list --left-right --count "$UPSTREAM...HEAD" 2>/dev/null || echo "0 0")
      if [ "$BEHIND" -eq 0 ] && [ "$AHEAD" -eq 0 ]; then
        SYNC_TEXT="''${GREEN}up to date with $UPSTREAM''${RESET}"
      else
        PARTS=""
        [ "$BEHIND" -gt 0 ] && PARTS="''${YELLOW}''${BEHIND} behind $UPSTREAM''${RESET}"
        if [ "$AHEAD" -gt 0 ]; then
          [ -n "$PARTS" ] && PARTS="$PARTS, "
          PARTS="''${PARTS}''${CYAN}''${AHEAD} ahead''${RESET}"
        fi
        SYNC_TEXT="$PARTS"
      fi
    else
      SYNC_TEXT="''${YELLOW}no upstream tracking branch''${RESET}"
    fi

    # Distance from origin/main when on a feature branch
    MAIN_NOTE=""
    if [ "$BRANCH" != "main" ] && $GIT rev-parse --verify --quiet origin/main >/dev/null 2>&1; then
      read -r BEHIND_MAIN _ < <($GIT rev-list --left-right --count "origin/main...HEAD" 2>/dev/null || echo "0 0")
      if [ "$BEHIND_MAIN" -gt 0 ]; then
        MAIN_NOTE=" ''${DIM}(''${BEHIND_MAIN} behind origin/main)''${RESET}"
      fi
    fi

    # Working tree status
    PORCELAIN="$($GIT status --porcelain 2>/dev/null)"
    if [ -z "$PORCELAIN" ]; then
      TREE_TEXT="''${GREEN}clean''${RESET}"
    else
      UNTRACKED="$(printf '%s\n' "$PORCELAIN" | grep -c '^??' || true)"
      TOTAL="$(printf '%s\n' "$PORCELAIN" | wc -l)"
      MODIFIED=$((TOTAL - UNTRACKED))
      TREE_TEXT="''${YELLOW}dirty (''${MODIFIED} modified, ''${UNTRACKED} untracked)''${RESET}"
    fi

    # Running NixOS revision vs HEAD
    RUNNING_REV="$(/run/current-system/sw/bin/nixos-version --configuration-revision 2>/dev/null || true)"
    if [ -z "$RUNNING_REV" ]; then
      SYS_TEXT="''${DIM}unknown (rebuild once to stamp revision)''${RESET}"
    elif [ "$RUNNING_REV" = "$HEAD_REV" ]; then
      SYS_TEXT="''${GREEN}matches HEAD ($HEAD_SHORT)''${RESET}"
    elif [ "$RUNNING_REV" = "dirty" ]; then
      SYS_TEXT="''${YELLOW}built from dirty tree (HEAD is $HEAD_SHORT)''${RESET}"
    else
      RUN_SHORT="$(printf '%s' "$RUNNING_REV" | cut -c1-7)"
      SYS_TEXT="''${RED}NEEDS REBUILD''${RESET} (running ''${RUN_SHORT}, HEAD is ''${HEAD_SHORT})"
    fi

    # Last fetch age
    FETCH_TEXT="''${DIM}never''${RESET}"
    if [ -f "$REPO/.git/FETCH_HEAD" ]; then
      FETCH_MTIME="$(${pkgs.coreutils}/bin/stat -c %Y "$REPO/.git/FETCH_HEAD" 2>/dev/null || echo 0)"
      NOW="$(${pkgs.coreutils}/bin/date +%s)"
      AGE=$((NOW - FETCH_MTIME))
      if [ "$AGE" -lt 60 ]; then
        FETCH_TEXT="''${AGE}s ago"
      elif [ "$AGE" -lt 3600 ]; then
        FETCH_TEXT="$((AGE / 60))m ago"
      elif [ "$AGE" -lt 86400 ]; then
        FETCH_TEXT="$((AGE / 3600))h ago"
      else
        FETCH_TEXT="$((AGE / 86400))d ago"
      fi
    fi

    printf '\n'
    printf '%s── nixos-config (%s) ─────────────────────────────%s\n' "$BOLD" "$HOST" "$RESET"
    printf '  Branch:   %s%s%s @ %s  (%s)%s\n' "$CYAN" "$BRANCH" "$RESET" "$HEAD_SHORT" "$SYNC_TEXT" "$MAIN_NOTE"
    printf '  Tree:     %s\n' "$TREE_TEXT"
    printf '  System:   %s\n' "$SYS_TEXT"
    printf '  Fetched:  %s\n' "$FETCH_TEXT"
    printf '%s──────────────────────────────────────────────────%s\n\n' "$DIM" "$RESET"
  '';
in
{
  options.homelab.gitStatus = {
    enable = lib.mkEnableOption "background git fetch, Prometheus status metrics, and SSH login banner";

    repoPath = lib.mkOption {
      type = lib.types.str;
      description = "Path to the nixos-config git checkout on this host.";
    };

    user = lib.mkOption {
      type = lib.types.str;
      description = "User owning the git checkout (runs git fetch).";
    };

    hostLabel = lib.mkOption {
      type = lib.types.str;
      default = config.networking.hostName;
      description = "Friendly host label exported to Prometheus and shown in the SSH banner.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.tmpfiles.rules = [
      "d ${textfileDir} 0755 ${cfg.user} root - -"
    ];

    systemd.services.nixos-git-fetch = {
      description = "Fetch nixos-config git origin and export status metrics";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
        User = cfg.user;
        ExecStart = "${fetchScript}";
      };
    };

    systemd.timers.nixos-git-fetch = {
      description = "Run nixos-git-fetch every 5 minutes";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "1m";
        OnUnitActiveSec = "5m";
        RandomizedDelaySec = "15s";
        Persistent = true;
      };
    };

    # Print status banner once on interactive SSH login.
    environment.loginShellInit = ''
      if [ -n "''${SSH_CONNECTION:-}" ] && [ -t 1 ]; then
        ${bannerScript}
      fi
    '';
  };
}
