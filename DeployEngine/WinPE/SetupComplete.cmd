@echo off
REM Se ejecuta como SYSTEM al finalizar OOBE (antes del primer inicio de sesion)

REM Cuenta local creada por ZeroDeploy: WinPE genera
REM ZeroDeploy-LocalAccount.cmd junto a este script (solo usuario y si el
REM cambio de clave es obligatorio; nunca la clave). Sin el, se asume el
REM usuario historico "usuario" sin cambio obligatorio.
set ZD_LOCAL_USERNAME=usuario
set ZD_LOCAL_MUST_CHANGE=0
if exist "%~dp0ZeroDeploy-LocalAccount.cmd" call "%~dp0ZeroDeploy-LocalAccount.cmd"
if not exist "C:\ProgramData\ZeroDeploy" mkdir "C:\ProgramData\ZeroDeploy" >nul 2>&1

REM Asegurar que el usuario Administrador integrado quede deshabilitado
net user Administrador /active:no >nul 2>&1
net user Administrator /active:no >nul 2>&1

REM Cambio obligatorio de clave en el primer inicio de sesion
REM (proveedor/usuario siempre; taller si el perfil lo pide). El script
REM lee el estado sin clave y registra la fecha de aplicacion; si falta o
REM falla, respaldo directo con net user y registro sin clave en el log.
set ZD_LOCAL_ACCOUNT_DONE=0
if exist "%~dp0Set-ZeroDeployLocalAccount.ps1" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Set-ZeroDeployLocalAccount.ps1"
    if not errorlevel 1 set ZD_LOCAL_ACCOUNT_DONE=1
)
if "%ZD_LOCAL_ACCOUNT_DONE%"=="0" if "%ZD_LOCAL_MUST_CHANGE%"=="1" (
    net user "%ZD_LOCAL_USERNAME%" /logonpasswordchg:yes >nul 2>&1
    if errorlevel 1 (
        echo %DATE% %TIME% ZeroDeploy: FALLO al activar cambio obligatorio de clave para %ZD_LOCAL_USERNAME% >> "C:\ProgramData\ZeroDeploy\local-account-setupcomplete.log"
    ) else (
        echo %DATE% %TIME% ZeroDeploy: cambio obligatorio de clave activado para %ZD_LOCAL_USERNAME% >> "C:\ProgramData\ZeroDeploy\local-account-setupcomplete.log"
    )
)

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

REM ACL restrictivas: las aplica Set-ZeroDeployLocalAccount.ps1 con el
REM usuario real del estado. Respaldo aqui solo si ese script no corrio
REM (paquete antiguo): SYSTEM, Administradores y el usuario local creado.
if "%ZD_LOCAL_ACCOUNT_DONE%"=="0" (
    if exist "C:\UsersBackup_Restored" icacls "C:\UsersBackup_Restored" /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" "%ZD_LOCAL_USERNAME%:(OI)(CI)M" >nul 2>&1
    if exist "C:\ZeroDeploy" icacls "C:\ZeroDeploy" /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" "%ZD_LOCAL_USERNAME%:(OI)(CI)RX" >nul 2>&1
    if exist "C:\ProgramData\ZeroDeploy" icacls "C:\ProgramData\ZeroDeploy" /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" "%ZD_LOCAL_USERNAME%:(OI)(CI)M" >nul 2>&1
)

exit /b 0
