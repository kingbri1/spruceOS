#!/bin/sh

. /mnt/SDCARD/spruce/scripts/helperFunctions.sh
[ -r "$SYSTEM_JSON" ] || exit 0

worker=/tmp/night-display.pid
override=/tmp/night-display.override

# Read config
read -r enabled schedule strength start end <<EOF
$(jq -r '[
    .night_display // false,
    .night_display_schedule // false,
    .night_display_strength // 3,
    .night_display_start // 1200,
    .night_display_end // 420
] | @tsv' "$SYSTEM_JSON")
EOF
case "$strength" in 1|2|3|4|5) ;; *) exit 1 ;; esac
case "$start$end" in *[!0-9]*) exit 1 ;; esac
[ "$start" -lt 1440 ] && [ "$end" -lt 1440 ] || exit 1

# Make sure watchdog doesn't kill the worker
if [ -f "$worker" ]; then
    read -r pid < "$worker"
    rm -f "$worker"
    command -v _wd_runs_script >/dev/null 2>&1 ||
        . /mnt/SDCARD/spruce/scripts/platform/utils/watchdog_launcher.sh
    case "$pid" in
        ''|*[!0-9]*) ;;
        *) _wd_runs_script "$pid" "$0" 2>/dev/null && kill "$pid" 2>/dev/null ;;
    esac
fi

case "$1" in
    boot|night_display_schedule|night_display_start|night_display_end) rm -f "$override" ;;
esac

manual=0
[ "$enabled" = true ] && manual=$strength
duration=$(((end - start + 1440) % 1440))
if [ "$schedule" != true ] || [ "$duration" -eq 0 ]; then
    apply_night_display "$manual"
    exit
fi

read -r override_until 2>/dev/null < "$override" || override_until=0

apply_scheduled_night_display() {
    local zone hour minute second now minutes elapsed remaining level
    local TZ="$TZ"
    zone=$(jq -r '.timezone // empty' /mnt/SDCARD/Saves/spruce/shared-system.json 2>/dev/null)
    if [ -n "$zone" ] && [ -f "/mnt/SDCARD/spruce/zoneinfo/$zone" ]; then
        export TZ=":/mnt/SDCARD/spruce/zoneinfo/$zone"
    fi
    read -r hour minute second now <<EOF
$(date '+%H %M %S %s')
EOF
    minutes=$((${hour#0} * 60 + ${minute#0}))
    elapsed=$(((minutes - start + 1440) % 1440))
    if [ "$elapsed" -lt "$duration" ]; then
        level=$strength
        remaining=$((duration - elapsed))
    else
        level=0
        remaining=$((1440 - elapsed))
    fi

    delay=$((remaining * 60 - ${second#0}))
    if [ "$1" = night_display ]; then
        override_until=$((now + delay))
        echo "$override_until" > "$override"
    fi
    [ "$now" -lt "$override_until" ] && level=$manual
    apply_night_display "$level"

    if [ "$delay" -gt 1800 ]; then
        delay=1800
    fi
}

apply_scheduled_night_display "$1"
(
    while :; do
        trap 'kill "$!" 2>/dev/null; wait "$!" 2>/dev/null; exit 0' TERM INT
        sleep "$delay" &
        wait "$!" || exit 1
        trap - TERM INT
        apply_scheduled_night_display
    done
) </dev/null >/dev/null 2>&1 &

# Only run one worker at a time
set -C
echo "$!" > "$worker" || kill "$!" 2>/dev/null
