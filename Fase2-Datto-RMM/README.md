# Fase 2 — Datto / RMM (separado de la herramienta USB)

Decisión v5 aprobada por Teo (2026-12-24): **el producto es primero el USB
Free/Pro**. Datto/RMM es una fase 2 separada: **no forma parte de la herramienta USB, no va en el kit USB y no se promete ni se vende como
función actual**.

## Qué hay aquí

- `DattoComponent/` — componente PowerShell histórico para Datto RMM
  (`ZeroDeploy-Datto.ps1` y su README). Prototipo conservado, no producto.
- `RmmBootstrap/` — bootstrap genérico para Datto/PCSM y otros RMM
  (DryRun por defecto, verificación de firma/hash). Prototipo conservado.

## Reglas de la separación

- Nada de esta carpeta se empaqueta en el kit USB ni se copia al pendrive.
  La comprobación «sin Datto en el kit USB» se hace en el empaquetado.
- La herramienta USB (Builder + DeployEngine) no debe depender de estas
  rutas para crear o desplegar un USB.
- `DeployEngine/Stage-ZeroDeploy.ps1` **no** se mueve aquí: puede ser usado
  por el flujo USB. `DeployEngine/Export-DattoZip.ps1` tampoco se mueve en
  esta tarea (lo referencia el Builder); su retirada/migración a fase 2 es
  trabajo del agente de código, no de documentación.
- La nube de licencias/créditos (`CloudApi/`) sigue siendo prototipo local
  sin publicar; si la fase 2 arranca, reutilizará motor y perfiles del USB.

## Cuándo se retoma

Solo si el USB Free/Pro valida demanda (pilotos, precios, fiabilidad en
laboratorio y taller). Entonces: bootstrap mínimo estable instalado una
vez, motor compilado y perfil firmado descargados con token de un solo uso,
sin resubir ZIPs a Datto en cada cambio. Sin fecha prometida.
