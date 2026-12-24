# ZeroDeploy CloudApi

API cloud comercial de ZeroDeploy: licencias **USB Free/Pro** (entitlement
JWT + reserva de despliegues + preemisión offline) sobre la API **MSP**
existente (API key de tenant, créditos, manifiesto firmado), para
**Cloudflare Workers + D1 + R2**. JavaScript sin dependencias externas:
los tests corren con el Node ya instalado, sin abrir cuentas ni gastar nada.

> Estado: diseño comercial corregido tras la auditoría v5.1 (Pro ya no es
> autoactivable en local ni depende de un contador offline: sin entitlement
> firmado por el servidor y sin token de despliegue de un solo uso, el
> Builder/motor no debe autorizar nada). **No está desplegado** y no debe
> usarse con clientes hasta completar la checklist de producción.
> Desplegar en Cloudflare requiere aprobación previa de Teo.

## Arquitectura

```
Builder (PC del técnico/MSP)        Motor ZeroDeploy (PC destino)
  licenseKey + deviceIdHash           deploymentToken (un solo uso)
  entitlement JWT 72 h                |
        |                             v
+---------------------------------------------------------------+
| Cloudflare Worker (src/worker.js -> src/app.js)               |
|  - src/commercial.js: activate/refresh/reserve/complete/      |
|    preissue, revocación, cuota+créditos atómicos              |
|  - src/plans.js: planes free / pro-tech / pro-msp             |
|  - firma ES256 (WebCrypto), kid + rotación, rate limiting,    |
|    idempotencia, auditoría sin secretos                       |
+--------------+------------------------------+-----------------+
               |                              |
        D1 (src/store-d1.js)           R2 (artefactos propios)
        tenants, licencias,            motor y perfiles (clave,
        dispositivos, entitlements,    tamaño, SHA-256 en el
        autorizaciones, créditos/      manifiesto)
        ledger, tokens, auditoría
```

- `src/store-memory.js` — adaptador en memoria equivalente, para tests.
- `schema.sql` — esquema completo para BD nueva.
  `migrations/0002_commercial_usb.sql` — solo para una BD creada con el
  esquema anterior del prototipo MSP (no aplicar sobre `schema.sql` nuevo).
- **No se aloja Windows**: R2 solo guarda artefactos propios.

## Planes

Valores por defecto en `src/plans.js`, **pendientes de confirmación de
Teo** (ver «Decisiones pendientes»). El entitlement lleva `features`,
`modes` y `limits`, y la API los revalida contra el plan vigente en BD en
cada refresh/reserve/preissue.

| Plan | Features | Modos | Perfiles máx. | Dispositivos Builder | Cuota incluida/mes | Preissue máx./lote |
|---|---|---|---|---|---|---|
| `free` | `usb-workshop`, `winget-catalog`, `backup-basic` | `workshop` | 1 | 1 | 3 | — (sin `offline-preissue`) |
| `pro-tech` | Free + `usb-supplier`, `usb-enduser`, `white-label`, `domain`, `custom-apps`, `desktop-files`, `backup-pro`, `oem-drivers`, `offline-preissue` | `workshop`, `supplier`, `enduser` | 5 | 2 | 25 | 10 |
| `pro-msp` | anteriores + `multi-client-profiles` | `workshop`, `supplier`, `enduser` | ilimitado | 10 | — (por créditos) | 50 |

- Consumo por despliegue: primero cuota mensual incluida (mes natural
  UTC, `deployment_quota` por licencia, ajustable en el alta); agotada,
  1 crédito del tenant si hay saldo. Sin cuota ni saldo → `402`, sin
  consumir nada.
- `maxProfiles` cuenta `profileHash` distintos autorizados. Cambiar un
  perfil cambia su hash y cuenta como perfil nuevo (ver límites).
- Entitlement: 72 h. Token de reserva online: 15 min. Preissue: ≤ 72 h.

## Contrato exacto

Errores siempre `{ "error": { "code": "...", "message": "..." } }` con
códigos estables. Hashes = SHA-256 hexadecimal (se aceptan mayúsculas).
`Idempotency-Key` obligatoria en reserve/preissue/complete
(`400 missing_idempotency_key`); un reintento idéntico reproduce la
primera respuesta sin repetir efectos, la misma clave con otro cuerpo da
`409 idempotency_conflict`.

