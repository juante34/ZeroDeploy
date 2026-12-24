<#
.SYNOPSIS
  Crea el USB de laboratorio delegando en el motor existente.
.DESCRIPTION
  Revalida la serie justo antes de llamar a DeployEngine/Create-ZeroDeployUSB.ps1.
  Este envoltorio no formatea por su cuenta: si el motor no acepta serie
  esperada, aborta en vez de improvisar un borrado.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$ExpectedSerial,
  [string]$LogDir = 'artifacts/lab-logs'
)
$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot 'Assert-LabUsbTarget.ps1') -ExpectedSerial $ExpectedSerial -Confirm 'BORRAR-USB-LAB' -LogDir $LogDir
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$engine = Join-Path (Get-Location).Path 'DeployEngine\Create-ZeroDeployUSB.ps1'
if (-not (Test-Path $engine)) { throw "No existe $engine" }
$help = Get-Help $engine -Parameter * -ErrorAction SilentlyContinue
$paramNames = @($help.Name)
Write-Host "Parametros del motor: $($paramNames -join ', ')"
# Solo se invoca si el motor soporta fijar el objetivo por serie; si no,
# se aborta para no borrar el disco equivocado. Ajustar tras revisar el motor.
$serialParam = $paramNames | Where-Object { $_ -match 'Serial' } | Select-Object -First 1
if (-not $serialParam) {
  throw 'Create-ZeroDeployUSB.ps1 no expone parametro de serie esperada; abortado sin tocar el pendrive. Hay que anadirlo antes de usar este job.'
}
$params = @{ $serialParam = $ExpectedSerial }
& $engine @params
exit $LASTEXITCODE
