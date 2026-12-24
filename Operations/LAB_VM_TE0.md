# Laboratorio ZeroDeploy en VM Windows del PC de Teo

Objetivo: que Muse pruebe en Windows real (compilar, ADK/WinPE, descarga ESD,
WinPE, USB) sin tocar el PC principal de Teo. La VM vive en su equipo; no hace
falta alojarla fuera. Muse lleva la iniciativa por GitHub Actions (runner
self-hosted) y, si hace falta, OpenCode dentro de la VM.

## Reparto de trabajo

- **Teo (CEO):** crea la VM una vez, registra el runner, hace snapshot y aprueba
  cualquier prueba destructiva con la serie del pendrive. Nada más.
- **Muse:** prepara código, workflows y scripts; lanza pruebas seguras; lee
  logs/artefactos; corrige en rama y deja el kit listo para descargar.

## Pasos mínimos de Teo (una sola vez)

1. **VM Windows 11** en su PC (Hyper-V, VMware o VirtualBox): 4 vCPU,
   8–16 GB RAM, 100 GB de disco, red NAT o puente. USB passthrough activado
   para poder pasar el pendrive de laboratorio a la VM.
2. **Usuario limitado:** crear usuario local `lab` sin administrador para el
   día a día. Cuenta administradora separada solo para instalar y UAC.
3. **Base:** en la VM, PowerShell como administrador:
   `Lab\Install-LabBase.ps1` (Git, .NET 8 SDK, PowerShell 7, Python, Node).
4. **ADK + WinPE:** instalar desde Microsoft el Windows ADK y el complemento
   Windows PE. Si ya están, no desinstalar nada: la detección acepta rutas
   personalizadas (lección v5.2.4).
5. **Clonar el repo** privado en `C:\Lab\ZeroDeploy`. Login solo dentro de la
   VM; nunca pasar contraseña ni token por chat.
6. **Runner self-hosted:** GitHub → repo `juante34/ZeroDeploy` → Settings →
   Actions → Runners → New self-hosted runner → Windows x64. Ejecutar en la VM
   los comandos que da GitHub (token temporal) y poner la etiqueta
   **`zerodeploy-lab`**. Instalarlo como servicio solo si la VM es desechable;
   si no, arrancarlo a mano cuando se vaya a probar.
7. **Snapshot** de la VM con todo instalado y runner registrado. Volver a él
   tras cualquier prueba rara.
8. **Pendrive de laboratorio:** uno borrable (32 GB recomendado) pasado a la
   VM por USB passthrough. Anotar su serie: la muestra
   `Lab\Test-LabPrerequisites.ps1`. Sin serie y confirmación, no se borra nada.

## Qué hace Muse con el laboratorio

Workflow manual `.github/workflows/lab-vm.yml` (solo `workflow_dispatch`,
nunca en push/PR, permisos `contents: read`):

- **Modo `safe` (por defecto, no destructivo):** inventario, compilación
  Builder/UI/motor, tests estáticos, detección ADK/WinPE de solo lectura,
  sonda ESD HEAD/Range sin descargar la imagen y WinPE dry-run. Logs como
  artefacto `lab-safe-logs-<run>`.
- **Modo `usb-destructive`:** solo manual, exige serie exacta del pendrive y
  confirmación `BORRAR-USB-LAB`, entorno `zerodeploy-lab-usb` (aprobación en
  GitHub si se configura) y revalidación de serie justo antes de crear el USB.
  Si el motor no acepta fijar objetivo por serie, aborta sin tocar nada.

OpenCode (opcional, dentro de la VM): copiar `Lab/opencode.lab.json` como
configuración del proyecto en `C:\Lab\ZeroDeploy`. Permisos con pregunta por
defecto, edición y comandos solo con aprobación, trabajo en ramas `feature/*`
y pull request con CI en verde. Sirve para depurar en el entorno real parecido
a Antigravity, pero con límites: carpeta única, usuario sin administrador y
nada destructivo sin OK expreso de Teo.

## Reglas de seguridad

- Nunca runner ni OpenCode en el PC principal; solo VM/PC de laboratorio.
- Nada destructivo sin serie + confirmación + OK de Teo en ese momento.
- Sin secretos en repo, logs ni chat. Sin datos personales ni de empresa.
- Snapshot antes de pruebas USB; logs siempre como artefacto para soporte.
- Coste: 0 € (GitHub Free + runner propio). El runner consume recursos de la
  VM de Teo solo cuando se lanza un workflow manual.

## Primera prueba cuando el runner esté listo

Teo dice «runner listo» → Muse lanza el workflow en modo `safe` y revisa:
compilación Windows, ADK/WinPE detectado, sonda ESD HEAD/Range y dry-run
WinPE. Con eso verde, la siguiente prueba ya puede ser crear el USB de
laboratorio con serie y confirmación.
