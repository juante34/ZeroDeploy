<#
.SYNOPSIS
    Licencia comercial Pro para WinPE: entitlement JWT ES256, reserva online
    de despliegue, tokens preemitidos offline y gracia offline de taller.

    Este archivo debe viajar DENTRO de boot.wim
    (X:\Windows\System32\ZeroDeploy\ZeroDeploy-Licensing.ps1), nunca como
    codigo de confianza en el pendrive: un USB editable no puede fijar sus
    propias claves ni su propio endpoint. Apply-ZeroDeployImage.ps1 solo lo
    carga desde boot.wim en WinPE.

    Contrato implementado (lado WinPE):
    - entitlement.jwt en _DeployStage: entitlement USB (scope=usb) JWT
      ES256, header typ=zd-entitlement y kid; claims plan
      (pro-tech/pro-msp), features/modos unificados
      (workshop/supplier/enduser), limits y deviceBinding
      {profileHash, usbIdHash, mode}, iat/exp con vida maxima 72 h.
      profileHash = SHA256 de los bytes exactos de usb-profile.json
      (unica fuente: Builder, Sync/Create y este WinPE).
    - POST /v1/deployments/reserve con Authorization: Bearer <entitlement>
      e Idempotency-Key estable por intento; cuerpo
      {profileHash, usbIdHash, targetSerialHash, mode}. Devuelve
      deploymentToken: JWT ES256 typ=zd-deployment, vida maxima 15 min,
      un solo uso, ligado a licencia/perfil/USB/equipo/modo/deploymentId/
      nonce/jti. El servidor es la autoridad: un clon del USB no multiplica
      despliegues online porque cada reserva consume en servidor.
    - POST /v1/deployments/complete con Bearer <deploymentToken>, la misma
      Idempotency-Key y {deploymentId, nonce, result, profileHash,
      usbIdHash, targetSerialHash, mode}. Es reconciliacion best-effort:
      nunca bloquea un despliegue ya hecho ni se registra el token.
    - offline-deployment-tokens.json en _DeployStage: tokens preemitidos
      zd-deployment de vida maxima 72 h ligados a perfil/USB/modo y a la
      serie del equipo si se conocia al emitirlos. Limite conocido: si el
      USB se clona ANTES de usar un token preemitido, cada clon lleva una
      copia valida y el anti-replay local no ve a los demas clones. Las
      mitigaciones son ligar a serie del equipo (preferido), ligar al
      usbIdHash del pendrive fisico, caducidad corta (<=72 h) y reconciliar
      el jti/deploymentId al completar; sin serie conocida el riesgo de
      clon previo al uso no se puede eliminar offline.
    - Taller Pro offline: solo gracia firmada dentro del entitlement USB
      workshop (limits.offlineGrace), con topes duros en WinPE de 3
      despliegues y ventana de 72 h, contador local y aviso. Proveedor/usuario Pro sin
      red exigen token preemitido valido; sin el, se aborta sin consumir
      contador local y sin borrar.
    - Free taller (maximo 10) sigue con contador local. pro-lab es solo
      laboratorio: exige marca dentro de boot.wim y no es valido como
      comercial.

    Hashes (SHA-256 hex en minusculas):
    - profileHash: bytes exactos de usb-profile.json.
    - usbIdHash: "zerodeploy-usb-id-v1:serial:<serie USB normalizada>" si
      el pendrive tiene serie; si no,
      "zerodeploy-usb-id-v1:volume:<volumeUniqueId en minusculas>".
    - targetSerialHash: "zerodeploy-target-serial-v1:bios:<serie BIOS>",
      con respaldo "uuid:<UUID>" o "disk:<serie disco destino>" solo si no
      hay serie BIOS valida. Los tokens preemitidos con serie conocida
      deben usar la serie BIOS.

    Claves y endpoint: placeholders sustituibles abajo; en produccion
    Build-WinPE.ps1 fija entitlement-public-keys.json (JWK EC P-256 por
    kid) y licensing-config.json dentro de boot.wim. Con placeholder o sin
    clave para el kid, Pro comercial falla cerrado.
#>

# --- Placeholders sustituibles (fail-closed comercial si quedan asi) ---
$script:ZDEntitlementPublicKeys = @{
    "REPLACE_WITH_PRODUCTION_KID" = @{
        x = "REPLACE_WITH_BASE64URL_X_COORDINATE"
        y = "REPLACE_WITH_BASE64URL_Y_COORDINATE"
    }
}
$script:ZDLicensingApiBaseUrl = "https://REPLACE_WITH_LICENSE_API_HOST"
$script:ZDLicensingIssuer = ""
$script:ZDLicensingAudience = ""

$script:ZDClockSkewSeconds = 120
$script:ZDMaxEntitlementLifetimeSeconds = 72 * 3600
$script:ZDMaxOnlineDeploymentLifetimeSeconds = 15 * 60
$script:ZDMaxPreissuedLifetimeSeconds = 72 * 3600
$script:ZDMaxOfflineGraceDeployments = 3
$script:ZDMaxOfflineGraceWindowHours = 72
$script:ZDPinnedLicensingConfig = $null
$script:ZDVerifiedJwtCache = @{}
$script:ZDDeploymentAuthorization = $null
$script:ZDGraceReserved = $false

function Get-ZDPinnedDir {
    # En WinPE solo boot.wim (X:). Fuera de WinPE (desarrollo) se admite la
    # carpeta del modulo; en un USB comercial nunca se lee confianza del
    # _DeployStage.
    if ($env:SystemDrive -eq "X:") { return "X:\Windows\System32\ZeroDeploy" }
    return $PSScriptRoot
}

function Test-ZDProLabAllowed {
    # La marca de laboratorio vive en boot.wim, no en el USB: un perfil
    # pro-lab autoactivado no entra en una build comercial.
    return (Test-Path (Join-Path (Get-ZDPinnedDir) "allow-pro-lab.txt"))
}

function Get-ZDProperty {
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($prop) { return $prop.Value }
    return $Default
}

function Set-ZDProperty {
    param($Object, [string]$Name, $Value)
    if ($Object -is [System.Collections.IDictionary]) {
        $Object[$Name] = $Value
        return
    }
    if ($Object.PSObject.Properties[$Name]) {
        $Object.$Name = $Value
    } else {
        $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value
    }
}

function Get-ZDStringClaim {
    param($Object, [string[]]$Names)
    foreach ($name in $Names) {
        $value = Get-ZDProperty $Object $name $null
        if ($null -ne $value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
            return ([string]$value).Trim()
        }
    }
    return ""
}

function Get-ZDStringArrayClaim {
    param($Object, [string]$Name)
    $value = Get-ZDProperty $Object $Name $null
    $result = @()
    if ($null -eq $value) { return ,$result }
    if ($value -is [string]) {
        if (-not [string]::IsNullOrWhiteSpace($value)) { $result = @($value.Trim()) }
        return ,$result
    }
    foreach ($item in @($value)) {
        if ($null -ne $item -and -not [string]::IsNullOrWhiteSpace([string]$item)) {
            $result += ([string]$item).Trim()
        }
    }
    return ,$result
}

function ConvertFrom-ZDBase64UrlBytes {
    param([string]$Value, [string]$What = "valor")
    if ([string]::IsNullOrWhiteSpace($Value) -or $Value -notmatch '^[A-Za-z0-9_-]+={0,2}$') {
        throw "Licencia Pro no valida: $What no es base64url. No se ha borrado nada."
    }
    $padded = $Value.TrimEnd('=').Replace('-', '+').Replace('_', '/')
    switch ($padded.Length % 4) {
        2 { $padded += "==" }
        3 { $padded += "=" }
        1 { throw "Licencia Pro no valida: $What tiene longitud base64url imposible. No se ha borrado nada." }
    }
    try { $bytes = [Convert]::FromBase64String($padded) }
    catch { throw "Licencia Pro no valida: $What no se puede decodificar. No se ha borrado nada." }
    return ,$bytes
}

function Get-ZDSha256HexFromBytes {
    param([byte[]]$Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $hash = $sha.ComputeHash($Bytes) } finally { $sha.Dispose() }
    return ([BitConverter]::ToString($hash)).Replace("-", "").ToLowerInvariant()
}

function Get-ZDSha256Hex {
    param([string]$Value)
    return (Get-ZDSha256HexFromBytes ([System.Text.Encoding]::UTF8.GetBytes([string]$Value)))
}

function Test-ZDFixedTimeEquals {
    param([string]$A, [string]$B)
    if ($null -eq $A -or $null -eq $B -or $A.Length -ne $B.Length) { return $false }
    $diff = 0
    for ($i = 0; $i -lt $A.Length; $i++) {
        $diff = $diff -bor ([int][char]$A[$i] -bxor [int][char]$B[$i])
    }
    return ($diff -eq 0)
}

