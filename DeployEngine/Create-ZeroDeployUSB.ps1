<#
.SYNOPSIS
    Crea un USB ZeroDeploy GPT/UEFI reforzado:
    - Particion EFI System FAT32 con fallback \EFI\Boot\bootx64.efi,
      \EFI\Microsoft\Boot\bootmgfw.efi, BCD verificado, boot.sdi y sources\boot.wim.
    - Particion NTFS de datos con _DeployStage, perfil USB firmado y contador de uso.
    IMPORTANTE: Ejecutar en PowerShell como Administrador. Borra el pendrive elegido.
.EXAMPLE
    .\Create-ZeroDeployUSB.ps1
#>
[CmdletBinding()]
param(
    [string]$PackPath = "",
    # Vacio = autodetectar Media WinPE (registro/entorno/rutas conocidas).
    [string]$AdkMediaRoot = "",
    [int]$UsbDiskNumber = -1,
    [string]$ExpectedDiskSerial = "",
    [long]$ExpectedDiskSizeBytes = 0,
    [switch]$Force
)

$ErrorActionPreference = "Stop"

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "Crear el USB requiere PowerShell como administrador."
}

if ([string]::IsNullOrWhiteSpace($PackPath)) {
    $root = Split-Path -Parent $PSScriptRoot
    $PackPath = Join-Path $root "ZeroDeployPack"
}

$requiredPackFiles = @(
    "boot\boot.wim",
    "boot\boot.sdi",
    "sources\install.esd",
    "usb-profile.json",
    "PostInstall\apps.json",
    "PostInstall\ZeroDeploy.UI.exe",
    "WinPE\unattend.xml",
    "WinPE\SetupComplete.cmd"
)
$missingPackFiles = @($requiredPackFiles | Where-Object { -not (Test-Path (Join-Path $PackPath $_)) })
if ($missingPackFiles.Count -gt 0) {
    throw "Faltan archivos en el paquete '$PackPath': $($missingPackFiles -join ', '). Abre el Builder y pulsa Crear USB listo para desplegar para preparar todo."
}

