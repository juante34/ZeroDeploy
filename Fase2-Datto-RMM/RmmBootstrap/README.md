# ZeroDeploy Bootstrap para RMM

Lanzador mínimo y genérico para Datto RMM / PCSM, NinjaOne, Atera y RMM
similares. Se instala **una sola vez** como componente/script en el RMM y ya no
hay que resubir ZIPs en cada actualización del motor: en cada ejecución pide un
token de despliegue a la API, descarga un **manifiesto firmado**, verifica la
firma ECDSA P-256 y el SHA-256 de cada artefacto, descarga el motor compilado
(`ZeroDeploy.Staging.exe`) a una carpeta versionada y lo ejecuta.

> El bootstrap **no contiene lógica de despliegue**: no formatea, no
> particiona, no toca BCD y no reinicia. Todo eso, si procede, lo hace el motor
> compilado. El modo por defecto es **DryRun**; `Execute` debe pedirse de forma
> explícita.

## Archivos

| Archivo | Qué es |
|---|---|
| `ZeroDeploy-Bootstrap.ps1` | El bootstrap. Es lo único que se sube/pega en el RMM. |
| `README.md` | Este documento. |
| `ejemplo-variables.env` | Ejemplo de variables sin secretos (referencia, no se sube). |
| `CHECKLIST-PRUEBA.md` | Checklist de prueba en laboratorio. |
| `manifiesto.ejemplo.json` | Ejemplo del sobre de manifiesto firmado (**firma inválida a propósito**, solo como referencia del formato). |

## Flujo de una ejecución

1. Lee parámetros o variables de entorno `ZD_*` (ver tabla). Parámetro >
   entorno > defecto.
2. Fuerza TLS 1.2+ y exige HTTPS en API, manifiesto y artefactos. Nunca
   desactiva la validación de certificados.
3. `POST {ZD_API_BASE_URL}/v1/deployment-tokens` con la API key y
   `Idempotency-Key` → la API descuenta 1 crédito y devuelve
   `deploymentTokenId`, `token` de un solo uso (15 min) y créditos restantes.
4. Canjea el token en `POST /v1/manifests/redeem` y verifica el sobre:
   - algoritmo `ES256` (ECDSA P-256 + SHA-256) y `keyId` esperado si se fija;
   - **firma ECDSA P-256** sobre los bytes exactos del `payload` (base64),
     con la clave pública fijada en el componente o configurada por variable;
   - que el manifiesto es para el `ZD_PROFILE_ID` pedido y no está caducado;
   - nombres de artefacto seguros (sin rutas ni `..`), tipos admitidos
     (`staging`/`profile`/`pack`) y SHA-256 con formato válido.
   Si algo no verifica, **falla cerrado**: no descarga ni ejecuta el motor,
   tampoco en DryRun.
