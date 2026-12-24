<#
.SYNOPSIS
    Catalogo de drivers OEM propio de ZeroDeploy (Dell/HP/Lenovo/Surface).

.DESCRIPTION
    Implementacion propia, sin codigo ni marca de terceros: consulta los
    catalogos publicos oficiales de cada fabricante, descarga el pack del
    modelo detectado, verifica su hash si el catalogo lo publica, lo
    cachea en el USB por modelo y lo inyecta offline con DISM (WinPE) o
    lo instala online con pnputil (SetupComplete). Si algo falla, avisa,
    lo registra y devuelve exito: los drivers NUNCA abortan el despliegue.

    Planes (segun el perfil USB firmado; ver Apply-ZeroDeployImage.ps1):
      Free    : drivers basicos de la imagen + carpeta Drivers\WinPE si
                existe + Windows Update en la fase online. Sin catalogo
                OEM, sin cache, sin inyeccion offline de pack OEM.
      Pro     : catalogo OEM + cache en USB (Drivers\<Fabricante>\<Modelo>)
                + inyeccion DISM offline; Windows Update como respaldo.

    Modos:
      Detect    Solo identifica fabricante/modelo/SystemID y lo registra.
      Offline   WinPE: cache/descarga (Pro) + DISM /Add-Driver sobre la
                imagen ya aplicada (-TargetImagePath, ej. W:\). Deja el
                pack extraido y driver-state.json en <destino>\ZeroDeploy
                para la fase online.
      CacheOnly Solo descarga/actualiza la cache del USB (Pro), sin inyectar.
      Online    Windows ya instalado (SetupComplete/primer logon): pnputil
                sobre el pack cacheado + Windows Update (drivers). Si no
                hay red, se reprograma una vez via RunOnce (max. 3 intentos).

    Catalogos publicos usados (del fabricante, no de terceros):
      Dell    https://downloads.dell.com/catalog/DriverPackCatalog.cab
      HP      https://ftp.hp.com/pub/caps-softpaq/cmit/HPClientDriverPackCatalog.cab
      Lenovo  https://download.lenovo.com/cdrt/td/catalogv2.xml
      Surface Microsoft no publica catalogo maquina-legible equivalente:
              se usa surface-catalog.json local (ver .example) si existe
              y, si no, cache manual + Windows Update.

