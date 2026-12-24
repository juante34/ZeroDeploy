# Cuenta local y clave temporal — contrato `localAccount`

Problema que resuelve: la clave local aleatoria se mostraba en la pantalla
final de WinPE y se podía reiniciar sin guardarla, perdiendo el acceso al
equipo. Además, proveedor/usuario final necesitan una clave **temporal**
con **cambio obligatorio en el primer inicio de sesión**, y nunca una clave
conocida o reutilizada entre equipos.

Estado: WinPE/postinstall ya consumen este contrato de forma tolerante
(`Apply-ZeroDeployImage.ps1`, `ZeroDeploy-WinPE.hta`, `SetupComplete.cmd`,
`Set-ZeroDeployLocalAccount.ps1`, `Generate-Autounattend.ps1`). El Builder ya emite
`localAccount` firmado; sin él (perfiles antiguos) se usa el comportamiento
seguro por defecto (ver «Sin contrato»).

## Contrato en `usb-profile.json`

Contrato que emite el Builder (`Builder/Models/LocalAccount.cs`,
`UsbLocalAccountProtector`):

```json
{
  "localAccount": {
    "username": "ZeroDeploy",
    "passwordMode": "generated-temporary",
    "passwordProtected": "zdla1.<salt>.<iv>.<ciphertext>.<mac>",
    "mustChangePassword": true
  },
  "localAccountSignature": "<base64 RSA-SHA256>",
  "localAccountSignatureAlgorithm": "RS256-PKCS1-CSPBLOB"
}
```

| Campo | Valores | Notas |
|---|---|---|
| `username` | 1-20 caracteres, sin `\ / [ ] : ; \| = , + * ? < > @ "`, sin terminar en punto, no reservado | Por defecto en el Builder: `ZeroDeploy`. Se inyecta en `unattend.xml` (`Name`/`DisplayName`/`AutoLogon`) y en las ACL de `SetupComplete.cmd`. |
| `passwordMode` | `technician-defined` \| `generated-temporary` | Ver modos. WinPE también tolera `technician`/`generated`/`temporary`. |
| `passwordProtected` | `zdla1.…` (base64url) | AES-256-CBC + HMAC-SHA256, claves HKDF-SHA256 desde la clave pública de firma fijada en `boot.wim` y datos asociados `profileId\|usbMode\|username\|passwordMode\|mustChange(1/0)`. WinPE lo descifra solo tras verificar la firma. |
| `password` | string | No lo emite el Builder. Solo tolerado si va firmado; no recomendado. |
| `mustChangePassword` | `true` \| `false` | Proveedor/usuario: siempre `true` (el Builder lo fuerza y WinPE lo re-fuerza). |

### Modos

- **`technician-defined`** — clave elegida por el técnico (en el Builder se
  guarda con DPAPI en su equipo, nunca en JSON). Solo USB de **taller**: en
  proveedor/usuario WinPE lo rechaza antes de borrar. No se muestra en la
  pantalla final (exponerla en el equipo del cliente sería filtrar una
  clave reutilizable), pero sí hay que confirmar que está guardada.
- **`generated-temporary`** — clave aleatoria generada en el Builder,
  mostrada y confirmada allí antes de crear el USB, y **vuelta a mostrar
  una vez en la pantalla final de WinPE** con la puerta de confirmación
  (quien instala puede no ser quien creó el USB). En proveedor/usuario es
  el único modo y lleva cambio obligatorio; en taller respeta
  `mustChangePassword`.
- Variantes toleradas al leer: `technician` (= defined), `generated`
  (WinPE genera una única por despliegue e ignora cualquier clave del
  perfil) y `temporary` (temporal con cambio obligatorio forzado; si no
  trae clave, WinPE la genera y la muestra una vez).

### `passwordProtected` zdla1: limitación offline

