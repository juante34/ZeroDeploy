<#
.SYNOPSIS
    Biblioteca de backup v5 de ZeroDeploy (WinPE y Windows, PowerShell 5.1).
    Se carga con dot-source desde Apply-ZeroDeployImage.ps1 (WinPE) y desde
    Restore-ZeroDeployBackup.ps1 (postinstalacion). No ejecuta nada al cargarse.

.DESCRIPTION
    - Detecta perfiles del Windows offline (carpeta Users + ProfileList del
      registro offline SOFTWARE, impresoras del SYSTEM offline).
    - Copia por categorias con exclusiones de temporales/caches, saltando
      placeholders de OneDrive/nube (reparse/recall) y archivos EFS, que no
      se pueden copiar de forma fiable sin sesion: se cuentan y se avisan.
    - Manifiesto JSON con SHA256 por archivo y verificacion tras copiar.
    - Cifrado opcional (Pro) con contenedor propio documentado en
      DeployEngine/README-BACKUP-V5.md: AES-256-CBC + HMAC-SHA256
      (encrypt-then-MAC) por archivo, claves PBKDF2-HMAC-SHA256. Sin 7za ni
      herramientas externas: solo .NET Framework, presente en WinPE (NetFX)
      y en Windows. Si el cifrado no esta disponible, falla ANTES de copiar
      y nunca simula un cifrado.
    - La contrasena solo vive en memoria (SecureString) y en el JSON de
      resultado de la HTA en X:\ (RAM), que el motor borra tras leerlo.
      Nunca se escribe en logs, manifiesto ni disco destino.
#>

$script:ZDBackupLogAction = $null
$script:ZDBackupProgressAction = $null

function Write-ZDBackupLog {
    param([string]$Msg)
    if ($script:ZDBackupLogAction) { & $script:ZDBackupLogAction $Msg }
    else { Write-Host "[Backup] $Msg" }
}

function Set-ZDBackupProgress {
    param([double]$Fraction, [string]$Msg)
    if ($script:ZDBackupProgressAction) { & $script:ZDBackupProgressAction $Fraction $Msg }
}

# ---------------------------------------------------------------- politica
function Get-ZDBackupPolicy {
    <#
    Politica efectiva de backup. Campos opcionales que el Builder puede anadir
    (perfil firmado o apps.json, objeto "backup"):
      enabled, allowNetwork, allowEncryption, allowPrinters, allowSettings,
      allowExternalDisk, showSimplified (proveedor/usuario), restoreMode
      ("profile"|"folder-only"), defaultCategories (array de ids).
    OJO: esos campos NO forman parte de la firma v2 actual, asi que se tratan
    como preferencias y se LIMITAN por el plan firmado: en Free nunca activan
    funciones Pro aunque alguien edite el JSON. Defaults seguros si faltan.
    #>
    param($Profile, $AppsConfig, [string]$Edition, [string]$Mode)

    $isPro = ($Edition -in @("pro-tech", "pro-msp", "pro-lab"))
    # Solo la politica firmada del perfil USB. apps.json no esta firmado:
    # editarlo no puede activar backup ni funciones Pro. Sin objeto backup
    # firmado, backup desactivado.
    $cfg = $null
    if ($Profile -and $Profile.backup -and $script:UsbBackupVerified) {
        # Normalizar el objeto firmado (camelCase del Builder) a la forma
        # que usa esta politica.
        $b = $Profile.backup
        $cats = @()
        if ($b.desktop) { $cats += "Desktop" }
        if ($b.documents) { $cats += "Documents" }
        if ($b.downloads) { $cats += "Downloads" }
        if ($b.pictures) { $cats += "Pictures" }
        if ($b.videos) { $cats += "Videos" }
        if ($b.browserBookmarks) { $cats += "Bookmarks" }
        if ($b.outlookSignatures) { $cats += "OutlookSignatures" }
        if ($b.printers) { $cats += "Printers" }
        if ($b.safeSettings) { $cats += "Settings" }
        $cfg = [PSCustomObject]@{
            enabled = [bool]$b.enabled
            allowExternalDisk = ([string]$b.destination -eq "external-disk")
            allowNetwork = ([string]$b.destination -eq "network-unc")
            allowEncryption = [bool]$b.encryptWithPassword
            allowPrinters = [bool]$b.printers
            allowSettings = [bool]$b.safeSettings
            showSimplified = $true
            restoreMode = if ($b.restoreAfterInstall) { "profile" } else { "folder-only" }
            defaultCategories = $cats
        }
    }

    function Get-CfgBool($Name, [bool]$Default) {
        if ($cfg -and $null -ne $cfg.$Name) { return [bool]$cfg.$Name }
        return $Default
    }

    $defaultCategories = @("Desktop", "Documents", "Downloads", "Pictures",
        "Videos", "Favorites", "Bookmarks", "OutlookSignatures")
    if ($isPro) { $defaultCategories += @("Printers", "Settings") }
    if ($cfg -and $cfg.defaultCategories) {
        $known = @("Desktop", "Documents", "Downloads", "Pictures", "Videos",
            "Favorites", "Bookmarks", "OutlookSignatures", "Printers", "Settings")
        $wanted = @($cfg.defaultCategories | ForEach-Object { [string]$_ } |
            Where-Object { $known -contains $_ })
        if ($wanted.Count -gt 0) { $defaultCategories = $wanted }
    }
    if (-not $isPro) {
        $defaultCategories = @($defaultCategories |
            Where-Object { $_ -notin @("Printers", "Settings") })
    }

    $restoreMode = "profile"
    if ($cfg -and [string]$cfg.restoreMode -eq "folder-only") { $restoreMode = "folder-only" }

    return [PSCustomObject]@{
        IsPro             = $isPro
        Enabled           = Get-CfgBool "enabled" $false
        # Destino externo solo si el perfil firmado lo eligio.
        AllowExternalDisk = Get-CfgBool "allowExternalDisk" $false
        # Pro: red UNC, cifrado, impresoras y ajustes.
        AllowNetwork      = ($isPro -and (Get-CfgBool "allowNetwork" $true))
        AllowEncryption   = ($isPro -and (Get-CfgBool "allowEncryption" $true))
        AllowPrinters     = ($isPro -and (Get-CfgBool "allowPrinters" $true))
        AllowSettings     = ($isPro -and (Get-CfgBool "allowSettings" $true))
        # Proveedor/usuario: vista simplificada si la politica lo activa
        # (defecto: si en Pro, que es donde existen esos modos).
        ShowSimplified    = Get-CfgBool "showSimplified" $true
        RestoreMode       = $restoreMode
        DefaultCategories = $defaultCategories
    }
}

function Get-ZDBackupCategoryCatalog {
    # Id -> etiqueta ES + si es Pro. El orden es el de la HTA.
    return @(
        [ordered]@{ id = "Desktop";           label = "Escritorio";        pro = $false },
        [ordered]@{ id = "Documents";         label = "Documentos";        pro = $false },
        [ordered]@{ id = "Downloads";         label = "Descargas";         pro = $false },
        [ordered]@{ id = "Pictures";          label = "Imagenes";          pro = $false },
        [ordered]@{ id = "Videos";            label = "Videos";            pro = $false },
        [ordered]@{ id = "Favorites";         label = "Favoritos (IE/Edge)"; pro = $false },
        [ordered]@{ id = "Bookmarks";         label = "Marcadores Chrome/Edge/Firefox"; pro = $false },
        [ordered]@{ id = "OutlookSignatures"; label = "Firmas de Outlook"; pro = $false },
        [ordered]@{ id = "Printers";          label = "Impresoras (lista y configuracion)"; pro = $true },
        [ordered]@{ id = "Settings";          label = "Ajustes seguros (fondo y tema)"; pro = $true }
    )
}

# ------------------------------------------------------------- enumeracion
$script:ZDExcludeDirNames = @("Cache", "Code Cache", "GPUCache", "ShaderCache",
    "Crashpad", "INetCache", "Temporary Internet Files", ".cache",
    "`$Recycle.Bin", "System Volume Information", "OneDriveTemp")
