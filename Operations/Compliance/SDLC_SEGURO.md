# SDLC seguro

Requisitos/amenazas -> diseño fail-closed -> rama feature -> revisión -> CI build/tests/secretos/dependencias/SBOM -> prueba VM/hardware -> release candidate -> aprobación Teo -> tag/instalador firmado -> publicación -> monitorización/hotfix.

Puertas: crítico seguridad, secreto, disco ambiguo, licencia saltable, backup no verificado o test destructivo sin control bloquean release. Cambios particionado/licencias/backup/criptografía requieren revisión reforzada y regresión específica.