try {
    $usbProfile = Get-Content (Join-Path $PackPath "usb-profile.json") -Raw | ConvertFrom-Json
} catch {
    throw "usb-profile.json no se puede leer. Vuelve a guardar la configuracion en el Builder."
}
if ($usbProfile.mode -notin @("workshop", "supplier", "enduser")) {
    throw "El perfil USB no tiene un modo valido (workshop/supplier/enduser)."
}
$usbEdition = ([string]$usbProfile.edition).Trim().ToLowerInvariant()
$isCommercialPro = ($usbEdition -in @("pro-tech", "pro-msp"))
if ($isCommercialPro) {
    # Antes de tocar el pendrive: entitlement USB presente y ligado a
    # este perfil (profileHash = SHA256 de los bytes exactos de
    # usb-profile.json del pack), pendrive (reservation.usbIdHash),
    # modo y plan, y no caducado. La firma ES256 la verifica WinPE.
    $entitlementPath = Join-Path $PackPath "entitlement.jwt"
    if (-not (Test-Path $entitlementPath)) {
        throw "Este paquete es $usbEdition comercial pero no lleva entitlement.jwt. Crea el USB desde el Builder con conexion a la API de licencias; no se ha borrado el pendrive."
    }
    $packProfileHash = (Get-FileHash -Path (Join-Path $PackPath "usb-profile.json") -Algorithm SHA256).Hash.ToLowerInvariant()
    $claims = $null
    try {
        $jwtParts = (Get-Content $entitlementPath -Raw).Trim().Split('.')
        if ($jwtParts.Count -eq 3) {
            $padded = $jwtParts[1].TrimEnd('=').Replace('-', '+').Replace('_', '/')
            switch ($padded.Length % 4) { 2 { $padded += "==" } 3 { $padded += "=" } }
            $claims = [System.Text.Encoding]::UTF8.GetString(
                [Convert]::FromBase64String($padded)) | ConvertFrom-Json
        }
    } catch { $claims = $null }
    $nowUnix = [long]([DateTime]::UtcNow - [DateTime]::new(1970,1,1,0,0,0,[DateTimeKind]::Utc)).TotalSeconds
    $reservationUsbIdHash = ""
    if ($usbProfile.reservation -and $usbProfile.reservation.usbIdHash) {
        $reservationUsbIdHash = ([string]$usbProfile.reservation.usbIdHash).ToLowerInvariant()
    }
    if ($null -eq $claims -or [string]$claims.scope -ne "usb" -or
        [string]$claims.plan -ne $usbEdition -or -not $claims.deviceBinding -or
        ([string]$claims.deviceBinding.profileHash).ToLowerInvariant() -ne $packProfileHash -or
        -not $reservationUsbIdHash -or
        ([string]$claims.deviceBinding.usbIdHash).ToLowerInvariant() -ne $reservationUsbIdHash -or
        [string]$claims.deviceBinding.mode -ne [string]$usbProfile.mode -or
        -not $claims.exp -or [long]$claims.exp -le $nowUnix) {
        throw "El entitlement.jwt del paquete no corresponde a este perfil/pendrive/modo/plan o esta caducado. Vuelve a crear el USB desde el Builder con conexion; no se ha borrado el pendrive."
    }
    if ($usbProfile.mode -in @("supplier", "enduser")) {
        $tokensPath = Join-Path $PackPath "offline-deployment-tokens.json"
        $tokensOk = $false
        if (Test-Path $tokensPath) {
            try {
                $tokensDoc = Get-Content $tokensPath -Raw | ConvertFrom-Json
                $tokensOk = (([string]$tokensDoc.profileHash).ToLowerInvariant() -eq $packProfileHash -and
                    ([string]$tokensDoc.usbIdHash).ToLowerInvariant() -eq $reservationUsbIdHash -and
                    [string]$tokensDoc.mode -eq [string]$usbProfile.mode -and
                    @($tokensDoc.tokens).Count -ge 1)
            } catch { $tokensOk = $false }
        }
        if (-not $tokensOk) {
            throw "Este USB $usbEdition $($usbProfile.mode) no lleva tokens offline preemitidos para este perfil/pendrive. Vuelve a crearlo desde el Builder con conexion; no se ha borrado el pendrive."
        }
    }
}
if ($usbEdition -eq "pro-lab") {
    Write-Warning "Perfil pro-lab: solo desplegara en una build WinPE de laboratorio marcada; no es valido como Pro comercial."
}

