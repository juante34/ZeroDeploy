<#
.SYNOPSIS
    Sincroniza apps.json, Assets, Installers y scripts WinPE hacia la carpeta
    distribuible ZeroDeployPack, aplicando el gating Free/Pro (USB primero).

    Free (defecto): solo USB de taller, máximo 10 despliegues, marca
    ZeroDeploy, sin dominio, sin scripts/instaladores personalizados, sin
    archivos de escritorio personalizados y solo apps predefinidas del
    catálogo Winget. Lo Pro se conserva en la carpeta de trabajo, pero NO
    viaja en el paquete.
    Pro comercial ("pro-tech"/"pro-msp"): viaja todo lo configurado y el
    entitlement USB (entitlement.jwt, scope=usb ligado a
    profileHash=SHA256 de los bytes exactos de usb-profile.json +
    usbIdHash + mode) + tokens offline preemitidos si el Builder los
    emitio para ESTE perfil/pendrive; si no coinciden, no viajan.
    WinPE exige reserva/token/gracia firmada antes de borrar.
    Pro de laboratorio ("pro-lab", sin activacion real): viaja todo lo
    configurado, pero solo despliega en builds WinPE de laboratorio
    marcadas; no es valido como comercial.

    El paquete debe coincidir con el perfil USB firmado v2 generado por el
    Builder; si apps.json se editó a mano y ya no coincide, se detiene y se
    pide guardar desde el Builder.
#>
$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot
$pack = Join-Path $root "ZeroDeployPack"
$freeMaxDeployments = 10

New-Item -ItemType Directory -Path "$pack\PostInstall", "$pack\WinPE" -Force | Out-Null

if (-not (Test-Path "$root\usb-profile.json")) {
    throw "Falta usb-profile.json. Guarda la configuracion desde ZeroDeploy Builder para generar el perfil USB firmado."
}
$config = Get-Content "$root\apps.json" -Raw | ConvertFrom-Json
$profile = Get-Content "$root\usb-profile.json" -Raw | ConvertFrom-Json

if ($profile.version -ne 2) {
    throw "El perfil USB es de una version antigua (v$($profile.version)). Guarda la configuracion desde el Builder actual para generar un perfil v2 con plan Free/Pro."
}

$edition = "free"
if ($config.license -and $config.license.edition) { $edition = ([string]$config.license.edition).Trim().ToLowerInvariant() }
if ($edition -notin @("free", "pro-tech", "pro-msp", "pro-lab")) { $edition = "free" }
$isPro = ($edition -in @("pro-tech", "pro-msp", "pro-lab"))
$isCommercialPro = ($edition -in @("pro-tech", "pro-msp"))

if ([string]$profile.edition -ne $edition) {
    throw "El plan de apps.json ($edition) no coincide con el perfil USB firmado ($($profile.edition)). Guarda la configuracion desde ZeroDeploy Builder para regenerar el perfil."
}

$freeCatalog = @{
    "chrome" = "Google.Chrome"; "7zip" = "7zip.7zip"
    "acrobat-reader" = "Adobe.Acrobat.Reader.64-bit"; "vlc" = "VideoLAN.VLC"
    "notepad-plus-plus" = "Notepad++.Notepad++"; "firefox" = "Mozilla.Firefox"
}
function Test-FreeCatalogApp($app) {
    return ([bool]$app.isPredefined -and
        [string]$app.installerType -eq "Winget" -and
        $freeCatalog.ContainsKey([string]$app.id) -and
        [string]$app.wingetId -eq $freeCatalog[[string]$app.id] -and
        [string]::IsNullOrWhiteSpace([string]$app.localPath) -and
        [string]::IsNullOrWhiteSpace([string]$app.chocoId) -and
        [string]::IsNullOrWhiteSpace([string]$app.arguments))
}

$allApps = @($config.apps)
$includedApps = if ($isPro) { $allApps } else { @($allApps | Where-Object { Test-FreeCatalogApp $_ }) }

