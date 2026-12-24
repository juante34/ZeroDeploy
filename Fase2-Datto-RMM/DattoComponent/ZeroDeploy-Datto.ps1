<#
.SYNOPSIS
    Componente PowerShell para Datto RMM (contexto SYSTEM).
    Variables de entrada en Datto RMM:
      - PACK_ZIP_URL   (Opcional)    URL directa a ZeroDeployPack-Datto.zip (solo si no lo adjuntas en Files)
      - COMPUTER_NAME  (Opcional)    Nuevo nombre del equipo; vacio = mantiene el actual
      - SAVE_USER_DATA     (Opcional) "true" / "false" (por defecto false)
      - BACKUP_USERS       (Opcional) Usuarios separados por comas (vacio = todos)
      - EXTRA_BACKUP_PATHS (Opcional) Rutas extra separadas por comas (ej. C:\Correo,C:\Datos)
      - APPS_PROFILE         (Opcional) "Default" o "MandatoryOnly"
      - EXTRA_APPS           (Opcional) IDs/nombres de opcionales por comas
      - INSTALL_ACROBAT      (Opcional) "true" / "false" (por defecto true)
      - INSTALL_DWG_TRUEVIEW (Opcional) "true" / "false" (por defecto true)
      - INSTALL_PDF24        (Opcional) "true" / "false" (por defecto true)
      - INSTALL_KEEPASS      (Opcional) "true" / "false" (por defecto true)
      - INSTALL_7ZIP         (Opcional) "true" / "false" (por defecto true)
      - WIN11_ESD_URL  (Opcional)    URL directa a install.esd/wim; vacio = descarga oficial Microsoft
      - REBOOT_NOW     (Opcional)    "true" / "false" (por defecto true)
#>
$ErrorActionPreference = "Stop"

$logDir = Join-Path $env:ProgramData "ZeroDeploy"
New-Item -ItemType Directory -Path $logDir -Force | Out-Null
$transcriptPath = Join-Path $logDir "Datto_Stage_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
Start-Transcript -Path $transcriptPath -Force | Out-Null

function Write-DattoLog {
    param([string]$Msg)
    Write-Output "[ZeroDeploy-Datto $(Get-Date -Format 'HH:mm:ss')] $Msg"
}

# Comprobacion previa de Antivirus / Antispyware de terceros (abortar si hay proteccion activa que pueda bloquear el staging)
$avItems = @()
try {
    $avItems += Get-CimInstance -Namespace "root\SecurityCenter2" -ClassName AntiVirusProduct -ErrorAction SilentlyContinue
    $avItems += Get-CimInstance -Namespace "root\SecurityCenter2" -ClassName AntiSpywareProduct -ErrorAction SilentlyContinue
} catch { }

$thirdPartyAv = $avItems | Where-Object {
    $_.displayName -and $_.displayName -notmatch "Windows Defender|Microsoft Defender"
} | Group-Object displayName | ForEach-Object { $_.Group[0] }

$avRegex = "WatchGuard|Cytomic|Adaptive Defense|Panda Endpoint|Panda Protection|Panda Security|Panda Antivirus|Panda 360"

$wgService = Get-Service -ErrorAction SilentlyContinue | Where-Object {
    $_.Status -eq "Running" -and
    $_.DisplayName -notmatch "Systems Management|Cloud Systems|Datto" -and
    ($_.Name -match "^(PSANHost|PSUAService|EPDR|WatchGuard|WGAgent)" -or $_.DisplayName -match $avRegex)
} | Select-Object -First 1

$wgDetected = $thirdPartyAv | Where-Object {
    $_.displayName -match $avRegex -and $_.displayName -notmatch "Systems Management|Cloud Systems|Datto"
} | Select-Object -First 1
if ($wgDetected -or $wgService) {
    $wgName = if ($wgDetected) { $wgDetected.displayName } else { $wgService.DisplayName }
    $msg = "ABORTADO: Se ha detectado '$wgName' activo en el equipo. Desinstala la proteccion desde su consola antes de lanzar el despliegue para evitar bloqueos (ej. error 800A0046)."
    Write-DattoLog $msg
    Write-Error $msg
    Stop-Transcript | Out-Null
    exit 1
}

foreach ($av in $thirdPartyAv) {
    Write-DattoLog "Antivirus/Antispyware de terceros detectado: $($av.displayName)"
    $uninst = Get-ItemProperty "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*", "HKLM:\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*" -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like "*$($av.displayName)*" -and $_.PSChildName -match '^\{[0-9A-Fa-f-]+\}$' } | Select-Object -First 1
    if ($uninst) {
        Write-DattoLog "Intentando desinstalacion silenciosa de $($uninst.DisplayName)..."
        Start-Process -FilePath "msiexec.exe" -ArgumentList "/x $($uninst.PSChildName) /qn /norestart" -Wait | Out-Null
    }
}

