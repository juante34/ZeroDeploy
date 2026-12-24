#!/usr/bin/env python3
"""Regresión v5.2.1: NullReferenceException en ApplyBackupPlanState
desde Backup_Changed durante InitializeComponent (IsChecked en XAML
antes de que existan los controles dependientes)."""
import pathlib, re, sys
root = pathlib.Path(__file__).resolve().parent.parent
mw = (root/"Builder/MainWindow.xaml.cs").read_text(encoding="utf-8-sig")
app = (root/"Builder/App.xaml.cs").read_text(encoding="utf-8-sig")
appx = (root/"Builder/App.xaml").read_text(encoding="utf-8-sig")
checks = []
def chk(name, cond): checks.append((name, bool(cond)))
chk("_uiReady declarado false", "private bool _uiReady;" in mw)
chk("_uiReady true tras InitializeComponent",
    mw.index("InitializeComponent();") < mw.index("_uiReady = true;"))
for h in ["Backup_Changed","BackupUnc_TextChanged","UsbMode_Changed",
          "UsbLimits_Changed","TxtAccentColor_TextChanged",
          "AppsListBox_SelectionChanged","ProfilesListBox_SelectionChanged"]:
    m = re.search(rf"void {h}\([^)]*\)\s*\{{([^}}]*)", mw)
    chk(f"{h} con guard _uiReady", m and "_uiReady" in m.group(1))
chk("ApplyBackupPlanState null-guards", "BackupProNote == null" in mw)
chk("SelectedUsbMode null-safe", "UsbModeSupplier?.IsChecked" in mw)
chk("estado aplicado en Loaded", "Loaded += " in mw and "ApplyBackupPlanState" in mw.split("Loaded +=")[1][:400])
chk("sin StartupUri", "StartupUri" not in appx)
chk("OnStartup crea ventana con fallback", "OnStartup" in app and "modo de diagnóstico" in app)
chk("Describe desenvuelve internas", "InnerException" in app and "Describe" in app)
chk("ShowFatal muestra causa real", "Describe(ex)" in app)
failed = [n for n,ok in checks if not ok]
for n,ok in checks: print(("OK  " if ok else "FAIL"), n)
print(f"{len(checks)-len(failed)}/{len(checks)} OK")
sys.exit(1 if failed else 0)
