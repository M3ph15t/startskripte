# monitor-ruhe.ps1 - puts the external monitor into standby over DDC/CI when the computer is idle
# Purpose: let an OLED monitor (here a Gigabyte AORUS FO32U2) go into standby regularly so it can run its pixel
# cleaning, WITHOUT Windows turning off the display. On laptops with Modern Standby, "display off" also means
# disconnecting the network and locking the PC.
# DDC/CI VCP 0xD6 (power mode): 4 = standby, 1 = on. Windows still considers the display on: no standby, no lock.
#   - Idle for 5 min with the dock, 10 min without it -> D6=4 (-MitDockMinuten, -OhneDockMinuten)
#   - Activity = mouse/keyboard, a controller (XInput), or a reason to stay awake:
#       Video: a program requests the display (ES_DISPLAY_REQUIRED, for example video in a browser)
#       Game/full screen: Windows reports a full-screen or D3D full-screen app (SHQueryUserNotificationState)
#       RDP: the foreground window belongs to mstsc/mRemoteNG/msrdc AND that process has an established connection
#   - The first input afterwards -> D6=1
#   - The built-in laptop screen has no DDC/CI, so the script covers it with a black full-screen window. This only
#     saves the panel if it is OLED, where black pixels are off. Turn this off with -NotebookSchwarz 0
# Parameters: -StandbyWert (4 = standby, 5 = off), -TaktSekunden (check interval), -RdpProgramme (RDP programs),
#   -DockKennung (hardware ID of your dock, see Get-PnpDevice), -MaxMinuten (tests: stop after n minutes),
#   -Probe (only show the current state, change nothing), -Sprache auto|de|en (message language)
# Runs permanently from the scheduled task "Monitor-Ruhe" (at sign-in). Log: Log\monitor-ruhe.log next to the script
#
# Deutsch:
# monitor-ruhe.ps1 - schickt den externen Monitor bei Untaetigkeit per DDC/CI in den Standby
# Zweck: Gigabyte AORUS FO32U2 (QD-OLED) soll regelmaessig in den Standby gehen und dort sein
# Pixel Clean machen koennen - OHNE dass Windows den Bildschirm abschaltet. Windows-"Bildschirm aus"
# ist auf diesem Notebook immer Modern Standby mit Netztrennung (+ Kennwort), das ist hier tabu.
# DDC/CI VCP 0xD6 (Power Mode): 4 = Standby, 1 = an. Windows haelt den Bildschirm weiter fuer an:
# kein Standby, keine Sperre, kein AutoMute (getestet 15.12.2026 22:37).
#   - Untaetig mit Dock >= 5 Min, ohne Dock >= 10 Min -> D6=4
#   - Aktivitaet = Maus/Tastatur ODER Controller (XInput) ODER ein Wachgrund:
#       Video/Film: ein Programm fordert den Bildschirm an (ES_DISPLAY_REQUIRED, z. B. Browser-Video)
#       Spiel/Vollbild: Windows meldet Vollbild- bzw. D3D-Vollbildanwendung (SHQueryUserNotificationState)
#       RDP: Fenster im Vordergrund gehoert mstsc/mRemoteNG/msrdc UND der Prozess hat eine aufgebaute
#            TCP-Verbindung (also wirklich verbunden)
#     Hermes wird bewusst NICHT erkannt (gewollt): Text in Hermes ist keine Aktivitaet.
#   - Erste Eingabe (Maus/Tastatur/Controller) danach -> D6=1
#   - Interner Notebook-Bildschirm kann kein DDC/CI: dort legt das Skript ein schwarzes Vollbildfenster darueber.
#     Das Panel (Samsung SDC41B3) ist OLED, schwarze Pixel sind also wirklich aus. Abschaltbar: -NotebookSchwarz 0
# Laeuft dauerhaft per geplanter Aufgabe "Monitor-Ruhe" (bei Anmeldung). Log: Log\monitor-ruhe.log neben dem Skript
# 15.12.2026 (Claude Code); 15.12.2026 Wachgruende Spiel/Vollbild, Controller, RDP ergaenzt; 16.12.2026 Vollbild mit Programmname, RDP-Vollbild nur verbunden, Log-Daempfung (Hermes 16.12.) korrigiert;
#   17.12.2026 "Vollbild" (Status 2) zaehlt nur, wenn das Vordergrundfenster selbst den Bildschirm fuellt und nicht
#   explorer ist (Hermes' cua-driver-Overlay ist ein unsichtbares Vollbildfenster und hielt den Monitor wach)
#   22.12.2026 Notebook-Bildschirm (OLED) wird per schwarzem Fenster dunkel (Klasse Notebook), Wecken in 0,3 s
param(
    [int]$MitDockMinuten  = 5,
    [int]$OhneDockMinuten = 10,
    [int]$StandbyWert     = 4,      # 4 = Standby, 5 = Aus (wie Netztaste, wecken per DDC evtl. unsicher)
    [int]$TaktSekunden    = 2,
    [string[]]$RdpProgramme = @('mstsc', 'mRemoteNG', 'msrdc'),
    [int]$MaxMinuten      = 0,      # nur fuer Tests: nach so vielen Minuten sauber beenden (0 = nie)
    [int]$WachgrundStabilSekunden = 20, # Wachgrund erst loggen, wenn er so lange stabil ist (RDP-Flackern daempfen)
    [int]$NotebookSchwarz = 1,      # 1 = internen OLED-Bildschirm mit schwarzem Fenster abdecken, 0 = nicht anfassen
    [int]$TestSchwarz     = 0,      # nur fuer Tests: Notebook-Bildschirm so viele Sekunden schwarz, dann beenden
    [string]$DockKennung = 'USB\VID_03F0&PID_03B7\*',   # Geraetekennung des Docks (hier HP Thunderbolt G6)
    [switch]$Probe,                 # nur Zustand anzeigen, nichts schalten
    [ValidateSet('auto', 'de', 'en')][string]$Sprache = 'auto'
)

