@echo off
title ZeroDeploy - Crear VM laboratorio
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp01-Crear-VM-HyperV.ps1"
pause
