# Backup v5 — perfiles, destinos, cifrado y restauración

## Flujo

1. En WinPE, antes de la GUI, el motor detecta el Windows anterior en el
   disco destino: carpetas `Users` + `ProfileList` del registro offline
   (`SOFTWARE`: SID y ruta; local/dominio probable), impresoras del `SYSTEM`
   offline y volúmenes BitLocker (bloqueados/protegidos). Si el hive no se
   puede cargar, se sigue solo con carpetas y se avisa.
2. La HTA (taller completa; proveedor/usuario simplificada si la política lo
   activa) deja elegir usuarios, categorías, destino y cifrado, con
   estimación de tamaño y espacio libre del destino en vivo.
3. El backup se hace y se **verifica antes de reservar el uso del USB y
   antes de limpiar el disco**. Si falla, queda parcial o no cabe, el disco
   no se borra sin una confirmación explícita adicional (pantalla HTA con
   casilla o consola escribiendo `BORRAR SIN RESPALDO`); también se puede
   volver a las opciones o cancelar sin consumir uso.
4. Tras aplicar Windows, la copia se deja en `C:\UsersBackup_Restored\<equipo>-<fecha>`
   (aunque el destino fuera externo/red, que conserva la suya).
5. `Restore-ZeroDeployBackup.ps1` restaura al perfil nuevo en el primer
   inicio de sesión (`Run-FirstLogon.cmd`, antes de la UI; `SetupComplete`
   lo intenta antes si el perfil ya existe y no hay cifrado). La copia en
   `UsersBackup_Restored` **no se borra**: queda como respaldo. Informe en
   `Documentos\ZeroDeploy-Restauracion.txt`.

## Qué se guarda

Por perfil: Escritorio, Documentos, Descargas, Imágenes, Vídeos, Favoritos,
marcadores Chrome/Edge (todos los perfiles `Default`/`Profile N`) y Firefox
(`places.sqlite` + último `bookmarkbackups`), firmas de Outlook
(`AppData\Roaming\Microsoft\Signatures`) y carpetas extra manuales.

Pro además: impresoras (nombre/driver/puerto del registro offline, sin
credenciales ni binarios de driver) y ajustes seguros (archivo de fondo y
tema claro/oscuro desde `NTUSER.DAT` offline).

Exclusiones: temporales/cachés conocidos, junctions/symlinks (no se siguen),
**placeholders OneDrive/nube** (reparse + recall/offline: el contenido solo
está en la nube; se cuentan y se avisan, nunca se copian vacíos) y archivos
**EFS** (sin el certificado no se pueden descifrar; se cuentan y se avisan).
No se incluyen contraseñas, certificados, claves Wi-Fi ni sesiones de
navegador. BitLocker bloqueado impide salvar ese volumen.

## Destinos y planes

- **Free básico**: carpetas/marcadores/firmas al USB (partición de datos) o
  a disco externo detectado.
- **Pro**: además carpeta de red UNC (credenciales pedidas en el momento,
  `net use /persistent:no`, nunca guardadas ni registradas; la contraseña
  viaja como argumento de `net.exe` solo en esa sesión WinPE monousuario),
  cifrado, impresoras y ajustes. Las funciones `backup-*` en un perfil Free
  firmado bloquean el despliegue, igual que el resto de funciones Pro.

Política opcional del Builder (objeto `backup` en el perfil o en
`apps.json`): `enabled`, `allowExternalDisk`, `allowNetwork`,
`allowEncryption`, `allowPrinters`, `allowSettings`, `showSimplified`,
`restoreMode` (`profile`|`folder-only`), `defaultCategories`. Como esos
campos **no forman parte de la firma v2**, se tratan como preferencias y se
limitan por el plan firmado: en Free nunca activan funciones Pro. Sin
campos, defaults seguros (todo lo del plan permitido, simplificado en
proveedor/usuario, restauración al perfil).