# Coherencia paquete <-> perfil firmado: el catálogo permitido firmado debe
# ser exactamente el que viaja en el pack.
$allowedIds = @($profile.allowedAppIds | ForEach-Object { [string]$_ } | Sort-Object)
$includedIds = @($includedApps | ForEach-Object { [string]$_.id } | Sort-Object)
if (($allowedIds -join ",") -ne ($includedIds -join ",")) {
    throw "Las aplicaciones del paquete no coinciden con el perfil USB firmado. Guarda la configuracion desde ZeroDeploy Builder (plan $edition) y vuelve a sincronizar."
}

# apps.json del paquete: en Free se fuerza marca ZeroDeploy, sin dominio y
# perfil taller/10; en Pro viaja la configuración tal cual.
$packConfig = $config
if (-not $isPro) {
    $packConfig.branding.companyName = "ZeroDeploy"
    $packConfig.branding.logoPath = "Assets\zerodeploy-default.png"
    $packConfig.branding.accentColor = "#0078FF"
    $packConfig.branding.title = "Configuracion Automatica del Equipo"
    $packConfig.branding.subtitle = "Estamos preparando tu ordenador con las herramientas necesarias. Por favor, no apagues el equipo."
    $packConfig.defaultDomain = ""
    $packConfig.usbProfile = [PSCustomObject]@{
        mode = "workshop"
        maxInstallations = $freeMaxDeployments
        expiresOn = $null
    }
    if ($profile.mode -ne "workshop" -or $null -eq $profile.maxInstallations -or [int]$profile.maxInstallations -gt $freeMaxDeployments) {
        throw "Perfil Free no valido: debe ser taller con maximo $freeMaxDeployments despliegues. Guarda la configuracion desde el Builder en plan Free."
    }
}
$packConfig.apps = @($includedApps)
# El PIN de salida IT nunca viaja en claro en el USB: solo su hash.
if ($packConfig.emergencyExitPin) {
    $pinBytes = [System.Text.Encoding]::UTF8.GetBytes(
        "zerodeploy-pin-v1:" + [string]$packConfig.emergencyExitPin)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $pinHash = ([BitConverter]::ToString($sha.ComputeHash($pinBytes))).Replace("-","").ToLowerInvariant() }
    finally { $sha.Dispose() }
    if ($packConfig.PSObject.Properties.Name -contains "emergencyExitPinHash") {
        $packConfig.emergencyExitPinHash = $pinHash
    } else {
        $packConfig | Add-Member -NotePropertyName emergencyExitPinHash -NotePropertyValue $pinHash
    }
    $packConfig.emergencyExitPin = ""
}
$packConfig | ConvertTo-Json -Depth 10 | Set-Content -Path "$pack\PostInstall\apps.json" -Encoding UTF8
# Datto/RMM es fase 2 separada: ningun deploy-meta.json en el pack USB.
if (Test-Path "$pack\deploy-meta.json") { Remove-Item "$pack\deploy-meta.json" -Force }
foreach ($stale in @("$pack\PostInstall\deploy-meta.json", "$pack\PostInstall\usb-deploy-state.json",
                     "$pack\PostInstall\driver-state.json")) {
    if (Test-Path $stale) { Remove-Item $stale -Force }
}
if (Test-Path "$pack\PostInstall\DriverPack") { Remove-Item "$pack\PostInstall\DriverPack" -Recurse -Force }

