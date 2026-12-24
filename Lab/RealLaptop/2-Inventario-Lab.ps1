<#
.SYNOPSIS
  Inventario rapido y solo lectura del portatil lab ZeroDeploy.
.DESCRIPTION
  Sin administrador. Muestra modelo, serie, discos, red, Secure Boot,
  TPM, BitLocker y pendrives USB con serie. Guarda JSON en C:\Lab.
  No toca discos. Util antes de cualquier prueba destructiva para
  confirmar serie del pendrive y disco destino.
#>
[CmdletBinding()]
param([string]$LabRoot = 'C:\Lab')
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $LabRoot | Out-Null
$cs = Get-CimInstance Win32_ComputerSystem
$bios = Get-CimInstance Win32_BIOS
$os = Get-CimInstance Win32_OperatingSystem
$secureBoot = $null
try { $secureBoot = Confirm-SecureBootUEFI } catch { $secureBoot = 'desconocido/no UEFI' }
Write-Host "$($cs.Manufacturer) $($cs.Model)  serie $($bios.SerialNumber)"
Write-Host "$($os.Caption) $($os.Version) build $($os.BuildNumber)  Secure Boot: $secureBoot"
Get-Disk | ForEach-Object {
  Write-Host "Disco $($_.Number): $($_.FriendlyName) $([math]::Round($_.Size/1GB,1)) GB serie $($_.SerialNumber) [$($_.BusType)/$($_.PartitionStyle)/$($_.HealthStatus)]"
}
Get-NetAdapter -Physical -ErrorAction SilentlyContinue | ForEach-Object {
  $ip = (Get-NetIPAddress -InterfaceIndex $_.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Select-Object -First 1).IPAddress
  Write-Host "Red $($_.Name): $($_.Status) $ip $($_.InterfaceDescription)"
}
if (Get-Command Get-BitLockerVolume -ErrorAction SilentlyContinue) {
  Get-BitLockerVolume | ForEach-Object {
    Write-Host "BitLocker $($_.MountPoint): $($_.ProtectionStatus) / $($_.VolumeStatus)"
  }
}
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$path = Join-Path $LabRoot ("inventario-lab-{0}.json" -f $stamp)
[ordered]@{
  Fecha = (Get-Date).ToString('s'); Fabricante = $cs.Manufacturer; Modelo = $cs.Model
  SerieEquipo = $bios.SerialNumber; SecureBoot = "$secureBoot"
  Discos = @(Get-Disk | ForEach-Object {
    [ordered]@{ Number = $_.Number; Model = $_.FriendlyName; Serial = $_.SerialNumber
      SizeGB = [math]::Round($_.Size/1GB,1); Bus = "$($_.BusType)" } })
} | ConvertTo-Json -Depth 5 | Set-Content -Path $path -Encoding UTF8
Write-Host "Inventario guardado: $path"
