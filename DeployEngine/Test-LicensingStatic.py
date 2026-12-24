#!/usr/bin/env python3
"""Pruebas estaticas de licencia Pro comercial en WinPE.

No ejecuta PowerShell ni despliegues destructivos: lee DeployEngine,
comprueba el contrato fail-closed y valida las constantes/formulas P-256
con un espejo ECDSA en Python (firma y verificacion de un vector local).
"""
import hashlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
failures = []


def check(name, condition, detail=""):
    print(("OK  " if condition else "FAIL") + f" {name}" +
          (f" - {detail}" if detail and not condition else ""))
    if not condition:
        failures.append(name)


def read(rel):
    return (ROOT / rel).read_text(encoding="utf-8-sig")


apply_ps = read("WinPE/Apply-ZeroDeployImage.ps1")
licensing_ps = read("WinPE/ZeroDeploy-Licensing.ps1")
build_ps = read("Build-WinPE.ps1")
sync_ps = read("Sync-ZeroDeployPack.ps1")
create_ps = read("Create-ZeroDeployUSB.ps1")
backup_ps = read("WinPE/ZeroDeploy-Backup.ps1")
drivers_ps = read("Drivers/Get-ZeroDeployDrivers.ps1")
hta = read("WinPE/ZeroDeploy-WinPE.hta")

# --- Ediciones: Free local, Pro comercial, pro-lab separado ---
check("Apply acepta free/pro-tech/pro-msp/pro-lab",
      '@("free", "pro-tech", "pro-msp", "pro-lab")' in apply_ps)
check("pro-lab exige marca en boot.wim y no es comercial",
      "Test-ZDProLabAllowed" in apply_ps and "allow-pro-lab.txt" in licensing_ps
      and "no es valido como Pro comercial" in apply_ps
      and "Pro (laboratorio, no comercial)" in apply_ps)
check("Free taller sigue maximo 10 local",
      "maximo de 10 despliegues" in apply_ps and "$freeMaxDeployments = 10" in sync_ps)
check("contador local solo autoridad Free/pro-lab",
      "Solo Free taller y pro-lab consumen el contador local" in apply_ps
      and 'if ($edition -in @("free", "pro-lab"))' in licensing_ps)
check("Pro comercial no bloquea por contador local del perfil",
      "if (-not $isCommercialPro -and $null -ne $profile.maxInstallations" in apply_ps)
check("backup/drivers reconocen pro comercial",
      '$isPro = ($Edition -in @("pro-tech", "pro-msp", "pro-lab"))' in backup_ps
      and '[ValidateSet("Auto", "free", "pro-tech", "pro-msp", "pro-lab")]' in drivers_ps
      and '$isPro = ($resolvedPlan -in @("pro-tech", "pro-msp", "pro-lab"))' in drivers_ps)
check("HTA avisa reserva Pro y laboratorio",
      "se reservará online o con token/gracia firmada antes de borrar" in hta
      and "no válido como Pro comercial" in hta)

# --- Modulo fijado en boot.wim, placeholders fail-closed ---
check("Apply carga licencias solo desde boot.wim en WinPE",
      'X:\\Windows\\System32\\ZeroDeploy\\ZeroDeploy-Licensing.ps1' in apply_ps
      and ". $zdLicensingModulePath" in apply_ps)
check("Build fija modulo/claves/config/marca lab en boot.wim",
      "ZeroDeploy-Licensing.ps1" in build_ps
      and "entitlement-public-keys.json" in build_ps
      and "licensing-config.json" in build_ps
      and "allow-pro-lab.txt" in build_ps
      and "EntitlementPublicKeysPath" in build_ps
      and "LicensingApiBaseUrl" in build_ps)
check("placeholder clave/endpoint sustituible y fail-closed",
      "REPLACE_WITH_PRODUCTION_KID" in licensing_ps
      and "REPLACE_WITH_LICENSE_API_HOST" in licensing_ps
      and "falta sustituir la clave publica placeholder" in licensing_ps
      and "Pro comercial fallara cerrado" in build_ps)
check("Sync/CreateUSB transportan entitlement y exigen en Pro",
      "entitlement.jwt" in sync_ps and "offline-deployment-tokens.json" in sync_ps
      and "no lleva entitlement.jwt" in create_ps
      and "consumedTokenJtis" in create_ps and "pendingDeployment" in create_ps)