function Test-ZDHashClaim {
    param([string]$Value)
    return ($Value -match '^[0-9a-fA-F]{64}$')
}

function ConvertTo-ZDNormalizedSerial {
    param([string]$Serial)
    if ([string]::IsNullOrWhiteSpace($Serial)) { return "" }
    $normalized = ($Serial.Trim() -replace '\s+', ' ').ToUpperInvariant()
    $placeholders = @("TO BE FILLED BY O.E.M.", "DEFAULT STRING", "NONE", "N/A",
        "NOT APPLICABLE", "SYSTEM SERIAL NUMBER", "0", "00000000", "UNKNOWN")
    if ($placeholders -contains $normalized) { return "" }
    return $normalized
}

function Get-ZDUsbIdHash {
    param([string]$DiskSerial, [string]$VolumeUniqueId)
    $serial = ConvertTo-ZDNormalizedSerial $DiskSerial
    if ($serial) { return (Get-ZDSha256Hex "zerodeploy-usb-id-v1:serial:$serial") }
    if (-not [string]::IsNullOrWhiteSpace($VolumeUniqueId)) {
        $volume = $VolumeUniqueId.Trim().ToLowerInvariant()
        return (Get-ZDSha256Hex "zerodeploy-usb-id-v1:volume:$volume")
    }
    throw "No se puede identificar el pendrive (sin serie ni identificador de volumen) para ligar la licencia Pro. No se ha borrado nada."
}

function Get-ZDTargetIdentity {
    param($TargetDisk)
    $biosSerial = ""
    try {
        $bios = Get-CimInstance Win32_BIOS -ErrorAction Stop
        $biosSerial = ConvertTo-ZDNormalizedSerial ([string]$bios.SerialNumber)
    } catch { }
    if ($biosSerial) {
        return [PSCustomObject]@{
            Source = "bios"
            SerialHash = (Get-ZDSha256Hex "zerodeploy-target-serial-v1:bios:$biosSerial")
        }
    }
    $uuid = ""
    try {
        $product = Get-CimInstance Win32_ComputerSystemProduct -ErrorAction Stop
        $uuid = ConvertTo-ZDNormalizedSerial ([string]$product.UUID)
        if ($uuid -match '^[0F-]+$') { $uuid = "" }
    } catch { }
    if ($uuid) {
        return [PSCustomObject]@{
            Source = "uuid"
            SerialHash = (Get-ZDSha256Hex "zerodeploy-target-serial-v1:uuid:$uuid")
        }
    }
    $diskSerial = ""
    if ($TargetDisk) { $diskSerial = ConvertTo-ZDNormalizedSerial ([string]$TargetDisk.SerialNumber) }
    if ($diskSerial) {
        return [PSCustomObject]@{
            Source = "disk"
            SerialHash = (Get-ZDSha256Hex "zerodeploy-target-serial-v1:disk:$diskSerial")
        }
    }
    throw "No se puede identificar el equipo destino (sin serie BIOS, UUID ni serie de disco) para reservar el despliegue Pro. No se ha borrado nada."
}

function Get-ZDPinnedLicensingConfig {
    if ($script:ZDPinnedLicensingConfig) { return $script:ZDPinnedLicensingConfig }
    $keys = @{}
    foreach ($kid in @($script:ZDEntitlementPublicKeys.Keys)) {
        $keys[$kid] = $script:ZDEntitlementPublicKeys[$kid]
    }
    $apiBaseUrl = $script:ZDLicensingApiBaseUrl
    $issuer = $script:ZDLicensingIssuer
    $audience = $script:ZDLicensingAudience
    $pinnedDir = Get-ZDPinnedDir

    $keysPath = Join-Path $pinnedDir "entitlement-public-keys.json"
    if (Test-Path $keysPath) {
        try { $keysDoc = Get-Content $keysPath -Raw | ConvertFrom-Json }
        catch { throw "La configuracion de claves de licencia fijada en WinPE esta danada. No se ha borrado nada." }
        $entries = @()
        $listed = Get-ZDProperty $keysDoc "keys" $null
        if ($listed) { $entries = @($listed) }
        elseif ($keysDoc -is [System.Array]) { $entries = @($keysDoc) }
        else {
            foreach ($prop in @($keysDoc.PSObject.Properties)) {
                $entries += [PSCustomObject]@{
                    kid = $prop.Name
                    x = Get-ZDProperty $prop.Value "x" ""
                    y = Get-ZDProperty $prop.Value "y" ""
                }
            }
        }
        foreach ($entry in $entries) {
            $kid = Get-ZDStringClaim $entry @("kid")
            $x = Get-ZDStringClaim $entry @("x")
            $y = Get-ZDStringClaim $entry @("y")
            $kty = Get-ZDStringClaim $entry @("kty")
            $crv = Get-ZDStringClaim $entry @("crv")
            if (-not $kid -or -not $x -or -not $y -or
                ($kty -and $kty -ne "EC") -or ($crv -and $crv -ne "P-256")) {
                throw "La configuracion de claves de licencia fijada en WinPE no es EC P-256 valida. No se ha borrado nada."
            }
            $keys[$kid] = @{ x = $x; y = $y }
        }
    }

    $configPath = Join-Path $pinnedDir "licensing-config.json"
    if (Test-Path $configPath) {
        try { $configDoc = Get-Content $configPath -Raw | ConvertFrom-Json }
        catch { throw "La configuracion de licencia fijada en WinPE esta danada. No se ha borrado nada." }
        $configuredUrl = Get-ZDStringClaim $configDoc @("apiBaseUrl", "api_base_url")
        if ($configuredUrl) { $apiBaseUrl = $configuredUrl }
        $configuredIssuer = Get-ZDStringClaim $configDoc @("issuer", "iss")
        if ($configuredIssuer) { $issuer = $configuredIssuer }
        $configuredAudience = Get-ZDStringClaim $configDoc @("audience", "aud")
        if ($configuredAudience) { $audience = $configuredAudience }
    }

    $apiConfigured = $false
    if (-not [string]::IsNullOrWhiteSpace($apiBaseUrl) -and
        $apiBaseUrl -notmatch 'REPLACE_WITH') {
        $uri = $null
        if (-not [Uri]::TryCreate($apiBaseUrl, [UriKind]::Absolute, [ref]$uri) -or
            $uri.Scheme -ne "https" -or $uri.UserInfo -or $uri.Query -or $uri.Fragment -or
            $uri.Host -match '(?i)(^|\.)(invalid|example|localhost)$') {
            throw "El endpoint de licencia fijado en WinPE no es una URL https valida. No se ha borrado nada."
        }
        $apiBaseUrl = $apiBaseUrl.TrimEnd('/')
        $apiConfigured = $true
    }

    $script:ZDPinnedLicensingConfig = [PSCustomObject]@{
        Keys = $keys
        ApiBaseUrl = $apiBaseUrl
        ApiConfigured = $apiConfigured
        Issuer = $issuer
        Audience = $audience
    }
    return $script:ZDPinnedLicensingConfig
}

# --- Verificacion ECDSA P-256 (ES256) sin depender de CNG en WinPE ---
# Aritmetica BigInteger de .NET Framework; la firma JWS es r||s (64 bytes)
# y el resumen es SHA-256 del signing input ASCII header.payload.
function Initialize-ZDBigInteger {
    if (-not ("System.Numerics.BigInteger" -as [type])) {
        Add-Type -AssemblyName System.Numerics -ErrorAction Stop
    }
}

function ConvertFrom-ZDHexBigInteger {
    param([string]$Hex)
    Initialize-ZDBigInteger
    return [System.Numerics.BigInteger]::Parse("0" + $Hex,
        [System.Globalization.NumberStyles]::AllowHexSpecifier,
        [System.Globalization.CultureInfo]::InvariantCulture)
}

function ConvertTo-ZDBigIntegerUnsigned {
    param([byte[]]$Bytes)
    Initialize-ZDBigInteger
    $little = New-Object byte[] ($Bytes.Length + 1)
    for ($i = 0; $i -lt $Bytes.Length; $i++) {
        $little[$i] = $Bytes[$Bytes.Length - 1 - $i]
    }
    $little[$Bytes.Length] = 0
    return (New-Object System.Numerics.BigInteger(,$little))
}

function Get-ZDMod {
    param($Value, $Modulus)
    $result = [System.Numerics.BigInteger]::Remainder($Value, $Modulus)
    if ([System.Numerics.BigInteger]::Compare($result,
            [System.Numerics.BigInteger]::Zero) -lt 0) {
        $result = [System.Numerics.BigInteger]::Add($result, $Modulus)
    }
    return $result
}

