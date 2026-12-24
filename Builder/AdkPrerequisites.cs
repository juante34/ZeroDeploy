using ZeroDeploy.Builder.Models;

namespace ZeroDeploy.Builder;

/// <summary>
/// Detección real de Windows ADK + complemento WinPE.
///
/// No presupone la ruta por defecto de Microsoft: evalúa cada raíz
/// candidata (registro KitsRoot10, InstallLocation de desinstalación,
/// variables de entorno del Deployment and Imaging Tools Environment y
/// rutas conocidas) y elige por separado la mejor instalación de
/// Deployment Tools y la mejor de WinPE. Así una instalación válida en
/// D:\ADK, en otra unidad o repartida entre dos raíces se usa tal cual,
/// sin obligar a reinstalar.
///
/// La evaluación es pura (recibe cómo comprobar archivos) para poder
/// probarla con fixtures de estructuras ADK sin un Windows real.
/// </summary>
public static class AdkPrerequisites
{
    public sealed record Candidate(string Root, string Source, int Priority);

    private sealed record Evaluation(
        Candidate Candidate,
        string? DismPath,
        string? CopypePath,
        string WinPeRoot,
        string? WinPeWimPath,
        List<string> AdkMissing,
        List<string> WinPeMissing)
    {
        public bool AdkComplete => DismPath != null;
        public bool WinPeComplete => WinPeMissing.Count == 0;
        public int AdkScore => (AdkComplete ? 1000 : 0) - Candidate.Priority * 10 + (CopypePath != null ? 1 : 0);
        public int WinPeScore => (WinPeComplete ? 1000 : 0)
            - Candidate.Priority * 10
            + (WinPeWimPath != null ? 2 : 0)
            - WinPeMissing.Count;
    }

    /// <summary>
    /// Normaliza cualquier ruta relacionada con el ADK a la raíz
    /// «…\Assessment and Deployment Kit». Acepta la raíz de Windows Kits,
    /// Deployment Tools, DandIRoot, WinPERoot (…\Windows Preinstallation
    /// Environment[\amd64[\Media]]) y rutas personalizadas equivalentes.
    /// Devuelve null si la entrada está vacía.
    /// </summary>
    public static string? NormalizeAdkRoot(string? path)
    {
        if (string.IsNullOrWhiteSpace(path)) return null;
        var p = path.Trim().Trim('"').Replace('/', '\\').TrimEnd('\\');
        if (p.Length == 0) return null;

        string[] suffixes =
        {
            @"\Windows Preinstallation Environment\amd64\Media",
            @"\Windows Preinstallation Environment\amd64",
            @"\Windows Preinstallation Environment",
            @"\Deployment Tools\amd64\DISM",
            @"\Deployment Tools\amd64",
            @"\Deployment Tools",
        };
        foreach (var suffix in suffixes)
        {
            if (p.EndsWith(suffix, StringComparison.OrdinalIgnoreCase))
            {
                p = p[..^suffix.Length].TrimEnd('\\');
                break;
            }
        }

        const string adkLeaf = @"\Assessment and Deployment Kit";
        var idx = p.IndexOf(adkLeaf, StringComparison.OrdinalIgnoreCase);
        if (idx >= 0)
            return p[..(idx + adkLeaf.Length)];

        // Raíz de Windows Kits (…\Windows Kits\10) o carpeta de instalación
        // elegida por el usuario (p. ej. D:\ADK): el ADK vive debajo.
        return Join(p, "Assessment and Deployment Kit");
    }

    /// <summary>
    /// Raíz que espera /installpath de adksetup/adkwinpesetup para una
    /// raíz ADK detectada: la carpeta padre de
    /// «Assessment and Deployment Kit».
    /// </summary>
    public static string? InstallPathFor(string? adkRoot)
    {
        var normalized = NormalizeAdkRoot(adkRoot);
        if (normalized == null) return null;
        const string leaf = @"\Assessment and Deployment Kit";
        return normalized.EndsWith(leaf, StringComparison.OrdinalIgnoreCase)
            ? normalized[..^leaf.Length]
            : null;
    }

    public static AdkPrerequisiteStatus Evaluate(
        IEnumerable<Candidate> candidates,
        Func<string, bool> fileReady,
        Func<string, IEnumerable<string>>? listSubdirectories = null)
    {
        var normalized = new List<Candidate>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var candidate in candidates.OrderBy(c => c.Priority))
        {
            var root = NormalizeAdkRoot(candidate.Root);
            if (root == null || !seen.Add(root)) continue;
            normalized.Add(candidate with { Root = root });
        }

        var evaluations = normalized
            .Select(c => EvaluateCandidate(c, fileReady, listSubdirectories))
            .ToList();

        var bestAdk = evaluations
            .Where(e => e.AdkComplete)
            .OrderByDescending(e => e.AdkScore)
            .FirstOrDefault();
        var bestWinPe = evaluations
            .OrderByDescending(e => e.WinPeScore)
            .FirstOrDefault();
        // Para informar de lo que falta se usa la candidata más cercana a
        // estar completa, no la ruta por defecto.
        var closest = evaluations
            .OrderBy(e => e.AdkMissing.Count + e.WinPeMissing.Count)
            .ThenBy(e => e.Candidate.Priority)
            .FirstOrDefault();

