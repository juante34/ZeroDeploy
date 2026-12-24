<#
.SYNOPSIS
  Crea la VM de laboratorio ZeroDeploy-Lab en Hyper-V (Generación 2).
.DESCRIPTION
  Ejecutar en el PC Windows de Teo, NO dentro de una VM.
  - No borra ni recrea una VM existente con el mismo nombre.
  - Pide la ISO oficial de Windows 11 si no la encuentra.
  - Crea 4 vCPU, 12 GB RAM, VHDX dinámico de 100 GB, Secure Boot
    (Microsoft UEFI Certificate Authority), TPM virtual y red.
  - Deja carpeta LabShare en el host y copia el preparador dentro de la VM
    cuando Windows ya está instalado (Copy-VMFile / PowerShell Direct).
  - Crea checkpoint inicial tras la instalación de Windows.
#>
[CmdletBinding()]
param(
  [string]$VmName = 'ZeroDeploy-Lab',
  [string]$IsoPath,
  [string]$VmRoot = 'C:\ZeroDeployLabVM',
  [int]$CpuCount = 4,
  [int]$MemoryGB = 12,
  [int]$DiskGB = 100,
  [string]$SwitchName,
  [switch]$NoStart
)
$ErrorActionPreference = 'Stop'
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path

function Write-Step([string]$Text) { Write-Host "`n== $Text" -ForegroundColor Cyan }
function Test-Admin {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
}
if (-not (Test-Admin)) {
  Write-Host 'Se necesitan permisos de administrador. Relanzando con UAC...'
  $args = @('-NoProfile','-ExecutionPolicy','Bypass','-File',"`"$PSCommandPath`"")
  if ($IsoPath) { $args += @('-IsoPath',"`"$IsoPath`"") }
  Start-Process powershell.exe -Verb RunAs -ArgumentList $args
  exit
}

Write-Step 'Comprobando Hyper-V'
$feature = Get-WindowsOptionalFeature -Online -FeatureName 'Microsoft-Hyper-V-All' -ErrorAction SilentlyContinue
if (-not $feature -or $feature.State -ne 'Enabled') {
  Write-Warning 'Hyper-V no está activado en este Windows (hace falta Pro/Enterprise/Education).'
  $answer = Read-Host '¿Activar Hyper-V ahora? Requerirá reiniciar el PC. [S/N]'
  if ($answer -match '^[sS]') {
    Enable-WindowsOptionalFeature -Online -FeatureName 'Microsoft-Hyper-V-All' -All -NoRestart | Out-Null
    Write-Host 'Hyper-V activado. Reinicia el PC y vuelve a lanzar CREAR-LAB.cmd.' -ForegroundColor Yellow
  } else {
    Write-Host @'
Sin Hyper-V, alternativas:
 - VMware Workstation Player / VirtualBox: crea VM Windows 11 UEFI, 4 vCPU,
   12 GB RAM, 100 GB disco dinámico, TPM 2.0 y Secure Boot si la versión lo
   permite, red NAT/puente y USB passthrough. Luego ejecuta dentro
   2-Preparar-Dentro-VM.ps1 y haz snapshot.
 - O usa un PC/portátil de laboratorio desechable con el mismo script 2.
'@
  }
  exit 1
}
Import-Module Hyper-V -ErrorAction Stop

$existing = Get-VM -Name $VmName -ErrorAction SilentlyContinue
if ($existing) {
  Write-Warning "Ya existe una VM llamada $VmName (estado: $($existing.State)). No se borra ni se recrea."
  $answer = Read-Host '¿Abrirla ahora? [S/N]'
  if ($answer -match '^[sS]') {
    if ($existing.State -ne 'Running') { Start-VM -Name $VmName }
    Start-Process vmconnect.exe -ArgumentList 'localhost', $VmName
  }
  exit 0
}

Write-Step 'Buscando ISO de Windows 11'
if (-not $IsoPath -or -not (Test-Path $IsoPath)) {
  $candidates = @()
  foreach ($dir in @("$env:USERPROFILE\Downloads", "$env:USERPROFILE\Desktop", 'C:\ISO', $ScriptDir)) {
    if (Test-Path $dir) {
      $candidates += Get-ChildItem $dir -Filter '*.iso' -ErrorAction SilentlyContinue |
        Where-Object { $_.Length -gt 3GB } | Sort-Object LastWriteTime -Descending
    }
  }
  if ($candidates.Count -gt 0) {
    Write-Host "ISO encontrada: $($candidates[0].FullName)"
    $answer = Read-Host '¿Usar esta ISO? [S/N]'
    if ($answer -match '^[sS]') { $IsoPath = $candidates[0].FullName }
  }
}
if (-not $IsoPath -or -not (Test-Path $IsoPath)) {
  Write-Host 'No hay ISO localizada. Se abre la página oficial de Microsoft para descargar la ISO de Windows 11.'
  Write-Host 'Descárgala (x64, idioma español) y luego elige el archivo en el selector.'
  Start-Process 'https://www.microsoft.com/es-es/software-download/windows11'
  Add-Type -AssemblyName System.Windows.Forms
  $dialog = New-Object System.Windows.Forms.OpenFileDialog
  $dialog.Title = 'Selecciona la ISO oficial de Windows 11'
  $dialog.Filter = 'ISO (*.iso)|*.iso'
  $dialog.InitialDirectory = "$env:USERPROFILE\Downloads"
  if ($dialog.ShowDialog() -ne 'OK') { throw 'Sin ISO no se puede crear la VM. Vuelve a lanzar el script cuando la tengas.' }
  $IsoPath = $dialog.FileName
}
if ((Get-Item $IsoPath).Length -lt 3GB) { throw "La ISO parece incompleta: $IsoPath" }
Write-Host "ISO: $IsoPath"

$hostRamGB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)
if ($hostRamGB -lt 16) {
  Write-Warning "El PC tiene $hostRamGB GB de RAM. La VM pedirá $MemoryGB GB; si va justo, baja MemoryGB a 8 en el script."
}
$freeGB = [math]::Round((Get-PSDrive ($VmRoot.Substring(0,1))).Free / 1GB)
if ($freeGB -lt 60) { Write-Warning "Quedan $freeGB GB libres en la unidad de destino. El VHDX es dinámico (máx. $DiskGB GB), pero conviene tener margen." }

