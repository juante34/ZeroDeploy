<#
.SYNOPSIS
  WinPE dry-run: valida que existen las entradas para construir boot.wim.
  No construye la imagen, no formatea, no toca el pendrive.
#>
[CmdletBinding()]
param([string]$LogDir = 'artifacts/lab-logs')
$ErrorActionPreference = 'Continue'
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$log = Join-Path $LogDir 'winpe-dry-run.log'
$lines = New-Object System.Collections.Generic.List[string]
function Say($m) { Write-Host $m; $lines.Add($m) }

$repo = (Get-Location).Path
$checks = @(
  'DeployEngine\Build-WinPE.ps1',
  'DeployEngine\Create-ZeroDeployUSB.ps1',
  'DeployEngine\Get-Win11ESD.ps1',
  'DeployEngine\WinPE\Apply-ZeroDeployImage.ps1',
  'DeployEngine\WinPE\ZeroDeploy-WinPE.hta'
)
$ok = $true
foreach ($rel in $checks) {
  $exists = Test-Path (Join-Path $repo $rel)
  Say "$rel : $exists"
  if (-not $exists) { $ok = $false }
}
Say 'Dry-run: no se ha construido boot.wim ni tocado ningun disco.'
$lines | Set-Content -Path $log -Encoding UTF8
if (-not $ok) { exit 2 }
exit 0