function Resolve-ZeroDeployAdkMediaRoot {
    param([string]$RequestedRoot)
    $candidates = @()
    if ($RequestedRoot) { $candidates += $RequestedRoot }
    if ($env:WinPERoot) { $candidates += (Join-Path $env:WinPERoot "amd64\Media") }
    if ($env:DandIRoot) {
        $candidates += (Join-Path (Split-Path -Parent $env:DandIRoot) "Windows Preinstallation Environment\amd64\Media")
    }
    foreach ($regPath in @(
        "HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows Kits\Installed Roots")) {
        try {
            $kitsRoot = (Get-ItemProperty -Path $regPath -Name KitsRoot10 -ErrorAction Stop).KitsRoot10
            if ($kitsRoot) {
                $candidates += (Join-Path $kitsRoot "Assessment and Deployment Kit\Windows Preinstallation Environment\amd64\Media")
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
                        $candidates += (Join-Path $loc "Windows Preinstallation Environment\amd64\Media")
                    } else {
                        $candidates += (Join-Path $loc "Assessment and Deployment Kit\Windows Preinstallation Environment\amd64\Media")
                    }
                }
            }
        } catch { }
    }
    foreach ($pf in @(${env:ProgramFiles(x86)}, $env:ProgramFiles, "C:\Program Files (x86)", "C:\Program Files")) {
        if ($pf) { $candidates += (Join-Path $pf "Windows Kits\10\Assessment and Deployment Kit\Windows Preinstallation Environment\amd64\Media") }
    }
    foreach ($candidate in ($candidates | Select-Object -Unique)) {
        # bootmgfw.efi/BCD plantilla son opcionales en ADK 26100: basta
        # bootx64.efi + boot.sdi; el BCD se crea si falta.
        if ((Test-Path (Join-Path $candidate "EFI\Boot\bootx64.efi")) -and
            (Test-Path (Join-Path $candidate "Boot\boot.sdi"))) {
            return $candidate
        }
    }
    throw "No se encontro la carpeta Media completa del complemento WinPE (EFI\Boot\bootx64.efi y Boot\boot.sdi). Raices evaluadas: $($candidates -join '; '). Instala o repara el complemento desde el Builder; no hace falta desinstalar ni usar la ruta por defecto."
}
$adkMediaRoot = Resolve-ZeroDeployAdkMediaRoot -RequestedRoot $AdkMediaRoot
Write-Host "Media WinPE detectada en: $adkMediaRoot"
$adkBootx64 = Join-Path $adkMediaRoot "EFI\Boot\bootx64.efi"
$adkBootmgfw = Join-Path $adkMediaRoot "EFI\Microsoft\Boot\bootmgfw.efi"
$adkBcd = Join-Path $adkMediaRoot "EFI\Microsoft\Boot\BCD"

# 1. Listar discos USB disponibles
$usbDisks = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' -and $_.OperationalStatus -eq 'Online' })
if ($usbDisks.Count -eq 0) {
    throw "No se detecto ningun pendrive o disco USB conectado."
}

if ($UsbDiskNumber -lt 0) {
    Write-Host ""
    Write-Host "=== Discos USB detectados ===" -ForegroundColor Cyan
    $usbDisks | Select-Object Number, FriendlyName, @{N="SizeGB";E={[math]::Round($_.Size/1GB, 1)}} | Format-Table -AutoSize
    $UsbDiskNumber = [int](Read-Host "Introduce el numero de disco USB que quieres FORMATEAR")
}

$targetUsb = $usbDisks | Where-Object { $_.Number -eq $UsbDiskNumber } | Select-Object -First 1
if (-not $targetUsb) {
    throw "El disco $UsbDiskNumber no es un disco USB valido."
}
if ($targetUsb.Size -lt 7.5GB) {
    throw "El pendrive es demasiado pequeno ($([math]::Round($targetUsb.Size/1GB,1)) GB). Usa uno de 16 GB o mas."
}
if ($targetUsb.IsBoot -or $targetUsb.IsSystem) {
    throw "El disco seleccionado es el disco de arranque/sistema. Operacion cancelada por seguridad."
}
if ($targetUsb.IsReadOnly -or $targetUsb.IsOffline) {
    throw "El disco seleccionado esta en solo lectura o fuera de linea. Operacion cancelada."
}
if ($ExpectedDiskSerial -and ([string]$targetUsb.SerialNumber).Trim() -ne $ExpectedDiskSerial.Trim()) {
    throw "La serie del pendrive no coincide con la confirmada. Operacion cancelada sin borrar."
}
if ($ExpectedDiskSizeBytes -gt 0 -and [math]::Abs([long]$targetUsb.Size - $ExpectedDiskSizeBytes) -gt 2GB) {
    throw "El tamano del pendrive no coincide con el confirmado. Operacion cancelada sin borrar."
}
# El pack no puede vivir en el disco que se va a limpiar.
$packDriveLetter = ([System.IO.Path]::GetPathRoot([System.IO.Path]::GetFullPath($PackPath))).Substring(0,1)
$packPartition = Get-Partition -DriveLetter $packDriveLetter -ErrorAction SilentlyContinue
if ($packPartition -and $packPartition.DiskNumber -eq $UsbDiskNumber) {
    throw "La carpeta del pack esta en el mismo pendrive que se va a borrar. Muevela al disco del PC."
}
# Preflight de tamanos ANTES de limpiar: boot.wim en la ESP FAT32 de
# 1500 MB (y bajo el limite FAT32 de 4 GB) y pack en la particion de datos.
$bootWimPath = Join-Path $PackPath "boot\boot.wim"
$bootWimMb = (Get-Item $bootWimPath).Length / 1MB
if ($bootWimMb -gt 1400) {
    throw "boot.wim ocupa $([math]::Round($bootWimMb)) MB y no cabe con margen en la particion de arranque de 1500 MB. Reduce drivers WinPE."
}
$packBytes = (Get-ChildItem -Path $PackPath -Recurse -File -ErrorAction SilentlyContinue |
    Measure-Object Length -Sum).Sum
