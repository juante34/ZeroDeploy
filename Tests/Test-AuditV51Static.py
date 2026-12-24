#!/usr/bin/env python3
"""Regresión auditoría v5.1: casos borde que borraban disco equivocado,
saltaban límites, filtraban secretos o marcaban incompleto como completo.
Solo inspección estática; no ejecuta scripts de despliegue."""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
failures = []

def check(name, condition, detail=""):
    print(("OK  " if condition else "FAIL") + f" {name}" + (f" - {detail}" if detail and not condition else ""))
    if not condition:
        failures.append(name)

def read(rel):
    return (ROOT / rel).read_text(encoding="utf-8-sig")

apply_ps = read("DeployEngine/WinPE/Apply-ZeroDeployImage.ps1")
backup_ps = read("DeployEngine/WinPE/ZeroDeploy-Backup.ps1")
restore_ps = read("DeployEngine/WinPE/Restore-ZeroDeployBackup.ps1")
create_ps = read("DeployEngine/Create-ZeroDeployUSB.ps1")
build_ps = read("DeployEngine/Build-WinPE.ps1")
sync_ps = read("DeployEngine/Sync-ZeroDeployPack.ps1")
drivers_ps = read("DeployEngine/Drivers/Get-ZeroDeployDrivers.ps1")
esd_ps = read("DeployEngine/Get-Win11ESD.ps1")
cleanup_ps = read("DeployEngine/WinPE/Cleanup-ZeroDeploy.ps1")
setup_cmd = read("DeployEngine/WinPE/SetupComplete.cmd")
gen_auto = read("DeployEngine/WinPE/Generate-Autounattend.ps1")
auto_xml = read("DeployEngine/WinPE/autounattend.xml")
hta = read("DeployEngine/WinPE/ZeroDeploy-WinPE.hta")
builder_cs = read("Builder/MainWindow.xaml.cs")
ui_cs = read("MainWindow.xaml.cs")

# Disco destino: nunca "el más grande" en silencio
check("Sin selección por tamaño descendente", "Sort-Object Size -Descending" not in apply_ps)
check("Selector multi-disco con serie", "Elige EXACTAMENTE el que se va a BORRAR" in apply_ps)
check("Proveedor/usuario aborta con ambigüedad", "por seguridad no se adivina el destino" in apply_ps)
check("Revalidación identidad antes de reservar", "El disco destino ha cambiado desde la confirmacion" in apply_ps)
check("Tamaño mínimo destino", "$_.Size -ge 55GB" in apply_ps)

# Modo remoto separado: deploy-meta no salta perfil firmado
check("Remoto solo con allow-remote-mode en boot.wim", "allow-remote-mode.txt" in apply_ps)
check("Sync elimina deploy-meta del pack", 'Remove-Item "$pack\\deploy-meta.json"' in sync_ps)
check("Estado USB renombrado", "usb-deploy-state.json" in apply_ps and "usb-deploy-state.json" in ui_cs)
check("Drivers Auto=Free sin deploy-meta", "Ningun JSON sin" in drivers_ps)

# Preflight antes de reservar uso; reembolso si falla antes del clean
check("Preflight edición exacta fail-closed", "La imagen no contiene la edicion" in apply_ps)
check("Sin índice 1 por defecto", "Usando indice 1 por defecto" not in apply_ps)
check("Preflight antes de Reserve", apply_ps.index("Preflight completo ANTES") < apply_ps.index("Invoke-ZDDeploymentAuthorization -ProfileState"))
check("Reembolso uso antes del clean", "Refund-UsbInstallation" in apply_ps and "refunded-failed-before-disk-clean" in apply_ps)
check("UEFI obligatorio", "Test-UefiFirmware" in apply_ps and "no ha arrancado en modo UEFI" in apply_ps)
check("BitLocker bloqueado confirmación reforzada", "BitLocker BLOQUEADO" in apply_ps)

