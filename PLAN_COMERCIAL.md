# ZeroDeploy comercial — plan de trabajo de Muse

## Regla de trabajo

Muse hace el trabajo de código, limpieza, arquitectura, documentación y
empaquetado en su computadora. Teo solo prueba los resultados compilados en
Windows/VM/equipos reales y decide cuentas, precios y permisos.

> **Orden vigente (giro USB-primero aprobado por Teo, 2026-12-24):** el
> producto es el USB Free/Pro. Datto/RMM y la nube de licencias/créditos
> (Fase 4 y parte de la Fase 6) quedan como **fase 2**, tras validar el USB.
> Las fases siguientes se conservan como histórico; manda la sección final
> «Kit USB v5 aprobado por Teo».

## Fase 1 — Limpieza comercial (en curso)

- [x] Copia separada sin pack generado ni instaladores de empresa.
- [x] Fuera PDB, assets corporativos e instalador de empresa.
- [x] PIN, dominio y contraseñas de plantilla neutralizados.
- [x] Referencias directas a la empresa eliminadas de la copia genérica.
- [x] Restos específicos revisados: cliente VPN configurable por variable
      de entorno `ZERODEPLOY_VPN_EXE` (sin ruta de proveedor en el código),
      logo corporativo retirado y logo por defecto genérico en el modelo.
      Quedan nombres de productos antivirus/VPN solo como patrones técnicos
      de detección y exclusión de drivers, sin datos de empresa.
- [x] Escaneo final de secretos y datos internos (2026-12-24): sin
      referencias a la empresa, sin secretos asignados en código/config y
      contraseñas de plantilla neutralizadas. Las URLs restantes son de
      Microsoft/GitHub/Chocolatey y espacios de nombres XML.
- [x] Compilación verificada en Linux con .NET SDK 8.0.428 y
      `EnableWindowsTargeting`: Builder y UI compilan en Release con
      0 errores y 0 avisos. La ejecución y el despliegue se prueban en
      Windows/VM.

## Fase 2 — Motor compilado (esqueleto creado 2026-12-24)

- [x] Esqueleto en `Engine/`: `ZeroDeploy.Engine.Core` (net8.0),
      `ZeroDeploy.Staging` y `ZeroDeploy.WinPE` (net8.0-windows, consola).
      Los tres compilan en Release con 0 errores y 0 avisos.
- [x] CLI con dry-run por defecto, `--execute`, `--profile` y `--log`;
      códigos de salida pensados para RMM.
- [x] Contrato de perfil firmado con caducidad/usos y verificación
      SHA-256 + ECDSA P-256 (`IProfileVerifier`) preparada.
- [x] Log estructurado JSON-lines y mapa de fases con su origen en los
      `.ps1` actuales. Las fases destructivas se niegan a ejecutarse
      (salida 10) hasta migrarlas y probarlas en VM.
- [ ] Migrar fases de solo lectura: prechequeo, localizar staging, modo.
- [ ] Migrar copia de pack con hash y exportación de drivers.
- [ ] Migrar BCD/bootsequence, preparación de disco y aplicación de imagen.
- [ ] Builder sin scripts externos con lógica clave.
- [ ] Firma de código Authenticode de los ejecutables.

## Fase 3 — USB vendible

- [ ] Perfil firmado con caducidad y límite de usos.
- [ ] Créditos offline de corta duración y activación online.
- [ ] Actualizador de USB y registro de despliegues.
- [ ] Instalador firmado y guía de técnico.

## Fase 4 — RMM premium

- [ ] Bootstrap mínimo para Datto/PCSM.
- [ ] API ligera de licencias y créditos.
- [ ] Token de un solo uso y descarga del motor firmado.
- [ ] Resultado y logs de vuelta en el RMM.

## Fase 5 — Validación comercial

- [ ] Landing y precios.
- [ ] Demo USB y demo RMM.
- [ ] Entrevistas con MSP/talleres y piloto pagado.

## Lo que Teo tendrá que probar

