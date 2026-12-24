<#
.SYNOPSIS
    Ejecutado dentro de WinPE (X:\).
    - Modo remoto/RMM (existe deploy-meta.json, fase 2, fuera del kit USB):
      formatea solo C:\, aplica install.esd e inyecta drivers.
    - Modo USB (sin deploy-meta.json): GUI HTA segun perfil firmado taller/proveedor/usuario, limpia disco interno GPT/UEFI e instala.
    Flujo v4 DISM vigente; la ruta v5 Windows Setup + autounattend esta
    preparada (Generate-Autounattend.ps1) pero aun no activa: ver
    DeployEngine/README-ARQUITECTURA-V5.md.
    Al terminar NO reinicia ni apaga solo: muestra fin de fase 1 y espera a que el usuario pulse Reiniciar ahora.
    Pro comercial: entitlement JWT ES256 + reserva online/token preemitido/
    gracia de taller verificados por ZeroDeploy-Licensing.ps1 dentro de
    boot.wim antes de borrar. Free taller sigue local (10) y pro-lab es
    solo laboratorio marcado, no valido como comercial.
    Backup v5 (ZeroDeploy-Backup.ps1): perfiles/categorias/destino/cifrado
    segun plan; si el backup pedido falla o no cabe, NO se borra el disco
    sin confirmacion explicita adicional. Restauracion al perfil nuevo en
    el primer inicio de sesion (Restore-ZeroDeployBackup.ps1), manteniendo
    la copia en C:\UsersBackup_Restored como respaldo.
    Cuenta local (ver README-LOCAL-ACCOUNT.md): contrato usb-profile.json
    localAccount (username, passwordMode technician|generated|temporary,
    passwordProtected|password, mustChangePassword) con firma separada
    localAccountSignature. Sin firma solo se acepta generado/temporal sin
    clave en el perfil (nunca una clave conocida inyectable editando el
    USB). Proveedor/usuario: temporal y cambio obligatorio al primer
    inicio. La pantalla final no deja reiniciar hasta confirmar que la
    clave esta guardada (casilla HTA o CLAVE GUARDADA en consola).
#>
$ErrorActionPreference = "Stop"

function Write-WinPELog {
    param([string]$Msg)
    $line = "[WinPE $(Get-Date -Format 'HH:mm:ss')] $Msg"
    Write-Host $line
    if ($script:WinPELogFile) {
        try { Add-Content -Path $script:WinPELogFile -Value $line -Encoding UTF8 } catch { }
    }
    if ($script:WinPELogLines) {
        $script:WinPELogLines.Add($line)
        while ($script:WinPELogLines.Count -gt 80) { $script:WinPELogLines.RemoveAt(0) }
        Write-WinPEStatus $Msg
    }
}


$script:WinPEUiDir = "X:\ZeroDeploy"
$script:WinPEUiFile = Join-Path $script:WinPEUiDir "winpe-ui.json"
$script:WinPEResultFile = Join-Path $script:WinPEUiDir "winpe-result.json"
$script:WinPEStatusFile = Join-Path $script:WinPEUiDir "winpe-status.json"
$script:WinPELogLines = New-Object System.Collections.Generic.List[string]
$script:WinPEProgressProcess = $null
$script:WinPEProgressTitle = "Preparando despliegue"
$script:WinPEProgressPercent = 3
$script:WinPECompanyName = "ZeroDeploy"
$script:WinPEAccentColor = "#2563EB"
$script:WinPEMode = "workshop"
$script:WinPEEdition = ""
$script:WinPEPlanLabel = ""
$script:WinPELogoPath = ""
$script:LocalAccountPlan = $null
$script:LocalAccountCreated = $false
$script:LocalPasswordSavedConfirmed = $false
$script:LocalAccountStatePaths = @()
# Solo contiene la clave cuando hay que mostrarla una vez en la pantalla
# final (generada/temporal generada aqui). La clave del tecnico o la
# temporal del perfil nunca se muestra ni se registra.
$script:LocalAdminPassword = ""
$script:WinPEStartedAt = Get-Date
$script:WinPEPhaseIndex = 0
$script:WinPEPhaseName = "Comprobacion"
$script:WinPEDevice = [ordered]@{
    manufacturer = "No detectado"
    model = "No detectado"
    serialNumber = "No detectado"
    targetDisk = "Pendiente de confirmar"
    tpm = "No detectado"
    secureBoot = "No detectado"
    network = "No comprobada"
}
$script:WinPEPhases = @(
    "Comprobacion",
    "Preparacion del disco",
    "Aplicacion de Windows",
    "Drivers",
    "Postinstalacion",
    "Finalizacion"
)

function Get-WinPEDeviceInfo {
    param([string]$TargetDiskText = "")
    $device = [ordered]@{
        manufacturer = "No detectado"
        model = "No detectado"
        serialNumber = "No detectado"
        targetDisk = if ($TargetDiskText) { $TargetDiskText } else { "Pendiente de confirmar" }
        tpm = "No detectado"
        secureBoot = "No detectado"
        network = "No comprobada"
    }
    try {
        $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
        if ($cs.Manufacturer) { $device.manufacturer = ([string]$cs.Manufacturer).Trim() }
        if ($cs.Model) { $device.model = ([string]$cs.Model).Trim() }
    } catch { }
    try {
        $bios = Get-CimInstance Win32_BIOS -ErrorAction Stop
        if ($bios.SerialNumber) { $device.serialNumber = ([string]$bios.SerialNumber).Trim() }
    } catch { }
    try {
        $tpm = Get-Tpm -ErrorAction Stop
        if ($tpm.TpmPresent) {
            $version = ""
            try {
                $tpmWmi = Get-CimInstance -Namespace "root\cimv2\Security\MicrosoftTpm" -ClassName Win32_Tpm -ErrorAction Stop
                if ($tpmWmi.SpecVersion) { $version = " " + (([string]$tpmWmi.SpecVersion).Split(',')[0].Trim()) }
            } catch { }
            $device.tpm = "TPM$version presente" + $(if ($tpm.TpmReady) { " y listo" } else { ", revisar estado" })
        } else {
            $device.tpm = "No presente o no visible en WinPE"
        }
    } catch {
        try {
            $tpmWmi = Get-CimInstance -Namespace "root\cimv2\Security\MicrosoftTpm" -ClassName Win32_Tpm -ErrorAction Stop
            if ($tpmWmi) { $device.tpm = "TPM presente" }
        } catch { }
    }
    try {
        $secureBoot = Confirm-SecureBootUEFI -ErrorAction Stop
        $device.secureBoot = if ($secureBoot) { "Activado" } else { "Desactivado" }
    } catch {
        $device.secureBoot = "No se pudo comprobar"
    }
    try {
        $adapters = @(Get-NetAdapter -ErrorAction Stop | Where-Object { $_.Status -eq "Up" })
        $device.network = if ($adapters.Count -gt 0) {
            "Conectada: " + (($adapters | Select-Object -First 2 -ExpandProperty Name) -join ", ")
        } else { "Sin enlace detectado" }
    } catch { }
    $script:WinPEDevice = $device
    return $device
}

function Write-WinPEStatus {
    param([string]$Message = "")
    try {
        New-Item -ItemType Directory -Path $script:WinPEUiDir -Force | Out-Null
        $status = [ordered]@{
            title = $script:WinPEProgressTitle
            percent = $script:WinPEProgressPercent
            phaseIndex = $script:WinPEPhaseIndex
            phaseName = $script:WinPEPhaseName
            phases = $script:WinPEPhases
            startedAtMs = [long](($script:WinPEStartedAt.ToUniversalTime() - [DateTime]::new(1970,1,1,0,0,0,[DateTimeKind]::Utc)).TotalMilliseconds)
            device = $script:WinPEDevice
            message = $Message
            log = ($script:WinPELogLines -join "`r`n")
        }
        $tmp = "$($script:WinPEStatusFile).tmp"
        Set-Content -Path $tmp -Value ($status | ConvertTo-Json -Depth 5) -Encoding UTF8
        Move-Item -Path $tmp -Destination $script:WinPEStatusFile -Force
    } catch { }
}

function Set-WinPEProgress {
    param([string]$Title, [int]$Percent, [string]$Message = "")
    $script:WinPEProgressTitle = $Title
    $script:WinPEProgressPercent = $Percent
    $script:WinPEPhaseIndex = switch ($true) {
        ($Percent -ge 100) { 5; break }
        ($Percent -ge 78) { 4; break }
        ($Percent -ge 65) { 3; break }
        ($Percent -ge 35) { 2; break }
        ($Percent -ge 14) { 1; break }
        default { 0 }
    }
    $script:WinPEPhaseName = $script:WinPEPhases[$script:WinPEPhaseIndex]
    if ($Message) { Write-WinPELog $Message } else { Write-WinPEStatus $Title }
}

function Get-WinPEErrorCode {
    param([string]$Message)
    if ($Message -match "perfil|firma|contador|limite|caducado|pendrive|plan Free|plan Pro|licencia|entitlement|token|reserva|gracia") { return "ZD-USB-001" }
    if ($Message -match "disco|diskpart|particion|formate") { return "ZD-DISK-001" }
    if ($Message -match "DISM|imagen|install\.(esd|wim)") { return "ZD-IMAGE-001" }
    if ($Message -match "bcdboot|arranque|BCD") { return "ZD-BOOT-001" }
    if ($Message -match "backup|respaldo") { return "ZD-BACKUP-001" }
    if ($Message -match "cancelado") { return "ZD-USER-001" }
    return "ZD-WINPE-001"
}

function Get-ZDLicensingModulePath {
    # En WinPE el modulo de licencias solo se carga desde boot.wim (X:),
    # nunca desde el _DeployStage editable del pendrive. Fuera de WinPE
    # (desarrollo) se admite junto a este script.
    $candidate = if ($env:SystemDrive -eq "X:") {
        "X:\Windows\System32\ZeroDeploy\ZeroDeploy-Licensing.ps1"
    } else {
        Join-Path $PSScriptRoot "ZeroDeploy-Licensing.ps1"
    }
    if (-not (Test-Path $candidate)) {
        throw "WinPE no contiene el modulo de licencias ZeroDeploy-Licensing.ps1 fijado en boot.wim. Reconstruye WinPE desde el Builder. No se ha borrado nada."
    }
    return $candidate
}

function Get-WinPEHtaPath {
    $candidates = @(
        "X:\Windows\System32\ZeroDeploy\ZeroDeploy-WinPE.hta",
        (Join-Path $PSScriptRoot "ZeroDeploy-WinPE.hta")
    )
    if ($script:StageRootForGui) {
        $candidates += (Join-Path $script:StageRootForGui "WinPE\ZeroDeploy-WinPE.hta")
    }
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path $candidate)) { return $candidate }
    }
    return $null
}

