<#
.SYNOPSIS
  Sonda ESD no destructiva: HEAD + Range de 1 KB contra la URL del catalogo.
  No descarga la imagen completa ni toca discos.
.DESCRIPTION
  La URL se pasa con -EsdUrl o variable ZERODEPLOY_ESD_PROBE_URL. Debe salir
  del catalogo OSDCloud que usa Get-Win11ESD.ps1. Recuerda la leccion v5.2.6:
  el CDN de entrega Microsoft sirve la ESD por HTTP en dl.delivery.mp.microsoft.com
  y NO por HTTPS; la integridad la da el SHA256/tamano del catalogo (HTTPS).
  Sin URL, el script lo dice y sale 2 (no inventa una URL caducada).
#>
[CmdletBinding()]
param(
  [string]$EsdUrl = $env:ZERODEPLOY_ESD_PROBE_URL,
  [string]$LogDir = 'artifacts/lab-logs'
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$log = Join-Path $LogDir 'esd-probe.log'
function Say($m) { Write-Host $m; Add-Content -Path $log -Value $m -Encoding UTF8 }
Set-Content -Path $log -Value "ESD probe $(Get-Date -Format o)" -Encoding UTF8

if (-not $EsdUrl) {
  Say 'Sin URL de sonda: define ZERODEPLOY_ESD_PROBE_URL o pasa -EsdUrl con la URL vigente del catalogo.'
  exit 2
}
$uri = [Uri]$EsdUrl
$allowed = @('dl.delivery.mp.microsoft.com','delivery.mp.microsoft.com')
if ($uri.Host -notin $allowed -and -not $uri.Host.EndsWith('.microsoft.com')) {
  Say "Host no permitido: $($uri.Host)"
  exit 2
}
Say "Host: $($uri.Host)  Esquema: $($uri.Scheme)"
$curl = (Get-Command curl.exe -ErrorAction Stop).Source
Say 'HEAD...'
& $curl --head --location --max-redirs 5 --connect-timeout 20 --max-time 60 $EsdUrl 2>&1 | ForEach-Object { Say $_ }
if ($LASTEXITCODE -ne 0) { Say "curl HEAD codigo $LASTEXITCODE"; exit 1 }
Say 'Range 0-1023...'
$tmp = Join-Path $env:TEMP "zerodeploy-esd-probe-$([guid]::NewGuid().ToString('N')).bin"
try {
  & $curl --location --max-redirs 5 --range 0-1023 --connect-timeout 20 --max-time 60 --output $tmp $EsdUrl 2>&1 | ForEach-Object { Say $_ }
  if ($LASTEXITCODE -ne 0) { Say "curl Range codigo $LASTEXITCODE"; exit 1 }
  $size = (Get-Item $tmp).Length
  Say "Bytes recibidos en Range: $size"
  if ($size -le 0) { exit 1 }
} finally { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
Say 'Sonda ESD OK (HEAD + Range).'
exit 0
