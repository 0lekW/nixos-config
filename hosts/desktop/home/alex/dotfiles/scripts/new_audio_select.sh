#!/usr/bin/env bash
# Pick the default audio output via fuzzel, then move active streams to it.
set -euo pipefail

default_sink="$(pactl get-default-sink)"

declare -A sink_by_label
labels=()
while read -r name; do
    desc="$(pactl list sinks | awk -v n="$name" '
        $1 == "Name:"        { cur = $2 }
        cur == n && /Description:/ { sub(/^[[:space:]]*Description: /, ""); print; exit }')"
    [ -z "$desc" ] && desc="$name"
    mark=" "
    [ "$name" = "$default_sink" ] && mark="*"
    label="$mark $desc"
    sink_by_label["$label"]="$name"
    labels+=("$label")
done < <(pactl list short sinks | cut -f2)

[ "${#labels[@]}" -eq 0 ] && exit 0

choice="$(printf '%s\n' "${labels[@]}" | fuzzel -d -p 'Audio output: ')"
[ -z "$choice" ] && exit 0

sink="${sink_by_label[$choice]:-}"
[ -z "$sink" ] && exit 0

pactl set-default-sink "$sink"
pactl list short sink-inputs | cut -f1 | while read -r id; do
    pactl move-sink-input "$id" "$sink" 2>/dev/null || true
done

command -v notify-send >/dev/null 2>&1 && notify-send "Audio output" "${choice# }" || true