# Sprache der Meldungen: auto folgt Windows (Deutsch, sonst Englisch)
$De = if ($Sprache -eq 'auto') { (Get-UICulture).TwoLetterISOLanguageName -eq 'de' } else { $Sprache -eq 'de' }
function T([string]$Deutsch, [string]$Englisch) { if ($De) { $Deutsch } else { $Englisch } }

$log = Join-Path $PSScriptRoot 'Log\monitor-ruhe.log'
$null = New-Item -ItemType Directory -Path (Join-Path $PSScriptRoot 'Log') -Force
function Log([string]$t) {
    Add-Content -Path $log -Value ('{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $t) -Encoding UTF8
    $z = Get-Content $log -ErrorAction SilentlyContinue
    if ($z.Count -gt 1000) { $z | Select-Object -Last 600 | Set-Content $log -Encoding UTF8 }
}

Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System; using System.Collections.Generic; using System.Runtime.InteropServices; using System.Windows.Forms; using System.Drawing;
public static class MonitorRuhe {
    public static bool De = true;   // Sprache der Meldungen
    [StructLayout(LayoutKind.Sequential)] struct LII { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LII p);
    [DllImport("powrprof.dll")] static extern uint CallNtPowerInformation(int level, IntPtr inB, uint inL, out uint outB, uint outL);
    [DllImport("shell32.dll")] static extern int SHQueryUserNotificationState(out int state);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [StructLayout(LayoutKind.Sequential)] struct XS { public uint packet; public ushort buttons; public byte lt; public byte rt; public short lx; public short ly; public short rx; public short ry; }
    [DllImport("xinput1_4.dll")] static extern uint XInputGetState(uint idx, out XS s);
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] public struct PM { public IntPtr h; [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)] public string d; }
    delegate bool MEP(IntPtr hMon, IntPtr hdc, IntPtr r, IntPtr p);
    [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MEP cb, IntPtr p);
    [DllImport("dxva2.dll")] static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr h, out uint n);
    [DllImport("dxva2.dll")] static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr h, uint n, [Out] PM[] a);
    [DllImport("dxva2.dll")] static extern bool GetVCPFeatureAndVCPFeatureReply(IntPtr h, byte code, IntPtr type, out uint cur, out uint max);
    [DllImport("dxva2.dll")] static extern bool SetVCPFeature(IntPtr h, byte code, uint val);
    [DllImport("dxva2.dll")] static extern bool DestroyPhysicalMonitors(uint n, PM[] a);

    // Millisekunden seit der letzten Maus-/Tastatureingabe (Ueberlauf-fest)
    public static uint Leerlauf() { LII l = new LII(); l.cbSize = 8; GetLastInputInfo(ref l); return unchecked((uint)Environment.TickCount - l.dwTime); }
    // true, wenn irgendein Programm den Bildschirm anfordert (ES_DISPLAY_REQUIRED)
    public static bool BildschirmAngefordert() { uint v; return CallNtPowerInformation(16, IntPtr.Zero, 0, out v, 4) == 0 && (v & 2) != 0; }
    // 2 = Vollbildanwendung, 3 = D3D-Vollbild (Spiel), 4 = Praesentationsmodus; sonst 0
    public static int Vollbild() { int s; if (SHQueryUserNotificationState(out s) != 0) return 0; return (s == 2 || s == 3 || s == 4) ? s : 0; }
    // Prozess-ID des Vordergrundfensters
    public static uint VordergrundPid() { uint pid; GetWindowThreadProcessId(GetForegroundWindow(), out pid); return pid; }
    // true, wenn das Vordergrundfenster seinen ganzen Monitor bedeckt (echtes Vollbild; maximiert laesst die Taskleiste frei)
    [StructLayout(LayoutKind.Sequential)] struct RC { public int l, t, r, b; }
    [StructLayout(LayoutKind.Sequential)] struct MI { public uint cb; public RC m; public RC w; public uint f; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RC r);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr h, uint flags);
    [DllImport("user32.dll")] static extern bool GetMonitorInfo(IntPtr hMon, ref MI mi);
    public static bool VordergrundFuellt() {
        IntPtr h = GetForegroundWindow(); if (h == IntPtr.Zero) return false;
        RC r; if (!GetWindowRect(h, out r)) return false;
        MI mi = new MI(); mi.cb = (uint)Marshal.SizeOf(typeof(MI));
        if (!GetMonitorInfo(MonitorFromWindow(h, 2), ref mi)) return false;
        return r.l <= mi.m.l && r.t <= mi.m.t && r.r >= mi.m.r && r.b >= mi.m.b;
    }

    // Controller: Zustand je Anschluss; nicht verbundene Anschluesse nur alle 10 s neu pruefen (XInput ist dort langsam)
    static long[] letzter = new long[4]; static bool[] verbunden = new bool[4]; static DateTime naechsteSuche = DateTime.MinValue;
    static long Signatur(XS s) {
        // Knoepfe + Trigger (gedrueckt ab 30) + Sticks grob gerastert (Totzone), damit Stick-Rauschen nicht zaehlt
        Func<short, long> st = v => v > 12000 ? 2 : (v < -12000 ? 1 : 0);
        return s.buttons | ((s.lt > 30 ? 1L : 0) << 16) | ((s.rt > 30 ? 1L : 0) << 17)
             | (st(s.lx) << 18) | (st(s.ly) << 20) | (st(s.rx) << 22) | (st(s.ry) << 24);
    }
    // true, wenn sich an einem Controller seit dem letzten Aufruf etwas geaendert hat
    public static bool ControllerAktiv() {
        bool aktiv = false; bool suchen = DateTime.Now >= naechsteSuche;
        if (suchen) naechsteSuche = DateTime.Now.AddSeconds(10);
        for (uint i = 0; i < 4; i++) {
            if (!verbunden[i] && !suchen) continue;
            XS s; bool ok;
            try { ok = XInputGetState(i, out s) == 0; } catch { return false; }
            if (!ok) { verbunden[i] = false; continue; }
            long sig = Signatur(s);
            if (verbunden[i] && sig != letzter[i]) aktiv = true;
            if (verbunden[i] && sig != 0) aktiv = true;   // gehaltene Eingabe (z. B. Gas geben) zaehlt dauerhaft
            letzter[i] = sig; verbunden[i] = true;
        }
        return aktiv;
    }
    public static int ControllerAnzahl() { int n = 0; foreach (var v in verbunden) if (v) n++; return n; }

    // Setzt D6 auf allen Monitoren, die DDC/CI koennen; liefert "Name: alt->neu" je Monitor
    public static List<string> Setze(uint wert, bool nurLesen) {
        var hs = new List<IntPtr>(); var aus = new List<string>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (h, a, b, c) => { hs.Add(h); return true; }, IntPtr.Zero);
        foreach (var h in hs) {
            uint n; if (!GetNumberOfPhysicalMonitorsFromHMONITOR(h, out n) || n == 0) continue;
            var arr = new PM[n]; if (!GetPhysicalMonitorsFromHMONITOR(h, n, arr)) continue;
            foreach (var m in arr) {
                uint cur, max;
                if (!GetVCPFeatureAndVCPFeatureReply(m.h, 0xD6, IntPtr.Zero, out cur, out max)) continue;   // kein DDC/CI
                if (nurLesen) { aus.Add(m.d + ": D6=" + cur); continue; }
                if (cur == wert) { aus.Add(m.d + (De ? ": schon " : ": already ") + wert); continue; }
                bool ok = SetVCPFeature(m.h, 0xD6, wert);
                aus.Add(m.d + ": " + cur + "->" + wert + (ok ? "" : (De ? " FEHLGESCHLAGEN" : " FAILED")));
            }
            DestroyPhysicalMonitors(n, arr);
        }
        return aus;
    }
}

