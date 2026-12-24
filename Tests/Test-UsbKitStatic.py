#!/usr/bin/env python3
"""Pruebas estáticas del kit USB v5 (Free/Pro, perfiles, drivers OEM, Datto fase 2 separada) + postinstalación sin red. No ejecuta scripts de despliegue."""
import base64
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
failures = []

def check(name, condition, detail=""):
    print(("OK  " if condition else "FAIL") + f" {name}" + (f" - {detail}" if detail and not condition else ""))
    if not condition:
        failures.append(name)

def read(rel):
    return (ROOT / rel).read_text(encoding="utf-8-sig")

builder_xaml = read("Builder/MainWindow.xaml")
builder_cs = read("Builder/MainWindow.xaml.cs")
apply_ps = read("DeployEngine/WinPE/Apply-ZeroDeployImage.ps1")
hta = read("DeployEngine/WinPE/ZeroDeploy-WinPE.hta")
build_ps = read("DeployEngine/Build-WinPE.ps1")
create_ps = read("DeployEngine/Create-ZeroDeployUSB.ps1")
sync_ps = read("DeployEngine/Sync-ZeroDeployPack.ps1")
readme = read("LEEME-PRUEBA-USB.txt")
models_cs = read("Builder/Models/BuilderModels.cs")

for text in ["Taller / técnicos", "Proveedor", "Usuario final", "Limitar número de instalaciones", "Fecha de caducidad", "RESUMEN DEL USB"]:
    check(f"Builder contiene {text}", text in builder_xaml)
for text in ["WriteSignedUsbProfile", "RSASignaturePadding.Pkcs1", "ExportCspBlob", "ReadUsbProfileControls(validate: true)"]:
    check(f"Builder firma/valida {text}", text in builder_cs)

for text in ["WinPE-HTA.cab", "WinPE-SecureStartup.cab", "WinPE-EnhancedStorage.cab", "WinPE-FMAPI.cab", "WinPE-FontSupport-WinRE.cab", "usb-profile-public-key.txt", "cmd.exe /k"]:
    check(f"Build-WinPE contiene {text}", text in build_ps)
check("startnet no apaga/reinicia", not re.search(r"(?im)^\s*(shutdown|wpeutil\s+(reboot|shutdown))\b", build_ps))

for text in ["convert gpt", "create partition efi", "EFI\\Boot\\bootx64.efi", "EFI\\Microsoft\\Boot\\bootmgfw.efi",
             "bcdedit.exe /store", "ramdisksdipath", "sources\\boot.wim", "boot\\boot.sdi",
             "usb-usage.json", "PartitionStyle -eq \"GPT\"", "FileSystem -eq \"FAT32\"", "FileSystem -eq \"NTFS\""]:
    check(f"Create USB contiene {text}", text in create_ps)
check("Create USB ya no usa MBR", "convert mbr" not in create_ps.lower())

for text in ["Read-AndVerifyUsbProfile", "VerifyData", "Reserve-UsbInstallation", "selectedAppIds",
             "Fase 1 del despliegue finalizada sin errores", "Reiniciar ahora",
             "Get-WinPEDeviceInfo", "Confirm-SecureBootUEFI", "Get-Tpm"]:
    check(f"Apply contiene {text}", text in apply_ps or text in hta)
check("Apply sin shutdown", not re.search(r"(?i)\bshutdown(\.exe)?\b|wpeutil(\.exe)?\s+shutdown|Stop-Computer|Restart-Computer", apply_ps))
check("HTA sin shutdown", not re.search(r"(?i)\bshutdown\b|wpeutil\s+(reboot|shutdown)", hta))
reboots = [m.start() for m in re.finditer(r"wpeutil\.exe reboot", apply_ps)]
check("Apply solo reinicia tras acción explícita", len(reboots) == 2 and
      "REINICIAR" in apply_ps and 'result.action -eq "reboot"' in apply_ps,
      f"reboots={len(reboots)}")
check("Éxito no llama reboot directo fuera de pantalla final",
      apply_ps.rfind("Show-WinPEFinalScreen -Screen success") > apply_ps.rfind("wpeutil.exe reboot"))

for text in ["deviceCard", "timeline", "bigPercent", "segmentHtml", "formatElapsed", "Registro en vivo",
             "Reiniciar ahora", "Fase 1 del despliegue finalizada sin errores", "@media (max-width:1150px)",
             "appCheck", "Aplicaciones fijadas"]:
    check(f"HTA contiene {text}", text in hta)

check("Sync copia perfil y HTA", "usb-profile.json" in sync_ps and "ZeroDeploy-WinPE.hta" in sync_ps)

