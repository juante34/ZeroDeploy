# Configuración del Componente en Datto RMM

## 1. Generar y subir el paquete ligero (~600 MB)
1. Ejecuta `DeployEngine\Export-DattoZip.ps1`.
2. Generará `Release\ZeroDeployPack-Datto.zip` (incluye `boot.wim`, `ZeroDeploy.UI.exe`, scripts e instaladores, pero **sin** `install.esd` porque el equipo lo descarga directo de Microsoft).
3. Sube `ZeroDeployPack-Datto.zip` a tu bucket (ej. Cloudflare R2) y copia la URL pública/firmada.

## 2. Crear el Componente en Datto RMM
* **Categoría:** Scripts / Applications
* **Sistema operativo:** Windows
* **Tipo de script:** PowerShell
* **Contenido del script:** Pega el contenido completo de `DattoComponent\ZeroDeploy-Datto.ps1`.

## 3. Variables de entrada del Componente
Crea estas variables en Datto RMM (en *Variables*):

| Nombre en Datto | Tipo | Obligatoria | Descripción |
| :--- | :--- | :--- | :--- |
| `PACK_ZIP_URL` | String | No | URL directa a `ZeroDeployPack-Datto.zip` (solo si no lo adjuntas en *Files* de Datto) |
| `COMPUTER_NAME` | String | No | Nuevo nombre del equipo. Si se deja vacío, mantiene el actual (`$env:COMPUTERNAME`) |
| `SAVE_USER_DATA` | Selection (`false` / `true`) | No | `true` para respaldar Escritorio, Documentos, Descargas, Imágenes y marcadores Edge/Chrome/Brave/Firefox |
| `BACKUP_USERS` | String | No | Usuarios separados por comas (ej. `juan.perez, maria.lopez`). Vacío = todos los usuarios |
| `EXTRA_BACKUP_PATHS` | String | No | Carpetas adicionales separadas por comas (ej. `C:\Correo, C:\Datos`) |
| `WIN11_ESD_URL` | String | No | Opcional: URL propia de `install.esd`. Vacío = descarga Windows 11 Pro directo de Microsoft |
| `REBOOT_NOW` | Selection (`true` / `false`) | No | `true` para reiniciar automáticamente al terminar la preparación |
