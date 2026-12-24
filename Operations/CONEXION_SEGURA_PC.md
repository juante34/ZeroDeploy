# Conexión segura al PC de Teo — ZeroDeploy

> Estado: **plan aprobado para preparar, nada conectado todavía**. No se ha abierto ninguna cuenta, no se ha instalado ningún agente en el PC de Teo y no se ha concedido acceso remoto. Cada paso que implique cuenta, instalación o permiso requiere el OK expreso de Teo en ese momento.
>
> Decisión de Teo (2026-12-24): todo gratuito por ahora, con previsión de pasar a planes de pago cuando el producto esté probado. Teo actúa como CEO (idea, financiación, decisiones finales); Muse lleva el proyecto. Muse no abre cuentas, no gasta dinero, no firma contratos ni contacta clientes sin aprobación.

## 1. Resumen ejecutivo

El problema que resolvemos: Muse trabaja en su propia computadora (Linux) y no puede ejecutar ni probar cosas en el Windows de Teo. Eso ya causó errores básicos que solo se vieron al probar en hardware real (Builder que no abría, detección ADK/WinPE). Necesitamos pruebas Windows reales sin abrir el PC principal de Teo a un agente con permisos totales.

La solución tiene dos vías, en este orden:

1. **Vía principal — GitHub privado + CI Windows.** El código vive en un repositorio privado; cada cambio se compila y se prueba en máquinas Windows de GitHub Actions; Teo descarga el instalador/kit resultante. Es la vía profesional, auditable (ENS/ISO 27001) y gratuita para empezar. Muse nunca toca el PC de Teo por esta vía.
2. **Vía laboratorio — OpenCode local solo en equipo/VM de pruebas.** Para lo que CI no puede probar (ADK real, creación de USB, arranque WinPE, drivers, BIOS/UEFI, HP problemático), un agente de código local trabaja en una carpeta de proyecto concreta, con usuario limitado, sin administrador, y todos sus cambios pasan por Git para revisión. Nunca en el PC principal con permisos totales.

Opcionales, solo si aportan algo y con OK expreso:

3. **Hermes/OpenClaw** como puerta de entrada desde chat que delega en OpenCode. Más superficie de riesgo; no es necesario para empezar.
4. **SSH/Tailscale** solo hacia una VM o equipo de laboratorio desechable, nunca hacia el PC principal.

Regla de oro: **ningún agente tiene administrador en el PC principal, ningún agente toca discos fuera de la carpeta del proyecto, y todo cambio llega a `main` solo por pull request revisada.**

## 2. Vía principal: GitHub privado + CI Windows

### 2.1 Qué gana Teo

- Compilación Windows real (Builder WPF, UI postinstalación, motor) en cada cambio, sin depender de su PC.
- Tests automáticos, escaneo de secretos y SBOM en cada pull request.
- Instalador y kit generados como artefactos descargables, con hashes.
- Historial completo y revisable: quién cambió qué, cuándo y por qué (evidencia ENS/ISO).
- Si mañana hace falta GitLab autoalojado por ENS/cliente, el repo se migra con historial, ramas y tags (ver `docs/MIGRACION_GITHUB_GITLAB.md`).

### 2.2 Coste

- **GitHub Free:** repositorios privados ilimitados, colaboradores ilimitados, ~2.000 minutos de CI/mes en repos privados. Suficiente para empezar.
- Limitación conocida: en Free, las ramas protegidas con revisores obligatorios no aplican a repos privados. Mitigación mientras tanto: disciplina de proceso (nadie empuja directo a `main`; todo por rama + PR) y checks de CI obligatorios por convención documentada.
- **GitHub Team (~4 USD/usuario/mes)** cuando haya ingresos o entidad: ramas protegidas reales, CODEOWNERS y revisores obligatorios en privado. Es el primer gasto recomendado, antes que dominio o firma.

### 2.3 Estructura Git

- Ramas: `main` (estable, solo releases), `develop` (integración), `feature/*`, `release/*`, `hotfix/*`.
- Versionado semántico y tags `vX.Y.Z` (actual: `v0.5.2-alpha.1`).
- Todo cambio entra por pull request a `develop` (o `hotfix/*` a `main` + `develop`), con CI en verde.
- Commits atómicos con mensajes claros; changelog actualizado en cada release.
- `.gitignore` estricto: fuera secretos, claves, PDB, kits ZIP, imágenes Windows, perfiles, contadores, datos de cliente/empresa e instaladores personalizados.
- Escaneo de secretos en CI y antes de cada commit; un secreto que entra en Git se considera comprometido y se rota, no se “borra” sin más.

### 2.4 CI Windows (GitHub Actions)

Workflows ya preparados en el repo (`.github/workflows/`) y equivalente `.gitlab-ci.yml`:

