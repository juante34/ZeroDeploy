<#
.SYNOPSIS
    Prepara un equipo Windows encendido (desde Datto RMM o local) para reiniciar
    en WinPE offline y desplegar una imagen limpia sin servidor PXE.

    NOTA v5: este script es de la via remota/RMM (fase 2) y queda FUERA del
    kit USB. El kit USB no lo incluye ni lo necesita: arranca WinPE desde el
    pendrive y se gobierna por el perfil USB firmado. No borrar: lo usa la
    via RMM, que en WinPE se detecta por deploy-meta.json (modo "remote").
.EXAMPLE
    .\Stage-ZeroDeploy.ps1 -SourcePackagePath "C:\Temp\ZeroDeployPack" -DryRun
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$SourcePackagePath,

    [string]$ComputerName = "",

    [switch]$PromptComputerName,

    [switch]$SaveUserData,

    [string[]]$BackupUsers = @(),

    [string[]]$ExtraBackupPaths = @(),

    [ValidateSet("Default", "MandatoryOnly")]
    [string]$AppsProfile = "Default",

    [string[]]$ExtraApps = @(),

    [hashtable]$AppOverrides = @{},

    [int]$RequiredSpaceGB = 0,

    [switch]$RebootNow,

    [switch]$DryRun
)

$ErrorActionPreference = "Stop"

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Write-Host "[$ts] [$Level] $Message"
}

function Get-NextFreeDriveLetter {
    # Obtiene letras ocupadas tanto por discos locales como por unidades de red mapeadas
    $usedLetters = @()
    $usedLetters += (Get-PSDrive -PSProvider FileSystem).Name | ForEach-Object { $_.ToUpper() }
    $usedLetters += (Get-CimInstance Win32_LogicalDisk).DeviceID | ForEach-Object { $_.Replace(":", "").ToUpper() }
    $usedLetters = $usedLetters | Select-Object -Unique

    # Busca desde la D hasta la Y evitando A, B, C y letras ya en uso (ej. Z:\ de red)
    foreach ($code in 68..89) {
        $letter = [char]$code
        if ($usedLetters -notcontains "$letter") {
            return "$letter"
        }
    }
    throw "No hay ninguna letra de unidad libre disponible."
}

function Find-StagingLocation {
    param([int]$MinFreeGB)

    $minBytes = [int64]$MinFreeGB * 1GB

    # 0. Si existe una particion DEPLOY_STAGE de un intento previo, reutilizarla limpia
    $existingStageVol = Get-Volume -FileSystemLabel "DEPLOY_STAGE" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($existingStageVol -and $existingStageVol.DriveLetter) {
        return [PSCustomObject]@{
            Mode        = "ShrinkC"
            DriveLetter = $existingStageVol.DriveLetter
            RootPath    = "$($existingStageVol.DriveLetter):\_DeployStage"
            NeedsShrink = $false
        }
    }

    # 1. Prioridad: otra particion fija local (ej. D:\, E:\) con espacio suficiente
    $otherFixed = Get-Volume | Where-Object {
        $_.DriveType -eq 'Fixed' -and
        $_.DriveLetter -and
        $_.DriveLetter -ne 'C' -and
        $_.FileSystemType -eq 'NTFS' -and
        $_.SizeRemaining -ge $minBytes
    } | Sort-Object SizeRemaining -Descending | Select-Object -First 1

    if ($otherFixed) {
        return [PSCustomObject]@{
            Mode        = "ExistingPartition"
            DriveLetter = $otherFixed.DriveLetter
            RootPath    = "$($otherFixed.DriveLetter):\_DeployStage"
            NeedsShrink = $false
        }
    }

    # 2. Prioridad: disco USB / extraible conectado con espacio suficiente
    $usbDrive = Get-Volume | Where-Object {
        ($_.DriveType -eq 'Removable' -or $_.DriveType -eq 'Fixed') -and
        $_.DriveLetter -and
        $_.DriveLetter -ne 'C' -and
        $_.SizeRemaining -ge $minBytes
    } | Where-Object {
        $part = Get-Partition -DriveLetter $_.DriveLetter -ErrorAction SilentlyContinue
        $disk = if ($part) { Get-Disk -Number $part.DiskNumber -ErrorAction SilentlyContinue } else { $null }
        $disk -and $disk.BusType -eq 'USB'
    } | Select-Object -First 1

    if ($usbDrive) {
        return [PSCustomObject]@{
            Mode        = "ExternalUSB"
            DriveLetter = $usbDrive.DriveLetter
            RootPath    = "$($usbDrive.DriveLetter):\_DeployStage"
            NeedsShrink = $false
        }
    }

    # 3. Prioridad: encoger C:\ dejando al menos 5 GB de margen extra
    $cVol = Get-Volume -DriveLetter C
    $neededOnC = $minBytes + (5GB)
    if ($cVol.SizeRemaining -ge $neededOnC) {
        $freeLetter = Get-NextFreeDriveLetter
        return [PSCustomObject]@{
            Mode        = "ShrinkC"
            DriveLetter = $freeLetter
            RootPath    = "${freeLetter}:\_DeployStage"
            NeedsShrink = $true
        }
    }

    throw "Espacio insuficiente (<$MinFreeGB GB libres en C:\, sin otra particion con espacio y sin USB conectado)."
}