5. Descarga los artefactos a
   `%ProgramData%\ZeroDeploy\Bootstrap\versions\<engineVersion>\<deploymentId>\`
   y verifica tamaño (si el manifiesto lo declara) y **SHA-256** de cada uno.
   Un artefacto que no coincide se borra y se aborta.
6. Ejecuta el staging compilado con argumentos fijos y seguros según su
   contrato CLI:

   ```
   ZeroDeploy.Staging.exe --dry-run|--execute --profile "<ruta>\profile.json" --log "<ruta>\staging-....log"
   ```

   El manifiesto **no puede** inyectar comandos ni argumentos alternativos.
   El token de despliegue viaja solo en variables de entorno del proceso hijo
   (`ZD_RESULT_TOKEN`, `ZD_DEPLOYMENT_ID`, `ZD_API_BASE_URL`,
   `ZD_PROFILE_ID`, `ZD_MODE`), nunca en la línea de comandos ni a disco.
7. Captura stdout/stderr y el código del staging (con timeout configurable),
   lo vuelca al log del job del RMM y registra el resultado en la API
   (`POST /v1/deployments/{id}/result`, best-effort: si falla, no enmascara el
   resultado real).
8. Limpieza: el token solo existió en memoria; perfil y manifiesto se borran
   siempre (salvo `-KeepArtifacts`, solo laboratorio). En DryRun se borra toda
   la carpeta de trabajo; en Execute se conserva el motor versionado para
   auditoría/rollback, sin datos del perfil. Los logs quedan en
   `%ProgramData%\ZeroDeploy\Bootstrap\logs\`.

Además: mutex de instancia única (dos jobs simultáneos en el mismo equipo no
se pisan), prechequeo de espacio libre según tamaños del manifiesto, y en
`Execute` exige administrador/SYSTEM (lo normal lanzándolo desde el RMM).

## Variables

En Datto/PCSM y NinjaOne las variables del componente/script llegan como
variables de entorno con el nombre que les des: nómbralas exactamente así.
En Atera, mapea sus variables de script a estos nombres de entorno (ver
instalación). Todos los valores del ejemplo son ficticios.

| Variable | Obligatoria | Defecto | Descripción |
|---|---|---|---|
| `ZD_API_BASE_URL` | Sí | — | Base de la API, p. ej. `https://api.example.invalid` (HTTPS). |
| `ZD_API_KEY` | Sí | — | Clave de licencia/API. Alias admitido: `ZD_LICENSE_KEY`. **Variable secreta del RMM.** |
| `ZD_PROFILE_ID` | Sí | — | Perfil de despliegue a aplicar. |
| `ZD_MODE` | No | `DryRun` | `DryRun` (seguro) o `Execute` (explícito). También `dry-run`/`execute`. |
| `ZD_MANIFEST_PUBLIC_KEY` | Sí* | — | Clave pública ECDSA P-256, PEM `PUBLIC KEY` (SPKI) o base64 SPKI. *No hace falta si la clave va fijada en el script (recomendado, ver Seguridad). |
| `ZD_MANIFEST_KEY_ID` | No | — | `keyId` de firma esperado. Recomendado fijarlo. |
| `ZD_API_TIMEOUT_SEC` | No | `30` | Timeout de llamadas a la API/manifiesto (5–300). |
| `ZD_DOWNLOAD_TIMEOUT_SEC` | No | `600` | Timeout por artefacto (30–7200). |
| `ZD_STAGING_TIMEOUT_SEC` | No | `3600` | Timeout del staging (60–14400). El timeout del job del RMM debe ser mayor. |
| `ZD_INSTALL_ROOT` | No | `%ProgramData%\ZeroDeploy\Bootstrap` | Raíz de logs y carpetas versionadas. |

Equivalentes por parámetro (para pruebas manuales en laboratorio):
`-ApiBaseUrl`, `-ApiKey`, `-ProfileId`, `-Mode`, `-ManifestPublicKey`,
`-ManifestKeyId`, `-ApiTimeoutSec`, `-DownloadTimeoutSec`,
`-StagingTimeoutSec`, `-InstallRoot`, más los switches `-ValidateOnly`,
`-KeepArtifacts` y `-AllowInsecureHttpForLab` (HTTP solo en loopback).

> No pases la API key como parámetro en producción: puede quedar en el
> historial del job. Usa la variable secreta del RMM (entorno).

## Instalación única por RMM

### Datto RMM / PCSM

1. (Recomendado) Fija la clave pública en el script antes de subirlo: pega el
   PEM SPKI en `$script:PinnedManifestPublicKeyPem` al principio de
   `ZeroDeploy-Bootstrap.ps1`. Así la clave de confianza no depende de
   variables editables del job.
2. Crea un componente nuevo: categoría Scripts/Applications, SO Windows, tipo
   PowerShell. Pega el contenido completo de `ZeroDeploy-Bootstrap.ps1`.
   **Sin archivos adjuntos**: no hay ZIP que resubir.
3. Crea las variables `ZD_*` de la tabla. Marca `ZD_API_KEY` como secreta si
   tu edición lo permite. Deja `ZD_MODE=DryRun` por defecto en el componente y
   cámbialo a `Execute` solo en el job de despliegue real.
4. Sube el timeout del job por encima de `ZD_STAGING_TIMEOUT_SEC` más el
   tiempo de descarga.
5. Primera ejecución en un equipo de laboratorio con `ZD_MODE=DryRun` y
   revisa la salida (ver checklist).

### NinjaOne

1. Automation → Scripts → nuevo script PowerShell, pega el bootstrap, ejecuta
   como SYSTEM.
