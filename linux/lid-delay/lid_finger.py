#!/usr/bin/python3 -I
"""Turns the fingerprint sensor off while the lid is closed, so that sudo and the lock screen ask for the password.

English
  Runs as root (lid-finger.service), because only root may write "authorized" in sysfs. Without a sensor,
  pam_fprintd gives up at once instead of waiting for a finger nobody can put on it.
  Usage: lid_finger.py VENDOR:PRODUCT      IDs as shown by lsusb, for example 06cb:0106
         --ein   turn the sensor on and quit (used when the service stops)

Deutsch
  Läuft als root (lid-finger.service), weil nur root "authorized" im sysfs schreiben darf. Ohne Sensor gibt
  pam_fprintd sofort auf, statt auf einen Finger zu warten, den niemand auflegen kann.
  Aufruf: lid_finger.py HERSTELLER:PRODUKT      Kennung aus lsusb, zum Beispiel 06cb:0106
          --ein   Sensor einschalten und beenden (beim Stoppen des Dienstes)
"""
import argparse
import re
import sys
from pathlib import Path

UPOWER, UPFAD = "org.freedesktop.UPower", "/org/freedesktop/UPower"
EIGENSCHAFTEN = "org.freedesktop.DBus.Properties"


def kennung(text):
    if not re.fullmatch(r"[0-9a-fA-F]{4}:[0-9a-fA-F]{4}", text):
        raise argparse.ArgumentTypeError("VENDOR:PRODUCT, e.g. 06cb:0106")
    return tuple(text.lower().split(":"))


a = argparse.ArgumentParser()
a.add_argument("kennung", type=kennung, metavar="VENDOR:PRODUCT")
a.add_argument("--ein", action="store_true", help="turn on and quit / einschalten und beenden")
a.add_argument("--usb", type=Path, default=Path("/sys/bus/usb/devices"), help="for tests / für Tests")
o = a.parse_args()


def lies(datei):
    try:
        return datei.read_text().strip()
    except OSError:
        return ""


def schalte(an):
    """Bei jedem Aufruf neu suchen: Nach dem Standby kann der Sensor neu angemeldet und wieder an sein."""
    soll = "1" if an else "0"
    gefunden = [d for d in o.usb.iterdir() if (lies(d / "idVendor"), lies(d / "idProduct")) == o.kennung]
    if not gefunden:
        print("sensor not found / Sensor nicht gefunden: " + ":".join(o.kennung), flush=True)
    for d in gefunden:
        if lies(d / "authorized") == soll:
            continue
        try:
            (d / "authorized").write_text(soll)
            print(f"sensor {d.name} " + ("on / an" if an else "off / aus"), flush=True)
        except OSError as e:
            print(f"sensor {d.name}: {e}", flush=True)


if o.ein:
    schalte(True)
    sys.exit()

import dbus
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

DBusGMainLoop(set_as_default=True)
bus = dbus.SystemBus()


def pruefe():
    zu = bus.get_object(UPOWER, UPFAD).Get(UPOWER, "LidIsClosed", dbus_interface=EIGENSCHAFTEN)
    schalte(not zu)
    return False


def geaendert(_schnittstelle, werte, _ungueltig):
    if "LidIsClosed" in werte:
        schalte(not werte["LidIsClosed"])


def schlaf(schlaeft_ein):
    if not schlaeft_ein:
        pruefe()
        GLib.timeout_add_seconds(5, pruefe)     # falls sich der Sensor erst nach dem Aufwachen neu anmeldet


bus.add_signal_receiver(geaendert, "PropertiesChanged", EIGENSCHAFTEN, UPOWER, UPFAD)
bus.add_signal_receiver(schlaf, "PrepareForSleep", "org.freedesktop.login1.Manager", "org.freedesktop.login1")
pruefe()
GLib.MainLoop().run()
