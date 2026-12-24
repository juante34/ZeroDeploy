#!/usr/bin/env python3
"""Regresión ADK/WinPE v5.2.4: nada de ruta por defecto obligatoria
ni bootmgfw.efi/BCD plantilla como prerrequisito."""
import pathlib, sys
root = pathlib.Path(__file__).resolve().parent.parent
mw = (root/"Builder/MainWindow.xaml.cs").read_text(encoding="utf-8-sig")
svc = (root/"Builder/AdkPrerequisites.cs").read_text(encoding="utf-8-sig")
build = (root/"DeployEngine/Build-WinPE.ps1").read_text(encoding="utf-8-sig")
create = (root/"DeployEngine/Create-ZeroDeployUSB.ps1").read_text(encoding="utf-8-sig")
checks = []
def chk(name, cond): checks.append((name, bool(cond)))
chk("sin DefaultAdkRoot en Builder", "DefaultAdkRoot" not in mw)
chk("Builder lee KitsRoot10", "KitsRoot10" in mw)
chk("Builder lee InstallLocation", "InstallLocation" in mw)
chk("Builder lee WinPERoot/DandIRoot", "WinPERoot" in mw and "DandIRoot" in mw)
chk("servicio no exige bootmgfw", "bootmgfw" in svc and "NO son obligatorios" in svc)
chk("instalación con installpath detectado", "/installpath" in mw and "InstallPathFor" in mw)
chk("reparación tras código 0 incompleto", "repair: true" in mw and "WaitForAdkReadyAsync" in mw)
chk("Build-WinPE autodetecta raíz", "Resolve-ZeroDeployAdkWinPeRoot" in build)
chk("Build-WinPE usa DISM detectado", "& $DismPath" in build and "& dism.exe" not in build)
chk("Create-USB autodetecta Media", "Resolve-ZeroDeployAdkMediaRoot" in create)
chk("Create-USB crea BCD si falta plantilla", "/createstore" in create)
chk("Builder pasa MediaRoot a Create-USB", "-AdkMediaRoot" in mw)
chk("Builder pasa DismPath a Build-WinPE", "-DismPath" in mw)
failed=[n for n,ok in checks if not ok]
for n,ok in checks: print(("OK  " if ok else "FAIL"),n)
print(f"{len(checks)-len(failed)}/{len(checks)} OK")
sys.exit(1 if failed else 0)
