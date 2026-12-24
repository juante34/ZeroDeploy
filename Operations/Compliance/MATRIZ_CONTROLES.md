# Matriz de controles ENS / ISO 27001

Estado: Implementado / Parcial / Pendiente / Externo. Responsable inicial: Muse técnico, Teo CEO/aprobaciones, auditor externo cuando aplique.

| Dominio | ENS RD 311/2022 | ISO 27001:2022 | Control ZeroDeploy | Estado | Evidencia |
|---|---|---|---|---|---|
| Gobierno y alcance | Marco organizativo, política, roles | 4-6, A.5.1-A.5.4 | Alcance producto/API/web/soporte, roles CEO/técnico, decisiones aprobadas | Parcial | PLAN_COMERCIAL, esta carpeta |
| Riesgos y activos | Análisis riesgos, categorización | 6.1, 8.2-8.3, A.5.9-A.5.12 | Inventario activos, amenazas disco/licencia/backup/proveedor, tratamiento | Parcial | GAP_ANALYSIS |
| Acceso e identidad | Control acceso, segregación | A.5.15-A.5.18, A.8.2-A.8.5 | Repo privado, ramas protegidas, MFA proveedor, mínimo privilegio, licencias por tenant | Parcial/externo | docs/REPO_Y_RELEASES |
| Criptografía | Protección información, firma | A.8.24 | Perfil/manifiesto firmado, entitlement servidor, backup AES+HMAC, TLS, hashes | Implementado/parcial | Auditoría v5.1, CloudApi |
| Desarrollo seguro | Adquisición/desarrollo, cambios | A.8.25-A.8.31 | SDLC, PR, CI, escaneo secretos/dependencias, SBOM, tests, release firmada preparada | Parcial | CI, scripts, SECURITY |
| Vulnerabilidades | Gestión vulnerabilidades | A.8.8 | Dependabot, escaneo, triaje SLA, hotfix | Parcial | dependabot.yml |
| Logs y auditoría | Registro actividad, trazabilidad | A.8.15-A.8.17 | Logs despliegue/API sin secretos, retención y revisión | Parcial | SOPORTE, CloudApi |
| Backup y continuidad | Continuidad, copias | A.5.29-A.5.30, A.8.13-A.8.14 | Backup perfil verificado, repo remoto, release rollback, API D1/R2 backup pendiente | Parcial | README-BACKUP |
| Incidentes | Respuesta incidentes | A.5.24-A.5.28 | Runbook severidades, contención, comunicación, lecciones | Parcial | INCIDENTES_CONTINUIDAD |
| Proveedores | Servicios externos | A.5.19-A.5.23 | Cloudflare/Stripe/Git/firma evaluados, DPA, salida y costes | Pendiente externo | PROVEEDORES_Y_CUENTAS |
| Privacidad | Protección datos | A.5.34 | Minimizar logs/series, retención, RGPD, encargados | Parcial | RIESGOS_LEGALES_IP |
| Hardening | Protección sistemas/red | A.8.9, A.8.20-A.8.23 | Builder sin LAB en release, WinPE fail-closed, API rate limit, allowlists OEM/Microsoft | Implementado/parcial | Auditoría v5.1 |
| Personas/físico | Personal, instalaciones | A.6, A.7 | Formación, confidencialidad, USB custodiados, pantalla/bloqueo | Pendiente entidad | Gap analysis |
| Auditoría/mejora | Auditoría, mejora | 9-10, A.5.35-A.5.36 | Revisión periódica, métricas, acciones correctivas | Pendiente | Ruta auditoría |

## Categoría ENS orientativa
- Básica: piloto interno/MSP sin datos sensibles ni servicio esencial.
- Media: clientes sector público, datos personales relevantes o operación MSP continuada.
- Alta: sistemas críticos/esenciales o impacto grave; exige diseño y auditoría específicos.
La categoría la determina el sistema del cliente/responsable, no ZeroDeploy por marketing.
