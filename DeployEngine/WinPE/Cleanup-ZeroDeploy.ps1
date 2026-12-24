<#
.SYNOPSIS
    Limpia los archivos temporales tras finalizar ZeroDeploy.UI.exe.
    Solo elimina la particion temporal si fue creada por ShrinkC (etiqueta DEPLOY_STAGE + deploy-meta.json).
    Finalmente programa la eliminacion completa de C:\ZeroDeploy sin dejar rastros.
#>
$ErrorActionPreference = "SilentlyContinue"

# Nunca limpiar si la postinstalacion quedo incompleta (sin red, apps
# pendientes/fallidas o pospuesta): C:\ZeroDeploy contiene la UI que se
# reanuda en el siguiente inicio de sesion. El estado vive en ProgramData.
$statePath = Join-Path $env:ProgramData "ZeroDeploy\postinstall-state.json"
if (-not (Test-Path $statePath)) {
    Write-Host "ZeroDeploy: sin estado de postinstalacion; no se limpia por seguridad."
    exit 2
}
# Drivers pendientes: no borrar script/pack ni su reanudacion.
$driverStatePath = "C:\ZeroDeploy\driver-state.json"
if (Test-Path $driverStatePath) {
    try {
        $driverState = Get-Content $driverStatePath -Raw | ConvertFrom-Json
        if ($driverState.pendingOnline) {
            Write-Host "ZeroDeploy: drivers pendientes de fase online; no se limpia C:\ZeroDeploy."
            exit 2
        }
    } catch {
        Write-Host "ZeroDeploy: estado de drivers ilegible; no se limpia por seguridad."
        exit 2
    }
}
if (Test-Path $statePath) {
    try {
        $state = Get-Content $statePath -Raw | ConvertFrom-Json
        if ($state.status -notin @("complete", "incomplete-skipped")) {
            Write-Host "ZeroDeploy: despliegue incompleto ($($state.status)); no se limpia C:\ZeroDeploy para poder reanudar."
            exit 2
        }
    } catch {
        Write-Host "ZeroDeploy: estado de postinstalacion ilegible; no se limpia por seguridad."
        exit 2
    }
}

$metaPath = "C:\ZeroDeploy\deploy-meta.json"
$stageMode = ""

if (Test-Path $metaPath) {
    $meta = Get-Content $metaPath -Raw | ConvertFrom-Json
    $stageMode = $meta.stageMode
}

if ($stageMode -eq "ShrinkC") {
    $stageVol = Get-Volume -FileSystemLabel "DEPLOY_STAGE" | Select-Object -First 1
    if ($stageVol -and $stageVol.DriveLetter -and $stageVol.DriveLetter -ne 'C') {
        $stageFolder = "$($stageVol.DriveLetter):\_DeployStage"
        # Doble verificacion de seguridad para nunca tocar una particion de datos real
        if (Test-Path (Join-Path $stageFolder "deploy-meta.json")) {
            Remove-Item -Path $stageFolder -Recurse -Force
            $stagePart = Get-Partition -DriveLetter $stageVol.DriveLetter
            if ($stagePart) {
                Remove-Partition -DiskNumber $stagePart.DiskNumber -PartitionNumber $stagePart.PartitionNumber -Confirm:$false
            }
        }
    }
}
# Fuera de ShrinkC no se borra ningun _DeployStage: el del USB conectado
# es del tecnico y borrarlo destruiria el pendrive de despliegue.

# Extender C: solo si ZeroDeploy creo la particion temporal ShrinkC.
# Nunca absorber espacio sin asignar ajeno (otra instalacion, recovery...).
if ($stageMode -eq "ShrinkC") {
    $cPart = Get-Partition -DriveLetter C
    if ($cPart) {
        $supported = Get-PartitionSupportedSize -DiskNumber $cPart.DiskNumber -PartitionNumber $cPart.PartitionNumber
        if ($supported.SizeMax -gt $cPart.Size) {
            Resize-Partition -DriveLetter C -Size $supported.SizeMax
        }
    }
}

# Si ZeroDeploy instalo Chocolatey temporalmente como respaldo en SYSTEM, eliminarlo para dejar el equipo limpio
$chocoRoot = Join-Path $env:ProgramData "chocolatey"
$chocoMarker = Join-Path $chocoRoot ".zerodeploy_installed"
if (Test-Path $chocoMarker) {
    Remove-Item -Path $chocoRoot -Recurse -Force -ErrorAction SilentlyContinue
    [Environment]::SetEnvironmentVariable("ChocolateyInstall", $null, "Machine")
}

# Eliminar C:\ZeroDeploy por completo tras cerrar el proceso actual (sin dejar rastros)
Start-Process -FilePath "cmd.exe" -ArgumentList '/c ping 127.0.0.1 -n 4 >nul & rmdir /s /q "C:\ZeroDeploy"' -WindowStyle Hidden
