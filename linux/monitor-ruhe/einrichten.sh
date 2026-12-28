#!/usr/bin/env bash
# Installs Monitor-Ruhe as a systemd user service, no root needed.   ./einrichten.sh [options for monitor_ruhe.py]
# Removes it again (the log stays):                                  ./einrichten.sh aus
#
# Richtet Monitor-Ruhe als Benutzerdienst ein, ohne root.            ./einrichten.sh [Optionen für monitor_ruhe.py]
# Entfernt ihn wieder (das Protokoll bleibt):                        ./einrichten.sh aus
set -euo pipefail

hier=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ziel="${XDG_DATA_HOME:-$HOME/.local/share}/monitor-ruhe"
dienst="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/monitor-ruhe.service"

if [[ "${1:-}" == aus ]]; then
    systemctl --user disable --now monitor-ruhe.service || true
    rm -f -- "$dienst" "$ziel/monitor_ruhe.py"
    rmdir -- "$ziel" 2>/dev/null || true
    systemctl --user daemon-reload
    echo "Removed / Entfernt."
    exit 0
fi

if ! /usr/bin/python3 -c 'import dbus, psutil; from gi.repository import GLib' 2>/dev/null; then
    echo "Missing Python modules / Es fehlen Python-Module: dbus, gi, psutil" >&2
    echo "  Arch:          sudo pacman -S python-dbus python-gobject python-psutil" >&2
    echo "  Debian/Ubuntu: sudo apt install python3-dbus python3-gi python3-psutil" >&2
    echo "  Fedora:        sudo dnf install python3-dbus python3-gobject python3-psutil" >&2
    exit 1
fi

# Optionen für systemd quoten (%, $, \ und " haben dort eine eigene Bedeutung)
optionen=""
for o in "$@"; do
    o=${o//\\/\\\\}; o=${o//\"/\\\"}; o=${o//%/%%}; o=${o//\$/\$\$}
    optionen+=" \"$o\""
done

install -Dm755 "$hier/monitor_ruhe.py" "$ziel/monitor_ruhe.py"
mkdir -p "$(dirname "$dienst")"
cat > "$dienst" <<EOF
[Unit]
Description=Monitor-Ruhe (keeps the screen on for full screen and remote desktop)
PartOf=graphical-session.target
After=graphical-session.target

[Service]
ExecStart=/usr/bin/python3 "${ziel//%/%%}/monitor_ruhe.py"$optionen
Restart=on-failure
RestartSec=5

[Install]
WantedBy=graphical-session.target
EOF

systemctl --user daemon-reload
systemctl --user enable monitor-ruhe.service
systemctl --user restart monitor-ruhe.service
echo "Installed / Eingerichtet: $dienst"
