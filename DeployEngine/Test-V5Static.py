#!/usr/bin/env python3
"""Pruebas estaticas v5: autounattend, drivers OEM, limites, backup y separacion RMM.

No ejecuta PowerShell ni despliegues: solo lee archivos de DeployEngine.
"""
import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent
failures = []


def check(name, condition, detail=""):
    print(("OK  " if condition else "FAIL") + f" {name}" + (f" - {detail}" if detail and not condition else ""))
    if not condition:
        failures.append(name)


def read(rel):
    return (ROOT / rel).read_text(encoding="utf-8-sig")


apply_ps = read("WinPE/Apply-ZeroDeployImage.ps1")
hta = read("WinPE/ZeroDeploy-WinPE.hta")
gen_ps = read("WinPE/Generate-Autounattend.ps1")
drivers_ps = read("Drivers/Get-ZeroDeployDrivers.ps1")
sync_ps = read("Sync-ZeroDeployPack.ps1")
build_ps = read("Build-WinPE.ps1")
setup_complete = read("WinPE/SetupComplete.cmd")
stage_ps = (ROOT.parent / "Fase2-Datto-RMM/DeployEngine-RMM/Stage-ZeroDeploy.ps1").read_text(encoding="utf-8", errors="ignore")
arch = read("README-ARQUITECTURA-V5.md")
backup_ps = read("WinPE/ZeroDeploy-Backup.ps1")
restore_ps = read("WinPE/Restore-ZeroDeployBackup.ps1")
first_logon = read("WinPE/Run-FirstLogon.cmd")
licensing_ps = read("WinPE/ZeroDeploy-Licensing.ps1")
local_account_ps = read("WinPE/Set-ZeroDeployLocalAccount.ps1")
local_account_readme = read("WinPE/README-LOCAL-ACCOUNT.md")
unattend_xml = read("WinPE/unattend.xml")
backup_readme = read("README-BACKUP-V5.md")
drivers_readme = read("Drivers/README.md")

# --- autounattend: plantilla valida y completa ---
tree = ET.parse(ROOT / "WinPE/autounattend.xml")
ns = {"u": "urn:schemas-microsoft-com:unattend"}
passes = [s.get("pass") for s in tree.getroot().findall("u:settings", ns)]
check("autounattend pases windowsPE/specialize/oobeSystem",
      passes == ["windowsPE", "specialize", "oobeSystem"], str(passes))
auto_text = read("WinPE/autounattend.xml")
# v5.1: plantilla segura sin DiskConfiguration (no borra disco 0).
for text in ["SIN DiskConfiguration",
             "/IMAGE/NAME", "Windows 11 Pro", "ComputerName", "ZERODEPLOY-PC",
             "es-ES", "Romance Standard Time", "LocalAccount", "AutoLogon",
             "HideOnlineAccountScreens", "Run-FirstLogon.cmd", "AcceptEula"]:
    check(f"autounattend contiene {text}", text in auto_text)
for text in ["IncludeDiskConfiguration", "WillWipeDisk", "SecurityElement]::Escape",
             "[xml]$xml", "deploymentMode"]:
    check(f"generador/flag contiene {text}", text in gen_ps or text in apply_ps)
check("flag setup no rompe DISM v4",
      "aun no esta activo" in apply_ps and "dism.exe /Apply-Image" in apply_ps)

# --- Drivers OEM ---
for url in ["downloads.dell.com/catalog/DriverPackCatalog.cab",
            "ftp.hp.com/pub/caps-softpaq/cmit/HPClientDriverPackCatalog.cab",
            "download.lenovo.com/cdrt/td/catalogv2.xml"]:
    check(f"catalogo oficial {url}", url in drivers_ps)
for text in ["Win32_ComputerSystem", "Win32_BaseBoard", "MS_SystemInformation",
             "MachineType", "Test-PackHash", "Get-FileHash", "expand.exe",
             "/Add-Driver", "pnputil.exe /add-driver", "Microsoft.Update.Session",
             "Type='Driver'", "RunOnce", "driver-state.json", "surface-catalog.json",
             "Plan Free: sin catalogo OEM", "exit 0", "Fallo suave"]:
    check(f"drivers contiene {text}", text in drivers_ps)
