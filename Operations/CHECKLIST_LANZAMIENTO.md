# CHECKLIST DE LANZAMIENTO — ZeroDeploy

> Puertas de salida: **todas** las casillas de una puerta deben estar en verde para pasar a la siguiente fase.
> Teo (CEO) aprueba cada puerta, gasto, cuenta, precio y publicación. Muse prepara y ejecuta lo aprobado.
> Estado inicial: todo pendiente; no se ha abierto ninguna cuenta, no se ha gastado ni contactado a clientes.

## Puerta 0 — Decisión de seguir (validación)

- ☐ 10 entrevistas MSP/talleres completadas (`VALIDACION_MSP.md`) con notas y precios registrados.
- ☐ Señal de seguir cumplida: ≥3 pilotos pagados comprometidos o equivalente aprobado por Teo.
- ☑ Segmento y modelo inicial elegidos: **USB primero Free/Pro** para talleres, técnicos, MSP pequeños e IT (Teo, 2026-12-24). Datto/RMM = fase 2 separada, fuera de la herramienta USB (`Fase2-Datto-RMM/`).
- ☐ Teo aprueba seguir, pivotar o parar — decisión registrada con fecha.

## Puerta 1 — Legal / IP (antes de cobrar)

- ☐ Titularidad del código resuelta: permiso/cesión escrita o reescritura limpia documentada (`RIESGOS_LEGALES_IP.md` §1).
- ☐ WinPE/ADK/Windows: condiciones de redistribución y licencias revisadas por asesor.
- ☐ Inventario de apps de terceros/winget con licencia y redistribución verificadas.
- ☐ Nombre/marca revisados (OEPM/EUIPO, dominio) y decisión de registro tomada.
- ☐ Textos aprobados: términos, EULA, privacidad, cookies si aplica, reembolso, DPA si aplica.
- ☐ Entidad fiscal, facturación e IVA/OSS definidos con gestoría; compatibilidad con empleo de Teo revisada.
- ☐ Seguro de responsabilidad valorado y decisión registrada.

## Puerta 2 — Técnica (antes de piloto en cliente real)

- ☐ Configurador gráfico genera USB reproducible con gating Free/Pro (Free: 1 perfil, marca ZeroDeploy, 10 despliegues por USB/perfil; Pro: dominio, scripts, perfiles guardables por cliente, marca blanca, USB con límites de usos/fecha, catálogo drivers OEM). v5: ADK/WinPE detectados e instalables desde Microsoft, apartado 3 sin botones redundantes, Setup + autounattend. Componente RMM fuera de esta puerta (fase 2 separada); kit USB sin Datto verificado en empaquetado.
- ☐ Despliegue probado en laboratorio: ≥3 modelos (UEFI/Secure Boot, NVMe/SATA), drivers, red en WinPE, apps, primer inicio.
- ☐ Protección contra borrado erróneo: identificación de disco objetivo, confirmaciones, aviso de copia previa, parada segura ante error.
- ☐ Licencias/activación: límites de uso/fecha en USB probados; comportamiento sin red definido; sin secretos extraíbles críticos.
- ☐ Registro en vivo WinPE + `winpe-status.json` redactables para soporte. Informe formal exportable = roadmap, no bloquea el USB ni se promete.
- ☐ Actualización y vuelta atrás: versión anterior conservable, changelog, hashes de artefactos.
- ☐ Firma de código activa o decisión escrita de Teo de lanzar sin ella asumiendo SmartScreen/AV.
- ☐ Seguridad: repo privado 2FA, dependencias revisadas, canal de reporte de vulnerabilidades, plan de incidente.

## Puerta 3 — Comercial (antes de vender)

- ☐ Precio y modelo aprobados por Teo a partir de validación. Hipótesis a contrastar: Pro técnico 199 €/año (rango 149–249), Pro MSP 499 €/año o paquetes; no cerrado.
- ☐ Dominio, web y correo de soporte operativos con SPF/DKIM/DMARC (`PROVEEDORES_Y_CUENTAS.md`).
- ☐ Solo si el modelo lo exige: Cloudflare Workers/D1/R2 (licencias/activación online) con alertas y copias probadas. El USB Free/Pro inicial no debe depender de nube para desplegar; Datto/RMM y créditos en nube = fase 2.
- ☐ Cobro activo (Stripe o merchant of record) con factura/recibo, impuestos y reembolso probados en modo test y con una compra real de Teo.
- ☐ Página de precios, términos y privacidad enlazados en web y en el flujo de compra.
- ☐ Analítica/errores mínimos activos o decisión de no usarlos; sin telemetría del producto salvo opt-in aprobado.
- ☐ Demo y documentación de usuario sin datos de empresa ni promesas no aprobadas.

## Puerta 4 — Soporte (antes del primer cliente de pago)

- ☐ Runbook `SOPORTE.md` adoptado: horario laboral, severidades, objetivos no garantizados, plantillas.
- ☐ Buzón/canal de soporte probado de extremo a extremo (acuse, pedir logs, cierre).
- ☐ Retención y borrado de logs definidos; acceso mínimo y redacción de secretos practicados.
- ☐ Escalado a Teo probado con un caso simulado S1/S2.
- ☐ Errores conocidos y compatibilidad de modelos publicados o listos para publicar con OK de Teo.
- ☐ Política de reembolsos y de «qué no prometer» conocidas por quien responda soporte.

## Puerta 5 — Lanzamiento controlado

- ☐ Pilotos pagados (3–5) con acuerdo breve escrito, métricas antes/después y sesión de cierre.
- ☐ Criterios de éxito/fracaso del piloto definidos antes de empezar (tiempo ahorrado, % despliegues sin soporte, satisfacción).
- ☐ Revisión post-piloto con Teo: precio, soporte, fallos, decisión de apertura general, pivotar o parar.
- ☐ Solo tras OK expreso de Teo: publicación web, anuncio y apertura de ventas al público.

## Decisiones pendientes de Teo (consolidado)

| # | Decisión | Bloquea |
|---|---|---|
| 1 | Lista de 10 MSP/talleres, canal y quién entrevista | Puerta 0 |
| 2 | Precio final tras validar hipótesis 199/499 €/año y límites Free | Puertas 0 y 3 |
| 3 | Permiso de empresa vs. reescritura limpia; asesor legal | Puerta 1 |
| 4 | Nombre/marca definitivo y dominio | Puertas 1 y 3 |
| 5 | Entidad fiscal (autónomo/sociedad) y gestoría | Puertas 1 y 3 |
| 6 | Stripe vs. merchant of record | Puerta 3 |
| 7 | Firma de código: tipo o lanzar sin ella | Puertas 2 y 3 |
| 8 | Proveedor de correo, analítica/errores, retención de logs | Puertas 3 y 4 |
| 9 | Política de reembolsos; SLA sí/no (defecto: no) | Puerta 4 |
| 10 | OK final de publicación y ventas | Puerta 5 |

## Registro de puertas

| Puerta | Fecha | Aprobada por Teo | Evidencia / enlace interno |
|---|---|---|---|
| 0 Validación | — | ☐ | — |
| 1 Legal/IP | — | ☐ | — |
| 2 Técnica | — | ☐ | — |
| 3 Comercial | — | ☐ | — |
| 4 Soporte | — | ☐ | — |
| 5 Lanzamiento controlado | — | ☐ | — |
