# Avisos de terceros

ZeroDeploy no redistribuye Windows, WinPE, instaladores de aplicaciones ni packs OEM en el repo. Windows/ADK/WinPE son de Microsoft y se usan según sus licencias. Aplicaciones winget se descargan de sus fabricantes. Drivers se descargan de Dell/HP/Lenovo/Microsoft y se verifican por hash/firma cuando el catálogo lo permite. Revisar licencias antes de cualquier redistribución comercial. El SBOM de cada release lista componentes detectados.

El indice de catalogo ESD (products.xml) se obtiene de los snapshots
publicos del proyecto OSDeploy/OSD (github.com/OSDeploy/OSD, GPL-3.0),
usados solo como indice de URLs y hashes de Microsoft. No se copia
codigo de OSDCloud; el comportamiento de descarga (curl sobre la URL
http de entrega de Microsoft con reanudacion) se replica con codigo
propio. La ESD se descarga de Microsoft y se verifica por SHA256.
