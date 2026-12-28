#!/usr/bin/python3
"""Tests LidDelay on its own D-Bus with a simulated UPower, logind and sensor. The running system is not touched.

Prüft LidDelay auf eigenem D-Bus mit nachgestelltem UPower, logind und Sensor. Das laufende System bleibt unberührt.
Needs / braucht: dbus-run-session; einrichten.sh is only tested if kwriteconfig6 is installed
"""
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

HIER = Path(__file__).resolve().parent
UPOWER, LOGIND = "org.freedesktop.UPower", "org.freedesktop.login1"
EIGENSCHAFTEN = "org.freedesktop.DBus.Properties"
fehler = []


def pruefe(name, ok):
    print(("ok      " if ok else "FEHLER  ") + name, flush=True)
    if not ok:
        fehler.append(name)


def warte(bedingung, sekunden=5):
    ende = time.time() + sekunden
    while time.time() < ende:
        if bedingung():
            return True
        time.sleep(0.05)
    return False


def dienste(ordner):
    import dbus
    import dbus.service
    from dbus.mainloop.glib import DBusGMainLoop
    from gi.repository import GLib
    DBusGMainLoop(set_as_default=True)
    bus = dbus.SessionBus()

    class UPower(dbus.service.Object):
        werte = {"LidIsClosed": False, "OnBattery": True}

        @dbus.service.method(EIGENSCHAFTEN, in_signature="ss", out_signature="v")
        def Get(self, _schnittstelle, name):
            return dbus.Boolean(self.werte[name])

        @dbus.service.signal(EIGENSCHAFTEN, signature="sa{sv}as")
        def PropertiesChanged(self, schnittstelle, werte, ungueltig):
            pass

    class Logind(dbus.service.Object):
        aufrufe, sperre = 0, False

        @dbus.service.method(LOGIND + ".Manager", in_signature="b")
        def Suspend(self, _nachfragen):
            self.aufrufe += 1
            if self.sperre:
                raise dbus.DBusException("Sicherung", name="org.freedesktop.login1.OperationInhibited")

        @dbus.service.signal(LOGIND + ".Manager", signature="b")
        def PrepareForSleep(self, schlaeft_ein):
            pass

    up = UPower(dbus.service.BusName(UPOWER, bus), "/org/freedesktop/UPower")
    lo = Logind(dbus.service.BusName(LOGIND, bus), "/org/freedesktop/login1")
    schleife = GLib.MainLoop()

    def tue(f, *werte):
        fertig = threading.Event()
        GLib.idle_add(lambda: (f(*werte), fertig.set(), False)[2])
        fertig.wait(5)

    def setze(**werte):
        up.werte = {**up.werte, **werte}
        tue(up.PropertiesChanged, UPOWER, dbus.Dictionary({n: dbus.Boolean(w) for n, w in werte.items()},
                                                          signature="sv"), dbus.Array([], signature="s"))

    def ablauf():
        try:
            verzoegerung(ordner, setze, tue, up, lo)
            finger(ordner, setze, tue, up, lo)
        except Exception as e:      # sonst hinge der Test in der Schleife
            pruefe(f"Abbruch: {e!r}", False)
        schleife.quit()

    threading.Thread(target=ablauf, daemon=True).start()
    schleife.run()