# --- JWT ES256: cabecera, kid, exp/typ/claims y binding ---
for text in ["ES256", "zd-entitlement", "zd-deployment", "kid",
             "deviceBinding", "profileHash", "usbIdHash", "targetSerialHash",
             "deploymentId", "nonce", "jti", "licenseId", "features", "limits",
             "72 * 3600", "15 * 60", "Test-ZDEcdsaP256Signature",
             "Signature.Length -ne 64", "PublicKeyX.Length -ne 32"]:
    check(f"licencias contiene {text}", text in licensing_ps)
check("entitlement verifica plan/scope/features/modo/binding",
      '$plan -notin @("pro-tech", "pro-msp")' in licensing_ps
      and '$scope -ne "usb"' in licensing_ps
      and "no esta ligado a este perfil/pendrive" in licensing_ps
      and "no incluye la funcion" in licensing_ps
      and "usb-supplier" in licensing_ps and "usb-enduser" in licensing_ps)
check("deployment token liga licencia/perfil/USB/equipo/modo",
      "no pertenece a la licencia del entitlement" in licensing_ps
      and "no esta ligado a este perfil/pendrive/modo" in licensing_ps
      and "esta ligado a otro equipo" in licensing_ps)
check("hashes canonicos documentados",
      "zerodeploy-usb-id-v1:serial:" in licensing_ps
      and "zerodeploy-target-serial-v1:bios:" in licensing_ps
      and "bytes exactos de usb-profile.json" in licensing_ps)

# --- Reserva online, idempotencia, anti-replay y complete ---
check("endpoints reserve/complete del contrato",
      '"/v1/deployments/reserve"' in licensing_ps
      and '"/v1/deployments/complete"' in licensing_ps)
check("Bearer + Idempotency-Key y cuerpo de reserva",
      'Authorization = "Bearer $BearerToken"' in licensing_ps
      and '"Idempotency-Key" = $IdempotencyKey' in licensing_ps
      and "profileHash = $ProfileHash" in licensing_ps
      and "targetSerialHash = $TargetSerialHash" in licensing_ps)
check("Idempotency-Key persistida antes de llamar y reutilizada",
      licensing_ps.index("function Get-ZDStableIdempotencyKey")
      < licensing_ps.index("function Invoke-ZDOnlineReservation")
      and "se persiste ANTES de llamar" in licensing_ps
      and "pendingDeployment" in licensing_ps)
check("rechazo definitivo no cae a offline",
      "IsDefinitive" in licensing_ps
      and "Un rechazo" in licensing_ps and "nunca cae a offline" in licensing_ps
      and "Clear-ZDPendingDeployment" in licensing_ps)
check("anti-replay local marca jti tras reserva y antes de borrar",
      "Mark-ZDDeploymentTokenConsumed" in licensing_ps
      and "consumedTokenJtis" in licensing_ps
      and "ya consumido en este USB (anti-replay local)" in licensing_ps
      and apply_ps.index("Invoke-ZDDeploymentAuthorization -ProfileState")
      < apply_ps.index("clean\nconvert gpt"))
check("autorizacion tras backup/preflight, antes de borrar",
      apply_ps.index("Invoke-ZDUsbBackupPhase -PromptRes")
      < apply_ps.index("Invoke-ZDDeploymentAuthorization -ProfileState")
      < apply_ps.index("clean\nconvert gpt")
      and "tras GUI, backup y preflight" in licensing_ps)
check("complete best-effort sin bloquear despliegue",
      "Complete-ZDDeploymentAuthorization" in apply_ps
      and "Best-effort" in licensing_ps
      and "pendingCompletion" in licensing_ps)

# --- Offline por modo ---
check("proveedor/usuario sin red exige token preemitido",
      'if ($mode -in @("supplier", "enduser"))' in licensing_ps
      and "offline-deployment-tokens.json" in licensing_ps
      and "Sin red/token no se despliega" in licensing_ps
      and "No se ha consumido contador local ni se ha borrado nada" in licensing_ps)
check("taller offline solo gracia firmada con topes duros",
      "limits.offlineGrace" in licensing_ps
      and "$script:ZDMaxOfflineGraceDeployments = 3" in licensing_ps
      and "$script:ZDMaxOfflineGraceWindowHours = 72" in licensing_ps
      and "[math]::Min($maxDeployments" in licensing_ps
      and "gracia offline firmada" in licensing_ps
      and "offlineGraceWindow" in licensing_ps)
