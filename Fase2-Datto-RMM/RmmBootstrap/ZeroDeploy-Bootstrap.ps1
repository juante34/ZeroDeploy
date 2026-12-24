<#
.SYNOPSIS
    ZeroDeploy Bootstrap para RMM (Datto/PCSM, NinjaOne, Atera y similares).

.DESCRIPTION
    Lanzador minimo y generico, pensado para instalarse UNA sola vez como
    componente/script en el RMM. No contiene logica de negocio ni de despliegue:
    no formatea, no particiona y no reinicia. Todo eso, si procede, lo hace el
    motor compilado (ZeroDeploy.Staging) que este bootstrap descarga y verifica.

    Flujo:
      1. Lee parametros o variables de entorno ZD_* (tipicas de RMM).
      2. Fuerza TLS 1.2+ y exige HTTPS (HTTP solo en loopback con -AllowInsecureHttpForLab).
      3. Pide a la API un token de despliegue de corta duracion para un perfil.
      4. Descarga el manifiesto firmado (sobre JSON con payload base64).
      5. Verifica la firma ECDSA P-256 (ES256) del manifiesto con la clave
         publica fijada/configurada. Si no puede verificar, FALLA CERRADO:
         nunca ejecuta un motor sin verificar, ni en DryRun ni en Execute.
      6. Descarga los artefactos (motor compilado, perfil, packs) a una carpeta
         versionada y verifica tamano y SHA-256 de cada uno.
      7. Ejecuta el staging compilado con argumentos fijos y seguros
         (--dry-run/--execute --profile <ruta> --log <ruta>). El token de resultado viaja
         solo por variable de entorno del proceso hijo, nunca por linea de
         comandos ni a disco.
      8. Captura salida y codigo del staging, registra el resultado en la API
         (best-effort) y limpia token/perfil/manifiesto.

    Modo por defecto: DryRun (seguro). Execute debe pedirse explicitamente
    con -Mode Execute o ZD_MODE=execute.

    Actualizar el motor NO requiere resubir el componente/ZIP al RMM: se publica
    una version nueva del artefacto y un manifiesto firmado nuevo en la API.
    Solo hay que tocar el componente si cambia la clave publica fijada, la URL
    base de la API o el propio bootstrap.

.PARAMETER ApiBaseUrl
    URL base de la API, p. ej. https://api.example.invalid (sin barra final).
    Equivale a ZD_API_BASE_URL.

.PARAMETER ApiKey
    Clave de licencia/API. Equivale a ZD_API_KEY (o ZD_LICENSE_KEY).
    RECOMENDADO: pasarla como variable secreta del RMM (entorno), no como
    parametro, porque los parametros pueden quedar en el historial del job.

.PARAMETER ProfileId
    Identificador del perfil de despliegue. Equivale a ZD_PROFILE_ID.

.PARAMETER Mode
    DryRun (defecto) o Execute. Tambien acepta dry-run/execute.
    Equivale a ZD_MODE.

.PARAMETER ManifestPublicKey
    Clave publica ECDSA P-256 en formato PEM "PUBLIC KEY" (SubjectPublicKeyInfo)
    o base64 SPKI. Equivale a ZD_MANIFEST_PUBLIC_KEY. Si la clave esta fijada
    en $script:PinnedManifestPublicKeyPem (recomendado en produccion), esa
    manda y este parametro se ignora.

.PARAMETER ManifestKeyId
    Identificador esperado de la clave de firma (opcional, recomendado).
    Equivale a ZD_MANIFEST_KEY_ID.

.PARAMETER ValidateOnly
    Solo valida configuracion local (formato, HTTPS, clave publica parseable).
    No contacta con la API ni descarga ni ejecuta nada. Util en laboratorio.

.PARAMETER KeepArtifacts
    No borra la carpeta de trabajo al terminar (solo laboratorio: el perfil
    descargado puede contener datos del cliente). El token nunca se escribe
    a disco en ningun caso.

.PARAMETER AllowInsecureHttpForLab
    Permite HTTP unicamente hacia loopback (localhost/127.0.0.1/::1) para
    probar contra una API local de laboratorio. Nunca usar en produccion.

.EXAMPLE
    .\ZeroDeploy-Bootstrap.ps1 -ValidateOnly

.EXAMPLE
    $env:ZD_MODE = 'DryRun'; .\ZeroDeploy-Bootstrap.ps1

.EXAMPLE
    $env:ZD_MODE = 'Execute'; .\ZeroDeploy-Bootstrap.ps1

.NOTES
    Requisitos: Windows, PowerShell 5.1 con .NET Framework 4.8 o PowerShell 7+.
    En modo Execute exige privilegios de administrador/SYSTEM (lo normal en RMM).

    Codigos de salida (para el RMM):
      0  OK (DryRun correcto o staging correcto)
      2  Configuracion/argumentos invalidos o falta de privilegios en Execute
      3  Error de red/API o al crear el token de despliegue
      4  Manifiesto invalido, caducado o de otro perfil
      5  Verificacion fallida: firma ECDSA o SHA-256 (fail-closed, no se ejecuta)
      6  Error descargando un artefacto
      7  El staging devolvio un codigo de error (ver log)
      8  Timeout ejecutando el staging
      9  Error inesperado del bootstrap o ya hay otra instancia en curso
