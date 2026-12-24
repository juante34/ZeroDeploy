# Gap analysis

## Fortalezas
Fail-closed en disco/licencia/backup, manifiesto firmado, secretos fuera del kit, drivers verificados, espera red/reanudación, auditoría v5.1, repo/CI/SBOM e instalador reproducible.

## Brechas críticas antes de vender a clientes regulados
1. Entidad, alcance SGSI/ENS, responsables y política aprobada.
2. Cuenta Git privada con MFA, protección ramas, revisión real y evidencias.
3. Licencia Pro servidor desplegada, claves custodiadas/rotadas, revocación y consumo online probados.
4. Firma código, instalador firmado, canal actualización firmado.
5. Pruebas hardware/VM, ADK/UAC, HP/VMD, BitLocker, backup/restore y API en producción.
6. RGPD: base jurídica, registro tratamiento, DPA proveedores, retención/borrado, derechos.
7. Backups probados de repo/API/D1/R2, continuidad y simulacro incidentes.
8. Gestión vulnerabilidades con SLA, pentest y auditoría interna.
9. Soporte con acceso mínimo, registro tickets y segregación clientes.
10. Propiedad/IP código creado en trabajo y licencias Microsoft/terceros cerradas.

## Ruta realista
Piloto asistido -> hardening y evidencias -> auditoría interna/gap ENS-ISO -> correcciones -> auditor externo/certificación solo si mercado lo paga.
