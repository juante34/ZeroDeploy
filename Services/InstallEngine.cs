using System.Diagnostics;
using System.IO;
using ZeroDeploy.UI.Models;

namespace ZeroDeploy.UI.Services;

/// <summary>Distingue un fallo de red (esperar/reintentar) de un fallo de la propia app.</summary>
public enum InstallFailureKind
{
    None,
    Network,
    App,
    Timeout,
    Configuration
}

public class InstallResult
{
    public bool Success { get; init; }
    public int ExitCode { get; init; }
    public string Message { get; init; } = string.Empty;
    public InstallFailureKind Kind { get; init; } = InstallFailureKind.None;
    public int Attempts { get; init; } = 1;
}

public class InstallEngine
{
    public event Action<string>? LogReceived;

    private void Log(string message)
    {
        var line = $"[{DateTime.Now:HH:mm:ss}] {message}";
        LogReceived?.Invoke(line);
    }

    /// <summary>¿Hay un instalador local presente junto a la UI (no necesita descargar)?</summary>
    public static bool HasLocalInstaller(AppItem app)
    {
        if (string.IsNullOrWhiteSpace(app.LocalPath)) return false;
        var resolved = Path.IsPathRooted(app.LocalPath)
            ? app.LocalPath
            : Path.Combine(AppContext.BaseDirectory, app.LocalPath);
        return File.Exists(resolved);
    }

    /// <summary>
    /// ¿Esta app necesita red? winget/choco/descargas sí; un instalador local
    /// presente, no. apps.json puede forzarlo con "requiresNetwork".
    /// </summary>
    public static bool NeedsNetwork(AppItem app)
    {
        if (app.RequiresNetwork.HasValue) return app.RequiresNetwork.Value;
        if (HasLocalInstaller(app)) return false;
        return !string.IsNullOrWhiteSpace(app.WingetId)
               || !string.IsNullOrWhiteSpace(app.ChocoId)
               || string.Equals(app.InstallerType, "Winget", StringComparison.OrdinalIgnoreCase)
               || string.Equals(app.InstallerType, "Chocolatey", StringComparison.OrdinalIgnoreCase);
    }

    public async Task<InstallResult> InstallAppAsync(
        AppItem app,
        bool isSimulation,
        CancellationToken cancellationToken)
    {
        if (isSimulation)
        {
            return await SimulateInstallAsync(app, cancellationToken);
        }

        return await ExecuteRealInstallAsync(app, cancellationToken);
    }

    private async Task<InstallResult> SimulateInstallAsync(AppItem app, CancellationToken ct)
    {
        var baseDir = AppContext.BaseDirectory;
        var resolvedLocal = string.IsNullOrWhiteSpace(app.LocalPath)
            ? null
            : Path.Combine(baseDir, app.LocalPath);

        Log($"[SIMULACIÓN] Preparando {app.Name}...");
        await Task.Delay(500, ct);

        if (resolvedLocal != null && File.Exists(resolvedLocal))
        {
            Log($"[SIMULACIÓN] Se ejecutaría instalador local: \"{resolvedLocal}\" {app.Arguments}");
        }
        else if (!string.IsNullOrWhiteSpace(app.WingetId))
        {
            Log($"[SIMULACIÓN] Instalador local no encontrado. Se usaría winget: winget install --id {app.WingetId} -e --silent --accept-package-agreements --accept-source-agreements");
        }
        else
        {
            Log($"[SIMULACIÓN] (Sin archivo local en \"{app.LocalPath}\" ni wingetId; simulando instalación correcta)");
        }

        var delayMs = Math.Clamp(app.EstimatedSeconds * 45, 700, 2200);
        await Task.Delay(delayMs, ct);

        Log($"[SIMULACIÓN] {app.Name} completado correctamente (código 0).");
        return new InstallResult { Success = true, ExitCode = 0, Message = "Instalado (simulación)" };
    }