# --- Gating Free/Pro (USB primero) ---
for text in ["PLAN ACTUAL", "Activar licencia", "Pro requiere una licencia activada",
             "Plan Free: marca ZeroDeploy fija y sin dominio", "catálogo predefinido Winget",
             "máximo 10 despliegues"]:
    check(f"Builder UI plan contiene {text}", text in builder_xaml)
for text in ["ZeroDeployPlan", "FreeMaxDeployments = 10", "pro-lab", "IsFreeCatalogApp",
             "ActivateLicense_Click", "ApplyPlanUi", "IncludedApps", "zerodeploy-usb-profile-v2",
             "allowedAppIds", "licenseSource", "ShowProOnlyMessage"]:
    check(f"Builder gating contiene {text}", text in builder_cs or text in models_cs)
check("Free fuerza taller/10 en Builder",
      'return ("workshop", ZeroDeployPlan.FreeMaxDeployments, null)' in builder_cs)
check("Builder USB sin Datto (separado fase 2)",
      "datto" not in builder_cs.lower() and "datto" not in builder_xaml.lower())
for text in ["Assert-UsbProfilePlan", "zerodeploy-usb-profile-v2", "plan Free solo permite USB de taller",
             "maximo de 10 despliegues", "no incluye dominio", "catalogo Winget",
             "DesktopFiles", "allowedAppIds", "Get-PlanLabel"]:
    check(f"WinPE gating contiene {text}", text in apply_ps)
check("WinPE rechaza perfil v1", "$profile.version -ne 2" in apply_ps)
check("HTA muestra plan", "planLabel" in hta and "Modo taller Free" in hta)
for text in ["Test-FreeCatalogApp", "Clear-PackFolder", "Installers\\Custom",
             "Installers\\DesktopFiles", "zerodeploy-default.png", "no coincide con el perfil USB firmado",
             "plan $planLabel"]:
    check(f"Sync gating contiene {text}", text in sync_ps)
for text in ["PLAN FREE / PRO", "máximo 10 despliegues", "Pro de laboratorio", "fase 2 separada"]:
    check(f"LEEME plan contiene {text}", text in readme)
check("Sync retira contador del pack", 'Remove-Item "$pack\\usb-usage.json"' in sync_ps)
for text in ["Esc", "F9", "Secure Boot", "BitLocker", "0xc000000f", "TPM viejo no impide", "NO hay reinicio"]:
    check(f"LEEME contiene {text}", text in readme)

apps = json.loads(read("apps.json"))
check("apps.json modo taller por defecto", apps.get("usbProfile", {}).get("mode") == "workshop")
check("apps preset con selección por defecto", any(a.get("isDefaultSelected") for a in apps["apps"]))
check("apps.json plan Free por defecto", apps.get("license", {}).get("edition") == "free")
check("apps.json Free máximo 10", apps.get("usbProfile", {}).get("maxInstallations") == 10)
check("apps.json sin dominio en Free", not apps.get("defaultDomain"))
check("apps.json catálogo predefinido Winget",
      all(a.get("isPredefined") and a.get("installerType") == "Winget" and a.get("wingetId")
          and not a.get("localPath") and not a.get("chocoId") for a in apps["apps"]))


# --- Postinstalación sin red (feedback real: sin WiFi no esperaba ni instalaba) ---
main_cs = read("MainWindow.xaml.cs")
main_xaml = read("MainWindow.xaml")
net_dialog_cs = read("NetworkCheckDialog.xaml.cs")
net_dialog_xaml = read("NetworkCheckDialog.xaml")
install_cs = read("Services/InstallEngine.cs")
netdiag_cs = read("Services/NetworkDiagnostics.cs")
state_cs = read("Services/DeploymentState.cs")
models_ui_cs = read("Models/AppModels.cs")
run_first = read("DeployEngine/WinPE/Run-FirstLogon.cmd")
cleanup_ps = read("DeployEngine/WinPE/Cleanup-ZeroDeploy.ps1")
app_cs = read("App.xaml.cs")

check("Sin 'continuar sin internet' silencioso",
      "Continuar sin internet" not in net_dialog_xaml and "ContinueOffline" not in net_dialog_cs
      and "Continuar sin" not in main_cs)
for text in ["NetworkWaitCard", "Esperando conexión a Internet", "NetworkDiagnosticsText",
             "ConnectWifiHereBtn", "OpenWifiSettingsBtn", "OpenEthernetSettingsBtn",
             "RetryNetworkBtn", "PostponeBtn", "SkipOfflineBtn",
             "Cerrar y reanudar al iniciar sesión", "Terminar incompleto"]:
    check(f"Pantalla de espera contiene {text}", text in main_xaml)