- Ejecutables compilados en Windows.
- VM con snapshot y equipos reales de laboratorio.
- WinPE/ADK, Datto/PCSM, BitLocker, drivers y arranque UEFI.
- Nada de despliegues reales hasta que la fase de prueba esté cerrada.

## Rediseño de interfaz — 2026-12-24

- [x] Sistema visual común en Builder y UI post-instalación: azul de acento
      coherente con la marca blanca por defecto, barra lateral azul marino,
      fondo claro azulado, tarjetas blancas con sombra suave y esquinas
      redondeadas.
- [x] Tipografía Segoe UI Variable, títulos mayores con subtítulo explicativo
      por sección y jerarquía de etiquetas más clara.
- [x] Botones primarios/secundarios y navegación con esquinas redondeadas,
      estados hover/deshabilitado y foco visible en campos de texto.
- [x] Campos, combos y listas con estilo uniforme; selección de apps con
      resaltado suave.
- [x] Consola del Builder con cabecera «Registro de actividad» y pasos de la
      UI post-instalación en pastillas más amplias; barra de progreso más
      gruesa.
- [x] Builder y UI compilan en Release para Windows con 0 errores y 0 avisos.
- [x] Prueba publicable del Builder en `ZeroDeploy-Prueba-UI.zip`.

## Segmentación Intune/Datto (aclaración 2026-12-24)

- Cliente con Intune + Autopilot bien montado y agente Datto como app
  obligatoria: ZeroDeploy no aporta despliegue; Intune ya recupera el equipo.
  Como mucho, auditoría/prechequeo.
- Cliente con licencias Intune pero equipos no registrados en Autopilot o
  perfiles incompletos: ZeroDeploy actúa como puente de migración, recoge el
  hash, ayuda a registrar y deja el equipo recuperable en el futuro.
- Cliente solo Datto/PCSM sin MDM: mercado principal del despliegue remoto.
- Cliente con dominio local, proveedor sin VPN o taller: USB y despliegue
  local con perfil firmado.

## Flujo USB de un clic — 2026-12-24

- [x] Botón principal «Crear USB listo para desplegar»: guarda configuración,
      sincroniza el paquete, descarga el ESD solo si falta, construye WinPE
      solo si falta o está desactualizado respecto a
      `Apply-ZeroDeployImage.ps1`, reverifica el pendrive seleccionado y crea
      el USB tras confirmación clara de borrado.
- [x] Progreso por pasos (1/6 a 6/6) en la pestaña USB y en el Registro de
      actividad; estado del motor con Windows, WinPE y ADK.
- [x] Preflight antes de descargar: pendrive seleccionado, tamaño mínimo,
      scripts del motor y Windows ADK/complemento WinPE. Si falta ADK o falla
      la descarga/sincronización/WinPE, error accionable y pendrive intacto.
- [x] Botones manuales de descarga, WinPE, sincronización, importación y
      Datto conservados como opciones avanzadas.
- [x] Builder y UI compilan en Release para Windows con 0 errores y
      0 avisos; kit de prueba actualizado en `ZeroDeploy-Kit-USB-v2.zip`.

## Arquitectura Datto comercial (aclaración 2026-12-24)

No vender el PS1 ni obligar a resubir ZIPs a Datto en cada cambio.

Modelo recomendado inicial:
- Componente Datto estable y mínimo: bootstrap PowerShell genérico, instalado una vez.
- Configurador conectado a licencia/nube: perfiles por cliente, aplicaciones, límites y créditos.
- Al lanzar el componente, el bootstrap valida licencia, descarga motor compilado y perfil firmado con token de un solo uso, verifica firma/hash y ejecuta el staging.
- Actualizaciones del motor en la nube con versiones y rollback; Datto no se toca salvo cambios del bootstrap.
- PowerShell visible solo como lanzador; lógica en ejecutables compilados.

Opción posterior: agente ZeroDeploy permanente instalado vía Datto para inventario, prechequeo y trabajos programados. No empezar por ahí: implica servicio, autoactualización, seguridad y confianza propios de un mini-RMM.

## Modelo operativo acordado (2026-12-24)

