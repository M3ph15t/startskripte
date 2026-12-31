# Startup scripts

**English** · [Deutsch](README.de.md)

PowerShell scripts for Windows 11 that Task Scheduler runs at startup or sign-in. They were written on
a laptop with Modern Standby (AMD, MediaTek Wi-Fi) and an external OLED monitor. The header of each
script explains, in English and German, what it does and how to undo it. Written for Windows PowerShell
5.1 and saved as UTF-8 with BOM.

"Monitor rest" and LidDelay also come in a [Linux version](#linux-kde-plasma-6-wayland) for KDE Plasma 6.

| Script | Purpose | Runs as |
|---|---|---|
| `monitor-ruhe.ps1` ("monitor rest") | Puts the external monitor into standby over DDC/CI (VCP 0xD6) when you're idle, without Windows turning off the display or locking, for example so an OLED monitor can run its pixel cleaning. Also covers the built-in OLED laptop screen with a black window (turn off with `-NotebookSchwarz 0`). Video, full-screen apps and games, controllers and active RDP sessions count as activity. Linux: [`linux/monitor-ruhe`](#monitor-rest). | User, at sign-in |
| `LidDelay.ps1` | Enters Modern Standby only once the lid is closed **and** the laptop has been on battery for X seconds (default 180); brief power adapter dropouts cancel the countdown. Disables the fingerprint sensor while the lid is closed so that Windows Hello offers the PIN. Setup: `LidDelay_Setup.txt`. Linux: [`linux/lid-delay`](#liddelay). | SYSTEM, at startup |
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

### Monitor rest

`linux/monitor-ruhe` is a separate Linux version of "monitor rest", written in Python. It works the other way
round: Plasma turns the screen off (System Settings > Power Management), and the script keeps it on while

- the active window fills its screen (game, presentation), or
- a remote desktop client (Remmina, KRDC, FreeRDP, rdesktop) is active and really connected.

Video players and browsers already tell Plasma to wait. The black window isn't needed here.

When Plasma turns the screen off, some monitors only enter a light sleep state. With `--ddc ID`, the script also sends
the monitor into real standby over DDC/CI (VCP 0xD6 = 4, like the Windows version) and wakes it when Plasma turns
it on again. This is off by default, because some monitors don't wake up reliably over DDC/CI. `--ddc-liste` shows the
IDs of the connected monitors and whether they answer.

Setup without root; needs `python-dbus`, `python-gobject` and `python-psutil`:

```bash
cd linux/monitor-ruhe
./einrichten.sh                          # install as a systemd user service and start it
./einrichten.sh --ignorieren obs         # the same, but OBS never keeps the screen on
./monitor_ruhe.py --ddc-liste            # show monitor IDs, changes nothing
./einrichten.sh --ddc GBT3214            # the same as the first line, plus real standby for this monitor
./einrichten.sh aus                      # remove it
```

DDC/CI needs access to `/dev/i2c-*`; on Arch, installing `ddcutil` sets that up. The script talks to the monitor
directly, so it can also reach monitors behind a DisplayPort MST dock that `ddcutil` doesn't detect.

`monitor_ruhe.py --help` lists all options. The log is in `~/.local/state/monitor-ruhe/`. `test.py` checks
everything in an isolated virtual KWin (also needs PySide6).

Limits: tested on Plasma 6.8 with Wayland only. A maximized window counts as full screen if no panel takes up
space on that screen. If Plasma's power management restarts while the screen is being kept on, this only takes
effect again at the next change to or from full screen. The DDC/CI part was developed with a single monitor on a
Thunderbolt dock. With two identical monitors, only one is sent into standby. If a monitor stays dark, press its button.

### LidDelay

`linux/lid-delay` is the Linux version of `LidDelay.ps1`, also in Python. On battery, the laptop suspends 180 seconds
after you close the lid. Opening the lid or plugging in the charger cancels the countdown, and on AC power nothing
happens at all. If the laptop wakes up with the lid still closed, the countdown starts again; if something blocks
suspend, it is retried after the same time.

Setup without root; needs `python-dbus`, `python-gobject`, UPower and systemd:

```bash
cd linux/lid-delay
./einrichten.sh                          # install as a systemd user service and start it
./einrichten.sh --sekunden 60            # the same, but wait only 60 seconds
./einrichten.sh aus                      # remove it
```

The setup sets Plasma's lid action to "do nothing", because Plasma would otherwise suspend right away; `aus` restores
the previous setting. The log is in `~/.local/state/lid-delay/`.

Optional, needs root: `finger-einrichten.sh` turns a USB fingerprint sensor off while the lid is closed, so that `sudo`
and the lock screen go straight to the password instead of waiting for a finger. `lsusb` shows the sensor's ID:

```bash
sudo ./finger-einrichten.sh 06cb:0106    # install as a system service, with the ID of your sensor
sudo ./finger-einrichten.sh aus          # remove it, the sensor is turned on again
```

`test.py` checks everything with a simulated lid, charger and sensor.

Limits: tested on Plasma 6.8 only. On other desktops, set the lid action to "do nothing" yourself. While LidDelay is
installed but not running, closing the lid does **not** suspend the laptop, so check with
`systemctl --user status lid-delay` before you put it in a bag for the first time.

## License

MIT, see [LICENSE](LICENSE).