$PackZipUrl   = $env:PACK_ZIP_URL
$ComputerName = $env:COMPUTER_NAME
$SaveUserData     = ($env:SAVE_USER_DATA -match '^(true|1|si|yes)$')
$BackupUsersRaw   = $env:BACKUP_USERS
$ExtraPathsRaw    = $env:EXTRA_BACKUP_PATHS
$AppsProfile      = if ($env:APPS_PROFILE -eq "MandatoryOnly") { "MandatoryOnly" } else { "Default" }
$ExtraAppsRaw     = $env:EXTRA_APPS
$Win11EsdUrl  = $env:WIN11_ESD_URL
$RebootNow    = if ([string]::IsNullOrWhiteSpace($env:REBOOT_NOW)) { $true } else { ($env:REBOOT_NOW -match '^(true|1|si|yes)$') }

$localAttachedZip = Get-ChildItem -Path (Get-Location).Path -Filter "ZeroDeployPack*.zip" -ErrorAction SilentlyContinue | Select-Object -First 1

if (-not $localAttachedZip -and [string]::IsNullOrWhiteSpace($PackZipUrl)) {
    Write-Error "No hay adjunto ZeroDeployPack*.zip ni variable PACK_ZIP_URL configurada en Datto RMM."
    exit 1
}

$workDir = Join-Path $env:ProgramData "ZeroDeploy_DattoTmp"
$zipFile = Join-Path $workDir "ZeroDeployPack.zip"
$packDir = Join-Path $workDir "Pack"

