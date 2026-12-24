@echo off
title ZeroDeploy - Preparar portatil lab real
echo SOLO portatil borrable, sin datos personales ni de empresa.
echo Conectado a corriente y red domestica.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp01-Preparar-Portatil-Lab.ps1"
pause
