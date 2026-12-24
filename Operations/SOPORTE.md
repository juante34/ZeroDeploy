# SOPORTE — ZeroDeploy

> Runbook operativo de soporte asíncrono. Documento interno.
> Roles: **Teo = CEO** (idea, financiación, decisiones finales de cuentas, gasto, precio y permisos). **Muse = producto, web, proveedores, documentación y preparación de soporte.**
> Regla dura: no abrir cuentas, no gastar, no contactar clientes, no publicar y no prometer plazos/garantías sin aprobación expresa de Teo.

## 1. Modelo de soporte

- **Canal principal:** correo / formulario asíncrono (pendiente de alta, ver `PROVEEDORES_Y_CUENTAS.md`). Sin teléfono, sin chat en vivo, sin acceso remoto en la fase inicial.
- **Horario laboral orientativo:** lunes a viernes, horario peninsular español, excluyendo festivos. Fuera de horario solo se atiende, si Teo lo aprueba, una incidencia grave ya declarada.
- **Idioma inicial:** español. Inglés solo si Teo lo decide tras validar demanda.
- **Producto soportado hoy: USB Free/Pro** (giro USB-primero, 2026-12-24).
  Datto/RMM es fase 2 separada, fuera de la herramienta USB: no se soporta ni se promete fecha; se registra el
  interés y se cierra orientando al USB si encaja.
- **Alcance Pro:** configurador, perfiles guardables por cliente (duplicar/exportar/importar), marca blanca, catálogo de drivers OEM,
  dominio, scripts/instaladores personalizados, USB taller/proveedor/
  usuario con límites, drivers en el paquete, despliegue WinPE/Windows,
  apps y errores reproducibles del propio ZeroDeploy. Salvar/restaurar
  datos: función en validación en laboratorio; soporte de diagnóstico,
  sin garantizar recuperación de datos.
- **Alcance Free:** documentación y orientación básica; sin compromiso de
  tiempos. Si el caso exige función Pro, se explica la división Free/Pro
  sin vender con presión.
- **Fuera de alcance:** reparación de hardware, recuperación de datos,
  licencias de Windows/Office de terceros, redes/dominio del cliente más
  allá de la unión configurada, BitLocker (no se activa ni se gestiona;
  solo orientar a localizar la clave de recuperación), RMM de terceros,
  formación a medida y trabajo presencial. Se orienta y se cierra.

## 2. Severidades

| Severidad | Definición | Ejemplos |
|---|---|---|
| **S1 — Grave** | Bloquea a varios clientes o impide desplegar de forma general; riesgo de pérdida de datos o de seguridad | Actualización que rompe todos los despliegues; servicio de licencias caído; fallo que borra partición no prevista |
| **S2 — Alta** | Un cliente no puede completar un despliegue y no hay workaround razonable | WinPE no arranca en modelo soportado; activación rechazada con licencia válida |
| **S3 — Media** | Despliegue posible con workaround; función degradada | Una app no se instala; driver no detectado pero instalable a mano |
| **S4 — Baja** | Duda, mejora, documentación, cosmético | Pregunta de uso, petición de función, errata |

La severidad la fija soporte, no el cliente. Si hay duda entre dos, se sube un nivel hasta diagnosticar.

## 3. Tiempos objetivo (no garantizados)

> Son **objetivos internos**, no SLA ni compromiso contractual, salvo que Teo firme lo contrario en un contrato concreto.

| Severidad | Acuse | Primera respuesta útil | Actualización de estado |
|---|---|---|---|
| S1 | ≤ 4 h laborables | ≤ 8 h laborables | Al menos 1 vez por día laborable |
| S2 | ≤ 8 h laborables | ≤ 1 día laborable | Cada 2 días laborables |
| S3 | ≤ 1 día laborable | ≤ 2 días laborables | Al resolver o a los 5 días |
| S4 | ≤ 2 días laborables | ≤ 5 días laborables | Al cerrar |

- El reloj corre en horario laboral, no en tiempo natural.
- Si falta información del cliente, el caso queda **en espera del cliente** y el objetivo se pausa.
- Nunca comunicar estos tiempos como garantía. Fórmula aprobada: *“Nuestro objetivo es responder en…; no es un plazo garantizado.”*

## 4. Paquete de logs requerido

Sin este paquete no se diagnostica un S1/S2/S3 técnico; se pide con la plantilla §9.2.

