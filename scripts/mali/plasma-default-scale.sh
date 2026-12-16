#!/bin/sh
# Apply the image's default Plasma output scale once per user.
#
# KDE stores the Wayland output scale in kwinoutputconfig.json, which only
# exists after KWin has started. This helper waits for the Anland output and
# applies 250 % through kscreen-doctor, then writes a marker so a later user
# choice is never overwritten. Delete the marker to restore the default.
set -u

user="${1:-}"
[ -n "$user" ] || exit 0
[ "$(id -u)" -eq 0 ] || exit 0

marker="/home/$user/.config/.plasma-default-scale-250"
[ -e "$marker" ] && exit 0

uid="$(id -u "$user" 2>/dev/null)" || exit 0
runtime="/run/user/$uid"

run_as_user() {
    runuser -u "$user" -- env \
        XDG_RUNTIME_DIR="$runtime" \
        WAYLAND_DISPLAY=wayland-0 \
        QT_QPA_PLATFORM=wayland \
        "$@"
}

output=""
i=0
while [ "$i" -lt 60 ]; do
    raw="$(run_as_user kscreen-doctor -o 2>/dev/null || true)"
    output="$(printf '%s\n' "$raw" |
        sed 's/\x1b\[[0-9;]*m//g' |
        awk '/^Output:/ { print $3; exit }')"
    [ -n "$output" ] && break
    sleep 2
    i=$((i + 1))
done
[ -n "$output" ] || exit 0

run_as_user kscreen-doctor "output.$output.scale.2.5" >/dev/null 2>&1 || exit 0

install -d -o "$user" -g "$user" "/home/$user/.config" 2>/dev/null || true
: > "$marker"
chown "$user:$user" "$marker" 2>/dev/null || true
exit 0