### `POST /v1/licenses/activate` — sin API key

La `licenseKey` es el secreto (en BD solo su SHA-256). Si llega una API
key válida de otro tenant se rechaza; sin `deviceIdHash` y con API key
válida se mantiene el flujo MSP anterior (respuesta sin entitlement).

```json
// petición
{ "licenseKey": "zd_lic_…", "deviceIdHash": "<sha256>", "builderVersion": "5.1.0" }
// 200
{ "entitlement": "<JWT ES256>", "tokenType": "zd-entitlement",
  "expiresAt": "…", "tenantId": "ten_…",
  "license": { "id": "lic_…", "plan": "pro-tech", "status": "active", "expiresAt": null },
  "scope": "builder", "features": ["usb-workshop", "…"], "modes": ["workshop", "supplier", "enduser"],
  "limits": { "maxProfiles": 5, "maxDevices": 2, "deploymentQuota": 25,
              "maxPreissueBatch": 10, "entitlementTtlHours": 72,
              "deploymentTokenTtlMinutes": 15, "preissueMaxTtlHours": 72 },
  "deviceBinding": "<sha256>", "credits": 0 }
```

El primer dispositivo queda vinculado; superar `maxDevices` →
`403 device_limit_reached` (reset vía admin). Licencia revocada/caducada
→ `403 license_revoked` / `license_expired`; desconocida → `404
license_not_found`. Rate limit estricto por IP (def. 10/min).

JWT entitlement: cabecera `{ alg: "ES256", typ: "zd-entitlement", kid }`;
claims `iss`, `sub` = licenseId, `tenantId`, `plan`, `features`, `modes`,
`limits`, `deviceBinding`, `builderVersion`, `jti`, `iat`, `exp` = iat +
72 h. El `jti` queda registrado en BD: revocable antes del `exp`.

### `POST /v1/licenses/usb-entitlement` — Bearer Builder

`{ profileHash, usbIdHash, mode, features, maxInstallations? }` → `201`
con entitlement USB (`scope=usb`, JWT ES256, exp 72 h, `jti` registrado y
revocable) ligado a `deviceBinding={profileHash, usbIdHash, mode}`.
`profileHash` es el SHA256 de los bytes exactos de `usb-profile.json`
(única fuente en Builder/Sync/Create/WinPE). Solo planes Pro; valida
modo, features del plan (con la feature del modo) y topes
(`maxProfiles`, `maxInstallationsPerUsb`). `limits.offlineGrace` solo en
`workshop` (máx. 3 despliegues, ventana 72 h); en supplier/enduser es
`null`. Un entitlement USB no puede refrescarse a Builder ni preemitir
(`403 entitlement_scope_not_allowed`); reserve acepta USB (binding
coincidente) o Builder.

### `POST /v1/licenses/refresh` — `Authorization: Bearer <entitlement>`

```json
{ "deviceIdHash": "<sha256>", "builderVersion": "5.1.0" }
```

Revalida firma/kid/exp, jti no revocado, licencia activa, tenant activo y
dispositivo vinculado; devuelve un entitlement nuevo (misma forma que
activate) y **revoca el anterior** (rotación de jti). Dispositivo distinto
→ `403 device_binding_mismatch`; caducado → `401 entitlement_expired`
(reactivar con la licenseKey); revocado → `401 entitlement_revoked`.

### `POST /v1/deployments/reserve` — Bearer entitlement + `Idempotency-Key`

```json
// petición
{ "profileHash": "<sha256>", "usbIdHash": "<sha256>",
  "targetSerialHash": "<sha256>", "mode": "usb" }
// 201
{ "deploymentId": "dep_…", "deploymentToken": "<JWT ES256>",
  "tokenType": "zd-deployment", "expiresAt": "…", "mode": "usb",
  "profileHash": "…", "usbIdHash": "…", "targetSerialHash": "…",
  "consumption": { "source": "quota", "quotaRemaining": 24, "creditsRemaining": null } }
```

