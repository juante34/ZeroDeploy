# Repositorio privado y releases

## Conectar remoto (cuando Teo apruebe cuenta)
Opción recomendada inicial: GitHub privado por Actions, Dependabot, CodeQL y releases. GitLab privado también válido con `.gitlab-ci.yml` incluido.

```powershell
git remote add origin <URL_PRIVADA>
git push -u origin main develop
git push origin --tags
```

No conectar remoto ni publicar sin aprobación de Teo sobre cuenta/organización y visibilidad privada.

## Protección de ramas
- `main` y `develop`: sin push directo, PR obligatorio, 1 revisión mínima, CI verde, conversaciones resueltas, sin force-push.
- CODEOWNERS para seguridad, licencias, WinPE/particionado, backup, CI e instalador.
- Secret scanning y push protection activados; Dependabot/CodeQL si GitHub.
- Entornos de release con aprobación manual; secretos solo en CI/servidor.

## Release
1. Rama `release/x.y.z`, actualizar `VERSION` y `CHANGELOG.md`.
2. CI completa + prueba VM/hardware según checklist.
3. Merge a `main`, tag anotado `vX.Y.Z`.
4. CI construye instalador/ZIP, hashes, SBOM y notas; firma si hay certificado aprobado.
5. Publicación manual tras revisar artefactos. Rollback: retirar release, restaurar tag anterior y comunicar; nunca reescribir tags publicados.

## Instalador
Inno Setup instala cliente Builder self-contained win-x64, accesos directos, desinstalador y carpeta de datos en ProgramData. ADK/WinPE no se instala en silencio durante setup: el Builder lo detecta y ofrece instalación oficial Microsoft con UAC. Actualización: instalador nuevo sobre anterior conservando perfiles/datos; canal autoupdate pendiente de servidor firmado.