# Particionado: letras dinámicas verificadas, EFI 512, Recovery/WinRE, BCD
check("Letras libres dinámicas", "Get-FreeDriveLetters" in apply_ps)
check("Sin letras fijas S/W", "assign letter=S" not in apply_ps and "assign letter=W" not in apply_ps)
check("EFI interna 512 MB", "create partition efi size=512" in apply_ps)
check("Recovery GPT + WinRE", "de94bba4-06d1-4d40-a16a-bfd50179d6ac" in apply_ps and "reagentc" in apply_ps)
check("Verificación particiones tras diskpart", "Particiones verificadas" in apply_ps)
check("Fallback EFI interno + BCD verificado", "Arranque UEFI verificado en la ESP interna" in apply_ps)

# Secretos
check("Clave local aleatoria, no CHANGE_ME entregado", "New-RandomLocalPassword" in apply_ps and "Clave local temporal" in apply_ps)
check("SetupComplete borra Panther unattend", "Panther\\unattend.xml" in setup_cmd)
check("ACL restrictivas SetupComplete", "icacls" in setup_cmd and "UsersBackup_Restored" in setup_cmd)
check("PIN solo hash en pack", "emergencyExitPinHash" in sync_ps and "zerodeploy-pin-v1:" in sync_ps)
check("Builder no escribe PIN en claro", "_config.EmergencyExitPin = string.Empty; // en el USB solo el hash" in builder_cs)
check("UI valida hash PIN", "_emergencyPinHash" in ui_cs)
check("Dominio sin contraseña en línea de comandos", "ZD_DOMAIN_PASSWORD" in ui_cs and "pwdB64" not in ui_cs)
check("Clave firma con ACL usuario", "SetAccessRuleProtection" in builder_cs)
check("ADK cadena de firma completa", "X509Chain" in builder_cs)
check("ADK temporal aleatorio", "ZeroDeploy-AdkInstall-" in builder_cs)

# Perfil/contador/backup firmado
check("Contador vinculado fail-closed", "no esta vinculado a este pendrive" in apply_ps)
check("Firma backup verificada en WinPE", "backupSignature" in apply_ps and "UsbBackupVerified" in apply_ps)
check("Política backup solo firmada", "Solo la politica firmada del perfil USB" in backup_ps)
check("Backup sin fallback a otro disco", "no se salvan perfiles de otro disco" in backup_ps)
check("Destino externo excluye pendrive despliegue", "Nunca el propio pendrive de despliegue" in backup_ps)
check("Restore anti path-traversal", "Ruta no segura en el manifiesto" in restore_ps)
check("Restore verifica hash manifiesto", "manifest.sha256" in backup_ps)
check("Logo dentro de PostInstall", "Solo logos dentro de PostInstall" in apply_ps)
check("HTA sin eval", "eval(" not in hta and "JSON.parse" in hta)

# Creación USB
check("Create preflight tamaños", "Preflight de tamanos ANTES de limpiar" in create_ps)
check("Create serie esperada", "ExpectedDiskSerial" in create_ps and "ExpectedDiskSerial" in builder_cs)
check("Create revalida antes de clean", "Revalidacion final de identidad justo antes de clean" in create_ps)
check("Create ESP obligatorio", "USB no dado por bueno" in create_ps)
check("Builder no autoselecciona con varios USB", "_usbDrives.Count == 1" in builder_cs)
check("Builder muestra serie pendrive", "SerialNumber" in builder_cs)
check("WinPE stale incluye backup/drivers", "ZeroDeploy-Backup.ps1" in builder_cs and "Get-ZeroDeployDrivers.ps1" in builder_cs)
check("Build-WinPE SecureStartup obligatorio", '"WinPE-SecureStartup.cab"; Required = $true' in build_ps)
check("Build-WinPE temporal aleatorio", "ZeroDeploy_WinPEBuild-" in build_ps)
check("Build-WinPE drivers fallo duro", "no se genera un boot.wim a medias" in build_ps)

