@echo off
REM Se ejecuta en FirstLogonCommands (sesion de usuario interactiva con drivers de touchpad y Winget activos)
REM Codigo de salida de ZeroDeploy.UI: 0 = despliegue completo, 2 = incompleto
REM (sin red, apps pendientes/fallidas o pospuesto). Si queda incompleto NO se
REM limpia C:\ZeroDeploy: la UI se reanuda en el siguiente inicio de sesion
REM (clave Run registrada por la propia UI) y necesita seguir existiendo.
REM Ojo: %ERRORLEVEL% se lee fuera de bloques entre parentesis, porque cmd lo
REM expande al parsear el bloque, antes de ejecutar la UI.

REM Restauracion del backup v5 al perfil nuevo, antes de la UI. Si esta
REM cifrado pide la contrasena en esta consola; si se pospone, el propio
REM script se reprograma en HKCU\Run y la copia queda en
REM C:\UsersBackup_Restored. Su resultado no bloquea la postinstalacion.
if exist "C:\ProgramData\ZeroDeploy\BackupRestore\Restore-ZeroDeployBackup.ps1" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\ZeroDeploy\BackupRestore\Restore-ZeroDeployBackup.ps1"
) else if exist "C:\ZeroDeploy\Restore-ZeroDeployBackup.ps1" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ZeroDeploy\Restore-ZeroDeployBackup.ps1"
)

if not exist "C:\ZeroDeploy\ZeroDeploy.UI.exe" (
    echo ZeroDeploy: falta ZeroDeploy.UI.exe. Despliegue INCOMPLETO, no se limpia.
    exit /b 2
)
"C:\ZeroDeploy\ZeroDeploy.UI.exe" --real --auto --locked --prompt-domain
set ZD_EXIT=%ERRORLEVEL%

if "%ZD_EXIT%"=="0" goto :branding
if "%ZD_EXIT%"=="3" (
    echo ZeroDeploy: ya hay una instancia en curso. No se limpia.
    exit /b 3
)
echo ZeroDeploy: despliegue INCOMPLETO ^(codigo %ZD_EXIT%^). Se reanudara en el siguiente inicio de sesion.
exit /b %ZD_EXIT%

:branding
if exist "C:\ZeroDeploy\Installers\Branding\setup-desktop.ps1" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ZeroDeploy\Installers\Branding\setup-desktop.ps1"
)

if exist "C:\ZeroDeploy\Cleanup-ZeroDeploy.ps1" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ZeroDeploy\Cleanup-ZeroDeploy.ps1"
)

exit /b 0