**Obligatorio:**
1. Versión exacta de ZeroDeploy (configurador, motor y USB/componente RMM si aplica) y fecha de generación del paquete.
2. Modo: Free/Pro y USB taller/proveedor/usuario; sistema de destino (marca/modelo, UEFI/Legacy, Secure Boot sí/no, TPM, tipo de disco NVMe/SATA, RAID/AHCI).
3. Versión/edición de Windows a instalar y origen de la imagen (sin claves de producto).
4. Paso exacto donde falla + mensaje literal + captura si es posible.
5. Registro completo disponible: registro en vivo de WinPE (foto/texto), archivo de estado `winpe-status.json` si existe y resumen de fase 1. Hoy no hay informe formal exportable (roadmap): no pedirlo ni prometerlo.
6. Configuración exportada **redactada**: sin contraseñas, sin claves, sin tokens, sin nombres de dominio/usuarios reales si no son imprescindibles.
7. Qué cambió desde el último despliegue correcto (hardware, red, imagen, versión).
8. ¿Es reproducible? ¿En cuántos equipos/modelos? ¿Workaround probado?

**Prohibido pedir/recibir:** contraseñas, claves de Windows, tokens de RMM, acceso remoto no aprobado, datos personales de usuarios finales, volcados completos de disco.

**Tratamiento:** guardar logs solo en el sistema de soporte aprobado por Teo, acceso mínimo, borrado según retención que Teo apruebe (propuesta inicial: 90 días tras cierre, salvo obligación legal). Antes de compartir un log internamente, revisar y redactar secretos/datos personales.

## 5. Flujo de diagnóstico

1. **Acuse y registro:** ID de caso, severidad inicial, versión, Free/Pro y modo USB, modelo. Plantilla §9.1.
2. **Reproducir/clasificar:** ¿error del producto, de configuración, de hardware/driver, de red, de licencia o de tercero? Marcar hipótesis, no certezas.
3. **Comprobar lo conocido:** errores conocidos, changelog, compatibilidad de modelo/firmware, Secure Boot, orden de arranque, almacenamiento (controladora/disco visible en WinPE), red/DHCP/DNS en WinPE, hora del sistema, espacio en USB/partición temporal.
4. **Aislar:** un equipo, una imagen, una variable cada vez. Pedir prueba mínima (p. ej. mismo USB en otro modelo; mismo modelo sin apps opcionales).
5. **Workaround seguro primero:** si existe y no arriesga datos, ofrecerlo marcado como temporal.
6. **Corrección:** reproducir en laboratorio antes de publicar; nota de versión con causa, alcance y regresión probada.
7. **Cierre:** confirmar con el cliente o cerrar tras aviso si no responde en 5 días laborables (S3/S4) — plantillas §9.5.
8. **Post-mortem S1/S2:** causa raíz, detección, impacto, corrección, prevención. Sin culpar al cliente.

**Seguridad ante todo:** si hay riesgo de borrado/particionado incorrecto, indicar **detener el despliegue**, no reintentar sobre el disco de producción y escalar a Teo (§7).

## 6. Qué no prometer (nunca, sin aprobación de Teo)

- Plazos de corrección, fechas de lanzamiento o de una función.
- Que un modelo/hardware concreto quedará soportado.
- SLA, penalizaciones, reembolsos o compensaciones.
- Recuperación de datos o que un despliegue fallido no ha afectado al disco.
- Compatibilidad legal de licencias Windows/WinPE/apps de terceros.
- Acceso remoto, visita, llamada o soporte 24×7.
- Precios, descuentos o condiciones especiales.
- Que un workaround es la solución definitiva.

Frases seguras: *“Lo estamos diagnosticando”*, *“La causa probable es…, pendiente de confirmar con…”*, *“No puedo comprometer una fecha; te actualizo el [día]”*.

## 7. Escalado a Teo

Escalar **en el mismo día laborable** si ocurre cualquiera:

- S1, o S2 sin workaround tras el primer diagnóstico.
- Sospecha de pérdida/borrado de datos, fallo de seguridad o licencia/activación masiva.
- Petición de reembolso, descuento, SLA, contrato, DPA o acceso remoto.
- Amenaza legal, reclamación formal, prensa o publicación pública del caso.
- Necesidad de gastar, abrir cuenta, firmar algo o contactar a un proveedor/cliente fuera del canal aprobado.
- Duda de propiedad intelectual o de licencia de terceros.

**Formato de escalado (1 mensaje):** ID, severidad, cliente/segmento (sin datos innecesarios), impacto, versión/modo/modelo, hipótesis, evidencia (log redactado), workaround, decisión que se pide a Teo y fecha límite real si existe.

Teo decide; Muse ejecuta y documenta la decisión en el caso.

## 8. Registro y métricas

Por caso: ID, fechas, severidad, versión, Free/Pro y modo USB, modelo, categoría de causa, tiempo a acuse/primera respuesta/cierre, workaround, corrección publicada (versión), reabierto sí/no.
Revisión semanal: S1/S2 abiertos, causas repetidas (→ producto/documentación), casos en espera del cliente >5 días, tiempo mediano por severidad. Sin datos personales en informes agregados.

