using ZeroDeploy.Builder;

var failures = new List<string>();
void Check(bool condition, string name)
{
    Console.WriteLine($"{(condition ? "OK  " : "FAIL")} {name}");
    if (!condition) failures.Add(name);
}

static HashSet<string> CompleteAdk(string root, string locale = "en-us", bool bootmgfwAndBcd = false)
{
    var files = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
    {
        $@"{root}\Deployment Tools\amd64\DISM\dism.exe",
        $@"{root}\Windows Preinstallation Environment\copype.cmd",
        $@"{root}\Windows Preinstallation Environment\amd64\{locale}\winpe.wim",
        $@"{root}\Windows Preinstallation Environment\amd64\Media\Boot\boot.sdi",
        $@"{root}\Windows Preinstallation Environment\amd64\Media\EFI\Boot\bootx64.efi",
        $@"{root}\Windows Preinstallation Environment\amd64\WinPE_OCs\WinPE-WMI.cab",
    };
    if (bootmgfwAndBcd)
    {
        files.Add($@"{root}\Windows Preinstallation Environment\amd64\Media\EFI\Microsoft\Boot\bootmgfw.efi");
        files.Add($@"{root}\Windows Preinstallation Environment\amd64\Media\EFI\Microsoft\Boot\BCD");
    }
    return files;
}

// 1. Ruta personalizada completa, estructura ADK 26100 sin
//    bootmgfw.efi ni BCD plantilla: válida, sin reinstalar.
{
    var root = @"D:\Herramientas\ADK\Assessment and Deployment Kit";
    var files = CompleteAdk(root);
    var status = AdkPrerequisites.Evaluate(
        new[] { new AdkPrerequisites.Candidate(@"D:\Herramientas\ADK", "registro KitsRoot10", 0) },
        files.Contains);
    Check(status.IsReady, "ADK completo en ruta personalizada sin bootmgfw/BCD es válido");
    Check(status.AdkRoot == root && status.MediaRoot != null && status.MediaRoot.StartsWith(@"D:\", StringComparison.OrdinalIgnoreCase),
        "se usa la raíz personalizada detectada");
}

// 2. Caso Teo: ADK en ruta por defecto y WinPE completo en otra raíz.
{
    var adkRoot = @"C:\Program Files (x86)\Windows Kits\10\Assessment and Deployment Kit";
    var winPeRoot = @"E:\WinPE\Assessment and Deployment Kit";
    var files = CompleteAdk(winPeRoot);
    files.Add($@"{adkRoot}\Deployment Tools\amd64\DISM\dism.exe");
    var status = AdkPrerequisites.Evaluate(
        new[]
        {
            new AdkPrerequisites.Candidate(@"C:\Program Files (x86)\Windows Kits\10", "registro", 0),
            new AdkPrerequisites.Candidate(@"E:\WinPE\Windows Preinstallation Environment\amd64\Media", "WinPERoot", 1),
        },
        files.Contains);
    Check(status.IsReady, "ADK y WinPE en raíces distintas se combinan");
    Check(status.AdkRoot == adkRoot && status.WinPeRoot != null && status.WinPeRoot.StartsWith(@"E:\", StringComparison.OrdinalIgnoreCase),
        "cada componente conserva su raíz real");
}

// 3. winpe.wim en es-es y locale desconocido por listado.
{
    var root = @"C:\ADK\Assessment and Deployment Kit";
    var files = CompleteAdk(root, "es-es");
    var status = AdkPrerequisites.Evaluate(
        new[] { new AdkPrerequisites.Candidate(@"C:\ADK", "entorno", 0) }, files.Contains);
    Check(status.IsReady && status.WinPeWimPath != null && status.WinPeWimPath.Contains(@"\es-es\"),
        "winpe.wim es-es aceptado");

    var root2 = @"C:\ADK2\Assessment and Deployment Kit";
    var files2 = CompleteAdk(root2, "fr-fr");
    var status2 = AdkPrerequisites.Evaluate(
        new[] { new AdkPrerequisites.Candidate(@"C:\ADK2", "entorno", 0) },
        files2.Contains,
        _ => new[] { "fr-fr", "Media", "WinPE_OCs" });
    Check(status2.IsReady, "winpe.wim de locale desconocido aceptado por listado");
}

// 4. Incompleto real: falta boot.sdi; MissingFiles apunta a la raíz
//    detectada, nunca exige bootmgfw.efi.
{
    var root = @"D:\ADK\Assessment and Deployment Kit";
    var files = CompleteAdk(root);
    files.Remove($@"{root}\Windows Preinstallation Environment\amd64\Media\Boot\boot.sdi");
    var status = AdkPrerequisites.Evaluate(
        new[] { new AdkPrerequisites.Candidate(@"D:\ADK", "registro", 0) }, files.Contains);
    Check(!status.IsReady && status.AdkInstalled && !status.WinPeAddonInstalled,
        "WinPE incompleto no se da por bueno");
    Check(status.MissingFiles.Any(f => f.Contains("boot.sdi")) &&
          !status.MissingFiles.Any(f => f.Contains("bootmgfw")),
        "faltantes reales sin exigir bootmgfw.efi");
}

// 5. Normalización e installpath.
Check(AdkPrerequisites.NormalizeAdkRoot(@"D:\Kits\10") == @"D:\Kits\10\Assessment and Deployment Kit",
    "KitsRoot10 normalizado");
Check(AdkPrerequisites.NormalizeAdkRoot(@"D:\ADK\Assessment and Deployment Kit\Deployment Tools") ==
      @"D:\ADK\Assessment and Deployment Kit", "DandIRoot normalizado");
Check(AdkPrerequisites.InstallPathFor(@"D:\ADK\Assessment and Deployment Kit") == @"D:\ADK",
    "installpath es la carpeta padre");

Console.WriteLine(failures.Count == 0 ? "TODO OK" : $"{failures.Count} FALLOS");
return failures.Count == 0 ? 0 : 1;