// Schwarzes Vollbildfenster auf dem internen Notebook-Bildschirm. Das Panel ist OLED: schwarze Pixel sind aus.
// Eigener Thread mit eigener Nachrichtenschleife; stirbt der Prozess, verschwindet das Fenster von selbst.
public static class Notebook {
    [StructLayout(LayoutKind.Sequential)] struct RC { public int l, t, r, b; }
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] struct MIX { public uint cb; public RC m; public RC w; public uint f; [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string dev; }
    delegate bool MEP(IntPtr hMon, IntPtr hdc, IntPtr r, IntPtr p);
    [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MEP cb, IntPtr p);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern bool GetMonitorInfoW(IntPtr h, ref MIX mi);
    [DllImport("user32.dll")] static extern int GetDisplayConfigBufferSizes(uint flags, out uint paths, out uint modes);
    [DllImport("user32.dll")] static extern int QueryDisplayConfig(uint flags, ref uint paths, byte[] p, ref uint modes, byte[] m, IntPtr topo);
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(byte[] packet);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr nach, int x, int y, int w, int hh, uint flags);
    [DllImport("user32.dll")] static extern bool SetWindowDisplayAffinity(IntPtr h, uint a);

    // GDI-Name (\\.\DISPLAYn) des aktiven internen Bildschirms oder null
    public static string Name() {
        uint np, nm; if (GetDisplayConfigBufferSizes(2, out np, out nm) != 0) return null;   // 2 = nur aktive Pfade
        byte[] p = new byte[np * 72], m = new byte[nm * 64];
        if (QueryDisplayConfig(2, ref np, p, ref nm, m, IntPtr.Zero) != 0) return null;
        for (int i = 0; i < np; i++) {
            uint tech = BitConverter.ToUInt32(p, i * 72 + 36);
            if (tech != 0x80000000 && tech != 11 && tech != 13 && tech != 6) continue;   // intern, eDP, UDI intern, LVDS
            byte[] q = new byte[84];
            BitConverter.GetBytes(1).CopyTo(q, 0); BitConverter.GetBytes(84).CopyTo(q, 4);
            Array.Copy(p, i * 72, q, 8, 12);   // Adapter-LUID + Quell-ID
            if (DisplayConfigGetDeviceInfo(q) == 0) return System.Text.Encoding.Unicode.GetString(q, 20, 64).Split('\0')[0];
        }
        return null;
    }
    static bool Flaeche(out RC rc) {
        string name = Name(); RC gef = new RC(); bool ok = false;
        if (name != null) EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (h, a, b, c) => {
            MIX mi = new MIX(); mi.cb = (uint)Marshal.SizeOf(typeof(MIX));
            if (GetMonitorInfoW(h, ref mi) && mi.dev == name) { gef = mi.m; ok = true; }
            return true; }, IntPtr.Zero);
        rc = gef; return ok;
    }

    class Schwarz : Form {
        Timer t = new Timer();
        public Schwarz() {
            FormBorderStyle = FormBorderStyle.None; ShowInTaskbar = false; StartPosition = FormStartPosition.Manual;
            AutoScaleMode = AutoScaleMode.None; BackColor = Color.Black; Text = "Monitor-Ruhe";
            t.Interval = 2000; t.Tick += delegate { Anlegen(); };
        }
        protected override bool ShowWithoutActivation { get { return true; } }
        protected override CreateParams CreateParams { get { CreateParams c = base.CreateParams;
            c.ExStyle |= 0x08000000 | 0x80 | 0x8; return c; } }   // NOACTIVATE, TOOLWINDOW, TOPMOST
        // Lage und "ganz oben" regelmaessig erneuern (Aufloesung/Dock kann wechseln); ohne internen Bildschirm wegklappen
        void Anlegen() {
            RC r;
            if (Flaeche(out r)) SetWindowPos(Handle, new IntPtr(-1), r.l, r.t, r.r - r.l, r.b - r.t, 0x10 | 0x40);   // NOACTIVATE, SHOWWINDOW
            else SetWindowPos(Handle, IntPtr.Zero, 0, 0, 0, 0, 0x10 | 0x80 | 0x4 | 0x2 | 0x1);                        // HIDEWINDOW
        }
        protected override void OnShown(EventArgs e) {
            base.OnShown(e);
            SetWindowDisplayAffinity(Handle, 0x11);   // Bildschirmfotos sehen durch das Fenster hindurch
            Anlegen(); Cursor.Hide(); t.Start();
        }
        protected override void OnFormClosed(FormClosedEventArgs e) { t.Dispose(); base.OnFormClosed(e); }
    }

    static Schwarz fenster; static System.Threading.Thread faden;
    public static bool An() { return faden != null && faden.IsAlive; }
    // Macht den internen Bildschirm schwarz; false, wenn keiner aktiv ist
    public static bool Aus() {
        if (An()) return true;
        if (Name() == null) return false;
        var bereit = new System.Threading.ManualResetEvent(false);
        faden = new System.Threading.Thread(() => {
            try {
                SetThreadDpiAwarenessContext(new IntPtr(-4));   // echte Pixel statt skalierter
                fenster = new Schwarz(); fenster.Shown += delegate { bereit.Set(); };
                Application.Run(fenster);
            } catch { } finally { bereit.Set(); }
        });
        faden.SetApartmentState(System.Threading.ApartmentState.STA); faden.IsBackground = true; faden.Start();
        bereit.WaitOne(5000);
        return An();
    }
    // Nimmt das schwarze Fenster weg; true, wenn eins da war
    public static bool Zeigen() {
        if (!An()) return false;
        try { fenster.BeginInvoke(new Action(() => fenster.Close())); } catch { }
        faden.Join(3000); return true;
    }
}
'@
[MonitorRuhe]::De = $De