Teo actúa como CEO: aporta idea, financiación y decisiones finales de cuentas, gasto, precio y permisos.
Muse lleva el proyecto: producto, código, web, proveedores, documentación, soporte técnico y preparación comercial.
Muse no abrirá cuentas, gastará dinero, firmará contratos ni contactará clientes sin aprobación de Teo.
Soporte inicial: asíncrono en horario laboral, Muse diagnostica con logs y prepara correcciones/respuestas; Teo aprueba lo delicado y escala urgencias.

## Fase 6 — Plataforma comercial prototipo (2026-12-24)

Estado: construida localmente, **sin publicar, sin cuentas y sin gasto**.

- [x] `CloudApi/`: prototipo Workers + D1 + R2 sin dependencias externas.
      Activación de licencia, créditos/ledger, token de despliegue de un solo
      uso, manifiesto firmado ECDSA P-256 con sobre ES256 para el bootstrap,
      resultado de despliegue, idempotencia, rate limiting básico y auditoría.
      Tests locales: 10/10.
- [x] `Fase2-Datto-RMM/RmmBootstrap/` (movido en v5; antes `RmmBootstrap/`): bootstrap PowerShell genérico para Datto/PCSM y otros
      RMM. Se instala una vez; DryRun por defecto; verifica firma y SHA-256
      con fallo cerrado; no formatea ni reinicia; actualiza el motor desde la
      nube sin resubir ZIPs. Pendiente validar sintaxis/ejecución en Windows.
- [x] `Website/`: landing en español para MSP pequeños, precios como hipótesis
      en validación, FAQ y límites honestos. Paquete estático listo para
      Cloudflare Pages gratuito en
      `~/workspace/ZeroDeploy-Website-CloudflarePages.zip`; comparativa y pasos
      en `Website/PUBLICACION_CLOUDFLARE_PAGES.md`. Sigue con `noindex` y
      formulario demo hasta aprobación de Teo.
- [x] `Operations/`: soporte asíncrono, proveedores/cuentas, validación con
      10 MSP/talleres, riesgos legales/IP y checklist de lanzamiento.

### Decisiones pendientes de Teo

1. Propiedad/permiso del código creado en el trabajo o reescritura limpia.
2. Nombre/marca, dominio y si la web sale primero en `*.pages.dev` gratuito.
3. Cuenta Cloudflare a su nombre/entidad y aprobación para crear Pages,
   Workers, D1 y R2. Muse no abre cuentas ni guarda contraseñas.
4. Precio de piloto y modelo: créditos, suscripción MSP o ambos.
5. Entidad fiscal, Stripe vs merchant of record, facturación e impuestos.
6. Firma de código y correo de soporte.
7. Lista/canal de 10 MSP/talleres para validar y OK para contactar.
8. Política de créditos/reembolsos, retención de logs y SLA inicial.

### Orden de ejecución recomendado

1. Teo prueba USB/Builder en laboratorio y valida que el despliegue funciona.
2. Resolver propiedad/IP antes de vender o enseñar código a terceros.
3. Publicar landing en Cloudflare Pages gratuito con subdominio `*.pages.dev`
   tras OK de Teo; dominio propio después si valida interés.
4. Entrevistar 10 MSP/talleres y buscar 1-3 pilotos pagados.
5. Desplegar API en Cloudflare solo para pilotos, con URLs firmadas R2 y
   clave pública fijada en bootstrap/motor.
6. Probar bootstrap Datto/PCSM en VM/laboratorio en DryRun y después Execute.
7. Migrar fases reales del motor compilado y firmar ejecutables antes de
   producción con clientes.

## Kit USB v3 — GUI WinPE, modos y arranque UEFI (2026-12-24)

- [x] Builder con tipo de USB: taller/técnicos con selector de apps en WinPE;
      proveedor y usuario final con apps fijas y límite obligatorio de
      instalaciones y/o fecha. Resumen visible antes de crear el USB.