#>
[CmdletBinding()]
param(
    [string]$ApiBaseUrl = '',
    [string]$ApiKey = '',
    [string]$ProfileId = '',
    [string]$Mode = '',
    [string]$ManifestPublicKey = '',
    [string]$ManifestKeyId = '',
    [int]$ApiTimeoutSec = 0,
    [int]$DownloadTimeoutSec = 0,
    [int]$StagingTimeoutSec = 0,
    [string]$InstallRoot = '',
    [switch]$ValidateOnly,
    [switch]$KeepArtifacts,
    [switch]$AllowInsecureHttpForLab
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Constantes y clave publica fijada (pinning)
# ---------------------------------------------------------------------------
# En produccion, pega aqui la clave publica ECDSA P-256 (PEM SPKI) antes de
# subir el componente al RMM. Si esta fijada, manda sobre parametro/entorno:
# asi nadie puede cambiar la clave de confianza solo editando variables del job.
# Rotar la clave implica actualizar el componente una vez (ver README).
$script:PinnedManifestPublicKeyPem = ''

$script:BootstrapVersion = '1.0.0'
$script:UserAgent = 'ZeroDeploy-Bootstrap/1.0.0'

# Codigos de salida
$script:ExitOk = 0
$script:ExitConfig = 2
$script:ExitApi = 3
$script:ExitManifest = 4
$script:ExitVerify = 5
$script:ExitDownload = 6
$script:ExitStaging = 7
$script:ExitTimeout = 8
$script:ExitUnexpected = 9

# Estado global minimo (secretos solo en memoria, para poder redactarlos)
$script:SecretsToRedact = New-Object System.Collections.Generic.List[string]
$script:LogFile = $null
$script:Config = $null

# ---------------------------------------------------------------------------
# Utilidades de log y redaccion
# ---------------------------------------------------------------------------
function Protect-Text {
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    $result = $Text
    foreach ($secret in $script:SecretsToRedact) {
        if (-not [string]::IsNullOrEmpty($secret) -and $secret.Length -ge 4) {
            $result = $result.Replace($secret, '[REDACTED]')
        }
    }
    return $result
}

function Write-Log {
    param(
        [Parameter(Mandatory = $true)][string]$Level,
        [Parameter(Mandatory = $true)][string]$Message
    )
    $ts = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $line = '[{0}] [{1}] [bootstrap] {2}' -f $ts, $Level, (Protect-Text $Message)
    Write-Host $line
    if (-not [string]::IsNullOrEmpty($script:LogFile)) {
        try {
            Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8
        } catch {
            # El log a fichero es best-effort; la salida por consola manda en RMM.
        }
    }
}

function Get-SafeUrl {
    # Nunca registrar query strings: las URL firmadas pueden llevar secretos.
    param([AllowNull()][string]$Url)
    if ([string]::IsNullOrEmpty($Url)) { return '(sin url)' }
    try {
        $uri = [Uri]$Url
        return ('{0}://{1}{2}' -f $uri.Scheme, $uri.Authority, $uri.AbsolutePath)
    } catch {
        return '(url no parseable)'
    }
}

function Get-Prop {
    param(
        [AllowNull()]$Object,
        [Parameter(Mandatory = $true)][string]$Name
    )
    if ($null -eq $Object) { return $null }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

function Get-EnvValue {
    param([Parameter(Mandatory = $true)][string[]]$Names)
    foreach ($name in $Names) {
        $value = [Environment]::GetEnvironmentVariable($name)
        if (-not [string]::IsNullOrWhiteSpace($value)) { return $value.Trim() }
    }
    return ''
}

function Resolve-Setting {
    param(
        [AllowNull()][string]$ParamValue,
        [Parameter(Mandatory = $true)][string[]]$EnvNames,
        [string]$Default = ''
    )
    if (-not [string]::IsNullOrWhiteSpace($ParamValue)) { return $ParamValue.Trim() }
    $fromEnv = Get-EnvValue -Names $EnvNames
    if (-not [string]::IsNullOrWhiteSpace($fromEnv)) { return $fromEnv }
    return $Default
}

function Resolve-IntSetting {
    param(
        [int]$ParamValue,
        [Parameter(Mandatory = $true)][string[]]$EnvNames,
        [Parameter(Mandatory = $true)][int]$Default,
        [Parameter(Mandatory = $true)][int]$Min,
        [Parameter(Mandatory = $true)][int]$Max
    )
    $value = $Default
    if ($ParamValue -gt 0) {
        $value = $ParamValue
    } else {
        $fromEnv = Get-EnvValue -Names $EnvNames
        if (-not [string]::IsNullOrWhiteSpace($fromEnv)) {
            $parsed = 0
            if (-not [int]::TryParse($fromEnv, [ref]$parsed)) {
                throw "Valor no numerico en $($EnvNames[0]): '$fromEnv'"
            }
            $value = $parsed
        }
    }
    if ($value -lt $Min -or $value -gt $Max) {
        throw "Timeout fuera de rango ($Min-$Max s): $value"
    }
    return $value
}

# ---------------------------------------------------------------------------
# Configuracion
# ---------------------------------------------------------------------------
function Get-BootstrapConfig {
    # Claves predefinidas: la asignacion por punto sobre diccionarios exige
    # que la clave exista en algunas versiones de PowerShell.
    $cfg = [ordered]@{
        ApiBaseUrl = ''; ApiKey = ''; ProfileId = ''; Mode = 'DryRun'
        ManifestPublicKey = ''; PublicKeySource = ''; ManifestKeyId = ''
        ApiTimeoutSec = 30; DownloadTimeoutSec = 600; StagingTimeoutSec = 3600
        InstallRoot = ''; AllowInsecureHttpForLab = $false
    }

    $cfg.ApiBaseUrl = (Resolve-Setting -ParamValue $ApiBaseUrl -EnvNames @('ZD_API_BASE_URL')).TrimEnd('/')
    $cfg.ApiKey = Resolve-Setting -ParamValue $ApiKey -EnvNames @('ZD_API_KEY', 'ZD_LICENSE_KEY')
    $cfg.ProfileId = Resolve-Setting -ParamValue $ProfileId -EnvNames @('ZD_PROFILE_ID')

    $rawMode = Resolve-Setting -ParamValue $Mode -EnvNames @('ZD_MODE') -Default 'DryRun'
    switch -Regex ($rawMode) {
        '^(?i)dry[-_ ]?run$' { $cfg.Mode = 'DryRun'; break }
        '^(?i)execute$' { $cfg.Mode = 'Execute'; break }
        default { throw "Modo no valido: '$rawMode'. Usa DryRun o Execute." }
    }

    if (-not [string]::IsNullOrWhiteSpace($script:PinnedManifestPublicKeyPem)) {
        $cfg.ManifestPublicKey = $script:PinnedManifestPublicKeyPem.Trim()
        $cfg.PublicKeySource = 'fijada en el componente (pinning)'
    } else {
        $cfg.ManifestPublicKey = Resolve-Setting -ParamValue $ManifestPublicKey -EnvNames @('ZD_MANIFEST_PUBLIC_KEY')
        $cfg.PublicKeySource = 'parametro/entorno'
    }
    $cfg.ManifestKeyId = Resolve-Setting -ParamValue $ManifestKeyId -EnvNames @('ZD_MANIFEST_KEY_ID')

    $cfg.ApiTimeoutSec = Resolve-IntSetting -ParamValue $ApiTimeoutSec -EnvNames @('ZD_API_TIMEOUT_SEC') -Default 30 -Min 5 -Max 300
    $cfg.DownloadTimeoutSec = Resolve-IntSetting -ParamValue $DownloadTimeoutSec -EnvNames @('ZD_DOWNLOAD_TIMEOUT_SEC') -Default 600 -Min 30 -Max 7200
    $cfg.StagingTimeoutSec = Resolve-IntSetting -ParamValue $StagingTimeoutSec -EnvNames @('ZD_STAGING_TIMEOUT_SEC') -Default 3600 -Min 60 -Max 14400

    $defaultRoot = ''
    if (-not [string]::IsNullOrWhiteSpace($env:ProgramData)) {
        $defaultRoot = Join-Path $env:ProgramData 'ZeroDeploy\Bootstrap'
    } else {
        $defaultRoot = Join-Path ([IO.Path]::GetTempPath()) 'ZeroDeploy\Bootstrap'
    }
    $cfg.InstallRoot = Resolve-Setting -ParamValue $InstallRoot -EnvNames @('ZD_INSTALL_ROOT') -Default $defaultRoot
    $cfg.AllowInsecureHttpForLab = [bool]$AllowInsecureHttpForLab

    if (-not [string]::IsNullOrEmpty($cfg.ApiKey)) {
        $script:SecretsToRedact.Add($cfg.ApiKey)
    }
    return $cfg
}

function Test-UrlAllowed {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$What
    )
    $uri = $null
    if (-not [Uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri)) {
        throw "$What no es una URL absoluta valida: $(Get-SafeUrl $Url)"
    }
    if ($uri.Scheme -eq 'https') { return $uri }
    $isLoopback = $uri.IsLoopback
    if ($uri.Scheme -eq 'http' -and $isLoopback -and $script:Config.AllowInsecureHttpForLab) {
        Write-Log 'WARN' "$What usa HTTP en loopback (solo laboratorio): $(Get-SafeUrl $Url)"
        return $uri
    }
    throw "$What debe usar HTTPS: $(Get-SafeUrl $Url)"
}

function Test-Config {
    param([Parameter(Mandatory = $true)]$Cfg)

    $missing = @()
    if ([string]::IsNullOrWhiteSpace($Cfg.ApiBaseUrl)) { $missing += 'ZD_API_BASE_URL / -ApiBaseUrl' }
    if ([string]::IsNullOrWhiteSpace($Cfg.ApiKey)) { $missing += 'ZD_API_KEY / -ApiKey' }
    if ([string]::IsNullOrWhiteSpace($Cfg.ProfileId)) { $missing += 'ZD_PROFILE_ID / -ProfileId' }
    if ([string]::IsNullOrWhiteSpace($Cfg.ManifestPublicKey)) { $missing += 'ZD_MANIFEST_PUBLIC_KEY / -ManifestPublicKey (o clave fijada)' }
    if ($missing.Count -gt 0) {
        throw ('Falta configuracion obligatoria: ' + ($missing -join '; '))
    }
    if ($Cfg.ProfileId -notmatch '^[A-Za-z0-9._-]{1,128}$') {
        throw 'ZD_PROFILE_ID tiene caracteres no permitidos.'
    }
    [void](Test-UrlAllowed -Url $Cfg.ApiBaseUrl -What 'ZD_API_BASE_URL')

    # La clave publica debe ser parseable ya en validacion (fail temprano).
    $keyBytes = ConvertFrom-PublicKeyText -Text $Cfg.ManifestPublicKey
    [void](New-EcdsaFromSpki -SpkiBytes $keyBytes)
}

function Test-IsElevated {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Initialize-Tls {
    # TLS 1.2 como minimo; 1.3 si el runtime lo expone. Nunca se desactiva
    # la validacion de certificados.
    try {
        $protocols = [Net.SecurityProtocolType]::Tls12
        try {
            $tls13 = [Enum]::Parse([Net.SecurityProtocolType], 'Tls13')
            $protocols = $protocols -bor $tls13
        } catch {
            # .NET Framework antiguo sin Tls13: TLS 1.2 es suficiente.
        }
        [Net.ServicePointManager]::SecurityProtocol = $protocols
    } catch {
        Write-Log 'WARN' "No se pudo fijar TLS 1.2+ explicitamente: $($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------------------
# Verificacion ECDSA P-256 (ES256) con clases .NET
# ---------------------------------------------------------------------------
function ConvertFrom-PublicKeyText {
    param([Parameter(Mandatory = $true)][string]$Text)
    $trimmed = $Text.Trim()
    if ($trimmed -match 'BEGIN EC PUBLIC KEY') {
        throw 'Clave en formato "EC PUBLIC KEY" no admitida: convierte a PEM "PUBLIC KEY" (SubjectPublicKeyInfo).'
    }
    $base64 = $trimmed
    if ($trimmed -match 'BEGIN PUBLIC KEY') {
        $base64 = ($trimmed -replace '-----BEGIN PUBLIC KEY-----', '' -replace '-----END PUBLIC KEY-----', '')
    }
    $base64 = ($base64 -replace '\s', '')
    try {
        # La coma evita que PowerShell desenrolle el byte[] al devolverlo.
        return , ([Convert]::FromBase64String($base64))
    } catch {
        throw 'La clave publica no es PEM SPKI ni base64 SPKI valido.'
    }
}

function Test-BytesContain {
    param(
        [Parameter(Mandatory = $true)][byte[]]$Haystack,
        [Parameter(Mandatory = $true)][byte[]]$Needle
    )
    if ($Needle.Length -eq 0 -or $Haystack.Length -lt $Needle.Length) { return $false }
    for ($i = 0; $i -le $Haystack.Length - $Needle.Length; $i++) {
        $match = $true
        for ($j = 0; $j -lt $Needle.Length; $j++) {
            if ($Haystack[$i + $j] -ne $Needle[$j]) { $match = $false; break }
        }
        if ($match) { return $true }
    }
    return $false
}

function New-EcdsaFromSpki {
    # Parsea un SubjectPublicKeyInfo de curva P-256 y crea el objeto ECDsa.
    # Funciona en .NET Framework 4.8 (PS 5.1) y en .NET moderno (PS 7):
    # el SPKI de P-256 termina con el punto sin comprimir 0x04 || X(32) || Y(32).
    param([Parameter(Mandatory = $true)][byte[]]$SpkiBytes)

    # OID id-ecPublicKey 1.2.840.10045.2.1 y prime256v1 1.2.840.10045.3.1.7
    $oidEcPublicKey = [byte[]](0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01)
    $oidPrime256v1 = [byte[]](0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07)
    if (-not (Test-BytesContain -Haystack $SpkiBytes -Needle $oidEcPublicKey)) {
        throw 'La clave publica no es una clave EC (falta OID id-ecPublicKey).'
    }
    if (-not (Test-BytesContain -Haystack $SpkiBytes -Needle $oidPrime256v1)) {
        throw 'La clave publica no es P-256 (falta OID prime256v1). Solo se admite ECDSA P-256.'
    }
    if ($SpkiBytes.Length -lt 65) {
        throw 'Clave publica SPKI demasiado corta para P-256.'
    }
    $pointStart = $SpkiBytes.Length - 65
    if ($SpkiBytes[$pointStart] -ne 0x04) {
        throw 'Punto EC no encontrado al final del SPKI (se espera punto sin comprimir 0x04||X||Y).'
    }
    $x = New-Object byte[] 32
    $y = New-Object byte[] 32
    [Array]::Copy($SpkiBytes, $pointStart + 1, $x, 0, 32)
    [Array]::Copy($SpkiBytes, $pointStart + 33, $y, 0, 32)

    $ecdsa = [System.Security.Cryptography.ECDsa]::Create()
    if ($null -eq $ecdsa) {
        throw 'Este runtime no ofrece ECDsa.Create(): no se puede verificar la firma.'
    }
    try {
        $ecPoint = New-Object System.Security.Cryptography.ECPoint
        $ecPoint.X = $x
        $ecPoint.Y = $y
        $ecParams = New-Object System.Security.Cryptography.ECParameters
        $ecParams.Curve = [System.Security.Cryptography.ECCurve+NamedCurves]::nistP256
        $ecParams.Q = $ecPoint
        $ecdsa.ImportParameters($ecParams)
    } catch {
        $ecdsa.Dispose()
        throw "No se pudo importar la clave publica P-256: $($_.Exception.Message)"
    }
    return $ecdsa
}

function ConvertFrom-EcdsaDerSignature {
    # Convierte firma ECDSA en DER (SEQUENCE de dos INTEGER) a formato
    # IEEE P1363 r||s (64 bytes para P-256), que es el que espera VerifyData.
    param([Parameter(Mandatory = $true)][byte[]]$Der)
    if ($Der.Length -lt 8 -or $Der[0] -ne 0x30) {
        throw 'Firma DER invalida (no empieza por SEQUENCE).'
    }
    $offset = 2
    if ($Der[1] -band 0x80) {
        # Longitud larga: para P-256 no deberia ocurrir, pero se tolera 1 byte extra.
        $offset = 2 + ($Der[1] -band 0x7F)
    }
    $parts = @()
    for ($n = 0; $n -lt 2; $n++) {
        if ($offset + 2 -gt $Der.Length -or $Der[$offset] -ne 0x02) {
            throw 'Firma DER invalida (se esperaba INTEGER).'
        }
        $len = [int]$Der[$offset + 1]
        $offset += 2
        if ($len -le 0 -or $offset + $len -gt $Der.Length) {
            throw 'Firma DER invalida (longitud de INTEGER fuera de rango).'
        }
        $value = New-Object byte[] $len
        [Array]::Copy($Der, $offset, $value, 0, $len)
        $offset += $len
        # Quitar ceros de signo a la izquierda y rellenar a 32 bytes.
        $start = 0
        while ($start -lt $value.Length - 1 -and $value[$start] -eq 0) { $start++ }
        $trimmedLen = $value.Length - $start
        if ($trimmedLen -gt 32) { throw 'Firma DER invalida (componente mayor de 32 bytes).' }
        $fixed = New-Object byte[] 32
        [Array]::Copy($value, $start, $fixed, 32 - $trimmedLen, $trimmedLen)
        $parts += , $fixed
    }
    $result = New-Object byte[] 64
    [Array]::Copy($parts[0], 0, $result, 0, 32)
    [Array]::Copy($parts[1], 0, $result, 32, 32)
    return , $result
}

function Test-ManifestSignature {
    param(
        [Parameter(Mandatory = $true)][byte[]]$PayloadBytes,
        [Parameter(Mandatory = $true)][byte[]]$SignatureBytes,
        [Parameter(Mandatory = $true)][string]$PublicKeyText
    )
    $signature = $SignatureBytes
    if ($signature.Length -ne 64) {
        # Aceptar tambien DER (p. ej. OpenSSL) convirtiendolo a P1363.
        $signature = ConvertFrom-EcdsaDerSignature -Der $SignatureBytes
    }
    $spki = ConvertFrom-PublicKeyText -Text $PublicKeyText
    $ecdsa = New-EcdsaFromSpki -SpkiBytes $spki
    try {
        return $ecdsa.VerifyData(
            $PayloadBytes,
            $signature,
            [System.Security.Cryptography.HashAlgorithmName]::SHA256)
    } finally {
        $ecdsa.Dispose()
    }
}

# ---------------------------------------------------------------------------
# API: token, manifiesto, resultado
# ---------------------------------------------------------------------------
function Invoke-ApiJson {
    param(
        [Parameter(Mandatory = $true)][string]$Method,
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][hashtable]$Headers,
        [AllowNull()]$BodyObject,
        [Parameter(Mandatory = $true)][int]$TimeoutSec
    )
    $params = @{
        Method          = $Method
        Uri             = $Url
        Headers         = $Headers
        TimeoutSec      = $TimeoutSec
        UseBasicParsing = $true
        UserAgent       = $script:UserAgent
    }
    if ($null -ne $BodyObject) {
        $params.Body = ($BodyObject | ConvertTo-Json -Depth 6 -Compress)
        $params.ContentType = 'application/json; charset=utf-8'
    }
    return Invoke-RestMethod @params
}

function New-DeploymentToken {
    param([Parameter(Mandatory = $true)]$Cfg)
    $url = $Cfg.ApiBaseUrl + '/v1/deployment-tokens'
    [void](Test-UrlAllowed -Url $url -What 'Endpoint de despliegues')
    $headers = @{
        Authorization     = 'Bearer ' + $Cfg.ApiKey
        Accept            = 'application/json'
        'Idempotency-Key' = [Guid]::NewGuid().ToString('N')
    }
    $computerName = $env:COMPUTERNAME
    if ([string]::IsNullOrWhiteSpace($computerName)) {
        $computerName = [Environment]::MachineName
    }
    $body = [ordered]@{
        profileId        = $Cfg.ProfileId
        mode             = $Cfg.Mode
        computerName     = $computerName
        bootstrapVersion = $script:BootstrapVersion
    }
    Write-Log 'INFO' "Solicitando token de despliegue para el perfil '$($Cfg.ProfileId)' (modo $($Cfg.Mode)) en $(Get-SafeUrl $url)"
    try {
        $response = Invoke-ApiJson -Method 'Post' -Url $url -Headers $headers -BodyObject $body -TimeoutSec $Cfg.ApiTimeoutSec
    } catch {
        throw "La API rechazo o no respondio al crear el despliegue: $($_.Exception.Message)"
    }
    $deploymentTokenId = [string](Get-Prop $response 'deploymentTokenId')
    $token = [string](Get-Prop $response 'token')
    if ([string]::IsNullOrWhiteSpace($deploymentTokenId) -or
        [string]::IsNullOrWhiteSpace($token)) {
        throw 'Respuesta de la API incompleta: faltan deploymentTokenId o token.'
    }
    $script:SecretsToRedact.Add($token)
    # DeploymentId definitivo llega dentro del manifiesto firmado; hasta
    # entonces se usa el id del token solo para nombrar la carpeta temporal.
    return [ordered]@{
        DeploymentId      = $deploymentTokenId
        DeploymentTokenId = $deploymentTokenId
        Token             = $token
        ResultToken       = ''
        ExpiresAtUtc      = [string](Get-Prop $response 'expiresAt')
    }
}

function Get-SignedManifest {
    param(
        [Parameter(Mandatory = $true)]$Cfg,
        [Parameter(Mandatory = $true)]$Deployment,
        [Parameter(Mandatory = $true)][string]$WorkDir
    )
    $manifestPath = Join-Path $WorkDir 'manifest.json'
    $url = $Cfg.ApiBaseUrl + '/v1/manifests/redeem'
    [void](Test-UrlAllowed -Url $url -What 'Endpoint de manifiesto')
    $headers = @{
        Accept = 'application/json'
    }
    Write-Log 'INFO' "Canjeando token de un solo uso por manifiesto firmado en $(Get-SafeUrl $url)"
    $response = $null
    try {
        $response = Invoke-ApiJson -Method 'Post' -Url $url -Headers $headers `
            -BodyObject ([ordered]@{ token = $Deployment.Token }) -TimeoutSec $Cfg.ApiTimeoutSec
    } catch {
        throw "No se pudo descargar el manifiesto: $($_.Exception.Message)"
    }
    $envelope = Get-Prop $response 'envelope'
    $resultToken = [string](Get-Prop $response 'resultToken')
    if ($null -eq $envelope -or [string]::IsNullOrWhiteSpace($resultToken)) {
        throw 'Respuesta de manifiesto incompleta: faltan envelope o resultToken.'
    }
    $Deployment.ResultToken = $resultToken
    $script:SecretsToRedact.Add($resultToken)
    # Guardar solo el sobre firmado (sin resultToken) para auditoria temporal.
    [IO.File]::WriteAllText($manifestPath, ($envelope | ConvertTo-Json -Depth 6), [Text.Encoding]::UTF8)

    $algorithm = [string](Get-Prop $envelope 'algorithm')
    $keyId = [string](Get-Prop $envelope 'keyId')
    $payloadB64 = [string](Get-Prop $envelope 'payload')
    $signatureB64 = [string](Get-Prop $envelope 'signature')
    if ($algorithm -ne 'ES256') {
        throw "Algoritmo de firma no admitido: '$algorithm' (solo ES256 / ECDSA P-256 + SHA-256)."
    }
    if ([string]::IsNullOrWhiteSpace($payloadB64) -or [string]::IsNullOrWhiteSpace($signatureB64)) {
        throw 'Sobre del manifiesto incompleto: faltan payload o signature.'
    }
    if (-not [string]::IsNullOrWhiteSpace($Cfg.ManifestKeyId) -and $keyId -ne $Cfg.ManifestKeyId) {
        throw "keyId del manifiesto ('$keyId') no coincide con el esperado. Posible rotacion no aprobada o manifiesto de otro entorno."
    }

    $payloadBytes = $null
    $signatureBytes = $null
    try {
        $payloadBytes = [Convert]::FromBase64String($payloadB64)
        $signatureBytes = [Convert]::FromBase64String($signatureB64)
    } catch {
        throw 'payload/signature del manifiesto no son base64 valido.'
    }

    # Verificacion de firma: fail-closed. Si el runtime no puede verificar o
    # la firma no valida, se aborta aqui y NO se descarga ni ejecuta el motor.
    $valid = $false
    try {
        $valid = Test-ManifestSignature -PayloadBytes $payloadBytes `
            -SignatureBytes $signatureBytes -PublicKeyText $Cfg.ManifestPublicKey
    } catch {
        throw "No se pudo verificar la firma ECDSA del manifiesto (fail-closed): $($_.Exception.Message)"
    }
    if (-not $valid) {
        throw 'FIRMA INVALIDA del manifiesto. Se aborta sin descargar ni ejecutar el motor.'
    }
    Write-Log 'INFO' "Firma ECDSA P-256 del manifiesto verificada (keyId='$keyId', clave $($Cfg.PublicKeySource))."

    $payloadText = [Text.Encoding]::UTF8.GetString($payloadBytes)
    $manifest = $null
    try {
        $manifest = $payloadText | ConvertFrom-Json
    } catch {
        throw 'El payload firmado del manifiesto no es JSON valido.'
    }
    $manifestDeploymentId = [string](Get-Prop $manifest 'deploymentId')
    if ([string]::IsNullOrWhiteSpace($manifestDeploymentId)) {
        throw 'El manifiesto firmado no trae deploymentId.'
    }
    $Deployment.DeploymentId = $manifestDeploymentId
    return $manifest
}

function Test-ManifestContent {
    param(
        [Parameter(Mandatory = $true)]$Cfg,
        [Parameter(Mandatory = $true)]$Manifest
    )
    $profileId = [string](Get-Prop $Manifest 'profileId')
    if ($profileId -ne $Cfg.ProfileId) {
        throw "El manifiesto es para el perfil '$profileId' y se pidio '$($Cfg.ProfileId)'. Se aborta."
    }
    $engineVersion = [string](Get-Prop $Manifest 'engineVersion')
    if ($engineVersion -notmatch '^[0-9A-Za-z][0-9A-Za-z._+-]{0,63}$') {
        throw "engineVersion no valida en el manifiesto: '$engineVersion'"
    }

    # Vigencia con 5 minutos de tolerancia por desviacion de reloj.
    $now = [DateTimeOffset]::UtcNow
    $expiresRaw = [string](Get-Prop $Manifest 'expiresAtUtc')
    if (-not [string]::IsNullOrWhiteSpace($expiresRaw)) {
        $expires = [DateTimeOffset]::MinValue
        if (-not [DateTimeOffset]::TryParse($expiresRaw, [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$expires)) {
            throw "expiresAtUtc del manifiesto no parseable: '$expiresRaw'"
        }
        if ($now -gt $expires.AddMinutes(5)) {
            throw "Manifiesto caducado el $expiresRaw (revisa tambien el reloj del equipo)."
        }
    } else {
        throw 'El manifiesto no trae expiresAtUtc: se rechaza por seguridad.'
    }

    $artifacts = Get-Prop $Manifest 'artifacts'
    if ($null -eq $artifacts -or @($artifacts).Count -eq 0) {
        throw 'El manifiesto no lista artefactos.'
    }

    $stagingCount = 0
    $profileCount = 0
    foreach ($artifact in @($artifacts)) {
        $name = [string](Get-Prop $artifact 'name')
        $kind = [string](Get-Prop $artifact 'kind')
        $url = [string](Get-Prop $artifact 'url')
        $sha256 = [string](Get-Prop $artifact 'sha256')

        # Nombre seguro: sin rutas ni traversal. El manifiesto NUNCA decide
        # rutas fuera de la carpeta de trabajo ni argumentos de ejecucion.
        if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$' -or $name -match '\.\.') {
            throw "Nombre de artefacto no seguro en el manifiesto: '$name'"
        }
        if ($sha256 -notmatch '^[0-9a-fA-F]{64}$') {
            throw "SHA-256 no valido para el artefacto '$name'."
        }
        if ([string]::IsNullOrWhiteSpace($url)) {
            throw "Artefacto '$name' sin URL."
        }
        switch ($kind) {
            'staging' {
                $stagingCount++
                if ($name -notmatch '(?i)\.exe$') { throw "El artefacto staging debe ser .exe: '$name'" }
            }
            'profile' {
                $profileCount++
                if ($name -notmatch '(?i)\.json$') { throw "El artefacto profile debe ser .json: '$name'" }
            }
            'pack' {
                if ($name -notmatch '(?i)\.(zip|wim|esd|cab)$') {
                    throw "Extension de pack no admitida: '$name' (zip/wim/esd/cab)"
                }
            }
            default {
                throw "Tipo de artefacto no admitido: '$kind' (staging/profile/pack). El bootstrap no descarga ni ejecuta nada mas."
            }
        }
    }
    if ($stagingCount -ne 1) { throw "El manifiesto debe traer exactamente un artefacto staging (trae $stagingCount)." }
    if ($profileCount -gt 1) { throw "El manifiesto trae mas de un artefacto profile ($profileCount)." }
    if ($profileCount -eq 0) {
        $profileNode = Get-Prop $Manifest 'profile'
        if ($null -eq $profileNode -or $null -eq (Get-Prop $profileNode 'config')) {
            throw 'El manifiesto no trae artefacto profile ni profile.config firmado.'
        }
    }

    return $engineVersion
}

function Get-Artifacts {
    param(
        [Parameter(Mandatory = $true)]$Cfg,
        [Parameter(Mandatory = $true)]$Deployment,
        [Parameter(Mandatory = $true)]$Manifest,
        [Parameter(Mandatory = $true)][string]$WorkDir
    )
    $artifacts = @(Get-Prop $Manifest 'artifacts')

    # Prechequeo de espacio si el manifiesto declara tamanos.
    $totalBytes = [int64]0
    foreach ($artifact in $artifacts) {
        $size = Get-Prop $artifact 'size'
        if ($null -ne $size) { $totalBytes += [int64]$size }
    }
    if ($totalBytes -gt 0) {
        try {
            $root = [IO.Path]::GetPathRoot($WorkDir)
            $drive = New-Object IO.DriveInfo($root)
            $needed = $totalBytes + 500MB
            if ($drive.AvailableFreeSpace -lt $needed) {
                throw ("Espacio insuficiente en {0}: libres {1:N0} bytes, necesarios ~{2:N0}." -f $root, $drive.AvailableFreeSpace, $needed)
            }
        } catch [System.Management.Automation.RuntimeException] {
            throw
        } catch {
            Write-Log 'WARN' "No se pudo comprobar el espacio libre: $($_.Exception.Message)"
        }
    }

    # Las URL de artefactos deben ser firmadas de corta duracion o publicas;
    # nunca se envia el token de despliegue al host de almacenamiento.
    $headers = @{}
    $downloaded = @{}
    foreach ($artifact in $artifacts) {
        $name = [string](Get-Prop $artifact 'name')
        $kind = [string](Get-Prop $artifact 'kind')
        $url = [string](Get-Prop $artifact 'url')
        $expectedSha = ([string](Get-Prop $artifact 'sha256')).ToLowerInvariant()
        $expectedSize = Get-Prop $artifact 'size'

        if ($url -notmatch '^https?://') {
            $url = $Cfg.ApiBaseUrl + '/' + $url.TrimStart('/')
        }
        [void](Test-UrlAllowed -Url $url -What "URL del artefacto '$name'")

        $dest = Join-Path $WorkDir $name
        Write-Log 'INFO' "Descargando artefacto '$name' ($kind) desde $(Get-SafeUrl $url)"
        try {
            Invoke-WebRequest -Uri $url -Headers $headers -OutFile $dest `
                -TimeoutSec $Cfg.DownloadTimeoutSec -UseBasicParsing -UserAgent $script:UserAgent
        } catch {
            throw "Fallo descargando '$name': $($_.Exception.Message)"
        }

        $fileInfo = Get-Item -LiteralPath $dest
        if ($null -ne $expectedSize -and $fileInfo.Length -ne [int64]$expectedSize) {
            Remove-Item -LiteralPath $dest -Force -ErrorAction SilentlyContinue
            throw "Tamano incorrecto en '$name': $($fileInfo.Length) bytes, esperados $expectedSize. Fichero borrado."
        }
        $actualSha = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actualSha -ne $expectedSha) {
            Remove-Item -LiteralPath $dest -Force -ErrorAction SilentlyContinue
            throw "SHA-256 NO COINCIDE en '$name'. Fichero borrado, no se ejecuta nada."
        }
        Write-Log 'INFO' "Artefacto '$name' verificado (SHA-256 OK, $($fileInfo.Length) bytes)."
        $downloaded[$kind + ':' + $name] = $dest
        if ($kind -eq 'staging') { $downloaded['staging'] = $dest }
        if ($kind -eq 'profile') { $downloaded['profile'] = $dest }
    }
    if (-not $downloaded.ContainsKey('profile')) {
        $profileNode = Get-Prop $Manifest 'profile'
        $profileConfig = Get-Prop $profileNode 'config'
        $profilePath = Join-Path $WorkDir 'profile.json'
        [IO.File]::WriteAllText($profilePath, ($profileConfig | ConvertTo-Json -Depth 20), [Text.Encoding]::UTF8)
        $downloaded['profile'] = $profilePath
        Write-Log 'INFO' 'Perfil materializado desde profile.config del manifiesto firmado.'
    }
    return $downloaded
}

# ---------------------------------------------------------------------------
# Ejecucion del staging compilado
# ---------------------------------------------------------------------------
function Invoke-Staging {
    param(
        [Parameter(Mandatory = $true)]$Cfg,
        [Parameter(Mandatory = $true)]$Deployment,
        [Parameter(Mandatory = $true)][string]$StagingExe,
        [Parameter(Mandatory = $true)][string]$ProfilePath,
        [Parameter(Mandatory = $true)][string]$WorkDir,
        [Parameter(Mandatory = $true)][string]$StagingLog
    )
    # Argumentos fijos y seguros segun el contrato del motor compilado.
    # El manifiesto no puede inyectar argumentos ni comandos alternativos.
    $modeFlag = '--dry-run'
    if ($Cfg.Mode -eq 'Execute') { $modeFlag = '--execute' }
    foreach ($path in @($StagingExe, $ProfilePath, $StagingLog)) {
        if ($path -match '"') { throw "Ruta con comillas no admitida: $path" }
    }
    $arguments = '{0} --profile "{1}" --log "{2}"' -f $modeFlag, $ProfilePath, $StagingLog

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $StagingExe
    $psi.Arguments = $arguments
    $psi.WorkingDirectory = $WorkDir
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    # El token solo viaja por entorno del proceso hijo (no visible en la
    # linea de comandos, no escrito a disco por el bootstrap).
    $psi.EnvironmentVariables['ZD_RESULT_TOKEN'] = $Deployment.ResultToken
    $psi.EnvironmentVariables['ZD_DEPLOYMENT_ID'] = $Deployment.DeploymentId
    $psi.EnvironmentVariables['ZD_API_BASE_URL'] = $Cfg.ApiBaseUrl
    $psi.EnvironmentVariables['ZD_PROFILE_ID'] = $Cfg.ProfileId
    $psi.EnvironmentVariables['ZD_MODE'] = $Cfg.Mode

    Write-Log 'INFO' "Ejecutando staging compilado en modo $($Cfg.Mode): $([IO.Path]::GetFileName($StagingExe)) $modeFlag --profile <perfil> --log <log>"
    if ($Cfg.Mode -eq 'DryRun') {
        Write-Log 'INFO' 'DryRun: el staging no debe hacer cambios destructivos; el bootstrap tampoco formatea ni reinicia.'
    }

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $psi
    $started = [DateTime]::UtcNow
    [void]$process.Start()
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()

    $timeoutMs = [int]($Cfg.StagingTimeoutSec * 1000)
    $finished = $process.WaitForExit($timeoutMs)
    $timedOut = $false
    if (-not $finished) {
        $timedOut = $true
        Write-Log 'ERROR' "Timeout de $($Cfg.StagingTimeoutSec)s ejecutando el staging. Terminando el proceso."
        try { $process.Kill() } catch { }
        [void]$process.WaitForExit(10000)
    }
    $durationSec = [int]([DateTime]::UtcNow - $started).TotalSeconds

    $stdout = ''
    $stderr = ''
    try { $stdout = $stdoutTask.Result } catch { }
    try { $stderr = $stderrTask.Result } catch { }
    foreach ($chunk in @($stdout, $stderr)) {
        if (-not [string]::IsNullOrWhiteSpace($chunk)) {
            foreach ($line in ($chunk -split "`r?`n")) {
                if (-not [string]::IsNullOrWhiteSpace($line)) {
                    Write-Log 'STAGING' $line.Trim()
                }
            }
        }
    }

    $exitCode = $null
    if (-not $timedOut) {
        $exitCode = $process.ExitCode
    }
    $process.Dispose()
    return [ordered]@{
        TimedOut    = $timedOut
        ExitCode    = $exitCode
        DurationSec = $durationSec
    }
}

function Send-DeploymentResult {
    # Best-effort: un fallo al registrar NO enmascara el resultado real.
    param(
        [Parameter(Mandatory = $true)]$Cfg,
        [Parameter(Mandatory = $true)]$Deployment,
        [Parameter(Mandatory = $true)][string]$Status,
        [Parameter(Mandatory = $true)][int]$BootstrapExitCode,
        [AllowNull()]$StagingExitCode,
        [AllowNull()][string]$EngineVersion,
        [AllowNull()][string]$Message
    )
    try {
        $url = '{0}/v1/deployments/{1}/result' -f $Cfg.ApiBaseUrl, [Uri]::EscapeDataString($Deployment.DeploymentId)
        $headers = @{
            Accept = 'application/json'
        }
        if (-not [string]::IsNullOrWhiteSpace([string]$Deployment.ResultToken)) {
            $headers['X-Result-Token'] = [string]$Deployment.ResultToken
        } else {
            $headers['Authorization'] = 'Bearer ' + $Cfg.ApiKey
        }
        $safeMessage = Protect-Text $Message
        if (-not [string]::IsNullOrEmpty($safeMessage) -and $safeMessage.Length -gt 2000) {
            $safeMessage = $safeMessage.Substring(0, 2000)
        }
        $apiStatus = 'failed'
        if ($Status -eq 'succeeded' -or $Status -eq 'success') { $apiStatus = 'success' }
        $body = [ordered]@{
            status            = $apiStatus
            errorCode         = if ($apiStatus -eq 'success') { $null } else { 'bootstrap_' + $BootstrapExitCode }
            message           = $safeMessage
            mode              = $Cfg.Mode
            bootstrapExitCode = $BootstrapExitCode
            stagingExitCode   = $StagingExitCode
            engineVersion     = $EngineVersion
            finishedAtUtc     = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
        }
        [void](Invoke-ApiJson -Method 'Post' -Url $url -Headers $headers -BodyObject $body -TimeoutSec $Cfg.ApiTimeoutSec)
        Write-Log 'INFO' 'Resultado registrado en la API.'
    } catch {
        Write-Log 'WARN' "No se pudo registrar el resultado en la API (no cambia el codigo de salida): $($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------------------
# Flujo principal
# ---------------------------------------------------------------------------
function Invoke-Bootstrap {
    $deployment = $null
    $workDir = $null
    $engineVersion = $null
    $stagingExitCode = $null
    $resultStatus = 'failed'
    $resultMessage = ''
    $exitCode = $script:ExitUnexpected
    $mutex = $null
    $mutexAcquired = $false

    try {
        try {
            $cfg = Get-BootstrapConfig
        } catch {
            Write-Log 'ERROR' "Configuracion invalida: $($_.Exception.Message)"
            return $script:ExitConfig
        }
        $script:Config = $cfg

        # Carpeta de logs (fuera de la carpeta de trabajo que se limpia).
        $logDir = Join-Path $cfg.InstallRoot 'logs'
        [void][IO.Directory]::CreateDirectory($logDir)
        $stamp = [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss')
        $script:LogFile = Join-Path $logDir ("bootstrap-{0}-{1}.log" -f $stamp, $PID)

        Write-Log 'INFO' "ZeroDeploy Bootstrap v$($script:BootstrapVersion) - modo $($cfg.Mode) - perfil '$($cfg.ProfileId)' - API $(Get-SafeUrl $cfg.ApiBaseUrl)"
        Initialize-Tls

        try {
            Test-Config -Cfg $cfg
        } catch {
            Write-Log 'ERROR' $_.Exception.Message
            return $script:ExitConfig
        }
        Write-Log 'INFO' "Configuracion valida. Clave publica del manifiesto: $($cfg.PublicKeySource)."

        if ($ValidateOnly) {
            Write-Log 'INFO' 'ValidateOnly: no se contacta con la API ni se descarga ni ejecuta nada. OK.'
            return $script:ExitOk
        }

        if ($cfg.Mode -eq 'Execute' -and -not (Test-IsElevated)) {
            Write-Log 'ERROR' 'El modo Execute exige administrador/SYSTEM (lo habitual al lanzarlo desde el RMM). Se aborta.'
            return $script:ExitConfig
        }
        if ($cfg.Mode -eq 'DryRun' -and -not (Test-IsElevated)) {
            Write-Log 'WARN' 'DryRun sin privilegios de administrador: algunos prechequeos del staging pueden diferir del modo Execute.'
        }

        # Evitar dos despliegues simultaneos en el mismo equipo.
        try {
            $mutex = New-Object System.Threading.Mutex($false, 'Global\ZeroDeployBootstrap')
            $mutexAcquired = $mutex.WaitOne(0)
            if (-not $mutexAcquired) {
                Write-Log 'ERROR' 'Ya hay otra instancia del bootstrap en curso en este equipo. Se aborta.'
                return $script:ExitUnexpected
            }
        } catch {
            Write-Log 'WARN' "No se pudo crear el mutex de instancia unica (se continua): $($_.Exception.Message)"
        }

        # 1) Token de despliegue de corta duracion.
        try {
            $deployment = New-DeploymentToken -Cfg $cfg
        } catch {
            Write-Log 'ERROR' $_.Exception.Message
            return $script:ExitApi
        }
        Write-Log 'INFO' "Despliegue creado: id=$($deployment.DeploymentId) (token en memoria, no se registra ni se guarda)."

        # Carpeta de trabajo temporal/versionada por despliegue.
        $safeDeployment = ($deployment.DeploymentId -replace '[^A-Za-z0-9._-]', '_')
        if ($safeDeployment.Length -gt 64) { $safeDeployment = $safeDeployment.Substring(0, 64) }
        $workDir = Join-Path $cfg.InstallRoot ("runs\{0}-{1}" -f $stamp, $safeDeployment)
        [void][IO.Directory]::CreateDirectory($workDir)

        # 2) Manifiesto firmado + verificacion ECDSA (fail-closed).
        $manifest = $null
        try {
            $manifest = Get-SignedManifest -Cfg $cfg -Deployment $deployment -WorkDir $workDir
            $engineVersion = Test-ManifestContent -Cfg $cfg -Manifest $manifest
        } catch {
            $msg = $_.Exception.Message
            Write-Log 'ERROR' $msg
            $resultMessage = $msg
            if ($msg -match 'FIRMA|firma|SHA-256|verificar') {
                $exitCode = $script:ExitVerify
            } elseif ($msg -match 'descargar el manifiesto') {
                $exitCode = $script:ExitApi
            } else {
                $exitCode = $script:ExitManifest
            }
            Send-DeploymentResult -Cfg $cfg -Deployment $deployment -Status 'failed' `
                -BootstrapExitCode $exitCode -StagingExitCode $null -EngineVersion $engineVersion -Message $resultMessage
            return $exitCode
        }
        Write-Log 'INFO' "Manifiesto valido: motor v$engineVersion, perfil '$($cfg.ProfileId)'."

        # Mover a carpeta versionada por version de motor (auditoria/rollback).
        $versionDir = Join-Path $cfg.InstallRoot ("versions\{0}\{1}" -f $engineVersion, $safeDeployment)
        [void][IO.Directory]::CreateDirectory($versionDir)
        $manifestInWork = Join-Path $workDir 'manifest.json'
        if (Test-Path -LiteralPath $manifestInWork) {
            Move-Item -LiteralPath $manifestInWork -Destination (Join-Path $versionDir 'manifest.json') -Force
        }
        Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
        $workDir = $versionDir

        # 3) Descarga de artefactos con verificacion SHA-256.
        $downloaded = $null
        try {
            $downloaded = Get-Artifacts -Cfg $cfg -Deployment $deployment -Manifest $manifest -WorkDir $workDir
        } catch {
            $msg = $_.Exception.Message
            Write-Log 'ERROR' $msg
            $resultMessage = $msg
            if ($msg -match 'SHA-256|Tamano incorrecto') {
                $exitCode = $script:ExitVerify
            } else {
                $exitCode = $script:ExitDownload
            }
            Send-DeploymentResult -Cfg $cfg -Deployment $deployment -Status 'failed' `
                -BootstrapExitCode $exitCode -StagingExitCode $null -EngineVersion $engineVersion -Message $resultMessage
            return $exitCode
        }

        # 4) Ejecutar el staging compilado (el bootstrap no formatea ni reinicia).
        $stagingLog = Join-Path $logDir ("staging-{0}-{1}.log" -f $stamp, $safeDeployment)
        $stagingResult = Invoke-Staging -Cfg $cfg -Deployment $deployment `
            -StagingExe $downloaded['staging'] -ProfilePath $downloaded['profile'] `
            -WorkDir $workDir -StagingLog $stagingLog
        $stagingExitCode = $stagingResult.ExitCode

        if ($stagingResult.TimedOut) {
            $exitCode = $script:ExitTimeout
            $resultStatus = 'timeout'
            $resultMessage = "Timeout del staging tras $($cfg.StagingTimeoutSec)s."
            Write-Log 'ERROR' $resultMessage
        } elseif ($stagingExitCode -eq 0) {
            $exitCode = $script:ExitOk
            $resultStatus = 'succeeded'
            $resultMessage = "Staging OK en modo $($cfg.Mode) ($($stagingResult.DurationSec)s)."
            Write-Log 'INFO' $resultMessage
        } else {
            $exitCode = $script:ExitStaging
            $resultStatus = 'failed'
            $resultMessage = "El staging devolvio el codigo $stagingExitCode en modo $($cfg.Mode). Revisa el log del staging."
            Write-Log 'ERROR' $resultMessage
        }

        Send-DeploymentResult -Cfg $cfg -Deployment $deployment -Status $resultStatus `
            -BootstrapExitCode $exitCode -StagingExitCode $stagingExitCode `
            -EngineVersion $engineVersion -Message $resultMessage
        return $exitCode
    } catch {
        Write-Log 'ERROR' "Error inesperado del bootstrap: $($_.Exception.Message)"
        if ($null -ne $deployment -and $null -ne $script:Config) {
            Send-DeploymentResult -Cfg $script:Config -Deployment $deployment -Status 'failed' `
                -BootstrapExitCode $script:ExitUnexpected -StagingExitCode $stagingExitCode `
                -EngineVersion $engineVersion -Message $_.Exception.Message
        }
        return $script:ExitUnexpected
    } finally {
        # Limpieza: token solo existia en memoria; perfil y manifiesto se
        # borran siempre salvo -KeepArtifacts (laboratorio). En DryRun se
        # borra toda la carpeta de trabajo; en Execute se conserva el motor
        # versionado para auditoria/rollback, sin datos del perfil.
        try {
            if (-not [string]::IsNullOrEmpty($workDir) -and (Test-Path -LiteralPath $workDir)) {
                if ($KeepArtifacts) {
                    Write-Log 'WARN' "KeepArtifacts: se conserva $workDir (puede contener el perfil del cliente; solo laboratorio)."
                } elseif ($null -ne $script:Config -and $script:Config.Mode -eq 'Execute') {
                    foreach ($sensitive in @('manifest.json')) {
                        $p = Join-Path $workDir $sensitive
                        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue }
                    }
                    Get-ChildItem -LiteralPath $workDir -Filter '*.json' -File -ErrorAction SilentlyContinue |
                        Remove-Item -Force -ErrorAction SilentlyContinue
                    Write-Log 'INFO' "Limpieza: perfil y manifiesto borrados; motor versionado conservado en $workDir"
                } else {
                    Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
                    Write-Log 'INFO' 'Limpieza: carpeta de trabajo de DryRun borrada.'
                }
            }
        } catch {
            Write-Log 'WARN' "Limpieza incompleta de la carpeta de trabajo: $($_.Exception.Message)"
        }
        if ($null -ne $deployment) { $deployment.Token = ''; $deployment.ResultToken = '' }
        $script:SecretsToRedact.Clear()
        if ($null -ne $mutex) {
            try {
                if ($mutexAcquired) { $mutex.ReleaseMutex() }
            } catch { }
            $mutex.Dispose()
        }
    }
}

$finalExitCode = Invoke-Bootstrap
Write-Host ('[bootstrap] Codigo de salida: {0}' -f $finalExitCode)
exit $finalExitCode
