<#
.SYNOPSIS
    Limpia bloatware de Windows 11 Pro (Provisioned + AllUsers + Default NTUSER.DAT),
    oculta Noticias/Widgets y oculta Microsoft Store de la barra de tareas sin desinstalarla.
#>
$ErrorActionPreference = "SilentlyContinue"

$bloatPatterns = @(
    "*Xbox*",
    "*LinkedIn*",
    "*WhatsApp*",
    "*Clipchamp*",
    "*BingNews*",
    "*BingWeather*",
    "*Solitaire*",
    "*ZuneVideo*",
    "*ZuneMusic*",
    "*AdobeExpress*",
    "*Spotify*",
    "*TikTok*",
    "*Instagram*",
    "*Facebook*",
    "*Disney*",
    "*OfficeHub*",
    "*SkypeApp*",
    "*Todos*",
    "*YourPhone*",
    "*People*",
    "*QuickAssist*"
)

# 1. Eliminar paquetes aprovisionados y paquetes ya instalados
$provisioned = Get-AppxProvisionedPackage -Online
foreach ($pkg in $provisioned) {
    foreach ($pat in $bloatPatterns) {
        if ($pkg.DisplayName -like $pat) {
            Remove-AppxProvisionedPackage -Online -PackageName $pkg.PackageName | Out-Null
            break
        }
    }
}

$installed = Get-AppxPackage -AllUsers
foreach ($pkg in $installed) {
    foreach ($pat in $bloatPatterns) {
        if ($pkg.Name -like $pat) {
            Remove-AppxPackage -Package $pkg.PackageFullName -AllUsers | Out-Null
            break
        }
    }
}

# 2. Ocultar Microsoft Store de la barra de tareas y desactivar Noticias/Widgets + CloudContent
$explorerPolicy = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Explorer"
if (-not (Test-Path $explorerPolicy)) { New-Item -Path $explorerPolicy -Force | Out-Null }
Set-ItemProperty -Path $explorerPolicy -Name "NoPinningStoreToTaskbar" -Value 1 -Type DWord -Force

$dshPolicy = "HKLM:\SOFTWARE\Policies\Microsoft\Dsh"
if (-not (Test-Path $dshPolicy)) { New-Item -Path $dshPolicy -Force | Out-Null }
Set-ItemProperty -Path $dshPolicy -Name "AllowNewsAndInterests" -Value 0 -Type DWord -Force

$cloudContent = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent"
if (-not (Test-Path $cloudContent)) { New-Item -Path $cloudContent -Force | Out-Null }
Set-ItemProperty -Path $cloudContent -Name "DisableWindowsConsumerFeatures" -Value 1 -Type DWord -Force
Set-ItemProperty -Path $cloudContent -Name "DisableCloudOptimizedContent" -Value 1 -Type DWord -Force
Set-ItemProperty -Path $cloudContent -Name "DisableSoftLanding" -Value 1 -Type DWord -Force

# 3. Bloquear apps promocionales y widgets en el perfil Default (para Windows 11 Pro)
$defaultDat = "C:\Users\Default\NTUSER.DAT"
if (Test-Path $defaultDat) {
    & reg.exe load "HKU\TempDefault" "$defaultDat" | Out-Null
    $cdm = "Registry::HKEY_USERS\TempDefault\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"
    if (-not (Test-Path $cdm)) { New-Item -Path $cdm -Force | Out-Null }
    foreach ($val in @(
        "ContentDeliveryAllowed", "FeatureManagementEnabled", "OemPreInstalledAppsEnabled",
        "PreInstalledAppsEnabled", "PreInstalledAppsEverEnabled", "SilentInstalledAppsEnabled",
        "SoftLandingEnabled", "SubscribedContentEnabled", "SystemPaneSuggestionsEnabled",
        "SubscribedContent-338388Enabled", "SubscribedContent-338389Enabled",
        "SubscribedContent-353694Enabled", "SubscribedContent-353696Enabled"
    )) {
        Set-ItemProperty -Path $cdm -Name $val -Value 0 -Type DWord -Force
    }

    $adv = "Registry::HKEY_USERS\TempDefault\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
    if (-not (Test-Path $adv)) { New-Item -Path $adv -Force | Out-Null }
    Set-ItemProperty -Path $adv -Name "TaskbarDa" -Value 0 -Type DWord -Force
    Set-ItemProperty -Path $adv -Name "TaskbarMn" -Value 0 -Type DWord -Force

    [gc]::Collect()
    Start-Sleep -Seconds 1
    & reg.exe unload "HKU\TempDefault" | Out-Null
}