# Alle Bildschirme schlafen legen bzw. wecken; liefert die Meldungen fuers Log
function Schlafen {
    [MonitorRuhe]::Setze([uint32]$StandbyWert, $false)
    if ($NotebookSchwarz -and [Notebook]::Aus()) { T 'Notebook-Bildschirm: schwarz' 'Laptop screen: black' }
}
function Wecken {
    if ([Notebook]::Zeigen()) { T 'Notebook-Bildschirm: wieder sichtbar' 'Laptop screen: visible again' }
    [MonitorRuhe]::Setze(1, $false)
}

function Dock { [bool](Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like $DockKennung } | Select-Object -First 1) }

# RDP im Vordergrund und verbunden? Ergebnis 10 s zwischenspeichern (Get-NetTCPConnection ist langsam)
$script:rdpCache = @{ Pid = 0; Bis = [datetime]::MinValue; Wert = '' }
function RdpVordergrund {
    $fpid = [MonitorRuhe]::VordergrundPid()
    if ($fpid -eq 0) { return '' }
    if ($script:rdpCache.Pid -eq $fpid -and (Get-Date) -lt $script:rdpCache.Bis) { return $script:rdpCache.Wert }
    $wert = ''
    $p = Get-Process -Id $fpid -ErrorAction SilentlyContinue
    if ($p -and ($RdpProgramme -contains $p.ProcessName)) {
        $tcp = @(Get-NetTCPConnection -OwningProcess $fpid -State Established -ErrorAction SilentlyContinue)
        if ($tcp.Count -gt 0) { $wert = $p.ProcessName }
    }
    $script:rdpCache = @{ Pid = $fpid; Bis = (Get-Date).AddSeconds(10); Wert = $wert }
    return $wert
}

