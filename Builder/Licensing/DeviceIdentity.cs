using System.Security.Principal;
using Microsoft.Win32;

namespace ZeroDeploy.Builder.Licensing;

/// <summary>
/// Identidad del equipo para la vinculación de licencia. Lee el
/// MachineGuid de Windows y el SID del usuario actual y los reduce a
/// <see cref="DeviceIdHash"/>: los valores en claro no salen de aquí,
/// no se guardan y no se envían a la API.
/// </summary>
public static class DeviceIdentity
{
    private static string? _cachedHash;

    public static string GetDeviceIdHash()
    {
        if (_cachedHash != null) return _cachedHash;

        string? machineGuid = null;
        try
        {
            using var baseKey = RegistryKey.OpenBaseKey(
                RegistryHive.LocalMachine, RegistryView.Registry64);
            using var key = baseKey.OpenSubKey(@"SOFTWARE\Microsoft\Cryptography");
            machineGuid = key?.GetValue("MachineGuid") as string;
        }
        catch { /* sin acceso al registro: se usa el respaldo de abajo */ }

        // Respaldo débil si falta MachineGuid (no debería en Windows):
        // nombre de equipo. Sigue viajando solo el hash.
        if (string.IsNullOrWhiteSpace(machineGuid))
            machineGuid = Environment.MachineName;

        string userId;
        try
        {
            userId = WindowsIdentity.GetCurrent().User?.Value
                     ?? Environment.UserName;
        }
        catch { userId = Environment.UserName; }

        _cachedHash = DeviceIdHash.Compute(machineGuid, userId);
        return _cachedHash;
    }
}
