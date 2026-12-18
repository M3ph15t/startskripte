# LidDelay.ps1 - Modern Standby erst, wenn der Deckel zu ist UND das Notebook
# seit X Sekunden durchgehend auf Akku laeuft. Kurze Netzteil-Aussetzer
# brechen den Countdown ab.
#
# Ausloesung: Das Skript setzt im Akkubetrieb "Bildschirm ausschalten nach" auf
# 1 s und "Energie sparen nach" auf 2 s. Windows geht dann ueber den regulaeren
# Leerlauf-Weg in den Modern Standby (Kernel-Power 506, Grund: Idle Timeout).
# Bei Deckel auf oder Netzstrom werden beide Originalwerte wiederhergestellt.
#
# Zusaetzlich: Bei geschlossenem Deckel wird der Fingerabdrucksensor deaktiviert,
# damit Windows Hello die PIN vorauswaehlt. Beim Aufklappen wird er wieder aktiviert.
# Dafuer muss das Skript mit Administratorrechten laufen (Aufgabe: "Mit hoechsten
# Privilegien ausfuehren"). Ohne Sensor (oder ohne Rechte) laeuft der Rest normal.
#
# Voraussetzung: Deckel-Aktion fuer Netz und Akku auf "Nichts unternehmen".
# Fuer Windows PowerShell 5.1 (powershell.exe) gedacht.

# 02.12.2026: Laeuft als SYSTEM ab Systemstart (Aufgabe "LidDelay", Trigger "Beim Start"), damit der Sensor schon
# am Anmeldebildschirm zum Deckel passt. -LogDir legt fest, wohin Log und Zustandsdatei geschrieben werden.
param([int]$DelaySeconds = 180, [string]$FingerprintId = '', [string]$LogDir = '')

# --- Initialer Zustand ermitteln (vor dem Fenster-Start) ---
$initialLidClosed = $false
try {
    $lid = Get-CimInstance -Namespace root/wmi -ClassName MSPower_LidSwitch -ErrorAction Stop | Select-Object -First 1
    # LidState: 1 = Deckel zu, 2 = Deckel offen (MSPower_LidSwitch.LidState)
    $initialLidClosed = ($lid.LidState -eq 1)
} catch {
    # WMI nicht verfuegbar/leer -> offen annehmen
    $initialLidClosed = $false
}

$initialOnBattery = $false
try {
    $bat = Get-CimInstance -ClassName Win32_Battery -ErrorAction Stop
    if ($bat) {
        # PowerOnline: 1 = an Netzstrom, 0 = auf Akku
        $initialOnBattery = ($bat.PowerOnline -eq 0)
    }
} catch { $initialOnBattery = $false }

# Fingerabdrucksensor automatisch ermitteln, falls nicht angegeben
if (-not $FingerprintId) {
    $fp = Get-PnpDevice -Class Biometric -ErrorAction SilentlyContinue |
          Where-Object { $_.FriendlyName -match 'Fingerprint|Fingerabdruck' -and $_.InstanceId -notmatch '^ROOT\\' } |
          Select-Object -First 1
    if ($fp) { $FingerprintId = $fp.InstanceId }
}

