<#
.SYNOPSIS
  Prepara un portatil real borrable como laboratorio ZeroDeploy.
.DESCRIPTION
  Ejecutar SOLO en el portatil de laboratorio, sin datos personales ni de
  empresa, conectado a corriente y a red domestica. Como administrador:
  - Inventario local: modelo, serie, BIOS/UEFI, TPM, Secure Boot, discos,
    red, BitLocker y pendrives USB (serie incluida, solo en C:\Lab).
  - Punto de restauracion (no sustituye a una imagen de sistema).
  - Energia: sin suspension/hibernacion con corriente, pantalla siempre.
  - Usuario local limitado "lab" + administrador separado (labadmin si
    hace falta). Las contrasenas se piden y no se guardan en archivos.
  - winget: Git, .NET 8 SDK, PowerShell 7, Python, Node, OpenCode.
  - Windows ADK + complemento WinPE desde Microsoft, firma verificada.
  - Clona el repo privado en C:\Lab\ZeroDeploy con login GitHub en
    navegador. No guarda tokens.
  - Guia el runner self-hosted zerodeploy-lab; el token temporal de
    GitHub no se guarda.
  No formatea discos ni pendrives. Nada destructivo en este script.
#>
[CmdletBinding()]
param(
  [string]$RepoUrl = 'https://github.com/juante34/ZeroDeploy.git',
  [string]$LabRoot = 'C:\Lab',
  [switch]$SkipAdk,
  [switch]$SkipClone,
  [switch]$SkipRestorePoint
)
$ErrorActionPreference = 'Stop'
$RepoDir = Join-Path $LabRoot 'ZeroDeploy'
$LogDir = Join-Path $LabRoot 'logs'
New-Item -ItemType Directory -Force -Path $LabRoot, $LogDir, (Join-Path $LabRoot 'runner') | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
Start-Transcript -Path (Join-Path $LogDir ("preparar-portatil-lab-{0}.log" -f $stamp)) -Append | Out-Null

function Write-Step([string]$Text) { Write-Host "`n== $Text" -ForegroundColor Cyan }
function Test-Admin {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Read-NewPassword([string]$UserName) {
  while ($true) {
    $pw1 = Read-Host "Contrasena para $UserName (solo laboratorio)" -AsSecureString
    $pw2 = Read-Host 'Repite la contrasena' -AsSecureString
    $plain1 = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
      [Runtime.InteropServices.Marshal]::SecureStringToBSTR($pw1))
    $plain2 = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
      [Runtime.InteropServices.Marshal]::SecureStringToBSTR($pw2))
    if ($plain1 -ne $plain2) { Write-Warning 'No coinciden. Otra vez.'; continue }
    if ($plain1.Length -lt 10) { Write-Warning 'Minimo 10 caracteres.'; continue }
    return $pw1
  }
}

