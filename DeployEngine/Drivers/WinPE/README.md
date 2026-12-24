# Drivers mínimos WinPE (almacenamiento y red)

Carpeta para los INF imprescindibles para que WinPE vea el disco y la red
(controladoras NVMe/RAID Intel RST, Ethernet/Wi-Fi de taller). Sin disco
visible en WinPE no hay despliegue posible, así que esto es básico y vale
también en plan Free.

Uso:

1. Deja aquí los drivers extraídos (carpetas con `.inf`), por ejemplo los
   packs WinPE oficiales de Dell/HP/Lenovo o el driver RST de Intel.
2. Al construir WinPE, inyéctalos en `boot.wim`:
   `DeployEngine\Build-WinPE.ps1 -DriversFolder DeployEngine\Drivers\WinPE ...`
3. `Sync-ZeroDeployPack.ps1` copia esta carpeta al paquete como
   `_DeployStage\Drivers\WinPE`, y en WinPE
   `Get-ZeroDeployDrivers.ps1 -Mode Offline` también los inyecta en la
   imagen Windows aplicada (ayuda si el SO tampoco ve la controladora).

No metas aquí packs completos de modelo: eso va en la caché OEM
`Drivers\<Fabricante>\<Modelo>` (Pro). Aquí solo almacenamiento/red.