$dataCapacity = [long]$targetUsb.Size - 1500MB - 64MB
if ($packBytes -and $packBytes -gt $dataCapacity) {
    throw "El pack ocupa $([math]::Round($packBytes/1GB,1)) GB y no cabe en la particion de datos del pendrive ($([math]::Round($dataCapacity/1GB,1)) GB). Usa un pendrive mayor o quita instaladores/drivers en cache."
}
if (-not (Test-Path $adkBcd)) {
    Write-Host "Sin BCD plantilla en la Media del ADK: se creara un BCD nuevo al preparar el USB."
}

if (-not $Force) {
    $confirm = Read-Host "ATENCION: Se borraran TODOS los datos del USB $($targetUsb.Number) ($($targetUsb.FriendlyName)). Escribe SI para continuar"
    if ($confirm -ne "SI") {
        Write-Host "Operacion cancelada."
        exit 0
    }
}

# 2. Buscar dos letras libres
$used = (Get-PSDrive -PSProvider FileSystem).Name | ForEach-Object { $_.ToUpper() }
$free = @()
foreach ($code in 68..89) {
    $letter = [char]$code
    if ($used -notcontains "$letter") { $free += "$letter" }
    if ($free.Count -eq 2) { break }
}
if ($free.Count -lt 2) { throw "Se necesitan 2 letras de unidad libres." }
$bootLetter = $free[0]
$dataLetter = $free[1]

Write-Host "[1/6] Particionando USB $($targetUsb.Number) en GPT (EFI FAT32 ${bootLetter}: + NTFS ${dataLetter}:)..."
# GPT + particion EFI System real: algunos firmwares HP/UEFI son mas estrictos
# con MBR o con FAT32 sin tipo ESP, y pueden no listar el USB o fallar al BCD.
$dp = @"
select disk $($targetUsb.Number)
clean
convert gpt
create partition efi size=1500
format quick fs=fat32 label="ZD-BOOT"
assign letter=$bootLetter
create partition primary
format quick fs=ntfs label="ZERODEPLOY"
assign letter=$dataLetter
exit
"@
$dpFile = Join-Path $env:TEMP "zd_usb_dp.txt"
Set-Content -Path $dpFile -Value $dp -Encoding ASCII
# Revalidacion final de identidad justo antes de clean (TOCTOU).
$diskFinal = Get-Disk -Number $UsbDiskNumber -ErrorAction Stop
if ($diskFinal.BusType -ne "USB" -or $diskFinal.IsBoot -or $diskFinal.IsSystem -or
    $diskFinal.IsReadOnly -or [long]$diskFinal.Size -ne [long]$targetUsb.Size -or
    ([string]$diskFinal.SerialNumber).Trim() -ne ([string]$targetUsb.SerialNumber).Trim()) {
    throw "El pendrive ha cambiado desde la confirmacion. Operacion cancelada sin borrar."
}
$dpOutput = (& diskpart.exe /s $dpFile 2>&1 | Out-String)
if ($LASTEXITCODE -ne 0 -or $dpOutput -match "(?i)error|no se pudo|failed") {
    Write-Host $dpOutput
    throw "diskpart fallo creando las particiones del USB (codigo $LASTEXITCODE)."
}
Start-Sleep -Seconds 2
Update-HostStorageCache -ErrorAction SilentlyContinue