- [x] Perfil USB firmado RSA PKCS1/SHA256. La clave privada queda en la
      carpeta del Builder (`.zerodeploy-usb-signing-key.pkcs8`, no va en el
      kit ni en el pendrive) y la pública va fijada dentro de `boot.wim`.
      WinPE verifica firma, caducidad, contador y ligadura al pendrive con
      fallo cerrado. El uso se reserva tras confirmar el borrado y antes de
      limpiar el disco.
- [x] GUI WinPE HTA a pantalla completa, azul marino/blanco: marca, tarjeta
      de equipo (modelo, serie, disco, TPM, Secure Boot y red si se detectan),
      timeline de 6 fases, porcentaje grande, barra segmentada, acción actual,
      tiempo transcurrido y registro en vivo con autoscroll. Adaptada a
      1024x768 y 1920x1080. WPF no se usa por no estar soportado en WinPE.
- [x] Paquetes WinPE: HTA, SecureStartup, EnhancedStorage, FMAPI y
      FontSupport-WinRE si existen, además de PowerShell/DISM/Storage/WMI.
- [x] USB GPT/UEFI reforzado: partición EFI System FAT32, fallback
      `\EFI\Boot\bootx64.efi`, `\EFI\Microsoft\Boot\bootmgfw.efi`, BCD
      reconstruido y verificado contra `sources\boot.wim`/`boot\boot.sdi`,
      y partición NTFS de datos. Sustituye el esquema MBR anterior.
- [x] Fin de fase 1 sin reinicio ni apagado automático: pantalla
      «Fase 1 del despliegue finalizada sin errores» con resumen y botón
      «Reiniciar ahora». En error: código, paso, log y espera de acción.
      `startnet.cmd` deja consola abierta si el motor sale.
- [x] Documentación HP/UEFI/TPM/BitLocker en `LEEME-PRUEBA-USB.txt`:
      Esc/F9, entrada UEFI, Secure Boot, clave de recuperación antes de
      cambios y diagnóstico prudente de `0xc000000f`.
- [x] Builder, UI y motor compilado Release Windows: 0 errores, 0 avisos.
      Pruebas estáticas en `Tests/Test-UsbKitStatic.py`.
- [x] Kit de prueba: `~/workspace/ZeroDeploy-Kit-USB-v3.zip`, sin PDB,
      clave privada, perfil generado ni contador.
- [ ] Validación pendiente de Teo en Windows/VM/HP real: ADK construye
      WinPE, GUI HTA carga, modos/límites, arranque UEFI HP y botón final.
- Limitación offline: firma y contador frenan edición casual y reutilización
  simple, pero un clon sector a sector o el acceso a Builder+clave puede
  duplicar/recrear USB. Control fuerte = créditos online de la API.

## Giro USB-primero aprobado por Teo (2026-12-24)

Decisión: centrarse primero en USB y aparcar Datto/RMM como **fase 2**.
Motivos: menos nicho, menos dependencia de entornos de prueba ajenos y más
fiabilidad demostrable. Público: talleres, técnicos, MSP pequeños e IT.

### Modelo Free / Pro (en validación)

- **Free:** Windows desatendido desde USB, nombre de equipo, usuario local,
  aplicaciones predefinidas/winget elegibles en WinPE, **un perfil**, marca
  ZeroDeploy, **10 despliegues por USB/perfil**.
- **Pro:** unión a dominio, scripts e instaladores personalizados, perfiles
  por cliente, marca blanca, USB proveedor/usuario final con límites de
  instalaciones y/o fecha (perfil firmado), drivers propios en el paquete,
  salvar/restaurar datos y soporte asíncrono.
- **Precios hipótesis de validación (no cerrados, sin impuestos):**
  Pro técnico **199 €/año** (rango a contrastar 149–249 €/año);
  Pro MSP **499 €/año** o paquetes por técnicos. Free 0 €.
  Nada se cobra sin propuesta y aceptación previas.

### Hecho vs roadmap (no prometer lo no implementado)

