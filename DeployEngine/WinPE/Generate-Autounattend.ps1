<#
.SYNOPSIS
    Genera autounattend.xml (ruta v5: Windows Setup) para ZeroDeploy.

.DESCRIPTION
    Ruta v5 preparada, todavia NO activa por defecto: el kit v4 sigue
    aplicando install.esd/wim con DISM desde Apply-ZeroDeployImage.ps1.
    Este script genera el archivo de respuesta completo para que, cuando
    se active el modo Setup, sea Windows Setup quien haga particiones,
    eleccion de edicion, locale, nombre de equipo, usuario local y OOBE,
    y el motor ZeroDeploy solo seleccione, aplique limites, drivers,
    espera de red, reanudacion, logs y gating Pro.

    ATENCION: solo con -IncludeDiskConfiguration -DiskId <confirmado> el
    XML ordena a Windows Setup BORRAR ese disco (WillWipeDisk). Por
    defecto NO hay configuracion de disco. Solo debe
    colocarse como autounattend.xml en la raiz del medio de instalacion
    cuando el tecnico/usuario ya confirmo el borrado en la GUI HTA y el
    uso del USB ya fue reservado. Nunca lo dejes en la raiz de un USB
    generico "por si acaso": Setup lo detecta automaticamente.

    Sin -ProductKey no se escribe clave: Setup usa la clave OEM embebida
    en firmware si existe o la generica de la edicion segun la imagen;
    si la imagen exige clave, Setup la pedira (WillShowUI=OnError).

    Cuenta local: -LocalPasswordMode technician exige -LocalPassword;
    generated/temporary sin -LocalPassword genera una aleatoria unica y
    la avisa por pantalla para guardarla (nunca una clave conocida).
    temporary implica -MustChangePassword. El cambio obligatorio NO lo
    aplica el unattend (no hay elemento para ello): lo aplica
    SetupComplete.cmd como SYSTEM tras OOBE, antes del primer inicio,
    con net user /logonpasswordchg:yes leyendo el estado sin clave
    (-LocalAccountStatePath) o las variables ZeroDeploy-LocalAccount.cmd
    que genera WinPE. Ver README-LOCAL-ACCOUNT.md.