check("drivers no aborta (sin throw en el flujo principal de salida)",
      'InvocationName -ne "&"' in drivers_ps)
check("sin marca/codigo de terceros en drivers",
      not re.search(r"(?i)osdcloud|osdeploy", drivers_ps + drivers_readme))
surface_example = json.loads(read("Drivers/surface-catalog.example.json"))
check("surface-catalog.example.json valido", isinstance(surface_example, list) and surface_example[0]["model"])
check("minimos WinPE documentados", (ROOT / "Drivers/WinPE/README.md").exists())

# --- Integracion ---
check("Apply llama al modulo de drivers offline segun plan",
      "Get-ZeroDeployDrivers.ps1" in apply_ps and "-Mode Offline" in apply_ps
      and "$driverPlan" in apply_ps)
check("Apply copia modulo de drivers al destino",
      "ZeroDeploy\\Drivers" in apply_ps)
check("SetupComplete llama drivers online",
      "Get-ZeroDeployDrivers.ps1\" -Mode Online" in setup_complete)
check("Sync copia drivers y autounattend al paquete",
      "Get-ZeroDeployDrivers.ps1" in sync_ps and "autounattend.xml" in sync_ps
      and "Generate-Autounattend.ps1" in sync_ps)
check("Build-WinPE incluye drivers/generador y minimos WinPE",
      "Get-ZeroDeployDrivers.ps1" in build_ps and "Drivers\\WinPE" in build_ps)
check("feature oem-drivers es Pro en WinPE", '"oem-drivers"' in apply_ps)

# --- Limites usos/fecha ---
for text in ["BLOQUEADO: USB caducado", "BLOQUEADO: limite de",
             "Usos restantes incluida esta instalacion", "Caducidad del USB",
             "zerodeploy-winpe.log", "maximo de 10 despliegues",
             "Reserve-UsbInstallation"]:
    check(f"limites contiene {text}", text in apply_ps)
check("HTA muestra usos/caducidad antes de borrar",
      "Usos restantes incluida esta" in hta and "Caducidad del USB" in hta)
check("autorizacion/reserva antes de limpiar disco",
      apply_ps.index("Invoke-ZDDeploymentAuthorization -ProfileState") < apply_ps.index("clean\nconvert gpt")
      and "Reserve-UsbInstallation -ProfileState" in licensing_ps)
check("fase 1 sin reinicio automatico (solo accion explicita)",
      len(re.findall(r"wpeutil\.exe reboot", apply_ps)) == 2
      and 'result.action -eq "reboot"' in apply_ps)

# --- Separacion Datto/RMM ---
check("sin referencias Datto en scripts USB (WinPE + Drivers)",
      "datto" not in apply_ps.lower() and "datto" not in hta.lower()
      and "datto" not in drivers_ps.lower() and "datto" not in setup_complete.lower())
check("modo remoto generico", '$script:WinPEMode = "remote"' in apply_ps and 'mode == "remote"' in hta)
check("Stage documentado fuera del kit USB sin borrar",
      "FUERA del" in stage_ps and "kit USB" in stage_ps)
check("arquitectura v5 documenta compatibilidad y activacion",
      "Compatibilidad" in arch and "Activación" in arch and "fuera" in arch.lower())


# --- Backup v5: deteccion, categorias, destinos, cifrado, restauracion ---
for text in ["ProfileList", "ZD_OFFLINE_SOFTWARE", "ZD_OFFLINE_SYSTEM",
             "ZD_OFFLINE_USER", "Get-BitLockerVolume", "BitLockerLocked",
             "Desktop", "Documents", "Downloads", "Pictures", "Videos",
             "Favorites", "Bookmarks", "OutlookSignatures", "Printers",
             "Settings", "places.sqlite", "bookmarkbackups",
             "Microsoft\\Signatures", "Test-ZDPlaceholderFile",
             "placeholder nube/OneDrive", "cifrado EFS",
             "Get-ZDExternalDestinations", "Connect-ZDNetworkDestination",
             "/persistent:no", "Disconnect-ZDNetworkDestination",
             "manifest.json", "manifest.sha256", "sha256",
             "Verificando la copia", "No cabe:",
             "Get-ZDBackupPolicy", "folder-only", "defaultCategories",
             "showSimplified"]:
    check(f"backup contiene {text}", text in backup_ps)
