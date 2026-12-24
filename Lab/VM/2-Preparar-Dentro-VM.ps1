<#
.SYNOPSIS
  Prepara la VM ZeroDeploy-Lab por dentro.
.DESCRIPTION
  Ejecutar SOLO dentro de la VM/PC de laboratorio, como administrador.
  - Crea usuario local limitado "lab" (pide contraseña; no se guarda).
  - Instala con winget: Git, .NET 8 SDK, PowerShell 7, Python, Node, OpenCode.
  - Instala Windows ADK (Deployment Tools) + complemento WinPE desde
    Microsoft en silencio, verificando firma Microsoft. Si ya están, no
    desinstala nada.
  - Clona el repo privado en C:\Lab\ZeroDeploy pidiendo login de GitHub en
    el navegador (Git Credential Manager). No guarda tokens en archivos.
  - Guía el registro del runner self-hosted con etiqueta zerodeploy-lab:
    abre GitHub y explica los comandos temporales; el token no se guarda.
#>
[CmdletBinding()]
param(
  [string]$RepoUrl = 'https://github.com/juante34/ZeroDeploy.git',
  [string]$LabRoot = 'C:\Lab',
  [switch]$SkipAdk,
  [switch]$SkipClone
)
$ErrorActionPreference = 'Stop'
$RepoDir = Join-Path $LabRoot 'ZeroDeploy'
$LogDir = Join-Path $LabRoot 'logs'
New-Item -ItemType Directory -Force -Path $LabRoot, $LogDir, (Join-Path $LabRoot 'runner') | Out-Null
Start-Transcript -Path (Join-Path $LogDir ("preparar-vm-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))) -Append | Out-Null

function Write-Step([string]$Text) { Write-Host "`n== $Text" -ForegroundColor Cyan }
function Test-Admin {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
}
if (-not (Test-Admin)) {
  Write-Host 'Relanzando como administrador (UAC)...'
  Start-Process powershell.exe -Verb RunAs -ArgumentList @(
    '-NoProfile','-ExecutionPolicy','Bypass','-File',"`"$PSCommandPath`"")
  exit
}

try {
  Write-Step 'Usuario local limitado lab'
  if (Get-LocalUser -Name 'lab' -ErrorAction SilentlyContinue) {
    Write-Host 'El usuario lab ya existe. No se toca su contraseña.'
  } else {
    Write-Host 'Crea la contraseña del usuario lab (solo laboratorio, no la de tu PC ni de empresa).'
    $pw1 = Read-Host 'Contraseña para lab' -AsSecureString
    $pw2 = Read-Host 'Repite la contraseña' -AsSecureString
    $plain1 = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
      [Runtime.InteropServices.Marshal]::SecureStringToBSTR($pw1))
    $plain2 = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
      [Runtime.InteropServices.Marshal]::SecureStringToBSTR($pw2))
    if ($plain1 -ne $plain2) { throw 'Las contraseñas no coinciden. Vuelve a lanzar el script.' }
    if ($plain1.Length -lt 8) { throw 'Contraseña demasiado corta (mínimo 8).' }
    New-LocalUser -Name 'lab' -Password $pw1 -FullName 'ZeroDeploy Lab' `
      -Description 'Usuario limitado laboratorio ZeroDeploy' -PasswordNeverExpires | Out-Null
    Add-LocalGroupMember -Group 'Users' -Member 'lab'
    Write-Host 'Usuario lab creado (sin administrador).' -ForegroundColor Green
  }

  Write-Step 'Instalando base con winget'
  if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    throw 'winget no está disponible. Actualiza "App Installer" en Microsoft Store dentro de la VM y reintenta.'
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
    if ($LASTEXITCODE -ne 0) { Write-Warning "winget devolvió $LASTEXITCODE para $($pkg.Id) (puede estar ya instalado)." }
  }
  Write-Host 'Instalando OpenCode CLI...'
  $opencodeOk = $false
  foreach ($id in @('Anomaly.OpenCode','SST.opencode')) {
    winget install --id $id --exact --silent --accept-package-agreements --accept-source-agreements
    if ($LASTEXITCODE -eq 0) { $opencodeOk = $true; Write-Host "OpenCode instalado ($id)." -ForegroundColor Green; break }
  }
  if (-not $opencodeOk) {
    Write-Warning 'OpenCode no se instaló por winget. Alternativa dentro de la VM: npm install -g @opencode/cli'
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
      Write-Host "ADK y WinPE ya están instalados en $adkRoot. No se desinstala nada." -ForegroundColor Green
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
          throw "Firma no válida en $($item.File). Se aborta sin instalar."
        }
        Write-Host "Instalando $($item.Name) en silencio (puede tardar varios minutos)..."
        $proc = Start-Process $path -ArgumentList $item.Args -Wait -PassThru
        if ($proc.ExitCode -notin @(0, 3010)) {
          throw "$($item.Name) terminó con código $($proc.ExitCode). Revisa el log en $LogDir."
        }
      }
      Write-Host 'ADK + WinPE instalados.' -ForegroundColor Green
    }
  }

  if (-not $SkipClone) {
    Write-Step 'Clonando repo privado ZeroDeploy'
    if (Test-Path (Join-Path $RepoDir '.git')) {
      Write-Host "El repo ya está en $RepoDir. Actualizando..."
      git -C $RepoDir pull --ff-only
    } else {
      if (Test-Path $RepoDir) {
        $items = Get-ChildItem $RepoDir -Force -ErrorAction SilentlyContinue
        if ($items) { throw "$RepoDir existe y no está vacío. No se sobrescribe; revisa esa carpeta." }
      }
      Write-Host 'Git abrirá el navegador para iniciar sesión en GitHub (solo dentro de esta VM).'
      Write-Host 'No pases contraseña ni token por chat.'
      git clone $RepoUrl $RepoDir
      if ($LASTEXITCODE -ne 0) { throw 'El clon falló. Comprueba login de GitHub y que el repo es accesible con tu cuenta.' }
    }
    $opencodeConfig = Join-Path $RepoDir 'Lab\opencode.lab.json'
    if (Test-Path $opencodeConfig) {
      Write-Host "Configuración OpenCode laboratorio: $opencodeConfig"
    }
  }

  Write-Step 'Runner self-hosted zerodeploy-lab'
  Write-Host @'
