# Seguridad

## Reporte
No abras issues públicos con vulnerabilidades ni datos de clientes. Canal privado pendiente de definir por Teo (correo de seguridad o GitHub Security Advisories en repo privado). Incluye versión, impacto, reproducción mínima y logs redactados.

## Reglas
- Secretos solo en gestor/CI/servidor; nunca en Git, USB, logs o tickets.
- Clave privada de licencias fuera del cliente; cliente solo verifica con clave pública fijada.
- Firma de código y rotación de claves documentadas en `Operations/Compliance/`.
- Dependencias revisadas por CI; SBOM por release; vulnerabilidades críticas bloquean release.
- Logs mínimos, sin contraseñas, tokens, claves BitLocker ni datos personales innecesarios.
- Cambios destructivos fail-closed: ante ambigüedad de disco, perfil, licencia o backup, no borrar.