.EXAMPLE
    # WinPE, tras aplicar la imagen en W:\ (lo llama Apply-ZeroDeployImage.ps1)
    .\Get-ZeroDeployDrivers.ps1 -Mode Offline -Plan pro-tech `
        -CacheRoot D:\_DeployStage\Drivers -TargetImagePath W:\

.EXAMPLE
    # SetupComplete.cmd (plan leido de C:\ZeroDeploy\deploy-meta.json)
    powershell -File C:\ZeroDeploy\Drivers\Get-ZeroDeployDrivers.ps1 -Mode Online
#>
[CmdletBinding()]
param(
    [ValidateSet("Detect", "Offline", "CacheOnly", "Online")]
    [string]$Mode = "Detect",

    # Auto = leer edition de deploy-meta.json (fail-closed: Free si no consta).
    [ValidateSet("Auto", "free", "pro-tech", "pro-msp", "pro-lab")]
    [string]$Plan = "Auto",

    # Raiz de cache. En el USB: <_DeployStage>\Drivers. Online: carpeta con
    # el pack ya copiado (C:\ZeroDeploy\DriverPack).
    [string]$CacheRoot = "",

    # Solo Offline: raiz de la imagen Windows aplicada, ej. "W:\".
    [string]$TargetImagePath = "",

    [ValidateSet("win11", "win10")]
    [string]$OsVersion = "win11",

    [string]$LogPath = "",
    [switch]$NoDownload,
    [switch]$NoWindowsUpdate
)

$script:DriverLogPath = $LogPath
$script:DriverWarnings = New-Object System.Collections.Generic.List[string]

function Write-DriverLog {
    param([string]$Message, [string]$Level = "INFO")
    $line = "[Drivers $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] [$Level] $Message"
    Write-Host $line
    if ($Level -eq "WARN") { $script:DriverWarnings.Add($Message) }
    if ($script:DriverLogPath) {
        try {
            $dir = Split-Path -Parent $script:DriverLogPath
            if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
            Add-Content -Path $script:DriverLogPath -Value $line -Encoding UTF8
        } catch { }
    }
}

function ConvertTo-SafeName {
    param([string]$Value)
    $safe = ([string]$Value).Trim() -replace '[\\/:*?"<>|]', '-'
    $safe = ($safe -replace '\s+', ' ').Trim(' ', '.')
    if ([string]::IsNullOrWhiteSpace($safe)) { return "Desconocido" }
    if ($safe.Length -gt 60) { $safe = $safe.Substring(0, 60).Trim() }
    return $safe
}

function Get-DeviceIdentity {
    $identity = [ordered]@{
        Vendor = "Desconocido"; Manufacturer = ""; Model = ""; SystemFamily = ""
        ProductName = ""; ProductVersion = ""; SkuNumber = ""; BaseBoardProduct = ""
        BaseBoardManufacturer = ""; SystemSku = ""; MachineType = ""; SerialNumber = ""
        SystemIdCandidates = @()
    }
    try {
        $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
        $identity.Manufacturer = ([string]$cs.Manufacturer).Trim()
        $identity.Model = ([string]$cs.Model).Trim()
        $identity.SystemFamily = ([string]$cs.SystemFamily).Trim()
    } catch { Write-DriverLog "No se pudo leer Win32_ComputerSystem: $($_.Exception.Message)" "WARN" }
    try {
        $product = Get-CimInstance Win32_ComputerSystemProduct -ErrorAction Stop
        $identity.ProductName = ([string]$product.Name).Trim()
        $identity.ProductVersion = ([string]$product.Version).Trim()
        $identity.SkuNumber = ([string]$product.SKUNumber).Trim()
        $identity.SerialNumber = ([string]$product.IdentifyingNumber).Trim()
    } catch { }
    try {
        $board = Get-CimInstance Win32_BaseBoard -ErrorAction Stop
        $identity.BaseBoardProduct = ([string]$board.Product).Trim()
        $identity.BaseBoardManufacturer = ([string]$board.Manufacturer).Trim()
    } catch { }
    try {
        # Dell/HP exponen aqui el SystemID / System Board ID en muchos modelos.
        $msInfo = Get-CimInstance -Namespace "root\wmi" -ClassName MS_SystemInformation -ErrorAction Stop
        $identity.SystemSku = ([string]$msInfo.SystemSKU).Trim()
    } catch { }

    $vendorText = "$($identity.Manufacturer) $($identity.BaseBoardManufacturer) $($identity.Model)"
    $identity.Vendor = switch -Regex ($vendorText) {
        '(?i)\bDell\b' { "Dell"; break }
        '(?i)\b(HP|Hewlett)' { "HP"; break }
        '(?i)\bLenovo\b' { "Lenovo"; break }
        '(?i)(Microsoft|Surface)' { "Surface"; break }
        default { "Desconocido" }
    }

    # Lenovo: el machine type son los 4 primeros caracteres del modelo
    # (ej. 20XW...). Puede venir en Model o en Version del producto.
    foreach ($candidate in @($identity.Model, $identity.ProductVersion, $identity.ProductName)) {
        if ($candidate -match '^([0-9A-Za-z]{4})\b') { $identity.MachineType = $Matches[1].ToUpperInvariant(); break }
    }

    $ids = @($identity.SystemSku, $identity.BaseBoardProduct, $identity.SkuNumber,
             $identity.MachineType, $identity.ProductName, $identity.Model)
    $identity.SystemIdCandidates = @($ids | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        ForEach-Object { ([string]$_).Trim() } | Select-Object -Unique)
    return [PSCustomObject]$identity
}

function Resolve-DriverPlan {
    param([string]$RequestedPlan)
    if ($RequestedPlan -ne "Auto") { return $RequestedPlan }
    # El plan lo pasa WinPE desde el perfil USB firmado. Ningun JSON sin
    # firmar (deploy-meta.json) concede Pro: Auto = Free.
    return "free"
}

$script:AllowedDriverDomains = @(
    "dell.com", "hp.com", "lenovo.com",
    "microsoft.com", "windowsupdate.com", "aka.ms"
)
function Test-AllowedDriverHost {
    param([string]$HostName)
    $h = $HostName.Trim().TrimEnd('.').ToLowerInvariant()
    foreach ($domain in $script:AllowedDriverDomains) {
        if ($h -eq $domain -or $h.EndsWith("." + $domain)) { return $true }
    }
    return $false
}
function ConvertTo-SafeDriverUri {
    param([string]$Url)
    try { $uri = [Uri]$Url } catch { return $null }
    if ($uri.UserInfo -or -not (Test-AllowedDriverHost $uri.Host)) { return $null }
    if ($uri.Scheme -eq "http") {
        # Catalogos OEM (Lenovo/HP) aun publican http:// en algunos packs:
        # se sube a HTTPS solo en dominios oficiales; nunca en claro.
        $builder = New-Object System.UriBuilder($uri)
        $builder.Scheme = "https"
        if ($builder.Port -eq 80) { $builder.Port = -1 }
        $uri = $builder.Uri
    } elseif ($uri.Scheme -ne "https") { return $null }
    if (-not $uri.IsDefaultPort) { return $null }
    return $uri
}
function Test-AllowedDriverUrl {
    param([string]$Url)
    return ($null -ne (ConvertTo-SafeDriverUri $Url))
}

function Test-VendorSignature {
    param([string]$Path)
    try {
        $sig = Get-AuthenticodeSignature -FilePath $Path -ErrorAction Stop
        if ($sig.Status -ne "Valid" -or -not $sig.SignerCertificate) { return $false }
        $subject = [string]$sig.SignerCertificate.Subject
        return ($subject -match "(?i)dell|hp inc|hewlett|lenovo|microsoft")
    } catch { return $false }
}

function Invoke-DriverDownload {
    param([string]$Url, [string]$Destination)
    $dir = Split-Path -Parent $Destination
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $tmp = "$Destination.part"
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
    $uri = ConvertTo-SafeDriverUri $Url
    if (-not $uri) {
        throw "URL de drivers no permitida (solo HTTPS de Dell/HP/Lenovo/Microsoft): $Url"
    }
    Write-DriverLog "Descargando $($uri.AbsoluteUri)"
    # Redirecciones manuales validadas una a una (los CDN OEM redirigen
    # entre subdominios oficiales; WebClient las seguiria sin control) y
    # reanudacion con Range si quedo un .part de un intento anterior.
    $downloaded = $false
    for ($redirect = 0; $redirect -le 5 -and -not $downloaded; $redirect++) {
        $request = [System.Net.HttpWebRequest]::Create($uri)
        $request.AllowAutoRedirect = $false
        $request.UserAgent = "ZeroDeploy-Drivers/5.2.5"
        $request.Timeout = 120000
        $request.ReadWriteTimeout = 120000
        $existing = 0L
        if (Test-Path $tmp) {
            $existing = (Get-Item $tmp).Length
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
                if (-not $location) { throw "Redireccion de drivers sin destino." }
                $next = New-Object System.Uri($uri, $location)
                $uri = ConvertTo-SafeDriverUri $next.AbsoluteUri
                if (-not $uri) { throw "Redireccion de drivers fuera de la allowlist OEM: $($next.Host)" }
                continue
            }
            if ($status -eq 416 -and $existing -gt 0) { $downloaded = $true; break }
            if ($status -ne 200 -and $status -ne 206) {
                throw "HTTP $status descargando drivers desde $($uri.Host)."
            }
            $append = ($status -eq 206 -and $existing -gt 0)
            $mode = if ($append) { [System.IO.FileMode]::Append } else { [System.IO.FileMode]::Create }
            $source = $response.GetResponseStream()
            $target = New-Object System.IO.FileStream($tmp, $mode, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
            try { $source.CopyTo($target) } finally { $target.Dispose(); $source.Dispose() }
            $downloaded = $true
        } finally { if ($response) { $response.Dispose() } }
    }
    if (-not $downloaded) { throw "Demasiadas redirecciones descargando drivers." }
    if (-not (Test-Path $tmp) -or (Get-Item $tmp).Length -eq 0) {
        throw "Descarga vacia desde $Url"
    }
    Move-Item -Path $tmp -Destination $Destination -Force
    $sizeMb = [math]::Round((Get-Item $Destination).Length / 1MB, 1)
    Write-DriverLog "Descargado $(Split-Path -Leaf $Destination) ($sizeMb MB)."
}

function Test-PackHash {
    param([string]$Path, [string]$ExpectedHash)
    if ([string]::IsNullOrWhiteSpace($ExpectedHash)) {
        # Fail-closed: sin hash del catalogo solo se acepta ejecutable con
        # firma valida del fabricante; un CAB/ZIP sin hash se descarta.
        if ($Path -match '\.(exe|msi)$' -and (Test-VendorSignature $Path)) {
            Write-DriverLog "Sin hash en catalogo; firma Authenticode del fabricante valida: $(Split-Path -Leaf $Path)."
            return $true
        }
        Write-DriverLog "El catalogo no publica hash para $(Split-Path -Leaf $Path); pack descartado por seguridad." "WARN"
        return $false
    }
    $hash = ($ExpectedHash.Trim() -replace '[^0-9A-Fa-f]', '')
    $algorithm = switch ($hash.Length) {
        32 { "MD5"; break }
        40 { "SHA1"; break }
        64 { "SHA256"; break }
        default { $null }
    }
    if (-not $algorithm) {
        Write-DriverLog "Hash del catalogo con longitud no reconocida ($($hash.Length)); pack descartado." "WARN"
        return $false
    }
    $actual = (Get-FileHash -Path $Path -Algorithm $algorithm).Hash
    if ($actual -ine $hash) {
        Write-DriverLog "Hash $algorithm NO coincide para $(Split-Path -Leaf $Path). Se descarta el pack." "WARN"
        return $false
    }
    Write-DriverLog "Hash $algorithm verificado: $(Split-Path -Leaf $Path)."
    return $true
}

function Expand-CabinetFile {
    param([string]$CabPath, [string]$DestinationDir)
    New-Item -ItemType Directory -Path $DestinationDir -Force | Out-Null
    & expand.exe $CabPath -F:* $DestinationDir | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "expand.exe fallo con codigo $LASTEXITCODE sobre $CabPath" }
}

function Get-CatalogXml {
    # Descarga (o reusa de cache, max. 7 dias) un catalogo CAB/XML del
    # fabricante y devuelve el XmlDocument. Lanza si no hay red ni cache.
    param([string]$CatalogUrl, [string]$CacheRoot, [switch]$NoDownload)
    $catalogDir = Join-Path $CacheRoot "Catalogs"
    New-Item -ItemType Directory -Path $catalogDir -Force | Out-Null
    $fileName = Split-Path -Leaf ([Uri]$CatalogUrl).AbsolutePath
    $localFile = Join-Path $catalogDir $fileName
    $isFresh = (Test-Path $localFile) -and
        ((Get-Date) - (Get-Item $localFile).LastWriteTime).TotalDays -lt 7
    if (-not $isFresh -and -not $NoDownload) {
        try { Invoke-DriverDownload -Url $CatalogUrl -Destination $localFile }
        catch {
            if (Test-Path $localFile) {
                Write-DriverLog "No se pudo refrescar el catalogo ($($_.Exception.Message)); se usa la copia en cache." "WARN"
            } else { throw }
        }
    }
    if (-not (Test-Path $localFile)) { throw "Catalogo no disponible (sin red y sin cache): $CatalogUrl" }

    $xmlPath = $localFile
    if ($fileName -match '\.cab$') {
        $extractDir = Join-Path $catalogDir ([IO.Path]::GetFileNameWithoutExtension($fileName))
        Expand-CabinetFile -CabPath $localFile -DestinationDir $extractDir
        $xmlFile = Get-ChildItem $extractDir -Filter *.xml -Recurse -File |
            Sort-Object Length -Descending | Select-Object -First 1
        if (-not $xmlFile) { throw "El catalogo $fileName no contiene XML." }
        $xmlPath = $xmlFile.FullName
    }
    # XML de catalogo sin DTD ni entidades externas (XXE).
    $settings = New-Object System.Xml.XmlReaderSettings
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $reader = [System.Xml.XmlReader]::Create($xmlPath, $settings)
    try {
        $document = New-Object System.Xml.XmlDocument
        $document.XmlResolver = $null
        $document.Load($reader)
    } finally { $reader.Dispose() }
    return $document
}

function Get-XmlChildText {
    param($Node, [string]$LocalName)
    if (-not $Node) { return "" }
    $child = $Node.SelectSingleNode("./*[local-name()='$LocalName']")
    if ($child) { return ([string]$child.InnerText).Trim() }
    return ""
}

function Get-XmlAttrText {
    param($Node, [string[]]$Names)
    if (-not $Node -or -not $Node.Attributes) { return "" }
    foreach ($name in $Names) {
        $attr = $Node.Attributes[$name]
        if ($attr -and -not [string]::IsNullOrWhiteSpace($attr.Value)) { return $attr.Value.Trim() }
    }
    return ""
}

# --- Buscadores por fabricante -------------------------------------------
# Cada uno devuelve $null o un objeto { Vendor, ModelName, Url, FileName,
# Hash, Version } y nunca lanza por "no encontrado" (solo por red/catalogo).

function Find-DellDriverPack {
    param($Identity, [string]$CacheRoot, [string]$OsVersion, [switch]$NoDownload)
    $catalog = Get-CatalogXml -CatalogUrl "https://downloads.dell.com/catalog/DriverPackCatalog.cab" `
        -CacheRoot $CacheRoot -NoDownload:$NoDownload
    $best = $null; $bestScore = 0
    foreach ($component in $catalog.SelectNodes("//*[local-name()='SoftwareComponent']")) {
        $path = Get-XmlAttrText $component @("path")
        if ([string]::IsNullOrWhiteSpace($path)) { continue }
        $score = 0; $matchedModel = ""
        foreach ($modelNode in $component.SelectNodes(".//*[local-name()='Model']")) {
            $systemId = Get-XmlAttrText $modelNode @("systemID", "systemId", "SystemID")
            $modelName = Get-XmlChildText $modelNode "Name"
            if (-not $modelName) { $modelName = ([string]$modelNode.InnerText).Trim() }
            foreach ($candidate in $Identity.SystemIdCandidates) {
                if ($systemId -and $candidate -ieq $systemId) { $score = [math]::Max($score, 100); $matchedModel = $modelName }
            }
            if ($Identity.Model -and $modelName -and
                ($modelName -like "*$($Identity.Model)*" -or $Identity.Model -like "*$modelName*")) {
                $score = [math]::Max($score, 60); $matchedModel = $modelName
            }
        }
        if ($score -eq 0) { continue }
        $osText = (@($component.SelectNodes(".//*[local-name()='OperatingSystem']") |
            ForEach-Object { "$($_.InnerText) $(Get-XmlAttrText $_ @('osCode','osVendor'))" }) -join " ")
        if ($OsVersion -eq "win11" -and ($osText -match '11|W11' -or $path -match 'Win11|W11')) { $score += 20 }
        if ($OsVersion -eq "win10" -and ($osText -match '10|W10' -or $path -match 'Win10|W10')) { $score += 20 }
        if ($path -match '(?i)winpe') { $score -= 40 }  # pack WinPE, no del SO
        if ($score -gt $bestScore) {
            $bestScore = $score
            $best = [PSCustomObject]@{
                Vendor = "Dell"; ModelName = if ($matchedModel) { $matchedModel } else { $Identity.Model }
                Url = "https://downloads.dell.com/" + $path.TrimStart('/')
                FileName = Split-Path -Leaf $path
                Hash = Get-XmlAttrText $component @("hashMD5", "hashMd5", "md5")
                Version = Get-XmlAttrText $component @("dellVersion", "vendorVersion", "version")
            }
        }
    }
    if ($best) { Write-DriverLog "Pack Dell localizado (puntuacion $bestScore): $($best.FileName) para $($best.ModelName)." }
    return $best
}