try {
    if (Test-Path $workDir) { Remove-Item -Path $workDir -Recurse -Force }
    New-Item -ItemType Directory -Path $packDir -Force | Out-Null

    if ($localAttachedZip) {
        Write-DattoLog "Usando paquete adjunto en Datto RMM: $($localAttachedZip.Name)..."
        Copy-Item -Path $localAttachedZip.FullName -Destination $zipFile -Force
    } else {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Write-DattoLog "Descargando paquete ZeroDeploy desde $PackZipUrl..."
        (New-Object System.Net.WebClient).DownloadFile($PackZipUrl, $zipFile)
    }

    Write-DattoLog "Extrayendo paquete..."
    Expand-Archive -Path $zipFile -DestinationPath $packDir -Force
    Remove-Item -Path $zipFile -Force -ErrorAction SilentlyContinue

    # Extraer paquete primero para disponer de Show-UserToast.ps1 e imagenes
    $stageScript = Get-ChildItem -Path $packDir -Filter "Stage-ZeroDeploy.ps1" -Recurse | Select-Object -First 1
    if (-not $stageScript) {
        throw "No se encontro Stage-ZeroDeploy.ps1 dentro del paquete."
    }
    $packRoot = Split-Path -Parent $stageScript.FullName
    if (Test-Path (Join-Path $packRoot "boot\boot.wim")) {
        $sourcePackPath = $packRoot
    } elseif (Test-Path (Join-Path $packDir "ZeroDeployPack\boot\boot.wim")) {
        $sourcePackPath = Join-Path $packDir "ZeroDeployPack"
    } else {
        throw "No se encontro la estructura boot\boot.wim dentro del paquete."
    }

    # Notificar al usuario activo (sin consola negra) antes de empezar descargas pesadas
    $toastScript = Get-ChildItem -Path $packDir -Filter "Show-UserToast.ps1" -Recurse | Select-Object -First 1
    if ($toastScript) {
        Write-DattoLog "Enviando notificacion Toast al usuario..."
        $avatar = Join-Path (Get-Location).Path "Avatar.png"
        if (-not (Test-Path $avatar)) { $avatar = Join-Path $sourcePackPath "PostInstall\Assets\toast-avatar.png" }
        $hero   = Join-Path (Get-Location).Path "hero.jpg"
        if (-not (Test-Path $hero)) { $hero = Join-Path $sourcePackPath "PostInstall\Assets\toast-hero.jpg" }
        & $toastScript.FullName `
            -Titulo "Actualización de equipo iniciada" `
            -Cuerpo "El departamento de Sistemas ha iniciado la reinstalación de tu equipo." `
            -Importante "1. Enchufa el cargador. 2. Mantén conexión a Internet. 3. Guarda tus trabajos abiertos antes del reinicio." `
            -TextoBoton "Entendido" `
            -AvatarPath $avatar `
            -HeroPath $hero
    } else {
        Write-DattoLog "AVISO: No se encontro Show-UserToast.ps1 dentro del paquete (revisa que hayas subido el ZeroDeployPack-Datto.zip nuevo)."
    }

    # Sobrescribir instaladores si se han adjuntado archivos sueltos actualizados en el componente de Datto RMM
    $componentDir = (Get-Location).Path
    $installersDst = Join-Path $sourcePackPath "PostInstall\Installers"
    $routingRules = @(
        @{ Filter = "Agent*.exe";        SubDir = "DattoRMM";     ReplacePattern = "*.exe" },
        @{ Filter = "Salvapantallas.scr";SubDir = "Branding";     ReplacePattern = "" },
        @{ Filter = "Logo.jpg";          SubDir = "Branding";     ReplacePattern = "" },
        @{ Filter = "*.pdf";             SubDir = "DesktopFiles"; ReplacePattern = "" }
    )
    foreach ($rule in $routingRules) {
        $matches = Get-ChildItem -Path $componentDir -Filter $rule.Filter -File -ErrorAction SilentlyContinue
        if ($matches) {
            $targetSub = Join-Path $installersDst $rule.SubDir
            New-Item -ItemType Directory -Path $targetSub -Force | Out-Null
            if ($rule.ReplacePattern) {
                Remove-Item -Path (Join-Path $targetSub $rule.ReplacePattern) -Force -ErrorAction SilentlyContinue
            }
            foreach ($m in $matches) {
                Write-DattoLog "Adjunto Datto detectado: $($m.Name) -> Installers\$($rule.SubDir)\"
                Copy-Item -Path $m.FullName -Destination (Join-Path $targetSub $m.Name) -Force
            }
        }
    }

    # Descargar install.esd si no viene incluido en el zip
    $esdTarget = Join-Path $sourcePackPath "sources\install.esd"
    $wimTarget = Join-Path $sourcePackPath "sources\install.wim"
    if (-not (Test-Path $esdTarget) -and -not (Test-Path $wimTarget)) {
        New-Item -ItemType Directory -Path (Join-Path $sourcePackPath "sources") -Force | Out-Null
        if (-not [string]::IsNullOrWhiteSpace($Win11EsdUrl)) {
            Write-DattoLog "Descargando imagen Windows desde WIN11_ESD_URL..."
            (New-Object System.Net.WebClient).DownloadFile($Win11EsdUrl, $esdTarget)
        } else {
            $getEsdScript = Get-ChildItem -Path $packDir -Filter "Get-Win11ESD.ps1" -Recurse | Select-Object -First 1
            if (-not $getEsdScript) { throw "No se encontro Get-Win11ESD.ps1 para descargar Windows 11." }
            Write-DattoLog "Descargando Windows 11 oficial desde Microsoft..."
            & $getEsdScript.FullName -OutputPath $esdTarget -Language "es-es"
        }
    }

    Write-DattoLog "Lanzando Stage-ZeroDeploy.ps1 (AppsProfile=$AppsProfile, SaveUserData=$SaveUserData, RebootNow=$RebootNow)..."
    $stageParams = @{
        SourcePackagePath = $sourcePackPath
        AppsProfile       = $AppsProfile
    }
    if (-not [string]::IsNullOrWhiteSpace($ExtraAppsRaw)) {
        $stageParams["ExtraApps"] = ($ExtraAppsRaw -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }

    $overrides = @{}
    $optMap = @{
        "acrobat-reader" = $env:INSTALL_ACROBAT
        "dwg-trueview"   = $env:INSTALL_DWG_TRUEVIEW
        "pdf24"          = $env:INSTALL_PDF24
        "keepass"        = $env:INSTALL_KEEPASS
        "7zip"           = $env:INSTALL_7ZIP
    }
    foreach ($k in $optMap.Keys) {
        if (-not [string]::IsNullOrWhiteSpace($optMap[$k])) {
            $overrides[$k] = ($optMap[$k] -match '^(true|1|si|yes)$')
        }
    }
    if ($overrides.Count -gt 0) {
        $stageParams["AppOverrides"] = $overrides
    }
    if (-not [string]::IsNullOrWhiteSpace($ComputerName)) {
        $stageParams["ComputerName"] = $ComputerName.Trim()
    }
    if ($SaveUserData) { $stageParams["SaveUserData"] = $true }
    if (-not [string]::IsNullOrWhiteSpace($BackupUsersRaw)) {
        $stageParams["BackupUsers"] = ($BackupUsersRaw -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }
    if (-not [string]::IsNullOrWhiteSpace($ExtraPathsRaw)) {
        $stageParams["ExtraBackupPaths"] = ($ExtraPathsRaw -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }
    if ($RebootNow)    { $stageParams["RebootNow"] = $true }

    & $stageScript.FullName @stageParams
} finally {
    if (Test-Path $workDir) {
        Remove-Item -Path $workDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    Stop-Transcript | Out-Null
}