$script:ZDExcludeFilePatterns = @("*.tmp", "*.temp", "~`$*", "Thumbs.db",
    "desktop.ini", "*.crdownload", "*.part", "*.download", "*.partial")

function Test-ZDPlaceholderFile {
    param([System.IO.FileInfo]$File)
    # OneDrive/nube: reparse point con recall-on-open/data-access, u offline.
    $attrs = [int]$File.Attributes
    $recall = ($attrs -band 0x40000) -ne 0 -or ($attrs -band 0x400000) -ne 0
    $offline = ($attrs -band 0x1000) -ne 0
    $reparse = ($attrs -band 0x400) -ne 0
    return ($recall -or ($offline -and $reparse))
}

function Get-ZDTreeEnumeration {
    <#
    Enumera un arbol sin seguir junctions/symlinks. Devuelve archivos reales
    a copiar y lo saltado (placeholders nube, EFS, caches/temporales,
    enlaces) con su motivo, para avisar y dejarlo en el manifiesto.
    #>
    param([Parameter(Mandatory = $true)][string]$Root)

    $files = New-Object System.Collections.Generic.List[object]
    $skipped = New-Object System.Collections.Generic.List[object]
    $totalBytes = [long]0
    if (-not (Test-Path -LiteralPath $Root)) {
        return [PSCustomObject]@{ Files = @(); Skipped = @(); TotalBytes = [long]0; Exists = $false }
    }
    $rootFull = [System.IO.Path]::GetFullPath($Root).TrimEnd('\')
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($rootFull)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        $entries = @()
        try { $entries = @([System.IO.Directory]::GetFileSystemEntries($dir)) }
        catch {
            $skipped.Add([ordered]@{ path = $dir; reason = "sin-acceso: $($_.Exception.Message)" })
            continue
        }
        foreach ($entry in $entries) {
            try { $attrs = [System.IO.File]::GetAttributes($entry) } catch { continue }
            $isDir = ($attrs -band [System.IO.FileAttributes]::Directory) -ne 0
            $isReparse = ([int]$attrs -band 0x400) -ne 0
            $name = [System.IO.Path]::GetFileName($entry)
            if ($isDir) {
                if ($isReparse) {
                    $skipped.Add([ordered]@{ path = $entry; reason = "enlace/junction (no se sigue)" })
                    continue
                }
                if ($script:ZDExcludeDirNames -contains $name) {
                    $skipped.Add([ordered]@{ path = $entry; reason = "cache/temporal excluido" })
                    continue
                }
                $stack.Push($entry)
                continue
            }
            $exclude = $false
            foreach ($pattern in $script:ZDExcludeFilePatterns) {
                if ($name -like $pattern) { $exclude = $true; break }
            }
            if ($exclude) {
                $skipped.Add([ordered]@{ path = $entry; reason = "temporal/cache excluido" })
                continue
            }
            $info = New-Object System.IO.FileInfo($entry)
            if (([int]$attrs -band 0x4000) -ne 0) {
                # EFS: sin el certificado del usuario no se puede descifrar.
                $skipped.Add([ordered]@{ path = $entry; reason = "cifrado EFS (certificado no incluido)" })
                continue
            }
            if (Test-ZDPlaceholderFile $info) {
                $skipped.Add([ordered]@{ path = $entry; reason = "placeholder nube/OneDrive (contenido no descargado)" })
                continue
            }
            if ($isReparse) {
                $skipped.Add([ordered]@{ path = $entry; reason = "enlace (no se sigue)" })
                continue
            }
            $relative = $entry.Substring($rootFull.Length).TrimStart('\')
            $files.Add([PSCustomObject]@{
                FullName = $entry
                RelativePath = $relative
                Length = [long]$info.Length
                LastWriteTimeUtc = $info.LastWriteTimeUtc
            })
            $totalBytes += [long]$info.Length
        }
    }
    return [PSCustomObject]@{
        Files = @($files); Skipped = @($skipped)
        TotalBytes = $totalBytes; Exists = $true
    }
}

function Get-ZDCategorySources {
    # Rutas origen por categoria dentro de un perfil.
    param([Parameter(Mandatory = $true)][string]$ProfilePath)
    $sources = [ordered]@{}
    foreach ($folder in @("Desktop", "Documents", "Downloads", "Pictures", "Videos", "Favorites")) {
        $sources[$folder] = @([PSCustomObject]@{
            Kind = "tree"; Root = (Join-Path $ProfilePath $folder); SubPath = "" })
    }
    $sources["OutlookSignatures"] = @([PSCustomObject]@{
        Kind = "tree"
        Root = (Join-Path $ProfilePath "AppData\Roaming\Microsoft\Signatures")
        SubPath = "" })

    # Marcadores: todos los perfiles Chrome/Edge (Default, Profile N) y
    # Firefox (places.sqlite + copia de seguridad de marcadores mas reciente).
    $bookmarkItems = @()
    foreach ($browser in @(
        @{ Name = "Chrome"; Base = "AppData\Local\Google\Chrome\User Data" },
        @{ Name = "Edge";   Base = "AppData\Local\Microsoft\Edge\User Data" })) {
        $basePath = Join-Path $ProfilePath $browser.Base
        if (Test-Path -LiteralPath $basePath) {
            foreach ($dir in @(Get-ChildItem -LiteralPath $basePath -Directory -ErrorAction SilentlyContinue)) {
                if ($dir.Name -eq "Default" -or $dir.Name -like "Profile *") {
                    $bm = Join-Path $dir.FullName "Bookmarks"
                    if (Test-Path -LiteralPath $bm) {
                        $bookmarkItems += [PSCustomObject]@{
                            Kind = "file"; Root = $bm
                            SubPath = "$($browser.Name)\$($dir.Name)\Bookmarks" }
                    }
                }
            }
        }
    }
    $ffBase = Join-Path $ProfilePath "AppData\Roaming\Mozilla\Firefox"
    if (Test-Path -LiteralPath $ffBase) {
        $profilesIni = Join-Path $ffBase "profiles.ini"
        if (Test-Path -LiteralPath $profilesIni) {
            $bookmarkItems += [PSCustomObject]@{
                Kind = "file"; Root = $profilesIni; SubPath = "Firefox\profiles.ini" }
        }
        $ffProfiles = Join-Path $ffBase "Profiles"
        if (Test-Path -LiteralPath $ffProfiles) {
            foreach ($dir in @(Get-ChildItem -LiteralPath $ffProfiles -Directory -ErrorAction SilentlyContinue)) {
                $places = Join-Path $dir.FullName "places.sqlite"
                if (Test-Path -LiteralPath $places) {
                    $bookmarkItems += [PSCustomObject]@{
                        Kind = "file"; Root = $places
                        SubPath = "Firefox\Profiles\$($dir.Name)\places.sqlite" }
                }
                $bbDir = Join-Path $dir.FullName "bookmarkbackups"
                if (Test-Path -LiteralPath $bbDir) {
                    $latest = Get-ChildItem -LiteralPath $bbDir -File -ErrorAction SilentlyContinue |
                        Sort-Object LastWriteTime -Descending | Select-Object -First 1
                    if ($latest) {
                        $bookmarkItems += [PSCustomObject]@{
                            Kind = "file"; Root = $latest.FullName
                            SubPath = "Firefox\Profiles\$($dir.Name)\bookmarkbackups\$($latest.Name)" }
                    }
                }
            }
        }
    }
    $sources["Bookmarks"] = $bookmarkItems
    # Printers/Settings son virtuales: se generan al copiar (JSON + fondo).
    $sources["Printers"] = @()
    $sources["Settings"] = @()
    return $sources
}

function Measure-ZDProfileCategories {
    param([Parameter(Mandatory = $true)][string]$ProfilePath)
    $sources = Get-ZDCategorySources $ProfilePath
    $stats = [ordered]@{}
    foreach ($category in $sources.Keys) {
        $bytes = [long]0; $count = 0; $placeholders = 0; $efs = 0; $exists = $false
        foreach ($src in @($sources[$category])) {
            if ($src.Kind -eq "tree") {
                $enum = Get-ZDTreeEnumeration $src.Root
                if ($enum.Exists) { $exists = $true }
                $bytes += $enum.TotalBytes
                $count += @($enum.Files).Count
                foreach ($skip in @($enum.Skipped)) {
                    if ($skip.reason -like "placeholder*") { $placeholders++ }
                    if ($skip.reason -like "cifrado EFS*") { $efs++ }
                }
            } else {
                if (Test-Path -LiteralPath $src.Root) {
                    $exists = $true
                    $bytes += [long](Get-Item -LiteralPath $src.Root).Length
                    $count++
                }
            }
        }
        if ($category -eq "Printers") { $bytes = 65536; $exists = $true }
        if ($category -eq "Settings") {
            $bytes = 5242880
            $exists = (Test-Path -LiteralPath (Join-Path $ProfilePath "NTUSER.DAT"))
        }
        $stats[$category] = [ordered]@{
            bytes = $bytes; files = $count; exists = $exists
            placeholders = $placeholders; efsFiles = $efs
        }
    }
    return $stats
}

# ------------------------------------------------- deteccion Windows offline
function Invoke-ZDRegQuery {
    param([string]$Key)
    $output = & reg.exe query $Key /s 2>$null
    if ($LASTEXITCODE -ne 0) { return @() }
    return @($output)
}

function ConvertFrom-ZDRegQuery {
    # Parsea la salida de "reg query /s" a: clave -> @{ valor = dato }
    param([string[]]$Lines)
    $result = [ordered]@{}
    $current = $null
    foreach ($line in $Lines) {
        if ($line -match '^(HKEY_[^\s].*)$') {
            $current = $Matches[1].Trim()
            if (-not $result.Contains($current)) { $result[$current] = [ordered]@{} }
        } elseif ($current -and $line -match '^\s{4}(.+?)\s{4}REG_[A-Z_]+\s{4}(.*)$') {
            $result[$current][$Matches[1].Trim()] = $Matches[2].Trim()
        }
    }
    return $result
}

function Get-ZDOfflineWindowsInfo {
    <#
    Localiza el Windows anterior en el disco destino (o cualquier volumen con
    Users si no se pasa disco) y detecta perfiles: carpeta Users + ProfileList
    del SOFTWARE offline (SID, ruta, local/dominio probable). Tambien lee
    impresoras del SYSTEM offline y avisa de volumenes BitLocker bloqueados.
    Si el registro offline no se puede cargar (BitLocker, hive danado), se
    sigue solo con carpetas y se deja aviso: nunca se inventan perfiles.
    #>
    param([string]$StageDrive = "", [int]$TargetDiskNumber = -1)

    $warnings = New-Object System.Collections.Generic.List[string]
    $info = [PSCustomObject]@{
        SourceDrive = $null; Profiles = @(); Printers = @()
        DefaultDomain = ""; OldComputerName = ""; Warnings = @()
        BitLockerLocked = @(); BitLockerProtected = @(); BitLockerLockedDisks = @()
    }

    # BitLocker: volumenes bloqueados no tendran letra o no se podran leer.
    try {
        foreach ($bl in @(Get-BitLockerVolume -ErrorAction Stop)) {
            if ([string]$bl.LockStatus -eq "Locked") {
                $info.BitLockerLocked += [string]$bl.MountPoint
                try {
                    $letter = ([string]$bl.MountPoint).Substring(0,1)
                    $part = Get-Partition -DriveLetter $letter -ErrorAction Stop
                    $info.BitLockerLockedDisks += [int]$part.DiskNumber
                } catch { }
            } elseif ([string]$bl.ProtectionStatus -eq "On") {
                $info.BitLockerProtected += [string]$bl.MountPoint
            }
        }
    } catch {
        $warnings.Add("No se pudo comprobar BitLocker en WinPE (cmdlet no disponible). Si el disco estaba cifrado, ten a mano la clave de recuperacion.")
    }
    if ($info.BitLockerLocked.Count -gt 0) {
        $warnings.Add("Volumenes BitLocker BLOQUEADOS: $($info.BitLockerLocked -join ', '). Sin desbloquearlos no se pueden salvar sus datos.")
    }

    $candidates = @()
    foreach ($vol in @(Get-Volume -ErrorAction SilentlyContinue)) {
        if (-not $vol.DriveLetter -or $vol.DriveLetter -eq 'X' -or
            [string]$vol.DriveLetter -eq $StageDrive) { continue }
        if (-not (Test-Path "$($vol.DriveLetter):\Users")) { continue }
        $diskNumber = -1
        try {
            $part = Get-Partition -DriveLetter $vol.DriveLetter -ErrorAction Stop
            $diskNumber = [int]$part.DiskNumber
        } catch { }
        $candidates += [PSCustomObject]@{
            Drive = [string]$vol.DriveLetter; DiskNumber = $diskNumber
            HasWindows = (Test-Path "$($vol.DriveLetter):\Windows\System32\config\SOFTWARE")
        }
    }
    $chosen = $null
    if ($TargetDiskNumber -ge 0) {
        $chosen = $candidates | Where-Object { $_.DiskNumber -eq $TargetDiskNumber } |
            Sort-Object @{ Expression = { -not $_.HasWindows } } | Select-Object -First 1
    }
    if (-not $chosen -and $TargetDiskNumber -lt 0) {
        $chosen = $candidates | Sort-Object @{ Expression = { -not $_.HasWindows } } |
            Select-Object -First 1
    }
    # Con disco destino confirmado no se salvan perfiles de otro disco en
    # silencio: si el destino no tiene Windows anterior, no hay perfiles.
    if (-not $chosen) {
        $info.Warnings = @($warnings)
        return $info
    }
    $drive = $chosen.Drive
    $info.SourceDrive = $drive

    # --- Registro offline: SOFTWARE (ProfileList, dominio) y SYSTEM (impresoras)
    $profileListByFolder = @{}
    $softwareHive = "${drive}:\Windows\System32\config\SOFTWARE"
    $systemHive = "${drive}:\Windows\System32\config\SYSTEM"
    $loaded = @()
    try {
        if (Test-Path -LiteralPath $softwareHive) {
            & reg.exe load "HKLM\ZD_OFFLINE_SOFTWARE" $softwareHive 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0) {
                $loaded += "HKLM\ZD_OFFLINE_SOFTWARE"
                $pl = ConvertFrom-ZDRegQuery (Invoke-ZDRegQuery `
                    "HKLM\ZD_OFFLINE_SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList")
                foreach ($key in $pl.Keys) {
                    if ($key -match '\\(S-1-5-21-[\d-]+)$') {
                        $sid = $Matches[1]
                        $path = [string]$pl[$key]["ProfileImagePath"]
                        if (-not $path) { continue }
                        $path = $path -replace '(?i)%SystemDrive%', "${drive}:"
                        $folder = [System.IO.Path]::GetFileName($path.TrimEnd('\'))
                        $profileListByFolder[$folder.ToLowerInvariant()] = [PSCustomObject]@{
                            Sid = $sid; ProfileImagePath = $path }
                    }
                }
                $winlogon = ConvertFrom-ZDRegQuery (Invoke-ZDRegQuery `
                    "HKLM\ZD_OFFLINE_SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon")
                foreach ($key in $winlogon.Keys) {
                    if ($winlogon[$key]["DefaultDomainName"]) {
                        $info.DefaultDomain = [string]$winlogon[$key]["DefaultDomainName"]
                    }
                }
            } else {
                $warnings.Add("No se pudo cargar el registro del Windows anterior (SOFTWARE). Se detectan perfiles solo por carpetas; posible BitLocker o hive danado.")
            }
        }
        if (Test-Path -LiteralPath $systemHive) {
            & reg.exe load "HKLM\ZD_OFFLINE_SYSTEM" $systemHive 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0) {
                $loaded += "HKLM\ZD_OFFLINE_SYSTEM"
                $printers = ConvertFrom-ZDRegQuery (Invoke-ZDRegQuery `
                    "HKLM\ZD_OFFLINE_SYSTEM\ControlSet001\Control\Print\Printers")
                foreach ($key in $printers.Keys) {
                    $vals = $printers[$key]
                    if (-not $vals["Name"]) { continue }
                    # Solo configuracion segura: sin credenciales ni binarios
                    # de driver (se reinstala si el driver ya existe en el
                    # Windows nuevo; si no, queda informe).
                    $info.Printers += [ordered]@{
                        name = [string]$vals["Name"]
                        driver = [string]$vals["Printer Driver"]
                        port = [string]$vals["Port"]
                        attributes = [string]$vals["Attributes"]
                    }
                }
                $compName = ConvertFrom-ZDRegQuery (Invoke-ZDRegQuery `
                    "HKLM\ZD_OFFLINE_SYSTEM\ControlSet001\Control\ComputerName\ComputerName")
                foreach ($key in $compName.Keys) {
                    if ($compName[$key]["ComputerName"]) {
                        $info.OldComputerName = [string]$compName[$key]["ComputerName"]
                    }
                }
            }
        }
    } finally {
        foreach ($hive in $loaded) {
            & reg.exe unload $hive 2>$null | Out-Null
        }
    }

    $excluded = @("Public", "Default", "Default User", "All Users", "defaultuser0")
    $profiles = @()
    foreach ($dir in @(Get-ChildItem "${drive}:\Users" -Directory -ErrorAction SilentlyContinue)) {
        if ($excluded -contains $dir.Name) { continue }
        $reg = $profileListByFolder[$dir.Name.ToLowerInvariant()]
        # Heuristica local/dominio: carpeta "usuario.DOMINIO" o dominio por
        # defecto distinto del equipo. Sin SAM/LSA no se puede afirmar mas.
        $accountType = "local"
        if ($dir.Name -match '^[^.]+\.[^.]+$') { $accountType = "dominio (probable)" }
        elseif ($info.DefaultDomain -and $info.OldComputerName -and
                $info.DefaultDomain -ne $info.OldComputerName) {
            $accountType = "local o dominio (dominio detectado: $($info.DefaultDomain))"
        }
        $profiles += [PSCustomObject]@{
            Name = $dir.Name
            Path = $dir.FullName
            Sid = if ($reg) { $reg.Sid } else { "" }
            InProfileList = [bool]$reg
            AccountType = $accountType
            Categories = $null
        }
    }
    # Perfiles en ProfileList cuya carpeta ya no existe: avisar, no copiar.
    foreach ($folder in $profileListByFolder.Keys) {
        if (-not ($profiles | Where-Object { $_.Name.ToLowerInvariant() -eq $folder })) {
            $warnings.Add("Perfil registrado sin carpeta en Users (no se puede salvar): $folder")
        }
    }
    $info.Profiles = $profiles
    $info.Warnings = @($warnings)
    return $info
}