def verzoegerung(ordner, setze, tue, up, lo):
    log = ordner / "log"

    def starte(*mehr):
        log.unlink(missing_ok=True)
        p = subprocess.Popen([sys.executable, str(HIER / "lid_delay.py"), "--protokoll", str(log),
                              "--sekunden", "2", *mehr])
        warte(log.exists)
        time.sleep(0.7)
        return p

    def zeilen(text):
        return log.read_text().count(text)

    p = starte("--sprache", "de")
    pruefe("Deckel offen: kein Warten", zeilen("Deckel zu") == 0)
    setze(LidIsClosed=True)
    pruefe("Deckel zu auf Akku: Warten beginnt", warte(lambda: zeilen("Deckel zu, Akku: Standby in 2 s") == 1, 1))
    setze(LidIsClosed=False)
    pruefe("Deckel auf bricht ab", warte(lambda: zeilen("abgebrochen: Deckel auf") == 1, 1))
    setze(LidIsClosed=True)
    time.sleep(0.5)
    setze(OnBattery=False)
    pruefe("Netzteil bricht ab", warte(lambda: zeilen("abgebrochen: Netzteil dran") == 1, 1))
    time.sleep(3)
    pruefe("am Netz kein Standby", lo.aufrufe == 0)
    start = time.time()
    setze(OnBattery=True)
    ok = warte(lambda: lo.aufrufe == 1)
    pruefe("Netzteil ab bei geschlossenem Deckel: Standby nach der Wartezeit", ok and 1 < time.time() - start < 4)
    tue(lo.PrepareForSleep, True)
    time.sleep(2.5)
    pruefe("Standby wird nur einmal angefordert", lo.aufrufe == 1)
    lo.sperre = True
    tue(lo.PrepareForSleep, False)
    pruefe("aufgewacht, Deckel noch zu: Warten von vorn", warte(lambda: lo.aufrufe == 2))
    pruefe("verhinderter Standby steht im Protokoll", warte(lambda: zeilen("Standby nicht möglich: ") == 1, 1))
    pruefe("verhinderter Standby wird wiederholt", warte(lambda: lo.aufrufe == 3))
    lo.sperre = False
    time.sleep(0.3)
    # Aufklappen, während die Meldung im Standby verloren geht: nach dem Aufwachen wird neu gelesen
    tue(lo.PrepareForSleep, True)
    up.werte = {"LidIsClosed": False, "OnBattery": True}
    tue(lo.PrepareForSleep, False)
    vorher = lo.aufrufe
    time.sleep(3)
    pruefe("aufgewacht mit offenem Deckel: kein Standby", lo.aufrufe == vorher)
    setze(LidIsClosed=True)
    time.sleep(1.2)
    tue(lo.PrepareForSleep, True)       # von Hand in den Standby geschickt, während gewartet wird
    tue(lo.PrepareForSleep, False)
    start = time.time()
    pruefe("Standby von Hand: danach volle Wartezeit", warte(lambda: lo.aufrufe == vorher + 1)
           and time.time() - start > 0.95)
    pruefe("Dienst läuft noch", p.poll() is None)
    p.terminate()
    p.wait(5)
    vorher = lo.aufrufe
    p = starte("--sprache", "en")
    pruefe("Start mit geschlossenem Deckel, englisch",
           "lid closed, on battery: suspend in 2 s" in log.read_text() and warte(lambda: lo.aufrufe == vorher + 1))
    p.terminate()
    p.wait(5)
    r = subprocess.run([sys.executable, str(HIER / "lid_delay.py"), "--sekunden", "0"], capture_output=True)
    pruefe("Wartezeit 0 wird abgelehnt", r.returncode == 2)


def finger(ordner, setze, tue, up, lo):
    usb = ordner / "usb"
    for name, v, p in (("3-4", "06cb", "0106"), ("5-5", "046d", "c54d"), ("5-6", "06cb", "9999")):
        (usb / name).mkdir(parents=True)
        for f, w in (("idVendor", v), ("idProduct", p), ("authorized", "1")):
            (usb / name / f).write_text(w + "\n")
    (usb / "3-0:1.0").mkdir()
    sensor = usb / "3-4/authorized"
    befehl = ["/usr/bin/python3", "-I", str(HIER / "lid_finger.py"), "06CB:0106", "--usb", str(usb)]

    def ist(soll, sekunden=2):
        return warte(lambda: sensor.read_text().strip() == soll, sekunden)

    setze(LidIsClosed=True)
    d = subprocess.Popen(befehl, stdout=subprocess.DEVNULL)
    pruefe("Finger: Start mit geschlossenem Deckel schaltet ab", ist("0"))
    time.sleep(0.5)
    setze(LidIsClosed=False)
    pruefe("Finger: Deckel auf schaltet ein", ist("1"))
    setze(LidIsClosed=True)
    pruefe("Finger: Deckel zu schaltet ab", ist("0"))
    sensor.write_text("1\n")
    tue(lo.PrepareForSleep, False)
    pruefe("Finger: nach dem Aufwachen neu angemeldet", ist("0"))
    time.sleep(0.5)
    sensor.write_text("1\n")
    pruefe("Finger: Sensor kommt verspätet zurück", ist("0", 7))
    pruefe("Finger: andere Geräte bleiben an",
           all((usb / n / "authorized").read_text().strip() == "1" for n in ("5-5", "5-6")))
    pruefe("Finger: Dienst läuft noch", d.poll() is None)
    d.terminate()
    d.wait(5)
    subprocess.run([*befehl, "--ein"], check=True, stdout=subprocess.DEVNULL)
    pruefe("Finger: --ein schaltet ein", ist("1"))
    r = subprocess.run([*befehl[:3], "../../x"], capture_output=True)
    pruefe("Finger: falsche Kennung wird abgelehnt", r.returncode == 2)


