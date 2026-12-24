# ZeroDeploy — Guía de uso (USB Free/Pro, v5)

ZeroDeploy crea un **USB arrancable** que reinstala Windows 11 de forma
desatendida: nombre de equipo, usuario local, aplicaciones y, en Pro,
dominio, marca blanca, perfiles por cliente y drivers OEM.

> **Datto/RMM es fase 2 separada, fuera de la herramienta USB** (carpeta
> `Fase2-Datto-RMM/` del repositorio). No forma parte de esta guía, del kit
> USB ni del producto actual, y no se promete fecha.

## 1. Free vs Pro

- **Free:** un perfil guardado de taller, marca ZeroDeploy, máximo 10
  despliegues por USB/perfil, apps predefinidas/winget elegibles en WinPE,
  drivers incluidos en Windows/la imagen (sin catálogo OEM), sin dominio,
  sin scripts/instaladores personalizados y sin marca blanca.
- **Pro:** Perfiles guardables por cliente (guardar, cargar, duplicar,
  exportar e importar), dominio, scripts/instaladores personalizados,
  marca blanca, catálogo de drivers OEM por fabricante/modelo y drivers
  propios, y USB proveedor/usuario final con restricciones obligatorias de
  número de instalaciones y/o fecha de caducidad (perfil firmado).

Precios hipótesis en validación, no cerrados: Pro técnico 199 €/año,
Pro MSP 499 €/año o paquetes, sin impuestos.

## 2. Prerrequisitos en el PC del Builder

- Windows con .NET 8 Desktop Runtime y permisos de administrador.
- **Windows ADK + complemento WinPE de la misma versión.** El Builder los
  detecta y, si faltan, ofrece la **instalación guiada desde Microsoft**
  (instaladores oficiales; no se redistribuyen en el kit). Sin ADK/WinPE
  no se crea el USB y el pendrive no se toca.
- Pendrive de 16 GB o más que puedas borrar entero.

## 3. Crear el USB

1. Abre el Builder como administrador y comprueba plan (Free/Pro) y
   prerrequisitos ADK/WinPE.
2. **Perfiles:** carga tu perfil guardado o crea uno nuevo. En Pro guarda
   uno por cliente y usa duplicar/exportar/importar para copias o para
   pasar perfiles entre PCs del taller. Importar no salta el gating
   Free/Pro ni las restricciones del USB.
3. Configura marca, aplicaciones y, en Pro, dominio, scripts y drivers
   (catálogo OEM por fabricante/modelo o drivers propios).
4. **Apartado 3 (Motor Windows / WinPE), simplificado:** solo estado,
   prerrequisitos y edición/versión de Windows. sin botones redundantes de
   descargar, construir WinPE, sincronizar ni exportar Datto: lo hace el
   flujo único de crear USB cuando hace falta.
5. **Apartado 4 — Crear USB listo:** elige tipo de USB (taller; en Pro
   también proveedor o usuario final), revisa el resumen con sus
   restricciones de usos/fecha, selecciona el pendrive exacto y confirma
   el borrado. El Builder guarda el perfil firmado, descarga Windows si
   falta, construye WinPE si falta o cambió y crea el USB GPT/UEFI.

Arquitectura v5 simplificada: WinPE verifica equipo, disco destino y
perfil firmado y lanza el **Setup oficial de Windows con
`autounattend.xml`**; al primer inicio, la fase 2 instala aplicaciones y
ajustes según el perfil.

## 4. Desplegar

1. Arranca el equipo destino en modo UEFI desde el USB.
2. En WinPE revisa equipo, disco, nombre, datos a salvar y aplicaciones
   (elegibles en taller; fijas en proveedor/usuario). Nada se borra hasta
   confirmar expresamente; el uso se reserva en ese momento.
3. WinPE rechaza perfiles editados, caducados o sin usos disponibles.
4. Al terminar la fase 1 no hay reinicio automático: retira el pendrive y
   pulsa «Reiniciar ahora».
5. Si al primer inicio no hay red, la postinstalación espera conexión con
   diagnóstico y reanuda sola; nunca marca completado si faltan apps.
   Saltar apps de red solo en taller, con confirmación, y queda incompleto.

## 5. Límites honestos

- Reinstalar borra el disco destino: copia de seguridad previa siempre.
  Salvar/restaurar datos (Pro) está en validación y no la sustituye.
- BitLocker no se activa ni se gestiona: ten la clave de recuperación
  antes de tocar arranque o disco.
- Un USB offline puede clonarse sector a sector; la firma y el contador
  frenan edición y reutilización casual, no son control absoluto.
- Cobertura de drivers OEM por modelo en validación: prueba tu modelo en
  laboratorio antes de prometerlo.
- Registro en vivo y archivo de estado; informe formal exportable: roadmap.
- Detalle de pruebas: `LEEME-PRUEBA-USB.txt`.