function Get-ZDFieldInverse {
    param($Value, $Prime)
    # p y n de P-256 son primos: inverso por Fermat con ModPow nativo.
    $exponent = [System.Numerics.BigInteger]::Subtract($Prime,
        [System.Numerics.BigInteger]::new(2))
    return [System.Numerics.BigInteger]::ModPow((Get-ZDMod $Value $Prime),
        $exponent, $Prime)
}

function Add-ZDP256Point {
    param($P, $Q, $Curve)
    if ($P.Infinity) { return $Q }
    if ($Q.Infinity) { return $P }
    $prime = $Curve.P
    $sameX = ([System.Numerics.BigInteger]::Compare($P.X, $Q.X) -eq 0)
    if ($sameX) {
        $sumY = Get-ZDMod ([System.Numerics.BigInteger]::Add($P.Y, $Q.Y)) $prime
        if ([System.Numerics.BigInteger]::Compare($sumY,
                [System.Numerics.BigInteger]::Zero) -eq 0) {
            return @{ X = $null; Y = $null; Infinity = $true }
        }
        # Duplicado: lambda = (3*x^2 + a) / (2*y)
        $xSquared = [System.Numerics.BigInteger]::Multiply($P.X, $P.X)
        $numerator = [System.Numerics.BigInteger]::Add(
            [System.Numerics.BigInteger]::Multiply(
                [System.Numerics.BigInteger]::new(3), $xSquared), $Curve.A)
        $denominator = [System.Numerics.BigInteger]::Multiply(
            [System.Numerics.BigInteger]::new(2), $P.Y)
    } else {
        $numerator = [System.Numerics.BigInteger]::Subtract($Q.Y, $P.Y)
        $denominator = [System.Numerics.BigInteger]::Subtract($Q.X, $P.X)
    }
    $lambda = Get-ZDMod ([System.Numerics.BigInteger]::Multiply(
        (Get-ZDMod $numerator $prime),
        (Get-ZDFieldInverse $denominator $prime))) $prime
    $x3 = Get-ZDMod ([System.Numerics.BigInteger]::Subtract(
        [System.Numerics.BigInteger]::Subtract(
            [System.Numerics.BigInteger]::Multiply($lambda, $lambda), $P.X),
        $Q.X)) $prime
    $y3 = Get-ZDMod ([System.Numerics.BigInteger]::Subtract(
        [System.Numerics.BigInteger]::Multiply($lambda,
            [System.Numerics.BigInteger]::Subtract($P.X, $x3)), $P.Y)) $prime
    return @{ X = $x3; Y = $y3; Infinity = $false }
}

function Multiply-ZDP256Point {
    param($Scalar, $Point, $Curve)
    $result = @{ X = $null; Y = $null; Infinity = $true }
    $addend = $Point
    $k = $Scalar
    while ([System.Numerics.BigInteger]::Compare($k,
            [System.Numerics.BigInteger]::Zero) -gt 0) {
        if (-not $k.IsEven) { $result = Add-ZDP256Point $result $addend $Curve }
        $addend = Add-ZDP256Point $addend $addend $Curve
        $k = [System.Numerics.BigInteger]::Divide($k,
            [System.Numerics.BigInteger]::new(2))
    }
    return $result
}

function Test-ZDEcdsaP256Signature {
    param([byte[]]$SigningInput, [byte[]]$Signature,
          [byte[]]$PublicKeyX, [byte[]]$PublicKeyY)
    if ($Signature.Length -ne 64 -or $PublicKeyX.Length -ne 32 -or
        $PublicKeyY.Length -ne 32) { return $false }
    Initialize-ZDBigInteger
    $curve = @{
        P = ConvertFrom-ZDHexBigInteger "FFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF"
        A = ConvertFrom-ZDHexBigInteger "FFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFC"
        B = ConvertFrom-ZDHexBigInteger "5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B"
        Gx = ConvertFrom-ZDHexBigInteger "6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296"
        Gy = ConvertFrom-ZDHexBigInteger "4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5"
        N = ConvertFrom-ZDHexBigInteger "FFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551"
    }
    $rBytes = New-Object byte[] 32
    $sBytes = New-Object byte[] 32
    [Array]::Copy($Signature, 0, $rBytes, 0, 32)
    [Array]::Copy($Signature, 32, $sBytes, 0, 32)
    $r = ConvertTo-ZDBigIntegerUnsigned $rBytes
    $s = ConvertTo-ZDBigIntegerUnsigned $sBytes
    $zero = [System.Numerics.BigInteger]::Zero
    if ([System.Numerics.BigInteger]::Compare($r, $zero) -le 0 -or
        [System.Numerics.BigInteger]::Compare($r, $curve.N) -ge 0 -or
        [System.Numerics.BigInteger]::Compare($s, $zero) -le 0 -or
        [System.Numerics.BigInteger]::Compare($s, $curve.N) -ge 0) {
        return $false
    }
    $qx = ConvertTo-ZDBigIntegerUnsigned $PublicKeyX
    $qy = ConvertTo-ZDBigIntegerUnsigned $PublicKeyY
    if ([System.Numerics.BigInteger]::Compare($qx, $curve.P) -ge 0 -or
        [System.Numerics.BigInteger]::Compare($qy, $curve.P) -ge 0) {
        return $false
    }
    # La clave fijada debe estar sobre la curva: y^2 = x^3 + a*x + b (mod p).
    $left = Get-ZDMod ([System.Numerics.BigInteger]::Multiply($qy, $qy)) $curve.P
    $right = Get-ZDMod ([System.Numerics.BigInteger]::Add(
        [System.Numerics.BigInteger]::Add(
            [System.Numerics.BigInteger]::Multiply(
                [System.Numerics.BigInteger]::Multiply($qx, $qx), $qx),
            [System.Numerics.BigInteger]::Multiply($curve.A, $qx)),
        $curve.B)) $curve.P
    if ([System.Numerics.BigInteger]::Compare($left, $right) -ne 0) { return $false }

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $digest = $sha.ComputeHash($SigningInput) } finally { $sha.Dispose() }
    $e = ConvertTo-ZDBigIntegerUnsigned $digest
    $w = Get-ZDFieldInverse $s $curve.N
    $u1 = Get-ZDMod ([System.Numerics.BigInteger]::Multiply($e, $w)) $curve.N
    $u2 = Get-ZDMod ([System.Numerics.BigInteger]::Multiply($r, $w)) $curve.N
    $generator = @{ X = $curve.Gx; Y = $curve.Gy; Infinity = $false }
    $publicPoint = @{ X = $qx; Y = $qy; Infinity = $false }
    $point = Add-ZDP256Point (Multiply-ZDP256Point $u1 $generator $curve) `
        (Multiply-ZDP256Point $u2 $publicPoint $curve) $curve
    if ($point.Infinity) { return $false }
    $v = Get-ZDMod $point.X $curve.N
    return ([System.Numerics.BigInteger]::Compare($v, $r) -eq 0)
}

function Read-ZDVerifiedJwt {
    param(
        [Parameter(Mandatory = $true)][string]$Token,
        [Parameter(Mandatory = $true)][string]$ExpectedType,
        [Parameter(Mandatory = $true)][int]$MaxLifetimeSeconds,
        [string]$Purpose = "licencia Pro"
    )
    $token = $Token.Trim()
    if ($token.Length -lt 80 -or $token.Length -gt 16384) {
        throw "Licencia Pro no valida: token de $Purpose con tamano imposible. No se ha borrado nada."
    }
    $parts = $token.Split('.')
    if ($parts.Count -ne 3) {
        throw "Licencia Pro no valida: token de $Purpose mal formado. No se ha borrado nada."
    }
    try {
        $header = [System.Text.Encoding]::UTF8.GetString(
            (ConvertFrom-ZDBase64UrlBytes $parts[0] "cabecera JWT")) | ConvertFrom-Json
        $claims = [System.Text.Encoding]::UTF8.GetString(
            (ConvertFrom-ZDBase64UrlBytes $parts[1] "claims JWT")) | ConvertFrom-Json
    } catch {
        if ($_.Exception.Message -like "Licencia Pro no valida:*") { throw }
        throw "Licencia Pro no valida: token de $Purpose no es JSON valido. No se ha borrado nada."
    }
    $alg = Get-ZDStringClaim $header @("alg")
    $typ = Get-ZDStringClaim $header @("typ")
    $kid = Get-ZDStringClaim $header @("kid")
    if ($alg -ne "ES256" -or $typ -ne $ExpectedType -or -not $kid -or
        $null -ne (Get-ZDProperty $header "crit" $null)) {
        throw "Licencia Pro no valida: cabecera JWT inesperada en $Purpose (se exige ES256/$ExpectedType con kid). No se ha borrado nada."
    }
    $signature = ConvertFrom-ZDBase64UrlBytes $parts[2] "firma JWT"
    if ($signature.Length -ne 64) {
        throw "Licencia Pro no valida: firma ES256 con longitud incorrecta en $Purpose. No se ha borrado nada."
    }
    $tokenHash = Get-ZDSha256Hex $token
    $cacheKey = "$ExpectedType|$kid|$tokenHash"
    if (-not $script:ZDVerifiedJwtCache.ContainsKey($cacheKey)) {
        $config = Get-ZDPinnedLicensingConfig
        if (-not $config.Keys.ContainsKey($kid)) {
            throw "Licencia Pro no valida: kid desconocido en $Purpose; la clave publica fijada en WinPE no lo reconoce. No se ha borrado nada."
        }
        $key = $config.Keys[$kid]
        $keyXText = Get-ZDStringClaim $key @("x")
        $keyYText = Get-ZDStringClaim $key @("y")
        if ($kid -match 'REPLACE_WITH' -or $keyXText -match 'REPLACE_WITH' -or
            $keyYText -match 'REPLACE_WITH') {
            throw "Licencia Pro comercial no configurada: falta sustituir la clave publica placeholder fijada en WinPE. No se ha borrado nada."
        }
        $keyX = ConvertFrom-ZDBase64UrlBytes $keyXText "coordenada x de la clave fijada"
        $keyY = ConvertFrom-ZDBase64UrlBytes $keyYText "coordenada y de la clave fijada"
        $signingInput = [System.Text.Encoding]::ASCII.GetBytes("$($parts[0]).$($parts[1])")
        $valid = $false
        try {
            $valid = Test-ZDEcdsaP256Signature -SigningInput $signingInput `
                -Signature $signature -PublicKeyX $keyX -PublicKeyY $keyY
        } catch {
            throw "Licencia Pro no valida: no se pudo verificar la firma ES256 de $Purpose. No se ha borrado nada."
        }
        if (-not $valid) {
            throw "Licencia Pro no valida: firma ES256 incorrecta en $Purpose. No se ha borrado nada."
        }
        $script:ZDVerifiedJwtCache[$cacheKey] = $true
    }

    $config = Get-ZDPinnedLicensingConfig
    if ($config.Issuer) {
        $issuer = Get-ZDStringClaim $claims @("iss")
        if ($issuer -ne $config.Issuer) {
            throw "Licencia Pro no valida: emisor inesperado en $Purpose. No se ha borrado nada."
        }
    }
    if ($config.Audience) {
        $audiences = Get-ZDStringArrayClaim $claims "aud"
        if ($audiences -notcontains $config.Audience) {
            throw "Licencia Pro no valida: audiencia inesperada en $Purpose. No se ha borrado nada."
        }
    }
    $iatRaw = Get-ZDProperty $claims "iat" $null
    $expRaw = Get-ZDProperty $claims "exp" $null
    if ($null -eq $iatRaw -or $null -eq $expRaw) {
        throw "Licencia Pro no valida: faltan iat/exp en $Purpose. No se ha borrado nada."
    }
    try {
        $iat = [long][math]::Floor([double]$iatRaw)
        $exp = [long][math]::Floor([double]$expRaw)
    } catch {
        throw "Licencia Pro no valida: iat/exp no numericos en $Purpose. No se ha borrado nada."
    }
    if ($exp -le $iat -or ($exp - $iat) -gt ($MaxLifetimeSeconds + $script:ZDClockSkewSeconds)) {
        throw "Licencia Pro no valida: vida del token de $Purpose superior a la permitida. No se ha borrado nada."
    }
    $now = [long]([DateTime]::UtcNow -
        [DateTime]::new(1970, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)).TotalSeconds
    $nbfRaw = Get-ZDProperty $claims "nbf" $null
    if ($null -ne $nbfRaw) {
        try { $nbf = [long][math]::Floor([double]$nbfRaw) }
        catch { throw "Licencia Pro no valida: nbf no numerico en $Purpose. No se ha borrado nada." }
        if ($now -lt ($nbf - $script:ZDClockSkewSeconds)) {
            throw "Licencia Pro aun no vigente ($Purpose). Revisa fecha/hora del equipo. No se ha borrado nada."
        }
    }
    if ($now -lt ($iat - $script:ZDClockSkewSeconds)) {
        throw "Licencia Pro emitida en el futuro ($Purpose). Revisa fecha/hora del equipo. No se ha borrado nada."
    }
    if ($now -gt ($exp + $script:ZDClockSkewSeconds)) {
        throw "Licencia Pro caducada ($Purpose). Renueva el USB/entitlement con el Builder. No se ha borrado nada."
    }
    return [PSCustomObject]@{
        Header = $header
        Claims = $claims
        Kid = $kid
        TokenHash = $tokenHash
        IssuedAtUnix = $iat
        ExpiresAtUnix = $exp
        ExpiresAtUtc = [DateTime]::new(1970, 1, 1, 0, 0, 0,
            [DateTimeKind]::Utc).AddSeconds($exp)
    }
}