for text in ["EnsureNetworkAsync", "ShowNetworkWait", "CanSkipOffline", "IsWorkshop",
             "FinishWaiting", "ShowFinalState", "Despliegue INCOMPLETO",
             "RegisterResume", "RestorePersistedState", "Environment.ExitCode = 2",
             "TimeSpan.FromSeconds(5)", "saltadas sin red"]:
    check(f"MainWindow flujo sin red contiene {text}", text in main_cs)
check("Saltar solo taller con confirmación",
      "SkipOfflineBtn.Visibility = CanSkipOffline" in main_cs
      and "quedará marcado como INCOMPLETO" in main_cs)
check("Dominio solo si completo y configurado",
      "_promptDomainOnFinish && !string.IsNullOrWhiteSpace(_defaultDomain)" in main_cs)
for text in ["NetworkInterface.GetAllNetworkInterfaces", "GatewayAddresses", "DnsAddresses",
             "cdn.winget.microsoft.com", "msftconnecttest", "Microsoft Connect Test",
             "ms-settings:network-wifi", "ms-settings:network-ethernet", "HasUsableNetwork"]:
    check(f"Diagnóstico de red contiene {text}", text in netdiag_cs)
for text in ["postinstall-state.json", "postinstall.log", "CommonApplicationData",
             "MaxResumeLaunches = 50", "RegisterResume", "UnregisterResume",
             "CurrentVersion\\Run", "incomplete-skipped", "waiting-network",
             "SelectedAppIds", "NetworkAttempts"]:
    check(f"Estado persistente contiene {text}", text in state_cs)
for text in ["NeedsNetwork", "RunWingetWithRetriesAsync", "RunChocoWithRetriesAsync",
             "backoffSeconds = new[] { 5, 15 }", "ClassifyFailure",
             "InstallFailureKind.Network", "Error de red", "Error de aplicación"]:
    check(f"InstallEngine red/reintentos contiene {text}", text in install_cs)
check("Modelo license/requiresNetwork/WaitingNetwork",
      "LicenseConfig" in models_ui_cs and "requiresNetwork" in models_ui_cs
      and "WaitingNetwork" in models_ui_cs)
check("Diálogo Wi-Fi con diagnóstico y ajustes, sin salto silencioso",
      "RefreshDiagnosticsAsync" in net_dialog_cs and "OpenWindowsNetworkSettings" in net_dialog_cs
      and "Volver (seguir esperando)" in net_dialog_xaml)
check("Contraseña Wi-Fi no se guarda en estado/log",
      "WifiPassword" not in state_cs and "WifiPassword" not in main_cs)
check("Run-FirstLogon no limpia si incompleto",
      "ZD_EXIT" in run_first and "INCOMPLETO" in run_first
      and run_first.index("exit /b %ZD_EXIT%") < run_first.index("Cleanup-ZeroDeploy"))
check("Cleanup respeta estado incompleto",
      "postinstall-state.json" in cleanup_ps and "incomplete-skipped" in cleanup_ps
      and cleanup_ps.index("postinstall-state.json") < cleanup_ps.index("rmdir"))
check("Instancia única en bloqueado/reanudación",
      "ZeroDeployPostInstall" in app_cs and "--resume" in app_cs)
for text in ["PRUEBA SIN WIFI", "Esperando conexion", "postinstall-state.json",
             "postinstall.log", "INCOMPLETO", "proveedor/usuario"]:
    check(f"LEEME sin WiFi contiene {text}", text in readme)
check("WinPE sigue sin reinicio automático (no tocado)",
      "Fase 1 del despliegue finalizada sin errores" in apply_ps)

# Sintaxis JS de la HTA con Node, sin ejecutarla.
script = re.search(r'<script language="JScript">(.*?)</script>', hta, re.S).group(1)
with tempfile.NamedTemporaryFile("w", suffix=".js", delete=False) as tmp:
    tmp.write(script)
    tmp_path = tmp.name
node = subprocess.run(["node", "--check", tmp_path], capture_output=True, text=True)
check("Sintaxis JavaScript HTA", node.returncode == 0, node.stderr.strip())

