# Auditoría ZeroDeploy v5 → correcciones v5.1

Fecha: 2026-12-24 (noche). Método: inspección de código/scripts y tests
estáticos, sin ejecutar scripts destructivos ni formatear nada. Kit
corregido: `ZeroDeploy-Kit-USB-v5.1.zip`. Regresión:
`Tests/Test-AuditV51Static.py` (todas OK), más suites v5 existentes OK y
Builder/UI/motor compilados Release Windows con 0 errores y 0 avisos.

## Nota v5.2 — integración de licencias (2026-12-24)

Desajustes corregidos entre CloudApi, Builder y WinPE: planes/features/
modos unificados (`free`/`pro-tech`/`pro-msp`, `workshop`/`supplier`/
`enduser`); nuevo `POST /v1/licenses/usb-entitlement` (Bearer Builder)
que emite entitlement `scope=usb` ligado a `profileHash`+`usbIdHash`+
modo (exp 72 h, `jti` registrado/revocable, gracia offline solo
workshop máx. 3/72 h); `profileHash` = SHA256 de los bytes exactos de
`usb-profile.json` en Builder/Sync/Create/WinPE y `usbIdHash` con una
sola fórmula; Builder escribe `entitlement.jwt` y tokens preemitidos
supplier/enduser al crear USB Pro comercial y bloquea con API
placeholder/sin red/sin serie (LAB separado, sin API); manifiesto
firmado cubre entitlement/tokens/config pública y WinPE rechaza
licencia no listada. **Sin servicio activo**: no se abrieron cuentas, no
se gastó, no se publicó; endpoint y clave siguen placeholder y los
precios son hipótesis. Kit `ZeroDeploy-Kit-USB-v5.2.zip` verificado sin
Datto/PDB/clave privada/lab-mode/entitlement ni tokens reales.
Limitaciones: clon sector a sector de tokens preemitidos/gracia antes
de su uso (mitigado por caducidad ≤72 h, liga a pendrive y reconciliación
online), y validación en Windows/WinPE real pendiente de Teo.

## Crítico — corregido

1. **Disco destino = el interno más grande.** Con SSD de sistema + HDD de
   datos, o NVMe oculto tras Intel VMD/RST, WinPE podía borrar el disco
   equivocado sin selector. Ahora: candidatos internos ≥55 GB excluyendo
   USB/SD/MMC/iSCSI/virtual; con varios, taller elige por número/serie/
   volúmenes y proveedor/usuario aborta; identidad (número, serie,
   tamaño, modelo, bus) revalidada justo antes de reservar/borrar.
   Evidencia: `DeployEngine/WinPE/Apply-ZeroDeployImage.ps1`.
2. **`deploy-meta.json` saltaba el perfil firmado.** Su mera presencia
   activaba modo remoto/RMM sin verificar firma, límites ni Free/Pro, y
   formateaba el primer volumen con Windows. Ahora el modo remoto solo se
   activa con `allow-remote-mode.txt` dentro de `boot.wim` (fase 2), Sync
   elimina cualquier `deploy-meta.json` del pack USB, el estado USB se
   renombra a `usb-deploy-state.json` y el módulo de drivers ya no concede
   Pro desde un JSON sin firmar.
3. **`autounattend.xml` borraba el disco 0 por defecto.** Generador seguro
   por defecto: sin configuración de disco salvo
   `-IncludeDiskConfiguration -DiskId <confirmado por serie>`; plantilla
   del kit sin `DiskConfiguration`/`WillWipeDisk`; sin clave local por
   defecto (aleatoria con aviso).

## Alto — corregido

4. **Letras fijas S:/W:** si estaban ocupadas, diskpart fallaba tras el
   `clean`. Ahora letras libres dinámicas, salida de diskpart capturada y
   particiones verificadas (disco, FAT32/NTFS, tipo GPT ESP/Recovery)
   antes de DISM.