Write-Step 'Preparando carpetas y LabShare'
$vmDir = Join-Path $VmRoot $VmName
$labShare = Join-Path $VmRoot 'LabShare'
New-Item -ItemType Directory -Force -Path $vmDir, $labShare | Out-Null
foreach ($file in @('2-Preparar-Dentro-VM.ps1','LEEME.txt','opencode.lab.json')) {
  $src = Join-Path $ScriptDir $file
  if (Test-Path $src) { Copy-Item $src (Join-Path $labShare $file) -Force }
}
Write-Host "LabShare (host): $labShare"

Write-Step 'Eligiendo red'
if (-not $SwitchName) {
  $external = Get-VMSwitch -SwitchType External -ErrorAction SilentlyContinue | Select-Object -First 1
  $default = Get-VMSwitch -Name 'Default Switch' -ErrorAction SilentlyContinue
  if ($external) { $SwitchName = $external.Name }
  elseif ($default) { $SwitchName = 'Default Switch' }
  else {
    $any = Get-VMSwitch -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($any) { $SwitchName = $any.Name } else { throw 'No hay ningún switch virtual en Hyper-V. Crea uno externo o activa Default Switch.' }
  }
}
Write-Host "Switch: $SwitchName"

Write-Step "Creando VM $VmName (Gen2, $CpuCount vCPU, $MemoryGB GB, $DiskGB GB dinámico)"
$vhdPath = Join-Path $vmDir "$VmName.vhdx"
New-VM -Name $VmName -Generation 2 -MemoryStartupBytes ($MemoryGB * 1GB) `
  -NewVHDPath $vhdPath -NewVHDSizeBytes ($DiskGB * 1GB) `
  -SwitchName $SwitchName -Path $vmDir | Out-Null
Set-VMProcessor -VMName $VmName -Count $CpuCount
Set-VMMemory -VMName $VmName -DynamicMemoryEnabled $true `
  -MinimumBytes (4GB) -StartupBytes ($MemoryGB * 1GB) -MaximumBytes ($MemoryGB * 1GB)
Set-VM -VMName $VmName -CheckpointType Standard -AutomaticCheckpointsEnabled $false `
  -Notes 'Laboratorio ZeroDeploy: runner self-hosted zerodeploy-lab + OpenCode. No usar para datos personales/empresa.'