        var status = new AdkPrerequisiteStatus
        {
            SearchedRoots = normalized.Select(c => $"{c.Root} ({c.Source})").ToList(),
        };

        if (bestAdk != null)
        {
            status.AdkInstalled = true;
            status.AdkRoot = bestAdk.Candidate.Root;
            status.DismPath = bestAdk.DismPath;
            status.CopypePath = bestAdk.CopypePath;
        }
        else if (closest != null)
        {
            status.AdkRoot = closest.Candidate.Root;
            status.DismPath = closest.DismPath;
            status.CopypePath = closest.CopypePath;
        }

        if (bestWinPe != null && bestWinPe.WinPeComplete)
        {
            status.WinPeAddonInstalled = true;
            status.WinPeRoot = bestWinPe.WinPeRoot;
            status.WinPeWimPath = bestWinPe.WinPeWimPath;
            status.MediaRoot = Join(bestWinPe.WinPeRoot, "Media");
        }
        else if (closest != null)
        {
            status.WinPeRoot = closest.WinPeRoot;
            status.WinPeWimPath = closest.WinPeWimPath;
            status.MediaRoot = Join(closest.WinPeRoot, "Media");
        }

        status.MissingFiles = new List<string>();
        if (!status.AdkInstalled && closest != null)
            status.MissingFiles.AddRange(closest.AdkMissing);
        if (!status.WinPeAddonInstalled && closest != null)
            status.MissingFiles.AddRange(closest.WinPeMissing);

        status.UsableByKitScripts = status.AdkInstalled && status.WinPeAddonInstalled;
        return status;
    }

    private static Evaluation EvaluateCandidate(
        Candidate candidate,
        Func<string, bool> fileReady,
        Func<string, IEnumerable<string>>? listSubdirectories)
    {
        var root = candidate.Root;
        var winPeRoot = Join(root, "Windows Preinstallation Environment", "amd64");

        string? FirstReady(params string[] paths) =>
            paths.FirstOrDefault(fileReady);

        var dism = FirstReady(
            Join(root, "Deployment Tools", "amd64", "DISM", "dism.exe"),
            Join(root, "Deployment Tools", "DISM", "dism.exe"));
        var copype = FirstReady(
            Join(root, "Windows Preinstallation Environment", "copype.cmd"),
            Join(root, "Deployment Tools", "amd64", "copype.cmd"),
            Join(winPeRoot, "copype.cmd"));

        var adkMissing = new List<string>();
        if (dism == null)
            adkMissing.Add(Join(root, "Deployment Tools", "amd64", "DISM", "dism.exe"));

        // winpe.wim puede venir en en-us, es-es u otro idioma según el
        // complemento instalado: se acepta cualquier locale presente.
        var winPeWim = FindWinPeWim(winPeRoot, fileReady, listSubdirectories);

        var winPeMissing = new List<string>();
        if (winPeWim == null)
            winPeMissing.Add(Join(winPeRoot, "en-us", "winpe.wim") + " (o el winpe.wim de otro idioma)");
        // bootmgfw.efi y el BCD plantilla NO son obligatorios en la
        // Media del ADK 26100: el arranque UEFI usa EFI\Boot\bootx64.efi
        // y el BCD se genera/verifica al crear el USB. Exigirlos fue el
        // falso negativo que bloqueaba instalaciones válidas.
        foreach (var required in new[]
                 {
                     Join(winPeRoot, "Media", "Boot", "boot.sdi"),
                     Join(winPeRoot, "Media", "EFI", "Boot", "bootx64.efi"),
                 })
        {
            if (!fileReady(required)) winPeMissing.Add(required);
        }
        var wmiCab = FirstReady(
            Join(winPeRoot, "WinPE_OCs", "WinPE-WMI.cab"),
            Join(winPeRoot, "WinPE_OCs", "en-us", "WinPE-WMI.cab"));
        if (wmiCab == null)
            winPeMissing.Add(Join(winPeRoot, "WinPE_OCs", "WinPE-WMI.cab"));

        return new Evaluation(candidate, dism, copype, winPeRoot, winPeWim, adkMissing, winPeMissing);
    }

    private static string? FindWinPeWim(
        string winPeRoot,
        Func<string, bool> fileReady,
        Func<string, IEnumerable<string>>? listSubdirectories)
    {
        foreach (var locale in new[] { "en-us", "es-es" })
        {
            var path = Join(winPeRoot, locale, "winpe.wim");
            if (fileReady(path)) return path;
        }
        if (listSubdirectories != null)
        {
            try
            {
                foreach (var dir in listSubdirectories(winPeRoot))
                {
                    var name = dir.Replace('/', '\\').TrimEnd('\\');
                    var leaf = name[(name.LastIndexOf('\\') + 1)..];
                    if (leaf.Equals("Media", StringComparison.OrdinalIgnoreCase) ||
                        leaf.Equals("WinPE_OCs", StringComparison.OrdinalIgnoreCase))
                        continue;
                    var path = Join(winPeRoot, leaf, "winpe.wim");
                    if (fileReady(path)) return path;
                }
            }
            catch { /* sin listado: quedan los locales conocidos */ }
        }
        return null;
    }

    private static string Join(params string[] parts) =>
        string.Join("\\", parts.Select(p => p.Replace('/', '\\').TrimEnd('\\')));
}
