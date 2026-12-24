using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Win32;

namespace ZeroDeploy.UI.Services;

/// <summary>
/// Estado persistente de la postinstalación.
///
/// Vive en %ProgramData%\ZeroDeploy\postinstall-state.json (ubicación estable,
/// fuera de C:\ZeroDeploy) para sobrevivir a cierres, reinicios y a la limpieza
/// final. Si el despliegue queda incompleto (sin red, apps fallidas, cierre o
/// reinicio), se registra la reanudación automática en el siguiente inicio de
/// sesión (clave Run de HKLM y, si no hay permisos, HKCU) y se retira solo al
/// completar o al terminar incompleto de forma explícita en modo taller.
/// Sin secretos: nunca se guardan contraseñas Wi-Fi ni de dominio.
/// </summary>
public sealed class DeploymentState
{
    public const string StatusInProgress = "in-progress";
    public const string StatusWaitingNetwork = "waiting-network";
    public const string StatusIncomplete = "incomplete";
    public const string StatusComplete = "complete";
    public const string StatusIncompleteSkipped = "incomplete-skipped";

    /// <summary>Tope de reanudaciones automáticas: evita bucles infinitos si algo falla al arrancar.</summary>
    public const int MaxResumeLaunches = 50;

    [JsonPropertyName("version")] public int Version { get; set; } = 1;
    [JsonPropertyName("deploymentKey")] public string DeploymentKey { get; set; } = string.Empty;
    [JsonPropertyName("profileId")] public string ProfileId { get; set; } = string.Empty;
    [JsonPropertyName("mode")] public string Mode { get; set; } = "workshop";
    [JsonPropertyName("edition")] public string Edition { get; set; } = "free";
    [JsonPropertyName("selectedAppIds")] public List<string> SelectedAppIds { get; set; } = new();
    [JsonPropertyName("apps")] public List<AppDeploymentState> Apps { get; set; } = new();
    [JsonPropertyName("status")] public string Status { get; set; } = StatusInProgress;
    [JsonPropertyName("createdUtc")] public DateTime CreatedUtc { get; set; } = DateTime.UtcNow;
    [JsonPropertyName("updatedUtc")] public DateTime UpdatedUtc { get; set; } = DateTime.UtcNow;
    [JsonPropertyName("resumeLaunchCount")] public int ResumeLaunchCount { get; set; }
    [JsonPropertyName("lastResumeUtc")] public DateTime? LastResumeUtc { get; set; }
    [JsonPropertyName("skipReason")] public string? SkipReason { get; set; }

    [JsonIgnore] public bool IsComplete => Status == StatusComplete;
    [JsonIgnore] public bool IsTerminal => Status is StatusComplete or StatusIncompleteSkipped;

    public AppDeploymentState ForApp(string appId, string appName)
    {
        var entry = Apps.FirstOrDefault(a => string.Equals(a.Id, appId, StringComparison.OrdinalIgnoreCase));
        if (entry == null)
        {
            entry = new AppDeploymentState { Id = appId, Name = appName };
            Apps.Add(entry);
        }
        entry.Name = appName;
        return entry;
    }
}

public sealed class AppDeploymentState
{
    public const string Pending = "pending";
    public const string Installing = "installing";
    public const string Installed = "installed";
    public const string Failed = "failed";
    public const string WaitingNetwork = "waiting-network";
    public const string SkippedOffline = "skipped-offline";

    [JsonPropertyName("id")] public string Id { get; set; } = string.Empty;
    [JsonPropertyName("name")] public string Name { get; set; } = string.Empty;
    [JsonPropertyName("status")] public string Status { get; set; } = Pending;
    [JsonPropertyName("attempts")] public int Attempts { get; set; }
    [JsonPropertyName("networkAttempts")] public int NetworkAttempts { get; set; }
    [JsonPropertyName("lastError")] public string? LastError { get; set; }
    [JsonPropertyName("lastAttemptUtc")] public DateTime? LastAttemptUtc { get; set; }
    [JsonPropertyName("completedUtc")] public DateTime? CompletedUtc { get; set; }

    [JsonIgnore] public bool IsInstalled => Status == Installed;
}

public static class DeploymentStateStore
{
    private const string RunValueName = "ZeroDeployPostInstall";
    private const string RunKeyPath = @"Software\Microsoft\Windows\CurrentVersion\Run";

    private static readonly JsonSerializerOptions JsonOptions = new() { WriteIndented = true };

    /// <summary>%ProgramData%\ZeroDeploy — estable y fuera de la carpeta que limpia el final del despliegue.</summary>
    public static string StateDirectory
    {
        get
        {
            var programData = Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData);
            return string.IsNullOrWhiteSpace(programData)
                ? Path.Combine(AppContext.BaseDirectory, "ZeroDeployState")
                : Path.Combine(programData, "ZeroDeploy");
        }
    }

    public static string StatePath => Path.Combine(StateDirectory, "postinstall-state.json");
    public static string LogPath => Path.Combine(StateDirectory, "postinstall.log");

    public static DeploymentState? Load()
    {
        try
        {
            if (!File.Exists(StatePath)) return null;
            return JsonSerializer.Deserialize<DeploymentState>(File.ReadAllText(StatePath));
        }
        catch
        {
            // Estado corrupto: no bloquear el despliegue; se empezará uno nuevo
            // y el log dejará constancia en la UI.
            return null;
        }
    }

    public static bool Save(DeploymentState state)
    {
        try
        {
            Directory.CreateDirectory(StateDirectory);
            state.UpdatedUtc = DateTime.UtcNow;
            var tmp = StatePath + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(state, JsonOptions));
            File.Move(tmp, StatePath, overwrite: true);
            return true;
        }
        catch
        {
            return false;
        }
    }

    /// <summary>
    /// Registra la reanudación en el siguiente inicio de sesión. HKLM para que
    /// funcione con cualquier usuario; HKCU como respaldo sin permisos.
    /// Devuelve dónde quedó registrada ("HKLM"/"HKCU") o null si no se pudo.
    /// </summary>
    public static string? RegisterResume(string commandLine)
    {
        foreach (var (hive, label) in new[] { (Registry.LocalMachine, "HKLM"), (Registry.CurrentUser, "HKCU") })
        {
            try
            {
                using var key = hive.CreateSubKey(RunKeyPath, writable: true);
                key?.SetValue(RunValueName, commandLine, RegistryValueKind.String);
                if (key?.GetValue(RunValueName) is string) return label;
            }
            catch
            {
                // Sin permisos en HKLM: probar HKCU.
            }
        }
        return null;
    }

    public static void UnregisterResume()
    {
        foreach (var hive in new[] { Registry.LocalMachine, Registry.CurrentUser })
        {
            try
            {
                using var key = hive.OpenSubKey(RunKeyPath, writable: true);
                key?.DeleteValue(RunValueName, throwOnMissingValue: false);
            }
            catch
            {
                // Mejor esfuerzo: si no se puede borrar, el estado completo
                // hace que la próxima apertura no reanude nada.
            }
        }
    }
}