- Build Windows: Builder, UI postinstalación y motor en Release, 0 errores/0 avisos como puerta.
- Tests estáticos y de regresión (arranque Builder, USB, licencias, auditoría).
- Tests CloudApi.
- Escaneo de secretos y generación de SBOM (CycloneDX).
- Al crear tag `vX.Y.Z`: release draft con instalador Inno Setup, ZIP portable, hashes SHA256 y notas.
- Firma de código preparada en CI, desactivada hasta que Teo apruebe certificado (gasto).

### 2.5 Permisos y cuentas

- La cuenta GitHub es **de Teo**, creada por él con su correo, contraseña y doble factor. Muse nunca crea cuentas a su nombre ni recibe contraseñas.
- Empieza como cuenta personal gratuita con repo privado `zerodeploy`. Organización y Team cuando haya entidad/ingresos.
- Acceso de Muse/colaboradores: mínimo necesario, por invitación de Teo, revocable en cualquier momento.
- Tokens: fine-grained, solo este repo, caducidad corta, guardados en el gestor de secretos de CI; nunca en el código ni en chat.

## 3. Vía laboratorio: OpenCode local

### 3.1 Para qué sí y para qué no

Sí: probar ADK/WinPE real, crear USB de prueba, depurar arranque en el HP, drivers OEM, BIOS/UEFI, BitLocker en equipo de laboratorio.

No: trabajar en el PC principal de Teo, tocar discos del sistema, formatear nada fuera de un pendrive/equipo de laboratorio identificado, ni operar con administrador de forma permanente.

### 3.2 Reglas de aislamiento

- **Equipo:** VM Windows con snapshot o PC de laboratorio desechable. Si solo hay un PC, carpeta de proyecto aislada y usuario limitado; aun así, las pruebas destructivas (crear USB, desplegar) solo sobre pendrive/equipo de laboratorio.
- **Usuario Windows limitado** (sin administrador) para el agente. Elevación UAC solo manual, por Teo, para pasos concretos (instalar ADK, crear USB) y nunca automática ni permanente.
- **Carpeta única de proyecto**, por ejemplo `C:\Lab\ZeroDeploy`, clon del repo. Fuera de esa carpeta el agente no lee ni escribe, salvo logs que Teo le pase.
- **Git worktrees por tarea:** cada tarea del agente en su rama `feature/*` o worktree separado; nada de trabajar directo sobre `main`/`develop`.
- **Sin secretos en el laboratorio:** sin claves de firma, sin credenciales de dominio reales, sin datos de empresa/cliente. Perfiles de prueba con datos ficticios.
- **Red:** laboratorio sin acceso a la red de empresa ni a dominios reales salvo prueba controlada aprobada.

### 3.3 Aprobaciones

- El agente propone; Teo (o Muse revisando el PR) aprueba. Ningún cambio del laboratorio llega a `main` sin pull request y CI en verde.
- Comandos destructivos (formatear pendrive, limpiar disco, tocar BCD/UEFI) requieren confirmación expresa en el momento, con el disco/pendrive identificado por serie y tamaño.
- Instalaciones en el laboratorio (ADK, drivers, herramientas) solo desde fuentes oficiales (Microsoft/fabricante) y con OK de Teo.

### 3.4 Logs y rollback

- Todo lo que haga el agente queda en Git (diff revisable) y en logs de sesión guardados en la carpeta del proyecto.
- Rollback = revertir commit/PR y restaurar snapshot de la VM. Antes de cada prueba destructiva, snapshot o imagen del estado bueno.
- Si una prueba deja el laboratorio mal, se restaura snapshot; no se “arregla” el PC principal porque nunca se tocó.

## 4. Opcional: Hermes / OpenClaw

- Qué son: agentes/pasarelas que viven en el PC o en la nube y pueden delegar trabajo de código en OpenCode desde un chat.
- Ventaja: pedir una prueba desde el móvil y que se ejecute en el laboratorio.
- Riesgo: más superficie (mensajería, memoria, skills, terminal). No son sandbox por defecto.
- Condiciones si se activa algún día: solo sobre el laboratorio, usuario limitado, carpeta única, sin administrador, sin acceso a WhatsApp/correo personales, y con las mismas aprobaciones que OpenCode. Requiere OK expreso de Teo tras revisar coste y permisos.
- Recomendación: **no ahora**. GitHub+CI y OpenCode en laboratorio cubren la necesidad con menos riesgo.

## 5. Opcional: SSH / Tailscale

- Solo hacia VM/equipo de laboratorio desechable, nunca al PC principal.
- Usuario limitado, clave SSH (sin contraseña), acceso solo desde la red privada de Teo (Tailscale) y solo a la carpeta del proyecto.
- Sesiones registradas; acceso revocable quitando la clave o el nodo.
- Requiere OK expreso y revisión de qué puede ejecutar la cuenta remota antes de conectar nada.

## 6. Prohibiciones permanentes

