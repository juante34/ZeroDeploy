<#
.SYNOPSIS
  Instala la base del laboratorio ZeroDeploy en una VM Windows desechable.
.DESCRIPTION
  Ejecutar como administrador SOLO en la VM/PC de laboratorio, nunca en el PC
  principal. Instala con winget: Git, .NET 8 SDK, PowerShell 7, Python, Node.
  ADK + complemento WinPE se instalan aparte desde Microsoft (ver
  Operations/LAB_VM_TE0.md) porque el instalador oficial es la fuente fiable.
  No crea cuentas, no registra el runner y no toca discos USB.
#>
[CmdletBinding()]
param(
  [string]$LabRoot = 'C:\Lab\ZeroDeploy',
  [switch]$SkipWinget
)
$ErrorActionPreference = 'Stop'

function Assert-Admin {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  $p = New-Object Security.Principal.WindowsPrincipal($id)
  if (-not $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Ejecuta este script como administrador dentro de la VM de laboratorio.'
  }
}
Assert-Admin

New-Item -ItemType Directory -Force -Path $LabRoot, 'C:\Lab\logs', 'C:\Lab\runner' | Out-Null

if (-not $SkipWinget) {
  if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    throw 'winget no esta disponible. Actualiza App Installer desde Microsoft Store en la VM y reintenta.'
  }
  $packages = @(
    'Git.Git',
    'Microsoft.DotNet.SDK.8',
    'Microsoft.PowerShell',
    'Python.Python.3.12',
    'OpenJS.NodeJS.LTS'
  )
  foreach ($pkg in $packages) {
    Write-Host "Instalando/actualizando $pkg ..."
    winget install --id $pkg --exact --silent --accept-package-agreements --accept-source-agreements
    if ($LASTEXITCODE -ne 0) { Write-Warning "winget devolvio $LASTEXITCODE para $pkg (puede estar ya instalado)." }
  }
}

Write-Host ''
Write-Host 'Base instalada. Siguientes pasos manuales (ver Operations/LAB_VM_TE0.md):'
Write-Host ' 1. Instalar Windows ADK + complemento WinPE desde Microsoft.'
Write-Host ' 2. Crear usuario local limitado "lab" y trabajar con el a diario.'
Write-Host ' 3. Registrar el runner self-hosted con etiqueta zerodeploy-lab.'
Write-Host ' 4. Hacer snapshot de la VM antes de cualquier prueba USB.'
Write-Host "Carpeta de trabajo: $LabRoot"