check("limite clon preemitido y mitigaciones documentados",
      "si el" in licensing_ps and "USB se clona ANTES" in licensing_ps
      and "ligar a serie del equipo" in licensing_ps
      and "caducidad corta" in licensing_ps
      and "clon del USB no multiplica" in licensing_ps)
check("gracia consume el intento y limpia Idempotency-Key pendiente",
      "La gracia consume este intento" in licensing_ps
      and licensing_ps.count('Set-ZDProperty $usage "pendingDeployment" $null') >= 2)
check("modulo de licencias en pack cubierto por manifiesto, confianza en boot.wim",
      'Copy-Item -Force "$root\\DeployEngine\\WinPE\\ZeroDeploy-Licensing.ps1" "$pack\\WinPE\\"' in sync_ps
      and "la copia de confianza va dentro de boot.wim" in sync_ps
      and "Assert-PackManifest" in apply_ps)
check("token preemitido sin serie avisa debilidad",
      "token preemitido sin liga a serie de equipo" in licensing_ps)

# --- Logs sin secretos ---
log_lines = [line for line in licensing_ps.splitlines() if "Write-WinPELog" in line]
secret_log = [line for line in log_lines
              if re.search(r"\$(Token|BearerToken|Entitlement\.Token|authorization\.Token|nonce)\b",
                           line, re.I)]
check("logs de licencias sin tokens/nonce", not secret_log, "; ".join(secret_log))
check("errores API sin cuerpo ni cabeceras en log",
      "Nunca se registra el cuerpo de error ni cabeceras" in licensing_ps)

# --- Contrato v5.2 entre componentes (API/Builder/WinPE/Sync/Create) ---
root = ROOT.parent
def read_root(rel):
    return (root / rel).read_text(encoding="utf-8-sig")
plans_js = read_root("CloudApi/src/plans.js")
commercial_js = read_root("CloudApi/src/commercial.js")
builder_cs = read_root("Builder/MainWindow.xaml.cs")
client_cs = read_root("Builder/Licensing/LicenseApiClient.cs")
device_cs = read_root("Builder/Licensing/DeviceIdHash.cs")
check("planes/features/modos unificados API=Builder=WinPE",
      all(f in plans_js for f in ["usb-workshop", "usb-supplier", "usb-enduser",
          "white-label", "domain", "custom-apps", "backup-pro",
          "oem-drivers", "offline-preissue", "workshop", "supplier", "enduser"])
      and "usb_deploy" not in plans_js and "offline_preissue" not in plans_js
      and '"oem-drivers"' in read_root("Builder/Models/BuilderModels.cs"))
check("API usb-entitlement scope usb, refresh/preissue solo Builder",
      '"/v1/licenses/usb-entitlement"' in read_root("CloudApi/src/app.js")
      and 'scope: "usb"' in commercial_js and 'scope: "builder"' in commercial_js
      and "entitlement_scope_not_allowed" in commercial_js
      and "offlineGrace" in commercial_js)
check("Builder emite entitlement USB + preissue y bloquea placeholder/LAB",
      "IssueUsbEntitlementAsync" in builder_cs
      and "UsbEntitlementAsync" in client_cs and "PreissueAsync" in client_cs
      and "entitlement.jwt" in builder_cs
      and "offline-deployment-tokens.json" in builder_cs
      and "USB Pro comercial bloqueado" in builder_cs
      and "IsCommercialPro" in builder_cs)
check("profileHash bytes exactos y usbIdHash formula unica",
      "ComputeFileSha256Hex(UsbProfilePath)" in builder_cs
      and "zerodeploy-usb-id-v1:serial:" in device_cs
      and "zerodeploy-usb-id-v1:serial:" in licensing_ps
      and "Get-FileHash -Path $profilePath" in apply_ps)
check("Sync/Create validan binding y manifiesto cubre entitlement/tokens",
      "deviceBinding.profileHash" in sync_ps and "deviceBinding.profileHash" in create_ps
      and 'Path.Combine(PackDir, "entitlement.jwt")' in builder_cs
      and "Archivo de licencia no firmado en el manifiesto" in apply_ps)