5. **Uso consumido sin desplegar / edición equivocada:** preflight
   completo antes de reservar (UEFI, imagen legible, edición exacta —
   ya no cae a índice 1 en silencio—, archivos de fase 2, disco, letras).
   Si falla antes de limpiar el disco, el uso se devuelve
   (`refunded-failed-before-disk-clean`).
6. **Clave local conocida `CHANGE_ME`** entregada en cada equipo. Ahora
   aleatoria por despliegue, mostrada solo en la pantalla final, sin
   registrarla; `SetupComplete.cmd` borra el unattend de Panther y aplica
   ACL restrictivas a `C:\ZeroDeploy`, `C:\ProgramData\ZeroDeploy` y
   `C:\UsersBackup_Restored`.
7. **PIN de salida IT en texto plano** en el USB: ahora solo viaja su
   hash SHA-256 (Builder, Sync y UI coherentes).
8. **Firma de backup no verificada en WinPE:** se verifica
   `backupSignature` contra la clave fijada en `boot.wim`; la política de
   backup solo sale del objeto firmado, nunca de `apps.json` sin firmar.
   Sin backup firmado, backup desactivado.
9. **Backup podía salvar perfiles de otro disco** si el destino no tenía
   candidato, y el destino externo incluía la ESP del propio pendrive.
   Ambos cerrados: fuente limitada al disco destino y pendrive de
   despliegue excluido de destinos externos.
10. **Restauración con path traversal:** manifiesto con `..`/rutas
    absolutas se salta, destino verificado dentro del perfil y hash del
    manifiesto comprobado.
11. **Cleanup borraba `_DeployStage` en cualquier volumen** (incluido el
    USB conectado) y extendía C: absorbiendo espacio ajeno. Ahora solo
    actúa sobre la partición temporal ShrinkC.
12. **Drivers OEM:** URLs solo HTTPS de Dell/HP/Lenovo/Microsoft; sin hash
    del catálogo el pack se descarta salvo EXE/MSI con firma válida del
    fabricante; EXE/MSI sin firma del fabricante no se ejecutan; XML sin
    DTD/XXE; protección zip-slip.
13. **ESD de Windows:** descarga final solo desde Microsoft HTTPS,
    atómica a `.part`, SHA1 del catálogo verificado (o lectura DISM) y
    XML sin DTD. Una descarga parcial ya no sobrescribe un ESD bueno.
14. **Creación USB:** preflight de tamaños (boot.wim en ESP, pack en
    datos) antes de limpiar, pack no puede vivir en el pendrive destino,
    serie/tamaño esperados desde el Builder y revalidación justo antes de
    `clean`, tipo ESP obligatorio, letra de la ESP retirada al terminar,
    administrador exigido. El Builder ya no autoselecciona pendrive si
    hay varios y muestra la serie.
15. **BitLocker/UEFI:** WinPE debe arrancar en UEFI o aborta sin borrar;
    BitLocker bloqueado en el destino exige confirmación reforzada;
    `WinPE-SecureStartup`/`EnhancedStorage` obligatorios al construir
    boot.wim; fallo inyectando drivers WinPE = error de construcción.
16. **Arranque interno:** EFI 512 MB, partición Recovery de 1 GB con
    WinRE registrado (`reagentc`), BCD interno verificado y fallback
    `\EFI\Boot\bootx64.efi` en la ESP interna por si se pierde NVRAM.

## Medio — corregido

17. Contador USB vinculado fail-closed: borrar los identificadores del
    contador ya no salta la comprobación (sigue sin firmar: un clon sector
    a sector lo duplica; control fuerte = créditos online, fase 2).
18. Contraseña de dominio fuera de la línea de comandos (entorno del
    proceso hijo). HTA sin `eval` (`JSON.parse`). Logo solo dentro de
    PostInstall. Perfiles importados validados (rutas locales relativas,
    sin traversal). Clave de firma con ACL solo para el usuario. ADK:
    temporal aleatorio y cadena de firma completa, no solo el sujeto.
    WinPE se reconstruye si cambian backup/drivers/generador/Build-WinPE/
    drivers WinPE. Cero apps seleccionadas = completo explícito.
    Temporales de Build-WinPE aleatorios.

