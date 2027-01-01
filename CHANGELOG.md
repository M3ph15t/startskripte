# Changelog / Änderungen

## 31.12.2026

**English:** `linux/monitor-ruhe`: new option `--ddc ID`. When Plasma turns that monitor off, the script also sends it into real standby over DDC/CI and wakes it afterwards; without it, some monitors only enter a light sleep state. Off by default. `--ddc-liste` shows the monitor IDs. Release `monitor-ruhe-linux-v1.1.0` (01.01.2027).

**Deutsch:** `linux/monitor-ruhe`: neue Option `--ddc KENNUNG`. Schaltet Plasma diesen Monitor ab, schickt ihn das Skript zusätzlich per DDC/CI in den echten Standby und weckt ihn danach wieder; ohne sie gehen manche Monitore nur in einen leichten Ruhezustand. Ab Werk aus. `--ddc-liste` zeigt die Kennungen. Release `monitor-ruhe-linux-v1.1.0` (01.01.2027).

## 28.12.2026

**English:** New: `linux/monitor-ruhe`, a Linux version of "monitor rest" for KDE Plasma 6 (Wayland). Plasma turns the screen off; the script keeps it on for full-screen windows and connected remote desktops. Release `monitor-ruhe-linux-v1.0.0`.

Also new: `linux/lid-delay`, a Linux version of `LidDelay.ps1`. Suspends 180 seconds after the lid is closed on battery and can turn the fingerprint sensor off while the lid is closed. Release `lid-delay-linux-v1.0.0`.

**Deutsch:** Neu: `linux/monitor-ruhe`, eine Linux-Fassung der Monitor-Ruhe für KDE Plasma 6 (Wayland). Plasma schaltet den Bildschirm aus, das Skript hält ihn bei Vollbild und verbundener Fernwartung an. Release `monitor-ruhe-linux-v1.0.0`.

Ebenfalls neu: `linux/lid-delay`, eine Linux-Fassung von `LidDelay.ps1`. Schickt das Notebook im Akkubetrieb 180 Sekunden nach dem Zuklappen in den Standby und kann bei geschlossenem Deckel den Fingerabdrucksensor abschalten. Release `lid-delay-linux-v1.0.0`.

## 27.12.2026

**English**

- Messages, README, setup guide and script headers are now available in English. The language follows Windows (German, otherwise English); choose it with `-Sprache auto|de|en`.
- `monitor-ruhe.ps1`: the dock's hardware ID can be set with `-DockKennung`.
- `monitor-ruhe.ps1`, `ki-sperre.ps1` and `wlan-dma-fix.ps1` create the `Log` folder if it is missing.

**Deutsch**

- Meldungen, Anleitung, Einrichtung und Skriptköpfe gibt es jetzt auch auf Englisch. Die Sprache folgt Windows (Deutsch, sonst Englisch), festlegen lässt sie sich mit `-Sprache auto|de|en`.
- `monitor-ruhe.ps1`: Die Gerätekennung des Docks lässt sich mit `-DockKennung` einstellen.
- `monitor-ruhe.ps1`, `ki-sperre.ps1` und `wlan-dma-fix.ps1` legen den Ordner `Log` an, falls er fehlt.

## 22.12.2026

**English:** `monitor-ruhe.ps1` covers the built-in OLED laptop screen with a black window when the PC is idle.

**Deutsch:** `monitor-ruhe.ps1` legt bei Untätigkeit ein schwarzes Fenster auf das eingebaute OLED-Notebook-Display.

## 18.12.2026

First version / Erste Veröffentlichung.
