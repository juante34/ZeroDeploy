<#
.SYNOPSIS
    Genera boot.wim personalizado de WinPE usando Windows ADK.
    Incluye PowerShell, DISM, WMI/Storage, HTA para la GUI ZeroDeploy,
    soporte Secure Boot/BitLocker y la clave publica que verifica perfiles USB.
.EXAMPLE
    .\Build-WinPE.ps1 -OutputBootDir "C:\ZeroDeployPack\boot" -UsbPublicKeyPath "C:\ZeroDeploy\usb-profile-public-key.txt" -EntitlementPublicKeysPath "C:\ZeroDeploy\entitlement-public-keys.json" -LicensingApiBaseUrl "https://api.example.invalid"
    Sin claves/endpoint de licencia la build sigue sirviendo Free, pero Pro
    comercial falla cerrado en WinPE. -AllowProLab crea una build de
    laboratorio marcada (pro-lab); nunca usarla como comercial.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$OutputBootDir,

    # Vacio = autodetectar (registro KitsRoot10, WinPERoot/DandIRoot,
    # InstallLocation y rutas conocidas). Una ruta personalizada valida
    # se usa tal cual; no se exige la ruta por defecto de Microsoft.
    [string]$AdkWinPeRoot = "",
    [string]$DismPath = "",

    # Por defecto, Drivers\WinPE (almacenamiento/red minimos) si contiene INF.
    [string]$DriversFolder = "",

    [string]$UsbPublicKeyPath = "",

    # JWK EC P-256 por kid para entitlement/deployment JWT ES256. Se fija
    # dentro de boot.wim; el USB no puede sustituir la clave de confianza.
    [string]$EntitlementPublicKeysPath = "",

    # Endpoint de licencias fijado en boot.wim (https). Sin el, Pro solo
    # puede usar token preemitido/gracia firmada; nunca reserva online.
    [string]$LicensingApiBaseUrl = "",
    [string]$LicensingIssuer = "",
    [string]$LicensingAudience = "",

    # Solo laboratorio: permite perfiles pro-lab en esta build marcada.
    [switch]$AllowProLab
)

$ErrorActionPreference = "Stop"