    private async Task<InstallResult> ExecuteRealInstallAsync(AppItem app, CancellationToken ct)
    {
        var baseDir = AppContext.BaseDirectory;
        // Instalador local confinado a la carpeta de despliegue: nada de
        // rutas absolutas ni .. que ejecuten fuera del paquete firmado.
        var resolvedLocal = string.Empty;
        if (!string.IsNullOrWhiteSpace(app.LocalPath))
        {
            var candidate = Path.GetFullPath(Path.Combine(baseDir, app.LocalPath));
            var baseFull = Path.GetFullPath(baseDir).TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
            if (candidate.StartsWith(baseFull, StringComparison.OrdinalIgnoreCase))
                resolvedLocal = candidate;
            else
                Log($"Ruta local fuera del paquete rechazada: {app.LocalPath}");
        }

        if (!string.IsNullOrWhiteSpace(resolvedLocal) && File.Exists(resolvedLocal))
        {
            var ext = Path.GetExtension(resolvedLocal).ToLowerInvariant();
            string fileName;
            string args;

            switch (ext)
            {
                case ".msi":
                    fileName = "msiexec.exe";
                    args = $"/i \"{resolvedLocal}\" {app.Arguments}".Trim();
                    break;
                case ".ps1":
                    fileName = "powershell.exe";
                    args = $"-NoProfile -ExecutionPolicy Bypass -File \"{resolvedLocal}\" {app.Arguments}".Trim();
                    break;
                case ".bat":
                case ".cmd":
                    fileName = "cmd.exe";
                    args = $"/c \"\"{resolvedLocal}\" {app.Arguments}\"".Trim();
                    break;
                default:
                    fileName = resolvedLocal;
                    args = app.Arguments;
                    break;
            }

            Log($"Ejecutando instalador local: {Path.GetFileName(resolvedLocal)} (argumentos no registrados)");
            return await RunProcessAsync(fileName, args, ct, Path.GetDirectoryName(resolvedLocal), app.TimeoutSeconds);
        }

        bool preferChoco = string.Equals(app.InstallerType, "Chocolatey", StringComparison.OrdinalIgnoreCase);

        if (!preferChoco && !string.IsNullOrWhiteSpace(app.WingetId))
        {
            var wgRes = await RunWingetWithRetriesAsync(app, ct);
            if (wgRes.Success || string.IsNullOrWhiteSpace(app.ChocoId))
            {
                return wgRes;
            }
            if (wgRes.Kind == InstallFailureKind.Network)
            {
                // Sin red, Chocolatey también fallará: devolver el fallo de red
                // para que la UI vuelva a la pantalla de espera en vez de
                // quemar el resto de la cola app a app.
                Log("Fallo de red en winget; no se intenta Chocolatey hasta recuperar conexión.");
                return wgRes;
            }
            Log($"Winget no pudo completar ({wgRes.Message}). Usando respaldo Chocolatey...");
        }

        if (!string.IsNullOrWhiteSpace(app.ChocoId))
        {
            var chocoRes = await RunChocoWithRetriesAsync(app, ct);
            if (chocoRes.Success || !preferChoco || string.IsNullOrWhiteSpace(app.WingetId)
                || chocoRes.Kind == InstallFailureKind.Network)
            {
                return chocoRes;
            }
            Log($"Chocolatey no pudo completar ({chocoRes.Message}). Usando respaldo winget...");
        }

        if (preferChoco && !string.IsNullOrWhiteSpace(app.WingetId))
        {
            return await RunWingetWithRetriesAsync(app, ct);
        }

        var err = $"No existe instalador local en \"{app.LocalPath}\" ni wingetId configurado.";
        Log($"ERROR: {err}");
        return new InstallResult
        {
            Success = false, ExitCode = -1, Message = err, Kind = InstallFailureKind.Configuration
        };
    }

    /// <summary>
    /// winget con reintentos y backoff (5s, 15s) solo ante fallos de red.
    /// Un fallo de la app (paquete no encontrado, instalador que devuelve
    /// error...) no se reintenta: se devuelve tal cual para el resumen final.
    /// </summary>
    private async Task<InstallResult> RunWingetWithRetriesAsync(AppItem app, CancellationToken ct)
    {
        if (!System.Text.RegularExpressions.Regex.IsMatch(app.WingetId.Trim(), @"^[A-Za-z0-9][A-Za-z0-9._+\-]*$"))
            return new InstallResult { Success = false, ExitCode = -1, Kind = InstallFailureKind.Configuration,
                Message = $"wingetId no valido: {app.WingetId}" };
        var wingetExe = ResolveWingetPath();
        var args = $"install --id \"{app.WingetId.Trim()}\" -e --silent --accept-package-agreements --accept-source-agreements";
        var backoffSeconds = new[] { 5, 15 };
        InstallResult? last = null;

        for (var attempt = 1; attempt <= backoffSeconds.Length + 1; attempt++)
        {
            Log($"Instalando via Winget (intento {attempt} de {backoffSeconds.Length + 1}): {wingetExe} {args}");
            last = await RunProcessAsync(wingetExe, args, ct, null, app.TimeoutSeconds);
            last = WithAttempts(last, attempt);
            if (last.Success || last.Kind != InstallFailureKind.Network || attempt > backoffSeconds.Length)
                return last;

            var wait = backoffSeconds[attempt - 1];
            Log($"Fallo de red en winget ({app.Name}). Reintentando en {wait}s...");
            await Task.Delay(TimeSpan.FromSeconds(wait), ct);
        }

        return last!;
    }

