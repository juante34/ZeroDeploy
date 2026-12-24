# Motor compilado de ZeroDeploy

Esqueleto en C# que sustituirá a los scripts PowerShell con lógica clave.
Hoy **no ejecuta ninguna fase destructiva**: en `--execute` se niega a
correr fases marcadas como destructivas hasta que estén migradas y probadas
en VM. El modo por defecto es `--dry-run`.

## Proyectos

| Proyecto | Sustituye a | Dónde corre |
| --- | --- | --- |
| `ZeroDeploy.Engine.Core` | — | Librería compartida: perfil, verificación hash/firma, log JSON, CLI y fases |
| `ZeroDeploy.Staging` | `DeployEngine/Stage-ZeroDeploy.ps1` | Windows vivo, lanzado por RMM/Builder |
| `ZeroDeploy.WinPE` | `DeployEngine/WinPE/Apply-ZeroDeployImage.ps1` | Dentro de `boot.wim`, lanzado por `startnet.cmd` |

PowerShell quedará solo como lanzador mínimo (bootstrap del RMM) y para
instaladores/scripts que aporte el cliente en su perfil.

## Contratos ya definidos

- **CLI**: `--dry-run` (defecto), `--execute`, `--profile <json>`,
  `--log <ruta>` y opciones extra por motor.
- **Perfil** (`DeployProfile`): id, cliente, nombre de equipo, perfil de
  apps, copia de datos, caducidad, usos máximos y SHA-256 del pack.
  Sin secretos permanentes.
- **Verificación** (`IProfileVerifier`): SHA-256 y firma ECDSA P-256 con
  clave pública embebida en el motor; la privada vive en el Builder/API.
- **Log**: JSON-lines con `ts`, `component`, `level`, `phase`, `message`,
  pensado para que el RMM lo recoja en un UDF o adjunto.
- **Códigos de salida**: 0 OK, 2 argumentos, 3 perfil no válido,
  4 prechequeo, 10 fase destructiva aún no migrada.

## Publicación prevista (en Windows)

```powershell
dotnet publish Engine\ZeroDeploy.Staging -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true
dotnet publish Engine\ZeroDeploy.WinPE   -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true
```

Después: firma de código Authenticode, inyección de `ZeroDeploy.WinPE.exe`
en `boot.wim` y bootstrap mínimo en el componente del RMM.

## Orden de migración

1. Fases de solo lectura: prechequeo, localizar staging, detectar modo.
2. Copia de pack con verificación de hash y exportación de drivers.
3. BCD/bootsequence y reinicio (VM con snapshot).
4. Preparación de disco y aplicación de imagen (VM, después hardware).
5. Retirar los `.ps1` equivalentes del paquete comercial.
