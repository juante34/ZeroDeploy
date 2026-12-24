<#
.SYNOPSIS
  Puerta destructiva: exige confirmacion exacta y un unico disco USB cuya
  serie coincida. Si algo no cuadra, sale sin tocar nada.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$ExpectedSerial,
  [Parameter(Mandatory)][string]$Confirm,
  [string]$LogDir = 'artifacts/lab-logs'
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$log = Join-Path $LogDir 'usb-target.log'
function Say($m) { Write-Host $m; Add-Content -Path $log -Value $m -Encoding UTF8 }
Set-Content -Path $log -Value "USB target check $(Get-Date -Format o)" -Encoding UTF8

if ($Confirm -ne 'BORRAR-USB-LAB') { Say 'Confirmacion incorrecta. Abortado sin tocar nada.'; exit 2 }
if (-not $ExpectedSerial.Trim()) { Say 'Serie vacia. Abortado sin tocar nada.'; exit 2 }

$matches = @(Get-Disk | Where-Object {
  $_.BusType -eq 'USB' -and $_.SerialNumber -and
  $_.SerialNumber.Trim() -eq $ExpectedSerial.Trim()
})
Say "Discos USB con esa serie: $($matches.Count)"
foreach ($d in $matches) {
  Say "Disco $($d.Number) $($d.FriendlyName) serie=$($d.SerialNumber) tamano=$($d.Size)"
}
if ($matches.Count -ne 1) { Say 'Debe haber exactamente un pendrive con esa serie. Abortado.'; exit 2 }
$disk = $matches[0]
if ($disk.IsBoot -or $disk.IsSystem) { Say 'El objetivo es disco de arranque/sistema. Abortado.'; exit 2 }
if ($disk.Size -lt 8GB) { Say 'Pendrive menor de 8 GB. Abortado.'; exit 2 }
Say 'Objetivo USB validado. Aun no se ha borrado nada.'
exit 0