function Find-HpDriverPack {
    param($Identity, [string]$CacheRoot, [string]$OsVersion, [switch]$NoDownload)
    $catalog = Get-CatalogXml -CatalogUrl "https://ftp.hp.com/pub/caps-softpaq/cmit/HPClientDriverPackCatalog.cab" `
        -CacheRoot $CacheRoot -NoDownload:$NoDownload

    # Mapa SoftPaqId -> datos de descarga. La estructura exacta varia entre
    # versiones del catalogo: se lee de forma defensiva (hijos o atributos).
    $softPaqs = @{}
    foreach ($sp in $catalog.SelectNodes("//*[local-name()='SoftPaq']")) {
        $id = Get-XmlChildText $sp "Id"
        if (-not $id) { $id = Get-XmlAttrText $sp @("Id", "id", "SoftPaqId") }
        if (-not $id) { continue }
        $url = Get-XmlChildText $sp "Url"
        if (-not $url) { $url = Get-XmlChildText $sp "URL" }
        if (-not $url) { $url = Get-XmlAttrText $sp @("Url", "URL", "url") }
        $softPaqs[$id] = [PSCustomObject]@{
            Id = $id; Url = $url
            Name = Get-XmlChildText $sp "Name"
            Version = Get-XmlChildText $sp "Version"
            Hash = @((Get-XmlChildText $sp "SHA256"), (Get-XmlChildText $sp "SHA1"),
                     (Get-XmlChildText $sp "MD5"), (Get-XmlChildText $sp "Hash")) |
                   Where-Object { $_ } | Select-Object -First 1
        }
    }

    $best = $null; $bestScore = 0
    foreach ($product in $catalog.SelectNodes("//*[local-name()='ProductOSDriverPack']")) {
        $systemId = Get-XmlChildText $product "SystemId"
        if (-not $systemId) { $systemId = Get-XmlAttrText $product @("SystemId", "SystemID") }
        $productName = Get-XmlChildText $product "ProductName"
        if (-not $productName) { $productName = Get-XmlChildText $product "Name" }
        $osName = Get-XmlChildText $product "OSName"
        $score = 0
        foreach ($candidate in $Identity.SystemIdCandidates) {
            if ($systemId -and ($candidate -ieq $systemId -or $systemId -like "*$candidate*" -or $candidate -like "*$systemId*")) {
                $score = [math]::Max($score, 100)
            }
        }
        if ($Identity.Model -and $productName -and $productName -like "*$($Identity.Model)*") {
            $score = [math]::Max($score, 60)
        }
        if ($score -eq 0) { continue }
        if ($OsVersion -eq "win11" -and $osName -match '11') { $score += 20 }
        if ($OsVersion -eq "win10" -and $osName -match '10') { $score += 20 }

        $spId = @((Get-XmlChildText $product "SoftPaqId"), (Get-XmlChildText $product "DriverPackId"),
                  (Get-XmlAttrText $product @("SoftPaqId"))) | Where-Object { $_ } | Select-Object -First 1
        if (-not $spId -or -not $softPaqs.ContainsKey($spId)) { continue }
        $sp = $softPaqs[$spId]
        if ([string]::IsNullOrWhiteSpace($sp.Url)) { continue }
        if ($score -gt $bestScore) {
            $bestScore = $score
            $best = [PSCustomObject]@{
                Vendor = "HP"; ModelName = if ($productName) { $productName } else { $Identity.Model }
                Url = $sp.Url; FileName = Split-Path -Leaf ([Uri]$sp.Url).AbsolutePath
                Hash = [string]$sp.Hash; Version = [string]$sp.Version
            }
        }
    }
    if ($best) { Write-DriverLog "Pack HP localizado (puntuacion $bestScore): $($best.FileName) para $($best.ModelName)." }
    return $best
}

function Find-LenovoDriverPack {
    param($Identity, [string]$CacheRoot, [string]$OsVersion, [switch]$NoDownload)
    $catalog = Get-CatalogXml -CatalogUrl "https://download.lenovo.com/cdrt/td/catalogv2.xml" `
        -CacheRoot $CacheRoot -NoDownload:$NoDownload
    $best = $null; $bestScore = 0
    foreach ($modelNode in $catalog.SelectNodes("//*[local-name()='Model']")) {
        $modelName = Get-XmlAttrText $modelNode @("name", "Name")
        if (-not $modelName) { $modelName = Get-XmlChildText $modelNode "Name" }
        $typeText = (@($modelNode.SelectNodes(".//*[local-name()='Type']") |
            ForEach-Object { $_.InnerText }) -join " ")
        foreach ($sccm in $modelNode.SelectNodes("./*[local-name()='SCCM']")) {
            $url = ([string]$sccm.InnerText).Trim()
            if ($url -notmatch '^https?://') { continue }
            $os = Get-XmlAttrText $sccm @("os", "OS")
            $score = 0
            if ($Identity.MachineType -and ($typeText -match [regex]::Escape($Identity.MachineType) -or
                $url -match [regex]::Escape($Identity.MachineType.ToLowerInvariant()))) {
                $score = 100
            } elseif ($Identity.Model -and $modelName -and $modelName -like "*$($Identity.Model)*") {
                $score = 60
            }
            if ($score -eq 0) { continue }
            if ($OsVersion -eq "win11" -and $os -match 'win11|11') { $score += 20 }
            if ($OsVersion -eq "win10" -and $os -match 'win10|10') { $score += 20 }
            if ($score -gt $bestScore) {
                $bestScore = $score
                $best = [PSCustomObject]@{
                    Vendor = "Lenovo"; ModelName = if ($modelName) { $modelName } else { $Identity.Model }
                    Url = $url; FileName = Split-Path -Leaf ([Uri]$url).AbsolutePath
                    Hash = ""; Version = Get-XmlAttrText $sccm @("version", "Version")
                }
            }
        }
    }
    if ($best) { Write-DriverLog "Pack Lenovo localizado (puntuacion $bestScore): $($best.FileName) para $($best.ModelName)." }
    return $best
}

