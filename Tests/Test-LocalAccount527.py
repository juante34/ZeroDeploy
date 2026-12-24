#!/usr/bin/env python3
"""Regresión v5.2.7: clave local no perdida ni conocida por defecto."""
from pathlib import Path
root = Path(__file__).resolve().parents[1]
def read(p): return (root/p).read_text(encoding='utf-8-sig', errors='ignore')
fail=[]
def check(name, ok):
    print(('OK  ' if ok else 'FAIL'), name)
    if not ok: fail.append(name)
builder=read('Builder/MainWindow.xaml.cs')+read('Builder/Models/LocalAccount.cs')+read('Builder/LocalAccountSecretStore.cs')
winpe=read('DeployEngine/WinPE/Apply-ZeroDeployImage.ps1')+read('DeployEngine/WinPE/ZeroDeploy-WinPE.hta')
check('DPAPI perfil local', 'DPAPI' in builder and 'CurrentUser' in builder)
check('confirmación copia temporal Builder', 'confirm' in builder.lower() and 'temporal' in builder.lower())
check('proveedor/usuario temporal mustChange', 'mustChangePassword' in builder and 'temporary' in builder)
check('WinPE puerta clave guardada', 'CLAVE GUARDADA' in winpe and 'He guardado la clave' in winpe)
check('cambio obligatorio primer inicio', 'logonpasswordchg:yes' in (winpe+read('DeployEngine/WinPE/Set-ZeroDeployLocalAccount.ps1')+read('DeployEngine/WinPE/SetupComplete.cmd')))
check('sync copia Set-ZeroDeployLocalAccount', read('DeployEngine/Sync-ZeroDeployPack.ps1').count('Set-ZeroDeployLocalAccount.ps1')>=2)
check('versión 5.2.7', '5.2.7' in read('VERSION') and '5.2.7' in read('LEEME.txt'))
print(f"\n{len(fail)} fallos" if fail else "\nLocal account v5.2.7: TODO OK")
raise SystemExit(1 if fail else 0)
