# Cuenta local — Builder (DPAPI, temporal confirmada y contrato USB)

La cuenta local que WinPE crea en cada equipo desplegado se configura en
el paso 1 del Builder («Cuenta local del equipo desplegado»). Nunca hay
una clave conocida ni por defecto. El contrato que consume WinPE está
documentado en `DeployEngine/WinPE/README-LOCAL-ACCOUNT.md`; este archivo
documenta la parte del Builder y debe coincidir con él.

## Modos

- **`technician`** (solo USB de taller): clave definida por el técnico
  (mínimo 12 caracteres, 3 de 4 clases, sin el usuario y sin claves
  conocidas). Se guarda **cifrada con DPAPI CurrentUser** en
  `%LocalAppData%\ZeroDeploy\Builder\local-account-secrets.dpapi`,
  ligada al `profileId` del perfil local (o a la configuración suelta
  autoguardada). No va en el JSON del perfil, ni en el autoguardado, ni
  en la exportación — ni en claro ni cifrada —, ni en `apps.json`, ni en
  la carpeta de trabajo. Al exportar/importar hay que reintroducirla; al
  duplicar un perfil local se copia solo dentro del almacén DPAPI; al
  eliminar el perfil se borra su entrada. «Olvidar clave guardada» la
  borra sin tocar el perfil.
- **`temporary`**: clave aleatoria generada en el Builder (CSPRNG, 5
  grupos de 4 sin caracteres ambiguos). Se muestra una sola vez, con
  botón de copiar, y **sin marcar la confirmación «He copiado/guardado
  esta clave temporal…» no se puede guardar la configuración ni crear
  el USB**. No se guarda en ningún sitio del Builder: vive en memoria y
  se borra de pantalla y memoria tras crear el USB, así que cada USB
  lleva una temporal distinta. Al cargar un perfil o reabrir el Builder
  hay que generar y confirmar una nueva.
- **Proveedor y usuario final** fuerzan siempre `temporary` +
  `mustChangePassword: true`, aunque el perfil deseara `technician`.
  En taller, `temporary` también fuerza el cambio obligatorio (es lo
  que WinPE aplica al leer ese modo).

El perfil/autoguardado/exportación solo llevan la configuración sin
secreto: `localAccount: { username, passwordMode, mustChangePassword }`
(perfil v4; los v1–v3 se leen con valores por defecto). Usuario por
defecto `usuario`, 1–20 caracteres `[A-Za-z0-9._-]`, sin punto final y
no reservado, igual que valida WinPE.

## Contrato en `usb-profile.json`

```json
{
  "localAccount": {
    "username": "usuario",
    "passwordMode": "temporary",
    "passwordProtected": "unattend-base64:<base64 de UTF16LE(clave+Password)>",
    "mustChangePassword": true
  },
  "localAccountSignatureAlgorithm": "RS256-PKCS1-CSPBLOB",
  "localAccountSignature": "<base64 RSA-SHA256>"
}
```

Solo esos cuatro campos en `localAccount`; nunca un campo `password` en
claro y nunca la clave en `apps.json`. La firma es RSA-SHA256 PKCS#1
con la clave de firma USB sobre
`ASCII(canónicoV2 + "." + canónicoLocalAccountV1)`, donde el canónico
local es la lista base64url (UTF-8, sin `=`) unida por `.` de
`zerodeploy-usb-local-account-v1`, `username`, `passwordMode`,
`passwordProtected`, `password` (siempre `""`: el Builder no emite
clave en claro) y `mustChangePassword` (`"true"`/`"false"`). Es el
mismo patrón que `backupSignature`/`entitlementSignature`, y el
manifiesto firmado del paquete cubre además los bytes exactos de
`usb-profile.json`, así que editar el objeto en el pendrive invalida
firma y manifiesto.

## Limitación offline (explícita)

`unattend-base64` es el ofuscado de Windows en unattend
(`PlainText=false`), **no cifrado**: WinPE debe recuperar la clave sin
red y sin que nadie teclee un secreto, así que quien posea el USB
puede recuperarla igual. Un cifrado AES/RSA/DPAPI en el USB exigiría
meter la clave de descifrado en `boot.wim`, extraíble igualmente; por
eso WinPE rechaza esos esquemas en vez de fingir seguridad. La
protección real es:

1. la clave no viaja en claro a simple vista en perfil, manifiesto,
   registros ni capturas;
2. la firma impide sustituirla por una conocida editando el pendrive;
3. en proveedor/usuario es temporal de un solo USB con cambio
   obligatorio en el primer inicio: muere al entregar el equipo;
4. la de taller debe ser única de ZeroDeploy (nunca de dominio ni
   personal) y rotarse si se pierde un USB.

La misma temporal se aplica a todos los despliegues de ese USB hasta
que cada usuario la cambia en su primer inicio; para una clave distinta
por equipo sin entregarla antes, WinPE tiene el modo `generated`
(genera y muestra una vez en la pantalla final), que el Builder no
emite porque su flujo exige copiarla y confirmarla antes de crear el
USB.

DPAPI también tiene su límite: protege la clave definida en reposo
frente a otros usuarios/equipos y frente a copiar el archivo, pero
cualquier proceso que corra como el mismo usuario de Windows puede
descifrarla.

## Tests

`Builder/Tests/ZeroDeploy.Builder.LocalAccount.Tests` (sin paquetes,
enlaza `Models/LocalAccount.cs` y `Models/BuilderModels.cs`):
`dotnet run -c Release` desde esa carpeta. Cubre modos forzados,
validación de usuario/clave, generación temporal, formato
`unattend-base64`, canónico firmado y que el JSON de perfil no contiene
ningún campo de clave.