| Función | Estado real |
|---|---|
| USB taller/proveedor/usuario, perfil firmado, límites uso/fecha | En kit v3, pendiente validación laboratorio de Teo |
| GUI WinPE, selector de apps (taller), apps fijas (proveedor/usuario) | En kit v3, pendiente validación |
| Nombre de equipo, usuario local, apps winget/catálogo | En producto, pendiente validación |
| Marca blanca (logo/nombre/colores), dominio por defecto + diálogo de unión, scripts/instaladores personalizados | En Builder/UI, pendiente validación; gating Free/Pro en implementación |
| Salvar datos en WinPE → USB y restaurar en `UsersBackup_Restored` | En código, **pendiente validación laboratorio**; no sustituye copia verificada |
| Registro en vivo WinPE + `winpe-status.json` + resumen fase 1 | Hecho |
| Informe formal exportable de despliegue | **Roadmap**, no implementado |
| Drivers: inyección DISM de drivers incluidos en el paquete | En código si existe carpeta Drivers; paquete propio por modelo en validación |
| BitLocker | **No se activa ni se gestiona**; solo aviso/clave de recuperación |
| Activación online / control fuerte de licencias | Roadmap (USB offline clonable sector a sector) |
| Datto/RMM, bootstrap, créditos en nube | **Fase 2** (prototipos locales conservados, no es el producto hoy) |

### Orden de ejecución vigente

1. Teo valida kit USB v3 en laboratorio (Free y Pro según
   `LEEME-PRUEBA-USB.txt`): arranque UEFI, modos/límites, datos, dominio
   de laboratorio, marca blanca.
2. Gating Free/Pro en Builder/DeployEngine coherente con la tabla anterior
   y con la web (otro agente; no duplicar aquí).
3. Resolver propiedad/IP antes de vender o enseñar código a terceros.
4. Validación comercial USB: entrevistas a talleres/técnicos/MSP
   (`Operations/VALIDACION_MSP.md`) contrastando Free/Pro y 199/499 €/año
   frente a OSDCloud gratuito, NTLite e iiDeploy con honestidad.
5. Publicar landing USB-primero (Cloudflare Pages) solo con OK de Teo;
   sigue `noindex` + formulario demo hasta entonces.
6. Pilotos pagados pequeños; después, firma de código, cobro y soporte.
7. **Fase 2 (solo si el USB valida):** Datto/RMM reutilizando el motor,
   API de licencias/créditos y activación online.

### Decisiones pendientes de Teo

1. Propiedad/permiso del código creado en el trabajo o reescritura limpia.
2. Nombre/marca, dominio y publicación web (`*.pages.dev` o dominio propio).
3. Precios finales tras validación: Pro técnico dentro/fuera de 149–249 €/año,
   Pro MSP 499 €/año vs paquetes, qué cuenta como despliegue en límites.
4. Límites Free definitivos (10 despliegues, 1 perfil) y si Free lleva registro.
5. Entidad fiscal, Stripe vs merchant of record, facturación e impuestos.
6. Firma de código y correo de soporte; política de reembolsos y SLA (defecto: no).
7. Lista/canal de talleres/MSP para validar y OK para contactar.
8. Cuándo (si acaso) arranca la fase 2 Datto/RMM.

## Idea posterior: componente Datto dominio + perfil

Automatizar unión a dominio y traspaso de perfil de usuario como módulo/componente con configurador, no como PS1 suelto.
- Dominio: requiere red/VPN alcanzable al DC, credenciales seguras, nombre, OU y reinicio controlado.
- Perfil: USMT o copia selectiva de carpetas, navegadores, impresoras, Outlook/OneDrive y ajustes; cuidado con SID, tamaño, cifrado y datos sensibles.
- Encaja como módulo Pro o producto hermano tras validar USB.
- Escenario principal dominio/perfil: adquisición de empresa, unir equipos al dominio comprador y aplicar políticas sin reinstalar, preservando perfil de usuario. Segundo escenario: renovación de equipos, traspaso de PC viejo a nuevo.

## Kit USB v4 — Free/Pro y postinstalación sin red (2026-12-24)