Consume cuota/crédito de forma atómica (UPDATE condicionado) y registra
la autorización ligada a licencia/perfil/USB/equipo/modo; si la inserción
falla (p. ej. límite de perfiles) se devuelve lo consumido: fail-closed,
sin consumo parcial. Modo fuera del plan → `403 mode_not_in_plan`;
perfiles → `403 profile_limit_reached`; sin saldo → `402
insufficient_credits`.

JWT despliegue: cabecera `{ alg: "ES256", typ: "zd-deployment", kid }`;
claims `iss`, `sub` = licenseId, `tenantId`, `plan`, `deploymentId`,
`profileHash`, `usbIdHash`, `targetSerialHash`, `mode`, `preissued`,
`nonce`, `jti`, `iat`, `exp` = iat + 15 min. En BD solo hash del token +
jti/nonce. Es de un solo uso: autoriza un arranque y un único cierre.

### `POST /v1/deployments/complete` — `Idempotency-Key`

```json
{ "deploymentToken": "<JWT>", "deploymentId": "dep_…",
  "result": { "status": "success", "errorCode": null,
              "message": null, "durationSeconds": 600 } }
// 200 { "deploymentId": "dep_…", "status": "success", "alreadyRecorded": false }
```

Anti-replay: verifica firma/typ y el registro por jti+hash; un solo
cierre (UPDATE condicionado). Repetir el mismo resultado →
`alreadyRecorded: true`; uno distinto → `409 result_already_recorded`.
El `exp` corto limita el arranque, no el cierre: se acepta hasta 72 h
después del `exp` (despliegues largos / vuelta de offline); pasado eso,
`410 deployment_token_expired`.

### `POST /v1/deployments/preissue` — Bearer entitlement + `Idempotency-Key`

Solo planes con `offline-preissue`, solo Builder (`scope=builder`) y modos `supplier`/`enduser`. Para trabajo offline explícito del
proveedor/usuario: lote todo-o-nada (si no hay cuota/créditos para el
lote entero, `402` y no se consume nada), máximo por plan (10/50, tope
absoluto 50), `expiresInHours` 1–72 (def. 72).

```json
// petición: targetSerialHash único, o targetSerialHashes[count] con null
// donde aún no se conoce la serie del equipo destino
{ "count": 5, "profileHash": "<sha256>", "usbIdHash": "<sha256>",
  "mode": "usb", "expiresInHours": 72,
  "targetSerialHashes": ["<sha256>", null, null, null, null] }
// 201 { "count": 5, "tokens": [ { "deploymentId": "dep_…",
//   "deploymentToken": "<JWT zd-deployment, preissued:true>",
//   "tokenType": "zd-deployment", "expiresAt": "…",
//   "targetSerialHash": "…" } ] }
```

Cada token queda registrado por hash/jti, ligado a perfil/USB (y serie si
se conoce), de un solo uso, y se cierra con `/complete` al volver la
conexión. Sin `targetSerialHash`, el motor solo puede comprobar
perfil/USB/exp/firma: es el compromiso explícito del modo offline.

### Administración (solo si `ADMIN_TOKEN` está configurado)

| Método y ruta | Descripción |
|---|---|
| `POST /v1/admin/bootstrap` | Alta manual: tenant + API key + licencia + perfil + motor + créditos. Acepta `plan` (def. `pro-msp` por compatibilidad), `deploymentQuota` (null o entero), `licenseExpiresAt`, `credits`. Devuelve claves en claro **una sola vez** y plan/features/modes/limits. |
| `POST /v1/admin/licenses/:id/revoke` | Revoca la licencia y todos sus entitlements vivos. |
| `POST /v1/admin/licenses/:id/reset-devices` | Desvincula dispositivos Builder y revoca entitlements (p. ej. PC del técnico sustituido). |

### Endpoints MSP anteriores (se mantienen)