## Manifiesto y verificación

Cada ejecución crea `<destino>\<equipo>-<fecha>\` con `data\...`,
`manifest.json` (versión 5: perfiles, categorías, archivo a archivo con
tamaño y **SHA256**, saltados con motivo, avisos, errores, `verified`),
`manifest.sha256` y `backup.log`. Tras copiar se re-hashea todo el destino;
si algo no coincide, el backup se considera incompleto y salta la puerta de
confirmación.

## Cifrado (Pro)

Contenedor propio con solo .NET Framework (presente en WinPE NetFX y en
Windows; no depende de 7za). Si AES/PBKDF2 no está disponible, el backup
cifrado **falla antes de copiar**: nunca hay falso cifrado.

- Claves: PBKDF2-HMAC-SHA256, 210 000 iteraciones, salt aleatorio de 16 B
  (en `backup-header.json`); 64 B derivados separados en clave de cifrado y
  clave MAC.
- Por archivo `.zde`: `"ZDE1" | IV 16 B | HMAC-SHA256 32 B | AES-256-CBC/PKCS7`.
  HMAC sobre IV+ciphertext (encrypt-then-MAC): contraseña incorrecta o
  manipulación se detectan antes de descifrar.
- Los nombres reales van solo dentro del manifiesto cifrado
  (`manifest.zde`); en disco los archivos son `data\<sha256-de-la-ruta>.zde`.
  La cabecera en claro solo lleva equipo, fecha, conteos y parámetros KDF.
- La contraseña se pide en la HTA (doble entrada, mínimo 8), vive en
  memoria y en el JSON de resultado en `X:\` (RAM), que el motor borra tras
  leerlo. No va a logs, manifiesto ni destino. Al restaurar se pide en
  consola; si se pospone, se reintenta en el siguiente inicio de sesión
  (HKCU\Run) y la copia cifrada sigue en `UsersBackup_Restored`.
- Limitación: AES-CBC+HMAC propio es correcto si se implementa bien, pero no
  es un formato estándar intercambiable (no se abre con 7-Zip); solo lo
  restaura ZeroDeploy. Validar en hardware real antes de venderlo como Pro.

## Restauración

- Perfil principal salvado → usuario nuevo creado (`usuario`); otros
  perfiles → perfil con el mismo nombre si ya existe; si no, quedan en
  `UsersBackup_Restored` y se anota en el informe.
- Carpetas conocidas respetando redirecciones del usuario actual; ACL/
  propietario con `icacls` si se restaura como SYSTEM/admin a otro perfil.
- No sobrescribe archivos distintos: conserva ambos con sufijo
  ` (restaurado ZeroDeploy)`. Marcadores/firmas existentes se apartan a
  `*.zd-bak-<fecha>` antes de sustituirlos.
- Impresoras: se reinstalan solo si el driver ya existe en el Windows nuevo
  y el puerto es creable (TCP/IP); USB/WSD o driver ausente quedan en el
  informe. Fondo/tema solo en la sesión del propio usuario.
- `restoreMode: folder-only` deja todo en `UsersBackup_Restored` sin tocar
  el perfil.

## Limitaciones conocidas

- Medir tamaños de perfiles enormes en WinPE puede tardar (se enumera el
  árbol); es el precio de estimar antes de copiar.
- La detección local/dominio es heurística (carpeta `usuario.DOMINIO`,
  dominio por defecto): sin SAM/LSA offline no se puede afirmar la cuenta.
- Copia archivo a archivo en PowerShell (hash en la misma pasada): más lenta
  que robocopy con millones de archivos pequeños, pero con progreso,
  exclusiones por atributo y verificación reales.
- Sin validar aún en hardware real: registro offline con BitLocker,
  placeholders OneDrive reales, red UNC en WinPE y restauración de
  impresoras. No ejecutar nada destructivo para probarlo: usar un equipo de
  laboratorio y el flujo normal con confirmaciones.