function Get-ZDProfileSettings {
    # Fondo y tema desde NTUSER.DAT offline (solo valores seguros).
    param([Parameter(Mandatory = $true)][string]$ProfilePath,
          [string]$SourceDrive = "")
    $result = [ordered]@{
        wallpaperSource = ""; wallpaperFile = ""
        appsUseLightTheme = $null; systemUsesLightTheme = $null
        accentColor = ""
    }
    $ntuser = Join-Path $ProfilePath "NTUSER.DAT"
    if (-not (Test-Path -LiteralPath $ntuser)) { return $result }
    $loaded = $false
    try {
        & reg.exe load "HKLM\ZD_OFFLINE_USER" $ntuser 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) { return $result }
        $loaded = $true
        $desktop = ConvertFrom-ZDRegQuery (Invoke-ZDRegQuery "HKLM\ZD_OFFLINE_USER\Control Panel\Desktop")
        foreach ($key in $desktop.Keys) {
            if ($desktop[$key]["WallPaper"]) {
                $wp = [string]$desktop[$key]["WallPaper"]
                $wp = $wp -replace '(?i)%USERPROFILE%', $ProfilePath
                if ($SourceDrive) { $wp = $wp -replace '^[A-Za-z]:', "${SourceDrive}:" }
                if (Test-Path -LiteralPath $wp) {
                    $result.wallpaperSource = $wp
                    $result.wallpaperFile = "wallpaper" + [System.IO.Path]::GetExtension($wp)
                }
            }
        }
        $personalize = ConvertFrom-ZDRegQuery (Invoke-ZDRegQuery `
            "HKLM\ZD_OFFLINE_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize")
        foreach ($key in $personalize.Keys) {
            if ($null -ne $personalize[$key]["AppsUseLightTheme"]) {
                $result.appsUseLightTheme = [string]$personalize[$key]["AppsUseLightTheme"]
            }
            if ($null -ne $personalize[$key]["SystemUsesLightTheme"]) {
                $result.systemUsesLightTheme = [string]$personalize[$key]["SystemUsesLightTheme"]
            }
        }
        $dwm = ConvertFrom-ZDRegQuery (Invoke-ZDRegQuery "HKLM\ZD_OFFLINE_USER\Software\Microsoft\Windows\DWM")
        foreach ($key in $dwm.Keys) {
            if ($dwm[$key]["AccentColor"]) { $result.accentColor = [string]$dwm[$key]["AccentColor"] }
        }
    } finally {
        if ($loaded) { & reg.exe unload "HKLM\ZD_OFFLINE_USER" 2>$null | Out-Null }
    }
    return $result
}

# ------------------------------------------------------------------ destinos
function Get-ZDFreeSpaceBytes {
    param([string]$Path)
    try {
        $root = [System.IO.Path]::GetPathRoot([System.IO.Path]::GetFullPath($Path))
        $driveInfo = New-Object System.IO.DriveInfo($root)
        return [long]$driveInfo.AvailableFreeSpace
    } catch { return [long]-1 }
}

function Get-ZDExternalDestinations {
    # Discos externos / particiones de datos que NO son el disco destino ni
    # la particion de staging del USB de despliegue.
    param([string]$StageDrive = "", [int]$TargetDiskNumber = -1)
    $stageDiskNumber = -2
    try {
        $stageDiskNumber = [int](Get-Partition -DriveLetter $StageDrive -ErrorAction Stop).DiskNumber
    } catch { }
    $destinations = @()
    foreach ($vol in @(Get-Volume -ErrorAction SilentlyContinue)) {
        if (-not $vol.DriveLetter -or $vol.DriveLetter -eq 'X' -or
            [string]$vol.DriveLetter -eq $StageDrive) { continue }
        if ([string]$vol.FileSystem -notin @("NTFS", "exFAT", "FAT32")) { continue }
        $diskNumber = -1; $busType = ""
        try {
            $part = Get-Partition -DriveLetter $vol.DriveLetter -ErrorAction Stop
            $diskNumber = [int]$part.DiskNumber
            $disk = Get-Disk -Number $diskNumber -ErrorAction Stop
            $busType = [string]$disk.BusType
        } catch { continue }
        if ($diskNumber -eq $TargetDiskNumber) { continue }
        # Nunca el propio pendrive de despliegue (su otra particion es la
        # ESP de arranque: llenarla o tocarla rompe el USB).
        if ($diskNumber -eq $stageDiskNumber) { continue }
        if ($busType -ne "USB") { continue }
        $destinations += [ordered]@{
            drive = [string]$vol.DriveLetter
            label = [string]$vol.FileSystemLabel
            fileSystem = [string]$vol.FileSystem
            freeBytes = [long]$vol.SizeRemaining
            sizeBytes = [long]$vol.Size
            kind = "external"
        }
    }
    return $destinations
}

function Connect-ZDNetworkDestination {
    <#
    Mapea una UNC con credenciales pedidas en el momento. No se guardan:
    /persistent:no y Disconnect-ZDNetworkDestination al terminar. La
    contrasena viaja como argumento de net.exe solo en esta sesion WinPE
    monousuario (limitacion documentada); nunca se registra en log.
    #>
    param([Parameter(Mandatory = $true)][string]$UncPath,
          [string]$UserName = "",
          [System.Security.SecureString]$Password)
    if ($UncPath -notmatch '^\\\\[^\\]+\\[^\\]+') {
        throw "Ruta de red no valida: usa \\\\servidor\\recurso (UNC)."
    }
    foreach ($letter in @("Z", "Y", "V", "U", "T")) {
        if (-not (Test-Path "${letter}:\")) {
            $plain = ""
            if ($Password -and $Password.Length -gt 0) {
                $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Password)
                try { $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
                finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
            }
            try {
                if ($UserName) {
                    & net.exe use "${letter}:" $UncPath $plain "/user:$UserName" /persistent:no 2>$null | Out-Null
                } else {
                    & net.exe use "${letter}:" $UncPath /persistent:no 2>$null | Out-Null
                }
            } finally { $plain = $null }
            if ($LASTEXITCODE -ne 0) {
                throw "No se pudo conectar a $UncPath (net use codigo $LASTEXITCODE). Revisa red, recurso y credenciales."
            }
            return "${letter}:"
        }
    }
    throw "No hay letras de unidad libres para mapear la ruta de red."
}

function Disconnect-ZDNetworkDestination {
    param([string]$DriveLetter)
    if ($DriveLetter -match '^[A-Z]:$') {
        & net.exe use $DriveLetter /delete /y 2>$null | Out-Null
    }
}

# -------------------------------------------------------------------- cifrado
# Contenedor .zde por archivo (ver README-BACKUP-V5.md):
#   "ZDE1" | IV 16B | HMAC-SHA256 32B | AES-256-CBC/PKCS7(ciphertext)
# HMAC sobre IV+ciphertext (encrypt-then-MAC), claves separadas derivadas
# con PBKDF2-HMAC-SHA256 (210000 iteraciones, salt 16B en la cabecera JSON).
$script:ZDEncryptionIterations = 210000

function Test-ZDEncryptionAvailable {
    try {
        $aes = [System.Security.Cryptography.Aes]::Create()
        $aes.KeySize = 256
        $aes.Dispose()
        $probe = New-Object System.Security.Cryptography.Rfc2898DeriveBytes(
            "probe", [byte[]](1..16), 1000,
            [System.Security.Cryptography.HashAlgorithmName]::SHA256)
        [void]$probe.GetBytes(32)
        $probe.Dispose()
        return $true
    } catch { return $false }
}

function Get-ZDDerivedKeys {
    param([Parameter(Mandatory = $true)][System.Security.SecureString]$Password,
          [Parameter(Mandatory = $true)][byte[]]$Salt,
          [int]$Iterations = $script:ZDEncryptionIterations)
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Password)
    try { $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
    try {
        $kdf = New-Object System.Security.Cryptography.Rfc2898DeriveBytes(
            $plain, $Salt, $Iterations,
            [System.Security.Cryptography.HashAlgorithmName]::SHA256)
        try {
            $material = $kdf.GetBytes(64)
        } finally { $kdf.Dispose() }
    } finally { $plain = $null }
    return [PSCustomObject]@{
        EncryptionKey = [byte[]]$material[0..31]
        MacKey = [byte[]]$material[32..63]
    }
}

function Get-ZDStreamSha256 {
    param([Parameter(Mandatory = $true)][string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $stream = [System.IO.File]::OpenRead($Path)
    try {
        $hash = $sha.ComputeHash($stream)
    } finally { $stream.Dispose(); $sha.Dispose() }
    return ([BitConverter]::ToString($hash)).Replace("-", "").ToLowerInvariant()
}

function Copy-ZDFileWithHash {
    # Copia en streaming calculando SHA256 del origen en la misma pasada.
    param([string]$Source, [string]$Destination)
    $dir = [System.IO.Path]::GetDirectoryName($Destination)
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $inStream = [System.IO.File]::OpenRead($Source)
    $outStream = [System.IO.File]::Create($Destination)
    try {
        $buffer = New-Object byte[] 1048576
        while (($read = $inStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
            $outStream.Write($buffer, 0, $read)
            [void]$sha.TransformBlock($buffer, 0, $read, $null, 0)
        }
        [void]$sha.TransformFinalBlock([byte[]]@(), 0, 0)
        $hash = $sha.Hash
    } finally {
        $outStream.Dispose(); $inStream.Dispose(); $sha.Dispose()
    }
    try {
        [System.IO.File]::SetLastWriteTimeUtc($Destination,
            [System.IO.File]::GetLastWriteTimeUtc($Source))
    } catch { }
    return ([BitConverter]::ToString($hash)).Replace("-", "").ToLowerInvariant()
}

function Protect-ZDFile {
    # Cifra Source -> Destination (.zde). Devuelve SHA256 del texto plano.
    param([string]$Source, [string]$Destination, $Keys)
    $dir = [System.IO.Path]::GetDirectoryName($Destination)
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $aes = [System.Security.Cryptography.Aes]::Create()
    $aes.KeySize = 256
    $aes.Mode = [System.Security.Cryptography.CipherMode]::CBC
    $aes.Padding = [System.Security.Cryptography.PaddingMode]::PKCS7
    $aes.Key = $Keys.EncryptionKey
    $aes.GenerateIV()
    $iv = $aes.IV
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $inStream = [System.IO.File]::OpenRead($Source)
    $outStream = [System.IO.File]::Create($Destination)
    try {
        $header = [System.Text.Encoding]::ASCII.GetBytes("ZDE1")
        $outStream.Write($header, 0, 4)
        $outStream.Write($iv, 0, $iv.Length)
        $outStream.Write((New-Object byte[] 32), 0, 32)  # HMAC, se rellena despues
        $encryptor = $aes.CreateEncryptor()
        $crypto = New-Object System.Security.Cryptography.CryptoStream(
            $outStream, $encryptor,
            [System.Security.Cryptography.CryptoStreamMode]::Write)
        try {
            $buffer = New-Object byte[] 1048576
            while (($read = $inStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                $crypto.Write($buffer, 0, $read)
                [void]$sha.TransformBlock($buffer, 0, $read, $null, 0)
            }
            $crypto.FlushFinalBlock()
            [void]$sha.TransformFinalBlock([byte[]]@(), 0, 0)
            $plainHash = $sha.Hash
        } finally { $crypto.Dispose(); $encryptor.Dispose() }
    } finally {
        $outStream.Dispose(); $inStream.Dispose(); $sha.Dispose(); $aes.Dispose()
    }
    # HMAC sobre IV+ciphertext: se calcula releyendo y se escribe en su hueco.
    $hmac = New-Object System.Security.Cryptography.HMACSHA256(, $Keys.MacKey)
    $readStream = [System.IO.File]::OpenRead($Destination)
    try {
        [void]$readStream.Seek(4, [System.IO.SeekOrigin]::Begin)
        $ivBytes = New-Object byte[] 16
        [void]$readStream.Read($ivBytes, 0, 16)
        [void]$readStream.Seek(52, [System.IO.SeekOrigin]::Begin)
        [void]$hmac.TransformBlock($ivBytes, 0, 16, $null, 0)
        $buffer = New-Object byte[] 1048576
        while (($read = $readStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
            [void]$hmac.TransformBlock($buffer, 0, $read, $null, 0)
        }
        [void]$hmac.TransformFinalBlock([byte[]]@(), 0, 0)
        $mac = $hmac.Hash
    } finally { $readStream.Dispose(); $hmac.Dispose() }
    $patch = [System.IO.File]::OpenWrite($Destination)
    try {
        [void]$patch.Seek(20, [System.IO.SeekOrigin]::Begin)
        $patch.Write($mac, 0, 32)
    } finally { $patch.Dispose() }
    return ([BitConverter]::ToString($plainHash)).Replace("-", "").ToLowerInvariant()
}

function Test-ZDEncryptedFileMac {
    param([string]$Path, $Keys)
    $stream = [System.IO.File]::OpenRead($Path)
    try {
        if ($stream.Length -lt 52) { return $false }
        $header = New-Object byte[] 52
        [void]$stream.Read($header, 0, 52)
        if ([System.Text.Encoding]::ASCII.GetString($header, 0, 4) -ne "ZDE1") { return $false }
        $storedMac = [byte[]]$header[20..51]
        $hmac = New-Object System.Security.Cryptography.HMACSHA256(, $Keys.MacKey)
        try {
            [void]$hmac.TransformBlock($header, 4, 16, $null, 0)
            $buffer = New-Object byte[] 1048576
            while (($read = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                [void]$hmac.TransformBlock($buffer, 0, $read, $null, 0)
            }
            [void]$hmac.TransformFinalBlock([byte[]]@(), 0, 0)
            $computed = $hmac.Hash
        } finally { $hmac.Dispose() }
        for ($i = 0; $i -lt 32; $i++) {
            if ($computed[$i] -ne $storedMac[$i]) { return $false }
        }
        return $true
    } finally { $stream.Dispose() }
}

function Unprotect-ZDFile {
    <#
    Verifica HMAC y descifra a Destination (o solo verifica y devuelve el
    SHA256 del texto plano si Destination es $null). Lanza si la contrasena
    es incorrecta o el archivo esta manipulado: nunca entrega datos dudosos.
    #>
    param([string]$Source, [string]$Destination, $Keys)
    if (-not (Test-ZDEncryptedFileMac $Source $Keys)) {
        throw "HMAC no valido en $([System.IO.Path]::GetFileName($Source)): contrasena incorrecta o archivo danado/manipulado."
    }
    $inStream = [System.IO.File]::OpenRead($Source)
    $outStream = $null
    $aes = [System.Security.Cryptography.Aes]::Create()
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $header = New-Object byte[] 52
        [void]$inStream.Read($header, 0, 52)
        $aes.KeySize = 256
        $aes.Mode = [System.Security.Cryptography.CipherMode]::CBC
        $aes.Padding = [System.Security.Cryptography.PaddingMode]::PKCS7
        $aes.Key = $Keys.EncryptionKey
        $aes.IV = [byte[]]$header[4..19]
        if ($Destination) {
            $dir = [System.IO.Path]::GetDirectoryName($Destination)
            if ($dir -and -not (Test-Path -LiteralPath $dir)) {
                New-Item -ItemType Directory -Path $dir -Force | Out-Null
            }
            $outStream = [System.IO.File]::Create($Destination)
        }
        $decryptor = $aes.CreateDecryptor()
        $crypto = New-Object System.Security.Cryptography.CryptoStream(
            $inStream, $decryptor,
            [System.Security.Cryptography.CryptoStreamMode]::Read)
        try {
            $buffer = New-Object byte[] 1048576
            while (($read = $crypto.Read($buffer, 0, $buffer.Length)) -gt 0) {
                if ($outStream) { $outStream.Write($buffer, 0, $read) }
                [void]$sha.TransformBlock($buffer, 0, $read, $null, 0)
            }
            [void]$sha.TransformFinalBlock([byte[]]@(), 0, 0)
            $hash = $sha.Hash
        } finally { $crypto.Dispose(); $decryptor.Dispose() }
    } finally {
        if ($outStream) { $outStream.Dispose() }
        $inStream.Dispose(); $sha.Dispose(); $aes.Dispose()
    }
    return ([BitConverter]::ToString($hash)).Replace("-", "").ToLowerInvariant()
}

function Get-ZDStoredFileName {
    # Nombre opaco del archivo cifrado: no filtra nombres ni rutas.
    param([string]$RelativePath)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($RelativePath.ToLowerInvariant()))
    } finally { $sha.Dispose() }
    return (([BitConverter]::ToString($hash)).Replace("-", "").ToLowerInvariant() + ".zde")
}

# --------------------------------------------------------------------- backup
function Get-ZDBackupEstimate {
    # Estimacion desde las estadisticas ya medidas para la HTA.
    param($Profiles, [string[]]$Categories, [string[]]$ExtraPaths = @())
    $bytes = [long]0; $files = 0; $placeholders = 0; $efs = 0
    foreach ($profile in @($Profiles)) {
        foreach ($category in $Categories) {
            $stat = $profile.Categories[$category]
            if ($stat) {
                $bytes += [long]$stat.bytes
                $files += [int]$stat.files
                $placeholders += [int]$stat.placeholders
                $efs += [int]$stat.efsFiles
            }
        }
    }
    foreach ($extra in $ExtraPaths) {
        if (Test-Path -LiteralPath $extra) {
            $enum = Get-ZDTreeEnumeration $extra
            $bytes += $enum.TotalBytes
            $files += @($enum.Files).Count
        }
    }
    return [PSCustomObject]@{
        Bytes = $bytes; Files = $files
        Placeholders = $placeholders; EfsFiles = $efs
    }
}

function Invoke-ZDBackup {
    <#
    Ejecuta el backup completo a $BackupFolder (carpeta de esta ejecucion).
    No borra nada del origen ni del destino fuera de esa carpeta. Devuelve
    resultado con Success/Partial/Errors: quien llama decide (con confirmacion
    explicita) si se puede seguir borrando el disco.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$BackupFolder,
        [Parameter(Mandatory = $true)]$Profiles,
        [Parameter(Mandatory = $true)][string[]]$Categories,
        [string[]]$ExtraPaths = @(),
        [string]$DestinationType = "usb",
        [string]$ComputerName = "",
        [string]$SourceDrive = "",
        $Printers = @(),
        [bool]$Encrypt = $false,
        [System.Security.SecureString]$Password,
        [string[]]$InitialWarnings = @()
    )

    $result = [PSCustomObject]@{
        Success = $false; Partial = $false; Verified = $false
        BackupFolder = $BackupFolder; Encrypted = $Encrypt
        FileCount = 0; TotalBytes = [long]0; SkippedCount = 0
        Errors = @(); Warnings = @($InitialWarnings)
        ManifestPath = ""; PlaceholderCount = 0; EfsCount = 0
    }
    $errors = New-Object System.Collections.Generic.List[string]
    $warnings = New-Object System.Collections.Generic.List[string]
    foreach ($w in $InitialWarnings) { $warnings.Add($w) }

    if ($Encrypt) {
        if (-not $Password -or $Password.Length -lt 8) {
            $errors.Add("Cifrado pedido sin contrasena valida (minimo 8 caracteres). No se ha copiado nada.")
            $result.Errors = @($errors); $result.Warnings = @($warnings)
            return $result
        }
        if (-not (Test-ZDEncryptionAvailable)) {
            $errors.Add("El cifrado AES/PBKDF2 no esta disponible en este WinPE. No se ha copiado nada sin cifrar.")
            $result.Errors = @($errors); $result.Warnings = @($warnings)
            return $result
        }
    }

    # ---- Plan de copia: enumerar todo antes de copiar (estimacion real)
    $plan = New-Object System.Collections.Generic.List[object]
    $skippedAll = New-Object System.Collections.Generic.List[object]
    foreach ($profile in @($Profiles)) {
        $sources = Get-ZDCategorySources $profile.Path
        foreach ($category in $Categories) {
            if ($category -eq "Printers" -or $category -eq "Settings") { continue }
            foreach ($src in @($sources[$category])) {
                if ($src.Kind -eq "tree") {
                    $enum = Get-ZDTreeEnumeration $src.Root
                    foreach ($skip in @($enum.Skipped)) {
                        $skippedAll.Add([ordered]@{
                            user = $profile.Name; category = $category
                            path = $skip.path; reason = $skip.reason })
                    }
                    foreach ($file in @($enum.Files)) {
                        $plan.Add([PSCustomObject]@{
                            Source = $file.FullName
                            RelativePath = "$($profile.Name)\$category\$($file.RelativePath)"
                            User = $profile.Name; Category = $category
                            Size = [long]$file.Length
                            LastWriteTimeUtc = $file.LastWriteTimeUtc.ToString("o")
                        })
                    }
                } elseif (Test-Path -LiteralPath $src.Root) {
                    $item = Get-Item -LiteralPath $src.Root
                    $plan.Add([PSCustomObject]@{
                        Source = $src.Root
                        RelativePath = "$($profile.Name)\$category\$($src.SubPath)"
                        User = $profile.Name; Category = $category
                        Size = [long]$item.Length
                        LastWriteTimeUtc = $item.LastWriteTimeUtc.ToString("o")
                    })
                }
            }
        }
    }
    $usedExtraNames = @{}
    foreach ($extra in $ExtraPaths) {
        if (-not (Test-Path -LiteralPath $extra)) {
            $warnings.Add("Carpeta extra no encontrada, se omite: $extra")
            continue
        }
        $leaf = Split-Path -Leaf $extra.TrimEnd('\')
        if ($usedExtraNames.ContainsKey($leaf.ToLowerInvariant())) {
            $leaf = $leaf + "-" + (Split-Path -Qualifier $extra).TrimEnd(':')
        }
        $usedExtraNames[$leaf.ToLowerInvariant()] = $true
        $enum = Get-ZDTreeEnumeration $extra
        foreach ($skip in @($enum.Skipped)) {
            $skippedAll.Add([ordered]@{
                user = "_ExtraFolders"; category = "Extra"
                path = $skip.path; reason = $skip.reason })
        }
        foreach ($file in @($enum.Files)) {
            $plan.Add([PSCustomObject]@{
                Source = $file.FullName
                RelativePath = "_ExtraFolders\$leaf\$($file.RelativePath)"
                User = "_ExtraFolders"; Category = "Extra"
                Size = [long]$file.Length
                LastWriteTimeUtc = $file.LastWriteTimeUtc.ToString("o")
            })
        }
    }

    # Archivos generados (impresoras/ajustes): se escriben en temporal y se
    # copian como un archivo mas, cifrados si toca. Nunca en claro en destino
    # si el backup es cifrado.
    $generated = @()
    $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("zd-backup-" + [Guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
    try {
        if ($Categories -contains "Printers") {
            $printersFile = Join-Path $tempRoot "printers.json"
            $printerData = [ordered]@{
                note = "Lista y configuracion segura. Sin credenciales ni binarios de driver: la restauracion reinstala solo si el driver ya existe en el Windows nuevo; si no, deja informe."
                printers = @($Printers)
            }
            Set-Content -Path $printersFile -Value ($printerData | ConvertTo-Json -Depth 6) -Encoding UTF8
            $generated += [PSCustomObject]@{
                Source = $printersFile; RelativePath = "_System\Printers\printers.json"
                User = "_System"; Category = "Printers"
                Size = [long](Get-Item $printersFile).Length
                LastWriteTimeUtc = [DateTime]::UtcNow.ToString("o") }
            if (@($Printers).Count -eq 0) {
                $warnings.Add("No se detectaron impresoras en el Windows anterior.")
            }
        }
        if ($Categories -contains "Settings") {
            foreach ($profile in @($Profiles)) {
                $settings = Get-ZDProfileSettings -ProfilePath $profile.Path -SourceDrive $SourceDrive
                $settingsFile = Join-Path $tempRoot ("settings-" + $profile.Name + ".json")
                Set-Content -Path $settingsFile -Value ($settings | ConvertTo-Json -Depth 4) -Encoding UTF8
                $generated += [PSCustomObject]@{
                    Source = $settingsFile
                    RelativePath = "$($profile.Name)\Settings\settings.json"
                    User = $profile.Name; Category = "Settings"
                    Size = [long](Get-Item $settingsFile).Length
                    LastWriteTimeUtc = [DateTime]::UtcNow.ToString("o") }
                if ($settings.wallpaperSource -and (Test-Path -LiteralPath $settings.wallpaperSource)) {
                    $generated += [PSCustomObject]@{
                        Source = $settings.wallpaperSource
                        RelativePath = "$($profile.Name)\Settings\$($settings.wallpaperFile)"
                        User = $profile.Name; Category = "Settings"
                        Size = [long](Get-Item -LiteralPath $settings.wallpaperSource).Length
                        LastWriteTimeUtc = [DateTime]::UtcNow.ToString("o") }
                }
            }
        }
        foreach ($gen in $generated) { $plan.Add($gen) }

        $totalBytes = [long]0
        foreach ($item in $plan) { $totalBytes += [long]$item.Size }
        $result.TotalBytes = $totalBytes

        # Espacio libre real antes de copiar (margen 2% + 10 MB manifiesto).
        $free = Get-ZDFreeSpaceBytes $BackupFolder
        $needed = [long]($totalBytes * 1.02) + 10485760
        if ($free -ge 0 -and $needed -gt $free) {
            $errors.Add("No cabe: hacen falta $([math]::Round($needed / 1GB, 2)) GB y el destino tiene $([math]::Round($free / 1GB, 2)) GB libres. No se ha copiado nada.")
            $result.Errors = @($errors); $result.Warnings = @($warnings)
            $result.SkippedCount = $skippedAll.Count
            return $result
        }

        try {
            $destVol = Get-Volume -DriveLetter $BackupFolder.Substring(0, 1) -ErrorAction Stop
            if ([string]$destVol.FileSystem -eq "FAT32") {
                $tooBig = @($plan | Where-Object { [long]$_.Size -ge 4294967296 })
                if ($tooBig.Count -gt 0) {
                    $errors.Add("Destino FAT32 y $($tooBig.Count) archivo(s) de 4 GB o mas (ej. $($tooBig[0].RelativePath)): usa NTFS/exFAT. No se ha copiado nada.")
                    $result.Errors = @($errors); $result.Warnings = @($warnings)
                    return $result
                }
            }
        } catch { }
        New-Item -ItemType Directory -Path $BackupFolder -Force | Out-Null
        $keys = $null; $salt = $null
        if ($Encrypt) {
            $salt = New-Object byte[] 16
            $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
            try { $rng.GetBytes($salt) } finally { $rng.Dispose() }
            $keys = Get-ZDDerivedKeys -Password $Password -Salt $salt
        }

        $manifestFiles = New-Object System.Collections.Generic.List[object]
        $copiedBytes = [long]0
        $lastProgress = [DateTime]::MinValue
        foreach ($item in $plan) {
            $storedRelative = if ($Encrypt) {
                "data\" + (Get-ZDStoredFileName $item.RelativePath)
            } else {
                "data\" + $item.RelativePath
            }
            $destination = Join-Path $BackupFolder $storedRelative
            try {
                $hash = if ($Encrypt) {
                    Protect-ZDFile -Source $item.Source -Destination $destination -Keys $keys
                } else {
                    Copy-ZDFileWithHash -Source $item.Source -Destination $destination
                }
                $manifestFiles.Add([ordered]@{
                    relativePath = $item.RelativePath
                    storedPath = $storedRelative
                    user = $item.User; category = $item.Category
                    size = [long]$item.Size; sha256 = $hash
                    lastWriteTimeUtc = $item.LastWriteTimeUtc
                })
            } catch {
                $errors.Add("No se pudo copiar $($item.RelativePath): $($_.Exception.Message)")
            }
            $copiedBytes += [long]$item.Size
            if (((Get-Date) - $lastProgress).TotalMilliseconds -gt 700) {
                $lastProgress = Get-Date
                $fraction = if ($totalBytes -gt 0) { $copiedBytes / [double]$totalBytes } else { 1 }
                Set-ZDBackupProgress $fraction `
                    "Salvando datos: $([math]::Round($copiedBytes / 1MB)) de $([math]::Round($totalBytes / 1MB)) MB ($($manifestFiles.Count) archivos)..."
            }
        }
        $result.FileCount = $manifestFiles.Count
        $result.SkippedCount = $skippedAll.Count
        foreach ($skip in $skippedAll) {
            if ($skip.reason -like "placeholder*") { $result.PlaceholderCount++ }
            if ($skip.reason -like "cifrado EFS*") { $result.EfsCount++ }
        }
        if ($result.PlaceholderCount -gt 0) {
            $warnings.Add("$($result.PlaceholderCount) archivo(s) de OneDrive/nube no estaban descargados (placeholder) y NO se han copiado: su contenido solo existe en la nube.")
        }
        if ($result.EfsCount -gt 0) {
            $warnings.Add("$($result.EfsCount) archivo(s) cifrados con EFS no se han copiado: haria falta el certificado del usuario, que no se incluye.")
        }
        $warnings.Add("No se incluyen contrasenas, certificados, claves Wi-Fi ni sesiones de navegador: solo archivos, marcadores y firmas indicados.")

        # ---- Manifiesto + verificacion
        $manifest = [ordered]@{
            format = "zerodeploy-backup"
            version = 5
            createdAtUtc = [DateTime]::UtcNow.ToString("o")
            computerName = $ComputerName
            sourceDrive = $SourceDrive
            destinationType = $DestinationType
            encrypted = $Encrypt
            categories = @($Categories)
            profiles = @($Profiles | ForEach-Object {
                [ordered]@{ name = $_.Name; sid = $_.Sid; accountType = $_.AccountType }
            })
            fileCount = $manifestFiles.Count
            totalBytes = $totalBytes
            files = @($manifestFiles)
            skipped = @($skippedAll)
            warnings = @($warnings)
            errors = @($errors)
            verified = $false
        }

        Set-ZDBackupProgress 0.97 "Verificando la copia (SHA256/HMAC)..."
        $verifyErrors = New-Object System.Collections.Generic.List[string]
        foreach ($file in $manifestFiles) {
            $stored = Join-Path $BackupFolder $file.storedPath
            try {
                $actual = if ($Encrypt) {
                    Unprotect-ZDFile -Source $stored -Destination $null -Keys $keys
                } else {
                    Get-ZDStreamSha256 $stored
                }
                if ($actual -ne $file.sha256) {
                    $verifyErrors.Add("Verificacion fallida: $($file.relativePath)")
                }
            } catch {
                $verifyErrors.Add("Verificacion fallida: $($file.relativePath) ($($_.Exception.Message))")
            }
        }
        foreach ($ve in $verifyErrors) { $errors.Add($ve) }
        $manifest.verified = ($verifyErrors.Count -eq 0)
        $manifest.errors = @($errors)
        $result.Verified = $manifest.verified

        if ($Encrypt) {
            $manifestTemp = Join-Path $tempRoot "manifest.json"
            Set-Content -Path $manifestTemp -Value ($manifest | ConvertTo-Json -Depth 8) -Encoding UTF8
            [void](Protect-ZDFile -Source $manifestTemp `
                -Destination (Join-Path $BackupFolder "manifest.zde") -Keys $keys)
            $header = [ordered]@{
                format = "zerodeploy-backup-encrypted"
                version = 5
                createdAtUtc = $manifest.createdAtUtc
                computerName = $ComputerName
                destinationType = $DestinationType
                encrypted = $true
                kdf = "PBKDF2-HMAC-SHA256"
                iterations = $script:ZDEncryptionIterations
                saltBase64 = [Convert]::ToBase64String($salt)
                cipher = "AES-256-CBC + HMAC-SHA256 (encrypt-then-MAC), contenedor .zde por archivo"
                manifestFile = "manifest.zde"
                fileCount = $manifestFiles.Count
                totalBytes = $totalBytes
                note = "Sin la contrasena no se puede restaurar. Los nombres de archivo van cifrados en el manifiesto."
            }
            $result.ManifestPath = Join-Path $BackupFolder "backup-header.json"
            Set-Content -Path $result.ManifestPath -Value ($header | ConvertTo-Json -Depth 4) -Encoding UTF8
        } else {
            $result.ManifestPath = Join-Path $BackupFolder "manifest.json"
            Set-Content -Path $result.ManifestPath -Value ($manifest | ConvertTo-Json -Depth 8) -Encoding UTF8
            $manifestHash = Get-ZDStreamSha256 $result.ManifestPath
            Set-Content -Path (Join-Path $BackupFolder "manifest.sha256") `
                -Value "$manifestHash  manifest.json" -Encoding ASCII
        }
        # Registro legible junto al backup (sin contrasenas ni contenido).
        $logLines = @(
            "ZeroDeploy backup v5 - $($manifest.createdAtUtc)",
            "Equipo: $ComputerName  Destino: $DestinationType  Cifrado: $Encrypt",
            "Archivos: $($manifestFiles.Count)  Bytes: $totalBytes  Saltados: $($skippedAll.Count)",
            "Verificado: $($manifest.verified)"
        ) + @($warnings | ForEach-Object { "AVISO: $_" }) +
            @($errors | ForEach-Object { "ERROR: $_" })
        Set-Content -Path (Join-Path $BackupFolder "backup.log") -Value $logLines -Encoding UTF8

        $result.Errors = @($errors)
        $result.Warnings = @($warnings)
        $result.Success = ($errors.Count -eq 0 -and $manifestFiles.Count -gt 0)
        $result.Partial = (-not $result.Success -and $manifestFiles.Count -gt 0)
        if ($manifestFiles.Count -eq 0 -and $errors.Count -eq 0) {
            $errors.Add("No se encontro ningun archivo que salvar en los perfiles/categorias elegidos.")
            $result.Errors = @($errors)
        }
        Set-ZDBackupProgress 1 "Backup terminado: $($manifestFiles.Count) archivos."
        return $result
    } finally {
        if (Test-Path -LiteralPath $tempRoot) {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Read-ZDBackupManifest {
    <#
    Lee el manifiesto de una carpeta de backup (cifrado o no). Con cifrado
    exige la contrasena; si es incorrecta, el HMAC lo detecta y lanza.
    Devuelve @{ Manifest; Keys; Encrypted; Header }
    #>
    param([Parameter(Mandatory = $true)][string]$BackupFolder,
          [System.Security.SecureString]$Password)
    $headerPath = Join-Path $BackupFolder "backup-header.json"
    $manifestPath = Join-Path $BackupFolder "manifest.json"
    if (Test-Path -LiteralPath $headerPath) {
        $header = Get-Content -LiteralPath $headerPath -Raw | ConvertFrom-Json
        if (-not $Password -or $Password.Length -eq 0) {
            throw "Este backup esta cifrado: hace falta la contrasena que se puso en WinPE."
        }
        $salt = [Convert]::FromBase64String([string]$header.saltBase64)
        $iterations = [int]$header.iterations
        if ($iterations -lt 10000 -or $iterations -gt 2000000 -or $salt.Length -lt 8 -or $salt.Length -gt 64) {
            throw "Parametros de cifrado del backup fuera de rango; no se restaura."
        }
        $keys = Get-ZDDerivedKeys -Password $Password -Salt $salt `
            -Iterations $iterations
        $tempManifest = Join-Path ([System.IO.Path]::GetTempPath()) `
            ("zd-manifest-" + [Guid]::NewGuid().ToString("N") + ".json")
        try {
            [void](Unprotect-ZDFile -Source (Join-Path $BackupFolder "manifest.zde") `
                -Destination $tempManifest -Keys $keys)
            $manifest = Get-Content -LiteralPath $tempManifest -Raw | ConvertFrom-Json
        } finally {
            if (Test-Path -LiteralPath $tempManifest) {
                Remove-Item -LiteralPath $tempManifest -Force -ErrorAction SilentlyContinue
            }
        }
        return [PSCustomObject]@{
            Manifest = $manifest; Keys = $keys; Encrypted = $true; Header = $header }
    }
    if (Test-Path -LiteralPath $manifestPath) {
        $hashPath = Join-Path $BackupFolder "manifest.sha256"
        if (Test-Path -LiteralPath $hashPath) {
            $expected = ((Get-Content -LiteralPath $hashPath -Raw).Trim() -split "\s+")[0]
            $actual = Get-ZDStreamSha256 $manifestPath
            if ($expected -and $actual -ine $expected) {
                throw "El manifiesto del backup no coincide con su SHA256: copia danada o manipulada. No se restaura."
            }
        }
        $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
        return [PSCustomObject]@{
            Manifest = $manifest; Keys = $null; Encrypted = $false; Header = $null }
    }
    throw "No se encontro manifiesto de backup v5 en $BackupFolder"
}

function Find-ZDLatestBackupFolder {
    # Busca la ejecucion de backup v5 mas reciente bajo una raiz.
    param([Parameter(Mandatory = $true)][string]$Root)
    if (-not (Test-Path -LiteralPath $Root)) { return $null }
    if ((Test-Path -LiteralPath (Join-Path $Root "manifest.json")) -or
        (Test-Path -LiteralPath (Join-Path $Root "backup-header.json"))) {
        return $Root
    }
    $candidate = Get-ChildItem -LiteralPath $Root -Directory -Recurse -Depth 3 `
        -ErrorAction SilentlyContinue |
        Where-Object {
            (Test-Path -LiteralPath (Join-Path $_.FullName "manifest.json")) -or
            (Test-Path -LiteralPath (Join-Path $_.FullName "backup-header.json"))
        } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($candidate) { return $candidate.FullName }
    return $null
}
