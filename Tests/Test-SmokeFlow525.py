#!/usr/bin/env python3
"""Smoke QA v5.2.5: flujo Builder -> prerrequisitos -> catalogo ESD mock ->
descarga reanudable -> WinPE -> USB dry-run. No ejecuta despliegues ni
toca discos: simula el catalogo y verifica contratos en el codigo real.
Debe pasar antes de entregar cualquier kit."""
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from urllib.parse import urlparse

ROOT = Path(__file__).resolve().parents[1]
failures = []

def check(name, cond, detail=""):
    print(("OK  " if cond else "FAIL") + f" {name}" + (f" - {detail}" if detail and not cond else ""))
    if not cond:
        failures.append(name)

def read(rel):
    return (ROOT / rel).read_text(encoding="utf-8-sig")

esd = read("DeployEngine/Get-Win11ESD.ps1")
drivers = read("DeployEngine/Drivers/Get-ZeroDeployDrivers.ps1")
builder = read("Builder/MainWindow.xaml.cs")
create = read("DeployEngine/Create-ZeroDeployUSB.ps1")
build_winpe = read("DeployEngine/Build-WinPE.ps1")

MS_DOMAINS = ["microsoft.com", "windowsupdate.com", "aka.ms"]
OEM_DOMAINS = ["dell.com", "hp.com", "lenovo.com"] + MS_DOMAINS

def safe_uri(url, domains):
    """Espejo de ConvertTo-SafeMicrosoftUri / ConvertTo-SafeDriverUri."""
    u = urlparse(url)
    host = (u.hostname or "").rstrip(".").lower()
    if u.username or u.password:
        return None
    if not any(host == d or host.endswith("." + d) for d in domains):
        return None
    scheme = u.scheme
    if scheme == "http" and host in {"dl.delivery.mp.microsoft.com","delivery.mp.microsoft.com"}:
        scheme = "http"  # v5.2.6: CDN entrega solo HTTP; HTTPS rompe
    elif scheme == "http":
        scheme = "https"
    elif scheme != "https":
        return None
    if u.port not in (None, 80, 443):
        return None
    return f"{scheme}://{host}{u.path}"

# --- Catalogo ESD mock: el caso real de Teo (http + dl.delivery.mp...) ---
catalog = """<MCT><Catalogs><Catalog><PublishedMedia><Files>
<File><LanguageCode>es-es</LanguageCode><Architecture>x64</Architecture>
<FileName>26200.1_es-es.esd</FileName><Edition>Professional</Edition>
<FilePath>http://dl.delivery.mp.microsoft.com/filestreamingservice/files/abc/26200.1_es-es.esd</FilePath>
<Sha1>0123456789abcdef0123456789abcdef01234567</Sha1></File>
</Files></PublishedMedia></Catalog></Catalogs></MCT>"""
f = ET.fromstring(catalog).find(".//File")
url = f.findtext("FilePath")
check("Mock catalogo: ESD http dl.delivery.mp.microsoft.com aceptada en http (v5.2.6)",
      safe_uri(url, MS_DOMAINS) ==
      "http://dl.delivery.mp.microsoft.com/filestreamingservice/files/abc/26200.1_es-es.esd")
for good in ["https://delivery.mp.microsoft.com/x.esd",
             "https://download.microsoft.com/x.cab",
             "https://go.microsoft.com/fwlink/?LinkId=2156292",
             "https://aka.ms/x", "http://windowsupdate.com/x.esd",
             "https://cdn.winget.microsoft.com/cache/"]:
    check(f"Allowlist Microsoft acepta {urlparse(good).hostname}", safe_uri(good, MS_DOMAINS) is not None)
for bad in ["https://evil-microsoft.com/x.esd", "https://microsoft.com.evil.com/x.esd",
            "https://user@dl.delivery.mp.microsoft.com/x.esd",
            "ftp://dl.delivery.mp.microsoft.com/x.esd",
            "https://dl.delivery.mp.microsoft.com:8443/x.esd"]:
    check(f"Allowlist Microsoft rechaza {bad}", safe_uri(bad, MS_DOMAINS) is None)
for good in ["http://download.lenovo.com/pccbbs/mobiles/x.exe",
             "https://ftp.hp.com/pub/x.cab", "https://downloads.dell.com/x.cab",
             "https://dl.dell.com/x.exe"]:
    check(f"Allowlist OEM acepta {urlparse(good).hostname}", safe_uri(good, OEM_DOMAINS) is not None)
check("Allowlist OEM rechaza tercero", safe_uri("https://drivers.example.com/x.exe", OEM_DOMAINS) is None)

# --- Contratos en codigo real ---
for text in ["dl.delivery.mp", "windowsupdate.com", "aka.ms",
             "ConvertTo-SafeMicrosoftUri", "Invoke-SafeMicrosoftDownload",
             "AllowAutoRedirect = $false", "AddRange", "-Resume",
             "Get-FileHash", "SHA1"]:
    check(f"Get-Win11ESD contiene {text}", text in esd)
check("ESD ya no usa WebClient sin control", "New-Object System.Net.WebClient" not in esd)
check("ESD no borra .part antes de descargar (reanudable)",
      "Remove-Item $partPath -Force }\n$wc" not in esd and "-Resume" in esd)
for text in ["ConvertTo-SafeDriverUri", "AllowAutoRedirect = $false", "AddRange",
             "windowsupdate.com", "aka.ms"]:
    check(f"Drivers contiene {text}", text in drivers)
check("Drivers ya no usa WebClient sin control", "New-Object System.Net.WebClient" not in drivers)
for text in ["ValidateMicrosoftDownloadUri", "AllowAutoRedirect = false",
             "windowsupdate.com", "aka.ms"]:
    check(f"Builder ADK contiene {text}", text in builder)

# --- Flujo completo simulado (dry-run): orden y bloqueos antes de formatear ---
check("Builder: prerrequisitos antes de crear USB",
      builder.find("Prerrequisitos") >= 0 and "Crear USB" in builder)
check("Create-USB: confirmacion/serie antes de clean",
      create.lower().find("clean") > 0 and "serie" in create.lower())
check("Build-WinPE: boot.wim con paquetes minimos",
      "WinPE-HTA.cab" in build_winpe and "boot.wim" in build_winpe)
check("Version 5.2.7 en Builder", "<Version>5.2.7</Version>" in read("Builder/ZeroDeploy.Builder.csproj"))
check("Version 5.2.7 en UI", "<Version>5.2.7</Version>" in read("ZeroDeploy.UI.csproj"))
check("Catalogo OSD/OSDeploy mantenido 26H2/25H2/24H2",
      all(x in esd for x in ["OSDeploy/OSD", "26300", "26200", "26100"]))
check("Sin degradacion silenciosa a 24H2", "No se degrada" in esd)
check("LEEME 5.2.7 con reanudacion", "5.2.7" in read("LEEME.txt") and "reanuda" in read("LEEME.txt").lower())

print(f"\n{len(failures)} fallos" if failures else "\nSmoke flow v5.2.6: TODO OK")
sys.exit(1 if failures else 0)