function Find-SurfaceDriverPack {
    # Microsoft no publica un catalogo de packs Surface maquina-legible
    # equivalente a Dell/HP/Lenovo. Se admite un catalogo local mantenido
    # por el tecnico (surface-catalog.json junto al script o en la cache)
    # con entradas { model, url, sha256, version }. Sin el, manda la cache
    # manual y Windows Update.
    param($Identity, [string]$CacheRoot)
    $candidates = @(
        (Join-Path $PSScriptRoot "surface-catalog.json"),
        (Join-Path $CacheRoot "surface-catalog.json")
    )
    foreach ($catalogPath in $candidates) {
        if (-not (Test-Path $catalogPath)) { continue }
        try {
            $entries = @(Get-Content $catalogPath -Raw | ConvertFrom-Json)
            foreach ($entry in $entries) {
                if ($entry.model -and $Identity.Model -and
                    ($Identity.Model -like "*$($entry.model)*" -or $entry.model -like "*$($Identity.Model)*") -and
                    $entry.url) {
                    Write-DriverLog "Pack Surface localizado en catalogo local: $($entry.url)"
                    return [PSCustomObject]@{
                        Vendor = "Surface"; ModelName = [string]$entry.model
                        Url = [string]$entry.url
                        FileName = if ($entry.fileName) { [string]$entry.fileName } else { Split-Path -Leaf ([Uri]$entry.url).AbsolutePath }
                        Hash = [string]$entry.sha256; Version = [string]$entry.version
                    }
                }
            }
        } catch {
            Write-DriverLog "surface-catalog.json ilegible ($catalogPath): $($_.Exception.Message)" "WARN"
        }
    }
    Write-DriverLog "Surface sin catalogo local aplicable; se usara cache manual / Windows Update." "WARN"
    return $null
}