## 9. Plantillas de respuesta

> Sustituir `[...]`; no dejar corchetes. Tono: claro, breve, sin culpar, sin prometer.

### 9.1 Acuse de recibo
> Asunto: [ZD-0000] Hemos recibido tu caso — [resumen breve]
>
> Hola [nombre]: gracias por escribirnos. Tu caso es **[ZD-0000]** y lo hemos clasificado como [severidad en lenguaje llano: p. ej. “prioridad alta”].
> Nuestro objetivo es darte una primera respuesta útil en [objetivo según severidad, en horario laboral]; es un objetivo, no un plazo garantizado.
> Si el equipo afectado contiene datos que no puedes perder, no repitas el despliegue sobre ese disco hasta que te confirmemos el siguiente paso.
> — Equipo ZeroDeploy

### 9.2 Pedir logs
> Hola [nombre]: para diagnosticar [ZD-0000] necesitamos el paquete completo, porque con un recorte no podemos distinguir si es configuración, driver o producto:
> 1) versión exacta de ZeroDeploy, Free/Pro y modo USB (taller/proveedor/usuario); 2) marca/modelo, UEFI/Legacy, Secure Boot, tipo de disco; 3) edición de Windows e imagen usada (sin claves); 4) paso exacto y mensaje literal; 5) registro en vivo de WinPE y `winpe-status.json` si existe; 6) configuración exportada redactada, sin contraseñas ni tokens; 7) qué cambió desde el último despliegue correcto; 8) si se reproduce y en cuántos equipos.
> No nos envíes contraseñas, claves de producto ni datos de usuarios finales. Cuando lo tengamos, seguimos con el diagnóstico; mientras tanto el caso queda en espera de esta información.

### 9.3 Causa probable
> Hola [nombre]: con los logs de [ZD-0000], la causa probable es [hipótesis], porque [evidencia breve]. Todavía no está confirmada.
> Prueba segura siguiente: [paso mínimo, reversible, sin riesgo para el disco]. Si el resultado es [X], confirmaría la hipótesis; si es [Y], envíanos el log nuevo completo.
> Workaround temporal, si te sirve: [workaround / “de momento no hay workaround seguro”]. No puedo comprometer una fecha de corrección; te actualizo el [día laborable].

### 9.4 Corrección publicada
> Hola [nombre]: hemos publicado la versión **[x.y.z]** que corrige [causa] en [alcance: modos/modelos afectados]. Notas de la versión: [enlace aprobado].
> Antes de usarla en producción: pruébala en un equipo de laboratorio, verifica [comprobación concreta] y conserva la versión anterior hasta confirmar el despliegue.
> Si [ZD-0000] queda resuelto, confírmanoslo; si sigue fallando, envíanos el log completo de la nueva versión indicando el paso exacto.

### 9.5 Cierre
> Hola [nombre]: cerramos [ZD-0000] porque [resuelto con la versión x.y.z / workaround confirmado / sin respuesta tras nuestro aviso del [fecha]].
> Resumen: causa [causa], solución [solución], versión [versión].
> Si reaparece, responde a este hilo con el log completo de la nueva ejecución y lo reabrimos o creamos un caso enlazado. Gracias por reportarlo.

### 9.6 Incidencia grave (S1)
> Asunto: [ZD-0000] Incidencia grave en curso — [servicio/función afectada]
>
> Estamos investigando una incidencia que afecta a [alcance conocido: p. ej. “la activación de licencias” / “despliegues con la versión x.y.z”] desde [hora, zona horaria].
> Impacto conocido: [qué no funciona]. Lo que sí funciona: [alternativa segura / “no repitas el despliegue sobre discos con datos que no puedas perder”].
> Todavía no conocemos la causa raíz y no vamos a especular. Próxima actualización: [día/hora laborable], o antes si hay un cambio relevante.
> Si tu caso es distinto, abre un caso nuevo con el paquete de logs completo para no mezclar diagnósticos.
> — Equipo ZeroDeploy

## 10. Precios y promesas comerciales en soporte

- Precios hipótesis en validación, no cerrados: Pro técnico 199 €/año
  (rango 149–249), Pro MSP 499 €/año o paquetes. Soporte no confirma
  precio final, descuentos ni condiciones sin aprobación de Teo.
- No prometer: informe formal (roadmap), gestión de BitLocker,
  salvar/restaurar datos como garantía, ni Datto/RMM (fase 2).

## 11. Pendientes de decisión de Teo

Canal y correo de soporte, retención de logs, horario exacto, si habrá soporte en inglés, política de reembolsos, y si algún plan incluye SLA (por defecto: no). Ver `PROVEEDORES_Y_CUENTAS.md` y `CHECKLIST_LANZAMIENTO.md`.
