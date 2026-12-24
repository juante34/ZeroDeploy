<#
.SYNOPSIS
    Muestra un Toast corporativo persistente (scenario="reminder") en la sesion del usuario
    desde contexto SYSTEM sin mostrar ninguna ventana negra de CMD/PowerShell (via wscript.exe).
#>
[CmdletBinding()]
param(
    [string]$Departamento = "Dpto. Sistemas, Infraestructuras y Seguridad",
    [string]$Titulo       = "Aviso del Sistema",
    [string]$Cuerpo       = "",
    [string]$Importante   = "",
    [string]$TextoBoton   = "Entendido",
    [string]$AvatarPath   = "",
    [string]$HeroPath     = ""
)

function Esc([string]$Texto) { [System.Security.SecurityElement]::Escape($Texto) }

$LoggedOnUser = (Get-CimInstance -ClassName Win32_ComputerSystem).UserName
if (-not $LoggedOnUser) {
    Write-Output "INFO: No hay usuario interactivo logueado para mostrar aviso."
    exit 0
}

$PublicAssetsDir = "C:\Users\Public\IT_Avisos"
if (-not (Test-Path $PublicAssetsDir)) {
    New-Item -ItemType Directory -Force -Path $PublicAssetsDir | Out-Null
    (Get-Item $PublicAssetsDir).Attributes = 'Hidden'
}

$LogoXmlTag = ""
if ($AvatarPath -and (Test-Path $AvatarPath)) {
    $dstLogo = Join-Path $PublicAssetsDir ("logo" + [IO.Path]::GetExtension($AvatarPath))
    Copy-Item -Path $AvatarPath -Destination $dstLogo -Force
    $LogoXmlTag = "<image placement=`"appLogoOverride`" hint-crop=`"circle`" src=`"file:///$($dstLogo -replace '\\', '/')`"/>"
}

$HeroXmlTag = ""
if ($HeroPath -and (Test-Path $HeroPath)) {
    $dstHero = Join-Path $PublicAssetsDir ("hero" + [IO.Path]::GetExtension($HeroPath))
    Copy-Item -Path $HeroPath -Destination $dstHero -Force
    $HeroXmlTag = "<image placement=`"hero`" src=`"file:///$($dstHero -replace '\\', '/')`"/>"
}

$GrupoImportanteXml = ""
if (-not [string]::IsNullOrWhiteSpace($Importante)) {
    $GrupoImportanteXml = "<group><subgroup><text hint-style=`"body`" hint-wrap=`"true`">$(Esc $Importante)</text></subgroup></group>"
}

[xml]$Toast = @"
<toast scenario="reminder" useButtonStyle="true">
  <visual>
    <binding template="ToastGeneric">
      <text>__SALUDO__</text>
      <text placement="attribution">$(Esc $Departamento)</text>
      $LogoXmlTag
      <group><subgroup><text hint-style="title" hint-wrap="true">$(Esc $Titulo)</text></subgroup></group>
      <group><subgroup><text hint-style="body" hint-wrap="true">$(Esc $Cuerpo)</text></subgroup></group>
      $GrupoImportanteXml
      $HeroXmlTag
    </binding>
  </visual>
  <actions>
    <action activationType="system" arguments="dismiss" content="$(Esc $TextoBoton)"/>
  </actions>
</toast>
"@

$Base64Xml = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($Toast.OuterXml))
$RandomId = Get-Random
$ToastScriptPath = "$PublicAssetsDir\ShowToast_$RandomId.ps1"
$VbsPath = "$PublicAssetsDir\LaunchToast_$RandomId.vbs"

$ToastCode = @'
$App = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'

function Obtener-Nombre {
    try {
        Add-Type -AssemblyName System.DirectoryServices.AccountManagement
        $Ctx = [System.DirectoryServices.AccountManagement.PrincipalContext]::new(
            [System.DirectoryServices.AccountManagement.ContextType]::Domain,
            [System.DirectoryServices.ActiveDirectory.Domain]::GetCurrentDomain())
        $GivenName = ([System.DirectoryServices.AccountManagement.Principal]::FindByIdentity(
            $Ctx, [System.DirectoryServices.AccountManagement.IdentityType]::SamAccountName,
            [Environment]::UserName)).GivenName
        $Ctx.Dispose()
        if (-not [string]::IsNullOrEmpty($GivenName)) { return $GivenName }
    } catch { }
    $Display = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\LogonUI' -ErrorAction SilentlyContinue).LastLoggedOnDisplayName
    if (-not [string]::IsNullOrEmpty($Display)) { return $Display.Split(' ')[0] }
    return ''
}

try {
    $AppRegPath = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Notifications\Settings\$App"
    if (-not (Test-Path -LiteralPath $AppRegPath)) { New-Item -Path $AppRegPath -Force | Out-Null }
    Set-ItemProperty -LiteralPath $AppRegPath -Name 'Enabled'            -Value 1 -Type DWord -Force
    Set-ItemProperty -LiteralPath $AppRegPath -Name 'ShowInActionCenter' -Value 1 -Type DWord -Force

    $Hour = (Get-Date).Hour
    if     ($Hour -lt 15) { $Horario = 'Buenos días' }
    elseif ($Hour -lt 20) { $Horario = 'Buenas tardes' }
    else                  { $Horario = 'Buenas noches' }
    $Saludo = [System.Security.SecurityElement]::Escape(("$Horario " + (Obtener-Nombre)).Trim())

    $XmlString = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__BASE64__'))
    $XmlString = $XmlString.Replace('__SALUDO__', $Saludo)

    [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
    [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null

    $ToastXml = New-Object -TypeName Windows.Data.Xml.Dom.XmlDocument
    $ToastXml.LoadXml($XmlString)
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($App).Show($ToastXml)
} catch {
    $_.Exception.Message | Out-File -FilePath 'C:\Users\Public\IT_Avisos\toast_error.log' -Encoding UTF8
} finally {
    Start-Sleep -Seconds 2
    Remove-Item -LiteralPath $PSCommandPath -Force -ErrorAction SilentlyContinue
}
'@

$ToastCode = $ToastCode.Replace('__BASE64__', $Base64Xml)
Out-File -FilePath $ToastScriptPath -InputObject $ToastCode -Encoding UTF8 -Force

# Lanzador VBS oculto (0 = SW_HIDE): elimina por completo la pantalla negra de PowerShell/CMD
$VbsContent = "CreateObject(""WScript.Shell"").Run ""powershell.exe -NoProfile -ExecutionPolicy Bypass -File """"$ToastScriptPath"""" "", 0, False"
Out-File -FilePath $VbsPath -InputObject $VbsContent -Encoding ASCII -Force

# Limpiar tareas antiguas por si quedo alguna pendiente
Get-ScheduledTask -TaskName "RMM_Toast_*" -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false -ErrorAction SilentlyContinue

$TaskName  = "RMM_Toast_$RandomId"
$Action    = New-ScheduledTaskAction -Execute "wscript.exe" -Argument "`"$VbsPath`""
$Principal = New-ScheduledTaskPrincipal -UserId $LoggedOnUser -LogonType Interactive

Register-ScheduledTask -TaskName $TaskName -Action $Action -Principal $Principal -Force | Out-Null
Start-ScheduledTask -TaskName $TaskName
Start-Sleep -Seconds 5
Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
Remove-Item -Path $VbsPath -Force -ErrorAction SilentlyContinue
