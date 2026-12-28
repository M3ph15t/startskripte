#!/usr/bin/env python3
"""Monitor-Ruhe for Linux (KDE Plasma 6, Wayland): keeps the screen on while there is a reason to.

English
  Plasma itself turns the screen off (System Settings > Power Management). Video players and browsers
  already tell Plasma to wait. This script adds two more reasons:
    - the active window fills its screen (game, presentation)
    - a remote desktop client is active and really connected (after disconnecting it no longer counts)
  It waits for window changes instead of polling. Only while a remote desktop window is active does it
  check the connection every 30 s.

Deutsch
  Das Ausschalten macht Plasma selbst (Systemeinstellungen > Energieverwaltung). Videoplayer und Browser
  melden sich dort von allein. Dieses Skript ergänzt zwei Gründe:
    - das aktive Fenster füllt seinen Bildschirm (Spiel, Präsentation)
    - ein Fernwartungsprogramm ist aktiv und wirklich verbunden (nach dem Trennen zählt es nicht mehr)
  Es wartet auf Fensterwechsel und fragt nichts ab. Nur solange ein Fernwartungsfenster aktiv ist, sieht
  es alle 30 s nach der Verbindung.

Needs / braucht: python-dbus, python-gobject, python-psutil
"""
import argparse
import ipaddress
import locale
import os
import signal
import sys
import time
from pathlib import Path

import dbus
import dbus.service
import psutil
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

DIENST = "io.github.m3ph15t.MonitorRuhe"
SCHNITTSTELLE = DIENST + ".Vordergrund"
SKRIPTNAME = "monitor-ruhe"
RDP = ("remmina", "krdc", "freerdp", "rdesktop")
NIE = ("plasmashell", "kscreenlocker")
HEMMER = (("org.freedesktop.ScreenSaver", "/ScreenSaver"),
          ("org.freedesktop.PowerManagement.Inhibit", "/org/freedesktop/PowerManagement/Inhibit"))

ENGLISCH = {
    "gestartet": "started",
    "Wachgrund: {0}": "Keeping screen on: {0}",
    "kein Wachgrund mehr": "no reason left to keep the screen on",
    "Vollbild ({0})": "full screen ({0})",
    "RDP ({0}) im Vordergrund": "remote desktop ({0}) in foreground",
    "{0} nicht erreichbar: {1}": "{0} not reachable: {1}",
    "KWin-Skript nicht geladen: {0}": "KWin script not loaded: {0}",
    "läuft schon": "already running",
}
englisch = False


def T(text, *werte):
    return (ENGLISCH[text] if englisch else text).format(*werte)


# Wayland verrät normalen Programmen das aktive Fenster nicht. Dieses kleine KWin-Skript meldet jeden Wechsel
# per D-Bus. Es wird nur zur Laufzeit geladen, kwinrc bleibt unberührt.
KWIN = """
let letztes = null;
function melde() {
    const w = workspace.activeWindow;
    let fuellt = false;
    if (w && w.output) {
        const f = w.frameGeometry, b = w.output.geometry;
        fuellt = f.x <= b.x && f.y <= b.y && f.x + f.width >= b.x + b.width && f.y + f.height >= b.y + b.height;
    }
    const tisch = !w || w.desktopWindow || w.dock;
    callDBus("%s", "/Vordergrund", "%s", "Melde",
        tisch ? "" : String(w.resourceClass), tisch ? 0 : w.pid, !tisch && (w.fullScreen || fuellt));
}
function wechsel(w) {
    if (letztes) {
        try { letztes.fullScreenChanged.disconnect(melde); letztes.frameGeometryChanged.disconnect(melde); } catch (e) {}
    }
    letztes = w;
    if (w) { w.fullScreenChanged.connect(melde); w.frameGeometryChanged.connect(melde); }
    melde();
}
workspace.windowActivated.connect(wechsel);
wechsel(workspace.activeWindow);
""" % (DIENST, SCHNITTSTELLE)


def prozessname(pid):
    """Programmname zu einer PID, '' wenn unbekannt."""
    try:
        return os.path.basename(os.readlink(f"/proc/{pid}/exe")).removesuffix(" (deleted)").lower()
    except OSError:
        try:
            return Path(f"/proc/{pid}/comm").read_text().strip().lower()
        except OSError:
            return ""


