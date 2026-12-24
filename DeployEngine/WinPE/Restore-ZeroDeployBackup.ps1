<#
.SYNOPSIS
    Restauracion postinstalacion del backup v5 de ZeroDeploy.
    Se ejecuta en el primer inicio de sesion (Run-FirstLogon.cmd) y, si el
    perfil ya existe, tambien desde SetupComplete como SYSTEM.

.DESCRIPTION
    - Localiza la copia en C:\UsersBackup_Restored (respaldo que WinPE deja
      siempre en el disco nuevo) y restaura al perfil nuevo: carpetas de
      usuario, favoritos, marcadores Chrome/Edge/Firefox, firmas Outlook,
      fondo/tema e impresoras (si el driver ya existe; si no, informe).
    - No sobrescribe archivos distintos: conserva ambos con sufijo
      " (restaurado ZeroDeploy)". Marcadores/firmas existentes se apartan a
      *.zd-bak-<fecha> antes de sustituirlos.
    - Si el backup esta cifrado pide la contrasena en consola (nunca se
      guarda). Si se cancela o falla, deja la copia en UsersBackup_Restored,
      escribe informe y se reprograma en HKCU\Run para el siguiente inicio.
    - La copia en C:\UsersBackup_Restored NO se borra: queda como respaldo.
    - Codigo de salida: 0 restaurado o nada que hacer, 3 pendiente
      (contrasena), 1 error con informe.
#>
[CmdletBinding()]
param(
    [string]$BackupRoot = "C:\UsersBackup_Restored",
    [string]$TargetUser = "",
    [string]$PrimarySourceUser = "",
    [switch]$NonInteractive
)

$ErrorActionPreference = "Continue"
$script:RestoreLog = New-Object System.Collections.Generic.List[string]
$script:ProgramDataDir = Join-Path $env:ProgramData "ZeroDeploy\BackupRestore"
$script:DoneMarker = Join-Path $script:ProgramDataDir "restore-done.json"

function Write-RestoreLog {
    param([string]$Msg)
    $line = "[Restore $(Get-Date -Format 'HH:mm:ss')] $Msg"
    Write-Host $line
    $script:RestoreLog.Add($line)
}

# Biblioteca compartida (manifiesto/descifrado): junto a este script o en
# C:\ZeroDeploy. Sin ella no se puede restaurar un backup cifrado.
$library = $null
foreach ($candidate in @(
    (Join-Path $PSScriptRoot "ZeroDeploy-Backup.ps1"),
    "C:\ProgramData\ZeroDeploy\BackupRestore\ZeroDeploy-Backup.ps1",
    "C:\ZeroDeploy\ZeroDeploy-Backup.ps1")) {
    if ($candidate -and (Test-Path -LiteralPath $candidate)) { $library = $candidate; break }
}
if (-not $library) {
    Write-Host "ZeroDeploy: falta ZeroDeploy-Backup.ps1; no se puede restaurar. La copia sigue en $BackupRoot."
    exit 1
}
. $library
$script:ZDBackupLogAction = { param($m) Write-RestoreLog $m }

function Register-RestoreRetry {
    # Reintento en el siguiente inicio de sesion del usuario actual.
    try {
        $self = Join-Path $script:ProgramDataDir "Restore-ZeroDeployBackup.ps1"
        if (-not (Test-Path -LiteralPath $self)) { $self = $PSCommandPath }
        $cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$self`""
        Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" `
            -Name "ZeroDeployBackupRestore" -Value $cmd -ErrorAction Stop
        Write-RestoreLog "Restauracion pendiente: se reintentara en el siguiente inicio de sesion."
    } catch {
        Write-RestoreLog "AVISO: no se pudo programar el reintento: $($_.Exception.Message)"
    }
}

function Unregister-RestoreRetry {
    try {
        Remove-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" `
            -Name "ZeroDeployBackupRestore" -ErrorAction SilentlyContinue
    } catch { }
}

