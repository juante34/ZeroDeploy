# ZeroDeploy

Herramienta profesional de despliegue de Windows por USB para talleres, técnicos, MSP pequeños y departamentos IT. Modelo **USB primero**: versión Free limitada y Pro con dominio, perfiles, marca blanca, scripts/instaladores personalizados, catálogo OEM de drivers, backup/restauración y USB restringidos para proveedor/usuario final.

> Estado: piloto técnico en validación. No es todavía una oferta comercial cerrada ni está certificado ENS/ISO 27001. Ver `Operations/Compliance/`.

## Componentes

| Área | Ruta | Descripción |
|---|---|---|
| Cliente Builder | `Builder/` | Aplicación WPF de Windows para crear perfiles y USB |
| UI postinstalación | raíz + `ZeroDeployPack/PostInstall/` | Instalación de aplicaciones, espera de red y reanudación |
| Motor WinPE | `DeployEngine/` | GUI WinPE, particionado seguro, backup, drivers y límites |
| Drivers | `DeployEngine/Drivers/` | Catálogo OEM propio Dell/HP/Lenovo/Surface y caché USB |
| API licencias | `CloudApi/` | Workers/D1/R2: activación, entitlement firmado y consumo online |
| Web | `Website/` | Landing comercial estática, aún sin publicar |
| Instalador | `Installer/` | Inno Setup para cliente Windows |
| Datto/RMM | `Fase2-Datto-RMM/` | Separado del producto USB; fase 2 |
| Operaciones | `Operations/` | Soporte, auditorías, validación y cumplimiento |

## Desarrollo

Requisitos: Windows 11, .NET 8 SDK, Windows ADK + complemento WinPE para crear USB reales, Inno Setup 6 para instalador.

```powershell
dotnet build Builder/ZeroDeploy.Builder.csproj -c Release -p:EnableWindowsTargeting=true
dotnet build ZeroDeploy.UI.csproj -c Release -p:EnableWindowsTargeting=true
python Tests/Test-UsbKitStatic.py
python Tests/Test-AuditV51Static.py
cd CloudApi; npm test
```

Release reproducible:

```powershell
./scripts/build-release.ps1 -Version 0.5.2-alpha.1
```

Genera artefactos en `artifacts/<version>/`, instalador, ZIP portable, SHA256 y SBOM. La firma de código se activa solo con certificado aprobado por Teo; nunca se guardan claves en Git.

## Git y versiones

Versionado semántico. `main` protegida y siempre publicable; `develop` integración; `feature/*`, `release/*`, `hotfix/*`. Todo cambio entra por pull/merge request con CI verde y revisión. Tags `vX.Y.Z` disparan release. Detalle en `docs/REPO_Y_RELEASES.md` y `CONTRIBUTING.md`.

## Seguridad y cumplimiento

ENS (RD 311/2022) e ISO/IEC 27001:2022 son requisitos de diseño y operación, no una afirmación de certificación. Matriz, gap analysis y evidencias en `Operations/Compliance/`. Vulnerabilidades: ver `SECURITY.md`.

## Decisiones pendientes de Teo

Cuenta/organización GitHub o GitLab privada, entidad comercial, dominio, Cloudflare, pagos, certificado de firma y alcance ENS/ISO según clientes objetivo.
