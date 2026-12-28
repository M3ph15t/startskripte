#!/usr/bin/env bash
# Optional: turns the fingerprint sensor off while the lid is closed. Needs root.
#   lsusb                                    shows the ID of your sensor, for example 06cb:0106
#   sudo ./finger-einrichten.sh 06cb:0106    install as a system service and start it
#   sudo ./finger-einrichten.sh aus          remove it; the sensor is turned on again
#
# Wahlweise: schaltet den Fingerabdrucksensor bei geschlossenem Deckel ab. Braucht root.
#   lsusb                                    zeigt die Kennung des Sensors, zum Beispiel 06cb:0106
#   sudo ./finger-einrichten.sh 06cb:0106    als Systemdienst einrichten und starten
#   sudo ./finger-einrichten.sh aus          entfernen; der Sensor wird wieder eingeschaltet
set -euo pipefail

hier=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ziel=/usr/local/lib/lid-finger
dienst=/etc/systemd/system/lid-finger.service
wahl="${1:-}"

if [[ "$wahl" != aus && ! "$wahl" =~ ^[0-9a-fA-F]{4}:[0-9a-fA-F]{4}$ ]]; then
    echo "Usage / Aufruf: sudo $0 VENDOR:PRODUCT | aus     (lsusb)" >&2
    exit 1
fi
[[ $EUID == 0 ]] || { echo "Needs root / Braucht root: sudo $0 $wahl" >&2; exit 1; }

if [[ "$wahl" == aus ]]; then
    systemctl disable --now lid-finger.service || true
    rm -f -- "$dienst" "$ziel/lid_finger.py"
    rmdir -- "$ziel" 2>/dev/null || true
    systemctl daemon-reload
    echo "Removed, the sensor stays on / Entfernt, der Sensor bleibt an."
    exit 0
fi

gefunden=""
for d in /sys/bus/usb/devices/*; do
    [[ -r $d/idVendor && "$(<"$d/idVendor"):$(<"$d/idProduct")" == "${wahl,,}" ]] && gefunden=1
done
[[ -n $gefunden ]] || { echo "No USB device / Kein USB-Gerät $wahl" >&2; exit 1; }
if ! /usr/bin/python3 -I -c 'import dbus; from gi.repository import GLib' 2>/dev/null; then
    echo "Missing Python modules / Es fehlen Python-Module: dbus, gi" >&2
    exit 1
fi

# Nach /usr/local kopieren: Was root ausführt, darf im Benutzerordner niemand ändern können
install -D -o root -g root -m 755 "$hier/lid_finger.py" "$ziel/lid_finger.py"
cat > "$dienst" <<EOF
[Unit]
Description=Turns the fingerprint sensor off while the lid is closed
Wants=upower.service
After=upower.service
Before=display-manager.service

[Service]
ExecStart=$ziel/lid_finger.py ${wahl,,}
ExecStopPost=$ziel/lid_finger.py ${wahl,,} --ein
Restart=on-failure
RestartSec=5
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateNetwork=yes
NoNewPrivileges=yes

[Install]
WantedBy=multi-user.target
EOF
chmod 644 "$dienst"
systemctl daemon-reload
systemctl enable lid-finger.service
systemctl restart lid-finger.service
echo "Installed / Eingerichtet: $dienst"
