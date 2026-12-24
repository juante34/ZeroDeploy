using ZeroDeploy.Engine.Core;

// ZeroDeploy.WinPE — sustituto compilado de DeployEngine/WinPE/Apply-ZeroDeployImage.ps1
// Se inyecta en boot.wim y lo lanza startnet.cmd. WinPE sigue offline: todo
// lo necesario ya está en el staging. Dry-run por defecto; la fase de
// formateo exigirá además confirmación explícita de disco/equipo.
//
// Uso:
//   ZeroDeploy.WinPE.exe [--dry-run] [--profile perfil.json] [--log ruta]
//                        [--mode datto|usb] [--execute]

var options = EngineOptions.Parse(args);
var log = new StructuredLog("winpe", options.LogPath);
log.Info("start", "ZeroDeploy.WinPE", new { options.DryRun });

var verifier = new HashAndSignatureVerifier();
var (_, profileOk) = options.LoadProfile(verifier, log);
if (!profileOk) return ExitCodes.ProfileVerificationFailed;

// Mapa de migración desde Apply-ZeroDeployImage.ps1 (orden y semántica actuales).
var phases = new[]
{
    new DeployPhase("locate-stage", "Localizar la unidad con _DeployStage e install.esd/install.wim", false, "Apply-ZeroDeployImage.ps1 §1"),
    new DeployPhase("detect-mode", "Determinar modo Datto (deploy-meta.json) o USB y cargar perfil", false, "Apply-ZeroDeployImage.ps1 §2"),
    new DeployPhase("verify-profile", "Verificar hash/firma y caducidad del perfil antes de tocar el disco", false, "Nuevo: IProfileVerifier"),
    new DeployPhase("prepare-disk", "Preparar partición destino según el modo (formateo de la partición Windows)", true, "Apply-ZeroDeployImage.ps1 §3"),
    new DeployPhase("apply-image", "Aplicar imagen de Windows con DISM e inyectar drivers exportados", true, "Apply-ZeroDeployImage.ps1 §4"),
    new DeployPhase("post-install", "Copiar ZeroDeploy.UI, SetupComplete y unattend a la nueva instalación", false, "Apply-ZeroDeployImage.ps1 §5"),
    new DeployPhase("restore-data", "Restaurar copia de datos de usuario si se hizo", false, "Apply-ZeroDeployImage.ps1 §6"),
    new DeployPhase("uefi-boot", "Configurar arranque UEFI con bcdboot", true, "Apply-ZeroDeployImage.ps1 §7"),
};

return PhaseRunner.Run(phases, options, log);
