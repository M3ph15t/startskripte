#!/usr/bin/env python3
"""Monitor-Ruhe for Linux (KDE Plasma 6, Wayland): keeps the screen on while there is a reason to.

English
  Plasma itself turns the screen off (System Settings > Power Management). Video players and browsers
  already tell Plasma to wait. This script adds two more reasons:
    - the active window fills its screen (game, presentation)
    - a remote desktop client is active and really connected (after disconnecting it no longer counts)
  It waits for window changes instead of polling. Only while a remote desktop window is active does it
  check the connection every 30 s.
  Optional, --ddc GBT3214: when Plasma turns this monitor off, the script also sends it into real standby
  over DDC/CI (VCP D6 = 4) and wakes it (D6 = 1) when Plasma turns it on again. --ddc-liste shows the IDs.

Deutsch
  Das Ausschalten macht Plasma selbst (Systemeinstellungen > Energieverwaltung). Videoplayer und Browser
  melden sich dort von allein. Dieses Skript ergänzt zwei Gründe:
    - das aktive Fenster füllt seinen Bildschirm (Spiel, Präsentation)
    - ein Fernwartungsprogramm ist aktiv und wirklich verbunden (nach dem Trennen zählt es nicht mehr)
  Es wartet auf Fensterwechsel und fragt nichts ab. Nur solange ein Fernwartungsfenster aktiv ist, sieht
  es alle 30 s nach der Verbindung.
  Wahlweise, --ddc GBT3214: Schaltet Plasma diesen Monitor ab, schickt ihn das Skript zusätzlich per DDC/CI
  in den echten Standby (VCP D6 = 4) und weckt ihn (D6 = 1), wenn Plasma ihn wieder einschaltet.
  Die Kennungen zeigt --ddc-liste.

Needs / braucht: python-dbus, python-gobject, python-psutil
"""
import argparse
import ctypes
import fcntl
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
    "{0}: Standby (DDC)": "{0}: standby (DDC)",
    "{0}: geweckt (DDC)": "{0}: woken up (DDC)",
    "{0}: Standby per DDC gescheitert: {1}": "{0}: standby over DDC failed: {1}",
    "{0}: Wecken per DDC gescheitert: {1}": "{0}: waking up over DDC failed: {1}",
    "keine DDC-Antwort": "no DDC reply",
    "unklare DDC-Antwort": "unclear DDC reply",
    "D6 ist {0} statt {1}": "D6 is {0} instead of {1}",
    "kein Monitor angeschlossen": "no monitor connected",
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


# --- DDC/CI ----------------------------------------------------------------------------------------------------

DRM, I2C = Path("/sys/class/drm"), Path("/sys/class/i2c-dev")
AN, STANDBY = 1, 4      # VCP D6


def kennung(edid):
    """Hersteller und Modell aus der EDID, z. B. GBT3214; '' wenn unlesbar."""
    if len(edid) < 12 or edid[:8] != b"\0\xff\xff\xff\xff\xff\xff\0":
        return ""
    h = int.from_bytes(edid[8:10], "big")
    return "".join(chr(64 + (h >> n & 31)) for n in (10, 5, 0)) + f"{int.from_bytes(edid[10:12], 'little'):04X}"


def ausgaenge():
    """(Pfad, Kennung) aller angeschlossenen Monitore. Liest nur sysfs, das weckt nichts auf."""
    for p in sorted(DRM.glob("card*-*/edid")):
        try:
            if (p.parent / "status").read_text().strip() == "connected" and (k := kennung(p.read_bytes())):
                yield p.parent, k
        except OSError:
            pass


class I2cMsg(ctypes.Structure):
    _fields_ = [("addr", ctypes.c_uint16), ("flags", ctypes.c_uint16), ("len", ctypes.c_uint16), ("buf", ctypes.c_void_p)]


class I2cRdwr(ctypes.Structure):
    _fields_ = [("msgs", ctypes.c_void_p), ("nmsgs", ctypes.c_uint32)]


