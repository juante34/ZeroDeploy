using ZeroDeploy.Engine.Core;

// ZeroDeploy.Staging — sustituto compilado de DeployEngine/Stage-ZeroDeploy.ps1
// Se ejecuta en Windows vivo (desde el RMM o el Builder), prepara el staging
// y programa el arranque único en WinPE. Dry-run por defecto.
//
// Uso:
//   ZeroDeploy.Staging.exe [--dry-run] [--profile perfil.json] [--log ruta]
//                          [--source-package ruta] [--computer-name NOMBRE]
//                          [--save-user-data] [--apps-profile Default|MandatoryOnly]
//                          [--reboot-now] [--execute]

var options = EngineOptions.Parse(args);
var log = new StructuredLog("staging", options.LogPath);
log.Info("start", "ZeroDeploy.Staging", new { options.DryRun });

var verifier = new HashAndSignatureVerifier();
var (_, profileOk) = options.LoadProfile(verifier, log);
if (!profileOk) return ExitCodes.ProfileVerificationFailed;

// Mapa de migración desde Stage-ZeroDeploy.ps1 (orden y semántica actuales).
var phases = new[]
{
    new DeployPhase("precheck", "Comprobar contexto SYSTEM/admin, espacio, BitLocker, red y reinicio pendiente", false, "Stage-ZeroDeploy.ps1 + DattoComponent/ZeroDeploy-Datto.ps1"),
    new DeployPhase("staging-location", "Elegir ubicación de staging: partición fija, USB o encoger C: creando DEPLOY_STAGE", true, "Find-StagingLocation / Resize-Partition"),
    new DeployPhase("suspend-bitlocker", "Suspender protectores BitLocker de C:", true, "manage-bde -protectors -disable"),
    new DeployPhase("copy-pack", "Copiar WinPE, imagen de Windows e instaladores al staging y verificar hash del pack", false, "Copy-Item del paquete"),
    new DeployPhase("export-drivers", "Exportar drivers online del equipo", false, "Export-WindowsDriver -Online"),
    new DeployPhase("backup-user-data", "Respaldar perfiles, marcadores y carpetas extra si el perfil lo pide", false, "Bloque SaveUserData"),
    new DeployPhase("bcd-bootsequence", "Registrar ramdisk WinPE en BCD y programar bootsequence de un solo arranque", true, "bcdedit /create + /bootsequence"),
    new DeployPhase("reboot", "Reiniciar con margen para que el RMM reporte el trabajo", true, "shutdown /r /t 20"),
};

return PhaseRunner.Run(phases, options, log);