for text in ["PBKDF2", "Rfc2898DeriveBytes", "210000", "Aes]::Create",
             "CipherMode]::CBC", "HMACSHA256", "ZDE1", "manifest.zde",
             "backup-header.json", "Test-ZDEncryptionAvailable",
             "nunca simula un cifrado", "Get-ZDStoredFileName"]:
    check(f"cifrado backup contiene {text}", text in backup_ps)
check("politica backup limitada por plan firmado (Free sin Pro)",
      "AllowNetwork      = ($isPro" in backup_ps
      and "AllowEncryption   = ($isPro" in backup_ps
      and "AllowPrinters     = ($isPro" in backup_ps)
check("features backup-* son Pro en WinPE",
      '"backup-encryption"' in apply_ps and '"backup-network"' in apply_ps
      and '"backup-printers"' in apply_ps)
check("Apply detecta perfiles y mide antes de la GUI",
      "Get-ZDOfflineWindowsInfo" in apply_ps
      and "Measure-ZDProfileCategories" in apply_ps
      and apply_ps.index("Get-ZDOfflineWindowsInfo") < apply_ps.index("Show-UsbWinPEPrompt -DetectedUsers"))
check("backup antes de autorizar/reservar y de limpiar disco",
      apply_ps.index("Invoke-ZDUsbBackupPhase -PromptRes") < apply_ps.index("Invoke-ZDDeploymentAuthorization -ProfileState")
      < apply_ps.index("clean\nconvert gpt"))
check("si backup falla/no cabe: confirmacion explicita adicional",
      "Show-BackupConfirmPrompt" in apply_ps
      and "BORRAR SIN RESPALDO" in apply_ps
      and "backupConfirm" in hta
      and "continueWithoutBackup" in hta
      and "confirmNoBackup" in hta)
check("cancelar tras backup fallido no borra ni consume uso",
      "backup no completado). No se ha borrado nada" in apply_ps)
check("HTA backup: perfiles, categorias, destinos, cifrado, estimacion",
      all(s in hta for s in ["categoryCheck", "destType", "networkPath",
                             "encryptBackup", "backupPassword2",
                             "backupEstimate", "Tamaño estimado",
                             "NO CABE", "externalDrive", "simplified"]))
check("HTA avisa BitLocker/EFS/OneDrive/contrasenas",
      all(s in hta for s in ["BitLocker", "EFS", "OneDrive", "contraseñas"]))
check("contrasenas HTA no se registran y el resultado se borra tras leer",
      "Remove-Item $script:WinPEResultFile" in apply_ps
      and "backup.Password = $null" in apply_ps
      and "NetworkPassword = $null" in apply_ps)
check("copia de respaldo en UsersBackup_Restored se mantiene",
      "UsersBackup_Restored" in apply_ps and "UsersBackup_Restored" in restore_ps)
for text in ["Restore-Printers", "Add-Printer", "Get-PrinterDriver",
             "Restore-Settings", "WallPaper", "AppsUseLightTheme",
             "icacls.exe", "restaurado ZeroDeploy", "zd-bak-",
             "ZeroDeploy-Restauracion.txt", "Register-RestoreRetry",
             "Read-Host \"Contrasena del backup\" -AsSecureString",
             "primarySourceUser", "folder-only"]:
    check(f"restauracion contiene {text}", text in restore_ps)
check("restauracion en primer inicio y SetupComplete sin bloquear",
      "Restore-ZeroDeployBackup.ps1" in first_logon
      and "Restore-ZeroDeployBackup.ps1" in setup_complete
      and "-NonInteractive" in setup_complete)
