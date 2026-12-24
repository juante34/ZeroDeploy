param(
  [string]$Version = (Get-Content "$PSScriptRoot/../VERSION" -Raw).Trim(),
  [switch]$Sign
)
$ErrorActionPreference = 'Stop'
$Root = Resolve-Path "$PSScriptRoot/.."
$Artifacts = Join-Path $Root "artifacts/$Version"
$Stage = Join-Path $Artifacts 'stage'
New-Item -ItemType Directory -Force $Stage | Out-Null
python "$Root/scripts/scan-secrets.py"
if ($LASTEXITCODE) { throw 'Secret scan failed' }
# Cliente self-contained: no exige runtime .NET al usuario. Release comercial sin LAB.
dotnet publish "$Root/Builder/ZeroDeploy.Builder.csproj" -c Release -r win-x64 --self-contained true `
  -p:PublishSingleFile=true -p:EnableWindowsTargeting=true -p:ZeroDeployDisableLab=true `
  -p:Version=$Version -o "$Stage/Builder"
dotnet publish "$Root/ZeroDeploy.UI.csproj" -c Release -r win-x64 --self-contained true `
  -p:PublishSingleFile=true -p:EnableWindowsTargeting=true -p:Version=$Version -o "$Stage/PostInstallUI"
Copy-Item "$Root/DeployEngine" "$Stage/DeployEngine" -Recurse -Force
Copy-Item "$Root/ZeroDeployPack" "$Stage/ZeroDeployPack" -Recurse -Force
Copy-Item "$Root/Presets" "$Stage/Presets" -Recurse -Force
Copy-Item "$Root/Assets" "$Stage/Assets" -Recurse -Force
Copy-Item "$Root/apps.json","$Root/GUIA_DE_USO.md","$Root/LEEME-PRUEBA-USB.txt","$Root/THIRD-PARTY-NOTICES.md" $Stage -Force
Get-ChildItem $Stage -Recurse -Include *.pdb,lab-mode.json,deploy-meta.json,usb-deploy-state.json | Remove-Item -Force
python "$Root/scripts/generate-sbom.py" --output "artifacts/$Version/sbom.cdx.json"
$Zip = Join-Path $Artifacts "ZeroDeploy-$Version-portable.zip"
Compress-Archive -Path "$Stage/*" -DestinationPath $Zip -Force
$Iscc = Get-Command iscc -ErrorAction SilentlyContinue
if ($Iscc) {
  & $Iscc.Source "/DMyAppVersion=$Version" "/DStageDir=$Stage" "/DOutputDir=$Artifacts" "$Root/Installer/ZeroDeploy.iss"
  if ($LASTEXITCODE) { throw 'Inno Setup failed' }
} else { Write-Warning 'Inno Setup no encontrado: se genera ZIP; instalador se compila en CI Windows.' }
if ($Sign) {
  if (-not $env:ZERODEPLOY_SIGN_CERT_THUMBPRINT) { throw 'Falta thumbprint de certificado aprobado en CI.' }
  Get-ChildItem $Artifacts -Include *.exe -Recurse | ForEach-Object {
    signtool sign /sha1 $env:ZERODEPLOY_SIGN_CERT_THUMBPRINT /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 $_.FullName
  }
}
Get-ChildItem $Artifacts -File | Where-Object Name -ne 'SHA256SUMS.txt' | ForEach-Object {
  "{0}  {1}" -f (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower(), $_.Name
} | Set-Content (Join-Path $Artifacts 'SHA256SUMS.txt') -Encoding ascii
Write-Host "Release $Version en $Artifacts"