WinPE debe descifrar sin red y sin que nadie teclee un secreto, así que
todo lo necesario viaja en el USB (la clave pública va fijada en
`boot.wim`): **quien posee el USB y sabe extraer `boot.wim` puede
descifrar la clave**. Protege contra leerla en claro en el perfil,
compartir `usb-profile.json` suelto, registros y capturas; la firma + HMAC
detectan manipulación. Por eso proveedor/usuario llevan temporal de un
solo USB con cambio obligatorio, y la de taller debe ser única de
ZeroDeploy y rotarse si se pierde un USB. WinPE también tolera
`unattend-base64:` (ofuscado Windows) y `base64-utf16le/utf8:`; `dpapi…`/
`rsa…` se rechazan antes de borrar. Nunca se sustituye una clave no
descifrable por una conocida.

Política mínima validada en WinPE antes de borrar: 8-127 caracteres, no
conocida, distinta del usuario, al menos 2 tipos de caracteres o 14+. El
Builder es más estricto (12-64, 3 de 4 clases, sin contener el usuario ni
claves conocidas como subcadena).

## Firma `localAccountSignature` (obligatoria si hay clave en el perfil)

La firma v2 del perfil **no** cubre `localAccount` (igual que pasaba con
`backup`/`backupSignature`). Sin firma separada, cualquiera con acceso al
pendrive podría editar `usb-profile.json` e inyectar una clave conocida.
Por eso:

- Si `localAccount` trae clave en modo `technician(-defined)`/
  `temporary`/`generated-temporary`, **debe** venir firmado; si no, WinPE
  aborta antes de la GUI y sin borrar nada.
- Sin firma solo se acepta `generated`/`temporary` **sin** clave en el
  perfil (usuario validado y cambio obligatorio forzado en
  proveedor/usuario).
- Si viene `localAccountSignature`, se verifica siempre (algoritmo
  `RS256-PKCS1-CSPBLOB` si se declara); firma inválida = abortar.

Firma: RSA-SHA256 PKCS#1 v1.5 con la misma clave del Builder que firma el
perfil, sobre el texto ASCII `canonicoPerfilV2 + "." + canonicoLocalAccount`,
donde cada canónico es campos en base64url (UTF-8, sin `=`) unidos por `.`:

```
canonicoLocalAccount = b64url("zerodeploy-usb-local-account-v1")
  . b64url(username)
  . b64url(passwordMode)       // tal cual viaja: technician-defined|generated-temporary
  . b64url(passwordProtected)  // zdla1.… tal cual
  . b64url(mustChangePassword ? "1" : "0")
```

Es el canónico exacto de `UsbLocalAccountProtector.CanonicalLocalAccount`.
WinPE además acepta, como tolerancia, una variante con modo normalizado
(`technician`/`generated`/`temporary`), campo `password` y
`true`/`false`; el Builder debe emitir siempre la forma canónica de arriba.

## Sin contrato (perfiles actuales)

Sin `localAccount`: usuario `usuario`, clave aleatoria única por
despliegue mostrada una vez en la pantalla final; en proveedor/usuario,
temporal con cambio obligatorio forzado. Es decir, los USB actuales ya
quedan protegidos por la puerta de confirmación y el cambio obligatorio.

## Pantalla final: no se reinicia sin confirmar la clave guardada

- **HTA**: panel dedicado con usuario, modo y —si es temporal o se generó en
  WinPE, nunca la del técnico— la clave en grande. El botón «Reiniciar ahora» nace **deshabilitado** y
  solo se activa al marcar «He guardado la clave en un lugar seguro». El
  resultado lleva `passwordSavedConfirmed`; el motor lo vuelve a comprobar
  y un resultado manipulado sin confirmación cae a la puerta de consola.
- **Consola** (sin HTA o al quedarse en WinPE): `REINICIAR` se rechaza
  hasta escribir **`CLAVE GUARDADA`**. `SALIR` sigue disponible.
- La confirmación se registra en el estado del destino
  (`passwordSavedConfirmed`, `passwordSavedConfirmedAtUtc`) antes de
  reiniciar. Si el despliegue falla **después** de crear la cuenta, la
  pantalla de error también muestra la clave y exige la misma confirmación.