Copy-Item -Force "$root\usb-profile.json" "$pack\usb-profile.json"
# Entitlement USB/tokens Pro: los emite el Builder contra la API y viajan
# en la raiz del _DeployStage. Solo viajan si corresponden a ESTE perfil
# (profileHash = SHA256 de los bytes exactos de usb-profile.json, unica
# fuente), pendrive (reservation.usbIdHash), modo y plan; un entitlement
# de otro USB/perfil se retira del pack en vez de viajar caducado.
# No son codigo de confianza: WinPE verifica la firma ES256 con la clave
# fijada en boot.wim y el manifiesto firmado cubre ambos archivos.
function ConvertFrom-JwtPayload([string]$Jwt) {
    $parts = $Jwt.Trim().Split('.')
    if ($parts.Count -ne 3) { return $null }
    $padded = $parts[1].TrimEnd('=').Replace('-', '+').Replace('_', '/')
    switch ($padded.Length % 4) { 2 { $padded += "==" } 3 { $padded += "=" } }
    try {
        return ([System.Text.Encoding]::UTF8.GetString(
            [Convert]::FromBase64String($padded)) | ConvertFrom-Json)
    } catch { return $null }
}
$profileHash = (Get-FileHash -Path "$root\usb-profile.json" -Algorithm SHA256).Hash.ToLowerInvariant()
$reservationUsbIdHash = ""
if ($profile.reservation -and $profile.reservation.usbIdHash) {
    $reservationUsbIdHash = ([string]$profile.reservation.usbIdHash).ToLowerInvariant()
}
$entitlementOk = $false
$entitlementSrc = Join-Path $root "entitlement.jwt"
if ($isCommercialPro -and (Test-Path $entitlementSrc)) {
    $claims = ConvertFrom-JwtPayload (Get-Content $entitlementSrc -Raw)
    $nowUnix = [long]([DateTime]::UtcNow - [DateTime]::new(1970,1,1,0,0,0,[DateTimeKind]::Utc)).TotalSeconds
    $entitlementOk = ($null -ne $claims -and
        [string]$claims.scope -eq "usb" -and
        [string]$claims.plan -eq $edition -and
        $claims.deviceBinding -and
        ([string]$claims.deviceBinding.profileHash).ToLowerInvariant() -eq $profileHash -and
        $reservationUsbIdHash -and
        ([string]$claims.deviceBinding.usbIdHash).ToLowerInvariant() -eq $reservationUsbIdHash -and
        [string]$claims.deviceBinding.mode -eq [string]$profile.mode -and
        $claims.exp -and [long]$claims.exp -gt $nowUnix)
}
if ($entitlementOk) {
    Copy-Item -Force $entitlementSrc "$pack\entitlement.jwt"
} elseif (Test-Path "$pack\entitlement.jwt") {
    Remove-Item "$pack\entitlement.jwt" -Force
}
$tokensOk = $false
$tokensSrc = Join-Path $root "offline-deployment-tokens.json"
if ($isCommercialPro -and $profile.mode -in @("supplier", "enduser") -and (Test-Path $tokensSrc)) {
    try {
        $tokensDoc = Get-Content $tokensSrc -Raw | ConvertFrom-Json
        $tokensOk = (([string]$tokensDoc.profileHash).ToLowerInvariant() -eq $profileHash -and
            $reservationUsbIdHash -and
            ([string]$tokensDoc.usbIdHash).ToLowerInvariant() -eq $reservationUsbIdHash -and
            [string]$tokensDoc.mode -eq [string]$profile.mode -and
            @($tokensDoc.tokens).Count -ge 1)
    } catch { $tokensOk = $false }
}
if ($tokensOk) {
    Copy-Item -Force $tokensSrc "$pack\offline-deployment-tokens.json"
} elseif (Test-Path "$pack\offline-deployment-tokens.json") {
    Remove-Item "$pack\offline-deployment-tokens.json" -Force
}
if ($isCommercialPro -and -not $entitlementOk) {
    Write-Warning "Plan $edition sin entitlement USB valido para este perfil/pendrive en el paquete: se emite al pulsar Crear USB con conexion a la API; Create-ZeroDeployUSB se detendra sin el."
}
if ($isCommercialPro -and $profile.mode -in @("supplier", "enduser") -and -not $tokensOk) {
    Write-Warning "USB $edition $($profile.mode) sin tokens offline preemitidos para este perfil/pendrive: se preemiten al crear el USB; sin ellos WinPE exigira red."
}
# Config publica de licencias (sin secretos): claves publicas JWK y
# endpoint/issuer. La copia de confianza va fijada en boot.wim
# (Build-WinPE); esta viaja para diagnostico y cubierta por manifiesto.
foreach ($publicConfig in @("entitlement-public-keys.json", "licensing-config.json")) {
    $src = Join-Path $root $publicConfig
    $dst = Join-Path $pack $publicConfig
    if (Test-Path $src) {
        $raw = Get-Content $src -Raw
        if ($raw -match '"d"\s*:' -or $raw -match '(?i)private|secret|licenseKey') {
            throw "$publicConfig parece contener material privado; no viaja en el paquete. Solo claves publicas/endpoint."
        }
        Copy-Item -Force $src $dst
    } elseif (Test-Path $dst) {
        Remove-Item $dst -Force
    }
}
# El contador pertenece a cada pendrive fisico y lo inicializa Create-ZeroDeployUSB.ps1.
# Nunca debe viajar un contador usado dentro del paquete del Builder.
if (Test-Path "$pack\usb-usage.json") { Remove-Item "$pack\usb-usage.json" -Force }
New-Item -ItemType Directory -Path "$root\Installers\Security", "$root\Installers\DesktopFiles", "$root\Installers\Custom" -Force | Out-Null
Copy-Item -Force "$root\DeployEngine\Show-UserToast.ps1" "$root\Installers\Security\Show-UserToast.ps1"
Copy-Item -Force "$root\DeployEngine\WinPE\unattend.xml", "$root\DeployEngine\WinPE\SetupComplete.cmd", "$root\DeployEngine\WinPE\Set-ZeroDeployLocalAccount.ps1" "$pack\WinPE\"
Copy-Item -Force "$root\DeployEngine\WinPE\Set-ZeroDeployLocalAccount.ps1" "$pack\PostInstall\"
Copy-Item -Force "$root\DeployEngine\WinPE\Cleanup-ZeroDeploy.ps1", "$root\DeployEngine\WinPE\Debloat-Win11.ps1", "$root\DeployEngine\WinPE\Run-FirstLogon.cmd" "$pack\PostInstall\"
Copy-Item -Force "$root\DeployEngine\WinPE\ZeroDeploy-WinPE.hta" "$pack\WinPE\"
# Modulo de licencias: la copia de confianza va dentro de boot.wim
# (Build-WinPE); esta copia en el pack va cubierta por el manifiesto.
Copy-Item -Force "$root\DeployEngine\WinPE\ZeroDeploy-Licensing.ps1" "$pack\WinPE\"
# Backup v5: biblioteca + restauracion viajan en WinPE (backup) y en
# PostInstall (restauracion al perfil en el primer inicio de sesion).
# El gating Free/Pro del backup se verifica en WinPE contra el plan firmado.
Copy-Item -Force "$root\DeployEngine\WinPE\ZeroDeploy-Backup.ps1", "$root\DeployEngine\WinPE\Restore-ZeroDeployBackup.ps1" "$pack\WinPE\"
Copy-Item -Force "$root\DeployEngine\WinPE\ZeroDeploy-Backup.ps1", "$root\DeployEngine\WinPE\Restore-ZeroDeployBackup.ps1" "$pack\PostInstall\"