2. Define las variables de script con nombres `ZD_*` (llegan como entorno);
   marca la API key como segura si está disponible en tu plan.
3. Igual que en Datto: `ZD_MODE=DryRun` por defecto, timeout del job amplio.

### Atera

1. Scripts → nuevo script PowerShell con el contenido del bootstrap.
2. Atera sustituye sus variables en el texto del script; para no tocar el
   bootstrap, crea un envoltorio de 3 líneas que mapee y llame, o define las
   variables con los nombres `ZD_*` si tu flujo las expone como entorno:

   ```powershell
   $env:ZD_API_BASE_URL = '{{api_base_url}}'
   $env:ZD_API_KEY      = '{{api_key}}'
   $env:ZD_PROFILE_ID   = '{{profile_id}}'
   $env:ZD_MODE         = '{{mode}}'   # DryRun por defecto
   # ... a continuación, el contenido de ZeroDeploy-Bootstrap.ps1
   ```

   Ojo: si la API key queda sustituida en el texto guardado del script, trátala
   como secreto expuesto a quien pueda ver scripts en Atera; prefiere el
   mecanismo de variables secretas/entorno que ofrezca tu edición.

### Otros RMM

Cualquier RMM que ejecute PowerShell como SYSTEM con variables de entorno
sirve: pega el script, define `ZD_*`, timeout amplio, DryRun por defecto.

## Actualizar el motor sin resubir nada al RMM

1. Publica el nuevo `ZeroDeploy.Staging.exe` (y packs si cambian) en el
   almacenamiento de artefactos, con su SHA-256 y tamaño.
2. Genera un manifiesto nuevo (`engineVersion` nueva, hashes nuevos,
   caducidad corta) y fírmalo con la clave privada ECDSA P-256 en el
   Builder/API. La privada **nunca** va en el RMM ni en el equipo.
3. La API empieza a servir el manifiesto nuevo al crear despliegues. Los
   equipos descargan y verifican la versión nueva en la siguiente ejecución.
   El componente del RMM no se toca.
4. **Rollback**: vuelve a servir el manifiesto de la versión anterior (firmado
   y no caducado). La carpeta `versions\<version>\` anterior puede seguir en el
   equipo para auditoría, pero el bootstrap siempre descarga y verifica lo que
   diga el manifiesto vigente; no reutiliza binarios sin verificar.
5. Solo hay que actualizar el componente en el RMM si cambia la clave pública
   fijada (rotación), la URL base de la API o el propio bootstrap. Para rotar
   la clave sin corte: publica manifiestos con `keyId` nuevo solo después de
   actualizar el componente en los clientes, o acepta una ventana de
   mantenimiento; el bootstrap admite una sola clave de confianza a la vez.

## Contrato de API que espera el bootstrap

La API es responsabilidad del servicio ZeroDeploy; el bootstrap espera esto:

### Crear despliegue

```
POST {ZD_API_BASE_URL}/v1/deployment-tokens
Authorization: Bearer <ZD_API_KEY>
Idempotency-Key: <guid>
Content-Type: application/json

{ "profileId": "perfil-ejemplo", "mode": "DryRun",
  "computerName": "PC-LAB-01", "bootstrapVersion": "1.0.0" }
```

Respuesta `201`:

```json
{ "deploymentTokenId": "dtk_123", "token": "<token corto, un solo uso>",
  "expiresAt": "2026-01-01T01:00:00Z", "profileId": "perfil-ejemplo",
  "creditsRemaining": 9 }
```

Crear el token descuenta 1 crédito. El token caduca en 15 minutos y solo sirve
para canjear el manifiesto una vez; la API key solo se usa en esta llamada.

### Manifiesto firmado

`POST {ZD_API_BASE_URL}/v1/manifests/redeem` con `{ "token": "<token>" }`
devuelve `envelope`, el manifiesto legible y `resultToken` (ver
`manifiesto.ejemplo.json`). El bootstrap verifica el sobre:

```json
{ "algorithm": "ES256", "keyId": "zd-signing-2026-01",
  "payload": "<base64 del JSON canónico del manifiesto, bytes exactos firmados>",
  "signature": "<base64 de la firma ECDSA P-256/SHA-256>" }