Add-VMDvdDrive -VMName $VmName -Path $IsoPath
$dvd = Get-VMDvdDrive -VMName $VmName
Set-VMFirmware -VMName $VmName -EnableSecureBoot On `
  -SecureBootTemplate 'MicrosoftUEFICertificateAuthority' -FirstBootDevice $dvd
Set-VMKeyProtector -VMName $VmName -NewLocalKeyProtector
Enable-VMTPM -VMName $VmName
Enable-VMIntegrationService -VMName $VmName -Name 'Guest Service Interface' -ErrorAction SilentlyContinue
Get-VMIntegrationService -VMName $VmName |
  Where-Object { $_.Name -in @('Heartbeat','Key-Value Pair Exchange','Shutdown','Time Synchronization','VSS') } |
  Enable-VMIntegrationService -ErrorAction SilentlyContinue

Write-Host "VM creada: $VmName" -ForegroundColor Green
Write-Host "Disco: $vhdPath"
Write-Host "LabShare: $labShare"

if ($NoStart) { Write-Host 'No se arranca por -NoStart. Ábrela desde Hyper-V Manager.'; exit 0 }

Write-Step 'Arrancando VM e instalando Windows'
Start-VM -Name $VmName
Start-Process vmconnect.exe -ArgumentList 'localhost', $VmName
Write-Host @'
Instala Windows 11 en la VM (cuenta local de administrador de laboratorio;
no uses tu cuenta personal ni datos de empresa). Cuando veas el escritorio
de Windows dentro de la VM, vuelve a esta ventana.
'@
$answer = Read-Host 'Pulsa Enter cuando el escritorio esté listo para copiar el preparador (o escribe Q para salir)'
if ($answer -match '^[qQ]') {
  Write-Host "VM en marcha. El preparador queda en $labShare; cópialo a la VM y ejecuta 2-Preparar-Dentro-VM.ps1 como administrador."
  exit 0
}

Write-Step 'Copiando preparador dentro de la VM'
$copied = $false
$guestScript = Join-Path $labShare '2-Preparar-Dentro-VM.ps1'
try {
  Copy-VMFile -Name $VmName -SourcePath $guestScript `
    -DestinationPath 'C:\Users\Public\Desktop\2-Preparar-Dentro-VM.ps1' `
    -CreateFullPath -FileSource Host -ErrorAction Stop
  foreach ($file in @('LEEME.txt','opencode.lab.json')) {
    $src = Join-Path $labShare $file
    if (Test-Path $src) {
      Copy-VMFile -Name $VmName -SourcePath $src `
        -DestinationPath "C:\LabBootstrap\$file" -CreateFullPath -FileSource Host -ErrorAction SilentlyContinue
    }
  }
  $copied = $true
  Write-Host 'Copiado al escritorio público de la VM: 2-Preparar-Dentro-VM.ps1' -ForegroundColor Green
} catch {
  Write-Warning "Copy-VMFile no funcionó todavía: $($_.Exception.Message)"
  Write-Host 'Probando PowerShell Direct (pedirá usuario/contraseña de la VM, solo en local)...'
  try {
    $cred = Get-Credential -Message 'Cuenta administradora local de la VM ZeroDeploy-Lab'
    $session = New-PSSession -VMName $VmName -Credential $cred
    Invoke-Command -Session $session -ScriptBlock { New-Item -ItemType Directory -Force -Path 'C:\LabBootstrap' | Out-Null }
    Copy-Item $guestScript -Destination 'C:\Users\Public\Desktop\2-Preparar-Dentro-VM.ps1' -ToSession $session -Force
    Remove-PSSession $session
    $copied = $true
    Write-Host 'Copiado por PowerShell Direct al escritorio público de la VM.' -ForegroundColor Green
  } catch {
    Write-Warning "PowerShell Direct tampoco: $($_.Exception.Message)"
    Write-Host "Copia manual: arrastra 2-Preparar-Dentro-VM.ps1 desde $labShare a la ventana de la VM (sesión mejorada) o usa un pendrive."
  }
}

if ($copied) {
  Write-Step 'Checkpoint inicial'
  Checkpoint-VM -Name $VmName -SnapshotName '01-Windows-instalado' -ErrorAction SilentlyContinue
  Write-Host 'Checkpoint 01-Windows-instalado creado (si Hyper-V lo permitió).'
}

Write-Host @'

Siguiente paso DENTRO de la VM:
 1. Clic derecho en 2-Preparar-Dentro-VM.ps1 (escritorio) -> Ejecutar con PowerShell
    (acepta UAC). Instala Git, .NET 8, PowerShell 7, OpenCode, ADK+WinPE,
    crea usuario lab y clona el repo pidiendo login de GitHub en navegador.
 2. Al final te guiará para registrar el runner con etiqueta zerodeploy-lab.
 3. Cuando GitHub muestre el runner en verde, di a Muse: runner listo.
'@
Read-Host 'Pulsa Enter para cerrar'