function Find-OemDriverPack {
    param($Identity, [string]$CacheRoot, [string]$OsVersion, [switch]$NoDownload)
    switch ($Identity.Vendor) {
        "Dell"    { return Find-DellDriverPack -Identity $Identity -CacheRoot $CacheRoot -OsVersion $OsVersion -NoDownload:$NoDownload }
        "HP"      { return Find-HpDriverPack -Identity $Identity -CacheRoot $CacheRoot -OsVersion $OsVersion -NoDownload:$NoDownload }
        "Lenovo"  { return Find-LenovoDriverPack -Identity $Identity -CacheRoot $CacheRoot -OsVersion $OsVersion -NoDownload:$NoDownload }
        "Surface" { return Find-SurfaceDriverPack -Identity $Identity -CacheRoot $CacheRoot }
        default {
            Write-DriverLog "Fabricante '$($Identity.Manufacturer)' sin catalogo OEM soportado; Windows Update sera la via de drivers." "WARN"
            return $null
        }
    }
}

# --- Cache, extraccion e instalacion --------------------------------------

function Get-ModelCacheDir {
    param([string]$CacheRoot, $Identity, [string]$ModelName = "")
    $model = if ($ModelName) { $ModelName } else { $Identity.Model }
    return Join-Path (Join-Path $CacheRoot (ConvertTo-SafeName $Identity.Vendor)) (ConvertTo-SafeName $model)
}

