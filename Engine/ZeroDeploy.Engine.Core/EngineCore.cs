using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace ZeroDeploy.Engine.Core;

/// <summary>Códigos de salida comunes a staging y WinPE (pensados para RMM).</summary>
public static class ExitCodes
{
    public const int Ok = 0;
    public const int GenericError = 1;
    public const int InvalidArguments = 2;
    public const int ProfileVerificationFailed = 3;
    public const int PrecheckFailed = 4;
    public const int DestructivePhaseNotImplemented = 10;
}

/// <summary>
/// Perfil de despliegue generado por el Builder o por la API de licencias.
/// En la edición comercial irá firmado y con caducidad; nunca contendrá
/// secretos permanentes (credenciales de dominio, claves, etc.).
/// </summary>
public sealed record DeployProfile(
    string ProfileId,
    string CustomerId,
    string ComputerName,
    string AppsProfile,
    bool SaveUserData,
    DateTimeOffset ExpiresAtUtc,
    int MaxUses,
    string? PackSha256);

/// <summary>Verificación de integridad/autenticidad de un perfil o paquete.</summary>
public interface IProfileVerifier
{
    bool Verify(byte[] payload, string? expectedSha256, byte[]? signature);
}

/// <summary>
/// Verificador por defecto: SHA-256 del payload y, si se aporta firma,
/// ECDSA P-256 sobre el payload con la clave pública embebida en el motor.
/// La clave privada vive fuera del endpoint (Builder/API de licencias).
/// </summary>
public sealed class HashAndSignatureVerifier(string? publicKeyPem = null) : IProfileVerifier
{
    public bool Verify(byte[] payload, string? expectedSha256, byte[]? signature)
    {
        if (!string.IsNullOrWhiteSpace(expectedSha256))
        {
            var actual = Convert.ToHexString(SHA256.HashData(payload));
            if (!string.Equals(actual, expectedSha256.Trim(), StringComparison.OrdinalIgnoreCase))
                return false;
        }

        if (signature is { Length: > 0 })
        {
            if (string.IsNullOrWhiteSpace(publicKeyPem)) return false;
            using var ecdsa = ECDsa.Create();
            ecdsa.ImportFromPem(publicKeyPem);
            return ecdsa.VerifyData(payload, signature, HashAlgorithmName.SHA256);
        }

        return true;
    }
}

/// <summary>Log estructurado JSON-lines: una línea por evento, apto para RMM.</summary>
public sealed class StructuredLog(string component, string? filePath = null)
{
    private readonly object _gate = new();

    public void Event(string level, string phase, string message, object? data = null)
    {
        var line = JsonSerializer.Serialize(new
        {
            ts = DateTimeOffset.UtcNow.ToString("o"),
            component,
            level,
            phase,
            message,
            data,
        });
        lock (_gate)
        {
            Console.WriteLine(line);
            if (!string.IsNullOrWhiteSpace(filePath))
            {
                Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(filePath))!);
                File.AppendAllText(filePath, line + Environment.NewLine, Encoding.UTF8);
            }
        }
    }

    public void Info(string phase, string message, object? data = null) => Event("INFO", phase, message, data);
    public void Warn(string phase, string message, object? data = null) => Event("WARN", phase, message, data);
    public void Error(string phase, string message, object? data = null) => Event("ERROR", phase, message, data);
}

/// <summary>Opciones CLI compartidas. Por seguridad, dry-run es el defecto.</summary>
public sealed record EngineOptions(
    bool DryRun,
    bool Execute,
    string? ProfilePath,
    string? LogPath,
    IReadOnlyDictionary<string, string> Extra)
{
    public static EngineOptions Parse(string[] args)
    {
        var extra = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        string? profile = null, log = null;
        var execute = false;

        for (var i = 0; i < args.Length; i++)
        {
            switch (args[i].ToLowerInvariant())
            {
                case "--execute": execute = true; break;
                case "--dry-run": execute = false; break;
                case "--profile" when i + 1 < args.Length: profile = args[++i]; break;
                case "--log" when i + 1 < args.Length: log = args[++i]; break;
                default:
                    if (args[i].StartsWith("--") && i + 1 < args.Length && !args[i + 1].StartsWith("--"))
                        extra[args[i][2..]] = args[++i];
                    else
                        extra[args[i].TrimStart('-')] = "true";
                    break;
            }
        }

        return new EngineOptions(DryRun: !execute, Execute: execute, profile, log, extra);
    }

    /// <summary>Carga y verifica el perfil si se ha indicado uno.</summary>
    public (DeployProfile? Profile, bool Ok) LoadProfile(IProfileVerifier verifier, StructuredLog log)
    {
        if (string.IsNullOrWhiteSpace(ProfilePath))
        {
            log.Warn("profile", "Sin perfil: solo se permite dry-run.");
            return (null, DryRun);
        }

        var bytes = File.ReadAllBytes(ProfilePath);
        var profile = JsonSerializer.Deserialize<DeployProfile>(bytes,
            new JsonSerializerOptions { PropertyNameCaseInsensitive = true });
        if (profile is null) return (null, false);

        // TODO(comercial): leer firma adjunta (.sig) y clave pública embebida.
        if (!verifier.Verify(bytes, null, null)) return (null, false);
        if (profile.ExpiresAtUtc < DateTimeOffset.UtcNow)
        {
            log.Error("profile", "Perfil caducado.", new { profile.ProfileId });
            return (profile, false);
        }

        log.Info("profile", "Perfil cargado.", new { profile.ProfileId, profile.AppsProfile });
        return (profile, true);
    }
}

/// <summary>Una fase del despliegue. Las fases destructivas exigen Execute.</summary>
public sealed record DeployPhase(string Id, string Description, bool Destructive, string MigratesFrom);

public static class PhaseRunner
{
    public static int Run(IReadOnlyList<DeployPhase> phases, EngineOptions options, StructuredLog log)
    {
        foreach (var phase in phases)
        {
            if (options.DryRun)
            {
                log.Info(phase.Id, $"[DRY-RUN] {phase.Description}", new { phase.MigratesFrom });
                continue;
            }

            if (phase.Destructive)
            {
                // La lógica destructiva aún vive en los .ps1 actuales. Hasta
                // migrarla y probarla en VM, el motor compilado se niega a
                // ejecutarla: mejor fallar cerrado que formatear a medias.
                log.Error(phase.Id, "Fase destructiva aún no migrada al motor compilado.",
                    new { phase.MigratesFrom });
                return ExitCodes.DestructivePhaseNotImplemented;
            }

            log.Info(phase.Id, phase.Description, new { phase.MigratesFrom, todo = "implementar" });
        }

        log.Info("done", options.DryRun ? "Dry-run completado sin cambios." : "Fases no destructivas completadas.");
        return ExitCodes.Ok;
    }
}