function Assert-ZDEntitlement {
    param(
        [Parameter(Mandatory = $true)][string]$StageRoot,
        [Parameter(Mandatory = $true)]$Profile,
        [Parameter(Mandatory = $true)][string]$ProfileHash,
        [Parameter(Mandatory = $true)][string]$UsbIdHash,
        [string]$TargetSerialHash = ""
    )
    $entitlementPath = Join-Path $StageRoot "entitlement.jwt"
    if (-not (Test-Path $entitlementPath)) {
        throw "Este USB Pro comercial no lleva entitlement.jwt. Renuevalo con el Builder conectado; pro-lab no es valido como comercial. No se ha borrado nada."
    }
    $token = (Get-Content $entitlementPath -Raw).Trim()
    $jwt = Read-ZDVerifiedJwt -Token $token -ExpectedType "zd-entitlement" `
        -MaxLifetimeSeconds $script:ZDMaxEntitlementLifetimeSeconds -Purpose "entitlement"
    $claims = $jwt.Claims
    $plan = (Get-ZDStringClaim $claims @("plan", "edition")).ToLowerInvariant()
    if ($plan -notin @("pro-tech", "pro-msp")) {
        throw "Licencia Pro no valida: el entitlement no declara plan pro-tech/pro-msp. No se ha borrado nada."
    }
    if ($plan -ne ([string]$Profile.edition).Trim().ToLowerInvariant()) {
        throw "Licencia Pro no valida: el plan del entitlement no coincide con el perfil firmado. No se ha borrado nada."
    }
    $scope = (Get-ZDStringClaim $claims @("scope")).ToLowerInvariant()
    if ($scope -ne "usb") {
        throw "Licencia Pro no valida: el entitlement del USB no es scope=usb (un entitlement Builder no viaja en el pendrive). No se ha borrado nada."
    }
    $licenseId = Get-ZDStringClaim $claims @("licenseId", "lic", "sub")
    $jti = Get-ZDStringClaim $claims @("jti")
    if (-not $licenseId -or -not $jti -or $licenseId.Length -gt 200 -or $jti.Length -gt 200) {
        throw "Licencia Pro no valida: entitlement sin licenseId/jti. No se ha borrado nada."
    }
    $features = Get-ZDStringArrayClaim $claims "features"
    $limits = Get-ZDProperty $claims "limits" $null
    $binding = Get-ZDProperty $claims "deviceBinding" $null
    if ($null -eq $limits -or $null -eq $binding -or
        $limits -is [string] -or $limits -is [System.Array] -or
        $binding -is [string] -or $binding -is [System.Array]) {
        throw "Licencia Pro no valida: entitlement sin limits/deviceBinding. No se ha borrado nada."
    }
    $boundProfileHash = (Get-ZDStringClaim $binding @("profileHash", "profile_hash")).ToLowerInvariant()
    $boundUsbIdHash = (Get-ZDStringClaim $binding @("usbIdHash", "usb_id_hash")).ToLowerInvariant()
    if (-not (Test-ZDHashClaim $boundProfileHash) -or
        -not (Test-ZDHashClaim $boundUsbIdHash) -or
        -not (Test-ZDFixedTimeEquals $boundProfileHash $ProfileHash.ToLowerInvariant()) -or
        -not (Test-ZDFixedTimeEquals $boundUsbIdHash $UsbIdHash.ToLowerInvariant())) {
        throw "Licencia Pro no valida: el entitlement no esta ligado a este perfil/pendrive. No se ha borrado nada."
    }
    $mode = ([string]$Profile.mode).Trim().ToLowerInvariant()
    $boundModes = Get-ZDStringArrayClaim $binding "modes"
    $boundMode = Get-ZDStringClaim $binding @("mode")
    if ($boundMode) { $boundModes = @($boundMode) }
    $boundModes = @($boundModes | ForEach-Object { $_.ToLowerInvariant() })
    if ($boundModes.Count -eq 0 -or $boundModes -notcontains $mode) {
        throw "Licencia Pro no valida: el entitlement no autoriza el modo $mode. No se ha borrado nada."
    }
    $boundTargetHash = (Get-ZDStringClaim $binding @(
        "targetSerialHash", "target_serial_hash")).ToLowerInvariant()
    if ($boundTargetHash) {
        if (-not (Test-ZDHashClaim $boundTargetHash)) {
            throw "Licencia Pro no valida: targetSerialHash del entitlement mal formado. No se ha borrado nada."
        }
        if ($TargetSerialHash -and
            -not (Test-ZDFixedTimeEquals $boundTargetHash $TargetSerialHash.ToLowerInvariant())) {
            throw "Licencia Pro no valida: el entitlement esta ligado a otro equipo. No se ha borrado nada."
        }
    }
    $limitModes = Get-ZDStringArrayClaim $limits "modes"
    if ($limitModes.Count -gt 0 -and
        @($limitModes | ForEach-Object { $_.ToLowerInvariant() }) -notcontains $mode) {
        throw "Licencia Pro no valida: los limites del entitlement no autorizan el modo $mode. No se ha borrado nada."
    }
    foreach ($profileFeature in @($Profile.features | ForEach-Object { [string]$_ } |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
        if ($features -notcontains $profileFeature) {
            throw "Licencia Pro no valida: el entitlement no incluye la funcion $profileFeature del perfil. No se ha borrado nada."
        }
    }
    if ($mode -eq "supplier" -and $features -notcontains "usb-supplier") {
        throw "Licencia Pro no valida: el entitlement no incluye usb-supplier. No se ha borrado nada."
    }
    if ($mode -eq "enduser" -and $features -notcontains "usb-enduser") {
        throw "Licencia Pro no valida: el entitlement no incluye usb-enduser. No se ha borrado nada."
    }
    if ($mode -eq "workshop" -and $features -notcontains "usb-workshop") {
        throw "Licencia Pro no valida: el entitlement no incluye usb-workshop. No se ha borrado nada."
    }
    $maxPerUsb = Get-ZDProperty $limits "maxInstallationsPerUsb" $null
    if ($null -ne $maxPerUsb -and $null -ne $Profile.maxInstallations -and
        [int]$Profile.maxInstallations -gt [int]$maxPerUsb) {
        throw "Licencia Pro no valida: el perfil supera el maximo de instalaciones por USB del entitlement. No se ha borrado nada."
    }
    $grace = Get-ZDProperty $limits "offlineGrace" $null
    if ($null -ne $grace -and $mode -ne "workshop") {
        throw "Licencia Pro no valida: la gracia offline solo existe en modo workshop. No se ha borrado nada."
    }
    return [PSCustomObject]@{
        Token = $token
        Claims = $claims
        LicenseId = $licenseId
        Jti = $jti
        JtiHash = (Get-ZDSha256Hex $jti)
        Features = $features
        Limits = $limits
        ExpiresAtUtc = $jwt.ExpiresAtUtc
        RequiresTargetBinding = [bool]$boundTargetHash
    }
}

function Write-ZDUsageState {
    param([Parameter(Mandatory = $true)]$ProfileState)
    # Escritura atomica del estado local preservando campos de anti-replay,
    # idempotencia y gracia. Si no se puede persistir, se falla cerrado
    # antes de reservar/borrar: sin persistencia no hay anti-replay.
    $usage = $ProfileState.Usage
    Set-ZDProperty $usage "version" 2
    Set-ZDProperty $usage "lastSeenUtc" ([DateTime]::UtcNow.ToString("o"))
    $tmp = "$($ProfileState.UsagePath).tmp"
    try {
        Set-Content -Path $tmp -Value ($usage | ConvertTo-Json -Depth 10) -Encoding UTF8
        Move-Item -Path $tmp -Destination $ProfileState.UsagePath -Force
    } catch {
        throw "No se pudo guardar el estado de uso/anti-replay en el USB. No se ha borrado nada."
    }
}

function Test-ZDTokenJtiConsumed {
    param($ProfileState, [string]$JtiHash)
    $consumed = Get-ZDProperty $ProfileState.Usage "consumedTokenJtis" $null
    if (-not $consumed) { return $false }
    foreach ($entry in @($consumed)) {
        $entryHash = Get-ZDStringClaim $entry @("jtiHash")
        if ($entryHash -and (Test-ZDFixedTimeEquals $entryHash.ToLowerInvariant(),
                $JtiHash.ToLowerInvariant())) { return $true }
    }
    return $false
}

function Assert-ZDDeploymentToken {
    param(
        [Parameter(Mandatory = $true)][string]$Token,
        [Parameter(Mandatory = $true)][ValidateSet("online", "preissued")][string]$Source,
        [Parameter(Mandatory = $true)]$Entitlement,
        [Parameter(Mandatory = $true)]$ProfileState,
        [Parameter(Mandatory = $true)][string]$ProfileHash,
        [Parameter(Mandatory = $true)][string]$UsbIdHash,
        [Parameter(Mandatory = $true)][string]$TargetSerialHash,
        [Parameter(Mandatory = $true)][string]$Mode
    )
    $maxLifetime = if ($Source -eq "online") {
        $script:ZDMaxOnlineDeploymentLifetimeSeconds
    } else { $script:ZDMaxPreissuedLifetimeSeconds }
    $jwt = Read-ZDVerifiedJwt -Token $Token -ExpectedType "zd-deployment" `
        -MaxLifetimeSeconds $maxLifetime -Purpose "token de despliegue $Source"
    $claims = $jwt.Claims
    $plan = (Get-ZDStringClaim $claims @("plan", "edition")).ToLowerInvariant()
    if ($plan -notin @("pro-tech", "pro-msp")) {
        throw "Token de despliegue no valido: plan distinto de pro-tech/pro-msp. No se ha borrado nada."
    }
    $licenseId = Get-ZDStringClaim $claims @("licenseId", "lic", "sub")
    if (-not $licenseId -or $licenseId -ne $Entitlement.LicenseId) {
        throw "Token de despliegue no valido: no pertenece a la licencia del entitlement. No se ha borrado nada."
    }
    $entitlementJti = Get-ZDStringClaim $claims @("entitlementJti", "entitlementId")
    if ($entitlementJti -and $entitlementJti -ne $Entitlement.Jti) {
        throw "Token de despliegue no valido: no pertenece a este entitlement. No se ha borrado nada."
    }
    $claimProfileHash = (Get-ZDStringClaim $claims @("profileHash", "profile_hash")).ToLowerInvariant()
    $claimUsbIdHash = (Get-ZDStringClaim $claims @("usbIdHash", "usb_id_hash")).ToLowerInvariant()
    $claimMode = (Get-ZDStringClaim $claims @("mode")).ToLowerInvariant()
    if (-not (Test-ZDHashClaim $claimProfileHash) -or
        -not (Test-ZDHashClaim $claimUsbIdHash) -or
        -not (Test-ZDFixedTimeEquals $claimProfileHash $ProfileHash.ToLowerInvariant()) -or
        -not (Test-ZDFixedTimeEquals $claimUsbIdHash $UsbIdHash.ToLowerInvariant()) -or
        $claimMode -ne $Mode) {
        throw "Token de despliegue no valido: no esta ligado a este perfil/pendrive/modo. No se ha borrado nada."
    }
    $claimTargetHash = (Get-ZDStringClaim $claims @(
        "targetSerialHash", "target_serial_hash")).ToLowerInvariant()
    $serialBound = $false
    if ($claimTargetHash) {
        if (-not (Test-ZDHashClaim $claimTargetHash) -or
            -not (Test-ZDFixedTimeEquals $claimTargetHash $TargetSerialHash.ToLowerInvariant())) {
            throw "Token de despliegue no valido: esta ligado a otro equipo. No se ha borrado nada."
        }
        $serialBound = $true
    } elseif ($Source -eq "online") {
        throw "Token de despliegue online no valido: falta targetSerialHash. No se ha borrado nada."
    }
    $deploymentId = Get-ZDStringClaim $claims @("deploymentId", "deployment_id")
    $nonce = Get-ZDStringClaim $claims @("nonce")
    $jti = Get-ZDStringClaim $claims @("jti")
    if (-not $deploymentId -or -not $nonce -or -not $jti -or
        $deploymentId.Length -gt 200 -or $nonce.Length -gt 200 -or $jti.Length -gt 200) {
        throw "Token de despliegue no valido: faltan deploymentId/nonce/jti. No se ha borrado nada."
    }
    $jtiHash = Get-ZDSha256Hex $jti
    if (Test-ZDTokenJtiConsumed -ProfileState $ProfileState -JtiHash $jtiHash) {
        throw "Token de despliegue ya consumido en este USB (anti-replay local). Pide una reserva/token nuevo. No se ha borrado nada."
    }
    return [PSCustomObject]@{
        Source = $Source
        Token = $Token.Trim()
        DeploymentId = $deploymentId
        DeploymentIdHash = (Get-ZDSha256Hex $deploymentId)
        Nonce = $nonce
        Jti = $jti
        JtiHash = $jtiHash
        SerialBound = $serialBound
        ExpiresAtUtc = $jwt.ExpiresAtUtc
        ProfileHash = $ProfileHash
        UsbIdHash = $UsbIdHash
        TargetSerialHash = $TargetSerialHash
        Mode = $Mode
        IdempotencyKey = ""
    }
}