def uebertrage(bus, adresse, *teile):
    """Ein I2C-Zugriff (I2C_RDWR). bytes = schreiben, Zahl = so viele Bytes lesen. Rückgabe: das Gelesene."""
    puffer = [ctypes.create_string_buffer(t, len(t)) if isinstance(t, bytes) else ctypes.create_string_buffer(t)
              for t in teile]
    msgs = (I2cMsg * len(teile))(*[I2cMsg(adresse, 0 if isinstance(t, bytes) else 1, len(p), ctypes.addressof(p))
                                   for t, p in zip(teile, puffer)])
    fd = os.open(f"/dev/{bus}", os.O_RDWR)
    try:
        fcntl.ioctl(fd, 0x0707, I2cRdwr(ctypes.addressof(msgs), len(teile)))
    finally:
        os.close(fd)
    return puffer[-1].raw


def paket(*inhalt):
    p = [0x51, 0x80 | len(inhalt), *inhalt]
    summe = 0x6E
    for b in p:
        summe ^= b
    return bytes([*p, summe])


def deute(antwort):
    """Wert von D6 aus der Antwort des Monitors."""
    summe = 0x50
    for b in antwort[:11]:
        summe ^= b
    if summe or antwort[2:5] != b"\x02\x00\xd6":
        raise OSError(T("unklare DDC-Antwort"))
    return antwort[9]


class Ddc:
    """Liest und setzt den Energiezustand (VCP D6) eines Monitors direkt über /dev/i2c-*.

    ddcutil findet Monitore hinter einem DisplayPort-MST-Dock nicht immer, der I2C-Bus dorthin geht trotzdem."""

    def __init__(self, monitor):
        self.monitor = monitor

    @staticmethod
    def busse():
        """Nur Busse von Grafikkarten: An anderen hängen z. B. die Speicherriegel. MST-Busse zuerst."""
        gefunden = []
        for n in I2C.glob("i2c-*/name"):
            try:
                klassen = [(p / "class").read_text() for p in n.resolve().parents if (p / "class").is_file()]
                if any(k.startswith("0x03") for k in klassen):
                    gefunden.append((not n.read_text().startswith("DPMST"), n.parent.name))
            except OSError:
                pass
        return [name for _, name in sorted(gefunden)]

    def bus(self):
        """Der Bus wechselt beim Andocken, deshalb jedes Mal neu suchen. Am Dock kann auch ein Bus der Grafikkarte
        die EDID zeigen, auf dem DDC nicht geht. Also muss beides antworten."""
        for bus in self.busse():
            try:
                if kennung(uebertrage(bus, 0x50, b"\0", 16)) == self.monitor:
                    self.lies(bus)
                    return bus
            except OSError:
                pass
        raise OSError(T("keine DDC-Antwort"))

    def lies(self, bus):
        uebertrage(bus, 0x37, paket(0x01, 0xD6))
        time.sleep(0.06)
        return deute(uebertrage(bus, 0x37, 12))

    def setze(self, wert):
        """Setzt D6 und liest nach. Rückgabe: Wert vorher."""
        bus = self.bus()
        vorher = self.lies(bus)
        if vorher != wert:
            time.sleep(0.05)
            uebertrage(bus, 0x37, paket(0x03, 0xD6, 0x00, wert))
            time.sleep(0.3)
            if (ist := self.lies(bus)) != wert:
                raise OSError(T("D6 ist {0} statt {1}", ist, wert))
        return vorher


