#!/usr/bin/env python3
"""Tests monitor_ruhe.py in an isolated session: own D-Bus, own virtual KWin, recorded inhibitions.

Prüft monitor_ruhe.py abgeschottet: eigener D-Bus, eigenes virtuelles KWin, mitgeschriebene Sperren. Die laufende
Sitzung bleibt unberührt.   Zusätzlich nötig / also needs: kwin_wayland, dbus-run-session, PySide6
"""
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HIER = Path(__file__).resolve().parent
BUS = """<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig><type>session</type><listen>unix:tmpdir=%s</listen><auth>EXTERNAL</auth>
<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy>
</busconfig>"""


def fenster(klasse, art, ziel):
    """Kindprozess: ein Fenster mit der gewünschten Fensterklasse, wahlweise mit TCP-Verbindung."""
    from PySide6.QtCore import QTimer
    from PySide6.QtWidgets import QApplication, QWidget
    app = QApplication(sys.argv[:1])
    app.setDesktopFileName(klasse)
    w = QWidget()
    w.resize(300, 200)
    w.showFullScreen() if art == "voll" else w.show()
    if art == "wechsel":
        QTimer.singleShot(1500, w.showFullScreen)
        QTimer.singleShot(4000, w.showNormal)
    if ziel:
        ip, port = ziel.rsplit(":", 1)
        s = socket.create_connection((ip, int(port)))
        if art == "trennt":
            QTimer.singleShot(3000, s.close)
    app.exec()


def sperren(datei):
    """Kindprozess: spielt die beiden Plasma-Dienste und schreibt die gehaltenen Sperren in eine Datei."""
    import dbus
    import dbus.service
    from dbus.mainloop.glib import DBusGMainLoop
    from gi.repository import GLib
    DBusGMainLoop(set_as_default=True)
    bus, offen, zaehler = dbus.SessionBus(), {}, [0]

    def klasse(name):
        class K(dbus.service.Object):
            @dbus.service.method(name, in_signature="ss", out_signature="u")
            def Inhibit(self, wer, warum):
                zaehler[0] += 1
                offen[zaehler[0]] = f"{name} {warum}"
                schreibe()
                return zaehler[0]

            @dbus.service.method(name, in_signature="u")
            def UnInhibit(self, nr):
                offen.pop(int(nr), None)
                schreibe()
        return K

    def schreibe():
        Path(datei + ".neu").write_text("\n".join(offen.values()))
        os.replace(datei + ".neu", datei)

    halten = []
    for name, pfad in (("org.freedesktop.ScreenSaver", "/ScreenSaver"),
                       ("org.freedesktop.PowerManagement.Inhibit", "/org/freedesktop/PowerManagement/Inhibit")):
        halten.append((dbus.service.BusName(name, bus), klasse(name)(bus, pfad)))
    schreibe()
    GLib.MainLoop().run()


