# Arquitectura v5 — Windows Setup + autounattend (ruta preparada)

## Estado

El kit **v4 sigue siendo el flujo activo y no se ha roto**: WinPE + GUI
HTA + perfil USB firmado + contador, aplicando `install.esd/wim` con
DISM (`WinPE\Apply-ZeroDeployImage.ps1`), fase 1 **sin reinicio
automático**, espera de Wi-Fi y reanudación postinstalación intactas.

La v5 simplifica el motor a **selector + límites + drivers + espera de
red + reanudación + logs + gating Pro**, delegando en **Windows Setup**
lo que hoy hacemos a mano. Esta entrega deja la ruta preparada y
documentada; activarla exige validar Setup en hardware real (ver
"Activación" abajo). Si `apps.json` llevara `"deploymentMode": "setup"`,
el motor actual lo registra en log y continúa con DISM v4 sin cambios
(fail-safe, nunca a medias).

## Qué deja de hacer el motor (lo hace Windows Setup)

| Hoy (v4, a mano) | v5 (Setup + autounattend) |
|---|---|
| `diskpart` clean/GPT/EFI/MSR/Windows | `DiskConfiguration` en `autounattend.xml` |
| Elegir índice de edición en el WIM/ESD | `ImageInstall/OSImage/InstallFrom` (`/IMAGE/NAME`) |
| `dism /Apply-Image` | Setup aplica la imagen |
| `bcdboot` UEFI | Setup configura el arranque |
| Copiar `unattend.xml` a Panther y sustituir nombre | Pases `specialize`/`oobeSystem` del mismo `autounattend.xml` |
| Locale/teclado/zona horaria | `International-Core(-WinPE)` + `TimeZone` |
| Usuario local, AutoLogon, saltar OOBE | `UserAccounts`/`AutoLogon`/`OOBE` |

## Qué sigue haciendo el motor ZeroDeploy

- **Selector**: GUI HTA en WinPE (equipo, disco destino, nombre, salvar
  datos, apps según modo taller/proveedor/usuario).
- **Límites**: verificación del perfil firmado (firma RSA, plan Free/Pro,
  contador ligado a perfil/pendrive, caducidad, fecha del equipo) y
  reserva del uso **antes** de borrar. Mensajes claros antes de borrar
  (usos restantes incluida esta instalación y caducidad, en GUI y en
  `zerodeploy-winpe.log` del USB) y bloqueo con mensaje + log al
  agotarse/caducar, sin borrar nada. Free: taller, máx. 10. Pro:
  proveedor/usuario con límite y/o fecha obligatorios.
- **Drivers**: módulo propio `Drivers\Get-ZeroDeployDrivers.ps1`
  (catálogos OEM Dell/HP/Lenovo, Surface vía catálogo local/WU, caché
  USB por modelo, DISM offline o pnputil online, Windows Update de
  respaldo, mínimos WinPE). Free: básico + WU. Pro: OEM + caché +
  offline. Fallo suave siempre. Ver `Drivers\README.md`.
- **Espera de red y reanudación**: pantalla de espera Wi-Fi/Ethernet,
  estado persistente y reanudación al iniciar sesión de la UI
  postinstalación; drivers online se reprograman vía RunOnce si aún no
  hay red.
- **Logs**: `zerodeploy-winpe.log` y `zerodeploy-drivers.log` en el USB;
  `C:\ZeroDeploy\drivers.log`, `driver-state.json` y log postinstalación
  en el equipo.
- **Backup v5**: perfiles/categorías/destino (USB/externo/red Pro)/
  cifrado Pro con manifiesto SHA256 y verificación, antes de reservar el
  uso y de borrar; si falla o no cabe, confirmación explícita adicional.
  Restauración al perfil nuevo en el primer inicio de sesión manteniendo
  `C:\UsersBackup_Restored`. Ver `README-BACKUP-V5.md`.
- **Pro**: gating en Builder (no tocado aquí), en `Sync-ZeroDeployPack`
  y verificado otra vez en WinPE contra el perfil firmado.

## Piezas nuevas

- `WinPE\Generate-Autounattend.ps1` — genera `autounattend.xml` completo
  (windowsPE/specialize/oobeSystem) con parámetros: nombre, edición,
  locale, teclado, zona horaria, usuario local, clave opcional, disco.
  `-NoDiskConfiguration` genera plantilla segura sin borrado.
- `WinPE\autounattend.xml` — plantilla con los valores por defecto
  (es-ES, Windows 11 Pro, `ZERODEPLOY-PC`, usuario `usuario`/`CHANGE_ME`,
  disco 0). **No** va a la raíz del USB: Setup la detectaría
  automáticamente y borraría el disco sin pasar por la GUI ni por el
  contador. Viaja en `_DeployStage\WinPE\` como referencia.
- `Drivers\` — módulo de drivers + README + mínimos WinPE.
- `Sync-ZeroDeployPack.ps1` copia generador, plantilla y módulo de
  drivers al paquete; la caché OEM de cada USB no se espeja.
- `Build-WinPE.ps1` mete módulo de drivers y generador en `boot.wim` y
  usa `Drivers\WinPE` como drivers base si contiene INF.

## Compatibilidad

- Perfil USB firmado v2, contador y GUI HTA: sin cambios de formato.
- `unattend.xml` v4 (specialize/oobeSystem) sigue usándose en el flujo
  DISM; el `autounattend.xml` v5 reutiliza su misma semántica de
  usuario/OOBE/FirstLogon para que la fase 2 no cambie.
- Modo remoto/RMM (`deploy-meta.json`): intacto, renombrado internamente
  de "datto" a "remote" en los scripts del kit USB. `Stage-ZeroDeploy.ps1`
  y `Export-DattoZip.ps1` son de la vía RMM (fase 2) y quedan **fuera
  del kit USB**; no se han borrado ni se tocan `DattoComponent/`.

## Activación de la ruta Setup (trabajo futuro, no hecho aquí)

1. El USB necesitaría el medio de instalación de Windows completo
   (`setup.exe`, `sources\boot.wim` de Setup, etc.), no solo
   `install.esd` + WinPE propio: revisar tamaño del pendrive y licencias
   de redistribución del medio.
2. En WinPE, tras GUI + reserva de uso, generar el `autounattend.xml`
   con `Generate-Autounattend.ps1` (nombre/edición/disco confirmados),
   colocarlo donde Setup lo lea y lanzar `setup.exe /unattend:...`
   (o reiniciar al medio de Setup). El disco destino confirmado en la
   GUI debe mapearse al `DiskID` de Setup con cuidado: el orden de
   discos puede diferir entre WinPE propio y Setup.
3. Drivers: inyección offline previa ya no aplica igual; usar
   `offlineServicing`/`PnpCustomizationsNonWinPE` con ruta al pack
   cacheado o mantener pnputil en SetupComplete (ya funciona).
4. Fase 1 sin reinicio automático: Setup reinicia por su cuenta; habría
   que decidir si se acepta ese reinicio (tras confirmación destructiva
   en la GUI) o se mantiene DISM para conservar el control total.
5. Validar en hardware real: Secure Boot, BitLocker previo, RST/NVMe,
   edición Home/Pro según clave OEM, y que el contador se reserva una
   sola vez aunque Setup falle a mitad.

Hasta completar eso, DISM v4 es el flujo soportado y `deploymentMode:
"setup"` solo deja constancia en log.