class Standby:
    """Folgt Plasma: Ausgang des Monitors aus -> DDC-Standby, wieder an -> wecken."""

    VERSUCHE = 15       # beim Hochfahren antwortet ein Monitor einige Sekunden nur lückenhaft

    def __init__(self, monitor, protokoll, ddc=None):
        self.monitor, self.p, self.ddc = monitor, protokoll, ddc or Ddc(monitor)
        self.pfad, self.ziel, self.offen, self.aus_seit, self.schlaeft, self._suche = None, None, 0, 0, False, 0

    def starte(self):
        GLib.timeout_add(300 if self.schritt() == "Off" else 1000, self.starte)
        return False

    def _ausgang(self):
        if not self.pfad:
            if time.monotonic() < self._suche:
                return ""
            self._suche = time.monotonic() + 5
            self.pfad = next((p for p, k in ausgaenge() if k == self.monitor), None)
        try:
            if self.pfad and (self.pfad / "status").read_text().strip() == "connected":
                return (self.pfad / "dpms").read_text().strip()
        except OSError:
            pass
        self.pfad, self.ziel, self.offen, self.aus_seit, self.schlaeft = None, None, 0, 0, False
        return ""

    def schritt(self):
        zustand, jetzt = self._ausgang(), time.monotonic()
        if zustand == "On":
            self.aus_seit = 0
            self._will(AN)
        elif zustand == "Off":
            self.aus_seit = self.aus_seit or jetzt
            if jetzt - self.aus_seit >= 1.5:        # kurzes Aus beim Umschalten der Auflösung zählt nicht
                self._will(STANDBY)
        if self.offen:
            self._versuche()
        return zustand

    def _will(self, wert):
        if self.ziel != wert:
            self.ziel, self.offen = wert, self.VERSUCHE

    def _versuche(self):
        self.offen -= 1
        try:
            vorher = self.ddc.setze(self.ziel)
        except OSError as e:
            if not self.offen:
                self.p.schreibe(T("{0}: Standby per DDC gescheitert: {1}" if self.ziel == STANDBY else
                                  "{0}: Wecken per DDC gescheitert: {1}", self.monitor, e))
            return
        schlief, self.offen, self.schlaeft = self.schlaeft, 0, self.ziel == STANDBY
        if self.schlaeft:
            self.p.schreibe(T("{0}: Standby (DDC)", self.monitor))
        elif schlief or vorher == STANDBY:
            self.p.schreibe(T("{0}: geweckt (DDC)", self.monitor))

    def ende(self):
        """Nie einen schlafenden Monitor zurücklassen."""
        if self.schlaeft or self.ziel == STANDBY:
            self.ziel, self.offen = AN, self.VERSUCHE
            while self.offen:
                self._versuche()
                if self.offen:
                    time.sleep(1)


def ddc_liste():
    """Nur lesen: Kennung, Anschluss und D6 jedes angeschlossenen Monitors."""
    alle = list(ausgaenge())
    for pfad, k in alle:
        d = Ddc(k)
        try:
            bus = d.bus()
            stand = f"DDC ok, D6 = {d.lies(bus)} ({bus})"
        except OSError as e:
            stand = str(e)
        print(f"{k}  {pfad.name.split('-', 1)[1]}  {stand}")
    if not alle:
        print(T("kein Monitor angeschlossen"))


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
    a.add_argument("--ddc", action="append", default=[], metavar="ID",
                   help="also send this monitor into standby over DDC/CI when Plasma turns it off, repeatable / "
                        "diesen Monitor beim Ausschalten zusätzlich per DDC/CI in den Standby schicken, mehrfach möglich")
    a.add_argument("--ddc-liste", action="store_true",
                   help="show the monitors, their IDs and whether DDC/CI answers, then exit / "
                        "Monitore, Kennungen und DDC/CI-Antwort anzeigen, dann Ende")
    o = a.parse_args()

    if o.sprache == "auto":
        try:
            locale.setlocale(locale.LC_ALL, "")
        except locale.Error:
            pass
        englisch = not (locale.getlocale(locale.LC_MESSAGES)[0] or "").startswith("de")
    else:
        englisch = o.sprache == "en"

    if o.ddc_liste:
        return ddc_liste()

    DBusGMainLoop(set_as_default=True)
    bus = dbus.SessionBus()
    try:
        name = dbus.service.BusName(DIENST, bus, do_not_queue=True)  # noqa: F841 - hält den Namen
    except dbus.exceptions.NameExistsException:
        sys.exit(f"Monitor-Ruhe: {T('läuft schon')}")
    klein = lambda liste: tuple(x.lower() for x in liste if x)
    w = Wache(bus, Protokoll(o.protokoll), NIE + klein(o.ignorieren), RDP + klein(o.rdp), o.stabil, o.takt)
    monitore = [Standby(k, w.p) for k in dict.fromkeys(x.upper() for x in o.ddc)]
    for m in monitore:
        m.starte()
    schleife = GLib.MainLoop()
    for s in (signal.SIGTERM, signal.SIGINT):
        bei_signal(s, schleife.quit)
    schleife.run()
    for m in monitore:
        m.ende()
    w.ende()


if __name__ == "__main__":
    main()