# --- INICIO ---
Write-Log "Iniciando preparacion de ZeroDeploy (DryRun=$DryRun, AppsProfile=$AppsProfile, SaveUserData=$SaveUserData)"

if ([string]::IsNullOrWhiteSpace($ComputerName) -and -not [string]::IsNullOrWhiteSpace($env:COMPUTER_NAME)) {
    $ComputerName = $env:COMPUTER_NAME.Trim()
}

if ([string]::IsNullOrWhiteSpace($ComputerName) -and $PromptComputerName) {
    try {
        Add-Type -AssemblyName Microsoft.VisualBasic
        $inputName = [Microsoft.VisualBasic.Interaction]::InputBox(
            "Introduce el nombre que tendra este equipo tras la instalacion de Windows:",
            "ZeroDeploy - Nombre del Equipo",
            $env:COMPUTERNAME
        )
        if (-not [string]::IsNullOrWhiteSpace($inputName)) {
            $ComputerName = $inputName.Trim()
        }
    } catch { }
}

if ([string]::IsNullOrWhiteSpace($ComputerName)) {
    $ComputerName = $env:COMPUTERNAME
}
Write-Log "Nombre de equipo asignado para unattend.xml: $ComputerName"

if (-not (Test-Path $SourcePackagePath)) {
    throw "No se encuentra la carpeta del paquete origen: $SourcePackagePath"
}

