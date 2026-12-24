using System.Security.Cryptography;
using System.Text;

namespace ZeroDeploy.Builder.Licensing;

/// <summary>
/// deviceIdHash estable y no reversible: SHA256(salt de la app +
/// MachineGuid + usuario). Solo este hash viaja a la API de licencias y
/// en el deviceBinding del entitlement; nunca el MachineGuid, el SID ni
/// ningún número de serie en claro.
/// </summary>
public static class DeviceIdHash
{
    private const string AppSalt = "zerodeploy-builder-device-v1";

    public static string Compute(string machineGuid, string userId)
    {
        var material = string.Join("\n",
            AppSalt,
            (machineGuid ?? string.Empty).Trim().ToLowerInvariant(),
            (userId ?? string.Empty).Trim().ToLowerInvariant());
        return Convert.ToHexString(
            SHA256.HashData(Encoding.UTF8.GetBytes(material))).ToLowerInvariant();
    }

    /// <summary>
    /// usbIdHash: ÚNICA fórmula, idéntica a WinPE
    /// (ZeroDeploy-Licensing.ps1 Get-ZDUsbIdHash):
    /// SHA256("zerodeploy-usb-id-v1:serial:" + serie normalizada), con la
    /// serie en mayúsculas y espacios colapsados. Serie vacía o
    /// placeholder del fabricante => cadena vacía: un USB Pro comercial
    /// sin serie identificable no se puede ligar y el Builder lo bloquea
    /// (WinPE solo podría usar el volumeUniqueId, desconocido antes de
    /// formatear). Nunca viaja la serie en claro.
    /// </summary>
    public static string ComputeUsbIdHash(string? usbSerial)
    {
        var normalized = NormalizeSerial(usbSerial);
        if (normalized.Length == 0) return string.Empty;
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(
            "zerodeploy-usb-id-v1:serial:" + normalized))).ToLowerInvariant();
    }

    internal static string NormalizeSerial(string? serial)
    {
        if (string.IsNullOrWhiteSpace(serial)) return string.Empty;
        var normalized = string.Join(" ",
            serial.Trim().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries))
            .ToUpperInvariant();
        string[] placeholders =
        {
            "TO BE FILLED BY O.E.M.", "DEFAULT STRING", "NONE", "N/A",
            "NOT APPLICABLE", "SYSTEM SERIAL NUMBER", "0", "00000000", "UNKNOWN"
        };
        return placeholders.Contains(normalized) ? string.Empty : normalized;
    }
}
