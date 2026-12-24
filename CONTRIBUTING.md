# Contribución y revisión

## Ramas
- `main`: protegida, solo releases y hotfixes revisados. Sin push directo.
- `develop`: integración continua del siguiente release.
- `feature/<tema>`: desde `develop`; PR a `develop`.
- `release/<x.y.z>`: estabilización, changelog y versión; PR a `main` y `develop`.
- `hotfix/<tema>`: desde `main`; PR a `main` y `develop`.

## Pull/merge requests
- Problema, cambio, riesgo, pruebas y rollback.
- CI verde: build Windows, tests, escaneo de secretos y dependencias.
- Revisión obligatoria; cambios de seguridad, particionado, licencias o backup requieren revisión reforzada y casos borde.
- Commits atómicos, imperativo y con alcance: `feat(builder): guardar perfiles`, `fix(winpe): no borrar disco ambiguo`, `docs(compliance): matriz ENS`.
- Nada de secretos, datos de empresa/cliente, PDB, kits, perfiles, contadores ni instaladores de terceros en Git.

## Versiones
SemVer: `MAJOR.MINOR.PATCH`, prerelease `-alpha.N`, `-beta.N`, `-rc.N`. Actualizar `VERSION`, `CHANGELOG.md` y notas de release. Tag firmado/anotado `vX.Y.Z` solo desde `main`.