| Método y ruta | Auth | Descripción |
|---|---|---|
| `GET /health` | — | Estado (fuera del rate limit). |
| `GET /v1/signing-keys`, `GET /.well-known/jwks.json` | — | Claves públicas por kid (vigente + retiradas). Diagnóstico/rotación: el cliente debe **fijar (pin)** su clave en el binario, no confiar en esta respuesta. |
| `GET /v1/manifests/public-key` | — | Clave pública vigente + kid. |
| `GET /v1/credits` | API key | Saldo y últimos movimientos del ledger. |
| `POST /v1/deployment-tokens` | API key | Token opaco de un solo uso (15 min), descuenta 1 crédito. Flujo RMM anterior; el flujo nuevo es reserve/complete. |
| `POST /v1/manifests/redeem` | token | Canjea el token y devuelve manifiesto firmado + sobre ES256 + `resultToken`. |
| `POST /v1/deployments/:id/result` | `X-Result-Token` o API key | Registra el resultado del flujo manifiesto. |

Auth del tenant MSP: `Authorization: Bearer <apiKey>` o `X-API-Key`.

### Códigos de error estables

`validation`, `invalid_json`, `body_too_large`, `unauthorized`,
`entitlement_required`, `entitlement_invalid`, `entitlement_expired`,
`entitlement_revoked`, `license_not_found`, `license_revoked`,
`license_expired`, `license_not_active`, `tenant_suspended`,
`device_limit_reached`, `device_binding_mismatch`, `mode_not_in_plan`,
`feature_not_in_plan`, `profile_limit_reached`, `insufficient_credits`,
`missing_idempotency_key`, `idempotency_conflict`,
`deployment_token_invalid`, `deployment_token_expired`,
`deployment_revoked`, `result_already_recorded`, `rate_limited`,
`not_found`, `internal_error` (y los del flujo manifiesto:
`profile_not_found`, `token_already_used`, `token_expired`, …).

## Seguridad (diseño)

- **Solo hashes en BD**: licenseKeys, API keys, tokens de despliegue
  (opacos y JWT), resultTokens. Ninguna respuesta incluye hashes de
  secretos. Comparación en tiempo constante donde aplica.
- **JWT ES256 con kid**: la clave privada vive solo como secreto del
  servidor (`SIGNING_KEY_JWK`); Builder/motor verifican con la pública
  fijada por kid. Rotación: clave nueva + kid nuevo, la pública anterior
  en `SIGNING_RETIRED_PUBLIC_KEYS_JSON` hasta que caduquen sus tokens
  (entitlement 72 h + ventana de cierre 72 h ≈ 6 días), luego se retira.
  En `ENVIRONMENT=production` sin secreto, error (nunca clave efímera).
- **Revocación real**: cada entitlement y autorización se comprueba
  contra BD (jti, estado de licencia/tenant, dispositivo vinculado), no
  solo contra la firma. Revocar la licencia corta refresh/reserve al
  instante; los tokens de despliegue ya emitidos viven hasta su exp
  (15 min online; hasta 72 h los preemitidos: es el riesgo asumido del
  offline, acotado por lote y exp).
- **Consumo atómico y fail-closed**: cuota y créditos con UPDATE
  condicionado (nunca saldo negativo); si algo falla tras consumir, se
  devuelve. Preissue es todo-o-nada.
- **Un solo uso**: cierre de despliegue y canje de tokens con UPDATE
  condicionado; solo un llamante gana aunque haya concurrencia.
- **Rate limiting** por IP (global 120/min, activación 10/min; en memoria
  por isolate: orientativo, producción = reglas Cloudflare/WAF),
  **auditoría sin secretos** (ni claves, ni tokens, ni hashes de
  dispositivo), validación de entradas y límite de cuerpo (64 KB).

## Variables y secretos (solo nombres)

Variables en `wrangler.toml` (`[vars]`): `ENVIRONMENT`,
`RATE_LIMIT_PER_MINUTE`, `ACTIVATION_RATE_LIMIT_PER_MINUTE`,
`DEPLOYMENT_TOKEN_TTL_MINUTES` (tope 15), `ENTITLEMENT_TTL_HOURS`
(tope 72), `SIGNING_KEY_ID` (kid vigente),
`SIGNING_RETIRED_PUBLIC_KEYS_JSON` (públicas retiradas, no es secreto),
`ARTIFACT_BASE_URL`.

Secretos con `wrangler secret put` (nunca en el repo):

