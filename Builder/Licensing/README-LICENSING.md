# Licencias del Builder (comercial vs LAB)

## Diseño

- **Free** es el modo por defecto: USB taller, catálogo Winget,
  backup básico, máximo 10 despliegues por USB.
- **Pro (`pro-tech` / `pro-msp`) solo existe con un entitlement JWT
  ES256 firmado** por la API de licencias, vigente (72 h) y vinculado a
  este equipo (`deviceBinding` = `deviceIdHash`). No hay botón ni
  ajuste local que active Pro; ni `apps.json` ni un perfil conceden
  nada (su edición es solo una foto informativa).
- El gating es **por features y límites del entitlement**
  (`white-label`, `domain`, `custom-apps`, `desktop-files`,
  `backup-pro`, `usb-supplier`, `usb-enduser`, `oem-drivers`,
  `offline-preissue`; modos `workshop`/`supplier`/`enduser`; límites
  `maxProfiles`, `maxInstallationsPerUsb`, `maxPreissueBatch`,
  `allowedUsbModes`). Mismos tokens que `CloudApi/src/plans.js` y WinPE.
- La **clave de licencia no se guarda**. Solo se conserva el
  entitlement, protegido con **DPAPI CurrentUser** en
  `%LocalAppData%\ZeroDeploy\Builder\entitlement.dpapi`.
- `deviceIdHash = SHA256(salt app + MachineGuid + SID usuario)`. Solo
  viaja el hash; nunca MachineGuid, SID ni series en claro.
- Al crear un USB Pro comercial, tras firmar el perfil el Builder pide
  el **entitlement USB** (`scope=usb`, 72 h) ligado a `profileHash`
  (SHA256 de los bytes exactos de `usb-profile.json`, única fuente) +
  `usbIdHash` (fórmula única `zerodeploy-usb-id-v1:serial:<serie
  normalizada>`, igual que WinPE) + modo, y preemite tokens offline en
  supplier/enduser (límite del USB con tope del plan, ≤72 h). Viajan
  `entitlement.jwt` y `offline-deployment-tokens.json`, cubiertos por el
  manifiesto firmado. **Nunca viaja el entitlement Builder ni la clave.**
  Con API placeholder, sin red o pendrive sin serie, crear USB Pro
  comercial se bloquea sin tocar el pendrive. LAB no llama a la API.

## Contrato API

```
POST /v1/licenses/activate  { licenseKey, deviceIdHash, builderVersion }
POST /v1/licenses/refresh   (Bearer Builder) { deviceIdHash }
POST /v1/licenses/usb-entitlement (Bearer Builder)
  { profileHash, usbIdHash, mode, features, maxInstallations }
POST /v1/deployments/preissue (Bearer Builder + Idempotency-Key)
  { count, profileHash, usbIdHash, mode, expiresInHours, usbEntitlementJti }
→ entitlement JWT: header { alg:"ES256", typ:"zd-entitlement", kid }
  payload { scope: builder|usb, plan, features[], modes[], limits{},
            deviceBinding, iat, exp (72 h), jti, sub }
  (respuesta { "entitlement": "..." } o el JWT en texto plano)
```

Base configurable con `ZERODEPLOY_LICENSE_API_BASE` o `license-api.json`
junto al ejecutable (`{ "apiBaseUrl": "https://..." }`). Por defecto es
el **placeholder no activo `https://api.zerodeploy.example`**: con él
no se envía nada y la activación se rechaza con mensaje claro. Solo
https (http solo en localhost).

## Antes del despliegue comercial (obligatorio)

1. Generar el par ECDSA P-256 del servidor; la **privada vive solo en
   el servidor**.
2. Sustituir en `Licensing/Entitlement.cs` (`PinnedEntitlementKeys`)
   el placeholder por la **clave pública SPKI base64 real y su kid**.
   Mientras siga el placeholder, la verificación falla cerrada
   (fail-closed): ningún entitlement activa Pro.
3. Configurar la base real de la API (arriba) y desplegar el servicio.
4. Compilar la release comercial **sin laboratorio**:
   `dotnet publish -c Release -p:ZeroDeployDisableLab=true`
   y comprobar que el kit **no incluye `lab-mode.json`** ni
   `license-api.json` de desarrollo.

## Laboratorio (LAB)

- Solo con `lab-mode.json` junto al ejecutable o `ZERODEPLOY_LAB=1`.
  No hay forma de encenderlo desde la UI comercial y no debe ir en el
  kit comercial. Con `-p:ZeroDeployDisableLab=true` es imposible
  aunque exista el archivo/variable.
- Marca visual LAB permanente (banner + título + plan), perfiles con
  `lab:true` y USB con `edition:"pro-lab"`, `licenseSource:"lab"`,
  `lab:true` firmados: no confundibles con Pro comercial. El
  servidor/WinPE debe rechazar un USB LAB como comercial.
- En LAB la activación comercial está deshabilitada.

## Tests

`Builder/Tests/ZeroDeploy.Builder.Licensing.Tests` (sin red ni
paquetes): `dotnet run -c Release --project Tests/ZeroDeploy.Builder.Licensing.Tests`
desde `Builder/`. Cubre firma ES256, caducidad, device binding,
kid/typ/alg, placeholder fail-closed, gating, LAB y device hash.