## Pendiente — requiere hardware/Windows real (Teo)

- Validar en VM y en el HP: selector multi-disco, letras dinámicas,
  Recovery/WinRE, fallback EFI, clave aleatoria en pantalla final,
  confirmación BitLocker, arranque UEFI/Secure Boot y error 0xc000000f.
- Drivers Intel RST/VMD: `DeployEngine/Drivers/WinPE` sigue sin INF de
  almacenamiento incluidos; si un equipo en modo RAID no ve el NVMe,
  WinPE ahora aborta sin borrar en vez de elegir otro disco, pero hay
  que decidir incluir drivers RST firmados o exigir modo AHCI/NVMe.
- HTA, ADK/UAC, instalación silenciosa, Wi-Fi sobre UI bloqueada,
  reanudación y winget real tras conectar: sin validar desde Linux.
- Sintaxis PowerShell: no hay `pwsh` en la VM; validación estática y de
  llaves, ejecución real pendiente en Windows.
- Pro sigue siendo laboratorio local sin licencia comercial ni pagos;
  contador offline manipulable por clonación. Antes de vender: propiedad
  del código creado en el trabajo, firma de código y créditos online.
- Matching de modelo OEM por substring y caché `extracted` reutilizada:
  riesgo de pack equivocado mitigado por hash/firma, pero conviene
  endurecer el matching con datos reales Dell/HP/Lenovo.

## Segunda pasada (seguridad + drivers/red) — corregido

- **Manifiesto de paquete firmado:** el Builder firma SHA256 de todo
  PostInstall/WinPE/script de drivers/perfil (`pack-manifest.json`) y
  WinPE lo verifica antes de ejecutar/copiar, rechazando ejecutables
  extra fuera del manifiesto. Editar apps.json o un script en el
  pendrive invalida el USB.
- **Catálogo Free cerrado** por ID+wingetId en Builder, Sync y WinPE;
  winget/choco IDs validados y entrecomillados; instalador local
  confinado al paquete; sin `--ignore-checksums` ni bootstrap Chocolatey
  con Invoke-Expression (solo si ya está instalado); cancelar mata el
  árbol de proceso; argumentos de instalador no se registran.
- **Estado final compuesto:** completo exige apps + drivers no
  pendientes; Cleanup bloquea sin estado, con estado incompleto o con
  drivers pendientes; segunda instancia sale con código 3 (nunca 0);
  FirstLogon sin UI = incompleto sin limpieza; modo UI fail-closed
  (sin modo válido no se salta sin red).
- **Build-WinPE atómico** a temporal con validación de contenido antes
  de reemplazar boot.wim; robocopy de PostInstall verificado (fase 1 no
  se da por buena si falta UI/apps).
- Destino externo de backup confinado a USB distinto de pendrive y
  destino; ExtraPaths solo taller con denylist de credenciales/sistema;
  parámetros KDF del backup con límites; ProfileId importado siempre
  nuevo y saneado en rutas; confirmaciones destructivas con «No» por
  defecto; temporal Wi-Fi aleatorio y SSID escapado; Sync limpia restos
  Pro/stale del pack (DriverPack, Branding, estados).

## Límites comerciales que NO se pueden cerrar en local

- **Pro sigue autoactivable** (pro-lab de laboratorio) y la clave de
  firma es local: la firma prueba «lo creó este Builder», no un derecho
  comercial. Antes de cobrar: licencia firmada por servidor con clave
  fuera del cliente.
- **Contador/caducidad offline disuasorios:** clon sector a sector,
  foto del contador o recrear USB los saltan. Límite real = consumo en
  servidor al desplegar.
- No entregar USB proveedor/usuario como medio restringido fuerte hasta
  tener licencias online; venderlo como laboratorio/piloto asistido.