- `ADMIN_TOKEN` — habilita `/v1/admin/*`. Valor largo y aleatorio.
- `SIGNING_KEY_JWK` — JWK privado ECDSA P-256 (antes
  `MANIFEST_SIGNING_KEY_JWK`; ambos nombres se aceptan). Generarlo en
  local con `node scripts/generate-signing-key.mjs <kid>` y pegarlo solo
  en el prompt de `wrangler secret put`.

Bindings: `DB` (D1) y `ARTIFACTS` (R2), ver `wrangler.toml` de ejemplo
sin IDs reales.

## Despliegue en Cloudflare (cuando Teo lo apruebe — NO activo)

Nada de esto se ha ejecutado: es la guía para el día que se apruebe crear
la cuenta/recursos y asumir el coste.

1. Crear cuenta de Cloudflare y decidir plan (ver costes).
2. Instalar Wrangler en local (`npm i -D wrangler` o `npx wrangler`) y `wrangler login`.
3. Crear la D1: `wrangler d1 create zerodeploy-cloudapi` y copiar el `database_id` a `wrangler.toml`.
4. Crear el bucket R2: `wrangler r2 bucket create zerodeploy-artifacts`.
5. Aplicar el esquema: `wrangler d1 execute zerodeploy-cloudapi --remote --file=./schema.sql`.
   (La migración `0002` es solo para BD del prototipo anterior.)
6. Generar la clave de firma (`node scripts/generate-signing-key.mjs zd-signing-1`),
   guardar la privada como secreto y anotar la pública + kid para fijarla
   en Builder/motor.
7. Secretos: `wrangler secret put ADMIN_TOKEN` y `wrangler secret put SIGNING_KEY_JWK`.
8. Subir el artefacto del motor a R2 calculando antes su SHA-256 y tamaño.
9. `wrangler deploy`. Comprobar `GET /health` y `GET /v1/signing-keys`.
10. Primer alta con `POST /v1/admin/bootstrap` (plan explícito) y guardar
    las claves devueltas en un gestor de secretos.
11. Opcional: dominio propio para API/R2 (`ARTIFACT_BASE_URL`) y decidir
    bucket público con URLs no adivinables o privado con URLs firmadas.

## Costes estimados

Orientativo, a verificar con los precios vigentes de Cloudflare antes de
contratar nada: **Workers Paid 5 USD/mes** (el gratuito podría bastar
para pruebas); **D1** prácticamente incluido a este volumen (pocas
escrituras por despliegue); **R2** céntimos por GB-mes y **egress
gratis**; dominio opcional ~10 USD/año. Total realista al arrancar:
**~5 USD/mes** más impuestos.

## Operación y recuperación

- **Alta de cliente**: bootstrap con plan/cuota/créditos; entregar la
  licenseKey por canal seguro (se muestra una vez). Sin registro/pagos
  automáticos todavía.
- **Revocar / reset**: endpoints admin de arriba; efecto inmediato en
  refresh/reserve. Los preemitidos vivos no se pueden retirar del USB:
  expiran solos (≤ 72 h).
- **Rotación de clave**: generar par con kid nuevo → secreto nuevo +
  `SIGNING_KEY_ID` nuevo + pública anterior en
  `SIGNING_RETIRED_PUBLIC_KEYS_JSON` → desplegar → a los ~6 días retirar
  la antigua. Builder/motor deben llevar fijadas ambas públicas durante
  la transición (actualización del binario antes de rotar).
- **Copia/restauración D1**: exportar periódicamente
  (`wrangler d1 export`) y probar la restauración en staging; la BD solo
  contiene hashes, pero perderla = perder licencias/cuotas/auditoría.
  Si se pierde la clave privada de firma: generar otra con kid nuevo y
  actualizar Builder/motor; los entitlements vivos dejan de verificar y
  los clientes reactivan con su licenseKey.
- **Purga**: `idempotency_keys` (pueden contener un token recién creado)
  y entitlements/autorizaciones caducados deben purgarse (TTL 24 h /
  retención decidida); aún no hay tarea automática.