def einrichtung(ordner):
    """einrichten.sh in einem Wegwerf-Ordner, systemctl und busctl nur nachgestellt."""
    if not shutil.which("kwriteconfig6"):
        print("--      einrichten.sh übersprungen: kein kwriteconfig6")
        return
    (ordner / "bin").mkdir()
    for name in ("systemctl", "busctl"):
        (ordner / "bin" / name).write_text(f'#!/bin/sh\necho "{name} $*" >> "{ordner}/aufrufe"\n')
        (ordner / "bin" / name).chmod(0o755)
    heim = ordner / "mein heim"
    umgebung = dict(os.environ, HOME=str(heim), XDG_CONFIG_HOME=str(heim / ".config"),
                    XDG_DATA_HOME=str(heim / ".local/share"), PATH=f"{ordner / 'bin'}:{os.environ['PATH']}")
    rc, dienst = heim / ".config/powerdevilrc", heim / ".config/systemd/user/lid-delay.service"
    rc.parent.mkdir(parents=True)
    rc.write_text("[AC][SuspendAndShutdown]\nLidAction=32\n\n[Battery][Display]\nTurnOffDisplayWhenIdle=true\n")
    alt = rc.read_text()

    def lauf(*mehr):
        return subprocess.run([str(HIER / "einrichten.sh"), *mehr], env=umgebung, capture_output=True).returncode

    pruefe("Einrichten: falsche Option ändert nichts", lauf("--gibtsnicht") != 0 and rc.read_text() == alt
           and not dienst.exists())
    pruefe("Einrichten: läuft durch", lauf("--sekunden", "60") == 0)
    pruefe("Einrichten: Plasma-Deckelaktion aus", rc.read_text().count("LidAction=0") == 3)
    pruefe("Einrichten: Option steht im Dienst", '"--sekunden" "60"' in dienst.read_text())
    if shutil.which("systemd-analyze"):
        r = subprocess.run(["systemd-analyze", "--user", "verify", str(dienst)], capture_output=True, text=True)
        pruefe("Einrichten: systemd nimmt den Dienst an", "lid-delay" not in r.stderr)
    pruefe("Einrichten: zweiter Lauf und Entfernen", lauf() == 0 and lauf("aus") == 0)
    pruefe("Einrichten: alte Plasma-Werte zurück", "LidAction=32" in rc.read_text()
           and rc.read_text().count("LidAction") == 1 and "TurnOffDisplayWhenIdle=true" in rc.read_text())
    pruefe("Einrichten: nichts bleibt liegen", not dienst.exists() and not (heim / ".local/share/lid-delay").exists())


def main():
    if sys.argv[1:2] == ["--innen"]:
        os.environ["DBUS_SYSTEM_BUS_ADDRESS"] = os.environ["DBUS_SESSION_BUS_ADDRESS"]
        ordner = Path(sys.argv[2])
        dienste(ordner)
        einrichtung(ordner)
        print("\nalles in Ordnung" if not fehler else f"\n{len(fehler)} Fehler")
        sys.exit(bool(fehler))
    ordner = tempfile.mkdtemp(prefix="ld-")
    try:
        umgebung = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
        sys.exit(subprocess.run(["dbus-run-session", "--", sys.executable, str(Path(__file__).resolve()),
                                 "--innen", ordner], env=umgebung).returncode)
    finally:
        shutil.rmtree(ordner, ignore_errors=True)


if __name__ == "__main__":
    main()
