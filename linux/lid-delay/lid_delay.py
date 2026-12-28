#!/usr/bin/python3
"""LidDelay for Linux: lid closed on battery -> suspend after 180 s. Nothing happens on AC power.

English
  Opening the lid or plugging in the charger cancels the countdown. If the laptop wakes up with the lid
  still closed, the countdown starts again. If something blocks suspend (a backup, for example), LidDelay
  tries again after the same time. It waits for UPower messages instead of polling. The desktop must not act on the lid
  itself; einrichten.sh takes care of that in KDE Plasma.

Deutsch
  Deckel auf oder Netzteil dran bricht das Warten ab. Wacht das Notebook bei geschlossenem Deckel auf,
  beginnt das Warten von vorn. Verhindert etwas den Standby (z. B. eine Sicherung), versucht es LidDelay
  nach derselben Zeit noch einmal. Es wartet auf Meldungen von UPower und fragt nichts ab. Die Oberfläche darf beim
  Zuklappen selbst nichts tun; in KDE Plasma stellt einrichten.sh das ein.

Needs / braucht: python-dbus, python-gobject, UPower, systemd-logind
"""
import argparse
import locale
import os
import sys
import time
from pathlib import Path

import dbus
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

UPOWER, UPFAD = "org.freedesktop.UPower", "/org/freedesktop/UPower"
LOGIND, LPFAD = "org.freedesktop.login1", "/org/freedesktop/login1"
EIGENSCHAFTEN = "org.freedesktop.DBus.Properties"

ENGLISCH = {
    "gestartet": "started",
    "Deckel zu, Akku: Standby in {0} s": "lid closed, on battery: suspend in {0} s",
    "abgebrochen: Deckel auf": "cancelled: lid opened",
    "abgebrochen: Netzteil dran": "cancelled: charger connected",
    "Standby": "suspend",
    "Standby nicht möglich: {0}": "suspend not possible: {0}",
    "UPower nicht erreichbar: {0}": "UPower not reachable: {0}",
}
englisch = False


def T(text, *werte):
    return (ENGLISCH[text] if englisch else text).format(*werte)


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


class LidDelay:
    def __init__(self, bus, protokoll, sekunden):
        self.bus, self.p, self.sekunden = bus, protokoll, sekunden
        self.stand = {"LidIsClosed": False, "OnBattery": False}
        self.uhr = 0
        self.p.schreibe(T("gestartet"))
        bus.add_signal_receiver(self._geaendert, "PropertiesChanged", EIGENSCHAFTEN, UPOWER, UPFAD)
        bus.add_signal_receiver(self._schlaf, "PrepareForSleep", LOGIND + ".Manager", LOGIND, LPFAD)
        self._lies()
        # nach einem Neustart von UPower neu lesen
        bus.watch_name_owner(UPOWER, lambda besitzer: self._lies() if besitzer else None)

    def _lies(self):
        try:
            u = dbus.Interface(self.bus.get_object(UPOWER, UPFAD), EIGENSCHAFTEN)
            self.stand = {n: bool(u.Get(UPOWER, n)) for n in self.stand}
        except dbus.DBusException as e:
            self.p.schreibe(T("UPower nicht erreichbar: {0}", e.get_dbus_message()))
        self._pruefe()

    def _geaendert(self, _schnittstelle, werte, _ungueltig):
        neu = {n: bool(werte.get(n, alt)) for n, alt in self.stand.items()}
        if neu != self.stand:
            self.stand = neu
            self._pruefe()

    def _schlaf(self, schlaeft_ein):
        # Beim Einschlafen das Warten beenden, beim Aufwachen von vorn beginnen
        if schlaeft_ein:
            self._stopp()
        else:
            self._lies()

    def _stopp(self):
        if self.uhr:
            GLib.source_remove(self.uhr)
            self.uhr = 0

    def _pruefe(self):
        soll = all(self.stand.values())
        if soll and not self.uhr:
            self.p.schreibe(T("Deckel zu, Akku: Standby in {0} s", self.sekunden))
            self.uhr = GLib.timeout_add_seconds(self.sekunden, self._standby)
        elif not soll and self.uhr:
            self._stopp()
            self.p.schreibe(T("abgebrochen: Netzteil dran") if self.stand["LidIsClosed"]
                            else T("abgebrochen: Deckel auf"))

    def _standby(self):
        self.uhr = 0
        self.p.schreibe(T("Standby"))
        try:
            dbus.Interface(self.bus.get_object(LOGIND, LPFAD), LOGIND + ".Manager").Suspend(False)
        except dbus.DBusException as e:
            self.p.schreibe(T("Standby nicht möglich: {0}", e.get_dbus_message()))
            self._pruefe()      # nach der Wartezeit noch einmal versuchen
        return False


def sekunden(text):
    n = int(text)
    if n < 1:
        raise argparse.ArgumentTypeError("min. 1")
    return n


def main():
    global englisch
    zustand = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state")
    a = argparse.ArgumentParser(description="Suspends a laptop some time after the lid is closed on battery / "
                                            "Standby einige Zeit nach dem Zuklappen im Akkubetrieb")
    a.add_argument("--sekunden", type=sekunden, default=180, metavar="S",
                   help="seconds to wait, default 180 / Wartezeit in Sekunden, Vorgabe 180")
    a.add_argument("--sprache", choices=("auto", "de", "en"), default="auto", help="log language / Sprache")
    a.add_argument("--protokoll", type=Path, default=zustand / "lid-delay/lid-delay.log", metavar="FILE",
                   help="log file / Protokolldatei")
    a.add_argument("--pruefen", action="store_true", help="only check the options / nur die Optionen prüfen")
    o = a.parse_args()
    if o.pruefen:
        return

    if o.sprache == "auto":
        try:
            locale.setlocale(locale.LC_ALL, "")
        except locale.Error:
            pass
        englisch = not (locale.getlocale(locale.LC_MESSAGES)[0] or "").startswith("de")
    else:
        englisch = o.sprache == "en"

    DBusGMainLoop(set_as_default=True)
    halt = LidDelay(dbus.SystemBus(), Protokoll(o.protokoll), o.sekunden)  # noqa: F841
    try:
        GLib.MainLoop().run()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