def ddc_pruefen(ordner, pruefe):
    """DDC-Teil mit nachgestelltem sysfs und Monitor, ohne Zugriff auf echte Hardware."""
    sys.path.insert(0, str(HIER))
    import monitor_ruhe as mr

    edid = b"\0\xff\xff\xff\xff\xff\xff\0" + bytes.fromhex("1c541432") + bytes(116)
    pruefe("Kennung aus der EDID", mr.kennung(edid) == "GBT3214" and mr.kennung(bytes(128)) == "")
    pruefe("DDC-Pakete mit Prüfsumme", mr.paket(1, 0xD6).hex() == "518201d66a" and mr.paket(3, 0xD6, 0, 4).hex() == "518403d600046a")
    gut = bytes.fromhex("6e880200d600000500016600")
    try:
        mr.deute(bytes(12))
        leer = False
    except OSError:
        leer = True
    pruefe("DDC-Antwort lesen, leere abweisen", mr.deute(gut) == 1 and leer)

    mr.DRM = ordner / "drm"
    aus = mr.DRM / "card1-DP-9"
    aus.mkdir(parents=True)
    (aus / "edid").write_bytes(edid)
    (aus / "status").write_text("connected\n")

    class Monitor:
        wert, stumm, gesetzt = 1, 0, 0

        def setze(self, wert):
            if self.stumm:
                self.stumm -= 1
                raise OSError("stumm")
            vorher, self.wert = self.wert, wert
            self.gesetzt += vorher != wert
            return vorher

    class Zeilen(list):
        schreibe = list.append

    jetzt, echt = [100.0], mr.time
    mr.time = type("Uhr", (), {"monotonic": staticmethod(lambda: jetzt[0]), "sleep": staticmethod(lambda s: None)})
    try:
        m, zeilen = Monitor(), Zeilen()
        s = mr.Standby("GBT3214", zeilen, m)

        def laufe(zustand, sekunden):
            (aus / "dpms").write_text(zustand + "\n")
            for _ in range(int(sekunden * 2)):
                s.schritt()
                jetzt[0] += 0.5

        laufe("On", 3)
        pruefe("Monitor an: nichts geschaltet", m.gesetzt == 0 and not zeilen)
        laufe("Off", 1)
        laufe("On", 2)
        pruefe("kurzes Aus zählt nicht", m.gesetzt == 0)
        laufe("Off", 5)
        pruefe("Ausschalten schickt in den Standby", m.wert == 4 and len(zeilen) == 1)
        m.stumm = 5
        laufe("On", 5)
        pruefe("Wecken bleibt dran, bis er antwortet", m.wert == 1 and len(zeilen) == 2)
        laufe("Off", 5)
        m.stumm = 3
        s.ende()
        pruefe("Beenden weckt den Monitor", m.wert == 1 and len(zeilen) == 4)
        s = mr.Standby("GBT3214", zeilen, m)
        m.wert = 4
        laufe("On", 2)
        pruefe("Start weckt einen schlafenden Monitor", m.wert == 1)
        m.stumm = 99
        zeilen.clear()
        laufe("Off", 30)
        pruefe("stummer Monitor: eine Meldung, dann Ruhe", len(zeilen) == 1 and m.stumm == 99 - s.VERSUCHE)
        (aus / "status").write_text("disconnected\n")
        laufe("Off", 2)
        s.ende()
        pruefe("abgezogener Monitor wird vergessen", s.pfad is None and m.stumm == 99 - s.VERSUCHE)
        s = mr.Standby("ABC0001", zeilen, m)
        (aus / "status").write_text("connected\n")
        m.stumm, vorher = 0, m.gesetzt
        laufe("Off", 10)
        pruefe("andere Monitore bleiben unberührt", m.gesetzt == vorher)
    finally:
        mr.time = echt