- `winpe-ui.json` (lleva la clave a mostrar, en RAM `X:\`) se borra al
  cerrar la GUI final.

## Cambio obligatorio y registro seguro (postinstall)

WinPE escribe en el destino, **sin la clave**:

- `C:\ProgramData\ZeroDeploy\local-account-state.json` (y copia en
  `C:\ZeroDeploy\`): `username`, `passwordMode`, `mustChangePassword`,
  `passwordHash` (PBKDF2-HMAC-SHA256, 210 000 iteraciones, sal aleatoria
  de 16 bytes — permite auditar qué clave se entregó sin poder
  recuperarla), `deviceSerialNumber`, `computerName`, `usbMode`,
  `profileId`, `createdAtUtc`, `passwordSavedConfirmed(+AtUtc)` y
  `mustChangeAppliedAtUtc`.
- `C:\Windows\Setup\Scripts\ZeroDeploy-LocalAccount.cmd`: solo
  `ZD_LOCAL_USERNAME` y `ZD_LOCAL_MUST_CHANGE` para `SetupComplete.cmd`.
- `usb-deploy-state.json` lleva el resumen sin clave ni hash.

`SetupComplete.cmd` (SYSTEM, tras OOBE y antes del primer inicio) ejecuta
`Set-ZeroDeployLocalAccount.ps1`, que si `mustChangePassword` hace
`net user <usuario> /logonpasswordchg:yes` y registra
`mustChangeAppliedAtUtc`. Si el script falta en un paquete antiguo,
`SetupComplete.cmd` aplica el mismo `net user` con las variables generadas
y deja registro sin clave en
`C:\ProgramData\ZeroDeploy\local-account-setupcomplete.log`. Las ACL usan
el usuario real del estado, no siempre `usuario`. El unattend de Panther
(con la clave) se sigue borrando en `SetupComplete`.

Efecto en el primer arranque: Windows interrumpe el AutoLogon de un solo
uso y exige la clave nueva; tras cambiarla e iniciar sesión continúan
`FirstLogonCommands`/postinstalación. En proveedor/usuario es el
comportamiento buscado: quien recibe el equipo pone su clave.

**La clave nunca va a logs**: ni `zerodeploy-winpe.log`, ni el estado, ni
`usb-deploy-state.json`. Solo existe en memoria de WinPE, en el unattend
de Panther hasta que `SetupComplete` lo borra, y en la pantalla final si
es temporal o se generó allí.

## Ruta v5 (Windows Setup + autounattend)

`Generate-Autounattend.ps1` acepta `-LocalPasswordMode
technician|generated|temporary|technician-defined|generated-temporary`, `-MustChangePassword` (implícito en
`temporary`) y `-LocalAccountStatePath` para generar el mismo estado sin
clave. El unattend no tiene elemento de cambio obligatorio: lo sigue
aplicando `SetupComplete.cmd` tras OOBE. Las plantillas `unattend.xml` /
`autounattend.xml` llevan `CHANGE_ME` como marcador y **nunca** deben
desplegarse tal cual; WinPE aborta si el marcador no está o si queda tras
sustituir.

## Pendiente fuera de WinPE/postinstall (empaquetado)

- El Builder ya emite `localAccount` + `localAccountSignature` según este
  contrato; WinPE lo verifica, descifra `zdla1` y re-fuerza
  proveedor/usuario. Perfiles antiguos sin `localAccount` siguen
  desplegando con clave generada (tolerancia), no se bloquean.
- El empaquetado (`Sync-ZeroDeployPack.ps1`, `Build-WinPE.ps1`,
  `Create-ZeroDeployUSB.ps1`) debe copiar
  `WinPE\Set-ZeroDeployLocalAccount.ps1` al paquete (y al manifiesto
  firmado). Mientras tanto WinPE avisa y `SetupComplete.cmd` aplica el
  cambio obligatorio con su respaldo, así que no se pierde la protección.
