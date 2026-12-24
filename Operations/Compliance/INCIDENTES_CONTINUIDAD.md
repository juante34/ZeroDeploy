# Incidentes y continuidad

Severidad: S1 datos/disco/licencia comprometidos o clientes parados; S2 despliegues fallan; S3 defecto parcial; S4 consulta.

Flujo: detectar, contener (revocar licencia/clave, retirar release, bloquear USB), preservar evidencia redactada, erradicar, recuperar desde tag/backup conocido, comunicar a afectados según obligación legal, lecciones y acción correctiva.

Continuidad: repo privado con copias, releases anteriores, rollback, API stateless + D1/R2 backups, procedimiento manual piloto, proveedores alternativos. Simulacro semestral cuando haya clientes.