function Mark-ZDDeploymentTokenConsumed {
    param([Parameter(Mandatory = $true)]$ProfileState,
          [Parameter(Mandatory = $true)]$Authorization)
    # Anti-replay local tras la reserva y antes de borrar. El servidor sigue
    # siendo la autoridad online; esto impide reutilizar el mismo jti en
    # este USB aunque se reinicie WinPE antes de completar.
    $usage = $ProfileState.Usage
    $consumed = @()
    $existing = Get-ZDProperty $usage "consumedTokenJtis" $null
    if ($existing) { $consumed = @($existing) }
    $consumed += [ordered]@{
        jtiHash = $Authorization.JtiHash
        deploymentIdHash = $Authorization.DeploymentIdHash
        source = $Authorization.Source
        mode = $Authorization.Mode
        consumedAtUtc = [DateTime]::UtcNow.ToString("o")
    }
    if ($consumed.Count -gt 2000) {
        $consumed = @($consumed[($consumed.Count - 2000)..($consumed.Count - 1)])
    }
    Set-ZDProperty $usage "consumedTokenJtis" $consumed
    Set-ZDProperty $usage "pendingDeployment" $null
    Set-ZDProperty $usage "lastDeployment" ([ordered]@{
        deploymentIdHash = $Authorization.DeploymentIdHash
        jtiHash = $Authorization.JtiHash
        source = $Authorization.Source
        mode = $Authorization.Mode
        authorizedAtUtc = [DateTime]::UtcNow.ToString("o")
        result = "authorized-before-disk-clean"
    })
    Write-ZDUsageState -ProfileState $ProfileState
    Write-WinPELog ("Despliegue Pro autorizado ({0}); jti marcado consumido localmente (hash {1})." -f `
        $Authorization.Source, $Authorization.JtiHash.Substring(0, 12))
}

function Get-ZDStableIdempotencyKey {
    param(
        [Parameter(Mandatory = $true)]$ProfileState,
        [Parameter(Mandatory = $true)]$Entitlement,
        [Parameter(Mandatory = $true)][string]$ProfileHash,
        [Parameter(Mandatory = $true)][string]$UsbIdHash,
        [Parameter(Mandatory = $true)][string]$TargetSerialHash,
        [Parameter(Mandatory = $true)][string]$Mode
    )
    # La clave se persiste ANTES de llamar: si la respuesta se pierde o
    # WinPE se reinicia antes de borrar, el reintento del mismo intento
    # (mismo perfil/USB/equipo/modo/entitlement) reutiliza la clave y el
    # servidor devuelve la misma reserva en vez de consumir otra.
    $usage = $ProfileState.Usage
    $pending = Get-ZDProperty $usage "pendingDeployment" $null
    if ($pending) {
        $pendingKey = Get-ZDStringClaim $pending @("idempotencyKey")
        $matches = $pendingKey -and
            (Get-ZDStringClaim $pending @("profileHash")) -eq $ProfileHash -and
            (Get-ZDStringClaim $pending @("usbIdHash")) -eq $UsbIdHash -and
            (Get-ZDStringClaim $pending @("targetSerialHash")) -eq $TargetSerialHash -and
            (Get-ZDStringClaim $pending @("mode")) -eq $Mode -and
            (Get-ZDStringClaim $pending @("entitlementJtiHash")) -eq $Entitlement.JtiHash
        $fresh = $false
        $createdText = Get-ZDStringClaim $pending @("createdAtUtc")
        if ($createdText) {
            try {
                $created = [DateTime]::Parse($createdText,
                    [Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::AdjustToUniversal)
                $fresh = (([DateTime]::UtcNow - $created).TotalHours -le 72)
            } catch { $fresh = $false }
        }
        if ($matches -and $fresh) { return $pendingKey }
    }
    $key = "zd-" + [Guid]::NewGuid().ToString("N")
    Set-ZDProperty $usage "pendingDeployment" ([ordered]@{
        idempotencyKey = $key
        profileHash = $ProfileHash
        usbIdHash = $UsbIdHash
        targetSerialHash = $TargetSerialHash
        mode = $Mode
        entitlementJtiHash = $Entitlement.JtiHash
        createdAtUtc = [DateTime]::UtcNow.ToString("o")
    })
    Write-ZDUsageState -ProfileState $ProfileState
    return $key
}

function Clear-ZDPendingDeployment {
    param([Parameter(Mandatory = $true)]$ProfileState)
    try {
        Set-ZDProperty $ProfileState.Usage "pendingDeployment" $null
        Write-ZDUsageState -ProfileState $ProfileState
    } catch {
        Write-WinPELog "AVISO: no se pudo limpiar la reserva pendiente local; se conservara para reintento idempotente."
    }
}

function Invoke-ZDLicensingApi {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$BearerToken,
        [Parameter(Mandatory = $true)][string]$IdempotencyKey,
        [Parameter(Mandatory = $true)]$Body
    )
    $config = Get-ZDPinnedLicensingConfig
    if (-not $config.ApiConfigured) {
        return [PSCustomObject]@{
            Success = $false; StatusCode = 0; Response = $null
            IsNetworkError = $true; IsDefinitive = $false; NotConfigured = $true
        }
    }
    try {
        [Net.ServicePointManager]::SecurityProtocol =
            [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    } catch { }
    $headers = @{
        Authorization = "Bearer $BearerToken"
        "Idempotency-Key" = $IdempotencyKey
    }
    try {
        $response = Invoke-RestMethod -Method Post -Uri ($config.ApiBaseUrl + $Path) `
            -Headers $headers -ContentType "application/json" `
            -Body ($Body | ConvertTo-Json -Depth 6 -Compress) `
            -TimeoutSec 25 -UseBasicParsing -ErrorAction Stop
        return [PSCustomObject]@{
            Success = $true; StatusCode = 200; Response = $response
            IsNetworkError = $false; IsDefinitive = $false; NotConfigured = $false
        }
    } catch {
        $statusCode = 0
        try {
            if ($_.Exception.Response -and $_.Exception.Response.StatusCode) {
                $statusCode = [int]$_.Exception.Response.StatusCode
            }
        } catch { }
        # Nunca se registra el cuerpo de error ni cabeceras: podrian ecoar
        # datos sensibles. Solo el codigo HTTP clasifica el fallo.
        $definitive = $statusCode -in @(400, 401, 402, 403, 404, 409, 422)
        return [PSCustomObject]@{
            Success = $false; StatusCode = $statusCode; Response = $null
            IsNetworkError = ($statusCode -eq 0)
            IsDefinitive = $definitive; NotConfigured = $false
        }
    }
}