function Invoke-WinPEGui {
    param(
        [Parameter(Mandatory = $true)]$UiObject,
        [switch]$Wait
    )
    $hta = Get-WinPEHtaPath
    $mshta = Join-Path $env:SystemRoot "System32\mshta.exe"
    if (-not $hta -or -not (Test-Path $mshta)) { return $null }

    New-Item -ItemType Directory -Path $script:WinPEUiDir -Force | Out-Null
    if (Test-Path $script:WinPEResultFile) { Remove-Item $script:WinPEResultFile -Force }
    Set-Content -Path $script:WinPEUiFile -Value ($UiObject | ConvertTo-Json -Depth 10) -Encoding UTF8

    if ($Wait) {
        $proc = Start-Process -FilePath $mshta -ArgumentList "`"$hta`"" -PassThru
        $proc.WaitForExit()
        # La pantalla final lleva la clave local a mostrar una sola vez en
        # winpe-ui.json (X:\, RAM): fuera en cuanto la GUI termina.
        Remove-Item $script:WinPEUiFile -Force -ErrorAction SilentlyContinue
        if (Test-Path $script:WinPEResultFile) {
            try {
                $parsed = Get-Content $script:WinPEResultFile -Raw | ConvertFrom-Json
                # El resultado puede llevar contrasenas (backup/red): vive en
                # X:\ (RAM) y se borra en cuanto se ha leido.
                Remove-Item $script:WinPEResultFile -Force -ErrorAction SilentlyContinue
                return $parsed
            } catch { return $null }
        }
        return $null
    }

    return (Start-Process -FilePath $mshta -ArgumentList "`"$hta`"" -PassThru)
}

function Stop-WinPEProgressGui {
    if ($script:WinPEProgressProcess -and -not $script:WinPEProgressProcess.HasExited) {
        try { $script:WinPEProgressProcess.Kill() } catch { }
    }
    $script:WinPEProgressProcess = $null
}

function Start-WinPEProgressGui {
    Write-WinPEStatus "Iniciando fase 1 del despliegue."
    $ui = [ordered]@{
        screen = "progress"
        mode = $script:WinPEMode
        edition = $script:WinPEEdition
        planLabel = $script:WinPEPlanLabel
        companyName = $script:WinPECompanyName
        accentColor = $script:WinPEAccentColor
        logoPath = $script:WinPELogoPath
        device = $script:WinPEDevice
        phases = $script:WinPEPhases
    }
    $script:WinPEProgressProcess = Invoke-WinPEGui -UiObject $ui
}

function Wait-InWinPE {
    param(
        [string]$Reason = "",
        [bool]$RequirePasswordSavedConfirmation = $false
    )
    Write-Host ""
    Write-Host "El equipo NO se reiniciara ni se apagara automaticamente." -ForegroundColor Yellow
    if ($Reason) { Write-Host $Reason }
    if ($RequirePasswordSavedConfirmation -and -not $script:LocalPasswordSavedConfirmed) {
        Write-Host "ANTES DE REINICIAR: guarda la clave local mostrada arriba en un lugar seguro." -ForegroundColor Yellow
        Write-Host "Sin esa clave no podras iniciar sesion tras el reinicio y no se puede recuperar." -ForegroundColor Yellow
    }
    while ($true) {
        $prompt = if ($RequirePasswordSavedConfirmation -and -not $script:LocalPasswordSavedConfirmed) {
            "Escribe CLAVE GUARDADA cuando la hayas guardado, o SALIR para quedarte en la consola WinPE"
        } else {
            "Escribe REINICIAR para reiniciar ahora, o SALIR para quedarte en la consola WinPE"
        }
        $answer = Read-Host $prompt
        if ($answer -match '^(?i)CLAVE GUARDADA$') {
            Confirm-ZDLocalPasswordSaved
            Write-Host "Confirmacion registrada. Ya puedes reiniciar." -ForegroundColor Green
            continue
        }
        if ($answer -match '^(?i)REINICIAR$') {
            if ($RequirePasswordSavedConfirmation -and -not $script:LocalPasswordSavedConfirmed) {
                Write-Host "No se reinicia todavia: primero guarda la clave local y escribe CLAVE GUARDADA." -ForegroundColor Yellow
                continue
            }
            & wpeutil.exe reboot
            return
        }
        if ($answer -match '^(?i)SALIR$') {
            Write-Host "Te quedas en WinPE. La consola de arranque permanecera abierta."
            return
        }
        Write-Host "Opcion no valida."
    }
}

function Get-LocalAccountFinalUi {
    # Datos de la cuenta local para la pantalla final HTA. La clave solo
    # viaja a la GUI si se genero aqui y hay que mostrarla una vez; la del
    # tecnico/temporal del perfil ya la tiene quien creo el USB.
    if (-not $script:LocalAccountPlan -or -not $script:LocalAccountCreated) { return $null }
    $plan = $script:LocalAccountPlan
    return [ordered]@{
        username = [string]$plan.Username
        passwordMode = [string]$plan.PasswordMode
        mustChangePassword = [bool]$plan.MustChangePassword
        showPassword = [bool]$plan.ShowPasswordOnFinal
        password = if ($plan.ShowPasswordOnFinal) { [string]$script:LocalAdminPassword } else { "" }
        requiresSavedConfirmation = $true
    }
}

function Show-WinPEFinalScreen {
    param(
        [Parameter(Mandatory = $true)][ValidateSet("success", "error")][string]$Screen,
        [string]$ErrorMessage = "",
        [array]$Summary = @()
    )
    Stop-WinPEProgressGui
    $ui = [ordered]@{
        screen = $Screen
        mode = $script:WinPEMode
        edition = $script:WinPEEdition
        planLabel = $script:WinPEPlanLabel
        companyName = $script:WinPECompanyName
        accentColor = $script:WinPEAccentColor
        logoPath = $script:WinPELogoPath
        errorMessage = $ErrorMessage
        errorCode = if ($Screen -eq "error") { Get-WinPEErrorCode $ErrorMessage } else { "" }
        phaseIndex = if ($Screen -eq "success") { 5 } else { $script:WinPEPhaseIndex }
        phaseName = if ($Screen -eq "success") { "Finalizacion" } else { $script:WinPEPhaseName }
        phases = $script:WinPEPhases
        device = $script:WinPEDevice
        summary = $Summary
        localAccount = (Get-LocalAccountFinalUi)
        log = ($script:WinPELogLines -join "`r`n")
    }
    $requireSavedConfirmation = [bool]($ui.localAccount -and $ui.localAccount.requiresSavedConfirmation)
    $result = Invoke-WinPEGui -UiObject $ui -Wait
    if ($result -and $result.passwordSavedConfirmed -eq $true) {
        Confirm-ZDLocalPasswordSaved
    }
    if ($Screen -eq "success" -and $result -and $result.action -eq "reboot") {
        if ($requireSavedConfirmation -and -not $script:LocalPasswordSavedConfirmed) {
            # Defensa en profundidad: un resultado HTA manipulado o una GUI
            # antigua no puede saltarse la confirmacion de clave guardada.
            Write-WinPELog "AVISO: reinicio pedido sin confirmar la clave guardada; se exige la confirmacion en consola."
        } else {
            Write-WinPELog "El usuario ha pulsado Reiniciar ahora. Reiniciando a Windows..."
            & wpeutil.exe reboot
            return
        }
    }
    if ($Screen -eq "success") {
        Write-Host ""
        Write-Host "Fase 1 del despliegue finalizada sin errores." -ForegroundColor Green
        foreach ($row in $Summary) { Write-Host "$($row.label): $($row.value)" }
        Write-Host "Retira el pendrive USB antes de reiniciar para arrancar desde el disco interno."
    } else {
        Write-Host ""
        Write-Host "El despliegue se ha detenido. No se ha reiniciado ni apagado el equipo." -ForegroundColor Red
        Write-Host $ErrorMessage
        if ($requireSavedConfirmation) {
            foreach ($row in $Summary) { Write-Host "$($row.label): $($row.value)" }
        }
    }
    Wait-InWinPE -RequirePasswordSavedConfirmation $requireSavedConfirmation
}

function ConvertTo-Base64Url {
    param([string]$Value)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes([string]$Value)
    return [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Get-UsbProfileCanonical {
    param($Profile)
    $fixed = @($Profile.fixedAppIds) -join ","
    $features = @($Profile.features) -join ","
    $allowed = @($Profile.allowedAppIds) -join ","
    $max = if ($null -eq $Profile.maxInstallations) { "" } else { [string]$Profile.maxInstallations }
    $fields = @(
        "zerodeploy-usb-profile-v2",
        [string]$Profile.profileId,
        [string]$Profile.mode,
        [string]$Profile.issuedAtUtc,
        [string]$Profile.expiresAtUtc,
        $max,
        $fixed,
        [string]$Profile.companyName,
        [string]$Profile.accentColor,
        [string]$Profile.edition,
        $features,
        $allowed
    )
    return (($fields | ForEach-Object { ConvertTo-Base64Url $_ }) -join ".")
}

function Get-PlanLabel {
    param([string]$Edition)
    if ($Edition -eq "pro-tech") { return "Pro Tech" }
    if ($Edition -eq "pro-msp") { return "Pro MSP" }
    if ($Edition -eq "pro-lab") { return "Pro (laboratorio, no comercial)" }
    return "Free"
}

# Gating Free/Pro verificado en WinPE contra el perfil firmado v2 y el
# contenido real del paquete. Falla cerrado: cualquier duda, no se borra nada.
function Assert-UsbProfilePlan {
    param($Profile, $AppsConfig, [string]$StageRoot)

    $edition = ([string]$Profile.edition).Trim().ToLowerInvariant()
    if ($edition -notin @("free", "pro-tech", "pro-msp", "pro-lab")) {
        throw "El perfil USB no declara un plan valido (Free/Pro). Vuelve a crear el USB con el Builder. No se ha borrado nada."
    }
    if ($edition -eq "pro-lab" -and -not (Test-ZDProLabAllowed)) {
        throw "Este USB es pro-lab (laboratorio) y esta build WinPE es comercial: pro-lab no es valido como Pro comercial. Usa un USB Pro con entitlement o una build de laboratorio marcada. No se ha borrado nada."
    }
    $features = @($Profile.features | ForEach-Object { [string]$_ })
    $allowedIds = @($Profile.allowedAppIds | ForEach-Object { [string]$_ })
    $fixedIds = @($Profile.fixedAppIds | ForEach-Object { [string]$_ })
    foreach ($fixedId in $fixedIds) {
        if ($allowedIds -notcontains $fixedId) {
            throw "El perfil USB fija una aplicacion fuera del catalogo permitido firmado. No se ha borrado nada."
        }
    }

    # Las apps del paquete deben ser exactamente un subconjunto del
    # catalogo firmado: nadie puede anadir apps editando apps.json.
    $packApps = @()
    if ($AppsConfig -and $AppsConfig.apps) { $packApps = @($AppsConfig.apps) }
    foreach ($app in $packApps) {
        if ($allowedIds -notcontains [string]$app.id) {
            throw "El paquete contiene una aplicacion no incluida en el perfil USB firmado ($($app.id)). Vuelve a crear el USB con el Builder. No se ha borrado nada."
        }
    }

    # Pro comercial y pro-lab pueden llevar funciones Pro en el paquete;
    # la diferencia es la autorizacion: pro exige entitlement/reserva/
    # token/gracia firmada antes de borrar, pro-lab solo existe en builds
    # de laboratorio marcadas dentro de boot.wim.
    if ($edition -in @("pro-tech", "pro-msp", "pro-lab")) { return }

    # ---- Plan Free: taller, maximo 10, marca ZeroDeploy, catalogo Winget ----
    $proFeatures = @("usb-supplier", "usb-enduser", "domain", "custom-apps", "desktop-files", "white-label", "oem-drivers", "offline-preissue", "driver-catalog", "backup-pro", "backup-encryption", "backup-network", "backup-printers", "backup-settings")
    foreach ($feature in $features) {
        if ($proFeatures -contains $feature) {
            throw "Este USB es del plan Free pero el perfil declara una funcion Pro ($feature). Vuelve a crear el USB con el Builder. No se ha borrado nada."
        }
    }
    if ([string]$Profile.mode -ne "workshop") {
        throw "El plan Free solo permite USB de taller. Proveedor y usuario final son Pro. No se ha borrado nada."
    }
    if ($null -eq $Profile.maxInstallations -or [int]$Profile.maxInstallations -lt 1 -or [int]$Profile.maxInstallations -gt 10) {
        throw "El plan Free permite un maximo de 10 despliegues por USB. Vuelve a crear el USB con el Builder. No se ha borrado nada."
    }
    if ([string]$Profile.companyName -ne "ZeroDeploy") {
        throw "El plan Free lleva marca ZeroDeploy; la marca blanca es Pro. No se ha borrado nada."
    }
    if ($AppsConfig) {
        if (-not [string]::IsNullOrWhiteSpace([string]$AppsConfig.defaultDomain)) {
            throw "El plan Free no incluye dominio; es una funcion Pro. No se ha borrado nada."
        }
        if ($AppsConfig.branding) {
            if ([string]$AppsConfig.branding.companyName -and [string]$AppsConfig.branding.companyName -ne "ZeroDeploy") {
                throw "El plan Free lleva marca ZeroDeploy; la marca blanca es Pro. No se ha borrado nada."
            }
            $logo = [string]$AppsConfig.branding.logoPath
            if ($logo -and $logo -notmatch "zerodeploy-default\.png$") {
                throw "El plan Free lleva el logo ZeroDeploy; la marca blanca es Pro. No se ha borrado nada."
            }
        }
        $freeCatalog = @{
            "chrome" = "Google.Chrome"; "7zip" = "7zip.7zip"
            "acrobat-reader" = "Adobe.Acrobat.Reader.64-bit"; "vlc" = "VideoLAN.VLC"
            "notepad-plus-plus" = "Notepad++.Notepad++"; "firefox" = "Mozilla.Firefox"
        }
        foreach ($app in $packApps) {
            $isCatalog = ([bool]$app.isPredefined -and
                [string]$app.installerType -eq "Winget" -and
                $freeCatalog.ContainsKey([string]$app.id) -and
                [string]$app.wingetId -eq $freeCatalog[[string]$app.id] -and
                [string]::IsNullOrWhiteSpace([string]$app.localPath) -and
                [string]::IsNullOrWhiteSpace([string]$app.chocoId) -and
                [string]::IsNullOrWhiteSpace([string]$app.arguments))
            if (-not $isCatalog) {
                throw "El plan Free solo permite aplicaciones predefinidas del catalogo Winget; '$($app.name)' es personalizada (Pro). No se ha borrado nada."
            }
        }
    }
    foreach ($customDir in @("PostInstall\Installers\Custom", "PostInstall\Installers\DesktopFiles")) {
        $full = Join-Path $StageRoot $customDir
        if ((Test-Path $full) -and @(Get-ChildItem $full -Recurse -File -ErrorAction SilentlyContinue).Count -gt 0) {
            throw "El plan Free no incluye scripts/instaladores ni archivos de escritorio personalizados (funcion Pro). No se ha borrado nada."
        }
    }
}

function Assert-PackManifest {
    # Manifiesto firmado por el Builder con SHA256 de todo el contenido
    # ejecutable/configuracion del pack. Sin el, editar apps.json, un
    # script o la UI en el pendrive ejecutaria codigo no firmado en
    # WinPE/SYSTEM. La imagen Windows y boot.wim quedan fuera (edicion
    # verificada en preflight y clave fijada dentro de boot.wim).
    param([string]$StageRoot)
    $manifestPath = Join-Path $StageRoot "pack-manifest.json"
    $publicKeyPath = "X:\Windows\System32\ZeroDeploy\usb-profile-public-key.txt"
    if (-not (Test-Path $manifestPath)) {
        throw "Este USB no tiene manifiesto de paquete firmado (pack-manifest.json). Vuelve a crearlo con el Builder v5.1. No se ha borrado nada."
    }
    $manifest = Get-Content $manifestPath -Raw | ConvertFrom-Json
    $entries = @($manifest.files | ForEach-Object { "$($_.path)=$($_.sha256)" } | Sort-Object)
    $canonical = "zerodeploy-pack-manifest-v1." + (($entries | ForEach-Object {
        ConvertTo-Base64Url $_ }) -join ".")
    $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider
    try {
        $rsa.ImportCspBlob([Convert]::FromBase64String((Get-Content $publicKeyPath -Raw).Trim()))
        $valid = $rsa.VerifyData(
            [System.Text.Encoding]::ASCII.GetBytes($canonical),
            [System.Security.Cryptography.CryptoConfig]::MapNameToOID("SHA256"),
            [Convert]::FromBase64String([string]$manifest.signature))
    } catch {
        throw "No se pudo verificar la firma del manifiesto del paquete. No se ha borrado nada."
    } finally { $rsa.Dispose() }
    if (-not $valid) {
        throw "La firma del manifiesto del paquete no es valida: contenido modificado. No se ha borrado nada."
    }
    $listed = @{}
    foreach ($entry in @($manifest.files)) {
        $relative = [string]$entry.path
        if ($relative -match '(^|\\)\.\.(\\|$)' -or $relative -match '^[A-Za-z]:') {
            throw "Manifiesto con ruta no segura: $relative. No se ha borrado nada."
        }
        $listed[$relative.ToLowerInvariant()] = $true
        $full = Join-Path $StageRoot $relative
        if (-not (Test-Path $full)) {
            throw "Falta un archivo del manifiesto firmado: $relative. No se ha borrado nada."
        }
        $actual = (Get-FileHash -Path $full -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -ne ([string]$entry.sha256).ToLowerInvariant()) {
            throw "Archivo del paquete modificado tras firmar: $relative. No se ha borrado nada."
        }
    }
    # Entitlement/tokens: si viajan, deben estar firmados en el manifiesto
    # (sustituirlos invalida el hash); un Pro sin entitlement listado no
    # despliega aunque el archivo aparezca despues.
    foreach ($licenseFile in @("entitlement.jwt", "offline-deployment-tokens.json")) {
        if ((Test-Path (Join-Path $StageRoot $licenseFile)) -and
            -not $listed.ContainsKey($licenseFile)) {
            throw "Archivo de licencia no firmado en el manifiesto: $licenseFile. Vuelve a crear el USB con el Builder. No se ha borrado nada."
        }
    }
    # Sin ejecutables extra fuera del manifiesto en las carpetas que se
    # ejecutan o copian al destino (la cache de drivers OEM es datos).
    foreach ($dir in @("PostInstall", "WinPE")) {
        $fullDir = Join-Path $StageRoot $dir
        if (-not (Test-Path $fullDir)) { continue }
        foreach ($file in @(Get-ChildItem $fullDir -Recurse -File -ErrorAction SilentlyContinue)) {
            if ($file.Extension -notin @(".exe", ".ps1", ".cmd", ".bat", ".hta", ".msi")) { continue }
            $relative = $file.FullName.Substring($StageRoot.Length).TrimStart("\")
            if (-not $listed.ContainsKey($relative.ToLowerInvariant())) {
                throw "Archivo ejecutable no firmado en el paquete: $relative. No se ha borrado nada."
            }
        }
    }
    Write-WinPELog "Manifiesto del paquete verificado ($($entries.Count) archivos firmados)."
}

function Read-AndVerifyUsbProfile {
    param(
        [Parameter(Mandatory = $true)][string]$StageRoot,
        [Parameter(Mandatory = $true)][string]$StageDrive,
        $AppsConfig = $null
    )
    $profilePath = Join-Path $StageRoot "usb-profile.json"
    $usagePath = Join-Path $StageRoot "usb-usage.json"
    $publicKeyPath = "X:\Windows\System32\ZeroDeploy\usb-profile-public-key.txt"

    if (-not (Test-Path $profilePath)) {
        throw "Este USB no tiene perfil ZeroDeploy firmado. Vuelve a crearlo con ZeroDeploy Builder v3 o posterior. No se ha borrado nada."
    }
    if (-not (Test-Path $publicKeyPath)) {
        throw "WinPE no contiene la clave publica de verificacion del perfil USB. Reconstruye WinPE desde el Builder. No se ha borrado nada."
    }
    if (-not (Test-Path $usagePath)) {
        throw "Falta el contador de uso del USB. Por seguridad no se puede desplegar; vuelve a crear el USB con el Builder. No se ha borrado nada."
    }

    try { $profile = Get-Content $profilePath -Raw | ConvertFrom-Json }
    catch { throw "El perfil USB esta danado y no se puede leer. No se ha borrado nada." }
    try { $usage = Get-Content $usagePath -Raw | ConvertFrom-Json }
    catch { throw "El contador de uso del USB esta danado. Por seguridad no se puede desplegar. No se ha borrado nada." }

    if ($profile.version -ne 2 -or $profile.mode -notin @("workshop", "supplier", "enduser")) {
        throw "El perfil USB es de una version antigua o no valida. Vuelve a crear el USB con el Builder actual (perfil v2 con plan Free/Pro). No se ha borrado nada."
    }
    if ($profile.mode -ne "workshop" -and $null -eq $profile.maxInstallations -and [string]::IsNullOrWhiteSpace([string]$profile.expiresAtUtc)) {
        throw "El perfil USB de proveedor/usuario no lleva limite de instalaciones ni caducidad. No se ha borrado nada."
    }

    $canonical = Get-UsbProfileCanonical $profile
    $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider
    try {
        $rsa.ImportCspBlob([Convert]::FromBase64String((Get-Content $publicKeyPath -Raw).Trim()))
        $valid = $rsa.VerifyData(
            [System.Text.Encoding]::ASCII.GetBytes($canonical),
            [System.Security.Cryptography.CryptoConfig]::MapNameToOID("SHA256"),
            [Convert]::FromBase64String([string]$profile.signature))
    } catch {
        throw "No se pudo verificar la firma del perfil USB. No se ha borrado nada."
    } finally {
        $rsa.Dispose()
    }
    if (-not $valid) {
        throw "La firma del perfil USB no es valida: el perfil ha sido modificado o pertenece a otro Builder. No se ha borrado nada."
    }

    Assert-UsbProfilePlan -Profile $profile -AppsConfig $AppsConfig -StageRoot $StageRoot

    # Backup firmado aparte (backupSignature sobre canonicoV2 + "." +
    # canonicoBackup). Si el perfil trae objeto backup, debe verificar;
    # si falta, el backup queda desactivado (nunca se acepta la politica
    # desde apps.json sin firmar).
    $script:UsbBackupVerified = $false
    if ($profile.backup) {
        if ([string]::IsNullOrWhiteSpace([string]$profile.backupSignature)) {
            throw "El perfil USB trae configuracion de backup sin firma. Vuelve a crear el USB con el Builder. No se ha borrado nada."
        }
        $b = $profile.backup
        $folderKeys = @()
        if ($b.desktop) { $folderKeys += "desktop" }
        if ($b.documents) { $folderKeys += "documents" }
        if ($b.downloads) { $folderKeys += "downloads" }
        if ($b.pictures) { $folderKeys += "pictures" }
        if ($b.videos) { $folderKeys += "videos" }
        $extraKeys = @()
        if ($b.browserBookmarks) { $extraKeys += "browser-bookmarks" }
        if ($b.outlookSignatures) { $extraKeys += "outlook-signatures" }
        if ($b.printers) { $extraKeys += "printers" }
        if ($b.safeSettings) { $extraKeys += "safe-settings" }
        $backupFields = @(
            "zerodeploy-usb-backup-v1",
            $(if ($b.enabled) { "1" } else { "0" }),
            ($folderKeys -join ","),
            ($extraKeys -join ","),
            [string]$b.destination,
            [string]$b.networkUncPath,
            $(if ($b.encryptWithPassword) { "1" } else { "0" }),
            $(if ($b.restoreAfterInstall) { "1" } else { "0" })
        )
        $backupCanonical = (($backupFields | ForEach-Object { ConvertTo-Base64Url $_ }) -join ".")
        $rsa2 = New-Object System.Security.Cryptography.RSACryptoServiceProvider
        try {
            $rsa2.ImportCspBlob([Convert]::FromBase64String((Get-Content $publicKeyPath -Raw).Trim()))
            $backupValid = $rsa2.VerifyData(
                [System.Text.Encoding]::ASCII.GetBytes($canonical + "." + $backupCanonical),
                [System.Security.Cryptography.CryptoConfig]::MapNameToOID("SHA256"),
                [Convert]::FromBase64String([string]$profile.backupSignature))
        } catch {
            throw "No se pudo verificar la firma del backup del perfil USB. No se ha borrado nada."
        } finally { $rsa2.Dispose() }
        if (-not $backupValid) {
            throw "La firma del backup del perfil USB no es valida: la configuracion de backup ha sido modificada. No se ha borrado nada."
        }
        $script:UsbBackupVerified = $true
    }

    # Cuenta local: contrato/firma/clave se validan aqui, antes de la GUI
    # y de cualquier borrado. Un localAccount invalido aborta sin borrar.
    $script:LocalAccountPlan = Get-ZDLocalAccountPlan -Profile $profile `
        -UsbMode ([string]$profile.mode) -ProfileCanonical $canonical `
        -PublicKeyPath $publicKeyPath

    $profileHash = (Get-FileHash -Path $profilePath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ([string]$usage.profileId -ne [string]$profile.profileId -or
        ([string]$usage.profileSha256).ToLowerInvariant() -ne $profileHash) {
        throw "El contador de uso no corresponde a este perfil USB. Vuelve a crear el USB con el Builder. No se ha borrado nada."
    }

    $stageVolume = Get-Volume -DriveLetter $StageDrive -ErrorAction SilentlyContinue
    $stagePartition = Get-Partition -DriveLetter $StageDrive -ErrorAction SilentlyContinue
    $stageDisk = if ($stagePartition) { Get-Disk -Number $stagePartition.DiskNumber -ErrorAction SilentlyContinue } else { $null }
    # Vinculo perfil<->pendrive fail-closed: al menos un identificador debe
    # existir en el contador Y coincidir con el pendrive real. Borrar los
    # campos del contador ya no salta la comprobacion. (El contador sigue
    # sin firmar: un clon sector a sector lo duplica; ver auditoria v5.)
    $volumeBound = $usage.volumeUniqueId -and $stageVolume -and $stageVolume.UniqueId -and
        ([string]$usage.volumeUniqueId -eq [string]$stageVolume.UniqueId)
    $serialBound = $usage.diskSerial -and $stageDisk -and $stageDisk.SerialNumber -and
        (([string]$usage.diskSerial).Trim() -eq ([string]$stageDisk.SerialNumber).Trim())
    if (-not $volumeBound -and -not $serialBound) {
        throw "Este perfil USB no esta vinculado a este pendrive (contador sin identificador valido o de otro pendrive). Vuelve a crear el USB con el Builder. No se ha borrado nada."
    }

    $usbIdHash = Get-ZDUsbIdHash `
        -DiskSerial $(if ($stageDisk) { [string]$stageDisk.SerialNumber } else { "" }) `
        -VolumeUniqueId $(if ($stageVolume) { [string]$stageVolume.UniqueId } else { "" })
    $entitlement = $null
    if (([string]$profile.edition).Trim().ToLowerInvariant() -in @("pro-tech", "pro-msp")) {
        # Verificacion temprana (firma/exp/binding perfil+USB+modo) para no
        # mostrar GUI ni hacer backup con una licencia invalida. La puerta
        # final antes de borrar repite la comprobacion ya con el equipo.
        $entitlement = Assert-ZDEntitlement -StageRoot $StageRoot -Profile $profile `
            -ProfileHash $profileHash -UsbIdHash $usbIdHash
        Write-WinPELog "Entitlement Pro verificado; caduca $($entitlement.ExpiresAtUtc.ToString('yyyy-MM-dd HH:mm')) UTC."
    }

    $nowUtc = [DateTime]::UtcNow
    $issuedAt = [DateTime]::Parse([string]$profile.issuedAtUtc, [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::AdjustToUniversal)
    if ($nowUtc -lt $issuedAt.AddHours(-24)) {
        throw "La fecha del equipo parece incorrecta para este perfil USB. Revisa fecha/hora en BIOS/UEFI. No se ha borrado nada."
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$profile.expiresAtUtc)) {
        $expiresAt = [DateTime]::Parse([string]$profile.expiresAtUtc, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::AdjustToUniversal)
        if ($nowUtc -gt $expiresAt) {
            Write-WinPELog "BLOQUEADO: USB caducado el $($expiresAt.ToLocalTime().ToString('dd/MM/yyyy')). No se ha borrado nada."
            throw "Este USB ha caducado el $($expiresAt.ToLocalTime().ToString('dd/MM/yyyy')). Pide un USB nuevo o recrealo con el Builder. No se ha borrado nada."
        }
    }
    if ($usage.lastSeenUtc) {
        try {
            $lastSeen = [DateTime]::Parse([string]$usage.lastSeenUtc, [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::AdjustToUniversal)
            if ($nowUtc -lt $lastSeen.AddHours(-24)) {
                throw "La fecha del equipo ha retrocedido respecto al ultimo uso del USB. Revisa fecha/hora en BIOS/UEFI. No se ha borrado nada."
            }
        } catch {
            if ($_.Exception.Message -like "La fecha del equipo ha retrocedido*") { throw }
            throw "El contador de uso del USB esta danado. No se ha borrado nada."
        }
    }

    $used = [int]$usage.usedInstallations
    if ($used -lt 0) { throw "El contador de uso del USB esta danado. No se ha borrado nada." }
    $isCommercialPro = (([string]$profile.edition).Trim().ToLowerInvariant() -in @("pro-tech", "pro-msp"))
    if (-not $isCommercialPro -and $null -ne $profile.maxInstallations -and $used -ge [int]$profile.maxInstallations) {
        Write-WinPELog "BLOQUEADO: limite de $($profile.maxInstallations) instalaciones alcanzado (usadas $used). No se ha borrado nada."
        throw "Este USB ha alcanzado su limite de $($profile.maxInstallations) instalaciones. Pide un USB nuevo o recrealo con el Builder. No se ha borrado nada."
    }

    return [PSCustomObject]@{
        Profile = $profile
        Usage = $usage
        ProfilePath = $profilePath
        UsagePath = $usagePath
        UsedInstallations = $used
        RemainingInstallations = if ($isCommercialPro -or $null -eq $profile.maxInstallations) { $null } else { [int]$profile.maxInstallations - $used }
        ProfileHash = $profileHash
        UsbIdHash = $usbIdHash
        Entitlement = $entitlement
        LocalAccountPlan = $script:LocalAccountPlan
    }
}

function Reserve-UsbInstallation {
    # Solo Free taller y pro-lab consumen el contador local como autoridad.
    # Pro comercial reserva en servidor/token/gracia (ZeroDeploy-Licensing)
    # y no incrementa este contador salvo gracia offline de taller.
    param($ProfileState, [string]$ComputerName)
    $usage = $ProfileState.Usage
    $history = @()
    if ($usage.history) { $history = @($usage.history) }
    $history += [ordered]@{
        reservedAtUtc = [DateTime]::UtcNow.ToString("o")
        computerName = $ComputerName
        mode = [string]$ProfileState.Profile.mode
        result = "reserved-before-disk-clean"
    }
    Set-ZDProperty $usage "history" $history
    Set-ZDProperty $usage "usedInstallations" ([int]$usage.usedInstallations + 1)
    Write-ZDUsageState -ProfileState $ProfileState
    Write-WinPELog "Uso USB reservado antes de borrar el disco. Usos consumidos: $($usage.usedInstallations)."
    $script:UsbUseReserved = $true
    $script:ZDGraceReserved = $false
    $script:UsbProfileStateForRefund = $ProfileState
}

function Refund-UsbInstallation {
    # Si el despliegue falla ANTES de limpiar el disco, el uso local
    # reservado (Free/pro-lab/gracia offline) se devuelve: no se cobra un
    # despliegue que ni empezo. Tras el clean no hay reembolso automatico.
    # Un jti online/preemitido ya marcado consumido NO se desmarca: es
    # anti-replay y la reconciliacion va por deploymentId en servidor.
    if (-not $script:UsbUseReserved -or $script:DiskCleanStarted) { return }
    try {
        $state = $script:UsbProfileStateForRefund
        $usage = $state.Usage
        $history = @()
        if ($usage.history) { $history = @($usage.history) }
        $history += [ordered]@{
            reservedAtUtc = [DateTime]::UtcNow.ToString("o")
            computerName = ""
            mode = [string]$state.Profile.mode
            result = "refunded-failed-before-disk-clean"
        }
        Set-ZDProperty $usage "history" $history
        Set-ZDProperty $usage "usedInstallations" ([math]::Max(0, ([int]$usage.usedInstallations - 1)))
        if ($script:ZDGraceReserved) {
            $window = Get-ZDProperty $usage "offlineGraceWindow" $null
            if ($window) {
                $usedGrace = [int](Get-ZDProperty $window "usedDeployments" 0)
                Set-ZDProperty $window "usedDeployments" ([math]::Max(0, $usedGrace - 1))
                Set-ZDProperty $usage "offlineGraceWindow" $window
            }
            $script:ZDGraceReserved = $false
        }
        Write-ZDUsageState -ProfileState $state
        $script:UsbUseReserved = $false
        Write-WinPELog "Uso USB devuelto: el despliegue fallo antes de borrar el disco."
    } catch {
        Write-WinPELog "AVISO: no se pudo devolver el uso USB reservado: $($_.Exception.Message)"
    }
}

function Get-FreeDriveLetters {
    param([string[]]$Exclude = @(), [int]$Count = 3)
    $used = @{}
    foreach ($vol in @(Get-Volume -ErrorAction SilentlyContinue)) {
        if ($vol.DriveLetter) { $used[[string]$vol.DriveLetter.ToUpperInvariant()] = $true }
    }
    foreach ($letter in $Exclude) {
        if ($letter) { $used[([string]$letter).Substring(0,1).ToUpperInvariant()] = $true }
    }
    $used["X"] = $true
    $free = @()
    foreach ($code in 68..90) {
        $letter = [string][char]$code
        if (-not $used.ContainsKey($letter)) { $free += $letter }
        if ($free.Count -ge $Count) { break }
    }
    return $free
}

function Test-UefiFirmware {
    try {
        $type = (Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control" `
            -Name PEFirmwareType -ErrorAction Stop).PEFirmwareType
        return ([int]$type -eq 2)
    } catch { return $false }
}

function New-RandomLocalPassword {
    # Clave temporal unica por despliegue: sustituye a CHANGE_ME en el
    # unattend del destino y se muestra solo en la pantalla final.
    $chars = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789!#%+="
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $bytes = New-Object byte[] 18
        $rng.GetBytes($bytes)
        $password = -join ($bytes | ForEach-Object { $chars[[int]$_ % $chars.Length] })
        return ("Zd!" + $password)
    } finally { $rng.Dispose() }
}

# ------------------------------------------------- cuenta local (contrato)
# Contrato de usb-profile.json (documentado en README-LOCAL-ACCOUNT.md):
#   "localAccount": {
#     "username": "ZeroDeploy",
#     "passwordMode": "technician-defined" | "generated-temporary",
#     "passwordProtected": "zdla1.<salt>.<iv>.<ciphertext>.<mac>",
#     "mustChangePassword": true|false
#   },
#   "localAccountSignature": "<RSA-SHA256 base64, misma clave del perfil>"
# Lectura tolerante de variantes: technician|generated|temporary,
# passwordProtected unattend-base64 y password en claro solo si va firmado.
# La firma v2 del perfil NO cubre localAccount (como pasaba con backup),
# asi que la clave viaja con firma separada sobre:
#   canonicoPerfilV2 + "." + canonicoLocalAccountV1
# Sin localAccountSignature solo se acepta generated/temporary SIN clave
# en el perfil: editar el USB no puede inyectar una clave conocida.
function Get-ZDPropertyValue {
    param($Object, [string[]]$Names)
    if (-not $Object) { return $null }
    foreach ($name in $Names) {
        $prop = $Object.PSObject.Properties[$name]
        if ($prop -and $null -ne $prop.Value -and [string]$prop.Value -ne "") {
            return $prop.Value
        }
    }
    return $null
}

function Assert-ZDLocalUsername {
    # Mismas reglas que el Builder (LocalAccountConfig.IsValidUsername).
    param([string]$Username)
    $reserved = @("administrator", "administrador", "guest", "invitado",
        "defaultaccount", "wdagutilityaccount", "system", "localsystem",
        "networkservice", "localservice", "everyone", "users",
        "administrators", "administradores", "none", "default")
    if ([string]::IsNullOrWhiteSpace($Username) -or $Username.Length -gt 20 -or
        $Username -match '^[. ]+$' -or $Username.EndsWith(".") -or
        $Username -match '[\x00-\x1F\\/\[\]:;|=,+*?<>@"]' -or
        $reserved -contains $Username.ToLowerInvariant()) {
        throw "El usuario local del perfil USB no es valido ('$Username'): 1-20 caracteres, sin \ / [ ] : ; | = , + * ? < > @ ni comillas, sin terminar en punto y no reservado. No se ha borrado nada."
    }
}

function Assert-ZDLocalPassword {
    param([string]$Password, [string]$Username)
    $known = @("change_me", "password", "contrasena", "12345678", "123456789",
        "qwerty123", "usuario", "zerodeploy", "admin123", "administrador",
        "letmein123", "temporal", "temporary")
    $classes = 0
    if ($Password -cmatch '[a-z]') { $classes++ }
    if ($Password -cmatch '[A-Z]') { $classes++ }
    if ($Password -match '[0-9]') { $classes++ }
    if ($Password -match '[^A-Za-z0-9]') { $classes++ }
    if ([string]::IsNullOrEmpty($Password) -or $Password.Length -lt 8 -or
        $Password.Length -gt 127 -or
        $known -contains $Password.ToLowerInvariant() -or
        $Password.ToLowerInvariant() -eq $Username.ToLowerInvariant() -or
        ($classes -lt 2 -and $Password.Length -lt 14)) {
        throw "La clave local del perfil USB no cumple la politica minima (8-127 caracteres, no conocida ni igual al usuario, y al menos 2 tipos de caracteres o 14+ caracteres). Vuelve a crear el USB con el Builder. No se ha borrado nada."
    }
}

function ConvertTo-ZDPasswordProtectedText {
    # Normaliza passwordProtected (string u objeto (scheme, value)) a
    # "esquema:valor" para firma y decodificacion. Cadena vacia si ausente.
    param($Value)
    if ($null -eq $Value) { return "" }
    if ($Value -is [string]) { return $Value.Trim() }
    $scheme = Get-ZDPropertyValue $Value @("scheme", "encoding", "format", "type")
    $data = Get-ZDPropertyValue $Value @("value", "data", "cipherText", "protectedValue", "text")
    if ($scheme -and $data) {
        return (([string]$scheme).Trim().ToLowerInvariant() + ":" + ([string]$data).Trim())
    }
    throw "El campo passwordProtected del perfil USB tiene un formato no reconocido. No se ha borrado nada."
}

function ConvertFrom-ZDBase64Url {
    param([string]$Value)
    $text = $Value.Replace("-", "+").Replace("_", "/")
    switch ($text.Length % 4) {
        2 { $text += "==" }
        3 { $text += "=" }
        0 { }
        default { throw "base64url no valido en passwordProtected." }
    }
    return [Convert]::FromBase64String($text)
}

function Resolve-ZDProtectedPassword {
    # Formato del Builder: "zdla1.<salt>.<iv>.<ciphertext>.<mac>"
    # (base64url): AES-256-CBC + HMAC-SHA256 encrypt-then-MAC, claves
    # HKDF-SHA256 derivadas de la clave publica de firma fijada en
    # boot.wim y datos asociados profileId|usbMode|usuario|modo|cambio.
    # Limitacion offline documentada: quien posee el USB y extrae
    # boot.wim puede descifrarla; protege de lectura en claro y la
    # firma+MAC detectan manipulacion. Ver README-LOCAL-ACCOUNT.md.
    # Variantes toleradas: unattend-base64 (ofuscado Windows),
    # base64-utf16le/base64-utf8. DPAPI/RSA no descifrables en WinPE se
    # rechazan antes de borrar, nunca se sustituyen por una conocida.
    param([string]$Protected, $Plan = $null)
    $text = $Protected.Trim()
    if ($text.StartsWith("zdla1.")) {
        if (-not $Plan -or -not $Plan.PublicKeyPath -or
            -not (Test-Path $Plan.PublicKeyPath)) {
            throw "La clave local zdla1 del perfil USB no se puede descifrar sin la clave publica fijada en WinPE. No se ha borrado nada."
        }
        $parts = $text.Split(".")
        if ($parts.Count -ne 5) {
            throw "passwordProtected no tiene el formato zdla1 esperado. No se ha borrado nada."
        }
        try {
            $salt = ConvertFrom-ZDBase64Url $parts[1]
            $iv = ConvertFrom-ZDBase64Url $parts[2]
            $ciphertext = ConvertFrom-ZDBase64Url $parts[3]
            $mac = ConvertFrom-ZDBase64Url $parts[4]
        } catch {
            throw "passwordProtected zdla1 contiene base64url no valido. No se ha borrado nada."
        }
        if ($salt.Length -ne 16 -or $iv.Length -ne 16 -or
            $ciphertext.Length -eq 0 -or ($ciphertext.Length % 16) -ne 0 -or
            $mac.Length -ne 32) {
            throw "passwordProtected zdla1 esta truncado o corrupto. No se ha borrado nada."
        }
        $builderMode = if ($Plan.RawPasswordMode -eq "generated-temporary") {
            "generated-temporary"
        } else { "technician-defined" }
        $mustForData = if ($null -ne $Plan.MustChangeDeclared) {
            [bool]$Plan.MustChangeDeclared
        } else { [bool]$Plan.MustChangePassword }
        $associated = @("zerodeploy-usb-local-account-v1",
            [string]$Plan.ProfileId,
            ([string]$Plan.UsbMode).Trim().ToLowerInvariant(),
            [string]$Plan.Username, $builderMode,
            $(if ($mustForData) { "1" } else { "0" })) -join "|"
        $publicKeyBlob = [Convert]::FromBase64String(
            (Get-Content $Plan.PublicKeyPath -Raw).Trim())
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $ikmInput = [byte[]]([System.Text.Encoding]::UTF8.GetBytes(
                "zerodeploy-local-account-ikm-v1`0") + $publicKeyBlob)
            $ikm = $sha.ComputeHash($ikmInput)
        } finally { $sha.Dispose() }
        $hmacExtract = New-Object System.Security.Cryptography.HMACSHA256(, $salt)
        try { $prk = $hmacExtract.ComputeHash($ikm) }
        finally { $hmacExtract.Dispose() }
        $info = [System.Text.Encoding]::UTF8.GetBytes($associated)
        $okm = New-Object byte[] 64
        $previous = New-Object byte[] 0
        $offset = 0
        for ($counter = 1; $offset -lt 64; $counter++) {
            $hmacExpand = New-Object System.Security.Cryptography.HMACSHA256(, $prk)
            try {
                $previous = $hmacExpand.ComputeHash(
                    [byte[]]($previous + $info + [byte[]]@([byte]$counter)))
            } finally { $hmacExpand.Dispose() }
            $take = [math]::Min($previous.Length, 64 - $offset)
            [Array]::Copy($previous, 0, $okm, $offset, $take)
            $offset += $take
        }
        $encKey = [byte[]]$okm[0..31]
        $macKey = [byte[]]$okm[32..63]
        $hmacMac = New-Object System.Security.Cryptography.HMACSHA256(, $macKey)
        try {
            $macInput = [byte[]]([System.Text.Encoding]::UTF8.GetBytes(
                $associated + "|") + $salt + $iv + $ciphertext)
            $expectedMac = $hmacMac.ComputeHash($macInput)
        } finally { $hmacMac.Dispose() }
        $macOk = $true
        for ($i = 0; $i -lt 32; $i++) {
            if ($mac[$i] -ne $expectedMac[$i]) { $macOk = $false }
        }
        if (-not $macOk) {
            throw "passwordProtected no supera la verificacion HMAC: perfil manipulado o datos asociados distintos. No se ha borrado nada."
        }
        $aes = [System.Security.Cryptography.Aes]::Create()
        try {
            $aes.KeySize = 256
            $aes.Mode = [System.Security.Cryptography.CipherMode]::CBC
            $aes.Padding = [System.Security.Cryptography.PaddingMode]::PKCS7
            $aes.Key = $encKey
            $aes.IV = $iv
            $decryptor = $aes.CreateDecryptor()
            try {
                $plain = $decryptor.TransformFinalBlock(
                    $ciphertext, 0, $ciphertext.Length)
            } catch {
                throw "No se pudo descifrar la clave local zdla1 del perfil USB. No se ha borrado nada."
            } finally { $decryptor.Dispose() }
            return [System.Text.Encoding]::UTF8.GetString($plain)
        } finally { $aes.Dispose() }
    }
    $scheme = ""
    $data = $text
    if ($text -match '^([A-Za-z0-9_-]+):(.+)$') {
        $scheme = $Matches[1].ToLowerInvariant()
        $data = $Matches[2].Trim()
    }
    if ($scheme -in @("dpapi", "dpapi-user", "dpapi-machine", "rsa", "rsa-oaep")) {
        throw "La clave local del perfil USB usa proteccion '$scheme', que WinPE no puede descifrar en este equipo. Vuelve a crear el USB con el Builder. No se ha borrado nada."
    }
    try { $bytes = [Convert]::FromBase64String($data) }
    catch { throw "La clave local protegida del perfil USB no es base64 valido. No se ha borrado nada." }
    if ($scheme -eq "base64-utf8") {
        return [System.Text.Encoding]::UTF8.GetString($bytes)
    }
    if ($scheme -in @("", "unattend-base64", "base64-utf16le", "unattend")) {
        $decoded = [System.Text.Encoding]::Unicode.GetString($bytes)
        if ($decoded.EndsWith("Password")) {
            return $decoded.Substring(0, $decoded.Length - "Password".Length)
        }
        if ($scheme -eq "base64-utf16le") { return $decoded }
        throw "La clave local protegida del perfil USB no tiene el formato unattend-base64 esperado. No se ha borrado nada."
    }
    throw "La clave local del perfil USB usa un esquema de proteccion no reconocido ('$scheme'). No se ha borrado nada."
}

function Get-ZDLocalAccountCanonical {
    param([string]$Username, [string]$PasswordMode,
          [string]$PasswordProtectedText, [string]$PasswordPlain,
          $MustChangePassword)
    $must = if ($null -eq $MustChangePassword) { "" }
            elseif ([bool]$MustChangePassword) { "true" } else { "false" }
    $fields = @(
        "zerodeploy-usb-local-account-v1",
        $Username,
        $PasswordMode,
        $PasswordProtectedText,
        $PasswordPlain,
        $must
    )
    return (($fields | ForEach-Object { ConvertTo-Base64Url $_ }) -join ".")
}

function Get-ZDLocalAccountCanonicalBuilder {
    # Canonico exacto del Builder (UsbLocalAccountProtector): modo tal
    # cual viaja (technician-defined/generated-temporary) y cambio 1/0.
    param([string]$Username, [string]$RawPasswordMode,
          [string]$PasswordProtectedText, $MustChangePassword)
    $fields = @(
        "zerodeploy-usb-local-account-v1",
        $Username,
        $RawPasswordMode,
        $PasswordProtectedText,
        $(if ([bool]$MustChangePassword) { "1" } else { "0" })
    )
    return (($fields | ForEach-Object { ConvertTo-Base64Url $_ }) -join ".")
}

function Get-ZDLocalAccountPlan {
    # Lee localAccount de forma tolerante y devuelve el plan de cuenta.
    # Se llama ANTES de la GUI/borrado: cualquier contrato invalido,
    # firma mala o clave no descifrable aborta sin borrar nada.
    param(
        $Profile,
        [string]$UsbMode = "workshop",
        [string]$ProfileCanonical = "",
        [string]$PublicKeyPath = ""
    )
    $isSupplierOrEndUser = ($UsbMode -in @("supplier", "enduser"))
    $plan = [PSCustomObject]@{
        Username = "usuario"
        PasswordMode = "generated"
        MustChangePassword = [bool]$isSupplierOrEndUser
        HasProfilePassword = $false
        PasswordProtectedText = ""
        PasswordPlain = ""
        Signed = $false
        ShowPasswordOnFinal = $true
        Source = "default-generated"
        RawPasswordMode = "generated"
        ProfileId = if ($Profile -and $Profile.profileId) { [string]$Profile.profileId } else { "" }
        UsbMode = $UsbMode
        PublicKeyPath = $PublicKeyPath
        MustChangeDeclared = $null
    }
    $local = if ($Profile) { $Profile.PSObject.Properties["localAccount"] } else { $null }
    if (-not $local -or $null -eq $local.Value) {
        Write-WinPELog "Cuenta local: sin localAccount en el perfil; usuario 'usuario', clave aleatoria por despliegue$(if ($isSupplierOrEndUser) { ', temporal con cambio obligatorio al primer inicio' } else { '' })."
        return $plan
    }
    $account = $local.Value
    if ($account -is [string] -or $account -is [System.Array]) {
        throw "localAccount del perfil USB debe ser un objeto (username, passwordMode, passwordProtected, mustChangePassword). No se ha borrado nada."
    }

    $usernameRaw = Get-ZDPropertyValue $account @("username", "userName", "name")
    if ($usernameRaw) { $plan.Username = ([string]$usernameRaw).Trim() }
    Assert-ZDLocalUsername $plan.Username

    $modeRaw = Get-ZDPropertyValue $account @("passwordMode", "mode")
    $rawMode = if ($modeRaw) { ([string]$modeRaw).Trim().ToLowerInvariant() } else { "generated" }
    $plan.RawPasswordMode = $rawMode
    $mode = switch ($rawMode) {
        "tech" { "technician"; break }
        "technician" { "technician"; break }
        "technician-defined" { "technician"; break }
        "random" { "generated"; break }
        "generated" { "generated"; break }
        "temp" { "temporary"; break }
        "temporary" { "temporary"; break }
        "generated-temporary" { "generated-temporary"; break }
        default {
            throw "El modo de clave local del perfil USB no es valido ('$modeRaw'): usa technician-defined o generated-temporary. No se ha borrado nada."
        }
    }
    $plan.PasswordMode = $mode

    $mustRaw = Get-ZDPropertyValue $account @("mustChangePassword", "mustChange", "changePasswordAtFirstLogon")
    $mustDeclared = $null
    if ($null -ne $mustRaw) {
        $mustDeclared = if ($mustRaw -is [bool]) { [bool]$mustRaw }
            elseif ([string]$mustRaw -match '^(?i)true|1|yes|si$') { $true }
            elseif ([string]$mustRaw -match '^(?i)false|0|no$') { $false }
            else { throw "mustChangePassword del perfil USB no es un booleano valido. No se ha borrado nada." }
        $plan.MustChangePassword = [bool]$mustDeclared
        $plan.MustChangeDeclared = [bool]$mustDeclared
    }

    $plan.PasswordProtectedText = ConvertTo-ZDPasswordProtectedText `
        (Get-ZDPropertyValue $account @("passwordProtected", "protectedPassword"))
    $plainRaw = Get-ZDPropertyValue $account @("password")
    # La clave en claro no se recorta: los espacios pueden ser parte de ella.
    $plan.PasswordPlain = if ($null -ne $plainRaw) { [string]$plainRaw } else { "" }
    $plan.HasProfilePassword = [bool]($plan.PasswordProtectedText -or $plan.PasswordPlain)

    # Firma separada (misma clave RSA del Builder que firma el perfil).
    $signatureRaw = Get-ZDPropertyValue $Profile @("localAccountSignature")
    if ($signatureRaw) {
        if (-not $ProfileCanonical -or -not $PublicKeyPath -or -not (Test-Path $PublicKeyPath)) {
            throw "El perfil USB trae localAccount firmado pero WinPE no puede verificarlo. No se ha borrado nada."
        }
        $algorithmRaw = Get-ZDPropertyValue $Profile @("localAccountSignatureAlgorithm")
        if ($algorithmRaw -and [string]$algorithmRaw -notin @(
                "RS256-PKCS1-CSPBLOB", "RS256", "RSA-SHA256")) {
            throw "El algoritmo de firma de la cuenta local no es reconocido ('$algorithmRaw'). No se ha borrado nada."
        }
        $mustForCanonical = if ($null -ne $mustDeclared) {
            [bool]$mustDeclared
        } else { [bool]$plan.MustChangePassword }
        $canonicalCandidates = @(
            (Get-ZDLocalAccountCanonicalBuilder -Username $plan.Username `
                -RawPasswordMode $rawMode `
                -PasswordProtectedText $plan.PasswordProtectedText `
                -MustChangePassword $mustForCanonical),
            (Get-ZDLocalAccountCanonical -Username $plan.Username `
                -PasswordMode $mode -PasswordProtectedText $plan.PasswordProtectedText `
                -PasswordPlain $plan.PasswordPlain -MustChangePassword $mustDeclared)
        )
        $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider
        try {
            $rsa.ImportCspBlob([Convert]::FromBase64String((Get-Content $PublicKeyPath -Raw).Trim()))
            $signatureBytes = [Convert]::FromBase64String([string]$signatureRaw)
            $valid = $false
            foreach ($localCanonical in $canonicalCandidates) {
                if ($rsa.VerifyData(
                        [System.Text.Encoding]::ASCII.GetBytes($ProfileCanonical + "." + $localCanonical),
                        [System.Security.Cryptography.CryptoConfig]::MapNameToOID("SHA256"),
                        $signatureBytes)) {
                    $valid = $true
                    break
                }
            }
        } catch {
            throw "No se pudo verificar la firma de la cuenta local del perfil USB. No se ha borrado nada."
        } finally { $rsa.Dispose() }
        if (-not $valid) {
            throw "La firma de la cuenta local del perfil USB no es valida: localAccount ha sido modificado. No se ha borrado nada."
        }
        $plan.Signed = $true
    }

    if ($mode -eq "generated" -and $plan.HasProfilePassword) {
        # Generada significa unica por despliegue: la clave del perfil se
        # ignora y se borra de memoria, nunca se reutiliza entre equipos.
        Write-WinPELog "AVISO: localAccount generated trae clave en el perfil; se ignora y se generara una unica para este equipo."
        $plan.PasswordProtectedText = ""
        $plan.PasswordPlain = ""
        $plan.HasProfilePassword = $false
    }
    if ($plan.HasProfilePassword -and -not $plan.Signed) {
        throw "El perfil USB trae una clave local sin firmar (localAccountSignature). Por seguridad no se acepta una clave inyectable editando usb-profile.json: vuelve a crear el USB con el Builder o usa passwordMode generated/temporary sin clave. No se ha borrado nada."
    }
    if ($mode -eq "technician" -and -not $plan.HasProfilePassword) {
        throw "localAccount technician-defined no trae clave firmada (passwordProtected). Vuelve a crear el USB con el Builder o usa generated-temporary. No se ha borrado nada."
    }
    if ($isSupplierOrEndUser -and $mode -eq "technician") {
        throw "Un USB de proveedor/usuario no puede llevar la clave fija del tecnico: usa passwordMode generated-temporary, con cambio obligatorio al primer inicio. No se ha borrado nada."
    }
    if ($mode -eq "temporary") {
        # Temporal implica cambio obligatorio, lo declare o no el perfil.
        $plan.MustChangePassword = $true
    }
    if ($isSupplierOrEndUser -and -not $plan.MustChangePassword) {
        Write-WinPELog "AVISO: proveedor/usuario con mustChangePassword=false; se fuerza el cambio obligatorio al primer inicio."
        $plan.MustChangePassword = $true
    }
    if ($plan.HasProfilePassword) {
        # Validar ahora (descifrable + politica) para no descubrirlo tras
        # borrar el disco. La clave no se registra en ningun log.
        $probe = if ($plan.PasswordProtectedText) {
            Resolve-ZDProtectedPassword $plan.PasswordProtectedText $plan
        } else { $plan.PasswordPlain }
        try { Assert-ZDLocalPassword $probe $plan.Username }
        finally { $probe = $null }
        if ($plan.PasswordPlain -and -not $plan.PasswordProtectedText) {
            Write-WinPELog "AVISO: la clave local viaja en claro en usb-profile.json (firmada). El Builder deberia emitir passwordProtected."
        }
    }
    # La temporal se muestra una vez en la pantalla final (aunque el
    # Builder ya pidiera confirmarla al crear el USB: quien instala
    # puede ser otra persona); la del tecnico nunca se expone aqui.
    $plan.ShowPasswordOnFinal = (-not $plan.HasProfilePassword) -or
        ($mode -in @("temporary", "generated-temporary"))
    $plan.Source = if ($plan.Signed) { "profile-signed" } else { "profile-unsigned-generated" }
    Write-WinPELog "Cuenta local: usuario '$($plan.Username)', modo $mode, cambio obligatorio al primer inicio: $(if ($plan.MustChangePassword) { 'si' } else { 'no' }) (clave no registrada)."
    return $plan
}

