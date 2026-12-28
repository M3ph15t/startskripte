# Startup scripts

**English** · [Deutsch](README.de.md)

PowerShell scripts for Windows 11 that Task Scheduler runs at startup or sign-in. They were written on
a laptop with Modern Standby (AMD, MediaTek Wi-Fi) and an external OLED monitor. The header of each
script explains, in English and German, what it does and how to undo it. Written for Windows PowerShell
5.1 and saved as UTF-8 with BOM.

| Script | Purpose | Runs as |
|---|---|---|
| `monitor-ruhe.ps1` ("monitor rest") | Puts the external monitor into standby over DDC/CI (VCP 0xD6) when you're idle, without Windows turning off the display or locking, for example so an OLED monitor can run its pixel cleaning. Also covers the built-in OLED laptop screen with a black window (turn off with `-NotebookSchwarz 0`). Video, full-screen apps and games, controllers and active RDP sessions count as activity. | User, at sign-in |
| `LidDelay.ps1` | Enters Modern Standby only once the lid is closed **and** the laptop has been on battery for X seconds (default 180); brief power adapter dropouts cancel the countdown. Disables the fingerprint sensor while the lid is closed so that Windows Hello offers the PIN. Setup: `LidDelay_Setup.txt`. | SYSTEM, at startup |
| `ki-sperre.ps1` ("AI block") | Keeps Microsoft's AI packages (WindowsWorkload.\*, Copilot+ models, about 15 GB) off the machine: disables the services and WindowsAI tasks and removes packages that come back. `-Probe` is a dry run. | SYSTEM, at startup and every 3 h |
| `wlan-dma-fix.ps1` | Turns off DMA remapping for the Wi-Fi card (MediaTek MT7925, service `mtkwecx`) through the per-device registry value; here, that raised uploads from about 45 to 111 MB/s. Only acts if the value is missing or not 0. | SYSTEM, at startup |

The scripts write their logs to a `Log\` subfolder next to themselves; `LidDelay.ps1` uses the folder
given with `-LogDir` (default `%LOCALAPPDATA%\LidDelay`).

Messages are in German on German Windows and in English everywhere else. Use `-Sprache en` or
`-Sprache de` to choose the language yourself.

**Caution:** `ki-sperre.ps1` and `wlan-dma-fix.ps1` change system settings, and `wlan-dma-fix.ps1` gives
up some protection against malicious hardware for that one card. Read the script header first; both
explain how to undo the change. The defaults (monitor, dock, Wi-Fi service, times) are tuned to one
specific machine, so you may need to adjust them. Set your dock's hardware ID with `-DockKennung`.

## Linux (KDE Plasma 6, Wayland)

`linux/monitor-ruhe` is a separate Linux version of "monitor rest", written in Python. It works the other way
round: Plasma turns the screen off (System Settings > Power Management), and the script keeps it on while

- the active window fills its screen (game, presentation), or
- a remote desktop client (Remmina, KRDC, FreeRDP, rdesktop) is active and really connected.

Video players and browsers already tell Plasma to wait. The script doesn't use DDC/CI and doesn't need the
black window.

Setup without root; needs `python-dbus`, `python-gobject` and `python-psutil`:

```bash
cd linux/monitor-ruhe
./einrichten.sh                          # install as a systemd user service and start it
./einrichten.sh --ignorieren obs         # the same, but OBS never keeps the screen on
./einrichten.sh aus                      # remove it
```

`monitor_ruhe.py --help` lists all options. The log is in `~/.local/state/monitor-ruhe/`. `test.py` checks
everything in an isolated virtual KWin (also needs PySide6).

Limits: tested on Plasma 6.8 with Wayland only. A maximized window counts as full screen if no panel takes up
space on that screen. If Plasma's power management restarts while the screen is being kept on, this only takes
effect again at the next change to or from full screen.

## License

MIT, see [LICENSE](LICENSE).