function Save-DriverPackToCache {
    # Devuelve la carpeta de cache del modelo con el pack descargado y
    # verificado, o $null. Reusa la cache si el archivo ya esta y su hash
    # (si el catalogo lo da) coincide: el segundo equipo igual no descarga.
    param($Pack, $Identity, [string]$CacheRoot, [switch]$NoDownload)
    $modelDir = Get-ModelCacheDir -CacheRoot $CacheRoot -Identity $Identity -ModelName $Pack.ModelName
    New-Item -ItemType Directory -Path $modelDir -Force | Out-Null
    $packPath = Join-Path $modelDir $Pack.FileName

    if (Test-Path $packPath) {
        if (Test-PackHash -Path $packPath -ExpectedHash $Pack.Hash) {
            Write-DriverLog "Pack en cache reutilizado: $packPath"
            return $modelDir
        }
        Remove-Item $packPath -Force -ErrorAction SilentlyContinue
    }
    if ($NoDownload) {
        Write-DriverLog "Sin descarga permitida y sin pack en cache para $($Pack.ModelName)." "WARN"
        return $null
    }
    Invoke-DriverDownload -Url $Pack.Url -Destination $packPath
    if (-not (Test-PackHash -Path $packPath -ExpectedHash $Pack.Hash)) {
        Remove-Item $packPath -Force -ErrorAction SilentlyContinue
        return $null
    }
    $meta = [ordered]@{
        vendor = $Pack.Vendor; model = $Pack.ModelName; fileName = $Pack.FileName
        url = $Pack.Url; version = $Pack.Version; hash = $Pack.Hash
        cachedAtUtc = [DateTime]::UtcNow.ToString("o")
        detectedModel = $Identity.Model; systemIdCandidates = @($Identity.SystemIdCandidates)
    }
    Set-Content -Path (Join-Path $modelDir "driver-pack.json") `
        -Value ($meta | ConvertTo-Json -Depth 5) -Encoding UTF8
    return $modelDir
}

function Expand-DriverPack {
    # Extrae el pack a <cache>\extracted y devuelve esa carpeta si contiene
    # algun INF; si no, $null (el pack queda cacheado para la fase online).
    param([string]$ModelCacheDir)
    $extractDir = Join-Path $ModelCacheDir "extracted"
    $existingInf = Get-ChildItem $extractDir -Filter *.inf -Recurse -File -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($existingInf) { return $extractDir }

    $packFile = Get-ChildItem $ModelCacheDir -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in @(".cab", ".zip", ".exe", ".msi") } |
        Sort-Object Length -Descending | Select-Object -First 1
    if (-not $packFile) {
        Write-DriverLog "No hay pack descargado en $ModelCacheDir." "WARN"
        return $null
    }
    New-Item -ItemType Directory -Path $extractDir -Force | Out-Null
    try {
        switch ($packFile.Extension.ToLowerInvariant()) {
            ".cab" { Expand-CabinetFile -CabPath $packFile.FullName -DestinationDir $extractDir }
            ".zip" {
                # Zip-slip: ninguna entrada puede salir de extractDir.
                Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
                $zip = [System.IO.Compression.ZipFile]::OpenRead($packFile.FullName)
                try {
                    $extractFull = [System.IO.Path]::GetFullPath($extractDir).TrimEnd("\") + "\"
                    foreach ($entry in $zip.Entries) {
                        $entryDest = [System.IO.Path]::GetFullPath((Join-Path $extractDir $entry.FullName))
                        if (-not $entryDest.StartsWith($extractFull, [StringComparison]::OrdinalIgnoreCase)) {
                            throw "Entrada ZIP fuera de destino: $($entry.FullName)"
                        }
                    }
                } finally { $zip.Dispose() }
                Expand-Archive -Path $packFile.FullName -DestinationPath $extractDir -Force
            }
            ".msi" {
                if (-not (Test-VendorSignature $packFile.FullName)) {
                    throw "MSI sin firma valida del fabricante; no se ejecuta."
                }
                # Packs Surface MSI: extraccion administrativa sin instalar.
                $proc = Start-Process msiexec.exe -ArgumentList @("/a", "`"$($packFile.FullName)`"",
                    "/qn", "TARGETDIR=`"$extractDir`"") -Wait -PassThru -NoNewWindow
                if ($proc.ExitCode -ne 0) { throw "msiexec /a devolvio $($proc.ExitCode)" }
            }
            ".exe" {
                if (-not (Test-VendorSignature $packFile.FullName)) {
                    throw "EXE de drivers sin firma valida del fabricante; no se ejecuta."
                }
                # Lenovo SCCM y SoftPaq HP admiten extraccion silenciosa,
                # pero no siempre dentro de WinPE. Se intenta; si no salen
                # INF, la fase online lo reintenta ya en Windows.
                $attempts = @(
                    @("/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/DIR=$extractDir"),
                    @("-s", "-e", "-f$extractDir")
                )
                foreach ($attemptArgs in $attempts) {
                    try {
                        $proc = Start-Process $packFile.FullName -ArgumentList $attemptArgs -Wait -PassThru -NoNewWindow
                        Write-DriverLog "Extraccion EXE con '$($attemptArgs -join ' ')' -> codigo $($proc.ExitCode)."
                    } catch {
                        Write-DriverLog "Extraccion EXE fallida: $($_.Exception.Message)" "WARN"
                    }
                    if (Get-ChildItem $extractDir -Filter *.inf -Recurse -File -ErrorAction SilentlyContinue) { break }
                }
            }
        }
    } catch {
        Write-DriverLog "No se pudo extraer $($packFile.Name): $($_.Exception.Message). Queda para la fase online." "WARN"
        return $null
    }
    if (Get-ChildItem $extractDir -Filter *.inf -Recurse -File -ErrorAction SilentlyContinue) {
        return $extractDir
    }
    Write-DriverLog "El pack $($packFile.Name) no produjo INF al extraer; queda para la fase online." "WARN"
    return $null
}

function Install-OfflineDrivers {
    param([string]$DriverDir, [string]$TargetImagePath, [string]$Label)
    if (-not (Get-ChildItem $DriverDir -Filter *.inf -Recurse -File -ErrorAction SilentlyContinue)) {
        Write-DriverLog "Sin INF en $DriverDir ($Label); nada que inyectar." "WARN"
        return $false
    }
    Write-DriverLog "Inyectando drivers ($Label) con DISM en $TargetImagePath desde $DriverDir ..."
    & dism.exe /Image:"$TargetImagePath" /Add-Driver /Driver:"$DriverDir" /Recurse
    if ($LASTEXITCODE -ne 0) {
        Write-DriverLog "DISM /Add-Driver ($Label) devolvio $LASTEXITCODE. Se continua; Windows Update podra completar drivers." "WARN"
        return $false
    }
    Write-DriverLog "Drivers ($Label) inyectados offline correctamente."
    return $true
}

function Install-OnlineDrivers {
    param([string]$DriverDir)
    if (-not (Test-Path $DriverDir)) { return $false }
    $infCount = @(Get-ChildItem $DriverDir -Filter *.inf -Recurse -File -ErrorAction SilentlyContinue).Count
    if ($infCount -eq 0) {
        Write-DriverLog "Sin INF en $DriverDir; pnputil no tiene nada que instalar." "WARN"
        return $false
    }
    Write-DriverLog "Instalando $infCount INF con pnputil desde $DriverDir ..."
    & pnputil.exe /add-driver "$DriverDir\*.inf" /subdirs /install
    # pnputil devuelve 259/3010 cuando no habia nada nuevo o pide reinicio:
    # ninguno es un fallo del despliegue.
    if ($LASTEXITCODE -in @(0, 259, 3010)) {
        Write-DriverLog "pnputil termino con codigo $LASTEXITCODE."
        return $true
    }
    Write-DriverLog "pnputil devolvio $LASTEXITCODE. Se continua con Windows Update." "WARN"
    return $false
}

function Invoke-WindowsUpdateDrivers {
    # Respaldo universal (y via principal en Free): drivers de Microsoft
    # Update / Windows Update via COM. Requiere red; sin red devuelve
    # $false y el llamador reprograma. Nunca lanza.
    try {
        Write-DriverLog "Buscando drivers en Windows Update / Microsoft Update..."
        $session = New-Object -ComObject Microsoft.Update.Session
        $searcher = $session.CreateUpdateSearcher()
        try { $searcher.ServerSelection = 3 } catch { }  # ssOthers: Microsoft Update si esta registrado
        $result = $searcher.Search("Type='Driver' and IsInstalled=0 and IsHidden=0")
        if ($result.Updates.Count -eq 0) {
            Write-DriverLog "Windows Update no ofrece drivers pendientes."
            return $true
        }
        $toInstall = New-Object -ComObject Microsoft.Update.UpdateColl
        foreach ($update in $result.Updates) {
            if (-not $update.EulaAccepted) { try { $update.AcceptEula() } catch { } }
            [void]$toInstall.Add($update)
            Write-DriverLog "Driver WU pendiente: $($update.Title)"
        }
        $downloader = $session.CreateUpdateDownloader()
        $downloader.Updates = $toInstall
        [void]$downloader.Download()
        $installer = $session.CreateUpdateInstaller()
        $installer.Updates = $toInstall
        $installResult = $installer.Install()
        Write-DriverLog "Windows Update drivers: resultado $($installResult.ResultCode) (2=correcto), reinicio requerido: $($installResult.RebootRequired)."
        return ($installResult.ResultCode -in @(2, 3))
    } catch {
        Write-DriverLog "Windows Update de drivers no disponible (sin red o servicio parado): $($_.Exception.Message)" "WARN"
        return $false
    }
}

function Write-DriverState {
    param([string]$StatePath, $State)
    if (-not $StatePath) { return }
    try {
        $dir = Split-Path -Parent $StatePath
        if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        Set-Content -Path $StatePath -Value ($State | ConvertTo-Json -Depth 6) -Encoding UTF8
    } catch {
        Write-DriverLog "No se pudo escribir el estado de drivers en $StatePath : $($_.Exception.Message)" "WARN"
    }
}

function Read-DriverState {
    param([string]$StatePath)
    try {
        if ($StatePath -and (Test-Path $StatePath)) {
            return (Get-Content $StatePath -Raw | ConvertFrom-Json)
        }
    } catch { }
    return $null
}

function Invoke-ZeroDeployDrivers {
    param(
        [string]$Mode, [string]$Plan, [string]$CacheRoot, [string]$TargetImagePath,
        [string]$OsVersion, [switch]$NoDownload, [switch]$NoWindowsUpdate
    )
    $resolvedPlan = Resolve-DriverPlan $Plan
    $isPro = ($resolvedPlan -in @("pro-tech", "pro-msp", "pro-lab"))
    if (-not $CacheRoot) {
        $CacheRoot = if ($Mode -eq "Online") { "C:\ZeroDeploy\DriverPack" } else { $PSScriptRoot }
    }
    $identity = Get-DeviceIdentity
    Write-DriverLog "Equipo: $($identity.Manufacturer) $($identity.Model) | Fabricante normalizado: $($identity.Vendor) | SystemID candidatos: $($identity.SystemIdCandidates -join ', ') | Plan: $resolvedPlan | Modo: $Mode"

    $state = [ordered]@{
        updatedAtUtc = [DateTime]::UtcNow.ToString("o")
        mode = $Mode; plan = $resolvedPlan
        vendor = $identity.Vendor; manufacturer = $identity.Manufacturer
        model = $identity.Model; systemIdCandidates = @($identity.SystemIdCandidates)
        packFile = ""; packUrl = ""; cacheDir = ""
        offlineInjected = $false; onlineInstalled = $false
        windowsUpdateDone = $false; pendingOnline = $false
        onlineAttempts = 0; warnings = @()
    }

    if ($Mode -eq "Detect") {
        $state.warnings = @($script:DriverWarnings)
        return [PSCustomObject]@{ Identity = $identity; State = $state }
    }

    if ($Mode -in @("Offline", "CacheOnly")) {
        # Drivers minimos WinPE (almacenamiento/red) precargados por el
        # tecnico en Drivers\WinPE: basicos, tambien en Free. En el SO
        # aplicado solo ayudan; en boot.wim los mete Build-WinPE.ps1.
        $winPeDrivers = Join-Path $CacheRoot "WinPE"
        if ($Mode -eq "Offline" -and $TargetImagePath -and (Test-Path $winPeDrivers)) {
            [void](Install-OfflineDrivers -DriverDir $winPeDrivers -TargetImagePath $TargetImagePath -Label "minimos WinPE")
        }

        if (-not $isPro) {
            Write-DriverLog "Plan Free: sin catalogo OEM ni cache. Drivers basicos de la imagen + Windows Update en la fase online." "WARN"
            $state.pendingOnline = $true
        } else {
            $pack = $null
            try {
                $pack = Find-OemDriverPack -Identity $identity -CacheRoot $CacheRoot `
                    -OsVersion $OsVersion -NoDownload:$NoDownload
            } catch {
                Write-DriverLog "Catalogo OEM no disponible (sin red en WinPE?): $($_.Exception.Message). Se probara la cache del USB." "WARN"
            }
            $modelDir = $null
            if ($pack) {
                $state.packFile = $pack.FileName; $state.packUrl = $pack.Url
                try {
                    $modelDir = Save-DriverPackToCache -Pack $pack -Identity $identity `
                        -CacheRoot $CacheRoot -NoDownload:$NoDownload
                } catch {
                    Write-DriverLog "No se pudo descargar/cachear el pack OEM: $($_.Exception.Message)" "WARN"
                }
            }
            if (-not $modelDir) {
                # Sin catalogo/red: cache previa del mismo modelo en el USB.
                $candidateDir = Get-ModelCacheDir -CacheRoot $CacheRoot -Identity $identity
                if (Test-Path $candidateDir) {
                    $modelDir = $candidateDir
                    Write-DriverLog "Usando cache previa del modelo: $modelDir"
                } else {
                    # La carpeta puede llamarse como el nombre del catalogo.
                    $vendorDir = Join-Path $CacheRoot (ConvertTo-SafeName $identity.Vendor)
                    if (Test-Path $vendorDir) {
                        $match = Get-ChildItem $vendorDir -Directory -ErrorAction SilentlyContinue |
                            Where-Object { $identity.Model -and $_.Name -like "*$(ConvertTo-SafeName $identity.Model)*" } |
                            Select-Object -First 1
                        if ($match) { $modelDir = $match.FullName }
                    }
                }
            }
            if ($modelDir) {
                $state.cacheDir = $modelDir
                $extractDir = Expand-DriverPack -ModelCacheDir $modelDir
                if ($Mode -eq "Offline" -and $TargetImagePath) {
                    if ($extractDir) {
                        $state.offlineInjected = Install-OfflineDrivers -DriverDir $extractDir `
                            -TargetImagePath $TargetImagePath -Label "pack OEM $($identity.Vendor)"
                    }
                    # Dejar pack + estado en el destino para SetupComplete
                    # (pnputil si la extraccion offline no fue posible).
                    $targetPackRoot = Join-Path $TargetImagePath "ZeroDeploy\DriverPack"
                    $targetModelDir = Join-Path (Join-Path $targetPackRoot (ConvertTo-SafeName $identity.Vendor)) `
                        (Split-Path -Leaf $modelDir)
                    try {
                        New-Item -ItemType Directory -Path $targetModelDir -Force | Out-Null
                        & robocopy.exe $modelDir $targetModelDir /E /R:1 /W:1 /NP | Out-Null
                        if ($LASTEXITCODE -ge 8) { throw "robocopy devolvio $LASTEXITCODE" }
                        Write-DriverLog "Pack copiado al destino para la fase online: $targetModelDir"
                    } catch {
                        Write-DriverLog "No se pudo copiar el pack al destino: $($_.Exception.Message)" "WARN"
                    }
                    $state.pendingOnline = $true
                }
            } else {
                Write-DriverLog "Sin pack OEM para $($identity.Vendor) $($identity.Model). Windows Update completara drivers en la fase online." "WARN"
                $state.pendingOnline = $true
            }
        }

        if ($Mode -eq "Offline" -and $TargetImagePath) {
            $state.warnings = @($script:DriverWarnings)
            Write-DriverState -StatePath (Join-Path $TargetImagePath "ZeroDeploy\driver-state.json") -State $state
        }
        $state.warnings = @($script:DriverWarnings)
        return [PSCustomObject]@{ Identity = $identity; State = $state }
    }

    # --- Online (SetupComplete / primer logon / RunOnce) ---
    $statePath = "C:\ZeroDeploy\driver-state.json"
    $previous = Read-DriverState $statePath
    if ($previous -and $previous.onlineAttempts) { $state.onlineAttempts = [int]$previous.onlineAttempts }
    $state.onlineAttempts = [int]$state.onlineAttempts + 1

    # Pack cacheado copiado por la fase offline (o cache del USB si sigue).
    $packRoots = @($CacheRoot, "C:\ZeroDeploy\DriverPack") | Select-Object -Unique
    foreach ($root in $packRoots) {
        if (-not (Test-Path $root)) { continue }
        # Extraer packs aun sin extraer (EXE que en WinPE no se pudo).
        Get-ChildItem $root -Directory -Recurse -ErrorAction SilentlyContinue |
            Where-Object { Test-Path (Join-Path $_.FullName "driver-pack.json") } |
            ForEach-Object { [void](Expand-DriverPack -ModelCacheDir $_.FullName) }
        if (Install-OnlineDrivers -DriverDir $root) { $state.onlineInstalled = $true; break }
    }
    if (-not $state.onlineInstalled) {
        Write-DriverLog "Sin pack OEM instalable online; se pasa a Windows Update." "WARN"
    }

    if (-not $NoWindowsUpdate) {
        $state.windowsUpdateDone = Invoke-WindowsUpdateDrivers
    } else {
        $state.windowsUpdateDone = $true
    }

    $state.pendingOnline = -not $state.windowsUpdateDone
    if ($state.pendingOnline -and [int]$state.onlineAttempts -lt 3) {
        # Sin red todavia (WiFi sin conectar): reintentar en el siguiente
        # inicio de sesion. La espera de red de la UI postinstalacion
        # sigue su curso; esto solo reprograma los drivers.
        try {
            $selfPath = Join-Path $PSScriptRoot "Get-ZeroDeployDrivers.ps1"
            $runOnceValue = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$selfPath`" -Mode Online"
            Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce" `
                -Name "ZeroDeployDrivers" -Value $runOnceValue -Force
            Write-DriverLog "Drivers pendientes de red: reprogramados via RunOnce (intento $($state.onlineAttempts) de 3)."
        } catch {
            Write-DriverLog "No se pudo programar RunOnce de drivers: $($_.Exception.Message)" "WARN"
        }
    }
    $state.warnings = @($script:DriverWarnings)
    Write-DriverState -StatePath $statePath -State $state
    return [PSCustomObject]@{ Identity = $identity; State = $state }
}