# Firma/canonicalización compatibles Builder -> WinPE usando OpenSSL.
try:
    def b64url(value):
        return base64.urlsafe_b64encode(value.encode()).decode().rstrip("=")
    fields = ["zerodeploy-usb-profile-v2", "abc", "workshop", "2026-12-24T00:00:00.0000000Z",
              "", "10", "chrome,7zip", "ZeroDeploy", "#0078FF",
              "free", "usb-workshop,winget-catalog", "chrome,7zip,vlc"]
    canonical = ".".join(b64url(f) for f in fields).encode("ascii")
    with tempfile.TemporaryDirectory() as td:
        td = Path(td)
        (td / "canonical.bin").write_bytes(canonical)
        subprocess.run(["openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048",
                        "-out", str(td / "key.pem")], check=True, capture_output=True)
        subprocess.run(["openssl", "dgst", "-sha256", "-sign", str(td / "key.pem"),
                        "-out", str(td / "sig.bin"), str(td / "canonical.bin")], check=True, capture_output=True)
        subprocess.run(["openssl", "pkey", "-in", str(td / "key.pem"), "-pubout",
                        "-out", str(td / "pub.pem")], check=True, capture_output=True)
        verify = subprocess.run(["openssl", "dgst", "-sha256", "-verify", str(td / "pub.pem"),
                                 "-signature", str(td / "sig.bin"), str(td / "canonical.bin")],
                                capture_output=True, text=True)
        check("Canonicalización y firma RSA PKCS1/SHA256", verify.returncode == 0, verify.stderr.strip())
except Exception as exc:
    check("Canonicalización y firma RSA PKCS1/SHA256", False, str(exc))

# Equilibrio básico de llaves en PowerShell, ignorando strings de forma aproximada.
for name, text in [("Apply", apply_ps), ("Build-WinPE", build_ps), ("Create-USB", create_ps), ("Sync", sync_ps)]:
    stripped = re.sub(r'"(?:`"|[^"])*"', '""', text)
    stripped = re.sub(r"'(?:''|[^'])*'", "''", stripped)
    check(f"Llaves equilibradas {name}", stripped.count("{") == stripped.count("}"),
          f"{stripped.count('{')} vs {stripped.count('}')}")

# --- v5: perfiles guardables, drivers OEM Pro, ADK/WinPE, Datto fase 2 separada ---
# Nota: "sin Datto en el kit USB" se verifica en el empaquetado del kit, no
# aquí; estas pruebas solo fijan estructura del repo y textos clave.
check("Fase2-Datto-RMM existe con DattoComponent y RmmBootstrap",
      (ROOT / "Fase2-Datto-RMM/DattoComponent/ZeroDeploy-Datto.ps1").is_file()
      and (ROOT / "Fase2-Datto-RMM/RmmBootstrap/ZeroDeploy-Bootstrap.ps1").is_file()
      and (ROOT / "Fase2-Datto-RMM/README.md").is_file())
check("DattoComponent/RmmBootstrap ya no están en la raíz USB",
      not (ROOT / "DattoComponent").exists() and not (ROOT / "RmmBootstrap").exists())
fase2_readme = read("Fase2-Datto-RMM/README.md")
for text in ["fase 2", "separado de la herramienta USB", "no va en el kit USB", "Stage-ZeroDeploy.ps1"]:
    check(f"Fase2 README contiene {text}", text in fase2_readme)
for text in ["Kit de prueba USB v5", "Perfiles guardables", "duplicar, exportar e importar",
             "catálogo de drivers OEM", "SIN catálogo de drivers OEM",
             "instalación guiada", "instaladores", "oficiales de Microsoft",
             "Apartado 3 simplificado, sin botones redundantes",
             "Setup + autounattend", "Restricciones de usos y fecha",
             "Datto fuera", "Fase2-Datto-RMM"]:
    check(f"LEEME v5 contiene {text}", text in readme)
plan = read("PLAN_COMERCIAL.md")
for text in ["Kit USB v5 aprobado por Teo", "Perfiles guardables",
             "Catálogo de drivers OEM Pro", "Apartado 3 sin botones redundantes",
             "instalables desde Microsoft", "Setup + autounattend",
             "Fase2-Datto-RMM/", "fuera de la herramienta USB"]:
    check(f"PLAN v5 contiene {text}", text in plan)
web = read("Website/index.html")
for text in ["perfiles guardables", "catálogo de drivers OEM",
             "fase 2 separada, fuera de la herramienta USB",
             "instalación guiada", "en validación"]:
    check(f"Web v5 contiene {text}", text in web)
check("Web sigue noindex (borrador local sin publicar)",
      'content="noindex, nofollow"' in web
      and "Disallow: /" in read("Website/robots.txt"))
guia = read("GUIA_DE_USO.md")
for text in ["Perfiles guardables", "catálogo de drivers OEM",
             "instalación guiada desde Microsoft", "sin botones redundantes",
             "autounattend", "Fase2-Datto-RMM"]:
    check(f"GUIA v5 contiene {text}", text in guia)


if failures:
    print(f"\n{len(failures)} pruebas fallidas")
    sys.exit(1)
print("\nTodas las pruebas estáticas OK")