```

Firmar el `payload` como bytes opacos evita problemas de canonicalización
JSON: la API serializa el manifiesto una vez, firma esos bytes y los sirve en
base64. La firma se acepta en formato IEEE P1363 `r||s` (64 bytes, el de
.NET/JOSE) o DER (OpenSSL); el bootstrap convierte DER a P1363.

Payload del manifiesto (JSON dentro del base64):

```json
{ "profileId": "perfil-ejemplo", "engineVersion": "1.0.0",
  "issuedAtUtc": "2026-01-01T00:00:00Z", "expiresAtUtc": "2026-01-01T01:00:00Z",
  "artifacts": [
    { "name": "ZeroDeploy.Staging.exe", "kind": "staging",
      "url": "https://descargas.example.invalid/engine/1.0.0/ZeroDeploy.Staging.exe",
      "sha256": "<64 hex>", "size": 12345678 },
    { "name": "profile.json", "kind": "profile",
      "url": "https://api.example.invalid/v1/deployments/dep_123/profile",
      "sha256": "<64 hex>", "size": 2048 },
    { "name": "pack.zip", "kind": "pack",
      "url": "https://descargas.example.invalid/packs/pack.zip",
      "sha256": "<64 hex>", "size": 987654321 }
  ] }
```

Reglas que impone el bootstrap: exactamente un `staging` (`.exe`); `profile`
(`.json`) opcional si el manifiesto firmado trae `profile.config`, que el
bootstrap materializa como `profile.json`; `pack` solo `.zip/.wim/.esd/.cab`;
nombres sin rutas; URLs HTTPS (absolutas o relativas a la base);
`expiresAtUtc` obligatorio (tolerancia de reloj: 5 minutos); `profileId` debe
coincidir con el pedido. Las descargas de artefactos **no** llevan el token:
deben usar URL firmada de corta duración o pública, y nunca se registran las
query strings en logs.

### Registrar resultado

```
POST {ZD_API_BASE_URL}/v1/deployments/{deploymentId}/result
X-Result-Token: <resultToken>

{ "status": "success|failed", "mode": "DryRun|Execute",
  "bootstrapExitCode": 0, "stagingExitCode": 0, "engineVersion": "1.0.0",
  "message": "...", "finishedAtUtc": "..." }
```

Best-effort: si este POST falla, el bootstrap avisa en el log pero conserva el
código de salida real del despliegue.

## Seguridad

- **Fail-closed**: sin clave pública válida, con firma inválida, manifiesto
  caducado/de otro perfil o hash que no coincide, no se ejecuta nada. Esto
  aplica también a DryRun: nunca se ejecuta un binario sin verificar.
- **Clave pública fijada (pinning)** en el componente = recomendada en
  producción. Si va por variable, quien pueda editar variables del job puede
  cambiar la confianza; compénsalo con permisos del RMM y `ZD_MANIFEST_KEY_ID`.
- La clave privada de firma vive solo en Builder/API (idealmente HSM/KMS o
  secreto del proveedor cloud). Nunca en el RMM, el repo del cliente ni el
  equipo. Generación de referencia (laboratorio):

  ```bash
  openssl ecparam -name prime256v1 -genkey -noout -out zd-signing-key.pem
  openssl ec -in zd-signing-key.pem -pubout -out zd-signing-pub.pem   # PEM "PUBLIC KEY" (SPKI)
  ```

- **Secretos**: API key solo en variable secreta del RMM y en memoria; token
  de despliegue solo en memoria y en el entorno del staging. Ambos se
  redactan de los logs del bootstrap (`[REDACTED]`), y las URL se registran
  sin query string. El perfil descargado se borra al terminar.
- **TLS**: 1.2+ forzado, HTTPS obligatorio, sin `SkipCertificateCheck` en
  ningún caso. `-AllowInsecureHttpForLab` solo permite HTTP a loopback.
- **Superficie mínima**: el bootstrap no acepta comandos/argumentos del
  manifiesto ni del servidor más allá de la lista cerrada de artefactos; no
  usa `Invoke-Expression`; no formatea ni reinicia.
- Complementa con **firma Authenticode** del `ZeroDeploy.Staging.exe` y, si el
  cliente lo exige, políticas de AppLocker/WDAC que solo permitan el motor
  firmado. La verificación ECDSA del manifiesto no sustituye a eso.
- Trata el acceso a editar el componente/variables en el RMM como acceso
  administrativo a los equipos: es, en la práctica, ejecución remota de código
  como SYSTEM. MFA y mínimo privilegio en el RMM.

## Códigos de salida (para el RMM)

| Código | Significado |
|---|---|
| `0` | OK: DryRun correcto o staging correcto. |
| `2` | Configuración/argumentos inválidos, o Execute sin privilegios. |
| `3` | Error de red/API o al crear el token/manifiesto. |
| `4` | Manifiesto inválido, caducado o de otro perfil. |
| `5` | Verificación fallida: firma ECDSA o SHA-256/tamaño. **Fail-closed.** |
| `6` | Error descargando un artefacto (o espacio insuficiente). |
| `7` | El staging devolvió error (su código original va en el log y a la API). |
| `8` | Timeout ejecutando el staging. |
| `9` | Error inesperado del bootstrap u otra instancia ya en curso. |

Códigos del staging (referencia del motor compilado): `0` OK, `2` argumentos,
`3` perfil no válido, `4` prechequeo, `10` fase destructiva aún no migrada.
El bootstrap los mapea a `7` para que el RMM distinga "falló el lanzador" de
"falló el motor", conservando el código original en log/API.

## Prueba en laboratorio

Resumen; detalle en `CHECKLIST-PRUEBA.md`.

```powershell
# 1) Solo validar configuración local (sin red ni ejecución):
.\ZeroDeploy-Bootstrap.ps1 -ValidateOnly