# Liefert den aktuellen Wachgrund als Text oder '' (Reihenfolge = Prioritaet fuer das Log)
function Wachgrund {
    if ([MonitorRuhe]::BildschirmAngefordert()) { return (T 'Video/Bildschirm angefordert' 'Video/display requested') }
    $v = [MonitorRuhe]::Vollbild()
    if ($v -ne 0) {
        # Vordergrundprogramm mitloggen. Ein RDP-Programm im Vollbild zaehlt nur, wenn es verbunden ist
        # (16.12.: Windows App blieb nach dem Trennen 33 Min im Vollbild und hielt den Monitor an).
        $fp = Get-Process -Id ([MonitorRuhe]::VordergrundPid()) -ErrorAction SilentlyContinue
        $wer = if ($fp) { $fp.ProcessName } else { '?' }
        # Status 2 meldet Windows auch fuer unsichtbare Vollbild-Overlays (17.12.: Hermes' cua-driver), egal was
        # vorne ist -> nur zaehlen, wenn das Vordergrundfenster selbst Vollbild ist und nicht Desktop/Taskleiste.
        if ($v -eq 2 -and ($wer -eq 'explorer' -or -not [MonitorRuhe]::VordergrundFuellt())) { $v = 0 }
        if ($v -ne 0 -and -not ($fp -and ($RdpProgramme -contains $fp.ProcessName))) {
            if ($v -eq 3) { return (T "Spiel (D3D-Vollbild, $wer)" "Game (D3D full screen, $wer)") }
            if ($v -eq 2) { return (T "Vollbild ($wer)" "Full screen ($wer)") }
            return (T "Praesentationsmodus ($wer)" "Presentation mode ($wer)")
        }
    }
    $r = RdpVordergrund
    if ($r) { return (T "RDP ($r) im Vordergrund" "RDP ($r) in the foreground") }
    return ''
}