function Resolve-ZDLocalAccountPassword {
    param($Plan)
    if ($Plan.HasProfilePassword) {
        $password = if ($Plan.PasswordProtectedText) {
            Resolve-ZDProtectedPassword $Plan.PasswordProtectedText $Plan
        } else { [string]$Plan.PasswordPlain }
        Assert-ZDLocalPassword $password $Plan.Username
        return $password
    }
    return (New-RandomLocalPassword)
}

function Get-ZDLocalPasswordHashRecord {
    # Registro auditable sin guardar la clave: PBKDF2-HMAC-SHA256 con sal
    # aleatoria por despliegue. Sirve para comprobar a posteriori que
    # clave se entrego sin que el estado permita recuperarla.
    param([string]$Password)
    $salt = New-Object byte[] 16
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($salt) } finally { $rng.Dispose() }
    $iterations = 210000
    $kdf = New-Object System.Security.Cryptography.Rfc2898DeriveBytes(
        $Password, $salt, $iterations,
        [System.Security.Cryptography.HashAlgorithmName]::SHA256)
    try { $hash = $kdf.GetBytes(32) } finally { $kdf.Dispose() }
    return [ordered]@{
        algorithm = "PBKDF2-HMAC-SHA256"
        iterations = $iterations
        saltBase64 = [Convert]::ToBase64String($salt)
        hashBase64 = [Convert]::ToBase64String($hash)
    }
}

