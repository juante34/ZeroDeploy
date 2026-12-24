<#
.SYNOPSIS
    Genera Release\ZeroDeployPack-Datto.zip (sin install.esd) listo para subir a Cloudflare R2 / S3
    y ser consumido por el componente ZeroDeploy-Datto.ps1.
#>
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

$root = Split-Path -Parent $PSScriptRoot
$pack = Join-Path $root "ZeroDeployPack"
$releaseDir = Join-Path $root "Release"
$tmpStage = Join-Path $env:TEMP "ZeroDeploy_DattoZipTmp"
$zipOut = Join-Path $releaseDir "ZeroDeployPack-Datto.zip"

if (-not (Test-Path "$pack\boot\boot.wim")) {
    throw "Falta ZeroDeployPack\boot\boot.wim. Ejecuta Build-WinPE.ps1 primero."
}

New-Item -ItemType Directory -Path $releaseDir -Force | Out-Null
if (Test-Path $tmpStage) { Remove-Item -Recurse -Force $tmpStage }
New-Item -ItemType Directory -Path $tmpStage -Force | Out-Null

# Copiar ZeroDeployPack excluyendo install.esd/wim y binarios de Installers (se suben sueltos en Datto RMM)
& robocopy.exe $pack $tmpStage /E /XF "install.esd" "install.wim" "*.msi" "*.scr" "*.jpg" "*.rcf" "Agent*.exe" /R:1 /W:1 /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "Error preparando carpeta temporal (codigo $LASTEXITCODE)" }

# Incluir Stage-ZeroDeploy.ps1, Get-Win11ESD.ps1 y Show-UserToast.ps1 dentro del zip
Copy-Item -Force "$root\DeployEngine\Stage-ZeroDeploy.ps1" "$tmpStage\Stage-ZeroDeploy.ps1"
Copy-Item -Force "$root\DeployEngine\Get-Win11ESD.ps1" "$tmpStage\Get-Win11ESD.ps1"
Copy-Item -Force "$root\DeployEngine\Show-UserToast.ps1" "$tmpStage\Show-UserToast.ps1"

if (Test-Path $zipOut) { Remove-Item -Force $zipOut }
Compress-Archive -Path "$tmpStage\*" -DestinationPath $zipOut -CompressionLevel Optimal
Remove-Item -Recurse -Force $tmpStage

$sizeMB = [math]::Round((Get-Item $zipOut).Length / 1MB, 1)
Write-Host "Paquete para Datto RMM creado: $zipOut ($sizeMB MB)"