def verbunden(pid):
    """Hat das Programm oder ein Kindprozess eine aufgebaute TCP-Verbindung zu einem anderen Rechner?"""
    try:
        p = psutil.Process(pid)
        for q in [p, *p.children(recursive=True)]:
            for c in q.net_connections(kind="tcp"):
                if c.status == psutil.CONN_ESTABLISHED and c.raddr:
                    ip = ipaddress.ip_address(c.raddr.ip.split("%")[0])
                    ip = getattr(ip, "ipv4_mapped", None) or ip
                    if not ip.is_loopback:
                        return True
    except (psutil.Error, ValueError):
        pass
    return False


class Protokoll:
    def __init__(self, datei, zeilen=2000, groesse=512 * 1024):
        self.datei, self.zeilen, self.groesse = datei, zeilen, groesse

    def schreibe(self, text):
        try:
            self.datei.parent.mkdir(parents=True, exist_ok=True)
            if self.datei.exists() and self.datei.stat().st_size > self.groesse:
                alt = self.datei.read_text(encoding="utf-8").splitlines()[-self.zeilen:]
                self.datei.write_text("\n".join(alt) + "\n", encoding="utf-8")
            with self.datei.open("a", encoding="utf-8") as f:
                f.write(time.strftime("%Y-%m-%d %H:%M:%S  ") + text + "\n")
        except OSError as e:
            print(e, file=sys.stderr, flush=True)


class Wache(dbus.service.Object):
    def __init__(self, bus, protokoll, nie, rdp, stabil, takt):
        self.bus, self.p, self.nie, self.rdp, self.stabil, self.takt = bus, protokoll, nie, rdp, stabil, takt
        self.klasse, self.pid, self.vollbild = "", 0, False
        self.halt, self.grund, self.gemeldet, self._uhr, self._log = [], "", "", 0, 0
        super().__init__(bus, "/Vordergrund")
        self.p.schreibe(T("gestartet"))
        # auch nach einem Neustart von KWin wieder laden
        bus.watch_name_owner("org.kde.KWin", lambda besitzer: self._lade() if besitzer else None)

    # --- aktives Fenster -------------------------------------------------------------------------------------

    def _kwin(self):
        return dbus.Interface(self.bus.get_object("org.kde.KWin", "/Scripting"), "org.kde.kwin.Scripting")

    def _lade(self):
        datei = Path(os.environ["XDG_RUNTIME_DIR"]) / f"{SKRIPTNAME}.js"
        try:
            datei.write_text(KWIN, encoding="utf-8")
            k = self._kwin()
            k.unloadScript(SKRIPTNAME, signature="s")
            nr = int(k.loadScript(str(datei), SKRIPTNAME, signature="ss"))
            dbus.Interface(self.bus.get_object("org.kde.KWin", f"/Scripting/Script{nr}"), "org.kde.kwin.Script").run()
        except (dbus.DBusException, OSError) as e:
            self.p.schreibe(T("KWin-Skript nicht geladen: {0}", e))

    @dbus.service.method(SCHNITTSTELLE, in_signature="sib")
    def Melde(self, klasse, pid, vollbild):
        neu = (str(klasse), int(pid), bool(vollbild))
        if neu != (self.klasse, self.pid, self.vollbild):
            self.klasse, self.pid, self.vollbild = neu
            self.pruefe()

    # --- entscheiden -----------------------------------------------------------------------------------------

    def _warum(self):
        """(Grund oder '', ist ein Fernwartungsprogramm)"""
        name = prozessname(self.pid) if self.pid else ""
        wer = f"{self.klasse} {name}".lower()
        if any(n in wer for n in self.nie):
            return "", False
        if any(r in wer for r in self.rdp):
            return (T("RDP ({0}) im Vordergrund", name or self.klasse) if verbunden(self.pid) else ""), True
        return (T("Vollbild ({0})", name or self.klasse) if self.vollbild else ""), False

    def pruefe(self):
        grund, rdp = self._warum()
        if rdp and not self._uhr:
            self._uhr = GLib.timeout_add_seconds(self.takt, self._nochmal)
        elif not rdp and self._uhr:
            GLib.source_remove(self._uhr)
            self._uhr = 0
        if bool(grund) != bool(self.halt):
            self._halte(grund) if grund else self.lass_los()
        if grund != self.grund:
            self.grund = grund
            if self._log:
                GLib.source_remove(self._log)
            self._log = GLib.timeout_add_seconds(self.stabil, self._melde)

    def _nochmal(self):
        self.pruefe()
        return True

    def _melde(self):
        # Geschaltet wird sofort, ins Protokoll kommt nur, was eine Weile hält
        self._log = 0
        if self.grund != self.gemeldet:
            self.gemeldet = self.grund
            self.p.schreibe(T("Wachgrund: {0}", self.grund) if self.grund else T("kein Wachgrund mehr"))
        return False

    # --- wach halten -----------------------------------------------------------------------------------------

    def _halte(self, grund):
        # den Bildschirm und, damit der Rechner darunter nicht einschläft, auch den Leerlauf-Standby
        for dienst, pfad in HEMMER:
            try:
                s = dbus.Interface(self.bus.get_object(dienst, pfad), dienst)
                self.halt.append((s, s.Inhibit("Monitor-Ruhe", grund)))
            except dbus.DBusException as e:
                self.p.schreibe(T("{0} nicht erreichbar: {1}", dienst, e.get_dbus_message()))

    def lass_los(self):
        for s, nr in self.halt:
            try:
                s.UnInhibit(nr)
            except dbus.DBusException:
                pass
        self.halt = []

    def ende(self):
        self.lass_los()
        try:
            self._kwin().unloadScript(SKRIPTNAME, signature="s")
        except dbus.DBusException:
            pass


