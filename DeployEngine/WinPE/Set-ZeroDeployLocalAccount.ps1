<#
.SYNOPSIS
    Postinstall (SetupComplete, como SYSTEM): aplica el cambio obligatorio
    de clave de la cuenta local creada por ZeroDeploy y lo registra.

.DESCRIPTION
    Lee C:\ProgramData\ZeroDeploy\local-account-state.json, escrito por
    WinPE sin la clave (usuario, modo, hash PBKDF2 con sal, serie, fecha).
    Si mustChangePassword es true ejecuta:
        net user <usuario> /logonpasswordchg:yes
    SetupComplete se ejecuta tras OOBE y antes del primer inicio de
    sesion, asi que Windows exige la clave nueva en ese primer inicio
    (el AutoLogon de un solo uso queda interrumpido por el cambio).
    Registra mustChangeAppliedAtUtc en el estado. Nunca lee, pide ni
    registra la clave. Codigo de salida 2 si falta el estado o el usuario
    no es valido, para que SetupComplete.cmd aplique su respaldo con las
    variables ZeroDeploy-LocalAccount.cmd generadas por WinPE.
#>
[CmdletBinding()]
param(
    [string]$StatePath = "C:\ProgramData\ZeroDeploy\local-account-state.json"
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path $StatePath)) {
    Write-Host "ZeroDeploy: sin estado de cuenta local en $StatePath."
    exit 2
}
try {
    $state = Get-Content $StatePath -Raw | ConvertFrom-Json
} catch {
    Write-Host "ZeroDeploy: estado de cuenta local ilegible."
    exit 2
}

$username = ([string]$state.username).Trim()
$reserved = @("administrator", "administrador", "guest", "invitado",
    "defaultaccount", "wdagutilityaccount", "system", "localsystem",
    "networkservice", "localservice", "everyone", "users",
    "administrators", "administradores", "none", "default")
if ([string]::IsNullOrWhiteSpace($username) -or $username.Length -gt 20 -or
    $username -match '^[. ]+$' -or $username.EndsWith(".") -or
    $username -match '[\x00-\x1F\\/\[\]:;|=,+*?<>@"]' -or
    $reserved -contains $username.ToLowerInvariant()) {
    Write-Host "ZeroDeploy: usuario local del estado no valido."
    exit 2
}

$appliedAt = [DateTime]::UtcNow.ToString("o")
if ([bool]$state.mustChangePassword) {
    & net.exe user $username /logonpasswordchg:yes | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "ZeroDeploy: net user /logonpasswordchg:yes fallo para '$username' (codigo $LASTEXITCODE)."
        exit 2
    }
    $state | Add-Member -NotePropertyName mustChangeAppliedAtUtc `
        -NotePropertyValue $appliedAt -Force
    Write-Host "ZeroDeploy: cambio obligatorio de clave activado para '$username' en el primer inicio de sesion."
} else {
    $state | Add-Member -NotePropertyName mustChangeCheckedAtUtc `
        -NotePropertyValue $appliedAt -Force
    Write-Host "ZeroDeploy: la cuenta local '$username' no requiere cambio de clave al primer inicio."
}

# ACL restrictivas con el usuario real (unicode seguro desde el JSON;
# el respaldo .cmd de SetupComplete solo cubre paquetes sin este script).
foreach ($acl in @(
    @{ Path = "C:\UsersBackup_Restored"; Grant = "${username}:(OI)(CI)M" },
    @{ Path = "C:\ZeroDeploy"; Grant = "${username}:(OI)(CI)RX" },
    @{ Path = "C:\ProgramData\ZeroDeploy"; Grant = "${username}:(OI)(CI)M" })) {
    if (Test-Path $acl.Path) {
        & icacls.exe $acl.Path /inheritance:r /grant:r `
            "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" $acl.Grant |
            Out-Null
    }
}

try {
    Set-Content -Path $StatePath -Value ($state | ConvertTo-Json -Depth 6) -Encoding UTF8
    # Copia en C:\ZeroDeploy si aun existe (la limpia la postinstalacion).
    $copyPath = "C:\ZeroDeploy\local-account-state.json"
    if (Test-Path "C:\ZeroDeploy") {
        Copy-Item -Path $StatePath -Destination $copyPath -Force
    }
} catch {
    # El cambio ya quedo aplicado en la cuenta; no bloquear SetupComplete.
    Write-Host "ZeroDeploy: aviso, no se pudo actualizar el estado de cuenta local: $($_.Exception.Message)"
}
exit 0
