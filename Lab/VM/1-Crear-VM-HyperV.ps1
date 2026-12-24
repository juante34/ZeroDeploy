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

Write-Step 'ISO oficial de Windows 11 (descarga automática)'
# Descarga automática desde el conector oficial de Microsoft que usa su
# página software-download (mismo flujo público que documenta Fido; código
# propio, sin copiar Fido). La ISO se cachea en C:\Lab\ISO y la descarga
# se reanuda con curl --continue-at. Solo si Microsoft bloquea el flujo
# se pide elegir una ISO manual.
$IsoCacheDir = 'C:\Lab\ISO'
New-Item -ItemType Directory -Force -Path $IsoCacheDir | Out-Null

function Get-MicrosoftIsoLink {
  $ua = 'Mozilla/5.0 (Windows NT 10.0; Microsoft Windows 10.0.26100; en-US) PowerShell/7.5.0'
  $profile = '606624d44113'
  $orgId = 'y6jn8c31'
  $instanceId = '560dc9f3-1aa5-4a2f-b63c-9e18f8d0e175'
  $referer = 'https://www.microsoft.com/software-download/windows11'
  # IDs de edición multi-edición x64 conocidos, de más nuevo a más viejo.
  # Si Microsoft rota el catálogo, se prueba el siguiente.
  $editionIds = @(3813, 3321, 3262)
  $lastError = $null
  foreach ($editionId in $editionIds) {
    foreach ($attempt in 1..3) {
      try {
        $session = [guid]::NewGuid().ToString()
        $webSession = New-Object Microsoft.PowerShell.Commands.WebRequestSession
        $common = @{ UserAgent = $ua; WebSession = $webSession; UseBasicParsing = $true; TimeoutSec = 60 }
        try {
          Invoke-WebRequest @common -MaximumRedirection 0 -ErrorAction SilentlyContinue `
            -Uri "https://vlscppe.microsoft.com/tags?org_id=$orgId&session_id=$session" | Out-Null
        } catch { }
        $mdtJs = (Invoke-WebRequest @common `
          -Uri "https://ov-df.microsoft.com/mdt.js?instanceId=$instanceId&PageId=si&session_id=$session").Content
        if ($mdtJs -notmatch '[?&]w=([A-F0-9]+)') { throw 'ov-df sin parámetro w' }
        $w = $Matches[1]
        if ($mdtJs -notmatch 'rticks="?\+?(\d+)') { throw 'ov-df sin rticks' }
        $rticks = $Matches[1]
        $mdt = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        try {
          Invoke-WebRequest @common -MaximumRedirection 0 -ErrorAction SilentlyContinue `
            -Uri "https://ov-df.microsoft.com/?session_id=$session&CustomerId=$instanceId&PageId=si&w=$w&mdt=$mdt&rticks=$rticks" | Out-Null
        } catch { }
        $api = 'https://www.microsoft.com/software-download-connector/api'
        $headers = @{ Referer = $referer }
        $skuUrl = "$api/getskuinformationbyproductedition?profile=$profile&productEditionId=$editionId&SKU=undefined&friendlyFileName=undefined&Locale=en-US&sessionID=$session"
        $skuData = Invoke-RestMethod @common -Headers $headers -Uri $skuUrl
        if ($skuData.Errors) { throw "Conector Microsoft: $($skuData.Errors[0].Value)" }
        $sku = $skuData.Skus | Where-Object { $_.Language -eq 'Spanish' } | Select-Object -First 1
        if (-not $sku) { $sku = $skuData.Skus | Where-Object { $_.Language -like 'Spanish*' } | Select-Object -First 1 }
        if (-not $sku) { throw "Sin SKU en español para edición $editionId" }
        $linkUrl = "$api/GetProductDownloadLinksBySku?profile=$profile&productEditionId=undefined&SKU=$($sku.Id)&friendlyFileName=undefined&Locale=en-US&sessionID=$session"
        $linkData = Invoke-RestMethod @common -Headers $headers -Uri $linkUrl
        if ($linkData.Errors) { throw "Conector Microsoft: $($linkData.Errors[0].Value)" }
        # DownloadType 1 = x64
        $option = $linkData.ProductDownloadOptions | Where-Object { $_.DownloadType -eq 1 } | Select-Object -First 1
        if (-not $option -or -not $option.Uri) { throw "Sin enlace x64 para edición $editionId" }
        $uri = [uri]$option.Uri
        if ($uri.Scheme -ne 'https' -or $uri.Host -notlike '*.microsoft.com') {
          throw "Enlace fuera de Microsoft: $($uri.Host)"
        }
        $hash = $null
        foreach ($prop in @('Sha256','SHA256','Hash','Sha1','SHA1')) {
          if ($option.PSObject.Properties.Name -contains $prop -and $option.$prop) { $hash = $option.$prop; break }
        }
        return [pscustomobject]@{
          Url = $option.Uri
          FileName = [IO.Path]::GetFileName($uri.AbsolutePath)
          EditionId = $editionId
          ExpectedHash = $hash
        }
      } catch {
        $lastError = $_
        Write-Warning "Intento $attempt edición $editionId falló: $($_.Exception.Message)"
        Start-Sleep -Seconds (5 * $attempt)
      }
    }
  }
  throw "Microsoft no entregó enlace ISO automático. Último error: $($lastError.Exception.Message)"
}

function Save-MicrosoftIso {
  param([Parameter(Mandatory)]$Link)
  $dest = Join-Path $IsoCacheDir $Link.FileName
  $part = "$dest.part"
  if ((Test-Path $dest) -and (Get-Item $dest).Length -gt 3GB) {
    Write-Host "ISO ya en caché: $dest"
    return $dest
  }
  $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
  if (-not $curl) { throw 'curl.exe no disponible para descargar/reanudar la ISO.' }
  # Tamaño esperado por HEAD si el CDN lo ofrece.
  $expectedSize = $null
  try {
    $head = & curl.exe -sI -L --max-redirs 5 $Link.Url
    $lengths = $head | Select-String -Pattern '^Content-Length:\s*(\d+)' |
      ForEach-Object { [int64]$_.Matches[0].Groups[1].Value }
    if ($lengths) { $expectedSize = ($lengths | Measure-Object -Maximum).Maximum }
  } catch { }
  if ($expectedSize) { Write-Host ("Tamaño ISO: {0:N2} GB" -f ($expectedSize / 1GB)) }
  Write-Host "Descargando ISO oficial a $part (reanudable)..."
  & curl.exe --location --fail --continue-at - --retry 5 --retry-delay 10 `
    --progress-bar --output $part $Link.Url
  if ($LASTEXITCODE -ne 0) { throw "curl terminó con código $LASTEXITCODE. El parcial queda en $part para reanudar." }
  $size = (Get-Item $part).Length
  if ($size -lt 3GB) { throw "ISO descargada demasiado pequeña ($size bytes)." }
  if ($expectedSize -and $size -ne $expectedSize) {
    throw "Tamaño ISO no coincide: $size frente a $expectedSize. Parcial conservado para reanudar."
  }
  if ($Link.ExpectedHash) {
    $algo = if ($Link.ExpectedHash.Length -ge 64) { 'SHA256' } else { 'SHA1' }
    $actual = (Get-FileHash $part -Algorithm $algo).Hash
    if ($actual -ine $Link.ExpectedHash) { throw "Hash $algo de la ISO no coincide. No se usa." }
    Write-Host "Hash $algo verificado contra el conector Microsoft." -ForegroundColor Green
  }
  Move-Item $part $dest -Force
  $sha256 = (Get-FileHash $dest -Algorithm SHA256).Hash
  Set-Content -Path "$dest.sha256" -Value "$sha256  $($Link.FileName)" -Encoding ascii
  Write-Host "ISO descargada y cacheada: $dest" -ForegroundColor Green
  Write-Host "SHA256 local: $sha256"
  return $dest
}

if (-not $IsoPath -or -not (Test-Path $IsoPath)) {
  $cached = Get-ChildItem $IsoCacheDir -Filter '*.iso' -ErrorAction SilentlyContinue |
    Where-Object { $_.Length -gt 3GB } | Sort-Object LastWriteTime -Descending |
    Select-Object -First 1
  if ($cached) {
    $IsoPath = $cached.FullName
    Write-Host "ISO en caché: $IsoPath"
  }
}
if (-not $IsoPath -or -not (Test-Path $IsoPath)) {
  try {
    $link = Get-MicrosoftIsoLink
    Write-Host "Enlace oficial Microsoft obtenido (edición $($link.EditionId)): $($link.FileName)"
    $IsoPath = Save-MicrosoftIso -Link $link
  } catch {
    Write-Warning "Descarga automática ISO falló: $($_.Exception.Message)"
    Write-Host 'Fallback manual: se abre la página oficial de Microsoft y el selector de ISO.'
    Start-Process 'https://www.microsoft.com/es-es/software-download/windows11'
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title = 'Selecciona la ISO oficial de Windows 11'
    $dialog.Filter = 'ISO (*.iso)|*.iso'
    $dialog.InitialDirectory = $IsoCacheDir
    if ($dialog.ShowDialog() -ne 'OK') {
      throw "Sin ISO no se puede crear la VM. Reintenta más tarde: la descarga automática puede estar limitada temporalmente por Microsoft."
    }
    $IsoPath = $dialog.FileName
  }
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