# 2) DryRun completo contra la API de laboratorio (defecto seguro):
$env:ZD_API_BASE_URL = 'https://api-lab.example.invalid'
$env:ZD_API_KEY = '<clave de laboratorio>'
$env:ZD_PROFILE_ID = 'perfil-laboratorio'
$env:ZD_MODE = 'DryRun'
.\ZeroDeploy-Bootstrap.ps1
echo $LASTEXITCODE   # esperado: 0

# 3) Execute SOLO en VM con snapshot, tras pasar el checklist:
$env:ZD_MODE = 'Execute'
.\ZeroDeploy-Bootstrap.ps1
```

Casos negativos mínimos antes de producción: firma alterada → `5` sin
ejecutar; hash de artefacto alterado → `5`; manifiesto caducado → `4`;
perfil distinto → `4`; API caída → `3`; sin clave pública en Execute → `2`;
URL `http://` no loopback → `2`.

## Limitaciones

- Requiere Windows con PowerShell 5.1 + .NET Framework 4.8 o PowerShell 7+.
  La verificación ECDSA usa clases .NET (`ECDsa`, `ECParameters` P-256); si el
  runtime no puede verificar, el bootstrap aborta (fail-closed) en vez de
  seguir sin verificar.
- Solo admite firma **ES256** (ECDSA P-256 + SHA-256) y clave pública en PEM
  SPKI/base64 SPKI (no `EC PUBLIC KEY` SEC1 ni otros formatos). Una sola clave
  de confianza a la vez: la rotación requiere actualizar el componente.
- El staging debe ser no interactivo y respetar su contrato CLI
  (`--dry-run/--execute --profile --log`). Si cuelga, el bootstrap lo mata al
  vencer `ZD_STAGING_TIMEOUT_SEC`, pero matar el proceso no garantiza matar
  todo su árbol de hijos; el motor debe gestionar sus propios hijos.
- El reloj del equipo debe estar razonablemente sincronizado (tolerancia de
  5 minutos sobre la caducidad del manifiesto).
- La API descrita es el contrato que el bootstrap espera; implementarla
  (emisión de tokens, firma de manifiestos, almacenamiento de artefactos) es
  trabajo del servicio ZeroDeploy, fuera de este componente.
- Sin conexión a la API no hay despliegue: por diseño no hay modo offline ni
  caché de motor reutilizable sin verificar. Un modo offline/USB es otro
  producto (motor compilado en el propio medio), no este bootstrap.
- El bootstrap no comprueba firma Authenticode del motor descargado; la
  confianza viene de la firma del manifiesto + SHA-256. Añadir Authenticode
  es defensa en profundidad recomendada, no un requisito del bootstrap.