- **Incidencias**: `audit_log` registra activaciones, reservas,
  preemisiones, cierres y revocaciones sin secretos; alertas de
  errores/coste en Cloudflare pendientes de configurar.

## Privacidad

Se guardan hashes (no valores en claro) de: licenseKey, API key,
`deviceIdHash` (equipo Builder), `profileHash`, `usbIdHash` y
`targetSerialHash` (serie del equipo destino). Aun hasheados son
identificadores pseudónimos estables: tratarlos como datos personales a
efectos de retención y derechos RGPD. No se guardan nombres de equipo,
usuarios, series en claro ni contenido de perfiles en este flujo (el
`profile.config` del flujo MSP sí va en claro en D1: no meter secretos
ahí). Retención, textos legales (términos, DPA) y base jurídica:
pendientes de decisión/revisión antes del primer cliente.

## Límites conocidos

- Sin registro de clientes, pagos, facturación ni panel: alta manual.
- El límite de perfiles cuenta hashes: editar un perfil consume un
  hueco nuevo hasta que se implemente registro de perfiles con id
  estable o ventana de conteo. Decisión pendiente.
- Cuota mensual sin prorrateo ni arrastre; sin reembolso automático si
  un despliegue reservado/preemitido caduca sin usarse o falla.
- Respuestas de idempotencia en D1 pueden contener tokens: falta
  TTL/purga y/o cifrado.
- Rate limiting por isolate, no global; ledger de créditos se inserta
  tras el UPDATE de saldo (posible descuadre si falla entre medias).
- Descarga de artefactos sin URLs firmadas de R2 privado todavía.
- Sin tests contra Cloudflare real: D1 se valida sobre SQLite local con
  el mismo SQL; R2 solo a nivel de metadatos.

## Decisiones pendientes de Teo

1. Planes: ¿cuota free 3/mes y pro-tech 25/mes, perfiles 1/5/ilimitado,
   dispositivos 1/2/10, preissue 10/50? ¿Precios y qué pasa al agotar
   cuota (créditos extra, bloqueo, upgrade)?
2. ¿`free` necesita licenseKey emitida por nosotros o activación anónima
   con límites? Hoy: licenseKey también para free.
3. Reembolso de cuota/crédito si el despliegue falla o el token caduca
   sin usar; caducidad de créditos comprados.
4. Conteo de perfiles por hash frente a registro de perfiles con id.
5. Ventana offline: ¿72 h de preissue es aceptable o se acorta? ¿Se
   exige serie del equipo destino siempre que se conozca?
6. Cuenta Cloudflare, plan de pago, dominio, y quién custodia
   `ADMIN_TOKEN` y la clave de firma.
7. Pasarela de pago, IVA/facturación y textos legales/RGPD.

## Checklist de producción

- [ ] Aprobación de Teo para cuenta, plan de pago y dominio.
- [ ] Decisiones de planes/precios/reembolsos cerradas (arriba).
- [ ] Secretos generados fuera del repo; clave pública + kid fijados en
      Builder/motor y rotación ensayada en staging.
- [ ] R2 privado con URLs firmadas (o decisión documentada de público).
- [ ] Purga/TTL de idempotencia y caducados; retención de auditoría;
      copias D1 y prueba de restauración.
- [ ] Rate limiting global (WAF) y alertas de errores/coste.
- [ ] Contrato de perfil versionado; compatibilidad Builder/motor ↔ JWT.
- [ ] RGPD/privacidad y textos legales revisados.
- [ ] Staging separado, despliegue reproducible, revisión de seguridad
      adversarial antes del primer cliente de pago.

## Tests

```bash
cd CloudApi
node --test
```

Cubren: flujo MSP anterior completo; activación con entitlement ES256
(claims, firma, hash en BD), device binding por plan, refresh con
rotación/expiración, reserve+complete (ligado a perfil/USB/serie/modo,
cuota, idempotencia, anti-replay, token manipulado), límites
(cuota/créditos/perfiles/modos), preissue todo-o-nada ≤ 72 h y complete
offline, revocación y reset de dispositivos, firma/rotación por kid,
rate limit de activación, auditoría sin secretos, y el adaptador D1 con
el `schema.sql` real (flujo MSP y comercial).
