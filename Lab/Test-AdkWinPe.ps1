<#
.SYNOPSIS
  Detecta Windows ADK + complemento WinPE por registro y rutas conocidas.
  Solo lectura: no instala, no desinstala, no toca el pendrive.
  Acepta instalaciones fuera de la ruta por defecto (leccion v5.2.4).
#>
[CmdletBinding()]
param([string]$LogDir = 'artifacts/lab-logs')
$ErrorActionPreference = 'Continue'
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$log = Join-Path $LogDir 'adk-winpe.log'
$lines = New-Object System.Collections.Generic.List[string]
function Say($m) { Write-Host $m; $lines.Add($m) }

$roots = New-Object System.Collections.Generic.List[string]
foreach ($view in 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows Kits\Installed Roots',
                  'HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots') {
  try {
    $v = (Get-ItemProperty -Path $view -Name KitsRoot10 -ErrorAction Stop).KitsRoot10
    if ($v) { $roots.Add($v) }
  } catch {}
}
foreach ($envName in 'ZERODEPLOY_ADK_ROOT','WinPERoot','DandIRoot','WindowsKitsRoot','KitsRoot10') {
  $v = [Environment]::GetEnvironmentVariable($envName)
  if ($v) { $roots.Add($v) }
}
$roots.Add("${env:ProgramFiles(x86)}\Windows Kits\10\Assessment and Deployment Kit")
$roots.Add("$env:ProgramFiles\Windows Kits\10\Assessment and Deployment Kit")
$roots = $roots | Where-Object { $_ } | Select-Object -Unique

$found = $false
foreach ($root in $roots) {
  Say "Raiz evaluada: $root"
  if (-not (Test-Path $root)) { Say '  no existe'; continue }
  $winpe = Join-Path $root 'Windows Preinstallation Environment'
  $copype = Join-Path $winpe 'copype.cmd'
  $wim = Get-ChildItem -Path (Join-Path $winpe 'amd64\en-us') -Filter 'winpe.wim' -ErrorAction SilentlyContinue
  if (-not $wim) {
    $wim = Get-ChildItem -Path (Join-Path $winpe 'amd64') -Recurse -Filter 'winpe.wim' -ErrorAction SilentlyContinue | Select-Object -First 1
  }
  $media = Join-Path $winpe 'amd64\Media'
  $bootx64 = Join-Path $media 'EFI\Boot\bootx64.efi'
  $bootsdi = Join-Path $media 'Boot\boot.sdi'
  Say "  copype.cmd : $(Test-Path $copype)"
  Say "  winpe.wim  : $([bool]$wim) $($wim.FullName)"
  Say "  bootx64.efi: $(Test-Path $bootx64)"
  Say "  boot.sdi   : $(Test-Path $bootsdi)"
  # bootmgfw.efi y BCD plantilla NO son requisito (ADK 26100).
  if ((Test-Path $copype) -and $wim -and (Test-Path $bootx64) -and (Test-Path $bootsdi)) {
    Say "ADK/WinPE COMPLETO en: $root"
    $found = $true
  }
}
$dism = Get-Command dism.exe -ErrorAction SilentlyContinue
Say "DISM: $($dism.Source)"
$lines | Set-Content -Path $log -Encoding UTF8
if (-not $found) {
  Write-Warning 'ADK/WinPE no detectado completo. Instala/repara solo el componente que falte desde Microsoft; no desinstales nada.'
  exit 2
}
exit 0