    private async Task<InstallResult> RunChocoWithRetriesAsync(AppItem app, CancellationToken ct)
    {
        var backoffSeconds = new[] { 5, 15 };
        InstallResult? last = null;

        for (var attempt = 1; attempt <= backoffSeconds.Length + 1; attempt++)
        {
            var chocoExe = await EnsureChocolateyAsync(ct);
            if (string.IsNullOrEmpty(chocoExe))
            {
                // EnsureChocolatey descarga el bootstrap: si no está, casi
                // seguro es la red (o un bloqueo), no la app.
                return new InstallResult
                {
                    Success = false, ExitCode = -1, Attempts = attempt,
                    Kind = InstallFailureKind.Network,
                    Message = "Error de red: no se pudo descargar/inicializar Chocolatey"
                };
            }

            if (!System.Text.RegularExpressions.Regex.IsMatch(app.ChocoId.Trim(), @"^[A-Za-z0-9][A-Za-z0-9._+\-]*$"))
                return new InstallResult { Success = false, ExitCode = -1, Kind = InstallFailureKind.Configuration,
                    Message = $"chocoId no valido: {app.ChocoId}" };
            var args = $"install \"{app.ChocoId.Trim()}\" -y --no-progress";
            Log($"Instalando via Chocolatey (intento {attempt} de {backoffSeconds.Length + 1}): choco {args}");
            last = WithAttempts(await RunProcessAsync(chocoExe, args, ct, null, app.TimeoutSeconds), attempt);
            if (last.Success || last.Kind != InstallFailureKind.Network || attempt > backoffSeconds.Length)
                return last;

            var wait = backoffSeconds[attempt - 1];
            Log($"Fallo de red en Chocolatey ({app.Name}). Reintentando en {wait}s...");
            await Task.Delay(TimeSpan.FromSeconds(wait), ct);
        }

        return last!;
    }

    private static InstallResult WithAttempts(InstallResult result, int attempts) => new()
    {
        Success = result.Success,
        ExitCode = result.ExitCode,
        Message = result.Message,
        Kind = result.Kind,
        Attempts = attempts
    };

    /// <summary>
    /// Clasifica un fallo como de red o de aplicación a partir del código de
    /// salida y de la salida del proceso. Heurística documentada: códigos
    /// WinInet 0x80072xxx, HRESULT de descarga de winget y textos típicos de
    /// descarga/conexión/DNS en inglés y español.
    /// </summary>
    internal static InstallFailureKind ClassifyFailure(int exitCode, string output)
    {
        // 0x8A150011 (descarga fallida de winget) y afines de fuente/red.
        if (exitCode is -1978335215 or -1978335226 or -1978335212)
            return InstallFailureKind.Network;

        var text = output ?? string.Empty;
        string[] networkPatterns =
        {
            "0x80072", "no network", "network connection", "network error",
            "connection timed out", "connection was reset", "connection failed",
            "timed out", "download failed", "failed to download", "unable to connect",
            "could not resolve", "name resolution", "no such host",
            "sin conexión", "sin conexion", "no se pudo conectar", "error de descarga",
            "the remote name could not be resolved", "internet connection"
        };
        return networkPatterns.Any(p => text.Contains(p, StringComparison.OrdinalIgnoreCase))
            ? InstallFailureKind.Network
            : InstallFailureKind.App;
    }