if (-not (Test-Admin)) {
  Write-Host 'Relanzando como administrador (UAC)...'
  Start-Process powershell.exe -Verb RunAs -ArgumentList @(
    '-NoProfile','-ExecutionPolicy','Bypass','-File',"`"$PSCommandPath`"")
  exit
}

try {
  Write-Host 'ZeroDeploy - Preparar portatil real de laboratorio' -ForegroundColor Green
  Write-Warning 'SOLO portatil borrable, sin datos personales ni de empresa.'
  Write-Warning 'Conectalo a corriente y a tu red domestica. No uses red de empresa.'
  Write-Warning 'Este script NO formatea discos ni pendrives.'
  $confirm = Read-Host 'Escribe BORRABLE para continuar'
  if ($confirm -ne 'BORRABLE') { throw 'Cancelado por el usuario. No se ha tocado nada.' }

  $cs = Get-CimInstance Win32_ComputerSystem
  if ($cs.PartOfDomain) {
    throw "Este equipo esta unido a dominio ($($cs.Domain)). No lo uses como laboratorio borrable."
  }
  $battery = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($battery -and $battery.BatteryStatus -eq 1) {
    Write-Warning 'Parece que esta con bateria. Enchufalo a corriente antes de seguir.'
    $ok = Read-Host 'Escribe CORRIENTE si ya esta enchufado'
    if ($ok -ne 'CORRIENTE') { throw 'Cancelado hasta conectarlo a corriente.' }
  }

  Write-Step 'Inventario del portatil (solo local, en C:\Lab)'
  $bios = Get-CimInstance Win32_BIOS
  $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
  $os = Get-CimInstance Win32_OperatingSystem
  $tpm = Get-CimInstance -Namespace 'root\cimv2\Security\MicrosoftTpm' -ClassName Win32_Tpm -ErrorAction SilentlyContinue
  $secureBoot = $null
  try { $secureBoot = Confirm-SecureBootUEFI } catch { $secureBoot = 'desconocido/no UEFI' }
  $disks = Get-Disk | ForEach-Object {
    [ordered]@{ Number = $_.Number; Model = $_.FriendlyName; Serial = $_.SerialNumber
      SizeGB = [math]::Round($_.Size / 1GB, 1); Bus = $_.BusType; PartitionStyle = $_.PartitionStyle
      Health = $_.HealthStatus }
  }
  $volumes = Get-Volume | Where-Object DriveLetter | ForEach-Object {
    [ordered]@{ Drive = "$($_.DriveLetter):"; Label = $_.FileSystemLabel; FileSystem = $_.FileSystem
      SizeGB = [math]::Round($_.Size / 1GB, 1); FreeGB = [math]::Round($_.SizeRemaining / 1GB, 1) }
  }
  $bitlocker = @()
  if (Get-Command Get-BitLockerVolume -ErrorAction SilentlyContinue) {
    $bitlocker = Get-BitLockerVolume | ForEach-Object {
      [ordered]@{ Mount = $_.MountPoint; Protection = "$($_.ProtectionStatus)"; Encryption = "$($_.VolumeStatus)" }
    }
  }
  $network = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | ForEach-Object {
    $ip = (Get-NetIPAddress -InterfaceIndex $_.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
      Select-Object -First 1).IPAddress
    [ordered]@{ Name = $_.Name; Description = $_.InterfaceDescription; Status = "$($_.Status)"
      Mac = $_.MacAddress; IPv4 = $ip; LinkSpeed = "$($_.LinkSpeed)" }
  }
  $usbDisks = Get-Disk | Where-Object BusType -eq 'USB' | ForEach-Object {
    [ordered]@{ Number = $_.Number; Model = $_.FriendlyName; Serial = $_.SerialNumber
      SizeGB = [math]::Round($_.Size / 1GB, 1) }
  }
  $inventory = [ordered]@{
    Fecha = (Get-Date).ToString('s'); Equipo = $env:COMPUTERNAME
    Fabricante = $cs.Manufacturer; Modelo = $cs.Model; SerieEquipo = $bios.SerialNumber
    Bios = $bios.SMBIOSBIOSVersion; CPU = $cpu.Name
    RamGB = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
    Windows = "$($os.Caption) $($os.Version) build $($os.BuildNumber)"
    SecureBoot = "$secureBoot"
    Tpm = if ($tpm) { "presente, spec $($tpm.SpecVersion)" } else { 'no detectado' }
    Discos = @($disks); Volumenes = @($volumes); BitLocker = @($bitlocker)
    Red = @($network); PendrivesUSB = @($usbDisks)
  }
  $invJson = Join-Path $LabRoot ("inventario-lab-{0}.json" -f $stamp)
  $inventory | ConvertTo-Json -Depth 6 | Set-Content -Path $invJson -Encoding UTF8
  Write-Host "Fabricante/modelo: $($cs.Manufacturer) $($cs.Model)"
  Write-Host "Serie equipo: $($bios.SerialNumber)  RAM: $($inventory.RamGB) GB  Secure Boot: $secureBoot"
  Write-Host "Windows: $($inventory.Windows)"
  $disks | ForEach-Object { Write-Host "Disco $($_.Number): $($_.Model) $($_.SizeGB) GB serie $($_.Serial) [$($_.Bus)/$($_.PartitionStyle)]" }
  if ($usbDisks) {
    $usbDisks | ForEach-Object { Write-Host "Pendrive USB disco $($_.Number): $($_.Model) $($_.SizeGB) GB serie $($_.Serial)" -ForegroundColor Yellow }
    Write-Host 'Anota la serie del pendrive de laboratorio. Sin serie confirmada no habra prueba destructiva.'
  } else {
    Write-Warning 'No hay pendrive USB conectado. Para crear USB de prueba conecta uno borrable (32 GB recomendado) y anota su serie.'
  }
  Write-Host "Inventario guardado solo en este portatil: $invJson"

  if (-not $SkipRestorePoint) {
    Write-Step 'Punto de restauracion'
    try {
      Enable-ComputerRestore -Drive 'C:\' -ErrorAction Stop
      Checkpoint-Computer -Description 'ZeroDeploy Lab - antes de preparar' -RestorePointType 'MODIFY_SETTINGS'
      Write-Host 'Punto de restauracion creado.' -ForegroundColor Green
    } catch {
      Write-Warning "No se pudo crear punto de restauracion: $($_.Exception.Message)"
    }
    Write-Host 'Ojo: un punto de restauracion NO es imagen de sistema. Antes de despliegues que formateen, haz imagen completa a disco externo o asume reinstalar Windows en este portatil.'
  }

  Write-Step 'Energia: sin suspension con corriente'
  powercfg /change standby-timeout-ac 0 | Out-Null
  powercfg /change hibernate-timeout-ac 0 | Out-Null
  powercfg /change monitor-timeout-ac 0 | Out-Null
  powercfg /change disk-timeout-ac 0 | Out-Null
  Write-Host 'Con corriente: no suspende, no hiberna, pantalla siempre encendida.'

  Write-Step 'Usuarios: lab limitado + administrador separado'
  $currentUser = $env:USERNAME
  if ($currentUser -eq 'lab') {
    throw 'Estas ejecutando como lab. Entra con la cuenta administradora separada y vuelve a lanzar.'
  }
  $admins = (Get-LocalGroupMember -Group 'Administrators' -ErrorAction SilentlyContinue).Name
  Write-Host "Administradores actuales: $($admins -join ', ')"
  if (-not (Get-LocalUser -Name 'labadmin' -ErrorAction SilentlyContinue)) {
    $createAdmin = Read-Host 'Crear administrador separado labadmin? (S/n)'
    if ($createAdmin -ne 'n') {
      $pw = Read-NewPassword 'labadmin'
      New-LocalUser -Name 'labadmin' -Password $pw -FullName 'ZeroDeploy Lab Admin' `
        -Description 'Administrador laboratorio ZeroDeploy' -PasswordNeverExpires | Out-Null
      Add-LocalGroupMember -Group 'Administrators' -Member 'labadmin'
      Write-Host 'labadmin creado. Usalo solo para instalar y UAC.' -ForegroundColor Green
    }
  } else { Write-Host 'labadmin ya existe. No se toca su contrasena.' }
  if (Get-LocalUser -Name 'lab' -ErrorAction SilentlyContinue) {
    Write-Host 'El usuario lab ya existe. No se toca su contrasena.'
    $labAdmins = $admins | Where-Object { $_ -match '\\lab$' }
    if ($labAdmins) { Write-Warning 'lab esta en Administradores. Quitalo de ese grupo: debe ser limitado.' }
  } else {
    $pw = Read-NewPassword 'lab'
    New-LocalUser -Name 'lab' -Password $pw -FullName 'ZeroDeploy Lab' `
      -Description 'Usuario limitado laboratorio ZeroDeploy' -PasswordNeverExpires | Out-Null
    Add-LocalGroupMember -Group 'Users' -Member 'lab'
    Write-Host 'Usuario lab creado (sin administrador). Dia a dia y OpenCode: con lab.' -ForegroundColor Green
  }
  icacls $LabRoot /grant 'lab:(OI)(CI)M' /T /Q | Out-Null

  Write-Step 'Instalando base con winget'
  if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    throw 'winget no esta disponible. Actualiza "App Installer" en Microsoft Store y reintenta.'
  }
  $packages = @(
    @{ Id = 'Git.Git'; Name = 'Git' },
    @{ Id = 'Microsoft.DotNet.SDK.8'; Name = '.NET 8 SDK' },
    @{ Id = 'Microsoft.PowerShell'; Name = 'PowerShell 7' },
    @{ Id = 'Python.Python.3.12'; Name = 'Python 3.12' },
    @{ Id = 'OpenJS.NodeJS.LTS'; Name = 'Node LTS' }
  )
  foreach ($pkg in $packages) {
    Write-Host "Instalando $($pkg.Name)..."
    winget install --id $pkg.Id --exact --silent --accept-package-agreements --accept-source-agreements
    if ($LASTEXITCODE -ne 0) { Write-Warning "winget devolvio $LASTEXITCODE para $($pkg.Id) (puede estar ya instalado)." }
  }
  Write-Host 'Instalando OpenCode CLI...'
  $opencodeOk = $false
  foreach ($id in @('Anomaly.OpenCode','SST.opencode')) {
    winget install --id $id --exact --silent --accept-package-agreements --accept-source-agreements
    if ($LASTEXITCODE -eq 0) { $opencodeOk = $true; Write-Host "OpenCode instalado ($id)." -ForegroundColor Green; break }
  }
  if (-not $opencodeOk) {
    Write-Warning 'OpenCode no se instalo por winget. Alternativa: npm install -g @opencode/cli'
  }
  $env:Path = [Environment]::GetEnvironmentVariable('Path','Machine') + ';' +
              [Environment]::GetEnvironmentVariable('Path','User')

  if (-not $SkipAdk) {
    Write-Step 'Windows ADK + complemento WinPE (Microsoft)'
    $kitsRoot = $null
    foreach ($key in @('HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows Kits\Installed Roots',
                       'HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots')) {
      $value = (Get-ItemProperty $key -Name KitsRoot10 -ErrorAction SilentlyContinue).KitsRoot10
      if ($value) { $kitsRoot = $value; break }
    }
    $adkRoot = if ($kitsRoot) { Join-Path $kitsRoot 'Assessment and Deployment Kit' } else {
      'C:\Program Files (x86)\Windows Kits\10\Assessment and Deployment Kit' }
    $dism = Join-Path $adkRoot 'Deployment Tools\amd64\DISM\dism.exe'
    $winpeWim = Get-ChildItem (Join-Path $adkRoot 'Windows Preinstallation Environment\amd64\en-us\winpe.wim'),
      (Join-Path $adkRoot 'Windows Preinstallation Environment\amd64\es-es\winpe.wim') -ErrorAction SilentlyContinue |
      Select-Object -First 1
    if ((Test-Path $dism) -and $winpeWim) {
      Write-Host "ADK y WinPE ya estan instalados en $adkRoot. No se desinstala nada." -ForegroundColor Green
    } else {
      $work = Join-Path $env:TEMP ('ZeroDeploy-Adk-' + [guid]::NewGuid().ToString('N'))
      New-Item -ItemType Directory -Force -Path $work | Out-Null
      $downloads = @(
        @{ Url = 'https://go.microsoft.com/fwlink/?linkid=2289980'; File = 'adksetup.exe';
           Args = '/quiet /norestart /ceip off /features OptionId.DeploymentTools'; Name = 'ADK Deployment Tools' },
        @{ Url = 'https://go.microsoft.com/fwlink/?linkid=2289981'; File = 'adkwinpesetup.exe';
           Args = '/quiet /norestart /ceip off /features OptionId.WindowsPreinstallationEnvironment'; Name = 'Complemento WinPE' }
      )
      foreach ($item in $downloads) {
        $path = Join-Path $work $item.File
        Write-Host "Descargando $($item.Name) desde Microsoft..."
        Invoke-WebRequest -Uri $item.Url -OutFile $path -UseBasicParsing
        $sig = Get-AuthenticodeSignature $path
        if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Microsoft') {
          throw "Firma no valida en $($item.File). Se aborta sin instalar."
        }
        Write-Host "Instalando $($item.Name) en silencio (puede tardar varios minutos)..."
        $proc = Start-Process $path -ArgumentList $item.Args -Wait -PassThru
        if ($proc.ExitCode -notin @(0, 3010)) {
          throw "$($item.Name) termino con codigo $($proc.ExitCode). Revisa el log en $LogDir."
        }
      }
      Write-Host 'ADK + WinPE instalados.' -ForegroundColor Green
    }
  }

  if (-not $SkipClone) {
    Write-Step 'Clonando repo privado ZeroDeploy'
    if (Test-Path (Join-Path $RepoDir '.git')) {
      Write-Host "El repo ya esta en $RepoDir. Actualizando..."
      git -C $RepoDir pull --ff-only
    } else {
      if (Test-Path $RepoDir) {
        $items = Get-ChildItem $RepoDir -Force -ErrorAction SilentlyContinue
        if ($items) { throw "$RepoDir existe y no esta vacio. No se sobrescribe; revisa esa carpeta." }
      }
      Write-Host 'Git abrira el navegador para iniciar sesion en GitHub (solo en este portatil lab).'
      Write-Host 'No pases contrasena ni token por chat.'
      git clone $RepoUrl $RepoDir
      if ($LASTEXITCODE -ne 0) { throw 'El clon fallo. Comprueba login de GitHub y acceso al repo.' }
    }
  }

  Write-Step 'Runner self-hosted zerodeploy-lab'
  Write-Host @'
Ultimo paso manual (token temporal de GitHub, no se guarda en ningun archivo):
 1. Se abre GitHub: repo ZeroDeploy -> Settings -> Actions -> Runners.
 2. New self-hosted runner -> Windows -> x64.
 3. Copia los comandos que muestra GitHub y ejecutalos en PowerShell
    en C:\Lab\runner de este portatil.
 4. Cuando pregunte etiquetas, anade: zerodeploy-lab
 5. Arranca el runner (run.cmd). Servicio solo si lo dejas siempre encendido.
 6. Di a Muse: runner listo + modelo/serie del portatil + serie del pendrive lab.
'@
  Start-Process 'https://github.com/juante34/ZeroDeploy/settings/actions/runners/new?os=windows&arch=x64'
  Start-Process powershell.exe -ArgumentList @(
    '-NoExit','-Command',"Set-Location '$LabRoot\runner'; Write-Host 'Pega aqui los comandos del runner que te da GitHub. Etiqueta: zerodeploy-lab'")

  Write-Host "`nPortatil lab preparado. Repo: $RepoDir  Inventario: $invJson" -ForegroundColor Green
  Write-Host 'Trabaja a diario con usuario lab. Administrador solo para instalar/UAC.'
  Write-Host 'Nada de datos personales ni de empresa en este portatil.'
} finally {
  Stop-Transcript | Out-Null
}
Read-Host 'Pulsa Enter para cerrar'