$createdDisk = Get-Disk -Number $targetUsb.Number
if ($createdDisk.PartitionStyle -ne "GPT") {
    throw "El USB no ha quedado en GPT (PartitionStyle=$($createdDisk.PartitionStyle)). No lo uses para desplegar."
}
$bootPartition = Get-Partition -DiskNumber $targetUsb.Number -DriveLetter $bootLetter -ErrorAction SilentlyContinue
$dataPartition = Get-Partition -DiskNumber $targetUsb.Number -DriveLetter $dataLetter -ErrorAction SilentlyContinue
if (-not $bootPartition -or -not $dataPartition) {
    throw "No se pudieron verificar las particiones creadas en el USB."
}
$espGuid = "{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}"
if (-not $bootPartition.GptType -or $bootPartition.GptType.ToString().ToLowerInvariant() -ne $espGuid) {
    throw "La particion de arranque no anuncia tipo EFI System ($($bootPartition.GptType)); algunos HP no la listarian en UEFI. USB no dado por bueno."
}

Write-Host "[2/6] Copiando arranque UEFI, BCD y WinPE a ${bootLetter}:\..."
& robocopy.exe $adkMediaRoot "${bootLetter}:\" /E /R:1 /W:1 /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "Error copiando archivos ADK de arranque (robocopy $LASTEXITCODE)." }

New-Item -ItemType Directory -Path "${bootLetter}:\EFI\Boot" -Force | Out-Null
New-Item -ItemType Directory -Path "${bootLetter}:\EFI\Microsoft\Boot" -Force | Out-Null
New-Item -ItemType Directory -Path "${bootLetter}:\boot" -Force | Out-Null
New-Item -ItemType Directory -Path "${bootLetter}:\sources" -Force | Out-Null

# Fallback UEFI estandar para firmware que no crea entrada NVRAM del USB.
Copy-Item -Path $adkBootx64 -Destination "${bootLetter}:\EFI\Boot\bootx64.efi" -Force
if (Test-Path $adkBootmgfw) {
    Copy-Item -Path $adkBootmgfw -Destination "${bootLetter}:\EFI\Microsoft\Boot\bootmgfw.efi" -Force
} else {
    Copy-Item -Path $adkBootx64 -Destination "${bootLetter}:\EFI\Microsoft\Boot\bootmgfw.efi" -Force
}
Copy-Item -Path (Join-Path $PackPath "boot\boot.wim") -Destination "${bootLetter}:\sources\boot.wim" -Force
Copy-Item -Path (Join-Path $PackPath "boot\boot.sdi") -Destination "${bootLetter}:\boot\boot.sdi" -Force
Copy-Item -Path (Join-Path $PackPath "usb-profile.json") -Destination "${bootLetter}:\usb-profile.json" -Force

Write-Host "[3/6] Reconstruyendo y verificando BCD UEFI del USB..."
$bcdPath = "${bootLetter}:\EFI\Microsoft\Boot\BCD"
if (-not (Test-Path $bcdPath)) {
    if (Test-Path $adkBcd) {
        Copy-Item -Path $adkBcd -Destination $bcdPath -Force
    } else {
        & bcdedit.exe /createstore $bcdPath | Out-Null
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $bcdPath)) {
            throw "No se pudo crear el BCD del USB con bcdedit."
        }
        & bcdedit.exe /store $bcdPath /create "{bootmgr}" /d "Windows Boot Manager" | Out-Null
        & bcdedit.exe /store $bcdPath /create "{ramdiskoptions}" /d "Ramdisk options" | Out-Null
        $defaultEntry = (& bcdedit.exe /store $bcdPath /create /d "ZeroDeploy WinPE" /application osloader | Out-String)
        if ($defaultEntry -match "\{[0-9a-fA-F-]{36}\}") {
            & bcdedit.exe /store $bcdPath /default $Matches[0] | Out-Null
            & bcdedit.exe /store $bcdPath /displayorder $Matches[0] | Out-Null
        }
    }
}

