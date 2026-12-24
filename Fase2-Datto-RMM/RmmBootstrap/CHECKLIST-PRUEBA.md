# Checklist de prueba del bootstrap (laboratorio)

- [ ] API local/prototipo con tenant, licencia activa, perfil, créditos y motor de prueba.
- [ ] Clave pública del manifiesto configurada o fijada; `keyId` coincide.
- [ ] `-ValidateOnly` correcto sin contactar con la API.
- [ ] DryRun en VM: token creado, manifiesto verificado, artefactos con SHA-256 OK, staging dry-run y resultado registrado.
- [ ] Firma manipulada: el bootstrap aborta sin ejecutar el staging.
- [ ] Hash de artefacto manipulado: borra el archivo y aborta.
- [ ] Token reutilizado o caducado: la API lo rechaza.
- [ ] Sin créditos o licencia inactiva: error claro y sin descarga.
- [ ] Execute solo en VM con snapshot/equipo de laboratorio, nunca producción en la primera prueba.
- [ ] Logs sin API key, token, resultToken ni query strings firmadas.
