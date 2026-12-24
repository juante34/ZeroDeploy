# PROVEEDORES Y CUENTAS — ZeroDeploy

> Checklist de decisiones y aprobaciones. **No se ha abierto ninguna cuenta ni se ha gastado nada.**
> Teo (CEO) aprueba cada alta, gasto, contrato y precio. Muse prepara, compara y documenta; no firma ni paga.
> Costes: **estimaciones orientativas a verificar en la web oficial del proveedor el día del alta** (precios, impuestos y planes cambian). Sin IVA salvo indicación.

## 1. Principios

1. Una cuenta por servicio, a nombre de la entidad/persona que Teo decida (autónomo/sociedad — decisión fiscal previa, ver `RIESGOS_LEGALES_IP.md`).
2. Correo administrativo dedicado + 2FA (app/hardware) + códigos de recuperación guardados por Teo fuera del repo.
3. Mínimo privilegio: Muse solo accede a lo que Teo autorice por escrito; secretos nunca en código, docs ni chat.
4. Todo gasto recurrente entra en una tabla: servicio, plan, coste, renovación, responsable, fecha de revisión.
5. Preferir planes gratuitos/baratos hasta validar con pilotos pagados (ver `VALIDACION_MSP.md`).

## 2. Checklist de decisiones (Teo aprueba ☐)

### 2.1 Dominio y DNS
- ☐ Nombre comercial definitivo y dominio (comprobar marca antes de comprar — `RIESGOS_LEGALES_IP.md`).
- ☐ Registrador (p. ej. Cloudflare Registrar / Porkbun / OVH) y extensiones (.com + .es si procede).
- ☐ DNS en Cloudflare (gratis) aunque el registrador sea otro.
- **Coste estimado:** 10–20 €/año por dominio .com; .es similar. Renovación automática activada.
- **Riesgo si se retrasa:** perder el nombre; no bloquea validar entrevistas.

### 2.2 Web primero; API/licencias después — Cloudflare Pages / Workers / D1 / R2

> Orden USB-primero (2026-12-24): primero web estática (Pages) y USB
> Free/Pro sin dependencia de nube para desplegar. Workers/D1/R2
> (activación online, créditos, Datto/RMM) son fase 2, solo si el USB
> valida demanda. No abrirlos por inercia.
- ☐ Cuenta Cloudflare; Workers (web/API de licencias), D1 (base de datos), R2 (descargas/artefactos), Pages si se separa la web.
- ☐ Entornos: producción vs. pruebas; quién despliega; copias/exportación de D1.
- ☐ Límites y alertas de gasto; dominio personalizado y HTTPS.
- **Coste estimado:** plan gratuito para validar; Workers Paid ~5 USD/mes cuando haga falta; D1/R2 por uso, típicamente pocos USD/mes al inicio. Verificar límites vigentes.
- **Alternativas a comparar si Teo quiere:** VPS europeo, Fly.io/Render, Supabase. Criterio: coste, región UE, copias, salida/exportación.
- **Nota:** diseñar licencias para funcionar con gracia sin conexión (USB/taller sin red) y sin guardar datos personales innecesarios.

### 2.3 Cobro — Stripe vs. merchant of record (MoR)
- ☐ Decisión clave: **Stripe** (Teo es el vendedor: factura, IVA/OSS, contabilidad) vs. **MoR** tipo Paddle/Lemon Squeezy (el MoR vende, gestiona IVA mundial y facturas, comisión mayor).
- ☐ Modelo a contrastar: Free 0 € (10 despliegues por USB/perfil, 1 perfil) y Pro anual — hipótesis Pro técnico 199 €/año (rango 149–249), Pro MSP 499 €/año o paquetes. No cerrado; decidir tras validación.
- ☐ Política de reembolsos, periodo de prueba, facturación a empresas (NIF/VAT), moneda.
- **Coste estimado:** Stripe ~1,5 % + 0,25 € por pago con tarjeta europea (verificar); MoR ~5 % + comisión fija por transacción (verificar). Sin coste fijo relevante al inicio en ambos.
- **Recomendación de trabajo (decide Teo):** empezar con MoR si se vende fuera de España sin estructura fiscal lista; Stripe si ventas B2B España/UE con gestoría preparada.
- **No abrir** hasta tener entidad, cuenta bancaria, términos y política de reembolso aprobados.