if ($Probe) {
    [void][MonitorRuhe]::ControllerAktiv()
    $g = Wachgrund
    (T 'Leerlauf Maus/Tastatur: {0:N0} s, Dock: {1}, Controller verbunden: {2}' 'Mouse/keyboard idle: {0:N0} s, dock: {1}, controllers connected: {2}') -f ([MonitorRuhe]::Leerlauf() / 1000), (Dock), [MonitorRuhe]::ControllerAnzahl()
    (T 'Wachgrund: ' 'Reason to stay awake: ') + $(if ($g) { $g } else { T 'keiner' 'none' })
    $fp = Get-Process -Id ([MonitorRuhe]::VordergrundPid()) -ErrorAction SilentlyContinue
    (T 'Vordergrund: ' 'Foreground: ') + $(if ($fp) { $fp.ProcessName } else { '?' }) + (T ', Vollbild-Status: ' ', full-screen state: ') + [MonitorRuhe]::Vollbild() + (T ', fuellt Bildschirm: ' ', fills the screen: ') + [MonitorRuhe]::VordergrundFuellt()
    $nb = [Notebook]::Name()
    (T 'Notebook-Bildschirm: ' 'Laptop screen: ') + $(if ($nb) { $nb } else { T 'nicht aktiv' 'not active' })
    [MonitorRuhe]::Setze(0, $true)
    return
}

if ($TestSchwarz -gt 0) {
    (T 'schwarz: ' 'black: ') + [Notebook]::Aus()
    Start-Sleep -Seconds $TestSchwarz
    (T 'weggenommen: ' 'removed: ') + [Notebook]::Zeigen()
    return
}