function Invoke-ZDOnlineReservation {
    param(
        [Parameter(Mandatory = $true)]$ProfileState,
        [Parameter(Mandatory = $true)]$Entitlement,
        [Parameter(Mandatory = $true)][string]$ProfileHash,
        [Parameter(Mandatory = $true)][string]$UsbIdHash,
        [Parameter(Mandatory = $true)][string]$TargetSerialHash,
        [Parameter(Mandatory = $true)][string]$Mode
    )
    $idempotencyKey = Get-ZDStableIdempotencyKey -ProfileState $ProfileState `
        -Entitlement $Entitlement -ProfileHash $ProfileHash -UsbIdHash $UsbIdHash `
        -TargetSerialHash $TargetSerialHash -Mode $Mode
    $body = [ordered]@{
        profileHash = $ProfileHash
        usbIdHash = $UsbIdHash
        targetSerialHash = $TargetSerialHash
        mode = $Mode
    }
    $lastResult = $null
    foreach ($attempt in 1..2) {
        $result = Invoke-ZDLicensingApi -Path "/v1/deployments/reserve" `
            -BearerToken $Entitlement.Token -IdempotencyKey $idempotencyKey -Body $body
        $lastResult = $result
        if ($result.Success) {
            $deploymentToken = Get-ZDStringClaim $result.Response @(
                "deploymentToken", "deployment_token", "token")
            if ($deploymentToken) {
                return [PSCustomObject]@{
                    Authorized = $true; Token = $deploymentToken
                    IdempotencyKey = $idempotencyKey; Result = $result
                }
            }
            # Respuesta 200 sin token: reintentar con la misma clave; el
            # servidor debe devolver la misma reserva, no consumir otra.
            Write-WinPELog "AVISO: la reserva online respondio sin deploymentToken; reintentando con la misma Idempotency-Key."
            continue
        }
        if ($result.IsDefinitive) {
            Clear-ZDPendingDeployment -ProfileState $ProfileState
            throw ("El servidor de licencias rechazo la reserva Pro (HTTP {0}). Revisa licencia/limites con el Builder. No se ha consumido contador local ni se ha borrado nada." -f $result.StatusCode)
        }
        if ($attempt -lt 2) {
            Write-WinPELog "AVISO: reserva online no alcanzada; reintentando con la misma Idempotency-Key."
            Start-Sleep -Seconds 2
        }
    }
    return [PSCustomObject]@{
        Authorized = $false; Token = ""; IdempotencyKey = $idempotencyKey
        Result = $lastResult
    }
}

function Get-ZDPreissuedDeploymentAuthorization {
    param(
        [Parameter(Mandatory = $true)][string]$StageRoot,
        [Parameter(Mandatory = $true)]$Entitlement,
        [Parameter(Mandatory = $true)]$ProfileState,
        [Parameter(Mandatory = $true)][string]$ProfileHash,
        [Parameter(Mandatory = $true)][string]$UsbIdHash,
        [Parameter(Mandatory = $true)][string]$TargetSerialHash,
        [Parameter(Mandatory = $true)][string]$Mode
    )
    $tokensPath = Join-Path $StageRoot "offline-deployment-tokens.json"
    if (-not (Test-Path $tokensPath)) { return $null }
    try { $doc = Get-Content $tokensPath -Raw | ConvertFrom-Json }
    catch { throw "El archivo de tokens offline del USB esta danado. No se ha borrado nada." }
    $entries = @()
    $listed = Get-ZDProperty $doc "tokens" $null
    if (-not $listed) { $listed = Get-ZDProperty $doc "deploymentTokens" $null }
    if ($listed) { $entries = @($listed) }
    elseif ($doc -is [System.Array]) { $entries = @($doc) }
    elseif ($doc -is [string]) { $entries = @($doc) }
    if ($entries.Count -gt 50) {
        throw "Demasiados tokens offline en el USB (maximo 50). No se ha borrado nada."
    }
    $invalid = 0
    foreach ($entry in $entries) {
        $candidate = if ($entry -is [string]) { $entry } else {
            Get-ZDStringClaim $entry @("token", "deploymentToken", "deployment_token")
        }
        if (-not $candidate) { $invalid++; continue }
        try {
            $authorization = Assert-ZDDeploymentToken -Token $candidate `
                -Source "preissued" -Entitlement $Entitlement -ProfileState $ProfileState `
                -ProfileHash $ProfileHash -UsbIdHash $UsbIdHash `
                -TargetSerialHash $TargetSerialHash -Mode $Mode
            if (-not $authorization.SerialBound) {
                Write-WinPELog "AVISO: token preemitido sin liga a serie de equipo; un clon previo al uso podria reutilizarlo en otro equipo hasta su caducidad."
            }
            return $authorization
        } catch {
            $invalid++
            continue
        }
    }
    if ($invalid -gt 0) {
        Write-WinPELog "AVISO: $invalid token(es) offline no validos, caducados, de otro equipo/USB o ya consumidos."
    }
    return $null
}