function Write-ZDLocalAccountState {
    # Estado seguro en el destino (sin clave): usuario, modo, hash con
    # sal, serie del equipo y fecha. SetupComplete lo lee (via el .cmd de
    # variables generado y Set-ZeroDeployLocalAccount.ps1) para aplicar
    # net user /logonpasswordchg:yes y las ACL con el usuario real.
    param(
        [string]$TargetLetter,
        $Plan,
        [string]$Password,
        [string]$ComputerName = "",
        [string]$UsbMode = "",
        [string]$ProfileId = ""
    )
    $serial = ""
    try { $serial = ([string]$script:WinPEDevice.serialNumber).Trim() } catch { }
    $state = [ordered]@{
        schemaVersion = 1
        username = [string]$Plan.Username
        passwordMode = [string]$Plan.PasswordMode
        mustChangePassword = [bool]$Plan.MustChangePassword
        passwordHash = (Get-ZDLocalPasswordHashRecord $Password)
        deviceSerialNumber = $serial
        computerName = $ComputerName
        usbMode = $UsbMode
        profileId = $ProfileId
        createdAtUtc = [DateTime]::UtcNow.ToString("o")
        passwordSavedConfirmed = $false
        passwordSavedConfirmedAtUtc = $null
        mustChangeAppliedAtUtc = $null
    }
    $json = $state | ConvertTo-Json -Depth 6
    $paths = @()
    foreach ($dir in @("${TargetLetter}:\ProgramData\ZeroDeploy",
                       "${TargetLetter}:\ZeroDeploy")) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $path = Join-Path $dir "local-account-state.json"
        Set-Content -Path $path -Value $json -Encoding UTF8
        $paths += $path
    }
    # Variables para SetupComplete.cmd. Usuario validado sin comillas ni
    # caracteres de control; forma set "VAR=..." y % duplicado para que
    # un usuario con espacios o simbolos no rompa ni inyecte en el .cmd.
    $scriptsDir = "${TargetLetter}:\Windows\Setup\Scripts"
    New-Item -ItemType Directory -Path $scriptsDir -Force | Out-Null
    $cmdUsername = ([string]$Plan.Username).Replace("%", "%%")
    $vars = @(
        "@echo off",
        "REM Generado por ZeroDeploy WinPE. Sin clave: solo usuario y cambio obligatorio.",
        "set `"ZD_LOCAL_USERNAME=$cmdUsername`"",
        "set `"ZD_LOCAL_MUST_CHANGE=$(if ($Plan.MustChangePassword) { '1' } else { '0' })`""
    )
    Set-Content -Path (Join-Path $scriptsDir "ZeroDeploy-LocalAccount.cmd") `
        -Value $vars -Encoding ASCII
    $script:LocalAccountStatePaths = $paths
    $script:LocalAccountCreated = $true
    Write-WinPELog "Estado de cuenta local registrado sin clave (usuario '$($Plan.Username)', serie '$serial', hash PBKDF2 con sal)."
    return $state
}

function Confirm-ZDLocalPasswordSaved {
    # Registra la confirmacion de clave guardada en el estado del destino
    # antes de permitir el reinicio. Nunca escribe la clave.
    if ($script:LocalPasswordSavedConfirmed) { return }
    $script:LocalPasswordSavedConfirmed = $true
    $confirmedAt = [DateTime]::UtcNow.ToString("o")
    foreach ($path in @($script:LocalAccountStatePaths)) {
        try {
            if (-not (Test-Path $path)) { continue }
            $state = Get-Content $path -Raw | ConvertFrom-Json
            $state | Add-Member -NotePropertyName passwordSavedConfirmed `
                -NotePropertyValue $true -Force
            $state | Add-Member -NotePropertyName passwordSavedConfirmedAtUtc `
                -NotePropertyValue $confirmedAt -Force
            Set-Content -Path $path -Value ($state | ConvertTo-Json -Depth 6) -Encoding UTF8
        } catch {
            Write-WinPELog "AVISO: no se pudo registrar la confirmacion de clave guardada en $path."
        }
    }
    $username = if ($script:LocalAccountPlan) { [string]$script:LocalAccountPlan.Username } else { "" }
    Write-WinPELog "Clave local confirmada como guardada por el usuario (cuenta '$username', $confirmedAt UTC; la clave no se registra)."
}


# ------------------------------------------------------------- backup v5
function Get-ZDBackupLibraryPath {
    # OJO: quien llama debe hacer dot-source en el ambito del script; si se
    # cargara dentro de esta funcion, las funciones se perderian al salir.
    param([string]$StageRoot = "")
    $candidates = @(
        "X:\Windows\System32\ZeroDeploy\ZeroDeploy-Backup.ps1",
        (Join-Path $PSScriptRoot "ZeroDeploy-Backup.ps1")
    )
    if ($StageRoot) { $candidates += (Join-Path $StageRoot "WinPE\ZeroDeploy-Backup.ps1") }
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path $candidate)) { return $candidate }
    }
    return $null
}

function ConvertTo-ZDSecureString {
    param([string]$Plain)
    if ([string]::IsNullOrEmpty($Plain)) { return $null }
    return (ConvertTo-SecureString $Plain -AsPlainText -Force)
}

function Show-BackupConfirmPrompt {
    <#
    Puerta de seguridad del backup: si el backup pedido fallo, quedo parcial
    o no cabe, el disco NO se borra sin una confirmacion explicita adicional
    (HTA con casilla, o consola escribiendo BORRAR SIN RESPALDO).
    Devuelve "continue" | "cancel" | "back".
    #>
    param([string]$Title, [string[]]$Details = @(), [bool]$AllowBack = $false)
    Stop-WinPEProgressGui
    $ui = [ordered]@{
        screen = "backupConfirm"
        mode = $script:WinPEMode
        edition = $script:WinPEEdition
        planLabel = $script:WinPEPlanLabel
        companyName = $script:WinPECompanyName
        accentColor = $script:WinPEAccentColor
        logoPath = $script:WinPELogoPath
        backupTitle = $Title
        backupDetails = @($Details)
        allowBack = $AllowBack
        device = $script:WinPEDevice
        phases = $script:WinPEPhases
    }
    $result = Invoke-WinPEGui -UiObject $ui -Wait
    if ($result -and $result.action) {
        if ($result.action -eq "continueWithoutBackup") { return "continue" }
        if ($result.action -eq "backToSetup" -and $AllowBack) { return "back" }
        return "cancel"
    }
    Write-Host ""
    Write-Host $Title -ForegroundColor Yellow
    foreach ($detail in $Details) { Write-Host " - $detail" }
    if ($AllowBack) {
        $ans = Read-Host "Escribe VOLVER para cambiar opciones, BORRAR SIN RESPALDO para seguir sin backup completo, o pulsa Intro para cancelar sin borrar"
        if ($ans -eq "VOLVER") { return "back" }
    } else {
        $ans = Read-Host "Escribe BORRAR SIN RESPALDO para seguir sin backup completo, o pulsa Intro para cancelar sin borrar"
    }
    if ($ans -eq "BORRAR SIN RESPALDO") { return "continue" }
    return "cancel"
}

function Invoke-ZDUsbBackupPhase {
    <#
    Backup previo al borrado. Devuelve Action=proceed|cancel|back.
    Solo con proceed (backup correcto, o confirmacion explicita de seguir
    sin el) se reserva el uso del USB y se limpia el disco.
    #>
    param($PromptRes, $Policy, $OfflineInfo, [string]$StageRoot,
          [string]$StageDrive, [string]$ComputerName)

    $outcome = [PSCustomObject]@{
        Action = "proceed"; Result = $null; BackupFolder = ""
        DestinationType = ""; Encrypted = $false; PrimaryUser = ""
        Categories = @(); NetworkDrive = ""; SummaryText = "No solicitado"
    }
    if (-not $PromptRes.SaveData) { return $outcome }

    $backup = $PromptRes.Backup
    $selectedProfiles = @($OfflineInfo.Profiles |
        Where-Object { $PromptRes.SelectedUsers -contains $_.Name })
    $categories = @($backup.Categories)
    if (-not $Policy.AllowPrinters) { $categories = @($categories | Where-Object { $_ -ne "Printers" }) }
    if (-not $Policy.AllowSettings) { $categories = @($categories | Where-Object { $_ -ne "Settings" }) }
    $outcome.Categories = $categories
    if ($selectedProfiles.Count -gt 0) { $outcome.PrimaryUser = $selectedProfiles[0].Name }

    $problems = @()
    if (-not $Policy.Enabled) { $problems += "El backup esta desactivado por la politica del perfil." }
    if ($selectedProfiles.Count -eq 0 -and @($PromptRes.ExtraPaths).Count -eq 0) {
        $problems += "No se detectaron perfiles anteriores que salvar (disco vacio, otro sistema o BitLocker bloqueado)."
    }
    if ($OfflineInfo.BitLockerLocked.Count -gt 0) {
        $problems += "Hay volumenes BitLocker bloqueados ($($OfflineInfo.BitLockerLocked -join ', ')): sus datos no se pueden salvar sin la clave de recuperacion."
    }
    $encrypt = [bool]$backup.Encrypt
    if ($encrypt -and -not $Policy.AllowEncryption) {
        $problems += "El cifrado del backup es una funcion Pro y este USB es $($script:WinPEPlanLabel)."
        $encrypt = $false
    }
    if ($encrypt -and (-not $backup.Password -or $backup.Password.Length -lt 8)) {
        $problems += "Cifrado pedido sin contrasena valida (minimo 8 caracteres)."
    }
    if ($encrypt -and -not (Test-ZDEncryptionAvailable)) {
        $problems += "El cifrado AES/PBKDF2 no esta disponible en este WinPE; no se hara un backup sin cifrar haciendolo pasar por cifrado."
    }

    # Destino: USB (particion de datos/staging), disco externo o red UNC.
    $destinationType = [string]$backup.DestinationType
    $destinationRoot = ""
    $networkDrive = ""
    if ($destinationType -eq "network") {
        if (-not $Policy.AllowNetwork) {
            $problems += "El backup a red es una funcion Pro y este USB es $($script:WinPEPlanLabel)."
        } else {
            try {
                Write-WinPELog "Conectando al destino de red $($backup.NetworkPath)..."
                $networkDrive = Connect-ZDNetworkDestination -UncPath $backup.NetworkPath `
                    -UserName $backup.NetworkUser -Password $backup.NetworkPassword
                $destinationRoot = Join-Path $networkDrive "ZeroDeploy-Backup"
            } catch { $problems += $_.Exception.Message }
        }
    } elseif ($destinationType -eq "external") {
        if (-not $Policy.AllowExternalDisk) {
            $problems += "El backup a disco externo esta desactivado por la politica del perfil."
        } elseif ($backup.ExternalDrive -match '^[A-Z]$' -and
                  (Test-Path "$($backup.ExternalDrive):\")) {
            $extPart = Get-Partition -DriveLetter $backup.ExternalDrive -ErrorAction SilentlyContinue
            $extDisk = if ($extPart) { Get-Disk -Number $extPart.DiskNumber -ErrorAction SilentlyContinue } else { $null }
            $stagePartB = Get-Partition -DriveLetter $StageDrive -ErrorAction SilentlyContinue
            if (-not $extDisk -or $extDisk.BusType -ne "USB" -or
                ($stagePartB -and $extDisk.Number -eq $stagePartB.DiskNumber) -or
                ($script:TargetDiskNumber -ge 0 -and $extDisk.Number -eq $script:TargetDiskNumber)) {
                $problems += "El destino externo no es un disco USB distinto del pendrive de despliegue y del disco destino."
            } else {
                $destinationRoot = "$($backup.ExternalDrive):\ZeroDeploy-Backup"
            }
        } else {
            $problems += "El disco externo elegido ya no esta disponible."
        }
    } else {
        $destinationType = "usb"
        $destinationRoot = Join-Path $StageRoot "UserBackup"
    }
    $outcome.DestinationType = $destinationType
    $outcome.Encrypted = $encrypt
    $outcome.NetworkDrive = $networkDrive

    $estimate = Get-ZDBackupEstimate -Profiles $selectedProfiles `
        -Categories $categories -ExtraPaths @($PromptRes.ExtraPaths)
    if ($destinationRoot) {
        $free = Get-ZDFreeSpaceBytes $destinationRoot
        Write-WinPELog "Backup estimado: $([math]::Round($estimate.Bytes / 1MB)) MB en $($estimate.Files) archivos; libre en destino: $(if ($free -ge 0) { [math]::Round($free / 1GB, 2) } else { '?' }) GB."
        if ($free -ge 0 -and ($estimate.Bytes * 1.02 + 10485760) -gt $free) {
            $problems += "No cabe en el destino: hacen falta unos $([math]::Round($estimate.Bytes / 1GB, 2)) GB y hay $([math]::Round($free / 1GB, 2)) GB libres. Elige otro destino o menos categorias."
        }
        $destVolume = Get-Volume -DriveLetter $destinationRoot.Substring(0, 1) -ErrorAction SilentlyContinue
        if ($destVolume -and [string]$destVolume.FileSystem -eq "FAT32") {
            Write-WinPELog "AVISO: destino FAT32 (limite 4 GB por archivo); si algun archivo lo supera, el backup fallara y se pedira confirmacion antes de borrar."
        }
    }
    if ($estimate.Placeholders -gt 0) {
        Write-WinPELog "AVISO: $($estimate.Placeholders) archivo(s) OneDrive/nube sin descargar (placeholder) no se copiaran; su contenido solo esta en la nube."
    }

    if ($problems.Count -gt 0) {
        if ($networkDrive) { Disconnect-ZDNetworkDestination $networkDrive; $outcome.NetworkDrive = "" }
        $decision = Show-BackupConfirmPrompt -AllowBack $true `
            -Title "El backup pedido no se puede hacer tal cual. No se ha borrado nada." `
            -Details ($problems + @("Puedes volver a las opciones, cancelar sin borrar, o confirmar explicitamente que se borre el disco SIN este backup."))
        $outcome.Action = $decision
        if ($decision -eq "continue") {
            $outcome.SummaryText = "Sin backup (confirmado explicitamente pese al aviso)"
            Write-WinPELog "El usuario confirmo explicitamente borrar SIN el backup pedido."
        }
        return $outcome
    }

    $runName = "{0}-{1}" -f $ComputerName, (Get-Date -Format "yyyyMMdd-HHmmss")
    $backupFolder = Join-Path $destinationRoot $runName
    $outcome.BackupFolder = $backupFolder

    Start-WinPEProgressGui
    Set-WinPEProgress "Salvando datos" 12 "Copiando perfiles seleccionados a $destinationType..."
    $script:ZDBackupProgressAction = {
        param($fraction, $msg)
        $percent = 12 + [int](10 * [math]::Max(0, [math]::Min(1, $fraction)))
        Set-WinPEProgress "Salvando datos" $percent $msg
    }
    try {
        $backupResult = Invoke-ZDBackup -BackupFolder $backupFolder `
            -Profiles $selectedProfiles -Categories $categories `
            -ExtraPaths @($PromptRes.ExtraPaths) `
            -DestinationType $destinationType -ComputerName $ComputerName `
            -SourceDrive ([string]$OfflineInfo.SourceDrive) `
            -Printers @($OfflineInfo.Printers) `
            -Encrypt $encrypt -Password $backup.Password `
            -InitialWarnings @($OfflineInfo.Warnings)
    } catch {
        $backupResult = [PSCustomObject]@{
            Success = $false; Partial = $false; Verified = $false
            FileCount = 0; TotalBytes = [long]0; SkippedCount = 0
            Errors = @($_.Exception.Message); Warnings = @()
            PlaceholderCount = 0; EfsCount = 0
        }
    } finally {
        $script:ZDBackupProgressAction = $null
        # Las contrasenas no sobreviven a esta fase.
        $backup.Password = $null
        $backup.NetworkPassword = $null
    }
    $outcome.Result = $backupResult
    foreach ($warning in @($backupResult.Warnings)) { Write-WinPELog "AVISO backup: $warning" }

    if ($backupResult.Success) {
        Write-WinPELog "Backup completado y verificado: $($backupResult.FileCount) archivos en $backupFolder"
        $outcome.SummaryText = "Si ($($backupResult.FileCount) archivos, destino $destinationType$(if ($encrypt) { ', cifrado' } else { '' }), verificado; copia en UsersBackup_Restored)"
        return $outcome
    }

    $details = @($backupResult.Errors | Select-Object -First 8)
    if ($backupResult.Partial) {
        $details += "Se copiaron $($backupResult.FileCount) archivos, pero el backup NO esta completo/verificado."
    }
    $details += "El disco todavia NO se ha borrado. Cancela para revisar el destino, o confirma explicitamente borrar sin backup completo."
    $decision = Show-BackupConfirmPrompt -AllowBack $false `
        -Title "El backup no se ha completado. No se ha borrado nada." -Details $details
    $outcome.Action = $decision
    if ($decision -eq "continue") {
        $outcome.SummaryText = "Backup incompleto (confirmado explicitamente seguir)"
        Write-WinPELog "El usuario confirmo explicitamente borrar pese al backup incompleto."
        Start-WinPEProgressGui
    } elseif ($networkDrive) {
        Disconnect-ZDNetworkDestination $networkDrive
        $outcome.NetworkDrive = ""
    }
    return $outcome
}

function Show-UsbWinPEPrompt {
    param(
        [string[]]$DetectedUsers = @(),
        $AppsConfig = $null,
        $ProfileState = $null,
        [string]$TargetDiskText = "",
        [string]$StageRoot = "",
        $BackupUi = $null,
        $BackupPolicy = $null
    )
    $profile = $ProfileState.Profile
    $mode = [string]$profile.mode
    $fixedIds = @($profile.fixedAppIds | ForEach-Object { [string]$_ })
    $apps = @()
    if ($AppsConfig -and $AppsConfig.apps) {
        foreach ($app in @($AppsConfig.apps)) {
            $mandatory = ([string]$app.category -eq "Mandatory")
            $apps += [ordered]@{
                id = [string]$app.id
                name = [string]$app.name
                description = [string]$app.description
                mandatory = $mandatory
                selected = ($mandatory -or ($fixedIds -contains [string]$app.id))
            }
        }
    }

    $logoPath = ""
    $logoConfigPath = if ($AppsConfig) { [string]$AppsConfig.branding.logoPath } else { "" }
    if ([string]$profile.edition -eq "free") { $logoConfigPath = "Assets\zerodeploy-default.png" }
    if ($logoConfigPath -and $StageRoot) {
        # Solo logos dentro de PostInstall (apps.json no esta firmado).
        $postRoot = [System.IO.Path]::GetFullPath((Join-Path $StageRoot "PostInstall")).TrimEnd("\") + "\"
        $candidate = [System.IO.Path]::GetFullPath((Join-Path $postRoot $logoConfigPath))
        if ($candidate.StartsWith($postRoot, [StringComparison]::OrdinalIgnoreCase) -and
            (Test-Path $candidate)) { $logoPath = $candidate }
    }
    $script:WinPELogoPath = $logoPath
    $expiresText = ""
    if (-not [string]::IsNullOrWhiteSpace([string]$profile.expiresAtUtc)) {
        $expiresText = [DateTime]::Parse([string]$profile.expiresAtUtc, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::AdjustToUniversal).ToLocalTime().ToString("dd/MM/yyyy")
    }

    $ui = [ordered]@{
        screen = "setup"
        mode = $mode
        edition = [string]$profile.edition
        planLabel = Get-PlanLabel ([string]$profile.edition)
        companyName = $script:WinPECompanyName
        accentColor = $script:WinPEAccentColor
        logoPath = $logoPath
        defaultComputerName = "ZERODEPLOY-PC"
        targetDiskText = $TargetDiskText
        windowsEdition = if ($AppsConfig -and $AppsConfig.targetWindowsEdition) { [string]$AppsConfig.targetWindowsEdition } else { "Windows 11 Pro" }
        remainingInstallations = $ProfileState.RemainingInstallations
        expiresText = $expiresText
        detectedUsers = @($DetectedUsers)
        backup = $BackupUi
        apps = $apps
        device = (Get-WinPEDeviceInfo -TargetDiskText $TargetDiskText)
        phases = $script:WinPEPhases
    }
    $result = Invoke-WinPEGui -UiObject $ui -Wait
    if ($result) {
        if ($result.action -ne "install") {
            throw "Despliegue cancelado por el usuario. No se ha borrado nada."
        }
        $rb = $result.backup
        $backupChoice = [PSCustomObject]@{
            Categories = if ($rb -and $rb.categories) { @($rb.categories | ForEach-Object { [string]$_ }) }
                         elseif ($BackupPolicy) { @($BackupPolicy.DefaultCategories) } else { @() }
            DestinationType = if ($rb -and $rb.destinationType) { [string]$rb.destinationType } else { "usb" }
            ExternalDrive = if ($rb) { [string]$rb.externalDrive } else { "" }
            NetworkPath = if ($rb) { ([string]$rb.networkPath).Trim() } else { "" }
            NetworkUser = if ($rb) { ([string]$rb.networkUser).Trim() } else { "" }
            NetworkPassword = if ($rb) { ConvertTo-ZDSecureString ([string]$rb.networkPassword) } else { $null }
            Encrypt = if ($rb) { [bool]$rb.encrypt } else { $false }
            Password = if ($rb) { ConvertTo-ZDSecureString ([string]$rb.password) } else { $null }
        }
        return [PSCustomObject]@{
            ComputerName = ([string]$result.computerName).Trim()
            SaveData = [bool]$result.saveData
            SelectedUsers = @($result.selectedUsers | ForEach-Object { [string]$_ })
            ExtraPaths = if ($mode -ne "workshop") { @() } else {
                @($result.extraPaths | ForEach-Object { [string]$_ } | Where-Object {
                    $_ -notmatch '(?i)\\Windows\\System32\\config|\\SAM$|\\SECURITY$|\\SYSTEM$|\\NTUSER\.DAT$|Credential' })
            }
            SelectedAppIds = @($result.selectedAppIds | ForEach-Object { [string]$_ })
            Backup = $backupChoice
        }
    }

    # Respaldo de consola solo si HTA no esta disponible. Tambien exige confirmacion destructiva.
    Write-Host ""
    Write-Host "ZeroDeploy WinPE - modo $mode" -ForegroundColor Cyan
    Write-Host "Disco destino: $TargetDiskText"
    if ($mode -eq "workshop") {
        Write-Host "Aplicaciones disponibles:"
        foreach ($app in $apps) { Write-Host " - $($app.id): $($app.name)" }
        $selectedText = Read-Host "IDs de aplicaciones separados por comas (vacio = seleccion por defecto)"
        $selectedIds = if ([string]::IsNullOrWhiteSpace($selectedText)) {
            @($apps | Where-Object { $_.selected } | ForEach-Object { $_.id })
        } else {
            @($selectedText.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        }
    } else {
        Write-Host "Aplicaciones fijas: $($fixedIds -join ', ')"
        $selectedIds = $fixedIds
    }
    $name = (Read-Host "Nombre del equipo").Trim()
    $saveAns = Read-Host "Guardar datos de usuario anteriores? (S/N)"
    $extra = @()
    if ($mode -ne "enduser") {
        $extraText = Read-Host "Carpetas extra separadas por ; (vacio = ninguna)"
        if (-not [string]::IsNullOrWhiteSpace($extraText)) {
            $extra = @($extraText.Split(';') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        }
    }
    $backupChoice = [PSCustomObject]@{
        Categories = if ($BackupPolicy) { @($BackupPolicy.DefaultCategories) } else { @() }
        DestinationType = "usb"; ExternalDrive = ""
        NetworkPath = ""; NetworkUser = ""; NetworkPassword = $null
        Encrypt = $false; Password = $null
    }
    if ($saveAns -match '^[sSyY]') {
        Write-Host "Perfiles detectados: $($DetectedUsers -join ', ')"
        Write-Host "Avisos: no se incluyen contrasenas, certificados ni archivos OneDrive sin descargar; BitLocker bloqueado impide salvar."
        if ($BackupPolicy -and $BackupPolicy.AllowEncryption) {
            $encAns = Read-Host "Cifrar el backup con contrasena? (S/N)"
            if ($encAns -match '^[sSyY]') {
                $pw1 = Read-Host "Contrasena del backup (minimo 8)" -AsSecureString
                $pw2 = Read-Host "Repite la contrasena" -AsSecureString
                $plain1 = [Runtime.InteropServices.Marshal]::PtrToStringBSTR(
                    [Runtime.InteropServices.Marshal]::SecureStringToBSTR($pw1))
                $plain2 = [Runtime.InteropServices.Marshal]::PtrToStringBSTR(
                    [Runtime.InteropServices.Marshal]::SecureStringToBSTR($pw2))
                if ($plain1 -ne $plain2 -or $plain1.Length -lt 8) {
                    throw "Las contrasenas del backup no coinciden o son cortas. No se ha borrado nada."
                }
                $plain1 = $null; $plain2 = $null
                $backupChoice.Encrypt = $true
                $backupChoice.Password = $pw1
            }
        }
    }
    $confirm = Read-Host "ATENCION: se borrara el disco destino. Escribe BORRAR para continuar"
    if ($confirm -ne "BORRAR") { throw "Despliegue cancelado por el usuario. No se ha borrado nada." }
    return [PSCustomObject]@{
        ComputerName = $name
        SaveData = ($saveAns -match '^[sSyY]')
        SelectedUsers = $DetectedUsers
        ExtraPaths = $extra
        SelectedAppIds = $selectedIds
        Backup = $backupChoice
    }
}

$script:UsbUseReserved = $false
$script:DiskCleanStarted = $false
$script:UsbBackupVerified = $false
$script:TargetDiskNumber = -1
try {
# Modulo de licencias desde boot.wim (nunca desde el USB editable). Se
# carga en el ambito principal para que sus funciones queden disponibles.
$zdLicensingModulePath = Get-ZDLicensingModulePath
. $zdLicensingModulePath
# 1. Localizar _DeployStage. Se prefiere el que lleva perfil USB firmado;
# un _DeployStage antiguo en otro disco no debe imponerse al USB correcto.
$stageCandidates = @()
foreach ($vol in (Get-Volume | Where-Object { $_.DriveLetter -and $_.DriveLetter -ne 'X' })) {
    $candidate = "$($vol.DriveLetter):\_DeployStage"
    if ((Test-Path (Join-Path $candidate "sources\install.esd")) -or
        (Test-Path (Join-Path $candidate "sources\install.wim"))) {
        $stageCandidates += [PSCustomObject]@{
            Drive = [string]$vol.DriveLetter
            HasProfile = (Test-Path (Join-Path $candidate "usb-profile.json"))
            HasMeta = (Test-Path (Join-Path $candidate "deploy-meta.json"))
        }
    }
}
$withProfile = @($stageCandidates | Where-Object { $_.HasProfile })
if ($withProfile.Count -gt 1) {
    throw "Hay mas de un _DeployStage con perfil USB firmado ($($withProfile.Drive -join ', ')). Deja conectado solo el pendrive ZeroDeploy correcto y reinicia. No se ha borrado nada."
}
$stageDrive = if ($withProfile.Count -eq 1) { $withProfile[0].Drive }
              elseif ($stageCandidates.Count -eq 1) { $stageCandidates[0].Drive }
              else { $null }
if (-not $stageDrive) {
    throw "No se encontro _DeployStage con install.esd/install.wim en ninguna unidad."
}

$stageRoot = "${stageDrive}:\_DeployStage"
$script:StageRootForGui = $stageRoot
$script:WinPELogFile = Join-Path $stageRoot "zerodeploy-winpe.log"
Write-WinPELog "Staging encontrado en: $stageRoot"

# 2. Determinar si venimos de remoto/RMM (deploy-meta.json) o de arranque por USB
$metaFile = Join-Path $stageRoot "deploy-meta.json"
# El modo remoto/RMM es fase 2 y va separado de la herramienta USB: solo
# se activa si boot.wim lo autoriza expresamente (archivo dentro de la
# imagen, no en el staging). Un deploy-meta.json en el USB ya NO salta el
# perfil firmado ni los limites Free/Pro.
$remoteAllowed = Test-Path "X:\Windows\System32\ZeroDeploy\allow-remote-mode.txt"
$isRemoteMode = $remoteAllowed -and (Test-Path $metaFile)
if ((Test-Path $metaFile) -and -not $remoteAllowed) {
    Write-WinPELog "AVISO: deploy-meta.json presente pero el modo remoto no esta autorizado en este WinPE (kit USB); se ignora y se exige perfil USB firmado."
}
# Sin unattend/SetupComplete no hay cuenta local segura ni cambio
# obligatorio: se comprueba ahora, con el disco todavia intacto.
$earlyUnattend = Join-Path $stageRoot "unattend.xml"
if (-not (Test-Path $earlyUnattend)) {
    $earlyUnattend = Join-Path $stageRoot "WinPE\unattend.xml"
}
if (-not (Test-Path $earlyUnattend) -or
    -not (Test-Path (Join-Path $stageRoot "WinPE\SetupComplete.cmd"))) {
    throw "El paquete esta incompleto (faltan unattend.xml o WinPE\SetupComplete.cmd): sin ellos no se puede crear la cuenta local segura. Vuelve a crear el USB con el Builder. No se ha borrado nada."
}
$chosenName = ""
$saveUsbData = $false
$selectedUsbUsers = @()
$extraUsbPaths = @()
$selectedAppIds = @()
$usbProfileState = $null
$backupOutcome = $null
$backupPolicy = $null
$usbMode = "remote"
$targetDiskPreview = $null
$targetDiskText = "Disco interno"
$appsCfg = $null
$appsCfgFile = Join-Path $stageRoot "PostInstall\apps.json"
if (Test-Path $appsCfgFile) {
    try {
        $appsCfg = Get-Content $appsCfgFile -Raw | ConvertFrom-Json
        if ($appsCfg.branding.companyName) { $script:WinPECompanyName = [string]$appsCfg.branding.companyName }
        if ($appsCfg.branding.accentColor) { $script:WinPEAccentColor = [string]$appsCfg.branding.accentColor }
        if ($appsCfg.branding.logoPath) {
            $logoCandidate = Join-Path (Join-Path $stageRoot "PostInstall") ([string]$appsCfg.branding.logoPath)
            if (Test-Path $logoCandidate) { $script:WinPELogoPath = $logoCandidate }
        }
    } catch { }
}
if ($isRemoteMode) {
    $script:WinPEMode = "remote"
    $meta = Get-Content $metaFile -Raw | ConvertFrom-Json
    $chosenName = $meta.targetComputerName
    # Remoto/RMM: mismo contrato tolerante si deploy-meta.json trae
    # localAccount, pero sin firma solo generated/temporary sin clave.
    # Por defecto clave aleatoria mostrada una vez en la pantalla final.
    $script:LocalAccountPlan = Get-ZDLocalAccountPlan -Profile $meta -UsbMode "workshop"
    [void](Get-WinPEDeviceInfo -TargetDiskText "Particion Windows existente")
    Start-WinPEProgressGui
    Set-WinPEProgress "Preparando despliegue remoto" 8 "Modo remoto detectado. Preparando la particion de Windows..."
} else {
    Write-WinPELog "Modo USB detectado. Verificando perfil firmado y limites antes de mostrar la GUI..."
    $usbProfileState = Read-AndVerifyUsbProfile -StageRoot $stageRoot -StageDrive $stageDrive -AppsConfig $appsCfg
    Assert-PackManifest -StageRoot $stageRoot
    $usbMode = [string]$usbProfileState.Profile.mode
    $script:WinPEMode = $usbMode
    $script:WinPEEdition = [string]$usbProfileState.Profile.edition
    $script:WinPEPlanLabel = Get-PlanLabel $script:WinPEEdition
    if ($usbProfileState.Profile.companyName) { $script:WinPECompanyName = [string]$usbProfileState.Profile.companyName }
    if ($usbProfileState.Profile.accentColor) { $script:WinPEAccentColor = [string]$usbProfileState.Profile.accentColor }
    if ($script:WinPEEdition -eq "free") {
        $script:WinPECompanyName = "ZeroDeploy"
        $script:WinPEAccentColor = "#0078FF"
    }
    Write-WinPELog "Perfil USB verificado: plan $($script:WinPEPlanLabel), modo $usbMode."
    if ($script:WinPEEdition -in @("pro-tech", "pro-msp")) {
        Write-WinPELog "Plan Pro comercial: el limite lo manda el servidor/token firmado, no el contador local. La reserva se hara tras backup y preflight, antes de borrar."
    } elseif ($script:WinPEEdition -eq "pro-lab") {
        Write-WinPELog "AVISO: pro-lab es solo laboratorio marcado; no es valido como Pro comercial."
        if ($null -ne $usbProfileState.RemainingInstallations) {
            Write-WinPELog "Usos restantes incluida esta instalacion: $($usbProfileState.RemainingInstallations) de $($usbProfileState.Profile.maxInstallations) (quedaran $($usbProfileState.RemainingInstallations - 1) despues)."
        }
    } elseif ($null -ne $usbProfileState.RemainingInstallations) {
        Write-WinPELog "Usos restantes incluida esta instalacion: $($usbProfileState.RemainingInstallations) de $($usbProfileState.Profile.maxInstallations) (quedaran $($usbProfileState.RemainingInstallations - 1) despues)."
    } else {
        Write-WinPELog "Este USB no tiene limite de instalaciones."
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$usbProfileState.Profile.expiresAtUtc)) {
        $expiresLocal = [DateTime]::Parse([string]$usbProfileState.Profile.expiresAtUtc, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::AdjustToUniversal).ToLocalTime().ToString("dd/MM/yyyy")
        Write-WinPELog "Caducidad del USB: $expiresLocal."
    } else {
        Write-WinPELog "Este USB no tiene fecha de caducidad."
    }

    $stagePartPreview = Get-Partition -DriveLetter $stageDrive -ErrorAction SilentlyContinue
    $stageDiskNumPreview = if ($stagePartPreview) { $stagePartPreview.DiskNumber } else { -1 }
    # Candidatos internos plausibles. Nunca se elige "el mas grande" en
    # silencio: con varios discos el tecnico elige por numero/serie, y en
    # proveedor/usuario final la ambiguedad aborta sin borrar.
    $targetCandidates = @(Get-Disk | Where-Object {
        $_.Number -ne $stageDiskNumPreview -and
        $_.BusType -notin @('USB', 'SD', 'MMC', 'iSCSI', 'Virtual', 'File Backed Virtual', 'Unknown') -and
        $_.OperationalStatus -eq 'Online' -and
        -not $_.IsBoot -and -not $_.IsSystem -and
        -not $_.IsReadOnly -and
        $_.Size -ge 55GB
    } | Sort-Object Number)
    if ($targetCandidates.Count -eq 0) {
        throw "No se detecto ningun disco interno valido (>=55 GB, no USB) para instalar Windows. Si el NVMe va tras Intel VMD/RST, revisa el modo RAID en BIOS o anade el driver de almacenamiento a Drivers\WinPE. No se ha borrado nada."
    }
    $targetDiskPreview = $targetCandidates[0]
    if ($targetCandidates.Count -gt 1) {
        Write-Host ""
        Write-Host "Hay varios discos internos. Elige EXACTAMENTE el que se va a BORRAR:" -ForegroundColor Yellow
        foreach ($candidate in $targetCandidates) {
            $vols = @(Get-Partition -DiskNumber $candidate.Number -ErrorAction SilentlyContinue |
                Where-Object { $_.DriveLetter } | ForEach-Object {
                    $v = Get-Volume -DriveLetter $_.DriveLetter -ErrorAction SilentlyContinue
                    "$($_.DriveLetter): $($v.FileSystemLabel)"
                })
            Write-Host ("  Disco {0}: {1} ({2} GB, {3}, serie {4}) volumenes: {5}" -f `
                $candidate.Number, $candidate.FriendlyName,
                [math]::Round($candidate.Size / 1GB, 1), $candidate.BusType,
                $(if ($candidate.SerialNumber) { ([string]$candidate.SerialNumber).Trim() } else { "sin serie" }),
                $(if ($vols.Count) { $vols -join ", " } else { "sin letras" }))
        }
        if ($usbMode -ne "workshop") {
            throw "Hay $($targetCandidates.Count) discos internos y este USB es de $usbMode: por seguridad no se adivina el destino. Deja conectado solo el disco destino o usa un USB de taller. No se ha borrado nada."
        }
        $chosenDiskNumber = Read-Host "Escribe el NUMERO del disco destino que se borrara por completo"
        $targetDiskPreview = $targetCandidates | Where-Object { [string]$_.Number -eq $chosenDiskNumber.Trim() } | Select-Object -First 1
        if (-not $targetDiskPreview) {
            throw "Numero de disco no valido o no es un candidato interno. No se ha borrado nada."
        }
    }
    $script:TargetDiskNumber = [int]$targetDiskPreview.Number
    $targetSerial = if ($targetDiskPreview.SerialNumber) { ([string]$targetDiskPreview.SerialNumber).Trim() } else { "sin serie" }
    $targetDiskText = "Disco $($targetDiskPreview.Number): $($targetDiskPreview.FriendlyName) ($([math]::Round($targetDiskPreview.Size / 1GB, 1)) GB, $($targetDiskPreview.BusType), serie $targetSerial)"
    $script:WinPEDevice.targetDisk = $targetDiskText

    # ---- Backup v5: deteccion offline antes de la GUI (perfiles, tamanos,
    # destinos, BitLocker). Sin biblioteca no hay backup: se avisa en la GUI
    # y la puerta de confirmacion protege el borrado si se pide salvar.
    $backupLibraryPath = Get-ZDBackupLibraryPath -StageRoot $stageRoot
    $backupLibraryOk = [bool]$backupLibraryPath
    if ($backupLibraryOk) {
        . $backupLibraryPath
        $script:ZDBackupLogAction = { param($m) Write-WinPELog $m }
    }
    $offlineInfo = $null
    $backupUi = $null
    $detectedUserNames = @()
    if ($backupLibraryOk) {
        $backupPolicy = Get-ZDBackupPolicy -Profile $usbProfileState.Profile `
            -AppsConfig $appsCfg -Edition $script:WinPEEdition -Mode $usbMode
        Write-WinPELog "Detectando perfiles del Windows anterior y estimando tamanos..."
        $offlineInfo = Get-ZDOfflineWindowsInfo -StageDrive $stageDrive `
            -TargetDiskNumber ([int]$targetDiskPreview.Number)
        foreach ($profileInfo in @($offlineInfo.Profiles)) {
            $profileInfo.Categories = Measure-ZDProfileCategories $profileInfo.Path
            $detectedUserNames += $profileInfo.Name
        }
        foreach ($warning in @($offlineInfo.Warnings)) { Write-WinPELog "AVISO backup: $warning" }
        $stageVolume = Get-Volume -DriveLetter $stageDrive -ErrorAction SilentlyContinue
        $backupUi = [ordered]@{
            enabled = [bool]$backupPolicy.Enabled
            simplified = ($usbMode -ne "workshop" -and [bool]$backupPolicy.ShowSimplified)
            allowExternalDisk = [bool]$backupPolicy.AllowExternalDisk
            allowNetwork = [bool]$backupPolicy.AllowNetwork
            allowEncryption = [bool]$backupPolicy.AllowEncryption
            allowPrinters = [bool]$backupPolicy.AllowPrinters
            allowSettings = [bool]$backupPolicy.AllowSettings
            defaultCategories = @($backupPolicy.DefaultCategories)
            categories = @(Get-ZDBackupCategoryCatalog)
            profiles = @($offlineInfo.Profiles | ForEach-Object {
                [ordered]@{
                    name = $_.Name; accountType = $_.AccountType
                    inProfileList = [bool]$_.InProfileList
                    categories = $_.Categories
                }
            })
            printersCount = @($offlineInfo.Printers).Count
            warnings = @($offlineInfo.Warnings)
            bitLockerLocked = @($offlineInfo.BitLockerLocked)
            bitLockerProtected = @($offlineInfo.BitLockerProtected)
            usbFreeBytes = if ($stageVolume) { [long]$stageVolume.SizeRemaining } else { [long]-1 }
            externalDestinations = @(Get-ZDExternalDestinations -StageDrive $stageDrive `
                -TargetDiskNumber ([int]$targetDiskPreview.Number))
        }
    } else {
        Write-WinPELog "AVISO: no se encontro ZeroDeploy-Backup.ps1; el backup v5 no esta disponible en este paquete."
    }

    # Bucle GUI -> backup: "back" vuelve a opciones sin consumir uso ni
    # borrar nada. La reserva del uso va tras el backup (o su confirmacion
    # explicita de seguir sin el) y siempre antes de limpiar el disco.
    while ($true) {
        $promptRes = Show-UsbWinPEPrompt -DetectedUsers $detectedUserNames -AppsConfig $appsCfg `
            -ProfileState $usbProfileState -TargetDiskText $targetDiskText -StageRoot $stageRoot `
            -BackupUi $backupUi -BackupPolicy $backupPolicy
        $chosenName = $promptRes.ComputerName
        $saveUsbData = $promptRes.SaveData
        $selectedUsbUsers = @($promptRes.SelectedUsers)
        $extraUsbPaths = @($promptRes.ExtraPaths)

        if ([string]::IsNullOrWhiteSpace($chosenName) -or $chosenName -notmatch '^[A-Za-z0-9-]{1,15}$' -or $chosenName -match '^[0-9]+$') {
            throw "Nombre de equipo no valido: '$chosenName'. Usa 1-15 letras, numeros o guiones. No se ha borrado nada."
        }

        $catalogIds = @()
        $mandatoryIds = @()
        if ($appsCfg -and $appsCfg.apps) {
            $catalogIds = @($appsCfg.apps | ForEach-Object { [string]$_.id })
            $mandatoryIds = @($appsCfg.apps | Where-Object { [string]$_.category -eq "Mandatory" } | ForEach-Object { [string]$_.id })
        }
        if ($usbMode -eq "workshop") {
            $selectedAppIds = @($promptRes.SelectedAppIds | Where-Object { $catalogIds -contains $_ } | Select-Object -Unique)
        } else {
            # Proveedor/usuario: se ignora cualquier intento de cambiar apps en la GUI.
            $selectedAppIds = @($usbProfileState.Profile.fixedAppIds | ForEach-Object { [string]$_ } |
                Where-Object { $catalogIds -contains $_ } | Select-Object -Unique)
        }
        foreach ($mandatoryId in $mandatoryIds) {
            if ($selectedAppIds -notcontains $mandatoryId) { $selectedAppIds += $mandatoryId }
        }

        if ($saveUsbData -and -not $backupLibraryOk) {
            $decision = Show-BackupConfirmPrompt -AllowBack $true `
                -Title "El backup no esta disponible en este paquete. No se ha borrado nada." `
                -Details @("Falta ZeroDeploy-Backup.ps1 en WinPE/paquete: no se puede salvar ningun dato.",
                           "Vuelve a las opciones, cancela sin borrar, o confirma explicitamente borrar SIN backup.")
            if ($decision -eq "back") { continue }
            if ($decision -ne "continue") {
                throw "Despliegue cancelado por el usuario antes de borrar (backup no disponible). No se ha borrado nada."
            }
            $backupOutcome = [PSCustomObject]@{
                Action = "proceed"; Result = $null; BackupFolder = ""
                DestinationType = ""; Encrypted = $false; PrimaryUser = ""
                Categories = @(); NetworkDrive = ""
                SummaryText = "Sin backup (confirmado explicitamente; biblioteca ausente)"
            }
            break
        }
        if ($saveUsbData) {
            $backupOutcome = Invoke-ZDUsbBackupPhase -PromptRes $promptRes `
                -Policy $backupPolicy -OfflineInfo $offlineInfo `
                -StageRoot $stageRoot -StageDrive $stageDrive -ComputerName $chosenName
            if ($backupOutcome.Action -eq "back") { continue }
            if ($backupOutcome.Action -ne "proceed") {
                throw "Despliegue cancelado por el usuario antes de borrar (backup no completado). No se ha borrado nada."
            }
        }
        break
    }

    # ---- Preflight completo ANTES de reservar uso o borrar: todo lo que
    # puede fallar por paquete/equipo se comprueba aqui, con el disco
    # todavia intacto y sin consumir despliegues.
    if (-not (Test-UefiFirmware)) {
        throw "WinPE no ha arrancado en modo UEFI (Legacy/CSM). ZeroDeploy instala GPT/UEFI: activa UEFI en BIOS, desactiva CSM/Legacy y arranca el USB como UEFI. No se ha borrado nada."
    }
    $preflightFiles = @(
        "PostInstall\ZeroDeploy.UI.exe", "PostInstall\apps.json",
        "WinPE\unattend.xml", "WinPE\SetupComplete.cmd"
    )
    $missingPreflight = @($preflightFiles | Where-Object {
        -not (Test-Path (Join-Path $stageRoot $_)) })
    if ($missingPreflight.Count -gt 0) {
        throw "El paquete USB esta incompleto (faltan: $($missingPreflight -join ', ')). Vuelve a crear el USB con el Builder. No se ha borrado nada."
    }
    $script:PreflightImagePath = Join-Path $stageRoot "sources\install.wim"
    if (-not (Test-Path $script:PreflightImagePath)) {
        $script:PreflightImagePath = Join-Path $stageRoot "sources\install.esd"
    }
    $script:PreflightEdition = "Windows 11 Pro"
    if ($appsCfg -and -not [string]::IsNullOrWhiteSpace([string]$appsCfg.targetWindowsEdition)) {
        $script:PreflightEdition = ([string]$appsCfg.targetWindowsEdition).Trim()
    }
    try {
        $preflightImages = @(Get-WindowsImage -ImagePath $script:PreflightImagePath -ErrorAction Stop)
    } catch {
        throw "La imagen de Windows del USB no se puede leer ($($_.Exception.Message)). Vuelve a crear el USB o redescarga el ESD. No se ha borrado nada."
    }
    $editionImage = $preflightImages | Where-Object {
        [string]$_.ImageName -eq $script:PreflightEdition } | Select-Object -First 1
    if (-not $editionImage) {
        $available = ($preflightImages | ForEach-Object { [string]$_.ImageName }) -join ", "
        throw "La imagen no contiene la edicion '$($script:PreflightEdition)' (contiene: $available). Ajusta la edicion en el Builder y recrea el USB. No se ha borrado nada."
    }
    $script:PreflightImageIndex = [int]$editionImage.ImageIndex
    # Revalidar identidad del destino justo antes de reservar/borrar.
    $diskNow = Get-Disk -Number $targetDiskPreview.Number -ErrorAction SilentlyContinue
    if (-not $diskNow -or $diskNow.Number -eq $stageDiskNumPreview -or
        $diskNow.BusType -eq 'USB' -or $diskNow.IsBoot -or $diskNow.IsSystem -or
        $diskNow.Size -ne $targetDiskPreview.Size -or
        ([string]$diskNow.SerialNumber).Trim() -ne ([string]$targetDiskPreview.SerialNumber).Trim() -or
        [string]$diskNow.FriendlyName -ne [string]$targetDiskPreview.FriendlyName) {
        throw "El disco destino ha cambiado desde la confirmacion. No se ha borrado nada; reinicia el despliegue."
    }
    $targetDiskPreview = $diskNow
    if ((Get-FreeDriveLetters -Exclude @($stageDrive) -Count 3).Count -lt 3) {
        throw "No hay letras de unidad libres suficientes para EFI/Windows/Recovery. Desconecta unidades innecesarias. No se ha borrado nada."
    }
    # BitLocker bloqueado en el destino sin backup: confirmacion reforzada.
    if ($offlineInfo -and $offlineInfo.BitLockerLockedDisks -and
        @($offlineInfo.BitLockerLockedDisks) -contains [int]$targetDiskPreview.Number -and
        -not $saveUsbData) {
        $decision = Show-BackupConfirmPrompt -AllowBack $false `
            -Title "El disco destino tiene BitLocker BLOQUEADO. No se ha borrado nada." `
            -Details @("Sin la clave de recuperacion no se puede salvar ningun dato de ese disco y, tras borrarlo, no habra recuperacion posible.",
                       "Cancela si no tienes la clave o si ese no es el disco correcto.")
        if ($decision -ne "continue") {
            throw "Despliegue cancelado por el usuario (BitLocker bloqueado en el destino). No se ha borrado nada."
        }
    }

    # Puerta de autorizacion tras la confirmacion destructiva, el backup y
    # el preflight, y siempre antes de tocar el disco: Free/pro-lab
    # reservan contador local; Pro comercial exige reserva online, token
    # preemitido (proveedor/usuario) o gracia offline firmada (taller).
    # Si la puerta falla, no se consume uso local ni se borra nada.
    [void](Invoke-ZDDeploymentAuthorization -ProfileState $usbProfileState `
        -StageRoot $stageRoot -TargetDisk $targetDiskPreview -ComputerName $chosenName)
    if (-not $script:WinPEProgressProcess -or $script:WinPEProgressProcess.HasExited) {
        Start-WinPEProgressGui
    }
    Set-WinPEProgress "Preparando despliegue USB" 22 "Perfil $usbMode verificado. Preparando disco destino..."
}

# 3. Preparar disco/particion destino segun el modo
$targetLetter = $null
$efiLetter = $null

if ($isRemoteMode) {
    $osVol = Get-Volume | Where-Object {
        $_.DriveLetter -and
        $_.DriveLetter -ne $stageDrive -and
        $_.DriveLetter -ne 'X' -and
        (Test-Path "$($_.DriveLetter):\Windows\System32")
    } | Select-Object -First 1

    if (-not $osVol) {
        throw "No se pudo identificar la particion de Windows existente."
    }
    $targetLetter = $osVol.DriveLetter
    $osPart = Get-Partition -DriveLetter $targetLetter -ErrorAction SilentlyContinue
    $stagePartRemote = Get-Partition -DriveLetter $stageDrive -ErrorAction SilentlyContinue
    if (-not $osPart -or ($stagePartRemote -and $osPart.DiskNumber -eq $stagePartRemote.DiskNumber)) {
        throw "La particion Windows detectada esta en el mismo disco que el staging. Operacion cancelada por seguridad."
    }
    Set-WinPEProgress "Preparando disco" 18 "Formateando particion Windows existente ${targetLetter}:\..."
    $script:DiskCleanStarted = $true
    Format-Volume -DriveLetter $targetLetter -FileSystem NTFS -NewFileSystemLabel "Windows" -Confirm:$false | Out-Null
} else {
    # Modo USB: usar exactamente el disco mostrado y confirmado en la GUI.
    $targetDisk = $targetDiskPreview
    if (-not $targetDisk) {
        throw "No se detecto ningun disco interno valido para instalar Windows."
    }

    # El backup v5 ya se hizo y verifico antes de reservar el uso; si no
    # se completo, el usuario confirmo explicitamente seguir sin el.

    # Letras libres reales (nunca S/W a ciegas: si estan ocupadas por el
    # backup externo o la red, diskpart fallaria tras el clean).
    $excludeLetters = @($stageDrive)
    if ($backupOutcome -and $backupOutcome.NetworkDrive) {
        $excludeLetters += ([string]$backupOutcome.NetworkDrive).Substring(0,1)
    }
    $freeLetters = @(Get-FreeDriveLetters -Exclude $excludeLetters -Count 3)
    if ($freeLetters.Count -lt 3) {
        throw "No hay letras de unidad libres para EFI/Windows/Recovery. No se ha borrado nada."
    }
    $efiLetter = $freeLetters[0]
    $targetLetter = $freeLetters[1]
    $recoveryLetter = $freeLetters[2]
    $script:RecoveryLetter = $recoveryLetter
    # EFI 512 MB (firmware/DBX/4Kn) + MSR 16 + Windows + Recovery 1024 MB.
    $windowsSizeMb = [math]::Floor($targetDisk.Size / 1MB) - 512 - 16 - 1024
    if ($windowsSizeMb -lt 32768) {
        throw "El disco destino es demasiado pequeno para Windows 11 con recuperacion. No se ha borrado nada."
    }
    Set-WinPEProgress "Preparando disco" 24 "Limpiando disco interno $($targetDisk.Number) ($($targetDisk.FriendlyName)) y creando particiones GPT/UEFI..."
    $dpScript = @"
select disk $($targetDisk.Number)
clean
convert gpt
create partition efi size=512
format quick fs=fat32 label="SYSTEM"
assign letter=$efiLetter
create partition msr size=16
create partition primary size=$windowsSizeMb
format quick fs=ntfs label="Windows"
assign letter=$targetLetter
create partition primary size=1024
format quick fs=ntfs label="Recovery"
assign letter=$recoveryLetter
set id=de94bba4-06d1-4d40-a16a-bfd50179d6ac override
gpt attributes=0x8000000000000001
exit
"@
    $dpFile = "X:\dp_usb.txt"
    Set-Content -Path $dpFile -Value $dpScript -Encoding ASCII
    $script:DiskCleanStarted = $true
    $dpOutput = (& diskpart.exe /s $dpFile 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0 -or $dpOutput -match "(?i)error|no se pudo|failed") {
        Write-WinPELog "Salida diskpart: $dpOutput"
        throw "diskpart fallo preparando el disco destino (codigo $LASTEXITCODE). Revisa el registro."
    }
    Start-Sleep -Seconds 2
    Update-HostStorageCache -ErrorAction SilentlyContinue
    # Verificar que las letras son las particiones recien creadas en el
    # disco destino antes de aplicar la imagen a ninguna de ellas.
    $espGuid = "{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}"
    $recoveryGuid = "{de94bba4-06d1-4d40-a16a-bfd50179d6ac}"
    foreach ($check in @(
        @{ Letter = $efiLetter; Fs = "FAT32"; Gpt = $espGuid; Name = "EFI" },
        @{ Letter = $targetLetter; Fs = "NTFS"; Gpt = $null; Name = "Windows" },
        @{ Letter = $recoveryLetter; Fs = "NTFS"; Gpt = $recoveryGuid; Name = "Recovery" })) {
        $part = Get-Partition -DriveLetter $check.Letter -ErrorAction SilentlyContinue
        $vol = Get-Volume -DriveLetter $check.Letter -ErrorAction SilentlyContinue
        if (-not $part -or $part.DiskNumber -ne $targetDisk.Number -or
            -not $vol -or [string]$vol.FileSystem -ne $check.Fs -or
            ($check.Gpt -and $part.GptType -and
             $part.GptType.ToString().ToLowerInvariant() -ne $check.Gpt)) {
            throw "La particion $($check.Name) ($($check.Letter):) no se verifico en el disco destino. No se aplica la imagen."
        }
    }
    Write-WinPELog "Particiones verificadas: EFI ${efiLetter}: FAT32, Windows ${targetLetter}: NTFS, Recovery ${recoveryLetter}: NTFS."
}

# 4. Aplicar imagen Windows (install.esd / install.wim)
$wimPath = Join-Path $stageRoot "sources\install.wim"
if (-not (Test-Path $wimPath)) {
    $wimPath = Join-Path $stageRoot "sources\install.esd"
}
if (-not (Test-Path $wimPath)) {
    throw "No se encontro install.wim ni install.esd en $stageRoot\sources\"
}

if ($appsCfg -and [string]$appsCfg.deploymentMode -eq "setup") {
    Write-WinPELog "AVISO: deploymentMode=setup (ruta v5 Windows Setup + autounattend) aun no esta activo en este motor; se continua con el flujo DISM v4 sin cambios."
}
$targetEdition = "Windows 11 Pro"
if ($appsCfg -and -not [string]::IsNullOrWhiteSpace([string]$appsCfg.targetWindowsEdition)) {
    $targetEdition = ([string]$appsCfg.targetWindowsEdition).Trim()
}

if ($script:PreflightImageIndex) {
    $targetIndex = [int]$script:PreflightImageIndex
    $targetEdition = [string]$script:PreflightEdition
    Write-WinPELog "Edicion verificada en preflight: $targetEdition (Indice $targetIndex)"
} else {
    $images = @(Get-WindowsImage -ImagePath $wimPath -ErrorAction Stop)
    $proImg = $images | Where-Object { [string]$_.ImageName -eq $targetEdition } | Select-Object -First 1
    if (-not $proImg) {
        throw "La imagen no contiene la edicion exacta '$targetEdition'. No se instala otra edicion por defecto."
    }
    $targetIndex = [int]$proImg.ImageIndex
    Write-WinPELog "Edicion seleccionada: $($proImg.ImageName) (Indice $targetIndex)"
}

Set-WinPEProgress "Aplicando Windows" 42 "Aplicando imagen $wimPath (Indice $targetIndex) en ${targetLetter}:\..."
& dism.exe /Apply-Image /ImageFile:"$wimPath" /Index:$targetIndex /ApplyDir:"${targetLetter}:\"
if ($LASTEXITCODE -ne 0) { throw "DISM fallo con codigo $LASTEXITCODE" }

# 4b. Drivers: modulo OEM propio (Drivers\Get-ZeroDeployDrivers.ps1).
#     - USB: segun plan del perfil firmado. Free = basicos/WinPE minimos +
#       Windows Update online. Pro = catalogo OEM + cache USB + DISM offline.
#     - Remoto/RMM: se mantiene el comportamiento heredado de inyectar los
#       drivers exportados del propio equipo que Stage dejo en Drivers\.
#     En ambos casos un fallo de drivers avisa y NO aborta el despliegue.
$driversSrc = Join-Path $stageRoot "Drivers"
$driverScript = Join-Path $driversSrc "Get-ZeroDeployDrivers.ps1"
Set-WinPEProgress "Drivers" 68 "Preparando drivers para ${targetLetter}:\..."
if ($isRemoteMode -and (Test-Path $driversSrc)) {
    Write-WinPELog "Inyectando drivers exportados del equipo (modo remoto/RMM) desde $driversSrc..."
    & dism.exe /Image:"${targetLetter}:\" /Add-Driver /Driver:"$driversSrc" /Recurse
    if ($LASTEXITCODE -ne 0) {
        Write-WinPELog "AVISO: DISM /Add-Driver (exportados) devolvio $LASTEXITCODE. Se continua; Windows Update podra completar drivers."
    }
}
if (Test-Path $driverScript) {
    $driverPlan = if ($isRemoteMode) {
        if ($meta -and [string]$meta.edition -in @("free", "pro-tech", "pro-msp", "pro-lab")) { [string]$meta.edition } else { "pro-lab" }
    } else { $script:WinPEEdition }
    try {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $driverScript -Mode Offline `
            -Plan $driverPlan -CacheRoot $driversSrc -TargetImagePath "${targetLetter}:\" `
            -LogPath (Join-Path $stageRoot "zerodeploy-drivers.log")
    } catch {
        Write-WinPELog "AVISO: el modulo de drivers fallo ($($_.Exception.Message)). Se continua el despliegue."
    }
    # El script viaja al destino para la fase online (SetupComplete:
    # pnputil del pack cacheado + Windows Update, con reintento RunOnce).
    try {
        $targetDriverScriptDir = "${targetLetter}:\ZeroDeploy\Drivers"
        New-Item -ItemType Directory -Path $targetDriverScriptDir -Force | Out-Null
        Copy-Item -Path $driverScript -Destination $targetDriverScriptDir -Force
        $surfaceCatalog = Join-Path $driversSrc "surface-catalog.json"
        if (Test-Path $surfaceCatalog) { Copy-Item -Path $surfaceCatalog -Destination $targetDriverScriptDir -Force }
    } catch {
        Write-WinPELog "AVISO: no se pudo copiar el modulo de drivers al destino: $($_.Exception.Message)"
    }
} else {
    Write-WinPELog "AVISO: no se encontro Drivers\Get-ZeroDeployDrivers.ps1 en el paquete; drivers solo via Windows Update tras la instalacion."
}

# 5. Copiar ZeroDeploy.UI + scripts a C:\ZeroDeploy y configurar SetupComplete + unattend
$postInstallSrc = Join-Path $stageRoot "PostInstall"
$postInstallDst = "${targetLetter}:\ZeroDeploy"
if (Test-Path $postInstallSrc) {
    Set-WinPEProgress "Preparando fase 2" 78 "Copiando ZeroDeploy.UI e instaladores a $postInstallDst..."
    New-Item -ItemType Directory -Path $postInstallDst -Force | Out-Null
    & robocopy.exe $postInstallSrc $postInstallDst /E /R:2 /W:2 /NP | Out-Null
    if ($LASTEXITCODE -ge 8) {
        throw "No se pudo copiar la postinstalacion al destino (robocopy $LASTEXITCODE). Fase 1 NO completa."
    }
    foreach ($essential in @("ZeroDeploy.UI.exe", "apps.json")) {
        if (-not (Test-Path (Join-Path $postInstallDst $essential))) {
            throw "Falta $essential en el destino tras copiar. Fase 1 NO completa."
        }
    }
}

if ($isRemoteMode -and (Test-Path $metaFile)) {
    Copy-Item -Path $metaFile -Destination (Join-Path $postInstallDst "deploy-meta.json") -Force
} else {
    $appOverrides = [ordered]@{}
    if ($appsCfg -and $appsCfg.apps) {
        foreach ($app in @($appsCfg.apps)) {
            $appOverrides[[string]$app.id] = ($selectedAppIds -contains [string]$app.id)
        }
    }
    $usbMeta = [ordered]@{
        stageMode = "USB"
        usbMode = $usbMode
        edition = $script:WinPEEdition
        profileId = [string]$usbProfileState.Profile.profileId
        authorizationSource = if ($script:ZDDeploymentAuthorization) { [string]$script:ZDDeploymentAuthorization.Source } else { "" }
        deploymentIdHash = if ($script:ZDDeploymentAuthorization) { [string]$script:ZDDeploymentAuthorization.DeploymentIdHash } else { "" }
        targetComputerName = $chosenName
        selectedAppIds = @($selectedAppIds)
        appOverrides = $appOverrides
        backup = [ordered]@{
            requested = [bool]$saveUsbData
            destinationType = if ($backupOutcome) { [string]$backupOutcome.DestinationType } else { "" }
            encrypted = if ($backupOutcome) { [bool]$backupOutcome.Encrypted } else { $false }
            primarySourceUser = if ($backupOutcome) { [string]$backupOutcome.PrimaryUser } else { "" }
            categories = if ($backupOutcome) { @($backupOutcome.Categories) } else { @() }
            restoreMode = if ($backupPolicy) { [string]$backupPolicy.RestoreMode } else { "profile" }
            summary = if ($backupOutcome) { [string]$backupOutcome.SummaryText } else { "No solicitado" }
        }
        # Sin clave: el hash con sal y la confirmacion viven en
        # ProgramData\ZeroDeploy\local-account-state.json.
        localAccount = [ordered]@{
            username = if ($script:LocalAccountPlan) { [string]$script:LocalAccountPlan.Username } else { "usuario" }
            passwordMode = if ($script:LocalAccountPlan) { [string]$script:LocalAccountPlan.PasswordMode } else { "generated" }
            mustChangePassword = if ($script:LocalAccountPlan) { [bool]$script:LocalAccountPlan.MustChangePassword } else { $false }
            stateFile = "C:\ProgramData\ZeroDeploy\local-account-state.json"
        }
    } | ConvertTo-Json -Depth 8
    Set-Content -Path (Join-Path $postInstallDst "usb-deploy-state.json") -Value $usbMeta -Encoding UTF8
}

# Restauracion del backup: scripts en ProgramData (sobreviven a la limpieza
# de C:\ZeroDeploy) y copia en C:\ZeroDeploy para SetupComplete/FirstLogon.
try {
    $restoreDstDir = "${targetLetter}:\ProgramData\ZeroDeploy\BackupRestore"
    New-Item -ItemType Directory -Path $restoreDstDir -Force | Out-Null
    foreach ($restoreScript in @("ZeroDeploy-Backup.ps1", "Restore-ZeroDeployBackup.ps1")) {
        foreach ($restoreSrc in @(
            (Join-Path $stageRoot "WinPE\$restoreScript"),
            (Join-Path $stageRoot "PostInstall\$restoreScript"),
            "X:\Windows\System32\ZeroDeploy\$restoreScript")) {
            if (Test-Path $restoreSrc) {
                Copy-Item -Path $restoreSrc -Destination $restoreDstDir -Force
                Copy-Item -Path $restoreSrc -Destination $postInstallDst -Force
                break
            }
        }
    }
    $metaForRestore = Join-Path $postInstallDst "usb-deploy-state.json"
    if (Test-Path $metaForRestore) {
        Copy-Item -Path $metaForRestore -Destination $restoreDstDir -Force
    }
} catch {
    Write-WinPELog "AVISO: no se pudieron copiar los scripts de restauracion: $($_.Exception.Message). La copia en UsersBackup_Restored queda igualmente."
}

$scriptsDir = "${targetLetter}:\Windows\Setup\Scripts"
New-Item -ItemType Directory -Path $scriptsDir -Force | Out-Null
Copy-Item -Path (Join-Path $stageRoot "WinPE\SetupComplete.cmd") -Destination (Join-Path $scriptsDir "SetupComplete.cmd") -Force
# Script postinstall de cuenta local (cambio obligatorio + registro). Si
# un paquete antiguo no lo trae, SetupComplete aplica igualmente el
# cambio con las variables generadas ZeroDeploy-LocalAccount.cmd.
$localAccountScriptCopied = $false
foreach ($localAccountSrc in @(
    (Join-Path $stageRoot "WinPE\Set-ZeroDeployLocalAccount.ps1"),
    (Join-Path $stageRoot "PostInstall\Set-ZeroDeployLocalAccount.ps1"),
    "X:\Windows\System32\ZeroDeploy\Set-ZeroDeployLocalAccount.ps1")) {
    if (Test-Path $localAccountSrc) {
        Copy-Item -Path $localAccountSrc -Destination $scriptsDir -Force
        Copy-Item -Path $localAccountSrc -Destination $postInstallDst -Force
        $localAccountScriptCopied = $true
        break
    }
}
if (-not $localAccountScriptCopied) {
    Write-WinPELog "AVISO: falta Set-ZeroDeployLocalAccount.ps1 en el paquete; SetupComplete aplicara el cambio obligatorio con las variables generadas. Actualiza el paquete con el Builder."
}

$unattendSrc = Join-Path $stageRoot "unattend.xml"
if (-not (Test-Path $unattendSrc)) {
    $unattendSrc = Join-Path $stageRoot "WinPE\unattend.xml"
}
if (-not (Test-Path $unattendSrc)) {
    throw "Falta unattend.xml en el paquete: no se puede crear la cuenta local segura. Fase 1 NO completa."
}
$localPlan = $script:LocalAccountPlan
if (-not $localPlan) {
    $localPlan = Get-ZDLocalAccountPlan -Profile $null -UsbMode $usbMode
    $script:LocalAccountPlan = $localPlan
}
$pantherDir = "${targetLetter}:\Windows\Panther"
New-Item -ItemType Directory -Path $pantherDir -Force | Out-Null
$unattendDst = Join-Path $pantherDir "unattend.xml"
Copy-Item -Path $unattendSrc -Destination $unattendDst -Force

$xmlText = Get-Content $unattendDst -Raw
if (-not [string]::IsNullOrWhiteSpace($chosenName)) {
    $xmlText = $xmlText -replace "ZERODEPLOY-PC", [System.Security.SecurityElement]::Escape($chosenName)
    Write-WinPELog "Nombre de equipo inyectado en unattend.xml: $chosenName"
}
if ($xmlText -notmatch "CHANGE_ME") {
    throw "La plantilla unattend.xml no contiene el marcador CHANGE_ME de la clave local: no se entrega una clave ya escrita en la plantilla. Fase 1 NO completa."
}
$escapedUsername = [System.Security.SecurityElement]::Escape([string]$localPlan.Username)
if ([string]$localPlan.Username -ne "usuario") {
    if ($xmlText -notmatch ">usuario<") {
        throw "La plantilla unattend.xml no contiene el usuario marcador 'usuario' para sustituirlo por '$($localPlan.Username)'. Fase 1 NO completa."
    }
    $xmlText = $xmlText.Replace(">usuario<", ">$escapedUsername<")
}
# Nunca una clave local conocida: o la firmada del perfil (tecnico/
# temporal) o una aleatoria unica por despliegue mostrada solo al final.
$localPassword = Resolve-ZDLocalAccountPassword $localPlan
try {
    $xmlText = $xmlText.Replace("CHANGE_ME",
        [System.Security.SecurityElement]::Escape($localPassword))
    if ($xmlText -match "CHANGE_ME" -or
        $xmlText -notmatch ("<Name>" + [regex]::Escape($escapedUsername) + "</Name>") -or
        $xmlText -notmatch ("<Username>" + [regex]::Escape($escapedUsername) + "</Username>")) {
        throw "El unattend.xml generado no verifica usuario/clave de la cuenta local. Fase 1 NO completa."
    }
    [void][xml]$xmlText
    Set-Content -Path $unattendDst -Value $xmlText -Encoding UTF8
    $script:LocalAdminPassword = if ($localPlan.ShowPasswordOnFinal) { $localPassword } else { "" }
    [void](Write-ZDLocalAccountState -TargetLetter ([string]$targetLetter) `
        -Plan $localPlan -Password $localPassword -ComputerName $chosenName `
        -UsbMode $usbMode `
        -ProfileId $(if ($usbProfileState) { [string]$usbProfileState.Profile.profileId } else { "" }))
} finally {
    $localPassword = $null
    $xmlText = $null
    # La clave del perfil no sobrevive en memoria a esta fase.
    $localPlan.PasswordPlain = ""
    $localPlan.PasswordProtectedText = ""
}
Write-WinPELog "Cuenta local '$($localPlan.Username)' preparada en unattend (modo $($localPlan.PasswordMode), cambio obligatorio: $(if ($localPlan.MustChangePassword) { 'si' } else { 'no' })); la clave no se registra$(if ($localPlan.ShowPasswordOnFinal) { ' y se mostrara solo en la pantalla final' } else { ' ni se muestra' })."

# 6. Copia de respaldo en el disco nuevo: C:\UsersBackup_Restored siempre
#    (aunque el destino del backup fuera externo/red, que conserva su copia).
#    La restauracion al perfil nuevo ocurre en el primer inicio de sesion.
$backupCopiedToTarget = $false
if ($backupOutcome -and $backupOutcome.BackupFolder -and
    (Test-Path $backupOutcome.BackupFolder)) {
    $restoreDst = "${targetLetter}:\UsersBackup_Restored\" +
        (Split-Path -Leaf $backupOutcome.BackupFolder)
    Set-WinPEProgress "Restaurando datos" 88 "Copiando el backup a $restoreDst (restauracion al perfil en el primer inicio de sesion)..."
    New-Item -ItemType Directory -Path $restoreDst -Force | Out-Null
    & robocopy.exe $backupOutcome.BackupFolder $restoreDst /E /R:1 /W:1 /NP | Out-Null
    if ($LASTEXITCODE -ge 8) {
        Write-WinPELog "AVISO: la copia del backup a UsersBackup_Restored fallo (robocopy $LASTEXITCODE); el backup original sigue en $($backupOutcome.BackupFolder)."
    } else {
        $backupCopiedToTarget = $true
    }
} elseif (Test-Path (Join-Path $stageRoot "UserBackup")) {
    # Compatibilidad: backup heredado/remoto en el staging.
    $restoreDst = "${targetLetter}:\UsersBackup_Restored"
    Set-WinPEProgress "Restaurando datos" 88 "Copiando respaldo de datos de usuario a $restoreDst..."
    & robocopy.exe (Join-Path $stageRoot "UserBackup") $restoreDst /E /R:1 /W:1 /NP | Out-Null
    $backupCopiedToTarget = $true
}
if ($backupOutcome -and $backupOutcome.NetworkDrive) {
    try { Disconnect-ZDNetworkDestination $backupOutcome.NetworkDrive } catch { }
}

# 7. Configurar arranque UEFI
Set-WinPEProgress "Configurando arranque UEFI" 94 "Configurando arranque con bcdboot..."
if ($efiLetter) {
    & bcdboot.exe "${targetLetter}:\Windows" /s "${efiLetter}:" /f UEFI
} else {
    & bcdboot.exe "${targetLetter}:\Windows"
}
if ($LASTEXITCODE -ne 0) { throw "bcdboot fallo con codigo $LASTEXITCODE" }
if ($efiLetter) {
    $bootmgfw = "${efiLetter}:\EFI\Microsoft\Boot\bootmgfw.efi"
    $bcdInternal = "${efiLetter}:\EFI\Microsoft\Boot\BCD"
    if (-not (Test-Path $bootmgfw) -or -not (Test-Path $bcdInternal)) {
        throw "bcdboot termino pero faltan bootmgfw.efi/BCD en la ESP interna. No se da el despliegue por bueno."
    }
    $bcdEnum = (& bcdedit.exe /store $bcdInternal /enum all 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0 -or $bcdEnum -notmatch "winload\.efi") {
        throw "El BCD interno no se pudo verificar (sin entrada winload.efi)."
    }
    # Fallback UEFI en la ESP interna por si se pierde la entrada NVRAM.
    try {
        New-Item -ItemType Directory -Path "${efiLetter}:\EFI\Boot" -Force | Out-Null
        Copy-Item -Path $bootmgfw -Destination "${efiLetter}:\EFI\Boot\bootx64.efi" -Force
    } catch {
        Write-WinPELog "AVISO: no se pudo copiar el fallback EFI\Boot\bootx64.efi: $($_.Exception.Message)"
    }
    Write-WinPELog "Arranque UEFI verificado en la ESP interna (bootmgfw.efi + BCD + fallback)."
}
# WinRE en la particion Recovery (si la imagen trae Winre.wim).
$script:WinReStatus = "Sin particion Recovery (modo remoto)"
if ($script:RecoveryLetter) {
    $script:WinReStatus = "No registrado (revisar)"
    try {
        $winreSrc = "${targetLetter}:\Windows\System32\Recovery\Winre.wim"
        if (Test-Path $winreSrc) {
            $winreDir = "$($script:RecoveryLetter):\Recovery\WindowsRE"
            New-Item -ItemType Directory -Path $winreDir -Force | Out-Null
            Copy-Item -Path $winreSrc -Destination (Join-Path $winreDir "Winre.wim") -Force
            & reagentc.exe /setreimage /path $winreDir /target "${targetLetter}:\Windows" | Out-Null
            if ($LASTEXITCODE -eq 0) {
                & reagentc.exe /enable /target "${targetLetter}:\Windows" | Out-Null
                if ($LASTEXITCODE -eq 0) { $script:WinReStatus = "Registrado en particion Recovery" }
            }
        }
    } catch {
        Write-WinPELog "AVISO: no se pudo registrar WinRE: $($_.Exception.Message)"
    }
    Write-WinPELog "WinRE: $($script:WinReStatus)."
}

Set-WinPEProgress "Fase 1 completada" 100 "Imagen aplicada correctamente. Esperando confirmacion del usuario para reiniciar."
if (-not $isRemoteMode -and $usbProfileState) {
    [void](Complete-ZDDeploymentAuthorization -ProfileState $usbProfileState -Result "phase1-complete")
}
$summaryApps = if ($isRemoteMode) { "Segun perfil remoto" } elseif ($selectedAppIds.Count -gt 0) { $selectedAppIds -join ", " } else { "Ninguna" }
$summary = @(
    [ordered]@{ label = "Equipo"; value = if ($chosenName) { $chosenName } else { "ZERODEPLOY-PC" } },
    [ordered]@{ label = "Modo"; value = if ($isRemoteMode) { "Remoto / RMM (fase 2)" } else { "USB $usbMode" } },
    [ordered]@{ label = "Plan"; value = if ($isRemoteMode) { "Fase 2" } else { $script:WinPEPlanLabel } },
    [ordered]@{ label = "Windows aplicado"; value = $targetEdition },
    [ordered]@{ label = "Disco destino"; value = $targetDiskText },
    [ordered]@{ label = "Datos salvados"; value = if ($backupOutcome) { [string]$backupOutcome.SummaryText } elseif ($saveUsbData) { "Solicitado" } else { "No solicitado" } },
    [ordered]@{ label = "Autorizacion"; value = if ($isRemoteMode) { "Remota / RMM" } elseif ($script:ZDDeploymentAuthorization) { [string]$script:ZDDeploymentAuthorization.Source } else { "Local" } },
    [ordered]@{ label = "Drivers"; value = if ($isRemoteMode) { "Exportados del equipo + Windows Update" } elseif ($script:WinPEEdition -in @("pro-tech", "pro-msp", "pro-lab")) { "Catalogo OEM + cache USB (Pro) + Windows Update" } else { "Basicos + Windows Update (Free)" } },
    [ordered]@{ label = "Aplicaciones fase 2"; value = $summaryApps },
    [ordered]@{ label = "Recuperacion"; value = [string]$script:WinReStatus },
    [ordered]@{ label = "Usuario local"; value = if ($script:LocalAccountPlan) { [string]$script:LocalAccountPlan.Username } else { "usuario" } },
    [ordered]@{ label = "Clave local temporal"; value = if ($script:LocalAdminPassword) {
            $script:LocalAdminPassword + $(if ($script:LocalAccountPlan.MustChangePassword) {
                " (guardala ahora: se exigira cambiarla en el primer inicio de sesion)"
            } else { " (guardala ahora y cambiala al entregar el equipo)" })
        } elseif ($script:LocalAccountPlan -and $script:LocalAccountPlan.PasswordMode -in @("temporary", "generated-temporary")) {
            "Temporal definida en el perfil firmado (no se muestra; cambio obligatorio en el primer inicio de sesion)"
        } else {
            "Definida por el tecnico en el perfil firmado (no se muestra)"
        } },
    [ordered]@{ label = "Siguiente paso"; value = "Confirmar que la clave esta guardada, retirar el USB y pulsar Reiniciar ahora" }
)
Show-WinPEFinalScreen -Screen success -Summary $summary
} catch {
    if ($script:DiskCleanStarted -and $usbProfileState -and
        $script:ZDDeploymentAuthorization -and
        $script:ZDDeploymentAuthorization.Source -in @("online", "preissued")) {
        try {
            [void](Complete-ZDDeploymentAuthorization -ProfileState $usbProfileState -Result "phase1-failed")
        } catch { }
    } elseif (-not $script:DiskCleanStarted -and
        $script:ZDDeploymentAuthorization -and
        $script:ZDDeploymentAuthorization.Source -in @("online", "preissued")) {
        Write-WinPELog "El token de despliegue ya quedo marcado consumido (anti-replay) aunque no se borro el disco; pide una reserva/token nuevo si reintentas."
    }
    Refund-UsbInstallation
    $errorMessage = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($errorMessage)) { $errorMessage = [string]$_ }
    Write-Host "[WinPE ERROR] $errorMessage" -ForegroundColor Red
    Write-WinPELog "ERROR: $errorMessage"
    $errorSummary = @(
        [ordered]@{ label = "Codigo"; value = Get-WinPEErrorCode $errorMessage },
        [ordered]@{ label = "Paso"; value = "$($script:WinPEPhaseIndex + 1) de 6 - $($script:WinPEPhaseName)" },
        [ordered]@{ label = "Modo"; value = if ($script:WinPEMode) { [string]$script:WinPEMode } else { "WinPE" } },
        [ordered]@{ label = "Equipo"; value = if ($chosenName) { $chosenName } else { "Sin confirmar" } },
        [ordered]@{ label = "Registro"; value = "X:\ZeroDeploy\winpe-status.json" }
    )
    if ($script:LocalAccountCreated -and $script:LocalAccountPlan) {
        # La cuenta ya se creo antes del fallo: la clave mostrada una vez
        # no debe perderse al reiniciar desde la pantalla de error.
        $errorSummary += [ordered]@{ label = "Usuario local"; value = [string]$script:LocalAccountPlan.Username }
        $errorSummary += [ordered]@{ label = "Clave local temporal"; value = if ($script:LocalAdminPassword) {
            $script:LocalAdminPassword + " (guardala ahora antes de reiniciar)"
        } else { "Definida en el perfil firmado (no se muestra)" } }
    }
    Show-WinPEFinalScreen -Screen error -ErrorMessage $errorMessage -Summary $errorSummary
}
