#!/usr/bin/env python3
"""SBOM CycloneDX mínimo desde csproj/package.json; CI puede enriquecerlo."""
import argparse, json, re
from pathlib import Path
root=Path(__file__).resolve().parents[1]
ap=argparse.ArgumentParser(); ap.add_argument('--output',default='artifacts/sbom.cdx.json'); a=ap.parse_args()
components=[]
for p in root.rglob('*.csproj'):
    if 'obj' in p.parts or 'bin' in p.parts: continue
    text=p.read_text(errors='ignore')
    for name,ver in re.findall(r'PackageReference Include="([^"]+)" Version="([^"]+)"',text):
        components.append({'type':'library','name':name,'version':ver,'purl':f'pkg:nuget/{name}@{ver}'})
    components.append({'type':'application','name':p.stem,'bom-ref':str(p.relative_to(root))})
pkg=root/'CloudApi/package.json'
if pkg.exists():
    d=json.loads(pkg.read_text()); components.append({'type':'application','name':d.get('name','cloudapi'),'version':d.get('version','')})
out={'bomFormat':'CycloneDX','specVersion':'1.5','version':1,'metadata':{'component':{'type':'application','name':'ZeroDeploy'}},'components':components}
p=root/a.output; p.parent.mkdir(parents=True,exist_ok=True); p.write_text(json.dumps(out,indent=2)); print(p)