function Get-TargetProfilePath {
    param([string]$UserName)
    if (-not $UserName -or $UserName -eq $env:USERNAME) {
        if ($env:USERPROFILE -and $env:USERNAME -ne "SYSTEM") { return $env:USERPROFILE }
        $UserName = if ($UserName) { $UserName } else { "usuario" }
    }
    $candidate = Join-Path "C:\Users" $UserName
    if (Test-Path -LiteralPath $candidate) { return $candidate }
    # ProfileList del Windows nuevo como fuente fiable.
    try {
        $pl = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList"
        foreach ($key in @(Get-ChildItem $pl -ErrorAction Stop)) {
            $path = (Get-ItemProperty $key.PSPath -ErrorAction SilentlyContinue).ProfileImagePath
            if ($path -and [System.IO.Path]::GetFileName($path.TrimEnd('\')) -eq $UserName) {
                return [Environment]::ExpandEnvironmentVariables($path)
            }
        }
    } catch { }
    return $null
}

function Get-UserShellFolder {
    param([string]$ProfilePath, [string]$Category)
    # Respeta redirecciones conocidas si el destino es el usuario actual.
    if ($ProfilePath -eq $env:USERPROFILE) {
        $known = switch ($Category) {
            "Desktop"   { [Environment]::GetFolderPath("Desktop") }
            "Documents" { [Environment]::GetFolderPath("MyDocuments") }
            "Pictures"  { [Environment]::GetFolderPath("MyPictures") }
            "Videos"    { [Environment]::GetFolderPath("MyVideos") }
            "Favorites" { [Environment]::GetFolderPath("Favorites") }
            default     { "" }
        }
        if ($known) { return $known }
    }
    return (Join-Path $ProfilePath $Category)
}

function Resolve-RestoreDestination {
    # Ruta destino dentro del perfil segun usuario/categoria del manifiesto.
    param([string]$ProfilePath, [string]$Category, [string]$RelativeInCategory)
    switch ($Category) {
        { $_ -in @("Desktop", "Documents", "Downloads", "Pictures", "Videos", "Favorites") } {
            return (Join-Path (Get-UserShellFolder $ProfilePath $Category) $RelativeInCategory)
        }
        "OutlookSignatures" {
            return (Join-Path $ProfilePath "AppData\Roaming\Microsoft\Signatures\$RelativeInCategory")
        }
        "Bookmarks" {
            # Chrome\Default\Bookmarks | Edge\Profile 1\Bookmarks |
            # Firefox\profiles.ini | Firefox\Profiles\<perfil>\places.sqlite
            if ($RelativeInCategory -like "Chrome\*") {
                return (Join-Path $ProfilePath ("AppData\Local\Google\Chrome\User Data\" +
                    $RelativeInCategory.Substring(7)))
            }
            if ($RelativeInCategory -like "Edge\*") {
                return (Join-Path $ProfilePath ("AppData\Local\Microsoft\Edge\User Data\" +
                    $RelativeInCategory.Substring(5)))
            }
            if ($RelativeInCategory -like "Firefox\*") {
                return (Join-Path $ProfilePath ("AppData\Roaming\Mozilla\Firefox\" +
                    $RelativeInCategory.Substring(8)))
            }
            return $null
        }
        default { return $null }  # Printers/Settings/Extra: tratamiento aparte
    }
}

function Set-RestoredAcl {
    param([string]$Path, [string]$UserName)
    # Si restauramos como SYSTEM/admin a otro perfil, el usuario debe ser
    # propietario con control total; si es su propia sesion ya lo es.
    if (-not $UserName -or $UserName -eq $env:USERNAME) { return }
    try {
        & icacls.exe $Path /setowner $UserName /C /Q 2>$null | Out-Null
        & icacls.exe $Path /grant "${UserName}:(OI)(CI)F" /C /Q 2>$null | Out-Null
    } catch { }
}

function Restore-Printers {
    param($PrinterData, [string]$ProfilePath)
    $report = New-Object System.Collections.Generic.List[string]
    if (-not $PrinterData -or -not $PrinterData.printers) { return $report }
    foreach ($printer in @($PrinterData.printers)) {
        $name = [string]$printer.name
        $driver = [string]$printer.driver
        $port = [string]$printer.port
        try {
            if (Get-Printer -Name $name -ErrorAction SilentlyContinue) {
                $report.Add("Impresora ya presente: $name")
                continue
            }
            $driverReady = $driver -and (Get-PrinterDriver -Name $driver -ErrorAction SilentlyContinue)
            if (-not $driverReady) {
                $report.Add("Impresora NO reinstalada (driver '$driver' no presente; instalalo y anade '$name' en puerto '$port').")
                continue
            }
            if (-not (Get-PrinterPort -Name $port -ErrorAction SilentlyContinue)) {
                if ($port -match '^\d{1,3}(\.\d{1,3}){3}$' -or $port -match '^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$') {
                    Add-PrinterPort -Name $port -PrinterHostAddress $port -ErrorAction Stop
                } else {
                    $report.Add("Impresora NO reinstalada (puerto '$port' no creable automaticamente: USB/WSD; conecta '$name' manualmente).")
                    continue
                }
            }
            Add-Printer -Name $name -DriverName $driver -PortName $port -ErrorAction Stop
            $report.Add("Impresora reinstalada: $name ($driver en $port)")
        } catch {
            $report.Add("Impresora NO reinstalada ($name): $($_.Exception.Message)")
        }
    }
    return $report
}

function Restore-Settings {
    param($Settings, [string]$ProfilePath, [string]$WallpaperPath)
    $report = New-Object System.Collections.Generic.List[string]
    if ($ProfilePath -ne $env:USERPROFILE) {
        $report.Add("Ajustes de fondo/tema solo se aplican en la sesion del propio usuario; quedan en la copia de respaldo.")
        return $report
    }
    try {
        if ($WallpaperPath -and (Test-Path -LiteralPath $WallpaperPath)) {
            $destDir = Join-Path (Get-UserShellFolder $ProfilePath "Pictures") "ZeroDeploy"
            New-Item -ItemType Directory -Path $destDir -Force | Out-Null
            $dest = Join-Path $destDir ([System.IO.Path]::GetFileName($WallpaperPath))
            Copy-Item -LiteralPath $WallpaperPath -Destination $dest -Force
            Set-ItemProperty -Path "HKCU:\Control Panel\Desktop" -Name "WallPaper" -Value $dest
            & rundll32.exe user32.dll, UpdatePerUserSystemParameters 2>$null | Out-Null
            $report.Add("Fondo de pantalla restaurado.")
        }
        $personalize = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"
        if ($null -ne $Settings.appsUseLightTheme -and [string]$Settings.appsUseLightTheme -ne "") {
            $value = 1
            if ([string]$Settings.appsUseLightTheme -match '0x0+$|^0$') { $value = 0 }
            Set-ItemProperty -Path $personalize -Name "AppsUseLightTheme" -Value $value
            $report.Add("Tema de aplicaciones restaurado.")
        }
        if ($null -ne $Settings.systemUsesLightTheme -and [string]$Settings.systemUsesLightTheme -ne "") {
            $value = 1
            if ([string]$Settings.systemUsesLightTheme -match '0x0+$|^0$') { $value = 0 }
            Set-ItemProperty -Path $personalize -Name "SystemUsesLightTheme" -Value $value
            $report.Add("Tema del sistema restaurado.")
        }
    } catch {
        $report.Add("Ajustes no aplicados del todo: $($_.Exception.Message)")
    }
    return $report
}

# ------------------------------------------------------------------- flujo
New-Item -ItemType Directory -Path $script:ProgramDataDir -Force -ErrorAction SilentlyContinue | Out-Null
if (Test-Path -LiteralPath $script:DoneMarker) {
    Write-RestoreLog "Restauracion ya completada anteriormente; nada que hacer."
    Unregister-RestoreRetry
    exit 0
}

$backupFolder = Find-ZDLatestBackupFolder $BackupRoot
if (-not $backupFolder) {
    Write-RestoreLog "Sin backup v5 en $BackupRoot; nada que restaurar."
    exit 0
}
Write-RestoreLog "Backup encontrado: $backupFolder"

# Meta del despliegue: usuario principal de origen si WinPE lo dejo anotado.
if (-not $PrimarySourceUser) {
    foreach ($metaPath in @("C:\ZeroDeploy\usb-deploy-state.json",
                            (Join-Path $script:ProgramDataDir "usb-deploy-state.json"))) {
        if (Test-Path -LiteralPath $metaPath) {
            try {
                $meta = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
                if ($meta.backup -and $meta.backup.primarySourceUser) {
                    $PrimarySourceUser = [string]$meta.backup.primarySourceUser
                }
                if ($meta.backup -and [string]$meta.backup.restoreMode -eq "folder-only") {
                    Write-RestoreLog "Politica folder-only: los datos quedan en $BackupRoot sin copiar al perfil."
                    exit 0
                }
            } catch { }
        }
    }
}

$isEncrypted = Test-Path -LiteralPath (Join-Path $backupFolder "backup-header.json")
$password = $null
if ($isEncrypted) {
    if ($NonInteractive -or $env:USERNAME -eq "SYSTEM") {
        Write-RestoreLog "Backup cifrado: se pedira la contrasena en el primer inicio de sesion del usuario."
        exit 3
    }
    Write-Host ""
    Write-Host "ZeroDeploy: hay datos salvados del equipo anterior, cifrados con contrasena." -ForegroundColor Cyan
    Write-Host "Escribe la contrasena del backup para restaurarlos a tu perfil (vacio = ahora no)."
    $password = Read-Host "Contrasena del backup" -AsSecureString
    if (-not $password -or $password.Length -eq 0) {
        Write-RestoreLog "Restauracion pospuesta por el usuario; la copia sigue en $BackupRoot."
        Register-RestoreRetry
        exit 3
    }
}

try {
    $loaded = Read-ZDBackupManifest -BackupFolder $backupFolder -Password $password
} catch {
    Write-RestoreLog "ERROR: $($_.Exception.Message)"
    if ($isEncrypted) { Register-RestoreRetry }
    exit $(if ($isEncrypted) { 3 } else { 1 })
} finally {
    $password = $null
}
$manifest = $loaded.Manifest

$sourceUsers = @($manifest.profiles | ForEach-Object { [string]$_.name })
if (-not $PrimarySourceUser -and $sourceUsers.Count -gt 0) {
    $PrimarySourceUser = $sourceUsers[0]
}
$targetProfile = Get-TargetProfilePath $TargetUser
if (-not $targetProfile) {
    Write-RestoreLog "Perfil destino no existe todavia; se reintentara al iniciar sesion."
    if ($env:USERNAME -ne "SYSTEM") { Register-RestoreRetry }
    exit 3
}
$targetUserName = [System.IO.Path]::GetFileName($targetProfile.TrimEnd('\'))
Write-RestoreLog "Restaurando perfil '$PrimarySourceUser' -> '$targetUserName' ($targetProfile)"

$restored = 0; $keptBoth = 0; $skippedSame = 0
$failures = New-Object System.Collections.Generic.List[string]
$reportLines = New-Object System.Collections.Generic.List[string]
$tempStage = Join-Path ([System.IO.Path]::GetTempPath()) ("zd-restore-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $tempStage -Force | Out-Null

try {
    foreach ($file in @($manifest.files)) {
        $relative = [string]$file.relativePath
        # Manifiesto no confiable: nada de rutas absolutas ni ".." que
        # escriban fuera del perfil destino o lean fuera del backup.
        if ($relative -match '(^|\\)\.\.(\\|$)' -or $relative -match '^[A-Za-z]:' -or
            $relative.StartsWith("\") -or [string]$file.storedPath -match '(^|\\)\.\.(\\|$)' -or
            [string]$file.storedPath -match '^[A-Za-z]:') {
            $failures.Add("Ruta no segura en el manifiesto, saltada: $relative")
            continue
        }
        $parts = $relative -split '\\', 3
        if ($parts.Count -lt 3) { continue }
        $sourceUser = $parts[0]; $category = $parts[1]; $inCategory = $parts[2]

        # Perfil destino: principal -> usuario nuevo; otros -> perfil con el
        # mismo nombre si ya existe; si no, quedan en UsersBackup_Restored.
        $destProfile = $null; $destUser = $null
        if ($sourceUser -eq $PrimarySourceUser) {
            $destProfile = $targetProfile; $destUser = $targetUserName
        } elseif ($category -notin @("Printers", "Extra")) {
            $match = Get-TargetProfilePath $sourceUser
            if ($match -and $match -ne $targetProfile) {
                $destProfile = $match; $destUser = $sourceUser
            } else {
                continue
            }
        }

        # Materializar el archivo (descifrar a temporal si hace falta).
        $storedPath = Join-Path $backupFolder ([string]$file.storedPath)
        $plainPath = $storedPath
        if ($loaded.Encrypted) {
            $plainPath = Join-Path $tempStage ([Guid]::NewGuid().ToString("N") + ".bin")
            try {
                $actualHash = Unprotect-ZDFile -Source $storedPath -Destination $plainPath -Keys $loaded.Keys
                if ($actualHash -ne [string]$file.sha256) {
                    $failures.Add("Hash no coincide tras descifrar: $relative")
                    continue
                }
            } catch {
                $failures.Add("No se pudo descifrar $relative : $($_.Exception.Message)")
                continue
            }
        }

        if ($category -eq "Printers") {
            try {
                $printerData = Get-Content -LiteralPath $plainPath -Raw | ConvertFrom-Json
                foreach ($line in (Restore-Printers $printerData $targetProfile)) {
                    $reportLines.Add($line); Write-RestoreLog $line
                }
            } catch { $failures.Add("Impresoras: $($_.Exception.Message)") }
            continue
        }
        if ($category -eq "Settings") {
            if ($inCategory -eq "settings.json") {
                try {
                    $settings = Get-Content -LiteralPath $plainPath -Raw | ConvertFrom-Json
                    $wallpaperTemp = ""
                    $wallpaperEntry = @($manifest.files | Where-Object {
                        [string]$_.relativePath -like "$sourceUser\Settings\wallpaper.*"
                    }) | Select-Object -First 1
                    if ($wallpaperEntry) {
                        $wpStored = Join-Path $backupFolder ([string]$wallpaperEntry.storedPath)
                        if ($loaded.Encrypted) {
                            $wallpaperTemp = Join-Path $tempStage ("wallpaper" +
                                [System.IO.Path]::GetExtension([string]$wallpaperEntry.relativePath))
                            [void](Unprotect-ZDFile -Source $wpStored -Destination $wallpaperTemp -Keys $loaded.Keys)
                        } else { $wallpaperTemp = $wpStored }
                    }
                    foreach ($line in (Restore-Settings $settings $destProfile $wallpaperTemp)) {
                        $reportLines.Add($line); Write-RestoreLog $line
                    }
                } catch { $failures.Add("Ajustes: $($_.Exception.Message)") }
            }
            continue
        }
        if ($category -eq "Extra") {
            $reportLines.Add("Carpeta extra conservada en la copia de respaldo: $relative")
            continue
        }

        $destination = Resolve-RestoreDestination $destProfile $category $inCategory
        if (-not $destination) { continue }
        $destFull = [System.IO.Path]::GetFullPath($destination)
        $profileFull = [System.IO.Path]::GetFullPath($destProfile).TrimEnd("\") + "\"
        $shellFull = [System.IO.Path]::GetFullPath(
            (Get-UserShellFolder $destProfile $category)).TrimEnd("\") + "\"
        if (-not $destFull.StartsWith($profileFull, [StringComparison]::OrdinalIgnoreCase) -and
            -not $destFull.StartsWith($shellFull, [StringComparison]::OrdinalIgnoreCase)) {
            $failures.Add("Destino fuera del perfil, saltado: $relative")
            continue
        }
        $destination = $destFull
        try {
            $destDir = [System.IO.Path]::GetDirectoryName($destination)
            New-Item -ItemType Directory -Path $destDir -Force | Out-Null
            if (Test-Path -LiteralPath $destination) {
                $existingHash = Get-ZDStreamSha256 $destination
                if ($existingHash -eq [string]$file.sha256) { $skippedSame++; continue }
                if ($category -in @("Bookmarks", "OutlookSignatures")) {
                    $aside = $destination + ".zd-bak-" + (Get-Date -Format "yyyyMMddHHmmss")
                    Move-Item -LiteralPath $destination -Destination $aside -Force
                    $reportLines.Add("Apartado el existente antes de restaurar: $destination -> $aside")
                } else {
                    $base = [System.IO.Path]::GetFileNameWithoutExtension($destination)
                    $ext = [System.IO.Path]::GetExtension($destination)
                    $destination = Join-Path $destDir ("$base (restaurado ZeroDeploy)$ext")
                    $suffix = 2
                    while (Test-Path -LiteralPath $destination) {
                        $destination = Join-Path $destDir ("$base (restaurado ZeroDeploy $suffix)$ext")
                        $suffix++
                    }
                    $keptBoth++
                }
            }
            [void](Copy-ZDFileWithHash -Source $plainPath -Destination $destination)
            Set-RestoredAcl $destination $destUser
            $restored++
        } catch {
            $failures.Add("No se pudo restaurar $relative : $($_.Exception.Message)")
        }
    }
} finally {
    if (Test-Path -LiteralPath $tempStage) {
        Remove-Item -LiteralPath $tempStage -Recurse -Force -ErrorAction SilentlyContinue
    }
}

foreach ($other in $sourceUsers) {
    if ($other -ne $PrimarySourceUser -and -not (Get-TargetProfilePath $other)) {
        $reportLines.Add("Perfil '$other' no restaurado a un usuario (no existe en el equipo nuevo): sus datos quedan en $BackupRoot.")
    }
}
if (@($manifest.skipped).Count -gt 0) {
    $reportLines.Add("En el backup se saltaron $(@($manifest.skipped).Count) elemento(s) (placeholders nube/EFS/caches): detalle en el manifiesto.")
}
foreach ($warning in @($manifest.warnings)) { $reportLines.Add("AVISO backup: $warning") }
foreach ($failure in $failures) { $reportLines.Add("ERROR: $failure") }

$summary = "Restaurados $restored archivo(s); $skippedSame ya identicos; $keptBoth conservados junto al existente; $($failures.Count) error(es)."
Write-RestoreLog $summary
$reportPath = Join-Path (Get-UserShellFolder $targetProfile "Documents") "ZeroDeploy-Restauracion.txt"
try {
    $reportText = @(
        "ZeroDeploy - informe de restauracion de datos",
        "Fecha: $(Get-Date -Format 'yyyy-MM-dd HH:mm')",
        "Origen: perfil $PrimarySourceUser del equipo anterior (backup $backupFolder)",
        "Destino: $targetProfile",
        $summary,
        "La copia completa de respaldo sigue en $BackupRoot (no se borra automaticamente).",
        ""
    ) + @($reportLines) + @("", "Registro:") + @($script:RestoreLog)
    Set-Content -Path $reportPath -Value $reportText -Encoding UTF8
    Write-RestoreLog "Informe: $reportPath"
} catch {
    Write-RestoreLog "AVISO: no se pudo escribir el informe: $($_.Exception.Message)"
}

if ($failures.Count -eq 0) {
    $done = [ordered]@{
        completedAtUtc = [DateTime]::UtcNow.ToString("o")
        backupFolder = $backupFolder
        primarySourceUser = $PrimarySourceUser
        targetUser = $targetUserName
        restoredFiles = $restored
    }
    try {
        Set-Content -Path $script:DoneMarker -Value ($done | ConvertTo-Json) -Encoding UTF8
    } catch { }
    Unregister-RestoreRetry
    exit 0
}
Register-RestoreRetry
exit 1