check("complete WinPE canonico con deploymentToken en cuerpo",
      "deploymentToken = $authorization.Token" in licensing_ps
      and 'status = if ($Result -eq "phase1-complete")' in licensing_ps)

# --- Espejo ECDSA P-256 con constantes extraidas del modulo ---
hex_constants = re.findall(r'ConvertFrom-ZDHexBigInteger "([0-9A-F]{64})"', licensing_ps)
check("constantes P-256 presentes (p,a,b,Gx,Gy,n)", len(hex_constants) == 6,
      str(len(hex_constants)))
if len(hex_constants) == 6:
    p, a, b, gx, gy, n = (int(value, 16) for value in hex_constants)
    check("generador P-256 sobre la curva",
          (gy * gy - (gx ** 3 + a * gx + b)) % p == 0)

    def add(point, other):
        if point is None:
            return other
        if other is None:
            return point
        x1, y1 = point
        x2, y2 = other
        if x1 == x2 and (y1 + y2) % p == 0:
            return None
        if point == other:
            slope = (3 * x1 * x1 + a) * pow(2 * y1, -1, p) % p
        else:
            slope = (y2 - y1) * pow(x2 - x1, -1, p) % p
        x3 = (slope * slope - x1 - x2) % p
        return x3, (slope * (x1 - x3) - y1) % p

    def mul(scalar, point):
        result = None
        addend = point
        while scalar:
            if scalar & 1:
                result = add(result, addend)
            addend = add(addend, addend)
            scalar >>= 1
        return result

    private_key = int.from_bytes(hashlib.sha256(b"zerodeploy-test-key").digest(), "big") % (n - 1) + 1
    public_key = mul(private_key, (gx, gy))
    message = b"header.payload"
    digest_int = int.from_bytes(hashlib.sha256(message).digest(), "big")
    k = int.from_bytes(hashlib.sha256(b"zerodeploy-test-k").digest(), "big") % (n - 1) + 1
    r = mul(k, (gx, gy))[0] % n
    s_value = pow(k, -1, n) * (digest_int + r * private_key) % n

    def verify(msg, rr, ss):
        if not (1 <= rr < n and 1 <= ss < n):
            return False
        e = int.from_bytes(hashlib.sha256(msg).digest(), "big")
        w = pow(ss, -1, n)
        point = add(mul(e * w % n, (gx, gy)), mul(rr * w % n, public_key))
        return point is not None and point[0] % n == rr

    check("espejo ECDSA verifica firma valida", verify(message, r, s_value))
    check("espejo ECDSA rechaza mensaje alterado", not verify(b"header.tampered", r, s_value))
    check("espejo ECDSA rechaza s alterada", not verify(message, r, (s_value + 1) % n))


# --- Equilibrio basico de sintaxis PowerShell ---
def strip_ps_strings(text):
    text = re.sub(r'@"\n.*?\n"@', '""', text, flags=re.S)
    text = re.sub(r"@'\n.*?\n'@", "''", text, flags=re.S)
    out, i, size = [], 0, len(text)
    while i < size:
        char = text[i]
        if char == "#":
            while i < size and text[i] != "\n":
                i += 1
        elif char in "\"'":
            quote, i = char, i + 1
            while i < size:
                if quote == '"' and text[i] == "`":
                    i += 2
                    continue
                if text[i] == quote:
                    if quote == "'" and i + 1 < size and text[i + 1] == "'":
                        i += 2
                        continue
                    i += 1
                    break
                i += 1
            out.append('""')
        else:
            out.append(char)
            i += 1
    return "".join(out)


for name, text in [("Licensing", licensing_ps), ("Apply", apply_ps),
                   ("Build-WinPE", build_ps), ("Sync", sync_ps),
                   ("CreateUSB", create_ps)]:
    stripped = strip_ps_strings(text)
    check(f"llaves equilibradas {name}",
          stripped.count("{") == stripped.count("}"),
          f"{stripped.count('{')} vs {stripped.count('}')}")
    check(f"parentesis equilibrados {name}",
          stripped.count("(") == stripped.count(")"),
          f"{stripped.count('(')} vs {stripped.count(')')}")

if failures:
    print(f"\n{len(failures)} pruebas de licencias fallidas")
    sys.exit(1)
print("\nTodas las pruebas estaticas de licencias OK")
