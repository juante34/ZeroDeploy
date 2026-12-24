using System.IO;

namespace ZeroDeploy.Builder.Licensing;

/// <summary>
/// Laboratorio interno, separado del producto comercial:
/// - Solo se activa si existe "lab-mode.json" junto al ejecutable o si la
///   variable de entorno ZERODEPLOY_LAB=1. No hay botón ni ajuste en la
///   UI comercial que lo encienda, y el archivo NO debe incluirse en el
///   kit comercial (ver Licensing/README-LICENSING.md).
/// - En LAB la UI lleva marca visual permanente, los perfiles se marcan
///   lab y los USB salen como "pro-lab" firmados: no confundibles con un
///   USB Pro comercial.
/// - Compilación de release sin laboratorio: compilar con
///   -p:ZeroDeployDisableLab=true define ZERODEPLOY_DISABLE_LAB y esta
///   detección devuelve siempre false, aunque exista el archivo/variable.
/// </summary>
public static class LabMode
{
    public const string LabFileName = "lab-mode.json";
    public const string LabEnvVar = "ZERODEPLOY_LAB";

    public static bool IsEnabled()
    {
#if ZERODEPLOY_DISABLE_LAB
        return false;
#else
        var labFile = Path.Combine(AppContext.BaseDirectory, LabFileName);
        return IsEnabled(Environment.GetEnvironmentVariable(LabEnvVar),
            File.Exists(labFile));
#endif
    }

    /// <summary>Regla pura (testeable): variable exacta "1" o archivo presente.</summary>
    internal static bool IsEnabled(string? envValue, bool labFileExists) =>
        labFileExists ||
        string.Equals(envValue?.Trim(), "1", StringComparison.Ordinal);
}