# Nur eine Instanz
$mutex = New-Object System.Threading.Mutex($false, 'Local\Monitor-Ruhe')
if (-not $mutex.WaitOne(0)) { return }

# Falls ein frueherer Lauf den Monitor im Standby zurueckgelassen hat
$r = [MonitorRuhe]::Setze(1, $false) | Where-Object { $_ -notmatch ': (schon|already) ' }
Log ((T 'gestartet' 'started') + $(if ($r) { (T ' - Monitor eingeschaltet: ' ' - monitor turned on: ') + ($r -join ', ') } else { '' }))

$aus = $false
$dock = Dock; $dockGeprueft = Get-Date
$letzteAktivitaet = Get-Date     # letzter Zeitpunkt mit Controller-Eingabe oder Wachgrund
$letzterGrund = ''               # zuletzt geloggter Wachgrund
$kandidat = ''; $kandidatSeit = Get-Date   # aktueller Wachgrund und seit wann er unveraendert ist
try {
    $ende = if ($MaxMinuten -gt 0) { (Get-Date).AddMinutes($MaxMinuten) } else { [datetime]::MaxValue }
    while ((Get-Date) -lt $ende) {
        if ($aus) { Start-Sleep -Milliseconds 300 } else { Start-Sleep -Seconds $TaktSekunden }   # im Schlaf schneller, damit das Wecken nicht traege wirkt
        $jetzt = Get-Date
        if (($jetzt - $dockGeprueft).TotalSeconds -ge 60) { $dock = Dock; $dockGeprueft = $jetzt }
        $leer = [MonitorRuhe]::Leerlauf()
        $pad = [MonitorRuhe]::ControllerAktiv()
        if ($pad) { $letzteAktivitaet = $jetzt }

        if (-not $aus) {
            $grund = Wachgrund
            # Loggen erst, wenn der neue Zustand $WachgrundStabilSekunden unveraendert hielt (nur Log-Daempfung,
            # geschaltet wird sofort). Zeit im Log = Beginn des Zustands.
            if ($grund -ne $kandidat) { $kandidat = $grund; $kandidatSeit = $jetzt }
            if ($kandidat -ne $letzterGrund -and ($jetzt - $kandidatSeit).TotalSeconds -ge $WachgrundStabilSekunden) {
                $seit = (T ' (seit {0:HH:mm:ss})' ' (since {0:HH:mm:ss})') -f $kandidatSeit
                Log $(if ($kandidat) { (T 'Wachgrund: ' 'Staying awake: ') + $kandidat + $seit } else { (T 'Wachgrund weg: ' 'No longer staying awake: ') + $letzterGrund + $seit })
                $letzterGrund = $kandidat
            }
            if ($grund) { $letzteAktivitaet = $jetzt }
            $untaetig = [math]::Min([double]$leer, ($jetzt - $letzteAktivitaet).TotalMilliseconds)
            $grenze = 60000 * $(if ($dock) { $MitDockMinuten } else { $OhneDockMinuten })
            if ($untaetig -ge $grenze) {
                $r = @(Schlafen)
                if ($r) { $aus = $true; Log ((T 'Standby nach {0} Min ohne Aktivitaet (Dock={1}): {2}' 'Standby after {0} min without activity (dock={1}): {2}') -f [int]($untaetig / 60000), $dock, ($r -join ', ')) }
                else    { Start-Sleep -Seconds 30 }   # kein schaltbarer Bildschirm da - seltener pruefen
            }
        }
        elseif ($leer -lt 5000 -or $pad) {
            $r = @(Wecken)
            $aus = $false; $letzteAktivitaet = $jetzt
            Log ((T 'Eingabe' 'Input') + $(if ($pad) { ' (Controller)' } else { '' }) + (T ' -> an: ' ' -> on: ') + ($r -join ', '))
        }
    }
}
finally {
    if ($aus) { [void]@(Wecken); Log (T 'beendet -> Monitor eingeschaltet' 'stopped -> monitor turned on') } else { Log (T 'beendet' 'stopped') }
    $mutex.ReleaseMutex()
}