function Resolve-ZeroDeployAdkWinPeRoot {
    param([string]$RequestedRoot)
    $candidates = @()
    if ($RequestedRoot) { $candidates += $RequestedRoot }
    if ($env:WinPERoot) { $candidates += (Join-Path $env:WinPERoot "amd64") }
    if ($env:DandIRoot) {
        $candidates += (Join-Path (Split-Path -Parent $env:DandIRoot) "Windows Preinstallation Environment\amd64")
    }
    foreach ($regPath in @(
        "HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows Kits\Installed Roots")) {
        try {
            $kitsRoot = (Get-ItemProperty -Path $regPath -Name KitsRoot10 -ErrorAction Stop).KitsRoot10
            if ($kitsRoot) {
                $candidates += (Join-Path $kitsRoot "Assessment and Deployment Kit\Windows Preinstallation Environment\amd64")
            }
        } catch { }
    }
    foreach ($uninstallRoot in @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall")) {
        try {
            Get-ChildItem $uninstallRoot -ErrorAction Stop | ForEach-Object {
                $props = Get-ItemProperty $_.PsPath -ErrorAction SilentlyContinue
                if ($props.DisplayName -match "Assessment and Deployment Kit|Windows PE.*Add-on" -and $props.InstallLocation) {
                    $loc = ([string]$props.InstallLocation).TrimEnd('\')
                    if ($loc -match "Assessment and Deployment Kit$") {
                        $candidates += (Join-Path $loc "Windows Preinstallation Environment\amd64")
                    } else {
                        $candidates += (Join-Path $loc "Assessment and Deployment Kit\Windows Preinstallation Environment\amd64")
                    }
                }
            }
        } catch { }
    }
    foreach ($pf in @(${env:ProgramFiles(x86)}, $env:ProgramFiles, "C:\Program Files (x86)", "C:\Program Files")) {
        if ($pf) { $candidates += (Join-Path $pf "Windows Kits\10\Assessment and Deployment Kit\Windows Preinstallation Environment\amd64") }
    }
    foreach ($candidate in ($candidates | Select-Object -Unique)) {
        $wim = @("en-us\winpe.wim", "es-es\winpe.wim") |
            ForEach-Object { Join-Path $candidate $_ } |
            Where-Object { Test-Path $_ } | Select-Object -First 1
        if (-not $wim -and (Test-Path $candidate)) {
            $wim = Get-ChildItem $candidate -Directory -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -notin @("Media", "WinPE_OCs") } |
                ForEach-Object { Join-Path $_.FullName "winpe.wim" } |
                Where-Object { Test-Path $_ } | Select-Object -First 1
        }
        if ($wim -and (Test-Path (Join-Path $candidate "Media\Boot\boot.sdi")) -and
            (Test-Path (Join-Path $candidate "Media\EFI\Boot\bootx64.efi"))) {
            return [PSCustomObject]@{ Root = $candidate; WinPeWim = $wim }
        }
    }
    throw "No se encontro una instalacion completa de Windows ADK + complemento WinPE amd64 (winpe.wim, Media\Boot\boot.sdi y Media\EFI\Boot\bootx64.efi). Raices evaluadas: $($candidates -join '; '). Instala o repara ambos desde el Builder; no hace falta desinstalar ni usar la ruta por defecto."
}
$resolvedAdk = Resolve-ZeroDeployAdkWinPeRoot -RequestedRoot $AdkWinPeRoot
$AdkWinPeRoot = $resolvedAdk.Root
if (-not $DismPath -or -not (Test-Path $DismPath)) {
    $adkRootFromWinPe = Split-Path -Parent (Split-Path -Parent $AdkWinPeRoot)
    $dismCandidates = @(
        (Join-Path $adkRootFromWinPe "Deployment Tools\amd64\DISM\dism.exe"),
        (Join-Path $adkRootFromWinPe "Deployment Tools\DISM\dism.exe")
    )
    if ($env:DISMRoot) { $dismCandidates = @((Join-Path $env:DISMRoot "dism.exe")) + $dismCandidates }
    $DismPath = $dismCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $DismPath) {
        $systemDism = Get-Command dism.exe -ErrorAction SilentlyContinue
        if ($systemDism) { $DismPath = $systemDism.Source }
    }
    if (-not $DismPath) { throw "No se encontro DISM del ADK ni del sistema. Repara Deployment Tools desde el Builder." }
}
Write-Host "ADK WinPE detectado en: $AdkWinPeRoot"
Write-Host "DISM: $DismPath"


$baseWim = $resolvedAdk.WinPeWim
$ocRoot  = Join-Path $AdkWinPeRoot "WinPE_OCs"
$bootSdi = Join-Path $AdkWinPeRoot "Media\Boot\boot.sdi"
$applyScriptSrc = Join-Path $PSScriptRoot "WinPE\Apply-ZeroDeployImage.ps1"
$licensingScriptSrc = Join-Path $PSScriptRoot "WinPE\ZeroDeploy-Licensing.ps1"
$htaSrc = Join-Path $PSScriptRoot "WinPE\ZeroDeploy-WinPE.hta"

