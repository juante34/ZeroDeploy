@echo off
REM Se ejecuta como SYSTEM al finalizar OOBE (antes del primer inicio de sesion)

REM Asegurar que el usuario Administrador integrado quede deshabilitado
net user Administrador /active:no >nul 2>&1
net user Administrator /active:no >nul 2>&1

REM Drivers fase online: pnputil del pack OEM cacheado (Pro) + Windows
REM Update (via principal en Free). Falla suave: si aun no hay red (WiFi sin
REM conectar), el propio script se reprograma via RunOnce para el primer
REM inicio de sesion. Nunca bloquea el despliegue (siempre exit /b 0).
if exist "C:\ZeroDeploy\Drivers\Get-ZeroDeployDrivers.ps1" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ZeroDeploy\Drivers\Get-ZeroDeployDrivers.ps1" -Mode Online
)

REM Limpiar bloatware y ocultar Store de la barra de tareas antes de crear el escritorio
if exist "C:\ZeroDeploy\Debloat-Win11.ps1" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ZeroDeploy\Debloat-Win11.ps1"
)

REM Restauracion del backup v5 si el perfil ya existe y no esta cifrado.
REM Si esta cifrado o el perfil aun no existe, Restore sale con codigo 3 y
REM lo hace Run-FirstLogon en la sesion del usuario (pide la contrasena).
REM Nunca bloquea: la copia queda en C:\UsersBackup_Restored.
if exist "C:\ProgramData\ZeroDeploy\BackupRestore\Restore-ZeroDeployBackup.ps1" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\ZeroDeploy\BackupRestore\Restore-ZeroDeployBackup.ps1" -NonInteractive
)

REM El unattend en Panther contiene la clave local temporal: fuera.
del /f /q "C:\Windows\Panther\unattend.xml" >nul 2>&1
del /f /q "C:\Windows\Panther\Autounattend.xml" >nul 2>&1

REM ACL restrictivas: datos restaurados y carpeta de despliegue solo para
REM SYSTEM, Administradores y el usuario local creado.
if exist "C:\UsersBackup_Restored" icacls "C:\UsersBackup_Restored" /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" "usuario:(OI)(CI)M" >nul 2>&1
if exist "C:\ZeroDeploy" icacls "C:\ZeroDeploy" /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" "usuario:(OI)(CI)RX" >nul 2>&1
if exist "C:\ProgramData\ZeroDeploy" icacls "C:\ProgramData\ZeroDeploy" /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" "usuario:(OI)(CI)M" >nul 2>&1

exit /b 0