Último paso manual (token temporal de GitHub, no se guarda en ningún archivo):
 1. Se abre GitHub: repo ZeroDeploy -> Settings -> Actions -> Runners.
 2. New self-hosted runner -> Windows -> x64.
 3. Copia los comandos que muestra GitHub y ejecútalos en PowerShell
    DENTRO de esta VM, en C:\Lab\runner.
 4. Cuando pregunte etiquetas, añade: zerodeploy-lab
 5. Arranca el runner (run.cmd) o instálalo como servicio solo en esta VM.
 6. Haz checkpoint/snapshot de la VM.
 7. Di a Muse: runner listo.
'@
  Start-Process 'https://github.com/juante34/ZeroDeploy/settings/actions/runners/new?os=windows&arch=x64'
  New-Item -ItemType Directory -Force -Path (Join-Path $LabRoot 'runner') | Out-Null
  Start-Process powershell.exe -ArgumentList @(
    '-NoExit','-Command',"Set-Location '$LabRoot\runner'; Write-Host 'Pega aquí los comandos del runner que te da GitHub. Etiqueta: zerodeploy-lab'")

  Write-Host "`nVM preparada. Repo: $RepoDir" -ForegroundColor Green
  Write-Host 'Pendrive de laboratorio: pásalo a la VM por USB y anota su serie antes de cualquier prueba destructiva.'
} finally {
  Stop-Transcript | Out-Null
}
Read-Host 'Pulsa Enter para cerrar'