- [x] Gating Free/Pro implementado: Free taller, 1 perfil, marca ZeroDeploy,
  máximo 10 despliegues por USB/perfil firmado v2, solo catálogo
  predefinido Winget; Pro de laboratorio local desbloquea dominio, marca
  blanca, scripts/instaladores, escritorio y USB proveedor/usuario con
  límites. Sin pagos ni activación real todavía.
- [x] Web y documentación reposicionadas a USB primero; Datto/RMM fase 2.
  Precios hipótesis: Pro técnico 199 €/año, Pro MSP 499 €/año o paquetes.
- [x] Corrección postinstalación sin WiFi/red tras prueba real de Teo:
  espera conexión con diagnóstico y botones WiFi/Ethernet/reintentar,
  reintentos winget con backoff, estado persistente y reanudación al
  iniciar sesión, final completo/incompleto honesto. Saltar apps de red
  solo en taller con confirmación; proveedor/usuario no salta en silencio.
- [x] Builder, UI y motor compilados Release Windows 0 errores/avisos;
  pruebas estáticas OK. Kit: `~/workspace/ZeroDeploy-Kit-USB-v4.zip`.
- [ ] Validación de Teo en laboratorio: Free 10, Pro proveedor, prueba sin
  WiFi, posponer/reiniciar/reanudar, HP UEFI y final WinPE manual.


## Kit USB v5 aprobado por Teo (2026-12-24)

Decisión v5: **USB primero Free/Pro**; Datto/RMM **separado como fase 2
fuera de la herramienta USB**. `DattoComponent/` y `RmmBootstrap/` se han
movido a `Fase2-Datto-RMM/` (con README de separación). No van en el kit
USB ni en el pendrive; la comprobación «sin Datto en el kit» se hace en el
empaquetado. `DeployEngine/Stage-ZeroDeploy.ps1` no se mueve (puede usarlo
el USB) y `DeployEngine/Export-DattoZip.ps1` queda pendiente de retirada
por el agente de código porque el Builder aún lo referencia, igual que el
botón «Abrir carpeta DattoComponent» que apunta a la ruta antigua.

### Alcance v5

- **Perfiles guardables:** guardar, cargar, duplicar, exportar e importar
  perfiles (marca, apps, dominio, tipo de USB, límites). Free: un perfil
  guardado. Pro: perfiles por cliente. Importar no salta el gating ni las
  restricciones del USB creado.
- **Catálogo de drivers OEM Pro:** elegir fabricante/modelo y descargar o
  incluir el paquete OEM, además de drivers propios inyectados con DISM.
  Free: drivers incluidos en Windows/la imagen, sin catálogo OEM ni
  paquetes propios. Cobertura por modelo en validación; no prometer un
  modelo sin probarlo.
- **Apartado 3 sin botones redundantes:** estado/prerrequisitos y
  edición/versión de Windows; descargar Windows, construir WinPE,
  sincronizar y crear el USB lo hace el flujo único «Crear USB listo».
  Fuera botones manuales duplicados y cualquier exportador Datto.
- **Prerrequisitos ADK/WinPE detectados e instalables desde Microsoft:**
  el Builder detecta Windows ADK + complemento WinPE de la misma versión y,
  si faltan, ofrece instalación guiada con instaladores oficiales de
  Microsoft. No se redistribuye ADK/WinPE en el kit. Sin prerrequisitos no
  se toca el pendrive.
- **Restricciones usos/fecha:** límite de instalaciones y/o fecha de
  caducidad en el perfil firmado; obligatorio en USB proveedor/usuario
  final Pro, opcional en taller Pro, fijo en 10 en Free. WinPE rechaza
  perfil editado, caducado o sin usos y reserva el uso al confirmar el
  borrado. Limitación offline conocida: clon sector a sector; control
  fuerte = activación online futura.
- **Arquitectura simplificada Setup + autounattend:** WinPE verifica
  equipo/disco/perfil firmado y lanza el Setup oficial de Windows con
  `autounattend.xml`; fase 2 al primer inicio para apps/ajustes. Sustituye
  la aplicación manual de imagen donde sea posible; validar nombre,
  usuario local, edición, drivers y reinicios en laboratorio.

