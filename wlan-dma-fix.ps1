# WLAN-DMA-Fix: keeps DMA remapping switched off for the Wi-Fi card (MediaTek MT7925, service mtkwecx).
# Why: with DMA remapping, every transfer goes through the hypervisor's IOMMU remapping, which capped uploads
# at about 45 MB/s here (measured: 45-47 MB/s with it, 111-113 MB/s without).
# It uses the per-device value (Windows 11 24H2 and later):
#   HKLM\SYSTEM\CurrentControlSet\Enum\<card>\Device Parameters\DMA Management\RemappingSupported = 0
# This takes precedence over the driver value Services\mtkwecx\Parameters\DmaRemappingCompatible, which the driver
# sets back to 1 every time the card restarts.
# The script only acts if the device value is missing or not 0 (for example after a driver reinstall): it then sets
# the value and restarts the card once. Otherwise it does nothing.
# Runs as the scheduled task "WLAN-DMA-Fix" at startup (SYSTEM). Log: Log\wlan-dma-fix.log.
# To undo: delete the task (Unregister-ScheduledTask -TaskName 'WLAN-DMA-Fix') and delete the "DMA Management" key
# under the card's Device Parameters, then restart the card.
# Security note: DMA remapping protects memory against malicious devices. The script turns it off for this card only.
# -Sprache auto|de|en sets the message language.
#
# Deutsch:
# WLAN-DMA-Fix: haelt das DMA-Remapping fuer die WLAN-Karte (MediaTek MT7925, Dienst mtkwecx) abgeschaltet.
# Hintergrund: Mit DMA-Remapping laeuft jeder Sendevorgang ueber das IOMMU-DMA-Remapping des Hypervisors,
# das deckelt den Upload bei ca. 45 MB/s (gemessen 03.12.2026: 45-47 MB/s mit, 111-113 MB/s ohne).
# Seit 08.12.2026 ueber den geraetebezogenen Wert (Windows 11 24H2+):
#   HKLM\SYSTEM\CurrentControlSet\Enum\<Karte>\Device Parameters\DMA Management\RemappingSupported = 0
# Er hat Vorrang vor dem alten Treiberwert Services\mtkwecx\Parameters\DmaRemappingCompatible, den der Treiber
# bei jedem Neustart der Karte wieder auf 1 setzt - der alte Wert ist deshalb egal und wird nicht mehr angefasst.
# Getestet 08.12.2026: Treiberwert 1 + Geraetewert 0 -> 111-112 MB/s, auch nach zwei Kartenneustarts.
# Diese Aufgabe greift nur ein, wenn der Geraetewert fehlt oder nicht 0 ist (z. B. nach Treiber-Neuinstallation):
# dann Wert setzen und Karte einmal neu starten. Sonst passiert nichts.
# Laeuft als Aufgabe "WLAN-DMA-Fix" beim Systemstart (SYSTEM). Protokoll: Log\wlan-dma-fix.log.
# Rueckgaengig: Aufgabe loeschen (Unregister-ScheduledTask -TaskName 'WLAN-DMA-Fix') und den Schluessel
# "DMA Management" unter Device Parameters der Karte loeschen, danach Karte neu starten.
param(
    [ValidateSet('auto', 'de', 'en')][string]$Sprache = 'auto'
)

# Sprache der Meldungen: auto folgt Windows (Deutsch, sonst Englisch)
$De = if ($Sprache -eq 'auto') { (Get-UICulture).TwoLetterISOLanguageName -eq 'de' } else { $Sprache -eq 'de' }
function T([string]$Deutsch, [string]$Englisch) { if ($De) { $Deutsch } else { $Englisch } }

$ErrorActionPreference = 'Stop'
$log = Join-Path $PSScriptRoot 'Log\wlan-dma-fix.log'
$null = New-Item -ItemType Directory -Path (Join-Path $PSScriptRoot 'Log') -Force
function Log([string]$t) { Add-Content -Path $log -Value ('{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $t) -Encoding UTF8 }
try {
  $karte = @(Get-PnpDevice -Class Net -PresentOnly | Where-Object { $_.Service -eq 'mtkwecx' })
  if ($karte.Count -ne 1) { Log ((T '{0} passende Karten gefunden - nichts geaendert' 'Found {0} matching cards - nothing changed') -f $karte.Count); exit 0 }
  $id = $karte[0].InstanceId
  $k = 'HKLM:\SYSTEM\CurrentControlSet\Enum\' + $id + '\Device Parameters\DMA Management'
  $w = (Get-ItemProperty $k -ErrorAction SilentlyContinue).RemappingSupported
  if ($w -eq 0) { exit 0 }
  if (-not (Test-Path $k)) { New-Item -Path $k -Force | Out-Null }
  New-ItemProperty -Path $k -Name RemappingSupported -Value 0 -PropertyType DWord -Force | Out-Null
  Disable-PnpDevice -InstanceId $id -Confirm:$false
  try { Start-Sleep -Seconds 3 } finally { Enable-PnpDevice -InstanceId $id -Confirm:$false }
  Start-Sleep -Seconds 5
  $p = (Get-PnpDeviceProperty -InstanceId $id -KeyName DEVPKEY_Device_DmaRemappingPolicy).Data
  Log ((T 'Geraetewert war {0} -> auf 0 gesetzt, Karte neu gestartet ({1}), Richtlinie {2} (1 = abgemeldet)' 'Device value was {0} -> set to 0, card restarted ({1}), policy {2} (1 = opted out)') -f $(if ($null -eq $w) { T 'nicht vorhanden' 'missing' } else { $w }), (Get-PnpDevice -InstanceId $id).Status, $p)
} catch {
  Log ((T 'FEHLER: ' 'ERROR: ') + $_.Exception.Message)
  exit 1
}
