# Changelog

Formato Keep a Changelog + SemVer.

## [5.2.7] - 2026-12-24

### Fixed
- Cuenta local: ya no se pierde la clave aleatoria ni existe clave
  conocida por defecto. El Builder permite clave definida por el
  tecnico guardada cifrada DPAPI ligada al perfil (nunca exportada)
  o temporal generada con confirmacion obligatoria de copia antes de
  crear el USB. Proveedor/usuario final fuerzan temporal distinta por
  USB con cambio obligatorio al primer inicio. WinPE muestra la
  temporal una vez y bloquea el reinicio hasta confirmar que se ha
  guardado; el estado local se registra sin la clave.

## [5.2.6] - 2026-12-24

### Fixed
- Descarga ESD: la 5.2.5 forzaba HTTPS sobre dl.delivery.mp.microsoft.com,
  pero ese CDN de Microsoft solo sirve la ESD por HTTP (HTTPS devuelve
  respuesta vacia, verificado en vivo con HEAD/Range; HTTP da 200/206 con
  Accept-Ranges). Ahora se replica el comportamiento probado de OSDCloud
  Save-WebFile y del ZeroDeploy original (WebClient sobre la URL http):
  curl.exe --location sobre la URL original, HEAD previo, reanudacion
  --continue-at - con reintentos, fallback propio con Range si hay proxy
  o no hay curl, y verificacion SHA256 del catalogo (antes solo SHA1;
  el catalogo actual publica Sha256) mas tamano exacto. Log con host,
  esquema, HTTP, codigo curl, TLS y excepcion interna; retirado el
  mensaje generico de proxy/firewall. Test Tests/Test-EsdDownload526.py
  con mock de catalogo/redirecciones y prueba viva HEAD/Range opcional.

## [5.2.5] - 2026-12-24

### Fixed
- Kit v5.2.5: corregida la descarga de la imagen de Windows. El catalogo
  MCT publica la ESD como http://dl.delivery.mp.microsoft.com/... y la
  validacion la rechazaba como "fuera de Microsoft". Ahora los dominios
  oficiales (microsoft.com, windowsupdate.com, aka.ms) se suben a HTTPS,
  cada redireccion se valida, la descarga es reanudable (.part + Range)
  y el SHA1 del catalogo sigue decidiendo. Mismo criterio en drivers OEM
  (Dell/HP/Lenovo/Microsoft) y en el instalador ADK del Builder.
  Nuevo smoke test de flujo completo (Tests/Test-SmokeFlow525.py) que
  debe pasar antes de entregar un kit.
- Kit v5.2.4: detección ADK/WinPE real por registro KitsRoot10,
  InstallLocation, variables WinPERoot/DandIRoot y rutas personalizadas;
  ADK y WinPE pueden estar en raíces distintas. Ya no se exige
  bootmgfw.efi ni BCD plantilla en la Media del ADK 26100 (basta
  bootx64.efi + boot.sdi; el BCD se crea si falta) ni la ruta por
  defecto. Instalación automática con /installpath de la raíz
  detectada, espera de verificación y reparación del componente
  incompleto sin desinstalar nada.
- Kit v5.2.4: el Builder se abre directamente con doble clic en
  ZeroDeploy.Builder.exe (icono, manifiesto administrador y metadatos
  de producto/versión 5.2.4). Retirado el lanzador .cmd del kit;
  LEEME.txt profesional e instalador con acceso directo en escritorio
  y menú Inicio por defecto.
- Kit v5.2.2: corregido NullReferenceException de arranque
  (ApplyBackupPlanState durante InitializeComponent).
- Kit v5.2.1: Builder y UI self-contained (sin exigir .NET Desktop Runtime), arranque con log y errores visibles, pasos de inicio protegidos y lanzador ABRIR-ZeroDeploy-Builder.cmd.
### Added
- Integración v5.2 de licencias: contrato único Free/Pro Tech/Pro MSP en
  CloudApi, Builder y WinPE; entitlement USB (scope=usb) ligado a
  profileHash (bytes exactos de usb-profile.json) + usbIdHash + modo,
  preemisión offline supplier/enduser y gracia workshop firmada.
  Servicio aún no desplegado (placeholder); sin cuentas ni publicación.
- Repo profesional, CI, instalador, release reproducible y SBOM.
- Matriz ENS/ISO 27001, gap analysis y evidencias.
- Licencia Pro firmada por servidor y consumo online en curso.

## [0.5.2-alpha.1] - 2026-12-24
### Added
- Baseline profesional del producto USB-first Free/Pro.
- Auditoría v5.1: disco destino seguro, manifiesto firmado, backup protegido y drivers OEM verificados.
### Security
- Pro de laboratorio separado de Pro comercial; no vender restricciones offline como control fuerte.