check("Sync copia backup/restauracion a WinPE y PostInstall",
      sync_ps.count("ZeroDeploy-Backup.ps1") >= 2
      and sync_ps.count("Restore-ZeroDeployBackup.ps1") >= 2)
check("Build-WinPE mete backup/restauracion en boot.wim",
      "ZeroDeploy-Backup.ps1" in build_ps and "Restore-ZeroDeployBackup.ps1" in build_ps)
check("Build-WinPE mete licencias Pro en boot.wim",
      "ZeroDeploy-Licensing.ps1" in build_ps
      and "entitlement-public-keys.json" in build_ps
      and "allow-pro-lab.txt" in build_ps)
check("sin referencias Datto en backup/restauracion",
      "datto" not in backup_ps.lower() and "datto" not in restore_ps.lower())
check("README backup documenta formato y limitaciones",
      all(s in backup_readme for s in ["PBKDF2", "encrypt-then-MAC",
                                       "Limitaciones", "UsersBackup_Restored",
                                       "no forman parte de la firma v2"]))

# --- Cuenta local: contrato localAccount, puerta de clave guardada ---
for text in ["localAccount", "passwordMode", "technician", "generated",
             "temporary", "passwordProtected", "mustChangePassword",
             "localAccountSignature", "zerodeploy-usb-local-account-v1",
             "technician-defined", "generated-temporary", "zdla1",
             "Get-ZDLocalAccountCanonicalBuilder",
             "zerodeploy-local-account-ikm-v1",
             "unattend-base64", "Get-ZDLocalAccountPlan",
             "Resolve-ZDProtectedPassword", "Assert-ZDLocalUsername",
             "Assert-ZDLocalPassword"]:
    check(f"cuenta local contrato contiene {text}", text in apply_ps)
check("sin firma no se acepta clave inyectable en el perfil",
      "trae una clave local sin firmar" in apply_ps
      and "generated/temporary sin clave" in apply_ps)
check("proveedor/usuario sin clave fija del tecnico",
      "no puede llevar la clave fija del tecnico" in apply_ps
      and "se fuerza el cambio obligatorio" in apply_ps)
check("contrato cuenta local validado antes de borrar",
      apply_ps.index("Get-ZDLocalAccountPlan -Profile $profile")
      < apply_ps.index("clean\nconvert gpt"))
check("generated ignora la clave del perfil (unica por despliegue)",
      "se ignora y se generara una unica" in apply_ps
      and "New-RandomLocalPassword" in apply_ps)
check("nunca clave conocida: marcador verificado y sustituido",
      "no contiene el marcador CHANGE_ME" in apply_ps
      and '$xmlText -match "CHANGE_ME"' in apply_ps
      and "NUNCA desplegar esta plantilla tal cual" in unattend_xml
      and "NUNCA usar esta plantilla tal cual" in auto_text)
check("usuario del perfil inyectado en unattend",
      'Replace(">usuario<"' in apply_ps and "<Username>" in apply_ps)
check("HTA no deja reiniciar sin confirmar clave guardada",
      'id="confirmPasswordSaved"' in hta
      and 'id="rebootBtn"' in hta and "disabled" in hta
      and "validatePasswordSaved" in hta
      and "passwordSavedConfirmed" in hta
      and "He guardado la clave en un lugar seguro" in hta)
check("motor reverifica la confirmacion antes de reiniciar",
      "reinicio pedido sin confirmar la clave guardada" in apply_ps
      and "Confirm-ZDLocalPasswordSaved" in apply_ps)
check("consola exige CLAVE GUARDADA antes de REINICIAR",
      "CLAVE GUARDADA" in apply_ps
      and "No se reinicia todavia" in apply_ps
      and "-RequirePasswordSavedConfirmation" in apply_ps)
check("clave solo se muestra si se genero en WinPE",
      "ShowPasswordOnFinal" in apply_ps
      and "no se muestra" in apply_ps
      and "passwordBox" in hta)
