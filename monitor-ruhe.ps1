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
#   - Interner Notebook-Bildschirm kann kein DDC/CI und bleibt unberuehrt.
# Laeuft dauerhaft per geplanter Aufgabe "Monitor-Ruhe" (bei Anmeldung). Log: Log\monitor-ruhe.log neben dem Skript
# 15.12.2026 (Claude Code); 15.12.2026 Wachgruende Spiel/Vollbild, Controller, RDP ergaenzt; 16.12.2026 Vollbild mit Programmname, RDP-Vollbild nur verbunden, Log-Daempfung (Hermes 16.12.) korrigiert;
#   17.12.2026 "Vollbild" (Status 2) zaehlt nur, wenn das Vordergrundfenster selbst den Bildschirm fuellt und nicht
#   explorer ist (Hermes' cua-driver-Overlay ist ein unsichtbares Vollbildfenster und hielt den Monitor wach)
param(
    [int]$MitDockMinuten  = 5,
    [int]$OhneDockMinuten = 10,
    [int]$StandbyWert     = 4,      # 4 = Standby, 5 = Aus (wie Netztaste, wecken per DDC evtl. unsicher)
    [int]$TaktSekunden    = 2,
    [string[]]$RdpProgramme = @('mstsc', 'mRemoteNG', 'msrdc'),
    [int]$MaxMinuten      = 0,      # nur fuer Tests: nach so vielen Minuten sauber beenden (0 = nie)
    [int]$WachgrundStabilSekunden = 20, # Wachgrund erst loggen, wenn er so lange stabil ist (RDP-Flackern daempfen)
    [switch]$Probe                  # nur Zustand anzeigen, nichts schalten
)

$log = Join-Path $PSScriptRoot 'Log\monitor-ruhe.log'
function Log([string]$t) {
    Add-Content -Path $log -Value ('{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $t) -Encoding UTF8
    $z = Get-Content $log -ErrorAction SilentlyContinue
    if ($z.Count -gt 1000) { $z | Select-Object -Last 600 | Set-Content $log -Encoding UTF8 }
}

Add-Type -TypeDefinition @'
using System; using System.Collections.Generic; using System.Runtime.InteropServices;
public static class MonitorRuhe {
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
                if (cur == wert) { aus.Add(m.d + ": schon " + wert); continue; }
                bool ok = SetVCPFeature(m.h, 0xD6, wert);
                aus.Add(m.d + ": " + cur + "->" + wert + (ok ? "" : " FEHLGESCHLAGEN"));
            }
            DestroyPhysicalMonitors(n, arr);
        }
        return aus;
    }
}
'@

function Dock { [bool](Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like 'USB\VID_03F0&PID_03B7\*' } | Select-Object -First 1) }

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
    if ([MonitorRuhe]::BildschirmAngefordert()) { return 'Video/Bildschirm angefordert' }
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
            if ($v -eq 3) { return "Spiel (D3D-Vollbild, $wer)" }
            if ($v -eq 2) { return "Vollbild ($wer)" }
            return "Praesentationsmodus ($wer)"
        }
    }
    $r = RdpVordergrund
    if ($r) { return "RDP ($r) im Vordergrund" }
    return ''
}

if ($Probe) {
    [void][MonitorRuhe]::ControllerAktiv()
    $g = Wachgrund
    'Leerlauf Maus/Tastatur: {0:N0} s, Dock: {1}, Controller verbunden: {2}' -f ([MonitorRuhe]::Leerlauf() / 1000), (Dock), [MonitorRuhe]::ControllerAnzahl()
    'Wachgrund: ' + $(if ($g) { $g } else { 'keiner' })
    $fp = Get-Process -Id ([MonitorRuhe]::VordergrundPid()) -ErrorAction SilentlyContinue
    'Vordergrund: ' + $(if ($fp) { $fp.ProcessName } else { '?' }) + ', Vollbild-Status: ' + [MonitorRuhe]::Vollbild() + ', fuellt Bildschirm: ' + [MonitorRuhe]::VordergrundFuellt()
    [MonitorRuhe]::Setze(0, $true)
    return
}

# Nur eine Instanz
$mutex = New-Object System.Threading.Mutex($false, 'Local\Monitor-Ruhe')
if (-not $mutex.WaitOne(0)) { return }

# Falls ein frueherer Lauf den Monitor im Standby zurueckgelassen hat
$r = [MonitorRuhe]::Setze(1, $false) | Where-Object { $_ -notmatch 'schon' }
Log ('gestartet' + $(if ($r) { ' - Monitor eingeschaltet: ' + ($r -join ', ') } else { '' }))

$aus = $false
$dock = Dock; $dockGeprueft = Get-Date
$letzteAktivitaet = Get-Date     # letzter Zeitpunkt mit Controller-Eingabe oder Wachgrund
$letzterGrund = ''               # zuletzt geloggter Wachgrund
$kandidat = ''; $kandidatSeit = Get-Date   # aktueller Wachgrund und seit wann er unveraendert ist
try {
    $ende = if ($MaxMinuten -gt 0) { (Get-Date).AddMinutes($MaxMinuten) } else { [datetime]::MaxValue }
    while ((Get-Date) -lt $ende) {
        Start-Sleep -Seconds $TaktSekunden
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
                $seit = ' (seit {0:HH:mm:ss})' -f $kandidatSeit
                Log $(if ($kandidat) { 'Wachgrund: ' + $kandidat + $seit } else { 'Wachgrund weg: ' + $letzterGrund + $seit })
                $letzterGrund = $kandidat
            }
            if ($grund) { $letzteAktivitaet = $jetzt }
            $untaetig = [math]::Min([double]$leer, ($jetzt - $letzteAktivitaet).TotalMilliseconds)
            $grenze = 60000 * $(if ($dock) { $MitDockMinuten } else { $OhneDockMinuten })
            if ($untaetig -ge $grenze) {
                $r = [MonitorRuhe]::Setze([uint32]$StandbyWert, $false)
                if ($r) { $aus = $true; Log ('Standby nach {0} Min ohne Aktivitaet (Dock={1}): {2}' -f [int]($untaetig / 60000), $dock, ($r -join ', ')) }
                else    { Start-Sleep -Seconds 30 }   # kein DDC-Monitor da (z. B. unterwegs) - seltener pruefen
            }
        }
        elseif ($leer -lt 5000 -or $pad) {
            $r = [MonitorRuhe]::Setze(1, $false)
            $aus = $false; $letzteAktivitaet = $jetzt
            Log ('Eingabe' + $(if ($pad) { ' (Controller)' } else { '' }) + ' -> an: ' + ($r -join ', '))
        }
    }
}
finally {
    if ($aus) { [void][MonitorRuhe]::Setze(1, $false); Log 'beendet -> Monitor eingeschaltet' } else { Log 'beendet' }
    $mutex.ReleaseMutex()
}
