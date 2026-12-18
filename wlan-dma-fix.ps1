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
$ErrorActionPreference = 'Stop'
$log = Join-Path $PSScriptRoot 'Log\wlan-dma-fix.log'
function Log([string]$t) { Add-Content -Path $log -Value ('{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $t) -Encoding UTF8 }
try {
  $karte = @(Get-PnpDevice -Class Net -PresentOnly | Where-Object { $_.Service -eq 'mtkwecx' })
  if ($karte.Count -ne 1) { Log ('{0} passende Karten gefunden - nichts geaendert' -f $karte.Count); exit 0 }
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
  Log ('Geraetewert war {0} -> auf 0 gesetzt, Karte neu gestartet ({1}), Richtlinie {2} (1 = abgemeldet)' -f $(if ($null -eq $w) { 'nicht vorhanden' } else { $w }), (Get-PnpDevice -InstanceId $id).Status, $p)
} catch {
  Log ('FEHLER: ' + $_.Exception.Message)
  exit 1
}