check("estado seguro sin clave: hash con sal, serie, usuario y fecha",
      "local-account-state.json" in apply_ps
      and "PBKDF2-HMAC-SHA256" in apply_ps
      and "deviceSerialNumber" in apply_ps
      and "createdAtUtc" in apply_ps
      and "passwordSavedConfirmedAtUtc" in apply_ps)
check("la clave no va a logs WinPE",
      not re.search(r"Write-WinPELog[^\n]*(\$localPassword|LocalAdminPassword|PasswordPlain)", apply_ps))
check("SetupComplete aplica cambio obligatorio y ACL con usuario real",
      "net user \"%ZD_LOCAL_USERNAME%\" /logonpasswordchg:yes" in setup_complete
      and "ZeroDeploy-LocalAccount.cmd" in setup_complete
      and "Set-ZeroDeployLocalAccount.ps1" in setup_complete
      and '"%ZD_LOCAL_USERNAME%:(OI)(CI)M"' in setup_complete
      and '"usuario:(OI)(CI)M"' not in setup_complete)
check("script postinstall cuenta local registra sin clave",
      "net.exe user $username /logonpasswordchg:yes" in local_account_ps
      and "mustChangeAppliedAtUtc" in local_account_ps
      and "local-account-state.json" in local_account_ps)
check("Apply copia script cuenta local y genera variables SetupComplete",
      "Set-ZeroDeployLocalAccount.ps1" in apply_ps
      and "ZD_LOCAL_MUST_CHANGE" in apply_ps
      and "ZD_LOCAL_USERNAME" in apply_ps)
check("generador autounattend: modos, cambio obligatorio y estado",
      "LocalPasswordMode" in gen_ps and "MustChangePassword" in gen_ps
      and "LocalAccountStatePath" in gen_ps
      and "/logonpasswordchg:yes" in gen_ps
      and "PBKDF2-HMAC-SHA256" in gen_ps)
check("README cuenta local documenta contrato y firma",
      all(s in local_account_readme for s in [
          "localAccountSignature", "canonicoLocalAccount",
          "zdla1", "technician-defined", "generated-temporary",
          "CLAVE GUARDADA", "mustChangePassword",
          "passwordSavedConfirmed", "Sin contrato"]))

# --- Equilibrio basico de llaves PowerShell ---
def strip_ps_strings(text):
    """Quita comentarios y strings PowerShell (incl. here-strings) con un
    escaner simple, para contar llaves de codigo de verdad."""
    text = re.sub(r'@"\n.*?\n"@', '""', text, flags=re.S)
    text = re.sub(r"@'\n.*?\n'@", "''", text, flags=re.S)
    out, i, n = [], 0, len(text)
    while i < n:
        c = text[i]
        if c == "#":
            while i < n and text[i] != "\n":
                i += 1
        elif c in "\"'":
            quote, i = c, i + 1
            while i < n:
                if quote == '"' and text[i] == "`":
                    i += 2
                    continue
                if text[i] == quote:
                    if quote == "'" and i + 1 < n and text[i + 1] == "'":
                        i += 2
                        continue
                    i += 1
                    break
                i += 1
            out.append('""')
        else:
            out.append(c)
            i += 1
    return "".join(out)


for name, text in [("Apply", apply_ps), ("Generate-Autounattend", gen_ps),
                   ("Get-ZeroDeployDrivers", drivers_ps), ("Sync", sync_ps),
                   ("Build-WinPE", build_ps), ("ZeroDeploy-Backup", backup_ps),
                   ("Restore-ZeroDeployBackup", restore_ps),
                   ("ZeroDeploy-Licensing", licensing_ps),
                   ("Set-ZeroDeployLocalAccount", local_account_ps)]:
    stripped = strip_ps_strings(text)
    check(f"Llaves equilibradas {name}", stripped.count("{") == stripped.count("}"),
          f"{stripped.count('{')} vs {stripped.count('}')}")

if failures:
    print(f"\n{len(failures)} pruebas fallidas")
    sys.exit(1)
print("\nTodas las pruebas estaticas v5 OK")
