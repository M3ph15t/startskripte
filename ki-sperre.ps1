# ki-sperre.ps1 - haelt die Microsoft-KI-Pakete (WindowsWorkload.*, Copilot+-Modelle) dauerhaft fern
# Sie belegen rund 15 GB und werden von Windows ueber Updates/Modell-Caching immer wieder nachgeladen.
# Bei jedem Lauf:
#   - Dienst WSAIFabricSvc (haelt die Pakete fest) aus und deaktiviert
#   - Agenten-Dienste IsoEnvBroker/IsolationSession/IsoSessionCore deaktiviert
#   - geplante Aufgaben \Microsoft\Windows\WindowsAI\* deaktiviert (ModelCaching laedt Modelle)
#   - nachgeladene WindowsWorkload-Pakete deprovisionieren und fuer alle Benutzer entfernen
# Laeuft als SYSTEM per geplanter Aufgabe "KI-Sperre" (Systemstart + alle 3 Stunden).
# Log (nur wenn etwas zu tun war): Log\ki-sperre.log neben dem Skript
# Rueckgaengig: Aufgabe loeschen, WSAIFabricSvc auf Automatisch, Aufgaben wieder aktivieren.
# 15.12.2026 (Claude Code)
param(
    [switch]$Probe   # nur anzeigen, was zu tun waere, nichts aendern
)

$log = Join-Path $PSScriptRoot 'Log\ki-sperre.log'
function Log([string]$t) {
    if ($Probe) { Write-Output "[Probe] $t"; return }
    Add-Content -Path $log -Value ('{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $t) -Encoding UTF8
    $z = Get-Content $log -ErrorAction SilentlyContinue
    if ($z.Count -gt 1000) { $z | Select-Object -Last 600 | Set-Content $log -Encoding UTF8 }
}

# 1) Dienste
$svc = Get-Service WSAIFabricSvc -ErrorAction SilentlyContinue
if ($svc -and ($svc.StartType -ne 'Disabled' -or $svc.Status -ne 'Stopped')) {
    Log ("WSAIFabricSvc war {0}/{1} -> gestoppt, deaktiviert" -f $svc.Status, $svc.StartType)
    if (-not $Probe) {
        Set-Service WSAIFabricSvc -StartupType Disabled -ErrorAction SilentlyContinue
        Stop-Service WSAIFabricSvc -Force -ErrorAction SilentlyContinue
    }
}
foreach ($n in 'IsoEnvBroker', 'IsolationSession', 'IsoSessionCore') {
    $k = "HKLM:\SYSTEM\CurrentControlSet\Services\$n"
    if (Test-Path $k) {
        $s = (Get-ItemProperty $k -Name Start -ErrorAction SilentlyContinue).Start
        if ($s -ne 4) {
            Log "$n Start=$s -> 4 (deaktiviert)"
            if (-not $Probe) { Set-ItemProperty $k -Name Start -Value 4 -Type DWord }
        }
    }
}

# 2) Hybrid Compute Framework (WorkloadManager\HCF\Status IsHcfPresent=0) bewusst NICHT:
#    Schluessel nur fuer TrustedInstaller/WSAIFabricSvc beschreibbar, Dienst ist ohnehin aus.

# 3) Geplante KI-Aufgaben
Get-ScheduledTask -TaskPath '\Microsoft\Windows\WindowsAI\*' -ErrorAction SilentlyContinue |
    Where-Object State -ne 'Disabled' | ForEach-Object {
        Log ("Aufgabe deaktiviert: {0}{1}" -f $_.TaskPath, $_.TaskName)
        if (-not $Probe) { $_ | Disable-ScheduledTask -ErrorAction SilentlyContinue | Out-Null }
    }

# 4) Nachgeladene Pakete
$prov = @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Where-Object DisplayName -like 'WindowsWorkload*')
$inst = @(Get-AppxPackage -AllUsers -Name 'WindowsWorkload*' -ErrorAction SilentlyContinue)
if ($prov.Count -or $inst.Count) {
    Log ("Gefunden: {0} vorinstalliert, {1} installiert" -f $prov.Count, $inst.Count)
    if (-not $Probe) {
        Get-Process WorkloadsSessionHost, WorkloadsSessionManager -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        foreach ($p in $prov) {
            try { Remove-AppxProvisionedPackage -Online -AllUsers -PackageName $p.PackageName -ErrorAction Stop | Out-Null }
            catch { Log ("FEHLER deprov {0}: {1}" -f $p.DisplayName, ($_.Exception.Message -split "`n")[0]) }
        }
        # Hauptpakete vor Frameworks
        foreach ($p in ($inst | Sort-Object @{e = { $_.IsFramework } }, Name)) {
            try { Remove-AppxPackage -AllUsers -Package $p.PackageFullName -ErrorAction Stop }
            catch { Log ("FEHLER {0}: {1}" -f $p.PackageFullName, ($_.Exception.Message -split "`n")[0]) }
        }
        $rest = @(Get-AppxPackage -AllUsers -Name 'WindowsWorkload*' -ErrorAction SilentlyContinue).Count
        Log "Entfernt, Rest installiert: $rest"
    }
}