if (-not (Test-Path $baseWim)) {
    throw "No se encuentra winpe.wim en '$baseWim'. Instala Windows ADK + complemento WinPE."
}
if (-not (Test-Path $applyScriptSrc)) { throw "No se encuentra $applyScriptSrc" }
if (-not (Test-Path $licensingScriptSrc)) { throw "No se encuentra $licensingScriptSrc" }
if ($EntitlementPublicKeysPath) {
    if (-not (Test-Path $EntitlementPublicKeysPath)) {
        throw "No se encuentra el archivo de claves de licencia $EntitlementPublicKeysPath"
    }
    try { $keysDoc = Get-Content $EntitlementPublicKeysPath -Raw | ConvertFrom-Json }
    catch { throw "entitlement-public-keys.json no es JSON valido." }
    $keyEntries = @()
    if ($keysDoc.keys) { $keyEntries = @($keysDoc.keys) }
    elseif ($keysDoc -is [System.Array]) { $keyEntries = @($keysDoc) }
    else {
        foreach ($prop in @($keysDoc.PSObject.Properties)) {
            $keyEntries += [PSCustomObject]@{ kid = $prop.Name; x = $prop.Value.x; y = $prop.Value.y }
        }
    }
    if ($keyEntries.Count -eq 0) { throw "entitlement-public-keys.json no contiene claves." }
    foreach ($entry in $keyEntries) {
        if (-not $entry.kid -or -not $entry.x -or -not $entry.y -or
            [string]$entry.kid -match 'REPLACE_WITH' -or
            [string]$entry.x -match 'REPLACE_WITH' -or
            [string]$entry.y -match 'REPLACE_WITH') {
            throw "entitlement-public-keys.json contiene una clave incompleta o placeholder."
        }
        foreach ($coordinate in @([string]$entry.x, [string]$entry.y)) {
            $padded = $coordinate.TrimEnd('=').Replace('-', '+').Replace('_', '/')
            switch ($padded.Length % 4) { 2 { $padded += "==" } 3 { $padded += "=" } }
            try { $decoded = [Convert]::FromBase64String($padded) }
            catch { throw "Una coordenada JWK de licencia no es base64url valida." }
            if ($decoded.Length -ne 32) {
                throw "Una coordenada JWK de licencia no es P-256 (32 bytes)."
            }
        }
    }
} else {
    Write-Warning "Sin -EntitlementPublicKeysPath: Pro comercial fallara cerrado en WinPE (Free no se ve afectado)."
}
if ($LicensingApiBaseUrl) {
    $licensingUri = $null
    if ($LicensingApiBaseUrl -match 'REPLACE_WITH' -or
        -not [Uri]::TryCreate($LicensingApiBaseUrl, [UriKind]::Absolute, [ref]$licensingUri) -or
        $licensingUri.Scheme -ne "https" -or $licensingUri.UserInfo -or
        $licensingUri.Query -or $licensingUri.Fragment -or
        $licensingUri.Host -match '(?i)(^|\.)(invalid|example|localhost)$') {
        throw "-LicensingApiBaseUrl debe ser una URL https real, sin credenciales ni query."
    }
} else {
    Write-Warning "Sin -LicensingApiBaseUrl: no habra reserva online Pro; solo token preemitido/gracia firmada."
}
if ($AllowProLab) {
    Write-Warning "Build de LABORATORIO marcada (-AllowProLab): acepta pro-lab. No distribuir como comercial."
}
if (-not (Test-Path $htaSrc)) { throw "No se encuentra la GUI WinPE $htaSrc" }
if ([string]::IsNullOrWhiteSpace($UsbPublicKeyPath)) {
    $candidate = Join-Path (Split-Path -Parent $PSScriptRoot) "usb-profile-public-key.txt"
    if (Test-Path $candidate) { $UsbPublicKeyPath = $candidate }
}
if ([string]::IsNullOrWhiteSpace($UsbPublicKeyPath) -or -not (Test-Path $UsbPublicKeyPath)) {
    throw "Falta usb-profile-public-key.txt. Abre el Builder y guarda la configuracion USB antes de construir WinPE; la clave publica debe quedar fijada dentro de boot.wim."
}

