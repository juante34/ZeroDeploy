<#
.SYNOPSIS
    Descarga el archivo oficial ESD de Windows 11 desde los servidores de Microsoft.
    Metadatos: snapshots products.xml indexados por el proyecto OSD/OSDeploy
    (github.com/OSDeploy/OSD), usados solo como indice de URLs/hashes; no se
    copia codigo ni marca de OSDCloud. La ESD se descarga siempre de dominios
    Microsoft delivery y se verifica contra el SHA1 del catalogo. Sin ese
    indice no hay 25H2/26H2: no se degrada en silencio a 24H2.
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


# --- Descarga segura Microsoft ---
# El catalogo MCT publica FilePath a menudo como http://dl.delivery.mp.microsoft.com/...
# Ese host es Microsoft, pero nunca descargamos en claro: se sube a HTTPS
# solo si el host esta en la allowlist oficial. Cada redireccion se valida.
$script:MicrosoftDownloadDomains = @(
    "microsoft.com",        # dl.delivery.mp, delivery.mp, download, go, learn...
    "windowsupdate.com",    # CDN historico de Windows Update/MCT
    "aka.ms"                # acortador oficial Microsoft
)
function Test-MicrosoftDownloadHost {
    param([string]$HostName)
    $h = $HostName.Trim().TrimEnd('.').ToLowerInvariant()
    foreach ($domain in $script:MicrosoftDownloadDomains) {
        if ($h -eq $domain -or $h.EndsWith("." + $domain)) { return $true }
    }
    return $false
}
function ConvertTo-SafeMicrosoftUri {
    param([string]$Url, [string]$What = "descarga")
    try { $uri = [Uri]$Url } catch { throw "URL de $What no valida en el catalogo." }
    if ($uri.UserInfo -or -not (Test-MicrosoftDownloadHost $uri.Host)) {
        throw "El catalogo apunta fuera de Microsoft ($($uri.Host)); descarga cancelada por seguridad."
    }
    if ($uri.Scheme -eq "http") {
        $builder = New-Object System.UriBuilder($uri)
        $builder.Scheme = "https"
        if ($builder.Port -eq 80) { $builder.Port = -1 }
        $uri = $builder.Uri
        Write-Host "URL del catalogo subida a HTTPS: $($uri.Host)"
    } elseif ($uri.Scheme -ne "https") {
        throw "Esquema no permitido para $What ($($uri.Scheme)); solo HTTPS de Microsoft."
    }
    if (-not $uri.IsDefaultPort) {
        throw "Puerto no estandar en URL de $What ($($uri.Port)); descarga cancelada por seguridad."
    }
    return $uri
}
function Invoke-SafeMicrosoftDownload {
    param([string]$Url, [string]$Destination, [switch]$Resume)
    $uri = ConvertTo-SafeMicrosoftUri $Url "Microsoft"
    $dir = Split-Path -Parent $Destination
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    for ($redirect = 0; $redirect -le 5; $redirect++) {
        $request = [System.Net.HttpWebRequest]::Create($uri)
        $request.AllowAutoRedirect = $false
        $request.UserAgent = "ZeroDeploy-ESD/5.2.5"
        $request.Timeout = 120000
        $request.ReadWriteTimeout = 120000
        $existing = 0L
        if ($Resume -and (Test-Path $Destination)) {
            $existing = (Get-Item $Destination).Length
            if ($existing -gt 0) { $request.AddRange($existing) }
        }
        $response = $null
        try {
            try { $response = $request.GetResponse() }
            catch [System.Net.WebException] {
                if ($_.Exception.Response) { $response = $_.Exception.Response } else { throw }
            }
            $status = [int]$response.StatusCode
            if ($status -in 301,302,303,307,308) {
                $location = $response.Headers["Location"]
                if (-not $location) { throw "Redireccion Microsoft sin destino." }
                $next = New-Object System.Uri($uri, $location)
                $uri = ConvertTo-SafeMicrosoftUri $next.AbsoluteUri "redireccion Microsoft"
                continue
            }
            if ($status -eq 416 -and $existing -gt 0) {
                Write-Host "Descarga ya completa en disco; se verifica el hash."
                return
            }
            if ($status -ne 200 -and $status -ne 206) {
                throw "Microsoft devolvio HTTP $status descargando $($uri.Host)."
            }
            $append = ($status -eq 206 -and $existing -gt 0)
            $mode = if ($append) { [System.IO.FileMode]::Append } else { [System.IO.FileMode]::Create }
            $source = $response.GetResponseStream()
            $target = New-Object System.IO.FileStream($Destination, $mode, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
            try {
                $buffer = New-Object byte[] 1048576
                $done = if ($append) { $existing } else { 0L }
                $lastLog = -1L
                while (($read = $source.Read($buffer, 0, $buffer.Length)) -gt 0) {
                    $target.Write($buffer, 0, $read)
                    $done += $read
                    $mb = [math]::Floor($done / 1MB)
                    if ($mb -ne $lastLog -and $mb % 100 -eq 0) {
                        $lastLog = $mb
                        Write-Host "  Descargados $mb MB..."
                    }
                }
            } finally { $target.Dispose(); $source.Dispose() }
            return
        } finally { if ($response) { $response.Dispose() } }
    }
    throw "Demasiadas redirecciones descargando desde Microsoft."
}

function Invoke-SafeCatalogDownload {
    param([string]$Url, [string]$Destination)
    # Snapshot products.xml: solo raw.githubusercontent.com/OSDeploy/OSD por
    # HTTPS; la ESD final se valida aparte contra Microsoft + SHA1.
    $uri = [Uri]$Url
    if ($uri.Scheme -ne "https" -or $uri.Host -ne "raw.githubusercontent.com" -or
        $uri.AbsolutePath -notmatch '^/OSDeploy/OSD/') {
        throw "Catalogo snapshot no permitido: $($uri.Host)$($uri.AbsolutePath)"
    }
    $request = [System.Net.HttpWebRequest]::Create($uri)
    $request.AllowAutoRedirect = $false
    $request.UserAgent = "ZeroDeploy-ESD/5.2.5"
    $response = $request.GetResponse()
    try {
        if ([int]$response.StatusCode -ne 200) { throw "HTTP $([int]$response.StatusCode) en catalogo snapshot." }
        $source = $response.GetResponseStream()
        $target = [System.IO.File]::Create($Destination)
        try { $source.CopyTo($target) } finally { $target.Dispose(); $source.Dispose() }
    } finally { $response.Dispose() }
}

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

$catalogUrl = $osdXmlMap[$Release]

Write-Host "[1/3] Descargando indice de catalogo Windows 11 $Release (snapshot OSD/OSDeploy)..."
try {
    Invoke-SafeCatalogDownload $catalogUrl $xmlPath
} catch {
    throw "No se pudo descargar el indice de catalogo $Release ($($_.Exception.Message)). No se degrada a otra version: comprueba la conexion y vuelve a pulsar Crear USB; el pendrive no se ha tocado."
}

if (-not (Test-Path $xmlPath) -or (Get-Item $xmlPath).Length -eq 0) {
    throw "Indice de catalogo $Release vacio. No se degrada a otra version; reintenta Crear USB."
}
Write-Host "[2/3] Analizando catalogo de Windows 11 $Release..."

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
$esdUri = ConvertTo-SafeMicrosoftUri $esdUrl "ESD"
$esdUrl = $esdUri.AbsoluteUri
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
# Reanudable: si una ejecucion anterior dejo .part, se continua con Range.
# El SHA1 del catalogo decide al final; un .part corrupto se descarta ahi.
Invoke-SafeMicrosoftDownload $esdUrl $partPath -Resume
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
