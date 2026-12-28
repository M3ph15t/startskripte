#!/usr/bin/env bash
# Installs LidDelay as a systemd user service, no root needed.   ./einrichten.sh [options for lid_delay.py]
# Removes it again (the log stays):                              ./einrichten.sh aus
# In KDE Plasma it sets the lid action to "do nothing", otherwise Plasma would suspend at once. "aus" restores it.
#
# Richtet LidDelay als Benutzerdienst ein, ohne root.            ./einrichten.sh [Optionen für lid_delay.py]
# Entfernt ihn wieder (das Protokoll bleibt):                    ./einrichten.sh aus
# In KDE Plasma wird die Deckel-Aktion auf "Nichts unternehmen" gestellt, sonst ginge das Notebook sofort in den
# Standby. "aus" stellt den alten Wert wieder her.
set -euo pipefail

hier=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ziel="${XDG_DATA_HOME:-$HOME/.local/share}/lid-delay"
dienst="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/lid-delay.service"
vorher="$ziel/plasma-lidaction"

plasma() { command -v kwriteconfig6 >/dev/null && command -v kreadconfig6 >/dev/null; }
lies()   { kreadconfig6 --file powerdevilrc --group "$1" --group SuspendAndShutdown --key LidAction; }
setze()  { local g=$1; shift; kwriteconfig6 --file powerdevilrc --group "$g" --group SuspendAndShutdown --key LidAction "$@"; }
neu_laden() {
    busctl --user call org.kde.Solid.PowerManagement /org/kde/Solid/PowerManagement \
        org.kde.Solid.PowerManagement refreshStatus >/dev/null 2>&1 || true
}

if [[ "${1:-}" == aus ]]; then
    systemctl --user disable --now lid-delay.service || true
    if [[ -f "$vorher" ]] && plasma; then
        while IFS== read -r gruppe wert; do
            [[ "$(lies "$gruppe")" == 0 ]] || continue      # inzwischen von Hand geändert: so lassen
            if [[ -n "$wert" ]]; then setze "$gruppe" "$wert"; else setze "$gruppe" --delete ""; fi
        done < "$vorher"
        neu_laden
    fi
    rm -f -- "$dienst" "$ziel/lid_delay.py" "$vorher"
    rmdir -- "$ziel" 2>/dev/null || true
    systemctl --user daemon-reload
    echo "Removed / Entfernt."
    exit 0
fi

if ! /usr/bin/python3 -c 'import dbus; from gi.repository import GLib' 2>/dev/null; then
    echo "Missing Python modules / Es fehlen Python-Module: dbus, gi" >&2
    echo "  Arch:          sudo pacman -S python-dbus python-gobject" >&2
    echo "  Debian/Ubuntu: sudo apt install python3-dbus python3-gi" >&2
    echo "  Fedora:        sudo dnf install python3-dbus python3-gobject" >&2
    exit 1
fi
# falsche Optionen jetzt melden, nicht erst im Dienst
/usr/bin/python3 -B "$hier/lid_delay.py" "$@" --pruefen

# Optionen für systemd quoten (%, $, \ und " haben dort eine eigene Bedeutung)
optionen=""
for o in "$@"; do
    o=${o//\\/\\\\}; o=${o//\"/\\\"}; o=${o//%/%%}; o=${o//\$/\$\$}
    optionen+=" \"$o\""
done

install -Dm755 "$hier/lid_delay.py" "$ziel/lid_delay.py"
mkdir -p "$(dirname "$dienst")"
cat > "$dienst" <<EOF
[Unit]
Description=LidDelay (suspends some time after the lid is closed on battery)
PartOf=graphical-session.target
After=graphical-session.target

[Service]
ExecStart=/usr/bin/python3 "${ziel//%/%%}/lid_delay.py"$optionen
Restart=on-failure
RestartSec=5

[Install]
WantedBy=graphical-session.target
EOF

systemctl --user daemon-reload
systemctl --user enable lid-delay.service
systemctl --user restart lid-delay.service

# Erst jetzt, da der Dienst läuft, Plasma die Deckel-Aktion abnehmen. Den alten Wert nur beim ersten Mal merken.
if plasma; then
    if [[ ! -f "$vorher" ]]; then
        for g in AC Battery LowBattery; do echo "$g=$(lies "$g")"; done > "$vorher.neu"
        mv -- "$vorher.neu" "$vorher"
    fi
    for g in AC Battery LowBattery; do setze "$g" 0; done
    neu_laden
else
    echo "No KDE Plasma 6 found: set the lid action to \"do nothing\" yourself." >&2
    echo "Kein KDE Plasma 6 gefunden: Die Deckel-Aktion bitte selbst auf \"nichts tun\" stellen." >&2
fi
echo "Installed / Eingerichtet: $dienst"
