# Drivers ZeroDeploy — catálogo OEM propio

Implementación propia (sin código ni marca de terceros) del patrón
"catálogo del fabricante → pack del modelo → caché → inyección offline",
consultando directamente los catálogos públicos oficiales de cada OEM.

## Cómo funciona

1. **Detección** (`Get-DeviceIdentity`): `Win32_ComputerSystem`
   (fabricante/modelo), `Win32_ComputerSystemProduct` (nombre/versión/SKU),
   `Win32_BaseBoard` (System Board ID en HP) y `MS_SystemInformation`
   (`SystemSKU` = SystemID en Dell/HP). En Lenovo se extrae el *machine
   type* (4 primeros caracteres del modelo, ej. `20XW`).
2. **Catálogo** según fabricante:
   | Fabricante | Catálogo público oficial |
   |---|---|
   | Dell | `https://downloads.dell.com/catalog/DriverPackCatalog.cab` |
   | HP | `https://ftp.hp.com/pub/caps-softpaq/cmit/HPClientDriverPackCatalog.cab` |
   | Lenovo | `https://download.lenovo.com/cdrt/td/catalogv2.xml` |
   | Surface | Sin catálogo máquina-legible oficial: `surface-catalog.json` local (ver `surface-catalog.example.json`) o caché manual + Windows Update |
   
   Los CAB se expanden con `expand.exe`; el XML se parsea de forma
   defensiva (nombres locales, hijos o atributos) porque el esquema varía
   entre versiones. Se puntúa cada pack: SystemID exacto > nombre de
   modelo, con bonus por SO (Win11/Win10) y penalización a packs WinPE.
   El catálogo se cachea en `Drivers\Catalogs\` (refresco a los 7 días).
3. **Descarga y hash**: el pack se descarga del fabricante y se verifica
   el hash que publique el catálogo (MD5/SHA1/SHA256 según longitud; Dell
   publica MD5, HP según versión, Lenovo no publica → aviso en log).
   Si el hash no coincide, el pack se descarta.
4. **Caché en USB por modelo**: `Drivers\<Fabricante>\<Modelo>\` con el
   pack, `extracted\` y `driver-pack.json`. El segundo equipo igual
   reutiliza la caché sin descargar (clave en taller y sin red).
5. **Inyección offline (WinPE)**: DISM `/Add-Driver /Recurse` sobre la
   imagen aplicada. El pack también se copia a
   `C:\ZeroDeploy\DriverPack\` y se deja `C:\ZeroDeploy\driver-state.json`.
6. **Fase online (SetupComplete)**: `pnputil /add-driver /subdirs /install`
   sobre el pack cacheado (reintentando extracción EXE/MSI ya en Windows)
   y después **Windows Update / Microsoft Update** (COM
   `Microsoft.Update.Session`, `Type='Driver'`) como respaldo universal.
   Sin red (Wi-Fi aún sin conectar) se reprograma vía RunOnce, máx. 3
   intentos; la espera de red/reanudación de la UI postinstalación no se
   toca.
7. **Fallo suave siempre**: cualquier error de catálogo, red, hash,
   extracción o DISM se registra (`zerodeploy-drivers.log` en el USB,
   `C:\ZeroDeploy\drivers.log` online) y el despliegue continúa. El
   script sale con código 0.

## Planes

- **Free**: drivers básicos de la imagen + mínimos WinPE
  (`Drivers\WinPE\`, almacenamiento/red) + Windows Update online.
  Sin catálogo OEM, sin caché, sin inyección offline de pack OEM.
- **Pro** (`pro-lab` hoy): catálogo OEM + caché en USB + inyección DISM
  offline + Windows Update de respaldo.

El plan lo decide el perfil USB firmado verificado en WinPE
(`Apply-ZeroDeployImage.ps1` pasa `-Plan`); en la fase online se lee de
`C:\ZeroDeploy\deploy-meta.json` (fail-closed: Free si no consta). Un
perfil Free que declarara las features `oem-drivers`/`driver-catalog`
sería rechazado en WinPE como función Pro.

## Uso manual

```powershell
# Solo detectar el equipo
.\Get-ZeroDeployDrivers.ps1 -Mode Detect

# Precargar la caché del USB para este modelo (Pro, con red)
.\Get-ZeroDeployDrivers.ps1 -Mode CacheOnly -Plan pro-lab -CacheRoot D:\_DeployStage\Drivers

# WinPE tras aplicar imagen en W:\ (lo hace Apply-ZeroDeployImage.ps1)
.\Get-ZeroDeployDrivers.ps1 -Mode Offline -Plan pro-lab -CacheRoot D:\_DeployStage\Drivers -TargetImagePath W:\
```

## Limitaciones conocidas

- En WinPE puede no haber red (Wi-Fi no suele estar disponible): la
  descarga OEM depende de Ethernet o de la caché previa del USB. Por eso
  la caché por modelo es la vía principal en taller.
- Packs EXE (Lenovo SCCM, SoftPaq HP) a veces no se extraen en WinPE:
  quedan cacheados y se extraen/instalan en la fase online.
- Surface no tiene catálogo oficial máquina-legible; sin
  `surface-catalog.json` manda Windows Update, que en Surface suele
  cubrir bien el hardware.
- Fabricantes sin catálogo soportado (MSI, ASUS, Acer, clónicos…):
  Windows Update + mínimos WinPE.
- No se usa `/ForceUnsigned`: solo drivers firmados del OEM/Microsoft.