$dir = if ($LogDir) { $LogDir } else { Join-Path $env:LOCALAPPDATA 'LidDelay' }
New-Item -ItemType Directory -Path $dir -Force | Out-Null

Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public class LidDelayForm : Form
{
    static readonly Guid LID         = new Guid("BA3E0F4D-B817-4094-A2D1-D56379E6A0F3");
    static readonly Guid ACDC        = new Guid("5D3E9A59-E9D5-4B00-A6BD-FF34FF516548");
    static readonly Guid SUB_SLEEP   = new Guid("238C9FA8-0AAD-41ED-83F4-97BE242C8F20");
    static readonly Guid STANDBYIDLE = new Guid("29F6C1DB-86DA-48C5-9FDB-F2B67B1F44DA");
    static readonly Guid SUB_VIDEO   = new Guid("7516B95F-F776-4464-8C53-06167F40CC99");
    static readonly Guid VIDEOIDLE   = new Guid("3C0BC021-C8A8-4E07-A973-6B14CBCB2B7E");
    const int WM_POWERBROADCAST = 0x0218;
    const int PBT_POWERSETTINGCHANGE = 0x8013;

    [DllImport("user32.dll")]   static extern IntPtr RegisterPowerSettingNotification(IntPtr h, ref Guid g, int flags);
    [DllImport("powrprof.dll")] static extern uint PowerGetActiveScheme(IntPtr root, out IntPtr scheme);
    [DllImport("powrprof.dll")] static extern uint PowerReadDCValueIndex(IntPtr root, ref Guid scheme, ref Guid sub, ref Guid setting, out uint value);
    [DllImport("powrprof.dll")] static extern uint PowerWriteDCValueIndex(IntPtr root, ref Guid scheme, ref Guid sub, ref Guid setting, uint value);
    [DllImport("powrprof.dll")] static extern uint PowerSetActiveScheme(IntPtr root, ref Guid scheme);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr h);

    bool lidClosed;
    bool onBattery;
    bool armed = false;
    uint origVideo = 0, origStandby = 0;
    readonly Timer timer = new Timer();
    readonly Timer fpRetryTimer = new Timer();
    readonly string logFile, stateFile;
    readonly string fpDevice;
    bool fpDisabled = false; // 02.12.2026: tatsaechlicher Zustand wird erst nach der ersten Deckelmeldung gesetzt
    bool lidKnown = false;   // erst true nach der ersten LID-Meldung von Windows
    const int WM_QUERYENDSESSION = 0x0011;
    bool endingDone = false;
    int fpRetryCount = 0;
    const int FP_MAX_RETRIES = 3;

    public LidDelayForm(int delaySeconds, string dir, string fingerprintId, bool initialLidClosed, bool initialOnBattery)
    {
        fpDevice = fingerprintId ?? "";
        logFile = Path.Combine(dir, "lid-delay.log");
        stateFile = Path.Combine(dir, "original_dc_values.txt");
        lidClosed = initialLidClosed;
        onBattery = initialOnBattery;
        ShowInTaskbar = false;
        FormBorderStyle = FormBorderStyle.None;
        timer.Interval = delaySeconds * 1000;
        timer.Tick += (s, e) => { timer.Stop(); if (lidClosed && onBattery) Arm(); };
        fpRetryTimer.Interval = 10000;
        fpRetryTimer.Tick += (s, e) => { fpRetryTimer.Stop(); if (++fpRetryCount <= FP_MAX_RETRIES) SensorNachpruefen(); };
    }

    static Guid ActiveScheme()
    {
        IntPtr p;
        PowerGetActiveScheme(IntPtr.Zero, out p);
        Guid g = (Guid)Marshal.PtrToStructure(p, typeof(Guid));
        LocalFree(p);
        return g;
    }

    static uint ReadDC(Guid sub, Guid setting, out uint value)
    {
        Guid scheme = ActiveScheme();
        return PowerReadDCValueIndex(IntPtr.Zero, ref scheme, ref sub, ref setting, out value);
    }

    static uint WriteDC(uint video, uint standby)
    {
        Guid scheme = ActiveScheme();
        Guid sv = SUB_VIDEO, v = VIDEOIDLE, ss = SUB_SLEEP, s = STANDBYIDLE;
        uint r = PowerWriteDCValueIndex(IntPtr.Zero, ref scheme, ref sv, ref v, video);
        if (r == 0) r = PowerWriteDCValueIndex(IntPtr.Zero, ref scheme, ref ss, ref s, standby);
        if (r == 0) r = PowerSetActiveScheme(IntPtr.Zero, ref scheme);
        return r;
    }

    void Arm()
    {
        uint r = ReadDC(SUB_VIDEO, VIDEOIDLE, out origVideo);
        if (r == 0) r = ReadDC(SUB_SLEEP, STANDBYIDLE, out origStandby);
        if (r != 0) { Log("Lesen fehlgeschlagen, Fehler " + r); return; }
        File.WriteAllText(stateFile, origVideo + ";" + origStandby);
        r = WriteDC(1, 2);
        if (r != 0) { Log("Schreiben fehlgeschlagen, Fehler " + r); return; }
        armed = true;
        Log("Wartezeit abgelaufen -> Leerlauf-Standby scharf (Original: Bildschirm " + origVideo + " s, Standby " + origStandby + " s)");
        if (fpDevice.Length > 0 && fpDisabled) SetFingerprint(true);
    }

    void Restore(uint video, uint standby)
    {
        uint r = WriteDC(video, standby);
        Log(r == 0 ? "Originalwerte wiederhergestellt (Bildschirm " + video + " s, Standby " + standby + " s)"
                   : "Wiederherstellen fehlgeschlagen, Fehler " + r);
        if (r == 0) { try { File.Delete(stateFile); } catch { } }
        armed = false;
    }

    protected override void SetVisibleCore(bool value)
    {
        if (!IsHandleCreated) CreateHandle();
        base.SetVisibleCore(false);
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        Log("gestartet" + (fpDevice.Length > 0 ? " (Fingerabdrucksensor: " + fpDevice + ")" : " (kein Fingerabdrucksensor)") +
            " [Deckel: " + (lidClosed ? "zu" : "offen") + ", " + (onBattery ? "Akku" : "Netz") + "]");

        // Scharfen Zustand aus vorigem Lauf aufraeumen
        if (File.Exists(stateFile))
        {
            string[] p = File.ReadAllText(stateFile).Trim().Split(';');
            uint v, s;
            if (p.Length == 2 && uint.TryParse(p[0], out v) && uint.TryParse(p[1], out s)) Restore(v, s);
        }
        string oldState = Path.Combine(Path.GetDirectoryName(stateFile), "original_standbyidle_dc.txt");
        if (File.Exists(oldState))
        {
            uint s, v;
            if (uint.TryParse(File.ReadAllText(oldState).Trim(), out s) && ReadDC(SUB_VIDEO, VIDEOIDLE, out v) == 0) Restore(v, s);
            try { File.Delete(oldState); } catch { }
        }

        // 02.12.2026: Sensor NICHT mehr blind einschalten. Der Deckelzustand ist erst bekannt, wenn Windows nach
        // RegisterPowerSettingNotification die erste LID-Meldung schickt (WMI liefert hier nichts). Vorher
        // Ein- und gleich danach Ausschalten lief ins Leere (Geraet startete noch, blieb danach an).
        // Kommt binnen 10 s keine Meldung, gilt der Startwert (fpRetryTimer).
        if (fpDevice.Length > 0) fpRetryTimer.Start();

        Evaluate();

        Guid l = LID, a = ACDC;
        RegisterPowerSettingNotification(Handle, ref l, 0);
        RegisterPowerSettingNotification(Handle, ref a, 0);
    }

    protected override void WndProc(ref Message m)
    {
        // Herunterfahren/Neustart/Abmelden: Sensor wieder einschalten, sonst bleibt er
        // ueber den Neustart deaktiviert und fehlt am Anmeldebildschirm
        if (m.Msg == WM_QUERYENDSESSION && !endingDone)
        {
            endingDone = true;
            timer.Stop();
            if (armed) Restore(origVideo, origStandby);
            // 02.12.2026: nur bei offenem Deckel einschalten - sonst bietet der Anmeldebildschirm nach dem Neustart
            // am Dock (Deckel zu) den Fingerabdruck statt PIN/Gesicht an
            if (fpDevice.Length > 0 && !lidClosed) { Log("Sitzungsende -> Sensor aktivieren"); SetFingerprint(true); }
            else if (fpDevice.Length > 0) Log("Sitzungsende bei geschlossenem Deckel -> Sensor bleibt aus");
            m.Result = (IntPtr)1;
            return;
        }
        if (m.Msg == WM_POWERBROADCAST && m.WParam.ToInt64() == PBT_POWERSETTINGCHANGE)
        {
            Guid g = (Guid)Marshal.PtrToStructure(m.LParam, typeof(Guid));
            int data = Marshal.ReadInt32(m.LParam, 20);
            if (g == LID) { lidClosed = (data == 0); lidKnown = true; }
            else if (g == ACDC) onBattery = (data != 0);
            Evaluate();
        }
        base.WndProc(ref m);
    }

    void Evaluate()
    {
        Log("Deckel " + (lidClosed ? "zu" : "offen") + ", " + (onBattery ? "Akku" : "Netz"));
        if (lidClosed && onBattery) { if (!timer.Enabled && !armed) timer.Start(); }
        else { timer.Stop(); if (armed) Restore(origVideo, origStandby); }
        if (fpDevice.Length > 0 && lidKnown && !armed && lidClosed != fpDisabled) { SetFingerprint(!lidClosed); fpRetryCount = 0; fpRetryTimer.Stop(); fpRetryTimer.Start(); }
    }

    // 02.12.2026: 10 s nach jeder Sensor-Umschaltung (und einmal nach dem Start) den Sollzustand erneut setzen.
    // pnputil meldet "bereits so" (Code 50), wenn alles stimmt - sonst wird der Zustand korrigiert.
    void SensorNachpruefen()
    {
        if (fpDevice.Length == 0 || armed) return;
        if (!lidKnown) { lidKnown = true; Log("keine Deckelmeldung erhalten -> Startwert " + (lidClosed ? "zu" : "offen")); }
        SetFingerprint(!lidClosed);
    }

    void SetFingerprint(bool enable)
    {
        try
        {
            ProcessStartInfo psi = new ProcessStartInfo(
                Path.Combine(Environment.SystemDirectory, "pnputil.exe"),
                (enable ? "/enable-device \"" : "/disable-device \"") + fpDevice + "\"");
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.RedirectStandardOutput = true;
            using (Process p = Process.Start(psi))
            {
                string ausgabe = p.StandardOutput.ReadToEnd();
                p.WaitForExit(15000);
                // 02.12.2026: Code 50 heisst NICHT "bereits so", sondern "nicht unterstuetzt" (z. B. Neustart fuer das
                // Geraet ausstehend) - frueher als Erfolg gewertet, der Sensor blieb dann an. Nur 0 ist Erfolg;
                // "bereits aktiviert/deaktiviert" erkennt der Text.
                bool schonSo = ausgabe.IndexOf("bereits", StringComparison.OrdinalIgnoreCase) >= 0 || ausgabe.IndexOf("already", StringComparison.OrdinalIgnoreCase) >= 0;
                if (p.ExitCode == 0 || schonSo) { fpDisabled = !enable; Log("Fingerabdrucksensor " + (enable ? "aktiviert" : "deaktiviert")); }
                else Log("Fingerabdrucksensor " + (enable ? "aktivieren" : "deaktivieren") + " fehlgeschlagen, pnputil-Code " + p.ExitCode + ": " + ausgabe.Replace("\r", " ").Replace("\n", " ").Trim());
            }
        }
        catch (Exception ex) { Log("Fingerabdrucksensor: Fehler " + ex.Message); }
    }

    const string TimeFormat = "yyyy-MM-dd HH:mm:ss";
    DateTime lastPrune = DateTime.MinValue;

    void Log(string s)
    {
        try { File.AppendAllText(logFile, DateTime.Now.ToString(TimeFormat) + "  " + s + Environment.NewLine); }
        catch { }
        if (DateTime.Now - lastPrune > TimeSpan.FromHours(1)) PruneLog();
    }

    void PruneLog()
    {
        lastPrune = DateTime.Now;
        try
        {
            if (!File.Exists(logFile)) return;
            DateTime cutoff = DateTime.Now.AddHours(-24);
            List<string> keep = new List<string>();
            foreach (string line in File.ReadAllLines(logFile))
            {
                DateTime t;
                if (line.Length >= 19 &&
                    DateTime.TryParseExact(line.Substring(0, 19), TimeFormat, CultureInfo.InvariantCulture, DateTimeStyles.None, out t) &&
                    t >= cutoff)
                    keep.Add(line);
            }
            File.WriteAllLines(logFile, keep.ToArray());
        }
        catch { }
    }
}
'@

[System.Windows.Forms.Application]::Run((New-Object LidDelayForm $DelaySeconds, $dir, $FingerprintId, $initialLidClosed, $initialOnBattery))