def bei_signal(nummer, tu):
    try:
        from gi.repository import GLibUnix
        GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, nummer, tu)
    except (ImportError, AttributeError):
        GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, nummer, tu)


def main():
    global englisch
    zustand = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state")
    a = argparse.ArgumentParser(description="Keeps the Plasma screen on for full-screen windows and connected "
                                            "remote desktops / Hält den Plasma-Bildschirm bei Vollbild und "
                                            "verbundener Fernwartung an")
    a.add_argument("--sprache", choices=("auto", "de", "en"), default="auto", help="log language / Sprache")
    a.add_argument("--ignorieren", action="append", default=[], metavar="NAME",
                   help="program that never keeps the screen on, repeatable / Programm, das nie zählt, mehrfach möglich")
    a.add_argument("--rdp", action="append", default=[], metavar="NAME",
                   help="additional remote desktop client, repeatable / weiteres Fernwartungsprogramm, mehrfach möglich")
    a.add_argument("--protokoll", type=Path, default=zustand / "monitor-ruhe/monitor-ruhe.log", metavar="FILE",
                   help="log file / Protokolldatei")
    a.add_argument("--stabil", type=int, default=20, metavar="S",
                   help="log a change only after S seconds / Wechsel erst nach S Sekunden ins Protokoll")
    a.add_argument("--takt", type=int, default=30, metavar="S",
                   help="check a remote desktop connection every S seconds / Verbindung alle S Sekunden prüfen")
    o = a.parse_args()

    if o.sprache == "auto":
        try:
            locale.setlocale(locale.LC_ALL, "")
        except locale.Error:
            pass
        englisch = not (locale.getlocale(locale.LC_MESSAGES)[0] or "").startswith("de")
    else:
        englisch = o.sprache == "en"

    DBusGMainLoop(set_as_default=True)
    bus = dbus.SessionBus()
    try:
        name = dbus.service.BusName(DIENST, bus, do_not_queue=True)  # noqa: F841 - hält den Namen
    except dbus.exceptions.NameExistsException:
        sys.exit(f"Monitor-Ruhe: {T('läuft schon')}")
    klein = lambda liste: tuple(x.lower() for x in liste if x)
    w = Wache(bus, Protokoll(o.protokoll), NIE + klein(o.ignorieren), RDP + klein(o.rdp), o.stabil, o.takt)
    schleife = GLib.MainLoop()
    for s in (signal.SIGTERM, signal.SIGINT):
        bei_signal(s, schleife.quit)
    schleife.run()
    w.ende()


if __name__ == "__main__":
    main()
