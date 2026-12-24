<#
.SYNOPSIS
    Importa una imagen .iso, .wim o .esd de Windows hacia ZeroDeployPack\sources\.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$SourceImagePath,

    [Parameter(Mandatory = $true)]
    [string]$PackSourcesDir
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path $SourceImagePath)) {
    throw "No se encuentra el archivo: $SourceImagePath"
}

New-Item -ItemType Directory -Path $PackSourcesDir -Force | Out-Null

# Limpiar imagen previa para evitar mezclar install.wim e install.esd
Remove-Item -Path (Join-Path $PackSourcesDir "install.wim") -Force -ErrorAction SilentlyContinue
Remove-Item -Path (Join-Path $PackSourcesDir "install.esd") -Force -ErrorAction SilentlyContinue

$ext = [System.IO.Path]::GetExtension($SourceImagePath).ToLowerInvariant()

if ($ext -eq ".iso") {
    Write-Host "[1/2] Montando ISO: $SourceImagePath..."
    $mount = Mount-DiskImage -ImagePath $SourceImagePath -PassThru
    try {
        $vol = $mount | Get-Volume
        $isoDrive = "$($vol.DriveLetter):"
        $wimSrc = Join-Path $isoDrive "sources\install.wim"
        if (-not (Test-Path $wimSrc)) {
            $wimSrc = Join-Path $isoDrive "sources\install.esd"
        }
        if (-not (Test-Path $wimSrc)) {
            throw "La ISO no contiene sources\install.wim ni sources\install.esd."
        }
        $dstName = [System.IO.Path]::GetFileName($wimSrc)
        $dstPath = Join-Path $PackSourcesDir $dstName
        Write-Host "[2/2] Copiando $dstName a $dstPath..."
        Copy-Item -Path $wimSrc -Destination $dstPath -Force
    } finally {
        Dismount-DiskImage -ImagePath $SourceImagePath | Out-Null
    }
} elseif ($ext -eq ".wim" -or $ext -eq ".esd") {
    $dstName = "install$ext"
    $dstPath = Join-Path $PackSourcesDir $dstName
    Write-Host "Copiando $SourceImagePath -> $dstPath..."
    Copy-Item -Path $SourceImagePath -Destination $dstPath -Force
} else {
    throw "Formato no soportado ($ext). Selecciona .iso, .wim o .esd."
}

Write-Host "Imagen importada correctamente en $PackSourcesDir"
