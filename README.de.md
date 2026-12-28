# Startskripte

[English](README.md) · **Deutsch**

PowerShell-Skripte für Windows 11, die per Aufgabenplanung beim Systemstart bzw. bei der Anmeldung
laufen. Entstanden auf einem Notebook mit Modern Standby (AMD, MediaTek-WLAN) und einem externen
OLED-Monitor; jedes Skript beschreibt im Kopf genau, was es tut, wie es eingerichtet wird und wie
man es zurücknimmt. Ausgelegt für Windows PowerShell 5.1, gespeichert als UTF-8 mit BOM.

Monitor-Ruhe und LidDelay gibt es auch als [Linux-Fassung](#linux-kde-plasma-6-wayland) für KDE Plasma 6.

| Skript | Zweck | Läuft als |
|---|---|---|
| `monitor-ruhe.ps1` | Schickt den externen Monitor bei Untätigkeit per DDC/CI (VCP 0xD6) in den Standby, ohne dass Windows den Bildschirm abschaltet oder sperrt – z. B. damit ein OLED-Monitor seine Pixelpflege machen kann. Legt bei Untätigkeit zusätzlich ein schwarzes Fenster auf das interne OLED-Notebook-Display (abschaltbar mit `-NotebookSchwarz 0`). Erkennt Video, Vollbild/Spiele, Controller und aktive RDP-Sitzungen als Aktivität. Linux: [`linux/monitor-ruhe`](#monitor-ruhe). | Benutzer, bei Anmeldung |
| `LidDelay.ps1` | Modern Standby erst, wenn der Deckel zu ist **und** das Notebook seit X Sekunden (Standard 180) auf Akku läuft; kurze Netzteil-Aussetzer brechen den Countdown ab. Schaltet bei geschlossenem Deckel den Fingerabdrucksensor ab, damit Windows Hello die PIN anbietet. Einrichtung: `LidDelay_EInrichtung.txt`. Linux: [`linux/lid-delay`](#liddelay). | SYSTEM, bei Systemstart |
| `ki-sperre.ps1` | Hält die Microsoft-KI-Pakete (WindowsWorkload.\*, Copilot+-Modelle, rund 15 GB) dauerhaft fern: Dienste und WindowsAI-Aufgaben aus, nachgeladene Pakete entfernen. `-Probe` zeigt nur an. | SYSTEM, Systemstart + alle 3 h |
| `wlan-dma-fix.ps1` | Schaltet das DMA-Remapping für die WLAN-Karte (MediaTek MT7925, Dienst `mtkwecx`) über den gerätebezogenen Registry-Wert ab; damit stieg der Upload von rund 45 auf 111 MB/s. Greift nur ein, wenn der Wert fehlt. | SYSTEM, bei Systemstart |

Logs schreiben die Skripte in den Unterordner `Log\` neben sich, `LidDelay.ps1` in den mit `-LogDir`
angegebenen Ordner (Standard `%LOCALAPPDATA%\LidDelay`). Logs gehören nicht ins Repository.

Die Meldungen erscheinen auf deutschem Windows deutsch, sonst englisch; mit `-Sprache de` oder
`-Sprache en` lässt sich das festlegen. Die Kennung des Docks in `monitor-ruhe.ps1` stellt
`-DockKennung` ein.

**Vorsicht:** `ki-sperre.ps1` und `wlan-dma-fix.ps1` ändern Systemeinstellungen. Vorher den Kopf
des Skripts lesen; beide nennen dort den Weg zurück. Die Werte (Monitor, WLAN-Dienst, Zeiten) sind
auf ein bestimmtes Gerät abgestimmt und müssen ggf. angepasst werden.

## Linux (KDE Plasma 6, Wayland)

### Monitor-Ruhe

`linux/monitor-ruhe` ist eine eigene Linux-Fassung der Monitor-Ruhe in Python. Sie arbeitet andersherum:
Plasma schaltet den Bildschirm aus (Systemeinstellungen > Energieverwaltung), und das Skript hält ihn an, solange

- das aktive Fenster seinen Bildschirm füllt (Spiel, Präsentation) oder
- ein Fernwartungsprogramm (Remmina, KRDC, FreeRDP, rdesktop) aktiv und wirklich verbunden ist.

Videoplayer und Browser melden sich bei Plasma von allein. DDC/CI nutzt das Skript nicht, und das schwarze
Fenster braucht es nicht.

Einrichtung ohne root, nötig sind `python-dbus`, `python-gobject` und `python-psutil`:

```bash
cd linux/monitor-ruhe
./einrichten.sh                          # als systemd-Benutzerdienst einrichten und starten
./einrichten.sh --ignorieren obs         # ebenso, aber OBS hält den Bildschirm nie an
./einrichten.sh aus                      # wieder entfernen
```

Alle Optionen zeigt `monitor_ruhe.py --help`. Das Protokoll liegt in `~/.local/state/monitor-ruhe/`. `test.py`
prüft alles in einem abgeschotteten virtuellen KWin (braucht zusätzlich PySide6).

Grenzen: Getestet nur mit Plasma 6.8 unter Wayland. Ein maximiertes Fenster zählt als Vollbild, wenn auf diesem
Bildschirm keine Leiste Platz belegt. Startet die Energieverwaltung von Plasma neu, während der Bildschirm
angehalten wird, greift das erst beim nächsten Wechsel ins oder aus dem Vollbild wieder.

### LidDelay

`linux/lid-delay` ist die Linux-Fassung von `LidDelay.ps1`, ebenfalls in Python. Im Akkubetrieb geht das Notebook 180
Sekunden nach dem Zuklappen in den Standby. Deckel auf oder Netzteil dran bricht das Warten ab, am Netz passiert gar
nichts. Wacht das Notebook bei geschlossenem Deckel auf, beginnt das Warten von vorn; verhindert etwas den Standby,
folgt nach derselben Zeit der nächste Versuch.

Einrichtung ohne root, nötig sind `python-dbus`, `python-gobject`, UPower und systemd:

```bash
cd linux/lid-delay
./einrichten.sh                          # als systemd-Benutzerdienst einrichten und starten
./einrichten.sh --sekunden 60            # ebenso, aber nur 60 Sekunden warten
./einrichten.sh aus                      # wieder entfernen
```

Die Einrichtung stellt die Deckel-Aktion von Plasma auf „nichts tun“, weil Plasma sonst sofort in den Standby ginge;
`aus` stellt den vorherigen Wert wieder her. Das Protokoll liegt in `~/.local/state/lid-delay/`.

Wahlweise und nur mit root: `finger-einrichten.sh` schaltet einen USB-Fingerabdrucksensor bei geschlossenem Deckel ab.
`sudo` und der Sperrbildschirm fragen dann gleich nach dem Passwort, statt auf einen Finger zu warten. Die Kennung des
Sensors zeigt `lsusb`:

```bash
sudo ./finger-einrichten.sh 06cb:0106    # als Systemdienst einrichten, mit der Kennung des eigenen Sensors
sudo ./finger-einrichten.sh aus          # wieder entfernen, der Sensor wird eingeschaltet
```

`test.py` prüft alles mit nachgestelltem Deckel, Netzteil und Sensor.

Grenzen: Getestet nur mit Plasma 6.8. Auf anderen Oberflächen muss die Deckel-Aktion von Hand auf „nichts tun“ stehen.
Ist LidDelay eingerichtet, läuft aber nicht, geht das Notebook beim Zuklappen **nicht** in den Standby. Vor dem ersten
Einpacken deshalb mit `systemctl --user status lid-delay` nachsehen.

## Lizenz

MIT, siehe [LICENSE](LICENSE).