### Hecho vs roadmap v5 (no prometer lo no implementado)

| Función v5 | Estado |
|---|---|
| Perfiles guardables/duplicar/exportar/importar | Aprobado v5; implementación/validación en curso |
| Catálogo drivers OEM Pro | Aprobado v5; cobertura por modelo en validación |
| ADK/WinPE detectados + instalación guiada desde Microsoft | Aprobado v5; validar en PC/VM sin ADK |
| Apartado 3 sin botones redundantes | Aprobado v5; retirar restos Datto del Builder pendiente (código) |
| Setup + autounattend | Arquitectura objetivo v5; validar en laboratorio |
| Datto/RMM | **Fase 2 separada** en `Fase2-Datto-RMM/`; fuera de herramienta y kit USB |
| Activación online / control fuerte | Roadmap |
| Informe formal exportable | Roadmap |
| BitLocker | No se activa ni se gestiona |

### Orden vigente v5

1. Implementar/validar v5 en laboratorio según `LEEME-PRUEBA-USB.txt`:
   perfiles, prerrequisitos ADK/WinPE, apartado 3, drivers OEM Pro,
   restricciones usos/fecha, Setup + autounattend, prueba sin WiFi.
2. Retirar del Builder los restos Datto (botón/exportador y rutas) y
   verificar en empaquetado que el kit USB no contiene Datto/RMM.
3. Validación comercial Free/Pro y precios hipótesis 199/499 €/año.
4. Web local con `noindex` hasta OK de Teo; nada se publica ni se abren
   cuentas sin su aprobación.
5. Fase 2 Datto/RMM solo si el USB valida.

## Backup de perfil/datos v5
Backup opcional antes de reinstalar: perfiles locales/dominio, carpetas,
favoritos, firmas Outlook, impresoras y ajustes seguros; destino USB/externo/
red, manifiesto/hash, verificacion y restauracion al perfil nuevo. Free
basico a USB; Pro completo con cifrado y red. Sin promesas de contrasenas,
certificados ni OneDrive solo-nube. Fallo de backup bloquea borrado sin
confirmacion explicita.


## Integración v5.2 — licencias Pro coherentes (2026-12-24, sin servicio activo)

- Contrato único en CloudApi, Builder y WinPE: planes `free` /
  `pro-tech` / `pro-msp`, modos `workshop`/`supplier`/`enduser`, features
  `usb-workshop`, `usb-supplier`, `usb-enduser`, `winget-catalog`,
  `white-label`, `domain`, `custom-apps`, `desktop-files`,
  `backup-basic`, `backup-pro`, `oem-drivers`, `offline-preissue`
  (+ `multi-client-profiles` en MSP). Free = taller básico local, 10
  despliegues por USB/perfil firmado, sin entitlement USB.
- Dos entitlements ES256 de 72 h con `jti` registrado/revocable:
  `scope=builder` ligado al equipo (DPAPI; la clave no se guarda) y
  `scope=usb` ligado a `profileHash` (SHA256 de los bytes exactos de
  `usb-profile.json`, única fuente) + `usbIdHash` + modo. El USB no puede
  refrescarse a Builder ni preemitir; reserve acepta USB (WinPE) o
  Builder, preissue solo Builder en supplier/enduser (≤72 h, tope por
  plan), taller offline solo gracia firmada (máx. 3 en 72 h).
- **El servicio no está desplegado**: endpoint/clave placeholder, sin
  cuentas abiertas, sin gasto y sin publicación. Con placeholder o sin
  red el Builder bloquea crear USB Pro comercial; LAB sigue separado y
  marcado, fuera del kit. Precios siguen siendo hipótesis en validación
  (Pro técnico 199 €/año, rango 149–249; Pro MSP 499 €/año o paquetes),
  no una oferta activa.
- Kit: `~/workspace/ZeroDeploy-Kit-USB-v5.2.zip` (sin Datto, PDB, clave
  privada, lab-mode ni entitlement/tokens reales). Pendiente de Teo:
  aprobar proveedor/cuentas/clave real y validar en laboratorio Windows.