- Ningún agente con administrador permanente en el PC principal de Teo.
- Ningún acceso a carpetas personales, correo, WhatsApp, gestor de contraseñas o datos de empresa.
- Ningún formateo ni cambio de arranque fuera de pendrive/equipo de laboratorio identificado y confirmado.
- Ningún secreto (contraseñas, claves, tokens) por chat, en el repo o en logs.
- Ninguna cuenta, gasto, dominio, certificado o contacto con clientes sin OK expreso de Teo.
- Ningún despliegue de licencias Pro comercial hasta que el servicio esté activo con cuenta de Teo y clave de firma custodiada en servidor.

## 7. ENS / ISO 27001

Esta conexión está diseñada para ser auditable, no para afirmar certificación:

- **Control de acceso:** cuentas personales con 2FA, mínimo privilegio, tokens con caducidad, revocación inmediata.
- **Desarrollo seguro:** revisión por PR, CI con tests/escaneo de secretos/SBOM, ramas protegidas (Team cuando se pague), historial completo.
- **Gestión de cambios:** SemVer, tags, changelog, releases con hashes, rollback por revert/snapshot.
- **Seguridad operativa:** laboratorio aislado, usuario limitado, aprobaciones para acciones destructivas, logs de sesión.
- **Proveedores:** GitHub/Cloudflare/Microsoft como proveedores documentados; migración a GitLab autoalojado posible si un cliente ENS lo exige.
- Pendiente para cumplir de verdad: entidad y alcance definidos, matriz de controles y gap analysis (`Operations/Compliance/`), auditoría interna y auditor externo si el mercado lo paga. No se afirma cumplimiento ENS/ISO hasta entonces.

## 8. Costes (gratuito por ahora)

| Pieza | Ahora | Cuando se pruebe/venda |
|---|---|---|
| GitHub privado | Free (0 €) | Team ~4 USD/usuario/mes |
| CI Windows | Incluido en Free (~2.000 min/mes) | Más minutos si hace falta |
| Cloudflare licencias | Free piloto | Workers Paid ~5 USD/mes |
| Dominio | Subdominio gratuito | ~10-15 €/año |
| Firma de código | Sin firmar (aviso SmartScreen) | Desde ~10 USD/mes si cumple requisitos |
| OpenCode laboratorio | Gratuito (modelo según proveedor) | Según uso |
| Hermes/OpenClaw, SSH/Tailscale | No activado | Revisar coste antes de activar |

Ningún gasto sin OK expreso de Teo.

## 9. Pasos exactos para Teo

### Fase A — GitHub privado (vía principal)

1. Crear cuenta en github.com/signup con correo estable (no el del trabajo), contraseña fuerte en su gestor y doble factor activado. No pasar la contraseña a Muse.
2. Decir a Muse solo el nombre de usuario elegido.
3. Crear repositorio **privado** `zerodeploy` (sin README, sin .gitignore, sin licencia: el repo local ya los trae).
4. Conectar el repo local como remoto y subir `main`, `develop` y tags. Muse guía el paso; Teo aprueba la conexión.
5. Comprobar que CI Windows corre en verde en el primer push/PR.
6. Descargar el artefacto de release (instalador/kit) desde GitHub y probar el Builder con doble clic, sin CMD ni instalar .NET.

### Fase B — Laboratorio OpenCode (cuando haga falta hardware real)

1. Preparar VM Windows con snapshot o PC de laboratorio; crear usuario limitado sin administrador.
2. Instalar OpenCode solo en ese laboratorio, desde fuente oficial, con OK de Teo.
3. Clonar el repo en `C:\Lab\ZeroDeploy`; trabajar siempre en rama/worktree por tarea.
4. Probar ADK/USB/drivers solo sobre pendrive/equipo de laboratorio identificado por serie.
5. Subir cambios por pull request; Muse revisa y CI valida antes de integrar.

### Fase C — Opcionales (solo con OK expreso)

- Hermes/OpenClaw sobre el laboratorio si pedir pruebas desde el móvil aporta valor real.
- SSH/Tailscale solo a la VM de laboratorio, con clave y usuario limitado.
- GitHub Team, dominio, firma de código y Cloudflare de pago cuando el producto esté probado y vaya a venderse.

## 10. Qué necesita aprobación de Teo y cuándo

- Crear su cuenta GitHub: la crea él; Muse solo guía.
- Conectar el repo local al remoto privado: OK en el momento.
- Instalar OpenCode en laboratorio: OK en el momento, tras revisar fuente y permisos.
- Activar Hermes/OpenClaw o SSH/Tailscale: OK expreso separado, con revisión de riesgo.
- Cualquier gasto (Team, dominio, firma, Cloudflare de pago): OK expreso con importe delante.
- Cualquier prueba destructiva: confirmación con disco/pendrive identificado.

Hasta esos OK, este documento es solo el plan: **nada conectado, nada instalado, ninguna cuenta abierta.**