# Apuntar el BCD exactamente a la particion ESP creada. Esto evita BCD heredados
# con referencias a otro disco/particion, causa tipica de 0xc000000f.
& bcdedit.exe /store $bcdPath /set "{bootmgr}" device "partition=${bootLetter}:" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "bcdedit fallo configurando {bootmgr} device." }
& bcdedit.exe /store $bcdPath /set "{bootmgr}" path "\EFI\Microsoft\Boot\bootmgfw.efi" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "bcdedit fallo configurando {bootmgr} path." }
& bcdedit.exe /store $bcdPath /set "{ramdiskoptions}" ramdisksdidevice "partition=${bootLetter}:" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "bcdedit fallo configurando ramdisksdidevice." }
& bcdedit.exe /store $bcdPath /set "{ramdiskoptions}" ramdisksdipath "\boot\boot.sdi" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "bcdedit fallo configurando ramdisksdipath." }
& bcdedit.exe /store $bcdPath /set "{default}" device "ramdisk=[${bootLetter}:]\sources\boot.wim,{ramdiskoptions}" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "bcdedit fallo configurando {default} device." }
& bcdedit.exe /store $bcdPath /set "{default}" osdevice "ramdisk=[${bootLetter}:]\sources\boot.wim,{ramdiskoptions}" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "bcdedit fallo configurando {default} osdevice." }
& bcdedit.exe /store $bcdPath /set "{default}" path "\windows\system32\boot\winload.efi" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "bcdedit fallo configurando {default} path." }
& bcdedit.exe /store $bcdPath /set "{default}" systemroot "\windows" | Out-Null
& bcdedit.exe /store $bcdPath /set "{default}" detecthal Yes | Out-Null
& bcdedit.exe /store $bcdPath /set "{default}" winpe Yes | Out-Null
& bcdedit.exe /store $bcdPath /timeout 0 | Out-Null

$bcdText = (& bcdedit.exe /store $bcdPath /enum all | Out-String)
if ($LASTEXITCODE -ne 0 -or $bcdText -notmatch "boot\.wim" -or $bcdText -notmatch "boot\.sdi" -or $bcdText -notmatch "winload\.efi") {
    throw "El BCD del USB no se pudo verificar (debe apuntar a sources\boot.wim, boot\boot.sdi y winload.efi)."
}

Write-Host "[4/6] Copiando ZeroDeployPack (_DeployStage) a la particion NTFS ${dataLetter}:\..."
$dstStage = "${dataLetter}:\_DeployStage"
New-Item -ItemType Directory -Path $dstStage -Force | Out-Null
& robocopy.exe $PackPath $dstStage /MIR /R:2 /W:2 /NP /XF "usb-usage.json" | Out-Null
if ($LASTEXITCODE -ge 8) { throw "Error copiando _DeployStage al USB (codigo $LASTEXITCODE)" }

Write-Host "[5/6] Inicializando contador de uso ligado a este pendrive..."
$dataVolume = Get-Volume -DriveLetter $dataLetter -ErrorAction SilentlyContinue
$profilePathOnUsb = Join-Path $dstStage "usb-profile.json"
$profileHash = (Get-FileHash -Path $profilePathOnUsb -Algorithm SHA256).Hash.ToLowerInvariant()
$usage = [ordered]@{
    version = 2
    profileId = [string]$usbProfile.profileId
    profileSha256 = $profileHash
    volumeUniqueId = if ($dataVolume) { [string]$dataVolume.UniqueId } else { "" }
    diskSerial = if ($targetUsb.SerialNumber) { ([string]$targetUsb.SerialNumber).Trim() } else { "" }
    usedInstallations = 0
    lastSeenUtc = $null
    history = @()
    consumedTokenJtis = @()
    pendingDeployment = $null
    offlineGraceWindow = $null
    lastDeployment = $null
    lastCompletion = $null
    pendingCompletion = $null
}
Set-Content -Path (Join-Path $dstStage "usb-usage.json") -Value ($usage | ConvertTo-Json -Depth 6) -Encoding UTF8