def pruefen(ordner):
    ich, prozesse, fehler = [sys.executable, str(Path(__file__).resolve())], [], []
    stand, log = ordner / "sperren", ordner / "log"

    def starte(*befehl, **mehr):
        p = subprocess.Popen(befehl, **mehr)
        prozesse.append(p)
        return p

    def warte(bedingung, sekunden=10):
        ende = time.time() + sekunden
        while time.time() < ende:
            if bedingung():
                return True
            time.sleep(0.1)
        return False

    def gehalten():
        return len(stand.read_text().splitlines()) if stand.exists() else -1

    def pruefe(name, ok):
        print(("ok      " if ok else "FEHLER  ") + name, flush=True)
        if not ok:
            fehler.append(name)

    def ende(p):
        p.terminate()
        p.wait(10)

    ddc_pruefen(ordner, pruefe)
    kwinlog = open(ordner / "kwin.log", "w")
    try:
        starte(*ich, "--sperren", str(stand))
        starte("kwin_wayland", "--virtual", "--width", "1280", "--height", "720", "--no-lockscreen",
               "--no-global-shortcuts", "--socket", "wayland-test", stdout=kwinlog, stderr=kwinlog)
        if not warte(lambda: (Path(os.environ["XDG_RUNTIME_DIR"]) / "wayland-test").exists() and gehalten() == 0, 20):
            sys.exit("KWin startet nicht: " + (ordner / "kwin.log").read_text()[-2000:])
        os.environ.update(WAYLAND_DISPLAY="wayland-test", QT_QPA_PLATFORM="wayland")

        def wache(*mehr):
            log.unlink(missing_ok=True)
            p = starte(sys.executable, str(HIER / "monitor_ruhe.py"), "--protokoll", str(log), "--stabil", "1",
                       "--takt", "1", "--ignorieren", "Ausnahme", *mehr)
            warte(lambda: log.exists())
            time.sleep(1.5)
            return p

        # Verbindung zur eigenen Netzwerkadresse, weil 127.0.0.1 nicht zählen darf
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as u:
            try:
                u.connect(("192.0.2.1", 9))     # sendet nichts, liefert nur die eigene Adresse
                eigene = u.getsockname()[0]
            except OSError:
                eigene = ""
        netz, lokal = socket.create_server((eigene or "127.0.0.1", 0)), socket.create_server(("127.0.0.1", 0))
        ziel = "%s:%d" % netz.getsockname()
        ziel_lokal = "%s:%d" % lokal.getsockname()

        w = wache("--sprache", "de")
        pruefe("ohne Fenster keine Sperre", gehalten() == 0)

        f = starte(*ich, "--fenster", "spiel", "voll", "")
        pruefe("Vollbild sperrt beide Dienste", warte(lambda: gehalten() == 2))
        pruefe("Vollbild steht im Protokoll", warte(lambda: "Wachgrund: Vollbild (" in log.read_text()))
        ende(f)
        pruefe("Fenster zu gibt frei", warte(lambda: gehalten() == 0))
        pruefe("Freigabe steht im Protokoll", warte(lambda: "kein Wachgrund mehr" in log.read_text()))

        f = starte(*ich, "--fenster", "spiel", "wechsel", "")
        pruefe("Wechsel ins Vollbild sperrt", warte(lambda: gehalten() == 2))
        pruefe("Wechsel zurück gibt frei", warte(lambda: gehalten() == 0))
        ende(f)

        for name, klasse, art, z in (("normales Fenster zählt nicht", "editor", "normal", ""),
                                     ("ausgenommenes Programm zählt nicht", "org.test.Ausnahme", "voll", ""),
                                     ("RDP ohne Verbindung zählt nicht", "org.remmina.Remmina", "voll", ""),
                                     ("RDP nur zu 127.0.0.1 zählt nicht", "org.remmina.Remmina", "voll", ziel_lokal)):
            f = starte(*ich, "--fenster", klasse, art, z)
            pruefe(name, not warte(lambda: gehalten() > 0, 4) and f.poll() is None)
            ende(f)

        if eigene:
            f = starte(*ich, "--fenster", "org.remmina.Remmina", "trennt", ziel)
            pruefe("verbundenes RDP sperrt", warte(lambda: gehalten() == 2))
            pruefe("getrenntes RDP gibt frei", warte(lambda: gehalten() == 0) and f.poll() is None)
            ende(f)
        else:
            print("--      RDP mit Verbindung übersprungen: kein Netz")

        zweite = subprocess.run([sys.executable, str(HIER / "monitor_ruhe.py"), "--protokoll", str(ordner / "log2")],
                                capture_output=True, text=True, timeout=20)
        pruefe("zweite Instanz beendet sich", zweite.returncode == 1)

        f = starte(*ich, "--fenster", "spiel", "voll", "")
        warte(lambda: gehalten() == 2)
        w.send_signal(signal.SIGTERM)
        pruefe("Beenden gibt frei, Rückgabewert 0", w.wait(10) == 0 and warte(lambda: gehalten() == 0))

        w = wache("--sprache", "en")
        pruefe("Vollbild beim Start erkannt", warte(lambda: gehalten() == 2))
        pruefe("englisches Protokoll", warte(lambda: "Keeping screen on: full screen (" in log.read_text())
               and "started" in log.read_text())
        ende(f)
        ende(w)
    finally:
        for p in reversed(prozesse):
            if p.poll() is None:
                p.terminate()
                try:
                    p.wait(5)
                except subprocess.TimeoutExpired:
                    p.kill()
        kwinlog.close()
    print("\nalles in Ordnung" if not fehler else f"\n{len(fehler)} Fehler")
    return 1 if fehler else 0


def main():
    if sys.argv[1:2] == ["--fenster"]:
        return fenster(*sys.argv[2:5])
    if sys.argv[1:2] == ["--sperren"]:
        return sperren(sys.argv[2])
    if sys.argv[1:2] == ["--innen"]:
        sys.exit(pruefen(Path(sys.argv[2])))
    ordner = Path(tempfile.mkdtemp(prefix="mr-"))
    try:
        for n in ("rt", "config", "cache", "data", "state"):
            (ordner / n).mkdir(mode=0o700)
        (ordner / "bus.conf").write_text(BUS % ordner)
        umgebung = {k: v for k, v in os.environ.items()
                    if k not in ("DISPLAY", "WAYLAND_DISPLAY", "DBUS_SESSION_BUS_ADDRESS", "XAUTHORITY")}
        umgebung.update(XDG_RUNTIME_DIR=str(ordner / "rt"), XDG_CONFIG_HOME=str(ordner / "config"),
                        XDG_CACHE_HOME=str(ordner / "cache"), XDG_DATA_HOME=str(ordner / "data"),
                        XDG_STATE_HOME=str(ordner / "state"), KWIN_COMPOSE="Q", PYTHONDONTWRITEBYTECODE="1")
        sys.exit(subprocess.run(["dbus-run-session", f"--config-file={ordner / 'bus.conf'}", "--", sys.executable,
                                 str(Path(__file__).resolve()), "--innen", str(ordner)], env=umgebung).returncode)
    finally:
        shutil.rmtree(ordner, ignore_errors=True)


if __name__ == "__main__":
    main()