# Temporal aleatorio: una ruta predecible en %TEMP% permite a otro proceso
# local plantar archivos que acaben dentro de boot.wim.
$workDir = Join-Path $env:TEMP ("ZeroDeploy_WinPEBuild-" + [Guid]::NewGuid().ToString("N"))
$mountDir = Join-Path $workDir "Mount"
New-Item -ItemType Directory -Path $mountDir -Force | Out-Null
New-Item -ItemType Directory -Path $OutputBootDir -Force | Out-Null

# Construir a temporal: un fallo no debe dejar un boot.wim parcial con
# timestamp nuevo que el Builder crea listo.
$targetWim = Join-Path $workDir "boot.wim"
Copy-Item -Path $baseWim -Destination $targetWim -Force
Copy-Item -Path $bootSdi -Destination (Join-Path $OutputBootDir "boot.sdi") -Force

Write-Host "[1/5] Montando winpe.wim..."
& $DismPath /Mount-Image /ImageFile:"$targetWim" /Index:1 /MountDir:"$mountDir"
if ($LASTEXITCODE -ne 0) { throw "Error montando boot.wim" }

$committed = $false
try {
    Write-Host "[2/5] Instalando paquetes WinPE (PowerShell, HTA, DISM, Storage, SecureStartup)..."
    # El orden importa: dependencias primero. HTA es la GUI soportada en WinPE;
    # WPF no esta soportado en WinPE y WinForms puede no cargar segun la imagen.
    $packages = @(
        @{ Name = "WinPE-WMI.cab"; Required = $true },
        @{ Name = "WinPE-NetFX.cab"; Required = $true },
        @{ Name = "WinPE-Scripting.cab"; Required = $true },
        @{ Name = "WinPE-PowerShell.cab"; Required = $true },
        @{ Name = "WinPE-StorageWMI.cab"; Required = $true },
        @{ Name = "WinPE-DismCmdlets.cab"; Required = $true },
        @{ Name = "WinPE-HTA.cab"; Required = $true },
        @{ Name = "WinPE-SecureStartup.cab"; Required = $true },
        @{ Name = "WinPE-EnhancedStorage.cab"; Required = $true },
        @{ Name = "WinPE-FMAPI.cab"; Required = $false },
        @{ Name = "WinPE-FontSupport-WinRE.cab"; Required = $false }
    )
    foreach ($package in $packages) {
        $candidates = @(
            (Join-Path $ocRoot $package.Name),
            (Join-Path $ocRoot "en-us\$($package.Name)")
        )
        $cab = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
        if (-not $cab) {
            if ($package.Required) {
                throw "Falta el paquete WinPE obligatorio $($package.Name) en '$ocRoot'. Revisa que ADK y complemento WinPE sean de la misma version."
            }
            Write-Warning "Paquete opcional no encontrado, se omite: $($package.Name)"
            continue
        }
        Write-Host "  + $($package.Name)"
        & $DismPath /Image:"$mountDir" /Add-Package /PackagePath:"$cab" | Out-Null
        if ($LASTEXITCODE -ne 0) {
            if ($package.Required) { throw "DISM no pudo instalar $($package.Name) (codigo $LASTEXITCODE)." }
            Write-Warning "No se pudo instalar el paquete opcional $($package.Name) (codigo $LASTEXITCODE); se continua."
        }
    }

    if ([string]::IsNullOrWhiteSpace($DriversFolder)) {
        $defaultWinPeDrivers = Join-Path $PSScriptRoot "Drivers\WinPE"
        if ((Test-Path $defaultWinPeDrivers) -and
            (Get-ChildItem $defaultWinPeDrivers -Filter *.inf -Recurse -File -ErrorAction SilentlyContinue)) {
            $DriversFolder = $defaultWinPeDrivers
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($DriversFolder) -and (Test-Path $DriversFolder)) {
        Write-Host "[3/5] Inyectando drivers de almacenamiento base en WinPE..."
        & $DismPath /Image:"$mountDir" /Add-Driver /Driver:"$DriversFolder" /Recurse | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "DISM no pudo inyectar los drivers WinPE de $DriversFolder (codigo $LASTEXITCODE). Sin driver de almacenamiento WinPE puede no ver el NVMe (VMD/RST) y elegir otro disco: no se genera un boot.wim a medias."
        }
    } else {
        Write-Host "[3/5] Sin carpeta de drivers base; se usan los drivers incluidos en WinPE."
    }

    Write-Host "[4/5] Configurando teclado es-ES, GUI HTA, motor y clave publica USB..."
    & $DismPath /Image:"$mountDir" /Set-InputLocale:0c0a:0000040a | Out-Null

    $zeroDeployDir = Join-Path $mountDir "Windows\System32\ZeroDeploy"
    New-Item -ItemType Directory -Path $zeroDeployDir -Force | Out-Null
    Copy-Item -Path $applyScriptSrc -Destination (Join-Path $mountDir "Windows\System32\Apply-ZeroDeployImage.ps1") -Force
    Copy-Item -Path $htaSrc -Destination (Join-Path $zeroDeployDir "ZeroDeploy-WinPE.hta") -Force
    # Modulo de drivers y generador autounattend v5 tambien dentro de
    # boot.wim (respaldo si el paquete del USB va incompleto). La copia
    # que manda en despliegue es la del _DeployStage\Drivers.
    $driverScriptSrc = Join-Path $PSScriptRoot "Drivers\Get-ZeroDeployDrivers.ps1"
    if (Test-Path $driverScriptSrc) { Copy-Item -Path $driverScriptSrc -Destination $zeroDeployDir -Force }
    # Biblioteca de backup v5 y restauracion tambien en boot.wim (respaldo
    # si el paquete del USB va incompleto; manda la copia del _DeployStage).
    foreach ($backupScript in @("ZeroDeploy-Backup.ps1", "Restore-ZeroDeployBackup.ps1")) {
        $backupScriptSrc = Join-Path $PSScriptRoot "WinPE\$backupScript"
        if (Test-Path $backupScriptSrc) { Copy-Item -Path $backupScriptSrc -Destination $zeroDeployDir -Force }
    }
    $autounattendGenSrc = Join-Path $PSScriptRoot "WinPE\Generate-Autounattend.ps1"
    if (Test-Path $autounattendGenSrc) { Copy-Item -Path $autounattendGenSrc -Destination $zeroDeployDir -Force }
    Copy-Item -Path $UsbPublicKeyPath -Destination (Join-Path $zeroDeployDir "usb-profile-public-key.txt") -Force
    Copy-Item -Path $licensingScriptSrc -Destination (Join-Path $zeroDeployDir "ZeroDeploy-Licensing.ps1") -Force
    if ($EntitlementPublicKeysPath) {
        Copy-Item -Path $EntitlementPublicKeysPath -Destination (Join-Path $zeroDeployDir "entitlement-public-keys.json") -Force
    }
    # Config publica fijada en boot.wim (sin secretos): endpoint https,
    # issuer y audience. Sin endpoint, Pro solo usa token preemitido/
    # gracia firmada; el USB no puede sustituir esta config.
    $licensingConfig = [ordered]@{
        apiBaseUrl = $LicensingApiBaseUrl.TrimEnd('/')
        issuer = if ($LicensingIssuer) { $LicensingIssuer } else { "zerodeploy-cloudapi" }
        audience = $LicensingAudience
    }
    Set-Content -Path (Join-Path $zeroDeployDir "licensing-config.json") `
        -Value ($licensingConfig | ConvertTo-Json -Depth 4) -Encoding UTF8
    if ($AllowProLab) {
        Set-Content -Path (Join-Path $zeroDeployDir "allow-pro-lab.txt") `
            -Value "LABORATORIO: esta build acepta perfiles pro-lab. No es valida como Pro comercial." -Encoding ASCII
    }

    # startnet no debe terminar tras PowerShell: si el motor sale o falla, WinPE
    # podria reiniciar. cmd /k deja la consola abierta esperando al usuario.
    # El unico reinicio del flujo es el boton Reiniciar ahora de la GUI final.
    $startnet = @"
