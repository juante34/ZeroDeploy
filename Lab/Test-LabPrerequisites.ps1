<#
.SYNOPSIS
  Inventario no destructivo del laboratorio: SO, herramientas, discos USB.
  Solo lee. Escribe un log en -LogDir para subirlo como artefacto.
#>
[CmdletBinding()]
param([string]$LogDir = 'artifacts/lab-logs')
$ErrorActionPreference = 'Continue'
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$log = Join-Path $LogDir 'prerequisites.log'
Start-Transcript -Path $log -Force | Out-Null
try {
  Write-Host "Fecha: $(Get-Date -Format o)"
  Write-Host "Equipo: $env:COMPUTERNAME  Usuario: $env:USERNAME"
  Get-CimInstance Win32_OperatingSystem | Select-Object Caption, Version, BuildNumber, OSArchitecture | Format-List
  foreach ($cmd in 'git','dotnet','pwsh','python','node','curl.exe') {
    $c = Get-Command $cmd -ErrorAction SilentlyContinue
    if ($c) { Write-Host "$cmd -> $($c.Source)"; & $cmd --version 2>&1 | Select-Object -First 1 }
    else { Write-Warning "$cmd NO encontrado en PATH" }
  }
  Write-Host 'Discos (solo lectura; anota la serie del pendrive de laboratorio):'
  Get-Disk | Select-Object Number, FriendlyName, SerialNumber, BusType, Size, PartitionStyle | Format-Table -AutoSize
} finally { Stop-Transcript | Out-Null }