# Drivers/ESD
check("Drivers allowlist HTTPS fabricante", "Test-AllowedDriverUrl" in drivers_ps)
check("Drivers sin hash fail-closed", "pack descartado por seguridad" in drivers_ps)
check("Drivers EXE/MSI firma fabricante", "Test-VendorSignature" in drivers_ps)
check("Drivers XML sin DTD", "DtdProcessing]::Prohibit" in drivers_ps)
check("Drivers zip-slip", "Entrada ZIP fuera de destino" in drivers_ps)
check("ESD solo Microsoft HTTPS", "apunta fuera de Microsoft" in esd_ps)
check("ESD descarga atómica .part + SHA1", ".part" in esd_ps and "SHA1 verificado" in esd_ps)

# Cleanup/autounattend/UI
check("Cleanup no borra _DeployStage USB", "no se borra ningun _DeployStage" in cleanup_ps)
check("Cleanup extender C solo ShrinkC", cleanup_ps.count('stageMode -eq "ShrinkC"') >= 2)
check("Autounattend seguro por defecto", "IncludeDiskConfiguration" in gen_auto and "nunca asumir disco 0" in gen_auto)
check("Plantilla autounattend sin DiskConfiguration", "<DiskConfiguration>" not in auto_xml and "<WillWipeDisk>" not in auto_xml)
check("Generador sin clave conocida", 'LocalPassword = ""' in gen_auto)
check("Cero apps completo explícito", "COMPLETO sin apps" in ui_cs)
check("Perfil importado validado", "ValidateImportedProfile" in builder_cs)

# Segunda pasada (informes seguridad/drivers)
install_cs = read("Services/InstallEngine.cs")
app_cs = read("App.xaml.cs")
first_logon = read("DeployEngine/WinPE/Run-FirstLogon.cmd")
check("Manifiesto pack firmado Builder+WinPE", "WriteSignedPackManifest" in builder_cs and "Assert-PackManifest" in apply_ps)
check("Sin ejecutables extra fuera de manifiesto", "Archivo ejecutable no firmado" in apply_ps)
check("Catálogo Free cerrado en 3 capas", "FreeCatalog" in read("Builder/Models/BuilderModels.cs") and "freeCatalog" in sync_ps and "freeCatalog" in apply_ps)
check("Winget/Choco ID validado y entrecomillado", "wingetId no valido" in install_cs and "chocoId no valido" in install_cs)
check("Sin ignore-checksums ni IEX Chocolatey", "ignore-checksums" not in install_cs and "DownloadString" not in install_cs)
check("Instalador local confinado", "Ruta local fuera del paquete rechazada" in install_cs)
check("Cancelar mata árbol de proceso", "arbol de proceso detenido" in install_cs)
check("Segunda instancia código 3", "Shutdown(3)" in app_cs)
check("FirstLogon sin UI = incompleto", "falta ZeroDeploy.UI.exe" in first_logon)
check("Cleanup sin estado bloquea", "sin estado de postinstalacion" in cleanup_ps)
check("Cleanup bloquea drivers pendientes", "drivers pendientes de fase online" in cleanup_ps)
check("UI modo fail-closed", '_mode = "enduser"' in ui_cs)
check("Completo exige drivers no pendientes", "driversPending" in ui_cs)
check("Build-WinPE atómico validado", "boot.wim incompleto" in build_ps and "Move-Item -Path $targetWim" in build_ps)
check("Robocopy PostInstall verificado", "Fase 1 NO completa" in apply_ps)
check("Destino externo confinado USB", "no es un disco USB distinto" in apply_ps)
check("ExtraPaths solo taller con denylist", "System32\\\\config" in apply_ps or "NTUSER" in apply_ps)
check("KDF backup con límites", "Parametros de cifrado del backup fuera de rango" in backup_ps)
check("ProfileId importado siempre nuevo", "ID siempre nuevo" in builder_cs)
check("Confirmaciones destructivas defecto No", "MessageBoxResult.No" in builder_cs and "MessageBoxResult.No" in ui_cs)

if failures:
    print(f"\n{len(failures)} pruebas fallidas")
    sys.exit(1)
print("\nTodas las pruebas de regresión v5.1 OK")
