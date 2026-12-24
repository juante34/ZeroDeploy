#!/usr/bin/env python3
"""Regresion v5.2.6 descarga ESD.

Causa raiz v5.2.5: forzar HTTPS sobre dl.delivery.mp.microsoft.com, que
solo sirve la ESD por HTTP (HTTPS = respuesta vacia; verificado en vivo
2026-12-24: HTTP HEAD 200 + Range 206, HTTPS curl 52 empty reply).
OSDCloud Save-WebFile y el ZeroDeploy original usan la URL http tal cual
(curl.exe --location / WebClient). Integridad: SHA256 del catalogo.

Uso: python3 Tests/Test-EsdDownload526.py
     ZERODEPLOY_LIVE_ESD_TEST=1 python3 Tests/Test-EsdDownload526.py
"""
import os, sys, xml.etree.ElementTree as ET
from pathlib import Path
from urllib.parse import urlparse
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[1]
fail = []
def check(name, cond, detail=""):
    print(("OK  " if cond else "FAIL") + f" {name}" + (f" - {detail}" if detail and not cond else ""))
    if not cond: fail.append(name)
def read(rel): return (ROOT / rel).read_text(encoding="utf-8-sig")

esd = read("DeployEngine/Get-Win11ESD.ps1")
builder = read("Builder/MainWindow.xaml.cs")

MS = ["microsoft.com", "windowsupdate.com", "aka.ms"]
DELIVERY_HTTP = {"dl.delivery.mp.microsoft.com", "delivery.mp.microsoft.com"}
def safe_uri(url):
    """Espejo de ConvertTo-SafeMicrosoftUri v5.2.6."""
    u = urlparse(url); host = (u.hostname or "").rstrip(".").lower()
    if u.username or u.password: return None
    if not any(host == d or host.endswith("." + d) for d in MS): return None
    if u.scheme == "http" and host in DELIVERY_HTTP:
        scheme = "http"            # CDN entrega: NO subir a HTTPS
    elif u.scheme == "http":
        scheme = "https"
    elif u.scheme == "https":
        scheme = "https"
    else:
        return None
    if u.port not in (None, 80, 443): return None
    return f"{scheme}://{host}{u.path}"

# Mock catalogo realista: http delivery + Sha256 + Size (sin Sha1)
catalog = """<MCT><Catalogs><Catalog><PublishedMedia><Files>
<File><LanguageCode>es-es</LanguageCode><Architecture>x64</Architecture>
<Edition>Professional</Edition>
<FileName>26300.9711_es-es.esd</FileName>
<FilePath>http://dl.delivery.mp.microsoft.com/filestreamingservice/files/46f6b336/26300.9711_es-es.esd</FilePath>
<Sha256>31927df8c4d5d7c0c84ef589fdf780f5de7db475a51568317e26e4299443eae0</Sha256>
<Size>6320264916</Size></File>
</Files></PublishedMedia></Catalog></Catalogs></MCT>"""
f = ET.fromstring(catalog).find(".//File")
check("Mock: ESD http delivery se mantiene http (no HTTPS)",
      safe_uri(f.findtext("FilePath")) ==
      "http://dl.delivery.mp.microsoft.com/filestreamingservice/files/46f6b336/26300.9711_es-es.esd")
check("Mock: catalogo trae Sha256 y Size", len(f.findtext("Sha256")) == 64 and int(f.findtext("Size")) > 6_000_000_000)
check("http otro host Microsoft sube a HTTPS",
      safe_uri("http://download.microsoft.com/x.cab") == "https://download.microsoft.com/x.cab")
check("https delivery aceptada si algun dia existe",
      safe_uri("https://dl.delivery.mp.microsoft.com/x.esd") is not None)
for bad in ["http://evil-microsoft.com/x.esd", "http://microsoft.com.evil.com/x.esd",
            "http://user@dl.delivery.mp.microsoft.com/x.esd",
            "ftp://dl.delivery.mp.microsoft.com/x.esd",
            "http://dl.delivery.mp.microsoft.com:8080/x.esd",
            "http://delivery.mp.microsoft.com.evil.com/x.esd"]:
    check(f"Rechaza {bad}", safe_uri(bad) is None)
# Redirecciones simuladas: cada salto debe pasar safe_uri
for loc in ["http://dl.delivery.mp.microsoft.com/filestreamingservice/files/x/y.esd",
            "https://delivery.mp.microsoft.com/x.esd"]:
    check(f"Redirect valida {urlparse(loc).hostname}", safe_uri(loc) is not None)
check("Redirect a tercero rechazada", safe_uri("https://cdn.example.com/y.esd") is None)

for text in ["MicrosoftDeliveryHttpHosts", "Test-MicrosoftDeliveryHttpHost",
             "curl.exe", "--continue-at", "--location", "--head",
             "Accept-Ranges", "Invoke-SafeMicrosoftDownloadCurl",
             "Invoke-SafeMicrosoftDownloadRange", "DefaultWebProxy",
             "Sha256", "SHA256 verificado", "ExpectedSize",
             "Format-DownloadException", "WebExceptionStatus",
             "Parcial conservado"]:
    check(f"Get-Win11ESD contiene {text}", text in esd)
check("Sin --insecure en argumentos curl ESD", '"--insecure"' not in esd)
check("Sin subida HTTPS incondicional de delivery",
      'Scheme -eq "http" -and (Test-MicrosoftDeliveryHttpHost' in esd)
check("Builder sin mensaje generico proxy/firewall en ESD",
      "comprueba la conexión a Internet, el proxy/firewall" not in builder.lower()
      and "detalle real (host, HTTP, curl" in builder)
check("Version 5.2.6 Builder", "<Version>5.2.6</Version>" in read("Builder/ZeroDeploy.Builder.csproj"))
check("Version 5.2.6 UI", "<Version>5.2.6</Version>" in read("ZeroDeploy.UI.csproj"))
check("LEEME 5.2.6 explica HTTP delivery", "5.2.6" in read("LEEME.txt") and "dl.delivery" in read("LEEME.txt"))

if os.environ.get("ZERODEPLOY_LIVE_ESD_TEST") == "1":
    url = ("http://dl.delivery.mp.microsoft.com/filestreamingservice/files/"
           "46f6b336-bdd0-4633-93d9-c0becbccf712/"
           "26300.9711.261011-1601.26h2_ge_release_svc_refresh_CLIENTCONSUMER_RET_x64FRE_es-es.esd")
    req = Request(url, method="HEAD")
    with urlopen(req, timeout=30) as r:
        check("LIVE HEAD http delivery 200", r.status == 200, str(r.status))
        check("LIVE Content-Length 6320264916", r.headers.get("Content-Length") == "6320264916",
              str(r.headers.get("Content-Length")))
        check("LIVE Accept-Ranges bytes", r.headers.get("Accept-Ranges") == "bytes")
    req = Request(url, headers={"Range": "bytes=0-1023"})
    with urlopen(req, timeout=30) as r:
        data = r.read()
        check("LIVE Range 206 y 1024 bytes", r.status == 206 and len(data) == 1024,
              f"{r.status} {len(data)}")

print(f"\n{len(fail)} fallos" if fail else "\nESD download v5.2.6: TODO OK")
sys.exit(1 if fail else 0)
