#!/bin/sh
# Apply the image's default Plasma output scale once per user.
#
# KDE stores the Wayland output scale in kwinoutputconfig.json, which only
# exists after KWin has started. This helper is launched from XDG autostart
# inside the Plasma session, waits for the Anland output and applies 250 %
# through kscreen-doctor, then writes a marker so a later user choice is never
# overwritten. Delete the marker to restore the default.
set -u

if [ "$(id -u)" -eq 0 ]; then
    # Allow manual/test invocation as root: re-run as the target user.
    [ -n "${1:-}" ] && exec runuser -u "$1" -- "$0"
    exit 0
fi

marker="$HOME/.config/.plasma-default-scale-250"
[ -e "$marker" ] && exit 0

export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}"

deadline=$(( $(date +%s) + 45 ))
output=""
while [ "$(date +%s)" -lt "$deadline" ]; do
    raw="$(timeout 5 kscreen-doctor -o 2>/dev/null || true)"
    output="$(printf '%s\n' "$raw" |
        sed 's/\x1b\[[0-9;]*m//g' |
        awk '/^Output:/ { print $3; exit }')"
    [ -n "$output" ] && break
    sleep 2
done
[ -n "$output" ] || exit 0

timeout 10 kscreen-doctor "output.$output.scale.2.5" >/dev/null 2>&1 || exit 0

mkdir -p "$HOME/.config" 2>/dev/null || true
: > "$marker"
exit 0