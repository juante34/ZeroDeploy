<#
.SYNOPSIS
    Descarga el archivo oficial ESD de Windows 11 desde los servidores de Microsoft
    (usando el catalogo de OSDCloud para 26H2/25H2 y fallback al catalogo MCT oficial).
.EXAMPLE
    .\Get-Win11ESD.ps1 -OutputPath "C:\ZeroDeployPack\sources\install.esd" -Language "es-es"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$OutputPath,

    [string]$Language = "es-es",

    [string]$Architecture = "x64",

    [ValidateSet("26H2", "25H2", "24H2")]
    [string]$Release = "26H2"
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$tempDir = Join-Path $env:TEMP "ZeroDeploy_ESD"
New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
$xmlPath = Join-Path $tempDir "products.xml"
Remove-Item -Path $xmlPath -Force -ErrorAction SilentlyContinue

# Snapshots oficiales de Microsoft products.xml indexados por OSDeploy/OSD (apuntan a dl.delivery.mp.microsoft.com)
$osdXmlMap = @{
    "26H2" = "https://raw.githubusercontent.com/OSDeploy/OSD/master/core/operatingsystems/26300.9711.261011-1601.xml"
    "25H2" = "https://raw.githubusercontent.com/OSDeploy/OSD/master/core/operatingsystems/26200.9457.260913-0221.xml"
    "24H2" = "https://raw.githubusercontent.com/OSDeploy/OSD/master/core/operatingsystems/26100.4349.250607-1500.xml"
}

$wc = New-Object System.Net.WebClient
$catalogUrl = $osdXmlMap[$Release]

Write-Host "[1/3] Descargando catalogo oficial de Windows 11 $Release..."
try {
    $wc.DownloadFile($catalogUrl, $xmlPath)
} catch {
    Write-Host "Aviso: No se pudo descargar catalogo $Release ($($_.Exception.Message)). Usando catalogo MCT de respaldo..."
}

if (-not (Test-Path $xmlPath) -or (Get-Item $xmlPath).Length -eq 0) {
    $cabUrl  = "https://go.microsoft.com/fwlink/?LinkId=2156292"
    $cabPath = Join-Path $tempDir "products.cab"
    $wc.DownloadFile($cabUrl, $cabPath)
    Write-Host "[2/3] Extrayendo products.xml..."
    & expand.exe $cabPath $xmlPath | Out-Null
} else {
    Write-Host "[2/3] Analizando catalogo de Windows 11 $Release..."
}

if (-not (Test-Path $xmlPath)) {
    throw "No se pudo obtener products.xml"
}

$xmlSettings = New-Object System.Xml.XmlReaderSettings
$xmlSettings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
$xmlSettings.XmlResolver = $null
$xmlReader = [System.Xml.XmlReader]::Create($xmlPath, $xmlSettings)
try {
    $xml = New-Object System.Xml.XmlDocument
    $xml.XmlResolver = $null
    $xml.Load($xmlReader)
} finally { $xmlReader.Dispose() }
$files = $xml.MCT.Catalogs.Catalog.PublishedMedia.Files.File

# Busca el ESD de Windows 11 Client (Consumer incluye Pro)
$match = $files | Where-Object {
    $_.LanguageCode -eq $Language -and
    $_.Architecture -eq $Architecture -and
    $_.FileName -like "*.esd" -and
    $_.Edition -match "Professional|Client"
} | Select-Object -First 1

if (-not $match) {
    $match = $files | Where-Object {
        $_.LanguageCode -eq $Language -and
        $_.Architecture -eq $Architecture -and
        $_.FileName -like "*.esd"
    } | Select-Object -First 1
}

if (-not $match) {
    throw "No se encontro ningun ESD de Windows 11 $Release para idioma '$Language' y arquitectura '$Architecture'."
}

$esdUrl = [string]$match.FilePath
# El catalogo puede venir de un snapshot de terceros: la descarga final
# solo se acepta desde Microsoft por HTTPS.
try { $esdUri = [Uri]$esdUrl } catch { throw "URL del ESD no valida en el catalogo." }
if ($esdUri.Scheme -ne "https" -or
    -not ($esdUri.Host -eq "microsoft.com" -or $esdUri.Host.EndsWith(".microsoft.com"))) {
    throw "El catalogo apunta fuera de Microsoft ($($esdUri.Host)); descarga cancelada por seguridad."
}
Write-Host "[3/3] Descargando $($match.FileName) desde Microsoft CDN..."
Write-Host "      URL: $esdUrl"

$outDir = Split-Path -Parent $OutputPath
if ($outDir -and -not (Test-Path $outDir)) {
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}

# Descarga atomica a .part + verificacion de hash del catalogo (SHA1 en
# products.xml) o, si no lo publica, de que DISM puede leer la imagen.
# Una descarga parcial nunca sobrescribe un ESD bueno.
$partPath = "$OutputPath.part"
if (Test-Path $partPath) { Remove-Item $partPath -Force }
$wc.DownloadFile($esdUrl, $partPath)
if ((Get-Item $partPath).Length -lt 1GB) {
    Remove-Item $partPath -Force -ErrorAction SilentlyContinue
    throw "El ESD descargado es demasiado pequeno; se descarta."
}
$catalogHash = ([string]$match.Sha1).Trim()
if ($catalogHash -match '^[0-9A-Fa-f]{40}$') {
    $actualHash = (Get-FileHash -Path $partPath -Algorithm SHA1).Hash
    if ($actualHash -ine $catalogHash) {
        Remove-Item $partPath -Force -ErrorAction SilentlyContinue
        throw "El SHA1 del ESD no coincide con el catalogo de Microsoft; descarga descartada."
    }
    Write-Host "SHA1 verificado contra el catalogo."
} else {
    try {
        $null = Get-WindowsImage -ImagePath $partPath -ErrorAction Stop
        Write-Host "Catalogo sin SHA1; imagen verificada con Get-WindowsImage."
    } catch {
        Remove-Item $partPath -Force -ErrorAction SilentlyContinue
        throw "El ESD descargado no se puede leer como imagen Windows; se descarta."
    }
}
Move-Item -Path $partPath -Destination $OutputPath -Force

Write-Host "Descarga completada: $OutputPath"
Write-Host "NOTA: Recuerda verificar el indice de Windows 11 Pro con: dism /Get-WimInfo /WimFile:`"$OutputPath`""
