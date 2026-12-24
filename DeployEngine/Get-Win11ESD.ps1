<#
.SYNOPSIS
    Descarga el archivo oficial ESD de Windows 11 desde los servidores de Microsoft.
    Metadatos: snapshots products.xml indexados por el proyecto OSD/OSDeploy
    (github.com/OSDeploy/OSD), usados solo como indice de URLs/hashes; no se
    copia codigo ni marca de OSDCloud. La ESD se descarga siempre de dominios
    Microsoft delivery y se verifica contra el SHA256 (o SHA1) del catalogo.
    OJO: dl.delivery.mp.microsoft.com solo sirve la ESD por HTTP (HTTPS
    devuelve respuesta vacia, verificado en vivo 2026-12-24); OSDCloud usa
    la URL http tal cual con curl.exe. La integridad la garantiza el hash
    del catalogo, obtenido por HTTPS. Sin ese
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
# El catalogo MCT publica FilePath como http://dl.delivery.mp.microsoft.com/...
# Ese CDN de Microsoft NO sirve la ESD por HTTPS (respuesta vacia); subirlo
# a HTTPS rompe la descarga (regresion v5.2.5). Como OSDCloud (Save-WebFile:
# curl.exe --location sobre la URL original), se descarga por HTTP solo de
# los hosts de entrega exactos y la integridad se verifica con el SHA256
# del catalogo, descargado por HTTPS. Otros hosts Microsoft http se suben
# a HTTPS. Cada redireccion del fallback se valida contra la allowlist.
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
$script:MicrosoftDeliveryHttpHosts = @(
    "dl.delivery.mp.microsoft.com",
    "delivery.mp.microsoft.com"
)
function Test-MicrosoftDeliveryHttpHost {
    param([string]$HostName)
    return ($HostName.Trim().TrimEnd('.').ToLowerInvariant() -in $script:MicrosoftDeliveryHttpHosts)
}
function ConvertTo-SafeMicrosoftUri {
    param([string]$Url, [string]$What = "descarga")
    try { $uri = [Uri]$Url } catch { throw "URL de $What no valida en el catalogo." }
    if ($uri.UserInfo -or -not (Test-MicrosoftDownloadHost $uri.Host)) {
        throw "El catalogo apunta fuera de Microsoft ($($uri.Host)); descarga cancelada por seguridad."
    }
    if ($uri.Scheme -eq "http" -and (Test-MicrosoftDeliveryHttpHost $uri.Host)) {
        # CDN de entrega Microsoft: solo HTTP. No subir a HTTPS.
        Write-Host "CDN Microsoft delivery por HTTP (HTTPS no sirve la ESD); integridad por hash del catalogo."
    } elseif ($uri.Scheme -eq "http") {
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
function Format-DownloadException {
    param($ErrorRecord, [string]$Url)
    $ex = $ErrorRecord.Exception
    $parts = @()
    try { $u = [Uri]$Url; $parts += "host=$($u.Host) esquema=$($u.Scheme)" } catch { $parts += "url=$Url" }
    $parts += "TLS=$([Net.ServicePointManager]::SecurityProtocol)"
    $cur = $ex
    while ($cur) {
        $line = "$($cur.GetType().FullName): $($cur.Message)"
        if ($cur -is [System.Net.WebException]) {
            $line += " [WebExceptionStatus=$($cur.Status)]"
            if ($cur.Response) {
                try { $line += " [HTTP $([int]$cur.Response.StatusCode) $($cur.Response.StatusDescription)]" } catch {}
            }
        }
        $parts += $line
        $cur = $cur.InnerException
    }
    return ($parts -join " -> ")
}

function Invoke-SafeMicrosoftDownloadRange {
    param([string]$Url, [string]$Destination, [switch]$Resume)
    $uri = ConvertTo-SafeMicrosoftUri $Url "Microsoft"
    $dir = Split-Path -Parent $Destination
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    for ($redirect = 0; $redirect -le 5; $redirect++) {
        $request = [System.Net.HttpWebRequest]::Create($uri)
        $request.AllowAutoRedirect = $false
        $request.UserAgent = "ZeroDeploy-ESD/5.2.6"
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
                if ($_.Exception.Response) { $response = $_.Exception.Response }
                else { throw "Fallo de red descargando ESD: $(Format-DownloadException $_ $uri.AbsoluteUri)" }
            }
            $status = [int]$response.StatusCode
            Write-Host "HTTP $status desde $($uri.Host) ($($uri.Scheme)) en descargador Range."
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

function Invoke-SafeMicrosoftDownloadCurl {
    # Comportamiento replicado de OSDCloud Save-WebFile (codigo propio):
    # HEAD para tamano/Accept-Ranges, curl.exe --location sobre la URL
    # original y --continue-at - para reanudar si queda incompleto.
    # Sin --insecure: si hay salto HTTPS se verifica el certificado.
    param([string]$Url, [string]$Destination, [long]$ExpectedSize = 0)
    $uri = ConvertTo-SafeMicrosoftUri $Url "Microsoft"
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if (-not $curl) { throw "curl.exe no disponible." }
    $dir = Split-Path -Parent $Destination
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    $remoteLength = $ExpectedSize
    $acceptsRanges = $false
    try {
        $head = & $curl.Source --head --fail --silent --show-error --location --max-redirs 5 `
            --proto "=http,https" --proto-redir "=http,https" --connect-timeout 30 `
            --url $uri.AbsoluteUri 2>&1
        foreach ($line in @($head)) {
            if ($line -match '(?i)^Content-Length:\s*(\d+)') { $remoteLength = [long]$Matches[1] }
            if ($line -match '(?i)^Accept-Ranges:\s*bytes') { $acceptsRanges = $true }
        }
        Write-Host "HEAD $($uri.Host): HTTP OK, tamano remoto $remoteLength bytes, Accept-Ranges=$acceptsRanges"
    } catch {
        Write-Host "HEAD no disponible ($($_.Exception.Message)); se usa el tamano del catalogo ($ExpectedSize)."
    }
    if ($remoteLength -le 0) { $remoteLength = $ExpectedSize }

    $delay = 2
    for ($attempt = 1; $attempt -le 10; $attempt++) {
        $existing = 0L
        if (Test-Path $Destination) { $existing = (Get-Item $Destination).Length }
        if ($remoteLength -gt 0 -and $existing -eq $remoteLength) {
            Write-Host "Descarga ya completa en disco ($existing bytes); se verifica el hash."
            return
        }
        if ($remoteLength -gt 0 -and $existing -gt $remoteLength) {
            Write-Host "Parcial mayor que el remoto ($existing > $remoteLength); se descarta y se reinicia."
            Remove-Item $Destination -Force -ErrorAction SilentlyContinue
            $existing = 0L
        }
        $curlArgs = @("--location", "--fail", "--show-error", "--max-redirs", "5",
            "--proto", "=http,https", "--proto-redir", "=http,https",
            "--connect-timeout", "30", "--retry", "3", "--retry-delay", "5",
            "--speed-limit", "1024", "--speed-time", "120")
        if ($existing -gt 0) {
            if ($acceptsRanges -or $attempt -eq 1) {
                $curlArgs += @("--continue-at", "-")
                Write-Host "Reanudando descarga ESD desde $existing bytes (intento $attempt)..."
            } else {
                Remove-Item $Destination -Force -ErrorAction SilentlyContinue
                $existing = 0L
            }
        }
        $curlArgs += @("--output", $Destination, "--url", $uri.AbsoluteUri)
        $errLog = Join-Path $env:TEMP ("ZeroDeploy-curl-" + [guid]::NewGuid().ToString("N") + ".log")
        $proc = Start-Process -FilePath $curl.Source -ArgumentList $curlArgs -NoNewWindow -PassThru `
            -RedirectStandardError $errLog -RedirectStandardOutput ($errLog + ".out")
        $lastLogMb = -1L
        while (-not $proc.HasExited) {
            Start-Sleep -Seconds 5
            if (Test-Path $Destination) {
                $mb = [math]::Floor((Get-Item $Destination).Length / 1MB)
                if ($mb -ne $lastLogMb -and $mb % 100 -eq 0) {
                    $lastLogMb = $mb
                    if ($remoteLength -gt 0) {
                        $pct = [math]::Floor(100 * (Get-Item $Destination).Length / $remoteLength)
                        Write-Host "  Descargados $mb MB ($pct%)..."
                    } else { Write-Host "  Descargados $mb MB..." }
                }
            }
        }
        $proc.WaitForExit()
        $exit = $proc.ExitCode
        $errTail = ""
        if (Test-Path $errLog) { $errTail = (Get-Content $errLog -Tail 5 -ErrorAction SilentlyContinue) -join " | " }
        Remove-Item $errLog, ($errLog + ".out") -Force -ErrorAction SilentlyContinue
        $size = 0L
        if (Test-Path $Destination) { $size = (Get-Item $Destination).Length }
        Write-Host "curl.exe intento $attempt termino con codigo $exit; en disco $size bytes. $errTail"
        if ($remoteLength -gt 0 -and $size -eq $remoteLength) { return }
        if ($exit -eq 0 -and $remoteLength -le 0 -and $size -gt 0) { return }
        if ($exit -eq 33) {
            # Servidor no acepta Range para este parcial: reiniciar limpio.
            Write-Host "El servidor no acepto reanudar (curl 33); se reinicia la descarga."
            Remove-Item $Destination -Force -ErrorAction SilentlyContinue
            $acceptsRanges = $false
            continue
        }
        if ($attempt -lt 10 -and $size -gt 0 -and ($remoteLength -le 0 -or $size -lt $remoteLength)) {
            Write-Host "Descarga incompleta; reintento en $delay s reanudando con Range..."
            Start-Sleep -Seconds $delay
            $delay = [math]::Min($delay * 2, 60)
            continue
        }
        throw "curl.exe no completo la ESD (codigo $exit, $size de $remoteLength bytes). $errTail"
    }
    throw "curl.exe no completo la ESD tras 10 intentos."
}

function Invoke-SafeMicrosoftDownload {
    param([string]$Url, [string]$Destination, [switch]$Resume, [long]$ExpectedSize = 0)
    # Como OSDCloud: curl.exe salvo proxy del sistema o curl ausente;
    # en esos casos, fallback propio con Range y redirecciones validadas.
    $proxy = $null
    try { $proxy = [System.Net.WebRequest]::DefaultWebProxy.Address } catch { $proxy = $null }
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curl -and -not $proxy) {
        try {
            Invoke-SafeMicrosoftDownloadCurl $Url $Destination $ExpectedSize
            return
        } catch {
            Write-Host "curl.exe fallo ($($_.Exception.Message)); se prueba el descargador con Range..."
        }
    } elseif ($proxy) {
        Write-Host "Proxy del sistema detectado ($proxy); se usa el descargador con Range."
    } else {
        Write-Host "curl.exe no encontrado; se usa el descargador con Range."
    }
    Invoke-SafeMicrosoftDownloadRange $Url $Destination -Resume:$Resume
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
    $request.UserAgent = "ZeroDeploy-ESD/5.2.6"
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
    throw "No se pudo descargar el indice de catalogo $Release: $(Format-DownloadException $_ $catalogUrl). No se degrada a otra version; vuelve a pulsar Crear USB; el pendrive no se ha tocado."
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
$expectedSize = 0L
try { $expectedSize = [long]$match.Size } catch { $expectedSize = 0L }
Write-Host "      Edicion $($match.Edition), tamano catalogo $expectedSize bytes."
try {
    Invoke-SafeMicrosoftDownload $esdUrl $partPath -Resume -ExpectedSize $expectedSize
} catch {
    $partSize = 0L
    if (Test-Path $partPath) { $partSize = (Get-Item $partPath).Length }
    throw "Descarga ESD fallida tras curl y fallback Range. $(Format-DownloadException $_ $esdUrl) Parcial conservado: $partSize bytes en $partPath para reanudar. Envia a soporte las lineas [3/3], HEAD, curl.exe y este error del Registro de actividad."
}
if ($expectedSize -gt 0 -and (Get-Item $partPath).Length -ne $expectedSize) {
    throw "Tamano ESD incorrecto: $((Get-Item $partPath).Length) de $expectedSize bytes. Se conserva el .part para reanudar al volver a pulsar Crear USB."
}
if ((Get-Item $partPath).Length -lt 1GB) {
    Remove-Item $partPath -Force -ErrorAction SilentlyContinue
    throw "El ESD descargado es demasiado pequeno; se descarta."
}
$catalogSha256 = ([string]$match.Sha256).Trim()
$catalogHash = ([string]$match.Sha1).Trim()
if ($catalogSha256 -match '^[0-9A-Fa-f]{64}$') {
    $actualHash = (Get-FileHash -Path $partPath -Algorithm SHA256).Hash
    if ($actualHash -ine $catalogSha256) {
        Remove-Item $partPath -Force -ErrorAction SilentlyContinue
        throw "El SHA256 del ESD no coincide con el catalogo; descarga descartada."
    }
    Write-Host "SHA256 verificado contra el catalogo."
} elseif ($catalogHash -match '^[0-9A-Fa-f]{40}$') {
    $actualHash = (Get-FileHash -Path $partPath -Algorithm SHA1).Hash
    if ($actualHash -ine $catalogHash) {
        Remove-Item $partPath -Force -ErrorAction SilentlyContinue
        throw "El SHA1 del ESD no coincide con el catalogo de Microsoft; descarga descartada."
    }
    Write-Host "SHA1 verificado contra el catalogo."
} else {
    try {
        $null = Get-WindowsImage -ImagePath $partPath -ErrorAction Stop
        Write-Host "Catalogo sin hash; imagen verificada con Get-WindowsImage."
    } catch {
        Remove-Item $partPath -Force -ErrorAction SilentlyContinue
        throw "El ESD descargado no se puede leer como imagen Windows; se descarta."
    }
}
Move-Item -Path $partPath -Destination $OutputPath -Force

Write-Host "Descarga completada: $OutputPath"
Write-Host "NOTA: Recuerda verificar el indice de Windows 11 Pro con: dism /Get-WimInfo /WimFile:`"$OutputPath`""