# Ejecucion directa (no al hacer dot-source para reutilizar funciones).
if ($MyInvocation.InvocationName -ne ".") {
    if (-not $script:DriverLogPath) {
        $script:DriverLogPath = if ($Mode -eq "Online") {
            "C:\ZeroDeploy\drivers.log"
        } elseif ($TargetImagePath) {
            Join-Path $TargetImagePath "ZeroDeploy\drivers.log"
        } elseif ($CacheRoot) {
            Join-Path $CacheRoot "drivers.log"
        } else { Join-Path $PSScriptRoot "drivers.log" }
    }
    try {
        $result = Invoke-ZeroDeployDrivers -Mode $Mode -Plan $Plan -CacheRoot $CacheRoot `
            -TargetImagePath $TargetImagePath -OsVersion $OsVersion `
            -NoDownload:$NoDownload -NoWindowsUpdate:$NoWindowsUpdate
        Write-DriverLog "Fin drivers: offline=$($result.State.offlineInjected) online=$($result.State.onlineInstalled) windowsUpdate=$($result.State.windowsUpdateDone) pendienteOnline=$($result.State.pendingOnline)"
    } catch {
        # Fallo suave siempre: un problema de drivers no aborta el despliegue.
        Write-DriverLog "Error inesperado de drivers (se continua el despliegue): $($_.Exception.Message)" "WARN"
    }
    # exit solo en ejecucion directa (-File): con el operador & desde otro
    # script, salir cerraria tambien el proceso anfitrion (p. ej. WinPE).
    if ($MyInvocation.InvocationName -ne "&") { exit 0 }
}