    private static string ResolveWingetPath()
    {
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var userWinget = Path.Combine(localAppData, "Microsoft", "WindowsApps", "winget.exe");
        if (File.Exists(userWinget)) return userWinget;

        var programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        var windowsApps = Path.Combine(programFiles, "WindowsApps");
        if (Directory.Exists(windowsApps))
        {
            try
            {
                var match = Directory.GetDirectories(windowsApps, "Microsoft.DesktopAppInstaller_*_x64__8wekyb3d8bbwe")
                    .OrderByDescending(d => d)
                    .Select(d => Path.Combine(d, "winget.exe"))
                    .FirstOrDefault(File.Exists);
                if (!string.IsNullOrEmpty(match)) return match;
            }
            catch { }
        }

        return "winget.exe";
    }

    private async Task<string> EnsureChocolateyAsync(CancellationToken ct)
    {
        var chocoDefault = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "chocolatey", "bin", "choco.exe");

        if (File.Exists(chocoDefault)) return chocoDefault;

        // Sin bootstrap remoto con Invoke-Expression: Chocolatey solo se
        // usa si ya esta instalado en el equipo. El catalogo principal es
        // winget; un script descargado y ejecutado como SYSTEM sin pin de
        // hash/firma no es aceptable.
        Log("Chocolatey no esta instalado; no se descarga bootstrap remoto. Usa winget o instalador local.");
        await Task.CompletedTask;
        return string.Empty;
    }

    private async Task<InstallResult> RunProcessAsync(string fileName, string arguments, CancellationToken ct, string? workingDir = null, int timeoutSeconds = 900)
    {
        try
        {
            var psi = new ProcessStartInfo
            {
                FileName = fileName,
                Arguments = arguments,
                WorkingDirectory = string.IsNullOrWhiteSpace(workingDir) ? AppContext.BaseDirectory : workingDir,
                UseShellExecute = false,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                CreateNoWindow = true
            };

            var outputTail = new System.Collections.Concurrent.ConcurrentQueue<string>();
            void Capture(string? data, string prefix)
            {
                if (string.IsNullOrWhiteSpace(data)) return;
                var line = data.Trim();
                outputTail.Enqueue(line);
                while (outputTail.Count > 60) outputTail.TryDequeue(out _);
                Log($"  {prefix}{line}");
            }

            using var process = new Process { StartInfo = psi };
            process.OutputDataReceived += (_, e) => Capture(e.Data, "> ");
            process.ErrorDataReceived += (_, e) => Capture(e.Data, "[ERR] ");

            process.Start();
            process.BeginOutputReadLine();
            process.BeginErrorReadLine();

            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            if (timeoutSeconds > 0)
            {
                timeoutCts.CancelAfter(TimeSpan.FromSeconds(timeoutSeconds));
            }

            try
            {
                await process.WaitForExitAsync(timeoutCts.Token);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                try { process.Kill(entireProcessTree: true); } catch { }
                Log("Instalacion cancelada: arbol de proceso detenido.");
                throw;
            }
            catch (OperationCanceledException) when (!ct.IsCancellationRequested)
            {
                try { process.Kill(entireProcessTree: true); } catch { }
                Log($"TIMEOUT: El proceso supero {timeoutSeconds}s y fue detenido.");
                return new InstallResult
                {
                    Success = false, ExitCode = -2, Kind = InstallFailureKind.Timeout,
                    Message = $"Timeout ({timeoutSeconds}s)"
                };
            }

            var exitCode = process.ExitCode;
            // 0 = OK, 3010 = OK (reboot required), -1978335189 = winget already installed
            var ok = exitCode == 0 || exitCode == 3010 || exitCode == -1978335189;

            var kind = ok
                ? InstallFailureKind.None
                : ClassifyFailure(exitCode, string.Join("\n", outputTail));
            var msg = exitCode switch
            {
                0 => "Instalado",
                3010 => "Instalado (requiere reinicio)",
                -1978335189 => "Ya estaba instalado",
                _ when kind == InstallFailureKind.Network =>
                    $"Error de red (código {exitCode}): se esperará conexión y se reintentará",
                _ => $"Error de aplicación (código {exitCode})"
            };

            Log($"Proceso finalizado con código {exitCode}: {msg}");
            return new InstallResult { Success = ok, ExitCode = exitCode, Message = msg, Kind = kind };
        }
        catch (OperationCanceledException)
        {
            Log("Instalación cancelada por el usuario.");
            throw;
        }
        catch (Exception ex)
        {
            Log($"Excepción al ejecutar {fileName}: {ex.Message}");
            return new InstallResult
            {
                Success = false, ExitCode = -1, Message = ex.Message,
                Kind = ClassifyFailure(-1, ex.Message)
            };
        }
    }
}