function Reserve-ZDOfflineGrace {
    param(
        [Parameter(Mandatory = $true)]$ProfileState,
        [Parameter(Mandatory = $true)]$Entitlement,
        [Parameter(Mandatory = $true)][string]$ComputerName
    )
    # Gracia solo si el entitlement firmado la concede; el perfil local no
    # puede ampliarla. Topes duros WinPE aunque el entitlement pida mas.
    # Un clon con el mismo entitlement y mismo usbIdHash (pendrive sin
    # serie, volumen clonado) duplicaria el contador local de gracia; la
    # liga a serie USB del entitlement y la ventana corta lo mitigan.
    $grace = Get-ZDProperty $Entitlement.Limits "offlineGrace" $null
    if ($null -eq $grace) { $grace = Get-ZDProperty $Entitlement.Limits "grace" $null }
    if ($null -eq $grace) {
        throw "Sin red y el entitlement no concede gracia offline de taller. Conecta el equipo o renueva el USB con el Builder. No se ha consumido contador local ni se ha borrado nada."
    }
    $graceModes = Get-ZDStringArrayClaim $grace "modes"
    if ($graceModes.Count -gt 0 -and
        @($graceModes | ForEach-Object { $_.ToLowerInvariant() }) -notcontains "workshop") {
        throw "La gracia offline del entitlement no autoriza modo taller. No se ha borrado nada."
    }
    $maxRaw = Get-ZDProperty $grace "maxDeployments" $null
    if ($null -eq $maxRaw) { $maxRaw = Get-ZDProperty $grace "max" $null }
    $windowRaw = Get-ZDProperty $grace "windowHours" $null
    if ($null -eq $windowRaw) { $windowRaw = Get-ZDProperty $grace "window_hours" $null }
    try {
        $maxDeployments = [int]$maxRaw
        $windowHours = [double]$windowRaw
    } catch {
        throw "La gracia offline del entitlement esta mal formada. No se ha borrado nada."
    }
    if ($maxDeployments -lt 1 -or $windowHours -lt 1) {
        throw "La gracia offline del entitlement no concede despliegues. No se ha borrado nada."
    }
    $maxDeployments = [math]::Min($maxDeployments, $script:ZDMaxOfflineGraceDeployments)
    $windowHours = [math]::Min($windowHours, $script:ZDMaxOfflineGraceWindowHours)

    $usage = $ProfileState.Usage
    $window = Get-ZDProperty $usage "offlineGraceWindow" $null
    $nowUtc = [DateTime]::UtcNow
    $startedAt = $nowUtc
    $usedGrace = 0
    if ($window -and (Get-ZDStringClaim $window @("entitlementJtiHash")) -eq $Entitlement.JtiHash) {
        try {
            $startedAt = [DateTime]::Parse(
                (Get-ZDStringClaim $window @("startedAtUtc")),
                [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::AdjustToUniversal)
            $usedGrace = [int](Get-ZDProperty $window "usedDeployments" 0)
        } catch {
            throw "El contador de gracia offline del USB esta danado. No se ha borrado nada."
        }
        if ($nowUtc -gt $startedAt.AddHours($windowHours)) {
            throw "La ventana de gracia offline de taller ha caducado. Conecta el equipo para reservar online o renueva el entitlement. No se ha borrado nada."
        }
    }
    if ($usedGrace -lt 0 -or $usedGrace -ge $maxDeployments) {
        throw "Gracia offline de taller agotada ($usedGrace de $maxDeployments). Conecta el equipo para reservar online. No se ha borrado nada."
    }
    $windowEnd = $startedAt.AddHours($windowHours)
    Set-ZDProperty $usage "offlineGraceWindow" ([ordered]@{
        entitlementJtiHash = $Entitlement.JtiHash
        startedAtUtc = $startedAt.ToString("o")
        windowEndsAtUtc = $windowEnd.ToString("o")
        usedDeployments = ($usedGrace + 1)
        maxDeployments = $maxDeployments
    })
    Set-ZDProperty $usage "usedInstallations" ([int]$usage.usedInstallations + 1)
    $history = @()
    if ($usage.history) { $history = @($usage.history) }
    $history += [ordered]@{
        reservedAtUtc = $nowUtc.ToString("o")
        computerName = $ComputerName
        mode = "workshop"
        result = "offline-grace-reserved-before-disk-clean"
    }
    Set-ZDProperty $usage "history" $history
    # La gracia consume este intento: la Idempotency-Key pendiente no debe
    # reutilizarse en un despliegue posterior aunque la reserva online
    # hubiera llegado al servidor y su respuesta se perdiera.
    Set-ZDProperty $usage "pendingDeployment" $null
    Write-ZDUsageState -ProfileState $ProfileState
    $script:UsbUseReserved = $true
    $script:ZDGraceReserved = $true
    $script:UsbProfileStateForRefund = $ProfileState
    Write-WinPELog ("AVISO: despliegue Pro de taller SIN red usando gracia offline firmada ({0} de {1}, ventana hasta {2} UTC). Se reconciliara al volver a conectar/renovar." -f `
        ($usedGrace + 1), $maxDeployments, $windowEnd.ToString("yyyy-MM-dd HH:mm"))
    return [PSCustomObject]@{
        Source = "offline-grace"; Token = ""; DeploymentId = ""
        DeploymentIdHash = ""; Nonce = ""; JtiHash = $Entitlement.JtiHash
        SerialBound = $false; IdempotencyKey = ""
        ProfileHash = ""; UsbIdHash = ""; TargetSerialHash = ""; Mode = "workshop"
    }
}

function Invoke-ZDDeploymentAuthorization {
    param(
        [Parameter(Mandatory = $true)]$ProfileState,
        [Parameter(Mandatory = $true)][string]$StageRoot,
        $TargetDisk = $null,
        [string]$ComputerName = ""
    )
    # Puerta unica antes de borrar. Se llama tras GUI, backup y preflight:
    # si algo de eso falla, no se reserva ni se consume uso.
    $profile = $ProfileState.Profile
    $edition = ([string]$profile.edition).Trim().ToLowerInvariant()
    $mode = ([string]$profile.mode).Trim().ToLowerInvariant()
    if ($edition -in @("free", "pro-lab")) {
        Reserve-UsbInstallation -ProfileState $ProfileState -ComputerName $ComputerName
        $authorization = [PSCustomObject]@{
            Source = if ($edition -eq "free") { "free-local" } else { "pro-lab-local" }
            Token = ""; DeploymentId = ""; DeploymentIdHash = ""; Nonce = ""
            JtiHash = ""; SerialBound = $false; IdempotencyKey = ""
            ProfileHash = [string]$ProfileState.ProfileHash
            UsbIdHash = [string]$ProfileState.UsbIdHash
            TargetSerialHash = ""; Mode = $mode
        }
        $script:ZDDeploymentAuthorization = $authorization
        return $authorization
    }
    if ($edition -notin @("pro-tech", "pro-msp")) {
        throw "Plan USB no reconocido para autorizar el despliegue. No se ha borrado nada."
    }

    $profileHash = [string]$ProfileState.ProfileHash
    $usbIdHash = [string]$ProfileState.UsbIdHash
    if (-not (Test-ZDHashClaim $profileHash) -or -not (Test-ZDHashClaim $usbIdHash)) {
        throw "No se pudo calcular profileHash/usbIdHash para la licencia Pro. No se ha borrado nada."
    }
    $targetIdentity = Get-ZDTargetIdentity -TargetDisk $TargetDisk
    $targetSerialHash = $targetIdentity.SerialHash
    $entitlement = Assert-ZDEntitlement -StageRoot $StageRoot -Profile $profile `
        -ProfileHash $profileHash -UsbIdHash $usbIdHash -TargetSerialHash $targetSerialHash
    $ProfileState.Entitlement = $entitlement

    $online = Invoke-ZDOnlineReservation -ProfileState $ProfileState `
        -Entitlement $entitlement -ProfileHash $profileHash -UsbIdHash $usbIdHash `
        -TargetSerialHash $targetSerialHash -Mode $mode
    if ($online.Authorized) {
        $authorization = Assert-ZDDeploymentToken -Token $online.Token -Source "online" `
            -Entitlement $entitlement -ProfileState $ProfileState `
            -ProfileHash $profileHash -UsbIdHash $usbIdHash `
            -TargetSerialHash $targetSerialHash -Mode $mode
        $authorization.IdempotencyKey = $online.IdempotencyKey
        Mark-ZDDeploymentTokenConsumed -ProfileState $ProfileState -Authorization $authorization
        $script:ZDDeploymentAuthorization = $authorization
        return $authorization
    }

    # Sin red / servidor no alcanzable / respuesta transitoria. Un rechazo
    # definitivo ya ha lanzado arriba y nunca cae a offline.
    if ($online.Result -and $online.Result.NotConfigured) {
        Write-WinPELog "AVISO: endpoint de licencias no configurado en esta build WinPE; solo se admite la via offline firmada."
    } else {
        Write-WinPELog "AVISO: no se pudo reservar online (red/servidor no alcanzable); comprobando via offline firmada."
    }
    if ($mode -in @("supplier", "enduser")) {
        $authorization = Get-ZDPreissuedDeploymentAuthorization -StageRoot $StageRoot `
            -Entitlement $entitlement -ProfileState $ProfileState `
            -ProfileHash $profileHash -UsbIdHash $usbIdHash `
            -TargetSerialHash $targetSerialHash -Mode $mode
        if (-not $authorization) {
            throw "Este USB Pro de $mode necesita red para reservar online o un token preemitido valido para este equipo/USB. Sin red/token no se despliega. No se ha consumido contador local ni se ha borrado nada."
        }
        $authorization.IdempotencyKey = $online.IdempotencyKey
        Mark-ZDDeploymentTokenConsumed -ProfileState $ProfileState -Authorization $authorization
        $script:ZDDeploymentAuthorization = $authorization
        return $authorization
    }
    if ($mode -eq "workshop") {
        $authorization = Reserve-ZDOfflineGrace -ProfileState $ProfileState `
            -Entitlement $entitlement -ComputerName $ComputerName
        $authorization.ProfileHash = $profileHash
        $authorization.UsbIdHash = $usbIdHash
        $authorization.TargetSerialHash = $targetSerialHash
        $authorization.IdempotencyKey = $online.IdempotencyKey
        $script:ZDDeploymentAuthorization = $authorization
        return $authorization
    }
    throw "Modo USB no reconocido para autorizar el despliegue Pro. No se ha borrado nada."
}

function Complete-ZDDeploymentAuthorization {
    param(
        $ProfileState = $null,
        [ValidateSet("phase1-complete", "phase1-failed")][string]$Result = "phase1-complete"
    )
    # Best-effort: el disco ya esta desplegado (o ya se intento). Un fallo
    # de red al completar no convierte un despliegue bueno en error; queda
    # registrado sin token para reconciliar por deploymentIdHash/jtiHash.
    $authorization = $script:ZDDeploymentAuthorization
    if (-not $authorization -or $authorization.Source -notin @("online", "preissued")) {
        return $false
    }
    $completed = $false
    if ($authorization.Token -and $authorization.IdempotencyKey) {
        $body = [ordered]@{
            deploymentToken = $authorization.Token
            deploymentId = $authorization.DeploymentId
            nonce = $authorization.Nonce
            result = [ordered]@{
                status = if ($Result -eq "phase1-complete") { "success" } else { "failed" }
            }
            profileHash = $authorization.ProfileHash
            usbIdHash = $authorization.UsbIdHash
            targetSerialHash = $authorization.TargetSerialHash
            mode = $authorization.Mode
        }
        $apiResult = Invoke-ZDLicensingApi -Path "/v1/deployments/complete" `
            -BearerToken $authorization.Token `
            -IdempotencyKey $authorization.IdempotencyKey -Body $body
        $completed = [bool]$apiResult.Success
        if ($completed) {
            Write-WinPELog "Despliegue Pro completado y reconciliado con el servidor de licencias."
        } else {
            Write-WinPELog "AVISO: no se pudo notificar complete al servidor de licencias; queda pendiente de reconciliacion por deploymentId."
        }
    }
    if ($ProfileState) {
        try {
            $record = [ordered]@{
                deploymentIdHash = $authorization.DeploymentIdHash
                jtiHash = $authorization.JtiHash
                source = $authorization.Source
                mode = $authorization.Mode
                result = $Result
                completedAtUtc = [DateTime]::UtcNow.ToString("o")
                reconciledOnline = $completed
            }
            Set-ZDProperty $ProfileState.Usage "lastCompletion" $record
            if (-not $completed) {
                Set-ZDProperty $ProfileState.Usage "pendingCompletion" $record
            } else {
                Set-ZDProperty $ProfileState.Usage "pendingCompletion" $null
            }
            Write-ZDUsageState -ProfileState $ProfileState
        } catch {
            Write-WinPELog "AVISO: no se pudo guardar el registro local de finalizacion Pro."
        }
    }
    if ($completed) { $authorization.Token = "" }
    return $completed
}