if ($RequiredSpaceGB -le 0) {
    $packBytes = (Get-ChildItem -Path $SourcePackagePath -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
    $backupBytes = 0
    if ($SaveUserData) {
        $excluded = @("Public", "Default", "Default User", "All Users")
        $targetProfs = Get-ChildItem "C:\Users" -Directory -ErrorAction SilentlyContinue | Where-Object {
            $excluded -notcontains $_.Name -and
            ($BackupUsers.Count -eq 0 -or $BackupUsers -contains $_.Name)
        }
        foreach ($p in $targetProfs) {
            foreach ($f in @("Desktop", "Documents", "Downloads", "Pictures", "Favorites")) {
                $fp = [System.IO.Path]::Combine($p.FullName, $f)
                if (Test-Path $fp) {
                    $backupBytes += (Get-ChildItem -Path $fp -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
                }
            }
        }
        foreach ($ep in $ExtraBackupPaths) {
            if (-not [string]::IsNullOrWhiteSpace($ep) -and (Test-Path $ep.Trim())) {
                $backupBytes += (Get-ChildItem -Path $ep.Trim() -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
            }
        }
    }
    $packGB = [math]::Ceiling($packBytes / 1GB)
    $backupGB = [math]::Ceiling($backupBytes / 1GB)
    $RequiredSpaceGB = [math]::Max(8, $packGB + $backupGB + 3)
    Write-Log "Espacio necesario calculado: $RequiredSpaceGB GB (Paquete: $packGB GB + Backup usuario: $backupGB GB + 3 GB margen)"
}

# Limpiar cualquier _DeployStage antiguo en otras unidades para evitar que WinPE coja uno viejo
if (-not $DryRun) {
    foreach ($v in (Get-Volume | Where-Object { $_.DriveLetter -and $_.DriveLetter -ne 'C' })) {
        $oldStage = "$($v.DriveLetter):\_DeployStage"
        if (Test-Path $oldStage) {
            Write-Log "Limpiando staging anterior en $oldStage..."
            Remove-Item -Path $oldStage -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

$stage = Find-StagingLocation -MinFreeGB $RequiredSpaceGB
Write-Log "Ubicacion elegida -> Modo: $($stage.Mode) | Ruta: $($stage.RootPath)"

if ($stage.NeedsShrink) {
    $cPart = Get-Partition -DriveLetter C
    $supported = Get-PartitionSupportedSize -DiskNumber $cPart.DiskNumber -PartitionNumber $cPart.PartitionNumber
    $shrinkBytes = [int64]$RequiredSpaceGB * 1GB
    # Alinear a 1 MB hacia arriba para evitar errores StorageWMI 4097 por limites de cluster
    $newSize = [int64]([math]::Ceiling(($cPart.Size - $shrinkBytes) / 1MB) * 1MB)

    if ($newSize -lt ($supported.SizeMin + 256MB) -and -not $DryRun) {
        Write-Log "C:\ bloqueado por archivos fijos (minimo: $([math]::Round($supported.SizeMin / 1GB, 2)) GB). Limpiando hiberfil.sys, copias VSS y consolidando espacio libre..." "WARN"
        & powercfg.exe /h off | Out-Null
        & vssadmin.exe delete shadows /for=C: /all /quiet | Out-Null
        Optimize-Volume -DriveLetter C -Defrag -ErrorAction SilentlyContinue | Out-Null
        & defrag.exe C: /X | Out-Null
        Start-Sleep -Seconds 2
        $cPart = Get-Partition -DriveLetter C
        $supported = Get-PartitionSupportedSize -DiskNumber $cPart.DiskNumber -PartitionNumber $cPart.PartitionNumber
        $newSize = [int64]([math]::Ceiling(($cPart.Size - $shrinkBytes) / 1MB) * 1MB)
    }

    if ($newSize -lt $supported.SizeMin) {
        throw "No es posible encoger C:\ en $RequiredSpaceGB GB por fragmentacion o archivos fijos (minimo soportado: $([math]::Round($supported.SizeMin / 1GB, 2)) GB, maximo liberable: $([math]::Round(($cPart.Size - $supported.SizeMin) / 1GB, 2)) GB). Conecta un USB o libera espacio."
    }

    if ($DryRun) {
        Write-Log "[DRY-RUN] Encogeria C:\ en $RequiredSpaceGB GB y crearia particion DEPLOY_STAGE en $($stage.DriveLetter):\"
    } else {
        Write-Log "Encogiendo C:\ en $RequiredSpaceGB GB (de $([math]::Round($cPart.Size / 1GB, 2)) GB a $([math]::Round($newSize / 1GB, 2)) GB) y creando particion temporal DEPLOY_STAGE ($($stage.DriveLetter):\)..."
        try {
            Resize-Partition -DriveLetter C -Size $newSize -ErrorAction Stop
        } catch {
            Write-Log "Primer intento de Resize-Partition rechazo el tamano ($($_.Exception.Message)). Desfragmentando espacio libre y limpiando VSS para reintentar..." "WARN"
            & vssadmin.exe delete shadows /for=C: /all /quiet | Out-Null
            Optimize-Volume -DriveLetter C -Defrag -ErrorAction SilentlyContinue | Out-Null
            Start-Sleep -Seconds 2
            $cPart = Get-Partition -DriveLetter C
            $supported = Get-PartitionSupportedSize -DiskNumber $cPart.DiskNumber -PartitionNumber $cPart.PartitionNumber
            $maxShrinkBytes = $cPart.Size - $supported.SizeMin - 256MB
            if ($maxShrinkBytes -lt ([int64]($RequiredSpaceGB - 1) * 1GB)) {
                throw "No es posible encoger C:\ lo suficiente tras desfragmentar (necesario: $RequiredSpaceGB GB, liberable real: $([math]::Round([math]::Max(0, $maxShrinkBytes) / 1GB, 2)) GB)."
            }
            $retrySize = [int64]([math]::Ceiling([math]::Max($newSize, $supported.SizeMin + 256MB) / 1MB) * 1MB)
            Resize-Partition -DriveLetter C -Size $retrySize -ErrorAction Stop
        }
        $newPart = New-Partition -DiskNumber $cPart.DiskNumber -UseMaximumSize -DriveLetter $stage.DriveLetter -ErrorAction Stop
        Format-Volume -Partition $newPart -FileSystem NTFS -NewFileSystemLabel "DEPLOY_STAGE" -Confirm:$false -ErrorAction Stop | Out-Null
    }
}

# Suspender BitLocker en C:\ antes de entrar a WinPE
$bl = Get-BitLockerVolume -MountPoint "C:" -ErrorAction SilentlyContinue
if ($bl -and $bl.ProtectionStatus -eq 'On') {
    if ($DryRun) {
        Write-Log "[DRY-RUN] Suspenderia BitLocker en C:\ (manage-bde -protectors -disable C:)"
    } else {
        Write-Log "Suspendiendo proteccion BitLocker en C:\..."
        & manage-bde.exe -protectors -disable C: | Out-Null
    }
}

# Crear estructura de staging y copiar paquete
if ($DryRun) {
    Write-Log "[DRY-RUN] Crearia $($stage.RootPath) y copiaria el paquete desde $SourcePackagePath"
} else {
    New-Item -ItemType Directory -Path $stage.RootPath -Force | Out-Null
    Write-Log "Copiando imagen WinPE, install.wim e instaladores a $($stage.RootPath)..."
    & robocopy.exe $SourcePackagePath $stage.RootPath /MIR /R:2 /W:2 /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Error en robocopy (codigo $LASTEXITCODE)" }

    # Guardar configuracion elegida para WinPE y Fase 2
    $deployMeta = @{
        stageMode            = $stage.Mode
        appsProfile          = $AppsProfile
        extraApps            = $ExtraApps
        appOverrides         = $AppOverrides
        saveUserData         = [bool]$SaveUserData
        targetComputerName   = $ComputerName
        originalComputerName = $env:COMPUTERNAME
        timestamp            = (Get-Date).ToString("o")
    } | ConvertTo-Json
    Set-Content -Path ([System.IO.Path]::Combine($stage.RootPath, "deploy-meta.json")) -Value $deployMeta -Encoding UTF8
}

# Exportar drivers reales del equipo vivo (red, Wi-Fi, NVMe) para inyectarlos en el Windows nuevo
$driversDst = [System.IO.Path]::Combine($stage.RootPath, "Drivers")
if ($DryRun) {
    Write-Log "[DRY-RUN] Exportaria los drivers actuales del equipo a $driversDst (Export-WindowsDriver -Online)"
} else {
    Write-Log "Exportando drivers actuales del equipo a $driversDst..."
    New-Item -ItemType Directory -Path $driversDst -Force | Out-Null
    Export-WindowsDriver -Online -Destination $driversDst | Out-Null

    # Excluir drivers virtuales de VPN / Antivirus para no arrastrar adaptadores viejos
    $excludeDriverPatterns = "SonicWall|DNE|Deterministic|TAP-Windows|Wintun|WatchGuard|Panda"
    Get-ChildItem -Path $driversDst -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        $dir = $_
        $hasVirtual = Get-ChildItem -Path $dir.FullName -Filter "*.inf" -File -ErrorAction SilentlyContinue |
            Where-Object { (Get-Content $_.FullName -Raw -ErrorAction SilentlyContinue) -match $excludeDriverPatterns }
        if ($hasVirtual -or $dir.Name -match $excludeDriverPatterns) {
            Remove-Item -Path $dir.FullName -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

# Backup de datos de usuario antes de salir de Windows
if ($SaveUserData) {
    $backupRoot = [System.IO.Path]::Combine($stage.RootPath, "UserBackup")
    $excluded = @("Public", "Default", "Default User", "All Users")
    $profiles = Get-ChildItem "C:\Users" -Directory | Where-Object {
        $excluded -notcontains $_.Name -and
        ($BackupUsers.Count -eq 0 -or $BackupUsers -contains $_.Name)
    }
    $folders = @("Desktop", "Documents", "Downloads", "Pictures", "Favorites")

    foreach ($prof in $profiles) {
        foreach ($f in $folders) {
            $src = [System.IO.Path]::Combine($prof.FullName, $f)
            if (Test-Path $src) {
                $dst = [System.IO.Path]::Combine($backupRoot, $prof.Name, $f)
                if ($DryRun) {
                    Write-Log "[DRY-RUN] Respaldaria $src -> $dst"
                } else {
                    New-Item -ItemType Directory -Path $dst -Force | Out-Null
                    & robocopy.exe $src $dst /E /R:1 /W:1 /XJ /NP | Out-Null
                }
            }
        }

        # Respaldar marcadores de Chrome, Edge y Brave
        $browserBookmarks = @(
            @{ Name = "Chrome"; Path = [System.IO.Path]::Combine($prof.FullName, "AppData\Local\Google\Chrome\User Data\Default\Bookmarks") },
            @{ Name = "Edge";   Path = [System.IO.Path]::Combine($prof.FullName, "AppData\Local\Microsoft\Edge\User Data\Default\Bookmarks") },
            @{ Name = "Brave";  Path = [System.IO.Path]::Combine($prof.FullName, "AppData\Local\BraveSoftware\Brave-Browser\User Data\Default\Bookmarks") }
        )
        foreach ($bm in $browserBookmarks) {
            if (Test-Path $bm.Path) {
                $bmDstDir = [System.IO.Path]::Combine($backupRoot, $prof.Name, "Bookmarks_$($bm.Name)")
                if ($DryRun) {
                    Write-Log "[DRY-RUN] Respaldaria marcadores $($bm.Name): $($bm.Path)"
                } else {
                    New-Item -ItemType Directory -Path $bmDstDir -Force | Out-Null
                    Copy-Item -Path $bm.Path -Destination (Join-Path $bmDstDir "Bookmarks") -Force
                }
            }
        }

        # Respaldar marcadores de Firefox (places.sqlite)
        $ffProfilesDir = [System.IO.Path]::Combine($prof.FullName, "AppData\Roaming\Mozilla\Firefox\Profiles")
        if (Test-Path $ffProfilesDir) {
            Get-ChildItem -Path $ffProfilesDir -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                $places = Join-Path $_.FullName "places.sqlite"
                if (Test-Path $places) {
                    $ffDstDir = [System.IO.Path]::Combine($backupRoot, $prof.Name, "Bookmarks_Firefox", $_.Name)
                    if ($DryRun) {
                        Write-Log "[DRY-RUN] Respaldaria marcadores Firefox: $places"
                    } else {
                        New-Item -ItemType Directory -Path $ffDstDir -Force | Out-Null
                        Copy-Item -Path $places -Destination (Join-Path $ffDstDir "places.sqlite") -Force
                    }
                }
            }
        }
    }

    # Respaldar carpetas extra indicadas por el tecnico (ej. C:\Correo, C:\Datos)
    foreach ($ep in $ExtraBackupPaths) {
        if ([string]::IsNullOrWhiteSpace($ep)) { continue }
        $epTrim = $ep.Trim()
        if (Test-Path $epTrim) {
            $leaf = Split-Path -Leaf $epTrim
            $epDst = [System.IO.Path]::Combine($backupRoot, "_ExtraFolders", $leaf)
            if ($DryRun) {
                Write-Log "[DRY-RUN] Respaldaria carpeta extra $epTrim -> $epDst"
            } else {
                New-Item -ItemType Directory -Path $epDst -Force | Out-Null
                & robocopy.exe $epTrim $epDst /E /R:1 /W:1 /XJ /NP | Out-Null
            }
        } else {
            Write-Log "Aviso: Carpeta extra no encontrada: $epTrim" "WARN"
        }
    }
}

# Configurar bcdedit /bootsequence para el proximo arranque en WinPE (RAM)
$bootWim = "$($stage.DriveLetter):\_DeployStage\boot\boot.wim"
$bootSdi = "$($stage.DriveLetter):\_DeployStage\boot\boot.sdi"

if ($DryRun) {
    Write-Log "[DRY-RUN] Configuraria bcdedit ramdisk apuntando a $bootSdi y $bootWim con /bootsequence"
} else {
    if (-not (Test-Path $bootWim) -or -not (Test-Path $bootSdi)) {
        throw "Faltan boot.wim o boot.sdi en $($stage.RootPath)\boot\"
    }

    Write-Log "Registrando entrada temporal de WinPE en BCD..."
    $ramdiskOut = & bcdedit.exe /create /d "ZeroDeploy Ramdisk" /device
    if ($ramdiskOut -match '(\{[0-9a-fA-F-]+\})') { $ramGuid = $matches[1] } else { throw "No se pudo crear ramdisk BCD" }

    & bcdedit.exe /set $ramGuid ramdisksdidevice "partition=$($stage.DriveLetter):" | Out-Null
    & bcdedit.exe /set $ramGuid ramdisksdipath "\_DeployStage\boot\boot.sdi" | Out-Null

    $osOut = & bcdedit.exe /create /d "ZeroDeploy WinPE" /application osloader
    if ($osOut -match '(\{[0-9a-fA-F-]+\})') { $winpeGuid = $matches[1] } else { throw "No se pudo crear entrada WinPE BCD" }

    & bcdedit.exe /set $winpeGuid device "ramdisk=[$($stage.DriveLetter):]\_DeployStage\boot\boot.wim,$ramGuid" | Out-Null
    & bcdedit.exe /set $winpeGuid osdevice "ramdisk=[$($stage.DriveLetter):]\_DeployStage\boot\boot.wim,$ramGuid" | Out-Null
    & bcdedit.exe /set $winpeGuid path "\Windows\System32\Boot\winload.efi" | Out-Null
    & bcdedit.exe /set $winpeGuid systemroot "\Windows" | Out-Null
    & bcdedit.exe /set $winpeGuid detecthal yes | Out-Null
    & bcdedit.exe /set $winpeGuid winpe yes | Out-Null

    # Solo para el PROXIMO reinicio
    & bcdedit.exe /bootsequence $winpeGuid | Out-Null
    Write-Log "BCD configurado correctamente para arrancar WinPE en el proximo reinicio (GUID: $winpeGuid)."
}

if ($RebootNow -and -not $DryRun) {
    Write-Log "Reiniciando equipo en 20 segundos (tiempo para que Datto RMM reporte el trabajo como completado)..."
    & shutdown.exe /r /t 20 /f /c "ZeroDeploy: Reiniciando para iniciar despliegue de Windows"
} else {
    Write-Log "Preparacion completada. Listo para reiniciar cuando se indique."
}