### 2.4 Firma de código (Windows)
- ☐ Certificado de firma: OV vs. EV vs. Azure Trusted Signing (elegibilidad y región a verificar) vs. no firmar al inicio (avisos SmartScreen).
- ☐ Titular del certificado = entidad de Teo; custodia de clave/HSM/token; proceso de firma en build.
- **Coste estimado:** OV ~200–400 €/año; EV ~300–600 €/año + hardware; Trusted Signing ~10 USD/mes si elegible. Verificar.
- **Impacto:** sin firma, SmartScreen/AV pueden bloquear el configurador/USB en clientes MSP; es puerta de lanzamiento comercial, no de validación.

### 2.5 Correo de soporte y transaccional
- ☐ Buzón soporte@ + privacidad@/legal@ si procede; proveedor (Google Workspace / Microsoft 365 / Zoho / Fastmail) o reenvío + buzón.
- ☐ SPF/DKIM/DMARC; correo transaccional separado (licencias, recibos) vía proveedor del MoR/Stripe o servicio dedicado.
- ☐ Sistema de tickets ligero o correo con etiquetas al inicio (decidir volumen esperado).
- **Coste estimado:** 0–7 €/usuario/mes buzón; transaccional gratuito hasta cierto volumen.
- Ver runbook en `SOPORTE.md`.

### 2.6 Analítica y errores
- ☐ Analítica web respetuosa (p. ej. Plausible/Umami/Cloudflare Web Analytics) vs. ninguna al inicio.
- ☐ Errores de la web/API (p. ej. Sentry) y estado/uptime; alertas a Teo.
- ☐ Telemetría del producto: **por defecto ninguna**; si se añade, opt-in, mínima, documentada (ver riesgos legales).
- **Coste estimado:** 0 € (Cloudflare Analytics / planes gratuitos) a ~9–26 USD/mes si se contrata analítica/errores de pago.

### 2.7 Copias de seguridad y continuidad
- ☐ Copia automática D1 + exportación periódica fuera de Cloudflare; R2 versionado si aplica.
- ☐ Repo privado del código con 2FA; copia del material de firma según proveedor (sin exponer claves).
- ☐ Prueba de restauración documentada antes de cobrar a clientes.
- **Coste estimado:** 0–5 €/mes al inicio (almacenamiento de copias).

### 2.8 Otros (solo si Teo los aprueba)
- ☐ Gestoría/fiscal, asesoría legal, seguro de responsabilidad civil profesional.
- ☐ Registro de marca, diseño/logo, textos legales (términos, privacidad, EULA).
- ☐ Herramienta de email marketing — no hasta tener lista y consentimientos.

## 3. Orden de alta recomendado (sin abrir nada todavía)

| Fase | Alta | Condición previa |
|---|---|---|
| 0 | Decisión entidad fiscal + nombre/marca revisada | Asesoría de Teo |
| 1 | Dominio + DNS Cloudflare + correo soporte | Nombre aprobado |
| 2 | Cloudflare Pages (web) | Nombre y texto aprobados por Teo |
| 2b | Cloudflare Workers/D1/R2 (fase 2: licencias/Datto) | USB validado + diseño aprobado |
| 3 | Analítica/errores mínimos + copias | Web en pruebas |
| 4 | Firma de código | Entidad y build estable |
| 5 | Stripe o MoR + términos/reembolso | Precio validado con pilotos |
| 6 | Producción: alertas, copias probadas, soporte activo | Checklist de lanzamiento en verde |

## 4. Tabla de control (rellenar al aprobar)

| Servicio | Titular | Plan | Coste/mes | Renovación | 2FA | Aprobado por Teo (fecha) |
|---|---|---|---|---|---|---|
| Dominio | — | — | — | — | ☐ | — |
| Cloudflare | — | — | — | — | ☐ | — |
| Cobro (Stripe/MoR) | — | — | — | — | ☐ | — |
| Firma de código | — | — | — | — | ☐ | — |
| Correo soporte | — | — | — | — | ☐ | — |
| Analítica/errores | — | — | — | — | ☐ | — |
| Copias | — | — | — | — | ☐ | — |

## 5. Decisiones pendientes de Teo (resumen)

Entidad fiscal, nombre/dominio, Stripe vs. MoR, modelo de precio, firma de código sí/no y tipo, proveedor de correo, analítica sí/no, retención de logs/copias. Nada se contrata sin su OK explícito por servicio.