.EXAMPLE
    .\Generate-Autounattend.ps1 -ComputerName TALLER-01 -Edition "Windows 11 Pro" `
        -OutputPath D:\autounattend.xml

.EXAMPLE
    # Plantilla segura sin particiones (solo locale/nombre/usuario/OOBE):
    .\Generate-Autounattend.ps1 -NoDiskConfiguration -OutputPath .\autounattend.xml
#>
[CmdletBinding()]
param(
    [string]$ComputerName = "ZERODEPLOY-PC",
    [string]$Edition = "Windows 11 Pro",
    [string]$Locale = "es-ES",
    [string]$InputLocale = "0c0a:0000040a",
    [string]$TimeZone = "Romance Standard Time",
    [string]$LocalUser = "usuario",
    [ValidateSet("technician", "generated", "temporary",
        "technician-defined", "generated-temporary")]
    [string]$LocalPasswordMode = "generated",
    # Sin clave por defecto: si no se pasa, se genera una aleatoria y se
    # avisa por pantalla para guardarla. Nunca una clave conocida.
    [string]$LocalPassword = "",
    [switch]$MustChangePassword,
    # Estado sin clave (hash PBKDF2 con sal) para SetupComplete.
    [string]$LocalAccountStatePath = "",
    [string]$ProductKey = "",
    [string]$Organization = "ZeroDeploy",
    [int]$DiskId = -1,
    [switch]$IncludeDiskConfiguration,
    [switch]$NoDiskConfiguration,
    [string]$OutputPath = (Join-Path (Get-Location) "autounattend.xml")
)

$ErrorActionPreference = "Stop"

if ($ComputerName -notmatch '^[A-Za-z0-9-]{1,15}$' -or $ComputerName -match '^[0-9]+$') {
    throw "Nombre de equipo no valido: '$ComputerName'. Usa 1-15 letras, numeros o guiones."
}
if ([string]::IsNullOrWhiteSpace($Edition)) { throw "La edicion de Windows no puede estar vacia." }
if ([string]::IsNullOrWhiteSpace($LocalUser) -or $LocalUser.Length -gt 20 -or
    $LocalUser -match '^[. ]+$' -or $LocalUser.EndsWith(".") -or
    $LocalUser -match '[\x00-\x1F\\/\[\]:;|=,+*?<>@"]' -or
    $LocalUser.ToLowerInvariant() -in @("administrator", "administrador", "guest",
        "invitado", "defaultaccount", "wdagutilityaccount", "system", "localsystem",
        "networkservice", "localservice", "everyone", "users",
        "administrators", "administradores", "none", "default")) {
    throw "Usuario local no valido: '$LocalUser'. 1-20 caracteres, sin caracteres prohibidos por Windows, sin terminar en punto y no reservado."
}
if ($LocalPasswordMode -eq "temporary") { $MustChangePassword = $true }
if ($LocalPasswordMode -in @("technician", "technician-defined") -and [string]::IsNullOrEmpty($LocalPassword)) {
    throw "Con -LocalPasswordMode technician hay que pasar -LocalPassword; si no, usa generated o temporary."
}
if (-not [string]::IsNullOrEmpty($LocalPassword) -and
    ($LocalPassword.Length -lt 8 -or $LocalPassword.Length -gt 127 -or
     $LocalPassword.ToLowerInvariant() -in @("change_me", "password", "12345678",
        "usuario", "zerodeploy", "admin123") -or
     $LocalPassword.ToLowerInvariant() -eq $LocalUser.ToLowerInvariant())) {
    throw "La clave local no cumple la politica minima (8-127 caracteres y no conocida ni igual al usuario)."
}
if ($IncludeDiskConfiguration -and $DiskId -lt 0) {
    throw "Con -IncludeDiskConfiguration hay que pasar -DiskId con el disco confirmado por serie en WinPE (nunca asumir disco 0)."
}
if ([string]::IsNullOrWhiteSpace($LocalPassword)) {
    $chars = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789!#%+="
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $bytes = New-Object byte[] 18; $rng.GetBytes($bytes)
        $LocalPassword = "Zd!" + (-join ($bytes | ForEach-Object { $chars[[int]$_ % $chars.Length] }))
    } finally { $rng.Dispose() }
    Write-Warning "Clave local temporal generada para '$LocalUser': $LocalPassword (guardala ahora; no se guarda en ningun log y no se volvera a mostrar)."
}
if ($MustChangePassword -and -not $LocalAccountStatePath) {
    Write-Warning "Cambio obligatorio pedido: SetupComplete.cmd debe aplicar net user $LocalUser /logonpasswordchg:yes tras OOBE. Pasa -LocalAccountStatePath para generar el estado sin clave que lee Set-ZeroDeployLocalAccount.ps1, o deja que WinPE genere ZeroDeploy-LocalAccount.cmd."
}

function ConvertTo-XmlText {
    param([string]$Value)
    return [System.Security.SecurityElement]::Escape([string]$Value)
}

$computerNameXml = ConvertTo-XmlText $ComputerName
$editionXml = ConvertTo-XmlText $Edition
$localeXml = ConvertTo-XmlText $Locale
$inputLocaleXml = ConvertTo-XmlText $InputLocale
$timeZoneXml = ConvertTo-XmlText $TimeZone
$localUserXml = ConvertTo-XmlText $LocalUser
$localPasswordXml = ConvertTo-XmlText $LocalPassword
$organizationXml = ConvertTo-XmlText $Organization

$diskConfigurationXml = ""
$installToXml = ""
if ($IncludeDiskConfiguration -and -not $NoDiskConfiguration) {
    # GPT/UEFI: EFI 300 MB + MSR 16 MB + Windows (resto). Windows Setup
    # crea tambien la particion de recuperacion segun la imagen.
    $diskConfigurationXml = @"
            <DiskConfiguration>
                <Disk wcm:action="add">
                    <DiskID>$DiskId</DiskID>
                    <WillWipeDisk>true</WillWipeDisk>
                    <CreatePartitions>
                        <CreatePartition wcm:action="add">
                            <Order>1</Order>
                            <Type>EFI</Type>
                            <Size>512</Size>
                        </CreatePartition>
                        <CreatePartition wcm:action="add">
                            <Order>2</Order>
                            <Type>MSR</Type>
                            <Size>16</Size>
                        </CreatePartition>
                        <CreatePartition wcm:action="add">
                            <Order>3</Order>
                            <Type>Primary</Type>
                            <Extend>true</Extend>
                        </CreatePartition>
                    </CreatePartitions>
                    <ModifyPartitions>
                        <ModifyPartition wcm:action="add">
                            <Order>1</Order>
                            <PartitionID>1</PartitionID>
                            <Format>FAT32</Format>
                            <Label>System</Label>
                        </ModifyPartition>
                        <ModifyPartition wcm:action="add">
                            <Order>2</Order>
                            <PartitionID>3</PartitionID>
                            <Format>NTFS</Format>
                            <Label>Windows</Label>
                            <Letter>C</Letter>
                        </ModifyPartition>
                    </ModifyPartitions>
                </Disk>
                <WillShowUI>OnError</WillShowUI>
            </DiskConfiguration>
"@
    $installToXml = @"
                    <InstallTo>
                        <DiskID>$DiskId</DiskID>
                        <PartitionID>3</PartitionID>
                    </InstallTo>
"@
}

$productKeyXml = ""
if (-not [string]::IsNullOrWhiteSpace($ProductKey)) {
    $productKeyXml = @"
                <ProductKey>
                    <Key>$(ConvertTo-XmlText $ProductKey.Trim())</Key>
                    <WillShowUI>OnError</WillShowUI>
                </ProductKey>
"@
}

# Componentes reutilizados en specialize/oobeSystem: misma semantica que
# el unattend.xml v4 que hoy copia Apply-ZeroDeployImage.ps1 a Panther.
$internationalCoreXml = @"
        <component name="Microsoft-Windows-International-Core" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
            <InputLocale>$inputLocaleXml</InputLocale>
            <SystemLocale>$localeXml</SystemLocale>
            <UILanguage>$localeXml</UILanguage>
            <UserLocale>$localeXml</UserLocale>
        </component>
"@

$xml = @"
<?xml version="1.0" encoding="utf-8"?>
<!-- Generado por ZeroDeploy Generate-Autounattend.ps1 (ruta v5 Windows Setup).
     NO activo en el flujo v4 DISM. Con DiskConfiguration, Windows Setup
     BORRA el disco $DiskId: colocar solo tras confirmar en la GUI HTA. -->
<unattend xmlns="urn:schemas-microsoft-com:unattend">
    <settings pass="windowsPE">
        <component name="Microsoft-Windows-International-Core-WinPE" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
            <SetupUILanguage>
                <UILanguage>$localeXml</UILanguage>
            </SetupUILanguage>
            <InputLocale>$inputLocaleXml</InputLocale>
            <SystemLocale>$localeXml</SystemLocale>
            <UILanguage>$localeXml</UILanguage>
            <UserLocale>$localeXml</UserLocale>
        </component>
        <component name="Microsoft-Windows-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
$diskConfigurationXml
            <ImageInstall>
                <OSImage>
                    <InstallFrom>
                        <MetaData wcm:action="add">
                            <Key>/IMAGE/NAME</Key>
                            <Value>$editionXml</Value>
                        </MetaData>
                    </InstallFrom>
$installToXml
                    <WillShowUI>OnError</WillShowUI>
                </OSImage>
            </ImageInstall>
            <UserData>
                <AcceptEula>true</AcceptEula>
                <FullName>$organizationXml</FullName>
                <Organization>$organizationXml</Organization>
$productKeyXml
            </UserData>
        </component>
    </settings>
    <settings pass="specialize">
$internationalCoreXml
        <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
            <ComputerName>$computerNameXml</ComputerName>
            <TimeZone>$timeZoneXml</TimeZone>
        </component>
    </settings>
    <settings pass="oobeSystem">
$internationalCoreXml
        <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
            <OOBE>
                <HideEULAPage>true</HideEULAPage>
                <HideLocalAccountScreen>true</HideLocalAccountScreen>
                <HideOEMRegistrationScreen>true</HideOEMRegistrationScreen>
                <HideOnlineAccountScreens>true</HideOnlineAccountScreens>
                <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>
                <ProtectYourPC>3</ProtectYourPC>
                <SkipMachineOOBE>true</SkipMachineOOBE>
                <SkipUserOOBE>true</SkipUserOOBE>
            </OOBE>
            <UserAccounts>
                <LocalAccounts>
                    <LocalAccount wcm:action="add">
                        <Description>Administrador local de despliegue</Description>
                        <DisplayName>$localUserXml</DisplayName>
                        <Group>Administrators</Group>
                        <Name>$localUserXml</Name>
                        <Password>
                            <Value>$localPasswordXml</Value>
                            <PlainText>true</PlainText>
                        </Password>
                    </LocalAccount>
                </LocalAccounts>
            </UserAccounts>
            <AutoLogon>
                <Enabled>true</Enabled>
                <LogonCount>1</LogonCount>
                <Username>$localUserXml</Username>
                <Password>
                    <Value>$localPasswordXml</Value>
                    <PlainText>true</PlainText>
                </Password>
            </AutoLogon>
            <FirstLogonCommands>
                <SynchronousCommand wcm:action="add">
                    <Order>1</Order>
                    <CommandLine>cmd.exe /c if exist "C:\ZeroDeploy\Run-FirstLogon.cmd" call "C:\ZeroDeploy\Run-FirstLogon.cmd"</CommandLine>
                    <Description>ZeroDeploy Post-Install</Description>
                    <RequiresUserInput>false</RequiresUserInput>
                </SynchronousCommand>
            </FirstLogonCommands>
        </component>
    </settings>
</unattend>
"@

# Validar que el XML generado parsea antes de escribirlo.
try { [void][xml]$xml } catch { throw "El autounattend generado no es XML valido: $($_.Exception.Message)" }

$outputDir = Split-Path -Parent $OutputPath
if ($outputDir -and -not (Test-Path $outputDir)) {
    New-Item -ItemType Directory -Path $outputDir -Force | Out-Null
}
Set-Content -Path $OutputPath -Value $xml -Encoding UTF8

if ($LocalAccountStatePath) {
    # Estado auditable sin clave: hash PBKDF2-HMAC-SHA256 con sal.
    $salt = New-Object byte[] 16
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($salt) } finally { $rng.Dispose() }
    $kdf = New-Object System.Security.Cryptography.Rfc2898DeriveBytes(
        $LocalPassword, $salt, 210000,
        [System.Security.Cryptography.HashAlgorithmName]::SHA256)
    try { $hash = $kdf.GetBytes(32) } finally { $kdf.Dispose() }
    $state = [ordered]@{
        schemaVersion = 1
        username = $LocalUser
        passwordMode = $LocalPasswordMode
        mustChangePassword = [bool]$MustChangePassword
        passwordHash = [ordered]@{
            algorithm = "PBKDF2-HMAC-SHA256"
            iterations = 210000
            saltBase64 = [Convert]::ToBase64String($salt)
            hashBase64 = [Convert]::ToBase64String($hash)
        }
        deviceSerialNumber = ""
        computerName = $ComputerName
        usbMode = ""
        profileId = ""
        createdAtUtc = [DateTime]::UtcNow.ToString("o")
        passwordSavedConfirmed = $false
        passwordSavedConfirmedAtUtc = $null
        mustChangeAppliedAtUtc = $null
    }
    $stateDir = Split-Path -Parent $LocalAccountStatePath
    if ($stateDir -and -not (Test-Path $stateDir)) {
        New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
    }
    Set-Content -Path $LocalAccountStatePath `
        -Value ($state | ConvertTo-Json -Depth 6) -Encoding UTF8
    Write-Host "Estado de cuenta local sin clave generado en: $LocalAccountStatePath"
}
$LocalPassword = $null
if (-not $NoDiskConfiguration) {
    Write-Warning "autounattend.xml incluye DiskConfiguration: Windows Setup BORRARA el disco $DiskId si lo detecta en la raiz del medio de instalacion."
}
Write-Host "autounattend.xml generado en: $OutputPath (edicion '$Edition', equipo '$ComputerName', locale '$Locale')"
