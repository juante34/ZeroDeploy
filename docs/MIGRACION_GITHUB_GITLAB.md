# Portabilidad GitHub -> GitLab

Decisión orientativa: empezar en GitHub privado; migrar a GitLab si hace falta. El repo debe seguir portable.

## Principios
- Código, docs, changelog, SBOM y scripts en Git; no depender de funciones propietarias críticas.
- CI equivalente: GitHub Actions y `.gitlab-ci.yml` ejecutan escaneo, build Windows y tests con scripts del repo.
- Issues/PR: usar plantillas Markdown en repo; exportar periódicamente issues, PR/MR, releases y artefactos si se cambia de plataforma.
- Releases: tags SemVer y artefactos reproducibles desde scripts; notas en CHANGELOG, no solo en la web.
- Secretos fuera del repo; recrear en destino, nunca migrar valores por Git.

## Migración con historial
```bash
git clone --mirror <github-privado>
cd zerodeploy.git
git remote set-url origin <gitlab-privado>
git push --mirror
```
Verificar ramas, tags, LFS si existiera, protección de ramas, CI, CODEOWNERS, webhooks, entornos y secretos recreados. Mirror opcional GitHub->GitLab solo si Teo lo aprueba y con token mínimo; no es fuente de verdad doble.

## Checklist ENS/ISO
MFA, mínimo privilegio, ramas protegidas, revisión, auditoría de accesos, escaneo secretos/dependencias, backup/exportación, retención evidencias y baja de accesos al migrar.