Write-Host "[6/6] Verificacion final GPT/UEFI/perfil..."
$finalDisk = Get-Disk -Number $targetUsb.Number
$bootVolume = Get-Volume -DriveLetter $bootLetter -ErrorAction SilentlyContinue
$dataVolume = Get-Volume -DriveLetter $dataLetter -ErrorAction SilentlyContinue
$checks = [ordered]@{
    "Disco GPT" = ($finalDisk.PartitionStyle -eq "GPT")
    "Particion arranque FAT32" = ($bootVolume -and $bootVolume.FileSystem -eq "FAT32")
    "Particion datos NTFS" = ($dataVolume -and $dataVolume.FileSystem -eq "NTFS")
    "Fallback EFI\Boot\bootx64.efi" = (Test-Path "${bootLetter}:\EFI\Boot\bootx64.efi")
    "EFI\Microsoft\Boot\bootmgfw.efi" = (Test-Path "${bootLetter}:\EFI\Microsoft\Boot\bootmgfw.efi")
    "BCD verificado" = (Test-Path $bcdPath)
    "boot\boot.sdi" = (Test-Path "${bootLetter}:\boot\boot.sdi")
    "sources\boot.wim" = (Test-Path "${bootLetter}:\sources\boot.wim")
    "Perfil USB firmado" = (Test-Path $profilePathOnUsb)
    "Contador de uso inicializado" = (Test-Path (Join-Path $dstStage "usb-usage.json"))
    "Entitlement USB Pro (si aplica)" = (-not $isCommercialPro -or (Test-Path (Join-Path $dstStage "entitlement.jwt")))
    "Tokens offline (supplier/enduser)" = (-not $isCommercialPro -or $usbProfile.mode -eq "workshop" -or (Test-Path (Join-Path $dstStage "offline-deployment-tokens.json")))
    "Modulo licencias en pack" = (Test-Path (Join-Path $dstStage "WinPE\ZeroDeploy-Licensing.ps1"))
    "Imagen Windows" = (Test-Path (Join-Path $dstStage "sources\install.esd"))
}
foreach ($check in $checks.GetEnumerator()) {
    Write-Host ("  [{0}] {1}" -f $(if ($check.Value) { "OK" } else { "FALLO" }), $check.Key)
}
if (@($checks.Values | Where-Object { -not $_ }).Count -gt 0) {
    throw "La verificacion final del USB ha fallado. No lo uses para desplegar; vuelve a crearlo."
}

# Retirar la letra de la ESP: menos riesgo de borrado accidental desde
# Explorer. La particion de datos conserva su letra.
try {
    Remove-PartitionAccessPath -DiskNumber $targetUsb.Number `
        -PartitionNumber $bootPartition.PartitionNumber -AccessPath "${bootLetter}:\" -ErrorAction Stop
} catch { Write-Warning "No se pudo retirar la letra de la particion de arranque: $($_.Exception.Message)" }
Write-Host "USB ZeroDeploy creado correctamente en el disco $($targetUsb.Number) (modo $($usbProfile.mode))." -ForegroundColor Green
Write-Host "Arranque: en HP pulsa Esc y luego F9, elige la entrada UEFI del USB. No uses Legacy/CSM."
Write-Host "Al terminar WinPE no se reiniciara solo: retira el USB y pulsa Reiniciar ahora en la pantalla final."