# Ruta v5 preparada (Windows Setup + autounattend): generador y plantilla
# viajan en el paquete, pero el flujo activo sigue siendo DISM v4. La
# plantilla NO va a la raiz del USB: Setup la detectaria y borraria disco.
Copy-Item -Force "$root\DeployEngine\WinPE\Generate-Autounattend.ps1", "$root\DeployEngine\WinPE\autounattend.xml" "$pack\WinPE\"
# Modulo de drivers OEM propio: el script viaja siempre (Free lo usa para
# Windows Update online; Pro ademas catalogo OEM + cache + DISM offline,
# gated en WinPE por el plan del perfil firmado). La cache de packs
# (Drivers\<Fabricante>\<Modelo>) vive en cada USB y NO se espeja aqui:
# puede pesar GB y es especifica de los modelos ya desplegados.
New-Item -ItemType Directory -Path "$pack\Drivers\WinPE" -Force | Out-Null
Copy-Item -Force "$root\DeployEngine\Drivers\Get-ZeroDeployDrivers.ps1", "$root\DeployEngine\Drivers\README.md", "$root\DeployEngine\Drivers\surface-catalog.example.json" "$pack\Drivers\"
if (Test-Path "$root\DeployEngine\Drivers\surface-catalog.json") {
    Copy-Item -Force "$root\DeployEngine\Drivers\surface-catalog.json" "$pack\Drivers\"
}
# Drivers minimos WinPE (almacenamiento/red) precargados por el tecnico:
# basicos, viajan tambien en Free.
Get-ChildItem "$root\DeployEngine\Drivers\WinPE" -Force -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -ne "README.md" } |
    ForEach-Object { Copy-Item -Force -Recurse $_.FullName "$pack\Drivers\WinPE\" }

function Sync-FolderMirror([string]$Source, [string]$Destination) {
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    & robocopy.exe $Source $Destination /MIR /R:1 /W:1 /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Error sincronizando $Source (codigo $LASTEXITCODE)" }
}

function Clear-PackFolder([string]$Destination) {
    # Solo se vacían carpetas dentro del paquete, nunca la de trabajo:
    # en Free lo personalizado se conserva en origen para cuando haya Pro.
    $packFull = [System.IO.Path]::GetFullPath($pack)
    $destFull = [System.IO.Path]::GetFullPath($Destination)
    if (-not $destFull.StartsWith($packFull, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Ruta fuera del paquete, no se limpia: $Destination"
    }
    if (Test-Path $Destination) { Remove-Item $Destination -Recurse -Force }
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
}

if ($isPro) {
    Sync-FolderMirror "$root\Assets" "$pack\PostInstall\Assets"
    Sync-FolderMirror "$root\Installers" "$pack\PostInstall\Installers"
} else {
    # Free: solo assets de marca ZeroDeploy (logo por defecto y toast).
    Clear-PackFolder "$pack\PostInstall\Assets"
    foreach ($asset in @("zerodeploy-default.png", "toast-avatar.png", "toast-hero.jpg")) {
        $src = Join-Path "$root\Assets" $asset
        if (Test-Path $src) { Copy-Item -Force $src "$pack\PostInstall\Assets\" }
    }
    # Free: solo el toast en Security; Custom/DesktopFiles/Branding vacíos.
    Clear-PackFolder "$pack\PostInstall\Installers\Security"
    Copy-Item -Force "$root\DeployEngine\Show-UserToast.ps1" "$pack\PostInstall\Installers\Security\Show-UserToast.ps1"
    Clear-PackFolder "$pack\PostInstall\Installers\Branding"
    Clear-PackFolder "$pack\PostInstall\Installers\Custom"
    Clear-PackFolder "$pack\PostInstall\Installers\DesktopFiles"
}

$planLabel = if ($edition -eq "pro-tech") { "Pro Tech" } elseif ($edition -eq "pro-msp") { "Pro MSP" } elseif ($edition -eq "pro-lab") { "Pro (laboratorio, no comercial)" } else { "Free" }
Write-Host "ZeroDeployPack sincronizado correctamente en: $pack (plan $planLabel, $($includedApps.Count) app(s) en el paquete)"
if (-not $isPro -and $allApps.Count -gt $includedApps.Count) {
    Write-Host "Plan Free: $($allApps.Count - $includedApps.Count) app(s) personalizada(s) quedan fuera del paquete (se conservan en tu configuracion)."
}
Write-Host "NOTA: El Builder reconstruye WinPE si cambian Apply-ZeroDeployImage.ps1, ZeroDeploy-Licensing.ps1, ZeroDeploy-WinPE.hta, ZeroDeploy-Backup.ps1, la clave publica USB o las claves/endpoint de licencia."