@echo off
wpeinit
wpeutil SetKeyboardLayout 0c0a:0000040a
powershell.exe -NoProfile -ExecutionPolicy Bypass -File X:\Windows\System32\Apply-ZeroDeployImage.ps1
echo.
echo ZeroDeploy ha terminado o se ha detenido. El equipo no se reiniciara solo.
echo Escribe exit solo si quieres cerrar esta consola manualmente.
cmd.exe /k
"@
    Set-Content -Path (Join-Path $mountDir "Windows\System32\startnet.cmd") -Value $startnet -Encoding ASCII

    # Validar contenido esencial antes de guardar.
    foreach ($essential in @("Windows\System32\startnet.cmd",
                             "Windows\System32\Apply-ZeroDeployImage.ps1",
                             "Windows\System32\ZeroDeploy\ZeroDeploy-WinPE.hta",
                             "Windows\System32\ZeroDeploy\usb-profile-public-key.txt",
                             "Windows\System32\ZeroDeploy\ZeroDeploy-Licensing.ps1")) {
        if (-not (Test-Path (Join-Path $mountDir $essential))) {
            throw "boot.wim incompleto: falta $essential. No se reemplaza el anterior."
        }
    }
    if ($EntitlementPublicKeysPath -and
        -not (Test-Path (Join-Path $mountDir "Windows\System32\ZeroDeploy\entitlement-public-keys.json"))) {
        throw "boot.wim incompleto: faltan las claves de licencia fijadas. No se reemplaza el anterior."
    }
    if ($AllowProLab -and
        -not (Test-Path (Join-Path $mountDir "Windows\System32\ZeroDeploy\allow-pro-lab.txt"))) {
        throw "boot.wim incompleto: falta la marca de laboratorio. No se reemplaza el anterior."
    }
    Write-Host "[5/5] Guardando y desmontando boot.wim..."
    & $DismPath /Unmount-Image /MountDir:"$mountDir" /Commit
    if ($LASTEXITCODE -ne 0) { throw "Error guardando boot.wim (codigo $LASTEXITCODE)" }
    $committed = $true
    Move-Item -Path $targetWim -Destination (Join-Path $OutputBootDir "boot.wim") -Force
}
finally {
    if (-not $committed -and (Test-Path $mountDir)) {
        Write-Warning "La construccion WinPE fallo; desmontando sin guardar cambios."
        & $DismPath /Unmount-Image /MountDir:"$mountDir" /Discard | Out-Null
        & $DismPath /Cleanup-Wim | Out-Null
    }
}

$publicKeyHash = (Get-FileHash -Path $UsbPublicKeyPath -Algorithm SHA256).Hash.ToLowerInvariant()
Set-Content -Path (Join-Path $OutputBootDir "usb-public-key.sha256") -Value $publicKeyHash -Encoding ASCII
Write-Host "WinPE generado correctamente en: $OutputBootDir"
if ($EntitlementPublicKeysPath) {
    $entitlementKeysHash = (Get-FileHash -Path $EntitlementPublicKeysPath -Algorithm SHA256).Hash.ToLowerInvariant()
    Set-Content -Path (Join-Path $OutputBootDir "entitlement-public-keys.sha256") -Value $entitlementKeysHash -Encoding ASCII
}
# Marcador para que el Builder detecte boot.wim desactualizado si cambia
# el endpoint configurado (vacio = sin reserva online).
Set-Content -Path (Join-Path $OutputBootDir "licensing-api-base.txt") `
    -Value $LicensingApiBaseUrl.TrimEnd('/') -Encoding ASCII
Write-Host "GUI HTA, clave publica USB y modulo de licencias fijados dentro de boot.wim."
